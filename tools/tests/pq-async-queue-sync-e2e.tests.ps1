#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-1194: end to end over the async default - write, spool, coalesce, crash, race, flush.
.DESCRIPTION
  Cases:
    1. With SZA_SYNC_MODE unset, update.ps1 defers the projection and the block link
    2. A second write merges into the same marker and one flush drains the burst
    3. A crash before the marker is deleted keeps it, and the next flush recovers
    4. A write made during a flush survives the seq/nonce compare-and-swap
    5. -Sync writes the queue before return and spools nothing
    6. A queue reader flushes a pending marker first
    7. A dependency cycle is refused inline, with nothing spooled
  Uses a scratch portfolio under the system temp folder and restores environment variables. SZA_PQ_IN_FLUSH=1 keeps
  a real flusher from starting.
  Exit 0 when every case passes, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$ErrorActionPreference = 'Stop'

$Harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
function Write-Utf8([string] $Path, [string] $Text) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-async-e2e-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$savedEnv = @{}
foreach ($k in 'SZA_PROJECT_ROOT', 'SZA_PORTFOLIO_ROOT', 'SZA_HARNESS_ROOT', 'SZA_PROFILE_PATH', 'SZA_SPEC_CATALOG_DIR',
    'SZA_SYNC_MODE', 'SZA_PQ_IN_FLUSH', 'SZA_PQ_IN_SYNC', 'SZA_PQ_NO_PROJECTION', 'SZA_SKIP_RELEASE_QUEUE', 'SZA_BLOCK_LINKS',
    'SZA_CMD_TIMINGS_PATH', 'SZA_DEFER_OVERVIEW', 'SZA_DEFER_LOCAL_QUEUE', 'FILEDO_CLI_DISABLE') {
    $savedEnv[$k] = [Environment]::GetEnvironmentVariable($k)
    [Environment]::SetEnvironmentVariable($k, $null)
}

