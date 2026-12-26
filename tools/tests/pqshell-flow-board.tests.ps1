#requires -Version 7.0
# CANONR-1147 & CANONR-1148 (children 2/5 and 3/5 of CANONR-1140): pure-.NET Ticket Flow Board models,
# stage mapper, 4-tier stage-entry timestamp resolver, non-locking cross-project aggregator,
# MoveQueueRowAsync validation/delegation, TicketFlowActionController, and static purity guards.
# Compiles pure-.NET sources in-process with Add-Type (no WPF, no dotnet build).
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
    (Join-Path $flowSrc 'TicketFlowActionController.cs')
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
    Add-Type -Path ($sourcePaths + @($helperCsPath)) -ReferencedAssemblies $refs -CompilerOptions @('/nullable:enable', '/warnaserror:CS0108,CS0162,CS0164,CS0168,CS0219,CS0414,CS0649,CS1998') -IgnoreWarnings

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

    # --- 6. Static purity guard across FlowBoard/*.cs ---
    $rxWpf = [regex]::new('\b(?:System\.Windows|PresentationFramework|PresentationCore|WindowsBase)\b')
    $rxWinForms = [regex]::new('\b(?:System\.Windows\.Forms|MessageBox)\b')
    $rxHex = [regex]::new('"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
    $rxNet = [regex]::new('System\.Net\.Sockets|\b(?:TcpListener|TcpClient|UdpClient|HttpListener|WebListener|IPEndPoint|IPAddress|Socket|WebSocket|HttpClient)\b')
    $rxWrite = [regex]::new('\b(?:WriteAllText|WriteAllBytes|AppendAllText|FileMode\.Create|FileMode\.OpenOrCreate|FileMode\.Append)\b')

    $purityViolations = [Collections.Generic.List[string]]::new()
    $csFiles = @(Get-ChildItem -LiteralPath $flowSrc -Filter '*.cs' -File)
    if ($csFiles.Count -ne 5) { $purityViolations.Add("expected 5 files under FlowBoard/, got $($csFiles.Count)") }
    foreach ($f in $csFiles) {
        $raw = [IO.File]::ReadAllText($f.FullName)
        $code = Remove-CsCommentsAndStrings $raw
        if ($rxWpf.IsMatch($code)) { $purityViolations.Add("$($f.Name): WPF reference") }
        if ($rxWinForms.IsMatch($code)) { $purityViolations.Add("$($f.Name): WinForms reference") }
        if ($rxHex.IsMatch($raw)) { $purityViolations.Add("$($f.Name): raw hex color literal") }
        if ($rxNet.IsMatch($code)) { $purityViolations.Add("$($f.Name): network reference") }
        if ($rxWrite.IsMatch($code)) { $purityViolations.Add("$($f.Name): file write reference") }
    }
    Assert-Case 'flow-board-static-purity-guard' ($purityViolations.Count -eq 0) ($purityViolations -join '; ')
}
finally {
    if (Test-Path -LiteralPath $tmp) {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

"pqshell-flow-board: $($script:passed + $script:failed) case(s), $($script:passed) passed, $($script:failed) failed"
if ($script:failed -gt 0) { exit 1 }
exit 0
