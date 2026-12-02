#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-0295, TASK-FLOW 0.55 rules 14 and 16: sequential per-project release numbering, ship guards, retired
  -KeepCurrent, and compliance check SZA-REL02.
.DESCRIPTION
  Runs in-process against throwaway repositories under the system temp directory.

  Cases:
    double-ship          - ship release 1 then release 2; marker ends at 3 and -Show Done lists two distinct blocks
    ship-guards          - refuse mismatched -Release, retired -KeepCurrent, and already-shipped release numbers;
                           late-finished row in an earlier numeric package ships under the current marker
    compliance-SZA-REL02 - check-compliance.ps1 -Only SZA-REL02 accepts valid markers (including owner-declared 50)
                           and flags missing, non-numeric, or lagging markers against ledger/legacy shipments
  Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$Catalog = Join-Path $SourceRoot 'tools\harness\spec_catalog'
$Compliance = Join-Path $SourceRoot 'tools\check-compliance.ps1'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string] $What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('seq-rel-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$saved = @{}
$pinned = @{
    SZA_HARNESS_ROOT = (Join-Path $SourceRoot 'tools\harness'); SZA_PQ_IN_SYNC = '1'
    SZA_BLOCK_LINKS = '0'; SZA_PROFILE_PATH = $null; SZA_SPEC_CATALOG_DIR = $null; SZA_SKIP_RELEASE_QUEUE = $null
}

function Write-Utf8([string] $Path, [string] $Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}
function Add-Ticket([System.Collections.Generic.List[string]] $To, [string] $Repo, [string] $Id, [string] $Slug, [string] $Status, [string] $Pkg = '') {
    Write-Utf8 (Join-Path $Repo "PLAN\${Id}_$Slug.md") "# ${Id}_$Slug`n`n**Status:** $Status`n"
    $obj = [ordered]@{ id = $Id; name = $Slug; status = $Status; priority = 50; file = "PLAN/${Id}_$Slug.md"; created = '2026-12-01'; updated = '2026-12-01 10:00' }
    if ($Pkg) {
        $obj['package'] = $Pkg
        $obj['packageOrder'] = $To.Count + 1
        $obj['packageChanged'] = '26-12-01 10:00'
    }
    $To.Add(($obj | ConvertTo-Json -Compress))
}
function Invoke-Catalog([string] $Repo, [string] $ScriptName, [hashtable] $Parameters) {
    $prevRoot = $env:SZA_PROJECT_ROOT
    $env:SZA_PROJECT_ROOT = $Repo
    try {
        $global:LASTEXITCODE = 0
        $out = & (Join-Path $Catalog $ScriptName) @Parameters *>&1 | Out-String -Width 400
        return @{ code = $global:LASTEXITCODE; out = $out }
    }
    finally {
        if ($null -eq $prevRoot) { Remove-Item Env:\SZA_PROJECT_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_PROJECT_ROOT = $prevRoot }
    }
}
function Invoke-Rel02([string] $Repo) {
    Set-StrictMode -Off
    try {
        $global:LASTEXITCODE = 0
        $json = & $Compliance -RepoRoot $Repo -Only SZA-REL02 -Json | Out-String
        return @{ code = $global:LASTEXITCODE; data = ($json | ConvertFrom-Json) }
    }
    finally {
        Set-StrictMode -Version Latest
    }
}
function Init-StampRepo([string] $Repo) {
    Write-Utf8 (Join-Path $Repo '.sza-canon.json') '{"schemaVersion":"1.0","canon":{"version":"2026.12.02.1","coreDigest":"deadbeef","adoptedOn":"2026-12-02","reconciledOn":"2026-12-02","model":"reference","contribRecord":null,"docDigests":{}},"role":"product","overlay":["A"],"shapes":[],"editions":[],"versionShape":{"tagRegex":null,"editionTagPrefixes":[]},"ledgerShape":1,"ledgerFile":null,"docRegistryShape":null,"docRegistryFile":null,"channels":[],"site":{"kind":"none","root":null,"pages":[]},"privacy":{"page":null,"carveOut":null,"sensitiveAccess":false},"byteIdenticalPairs":[],"vendorAllow":[],"exemptions":[]}'
    Write-Utf8 (Join-Path $Repo '.sza-profile.json') '{}'
}

try {
    foreach ($k in $pinned.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $pinned[$k]) }

    $repo = Join-Path $scratch 'repo-ship'
    Write-Utf8 (Join-Path $repo '.sza-profile.json') '{}'
    $rows = [System.Collections.Generic.List[string]]::new()
    Add-Ticket $rows $repo 'S0001' 'first-rel' 'Implemented' '1'
    Add-Ticket $rows $repo 'S0002' 'second-rel' 'Implemented' '2'
    Add-Ticket $rows $repo 'S0004' 'third-rel' 'Implemented' '3'
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') (($rows -join "`n") + "`n")
    $queuePath = Join-Path $repo 'PLAN\RELEASE_QUEUE.md'
    Write-Utf8 $queuePath "# Release Queue`r`ncurrent-next-release: 1`r`n`r`n1`r`n2`r`n3`r`n"

    Run-Case 'double-ship: shipping twice spends 1 and 2, ends with marker 3, and records two blocks' {
        $r1 = Invoke-Catalog $repo 'ship-package.ps1' @{ Version = '1.0.0' }
        Assert-Equal $r1.code 0 "first ship: $($r1.out)"
        Assert-That (([IO.File]::ReadAllText($queuePath)) -match '(?m)^current-next-release:\s*2\r?$') 'marker did not advance to 2'

        $r2 = Invoke-Catalog $repo 'release-queue.ps1' @{ Ship = $true; Release = '2'; Version = '1.0.1' }
        Assert-Equal $r2.code 0 "second ship: $($r2.out)"
        Assert-That (([IO.File]::ReadAllText($queuePath)) -match '(?m)^current-next-release:\s*3\r?$') 'marker did not advance to 3'

        $done = Invoke-Catalog $repo 'release-queue.ps1' @{ Show = 'Done' }
        Assert-Equal $done.code 0 "-Show Done: $($done.out)"
        Assert-That ($done.out -match '## release 2 - v1\.0\.1') "missing release 2 block: $($done.out)"
        Assert-That ($done.out -match '## release 1 - v1\.0\.0') "missing release 1 block: $($done.out)"
        Assert-That ($done.out.IndexOf('## release 2') -lt $done.out.IndexOf('## release 1')) 'release 2 must appear before release 1'
    }

    Run-Case 'ship-guards: mismatched -Release, -KeepCurrent, and reused numbers are refused; earlier package ships under current marker' {
        # Add S0003 after release 2 has shipped, still carrying package 2 (late-finishing row).
        $late = [System.Collections.Generic.List[string]]::new()
        foreach ($l in [IO.File]::ReadAllLines((Join-Path $repo 'PLAN\spec-catalog.jsonl'))) { if ($l) { $late.Add($l) } }
        Add-Ticket $late $repo 'S0003' 'late-from-two' 'Implemented' '2'
        Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') (($late -join "`n") + "`n")

        $badRel = Invoke-Catalog $repo 'release-queue.ps1' @{ Ship = $true; Release = '2'; Version = '1.0.2' }
        Assert-Equal $badRel.code 1 "mismatched release-queue -Ship should exit 1: $($badRel.out)"
        Assert-That ($badRel.out -match 'does not match current-next-release') "unexpected mismatch message: $($badRel.out)"

        $badKeep1 = Invoke-Catalog $repo 'release-queue.ps1' @{ Ship = $true; Release = '3'; Version = '1.0.2'; KeepCurrent = $true }
        Assert-Equal $badKeep1.code 1 "release-queue -KeepCurrent should exit 1: $($badKeep1.out)"

        $badPkgRel = Invoke-Catalog $repo 'ship-package.ps1' @{ Release = '2'; Version = '1.0.2' }
        Assert-Equal $badPkgRel.code 1 "mismatched ship-package -Release should exit 1: $($badPkgRel.out)"

        $badKeep2 = Invoke-Catalog $repo 'ship-package.ps1' @{ Version = '1.0.2'; KeepCurrent = $true }
        Assert-Equal $badKeep2.code 1 "ship-package -KeepCurrent should exit 1: $($badKeep2.out)"

        $r3 = Invoke-Catalog $repo 'ship-package.ps1' @{ Version = '1.0.2' }
        Assert-Equal $r3.code 0 "third ship (package 2 late + package 3): $($r3.out)"
        Assert-That (([IO.File]::ReadAllText($queuePath)) -match '(?m)^current-next-release:\s*4\r?$') 'marker did not advance to 4'
        $done3 = (Invoke-Catalog $repo 'release-queue.ps1' @{ Show = 'Done' }).out
        $rel3Block = ($done3 -split '## release 2')[0]
        Assert-That ($rel3Block -match '## release 3 - v1\.0\.2' -and $rel3Block -match 'S0003_late-from-two' -and $rel3Block -match 'S0004_third-rel') "both S0003 and S0004 must ship under release 3: $done3"

        # Lowering marker below highest shipped (3) must refuse -Ship -Release 2
        $null = Invoke-Catalog $repo 'release-queue.ps1' @{ SetCurrent = 2 }
        $extra = [System.Collections.Generic.List[string]]::new()
        foreach ($l in [IO.File]::ReadAllLines((Join-Path $repo 'PLAN\spec-catalog.jsonl'))) { if ($l) { $extra.Add($l) } }
        Add-Ticket $extra $repo 'S0005' 'reused-rel' 'Implemented' '2'
        Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') (($extra -join "`n") + "`n")
        $reused = Invoke-Catalog $repo 'release-queue.ps1' @{ Ship = $true; Release = '2'; Version = '1.0.3' }
        Assert-Equal $reused.code 1 "reused release number should exit 1: $($reused.out)"
        Assert-That ($reused.out -match 'already shipped') "unexpected reused message: $($reused.out)"
    }

    Run-Case 'compliance-SZA-REL02: valid, owner-declared, lagging, missing, legacy-done, and no-queue fixtures' {
        # 1. Nothing shipped + marker 1 -> PASS
        $f1 = Join-Path $scratch 'f1'
        Init-StampRepo $f1
        Write-Utf8 (Join-Path $f1 'PLAN\RELEASE_QUEUE.md') "# Release Queue`ncurrent-next-release: 1`n1`n"
        $res1 = Invoke-Rel02 $f1
        Assert-Equal $res1.data.warnings 0 "f1 warnings: $($res1.data.findings | ConvertTo-Json -Compress)"

        # 2. Shipped 49 + marker 50 -> PASS
        $f2 = Join-Path $scratch 'f2'
        Init-StampRepo $f2
        Write-Utf8 (Join-Path $f2 'PLAN\RELEASE_QUEUE.md') "# Release Queue`ncurrent-next-release: 50`n50`n"
        Write-Utf8 (Join-Path $f2 'PLAN\spec-catalog.jsonl') '{"id":"S0001","name":"a","status":"Verified","priority":50,"file":"PLAN/S0001_a.md","created":"2026-12-01","updated":"2026-12-01 10:00","shipments":[{"release":"49","block":1,"order":1,"title":"## release 49 - v1.0 - 2026-12-01"}]}'
        $res2 = Invoke-Rel02 $f2
        Assert-Equal $res2.data.warnings 0 "f2 warnings"

        # 3. Nothing shipped + owner-declared marker 50 -> PASS
        $f3 = Join-Path $scratch 'f3'
        Init-StampRepo $f3
        Write-Utf8 (Join-Path $f3 'PLAN\RELEASE_QUEUE.md') "# Release Queue`ncurrent-next-release: 50`n50`n"
        $res3 = Invoke-Rel02 $f3
        Assert-Equal $res3.data.warnings 0 "f3 warnings"

        # 4. Shipped 45 + marker 1 -> WARN SZA-REL02 naming 46
        $f4 = Join-Path $scratch 'f4'
        Init-StampRepo $f4
        Write-Utf8 (Join-Path $f4 'PLAN\RELEASE_QUEUE.md') "# Release Queue`ncurrent-next-release: 1`n1`n"
        Write-Utf8 (Join-Path $f4 'PLAN\spec-catalog.jsonl') '{"id":"S0001","name":"a","status":"Verified","priority":50,"file":"PLAN/S0001_a.md","created":"2026-12-01","updated":"2026-12-01 10:00","shipments":[{"release":"45","block":1,"order":1,"title":"## release 45 - v1.0 - 2026-12-01"}]}'
        $res4 = Invoke-Rel02 $f4
        Assert-Equal $res4.data.warnings 1 "f4 warnings"
        Assert-Equal $res4.data.findings[0].id 'SZA-REL02' 'f4 id'
        Assert-That ($res4.data.findings[0].message -match '\b46\b') "f4 must name 46: $($res4.data.findings[0].message)"

        # 5. Legacy done release 26 + marker 1 -> WARN SZA-REL02 naming 27
        $f5 = Join-Path $scratch 'f5'
        Init-StampRepo $f5
        Write-Utf8 (Join-Path $f5 'PLAN\RELEASE_QUEUE.md') "# Release Queue`ncurrent-next-release: 1`n1`n"
        Write-Utf8 (Join-Path $f5 'PLAN\RELEASE_QUEUE_DONE.md') "# Done`n## release 26 - v2.0 - 2026-12-01`n"
        $res5 = Invoke-Rel02 $f5
        Assert-Equal $res5.data.warnings 1 "f5 warnings"
        Assert-That ($res5.data.findings[0].message -match '\b27\b') "f5 must name 27: $($res5.data.findings[0].message)"

        # 6. Missing marker + shipped 3 -> WARN SZA-REL02 naming 4
        $f6 = Join-Path $scratch 'f6'
        Init-StampRepo $f6
        Write-Utf8 (Join-Path $f6 'PLAN\RELEASE_QUEUE.md') "# Release Queue`n3`n"
        Write-Utf8 (Join-Path $f6 'PLAN\spec-catalog.jsonl') '{"id":"S0001","name":"a","status":"Verified","priority":50,"file":"PLAN/S0001_a.md","created":"2026-12-01","updated":"2026-12-01 10:00","shipments":[{"release":"3","block":1,"order":1,"title":"## release 3 - v1.0 - 2026-12-01"}]}'
        $res6 = Invoke-Rel02 $f6
        Assert-Equal $res6.data.warnings 1 "f6 warnings"
        Assert-That ($res6.data.findings[0].message -match '\b4\b') "f6 must name 4: $($res6.data.findings[0].message)"

        # 7. No queue file -> PASS
        $f7 = Join-Path $scratch 'f7'
        Init-StampRepo $f7
        $res7 = Invoke-Rel02 $f7
        Assert-Equal $res7.data.warnings 0 "f7 warnings"
    }
}
finally {
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}

Write-Host ''
Write-Host ("run={0} passed={1} failed={2}" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
