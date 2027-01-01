#requires -Version 7.0
<#
.SYNOPSIS
    Fast checks of the PQShell remote bridge foundation: pure models, config store, command catalog, permission policy,
    replay ring, audit log, APP-COMMANDS manifest, self-signed TLS cert manager with DPAPI, QR encoder, pairing service,
    ECDSA request authenticator, bounded delta stream hub, read-only Drive inbox fallback adapter, opt-in TLS 1.2/1.3
    listener, Ask-on-PC consent queue, unified command dispatcher, stream adapters, early local CLI, External control
    window/ViewModel, runtime lifecycle, shell/Settings/help/placement wiring, and Section 6 E2E proof
    (CANONR-1018..CANONR-1023, children 1-6/6 of CANONR-0943).
.DESCRIPTION
    Compiles tools/harness/portfolio/gui/modern/RemoteBridge/*.cs and pure-.NET Data/Observatory/Terminal seam files
    with Add-Type (no WPF, no dotnet build) and works in a throwaway portfolio root outside the repository. Loopback TLS
    tests bind ephemeral port 0 only and close all sockets before exit.
    Cases:
      1  defaults: a fresh config is Enabled = false with TLS required, a missing file loads as that, Save writes it
         atomically (no temp file left), a stored Enabled = true without a port or RequireTls = false is brought back, and a
         corrupt or newer-schema file loads as the safe default
      2  switch and import: only the person at this PC turns the switch on (a request or an imported file cannot), turning
         on needs a valid port, an imported Enabled = true and imported devices with grants are refused, Reset restores
         the factory state
      3  manifest discovery: docs/cli-commands.pqshell.json is listed cleanly by app-commands-list.ps1, carries the base
         verbs and the four setup verbs with no remote member, and agrees verb by verb with RemoteCommandCatalog (risk
         class, tier, confirm mode, remote title of 40 characters or less, required arguments)
      4  risk-tier permission matrix: every remote verb against none/ask/always grants, switch off, unknown and revoked
         device, setup family refused remotely, confirm: device capped at Ask, safe default, per-verb override, TLS rule,
         and the non-widening update rule (also through the config store)
      5  force kill: needs the High-risk grant and a verified double confirmation, refused with a reason otherwise
      6  replay ring: persisted across a restart, duplicate answered with the stored result, expiry at issuedAt + ttl + 300 s,
         future-dated refusal, retention of a request handled before its issuedAt, per-controller keys, corrupt line repair
      7  audit log: append-only JSON lines, secrets, tokens, bearer values and spoken text never reach the file
      8  guard: the RemoteBridge sources hold zero network sockets or listeners, no process start, no WPF, no ellipsis, a
         default of Enabled = false, and IPAddress stays absent from the R1 pure-model files, with negative self-checks
      9  TLS cert manager: ECDSA P-256 self-signed cert with SANs (localhost, LAN IP, public hostname/IP), DPAPI round-trip
         with zero plaintext private keys on disk, SHA-256 cert/SPKI fingerprints, reuse when unchanged, rotation on SAN
         change, corrupt store recovery, and expiry-window renewal
     10  QR matrix encoder: pure C# byte-mode ISO/IEC 18004 versions, 4-module quiet zone borders, three finder patterns
         with white separators, timing patterns, dark module, determinism, and pairing URI capacity
     11  pairing service: 256-bit token, 120s default TTL, compact pqshell-pair://v1 URI round-trip, expiry refusal,
         default Read-only enrollment (safe -> always, others -> no-access), single-use replay rejection, non-P-256 key
         refusal, key-change silent refusal (sealed-failed), and RevokeDevice clearing grants + raising DeviceRevoked
     12  request authenticator: canonical ECDSA P-256 sign/verify, tamper refusal across verb/args/ttl/double-confirm,
         wrong-key and changed-key sealed-failed refusal, unknown/revoked not-permitted refusal, and non-widening key change
     13  stream hub: 1024-entry bounded ring, topic filtering, secret redaction, sinceSeq replay, ring-overflow gap and
         client-ahead resync.required, gzip/deflate codec with zip-bomb refusal, DisconnectDevice and DisconnectAll
     14  Drive fallback adapter: read-only status across missing root, new ready/incomplete, stale processing claim,
         done awaiting drain vs decided, failed, corrupt JSON resilience, and zero-mutation guarantee
     15  TLS server lifecycle: zero port when off (construction and StartAsync), ephemeral port 0 bind, plaintext TCP
         rejection, and live TLS 1.2/1.3 handshake matching server cert/SPKI fingerprints
     16  TLS endpoints: /v1/pair enrollment and replay rejection, authenticated /v1/health with DriveOfflineQueueStatus,
         authenticated /v1/command round-trip, replay dedup, tamper silent drop, and > 64 KiB payload refusal
     17  TLS streaming: ReadOnlyGrant refusal, gzip live delta + topic filter + heartbeat ping, per-device connection cap,
         deflate sinceSeq delta replay, gap resync.required, and < 200 ms disconnect on revoke or server stop
     18  consent queue: 60 s default timeout, redacted PendingChanged event, allow, decline, timeout, revoke mid-wait,
         switch-off mid-wait, bounded slots (Busy), and in-flight (deviceId, requestId) dedup
     19  command dispatcher: all 3 risk tiers, Ask-on-PC allow/decline/timeout/revoke-mid-wait, worker kill double-confirm
         pass/fail, script run confirm:device cap, one-way release protection, setup * remote refusal, replay dedup across
         restart, redacted audit entries, and loopback TLS /v1/command integration
     20  stream adapters: Observatory burst coalescing + alert deltas + dispose unsubscribe, TerminalMirror output coalescing
         + resize/state/alert + tracked sessions, and PortfolioState summary/queue/stop-state deltas
     21  local CLI & Program.cs: early dispatch guard, ShouldHandle, shared verb JSON + --result file, unknown-verb/bad-arg
         exit 10, setup listen --yes gate, setup grant (--tier/--class/--verb, --yes widening, narrowing, confirm:device cap,
         all refusal), setup revoke, setup status --json, same-user/session/elevation check, and audit callerPid
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$srcDir = Join-Path $root 'tools\harness\portfolio\gui\modern\RemoteBridge'
$manifestPath = Join-Path $root 'docs\cli-commands.pqshell.json'
$lister = Join-Path $root 'tools\harness\portfolio\app-commands-list.ps1'
$script:failed = 0
$script:cases = 0
$clock = [Diagnostics.Stopwatch]::StartNew()
function Assert-Case([string]$Name, [bool]$Ok) {
    $script:cases++
    if ($Ok) { "PASS $Name" } else { "FAIL $Name"; $script:failed++ }
}

Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
$refs = @(
    'System.Text.Json', 'System.Text.RegularExpressions', 'System.Collections', 'System.Collections.Concurrent',
    'System.Linq', 'System.Runtime', 'System.Memory', 'System.Text.Encoding.Extensions', 'System.Threading',
    'System.Threading.Thread', 'System.Threading.Tasks', 'System.Threading.Channels', 'System.Runtime.Extensions', 'System.IO.FileSystem', 'System.IO.Compression',
    'System.Console', 'System.ObjectModel', 'System.Security.Cryptography', 'Microsoft.Win32.Primitives',
    'System.Security.Cryptography.X509Certificates', 'System.Security.Claims', 'System.Security.Principal.Windows',
    'System.Diagnostics.Process', 'System.ComponentModel.Primitives', 'System.Runtime.InteropServices',
    'System.Net.Primitives', 'System.Net.NetworkInformation', 'System.Net.Sockets', 'System.Net.Security', 'netstandard',
    [System.Security.Cryptography.ProtectedData].Assembly.Location
)
$sources = @([IO.Directory]::GetFiles($srcDir, '*.cs'))
    $expectedFiles = 'ExternalControlViewModel.cs,LocalAppCommandHandler.cs,RemoteAuditLogStore.cs,RemoteBridgeModels.cs,RemoteBridgeRuntime.cs,RemoteBridgeServer.cs,RemoteCommandCatalog.cs,RemoteCommandDispatcher.cs,RemoteConsentQueue.cs,RemoteDriveFallbackAdapter.cs,RemotePairingService.cs,RemotePermissionEvaluator.cs,RemoteReplayRingStore.cs,RemoteRequestAuthenticator.cs,RemoteSessionLabHooks.cs,RemoteStreamAdapters.cs,RemoteStreamHub.cs,RemoteTlsCertificateManager.cs,RemoteTriageAndReaderService.cs,SessionSkillRemoteHookAdapter.cs'
    Assert-Case 'sources: the twenty RemoteBridge files exist' (($sources | ForEach-Object { [IO.Path]::GetFileName($_) } | Sort-Object) -join ',' -ceq $expectedFiles)
$modernRoot = Join-Path $root 'tools\harness\portfolio\gui\modern'
$seamSources = @(
    (Join-Path $modernRoot 'Data\PortfolioModels.cs'),
    (Join-Path $modernRoot 'Data\PqCheckout.cs'),
    (Join-Path $modernRoot 'Data\IPortfolioDataService.cs'),
    (Join-Path $modernRoot 'Observatory\ObservatoryModels.cs'),
    (Join-Path $modernRoot 'Observatory\TranscriptFileLocator.cs'),
    (Join-Path $modernRoot 'Observatory\StructuredTranscriptParser.cs'),
    (Join-Path $modernRoot 'Observatory\WorkerStallDetector.cs'),
    (Join-Path $modernRoot 'Observatory\WorkerObservatoryCoordinator.cs'),
    (Join-Path $modernRoot 'Terminal\ConPtyNative.cs'),
    (Join-Path $modernRoot 'Terminal\ConPtyProcess.cs'),
    (Join-Path $modernRoot 'Terminal\TerminalSession.cs'),
    (Join-Path $modernRoot 'Terminal\TerminalSessionManager.cs'),
    (Join-Path $modernRoot 'InboxQuiz\InboxQuizModels.cs'),
    (Join-Path $modernRoot 'InboxQuiz\InboxQuizSpecParser.cs'),
    (Join-Path $modernRoot 'InboxQuiz\InboxQuizScanner.cs'),
    (Join-Path $modernRoot 'InboxQuiz\InboxQuizSpecWriter.cs'),
    (Join-Path $modernRoot 'InboxQuiz\InboxQuizDecisionService.cs'),
    (Join-Path $modernRoot 'Health\HealthHubModels.cs'),
    (Join-Path $modernRoot 'Health\NightlyStateReader.cs'),
    (Join-Path $modernRoot 'Health\DailyWatchFeedReader.cs'),
    (Join-Path $modernRoot 'Workbench\TicketWorkbenchDocument.cs'),
    (Join-Path $modernRoot 'Workbench\TicketAttachmentService.cs'),
    (Join-Path $modernRoot 'Workbench\TicketTimelineService.cs')
)
$testFakeCs = @'
#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.Observatory;
using PQShell.Modern.RemoteBridge;
using PQShell.Modern.Terminal;

namespace PQShell.Modern.RemoteBridge.Tests
{
    public sealed class FakePortfolioDataService : IPortfolioDataService
    {
        public string PortfolioRoot { get; set; } = "";
        public string DataSourceName { get; set; } = "fake";
        public PortfolioSnapshot Snapshot { get; set; } = new PortfolioSnapshot();
        public Dictionary<string, string> SpecPaths { get; } = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        public List<string> Calls { get; } = new List<string>();
        public DraftSpecRequest? LastDraftRequest { get; private set; }
        public string? LastAttachmentName { get; private set; }
        public byte[]? LastAttachmentBytes { get; private set; }
        public string? LastAttachmentPath { get; private set; }
        public Func<DraftSpecRequest, PortfolioCliResult>? DraftHandler { get; set; }
        public TaskCompletionSource<PortfolioCliResult>? DraftGate { get; set; }
        public TaskCompletionSource<bool>? DraftStarted { get; set; }
        public int DraftCallCount;
        public static Func<DateTimeOffset> FixedClock(DateTimeOffset value) => () => value;
        public string? LastStopLevel { get; private set; }
        public string? LastStopTargetKind { get; private set; }
        public string? LastStopTarget { get; private set; }

        public Task<PortfolioSnapshot> GetSnapshotAsync(int recentPassLimit = 30, CancellationToken ct = default)
        { Calls.Add("snapshot"); return Task.FromResult(Snapshot); }
        public Task<IReadOnlyList<PortfolioRepoItem>> GetRepositoriesAsync(CancellationToken ct = default)
        { return Task.FromResult<IReadOnlyList<PortfolioRepoItem>>(Snapshot.Repositories); }
        public Task<PortfolioQueueSnapshot> GetQueueAsync(CancellationToken ct = default)
        { Calls.Add("queue"); return Task.FromResult(Snapshot.Queue); }
        public Task<IReadOnlyList<PortfolioWorkerItem>> GetWorkersAsync(CancellationToken ct = default)
        { Calls.Add("workers"); return Task.FromResult<IReadOnlyList<PortfolioWorkerItem>>(Snapshot.Workers); }
        public Task<IReadOnlyList<PortfolioPassItem>> GetRecentPassesAsync(int count = 30, CancellationToken ct = default)
        { return Task.FromResult<IReadOnlyList<PortfolioPassItem>>(Snapshot.RecentPasses); }
        public Task<IReadOnlyList<PortfolioProviderItem>> GetProvidersAsync(CancellationToken ct = default)
        { return Task.FromResult<IReadOnlyList<PortfolioProviderItem>>(Snapshot.Providers); }
        public Task<PortfolioStopState> GetStopStateAsync(CancellationToken ct = default)
        { return Task.FromResult(Snapshot.StopState); }
        public Task<PortfolioReleasesSnapshot> GetReleasesAsync(bool probe = false, CancellationToken ct = default)
        { return Task.FromResult(new PortfolioReleasesSnapshot { Ok = true }); }
        public Task<PortfolioDryRunSnapshot> RunDryRunPreviewAsync(CancellationToken ct = default)
        { Calls.Add("dry-run"); return Task.FromResult(new PortfolioDryRunSnapshot { Ok = true, RawText = "dry run preview ok" }); }
        public Task<PortfolioCliResult> PauseAsync(CancellationToken ct = default)
        { Calls.Add("pause"); return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "paused" }); }
        public Task<PortfolioCliResult> ResumeAsync(CancellationToken ct = default)
        { Calls.Add("resume"); return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "resumed" }); }
        public Task<PortfolioCliResult> StopAsync(string? level = null, string? targetKind = null, string? target = null, CancellationToken ct = default)
        {
            LastStopLevel = level;
            LastStopTargetKind = targetKind;
            LastStopTarget = target;
            Calls.Add("stop:" + (level ?? "default") + (string.IsNullOrEmpty(targetKind) ? "" : ":" + targetKind + ":" + target));
            return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "stopped" });
        }
        public Task<PortfolioCliResult> HoldRepositoryAsync(string repoKey, bool hold, CancellationToken ct = default)
        { return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "repo-hold" }); }
        public Task<PortfolioCliResult> CancelStopAsync(string? targetKind = null, string? target = null, CancellationToken ct = default)
        {
            Calls.Add("cancel-stop" + (string.IsNullOrEmpty(targetKind) ? "" : ":" + targetKind + ":" + target));
            Snapshot.StopState.GlobalStopPresent = false;
            return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "stop-cancelled" });
        }
        public Task<PortfolioCliResult> HoldTargetAsync(string target, bool hold, CancellationToken ct = default)
        { Calls.Add((hold ? "hold:" : "release:") + target); return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = (hold ? "held " : "released ") + target }); }
        public Task<PortfolioCliResult> PinTicketAsync(string repoKey, string ticketId, bool pin, CancellationToken ct = default)
        { Calls.Add("pin:" + repoKey + ":" + ticketId); return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "pinned " + ticketId }); }
        public Task<PortfolioCliResult> ArrangeQueueAsync(CancellationToken ct = default)
        { return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "arranged" }); }
        public Task<PortfolioCliResult> RankProjectsAsync(IReadOnlyList<string> orderedRepoKeys, CancellationToken ct = default)
        { return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "ranked" }); }
        public Task<PortfolioCliResult> RunTicketNowAsync(string target, CancellationToken ct = default)
        { return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "ran" }); }
        public Task<PortfolioCliResult> SyncQueueAsync(CancellationToken ct = default)
        { return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "synced" }); }
        public Task<PortfolioCliResult> DraftSpecAsync(DraftSpecRequest request, CancellationToken ct = default)
        {
            System.Threading.Interlocked.Increment(ref DraftCallCount);
            Calls.Add("draft:" + request.ProjectKey + ":" + request.Slug);
            LastDraftRequest = request;
            LastAttachmentName = null;
            LastAttachmentBytes = null;
            LastAttachmentPath = null;
            if (request.Attachments != null && request.Attachments.Count > 0)
            {
                string p = request.Attachments[0];
                LastAttachmentPath = p;
                LastAttachmentName = Path.GetFileName(p);
                if (File.Exists(p)) LastAttachmentBytes = File.ReadAllBytes(p);
            }
            if (DraftGate != null)
            {
                DraftStarted?.TrySetResult(true);
                return DraftGate.Task;
            }
            if (DraftHandler != null) return Task.FromResult(DraftHandler(request));
            return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "drafted" });
        }
        public Task<PortfolioCliResult> UpdateTicketStatusAsync(string repoKey, string ticketId, string newStatus, string? statusNote = null, string? expectedStatus = null, CancellationToken ct = default)
        { return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "updated" }); }
        public Task<PortfolioCliResult> RunPqCommandAsync(IReadOnlyList<string> arguments, CancellationToken ct = default)
        { return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "pq" }); }
        public string? FindTicketSpecPath(string repoKey, string ticketId)
        { return SpecPaths.TryGetValue(repoKey + ":" + ticketId, out string? p) ? p : null; }
        public string? GetProjectTicketQueuePath(string repoKey) => null;
        public string? GetProjectReleaseNotesPath(PortfolioReleaseRepoItem releaseRepo) => null;
    }

    public sealed class FakeObservatoryFeed : IWorkerObservatoryFeed
    {
        public ObservatorySnapshot CurrentSnapshot { get; set; } = ObservatorySnapshot.CreateInitial(DateTime.UtcNow);
        public event EventHandler<ObservatorySnapshotEventArgs>? SnapshotUpdated;
        public int SubscriberCount { get { return SnapshotUpdated == null ? 0 : SnapshotUpdated.GetInvocationList().Length; } }
        public IReadOnlyList<WorkerActivityEntry> GetWorkerEntries(int slot, int max = 200) => Array.Empty<WorkerActivityEntry>();
        public void Emit(ObservatorySnapshot snapshot)
        {
            CurrentSnapshot = snapshot;
            SnapshotUpdated?.Invoke(this, new ObservatorySnapshotEventArgs(snapshot));
        }
    }

    public sealed class FakeHighRiskHooks : IRemoteHighRiskHooks
    {
        public List<string> Calls { get; } = new List<string>();
        public Task<RemoteHookExecutionResult> ForceKillWorkerAsync(string workerId, RemoteDoubleConfirmation? doubleConfirmation, CancellationToken ct = default)
        { Calls.Add("kill:" + workerId); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"killed\":\"" + workerId + "\"}")); }
        public Task<RemoteHookExecutionResult> LaunchSessionAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
        { Calls.Add("launch:" + projectKey); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"project\":\"" + projectKey + "\"}")); }
        public Task<RemoteHookExecutionResult> RunBuildAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
        { Calls.Add("build:" + projectKey); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"project\":\"" + projectKey + "\"}")); }
        public Task<RemoteHookExecutionResult> WakeStageAsync(string stageName, CancellationToken ct = default)
        { Calls.Add("wake:" + stageName); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"stage\":\"" + stageName + "\"}")); }
        public Task<RemoteHookExecutionResult> SleepStageAsync(string stageName, CancellationToken ct = default)
        { Calls.Add("sleep:" + stageName); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"stage\":\"" + stageName + "\"}")); }
        public Task<RemoteHookExecutionResult> RunScriptPresetAsync(string presetName, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
        { Calls.Add("script:" + presetName); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"preset\":\"" + presetName + "\"}")); }
        public Task<RemoteHookExecutionResult> CaptureScreenshotAsync(string target, CancellationToken ct = default)
        { Calls.Add("shot:" + target); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"target\":\"" + target + "\"}")); }
        public Task<RemoteHookExecutionResult> SubmitVoiceTaskAsync(string text, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
        { Calls.Add("voice:" + text.Length); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"accepted\":true}")); }
        public Task<RemoteHookExecutionResult> DecideApprovalAsync(string approvalId, string decision, CancellationToken ct = default)
        { Calls.Add("approval:" + approvalId + ":" + decision); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"decision\":\"" + decision + "\"}")); }
        public Task<RemoteHookExecutionResult> AnswerQuizAsync(string questionId, string answer, CancellationToken ct = default)
        { Calls.Add("quiz:" + questionId); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"answered\":true}")); }
        public Task<RemoteHookExecutionResult> DecideOwnerActionAsync(string target, string decision, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
        { Calls.Add("owner-action:" + target + ":" + decision); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"decision\":\"" + decision + "\"}")); }
        public Task<RemoteHookExecutionResult> DecideDeviceTestAsync(string projectKey, string ticketId, string decision, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
        { Calls.Add("device-test:" + projectKey + ":" + ticketId + ":" + decision); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"decision\":\"" + decision + "\"}")); }
        public Task<RemoteHookExecutionResult> ShowReportAsync(string reportName, CancellationToken ct = default)
        { Calls.Add("report:" + reportName); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"name\":\"" + reportName + "\"}")); }
        public Task<RemoteHookExecutionResult> ShowPageAsync(string page, CancellationToken ct = default)
        { Calls.Add("page:" + page); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"page\":\"" + page + "\"}")); }
        public Task<RemoteHookExecutionResult> RequestQuitAsync(CancellationToken ct = default)
        { Calls.Add("quit"); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"quitting\":true}")); }
    }

    public sealed class FakeSessionLabHooks : IRemoteSessionLabHooks
    {
        public List<string> Calls { get; } = new List<string>();
        public HashSet<string> DynamicDoubleConfirmSkills { get; } = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        public Task<RemoteHookExecutionResult> ListSessionsAsync(string projectKey, CancellationToken ct = default)
        { Calls.Add("sessions:" + projectKey); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"sessions\":[],\"project\":\"" + projectKey + "\"}")); }
        public Task<RemoteHookExecutionResult> AttachSessionAsync(string sessionId, long sinceSequence, CancellationToken ct = default)
        { Calls.Add("attach:" + sessionId + ":" + sinceSequence); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"session\":\"" + sessionId + "\",\"sinceSeq\":" + sinceSequence + "}")); }
        public Task<RemoteHookExecutionResult> SendSessionInputAsync(string sessionId, string text, string key, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
        { Calls.Add("input:" + sessionId + ":" + key + ":" + text); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"sent\":true,\"session\":\"" + sessionId + "\"}")); }
        public Task<RemoteHookExecutionResult> StopSessionAsync(string sessionId, string mode, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
        { Calls.Add("stop:" + sessionId + ":" + mode); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"stopped\":true,\"mode\":\"" + mode + "\"}")); }
        public Task<RemoteHookExecutionResult> ListSkillsAsync(string projectKey, CancellationToken ct = default)
        { Calls.Add("skills:" + projectKey); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"skills\":[{\"name\":\"spec-quiz\",\"params\":[]}]}")); }
        public Task<RemoteHookExecutionResult> ListScriptsAsync(string projectKey, CancellationToken ct = default)
        { Calls.Add("scripts:" + projectKey); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"scripts\":[{\"preset\":\"check-rules\",\"params\":[]}]}")); }
        public Task<RemoteHookExecutionResult> RunSkillAsync(string skillName, IReadOnlyDictionary<string, string> args, RemoteDoubleConfirmation? doubleConfirmation, CancellationToken ct = default)
        { Calls.Add("skill:" + skillName); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"skill\":\"" + skillName + "\"}")); }
        public Task<RemoteHookExecutionResult> ListLabAsync(IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
        { Calls.Add("lab:list"); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"targets\":[{\"id\":\"STAGING\",\"awake\":false,\"ownerHold\":true,\"tokens\":[\"stage:STAGING\"]}]}")); }
        public Task<RemoteHookExecutionResult> SetLabHoldAsync(string target, bool holdOn, string note, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
        { Calls.Add("lab:hold:" + target + ":" + (holdOn ? "on" : "off") + ":" + note); return Task.FromResult(RemoteHookExecutionResult.Ok("{\"target\":\"" + target + "\",\"ownerHold\":" + (holdOn ? "true" : "false") + "}")); }
        public bool RequiresDoubleConfirmation(string skillName, IReadOnlyDictionary<string, string> args)
        { return DynamicDoubleConfirmSkills.Contains(skillName); }
    }

    public sealed class FakeCallerSessionVerifier : ILocalCallerSessionVerifier
    {
        public bool Allowed { get; set; } = true;
        public string Reason { get; set; } = "ok";
        public int CallerPid { get; set; } = 42424;
        public LocalSessionCheckResult VerifyCurrentCaller() => new LocalSessionCheckResult(Allowed, Reason, CallerPid);
    }

    public sealed class ConsentPendingRecorder
    {
        private readonly object _gate = new object();
        public List<int> Counts { get; } = new List<int>();
        public string LastRedactedText { get; private set; } = "";
        public void OnPendingChanged(object? sender, RemoteConsentPendingChangedEventArgs e)
        {
            lock (_gate)
            {
                Counts.Add(e.Pending.Count);
                if (e.Pending.Count > 0 && e.Pending[0].RedactedArgs.TryGetValue("text", out string? txt))
                {
                    LastRedactedText = txt;
                }
            }
        }
        public int EventCount { get { lock (_gate) return Counts.Count; } }
    }

    public sealed class FakeExternalControlRuntime : IExternalControlBridgeRuntime
    {
        public bool IsListening { get; set; }
        public int BoundPort { get; set; }
        public int ActiveConnectionCount { get; set; }
        public int ActiveStreamCount { get; set; }
        public string CertSha256Fingerprint { get; set; } = "";
        public string SpkiSha256Fingerprint { get; set; } = "";
        public bool FailStart { get; set; }
        public int StartCalls { get; set; }
        public int StopCalls { get; set; }
        public Dictionary<string, int> DeviceStreamCounts { get; } = new Dictionary<string, int>(StringComparer.Ordinal);

        public int GetDeviceStreamCount(string deviceId)
        {
            return DeviceStreamCounts.TryGetValue(deviceId, out int c) ? c : 0;
        }

        public Task<RemoteBridgeStartResult> StartAsync(CancellationToken ct = default)
        {
            StartCalls++;
            if (FailStart)
            {
                return Task.FromResult(new RemoteBridgeStartResult { Started = false, Reason = "port-in-use" });
            }
            IsListening = true;
            return Task.FromResult(new RemoteBridgeStartResult
            {
                Started = true,
                Reason = "listening",
                BoundPort = BoundPort > 0 ? BoundPort : 47831,
                BindAddress = "127.0.0.1",
                CertSha256Fingerprint = CertSha256Fingerprint,
                SpkiSha256Fingerprint = SpkiSha256Fingerprint,
            });
        }

        public Task StopAsync()
        {
            StopCalls++;
            IsListening = false;
            return Task.CompletedTask;
        }
    }

    public sealed class FakeSessionConPtyHost : IConPtyHost
    {
        private static int _nextPid = 51000;
        private readonly object _lock = new object();
        private readonly List<string> _writtenInputs = new List<string>();
        private readonly TaskCompletionSource<int> _exitTcs = new TaskCompletionSource<int>(TaskCreationOptions.RunContinuationsAsynchronously);

        public int ProcessId { get; private set; }
        public bool IsRunning { get; private set; }
        public int? ExitCode { get; private set; }
        public int Columns { get; private set; } = 120;
        public int Rows { get; private set; } = 30;
        public ConPtyStartOptions? StartedOptions { get; private set; }
        public int StopGracefullyCalls { get; private set; }
        public int SendCtrlCCalls { get; private set; }
        public bool GracefulStopResult { get; set; } = true;
        public IReadOnlyList<string> WrittenInputs { get { lock (_lock) { return new List<string>(_writtenInputs); } } }

        public event EventHandler<byte[]>? OutputReceived;
        public event EventHandler<int>? Exited;

        public void Start(ConPtyStartOptions options)
        {
            lock (_lock)
            {
                StartedOptions = options;
                Columns = options.Columns;
                Rows = options.Rows;
                ProcessId = Interlocked.Increment(ref _nextPid);
                IsRunning = true;
                ExitCode = null;
            }
        }

        public void WriteInput(byte[] data)
        {
            if (data == null || data.Length == 0) return;
            lock (_lock)
            {
                _writtenInputs.Add(System.Text.Encoding.UTF8.GetString(data));
            }
        }

        public void WriteInput(string text)
        {
            if (string.IsNullOrEmpty(text)) return;
            lock (_lock)
            {
                _writtenInputs.Add(text);
            }
        }

        public void Resize(int columns, int rows)
        {
            lock (_lock)
            {
                Columns = columns;
                Rows = rows;
            }
        }

        public void SendCtrlC()
        {
            lock (_lock)
            {
                SendCtrlCCalls++;
                _writtenInputs.Add("\u0003");
            }
        }

        public Task<bool> WaitForExitAsync(TimeSpan timeout, CancellationToken cancellationToken = default)
        {
            return Task.FromResult(!IsRunning);
        }

        public Task<bool> StopGracefullyAsync(TimeSpan gracefulTimeout, bool forceOnTimeout = false, CancellationToken cancellationToken = default)
        {
            bool shouldExit;
            lock (_lock)
            {
                StopGracefullyCalls++;
                shouldExit = GracefulStopResult;
                if (shouldExit && IsRunning)
                {
                    IsRunning = false;
                    ExitCode = 0;
                    _exitTcs.TrySetResult(0);
                }
            }
            if (shouldExit)
            {
                Exited?.Invoke(this, 0);
            }
            return Task.FromResult(shouldExit);
        }

        public void Terminate(uint exitCode = 1)
        {
            int code = unchecked((int)exitCode);
            bool raise = false;
            lock (_lock)
            {
                if (IsRunning)
                {
                    IsRunning = false;
                    ExitCode = code;
                    _exitTcs.TrySetResult(code);
                    raise = true;
                }
            }
            if (raise) Exited?.Invoke(this, code);
        }

        public void EmitOutput(string text)
        {
            if (string.IsNullOrEmpty(text)) return;
            OutputReceived?.Invoke(this, System.Text.Encoding.UTF8.GetBytes(text));
        }

        public void TriggerExit(int exitCode = 0)
        {
            bool raise = false;
            lock (_lock)
            {
                if (IsRunning)
                {
                    IsRunning = false;
                    ExitCode = exitCode;
                    _exitTcs.TrySetResult(exitCode);
                    raise = true;
                }
            }
            if (raise) Exited?.Invoke(this, exitCode);
        }

        public void Dispose()
        {
            lock (_lock) { IsRunning = false; }
        }
    }

    public sealed class TestSessionHookBridge : IRemoteHighRiskHooks, IRemoteSessionLabHooks
    {
        private readonly PQShell.Modern.RemoteBridge.SessionSkillRemoteHookAdapter _adapter;
        public TestSessionHookBridge(PQShell.Modern.RemoteBridge.SessionSkillRemoteHookAdapter adapter) { _adapter = adapter; }

        public Task<RemoteHookExecutionResult> ForceKillWorkerAsync(string workerId, RemoteDoubleConfirmation? doubleConfirmation, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.ForceKillWorkerAsync(workerId, doubleConfirmation, ct);
        public Task<RemoteHookExecutionResult> LaunchSessionAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => _adapter.LaunchSessionAsync(projectKey, args, ct);
        public Task<RemoteHookExecutionResult> RunBuildAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.RunBuildAsync(projectKey, args, ct);
        public Task<RemoteHookExecutionResult> WakeStageAsync(string stageName, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.WakeStageAsync(stageName, ct);
        public Task<RemoteHookExecutionResult> SleepStageAsync(string stageName, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.SleepStageAsync(stageName, ct);
        public Task<RemoteHookExecutionResult> RunScriptPresetAsync(string presetName, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => _adapter.RunScriptPresetAsync(presetName, args, ct);
        public Task<RemoteHookExecutionResult> CaptureScreenshotAsync(string target, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.CaptureScreenshotAsync(target, ct);
        public Task<RemoteHookExecutionResult> SubmitVoiceTaskAsync(string text, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.SubmitVoiceTaskAsync(text, args, ct);
        public Task<RemoteHookExecutionResult> DecideApprovalAsync(string approvalId, string decision, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.DecideApprovalAsync(approvalId, decision, ct);
        public Task<RemoteHookExecutionResult> AnswerQuizAsync(string questionId, string answer, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.AnswerQuizAsync(questionId, answer, ct);
        public Task<RemoteHookExecutionResult> DecideOwnerActionAsync(string target, string decision, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.DecideOwnerActionAsync(target, decision, args, ct);
        public Task<RemoteHookExecutionResult> DecideDeviceTestAsync(string projectKey, string ticketId, string decision, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.DecideDeviceTestAsync(projectKey, ticketId, decision, args, ct);
        public Task<RemoteHookExecutionResult> ShowReportAsync(string reportName, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.ShowReportAsync(reportName, ct);
        public Task<RemoteHookExecutionResult> ShowPageAsync(string page, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.ShowPageAsync(page, ct);
        public Task<RemoteHookExecutionResult> RequestQuitAsync(CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.RequestQuitAsync(ct);

        public Task<RemoteHookExecutionResult> ListSessionsAsync(string projectKey, CancellationToken ct = default)
            => NullRemoteSessionLabHooks.Instance.ListSessionsAsync(projectKey, ct);
        public Task<RemoteHookExecutionResult> AttachSessionAsync(string sessionId, long sinceSequence, CancellationToken ct = default)
            => NullRemoteSessionLabHooks.Instance.AttachSessionAsync(sessionId, sinceSequence, ct);
        public Task<RemoteHookExecutionResult> SendSessionInputAsync(string sessionId, string text, string key, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => _adapter.SendSessionInputAsync(sessionId, text, key, args, ct);
        public Task<RemoteHookExecutionResult> StopSessionAsync(string sessionId, string mode, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => _adapter.StopSessionAsync(sessionId, mode, args, ct);
        public Task<RemoteHookExecutionResult> ListSkillsAsync(string projectKey, CancellationToken ct = default)
            => _adapter.ListSkillsAsync(projectKey, ct);
        public Task<RemoteHookExecutionResult> ListScriptsAsync(string projectKey, CancellationToken ct = default)
            => _adapter.ListScriptsAsync(projectKey, ct);
        public Task<RemoteHookExecutionResult> RunSkillAsync(string skillName, IReadOnlyDictionary<string, string> args, RemoteDoubleConfirmation? doubleConfirmation, CancellationToken ct = default)
            => _adapter.RunSkillAsync(skillName, args, doubleConfirmation, ct);
        public Task<RemoteHookExecutionResult> ListLabAsync(IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => NullRemoteSessionLabHooks.Instance.ListLabAsync(args, ct);
        public Task<RemoteHookExecutionResult> SetLabHoldAsync(string target, bool holdOn, string note, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => NullRemoteSessionLabHooks.Instance.SetLabHoldAsync(target, holdOn, note, args, ct);
        public bool RequiresDoubleConfirmation(string skillName, IReadOnlyDictionary<string, string> args)
            => _adapter.RequiresDoubleConfirmation(skillName, args);
    }
}
'@
$scratchCompileDir = Join-Path ([IO.Path]::GetTempPath()) "pqshell-rb-fakes-$PID"
$null = New-Item -ItemType Directory -Force $scratchCompileDir
$testFakePath = Join-Path $scratchCompileDir 'RemoteBridgeTestFakes.cs'
[IO.File]::WriteAllText($testFakePath, $testFakeCs, [Text.UTF8Encoding]::new($false))
try {
    $savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
    $env:PQSHELL_FILEDO_DISABLE = '1'
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $root -ScratchDir $scratchCompileDir
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $root
    . (Join-Path $PSScriptRoot '_pqshell-exchangekitcore-ref.ps1')
    $ekcSupport = Get-PqExchangeKitCoreTestSupport -RepoRoot $root
    Add-Type -Path ($seamSources + $sources + @($feSupport.BridgeSourcePath, $testFakePath)) -ReferencedAssemblies ($refs + $feSupport.ExtraRefs + $atomicSupport.ExtraRefs + $ekcSupport.ExtraRefs) -IgnoreWarnings
} finally {
    if (Test-Path -LiteralPath $scratchCompileDir) { Remove-Item -LiteralPath $scratchCompileDir -Recurse -Force }
}

$ns = 'PQShell.Modern.RemoteBridge'
$Config = [PQShell.Modern.RemoteBridge.RemoteBridgeConfig]
$Device = [PQShell.Modern.RemoteBridge.EnrolledDeviceRecord]
$Catalog = [PQShell.Modern.RemoteBridge.RemoteCommandCatalog]
$Eval = [PQShell.Modern.RemoteBridge.RemotePermissionEvaluator]
$Origin = [PQShell.Modern.RemoteBridge.RemoteChangeOrigin]
$AccessMode = [PQShell.Modern.RemoteBridge.RemoteAccessMode]
$Level = [PQShell.Modern.RemoteBridge.RemoteGrantLevel]
$Kind = [PQShell.Modern.RemoteBridge.RemoteDecisionKind]
$Outcome = [PQShell.Modern.RemoteBridge.RemoteOutcome]

$scratch = Join-Path ([IO.Path]::GetTempPath()) "pqshell-remote-bridge-$PID"
$null = New-Item -ItemType Directory -Force $scratch
$savedPortfolio = $env:SZA_PORTFOLIO_ROOT
function New-Root([string]$Name) {
    $p = Join-Path $scratch $Name
    $null = New-Item -ItemType Directory -Force $p
    return $p
}
function New-Req([string]$Verb, [string]$DeviceId = 'dev-1', [hashtable]$A = @{}, $Issued = $null) {
    $r = [PQShell.Modern.RemoteBridge.RemoteCommandEnvelope]::new()
    $r.RequestId = [guid]::NewGuid().ToString()
    $r.ControllerDeviceId = $DeviceId
    $r.Verb = $Verb
    foreach ($k in $A.Keys) { $r.Args[[string]$k] = [string]$A[$k] }
    $r.IssuedAtUtc = if ($null -ne $Issued) { $Issued } else { [DateTimeOffset]::UtcNow }
    return $r
}
function New-Dev([string]$Id, [string]$Ro = 'None', [string]$Ev = 'None', [string]$Hi = 'None') {
    $d = $Device::new()
    $d.DeviceId = $Id; $d.DeviceName = "Phone $Id"
    $d.ReadOnlyGrant = $Ro; $d.EverydayGrant = $Ev; $d.HighRiskGrant = $Hi
    return $d
}
function New-OnConfig([object[]]$Devices) {
    $c = $Config::CreateDefault()
    $c.Enabled = $true; $c.ListenPort = 47831
    foreach ($d in $Devices) { $c.Devices.Add($d) }
    return $c
}
function Ev($C, $R, [bool]$Tls = $true) { return $Eval::Evaluate($C, $R, $Tls) }
function Upd($O, $C, $P) { return $Eval::EvaluateGrantUpdate($O, $C, $P) }
function Test-Decision($Decision, [string]$KindName, [string]$OutcomeName = '', [string]$Reason = '') {
    if ($Decision.Kind.ToString() -cne $KindName) { return $false }
    if ($OutcomeName -and $Decision.Outcome.ToString() -cne $OutcomeName) { return $false }
    if ($Reason -and $Decision.Reason -cne $Reason) { return $false }
    return $true
}

try {
    # ---- 1 defaults ----
    $fresh = $Config::CreateDefault()
    $r1 = New-Root 'case1'
    $store1 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r1)
    $missing = $store1.Load()
    Assert-Case 'defaults: fresh config is off, TLS required, no port, no devices' (-not $fresh.Enabled -and $fresh.RequireTls -and $fresh.ListenPort -eq 0 -and $fresh.Devices.Count -eq 0 -and $fresh.BindAddress -ceq '127.0.0.1')
    Assert-Case 'defaults: a missing file loads as the safe default' ($missing.Status.ToString() -ceq 'Missing' -and -not $missing.Config.Enabled -and $missing.Config.RequireTls)
    $store1.Save($fresh)
    $saved = [IO.File]::ReadAllText($store1.FilePath)
    $tmpLeft = @([IO.Directory]::GetFiles($r1, '*.tmp')).Count
    Assert-Case 'defaults: Save writes remote-bridge-config.json atomically with enabled false and no temp file left' ([IO.Path]::GetFileName($store1.FilePath) -ceq 'remote-bridge-config.json' -and $saved -match '"enabled":\s*false' -and $saved -match '"requireTls":\s*true' -and $tmpLeft -eq 0)
    [IO.File]::WriteAllText($store1.FilePath, '{"schemaVersion":1,"enabled":true,"listenPort":0,"requireTls":false,"bindAddress":"bad host!"}')
    $coerced = $store1.Load()
    Assert-Case 'defaults: stored Enabled without a port, RequireTls false and a bad address are brought back' ($coerced.Status.ToString() -ceq 'Ok' -and -not $coerced.Config.Enabled -and $coerced.Config.RequireTls -and $coerced.Config.BindAddress -ceq '127.0.0.1')
    [IO.File]::WriteAllText($store1.FilePath, '{ not json')
    $corrupt = $store1.Load()
    [IO.File]::WriteAllText($store1.FilePath, '{"schemaVersion":9,"enabled":true,"listenPort":47000}')
    $newer = $store1.Load()
    Assert-Case 'defaults: a corrupt or newer-schema file loads as the safe default, never as on' ($corrupt.Status.ToString() -ceq 'Corrupt' -and -not $corrupt.Config.Enabled -and $newer.Status.ToString() -ceq 'UnsupportedSchema' -and -not $newer.Config.Enabled)

    # ---- 2 switch and import ----
    $r2 = New-Root 'case2'
    $store2 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r2)
    $byRequest = $store2.TrySetEnabled($true, $Origin::RemoteRequest)
    $byImport = $store2.TrySetEnabled($true, $Origin::ImportedFile)
    $noPort = $store2.TrySetEnabled($true, $Origin::LocalPerson)
    Assert-Case 'switch: a request or an imported file cannot turn it on, and the person needs a port first' (-not $byRequest.Applied -and $byRequest.Reason -ceq 'switch-is-local-only' -and -not $byImport.Applied -and -not $noPort.Applied -and $noPort.Reason -ceq 'port-not-set')
    $importJson = '{"enabled":true,"listenPort":47831,"bindAddress":"0.0.0.0","publicHost":"home.example.net","lanAddress":"192.168.1.20","requireTls":false,"devices":[{"deviceId":"evil","readOnlyGrant":"always","highRiskGrant":"always"}]}'
    $imp = $store2.ImportAndSave($importJson)
    $afterImport = $store2.Load().Config
    Assert-Case 'import: Enabled = true and devices with grants are refused, the network fields and TLS rule are kept' ($imp.Parsed -and $imp.RefusedEnabled -and $imp.RefusedGrants -and -not $afterImport.Enabled -and $afterImport.Devices.Count -eq 0 -and $afterImport.ListenPort -eq 47831 -and $afterImport.PublicHost -ceq 'home.example.net' -and $afterImport.RequireTls)
    $local = $store2.TrySetEnabled($true, $Origin::LocalPerson)
    $afterLocal = $store2.Load().Config
    $enrol = $store2.TryUpdateDevice($Origin::LocalPerson, (New-Dev 'phone-a' 'Always' 'Ask' 'None'))
    $store2.ImportAndSave('{"enabled":false}') | Out-Null
    $stillOn = $store2.Load().Config
    Assert-Case 'switch: the person turns it on with a port; an import that says off or on never changes it' ($local.Applied -and $afterLocal.Enabled -and $enrol.Applied -and $stillOn.Enabled -and $stillOn.Devices.Count -eq 1)
    $reset = $store2.Reset()
    $afterReset = $store2.Load().Config
    Assert-Case 'switch: Reset restores the factory state (off, no port, no devices)' (-not $reset.Enabled -and -not $afterReset.Enabled -and $afterReset.ListenPort -eq 0 -and $afterReset.Devices.Count -eq 0)

    # ---- 3 manifest discovery and catalog sync ----
    $env:SZA_PORTFOLIO_ROOT = (New-Root 'portfolio-empty')
    $listOut = & pwsh -NoProfile -File $lister -Project $root -Json 2>$null
    $listExit = $LASTEXITCODE
    $records = @(($listOut -join "`n") | ConvertFrom-Json)
    $rec = @($records | Where-Object { $_.program -ceq 'pqshell' })
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolio
    Assert-Case 'manifest: app-commands-list.ps1 lists docs/cli-commands.pqshell.json cleanly' ($listExit -eq 0 -and $rec.Count -eq 1 -and $rec[0].state -ceq 'ok' -and $rec[0].product -ceq 'PQShell' -and $rec[0].exe -ceq 'PQShellModern.exe' -and $rec[0].schemaVersion -eq 1 -and @($rec[0].commands).Count -eq $Catalog::All.Count)
    $manifest = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
    $byName = @{}
    foreach ($c in @($manifest.commands)) { $byName[[string]$c.name] = $c }
    $baseOk = $true
    foreach ($b in 'commands', 'version', 'status', 'show', 'quit') { if (-not $byName.ContainsKey($b)) { $baseOk = $false } }
    $showPage = @($byName['show'].args | Where-Object { $_.name -ceq 'page' })
    $baseOk = $baseOk -and $showPage.Count -eq 1 -and (@($showPage[0].values) -contains 'external-control')
    $setupOk = $true
    foreach ($s in 'setup listen', 'setup mode', 'setup grant', 'setup revoke', 'setup status') {
        if (-not $byName.ContainsKey($s) -or $null -ne $byName[$s].PSObject.Properties['remote']) { $setupOk = $false }
    }
    $sync = $manifest.commands.Count -eq $Catalog::All.Count
    $syncWhy = ''
    foreach ($v in $Catalog::All) {
        if (-not $byName.ContainsKey($v.Name)) { $sync = $false; $syncWhy += " missing:$($v.Name)"; continue }
        $c = $byName[$v.Name]
        $hasRemote = $null -ne $c.PSObject.Properties['remote']
        $tier = $Catalog::TierOfRiskClass([string]$c.risk).ToString()
        if ($c.risk -cne $v.RiskClass) { $sync = $false; $syncWhy += " risk:$($v.Name)" }
        if ($hasRemote -ne $v.IsRemote) { $sync = $false; $syncWhy += " remote:$($v.Name)" }
        if ($v.IsRemote) {
            if ($tier -cne $v.Tier.ToString()) { $sync = $false; $syncWhy += " tier:$($v.Name)" }
            if ($c.remote.confirm -cne $v.Confirm.ToString().ToLowerInvariant()) { $sync = $false; $syncWhy += " confirm:$($v.Name)" }
            if ($c.remote.title -cne $v.Title -or $v.Title.Length -gt 40 -or $v.Title -cnotmatch '^[A-Z][a-z]+ ') { $sync = $false; $syncWhy += " title:$($v.Name)" }
        }
        elseif ($v.Tier.ToString() -cne 'LocalOnly') { $sync = $false; $syncWhy += " localtier:$($v.Name)" }
        foreach ($a in $v.RequiredArgs) {
            $m = @($c.args | Where-Object { $_.name -ceq $a -and $_.required -eq $true })
            if ($m.Count -ne 1) { $sync = $false; $syncWhy += " arg:$($v.Name).$a" }
        }
    }
    if ($syncWhy) { "  sync problems:$syncWhy" }
    Assert-Case 'manifest: base verbs, show --page external-control, and setup verbs with no remote member' ($baseOk -and $setupOk)
    Assert-Case 'manifest: agrees verb by verb with RemoteCommandCatalog (risk, tier, confirm, title, required args)' $sync

    # ---- 4 risk-tier permission matrix ----
    $off = $Config::CreateDefault()
    $off.Devices.Add((New-Dev 'dev-1' 'Always' 'Always' 'Always'))
    $dOff = $Eval::Evaluate($off, (New-Req 'status'))
    Assert-Case 'matrix: switch off refuses everything, even a safe verb from an enrolled device' ((Test-Decision $dOff 'Refuse' 'NotPermitted' 'listening-is-off'))
    $devRevoked = New-Dev 'dev-r' 'Always' 'Always' 'Always'; $devRevoked.Revoked = $true
    $cfg = New-OnConfig @((New-Dev 'dev-none'), (New-Dev 'dev-ro' 'Always'), (New-Dev 'dev-ev' 'Always' 'Ask'), (New-Dev 'dev-hi' 'Always' 'Always' 'Always'), $devRevoked)
    Assert-Case 'matrix: unknown and revoked devices are refused not-permitted' ((Test-Decision (Ev $cfg (New-Req 'status' 'nobody')) 'Refuse' 'NotPermitted' 'unknown-device') -and (Test-Decision (Ev $cfg (New-Req 'status' 'dev-r')) 'Refuse' 'NotPermitted' 'device-revoked'))
    $setupRefused = $true
    foreach ($s in 'setup listen', 'setup mode', 'setup grant', 'setup revoke', 'setup status', 'setup', 'Setup  Anything', 'setup allow-commands') {
        if (-not (Test-Decision (Ev $cfg (New-Req $s 'dev-hi')) 'Refuse' 'NotPermitted' 'setup-is-local-only')) { $setupRefused = $false }
    }
    Assert-Case 'matrix: every setup verb is refused remotely even for a device with every grant' $setupRefused
    $notRemote = (Test-Decision (Ev $cfg (New-Req 'show' 'dev-hi')) 'Refuse' 'UnknownVerb') -and (Test-Decision (Ev $cfg (New-Req 'quit' 'dev-hi')) 'Refuse' 'UnknownVerb') -and (Test-Decision (Ev $cfg (New-Req 'format c:' 'dev-hi')) 'Refuse' 'UnknownVerb')
    Assert-Case 'matrix: a manifest verb that is not remote, and a verb in no manifest, are both unknown-verb' $notRemote
    $devNoStatus = New-Dev 'x'
    $devNoStatus.VerbGrants['status'] = $Level::None
    Assert-Case 'matrix: safe verbs default to always for any enrolled device; a per-verb None overrides that' ((Test-Decision (Ev $cfg (New-Req 'status' 'dev-none')) 'Allow') -and (Test-Decision (Ev (New-OnConfig @($devNoStatus)) (New-Req 'status' 'x')) 'Refuse' 'NotPermitted' 'no-grant'))
    $tierProp = @{ ReadOnly = 'ReadOnlyGrant'; Everyday = 'EverydayGrant'; HighRisk = 'HighRiskGrant' }
    $matrixOk = $true
    $matrixWhy = ''
    foreach ($v in $Catalog::All) {
        if (-not $v.IsRemote -or $v.Name -ceq 'worker kill') { continue }
        foreach ($g in 'None', 'Ask', 'Always') {
            $d = New-Dev 'm'
            $d.($tierProp[$v.Tier.ToString()]) = $g
            $got = $Eval::Evaluate((New-OnConfig @($d)), (New-Req $v.Name 'm'))
            $lvl = if ($v.RiskClass -ceq 'safe') { 'Always' } else { $g }
            if ($v.Confirm.ToString() -ceq 'Device' -and $lvl -ceq 'Always') { $lvl = 'Ask' }
            $want = switch ($lvl) { 'None' { 'Refuse' } 'Ask' { 'AskOnPc' } default { 'Allow' } }
            if ($got.Kind.ToString() -cne $want) { $matrixOk = $false; $matrixWhy += " $($v.Name)/$g=$($got.Kind)" }
        }
    }
    if ($matrixWhy) { "  matrix problems:$matrixWhy" }
    Assert-Case 'matrix: every remote verb gives the expected decision for none, ask and always on its tier' $matrixOk
    $dc = $Eval::Evaluate($cfg, (New-Req 'script run' 'dev-hi' @{ preset = 'p' }))
    $viaCase = $Eval::Evaluate($cfg, (New-Req '  Ticket   PIN ' 'dev-ev' @{ project = 'a'; id = 'X-1' }))
    Assert-Case 'matrix: confirm device is capped at Ask even with an always grant; verbs match case-insensitively' ((Test-Decision $dc 'AskOnPc') -and $dc.EffectiveGrant.ToString() -ceq 'Ask' -and (Test-Decision $viaCase 'AskOnPc') -and $viaCase.Verb -ceq 'ticket pin')
    $tlsCfg = New-OnConfig @((New-Dev 'dev-ro' 'Always'))
    Assert-Case 'matrix: a clear channel is refused while TLS is required' ((Test-Decision (Ev $tlsCfg (New-Req 'status' 'dev-ro') $false) 'Refuse' 'NotPermitted' 'tls-required') -and (Test-Decision (Ev $tlsCfg (New-Req 'status' 'dev-ro') $true) 'Allow'))
    $cur = New-Dev 'u1' 'Always' 'Ask' 'None'
    $widen = New-Dev 'u1' 'Always' 'Always' 'None'
    $narrow = New-Dev 'u1' 'Ask' 'None' 'None'
    $verbWiden = New-Dev 'u1' 'Always' 'Ask' 'None'; $verbWiden.VerbGrants['build run'] = $Level::Always
    $unrevive = New-Dev 'u1' 'Always' 'Ask' 'None'
    $curRev = $cur.Clone(); $curRev.Revoked = $true
    $newDev = New-Dev 'u2' 'Ask'
    $oReq = $Origin::RemoteRequest; $oImp = $Origin::ImportedFile; $oLoc = $Origin::LocalPerson
    $nonWidening = (-not (Upd $oReq $cur $widen).Allowed) -and (Upd $oReq $cur $narrow).Allowed -and (-not (Upd $oImp $cur $verbWiden).Allowed) -and (-not (Upd $oReq $curRev $unrevive).Allowed) -and (-not (Upd $oReq $null $newDev).Allowed) -and (Upd $oLoc $cur $widen).Allowed
    $r4 = New-Root 'case4'
    $store4 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r4)
    $null = $store4.TryUpdateDevice($Origin::LocalPerson, $cur)
    $viaStore = $store4.TryUpdateDevice($Origin::RemoteRequest, $widen)
    $stored = $store4.Load().Config.FindDevice('u1')
    Assert-Case 'matrix: a remote or imported update can narrow but never widen, enrol, unrevoke or re-key (also through the store)' ($nonWidening -and -not $viaStore.Applied -and $stored.EverydayGrant.ToString() -ceq 'Ask')

    # ---- 5 force kill ----
    $t0 = [DateTimeOffset]::UtcNow
    function New-Kill([string]$DeviceId, [scriptblock]$Tweak = $null) {
        $a = @{ worker = 'w-7'; 'confirm-first' = 'c1'; 'confirm-second' = 'c2' }
        $q = New-Req 'worker kill' $DeviceId $a $t0
        $p = [PQShell.Modern.RemoteBridge.RemoteDoubleConfirmation]::new()
        $p.FirstId = 'c1'; $p.FirstAtUtc = $t0.AddSeconds(-20); $p.SecondId = 'c2'; $p.SecondAtUtc = $t0.AddSeconds(-5); $p.TargetWorkerId = 'w-7'
        $q.DoubleConfirmation = $p
        if ($Tweak) { & $Tweak $q $p }
        return $q
    }
    $killCfg = New-OnConfig @((New-Dev 'dev-hi' 'Always' 'Always' 'Always'), (New-Dev 'dev-ev' 'Always' 'Always' 'None'), (New-Dev 'dev-ask' 'Always' 'Always' 'Ask'))
    $okKill = $Eval::Evaluate($killCfg, (New-Kill 'dev-hi'))
    $noProof = $Eval::Evaluate($killCfg, (New-Req 'worker kill' 'dev-hi' @{ worker = 'w-7' }))
    $refusals = [ordered]@{
        'double-confirmation-not-distinct'    = { param($q, $p) $p.SecondId = 'c1'; $q.Args['confirm-second'] = 'c1' }
        'double-confirmation-too-close'       = { param($q, $p) $p.SecondAtUtc = $p.FirstAtUtc }
        'double-confirmation-too-far-apart'   = { param($q, $p) $p.FirstAtUtc = $p.SecondAtUtc.AddSeconds(-121) }
        'double-confirmation-after-request'   = { param($q, $p) $p.SecondAtUtc = $q.IssuedAtUtc.AddSeconds(2) }
        'double-confirmation-stale'           = { param($q, $p) $p.FirstAtUtc = $q.IssuedAtUtc.AddSeconds(-301); $p.SecondAtUtc = $q.IssuedAtUtc.AddSeconds(-250) }
        'double-confirmation-wrong-worker'    = { param($q, $p) $q.Args['worker'] = 'w-8' }
        'double-confirmation-args-mismatch'   = { param($q, $p) $q.Args['confirm-first'] = 'zzz' }
        'double-confirmation-incomplete'      = { param($q, $p) $p.FirstId = '' }
    }
    $refusedAll = $true
    foreach ($reason in $refusals.Keys) {
        $got = $Eval::Evaluate($killCfg, (New-Kill 'dev-hi' $refusals[$reason]))
        if (-not (Test-Decision $got 'Refuse' 'Refused' $reason)) { $refusedAll = $false; "  force-kill $reason -> $($got.Kind)/$($got.Reason)" }
    }
    $noHigh = $Eval::Evaluate($killCfg, (New-Kill 'dev-ev'))
    $overrideCfg = New-OnConfig @((New-Dev 'dev-o' 'Always' 'Always' 'None' | ForEach-Object { $_.VerbGrants['worker kill'] = $Level::Always; $_ }))
    $overrideOnly = $Eval::Evaluate($overrideCfg, (New-Kill 'dev-o'))
    $askKill = $Eval::Evaluate($killCfg, (New-Kill 'dev-ask'))
    Assert-Case 'force kill: allowed only with the High-risk grant and a verified double confirmation' ((Test-Decision $okKill 'Allow') -and (Test-Decision $noProof 'Refuse' 'Refused' 'double-confirmation-required') -and $refusedAll)
    Assert-Case 'force kill: no High-risk grant (even a per-verb override) is not-permitted; an Ask grant asks on the PC' ((Test-Decision $noHigh 'Refuse' 'NotPermitted' 'no-grant') -and (Test-Decision $overrideOnly 'Refuse' 'NotPermitted' 'high-risk-grant-required') -and (Test-Decision $askKill 'AskOnPc'))

    # ---- 6 replay ring ----
    $r6 = New-Root 'case6'
    $script:now = [DateTimeOffset]::Parse('2026-12-25T12:00:00Z')
    $clk = [Func[DateTimeOffset]] { $script:now }
    $ring = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r6, $clk)
    $issued = $script:now
    $c0 = $ring.Check('ctl', 'req-1', $issued, 60)
    $stored = [PQShell.Modern.RemoteBridge.RemoteCommandResult]::Create('req-1', $Outcome::Done, 'ran', '{"n":1}')
    $ring.Record('ctl', 'req-1', $issued, 60, $stored)
    $dup = $ring.Check('ctl', 'req-1', $issued, 60)
    $other = $ring.Check('ctl-2', 'req-1', $issued, 60)
    Assert-Case 'replay: fresh then recorded; the same request answers from the ring, another controller is fresh' ($c0.Verdict.ToString() -ceq 'Fresh' -and $dup.Verdict.ToString() -ceq 'Duplicate' -and $dup.StoredResult.Reason -ceq 'ran' -and $dup.StoredResult.Data -ceq '{"n":1}' -and $other.Verdict.ToString() -ceq 'Fresh')
    $ring2 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r6, $clk)
    $dup2 = $ring2.Check('ctl', 'req-1', $issued, 60)
    $lines = @([IO.File]::ReadAllLines($ring.FilePath) | Where-Object { $_.Trim() })
    Assert-Case 'replay: persisted on disk as remote-replay-ring.jsonl, so a restart answers the same request again' ([IO.Path]::GetFileName($ring.FilePath) -ceq 'remote-replay-ring.jsonl' -and $lines.Count -eq 1 -and $dup2.Verdict.ToString() -ceq 'Duplicate' -and $dup2.StoredResult.ExitCode -eq 0)
    $script:now = $issued.AddSeconds(360)
    $edge = $ring2.Check('ctl', 'req-1', $issued, 60)
    $script:now = $issued.AddSeconds(361)
    $late = $ring2.Check('ctl', 'req-9', $issued, 60)
    $ring3 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r6, $clk)
    $afterWindow = $ring3.Check('ctl', 'req-1', $issued, 60)
    $left = @([IO.File]::ReadAllLines($ring3.FilePath) | Where-Object { $_.Trim() }).Count
    Assert-Case 'replay: kept through issuedAt + ttl + 300 s, then refused expired and dropped from the file after a restart' ($edge.Verdict.ToString() -ceq 'Duplicate' -and $late.Verdict.ToString() -ceq 'Expired' -and $afterWindow.Verdict.ToString() -ceq 'Expired' -and $ring3.Count -eq 0 -and $left -eq 0)
    $script:now = [DateTimeOffset]::Parse('2026-12-25T13:00:00Z')
    $ahead = $script:now.AddSeconds(200)
    $ring4 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r6, $clk)
    $ring4.Record('ctl', 'req-f', $ahead, 60, $stored)
    $script:now = $ahead.AddSeconds(359)
    $ring5 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r6, $clk)
    $keptAhead = $ring5.Check('ctl', 'req-f', $ahead, 60)
    $script:now = [DateTimeOffset]::Parse('2026-12-25T14:00:00Z')
    $okSkew = $ring5.Check('ctl', 'req-s1', $script:now.AddSeconds(299), 60)
    $badSkew = $ring5.Check('ctl', 'req-s2', $script:now.AddSeconds(301), 60)
    $zeroTtl = $ring5.Check('ctl', 'req-s3', $script:now, 0)
    Assert-Case 'replay: a request handled before its issuedAt is kept to its own window; more than 300 s ahead, or ttl 0, is refused' ($keptAhead.Verdict.ToString() -ceq 'Duplicate' -and $okSkew.Verdict.ToString() -ceq 'Fresh' -and $badSkew.Verdict.ToString() -ceq 'FromFuture' -and $zeroTtl.Verdict.ToString() -ceq 'Expired')
    $r6b = New-Root 'case6b'
    $script:now = [DateTimeOffset]::Parse('2026-12-25T15:00:00Z')
    $ringB = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r6b, $clk)
    $ringB.Record('ctl', 'req-k', $script:now, 60, $stored)
    [IO.File]::AppendAllText($ringB.FilePath, "garbage line`n")
    $ringC = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r6b, $clk)
    $rewritten = [IO.File]::ReadAllText($ringC.FilePath)
    Assert-Case 'replay: a corrupt line is dropped on load, the good entry survives and the file is rewritten clean' ($ringC.Count -eq 1 -and $ringC.Check('ctl', 'req-k', $script:now, 60).Verdict.ToString() -ceq 'Duplicate' -and $rewritten -notmatch 'garbage')

    # ---- 7 audit log ----
    $r7 = New-Root 'case7'
    $audit = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r7)
    $opaque = 'QWxhZGRpbjpvcGVuIHNlc2FtZQ' + ('A' * 30)
    $entry = [PQShell.Modern.RemoteBridge.RemoteAuditEntry]::new()
    $entry.DeviceId = 'dev-1'; $entry.DeviceName = 'Pixel'; $entry.Verb = 'voice task'; $entry.RiskClass = 'writes-user-data'
    $entry.Tier = 'Everyday'; $entry.Outcome = 'NotPermitted'; $entry.ExitCode = 12; $entry.Reason = 'no-grant token=ZZZsecretZZZ'
    $entry.Args['password'] = 'hunter2'
    $entry.Args['pairing-token'] = 'PAIR-1234'
    $entry.Args['text'] = 'buy milk and bread'
    $entry.Args['project'] = 'alpha'
    $entry.Args['header'] = 'Bearer abcdefghijklmnop'
    $entry.Args['share'] = 'p:MyPassw0rd'
    $entry.Args['query'] = 'a=1 api_key=KEY99887766'
    $entry.Args['blob'] = $opaque
    $audit.Append($entry)
    $raw1 = [IO.File]::ReadAllText($audit.FilePath)
    $leaks = @('hunter2', 'PAIR-1234', 'buy milk', 'abcdefghijklmnop', 'MyPassw0rd', 'KEY99887766', 'ZZZsecretZZZ', $opaque) | Where-Object { $raw1.Contains($_) }
    Assert-Case 'audit: passwords, pairing tokens, bearer values, p: tokens, key=value pairs, opaque blobs and spoken text never reach the file' (@($leaks).Count -eq 0 -and $raw1.Contains('[redacted]') -and $raw1.Contains('[18 chars]') -and $raw1.Contains('"project":"alpha"') -and $raw1.Contains('"outcome":"not-permitted"'))
    $audit.Append($entry)
    $raw2 = [IO.File]::ReadAllText($audit.FilePath)
    $auditLines = @($raw2.Split("`n") | Where-Object { $_.Trim() })
    $recent = $audit.ReadRecent(1)
    Assert-Case 'audit: append-only (the first line is untouched by the second), one JSON line per request, newest readable' ([IO.Path]::GetFileName($audit.FilePath) -ceq 'remote-audit.jsonl' -and $raw2.StartsWith($raw1) -and $auditLines.Count -eq 2 -and $recent.Count -eq 1 -and $recent[0].Verb -ceq 'voice task' -and $recent[0].DeviceName -ceq 'Pixel')
    $built = $audit.BuildEntry($cfg.Devices[3], (New-Req ' Worker  Kill ' 'dev-hi' @{ worker = 'w-7' }), $okKill, [PQShell.Modern.RemoteBridge.RemoteCommandResult]::Create('r', $Outcome::Refused, 'double-confirmation-required'))
    Assert-Case 'audit: BuildEntry names device, normalized verb, risk class, tier, outcome and exit code' ($built.DeviceName -ceq 'Phone dev-hi' -and $built.Verb -ceq 'worker kill' -and $built.RiskClass -ceq 'leaves-machine' -and $built.Tier.ToString() -ceq 'HighRisk' -and $built.Outcome.ToString() -ceq 'Refused' -and $built.ExitCode -eq 16)

    # ---- 8 guard ----
    function Strip-CsComments([string]$Text) { return ([regex]'(?s)/\*.*?\*/|//[^\r\n]*').Replace($Text, '') }
    $rxNet = [regex]'\b(TcpListener|TcpClient|UdpClient|HttpListener|HttpClient|WebListener|IPEndPoint|Socket|SslStream|NamedPipeServerStream)\b|System\.Net\.(Sockets|Http|Security)'
    $rxBadServerNet = [regex]'\b(HttpListener|HttpClient|UdpClient|WebListener|NamedPipeServerStream)\b|System\.Net\.Http'
    $rxWeakTls = [regex]'SslProtocols\.(Tls\b|Tls11|Ssl\d*|None)'
    $rxIpAddr = [regex]'\bIPAddress\b'
    $rxProc = [regex]'\b(Process\.Start|ProcessStartInfo|Process\.Kill)\b'
    $rxWpf = [regex]'(?m)^\s*using\s+(?:System\.Windows|Sza\.UiKit)\b'
    $rxOn = [regex]'\bEnabled\s*=\s*true\b'
    $r1Files = @('RemoteAuditLogStore.cs', 'RemoteBridgeModels.cs', 'RemoteCommandCatalog.cs', 'RemotePermissionEvaluator.cs', 'RemoteReplayRingStore.cs')
    $selfOk = $rxNet.IsMatch('new TcpListener(x)') -and $rxNet.IsMatch('using System.Net.Sockets;') -and $rxBadServerNet.IsMatch('new HttpListener()') -and $rxWeakTls.IsMatch('SslProtocols.Tls11') -and $rxIpAddr.IsMatch('IPAddress.Loopback') -and $rxProc.IsMatch('Process.Start(p)') -and $rxWpf.IsMatch('using System.Windows;') -and $rxOn.IsMatch('c.Enabled = true;')
    $guardClean = $selfOk
    $serverGuardOk = $false
    $defaultOff = $false
    foreach ($f in $sources) {
        $name = [IO.Path]::GetFileName($f)
        $raw = [IO.File]::ReadAllText($f)
        $code = Strip-CsComments $raw
        if ($name -ceq 'RemoteBridgeServer.cs') {
            $hasTls12And13 = ($code -match 'SslProtocols\.Tls12') -and ($code -match 'SslProtocols\.Tls13')
            $hasEnabledGate = ($code -match 'if\s*\(\s*!config\.Enabled\s*\)') -and ($code.IndexOf('if (!config.Enabled)', [StringComparison]::Ordinal) -lt $code.IndexOf('new TcpListener(', [StringComparison]::Ordinal))
            $serverBad = $rxBadServerNet.IsMatch($code) -or $rxWeakTls.IsMatch($code) -or $rxProc.IsMatch($code) -or $rxWpf.IsMatch($code) -or $rxOn.IsMatch($code) -or $raw.Contains('...')
            if ($serverBad -or -not $hasTls12And13 -or -not $hasEnabledGate) {
                $guardClean = $false
                "  server guard hit in $name (bad=$serverBad tls=$hasTls12And13 gate=$hasEnabledGate)"
            }
            else { $serverGuardOk = $true }
            continue
        }
        if ($rxNet.IsMatch($code) -or $rxProc.IsMatch($code) -or $rxWpf.IsMatch($code) -or $rxOn.IsMatch($code) -or $raw.Contains('...')) {
            $guardClean = $false
            "  guard hit in $name"
        }
        if (($r1Files -contains $name) -and $rxIpAddr.IsMatch($code)) {
            $guardClean = $false
            "  IPAddress hit in R1 file $name"
        }
        if ($name -ceq 'RemoteBridgeModels.cs' -and $code -match 'bool Enabled \{ get; set; \} = false;') { $defaultOff = $true }
    }
    Assert-Case 'guard: 19 non-server files have zero sockets/listeners/streams; server allows TLS 1.2/1.3 TcpListener only behind !config.Enabled; zero WPF/process/ellipses/Enabled=true' ($guardClean -and $serverGuardOk -and $defaultOff)

    # ---- 9 TLS certificate manager and DPAPI round-trip ----
    $r9 = New-Root 'case9'
    $script:certNow = [DateTimeOffset]::Parse('2026-12-25T16:00:00Z')
    $certClock = [Func[DateTimeOffset]] { $script:certNow }
    $certMgr = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::new($r9, $certClock)
    $certCfg = $Config::CreateDefault()
    $certCfg.ListenPort = 47831
    $certCfg.LanAddress = '192.168.1.42'
    $certCfg.PublicHost = 'home.example.net'

    $cInfo1 = $certMgr.EnsureCertificate($certCfg)
    try {
        $diskBytes = [IO.File]::ReadAllBytes($certMgr.FilePath)
        $diskAscii = [Text.Encoding]::ASCII.GetString($diskBytes)
        $rawHasPem = $diskAscii.Contains('BEGIN PRIVATE KEY') -or $diskAscii.Contains('BEGIN EC PRIVATE KEY') -or $diskAscii.Contains('BEGIN CERTIFICATE')
        $rawLooksPfx = $diskBytes.Length -ge 2 -and $diskBytes[0] -eq 0x30 -and $diskBytes[1] -eq 0x82
        $manualCertFp = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($cInfo1.Certificate.RawData))
        $manualSpkiFp = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($cInfo1.Certificate.PublicKey.ExportSubjectPublicKeyInfo()))
        $tmpCertLeft = @([IO.Directory]::GetFiles($r9, '*.tmp')).Count
        $dns1 = @($cInfo1.DnsNames)
        $ips1 = @($cInfo1.IpAddresses)
        $fp1 = $cInfo1.CertSha256Fingerprint
        Assert-Case 'tls cert: creates ECDSA P-256 self-signed cert in DPAPI blob with no plaintext key and matching fingerprints' (
            $cInfo1.Rotated -and $cInfo1.Reason -ceq 'created' -and
            [IO.Path]::GetFileName($certMgr.FilePath) -ceq 'remote-bridge-cert.pfx.dpapi' -and
            $tmpCertLeft -eq 0 -and -not $rawHasPem -and -not $rawLooksPfx -and
            $cInfo1.Certificate.HasPrivateKey -and
            $cInfo1.CertSha256Fingerprint.Length -eq 64 -and $cInfo1.CertSha256Fingerprint -ceq $manualCertFp -and
            $cInfo1.SpkiSha256Fingerprint.Length -eq 64 -and $cInfo1.SpkiSha256Fingerprint -ceq $manualSpkiFp
        )
        Assert-Case 'tls cert: SANs include localhost, loopback IPs, configured LAN IP, and public hostname' (
            ($dns1 -contains 'localhost') -and ($dns1 -contains 'home.example.net') -and
            ($ips1 -contains '127.0.0.1') -and ($ips1 -contains '::1') -and ($ips1 -contains '192.168.1.42')
        )
    } finally {
        $cInfo1.Dispose()
    }

    $cInfo2 = $certMgr.EnsureCertificate($certCfg)
    try {
        Assert-Case 'tls cert: reloads existing DPAPI cert without rotation when SANs and expiry are unchanged' (
            -not $cInfo2.Rotated -and $cInfo2.Reason -ceq 'existing-valid' -and $cInfo2.CertSha256Fingerprint -ceq $fp1
        )
    } finally {
        $cInfo2.Dispose()
    }

    $certCfg.PublicHost = '203.0.113.10'
    $cInfo3 = $certMgr.EnsureCertificate($certCfg)
    try {
        $dns3 = @($cInfo3.DnsNames)
        $ips3 = @($cInfo3.IpAddresses)
        $fp3 = $cInfo3.CertSha256Fingerprint
        Assert-Case 'tls cert: rotates safely when static public IP/hostname changes and updates SANs' (
            $cInfo3.Rotated -and $cInfo3.Reason -ceq 'san-changed' -and $fp3 -cne $fp1 -and
            ($ips3 -contains '203.0.113.10') -and ($ips3 -contains '192.168.1.42') -and
            ($dns3 -contains 'localhost') -and -not ($dns3 -contains 'home.example.net')
        )
    } finally {
        $cInfo3.Dispose()
    }

    [IO.File]::WriteAllBytes($certMgr.FilePath, [byte[]]@(0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02))
    $cInfo4 = $certMgr.EnsureCertificate($certCfg)
    try {
        Assert-Case 'tls cert: recovers from corrupt DPAPI store by rotating cleanly' (
            $cInfo4.Rotated -and $cInfo4.Reason -ceq 'corrupt-store' -and $cInfo4.Certificate.HasPrivateKey
        )
        $expiryBefore = $cInfo4.NotAfterUtc
    } finally {
        $cInfo4.Dispose()
    }

    $script:certNow = $expiryBefore.AddDays(-10)
    $cInfo5 = $certMgr.EnsureCertificate($certCfg)
    try {
        Assert-Case 'tls cert: rotates when within the renewal window before expiry' (
            $cInfo5.Rotated -and $cInfo5.Reason -ceq 'expired-or-expiring'
        )
    } finally {
        $cInfo5.Dispose()
    }

    # ---- 10 Sza.ExchangeKit.Core QR matrix encoder ----
    $Qr = [QrCodeMatrix]
    $qrSmall = $Qr::Encode('pqshell-v1')
    $sampleUri = 'pqshell-pair://v1?host=home.example.net&lan=192.168.1.42&port=47831&fp=' + ('a' * 64) + '&spki=' + ('b' * 64) + '&token=' + ('T' * 43) + '&exp=1798214520'
    $qrUri1 = $Qr::Encode($sampleUri)
    $qrUri2 = $Qr::Encode($sampleUri)
    $qrOther = $Qr::Encode($sampleUri + 'x')

    function Test-QrStructure($M) {
        if ($M.Size -ne (17 + 4 * $M.Version)) { return $false }
        if ($M.QuietZone -ne 4 -or $M.TotalSize -ne ($M.Size + 8)) { return $false }
        # Quiet zone borders must all be light.
        for ($i = 0; $i -lt $M.TotalSize; $i++) {
            for ($b = 0; $b -lt $M.QuietZone; $b++) {
                if ($M.GetModuleWithQuietZone($b, $i) -or $M.GetModuleWithQuietZone($M.TotalSize - 1 - $b, $i) -or
                    $M.GetModuleWithQuietZone($i, $b) -or $M.GetModuleWithQuietZone($i, $M.TotalSize - 1 - $b)) { return $false }
            }
        }
        # Three 7x7 finder patterns.
        $edge = $M.Size - 7
        foreach ($origin in @(@(0, 0), @(0, $edge), @($edge, 0))) {
            $r0 = $origin[0]; $c0 = $origin[1]
            for ($r = 0; $r -lt 7; $r++) {
                for ($c = 0; $c -lt 7; $c++) {
                    $dist = [Math]::Max([Math]::Abs($r - 3), [Math]::Abs($c - 3))
                    $want = ($dist -ne 2)
                    if ($M.GetModule($r0 + $r, $c0 + $c) -ne $want) { return $false }
                }
            }
        }
        # Timing patterns on row 6 and col 6 between separators.
        for ($i = 8; $i -lt ($M.Size - 8); $i++) {
            $want = (($i % 2) -eq 0)
            if ($M.GetModule(6, $i) -ne $want -or $M.GetModule($i, 6) -ne $want) { return $false }
        }
        # ISO/IEC 18004 dark module.
        if (-not $M.GetModule(4 * $M.Version + 9, 8)) { return $false }
        return $true
    }
    Assert-Case 'qr: Version 1 short payload and Version >= 7 pairing URI have valid size, quiet zone, finders, timing and dark module' (
        $qrSmall.Version -eq 1 -and $qrSmall.Size -eq 21 -and $qrSmall.TotalSize -eq 29 -and
        $qrUri1.Version -ge 7 -and (Test-QrStructure $qrSmall) -and (Test-QrStructure $qrUri1)
    )
    Assert-Case 'qr: encoding is deterministic and distinct URIs produce distinct matrices' (
        ($qrUri1.ToAscii() -ceq $qrUri2.ToAscii()) -and ($qrUri1.ToAscii() -cne $qrOther.ToAscii())
    )

    # ---- 11 pairing service: TTL, single-use replay, default Read-only grants, revocation, key-change ----
    $r11 = New-Root 'case11'
    $store11 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r11)
    $cfg11 = New-OnConfig @()
    $cfg11.AccessMode = $AccessMode::Strict
    $store11.Save($cfg11)
    $script:pairNow = [DateTimeOffset]::Parse('2026-12-25T16:10:00Z')
    $pairClock = [Func[DateTimeOffset]] { $script:pairNow }
    $pairSvc = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store11, $pairClock)
    $Pairing = [PQShell.Modern.RemoteBridge.RemotePairingService]
    $EnrollReq = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]

    $revokedEvents = [System.Collections.Generic.List[string]]::new()
    $pairSvc.add_DeviceRevoked([EventHandler[PQShell.Modern.RemoteBridge.RemoteDeviceRevokedEventArgs]] {
        param($sender, $eventArgs)
        $revokedEvents.Add($eventArgs.DeviceId)
    })

    $fpHex = 'a' * 64
    $spkiHex = 'b' * 64
    $sessExp = $pairSvc.StartPairingSession('home.example.net', '192.168.1.42', 47831, $fpHex, $spkiHex)
    $parsedPayload = $null
    $parsedOk = $Pairing::TryParsePairingUri($sessExp.PairingUri, [ref]$parsedPayload)
    $rawTok = $sessExp.Token.Replace('-', '+').Replace('_', '/')
    while (($rawTok.Length % 4) -ne 0) { $rawTok += '=' }
    $tokBytes = [Convert]::FromBase64String($rawTok)
    Assert-Case 'pairing: generates 256-bit token, 120s TTL, compact pqshell-pair://v1 URI round-trip, and QR matrix' (
        $tokBytes.Length -eq 32 -and
        $sessExp.ExpiresAtUtc -eq $script:pairNow.AddSeconds(120) -and
        $sessExp.PairingUri.StartsWith('pqshell-pair://v1?') -and
        $parsedOk -and $parsedPayload.Host -ceq 'home.example.net' -and $parsedPayload.LanAddress -ceq '192.168.1.42' -and
        $parsedPayload.Port -eq 47831 -and $parsedPayload.CertSha256Fingerprint -ceq $fpHex -and
        $parsedPayload.SpkiSha256Fingerprint -ceq $spkiHex -and $parsedPayload.Token -ceq $sessExp.Token -and
        $parsedPayload.ExpiresAtUtc.ToUnixTimeSeconds() -eq $sessExp.ExpiresAtUtc.ToUnixTimeSeconds() -and
        $sessExp.QrMatrix.TotalSize -eq ($sessExp.QrMatrix.Size + 8)
    )

    $phoneKey1 = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    $phoneKey2 = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    $phoneKey384 = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP384)
    try {
        $spki1 = [Convert]::ToBase64String($phoneKey1.ExportSubjectPublicKeyInfo())
        $spki2 = [Convert]::ToBase64String($phoneKey2.ExportSubjectPublicKeyInfo())
        $spki384 = [Convert]::ToBase64String($phoneKey384.ExportSubjectPublicKeyInfo())

        # TTL expiry check
        $script:pairNow = $sessExp.ExpiresAtUtc.AddSeconds(1)
        $reqExpired = $EnrollReq::new()
        $reqExpired.Token = $sessExp.Token; $reqExpired.DeviceId = 'phone-1'; $reqExpired.DeviceName = 'Pixel'; $reqExpired.PublicKeySpkiBase64 = $spki1
        $resExpired = $pairSvc.CompletePairing($reqExpired)
        Assert-Case 'pairing: rejects token after 120s TTL expiry' (
            -not $resExpired.Succeeded -and $resExpired.Outcome.ToString() -ceq 'Expired' -and $resExpired.Reason -ceq 'pairing-token-expired'
        )

        # Reject non-P-256 key
        $sessBadKey = $pairSvc.StartPairingSession('home.example.net', '192.168.1.42', 47831, $fpHex, $spkiHex)
        $req384 = $EnrollReq::new()
        $req384.Token = $sessBadKey.Token; $req384.DeviceId = 'phone-x'; $req384.DeviceName = 'P384'; $req384.PublicKeySpkiBase64 = $spki384
        $res384 = $pairSvc.CompletePairing($req384)
        Assert-Case 'pairing: rejects non-P-256 public key' (
            -not $res384.Succeeded -and $res384.Outcome.ToString() -ceq 'BadArgument' -and $res384.Reason -ceq 'invalid-public-key'
        )

        # Valid enrollment -> default Read-only (safe -> always, others -> no-access)
        $sessOk = $pairSvc.StartPairingSession('home.example.net', '192.168.1.42', 47831, $fpHex, $spkiHex)
        $reqOk = $EnrollReq::new()
        $reqOk.Token = $sessOk.Token; $reqOk.DeviceId = 'phone-1'; $reqOk.DeviceName = 'Owner Pixel'; $reqOk.PublicKeySpkiBase64 = $spki1
        $resOk = $pairSvc.CompletePairing($reqOk)
        $cfgAfterPair = $store11.Load().Config
        $pairedDev = $cfgAfterPair.FindDevice('phone-1')
        $safeAllow = Test-Decision (Ev $cfgAfterPair (New-Req 'status' 'phone-1')) 'Allow'
        $roDeny = Test-Decision (Ev $cfgAfterPair (New-Req 'dashboard summary' 'phone-1')) 'Refuse' 'NotPermitted' 'no-grant'
        $evDeny = Test-Decision (Ev $cfgAfterPair (New-Req 'ticket pin' 'phone-1')) 'Refuse' 'NotPermitted' 'no-grant'
        $hiDeny = Test-Decision (Ev $cfgAfterPair (New-Req 'worker kill' 'phone-1')) 'Refuse' 'NotPermitted' 'no-grant'
        Assert-Case 'pairing: enrolls P-256 device with default Read-only grants (safe always, others no-access)' (
            $resOk.Succeeded -and $null -ne $pairedDev -and $pairedDev.PublicKeySpkiBase64 -ceq $spki1 -and
            $pairedDev.KeyFingerprint.Length -eq 64 -and $safeAllow -and $roDeny -and $evDeny -and $hiDeny
        )

        # Single-use replay rejection
        $resReplay = $pairSvc.CompletePairing($reqOk)
        Assert-Case 'pairing: rejects single-use token replay' (
            -not $resReplay.Succeeded -and $resReplay.Outcome.ToString() -ceq 'NotPermitted' -and $resReplay.Reason -ceq 'pairing-token-used'
        )

        # Key-change silent rejection
        $sessKeyChg = $pairSvc.StartPairingSession('home.example.net', '192.168.1.42', 47831, $fpHex, $spkiHex)
        $reqKeyChg = $EnrollReq::new()
        $reqKeyChg.Token = $sessKeyChg.Token; $reqKeyChg.DeviceId = 'phone-1'; $reqKeyChg.DeviceName = 'Evil Pixel'; $reqKeyChg.PublicKeySpkiBase64 = $spki2
        $resKeyChg = $pairSvc.CompletePairing($reqKeyChg)
        Assert-Case 'pairing: rejects key change silently with sealed-failed' (
            -not $resKeyChg.Succeeded -and $resKeyChg.Outcome.ToString() -ceq 'SealedFailed' -and $resKeyChg.SilentDrop -and $resKeyChg.Reason -ceq 'key-changed'
        )

        # ---- 12 ECDSA request authenticator ----
        $Auth = [PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]
        $envAuth = New-Req 'ticket pin' 'phone-1' @{ project = 'alpha'; id = 'CANONR-1019' } $script:pairNow
        $signedOk = $Auth::SignEnvelope($envAuth, $phoneKey1, $true, $true)
        $authOk = $Auth::Authenticate($cfgAfterPair, $signedOk)
        Assert-Case 'auth: verifies canonical ECDSA P-256 signature for enrolled device' (
            $authOk.Authenticated -and $authOk.Outcome.ToString() -ceq 'Done' -and -not $authOk.SilentDrop -and $authOk.DeviceId -ceq 'phone-1'
        )

        # Tamper verb, args, ttl
        $tamperVerb = New-Req 'queue resume' 'phone-1' @{ project = 'alpha'; id = 'CANONR-1019' } $script:pairNow
        $tamperVerb.RequestId = $envAuth.RequestId
        $authTamperVerb = $Auth::Authenticate($cfgAfterPair, $tamperVerb, $signedOk.SignatureBase64)

        $tamperArg = New-Req 'ticket pin' 'phone-1' @{ project = 'alpha'; id = 'CANONR-9999' } $script:pairNow
        $tamperArg.RequestId = $envAuth.RequestId
        $authTamperArg = $Auth::Authenticate($cfgAfterPair, $tamperArg, $signedOk.SignatureBase64)

        $tamperTtl = New-Req 'ticket pin' 'phone-1' @{ project = 'alpha'; id = 'CANONR-1019' } $script:pairNow
        $tamperTtl.RequestId = $envAuth.RequestId
        $tamperTtl.TtlSeconds = 120
        $authTamperTtl = $Auth::Authenticate($cfgAfterPair, $tamperTtl, $signedOk.SignatureBase64)

        Assert-Case 'auth: rejects tampered verb, args, or ttl with sealed-failed' (
            -not $authTamperVerb.Authenticated -and $authTamperVerb.WireErrorCode -ceq 'sealed-failed' -and $authTamperVerb.SilentDrop -and
            -not $authTamperArg.Authenticated -and $authTamperArg.WireErrorCode -ceq 'sealed-failed' -and
            -not $authTamperTtl.Authenticated -and $authTamperTtl.WireErrorCode -ceq 'sealed-failed'
        )

        # Wrong key and key-change metadata
        $signedWrongKey = $Auth::SignEnvelope($envAuth, $phoneKey2, $false, $false)
        $authWrongKey = $Auth::Authenticate($cfgAfterPair, $signedWrongKey)
        $signedChangedFp = $Auth::SignEnvelope($envAuth, $phoneKey2, $true, $false)
        $authChangedFp = $Auth::Authenticate($cfgAfterPair, $signedChangedFp)
        $signedChangedSpki = $Auth::SignEnvelope($envAuth, $phoneKey1, $true, $false)
        $signedChangedSpki.PublicKeySpkiBase64 = $spki2
        $authChangedSpki = $Auth::Authenticate($cfgAfterPair, $signedChangedSpki)
        Assert-Case 'auth: rejects wrong key and key-changed fingerprint/SPKI with sealed-failed' (
            -not $authWrongKey.Authenticated -and $authWrongKey.Outcome.ToString() -ceq 'SealedFailed' -and $authWrongKey.Reason -ceq 'signature-invalid' -and
            -not $authChangedFp.Authenticated -and $authChangedFp.Outcome.ToString() -ceq 'SealedFailed' -and $authChangedFp.Reason -ceq 'key-changed' -and
            -not $authChangedSpki.Authenticated -and $authChangedSpki.Outcome.ToString() -ceq 'SealedFailed' -and $authChangedSpki.Reason -ceq 'key-changed'
        )

        # Untrusted/unknown device
        $envUnknown = New-Req 'status' 'ghost-phone' @{} $script:pairNow
        $signedUnknown = $Auth::SignEnvelope($envUnknown, $phoneKey1)
        $authUnknown = $Auth::Authenticate($cfgAfterPair, $signedUnknown)
        Assert-Case 'auth: rejects untrusted unknown device with not-permitted' (
            -not $authUnknown.Authenticated -and $authUnknown.Outcome.ToString() -ceq 'NotPermitted' -and $authUnknown.WireErrorCode -ceq 'not-permitted' -and $authUnknown.Reason -ceq 'unknown-device'
        )

        # Non-widening guard rejects SPKI change from remote/import
        $curRec = $pairedDev.Clone()
        $badSpkiRec = $pairedDev.Clone(); $badSpkiRec.PublicKeySpkiBase64 = $spki2
        $spkiUpdateRefused = -not (Upd $Origin::RemoteRequest $curRec $badSpkiRec).Allowed -and -not (Upd $Origin::ImportedFile $curRec $badSpkiRec).Allowed

        # Revoke device: clears grants, persists, raises DeviceRevoked, and authenticator rejects
        $grantDev = $pairedDev.Clone()
        $grantDev.ReadOnlyGrant = $Level::Always
        $grantDev.EverydayGrant = $Level::Always
        $grantDev.HighRiskGrant = $Level::Ask
        $grantDev.VerbGrants['ticket pin'] = $Level::Always
        $null = $store11.TryUpdateDevice($Origin::LocalPerson, $grantDev)

        $revokedOk = $pairSvc.RevokeDevice('phone-1')
        $cfgAfterRevoke = $store11.Load().Config
        $revDev = $cfgAfterRevoke.FindDevice('phone-1')
        $authAfterRevoke = $Auth::Authenticate($cfgAfterRevoke, $signedOk)
        Assert-Case 'pairing & auth: RevokeDevice clears grants, raises DeviceRevoked, and authenticator refuses revoked device' (
            $spkiUpdateRefused -and $revokedOk -and $revDev.Revoked -and
            $revDev.ReadOnlyGrant -eq $Level::None -and $revDev.EverydayGrant -eq $Level::None -and
            $revDev.HighRiskGrant -eq $Level::None -and $revDev.VerbGrants.Count -eq 0 -and
            $revokedEvents.Count -eq 1 -and $revokedEvents[0] -ceq 'phone-1' -and
            -not $authAfterRevoke.Authenticated -and $authAfterRevoke.Outcome.ToString() -ceq 'NotPermitted' -and
            $authAfterRevoke.Reason -ceq 'device-revoked'
        )
    } finally {
        $phoneKey1.Dispose()
        $phoneKey2.Dispose()
        $phoneKey384.Dispose()
    }

    # ---- 13 RemoteStreamHub: ring buffer, topics, redaction, replay, gap resync, compression, disconnect ----
    $StreamHubType = [PQShell.Modern.RemoteBridge.RemoteStreamHub]
    $Compression = [PQShell.Modern.RemoteBridge.RemoteStreamCompression]
    $Codec = [PQShell.Modern.RemoteBridge.RemoteStreamCodec]
    $hub = $StreamHubType::new()
    $hubDefaultOk = ($hub.RingCapacity -eq 1024 -and $hub.CurrentSeq -eq 0 -and $hub.BufferedCount -eq 0)
    $ev1 = $hub.Publish('workers', 'worker.started', '{"worker":"w-1","token":"SECRET_XYZ_123","note":"Bearer abcdefghijklmnop"}', 'proj-a', 'w-1')
    $ev2 = $hub.Publish('queues', 'queue.changed', '{"count":3}', 'proj-a', 'q-1')
    $ev3 = $hub.Publish('alerts', 'alert.raised', '{"severity":"warn"}', 'proj-a', 'a-1')
    $redactionOk = ($ev1.Seq -eq 1 -and $ev2.Seq -eq 2 -and $ev3.Seq -eq 3 -and
        -not $ev1.DataJson.Contains('SECRET_XYZ_123') -and -not $ev1.DataJson.Contains('abcdefghijklmnop') -and
        $ev1.DataJson.Contains('[redacted]') -and $ev1.DataJson.Contains('"worker":"w-1"'))

    $subReplay = $hub.Subscribe('dev-a', [string[]]@('workers', 'alerts'), [long]0, $Compression::Gzip)
    $replayed = [System.Collections.Generic.List[PQShell.Modern.RemoteBridge.RemoteStreamFrame]]::new()
    $rf = $null
    while ($subReplay.Reader.TryRead([ref]$rf)) { $replayed.Add($rf) }
    $replayOk = ($replayed.Count -eq 3 -and $replayed[0].Type -ceq 'subscribed' -and
        $replayed[1].Type -ceq 'event' -and $replayed[1].Event.Topic -ceq 'workers' -and $replayed[1].Seq -eq 1 -and
        $replayed[2].Type -ceq 'event' -and $replayed[2].Event.Topic -ceq 'alerts' -and $replayed[2].Seq -eq 3)

    # Overflow the 1024-entry ring so sinceSeq = 1 triggers resync.required
    for ($i = 4; $i -le 1030; $i++) {
        $null = $hub.Publish('portfolio', 'tick', '{"i":' + $i + '}')
    }
    $subGap = $hub.Subscribe('dev-b', [string[]]@('portfolio'), [long]1, $Compression::None)
    $gapFrames = [System.Collections.Generic.List[PQShell.Modern.RemoteBridge.RemoteStreamFrame]]::new()
    while ($subGap.Reader.TryRead([ref]$rf)) { $gapFrames.Add($rf) }
    $subAhead = $hub.Subscribe('dev-c', [string[]]@('portfolio'), [long]9999, $Compression::None)
    $aheadFrames = [System.Collections.Generic.List[PQShell.Modern.RemoteBridge.RemoteStreamFrame]]::new()
    while ($subAhead.Reader.TryRead([ref]$rf)) { $aheadFrames.Add($rf) }
    $gapOk = ($hub.BufferedCount -eq 1024 -and $hub.OldestSeq -eq 7 -and
        $gapFrames.Count -ge 2 -and $gapFrames[1].Type -ceq 'resync.required' -and $gapFrames[1].Reason -ceq 'sequence-gap' -and
        $gapFrames[1].OldestAvailableSeq -eq 7 -and $gapFrames[1].LatestSeq -eq 1030 -and
        $aheadFrames.Count -ge 2 -and $aheadFrames[1].Type -ceq 'resync.required' -and $aheadFrames[1].Reason -ceq 'client-ahead')

    $devAClosed = $hub.DisconnectDevice('dev-a', 'device-revoked')
    $allClosed = $hub.DisconnectAll('bridge-stopped')
    $disconnectOk = ($devAClosed -eq 1 -and $subReplay.IsClosed -and $subReplay.DisconnectReason -ceq 'device-revoked' -and
        $allClosed -eq 2 -and $subGap.IsClosed -and $subAhead.IsClosed -and $hub.ActiveSubscriberCount -eq 0)
    $subReplay.Dispose(); $subGap.Dispose(); $subAhead.Dispose()

    $sampleBytes = [Text.Encoding]::UTF8.GetBytes(('{"delta":"repeated-value"}|' * 40))
    $gz = $Codec::Compress($sampleBytes, $Compression::Gzip)
    $df = $Codec::Compress($sampleBytes, $Compression::Deflate)
    $gzBack = $Codec::Decompress($gz, $Compression::Gzip, 4096)
    $dfBack = $Codec::Decompress($df, $Compression::Deflate, 4096)
    $bombRefused = $false
    try { $null = $Codec::Decompress($gz, $Compression::Gzip, 64) } catch [IO.InvalidDataException] { $bombRefused = $true }
    $codecOk = ($gz.Length -lt $sampleBytes.Length -and $df.Length -lt $sampleBytes.Length -and
        [Text.Encoding]::UTF8.GetString($gzBack) -ceq [Text.Encoding]::UTF8.GetString($sampleBytes) -and
        [Text.Encoding]::UTF8.GetString($dfBack) -ceq [Text.Encoding]::UTF8.GetString($sampleBytes) -and
        $bombRefused)
    Assert-Case 'stream hub: 1024-entry ring, topic filter, redaction, sinceSeq replay, gap/ahead resync, gzip/deflate + bomb guard, and disconnect hooks' (
        $hubDefaultOk -and $redactionOk -and $replayOk -and $gapOk -and $disconnectOk -and $codecOk
    )

    # ---- 14 RemoteDriveFallbackAdapter: read-only Drive inbox status ----
    $r14Missing = Join-Path $scratch 'drive-missing'
    $script:driveNow = [DateTimeOffset]::UtcNow
    $driveClock = [Func[DateTimeOffset]] { $script:driveNow }
    $driveMissing = [PQShell.Modern.RemoteBridge.RemoteDriveFallbackAdapter]::new($r14Missing, $driveClock)
    $stMissing = $driveMissing.GetStatus()

    $r14 = New-Root 'drive-spool'
    foreach ($stage in 'new', 'processing', 'done', 'failed') { $null = New-Item -ItemType Directory -Force (Join-Path $r14 $stage) }
    $null = New-Item -ItemType Directory -Force (Join-Path $r14 'new\pkt-ready')
    [IO.File]::WriteAllText((Join-Path $r14 'new\pkt-ready\manifest.json'), '{"id":"pkt-ready"}')
    $null = New-Item -ItemType Directory -Force (Join-Path $r14 'new\pkt-incomplete')
    $null = New-Item -ItemType Directory -Force (Join-Path $r14 'processing\pkt-stale')
    $staleIso = $script:driveNow.AddSeconds(-1800).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    $doneIso = $script:driveNow.AddSeconds(-600).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    $drainIso = $script:driveNow.AddSeconds(-300).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    [IO.File]::WriteAllText((Join-Path $r14 'processing\pkt-stale.claim.json'), ('{"updatedAt":"' + $staleIso + '"}'))
    $null = New-Item -ItemType Directory -Force (Join-Path $r14 'done\pkt-done-1')
    [IO.File]::WriteAllText((Join-Path $r14 'done\pkt-done-1\result.json'), ('{"tickets":["alpha:A-1","alpha:A-2"],"at":"' + $doneIso + '"}'))
    $null = New-Item -ItemType Directory -Force (Join-Path $r14 'done\pkt-bad')
    [IO.File]::WriteAllText((Join-Path $r14 'done\pkt-bad\result.json'), '{not-json')
    $null = New-Item -ItemType Directory -Force (Join-Path $r14 'failed\pkt-fail')
    $statePath14 = Join-Path $r14 'inbox-state.json'
    [IO.File]::WriteAllText($statePath14, ('{"schemaVersion":1,"updatedAt":"' + $drainIso + '","packets":{"pkt-done-1":{"tickets":["alpha:A-1","alpha:A-2"],"executions":{"alpha:A-1":{"execution":"ran"}}}}}'))

    $beforeSnapshot = @([IO.Directory]::GetFiles($r14, '*', [IO.SearchOption]::AllDirectories) | Sort-Object | ForEach-Object { $_ + ':' + (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash }) -join '|'
    $driveAdapter = [PQShell.Modern.RemoteBridge.RemoteDriveFallbackAdapter]::new($r14, $driveClock)
    $st14 = $driveAdapter.GetStatus()
    $afterSnapshot = @([IO.Directory]::GetFiles($r14, '*', [IO.SearchOption]::AllDirectories) | Sort-Object | ForEach-Object { $_ + ':' + (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash }) -join '|'
    $dirCreated = Test-Path -LiteralPath $r14Missing
    Assert-Case 'drive fallback: read-only counts match spool layout, handles missing/corrupt files, and leaves spool untouched' (
        -not $stMissing.Available -and -not $dirCreated -and
        $st14.Available -and $st14.NewCount -eq 2 -and $st14.NewReadyCount -eq 1 -and $st14.NewIncompleteCount -eq 1 -and
        $st14.ProcessingCount -eq 1 -and $st14.DoneCount -eq 2 -and $st14.FailedCount -eq 1 -and
        $st14.FiledWaitingDrainCount -eq 1 -and $st14.StaleCount -ge 1 -and
        $st14.OldestPendingPacketId -ceq 'pkt-stale' -and $st14.OldestPendingAgeSeconds -eq 1800 -and
        $null -ne $st14.LastDrainUpdatedUtc -and -not $st14.Summary.Contains('...') -and
        $beforeSnapshot -ceq $afterSnapshot
    )

    # ---- 15-17 Live loopback TLS server tests (ephemeral port 0) ----
    $rTls = New-Root 'tls-server'
    $cfgStoreTls = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($rTls)
    $certMgrTls = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::new($rTls)
    $pairSvcTls = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($cfgStoreTls)
    $hubTls = [PQShell.Modern.RemoteBridge.RemoteStreamHub]::new()
    $auditTls = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($rTls)
    $ringTls = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($rTls)
    $srvOpts = [PQShell.Modern.RemoteBridge.RemoteBridgeServerOptions]::new()
    $srvOpts.AllowEphemeralPortForTesting = $true
    $srvOpts.OverrideBindPort = 0
    $srvOpts.MaxConnectionsPerDevice = 2
    $srvOpts.HeartbeatInterval = [TimeSpan]::FromMilliseconds(120)
    $srvOpts.HandshakeTimeout = [TimeSpan]::FromSeconds(3)
    $srvOpts.RequestReadTimeout = [TimeSpan]::FromSeconds(3)

    $Framing = [PQShell.Modern.RemoteBridge.RemoteWireFraming]
    $WireReq = [PQShell.Modern.RemoteBridge.RemoteWireRequest]
    $WireResp = [PQShell.Modern.RemoteBridge.RemoteWireResponse]
    $RemoteJsonType = [PQShell.Modern.RemoteBridge.RemoteJson]
    $AuthType = [PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]
    $StreamFrameType = [PQShell.Modern.RemoteBridge.RemoteStreamFrame]

    $script:lastServerCertFp = ''
    $script:lastServerSpkiFp = ''
    $serverCertCallback = [Net.Security.RemoteCertificateValidationCallback] {
        param($sender, $certificate, $chain, $errors)
        if ($null -eq $certificate) { return $false }
        $x509 = [Security.Cryptography.X509Certificates.X509Certificate2]::new($certificate)
        try {
            $script:lastServerCertFp = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::ComputeCertFingerprint($x509)
            $script:lastServerSpkiFp = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::ComputeSpkiFingerprint($x509)
            return $true
        }
        finally { $x509.Dispose() }
    }

    function Open-BridgeTlsClient([int]$Port) {
        $tcp = [Net.Sockets.TcpClient]::new()
        $tcp.NoDelay = $true
        $tcp.Connect([Net.IPAddress]::Loopback, $Port)
        $ssl = [Net.Security.SslStream]::new($tcp.GetStream(), $false, $serverCertCallback)
        $clientOpts = [Net.Security.SslClientAuthenticationOptions]::new()
        $clientOpts.TargetHost = 'localhost'
        $clientOpts.EnabledSslProtocols = [Security.Authentication.SslProtocols]::Tls12 -bor [Security.Authentication.SslProtocols]::Tls13
        $ssl.AuthenticateAsClient($clientOpts)
        return @{ Tcp = $tcp; Ssl = $ssl }
    }

    function Invoke-BridgeRpc([int]$Port, $RequestObj, $Comp = $Compression::None) {
        $conn = Open-BridgeTlsClient $Port
        try {
            $json = [Text.Json.JsonSerializer]::SerializeToUtf8Bytes($RequestObj, $RemoteJsonType::Options)
            $null = $Framing::WriteFrameAsync($conn.Ssl, $json, $Comp, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
            $readTask = $Framing::ReadFrameAsync($conn.Ssl, $Framing::MaxWireFrameBytes, $Framing::MaxDecompressedFrameBytes, [Threading.CancellationToken]::None)
            $frame = $readTask.GetAwaiter().GetResult()
            if ($null -eq $frame) { return $null }
            $bytes = $frame.Item1
            return [Text.Json.JsonSerializer]::Deserialize($bytes, $WireResp, $RemoteJsonType::Options)
        }
        finally {
            try { $conn.Ssl.Dispose() } catch { }
            try { $conn.Tcp.Dispose() } catch { }
        }
    }

    function Read-StreamFrame($Ssl, [int]$TimeoutMs = 1500) {
        $cts = [Threading.CancellationTokenSource]::new($TimeoutMs)
        try {
            $frame = $Framing::ReadFrameAsync($Ssl, $Framing::MaxWireFrameBytes, $Framing::MaxDecompressedFrameBytes, $cts.Token).GetAwaiter().GetResult()
            if ($null -eq $frame) { return $null }
            $bytes = $frame.Item1
            $compUsed = $frame.Item2
            $obj = [Text.Json.JsonSerializer]::Deserialize($bytes, $StreamFrameType, $RemoteJsonType::Options)
            return @{ Frame = $obj; Compression = $compUsed }
        }
        finally {
            $cts.Dispose()
        }
    }

    $driveAdapterTls = [PQShell.Modern.RemoteBridge.RemoteDriveFallbackAdapter]::new($r14)
    $server = [PQShell.Modern.RemoteBridge.RemoteBridgeServer]::new($cfgStoreTls, $certMgrTls, $pairSvcTls, $hubTls, $auditTls, $ringTls, $null, $driveAdapterTls, $srvOpts)
    $phoneTlsKey = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        # ---- 15 zero-port-when-off + plaintext reject + TLS handshake ----
        $startOff = $server.StartAsync().GetAwaiter().GetResult()
        $offOk = (-not $server.IsListening -and $server.BoundPort -eq 0 -and -not $startOff.Started -and $startOff.Reason -ceq 'listening-is-off')

        $cfgOn = $Config::CreateDefault()
        $cfgOn.ListenPort = 47831
        $cfgOn.Enabled = $true
        $cfgOn.AccessMode = $AccessMode::Strict
        $cfgStoreTls.Save($cfgOn)

        $startOn = $server.StartAsync().GetAwaiter().GetResult()
        $port = $server.BoundPort
        $tlsConn = Open-BridgeTlsClient $port
        $protoOk = ($tlsConn.Ssl.SslProtocol -eq [Security.Authentication.SslProtocols]::Tls12 -or $tlsConn.Ssl.SslProtocol -eq [Security.Authentication.SslProtocols]::Tls13)
        $fpMatch = ($script:lastServerCertFp -ceq $server.CertSha256Fingerprint -and $script:lastServerSpkiFp -ceq $server.SpkiSha256Fingerprint)
        $tlsConn.Ssl.Dispose(); $tlsConn.Tcp.Dispose()

        # Plaintext TCP must be rejected by SslStream
        $plainRejected = $false
        $plainTcp = [Net.Sockets.TcpClient]::new()
        try {
            $plainTcp.Connect([Net.IPAddress]::Loopback, $port)
            $plainTcp.ReceiveTimeout = 1000
            $nsPlain = $plainTcp.GetStream()
            $httpBytes = [Text.Encoding]::ASCII.GetBytes("GET /v1/health HTTP/1.1`r`nHost: localhost`r`n`r`n")
            $nsPlain.Write($httpBytes, 0, $httpBytes.Length)
            $buf = New-Object byte[] 64
            $nRead = $nsPlain.Read($buf, 0, $buf.Length)
            $plainRejected = ($nRead -eq 0) -or ($buf[0] -eq 0x15)
        }
        catch [IO.IOException] {
            $plainRejected = $true
        }
        finally {
            $plainTcp.Dispose()
        }
        Assert-Case 'tls server: zero port when off, ephemeral bind on opt-in, TLS 1.2/1.3 cert/SPKI pin match, and plaintext TCP rejected' (
            $offOk -and $startOn.Started -and $port -gt 0 -and $server.IsListening -and $protoOk -and $fpMatch -and $plainRejected
        )

        # ---- 16 /v1/pair, /v1/health, /v1/command ----
        $pairSess = $pairSvcTls.StartPairingSession('localhost', '127.0.0.1', 47831, $server.CertSha256Fingerprint, $server.SpkiSha256Fingerprint)
        $spkiPhone = [Convert]::ToBase64String($phoneTlsKey.ExportSubjectPublicKeyInfo())
        $pairWire = $WireReq::new()
        $pairWire.Endpoint = '/v1/pair'
        $pairWire.Pair = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
        $pairWire.Pair.Token = $pairSess.Token; $pairWire.Pair.DeviceId = 'tls-phone'; $pairWire.Pair.DeviceName = 'Loopback Phone'; $pairWire.Pair.PublicKeySpkiBase64 = $spkiPhone
        $pairResp = Invoke-BridgeRpc $port $pairWire
        $pairReplay = Invoke-BridgeRpc $port $pairWire

        $healthWireNoAuth = $WireReq::new()
        $healthWireNoAuth.Endpoint = '/v1/health'
        $healthNoAuthResp = Invoke-BridgeRpc $port $healthWireNoAuth

        $healthWire = $WireReq::new()
        $healthWire.Endpoint = '/v1/health'
        $healthWire.Auth = $AuthType::SignEnvelope((New-Req 'status' 'tls-phone'), $phoneTlsKey, $true, $false)
        $healthResp = Invoke-BridgeRpc $port $healthWire

        $cmdEnv = New-Req 'status' 'tls-phone'
        $cmdWire = $WireReq::new()
        $cmdWire.Endpoint = '/v1/command'
        $cmdWire.Command = $AuthType::SignEnvelope($cmdEnv, $phoneTlsKey, $true, $false)
        $cmdResp1 = Invoke-BridgeRpc $port $cmdWire
        $cmdResp2 = Invoke-BridgeRpc $port $cmdWire

        # Tampered signature -> silent drop (EOF / null)
        $tamperEnv = New-Req 'version' 'tls-phone'
        $tamperEnv.RequestId = $cmdEnv.RequestId
        $tamperWire = $WireReq::new()
        $tamperWire.Endpoint = '/v1/command'
        $tamperWire.Command = $AuthType::SignEnvelope($tamperEnv, $phoneTlsKey, $true, $false)
        $tamperWire.Command.Envelope = New-Req 'commands' 'tls-phone'
        $tamperWire.Command.Envelope.RequestId = $tamperEnv.RequestId
        $tamperResp = Invoke-BridgeRpc $port $tamperWire

        # > 64 KiB command payload bound
        $bigEnv = New-Req 'voice task' 'tls-phone' @{ text = ('x' * 70000) }
        $bigWire = $WireReq::new()
        $bigWire.Endpoint = '/v1/command'
        $bigWire.Command = $AuthType::SignEnvelope($bigEnv, $phoneTlsKey, $true, $false)
        $bigResp = Invoke-BridgeRpc $port $bigWire

        Assert-Case 'tls endpoints: /v1/pair + replay rejection, /v1/health auth + Drive status, /v1/command round-trip + dedup + tamper drop + 64 KiB bound' (
            $pairResp.Ok -and $pairResp.PairResult.Succeeded -and
            (-not $pairReplay.Ok) -and $pairReplay.Reason -ceq 'pairing-token-used' -and
            ($null -eq $healthNoAuthResp) -and
            $healthResp.Ok -and $healthResp.Health.Listening -and $healthResp.Health.BoundPort -eq $port -and
            $null -ne $healthResp.Health.DriveOfflineQueueStatus -and $healthResp.Health.DriveOfflineQueueStatus.FiledWaitingDrainCount -eq 1 -and
            $cmdResp1.Ok -and $cmdResp1.CommandResult.Outcome.ToString() -ceq 'Done' -and
            $cmdResp2.Ok -and $cmdResp2.CommandResult.RequestId -ceq $cmdEnv.RequestId -and
            ($null -eq $tamperResp) -and
            (-not $bigResp.Ok) -and $bigResp.Reason -ceq 'payload-too-large'
        )

        # ---- 17 /v1/stream: grant check, gzip, heartbeat, cap, deflate sinceSeq replay, gap resync, < 200 ms revoke & stop ----
        function New-StreamWire($Topics, $SinceSeq, [string]$CompName) {
            $w = $WireReq::new()
            $w.Endpoint = '/v1/stream'
            $swr = [PQShell.Modern.RemoteBridge.RemoteStreamSubscribeRequest]::new()
            $swr.Auth = $AuthType::SignEnvelope((New-Req 'status' 'tls-phone'), $phoneTlsKey, $true, $false)
            if ($null -ne $Topics) { foreach ($t in $Topics) { $swr.Topics.Add([string]$t) } }
            if ($null -ne $SinceSeq) { $swr.SinceSeq = [long]$SinceSeq }
            $swr.Compression = $CompName
            $w.Stream = $swr
            return $w
        }

        # ReadOnlyGrant is None right after enrollment -> stream refused
        $deniedStreamResp = Invoke-BridgeRpc $port (New-StreamWire @('workers') $null 'gzip')

        # Grant ReadOnly Always locally
        $grantedPhone = $cfgStoreTls.Load().Config.FindDevice('tls-phone').Clone()
        $grantedPhone.ReadOnlyGrant = $Level::Always
        $null = $cfgStoreTls.TryUpdateDevice($Origin::LocalPerson, $grantedPhone)

        # Connect stream 1 with gzip, verify subscribed + live topic filter + heartbeat ping
        $s1 = Open-BridgeTlsClient $port
        $s2 = Open-BridgeTlsClient $port
        $s3 = $null
        try {
            $j1 = [Text.Json.JsonSerializer]::SerializeToUtf8Bytes((New-StreamWire @('workers') $null 'gzip'), $RemoteJsonType::Options)
            $null = $Framing::WriteFrameAsync($s1.Ssl, $j1, $Compression::None, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
            $fSub1 = Read-StreamFrame $s1.Ssl 1500

            $j2 = [Text.Json.JsonSerializer]::SerializeToUtf8Bytes((New-StreamWire @('alerts') $null 'deflate'), $RemoteJsonType::Options)
            $null = $Framing::WriteFrameAsync($s2.Ssl, $j2, $Compression::None, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
            $fSub2 = Read-StreamFrame $s2.Ssl 1500

            # Wait briefly so both slots are registered on the server
            $waitSw = [Diagnostics.Stopwatch]::StartNew()
            while ($server.ActiveStreamCount -lt 2 -and $waitSw.ElapsedMilliseconds -lt 500) { Start-Sleep -Milliseconds 10 }

            # 3rd concurrent connection exceeds MaxConnectionsPerDevice = 2
            $capResp = Invoke-BridgeRpc $port (New-StreamWire @('workers') $null 'none')

            $null = $hubTls.Publish('queues', 'queue.skip', '{"ignored":true}')
            $null = $hubTls.Publish('workers', 'worker.live', '{"id":"w-42"}')
            $fLive = Read-StreamFrame $s1.Ssl 1500
            $fPing = Read-StreamFrame $s1.Ssl 1500

            # Instant disconnect on RevokeDevice (< 200 ms)
            $revSw = [Diagnostics.Stopwatch]::StartNew()
            $null = $pairSvcTls.RevokeDevice('tls-phone')
            $revokeDroppedFast = $false
            try {
                while ($revSw.ElapsedMilliseconds -lt 200) {
                    $more = Read-StreamFrame $s1.Ssl 200
                    if ($null -eq $more -or $more.Frame.Type -ceq 'disconnected') { $revokeDroppedFast = $true; break }
                }
            }
            catch {
                $revokeDroppedFast = ($revSw.ElapsedMilliseconds -lt 200)
            }
            $revMs = $revSw.ElapsedMilliseconds
        }
        finally {
            try { $s1.Ssl.Dispose() } catch { }
            try { $s1.Tcp.Dispose() } catch { }
            try { $s2.Ssl.Dispose() } catch { }
            try { $s2.Tcp.Dispose() } catch { }
        }

        # Re-enroll a second phone to test deflate sinceSeq replay, gap resync, and < 200 ms StopAsync teardown
        $phone2Key = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
        try {
            $pairSess2 = $pairSvcTls.StartPairingSession('localhost', '127.0.0.1', 47831, $server.CertSha256Fingerprint, $server.SpkiSha256Fingerprint)
            $pairWire2 = $WireReq::new()
            $pairWire2.Endpoint = '/v1/pair'
            $pairWire2.Pair = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
            $pairWire2.Pair.Token = $pairSess2.Token; $pairWire2.Pair.DeviceId = 'tls-phone-2'; $pairWire2.Pair.DeviceName = 'Phone 2'; $pairWire2.Pair.PublicKeySpkiBase64 = [Convert]::ToBase64String($phone2Key.ExportSubjectPublicKeyInfo())
            $null = Invoke-BridgeRpc $port $pairWire2
            $p2Dev = $cfgStoreTls.Load().Config.FindDevice('tls-phone-2').Clone()
            $p2Dev.ReadOnlyGrant = $Level::Always
            $null = $cfgStoreTls.TryUpdateDevice($Origin::LocalPerson, $p2Dev)

            $sGap = Open-BridgeTlsClient $port
            try {
                $wGap = $WireReq::new(); $wGap.Endpoint = '/v1/stream'
                $wGap.Stream = [PQShell.Modern.RemoteBridge.RemoteStreamSubscribeRequest]::new()
                $wGap.Stream.Auth = $AuthType::SignEnvelope((New-Req 'status' 'tls-phone-2'), $phone2Key, $true, $false)
                $wGap.Stream.Topics.Add('workers'); $wGap.Stream.SinceSeq = [long]9999; $wGap.Stream.Compression = 'gzip'
                $null = $Framing::WriteFrameAsync($sGap.Ssl, [Text.Json.JsonSerializer]::SerializeToUtf8Bytes($wGap, $RemoteJsonType::Options), $Compression::None, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
                $gapSub = Read-StreamFrame $sGap.Ssl 1500
                $gapResync = Read-StreamFrame $sGap.Ssl 1500
            }
            finally {
                try { $sGap.Ssl.Dispose() } catch { }
                try { $sGap.Tcp.Dispose() } catch { }
            }

            $sReplay = Open-BridgeTlsClient $port
            try {
                $wRep = $WireReq::new(); $wRep.Endpoint = '/v1/stream'
                $wRep.Stream = [PQShell.Modern.RemoteBridge.RemoteStreamSubscribeRequest]::new()
                $wRep.Stream.Auth = $AuthType::SignEnvelope((New-Req 'status' 'tls-phone-2'), $phone2Key, $true, $false)
                $wRep.Stream.Topics.Add('workers'); $wRep.Stream.SinceSeq = [long]1; $wRep.Stream.Compression = 'deflate'
                $null = $Framing::WriteFrameAsync($sReplay.Ssl, [Text.Json.JsonSerializer]::SerializeToUtf8Bytes($wRep, $RemoteJsonType::Options), $Compression::None, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
                $repSub = Read-StreamFrame $sReplay.Ssl 1500
                $repEv = Read-StreamFrame $sReplay.Ssl 1500

                # StopAsync disconnects stream in < 200 ms and closes listener
                $stopSw = [Diagnostics.Stopwatch]::StartNew()
                $null = $server.StopAsync().GetAwaiter().GetResult()
                $stopDroppedFast = $false
                try {
                    while ($stopSw.ElapsedMilliseconds -lt 200) {
                        $afterStop = Read-StreamFrame $sReplay.Ssl 200
                        if ($null -eq $afterStop -or $afterStop.Frame.Type -ceq 'disconnected') { $stopDroppedFast = $true; break }
                    }
                }
                catch {
                    $stopDroppedFast = ($stopSw.ElapsedMilliseconds -lt 200)
                }
                $stopMs = $stopSw.ElapsedMilliseconds
            }
            finally {
                try { $sReplay.Ssl.Dispose() } catch { }
                try { $sReplay.Tcp.Dispose() } catch { }
            }
        }
        finally {
            $phone2Key.Dispose()
        }

        $portClosed = $false
        $probeTcp = [Net.Sockets.TcpClient]::new()
        try {
            $ar = $probeTcp.BeginConnect([Net.IPAddress]::Loopback, $port, $null, $null)
            if ($ar.AsyncWaitHandle.WaitOne(200)) { $probeTcp.EndConnect($ar) } else { $portClosed = $true }
        }
        catch { $portClosed = $true }
        finally { $probeTcp.Dispose() }

        Assert-Case "tls stream: grant gate, gzip live/filter/heartbeat, cap=2, deflate sinceSeq replay, resync.required, revoke (${revMs}ms) & stop (${stopMs}ms) < 200ms" (
            (-not $deniedStreamResp.Ok) -and $deniedStreamResp.Reason -ceq 'no-grant' -and
            $fSub1.Frame.Type -ceq 'subscribed' -and $fSub1.Compression -eq $Compression::Gzip -and
            $fSub2.Frame.Type -ceq 'subscribed' -and $fSub2.Compression -eq $Compression::Deflate -and
            (-not $capResp.Ok) -and $capResp.Outcome.ToString() -ceq 'Busy' -and $capResp.Reason -ceq 'device-connection-cap-exceeded' -and
            $fLive.Frame.Type -ceq 'event' -and $fLive.Frame.Event.Topic -ceq 'workers' -and $fLive.Frame.Event.EventType -ceq 'worker.live' -and
            $fPing.Frame.Type -ceq 'ping' -and
            $gapSub.Frame.Type -ceq 'subscribed' -and $gapResync.Frame.Type -ceq 'resync.required' -and
            $repSub.Frame.Type -ceq 'subscribed' -and $repSub.Compression -eq $Compression::Deflate -and
            $repEv.Frame.Type -ceq 'event' -and $repEv.Frame.Event.EventType -ceq 'worker.live' -and
            $revokeDroppedFast -and $stopDroppedFast -and -not $server.IsListening -and $portClosed
        )
    }
    finally {
        $phoneTlsKey.Dispose()
        $server.Dispose()
    }

    # ---- 18 RemoteConsentQueue: bounded slots, 60s default, redacted PendingChanged, allow/decline/timeout/revoke/switch-off ----
    $r18 = New-Root 'case18'
    $store18 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r18)
    $store18.Save((New-OnConfig @((New-Dev 'dev-c' 'Always' 'Ask' 'Ask'))))
    $pair18 = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store18)
    $cq = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new(2, [TimeSpan]::FromSeconds(60), $null, $pair18)
    try {
        $default60Ok = ($cq.ConfiguredTimeout.TotalSeconds -eq 60 -and $cq.MaxPendingSlots -eq 2)
        $recorder18 = [PQShell.Modern.RemoteBridge.Tests.ConsentPendingRecorder]::new()
        $cq.add_PendingChanged([EventHandler[PQShell.Modern.RemoteBridge.RemoteConsentPendingChangedEventArgs]]::CreateDelegate([EventHandler[PQShell.Modern.RemoteBridge.RemoteConsentPendingChangedEventArgs]], $recorder18, 'OnPendingChanged'))
        $devC = $store18.Load().Config.FindDevice('dev-c')
        $envAllow = New-Req 'voice task' 'dev-c' @{ text = 'secret spoken task'; token = 'TOK-999' }
        $tAllow = $cq.RequestConsentAsync($devC, $envAllow)
        $tAllowDup = $cq.RequestConsentAsync($devC, $envAllow)
        $snap1 = $cq.GetPendingSnapshot()
        $dedupOk = ($cq.PendingCount -eq 1 -and $snap1.Count -eq 1 -and $snap1[0].RedactedArgs['token'] -ceq '[redacted]' -and $snap1[0].RedactedArgs['text'] -ceq '[18 chars]')
        $allowedBtn = $cq.Allow($snap1[0].ConsentId)
        $resAllow = $tAllow.GetAwaiter().GetResult()
        $resAllowDup = $tAllowDup.GetAwaiter().GetResult()

        $tDecline = $cq.RequestConsentAsync($devC, (New-Req 'ticket pin' 'dev-c' @{ project = 'p'; id = 'T-1' }))
        $snapDecl = $cq.GetPendingSnapshot()
        $null = $cq.Decline($snapDecl[0].ConsentId)
        $resDecl = $tDecline.GetAwaiter().GetResult()

        $tTimeout = $cq.RequestConsentAsync($devC, (New-Req 'ticket pin' 'dev-c' @{ project = 'p'; id = 'T-2' }), $null, [TimeSpan]::FromMilliseconds(80))
        $resTimeout = $tTimeout.GetAwaiter().GetResult()

        $tRevoke = $cq.RequestConsentAsync($devC, (New-Req 'ticket pin' 'dev-c' @{ project = 'p'; id = 'T-3' }))
        $null = $pair18.RevokeDevice('dev-c')
        $resRevoke = $tRevoke.GetAwaiter().GetResult()

        $tFull1 = $cq.RequestConsentAsync($devC, (New-Req 'ticket pin' 'dev-c' @{ project = 'p'; id = 'T-4' }))
        $tFull2 = $cq.RequestConsentAsync($devC, (New-Req 'ticket pin' 'dev-c' @{ project = 'p'; id = 'T-5' }))
        $resBusy = $cq.RequestConsentAsync($devC, (New-Req 'ticket pin' 'dev-c' @{ project = 'p'; id = 'T-6' })).GetAwaiter().GetResult()
        $abortedOff = $cq.AbortAllForSwitchOff('listening-is-off')
        $resOff1 = $tFull1.GetAwaiter().GetResult()
        $resOff2 = $tFull2.GetAwaiter().GetResult()

        Assert-Case 'consent queue: 60s default, redacted PendingChanged, dedup, allow/decline/timeout (exit 16), revoke/switch-off (exit 12), and full queue (exit 11)' (
            $default60Ok -and $dedupOk -and $allowedBtn -and $recorder18.EventCount -ge 2 -and $recorder18.LastRedactedText -ceq '[18 chars]' -and
            $resAllow.IsAllowed -and $resAllow.ExitCode -eq 0 -and $resAllowDup.IsAllowed -and
            $resDecl.Decision.ToString() -ceq 'Declined' -and $resDecl.ExitCode -eq 16 -and
            $resTimeout.Decision.ToString() -ceq 'TimedOut' -and $resTimeout.ExitCode -eq 16 -and $resTimeout.Reason -ceq 'consent-timeout' -and
            $resRevoke.Decision.ToString() -ceq 'Revoked' -and $resRevoke.ExitCode -eq 12 -and
            $resBusy.Outcome.ToString() -ceq 'Busy' -and $resBusy.ExitCode -eq 11 -and
            $abortedOff -eq 2 -and $resOff1.Decision.ToString() -ceq 'BridgeDisabled' -and $resOff1.ExitCode -eq 12 -and $resOff2.ExitCode -eq 12 -and
            $cq.PendingCount -eq 0
        )
    } finally {
        $cq.Dispose()
    }

    # ---- 19 RemoteCommandDispatcher: 3 risk tiers, Ask-on-PC, worker kill double-confirm, replay across restart, release guard, TLS integration ----
    $r19 = New-Root 'case19'
    $specFile19 = Join-Path $r19 'CANONR-9999_demo.md'
    [IO.File]::WriteAllText($specFile19, "# Demo Spec`nBody text.")
    $store19 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r19)
    $cfg19 = New-OnConfig @()
    $cfg19.AccessMode = $AccessMode::Strict
    $store19.Save($cfg19)
    $ring19 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r19)
    $audit19 = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r19)
    $pair19 = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store19)
    $cq19 = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new(8, [TimeSpan]::FromSeconds(60), $null, $pair19)
    $fakeData19 = [PQShell.Modern.RemoteBridge.Tests.FakePortfolioDataService]::new()
    $fakeData19.SpecPaths['alpha:CANONR-9999'] = $specFile19
    $fakeData19.Snapshot.QueueOrder = 'rank'
    $qRow = [PQShell.Modern.Data.PortfolioQueueRow]::new()
    $qRow.Repo = 'alpha'; $qRow.Id = 'CANONR-9999'; $qRow.Status = 'Approved'; $qRow.Package = 1
    $fakeData19.Snapshot.Queue.Rows.Add($qRow)
    $fakeObs19 = [PQShell.Modern.RemoteBridge.Tests.FakeObservatoryFeed]::new()
    $fakeHooks19 = [PQShell.Modern.RemoteBridge.Tests.FakeHighRiskHooks]::new()
    $dispOpts19 = [PQShell.Modern.RemoteBridge.RemoteDispatchOptions]::new()
    $dispOpts19.ConsentTimeoutOverride = [TimeSpan]::FromMilliseconds(80)
    $disp19 = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store19, $ring19, $audit19, $cq19, $fakeData19, $fakeObs19, $null, $fakeHooks19, $dispOpts19)
    $key19 = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        $sess19 = $pair19.StartPairingSession('localhost', '127.0.0.1', 47831, ('c' * 64), ('d' * 64))
        $er19 = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
        $er19.Token = $sess19.Token; $er19.DeviceId = 'ctl-19'; $er19.DeviceName = 'Phone 19'; $er19.PublicKeySpkiBase64 = [Convert]::ToBase64String($key19.ExportSubjectPublicKeyInfo())
        $null = $pair19.CompletePairing($er19)
        $d19 = $store19.Load().Config.FindDevice('ctl-19').Clone()
        $d19.ReadOnlyGrant = $Level::Always; $d19.EverydayGrant = $Level::Ask; $d19.HighRiskGrant = $Level::Always
        $null = $store19.TryUpdateDevice($Origin::LocalPerson, $d19)

        # Read-only tier
        $roQueue = $disp19.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'queue list' 'ctl-19' @{ project = 'alpha' }), $key19))).GetAwaiter().GetResult()
        $roSpec = $disp19.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'ticket spec' 'ctl-19' @{ project = 'alpha'; id = 'CANONR-9999' }), $key19))).GetAwaiter().GetResult()

        # Everyday Ask -> Allow
        $pinEnv = New-Req 'ticket pin' 'ctl-19' @{ project = 'alpha'; id = 'CANONR-9999' }
        $pinSigned = [PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope($pinEnv, $key19)
        $pinTask = $disp19.DispatchSignedRemoteAsync($pinSigned)
        $sw19 = [Diagnostics.Stopwatch]::StartNew()
        while ($cq19.PendingCount -lt 1 -and $sw19.ElapsedMilliseconds -lt 500) { Start-Sleep -Milliseconds 5 }
        $null = $cq19.Allow($cq19.GetPendingSnapshot()[0].ConsentId)
        $pinRes = $pinTask.GetAwaiter().GetResult()

        # Replay across restart (new ring + dispatcher instances over same portfolio root)
        $pinCountBefore = @($fakeData19.Calls | Where-Object { $_ -ceq 'pin:alpha:CANONR-9999' }).Count
        $ring19b = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r19)
        $disp19b = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store19, $ring19b, $audit19, $cq19, $fakeData19, $fakeObs19, $null, $fakeHooks19, $dispOpts19)
        $pinReplay = $disp19b.DispatchSignedRemoteAsync($pinSigned).GetAwaiter().GetResult()
        $pinCountAfter = @($fakeData19.Calls | Where-Object { $_ -ceq 'pin:alpha:CANONR-9999' }).Count

        # Everyday Ask -> Decline and Timeout
        $holdTask = $disp19.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'queue pause' 'ctl-19'), $key19)))
        $sw19.Restart()
        while ($cq19.PendingCount -lt 1 -and $sw19.ElapsedMilliseconds -lt 500) { Start-Sleep -Milliseconds 5 }
        $null = $cq19.Decline($cq19.GetPendingSnapshot()[0].ConsentId)
        $holdDecl = $holdTask.GetAwaiter().GetResult()
        $timeoutRes = $disp19.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'queue resume' 'ctl-19'), $key19))).GetAwaiter().GetResult()

        # High-risk: worker kill double-confirm fail & pass, script run confirm:device Ask cap, one-way release guard, setup * refused
        $killFail = $disp19.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'worker kill' 'ctl-19' @{ worker = 'w-1' }), $key19))).GetAwaiter().GetResult()
        $tNow19 = [DateTimeOffset]::UtcNow
        $killEnv = New-Req 'worker kill' 'ctl-19' @{ worker = 'w-1'; 'confirm-first' = 'id-1'; 'confirm-second' = 'id-2' } $tNow19
        $killEnv.DoubleConfirmation = [PQShell.Modern.RemoteBridge.RemoteDoubleConfirmation]::new()
        $killEnv.DoubleConfirmation.FirstId = 'id-1'; $killEnv.DoubleConfirmation.FirstAtUtc = $tNow19.AddSeconds(-10)
        $killEnv.DoubleConfirmation.SecondId = 'id-2'; $killEnv.DoubleConfirmation.SecondAtUtc = $tNow19.AddSeconds(-2)
        $killEnv.DoubleConfirmation.TargetWorkerId = 'w-1'
        $killPass = $disp19.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope($killEnv, $key19))).GetAwaiter().GetResult()

        $scriptTask = $disp19.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'script run' 'ctl-19' @{ preset = 'lint' }), $key19)))
        $sw19.Restart()
        while ($cq19.PendingCount -lt 1 -and $sw19.ElapsedMilliseconds -lt 500) { Start-Sleep -Milliseconds 5 }
        $scriptAsked = ($cq19.PendingCount -eq 1)
        $null = $cq19.Allow($cq19.GetPendingSnapshot()[0].ConsentId)
        $scriptRes = $scriptTask.GetAwaiter().GetResult()

        $releaseRefused = $disp19.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'build run' 'ctl-19' @{ project = 'alpha:publish' }), $key19))).GetAwaiter().GetResult()
        $setupRefused = $disp19.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'setup grant' 'ctl-19' @{ device = 'ctl-19'; class = 'runs-code'; consent = 'always' }), $key19))).GetAwaiter().GetResult()
        $unkVerb = $disp19.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'bogus verb' 'ctl-19'), $key19))).GetAwaiter().GetResult()

        # Ask-on-PC revoke mid-wait
        $revTask = $disp19.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'ticket release' 'ctl-19' @{ target = 'alpha' }), $key19)))
        $sw19.Restart()
        while ($cq19.PendingCount -lt 1 -and $sw19.ElapsedMilliseconds -lt 500) { Start-Sleep -Milliseconds 5 }
        $null = $pair19.RevokeDevice('ctl-19')
        $revMidRes = $revTask.GetAwaiter().GetResult()

        # UnknownVerb exit code = 10, Expired exit code = 2
        $exitCodesOk = ([PQShell.Modern.RemoteBridge.RemoteOutcomes]::ExitCodeOf($Outcome::UnknownVerb) -eq 10 -and
            [PQShell.Modern.RemoteBridge.RemoteOutcomes]::ExitCodeOf($Outcome::Expired) -eq 2 -and
            [PQShell.Modern.RemoteBridge.RemoteOutcomes]::ExitCodeOf($Outcome::Failed) -eq 1)

        # Loopback TLS integration with CreateServerHandler
        $r19t = New-Root 'case19-tls'
        $s19t = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r19t)
        $c19t = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::new($r19t)
        $p19t = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($s19t)
        $h19t = [PQShell.Modern.RemoteBridge.RemoteStreamHub]::new()
        $a19t = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r19t)
        $rg19t = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r19t)
        $q19t = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new(4, [TimeSpan]::FromSeconds(60), $null, $p19t)
        $d19t = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($s19t, $rg19t, $a19t, $q19t, $fakeData19, $fakeObs19, $null, $fakeHooks19)
        $cfg19t = $Config::CreateDefault(); $cfg19t.ListenPort = 47831; $cfg19t.Enabled = $true; $s19t.Save($cfg19t)
        $opt19t = [PQShell.Modern.RemoteBridge.RemoteBridgeServerOptions]::new()
        $opt19t.AllowEphemeralPortForTesting = $true; $opt19t.OverrideBindPort = 0
        $srv19t = [PQShell.Modern.RemoteBridge.RemoteBridgeServer]::new($s19t, $c19t, $p19t, $h19t, $a19t, $rg19t, $d19t.CreateServerHandler(), $null, $opt19t)
        try {
            $st19t = $srv19t.StartAsync().GetAwaiter().GetResult()
            $ps19t = $p19t.StartPairingSession('localhost', '127.0.0.1', 47831, $srv19t.CertSha256Fingerprint, $srv19t.SpkiSha256Fingerprint)
            $pw19t = $WireReq::new(); $pw19t.Endpoint = '/v1/pair'
            $pw19t.Pair = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
            $pw19t.Pair.Token = $ps19t.Token; $pw19t.Pair.DeviceId = 'tls-disp'; $pw19t.Pair.DeviceName = 'TLS Disp'; $pw19t.Pair.PublicKeySpkiBase64 = [Convert]::ToBase64String($key19.ExportSubjectPublicKeyInfo())
            $null = Invoke-BridgeRpc $srv19t.BoundPort $pw19t
            $dv19t = $s19t.Load().Config.FindDevice('tls-disp').Clone(); $dv19t.ReadOnlyGrant = $Level::Always; $null = $s19t.TryUpdateDevice($Origin::LocalPerson, $dv19t)
            $cw19t = $WireReq::new(); $cw19t.Endpoint = '/v1/command'
            $cw19t.Command = $AuthType::SignEnvelope((New-Req 'dashboard summary' 'tls-disp'), $key19, $true, $false)
            $cr19t = Invoke-BridgeRpc $srv19t.BoundPort $cw19t
            $tlsHandlerOk = ($st19t.Started -and $cr19t.Ok -and $cr19t.CommandResult.Data.Contains('"queueOrder":"rank"'))
        } finally {
            $srv19t.Dispose()
            $q19t.Dispose()
        }

        Assert-Case 'dispatcher: 3 risk tiers, Ask-on-PC allow/decline/timeout/revoke-mid-wait, force-kill double-confirm, replay across restart, release guard, setup refusal & TLS handler' (
            $exitCodesOk -and
            $roQueue.Result.Outcome.ToString() -ceq 'Done' -and $roQueue.Result.Data.Contains('CANONR-9999') -and
            $roSpec.Result.Outcome.ToString() -ceq 'Done' -and $roSpec.Result.Data.Contains('Demo Spec') -and
            $pinRes.Result.Outcome.ToString() -ceq 'Done' -and $pinCountBefore -eq 1 -and
            $pinReplay.Result.Outcome.ToString() -ceq 'Done' -and $pinCountAfter -eq 1 -and
            $holdDecl.Result.Outcome.ToString() -ceq 'Declined' -and $holdDecl.Result.ExitCode -eq 16 -and
            $timeoutRes.Result.Outcome.ToString() -ceq 'Declined' -and $timeoutRes.Result.Reason -ceq 'consent-timeout' -and
            $killFail.Result.Outcome.ToString() -ceq 'Refused' -and $killFail.Result.Reason -ceq 'double-confirmation-required' -and
            $killPass.Result.Outcome.ToString() -ceq 'Done' -and ($fakeHooks19.Calls -contains 'kill:w-1') -and
            $scriptAsked -and $scriptRes.Result.Outcome.ToString() -ceq 'Done' -and ($fakeHooks19.Calls -contains 'script:lint') -and
            $releaseRefused.Result.Outcome.ToString() -ceq 'Refused' -and $releaseRefused.Result.Reason -ceq 'one-way-release-forbidden' -and
            $setupRefused.Result.Outcome.ToString() -ceq 'NotPermitted' -and $setupRefused.Result.Reason -ceq 'setup-is-local-only' -and
            $unkVerb.Result.Outcome.ToString() -ceq 'UnknownVerb' -and $unkVerb.Result.ExitCode -eq 10 -and
            $revMidRes.Result.Outcome.ToString() -ceq 'NotPermitted' -and $revMidRes.Result.ExitCode -eq 12 -and
            $tlsHandlerOk
        )
    } finally {
        $key19.Dispose()
        $cq19.Dispose()
    }

    # ---- 20 RemoteStreamAdapters: Observatory, TerminalMirror, and PortfolioState coalescing delta adapters ----
    $hub20 = [PQShell.Modern.RemoteBridge.RemoteStreamHub]::new()
    $feed20 = [PQShell.Modern.RemoteBridge.Tests.FakeObservatoryFeed]::new()
    $adOpts20 = [PQShell.Modern.RemoteBridge.RemoteStreamAdapterOptions]::new()
    $adOpts20.WorkerCoalesceWindow = [TimeSpan]::FromSeconds(10)
    $adOpts20.TerminalCoalesceWindow = [TimeSpan]::FromSeconds(10)
    $adOpts20.PortfolioCoalesceWindow = [TimeSpan]::FromSeconds(10)
    $adapters20 = [PQShell.Modern.RemoteBridge.RemoteStreamAdapters]::new($hub20, $feed20, $adOpts20)
    $sub20 = $hub20.Subscribe('dev-20', [string[]]@('workers', 'terminal', 'alerts', 'queues', 'portfolio'))
    try {
        # Coalesce 2 Observatory bursts -> single workers.delta + alerts.updated
        $obs1 = [PQShell.Modern.Observatory.ObservatorySnapshot]@{ Sequence = 1; CapturedAtUtc = [DateTime]::UtcNow }
        $obs2 = [PQShell.Modern.Observatory.ObservatorySnapshot]@{ Sequence = 2; CapturedAtUtc = [DateTime]::UtcNow; QuietWarningCount = 1; ActiveWorkers = [PQShell.Modern.Observatory.WorkerCardSnapshot[]]@([PQShell.Modern.Observatory.WorkerCardSnapshot]@{ Slot = 1; Pid = 500; Repo = 'alpha'; TicketId = 'T-1'; PhasePill = 'Editing'; AlertLevel = [PQShell.Modern.Observatory.ObservatoryAlertLevel]::QuietWarning; AlertReason = 'quiet' }) }
        $feed20.Emit($obs1); $feed20.Emit($obs2)
        $adapters20.Observatory.FlushNow()

        # TerminalMirror snapshot + 2 coalesced output chunks + resize + failed state alert
        $meta20 = [PQShell.Modern.Terminal.TerminalSessionMetadata]::new('sess-1', 'alpha', [PQShell.Modern.Terminal.TerminalSessionType]::Agent, 'Agent 1', 'P:\tmp', 'pwsh', [DateTimeOffset]::UtcNow)
        $snap20 = [PQShell.Modern.Terminal.TerminalSessionSnapshot]::new($meta20, [PQShell.Modern.Terminal.TerminalSessionState]::Running, 120, 30, 999, $null, $false, 1, 1, [DateTimeOffset]::UtcNow, [PQShell.Modern.Terminal.TerminalMirrorChunk[]]@())
        $adapters20.Terminal.OnSnapshot($snap20)
        $adapters20.Terminal.OnOutputChunk([PQShell.Modern.Terminal.TerminalMirrorChunk]::new('sess-1', 2, [DateTimeOffset]::UtcNow, [Text.Encoding]::UTF8.GetBytes('hello '), 'hello '))
        $adapters20.Terminal.OnOutputChunk([PQShell.Modern.Terminal.TerminalMirrorChunk]::new('sess-1', 3, [DateTimeOffset]::UtcNow, [Text.Encoding]::UTF8.GetBytes('world'), 'world'))
        $adapters20.Terminal.FlushNow()
        $adapters20.Terminal.OnResized([PQShell.Modern.Terminal.TerminalMirrorResizeEvent]::new('sess-1', 4, [DateTimeOffset]::UtcNow, 140, 40))
        $adapters20.Terminal.OnStateChanged([PQShell.Modern.Terminal.TerminalMirrorStateEvent]::new('sess-1', 5, [DateTimeOffset]::UtcNow, [PQShell.Modern.Terminal.TerminalSessionState]::Running, [PQShell.Modern.Terminal.TerminalSessionState]::Failed, 1, 'crash'))

        # PortfolioState refresh bursts coalesced
        $pSnap1 = [PQShell.Modern.Data.PortfolioSnapshot]::new()
        $pSnap2 = [PQShell.Modern.Data.PortfolioSnapshot]::new()
        $pSnap2.QueueOrder = 'rank'; $pSnap2.StopState.Paused = $true
        $pRow20 = [PQShell.Modern.Data.PortfolioQueueRow]::new(); $pRow20.Repo = 'alpha'; $pRow20.Id = 'T-2'; $pRow20.IsPinned = $true
        $pSnap2.Queue.Rows.Add($pRow20)
        $adapters20.Portfolio.PublishPortfolioRefresh($pSnap1)
        $adapters20.Portfolio.PublishPortfolioRefresh($pSnap2)
        $adapters20.Portfolio.FlushNow()

        $evTypes = [System.Collections.Generic.List[string]]::new()
        $termText = ''
        $f20 = $null
        while ($sub20.Reader.TryRead([ref]$f20)) {
            if ($f20.Type -ceq 'event' -and $null -ne $f20.Event) {
                $evTypes.Add($f20.Event.EventType)
                if ($f20.Event.EventType -ceq 'terminal.output') { $termText = $f20.Event.DataJson }
            }
        }
        $tracked20 = $adapters20.Terminal.GetTrackedSessions()
        $adapters20.Dispose()
        $unsubOk = ($feed20.SubscriberCount -eq 0)

        Assert-Case 'stream adapters: observatory/terminal/portfolio bursts coalesce into compact deltas, emit alerts, track sessions & unsubscribe on dispose' (
            $unsubOk -and
            @($evTypes | Where-Object { $_ -ceq 'workers.delta' }).Count -eq 1 -and
            ($evTypes -contains 'alerts.updated') -and
            ($evTypes -contains 'terminal.snapshot') -and
            @($evTypes | Where-Object { $_ -ceq 'terminal.output' }).Count -eq 1 -and
            $termText.Contains('hello world') -and
            ($evTypes -contains 'terminal.resized') -and
            ($evTypes -contains 'terminal.state') -and
            ($evTypes -contains 'terminal.alert') -and
            @($evTypes | Where-Object { $_ -ceq 'portfolio.summary' }).Count -eq 1 -and
            ($evTypes -contains 'queues.delta') -and
            ($evTypes -contains 'alerts.stop-state') -and
            $tracked20.Count -eq 1 -and $tracked20[0].Columns -eq 140 -and $tracked20[0].State -ceq 'failed'
        )
    } finally {
        $sub20.Dispose()
        $adapters20.Dispose()
    }

    # ---- 21 LocalAppCommandHandler & Program.cs early CLI dispatch ----
    $progSrc21 = [IO.File]::ReadAllText((Join-Path $modernRoot 'Program.cs'))
    $idxCli = $progSrc21.IndexOf('LocalAppCommandHandler.ShouldHandle', [StringComparison]::Ordinal)
    $idxUi = $progSrc21.IndexOf('new ModernShellWindow(', [StringComparison]::Ordinal)
    $idxCtx = $progSrc21.IndexOf('DispatcherSynchronizationContext', [StringComparison]::Ordinal)
    $progOrderOk = ($idxCli -gt 0 -and $idxUi -gt $idxCli -and $idxCtx -gt $idxCli)

    $CliType = [PQShell.Modern.RemoteBridge.LocalAppCommandHandler]
    $shouldOk = (
        (-not $CliType::ShouldHandle([string[]]@())) -and
        (-not $CliType::ShouldHandle([string[]]@('--stage-verify', 'out'))) -and
        (-not $CliType::ShouldHandle([string[]]@('show', '--page', 'external-control'))) -and
        $CliType::ShouldHandle([string[]]@('show', '--page', 'external-control', '--json')) -and
        $CliType::ShouldHandle([string[]]@('status', '--json')) -and
        $CliType::ShouldHandle([string[]]@('setup', 'status', '--json'))
    )

    $r21 = New-Root 'case21'
    $store21 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r21)
    $ring21 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r21)
    $audit21 = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r21)
    $pair21 = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store21)
    $cq21 = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new(4, [TimeSpan]::FromSeconds(60), $null, $pair21)
    $verifier21 = [PQShell.Modern.RemoteBridge.Tests.FakeCallerSessionVerifier]::new()
    $disp21 = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store21, $ring21, $audit21, $cq21)
    $cli21 = [PQShell.Modern.RemoteBridge.LocalAppCommandHandler]::new($store21, $pair21, $audit21, $disp21, $cq21, $verifier21)
    $key21 = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        $sess21 = $pair21.StartPairingSession('localhost', '127.0.0.1', 47831, ('e' * 64), ('f' * 64))
        $er21 = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
        $er21.Token = $sess21.Token; $er21.DeviceId = 'cli-phone'; $er21.DeviceName = 'CLI Phone'; $er21.PublicKeySpkiBase64 = [Convert]::ToBase64String($key21.ExportSubjectPublicKeyInfo())
        $null = $pair21.CompletePairing($er21)

        # Shared verb JSON + --result file
        $resultFile21 = Join-Path $r21 'status-data.json'
        $swOut = [IO.StringWriter]::new(); $swErr = [IO.StringWriter]::new()
        $codeStatus = $cli21.ExecuteAndWriteAsync([string[]]@('status', '--json', '--result', $resultFile21), $swOut, $swErr).GetAwaiter().GetResult()
        $statusJson = $swOut.ToString().Trim() | ConvertFrom-Json
        $resultFileOk = (Test-Path -LiteralPath $resultFile21) -and ([IO.File]::ReadAllText($resultFile21).Contains('"listening"'))

        # Unknown verb / bad option -> exit 10
        $resUnk = $cli21.ExecuteAsync([string[]]@('no-such-verb', '--json')).GetAwaiter().GetResult()
        $resBadOpt = $cli21.ExecuteAsync([string[]]@('status', '--bogus=1')).GetAwaiter().GetResult()

        # CANONR-1419: antivirus verbs - --yes gate, hook answer mapped unchanged, no hook means failed
        $avNoYes = $cli21.ExecuteAsync([string[]]@('antivirus', 'add')).GetAwaiter().GetResult()
        $avNoHook = $cli21.ExecuteAsync([string[]]@('antivirus', 'status')).GetAwaiter().GetResult()
        $avAns = [PQShell.Modern.RemoteBridge.LocalAntivirusAnswer]::new()
        $avAns.Status = 'failed'; $avAns.ExitCode = 11; $avAns.Reason = 'target-missing'; $avAns.DataJson = '{"state":"unknown"}'
        $script:avSeen = @()
        $cli21.AntivirusHook = [Func[string, PQShell.Modern.RemoteBridge.LocalAntivirusAnswer]] { param($a) $script:avSeen += $a; $avAns }
        $avMissing = $cli21.ExecuteAsync([string[]]@('antivirus', 'add', '--yes')).GetAwaiter().GetResult()
        $avAns.Status = 'refused'; $avAns.ExitCode = 12; $avAns.Reason = 'needs-person'
        $avPerson = $cli21.ExecuteAsync([string[]]@('antivirus', 'remove')).GetAwaiter().GetResult()
        $avPath = $cli21.ExecuteAsync([string[]]@('antivirus', 'add', '--yes', 'C:\Windows')).GetAwaiter().GetResult()
        $cli21.AntivirusHook = $null
        Assert-Case 'antivirus: add needs --yes, no path is accepted, target-missing is failed 11, needs-person is refused 12' ($avNoYes.ExitCode -eq 10 -and $avNoYes.Reason -ceq 'bad-argument' -and $avNoHook.ExitCode -eq 1 -and $avMissing.Status -ceq 'failed' -and $avMissing.ExitCode -eq 11 -and $avMissing.Reason -ceq 'target-missing' -and $avPerson.Status -ceq 'refused' -and $avPerson.ExitCode -eq 12 -and $avPath.ExitCode -eq 10 -and ($script:avSeen -join ',') -ceq 'add,remove')

        # setup listen on requires --yes; off works without --yes
        $listenNoYes = $cli21.ExecuteAsync([string[]]@('setup', 'listen', 'on', '--port', '47831')).GetAwaiter().GetResult()
        $listenYes = $cli21.ExecuteAsync([string[]]@('setup', 'listen', 'on', '--port', '47831', '--yes')).GetAwaiter().GetResult()
        $listenOff = $cli21.ExecuteAsync([string[]]@('setup', 'listen', 'off')).GetAwaiter().GetResult()

        # setup grant: --yes widening gate, narrowing without --yes, --tier all refused, confirm:device cap, --class & --verb
        $grantTierNoYes = $cli21.ExecuteAsync([string[]]@('setup', 'grant', 'cli-phone', '--tier', 'everyday', '--consent', 'ask')).GetAwaiter().GetResult()
        $grantTierYes = $cli21.ExecuteAsync([string[]]@('setup', 'grant', 'cli-phone', '--tier', 'everyday', '--consent', 'always', '--yes')).GetAwaiter().GetResult()
        $grantNarrow = $cli21.ExecuteAsync([string[]]@('setup', 'grant', 'cli-phone', '--tier', 'everyday', '--consent', 'ask')).GetAwaiter().GetResult()
        $evAfterNarrow = $store21.Load().Config.FindDevice('cli-phone').EverydayGrant
        $grantClassYes = $cli21.ExecuteAsync([string[]]@('setup', 'grant', 'cli-phone', '--class', 'reads-user-data', '--consent', 'always', '--yes')).GetAwaiter().GetResult()
        $grantAllRef = $cli21.ExecuteAsync([string[]]@('setup', 'grant', 'cli-phone', '--tier', 'all', '--consent', 'always', '--yes')).GetAwaiter().GetResult()
        $grantScriptAlways = $cli21.ExecuteAsync([string[]]@('setup', 'grant', 'cli-phone', '--verb', 'script run', '--consent', 'always', '--yes')).GetAwaiter().GetResult()
        $grantScriptAsk = $cli21.ExecuteAsync([string[]]@('setup', 'grant', 'cli-phone', '--verb', 'script run', '--consent', 'ask', '--yes')).GetAwaiter().GetResult()

        $setupStatus = $cli21.ExecuteAsync([string[]]@('setup', 'status', '--json')).GetAwaiter().GetResult()
        $setupStatusRaw = $setupStatus.Data.GetRawText()

        # Same-user/session/elevation denial
        $verifier21.Allowed = $false; $verifier21.Reason = 'different-session'
        $deniedSession = $cli21.ExecuteAsync([string[]]@('setup', 'status')).GetAwaiter().GetResult()
        $verifier21.Allowed = $true; $verifier21.Reason = 'ok'

        # Revoke without --yes
        $revoked21 = $cli21.ExecuteAsync([string[]]@('setup', 'revoke', 'cli-phone')).GetAwaiter().GetResult()

        $auditRaw21 = [IO.File]::ReadAllText($audit21.FilePath)
        $c21 = [ordered]@{
            progOrderOk = $progOrderOk
            shouldOk = $shouldOk
            codeStatus = ($codeStatus -eq 0 -and $statusJson.schemaVersion -eq 1 -and $statusJson.command -ceq 'status' -and $statusJson.verdict -ceq 'Done' -and $resultFileOk)
            exit10 = ($resUnk.ExitCode -eq 10 -and $resBadOpt.ExitCode -eq 10)
            listen = ($listenNoYes.ExitCode -eq 10 -and $listenNoYes.Reason -ceq 'yes-required' -and $listenYes.ExitCode -eq 0 -and $listenOff.ExitCode -eq 0 -and -not $store21.Load().Config.Enabled)
            grant = ($grantTierNoYes.ExitCode -eq 10 -and $grantTierYes.ExitCode -eq 0 -and $grantNarrow.ExitCode -eq 0 -and $evAfterNarrow -eq $Level::Ask -and $grantClassYes.ExitCode -eq 0 -and $grantAllRef.ExitCode -eq 10)
            scriptCap = ($grantScriptAlways.ExitCode -eq 10 -and $grantScriptAlways.Reason -ceq 'confirm-device-max-ask' -and $grantScriptAsk.ExitCode -eq 0)
            setupStatus = ($setupStatus.ExitCode -eq 0 -and $setupStatusRaw.Contains('"verbs"') -and $setupStatusRaw.Contains('"classes"'))
            deniedSession = ($deniedSession.ExitCode -eq 12 -and $deniedSession.Reason -ceq 'different-session')
            revoked = ($revoked21.ExitCode -eq 0 -and $store21.Load().Config.FindDevice('cli-phone').Revoked)
            audit = ($auditRaw21.Contains('"origin":"local-cli"') -and $auditRaw21.Contains('"callerPid":42424'))
        }
        $bad21 = @($c21.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
        Assert-Case 'local CLI: Program.cs early dispatch, JSON/--result, exit 10 guards, setup listen/grant/revoke/status, session check & callerPid audit' ($bad21.Count -eq 0)
    } finally {
        $key21.Dispose()
        $cq21.Dispose()
    }

    # ---- 22 ExternalControlViewModel: T1-T5 controller, pairing QR/expiry, presets, elevation, confirm:device cap, revoke & audit ----
    $r22 = New-Root 'case22'
    $inbox22 = New-Root 'case22-inbox'
    $null = New-Item -ItemType Directory -Force (Join-Path $inbox22 'new\pkt-1')
    $script:vmNow22 = [DateTimeOffset]::Parse('2026-12-25T17:00:00Z')
    $vmClk22 = [Func[DateTimeOffset]] { $script:vmNow22 }
    $store22 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r22)
    $certMgr22 = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::new($r22, $vmClk22)
    $pair22 = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store22, $vmClk22)
    $audit22 = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r22, $vmClk22)
    $cq22 = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new(4, [TimeSpan]::FromSeconds(60), $vmClk22, $pair22)
    $drive22 = [PQShell.Modern.RemoteBridge.RemoteDriveFallbackAdapter]::new($inbox22, $vmClk22)
    $rt22 = [PQShell.Modern.RemoteBridge.Tests.FakeExternalControlRuntime]::new()
    $vm22 = [PQShell.Modern.RemoteBridge.ExternalControlViewModel]::new($store22, $certMgr22, $pair22, $cq22, $audit22, $drive22, $rt22, $vmClk22)
    $key22a = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    $key22b = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        # T1: default OFF, port validation, start/ready/offline, cert fingerprint, Drive fallback, address validation
        $t1DefaultOff = (-not $vm22.IsListeningEnabled -and $vm22.StateAutomationId -ceq 'state-off' -and $vm22.DriveFallbackLine.Contains('Drive inbox:'))
        $t1NoPort = (-not $vm22.SetListeningEnabled($true).Succeeded)
        $badPorts = (-not $vm22.SetListenPort(80).Succeeded) -and (-not $vm22.SetListenPort(70000).Succeeded) -and (-not $vm22.SetListenPortText('abc').Succeeded) -and ($vm22.ListenPort -eq 0)
        $goodPort = $vm22.SetListenPort(47831).Succeeded -and $vm22.ListenPort -eq 47831
        $badAddr = (-not $vm22.SetNetworkAddresses('bad host!', '', '').Succeeded) -and (-not $vm22.SetNetworkAddresses('127.0.0.1', 'bad host!', '').Succeeded)
        $goodAddr = $vm22.SetNetworkAddresses('127.0.0.1', 'home.example.net', '192.168.1.42').Succeeded
        $rot22 = $vm22.RotateCertificate()
        $rt22.CertSha256Fingerprint = $vm22.CertSha256Fingerprint
        $rt22.SpkiSha256Fingerprint = $vm22.SpkiSha256Fingerprint
        $t1On = $vm22.SetListeningEnabled($true).Succeeded -and $vm22.StateAutomationId -ceq 'state-ready' -and $rt22.StartCalls -eq 1
        $rt22.IsListening = $false
        $vm22.Refresh()
        $t1Offline = ($vm22.StateAutomationId -ceq 'state-offline')
        $rt22.IsListening = $true
        $vm22.Refresh()

        # T3 pairing: QR matrix, 256-bit token, 120 s countdown, expiry on clock advance
        $pairStart = $vm22.StartPairing(120)
        $pView = $vm22.ActivePairing
        $pairOk = $pairStart.Succeeded -and $null -ne $pView -and $null -ne $pView.QrMatrix -and $pView.QrMatrix.Size -ge 21 -and $pView.Token.Length -ge 40 -and $pView.PairingUri.StartsWith('pqshell-pair://v1?') -and $pView.RemainingSeconds -eq 120
        $script:vmNow22 = $script:vmNow22.AddSeconds(121)
        $vm22.Refresh()
        $pairExpired = ($null -eq $vm22.ActivePairing)

        # Enroll two devices through pairing service
        $pair22.StartPairingSession('home.example.net', '192.168.1.42', 47831, $vm22.CertSha256Fingerprint, $vm22.SpkiSha256Fingerprint, 120) | Out-Null
        $er22a = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
        $er22a.Token = $pair22.GetActiveSession().Token; $er22a.DeviceId = 'phone-a'; $er22a.DeviceName = 'Pixel A'; $er22a.PublicKeySpkiBase64 = [Convert]::ToBase64String($key22a.ExportSubjectPublicKeyInfo())
        $null = $pair22.CompletePairing($er22a)
        $pair22.StartPairingSession('home.example.net', '192.168.1.42', 47831, $vm22.CertSha256Fingerprint, $vm22.SpkiSha256Fingerprint, 120) | Out-Null
        $er22b = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
        $er22b.Token = $pair22.GetActiveSession().Token; $er22b.DeviceId = 'phone-b'; $er22b.DeviceName = 'Pixel B'; $er22b.PublicKeySpkiBase64 = [Convert]::ToBase64String($key22b.ExportSubjectPublicKeyInfo())
        $null = $pair22.CompletePairing($er22b)
        $rt22.DeviceStreamCounts['phone-a'] = 1
        $vm22.Refresh()
        $devListOk = ($vm22.Devices.Count -eq 2 -and ($vm22.Devices | Where-Object { $_.DeviceId -ceq 'phone-a' }).StatusBadge -ceq 'Online (streaming)')

        # T3 presets, elevation confirmation with Cancel default, confirm:device cap, undo
        $vm22.SelectTarget('phone-a')
        $roRes = $vm22.ApplyRiskPreset([PQShell.Modern.RemoteBridge.ExternalControlRiskPreset]::ReadOnly)
        $roOk = $roRes.Applied -and (-not $roRes.NeedsConfirmation) -and $store22.Load().Config.FindDevice('phone-a').ReadOnlyGrant -eq $Level::Always
        $evAsk = $vm22.ApplyRiskPreset([PQShell.Modern.RemoteBridge.ExternalControlRiskPreset]::EverydayControl, $false)
        $evBlocked = $evAsk.NeedsConfirmation -and $null -ne $evAsk.Confirmation -and $evAsk.Confirmation.DefaultIsCancel -and ($evAsk.Confirmation.AffectedClasses -contains 'writes-user-data') -and $store22.Load().Config.FindDevice('phone-a').EverydayGrant -eq $Level::None
        $evYes = $vm22.ApplyRiskPreset([PQShell.Modern.RemoteBridge.ExternalControlRiskPreset]::EverydayControl, $true)
        $hiAsk = $vm22.ApplyRiskPreset([PQShell.Modern.RemoteBridge.ExternalControlRiskPreset]::HighRiskControl, $false)
        $hiYes = $vm22.ApplyRiskPreset([PQShell.Modern.RemoteBridge.ExternalControlRiskPreset]::HighRiskControl, $true)
        $scriptSpec22 = $Catalog::Find('script run')
        $scriptCappedAfterHi = ([PQShell.Modern.RemoteBridge.RemotePermissionEvaluator]::EffectiveGrant($store22.Load().Config.FindDevice('phone-a'), $scriptSpec22) -eq $Level::Ask)
        $pinVerbAsk = $vm22.SetVerbGrant('ticket pin', $Level::Always, $false)
        $scriptDirectCap = $vm22.SetVerbGrant('script run', $Level::Always, $true)
        $scriptStillAsk = ($scriptDirectCap.Reason -ceq 'confirm-device-capped-at-ask' -and [PQShell.Modern.RemoteBridge.RemotePermissionEvaluator]::EffectiveGrant($store22.Load().Config.FindDevice('phone-a'), $scriptSpec22) -eq $Level::Ask)
        $undoOk = $vm22.CanUndo -and $vm22.UndoSummary.StartsWith('Changed: ') -and $vm22.UndoLastGrantChange().Succeeded -and $store22.Load().Config.FindDevice('phone-a').HighRiskGrant -eq $Level::None
        $noAccessOk = $vm22.ApplyRiskPreset([PQShell.Modern.RemoteBridge.ExternalControlRiskPreset]::NoAccess).Applied
        $noAccessSafe = ([PQShell.Modern.RemoteBridge.RemotePermissionEvaluator]::EffectiveGrant($store22.Load().Config.FindDevice('phone-a'), $Catalog::Find('status')) -eq $Level::None)
        $pinElevateAsk = $vm22.SetVerbGrant('ticket pin', $Level::Always, $false)
        $pinElevateOk = $pinElevateAsk.NeedsConfirmation -and $null -ne $pinElevateAsk.Confirmation -and $pinElevateAsk.Confirmation.DefaultIsCancel -and ($pinElevateAsk.Confirmation.AffectedClasses -contains 'writes-user-data')

        # T3 mixed row check on all-devices
        $vm22.SelectTarget('phone-b')
        $null = $vm22.ApplyRiskPreset([PQShell.Modern.RemoteBridge.ExternalControlRiskPreset]::ReadOnly)
        $vm22.SelectTarget('all-devices')
        $mixedGroups = $vm22.GetVerbGroups()
        $readsGroup = @($mixedGroups | Where-Object { $_.RiskClass -ceq 'reads-user-data' })[0]
        $mixedOk = ($readsGroup.IsMixed -and $readsGroup.Badge -ceq 'differs')

        # T2: Ask-on-PC allow, decline, and revoke mid-wait
        $devA = $store22.Load().Config.FindDevice('phone-a')
        $t2AllowTask = $cq22.RequestConsentAsync($devA, (New-Req 'ticket pin' 'phone-a' @{ project = 'alpha'; id = 'X-1' }))
        $t2Shown = ($vm22.HasPendingConsents -and $vm22.PendingConsents.Count -eq 1 -and $vm22.PendingConsents[0].RemainingSeconds -gt 0)
        $t2AllowClicked = $vm22.AllowPendingConsent($vm22.PendingConsents[0].ConsentId)
        $t2AllowRes = $t2AllowTask.GetAwaiter().GetResult()
        $t2Hidden = (-not $vm22.HasPendingConsents)
        $t2DecTask = $cq22.RequestConsentAsync($devA, (New-Req 'queue pause' 'phone-a'))
        $t2DecClicked = $vm22.DeclinePendingConsent($vm22.PendingConsents[0].ConsentId)
        $t2DecRes = $t2DecTask.GetAwaiter().GetResult()
        $t2RevTask = $cq22.RequestConsentAsync($devA, (New-Req 'queue resume' 'phone-a'))
        $revEvents = 0
        $revSub = [EventHandler[PQShell.Modern.RemoteBridge.RemoteDeviceRevokedEventArgs]] { $script:revEvents++ }
        $pair22.add_DeviceRevoked($revSub)
        $revRes = $vm22.RevokeDevice('phone-a')
        $pair22.remove_DeviceRevoked($revSub)
        $t2RevRes = $t2RevTask.GetAwaiter().GetResult()
        $revOk = $revRes.Succeeded -and $store22.Load().Config.FindDevice('phone-a').Revoked -and (-not ($vm22.Devices | Where-Object { $_.DeviceId -ceq 'phone-a' })) -and $t2RevRes.Outcome.ToString() -ceq 'NotPermitted'

        # T4 & T5: accepted groups order & audit viewer newest-first + outcome words + filter
        $accGroups = $vm22.GetAcceptedCommandGroups()
        $accCount = ($accGroups | ForEach-Object { $_.Rows.Count } | Measure-Object -Sum).Sum
        $expectedRemoteCount = @($Catalog::All | Where-Object { $_.IsRemote }).Count
        $t4Ok = ($accGroups[0].RiskClass -ceq 'safe' -and $accCount -eq $expectedRemoteCount -and $accGroups[0].AcceptedAutomationId -ceq 'accepted-class.safe')

        $sealedEntry = [PQShell.Modern.RemoteBridge.RemoteAuditEntry]::new()
        $sealedEntry.TimeUtc = $script:vmNow22.AddSeconds(1); $sealedEntry.DeviceId = 'intruder'; $sealedEntry.Verb = 'queue list'
        $sealedEntry.RiskClass = 'reads-user-data'; $sealedEntry.Tier = 'ReadOnly'; $sealedEntry.Outcome = $Outcome::SealedFailed; $sealedEntry.Reason = 'bad-sig'
        $audit22.Append($sealedEntry)
        $deniedEntry = [PQShell.Modern.RemoteBridge.RemoteAuditEntry]::new()
        $deniedEntry.TimeUtc = $script:vmNow22.AddSeconds(2); $deniedEntry.DeviceId = 'phone-b'; $deniedEntry.DeviceName = 'Pixel B'; $deniedEntry.Verb = 'worker kill'
        $deniedEntry.RiskClass = 'leaves-machine'; $deniedEntry.Tier = 'HighRisk'; $deniedEntry.Outcome = $Outcome::NotPermitted; $deniedEntry.Reason = 'no-grant'
        $audit22.Append($deniedEntry)
        $vm22.Refresh()
        $t5OrderOk = ($vm22.AuditEntries.Count -ge 2 -and $vm22.AuditEntries[0].OutcomeWord -ceq 'not allowed' -and $vm22.AuditEntries[1].OutcomeWord -ceq 'could not be opened' -and $vm22.AuditEntries[1].IsUnverified)
        $vm22.SetAuditFilter('intruder', 'sealedfailed')
        $t5FilterOk = ($vm22.AuditEntries.Count -eq 1 -and $vm22.AuditEntries[0].DeviceId -ceq 'intruder')
        $vm22.SetAuditFilter('', 'all')

        # T1 switch off stops runtime
        $t1OffOk = $vm22.SetListeningEnabled($false).Succeeded -and $vm22.StateAutomationId -ceq 'state-off' -and $rt22.StopCalls -ge 1

        $c22 = [ordered]@{
            t1DefaultOff = $t1DefaultOff; t1NoPort = $t1NoPort; badPorts = $badPorts; goodPort = $goodPort
            badAddr = $badAddr; goodAddr = $goodAddr; rot22 = $rot22.Succeeded
            t1On = $t1On; t1Offline = $t1Offline; t1OffOk = $t1OffOk
            pairOk = $pairOk; pairExpired = $pairExpired; devListOk = $devListOk
            roOk = $roOk; evBlocked = $evBlocked; evYes = $evYes.Applied
            hiAsk = ($hiAsk.NeedsConfirmation -and $hiAsk.Confirmation.AffectedClasses.Count -ge 3)
            hiYes = $hiYes.Applied; scriptCappedAfterHi = $scriptCappedAfterHi
            pinVerbAsk = (-not $pinVerbAsk.NeedsConfirmation); scriptStillAsk = $scriptStillAsk
            undoOk = $undoOk; noAccessOk = ($noAccessOk -and $noAccessSafe); pinElevateOk = $pinElevateOk; mixedOk = $mixedOk
            t2Shown = $t2Shown; t2Allow = ($t2AllowClicked -and $t2AllowRes.IsAllowed -and $t2Hidden)
            t2Decline = ($t2DecClicked -and $t2DecRes.Outcome.ToString() -ceq 'Declined')
            revOk = $revOk; t4Ok = $t4Ok; t5OrderOk = $t5OrderOk; t5FilterOk = $t5FilterOk
        }
        $bad22 = @($c22.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
        if ($bad22.Count -gt 0) { "  case22 failed: $($bad22 -join ', ')" }
        Assert-Case 'ExternalControlViewModel: T1 switch/port/addr/cert/Drive, T2 allow/decline/revoke, T3 QR pairing/presets/elevation/confirm:device cap/undo/mixed, T4 & T5 audit filter' ($bad22.Count -eq 0)
    } finally {
        $vm22.Dispose()
        $cq22.Dispose()
        $key22a.Dispose()
        $key22b.Dispose()
    }

    # ---- 23 ExternalControlWindow static & W2/W3/W8/zero-hex guard with negative self-checks ----
    $winPath23 = Join-Path $modernRoot 'Ui\ExternalControlWindow.cs'
    $winExists23 = Test-Path -LiteralPath $winPath23 -PathType Leaf
    $rxW2Ctrl23 = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
    $rxW2Tpl23 = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
    $rxW2Kit23 = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
    $rxW2Win23 = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
    $rxW3Col23 = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
    $rxW8Wf23 = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
    $self23 = $rxW2Ctrl23.IsMatch('var b = new Button();') -and $rxW2Tpl23.IsMatch('new Style()') -and $rxW2Kit23.IsMatch('"Kit.Button"') -and $rxW2Win23.IsMatch('class X : KitWindow') -and $rxW3Col23.IsMatch('"#112233"') -and $rxW8Wf23.IsMatch('MessageBox.Show("x")')
    $winRaw23 = if ($winExists23) { [IO.File]::ReadAllText($winPath23) } else { '' }
    $winCode23 = Strip-CsComments $winRaw23
    $hygiene23 = $self23 -and $winExists23 -and
        (-not $rxW2Ctrl23.IsMatch($winCode23)) -and
        (-not $rxW2Tpl23.IsMatch($winCode23)) -and
        (-not $rxW2Kit23.IsMatch($winCode23)) -and
        (-not $rxW2Win23.IsMatch($winCode23)) -and
        (-not $rxW3Col23.IsMatch($winCode23)) -and
        (-not $rxW8Wf23.IsMatch($winCode23)) -and
        (-not $winRaw23.Contains('...')) -and
        ($winRaw23 -notmatch '[\u2013\u2014]')
    $requiredTokens23 = @(
        'DefaultWidth = 720', 'DefaultHeight = 600', 'MinWidth = 560', 'MinHeight = 480',
        'Modal = false', 'CloseOnEscape = true', 'HelpSurface =', 'HelpId =',
        'Activate()', 'ChoiceTableSetting', 'QuestionDialog', 'IsDefault = true',
        'QrCodeMatrix', 'OnRender', '"switch"', '"state-off"', '"state-ready"', '"state-offline"',
        '"t1"', '"t2"', '"t3"', '"t4"', '"t5"', '"t3-for"', 'ExternalControlViewModel.AllDevicesPickerId',
        '"col-command"', '"col-none"', '"col-ask"', '"col-always"', '"open-log"',
        'RichSurfacePaletteResolver', 'ThemeOrScaleChanged',
        '"my-devices"', '"my-devices-add"', '"my-devices-empty"',
        '"link-opt-in-note"', '"link-qr"', '"link-screen"', '"my-device."', '".remove"',
        '"access-mode"', '"access-mode.personal"', '"access-mode.strict"',
        'StartOneActLink', 'RemoveDevice', 'SetAccessMode'
    )
    $missingTokens23 = @($requiredTokens23 | Where-Object { -not $winRaw23.Contains($_) })
    $vmRaw23 = [IO.File]::ReadAllText((Join-Path $srcDir 'ExternalControlViewModel.cs'))
    $helpRaw23 = [IO.File]::ReadAllText((Join-Path $modernRoot 'Help\PqContextHelpTopics.cs'))
    $rxNoParanoidOrAdmin23 = [regex]::new('(?i)\b(?:paranoid|netsh|INetFw\w*|RunAs)\b')
    $noParanoidOrAdmin23 = (-not $rxNoParanoidOrAdmin23.IsMatch($winRaw23)) -and
        (-not $rxNoParanoidOrAdmin23.IsMatch($vmRaw23)) -and
        (-not $rxNoParanoidOrAdmin23.IsMatch($helpRaw23)) -and
        $rxNoParanoidOrAdmin23.IsMatch('Use paranoid mode') -and
        $rxNoParanoidOrAdmin23.IsMatch('netsh advfirewall') -and
        $rxNoParanoidOrAdmin23.IsMatch('INetFwPolicy2') -and
        $rxNoParanoidOrAdmin23.IsMatch('Verb = "RunAs"')
    $hasTitle23 = $vmRaw23.Contains('WindowTitle = "External control"') -and $winRaw23.Contains('ExternalControlViewModel.WindowTitle') -and $vmRaw23.Contains('AllDevicesPickerId = "all-devices"')
    if ($missingTokens23.Count -gt 0) { "  case23 missing tokens: $($missingTokens23 -join ', ')" }
    Assert-Case 'ExternalControlWindow: W2/W3/W8/zero-hex/house-style guards, WINDOW.md dims/ids, Personal/Strict UI, zero paranoid/firewall/admin & native QR OnRender' ($hygiene23 -and $noParanoidOrAdmin23 -and $hasTitle23 -and $missingTokens23.Count -eq 0)

    # ---- 24 RemoteBridgeRuntime lifecycle + shell/Settings/help/placement wiring ----
    $r24 = New-Root 'case24'
    $rtOpts24 = [PQShell.Modern.RemoteBridge.RemoteBridgeRuntimeOptions]::new()
    $rtOpts24.PortfolioRoot = $r24
    $rtOpts24.InboxRoot = (New-Root 'case24-inbox')
    $rt24 = [PQShell.Modern.RemoteBridge.RemoteBridgeRuntime]::new($null, $null, $null, $rtOpts24)
    $hooks24 = [PQShell.Modern.RemoteBridge.Tests.FakeHighRiskHooks]::new()
    try {
        $rt24FreshOff = (-not $rt24.IsEnabled -and -not $rt24.IsListening -and $rt24.BoundPort -eq 0 -and
            $rt24.GetIndicatorState().ToString() -ceq 'Off' -and $rt24.FormatShellStatusBadge() -ceq 'Off')
        $startIfOff24 = $rt24.StartIfEnabledAsync().GetAwaiter().GetResult()
        $startIfOffOk24 = (-not $startIfOff24.Started -and $startIfOff24.Reason -ceq 'listening-is-off' -and -not $rt24.IsListening)
        $rt24.SetHighRiskHooks($hooks24)
        $showArgs24 = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
        $showArgs24['page'] = 'external-control'
        $showRes24 = $rt24.Dispatcher.DispatchLocalAsync('show', $showArgs24, 1234).GetAwaiter().GetResult()
        $hookWired24 = ($showRes24.Outcome.ToString() -ceq 'Done' -and ($hooks24.Calls -contains 'page:external-control'))
        $rt24.Dispose()
        $rt24.Dispose()
    } finally {
        $rt24.Dispose()
    }

    $prog24 = [IO.File]::ReadAllText((Join-Path $modernRoot 'Program.cs'))
    $shell24 = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\ModernShellWindow.cs'))
    $boot24 = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\BootstrapShellSpec.cs'))
    $reg24 = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
    $host24 = [IO.File]::ReadAllText((Join-Path $modernRoot 'Host\PqKitHost.cs'))
    $state24 = [IO.File]::ReadAllText((Join-Path $modernRoot 'State\ModernUiState.cs'))
    $helpCat24 = [IO.File]::ReadAllText((Join-Path $modernRoot 'Help\PqContextHelpCatalog.cs'))
    $helpTop24 = [IO.File]::ReadAllText((Join-Path $modernRoot 'Help\PqContextHelpTopics.cs'))

    $grpStart24 = $boot24.IndexOf('var externalControlGroup', [StringComparison]::Ordinal)
    $grpEnd24 = $boot24.IndexOf('var terminalGroup', [StringComparison]::Ordinal)
    $grpBlock24 = if ($grpStart24 -ge 0 -and $grpEnd24 -gt $grpStart24) { $boot24.Substring($grpStart24, $grpEnd24 - $grpStart24) } else { '' }
    $grpRowCount24 = ([regex]::Matches($grpBlock24, '\bnew\s+(?:Bool|Choice|Number|Text|Action|Info|Custom)Setting\(')).Count
    $bootTwoRowOk24 = ($grpRowCount24 -eq 2 -and $grpBlock24.Contains('new BoolSetting("switch"') -and $grpBlock24.Contains('new ActionSetting("open"') -and
        -not $grpBlock24.Contains('EnabledWhen') -and $boot24.Contains('SetExternalControlEnabledFromSettings') -and
        $boot24.Contains('OpenExternalControl') -and $boot24.Contains('ExternalControlChanged'))

    $progWireOk24 = ($prog24.Contains('TryParseStartupShowPage') -and $prog24.Contains('HandleShowPage') -and $prog24.Contains('StopRemoteBridgeSync'))
    $shellWireOk24 = ($shell24.Contains('RemoteBridgeRuntime') -and $shell24.Contains('ExternalControlWindow') -and
        $shell24.Contains('OpenExternalControlWindow') -and $shell24.Contains('HandleShowPage') -and
        $shell24.Contains('shell.external-control') -and $shell24.Contains('External control:') -and
        $shell24.Contains('PublishPortfolioSnapshot') -and $shell24.Contains('StartIfEnabledAsync') -and
        $shell24.Contains('StopRemoteBridgeSync'))
    $regWireOk24 = ($reg24.Contains('RemoteBridgeRuntime') -and $reg24.Contains('AttachRemoteMirror'))
    $hostWireOk24 = ($host24.Contains('ExternalControlEnabledReader') -and $host24.Contains('ExternalControlToggleHandler') -and
        $host24.Contains('ExternalControlOpenHandler') -and $host24.Contains('ExternalControlStatusReader') -and
        $host24.Contains('ExternalControlChanged') -and $host24.Contains('SetExternalControlEnabledFromSettings') -and
        $host24.Contains('GetExternalControlPlacement') -and $host24.Contains('SaveExternalControlPlacement'))
    $stateWireOk24 = ($state24.Contains('ExternalControlPlacementKey') -and $state24.Contains('NormalizeExternalControlPlacement') -and
        $state24.Contains('GetExternalControlPlacement') -and $state24.Contains('SetExternalControlPlacement'))
    $helpWireOk24 = ($helpCat24.Contains('"dialog.external-control"') -and $helpCat24.Contains('"pqshell-external-control"') -and
        $helpCat24.Contains('"External control"') -and $helpTop24.Contains('"dialog.external-control"') -and
        $helpTop24.Contains('"t1"') -and $helpTop24.Contains('"t2"') -and $helpTop24.Contains('"t3"') -and
        $helpTop24.Contains('"t4"') -and $helpTop24.Contains('"t5"') -and
        (-not $helpCat24.Contains('...')) -and (-not $helpTop24.Contains('...')) -and
        ($helpCat24 -notmatch '[\u2013\u2014]') -and ($helpTop24 -notmatch '[\u2013\u2014]'))

    $c24 = [ordered]@{
        rt24FreshOff = $rt24FreshOff; startIfOffOk24 = $startIfOffOk24; hookWired24 = $hookWired24
        bootTwoRowOk24 = $bootTwoRowOk24; progWireOk24 = $progWireOk24; shellWireOk24 = $shellWireOk24
        regWireOk24 = $regWireOk24; hostWireOk24 = $hostWireOk24; stateWireOk24 = $stateWireOk24; helpWireOk24 = $helpWireOk24
    }
    $bad24 = @($c24.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
    if ($bad24.Count -gt 0) { "  case24 failed: $($bad24 -join ', ')" }
    Assert-Case 'RemoteBridgeRuntime & shell wiring: fresh off, idempotent dispose, Settings 2-row group, menu/status/show page, local placement & F1 help' ($bad24.Count -eq 0)

    # ---- 25 E2E Section 6 proof of all 4 CANONR-0943 owner criteria ----
    $r25 = New-Root 'case25'
    $inbox25 = New-Root 'case25-inbox'
    $fakeData25 = [PQShell.Modern.RemoteBridge.Tests.FakePortfolioDataService]::new()
    $fakeData25.PortfolioRoot = $r25
    $fakeData25.Snapshot.QueueOrder = 'rank'
    $qRow25 = [PQShell.Modern.Data.PortfolioQueueRow]::new()
    $qRow25.Repo = 'alpha'; $qRow25.Id = 'CANONR-9999'; $qRow25.Status = 'Approved'; $qRow25.Package = 1
    $fakeData25.Snapshot.Queue.Rows.Add($qRow25)
    $fakeObs25 = [PQShell.Modern.RemoteBridge.Tests.FakeObservatoryFeed]::new()
    $fakeHooks25 = [PQShell.Modern.RemoteBridge.Tests.FakeHighRiskHooks]::new()

    $rtOpts25 = [PQShell.Modern.RemoteBridge.RemoteBridgeRuntimeOptions]::new()
    $rtOpts25.PortfolioRoot = $r25
    $rtOpts25.InboxRoot = $inbox25
    $rtOpts25.ServerOptions = [PQShell.Modern.RemoteBridge.RemoteBridgeServerOptions]::new()
    $rtOpts25.ServerOptions.AllowEphemeralPortForTesting = $true
    $rtOpts25.ServerOptions.OverrideBindPort = 0
    $rtOpts25.ServerOptions.HeartbeatInterval = [TimeSpan]::FromSeconds(10)
    $rtOpts25.StreamAdapterOptions = [PQShell.Modern.RemoteBridge.RemoteStreamAdapterOptions]::new()
    $rtOpts25.StreamAdapterOptions.WorkerCoalesceWindow = [TimeSpan]::Zero
    $rtOpts25.StreamAdapterOptions.TerminalCoalesceWindow = [TimeSpan]::Zero
    $rtOpts25.StreamAdapterOptions.PortfolioCoalesceWindow = [TimeSpan]::Zero

    $rt25 = [PQShell.Modern.RemoteBridge.RemoteBridgeRuntime]::new($fakeData25, $fakeObs25, $fakeHooks25, $rtOpts25)
    $phoneKey25 = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        # Criterion 1: Fresh off -> refused + logged + zero listening ports
        $offStart25 = $rt25.StartIfEnabledAsync().GetAwaiter().GetResult()
        $offSigned25 = $AuthType::SignEnvelope((New-Req 'status' 'unpaired-e2e'), $phoneKey25, $true, $false)
        $offDisp25 = $rt25.Dispatcher.DispatchSignedRemoteAsync($offSigned25, $true).GetAwaiter().GetResult()
        $offAudit25 = @($rt25.AuditLog.ReadRecent(10) | Where-Object { $_.Reason -ceq 'listening-is-off' -and $_.Outcome.ToString() -ceq 'NotPermitted' })
        $s6c1 = (-not $rt25.IsEnabled -and -not $rt25.IsListening -and $rt25.BoundPort -eq 0 -and
            -not $offStart25.Started -and $offStart25.Reason -ceq 'listening-is-off' -and
            $offDisp25.Result.Outcome.ToString() -ceq 'NotPermitted' -and $offAudit25.Count -ge 1)

        # Criterion 2: Enabled + paired + Read-only + Everyday Control -> direct TLS connect + live stream + queue/worker/steering
        $null = $rt25.ViewModel.SetListenPort(47831)
        $null = $rt25.ConfigStore.TrySetAccessMode($AccessMode::Strict, $Origin::LocalPerson)
        $onRes25 = $rt25.SetListeningFromSettings($true)
        $port25 = $rt25.BoundPort
        $listeningBadge25 = $rt25.FormatShellStatusBadge()

        $pairStart25 = $rt25.ViewModel.StartPairing(120)
        $pw25 = $WireReq::new(); $pw25.Endpoint = '/v1/pair'
        $pw25.Pair = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
        $pw25.Pair.Token = $rt25.ViewModel.ActivePairing.Token
        $pw25.Pair.DeviceId = 'phone-e2e'; $pw25.Pair.DeviceName = 'E2E Phone'
        $pw25.Pair.PublicKeySpkiBase64 = [Convert]::ToBase64String($phoneKey25.ExportSubjectPublicKeyInfo())
        $pairResp25 = Invoke-BridgeRpc $port25 $pw25

        $rt25.ViewModel.Refresh()
        $rt25.ViewModel.SelectTarget('phone-e2e')
        $grantEv25 = $rt25.ViewModel.ApplyRiskPreset([PQShell.Modern.RemoteBridge.ExternalControlRiskPreset]::EverydayControl, $true)

        $s25 = Open-BridgeTlsClient $port25
        try {
            $subWire25 = $WireReq::new(); $subWire25.Endpoint = '/v1/stream'
            $subWire25.Stream = [PQShell.Modern.RemoteBridge.RemoteStreamSubscribeRequest]::new()
            $subWire25.Stream.Auth = $AuthType::SignEnvelope((New-Req 'status' 'phone-e2e'), $phoneKey25, $true, $false)
            $subWire25.Stream.Topics.Add('workers'); $subWire25.Stream.Topics.Add('queues'); $subWire25.Stream.Topics.Add('portfolio')
            $subWire25.Stream.Compression = 'gzip'
            $subBytes25 = [Text.Json.JsonSerializer]::SerializeToUtf8Bytes($subWire25, $RemoteJsonType::Options)
            $null = $Framing::WriteFrameAsync($s25.Ssl, $subBytes25, $Compression::None, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
            $fSub25 = Read-StreamFrame $s25.Ssl 1500

            $swConn25 = [Diagnostics.Stopwatch]::StartNew()
            while ($rt25.ActiveStreamCount -lt 1 -and $swConn25.ElapsedMilliseconds -lt 500) { Start-Sleep -Milliseconds 5 }
            $connBadge25 = $rt25.FormatShellStatusBadge()

            $obs25 = [PQShell.Modern.Observatory.ObservatorySnapshot]@{
                Sequence = 1; CapturedAtUtc = [DateTime]::UtcNow
                ActiveWorkers = [PQShell.Modern.Observatory.WorkerCardSnapshot[]]@([PQShell.Modern.Observatory.WorkerCardSnapshot]@{ Slot = 1; Pid = 777; Repo = 'alpha'; TicketId = 'CANONR-9999'; PhasePill = 'Running' })
            }
            $fakeObs25.Emit($obs25)
            $rt25.PublishPortfolioSnapshot($fakeData25.Snapshot)

            $seenEvTypes25 = [System.Collections.Generic.List[string]]::new()
            $seenGzip25 = $false
            for ($i = 0; $i -lt 4; $i++) {
                $fr = Read-StreamFrame $s25.Ssl 1000
                if ($null -eq $fr) { break }
                if ($fr.Compression -eq $Compression::Gzip) { $seenGzip25 = $true }
                if ($fr.Frame.Type -ceq 'event' -and $null -ne $fr.Frame.Event) {
                    $seenEvTypes25.Add($fr.Frame.Event.EventType)
                }
                if (($seenEvTypes25 -contains 'workers.delta') -and (($seenEvTypes25 -contains 'queues.delta') -or ($seenEvTypes25 -contains 'portfolio.summary'))) {
                    break
                }
            }

            # Read-only + Everyday Control commands over TLS
            $cwQ = $WireReq::new(); $cwQ.Endpoint = '/v1/command'; $cwQ.Command = $AuthType::SignEnvelope((New-Req 'queue list' 'phone-e2e' @{ project = 'alpha' }), $phoneKey25, $true, $false)
            $crQ = Invoke-BridgeRpc $port25 $cwQ
            $cwW = $WireReq::new(); $cwW.Endpoint = '/v1/command'; $cwW.Command = $AuthType::SignEnvelope((New-Req 'workers list' 'phone-e2e'), $phoneKey25, $true, $false)
            $crW = Invoke-BridgeRpc $port25 $cwW
            $cwPin = $WireReq::new(); $cwPin.Endpoint = '/v1/command'; $cwPin.Command = $AuthType::SignEnvelope((New-Req 'ticket pin' 'phone-e2e' @{ project = 'alpha'; id = 'CANONR-9999' }), $phoneKey25, $true, $false)
            $crPin = Invoke-BridgeRpc $port25 $cwPin
            $cwPause = $WireReq::new(); $cwPause.Endpoint = '/v1/command'; $cwPause.Command = $AuthType::SignEnvelope((New-Req 'queue pause' 'phone-e2e'), $phoneKey25, $true, $false)
            $crPause = Invoke-BridgeRpc $port25 $cwPause

            $s6c2 = ($onRes25.Succeeded -and $rt25.IsListening -and $port25 -gt 0 -and $listeningBadge25 -ceq 'Listening' -and
                $pairStart25.Succeeded -and $pairResp25.Ok -and $grantEv25.Applied -and
                $fSub25.Frame.Type -ceq 'subscribed' -and $connBadge25 -ceq '1 connected' -and $seenGzip25 -and
                ($seenEvTypes25 -contains 'workers.delta') -and
                (($seenEvTypes25 -contains 'queues.delta') -or ($seenEvTypes25 -contains 'portfolio.summary')) -and
                $crQ.Ok -and $crQ.CommandResult.Data.Contains('CANONR-9999') -and
                $crW.Ok -and $crW.CommandResult.Data.Contains('alpha') -and $crW.CommandResult.Data.Contains('startedAtUtc') -and
                $crPin.Ok -and ($fakeData25.Calls -contains 'pin:alpha:CANONR-9999') -and
                $crPause.Ok -and ($fakeData25.Calls -contains 'pause'))

            # Criterion 3: Unauthorized High-Risk -> refused clearly + recorded in audit log
            $tKill25 = [DateTimeOffset]::UtcNow
            $killEnv25 = New-Req 'worker kill' 'phone-e2e' @{ worker = 'w-1'; 'confirm-first' = 'c1'; 'confirm-second' = 'c2' } $tKill25
            $killEnv25.DoubleConfirmation = [PQShell.Modern.RemoteBridge.RemoteDoubleConfirmation]::new()
            $killEnv25.DoubleConfirmation.FirstId = 'c1'; $killEnv25.DoubleConfirmation.FirstAtUtc = $tKill25.AddSeconds(-10)
            $killEnv25.DoubleConfirmation.SecondId = 'c2'; $killEnv25.DoubleConfirmation.SecondAtUtc = $tKill25.AddSeconds(-2)
            $killEnv25.DoubleConfirmation.TargetWorkerId = 'w-1'
            $cwKill = $WireReq::new(); $cwKill.Endpoint = '/v1/command'; $cwKill.Command = $AuthType::SignEnvelope($killEnv25, $phoneKey25, $true, $false)
            $crKill = Invoke-BridgeRpc $port25 $cwKill

            $cwBuild = $WireReq::new(); $cwBuild.Endpoint = '/v1/command'; $cwBuild.Command = $AuthType::SignEnvelope((New-Req 'build run' 'phone-e2e' @{ project = 'alpha' }), $phoneKey25, $true, $false)
            $crBuild = Invoke-BridgeRpc $port25 $cwBuild

            $audit25c3 = $rt25.AuditLog.ReadRecent(20)
            $killAud25 = @($audit25c3 | Where-Object { $_.DeviceId -ceq 'phone-e2e' -and $_.Verb -ceq 'worker kill' -and $_.Outcome.ToString() -ceq 'NotPermitted' })
            $buildAud25 = @($audit25c3 | Where-Object { $_.DeviceId -ceq 'phone-e2e' -and $_.Verb -ceq 'build run' -and $_.Outcome.ToString() -ceq 'NotPermitted' })
            $s6c3 = ((-not $crKill.Ok) -and $crKill.Outcome.ToString() -ceq 'NotPermitted' -and $crKill.ExitCode -eq 12 -and
                (-not $crBuild.Ok) -and $crBuild.Outcome.ToString() -ceq 'NotPermitted' -and $crBuild.ExitCode -eq 12 -and
                $fakeHooks25.Calls.Count -eq 0 -and $killAud25.Count -ge 1 -and $buildAud25.Count -ge 1)

            # Criterion 4: Revoke -> immediate stream drop + refusal
            $revSw25 = [Diagnostics.Stopwatch]::StartNew()
            $revRes25 = $rt25.ViewModel.RevokeDevice('phone-e2e')
            $revDropped25 = $false
            try {
                while ($revSw25.ElapsedMilliseconds -lt 500) {
                    $more25 = Read-StreamFrame $s25.Ssl 500
                    if ($null -eq $more25 -or $more25.Frame.Type -ceq 'disconnected') { $revDropped25 = $true; break }
                }
            }
            catch {
                $revDropped25 = ($revSw25.ElapsedMilliseconds -lt 500)
            }
            $revMs25 = $revSw25.ElapsedMilliseconds
        }
        finally {
            try { $s25.Ssl.Dispose() } catch { }
            try { $s25.Tcp.Dispose() } catch { }
        }

        $cwAfterRev = $WireReq::new(); $cwAfterRev.Endpoint = '/v1/command'; $cwAfterRev.Command = $AuthType::SignEnvelope((New-Req 'status' 'phone-e2e'), $phoneKey25, $true, $false)
        $crAfterRev = Invoke-BridgeRpc $port25 $cwAfterRev
        $revAud25 = @($rt25.AuditLog.ReadRecent(20) | Where-Object { $_.DeviceId -ceq 'phone-e2e' -and $_.Reason -ceq 'device-revoked' -and $_.Outcome.ToString() -ceq 'NotPermitted' })
        $offAfter25 = $rt25.SetListeningFromSettings($false)
        $s6c4 = ($revRes25.Succeeded -and $revDropped25 -and
            (-not $crAfterRev.Ok) -and $crAfterRev.Outcome.ToString() -ceq 'NotPermitted' -and $crAfterRev.Reason -ceq 'device-revoked' -and
            $revAud25.Count -ge 1 -and $offAfter25.Succeeded -and
            (-not $rt25.IsListening) -and $rt25.BoundPort -eq 0 -and $rt25.FormatShellStatusBadge() -ceq 'Off')

        Assert-Case "E2E Section 6: c1 fresh-off refused+logged, c2 TLS live stream+steering, c3 high-risk refused+audited, c4 revoke (${revMs25}ms) drops stream+refuses" ($s6c1 -and $s6c2 -and $s6c3 -and $s6c4)
    }
    finally {
        $phoneKey25.Dispose()
        $rt25.Dispose()
    }

    # ---- 26 CANONR-1065: sessions, skills, scripts, lab verbs, catch-up, special keys, raw-shell refusal & High-Risk guards ----
    $r26 = New-Root 'case26'
    $store26 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r26)
    $store26.Save((New-OnConfig @((New-Dev 'dev-ro26' 'Always' 'None' 'None'), (New-Dev 'dev-ev26' 'Always' 'Always' 'None'), (New-Dev 'dev-hi26' 'Always' 'Always' 'Always'))))
    $now26 = [DateTimeOffset]::Parse('2026-12-25T18:00:00Z')
    $clk26 = [Func[DateTimeOffset]] { $now26 }
    $ring26 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r26, $clk26)
    $audit26 = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r26, $clk26)
    $cq26 = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new(4, [TimeSpan]::FromSeconds(10), $clk26)
    $hub26 = [PQShell.Modern.RemoteBridge.RemoteStreamHub]::new()
    $term26 = [PQShell.Modern.RemoteBridge.TerminalMirrorStreamAdapter]::new($hub26, [TimeSpan]::Zero)
    $hr26 = [PQShell.Modern.RemoteBridge.Tests.FakeHighRiskHooks]::new()
    $sl26 = [PQShell.Modern.RemoteBridge.Tests.FakeSessionLabHooks]::new()
    $sl26.DynamicDoubleConfirmSkills.Add('custom-danger') | Out-Null
    $opts26 = [PQShell.Modern.RemoteBridge.RemoteDispatchOptions]::new()
    $opts26.Clock = $clk26
    $disp26 = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store26, $ring26, $audit26, $cq26, $null, $null, $term26, $hr26, $opts26, $sl26)
    $key26ro = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    $key26ev = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    $key26hi = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        # Bind P-256 keys to the enrolled devices in case26 store.
        $cfg26 = $store26.Load().Config
        foreach ($pair26 in @(@('dev-ro26', $key26ro), @('dev-ev26', $key26ev), @('dev-hi26', $key26hi))) {
            $spki26 = $pair26[1].ExportSubjectPublicKeyInfo()
            $devRec26 = $cfg26.FindDevice($pair26[0])
            $devRec26.PublicKeySpkiBase64 = [Convert]::ToBase64String($spki26)
            $devRec26.KeyFingerprint = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::ComputeSpkiFingerprint($spki26)
        }
        $store26.Save($cfg26)

        # Manifest parity for session launch optional args and 9 new verbs.
        $launchManifest26 = $byName['session launch']
        $launchOptNames26 = @($launchManifest26.args | Where-Object { -not $_.required } | ForEach-Object { [string]$_.name })
        $launchReqNames26 = @($launchManifest26.args | Where-Object { $_.required } | ForEach-Object { [string]$_.name })
        $launchParity26 = ($launchReqNames26.Count -eq 1 -and $launchReqNames26[0] -ceq 'project' -and
            @('ticket', 'runtime', 'preset', 'prompt' | Where-Object { $launchOptNames26 -notcontains $_ }).Count -eq 0)
        $newVerbs26 = @('sessions list', 'session attach', 'session input', 'session stop', 'skills list', 'scripts list', 'skill run', 'lab list', 'lab hold')
        $newVerbsPresent26 = (@($newVerbs26 | Where-Object { -not $byName.ContainsKey($_) -or $null -eq $Catalog::Find($_) }).Count -eq 0)
        $keyEnum26 = @(@($byName['session input'].args | Where-Object { $_.name -ceq 'key' })[0].values)
        $expectedKeys26 = @('tab', 'ctrl-c', 'esc', 'up', 'down', 'left', 'right', 'enter')
        $keyEnumOk26 = (($keyEnum26 -join ',') -ceq ($expectedKeys26 -join ','))
        $vtMapOk26 = $true
        $Policy26 = [PQShell.Modern.RemoteBridge.RemoteSessionLabPolicy]
        $wantVt26 = @{ 'tab' = "`t"; 'ctrl-c' = [string][char]3; 'esc' = [string][char]27; 'up' = "$([char]27)[A"; 'down' = "$([char]27)[B"; 'right' = "$([char]27)[C"; 'left' = "$([char]27)[D"; 'enter' = "`r" }
        foreach ($kv in $wantVt26.GetEnumerator()) {
            $vtOut = ''
            if (-not $Policy26::TryTranslateSessionKeyToVt($kv.Key, [ref]$vtOut) -or $vtOut -cne $kv.Value) { $vtMapOk26 = $false }
        }

        # Populate TerminalMirrorStreamAdapter and exercise fallback sessions list + session attach since-seq catch-up.
        $dispFallback26 = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store26, $ring26, $audit26, $cq26, $null, $null, $term26, $hr26, $opts26)
        $meta26a = [PQShell.Modern.Terminal.TerminalSessionMetadata]::new('sess-a', 'alpha', [PQShell.Modern.Terminal.TerminalSessionType]::Agent, 'Alpha agent', 'P:\alpha', 'claude', $now26)
        $rc1 = [PQShell.Modern.Terminal.TerminalMirrorChunk]::new('sess-a', 1, $now26, [Text.Encoding]::UTF8.GetBytes('first'), 'first')
        $rc2 = [PQShell.Modern.Terminal.TerminalMirrorChunk]::new('sess-a', 2, $now26.AddSeconds(1), [Text.Encoding]::UTF8.GetBytes('second'), 'second')
        $snap26a = [PQShell.Modern.Terminal.TerminalSessionSnapshot]::new($meta26a, [PQShell.Modern.Terminal.TerminalSessionState]::Running, 120, 30, 5001, $null, $true, 0, 2, $now26, [PQShell.Modern.Terminal.TerminalMirrorChunk[]]@($rc1, $rc2))
        $term26.OnSnapshot($snap26a)
        $null = $term26.UpdateSessionMetadata('sess-a', 'CANONR-1065', 'claude', 'implement', $false)
        $term26.OnOutputChunk([PQShell.Modern.Terminal.TerminalMirrorChunk]::new('sess-a', 3, $now26.AddSeconds(2), [Text.Encoding]::UTF8.GetBytes('third'), 'third'))
        $term26.OnStateChanged([PQShell.Modern.Terminal.TerminalMirrorStateEvent]::new('sess-a', 4, $now26.AddSeconds(3), [PQShell.Modern.Terminal.TerminalSessionState]::Running, [PQShell.Modern.Terminal.TerminalSessionState]::Running, $null, 'waiting for owner input'))

        $sListRes26 = $dispFallback26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'sessions list' 'dev-ro26' @{ project = 'alpha' } $now26), $key26ro, $true, $false), $true).GetAwaiter().GetResult().Result
        $sListJson26 = $sListRes26.Data | ConvertFrom-Json
        $sAttRes26 = $dispFallback26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session attach' 'dev-ro26' @{ session = 'sess-a'; 'since-seq' = '1' } $now26), $key26ro, $true, $false), $true).GetAwaiter().GetResult().Result
        $sAttJson26 = $sAttRes26.Data | ConvertFrom-Json
        $sAttAhead26 = $dispFallback26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session attach' 'dev-ro26' @{ session = 'sess-a'; 'since-seq' = '99' } $now26), $key26ro, $true, $false), $true).GetAwaiter().GetResult().Result
        $sAttAheadJson26 = $sAttAhead26.Data | ConvertFrom-Json
        $sAttBad26 = $dispFallback26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session attach' 'dev-ro26' @{ session = 'sess-a'; 'since-seq' = '-5' } $now26), $key26ro, $true, $false), $true).GetAwaiter().GetResult().Result
        $catchUpOk26 = ($sListRes26.Outcome -eq $Outcome::Done -and $sListJson26.count -eq 1 -and $sListJson26.waitingCount -eq 1 -and
            $sListJson26.sessions[0].ticket -ceq 'CANONR-1065' -and $sListJson26.sessions[0].runtime -ceq 'claude' -and $sListJson26.sessions[0].preset -ceq 'implement' -and $sListJson26.sessions[0].waiting -eq $true -and
            $sAttRes26.Outcome -eq $Outcome::Done -and $sAttJson26.chunks.Count -eq 2 -and $sAttJson26.chunks[0].seq -eq 2 -and $sAttJson26.chunks[1].seq -eq 3 -and (-not $sAttJson26.resyncRequired) -and
            $sAttAhead26.Outcome -eq $Outcome::Done -and $sAttAheadJson26.resyncRequired -eq $true -and
            $sAttBad26.Outcome -eq $Outcome::BadArgument -and $sAttBad26.ExitCode -eq 10 -and $sAttBad26.Reason -ceq 'invalid-since-seq')

        # RemoteBridgeRuntime.SetSessionLabHooks routing check.
        $rt26 = [PQShell.Modern.RemoteBridge.RemoteBridgeRuntime]::new($null, $null, $hr26, [PQShell.Modern.RemoteBridge.RemoteBridgeRuntimeOptions]@{ PortfolioRoot = (New-Root 'case26-rt') })
        try {
            $rt26.SetSessionLabHooks($sl26)
            $rtSkillsArgs26 = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
            $rtSkillsArgs26['project'] = 'alpha'
            $rtSkills26 = $rt26.Dispatcher.DispatchLocalAsync('skills list', $rtSkillsArgs26, 1234).GetAwaiter().GetResult()
            $rtHookOk26 = ($rtSkills26.Outcome -eq $Outcome::Done -and ($sl26.Calls -contains 'skills:alpha'))
        } finally {
            $rt26.Dispose()
        }

        # High-Risk enforcement for session launch, session input, session stop, skill run.
        $roLaunch26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session launch' 'dev-ro26' @{ project = 'alpha' } $now26), $key26ro, $true, $false), $true).GetAwaiter().GetResult().Result
        $evInput26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session input' 'dev-ev26' @{ session = 'sess-a'; key = 'enter' } $now26), $key26ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $evStop26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session stop' 'dev-ev26' @{ session = 'sess-a' } $now26), $key26ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $evSkill26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'skill run' 'dev-ev26' @{ skill = 'spec-quiz' } $now26), $key26ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $hiLaunch26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session launch' 'dev-hi26' @{ project = 'alpha'; ticket = 'CANONR-1065'; runtime = 'claude'; preset = 'implement'; prompt = 'go' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $hiGrantOk26 = ($roLaunch26.Outcome -eq $Outcome::NotPermitted -and $evInput26.Outcome -eq $Outcome::NotPermitted -and
            $evStop26.Outcome -eq $Outcome::NotPermitted -and $evSkill26.Outcome -eq $Outcome::NotPermitted -and
            $hiLaunch26.Outcome -eq $Outcome::Done -and ($hr26.Calls -contains 'launch:alpha'))

        # session input special keys + validation, session stop modes + wildcard refusal.
        $allKeysOk26 = $true
        foreach ($sk in $expectedKeys26) {
            $skRes = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session input' 'dev-hi26' @{ session = 'sess-a'; key = $sk } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
            if ($skRes.Outcome -ne $Outcome::Done -or -not ($sl26.Calls -contains "input:sess-a:${sk}:")) { $allKeysOk26 = $false }
        }
        $txtIn26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session input' 'dev-hi26' @{ session = 'sess-a'; text = 'continue' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $badKey26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session input' 'dev-hi26' @{ session = 'sess-a'; key = 'f12' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $emptyIn26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session input' 'dev-hi26' @{ session = 'sess-a' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $stopDef26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session stop' 'dev-hi26' @{ session = 'sess-a' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $stopGrace26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session stop' 'dev-hi26' @{ session = 'sess-a'; mode = 'graceful' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $stopBadMode26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session stop' 'dev-hi26' @{ session = 'sess-a'; mode = 'nuke' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $stopWild26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'session stop' 'dev-hi26' @{ session = '*' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $inStopOk26 = ($allKeysOk26 -and $txtIn26.Outcome -eq $Outcome::Done -and ($sl26.Calls -contains 'input:sess-a::continue') -and
            $badKey26.Outcome -eq $Outcome::BadArgument -and $badKey26.Reason -ceq 'invalid-session-key' -and
            $emptyIn26.Outcome -eq $Outcome::BadArgument -and $emptyIn26.Reason -ceq 'input-required' -and
            $stopDef26.Outcome -eq $Outcome::Done -and ($sl26.Calls -contains 'stop:sess-a:interrupt') -and
            $stopGrace26.Outcome -eq $Outcome::Done -and ($sl26.Calls -contains 'stop:sess-a:graceful') -and
            $stopBadMode26.Outcome -eq $Outcome::BadArgument -and $stopBadMode26.Reason -ceq 'invalid-stop-mode' -and
            $stopWild26.Outcome -eq $Outcome::BadArgument -and $stopWild26.Reason -ceq 'invalid-session-id')

        # skill run: raw-shell refusal, ForbiddenReleaseToken refusal (even with AllowRawShellRemote=true), double-confirmation on high-impact skills.
        $raw1 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'skill run' 'dev-hi26' @{ skill = 'pwsh -c echo' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $raw2 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'skill run' 'dev-hi26' @{ skill = 'cmd.exe' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $raw3 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'skill run' 'dev-hi26' @{ skill = 'spec-quiz'; params = '{"x":"1; rm -rf /"}' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $raw4 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'skill run' 'dev-hi26' @{ skill = 'spec-quiz'; command = 'dir' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $optsRaw26 = [PQShell.Modern.RemoteBridge.RemoteDispatchOptions]::new()
        $optsRaw26.Clock = $clk26; $optsRaw26.AllowRawShellRemote = $true
        $dispRaw26 = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store26, $ring26, $audit26, $cq26, $null, $null, $term26, $hr26, $optsRaw26, $sl26)
        $relEnv26 = New-Req 'skill run' 'dev-hi26' @{ skill = 'release'; 'confirm-first' = 'r1'; 'confirm-second' = 'r2' } $now26
        $relDc26 = [PQShell.Modern.RemoteBridge.RemoteDoubleConfirmation]::new()
        $relDc26.FirstId = 'r1'; $relDc26.FirstAtUtc = $now26.AddSeconds(-10); $relDc26.SecondId = 'r2'; $relDc26.SecondAtUtc = $now26.AddSeconds(-2); $relDc26.TargetWorkerId = 'release'
        $relEnv26.DoubleConfirmation = $relDc26
        $relRef26 = $dispRaw26.DispatchSignedRemoteAsync($AuthType::SignEnvelope($relEnv26, $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $pubRef26 = $dispRaw26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'skill run' 'dev-hi26' @{ skill = 'spec-draft'; project = 'publish' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $safeSkill26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'skill run' 'dev-hi26' @{ skill = 'spec-quiz'; project = 'alpha' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $impNoDc26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'skill run' 'dev-hi26' @{ skill = 'consolidate' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $dynNoDc26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'skill run' 'dev-hi26' @{ skill = 'custom-danger' } $now26), $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $impWrong26Env = New-Req 'skill run' 'dev-hi26' @{ skill = 'consolidate'; 'confirm-first' = 's1'; 'confirm-second' = 's2' } $now26
        $impWrongDc = [PQShell.Modern.RemoteBridge.RemoteDoubleConfirmation]::new()
        $impWrongDc.FirstId = 's1'; $impWrongDc.FirstAtUtc = $now26.AddSeconds(-10); $impWrongDc.SecondId = 's2'; $impWrongDc.SecondAtUtc = $now26.AddSeconds(-2); $impWrongDc.TargetWorkerId = 'other-skill'
        $impWrong26Env.DoubleConfirmation = $impWrongDc
        $impWrong26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope($impWrong26Env, $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $impOk26Env = New-Req 'skill run' 'dev-hi26' @{ skill = 'consolidate'; 'confirm-first' = 's1'; 'confirm-second' = 's2' } $now26
        $impOkDc = [PQShell.Modern.RemoteBridge.RemoteDoubleConfirmation]::new()
        $impOkDc.FirstId = 's1'; $impOkDc.FirstAtUtc = $now26.AddSeconds(-10); $impOkDc.SecondId = 's2'; $impOkDc.SecondAtUtc = $now26.AddSeconds(-2); $impOkDc.TargetWorkerId = 'consolidate'
        $impOk26Env.DoubleConfirmation = $impOkDc
        $impOk26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope($impOk26Env, $key26hi, $true, $false), $true).GetAwaiter().GetResult().Result
        $skillOk26 = ($raw1.Reason -ceq 'raw-shell-forbidden' -and $raw2.Reason -ceq 'raw-shell-forbidden' -and
            $raw3.Reason -ceq 'raw-shell-forbidden' -and $raw4.Reason -ceq 'raw-shell-forbidden' -and
            $relRef26.Outcome -eq $Outcome::Refused -and $relRef26.Reason -ceq 'one-way-release-forbidden' -and
            $pubRef26.Outcome -eq $Outcome::Refused -and $pubRef26.Reason -ceq 'one-way-release-forbidden' -and
            $safeSkill26.Outcome -eq $Outcome::Done -and ($sl26.Calls -contains 'skill:spec-quiz') -and
            $impNoDc26.Outcome -eq $Outcome::Refused -and $impNoDc26.Reason -ceq 'double-confirmation-required' -and
            $dynNoDc26.Outcome -eq $Outcome::Refused -and $dynNoDc26.Reason -ceq 'double-confirmation-required' -and
            $impWrong26.Outcome -eq $Outcome::Refused -and $impWrong26.Reason -ceq 'double-confirmation-wrong-skill' -and
            $impOk26.Outcome -eq $Outcome::Done -and ($sl26.Calls -contains 'skill:consolidate'))

        # skills list, scripts list, lab list (ReadOnly) and lab hold (Everyday + note redaction + validation).
        $skList26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'skills list' 'dev-ro26' @{ project = 'alpha' } $now26), $key26ro, $true, $false), $true).GetAwaiter().GetResult().Result
        $scList26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'scripts list' 'dev-ro26' @{ project = 'alpha' } $now26), $key26ro, $true, $false), $true).GetAwaiter().GetResult().Result
        $lbList26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'lab list' 'dev-ro26' @{} $now26), $key26ro, $true, $false), $true).GetAwaiter().GetResult().Result
        $lbHoldRo26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'lab hold' 'dev-ro26' @{ target = 'STAGING'; state = 'on' } $now26), $key26ro, $true, $false), $true).GetAwaiter().GetResult().Result
        $lbHoldOn26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'lab hold' 'dev-ev26' @{ target = 'STAGING'; state = 'on'; note = 'owner debug run secret-note' } $now26), $key26ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $lbHoldOff26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'lab hold' 'dev-ev26' @{ target = 'STAGING'; state = 'off' } $now26), $key26ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $lbBadState26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'lab hold' 'dev-ev26' @{ target = 'STAGING'; state = 'maybe' } $now26), $key26ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $lbBadTarget26 = $disp26.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'lab hold' 'dev-ev26' @{ target = '../etc'; state = 'on' } $now26), $key26ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $auditText26 = [IO.File]::ReadAllText($audit26.FilePath)
        $labOk26 = ($skList26.Outcome -eq $Outcome::Done -and $scList26.Outcome -eq $Outcome::Done -and $lbList26.Outcome -eq $Outcome::Done -and
            $lbHoldRo26.Outcome -eq $Outcome::NotPermitted -and
            $lbHoldOn26.Outcome -eq $Outcome::Done -and ($sl26.Calls -contains 'lab:hold:STAGING:on:owner debug run secret-note') -and
            $lbHoldOff26.Outcome -eq $Outcome::Done -and ($sl26.Calls -contains 'lab:hold:STAGING:off:') -and
            $lbBadState26.Outcome -eq $Outcome::BadArgument -and $lbBadState26.Reason -ceq 'invalid-hold-state' -and
            $lbBadTarget26.Outcome -eq $Outcome::BadArgument -and $lbBadTarget26.Reason -ceq 'invalid-lab-target' -and
            (-not $auditText26.Contains('secret-note')))

        $c26 = [ordered]@{
            launchParity = $launchParity26; newVerbsPresent = $newVerbsPresent26; keyEnum = $keyEnumOk26; vtMap = $vtMapOk26
            catchUp = $catchUpOk26; rtHook = $rtHookOk26; hiGrant = $hiGrantOk26; inStop = $inStopOk26; skill = $skillOk26; lab = $labOk26
        }
        $bad26 = @($c26.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
        if ($bad26.Count -gt 0) { "  case26 failed: $($bad26 -join ', ')" }
        Assert-Case 'CANONR-1065: sessions/skills/scripts/lab parity, catch-up, special keys, raw-shell & release refusals, double-confirm & lab hold' ($bad26.Count -eq 0)
    } finally {
        $key26ro.Dispose(); $key26ev.Dispose(); $key26hi.Dispose()
        $term26.Dispose(); $cq26.Dispose()
    }

    # ---- 27 CANONR-1074: voice task inline audio attachments, voice-only, hints, structured JSON, redaction & CLI parity ----
    $r27 = New-Root 'case27'
    $store27 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r27)
    $store27.Save((New-OnConfig @((New-Dev 'dev-ev27' 'Always' 'Always' 'None'))))
    $now27 = [DateTimeOffset]::Parse('2026-12-25T20:00:00Z')
    $clk27 = [PQShell.Modern.RemoteBridge.Tests.FakePortfolioDataService]::FixedClock($now27)
    $ring27 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r27, $clk27)
    $audit27 = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r27, $clk27)
    $pair27 = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store27, $clk27)
    $cq27 = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new(4, [TimeSpan]::FromSeconds(10), $clk27, $pair27)
    $fakeData27 = [PQShell.Modern.RemoteBridge.Tests.FakePortfolioDataService]::new()
    $opts27 = [PQShell.Modern.RemoteBridge.RemoteDispatchOptions]::new()
    $opts27.Clock = $clk27
    $disp27 = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store27, $ring27, $audit27, $cq27, $fakeData27, $null, $null, $null, $opts27)
    $verifier27 = [PQShell.Modern.RemoteBridge.Tests.FakeCallerSessionVerifier]::new()
    $cli27 = [PQShell.Modern.RemoteBridge.LocalAppCommandHandler]::new($store27, $pair27, $audit27, $disp27, $cq27, $verifier27)
    $key27 = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        $cfg27 = $store27.Load().Config
        $spki27 = $key27.ExportSubjectPublicKeyInfo()
        $dev27 = $cfg27.FindDevice('dev-ev27')
        $dev27.PublicKeySpkiBase64 = [Convert]::ToBase64String($spki27)
        $dev27.KeyFingerprint = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::ComputeSpkiFingerprint($spki27)
        $store27.Save($cfg27)

        $audioBytes27 = [Text.Encoding]::UTF8.GetBytes('FAKE-M4A-AUDIO-PAYLOAD-CANONR-1074-' + ('A' * 64))
        $audioB64_27 = [Convert]::ToBase64String($audioBytes27)
        $audioSha27 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($audioBytes27))
        $badSha27 = ('0' * 64)

        $sendRemote27 = {
            param([hashtable]$a)
            $disp27.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'voice task' 'dev-ev27' $a $now27), $key27, $true, $false), $true).GetAwaiter().GetResult().Result
        }
        $sendLocal27 = {
            param([hashtable]$a)
            $d = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($k in $a.Keys) { $d[[string]$k] = [string]$a[$k] }
            $disp27.DispatchLocalAsync('voice task', $d, 1074).GetAwaiter().GetResult()
        }

        # SHA-256 mismatch, missing, and invalid format refusals
        $rShaMismatch = & $sendRemote27 @{ text = 't'; audioFileName = 'a.m4a'; audioMimeType = 'audio/mp4'; audioSha256 = $badSha27; audioBase64 = $audioB64_27 }
        $rShaMissing = & $sendRemote27 @{ text = 't'; audioFileName = 'a.m4a'; audioBase64 = $audioB64_27 }
        $rShaInvalid = & $sendRemote27 @{ text = 't'; audioFileName = 'a.m4a'; audioSha256 = 'not-hex'; audioBase64 = $audioB64_27 }
        $shaRefOk27 = ($rShaMismatch.Outcome -eq $Outcome::BadArgument -and $rShaMismatch.ExitCode -eq 10 -and $rShaMismatch.Reason -ceq 'audio-sha256-mismatch' -and
            $rShaMissing.Outcome -eq $Outcome::BadArgument -and $rShaMissing.Reason -ceq 'missing-arg-audioSha256' -and
            $rShaInvalid.Outcome -eq $Outcome::BadArgument -and $rShaInvalid.Reason -ceq 'invalid-audio-sha256')

        # Unsafe filenames refused
        $unsafeNamesOk27 = $true
        foreach ($badName in @('../evil.m4a', 'sub/clip.m4a', 'C:\evil.m4a', '..')) {
            $rn = & $sendRemote27 @{ text = 't'; audioFileName = $badName; audioSha256 = $audioSha27; audioBase64 = $audioB64_27 }
            if ($rn.Outcome -ne $Outcome::BadArgument -or $rn.Reason -cne 'path-traversal-refused') { $unsafeNamesOk27 = $false }
        }

        # Size cap, invalid base64, invalid MIME refusals
        $bigAudio27 = [byte[]]::new(65537)
        $bigSha27 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($bigAudio27))
        $bigB64_27 = [Convert]::ToBase64String($bigAudio27)
        $rTooBig = & $sendLocal27 @{ text = 't'; audioFileName = 'big.m4a'; audioSha256 = $bigSha27; audioBase64 = $bigB64_27 }
        $rBadB64 = & $sendRemote27 @{ text = 't'; audioFileName = 'a.m4a'; audioSha256 = $audioSha27; audioBase64 = '!!!not-base64!!!' }
        $rBadMime = & $sendRemote27 @{ text = 't'; audioFileName = 'a.m4a'; audioMimeType = 'text/plain'; audioSha256 = $audioSha27; audioBase64 = $audioB64_27 }
        $audioLimitsOk27 = ($rTooBig.Outcome -eq $Outcome::BadArgument -and $rTooBig.Reason -ceq 'audio-too-large' -and
            $rBadB64.Outcome -eq $Outcome::BadArgument -and $rBadB64.Reason -ceq 'invalid-audio-base64' -and
            $rBadMime.Outcome -eq $Outcome::BadArgument -and $rBadMime.Reason -ceq 'invalid-audio-mime-type')

        # Empty & voice-only validation + invalid hints
        $rEmpty = & $sendRemote27 @{}
        $rVoNoAudio = & $sendRemote27 @{ voiceOnly = 'true' }
        $rBadPrefix = & $sendRemote27 @{ text = 't'; slugPrefix = 'release-' }
        $rBadType = & $sendRemote27 @{ text = 't'; taskType = 'deploy' }
        $rBadPin = & $sendRemote27 @{ text = 't'; pin = 'maybe' }
        $rBadLang = & $sendRemote27 @{ text = 't'; language = 'bad lang!' }
        $valRefOk27 = ($rEmpty.Outcome -eq $Outcome::BadArgument -and $rEmpty.Reason -ceq 'missing-arg-text' -and
            $rVoNoAudio.Outcome -eq $Outcome::BadArgument -and $rVoNoAudio.Reason -ceq 'audio-required-for-voice-only' -and
            $rBadPrefix.Outcome -eq $Outcome::BadArgument -and $rBadPrefix.Reason -ceq 'invalid-slug-prefix' -and
            $rBadType.Outcome -eq $Outcome::BadArgument -and $rBadType.Reason -ceq 'invalid-task-type' -and
            $rBadPin.Outcome -eq $Outcome::BadArgument -and $rBadPin.Reason -ceq 'invalid-pin' -and
            $rBadLang.Outcome -eq $Outcome::BadArgument -and $rBadLang.Reason -ceq 'invalid-language' -and
            $fakeData27.Calls.Count -eq 0)

        # Voice-only audio attachment round-trip + temp cleanup + structured JSON
        $fakeData27.DraftHandler = [Func[PQShell.Modern.Data.DraftSpecRequest, PQShell.Modern.Data.PortfolioCliResult]] {
            param($req)
            $r = [PQShell.Modern.Data.PortfolioCliResult]::new()
            $r.ExitCode = 0
            $r.Output = "drafted alpha:ALPHA-0042 file=PLAN/ALPHA-0042_voice.md priority=50 pq=dispatchable"
            return $r
        }
        $rVoOk = & $sendRemote27 @{
            voiceOnly = 'true'; project = 'alpha'; packetId = 'pkt-42'; language = 'uk-UA'
            audioFileName = 'voice-42.m4a'; audioMimeType = 'audio/mp4'; audioSha256 = $audioSha27; audioBase64 = $audioB64_27
        }
        $voJson27 = $rVoOk.Data | ConvertFrom-Json
        $bytesMatch27 = ($null -ne $fakeData27.LastAttachmentBytes -and [Linq.Enumerable]::SequenceEqual([byte[]]$fakeData27.LastAttachmentBytes, [byte[]]$audioBytes27))
        $tempCleaned27 = (-not [string]::IsNullOrEmpty($fakeData27.LastAttachmentPath)) -and (-not (Test-Path -LiteralPath $fakeData27.LastAttachmentPath))
        $voOk27 = ($rVoOk.Outcome -eq $Outcome::Done -and $rVoOk.ExitCode -eq 0 -and
            $fakeData27.LastDraftRequest.ProjectKey -ceq 'alpha' -and
            $fakeData27.LastDraftRequest.TextContent.Contains('voice-42.m4a') -and
            $fakeData27.LastDraftRequest.TextContent.Contains('pkt-42') -and
            $fakeData27.LastAttachmentName -ceq 'voice-42.m4a' -and $bytesMatch27 -and $tempCleaned27 -and
            $voJson27.ticketId -ceq 'alpha:ALPHA-0042' -and $voJson27.project -ceq 'alpha' -and $voJson27.audioAttached -eq $true)

        # pin, taskType, slugPrefix, language, and structured JSON without audio
        $fakeData27.DraftHandler = [Func[PQShell.Modern.Data.DraftSpecRequest, PQShell.Modern.Data.PortfolioCliResult]] {
            param($req)
            $r = [PQShell.Modern.Data.PortfolioCliResult]::new()
            $r.ExitCode = 0
            $r.Output = "drafted $($req.ProjectKey):ALPHA-0043 file=PLAN/ALPHA-0043_fix.md priority=95 pq=dispatchable"
            return $r
        }
        $rHotfix = & $sendRemote27 @{
            text = 'Crash on resume'; project = 'alpha'; pin = 'true'
            taskType = 'hotfix'; slugPrefix = 'hotfix-'; language = 'ru-RU'
        }
        $hotfixJson27 = $rHotfix.Data | ConvertFrom-Json
        $hotfixOk27 = ($rHotfix.Outcome -eq $Outcome::Done -and
            $fakeData27.LastDraftRequest.Pin -eq $true -and
            $fakeData27.LastDraftRequest.Slug.StartsWith('hotfix-') -and
            $fakeData27.LastDraftRequest.TextContent -ceq 'Crash on resume' -and
            ($null -eq $fakeData27.LastDraftRequest.Attachments -or $fakeData27.LastDraftRequest.Attachments.Count -eq 0) -and
            $hotfixJson27.ticketId -ceq 'alpha:ALPHA-0043' -and $hotfixJson27.project -ceq 'alpha' -and $hotfixJson27.audioAttached -eq $false)

        $rBugDef = & $sendRemote27 @{ text = 'Fix color'; taskType = 'bug' }
        $bugDefOk27 = ($rBugDef.Outcome -eq $Outcome::Done -and
            $fakeData27.LastDraftRequest.ProjectKey -ceq 'canon' -and
            $fakeData27.LastDraftRequest.Slug.StartsWith('bugfix-') -and
            $fakeData27.LastDraftRequest.Pin -eq $false)

        # Audit redaction of audioBase64
        $auditText27 = [IO.File]::ReadAllText($audit27.FilePath)
        $auditRedacted27 = (-not $auditText27.Contains($audioB64_27)) -and $auditText27.Contains("[$($audioB64_27.Length) chars]")

        # Manifest parity + LocalAppCommandHandler CLI acceptance
        $vtManifest27 = $byName['voice task']
        $vtArgNames27 = @($vtManifest27.args | ForEach-Object { [string]$_.name })
        $vtTextArg27 = @($vtManifest27.args | Where-Object { $_.name -ceq 'text' })[0]
        $vtRetNames27 = @($vtManifest27.returns | ForEach-Object { [string]$_.name })
        $wantVtArgs27 = @('text', 'project', 'packetId', 'voiceOnly', 'audioFileName', 'audioMimeType', 'audioSha256', 'audioBase64', 'pin', 'taskType', 'slugPrefix', 'language')
        $wantVtRets27 = @('ticketId', 'project', 'audioAttached', 'output')
        $manifestVtOk27 = ((-not $vtTextArg27.required) -and
            (@($wantVtArgs27 | Where-Object { $vtArgNames27 -notcontains $_ }).Count -eq 0) -and
            (@($wantVtRets27 | Where-Object { $vtRetNames27 -notcontains $_ }).Count -eq 0))

        $cliVoRes27 = $cli27.ExecuteAsync([string[]]@(
            'voice', 'task', '--voiceOnly', 'true', '--audioFileName', 'cli.m4a',
            '--audioMimeType', 'audio/mp4', '--audioSha256', $audioSha27,
            '--audioBase64', $audioB64_27, '--pin', 'true', '--slugPrefix', 'bugfix-', '--json'
        )).GetAwaiter().GetResult()
        $cliVtOk27 = ($cliVoRes27.ExitCode -eq 0 -and $fakeData27.LastDraftRequest.Pin -eq $true -and $fakeData27.LastDraftRequest.Slug.StartsWith('bugfix-'))

        $c27 = [ordered]@{
            shaRef = $shaRefOk27; unsafeNames = $unsafeNamesOk27; audioLimits = $audioLimitsOk27
            valRef = $valRefOk27; voOk = $voOk27; hotfixOk = $hotfixOk27; bugDefOk = $bugDefOk27
            auditRedacted = $auditRedacted27; manifestVt = $manifestVtOk27; cliVt = $cliVtOk27
        }
        $bad27 = @($c27.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
        if ($bad27.Count -gt 0) { "  case27 failed: $($bad27 -join ', ')" }
        Assert-Case 'CANONR-1074: voice task audio SHA-256/name/size guards, voice-only stub+attach+cleanup, pin/slugPrefix/taskType/language, JSON response, redaction & CLI parity' ($bad27.Count -eq 0)

        # ---- 27b CANONR-1366: non-ASCII slug delegation to spec-draft, voice-only packet suffix, and packetId dedup ----
        $cyrText = -join ([char[]]@(0x0432, 0x0020, 0x0430, 0x043D, 0x0434, 0x0440, 0x043E, 0x0438, 0x0434, 0x0020, 0x0431, 0x0430, 0x0433))
        $mixedText = (-join ([char[]]@(0x0412, 0x0020))) + 'android' + (-join ([char[]]@(0x0020, 0x0431, 0x0430, 0x0433)))
        $cyrAudio = (-join ([char[]]@(0x0437, 0x0430, 0x043F, 0x0438, 0x0441, 0x044C))) + '.m4a'
        $script:slugCounter = 0
        $fakeData27.DraftHandler = [Func[PQShell.Modern.Data.DraftSpecRequest, PQShell.Modern.Data.PortfolioCliResult]] {
            param($req)
            $script:slugCounter++
            $r = [PQShell.Modern.Data.PortfolioCliResult]::new()
            $r.ExitCode = 0
            $r.Output = "drafted canon:CANONR-$(1400 + $script:slugCounter) file=PLAN/CANONR-$(1400 + $script:slugCounter)_t.md priority=50 pq=dispatchable"
            return $r
        }
        $rCyrPlain = & $sendRemote27 @{ text = $cyrText; project = 'canon'; packetId = 'pkt-cyr-plain' }
        $slugCyrPlain = $fakeData27.LastDraftRequest.Slug
        $rCyrBug = & $sendRemote27 @{ text = $cyrText; project = 'canon'; taskType = 'bug'; packetId = 'pkt-cyr-bug' }
        $slugCyrBug = $fakeData27.LastDraftRequest.Slug
        $rCyrHotfix = & $sendRemote27 @{ text = $cyrText; project = 'canon'; taskType = 'hotfix'; packetId = 'pkt-cyr-hot' }
        $slugCyrHotfix = $fakeData27.LastDraftRequest.Slug
        $rMixed = & $sendRemote27 @{ text = $mixedText; project = 'canon'; packetId = 'pkt-mixed' }
        $slugMixed = $fakeData27.LastDraftRequest.Slug
        $rVoCyr = & $sendRemote27 @{
            voiceOnly = 'true'; project = 'canon'; packetId = 'pkt-1798396439747-0930ebb5'
            audioFileName = $cyrAudio; audioMimeType = 'audio/mp4'; audioSha256 = $audioSha27; audioBase64 = $audioB64_27
        }
        $slugVoCyr = $fakeData27.LastDraftRequest.Slug
        $slugsOk27b = (
            $rCyrPlain.Outcome -eq $Outcome::Done -and $slugCyrPlain -ceq '' -and
            $rCyrBug.Outcome -eq $Outcome::Done -and $slugCyrBug -ceq 'bugfix-' -and
            $rCyrHotfix.Outcome -eq $Outcome::Done -and $slugCyrHotfix -ceq 'hotfix-' -and
            $rMixed.Outcome -eq $Outcome::Done -and $slugMixed -ceq '' -and
            $rVoCyr.Outcome -eq $Outcome::Done -and $slugVoCyr.StartsWith('voice-note-') -and $slugVoCyr.Contains('0930ebb5') -and $slugVoCyr -cne 'voice-task' -and $slugVoCyr -cne 'voice-note'
        )

        # Sequential duplicate packetId returns original Done result with the new caller's RequestId without re-calling DraftSpecAsync
        $beforeSeq = $fakeData27.DraftCallCount
        $envSeq1 = New-Req 'voice task' 'dev-ev27' @{ text = $cyrText; project = 'canon'; packetId = 'pkt-seq-dup' } $now27
        $envSeq2 = New-Req 'voice task' 'dev-ev27' @{ text = $cyrText; project = 'canon'; packetId = 'pkt-seq-dup' } $now27
        $resSeq1 = $disp27.DispatchSignedRemoteAsync($AuthType::SignEnvelope($envSeq1, $key27, $true, $false), $true).GetAwaiter().GetResult().Result
        $resSeq2 = $disp27.DispatchSignedRemoteAsync($AuthType::SignEnvelope($envSeq2, $key27, $true, $false), $true).GetAwaiter().GetResult().Result
        $seqJson1 = $resSeq1.Data | ConvertFrom-Json
        $seqJson2 = $resSeq2.Data | ConvertFrom-Json
        $seqDupOk27b = (
            $fakeData27.DraftCallCount -eq ($beforeSeq + 1) -and
            $resSeq1.Outcome -eq $Outcome::Done -and $resSeq2.Outcome -eq $Outcome::Done -and
            $resSeq2.RequestId -ceq $envSeq2.RequestId -and $resSeq2.RequestId -cne $resSeq1.RequestId -and
            $seqJson1.ticketId -ceq $seqJson2.ticketId -and $seqJson2.ticketId.StartsWith('canon:CANONR-')
        )

        # Concurrent in-flight duplicate packetId coalesces to a single DraftSpecAsync call
        $beforeConc = $fakeData27.DraftCallCount
        $gate27b = [System.Threading.Tasks.TaskCompletionSource[PQShell.Modern.Data.PortfolioCliResult]]::new([System.Threading.Tasks.TaskCreationOptions]::RunContinuationsAsynchronously)
        $started27b = [System.Threading.Tasks.TaskCompletionSource[bool]]::new([System.Threading.Tasks.TaskCreationOptions]::RunContinuationsAsynchronously)
        $fakeData27.DraftGate = $gate27b
        $fakeData27.DraftStarted = $started27b
        $envC1 = New-Req 'voice task' 'dev-ev27' @{ text = $cyrText; project = 'canon'; packetId = 'pkt-conc-dup' } $now27
        $envC2 = New-Req 'voice task' 'dev-ev27' @{ text = $cyrText; project = 'canon'; packetId = 'pkt-conc-dup' } $now27
        $tC1 = $disp27.DispatchSignedRemoteAsync($AuthType::SignEnvelope($envC1, $key27, $true, $false), $true)
        [void]$started27b.Task.Wait(2000)
        $tC2 = $disp27.DispatchSignedRemoteAsync($AuthType::SignEnvelope($envC2, $key27, $true, $false), $true)
        $resDoneC = [PQShell.Modern.Data.PortfolioCliResult]::new()
        $resDoneC.ExitCode = 0
        $resDoneC.Output = 'drafted canon:CANONR-1999 file=PLAN/CANONR-1999_conc.md priority=50 pq=dispatchable'
        [void]$gate27b.TrySetResult($resDoneC)
        $fakeData27.DraftGate = $null
        $fakeData27.DraftStarted = $null
        $resC1 = $tC1.GetAwaiter().GetResult().Result
        $resC2 = $tC2.GetAwaiter().GetResult().Result
        $concJson1 = $resC1.Data | ConvertFrom-Json
        $concJson2 = $resC2.Data | ConvertFrom-Json
        $concDupOk27b = (
            $fakeData27.DraftCallCount -eq ($beforeConc + 1) -and
            $resC1.Outcome -eq $Outcome::Done -and $resC2.Outcome -eq $Outcome::Done -and
            $resC1.RequestId -ceq $envC1.RequestId -and $resC2.RequestId -ceq $envC2.RequestId -and
            $concJson1.ticketId -ceq 'canon:CANONR-1999' -and $concJson2.ticketId -ceq 'canon:CANONR-1999'
        )

        # Failed attempt is never cached so a subsequent retry executes DraftSpecAsync again
        $beforeFail = $fakeData27.DraftCallCount
        $script:failAttempt = 0
        $fakeData27.DraftHandler = [Func[PQShell.Modern.Data.DraftSpecRequest, PQShell.Modern.Data.PortfolioCliResult]] {
            param($req)
            $script:failAttempt++
            $r = [PQShell.Modern.Data.PortfolioCliResult]::new()
            if ($script:failAttempt -eq 1) {
                $r.ExitCode = 1
                $r.ErrorOutput = 'transient failure'
            } else {
                $r.ExitCode = 0
                $r.Output = 'drafted canon:CANONR-2000 file=PLAN/CANONR-2000_ok.md priority=50 pq=dispatchable'
            }
            return $r
        }
        $rFail1 = & $sendRemote27 @{ text = $cyrText; project = 'canon'; packetId = 'pkt-fail-retry' }
        $rFail2 = & $sendRemote27 @{ text = $cyrText; project = 'canon'; packetId = 'pkt-fail-retry' }
        $failRetryOk27b = (
            $fakeData27.DraftCallCount -eq ($beforeFail + 2) -and
            $rFail1.Outcome -ne $Outcome::Done -and
            $rFail2.Outcome -eq $Outcome::Done -and
            ($rFail2.Data | ConvertFrom-Json).ticketId -ceq 'canon:CANONR-2000'
        )

        $c27b = [ordered]@{ slugs = $slugsOk27b; seqDup = $seqDupOk27b; concDup = $concDupOk27b; failRetry = $failRetryOk27b }
        $bad27b = @($c27b.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
        if ($bad27b.Count -gt 0) { "  case27b failed: $($bad27b -join ', ') (plain='$slugCyrPlain' bug='$slugCyrBug' hot='$slugCyrHotfix' mix='$slugMixed' vo='$slugVoCyr')" }
        Assert-Case 'CANONR-1366: voice task delegates text slug to spec-draft, suffixes voice-only slug with packetId, and deduplicates sequential/concurrent packetId without caching failures' ($bad27b.Count -eq 0)
    } finally {
        $key27.Dispose(); $cq27.Dispose()
    }

    # ---- 28 CANONR-1072: queue stop verb, dashboard summary providerLimits, limits.delta stream events & contract parity ----
    $r28 = New-Root 'case28'
    $store28 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r28)
    $store28.Save((New-OnConfig @((New-Dev 'dev-ro28' 'Always' 'None' 'None'), (New-Dev 'dev-ev28' 'Always' 'Always' 'None'))))
    $now28 = [DateTimeOffset]::Parse('2026-12-25T20:30:00Z')
    $clk28 = [Func[DateTimeOffset]] { $now28 }
    $ring28 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r28, $clk28)
    $audit28 = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r28, $clk28)
    $pair28 = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store28, $clk28)
    $cq28 = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new(4, [TimeSpan]::FromSeconds(10), $clk28, $pair28)
    $fakeData28 = [PQShell.Modern.RemoteBridge.Tests.FakePortfolioDataService]::new()
    $pCodex28 = [PQShell.Modern.Data.PortfolioProviderItem]@{ ProviderId = 'openai'; Agent = 'codex'; MaxParallel = 2; Held = $false; Stopped = $false }
    $pGemini28 = [PQShell.Modern.Data.PortfolioProviderItem]@{ ProviderId = 'gemini'; Agent = 'gemini'; MaxParallel = 2; Held = $true; HoldUntil = $now28.AddHours(2); HoldKind = 'resets'; ResetSource = 'log' }
    $pGemClaude28 = [PQShell.Modern.Data.PortfolioProviderItem]@{ ProviderId = 'gemini'; Agent = 'gemini-claude'; MaxParallel = 1; Held = $true; HoldUntil = $now28.AddMinutes(30); HoldKind = 'probe'; ResetSource = 'guessed' }
    $pClaude28 = [PQShell.Modern.Data.PortfolioProviderItem]@{ ProviderId = 'anthropic'; Agent = 'claude'; MaxParallel = 1; Stopped = $true; StopLevel = 'drain' }
    $pMistral28 = [PQShell.Modern.Data.PortfolioProviderItem]@{ ProviderId = 'mistral'; Agent = 'mistral'; MaxParallel = 0; Held = $false; Stopped = $false }
    $fakeData28.Snapshot.Providers = [PQShell.Modern.Data.PortfolioProviderItem[]]@($pMistral28, $pCodex28, $pGemClaude28, $pClaude28, $pGemini28)
    $opts28 = [PQShell.Modern.RemoteBridge.RemoteDispatchOptions]::new()
    $opts28.Clock = $clk28
    $disp28 = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store28, $ring28, $audit28, $cq28, $fakeData28, $null, $null, $null, $opts28)
    $verifier28 = [PQShell.Modern.RemoteBridge.Tests.FakeCallerSessionVerifier]::new()
    $cli28 = [PQShell.Modern.RemoteBridge.LocalAppCommandHandler]::new($store28, $pair28, $audit28, $disp28, $cq28, $verifier28)
    $hub28 = [PQShell.Modern.RemoteBridge.RemoteStreamHub]::new(128, $clk28)
    $pfAdapter28 = [PQShell.Modern.RemoteBridge.PortfolioStateStreamAdapter]::new($hub28, [TimeSpan]::Zero)
    $sub28 = $hub28.Subscribe('dev-ro28', [string[]]@('portfolio'))
    $key28ro = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    $key28ev = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        $cfg28 = $store28.Load().Config
        $spkiRo28 = $key28ro.ExportSubjectPublicKeyInfo()
        $dRo28 = $cfg28.FindDevice('dev-ro28')
        $dRo28.PublicKeySpkiBase64 = [Convert]::ToBase64String($spkiRo28)
        $dRo28.KeyFingerprint = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::ComputeSpkiFingerprint($spkiRo28)
        $spkiEv28 = $key28ev.ExportSubjectPublicKeyInfo()
        $dEv28 = $cfg28.FindDevice('dev-ev28')
        $dEv28.PublicKeySpkiBase64 = [Convert]::ToBase64String($spkiEv28)
        $dEv28.KeyFingerprint = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::ComputeSpkiFingerprint($spkiEv28)
        $store28.Save($cfg28)

        # Catalog & manifest parity for queue stop
        $qsSpec28 = $Catalog::Find('queue stop')
        $qsMan28 = $byName['queue stop']
        $qsArgNames28 = @($qsMan28.args | ForEach-Object { [string]$_.name })
        $qsManOk28 = ($null -ne $qsSpec28 -and $qsSpec28.RiskClass -ceq 'writes-user-data' -and
            $qsSpec28.Tier.ToString() -ceq 'Everyday' -and $qsSpec28.Confirm.ToString() -ceq 'Grant' -and
            $qsSpec28.IsRemote -and $qsSpec28.Title -ceq 'Stop the queue' -and $qsSpec28.RequiredArgs.Count -eq 0 -and
            $null -ne $qsMan28 -and $qsMan28.risk -ceq 'writes-user-data' -and
            $qsMan28.remote.confirm -ceq 'grant' -and $qsMan28.remote.title -ceq 'Stop the queue' -and
            @($qsMan28.args | Where-Object { $_.required -eq $true }).Count -eq 0 -and
            ($qsArgNames28 -contains 'level') -and ($qsArgNames28 -contains 'target-kind') -and ($qsArgNames28 -contains 'target'))

        # Permission & dispatch checks
        $stopRo28 = $disp28.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'queue stop' 'dev-ro28' @{} $now28), $key28ro, $true, $false), $true).GetAwaiter().GetResult().Result
        $stopDef28 = $disp28.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'queue stop' 'dev-ev28' @{} $now28), $key28ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $defArgsOk28 = ($null -eq $fakeData28.LastStopLevel -and $null -eq $fakeData28.LastStopTargetKind -and $null -eq $fakeData28.LastStopTarget)
        $stopScoped28 = $disp28.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'queue stop' 'dev-ev28' @{ level = 'drain'; 'target-kind' = 'repo'; target = 'alpha' } $now28), $key28ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $scopedArgsOk28 = ($fakeData28.LastStopLevel -ceq 'drain' -and $fakeData28.LastStopTargetKind -ceq 'repo' -and $fakeData28.LastStopTarget -ceq 'alpha')
        $stopCallsBeforeBad28 = @($fakeData28.Calls | Where-Object { $_.StartsWith('stop:') }).Count
        $stopKill28 = $disp28.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'queue stop' 'dev-ev28' @{ level = 'kill' } $now28), $key28ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $stopHalt28 = $disp28.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'queue stop' 'dev-ev28' @{ level = 'halt' } $now28), $key28ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $stopBogus28 = $disp28.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'queue stop' 'dev-ev28' @{ level = 'bogus' } $now28), $key28ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $stopUnpairKind28 = $disp28.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'queue stop' 'dev-ev28' @{ 'target-kind' = 'repo' } $now28), $key28ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $stopUnpairTarget28 = $disp28.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'queue stop' 'dev-ev28' @{ target = 'alpha' } $now28), $key28ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $stopBadKind28 = $disp28.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'queue stop' 'dev-ev28' @{ 'target-kind' = 'cluster'; target = 'x' } $now28), $key28ev, $true, $false), $true).GetAwaiter().GetResult().Result
        $stopCallsAfterBad28 = @($fakeData28.Calls | Where-Object { $_.StartsWith('stop:') }).Count
        $dispatchOk28 = (
            $stopRo28.Outcome -eq $Outcome::NotPermitted -and $stopRo28.ExitCode -eq 12 -and $stopRo28.Reason -ceq 'no-grant' -and
            $stopDef28.Outcome -eq $Outcome::Done -and $defArgsOk28 -and
            $stopScoped28.Outcome -eq $Outcome::Done -and $scopedArgsOk28 -and
            $stopKill28.Outcome -eq $Outcome::BadArgument -and $stopKill28.ExitCode -eq 10 -and $stopKill28.Reason -ceq 'invalid-stop-level' -and
            $stopHalt28.Outcome -eq $Outcome::BadArgument -and $stopHalt28.ExitCode -eq 10 -and $stopHalt28.Reason -ceq 'invalid-stop-level' -and
            $stopBogus28.Outcome -eq $Outcome::BadArgument -and $stopBogus28.ExitCode -eq 10 -and $stopBogus28.Reason -ceq 'invalid-stop-level' -and
            $stopUnpairKind28.Outcome -eq $Outcome::BadArgument -and $stopUnpairKind28.ExitCode -eq 10 -and
            $stopUnpairTarget28.Outcome -eq $Outcome::BadArgument -and $stopUnpairTarget28.ExitCode -eq 10 -and
            $stopBadKind28.Outcome -eq $Outcome::BadArgument -and $stopBadKind28.ExitCode -eq 10 -and $stopBadKind28.Reason -ceq 'invalid-stop-target-kind' -and
            $stopCallsBeforeBad28 -eq $stopCallsAfterBad28
        )

        # LocalAppCommandHandler CLI parity
        $cliStopOk28 = $cli28.ExecuteAsync([string[]]@('queue', 'stop', '--level', 'drain', '--target-kind', 'agent', '--target', 'codex', '--json')).GetAwaiter().GetResult()
        $cliArgsOk28 = ($cliStopOk28.ExitCode -eq 0 -and $fakeData28.LastStopLevel -ceq 'drain' -and $fakeData28.LastStopTargetKind -ceq 'agent' -and $fakeData28.LastStopTarget -ceq 'codex')
        $cliStopKill28 = $cli28.ExecuteAsync([string[]]@('queue', 'stop', '--level', 'kill', '--json')).GetAwaiter().GetResult()
        $cliOk28 = ($cliArgsOk28 -and $cliStopKill28.ExitCode -eq 10)

        # dashboard summary providerLimits projection & sort order
        $dashRes28 = $disp28.DispatchSignedRemoteAsync($AuthType::SignEnvelope((New-Req 'dashboard summary' 'dev-ro28' @{} $now28), $key28ro, $true, $false), $true).GetAwaiter().GetResult().Result
        $dashJson28 = $dashRes28.Data | ConvertFrom-Json
        $pl28 = @($dashJson28.providerLimits)
        $dashOk28 = (
            $dashRes28.Outcome -eq $Outcome::Done -and $pl28.Count -eq 5 -and
            $pl28[0].provider -ceq 'anthropic' -and $pl28[0].pool -ceq 'claude' -and $pl28[0].status -ceq 'off' -and $pl28[0].reason -ceq 'stopped (drain)' -and ($null -eq $pl28[0].PSObject.Properties['resetAtUtc']) -and
            $pl28[1].provider -ceq 'gemini' -and $pl28[1].pool -ceq 'gemini' -and $pl28[1].status -ceq 'limit-held' -and $pl28[1].reason -ceq 'quota limit (log)' -and ($pl28[1].resetAtUtc -ceq $now28.AddHours(2).ToUniversalTime().ToString('O', [Globalization.CultureInfo]::InvariantCulture)) -and
            $pl28[2].provider -ceq 'gemini' -and $pl28[2].pool -ceq 'gemini-claude' -and $pl28[2].status -ceq 'limit-held' -and $pl28[2].reason -ceq 'quota limit (probe, guessed)' -and ($pl28[2].resetAtUtc -ceq $now28.AddMinutes(30).ToUniversalTime().ToString('O', [Globalization.CultureInfo]::InvariantCulture)) -and
            $pl28[3].provider -ceq 'mistral' -and $pl28[3].pool -ceq 'mistral' -and $pl28[3].status -ceq 'off' -and $pl28[3].reason -ceq 'disabled (maxParallel=0)' -and
            $pl28[4].provider -ceq 'openai' -and $pl28[4].pool -ceq 'codex' -and $pl28[4].status -ceq 'ready' -and ($null -eq $pl28[4].PSObject.Properties['reason']) -and ($null -eq $pl28[4].PSObject.Properties['resetAtUtc'])
        )

        # PortfolioStateStreamAdapter limits.delta emission, dedup, and hold-clear update
        $snap28a = [PQShell.Modern.Data.PortfolioSnapshot]::new()
        $snap28a.CapturedAtUtc = $now28
        $snap28a.Providers = [PQShell.Modern.Data.PortfolioProviderItem[]]@($pCodex28, $pGemini28, $pClaude28)
        $pfAdapter28.PublishPortfolioRefresh($snap28a)
        $pfAdapter28.PublishPortfolioRefresh($snap28a)
        $pGeminiCleared28 = [PQShell.Modern.Data.PortfolioProviderItem]@{ ProviderId = 'gemini'; Agent = 'gemini'; MaxParallel = 2; Held = $false; Stopped = $false }
        $snap28b = [PQShell.Modern.Data.PortfolioSnapshot]::new()
        $snap28b.CapturedAtUtc = $now28.AddMinutes(5)
        $snap28b.Providers = [PQShell.Modern.Data.PortfolioProviderItem[]]@($pCodex28, $pGeminiCleared28, $pClaude28)
        $pfAdapter28.PublishPortfolioRefresh($snap28b)

        $ldEvents28 = [System.Collections.Generic.List[object]]::new()
        $psEvents28 = [System.Collections.Generic.List[string]]::new()
        $f28 = $null
        while ($sub28.Reader.TryRead([ref]$f28)) {
            if ($f28.Type -ceq 'event' -and $null -ne $f28.Event) {
                if ($f28.Event.EventType -ceq 'limits.delta') { $ldEvents28.Add($f28.Event) }
                if ($f28.Event.EventType -ceq 'portfolio.summary') { $psEvents28.Add($f28.Event.DataJson) }
            }
        }
        $ld1 = if ($ldEvents28.Count -ge 1) { $ldEvents28[0].DataJson | ConvertFrom-Json } else { $null }
        $ld2 = if ($ldEvents28.Count -ge 2) { $ldEvents28[1].DataJson | ConvertFrom-Json } else { $null }
        $ld2Gem = if ($null -ne $ld2) { @($ld2.providerLimits | Where-Object { $_.pool -ceq 'gemini' })[0] } else { $null }
        $streamOk28 = (
            $ldEvents28.Count -eq 2 -and
            $ldEvents28[0].Topic -ceq 'portfolio' -and
            $ld1.readyCount -eq 1 -and $ld1.limitHeldCount -eq 1 -and $ld1.offCount -eq 1 -and @($ld1.providerLimits).Count -eq 3 -and
            $ld2.readyCount -eq 2 -and $ld2.limitHeldCount -eq 0 -and $ld2.offCount -eq 1 -and
            $null -ne $ld2Gem -and $ld2Gem.status -ceq 'ready' -and ($null -eq $ld2Gem.PSObject.Properties['resetAtUtc']) -and
            $psEvents28.Count -ge 1 -and $psEvents28[0].Contains('"providerLimits"')
        )

        $c28 = [ordered]@{ qsMan = $qsManOk28; dispatch = $dispatchOk28; cli = $cliOk28; dash = $dashOk28; stream = $streamOk28 }
        $bad28 = @($c28.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
        if ($bad28.Count -gt 0) { "  case28 failed: $($bad28 -join ', ')" }
        Assert-Case 'CANONR-1072: queue stop catalog/manifest/dispatch/CLI parity, dashboard summary providerLimits & limits.delta stream' ($bad28.Count -eq 0)
    } finally {
        $sub28.Dispose(); $pfAdapter28.Dispose()
        $key28ro.Dispose(); $key28ev.Dispose(); $cq28.Dispose()
    }

    # ---- 29 CANONR-1075: SessionSkillRemoteHookAdapter launch/input/stop/waiting-mirror, safe skill/script discovery & guards, ModernShellWindow wiring ----
    $r29 = New-Root 'case29'
    $proj29 = New-Root 'case29-proj'
    $skills29 = New-Root 'case29-skills'
    foreach ($sd in @(
        @{ dir = 'spec-quiz'; desc = 'Answer spec questions.' },
        @{ dir = 'consolidate'; desc = 'Consolidate open proposals.' },
        @{ dir = 'release'; desc = 'Forbidden release skill.' },
        @{ dir = 'store-publish'; desc = 'Forbidden store publish skill.' }
    )) {
        $sFolder29 = Join-Path $skills29 $sd.dir
        $null = New-Item -ItemType Directory -Force $sFolder29
        [IO.File]::WriteAllText((Join-Path $sFolder29 'SKILL.md'), "---`nname: $($sd.dir)`ndescription: '$($sd.desc)'`n---`n# $($sd.dir)`n")
    }
    $null = New-Item -ItemType Directory -Force (Join-Path $proj29 'tools\tests')
    [IO.File]::WriteAllText((Join-Path $proj29 'tools\check-rules.ps1'), "# check rules`n")
    [IO.File]::WriteAllText((Join-Path $proj29 'tools\tests\run-tier.ps1'), "# run tier`n")
    [IO.File]::WriteAllText((Join-Path $proj29 'deploy.ps1'), "# forbidden deploy`n")

    $store29 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r29)
    $store29.Save((New-OnConfig @((New-Dev 'dev-hi29' 'Always' 'Always' 'Always'))))
    $now29 = [DateTimeOffset]::Parse('2026-12-25T21:00:00Z')
    $clk29 = [Func[DateTimeOffset]] { $now29 }
    $ring29 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r29, $clk29)
    $audit29 = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r29, $clk29)
    $pair29 = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store29, $clk29)
    $cq29 = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new(4, [TimeSpan]::FromSeconds(10), $clk29, $pair29)
    $hub29 = [PQShell.Modern.RemoteBridge.RemoteStreamHub]::new(128, $clk29)
    $term29 = [PQShell.Modern.RemoteBridge.TerminalMirrorStreamAdapter]::new($hub29, [TimeSpan]::Zero)
    $hosts29 = [System.Collections.Generic.List[PQShell.Modern.RemoteBridge.Tests.FakeSessionConPtyHost]]::new()
    $hostFactory29 = [Func[PQShell.Modern.Terminal.IConPtyHost]] {
        $fh = [PQShell.Modern.RemoteBridge.Tests.FakeSessionConPtyHost]::new()
        $hosts29.Add($fh)
        return $fh
    }
    $mgr29 = [PQShell.Modern.Terminal.TerminalSessionManager]::new($hostFactory29)
    $mirrorSub29 = $mgr29.SubscribeAllMirrors($term29)
    $sub29 = $hub29.Subscribe('dev-hi29', [string[]]@('terminal'))
    $adOpts29 = [PQShell.Modern.RemoteBridge.SessionSkillRemoteHookOptions]::new()
    $adOpts29.PortfolioRoot = $r29
    $adOpts29.SkillsRoots = [string[]]@($skills29)
    $adOpts29.RepoRootResolver = [Func[string, string]] { param($k) if ($k -ceq 'alpha') { return $proj29 } return $null }
    $adOpts29.Clock = $clk29
    $adapter29 = [PQShell.Modern.RemoteBridge.SessionSkillRemoteHookAdapter]::new($mgr29, $term29, $hub29, $null, $adOpts29)
    $bridge29 = [PQShell.Modern.RemoteBridge.Tests.TestSessionHookBridge]::new($adapter29)
    $dOpts29 = [PQShell.Modern.RemoteBridge.RemoteDispatchOptions]::new()
    $dOpts29.Clock = $clk29
    $disp29 = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store29, $ring29, $audit29, $cq29, $null, $null, $term29, $bridge29, $dOpts29, $bridge29)
    $key29 = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        $cfg29 = $store29.Load().Config
        $spki29 = $key29.ExportSubjectPublicKeyInfo()
        $dHi29 = $cfg29.FindDevice('dev-hi29')
        $dHi29.PublicKeySpkiBase64 = [Convert]::ToBase64String($spki29)
        $dHi29.KeyFingerprint = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::ComputeSpkiFingerprint($spki29)
        $store29.Save($cfg29)

        $send29 = {
            param([string]$v, [hashtable]$a, $dc = $null)
            $env29 = New-Req $v 'dev-hi29' $a $now29
            if ($null -ne $dc) { $env29.DoubleConfirmation = $dc }
            $disp29.DispatchSignedRemoteAsync($AuthType::SignEnvelope($env29, $key29, $true, $false), $true).GetAwaiter().GetResult().Result
        }

        # 1) Launch all 5 runtimes + metadata + validation refusals
        $launchOk29 = $true
        $sessIds29 = @{}
        $idx29 = 0
        foreach ($rtName in @('claude', 'codex', 'gemini', 'antigravity', 'single-pass-robot')) {
            $lr = & $send29 'session launch' @{ project = 'alpha'; runtime = $rtName; ticket = "ALPHA-00$idx29"; preset = 'implement'; prompt = 'hello; world' }
            $lj = if ($lr.Data) { $lr.Data | ConvertFrom-Json } else { $null }
            if ($lr.Outcome -ne $Outcome::Done -or $null -eq $lj -or $lj.runtime -cne $rtName -or $lj.ticket -cne "ALPHA-00$idx29" -or $lj.preset -cne 'implement' -or $lj.waiting -ne $false) {
                $launchOk29 = $false
            } else {
                $sessIds29[$rtName] = [string]$lj.id
            }
            $idx29++
        }
        $badRt29 = & $send29 'session launch' @{ project = 'alpha'; runtime = 'powershell' }
        $relPreset29 = & $send29 'session launch' @{ project = 'alpha'; runtime = 'claude'; preset = 'release' }
        $sList29 = (& $send29 'sessions list' @{ project = 'alpha' }).Data | ConvertFrom-Json
        $launchOk29 = ($launchOk29 -and $badRt29.Outcome -eq $Outcome::BadArgument -and $relPreset29.Outcome -eq $Outcome::Refused -and $sList29.count -eq 5)

        # 2) session input: text + all 8 VT keys + missing target
        $claudeId29 = $sessIds29['claude']
        $claudeHost29 = $hosts29[0]
        $inTxt29 = & $send29 'session input' @{ session = $claudeId29; text = 'hi agent' }
        $allKeys29 = $true
        $Policy29 = [PQShell.Modern.RemoteBridge.RemoteSessionLabPolicy]
        foreach ($k29 in @('tab', 'ctrl-c', 'esc', 'up', 'down', 'left', 'right', 'enter')) {
            $kr29 = & $send29 'session input' @{ session = $claudeId29; key = $k29 }
            $vt29 = ''
            $null = $Policy29::TryTranslateSessionKeyToVt($k29, [ref]$vt29)
            if ($kr29.Outcome -ne $Outcome::Done -or -not ($claudeHost29.WrittenInputs -contains $vt29)) { $allKeys29 = $false }
        }
        $inMiss29 = & $send29 'session input' @{ session = 'no-such-session'; text = 'x' }
        $inputOk29 = ($inTxt29.Outcome -eq $Outcome::Done -and ($claudeHost29.WrittenInputs -contains 'hi agent') -and $allKeys29 -and $inMiss29.Outcome -eq $Outcome::Busy -and $inMiss29.Reason -ceq 'target-missing')

        # 3) session stop: interrupt sends Ctrl+C, graceful calls StopGracefullyAsync, sibling session untouched
        $codexId29 = $sessIds29['codex']
        $codexHost29 = $hosts29[1]
        $geminiId29 = $sessIds29['gemini']
        $geminiHost29 = $hosts29[2]
        $prevCtrlCount29 = @($codexHost29.WrittenInputs | Where-Object { $_ -ceq [string][char]3 }).Count
        $stInt29 = & $send29 'session stop' @{ session = $codexId29; mode = 'interrupt' }
        $afterCtrlCount29 = @($codexHost29.WrittenInputs | Where-Object { $_ -ceq [string][char]3 }).Count
        $stGrace29 = & $send29 'session stop' @{ session = $claudeId29; mode = 'graceful' }
        $stopOk29 = ($stInt29.Outcome -eq $Outcome::Done -and $afterCtrlCount29 -eq ($prevCtrlCount29 + 1) -and
            $stGrace29.Outcome -eq $Outcome::Done -and $claudeHost29.StopGracefullyCalls -eq 1 -and (-not $claudeHost29.IsRunning) -and
            $geminiHost29.IsRunning -and $geminiHost29.StopGracefullyCalls -eq 0 -and $geminiHost29.WrittenInputs.Count -eq 0)

        # 4) Waiting-state mirroring -> UpdateSessionMetadata + terminal.state stream deltas
        $wOn29 = $adapter29.MirrorWaitingState($geminiId29, $true, 'prompt-pattern')
        $sListWaitOn29 = (& $send29 'sessions list' @{ project = 'alpha' }).Data | ConvertFrom-Json
        $gemOn29 = @($sListWaitOn29.sessions | Where-Object { $_.id -ceq $geminiId29 })[0]
        $wOff29 = $adapter29.MirrorWaitingState($geminiId29, $false, 'input-resumed')
        $sListWaitOff29 = (& $send29 'sessions list' @{ project = 'alpha' }).Data | ConvertFrom-Json
        $gemOff29 = @($sListWaitOff29.sessions | Where-Object { $_.id -ceq $geminiId29 })[0]
        $hbReq29 = [PQShell.Modern.Terminal.TerminalSessionStartRequest]::new()
        $hbReq29.SessionId = 'host-sess-29'
        $hbReq29.ProjectKey = 'alpha'
        $hbReq29.SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Worker
        $hbReq29.Title = 'Host Worker 29'
        $hbReq29.IsHostBacked = $true
        $hbReq29.HostSessionId = 'fd-host-29'
        $hbReq29.Profile = 'codex-pq'
        $hbReq29.Model = 'gpt-test'
        $hbReq29.StartedBy = 'pq-r1'
        $null = $mgr29.CreateAndStartSession($hbReq29)
        $sListHb29 = (& $send29 'sessions list' @{ project = 'alpha' }).Data | ConvertFrom-Json
        $hbRow29 = @($sListHb29.sessions | Where-Object { $_.id -ceq 'host-sess-29' })[0]
        $null = $adapter29.MirrorWaitingState('host-sess-29', $true, 'host-waiting-input', 'running')
        $sListHbWait29 = (& $send29 'sessions list' @{ project = 'alpha' }).Data | ConvertFrom-Json
        $hbWaitRow29 = @($sListHbWait29.sessions | Where-Object { $_.id -ceq 'host-sess-29' })[0]
        $null = $adapter29.MirrorWaitingState('host-sess-29', $false, 'host-working', 'running')
        $waitOk29 = ($wOn29 -and $sListWaitOn29.waitingCount -eq 1 -and $gemOn29.waiting -eq $true -and
            $wOff29 -and $sListWaitOff29.waitingCount -eq 0 -and $gemOff29.waiting -eq $false -and
            $null -ne $hbRow29 -and $hbRow29.hostBacked -eq $true -and $hbRow29.hostSessionId -ceq 'fd-host-29' -and
            $hbRow29.profile -ceq 'codex-pq' -and $hbRow29.model -ceq 'gpt-test' -and $hbRow29.state -ceq 'running' -and
            $hbRow29.waiting -eq $false -and $null -ne $hbWaitRow29 -and $hbWaitRow29.waiting -eq $true)

        # 5) skills list & scripts list discovery + forbidden exclusion
        $skList29 = (& $send29 'skills list' @{ project = 'alpha' }).Data | ConvertFrom-Json
        $skIds29 = @($skList29.skills | ForEach-Object { [string]$_.id })
        $consSkill29 = @($skList29.skills | Where-Object { $_.id -ceq 'consolidate' })[0]
        $quizSkill29 = @($skList29.skills | Where-Object { $_.id -ceq 'spec-quiz' })[0]
        $scList29 = (& $send29 'scripts list' @{ project = 'alpha' }).Data | ConvertFrom-Json
        $scIds29 = @($scList29.scripts | ForEach-Object { [string]$_.id })
        $rulesSc29 = @($scList29.scripts | Where-Object { $_.id -ceq 'check-rules' })[0]
        $discOk29 = (($skIds29 -contains 'spec-quiz') -and ($skIds29 -contains 'consolidate') -and
            ($skIds29 -notcontains 'release') -and ($skIds29 -notcontains 'store-publish') -and
            $null -ne $consSkill29 -and $consSkill29.requiresDoubleConfirmation -eq $true -and
            $null -ne $quizSkill29 -and $quizSkill29.requiresDoubleConfirmation -eq $false -and
            @($quizSkill29.parameters).Count -ge 1 -and
            ($scIds29 -contains 'check-rules') -and ($scIds29 -contains 'check-fast-suite') -and
            ($scIds29 -notcontains 'deploy') -and $null -ne $rulesSc29 -and $rulesSc29.requiresPcConfirm -eq $true)

        # 6) skill run & script run guards, double-confirm, raw-shell & ForbiddenReleaseToken, stream deltas
        $srRaw1 = & $send29 'skill run' @{ skill = 'pwsh' }
        $srRaw2 = & $send29 'skill run' @{ skill = 'spec-quiz'; command = 'dir' }
        $srRaw3 = & $send29 'skill run' @{ skill = 'spec-quiz'; project = 'alpha'; params = '{"ticket":"A;B"}' }
        $srUndisc = & $send29 'skill run' @{ skill = 'unknown-skill'; project = 'alpha' }
        $rawOpts29 = [PQShell.Modern.RemoteBridge.SessionSkillRemoteHookOptions]::new()
        $rawOpts29.PortfolioRoot = $r29; $rawOpts29.SkillsRoots = [string[]]@($skills29); $rawOpts29.AllowRawShellRemote = $true; $rawOpts29.Clock = $clk29
        $rawAd29 = [PQShell.Modern.RemoteBridge.SessionSkillRemoteHookAdapter]::new($mgr29, $term29, $hub29, $null, $rawOpts29)
        try {
            $relSkill29 = $rawAd29.RunSkillAsync('release', [System.Collections.Generic.Dictionary[string, string]]::new(), $null).GetAwaiter().GetResult()
            $relScript29 = $rawAd29.RunScriptPresetAsync('deploy', [System.Collections.Generic.Dictionary[string, string]]::new()).GetAwaiter().GetResult()
        } finally {
            $rawAd29.Dispose()
        }
        $dcOk29 = [PQShell.Modern.RemoteBridge.RemoteDoubleConfirmation]::new()
        $dcOk29.FirstId = 'c1'; $dcOk29.FirstAtUtc = $now29.AddSeconds(-10); $dcOk29.SecondId = 'c2'; $dcOk29.SecondAtUtc = $now29.AddSeconds(-2); $dcOk29.TargetWorkerId = 'consolidate'
        $srNoDc = & $send29 'skill run' @{ skill = 'consolidate'; project = 'alpha' }
        $srOkCons = & $send29 'skill run' @{ skill = 'consolidate'; project = 'alpha'; 'confirm-first' = 'c1'; 'confirm-second' = 'c2' } $dcOk29
        $srOkQuiz = & $send29 'skill run' @{ skill = 'spec-quiz'; project = 'alpha'; params = '{"ticket":"ALPHA-001"}' }
        $srConsData = if ($srOkCons.Data) { $srOkCons.Data | ConvertFrom-Json } else { $null }
        $srQuizData = if ($srOkQuiz.Data) { $srOkQuiz.Data | ConvertFrom-Json } else { $null }
        $srQuizSess = if ($null -ne $srQuizData) { $mgr29.GetSession([string]$srQuizData.sessionId) } else { $null }
        $srQuizTracked = if ($null -ne $srQuizData) { @($term29.GetTrackedSessions() | Where-Object { $_.SessionId -ceq [string]$srQuizData.sessionId })[0] } else { $null }
        $srQuizHost = $hosts29[$hosts29.Count - 1]
        $srQuizHost.TriggerExit(0)
        $scRunArgs29 = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
        $scRunArgs29['project'] = 'alpha'
        $scOkRun = $adapter29.RunScriptPresetAsync('check-rules', $scRunArgs29).GetAwaiter().GetResult()
        $scRunHost = $hosts29[$hosts29.Count - 1]
        $scRunHost.TriggerExit(0)

        $evTypes29 = [System.Collections.Generic.List[string]]::new()
        $termReasons29 = [System.Collections.Generic.List[string]]::new()
        $skillStartedData29 = [System.Collections.Generic.List[string]]::new()
        $skillCompletedData29 = [System.Collections.Generic.List[string]]::new()
        $f29 = $null
        while ($sub29.Reader.TryRead([ref]$f29)) {
            if ($f29.Type -ceq 'event' -and $null -ne $f29.Event) {
                $evTypes29.Add($f29.Event.EventType)
                if ($f29.Event.EventType -ceq 'terminal.state') { $termReasons29.Add($f29.Event.DataJson) }
                elseif ($f29.Event.EventType -ceq 'skill.started') { $skillStartedData29.Add($f29.Event.DataJson) }
                elseif ($f29.Event.EventType -ceq 'skill.completed') { $skillCompletedData29.Add($f29.Event.DataJson) }
            }
        }
        $srQuizStartedOk29 = (@($skillStartedData29 | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object {
            $_.skill -ceq 'spec-quiz' -and $_.status -ceq 'console-opened' -and $_.agentStarted -eq $false -and
            $_.executionMode -ceq 'console-only' -and $_.suggestedCommand -ceq '/sza:spec-quiz ALPHA-001' -and
            $_.message -like 'Opened console for skill spec-quiz*' -and $_.message -notlike 'Started skill*'
        }).Count -eq 1)
        $srQuizCompletedOk29 = (@($skillCompletedData29 | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object {
            $_.message -ceq 'Console for skill spec-quiz closed cleanly.'
        }).Count -eq 1)
        $srConsoleCmdOk29 = ($null -ne $srQuizSess -and
            $srQuizSess.Metadata.SessionType -eq [PQShell.Modern.Terminal.TerminalSessionType]::Shell -and
            $srQuizSess.Metadata.Title -ceq 'Skill console - spec-quiz' -and
            $srQuizSess.Metadata.Command -like '*no agent started; no provider quota used*' -and
            $srQuizSess.Metadata.Command -like '*$env:SZA_REMOTE_SKILL_COMMAND*' -and
            $srQuizSess.Metadata.Command -notlike '*ALPHA-001*' -and
            $null -ne $srQuizTracked -and $srQuizTracked.Runtime -ceq 'console')
        $srPayloadOk29 = ($null -ne $srConsData -and $srConsData.status -ceq 'console-opened' -and $srConsData.agentStarted -eq $false -and
            $null -ne $srQuizData -and $srQuizData.status -ceq 'console-opened' -and $srQuizData.agentStarted -eq $false -and
            $srQuizData.executionMode -ceq 'console-only' -and $srQuizData.suggestedCommand -ceq '/sza:spec-quiz ALPHA-001' -and
            $srQuizData.message -like 'Opened console for skill spec-quiz*' -and $srQuizData.message -notlike 'Started skill*')
        $guardsOk29 = ($adapter29.RequiresDoubleConfirmation('consolidate', [System.Collections.Generic.Dictionary[string, string]]::new()) -and
            $srRaw1.Reason -ceq 'raw-shell-forbidden' -and $srRaw2.Reason -ceq 'raw-shell-forbidden' -and
            $srRaw3.Reason -ceq 'raw-shell-forbidden' -and $srUndisc.Reason -ceq 'target-not-in-discovered-catalog' -and
            $relSkill29.Outcome -eq $Outcome::Refused -and $relSkill29.Reason -ceq 'one-way-release-forbidden' -and
            $relScript29.Outcome -eq $Outcome::Refused -and $relScript29.Reason -ceq 'one-way-release-forbidden' -and
            $srNoDc.Outcome -eq $Outcome::Refused -and $srNoDc.Reason -ceq 'double-confirmation-required' -and
            $srOkCons.Outcome -eq $Outcome::Done -and $srOkQuiz.Outcome -eq $Outcome::Done -and $scOkRun.Outcome -eq $Outcome::Done -and
            $srPayloadOk29 -and $srConsoleCmdOk29 -and $srQuizStartedOk29 -and $srQuizCompletedOk29 -and
            ($evTypes29 -contains 'skill.started') -and ($evTypes29 -contains 'skill.completed') -and
            ($evTypes29 -contains 'script.started') -and ($evTypes29 -contains 'script.completed') -and
            @($termReasons29 | Where-Object { $_ -like '*waiting*' }).Count -ge 1 -and
            @($termReasons29 | Where-Object { $_ -like '*resumed*' }).Count -ge 1)

        # 7) Static ModernShellWindow.cs wiring verification
        $shellText29 = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\ModernShellWindow.cs'))
        $wireTokens29 = @(
            'new SessionSkillRemoteHookAdapter(',
            'detector.StateChanged += OnTerminalBadgeStateChanged;',
            'MirrorWaitingState(',
            '_subscribedStateDetector.StateChanged -= OnTerminalBadgeStateChanged;',
            '_sessionSkillHooks?.Dispose();',
            'adapter.LaunchSessionAsync(projectKey, args, ct)',
            'adapter.RunScriptPresetAsync(presetName, args, ct)',
            'adapter.SendSessionInputAsync(sessionId, text, key, args, ct)',
            'adapter.StopSessionAsync(sessionId, mode, args, ct)',
            'adapter.ListSkillsAsync(projectKey, ct)',
            'adapter.ListScriptsAsync(projectKey, ct)',
            'adapter.RunSkillAsync(skillName, args, doubleConfirmation, ct)',
            '_shell._sessionSkillHooks?.RequiresDoubleConfirmation(skillName, args)'
        )
        $shellWireOk29 = (@($wireTokens29 | Where-Object { -not $shellText29.Contains($_) }).Count -eq 0)

        $c29 = [ordered]@{
            launch = $launchOk29; input = $inputOk29; stop = $stopOk29
            wait = $waitOk29; discovery = $discOk29; guards = $guardsOk29; shellWire = $shellWireOk29
        }
        $bad29 = @($c29.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
        if ($bad29.Count -gt 0) { "  case29 failed: $($bad29 -join ', ')" }
        Assert-Case 'CANONR-1075: SessionSkillRemoteHookAdapter launch/input/stop/waiting-mirror, skill/script discovery & guards, ModernShellWindow wiring' ($bad29.Count -eq 0)
    } finally {
        $sub29.Dispose(); $mirrorSub29.Dispose(); $adapter29.Dispose(); $mgr29.Dispose(); $term29.Dispose()
        $key29.Dispose(); $cq29.Dispose()
    }

    # ---- 29 CANONR-1073: build.* progress stream, build artifact chunked debug APK, .sha256 sidecar, release refusal ----
    function D29([hashtable]$H) { $d = [Collections.Generic.Dictionary[string,string]]::new(); foreach ($k in $H.Keys) { $d[[string]$k] = [string]$H[$k] }; return ,$d }
    $r29 = New-Root 'case29'
    $store29 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r29)
    $store29.Save((New-OnConfig @()))
    $ring29 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r29)
    $audit29 = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r29)
    $pair29 = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store29)
    $cq29 = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new(4, [TimeSpan]::FromSeconds(10), $null, $pair29)
    $hub29 = [PQShell.Modern.RemoteBridge.RemoteStreamHub]::new(128)
    $tracker29 = [PQShell.Modern.RemoteBridge.RemoteBuildProgressTracker]::new($hub29)
    $opts29 = [PQShell.Modern.RemoteBridge.RemoteDispatchOptions]::new()
    $opts29.BuildTracker = $tracker29
    $hooks29 = [PQShell.Modern.RemoteBridge.Tests.FakeHighRiskHooks]::new()
    $disp29 = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store29, $ring29, $audit29, $cq29, $null, $null, $null, $hooks29, $opts29)
    $sub29 = $hub29.Subscribe('dev-29', [string[]]@('builds'))
    try {
        # Catalog & manifest parity
        $baSpec29 = $Catalog::Find('build artifact')
        $baMan29 = $byName['build artifact']
        $baArgs29 = @($baMan29.args | ForEach-Object { [string]$_.name })
        $parity29 = ($null -ne $baSpec29 -and $baSpec29.RiskClass -ceq 'reads-user-data' -and $baSpec29.IsRemote -and
            $baSpec29.Title -ceq 'Download a build artifact' -and (($baSpec29.RequiredArgs -join ',') -ceq 'project,build') -and
            $null -ne $baMan29 -and $baMan29.risk -ceq 'reads-user-data' -and $baMan29.remote.title -ceq 'Download a build artifact' -and
            ($baArgs29 -contains 'offset') -and ($baArgs29 -contains 'max-bytes') -and
            ([PQShell.Modern.RemoteBridge.RemoteStreamTopics]::All -contains 'builds') -and
            (([PQShell.Modern.RemoteBridge.RemoteBuildProgressTracker]::Stages -join ',') -ceq 'queued,waiting-token,building,delivering,ready,failed'))

        # build run emits build.queued and returns the build id
        $run29 = $disp29.DispatchLocalAsync('build run', (D29 @{ project = 'alpha' }), 1234).GetAwaiter().GetResult()
        $runData29 = $run29.Data | ConvertFrom-Json
        $bid29 = [string]$runData29.buildId
        $runOk29 = ($run29.Outcome.ToString() -ceq 'Done' -and $bid29.Length -eq 16 -and $runData29.project -ceq 'alpha' -and $runData29.buildStage -ceq 'queued')

        # The rest of the pipeline: forward only, each once; a release APK is never recorded
        $apkDir29 = Join-Path $r29 'out'; $null = New-Item -ItemType Directory -Path $apkDir29 -Force
        $apk29 = Join-Path $apkDir29 'app-debug.apk'
        $bytes29 = [byte[]](0..99 | ForEach-Object { [byte]($_ * 7 % 256) })
        [IO.File]::WriteAllBytes($apk29, $bytes29)
        $sha29 = ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes29))).ToLowerInvariant()
        [IO.File]::WriteAllText($apk29 + '.sha256', "$sha29  app-debug.apk`n")
        $relApk29 = Join-Path $apkDir29 'app-release.apk'; [IO.File]::WriteAllBytes($relApk29, $bytes29)
        $moves29 = @(
            $tracker29.Report($bid29, 'alpha', 'waiting-token'),
            $tracker29.Report($bid29, 'alpha', 'waiting-token'),
            $tracker29.Report($bid29, 'alpha', 'building'),
            $tracker29.Report($bid29, 'alpha', 'queued'),
            $tracker29.Report($bid29, 'alpha', 'delivering', $null, $relApk29),
            $tracker29.Report($bid29, 'alpha', 'delivering', $null, $apk29),
            $tracker29.Report($bid29, 'alpha', 'ready'),
            $tracker29.Report($bid29, 'alpha', 'failed')
        )
        $movesOk29 = (($moves29 | ForEach-Object { if ($_) { '1' } else { '0' } }) -join '') -ceq '10100110'
        $types29 = [Collections.Generic.List[string]]::new(); $topicsOk29 = $true; $f29 = $null
        while ($sub29.Reader.TryRead([ref]$f29)) {
            if ($f29.Type -ceq 'event' -and $null -ne $f29.Event) {
                $types29.Add($f29.Event.EventType)
                if ($f29.Event.Topic -cne 'builds' -or -not $f29.Event.DataJson.Contains($bid29)) { $topicsOk29 = $false }
            }
        }
        $streamOk29 = ($topicsOk29 -and ($types29 -join ',') -ceq 'build.queued,build.waiting-token,build.building,build.delivering,build.ready')

        # A failing hook ends in build.failed
        $failBid29 = $tracker29.NewBuildId()
        $failOk29 = ($tracker29.Report($failBid29, 'alpha', 'queued') -and $tracker29.Report($failBid29, 'alpha', 'failed') -and
            $tracker29.GetStage($failBid29) -ceq 'failed' -and -not $tracker29.Report($failBid29, 'alpha', 'building'))

        # Chunked download in the ticket attachment shape, sidecar inline on the final chunk
        $c1 = $disp29.DispatchLocalAsync('build artifact', (D29 @{ project = 'alpha'; build = $bid29; 'max-bytes' = '60' }), 1234).GetAwaiter().GetResult()
        $c2 = $disp29.DispatchLocalAsync('build artifact', (D29 @{ project = 'alpha'; build = $bid29; offset = '60'; 'max-bytes' = '60' }), 1234).GetAwaiter().GetResult()
        $j1 = $c1.Data | ConvertFrom-Json; $j2 = $c2.Data | ConvertFrom-Json
        $joined29 = [byte[]]([Convert]::FromBase64String($j1.dataBase64) + [Convert]::FromBase64String($j2.dataBase64))
        $shapeNames29 = @('project', 'build', 'name', 'mimeType', 'kind', 'totalBytes', 'offset', 'length', 'hasMore', 'truncated', 'sha256', 'dataBase64', 'sidecarName', 'sidecarSha256')
        $chunkOk29 = ($c1.Outcome.ToString() -ceq 'Done' -and $j1.hasMore -and $j1.length -eq 60 -and $null -eq $j1.PSObject.Properties['sidecarSha256'] -and
            $c2.Outcome.ToString() -ceq 'Done' -and -not $j2.hasMore -and $j2.offset -eq 60 -and $j2.length -eq 40 -and
            $j2.sidecarSha256 -ceq $sha29 -and $j2.sha256 -ceq $sha29 -and $j2.sidecarName -ceq 'app-debug.apk.sha256' -and
            $j1.totalBytes -eq 100 -and $j1.mimeType -ceq 'application/vnd.android.package-archive' -and
            ([Convert]::ToBase64String($joined29) -ceq [Convert]::ToBase64String($bytes29)) -and
            @($shapeNames29 | Where-Object { $null -eq $j2.PSObject.Properties[$_] }).Count -eq 0 -and
            [PQShell.Modern.RemoteBridge.RemoteTriageAndReaderService]::MaxAttachmentChunkRawBytes -eq 36864)

        # Refusals: wrong project, unknown build, not ready, release name, sidecar mismatch, tracking off
        $wrongProj29 = $disp29.DispatchLocalAsync('build artifact', (D29 @{ project = 'beta'; build = $bid29 }), 1234).GetAwaiter().GetResult()
        $notReady29 = $disp29.DispatchLocalAsync('build artifact', (D29 @{ project = 'alpha'; build = $failBid29 }), 1234).GetAwaiter().GetResult()
        $releaseName29 = (-not [PQShell.Modern.RemoteBridge.RemoteBuildProgressTracker]::IsDebugApkName('app-release.apk') -and
            -not [PQShell.Modern.RemoteBridge.RemoteBuildProgressTracker]::IsDebugApkName('app-debug.aab') -and
            [PQShell.Modern.RemoteBridge.RemoteBuildProgressTracker]::IsDebugApkName('app-debug.apk'))
        [IO.File]::WriteAllText($apk29 + '.sha256', ('0' * 64))
        $mismatch29 = $disp29.DispatchLocalAsync('build artifact', (D29 @{ project = 'alpha'; build = $bid29 }), 1234).GetAwaiter().GetResult()
        $optsOff29 = [PQShell.Modern.RemoteBridge.RemoteDispatchOptions]::new()
        $dispOff29 = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store29, $ring29, $audit29, $cq29, $null, $null, $null, $hooks29, $optsOff29)
        $off29 = $dispOff29.DispatchLocalAsync('build artifact', (D29 @{ project = 'alpha'; build = $bid29 }), 1234).GetAwaiter().GetResult()
        $refuseOk29 = ($wrongProj29.Reason -ceq 'target-missing' -and $notReady29.Reason -ceq 'target-missing' -and $releaseName29 -and
            $mismatch29.Reason -ceq 'sidecar-mismatch' -and $mismatch29.Outcome.ToString() -ceq 'Failed' -and
            $off29.Reason -ceq 'build-tracking-off' -and $off29.Outcome.ToString() -ceq 'Refused')

        $c29 = [ordered]@{ parity = $parity29; run = $runOk29; moves = $movesOk29; stream = $streamOk29; fail = $failOk29; chunk = $chunkOk29; refuse = $refuseOk29 }
        $bad29 = @($c29.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
        if ($bad29.Count -gt 0) { "  case29 failed: $($bad29 -join ', ') (run=$($run29.Outcome)/$($run29.Reason)/$($run29.Data); types=$($types29 -join ','); c1=$($c1.Outcome)/$($c1.Reason))" }
        Assert-Case 'CANONR-1073: build.* stream order, build artifact chunk shape, .sha256 sidecar, release refusal & catalog/manifest parity' ($bad29.Count -eq 0)
    } finally {
        $sub29.Dispose(); $cq29.Dispose()
    }

    # ---- 30 CANONR-1137: personal access mode rules (REMOTE-CONTROL 0.30 R32-R35) ----
    $r30 = New-Root 'case30'
    $script:now30 = [DateTimeOffset]::UtcNow
    $clk30 = [Func[DateTimeOffset]] { $script:now30 }
    $store30 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r30)
    $defaults30 = $store30.Load().Config
    $defaultsOk30 = ($defaults30.SchemaVersion -eq 1 -and $defaults30.AccessMode -eq $AccessMode::Personal -and -not $defaults30.Enabled)
    # Older build config without accessMode/personalLinked loads cleanly as Personal + unmarked device
    [IO.File]::WriteAllText($store30.FilePath, '{"schemaVersion":1,"enabled":true,"listenPort":47831,"requireTls":true,"devices":[{"deviceId":"legacy-phone","deviceName":"Legacy Phone","readOnlyGrant":"none","everydayGrant":"ask","highRiskGrant":"none"}]}')
    $legacyCfg30 = $store30.Load().Config
    $legacyDev30 = $legacyCfg30.FindDevice('legacy-phone')
    $legacyLoadOk30 = ($legacyCfg30.SchemaVersion -eq 1 -and $legacyCfg30.AccessMode -eq $AccessMode::Personal -and $null -ne $legacyDev30 -and -not $legacyDev30.PersonalLinked -and $legacyDev30.EverydayGrant -eq $Level::Ask)

    $certMgr30 = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::new($r30, $clk30)
    $pair30 = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store30, $clk30)
    $ring30 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r30)
    $audit30 = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r30)
    $hub30 = [PQShell.Modern.RemoteBridge.RemoteStreamHub]::new()
    $cq30 = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new(4, [TimeSpan]::FromSeconds(10), $clk30, $pair30)
    $hr30 = [PQShell.Modern.RemoteBridge.Tests.FakeHighRiskHooks]::new()
    $sl30 = [PQShell.Modern.RemoteBridge.Tests.FakeSessionLabHooks]::new()
    $sl30.DynamicDoubleConfirmSkills.Add('custom-danger') | Out-Null
    $dOpts30 = [PQShell.Modern.RemoteBridge.RemoteDispatchOptions]::new(); $dOpts30.Clock = $clk30
    $disp30 = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store30, $ring30, $audit30, $cq30, $null, $null, $null, $hr30, $dOpts30, $sl30)
    $ver30 = [PQShell.Modern.RemoteBridge.Tests.FakeCallerSessionVerifier]::new()
    $cli30 = [PQShell.Modern.RemoteBridge.LocalAppCommandHandler]::new($store30, $pair30, $audit30, $disp30, $cq30, $ver30, $null, $clk30)
    $vm30 = [PQShell.Modern.RemoteBridge.ExternalControlViewModel]::new($store30, $certMgr30, $pair30, $cq30, $audit30, $null, $null, $clk30)
    $srvOpts30 = [PQShell.Modern.RemoteBridge.RemoteBridgeServerOptions]::new()
    $srvOpts30.AllowEphemeralPortForTesting = $true; $srvOpts30.OverrideBindPort = 0; $srvOpts30.HeartbeatInterval = [TimeSpan]::FromSeconds(10)
    $srvOpts30.StreamAccessCheckInterval = [TimeSpan]::FromMilliseconds(100)
    # Keep srv30/audit30/ring30 on the real UTC clock: PowerShell ScriptBlock delegates throw when called on ThreadPool threads.
    $srv30 = [PQShell.Modern.RemoteBridge.RemoteBridgeServer]::new($store30, $certMgr30, $pair30, $hub30, $audit30, $ring30, $disp30.CreateServerHandler(), $null, $srvOpts30)
    $keyLinked30 = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    $keyOld30 = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        # Attach key to legacy-phone so it can sign requests over TLS
        $oldSpki30 = $keyOld30.ExportSubjectPublicKeyInfo()
        $legacyUpd30 = $store30.Load().Config.FindDevice('legacy-phone').Clone()
        $legacyUpd30.PublicKeySpkiBase64 = [Convert]::ToBase64String($oldSpki30)
        $legacyUpd30.KeyFingerprint = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::ComputeSpkiFingerprint($oldSpki30)
        $null = $store30.TryUpdateDevice($Origin::LocalPerson, $legacyUpd30)

        $st30 = $srv30.StartAsync().GetAwaiter().GetResult()
        $port30 = $srv30.BoundPort

        # Enroll linked-phone while AccessMode is Personal -> PersonalLinked = true, grants = None
        $ps30 = $pair30.StartPairingSession('localhost', '127.0.0.1', 47831, $srv30.CertSha256Fingerprint, $srv30.SpkiSha256Fingerprint)
        $er30 = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
        $er30.Token = $ps30.Token; $er30.DeviceId = 'linked-phone'; $er30.DeviceName = 'Linked Phone'; $er30.PublicKeySpkiBase64 = [Convert]::ToBase64String($keyLinked30.ExportSubjectPublicKeyInfo())
        $pairRes30 = $pair30.CompletePairing($er30)
        $cfgLinked30 = $store30.Load().Config
        $linkedDev30 = $cfgLinked30.FindDevice('linked-phone')

        # R32: linked phone with no grant -> Always for every remote verb (confirm: device included), double-confirm kept
        $allRemoteAllow30 = $true
        foreach ($v30 in $Catalog::All) {
            if (-not $v30.IsRemote -or $v30.Name -ceq 'worker kill') { continue }
            $dec30 = Ev $cfgLinked30 (New-Req $v30.Name 'linked-phone' @{ skill = 'spec-quiz' } $script:now30)
            if (-not (Test-Decision $dec30 'Allow')) { $allRemoteAllow30 = $false; "  case30 R32 verb $($v30.Name) -> $($dec30.Kind)/$($dec30.Reason)" }
        }
        $killNoDc30 = Ev $cfgLinked30 (New-Req 'worker kill' 'linked-phone' @{ worker = 'w-1' } $script:now30)
        $killEnv30 = New-Req 'worker kill' 'linked-phone' @{ worker = 'w-1'; 'confirm-first' = 'f1'; 'confirm-second' = 'f2' } $script:now30
        $killEnv30.DoubleConfirmation = [PQShell.Modern.RemoteBridge.RemoteDoubleConfirmation]::new()
        $killEnv30.DoubleConfirmation.FirstId = 'f1'; $killEnv30.DoubleConfirmation.FirstAtUtc = $script:now30.AddSeconds(-10)
        $killEnv30.DoubleConfirmation.SecondId = 'f2'; $killEnv30.DoubleConfirmation.SecondAtUtc = $script:now30.AddSeconds(-2)
        $killEnv30.DoubleConfirmation.TargetWorkerId = 'w-1'
        $killDcOk30 = Ev $cfgLinked30 $killEnv30
        $skNoDc30 = $disp30.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'skill run' 'linked-phone' @{ skill = 'custom-danger' } $script:now30), $keyLinked30))).GetAwaiter().GetResult()
        $skEnv30 = New-Req 'skill run' 'linked-phone' @{ skill = 'custom-danger'; 'confirm-first' = 's1'; 'confirm-second' = 's2' } $script:now30
        $skEnv30.DoubleConfirmation = [PQShell.Modern.RemoteBridge.RemoteDoubleConfirmation]::new()
        $skEnv30.DoubleConfirmation.FirstId = 's1'; $skEnv30.DoubleConfirmation.FirstAtUtc = $script:now30.AddSeconds(-10)
        $skEnv30.DoubleConfirmation.SecondId = 's2'; $skEnv30.DoubleConfirmation.SecondAtUtc = $script:now30.AddSeconds(-2)
        $skEnv30.DoubleConfirmation.TargetWorkerId = 'custom-danger'
        $skDcOk30 = $disp30.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope($skEnv30, $keyLinked30))).GetAwaiter().GetResult()
        $consNoDc30 = Ev $cfgLinked30 (New-Req 'skill run' 'linked-phone' @{ skill = 'consolidate' } $script:now30)

        # remote commands reports access = always for every remote verb and omits setup mode
        $cmdList30 = $disp30.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'commands' 'linked-phone' @{} $script:now30), $keyLinked30))).GetAwaiter().GetResult()
        $cmdEntries30 = @(($cmdList30.Result.Data | ConvertFrom-Json).commands)
        $cmdAllAlways30 = (@($cmdEntries30 | Where-Object { $_.access -cne 'always' }).Count -eq 0 -and @($cmdEntries30 | Where-Object { $_.name -ceq 'setup mode' }).Count -eq 0)

        # Loopback TLS /v1/stream succeeds for linked phone with ReadOnlyGrant = None, refuses legacy unmarked phone
        $sLinked30 = Open-BridgeTlsClient $port30
        try {
            $wStreamL30 = $WireReq::new(); $wStreamL30.Endpoint = '/v1/stream'
            $wStreamL30.Stream = [PQShell.Modern.RemoteBridge.RemoteStreamSubscribeRequest]::new()
            $wStreamL30.Stream.Auth = $AuthType::SignEnvelope((New-Req 'status' 'linked-phone' @{} $script:now30), $keyLinked30, $true, $false)
            $wStreamL30.Stream.Topics.Add('workers'); $wStreamL30.Stream.Compression = 'none'
            $null = $Framing::WriteFrameAsync($sLinked30.Ssl, [Text.Json.JsonSerializer]::SerializeToUtf8Bytes($wStreamL30, $RemoteJsonType::Options), $Compression::None, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
            $fSubLinked30 = Read-StreamFrame $sLinked30.Ssl 1500
        } finally {
            try { $sLinked30.Ssl.Dispose() } catch { }
            try { $sLinked30.Tcp.Dispose() } catch { }
        }
        $fSubLinkedType30 = if ($null -ne $fSubLinked30) { [string]$fSubLinked30.Frame.Type } else { '<null>' }
        $wStreamO30 = $WireReq::new(); $wStreamO30.Endpoint = '/v1/stream'
        $wStreamO30.Stream = [PQShell.Modern.RemoteBridge.RemoteStreamSubscribeRequest]::new()
        $wStreamO30.Stream.Auth = $AuthType::SignEnvelope((New-Req 'status' 'legacy-phone' @{} $script:now30), $keyOld30, $true, $false)
        $wStreamO30.Stream.Topics.Add('workers'); $wStreamO30.Stream.Compression = 'none'
        $oldStreamDenied30 = Invoke-BridgeRpc $port30 $wStreamO30

        # ViewModel summary + setup status in personal mode
        $vm30.Refresh()
        $vmLinked30 = @($vm30.Devices | Where-Object { $_.DeviceId -ceq 'linked-phone' })[0]
        $vmOld30 = @($vm30.Devices | Where-Object { $_.DeviceId -ceq 'legacy-phone' })[0]
        $statusPers30 = $cli30.ExecuteAsync([string[]]@('setup', 'status', '--json')).GetAwaiter().GetResult().Data.GetRawText() | ConvertFrom-Json
        $stLinkedPers30 = @($statusPers30.devices | Where-Object { $_.deviceId -ceq 'linked-phone' })[0]
        $stOldPers30 = @($statusPers30.devices | Where-Object { $_.deviceId -ceq 'legacy-phone' })[0]

        $r32Ok30 = ($st30.Started -and $pairRes30.Succeeded -and $linkedDev30.PersonalLinked -and
            $linkedDev30.ReadOnlyGrant -eq $Level::None -and $linkedDev30.EverydayGrant -eq $Level::None -and $linkedDev30.HighRiskGrant -eq $Level::None -and
            $allRemoteAllow30 -and
            (Test-Decision $killNoDc30 'Refuse' 'Refused' 'double-confirmation-required') -and
            (Test-Decision $killDcOk30 'Allow') -and
            (Test-Decision $consNoDc30 'Refuse' 'Refused' 'double-confirmation-required') -and
            $skNoDc30.Result.Outcome -eq $Outcome::Refused -and $skNoDc30.Result.Reason -ceq 'double-confirmation-required' -and
            $skDcOk30.Result.Outcome -eq $Outcome::Done -and
            $cmdAllAlways30 -and $fSubLinkedType30 -ceq 'subscribed' -and
            $vm30.AccessMode -eq $AccessMode::Personal -and
            $vmLinked30.PersonalLinked -and $vmLinked30.SummaryKey -ceq 'sum-all' -and $vmLinked30.SummaryLabel -ceq 'everything allowed' -and
            $statusPers30.mode -ceq 'personal' -and $stLinkedPers30.personalLinked -eq $true -and $stLinkedPers30.verbs.'script run' -ceq 'always')

        # R33: old unmarked phone unchanged in personal mode
        $oldCmdList30 = $disp30.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'commands' 'legacy-phone' @{} $script:now30), $keyOld30))).GetAwaiter().GetResult()
        $oldCmdMap30 = @{}
        foreach ($ce30 in @(($oldCmdList30.Result.Data | ConvertFrom-Json).commands)) { $oldCmdMap30[[string]$ce30.name] = [string]$ce30.access }
        $r33Ok30 = ((Test-Decision (Ev $cfgLinked30 (New-Req 'status' 'legacy-phone' @{} $script:now30)) 'Allow') -and
            (Test-Decision (Ev $cfgLinked30 (New-Req 'dashboard summary' 'legacy-phone' @{} $script:now30)) 'Refuse' 'NotPermitted' 'no-grant') -and
            (Test-Decision (Ev $cfgLinked30 (New-Req 'ticket pin' 'legacy-phone' @{ project = 'a'; id = 'T-1' } $script:now30)) 'AskOnPc') -and
            (Test-Decision (Ev $cfgLinked30 (New-Req 'script run' 'legacy-phone' @{ preset = 'p' } $script:now30)) 'Refuse' 'NotPermitted' 'no-grant') -and
            (Test-Decision (Ev $cfgLinked30 (New-Req 'worker kill' 'legacy-phone' @{ worker = 'w-1' } $script:now30)) 'Refuse' 'NotPermitted' 'no-grant') -and
            ($null -ne $oldStreamDenied30) -and (-not $oldStreamDenied30.Ok) -and $oldStreamDenied30.Reason -ceq 'no-grant' -and
            $oldCmdMap30['dashboard summary'] -ceq 'no-access' -and $oldCmdMap30['ticket pin'] -ceq 'ask' -and
            (-not $vmOld30.PersonalLinked) -and $vmOld30.SummaryKey -ceq 'sum-custom' -and
            $stOldPers30.personalLinked -eq $false)

        # Re-link legacy-phone (same key) in personal mode -> gets PersonalLinked while preserving EverydayGrant = Ask
        $psRelink30 = $pair30.StartPairingSession('localhost', '127.0.0.1', 47831, $srv30.CertSha256Fingerprint, $srv30.SpkiSha256Fingerprint)
        $erRelink30 = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
        $erRelink30.Token = $psRelink30.Token; $erRelink30.DeviceId = 'legacy-phone'; $erRelink30.DeviceName = 'Legacy Phone'; $erRelink30.PublicKeySpkiBase64 = [Convert]::ToBase64String($oldSpki30)
        $relinkRes30 = $pair30.CompletePairing($erRelink30)
        $relinked30 = $store30.Load().Config.FindDevice('legacy-phone')
        $relinkOk30 = ($relinkRes30.Succeeded -and $relinked30.PersonalLinked -and $relinked30.EverydayGrant -eq $Level::Ask)

        # setup mode is local only (refused remotely, session-checked, invalid exits 10)
        $remSetupMode30 = Ev $store30.Load().Config (New-Req 'setup mode' 'linked-phone' @{ mode = 'strict' } $script:now30)
        $ver30.Allowed = $false; $ver30.Reason = 'different-session'
        $deniedMode30 = $cli30.ExecuteAsync([string[]]@('setup', 'mode', 'strict')).GetAwaiter().GetResult()
        $ver30.Allowed = $true; $ver30.Reason = 'ok'
        $badMode30 = $cli30.ExecuteAsync([string[]]@('setup', 'mode', 'bogus')).GetAwaiter().GetResult()
        $localOnlyOk30 = ((Test-Decision $remSetupMode30 'Refuse' 'NotPermitted' 'setup-is-local-only') -and
            $deniedMode30.ExitCode -eq 12 -and $deniedMode30.Reason -ceq 'different-session' -and
            $badMode30.ExitCode -eq 10)

        # R34: setup mode strict (no --yes) restores stored grants; setup mode personal requires --yes
        # A stream opened in personal mode outlives several access checks there, and is dropped by the switch to strict.
        $sLive30 = Open-BridgeTlsClient $port30
        $liveBefore30 = 0; $liveAfter30 = -1
        try {
            $wLive30 = $WireReq::new(); $wLive30.Endpoint = '/v1/stream'
            $wLive30.Stream = [PQShell.Modern.RemoteBridge.RemoteStreamSubscribeRequest]::new()
            $wLive30.Stream.Auth = $AuthType::SignEnvelope((New-Req 'status' 'linked-phone' @{} $script:now30), $keyLinked30, $true, $false)
            $wLive30.Stream.Topics.Add('workers'); $wLive30.Stream.Compression = 'none'
            $null = $Framing::WriteFrameAsync($sLive30.Ssl, [Text.Json.JsonSerializer]::SerializeToUtf8Bytes($wLive30, $RemoteJsonType::Options), $Compression::None, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
            $null = Read-StreamFrame $sLive30.Ssl 1500
            Start-Sleep -Milliseconds 350
            $liveBefore30 = $hub30.GetDeviceSubscriberCount('linked-phone')
            $toStrict30 = $cli30.ExecuteAsync([string[]]@('setup', 'mode', 'strict')).GetAwaiter().GetResult()
            $waitLive30 = [Diagnostics.Stopwatch]::StartNew()
            while (($liveAfter30 = $hub30.GetDeviceSubscriberCount('linked-phone')) -gt 0 -and $waitLive30.ElapsedMilliseconds -lt 2000) { Start-Sleep -Milliseconds 25 }
        } finally {
            try { $sLive30.Ssl.Dispose() } catch { }
            try { $sLive30.Tcp.Dispose() } catch { }
        }
        $liveDropOk30 = ($liveBefore30 -eq 1 -and $liveAfter30 -eq 0)
        $cfgStrict30 = $store30.Load().Config
        $wStreamStrict30 = $WireReq::new(); $wStreamStrict30.Endpoint = '/v1/stream'
        $wStreamStrict30.Stream = [PQShell.Modern.RemoteBridge.RemoteStreamSubscribeRequest]::new()
        $wStreamStrict30.Stream.Auth = $AuthType::SignEnvelope((New-Req 'status' 'linked-phone' @{} $script:now30), $keyLinked30, $true, $false)
        $wStreamStrict30.Stream.Topics.Add('workers'); $wStreamStrict30.Stream.Compression = 'none'
        $strictStreamDenied30 = Invoke-BridgeRpc $port30 $wStreamStrict30
        $strictCmdList30 = $disp30.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'commands' 'linked-phone' @{} $script:now30), $keyLinked30))).GetAwaiter().GetResult()
        $strictCmdMap30 = @{}
        foreach ($ce30 in @(($strictCmdList30.Result.Data | ConvertFrom-Json).commands)) { $strictCmdMap30[[string]$ce30.name] = [string]$ce30.access }
        $vm30.Refresh()
        $vmModeStrict30 = $vm30.AccessMode
        $vmLinkedStrict30 = @($vm30.Devices | Where-Object { $_.DeviceId -ceq 'linked-phone' })[0]
        $statusStrict30 = $cli30.ExecuteAsync([string[]]@('setup', 'status', '--json')).GetAwaiter().GetResult().Data.GetRawText() | ConvertFrom-Json
        $stLinkedStrict30 = @($statusStrict30.devices | Where-Object { $_.deviceId -ceq 'linked-phone' })[0]
        $modeNoYes30 = $cli30.ExecuteAsync([string[]]@('setup', 'mode', 'personal')).GetAwaiter().GetResult()
        $modeAfterNoYes30 = $store30.Load().Config.AccessMode

        # R35: import cannot set accessMode or personalLinked; non-local TrySetAccessMode & TryUpdateDevice link mark refused
        $impRes30 = $store30.ImportAndSave('{"accessMode":"personal","devices":[{"deviceId":"sneaky","personalLinked":true,"readOnlyGrant":"always"}]}')
        $afterImp30 = $store30.Load().Config
        $remModeSet30 = $store30.TrySetAccessMode($AccessMode::Personal, $Origin::RemoteRequest)
        $impModeSet30 = $store30.TrySetAccessMode($AccessMode::Personal, $Origin::ImportedFile)
        $unmarked30 = New-Dev 'u-mark' 'None'
        $markedCopy30 = $unmarked30.Clone(); $markedCopy30.PersonalLinked = $true
        $markUpdRefused30 = (-not (Upd $Origin::RemoteRequest $unmarked30 $markedCopy30).Allowed -and (Upd $Origin::RemoteRequest $unmarked30 $markedCopy30).Reason -ceq 'remote-cannot-set-link-mark' -and -not (Upd $Origin::ImportedFile $unmarked30 $markedCopy30).Allowed)

        # Back to personal with --yes, then import strict refused, then revoke clears mark, then reset clears marks & closes
        $modeYes30 = $cli30.ExecuteAsync([string[]]@('setup', 'mode', 'personal', '--yes')).GetAwaiter().GetResult()
        $modeAfterYes30 = $store30.Load().Config.AccessMode
        $impStrict30 = $store30.ImportAndSave('{"accessMode":"strict"}')
        $revLinked30 = $pair30.RevokeDevice('linked-phone')
        $revLinkedRec30 = $store30.Load().Config.FindDevice('linked-phone')
        $reset30 = $store30.Reset()
        $auditText30 = [IO.File]::ReadAllText($audit30.FilePath)

        $r34Ok30 = ($toStrict30.ExitCode -eq 0 -and $cfgStrict30.AccessMode -eq $AccessMode::Strict -and
            (Test-Decision (Ev $cfgStrict30 (New-Req 'dashboard summary' 'linked-phone' @{} $script:now30)) 'Refuse' 'NotPermitted' 'no-grant') -and
            (Test-Decision (Ev $cfgStrict30 (New-Req 'ticket pin' 'legacy-phone' @{ project = 'a'; id = 'T-1' } $script:now30)) 'AskOnPc') -and
            (Test-Decision (Ev $cfgStrict30 (New-Req 'script run' 'linked-phone' @{ preset = 'p' } $script:now30)) 'Refuse' 'NotPermitted' 'no-grant') -and
            ($null -ne $strictStreamDenied30) -and (-not $strictStreamDenied30.Ok) -and $strictStreamDenied30.Reason -ceq 'no-grant' -and
            $strictCmdMap30['dashboard summary'] -ceq 'no-access' -and
            $vmModeStrict30 -eq $AccessMode::Strict -and $vmLinkedStrict30.SummaryKey -ceq 'sum-safe' -and
            $statusStrict30.mode -ceq 'strict' -and $stLinkedStrict30.personalLinked -eq $true -and
            $modeNoYes30.ExitCode -eq 10 -and $modeNoYes30.Reason -ceq 'yes-required' -and $modeAfterNoYes30 -eq $AccessMode::Strict -and
            $modeYes30.ExitCode -eq 0 -and $modeAfterYes30 -eq $AccessMode::Personal -and $auditText30.Contains('"verb":"setup mode"') -and $auditText30.Contains('"callerPid":42424'))

        $r35Ok30 = ($impRes30.Parsed -and $impRes30.RefusedAccessMode -and $impRes30.RefusedLinkMarks -and $impRes30.RefusedGrants -and
            $afterImp30.AccessMode -eq $AccessMode::Strict -and $null -eq $afterImp30.FindDevice('sneaky') -and
            (-not $remModeSet30.Applied) -and $remModeSet30.Reason -ceq 'mode-is-local-only' -and
            (-not $impModeSet30.Applied) -and $impModeSet30.Reason -ceq 'mode-is-local-only' -and
            $markUpdRefused30 -and
            $impStrict30.RefusedAccessMode -and
            $revLinked30 -and $revLinkedRec30.Revoked -and (-not $revLinkedRec30.PersonalLinked) -and
            (-not $reset30.Enabled) -and $reset30.ListenPort -eq 0 -and $reset30.Devices.Count -eq 0 -and $reset30.AccessMode -eq $AccessMode::Personal)

        $c30 = [ordered]@{ defaults = $defaultsOk30; legacyLoad = $legacyLoadOk30; r32 = $r32Ok30; r33 = $r33Ok30; relink = $relinkOk30; localOnly = $localOnlyOk30; r34 = $r34Ok30; r34LiveStream = $liveDropOk30; r35 = $r35Ok30 }
        $bad30 = @($c30.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
        if ($bad30.Count -gt 0) {
            "  case30 failed: $($bad30 -join ', ')"
            "  case30 detail: fSubLinked=$fSubLinkedType30 st30=$($st30.Started)/$($st30.Reason) pair=$($pairRes30.Succeeded)/$($pairRes30.Reason) allRem=$allRemoteAllow30 cmdAllAlways=$cmdAllAlways30 skNoDc=$($skNoDc30.Result.Outcome)/$($skNoDc30.Result.Reason) skDcOk=$($skDcOk30.Result.Outcome)/$($skDcOk30.Result.Reason) vmSum=$($vmLinked30.SummaryKey)/$($vmLinked30.SummaryLabel) audit=$(($audit30.ReadRecent(10) | ForEach-Object { ""$($_.DeviceId):$($_.Verb):$($_.Outcome):$($_.Reason)"" }) -join ' | ')"
        }
        Assert-Case 'CANONR-1137: personal access mode rules (R32 linked no-grant, R33 old unchanged, R34 strict restores, R35 import/reset, local-only setup mode)' ($bad30.Count -eq 0)
    } finally {
        $srv30.Dispose()
        $vm30.Dispose()
        $cq30.Dispose()
        $keyLinked30.Dispose()
        $keyOld30.Dispose()
    }

    # ---- 31 CANONR-1138: ExternalControlViewModel one-act link, cert SAN rotation & live pair, Cancel rollback, unmarked rows, mode switch & Remove ----
    $r31a = New-Root 'case31a'
    $r31b = New-Root 'case31b'
    $r31c = New-Root 'case31c'
    $r31d = New-Root 'case31d'
    $r31e = New-Root 'case31e'
    $lanProv31 = [Func[string]] { '192.168.1.55' }

    # 31a: port closed before link + pre-existing cert created with empty LAN rotates and still pairs over live TLS
    $store31a = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r31a)
    $certMgr31a = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::new($r31a)
    $preCert31a = $certMgr31a.EnsureCertificate('', '')
    $oldFp31a = $preCert31a.CertSha256Fingerprint
    $preCert31a.Dispose()
    $pair31a = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store31a)
    $audit31a = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r31a)
    $ring31a = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r31a)
    $hub31a = [PQShell.Modern.RemoteBridge.RemoteStreamHub]::new()
    $cq31a = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new(4, [TimeSpan]::FromSeconds(10), $null, $pair31a)
    $srvOpts31a = [PQShell.Modern.RemoteBridge.RemoteBridgeServerOptions]::new()
    $srvOpts31a.AllowEphemeralPortForTesting = $true; $srvOpts31a.OverrideBindPort = 0; $srvOpts31a.HeartbeatInterval = [TimeSpan]::FromSeconds(10)
    $srv31a = [PQShell.Modern.RemoteBridge.RemoteBridgeServer]::new($store31a, $certMgr31a, $pair31a, $hub31a, $audit31a, $ring31a, $null, $null, $srvOpts31a)
    $rtAdapter31a = [PQShell.Modern.RemoteBridge.RemoteBridgeServerRuntimeAdapter]::new($srv31a, $hub31a)
    $vm31a = [PQShell.Modern.RemoteBridge.ExternalControlViewModel]::new($store31a, $certMgr31a, $pair31a, $cq31a, $audit31a, $null, $rtAdapter31a, $null, $lanProv31)
    $key31a = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        $portClosedBefore31 = ($vm31a.AccessMode -eq $AccessMode::Personal -and $vm31a.IsPersonalMode -and
            (-not $vm31a.ShowStrictGrantControls) -and (-not $vm31a.IsListeningEnabled) -and
            $vm31a.ListenPort -eq 0 -and $vm31a.BindAddress -ceq '127.0.0.1' -and $vm31a.LanAddress -ceq '' -and
            $null -eq $vm31a.ActivePairing -and (-not $srv31a.IsListening) -and $srv31a.BoundPort -eq 0)

        $linkRes31a = $vm31a.StartOneActLink()
        $pv31a = $vm31a.ActivePairing
        $parsedUri31a = $null
        $uriParsedOk31a = ($null -ne $pv31a) -and [PQShell.Modern.RemoteBridge.RemotePairingService]::TryParsePairingUri($pv31a.PairingUri, [ref]$parsedUri31a)
        $reloadedCert31a = $certMgr31a.TryLoadCertificate()
        $hasLanSan31a = ($null -ne $reloadedCert31a) -and ($reloadedCert31a.IpAddresses -contains '192.168.1.55')
        if ($null -ne $reloadedCert31a) { $reloadedCert31a.Dispose() }

        $optInOk31a = ($null -ne $pv31a) -and ($pv31a.OptInNotice -match 'port') -and ($pv31a.OptInNotice -match 'open the files') -and ($pv31a.OptInNotice -match 'control it')
        $wPair31a = $WireReq::new(); $wPair31a.Endpoint = '/v1/pair'
        $wPair31a.Pair = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
        $wPair31a.Pair.Token = if ($null -ne $pv31a) { $pv31a.Token } else { '' }
        $wPair31a.Pair.DeviceId = 'phone-oneact'
        $wPair31a.Pair.DeviceName = 'Pixel OneAct'
        $wPair31a.Pair.PublicKeySpkiBase64 = [Convert]::ToBase64String($key31a.ExportSubjectPublicKeyInfo())
        $script:lastServerCertFp = ''
        $pairRpc31a = Invoke-BridgeRpc $srv31a.BoundPort $wPair31a
        $enrolledRec31a = $store31a.Load().Config.FindDevice('phone-oneact')
        $preCertStillPairs31 = ($linkRes31a.Succeeded -and $vm31a.ListenPort -eq 47831 -and
            $vm31a.BindAddress -ceq '0.0.0.0' -and $vm31a.LanAddress -ceq '192.168.1.55' -and
            $vm31a.IsListeningEnabled -and $srv31a.IsListening -and $null -ne $pv31a -and $null -ne $pv31a.QrMatrix -and
            $optInOk31a -and $vm31a.CertSha256Fingerprint -cne $oldFp31a -and $hasLanSan31a -and
            $uriParsedOk31a -and $parsedUri31a.CertSha256Fingerprint -ceq $srv31a.CertSha256Fingerprint -and
            $script:lastServerCertFp -ceq $parsedUri31a.CertSha256Fingerprint -and
            $null -ne $pairRpc31a -and $pairRpc31a.Ok -and $null -ne $enrolledRec31a -and $enrolledRec31a.PersonalLinked)
    } finally {
        $srv31a.Dispose(); $vm31a.Dispose(); $cq31a.Dispose(); $key31a.Dispose()
    }

    # 31b: Cancel before a phone links returns listening to OFF when it was OFF
    $store31b = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r31b)
    $certMgr31b = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::new($r31b)
    $pair31b = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store31b)
    $audit31b = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r31b)
    $rt31b = [PQShell.Modern.RemoteBridge.Tests.FakeExternalControlRuntime]::new()
    $vm31b = [PQShell.Modern.RemoteBridge.ExternalControlViewModel]::new($store31b, $certMgr31b, $pair31b, $null, $audit31b, $null, $rt31b, $null, $lanProv31)
    try {
        $startCallsZero31b = ($rt31b.StartCalls -eq 0 -and -not $vm31b.IsListeningEnabled)
        $l31b = $vm31b.StartOneActLink()
        $on31b = $l31b.Succeeded -and $vm31b.IsListeningEnabled -and $rt31b.IsListening -and $null -ne $vm31b.ActivePairing
        $vm31b.CancelPairing()
        $cancelRollbackOff31 = ($startCallsZero31b -and $on31b -and (-not $vm31b.IsListeningEnabled) -and (-not $rt31b.IsListening) -and $null -eq $vm31b.ActivePairing -and $vm31b.Devices.Count -eq 0)
    } finally {
        $vm31b.Dispose()
    }

    # 31c: Cancel before pairing preserves prior ON state
    $store31c = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r31c)
    $certMgr31c = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::new($r31c)
    $pair31c = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store31c)
    $rt31c = [PQShell.Modern.RemoteBridge.Tests.FakeExternalControlRuntime]::new()
    $vm31c = [PQShell.Modern.RemoteBridge.ExternalControlViewModel]::new($store31c, $certMgr31c, $pair31c, $null, $null, $null, $rt31c, $null, $lanProv31)
    try {
        $null = $vm31c.SetListenPort(47831)
        $null = $vm31c.SetListeningEnabled($true)
        $l31c = $vm31c.StartOneActLink()
        $vm31c.CancelPairing()
        $cancelKeepsPriorOn31 = ($l31c.Succeeded -and $null -eq $vm31c.ActivePairing -and $vm31c.IsListeningEnabled -and $rt31c.IsListening)
    } finally {
        $vm31c.Dispose()
    }

    # 31d: Cancel after a phone links keeps listening ON; Remove clears mark & raises event
    $store31d = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r31d)
    $certMgr31d = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::new($r31d)
    $pair31d = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store31d)
    $audit31d = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r31d)
    $rt31d = [PQShell.Modern.RemoteBridge.Tests.FakeExternalControlRuntime]::new()
    $vm31d = [PQShell.Modern.RemoteBridge.ExternalControlViewModel]::new($store31d, $certMgr31d, $pair31d, $null, $audit31d, $null, $rt31d, $null, $lanProv31)
    $key31d = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    $key31dOld = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        $l31d = $vm31d.StartOneActLink()
        $er31d = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
        $er31d.Token = $vm31d.ActivePairing.Token; $er31d.DeviceId = 'phone-linked'; $er31d.DeviceName = 'Pixel Linked'
        $er31d.PublicKeySpkiBase64 = [Convert]::ToBase64String($key31d.ExportSubjectPublicKeyInfo())
        $null = $pair31d.CompletePairing($er31d)
        $vm31d.Refresh()
        $vm31d.CancelPairing()
        $cancelAfterLinkStaysOn31 = ($l31d.Succeeded -and $vm31d.IsListeningEnabled -and $rt31d.IsListening -and $vm31d.Devices.Count -eq 1)

        # Enroll unmarked phone while in Strict mode with EverydayGrant = Ask
        $toStrict31d = $vm31d.SetAccessMode($AccessMode::Strict)
        $showStrict31d = $vm31d.ShowStrictGrantControls -and (-not $vm31d.IsPersonalMode)
        $psOld31d = $pair31d.StartPairingSession('', '192.168.1.55', 47831, $vm31d.CertSha256Fingerprint, $vm31d.SpkiSha256Fingerprint)
        $erOld31d = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
        $erOld31d.Token = $psOld31d.Token; $erOld31d.DeviceId = 'phone-old'; $erOld31d.DeviceName = 'Old Phone'
        $erOld31d.PublicKeySpkiBase64 = [Convert]::ToBase64String($key31dOld.ExportSubjectPublicKeyInfo())
        $null = $pair31d.CompletePairing($erOld31d)
        $oldRec31d = $store31d.Load().Config.FindDevice('phone-old').Clone()
        $oldRec31d.EverydayGrant = $Level::Ask
        $null = $store31d.TryUpdateDevice($Origin::LocalPerson, $oldRec31d)

        # Switch back to Personal: linked phone has no table rows/hint; unmarked keeps hint + table rows
        $toPers31d = $vm31d.SetAccessMode($AccessMode::Personal)
        $linkedSum31d = @($vm31d.Devices | Where-Object { $_.DeviceId -ceq 'phone-linked' })[0]
        $oldSum31d = @($vm31d.Devices | Where-Object { $_.DeviceId -ceq 'phone-old' })[0]
        $oldGroups31d = $vm31d.GetVerbGroupsForDevice('phone-old')
        $oldWrites31d = @($oldGroups31d | Where-Object { $_.RiskClass -ceq 'writes-user-data' })[0]
        $setOldVerb31d = $vm31d.SetVerbGrantForDevice('phone-old', 'ticket pin', $Level::None)
        $oldAfterSet31d = $store31d.Load().Config.FindDevice('phone-old')
        $unmarkedAndModeSwitch31 = ($toStrict31d.Succeeded -and $showStrict31d -and $toPers31d.Succeeded -and
            $vm31d.IsPersonalMode -and (-not $vm31d.ShowStrictGrantControls) -and
            $linkedSum31d.LinkHint -ceq '' -and (-not $linkedSum31d.HasTableRows) -and
            $oldSum31d.LinkHint -ceq 'Link again to use it without questions' -and $oldSum31d.HasTableRows -and
            $oldWrites31d.SelectedColumnId -ceq 'ask' -and $setOldVerb31d.Applied -and
            $oldAfterSet31d.VerbGrants['ticket pin'] -eq $Level::None)

        # RemoveDevice revokes, clears mark, drops from Devices, raises DeviceRevoked, writes audit
        $script:revCount31d = 0
        $revHandler31d = [EventHandler[PQShell.Modern.RemoteBridge.RemoteDeviceRevokedEventArgs]] { $script:revCount31d++ }
        $pair31d.add_DeviceRevoked($revHandler31d)
        $rmRes31d = $vm31d.RemoveDevice('phone-linked')
        $pair31d.remove_DeviceRevoked($revHandler31d)
        $rmRec31d = $store31d.Load().Config.FindDevice('phone-linked')
        $auditText31d = [IO.File]::ReadAllText($audit31d.FilePath)
        $removeDevice31 = ($rmRes31d.Succeeded -and $rmRes31d.Message.StartsWith('Removed ') -and
            $null -eq ($vm31d.Devices | Where-Object { $_.DeviceId -ceq 'phone-linked' }) -and
            $rmRec31d.Revoked -and (-not $rmRec31d.PersonalLinked) -and $script:revCount31d -eq 1 -and
            $auditText31d.Contains('"device-revoked"'))
    } finally {
        $vm31d.Dispose(); $key31d.Dispose(); $key31dOld.Dispose()
    }

    # 31e: preserves custom network settings; restarts stale loopback runtime with old cert
    $store31e = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r31e)
    $certMgr31e = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::new($r31e)
    $pair31e = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store31e)
    $rt31e = [PQShell.Modern.RemoteBridge.Tests.FakeExternalControlRuntime]::new()
    $vm31e = [PQShell.Modern.RemoteBridge.ExternalControlViewModel]::new($store31e, $certMgr31e, $pair31e, $null, $null, $null, $rt31e, $null, $lanProv31)
    try {
        # First start listening on loopback with empty LAN and old cert
        $null = $vm31e.SetListenPort(47831)
        $oldCert31e = $certMgr31e.EnsureCertificate('', '')
        $rt31e.CertSha256Fingerprint = $oldCert31e.CertSha256Fingerprint
        $rt31e.SpkiSha256Fingerprint = $oldCert31e.SpkiSha256Fingerprint
        $oldFp31e = $oldCert31e.CertSha256Fingerprint
        $oldCert31e.Dispose()
        $null = $vm31e.SetListeningEnabled($true)
        $staleRes31e = $vm31e.StartOneActLink()
        $newCert31e = $certMgr31e.TryLoadCertificate()
        $newFp31e = if ($null -ne $newCert31e) { $newCert31e.CertSha256Fingerprint } else { '' }
        $newHasLan31e = ($null -ne $newCert31e) -and ($newCert31e.IpAddresses -contains '192.168.1.55')
        if ($null -ne $newCert31e) { $newCert31e.Dispose() }
        $restartedOk31e = ($staleRes31e.Succeeded -and $vm31e.BindAddress -ceq '0.0.0.0' -and $vm31e.LanAddress -ceq '192.168.1.55' -and
            $rt31e.StopCalls -ge 1 -and $rt31e.StartCalls -ge 2 -and $newFp31e -cne '' -and $newFp31e -cne $oldFp31e -and $newHasLan31e)

        # Custom port/bind/LAN stay untouched
        $vm31e.CancelPairing()
        $null = $vm31e.SetListenPort(51234)
        $null = $vm31e.SetNetworkAddresses('192.168.1.10', '', '192.168.1.10')
        $customRes31e = $vm31e.StartOneActLink()
        $preservesCustomNetAndRestartsStale31 = ($restartedOk31e -and $customRes31e.Succeeded -and
            $vm31e.ListenPort -eq 51234 -and $vm31e.BindAddress -ceq '192.168.1.10' -and $vm31e.LanAddress -ceq '192.168.1.10')
    } finally {
        $vm31e.Dispose()
    }

    # 31f: CANONR-1263 - a program-filled LAN address follows this PC at the next link; a typed one stays
    $r31f = New-Root 'case31f'
    $store31f = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r31f)
    $certMgr31f = [PQShell.Modern.RemoteBridge.RemoteTlsCertificateManager]::new($r31f)
    $pair31f = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store31f)
    $rt31f = [PQShell.Modern.RemoteBridge.Tests.FakeExternalControlRuntime]::new()
    $script:lan31f = '192.168.1.55'
    $vm31f = [PQShell.Modern.RemoteBridge.ExternalControlViewModel]::new($store31f, $certMgr31f, $pair31f, $null, $null, $null, $rt31f, $null, [Func[string]] { $script:lan31f })
    try {
        $first31f = $vm31f.StartOneActLink()
        $vm31f.CancelPairing()
        $script:lan31f = '192.168.1.77'
        $second31f = $vm31f.StartOneActLink()
        $parsed31f = $null
        $parsedOk31f = [PQShell.Modern.RemoteBridge.RemotePairingService]::TryParsePairingUri($vm31f.ActivePairing.PairingUri, [ref]$parsed31f)
        $cert31f = $certMgr31f.TryLoadCertificate()
        $newSan31f = ($null -ne $cert31f) -and ($cert31f.IpAddresses -contains '192.168.1.77')
        if ($null -ne $cert31f) { $cert31f.Dispose() }
        $vm31f.CancelPairing()
        $null = $vm31f.SetNetworkAddresses('0.0.0.0', '', '10.0.0.9')
        $typed31f = $vm31f.StartOneActLink()
        $refreshesDetectedLan31 = ($first31f.Succeeded -and $second31f.Succeeded -and $parsedOk31f -and
            $parsed31f.LanAddress -ceq '192.168.1.77' -and $newSan31f -and $typed31f.Succeeded -and $vm31f.LanAddress -ceq '10.0.0.9')
    } finally {
        $vm31f.Dispose()
    }

    $helpText31 = [IO.File]::ReadAllText((Join-Path $modernRoot 'Help\PqContextHelpTopics.cs'))
    $helpCopy31 = ($helpText31.Contains('My devices') -and $helpText31.Contains('Add device') -and
        $helpText31.Contains('Personal') -and $helpText31.Contains('Strict') -and
        $helpText31.Contains('Remove') -and $helpText31.Contains('Link again to use it without questions') -and
        $helpText31 -notmatch '(?i)\bparanoid\b' -and (-not $helpText31.Contains('...')) -and
        ($helpText31 -notmatch '[\u2013\u2014]'))

    $c31 = [ordered]@{
        portClosedBefore = $portClosedBefore31
        preCertStillPairs = $preCertStillPairs31
        cancelRollbackOff = $cancelRollbackOff31
        cancelKeepsPriorOn = $cancelKeepsPriorOn31
        cancelAfterLinkStaysOn = $cancelAfterLinkStaysOn31
        preservesCustomNetAndRestartsStale = $preservesCustomNetAndRestartsStale31
        unmarkedAndModeSwitch = $unmarkedAndModeSwitch31
        removeDevice = $removeDevice31
        helpCopy = $helpCopy31
        refreshesDetectedLan = $refreshesDetectedLan31
    }
    $bad31 = @($c31.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
    if ($bad31.Count -gt 0) { "  case31 failed: $($bad31 -join ', ')" }
    Assert-Case 'CANONR-1138: ExternalControlViewModel one-act link, port closed before link, cert SAN rotation & live pair, Cancel rollback, unmarked rows, mode switch, Remove & help copy' ($bad31.Count -eq 0)

    # ---- 32 CANONR-1164: queue list held/catalog merge, provider-limit release, worker after-pass pause, resume clearing STOP, OnPortfolioMutatedAsync ----
    $r32 = Join-Path $scratch 'case32'
    $repo32 = Join-Path $r32 'repos\alpha'
    $plan32 = Join-Path $repo32 'PLAN'
    $null = [IO.Directory]::CreateDirectory($plan32)
    $null = [IO.Directory]::CreateDirectory((Join-Path $r32 'holds'))
    $null = [IO.Directory]::CreateDirectory((Join-Path $r32 'runs'))
    [IO.File]::WriteAllText((Join-Path $plan32 'RELEASE_QUEUE.md'), "# Release Queue`ncurrent-next-release: 4`n`n1`nALPHA-0001  2026-12-26  Approved`nALPHA-0002  2026-12-26  BlockByOtherTask`n2`nALPHA-0003  2026-12-26  Draft`n", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $plan32 'spec-catalog.jsonl'), (@(
        '{"id":"ALPHA-0001","name":"one","title":"First alpha ticket","status":"Approved","priority":10,"package":"1","complexity":"25 - small"}',
        '{"id":"ALPHA-0002","name":"two","title":"Blocked alpha ticket","status":"BlockByOtherTask","priority":20,"package":"1","statusNote":"Blocker: ALPHA-0001"}',
        '{"id":"ALPHA-0003","name":"three","title":"Package two ticket","status":"Draft","priority":30,"package":"2"}'
    ) -join "`n") + "`n", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $r32 'holds\codex.json'), '{"until":"2030-01-01T00:00:00Z","resetSource":"log"}', [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $r32 'runs\limit-hold.codex.json'), '{"until":"2030-01-01T00:00:00Z"}', [Text.UTF8Encoding]::new($false))
    $fpdsText32 = [IO.File]::ReadAllText((Join-Path $modernRoot 'Data\FilePortfolioDataService.cs'))
    $pZai32 = [PQShell.Modern.Data.PortfolioProviderItem]@{ ProviderId = 'zai'; Agent = 'zai'; MaxParallel = 0 }
    $limItems32 = [PQShell.Modern.RemoteBridge.RemoteProviderLimitProjector]::Build([PQShell.Modern.Data.PortfolioProviderItem[]]@($pZai32))
    $maxParZeroOff32 = ($fpdsText32.Contains('MaxParallel = maxParallel >= 0 ? maxParallel : 1') -and $limItems32.Count -eq 1 -and $limItems32[0].Status -ceq 'off')

    $store32 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r32)
    $store32.Save((New-OnConfig @()))
    $ring32 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r32)
    $audit32 = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r32)
    $cq32 = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new()
    $pair32 = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store32)
    $fakeData32 = [PQShell.Modern.RemoteBridge.Tests.FakePortfolioDataService]::new()
    $fakeData32.PortfolioRoot = $r32
    $repoRec32 = [PQShell.Modern.Data.PortfolioRepoItem]::new()
    $repoRec32.Key = 'alpha'; $repoRec32.Path = $repo32; $repoRec32.Enabled = $true; $repoRec32.RunnableRows = 2
    $fakeData32.Snapshot.Repositories = [PQShell.Modern.Data.PortfolioRepoItem[]]@($repoRec32)
    $heldRow32 = [PQShell.Modern.Data.PortfolioQueueRow]::new()
    $heldRow32.Repo = 'alpha'; $heldRow32.Id = 'ALPHA-0001'; $heldRow32.Status = 'Approved'; $heldRow32.Package = 1; $heldRow32.IsHeld = $true; $heldRow32.IsPinned = $true
    $fakeData32.Snapshot.Queue.Held.Add($heldRow32)
    $fakeData32.Snapshot.StopState.GlobalStopPresent = $true
    $script:mutatedCount32 = 0
    $dispOpts32 = [PQShell.Modern.RemoteBridge.RemoteDispatchOptions]::new()
    $dispOpts32.PortfolioRoot = $r32
    $dispOpts32.OnPortfolioMutatedAsync = [Func[Threading.CancellationToken, Threading.Tasks.Task]] {
        param($ct)
        $script:mutatedCount32++
        return [Threading.Tasks.Task]::CompletedTask
    }
    $disp32 = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store32, $ring32, $audit32, $cq32, $fakeData32, $null, $null, $null, $dispOpts32)
    $key32 = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        $sess32 = $pair32.StartPairingSession('localhost', '127.0.0.1', 47831, ('c' * 64), ('d' * 64))
        $er32 = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
        $er32.Token = $sess32.Token; $er32.DeviceId = 'ctl-32'; $er32.DeviceName = 'Phone 32'; $er32.PublicKeySpkiBase64 = [Convert]::ToBase64String($key32.ExportSubjectPublicKeyInfo())
        $null = $pair32.CompletePairing($er32)
        $d32 = $store32.Load().Config.FindDevice('ctl-32').Clone()
        $d32.ReadOnlyGrant = $Level::Always; $d32.EverydayGrant = $Level::Always; $d32.HighRiskGrant = $Level::Always
        $null = $store32.TryUpdateDevice($Origin::LocalPerson, $d32)

        $qRes32 = $disp32.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'queue list' 'ctl-32' @{ project = 'alpha' }), $key32)), $true).GetAwaiter().GetResult().Result
        $qJson32 = $qRes32.Data | ConvertFrom-Json
        $r1_32 = @($qJson32.rows | Where-Object { $_.id -ceq 'ALPHA-0001' }) | Select-Object -First 1
        $r2_32 = @($qJson32.rows | Where-Object { $_.id -ceq 'ALPHA-0002' }) | Select-Object -First 1
        $r3_32 = @($qJson32.rows | Where-Object { $_.id -ceq 'ALPHA-0003' }) | Select-Object -First 1

        $dashRes32 = $disp32.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'dashboard summary' 'ctl-32'), $key32)), $true).GetAwaiter().GetResult().Result
        $dashJson32 = $dashRes32.Data | ConvertFrom-Json
        $projAlpha32 = @($dashJson32.projects | Where-Object { $_.key -ceq 'alpha' }) | Select-Object -First 1

        $clrRes32 = $disp32.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'ticket release' 'ctl-32' @{ target = 'provider:codex:codex'; scope = 'provider-limit'; provider = 'codex'; pool = 'codex' }), $key32)), $true).GetAwaiter().GetResult().Result
        $badClrRes32 = $disp32.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'ticket release' 'ctl-32' @{ target = 'provider:../bad:x'; scope = 'provider-limit'; provider = '../bad'; pool = 'x' }), $key32)), $true).GetAwaiter().GetResult().Result

        $pauseWorker32 = $disp32.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'queue pause' 'ctl-32' @{ worker = '1'; mode = 'after-pass' }), $key32)), $true).GetAwaiter().GetResult().Result
        $resume32 = $disp32.DispatchSignedRemoteAsync(([PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope((New-Req 'queue resume' 'ctl-32'), $key32)), $true).GetAwaiter().GetResult().Result

        $c32 = [ordered]@{
            queueOk       = ($qRes32.Outcome.ToString() -ceq 'Done' -and [int]$qJson32.currentRelease -eq 4 -and [int]$qJson32.count -eq 3)
            heldMerged    = ($null -ne $r1_32 -and [bool]$r1_32.isHeld -and [bool]$r1_32.isPinned -and (-not [bool]$r1_32.isRunnable) -and $r1_32.title -ceq 'First alpha ticket' -and [int]$r1_32.complexity -eq 25)
            waitingMerged = ($null -ne $r2_32 -and $r2_32.status -ceq 'BlockByOtherTask' -and $r2_32.blockerSummary -ceq 'Blocker: ALPHA-0001')
            pkg2Merged    = ($null -ne $r3_32 -and $r3_32.package -ceq 'Package 2' -and [bool]$r3_32.isRunnable)
            dashMeta      = ($dashRes32.Outcome.ToString() -ceq 'Done' -and $null -ne $projAlpha32 -and [int]$projAlpha32.currentRelease -eq 4 -and [int]$projAlpha32.blockedCount -ge 1)
            limitCleared  = ($clrRes32.Outcome.ToString() -ceq 'Done' -and (-not (Test-Path (Join-Path $r32 'holds\codex.json'))) -and (-not (Test-Path (Join-Path $r32 'runs\limit-hold.codex.json'))))
            limitBadArg   = ($badClrRes32.Outcome.ToString() -ceq 'BadArgument')
            workerPause   = ($pauseWorker32.Outcome.ToString() -ceq 'Done' -and ($fakeData32.Calls -contains 'stop:pass:worker:1') -and (-not ($fakeData32.Calls -contains 'pause')))
            resumeStop    = ($resume32.Outcome.ToString() -ceq 'Done' -and ($fakeData32.Calls -contains 'resume') -and ($fakeData32.Calls -contains 'cancel-stop') -and (-not $fakeData32.Snapshot.StopState.GlobalStopPresent))
            mutatedHook   = ($script:mutatedCount32 -ge 3)
            maxParZeroOff = $maxParZeroOff32
        }
        $bad32 = @($c32.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
        if ($bad32.Count -gt 0) { "  case32 failed: $($bad32 -join ', ')" }
        Assert-Case 'CANONR-1164: queue list held/catalog merge, dashboard currentRelease, provider-limit clear, worker after-pass pause, resume clearing STOP & mutation callback' ($bad32.Count -eq 0)
    } finally {
        $cq32.Dispose(); $key32.Dispose()
    }

    # ---- 33 CANONR-1237: RemoteBridgeRuntime default BuildTracker & dashboard summary Android eligibility ----
    $r33 = New-Root 'case33'
    $repoAnd33 = Join-Path $r33 'repo-and'; $null = New-Item -ItemType Directory -Path $repoAnd33 -Force
    [IO.File]::WriteAllText((Join-Path $repoAnd33 '.sza-canon.json'), '{"role":"product","overlay":["A"]}')
    $repoWin33 = Join-Path $r33 'repo-win'; $null = New-Item -ItemType Directory -Path $repoWin33 -Force
    [IO.File]::WriteAllText((Join-Path $repoWin33 '.sza-canon.json'), '{"role":"product","overlay":["W"]}')
    $repoHome33 = Join-Path $r33 'repo-home'; $null = New-Item -ItemType Directory -Path $repoHome33 -Force
    [IO.File]::WriteAllText((Join-Path $repoHome33 '.sza-canon.json'), '{"role":"canon-home"}')
    $fakeData33 = [PQShell.Modern.RemoteBridge.Tests.FakePortfolioDataService]::new()
    $fakeData33.PortfolioRoot = $r33
    $riA = [PQShell.Modern.Data.PortfolioRepoItem]::new(); $riA.Key = 'mob'; $riA.Path = $repoAnd33; $riA.Enabled = $true
    $riW = [PQShell.Modern.Data.PortfolioRepoItem]::new(); $riW.Key = 'win'; $riW.Path = $repoWin33; $riW.Enabled = $true
    $riH = [PQShell.Modern.Data.PortfolioRepoItem]::new(); $riH.Key = 'home'; $riH.Path = $repoHome33; $riH.Enabled = $true
    $fakeData33.Snapshot.Repositories = [PQShell.Modern.Data.PortfolioRepoItem[]]@($riA, $riW, $riH)
    $rtOpts33 = [PQShell.Modern.RemoteBridge.RemoteBridgeRuntimeOptions]::new()
    $rtOpts33.PortfolioRoot = $r33
    $hooks33 = [PQShell.Modern.RemoteBridge.Tests.FakeHighRiskHooks]::new()
    $rt33 = [PQShell.Modern.RemoteBridge.RemoteBridgeRuntime]::new($fakeData33, $null, $hooks33, $rtOpts33)
    $sub33 = $rt33.StreamHub.Subscribe('dev-33', [string[]]@('builds'))
    try {
        $d33 = [Collections.Generic.Dictionary[string,string]]::new()
        $d33['project'] = 'mob'
        $br33 = $rt33.Dispatcher.DispatchLocalAsync('build run', $d33, 1234).GetAwaiter().GetResult()
        $brJson33 = $br33.Data | ConvertFrom-Json
        $bid33 = [string]$brJson33.buildId
        $f33 = $null; $sawQueued33 = $false
        while ($sub33.Reader.TryRead([ref]$f33)) {
            if ($f33.Type -ceq 'event' -and $null -ne $f33.Event -and $f33.Event.Topic -ceq 'builds' -and $f33.Event.EventType -ceq 'build.queued' -and $f33.Event.DataJson.Contains($bid33)) {
                $sawQueued33 = $true
            }
        }

        $dash33 = $rt33.Dispatcher.DispatchLocalAsync('dashboard summary', ([Collections.Generic.Dictionary[string,string]]::new()), 1234).GetAwaiter().GetResult()
        $dashObj33 = $dash33.Data | ConvertFrom-Json
        $pMob = @($dashObj33.projects | Where-Object { $_.key -ceq 'mob' }) | Select-Object -First 1
        $pWin = @($dashObj33.projects | Where-Object { $_.key -ceq 'win' }) | Select-Object -First 1
        $pHome = @($dashObj33.projects | Where-Object { $_.key -ceq 'home' }) | Select-Object -First 1

        Assert-Case 'CANONR-1237: RemoteBridgeRuntime wires BuildTracker by default & dashboard summary emits Android eligibility' (
            $br33.Outcome.ToString() -ceq 'Done' -and $bid33.Length -eq 16 -and $brJson33.buildStage -ceq 'queued' -and $sawQueued33 -and
            $null -ne $pMob -and [string]$pMob.platformOverlay -ceq 'android' -and [bool]$pMob.supportsAndroidBuild -and
            $null -ne $pWin -and [string]$pWin.platformOverlay -ceq 'windows-desktop' -and (-not [bool]$pWin.supportsAndroidBuild) -and
            $null -ne $pHome -and [string]$pHome.platformOverlay -ceq 'canon-home' -and (-not [bool]$pHome.supportsAndroidBuild)
        )
    } finally {
        $sub33.Dispose()
        $rt33.Dispose()
    }

    # ---- 34 CANONR-1350: queue list paging, filtering, authoritative counts, legacy trimming, invalid args ----
    $r34 = New-Root 'case34'
    $repo34 = Join-Path $r34 'repos\alpha'
    $plan34 = Join-Path $repo34 'PLAN'
    $null = [IO.Directory]::CreateDirectory($plan34)
    [IO.File]::WriteAllText((Join-Path $plan34 'RELEASE_QUEUE.md'), "# Release Queue`ncurrent-next-release: 9`n", [Text.UTF8Encoding]::new($false))
    $catSb34 = [Text.StringBuilder]::new(320000)
    $expectedIds34 = [Collections.Generic.List[string]]::new(1600)
    $expectedPkg4Count34 = 0
    for ($i = 1; $i -le 1600; $i++) {
        $id34 = 'ALPHA-{0:D4}' -f $i
        $expectedIds34.Add($id34)
        $pkgNum34 = (($i - 1) % 4) + 1
        if ($i -le 1200) {
            $status34 = if ($i % 2 -eq 0) { 'Approved' } else { 'Draft' }
            $note34 = ''
            if ($pkgNum34 -eq 4) { $expectedPkg4Count34++ }
        }
        elseif ($i -le 1400) {
            $status34 = 'BlockByOtherTask'
            $marker34 = if ($i -in 1205, 1305) { ' obsidian-blk' } else { '' }
            $note34 = "Blocker: ALPHA-0001 waiting on extended dependency chain description$marker34 exceeding sixty characters"
            if ($pkgNum34 -eq 4) { $expectedPkg4Count34++ }
        }
        else {
            $status34 = if ($i % 2 -eq 0) { 'Implemented' } else { 'Verified' }
            $note34 = ''
            if ($pkgNum34 -eq 4) { $expectedPkg4Count34++ }
        }
        $qTag34 = if ($i -in 15, 1215) { ' quasar-needle' } else { '' }
        $title34 = "Extended ticket title number $i$qTag34 describing queue paging behavior beyond seventy characters safely"
        $line34 = if ($note34) {
            '{"id":"' + $id34 + '","title":"' + $title34 + '","status":"' + $status34 + '","priority":' + ($i % 90) + ',"package":"' + $pkgNum34 + '","statusNote":"' + $note34 + '"}'
        } else {
            '{"id":"' + $id34 + '","title":"' + $title34 + '","status":"' + $status34 + '","priority":' + ($i % 90) + ',"package":"' + $pkgNum34 + '"}'
        }
        [void]$catSb34.Append($line34).Append("`n")
    }
    [IO.File]::WriteAllText((Join-Path $plan34 'spec-catalog.jsonl'), $catSb34.ToString(), [Text.UTF8Encoding]::new($false))

    $store34 = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($r34)
    $store34.Save((New-OnConfig @()))
    $ring34 = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($r34)
    $audit34 = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($r34)
    $cq34 = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new()
    $fakeData34 = [PQShell.Modern.RemoteBridge.Tests.FakePortfolioDataService]::new()
    $fakeData34.PortfolioRoot = $r34
    $repoRec34 = [PQShell.Modern.Data.PortfolioRepoItem]::new()
    $repoRec34.Key = 'alpha'; $repoRec34.Path = $repo34; $repoRec34.Enabled = $true
    $fakeData34.Snapshot.Repositories = [PQShell.Modern.Data.PortfolioRepoItem[]]@($repoRec34)
    for ($h = 1; $h -le 100; $h++) {
        $hr34 = [PQShell.Modern.Data.PortfolioQueueRow]::new()
        $hr34.Repo = 'alpha'; $hr34.Id = ('ALPHA-{0:D4}' -f $h); $hr34.Status = if ($h % 2 -eq 0) { 'Approved' } else { 'Draft' }; $hr34.Package = (($h - 1) % 4) + 1; $hr34.IsHeld = $true
        $fakeData34.Snapshot.Queue.Held.Add($hr34)
    }
    $dispOpts34 = [PQShell.Modern.RemoteBridge.RemoteDispatchOptions]::new()
    $dispOpts34.PortfolioRoot = $r34
    $disp34 = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store34, $ring34, $audit34, $cq34, $fakeData34, $null, $null, $null, $dispOpts34)
    function Invoke-Queue34([hashtable]$Extra) {
        $a34 = [Collections.Generic.Dictionary[string,string]]::new()
        $a34['project'] = 'alpha'
        foreach ($k in $Extra.Keys) { $a34[$k] = [string]$Extra[$k] }
        return $disp34.DispatchLocalAsync('queue list', $a34, 3434).GetAwaiter().GetResult()
    }
    function Test-Counts34($Obj) {
        return ($null -ne $Obj -and [bool]$Obj.pagingSupported -and [int]$Obj.count -eq 1600 -and [int]$Obj.totalCount -eq 1600 -and
            [int]$Obj.runnableCount -eq 1100 -and [int]$Obj.waitingCount -eq 200 -and [int]$Obj.blockedCount -eq 200 -and
            [int]$Obj.releaseReadyCount -eq 200 -and [int]$Obj.packageCount -eq 1200)
    }
    function Get-OptProp34($Obj, [string]$Name) {
        if ($null -eq $Obj) { return $null }
        $p = $Obj.PSObject.Properties[$Name]
        if ($null -eq $p) { return $null }
        return $p.Value
    }
    try {
        # (a) Multi-page traversal over >64 KB queue with limit=500 (triggers shortening + tail shrinking)
        $seen34 = [Collections.Generic.List[string]]::new(1600)
        $pageOff34 = 0; $pagesOk34 = $true; $pageGuard34 = 0; $shortenedTitleOk34 = $false; $shortenedBlockerOk34 = $false
        while ($true) {
            $pageGuard34++
            if ($pageGuard34 -gt 40) { $pagesOk34 = $false; break }
            $pr34 = Invoke-Queue34 @{ offset = $pageOff34; limit = 500 }
            $pj34 = $pr34.Data | ConvertFrom-Json
            $bytes34 = [Text.Encoding]::UTF8.GetByteCount($pr34.Data)
            $pRows34 = @($pj34.rows)
            if ($pr34.Outcome.ToString() -cne 'Done' -or $bytes34 -gt 65536 -or $bytes34 -gt 63488 -or -not (Test-Counts34 $pj34) -or
                [int]$pj34.filteredCount -ne 1600 -or [int]$pj34.offset -ne $pageOff34 -or [int]$pj34.limit -ne 500 -or $pRows34.Count -eq 0) {
                $pagesOk34 = $false; break
            }
            foreach ($row34 in $pRows34) {
                $seen34.Add([string]$row34.id)
                $rowTitle34 = Get-OptProp34 $row34 'title'
                $rowBlk34 = Get-OptProp34 $row34 'blockerSummary'
                if ($rowTitle34 -and ([string]$rowTitle34).Length -eq 70 -and ([string]$rowTitle34).EndsWith('..')) { $shortenedTitleOk34 = $true }
                if ($rowBlk34 -and ([string]$rowBlk34).Length -eq 60 -and ([string]$rowBlk34).EndsWith('..')) { $shortenedBlockerOk34 = $true }
            }
            $nextOff34 = Get-OptProp34 $pj34 'nextOffset'
            if ([bool]$pj34.hasMore) {
                if (-not [bool]$pj34.truncated -or $null -eq $nextOff34 -or [int]$nextOff34 -ne ($pageOff34 + $pRows34.Count)) { $pagesOk34 = $false; break }
                $pageOff34 = [int]$nextOff34
            } else {
                if ([bool]$pj34.truncated -or $null -ne $nextOff34) { $pagesOk34 = $false }
                break
            }
        }
        $expectedOrder34 = @($expectedIds34[0..99]) + @($expectedIds34[100..1599])
        $exactAll34 = ($seen34.Count -eq 1600)
        if ($exactAll34) {
            for ($k = 0; $k -lt 1600; $k++) {
                if ($seen34[$k] -cne $expectedOrder34[$k]) { $exactAll34 = $false; break }
            }
        }
        $clampRes34 = Invoke-Queue34 @{ limit = 9999 }
        $clampJson34 = $clampRes34.Data | ConvertFrom-Json
        $pastRes34 = Invoke-Queue34 @{ offset = 1600; limit = 100 }
        $pastJson34 = $pastRes34.Data | ConvertFrom-Json

        # (b) Section and query filters preserve full-queue counts
        $secWait34 = (Invoke-Queue34 @{ section = 'Waiting'; limit = 500 }).Data | ConvertFrom-Json
        $secReady34 = (Invoke-Queue34 @{ section = 'release-ready'; limit = 500 }).Data | ConvertFrom-Json
        $secPkg34 = (Invoke-Queue34 @{ section = 'packages'; limit = 200 }).Data | ConvertFrom-Json
        $secAll34 = (Invoke-Queue34 @{ section = 'all' }).Data | ConvertFrom-Json
        $qId34 = (Invoke-Queue34 @{ query = 'alpha-1234' }).Data | ConvertFrom-Json
        $qTitle34 = (Invoke-Queue34 @{ query = 'QUASAR-NEEDLE' }).Data | ConvertFrom-Json
        $qStatus34 = (Invoke-Queue34 @{ query = 'verified' }).Data | ConvertFrom-Json
        $qPkg34 = (Invoke-Queue34 @{ query = 'package 4' }).Data | ConvertFrom-Json
        $qBlk34 = (Invoke-Queue34 @{ query = 'OBSIDIAN-BLK' }).Data | ConvertFrom-Json
        $qCombo34 = (Invoke-Queue34 @{ section = 'waiting'; query = 'quasar-needle' }).Data | ConvertFrom-Json
        $qMiss34 = (Invoke-Queue34 @{ query = 'no-such-row-xyz' }).Data | ConvertFrom-Json

        $filtersOk34 = (
            (Test-Counts34 $secWait34) -and [int]$secWait34.filteredCount -eq 200 -and @($secWait34.rows | Where-Object { $_.status -notlike 'Block*' }).Count -eq 0 -and
            (Test-Counts34 $secReady34) -and [int]$secReady34.filteredCount -eq 200 -and @($secReady34.rows | Where-Object { $_.status -notin @('Implemented', 'Verified') }).Count -eq 0 -and
            (Test-Counts34 $secPkg34) -and [int]$secPkg34.filteredCount -eq 1200 -and @($secPkg34.rows | Where-Object { $_.status -like 'Block*' -or $_.status -in @('Implemented', 'Verified') }).Count -eq 0 -and
            (Test-Counts34 $secAll34) -and [int]$secAll34.filteredCount -eq 1600 -and [int]$secAll34.limit -eq 200 -and
            (Test-Counts34 $qId34) -and [int]$qId34.filteredCount -eq 1 -and @($qId34.rows)[0].id -ceq 'ALPHA-1234' -and
            (Test-Counts34 $qTitle34) -and [int]$qTitle34.filteredCount -eq 2 -and
            (Test-Counts34 $qStatus34) -and [int]$qStatus34.filteredCount -eq 100 -and
            (Test-Counts34 $qPkg34) -and [int]$qPkg34.filteredCount -eq $expectedPkg4Count34 -and
            (Test-Counts34 $qBlk34) -and [int]$qBlk34.filteredCount -eq 2 -and
            (Test-Counts34 $qCombo34) -and [int]$qCombo34.filteredCount -eq 1 -and @($qCombo34.rows)[0].id -ceq 'ALPHA-1215' -and
            (Test-Counts34 $qMiss34) -and [int]$qMiss34.filteredCount -eq 0 -and @($qMiss34.rows).Count -eq 0 -and (-not [bool]$qMiss34.hasMore) -and (-not [bool]$qMiss34.truncated) -and $null -eq (Get-OptProp34 $qMiss34 'nextOffset')
        )

        # (c) Legacy unpaged call keeps priority-preserving trimming and emits authoritative counts
        $legRes34 = Invoke-Queue34 @{}
        $legJson34 = $legRes34.Data | ConvertFrom-Json
        $legRows34 = @($legJson34.rows)
        $legacyOk34 = (
            $legRes34.Outcome.ToString() -ceq 'Done' -and [Text.Encoding]::UTF8.GetByteCount($legRes34.Data) -le 63488 -and
            (Test-Counts34 $legJson34) -and [int]$legJson34.filteredCount -eq 1600 -and [int]$legJson34.offset -eq 0 -and
            $legRows34.Count -gt 0 -and $legRows34.Count -lt 1600 -and [int]$legJson34.limit -eq $legRows34.Count -and
            [bool]$legJson34.hasMore -and [bool]$legJson34.truncated -and $null -eq (Get-OptProp34 $legJson34 'nextOffset') -and
            @($legRows34 | Where-Object { $_.status -in @('Implemented', 'Verified') }).Count -eq 0
        )

        # (d) Invalid offset / limit / section return BadArgument
        $badOff1 = Invoke-Queue34 @{ offset = '-1' }
        $badOff2 = Invoke-Queue34 @{ offset = 'abc' }
        $badOff3 = Invoke-Queue34 @{ offset = '1.5' }
        $badOff4 = Invoke-Queue34 @{ offset = '999999999999' }
        $badLim1 = Invoke-Queue34 @{ limit = '0' }
        $badLim2 = Invoke-Queue34 @{ limit = '-5' }
        $badLim3 = Invoke-Queue34 @{ limit = 'abc' }
        $badLim4 = Invoke-Queue34 @{ offset = '1'; limit = '0' }
        $badSec1 = Invoke-Queue34 @{ section = 'bogus' }
        $badArgsOk34 = (
            $badOff1.Outcome.ToString() -ceq 'BadArgument' -and $badOff1.Reason -ceq 'invalid-offset' -and
            $badOff2.Outcome.ToString() -ceq 'BadArgument' -and $badOff2.Reason -ceq 'invalid-offset' -and
            $badOff3.Outcome.ToString() -ceq 'BadArgument' -and $badOff3.Reason -ceq 'invalid-offset' -and
            $badOff4.Outcome.ToString() -ceq 'BadArgument' -and $badOff4.Reason -ceq 'invalid-offset' -and
            $badLim1.Outcome.ToString() -ceq 'BadArgument' -and $badLim1.Reason -ceq 'invalid-limit' -and
            $badLim2.Outcome.ToString() -ceq 'BadArgument' -and $badLim2.Reason -ceq 'invalid-limit' -and
            $badLim3.Outcome.ToString() -ceq 'BadArgument' -and $badLim3.Reason -ceq 'invalid-limit' -and
            $badLim4.Outcome.ToString() -ceq 'BadArgument' -and $badLim4.Reason -ceq 'invalid-limit' -and
            $badSec1.Outcome.ToString() -ceq 'BadArgument' -and $badSec1.Reason -ceq 'invalid-section'
        )

        $c34 = [ordered]@{
            pagesOk      = ($pagesOk34 -and $pageGuard34 -ge 4)
            exactAll     = $exactAll34
            shortened    = ($shortenedTitleOk34 -and $shortenedBlockerOk34)
            limitClamped = ($clampRes34.Outcome.ToString() -ceq 'Done' -and [int]$clampJson34.limit -eq 500)
            pastEnd      = ($pastRes34.Outcome.ToString() -ceq 'Done' -and @($pastJson34.rows).Count -eq 0 -and (-not [bool]$pastJson34.hasMore) -and (-not [bool]$pastJson34.truncated) -and $null -eq (Get-OptProp34 $pastJson34 'nextOffset') -and [int]$pastJson34.filteredCount -eq 1600 -and [int]$pastJson34.totalCount -eq 1600)
            filtersOk    = $filtersOk34
            legacyOk     = $legacyOk34
            badArgsOk    = $badArgsOk34
        }
        $bad34 = @($c34.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
        if ($bad34.Count -gt 0) { "  case34 failed: $($bad34 -join ', ')" }
        Assert-Case 'CANONR-1350: queue list multi-page traversal, section/query filters, authoritative counts, legacy trimming & invalid args' ($bad34.Count -eq 0)
    } finally {
        $cq34.Dispose()
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolio
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}
$secs = [math]::Round($clock.Elapsed.TotalSeconds, 2)
"pqshell-remote-bridge: $($script:cases) case(s), $($script:cases - $script:failed) passed, $($script:failed) failed, $secs s"
if ($script:failed) { exit 1 }
exit 0
