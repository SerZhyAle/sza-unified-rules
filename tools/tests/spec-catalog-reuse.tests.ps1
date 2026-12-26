#requires -Version 7.0
<#
  CANONR-1207: a checker started inside a ticket command reuses the loaded catalog library instead of loading it again.
     1. A reused load gives the script the same `$script:` values as a full load.
     2. What the caller has in hand (the held mutex, a pending projection, a synchronous write) never reaches it.
     3. Another project root makes the load a full one, for that project.
     4. A checker prints and returns the same standalone and nested, for a refused and for an accepted ticket.
     5. The finished side keeps the order of its rows through a write; the order is not the order of the ids.
  Everything runs against throwaway repositories; nothing real is read or written.
#>
[CmdletBinding()]
param([switch]$KeepScratch)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$catalogDir = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'tools/harness/spec_catalog'
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-catalog-reuse-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
function Write-Utf8([string]$Path, [string]$Text) {
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

# Finished rows: the ledger is in id order, packageOrder is not.
$finished = @(@('S0001', 3), @('S0002', 1), @('S0003', 4), @('S0004', 2))
function New-Repo([string]$Name) {
    $repo = Join-Path $scratch $Name
    Write-Utf8 (Join-Path $repo '.sza-profile.json') "{ `"version`": `"1`", `"projectName`": `"$Name`" }"
    $rows = foreach ($f in $finished) {
        [ordered]@{ id = $f[0]; name = 't'; status = 'Implemented'; priority = 50; file = "PLAN/$($f[0])_t.md"; created = '2026-11-01'; updated = '2026-11-01 10:00'; package = '1'; packageChanged = '26-11-01 10:00'; packageOrder = $f[1] } | ConvertTo-Json -Compress
    }
    $rows += foreach ($id in 'S0005', 'S0006') {
        [ordered]@{ id = $id; name = 't'; status = 'In Progress'; priority = 50; file = "PLAN/${id}_t.md"; created = '2026-11-01'; updated = '2026-11-01 10:00' } | ConvertTo-Json -Compress
    }
    Write-Utf8 (Join-Path $repo 'PLAN/spec-catalog.jsonl') (($rows -join "`n") + "`n")
    Write-Utf8 (Join-Path $repo 'PLAN/RELEASE_QUEUE.md') "current-next-release: 1`r`n`r`n1`r`nS0005_t  26-11-01 10:00  In Progress`r`nS0006_t  26-11-01 10:00  In Progress`r`n"
    # S0005 has no executed check in its audit, S0006 has one.
    Write-Utf8 (Join-Path $repo 'PLAN/S0005_t.md') "# S0005_t`n`n**Status:** In Progress`n`n## Last Audit`n`nLooks fine.`n"
    Write-Utf8 (Join-Path $repo 'PLAN/S0006_t.md') "# S0006_t`n`n**Status:** In Progress`n`n## Last Audit`n`n- ``pwsh -File x.ps1`` - exit 0 - expected: 1 | actual: 1`n"
    return $repo
}

$saved = @{}
$set = @{ SZA_PROFILE_PATH = $null; SZA_SPEC_CATALOG_DIR = $null; SZA_SKIP_RELEASE_QUEUE = $null; SZA_PQ_IN_SYNC = '1'; SZA_PQ_NO_PROJECTION = '1' }
foreach ($k in @($set.Keys) + 'SZA_PROJECT_ROOT') { $saved[$k] = [Environment]::GetEnvironmentVariable($k) }
try {
    $one = New-Repo 'one'
    $two = New-Repo 'two'
    foreach ($k in $set.Keys) { [Environment]::SetEnvironmentVariable($k, $set[$k]) }
    $env:SZA_PROJECT_ROOT = $one

    # Prints the script-scope values a nested script ends up with after loading the library.
    $probe = Join-Path $scratch 'probe.ps1'
    Write-Utf8 $probe @'
param([string]$Lib)
$known = @{}
foreach ($v in Get-Variable -Scope Script) { $known[$v.Name] = $true }
. $Lib
$out = [ordered]@{}
foreach ($v in (Get-Variable -Scope Script | Sort-Object Name)) {
    if ($known.ContainsKey($v.Name) -or $v.Name -in 'known', 'v', 'out', 'foreach') { continue }
    $out[$v.Name] = if ($null -eq $v.Value) { '<null>' } else { "$($v.Value.GetType().Name) " + (ConvertTo-Json -InputObject $v.Value -Depth 3 -Compress -WarningAction Ignore) }
}
$out
'@
    $libFile = Join-Path $catalogDir '_lib.ps1'
    $full = & $probe -Lib $libFile
    . $libFile

    Test-Case 'a reused load gives the values of a full load' {
        $reused = Invoke-WithSpecCatalogReuse { & $probe -Lib $libFile }
        Assert-That ($reused.Contains('szaReuseToken') -and $null -ne $reused['szaReuseToken'] -and $reused['szaReuseToken'] -ne '<null>') "the load was not a reused one: $($reused.Keys -join ' ')"
        # Written by the load itself and read by nothing after it.
        $own = 'szaReuseToken', 'szaHeldReuseProfile', 'szaFileDoMcpPath', 'SzaReuseName', 'SzaFileDoCliProbed', 'SzaFileDoCliCache', 'SzaFileDoCliFallbackReason', 'SzaFileDoFastType', 'SzaProfileCache', 'SzaProjectRootCache', 'SzaTicketIdPatternsCache', 'SzaProfileDefaultObjects'
        $wrong = @(foreach ($name in $full.Keys) {
                if ($name -in $own) { continue }
                if (-not $reused.Contains($name)) { "$name missing" }
                elseif ($reused[$name] -cne $full[$name]) { "$name differs" }
            })
        Assert-That ($wrong.Count -eq 0) ($wrong -join '; ')
    }

    Test-Case 'the caller''s unfinished write does not reach the nested script' {
        $mutex = $script:CatalogMutex; $pending = $script:ProjectionPending; $sync = Get-Variable -Name SzaWriteSync -Scope Script -ValueOnly -ErrorAction Ignore
        try {
            $script:CatalogMutex = 'held'; $script:ProjectionPending = $true; $script:SzaWriteSync = $true
            $reused = Invoke-WithSpecCatalogReuse { & $probe -Lib $libFile }
        } finally { $script:CatalogMutex = $mutex; $script:ProjectionPending = $pending; $script:SzaWriteSync = $sync }
        foreach ($name in 'CatalogMutex', 'ProjectionPending', 'SzaWriteSync') {
            $expected = if ($full.Contains($name)) { $full[$name] } else { '<null>' }
            $actual = if ($reused.Contains($name)) { $reused[$name] } else { '<null>' }
            Assert-That ($actual -ceq $expected) "$name reached the nested script: $actual"
        }
    }

    Test-Case 'another project root loads the library in full' {
        $rootProbe = Join-Path $scratch 'root.ps1'
        Write-Utf8 $rootProbe "param([string]`$Lib)`n. `$Lib`n(Get-SzaProjectRoot) + '|' + (Get-CatalogPath)"
        $answer = Invoke-WithSpecCatalogReuse {
            $env:SZA_PROJECT_ROOT = $two
            try { & $rootProbe -Lib $libFile } finally { $env:SZA_PROJECT_ROOT = $one }
        }
        $answer = ([string]$answer).Replace('/', '\')
        Assert-That ($answer -eq "$two|$two\PLAN\spec-catalog.jsonl".Replace('/', '\')) "answered for: $answer"
    }

    Test-Case 'a checker answers the same standalone and nested' {
        $checker = Join-Path $catalogDir 'check-audit-recorded.ps1'
        $codes = @()
        foreach ($id in 'S0005', 'S0006') {
            $alone = (& ([Environment]::ProcessPath) -NoProfile -File $checker -Id $id -NewStatus Implemented *>&1 | Out-String).Trim()
            $aloneCode = $LASTEXITCODE
            $nested = (Invoke-WithSpecCatalogReuse { & $checker -Id $id -NewStatus Implemented *>&1 } | Out-String).Trim()
            $nestedCode = $LASTEXITCODE
            Assert-That ($aloneCode -eq $nestedCode) "$id exit $aloneCode standalone, $nestedCode nested"
            Assert-That ($alone -ceq $nested) "$id printed '$alone' standalone, '$nested' nested"
            $codes += $aloneCode
        }
        Assert-That (($codes[0] -ne 0) -and ($codes[1] -eq 0)) "expected a refusal and a pass, got: $($codes -join ', ')"
    }

    Test-Case 'the finished side keeps its row order through a write' {
        $records = Read-Catalog
        $null = Update-ReleasePlan -Records $records
        $order = (@($records | Where-Object { $_.PSObject.Properties['packageOrder'] } | Sort-Object { [int]$_.packageOrder } | ForEach-Object { $_.id }) -join ',')
        Assert-That ($order -eq 'S0002,S0004,S0001,S0003') "order is $order"
        # A repeated number falls back to the id.
        ($records | Where-Object id -eq 'S0003').packageOrder = 1
        $null = Update-ReleasePlan -Records $records
        $order = (@($records | Where-Object { $_.PSObject.Properties['packageOrder'] } | Sort-Object { [int]$_.packageOrder } | ForEach-Object { $_.id }) -join ',')
        Assert-That ($order -eq 'S0002,S0003,S0004,S0001') "order after a repeated number is $order"
    }
} finally {
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}
Write-Host "spec-catalog-reuse: $passed of $run passed, $failed failed"
exit $(if ($failed) { 1 } else { 0 })
