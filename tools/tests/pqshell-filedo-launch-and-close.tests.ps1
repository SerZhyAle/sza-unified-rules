#requires -Version 7.0
<#
.SYNOPSIS
    Fast zero-subprocess checks for PQShell FileDO host-first launch routing, automatic local
    ConPTY fallback, Shell/Build local isolation, RemoteBridge launch routing, and detach-aware
    safe-close (CANONR-1459).
.DESCRIPTION
    Compiles pure-.NET Terminal core + minimal RemoteBridge files in memory via .NET 10 Add-Type
    with -DPQSHELL_TERMINAL_CORE_ONLY and fake IFileDoSessionHostClient / ConPTY / presenter seams
    (zero subprocesses, zero real FileDO host, zero network sockets).
    Cases:
      1  Static guards and wiring checks across WorkerDeckLaunchPolicy.cs, TerminalDeckModule.cs,
         SafeCloseSessionDialog.cs, SessionDeckWindow.cs, ModernShellWindow.cs, and
         SessionSkillRemoteHookAdapter.cs
      2  Host-first Agent and Worker launches via TerminalDeckRuntime.LaunchSession / LaunchWorker
         when host is enabled and ready, immediate sync registration without duplicates, and
         simulated PQShell restart reattach from byte offset 0 with zero stop calls
      3  Automatic local ConPTY fallback with logged redacted reason when host is launch-disabled,
         missing, too old, host-disabled, refusing start (host-refused/slot-full/unknown-profile),
         or throwing an exception
      4  Shell and Build sessions stay strictly local ConPTY without probing or starting on host
      5  SessionSkillRemoteHookAdapter.LaunchSessionAsync wired to TerminalDeckRuntime routes
         Agent and single-pass-robot launches to FileDO host with fallback, while RunSkillAsync
         (Shell) and RunScriptPresetAsync (Build) stay strictly local ConPTY
      6  Host-backed single-tab safe-close: exact 3 choices (Detach default, Stop this session
         destructive, Cancel), fail-closed null presenter, Cancel/Detach zero stop calls, and
         isolated Stop of only the targeted session leaving sibling host sessions alive
      7  Window-close safe-close: host-backed-only deck detaches without prompting or stopping;
         mixed deck guards local sessions only and detaches host sessions on StopGracefully /
         Terminate; local-only deck preserves unchanged 4-choice safe-close behavior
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
$uiRoot = Join-Path $modernRoot 'Ui'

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

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-filedo-launch-close-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

$helperSource = @'
#nullable enable
using System;
using System.Collections.Generic;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Terminal;

namespace PQShell.Modern.Terminal.LaunchCloseTests
{
    public sealed class FakeConPtyHost : IConPtyHost
    {
        public int ProcessId { get; set; } = 31000;
        public bool IsRunning { get; private set; }
        public int? ExitCode { get; private set; }
        public int Columns { get; private set; } = 120;
        public int Rows { get; private set; } = 30;
        public string LastCommand { get; private set; } = string.Empty;
        public int CtrlCCount { get; private set; }
        public int TerminateCount { get; private set; }
        public bool ExitOnCtrlC { get; set; } = true;

        public event EventHandler<byte[]>? OutputReceived;
        public event EventHandler<int>? Exited;

        public void Start(ConPtyStartOptions options)
        {
            Columns = options.Columns;
            Rows = options.Rows;
            LastCommand = options.CommandLine;
            IsRunning = true;
        }

        public void WriteInput(byte[] data) { }
        public void WriteInput(string text) { }

        public void Resize(int columns, int rows)
        {
            Columns = columns;
            Rows = rows;
        }

        public void SendCtrlC()
        {
            CtrlCCount++;
            if (ExitOnCtrlC && IsRunning)
            {
                SimulateExit(0);
            }
        }

        public Task<bool> WaitForExitAsync(TimeSpan timeout, CancellationToken cancellationToken = default)
        {
            return Task.FromResult(!IsRunning);
        }

        public Task<bool> StopGracefullyAsync(TimeSpan gracefulTimeout, bool forceOnTimeout = false, CancellationToken cancellationToken = default)
        {
            SendCtrlC();
            if (IsRunning && forceOnTimeout)
            {
                Terminate(1);
                return Task.FromResult(false);
            }
            return Task.FromResult(!IsRunning);
        }

        public void Terminate(uint exitCode = 1)
        {
            TerminateCount++;
            if (IsRunning)
            {
                SimulateExit(unchecked((int)exitCode));
            }
        }

        public void SimulateExit(int exitCode)
        {
            IsRunning = false;
            ExitCode = exitCode;
            Exited?.Invoke(this, exitCode);
        }

        public void EmitOutput(string text)
        {
            OutputReceived?.Invoke(this, Encoding.UTF8.GetBytes(text));
        }

        public void Dispose()
        {
            IsRunning = false;
        }
    }

    public sealed class FakeClosePresenter : ISafeClosePromptPresenter
    {
        public SafeCloseAction NextAction { get; set; } = SafeCloseAction.Cancel;
        public List<SafeClosePromptRequest> Requests { get; } = new List<SafeClosePromptRequest>();

        public Task<SafeCloseAction> ShowPromptAsync(SafeClosePromptRequest request, CancellationToken cancellationToken = default)
        {
            Requests.Add(request);
            return Task.FromResult(NextAction);
        }
    }

