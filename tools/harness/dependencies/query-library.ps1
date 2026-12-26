#requires -Version 7.5
<#
.SYNOPSIS
    Look components up in the merged dependency catalog (catalog.json).

.DESCRIPTION
    Every given filter must match (AND). -Project: a using project key. -Risk: triage band (P0..P4, untriaged).
    -License: the research SPDX id or raw license text contains the value (case-insensitive). -Verdict: research verdict.
    -Component: componentId contains the value (case-insensitive; wildcards allowed). -SharedOnly: used by two or more
    projects. -Json prints the matching components as a JSON array; otherwise one line per component.

.PARAMETER LibraryRoot
    The library folder. Default: dependency-library under SZA_CONTRACTS_ROOT, else under the shared catalog root.

Exit codes: 0 query ran (zero matches is a valid answer), 2 catalog.json missing or unreadable.
#>
[CmdletBinding()]
param(
    [string] $LibraryRoot,
    [string] $Project,
    [string] $Risk,
    [string] $License,
    [string] $Verdict,
    [string] $Component,
    [switch] $SharedOnly,
    [switch] $Json
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lib.ps1')

$LibraryRoot = Resolve-DlLibraryRoot $LibraryRoot
$catalogPath = Join-Path $LibraryRoot 'catalog.json'
if (-not (Test-SzaFileDoPath -Path $catalogPath -PathType Leaf)) { Write-Host "query-library: catalog.json not found in $LibraryRoot (run merge-library.ps1)"; exit 2 }
try { $catalog = Read-DlJson $catalogPath } catch { Write-Host "query-library: catalog.json unreadable: $($_.Exception.Message)"; exit 2 }

function Get-Keys($c) { return ,@($c.usedBy | ForEach-Object { $_.projectKey } | Select-Object -Unique) }

$hits = @($catalog.components | Where-Object {
        $c = $_
        $ok = $true
        if ($Project) { $ok = $ok -and ((Get-Keys $c) -contains $Project) }
        if ($Risk) { $ok = $ok -and ($c.triageBand -eq $Risk) }
        if ($Component) { $ok = $ok -and ($c.componentId -like "*$Component*") }
        if ($SharedOnly) { $ok = $ok -and ((Get-Keys $c).Count -ge 2) }
        if ($License) {
            $has = Test-DlHas $c 'research'
            $ok = $ok -and $has -and (($c.research.license.spdx -like "*$License*") -or ($c.research.license.raw -like "*$License*"))
        }
        if ($Verdict) {
            $has = Test-DlHas $c 'research'
            $ok = $ok -and $has -and ($c.research.research.verdict -eq $Verdict)
        }
        $ok
    })

if ($Json) {
    if ($hits.Count -eq 0) { Write-Output '[]' } else { Write-Output (ConvertTo-Json -InputObject $hits -Depth 30) }
    exit 0
}
foreach ($c in $hits) {
    $lic = if (Test-DlHas $c 'research') { $c.research.license.spdx } else { '-' }
    $ver = if (Test-DlHas $c 'research') { $c.research.research.verdict } else { '-' }
    $keys = @(Get-Keys $c)
    Write-Output ("{0}  {1}  projects={2} ({3})  license={4}  verdict={5}" -f $c.triageBand, $c.componentId, $keys.Count, ($keys -join ','), $lic, $ver)
}
Write-Host "query-library: $($hits.Count) match(es)"
exit 0
