#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-1193: consistency-sensitive readers flush pending dirty-spool markers before they read.
.DESCRIPTION
  Cases:
    1. Clean spool is a no-op (no pq library loaded); SZA_PQ_IN_FLUSH=1 leaves a marker alone
    2. Get-PortfolioQueueOrder (also the preflight's reader) flushes before it reads, and restores the environment
    3. block-links.ps1 standalone -Check flushes (its guard is the function of case 1)
    4. Static wiring of the pq verb list and the block-links modes
  Uses a throwaway repository and portfolio root under the system temp folder and restores environment variables.
  Exit 0 when every case passes, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$BlockLinks = Join-Path $Harness 'spec_catalog\block-links.ps1'
$Pq = Join-Path $Harness 'portfolio\pq.ps1'

$failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    try { & $Body; Write-Host "PASS  $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "FAIL  $Name - $($_.Exception.Message)" -ForegroundColor Red }
}
function Write-Utf8([string] $Path, [string] $Text) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-auto-flush-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$savedEnv = @{}
foreach ($k in 'SZA_PROJECT_ROOT', 'SZA_PORTFOLIO_ROOT', 'SZA_PQ_IN_FLUSH', 'SZA_PROFILE_PATH', 'SZA_HARNESS_ROOT') {
    $savedEnv[$k] = [Environment]::GetEnvironmentVariable($k)
}
try {
    $pqRoot = Join-Path $scratch 'portfolio'
    $repo = Join-Path $scratch 'proj-a'
    $marker = Join-Path $pqRoot 'run\dirty\proj-a.json'
    $qp = Join-Path $pqRoot 'PORTFOLIO_QUEUE.md'
    Write-Utf8 (Join-Path $pqRoot 'repos.json') (@{
        schemaVersion = '1.0'; queueOrder = 'list'; maxWorkers = 1
        repos = @(@{ key = 'proj-a'; path = $repo; enabled = $true; rank = 10; maxWorkers = 1; permissionMode = 'bypassPermissions' })
    } | ConvertTo-Json -Depth 5)
    Write-Utf8 (Join-Path $repo '.sza-profile.json') (@{
        version = '1'; projectName = 'proj-a'; envPrefix = 'SZA'
        paths = @{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/DONE' }
        grammar = @{ specFilePattern = '^PLAN/(DONE/)?S\d{4}_(?!spec_)'; ticketIdPattern = '^S\d{4}$' }
        probes = @{ enabled = $false; sourceRoots = @() }
    } | ConvertTo-Json -Depth 5)
    Write-Utf8 (Join-Path $repo 'PLAN\S0001_alpha.md') "# S0001_alpha`n`n**Status:** Draft`n"
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') ((@{ id = 'S0001'; name = 'alpha'; status = 'Draft'; priority = 50; file = 'PLAN/S0001_alpha.md'; created = '2026-12-26'; updated = '2026-12-26 10:00' } | ConvertTo-Json -Compress) + "`n")
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog-archive.jsonl') ''

    $env:SZA_PORTFOLIO_ROOT = $pqRoot
    $env:SZA_PROJECT_ROOT = $repo
    $env:SZA_HARNESS_ROOT = $Harness
    $env:SZA_PROFILE_PATH = $null
    $env:SZA_PQ_IN_FLUSH = $null

    . (Join-Path $Harness 'spec_catalog\_portfolio-order.ps1')

    # A queue without the ticket's row: only a flush adds it.
    function Reset-Dirty {
        Write-Utf8 $qp "1`r`n"
        Write-Utf8 $marker (@{ schema = 1; repo = 'proj-a'; repoRoot = $repo; seq = 1; nonce = [guid]::NewGuid().ToString()
                firstAtUtc = '2026-01-01T00:00:00.000Z'; updatedAtUtc = '2026-01-01T00:00:00.000Z'; needsPortfolio = $true; blockLinks = @() } | ConvertTo-Json -Compress)
    }
    function Assert-Flushed {
        Assert-That (-not [IO.File]::Exists($marker)) 'marker still pending'
        Assert-That ([IO.File]::ReadAllText($qp).Contains('proj-a:S0001')) 'queue row not projected'
    }

    Run-Case 'clean spool is a no-op; in-flush leaves the marker' {
        Invoke-SzaDirtyAutoFlush
        Assert-That (-not (Test-Path -LiteralPath 'Function:\Invoke-PqDirtyFlush')) 'library leaked into caller'
        Reset-Dirty
        $env:SZA_PQ_IN_FLUSH = '1'
        try { Invoke-SzaDirtyAutoFlush } finally { $env:SZA_PQ_IN_FLUSH = $null }
        Assert-That ([IO.File]::Exists($marker)) 'flushed inside a flush'
    }
    Run-Case 'Get-PortfolioQueueOrder flushes before reading' {
        Reset-Dirty
        $order = Get-PortfolioQueueOrder -ProjectRoot $repo
        Assert-Flushed
        Assert-That (($order.ids -join ',') -ceq 'S0001') "ids '$($order.ids -join ',')'"
        Assert-That ([string]::IsNullOrEmpty($env:SZA_PQ_IN_FLUSH)) 'SZA_PQ_IN_FLUSH not restored'
    }
    # block-links runs in this process (its `exit` returns here).
    Run-Case 'block-links standalone -Check flushes' {
        Reset-Dirty
        $out = & $BlockLinks -Check -Id S0001 *>&1
        Assert-That ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE - $out"
        Assert-Flushed
    }
    # A live pq process costs more than this suite may: the verb list and its place before the handler are read.
    Run-Case 'static wiring' {
        $pqText = [IO.File]::ReadAllText($Pq)
        Assert-That ($pqText -match "Invoke-SzaDirtyAutoFlush\s*\}\s*if \(\`$Verb -ceq 'doctor'\)") 'flush is not ahead of the verb handler'
        foreach ($v in 'sync', 'arrange', 'pin', 'unpin', 'hold', 'release', 'queue', 'status', 'next', 'dry-run', 'start') {
            Assert-That ($pqText -match "\`$Verb -cin @\([^)]*'$v'") "pq verb $v not covered"
        }
        Assert-That ([IO.File]::ReadAllText($BlockLinks) -match 'if \(\$Check -or \$Sweep -or \$Link -or \$Release\)') 'block-links modes not covered'
    }
} finally {
    foreach ($k in $savedEnv.Keys) { [Environment]::SetEnvironmentVariable($k, $savedEnv[$k]) }
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}
if ($failed) { Write-Host "$failed case(s) failed" -ForegroundColor Red; exit 1 }
exit 0
