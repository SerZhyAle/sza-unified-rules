#requires -Version 7.0
<#
.SYNOPSIS
    Fast zero-subprocess checks for FileDoSessionSyncCoordinator, authoritative host states/alerts,
    Session Deck feedback cues, and RemoteBridge phone companion continuity (CANONR-1458).
.DESCRIPTION
    Compiles pure-.NET Terminal core + minimal RemoteBridge files in memory via .NET 10 Add-Type
    with -DPQSHELL_TERMINAL_CORE_ONLY and fake IFileDoSessionHostClient / clock / ConPTY seams
    (zero subprocesses, zero real FileDO host, zero network sockets).
    Cases:
      1  Static guards on FileDoSessionSyncCoordinator.cs and wiring checks across deck/detector/bridge files
      2  Cross-starter discovery (pq, owner, script, agent), Worker vs Agent classification,
         ProjectKeyResolver + cwd inference, idempotent re-sync, and live metadata updates
      3  Simulated PQShell restart reattach from byte offset 0 without duplicating tabs,
         detach-on-dispose without stopping host, delivery-mode feedback, host badge cue,
         and preserved scrollback search, plain/raw-ANSI log export, split panes, and tear-off/redock
      4  Authoritative host states (working, waiting_input, ended, failed) drive tab badges
         and waiting-input alerts/chimes while coexisting local ConPTY keeps heuristic detection
      5  Host unavailable/disabled exponential backoff without disturbing local ConPTY shells/builds,
         and recovery reset when host returns
      6  RemoteBridge continuity: synced host sessions appear in sessions list with hostBacked/profile/
         model/state/waiting, stream live output via ITerminalSessionMirror -> TerminalMirrorStreamAdapter ->
         RemoteStreamHub, route session input to session message with delivery feedback, route
         session stop mode=interrupt to session interrupt, and mode=graceful to session stop for only
         the target session
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modernRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern'
$terminalRoot = Join-Path $modernRoot 'Terminal'
$bridgeRoot = Join-Path $modernRoot 'RemoteBridge'

$run = 0; $passed = 0; $failed = 0

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

