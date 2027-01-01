#requires -Version 7.0
# CANONR-1147, CANONR-1148 & CANONR-1149 (children 2/5, 3/5, 4/5 of CANONR-1140): pure-.NET Ticket Flow Board
# models, stage mapper, 4-tier timestamp resolver, aggregator, MoveQueueRowAsync, TicketFlowActionController,
# TicketFlowThemeAdapter (WCAG AA + glyphs), stepper/card/board view-models and controllers, and W2/W3/W8 guards.
# Compiles pure-.NET sources in-process with Add-Type (/define:PQSHELL_FLOWBOARD_CORE_ONLY, no WPF, no dotnet build).
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$modernRoot = Join-Path $root 'tools/harness/portfolio/gui/modern'
$dataSrc = Join-Path $modernRoot 'Data'
$stateSrc = Join-Path $modernRoot 'State'
$tablesSrc = Join-Path $modernRoot 'Tables'
$dashSrc = Join-Path $modernRoot 'Dashboard'
$wbSrc = Join-Path $modernRoot 'Workbench'
$flowSrc = Join-Path $modernRoot 'FlowBoard'

$script:passed = 0
$script:failed = 0

function Assert-Case([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) {
        $script:passed++
        "PASS $Name"
    }
    else {
        $script:failed++
        if ($Detail) { "FAIL $Name - $Detail" } else { "FAIL $Name" }
    }
}

function Remove-CsCommentsAndStrings([string]$Text) {
    $rx = [regex]::new('(?s)//[^\r\n]*|/\*.*?\*/|@"(?:""|[^"])*"|"(?:\\.|[^"\\])*"|''(?:\\.|[^''\\])*''')
    return $rx.Replace($Text, {
            param($m)
            $v = $m.Value
            if ($v.StartsWith('//') -or $v.StartsWith('/*')) { return ' ' }
            return '""'
        })
}

$sourcePaths = @(
    (Join-Path $stateSrc 'ModernUiState.cs'),
    (Join-Path $tablesSrc 'PqTableState.cs'),
    (Join-Path $dataSrc 'PortfolioModels.cs'),
    (Join-Path $dataSrc 'IPortfolioDataService.cs'),
    (Join-Path $dataSrc 'FilePortfolioDataService.cs'),
    (Join-Path $dashSrc 'CommandLogConsoleController.cs'),
    (Join-Path $dashSrc 'DashboardControllers.cs'),
    (Join-Path $wbSrc 'DependencyGraphModels.cs'),
    (Join-Path $wbSrc 'TicketWorkbenchDocument.cs'),
    (Join-Path $wbSrc 'TicketActionStripController.cs'),
    (Join-Path $flowSrc 'TicketFlowModels.cs'),
    (Join-Path $flowSrc 'TicketFlowStageMapper.cs'),
    (Join-Path $flowSrc 'TicketFlowTimestampResolver.cs'),
    (Join-Path $flowSrc 'TicketFlowBoardService.cs'),
    (Join-Path $flowSrc 'TicketFlowActionController.cs'),
    (Join-Path $flowSrc 'TicketFlowThemeAdapter.cs'),
    (Join-Path $flowSrc 'TicketFlowStageStepperControl.cs'),
    (Join-Path $flowSrc 'TicketFlowCardControl.cs'),
    (Join-Path $flowSrc 'TicketFlowBoardView.cs')
)

$refs = @(
    'System.Text.Json', 'System.Text.RegularExpressions', 'System.Collections', 'System.Linq',
    'System.Runtime', 'System.Runtime.Extensions', 'System.Memory', 'System.Text.Encoding.Extensions',
    'System.IO.FileSystem', 'System.Diagnostics.Process', 'System.ComponentModel.Primitives',
    'System.Security.Cryptography', 'System.Threading', 'System.Threading.Thread',
    'System.Threading.Tasks', 'System.ObjectModel', 'netstandard'
)

$tmp = Join-Path $root "temp/pqshell-flow-board-$PID"
$null = New-Item -ItemType Directory -Force $tmp

$helperSource = @'
#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.Workbench;

namespace PQShell.Modern.FlowBoard.Tests
{
    public static class TestHelpers
    {
        public static TicketFlowBoardService CreateService(DateTimeOffset nowUtc, int[] alivePids, int quietThresholdMinutes = 3)
        {
            var alive = new HashSet<int>(alivePids ?? Array.Empty<int>());
            return new TicketFlowBoardService(
                clockUtc: () => nowUtc,
                processAliveChecker: (pid, _) => alive.Contains(pid),
                quietThresholdMinutes: quietThresholdMinutes);
        }

        public static FileStream OpenSharedReadHold(string path)
        {
            return new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        }

        public static FileStream OpenSharedReadWriteHold(string path)
        {
            return new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.ReadWrite | FileShare.Delete);
        }
    }

    public sealed class RecordingScriptRunner
    {
        public List<string> Calls { get; } = new List<string>();
        public Func<string, IReadOnlyList<string>, PortfolioCliResult>? Handler { get; set; }

        public Task<PortfolioCliResult> RunAsync(string scriptPath, IReadOnlyList<string> args, CancellationToken ct)
        {
            string entry = Path.GetFileName(scriptPath) + "|" + string.Join(" ", args);
            Calls.Add(entry);
            PortfolioCliResult res = Handler != null
                ? Handler(scriptPath, args)
                : new PortfolioCliResult { ExitCode = 0, Output = "ok" };
            return Task.FromResult(res);
        }

        public FilePortfolioDataService CreateService(string portfolioRoot)
        {
            return new FilePortfolioDataService(
                portfolioRootOverride: portfolioRoot,
                pqScriptPathOverride: @"X:\fake\pq.ps1",
                specDraftScriptPathOverride: @"X:\fake\spec-draft.ps1",
                pwshExePathOverride: null,
                scriptRunner: RunAsync,
                updateScriptPathOverride: @"X:\fake\update.ps1");
        }
    }

    public sealed class FakeWorkbenchOpener : ITicketWorkbenchOpener
    {
        public List<string> Opened { get; } = new List<string>();
        public bool ReturnValue { get; set; } = true;

        public bool OpenTicket(string repoKey, string ticketId, string? specPath = null)
        {
            Opened.Add($"{repoKey}:{ticketId}|{specPath ?? string.Empty}");
            return ReturnValue;
        }
    }

    public sealed class FakeSelectiveSessionLauncher : ISelectiveSessionLauncher
    {
        public List<SelectiveSessionRequest> Requests { get; } = new List<SelectiveSessionRequest>();
        public bool LaunchSuccess { get; set; } = true;

        public Task<SelectiveSessionLaunchResult> LaunchAsync(SelectiveSessionRequest request, CancellationToken ct)
        {
            Requests.Add(request);
            return Task.FromResult(new SelectiveSessionLaunchResult
            {
                Launched = LaunchSuccess,
                Message = LaunchSuccess ? $"launched {request.Target}" : "launch failed"
            });
        }
    }

    public sealed class FakeWorkerObservatoryOpener : IWorkerObservatoryOpener
    {
        public List<string> Opened { get; } = new List<string>();
        public bool ReturnValue { get; set; } = true;

        public bool OpenWorker(int slot, string? repoKey = null, string? ticketId = null)
        {
            Opened.Add($"#{slot}|{repoKey ?? string.Empty}:{ticketId ?? string.Empty}");
            return ReturnValue;
        }
    }
}
'@

