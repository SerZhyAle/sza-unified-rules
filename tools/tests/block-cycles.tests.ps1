#requires -Version 7.0
<#
.SYNOPSIS
    TASK-FLOW rule 69: block-links reports dependency cycles, inside one repository and across repositories.

.DESCRIPTION
    Throwaway repositories (keys ra and rb) and a throwaway portfolio root; the real block-links.ps1 of this tree.
    -DryRun keeps the fixtures unchanged, so one set serves every case. Cases: a two-ticket local cycle; a cycle of
    length four through two repositories (rb has its own ticket id grammar) on -Link and -Sweep, and with -AllRepos
    (two child processes, over the fast budget) once under -Sweep -AllRepos; a
    diamond without a cycle reports nothing. Chain roots of -Sweep -DryRun: a chain of three, two dependents of one
    root and an unreadable blocker, beside a cycle.
#>
[CmdletBinding()]
param([switch] $AllRepos)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$links = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness\spec_catalog\block-links.ps1'))
$run = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    try { & $Body; Write-Host "CASE  $Name ... PASS" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "CASE  $Name ... FAIL`n      $($_.Exception.Message)" -ForegroundColor Red }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('block-cycles-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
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
function Invoke-Links([string] $Root, [string[]] $ScriptArgs) {
    $env:SZA_PROJECT_ROOT = $Root
    $named = @{ Sweep = $ScriptArgs -contains '-Sweep'; Link = $ScriptArgs -contains '-Link'; AllRepos = $ScriptArgs -contains '-AllRepos'; DryRun = $true }
    $at = [Array]::IndexOf($ScriptArgs, '-Id')
    if ($at -ge 0) { $named.Id = $ScriptArgs[$at + 1] }
    # In this process (a script's exit only leaves that script): a pwsh start per call costs most of the budget.
    $out = & $links @named *>&1 | Out-String
    $cycles = @($out -split '\r?\n' | Where-Object { $_ -match '^block-links: CYCLE ' })
    $roots = @($out -split '\r?\n' | Where-Object { $_ -match '^block-links: ROOT ' })
    [pscustomobject]@{ code = $LASTEXITCODE; cycles = $cycles; roots = $roots; output = $out.Trim() }
}

try {
    New-Item -ItemType Directory -Path $pf -Force | Out-Null
    $env:SZA_PORTFOLIO_ROOT = $pf; $env:SZA_PROFILE_PATH = $null

    Run-Case 'a two-ticket local cycle is one line and exit 1' {
        $root = Join-Path $scratch 'local'
        New-Repo $root ([ordered]@{ S0001 = 'Blocker: S0002'; S0002 = 'Blocker: S0001' })
        Set-Portfolio @{ ra = $root }
        $r = Invoke-Links $root @('-Sweep', '-DryRun')
        Assert-That ($r.code -eq 1) "exit $($r.code): $($r.output)"
        Assert-That (($r.cycles -join ';') -ceq 'block-links: CYCLE ra:S0001 -> ra:S0002 -> ra:S0001') $r.output
    }

    Run-Case 'a cycle of four through two repositories is printed once' {
        $a = Join-Path $scratch 'ra'; $b = Join-Path $scratch 'rb'
        New-Repo $a ([ordered]@{ S0001 = 'Blocker: rb:BB-1'; S0002 = 'Blocker: S0001' })
        New-Repo $b ([ordered]@{ 'BB-1' = 'Blocker: BB-2'; 'BB-2' = 'Blocker: ra:S0002' })
        '{"grammar":{"ticketIdPattern":"^BB-\\d+$"}}' | Set-Content -LiteralPath (Join-Path $b '.sza-profile.json')
        Set-Portfolio ([ordered]@{ ra = $a; rb = $b })
        $want = 'block-links: CYCLE ra:S0001 -> rb:BB-1 -> rb:BB-2 -> ra:S0002 -> ra:S0001'
        $sweep = @('-Sweep', '-DryRun') + @(if ($AllRepos) { '-AllRepos' })
        $all = Invoke-Links $a $sweep
        Assert-That ($all.code -eq 1 -and ($all.cycles -join ';') -ceq $want) "exit $($all.code): $($all.output)"
        $one = Invoke-Links $a @('-Link', '-Id', 'S0002', '-DryRun')
        Assert-That ($one.code -eq 1 -and ($one.cycles -join ';') -ceq $want) "exit $($one.code): $($one.output)"
    }

    Run-Case 'a diamond without a cycle reports nothing' {
        $root = Join-Path $scratch 'diamond'
        New-Repo $root ([ordered]@{ S0001 = 'Blocker: S0002, S0003'; S0002 = 'Blocker: S0004'; S0003 = 'Blocker: S0004'; S0004 = '' })
        Set-Portfolio @{ ra = $root }
        $r = Invoke-Links $root @('-Sweep', '-DryRun')
        Assert-That ($r.code -eq 0 -and $r.cycles.Count -eq 0) "exit $($r.code): $($r.output)"
    }

    Run-Case 'chain roots: sizes and order, an unreadable one is unknown, a cycle holds no root' {
        $root = Join-Path $scratch 'roots'
        New-Repo $root ([ordered]@{ S0001 = 'Blocker: S0002'; S0002 = 'Blocker: S0003'; S0003 = ''
                S0004 = 'Blocker: S0005'; S0005 = 'Blocker: S0004'; S0006 = 'Blocker: nowhere:S0001'
                S0007 = 'Blocker: S0009'; S0008 = 'Blocker: S0009'; S0009 = '' })
        Set-Portfolio @{ ra = $root }
        $r = Invoke-Links $root @('-Sweep', '-DryRun')
        # S0003 ends a chain of three, S0009 has two direct dependents.
        $want = 'block-links: ROOT ra:S0003 (Draft) holds 2;block-links: ROOT ra:S0009 (Draft) holds 2;block-links: ROOT nowhere:S0001 (unknown) holds 1, 1 in other projects'
        Assert-That ($r.cycles.Count -eq 1 -and ($r.roots -join ';') -ceq $want) $r.output
    }

}
finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ("{0} cases: {1} passed, {2} failed" -f $run, ($run - $failed), $failed)
exit $(if ($failed -eq 0) { 0 } else { 1 })
