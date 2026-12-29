#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-1479: persistent exact-stamped pq status cache, lean load, and open-day delivery cache.

.DESCRIPTION
    Tests cold vs warm parity, exact invalidation on ledger/spec/release-prep/builds/queue/event mutations,
    append-only and rewritten pass.end delta handling, corrupt cache fail-open, and end-to-end pq status -Json
    and text output against a throwaway portfolio root and two scratch repositories. Cleans up its cache files
    and scratch directory on exit.

    Exit 0 when all cases pass, 1 on any failure.
    Run: pwsh -NoProfile -File tools/tests/pq-status-cache.tests.ps1 [-KeepScratch]
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$harness = Join-Path $repoRoot 'tools\harness'
$pqScript = Join-Path $harness 'portfolio\pq.ps1'
$lib = Join-Path $harness 'portfolio\lib'

. (Join-Path $harness 'lib\function-check.ps1')
. (Join-Path $lib 'paths.ps1')
. (Join-Path $lib 'events.ps1')
. (Join-Path $lib 'delivery.ps1')
. (Join-Path $lib 'registry.ps1')
. (Join-Path $lib 'queue-file.ps1')
. (Join-Path $lib 'health.ps1')
. (Join-Path $lib 'ledger-watch.ps1')
. (Join-Path $lib 'xrepo.ps1')
. (Join-Path $lib 'inbox.ps1')
. (Join-Path $lib 'state-read.ps1')
. (Join-Path $lib 'releases.ps1')
. (Join-Path $lib 'status-cache.ps1')
. (Join-Path $harness 'spec_catalog\_release-prep.ps1')

