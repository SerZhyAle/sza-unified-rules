#requires -Version 7.0
<#
.SYNOPSIS
    TASK-FLOW rule 69: a status move into BlockByOtherTask that would close a dependency cycle is refused
    (CANONR-0691).

.DESCRIPTION
    Throwaway repositories and a throwaway portfolio root; the real update.ps1 and block-links.ps1 of this tree.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$links = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness\spec_catalog\block-links.ps1'))
$update = Join-Path (Split-Path $links) 'update.ps1'
$run = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    try { & $Body; Write-Host "CASE  $Name ... PASS" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "CASE  $Name ... FAIL`n      $($_.Exception.Message)" -ForegroundColor Red }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('block-cycle-entry-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$pf = Join-Path $scratch 'portfolio'
$saved = @{}
foreach ($n in 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_PORTFOLIO_ROOT', 'SZA_BLOCK_LINKS') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }

# $Waits maps a ticket id to its statusNote; a ticket with a note is BlockByOtherTask.
function New-Repo([string] $Root, [Collections.IDictionary] $Waits) {
    New-Item -ItemType Directory -Path (Join-Path $Root 'PLAN') -Force | Out-Null
    $rows = foreach ($id in $Waits.Keys) {
        $note = [string]$Waits[$id]
        $status = if ($note) { 'BlockByOtherTask' } else { 'Draft' }
        [IO.File]::WriteAllText((Join-Path $Root "PLAN\${id}_t.md"), "# Spec: $id`n`n**Status:** $status`n")
        @{ id = $id; name = 't'; status = $status; statusNote = $note; priority = 50; created = '2026-01-01'; updated = '2026-01-01'; file = "PLAN/${id}_t.md" } | ConvertTo-Json -Compress
    }
    [IO.File]::WriteAllText((Join-Path $Root 'PLAN\spec-catalog.jsonl'), (($rows -join "`n") + "`n"))
}
function Set-Portfolio([Collections.IDictionary] $Repos) {
    $list = @(foreach ($k in $Repos.Keys) { @{ key = $k; path = $Repos[$k] } })
    @{ schemaVersion = 1; repos = $list } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $pf 'repos.json')
}

try {
    New-Item -ItemType Directory -Path $pf -Force | Out-Null
    $env:SZA_PORTFOLIO_ROOT = $pf; $env:SZA_PROFILE_PATH = $null

    # S0001 (the umbrella) waits on S0003 through S0002; S0003 then names the umbrella.
    function Invoke-Entry([string] $Root, [string] $TicketId, [string] $Note) {
        $env:SZA_PROJECT_ROOT = $Root
        $out = & $update -Id $TicketId -Status BlockByOtherTask -StatusNote $Note *>&1 | Out-String
        $code = $LASTEXITCODE
        $row = Get-Content -LiteralPath (Join-Path $Root 'PLAN\spec-catalog.jsonl') | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object id -CEQ $TicketId
        [pscustomobject]@{ code = $code; status = $row.status; output = $out.Trim() }
    }

    Run-Case 'the entry that closes a cycle is refused, an unrelated blocker is accepted, -Link writes no back-link' {
        $root = Join-Path $scratch 'entry'
        New-Repo $root ([ordered]@{ S0001 = 'Blocker: S0002'; S0002 = 'Blocker: S0003'; S0003 = ''; S0004 = '' })
        Set-Portfolio @{ ra = $root }
        $env:SZA_BLOCK_LINKS = '0'
        $r = Invoke-Entry $root 'S0003' 'Blocker: S0001'
        Assert-That ($r.code -ne 0 -and $r.status -ceq 'Draft' -and $r.output -cmatch 'CYCLE ra:S0001 -> ra:S0002 -> ra:S0003 -> ra:S0001') "exit $($r.code) $($r.status): $($r.output)"
        $ok = Invoke-Entry $root 'S0003' 'Blocker: S0004'
        Assert-That ($ok.code -eq 0 -and $ok.status -ceq 'BlockByOtherTask') "exit $($ok.code) $($ok.status): $($ok.output)"
        $l = Join-Path $scratch 'link'
        New-Repo $l ([ordered]@{ S0001 = 'Blocker: S0002'; S0002 = 'Blocker: S0001' })
        Set-Portfolio @{ ra = $l }
        $env:SZA_PROJECT_ROOT = $l
        $out = & $links -Link -Id S0001 *>&1 | Out-String
        Assert-That ($LASTEXITCODE -eq 1 -and $out -cmatch 'CYCLE ' -and (Get-Content -Raw (Join-Path $l 'PLAN\S0002_t.md')) -notmatch 'Blocks:') "exit $($LASTEXITCODE): $out"
    }

    Run-Case 'the entry that closes a cycle through two repositories is refused' {
        $a = Join-Path $scratch 'xa'; $b = Join-Path $scratch 'xb'
        New-Repo $a ([ordered]@{ S0001 = 'Blocker: rb:S0002'; S0003 = '' })
        New-Repo $b ([ordered]@{ S0002 = 'Blocker: ra:S0003' })
        Set-Portfolio ([ordered]@{ ra = $a; rb = $b })
        $r = Invoke-Entry $a 'S0003' 'Blocker: S0001'
        Assert-That ($r.code -ne 0 -and $r.status -ceq 'Draft' -and $r.output -cmatch 'CYCLE ra:S0001 -> rb:S0002 -> ra:S0003 -> ra:S0001') "exit $($r.code) $($r.status): $($r.output)"
    }
}
finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ("{0} cases: {1} passed, {2} failed" -f $run, ($run - $failed), $failed)
exit $(if ($failed -eq 0) { 0 } else { 1 })