try {
    $helperCsPath = Join-Path $tmp 'TestHelpers.cs'
    [IO.File]::WriteAllText($helperCsPath, $helperSource, [Text.UTF8Encoding]::new($false))
    $savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
    $env:PQSHELL_FILEDO_DISABLE = '1'
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $root -ScratchDir $tmp
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $root
    Add-Type -Path ($sourcePaths + @($feSupport.BridgeSourcePath, $helperCsPath)) -ReferencedAssemblies ($refs + $feSupport.ExtraRefs + $atomicSupport.ExtraRefs) -CompilerOptions @('/nullable:enable', '/define:PQSHELL_FLOWBOARD_CORE_ONLY', '/warnaserror:CS0108,CS0162,CS0164,CS0168,CS0219,CS0414,CS0649,CS1998') -IgnoreWarnings

    $nowUtc = [DateTimeOffset]::Parse('2026-12-26T14:00:00Z', [Globalization.CultureInfo]::InvariantCulture)
    $utf8NoBom = [Text.UTF8Encoding]::new($false)

    function Write-Utf8([string]$Path, [string]$Content) {
        $dir = Split-Path $Path -Parent
        if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Force $dir }
        [IO.File]::WriteAllText($Path, $Content, $utf8NoBom)
    }

    # --- 1. Stage mapper: 6 primary stages + 10 overlays + precedence + prior primary stage ---
    $stageMap = @(
        @{ Raw = 'Draft'; Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::Draft; Step = 0; Overlay = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::None; Badge = '' },
        @{ Raw = 'Approved'; Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::Approved; Step = 1; Overlay = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::None; Badge = '' },
        @{ Raw = 'Tactical'; Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::Tactical; Step = 2; Overlay = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::None; Badge = '' },
        @{ Raw = 'In Progress'; Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::InProgress; Step = 3; Overlay = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::None; Badge = '' },
        @{ Raw = 'Implemented'; Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::Implemented; Step = 4; Overlay = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::None; Badge = '' },
        @{ Raw = 'Verified'; Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::Verified; Step = 5; Overlay = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::None; Badge = '' },
        @{ Raw = 'Partial'; Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::InProgress; Step = 3; Overlay = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::Partial; Badge = '[PARTIAL]' },
        @{ Raw = 'Broken'; Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::InProgress; Step = 3; Overlay = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::Broken; Badge = '[BROKEN]' },
        @{ Raw = 'BlockNeedUserTest'; Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::Implemented; Step = 4; Overlay = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::BlockNeedUserTest; Badge = '[TEST]' },
        @{ Raw = 'BlockQuestions'; Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::Draft; Step = 0; Overlay = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::BlockQuestions; Badge = '[BLOCKED]' },
        @{ Raw = 'BlockByOtherTask'; Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::Draft; Step = 0; Overlay = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::BlockByOtherTask; Badge = '[BLOCKED]' },
        @{ Raw = 'BlockExternal'; Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::Draft; Step = 0; Overlay = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::BlockExternal; Badge = '[BLOCKED]' },
        @{ Raw = 'Archived'; Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::Verified; Step = 5; Overlay = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::None; Badge = '' }
    )
    $allMapOk = $true
    $mapDetail = ''
    foreach ($c in $stageMap) {
        $m = [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::Map($c.Raw, $false, $false, $false, $null)
        if ($m.PrimaryStage -ne $c.Stage -or $m.StageStepIndex -ne $c.Step -or $m.OverlayState -ne $c.Overlay -or $m.OverlayBadgeText -cne $c.Badge) {
            $allMapOk = $false
            $mapDetail = "raw=$($c.Raw) got=$($m.PrimaryStage)/$($m.StageStepIndex)/$($m.OverlayState)/$($m.OverlayBadgeText)"
            break
        }
    }
    Assert-Case 'stage-mapper-primary-and-status-overlays' $allMapOk $mapDetail

    $mPriorQ = [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::Map('BlockQuestions', $false, $false, $false, 'Tactical')
    $mPriorB = [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::Map('BlockByOtherTask', $false, $false, $false, 'Approved')
    $mPriorE = [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::Map('BlockExternal', $false, $false, $false, 'Implemented')
    $mHeld = [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::Map('Approved', $true, $false, $false, $null)
    $mIdle = [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::Map('Broken', $true, $true, $false, $null)
    $mQuar = [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::Map('Broken', $true, $true, $true, $null)
    $precOk = ($mPriorQ.PrimaryStage -eq [PQShell.Modern.FlowBoard.TicketFlowStage]::Tactical) `
        -and ($mPriorB.PrimaryStage -eq [PQShell.Modern.FlowBoard.TicketFlowStage]::Approved) `
        -and ($mPriorE.PrimaryStage -eq [PQShell.Modern.FlowBoard.TicketFlowStage]::Implemented) `
        -and ($mHeld.OverlayState -eq [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::Held -and $mHeld.OverlayBadgeText -ceq '[HELD]') `
        -and ($mIdle.OverlayState -eq [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::IdleStalled -and $mIdle.OverlayBadgeText -ceq '[STALLED]') `
        -and ($mQuar.OverlayState -eq [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::Quarantined -and $mQuar.OverlayBadgeText -ceq '[QUAR]')
    Assert-Case 'stage-mapper-prior-stage-and-overlay-precedence' $precOk

    $predOk = [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::IsRecentReadyStatus('Implemented') `
        -and [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::IsRecentReadyStatus('Verified') `
        -and [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::IsRecentReadyStatus('BlockNeedUserTest') `
        -and (-not [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::IsRecentReadyStatus('Draft')) `
        -and [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::IsArchivedStatus('Archived') `
        -and [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::IsBlockedOrHeld([PQShell.Modern.FlowBoard.TicketFlowOverlayState]::BlockByOtherTask, $false) `
        -and [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::IsBlockedOrHeld([PQShell.Modern.FlowBoard.TicketFlowOverlayState]::None, $true) `
        -and (-not [PQShell.Modern.FlowBoard.TicketFlowStageMapper]::IsBlockedOrHeld([PQShell.Modern.FlowBoard.TicketFlowOverlayState]::Partial, $false))
    Assert-Case 'stage-mapper-predicates' $predOk

    # --- 2. 4-tier timestamp resolver precedence ---
    $tsPortfolio = Join-Path $tmp 'ts-portfolio'
    Write-Utf8 (Join-Path $tsPortfolio 'run/ledger-alpha.json') (@'
{
  "repo": "alpha",
  "tickets": [
    { "id": "A-1", "status": "In Progress" },
    { "id": "A-2", "status": "Approved" }
  ],
  "enteredAt": [
    { "id": "A-1", "at": "2026-12-26T13:00:00Z" },
    { "id": "A-2", "at": "2026-12-26T10:00:00Z" }
  ]
}
'@)
    # Object-map format for enteredAt
    Write-Utf8 (Join-Path $tsPortfolio 'run/ledger-beta.json') (@'
{
  "repo": "beta",
  "enteredAt": {
    "OLD-9": "2026-12-26T12:30:00Z"
  }
}
'@)
    # Root events.jsonl + log/events-2026-12-26.pq.jsonl
    Write-Utf8 (Join-Path $tsPortfolio 'events.jsonl') (@(
            '{"v":1,"ts":"2026-12-26T11:00:00Z","ev":"ticket.transition","repo":"alpha","id":"A-1","d":{"from":"Approved","to":"In Progress"}}',
            '{"v":1,"ts":"2026-12-26T11:10:00Z","ev":"ticket.transition","repo":"alpha","id":"A-2","d":{"from":"Approved","to":"In Progress"}}',
            '{"v":1,"ts":"2026-12-26T11:50:00Z","ev":"ticket.transition","repo":"alpha","id":"A-2","d":{"from":"Tactical","to":"Implemented"}}',
            '{not valid json'
        ) -join "`n")
    Write-Utf8 (Join-Path $tsPortfolio 'log/events-2026-12-26.pq.jsonl') (@(
            '{"v":1,"ts":"2026-12-26T11:40:00Z","ev":"ticket.transition","repo":"alpha","id":"A-2","d":{"from":"Tactical","to":"In Progress"}}',
            '{"v":1,"ts":"2026-12-26T11:45:00Z","ev":"ticket.transition","repo":"alpha","id":"A-3","d":{"from":"Draft","to":"Approved"}}'
        ) -join "`n")
    # runs.jsonl
    Write-Utf8 (Join-Path $tsPortfolio 'runs.jsonl') (@(
            '{"repo":"alpha","id":"A-1","statusBefore":"Approved","statusAfter":"In Progress","finishedAt":"2026-12-26T09:00:00Z","outcome":"moved"}',
            '{"repo":"alpha","id":"A-4","statusBefore":"Approved","statusAfter":"Tactical","finishedAt":"2026-12-26T12:15:00Z","outcome":"moved","complexity":"35"}',
            '{"repo":"alpha","id":"A-4","statusBefore":"Tactical","statusAfter":"Tactical","finishedAt":"2026-12-26T13:55:00Z","outcome":"no-progress"}',
            '{"repo":"alpha","id":"A-5","statusBefore":"Approved","statusAfter":"Approved","finishedAt":"2026-12-26T13:50:00Z","outcome":"no-progress"}',
            'broken-json-line'
        ) -join "`n")

    $tsIdx = [PQShell.Modern.FlowBoard.TicketFlowTimestampResolver]::LoadPortfolioIndex($tsPortfolio, [string[]]@('alpha', 'beta'))

    # Tier 1 array format beats events/runs/catalog
    $r1 = [PQShell.Modern.FlowBoard.TicketFlowTimestampResolver]::Resolve($tsIdx, 'alpha', 'A-1', 'In Progress', '2026-12-26T08:00:00Z', '2026-12-25', $nowUtc, $null)
    Assert-Case 'timestamp-tier1-ledger-watch-array-precedence' ($r1.Source -ceq 'ledger-watch' -and $null -ne $r1.EnteredAt -and $r1.EnteredAt.ToUniversalTime().Hour -eq 13 -and $r1.EnteredAtText -match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$' -and $r1.AgeText -ceq '1h 0m') "got $($r1.Source) $($r1.EnteredAtText) $($r1.AgeText)"

    # Tier 1 object-map format + formerIds resolution
    $r1b = [PQShell.Modern.FlowBoard.TicketFlowTimestampResolver]::Resolve($tsIdx, 'beta', 'B-9', 'Approved', '2026-12-26T08:00:00Z', '2026-12-25', $nowUtc, [string[]]@('OLD-9'))
    Assert-Case 'timestamp-tier1-object-map-and-former-id' ($r1b.Source -ceq 'ledger-watch' -and $null -ne $r1b.EnteredAt -and $r1b.EnteredAt.ToUniversalTime().Minute -eq 30) "got $($r1b.Source) $($r1b.AgeText)"

    # Stale Tier 1 (snapshot says Approved, current is In Progress) falls through to latest matching Tier 2 event (ignoring non-matching Implemented event)
    $r2 = [PQShell.Modern.FlowBoard.TicketFlowTimestampResolver]::Resolve($tsIdx, 'alpha', 'A-2', 'In Progress', '2026-12-26T08:00:00Z', '2026-12-25', $nowUtc, $null)
    Assert-Case 'timestamp-stale-tier1-falls-to-tier2-events' ($r2.Source -ceq 'events' -and $null -ne $r2.EnteredAt -and $r2.EnteredAt.ToUniversalTime().Hour -eq 11 -and $r2.EnteredAt.ToUniversalTime().Minute -eq 40) "got $($r2.Source) $($r2.AgeText)"

    # Tier 3 advancing runs.jsonl pass beats catalog and ignores newer same-status pass
    $r3 = [PQShell.Modern.FlowBoard.TicketFlowTimestampResolver]::Resolve($tsIdx, 'alpha', 'A-4', 'Tactical', '2026-12-26T08:00:00Z', '2026-12-25', $nowUtc, $null)
    Assert-Case 'timestamp-tier3-advancing-run-ignores-same-status' ($r3.Source -ceq 'runs' -and $null -ne $r3.EnteredAt -and $r3.EnteredAt.ToUniversalTime().Hour -eq 12 -and $r3.EnteredAt.ToUniversalTime().Minute -eq 15) "got $($r3.Source) $($r3.AgeText)"

    # Same-status pass does not qualify for Tier 3 -> falls through to Tier 4a catalog-updated
    $r4a = [PQShell.Modern.FlowBoard.TicketFlowTimestampResolver]::Resolve($tsIdx, 'alpha', 'A-5', 'Approved', '2026-12-26T07:20:00Z', '2026-12-25', $nowUtc, $null)
    Assert-Case 'timestamp-tier4a-catalog-updated' ($r4a.Source -ceq 'catalog-updated' -and $null -ne $r4a.EnteredAt -and $r4a.EnteredAt.ToUniversalTime().Hour -eq 7 -and $r4a.EnteredAt.ToUniversalTime().Minute -eq 20) "got $($r4a.Source)"

    # Tier 4b catalog-created applies to Draft only when updated is absent
    $r4bDraft = [PQShell.Modern.FlowBoard.TicketFlowTimestampResolver]::Resolve($tsIdx, 'alpha', 'A-6', 'Draft', '', '2026-12-24', $nowUtc, $null)
    $r4bNonDraft = [PQShell.Modern.FlowBoard.TicketFlowTimestampResolver]::Resolve($tsIdx, 'alpha', 'A-7', 'Approved', '', '2026-12-24', $nowUtc, $null)
    Assert-Case 'timestamp-tier4b-catalog-created-draft-only' ($r4bDraft.Source -ceq 'catalog-created' -and $null -ne $r4bDraft.EnteredAt -and $r4bNonDraft.Source -ceq '' -and $null -eq $r4bNonDraft.EnteredAt) "draft=$($r4bDraft.Source) nonDraft=$($r4bNonDraft.Source)"

    # --- 3. Full cross-project aggregator, workers, stops, recent-ready, hold, quarantine, idle, shared read ---
    $pfRoot = Join-Path $tmp 'portfolio'
    $repoAlpha = Join-Path $tmp 'repo-alpha'
    $repoBeta = Join-Path $tmp 'repo-beta'
    $repoMissing = Join-Path $tmp 'repo-missing'

    Write-Utf8 (Join-Path $pfRoot 'repos.json') ((@{
                queueOrder = 'list'
                repos      = @(
                    @{ key = 'alpha'; path = $repoAlpha; enabled = $true; hold = $false; rank = 1 },
                    @{ key = 'beta'; path = $repoBeta; enabled = $true; hold = $false; rank = 2 },
                    @{ key = 'ghost'; path = $repoMissing; enabled = $true; hold = $false; rank = 3 }
                )
            }) | ConvertTo-Json -Depth 5)

    Write-Utf8 (Join-Path $pfRoot 'PORTFOLIO_QUEUE.md') (@'
ticket changed status
1
alpha:A-10 In Progress # pin
alpha:A-11 Partial
alpha:A-12 BlockByOtherTask
beta:B-20 Approved
alpha:A-14 Draft
alpha:A-15 Draft
hold
alpha:A-13 Draft
'@)

    Write-Utf8 (Join-Path $repoAlpha 'PLAN/spec-catalog.jsonl') (@(
            '{"id":"A-10","title":"Alpha active pinned","status":"In Progress","priority":80,"complexity":"35","created":"2026-12-24","updated":"2026-12-26T12:00:00Z","file":"PLAN/A-10.md"}',
            '{"id":"A-11","title":"Alpha partial quiet","status":"Partial","priority":60,"created":"2026-12-24","updated":"2026-12-26T11:00:00Z"}',
            '{"id":"A-12","title":"Alpha blocked","status":"BlockByOtherTask","priority":50,"statusNote":"Blocker: A-10","created":"2026-12-24","updated":"2026-12-26T10:00:00Z"}',
            '{"id":"A-13","title":"Alpha held","status":"Draft","priority":40,"created":"2026-12-24","updated":"2026-12-26T09:00:00Z"}',
            '{"id":"A-14","title":"Alpha quarantined","status":"Draft","priority":30,"created":"2026-12-24","updated":"2026-12-26T09:00:00Z"}',
            '{"id":"A-15","title":"Alpha idle stalled","status":"Draft","priority":30,"created":"2026-12-24","updated":"2026-12-26T09:00:00Z"}',
            '{"id":"A-16","title":"Alpha recent ready","status":"Implemented","priority":50,"created":"2026-12-20","updated":"2026-12-26T05:00:00Z"}',
            '{"id":"A-17","title":"Alpha old ready","status":"Verified","priority":50,"created":"2026-12-20","updated":"2026-12-24T05:00:00Z"}',
            '{"id":"A-18","title":"Alpha archived","status":"Archived","priority":50,"created":"2026-12-20","updated":"2026-12-26T13:00:00Z"}',
            '{malformed catalog line'
        ) -join "`n")

    Write-Utf8 (Join-Path $repoAlpha 'PLAN/spec-catalog-archive.jsonl') (@(
            '{"id":"A-19","title":"Alpha archive recent test","status":"BlockNeedUserTest","priority":50,"created":"2026-12-20","updated":"2026-12-26T08:00:00Z"}'
        ) -join "`n")

    # Quarantine entry for A-14 (active) and A-10 (released so must NOT be quarantined)
    Write-Utf8 (Join-Path $pfRoot 'run/quarantine.json') (@'
{
  "entries": {
    "alpha:A-14": { "reason": "repeated fail", "newest": "2026-12-26 10:00", "specHash": "" },
    "alpha:A-10": { "reason": "old", "newest": "2026-12-25 10:00", "specHash": "" }
  },
  "released": {
    "alpha:A-10": "2026-12-26 09:00"
  }
}
'@)

    # Idle runs for alpha:A-15 (2 consecutive no-progress runs)
    Write-Utf8 (Join-Path $repoAlpha 'temp/spec-queue/runs-pq1.jsonl') (@(
            '{"id":"A-15","outcome":"no-progress","moved":false,"progressed":false,"statusBefore":"Draft","statusAfter":"Draft","finishedAt":"2026-12-26 11:00"}',
            '{"id":"A-15","outcome":"no-progress","moved":false,"progressed":false,"statusBefore":"Draft","statusAfter":"Draft","finishedAt":"2026-12-26 12:00"}'
        ) -join "`n")

    Write-Utf8 (Join-Path $repoBeta 'PLAN/spec-catalog.jsonl') (@(
            '{"id":"B-20","title":"Beta approved","status":"Approved","priority":70,"formerIds":["BOLD-20"],"created":"2026-12-24","updated":"2026-12-26T10:00:00Z"}',
            '{"id":"B-21","title":"Beta downstream","status":"BlockByOtherTask","priority":50,"statusNote":"Blocker: alpha:A-12","created":"2026-12-24","updated":"2026-12-26T10:00:00Z"}'
        ) -join "`n")

    # Active workers: slot 1 alive on alpha:A-10 (fresh), slot 2 alive on alpha:A-11 (quiet 5m),
    # slot 3 alive on unregistered extra:E-99 (non-queued), slot 4 dead on beta:B-20
    Write-Utf8 (Join-Path $pfRoot 'run/worker-1.json') '{"pid":101,"repository":"alpha","ticket":"A-10","agent":"claude","model":"opus","since":"2026-12-26T13:50:00Z","seen":"2026-12-26T13:59:00Z"}'
    Write-Utf8 (Join-Path $pfRoot 'run/worker-2.json') '{"pid":102,"repository":"alpha","ticket":"A-11","agent":"codex","model":"terra","since":"2026-12-26T13:30:00Z","seen":"2026-12-26T13:55:00Z"}'
    Write-Utf8 (Join-Path $pfRoot 'run/worker-3.json') '{"pid":103,"repository":"extra","ticket":"E-99","title":"Extra live","agent":"gemini","model":"neon","since":"2026-12-26T13:45:00Z","seen":"2026-12-26T13:59:30Z"}'
    Write-Utf8 (Join-Path $pfRoot 'run/worker-4.json') '{"pid":999,"repository":"beta","ticket":"B-20","agent":"claude","model":"sonnet","since":"2026-12-26T13:40:00Z","seen":"2026-12-26T13:59:00Z"}'
    Write-Utf8 (Join-Path $pfRoot 'run/worker-5.json') '{half-written worker json'

    # Stop files & PAUSE: drain globally, pass on repo alpha, halt on worker 2, kill on ticket alpha:A-10
    Write-Utf8 (Join-Path $pfRoot 'PAUSE') ''
    Write-Utf8 (Join-Path $pfRoot 'STOP') '{"level":"drain","by":"owner"}'
    Write-Utf8 (Join-Path $pfRoot 'STOP-repo__alpha') '{"level":"pass","by":"owner"}'
    Write-Utf8 (Join-Path $pfRoot 'STOP-worker__2') '{"level":"halt","by":"owner"}'
    Write-Utf8 (Join-Path $pfRoot 'STOP-ticket__alpha__A-10') '{"level":"kill","by":"owner"}'

    Write-Utf8 (Join-Path $pfRoot 'run/ledger-alpha.json') '{"repo":"alpha","tickets":[{"id":"A-10","status":"In Progress"}],"enteredAt":[{"id":"A-10","at":"2026-12-26T13:20:00Z"}]}'
    Write-Utf8 (Join-Path $pfRoot 'events.jsonl') '{"v":1,"ts":"2026-12-26T13:10:00Z","ev":"ticket.transition","repo":"alpha","id":"A-12","d":{"from":"Tactical","to":"BlockByOtherTask"}}'
    Write-Utf8 (Join-Path $pfRoot 'runs.jsonl') '{"repo":"alpha","id":"A-10","statusBefore":"Tactical","statusAfter":"In Progress","finishedAt":"2026-12-26T13:15:00Z","outcome":"moved","complexity":"35"}'

    # Hold open files with shared read/write to prove non-locking reads succeed
    $holds = @(
        [PQShell.Modern.FlowBoard.Tests.TestHelpers]::OpenSharedReadWriteHold((Join-Path $pfRoot 'PORTFOLIO_QUEUE.md')),
        [PQShell.Modern.FlowBoard.Tests.TestHelpers]::OpenSharedReadWriteHold((Join-Path $repoAlpha 'PLAN/spec-catalog.jsonl')),
        [PQShell.Modern.FlowBoard.Tests.TestHelpers]::OpenSharedReadWriteHold((Join-Path $pfRoot 'events.jsonl')),
        [PQShell.Modern.FlowBoard.Tests.TestHelpers]::OpenSharedReadWriteHold((Join-Path $pfRoot 'runs.jsonl')),
        [PQShell.Modern.FlowBoard.Tests.TestHelpers]::OpenSharedReadWriteHold((Join-Path $pfRoot 'run/ledger-alpha.json'))
    )
    try {
        $svc = [PQShell.Modern.FlowBoard.Tests.TestHelpers]::CreateService($nowUtc, [int[]]@(101, 102, 103), 3)
        $snap = $svc.LoadBoard($pfRoot, $null)
    }
    finally {
        foreach ($h in $holds) { $h.Dispose() }
    }

    $byTarget = @{}
    foreach ($it in $snap.Items) { $byTarget[$it.Target] = $it }

    Assert-Case 'aggregator-non-locking-and-skipped-repo' ($snap.QueueOrder -ceq 'list' -and $snap.IsPaused -and $snap.GlobalStopPresent -and $snap.GlobalStopLevel -ceq 'drain' -and $snap.SkippedRepos.Count -eq 1 -and $snap.SkippedRepos[0] -like 'ghost*') "order=$($snap.QueueOrder) skipped=$($snap.SkippedRepos -join ',')"

    $a10 = $byTarget['alpha:A-10']
    $a11 = $byTarget['alpha:A-11']
    $a12 = $byTarget['alpha:A-12']
    $a13 = $byTarget['alpha:A-13']
    $a14 = $byTarget['alpha:A-14']
    $a15 = $byTarget['alpha:A-15']
    $b20 = $byTarget['beta:B-20']
    $e99 = $byTarget['extra:E-99']

    Assert-Case 'aggregator-active-robot-and-stop-precedence' (
        $null -ne $a10 -and $a10.IsPinned -and $a10.QueuePosition -eq 1 -and $a10.IsRobotActive `
            -and $a10.ActiveRobot.Slot -eq 1 -and $a10.ActiveRobot.Agent -ceq 'claude' -and $a10.ActiveRobot.Model -ceq 'opus' `
            -and (-not $a10.ActiveRobot.IsQuiet) -and $a10.ActiveRobot.PendingStopLevel -ceq 'kill' -and $a10.ActiveRobot.IsStopping `
            -and $a10.StageEnteredSource -ceq 'ledger-watch' -and $a10.LastPassOutcome -ceq 'moved' -and $a10.FreesCount -eq 2 `
            -and (-not $a10.IsQuarantined) `
            -and $null -ne $a11 -and $a11.IsRobotActive -and $a11.ActiveRobot.IsQuiet -and $a11.ActiveRobot.SeenMinutes -eq 5 -and $a11.ActiveRobot.PendingStopLevel -ceq 'halt' `
            -and $null -ne $e99 -and $e99.IsRobotActive -and (-not $e99.IsInActiveQueue) -and $e99.ActiveRobot.PendingStopLevel -ceq 'drain' `
            -and $null -ne $b20 -and (-not $b20.IsRobotActive)
    ) "a10Stop=$($a10.ActiveRobot.PendingStopLevel) frees=$($a10.FreesCount) a11Quiet=$($a11.ActiveRobot.IsQuiet) a11Stop=$($a11.ActiveRobot.PendingStopLevel) e99=$($null -ne $e99) b20Active=$($b20.IsRobotActive)"

    Assert-Case 'aggregator-overlays-held-quarantine-idle-and-prior-stage' (
        $null -ne $a12 -and $a12.PrimaryStage -eq [PQShell.Modern.FlowBoard.TicketFlowStage]::Tactical -and $a12.OverlayState -eq [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::BlockByOtherTask -and $a12.StageEnteredSource -ceq 'events' -and $a12.FreesCount -eq 1 `
            -and $null -ne $a13 -and $a13.IsHeld -and $a13.TicketHeld -and $a13.OverlayState -eq [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::Held `
            -and $null -ne $a14 -and $a14.IsQuarantined -and $a14.OverlayState -eq [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::Quarantined `
            -and $null -ne $a15 -and $a15.IsIdleStalled -and $a15.OverlayState -eq [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::IdleStalled
    ) "a12=$($a12.PrimaryStage)/$($a12.OverlayState)/frees=$($a12.FreesCount) a13=$($a13.OverlayState) a14=$($a14.OverlayState) a15=$($a15.OverlayState)"

    Assert-Case 'aggregator-recent-ready-24h-and-archive-and-excludes-archived' (
        $byTarget.ContainsKey('alpha:A-16') -and $byTarget['alpha:A-16'].IsRecentReady `
            -and $byTarget.ContainsKey('alpha:A-19') -and $byTarget['alpha:A-19'].IsRecentReady -and $byTarget['alpha:A-19'].OverlayState -eq [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::BlockNeedUserTest `
            -and (-not $byTarget.ContainsKey('alpha:A-17')) `
            -and (-not $byTarget.ContainsKey('alpha:A-18'))
    ) "keys=$($byTarget.Keys -join ',')"

    # Summary counters check
    Assert-Case 'aggregator-summary-counters' (
        $snap.TotalCount -eq 10 -and $snap.QueuedCount -eq 6 -and $snap.ActiveRobotsCount -eq 3 `
            -and $snap.RecentReadyCount -eq 2 -and $snap.BlockedOrHeldCount -eq 4 -and $snap.PartialOrBrokenCount -eq 1 `
            -and $snap.StageCounts.Count -eq 6 -and $snap.StageCounts[[PQShell.Modern.FlowBoard.TicketFlowStage]::InProgress] -eq 3
    ) "total=$($snap.TotalCount) queued=$($snap.QueuedCount) robots=$($snap.ActiveRobotsCount) ready=$($snap.RecentReadyCount) blocked=$($snap.BlockedOrHeldCount) partial=$($snap.PartialOrBrokenCount) inprog=$($snap.StageCounts[[PQShell.Modern.FlowBoard.TicketFlowStage]::InProgress])"

    # --- 4. Filtering (IncludeRecentReady=false, repo, stage, active-robots-only, search) ---
    $fNoReady = [PQShell.Modern.FlowBoard.TicketFlowFilterOptions]::new()
    $fNoReady.IncludeRecentReady = $false
    $sNoReady = [PQShell.Modern.FlowBoard.TicketFlowBoardService]::ApplyFilter($snap, $fNoReady)

    $fRepo = [PQShell.Modern.FlowBoard.TicketFlowFilterOptions]::new()
    $fRepo.RepoKey = 'beta'
    $sRepo = [PQShell.Modern.FlowBoard.TicketFlowBoardService]::ApplyFilter($snap, $fRepo)

    $fStage = [PQShell.Modern.FlowBoard.TicketFlowFilterOptions]::new()
    $fStage.Stage = [PQShell.Modern.FlowBoard.TicketFlowStage]::Implemented
    $sStage = [PQShell.Modern.FlowBoard.TicketFlowBoardService]::ApplyFilter($snap, $fStage)

    $fRobots = [PQShell.Modern.FlowBoard.TicketFlowFilterOptions]::new()
    $fRobots.ActiveRobotsOnly = $true
    $sRobots = [PQShell.Modern.FlowBoard.TicketFlowBoardService]::ApplyFilter($snap, $fRobots)

    $fSearch = [PQShell.Modern.FlowBoard.TicketFlowFilterOptions]::new()
    $fSearch.SearchText = 'terra'
    $sSearch = [PQShell.Modern.FlowBoard.TicketFlowBoardService]::ApplyFilter($snap, $fSearch)

    Assert-Case 'aggregator-filtering' (
        $sNoReady.TotalCount -eq 8 -and $sNoReady.RecentReadyCount -eq 0 `
            -and $sRepo.TotalCount -eq 1 -and $sRepo.Items[0].Target -ceq 'beta:B-20' `
            -and $sStage.TotalCount -eq 2 `
            -and $sRobots.TotalCount -eq 3 `
            -and $sSearch.TotalCount -eq 1 -and $sSearch.Items[0].Target -ceq 'alpha:A-11'
    ) "noReady=$($sNoReady.TotalCount) repo=$($sRepo.TotalCount) stage=$($sStage.TotalCount) robots=$($sRobots.TotalCount) search=$($sSearch.TotalCount)"

    # --- 5. CANONR-1148: MoveQueueRowAsync, TicketFlowActionController, and steering tests ---
    $actionPf = Join-Path $tmp 'action-pf'
    $actionRepo = Join-Path $tmp 'action-repo'
    $actionSpecPath = Join-Path $actionRepo 'PLAN/A-10_sample.md'
    Write-Utf8 $actionSpecPath "# A-10`n**Status:** Approved`n"
    Write-Utf8 (Join-Path $actionRepo 'PLAN/spec-catalog.jsonl') '{"id":"A-10","title":"Action target","status":"Approved","file":"PLAN/A-10_sample.md"}'
    Write-Utf8 (Join-Path $actionPf 'repos.json') ((@{
                queueOrder = 'rank'
                repos      = @(@{ key = 'alpha'; path = $actionRepo; enabled = $true; hold = $false; rank = 1 })
            }) | ConvertTo-Json -Depth 4)

    function New-ActionFixture {
        $rec = [PQShell.Modern.FlowBoard.Tests.RecordingScriptRunner]::new()
        $ds = $rec.CreateService($actionPf)
        $con = [PQShell.Modern.Dashboard.CommandLogConsoleController]::new()
        $steer = [PQShell.Modern.Dashboard.DashboardSteeringState]::new()
        $wb = [PQShell.Modern.FlowBoard.Tests.FakeWorkbenchOpener]::new()
        $launcher = [PQShell.Modern.FlowBoard.Tests.FakeSelectiveSessionLauncher]::new()
        $obs = [PQShell.Modern.FlowBoard.Tests.FakeWorkerObservatoryOpener]::new()
        $ctl = [PQShell.Modern.FlowBoard.TicketFlowActionController]::new($ds, $con, $steer, $wb, $launcher, $obs)
        return @{ Recorder = $rec; Data = $ds; Console = $con; Steering = $steer; Workbench = $wb; Launcher = $launcher; Observatory = $obs; Controller = $ctl }
    }

    function New-FlowItem([string]$Repo = 'alpha', [string]$Id = 'A-10', [string]$Status = 'Approved', [bool]$InQueue = $true, [bool]$Pinned = $false, [bool]$Held = $false, [bool]$RecentReady = $false, [bool]$RobotActive = $false, [int]$Slot = 0, [string]$SpecPath = '') {
        $it = [PQShell.Modern.FlowBoard.TicketFlowItem]::new()
        $it.RepoKey = $Repo
        $it.TicketId = $Id
        $it.RawStatus = $Status
        $it.IsInActiveQueue = $InQueue
        $it.IsPinned = $Pinned
        $it.IsHeld = $Held
        $it.IsRecentReady = $RecentReady
        $it.IsRobotActive = $RobotActive
        $it.SpecPath = $SpecPath
        if ($RobotActive) {
            $robot = [PQShell.Modern.FlowBoard.TicketFlowActiveRobotInfo]::new()
            $robot.Slot = $Slot
            $robot.Agent = 'claude'
            $robot.Model = 'sonnet'
            $robot.IsAlive = $true
            $it.ActiveRobot = $robot
        }
        return $it
    }

    # 5a. MoveQueueRowAsync arg building for all 6 modes + DashboardActionCoordinator.SteerMoveRowAsync
    $fx = New-ActionFixture
    $rUp = $fx.Data.MoveQueueRowAsync('alpha:A-10', 'up').GetAwaiter().GetResult()
    $rDown = $fx.Data.MoveQueueRowAsync('alpha:A-10', 'Down').GetAwaiter().GetResult()
    $rTop = $fx.Data.MoveQueueRowAsync('alpha:A-10', 'TOP').GetAwaiter().GetResult()
    $rBottom = $fx.Data.MoveQueueRowAsync('alpha:A-10', 'bottom').GetAwaiter().GetResult()
    $rBefore = $fx.Data.MoveQueueRowAsync('alpha:A-10', 'before', 'alpha:A-11').GetAwaiter().GetResult()
    $rAfter = $fx.Data.MoveQueueRowAsync('alpha:A-10', 'After', 'beta:B-20').GetAwaiter().GetResult()
    $dashCoord = [PQShell.Modern.Dashboard.DashboardActionCoordinator]::new($fx.Data, $fx.Console, $fx.Steering)
    $rDashRank = $dashCoord.SteerMoveRowAsync('alpha:A-10', 'Up', $null, 'rank').GetAwaiter().GetResult()
    $dashNoticeRank = $fx.Steering.LastPinRankNotice
    $fx.Steering.DismissPinNotice()
    $rDashList = $dashCoord.SteerMoveRowAsync('alpha:A-10', 'Down', $null, 'list').GetAwaiter().GetResult()
    $dashNoticeList = $fx.Steering.LastPinRankNotice

    $calls = $fx.Recorder.Calls
    Assert-Case 'move-queue-row-arg-building-all-6-modes' (
        $rUp.Success -and $rDown.Success -and $rTop.Success -and $rBottom.Success -and $rBefore.Success -and $rAfter.Success `
            -and $rDashRank.Success -and $rDashList.Success `
            -and $calls.Count -eq 8 `
            -and $calls[0] -ceq 'pq.ps1|move alpha:A-10 -Up' `
            -and $calls[1] -ceq 'pq.ps1|move alpha:A-10 -Down' `
            -and $calls[2] -ceq 'pq.ps1|move alpha:A-10 -Top' `
            -and $calls[3] -ceq 'pq.ps1|move alpha:A-10 -Bottom' `
            -and $calls[4] -ceq 'pq.ps1|move alpha:A-10 -Before alpha:A-11' `
            -and $calls[5] -ceq 'pq.ps1|move alpha:A-10 -After beta:B-20' `
            -and $calls[6] -ceq 'pq.ps1|move alpha:A-10 -Up' `
            -and $calls[7] -ceq 'pq.ps1|move alpha:A-10 -Down' `
            -and $dashNoticeRank.Contains('order=rank') -and $dashNoticeRank.Contains('pq order list') `
            -and $dashNoticeList -ceq ''
    ) "calls=$($calls -join '; ') notice=$dashNoticeRank"

    # 5b. MoveQueueRowAsync input validation (exit 2, zero CLI invocations)
    $fx = New-ActionFixture
    $badMoves = @(
        $fx.Data.MoveQueueRowAsync('', 'Up').GetAwaiter().GetResult(),
        $fx.Data.MoveQueueRowAsync('alpha', 'Up').GetAwaiter().GetResult(),
        $fx.Data.MoveQueueRowAsync(':A-10', 'Up').GetAwaiter().GetResult(),
        $fx.Data.MoveQueueRowAsync('alpha:', 'Up').GetAwaiter().GetResult(),
        $fx.Data.MoveQueueRowAsync('alpha:A:10', 'Up').GetAwaiter().GetResult(),
        $fx.Data.MoveQueueRowAsync('alpha:A 10', 'Up').GetAwaiter().GetResult(),
        $fx.Data.MoveQueueRowAsync('alpha:A#10', 'Up').GetAwaiter().GetResult(),
        $fx.Data.MoveQueueRowAsync('alpha:*', 'Up').GetAwaiter().GetResult(),
        $fx.Data.MoveQueueRowAsync('alpha:A-10', '').GetAwaiter().GetResult(),
        $fx.Data.MoveQueueRowAsync('alpha:A-10', 'Sideways').GetAwaiter().GetResult(),
        $fx.Data.MoveQueueRowAsync('alpha:A-10', 'Before', $null).GetAwaiter().GetResult(),
        $fx.Data.MoveQueueRowAsync('alpha:A-10', 'After', 'bad-anchor').GetAwaiter().GetResult(),
        $fx.Data.MoveQueueRowAsync('alpha:A-10', 'Before', 'ALPHA:a-10').GetAwaiter().GetResult(),
        $fx.Data.MoveQueueRowAsync('alpha:A-10', 'Up', 'alpha:A-11').GetAwaiter().GetResult()
    )
    $allExit2 = @($badMoves | Where-Object { $_.ExitCode -ne 2 }).Count -eq 0
    Assert-Case 'move-queue-row-input-validation-exit-2' ($allExit2 -and $fx.Recorder.Calls.Count -eq 0) "calls=$($fx.Recorder.Calls.Count)"

    # 5c. Pin/Unpin delegation, order=rank non-blocking notice, and held/ready move guards
    $fx = New-ActionFixture
    $itemQueued = New-FlowItem -Repo 'alpha' -Id 'A-10' -Status 'Approved' -InQueue $true
    $itemHeld = New-FlowItem -Repo 'alpha' -Id 'A-11' -Status 'Approved' -InQueue $true -Held $true
    $itemReady = New-FlowItem -Repo 'alpha' -Id 'A-12' -Status 'Implemented' -InQueue $false -RecentReady $true

    $badPin = $fx.Data.PinTicketAsync('', 'A-10', $false).GetAwaiter().GetResult()
    $mvRank = $fx.Controller.MoveTopAsync($itemQueued, 'rank').GetAwaiter().GetResult()
    $mvNoticeRank = $fx.Controller.LastReorderNotice
    $fx.Controller.DismissReorderNotice()
    $clearedNotice = $fx.Controller.LastReorderNotice -ceq '' -and $fx.Steering.LastPinRankNotice -ceq ''
    $mvList = $fx.Controller.MoveBottomAsync($itemQueued, 'list').GetAwaiter().GetResult()
    $pinRank = $fx.Controller.PinAsync($itemQueued, 'rank').GetAwaiter().GetResult()
    $unpinRes = $fx.Controller.UnpinAsync($itemQueued).GetAwaiter().GetResult()
    $heldMove = $fx.Controller.MoveUpAsync($itemHeld, 'rank').GetAwaiter().GetResult()
    $readyMove = $fx.Controller.MoveDownAsync($itemReady, 'rank').GetAwaiter().GetResult()

    Assert-Case 'pin-unpin-delegation-and-rank-notice' (
        $badPin.ExitCode -eq 2 `
            -and $mvRank.Success -and $mvRank.Notice.Contains('order=rank') -and $mvRank.Notice.Contains('pq order list') `
            -and $mvNoticeRank -ceq $mvRank.Notice -and $clearedNotice `
            -and $mvList.Success -and $mvList.Notice -ceq '' `
            -and $pinRank.Success -and $pinRank.Notice.Contains('order=rank') -and $pinRank.Notice.Contains('pq order list') `
            -and $unpinRes.Success `
            -and (-not $heldMove.Success) -and (-not $readyMove.Success) `
            -and $fx.Recorder.Calls.Count -eq 4 `
            -and $fx.Recorder.Calls[0] -ceq 'pq.ps1|move alpha:A-10 -Top' `
            -and $fx.Recorder.Calls[1] -ceq 'pq.ps1|move alpha:A-10 -Bottom' `
            -and $fx.Recorder.Calls[2] -ceq 'pq.ps1|pin alpha:A-10' `
            -and $fx.Recorder.Calls[3] -ceq 'pq.ps1|unpin alpha:A-10'
    ) "calls=$($fx.Recorder.Calls -join '; ') pinNotice=$($pinRank.Notice)"

    # 5d. RunNow active-robot guard and selective session launch hook
    $fx = New-ActionFixture
    $itemIdle = New-FlowItem -Repo 'alpha' -Id 'A-10' -Status 'Approved' -InQueue $true -SpecPath $actionSpecPath
    $itemActive = New-FlowItem -Repo 'alpha' -Id 'A-10' -Status 'In Progress' -InQueue $true -RobotActive $true -Slot 3
    $stIdle = $fx.Controller.GetItemActionState($itemIdle)
    $stActive = $fx.Controller.GetItemActionState($itemActive)
    $runIdle = $fx.Controller.RunNowAsync($itemIdle).GetAwaiter().GetResult()
    $sessIdle = $fx.Controller.LaunchSelectiveSessionAsync($itemIdle).GetAwaiter().GetResult()
    $runActive = $fx.Controller.RunNowAsync($itemActive).GetAwaiter().GetResult()
    $sessActive = $fx.Controller.LaunchSelectiveSessionAsync($itemActive).GetAwaiter().GetResult()
    $fx.Controller.SetSessionLauncher($null)
    $stNoLauncher = $fx.Controller.GetItemActionState($itemIdle)
    $sessNoLauncher = $fx.Controller.LaunchSelectiveSessionAsync($itemIdle).GetAwaiter().GetResult()

    Assert-Case 'run-now-active-robot-guard-and-selective-session' (
        $stIdle.CanRunNow -and $stIdle.CanLaunchSelectiveSession `
            -and (-not $stActive.CanRunNow) -and $stActive.RunNowDisabledReason.Contains('#3') `
            -and (-not $stActive.CanLaunchSelectiveSession) `
            -and $runIdle.Success -and $sessIdle.Success `
            -and (-not $runActive.Success) -and (-not $sessActive.Success) `
            -and (-not $stNoLauncher.CanLaunchSelectiveSession) -and (-not $sessNoLauncher.Success) `
            -and $fx.Recorder.Calls.Count -eq 1 -and $fx.Recorder.Calls[0] -ceq 'pq.ps1|start -Ticket alpha:A-10' `
            -and $fx.Launcher.Requests.Count -eq 1 `
            -and $fx.Launcher.Requests[0].Target -ceq 'alpha:A-10' `
            -and $fx.Launcher.Requests[0].SpecPath -ceq $actionSpecPath `
            -and $fx.Launcher.Requests[0].WorkingDirectory -ceq $actionRepo
    ) "calls=$($fx.Recorder.Calls -join '; ') reqs=$($fx.Launcher.Requests.Count) workDir=$($fx.Launcher.Requests[0].WorkingDirectory)"

    # 5e. Stop level confirmation flags (pass/drain false, halt/kill true) and routing
    $fx = New-ActionFixture
    $stopOpts = [PQShell.Modern.FlowBoard.TicketFlowActionController]::GetStopOptions()
    $optByLvl = @{}
    foreach ($o in $stopOpts) { $optByLvl[$o.Level] = $o.RequiresConfirmation }
    $flagsOk = $stopOpts.Count -eq 4 -and (-not $optByLvl['pass']) -and (-not $optByLvl['drain']) -and $optByLvl['halt'] -and $optByLvl['kill'] `
        -and (-not [PQShell.Modern.FlowBoard.TicketFlowActionController]::RequiresStopConfirmation('pass')) `
        -and (-not [PQShell.Modern.FlowBoard.TicketFlowActionController]::RequiresStopConfirmation('drain')) `
        -and [PQShell.Modern.FlowBoard.TicketFlowActionController]::RequiresStopConfirmation('halt') `
        -and [PQShell.Modern.FlowBoard.TicketFlowActionController]::RequiresStopConfirmation('kill')

    $itemActive = New-FlowItem -Repo 'alpha' -Id 'A-10' -Status 'In Progress' -InQueue $true -RobotActive $true -Slot 2
    $sPass = $fx.Controller.StopTicketAsync($itemActive, 'pass', $false).GetAwaiter().GetResult()
    $sDrain = $fx.Controller.StopWorkerAsync($itemActive, 'drain', $false).GetAwaiter().GetResult()
    $sHaltBlocked = $fx.Controller.StopTicketAsync($itemActive, 'halt', $false).GetAwaiter().GetResult()
    $sKillBlocked = $fx.Controller.StopWorkerAsync(2, 'kill', $false).GetAwaiter().GetResult()
    $sBad = $fx.Controller.StopTicketAsync($itemActive, 'boom', $true).GetAwaiter().GetResult()
    $sHaltOk = $fx.Controller.StopTicketAsync($itemActive, 'halt', $true).GetAwaiter().GetResult()
    $sKillOk = $fx.Controller.StopWorkerAsync(2, 'kill', $true).GetAwaiter().GetResult()

    Assert-Case 'stop-level-confirmation-flags-and-routing' (
        $flagsOk `
            -and $sPass.Success -and $sDrain.Success `
            -and (-not $sHaltBlocked.Success) -and $sHaltBlocked.RequiresConfirmation `
            -and (-not $sKillBlocked.Success) -and $sKillBlocked.RequiresConfirmation `
            -and (-not $sBad.Success) -and $sBad.ExitCode -eq 2 `
            -and $sHaltOk.Success -and $sKillOk.Success `
            -and $fx.Recorder.Calls.Count -eq 4 `
            -and $fx.Recorder.Calls[0] -ceq 'pq.ps1|stop -Level pass -Ticket alpha:A-10' `
            -and $fx.Recorder.Calls[1] -ceq 'pq.ps1|stop -Level drain -Worker 2' `
            -and $fx.Recorder.Calls[2] -ceq 'pq.ps1|stop -Level halt -Ticket alpha:A-10' `
            -and $fx.Recorder.Calls[3] -ceq 'pq.ps1|stop -Level kill -Worker 2'
    ) "flagsOk=$flagsOk calls=$($fx.Recorder.Calls -join '; ')"

    # 5f. CancelTicketAsync archive-reason validation and active-robot refusal
    $fx = New-ActionFixture
    $vOk1 = [PQShell.Modern.FlowBoard.TicketFlowActionController]::ValidateArchiveReason('not needed: superseded by new flow', 'A-10')
    $vOk2 = [PQShell.Modern.FlowBoard.TicketFlowActionController]::ValidateArchiveReason('duplicate of CANONR-1140', 'A-10')
    $vOk3 = [PQShell.Modern.FlowBoard.TicketFlowActionController]::ValidateArchiveReason('duplicate of other:ABC-123', 'A-10')
    $vBadList = @(
        [PQShell.Modern.FlowBoard.TicketFlowActionController]::ValidateArchiveReason('', 'A-10'),
        [PQShell.Modern.FlowBoard.TicketFlowActionController]::ValidateArchiveReason('   ', 'A-10'),
        [PQShell.Modern.FlowBoard.TicketFlowActionController]::ValidateArchiveReason("not needed: line1`nline2", 'A-10'),
        [PQShell.Modern.FlowBoard.TicketFlowActionController]::ValidateArchiveReason(('not needed: ' + ('x' * 295)), 'A-10'),
        [PQShell.Modern.FlowBoard.TicketFlowActionController]::ValidateArchiveReason('because I said so', 'A-10'),
        [PQShell.Modern.FlowBoard.TicketFlowActionController]::ValidateArchiveReason('not needed: ', 'A-10'),
        [PQShell.Modern.FlowBoard.TicketFlowActionController]::ValidateArchiveReason('duplicate of not-an-id', 'A-10'),
        [PQShell.Modern.FlowBoard.TicketFlowActionController]::ValidateArchiveReason('duplicate of A-10', 'A-10'),
        [PQShell.Modern.FlowBoard.TicketFlowActionController]::ValidateArchiveReason('duplicate of alpha:A-10', 'A-10')
    )
    $reasonsValid = $vOk1.IsValid -and $vOk2.IsValid -and $vOk3.IsValid -and (@($vBadList | Where-Object { $_.IsValid }).Count -eq 0)

    $itemIdle = New-FlowItem -Repo 'alpha' -Id 'A-10' -Status 'Approved' -InQueue $true
    $itemActive = New-FlowItem -Repo 'alpha' -Id 'A-10' -Status 'In Progress' -InQueue $true -RobotActive $true -Slot 4
    $itemArchived = New-FlowItem -Repo 'alpha' -Id 'A-99' -Status 'Archived' -InQueue $false

    $cBad = $fx.Controller.CancelTicketAsync($itemIdle, 'invalid reason').GetAwaiter().GetResult()
    $cArchived = $fx.Controller.CancelTicketAsync($itemArchived, 'not needed: done').GetAwaiter().GetResult()
    $cActiveRefused = $fx.Controller.CancelTicketAsync($itemActive, 'not needed: dropped').GetAwaiter().GetResult()
    $cIdleOk = $fx.Controller.CancelTicketAsync($itemIdle, 'not needed: obsolete task').GetAwaiter().GetResult()
    $cActiveConfirmed = $fx.Controller.CancelTicketAsync($itemActive, 'duplicate of CANONR-1140', $false, $true).GetAwaiter().GetResult()
    $cActiveStopThenCancel = $fx.Controller.CancelTicketAsync($itemActive, 'not needed: stop first', $true, $false, 'halt').GetAwaiter().GetResult()

    # Verify stop failure aborts archive
    $fxStopFail = New-ActionFixture
    $fxStopFail.Recorder.Handler = [Func[string, Collections.Generic.IReadOnlyList[string], PQShell.Modern.Data.PortfolioCliResult]]{
        param($sp, $a)
        $res = [PQShell.Modern.Data.PortfolioCliResult]::new()
        $res.ExitCode = if ($sp -like '*pq.ps1') { 1 } else { 0 }
        $res.ErrorOutput = if ($sp -like '*pq.ps1') { 'stop failed' } else { '' }
        return $res
    }
    $cStopFailed = $fxStopFail.Controller.CancelTicketAsync($itemActive, 'not needed: abort on stop fail', $true, $false, 'halt').GetAwaiter().GetResult()

    Assert-Case 'cancel-ticket-archive-reason-validation-and-active-robot-refusal' (
        $reasonsValid `
            -and (-not $cBad.Success) -and $cBad.ExitCode -eq 2 `
            -and (-not $cArchived.Success) `
            -and (-not $cActiveRefused.Success) -and $cActiveRefused.RequiresConfirmation `
            -and $cIdleOk.Success -and $cActiveConfirmed.Success -and $cActiveStopThenCancel.Success `
            -and $fx.Recorder.Calls.Count -eq 4 `
            -and $fx.Recorder.Calls[0] -ceq 'update.ps1|-Id A-10 -Status Archived -StatusNote not needed: obsolete task -ExpectedStatus Approved' `
            -and $fx.Recorder.Calls[1] -ceq 'update.ps1|-Id A-10 -Status Archived -StatusNote duplicate of CANONR-1140 -ExpectedStatus In Progress' `
            -and $fx.Recorder.Calls[2] -ceq 'pq.ps1|stop -Level halt -Ticket alpha:A-10' `
            -and $fx.Recorder.Calls[3] -ceq 'update.ps1|-Id A-10 -Status Archived -StatusNote not needed: stop first -ExpectedStatus In Progress' `
            -and (-not $cStopFailed.Success) -and $fxStopFail.Recorder.Calls.Count -eq 1
    ) "reasonsValid=$reasonsValid calls=$($fx.Recorder.Calls -join '; ') stopFailCalls=$($fxStopFail.Recorder.Calls -join '; ')"

    # 5g. Hold/Release toggling and Workbench/Observatory navigation hooks
    $fx = New-ActionFixture
    $itemUnheld = New-FlowItem -Repo 'alpha' -Id 'A-10' -Status 'Approved' -InQueue $true -Held $false
    $itemHeld = New-FlowItem -Repo 'alpha' -Id 'A-10' -Status 'Approved' -InQueue $true -Held $true
    $itemActive = New-FlowItem -Repo 'alpha' -Id 'A-10' -Status 'In Progress' -InQueue $true -RobotActive $true -Slot 5

    $hToggleOn = $fx.Controller.ToggleHoldAsync($itemUnheld).GetAwaiter().GetResult()
    $hToggleOff = $fx.Controller.ToggleHoldAsync($itemHeld).GetAwaiter().GetResult()
    $hDirect = $fx.Controller.HoldAsync($itemUnheld).GetAwaiter().GetResult()
    $rDirect = $fx.Controller.ReleaseAsync($itemHeld).GetAwaiter().GetResult()

    $wbOpened = $fx.Controller.OpenInWorkbench($itemUnheld) # uses FindTicketSpecPath fallback
    $obsIdle = $fx.Controller.OpenInObservatory($itemUnheld)
    $obsActive = $fx.Controller.OpenInObservatory($itemActive)
    $stUnheld = $fx.Controller.GetItemActionState($itemUnheld)
    $stActive = $fx.Controller.GetItemActionState($itemActive)

    Assert-Case 'hold-release-toggling-and-navigation-hooks' (
        $hToggleOn.Success -and $hToggleOff.Success -and $hDirect.Success -and $rDirect.Success `
            -and $fx.Recorder.Calls.Count -eq 4 `
            -and $fx.Recorder.Calls[0] -ceq 'pq.ps1|hold alpha:A-10' `
            -and $fx.Recorder.Calls[1] -ceq 'pq.ps1|release alpha:A-10' `
            -and $fx.Recorder.Calls[2] -ceq 'pq.ps1|hold alpha:A-10' `
            -and $fx.Recorder.Calls[3] -ceq 'pq.ps1|release alpha:A-10' `
            -and $wbOpened -and $fx.Workbench.Opened.Count -eq 1 -and $fx.Workbench.Opened[0] -ceq "alpha:A-10|$actionSpecPath" `
            -and (-not $obsIdle) -and $obsActive -and $fx.Observatory.Opened.Count -eq 1 -and $fx.Observatory.Opened[0] -ceq '#5|alpha:A-10' `
            -and $stUnheld.CanHold -and (-not $stUnheld.CanRelease) -and $stUnheld.CanOpenWorkbench -and (-not $stUnheld.CanOpenObservatory) `
            -and $stActive.CanOpenObservatory -and $stActive.CanStopRobot -and $stActive.CancelRequiresActiveRobotConfirmation
    ) "calls=$($fx.Recorder.Calls -join '; ') wb=$($fx.Workbench.Opened -join ';') obs=$($fx.Observatory.Opened -join ';')"

    # --- 6. CANONR-1149: theme adapter WCAG AA + glyphs ---
    . (Join-Path $PSScriptRoot '_pqshell-uikit-ref.ps1')
    $uikitSupport = Get-PqUiKitTestSupport -RepoRoot $root
    $uiTokens = $uikitSupport.Tokens

    function Get-HexLuminance([string]$Hex) {
        $h = $Hex.TrimStart('#')
        $h = $h.Substring($h.Length - 6)
        $c = foreach ($i in 0, 2, 4) {
            $v = [Convert]::ToInt32($h.Substring($i, 2), 16) / 255.0
            if ($v -le 0.03928) { $v / 12.92 } else { [Math]::Pow(($v + 0.055) / 1.055, 2.4) }
        }
        return 0.2126 * $c[0] + 0.7152 * $c[1] + 0.0722 * $c[2]
    }

    $FlowTheme = [PQShell.Modern.FlowBoard.TicketFlowThemeAdapter]
    $allTones = @($FlowTheme::AllTones())
    $toneIssues = [Collections.Generic.List[string]]::new()
    foreach ($themeName in 'light', 'dark', 'contrast') {
        $roles = $uiTokens.themes.$themeName.roles
        $roleNames = $roles.PSObject.Properties.Name
        foreach ($tone in $allTones) {
            $missingRoles = @($tone.FillRole, $tone.InkRole, $tone.BorderRole | Where-Object { $roleNames -cnotcontains $_ })
            if ($missingRoles.Count -gt 0) {
                $toneIssues.Add("$themeName missing $($missingRoles -join ',')")
                continue
            }
            $la = Get-HexLuminance $roles.($tone.InkRole)
            $lb = Get-HexLuminance $roles.($tone.FillRole)
            $cr = ([Math]::Max($la, $lb) + 0.05) / ([Math]::Min($la, $lb) + 0.05)
            if ($cr -lt 4.5) {
                $toneIssues.Add(('{0} {1} on {2} {3:N2}' -f $themeName, $tone.InkRole, $tone.FillRole, $cr))
            }
        }
    }
    $glyphFileText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Host/PqKitGlyphs.cs'))
    $missingGlyphs = @($FlowTheme::AllGlyphsUsed() | Where-Object { -not (Test-PqGlyphAvailable -GlyphId $_ -PqKitGlyphsText $glyphFileText -UiKitSupport $uikitSupport) })
    $badgesOk = ($FlowTheme::GetStageBadge([PQShell.Modern.FlowBoard.TicketFlowStage]::Draft) -ceq '[DRAFT]') `
        -and ($FlowTheme::GetStageBadge([PQShell.Modern.FlowBoard.TicketFlowStage]::Verified) -ceq '[DONE]') `
        -and ($FlowTheme::ForOverlay([PQShell.Modern.FlowBoard.TicketFlowOverlayState]::BlockByOtherTask).Badge -ceq '[BLOCKED]') `
        -and ($FlowTheme::ForOverlay([PQShell.Modern.FlowBoard.TicketFlowOverlayState]::Partial).Badge -ceq '[PARTIAL]') `
        -and ($FlowTheme::ForOverlay([PQShell.Modern.FlowBoard.TicketFlowOverlayState]::Broken).Badge -ceq '[BROKEN]') `
        -and ($FlowTheme::ForOverlay([PQShell.Modern.FlowBoard.TicketFlowOverlayState]::Held).Badge -ceq '[HELD]') `
        -and ($FlowTheme::ForOverlay([PQShell.Modern.FlowBoard.TicketFlowOverlayState]::BlockNeedUserTest).Badge -ceq '[TEST]') `
        -and ($FlowTheme::ForOverlay([PQShell.Modern.FlowBoard.TicketFlowOverlayState]::IdleStalled).Badge -ceq '[STALLED]') `
        -and ($FlowTheme::ForOverlay([PQShell.Modern.FlowBoard.TicketFlowOverlayState]::Quarantined).Badge -ceq '[QUAR]')
    Assert-Case 'theme-adapter-wcag-aa-and-glyphs' (
        $allTones.Count -gt 20 -and $toneIssues.Count -eq 0 -and $missingGlyphs.Count -eq 0 -and $badgesOk
    ) "toneIssues=$($toneIssues | Select-Object -Unique) missingGlyphs=$($missingGlyphs -join ',') badgesOk=$badgesOk"

    # --- 7. CANONR-1149: stepper view-model (6 stages, overlays, timestamp + source tooltip) ---
    $stepItem = New-FlowItem -Repo 'alpha' -Id 'S-1' -Status 'In Progress'
    $stepItem.PrimaryStage = [PQShell.Modern.FlowBoard.TicketFlowStage]::InProgress
    $stepItem.StageStepIndex = 3
    $stepItem.OverlayState = [PQShell.Modern.FlowBoard.TicketFlowOverlayState]::Partial
    $stepItem.OverlayBadgeText = '[PARTIAL]'
    $stepItem.StageEnteredAtText = '2026-12-26 14:20'
    $stepItem.StageAgeText = '1h 5m'
    $stepItem.StageEnteredSource = 'ledger-watch'
    $stepVm = [PQShell.Modern.FlowBoard.TicketFlowStepperViewModel]::Build($stepItem)
    $stepsShapeOk = $stepVm.Steps.Count -eq 6 `
        -and $stepVm.Steps[0].IsCompleted -and $stepVm.Steps[0].MarkerText -ceq '[v]' `
        -and $stepVm.Steps[2].IsCompleted `
        -and $stepVm.Steps[3].IsActive -and $stepVm.Steps[3].MarkerText -ceq '[*]' `
        -and $stepVm.Steps[4].IsFuture -and $stepVm.Steps[4].MarkerText -ceq '[ ]' `
        -and $stepVm.HasOverlay -and $stepVm.OverlayBadgeText -ceq '[PARTIAL]' `
        -and $stepVm.TimestampDisplayText -ceq '2026-12-26 14:20 (1h 5m)'
    $allSourcesOk = $true
    foreach ($src in @('ledger-watch', 'events', 'runs', 'catalog-updated', 'catalog-created')) {
        $stepItem.StageEnteredSource = $src
        $sv = [PQShell.Modern.FlowBoard.TicketFlowStepperViewModel]::Build($stepItem)
        if (-not ($sv.TimestampTooltip.Contains($src) -and $sv.TimestampTooltip.Contains('2026-12-26 14:20') -and $sv.TimestampTooltip.Contains('1h 5m'))) {
            $allSourcesOk = $false
        }
    }
    $allOverlaysOk = $true
    foreach ($ov in @('Partial', 'Broken', 'BlockQuestions', 'BlockByOtherTask', 'BlockExternal', 'BlockNeedUserTest', 'Held', 'IdleStalled', 'Quarantined')) {
        $stepItem.OverlayState = [Enum]::Parse([PQShell.Modern.FlowBoard.TicketFlowOverlayState], $ov)
        $stepItem.OverlayBadgeText = ''
        $ovVm = [PQShell.Modern.FlowBoard.TicketFlowStepperViewModel]::Build($stepItem)
        if (-not ($ovVm.HasOverlay -and $ovVm.OverlayBadgeText.StartsWith('['))) { $allOverlaysOk = $false }
    }
    Assert-Case 'stepper-view-model-6-stages-overlays-and-timestamps' ($stepsShapeOk -and $allSourcesOk -and $allOverlaysOk) "shape=$stepsShapeOk sources=$allSourcesOk overlays=$allOverlaysOk"

    # --- 8. CANONR-1149: card view-model, active-robot pill, inline controls, stop/cancel dialogs ---
    $fxCard = New-ActionFixture
    $cardIdle = New-FlowItem -Repo 'alpha' -Id 'C-1' -Status 'Approved' -InQueue $true
    $cardIdle.Title = 'Idle queued task'
    $cardActive = New-FlowItem -Repo 'alpha' -Id 'C-2' -Status 'In Progress' -InQueue $true -RobotActive $true -Slot 3
    $cardActive.Title = 'Live robot task'
    $cardActive.ActiveRobot.Agent = 'claude'
    $cardActive.ActiveRobot.Model = 'opus'
    $cardActive.ActiveRobot.Elapsed = '12m'
    $cardActive.ActiveRobot.SeenMinutes = 2
    $cardStopping = New-FlowItem -Repo 'alpha' -Id 'C-3' -Status 'In Progress' -InQueue $true -RobotActive $true -Slot 4
    $cardStopping.ActiveRobot.Agent = 'gemini'
    $cardStopping.ActiveRobot.Model = 'neon'
    $cardStopping.ActiveRobot.Elapsed = '5m'
    $cardStopping.ActiveRobot.SeenMinutes = 0
    $cardStopping.ActiveRobot.PendingStopLevel = 'halt'

    $vmIdle = [PQShell.Modern.FlowBoard.TicketFlowCardViewModel]::Build($cardIdle, $fxCard.Controller.GetItemActionState($cardIdle))
    $vmActive = [PQShell.Modern.FlowBoard.TicketFlowCardViewModel]::Build($cardActive, $fxCard.Controller.GetItemActionState($cardActive))
    $vmStopping = [PQShell.Modern.FlowBoard.TicketFlowCardViewModel]::Build($cardStopping, $fxCard.Controller.GetItemActionState($cardStopping))

    $idleIds = ($vmIdle.InlineActions | ForEach-Object { $_.ActionId }) -join ','
    $activeIds = ($vmActive.InlineActions | ForEach-Object { $_.ActionId }) -join ','
    $a11yButtonsOk = (@($vmIdle.InlineActions + $vmActive.InlineActions | Where-Object { [string]::IsNullOrWhiteSpace($_.AccessibleName) -or [string]::IsNullOrWhiteSpace($_.ToolTip) }).Count -eq 0)

    $sConfPass = [PQShell.Modern.FlowBoard.TicketFlowStopConfirmationModel]::Create($cardActive, 'pass')
    $sConfDrain = [PQShell.Modern.FlowBoard.TicketFlowStopConfirmationModel]::Create($cardActive, 'drain')
    $sConfHalt = [PQShell.Modern.FlowBoard.TicketFlowStopConfirmationModel]::Create($cardActive, 'halt')
    $sConfKill = [PQShell.Modern.FlowBoard.TicketFlowStopConfirmationModel]::Create($cardActive, 'kill')

    $cancelCtrl = [PQShell.Modern.FlowBoard.TicketFlowCancelDialogController]::new($fxCard.Controller, $cardActive)
    $cancelBad = $cancelCtrl.SubmitAsync('wrong reason', $true).GetAwaiter().GetResult()
    $cancelOk = $cancelCtrl.SubmitAsync('not needed: replaced by flow', $true, 'halt').GetAwaiter().GetResult()

    Assert-Case 'card-view-model-robot-pill-inline-actions-and-dialogs' (
        $vmIdle.RobotBadgeText -ceq '' `
            -and $vmActive.RobotBadgeText -ceq '[ROBOT #3] claude/opus | 12m | hb 2m ago' `
            -and $vmStopping.RobotBadgeText.StartsWith('[STOPPING] (halt) [ROBOT #4] gemini/neon | 5m | hb <1m ago') `
            -and $idleIds -ceq 'move-up,move-down,pin,run,hold,cancel' `
            -and $activeIds -ceq 'move-up,move-down,pin,stop,hold,cancel' `
            -and $a11yButtonsOk `
            -and (-not $sConfPass.RequiresConfirmation) -and (-not $sConfDrain.RequiresConfirmation) `
            -and $sConfHalt.RequiresConfirmation -and $sConfKill.RequiresConfirmation `
            -and (-not $cancelBad.Success) -and $cancelBad.ExitCode -eq 2 `
            -and $cancelOk.Success -and $fxCard.Recorder.Calls.Count -eq 2
    ) "active=$($vmActive.RobotBadgeText) stopping=$($vmStopping.RobotBadgeText) idleIds=$idleIds activeIds=$activeIds calls=$($fxCard.Recorder.Calls -join '; ')"

    # --- 9. CANONR-1149: TicketFlowBoardViewController counters, filters, modes, scroll/selection preservation, empty state ---
    $fxBoard = New-ActionFixture
    $boardCtrl = [PQShell.Modern.FlowBoard.TicketFlowBoardViewController]::new($fxBoard.Controller)
    $boardCtrl.ApplySnapshot($snap)
    $c0 = $boardCtrl.Counters
    $initOk = ($c0.Queued -eq 6 -and $c0.ActiveRobots -eq 3 -and $c0.Ready24h -eq 2 -and $c0.BlockedOrHeld -eq 4 `
            -and $c0.QueueOrderCueText -ceq 'order=list' `
            -and $boardCtrl.ViewMode -eq [PQShell.Modern.FlowBoard.TicketFlowViewMode]::FlowCanvas `
            -and $boardCtrl.StageColumns.Count -eq 6 `
            -and (-not $boardCtrl.EmptyState.IsEmpty))

    # Preserve scroll offset & selection across repeated 4 s background refreshes
    $boardCtrl.SelectTarget('alpha:A-10')
    $boardCtrl.SetScrollOffsets(240.0, 120.0)
    $boardCtrl.ApplySnapshot($snap)
    $preserveOk = ($boardCtrl.SelectedTarget -ceq 'alpha:A-10' -and $boardCtrl.VerticalScrollOffset -eq 240.0 -and $boardCtrl.HorizontalScrollOffset -eq 120.0)

    # Reorder notice propagation and dismissal on order=rank
    $mvRes = $boardCtrl.MoveUpAsync($a10).GetAwaiter().GetResult()
    $noticeShown = $boardCtrl.ReorderNoticeText.Length -eq 0 # snap is order=list
    $snapRank = [PQShell.Modern.FlowBoard.TicketFlowBoardSnapshot]::new()
    $snapRank.QueueOrder = 'rank'
    $snapRank.AvailableRepos = $snap.AvailableRepos
    $snapRank.AllItems = $snap.AllItems
    $boardCtrl.ApplySnapshot($snapRank)
    $mvRankRes = $boardCtrl.MoveUpAsync($a10).GetAwaiter().GetResult()
    $noticeRankShown = $boardCtrl.Counters.QueueOrderCueText -ceq 'order=rank' -and $boardCtrl.ReorderNoticeText.Contains('order=rank')
    $boardCtrl.DismissReorderNotice()
    $noticeCleared = $boardCtrl.ReorderNoticeText -ceq ''

    # Top/Bottom/Before/After reach 'pq move' from the view controller; anchors exclude the ticket itself
    $anchors = @($boardCtrl.GetMoveAnchorTargets($a10))
    $anchorsOk = ($anchors.Count -gt 0 -and $anchors -cnotcontains $a10.Target)
    $moveModesOk = $false
    if ($anchorsOk) {
        $moveModesOk = $boardCtrl.MoveTopAsync($a10).GetAwaiter().GetResult().Message.Length -gt 0 `
            -and $boardCtrl.MoveBottomAsync($a10).GetAwaiter().GetResult().Message.Length -gt 0 `
            -and $boardCtrl.MoveBeforeAsync($a10, $anchors[0]).GetAwaiter().GetResult().Success `
            -and $boardCtrl.MoveAfterAsync($a10, $anchors[0]).GetAwaiter().GetResult().Success
    }
    Assert-Case 'board-view-controller-top-bottom-before-after-anchors' ($anchorsOk -and $moveModesOk) "anchors=$($anchors.Count) modes=$moveModesOk"
    $boardCtrl.DismissReorderNotice()

    # Filters + StageColumns mode + calm empty state
    $boardCtrl.SetViewMode([PQShell.Modern.FlowBoard.TicketFlowViewMode]::StageColumns)
    $boardCtrl.SetRobotsOnly($true)
    $robotsCount = $boardCtrl.VisibleCards.Count
    $boardCtrl.SetProjectFilter('beta')
    $emptyFiltered = $boardCtrl.EmptyState.IsEmpty -and $boardCtrl.EmptyState.HasActiveFilters -and $boardCtrl.EmptyState.Headline.Contains('match')
    $boardCtrl.ClearFilters()
    $boardCtrl.SetShowReady24h($false)
    $noReadyCount = $boardCtrl.VisibleCards.Count
    $boardCtrl.SetStageFilter([PQShell.Modern.FlowBoard.TicketFlowStage]::InProgress)
    $inProgCount = $boardCtrl.VisibleCards.Count
    $boardCtrl.ClearFilters()
    $boardCtrl.SetSearchText('no-such-ticket-xyz')
    $emptySearch = $boardCtrl.EmptyState.IsEmpty
    $boardCtrl.ClearFilters()
    $emptySnap = [PQShell.Modern.FlowBoard.TicketFlowBoardSnapshot]::new()
    $boardCtrl.ApplySnapshot($emptySnap)
    $emptyClear = $boardCtrl.EmptyState.IsEmpty -and (-not $boardCtrl.EmptyState.HasActiveFilters)

    Assert-Case 'board-view-controller-counters-filters-modes-scroll-and-empty-state' (
        $initOk -and $preserveOk -and $noticeShown -and $noticeRankShown -and $noticeCleared `
            -and $boardCtrl.ViewMode -eq [PQShell.Modern.FlowBoard.TicketFlowViewMode]::StageColumns `
            -and $robotsCount -eq 3 -and $emptyFiltered -and $noReadyCount -eq 8 -and $inProgCount -eq 3 `
            -and $emptySearch -and $emptyClear
    ) "init=$initOk preserve=$preserveOk noticeRank=$noticeRankShown robots=$robotsCount noReady=$noReadyCount inProg=$inProgCount emptyFiltered=$emptyFiltered emptyClear=$emptyClear"
    $boardCtrl.Dispose()

    # --- 10. CANONR-1149: WPF controls accessibility and Sza.UiKit wiring ---
    $stepperText = [IO.File]::ReadAllText((Join-Path $flowSrc 'TicketFlowStageStepperControl.cs'))
    $cardText = [IO.File]::ReadAllText((Join-Path $flowSrc 'TicketFlowCardControl.cs'))
    $viewText = [IO.File]::ReadAllText((Join-Path $flowSrc 'TicketFlowBoardView.cs'))
    $wiringOk = $stepperText.Contains('AutomationProperties.SetName') `
        -and $stepperText.Contains('AutomationProperties.SetAutomationId') `
        -and $stepperText.Contains('ToolTip =') `
        -and $cardText.Contains('AutomationProperties.SetName') `
        -and $cardText.Contains('e.ClickCount == 2') `
        -and $cardText.Contains('QuestionDialog') `
        -and $cardText.Contains('EditorDialog') `
        -and $cardText.Contains('KitDialogs.ShowAsync') `
        -and $viewText.Contains('KitCommandBar') `
        -and $viewText.Contains('KitChipStrip') `
        -and $viewText.Contains('KitTextBox') `
        -and $viewText.Contains('KitEmptyState') `
        -and $viewText.Contains('RichSurfacePaletteResolver') `
        -and $viewText.Contains('Flow Canvas') `
        -and $viewText.Contains('Stage Columns') `
        -and $viewText.Contains('Robots active only') `
        -and $viewText.Contains('Show Ready (24h)') `
        -and $viewText.Contains('AutomationProperties.SetName') `
        -and $viewText.Contains('AutomationProperties.SetAutomationId')
    foreach ($commandId in 'flow.item.top', 'flow.item.bottom', 'flow.item.before', 'flow.item.after', 'flow.item.session') {
        $wiringOk = $wiringOk -and $viewText.Contains("`"$commandId`"")
    }
    Assert-Case 'wpf-controls-accessibility-and-uikit-wiring' $wiringOk

    # --- 11. Static purity, W2/W3/W8, zero-hex, zero-network, zero-write, and house-style guards across FlowBoard/*.cs ---
    function Strip-WpfGuardedBlocks([string]$Text) {
        $lines = $Text -split "`r?`n"
        $out = [Collections.Generic.List[string]]::new()
        $depth = 0
        foreach ($line in $lines) {
            if ($line -match '^\s*#if\s+!PQSHELL_FLOWBOARD_CORE_ONLY\b') {
                $depth = 1
                continue
            }
            if ($depth -gt 0) {
                if ($line -match '^\s*#if\b') { $depth++ }
                elseif ($line -match '^\s*#endif\b') { $depth-- }
                continue
            }
            $out.Add($line)
        }
        return ($out -join "`n")
    }

    $rxWpf = [regex]::new('\b(?:System\.Windows|PresentationFramework|PresentationCore|WindowsBase)\b')
    $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
    $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
    $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
    $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
    $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
    $rxWinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox|TaskDialog)\b')
    $rxNet = [regex]::new('System\.Net\.Sockets|\b(?:TcpListener|TcpClient|UdpClient|HttpListener|WebListener|IPEndPoint|IPAddress|Socket|WebSocket|HttpClient)\b')
    $rxWrite = [regex]::new('\b(?:WriteAllText|WriteAllBytes|AppendAllText|FileMode\.Create|FileMode\.OpenOrCreate|FileMode\.Append)\b')
    $rxHouse = [regex]::new('\.\.\.|[\u2013\u2014]')

    # Provable-failable negative self-checks
    $selfOk = $rxW2Control.IsMatch('new Button()') `
        -and $rxW2Template.IsMatch('new DataTemplate()') `
        -and $rxW2KitStyle.IsMatch('"Kit.Primary"') `
        -and $rxW2WinSub.IsMatch('class Bad : KitWindow') `
        -and $rxW3Colour.IsMatch('"#AABBCC"') `
        -and $rxWinForms.IsMatch('MessageBox.Show("x")') `
        -and $rxNet.IsMatch('new TcpClient()') `
        -and $rxWrite.IsMatch('File.WriteAllText("a", "b")') `
        -and $rxHouse.IsMatch('wait...')

    $pureFiles = @('TicketFlowModels.cs', 'TicketFlowStageMapper.cs', 'TicketFlowTimestampResolver.cs', 'TicketFlowBoardService.cs', 'TicketFlowActionController.cs', 'TicketFlowThemeAdapter.cs')
    $purityViolations = [Collections.Generic.List[string]]::new()
    if (-not $selfOk) { $purityViolations.Add('guard negative self-check failed') }

    $xamlFiles = @(Get-ChildItem -LiteralPath $flowSrc -Filter '*.xaml' -File)
    if ($xamlFiles.Count -gt 0) { $purityViolations.Add("W2-xaml: $($xamlFiles.Name -join ',')") }

    $csFiles = @(Get-ChildItem -LiteralPath $flowSrc -Filter '*.cs' -File)
    if ($csFiles.Count -ne 10) { $purityViolations.Add("expected 10 files under FlowBoard/, got $($csFiles.Count)") }
    foreach ($f in $csFiles) {
        $raw = [IO.File]::ReadAllText($f.FullName)
        $code = Remove-CsCommentsAndStrings $raw
        $isPure = $pureFiles -contains $f.Name
        $wpfCheckText = if ($isPure) { $code } else { Remove-CsCommentsAndStrings (Strip-WpfGuardedBlocks $raw) }
        if ($rxWpf.IsMatch($wpfCheckText)) { $purityViolations.Add("$($f.Name): unguarded WPF reference") }
        if ($rxW2Control.IsMatch($code)) { $purityViolations.Add("$($f.Name): W2-control violation") }
        if ($rxW2Template.IsMatch($code)) { $purityViolations.Add("$($f.Name): W2-template violation") }
        if ($rxW2KitStyle.IsMatch($raw)) { $purityViolations.Add("$($f.Name): W2-kit-style violation") }
        if ($rxW2WinSub.IsMatch($code)) { $purityViolations.Add("$($f.Name): W2-window-subclass violation") }
        if ($rxW3Colour.IsMatch($raw)) { $purityViolations.Add("$($f.Name): W3-colour or raw hex literal") }
        if ($rxWinForms.IsMatch($raw)) { $purityViolations.Add("$($f.Name): W8-winforms reference") }
        if ($rxNet.IsMatch($code)) { $purityViolations.Add("$($f.Name): network reference") }
        if ($rxWrite.IsMatch($code)) { $purityViolations.Add("$($f.Name): file write reference") }
        if ($rxHouse.IsMatch($raw)) { $purityViolations.Add("$($f.Name): house-style (... or en/em-dash) violation") }
    }
    # 30. CANONR-1596: Hold-reason formatting from pqtickets next, card/tooltip projection, Run pre-check & refusal banner
    $holdRoot = Join-Path $tmp 'portfolio-hold-reasons'
    $holdRepoDir = Join-Path $tmp 'repo-hold-a'
    $null = New-Item -ItemType Directory -Force (Join-Path $holdRepoDir 'PLAN')
    $null = New-Item -ItemType Directory -Force $holdRoot
    $holdReposJson = @{
        repos = @(
            @{ key = 'alpha'; path = $holdRepoDir; journalPath = 'PLAN/spec-catalog.jsonl' }
        )
    } | ConvertTo-Json -Depth 4
    [IO.File]::WriteAllText((Join-Path $holdRoot 'repos.json'), $holdReposJson)
    $holdLedger = @(
        '{"id":"A-1","status":"Draft","title":"Future ticket","priority":50,"created":"2027-01-01"}',
        '{"id":"A-2","status":"In Progress","title":"Leased ticket","priority":50,"created":"2027-01-01"}',
        '{"id":"A-3","status":"Draft","title":"Blocked ticket","priority":50,"created":"2027-01-01"}',
        '{"id":"A-4","status":"BlockByOtherTask","statusNote":"B-9","title":"Fallback blocked","priority":50,"created":"2027-01-01"}'
    ) -join "`n"
    [IO.File]::WriteAllText((Join-Path $holdRepoDir 'PLAN/spec-catalog.jsonl'), $holdLedger + "`n")
    $holdQueue = @(
        '## Active',
        'alpha:A-1',
        'alpha:A-2',
        'alpha:A-3',
        'alpha:A-4'
    ) -join "`n"
    [IO.File]::WriteAllText((Join-Path $holdRoot 'PORTFOLIO_QUEUE.md'), $holdQueue + "`n")

    $nextPayload = [System.Text.Json.Nodes.JsonNode]::Parse('{
      "supported": true,
      "auto_skipped": [
        { "id": "A-1", "reason": "not-before", "detail": "Not before 2027-01-03" },
        { "id": "A-3", "reason": "blocker-not-verified", "detail": "Depends on B-1, B-2, B-3" }
      ],
      "leased_ids": [
        { "id": "A-2", "sessionId": "agent-42", "host": "pc", "reason": "run-spec-queue", "last_seen_minutes": 4.2 }
      ]
    }').AsObject()

    $providerSb = { param($k) if ($k -eq 'alpha') { return ,$nextPayload } return $null }.GetNewClosure()
    $provider = [Func[string, System.Text.Json.Nodes.JsonObject]]$providerSb
    $holdSvc = [PQShell.Modern.FlowBoard.TicketFlowBoardService]::new([Func[DateTimeOffset]]{ [DateTimeOffset]::Parse('2027-01-01T12:00:00Z') }, [Func[int, string, bool]]{ param($p, $s) $false }, 3, $provider)
    $holdSnap = $holdSvc.LoadBoard($holdRoot, $null)
    $it1 = @($holdSnap.Items | Where-Object { $_.TicketId -eq 'A-1' })[0]
    $it2 = @($holdSnap.Items | Where-Object { $_.TicketId -eq 'A-2' })[0]
    $it3 = @($holdSnap.Items | Where-Object { $_.TicketId -eq 'A-3' })[0]
    $it4 = @($holdSnap.Items | Where-Object { $_.TicketId -eq 'A-4' })[0]
    $holdFmtOk = $null -ne $it1 -and $it1.RunHoldKind -eq [PQShell.Modern.FlowBoard.TicketFlowRunHoldKind]::NotBefore `
        -and $it1.RunHoldReason -eq 'Held until 2027-01-03 (Not before)' `
        -and $it1.RunHoldNotBefore -eq '2027-01-03' `
        -and $null -ne $it2 -and $it2.RunHoldKind -eq [PQShell.Modern.FlowBoard.TicketFlowRunHoldKind]::LiveLease `
        -and $it2.RunHoldReason -eq 'Leased by agent-42, last seen 4 min ago' `
        -and $it2.RunHoldLeaseHolder -eq 'agent-42' `
        -and $null -ne $it3 -and $it3.RunHoldKind -eq [PQShell.Modern.FlowBoard.TicketFlowRunHoldKind]::OpenBlockers `
        -and $it3.RunHoldOpenBlockerCount -eq 3 `
        -and $it3.RunHoldReason -eq 'Waits for 3 blockers' `
        -and $null -ne $it4 -and $it4.RunHoldKind -eq [PQShell.Modern.FlowBoard.TicketFlowRunHoldKind]::OpenBlockers `
        -and $it4.RunHoldReason -eq 'Waits for blockers (B-9)'
    Assert-Case 'hold-reason-picker-next-and-fallback' $holdFmtOk "A1=$($it1.RunHoldReason) | A2=$($it2.RunHoldReason) | A3=$($it3.RunHoldReason) | A4=$($it4.RunHoldReason)"

    # Card & Run tooltip projection
    $holdFx = New-ActionFixture
    $holdActions = $holdFx.Controller
    $st1 = $holdActions.GetItemActionState($it1)
    $card1 = [PQShell.Modern.FlowBoard.TicketFlowCardViewModel]::Build($it1, $st1, $false)
    $runBtn1 = @($card1.InlineActions | Where-Object { $_.ActionId -eq 'run' })[0]
    $cardHoldOk = $st1.RunHoldReason -eq 'Held until 2027-01-03 (Not before)' `
        -and $card1.RunHoldReason -eq 'Held until 2027-01-03 (Not before)' `
        -and $card1.MetaLine.Contains('Held until 2027-01-03 (Not before)') `
        -and $null -ne $runBtn1 -and $runBtn1.ToolTip -eq 'Held until 2027-01-03 (Not before)'
    Assert-Case 'hold-reason-card-and-run-tooltip' $cardHoldOk "meta=$($card1.MetaLine) | tip=$($runBtn1.ToolTip)"

    # Run pre-check refuses without calling RunTicketNowAsync and populates refusal banner
    $boardCtlHold = [PQShell.Modern.FlowBoard.TicketFlowBoardViewController]::new($holdActions)
    $preRes = $boardCtlHold.RunNowAsync($it1).GetAwaiter().GetResult()
    $preCheckOk = (-not $preRes.Success) -and $preRes.ExitCode -eq 3 `
        -and $holdFx.Recorder.Calls.Count -eq 0 `
        -and $preRes.Message.Contains('Held until 2027-01-03 (Not before)') `
        -and $boardCtlHold.RunRefusalBannerText.Contains('Held until 2027-01-03 (Not before)')
    $boardCtlHold.DismissRunRefusalBanner()
    $preCheckOk = $preCheckOk -and ($boardCtlHold.RunRefusalBannerText -eq '')
    Assert-Case 'hold-reason-run-precheck-and-banner' $preCheckOk "ok=$($preRes.Success) exit=$($preRes.ExitCode) calls=$($holdFx.Recorder.Calls.Count) msg=$($preRes.Message)"

    # 31. CANONR-1597: Contextual hold actions (Run anyway clear Not before, silent-only Release stale lease, Open blockers)
    $specA1Path = Join-Path $holdRepoDir 'PLAN/A-1_future.md'
    [IO.File]::WriteAllText($specA1Path, "# A-1_future`n`n**Status:** Draft`n**Not before:** 2027-01-03`n`nBody.`n")
    $holdLedgerWithSpec = @(
        '{"id":"A-1","status":"Draft","title":"Future ticket","priority":50,"created":"2027-01-01","file":"PLAN/A-1_future.md"}',
        '{"id":"A-2","status":"In Progress","title":"Leased ticket","priority":50,"created":"2027-01-01"}',
        '{"id":"A-3","status":"Draft","title":"Blocked ticket","priority":50,"created":"2027-01-01"}'
    ) -join "`n"
    [IO.File]::WriteAllText((Join-Path $holdRepoDir 'PLAN/spec-catalog.jsonl'), $holdLedgerWithSpec + "`n")
    $holdCalls = [System.Collections.Generic.List[string]]::new()
    $holdRunner = [Func[string, System.Collections.Generic.IReadOnlyList[string], System.Threading.CancellationToken, System.Threading.Tasks.Task[PQShell.Modern.Data.PortfolioCliResult]]]{
        param($scriptPath, $argsList, $ct)
        $holdCalls.Add(([IO.Path]::GetFileName($scriptPath) + ' ' + ($argsList -join ' ')))
        return [System.Threading.Tasks.Task]::FromResult([PQShell.Modern.Data.PortfolioCliResult]@{ ExitCode = 0; Output = 'ok' })
    }
    $holdDataSvc = [PQShell.Modern.Data.FilePortfolioDataService]::new($holdRoot, $null, $null, $null, $holdRunner)
    $openedBlockers = [System.Collections.Generic.List[string]]::new()
    $blockersOpener = [Func[PQShell.Modern.FlowBoard.TicketFlowItem, bool]]{
        param($item)
        $openedBlockers.Add($item.Target)
        return $true
    }
    $actHold = [PQShell.Modern.FlowBoard.TicketFlowActionController]::new($holdDataSvc, $null, $null, $null, $null, $null, $blockersOpener)

    # 31a. Action gating & card inline buttons
    $stNotBefore = $actHold.GetItemActionState($it1)
    $cardNotBefore = [PQShell.Modern.FlowBoard.TicketFlowCardViewModel]::Build($it1, $stNotBefore, $false)
    $hasClearBtn = @($cardNotBefore.InlineActions | Where-Object { $_.ActionId -eq 'run-anyway-clear-not-before' }).Count -eq 1

    $it2.RunHoldLeaseIsSilent = $false
    $stLiveLease = $actHold.GetItemActionState($it2)
    $cardLiveLease = [PQShell.Modern.FlowBoard.TicketFlowCardViewModel]::Build($it2, $stLiveLease, $false)
    $hasLiveReleaseBtn = @($cardLiveLease.InlineActions | Where-Object { $_.ActionId -eq 'release-stale-lease' }).Count -gt 0

    $it2.RunHoldLeaseIsSilent = $true
    $stSilentLease = $actHold.GetItemActionState($it2)
    $cardSilentLease = [PQShell.Modern.FlowBoard.TicketFlowCardViewModel]::Build($it2, $stSilentLease, $false)
    $hasSilentReleaseBtn = @($cardSilentLease.InlineActions | Where-Object { $_.ActionId -eq 'release-stale-lease' }).Count -eq 1

    $stBlockers = $actHold.GetItemActionState($it3)
    $cardBlockers = [PQShell.Modern.FlowBoard.TicketFlowCardViewModel]::Build($it3, $stBlockers, $false)
    $hasBlockersBtn = @($cardBlockers.InlineActions | Where-Object { $_.ActionId -eq 'open-blockers' }).Count -eq 1

    $gatingOk = $stNotBefore.CanRunAnywayClearNotBefore -and (-not $stNotBefore.CanReleaseStaleLease) -and (-not $stNotBefore.CanOpenBlockers) -and $hasClearBtn `
        -and (-not $stLiveLease.CanReleaseStaleLease) -and (-not $hasLiveReleaseBtn) `
        -and $stSilentLease.CanReleaseStaleLease -and $hasSilentReleaseBtn `
        -and $stBlockers.CanOpenBlockers -and $hasBlockersBtn
    Assert-Case 'hold-actions-gating-and-card-buttons' $gatingOk "nb=$($stNotBefore.CanRunAnywayClearNotBefore)/$hasClearBtn live=$($stLiveLease.CanReleaseStaleLease)/$hasLiveReleaseBtn silent=$($stSilentLease.CanReleaseStaleLease)/$hasSilentReleaseBtn blk=$($stBlockers.CanOpenBlockers)/$hasBlockersBtn"

    # 31b. Run anyway (clear Not before) removes Not before line and calls RunTicketNowAsync
    $clearRes = $actHold.RunAnywayClearNotBeforeAsync($it1).GetAwaiter().GetResult()
    $specAfter = [IO.File]::ReadAllText($specA1Path)
    $clearRunOk = $clearRes.Success -and $clearRes.RefreshRecommended `
        -and (-not $specAfter.Contains('Not before:')) `
        -and $specAfter.Contains('Body.') `
        -and @($holdCalls | Where-Object { $_ -like 'pq.ps1 start -Ticket alpha:A-1' }).Count -eq 1
    Assert-Case 'hold-action-clear-not-before-and-run' $clearRunOk "ok=$($clearRes.Success) calls=$($holdCalls -join '; ')"

    # 31c. Release stale lease refuses when holder is active, succeeds when silent
    $holdCalls.Clear()
    $it2.RunHoldLeaseIsSilent = $false
    $refusedLease = $actHold.ReleaseStaleLeaseAsync($it2).GetAwaiter().GetResult()
    $liveGuardOk = (-not $refusedLease.Success) -and $refusedLease.ExitCode -eq 3 -and $holdCalls.Count -eq 0

    $it2.RunHoldLeaseIsSilent = $true
    $releasedLease = $actHold.ReleaseStaleLeaseAsync($it2).GetAwaiter().GetResult()
    $silentReleaseOk = $releasedLease.Success -and $releasedLease.RefreshRecommended `
        -and @($holdCalls | Where-Object { $_ -like 'ticket-lease.ps1 -Verb Release -Id A-2' }).Count -eq 1
    Assert-Case 'hold-action-release-stale-lease-guard' ($liveGuardOk -and $silentReleaseOk) "liveGuard=$liveGuardOk silentOk=$silentReleaseOk calls=$($holdCalls -join '; ')"

    # 31d. Open blockers routes through blockersOpener
    $openedOk = $actHold.OpenBlockers($it3) -and $openedBlockers.Count -eq 1 -and $openedBlockers[0] -eq 'alpha:A-3' `
        -and (-not $actHold.OpenBlockers($it1))
    Assert-Case 'hold-action-open-blockers-routing' $openedOk "opened=$($openedBlockers -join ',')"

    # 32. CANONR-1594 integration: cross-repo/unresolvable blockers, fail-soft stale lease/Not-before fallback, exit-3 worker refusal banner, and refusal command bar refresh
    $nextExtraPayload = [System.Text.Json.Nodes.JsonNode]::Parse('{
      "supported": true,
      "auto_skipped": [
        { "id": "A-1", "reason": "blocker-cross-repo", "detail": "Depends on cross-repo beta:B-7, gamma:G-2" },
        { "id": "A-3", "reason": "blocker-unresolvable", "detail": "missing Blocker token" }
      ],
      "leased_ids": []
    }').AsObject()
    $extraProviderSb = { param($k) if ($k -eq 'alpha') { return ,$nextExtraPayload } return $null }.GetNewClosure()
    $extraSvc = [PQShell.Modern.FlowBoard.TicketFlowBoardService]::new([Func[DateTimeOffset]]{ [DateTimeOffset]::Parse('2027-01-01T12:00:00Z') }, [Func[int, string, bool]]{ param($p, $s) $false }, 3, [Func[string, System.Text.Json.Nodes.JsonObject]]$extraProviderSb)
    $extraSnap = $extraSvc.LoadBoard($holdRoot, $null)
    $ex1 = @($extraSnap.Items | Where-Object { $_.TicketId -eq 'A-1' })[0]
    $ex3 = @($extraSnap.Items | Where-Object { $_.TicketId -eq 'A-3' })[0]
    $extraBlockersOk = $null -ne $ex1 -and $ex1.RunHoldKind -eq [PQShell.Modern.FlowBoard.TicketFlowRunHoldKind]::OpenBlockers `
        -and $ex1.RunHoldReason -eq 'Waits for 2 cross-repo blockers' -and $ex1.RunHoldOpenBlockerCount -eq 2 `
        -and $null -ne $ex3 -and $ex3.RunHoldKind -eq [PQShell.Modern.FlowBoard.TicketFlowRunHoldKind]::OpenBlockers `
        -and $ex3.RunHoldReason -eq 'Blocker link is missing (missing Blocker token)'
    Assert-Case 'hold-reason-cross-repo-and-unresolvable-blockers' $extraBlockersOk "A1=$($ex1.RunHoldReason) | A3=$($ex3.RunHoldReason)"

    # Fail-soft fallback when pqtickets next returns null (e.g. files mode or stale >45m lease-doubt)
    [IO.File]::WriteAllText($specA1Path, "# A-1_future`n`n**Status:** Draft`n**Not before:** 2027-01-05`n`nBody.`n")
    $leasesDir = Join-Path $holdRepoDir 'temp/SPEC-TICKET.LEASES'
    $null = New-Item -ItemType Directory -Force $leasesDir
    $staleSeenMs = ([DateTimeOffset]::Parse('2027-01-01T11:00:00Z')).ToUnixTimeMilliseconds()
    $staleLeaseJson = (@{ id = 'A-2'; sessionId = 'silent-agent'; host = 'pc'; lastSeenAt = $staleSeenMs } | ConvertTo-Json -Compress)
    [IO.File]::WriteAllText((Join-Path $leasesDir 'A-2.json'), $staleLeaseJson)
    $nullProvider = [Func[string, System.Text.Json.Nodes.JsonObject]]{ param($k) return $null }
    $fbSvc = [PQShell.Modern.FlowBoard.TicketFlowBoardService]::new([Func[DateTimeOffset]]{ [DateTimeOffset]::Parse('2027-01-01T12:00:00Z') }, [Func[int, string, bool]]{ param($p, $s) $false }, 3, $nullProvider)
    $fbSnap = $fbSvc.LoadBoard($holdRoot, $null)
    $fb1 = @($fbSnap.Items | Where-Object { $_.TicketId -eq 'A-1' })[0]
    $fb2 = @($fbSnap.Items | Where-Object { $_.TicketId -eq 'A-2' })[0]
    $fbOk = $null -ne $fb1 -and $fb1.RunHoldKind -eq [PQShell.Modern.FlowBoard.TicketFlowRunHoldKind]::NotBefore `
        -and $fb1.RunHoldReason -eq 'Held until 2027-01-05 (Not before)' `
        -and $null -ne $fb2 -and $fb2.RunHoldKind -eq [PQShell.Modern.FlowBoard.TicketFlowRunHoldKind]::LiveLease `
        -and $fb2.RunHoldLeaseIsSilent -and $fb2.RunHoldReason -eq 'Leased by silent-agent, last seen 60 min ago'
    Assert-Case 'hold-reason-fallback-stale-lease-and-not-before' $fbOk "A1=$($fb1.RunHoldReason) | A2=$($fb2.RunHoldReason) silent=$($fb2.RunHoldLeaseIsSilent)"

    # Worker exit-3 refusal on an unheld item surfaces in RunRefusalBannerText and refusal bar refreshes in SyncView
    $exit3Runner = [Func[string, System.Collections.Generic.IReadOnlyList[string], System.Threading.CancellationToken, System.Threading.Tasks.Task[PQShell.Modern.Data.PortfolioCliResult]]]{
        param($scriptPath, $argsList, $ct)
        return [System.Threading.Tasks.Task]::FromResult([PQShell.Modern.Data.PortfolioCliResult]@{ ExitCode = 3; Output = 'pq: ticket alpha:A-9 not run - held until 2027-01-09 (Not before)' })
    }
    $exit3DataSvc = [PQShell.Modern.Data.FilePortfolioDataService]::new($holdRoot, $null, $null, $null, $exit3Runner)
    $exit3Act = [PQShell.Modern.FlowBoard.TicketFlowActionController]::new($exit3DataSvc)
    $exit3Board = [PQShell.Modern.FlowBoard.TicketFlowBoardViewController]::new($exit3Act)
    $unheldItem = [PQShell.Modern.FlowBoard.TicketFlowItem]@{ RepoKey = 'alpha'; TicketId = 'A-9'; RawStatus = 'Draft' }
    $exit3Res = $exit3Board.RunNowAsync($unheldItem).GetAwaiter().GetResult()
    $viewSrc = [IO.File]::ReadAllText((Join-Path $flowSrc 'TicketFlowBoardView.cs'))
    $exit3Ok = (-not $exit3Res.Success) -and $exit3Res.ExitCode -eq 3 `
        -and $exit3Board.RunRefusalBannerText.Contains('held until 2027-01-09 (Not before)') `
        -and $null -ne $exit3Board.RunRefusalItem -and $exit3Board.RunRefusalItem.Target -eq 'alpha:A-9' `
        -and $viewSrc.Contains('_refusalCommandBar.Refresh()')
    Assert-Case 'hold-reason-worker-exit3-banner-and-bar-refresh' $exit3Ok "exit=$($exit3Res.ExitCode) banner=$($exit3Board.RunRefusalBannerText)"

    Assert-Case 'flow-board-static-purity-guard' ($purityViolations.Count -eq 0) ($purityViolations -join '; ')
}
finally {
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (Test-Path -LiteralPath $tmp) {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

"pqshell-flow-board: $($script:passed + $script:failed) case(s), $($script:passed) passed, $($script:failed) failed"
if ($script:failed -gt 0) { exit 1 }
exit 0
