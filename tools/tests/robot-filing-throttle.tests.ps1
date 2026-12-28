#requires -Version 7.0
<#  Fast suite for TASK-FLOW 0.96 section 71 & EVENTS.md section 32: the shared robot filing throttle
    gate across Test-RobotFilingAllowed, insert.ps1, capture-draft.ps1 (single + batch), and
    spec-draft.ps1 (single, batch, project-owned capture override, and campaign -Parent).
    Creates throwaway repositories and a throwaway portfolio root under the system temp directory;
    nothing in the checkout is modified. Exit 0 on all PASS, 1 on any failure.
    Run:  pwsh -NoProfile -File tools/tests/robot-filing-throttle.tests.ps1 [-KeepScratch] #>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$Harness = Join-Path $RepoRoot 'tools\harness'
$InsertScript = Join-Path $Harness 'spec_catalog\insert.ps1'
$CaptureScript = Join-Path $Harness 'spec_catalog\capture-draft.ps1'
$SpecDraftScript = Join-Path $Harness 'portfolio\spec-draft.ps1'

. (Join-Path $Harness 'spec_catalog\_robot-throttle.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-True([bool]$Condition, [string]$What) {
    if (-not $Condition) { throw "Assertion failed: $What" }
}
function Assert-Equal($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    $cw = [Diagnostics.Stopwatch]::StartNew()
    try { & $Body; $cw.Stop(); $script:passed++; Write-Host ("PASS ({0:0.00}s)" -f $cw.Elapsed.TotalSeconds) -ForegroundColor Green }
    catch { $cw.Stop(); $script:failed++; Write-Host ("FAIL ({0:0.00}s)" -f $cw.Elapsed.TotalSeconds) -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$envNames = @(
    'SZA_PROJECT_ROOT', 'SZA_PORTFOLIO_ROOT', 'SZA_PQ_NO_PROJECTION', 'SZA_SKIP_RELEASE_QUEUE',
    'SZA_TICKET_SOURCE', 'SZA_PASS_TICKET', 'SZA_PQ_IN_SYNC', 'SZA_ROBOT_THROTTLE_GUARD',
    'SZA_PQ_SCRIPT', 'SZA_PROFILE_PATH', 'SZA_SPEC_CATALOG_DIR'
)
$savedEnv = @{}
foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n) }

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('robot-throttle-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$today = (Get-Date).ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)
$tomorrow = (Get-Date).AddDays(1).ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)
$twoDaysAgo = (Get-Date).AddDays(-2).ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)
$fourDaysAgo = (Get-Date).AddDays(-4).ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)

function Reset-TestEnv([string]$RepoPath, [string]$PortfolioPath, [string]$Source = 'robot', [string]$Origin = 'CANONR-9000') {
    foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $null) }
    $env:SZA_PROJECT_ROOT = $RepoPath
    $env:SZA_PORTFOLIO_ROOT = $PortfolioPath
    $env:SZA_PQ_NO_PROJECTION = '1'
    $env:SZA_SKIP_RELEASE_QUEUE = '1'
    if ($Source -ne '') { $env:SZA_TICKET_SOURCE = $Source }
    if ($Origin -ne '') { $env:SZA_PASS_TICKET = $Origin }
}