function Remove-CsComments([string]$Source) {
    $noBlock = [regex]::Replace($Source, '(?s)/\*.*?\*/', { param($m) $m.Value -replace '[^\r\n]', ' ' })
    return [regex]::Replace($noBlock, '(?m)//[^\r\n]*$', '')
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-filedo-session-sync-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

$helperSource = @'
#nullable enable
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Terminal;

namespace PQShell.Modern.Terminal.SyncTests
{
    public sealed class FakeHostClock
    {
        private DateTimeOffset _now = new DateTimeOffset(2026, 12, 29, 10, 0, 0, TimeSpan.Zero);
        public DateTimeOffset Now => _now;
        public void Advance(TimeSpan delta) => _now = _now + delta;
    }

    public sealed class FakeFileDoSessionRecordState
    {
        public FileDoSessionRecord Record { get; set; } = new FileDoSessionRecord();
        public byte[] OutputBytes { get; set; } = Array.Empty<byte>();
        public string NextDeliveryMode { get; set; } = "stdin-turn";
        public bool FailMessage { get; set; }
        public string MessageFailReason { get; set; } = "delivery-failed";
        public bool FailInterrupt { get; set; }
        public bool InterruptSupported { get; set; } = true;
        public bool FailStop { get; set; }
        public int StopExitCode { get; set; } = 0;
        public List<string> SentMessages { get; } = new List<string>();
        public List<string> SentSenders { get; } = new List<string>();
        public int InterruptCount { get; set; }
        public int StopCount { get; set; }
        public List<long> OutputOffsets { get; } = new List<long>();
    }

    public sealed class FakeFileDoSessionHostClient : IFileDoSessionHostClient
    {
        private readonly object _lock = new object();
        public string? StateDirectoryOverride { get; set; }
        public bool ListOk { get; set; } = true;
        public bool HostRunning { get; set; } = true;
        public string ListFailReason { get; set; } = "host-disabled";
        public string ListFailError { get; set; } = "FileDO session host is disabled";
        public int ListCallCount { get; private set; }
        public bool LastIncludeAll { get; private set; }
        public Dictionary<string, FakeFileDoSessionRecordState> Sessions { get; } =
            new Dictionary<string, FakeFileDoSessionRecordState>(StringComparer.Ordinal);

        public FakeFileDoSessionRecordState AddOrUpdate(
            string id,
            string state,
            string profile,
            string model,
            string title,
            string cwd,
            string startedBy,
            string output = "",
            int? exitCode = null,
            string stopReason = "")
        {
            lock (_lock)
            {
                if (!Sessions.TryGetValue(id, out FakeFileDoSessionRecordState? entry))
                {
                    entry = new FakeFileDoSessionRecordState();
                    Sessions[id] = entry;
                }
                entry.Record = new FileDoSessionRecord
                {
                    Id = id,
                    State = state,
                    Profile = profile,
                    Model = model,
                    Title = title,
                    WorkingDirectory = cwd,
                    LogPath = @"C:\fake-logs\" + id + ".log",
                    StartedBy = startedBy,
                    ProcessId = 40000 + Sessions.Count,
                    ExitCode = exitCode,
                    StopReason = stopReason
                };
                if (output.Length > 0)
                {
                    entry.OutputBytes = Encoding.UTF8.GetBytes(output);
                }
                return entry;
            }
        }

        public void AppendOutput(string id, string text)
        {
            lock (_lock)
            {
                FakeFileDoSessionRecordState entry = Sessions[id];
                byte[] extra = Encoding.UTF8.GetBytes(text);
                byte[] combined = new byte[entry.OutputBytes.Length + extra.Length];
                Buffer.BlockCopy(entry.OutputBytes, 0, combined, 0, entry.OutputBytes.Length);
                Buffer.BlockCopy(extra, 0, combined, entry.OutputBytes.Length, extra.Length);
                entry.OutputBytes = combined;
            }
        }

        public FileDoExeResolutionResult ResolveExecutable()
            => new FileDoExeResolutionResult(true, @"C:\fake\filedo.exe", "", "");

        public Task<FileDoSessionReadinessResult> ProbeReadinessAsync(string? profile = null, string? settingsPath = null, CancellationToken cancellationToken = default)
            => Task.FromResult(new FileDoSessionReadinessResult(ListOk, @"C:\fake\filedo.exe", HostRunning, ListOk ? "" : ListFailReason, ListOk ? "" : ListFailError));

        public Task<FileDoSessionListResult> ListSessionsAsync(bool includeAll = false, CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                ListCallCount++;
                LastIncludeAll = includeAll;
                if (!ListOk)
                {
                    return Task.FromResult(new FileDoSessionListResult
                    {
                        Ok = false,
                        ExitCode = 10,
                        HostRunning = false,
                        Reason = ListFailReason,
                        Error = ListFailError
                    });
                }

                var list = new List<FileDoSessionRecord>(Sessions.Count);
                foreach (FakeFileDoSessionRecordState entry in Sessions.Values)
                {
                    list.Add(CloneRecord(entry.Record));
                }

                return Task.FromResult(new FileDoSessionListResult
                {
                    Ok = true,
                    ExitCode = 0,
                    HostRunning = HostRunning,
                    HostPid = 9999,
                    Sessions = list
                });
            }
        }

        public Task<FileDoSessionStatusResult> GetStatusAsync(string sessionId, CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                if (!Sessions.TryGetValue(sessionId, out FakeFileDoSessionRecordState? entry))
                {
                    return Task.FromResult(new FileDoSessionStatusResult { Ok = false, ExitCode = 1, Reason = "not-found", Error = "missing" });
                }
                return Task.FromResult(new FileDoSessionStatusResult { Ok = true, ExitCode = 0, Session = CloneRecord(entry.Record) });
            }
        }

        public Task<FileDoSessionStartResult> StartSessionAsync(FileDoSessionStartRequest request, CancellationToken cancellationToken = default)
            => throw new NotSupportedException("Sync coordinator attaches existing sessions only.");

        public Task<FileDoSessionOutputResult> ReadOutputAsync(string sessionId, long offset = 0, int maxBytes = 65536, string? follow = null, CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                if (!Sessions.TryGetValue(sessionId, out FakeFileDoSessionRecordState? entry))
                {
                    return Task.FromResult(new FileDoSessionOutputResult { Ok = false, ExitCode = 1, Id = sessionId, Offset = offset, NextOffset = offset, Reason = "not-found", Error = "missing" });
                }

                entry.OutputOffsets.Add(offset);
                int start = (int)Math.Min(Math.Max(0, offset), entry.OutputBytes.Length);
                int count = Math.Min(Math.Max(1, maxBytes), entry.OutputBytes.Length - start);
                string text = count > 0 ? Encoding.UTF8.GetString(entry.OutputBytes, start, count) : string.Empty;
                long nextOffset = start + count;
                bool eof = nextOffset >= entry.OutputBytes.Length;
                bool done = FileDoSessionSyncCoordinator.IsTerminalHostState(entry.Record.State);
                return Task.FromResult(new FileDoSessionOutputResult
                {
                    Ok = true,
                    ExitCode = 0,
                    Id = sessionId,
                    Text = text,
                    Offset = start,
                    NextOffset = nextOffset,
                    TotalSize = entry.OutputBytes.Length,
                    Eof = eof,
                    Done = done,
                    State = entry.Record.State,
                    LogPath = entry.Record.LogPath
                });
            }
        }

        public Task<FileDoSessionMessageResult> SendMessageAsync(string sessionId, string text, string? sender = null, CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                if (!Sessions.TryGetValue(sessionId, out FakeFileDoSessionRecordState? entry))
                {
                    return Task.FromResult(new FileDoSessionMessageResult { Ok = false, ExitCode = 1, Id = sessionId, Reason = "not-found", Error = "missing" });
                }
                if (entry.FailMessage)
                {
                    return Task.FromResult(new FileDoSessionMessageResult { Ok = false, ExitCode = 1, Id = sessionId, State = entry.Record.State, Reason = entry.MessageFailReason, Error = "send failed" });
                }

                entry.SentMessages.Add(text);
                entry.SentSenders.Add(sender ?? string.Empty);
                return Task.FromResult(new FileDoSessionMessageResult
                {
                    Ok = true,
                    ExitCode = 0,
                    Id = sessionId,
                    State = entry.Record.State,
                    DeliveryMode = entry.NextDeliveryMode
                });
            }
        }

        public Task<FileDoSessionInterruptResult> InterruptAsync(string sessionId, CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                if (!Sessions.TryGetValue(sessionId, out FakeFileDoSessionRecordState? entry))
                {
                    return Task.FromResult(new FileDoSessionInterruptResult { Ok = false, ExitCode = 1, Id = sessionId, Reason = "not-found", Error = "missing" });
                }
                if (entry.FailInterrupt)
                {
                    return Task.FromResult(new FileDoSessionInterruptResult { Ok = false, ExitCode = 1, Id = sessionId, Supported = false, State = entry.Record.State, Reason = "interrupt-unsupported", Error = "not supported" });
                }

                entry.InterruptCount++;
                return Task.FromResult(new FileDoSessionInterruptResult
                {
                    Ok = true,
                    ExitCode = 0,
                    Id = sessionId,
                    Supported = entry.InterruptSupported,
                    State = entry.Record.State
                });
            }
        }

        public Task<FileDoSessionStopResult> StopSessionAsync(string sessionId, string? grace = null, CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                if (!Sessions.TryGetValue(sessionId, out FakeFileDoSessionRecordState? entry))
                {
                    return Task.FromResult(new FileDoSessionStopResult { Ok = false, ExitCode = 1, Reason = "not-found", Error = "missing" });
                }
                if (entry.FailStop)
                {
                    return Task.FromResult(new FileDoSessionStopResult { Ok = false, ExitCode = 1, Reason = "stop-failed", Error = "stop refused" });
                }

                entry.StopCount++;
                entry.Record.State = "ended";
                entry.Record.ExitCode = entry.StopExitCode;
                entry.Record.StopReason = "stopped";
                return Task.FromResult(new FileDoSessionStopResult
                {
                    Ok = true,
                    ExitCode = 0,
                    Session = CloneRecord(entry.Record)
                });
            }
        }

        private static FileDoSessionRecord CloneRecord(FileDoSessionRecord src)
        {
            return new FileDoSessionRecord
            {
                Id = src.Id,
                State = src.State,
                Profile = src.Profile,
                Model = src.Model,
                Title = src.Title,
                WorkingDirectory = src.WorkingDirectory,
                LogPath = src.LogPath,
                StartedBy = src.StartedBy,
                ProcessId = src.ProcessId,
                ExitCode = src.ExitCode,
                StopReason = src.StopReason,
                ProviderSessionId = src.ProviderSessionId,
                CreatedAtUtc = src.CreatedAtUtc,
                UpdatedAtUtc = src.UpdatedAtUtc
            };
        }
    }

    public sealed class FakeLocalHost : IConPtyHost
    {
        private static int _nextPid = 61000;
        public int ProcessId { get; private set; }
        public bool IsRunning { get; private set; }
        public int? ExitCode { get; private set; }
        public int Columns { get; private set; } = 120;
        public int Rows { get; private set; } = 30;
        public int TerminateCount { get; private set; }
        public bool Disposed { get; private set; }

        public event EventHandler<byte[]>? OutputReceived;
        public event EventHandler<int>? Exited;

        public void Start(ConPtyStartOptions options)
        {
            ProcessId = Interlocked.Increment(ref _nextPid);
            Columns = options.Columns;
            Rows = options.Rows;
            IsRunning = true;
            ExitCode = null;
        }

        public void Emit(string text) => OutputReceived?.Invoke(this, Encoding.UTF8.GetBytes(text));
        public void WriteInput(byte[] data) { }
        public void WriteInput(string text) { }
        public void Resize(int columns, int rows) { Columns = columns; Rows = rows; }
        public void SendCtrlC() { }
        public Task<bool> WaitForExitAsync(TimeSpan timeout, CancellationToken cancellationToken = default) => Task.FromResult(!IsRunning);
        public Task<bool> StopGracefullyAsync(TimeSpan gracefulTimeout, bool forceOnTimeout = false, CancellationToken cancellationToken = default)
        {
            IsRunning = false;
            ExitCode = 0;
            Exited?.Invoke(this, 0);
            return Task.FromResult(true);
        }
        public void Terminate(uint exitCode = 1)
        {
            TerminateCount++;
            if (IsRunning)
            {
                IsRunning = false;
                ExitCode = unchecked((int)exitCode);
                Exited?.Invoke(this, ExitCode.Value);
            }
        }
        public void Dispose()
        {
            Disposed = true;
            IsRunning = false;
        }
    }

    public sealed class FakeChimePlayer : ISessionAlertChimePlayer
    {
        public int Count { get; private set; }
        public void PlayWaitingInputChime() => Count++;
    }

    public sealed class FakeAlertSink : ISessionAlertNotificationSink
    {
        public List<SessionAttentionAlert> Alerts { get; } = new List<SessionAttentionAlert>();
        public IDisposable? ShowWaitingInputAlert(SessionAttentionAlert alert, Action onActivate)
        {
            Alerts.Add(alert);
            return null;
        }
    }

    public sealed class FakeVoiceProvider : IVoiceInputProvider
    {
        public string ProviderId => "fake-voice";
        public string DisplayName => "Fake Voice";
        public bool IsAvailable { get; set; }
        public event EventHandler<bool>? AvailabilityChanged;
        public event EventHandler<VoiceDictationStatusEventArgs>? StatusChanged;
        public Task<VoiceDictationResult> CaptureOnceAsync(VoiceDictationRequest request, CancellationToken cancellationToken = default)
        {
            _ = request;
            StatusChanged?.Invoke(this, new VoiceDictationStatusEventArgs(VoiceInputState.Listening));
            return Task.FromResult(VoiceDictationResult.FromText("hello\nworld"));
        }
        public void CancelActiveCapture() { }
        public void SetAvailable(bool available)
        {
            IsAvailable = available;
            AvailabilityChanged?.Invoke(this, available);
        }
    }
}
'@

