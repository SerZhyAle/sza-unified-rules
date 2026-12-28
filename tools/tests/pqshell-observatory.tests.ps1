#requires -Version 7.0
# CANONR-1006 / CANONR-1009 (children 1-2/5 of CANONR-0936): PQShell observatory models, ring buffer, transcript locators,
# parsers, stall/thrash detector, coordinator, 10-minute finished retention, empty-state diagnosis, and IWorkerObservatoryFeed.
# CANONR-1012 (child 3/5): theme adapter tokens and badges, sticky feed scroll pause/resume under bursts, concise/raw text,
# category filter, card text, stop/halt delegation. WorkerCardControl.cs is the only WPF file here and is checked statically.
# CANONR-1014 (child 4/5): responsive grid calculator (1..8+ workers, narrow/wide/secondary/DPI), decoupled navigation hooks,
# expanded inspector search/filtering/scrollback preservation, recently finished strip & collapse toggle, calm empty state
# (all 4 reasons), view-state transitions, and static checks for the 4 new WPF control files.
# CANONR-1017 (child 5/5): ModernUiStateStore Observatory defaults/normalization/round-trip, WorkerObservatoryPanelModule
# registration & tear-off spec, ModernShellWindow hooks & read-only feed, glyphs, F1 help anchors, and full W2/W3/W8 guard.
# CANONR-1396: WorkerObservatory single-pass (-MaxTickets 1) and drain (-Drain) start modes - hook routing, shell wiring,
# compact bar commands, and header bar-entry cap.
# All Observatory and Data model sources are pure .NET, so this suite compiles them with Add-Type, no WPF and no dotnet build.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$dataSrc = Join-Path $root 'tools/harness/portfolio/gui/modern/Data'
$src = Join-Path $root 'tools/harness/portfolio/gui/modern/Observatory'
$script:failed = 0
function Assert-Case([string]$Name, [bool]$Ok) {
    if ($Ok) { "PASS $Name" } else { "FAIL $Name"; $script:failed++ }
}

$sourcePaths = @(
    (Join-Path $root 'tools/harness/portfolio/gui/modern/State/ModernUiState.cs'),
    (Join-Path $dataSrc 'PortfolioModels.cs'),
    (Join-Path $dataSrc 'PqCheckout.cs'),
    (Join-Path $dataSrc 'IPortfolioDataService.cs'),
    (Join-Path $src 'ObservatoryModels.cs'),
    (Join-Path $src 'TranscriptFileLocator.cs'),
    (Join-Path $src 'StructuredTranscriptParser.cs'),
    (Join-Path $src 'WorkerStallDetector.cs'),
    (Join-Path $src 'WorkerObservatoryCoordinator.cs'),
    (Join-Path $root 'tools/harness/portfolio/gui/modern/Surfaces/IRichSurfaceHost.cs'),
    (Join-Path $src 'ObservatoryThemeAdapter.cs'),
    (Join-Path $src 'StickyActivityFeedController.cs'),
    (Join-Path $src 'ObservatoryGridLayoutCalculator.cs'),
    (Join-Path $src 'ObservatoryNavigationHooks.cs'),
    (Join-Path $src 'ObservatorySurfaceControllers.cs')
)
$refs = @(
    'System.Text.Json', 'System.Text.RegularExpressions', 'System.Collections', 'System.Linq',
    'System.Runtime', 'System.Memory', 'System.Text.Encoding.Extensions', 'System.Collections.Concurrent',
    'System.Threading', 'System.Threading.Tasks', 'System.Runtime.Extensions', 'System.IO.FileSystem',
    'System.Console', 'System.ObjectModel', 'netstandard'
)
$tmp = Join-Path $root "temp/pqshell-observatory-$PID"
$null = New-Item -ItemType Directory -Force $tmp

$fakeSource = @'
#nullable enable
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;

namespace PQShell.Modern.Observatory.Tests
{
    public sealed class SnapshotRecorder
    {
        public int Count;
        public long LastSequence;
        public void OnUpdated(object? sender, ObservatorySnapshotEventArgs e)
        {
            Interlocked.Increment(ref Count);
            Interlocked.Exchange(ref LastSequence, e.Snapshot.Sequence);
        }
    }

    public sealed class StopRecorder : IWorkerStopSink
    {
        public List<WorkerStopRequest> Requests { get; } = new List<WorkerStopRequest>();
        public void RequestStop(WorkerStopRequest request) { Requests.Add(request); }
    }

    public sealed class BoolRecorder
    {
        public List<bool> Values { get; } = new List<bool>();
        public void Record(bool value) { Values.Add(value); }
    }

    public sealed class JumpHookRecorder
    {
        public List<string> Calls { get; } = new List<string>();
        public bool PrimaryHandles { get; set; } = true;
        public bool FallbackHandles { get; set; } = true;

        public ObservatoryJumpResult PrimaryWorkbench(ObservatoryJumpTarget t)
        {
            Calls.Add("primary:workbench:" + t.TargetKey);
            return PrimaryHandles ? ObservatoryJumpResult.Success("wb ok") : ObservatoryJumpResult.Unavailable("wb off");
        }

        public ObservatoryJumpResult FallbackSpec(ObservatoryJumpTarget t)
        {
            Calls.Add("fallback:spec:" + t.TargetKey);
            return FallbackHandles ? ObservatoryJumpResult.Fallback("spec ok") : ObservatoryJumpResult.Unavailable("spec off");
        }

        public ObservatoryJumpResult PrimaryDiff(ObservatoryJumpTarget t)
        {
            Calls.Add("primary:diff:" + t.TargetKey);
            return PrimaryHandles ? ObservatoryJumpResult.Success("diff ok") : ObservatoryJumpResult.Unavailable("diff off");
        }

        public ObservatoryJumpResult FallbackDiff(ObservatoryJumpTarget t)
        {
            Calls.Add("fallback:diff:" + t.TargetKey);
            return FallbackHandles ? ObservatoryJumpResult.Fallback("diff fb ok") : ObservatoryJumpResult.Unavailable("diff fb off");
        }

        public ObservatoryJumpResult PrimaryWorkspace(ObservatoryJumpTarget t)
        {
            Calls.Add("primary:workspace:" + t.TargetKey);
            return PrimaryHandles ? ObservatoryJumpResult.Success("ws ok") : ObservatoryJumpResult.Unavailable("ws off");
        }

        public ObservatoryJumpResult PrimaryStart(ObservatoryJumpTarget? t)
        {
            Calls.Add("primary:start:" + (t?.TargetKey ?? "any"));
            return PrimaryHandles ? ObservatoryJumpResult.Success("start ok") : ObservatoryJumpResult.Unavailable("start off");
        }

        public ObservatoryJumpResult PrimarySinglePass(ObservatoryJumpTarget? t)
        {
            Calls.Add("primary:single-pass:" + (t?.TargetKey ?? "any"));
            return PrimaryHandles ? ObservatoryJumpResult.Success("single-pass ok") : ObservatoryJumpResult.Unavailable("single-pass off");
        }

        public ObservatoryJumpResult PrimaryDrain(ObservatoryJumpTarget? t)
        {
            Calls.Add("primary:drain:" + (t?.TargetKey ?? "any"));
            return PrimaryHandles ? ObservatoryJumpResult.Success("drain ok") : ObservatoryJumpResult.Unavailable("drain off");
        }

        public ObservatoryJumpResult FallbackStartAny(ObservatoryJumpTarget? t)
        {
            Calls.Add("fallback:start:" + (t?.TargetKey ?? "any"));
            return FallbackHandles ? ObservatoryJumpResult.Fallback("start fb ok") : ObservatoryJumpResult.Unavailable("start fb off");
        }
    }

    public sealed class FakeClock
    {
        public DateTimeOffset Now { get; set; }
        public FakeClock(DateTimeOffset start) { Now = start; }
        public DateTimeOffset GetNow() => Now;
        public void Advance(TimeSpan delta) { Now = Now + delta; }
    }

    public sealed class FakePortfolioDataService : IPortfolioDataService
    {
        public string PortfolioRoot { get; set; } = "";
        public string DataSourceName => "fake";
        public List<PortfolioRepoItem> Repos { get; } = new List<PortfolioRepoItem>();
        public PortfolioQueueSnapshot Queue { get; set; } = new PortfolioQueueSnapshot();
        public List<PortfolioWorkerItem> Workers { get; } = new List<PortfolioWorkerItem>();
        public List<PortfolioPassItem> RecentPasses { get; } = new List<PortfolioPassItem>();
        public List<PortfolioProviderItem> Providers { get; } = new List<PortfolioProviderItem>();
        public PortfolioStopState StopState { get; set; } = new PortfolioStopState();
        public TaskCompletionSource<bool>? WorkerGate { get; set; }
        public int PollWorkerCalls;
        public int MutationCalls;

        public Task<PortfolioSnapshot> GetSnapshotAsync(int recentPassLimit = 30, CancellationToken ct = default) =>
            Task.FromResult(new PortfolioSnapshot
            {
                PortfolioRoot = PortfolioRoot,
                DataSourceName = DataSourceName,
                Repositories = Repos.ToArray(),
                Queue = Queue,
                Workers = Workers.ToArray(),
                RecentPasses = RecentPasses.ToArray(),
                Providers = Providers.ToArray(),
                StopState = StopState,
            });

        public Task<IReadOnlyList<PortfolioRepoItem>> GetRepositoriesAsync(CancellationToken ct = default) =>
            Task.FromResult<IReadOnlyList<PortfolioRepoItem>>(Repos.ToArray());

        public Task<PortfolioQueueSnapshot> GetQueueAsync(CancellationToken ct = default) =>
            Task.FromResult(Queue);

        public async Task<IReadOnlyList<PortfolioWorkerItem>> GetWorkersAsync(CancellationToken ct = default)
        {
            Interlocked.Increment(ref PollWorkerCalls);
            var gate = WorkerGate;
            if (gate != null) await gate.Task.ConfigureAwait(false);
            return Workers.ToArray();
        }

        public Task<IReadOnlyList<PortfolioPassItem>> GetRecentPassesAsync(int count = 30, CancellationToken ct = default) =>
            Task.FromResult<IReadOnlyList<PortfolioPassItem>>(RecentPasses.ToArray());

        public Task<IReadOnlyList<PortfolioProviderItem>> GetProvidersAsync(CancellationToken ct = default) =>
            Task.FromResult<IReadOnlyList<PortfolioProviderItem>>(Providers.ToArray());

        public Task<PortfolioStopState> GetStopStateAsync(CancellationToken ct = default) =>
            Task.FromResult(StopState);

        public Task<PortfolioReleasesSnapshot> GetReleasesAsync(bool probe = false, CancellationToken ct = default) =>
            Task.FromResult(new PortfolioReleasesSnapshot { Ok = true });

        public Task<PortfolioDryRunSnapshot> RunDryRunPreviewAsync(CancellationToken ct = default) =>
            Task.FromResult(new PortfolioDryRunSnapshot { Ok = true });

        private Task<PortfolioCliResult> RecordMutation()
        {
            Interlocked.Increment(ref MutationCalls);
            return Task.FromResult(new PortfolioCliResult { ExitCode = 0 });
        }

        public Task<PortfolioCliResult> PauseAsync(CancellationToken ct = default) => RecordMutation();
        public Task<PortfolioCliResult> ResumeAsync(CancellationToken ct = default) => RecordMutation();
        public Task<PortfolioCliResult> StopAsync(string? level = null, string? targetKind = null, string? target = null, CancellationToken ct = default) => RecordMutation();
        public Task<PortfolioCliResult> HoldRepositoryAsync(string repoKey, bool hold, CancellationToken ct = default) => RecordMutation();
        public Task<PortfolioCliResult> HoldTargetAsync(string target, bool hold, CancellationToken ct = default) => RecordMutation();
        public Task<PortfolioCliResult> PinTicketAsync(string repoKey, string ticketId, bool pin, CancellationToken ct = default) => RecordMutation();
        public Task<PortfolioCliResult> ArrangeQueueAsync(CancellationToken ct = default) => RecordMutation();
        public Task<PortfolioCliResult> RankProjectsAsync(IReadOnlyList<string> orderedRepoKeys, CancellationToken ct = default) => RecordMutation();
        public Task<PortfolioCliResult> RunTicketNowAsync(string target, CancellationToken ct = default) => RecordMutation();
        public Task<PortfolioCliResult> SyncQueueAsync(CancellationToken ct = default) => RecordMutation();
        public Task<PortfolioCliResult> DraftSpecAsync(DraftSpecRequest request, CancellationToken ct = default) => RecordMutation();
        public Task<PortfolioCliResult> UpdateTicketStatusAsync(string repoKey, string ticketId, string newStatus, string? statusNote = null, string? expectedStatus = null, CancellationToken ct = default) => RecordMutation();
        public Task<PortfolioCliResult> RunPqCommandAsync(IReadOnlyList<string> arguments, CancellationToken ct = default) => RecordMutation();
        public string? FindTicketSpecPath(string repoKey, string ticketId) => null;
        public string? GetProjectTicketQueuePath(string repoKey) => null;
        public string? GetProjectReleaseNotesPath(PortfolioReleaseRepoItem releaseRepo) => null;
    }
}
'@
$fakeCsPath = Join-Path $tmp 'FakePortfolioDataService.cs'
[IO.File]::WriteAllText($fakeCsPath, $fakeSource)

$savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
$env:PQSHELL_FILEDO_DISABLE = '1'
. (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
$feSupport = Get-PqFileEngineTestSupport -RepoRoot $root -ScratchDir $tmp
. (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
$atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $root
Add-Type -Path ($sourcePaths + @($feSupport.BridgeSourcePath, $fakeCsPath)) -ReferencedAssemblies ($refs + $feSupport.ExtraRefs + $atomicSupport.ExtraRefs) -IgnoreWarnings
$ns = 'PQShell.Modern.Observatory'
function J($o) { $o | ConvertTo-Json -Compress -Depth 12 }
function Entry([string]$Kind, [string]$Summary, [bool]$Err = $false) {
    $e = [PQShell.Modern.Observatory.WorkerActivityEntry]::new()
    return $e
}

try {
    # ---- ring buffer ----
    $rb = [PQShell.Modern.Observatory.WorkerActivityRingBuffer]::new(3)
    1..5 | ForEach-Object {
        $rb.Add([PQShell.Modern.Observatory.WorkerActivityEntry]@{ Summary = "e$_"; IsError = ($_ % 2 -eq 0) })
    }
    $snap = $rb.Snapshot()
    Assert-Case 'ring: capped at capacity, oldest out' ($rb.Count -eq 3 -and $rb.Capacity -eq 3 -and $snap[0].Summary -ceq 'e3' -and $snap[2].Summary -ceq 'e5')
    Assert-Case 'ring: total added and error window' ($rb.TotalAdded -eq 5 -and $rb.ErrorCount -eq 1)
    Assert-Case 'ring: snapshot max keeps newest' ($rb.Snapshot(2).Count -eq 2 -and $rb.Snapshot(2)[0].Summary -ceq 'e4')
    $rb.Clear()
    Assert-Case 'ring: clear' ($rb.Count -eq 0 -and $rb.ErrorCount -eq 0)
    $bad = $false; try { [void][PQShell.Modern.Observatory.WorkerActivityRingBuffer]::new(0) } catch { $bad = $true }
    Assert-Case 'ring: capacity below 1 refused' $bad
    Assert-Case 'models: enums complete' (([Enum]::GetNames([PQShell.Modern.Observatory.WorkerActivityKind]) -join ',') -ceq 'AgentNote,FileRead,FileEdit,CommandRun,TestOutcome,ToolError,Heartbeat,StageChange' -and ([Enum]::GetNames([PQShell.Modern.Observatory.ObservatoryEmptyReason]) -join ',') -ceq 'Idle,Paused,Stopped,ProviderLimit')

    # ---- incremental tail ----
    $f = Join-Path $tmp 'tail.jsonl'
    [IO.File]::WriteAllText($f, "{`"a`":1}`n{`"a`":2}`n{`"a`":")
    $tr = [PQShell.Modern.Observatory.JsonlTailReader]::new()
    $l1 = @($tr.ReadNewLines($f))
    Assert-Case 'tail: complete lines only, partial carried' ($l1.Count -eq 2 -and $tr.CarryBytes -eq 5)
    $off = $tr.Offset
    [IO.File]::AppendAllText($f, "3}`n{`"a`":4}`n")
    $l2 = @($tr.ReadNewLines($f))
    Assert-Case 'tail: carry joined, no re-read from byte 0' ($l2.Count -eq 2 -and $l2[0] -ceq '{"a":3}' -and $tr.Offset -gt $off)
    Assert-Case 'tail: nothing new gives nothing' (@($tr.ReadNewLines($f)).Count -eq 0)
    [IO.File]::WriteAllText($f, "{`"b`":1}`n")
    $l3 = @($tr.ReadNewLines($f))
    Assert-Case 'tail: truncation resets to byte 0' ($tr.WasTruncated -and $l3.Count -eq 1 -and $l3[0] -ceq '{"b":1}')
    $fs = [IO.File]::Open($f, 'Open', 'Write', 'ReadWrite')
    try { $held = @($tr.ReadNewLines($f)).Count -eq 0 } finally { $fs.Dispose() }
    Assert-Case 'tail: reads a file the writer still holds open' $held

    # ---- Claude parsing ----
    $prices = Join-Path $tmp 'model-prices.json'
    Set-Content -LiteralPath $prices -Value (J @{ priceAsOf = 'x'; models = @{ 'claude-sonnet-5' = @{ input = 2; output = 10; cacheRead = 0.2; cacheWrite5m = 2.5; cacheWrite1h = 4 }; 'claude-sonnet-5-5' = @{ input = 2; output = 10; cacheRead = 0.1; cacheWrite5m = 2.5; cacheWrite1h = 4 }; 'gpt-6' = @{ input = 2; output = 10; cacheRead = 0.1 } } })
    $pr = [PQShell.Modern.Observatory.ModelPrices]::TryLoad($prices)
    Assert-Case 'prices: load and longest prefix wins' ($null -ne $pr -and $pr.Count -eq 3 -and $pr.Cost('claude-sonnet-5-5-20261201', 0, 0, 1000000, 0, 0, 0) -eq [decimal]0.1)
    Assert-Case 'prices: missing file gives null, unknown model gives null' ($null -eq [PQShell.Modern.Observatory.ModelPrices]::TryLoad((Join-Path $tmp 'nope.json')) -and $null -eq $pr.Cost('mystery', 1, 1, 0, 0, 0, 0))

    $K = [PQShell.Modern.Observatory.WorkerActivityKind]
    $claude = [PQShell.Modern.Observatory.StructuredTranscriptParser]::new([PQShell.Modern.Observatory.TranscriptKind]::Claude, $pr)
    $recs = @(
        @{ type = 'assistant'; timestamp = '2026-12-25T10:00:00Z'; message = @{ id = 'm1'; model = 'claude-sonnet-5-5'; usage = @{ input_tokens = 1000000; output_tokens = 0 }; content = @(@{ type = 'text'; text = "Plan the fix`nin two steps" }) } }
        @{ type = 'assistant'; timestamp = '2026-12-25T10:00:01Z'; message = @{ id = 'm1'; model = 'claude-sonnet-5-5'; usage = @{ input_tokens = 1000000; output_tokens = 100000 }; content = @(@{ type = 'tool_use'; id = 't1'; name = 'Read'; input = @{ file_path = 'a/b.cs' } }) } }
        @{ type = 'assistant'; timestamp = '2026-12-25T10:00:02Z'; message = @{ id = 'm2'; model = 'claude-sonnet-5-5'; content = @(@{ type = 'tool_use'; id = 't2'; name = 'Edit'; input = @{ file_path = 'a/b.cs'; old_string = 'x'; new_string = 'y' } }) } }
        @{ type = 'assistant'; timestamp = '2026-12-25T10:00:03Z'; message = @{ id = 'm3'; model = 'claude-sonnet-5-5'; content = @(@{ type = 'tool_use'; id = 't3'; name = 'Bash'; input = @{ command = 'pwsh -File tools/tests/x.tests.ps1' } }, @{ type = 'tool_use'; id = 't4'; name = 'Bash'; input = @{ command = 'rm nothing' } }) } }
        @{ type = 'user'; timestamp = '2026-12-25T10:00:04Z'; message = @{ content = @(@{ type = 'tool_result'; tool_use_id = 't3'; content = "PASS a`nFAIL b"; is_error = $false }, @{ type = 'tool_result'; tool_use_id = 't4'; content = 'no such file'; is_error = $true }) } }
    )
    $got = [Collections.Generic.List[object]]::new()
    foreach ($r in $recs) { foreach ($e in $claude.ParseLine((J $r))) { $got.Add($e) } }
    $kinds = ($got | ForEach-Object { $_.Kind.ToString() }) -join ','
    Assert-Case 'claude: all record kinds' ($kinds -ceq 'AgentNote,FileRead,FileEdit,CommandRun,CommandRun,TestOutcome,ToolError')
    Assert-Case 'claude: concise one line vs raw multi-line' ($got[0].Summary -ceq 'Plan the fix in two steps' -and $got[0].RawDetail.Contains("`n"))
    Assert-Case 'claude: file target and tool name' ($got[1].Target -ceq 'a/b.cs' -and $got[1].ToolName -ceq 'Read' -and $got[2].Summary -ceq 'Edit a/b.cs')
    Assert-Case 'claude: test outcome failed, error entry flagged' ($got[5].IsError -and $got[5].Summary -clike 'Tests failed*' -and $got[6].IsError -and $got[6].Summary -clike 'Bash failed*')
    Assert-Case 'claude: summary cut to the limit' ([PQShell.Modern.Observatory.StructuredTranscriptParser]::OneLine(('x' * 900)).Length -eq 480)
    Assert-Case 'claude: cost, repeated message id replaced not added' ($claude.EstimatedCostUsd -eq [decimal]3.0)
    $bare = [PQShell.Modern.Observatory.StructuredTranscriptParser]::new([PQShell.Modern.Observatory.TranscriptKind]::Claude, $null)
    [void]$bare.ParseLine((J $recs[1]))
    Assert-Case 'claude: no prices file gives unknown cost, not zero' ($null -eq $bare.EstimatedCostUsd)
    Assert-Case 'claude: garbage line ignored' (@($claude.ParseLine('{not json')).Count -eq 0)

    # ---- Codex parsing ----
    $codex = [PQShell.Modern.Observatory.StructuredTranscriptParser]::new([PQShell.Modern.Observatory.TranscriptKind]::Codex, $pr)
    $crecs = @(
        @{ type = 'turn_context'; payload = @{ model = 'gpt-6-terra' } }
        @{ type = 'response_item'; timestamp = '2026-12-25T10:00:00Z'; payload = @{ type = 'message'; role = 'assistant'; content = @(@{ type = 'output_text'; text = 'Looking at the parser' }) } }
        @{ type = 'response_item'; payload = @{ type = 'function_call'; name = 'shell'; call_id = 'c1'; arguments = (J @{ command = @('bash', '-lc', 'cat src/a.cs') }) } }
        @{ type = 'response_item'; payload = @{ type = 'custom_tool_call'; name = 'apply_patch'; call_id = 'c2'; input = "*** Begin Patch`n*** Update File: src/a.cs`n@@`n*** End Patch" } }
        @{ type = 'response_item'; payload = @{ type = 'function_call'; name = 'shell'; call_id = 'c3'; arguments = (J @{ command = 'dotnet test' }) } }
        @{ type = 'response_item'; payload = @{ type = 'function_call_output'; call_id = 'c3'; output = '{"output":"Failed: 2","metadata":{"exit_code":1}}' } }
        @{ type = 'response_item'; payload = @{ type = 'function_call'; name = 'shell'; call_id = 'c4'; arguments = (J @{ command = 'ls nope' }) } }
        @{ type = 'response_item'; payload = @{ type = 'function_call_output'; call_id = 'c4'; output = 'Exit code: 2' } }
        @{ type = 'event_msg'; payload = @{ type = 'token_count'; info = @{ total_token_usage = @{ input_tokens = 1000000; cached_input_tokens = 0; output_tokens = 100000 } } } }
        @{ type = 'event_msg'; payload = @{ type = 'token_count'; info = @{ total_token_usage = @{ input_tokens = 1000000; cached_input_tokens = 0; output_tokens = 100000 } } } }
    )
    $cg = [Collections.Generic.List[object]]::new()
    foreach ($r in $crecs) { foreach ($e in $codex.ParseLine((J $r))) { $cg.Add($e) } }
    Assert-Case 'codex: all record kinds' ((($cg | ForEach-Object { $_.Kind.ToString() }) -join ',') -ceq 'AgentNote,FileRead,FileEdit,CommandRun,TestOutcome,CommandRun,ToolError')
    Assert-Case 'codex: patch target and test failure' ($cg[2].Target -ceq 'src/a.cs' -and $cg[4].IsError -and $cg[4].Summary -clike 'Tests failed*' -and $cg[6].Summary -clike 'exit code 2*')
    Assert-Case 'codex: cumulative usage priced once' ($codex.EstimatedCostUsd -eq [decimal]3.0)

    # ---- Antigravity parsing ----
    $agy = [PQShell.Modern.Observatory.StructuredTranscriptParser]::new([PQShell.Modern.Observatory.TranscriptKind]::Antigravity, $pr)
    $arecs = @(
        @{ type = 'PLANNER_RESPONSE'; created_at = '2026-12-25T10:00:00Z'; content = 'Reading the ticket'; tool_calls = @(@{ name = 'read_file'; args = @{ Path = 'P:/x/y.md' } }, @{ name = 'edit_file'; args = @{ Path = 'P:/x/y.md' } }, @{ name = 'run_command'; args = @{ CommandLine = 'pwsh -File tools/tests/a.tests.ps1' } }) }
        @{ type = 'GENERIC'; created_at = '2026-12-25T10:00:01Z'; content = "Command exited with code 1`nFAIL case" }
        @{ type = 'PLANNER_RESPONSE'; created_at = '2026-12-25T10:00:02Z'; content = ''; tool_calls = @(@{ name = 'run_command'; args = @{ CommandLine = 'rm zzz' } }) }
        @{ type = 'GENERIC'; created_at = '2026-12-25T10:00:03Z'; content = 'Command exited with code 3' }
    )
    $ag = [Collections.Generic.List[object]]::new()
    foreach ($r in $arecs) { foreach ($e in $agy.ParseLine((J $r))) { $ag.Add($e) } }
    Assert-Case 'agy: all record kinds' ((($ag | ForEach-Object { $_.Kind.ToString() }) -join ',') -ceq 'AgentNote,FileRead,FileEdit,CommandRun,TestOutcome,CommandRun,ToolError')
    Assert-Case 'agy: test failure and shell error flagged' ($ag[4].IsError -and $ag[6].IsError -and $ag[3].Target -ceq 'pwsh -File tools/tests/a.tests.ps1')
    Assert-Case 'agy: no usage means unknown cost' ($null -eq $agy.EstimatedCostUsd)

    # CANONR-1364: Antigravity GENERIC false-positive tool error guards
    $agyFp = [PQShell.Modern.Observatory.StructuredTranscriptParser]::new([PQShell.Modern.Observatory.TranscriptKind]::Antigravity, $pr)
    $fpRecs = @(
        @{ type = 'PLANNER_RESPONSE'; created_at = '2026-12-27T18:36:15Z'; content = ''; tool_calls = @(@{ name = 'read_file'; args = @{ Path = 'P:/x/cmd.go' } }) }
        @{ type = 'GENERIC'; created_at = '2026-12-27T18:36:16Z'; content = "Created At: 2026-12-27T19:36:16+01:00`nCompleted At: 2026-12-27T19:36:17+01:00`nShowing lines 1-50 of 200`n// comment: exit code 2 means missing" }
        @{ type = 'PLANNER_RESPONSE'; created_at = '2026-12-27T18:38:08Z'; content = ''; tool_calls = @(@{ name = 'run_command'; args = @{ CommandLine = 'Select-String -Path cmd.go -Pattern exit' } }) }
        @{ type = 'GENERIC'; created_at = '2026-12-27T18:38:09Z'; content = "Created At: 2026-12-27T19:38:09+01:00`nCompleted At: 2026-12-27T19:38:11+01:00`nCommand exited with code 0.`n`nCommand output:`nfunc x() { /* exit code 2 */ }" }
        @{ type = 'PLANNER_RESPONSE'; created_at = '2026-12-27T18:39:55Z'; content = ''; tool_calls = @(@{ name = 'run_command'; args = @{ CommandLine = 'rg -n "MissingSymbol" src/' } }) }
        @{ type = 'GENERIC'; created_at = '2026-12-27T18:39:56Z'; content = "Created At: 2026-12-27T19:39:56+01:00`nCompleted At: 2026-12-27T19:39:57+01:00`nCommand exited with code 1.`n`nNo output from the command." }
        @{ type = 'PLANNER_RESPONSE'; created_at = '2026-12-27T18:40:00Z'; content = ''; tool_calls = @(@{ name = 'run_command'; args = @{ CommandLine = 'rg -n "x" bad/*.vb' } }) }
        @{ type = 'GENERIC'; created_at = '2026-12-27T18:40:01Z'; content = "Created At: 2026-12-27T19:40:01+01:00`nCompleted At: 2026-12-27T19:40:02+01:00`nCommand exited with code 1.`n`nCommand output:`nrg: bad/*.vb: The filename syntax is incorrect." }
    )
    $fpGot = [Collections.Generic.List[object]]::new()
    foreach ($r in $fpRecs) { foreach ($e in $agyFp.ParseLine((J $r))) { $fpGot.Add($e) } }
    $fpErrors = @($fpGot | Where-Object { $_.IsError })
    Assert-Case 'agy: read_file, exit-0 stdout, and rg no-match are not ToolError; rg real error still flagged' ($fpErrors.Count -eq 1 -and $fpErrors[0].Kind -eq $K::ToolError -and $fpErrors[0].Target -ceq 'rg -n "x" bad/*.vb')

    # ---- poll end to end: offsets advance, nothing replayed ----
    $pf = Join-Path $tmp 'claude-session.jsonl'
    [IO.File]::WriteAllText($pf, (J $recs[0]) + "`n")
    $pp = [PQShell.Modern.Observatory.StructuredTranscriptParser]::new([PQShell.Modern.Observatory.TranscriptKind]::Claude, $pr)
    $p1 = @($pp.Poll($pf)); $o1 = $pp.Offset
    $p2 = @($pp.Poll($pf))
    [IO.File]::AppendAllText($pf, (J $recs[2]) + "`n")
    $p3 = @($pp.Poll($pf))
    Assert-Case 'poll: only new records returned' ($p1.Count -eq 1 -and $p2.Count -eq 0 -and $p3.Count -eq 1 -and $pp.Offset -gt $o1)

    # ---- locators ----
    $home1 = Join-Path $tmp 'home'
    $repo = Join-Path $tmp 'repo'
    $since = [datetime]::UtcNow.AddSeconds(-5)
    $L = [PQShell.Modern.Observatory.TranscriptFileLocator]
    $WM = [PQShell.Modern.Observatory.WorkerStreamMode]
    foreach ($prov in 'vibe', 'mistral', 'opencode', 'muse', 'copilot', '', 'unheard-of') {
        $x = $L::Locate($prov, $repo, 'T-1', $since, $home1)
        if ($x.Mode -ne $WM::HeartbeatOnly -or -not $x.Reason) { Assert-Case "locator: heartbeat-only for '$prov'" $false }
    }
    Assert-Case 'locator: unsupported providers are honest heartbeat-only' ($L::Locate('vibe', $repo, 'T-1', $since, $home1).Mode -eq $WM::HeartbeatOnly -and ($L::Locate('muse', $repo, 'T-1', $since, $home1).Reason -clike '*no live*'))
    $x = $L::Locate('claude', $repo, 'T-1', $since, $home1)
    Assert-Case 'locator: claude without lease falls back to heartbeat' ($x.Mode -eq $WM::HeartbeatOnly -and $x.Reason -clike '*lease*')
    $null = New-Item -ItemType Directory -Force (Join-Path $repo '.sza/leases')
    Set-Content -LiteralPath (Join-Path $repo '.sza/leases/T-1.json') -Value (J @{ sessionId = 'sess-9' })
    $mangled = [regex]::Replace($repo, '[^A-Za-z0-9]', '-')
    $pdir = Join-Path $home1 ".claude/projects/$mangled"
    $null = New-Item -ItemType Directory -Force $pdir
    $x = $L::Locate('claude', $repo, 'T-1', $since, $home1)
    Assert-Case 'locator: claude transcript not written yet' ($x.Mode -eq $WM::HeartbeatOnly -and $x.Reason -clike '*not written*')
    Set-Content -LiteralPath (Join-Path $pdir 'sess-9.jsonl') -Value '{}'
    $x = $L::Locate('zai', $repo, 'T-1', $since, $home1)
    Assert-Case 'locator: claude/z.ai lease to transcript' ($x.Mode -eq $WM::LiveTranscript -and $x.Path -clike '*sess-9.jsonl')

    $day = [datetime]::UtcNow
    $cdir = Join-Path $home1 ('.codex/sessions/{0:yyyy}/{0:MM}/{0:dd}' -f $day)
    $null = New-Item -ItemType Directory -Force $cdir
    $env:CODEX_HOME = ''
    Set-Content -LiteralPath (Join-Path $cdir 'rollout-a.jsonl') -Value (J @{ type = 'session_meta'; payload = @{ originator = 'codex_exec'; cwd = $repo; text = 'work on T-1' } })
    Set-Content -LiteralPath (Join-Path $cdir 'rollout-b.jsonl') -Value (J @{ type = 'session_meta'; payload = @{ originator = 'codex_cli'; cwd = $repo; text = 'work on T-1' } })
    Set-Content -LiteralPath (Join-Path $cdir 'rollout-c.jsonl') -Value (J @{ type = 'session_meta'; payload = @{ originator = 'codex_exec'; cwd = $repo; text = 'work on T-2' } })
    $x = $L::Locate('codex', $repo, 'T-1', $since, $home1)
    Assert-Case 'locator: codex matched by originator, cwd and ticket' ($x.Mode -eq $WM::LiveTranscript -and $x.Path -clike '*rollout-a.jsonl')
    Assert-Case 'locator: codex other ticket has no file' ($L::Locate('codex', $repo, 'T-3', $since, $home1).Mode -eq $WM::HeartbeatOnly)

    $bdir = Join-Path $home1 '.gemini/antigravity-cli/brain/conv-1/.system_generated/logs'
    $null = New-Item -ItemType Directory -Force $bdir
    $norm = ($repo -replace '\\', '/')
    Set-Content -LiteralPath (Join-Path $bdir 'transcript_full.jsonl') -Value (J @{ type = 'USER_INPUT'; created_at = [datetime]::UtcNow.ToString('o'); content = "ticket T-1 in $norm please" })
    Assert-Case 'locator: antigravity matched by repo, ticket and time' ($L::Locate('agy', $repo, 'T-1', $since, $home1).Mode -eq $WM::LiveTranscript -and $L::Locate('antigravity', $repo, 'T-11', $since, $home1).Mode -eq $WM::HeartbeatOnly)

    # =========================================================================
    # CANONR-1009: Stall detector, coordinator, phase pills, retention, empty state, feed & guards
    # =========================================================================

    $AL = [PQShell.Modern.Observatory.ObservatoryAlertLevel]
    $ER = [PQShell.Modern.Observatory.ObservatoryEmptyReason]
    $PP = [PQShell.Modern.Observatory.ObservatoryPhasePills]
    $t0 = [DateTimeOffset]::new(2026, 12, 25, 12, 0, 0, [TimeSpan]::Zero)
    $fc = [PQShell.Modern.Observatory.Tests.FakeClock]::new($t0)
    $clockDelegate = [Func[DateTimeOffset]][Delegate]::CreateDelegate([Func[DateTimeOffset]], $fc, 'GetNow')
    $sd = [PQShell.Modern.Observatory.WorkerStallDetector]::new($null, $clockDelegate)

    # ---- Stall detector: QuietWarning (amber) ----
    $emptyEntries = [PQShell.Modern.Observatory.WorkerActivityEntry[]]@()
    $a0 = $sd.Evaluate($true, $t0.UtcDateTime, $emptyEntries)
    $a179 = $sd.Evaluate($true, $t0.UtcDateTime.AddSeconds(-179), $emptyEntries)
    $a180 = $sd.Evaluate($true, $t0.UtcDateTime.AddSeconds(-180), $emptyEntries)
    $a181 = $sd.Evaluate($true, $t0.UtcDateTime.AddSeconds(-181), $emptyEntries)
    Assert-Case 'stall: 0/179/180s normal, 181s QuietWarning with exact 3m 01s' ($a0.Level -eq $AL::Normal -and $a179.Level -eq $AL::Normal -and $a180.Level -eq $AL::Normal -and $a181.Level -eq $AL::QuietWarning -and $a181.LastActivityAgeText -ceq '3m 01s' -and $a181.Reason -clike '*3m 01s*' -and $a181.IsAdvisoryOnly)
    $aDead = $sd.Evaluate($false, $t0.UtcDateTime.AddMinutes(-20), $emptyEntries)
    Assert-Case 'stall: dead worker never warns' ($aDead.Level -eq $AL::Normal)
    $sd.SetQuietThreshold([TimeSpan]::FromSeconds(60))
    $a55 = $sd.Evaluate($true, $t0.UtcDateTime.AddSeconds(-55), $emptyEntries)
    $a61 = $sd.Evaluate($true, $t0.UtcDateTime.AddSeconds(-61), $emptyEntries)
    Assert-Case 'stall: configurable quiet threshold 60s' ($a55.Level -eq $AL::Normal -and $a61.Level -eq $AL::QuietWarning -and $a61.LastActivityAgeText -ceq '1m 01s')
    $sd.SetQuietThreshold([TimeSpan]::FromSeconds(180))
    $aFresh = $sd.Evaluate($true, $t0.UtcDateTime, $emptyEntries)
    Assert-Case 'stall: fresh activity resets to Normal' ($aFresh.Level -eq $AL::Normal -and $aFresh.Reason -ceq '')

    # ---- Stall detector: ThrashDanger (red) ----
    $e1 = [PQShell.Modern.Observatory.WorkerActivityEntry]@{ TimestampUtc = $t0.UtcDateTime.AddSeconds(-90); Kind = $K::ToolError; ToolName = 'Bash'; Target = 'cmd-a'; Summary = 'fail a'; IsError = $true }
    $e2 = [PQShell.Modern.Observatory.WorkerActivityEntry]@{ TimestampUtc = $t0.UtcDateTime.AddSeconds(-60); Kind = $K::ToolError; ToolName = 'Bash'; Target = 'cmd-b'; Summary = 'fail b'; IsError = $true }
    $e3 = [PQShell.Modern.Observatory.WorkerActivityEntry]@{ TimestampUtc = $t0.UtcDateTime.AddSeconds(-20); Kind = $K::ToolError; ToolName = 'Bash'; Target = 'cmd-c'; Summary = 'fail c'; IsError = $true }
    $tTwo = $sd.Evaluate($true, $t0.UtcDateTime, [PQShell.Modern.Observatory.WorkerActivityEntry[]]@($e1, $e2))
    $tThree = $sd.Evaluate($true, $t0.UtcDateTime, [PQShell.Modern.Observatory.WorkerActivityEntry[]]@($e1, $e2, $e3))
    Assert-Case 'stall: 2 distinct errors Normal, 3rd emits ThrashDanger' ($tTwo.Level -eq $AL::Normal -and $tThree.Level -eq $AL::ThrashDanger -and $tThree.RecentErrorCount -eq 3 -and $tThree.IsAdvisoryOnly)
    $fc.Advance([TimeSpan]::FromMinutes(6))
    $tExpired = $sd.Evaluate($true, $fc.Now.UtcDateTime, [PQShell.Modern.Observatory.WorkerActivityEntry[]]@($e1, $e2, $e3))
    Assert-Case 'stall: sliding window expiry clears error-burst thrash' ($tExpired.Level -eq $AL::Normal -and $tExpired.RecentErrorCount -eq 0)
    $fc.Now = $t0
    $loop1 = [PQShell.Modern.Observatory.WorkerActivityEntry]@{ TimestampUtc = $t0.UtcDateTime.AddSeconds(-40); Kind = $K::ToolError; ToolName = 'Bash'; Target = 'dotnet test'; Summary = 'exit 1'; IsError = $true }
    $loop2 = [PQShell.Modern.Observatory.WorkerActivityEntry]@{ TimestampUtc = $t0.UtcDateTime.AddSeconds(-10); Kind = $K::ToolError; ToolName = 'Bash'; Target = 'dotnet test'; Summary = 'exit 1'; IsError = $true }
    $tLoop = $sd.Evaluate($true, $t0.UtcDateTime, [PQShell.Modern.Observatory.WorkerActivityEntry[]]@($loop1, $loop2))
    Assert-Case 'stall: repeated identical failing loop emits ThrashDanger naming target' ($tLoop.Level -eq $AL::ThrashDanger -and $tLoop.RepeatedFailureCount -eq 2 -and $tLoop.Reason -clike '*dotnet test*')
    $editBetween = [PQShell.Modern.Observatory.WorkerActivityEntry]@{ TimestampUtc = $t0.UtcDateTime.AddSeconds(-25); Kind = $K::FileEdit; ToolName = 'Edit'; Target = 'src/Fix.cs'; Summary = 'Edit src/Fix.cs'; IsError = $false }
    $tEdited = $sd.Evaluate($true, $t0.UtcDateTime, [PQShell.Modern.Observatory.WorkerActivityEntry[]]@($loop1, $editBetween, $loop2))
    Assert-Case 'stall: intervening FileEdit breaks identical-failure loop' ($tEdited.Level -eq $AL::Normal)
    $tPrec = $sd.Evaluate($true, $t0.UtcDateTime.AddMinutes(-5), [PQShell.Modern.Observatory.WorkerActivityEntry[]]@($e1, $e2, $e3))
    Assert-Case 'stall: ThrashDanger takes precedence over QuietWarning' ($tPrec.Level -eq $AL::ThrashDanger -and $tPrec.Reason -clike '*5m 00s*')
    $testPass = [PQShell.Modern.Observatory.WorkerActivityEntry]@{ TimestampUtc = $t0.UtcDateTime.AddSeconds(-5); Kind = $K::TestOutcome; ToolName = 'run_command'; Target = 'dotnet test'; Summary = 'Tests passed'; IsError = $false }
    $tRecovered = $sd.Evaluate($true, $t0.UtcDateTime, [PQShell.Modern.Observatory.WorkerActivityEntry[]]@($e1, $e2, $e3, $testPass))
    Assert-Case 'stall: passing TestOutcome clears prior error-burst ThrashDanger' ($tRecovered.Level -eq $AL::Normal -and $tRecovered.RecentErrorCount -eq 0)

    # ---- Phase pill inference (all 9 pills) ----
    $wkBase = [PQShell.Modern.Data.PortfolioWorkerItem]@{ Slot = 1; Pid = 100; Repository = 'demo'; Ticket = 'T-1'; Agent = 'claude'; Alive = $true }
    $wkIdle = [PQShell.Modern.Data.PortfolioWorkerItem]@{ Slot = 1; Pid = 100; Repository = ''; Ticket = ''; Agent = 'claude'; Alive = $true }
    $stopSlot = [PQShell.Modern.Data.PortfolioStopState]::new()
    $stopSlot.TargetStops.Add([PQShell.Modern.Data.PortfolioTargetStop]@{ Kind = 'worker'; Target = '1'; Level = 'pass' })
    $C = [PQShell.Modern.Observatory.WorkerObservatoryCoordinator]
    $TK = [PQShell.Modern.Observatory.TranscriptKind]
    $grace = [TimeSpan]::FromSeconds(30)
    $pStarting = $C::DerivePhasePill($wkBase, $null, $WM::LiveTranscript, $TK::Claude, [TimeSpan]::FromSeconds(5), $emptyEntries, $false, $grace)
    $pPlanning = $C::DerivePhasePill($wkBase, $null, $WM::LiveTranscript, $TK::Claude, $grace, [PQShell.Modern.Observatory.WorkerActivityEntry[]]@([PQShell.Modern.Observatory.WorkerActivityEntry]@{ Kind = $K::AgentNote; Summary = 'Planning the approach' }), $false, $grace)
    $pReading = $C::DerivePhasePill($wkBase, $null, $WM::LiveTranscript, $TK::Claude, $grace, [PQShell.Modern.Observatory.WorkerActivityEntry[]]@([PQShell.Modern.Observatory.WorkerActivityEntry]@{ Kind = $K::FileRead; Summary = 'Read a.cs' }), $false, $grace)
    $pEditing = $C::DerivePhasePill($wkBase, $null, $WM::LiveTranscript, $TK::Claude, $grace, [PQShell.Modern.Observatory.WorkerActivityEntry[]]@([PQShell.Modern.Observatory.WorkerActivityEntry]@{ Kind = $K::FileEdit; Summary = 'Edit a.cs' }), $false, $grace)
    $pTests = $C::DerivePhasePill($wkBase, $null, $WM::LiveTranscript, $TK::Claude, $grace, [PQShell.Modern.Observatory.WorkerActivityEntry[]]@([PQShell.Modern.Observatory.WorkerActivityEntry]@{ Kind = $K::TestOutcome; Summary = 'Tests passed' }), $false, $grace)
    $pAuditing = $C::DerivePhasePill($wkBase, $null, $WM::LiveTranscript, $TK::Claude, $grace, [PQShell.Modern.Observatory.WorkerActivityEntry[]]@([PQShell.Modern.Observatory.WorkerActivityEntry]@{ Kind = $K::CommandRun; Target = 'pwsh -File tools/check-rules.ps1' }), $false, $grace)
    $pDraining = $C::DerivePhasePill($wkBase, $stopSlot, $WM::LiveTranscript, $TK::Claude, $grace, $emptyEntries, $false, $grace)
    $pIdle = $C::DerivePhasePill($wkIdle, $null, $WM::HeartbeatOnly, $TK::None, $grace, $emptyEntries, $false, $grace)
    $pHbOnly = $C::DerivePhasePill($wkBase, $null, $WM::HeartbeatOnly, $TK::None, $grace, $emptyEntries, $true, $grace)
    $pillsGot = @($pStarting, $pPlanning, $pReading, $pEditing, $pTests, $pAuditing, $pDraining, $pIdle, $pHbOnly) -join ','
    Assert-Case 'phase: all 9 exact pills derived' ($pillsGot -ceq 'Starting,Planning,Reading,Editing,Running tests,Auditing,Draining,Idle,Heartbeat only')

    # ---- Coordinator: side-by-side tracking, pass.beat fallback, non-auto-stop, feed events ----
    $pfRoot = Join-Path $tmp 'portfolio'
    $logDir = Join-Path $pfRoot 'log'
    $coordRepo = Join-Path $tmp 'coord-repo'
    $coordHome = Join-Path $tmp 'coord-home'
    $null = New-Item -ItemType Directory -Force $logDir, (Join-Path $coordRepo '.sza/leases')
    $mangledCoord = [regex]::Replace($coordRepo, '[^A-Za-z0-9]', '-')
    $coordSessDir = Join-Path $coordHome ".claude/projects/$mangledCoord"
    $null = New-Item -ItemType Directory -Force $coordSessDir
    Set-Content -LiteralPath (Join-Path $coordRepo '.sza/leases/T-10.json') -Value (J @{ sessionId = 'sess-10' })
    $coordTx = Join-Path $coordSessDir 'sess-10.jsonl'
    [IO.File]::WriteAllText($coordTx, (J @{ type = 'assistant'; timestamp = $t0.AddSeconds(-10).ToString('o'); message = @{ id = 'cm1'; model = 'claude-sonnet-5-5'; usage = @{ input_tokens = 500000; output_tokens = 0 }; content = @(@{ type = 'tool_use'; id = 'ct1'; name = 'Edit'; input = @{ file_path = 'src/App.cs' } }) } }) + "`n")
    $dailyBeatFile = Join-Path $logDir ("events-{0:yyyy-MM-dd}.w2.jsonl" -f $t0.UtcDateTime)
    [IO.File]::WriteAllText($dailyBeatFile, (J @{ v = 1; ts = $t0.AddSeconds(-20).ToString('o'); seq = 1; wr = 'w2'; ev = 'pass.beat'; worker = 2; repo = 'demo'; id = 'T-20'; pass = 'p20'; d = @{ liveness = 'working'; elapsed = 120 } }) + "`n")

    $fake = [PQShell.Modern.Observatory.Tests.FakePortfolioDataService]::new()
    $fake.PortfolioRoot = $pfRoot
    $fake.Repos.Add([PQShell.Modern.Data.PortfolioRepoItem]@{ Key = 'demo'; Path = $coordRepo; Enabled = $true })
    $fake.Workers.Add([PQShell.Modern.Data.PortfolioWorkerItem]@{ Slot = 1; Pid = 111; Repository = 'demo'; Ticket = 'T-10'; Title = 'Live card'; Agent = 'claude'; Since = $t0.AddMinutes(-2).ToString('o'); Seen = $t0.AddSeconds(-10).ToString('o'); Alive = $true })
    $fake.Workers.Add([PQShell.Modern.Data.PortfolioWorkerItem]@{ Slot = 2; Pid = 222; Repository = 'demo'; Ticket = 'T-20'; Title = 'Beat card'; Agent = 'vibe'; PinnedRepo = 'canon'; StrictRepo = $false; WorkMode = 'fallback'; Since = $t0.AddMinutes(-5).ToString('o'); Seen = $t0.AddMinutes(-4).ToString('o'); Alive = $true })

    $opts = [PQShell.Modern.Observatory.ObservatoryCoordinatorOptions]@{ HomeDir = $coordHome; ModelPricesPath = $prices }
    $coord = [PQShell.Modern.Observatory.WorkerObservatoryCoordinator]::new($fake, $opts, $clockDelegate)
    $rec = [PQShell.Modern.Observatory.Tests.SnapshotRecorder]::new()
    $handler = [EventHandler[PQShell.Modern.Observatory.ObservatorySnapshotEventArgs]][Delegate]::CreateDelegate([EventHandler[PQShell.Modern.Observatory.ObservatorySnapshotEventArgs]], $rec, 'OnUpdated')
    $coord.add_SnapshotUpdated($handler)

    try {
        $snap1 = $coord.PollOnceAsync().GetAwaiter().GetResult()
        $w1 = $snap1.ActiveWorkers | Where-Object { $_.Slot -eq 1 }
        $w2 = $snap1.ActiveWorkers | Where-Object { $_.Slot -eq 2 }
        Assert-Case 'coordinator: side-by-side Claude live transcript + cost and Vibe HeartbeatOnly' ($snap1.ActiveWorkers.Count -eq 2 -and $null -eq $snap1.EmptyState -and -not $snap1.IsEmpty -and $w1.StreamMode -eq $WM::LiveTranscript -and $w1.PhasePill -ceq 'Editing' -and $w1.EstimatedCostUsd -eq [decimal]1.0 -and $w2.StreamMode -eq $WM::HeartbeatOnly -and $w2.PhasePill -ceq 'Heartbeat only')
        Assert-Case 'coordinator: pinnedRepo/strictRepo/workMode propagated with safe defaults' (
            $w1.PinnedRepo -ceq '' -and -not $w1.StrictRepo -and $w1.WorkMode -ceq '' -and
            $w2.PinnedRepo -ceq 'canon' -and -not $w2.StrictRepo -and $w2.WorkMode -ceq 'fallback'
        )
        $WI = [PQShell.Modern.Data.PortfolioWorkerItem]
        Assert-Case 'models: FormatPinLabel covers pinned/fallback/idle/strict/invalid/legacy' (
            $WI::FormatPinLabel('', $false, 'pinned') -ceq '' -and
            $WI::FormatPinLabel('   ', $false, 'fallback') -ceq '' -and
            $WI::FormatPinLabel('canon', $false, '') -ceq '' -and
            $WI::FormatPinLabel('canon', $false, 'unknown') -ceq '' -and
            $WI::FormatPinLabel('canon', $false, 'pinned') -ceq 'pinned=canon [pinned]' -and
            $WI::FormatPinLabel('canon', $false, 'fallback') -ceq 'pinned=canon [general fallback]' -and
            $WI::FormatPinLabel('canon', $false, 'idle') -ceq 'pinned=canon [idle]' -and
            $WI::FormatPinLabel('canon', $true, 'pinned') -ceq 'pinned=canon [strict, pinned]' -and
            $WI::FormatPinLabel('canon', $true, 'idle') -ceq 'pinned=canon [strict, idle]' -and
            $WI::FormatPinLabel('canon', $true, 'fallback') -ceq ''
        )
        Assert-Case 'coordinator: pass.beat from log/events-<date>.w2.jsonl prevents QuietWarning and appends Heartbeat' ($w2.AlertLevel -eq $AL::Normal -and @($coord.GetWorkerEntries(2) | Where-Object { $_.Kind -eq $K::Heartbeat }).Count -eq 1)

        # Flat events.jsonl pass.beat fallback keeps slot 2 fresh past 180s.
        $fc.Advance([TimeSpan]::FromMinutes(4))
        $flatEvents = Join-Path $pfRoot 'events.jsonl'
        [IO.File]::WriteAllText($flatEvents, (J @{ v = 1; ts = $fc.Now.AddSeconds(-15).ToString('o'); ev = 'pass.beat'; worker = 2; repo = 'demo'; id = 'T-20'; pass = 'p20'; d = @{ liveness = 'working'; elapsed = 360 } }) + "`n")
        $snapBeat = $coord.PollOnceAsync().GetAwaiter().GetResult()
        $w1b = $snapBeat.ActiveWorkers | Where-Object { $_.Slot -eq 1 }
        $w2b = $snapBeat.ActiveWorkers | Where-Object { $_.Slot -eq 2 }
        Assert-Case 'coordinator: flat events.jsonl beat keeps slot 2 Normal while quiet slot 1 goes QuietWarning' ($w2b.AlertLevel -eq $AL::Normal -and $w1b.AlertLevel -eq $AL::QuietWarning -and $snapBeat.QuietWarningCount -eq 1)

        # Non-auto-stop: push 3 errors into slot 1 transcript -> ThrashDanger, zero mutations.
        1..3 | ForEach-Object {
            $errLine = J @{ type = 'user'; timestamp = $fc.Now.AddSeconds(-$_).ToString('o'); message = @{ content = @(@{ type = 'tool_result'; tool_use_id = "te$_"; content = "boom $_"; is_error = $true }) } }
            [IO.File]::AppendAllText($coordTx, $errLine + "`n")
        }
        $snapThrash = $coord.PollOnceAsync().GetAwaiter().GetResult()
        $w1t = $snapThrash.ActiveWorkers | Where-Object { $_.Slot -eq 1 }
        Assert-Case 'coordinator: ThrashDanger raised with zero auto-stop mutations' ($w1t.AlertLevel -eq $AL::ThrashDanger -and $snapThrash.ThrashDangerCount -eq 1 -and $fake.MutationCalls -eq 0)

        # Coalesced polling: 3 concurrent PollOnceAsync calls share 1 GetWorkersAsync call.
        $callsBefore = $fake.PollWorkerCalls
        $gate = [Threading.Tasks.TaskCompletionSource[bool]]::new([Threading.Tasks.TaskCreationOptions]::RunContinuationsAsynchronously)
        $fake.WorkerGate = $gate
        $tA = $coord.PollOnceAsync()
        $tB = $coord.PollOnceAsync()
        $tC = $coord.PollOnceAsync()
        $sameTask = [object]::ReferenceEquals($tA, $tB) -and [object]::ReferenceEquals($tB, $tC)
        $gate.SetResult($true)
        $null = [Threading.Tasks.Task]::WhenAll([Threading.Tasks.Task[]]@($tA, $tB, $tC)).GetAwaiter().GetResult()
        $fake.WorkerGate = $null
        Assert-Case 'coordinator: concurrent PollOnceAsync calls coalesce to 1 poll' ($sameTask -and ($fake.PollWorkerCalls - $callsBefore) -eq 1)

        # 10-minute Recently Finished retention: provisional exit upgraded cleanly by runs.jsonl, then pruned after 10m.
        $fake.Workers.RemoveAt(0)
        $snapExit = $coord.PollOnceAsync().GetAwaiter().GetResult()
        $prov = @($snapExit.RecentlyFinished | Where-Object { $_.TicketId -ceq 'T-10' })
        Assert-Case 'retention: exited slot enters RecentlyFinished provisionally' ($prov.Count -eq 1 -and $prov[0].Outcome -ceq 'exited' -and $prov[0].Slot -eq 1 -and $prov[0].Title -ceq 'Live card')

        $exitAt = $fc.Now
        $fake.RecentPasses.Add([PQShell.Modern.Data.PortfolioPassItem]@{ Pass = 'p10'; Repo = 'demo'; Id = 'T-10'; Agent = 'claude'; Model = 'claude-sonnet-5-5'; Outcome = 'moved'; StatusBefore = 'In Progress'; StatusAfter = 'Implemented'; Seconds = 240; CostUsd = 1.25; FinishedAt = $exitAt.ToString('o') })
        $fake.RecentPasses.Add([PQShell.Modern.Data.PortfolioPassItem]@{ Pass = 'pOld'; Repo = 'demo'; Id = 'T-OLD'; Outcome = 'moved'; FinishedAt = $exitAt.AddMinutes(-12).ToString('o') })
        $snapUp = $coord.PollOnceAsync().GetAwaiter().GetResult()
        $fin10 = @($snapUp.RecentlyFinished | Where-Object { $_.TicketId -ceq 'T-10' })
        Assert-Case 'retention: runs.jsonl upgrades provisional exit without duplicate and skips >10m old entry' ($snapUp.RecentlyFinished.Count -eq 1 -and $fin10[0].Outcome -ceq 'moved' -and $fin10[0].StatusBefore -ceq 'In Progress' -and $fin10[0].StatusAfter -ceq 'Implemented' -and $fin10[0].Duration.TotalSeconds -eq 240 -and $fin10[0].CostUsd -eq [decimal]1.25 -and $fin10[0].Slot -eq 1 -and $fin10[0].Title -ceq 'Live card')

        $fc.Now = $exitAt.AddSeconds(599)
        $snapKeep = $coord.PollOnceAsync().GetAwaiter().GetResult()
        $fc.Now = $exitAt.AddSeconds(601)
        $snapPrune = $coord.PollOnceAsync().GetAwaiter().GetResult()
        Assert-Case 'retention: kept at 9m59s and automatically pruned at 10m01s' ($snapKeep.RecentlyFinished.Count -eq 1 -and $snapPrune.RecentlyFinished.Count -eq 0)
        Assert-Case 'feed: SnapshotUpdated fires with incrementing sequence' ($rec.Count -gt 0 -and $rec.LastSequence -eq $coord.CurrentSnapshot.Sequence)
    }
    finally {
        $coord.Dispose()
    }

    # ---- Calm empty-state diagnosis (all 4 reasons + upcoming runnable tickets) ----
    $qSnap = [PQShell.Modern.Data.PortfolioQueueSnapshot]::new()
    $qSnap.Rows.Add([PQShell.Modern.Data.PortfolioQueueRow]@{ Repo = 'heldrepo'; Id = 'H-1'; Status = 'Draft'; Package = 1 })
    $qSnap.Rows.Add([PQShell.Modern.Data.PortfolioQueueRow]@{ Repo = 'demo'; Id = 'Q-HELD'; Status = 'Draft'; IsHeld = $true; Package = 1 })
    $qSnap.Rows.Add([PQShell.Modern.Data.PortfolioQueueRow]@{ Repo = 'demo'; Id = 'Q-DONE'; Status = 'Implemented'; Package = 1 })
    $qSnap.Rows.Add([PQShell.Modern.Data.PortfolioQueueRow]@{ Repo = 'demo'; Id = 'Q-1'; Status = 'Approved'; IsPinned = $true; Package = 1 })
    $qSnap.Rows.Add([PQShell.Modern.Data.PortfolioQueueRow]@{ Repo = 'demo'; Id = 'Q-2'; Status = 'Draft'; Package = 2 })
    $qSnap.Rows.Add([PQShell.Modern.Data.PortfolioQueueRow]@{ Repo = 'demo'; Id = 'Q-3'; Status = 'Partial'; Package = 2 })
    $reposList = [PQShell.Modern.Data.PortfolioRepoItem[]]@(
        [PQShell.Modern.Data.PortfolioRepoItem]@{ Key = 'demo'; Enabled = $true },
        [PQShell.Modern.Data.PortfolioRepoItem]@{ Key = 'heldrepo'; Enabled = $true; RegistryHold = $true }
    )
    $stStopped = [PQShell.Modern.Data.PortfolioStopState]@{ GlobalStopPresent = $true; GlobalStopLevel = 'halt'; Paused = $true }
    $stPaused = [PQShell.Modern.Data.PortfolioStopState]@{ Paused = $true }
    $stClear = [PQShell.Modern.Data.PortfolioStopState]::new()
    $provDisabled = [PQShell.Modern.Data.PortfolioProviderItem]@{ Agent = 'off'; MaxParallel = 0 }
    $provHeld = [PQShell.Modern.Data.PortfolioProviderItem]@{ Agent = 'claude'; MaxParallel = 2; Held = $true; HoldUntil = $t0.AddHours(1) }
    $provStopped = [PQShell.Modern.Data.PortfolioProviderItem]@{ Agent = 'codex'; MaxParallel = 1; Stopped = $true }
    $provExpired = [PQShell.Modern.Data.PortfolioProviderItem]@{ Agent = 'claude'; MaxParallel = 2; Held = $true; HoldUntil = $t0.AddMinutes(-1) }
    $emptyProvs = [PQShell.Modern.Data.PortfolioProviderItem[]]@()

    $esStopped = $C::DiagnoseEmptyState($stStopped, $emptyProvs, $qSnap, $reposList, $t0, 2)
    $esPaused = $C::DiagnoseEmptyState($stPaused, $emptyProvs, $qSnap, $reposList, $t0, 2)
    $esLimit = $C::DiagnoseEmptyState($stClear, [PQShell.Modern.Data.PortfolioProviderItem[]]@($provDisabled, $provHeld, $provStopped), $qSnap, $reposList, $t0, 2)
    $esIdle = $C::DiagnoseEmptyState($stClear, [PQShell.Modern.Data.PortfolioProviderItem[]]@($provDisabled, $provExpired), $qSnap, $reposList, $t0, 2)
    Assert-Case 'empty: all 4 reasons diagnosed in exact precedence' ($esStopped.Reason -eq $ER::Stopped -and $esPaused.Reason -eq $ER::Paused -and $esLimit.Reason -eq $ER::ProviderLimit -and $esIdle.Reason -eq $ER::Idle)
    Assert-Case 'empty: upcoming tickets filter held/non-runnable/held-repo, keep order and cap' ($esIdle.UpcomingTickets.Count -eq 2 -and $esIdle.UpcomingTickets[0].Target -ceq 'demo:Q-1' -and $esIdle.UpcomingTickets[0].IsPinned -and $esIdle.UpcomingTickets[1].Target -ceq 'demo:Q-2')

    # ---- CANONR-1012: theme adapter, sticky feed controller, card text, stop delegation ----
    $NS = 'PQShell.Modern.Observatory'
    $K = [PQShell.Modern.Observatory.WorkerActivityKind]
    $V = [PQShell.Modern.Observatory.FeedVerbosity]
    $FC = [PQShell.Modern.Observatory.FeedCategory]
    $FEED = [PQShell.Modern.Observatory.StickyActivityFeedController]
    $TA = [PQShell.Modern.Observatory.ObservatoryThemeAdapter]
    $AL = [PQShell.Modern.Observatory.ObservatoryAlertLevel]
    $baseTime = [DateTime]::SpecifyKind([DateTime]'2026-12-25T12:00:00', [DateTimeKind]::Utc)
    function New-Entry($Kind, [string]$Summary, [bool]$Err = $false, [string]$Raw = '', [int]$Sec = 0) {
        [PQShell.Modern.Observatory.WorkerActivityEntry]@{ TimestampUtc = $baseTime.AddSeconds($Sec); Kind = $Kind; Summary = $Summary; RawDetail = $Raw; IsError = $Err }
    }

    $known = [PQShell.Modern.Surfaces.RichSurfaceThemeTokenMap]::KnownUiKitRoles
    $rolesUsed = @($TA::AllRolesUsed())
    $badRoles = @($rolesUsed | Where-Object { -not $known.Contains($_) -or $_.StartsWith('#') })
    Assert-Case 'theme: every role the adapter returns is a known Sza.UiKit role, no raw hex' ($rolesUsed.Count -gt 0 -and $badRoles.Count -eq 0)
    $toneN = $TA::ForAlert($AL::Normal); $toneQ = $TA::ForAlert($AL::QuietWarning); $toneT = $TA::ForAlert($AL::ThrashDanger)
    Assert-Case 'theme: amber and red shift fill, ink and border with non-color badges, normal has none' ($toneN.Badge -ceq '' -and $toneQ.Badge -ceq '[QUIET]' -and $toneT.Badge -ceq '[THRASH]' -and $toneQ.FillRole -ceq 'WarningTint' -and $toneQ.InkRole -ceq 'WarningInk' -and $toneT.FillRole -ceq 'DangerTint' -and $toneT.InkRole -ceq 'DangerInk' -and $toneN.BorderRole -cne $toneQ.BorderRole -and $toneQ.BorderRole -cne $toneT.BorderRole)
    $streamLive = $TA::ForStream([PQShell.Modern.Observatory.WorkerStreamMode]::LiveTranscript); $streamHb = $TA::ForStream([PQShell.Modern.Observatory.WorkerStreamMode]::HeartbeatOnly)
    Assert-Case 'theme: stream modes carry [LIVE] and [HEARTBEAT] badges' ($streamLive.Badge -ceq '[LIVE]' -and $streamHb.Badge -ceq '[HEARTBEAT]')
    $allowedBadges = @('[NOTE]', '[EDIT]', '[CMD]', '[TEST]', '[ERR]', '[READ]', '[HEARTBEAT]', '[STAGE]')
    $kindBadges = @([Enum]::GetValues($K) | ForEach-Object { $TA::ActivityBadge($_, $false) })
    Assert-Case 'theme: every activity kind has a text badge; errors always read [ERR]' (@($kindBadges | Where-Object { $_ -in $allowedBadges }).Count -eq $kindBadges.Count -and $TA::ActivityBadge($K::FileEdit, $true) -ceq '[ERR]' -and $TA::ActivityBadge($K::ToolError, $false) -ceq '[ERR]' -and $TA::ActivityBadge($K::CommandRun, $false) -ceq '[CMD]' -and $TA::ActivityBadge($K::TestOutcome, $false) -ceq '[TEST]')
    $errTone = $TA::ForActivity($K::AgentNote, $true)
    Assert-Case 'theme: an error entry is danger-toned whatever its kind' ($errTone.InkRole -ceq 'DangerInk' -and $errTone.Badge -ceq '[ERR]')

    # concise vs raw formatting
    $eRaw = New-Entry $K::TestOutcome 'ran tests' $false "line one`nline two" 5
    $concise = $FEED::FormatEntry($eRaw, $V::Concise)
    $raw = $FEED::FormatEntry($eRaw, $V::RawDetails)
    Assert-Case 'format: concise is one line with time and badge, raw appends the record text' ($concise -ceq '12:00:05 [TEST] ran tests' -and $raw -ceq "12:00:05 [TEST] ran tests`nline one`nline two")
    Assert-Case 'format: raw equal to the summary adds nothing' ($FEED::FormatEntry((New-Entry $K::AgentNote 'same' $false 'same'), $V::RawDetails) -ceq '12:00:00 [NOTE] same')
    # CANONR-1397: fuller detail by default without forcing Raw on every card
    $longCmd = 'pwsh -File tools/tests/x.tests.ps1 -Verbose'
    $longRaw = "first line of output`nsecond line of output`nthird line of output`nfourth line beyond preview"
    $eDetail = New-Entry $K::CommandRun $longCmd $false $longRaw 6
    $conciseDetail = $FEED::FormatEntry($eDetail, $V::Concise)
    $detailedDetail = $FEED::FormatEntry($eDetail, $V::Detailed)
    $rawDetail = $FEED::FormatEntry($eDetail, $V::RawDetails)
    Assert-Case 'detail1397: Concise stays one line, Detailed previews record text, Raw keeps the full text' (
        $conciseDetail -notlike "*`n*" -and
        $detailedDetail -like ('*' + "`n" + 'first line of output*') -and
        $detailedDetail -notlike '*fourth line beyond preview*' -and
        $rawDetail -like '*fourth line beyond preview*')
    $bigSummary = [PQShell.Modern.Observatory.StructuredTranscriptParser]::OneLine(('y' * 900))
    $bigPreview = $FEED::DetailPreview(('z' * 2000))
    Assert-Case 'detail1397: summary capped at 480 and preview capped near 600, raw cap intact' (
        $bigSummary.Length -eq 480 -and $bigPreview.Length -le 600 -and
        [PQShell.Modern.Observatory.StructuredTranscriptParser]::RawMax -eq 8000)
    $vcDef = [PQShell.Modern.Observatory.ObservatoryViewStateController]::new()
    $panelSrc = [IO.File]::ReadAllText((Join-Path $src 'WorkerObservatoryPanelModule.cs'))
    $viewSrc = [IO.File]::ReadAllText((Join-Path $src 'WorkerObservatoryView.cs'))
    Assert-Case 'detail1397: tile wall, view-state controller and panel default to Detailed' (
        $vcDef.DefaultVerbosity -eq $V::Detailed -and
        $panelSrc.Contains('Verbosity: Detailed') -and
        $viewSrc.Contains('ApplyDefaultVerbosity(FeedVerbosity.Detailed)'))

    # category filter
    $mix = @(
        (New-Entry $K::AgentNote 'n1' $false '' 1), (New-Entry $K::StageChange 's1' $false '' 2), (New-Entry $K::FileRead 'r1' $false '' 3),
        (New-Entry $K::FileEdit 'e1' $false '' 4), (New-Entry $K::CommandRun 'c1' $false '' 5), (New-Entry $K::TestOutcome 't1' $false '' 6),
        (New-Entry $K::TestOutcome 't2' $true '' 7), (New-Entry $K::ToolError 'x1' $false '' 8), (New-Entry $K::Heartbeat 'h1' $false '' 9)
    )
    $fm = $FEED::new()
    $fm.AppendBatch([PQShell.Modern.Observatory.WorkerActivityEntry[]]$mix); $null = $fm.Flush()
    $cnt = @{}
    foreach ($cat in @('All', 'Notes', 'Tools', 'Errors')) { $fm.Category = [Enum]::Parse($FC, $cat); $cnt[$cat] = $fm.VisibleLines().Count }
    Assert-Case 'filter: All=9 Notes=2 Tools=5 Errors=2 and the filter changes only the view' ($cnt['All'] -eq 9 -and $cnt['Notes'] -eq 2 -and $cnt['Tools'] -eq 5 -and $cnt['Errors'] -eq 2)
    $fm.Category = $FC::All
    Assert-Case 'filter: default verbosity is Detailed and default category is All' ($FEED::new().Verbosity -eq $V::Detailed -and $FEED::new().Category -eq $FC::All)

    # pause / resume under a parallel burst of 6 verbose workers
    $feeds = 1..6 | ForEach-Object { $FEED::new(200) }
    $script:chgCount = 0
    for ($i = 0; $i -lt 6; $i++) { $feeds[$i].add_Changed([EventHandler]{ param($s, $e) $script:chgCount++ }) }
    $script:chgCount = 0
    for ($n = 0; $n -lt 300; $n++) { foreach ($f in $feeds) { $f.Append((New-Entry $K::CommandRun "cmd $n" $false '' $n)) } }
    $pendingOk = (@($feeds | Where-Object { $_.PendingCount -eq 200 -and $_.DroppedCount -eq 100 }).Count -eq 6) -and $script:chgCount -eq 0
    foreach ($f in $feeds) { $null = $f.Flush() }
    Assert-Case 'burst: 6 workers x 300 rapid entries cost one batched change each, oldest dropped past capacity' ($pendingOk -and $script:chgCount -eq 6 -and @($feeds | Where-Object { $_.VisibleLines().Count -eq 200 -and $_.VisibleLines()[199].Entry.Summary -ceq 'cmd 299' }).Count -eq 6)

    $pf = $feeds[0]
    Assert-Case 'pause: a fresh feed follows the bottom' ($pf.IsPinnedToBottom -and $pf.UnreadCount -eq 0)
    $pf.NotifyUserScrolledUp()
    $topLine = $pf.VisibleLines()[0].Sequence
    for ($n = 0; $n -lt 5; $n++) { $pf.Append((New-Entry $K::AgentNote "late $n" $false '' (400 + $n))) }
    $pf.Append((New-Entry $K::ToolError 'late error' $false '' 410))
    $null = $pf.Flush()
    Assert-Case 'pause: scrolling up stops following at once and newer entries count as unread' (-not $pf.IsPinnedToBottom -and $pf.UnreadCount -eq 6)
    $pf.Category = $FC::Errors
    $unreadErrors = $pf.UnreadCount
    $pf.Category = $FC::All
    Assert-Case 'pause: unread respects the category filter and stable sequences survive trimming' ($unreadErrors -eq 1 -and $pf.VisibleLines()[0].Sequence -gt $topLine)
    $pf.add_ScrollToLatestRequested([EventHandler]{ param($s, $e) $script:jumpCount++ })
    $script:jumpCount = 0
    $pf.Append((New-Entry $K::AgentNote 'pending at jump' $false '' 420))
    $pf.JumpToLatest()
    Assert-Case 'resume: JumpToLatest applies queued entries, clears unread, re-pins and asks the view to scroll' ($pf.IsPinnedToBottom -and $pf.UnreadCount -eq 0 -and $script:jumpCount -eq 1 -and $pf.VisibleLines()[$pf.VisibleLines().Count - 1].Entry.Summary -ceq 'pending at jump')
    $pf.ReportScroll(0, 100, 500)
    Assert-Case 'pause: a user scroll far from the bottom pauses' (-not $pf.IsPinnedToBottom)
    $pf.ReportScroll(398, 100, 500)
    Assert-Case 'resume: scrolling back to the bottom re-pins and clears unread' ($pf.IsPinnedToBottom -and $pf.UnreadCount -eq 0)
    $pf.ReportScroll(0, 600, 500)
    Assert-Case 'pause: content shorter than the viewport stays pinned' $pf.IsPinnedToBottom

    # snapshot sync appends only unseen entries
    $sy = $FEED::new()
    $first = [PQShell.Modern.Observatory.WorkerActivityEntry[]]@((New-Entry $K::AgentNote 'a' $false '' 1), (New-Entry $K::AgentNote 'b' $false '' 2), (New-Entry $K::AgentNote 'c' $false '' 3))
    $second = [PQShell.Modern.Observatory.WorkerActivityEntry[]]@((New-Entry $K::AgentNote 'b' $false '' 2), (New-Entry $K::AgentNote 'c' $false '' 3), (New-Entry $K::AgentNote 'd' $false '' 4), (New-Entry $K::AgentNote 'e' $false '' 5))
    $a1 = $sy.SyncFromSnapshot($first); $a2 = $sy.SyncFromSnapshot($second); $a3 = $sy.SyncFromSnapshot($second); $null = $sy.Flush()
    Assert-Case 'sync: overlapping snapshot windows add each entry once' ($a1 -eq 3 -and $a2 -eq 2 -and $a3 -eq 0 -and $sy.VisibleLines().Count -eq 5)

    # card text
    $CT = [PQShell.Modern.Observatory.WorkerCardText]
    Assert-Case 'card text: elapsed, exact age, cost and slot' ($CT::FormatElapsed([TimeSpan]::FromSeconds(3725)) -ceq '1h 02m 05s' -and $CT::FormatElapsed([TimeSpan]::FromSeconds(65)) -ceq '01m 05s' -and $CT::FormatAge('last beat', [TimeSpan]::FromSeconds(12)) -ceq 'last beat 12s ago' -and $CT::FormatAge('last beat', $null) -ceq 'last beat none yet' -and $CT::FormatCost([decimal]1.5) -ceq '~$1.50' -and $CT::FormatCost($null) -ceq 'cost n/a' -and $CT::FormatSlot(3) -ceq 'Slot 3')
    $hbCard = [PQShell.Modern.Observatory.WorkerCardSnapshot]@{ Slot = 2; PhasePill = 'implement'; StreamMode = [PQShell.Modern.Observatory.WorkerStreamMode]::HeartbeatOnly; StreamReason = 'provider keeps no transcript'; LastActivityAge = [TimeSpan]::FromSeconds(42) }
    $hbText = $CT::FormatHeartbeatBlock($hbCard)
    Assert-Case 'card text: heartbeat-only block is honest - badge, reason, stage and last-beat age' ($hbText.Contains('[HEARTBEAT]') -and $hbText.Contains('provider keeps no transcript') -and $hbText.Contains('Stage: implement') -and $hbText.Contains('Last beat 42s ago'))

    # stop / halt delegation
    $A = [PQShell.Modern.Observatory.WorkerCardActions]
    $rec = [PQShell.Modern.Observatory.Tests.StopRecorder]::new()
    $okPass = $A::Dispatch($rec, $A::StopAfterPass(3), $null)
    $halt = $A::Halt(3)
    $declined = $A::Dispatch($rec, $halt, [Func[PQShell.Modern.Observatory.WorkerStopRequest, bool]]{ param($r) $false })
    $noConfirm = $A::Dispatch($rec, $halt, $null)
    $afterDeclines = $rec.Requests.Count
    $accepted = $A::Dispatch($rec, $halt, [Func[PQShell.Modern.Observatory.WorkerStopRequest, bool]]{ param($r) $true })
    Assert-Case 'actions: stop after pass goes straight out as STOP-worker__<slot> level pass' ($okPass -and $rec.Requests[0].Marker -ceq 'STOP-worker__3' -and $rec.Requests[0].Level -ceq 'pass' -and $rec.Requests[0].TargetKind -ceq 'worker' -and $rec.Requests[0].Target -ceq '3')
    Assert-Case 'actions: halt needs a yes from the confirmation, declined or missing confirmation sends nothing' (-not $declined -and -not $noConfirm -and $afterDeclines -eq 1 -and $accepted -and $rec.Requests.Count -eq 2 -and $rec.Requests[1].Level -ceq 'halt' -and $rec.Requests[1].Marker -ceq 'STOP-worker__3')
    Assert-Case 'actions: buttons show only for amber and red cards' (-not $A::ShowsActions($AL::Normal) -and $A::ShowsActions($AL::QuietWarning) -and $A::ShowsActions($AL::ThrashDanger))
    $ctlText = [IO.File]::ReadAllText((Join-Path $src 'WorkerCardControl.cs'))
    $ctlCode = ([regex]'(?s)/\*.*?\*/|//[^\r\n]*').Replace($ctlText, '')
    $rxColor = [regex]'\bColor\.From|new\s+SolidColorBrush|\bBrushes\.|\bSystemColors\b|"#[0-9A-Fa-f]{3,8}"'
    Assert-Case 'card control: brushes only through the resolver, no color construction, adapter and delegation used' (-not $rxColor.IsMatch($ctlCode) -and $ctlCode.Contains('resolver.ResolveBrush') -and $ctlCode.Contains('ObservatoryThemeAdapter.ForAlert') -and $ctlCode.Contains('WorkerCardActions.Dispatch') -and $ctlCode.Contains('ExpandRequested') -and $ctlCode.Contains('MouseLeftButtonDown') -and $ctlCode.Contains('e.ClickCount == 2') -and $ctlCode.Contains('OnCardDoubleClick') -and $ctlCode.Contains('source is ButtonBase || source is ComboBox') -and $ctlCode.Contains('VirtualizingPanel.SetIsVirtualizing') -and -not $ctlText.Contains('...'))

    # =========================================================================
    # CANONR-1014: grid calculator, navigation hooks, inspector, finished strip, empty state & view
    # =========================================================================
    $GL = [PQShell.Modern.Observatory.ObservatoryGridLayoutCalculator]
    Assert-Case 'grid: 0 workers yields 0x0 with no scroll' ($GL::Calculate(0, 1200, 800).Label -ceq '0x0' -and -not $GL::Calculate(0, 1200, 800).RequiresVerticalScroll)
    Assert-Case 'grid: main window 1200x800 chooses 1x1, 2x1, 3x1, 2x2, 3x2, 3x2, 4x2' (
        $GL::Calculate(1, 1200, 800).Label -ceq '1x1' -and
        $GL::Calculate(2, 1200, 800).Label -ceq '2x1' -and
        $GL::Calculate(3, 1200, 800).Label -ceq '3x1' -and
        $GL::Calculate(4, 1200, 800).Label -ceq '2x2' -and
        $GL::Calculate(5, 1200, 800).Label -ceq '3x2' -and
        $GL::Calculate(6, 1200, 800).Label -ceq '3x2' -and
        $GL::Calculate(8, 1200, 800).Label -ceq '3x3'
    )
    Assert-Case 'grid: secondary monitor 1920x1080 chooses 4x2 for 8 workers and 4x3 for 10' (
        $GL::Calculate(8, 1920, 1080).Label -ceq '4x2' -and
        $GL::Calculate(10, 1920, 1080).Label -ceq '4x3' -and
        -not $GL::Calculate(8, 1920, 1080).RequiresVerticalScroll
    )
    Assert-Case 'grid: narrow 500px collapses to 1 column and flags scroll' (
        $GL::Calculate(4, 500, 600).Label -ceq '1x4' -and
        $GL::Calculate(4, 500, 600).RequiresVerticalScroll -and
        $GL::Calculate(5, 750, 600).Label -ceq '2x3'
    )
    Assert-Case 'grid: DPI scaling converts physical px to DIPs (1920px @ 1.5x = 1280 DIPs)' (
        $GL::CalculateForPhysicalViewport(8, 1920, 1080, 1.5).Label -ceq '3x3' -and
        $GL::CalculateForPhysicalViewport(8, 1920, 1080, 1.0).Label -ceq '4x2'
    )

    # Navigation hooks
    $emptyHooks = [PQShell.Modern.Observatory.ObservatoryNavigationHooks]::Empty
    $JA = [PQShell.Modern.Observatory.ObservatoryJumpActionKind]
    Assert-Case 'hooks: empty hooks report unavailable for every action' (
        -not $emptyHooks.CanOpenTicketWorkbench -and
        -not $emptyHooks.CanOpenCodeChangesDiff -and
        -not $emptyHooks.CanOpenProjectWorkspace -and
        -not $emptyHooks.CanStartWorker -and
        -not $emptyHooks.OpenTicketWorkbench([PQShell.Modern.Observatory.ObservatoryJumpTarget]@{ Repo = 'demo'; TicketId = 'T-1' }).Handled
    )
    $jrec = [PQShell.Modern.Observatory.Tests.JumpHookRecorder]::new()
    $hooks = [PQShell.Modern.Observatory.ObservatoryNavigationHooks]@{
        OpenTicketWorkbenchHandler = [Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]][Delegate]::CreateDelegate([Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]], $jrec, 'PrimaryWorkbench')
        FallbackOpenSpecHandler = [Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]][Delegate]::CreateDelegate([Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]], $jrec, 'FallbackSpec')
        FallbackOpenCodeChangesHandler = [Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]][Delegate]::CreateDelegate([Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]], $jrec, 'FallbackDiff')
        OpenProjectWorkspaceHandler = [Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]][Delegate]::CreateDelegate([Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]], $jrec, 'PrimaryWorkspace')
        StartWorkerHandler = [Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]][Delegate]::CreateDelegate([Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]], $jrec, 'PrimaryStart')
    }
    $jt = [PQShell.Modern.Observatory.ObservatoryJumpTarget]@{ Repo = 'demo'; TicketId = 'T-42'; Slot = 2 }
    $rPrim = $hooks.OpenTicketWorkbench($jt)
    $jrec.PrimaryHandles = $false
    $rFb = $hooks.OpenTicketWorkbench($jt)
    $rDiffFb = $hooks.OpenCodeChangesDiff($jt)
    $rEmptyTarget = $hooks.OpenProjectWorkspace([PQShell.Modern.Observatory.ObservatoryJumpTarget]@{ Repo = ''; TicketId = 'T-42' })
    Assert-Case 'hooks: primary route, fallback when primary declines, fallback-only diff, empty repo refused' (
        $rPrim.Handled -and -not $rPrim.UsedFallback -and
        $rFb.Handled -and $rFb.UsedFallback -and
        $rDiffFb.Handled -and $rDiffFb.UsedFallback -and
        -not $rEmptyTarget.Handled -and
        $jrec.Calls.Count -eq 4
    )

    # CANONR-1396: single-pass and drain start modes route through their own handlers with the shared fallback rule.
    $jrec.PrimaryHandles = $true
    $modeHooks = [PQShell.Modern.Observatory.ObservatoryNavigationHooks]@{
        StartSinglePassHandler = [Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]][Delegate]::CreateDelegate([Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]], $jrec, 'PrimarySinglePass')
        StartDrainHandler = [Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]][Delegate]::CreateDelegate([Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]], $jrec, 'PrimaryDrain')
        FallbackStartWorkerHandler = [Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]][Delegate]::CreateDelegate([Func[PQShell.Modern.Observatory.ObservatoryJumpTarget, PQShell.Modern.Observatory.ObservatoryJumpResult]], $jrec, 'FallbackStartAny')
    }
    $rOne = $modeHooks.StartSinglePass($jt)
    $rDrain = $modeHooks.StartDrain()
    $jrec.PrimaryHandles = $false
    $rOneFb = $modeHooks.StartSinglePass($jt)
    $rDrainFb = $modeHooks.StartDrain()
    Assert-Case 'hooks: single-pass and drain route via own handlers, fall back when declining, stay silent when off' (
        $rOne.Handled -and -not $rOne.UsedFallback -and
        $rDrain.Handled -and -not $rDrain.UsedFallback -and
        $rOneFb.Handled -and $rOneFb.UsedFallback -and
        $rDrainFb.Handled -and $rDrainFb.UsedFallback -and
        $modeHooks.CanStartSinglePass -and $modeHooks.CanStartDrain -and
        $modeHooks.CanInvoke($JA::StartSinglePass) -and $modeHooks.CanInvoke($JA::StartDrain) -and
        -not $emptyHooks.CanStartSinglePass -and -not $emptyHooks.CanStartDrain -and
        -not $emptyHooks.CanInvoke($JA::StartSinglePass) -and
        -not $emptyHooks.StartSinglePass($jt).Handled -and
        -not $emptyHooks.StartDrain().Handled
    )
    $jrec.PrimaryHandles = $true
    $jrec.FallbackHandles = $true

    # Expanded inspector controller
    $jrec.PrimaryHandles = $true
    $insp = [PQShell.Modern.Observatory.ExpandedInspectorController]::new(50)
    $iEntries = [PQShell.Modern.Observatory.WorkerActivityEntry[]]@(
        [PQShell.Modern.Observatory.WorkerActivityEntry]@{ TimestampUtc = $baseTime.AddSeconds(1); Kind = $K::AgentNote; Summary = 'Planning parser fix'; RawDetail = 'Check TokenRegex'; ToolName = ''; Target = '' },
        [PQShell.Modern.Observatory.WorkerActivityEntry]@{ TimestampUtc = $baseTime.AddSeconds(2); Kind = $K::FileEdit; Summary = 'Edit Parser.cs'; RawDetail = 'Added null guard'; ToolName = 'Edit'; Target = 'src/Parser.cs' },
        [PQShell.Modern.Observatory.WorkerActivityEntry]@{ TimestampUtc = $baseTime.AddSeconds(3); Kind = $K::CommandRun; Summary = 'dotnet test'; RawDetail = 'Running unit suite'; ToolName = 'Bash'; Target = 'dotnet test' },
        [PQShell.Modern.Observatory.WorkerActivityEntry]@{ TimestampUtc = $baseTime.AddSeconds(4); Kind = $K::ToolError; Summary = 'Build failed'; RawDetail = 'CS0103 missing symbol Alpha'; ToolName = 'Bash'; Target = 'dotnet build'; IsError = $true }
    )
    $iCard = [PQShell.Modern.Observatory.WorkerCardSnapshot]@{ Slot = 2; Repo = 'demo'; TicketId = 'T-42'; Title = 'Fix parser'; RecentEntries = $iEntries }
    $insp.Open($iCard)
    Assert-Case 'inspector: open sets slot, 4 filter pills, Detailed default, 4 visible lines' (
        $insp.IsOpen -and $insp.Slot -eq 2 -and
        [PQShell.Modern.Observatory.ExpandedInspectorController]::FilterPills.Count -eq 4 -and
        $insp.Verbosity -eq $V::Detailed -and $insp.MatchCount -eq 4
    )
    $insp.NotifyUserScrolledUp()
    $insp.SearchQuery = 'ALPHA'
    $mRaw = $insp.MatchCount
    $insp.SearchQuery = 'parser'
    $mSummary = $insp.MatchCount
    $insp.SearchQuery = ''
    $insp.Category = $FC::Errors
    $mErr = $insp.MatchCount
    $insp.Category = $FC::Notes
    $mNotes = $insp.MatchCount
    $insp.Category = $FC::Tools
    $mTools = $insp.MatchCount
    $insp.Verbosity = $V::RawDetails
    $stillPaused = -not $insp.IsPinnedToBottom
    $insp.Category = $FC::All
    $iCard2 = [PQShell.Modern.Observatory.WorkerCardSnapshot]@{
        Slot = 2; Repo = 'demo'; TicketId = 'T-42'; Title = 'Fix parser';
        RecentEntries = [PQShell.Modern.Observatory.WorkerActivityEntry[]]@($iEntries[3], [PQShell.Modern.Observatory.WorkerActivityEntry]@{ TimestampUtc = $baseTime.AddSeconds(5); Kind = $K::AgentNote; Summary = 'New note while reading'; RawDetail = 'details' })
    }
    $insp.UpdateCard($iCard2)
    $unreadBeforeJump = $insp.UnreadCount
    $insp.JumpToLatest()
    Assert-Case 'inspector: case-insensitive search + filters preserve manual scrollback until JumpToLatest' (
        $mRaw -eq 1 -and $mSummary -eq 2 -and $mErr -eq 1 -and $mNotes -eq 1 -and $mTools -eq 2 -and
        $stillPaused -and $unreadBeforeJump -eq 1 -and
        $insp.IsPinnedToBottom -and $insp.UnreadCount -eq 0 -and $insp.MatchCount -eq 5
    )
    $stopRec2 = [PQShell.Modern.Observatory.Tests.StopRecorder]::new()
    $spOk = $insp.StopAfterPass($stopRec2)
    $htNo = $insp.Halt($stopRec2, [Func[PQShell.Modern.Observatory.WorkerStopRequest, bool]]{ param($r) $false })
    $htYes = $insp.Halt($stopRec2, [Func[PQShell.Modern.Observatory.WorkerStopRequest, bool]]{ param($r) $true })
    $availActions = @($insp.AvailableJumpActions($hooks))
    $emptyActions = @($insp.AvailableJumpActions($emptyHooks))
    Assert-Case 'inspector: stop/halt delegation + available jump actions hide unwired hooks' (
        $spOk -and -not $htNo -and $htYes -and $stopRec2.Requests.Count -eq 2 -and
        $stopRec2.Requests[0].Marker -ceq 'STOP-worker__2' -and $stopRec2.Requests[1].Level -ceq 'halt' -and
        $availActions.Count -eq 3 -and $emptyActions.Count -eq 0
    )
    $insp.Close()
    Assert-Case 'inspector: close clears open state and search' (-not $insp.IsOpen -and $insp.SearchQuery -ceq '')

    # Recently finished strip controller
    $collapseRec = [PQShell.Modern.Observatory.Tests.BoolRecorder]::new()
    $onCollapse = [Action[bool]][Delegate]::CreateDelegate([Action[bool]], $collapseRec, 'Record')
    $strip = [PQShell.Modern.Observatory.RecentlyFinishedStripController]::new($false, $onCollapse)
    $finList = [PQShell.Modern.Observatory.FinishedWorkerSummary[]]@(
        [PQShell.Modern.Observatory.FinishedWorkerSummary]@{ Slot = 1; Repo = 'alpha'; TicketId = 'A-1'; Outcome = 'broken'; StatusBefore = 'In Progress'; StatusAfter = 'Broken'; Duration = [TimeSpan]::FromSeconds(95); CostUsd = [decimal]0.42; FinishedAtUtc = $baseTime.AddMinutes(-5) },
        [PQShell.Modern.Observatory.FinishedWorkerSummary]@{ Slot = 2; Repo = 'beta'; TicketId = 'B-2'; Outcome = 'moved'; StatusBefore = 'In Progress'; StatusAfter = 'Implemented'; Duration = [TimeSpan]::FromSeconds(240); CostUsd = [decimal]1.25; FinishedAtUtc = $baseTime.AddMinutes(-1) }
    )
    $strip.Update($finList, $hooks)
    $strip.ToggleCollapsed()
    $strip.ToggleCollapsed()
    $openFin = $strip.OpenItem($strip.Items[0], $hooks)
    $stripRoles = @([PQShell.Modern.Observatory.RecentlyFinishedStripController]::AllRolesUsed())
    $badStripRoles = @($stripRoles | Where-Object { -not $known.Contains($_) -or $_.StartsWith('#') })
    $strip.Update($finList, $emptyHooks)
    Assert-Case 'strip: newest-first items, badges, transitions, duration/cost, collapse persistence, click-to-open, KnownUiKitRoles' (
        $strip.Count -eq 2 -and
        $strip.Items[0].RepoTicket -ceq 'beta:B-2' -and $strip.Items[0].VerdictBadge -ceq '[MOVED]' -and
        $strip.Items[0].StatusTransition -ceq 'In Progress -> Implemented' -and $strip.Items[0].DurationText -ceq '04m 00s' -and $strip.Items[0].CostText -ceq '~$1.25' -and
        $strip.Items[1].VerdictBadge -ceq '[BROKEN]' -and
        $collapseRec.Values.Count -eq 2 -and $collapseRec.Values[0] -and -not $collapseRec.Values[1] -and
        $openFin.Handled -and -not $strip.Items[0].CanOpenTicket -and $badStripRoles.Count -eq 0
    )

    # Empty state controller (all 4 reasons)
    $esc = [PQShell.Modern.Observatory.ObservatoryEmptyStateController]::new()
    $upcoming = [PQShell.Modern.Observatory.ObservatoryQueuedTicket[]]@([PQShell.Modern.Observatory.ObservatoryQueuedTicket]@{ Repo = 'demo'; TicketId = 'Q-9'; Target = 'demo:Q-9'; Status = 'Approved'; IsPinned = $true })
    $badges4 = @()
    foreach ($rName in @('Idle', 'Paused', 'Stopped', 'ProviderLimit')) {
        $er = [Enum]::Parse([PQShell.Modern.Observatory.ObservatoryEmptyReason], $rName)
        $esc.Update([PQShell.Modern.Observatory.ObservatoryEmptyState]@{ Reason = $er; UpcomingTickets = $upcoming }, $hooks)
        $badges4 += $esc.Presentation.Badge
    }
    $startRes = $esc.TriggerStartWorker($hooks, $upcoming[0])
    $esc.Update([PQShell.Modern.Observatory.ObservatoryEmptyState]@{ Reason = $ER::Idle }, $emptyHooks)
    $emptyRoles = @([PQShell.Modern.Observatory.ObservatoryEmptyStateController]::AllRolesUsed())
    $badEmptyRoles = @($emptyRoles | Where-Object { -not $known.Contains($_) -or $_.StartsWith('#') })
    Assert-Case 'empty ctl: all 4 reasons have distinct badges, Start Worker gated & routed, KnownUiKitRoles' (
        ($badges4 -join ',') -ceq '[IDLE],[PAUSED],[STOPPED],[LIMIT]' -and
        $startRes.Handled -and -not $esc.Presentation.ShowStartWorkerButton -and $badEmptyRoles.Count -eq 0
    )

    # Composite view-state controller
    $vc = [PQShell.Modern.Observatory.ObservatoryViewStateController]::new($hooks, $false, $onCollapse, $V::Concise)
    $DM = [PQShell.Modern.Observatory.ObservatoryDisplayMode]
    Assert-Case 'view ctl: initial mode is Empty' ($vc.DisplayMode -eq $DM::Empty)
    $vc.UpdateViewport(1920, 1080)
    $snapActive = [PQShell.Modern.Observatory.ObservatorySnapshot]@{
        Sequence = 1;
        ActiveWorkers = [PQShell.Modern.Observatory.WorkerCardSnapshot[]]@($iCard);
        RecentlyFinished = $finList;
        QuietWarningCount = 1;
    }
    $vc.UpdateSnapshot($snapActive)
    $modeWall = $vc.DisplayMode
    $expanded = $vc.ExpandSlot(2)
    $modeInsp = $vc.DisplayMode
    $snapGone = [PQShell.Modern.Observatory.ObservatorySnapshot]@{
        Sequence = 2;
        ActiveWorkers = [PQShell.Modern.Observatory.WorkerCardSnapshot[]]@();
        RecentlyFinished = $finList;
        EmptyState = [PQShell.Modern.Observatory.ObservatoryEmptyState]@{ Reason = $ER::Paused; Headline = 'Paused' };
    }
    $vc.UpdateSnapshot($snapGone)
    Assert-Case 'view ctl: Empty -> TileWall -> ExpandedInspector -> auto-exit to Empty when worker finishes' (
        $modeWall -eq $DM::TileWall -and $expanded -and $modeInsp -eq $DM::ExpandedInspector -and
        $vc.DisplayMode -eq $DM::Empty -and $null -eq $vc.ExpandedSlot -and
        $vc.RecentStrip.Count -eq 2 -and $vc.EmptyState.Presentation.Reason -eq $ER::Paused
    )

    # Static checks for the 4 new WPF control files
    $rxColorWpf = [regex]'\bColor\.From|new\s+SolidColorBrush|\bBrushes\.|\bSystemColors\b|"#[0-9A-Fa-f]{3,8}"'
    $inspCtl = [IO.File]::ReadAllText((Join-Path $src 'WorkerExpandedInspectorControl.cs'))
    $stripCtl = [IO.File]::ReadAllText((Join-Path $src 'RecentlyFinishedStripControl.cs'))
    $emptyCtl = [IO.File]::ReadAllText((Join-Path $src 'ObservatoryEmptyStateControl.cs'))
    $viewCtl = [IO.File]::ReadAllText((Join-Path $src 'WorkerObservatoryView.cs'))
    $inspCode = ([regex]'(?s)/\*.*?\*/|//[^\r\n]*').Replace($inspCtl, '')
    $stripCode = ([regex]'(?s)/\*.*?\*/|//[^\r\n]*').Replace($stripCtl, '')
    $emptyCode = ([regex]'(?s)/\*.*?\*/|//[^\r\n]*').Replace($emptyCtl, '')
    $viewCode = ([regex]'(?s)/\*.*?\*/|//[^\r\n]*').Replace($viewCtl, '')
    Assert-Case 'wpf controls: zero color construction, resolver brushes, Esc/Back/virtualized/collapse/Start Worker/UniformGrid' (
        -not $rxColorWpf.IsMatch($inspCode) -and -not $rxColorWpf.IsMatch($stripCode) -and
        -not $rxColorWpf.IsMatch($emptyCode) -and -not $rxColorWpf.IsMatch($viewCode) -and
        $inspCode.Contains('Key.Escape') -and $inspCode.Contains('Back to Grid') -and
        $inspCode.Contains('VirtualizingPanel.SetIsVirtualizing') -and $inspCode.Contains('resolver.ResolveBrush') -and
        $stripCode.Contains('ToggleCollapsed') -and $stripCode.Contains('resolver.ResolveBrush') -and
        $emptyCode.Contains('Start Worker') -and $emptyCode.Contains('ShowStartWorkerButton') -and $emptyCode.Contains('resolver.ResolveBrush') -and
        $viewCode.Contains('UniformGrid') -and $viewCode.Contains('WorkerCardControl') -and $viewCode.Contains('resolver.ResolveBrush')
    )

    # ---- IWorkerObservatoryFeed read-only reflection contract & static guards ----
    $feedType = [PQShell.Modern.Observatory.IWorkerObservatoryFeed]
    $feedProps = @($feedType.GetProperties())
    $feedEvents = @($feedType.GetEvents())
    $feedMethods = @($feedType.GetMethods() | Where-Object { -not $_.IsSpecialName } | ForEach-Object { $_.Name })
    Assert-Case 'feed: IWorkerObservatoryFeed is strictly read-only seam' ($feedProps.Count -eq 1 -and $feedProps[0].Name -ceq 'CurrentSnapshot' -and -not $feedProps[0].CanWrite -and $feedEvents.Count -eq 1 -and $feedEvents[0].Name -ceq 'SnapshotUpdated' -and ($feedMethods -join ',') -ceq 'GetWorkerEntries')

    # =========================================================================
    # CANONR-1017: ModernUiState Observatory fields, panel module, shell wiring, glyphs, help, W2/W3/W8
    # =========================================================================
    $obsStateDir = Join-Path $tmp 'obs-state'
    $null = New-Item -ItemType Directory -Force $obsStateDir
    [IO.File]::WriteAllText((Join-Path $obsStateDir 'modern-ui-state.json'), '{"SchemaVersion":1,"Theme":"Light"}')
    $stDef = [PQShell.Modern.State.ModernUiStateStore]::Load($obsStateDir)
    Assert-Case 'state: older JSON gets Observatory defaults' (
        -not $stDef.ObservatoryRawDetailsDefault -and
        -not $stDef.ObservatoryRecentStripCollapsed -and
        $stDef.ObservatoryQuietWarningSeconds -eq 180 -and
        $stDef.ObservatoryViewMode -ceq 'tiles'
    )
    $stNorm = [PQShell.Modern.State.ModernUiStateStore]
    Assert-Case 'state: quiet threshold clamps and view mode normalizes' (
        $stNorm::NormalizeObservatoryQuietWarningSeconds(0) -eq 180 -and
        $stNorm::NormalizeObservatoryQuietWarningSeconds(-5) -eq 180 -and
        $stNorm::NormalizeObservatoryQuietWarningSeconds(5) -eq 15 -and
        $stNorm::NormalizeObservatoryQuietWarningSeconds(9999) -eq 3600 -and
        $stNorm::NormalizeObservatoryViewMode('bad-mode') -ceq 'tiles' -and
        $stNorm::NormalizeObservatoryViewMode('WORKERS') -ceq 'workers' -and
        $stNorm::NormalizeObservatoryViewMode('RECENT-PASSES') -ceq 'recent-passes'
    )
    $stDef.ObservatoryRawDetailsDefault = $true
    $stDef.ObservatoryRecentStripCollapsed = $true
    $stDef.ObservatoryQuietWarningSeconds = 240
    $stDef.ObservatoryViewMode = 'recent-passes'
    [PQShell.Modern.State.ModernUiStateStore]::Save($stDef, $obsStateDir)
    $stReload = [PQShell.Modern.State.ModernUiStateStore]::Load($obsStateDir)
    Assert-Case 'state: Observatory settings round-trip cleanly' (
        $stReload.ObservatoryRawDetailsDefault -and
        $stReload.ObservatoryRecentStripCollapsed -and
        $stReload.ObservatoryQuietWarningSeconds -eq 240 -and
        $stReload.ObservatoryViewMode -ceq 'recent-passes'
    )

    $modernRoot = Join-Path $root 'tools/harness/portfolio/gui/modern'
    $panelText = [IO.File]::ReadAllText((Join-Path $src 'WorkerObservatoryPanelModule.cs'))
    $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules/PqModuleRegistry.cs'))
    $shellText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui/ModernShellWindow.cs'))
    $hostText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Host/PqKitHost.cs'))
    $bootText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui/BootstrapShellSpec.cs'))
    $glyphText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Host/PqKitGlyphs.cs'))
    $helpTopicsText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Help/PqContextHelpTopics.cs'))
    $helpCatalogText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Help/PqContextHelpCatalog.cs'))
    $legacyPanelText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui/Panels/ActiveWorkersPanelModule.cs'))

    Assert-Case 'panel module: IPqPanelModule, Tab/TearOffWindow, secondary-monitor spec, switchable views, read-only Feed' (
        $panelText.Contains('class WorkerObservatoryPanelModule : IPqPanelModule') -and
        $panelText.Contains('PqModuleHostMode.TearOffWindow') -and
        $panelText.Contains('WindowKind.SinglePage') -and
        $panelText.Contains('Modal = false') -and
        $panelText.Contains('Math.Max(1280,') -and
        $panelText.Contains('Math.Max(820,') -and
        $panelText.Contains('HelpSurface = HelpTopicKey') -and
        $panelText.Contains('HelpId = HelpTopicKey') -and
        $panelText.Contains('Live Observatory') -and
        $panelText.Contains('Active Workers') -and
        $panelText.Contains('Recent Passes') -and
        $panelText.Contains('public IWorkerObservatoryFeed Feed') -and
        $panelText.Contains('BuildWorkersTable(') -and
        $legacyPanelText.Contains('internal (PqDataTableHost<PortfolioWorkerItem> Host, ListSpec<PortfolioWorkerItem> Spec) BuildWorkersTable')
    )
    $dataSvcText = [IO.File]::ReadAllText((Join-Path $dataSrc 'FilePortfolioDataService.cs'))
    $cardCtlText = [IO.File]::ReadAllText((Join-Path $src 'WorkerCardControl.cs'))
    $inspCtlText = [IO.File]::ReadAllText((Join-Path $src 'WorkerExpandedInspectorControl.cs'))
    Assert-Case 'pinned worker: launch wording, tolerant JSON reader, table cell/filter, and card/inspector pills (CANONR-1380)' (
        $panelText.Contains('observatory.start-project-worker') -and
        $panelText.Contains('prioritizes one project') -and
        $panelText.Contains('general queue') -and
        $panelText.Contains('returning automatically') -and
        $panelText.Contains('-StrictRepo') -and
        -not $panelText.Contains('takes tickets of one project only') -and
        $dataSvcText.Contains('PinnedRepo = GetString(el, "pinnedRepo")') -and
        $dataSvcText.Contains('StrictRepo = GetBool(el, "strictRepo", false)') -and
        $dataSvcText.Contains('WorkMode = GetString(el, "workMode")') -and
        $legacyPanelText.Contains('string pinLabel = w.FormatPinLabel();') -and
        $legacyPanelText.Contains('w.FormatPinLabel()') -and
        $cardCtlText.Contains('PortfolioWorkerItem.FormatPinLabel(c.PinnedRepo, c.StrictRepo, c.WorkMode)') -and
        $inspCtlText.Contains('PortfolioWorkerItem.FormatPinLabel(c.PinnedRepo, c.StrictRepo, c.WorkMode)')
    )
    $navHooksText = [IO.File]::ReadAllText((Join-Path $src 'ObservatoryNavigationHooks.cs'))
    $pageCmdsText = $panelText.Substring($panelText.IndexOf('private KitCommand[] BuildPageCommands()'))
    $pageCmdsText = $pageCmdsText.Substring(0, $pageCmdsText.IndexOf('private KitCommand[] BuildViewCommands()'))
    $pageBarCount = ([regex]::Matches($pageCmdsText, 'Place = CommandPlace\.Bar')).Count
    Assert-Case 'start modes: 1 Pass and Drain bar commands, hook actions, shell wiring, compact header (CANONR-1396)' (
        $panelText.Contains('observatory.start-one-pass') -and
        $panelText.Contains('observatory.start-drain') -and
        $panelText.Contains('"1 Pass"') -and
        $panelText.Contains('"Drain"') -and
        $panelText.Contains('-MaxTickets 1') -and
        $panelText.Contains('-Drain') -and
        $panelText.Contains('StartSinglePass()') -and
        $panelText.Contains('StartDrain()') -and
        $pageBarCount -le 7 -and
        $pageCmdsText.Contains('observatory.stop-all') -and
        $pageCmdsText.Contains('observatory.abort-all') -and
        $navHooksText.Contains('StartSinglePass') -and
        $navHooksText.Contains('StartDrain') -and
        $navHooksText.Contains('StartSinglePassHandler') -and
        $navHooksText.Contains('StartDrainHandler') -and
        $shellText.Contains('StartSinglePassHandler') -and
        $shellText.Contains('StartDrainHandler') -and
        $shellText.Contains('WorkerStartMode.SinglePass') -and
        $shellText.Contains('WorkerStartMode.Drain') -and
        $shellText.Contains('1-pass portfolio worker') -and
        $shellText.Contains('drain portfolio worker')
    )
    Assert-Case 'shell wiring: registry, navigation hooks, WorkerObservatoryFeed, host settings, glyphs' (
        $regText.Contains('PqSurfaceIds.WorkerObservatory => CreateWorkerObservatoryModule') -and
        $regText.Contains('WorkerObservatoryModule') -and
        $regText.Contains('IWorkerObservatoryFeed? WorkerObservatoryFeed') -and
        $shellText.Contains('BuildObservatoryNavigationHooks()') -and
        $shellText.Contains('OpenTicketWorkbenchHandler') -and
        $shellText.Contains('FallbackOpenSpecHandler') -and
        $shellText.Contains('OpenCodeChangesDiffHandler') -and
        $shellText.Contains('OpenProjectWorkspaceHandler') -and
        $shellText.Contains('StartWorkerHandler') -and
        $shellText.Contains('FallbackStartWorkerHandler') -and
        $shellText.Contains('IWorkerObservatoryFeed? WorkerObservatoryFeed') -and
        $hostText.Contains('ObservatorySettingsChanged') -and
        $hostText.Contains('SetObservatoryRawDetailsDefault') -and
        $hostText.Contains('SetObservatoryRecentStripCollapsed') -and
        $hostText.Contains('SetObservatoryQuietWarningSeconds') -and
        $hostText.Contains('SetObservatoryViewMode') -and
        $bootText.Contains('observatory-settings') -and
        $bootText.Contains('observatory.view-mode') -and
        $bootText.Contains('observatory.raw-details') -and
        $bootText.Contains('observatory.recent-strip-collapsed') -and
        $bootText.Contains('observatory.quiet-warning-seconds') -and
        $glyphText.Contains('"action.observatory-tiles"') -and
        $glyphText.Contains('"action.observatory-raw"') -and
        $glyphText.Contains('"action.observatory-strip"') -and
        $glyphText.Contains('"action.observatory-expand"')
    )
    Assert-Case 'help: module.worker-observatory anchors and house style' (
        $helpCatalogText.Contains('AddModule("worker-observatory", "Worker Observatory")') -and
        $helpTopicsText.Contains('"tile-wall"') -and
        $helpTopicsText.Contains('"expand-filters"') -and
        $helpTopicsText.Contains('"stall-warnings"') -and
        $helpTopicsText.Contains('"recently-finished"') -and
        $helpTopicsText.Contains('"empty-state"') -and
        $helpTopicsText.Contains('"table-views"') -and
        -not $helpTopicsText.Contains('...') -and
        $helpTopicsText -notmatch '[\u2013\u2014]'
    )

    function Strip-CsComments([string]$Text) {
        $rx = [regex]'(?s)/\*.*?\*/|//[^\r\n]*'
        return $rx.Replace($Text, '')
    }
    $rxNet = [regex]'\b(TcpListener|TcpClient|UdpClient|HttpListener|WebListener|IPEndPoint|IPAddress|Socket)\b|System\.Net\.Sockets'
    $rxHex = [regex]'"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"'
    $rxWpf = [regex]'(?m)^\s*using\s+(?:System\.Windows|Sza\.UiKit)\b'
    $rxMut = [regex]'\b(StopAsync|PauseAsync|ResumeAsync|HoldRepositoryAsync|HoldTargetAsync|RunTicketNowAsync|Process\.Kill)\b'
    $rxW2Control = [regex]'\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b'
    $rxW2Template = [regex]'\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b'
    $rxW2KitStyle = [regex]'"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"'
    $rxW2WinSub = [regex]':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b'
    $rxW3Colour = [regex]'\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"'
    $rxW8WinForms = [regex]'\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b'

    $guardSelfOk = (
        $rxNet.IsMatch('new TcpListener()') -and
        $rxHex.IsMatch('var c = "#AABBCC";') -and
        $rxWpf.IsMatch('using System.Windows;') -and
        $rxMut.IsMatch('await dataService.StopAsync();') -and
        $rxW2Control.IsMatch('var b = new Button();') -and
        $rxW2Template.IsMatch('var t = new DataTemplate();') -and
        $rxW2KitStyle.IsMatch('x = "Kit.PrimaryButton";') -and
        $rxW2WinSub.IsMatch('class W : KitWindow') -and
        $rxW3Colour.IsMatch('var c = Color.FromRgb(1, 2, 3);') -and
        $rxW8WinForms.IsMatch('MessageBox.Show("x");')
    )
    $obsXaml = @(Get-ChildItem -LiteralPath $src -Filter '*.xaml' -Recurse -File)
    $obsFiles = @(Get-ChildItem -LiteralPath $src -Filter '*.cs' -File)
    $wpfAllowed = @('WorkerCardControl.cs', 'WorkerExpandedInspectorControl.cs', 'RecentlyFinishedStripControl.cs', 'ObservatoryEmptyStateControl.cs', 'WorkerObservatoryView.cs', 'WorkerObservatoryPanelModule.cs')
    $guardClean = $guardSelfOk -and $obsXaml.Count -eq 0 -and $obsFiles.Count -ge 16
    foreach ($of in $obsFiles) {
        $raw = [IO.File]::ReadAllText($of.FullName)
        $noComments = Strip-CsComments $raw
        $wpfBad = $rxWpf.IsMatch($noComments) -and ($of.Name -notin $wpfAllowed)
        $w2CtlBad = $rxW2Control.IsMatch($noComments) -and ($of.Name -eq 'WorkerObservatoryPanelModule.cs' -or $of.Name -notin $wpfAllowed)
        if ($rxNet.IsMatch($noComments) -or $rxHex.IsMatch($noComments) -or $wpfBad -or $raw.Contains('...') -or
            $w2CtlBad -or $rxW2Template.IsMatch($noComments) -or $rxW2KitStyle.IsMatch($noComments) -or
            $rxW2WinSub.IsMatch($noComments) -or $rxW3Colour.IsMatch($noComments) -or $rxW8WinForms.IsMatch($noComments)) {
            $guardClean = $false
            Assert-Case "guard: clean Observatory/$($of.Name)" $false
        }
        if ($of.Name -in @('WorkerStallDetector.cs', 'WorkerObservatoryCoordinator.cs') -and $rxMut.IsMatch($noComments)) {
            $guardClean = $false
            Assert-Case "guard: non-auto-stop $($of.Name)" $false
        }
    }
    Assert-Case 'guard: zero network ports, zero raw hex, zero WPF outside 6 WPF files, zero W2-template/W2-kit-style/W2-win-sub/W3/W8, zero ellipses, zero auto-stop' $guardClean
}
finally {
    $env:CODEX_HOME = $null
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
}
if ($script:failed) { exit 1 }
exit 0
