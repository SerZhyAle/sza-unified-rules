#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-1192: -Sync / SZA_SYNC_MODE wiring of the catalog writers.
.DESCRIPTION
  Cases:
    1. Every catalog writer declares -Sync
    2. SZA_SYNC_MODE=async: update.ps1 writes ledger and header inline, spools the projection and the block link,
       leaves PORTFOLIO_QUEUE.md untouched and records the lockWait/blockLinks phases
    3. -Sync overrides SZA_SYNC_MODE=async: the queue file is refreshed before return and nothing is spooled
    4. A closing move of a ticket with an open `- Blocks:` line spools one release op and never falls back inline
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

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-writers-async-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$savedEnv = @{}
foreach ($k in 'SZA_PROJECT_ROOT', 'SZA_PORTFOLIO_ROOT', 'SZA_HARNESS_ROOT', 'SZA_SYNC_MODE', 'SZA_PQ_IN_FLUSH',
    'SZA_PQ_IN_SYNC', 'SZA_PQ_NO_PROJECTION', 'SZA_BLOCK_LINKS', 'SZA_CMD_TIMINGS_PATH', 'SZA_DEFER_OVERVIEW') {
    $savedEnv[$k] = [Environment]::GetEnvironmentVariable($k)
    [Environment]::SetEnvironmentVariable($k, $null)
}

try {
    $pqRoot = Join-Path $scratch 'portfolio'
    $repo = Join-Path $scratch 'proj-a'
    $spool = Join-Path $pqRoot 'run\dirty\proj-a.json'
    $queue = Join-Path $pqRoot 'PORTFOLIO_QUEUE.md'
    $timings = Join-Path $pqRoot 'cmd-timings.jsonl'
    Write-Utf8 (Join-Path $pqRoot 'repos.json') (@{
            schemaVersion = '1.0'; maxWorkers = 1
            repos         = @(@{ key = 'proj-a'; path = $repo; enabled = $true; rank = 10; maxWorkers = 1; permissionMode = 'bypassPermissions' })
        } | ConvertTo-Json -Depth 5)
    Write-Utf8 $queue "1`r`nproj-a:S0001_alpha  26-12-26 10:00  Draft`r`nproj-a:S0002_beta  26-12-26 10:00  Draft`r`n"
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
    $env:SZA_CMD_TIMINGS_PATH = $timings
    $env:SZA_PQ_IN_FLUSH = '1'
    $update = Join-Path $Harness 'spec_catalog\update.ps1'

    Run-Case 'every writer declares -Sync' {
        $writers = @('update', 'bulk-update', 'close', 'close-and-log', 'archive', 'insert', 'capture-draft', 'release-queue' |
                ForEach-Object { "spec_catalog\$_.ps1" }) + 'portfolio\spec-draft.ps1'
        foreach ($w in $writers) {
            $cmd = Get-Command -Name (Join-Path $Harness $w) -CommandType ExternalScript
            Assert-That $cmd.Parameters.ContainsKey('Sync') "$w has no -Sync"
        }
    }

    Run-Case 'async mode spools the projection and the block link' {
        $env:SZA_SYNC_MODE = 'async'
        $before = [IO.File]::ReadAllText($queue)
        $out = & $update -Id S0002 -Status BlockByOtherTask -StatusNote 'Blocker: S0001' *>&1 | Out-String
        Assert-That ($LASTEXITCODE -eq 0) "update.ps1 exit $LASTEXITCODE : $out"
        Assert-That ([IO.File]::ReadAllText((Join-Path $repo 'PLAN\S0002_beta.md')) -match 'BlockByOtherTask') 'header not synced inline'
        Assert-That ([IO.File]::Exists($spool)) "no spool entry: $out"
        $entry = [IO.File]::ReadAllText($spool) | ConvertFrom-Json
        Assert-That ($entry.needsPortfolio -and $entry.needsArrange) 'spool lacks needsPortfolio/needsArrange'
        Assert-That (@($entry.blockLinks | Where-Object { $_.id -ceq 'S0002' -and $_.op -ceq 'link' }).Count -eq 1) 'spool lacks the link op'
        Assert-That ([IO.File]::ReadAllText($queue) -ceq $before) 'queue file changed in async mode'
        $row = @([IO.File]::ReadAllLines($timings))[-1] | ConvertFrom-Json
        Assert-That ($null -ne $row.phases.lockWait -and $null -ne $row.phases.blockLinks) 'timing phases missing'
    }

    Run-Case '-Sync flushes inline and spools nothing' {
        $env:SZA_SYNC_MODE = 'async'
        [IO.File]::Delete($spool)
        $out = & $update -Id S0001 -Status 'In Progress' -Sync *>&1 | Out-String
        Assert-That ($LASTEXITCODE -eq 0) "update.ps1 exit $LASTEXITCODE : $out"
        Assert-That (-not [IO.File]::Exists($spool)) 'spool written under -Sync'
        Assert-That ([IO.File]::ReadAllText($queue) -match 'S0001_alpha\s+.*In Progress') "queue not refreshed: $out"
        Assert-That ($env:SZA_SYNC_MODE -ceq 'async') 'SZA_SYNC_MODE not restored'
    }

    Run-Case 'a closing move of a blocker spools the release op' {
        $env:SZA_SYNC_MODE = 'async'
        [IO.File]::Delete($spool)
        [IO.File]::AppendAllText((Join-Path $repo 'PLAN\S0001_alpha.md'), (@(
                    '', '## Blocked tickets', '', '- Blocks: S0002 | was: Draft | since: 2026-12-26', ''
                    '## Release note', '', 'None - internal test.', ''
                    '## Last Audit', '', '**Date:** 26-12-26 10:00 | **Mode:** static | **Outcome:** Implemented'
                    '**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 0 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 1', ''
                    '### Checks run', '- `pwsh -NoProfile -File tools/x.tests.ps1` - exit 0 - expected: pass | actual: pass', ''
                ) -join "`n"))
        $out = & $update -Id S0001 -Status Implemented *>&1 | Out-String
        Assert-That ($LASTEXITCODE -eq 0) "update.ps1 exit $LASTEXITCODE : $out"
        Assert-That ($out -notmatch 'dirty spool not written') "fell back to the inline path: $out"
        Assert-That ([IO.File]::Exists($spool)) "no spool entry: $out"
        $links = @(([IO.File]::ReadAllText($spool) | ConvertFrom-Json).blockLinks)
        Assert-That ($links.Count -eq 1 -and $links[0].id -ceq 'S0001' -and $links[0].op -ceq 'release') "wrong spooled links: $($links | ConvertTo-Json -Compress)"
    }
}
finally {
    foreach ($k in $savedEnv.Keys) { [Environment]::SetEnvironmentVariable($k, $savedEnv[$k]) }
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}
if ($failed) { Write-Host "$failed case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'pq-writers-async-mode: 4 cases passed'
exit 0
