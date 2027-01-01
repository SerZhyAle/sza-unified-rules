#requires -Version 7.0
<#
.SYNOPSIS
    Fast standalone checks for PQShell.Modern Health Hub DTOs, canonical readers (CANONR-1037),
    local snooze store, filter engine, badge math, stamp-gated coordinator (CANONR-1038),
    action bridge payload builders, URL allowlist, live Daily Watch refresh runner (CANONR-1039),
    and theme adapter, Nightly Matrix, Daily Watch Feed, and Health Hub View UI layers (CANONR-1041).
.DESCRIPTION
    Compiles tools/harness/portfolio/gui/modern/Health/*.cs (plus Data/PortfolioModels.cs and
    Surfaces/IRichSurfaceHost.cs) with Add-Type (pure .NET via PQSHELL_HEALTH_CORE_ONLY, no WPF,
    no dotnet build, zero network calls) and exercises throwaway portfolio directories.
    Cases:
      1  sources inventory and pure-.NET Add-Type compile
      2  NightlyStateReader reporter rows parity (Green, Red streak + Failures[] + TicketId + Stale,
         Stale at 30 h, Running < 6 h, StuckRunning >= 6 h, OldTree, Unreadable missing/bad time & state)
      3  NightlyStateReader watch fallback & repos.json union (rows precedence, NeverRan, Green,
         Red via ok:false/exitCode/verdict/status, Stale last red/green, OldTree git-clone, Unreadable
         corrupt/no-time/unregistered, corrupt nightly.json, non-locking shared read)
      4  DailyWatchFeedReader 6-category parsing, AlertsByCategory invariant, LinkedTickets,
         ReplyDraft, SourceUrl, ProductChannel, Severity, LedgerBehind, RecentChanges, Limits,
         and zero noisy cards from healthy discovered outreach records
      5  deduplication stability & firstSeen age across repeated morning runs (no duplicate cards,
         no NEW flip-back, stale new=true cleared next day, state crash alert deduplication)
      6  26 h overdue detection (25.9 h vs 26.0 h vs 30.5 h), missing run record, parts non-ok
         friendly names, Not read lines with last-read stamp, outreach unavailable/access-restricted
         with lastSuccessfulObservedAt fallback, non-locking shared read, and HealthHubSnapshot.Combine
      7  static read-only, zero-network (invariant 11), scoped-process, zero-WPF, zero-product-literal,
         house-style ellipsis, HealthSnoozeStore atomic/no-permanent-mute, and Action Bridge security
         guards with negative self-checks
      8  HealthSnoozeStore midnight expiry, unsnooze, auto-pruning of resolved/expired keys,
         no-op mtime preservation, corrupt recovery, tampered far-future rejection, zero canonical mutation
      9  HealthHubFilterEngine chips (All, CriticalOnly, NewToday, single ProjectKey, Snoozed chip)
         and HealthBadgeSummary primary actionable math excluding stuck external PRs (Section 7.3)
      10 HealthHubCoordinator stamp-gated refresh over all 6 watched files, zero polling churn,
         local snooze updates without redundant reload, midnight auto-expiry, ForceRefresh, and
         read-only IHealthHubFeed reflection check
      11 BuildCopyFailuresText, BuildNightlyBugDraft, and BuildCrashBugDraft prefill payloads (Sec 6.3)
      12 BuildReplyDraftPrompt & BuildFixSessionPrompt safety guardrails and LaunchAiSession tamper rejection
      13 HealthSourceUrlValidator allowlist (file:/javascript:/cmd:/data:/vbscript:/UNC/userinfo) and
         HealthNavigationHooks primary/fallback/capability seam
      14 RunDailyWatchNowAsync single-flight guard via gated StubDailyWatchRunner
      15 RunDailyWatchNowAsync canonical read-only args, streamed progress, and live post-refresh
         HealthHubCoordinator reload (Sec 6.4)
      16 HealthHubThemeAdapter token validation (light/dark/contrast in uikit-tokens.json, KnownUiKitRoles,
         PqKitGlyphs), distinct non-color badges, and formatters (CANONR-1041)
      17 static W2/W3/W8, zero-hex, zero-network, zero-product-literal, and house-style guards across
         Health Hub UI files with negative self-checks (CANONR-1041)
      18 NightlyMatrixController ordering, expansion, exact failures, copy, ticket/bug-draft/fix/trigger
         actions (CANONR-1041)
      19 DailyWatchFeedController Unreadable Source / Overdue banner, non-misleading empty state, filter
         chips, Snoozed (N) chip hide/unsnooze, 6 alert groups, Action Bridge, and Stuck External Waits
         strip (CANONR-1041)
      20 HealthHubViewController composite header, cross-pane filter sync, and live RunDailyWatchNowAsync
         refresh clearing overdue banner (CANONR-1041)
      21 HealthHubBadgeFormatter Section 7.3 badge math, HealthActionBridgeService.SetHooks live swap,
         and HealthHubPanelModule shell/tear-off/view-mode/W2-W3-W8 static contract (CANONR-1042)
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$srcDir = Join-Path $root 'tools\harness\portfolio\gui\modern\Health'
$script:failed = 0
$script:cases = 0
$clock = [Diagnostics.Stopwatch]::StartNew()

function Assert-Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    $script:cases++
    if ($Ok) {
        "PASS $Name"
    }
    else {
        $suffix = if ($Detail) { " ($Detail)" } else { '' }
        "FAIL $Name$suffix"
        $script:failed++
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) "pqshell-health-hub-$PID"
$null = New-Item -ItemType Directory -Force $scratch

function New-ScratchDir([string]$Name) {
    $p = Join-Path $scratch $Name
    $null = New-Item -ItemType Directory -Force $p
    return $p
}

function Write-Utf8([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not [IO.Directory]::Exists($dir)) {
        $null = [IO.Directory]::CreateDirectory($dir)
    }
    [IO.File]::WriteAllText($Path, $Content, [Text.UTF8Encoding]::new($false))
}

try {
    # ---- 1: sources inventory and pure-.NET compile ----
    $sources = @([IO.Directory]::GetFiles($srcDir, '*.cs') | Sort-Object)
    $expected = 'DailyWatchFeedControl.cs,DailyWatchFeedReader.cs,HealthActionBridgeService.cs,HealthHubCoordinator.cs,HealthHubFilterEngine.cs,HealthHubModels.cs,HealthHubPanelModule.cs,HealthHubThemeAdapter.cs,HealthHubView.cs,HealthNavigationHooks.cs,HealthSnoozeStore.cs,IHealthHubFeed.cs,NightlyMatrixControl.cs,NightlyStateReader.cs'
    $actual = ($sources | ForEach-Object { [IO.Path]::GetFileName($_) } | Sort-Object) -join ','
    Assert-Check '1.1 sources inventory' ($actual -ceq $expected) "expected=$expected actual=$actual"

    $portfolioModelsPath = Join-Path $root 'tools\harness\portfolio\gui\modern\Data\PortfolioModels.cs'
    $checkoutPath = Join-Path $root 'tools\harness\portfolio\gui\modern\Data\PqCheckout.cs'
    $richSurfacePath = Join-Path $root 'tools\harness\portfolio\gui\modern\Surfaces\IRichSurfaceHost.cs'
    $compileDir = Join-Path $scratch 'cs'
    $null = [IO.Directory]::CreateDirectory($compileDir)
    $stagedSources = [Collections.Generic.List[string]]::new()
    $dataServicePath = Join-Path $root 'tools\harness\portfolio\gui\modern\Data\IPortfolioDataService.cs'
    foreach ($sp in (@($portfolioModelsPath, $checkoutPath, $dataServicePath, $richSurfacePath) + $sources)) {
        $dest = Join-Path $compileDir ([IO.Path]::GetFileName($sp))
        Write-Utf8 $dest ("#define PQSHELL_HEALTH_CORE_ONLY`n#nullable enable`n" + [IO.File]::ReadAllText($sp))
        $stagedSources.Add($dest)
    }
    $testHelperPath = Join-Path $compileDir 'HealthActionBridgeTestHelpers.cs'
    Write-Utf8 $testHelperPath @'
#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Health;

namespace PQShell.Modern.Health.Tests
{
    public sealed class StubDailyWatchRunner : IDailyWatchRunner
    {
        private int invocationCount;
        public int InvocationCount => Volatile.Read(ref invocationCount);
        public DailyWatchProcessRequest? LastRequest { get; private set; }
        public TaskCompletionSource<bool>? Gate { get; set; }
        public Action<DailyWatchProcessRequest, Action<DailyWatchRunProgress>?>? OnExecute { get; set; }
        public int ExitCodeToReturn { get; set; }
        public string OutputToReturn { get; set; } = string.Empty;
        public string ErrorToReturn { get; set; } = string.Empty;

        public async Task<DailyWatchProcessResult> RunAsync(
            DailyWatchProcessRequest request,
            Action<DailyWatchRunProgress>? onProgress,
            CancellationToken ct)
        {
            Interlocked.Increment(ref invocationCount);
            LastRequest = request;

            OnExecute?.Invoke(request, onProgress);

            if (Gate != null)
            {
                using (ct.Register(() => Gate.TrySetCanceled(ct)))
                {
                    await Gate.Task.ConfigureAwait(false);
                }
            }

            return new DailyWatchProcessResult
            {
                ExitCode = ExitCodeToReturn,
                Output = OutputToReturn,
                ErrorOutput = ErrorToReturn,
                CommandPreview = "pwsh -NoProfile -File " + request.ScriptPath + " " + string.Join(" ", request.Arguments),
                Cancelled = false,
            };
        }
    }

    public sealed class ProgressCollector : IProgress<DailyWatchRunProgress>
    {
        private readonly object sync = new object();
        private readonly List<DailyWatchRunProgress> items = new List<DailyWatchRunProgress>();

        public void Report(DailyWatchRunProgress value)
        {
            lock (sync)
            {
                items.Add(value);
            }
        }

        public DailyWatchRunProgress[] Snapshot()
        {
            lock (sync)
            {
                return items.ToArray();
            }
        }
    }

    public static class ActionBridgeConcurrencyProbe
    {
        public static object[] RunSingleFlightScenario(string portfolioRoot)
        {
            var gate1 = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            var runner = new StubDailyWatchRunner { Gate = gate1, OutputToReturn = "ok-1" };
            var service = new HealthActionBridgeService(
                coordinator: null,
                hooks: HealthNavigationHooks.Empty,
                dailyWatchRunner: runner,
                dailyWatchScriptPath: Path.Combine(portfolioRoot, "stub-daily-watch.ps1"),
                portfolioRoot: portfolioRoot);

            Task<DailyWatchRefreshResult> firstTask = service.RunDailyWatchNowAsync();
            bool runningDuringFirst = service.IsDailyWatchRunning;

            DailyWatchRefreshResult secondResult = service.RunDailyWatchNowAsync().GetAwaiter().GetResult();
            int countWhileBlocked = runner.InvocationCount;

            gate1.TrySetResult(true);
            DailyWatchRefreshResult firstResult = firstTask.GetAwaiter().GetResult();
            bool runningAfterFirst = service.IsDailyWatchRunning;

            runner.Gate = null;
            runner.OutputToReturn = "ok-3";
            DailyWatchRefreshResult thirdResult = service.RunDailyWatchNowAsync().GetAwaiter().GetResult();

            return new object[]
            {
                runningDuringFirst,
                secondResult.Executed,
                secondResult.AlreadyRunning,
                countWhileBlocked,
                firstResult.Executed,
                firstResult.Success,
                runningAfterFirst,
                thirdResult.Executed,
                thirdResult.Success,
                runner.InvocationCount,
            };
        }
    }
}
'@

    $refs = @(
        'System.Text.Json',
        'System.Text.RegularExpressions',
        'System.Collections',
        'System.Linq',
        'System.Runtime',
        'System.Memory',
        'System.Text.Encoding.Extensions',
        'System.Runtime.Extensions',
        'System.IO.FileSystem',
        'System.ObjectModel',
        'System.Threading',
        'System.Threading.Thread',
        'System.Threading.Tasks',
        'System.Diagnostics.Process',
        'System.ComponentModel.Primitives',
        'Microsoft.Win32.Primitives',
        'netstandard'
    )
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $root
    $compilePaths = @($stagedSources.ToArray()) + @($testHelperPath)
    Add-Type -Path $compilePaths -ReferencedAssemblies ($refs + $atomicSupport.ExtraRefs) -IgnoreWarnings

    $NightlyReaderType = [PQShell.Modern.Health.NightlyStateReader]
    $DailyReaderType = [PQShell.Modern.Health.DailyWatchFeedReader]
    $NightlyState = [PQShell.Modern.Health.NightlyRunState]
    $AlertCategory = [PQShell.Modern.Health.HealthAlertCategory]
    $AlertSeverity = [PQShell.Modern.Health.HealthAlertSeverity]
    $SourceStatus = [PQShell.Modern.Health.UnreadableSourceStatus]
    $SnapshotType = [PQShell.Modern.Health.HealthHubSnapshot]
    $SnoozeStoreType = [PQShell.Modern.Health.HealthSnoozeStore]
    $FilterEngineType = [PQShell.Modern.Health.HealthHubFilterEngine]
    $FilterCriteriaType = [PQShell.Modern.Health.HealthHubFilterCriteria]
    $FilterMode = [PQShell.Modern.Health.HealthHubFilterMode]
    $CoordinatorType = [PQShell.Modern.Health.HealthHubCoordinator]
    $FeedInterface = [PQShell.Modern.Health.IHealthHubFeed]
    $nightlyReader = $NightlyReaderType::new()
    $dailyReader = $DailyReaderType::new()
    $filterEngine = $FilterEngineType::new()
    Assert-Check '1.2 pure-.NET Add-Type compile & instantiate' (
        $null -ne $nightlyReader -and $null -ne $dailyReader -and $null -ne $filterEngine
    )

    # ---- 2: NightlyStateReader reporter rows parity ----
    $now = [DateTimeOffset]::Parse('2026-12-25T12:00:00+01:00', [Globalization.CultureInfo]::InvariantCulture)
    $c2Dir = New-ScratchDir 'case2-rows'
    $c2Nightly = @{
        version = 1
        watch   = @{}
        rows    = @{
            'alpha-green' = @{
                state = 'green'
                at    = $now.AddHours(-4).ToString('o')
            }
            'beta-red' = @{
                state    = 'red'
                at       = $now.AddHours(-6).ToString('o')
                redSince = $now.AddHours(-30).ToString('o')
                ticket   = 'ALPHA-0123'
                failures = @('Suite.A.TestOne', 'Suite.B.TestTwo')
            }
            'gamma-red-stale' = @{
                state    = 'red'
                at       = $now.AddHours(-32).ToString('o')
                redSince = $now.AddHours(-56).ToString('o')
            }
            'delta-stale' = @{
                state = 'green'
                at    = $now.AddHours(-30.0).ToString('o')
            }
            'epsilon-running' = @{
                state = 'started'
                at    = $now.AddHours(-5.9).ToString('o')
            }
            'zeta-stuck' = @{
                state = 'started'
                at    = $now.AddHours(-6.0).ToString('o')
            }
            'eta-oldtree' = @{
                state = 'oldTree'
                at    = $now.AddHours(-31.0).ToString('o')
            }
            'theta-badtime' = @{
                state = 'green'
                at    = 'not-a-timestamp'
            }
            'iota-badstate' = @{
                state = 'mystery'
                at    = $now.AddHours(-1).ToString('o')
            }
        }
    }
    Write-Utf8 (Join-Path $c2Dir 'nightly.json') ($c2Nightly | ConvertTo-Json -Depth 8)
    $snap2 = $nightlyReader.Read($c2Dir, $now)
    $byKey2 = @{}
    foreach ($r in $snap2.Rows) { $byKey2[$r.RepoKey] = $r }

    Assert-Check '2.1 reporter rows count & no file error' (-not $snap2.IsUnreadable -and $snap2.Rows.Count -eq 9)
    Assert-Check '2.2 green row' ($byKey2['alpha-green'].State -eq $NightlyState::Green -and -not $byKey2['alpha-green'].IsStale)
    $beta = $byKey2['beta-red']
    Assert-Check '2.3 red row streak, ticket, exact failures' (
        $beta.State -eq $NightlyState::Red -and
        $beta.IsLastResultRed -and
        -not $beta.IsStale -and
        [Math]::Abs($beta.RedStreak.TotalHours - 30.0) -lt 0.01 -and
        $beta.TicketId -ceq 'ALPHA-0123' -and
        ($beta.Failures -join '|') -ceq 'Suite.A.TestOne|Suite.B.TestTwo' -and
        $beta.StatusSummary.Contains('ALPHA-0123')
    )
    $gamma = $byKey2['gamma-red-stale']
    Assert-Check '2.4 red + stale row with no ticket' (
        $gamma.State -eq $NightlyState::Red -and
        $gamma.IsStale -and
        $gamma.StatusSummary.Contains('no ticket') -and
        $gamma.StatusSummary.Contains('no run since')
    )
    Assert-Check '2.5 stale green row at exactly 30 h' (
        $byKey2['delta-stale'].State -eq $NightlyState::Stale -and
        $byKey2['delta-stale'].IsStale -and
        $byKey2['delta-stale'].StatusSummary.StartsWith('did not run since ')
    )
    Assert-Check '2.6 running (< 6 h) vs stuck-running (>= 6 h)' (
        $byKey2['epsilon-running'].State -eq $NightlyState::Running -and
        $byKey2['zeta-stuck'].State -eq $NightlyState::StuckRunning -and
        $byKey2['zeta-stuck'].StatusSummary.StartsWith('did not finish (started ')
    )
    Assert-Check '2.7 oldTree + stale' (
        $byKey2['eta-oldtree'].State -eq $NightlyState::OldTree -and
        $byKey2['eta-oldtree'].IsStale -and
        $byKey2['eta-oldtree'].StatusSummary.Contains('tested an old tree')
    )
    Assert-Check '2.8 unreadable bad time & unknown state emit warnings' (
        $byKey2['theta-badtime'].State -eq $NightlyState::Unreadable -and
        $byKey2['iota-badstate'].State -eq $NightlyState::Unreadable -and
        $snap2.Warnings.Count -eq 2
    )

    $fixDir = New-ScratchDir 'nightly-fix'
    $fixRepo = Join-Path $fixDir 'repo'
    $plan = Join-Path $fixRepo 'PLAN'
    $null = [IO.Directory]::CreateDirectory($plan)
    $journal = Join-Path $plan 'spec-catalog.jsonl'
    $profile = Join-Path $fixRepo '.sza-profile.json'
    $fixFeed = Join-Path $fixDir 'nightly.json'
    Write-Utf8 $fixFeed (@{rows = @{
        fix = @{state = 'red'; at = $now.AddHours(-36).ToString('o'); ticket = 'APP-10'}
        other = @{state = 'green'; at = $now.ToString('o'); ticket = 'APP-10'}
    }} | ConvertTo-Json -Depth 4)
    $fixPaths = [Collections.Generic.Dictionary[string,string]]::new()
    $fixPaths['fix'] = $fixPaths['other'] = $fixRepo
    $suffix = ' (fix closed, awaiting next night run)'
    foreach ($case in @('missing', 'Draft', 'Implemented', 'Verified', 'corrupt', 'custom-journal', 'bad-profile')) {
        if ($case -eq 'Verified') {
            Write-Utf8 $profile '{"paths":{"specsDir":"custom"}}'
            $null = [IO.Directory]::CreateDirectory((Join-Path $fixRepo 'custom'))
            $journal = Join-Path $fixRepo 'custom/spec-catalog.jsonl'
        }
        if ($case -eq 'corrupt') {
            Write-Utf8 $profile '{"paths":{"specsDir":"custom","journal":"other.jsonl"}}'
            $journal = Join-Path $fixRepo 'other.jsonl'
            Write-Utf8 $journal '{bad'
        } elseif ($case -eq 'bad-profile') {
            Write-Utf8 $profile '{bad'
        } elseif ($case -ne 'missing') {
            $status = if ($case -eq 'custom-journal') { 'Verified' } else { $case }
            Write-Utf8 $journal ('{"id":"APP-100","status":"Verified"}' + "`n{APP-10`n" +
                (@{id='APP-10';status=$status} | ConvertTo-Json -Compress))
        }
        $fixSnap = $nightlyReader.ReadFromFiles($fixFeed, $fixPaths, $now)
        $redFix = $fixSnap.Rows | Where-Object RepoKey -eq 'fix'
        $otherFix = $fixSnap.Rows | Where-Object RepoKey -eq 'other'
        $closed = $case -in 'Implemented','Verified','custom-journal'
        Assert-Check "2.9 red fix lookup $case" (
            $redFix.State -eq $NightlyState::Red -and $redFix.IsLastResultRed -and $redFix.IsStale -and
            $redFix.StatusSummary.Contains('no run since') -and $redFix.IsAwaitingNextNightRun -eq $closed -and
            $redFix.StatusSummary.EndsWith($suffix) -eq $closed -and -not $otherFix.IsAwaitingNextNightRun -and
            $otherFix.State -eq $NightlyState::Green
        )
        if ($closed) { $closedRow = $redFix }
    }

    # ---- 3: NightlyStateReader watch fallback, union, corrupt file, shared read ----
    $c3Dir = New-ScratchDir 'case3-watch'
    $reposBase = New-ScratchDir 'case3-repos'
    $repoNames = @('w-override', 'w-never', 'w-green', 'w-red-ok', 'w-red-exit', 'w-red-verdict', 'w-red-status', 'w-stale-red', 'w-stale-green', 'w-oldtree', 'w-corrupt', 'w-notime')
    $repoList = @()
    foreach ($rn in $repoNames) {
        $rp = Join-Path $reposBase $rn
        $null = New-Item -ItemType Directory -Force $rp
        $repoList += @{ key = $rn; path = $rp }
    }
    Write-Utf8 (Join-Path $c3Dir 'repos.json') (@{ schemaVersion = '1.0'; repos = $repoList } | ConvertTo-Json -Depth 5)

    # w-override has a failing watch file, but reporter row green takes precedence.
    Write-Utf8 (Join-Path $reposBase 'w-override\out\last.json') (@{ ok = $false; finishedUtc = $now.AddHours(-1).ToString('o') } | ConvertTo-Json)
    Write-Utf8 (Join-Path $reposBase 'w-green\out\last.json') (@{ ok = $true; exitCode = 0; finishedAtUtc = $now.AddHours(-2).ToString('o') } | ConvertTo-Json)
    Write-Utf8 (Join-Path $reposBase 'w-red-ok\out\last.json') (@{ ok = $false; finishedAt = $now.AddHours(-3).ToString('o'); failures = @('WatchFail.A'); ticket = 'BETA-0001' } | ConvertTo-Json)
    Write-Utf8 (Join-Path $reposBase 'w-red-exit\out\last.json') (@{ exitCode = 2; utc = $now.AddHours(-3).ToString('o') } | ConvertTo-Json)
    Write-Utf8 (Join-Path $reposBase 'w-red-verdict\out\last.json') (@{ verdict = 'FAIL'; at = $now.AddHours(-3).ToString('o') } | ConvertTo-Json)
    Write-Utf8 (Join-Path $reposBase 'w-red-status\out\last.json') (@{ status = 'findings'; checkedAt = $now.AddHours(-3).ToString('o') } | ConvertTo-Json)
    Write-Utf8 (Join-Path $reposBase 'w-stale-red\out\last.json') (@{ ok = $false; date = $now.AddHours(-31).ToString('o') } | ConvertTo-Json)
    Write-Utf8 (Join-Path $reposBase 'w-stale-green\out\last.json') (@{ ok = $true; date = $now.AddHours(-31).ToString('o') } | ConvertTo-Json)
    Write-Utf8 (Join-Path $reposBase 'w-oldtree\out\last.json') (@{ ok = $true; isolationMode = 'git-clone'; finishedUtc = $now.AddHours(-2).ToString('o') } | ConvertTo-Json)
    Write-Utf8 (Join-Path $reposBase 'w-corrupt\out\last.json') '{broken-json'
    Write-Utf8 (Join-Path $reposBase 'w-notime\out\last.json') (@{ ok = $true } | ConvertTo-Json)

    $c3Nightly = @{
        version = 1
        rows    = @{ 'w-override' = @{ state = 'green'; at = $now.AddHours(-1).ToString('o') } }
        watch   = @{
            'w-override'     = 'out/last.json'
            'w-never'        = 'out/missing.json'
            'w-green'        = 'out/last.json'
            'w-red-ok'       = 'out/last.json'
            'w-red-exit'     = 'out/last.json'
            'w-red-verdict'  = 'out/last.json'
            'w-red-status'   = 'out/last.json'
            'w-stale-red'    = 'out/last.json'
            'w-stale-green'  = 'out/last.json'
            'w-oldtree'      = 'out/last.json'
            'w-corrupt'      = 'out/last.json'
            'w-notime'       = 'out/last.json'
            'w-unregistered' = 'out/last.json'
        }
    }
    $c3NightlyPath = Join-Path $c3Dir 'nightly.json'
    Write-Utf8 $c3NightlyPath ($c3Nightly | ConvertTo-Json -Depth 6)

    # Hold nightly.json and one watch file open with FileShare.ReadWrite to prove non-locking reads.
    $fsLock1 = [IO.FileStream]::new($c3NightlyPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite)
    $fsLock2 = [IO.FileStream]::new((Join-Path $reposBase 'w-red-ok\out\last.json'), [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite)
    try {
        $snap3 = $nightlyReader.Read($c3Dir, $now)
    }
    finally {
        $fsLock2.Dispose()
        $fsLock1.Dispose()
    }
    $byKey3 = @{}
    foreach ($r in $snap3.Rows) { $byKey3[$r.RepoKey] = $r }

    Assert-Check '3.1 rows precedence over watch & non-locking read' ($byKey3['w-override'].State -eq $NightlyState::Green -and $byKey3['w-override'].IsFromReporterRow)
    Assert-Check '3.2 never ran & green watch' ($byKey3['w-never'].State -eq $NightlyState::NeverRan -and $byKey3['w-green'].State -eq $NightlyState::Green)
    Assert-Check '3.3 all 4 red detectors (ok, exitCode, verdict, status)' (
        $byKey3['w-red-ok'].State -eq $NightlyState::Red -and
        $byKey3['w-red-ok'].TicketId -ceq 'BETA-0001' -and
        ($byKey3['w-red-ok'].Failures -join ',') -ceq 'WatchFail.A' -and
        $byKey3['w-red-exit'].State -eq $NightlyState::Red -and
        $byKey3['w-red-verdict'].State -eq $NightlyState::Red -and
        $byKey3['w-red-status'].State -eq $NightlyState::Red
    )
    Assert-Check '3.4 stale watch preserves last red/green' (
        $byKey3['w-stale-red'].State -eq $NightlyState::Stale -and
        $byKey3['w-stale-red'].IsLastResultRed -and
        $byKey3['w-stale-red'].StatusSummary.Contains('(last: red)') -and
        $byKey3['w-stale-green'].State -eq $NightlyState::Stale -and
        -not $byKey3['w-stale-green'].IsLastResultRed -and
        $byKey3['w-stale-green'].StatusSummary.Contains('(last: green)')
    )
    Assert-Check '3.5 oldTree git-clone & unreadable watch cases' (
        $byKey3['w-oldtree'].State -eq $NightlyState::OldTree -and
        $byKey3['w-corrupt'].State -eq $NightlyState::Unreadable -and
        $byKey3['w-notime'].State -eq $NightlyState::Unreadable -and
        $byKey3['w-unregistered'].State -eq $NightlyState::Unreadable -and
        $snap3.Warnings.Count -eq 3
    )

    $c3BadDir = New-ScratchDir 'case3-corrupt-nightly'
    Write-Utf8 (Join-Path $c3BadDir 'nightly.json') '{not-valid-json'
    $snap3Bad = $nightlyReader.Read($c3BadDir, $now)
    Assert-Check '3.6 corrupt nightly.json surfaces Unreadable warning' (
        $snap3Bad.FileExists -and
        $snap3Bad.IsUnreadable -and
        $snap3Bad.Warnings.Count -eq 1 -and
        $snap3Bad.Warnings[0].Status -eq $SourceStatus::Unreadable
    )

    # ---- 4: DailyWatchFeedReader 6-category parsing & outreach noise filtering ----
    $c4Dir = New-ScratchDir 'case4-daily'
    $c4Report = Join-Path $c4Dir 'daily-watch-report.md'
    $reportMd = @'
# Daily watch

**2026-12-25 09:00:** 1 to publish, 2 stuck, 3 to answer, 1 with crashes, 1 in review; not everything was read, see Not read

## Ready to publish - needs your button

- **NEW** **AlphaApp is approved by Google Play** - Ready to publish (since 2026-12-25) [open](https://play.google.com/console/u/0/developers/1/app/2/publishing)

## Stuck - needs a decision or a fix

- **beta-tool on winget** - waits for the store for 12 days: 26.1213.0104 is submitted (since 2026-12-13) [open](https://github.com/microsoft/winget-pkgs/pull/100)
  - ticket beta-tool:BETA-0042 BlockExternal - waiting on PR
- **AlphaApp: policy issue** - rejected 2026-12-20; no newer version is in review (since 2026-12-20) [open](https://play.google.com/console/u/0/developers/1/app/2/policy-center)

## Waiting for an answer

- **GammaApp review by Jane Doe** - 2 stars on Google Play: 'Crash on startup' (since 2026-12-24) [open](https://play.google.com/console/u/0/developers/1/app/3/user-feedback/reviews)
- **DeltaTool topic forum:42** - User asked about offline mode (since 2026-12-23) [open](https://example.org/topic/42)
  - draft, not checked against the product: Offline mode is supported in settings.

## Crashes and hangs

- **EpsilonApp on Microsoft Store** - crashes 4, hangs 2 in the last 30 days (since 2026-12-13)

## In review - nothing to do

- **ZetaApp on Google Play** - 1.2.3 is submitted (since 2026-12-24)

## Changed since the last run

- alpha-app on play: APPROVED_NOT_PUBLISHED

## Already public, release ledger behind

- zeta-app msstore 1.2.0: Partner Center says live, ledger says submitted

## Not read

- gamma-ext (chrome:abc123): Chrome Web Store page error: sign-in required (last read 2026-12-24 08:15)

## Look there yourself

- Example forum limits: [r/example](https://example.org/r/example)
'@
    Write-Utf8 $c4Report $reportMd

    $c4Run = @{
        schema     = 1
        date       = '2026-12-25'
        startedAt  = '2026-12-25T09:00:00+01:00'
        finishedAt = '2026-12-25T09:10:00+01:00'
        exitCode   = 1
        attempts   = 1
        reportPath = $c4Report
        parts      = @{
            play    = @{ status = 'ok'; reason = '' }
            forums  = @{ status = 'partial'; reason = 'timeout on page 2' }
            mail    = @{ status = 'not-run'; reason = 'disabled' }
        }
        open = @(
            @{ key = 'alpha-app|AlphaApp is approved by Google Play'; section = 'publish'; firstSeen = '2026-12-25'; new = $true }
            @{ key = 'beta-tool|beta-tool on winget'; section = 'stuck'; firstSeen = '2026-12-13'; new = $false }
            @{ key = 'alpha-app|AlphaApp: policy issue'; section = 'stuck'; firstSeen = '2026-12-20'; new = $false }
            @{ key = 'gamma-app|GammaApp review by Jane Doe'; section = 'answer'; firstSeen = '2026-12-24'; new = $false }
            @{ key = 'delta-tool|DeltaTool topic forum:42'; section = 'answer'; firstSeen = '2026-12-23'; new = $false }
            @{ key = 'epsilon-app|EpsilonApp on Microsoft Store'; section = 'crash'; firstSeen = '2026-12-13'; new = $false }
            @{ key = 'zeta-app|ZetaApp on Google Play'; section = 'review'; firstSeen = '2026-12-24'; new = $false }
        )
        forumOpen = @()
        changes   = @('alpha-app on play: APPROVED_NOT_PUBLISHED')
    }
    Write-Utf8 (Join-Path $c4Dir 'daily-watch-run.json') ($c4Run | ConvertTo-Json -Depth 10)

    $c4State = @{
        checkedAt   = '2026-12-25T09:00:00+01:00'
        checkedDate = '2026-12-25'
        alerts      = @(
            @{ source = 'store'; severity = 'high'; kind = 'crash-or-anr'; message = 'epsilon-app (msstore:9TEST1234): 4 error issue(s)' }
        )
    }
    Write-Utf8 (Join-Path $c4Dir 'daily-watch-state.json') ($c4State | ConvertTo-Json -Depth 8)

    $c4Outreach = @{
        schema  = '1'
        records = @(
            @{
                schema         = '1'
                kind           = 'review'
                sourceId       = @{ platform = 'play'; kind = 'review'; externalId = 'play:com.example.healthy' }
                product        = 'healthy-app'
                state          = 'discovered'
                observedAt     = '2026-12-25T08:00:00Z'
                unrepliedCount = 0
            }
            @{
                schema     = '1'
                kind       = 'forum-thread'
                sourceId   = @{ platform = 'forum-ruboard'; kind = 'forum-thread'; externalId = 'ruboard:5:999' }
                product    = 'eta-web'
                state      = 'discovered'
                observedAt = '2026-11-20T08:00:00Z'
                title      = 'EtaWeb release thread'
                url        = 'https://example.org/thread/999'
                dueOn      = '2026-12-20'
                note       = 'thread update due since 2026-12-20'
            }
            @{
                schema     = '1'
                kind       = 'review'
                sourceId   = @{ platform = 'chrome'; kind = 'review'; externalId = 'chrome:abc123' }
                product    = 'gamma-ext'
                state      = 'unavailable'
                observedAt = '2026-12-25T08:00:00Z'
                note       = 'store page unavailable'
            }
            @{
                schema     = '1'
                kind       = 'forum-thread'
                sourceId   = @{ platform = 'forum-reddit'; kind = 'forum-thread'; externalId = 'reddit:example:1' }
                product    = 'eta-web'
                state      = 'access-restricted'
                observedAt = '2026-12-25T08:00:00Z'
                note       = 'automated access denied'
            }
        )
        sourceStatus = @{
            'chrome|review|chrome:abc123' = @{
                lastObservedAt           = '2026-12-25T08:00:00Z'
                lastState                = 'unavailable'
                lastSuccessfulObservedAt = '2026-12-22T08:00:00Z'
            }
        }
    }
    Write-Utf8 (Join-Path $c4Dir 'outreach-registry.json') ($c4Outreach | ConvertTo-Json -Depth 10)

    $snap4 = $dailyReader.Read($c4Dir, $now)
    Assert-Check '4.1 AlertsByCategory contains all 6 enum keys' ($snap4.AlertsByCategory.Count -eq 6)
    Assert-Check '4.2 all 6 alert groups populated & zero healthy outreach noise' (
        $snap4.AlertsByCategory[$AlertCategory::ReadyToPublish].Count -eq 1 -and
        $snap4.AlertsByCategory[$AlertCategory::StuckReviews].Count -eq 3 -and
        $snap4.AlertsByCategory[$AlertCategory::StoreCrashesAnrs].Count -eq 1 -and
        $snap4.AlertsByCategory[$AlertCategory::UnrepliedUserReviews].Count -eq 1 -and
        $snap4.AlertsByCategory[$AlertCategory::ForumsDueForUpdate].Count -eq 1 -and
        $snap4.AlertsByCategory[$AlertCategory::CommunityMentions].Count -eq 1 -and
        $snap4.Alerts.Count -eq 8
    ) "total=$($snap4.Alerts.Count)"

    $pubCard = $snap4.AlertsByCategory[$AlertCategory::ReadyToPublish][0]
    $wingetCard = @($snap4.AlertsByCategory[$AlertCategory::StuckReviews] | Where-Object { $_.RepoKey -ceq 'beta-tool' })[0]
    $policyCard = @($snap4.AlertsByCategory[$AlertCategory::StuckReviews] | Where-Object { $_.RepoKey -ceq 'alpha-app' })[0]
    $reviewInfoCard = @($snap4.AlertsByCategory[$AlertCategory::StuckReviews] | Where-Object { $_.RepoKey -ceq 'zeta-app' })[0]
    $userReviewCard = $snap4.AlertsByCategory[$AlertCategory::UnrepliedUserReviews][0]
    $mentionCard = $snap4.AlertsByCategory[$AlertCategory::CommunityMentions][0]
    $dueCard = $snap4.AlertsByCategory[$AlertCategory::ForumsDueForUpdate][0]

    Assert-Check '4.3 linked ticket, draft, URL, channel, severity, primary-badge flag' (
        $pubCard.IsNewToday -and $pubCard.ProductChannel -ceq 'Google Play' -and -not $pubCard.IsActionableForPrimaryBadge -and
        $wingetCard.LinkedTickets.Count -eq 1 -and $wingetCard.LinkedTickets[0].Pair -ceq 'beta-tool:BETA-0042' -and
        $wingetCard.ProductChannel -ceq 'winget' -and $wingetCard.Severity -eq $AlertSeverity::Warning -and
        $policyCard.Severity -eq $AlertSeverity::Critical -and
        $reviewInfoCard.Severity -eq $AlertSeverity::Info -and
        $userReviewCard.Severity -eq $AlertSeverity::Critical -and $userReviewCard.IsActionableForPrimaryBadge -and
        $mentionCard.ReplyDraft -ceq 'Offline mode is supported in settings.' -and $mentionCard.SourceUrl -ceq 'https://example.org/topic/42' -and
        $dueCard.DedupKey -ceq 'forum-ruboard|forum-thread|ruboard:5:999'
    )
    Assert-Check '4.4 LedgerBehind, RecentChanges, Limits populated' (
        $snap4.LedgerBehind.Count -eq 1 -and
        $snap4.RecentChanges.Count -eq 1 -and
        $snap4.Limits.Count -eq 1
    )

    # ---- 5: deduplication stability & firstSeen age across repeated morning runs ----
    $c5Dir = New-ScratchDir 'case5-dedup'
    $day1 = [DateTimeOffset]::Parse('2026-12-20T09:30:00+01:00', [Globalization.CultureInfo]::InvariantCulture)
    $day5 = [DateTimeOffset]::Parse('2026-12-24T09:30:00+01:00', [Globalization.CultureInfo]::InvariantCulture)

    $runDay1 = @{
        schema     = 1
        date       = '2026-12-20'
        startedAt  = '2026-12-20T09:00:00+01:00'
        finishedAt = '2026-12-20T09:10:00+01:00'
        open       = @(
            @{ key = 'epsilon-app|EpsilonApp on Microsoft Store'; section = 'crash'; firstSeen = '2026-12-20'; new = $true }
        )
    }
    $stateDay1 = @{
        checkedAt   = '2026-12-20T09:00:00+01:00'
        checkedDate = '2026-12-20'
        alerts      = @(
            @{ source = 'store'; severity = 'high'; kind = 'crash-or-anr'; message = 'epsilon-app (msstore:9XYZ): 2 error issue(s)' }
        )
    }
    Write-Utf8 (Join-Path $c5Dir 'daily-watch-run.json') ($runDay1 | ConvertTo-Json -Depth 8)
    Write-Utf8 (Join-Path $c5Dir 'daily-watch-state.json') ($stateDay1 | ConvertTo-Json -Depth 8)

    $snap5a = $dailyReader.Read($c5Dir, $day1)
    $snap5b = $dailyReader.Read($c5Dir, $day1.AddHours(2))
    $key1 = $snap5a.Alerts[0].DedupKey
    Assert-Check '5.1 day 1 run & repeat run stay deduplicated and NEW' (
        $snap5a.Alerts.Count -eq 1 -and $snap5a.Alerts[0].IsNewToday -and $snap5a.Alerts[0].AgeDays -eq 0 -and
        $snap5b.Alerts.Count -eq 1 -and $snap5b.Alerts[0].DedupKey -ceq $key1 -and $snap5b.Alerts[0].IsNewToday
    )

    # Stale yesterday record still carrying new=true must NOT appear as NEW today.
    $snap5StaleNew = $dailyReader.Read($c5Dir, $day1.AddDays(1))
    Assert-Check '5.2 stale new=true flag does not flip back to NEW next day' (
        $snap5StaleNew.Alerts.Count -eq 1 -and
        -not $snap5StaleNew.Alerts[0].IsNewToday -and
        $snap5StaleNew.Alerts[0].AgeDays -eq 1
    )

    # Day 5 morning run keeps same DedupKey, AgeDays=4, IsNewToday=false.
    $runDay5 = @{
        schema     = 1
        date       = '2026-12-24'
        startedAt  = '2026-12-24T09:00:00+01:00'
        finishedAt = '2026-12-24T09:10:00+01:00'
        open       = @(
            @{ key = 'epsilon-app|EpsilonApp on Microsoft Store'; section = 'crash'; firstSeen = '2026-12-20'; new = $false }
        )
    }
    Write-Utf8 (Join-Path $c5Dir 'daily-watch-run.json') ($runDay5 | ConvertTo-Json -Depth 8)
    $snap5c = $dailyReader.Read($c5Dir, $day5)
    Assert-Check '5.3 day 5 preserves DedupKey, computes AgeDays=4, IsNewToday=false' (
        $snap5c.Alerts.Count -eq 1 -and
        $snap5c.Alerts[0].DedupKey -ceq $key1 -and
        $snap5c.Alerts[0].AgeDays -eq 4 -and
        -not $snap5c.Alerts[0].IsNewToday
    )

    # ---- 6: 26 h overdue detection, unreadable gaps, non-locking reads, Combine ----
    $c6Dir = New-ScratchDir 'case6-overdue'
    $runTime = [DateTimeOffset]::Parse('2026-12-24T10:00:00+01:00', [Globalization.CultureInfo]::InvariantCulture)
    Write-Utf8 (Join-Path $c6Dir 'daily-watch-run.json') (@{
        schema     = 1
        date       = '2026-12-24'
        finishedAt = $runTime.ToString('o')
        parts      = @{ play = @{ status = 'ok'; reason = '' } }
        open       = @()
    } | ConvertTo-Json -Depth 6)

    $fresh259 = $dailyReader.Read($c6Dir, $runTime.AddHours(25.9))
    $overdue260 = $dailyReader.Read($c6Dir, $runTime.AddHours(26.0))
    $overdue305 = $dailyReader.Read($c6Dir, $runTime.AddHours(30.5))
    Assert-Check '6.1 overdue threshold exact at 26.0 h (25.9 ok, 26.0 & 30.5 overdue)' (
        -not $fresh259.Freshness.IsOverdue -and
        $overdue260.Freshness.IsOverdue -and $overdue260.Freshness.WholeHoursSinceFinished -eq 26 -and
        $overdue305.Freshness.IsOverdue -and $overdue305.Freshness.WholeHoursSinceFinished -eq 30 -and
        @($overdue305.UnreadableSources | Where-Object { $_.Status -eq $SourceStatus::Overdue }).Count -eq 1
    )

    $c6Missing = New-ScratchDir 'case6-missing'
    $snapMissing = $dailyReader.Read($c6Missing, $now)
    Assert-Check '6.2 missing run record emits Missing warning' (
        $snapMissing.Freshness.IsMissingRecord -and
        @($snapMissing.UnreadableSources | Where-Object { $_.Status -eq $SourceStatus::Missing }).Count -eq 1
    )

    # Verify case 4 extracted parts non-ok friendly names, Not read stamp, and outreach gaps with lastSuccessfulObservedAt.
    $forumPartGap = @($snap4.UnreadableSources | Where-Object { $_.SourceKey -ceq 'part:forums' })
    $mailPartGap = @($snap4.UnreadableSources | Where-Object { $_.SourceKey -ceq 'part:mail' })
    $notReadGap = @($snap4.UnreadableSources | Where-Object { $_.SourceKey -like 'not-read:*' })
    $chromeOutreach = @($snap4.UnreadableSources | Where-Object { $_.SourceKey -ceq 'outreach:chrome|review|chrome:abc123' })
    $redditOutreach = @($snap4.UnreadableSources | Where-Object { $_.SourceKey -ceq 'outreach:forum-reddit|forum-thread|reddit:example:1' })
    Assert-Check '6.3 parts, Not read, and outreach unavailable/access-restricted extracted' (
        $forumPartGap.Count -eq 1 -and $forumPartGap[0].SourceName -ceq 'forums' -and $forumPartGap[0].Status -eq $SourceStatus::Partial -and
        $mailPartGap.Count -eq 1 -and $mailPartGap[0].SourceName -ceq 'Reddit letters' -and $mailPartGap[0].Status -eq $SourceStatus::NotRun -and
        $notReadGap.Count -eq 1 -and $notReadGap[0].Status -eq $SourceStatus::AccessRestricted -and $null -ne $notReadGap[0].LastReadAt -and
        $chromeOutreach.Count -eq 1 -and $chromeOutreach[0].Status -eq $SourceStatus::Unavailable -and $chromeOutreach[0].LastReadAt.UtcDateTime.Day -eq 22 -and
        $redditOutreach.Count -eq 1 -and $redditOutreach[0].Status -eq $SourceStatus::AccessRestricted
    )

    # Non-locking shared read on daily-watch-run.json and outreach-registry.json.
    $fsRun = [IO.FileStream]::new((Join-Path $c4Dir 'daily-watch-run.json'), [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite)
    $fsOut = [IO.FileStream]::new((Join-Path $c4Dir 'outreach-registry.json'), [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite)
    try {
        $snap4Shared = $dailyReader.Read($c4Dir, $now)
    }
    finally {
        $fsOut.Dispose()
        $fsRun.Dispose()
    }
    Assert-Check '6.4 non-locking shared read on daily-watch & outreach files' ($snap4Shared.Alerts.Count -eq 8)

    $combined = $SnapshotType::Combine($c4Dir, $snap3Bad, $snap4, $now)
    Assert-Check '6.5 HealthHubSnapshot.Combine merges nightly + daily warnings' (
        $combined.HasUnreadableSources -and
        $combined.UnreadableSources.Count -eq ($snap4.UnreadableSources.Count + $snap3Bad.Warnings.Count)
    )

    # ---- 7: static security/purity/house-style guards with negative self-checks ----
    function Test-HealthSourceForbidden([string]$Text, [bool]$AllowStoreWrites = $false, [bool]$AllowProcess = $false, [bool]$AllowWpf = $false) {
        $rules = [ordered]@{
            'network'  = '\b(HttpClient|WebClient|WebRequest|TcpListener|TcpClient|UdpClient|Socket|HttpListener|NetworkStream|SslStream)\b'
            'product'  = '(?i)\b(FastMediaSorter|CyrFlip|serzhyale|FMS_)\b'
            'ellipsis' = '\.\.\.'
        }
        if (-not $AllowWpf) {
            $rules['wpf'] = '\bSystem\.Windows\b|\bPresentationFramework\b'
        }
        if (-not $AllowProcess) {
            $rules['process'] = '\bSystem\.Diagnostics\.Process\b|\bProcess\.Start\b'
        }
        if (-not $AllowStoreWrites) {
            $rules['writes'] = '\bFile\.(Write|Append|Delete|Move|Copy)\w*|\bFileAccess\.(Write|ReadWrite)\b|\bDirectory\.(CreateDirectory|Delete|Move)\w*'
        }
        $hits = [Collections.Generic.List[string]]::new()
        foreach ($rule in $rules.GetEnumerator()) {
            if ([regex]::IsMatch($Text, $rule.Value)) { $hits.Add($rule.Key) }
        }
        return @($hits)
    }

    $splitUiFileNames = @('NightlyMatrixControl.cs', 'DailyWatchFeedControl.cs', 'HealthHubView.cs', 'HealthHubPanelModule.cs')
    $guardViolations = [Collections.Generic.List[string]]::new()
    foreach ($file in $sources) {
        $fileName = [IO.Path]::GetFileName($file)
        $allowWrites = ($fileName -ceq 'HealthSnoozeStore.cs')
        $allowProcess = ($fileName -ceq 'HealthNavigationHooks.cs' -or $fileName -ceq 'HealthActionBridgeService.cs')
        $allowWpf = ($splitUiFileNames -contains $fileName)
        $text = [IO.File]::ReadAllText($file)
        $bad = @(Test-HealthSourceForbidden $text -AllowStoreWrites:$allowWrites -AllowProcess:$allowProcess -AllowWpf:$allowWpf)
        if ($bad.Count -gt 0) {
            $guardViolations.Add("${fileName}: $($bad -join ',')")
        }
    }
    $negHit = @(Test-HealthSourceForbidden 'var h = new HttpClient(); Process.Start("x"); File.WriteAllText("a","b"); var s = "wait..."; // FastMediaSorter System.Windows')
    Assert-Check '7.1 static guard clean on Health/*.cs (read-only except HealthSnoozeStore, process only in bridge/hooks, WPF only in split UI files)' ($guardViolations.Count -eq 0) ($guardViolations -join '; ')
    Assert-Check '7.2 static guard negative self-check catches all 6 classes' ($negHit.Count -eq 6) ($negHit -join ',')

    $snoozeSrc = [IO.File]::ReadAllText((Join-Path $srcDir 'HealthSnoozeStore.cs'))
    $snoozeStoreMembers = @($SnoozeStoreType.GetMethods([Reflection.BindingFlags]'Public,Instance,Static,DeclaredOnly') | ForEach-Object { $_.Name })
    $hasPermanentApi = @($snoozeStoreMembers | Where-Object { $_ -match '(?i)(forever|permanent|mute|silence|disable)' }).Count -gt 0
    Assert-Check '7.3 HealthSnoozeStore atomic replace & no permanent-mute API or canonical write targets' (
        $snoozeSrc.Contains('using Sza.AtomicFile;') -and
        $snoozeSrc.Contains('AtomicFile.WriteAllBytes(StorePath, Utf8NoBom.GetBytes(json));') -and
        $snoozeSrc.Contains('MaxSnoozeDurationHours') -and
        -not $hasPermanentApi -and
        -not [regex]::IsMatch($snoozeSrc, '(?i)nightly\.json|daily-watch-|outreach-registry\.json')
    )

    $hooksSrc = [IO.File]::ReadAllText((Join-Path $srcDir 'HealthNavigationHooks.cs'))
    $bridgeSrc = [IO.File]::ReadAllText((Join-Path $srcDir 'HealthActionBridgeService.cs'))
    $validateIdx = $hooksSrc.IndexOf('HealthSourceUrlValidator.Validate(rawUrl)', [StringComparison]::Ordinal)
    $startIdx = $hooksSrc.IndexOf('Process.Start(startInfo)', [StringComparison]::Ordinal)
    Assert-Check '7.4 Action Bridge security invariants (URL allowlist before Process.Start, -NoProfile -File, single-flight, draft-only guardrail)' (
        $validateIdx -ge 0 -and $startIdx -gt $validateIdx -and
        $hooksSrc.Contains('Uri.UriSchemeHttp') -and
        $hooksSrc.Contains('Uri.UriSchemeHttps') -and
        $bridgeSrc.Contains('"-NoProfile"') -and
        $bridgeSrc.Contains('"-File"') -and
        $bridgeSrc.Contains('UseShellExecute = false') -and
        $bridgeSrc.Contains('Interlocked.CompareExchange(ref dailyWatchInFlight, 1, 0)') -and
        $bridgeSrc.Contains('HARD GUARDRAIL (DRAFT ONLY)')
    )

    # ---- 8: HealthSnoozeStore midnight expiry, unsnooze, prune, corruption, zero canonical mutation ----
    $c8Dir = New-ScratchDir 'case8-snooze'
    $c8NightlyPath = Join-Path $c8Dir 'nightly.json'
    $c8RunPath = Join-Path $c8Dir 'daily-watch-run.json'
    $c8StatePath = Join-Path $c8Dir 'daily-watch-state.json'
    $c8ReportPath = Join-Path $c8Dir 'daily-watch-report.md'
    $c8OutreachPath = Join-Path $c8Dir 'outreach-registry.json'
    Write-Utf8 $c8NightlyPath '{"version":1,"rows":{},"watch":{}}'
    Write-Utf8 $c8RunPath '{"schema":1,"date":"2026-12-25","open":[]}'
    Write-Utf8 $c8StatePath '{"checkedDate":"2026-12-25","alerts":[]}'
    Write-Utf8 $c8ReportPath "# Daily watch`n"
    Write-Utf8 $c8OutreachPath '{"schema":"1","records":[]}'
    $canonicalPaths = @($c8NightlyPath, $c8RunPath, $c8StatePath, $c8ReportPath, $c8OutreachPath)
    $hashesBefore = @{}
    foreach ($cp in $canonicalPaths) {
        $hashesBefore[$cp] = (Get-FileHash -LiteralPath $cp -Algorithm SHA256).Hash
    }

    $tMorning = [DateTimeOffset]::Parse('2026-12-25T10:15:00+01:00', [Globalization.CultureInfo]::InvariantCulture)
    $tBeforeMidnight = [DateTimeOffset]::Parse('2026-12-25T23:59:59+01:00', [Globalization.CultureInfo]::InvariantCulture)
    $tMidnight = [DateTimeOffset]::Parse('2026-12-26T00:00:00+01:00', [Globalization.CultureInfo]::InvariantCulture)

    $snoozeStore = $SnoozeStoreType::new($c8Dir)
    $stEmpty = $snoozeStore.Load($tMorning)
    Assert-Check '8.1 missing snooze store returns empty state without creating file' (
        $stEmpty.Entries.Count -eq 0 -and -not [IO.File]::Exists($snoozeStore.StorePath)
    )

    $stSnoozed = $snoozeStore.SnoozeUntilTomorrow('app-a|crash alert', $tMorning)
    $null = $snoozeStore.SnoozeUntilTomorrow('app-b|resolved alert', $tMorning)
    $leftoverTmps = @([IO.Directory]::GetFiles($c8Dir, '*.tmp'))
    $expectedMidnight = [DateTimeOffset]::Parse('2026-12-26T00:00:00+01:00', [Globalization.CultureInfo]::InvariantCulture)
    Assert-Check '8.2 midnight expiry boundary (23:59:59 active, 00:00:00 expired, no .tmp leftover)' (
        $stSnoozed.Entries['app-a|crash alert'].ExpiresAtLocal -eq $expectedMidnight -and
        $snoozeStore.Load($tBeforeMidnight).IsSnoozed('app-a|crash alert', $tBeforeMidnight) -and
        -not $snoozeStore.Load($tMidnight).IsSnoozed('app-a|crash alert', $tMidnight) -and
        $leftoverTmps.Count -eq 0
    )

    $stPruned = $snoozeStore.PruneExpiredAndResolved([string[]]@('app-a|crash alert'), $tMorning.AddHours(1))
    $mtimeAfterPrune = [IO.File]::GetLastWriteTimeUtc($snoozeStore.StorePath).Ticks
    $null = $snoozeStore.PruneExpiredAndResolved([string[]]@('app-a|crash alert'), $tMorning.AddHours(2))
    $mtimeAfterNoOp = [IO.File]::GetLastWriteTimeUtc($snoozeStore.StorePath).Ticks
    Assert-Check '8.3 prune removes resolved key and no-op prune preserves mtime' (
        $stPruned.Entries.Count -eq 1 -and
        $stPruned.IsSnoozed('app-a|crash alert', $tMorning.AddHours(1)) -and
        -not $stPruned.IsSnoozed('app-b|resolved alert', $tMorning.AddHours(1)) -and
        $mtimeAfterPrune -eq $mtimeAfterNoOp
    )

    $stUnsnoozed = $snoozeStore.Unsnooze('app-a|crash alert', $tMorning.AddHours(2))
    Assert-Check '8.4 unsnooze removes key cleanly' (
        $stUnsnoozed.Entries.Count -eq 0 -and
        -not $snoozeStore.Load($tMorning.AddHours(2)).IsSnoozed('app-a|crash alert', $tMorning.AddHours(2))
    )

    # Corrupt file recovery without throwing, and tampered permanent/far-future expiry rejection.
    Write-Utf8 $snoozeStore.StorePath '{corrupt-json'
    $stCorrupt = $snoozeStore.Load($tMorning)
    Write-Utf8 $snoozeStore.StorePath (@{
        schemaVersion  = 1
        updatedAtLocal = $tMorning.ToString('o')
        entries        = @{
            'app-c|tampered-forever' = @{
                snoozedAtLocal = $tMorning.ToString('o')
                expiresAtLocal = $tMorning.AddDays(365).ToString('o')
            }
            'app-d|valid-until-midnight' = @{
                snoozedAtLocal = $tMorning.ToString('o')
                expiresAtLocal = $expectedMidnight.ToString('o')
            }
        }
    } | ConvertTo-Json -Depth 6)
    $stTampered = $snoozeStore.Load($tMorning)
    Assert-Check '8.5 corrupt JSON recovers and tampered far-future expiry is rejected' (
        $stCorrupt.RecoveredFromCorruption -and $stCorrupt.Entries.Count -eq 0 -and
        -not $stTampered.IsSnoozed('app-c|tampered-forever', $tMorning) -and
        $stTampered.IsSnoozed('app-d|valid-until-midnight', $tMorning)
    )

    $hashesChanged = $false
    foreach ($cp in $canonicalPaths) {
        if ((Get-FileHash -LiteralPath $cp -Algorithm SHA256).Hash -cne $hashesBefore[$cp]) {
            $hashesChanged = $true
        }
    }
    Assert-Check '8.6 canonical files untouched (SHA-256 unchanged)' (-not $hashesChanged)

    # ---- 9: HealthHubFilterEngine chips & HealthBadgeSummary primary badge math ----
    $c9Dir = New-ScratchDir 'case9-filters'
    $t9 = [DateTimeOffset]::Parse('2026-12-25T11:00:00+01:00', [Globalization.CultureInfo]::InvariantCulture)
    Write-Utf8 (Join-Path $c9Dir 'nightly.json') (@{
        version = 1
        watch   = @{}
        rows    = @{
            'alpha-app' = @{ state = 'red'; at = $t9.AddHours(-2).ToString('o'); redSince = $t9.AddHours(-12).ToString('o'); failures = @('Test.Fail1') }
            'beta-tool' = @{ state = 'green'; at = $t9.AddDays(-2).ToString('o') }
        }
    } | ConvertTo-Json -Depth 6)
    Write-Utf8 (Join-Path $c9Dir 'daily-watch-run.json') (@{
        schema     = 1
        date       = '2026-12-25'
        startedAt  = $t9.AddHours(-27).ToString('o')
        finishedAt = $t9.AddHours(-26.5).ToString('o')
        parts      = @{ play = @{ status = 'ok'; reason = '' } }
        open       = @(
            @{ key = 'alpha-app|Alpha crash'; section = 'crash'; firstSeen = '2026-12-25'; new = $true }
            @{ key = 'alpha-app|Alpha review'; section = 'answer'; firstSeen = '2026-12-24'; new = $false }
            @{ key = 'beta-tool|beta-tool on winget'; section = 'stuck'; firstSeen = '2026-12-10'; new = $false }
            @{ key = 'gamma-app|Gamma approved'; section = 'publish'; firstSeen = '2026-12-25'; new = $true }
            @{ key = 'delta-web|Delta forum due'; section = 'forum-due'; firstSeen = '2026-12-20'; new = $false }
            @{ key = 'epsilon-app|Epsilon topic 1'; section = 'answer'; firstSeen = '2026-12-24'; new = $false }
            @{ key = 'zeta-app|Zeta in review'; section = 'review'; firstSeen = '2026-12-24'; new = $false }
        )
    } | ConvertTo-Json -Depth 8)
    Write-Utf8 (Join-Path $c9Dir 'daily-watch-report.md') @'
# Daily watch

## Waiting for an answer

- **Alpha review** - 2 stars on Google Play: 'Crash' (since 2026-12-24)

## Stuck - needs a decision or a fix

- **beta-tool on winget** - waits for the store for 15 days (since 2026-12-10)
'@
    $c9Snap = $SnapshotType::Combine($c9Dir, $nightlyReader.Read($c9Dir, $t9), $dailyReader.Read($c9Dir, $t9), $t9)
    $c9Store = $SnoozeStoreType::new($c9Dir)

    # Primary actionable = 1 red nightly + 1 crash + 1 unreplied review + 1 overdue Daily Watch = 4.
    # Stuck external PR (beta-tool), publish, forum-due, mention, and info review must NOT inflate primary count.
    $vAll = $filterEngine.Apply($c9Snap, $c9Store.Load($t9), $FilterCriteriaType::Default, $t9)
    Assert-Check '9.1 primary badge counts actionable only and excludes stuck external PR (Sec 7.3)' (
        $vAll.Badge.RedNightlyCount -eq 1 -and
        $vAll.Badge.ActiveStoreCrashCount -eq 1 -and
        $vAll.Badge.ActiveUnrepliedReviewCount -eq 1 -and
        $vAll.Badge.IsDailyWatchOverdue -and
        $vAll.Badge.PrimaryActionableCount -eq 4 -and
        $vAll.Badge.StuckExternalWaitCount -eq 1 -and
        $vAll.Badge.InReviewInfoCount -eq 1 -and
        $vAll.StuckExternalWaitAlerts.Count -eq 1 -and
        $vAll.VisibleAlertsByCategory.Count -eq 6
    ) "primary=$($vAll.Badge.PrimaryActionableCount) stuck=$($vAll.Badge.StuckExternalWaitCount)"

    $c9Snooze = $c9Store.SnoozeUntilTomorrow('alpha-app|Alpha crash', $t9)
    $vAfterSnooze = $filterEngine.Apply($c9Snap, $c9Snooze, $FilterCriteriaType::Default, $t9)
    $snoozedCrit = [PQShell.Modern.Health.HealthHubFilterCriteria]@{ Mode = $FilterMode::ShowSnoozed }
    $vSnoozedChip = $filterEngine.Apply($c9Snap, $c9Snooze, $snoozedCrit, $t9)
    Assert-Check '9.2 snoozed card hidden behind Snoozed (1) chip and reduces primary badge' (
        $vAfterSnooze.Badge.SnoozedCount -eq 1 -and
        $vAfterSnooze.Badge.PrimaryActionableCount -eq 3 -and
        -not (@($vAfterSnooze.VisibleAlerts | ForEach-Object { $_.DedupKey }) -contains 'alpha-app|Alpha crash') -and
        $vSnoozedChip.VisibleAlertItems.Count -eq 1 -and
        $vSnoozedChip.VisibleAlertItems[0].IsSnoozed -and
        $null -ne $vSnoozedChip.VisibleAlertItems[0].SnoozeExpiresAtLocal
    )

    $critCrit = [PQShell.Modern.Health.HealthHubFilterCriteria]@{ Mode = $FilterMode::CriticalOnly }
    $newCrit = [PQShell.Modern.Health.HealthHubFilterCriteria]@{ Mode = $FilterMode::NewToday }
    $projCrit = [PQShell.Modern.Health.HealthHubFilterCriteria]@{ Mode = $FilterMode::All; ProjectKey = 'beta-tool' }
    $vCrit = $filterEngine.Apply($c9Snap, $c9Snooze, $critCrit, $t9)
    $vNew = $filterEngine.Apply($c9Snap, $c9Snooze, $newCrit, $t9)
    $vProj = $filterEngine.Apply($c9Snap, $c9Snooze, $projCrit, $t9)
    Assert-Check '9.3 CriticalOnly, NewToday, and single ProjectKey filters work cleanly' (
        $vCrit.VisibleAlerts.Count -eq 1 -and $vCrit.VisibleAlerts[0].DedupKey -ceq 'alpha-app|Alpha review' -and
        $vCrit.VisibleNightlyRows.Count -eq 1 -and $vCrit.VisibleNightlyRows[0].RepoKey -ceq 'alpha-app' -and
        $vNew.VisibleAlerts.Count -eq 1 -and $vNew.VisibleAlerts[0].DedupKey -ceq 'gamma-app|Gamma approved' -and
        $vProj.VisibleAlerts.Count -eq 1 -and $vProj.VisibleAlerts[0].RepoKey -ceq 'beta-tool' -and
        $vProj.VisibleNightlyRows.Count -eq 1 -and $vProj.VisibleNightlyRows[0].RepoKey -ceq 'beta-tool' -and
        $vProj.AvailableProjects.Count -eq 6
    )

    # Midnight expiry restores snoozed crash back into primary badge automatically.
    $t9Tomorrow = [DateTimeOffset]::Parse('2026-12-26T00:00:00+01:00', [Globalization.CultureInfo]::InvariantCulture)
    $vExpired = $filterEngine.Apply($c9Snap, $c9Snooze, $FilterCriteriaType::Default, $t9Tomorrow)
    Assert-Check '9.4 expired snooze restores alert and primary badge count at midnight' (
        $vExpired.Badge.SnoozedCount -eq 0 -and
        $vExpired.Badge.PrimaryActionableCount -eq 4 -and
        (@($vExpired.VisibleAlerts | ForEach-Object { $_.DedupKey }) -contains 'alpha-app|Alpha crash')
    )

    # ---- 10: HealthHubCoordinator stamp-gated refresh & read-only IHealthHubFeed ----
    $c10Dir = New-ScratchDir 'case10-coordinator'
    $t10 = [DateTimeOffset]::Parse('2026-12-25T12:00:00+01:00', [Globalization.CultureInfo]::InvariantCulture)
    $pNightly = Join-Path $c10Dir 'nightly.json'
    $pRun = Join-Path $c10Dir 'daily-watch-run.json'
    $pState = Join-Path $c10Dir 'daily-watch-state.json'
    $pReport = Join-Path $c10Dir 'daily-watch-report.md'
    $pOutreach = Join-Path $c10Dir 'outreach-registry.json'
    $pSnooze = Join-Path $c10Dir 'health-hub-snooze.json'

    Write-Utf8 $pNightly (@{ version = 1; watch = @{}; rows = @{ 'proj-1' = @{ state = 'green'; at = $t10.AddHours(-1).ToString('o') } } } | ConvertTo-Json -Depth 6)
    Write-Utf8 $pRun (@{ schema = 1; date = '2026-12-25'; finishedAt = $t10.AddHours(-1).ToString('o'); parts = @{ play = @{ status = 'ok'; reason = '' } }; open = @() } | ConvertTo-Json -Depth 6)
    Write-Utf8 $pState (@{ checkedDate = '2026-12-25'; alerts = @() } | ConvertTo-Json -Depth 6)
    Write-Utf8 $pReport "# Daily watch`n"
    Write-Utf8 $pOutreach (@{ schema = '1'; records = @() } | ConvertTo-Json -Depth 6)
    Write-Utf8 $pSnooze (@{ schemaVersion = 1; updatedAtLocal = $t10.ToString('o'); entries = @{} } | ConvertTo-Json -Depth 6)

    $coord = $CoordinatorType::new($c10Dir)
    $eventCount = [ref]0
    $coord.add_SnapshotChanged([EventHandler[PQShell.Modern.Health.HealthHubSnapshotChangedEventArgs]]{
        param($sender, $args)
        $eventCount.Value++
    })
    try {
        $didInit = $coord.RefreshIfChanged($t10)
        $didNoop1 = $coord.RefreshIfChanged($t10.AddSeconds(5))
        $didNoop2 = $coord.RefreshIfChanged($t10.AddSeconds(10))
        Assert-Check '10.1 initial load runs once and unchanged stamps cause zero polling churn' (
            $didInit -and -not $didNoop1 -and -not $didNoop2 -and
            $coord.ReloadCount -eq 1 -and $eventCount.Value -eq 1 -and
            $coord.CurrentBadge.PrimaryActionableCount -eq 0
        )

        # Touch each of the 6 watched files (advance LastWriteTimeUtc deterministically) and verify stamp-gated reload.
        $bumpSeconds = 20
        $allSixOk = $true
        $sixChanges = @(
            @{ Path = $pNightly; Content = (@{ version = 1; watch = @{}; rows = @{ 'proj-1' = @{ state = 'red'; at = $t10.AddHours(-1).ToString('o'); failures = @('F1') } } } | ConvertTo-Json -Depth 6) }
            @{ Path = $pRun; Content = (@{ schema = 1; date = '2026-12-25'; finishedAt = $t10.AddHours(-1).ToString('o'); parts = @{ play = @{ status = 'ok'; reason = '' } }; open = @(@{ key = 'proj-1|Crash 1'; section = 'crash'; firstSeen = '2026-12-25'; new = $true }) } | ConvertTo-Json -Depth 6) }
            @{ Path = $pState; Content = (@{ checkedDate = '2026-12-25'; alerts = @(@{ source = 'store'; severity = 'high'; kind = 'crash-or-anr'; message = 'proj-2 (play:com.x): 1 error' }) } | ConvertTo-Json -Depth 6) }
            @{ Path = $pReport; Content = "# Daily watch`n`n## Ready to publish - needs your button`n`n- **proj-1 approved** - Ready (since 2026-12-25)`n" }
            @{ Path = $pOutreach; Content = (@{ schema = '1'; records = @(@{ schema = '1'; kind = 'forum-thread'; sourceId = @{ platform = 'forum-ruboard'; kind = 'forum-thread'; externalId = 'rb:1:2' }; product = 'proj-1'; state = 'discovered'; observedAt = '2026-12-25T08:00:00Z'; dueOn = '2026-12-20'; note = 'thread update due since 2026-12-20' }) } | ConvertTo-Json -Depth 8) }
            @{ Path = $pSnooze; Content = (@{ schemaVersion = 1; updatedAtLocal = $t10.AddSeconds(30).ToString('o'); entries = @{} } | ConvertTo-Json -Depth 6) }
        )
        $expectedReloads = 1
        foreach ($chg in $sixChanges) {
            Write-Utf8 $chg.Path $chg.Content
            [IO.File]::SetLastWriteTimeUtc($chg.Path, $t10.UtcDateTime.AddSeconds($bumpSeconds))
            $bumpSeconds += 5
            $didReload = $coord.RefreshIfChanged($t10.AddSeconds($bumpSeconds))
            $expectedReloads++
            if (-not $didReload -or $coord.ReloadCount -ne $expectedReloads) {
                $allSixOk = $false
            }
        }
        Assert-Check '10.2 all 6 watched file stamps trigger reload (nightly, run, state, report, outreach, snooze)' (
            $allSixOk -and $coord.ReloadCount -eq 7 -and $coord.CurrentBadge.RedNightlyCount -eq 1 -and
            $coord.CurrentBadge.ActiveStoreCrashCount -eq 2
        ) "reloads=$($coord.ReloadCount) crashes=$($coord.CurrentBadge.ActiveStoreCrashCount)"

        # Coordinator SnoozeUntilTomorrow updates badge without causing a redundant reload on next tick.
        $reloadsBeforeSnooze = $coord.ReloadCount
        $null = $coord.SnoozeUntilTomorrow('proj-1|Crash 1', $t10.AddMinutes(5))
        $didReloadAfterLocalSnooze = $coord.RefreshIfChanged($t10.AddMinutes(6))
        Assert-Check '10.3 local SnoozeUntilTomorrow updates badge without redundant next-tick reload' (
            $coord.CurrentBadge.SnoozedCount -eq 1 -and
            $coord.CurrentBadge.ActiveStoreCrashCount -eq 1 -and
            -not $didReloadAfterLocalSnooze -and
            $coord.ReloadCount -eq $reloadsBeforeSnooze
        )

        # Crossing local midnight triggers reload and auto-prunes expired snooze.
        $didReloadMidnight = $coord.RefreshIfChanged([DateTimeOffset]::Parse('2026-12-26T00:00:01+01:00', [Globalization.CultureInfo]::InvariantCulture))
        Assert-Check '10.4 crossing local midnight refreshes and auto-prunes expired snooze' (
            $didReloadMidnight -and
            $coord.CurrentBadge.SnoozedCount -eq 0 -and
            $coord.CurrentBadge.ActiveStoreCrashCount -eq 2
        )

        # ForceRefresh reloads even with unchanged stamps.
        $reloadsBeforeForce = $coord.ReloadCount
        $forced = $coord.ForceRefresh([DateTimeOffset]::Parse('2026-12-26T00:00:05+01:00', [Globalization.CultureInfo]::InvariantCulture))
        Assert-Check '10.5 ForceRefresh reloads on unchanged stamps' (
            $coord.ReloadCount -eq ($reloadsBeforeForce + 1) -and
            $forced.LastChangeReason -ceq 'forced-refresh'
        )
    }
    finally {
        $coord.Dispose()
    }

    $feedMethods = @($FeedInterface.GetMethods() | Where-Object { -not $_.IsSpecialName } | ForEach-Object { $_.Name })
    Assert-Check '10.6 IHealthHubFeed is strictly read-only in-process seam' (
        $FeedInterface.IsAssignableFrom($CoordinatorType) -and
        $feedMethods.Count -eq 1 -and
        $feedMethods[0] -ceq 'GetFilteredView'
    ) "methods=$($feedMethods -join ',')"

    # ---- 11: Copy failures & bug-draft prefill payloads (Section 6.3) ----
    $BridgeType = [PQShell.Modern.Health.HealthActionBridgeService]
    $HooksType = [PQShell.Modern.Health.HealthNavigationHooks]
    $ActionKind = [PQShell.Modern.Health.HealthActionKind]
    $AiSessionKind = [PQShell.Modern.Health.HealthAiSessionKind]
    $UrlValidatorType = [PQShell.Modern.Health.HealthSourceUrlValidator]
    $HookResultType = [PQShell.Modern.Health.HealthHookResult]
    $NightlyRowType = [PQShell.Modern.Health.NightlyProjectRow]
    $AlertCardType = [PQShell.Modern.Health.HealthAlertCard]
    $LinkedTicketType = [PQShell.Modern.Health.HealthLinkedTicket]
    $TicketTargetType = [PQShell.Modern.Health.HealthTicketTarget]
    $AiRequestType = [PQShell.Modern.Health.HealthAiSessionRequest]
    $NightlyReqType = [PQShell.Modern.Health.HealthNightlyCheckRequest]

    $bridgePlain = $BridgeType::new($null, $HooksType::Empty, $null, $null, $scratch, $null, $null)
    $redRow = $NightlyRowType::new()
    $redRow = [PQShell.Modern.Health.NightlyProjectRow]@{
        RepoKey        = 'alpha-app'
        RepoPath       = 'C:\work\alpha-app'
        State          = $NightlyState::Red
        IsLastResultRed = $true
        LastRunAt      = [DateTimeOffset]::Parse('2026-12-25T08:00:00+01:00', [Globalization.CultureInfo]::InvariantCulture)
        RedStreak      = [TimeSpan]::FromHours(52)
        TicketId       = 'ALPHA-0099'
        Failures       = [string[]]@('Suite.Alpha.Login_RejectsEmptyPassword', 'Suite.Beta.Sync_Timeout')
        ResultFilePath = 'C:\work\alpha-app\out\nightly.json'
        StatusSummary  = 'red since 2026-12-23 04:00 (ALPHA-0099)'
        Diagnostic     = '2 suite(s) failed'
    }

    $copyText = $bridgePlain.BuildCopyFailuresText($redRow)
    Assert-Check '11.1 BuildCopyFailuresText includes exact failures, repo, streak, and ticket' (
        $copyText.Contains('Project: alpha-app') -and
        $copyText.Contains('Ticket: ALPHA-0099') -and
        $copyText.Contains('Red streak: 2d 4h') -and
        $copyText.Contains('Failing tests (2):') -and
        $copyText.Contains('Suite.Alpha.Login_RejectsEmptyPassword') -and
        $copyText.Contains('Suite.Beta.Sync_Timeout') -and
        $copyText.Contains('Diagnostic: 2 suite(s) failed')
    )

    $nightlyDraft = $bridgePlain.BuildNightlyBugDraft($redRow)
    Assert-Check '11.2 BuildNightlyBugDraft produces bugfix- DraftSpecRequest with exact failing tests' (
        $nightlyDraft -is [PQShell.Modern.Data.DraftSpecRequest] -and
        $nightlyDraft.ProjectKey -ceq 'alpha-app' -and
        $nightlyDraft.Slug.StartsWith('bugfix-') -and
        $nightlyDraft.Slug.Length -le 64 -and
        $nightlyDraft.Complexity -ceq '35' -and
        -not $nightlyDraft.Pin -and
        $nightlyDraft.TextContent.Contains('Suite.Alpha.Login_RejectsEmptyPassword') -and
        $nightlyDraft.TextContent.Contains('Suite.Beta.Sync_Timeout') -and
        $nightlyDraft.TextContent.Contains('ALPHA-0099') -and
        $nightlyDraft.TextContent.Contains('2d 4h')
    ) "slug=$($nightlyDraft.Slug)"

    $crashCard = [PQShell.Modern.Health.HealthAlertCard]@{
        DedupKey       = 'epsilon-app|EpsilonApp on Microsoft Store'
        Category       = $AlertCategory::StoreCrashesAnrs
        RepoKey        = 'epsilon-app'
        ProductChannel = 'Microsoft Store'
        Title          = 'EpsilonApp on Microsoft Store'
        Detail         = 'crashes 7, ANRs 3 in the last 30 days'
        SourceUrl      = 'https://partner.microsoft.com/dashboard/insights/crashes'
        Severity       = $AlertSeverity::Critical
        FirstSeenIso   = '2026-12-13'
        AgeDays        = 12
        LinkedTickets  = [PQShell.Modern.Health.HealthLinkedTicket[]]@([PQShell.Modern.Health.HealthLinkedTicket]@{ RepoKey = 'epsilon-app'; TicketId = 'EPSIL-0011'; Status = 'Open' })
    }
    $crashCardUnsafe = [PQShell.Modern.Health.HealthAlertCard]@{
        DedupKey       = 'epsilon-app|Unsafe'
        Category       = $AlertCategory::StoreCrashesAnrs
        RepoKey        = 'epsilon-app'
        ProductChannel = 'Microsoft Store'
        Title          = 'Unsafe URL alert'
        Detail         = 'crashes 2'
        SourceUrl      = 'javascript:alert(1)'
        Severity       = $AlertSeverity::Critical
    }
    $crashDraft = $bridgePlain.BuildCrashBugDraft($crashCard)
    $crashDraftUnsafe = $bridgePlain.BuildCrashBugDraft($crashCardUnsafe)
    Assert-Check '11.3 BuildCrashBugDraft includes crash/ANR counts, channel, age, validated URL, and omits unsafe URL' (
        $crashDraft.ProjectKey -ceq 'epsilon-app' -and
        $crashDraft.Slug.StartsWith('bugfix-store-crash-') -and
        $crashDraft.Complexity -ceq '35' -and
        $crashDraft.TextContent.Contains('Microsoft Store') -and
        $crashDraft.TextContent.Contains('crashes 7, ANRs 3 in the last 30 days') -and
        $crashDraft.TextContent.Contains('2026-12-13 (age 12 day(s))') -and
        $crashDraft.TextContent.Contains('https://partner.microsoft.com/dashboard/insights/crashes') -and
        $crashDraft.TextContent.Contains('epsilon-app:EPSIL-0011') -and
        -not $crashDraftUnsafe.TextContent.Contains('javascript:')
    )

    # ---- 12: Draft-only AI reply & fix session prompts (Section 4) ----
    $replyCard = [PQShell.Modern.Health.HealthAlertCard]@{
        DedupKey       = 'delta-tool|DeltaTool topic forum:42'
        Category       = $AlertCategory::CommunityMentions
        RepoKey        = 'delta-tool'
        ProductChannel = 'forum'
        Title          = 'DeltaTool topic forum:42'
        Detail         = 'User asked about offline mode'
        SourceUrl      = 'https://example.org/topic/42'
        ReplyDraft     = 'Offline mode is supported in Settings.'
        Severity       = $AlertSeverity::Warning
        FirstSeenIso   = '2026-12-23'
        AgeDays        = 2
    }
    $replyReq = $bridgePlain.BuildReplyDraftPrompt($replyCard, 'C:\work\delta-tool')
    $replyCardBadUrl = [PQShell.Modern.Health.HealthAlertCard]@{
        DedupKey       = 'delta-tool|BadUrl'
        Category       = $AlertCategory::UnrepliedUserReviews
        RepoKey        = 'delta-tool'
        ProductChannel = 'Google Play'
        Title          = 'Bad URL review'
        SourceUrl      = 'file:///C:/Windows/win.ini'
    }
    $replyReqBadUrl = $bridgePlain.BuildReplyDraftPrompt($replyCardBadUrl)
    Assert-Check '12.1 BuildReplyDraftPrompt enforces draft-only guardrail, preserves canonical ReplyDraft, and drops unsafe URL' (
        $replyReq.Kind -eq $AiSessionKind::DraftPublicReply -and
        $replyReq.DraftOnly -and
        $replyReq.ForbidAutoPost -and
        $replyReq.Prompt.StartsWith($BridgeType::DraftOnlyGuardrailLine) -and
        $replyReq.Prompt.Contains('Do NOT post, publish, submit, or send any reply automatically') -and
        $replyReq.Prompt.Contains('Offline mode is supported in Settings.') -and
        $replyReq.SourceUrl -ceq 'https://example.org/topic/42' -and
        $replyReqBadUrl.SourceUrl -ceq '' -and
        -not $replyReqBadUrl.Prompt.Contains('file:///')
    )

    $fixReq = $bridgePlain.BuildFixSessionPrompt($redRow)
    Assert-Check '12.2 BuildFixSessionPrompt includes exact failing tests, ticket, path, and anti-auto-post guardrail' (
        $fixReq.Kind -eq $AiSessionKind::FixNightlyFailure -and
        $fixReq.RepoKey -ceq 'alpha-app' -and
        $fixReq.WorkingDirectory -ceq 'C:\work\alpha-app' -and
        $fixReq.TicketId -ceq 'ALPHA-0099' -and
        $fixReq.Prompt.Contains('Suite.Alpha.Login_RejectsEmptyPassword') -and
        $fixReq.Prompt.Contains('Do not push, release, publish, or post externally')
    )

    $aiLaunchedCount = [ref]0
    $guardedHooks = [PQShell.Modern.Health.HealthNavigationHooks]@{
        LaunchAiSessionHandler = [Func[PQShell.Modern.Health.HealthAiSessionRequest, PQShell.Modern.Health.HealthHookResult]]{
            param($r)
            $aiLaunchedCount.Value++
            return $HookResultType::Success('launched')
        }
    }
    $tamperedReq1 = [PQShell.Modern.Health.HealthAiSessionRequest]@{
        Kind           = $AiSessionKind::DraftPublicReply
        Prompt         = 'reply text'
        DraftOnly      = $false
        ForbidAutoPost = $true
    }
    $tamperedReq2 = [PQShell.Modern.Health.HealthAiSessionRequest]@{
        Kind           = $AiSessionKind::DraftPublicReply
        Prompt         = 'reply text'
        DraftOnly      = $true
        ForbidAutoPost = $false
    }
    $rej1 = $guardedHooks.LaunchAiSession($tamperedReq1)
    $rej2 = $guardedHooks.LaunchAiSession($tamperedReq2)
    $okLaunch = $guardedHooks.LaunchAiSession($replyReq)
    Assert-Check '12.3 LaunchAiSession rejects tampered DraftPublicReply without DraftOnly & ForbidAutoPost' (
        $rej1.Rejected -and -not $rej1.Handled -and
        $rej2.Rejected -and -not $rej2.Handled -and
        $okLaunch.Handled -and $aiLaunchedCount.Value -eq 1
    )

    # ---- 13: URL scheme allowlist & navigation hooks seam ----
    $validHttps = $UrlValidatorType::Validate('https://example.org/path?a=1#frag')
    $validHttp = $UrlValidatorType::Validate('http://localhost:8080/status')
    $rejectedSamples = @(
        'file:///C:/Windows/win.ini',
        'javascript:alert(1)',
        'cmd:/c calc',
        'data:text/html,hi',
        'vbscript:msgbox(1)',
        '\\server\share\x',
        'https://user:pass@example.org/',
        "https://example.org/`r`nInjected",
        'not a url',
        ''
    )
    $allRejected = $true
    $rejectedDetail = ''
    foreach ($sample in $rejectedSamples) {
        $vr = $UrlValidatorType::Validate($sample)
        if ($vr.IsValid) {
            $allRejected = $false
            $rejectedDetail += "[$sample]"
        }
    }
    Assert-Check '13.1 ValidateSourceUrl accepts http/https and rejects file/javascript/cmd/data/vbscript/UNC/userinfo/control/malformed' (
        $validHttps.IsValid -and $validHttps.Scheme -ceq 'https' -and
        $validHttp.IsValid -and $validHttp.Scheme -ceq 'http' -and
        $allRejected
    ) $rejectedDetail

    $urlCalls = [Collections.Generic.List[string]]::new()
    $urlHooks = [PQShell.Modern.Health.HealthNavigationHooks]@{
        UseDefaultShellUrlOpener = $false
        OpenExternalUrlHandler   = [Func[string, PQShell.Modern.Health.HealthHookResult]]{
            param($u)
            $urlCalls.Add($u)
            return $HookResultType::Success("opened:$u")
        }
    }
    $badUrlRes1 = $urlHooks.OpenExternalUrl('file:///C:/Windows/win.ini')
    $badUrlRes2 = $urlHooks.OpenExternalUrl('javascript:alert(1)')
    $badUrlRes3 = $urlHooks.OpenExternalUrl('cmd:/c calc')
    $goodUrlRes = $urlHooks.OpenExternalUrl('https://example.org/review/1')
    Assert-Check '13.2 OpenExternalUrl rejects unsafe schemes before invoking handler and passes normalized https URL' (
        $badUrlRes1.Rejected -and $badUrlRes2.Rejected -and $badUrlRes3.Rejected -and
        $goodUrlRes.Handled -and $urlCalls.Count -eq 1 -and
        $urlCalls[0] -ceq 'https://example.org/review/1'
    )

    $emptyHooks = $HooksType::Empty
    $hookCalls = [Collections.Generic.List[string]]::new()
    $routedHooks = [PQShell.Modern.Health.HealthNavigationHooks]@{
        UseDefaultShellUrlOpener      = $false
        FallbackOpenSpecHandler       = [Func[PQShell.Modern.Health.HealthTicketTarget, PQShell.Modern.Health.HealthHookResult]]{
            param($t)
            $hookCalls.Add("fb-ticket:$($t.TargetKey)")
            return $HookResultType::Success('fb ok')
        }
        OpenDraftSpecDialogHandler    = [Func[PQShell.Modern.Data.DraftSpecRequest, PQShell.Modern.Health.HealthHookResult]]{
            param($d)
            $hookCalls.Add("draft:$($d.ProjectKey):$($d.Slug)")
            return $HookResultType::Success('draft ok')
        }
        LaunchAiSessionHandler        = [Func[PQShell.Modern.Health.HealthAiSessionRequest, PQShell.Modern.Health.HealthHookResult]]{
            param($s)
            $hookCalls.Add("ai:$($s.Kind):$($s.RepoKey)")
            return $HookResultType::Success('ai ok')
        }
        FallbackTriggerNightlyCheckHandler = [Func[PQShell.Modern.Health.HealthNightlyCheckRequest, PQShell.Modern.Health.HealthHookResult]]{
            param($n)
            $hookCalls.Add("fb-nightly:$($n.RepoKey)")
            return $HookResultType::Success('nightly ok')
        }
    }
    $bridgeRouted = $BridgeType::new($null, $routedHooks, $null, $null, $scratch, $null, $null)
    $tRes = $bridgeRouted.OpenLinkedTicket($redRow)
    $dRes = $bridgeRouted.OpenDraftBugTicket($crashCard)
    $aRes = $bridgeRouted.StartReplyDraftSession($replyCard)
    $nRes = $bridgeRouted.TriggerNightlyCheck($redRow)
    Assert-Check '13.3 HealthNavigationHooks capabilities and primary/fallback routing (zero dead buttons)' (
        -not $emptyHooks.CanInvoke($ActionKind::OpenTicket) -and
        -not $emptyHooks.CanInvoke($ActionKind::OpenDraftSpecDialog) -and
        -not $emptyHooks.CanInvoke($ActionKind::LaunchAiSession) -and
        -not $emptyHooks.CanInvoke($ActionKind::TriggerNightlyCheck) -and
        $tRes.Handled -and $tRes.UsedFallback -and
        $dRes.Handled -and -not $dRes.UsedFallback -and
        $aRes.Handled -and
        $nRes.Handled -and $nRes.UsedFallback -and
        $hookCalls.Count -eq 4
    )

    # ---- 14: Single-flight guard on RunDailyWatchNowAsync ----
    $c14Dir = New-ScratchDir 'case14-single-flight'
    $sf = [PQShell.Modern.Health.Tests.ActionBridgeConcurrencyProbe]::RunSingleFlightScenario($c14Dir)
    Assert-Check '14.1 RunDailyWatchNowAsync single-flight guard blocks concurrent run and re-arms after completion' (
        [bool]$sf[0] -and
        -not [bool]$sf[1] -and
        [bool]$sf[2] -and
        [int]$sf[3] -eq 1 -and
        [bool]$sf[4] -and
        [bool]$sf[5] -and
        -not [bool]$sf[6] -and
        [bool]$sf[7] -and
        [bool]$sf[8] -and
        [int]$sf[9] -eq 2
    ) "flags=$($sf -join ',')"

    # ---- 15: Live post-refresh coordinator reload & canonical read-only flags (Section 6.4) ----
    $c15Dir = New-ScratchDir 'case15-live-refresh'
    $t15 = [DateTimeOffset]::Parse('2026-12-25T14:00:00+01:00', [Globalization.CultureInfo]::InvariantCulture)
    $c15RunPath = Join-Path $c15Dir 'daily-watch-run.json'
    $c15StatePath = Join-Path $c15Dir 'daily-watch-state.json'
    $c15ReportPath = Join-Path $c15Dir 'daily-watch-report.md'
    $c15OutreachPath = Join-Path $c15Dir 'outreach-registry.json'
    Write-Utf8 $c15RunPath (@{ schema = 1; date = '2026-12-24'; finishedAt = $t15.AddHours(-28).ToString('o'); parts = @{ play = @{ status = 'ok'; reason = '' } }; open = @() } | ConvertTo-Json -Depth 6)
    Write-Utf8 $c15StatePath (@{ checkedDate = '2026-12-24'; alerts = @() } | ConvertTo-Json -Depth 6)
    Write-Utf8 $c15ReportPath "# Daily watch`n"
    Write-Utf8 $c15OutreachPath (@{ schema = '1'; records = @() } | ConvertTo-Json -Depth 6)

    $coord15 = $CoordinatorType::new($c15Dir)
    $snapReasons15 = [Collections.Generic.List[string]]::new()
    $coord15.add_SnapshotChanged([EventHandler[PQShell.Modern.Health.HealthHubSnapshotChangedEventArgs]]{
        param($sender, $evtArgs)
        $snapReasons15.Add($evtArgs.Reason)
    })
    try {
        $null = $coord15.RefreshIfChanged($t15)
        $wasOverdue = $coord15.CurrentSnapshot.Freshness.IsOverdue
        $badgeBefore = $coord15.CurrentBadge.PrimaryActionableCount
        $reloadsBefore = $coord15.ReloadCount

        $stubRunner15 = [PQShell.Modern.Health.Tests.StubDailyWatchRunner]::new()
        $stubRunner15.OutputToReturn = 'Daily watch (2026-12-25): 0 to publish, 0 stuck, 0 to answer, 1 with crashes, 0 in review, 0 not read, errors=0'
        $stubRunner15.OnExecute = [Action[PQShell.Modern.Health.DailyWatchProcessRequest, Action[PQShell.Modern.Health.DailyWatchRunProgress]]]{
            param($req, $onProg)
            if ($null -ne $onProg) {
                $onProg.Invoke([PQShell.Modern.Health.DailyWatchRunProgress]@{
                    Timestamp = $t15
                    Phase     = 'running'
                    Message   = 'store-watch: checked 3 channels'
                })
            }
            Write-Utf8 $c15RunPath (@{
                schema     = 1
                date       = '2026-12-25'
                finishedAt = $t15.AddMinutes(-6).ToString('o')
                parts      = @{ play = @{ status = 'ok'; reason = '' } }
                open       = @(@{ key = 'epsilon-app|Fresh crash'; section = 'crash'; firstSeen = '2026-12-25'; new = $true })
            } | ConvertTo-Json -Depth 6)
        }

        $progress15 = [PQShell.Modern.Health.Tests.ProgressCollector]::new()
        $bridge15 = $BridgeType::new(
            $coord15,
            $HooksType::Empty,
            $stubRunner15,
            (Join-Path $c15Dir 'daily-watch.ps1'),
            $c15Dir,
            [PQShell.Modern.Health.DailyWatchRunOptions]::Default,
            [Func[DateTimeOffset]]{ return $t15 })

        $refreshRes = $bridge15.RunDailyWatchNowAsync($progress15, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        $argsList = @($stubRunner15.LastRequest.Arguments)
        $phases = @($progress15.Snapshot() | ForEach-Object { $_.Phase })

        Assert-Check '15.1 canonical read-only flags passed (no -OncePerDay, no -DryRun)' (
            ($argsList -contains '-StatePath') -and
            ($argsList -contains '-PortfolioSummaryPath') -and
            ($argsList -contains '-RunRecordPath') -and
            ($argsList -contains '-ReportPath') -and
            ($argsList -contains '-OutreachRegistryPath') -and
            ($argsList -contains '-UsePqReleasesForForum') -and
            ($argsList -contains '-SkipConsolePass') -and
            -not ($argsList -contains '-OncePerDay') -and
            -not ($argsList -contains '-DryRun')
        ) "args=$($argsList -join ' ')"

        Assert-Check '15.2 streamed progress and live post-refresh HealthHubCoordinator reload update hub cards & timestamps' (
            $wasOverdue -and $badgeBefore -eq 1 -and
            $refreshRes.Executed -and $refreshRes.Success -and $refreshRes.CoordinatorRefreshed -and
            $coord15.ReloadCount -eq ($reloadsBefore + 1) -and
            -not $coord15.CurrentSnapshot.Freshness.IsOverdue -and
            $coord15.CurrentBadge.ActiveStoreCrashCount -eq 1 -and
            $coord15.CurrentBadge.PrimaryActionableCount -eq 1 -and
            ($snapReasons15 -contains 'forced-refresh') -and
            ($phases -contains 'starting') -and
            ($phases -contains 'running') -and
            ($phases -contains 'reloading') -and
            ($phases -contains 'completed')
        ) "phases=$($phases -join ',') reloads=$($coord15.ReloadCount)"
    }
    finally {
        $coord15.Dispose()
    }

    # ---- 16: HealthHubThemeAdapter token compliance, glyphs, badges & formatters (CANONR-1041) ----
    . (Join-Path $PSScriptRoot '_pqshell-uikit-ref.ps1')
    $uikitSupport = Get-PqUiKitTestSupport -RepoRoot $root
    $tokensObj = $uikitSupport.Tokens

    $ThemeAdapter = [PQShell.Modern.Health.HealthHubThemeAdapter]
    $usedRoles = @($ThemeAdapter::AllRolesUsed())
    $roleIssues = [Collections.Generic.List[string]]::new()
    foreach ($themeName in @('light', 'dark', 'contrast')) {
        $themeRoles = $tokensObj.themes.$themeName.roles.PSObject.Properties.Name
        foreach ($r in $usedRoles) {
            if ($r -match '#[0-9A-Fa-f]{3,8}') { $roleIssues.Add("$themeName`: hex $r") }
            if (-not [PQShell.Modern.Surfaces.RichSurfaceThemeTokenMap]::KnownUiKitRoles.Contains($r)) { $roleIssues.Add("unknown KnownUiKitRole $r") }
            if ($themeRoles -notcontains $r) { $roleIssues.Add("$themeName`: missing role $r") }
        }
    }
    Assert-Check '16.1 HealthHubThemeAdapter roles valid across light/dark/contrast and KnownUiKitRoles' (
        $usedRoles.Count -gt 0 -and $roleIssues.Count -eq 0
    ) ($roleIssues -join '; ')

    $glyphsText = [IO.File]::ReadAllText((Join-Path $root 'tools\harness\portfolio\gui\modern\Host\PqKitGlyphs.cs'))
    $missingGlyphs = @($ThemeAdapter::AllGlyphsUsed() | Where-Object { -not (Test-PqGlyphAvailable -GlyphId $_ -PqKitGlyphsText $glyphsText -UiKitSupport $uikitSupport) })
    Assert-Check '16.2 HealthHubThemeAdapter glyph IDs exist in PqKitGlyphs.cs or KitGlyphPack.Default' ($missingGlyphs.Count -eq 0) ($missingGlyphs -join ',')

    $nightlyBadges = @([Enum]::GetValues([PQShell.Modern.Health.NightlyRunState]) | ForEach-Object { $ThemeAdapter::ForNightlyState($_).Badge })
    $sevBadges = @([Enum]::GetValues([PQShell.Modern.Health.HealthAlertSeverity]) | ForEach-Object { $ThemeAdapter::ForAlertSeverity($_).Badge })
    $unreadableBadges = @([Enum]::GetValues([PQShell.Modern.Health.UnreadableSourceStatus]) | ForEach-Object { $ThemeAdapter::ForUnreadableStatus($_).Badge })
    $catTitles = @([Enum]::GetValues([PQShell.Modern.Health.HealthAlertCategory]) | ForEach-Object { $ThemeAdapter::CategoryTitle($_) })
    Assert-Check '16.3 Distinct non-color badges, 6 category titles, and duration/age formatters' (
        ($nightlyBadges | Select-Object -Unique).Count -eq 8 -and
        ($sevBadges | Select-Object -Unique).Count -eq 3 -and
        ($unreadableBadges | Select-Object -Unique).Count -eq 8 -and
        $ThemeAdapter::ForUnreadableBanner().FillRole -ceq 'WarningTint' -and
        $ThemeAdapter::ForUnreadableBanner().InkRole -ceq 'WarningInk' -and
        $ThemeAdapter::FormatRedStreak([TimeSpan]::FromHours(52)) -ceq 'red for 2d 4h' -and
        $ThemeAdapter::FormatAlertAge(0, [DateOnly]::FromDateTime([DateTime]::Today), '2026-12-25') -ceq 'first seen today' -and
        $ThemeAdapter::FormatAlertAge(1, $null, '2026-12-24') -ceq 'first seen 1 day ago' -and
        $ThemeAdapter::FormatAlertAge(12, $null, '2026-12-13') -ceq 'first seen 12 days ago' -and
        ($catTitles -join '|') -ceq 'Ready to Publish|Stuck Reviews|Store Crashes & ANRs|Unreplied User Reviews|Forums Due for Update|Community Mentions'
    )

    # ---- 17: Static W2/W3/W8, zero-hex, and house-style guards across UI files (CANONR-1041) ----
    $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
    $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
    $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
    $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
    $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
    $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
    $rxDash = [regex]::new('[\u2013\u2014]')
    $rxNet = [regex]::new('\b(?:HttpClient|WebClient|WebRequest|TcpListener|TcpClient|UdpClient|Socket|HttpListener|NetworkStream|SslStream)\b')

    Assert-Check '17.1 UI guard negative self-checks catch all violation classes' (
        $rxW2Control.IsMatch('var b = new Button();') -and
        $rxW2Template.IsMatch('var t = new DataTemplate();') -and
        $rxW2KitStyle.IsMatch('var s = "Kit.Primary";') -and
        $rxW2WinSub.IsMatch('class Bad : KitWindow') -and
        $rxW3Colour.IsMatch('var h = "#AABBCC";') -and
        $rxW8WinForms.IsMatch('MessageBox.Show("x");') -and
        $rxDash.IsMatch("a $([char]0x2014) b")
    )

    $uiFiles1041 = @('HealthHubThemeAdapter.cs', 'NightlyMatrixControl.cs', 'DailyWatchFeedControl.cs', 'HealthHubView.cs', 'HealthHubPanelModule.cs')
    $uiViolations = [Collections.Generic.List[string]]::new()
    foreach ($uf in $uiFiles1041) {
        $raw = [IO.File]::ReadAllText((Join-Path $srcDir $uf))
        $code = [regex]::Replace([regex]::Replace($raw, '(?s)/\*.*?\*/', { param($m) $m.Value -replace '[^\r\n]', ' ' }), '(?m)//[^\r\n]*$', '')
        if ($rxW2Control.IsMatch($code)) { $uiViolations.Add("$uf`: W2-control") }
        if ($rxW2Template.IsMatch($code)) { $uiViolations.Add("$uf`: W2-template") }
        if ($rxW2KitStyle.IsMatch($code)) { $uiViolations.Add("$uf`: W2-kit-style") }
        if ($rxW2WinSub.IsMatch($code)) { $uiViolations.Add("$uf`: W2-window-subclass") }
        if ($rxW3Colour.IsMatch($code)) { $uiViolations.Add("$uf`: W3-colour") }
        if ($rxW8WinForms.IsMatch($code)) { $uiViolations.Add("$uf`: W8-winforms") }
        if ($rxNet.IsMatch($code)) { $uiViolations.Add("$uf`: network") }
        if ($raw.Contains('...')) { $uiViolations.Add("$uf`: triple-dot") }
        if ($rxDash.IsMatch($raw)) { $uiViolations.Add("$uf`: em/en dash") }
    }
    Assert-Check '17.2 W2/W3/W8, zero-hex, zero-network, and house-style guards pass on 4 UI files' (
        $uiViolations.Count -eq 0
    ) ($uiViolations -join '; ')

    # ---- 18: NightlyMatrixController live ordering, expansion & actions (CANONR-1041) ----
    $copiedTexts = [Collections.Generic.List[string]]::new()
    $matrixEvents = [Collections.Generic.List[string]]::new()
    $matrixHooks = [PQShell.Modern.Health.HealthNavigationHooks]@{
        UseDefaultShellUrlOpener = $false
        OpenTicketHandler = [Func[PQShell.Modern.Health.HealthTicketTarget, PQShell.Modern.Health.HealthHookResult]]{
            param($t) $matrixEvents.Add("open:$($t.TargetKey)"); return $HookResultType::Success('opened ticket')
        }
        OpenDraftSpecDialogHandler = [Func[PQShell.Modern.Data.DraftSpecRequest, PQShell.Modern.Health.HealthHookResult]]{
            param($d) $matrixEvents.Add("draft:$($d.ProjectKey):$($d.Slug)"); return $HookResultType::Success('drafted bug')
        }
        LaunchAiSessionHandler = [Func[PQShell.Modern.Health.HealthAiSessionRequest, PQShell.Modern.Health.HealthHookResult]]{
            param($s) $matrixEvents.Add("fix:$($s.Kind):$($s.RepoKey)"); return $HookResultType::Success('started fix')
        }
        TriggerNightlyCheckHandler = [Func[PQShell.Modern.Health.HealthNightlyCheckRequest, PQShell.Modern.Health.HealthHookResult]]{
            param($n) $matrixEvents.Add("trigger:$($n.RepoKey)"); return $HookResultType::Success('triggered nightly')
        }
    }
    $matrixBridge = $BridgeType::new($null, $matrixHooks, $null, $null, $scratch, $null, $null)
    $matrixCtrl = [PQShell.Modern.Health.NightlyMatrixController]::new(
        $matrixBridge,
        [Action[string]]{ param($s) $copiedTexts.Add($s) })

    $matrixCtrl.UpdateRows([PQShell.Modern.Health.NightlyProjectRow[]]@($closedRow))
    Assert-Check '18.0 closed fix retains red matrix tone and linked ticket' (
        $matrixCtrl.Rows[0].IsAwaitingNextNightRun -and $matrixCtrl.Rows[0].StatusSummary.EndsWith($suffix) -and
        $matrixCtrl.Rows[0].LinkedTicketText -ceq 'APP-10' -and $matrixCtrl.Rows[0].Row.State -eq $NightlyState::Red
    )

    $rowGreen = [PQShell.Modern.Health.NightlyProjectRow]@{
        RepoKey = 'aaa-green'; State = $NightlyState::Green; LastRunAt = $now.AddHours(-1)
    }
    $rowRedLinked = [PQShell.Modern.Health.NightlyProjectRow]@{
        RepoKey = 'mmm-red-linked'; State = $NightlyState::Red; IsLastResultRed = $true
        LastRunAt = $now.AddHours(-2); RedStreak = [TimeSpan]::FromHours(52)
        TicketId = 'MMM-0012'; Failures = [string[]]@('Suite.One.TestA', 'Suite.Two.TestB')
    }
    $rowRedUnlinked = [PQShell.Modern.Health.NightlyProjectRow]@{
        RepoKey = 'zzz-red-unlinked'; State = $NightlyState::Red; IsLastResultRed = $true
        LastRunAt = $now.AddHours(-3); RedStreak = [TimeSpan]::FromHours(5)
        Failures = [string[]]@('Suite.Three.TestC')
    }
    $matrixCtrl.UpdateRows([PQShell.Modern.Health.NightlyProjectRow[]]@($rowGreen, $rowRedUnlinked, $rowRedLinked))

    $expandedOk = $matrixCtrl.ToggleExpand('mmm-red-linked')
    $copiedOk = $matrixCtrl.CopyFailures('mmm-red-linked')
    $openOk = $matrixCtrl.OpenLinkedTicket('mmm-red-linked')
    $draftOk = $matrixCtrl.DraftBugTicket('zzz-red-unlinked')
    $fixOk = $matrixCtrl.StartFixSession('mmm-red-linked')
    $trigOk = $matrixCtrl.TriggerNightlyCheck('zzz-red-unlinked')
    Assert-Check '18.1 NightlyMatrix orders red first, projects streak/ticket, expands failures, and routes all actions' (
        $matrixCtrl.Rows.Count -eq 3 -and
        $matrixCtrl.Rows[0].RepoKey -ceq 'mmm-red-linked' -and
        $matrixCtrl.Rows[1].RepoKey -ceq 'zzz-red-unlinked' -and
        $matrixCtrl.Rows[2].RepoKey -ceq 'aaa-green' -and
        $matrixCtrl.Rows[0].RedStreakText -ceq 'red for 2d 4h' -and
        $matrixCtrl.Rows[0].HasLinkedTicket -and
        $matrixCtrl.Rows[0].CanOpenLinkedTicket -and
        -not $matrixCtrl.Rows[0].CanDraftBugTicket -and
        -not $matrixCtrl.Rows[1].HasLinkedTicket -and
        $matrixCtrl.Rows[1].CanDraftBugTicket -and
        $expandedOk -and $matrixCtrl.Rows[0].IsExpanded -and
        $copiedOk -and $copiedTexts[0].Contains('Suite.One.TestA') -and $copiedTexts[0].Contains('Suite.Two.TestB') -and
        $openOk.Handled -and $draftOk.Handled -and $fixOk.Handled -and $trigOk.Handled -and
        ($matrixEvents -contains 'open:mmm-red-linked:MMM-0012') -and
        ($matrixEvents -contains 'fix:FixNightlyFailure:mmm-red-linked') -and
        ($matrixEvents -contains 'trigger:zzz-red-unlinked') -and
        (@($matrixEvents | Where-Object { $_ -like 'draft:zzz-red-unlinked:bugfix-*' }).Count -eq 1)
    ) "events=$($matrixEvents -join ',')"

    # ---- 19: DailyWatchFeedController banner, chips, snooze, 6 groups, external strip (CANONR-1041) ----
    $c19Dir = New-ScratchDir 'case19-feed-ui'
    $t19 = [DateTimeOffset]::Parse('2026-12-25T15:00:00+01:00', [Globalization.CultureInfo]::InvariantCulture)
    Write-Utf8 (Join-Path $c19Dir 'nightly.json') (@{
        version = 1; watch = @{}
        rows = @{
            'alpha-app' = @{ state = 'red'; at = $t19.AddHours(-2).ToString('o'); redSince = $t19.AddHours(-50).ToString('o'); failures = @('Alpha.Fail1') }
            'beta-tool' = @{ state = 'green'; at = $t19.AddHours(-1).ToString('o') }
        }
    } | ConvertTo-Json -Depth 6)
    Write-Utf8 (Join-Path $c19Dir 'daily-watch-run.json') (@{
        schema = 1; date = '2026-12-24'
        startedAt = $t19.AddHours(-29).ToString('o')
        finishedAt = $t19.AddHours(-28).ToString('o')
        parts = @{
            play = @{ status = 'ok'; reason = '' }
            forums = @{ status = 'partial'; reason = 'timeout on page 2' }
        }
        open = @(
            @{ key = 'alpha-app|Alpha ready'; section = 'publish'; firstSeen = '2026-12-25'; new = $true }
            @{ key = 'beta-tool|beta-tool on winget'; section = 'stuck'; firstSeen = '2026-12-13'; new = $false }
            @{ key = 'alpha-app|Alpha crash'; section = 'crash'; firstSeen = '2026-12-13'; new = $false }
            @{ key = 'gamma-app|Gamma review by Alex'; section = 'answer'; firstSeen = '2026-12-24'; new = $false }
            @{ key = 'delta-web|Delta forum due'; section = 'forum-due'; firstSeen = '2026-12-20'; new = $false }
            @{ key = 'epsilon-app|Epsilon topic 7'; section = 'answer'; firstSeen = '2026-12-23'; new = $false }
        )
    } | ConvertTo-Json -Depth 8)
    Write-Utf8 (Join-Path $c19Dir 'daily-watch-report.md') @'