    public sealed class FakeHostSessionEntry
    {
        public FileDoSessionRecord Record { get; set; } = new FileDoSessionRecord();
        public byte[] OutputBytes { get; set; } = Array.Empty<byte>();
        public List<long> OutputOffsets { get; } = new List<long>();
        public List<string> SentMessages { get; } = new List<string>();
        public int StopCount { get; set; }
    }

    public sealed class FakeFileDoClient : IFileDoSessionHostClient
    {
        private readonly object _lock = new object();
        private int _nextId = 1;

        public string? StateDirectoryOverride { get; set; }
        public bool ProbeOk { get; set; } = true;
        public string ProbeReason { get; set; } = string.Empty;
        public string ProbeError { get; set; } = string.Empty;
        public Exception? ProbeException { get; set; }
        public bool StartOk { get; set; } = true;
        public string StartReason { get; set; } = string.Empty;
        public string StartError { get; set; } = string.Empty;
        public Exception? StartException { get; set; }
        public bool ListOk { get; set; } = true;
        public bool HostRunning { get; set; } = true;
        public int ProbeCallCount { get; private set; }
        public int StartCallCount { get; private set; }
        public List<FileDoSessionStartRequest> StartRequests { get; } = new List<FileDoSessionStartRequest>();
        public List<string> StoppedSessionIds { get; } = new List<string>();
        public Dictionary<string, FakeHostSessionEntry> Sessions { get; } =
            new Dictionary<string, FakeHostSessionEntry>(StringComparer.Ordinal);

        public FileDoExeResolutionResult ResolveExecutable()
        {
            return ProbeOk
                ? new FileDoExeResolutionResult(true, @"C:\fake\filedo.exe", string.Empty, string.Empty)
                : new FileDoExeResolutionResult(false, string.Empty, ProbeReason, ProbeError);
        }

        public Task<FileDoSessionReadinessResult> ProbeReadinessAsync(
            string? profile = null,
            string? settingsPath = null,
            CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                ProbeCallCount++;
                if (ProbeException != null)
                {
                    throw ProbeException;
                }
                return Task.FromResult(new FileDoSessionReadinessResult(
                    ProbeOk,
                    ProbeOk ? @"C:\fake\filedo.exe" : string.Empty,
                    ProbeOk && HostRunning,
                    ProbeReason,
                    ProbeError));
            }
        }

