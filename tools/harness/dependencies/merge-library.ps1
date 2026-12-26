#requires -Version 7.5
<#
.SYNOPSIS
    Merge the dependency library into catalog.json and SUMMARY.md (contract DEPENDENCY-LIBRARY rules 5-8).

.DESCRIPTION
    Reads projects/*.json and research/*.json under -LibraryRoot and writes catalog.json (components sorted by
    componentId, usedBy sorted by projectKey, the research record embedded unchanged, the computed triageBand) and
    SUMMARY.md grouped by band and by cross-project usage count. Research files are only read, never rewritten, so a
    re-scan of projects keeps every research record and its ownerDecision. A component no project uses keeps its
    research and is marked unused. Output is deterministic apart from generatedAt.

    Refuses to merge (exit 1) when a project or research file fails validation.

.PARAMETER LibraryRoot
    The library folder. Default: dependency-library under SZA_CONTRACTS_ROOT, else under the shared catalog root.

Exit codes: 0 merged, 1 invalid input, 2 library not found.
#>
[CmdletBinding()]
param([string] $LibraryRoot)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lib.ps1')

$LibraryRoot = Resolve-DlLibraryRoot $LibraryRoot
if (-not (Test-SzaFileDoPath -Path $LibraryRoot -PathType Container)) { Write-Host "merge-library: library not found: $LibraryRoot"; exit 2 }

function Read-DlFolder([string] $Sub) {
    $dir = Join-Path $LibraryRoot $Sub
    $out = @()
    if (Test-SzaFileDoPath -Path $dir -PathType Container) {
        foreach ($f in (@(Get-SzaFileDoChildFiles -Path $dir -Filter '*.json' | ForEach-Object { $_.FullName }) | Sort-Object { [IO.Path]::GetFileName($_) } -CaseSensitive)) { $out += , @($f, (Read-DlJson $f)) }
    }
    return , $out
}

$projects = Read-DlFolder 'projects'
$research = Read-DlFolder 'research'
$bad = 0
foreach ($p in $projects) {
    $name = [IO.Path]::GetFileNameWithoutExtension($p[0])
    foreach ($e in (Test-DlProject $p[1] $name $name)) { Write-Host "$($p[0]): $e"; $bad++ }
}
foreach ($r in $research) {
    $name = [IO.Path]::GetFileNameWithoutExtension($r[0])
    foreach ($e in (Test-DlResearch $r[1] $name)) { Write-Host "$($r[0]): $e"; $bad++ }
}
if ($bad -gt 0) { Write-Host "merge-library: $bad validation error(s); nothing written"; exit 1 }

$byId = @{}
foreach ($r in $research) { $byId[$r[1].componentId] = $r[1] }
$usedBy = @{}
$usages = @{}
foreach ($p in $projects) {
    foreach ($u in $p[1].usages) {
        if (-not $usedBy.ContainsKey($u.componentId)) { $usedBy[$u.componentId] = [System.Collections.Generic.List[object]]::new(); $usages[$u.componentId] = [System.Collections.Generic.List[object]]::new() }
        $usedBy[$u.componentId].Add([ordered]@{ projectKey = $p[1].projectKey; version = $u.version; scope = $u.scope; couplingLevel = $u.couplingLevel })
        $usages[$u.componentId].Add($u)
    }
}
$ids = @($byId.Keys) + @($usedBy.Keys) | Sort-Object -Unique -CaseSensitive
$components = foreach ($id in ($ids | Sort-Object -CaseSensitive)) {
    $res = if ($byId.ContainsKey($id)) { $byId[$id] } else { $null }
    $ub = @(if ($usedBy.ContainsKey($id)) { $usedBy[$id] | Sort-Object { $_.projectKey }, { $_.version } -CaseSensitive })
    $us = @(if ($usages.ContainsKey($id)) { $usages[$id] })
    $band = Get-DlTriageBand $res $us
    # A component only build/test/installer-scoped or a build tool / runtime sdk and with no flag above is P4 already; nothing else to add.
    $entry = [ordered]@{ componentId = $id; triageBand = $band }
    if ($ub.Count -eq 0) { $entry['unused'] = $true }
    $entry['usedBy'] = $ub
    if ($null -ne $res) { $entry['research'] = $res }
    $entry
}
$components = @($components)
$catalog = [ordered]@{ schema = '1'; generatedAt = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); components = $components }
Set-SzaFileDoText -Path (Join-Path $LibraryRoot 'catalog.json') -Content (($catalog | ConvertTo-Json -Depth 30) + "`n") -Replace

$nl = "`n"
$sb = [Text.StringBuilder]::new()
[void]$sb.Append("# Dependency library summary$nl$nl")
[void]$sb.Append("Generated from catalog.json by merge-library.ps1; never hand-edit.$nl$nl")
[void]$sb.Append("Components: $($components.Count)$nl$nl")
foreach ($band in 'P0', 'P1', 'P2', 'P3', 'P4', 'untriaged') {
    $rows = @($components | Where-Object { $_.triageBand -eq $band })
    [void]$sb.Append("## $band ($($rows.Count))$nl$nl")
    if ($rows.Count -eq 0) { [void]$sb.Append("None.$nl$nl"); continue }
    [void]$sb.Append("| Component | Projects | Used by | License | Verdict |$nl| --- | ---: | --- | --- | --- |$nl")
    foreach ($c in ($rows | Sort-Object @{ Expression = { @($_.usedBy | ForEach-Object { $_.projectKey } | Select-Object -Unique).Count }; Descending = $true }, @{ Expression = { $_.componentId } } )) {
        $keys = @($c.usedBy | ForEach-Object { $_.projectKey } | Select-Object -Unique)
        $lic = if ($c.Contains('research')) { $c.research.license.spdx } else { '-' }
        $ver = if ($c.Contains('research')) { $c.research.research.verdict } else { '-' }
        $used = if ($keys.Count -gt 0) { $keys -join ', ' } else { 'unused' }
        [void]$sb.Append("| $($c.componentId) | $($keys.Count) | $used | $lic | $ver |$nl")
    }
    [void]$sb.Append($nl)
}
[void]$sb.Append("## Shared by two or more projects$nl$nl")
$shared = @($components | Where-Object { @($_.usedBy | ForEach-Object { $_.projectKey } | Select-Object -Unique).Count -ge 2 } | Sort-Object @{ Expression = { @($_.usedBy | ForEach-Object { $_.projectKey } | Select-Object -Unique).Count }; Descending = $true }, @{ Expression = { $_.componentId } })
if ($shared.Count -eq 0) { [void]$sb.Append("None.$nl") }
else {
    [void]$sb.Append("| Component | Projects | Band |$nl| --- | ---: | --- |$nl")
    foreach ($c in $shared) { [void]$sb.Append("| $($c.componentId) | $(@($c.usedBy | ForEach-Object { $_.projectKey } | Select-Object -Unique).Count) | $($c.triageBand) |$nl") }
}
function Get-DlStage3Tickets($Component) {
    if (-not $Component.Contains('research') -or -not (Test-DlHas $Component.research 'research')) { return ,@() }
    $res = $Component.research.research
    if (-not (Test-DlHas $res 'stage3Tickets')) { return ,@() }
    $raw = $res.stage3Tickets
    if ($null -eq $raw -or $raw -is [string] -or $raw -isnot [System.Collections.IEnumerable]) { return ,@() }
    $items = @($raw | Where-Object { $_ -is [string] -and -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_.Trim() } | Sort-Object -Unique -CaseSensitive)
    return ,$items
}
$bandOrder = @{ P0 = 0; P1 = 1; P2 = 2; P3 = 3; P4 = 4; untriaged = 5 }
$stage3 = @($components | Where-Object { (Get-DlStage3Tickets $_).Count -gt 0 } | Sort-Object -CaseSensitive @{ Expression = { if ($bandOrder.ContainsKey($_.triageBand)) { $bandOrder[$_.triageBand] } else { 99 } } }, @{ Expression = { $_.componentId } })
if ($stage3.Count -gt 0) {
    [void]$sb.Append("$nl$nl## Stage 3 approval proposals$nl$nl")
    [void]$sb.Append("| Band | Component | Verdict | Stage 3 proposals |$nl| --- | --- | --- | --- |$nl")
    foreach ($c in $stage3) {
        $tickets = (Get-DlStage3Tickets $c) -join ', '
        $ver = $c.research.research.verdict
        [void]$sb.Append("| $($c.triageBand) | $($c.componentId) | $ver | $tickets |$nl")
    }
}
Set-SzaFileDoText -Path (Join-Path $LibraryRoot 'SUMMARY.md') -Content $sb.ToString() -Replace
Write-Host "merge-library: $($components.Count) component(s) written to catalog.json and SUMMARY.md"
exit 0