# Daily watch

## Ready to publish - needs your button

- **NEW** **Alpha ready** - Ready on Google Play (since 2026-12-25) [open](https://play.google.com/console)

## Stuck - needs a decision or a fix

- **beta-tool on winget** - waits for the store for 12 days (since 2026-12-13) [open](https://github.com/microsoft/winget-pkgs/pull/101)

## Waiting for an answer

- **Gamma review by Alex** - 2 stars on Google Play: 'Crash' (since 2026-12-24) [open](https://play.google.com/console/reviews)
- **Epsilon topic 7** - Question about export (since 2026-12-23) [open](javascript:alert(1))
  - draft, not checked against the product: Export is under File.
'@
    Write-Utf8 (Join-Path $c19Dir 'daily-watch-state.json') (@{ checkedDate = '2026-12-24'; alerts = @() } | ConvertTo-Json -Depth 6)
    Write-Utf8 (Join-Path $c19Dir 'outreach-registry.json') (@{ schema = '1'; records = @() } | ConvertTo-Json -Depth 6)

    $feedEvents = [Collections.Generic.List[string]]::new()
    $feedHooks = [PQShell.Modern.Health.HealthNavigationHooks]@{
        UseDefaultShellUrlOpener = $false
        OpenDraftSpecDialogHandler = [Func[PQShell.Modern.Data.DraftSpecRequest, PQShell.Modern.Health.HealthHookResult]]{
            param($d) $feedEvents.Add("bug:$($d.ProjectKey)"); return $HookResultType::Success('bug ok')
        }
        LaunchAiSessionHandler = [Func[PQShell.Modern.Health.HealthAiSessionRequest, PQShell.Modern.Health.HealthHookResult]]{
            param($s) $feedEvents.Add("reply:$($s.DraftOnly):$($s.ForbidAutoPost)"); return $HookResultType::Success('reply ok')
        }
        OpenExternalUrlHandler = [Func[string, PQShell.Modern.Health.HealthHookResult]]{
            param($u) $feedEvents.Add("url:$u"); return $HookResultType::Success('url ok')
        }
    }
    $coord19 = $CoordinatorType::new($c19Dir)
    try {
        $null = $coord19.RefreshIfChanged($t19)
        $bridge19 = $BridgeType::new($coord19, $feedHooks, $null, $null, $c19Dir, $null, [Func[DateTimeOffset]]{ return $t19 })
        $feedCtrl = [PQShell.Modern.Health.DailyWatchFeedController]::new($coord19, $bridge19, $null, $null, [Func[DateTimeOffset]]{ return $t19 })
        $feedCtrl.UpdateState($coord19.CurrentSnapshot, $coord19.CurrentSnoozeState, $t19)

        $crashCardVm = @($feedCtrl.VisibleCards | Where-Object { $_.Category -eq $AlertCategory::StoreCrashesAnrs })[0]
        $mentionVm = @($feedCtrl.VisibleCards | Where-Object { $_.Category -eq $AlertCategory::CommunityMentions })[0]
        $pubVm = @($feedCtrl.VisibleCards | Where-Object { $_.Category -eq $AlertCategory::ReadyToPublish })[0]
        $bannerText = ($feedCtrl.Banner.Entries | ForEach-Object { $_.DisplayLine }) -join ' | '
        Assert-Check '19.1 Banner shows overdue + unreadable gaps and all 6 groups render age/NEW/strip' (
            $feedCtrl.Banner.IsVisible -and
            $feedCtrl.Banner.OverdueLine.Contains('28h') -and
            $feedCtrl.Banner.ReassuranceLine.Contains('zero alerts') -and
            $bannerText.Contains('forums') -and
            $feedCtrl.Groups.Count -eq 6 -and
            $feedCtrl.StuckExternalWaitStrip.IsVisible -and
            $feedCtrl.StuckExternalWaitStrip.Count -eq 1 -and
            $crashCardVm.AgeText -ceq 'first seen 12 days ago' -and
            $pubVm.IsNewToday -and $pubVm.NewBadgeText -ceq '[NEW]' -and
            -not $mentionVm.HasValidSourceUrl
        ) "banner=$bannerText overdue=$($feedCtrl.Banner.OverdueLine)"

        $draftBugRes = $feedCtrl.DraftBugTicket($crashCardVm.DedupKey)
        $draftReplyRes = $feedCtrl.DraftReplyInAiSession($mentionVm.DedupKey)
        $badUrlRes = $feedCtrl.OpenSourcePage($mentionVm.DedupKey)
        $goodUrlRes = $feedCtrl.OpenSourcePage($pubVm.DedupKey)
        Assert-Check '19.2 Action Bridge wires bug draft, draft-only reply, and URL allowlist rejection' (
            $draftBugRes.Handled -and $draftReplyRes.Handled -and
            $badUrlRes.Rejected -and $goodUrlRes.Handled -and
            ($feedEvents -contains 'bug:alpha-app') -and
            ($feedEvents -contains 'reply:True:True') -and
            ($feedEvents -contains 'url:https://play.google.com/console')
        ) "events=$($feedEvents -join ',')"

        # Snooze hides item behind Snoozed (1) chip; Unsnooze restores it.
        $null = $feedCtrl.SnoozeCard($crashCardVm.DedupKey, $t19)
        $snoozeChip = @($feedCtrl.FilterChips | Where-Object { $_.Id -ceq 'snoozed' })[0]
        $hiddenByDefault = -not (@($feedCtrl.VisibleCards | ForEach-Object { $_.DedupKey }) -contains $crashCardVm.DedupKey)
        $feedCtrl.SetFilterMode($FilterMode::ShowSnoozed)
        $shownInSnoozed = (@($feedCtrl.VisibleCards | ForEach-Object { $_.DedupKey }) -contains $crashCardVm.DedupKey)
        $null = $feedCtrl.UnsnoozeCard($crashCardVm.DedupKey, $t19)
        $feedCtrl.SetFilterMode($FilterMode::All)
        $restoredAfterUnsnooze = (@($feedCtrl.VisibleCards | ForEach-Object { $_.DedupKey }) -contains $crashCardVm.DedupKey)

        # Single-project selector and Critical only chips.
        $feedCtrl.SelectProject('alpha-app')
        $allAlpha = (@($feedCtrl.VisibleCards | Where-Object { $_.RepoKey -cne 'alpha-app' }).Count -eq 0) -and $feedCtrl.VisibleCards.Count -ge 2
        $feedCtrl.ClearFilters()
        $feedCtrl.SetFilterMode($FilterMode::NewToday)
        $onlyNew = ($feedCtrl.VisibleCards.Count -eq 1 -and $feedCtrl.VisibleCards[0].IsNewToday)
        $feedCtrl.SetFilterMode($FilterMode::CriticalOnly)
        $onlyCrit = ($feedCtrl.VisibleCards.Count -ge 1 -and @($feedCtrl.VisibleCards | Where-Object { $_.Card.Severity -ne $AlertSeverity::Critical }).Count -eq 0)
        Assert-Check '19.3 Filter chips (Snoozed (N), Critical only, New today, single project) and Unsnooze work' (
            $snoozeChip.Label -ceq 'Snoozed (1)' -and $hiddenByDefault -and $shownInSnoozed -and $restoredAfterUnsnooze -and
            $allAlpha -and $onlyNew -and $onlyCrit
        )

        # Zero alerts with unreadable source MUST show non-misleading empty state message.
        $emptySnap = $SnapshotType::Combine(
            $c19Dir,
            [PQShell.Modern.Health.NightlyStateSnapshot]::new(),
            [PQShell.Modern.Health.DailyWatchFeedSnapshot]@{
                Freshness = [PQShell.Modern.Health.DailyWatchFreshness]@{ IsMissingRecord = $true }
                UnreadableSources = [PQShell.Modern.Health.UnreadableSourceItem[]]@(
                    [PQShell.Modern.Health.UnreadableSourceItem]@{ SourceKey = 'part:play'; SourceName = 'Play Console'; Status = $SourceStatus::Unavailable; Reason = 'sign-in expired' }
                )
            },
            $t19)
        $feedCtrl.ClearFilters()
        $feedCtrl.UpdateState($emptySnap, [PQShell.Modern.Health.HealthSnoozeState]::Empty, $t19)
        Assert-Check '19.4 Zero alerts with unreadable source warns explicitly instead of claiming clear' (
            $feedCtrl.VisibleCards.Count -eq 0 -and
            $feedCtrl.Banner.IsVisible -and
            $feedCtrl.EmptyStateMessage.Contains('could not be read')
        ) "empty=$($feedCtrl.EmptyStateMessage)"

        # ---- 20: HealthHubViewController composite header, filter sync & live refresh (CANONR-1041) ----
        $stub20 = [PQShell.Modern.Health.Tests.StubDailyWatchRunner]::new()
        $stub20.OutputToReturn = 'Daily watch refreshed cleanly'
        $stub20.OnExecute = [Action[PQShell.Modern.Health.DailyWatchProcessRequest, Action[PQShell.Modern.Health.DailyWatchRunProgress]]]{
            param($req, $onProg)
            if ($null -ne $onProg) {
                $onProg.Invoke([PQShell.Modern.Health.DailyWatchRunProgress]@{
                    Timestamp = $t19; Phase = 'running'; Message = 'Refreshing channels..'
                })
            }
            Write-Utf8 (Join-Path $c19Dir 'daily-watch-run.json') (@{
                schema = 1; date = '2026-12-25'
                finishedAt = $t19.AddMinutes(-2).ToString('o')
                parts = @{ play = @{ status = 'ok'; reason = '' } }
                open = @()
            } | ConvertTo-Json -Depth 6)
        }
        $bridge20 = $BridgeType::new($coord19, $feedHooks, $stub20, (Join-Path $c19Dir 'daily-watch.ps1'), $c19Dir, [PQShell.Modern.Health.DailyWatchRunOptions]::Default, [Func[DateTimeOffset]]{ return $t19 })
        $hubCtrl = [PQShell.Modern.Health.HealthHubViewController]::new($coord19, $bridge20, $null, $null, [Func[DateTimeOffset]]{ return $t19 })
        try {
            $hadOverdueBefore = $hubCtrl.Banner.IsVisible
            $hubCtrl.Feed.SelectProject('alpha-app')
            $matrixFilteredOk = ($hubCtrl.Matrix.Rows.Count -eq 1 -and $hubCtrl.Matrix.Rows[0].RepoKey -ceq 'alpha-app')
            $hubCtrl.Feed.ClearFilters()
            $matrixUnfilteredOk = ($hubCtrl.Matrix.Rows.Count -eq 2)

            $refresh20 = $hubCtrl.RunDailyWatchNowAsync().GetAwaiter().GetResult()
            Assert-Check '20.1 HealthHubViewController syncs filters across Matrix+Feed and clears overdue banner on refresh' (
                $hadOverdueBefore -and
                $matrixFilteredOk -and
                $matrixUnfilteredOk -and
                $refresh20.Success -and
                $refresh20.CoordinatorRefreshed -and
                -not $hubCtrl.IsDailyWatchRunning -and
                -not $hubCtrl.Banner.IsVisible -and
                $hubCtrl.LastCheckedText.Contains('2026-12-25 14:58') -and
                $hubCtrl.ActionableSummaryText -ceq '2 actionable' -and
                $coord19.CurrentBadge.RedNightlyCount -eq 1 -and
                $coord19.CurrentBadge.ActiveUnrepliedReviewCount -eq 1
            ) "checked=$($hubCtrl.LastCheckedText) summary=$($hubCtrl.ActionableSummaryText) banner=$($hubCtrl.Banner.IsVisible)"
        }
        finally {
            $hubCtrl.Dispose()
        }
    }
    finally {
        $coord19.Dispose()
    }

    # ---- 21: HealthHubBadgeFormatter, live SetHooks, and HealthHubPanelModule contract (CANONR-1042) ----
    $BadgeFormatter = [PQShell.Modern.Health.HealthHubBadgeFormatter]
    $BadgeSummaryType = [PQShell.Modern.Health.HealthBadgeSummary]
    $VisualToneType = [PQShell.Modern.Health.HealthBadgeVisualTone]

    $clearSnap = $BadgeFormatter::Format($BadgeSummaryType::Empty)
    $gapOnlySnap = $BadgeFormatter::Format([PQShell.Modern.Health.HealthBadgeSummary]@{ UnreadableSourceCount = 2; StuckExternalWaitCount = 3 })
    $reviewSnap = $BadgeFormatter::Format([PQShell.Modern.Health.HealthBadgeSummary]@{ ActiveUnrepliedReviewCount = 1; StuckExternalWaitCount = 4 })
    $overdueSnap = $BadgeFormatter::Format([PQShell.Modern.Health.HealthBadgeSummary]@{ IsDailyWatchOverdue = $true; StuckExternalWaitCount = 2 })
    $dangerSnap = $BadgeFormatter::Format([PQShell.Modern.Health.HealthBadgeSummary]@{ RedNightlyCount = 1; ActiveStoreCrashCount = 2; ActiveUnrepliedReviewCount = 1; IsDailyWatchOverdue = $true; StuckExternalWaitCount = 5; UnreadableSourceCount = 1 })

    Assert-Check '21.1 HealthHubBadgeFormatter formats Clear/Gap/Warning/Danger and excludes stuck external waits' (
        $clearSnap.NavBadgeText -ceq '' -and $clearSnap.StatusSegmentText -ceq 'Health: Clear' -and $clearSnap.VisualTone -eq $VisualToneType::Neutral -and
        $gapOnlySnap.NavBadgeText -ceq '!' -and $gapOnlySnap.StatusSegmentText -ceq 'Health: 0 actionable (2 gap)' -and $gapOnlySnap.VisualTone -eq $VisualToneType::Warning -and
        $reviewSnap.PrimaryActionableCount -eq 1 -and $reviewSnap.NavBadgeText -ceq '1' -and $reviewSnap.VisualTone -eq $VisualToneType::Warning -and $reviewSnap.StuckExternalWaitCount -eq 4 -and
        $overdueSnap.PrimaryActionableCount -eq 1 -and $overdueSnap.NavBadgeText -ceq '1' -and $overdueSnap.VisualTone -eq $VisualToneType::Warning -and
        $dangerSnap.PrimaryActionableCount -eq 5 -and $dangerSnap.NavBadgeText -ceq '5' -and $dangerSnap.StatusSegmentText -ceq 'Health: 5 actionable (1 gap)' -and $dangerSnap.VisualTone -eq $VisualToneType::Danger
    ) "clear=$($clearSnap.StatusSegmentText) gap=$($gapOnlySnap.StatusSegmentText) danger=$($dangerSnap.StatusSegmentText)"

    $swapBridge = $BridgeType::new($null, [PQShell.Modern.Health.HealthNavigationHooks]::Empty, $null, $null, $scratch, $null, $null)
    $beforeSwap = $swapBridge.Hooks.CanOpenDraftSpecDialog
    $swappedHits = 0
    $swapBridge.SetHooks([PQShell.Modern.Health.HealthNavigationHooks]@{
        UseDefaultShellUrlOpener = $false
        OpenDraftSpecDialogHandler = [Func[PQShell.Modern.Data.DraftSpecRequest, PQShell.Modern.Health.HealthHookResult]]{
            param($d) $script:swappedHits++; return $HookResultType::Success('swapped ok')
        }
    })
    $afterSwap = $swapBridge.Hooks.CanOpenDraftSpecDialog
    $swapRes = $swapBridge.OpenDraftBugTicket([PQShell.Modern.Health.NightlyProjectRow]@{ RepoKey = 'alpha'; State = $NightlyState::Red })
    Assert-Check '21.2 HealthActionBridgeService.SetHooks updates live delegates cleanly' (
        -not $beforeSwap -and $afterSwap -and $swapRes.Handled -and $script:swappedHits -eq 1
    )

    $panelModSrc = [IO.File]::ReadAllText((Join-Path $srcDir 'HealthHubPanelModule.cs'))
    $panelMissing = @()
    foreach ($tok in @(
        'class HealthHubPanelModule : IPqPanelModule, IDisposable',
        'PqModuleHostMode.TearOffWindow',
        'WindowKind.SinglePage',
        'Modal = false',
        'HelpSurface = HelpTopicKey',
        'HelpId = HelpTopicKey',
        'public IHealthHubFeed Feed',
        'SetNavigationHooks(',
        'Portfolio Health Hub',
        'Providers & Limits',
        'Run Daily Watch Now',
        'CreateProvidersTableHost',
        'No providers configured',
        'HealthHubSettingsChanged',
        'SetHealthHubViewMode',
        'SetHealthHubFilter'
    )) {
        if (-not $panelModSrc.Contains($tok)) { $panelMissing += $tok }
    }
    Assert-Check '21.3 HealthHubPanelModule implements tab, tear-off, view switch, providers table, and state wiring' ($panelMissing.Count -eq 0) ($panelMissing -join ',')
}
finally {
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$clock.Stop()
$passed = $script:cases - $script:failed
"pqshell-health-hub: $script:cases case(s), $passed passed, $script:failed failed, $($clock.Elapsed.TotalSeconds.ToString('0.00', [Globalization.CultureInfo]::InvariantCulture)) s"
exit $(if ($script:failed -gt 0) { 1 } else { 0 })
