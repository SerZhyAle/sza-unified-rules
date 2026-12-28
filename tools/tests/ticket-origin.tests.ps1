#requires -Version 7.0
# CANONR-0679 (TASK-FLOW 0.79): the ledger fields origin and kind in a scratch ledger, and the shipping figures.
[CmdletBinding()]
param([string]$SourceRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path)
$ErrorActionPreference = 'Stop'
$failed = 0
function Assert-That($Name, $Condition) {
    if ($Condition) { "PASS $Name" } else { "FAIL $Name"; $script:failed++ }
}
$scratch = Join-Path $SourceRoot "temp/ticket-origin-$PID"
$catalog = Join-Path $SourceRoot 'tools/harness/spec_catalog'
$saved = @{}
$names = 'SZA_PROJECT_ROOT', 'SZA_PORTFOLIO_ROOT', 'SZA_PQ_NO_PROJECTION', 'SZA_SKIP_RELEASE_QUEUE', 'SZA_TICKET_SOURCE', 'SZA_PASS_TICKET', 'SZA_PQ_IN_SYNC'
foreach ($n in $names) { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
try {
    $null = New-Item -ItemType Directory -Force -Path (Join-Path $scratch 'PLAN')
    Set-Content -LiteralPath (Join-Path $scratch '.sza-profile.json') -Value '{"schemaVersion":"1.0"}'
    $env:SZA_PROJECT_ROOT = $scratch
    $env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
    $null = New-Item -ItemType Directory -Force -Path $env:SZA_PORTFOLIO_ROOT
    # This test exercises origin/kind on robot rows after inserting an owner parent (growing queue).
    Set-Content -LiteralPath (Join-Path $env:SZA_PORTFOLIO_ROOT 'repos.json') -Value '{"schemaVersion":"1.0","robotFiling":{"growingMaxPerPass":10,"growingDailyCap":10,"shrinkingMaxPerPass":10,"shrinkingDailyCap":10},"repos":[]}'
    $env:SZA_PQ_NO_PROJECTION = '1'
    $env:SZA_SKIP_RELEASE_QUEUE = '1'
    function Add-Ticket($Slug, $Source, $Pass) {
        $env:SZA_TICKET_SOURCE = $Source
        $env:SZA_PASS_TICKET = $Pass
        $env:SZA_PQ_IN_SYNC = $null
        $out = & (Join-Path $catalog 'insert.ps1') -Name $Slug -Slug $Slug
        if ($LASTEXITCODE -ne 0) { throw "insert $Slug failed: $out" }
        return [string]@($out)[-1]
    }
    function Read-Row($Id) {
        Get-Content -LiteralPath (Join-Path $scratch 'PLAN/spec-catalog.jsonl') | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object id -CEQ $Id
    }
    $parent = Add-Ticket 'parent-job' '' ''
    $part = Add-Ticket 'part-of-job' 'robot' $parent
    $found = Add-Ticket 'found-on-the-way' 'robot' $parent
    $walk = Add-Ticket 'scen-first-run' 'robot' $parent
    Set-Content -LiteralPath (Join-Path $scratch "PLAN/${parent}_parent-job.md") -Value "# ${parent}_parent-job`n`n**Status:** Draft`n"
    $env:SZA_TICKET_SOURCE = 'robot'; $env:SZA_PASS_TICKET = $parent
    $out = & (Join-Path $catalog 'update.ps1') -Id $parent -Status BlockByOtherTask -StatusNote "Blocker: $part" 2>&1
    Assert-That "park exit 0 ($LASTEXITCODE)" ($LASTEXITCODE -eq 0)
    Assert-That 'owner capture: kind owner, no origin' ((Read-Row $parent).kind -ceq 'owner' -and -not (Read-Row $parent).PSObject.Properties['origin'])
    Assert-That 'split: the awaited child' ((Read-Row $part).kind -ceq 'split' -and (Read-Row $part).origin -ceq $parent)
    Assert-That 'finding: the other child' ((Read-Row $found).kind -ceq 'finding' -and (Read-Row $found).origin -ceq $parent)
    Assert-That 'walk by name' ((Read-Row $walk).kind -ceq 'walk')

    . (Join-Path $SourceRoot 'tools/harness/portfolio/lib/releases.ps1')
    function Get-PqValue($Object, $Name, $Default) {
        if ($Object -is [Collections.IDictionary]) { if ($Object.Contains($Name)) { return $Object[$Name] }; return $Default }
        $p = if ($null -ne $Object) { $Object.PSObject.Properties[$Name] }
        if ($p) { return $p.Value }; return $Default
    }
    function Get-PqRepoPaths($RepoPath) { [pscustomobject]@{ Ledger = Join-Path $RepoPath 'l.jsonl'; Archive = Join-Path $RepoPath 'a.jsonl' } }
    $a = Join-Path $scratch 'a'; $b = Join-Path $scratch 'b'
    $null = New-Item -ItemType Directory -Force -Path $a, $b
    Set-Content -LiteralPath (Join-Path $a 'l.jsonl') -Value @(
        '{"id":"A-1","status":"Implemented","created":"2026-01-01","updated":"2026-01-03 10:00:00"}',
        '{"id":"A-2","status":"Implemented","created":"2026-02-02","updated":"2026-02-02 10:00:00","kind":"split","shipments":[{"release":"1","date":"2026-02-03"}]}')
    Set-Content -LiteralPath (Join-Path $b 'l.jsonl') -Value '{"id":"B-1","status":"Implemented","created":"2026-02-02","updated":"2026-02-02 10:00:00"}'
    $reg = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'a'; path = $a }, [pscustomobject]@{ key = 'b'; path = $b }) }
    $runs = @([pscustomobject]@{ repo = 'a'; id = 'A-2'; costUsd = 1 }, [pscustomobject]@{ repo = 'a'; id = 'A-1'; costUsd = 3 })
    $ship = Get-PqShipFigures -Registry $reg -Runs $runs -Since ([datetime]'2026-02-01')
    $f = $ship.repos.a
    Assert-That 'unshipped count and oldest date' ($f.unshipped -eq 1 -and $f.oldest -ceq '2026-01-03')
    Assert-That 'share of passes and dollars' ($f.shippedPasses -eq 1 -and $f.passes -eq 2 -and $f.shippedCostUsd -eq 1 -and $f.costUsd -eq 4)
    Assert-That 'new tickets by kind' ($f.kinds.split -eq 1 -and $f.kinds.Count -eq 1)
    Assert-That 'no shipment records is said' (-not $ship.repos.b.records -and (@(Format-PqShipLines $ship) -match '^  b\s+no shipment records').Count -eq 1)
}
finally {
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failed) { "ticket-origin: $failed case(s) failed"; exit 1 }
'ticket-origin: all cases passed'