$passed = 0
$failed = 0
function Assert-True([bool]$Cond, [string]$Msg) { if (-not $Cond) { throw $Msg } }
function Assert-Eq($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Run-Case([string]$Name, [scriptblock]$Body) {
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

function Write-Utf8([string]$Path, [string]$Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if ($dir -and -not [IO.Directory]::Exists($dir)) { [IO.Directory]::CreateDirectory($dir) | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function Write-JsonLines([string]$Path, [object[]]$Rows) {
    $lines = foreach ($r in $Rows) { ConvertTo-Json -InputObject $r -Compress -Depth 8 }
    Write-Utf8 $Path (($lines -join "`n") + "`n")
}

function Remove-TestCaches([string]$PqRoot) {
    foreach ($p in @((Get-PqStatusCachePath $PqRoot), (Get-PqDeliveryCachePath $PqRoot))) {
        if ([IO.File]::Exists($p)) { [IO.File]::Delete($p) }
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($PqRoot).ToLowerInvariant())
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).Substring(0, 16)
    $breakerPath = [IO.Path]::Combine([Environment]::GetFolderPath('LocalApplicationData'), 'sza', 'cache', "pq-breaker-$hash.json")
    if ([IO.File]::Exists($breakerPath)) { [IO.File]::Delete($breakerPath) }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-status-cache-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$pqRoot = Join-Path $scratch 'portfolio'
$repoA = Join-Path $scratch 'repo-a'
$repoB = Join-Path $scratch 'repo-b'
$savedPq = $env:SZA_PORTFOLIO_ROOT
$savedInbox = $env:SZA_INBOX_ROOT
$savedStats = $env:FILEDO_CLI_STATS_LOG

try {
    $env:SZA_PORTFOLIO_ROOT = $pqRoot
    $env:SZA_INBOX_ROOT = Join-Path $scratch 'no-inbox'
    $env:FILEDO_CLI_STATS_LOG = '0'

    $profileJson = @{
        version     = '1'
        projectName = 'test'
        envPrefix   = 'TST'
        paths       = @{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/DONE'; releasesDir = 'docs/releases' }
        grammar     = @{ specFilePattern = '^PLAN/(DONE/)?T\d{4}_'; ticketIdPattern = '^T\d{4}$' }
        probes      = @{ enabled = $false }
    } | ConvertTo-Json -Depth 5

    # Repo A: 1 BlockQuestions (no approval yet), 1 Draft with release-prep stage, 1 BlockByOtherTask waiting on repo-b:T0001, 10 Implemented tickets.
    Write-Utf8 (Join-Path $repoA '.sza-profile.json') $profileJson
    Write-Utf8 (Join-Path $repoA 'PLAN\T0001_q.md') "# T0001_q`n`n**Status:** BlockQuestions`n`n## 3.3 Owner inputs`n- Q: Pick one?`n"
    Write-Utf8 (Join-Path $repoA 'PLAN\T0002_rp.md') "# T0002_rp`n`n**Status:** Draft`n**Stage:** release-prep`n`n## 0. Req`nTest`n"
    Write-Utf8 (Join-Path $repoA 'PLAN\T0003_bt.md') "# T0003_bt`n`n**Status:** BlockByOtherTask`n`nBlocker: repob:T0001`n"
    Write-Utf8 (Join-Path $repoA 'PLAN\release-prep.json') '{"schema":1,"open":false,"phase":null}'
    Write-Utf8 (Join-Path $repoA 'docs\releases\builds.json') (@{
            schema = '1'
            builds = @(@{ package = 'app'; flavor = 'main'; kind = 'release'; version = '2026.1220.1'; builtAt = '2026-12-20T10:00:00Z' })
        } | ConvertTo-Json -Depth 5)

    $rowsA = @(
        @{ id = 'T0001'; name = 'q'; status = 'BlockQuestions'; priority = 50; updated = '2026-12-25 10:00'; file = 'PLAN/T0001_q.md'; statusNote = 'Q: Pick one?' },
        @{ id = 'T0002'; name = 'rp'; status = 'Draft'; priority = 50; updated = '2026-12-25 10:00'; file = 'PLAN/T0002_rp.md' },
        @{ id = 'T0003'; name = 'bt'; status = 'BlockByOtherTask'; priority = 50; updated = '2026-12-25 10:00'; file = 'PLAN/T0003_bt.md'; statusNote = 'Blocker: repob:T0001' }
    )
    for ($i = 10; $i -lt 20; $i++) {
        $rowsA += @{ id = "T00$i"; name = "imp-$i"; status = 'Implemented'; priority = 50; updated = '2026-12-25 12:00'; file = "PLAN/T00$i.md" }
    }
    Write-JsonLines (Join-Path $repoA 'PLAN\spec-catalog.jsonl') $rowsA

    # Repo B: 1 Draft blocker ticket, held by queue file.
    Write-Utf8 (Join-Path $repoB '.sza-profile.json') $profileJson
    Write-Utf8 (Join-Path $repoB 'PLAN\T0001_b.md') "# T0001_b`n`n**Status:** Draft`n`n## 0. Req`nBlocker`n"
    Write-JsonLines (Join-Path $repoB 'PLAN\spec-catalog.jsonl') @(
        @{ id = 'T0001'; name = 'b'; status = 'Draft'; priority = 50; updated = '2026-12-25 10:00'; file = 'PLAN/T0001_b.md' }
    )

    Write-Utf8 (Join-Path $pqRoot 'PORTFOLIO_QUEUE.md') "1`nrepoa`n`nhold`nrepob:T0001`n"
    Write-Utf8 (Join-Path $pqRoot 'repos.json') ([ordered]@{
            schemaVersion = '1.0'
            repos         = @(
                [ordered]@{ key = 'repoa'; path = $repoA; enabled = $true; rank = 10; maxWorkers = 1; permissionMode = 'bypassPermissions' },
                [ordered]@{ key = 'repob'; path = $repoB; enabled = $true; rank = 20; maxWorkers = 1; permissionMode = 'bypassPermissions' }
            )
        } | ConvertTo-Json -Depth 5)

    $todayUtc = [DateTimeOffset]::Now.ToUniversalTime().ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    $tsNow = [DateTimeOffset]::Now.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture)
    $logFile = Join-Path $pqRoot "log\events-$todayUtc.w1.jsonl"
    $ev1 = (@{ v = 1; ts = $tsNow; seq = 1; wr = 'w1'; run = 'r1'; ev = 'pass.end'; repo = 'repoa'; id = 'T0002'; pass = 'p1'; worker = 1; agent = 'a'; model = 'm'; cx = 'light'; d = @{ outcome = 'ok' } } | ConvertTo-Json -Compress)
    $ev2 = (@{ v = 1; ts = $tsNow; seq = 2; wr = 'w1'; run = 'r1'; ev = 'build.delivered'; repo = 'repoa'; id = $null; pass = $null; worker = 1; agent = $null; model = $null; cx = $null; d = @{ project = 'repoa'; version = '2026.1220.1'; at = $tsNow } } | ConvertTo-Json -Compress)
    Write-Utf8 $logFile "$ev1`n$ev2`n"

    Remove-TestCaches $pqRoot

    function ConvertTo-CanonicalJsonValue($Value) {
        if ($null -eq $Value) { return $null }
        if ($Value -is [System.Collections.IDictionary]) {
            $out = [ordered]@{}
            foreach ($k in ($Value.Keys | Sort-Object)) { $out["$k"] = ConvertTo-CanonicalJsonValue $Value[$k] }
            return $out
        }
        if ($Value -is [pscustomobject]) {
            $out = [ordered]@{}
            foreach ($p in ($Value.PSObject.Properties | Sort-Object Name)) { $out[$p.Name] = ConvertTo-CanonicalJsonValue $p.Value }
            return $out
        }
        if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
            $arr = [System.Collections.Generic.List[object]]::new()
            foreach ($item in $Value) { [void]$arr.Add((ConvertTo-CanonicalJsonValue $item)) }
            return ,$arr.ToArray()
        }
        return $Value
    }

    Run-Case '1. cold vs warm pq status -Json and text parity' {
        $coldJson = (& pwsh -NoProfile -File $pqScript status -Json) -join "`n"
        Assert-Eq $LASTEXITCODE 0 'cold status -Json exit'
        Assert-True ([IO.File]::Exists((Get-PqStatusCachePath $pqRoot))) 'status cache file created'
        $warmJson = (& pwsh -NoProfile -File $pqScript status -Json) -join "`n"
        Assert-Eq $LASTEXITCODE 0 'warm status -Json exit'
        $coldObj = ConvertFrom-Json -InputObject $coldJson
        $warmObj = ConvertFrom-Json -InputObject $warmJson
        $coldKeys = @($coldObj.PSObject.Properties.Name | Sort-Object)
        $warmKeys = @($warmObj.PSObject.Properties.Name | Sort-Object)
        Assert-Eq ($warmKeys -join ',') ($coldKeys -join ',') 'top-level JSON keys identical'
        foreach ($k in $coldKeys) {
            $cj = ConvertTo-Json -InputObject (ConvertTo-CanonicalJsonValue $coldObj.$k) -Compress -Depth 20
            $wj = ConvertTo-Json -InputObject (ConvertTo-CanonicalJsonValue $warmObj.$k) -Compress -Depth 20
            Assert-Eq $wj $cj "JSON key '$k' identical (order-normalized)"
        }
        $obj = $warmObj
        Assert-Eq $obj.waiting.questions 1 'questions'
        Assert-Eq $obj.waiting.approvals 0 'approvals'
        Assert-Eq $obj.waiting.chain 1 'chain'
        Assert-Eq $obj.waiting.unbuilt 10 'unbuilt'
        Assert-Eq $obj.passesToday.ok 1 'passesToday.ok'
        Assert-Eq @($obj.heldBlockers).Count 1 'heldBlockers count'
        Assert-Eq $obj.heldBlockers[0].pair 'repob:T0001' 'heldBlocker pair'
        Assert-Eq $obj.heldBlockers[0].holds 1 'heldBlocker holds int'
        Assert-Eq ($obj.heldBlockers[0].holds -is [int] -or $obj.heldBlockers[0].holds -is [long]) $true 'heldBlocker holds is integer'
        Assert-Eq @($obj.releasePrep).Count 1 'releasePrep count'
        Assert-Eq $obj.releasePrep[0].heldReleasePrep 1 'heldReleasePrep'
        Assert-Eq @($obj.closedUnbuilt).Count 1 'closedUnbuilt count'
        Assert-Eq @($obj.lastBuilds).Count 1 'lastBuilds count'

        $warmText = (& pwsh -NoProfile -File $pqScript status) -join "`n"
        Assert-Eq $LASTEXITCODE 0 'warm status text exit'
        Assert-True ($warmText.Contains('Passes today: ok: 1')) 'text shows passes today'
        Assert-True ($warmText.Contains('Release preparation:')) 'text shows release preparation'
        Assert-True ($warmText.Contains('Held blockers')) 'text shows held blockers'
        Assert-True ($warmText.Contains('waiting for you: questions 1')) 'text shows waiting summary'
    }

    $reg = (Read-PqRegistry -Path (Join-Path $pqRoot 'repos.json')).registry

    Run-Case '2. ledger mutation invalidates only that repo' {
        $cache = Read-PqStatusCache $pqRoot
        $snaps = @{}
        $null = Get-PqStatusRepoBundle -Registry $reg -Cache $cache -LedgerSnaps $snaps
        Save-PqStatusCache $pqRoot $cache

        $rowsA2 = @($rowsA) + @(@{ id = 'T0099'; name = 'new-q'; status = 'BlockQuestions'; priority = 50; updated = '2026-12-26 10:00'; file = 'PLAN/T0099.md'; statusNote = 'Q: Another?' })
        Write-JsonLines (Join-Path $repoA 'PLAN\spec-catalog.jsonl') $rowsA2

        $cache = Read-PqStatusCache $pqRoot
        $snaps = @{}
        $bundle = Get-PqStatusRepoBundle -Registry $reg -Cache $cache -LedgerSnaps $snaps
        Save-PqStatusCache $pqRoot $cache
        Assert-Eq $bundle.waiting.questions 2 'updated questions count'
    }

    Run-Case '3. BlockQuestions spec mutation updates waiting.approvals' {
        Write-Utf8 (Join-Path $repoA 'PLAN\T0001_q.md') "# T0001_q`n`n**Status:** BlockQuestions`n`n### 3.3 Owner inputs`n- **APPROVE:** Ship it?`n"
        $cache = Read-PqStatusCache $pqRoot
        $snaps = @{}
        $bundle = Get-PqStatusRepoBundle -Registry $reg -Cache $cache -LedgerSnaps $snaps
        Save-PqStatusCache $pqRoot $cache
        Assert-Eq $bundle.waiting.approvals 1 'updated approvals count'
    }

    Run-Case '4. release-prep.json and Stage header mutation updates releasePrep' {
        Write-Utf8 (Join-Path $repoA 'PLAN\T0002_rp.md') "# T0002_rp`n`n**Status:** Draft`n**Stage:** after-release`n`n## 0. Req`nTest`n"
        Write-Utf8 (Join-Path $repoA 'PLAN\release-prep.json') '{"schema":1,"open":true,"phase":"gate"}'
        $cache = Read-PqStatusCache $pqRoot
        $snaps = @{}
        $bundle = Get-PqStatusRepoBundle -Registry $reg -Cache $cache -LedgerSnaps $snaps
        Save-PqStatusCache $pqRoot $cache
        Assert-Eq @($bundle.releasePrep).Count 1 'releasePrep present'
        Assert-True ([bool]$bundle.releasePrep[0].open) 'releasePrep open=true'
        Assert-Eq $bundle.releasePrep[0].heldAfterRelease 1 'heldAfterRelease=1'
        Assert-Eq $bundle.releasePrep[0].heldReleasePrep 0 'heldReleasePrep=0'
    }

    Run-Case '5. builds.json mutation updates closedUnbuilt' {
        Write-Utf8 (Join-Path $repoA 'docs\releases\builds.json') (@{
                schema = '1'
                builds = @(@{ package = 'app'; flavor = 'main'; kind = 'release'; version = '2026.1228.1'; builtAt = '2026-12-28T10:00:00Z' })
            } | ConvertTo-Json -Depth 5)
        $cache = Read-PqStatusCache $pqRoot
        $snaps = @{}
        $bundle = Get-PqStatusRepoBundle -Registry $reg -Cache $cache -LedgerSnaps $snaps
        Save-PqStatusCache $pqRoot $cache
        Assert-Eq $bundle.closedUnbuilt['repoa'].sinceBuild 0 'sinceBuild reset to 0 after newer build'
    }

    Run-Case '6. PORTFOLIO_QUEUE.md and blocker ticket mutations update heldBlockers' {
        Write-Utf8 (Join-Path $pqRoot 'PORTFOLIO_QUEUE.md') "1`nrepoa`n`nhold`n"
        $cache = Read-PqStatusCache $pqRoot
        $snaps = @{}
        $bundle = Get-PqStatusRepoBundle -Registry $reg -Cache $cache -LedgerSnaps $snaps
        $hb = @(Get-PqStatusHeldBlockersCached -Registry $reg -Cache $cache -LedgerSnaps $snaps -BtSig $bundle.btSig)
        Save-PqStatusCache $pqRoot $cache
        Assert-Eq $hb.Count 0 'heldBlockers cleared when hold removed'

        Write-Utf8 (Join-Path $pqRoot 'PORTFOLIO_QUEUE.md') "1`nrepoa`n`nhold`nrepob:T0001`n"
        $cache = Read-PqStatusCache $pqRoot
        $snaps = @{}
        $bundle = Get-PqStatusRepoBundle -Registry $reg -Cache $cache -LedgerSnaps $snaps
        $hb = @(Get-PqStatusHeldBlockersCached -Registry $reg -Cache $cache -LedgerSnaps $snaps -BtSig $bundle.btSig)
        Save-PqStatusCache $pqRoot $cache
        Assert-Eq $hb.Count 1 'heldBlockers restored when hold re-added'

        Write-JsonLines (Join-Path $repoB 'PLAN\spec-catalog.jsonl') @(
            @{ id = 'T0001'; name = 'b'; status = 'Implemented'; priority = 50; updated = '2026-12-26 10:00'; file = 'PLAN/T0001_b.md' }
        )
        $cache = Read-PqStatusCache $pqRoot
        $snaps = @{}
        $bundle = Get-PqStatusRepoBundle -Registry $reg -Cache $cache -LedgerSnaps $snaps
        $hb = @(Get-PqStatusHeldBlockersCached -Registry $reg -Cache $cache -LedgerSnaps $snaps -BtSig $bundle.btSig)
        Save-PqStatusCache $pqRoot $cache
        Assert-Eq $hb.Count 0 'heldBlockers cleared when blocker becomes Implemented'
    }

    Run-Case '7. passesToday append delta and rewrite fallback' {
        $cache = Read-PqStatusCache $pqRoot
        $p1 = Get-PqStatusPassesTodayCached -Root $pqRoot -Cache $cache
        Save-PqStatusCache $pqRoot $cache
        Assert-Eq $p1.ok 1 'initial ok=1'

        $ts2 = [DateTimeOffset]::Now.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture)
        $ev3 = (@{ v = 1; ts = $ts2; seq = 3; wr = 'w1'; run = 'r1'; ev = 'pass.end'; repo = 'repoa'; id = 'T0003'; pass = 'p2'; worker = 1; agent = 'a'; model = 'm'; cx = 'light'; d = @{ outcome = 'ok' } } | ConvertTo-Json -Compress)
        $ev4 = (@{ v = 1; ts = $ts2; seq = 4; wr = 'w1'; run = 'r1'; ev = 'pass.end'; repo = 'repoa'; id = 'T0003'; pass = 'p3'; worker = 1; agent = 'a'; model = 'm'; cx = 'light'; d = @{ outcome = 'no-progress' } } | ConvertTo-Json -Compress)
        [IO.File]::AppendAllText($logFile, "$ev3`n$ev4`n", [Text.UTF8Encoding]::new($false))

        $cache = Read-PqStatusCache $pqRoot
        $p2 = Get-PqStatusPassesTodayCached -Root $pqRoot -Cache $cache
        Save-PqStatusCache $pqRoot $cache
        Assert-Eq $p2.ok 2 'appended ok=2'
        Assert-Eq $p2.'no-progress' 1 'appended no-progress=1'

        # Rewrite file completely (shorter) -> must recompute from start.
        Write-Utf8 $logFile "$ev4`n"
        $cache = Read-PqStatusCache $pqRoot
        $p3 = Get-PqStatusPassesTodayCached -Root $pqRoot -Cache $cache
        Save-PqStatusCache $pqRoot $cache
        Assert-True (-not $p3.Contains('ok')) 'rewritten file drops old ok'
        Assert-Eq $p3.'no-progress' 1 'rewritten file keeps no-progress=1'
    }

    Run-Case '8. open-day delivery cache sees appended build.delivered' {
        $d1 = @(Get-PqLastDeliveries)
        Assert-Eq $d1.Count 0 'initial build.delivered missing (was overwritten in case 7)'
        $ts3 = [DateTimeOffset]::Now.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture)
        $evD = (@{ v = 1; ts = $ts3; seq = 5; wr = 'w1'; run = 'r1'; ev = 'build.delivered'; repo = 'repoa'; id = $null; pass = $null; worker = 1; agent = $null; model = $null; cx = $null; d = @{ project = 'repoa'; version = '2026.1229.1'; at = $ts3 } } | ConvertTo-Json -Compress)
        [IO.File]::AppendAllText($logFile, "$evD`n", [Text.UTF8Encoding]::new($false))
        $d2 = @(Get-PqLastDeliveries)
        Assert-Eq $d2.Count 1 'appended delivery visible'
        Assert-Eq $d2[0].version '2026.1229.1' 'delivery version'
    }

    Run-Case '9. corrupt status cache fails open and rebuilds' {
        Write-Utf8 (Get-PqStatusCachePath $pqRoot) '{not json'
        $cache = Read-PqStatusCache $pqRoot
        Assert-Eq $cache.version 1 'fresh version'
        Assert-Eq $cache.repos.Count 0 'empty repos after corrupt file'
        $snaps = @{}
        $bundle = Get-PqStatusRepoBundle -Registry $reg -Cache $cache -LedgerSnaps $snaps
        Save-PqStatusCache $pqRoot $cache
        Assert-Eq $bundle.waiting.questions 2 'rebuilt questions count'
    }

    Run-Case '10. crossAudit summary lite matches expected schema' {
        $caPath = Join-Path $pqRoot 'run\cross-audit.json'
        Write-Utf8 $caPath (@{
                schemaVersion = '1.0'
                entries       = @{
                    'repoa:T0001' = @{ status = 'pending' }
                    'repoa:T0002' = @{ status = 'skipped'; skipReason = 'noQualifyingReviewer' }
                    'repoa:T0003' = @{ status = 'skipped'; skipReason = 'auditFailed' }
                    'repoa:T0004' = @{ status = 'skipped'; skipReason = 'reopened' }
                    'repoa:T0005' = @{ status = 'capped' }
                    'repoa:T0006' = @{ status = 'passed' }
                }
            } | ConvertTo-Json -Depth 5)
        $s = Get-PqCrossAuditSummaryLite -Path $caPath
        Assert-True $s.present 'present'
        Assert-Eq $s.pending 1 'pending'
        Assert-Eq $s.skipped 3 'skipped'
        Assert-Eq $s.skippedNoReviewer 1 'noQualifyingReviewer'
        Assert-Eq $s.skippedFailed 1 'auditFailed'
        Assert-Eq $s.skippedReopened 1 'reopened'
        Assert-Eq $s.capped 1 'capped'
    }
}
finally {
    try { Remove-TestCaches $pqRoot } catch { }
    $env:SZA_PORTFOLIO_ROOT = $savedPq
    $env:SZA_INBOX_ROOT = $savedInbox
    $env:FILEDO_CLI_STATS_LOG = $savedStats
    if ($KeepScratch) { Write-Host "scratch kept: $scratch" }
    else { try { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction Stop } catch { Write-Host "scratch not removed: $scratch" } }
}

Write-Host ''
Write-Host "pq-status-cache: $passed passed, $failed failed"
exit $(if ($failed -gt 0) { 1 } else { 0 })