try {
    $pqRoot = Join-Path $scratch 'portfolio'
    $repo = Join-Path $scratch 'proj-a'
    $spool = Join-Path $pqRoot 'run\dirty\proj-a.json'
    $queue = Join-Path $pqRoot 'PORTFOLIO_QUEUE.md'
    $seedQueue = "1`r`nproj-a:S0001_alpha  26-12-26 10:00  Draft`r`nproj-a:S0002_beta  26-12-26 10:00  Draft`r`n"
    Write-Utf8 (Join-Path $pqRoot 'repos.json') (@{
            schemaVersion = '1.0'; queueOrder = 'list'; maxWorkers = 1
            repos         = @(@{ key = 'proj-a'; path = $repo; enabled = $true; rank = 10; maxWorkers = 1; permissionMode = 'bypassPermissions' })
        } | ConvertTo-Json -Depth 5)
    Write-Utf8 $queue $seedQueue
    Write-Utf8 (Join-Path $repo '.sza-profile.json') (@{
            version = '1'; projectName = 'proj-a'; envPrefix = 'SZA'
            paths   = @{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/DONE' }
            grammar = @{ specFilePattern = '^PLAN/(DONE/)?S\d{4}_(?!spec_)'; ticketIdPattern = '^S\d{4}$' }
            probes  = @{ enabled = $false; sourceRoots = @() }
        } | ConvertTo-Json -Depth 5)
    $rows = foreach ($t in @(@('S0001', 'alpha'), @('S0002', 'beta'))) {
        Write-Utf8 (Join-Path $repo "PLAN\$($t[0])_$($t[1]).md") "# $($t[0])_$($t[1])`n`n**Status:** Draft`n**Created:** 2026-12-26`n**Complexity:** 20 - test`n`n## 0. Owner request (verbatim)`n`ntest`n"
        @{ id = $t[0]; name = $t[1]; status = 'Draft'; priority = 50; file = "PLAN/$($t[0])_$($t[1]).md"; created = '2026-12-26'; updated = '2026-12-26 10:00' } | ConvertTo-Json -Compress
    }
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') (($rows -join "`n") + "`n")
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog-archive.jsonl') ''

    $env:SZA_PROJECT_ROOT = $repo
    $env:SZA_PORTFOLIO_ROOT = $pqRoot
    $env:SZA_HARNESS_ROOT = $Harness
    $env:SZA_CMD_TIMINGS_PATH = Join-Path $pqRoot 'cmd-timings.jsonl'
    $env:SZA_PQ_IN_FLUSH = '1'
    $env:FILEDO_CLI_DISABLE = '1'   # native file calls: spawning the FileDO client costs half of the 5 s budget
    $update = Join-Path $Harness 'spec_catalog\update.ps1'
    . (Join-Path $Harness 'portfolio\lib\paths.ps1')
    . (Join-Path $Harness 'portfolio\lib\queue-file.ps1')
    . (Join-Path $Harness 'spec_catalog\_sync-dirty.ps1')
    . (Join-Path $Harness 'spec_catalog\_portfolio-order.ps1')
    $noLinks = { param($root, $op) @{ ok = $true; code = 0; out = '' } }

    function Read-Spool { [IO.File]::ReadAllText($spool) | ConvertFrom-Json }
    function Add-Marker { $null = Write-SzaDirtySpoolEntry -Path $spool -Repo 'proj-a' -RepoRoot $repo -NeedsPortfolio $true }
    function Invoke-Flush([scriptblock] $BeforeCasDelete) {
        Invoke-PqDirtyFlush -PortfolioRoot $pqRoot -Immediate -HarnessRoot $Harness -BlockLinksRunner $noLinks -BeforeCasDelete $BeforeCasDelete
    }

    Run-Case 'default mode defers the projection and the block link' {
        $out = & $update -Id S0002 -Status BlockByOtherTask -StatusNote 'Blocker: S0001' *>&1 | Out-String
        Assert-That ($LASTEXITCODE -eq 0) "update.ps1 exit $LASTEXITCODE : $out"
        Assert-That ([IO.File]::Exists($spool)) "no marker: $out"
        $e = Read-Spool
        Assert-That ($e.needsPortfolio -and @($e.blockLinks | Where-Object op -ceq 'link').Count -eq 1) 'marker lacks projection or link'
        Assert-That ([IO.File]::ReadAllText($queue) -ceq $seedQueue) 'queue written inline'
    }

    Run-Case 'a burst merges into one marker and one flush' {
        $first = Read-Spool
        $out = & $update -Id S0001 -Status 'In Progress' *>&1 | Out-String
        Assert-That ($LASTEXITCODE -eq 0) "update.ps1 exit $LASTEXITCODE : $out"
        $e = Read-Spool
        Assert-That ($e.seq -gt $first.seq -and $e.firstAtUtc -eq $first.firstAtUtc) 'second write did not merge'
        $res = Invoke-Flush
        Assert-That ($res.ok -and $res.syncCount -eq 1) "flush: ok=$($res.ok) syncCount=$($res.syncCount) $($res.message)"
        Assert-That (-not [IO.File]::Exists($spool)) 'marker left'
        $text = [IO.File]::ReadAllText($queue)
        Assert-That ($text -match 'S0001_alpha\s+.*In Progress' -and $text -match 'S0002_beta\s+.*BlockByOtherTask') "queue: $text"
    }

    Run-Case 'a crash before the delete keeps the marker; the next flush recovers' {
        Add-Marker
        try { $null = Invoke-Flush -BeforeCasDelete { throw 'simulated crash' } } catch { }
        Assert-That ([IO.File]::Exists($spool)) 'marker lost in the crash'
        $res = Invoke-Flush
        Assert-That ($res.ok -and -not [IO.File]::Exists($spool)) "not recovered: $($res.message)"
    }

    Run-Case 'a write made during a flush survives the compare-and-swap' {
        Add-Marker
        $before = Read-Spool
        $res = Invoke-Flush -BeforeCasDelete { Add-Marker }
        Assert-That ($res.casRetained -eq 1 -and $res.casDeleted -eq 0) "retained=$($res.casRetained) deleted=$($res.casDeleted)"
        $after = Read-Spool
        Assert-That ($after.seq -eq $before.seq + 1 -and $after.nonce -cne $before.nonce) 'concurrent seq/nonce not kept'
        [IO.File]::Delete($spool)
    }

    Run-Case '-Sync writes the queue before return and spools nothing' {
        $out = & $update -Id S0001 -Status Tactical -Sync *>&1 | Out-String
        Assert-That ($LASTEXITCODE -eq 0) "update.ps1 exit $LASTEXITCODE : $out"
        Assert-That (-not [IO.File]::Exists($spool)) 'marker written under -Sync'
        Assert-That ([IO.File]::ReadAllText($queue) -match 'S0001_alpha\s+.*Tactical') "queue not refreshed: $out"
    }

    Run-Case 'a queue reader flushes a pending marker first' {
        Write-Utf8 $queue "1`r`n"
        Add-Marker
        $env:SZA_PQ_IN_FLUSH = $null
        try { $order = Get-PortfolioQueueOrder -ProjectRoot $repo } finally { $env:SZA_PQ_IN_FLUSH = '1' }
        Assert-That (-not [IO.File]::Exists($spool)) 'marker still pending'
        Assert-That (@($order.ids) -ccontains 'S0001') "ids '$($order.ids -join ',')'"
    }

    Run-Case 'a dependency cycle is refused inline' {
        $out = & $update -Id S0001 -Status BlockByOtherTask -StatusNote 'Blocker: S0002' *>&1 | Out-String
        Assert-That ($LASTEXITCODE -ne 0) "cycle accepted: $out"
        Assert-That ($out -match '(?i)cycle') "no cycle refusal: $out"
        Assert-That (-not [IO.File]::Exists($spool)) 'refused write left a marker'
    }
}
finally {
    foreach ($k in $savedEnv.Keys) { [Environment]::SetEnvironmentVariable($k, $savedEnv[$k]) }
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}
if ($failed) { Write-Host "$failed case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'pq-async-queue-sync-e2e: 7 cases passed'
exit 0