try {
    $savedDisable = $env:PQSHELL_FILEDO_DISABLE
    $env:PQSHELL_FILEDO_DISABLE = '1'

    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $repoRoot -ScratchDir $scratch
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $repoRoot
    . (Join-Path $PSScriptRoot '_pqshell-exchangekitcore-ref.ps1')
    $ekcSupport = Get-PqExchangeKitCoreTestSupport -RepoRoot $repoRoot

    $coreFiles = @(
        'ConPtyNative.cs',
        'ConPtyProcess.cs',
        'FileDoSessionHostClient.cs',
        'FileDoSessionHost.cs',
        'FileDoSessionSyncCoordinator.cs',
        'TerminalSession.cs',
        'TerminalSessionManager.cs',
        'TerminalCell.cs',
        'TerminalScreenBuffer.cs',
        'VtAnsiParser.cs',
        'TerminalLogExporter.cs',
        'TerminalThemePalette.cs',
        'TerminalViewportControl.cs',
        'TerminalSearchBar.cs',
        'SplitPaneHost.cs',
        'FloatingTabWindow.cs',
        'SessionDeckControl.cs',
        'SessionDeckWindow.cs',
        'SessionStateDetector.cs',
        'SessionAlertService.cs',
        'SafeCloseSessionDialog.cs',
        'ITerminalReferenceRouter.cs',
        'TerminalLinkDetector.cs',
        'ExternalTerminalLauncher.cs',
        'TerminalVoiceReplyBar.cs',
        'TerminalSurfaceHostAdapter.cs',
        'WorkerDeckLaunchPolicy.cs',
        'TerminalDeckModule.cs'
    )

    $compileDir = Join-Path $scratch 'cs'
    $null = [IO.Directory]::CreateDirectory($compileDir)
    $utf8 = [Text.UTF8Encoding]::new($false)
    $compilePaths = [Collections.Generic.List[string]]::new()
    $compilePaths.Add($feSupport.BridgeSourcePath)

    foreach ($name in $coreFiles) {
        $src = Join-Path $terminalRoot $name
        Assert-That (Test-Path -LiteralPath $src -PathType Leaf) "Missing Terminal file: $name"
        $dst = Join-Path $compileDir $name
        [IO.File]::WriteAllText($dst, "#define PQSHELL_TERMINAL_CORE_ONLY`n#nullable enable`n" + [IO.File]::ReadAllText($src), $utf8)
        $compilePaths.Add($dst)
    }

    $extraRels = @(
        'State\ModernUiState.cs',
        'Surfaces\IRichSurfaceHost.cs',
        'Data\PortfolioModels.cs',
        'Data\PqCheckout.cs',
        'Data\IPortfolioDataService.cs',
        'Observatory\ObservatoryModels.cs',
        'Observatory\TranscriptFileLocator.cs',
        'Observatory\StructuredTranscriptParser.cs',
        'Observatory\WorkerStallDetector.cs',
        'Observatory\WorkerObservatoryCoordinator.cs',
        'InboxQuiz\InboxQuizModels.cs',
        'InboxQuiz\InboxQuizSpecParser.cs',
        'InboxQuiz\InboxQuizScanner.cs',
        'InboxQuiz\InboxQuizSpecWriter.cs',
        'InboxQuiz\InboxQuizDecisionService.cs',
        'Health\HealthHubModels.cs',
        'Health\NightlyStateReader.cs',
        'Health\DailyWatchFeedReader.cs',
        'Workbench\TicketWorkbenchDocument.cs',
        'Workbench\TicketAttachmentService.cs',
        'Workbench\TicketTimelineService.cs',
        'RemoteBridge\RemoteBridgeModels.cs',
        'RemoteBridge\RemoteCommandCatalog.cs',
        'RemoteBridge\RemotePermissionEvaluator.cs',
        'RemoteBridge\RemoteReplayRingStore.cs',
        'RemoteBridge\RemoteAuditLogStore.cs',
        'RemoteBridge\RemoteTlsCertificateManager.cs',
        'RemoteBridge\RemotePairingService.cs',
        'RemoteBridge\RemoteRequestAuthenticator.cs',
        'RemoteBridge\RemoteConsentQueue.cs',
        'RemoteBridge\RemoteDriveFallbackAdapter.cs',
        'RemoteBridge\RemoteTriageAndReaderService.cs',
        'RemoteBridge\RemoteStreamHub.cs',
        'RemoteBridge\RemoteStreamAdapters.cs',
        'RemoteBridge\RemoteSessionLabHooks.cs',
        'RemoteBridge\RemoteBridgeServer.cs',
        'RemoteBridge\RemoteCommandDispatcher.cs',
        'RemoteBridge\SessionSkillRemoteHookAdapter.cs'
    )
    foreach ($rel in $extraRels) {
        $src = Join-Path $modernRoot $rel
        Assert-That (Test-Path -LiteralPath $src -PathType Leaf) "Missing source file: $rel"
        $dst = Join-Path $compileDir ([IO.Path]::GetFileName($rel))
        [IO.File]::WriteAllText($dst, "#nullable enable`n" + [IO.File]::ReadAllText($src), $utf8)
        $compilePaths.Add($dst)
    }

    $helperPath = Join-Path $scratch 'SyncTestHelpers.cs'
    [IO.File]::WriteAllText($helperPath, $helperSource, $utf8)
    $compilePaths.Add($helperPath)

    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    $refDlls = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')) + @($feSupport.AssemblyPath, $atomicSupport.AssemblyPath, [System.Security.Cryptography.ProtectedData].Assembly.Location) + $ekcSupport.ExtraRefs
    $null = Add-Type -Path $compilePaths.ToArray() -ReferencedAssemblies $refDlls -CompilerOptions @(
        '/define:PQSHELL_TERMINAL_CORE_ONLY',
        '/nullable:enable',
        '/warnaserror:CS0108,CS0162,CS0164,CS0168,CS0219,CS0414,CS0649,CS1998'
    )

    Run-Case '1. Static guards on FileDoSessionSyncCoordinator.cs and wiring checks' {
        $syncPath = Join-Path $terminalRoot 'FileDoSessionSyncCoordinator.cs'
        $syncRaw = [IO.File]::ReadAllText($syncPath)
        $syncCode = Remove-CsComments $syncRaw

        Assert-That ($syncCode -notmatch 'System\.Windows|PresentationFramework|PresentationCore|WindowsBase') 'WPF reference forbidden in FileDoSessionSyncCoordinator.cs'
        Assert-That ($syncCode -notmatch 'System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bSocket\b|\bNetworkStream\b') 'Network API forbidden (Invariant 11)'
        Assert-That ($syncCode -notmatch '\bunsafe\b') 'unsafe keyword forbidden'
        Assert-That ($syncCode -notmatch '\[\s*DllImport\s*\(') 'DllImport forbidden'
        Assert-That ($syncCode -notmatch 'C:\\Users\\|P:\\WEB\\|PQShell\\filedo-state|FastMediaSorter|serzhyale|FMS_') 'Hardcoded machine path or product literal forbidden'
        Assert-That ($syncRaw -notmatch '\.\.\.') 'Triple-dot ellipsis forbidden; use ..'

        $detText = [IO.File]::ReadAllText((Join-Path $terminalRoot 'SessionStateDetector.cs'))
        Assert-That ($detText.Contains('ApplyAuthoritativeState(') -and $detText.Contains('IsAuthoritative')) 'SessionStateDetector missing authoritative state support'

        $deckModText = [IO.File]::ReadAllText((Join-Path $terminalRoot 'TerminalDeckModule.cs'))
        Assert-That ($deckModText.Contains('FileDoSessionSyncCoordinator') -and $deckModText.Contains('SyncHostSessionsOnceAsync')) 'TerminalDeckModule missing sync coordinator wiring'

        $deckCtrlText = [IO.File]::ReadAllText((Join-Path $terminalRoot 'SessionDeckControl.cs'))
        Assert-That ($deckCtrlText.Contains('HostBadgeCue') -and $deckCtrlText.Contains('HostMessageDelivered') -and $deckCtrlText.Contains('FormatHostBadgeCue')) 'SessionDeckControl missing host badge / delivery feedback wiring'

        $voiceText = [IO.File]::ReadAllText((Join-Path $terminalRoot 'TerminalVoiceReplyBar.cs'))
        Assert-That ($voiceText.Contains('SetHostBackedMode(') -and $voiceText.Contains('ReportDeliveryFeedback(') -and $voiceText.Contains('BarVisibilityChanged')) 'TerminalVoiceReplyBar missing host delivery feedback wiring'

        $adapterText = [IO.File]::ReadAllText((Join-Path $bridgeRoot 'RemoteStreamAdapters.cs'))
        $dispText = [IO.File]::ReadAllText((Join-Path $bridgeRoot 'RemoteCommandDispatcher.cs'))
        $hookText = [IO.File]::ReadAllText((Join-Path $bridgeRoot 'SessionSkillRemoteHookAdapter.cs'))
        Assert-That ($adapterText.Contains('HostBacked') -and $dispText.Contains('hostBacked = s.HostBacked') -and $hookText.Contains('SendHostMessageAsync') -and $hookText.Contains('InterruptHostAsync')) 'RemoteBridge missing host continuity wiring'
    }

    Run-Case '2. Cross-starter discovery, Worker vs Agent classification, projectKey inference, and live metadata updates' {
        $clock = [PQShell.Modern.Terminal.SyncTests.FakeHostClock]::new()
        $client = [PQShell.Modern.Terminal.SyncTests.FakeFileDoSessionHostClient]::new()
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new()
        $det = [PQShell.Modern.Terminal.SessionStateDetector]::new()
        $null = $det.AttachManager($mgr)

        $opts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
        $opts.EnableHostBackgroundPolling = $false
        $opts.ProjectKeyResolver = [Func[string, string]] { param($cwd) if ($cwd -like '*\repo-alpha') { return 'alpha' } return $null }
        $sync = [PQShell.Modern.Terminal.FileDoSessionSyncCoordinator]::new($client, $mgr, $det, $opts, [Func[DateTimeOffset]]{ $clock.Now })

        try {
            $null = $client.AddOrUpdate('s-pq', 'working', 'codex-pq', 'gpt-test', 'PQ Pass 1', 'C:\work\repo-alpha', 'pq-r1', "pq line`r`n")
            $null = $client.AddOrUpdate('s-owner', 'working', 'claude', 'sonnet', 'Owner Chat', 'C:\work\beta-app', 'owner', "owner line`r`n")
            $null = $client.AddOrUpdate('s-script', 'working', 'gemini', 'flash', 'Script Run', 'C:\work\gamma-svc', 'script', "script line`r`n")
            $null = $client.AddOrUpdate('s-agent', 'working', 'codex', 'o3', 'Agent Helper', '', 'agent', "agent line`r`n")

            $r1 = $sync.SyncOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($r1.Ok -and $client.LastIncludeAll -and $r1.DiscoveredCount -eq 4 -and $r1.AttachedCount -eq 4 -and $mgr.Count -eq 4) "Expected 4 attached sessions with includeAll=true"

            $pqSess = $mgr.GetSession('s-pq')
            $ownerSess = $mgr.GetSession('s-owner')
            $scriptSess = $mgr.GetSession('s-script')
            $agentSess = $mgr.GetSession('s-agent')
            Assert-That ($pqSess.Metadata.SessionType -eq [PQShell.Modern.Terminal.TerminalSessionType]::Worker) 'pq session must be Worker'
            Assert-That ($ownerSess.Metadata.SessionType -eq [PQShell.Modern.Terminal.TerminalSessionType]::Agent) 'owner session must be Agent'
            Assert-That ($scriptSess.Metadata.SessionType -eq [PQShell.Modern.Terminal.TerminalSessionType]::Agent) 'script session must be Agent'
            Assert-That ($agentSess.Metadata.SessionType -eq [PQShell.Modern.Terminal.TerminalSessionType]::Agent) 'agent session must be Agent'
            Assert-That ($pqSess.Metadata.ProjectKey -ceq 'alpha') "Expected resolved projectKey alpha, got $($pqSess.Metadata.ProjectKey)"
            Assert-That ($ownerSess.Metadata.ProjectKey -ceq 'beta-app') "Expected cwd leaf beta-app, got $($ownerSess.Metadata.ProjectKey)"
            Assert-That ($agentSess.Metadata.ProjectKey -ceq 'codex') "Expected profile fallback codex, got $($agentSess.Metadata.ProjectKey)"

            # Idempotent re-sync updates live title/model/profile without duplicating tabs.
            $null = $client.AddOrUpdate('s-owner', 'working', 'claude-pro', 'opus', 'Owner Chat Renamed', 'C:\work\beta-app', 'owner')
            $r2 = $sync.SyncOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($r2.Ok -and $r2.AttachedCount -eq 0 -and $r2.UpdatedCount -eq 1 -and $mgr.Count -eq 4) 'Re-sync must update metadata without duplicating tabs'
            $ownerAfter = $mgr.GetSession('s-owner')
            Assert-That ($ownerAfter.Metadata.Title -ceq 'Owner Chat Renamed' -and $ownerAfter.Metadata.Model -ceq 'opus' -and $ownerAfter.Metadata.Profile -ceq 'claude-pro') 'Updated metadata mismatch'
        }
        finally {
            $sync.Dispose()
            $det.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '3. Simulated restart reattach from byte offset 0, delivery feedback, search, export, split, tear-off/redock' {
        $clock = [PQShell.Modern.Terminal.SyncTests.FakeHostClock]::new()
        $client = [PQShell.Modern.Terminal.SyncTests.FakeFileDoSessionHostClient]::new()
        $esc = [string][char]0x1B
        $entryLive = $client.AddOrUpdate('h-live', 'working', 'codex-pq', 'gpt-test', 'Live Worker', 'C:\work\repo-a', 'pq-r1', "Line 1 Привіт`r`n$esc[32mLine 2 OK$esc[0m`r`n")
        $null = $client.AddOrUpdate('h-done', 'ended', 'claude', 'sonnet', 'Finished Agent', 'C:\work\repo-a', 'owner', "Finished output marker`r`n", 0, 'completed')

        $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
        $syncOpts.EnableHostBackgroundPolling = $false

        # First PQShell instance attaches, sends a message, verifies delivery feedback, then closes/disposes.
        $rt1 = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new(
            $null, $null, $null, $null, $null, $null, $null, $null,
            [Func[DateTimeOffset]]{ $clock.Now }, $null, $client, $syncOpts, $false)
        try {
            $res1 = $rt1.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($res1.Ok -and $res1.AttachedCount -eq 2 -and $rt1.SessionManager.Count -eq 2) 'First runtime attach failed'
            Assert-That ($entryLive.OutputOffsets[0] -eq 0) 'Initial replay must start at byte offset 0'

            $rt1.DeckController.ActivateTab('h-live')
            $binding1 = $rt1.DeckController.GetBinding('h-live')
            Assert-That ($binding1.IsHostBacked -and $binding1.HostBadgeCue -ceq 'HOST:codex-pq') "Unexpected host badge cue: $($binding1.HostBadgeCue)"
            Assert-That ($rt1.VoiceReplyController.IsHostBackedSession -and $rt1.VoiceReplyController.IsBarVisible -and -not $rt1.VoiceReplyController.IsVoiceButtonVisible) 'Host-backed bar must show without fake voice button'

            $voiceProv = [PQShell.Modern.Terminal.SyncTests.FakeVoiceProvider]::new()
            $voiceProv.SetAvailable($true)
            $rt1.RegisterVoiceInputProvider($voiceProv)
            $dict = $rt1.VoiceReplyController.StartOrStopDictationAsync().GetAwaiter().GetResult()
            Assert-That ($dict.Succeeded -and $rt1.VoiceReplyController.PromptText -ceq 'hello world' -and $entryLive.SentMessages.Count -eq 0) 'Dictate-to-draft must not auto-submit'

            $delivery = $rt1.SessionManager.GetSession('h-live').SendHostMessageAsync('continue task', 'owner').GetAwaiter().GetResult()
            Assert-That ($null -ne $delivery -and $delivery.Ok -and $delivery.DeliveryMode -ceq 'stdin-turn') 'SendHostMessageAsync failed'
            Assert-That ($rt1.VoiceReplyController.DeliveryFeedbackText -ceq 'Delivered (stdin-turn)' -and $binding1.LastDeliveryFeedback -ceq 'Delivered (stdin-turn)') 'Delivery-mode feedback missing in voice bar / binding'
        }
        finally {
            $rt1.Dispose()
        }

        Assert-That ($entryLive.StopCount -eq 0 -and $entryLive.InterruptCount -eq 0) 'Disposing first runtime must never stop or interrupt host sessions'

        # Append output while PQShell is closed, then start a second runtime (simulated restart).
        $client.AppendOutput('h-live', "After restart token-XYZ`r`n")
        $rt2 = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new(
            $null, $null, $null, $null, $null, $null, $null, $null,
            [Func[DateTimeOffset]]{ $clock.Now }, $null, $client, $syncOpts, $false)
        try {
            $res2 = $rt2.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($res2.Ok -and $res2.AttachedCount -eq 2 -and $rt2.SessionManager.Count -eq 2) 'Second runtime must reattach both sessions cleanly'
            $res2Again = $rt2.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($res2Again.AttachedCount -eq 0 -and $rt2.SessionManager.Count -eq 2) 'Re-sync after restart must not duplicate tabs'

            # Verify replay from byte offset 0 into scrollback, search, plain/raw-ANSI export, split, and tear-off/redock.
            $bLive = $rt2.DeckController.GetBinding('h-live')
            $bDone = $rt2.DeckController.GetBinding('h-done')
            $search = [PQShell.Modern.Terminal.TerminalScrollbackSearchEngine]::new($bLive.ScreenBuffer)
            $hits = $search.Search('token-XYZ')
            Assert-That ($hits -ge 1) 'Scrollback search did not find post-restart output'

            $doneSearch = [PQShell.Modern.Terminal.TerminalScrollbackSearchEngine]::new($bDone.ScreenBuffer)
            Assert-That ($doneSearch.Search('Finished output marker') -ge 1) 'Ended session scrollback must stay searchable'

            # Remove h-done from subsequent list polls; ended tab and scrollback must stay preserved.
            $client.Sessions.Remove('h-done') | Out-Null
            $null = $rt2.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($rt2.SessionManager.TryGetSession('h-done', [ref]$null)) 'Ended host session must stay preserved for search/export'

            $plain = [PQShell.Modern.Terminal.TerminalLogExporter]::Export($bLive.ScreenBuffer, [PQShell.Modern.Terminal.TerminalLogFormat]::PlainText, $bLive.RawLogBuffer)
            $rawAnsi = [PQShell.Modern.Terminal.TerminalLogExporter]::Export($bLive.ScreenBuffer, [PQShell.Modern.Terminal.TerminalLogFormat]::RawAnsi, $bLive.RawLogBuffer)
            Assert-That ($plain.Contains('Line 1 Привіт') -and $plain.Contains('token-XYZ') -and -not $plain.Contains([char]0x1B)) 'Plain log export mismatch'
            Assert-That ($rawAnsi.Contains([string][char]0x1B + '[32m')) 'Raw ANSI log export missing escape sequence'

            $rt2.DeckController.SetSplitLayout([PQShell.Modern.Terminal.SplitLayoutMode]::Horizontal2)
            Assert-That ($rt2.DeckController.SplitLayout.LayoutMode -eq [PQShell.Modern.Terminal.SplitLayoutMode]::Horizontal2) 'Split layout failed'
            $workAreas = [PQShell.Modern.Terminal.ScreenRect[]]@([PQShell.Modern.Terminal.ScreenRect]::new(0, 0, 1920, 1080))
            $flt = $rt2.DeckController.TearOffTab('h-live', 200, 150, $workAreas)
            Assert-That ($null -ne $flt -and $bLive.IsFloating) 'Tear-off failed'
            Assert-That ($rt2.DeckController.RedockTab('h-live', 0) -and -not $bLive.IsFloating) 'Redock failed'
        }
        finally {
            $rt2.Dispose()
        }
    }

    Run-Case '4. Authoritative host states drive badges/alerts while local ConPTY keeps prompt heuristics' {
        $clock = [PQShell.Modern.Terminal.SyncTests.FakeHostClock]::new()
        $client = [PQShell.Modern.Terminal.SyncTests.FakeFileDoSessionHostClient]::new()
        $chime = [PQShell.Modern.Terminal.SyncTests.FakeChimePlayer]::new()
        $sink = [PQShell.Modern.Terminal.SyncTests.FakeAlertSink]::new()
        $localHosts = [Collections.Generic.List[PQShell.Modern.Terminal.SyncTests.FakeLocalHost]]::new()
        $localFactory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $lh = [PQShell.Modern.Terminal.SyncTests.FakeLocalHost]::new()
            $localHosts.Add($lh)
            return $lh
        }

        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($localFactory)
        $deck = [PQShell.Modern.Terminal.SessionDeckController]::new($mgr)
        $det = [PQShell.Modern.Terminal.SessionStateDetector]::new($null, [Func[DateTimeOffset]]{ $clock.Now })
        $null = $det.AttachManager($mgr)
        $alerts = [PQShell.Modern.Terminal.SessionAlertService]::new(
            $det, $deck, [PQShell.Modern.Terminal.SessionAlertOptions]::new(),
            $null, $chime, $sink, $null, [Func[DateTimeOffset]]{ $clock.Now })
        $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
        $syncOpts.EnableHostBackgroundPolling = $false
        $sync = [PQShell.Modern.Terminal.FileDoSessionSyncCoordinator]::new($client, $mgr, $det, $syncOpts, [Func[DateTimeOffset]]{ $clock.Now })

        $B = [PQShell.Modern.Terminal.TerminalBadgeState]
        try {
            # Local ConPTY session stays active in focus so background host alerts fire.
            $null = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId = 'local-sh'; ProjectKey = 'canon'; SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Shell; Title = 'Local Shell'; Command = 'pwsh'
            })
            $deck.ActivateTab('local-sh')
            $alerts.NotifyWindowFocusChanged($true, $null)
            $alerts.NotifyTabFocused('local-sh')

            # Host session emits prompt-like text while authoritative state is 'working' -> must remain Working.
            $null = $client.AddOrUpdate('h-auth', 'working', 'claude', 'sonnet', 'Auth Agent', 'C:\work\canon', 'owner', "Continue? [y/n]`r`n")
            $null = $sync.SyncOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($det.GetState('h-auth').IsAuthoritative -and $det.GetState('h-auth').BadgeState -eq $B::Working) 'Authoritative working host must ignore prompt-like output'
            Assert-That ($sink.Alerts.Count -eq 0 -and $chime.Count -eq 0) 'No alert should fire while host state is working'

            # Host reports waiting_input -> badge WaitingForInput + exactly 1 alert & chime even across repeated polls.
            $null = $client.AddOrUpdate('h-auth', 'waiting_input', 'claude', 'sonnet', 'Auth Agent', 'C:\work\canon', 'owner')
            $null = $sync.SyncOnceAsync($true).GetAwaiter().GetResult()
            $null = $sync.SyncOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($det.GetState('h-auth').BadgeState -eq $B::WaitingForInput) 'Authoritative waiting_input must set WaitingForInput badge'
            Assert-That ($sink.Alerts.Count -eq 1 -and $chime.Count -eq 1) "Expected 1 alert/chime, got $($sink.Alerts.Count)/$($chime.Count)"

            # Host reports ended(0) -> Finished, failed(2) -> Failed.
            $null = $client.AddOrUpdate('h-auth', 'ended', 'claude', 'sonnet', 'Auth Agent', 'C:\work\canon', 'owner', '', 0, 'completed')
            $null = $sync.SyncOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($det.GetState('h-auth').BadgeState -eq $B::Finished) 'Authoritative ended(0) must map to Finished'

            $null = $client.AddOrUpdate('h-fail', 'failed', 'codex-pq', 'gpt-test', 'Failed Worker', 'C:\work\canon', 'pq-r1', "boom`r`n", 2, 'crashed')
            $null = $sync.SyncOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($det.GetState('h-fail').BadgeState -eq $B::Failed) 'Authoritative failed must map to Failed'

            # Local ConPTY session still uses heuristic prompt detection.
            $localHosts[0].Emit('Proceed with cleanup? [y/n] ')
            $localState = $det.GetState('local-sh')
            Assert-That (-not $localState.IsAuthoritative -and $localState.BadgeState -eq $B::WaitingForInput) 'Local ConPTY must retain heuristic prompt detection'
        }
        finally {
            $sync.Dispose()
            $alerts.Dispose()
            $det.Dispose()
            $deck.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '5. Host unavailable exponential backoff preserves local ConPTY shells/builds and recovers' {
        $clock = [PQShell.Modern.Terminal.SyncTests.FakeHostClock]::new()
        $client = [PQShell.Modern.Terminal.SyncTests.FakeFileDoSessionHostClient]::new()
        $client.ListOk = $false
        $client.HostRunning = $false
        $client.ListFailReason = 'host-disabled'

        $localHosts = [Collections.Generic.List[PQShell.Modern.Terminal.SyncTests.FakeLocalHost]]::new()
        $localFactory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $lh = [PQShell.Modern.Terminal.SyncTests.FakeLocalHost]::new()
            $localHosts.Add($lh)
            return $lh
        }
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($localFactory)
        $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
        $syncOpts.BasePollInterval = [TimeSpan]::FromSeconds(2)
        $syncOpts.MaxBackoffInterval = [TimeSpan]::FromSeconds(8)
        $syncOpts.EnableHostBackgroundPolling = $false
        $sync = [PQShell.Modern.Terminal.FileDoSessionSyncCoordinator]::new($client, $mgr, $null, $syncOpts, [Func[DateTimeOffset]]{ $clock.Now })

        try {
            $sh = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId = 'local-1'; ProjectKey = 'canon'; SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Shell; Title = 'Shell'; Command = 'pwsh'
            })
            $bld = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId = 'build-1'; ProjectKey = 'canon'; SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Build; Title = 'Build'; Command = 'dotnet build'
            })

            $f1 = $sync.SyncOnceAsync($false).GetAwaiter().GetResult()
            Assert-That (-not $f1.Ok -and -not $f1.SkippedForBackoff -and $f1.ConsecutiveFailures -eq 1 -and $f1.NextRetryDelay -eq [TimeSpan]::FromSeconds(2)) 'First failure backoff must be 2 s'
            Assert-That ($client.ListCallCount -eq 1) 'Expected 1 list call'

            $clock.Advance([TimeSpan]::FromSeconds(1))
            $skip1 = $sync.SyncOnceAsync($false).GetAwaiter().GetResult()
            Assert-That ($skip1.SkippedForBackoff -and $client.ListCallCount -eq 1) 'Sync within backoff window must be skipped without calling host'

            $clock.Advance([TimeSpan]::FromSeconds(1))
            $f2 = $sync.SyncOnceAsync($false).GetAwaiter().GetResult()
            Assert-That ($f2.ConsecutiveFailures -eq 2 -and $f2.NextRetryDelay -eq [TimeSpan]::FromSeconds(4)) 'Second failure backoff must double to 4 s'

            $clock.Advance([TimeSpan]::FromSeconds(4))
            $f3 = $sync.SyncOnceAsync($false).GetAwaiter().GetResult()
            $clock.Advance([TimeSpan]::FromSeconds(8))
            $f4 = $sync.SyncOnceAsync($false).GetAwaiter().GetResult()
            Assert-That ($f4.ConsecutiveFailures -eq 4 -and $f4.NextRetryDelay -eq [TimeSpan]::FromSeconds(8)) 'Backoff must cap at MaxBackoffInterval (8 s)'

            # Local ConPTY shells/builds stay completely undisturbed.
            Assert-That ($sh.IsAlive -and $bld.IsAlive -and $localHosts[0].TerminateCount -eq 0 -and $localHosts[1].TerminateCount -eq 0) 'Local ConPTY sessions must stay alive during host backoff'

            # Host recovers -> backoff resets and session attaches.
            $client.ListOk = $true
            $client.HostRunning = $true
            $null = $client.AddOrUpdate('h-back', 'working', 'claude', 'sonnet', 'Recovered', 'C:\work\canon', 'owner', "hello`r`n")
            $clock.Advance([TimeSpan]::FromSeconds(8))
            $ok = $sync.SyncOnceAsync($false).GetAwaiter().GetResult()
            Assert-That ($ok.Ok -and $ok.ConsecutiveFailures -eq 0 -and $ok.AttachedCount -eq 1 -and $mgr.TryGetSession('h-back', [ref]$null)) 'Recovery must reset backoff and attach session'
        }
        finally {
            $sync.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '6. RemoteBridge continuity: mirror, live stream, session input/message, interrupt, and isolated graceful stop' {
        $clock = [PQShell.Modern.Terminal.SyncTests.FakeHostClock]::new()
        $client = [PQShell.Modern.Terminal.SyncTests.FakeFileDoSessionHostClient]::new()
        $s1State = $client.AddOrUpdate('rb-1', 'working', 'codex-pq', 'gpt-test', 'Bridge Worker 1', 'C:\work\alpha', 'pq-r1', "initial chunk`r`n")
        $s2State = $client.AddOrUpdate('rb-2', 'working', 'claude', 'sonnet', 'Bridge Agent 2', 'C:\work\alpha', 'owner', "sibling chunk`r`n")

        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new()
        $det = [PQShell.Modern.Terminal.SessionStateDetector]::new($null, [Func[DateTimeOffset]]{ $clock.Now })
        $null = $det.AttachManager($mgr)
        $hub = [PQShell.Modern.RemoteBridge.RemoteStreamHub]::new(128, [Func[DateTimeOffset]]{ $clock.Now })
        $mirror = [PQShell.Modern.RemoteBridge.TerminalMirrorStreamAdapter]::new($hub, [TimeSpan]::Zero)
        $mirrorSub = $mgr.SubscribeAllMirrors($mirror)
        $streamSub = $hub.Subscribe('phone-1', [string[]]@('terminal'))
        $hookAdapter = [PQShell.Modern.RemoteBridge.SessionSkillRemoteHookAdapter]::new($mgr, $mirror, $hub)
        $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
        $syncOpts.EnableHostBackgroundPolling = $false
        $sync = [PQShell.Modern.Terminal.FileDoSessionSyncCoordinator]::new($client, $mgr, $det, $syncOpts, [Func[DateTimeOffset]]{ $clock.Now })

        try {
            $null = $sync.SyncOnceAsync($true).GetAwaiter().GetResult()
            $tracked = $mirror.GetTrackedSessions()
            Assert-That ($tracked.Count -eq 2) "Expected 2 tracked sessions in mirror, got $($tracked.Count)"
            $t1 = @($tracked | Where-Object { $_.SessionId -ceq 'rb-1' })[0]
            Assert-That ($t1.HostBacked -and $t1.HostSessionId -ceq 'rb-1' -and $t1.Profile -ceq 'codex-pq' -and $t1.Model -ceq 'gpt-test' -and $t1.State -ceq 'running' -and -not $t1.Waiting) 'Mirror metadata mismatch for host session'

            # Authoritative waiting_input updates mirror waiting flag + stream.
            $null = $client.AddOrUpdate('rb-1', 'waiting_input', 'codex-pq', 'gpt-test', 'Bridge Worker 1', 'C:\work\alpha', 'pq-r1')
            $null = $sync.SyncOnceAsync($true).GetAwaiter().GetResult()
            $null = $hookAdapter.MirrorWaitingState('rb-1', $true, 'host-waiting-input', 'running')
            $t1Wait = @($mirror.GetTrackedSessions() | Where-Object { $_.SessionId -ceq 'rb-1' })[0]
            Assert-That ($t1Wait.Waiting -eq $true) 'Mirror waiting flag did not update'

            # Live output streams through ITerminalSessionMirror -> TerminalMirrorStreamAdapter -> RemoteStreamHub.
            $client.AppendOutput('rb-1', "live-delta-777`r`n")
            $rb1Host = [PQShell.Modern.Terminal.IFileDoManagedHost]$mgr.GetSession('rb-1').ManagedHost
            $null = $rb1Host.PollOutputOnceAsync().GetAwaiter().GetResult()
            $sawLive = $false
            $frame = $null
            while ($streamSub.Reader.TryRead([ref]$frame)) {
                if ($frame.Type -ceq 'event' -and $frame.Event.EventType -ceq 'terminal.output' -and $frame.Event.DataJson.Contains('live-delta-777')) {
                    $sawLive = $true
                }
            }
            Assert-That $sawLive 'RemoteStreamHub did not receive live terminal.output delta from host session'

            # session input -> FileDoSessionHost.SendMessageAsync with deliveryMode feedback.
            $emptyArgs = [Collections.Generic.Dictionary[string, string]]::new()
            $inRes = $hookAdapter.SendSessionInputAsync('rb-1', 'reply from phone', '', $emptyArgs).GetAwaiter().GetResult()
            $inJson = $inRes.DataJson | ConvertFrom-Json
            Assert-That ($inRes.Outcome -eq [PQShell.Modern.RemoteBridge.RemoteOutcome]::Done -and $inJson.hostBacked -eq $true -and $inJson.deliveryMode -ceq 'stdin-turn') 'Remote session input did not return host delivery feedback'
            Assert-That ($s1State.SentMessages.Count -eq 1 -and $s1State.SentMessages[0] -ceq 'reply from phone' -and $s1State.SentSenders[0] -ceq 'remote') 'Remote message did not reach target host session with sender=remote'

            # session stop mode=interrupt -> session interrupt only.
            $intRes = $hookAdapter.StopSessionAsync('rb-1', 'interrupt', $emptyArgs).GetAwaiter().GetResult()
            $intJson = $intRes.DataJson | ConvertFrom-Json
            Assert-That ($intRes.Outcome -eq [PQShell.Modern.RemoteBridge.RemoteOutcome]::Done -and $intJson.hostBacked -eq $true -and $intJson.signal -ceq 'host-interrupt' -and $s1State.InterruptCount -eq 1 -and $s1State.StopCount -eq 0) 'Interrupt must route to session interrupt without stopping'

            # session stop mode=graceful -> session stop on rb-1 only, leaving rb-2 untouched.
            $stopRes = $hookAdapter.StopSessionAsync('rb-1', 'graceful', $emptyArgs).GetAwaiter().GetResult()
            $stopJson = $stopRes.DataJson | ConvertFrom-Json
            Assert-That ($stopRes.Outcome -eq [PQShell.Modern.RemoteBridge.RemoteOutcome]::Done -and $stopJson.stopped -eq $true -and $stopJson.hostBacked -eq $true) 'Graceful stop failed on host session'
            Assert-That ($s1State.StopCount -eq 1 -and $s2State.StopCount -eq 0 -and $s2State.InterruptCount -eq 0 -and $s2State.SentMessages.Count -eq 0 -and $mgr.GetSession('rb-2').IsAlive) 'Graceful stop must affect only the target session'
        }
        finally {
            $sync.Dispose()
            $hookAdapter.Dispose()
            $mirrorSub.Dispose()
            $mirror.Dispose()
            $det.Dispose()
            $mgr.Dispose()
        }
    }
}
finally {
    $env:PQSHELL_FILEDO_DISABLE = $savedDisable
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ("pqshell-filedo-session-sync: {0} case(s), {1} passed, {2} failed" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