function New-Fixture([string]$Name, [hashtable]$RobotFiling = $null, [object[]]$LedgerRows = @(), [object[]]$ArchiveRows = @(), [string]$OwnCaptureBody = '') {
    $caseDir = Join-Path $scratch $Name
    $repo = Join-Path $caseDir 'repo'
    $port = Join-Path $caseDir 'portfolio'
    [void][IO.Directory]::CreateDirectory((Join-Path $repo 'PLAN'))
    [void][IO.Directory]::CreateDirectory($port)
    [IO.File]::WriteAllText((Join-Path $repo '.sza-profile.json'), '{"schemaVersion":"1.0"}', [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $repo '.sza-canon.json'), '{"schemaVersion":"1.0","role":"product"}', [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN\TICKET_TEMPLATE.md'), "# {{ID}}_{{SLUG}}`n`n**Status:** Draft`n**Complexity:** {{COMPLEXITY}}`n`n## 0. Request`n`n{{TEXT}}`n", [Text.UTF8Encoding]::new($false))
    $ledgerText = if ($LedgerRows.Count) { ((@($LedgerRows) | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n" } else { '' }
    $archiveText = if ($ArchiveRows.Count) { ((@($ArchiveRows) | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n" } else { '' }
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN\spec-catalog.jsonl'), $ledgerText, [Text.UTF8Encoding]::new($false))
    if ($ArchiveRows.Count) {
        [IO.File]::WriteAllText((Join-Path $repo 'PLAN\spec-catalog-archive.jsonl'), $archiveText, [Text.UTF8Encoding]::new($false))
    }
    $reg = [ordered]@{
        schemaVersion = '1.0'
        repos = @([ordered]@{ key = 'demo'; path = $repo; enabled = $true })
    }
    if ($null -ne $RobotFiling) { $reg['robotFiling'] = $RobotFiling }
    [IO.File]::WriteAllText((Join-Path $port 'repos.json'), ($reg | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    if ($OwnCaptureBody -ne '') {
        $ownDir = Join-Path $repo 'scripts\utils'
        $null = New-Item -ItemType Directory -Force -Path $ownDir
        [IO.File]::WriteAllText((Join-Path $ownDir 'capture-draft.ps1'), $OwnCaptureBody, [Text.UTF8Encoding]::new($false))
    }
    return [pscustomobject]@{ Dir = $caseDir; Repo = $repo; Portfolio = $port }
}

function Read-LedgerRows([string]$RepoPath) {
    $path = Join-Path $RepoPath 'PLAN\spec-catalog.jsonl'
    if (-not [IO.File]::Exists($path)) { return @() }
    return @([IO.File]::ReadAllLines($path) | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json -DateKind String })
}

function Read-ThrottleEvents([string]$PortfolioPath) {
    $logDir = Join-Path $PortfolioPath 'log'
    if (-not [IO.Directory]::Exists($logDir)) { return @() }
    $events = New-Object System.Collections.Generic.List[object]
    foreach ($f in [IO.Directory]::GetFiles($logDir, 'events-*.jsonl')) {
        foreach ($line in [IO.File]::ReadAllLines($f)) {
            if (-not $line.Trim()) { continue }
            $o = $line | ConvertFrom-Json -DateKind String
            if ($o.ev -ceq 'intake.robotThrottle') { $events.Add($o) }
        }
    }
    return $events.ToArray()
}

function Invoke-Script([string]$Script, [hashtable]$Params) {
    $global:LASTEXITCODE = 0
    $out = & {
        Set-StrictMode -Off
        $global:LASTEXITCODE = 0
        & $Script @Params *>&1
    }
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = (($out | ForEach-Object { "$_" }) -join "`n") }
}

function New-Row([string]$Id, [string]$Source = 'robot', [string]$Status = 'Draft', [string]$Created = $today, [string]$Updated = $today, [string]$Origin = 'CANONR-9000', [string]$Kind = 'finding', [string]$CriticalDefect = '') {
    $r = [ordered]@{ id = $Id; name = "n-$Id".ToLowerInvariant(); status = $Status; priority = 50; file = "PLAN/${Id}_n.md"; created = $Created; updated = "$Updated 10:00"; source = $Source }
    if ($Origin -ne '') { $r['origin'] = $Origin }
    if ($Kind -ne '') { $r['kind'] = $Kind }
    if ($CriticalDefect -ne '') { $r['criticalDefect'] = $CriticalDefect }
    return $r
}

try {
    Run-Case 'growing blocks finding with exit 4 and allocates no id/file (insert.ps1)' {
        $fx = New-Fixture 'growing-insert' -LedgerRows @((New-Row 'S0001' -Source 'owner' -Origin '' -Kind 'owner'))
        Reset-TestEnv $fx.Repo $fx.Portfolio 'robot' 'PASS-1'
        $res = Invoke-Script $InsertScript @{ Name = 'blocked-finding'; Slug = 'blocked-finding' }
        Assert-Equal $res.Code 4 "insert should exit 4 ($($res.Text))"
        Assert-True ($res.Text -match 'growing') 'diagnostic names growing state'
        Assert-True ($res.Text -match 'created 1.*finished 0') 'diagnostic names created and finished'
        Assert-True ($res.Text -match 'threshold 0') 'diagnostic names threshold'
        Assert-True ($res.Text -match 'per-pass cap of 0') 'diagnostic names active cap'
        Assert-True ($res.Text -match '-CriticalDefect data-loss\|build-break') 'diagnostic names CriticalDefect override'
        Assert-Equal (Read-LedgerRows $fx.Repo).Count 1 'no ledger row allocated'
        $evs = @(Read-ThrottleEvents $fx.Portfolio)
        Assert-Equal $evs.Count 1 'one throttle event emitted'
        Assert-Equal $evs[0].d.action 'throttled' 'event action throttled'
        Assert-Equal $evs[0].d.reason 'perPass' 'event reason perPass'
        Assert-Equal $evs[0].d.repo 'demo' 'event repo key'
        Assert-Equal $evs[0].d.origin 'PASS-1' 'event origin'
        Assert-Equal $evs[0].d.state 'growing' 'event state'
        Assert-Equal $evs[0].d.cap 0 'event cap'
        Assert-Equal $evs[0].d.count 0 'event count'
    }

    Run-Case 'shrinking allows up to shrinkingMaxPerPass then blocks with exit 4' {
        $rows = @(
            (New-Row 'S0001' -Source 'owner' -Status 'Verified' -Created $fourDaysAgo -Updated $today -Origin '' -Kind 'owner')
            (New-Row 'S0002' -Source 'owner' -Status 'Verified' -Created $fourDaysAgo -Updated $today -Origin '' -Kind 'owner')
            (New-Row 'S0003' -Source 'owner' -Status 'Verified' -Created $fourDaysAgo -Updated $today -Origin '' -Kind 'owner')
            (New-Row 'S0004' -Source 'robot' -Status 'Verified' -Created $today -Updated $today -Origin 'PASS-A' -Kind 'finding')
        )
        $fx = New-Fixture 'shrinking-per-pass' -LedgerRows $rows
        Reset-TestEnv $fx.Repo $fx.Portfolio 'robot' 'PASS-A'
        $r2 = Invoke-Script $InsertScript @{ Name = 'f2'; Slug = 'f2' }
        Assert-Equal $r2.Code 0 "second finding allowed ($($r2.Text))"
        $r3 = Invoke-Script $InsertScript @{ Name = 'f3'; Slug = 'f3' }
        Assert-Equal $r3.Code 4 "third finding refused ($($r3.Text))"
        Assert-True ($r3.Text -match 'shrinking' -and $r3.Text -match '2 robot filing\(s\) already counted against the per-pass cap of 2') 'diagnostic reports per-pass cap of 2'
        Assert-Equal (Read-LedgerRows $fx.Repo).Count 5 'only one new finding inserted'
    }

    Run-Case 'daily cap enforced across origins and missing origins group together' {
        $rows = @(
            (New-Row 'S0001' -Source 'robot' -Status 'Verified' -Origin 'PASS-1')
            (New-Row 'S0002' -Source 'robot' -Status 'Verified' -Origin 'PASS-2')
            (New-Row 'S0003' -Source 'robot' -Status 'Verified' -Origin 'PASS-3')
            (New-Row 'S0004' -Source 'owner' -Status 'Verified' -Origin '' -Kind 'owner')
        )
        $fx = New-Fixture 'daily-and-missing-origin' -RobotFiling @{ shrinkingMaxPerPass = 2; shrinkingDailyCap = 3 } -LedgerRows $rows
        Reset-TestEnv $fx.Repo $fx.Portfolio 'robot' 'PASS-4'
        $gate = Test-RobotFilingAllowed -RepoRoot $fx.Repo -FollowUpKind 'finding' -RepoKey 'demo'
        Assert-Equal $gate.Allowed $false 'daily cap blocks fourth filing from new origin'
        Assert-Equal $gate.Reason 'daily' 'daily refusal reason'
        Assert-Equal $gate.Cap 3 'daily cap value'
        Assert-Equal $gate.Count 3 'daily count value'

        $rows2 = @(
            (New-Row 'S0001' -Source 'robot' -Status 'Verified' -Origin '')
            (New-Row 'S0002' -Source 'owner' -Status 'Verified' -Origin '' -Kind 'owner')
        )
        $fx2 = New-Fixture 'missing-origin' -RobotFiling @{ shrinkingMaxPerPass = 1; shrinkingDailyCap = 10 } -LedgerRows $rows2
        Reset-TestEnv $fx2.Repo $fx2.Portfolio 'robot' ''
        $gate2 = Test-RobotFilingAllowed -RepoRoot $fx2.Repo -FollowUpKind 'finding' -RepoKey 'demo'
        Assert-Equal $gate2.Allowed $false 'missing origins group together under per-pass cap'
        Assert-Equal $gate2.Reason 'perPass' 'missing origin triggers perPass'
        Assert-Equal $gate2.Count 1 'missing origin count is 1'
    }

    Run-Case 'custom growthThresholdPerDay, windowDays, dedup overlap, and future date ignored' {
        # windowDays=2: 3 created (S0001, S0002 today; S0004 tomorrow), 1 finished (S0005 updated today, created 2 days ago).
        # net = 3 - 1 = 2, netPerDay = 1.0 == threshold 1.0 -> shrinking (equality). S0004 (tomorrow) must not count
        # toward today's per-pass count, and archived duplicate S0002 must not double-count.
        $rows = @(
            (New-Row 'S0001' -Source 'owner' -Status 'Draft' -Origin '' -Kind 'owner')
            (New-Row 'S0002' -Source 'robot' -Status 'Draft' -Origin 'PASS-X')
            (New-Row 'S0003' -Source 'robot' -Status 'Draft' -Created $twoDaysAgo -Updated $twoDaysAgo -Origin 'PASS-X')
            (New-Row 'S0004' -Source 'robot' -Status 'Draft' -Created $tomorrow -Updated $tomorrow -Origin 'PASS-X')
            (New-Row 'S0005' -Source 'owner' -Status 'Verified' -Created $twoDaysAgo -Updated $today -Origin '' -Kind 'owner')
        )
        # Same id S0002 in archive must not double-count.
        $archive = @(
            (New-Row 'S0002' -Source 'robot' -Status 'Archived' -Origin 'PASS-X')
        )
        $fx = New-Fixture 'custom-window-dedup' -RobotFiling @{ windowDays = 2; growthThresholdPerDay = 1; shrinkingMaxPerPass = 2; shrinkingDailyCap = 5 } -LedgerRows $rows -ArchiveRows $archive
        Reset-TestEnv $fx.Repo $fx.Portfolio 'robot' 'PASS-X'
        $gate = Test-RobotFilingAllowed -RepoRoot $fx.Repo -FollowUpKind 'finding' -RepoKey 'demo'
        Assert-Equal $gate.Allowed $true "dedup + window + equality + future ignored allows 2nd finding ($($gate.Diagnostic))"
        Assert-Equal $gate.State 'shrinking' 'threshold equality stays shrinking'
        Assert-Equal $gate.NetPerDay 1 'netPerDay is 1'
    }

    Run-Case 'CriticalDefect data-loss and build-break bypass throttle and consume no finding budget' {
        $fx = New-Fixture 'critical-exempt' -LedgerRows @((New-Row 'S0001' -Source 'owner' -Origin '' -Kind 'owner'))
        Reset-TestEnv $fx.Repo $fx.Portfolio 'robot' 'PASS-C'
        $r1 = Invoke-Script $InsertScript @{ Name = 'crit-dl'; Slug = 'crit-dl'; CriticalDefect = 'data-loss' }
        $g2 = Test-RobotFilingAllowed -RepoRoot $fx.Repo -FollowUpKind 'finding' -CriticalDefect 'build-break' -RepoKey 'demo'
        Assert-Equal $r1.Code 0 "data-loss allowed ($($r1.Text))"
        Assert-Equal $g2.Allowed $true 'build-break allowed'
        $rows = @(Read-LedgerRows $fx.Repo)
        Assert-Equal ($rows | Where-Object name -eq 'crit-dl').criticalDefect 'data-loss' 'data-loss recorded'
        $evs = @(Read-ThrottleEvents $fx.Portfolio)
        Assert-Equal $evs.Count 2 'two exempt events written'
        Assert-Equal $evs[0].d.action 'exempt' 'first exempt action'
        Assert-Equal $evs[0].d.reason 'data-loss' 'first exempt reason'
        Assert-Equal $evs[0].d.cap 0 'exempt cap is 0'
        Assert-Equal $evs[0].d.count 0 'exempt count is 0'
        Assert-Equal $evs[0].d.state 'growing' 'exempt records queue state'
        Assert-Equal $evs[1].d.reason 'build-break' 'second exempt reason'

        # Verify exempt rows do not consume shrinking finding budget.
        $fx2 = New-Fixture 'critical-budget' -RobotFiling @{ shrinkingMaxPerPass = 1; shrinkingDailyCap = 1 } -LedgerRows @(
            (New-Row 'S0001' -Source 'robot' -Status 'Verified' -Origin 'PASS-C' -CriticalDefect 'data-loss')
            (New-Row 'S0002' -Source 'owner' -Status 'Verified' -Origin '' -Kind 'owner')
        )
        Reset-TestEnv $fx2.Repo $fx2.Portfolio 'robot' 'PASS-C'
        $gate = Test-RobotFilingAllowed -RepoRoot $fx2.Repo -FollowUpKind 'finding' -RepoKey 'demo'
        Assert-Equal $gate.Allowed $true 'exempt row excluded from finding count'
    }

    Run-Case 'FollowUpKind split has separate cap when positive and shares finding caps when zero' {
        # Growing queue blocks findings (0) while allowing split children up to maxSplitChildrenPerPass=1.
        $fx = New-Fixture 'split-positive' -RobotFiling @{ maxSplitChildrenPerPass = 1; shrinkingMaxPerPass = 1; shrinkingDailyCap = 5 } -LedgerRows @((New-Row 'S0001' -Source 'owner' -Origin '' -Kind 'owner'))
        Reset-TestEnv $fx.Repo $fx.Portfolio 'robot' 'PASS-S'
        $s1 = Invoke-Script $InsertScript @{ Name = 'sp1'; Slug = 'sp1'; FollowUpKind = 'split' }
        $s2 = Invoke-Script $InsertScript @{ Name = 'sp2'; Slug = 'sp2'; FollowUpKind = 'split' }
        Assert-Equal $s1.Code 0 "first split allowed ($($s1.Text))"
        Assert-Equal $s2.Code 4 "second split refused ($($s2.Text))"
        Assert-True ($s2.Text -match 'split-children-per-pass cap of 1') 'split refusal names split cap'
        Assert-Equal ((Read-LedgerRows $fx.Repo) | Where-Object name -eq 'sp1').kind 'split' 'split kind recorded immediately'

        # Positive maxSplitChildrenPerPass keeps splits out of finding budget.
        $fxSep = New-Fixture 'split-separate-from-finding' -RobotFiling @{ maxSplitChildrenPerPass = 2; shrinkingMaxPerPass = 1; shrinkingDailyCap = 5 } -LedgerRows @(
            (New-Row 'S0001' -Source 'robot' -Status 'Verified' -Origin 'PASS-S' -Kind 'split')
            (New-Row 'S0002' -Source 'owner' -Status 'Verified' -Origin '' -Kind 'owner')
        )
        Reset-TestEnv $fxSep.Repo $fxSep.Portfolio 'robot' 'PASS-S'
        $gSep = Test-RobotFilingAllowed -RepoRoot $fxSep.Repo -FollowUpKind 'finding' -RepoKey 'demo'
        Assert-Equal $gSep.Allowed $true 'separate split row does not block finding'

        # maxSplitChildrenPerPass = 0 charges splits to BOTH finding caps (perPass and daily).
        $fxZero = New-Fixture 'split-zero-cap' -RobotFiling @{ maxSplitChildrenPerPass = 0; shrinkingMaxPerPass = 5; shrinkingDailyCap = 1 } -LedgerRows @(
            (New-Row 'S0001' -Source 'robot' -Status 'Verified' -Origin 'OTHER' -Kind 'split')
            (New-Row 'S0002' -Source 'owner' -Status 'Verified' -Origin '' -Kind 'owner')
        )
        Reset-TestEnv $fxZero.Repo $fxZero.Portfolio 'robot' 'PASS-S'
        $gZero = Test-RobotFilingAllowed -RepoRoot $fxZero.Repo -FollowUpKind 'split' -RepoKey 'demo'
        Assert-Equal $gZero.Allowed $false 'zero split cap charges split to daily finding cap'
        Assert-Equal $gZero.Reason 'daily' 'zero split cap fails with daily reason'
        $gZeroFind = Test-RobotFilingAllowed -RepoRoot $fxZero.Repo -FollowUpKind 'finding' -RepoKey 'demo'
        Assert-Equal $gZeroFind.Allowed $false 'zero split cap counts prior split against finding cap'
    }

    Run-Case 'non-robot sources (owner, inbox, import, campaign) are never throttled' {
        $fx = New-Fixture 'non-robot' -LedgerRows @((New-Row 'S0001' -Source 'owner' -Origin '' -Kind 'owner'))
        foreach ($src in @('owner', 'inbox', 'import', 'campaign')) {
            Reset-TestEnv $fx.Repo $fx.Portfolio $src 'PASS-NR'
            $g = Test-RobotFilingAllowed -RepoRoot $fx.Repo -EffectiveSource $src -FollowUpKind 'finding' -RepoKey 'demo'
            Assert-Equal $g.Allowed $true "source '$src' must pass"
            Assert-Equal $g.Reason 'nonRobot' "source '$src' returns nonRobot"
        }
        Assert-Equal @(Read-ThrottleEvents $fx.Portfolio).Count 0 'no event emitted for non-robot sources'
    }

    Run-Case 'capture-draft.ps1 single and batch enforce gate atomically' {
        $fx = New-Fixture 'capture-draft-gate' -RobotFiling @{ shrinkingMaxPerPass = 1; shrinkingDailyCap = 5 } -LedgerRows @(
            (New-Row 'S0001' -Source 'owner' -Status 'Verified' -Created $fourDaysAgo -Updated $today -Origin '' -Kind 'owner')
            (New-Row 'S0002' -Source 'owner' -Status 'Verified' -Created $fourDaysAgo -Updated $today -Origin '' -Kind 'owner')
        )
        Reset-TestEnv $fx.Repo $fx.Portfolio 'robot' 'PASS-CD'
        $batch = '[{"slug":"b1","text":"one"},{"slug":"b2","text":"two"}]'
        $rb = Invoke-Script $CaptureScript @{ BatchJson = $batch }
        Assert-Equal $rb.Code 4 "batch exceeding perPass exits 4 ($($rb.Text))"
        Assert-Equal (Read-LedgerRows $fx.Repo).Count 2 'batch refusal writes zero rows'
        Assert-Equal (@([IO.Directory]::GetFiles((Join-Path $fx.Repo 'PLAN'), 'S*_b*.md'))).Count 0 'batch refusal writes zero files'

        $r1 = Invoke-Script $CaptureScript @{ Slug = 'c1'; Text = 'first' }
        Assert-Equal $r1.Code 0 "single capture allowed ($($r1.Text))"
        $r2 = Invoke-Script $CaptureScript @{ Slug = 'c2'; Text = 'second' }
        Assert-Equal $r2.Code 4 "second single capture exits 4 ($($r2.Text))"
        Assert-True ($r2.Text -match 'shrinking' -and $r2.Text -match 'per-pass cap of 1') "second single capture hits shrinking perPass cap ($($r2.Text))"
        Assert-Equal (Read-LedgerRows $fx.Repo).Count 3 'refused single capture writes no row'
    }

    Run-Case 'spec-draft.ps1 single, batch, own-capture, guard dedup, and campaign -Parent' {
        $marker = Join-Path $scratch 'own-called.txt'
        $ownBody = "[CmdletBinding()]param([string]`$Slug,[string]`$TextFile,[int]`$Priority=50,[string]`$Complexity='')`nSet-Content -LiteralPath '$($marker.Replace("'", "''"))' -Value 'called'`nWrite-Output 'S0099'`n"
        $fx = New-Fixture 'spec-draft-own' -LedgerRows @((New-Row 'S0001' -Source 'owner' -Origin '' -Kind 'owner')) -OwnCaptureBody $ownBody
        $txt = Join-Path $fx.Dir 'msg.txt'
        [IO.File]::WriteAllText($txt, 'finding body', [Text.UTF8Encoding]::new($false))
        Reset-TestEnv $fx.Repo $fx.Portfolio 'robot' 'PASS-SD'
        $ro = Invoke-Script $SpecDraftScript @{ Project = 'demo'; Slug = 'own-blocked'; TextFile = $txt; NoQueueReport = $true }
        Assert-Equal $ro.Code 4 "spec-draft blocks own capture with exit 4 ($($ro.Text))"
        Assert-True (-not [IO.File]::Exists($marker)) 'project-owned capture script was not invoked'

        # Nested spec-draft -> capture-draft -> insert: single refusal exits 4, and critical single+batch emit 1 event each.
        $fx2 = New-Fixture 'spec-draft-guard' -LedgerRows @((New-Row 'S0001' -Source 'owner' -Origin '' -Kind 'owner'))
        $txt2 = Join-Path $fx2.Dir 'msg.txt'
        [IO.File]::WriteAllText($txt2, 'urgent defect', [Text.UTF8Encoding]::new($false))
        Reset-TestEnv $fx2.Repo $fx2.Portfolio 'robot' 'PASS-SG'
        $rRef = Invoke-Script $SpecDraftScript @{ Project = 'demo'; Slug = 'canon-blocked'; TextFile = $txt2; NoQueueReport = $true }
        Assert-Equal $rRef.Code 4 "spec-draft single blocks canon capture with exit 4 ($($rRef.Text))"
        $rbRef = Invoke-Script $SpecDraftScript @{ Project = 'demo'; BatchJson = '[{"slug":"bref1","text":"one"}]'; NoQueueReport = $true }
        Assert-Equal $rbRef.Code 4 "spec-draft batch blocks canon capture with exit 4 ($($rbRef.Text))"
        $rs = Invoke-Script $SpecDraftScript @{ Project = 'demo'; Slug = 'crit-single'; TextFile = $txt2; CriticalDefect = 'data-loss'; NoQueueReport = $true }
        Assert-Equal $rs.Code 0 "spec-draft single critical exits 0 ($($rs.Text))"
        $rb = Invoke-Script $SpecDraftScript @{ Project = 'demo'; BatchJson = '[{"slug":"cb1","text":"one"},{"slug":"cb2","text":"two"}]'; CriticalDefect = 'build-break'; NoQueueReport = $true }
        Assert-Equal $rb.Code 0 "spec-draft batch critical exits 0 ($($rb.Text))"
        Assert-Equal @(Read-ThrottleEvents $fx2.Portfolio).Count 4 'nested guard emits exactly 1 event per spec-draft call (2 throttled + 2 exempt)'

        # FollowUpKind=split via spec-draft succeeds in a growing queue, and campaign -Parent wires -FollowUpKind split.
        $fx3 = New-Fixture 'spec-draft-split' -RobotFiling @{ maxSplitChildrenPerPass = 2 } -LedgerRows @(
            (New-Row 'S0001' -Source 'owner' -Status 'Draft' -Origin '' -Kind 'owner')
        )
        $txt3 = Join-Path $fx3.Dir 'child.txt'
        [IO.File]::WriteAllText($txt3, 'split child', [Text.UTF8Encoding]::new($false))
        Reset-TestEnv $fx3.Repo $fx3.Portfolio 'robot' 'S0001'
        $rc = Invoke-Script $SpecDraftScript @{ Project = 'demo'; Slug = 'split-child'; TextFile = $txt3; FollowUpKind = 'split'; NoQueueReport = $true }
        Assert-Equal $rc.Code 0 "spec-draft -FollowUpKind split allows child in growing queue ($($rc.Text))"
        $childRow = @(Read-LedgerRows $fx3.Repo | Where-Object name -eq 'split-child')
        Assert-Equal $childRow.Count 1 'split child created'
        Assert-Equal $childRow[0].kind 'split' 'spec-draft split records kind=split'
        $sdSrc = [IO.File]::ReadAllText($SpecDraftScript)
        Assert-True ($sdSrc.Contains("`$campaignKind = if (`$Parent -or `$FollowUpKind -ceq 'split') { 'split' }")) 'campaign -Parent implies FollowUpKind split'
        Assert-True ($sdSrc.Contains("if (`$campaignKind) { `$childArgs += @('-FollowUpKind', `$campaignKind) }")) 'campaign forwards FollowUpKind to children'
        Assert-True ($sdSrc.Contains("if (`$CriticalDefect -ne '') { `$childArgs += @('-CriticalDefect', `$CriticalDefect) }")) 'campaign forwards CriticalDefect to children'
    }

    Run-Case 'intake.robotThrottle event emission is fail-open when log dir is unwritable' {
        $fx = New-Fixture 'fail-open-log' -LedgerRows @((New-Row 'S0001' -Source 'owner' -Origin '' -Kind 'owner'))
        # Put a regular file at portfolio\log so Open-PqLog cannot create log\events-*.jsonl.
        [IO.File]::WriteAllText((Join-Path $fx.Portfolio 'log'), 'not-a-directory', [Text.UTF8Encoding]::new($false))
        Reset-TestEnv $fx.Repo $fx.Portfolio 'robot' 'PASS-FO'
        $gRefuse = Test-RobotFilingAllowed -RepoRoot $fx.Repo -FollowUpKind 'finding' -RepoKey 'demo'
        Assert-Equal $gRefuse.Allowed $false 'refusal stays exit-4 refusal even if event logging fails'
        Assert-Equal $gRefuse.Reason 'perPass' 'refusal reason preserved'
        $gExempt = Test-RobotFilingAllowed -RepoRoot $fx.Repo -FollowUpKind 'finding' -CriticalDefect 'data-loss' -RepoKey 'demo'
        Assert-Equal $gExempt.Allowed $true 'critical exemption still passes when event logging fails'
    }
}
finally {
    foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) }
    if ($KeepScratch) { Write-Host "scratch kept: $scratch" }
    else { try { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction Stop } catch { Write-Host "scratch not removed: $scratch" } }
}

Write-Host "`nRESULT  run=$run  passed=$passed  failed=$failed"
if ($failed -gt 0) { exit 1 }
exit 0