        public Task<FileDoSessionListResult> ListSessionsAsync(
            bool includeAll = false,
            CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                if (!ListOk)
                {
                    return Task.FromResult(new FileDoSessionListResult { Ok = false, Reason = "host-disabled", Error = "disabled" });
                }
                var list = new List<FileDoSessionRecord>();
                foreach (FakeHostSessionEntry entry in Sessions.Values)
                {
                    list.Add(CloneRecord(entry.Record));
                }
                return Task.FromResult(new FileDoSessionListResult
                {
                    Ok = true,
                    HostRunning = HostRunning,
                    HostPid = 5500,
                    Sessions = list
                });
            }
        }

        public Task<FileDoSessionStatusResult> GetStatusAsync(
            string sessionId,
            CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                if (!Sessions.TryGetValue(sessionId, out FakeHostSessionEntry? entry))
                {
                    return Task.FromResult(new FileDoSessionStatusResult { Ok = false, Reason = "not-found" });
                }
                return Task.FromResult(new FileDoSessionStatusResult
                {
                    Ok = true,
                    Session = CloneRecord(entry.Record)
                });
            }
        }

        public Task<FileDoSessionStartResult> StartSessionAsync(
            FileDoSessionStartRequest request,
            CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                StartCallCount++;
                StartRequests.Add(request);
                if (StartException != null)
                {
                    throw StartException;
                }
                if (!StartOk)
                {
                    return Task.FromResult(new FileDoSessionStartResult
                    {
                        Ok = false,
                        Status = StartReason.Length > 0 ? StartReason : "error",
                        Reason = StartReason,
                        Error = StartError
                    });
                }

                string id = "fd-sess-" + (_nextId++);
                var record = new FileDoSessionRecord
                {
                    Id = id,
                    State = "working",
                    Profile = request.Profile,
                    Model = request.Model ?? string.Empty,
                    Title = request.Title ?? id,
                    WorkingDirectory = request.WorkingDirectory ?? string.Empty,
                    LogPath = @"C:\fake-logs\" + id + ".log",
                    StartedBy = request.Sender ?? "pqshell",
                    ProcessId = 60000 + _nextId
                };
                Sessions[id] = new FakeHostSessionEntry
                {
                    Record = record,
                    OutputBytes = Encoding.UTF8.GetBytes($"hello from {id}\r\n")
                };
                return Task.FromResult(new FileDoSessionStartResult
                {
                    Ok = true,
                    Status = "started",
                    Session = CloneRecord(record)
                });
            }
        }

        public Task<FileDoSessionOutputResult> ReadOutputAsync(
            string sessionId,
            long offset = 0,
            int maxBytes = 65536,
            string? follow = null,
            CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                if (!Sessions.TryGetValue(sessionId, out FakeHostSessionEntry? entry))
                {
                    return Task.FromResult(new FileDoSessionOutputResult { Ok = false, Id = sessionId, Reason = "not-found" });
                }
                entry.OutputOffsets.Add(offset);
                long start = Math.Clamp(offset, 0, entry.OutputBytes.LongLength);
                int count = (int)Math.Min(maxBytes > 0 ? maxBytes : entry.OutputBytes.Length, entry.OutputBytes.LongLength - start);
                string text = count > 0 ? Encoding.UTF8.GetString(entry.OutputBytes, (int)start, count) : string.Empty;
                long next = start + count;
                bool done = string.Equals(entry.Record.State, "ended", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(entry.Record.State, "failed", StringComparison.OrdinalIgnoreCase);
                return Task.FromResult(new FileDoSessionOutputResult
                {
                    Ok = true,
                    Id = sessionId,
                    Text = text,
                    Offset = start,
                    NextOffset = next,
                    TotalSize = entry.OutputBytes.LongLength,
                    Eof = next >= entry.OutputBytes.LongLength,
                    Done = done,
                    State = entry.Record.State,
                    LogPath = entry.Record.LogPath
                });
            }
        }

        public Task<FileDoSessionMessageResult> SendMessageAsync(
            string sessionId,
            string text,
            string? sender = null,
            CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                if (!Sessions.TryGetValue(sessionId, out FakeHostSessionEntry? entry))
                {
                    return Task.FromResult(new FileDoSessionMessageResult { Ok = false, Id = sessionId, Reason = "not-found" });
                }
                entry.SentMessages.Add(text);
                return Task.FromResult(new FileDoSessionMessageResult
                {
                    Ok = true,
                    Id = sessionId,
                    State = entry.Record.State,
                    DeliveryMode = "stdin-turn"
                });
            }
        }

        public Task<FileDoSessionInterruptResult> InterruptAsync(
            string sessionId,
            CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                return Task.FromResult(new FileDoSessionInterruptResult
                {
                    Ok = true,
                    Id = sessionId,
                    Supported = true,
                    State = "waiting_input"
                });
            }
        }

        public Task<FileDoSessionStopResult> StopSessionAsync(
            string sessionId,
            string? grace = null,
            CancellationToken cancellationToken = default)
        {
            lock (_lock)
            {
                if (!Sessions.TryGetValue(sessionId, out FakeHostSessionEntry? entry))
                {
                    return Task.FromResult(new FileDoSessionStopResult { Ok = false, Reason = "not-found" });
                }
                entry.StopCount++;
                StoppedSessionIds.Add(sessionId);
                entry.Record.State = "ended";
                entry.Record.ExitCode = 0;
                entry.Record.StopReason = "stopped";
                return Task.FromResult(new FileDoSessionStopResult
                {
                    Ok = true,
                    Session = CloneRecord(entry.Record)
                });
            }
        }

        public FakeHostSessionEntry AddLiveHostSession(string id, string title, string profile = "claude", string startedBy = "pqshell")
        {
            lock (_lock)
            {
                var entry = new FakeHostSessionEntry
                {
                    Record = new FileDoSessionRecord
                    {
                        Id = id,
                        State = "working",
                        Profile = profile,
                        Title = title,
                        WorkingDirectory = @"C:\work\demo",
                        LogPath = @"C:\fake-logs\" + id + ".log",
                        StartedBy = startedBy,
                        ProcessId = 61000 + _nextId++
                    },
                    OutputBytes = Encoding.UTF8.GetBytes($"output-{id}\r\n")
                };
                Sessions[id] = entry;
                return entry;
            }
        }

        public static Func<TerminalSessionStartRequest, CancellationToken, Task<TerminalSession>> CreateSessionLauncherDelegate(TerminalDeckRuntime runtime)
        {
            return async (req, ct) =>
            {
                TerminalSessionLaunchResult res = await runtime.LaunchSessionAsync(req, ct).ConfigureAwait(false);
                return res.Session;
            };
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

    $helperPath = Join-Path $scratch 'LaunchCloseTestHelpers.cs'
    [IO.File]::WriteAllText($helperPath, $helperSource, $utf8)
    $compilePaths.Add($helperPath)

    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    $refDlls = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')) + @($feSupport.AssemblyPath, $atomicSupport.AssemblyPath, [System.Security.Cryptography.ProtectedData].Assembly.Location) + $ekcSupport.ExtraRefs
    $null = Add-Type -Path $compilePaths.ToArray() -ReferencedAssemblies $refDlls -CompilerOptions @(
        '/define:PQSHELL_TERMINAL_CORE_ONLY',
        '/nullable:enable',
        '/warnaserror:CS0108,CS0162,CS0164,CS0168,CS0219,CS0414,CS0649,CS1998'
    )

    Run-Case '1. Static guards and wiring checks across launch routing and safe-close files' {
        $rxNet = [regex]::new('System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bSocket\b|\bNetworkStream\b')
        $rxHex = [regex]::new('"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        foreach ($path in @(
            (Join-Path $terminalRoot 'WorkerDeckLaunchPolicy.cs'),
            (Join-Path $terminalRoot 'TerminalDeckModule.cs'),
            (Join-Path $terminalRoot 'SafeCloseSessionDialog.cs'),
            (Join-Path $terminalRoot 'SessionDeckWindow.cs')
        )) {
            $raw = [IO.File]::ReadAllText($path)
            $code = Remove-CsComments $raw
            $name = [IO.Path]::GetFileName($path)
            Assert-That (-not $rxNet.IsMatch($code)) "Network API forbidden in $name"
            Assert-That (-not $rxHex.IsMatch($code)) "Raw hex color forbidden in $name"
            Assert-That ($raw -notmatch '\.\.\.') "Triple-dot ellipsis forbidden in $name"
        }

        $shellText = [IO.File]::ReadAllText((Join-Path $uiRoot 'ModernShellWindow.cs'))
        Assert-That ($shellText.Contains('private TerminalSessionLaunchResult LaunchDeckSession(')) 'ModernShellWindow missing LaunchDeckSession helper'
        Assert-That (([regex]::Matches($shellText, 'LaunchDeckSession\(startReq\)')).Count -eq 4) 'ModernShellWindow must route all 4 desktop Agent entry points through LaunchDeckSession'
        Assert-That ($shellText.Contains('SessionLauncherAsync = async (startReq, ct) =>')) 'ModernShellWindow must wire SessionLauncherAsync into SessionSkillRemoteHookAdapter'
        Assert-That ($shellText.Contains('window.Closing += OnMainWindowClosing;') -and $shellText.Contains('DetachHostSessionsForWindowClose(')) 'ModernShellWindow missing detach-aware OnMainWindowClosing handler'
        Assert-That ($shellText.Contains('HostLaunchFallback += OnTerminalHostLaunchFallback;')) 'ModernShellWindow missing HostLaunchFallback console logging'

        $hookText = [IO.File]::ReadAllText((Join-Path $bridgeRoot 'SessionSkillRemoteHookAdapter.cs'))
        Assert-That ($hookText.Contains('SessionLauncherAsync') -and $hookText.Contains('hostBacked = session.IsHostBacked')) 'SessionSkillRemoteHookAdapter missing host-aware launch hook or hostBacked response field'
        Assert-That (-not $hookText.Contains('FileDoSessionHost') -and -not $hookText.Contains('TerminalDeckModule') -and -not $hookText.Contains('WorkerDeckLaunchPolicy')) 'SessionSkillRemoteHookAdapter must stay decoupled from FileDO/Deck classes'
    }

    Run-Case '2. Host-first Agent and Worker launches register immediately and survive simulated PQShell restart' {
        $localHosts = [Collections.Generic.List[PQShell.Modern.Terminal.LaunchCloseTests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.LaunchCloseTests.FakeConPtyHost]::new()
            $localHosts.Add($h)
            return $h
        }
        $client = [PQShell.Modern.Terminal.LaunchCloseTests.FakeFileDoClient]::new()
        $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
        $syncOpts.EnableHostBackgroundPolling = $false
        $launchOpts = [PQShell.Modern.Terminal.FileDoHostLaunchOptions]::new()
        $launchOpts.EnableHostBackgroundPolling = $false

        $mgr1 = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $rt1 = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr1, $null, $null, $null, $null, $null, $null, $null, $null, $null, $client, $syncOpts, $false, $launchOpts)
        try {
            $agentReq = [PQShell.Modern.Terminal.TerminalSessionStartRequest]::new()
            $agentReq.ProjectKey = 'alpha'
            $agentReq.SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Agent
            $agentReq.Title = 'Agent Alpha'
            $agentReq.WorkingDirectory = 'C:\work\alpha'
            $agentReq.Prompt = 'Check status'
            $agentReq.Command = 'pwsh -Command echo hi'

            $agentRes = $rt1.LaunchSession($agentReq)
            Assert-That ($agentRes.UsedFileDoHost -and -not $agentRes.UsedFallback) 'Agent launch must use FileDO host when ready'
            Assert-That ($agentRes.Session.IsHostBacked -and $agentRes.Session.SessionId -ceq $agentRes.HostSessionId) 'Agent SessionId must match HostSessionId'
            Assert-That ($localHosts.Count -eq 0) 'Host-backed Agent launch must not spawn local ConPTY'
            Assert-That ($client.StartRequests[0].Profile -ceq 'claude' -and $client.StartRequests[0].Sender -ceq 'pqshell') 'Agent default profile/sender mismatch'

            $rt1.WorkerLaunchPolicy.SetHostWorkersInDeck($true)
            $workerReq = [PQShell.Modern.Terminal.WorkerDeckLaunchRequest]::ForPqWorker('C:\tools\pq.ps1', 'C:\work\beta', 'beta', 'beta:BET-0001')
            $workerRes = $rt1.LaunchWorker($workerReq)
            Assert-That ($workerRes.Launched -and $workerRes.UsedFileDoHost -and $workerRes.DeckSession.IsHostBacked) 'Worker launch in deck must use FileDO host when ready'
            Assert-That ($client.StartRequests[1].Profile -ceq 'single-pass-robot' -and $client.StartRequests[1].Sender -ceq 'pq-pqshell') 'Worker default profile/sender mismatch'

            # Subsequent sync must recognize both already-launched sessions without duplicating tabs.
            $syncRes1 = $rt1.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($syncRes1.Ok -and $syncRes1.AttachedCount -eq 0 -and $mgr1.Count -eq 2) 'Sync must not duplicate PQShell-launched host sessions'
        }
        finally {
            $rt1.Dispose()
            $mgr1.Dispose()
        }

        Assert-That ($client.StoppedSessionIds.Count -eq 0) 'Disposing PQShell runtime must detach without stopping host sessions'

        # Simulated PQShell restart: new runtime reattaches both sessions from byte offset 0.
        $mgr2 = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $rt2 = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr2, $null, $null, $null, $null, $null, $null, $null, $null, $null, $client, $syncOpts, $false, $launchOpts)
        try {
            $syncRes2 = $rt2.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($syncRes2.Ok -and $syncRes2.AttachedCount -eq 2 -and $mgr2.Count -eq 2) 'Restarted runtime must reattach both host sessions'
            Assert-That ($client.Sessions['fd-sess-1'].OutputOffsets[0] -eq 0) 'Restart reattach must replay from byte offset 0'
            Assert-That ($mgr2.GetSession('fd-sess-1').GetSnapshot().RecentChunks.Count -gt 0) 'Reattached session must preserve output'
            Assert-That ($mgr2.GetSession('fd-sess-2').Metadata.SessionType -eq [PQShell.Modern.Terminal.TerminalSessionType]::Worker) 'Worker session type must survive restart'
        }
        finally {
            $rt2.Dispose()
            $mgr2.Dispose()
        }
    }

    Run-Case '3. Automatic local ConPTY fallback with logged redacted reason on disabled/missing/old/refusing/faulting host' {
        $scenarios = @(
            @{ Name = 'launch-disabled'; Mode = 'disabled'; Expected = 'host-launch-disabled' },
            @{ Name = 'exe-missing'; Mode = 'probe-fail'; Reason = 'exe-missing'; Error = 'filedo.exe not found'; Expected = 'exe-missing' },
            @{ Name = 'too-old'; Mode = 'probe-fail'; Reason = 'too-old'; Error = 'no session verb'; Expected = 'too-old' },
            @{ Name = 'host-disabled'; Mode = 'probe-fail'; Reason = 'host-disabled'; Error = 'sessions disabled'; Expected = 'host-disabled' },
            @{ Name = 'slot-full'; Mode = 'start-fail'; Reason = 'slot-full'; Error = 'slot full with sk-secret1234567890'; Expected = 'slot-full' },
            @{ Name = 'unknown-profile'; Mode = 'start-fail'; Reason = 'unknown-profile'; Error = 'missing profile'; Expected = 'unknown-profile' },
            @{ Name = 'host-exception'; Mode = 'probe-throw'; Error = 'boom Bearer topsecrettoken123'; Expected = 'host-exception' }
        )

        foreach ($sc in $scenarios) {
            $localHosts = [Collections.Generic.List[PQShell.Modern.Terminal.LaunchCloseTests.FakeConPtyHost]]::new()
            $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
                $h = [PQShell.Modern.Terminal.LaunchCloseTests.FakeConPtyHost]::new()
                $localHosts.Add($h)
                return $h
            }
            $client = [PQShell.Modern.Terminal.LaunchCloseTests.FakeFileDoClient]::new()
            $logs = [Collections.Generic.List[string]]::new()
            $events = [Collections.Generic.List[PQShell.Modern.Terminal.TerminalSessionLaunchFallbackEventArgs]]::new()

            $launchOpts = [PQShell.Modern.Terminal.FileDoHostLaunchOptions]::new()
            $launchOpts.EnableHostBackgroundPolling = $false
            $launchOpts.FallbackLogger = [Action[string]]{ param($line) $logs.Add($line) }
            $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
            $syncOpts.EnableHostBackgroundPolling = $false

            if ($sc.Mode -eq 'disabled') {
                $launchOpts.Enabled = $false
            }
            elseif ($sc.Mode -eq 'probe-fail') {
                $client.ProbeOk = $false
                $client.ProbeReason = $sc.Reason
                $client.ProbeError = $sc.Error
            }
            elseif ($sc.Mode -eq 'start-fail') {
                $client.StartOk = $false
                $client.StartReason = $sc.Reason
                $client.StartError = $sc.Error
            }
            elseif ($sc.Mode -eq 'probe-throw') {
                $client.ProbeException = [InvalidOperationException]::new($sc.Error)
            }

            $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
            $rt = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr, $null, $null, $null, $null, $null, $null, $null, $null, $null, $client, $syncOpts, $false, $launchOpts)
            $rt.add_HostLaunchFallback([EventHandler[PQShell.Modern.Terminal.TerminalSessionLaunchFallbackEventArgs]]{ param($s, $e) $events.Add($e) })
            try {
                $req = [PQShell.Modern.Terminal.TerminalSessionStartRequest]::new()
                $req.ProjectKey = 'alpha'
                $req.SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Agent
                $req.Title = "Fallback $($sc.Name)"
                $req.Command = 'pwsh -Command echo ok'
                $req.EnvironmentVariables = [Collections.Generic.Dictionary[string, string]]::new()
                $req.EnvironmentVariables['API_KEY'] = 'MyVerySecretValue99'

                $res = $rt.LaunchSession($req)
                Assert-That ($res.UsedFallback -and -not $res.UsedFileDoHost -and -not $res.Session.IsHostBacked) "Scenario '$($sc.Name)' must fall back to local ConPTY"
                Assert-That ($res.FallbackReason -ceq $sc.Expected) "Scenario '$($sc.Name)' expected reason '$($sc.Expected)', got '$($res.FallbackReason)'"
                Assert-That ($localHosts.Count -eq 1 -and $res.Session.IsAlive) "Scenario '$($sc.Name)' must start exactly 1 local ConPTY host"
                Assert-That ($logs.Count -eq 1 -and $events.Count -eq 1) "Scenario '$($sc.Name)' must log fallback and raise HostLaunchFallback once"
                Assert-That (-not $logs[0].Contains('sk-secret1234567890') -and -not $logs[0].Contains('topsecrettoken123') -and -not $logs[0].Contains('MyVerySecretValue99')) "Scenario '$($sc.Name)' leaked secret in fallback log: $($logs[0])"
            }
            finally {
                $rt.Dispose()
                $mgr.Dispose()
            }
        }
    }

    Run-Case '4. Shell and Build sessions stay strictly local ConPTY without probing or starting on host' {
        $localHosts = [Collections.Generic.List[PQShell.Modern.Terminal.LaunchCloseTests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.LaunchCloseTests.FakeConPtyHost]::new()
            $localHosts.Add($h)
            return $h
        }
        $client = [PQShell.Modern.Terminal.LaunchCloseTests.FakeFileDoClient]::new()
        $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
        $syncOpts.EnableHostBackgroundPolling = $false
        $launchOpts = [PQShell.Modern.Terminal.FileDoHostLaunchOptions]::new()
        $launchOpts.EnableHostBackgroundPolling = $false

        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $rt = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr, $null, $null, $null, $null, $null, $null, $null, $null, $null, $client, $syncOpts, $false, $launchOpts)
        try {
            $shellReq = [PQShell.Modern.Terminal.TerminalSessionStartRequest]::new()
            $shellReq.ProjectKey = 'alpha'
            $shellReq.SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Shell
            $shellReq.Title = 'Local Shell'
            $shellReq.Command = 'pwsh'
            $shellRes = $rt.LaunchSession($shellReq)

            $buildReq = [PQShell.Modern.Terminal.TerminalSessionStartRequest]::new()
            $buildReq.ProjectKey = 'alpha'
            $buildReq.SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Build
            $buildReq.Title = 'Local Build'
            $buildReq.Command = 'dotnet build'
            $buildRes = $rt.LaunchSession($buildReq)

            Assert-That ($shellRes.LaunchMode -eq [PQShell.Modern.Terminal.TerminalSessionLaunchMode]::LocalConPty -and -not $shellRes.Session.IsHostBacked) 'Shell must stay local ConPTY'
            Assert-That ($buildRes.LaunchMode -eq [PQShell.Modern.Terminal.TerminalSessionLaunchMode]::LocalConPty -and -not $buildRes.Session.IsHostBacked) 'Build must stay local ConPTY'
            Assert-That ($localHosts.Count -eq 2) 'Both Shell and Build must spawn local ConPTY hosts'
            Assert-That ($client.ProbeCallCount -eq 0 -and $client.StartCallCount -eq 0) 'Shell/Build must never probe or start on FileDO host'
        }
        finally {
            $rt.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '5. RemoteBridge LaunchSessionAsync routes Agent/Worker to host with fallback while Shell/Build stay local' {
        $localHosts = [Collections.Generic.List[PQShell.Modern.Terminal.LaunchCloseTests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.LaunchCloseTests.FakeConPtyHost]::new()
            $localHosts.Add($h)
            return $h
        }
        $client = [PQShell.Modern.Terminal.LaunchCloseTests.FakeFileDoClient]::new()
        $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
        $syncOpts.EnableHostBackgroundPolling = $false
        $launchOpts = [PQShell.Modern.Terminal.FileDoHostLaunchOptions]::new()
        $launchOpts.EnableHostBackgroundPolling = $false

        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $rt = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr, $null, $null, $null, $null, $null, $null, $null, $null, $null, $client, $syncOpts, $false, $launchOpts)
        $hub = [PQShell.Modern.RemoteBridge.RemoteStreamHub]::new()
        $mirror = [PQShell.Modern.RemoteBridge.TerminalMirrorStreamAdapter]::new($hub)
        $hookOpts = [PQShell.Modern.RemoteBridge.SessionSkillRemoteHookOptions]::new()
        $hookOpts.PortfolioRoot = $scratch
        $hookOpts.SessionLauncherAsync = [PQShell.Modern.Terminal.LaunchCloseTests.FakeFileDoClient]::CreateSessionLauncherDelegate($rt)
        $adapter = [PQShell.Modern.RemoteBridge.SessionSkillRemoteHookAdapter]::new($mgr, $mirror, $hub, $null, $hookOpts)
        try {
            $argsAgent = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
            $argsAgent['runtime'] = 'claude'
            $argsAgent['prompt'] = 'Inspect ticket'
            $r1 = $adapter.LaunchSessionAsync('alpha', $argsAgent).GetAwaiter().GetResult()
            Assert-That ($r1.Outcome -eq [PQShell.Modern.RemoteBridge.RemoteOutcome]::Done) "Remote agent launch failed: $($r1.Reason)"
            $j1 = $r1.DataJson | ConvertFrom-Json
            Assert-That ($j1.hostBacked -eq $true -and -not [string]::IsNullOrWhiteSpace($j1.hostSessionId)) 'Remote agent launch must report hostBacked=true'

            $argsRobot = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
            $argsRobot['runtime'] = 'single-pass-robot'
            $r2 = $adapter.LaunchSessionAsync('alpha', $argsRobot).GetAwaiter().GetResult()
            Assert-That ($r2.Outcome -eq [PQShell.Modern.RemoteBridge.RemoteOutcome]::Done) "Remote worker launch failed: $($r2.Reason)"
            $j2 = $r2.DataJson | ConvertFrom-Json
            Assert-That ($j2.hostBacked -eq $true -and $j2.sessionType -ceq 'worker') 'Remote worker launch must be host-backed worker'

            # Host disabled -> remote launch falls back cleanly to local ConPTY.
            $client.ProbeOk = $false
            $client.ProbeReason = 'host-disabled'
            $r3 = $adapter.LaunchSessionAsync('alpha', $argsAgent).GetAwaiter().GetResult()
            Assert-That ($r3.Outcome -eq [PQShell.Modern.RemoteBridge.RemoteOutcome]::Done) "Remote fallback launch failed: $($r3.Reason)"
            $j3 = $r3.DataJson | ConvertFrom-Json
            Assert-That ($j3.hostBacked -eq $false -and $localHosts.Count -eq 1) 'Remote fallback must run on local ConPTY'

            # RunSkillAsync opens a local Shell console without hitting host.
            $probeBefore = $client.ProbeCallCount
            $rSkill = $adapter.RunSkillAsync('spec-draft', [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase), $null).GetAwaiter().GetResult()
            Assert-That ($rSkill.Outcome -eq [PQShell.Modern.RemoteBridge.RemoteOutcome]::Done -and $client.ProbeCallCount -eq $probeBefore) "RunSkillAsync failed or hit host: $($rSkill.Reason)"
        }
        finally {
            $adapter.Dispose()
            $mirror.Dispose()
            $rt.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '6. Host-backed single-tab safe-close: Detach vs isolated Stop vs Cancel' {
        $client = [PQShell.Modern.Terminal.LaunchCloseTests.FakeFileDoClient]::new()
        $null = $client.AddLiveHostSession('hs-1', 'Host One')
        $null = $client.AddLiveHostSession('hs-2', 'Host Two')
        $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
        $syncOpts.EnableHostBackgroundPolling = $false
        $launchOpts = [PQShell.Modern.Terminal.FileDoHostLaunchOptions]::new()
        $launchOpts.EnableHostBackgroundPolling = $false

        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new()
        $rt = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr, $null, $null, $null, $null, $null, $null, $null, $null, $null, $client, $syncOpts, $false, $launchOpts)
        $coord = [PQShell.Modern.Terminal.SafeCloseSessionCoordinator]::new()
        $presenter = [PQShell.Modern.Terminal.LaunchCloseTests.FakeClosePresenter]::new()
        $A = [PQShell.Modern.Terminal.SafeCloseAction]
        try {
            $null = $rt.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($mgr.Count -eq 2 -and $rt.DeckController.TabCount -eq 2) 'Expected 2 synced host tabs'

            # Null presenter fails closed with zero stops.
            $rNull = $coord.GuardCloseTabAsync($rt.DeckController, 'hs-1', $null).GetAwaiter().GetResult()
            Assert-That ($rNull.RequiresPrompt -and $rNull.ChosenAction -eq $A::Cancel -and -not $rNull.AllowCloseUi -and $client.StoppedSessionIds.Count -eq 0) 'Null presenter must fail closed for host tab'

            # Cancel presents exact 3 host choices (Detach default, Stop destructive, Cancel).
            $presenter.NextAction = $A::Cancel
            $rCancel = $coord.GuardCloseTabAsync($rt.DeckController, 'hs-1', $presenter).GetAwaiter().GetResult()
            $req = $presenter.Requests[0]
            $captions = @($req.Choices | ForEach-Object { $_.Caption })
            Assert-That (($captions -join '|') -ceq 'Detach (leave running in FileDO host)|Stop this session|Cancel') "Unexpected host choice captions: $($captions -join '|')"
            Assert-That ($req.Choices[0].IsDefault -and $req.Choices[1].IsDestructive -and $req.Choices[2].IsCancel) 'Host choice flags mismatch'
            Assert-That (-not $rCancel.AllowCloseUi -and $client.StoppedSessionIds.Count -eq 0) 'Cancel must keep host tab open without stopping'

            # Detach closes tab UI without calling filedo session stop.
            $presenter.NextAction = $A::DetachFromHost
            $rDetach = $coord.GuardCloseTabAsync($rt.DeckController, 'hs-1', $presenter).GetAwaiter().GetResult()
            Assert-That ($rDetach.AllowCloseUi -and $rDetach.DetachedCount -eq 1 -and $client.StoppedSessionIds.Count -eq 0 -and $mgr.GetSession('hs-1').IsAlive) 'Detach must close tab UI without stopping host session'

            # StopHostSession calls stop on ONLY hs-2, leaving hs-1 untouched and alive.
            $presenter.NextAction = $A::StopHostSession
            $rStop = $coord.GuardCloseTabAsync($rt.DeckController, 'hs-2', $presenter).GetAwaiter().GetResult()
            Assert-That ($rStop.AllowCloseUi -and $rStop.StoppedGracefullyCount -eq 1) 'StopHostSession must stop targeted host session'
            Assert-That ($client.StoppedSessionIds.Count -eq 1 -and $client.StoppedSessionIds[0] -ceq 'hs-2') 'StopHostSession must stop ONLY hs-2'
            Assert-That ($client.Sessions['hs-1'].StopCount -eq 0 -and $mgr.GetSession('hs-1').IsAlive) 'Sibling host session hs-1 must remain alive'
        }
        finally {
            $rt.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '7. Window-close safe-close: host-only detaches silently; mixed guards local only; local-only unchanged' {
        $localHosts = [Collections.Generic.List[PQShell.Modern.Terminal.LaunchCloseTests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.LaunchCloseTests.FakeConPtyHost]::new()
            $localHosts.Add($h)
            return $h
        }
        $client = [PQShell.Modern.Terminal.LaunchCloseTests.FakeFileDoClient]::new()
        $null = $client.AddLiveHostSession('hw-1', 'Host Window 1')
        $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
        $syncOpts.EnableHostBackgroundPolling = $false
        $launchOpts = [PQShell.Modern.Terminal.FileDoHostLaunchOptions]::new()
        $launchOpts.EnableHostBackgroundPolling = $false

        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $rt = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr, $null, $null, $null, $null, $null, $null, $null, $null, $null, $client, $syncOpts, $false, $launchOpts)
        $coord = [PQShell.Modern.Terminal.SafeCloseSessionCoordinator]::new()
        $presenter = [PQShell.Modern.Terminal.LaunchCloseTests.FakeClosePresenter]::new()
        $A = [PQShell.Modern.Terminal.SafeCloseAction]
        try {
            # Host-backed-only deck: no confirmation prompt, detach without stopping.
            $null = $rt.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            Assert-That (-not $coord.RequiresConfirmationForDeck($rt.DeckController)) 'Host-only deck must not prompt on window close'
            $rHostOnly = $coord.GuardCloseDeckWindowAsync($rt.DeckController, $presenter).GetAwaiter().GetResult()
            Assert-That ((-not $rHostOnly.RequiresPrompt) -and $rHostOnly.AllowCloseUi -and $rHostOnly.DetachedCount -eq 1 -and $client.StoppedSessionIds.Count -eq 0 -and $presenter.Requests.Count -eq 0) 'Host-only deck close must detach silently with zero stops'

            # Mixed deck: host-backed + running local Shell -> prompt guards local only; StopGracefully stops local only and detaches host.
            $shellReq = [PQShell.Modern.Terminal.TerminalSessionStartRequest]::new()
            $shellReq.SessionId = 'local-sh-1'
            $shellReq.ProjectKey = 'alpha'
            $shellReq.SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Shell
            $shellReq.Title = 'Local Shell'
            $shellReq.Command = 'pwsh'
            $sh = $rt.LaunchSession($shellReq).Session
            Assert-That ($coord.RequiresConfirmationForDeck($rt.DeckController)) 'Mixed deck with running local shell must prompt on window close'

            $presenter.NextAction = $A::StopGracefully
            $rMixed = $coord.GuardCloseDeckWindowAsync($rt.DeckController, $presenter, [TimeSpan]::FromMilliseconds(500)).GetAwaiter().GetResult()
            Assert-That ($rMixed.RequiresPrompt -and $rMixed.AllowCloseUi -and $rMixed.StoppedGracefullyCount -eq 1 -and $rMixed.DetachedCount -eq 1) 'Mixed StopGracefully must stop local and detach host'
            Assert-That (-not $sh.IsAlive -and $localHosts[0].CtrlCCount -eq 1) 'Mixed StopGracefully must stop local ConPTY shell'
            Assert-That ($client.StoppedSessionIds.Count -eq 0 -and $mgr.GetSession('hw-1').IsAlive) 'Mixed window close must NEVER stop host-backed session'

            # Local-only deck preserves exact 4 standard choices and Terminate behavior.
            $buildReq = [PQShell.Modern.Terminal.TerminalSessionStartRequest]::new()
            $buildReq.SessionId = 'local-bld-1'
            $buildReq.ProjectKey = 'alpha'
            $buildReq.SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Build
            $buildReq.Title = 'Local Build'
            $buildReq.Command = 'build'
            $bld = $rt.LaunchSession($buildReq).Session

            $stdCaptions = @([PQShell.Modern.Terminal.SafeCloseSessionCoordinator]::StandardChoices | ForEach-Object { $_.Caption })
            Assert-That (($stdCaptions -join '|') -ceq 'Keep running in background|Stop gracefully|Terminate|Cancel') 'Local StandardChoices must stay unchanged'
            $presenter.NextAction = $A::Terminate
            $rLocal = $coord.GuardCloseDeckWindowAsync($rt.DeckController, $presenter).GetAwaiter().GetResult()
            Assert-That ($rLocal.RequiresPrompt -and $rLocal.TerminatedCount -eq 1 -and -not $bld.IsAlive) 'Local Terminate must kill local build session'
        }
        finally {
            $rt.Dispose()
            $mgr.Dispose()
        }
    }
}
finally {
    if ($null -eq $savedDisable) { Remove-Item Env:\PQSHELL_FILEDO_DISABLE -ErrorAction SilentlyContinue }
    else { $env:PQSHELL_FILEDO_DISABLE = $savedDisable }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "pqshell-filedo-launch-and-close: $run case(s), $passed passed, $failed failed"
if ($failed -ne 0) { exit 1 }
exit 0
