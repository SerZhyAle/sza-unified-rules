#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-0429: fast verification suite for ticket command speed, concurrency safety,
  deferred/crash-recoverable overview projection, batch capture/update modes, and
  self-timing + weekly pq report summary.
.DESCRIPTION
  Runs against an isolated throwaway repository and throwaway portfolio root under
  the system temp directory. Keeps total runtime well within the 5-second fast tier.
  Exit 0 when every case passes, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$Harness = Join-Path $SourceRoot 'tools\harness'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string] $What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    $csw = [Diagnostics.Stopwatch]::StartNew()
    try { & $Body; $script:passed++; $csw.Stop(); Write-Host "PASS ($($csw.ElapsedMilliseconds) ms)" -ForegroundColor Green }
    catch { $script:failed++; $csw.Stop(); Write-Host "FAIL ($($csw.ElapsedMilliseconds) ms)" -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

function Write-Utf8([string] $Path, [string] $Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if (-not [IO.Directory]::Exists($dir)) { [IO.Directory]::CreateDirectory($dir) | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function Start-HarnessChild {
    param(
        [Parameter(Mandatory)][string] $ScriptPath,
        [string[]] $Arguments = @(),
        [string] $WorkDir,
        [hashtable] $Env = @{}
    )
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    $psi.ArgumentList.Add('-NoProfile')
    $psi.ArgumentList.Add('-File')
    $psi.ArgumentList.Add($ScriptPath)
    foreach ($a in $Arguments) { $psi.ArgumentList.Add([string]$a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $WorkDir
    foreach ($k in $Env.Keys) {
        if ($null -eq $Env[$k]) { [void]$psi.Environment.Remove($k) }
        else { $psi.Environment[$k] = [string]$Env[$k] }
    }
    $p = [Diagnostics.Process]::Start($psi)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    return [pscustomobject]@{ Process = $p; OutTask = $outTask; ErrTask = $errTask; Script = $ScriptPath }
}

function Complete-HarnessChild($Child, [int] $TimeoutMs = 60000) {
    if (-not $Child.Process.WaitForExit($TimeoutMs)) {
        try { $Child.Process.Kill($true) } catch { }
        throw "Child timed out: $($Child.Script)"
    }
    $Child.Process.WaitForExit()
    return [pscustomobject]@{
        Code   = $Child.Process.ExitCode
        Stdout = $Child.OutTask.Result
        Stderr = $Child.ErrTask.Result
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('faster-cmd-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch | Out-Null

$savedEnv = @{}
$envKeys = @(
    'SZA_PROJECT_ROOT', 'SZA_PORTFOLIO_ROOT', 'SZA_HARNESS_ROOT',
    'SZA_AGENT_ID', 'SZA_PASS_LEASE', 'SZA_SPEC_CATALOG_DIR',
    'SZA_SKIP_RELEASE_QUEUE', 'SZA_PQ_NO_PROJECTION', 'SZA_PQ_IN_SYNC',
    'SZA_DEFER_OVERVIEW', 'SZA_DEFER_LOCAL_QUEUE', 'SZA_CMD_TIMINGS_PATH', 'SZA_SYNC_MODE'
)
foreach ($ek in $envKeys) { $savedEnv[$ek] = [Environment]::GetEnvironmentVariable($ek) }

try {
    $pqRoot = Join-Path $scratch 'portfolio'
    $repo = Join-Path $scratch 'proj-a'
    New-Item -ItemType Directory -Path $pqRoot, $repo | Out-Null

    Write-Utf8 (Join-Path $repo '.sza-profile.json') (@{
        version = '1'
        projectName = 'proj-a'
        envPrefix = 'SZA'
        paths = @{
            specsDir       = 'PLAN'
            specArchiveDir = 'PLAN/DONE'
        }
        grammar = @{
            specFilePattern = '^PLAN/(DONE/)?S\d{4}_(?!spec_)'
            ticketIdPattern = '^S\d{4}$'
        }
        probes = @{
            enabled = $false
        }
    } | ConvertTo-Json -Depth 5)

    Write-Utf8 (Join-Path $repo '.sza-canon.json') (@{
        schemaVersion = '1.0'
        canon         = @{ version = '2026.1'; coreDigest = ('0' * 64); model = 'reference' }
        overlay       = 'powershell-tooling'
        ledgerShape   = 'spec-catalog'
    } | ConvertTo-Json -Depth 5)

    Write-Utf8 (Join-Path $repo 'PLAN\TICKET_TEMPLATE.md') @"
# {{ID}}_{{SLUG}}

**Status:** Draft
**Created:** {{DATE}}
**Complexity:** {{COMPLEXITY}}

## 0. Owner request (verbatim)

{{TEXT}}

## Owner inputs

- **Related tickets:** none
"@

    $activeLines = New-Object System.Collections.Generic.List[string]
    $queueLines = New-Object System.Collections.Generic.List[string]
    $queueLines.Add('# Release queue')
    $queueLines.Add('')
    $queueLines.Add('current-next-release: 1')
    $queueLines.Add('')
    $queueLines.Add('1')
    for ($i = 1; $i -le 10; $i++) {
        $id = 'S{0:0000}' -f $i
        $slug = "fast-item-$i"
        $rel = "PLAN/${id}_${slug}.md"
        $activeLines.Add(([ordered]@{
            id = $id; name = $slug; status = 'Draft'; priority = 50; file = $rel
            created = '2026-12-01'; updated = '2026-12-13 10:00'; source = 'owner'
        } | ConvertTo-Json -Compress))
        Write-Utf8 (Join-Path $repo ($rel -replace '/', '\')) "# ${id}_${slug}`n`n**Status:** Draft`n**Created:** 2026-12-01`n**Complexity:** 2 - test`n`n## 0. Owner request (verbatim)`n`nItem $i.`n`n## Owner inputs`n`n- **Related tickets:** none`n"
        $queueLines.Add(('{0,-62} {1,-15} {2}' -f "${id}_${slug}", '26-12-13 10:00', 'Draft'))
    }
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') (($activeLines -join "`n") + "`n")
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog-archive.jsonl') ''
    Write-Utf8 (Join-Path $repo 'PLAN\RELEASE_QUEUE.md') (($queueLines -join "`r`n") + "`r`n")

    $timingsFile = Join-Path $pqRoot 'cmd-timings.jsonl'
    Write-Utf8 (Join-Path $pqRoot 'repos.json') ([ordered]@{
        schemaVersion = '1.0'
        repos         = @([ordered]@{
            key = 'proj-a'; path = $repo; enabled = $true; rank = 1
            maxWorkers = 1; permissionMode = 'bypassPermissions'
        })
    } | ConvertTo-Json -Depth 5)
    Write-Utf8 (Join-Path $pqRoot 'PORTFOLIO_QUEUE.md') "1`r`n"

    $childEnv = @{
        SZA_PROJECT_ROOT       = $repo
        SZA_PORTFOLIO_ROOT     = $pqRoot
        SZA_HARNESS_ROOT       = $Harness
        SZA_AGENT_ID           = '00000000-0000-0000-0000-00000000f457'
        SZA_PASS_LEASE         = $null
        SZA_SPEC_CATALOG_DIR   = $null
        SZA_SKIP_RELEASE_QUEUE = $null
        SZA_PQ_NO_PROJECTION   = $null
        SZA_PQ_IN_SYNC         = $null
        SZA_DEFER_OVERVIEW     = $null
        SZA_DEFER_LOCAL_QUEUE  = $null
        SZA_CMD_TIMINGS_PATH   = $timingsFile
        # This suite asserts the projection right after each write; the async default has its own suites.
        SZA_SYNC_MODE          = 'sync'
    }
    foreach ($k in $childEnv.Keys) { [Environment]::SetEnvironmentVariable($k, $childEnv[$k]) }

    $updateScript = Join-Path $Harness 'spec_catalog\update.ps1'
    $selectScript = Join-Path $Harness 'spec_catalog\select.ps1'
    $driftScript = Join-Path $Harness 'spec_catalog\drift-check.ps1'
    $captureScript = Join-Path $Harness 'spec_catalog\capture-draft.ps1'
    $bulkScript = Join-Path $Harness 'spec_catalog\bulk-update.ps1'
    $specDraftScript = Join-Path $Harness 'portfolio\spec-draft.ps1'
    $pqScript = Join-Path $Harness 'portfolio\pq.ps1'

    $c1 = Start-HarnessChild -ScriptPath $updateScript -Arguments @('-Id', 'S0001', '-Status', 'Approved', '-Priority', '70') -WorkDir $repo -Env $childEnv
    $c2 = Start-HarnessChild -ScriptPath $updateScript -Arguments @('-Id', 'S0002', '-Status', 'Tactical') -WorkDir $repo -Env $childEnv
    # Overlap read-only library parsing in parent script scope while child processes boot and acquire lock
    . (Join-Path $Harness '_profile.ps1')
    . (Join-Path $Harness 'spec_catalog\_lib.ps1')
    . (Join-Path $Harness 'portfolio\lib\paths.ps1')
    . (Join-Path $Harness 'portfolio\lib\events.ps1')
    . (Join-Path $Harness 'portfolio\lib\registry.ps1')
    . (Join-Path $Harness 'portfolio\lib\analysis.ps1')

    Run-Case 'concurrent-updates keep both ledger rows and overviews synced' {
        $r1 = Complete-HarnessChild $c1
        $r2 = Complete-HarnessChild $c2
        Assert-Equal $r1.Code 0 "update S0001 exit (stderr: $($r1.Stderr))"
        Assert-Equal $r2.Code 0 "update S0002 exit (stderr: $($r2.Stderr))"

        $rows = @([IO.File]::ReadAllLines((Join-Path $repo 'PLAN\spec-catalog.jsonl')) | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
        $row1 = $rows | Where-Object id -ceq 'S0001' | Select-Object -First 1
        $row2 = $rows | Where-Object id -ceq 'S0002' | Select-Object -First 1
        Assert-Equal $row1.status 'Approved' 'S0001 status'
        Assert-Equal $row1.priority 70 'S0001 priority'
        Assert-Equal $row2.status 'Tactical' 'S0002 status'

        $rqText = [IO.File]::ReadAllText((Join-Path $repo 'PLAN\RELEASE_QUEUE.md'))
        Assert-That ($rqText -match 'S0001_fast-item-1.*Approved') 'RELEASE_QUEUE has S0001 Approved'
        Assert-That ($rqText -match 'S0002_fast-item-2.*Tactical') 'RELEASE_QUEUE has S0002 Tactical'

        $pqText = [IO.File]::ReadAllText((Join-Path $pqRoot 'PORTFOLIO_QUEUE.md'))
        Assert-That ($pqText -match 'proj-a:S0001_fast-item-1.*Approved') 'PORTFOLIO_QUEUE has proj-a:S0001'
        Assert-That ($pqText -match 'proj-a:S0002_fast-item-2.*Tactical') 'PORTFOLIO_QUEUE has proj-a:S0002'
    }

    Run-Case 'dirty overview marker repairs cleanly on next read without polluting JSON stdout' {
        $markerPath = Join-Path $repo 'temp\sza-overview-dirty.json'
        $env:SZA_DEFER_OVERVIEW = '1'
        $env:SZA_DEFER_LOCAL_QUEUE = '1'
        try {
            Enter-CatalogLock
            try {
                $catRecs = Read-Catalog
                foreach ($cr in $catRecs) {
                    if ($cr.id -ceq 'S0003') { $cr.status = 'Approved'; $cr.priority = 80 }
                }
                Write-Catalog -Records $catRecs
            } finally {
                Exit-CatalogLock
            }
            Assert-That (Test-Path -LiteralPath $markerPath) 'dirty marker written under SZA_DEFER_OVERVIEW=1'
            $mk = [IO.File]::ReadAllText($markerPath) | ConvertFrom-Json
            Assert-That ([bool]$mk.needsLocal -and [bool]$mk.needsPortfolio) 'dirty marker flags both local and portfolio'
            Assert-That (([IO.File]::ReadAllText((Join-Path $pqRoot 'PORTFOLIO_QUEUE.md'))) -notmatch 'proj-a:S0003_fast-item-3.*Approved') 'PORTFOLIO_QUEUE deferred before repair'
        } finally {
            $env:SZA_DEFER_OVERVIEW = $null
            $env:SZA_DEFER_LOCAL_QUEUE = $null
        }

        $global:LASTEXITCODE = 0
        $selOut = (@(& $selectScript -Id S0003 -Format json *>&1 | ForEach-Object { "$_" }) -join "`n")
        Assert-Equal $LASTEXITCODE 0 "select.ps1 exit ($selOut)"
        $selObj = $selOut | ConvertFrom-Json -ErrorAction Stop
        Assert-Equal $selObj.id 'S0003' 'select JSON id'
        Assert-Equal $selObj.status 'Approved' 'select JSON status'
        Assert-That (Test-Path -LiteralPath $markerPath) 'dirty marker retained with needsPortfolio after pure reader select.ps1'
        $mkAfterSelect = [IO.File]::ReadAllText($markerPath) | ConvertFrom-Json
        Assert-That (-not [bool]$mkAfterSelect.needsLocal) 'select.ps1 cleared needsLocal'
        Assert-That ([bool]$mkAfterSelect.needsPortfolio) 'select.ps1 kept needsPortfolio pending'

        $rqText = [IO.File]::ReadAllText((Join-Path $repo 'PLAN\RELEASE_QUEUE.md'))
        $pqBeforeRepair = [IO.File]::ReadAllText((Join-Path $pqRoot 'PORTFOLIO_QUEUE.md'))
        Assert-That ($rqText -match 'S0003_fast-item-3.*Approved') 'RELEASE_QUEUE repaired S0003'
        Assert-That ($pqBeforeRepair -notmatch 'proj-a:S0003_fast-item-3.*Approved') 'select.ps1 skipped portfolio refresh'

        Repair-PendingOverviewRefresh -Quiet
        Assert-That (-not (Test-Path -LiteralPath $markerPath)) 'dirty marker cleared after non-skipping repair'
        $pqText = [IO.File]::ReadAllText((Join-Path $pqRoot 'PORTFOLIO_QUEUE.md'))
        Assert-That ($pqText -match 'proj-a:S0003_fast-item-3.*Approved') 'PORTFOLIO_QUEUE repaired proj-a:S0003'
    }

    Run-Case 'drift-check returns CLEAN when profile defines empty sourceRoots' {
        $global:LASTEXITCODE = 0
        $out = (& $driftScript -Id S0001 *>&1 | ForEach-Object { "$_" }) -join "`n"
        Assert-Equal $LASTEXITCODE 0 'drift-check exit'
        Assert-That ($out -match 'CLEAN') "drift-check output: $out"
    }

    Run-Case 'batch capture-draft, bulk-update, and spec-draft succeed and roll back atomically on error' {
        $env:SZA_PQ_NO_PROJECTION = '1'
        try {
            # Invalid capture-draft batch fails cleanly with exit 2 and writes zero rows
            $beforeCount = @([IO.File]::ReadAllLines((Join-Path $repo 'PLAN\spec-catalog.jsonl')) | Where-Object { $_ }).Count
            $badCap = ConvertTo-Json -InputObject @(
                @{ slug = 'valid-item'; text = 'ok' }
                @{ slug = 'spec_invalid'; text = 'bad slug' }
            ) -Compress
            $global:LASTEXITCODE = 0
            & $captureScript -BatchJson $badCap *> $null
            Assert-That ($LASTEXITCODE -ne 0) 'invalid capture-draft batch fails non-zero'
            $afterBadCount = @([IO.File]::ReadAllLines((Join-Path $repo 'PLAN\spec-catalog.jsonl')) | Where-Object { $_ }).Count
            Assert-Equal $afterBadCount $beforeCount 'invalid batch capture writes zero rows'

            # Heterogeneous bulk-update -BatchJson
            $bulkOk = ConvertTo-Json -InputObject @(
                @{ id = 'S0005'; status = 'Approved'; priority = 85 }
                @{ id = 'S0006'; status = 'Tactical'; statusNote = 'Scheduled batch work'; title = 'renamed-item-6' }
            ) -Compress
            $global:LASTEXITCODE = 0
            $bulkOut = @(& $bulkScript -BatchJson $bulkOk *>&1 | ForEach-Object { "$_" })
            Assert-Equal $LASTEXITCODE 0 "bulk-update -BatchJson exit: $($bulkOut -join '; ')"

            # Atomic rollback when second entry fails expectedStatus guard inside lock
            $bulkFail = ConvertTo-Json -InputObject @(
                @{ id = 'S0005'; priority = 99 }
                @{ id = 'S0006'; status = 'Approved'; expectedStatus = 'Implemented' }
            ) -Compress
            $global:LASTEXITCODE = 0
            & $bulkScript -BatchJson $bulkFail *> $null
            Assert-That ($LASTEXITCODE -ne 0) 'bulk-update expectedStatus mismatch fails non-zero'

            $rows = @([IO.File]::ReadAllLines((Join-Path $repo 'PLAN\spec-catalog.jsonl')) | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
            $r5 = $rows | Where-Object id -ceq 'S0005' | Select-Object -First 1
            $r6 = $rows | Where-Object id -ceq 'S0006' | Select-Object -First 1
            Assert-Equal $r5.status 'Approved' 'S0005 approved'
            Assert-Equal $r5.priority 85 'S0005 rolled back to 85 (not 99)'
            Assert-Equal $r6.status 'Tactical' 'S0006 updated to Tactical'
            Assert-Equal $r6.title 'renamed-item-6' 'S0006 title updated'
        } finally {
            $env:SZA_PQ_NO_PROJECTION = $null
        }

        # portfolio/spec-draft.ps1 -BatchJson exercises spec-draft + inner capture-draft.ps1 -BatchJson together
        $sdPayload = ConvertTo-Json -InputObject @(
            @{ project = 'proj-a'; slug = 'draft-batch-one'; text = 'Portfolio batch 1' }
            @{ project = 'proj-a'; slug = 'draft-batch-two'; text = 'Portfolio batch 2'; awaitApproval = $true; approvalSummary = 'Needs ok' }
        ) -Compress
        $global:LASTEXITCODE = 0
        $sdOut = @(& $specDraftScript -BatchJson $sdPayload -NoQueueReport *>&1 | ForEach-Object { "$_" })
        Assert-Equal $LASTEXITCODE 0 "spec-draft -BatchJson exit: $($sdOut -join '; ')"
        $draftedLines = @($sdOut | Where-Object { $_ -match '^drafted proj-a:S\d{4} ' })
        Assert-Equal $draftedLines.Count 2 'spec-draft printed 2 drafted lines'
    }

    Run-Case 'self-timing logs top-level rows and weekly pq report lists slowest 3' {
        Assert-That (Test-Path -LiteralPath $timingsFile) 'cmd-timings.jsonl written by real commands'
        $logged = @([IO.File]::ReadAllLines($timingsFile) | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
        Assert-That (@($logged | Where-Object cmd -ceq 'update').Count -ge 2) 'update timings logged'
        Assert-That (@($logged | Where-Object cmd -ceq 'select').Count -ge 1) 'select timings logged'
        Assert-That (@($logged | Where-Object cmd -ceq 'bulk-update').Count -ge 1) 'bulk-update batch timing logged'
        # Top-level spec-draft -BatchJson called capture-draft in-process; depth guard must record only top-level cmd
        Assert-That (@($logged | Where-Object cmd -ceq 'spec-draft').Count -ge 1) 'spec-draft batch timing logged'
        Assert-Equal (@($logged | Where-Object cmd -ceq 'capture-draft').Count) 1 'nested capture-draft suppressed; invalid top-level call logged once'

        # Append deterministic synthetic rows to verify top-3 ranking unambiguously
        $tsNow = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        $synLines = @(
            ([ordered]@{ ts = $tsNow; cmd = 'synth-slowest'; repo = 'proj-a'; ms = 9100; exit = 0 } | ConvertTo-Json -Compress)
            ([ordered]@{ ts = $tsNow; cmd = 'synth-second';  repo = 'proj-a'; ms = 7200; exit = 0 } | ConvertTo-Json -Compress)
            ([ordered]@{ ts = $tsNow; cmd = 'synth-third';   repo = 'proj-a'; ms = 6300; exit = 0 } | ConvertTo-Json -Compress)
            ([ordered]@{ ts = $tsNow; cmd = 'synth-fast';    repo = 'proj-a'; ms = 50;   exit = 0 } | ConvertTo-Json -Compress)
        )
        [IO.File]::AppendAllText($timingsFile, (($synLines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))

        $report = Get-PqReport -Root $pqRoot -Days 7
        Assert-That ($null -ne $report.commandTimings) 'report.commandTimings present'
        Assert-That ([int]$report.commandTimings.totalCalls -ge 9) 'commandTimings.totalCalls counts real + synthetic calls'
        $slow3 = @($report.commandTimings.slowest)
        Assert-Equal $slow3.Count 3 'slowest lists top 3'
        Assert-Equal $slow3[0].cmd 'synth-slowest' 'rank 1 slowest'
        Assert-Equal $slow3[1].cmd 'synth-second'  'rank 2 slowest'
        Assert-Equal $slow3[2].cmd 'synth-third'   'rank 3 slowest'
        Assert-That ($slow3[0].avgMs -ge $slow3[1].avgMs -and $slow3[1].avgMs -ge $slow3[2].avgMs) 'top 3 ordered descending by avgMs'
        Assert-That (-not ($slow3.cmd -contains 'synth-fast')) '4th fastest omitted from top 3'
    }
} finally {
    foreach ($ek in $envKeys) { [Environment]::SetEnvironmentVariable($ek, $savedEnv[$ek]) }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "SUMMARY: $passed/$run passed"
exit $(if ($failed -eq 0) { 0 } else { 1 })
