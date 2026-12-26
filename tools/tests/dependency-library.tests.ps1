#requires -Version 7.5
<#
.SYNOPSIS
    Cases for the dependency-library tools under tools/harness/dependencies (contract DEPENDENCY-LIBRARY).
.DESCRIPTION
    Runs the three scripts in-process against a throwaway library under the system temp directory; the shared
    catalog's conformance vectors are only read. Cases: 1 the valid vector passes validate-inventory; 2 every case of
    the invalid vector is rejected (exit 1); 3 -All over a scratch library, a bad research enum and a bad file name
    are caught; 4 merge is deterministic apart from generatedAt and research files stay byte-identical; 5 a re-scan of
    a project keeps research, drops usedBy of a removed usage and marks the component unused; 6 triage bands follow
    contract rule 6 and a component without research is untriaged; 7 unknown fields survive in the catalog; 8 query
    filters -Project -Risk -License -Verdict -Component -SharedOnly -Json; 9 stage3Tickets round-trips into
    catalog.json and renders deterministically in SUMMARY.md only when non-empty.
#>
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$tools = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness\dependencies'))
$catalogRoot = if ($env:SZA_CONTRACTS_ROOT) { $env:SZA_CONTRACTS_ROOT } else { 'P:\Contracts' }
$vectors = Join-Path $catalogRoot 'dependency-library\conformance'
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
function Invoke-Tool([string] $Name, [hashtable] $Params) {
    $global:LASTEXITCODE = 0
    $out = & (Join-Path $tools $Name) @Params 6>&1 | ForEach-Object { "$_" }
    return [pscustomobject]@{ Exit = $LASTEXITCODE; Out = @($out) }
}
$utf8 = [Text.UTF8Encoding]::new($false)
function Save-Json([string] $Path, $Obj) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
    [IO.File]::WriteAllText($Path, ($Obj | ConvertTo-Json -Depth 20), $utf8)
}
function New-Usage([string] $Id, [string] $Coupling = 'isolated', [string] $Scope = 'runtime', [string] $Kind = 'direct') {
    return [ordered]@{ componentId = $Id; version = '1.0'; directOrTransitive = $Kind; scope = $Scope; couplingLevel = $Coupling; usedFor = 'x'; entryPoints = @(); licenseObserved = 'MIT'; patentFlags = @(); notes = '' }
}
function New-Project([string] $Key, $Usages) {
    return [ordered]@{ schema = '1'; projectKey = $Key; repoName = $Key; scannedAt = '2026-12-25T12:00:00Z'; ecosystems = @('npm'); manifestsScanned = @('m'); usages = @($Usages) }
}
function New-Research([string] $Id, [string] $Copyleft = 'none', [string] $Level = 'none', [bool] $Paid = $false, [string] $Verdict = 'keep', [string] $Rewrite = 'large', [string] $Spdx = 'MIT') {
    return [ordered]@{
        schema = '1'; componentId = $Id
        license = [ordered]@{ spdx = $Spdx; raw = $Spdx; copyleftKind = $Copyleft; commercialUseAllowed = 'yes'; attributionRequired = $true; sourceDisclosureRequired = $false; policyNotes = ''; verifiedFrom = 'https://example.test/l'; verifiedAt = '2026-12-25T12:00:00Z' }
        patentRoyaltyRisk = [ordered]@{ level = $Level; paidOrDualLicensed = $Paid; patentEncumbered = $false; codecOrStandardPatents = @(); royaltyTrigger = ''; notes = '' }
        research = [ordered]@{ verdict = $Verdict; rewriteComplexity = $Rewrite; alternatives = @(); rationale = 'r'; researchedAt = '2026-12-25T12:00:00Z'; ownerDecision = 'pending' }
    }
}
function Test-DlHasProp($o, [string] $n) { return $o.PSObject.Properties.Name -contains $n }
function Get-Hash([string] $Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
function Read-Catalog([string] $Lib) { return (Get-Content -LiteralPath (Join-Path $Lib 'catalog.json') -Raw | ConvertFrom-Json -DateKind String) }

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('deplib-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$lib = Join-Path $scratch 'lib'
try {
    New-Item -ItemType Directory -Force -Path $lib | Out-Null
    Save-Json (Join-Path $lib 'projects\app-a.json') (New-Project 'app-a' @((New-Usage 'npm:left-pad'), (New-Usage 'binary:ffmpeg' 'deep' 'runtime' 'bundled-binary'), (New-Usage 'npm:eslint' 'isolated' 'build' 'build-tool')))
    Save-Json (Join-Path $lib 'projects\app-b.json') (New-Project 'app-b' @((New-Usage 'npm:left-pad'), (New-Usage 'nuget:Strong.Lib'), (New-Usage 'nuget:Weak.Lib'), (New-Usage 'nuget:Trivial.Lib'), (New-Usage 'nuget:Deep.Unknown' 'core-architecture'), (New-Usage 'nuget:No.Research')))
    $res = @(
        (New-Research 'npm:left-pad' 'none' 'none' $false 'rewrite-self' 'trivial'),
        (New-Research 'binary:ffmpeg' 'weak' 'high' $false 'keep' 'impractical' 'LGPL-2.1-or-later'),
        (New-Research 'nuget:Strong.Lib' 'strong' 'none' $false 'keep' 'large' 'GPL-3.0-only'),
        (New-Research 'nuget:Weak.Lib' 'weak' 'none' $false 'keep' 'large' 'MPL-2.0'),
        (New-Research 'nuget:Trivial.Lib' 'none' 'none' $false 'keep' 'small'),
        (New-Research 'nuget:Deep.Unknown' 'unknown' 'none' $false 'undecided' 'large' 'NOASSERTION'),
        (New-Research 'npm:eslint' 'none' 'none' $false 'keep' 'large'),
        (New-Research 'npm:orphan' 'none' 'none' $false 'keep' 'large'))
    $res[7].research['x-futureField'] = 'preserved'
    foreach ($r in $res) { Save-Json (Join-Path $lib ('research\' + ($r.componentId.ToLowerInvariant() -replace '^([^:]+):', '$1__' -replace '[^a-z0-9._-]', '_') + '.json')) $r }

    Run-Case '1 valid conformance vector passes' {
        $r = Invoke-Tool 'validate-inventory.ps1' @{ Path = (Join-Path $vectors 'valid-project.json') }
        Assert-That ($r.Exit -eq 0) "expected exit 0, got $($r.Exit): $($r.Out -join ' | ')"
    }
    Run-Case '2 every invalid vector case is rejected' {
        $cases = (Get-Content -LiteralPath (Join-Path $vectors 'invalid-project.json') -Raw | ConvertFrom-Json -DateKind String).cases
        Assert-That (@($cases).Count -ge 5) 'expected at least 5 invalid cases'
        foreach ($c in $cases) {
            $f = Join-Path $scratch ("case-$($c.name).json")
            [IO.File]::WriteAllText($f, ($c.project | ConvertTo-Json -Depth 20), $utf8)
            $r = Invoke-Tool 'validate-inventory.ps1' @{ Path = $f }
            Assert-That ($r.Exit -eq 1) "case $($c.name): expected exit 1, got $($r.Exit)"
        }
    }
    Run-Case '3 -All accepts the scratch library, then catches a bad enum and a bad file name' {
        $r = Invoke-Tool 'validate-inventory.ps1' @{ All = [switch]$true; LibraryRoot = $lib }
        Assert-That ($r.Exit -eq 0) "expected exit 0, got $($r.Exit): $($r.Out -join ' | ')"
        $bad = New-Research 'npm:bad-enum'; $bad.license.copyleftKind = 'viral'
        $f = Join-Path $lib 'research\npm__bad-enum.json'; Save-Json $f $bad
        $r = Invoke-Tool 'validate-inventory.ps1' @{ All = [switch]$true; LibraryRoot = $lib }
        Assert-That ($r.Exit -eq 1 -and ($r.Out -join ' ') -match 'copyleftKind') "bad enum not caught: $($r.Exit)"
        Remove-Item -LiteralPath $f
        $wrong = Join-Path $lib 'projects\wrong-name.json'; Save-Json $wrong (New-Project 'other-key' @())
        $r = Invoke-Tool 'validate-inventory.ps1' @{ All = [switch]$true; LibraryRoot = $lib }
        Assert-That ($r.Exit -eq 1 -and ($r.Out -join ' ') -match 'differs from the file name') "name mismatch not caught: $($r.Exit)"
        Remove-Item -LiteralPath $wrong
    }
    $before = @{}; foreach ($f in [IO.Directory]::GetFiles((Join-Path $lib 'research'))) { $before[$f] = Get-Hash $f }
    Run-Case '4 merge is deterministic and leaves research untouched' {
        $r = Invoke-Tool 'merge-library.ps1' @{ LibraryRoot = $lib }
        Assert-That ($r.Exit -eq 0) "merge exit $($r.Exit): $($r.Out -join ' | ')"
        $c1 = Read-Catalog $lib; $s1 = Get-Content -LiteralPath (Join-Path $lib 'SUMMARY.md') -Raw
        Remove-Item -LiteralPath (Join-Path $lib 'catalog.json'), (Join-Path $lib 'SUMMARY.md')
        $r = Invoke-Tool 'merge-library.ps1' @{ LibraryRoot = $lib }
        $c2 = Read-Catalog $lib; $s2 = Get-Content -LiteralPath (Join-Path $lib 'SUMMARY.md') -Raw
        $c1.generatedAt = ''; $c2.generatedAt = ''
        Assert-That (($c1 | ConvertTo-Json -Depth 30) -ceq ($c2 | ConvertTo-Json -Depth 30)) 'catalog differs between merges'
        Assert-That ($s1 -ceq $s2) 'SUMMARY.md differs between merges'
        foreach ($f in $before.Keys) { Assert-That ((Get-Hash $f) -eq $before[$f]) "research file changed: $f" }
        Assert-That ($s1 -match '## P0 \(1\)' -and $s1 -match 'Shared by two or more projects') 'SUMMARY.md misses band or shared section'
    }
    Run-Case '5 re-scan keeps research and marks a dropped component unused' {
        Save-Json (Join-Path $lib 'projects\app-b.json') (New-Project 'app-b' @((New-Usage 'npm:left-pad'), (New-Usage 'nuget:Strong.Lib'), (New-Usage 'nuget:Weak.Lib'), (New-Usage 'nuget:Trivial.Lib'), (New-Usage 'nuget:Deep.Unknown' 'core-architecture'), (New-Usage 'nuget:No.Research'), (New-Usage 'nuget:Brand.New')))
        $r = Invoke-Tool 'merge-library.ps1' @{ LibraryRoot = $lib }
        Assert-That ($r.Exit -eq 0) "merge exit $($r.Exit)"
        $cat = Read-Catalog $lib
        $new = @($cat.components | Where-Object componentId -eq 'nuget:Brand.New')
        Assert-That ($new.Count -eq 1 -and $new[0].triageBand -eq 'untriaged' -and -not (Test-DlHasProp $new[0] 'research')) 'new component must be untriaged without research'
        Save-Json (Join-Path $lib 'projects\app-a.json') (New-Project 'app-a' @((New-Usage 'binary:ffmpeg' 'deep' 'runtime' 'bundled-binary')))
        $r = Invoke-Tool 'merge-library.ps1' @{ LibraryRoot = $lib }
        $cat = Read-Catalog $lib
        $lp = @($cat.components | Where-Object componentId -eq 'npm:eslint')[0]
        Assert-That ($lp.unused -eq $true -and (Test-DlHasProp $lp 'research') -and $lp.research.research.ownerDecision -eq 'pending') 'dropped component must stay with research, marked unused'
        foreach ($f in $before.Keys) { Assert-That ((Get-Hash $f) -eq $before[$f]) "research file changed: $f" }
    }
    Run-Case '6 triage bands follow contract rule 6' {
        $cat = Read-Catalog $lib
        $band = @{}; foreach ($c in $cat.components) { $band[$c.componentId] = $c.triageBand }
        $want = @{ 'binary:ffmpeg' = 'P0'; 'nuget:Strong.Lib' = 'P1'; 'nuget:Weak.Lib' = 'P2'; 'nuget:Deep.Unknown' = 'P2'; 'npm:left-pad' = 'P3'; 'nuget:Trivial.Lib' = 'P3'; 'npm:eslint' = 'P4'; 'nuget:No.Research' = 'untriaged' }
        foreach ($k in $want.Keys) { Assert-That ($band[$k] -ceq $want[$k]) "$k expected $($want[$k]) got $($band[$k])" }
    }
    Run-Case '7 unknown research field survives into the catalog' {
        $o = @((Read-Catalog $lib).components | Where-Object componentId -eq 'npm:orphan')[0]
        Assert-That ($o.research.research.'x-futureField' -eq 'preserved') 'x-futureField lost'
    }
    Run-Case '8 query filters' {
        Save-Json (Join-Path $lib 'projects\app-a.json') (New-Project 'app-a' @((New-Usage 'npm:left-pad'), (New-Usage 'binary:ffmpeg' 'deep' 'runtime' 'bundled-binary')))
        Assert-That ((Invoke-Tool 'merge-library.ps1' @{ LibraryRoot = $lib }).Exit -eq 0) 'merge before query'
        function Q([hashtable] $a) { $a['LibraryRoot'] = $lib; $a['Json'] = [switch]$true; $r = Invoke-Tool 'query-library.ps1' $a; Assert-That ($r.Exit -eq 0) "query exit $($r.Exit)"; return ,@($r.Out -join "`n" | ConvertFrom-Json) }
        Assert-That ((Q @{ Project = 'app-b' }).Count -eq 7) '-Project app-b should give 7'
        Assert-That ((Q @{ Risk = 'P1' }).componentId -ceq 'nuget:Strong.Lib') '-Risk P1'
        Assert-That ((Q @{ License = 'gpl-3' }).componentId -ceq 'nuget:Strong.Lib') '-License gpl-3'
        Assert-That ((Q @{ Verdict = 'rewrite-self' }).componentId -ceq 'npm:left-pad') '-Verdict rewrite-self'
        Assert-That ((Q @{ Component = 'ffmpeg' }).componentId -ceq 'binary:ffmpeg') '-Component ffmpeg'
        Assert-That ((Q @{ SharedOnly = [switch]$true }).componentId -ceq 'npm:left-pad') '-SharedOnly'
        Assert-That ((Q @{ Project = 'app-a'; Risk = 'P4' }).Count -eq 0) 'combined filters must AND'
        $r = Invoke-Tool 'query-library.ps1' @{ LibraryRoot = $lib; Risk = 'P0' }
        Assert-That ($r.Exit -eq 0 -and ($r.Out -join ' ') -match 'binary:ffmpeg') 'plain output'
        $r = Invoke-Tool 'query-library.ps1' @{ LibraryRoot = (Join-Path $scratch 'none') }
        Assert-That ($r.Exit -eq 2) 'missing catalog must exit 2'
    }
    Run-Case '9 stage3Tickets round-trips into catalog and renders deterministically in SUMMARY.md' {
        $summaryPath = Join-Path $lib 'SUMMARY.md'
        $baseSummary = Get-Content -LiteralPath $summaryPath -Raw
        Assert-That ($baseSummary -notmatch '## Stage 3 approval proposals') 'baseline SUMMARY.md must omit Stage 3 section'

        $lpPath = Join-Path $lib 'research\npm__left-pad.json'
        $lpObj = Get-Content -LiteralPath $lpPath -Raw | ConvertFrom-Json -DateKind String
        $lpObj.research | Add-Member -NotePropertyName 'stage3Tickets' -NotePropertyValue @() -Force
        Save-Json $lpPath $lpObj
        Assert-That ((Invoke-Tool 'merge-library.ps1' @{ LibraryRoot = $lib }).Exit -eq 0) 'merge with empty stage3Tickets'
        $emptySummary = Get-Content -LiteralPath $summaryPath -Raw
        Assert-That ($emptySummary -notmatch '## Stage 3 approval proposals') 'empty stage3Tickets must omit Stage 3 section'

        $map = [ordered]@{
            'binary__ffmpeg.json'   = @('app-a:T0003')
            'nuget__strong.lib.json' = @('app-b:T0004')
            'nuget__weak.lib.json'  = @('app-b:T0002', 'app-a:T0001', 'app-a:T0001')
        }
        foreach ($fn in $map.Keys) {
            $p = Join-Path $lib "research\$fn"
            $obj = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json -DateKind String
            $obj.research | Add-Member -NotePropertyName 'stage3Tickets' -NotePropertyValue @($map[$fn]) -Force
            Save-Json $p $obj
        }
        $vr = Invoke-Tool 'validate-inventory.ps1' @{ All = [switch]$true; LibraryRoot = $lib }
        Assert-That ($vr.Exit -eq 0) "validate-inventory failed: $($vr.Out -join ' | ')"
        Assert-That ((Invoke-Tool 'merge-library.ps1' @{ LibraryRoot = $lib }).Exit -eq 0) 'merge #1 with stage3Tickets'
        $s1 = Get-Content -LiteralPath $summaryPath -Raw
        Assert-That ((Invoke-Tool 'merge-library.ps1' @{ LibraryRoot = $lib }).Exit -eq 0) 'merge #2 with stage3Tickets'
        $s2 = Get-Content -LiteralPath $summaryPath -Raw
        Assert-That ($s1 -ceq $s2) 'SUMMARY.md must be deterministic with stage3Tickets'

        $cat = Read-Catalog $lib
        foreach ($cid in 'binary:ffmpeg', 'nuget:Strong.Lib', 'nuget:Weak.Lib') {
            $entry = @($cat.components | Where-Object componentId -eq $cid)[0]
            Assert-That (Test-DlHasProp $entry.research.research 'stage3Tickets') "$cid missing stage3Tickets in catalog.json"
        }

        Assert-That ($s1 -match '## Stage 3 approval proposals') 'SUMMARY.md missing Stage 3 heading'
        $stage3Section = ($s1 -split '## Stage 3 approval proposals', 2)[1]
        Assert-That ($stage3Section -match '\| Band \| Component \| Verdict \| Stage 3 proposals \|') 'missing Stage 3 table header'
        $iP0 = $stage3Section.IndexOf('| P0 | binary:ffmpeg | keep | app-a:T0003 |')
        $iP1 = $stage3Section.IndexOf('| P1 | nuget:Strong.Lib | keep | app-b:T0004 |')
        $iP2 = $stage3Section.IndexOf('| P2 | nuget:Weak.Lib | keep | app-a:T0001, app-b:T0002 |')
        Assert-That ($iP0 -ge 0 -and $iP1 -gt $iP0 -and $iP2 -gt $iP1) "unexpected Stage 3 row ordering or dedup: $stage3Section"
        Assert-That ($stage3Section -notmatch 'npm:left-pad') 'empty stage3Tickets component must not appear in Stage 3 section'
    }
}
finally { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host "dependency-library: $passed of $run passed"
if ($failed -gt 0) { exit 1 }
exit 0
