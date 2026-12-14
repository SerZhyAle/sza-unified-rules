#requires -Version 7.0
<#
.SYNOPSIS
    Measure the everyday ticket commands and their internal components on a throwaway registered repo.
.DESCRIPTION
    Creates an isolated scratch repo (60 active tickets, 500 archive rows, PLAN/RELEASE_QUEUE.md,
    100 runs-mono.jsonl rows) and an isolated scratch portfolio root (repos.json, PORTFOLIO_QUEUE.md)
    under the system temp directory, then times component overhead and the 10 everyday ticket commands
    as fresh `pwsh -NoProfile -File ...` subprocesses. Never reads or modifies any real repo or real
    portfolio root.
#>
[CmdletBinding()]
param(
    [switch] $IncludeBatch,
    [switch] $Json,
    [switch] $KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$Harness = Join-Path $SourceRoot 'tools\harness'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('ticket-bench-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch | Out-Null

function Write-Utf8([string]$Path, [string]$Content) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if (-not [IO.Directory]::Exists($dir)) { [IO.Directory]::CreateDirectory($dir) | Out-Null }
    [IO.File]::WriteAllText($Path, $Content, [Text.UTF8Encoding]::new($false))
}

function Invoke-BenchProcess {
    param(
        [Parameter(Mandatory)][string] $FileOrCmd,
        [string[]] $Arguments = @(),
        [string] $WorkDir = $scratch,
        [hashtable] $Env = @{},
        [switch] $IsCommand
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    $psi.ArgumentList.Add('-NoProfile')
    if ($IsCommand) {
        $psi.ArgumentList.Add('-Command')
        $psi.ArgumentList.Add($FileOrCmd)
    } else {
        $psi.ArgumentList.Add('-File')
        $psi.ArgumentList.Add($FileOrCmd)
        foreach ($a in $Arguments) { $psi.ArgumentList.Add([string]$a) }
    }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $WorkDir
    foreach ($k in $Env.Keys) {
        if ($null -eq $Env[$k]) { [void]$psi.Environment.Remove($k) }
        else { $psi.Environment[$k] = [string]$Env[$k] }
    }
    $p = [Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(120000)) { try { $p.Kill($true) } catch { }; throw "Timed out: $FileOrCmd" }
    $p.WaitForExit()
    $sw.Stop()
    return [pscustomobject]@{
        ms     = [int][Math]::Round($sw.Elapsed.TotalMilliseconds)
        code   = $p.ExitCode
        stdout = $out.Result
        stderr = $err.Result
    }
}

try {
    $pqRoot = Join-Path $scratch 'portfolio'
    $repo = Join-Path $scratch 'bench-repo'
    New-Item -ItemType Directory -Path $pqRoot, $repo | Out-Null
    try { & git -C $repo init -q 2>$null } catch { }

    # Copy minimal harness profile + scaffold
    Write-Utf8 (Join-Path $repo '.sza-profile.json') (@{
        version = '1'
        projectName = 'bench-repo'
        envPrefix = 'SZA'
        paths = @{
            specsDir = 'PLAN'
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
        canon = @{ version = '2026.1'; coreDigest = ('0' * 64); model = 'reference' }
        overlay = 'powershell-tooling'
        ledgerShape = 'spec-catalog'
    } | ConvertTo-Json -Depth 5)
    Write-Utf8 (Join-Path $repo 'dev\CHANGELOG.md') "# Changelog`n`n"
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

    $runLines = New-Object System.Collections.Generic.List[string]
    $now = Get-Date
    for ($i = 1; $i -le 60; $i++) {
        $id = 'S{0:0000}' -f $i
        $slug = "bench-item-$i"
        $status = if ($i -eq 1) { 'In Progress' } elseif ($i -le 10) { 'Approved' } elseif ($i -eq 60) { 'Implemented' } else { 'Draft' }
        $rel = if ($i -eq 60) { "PLAN/DONE/${id}_${slug}.md" } else { "PLAN/${id}_${slug}.md" }
        $row = [ordered]@{
            id = $id; name = $slug; status = $status; priority = 50; file = $rel
            created = '2026-12-01'; updated = '2026-12-13 10:00'; source = 'owner'
        }
        if ($i -eq 60) {
            $row['package'] = '1'
            $row['packageOrder'] = 1
            $row['packageChanged'] = '26-12-13 10:00'
        }
        $activeLines.Add(($row | ConvertTo-Json -Compress))
        $specBody = "# ${id}_${slug}`n`n**Status:** $status`n**Created:** 2026-12-01`n**Complexity:** 2 - bench`n`n## 0. Owner request (verbatim)`n`nBenchmark item $i.`n`n## Owner inputs`n`n- **Related tickets:** none`n"
        if ($i -eq 60) {
            $specBody += "`n## Last Audit`n`n**Date:** 26-12-13 10:00 | **Mode:** static | **Outcome:** Implemented`n**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 0 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0`n`n### Checks run`n- ``pwsh -NoProfile -Command 'exit 0'`` - exit 0 - expected: ok | actual: ok`n"
        }
        Write-Utf8 (Join-Path $repo ($rel -replace '/', '\')) $specBody
        if ($i -lt 60) {
            $queueLines.Add(('{0,-62} {1,-15} {2}' -f "${id}_${slug}", '26-12-13 10:00', $status))
        }
    }
    for ($j = 61; $j -le 560; $j++) {
        $id = 'S{0:0000}' -f $j
        $slug = "archived-bench-$j"
        $row = [ordered]@{
            id = $id; name = $slug; status = 'Archived'; priority = 50
            file = "PLAN/DONE/${id}_${slug}.md"; created = '2026-11-01'; updated = '2026-11-15 10:00'
            statusNote = 'not needed: bench fixture'
        }
        $activeLinesArch = $null
        if ($j -eq 61) { $script:archList = New-Object System.Collections.Generic.List[string] }
        $script:archList.Add(($row | ConvertTo-Json -Compress))
    }
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') (($activeLines -join "`n") + "`n")
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog-archive.jsonl') (($script:archList -join "`n") + "`n")
    Write-Utf8 (Join-Path $repo 'PLAN\RELEASE_QUEUE.md') (($queueLines -join "`r`n") + "`r`n")

    for ($k = 1; $k -le 100; $k++) {
        $id = 'S{0:0000}' -f (($k % 50) + 1)
        $runLines.Add(([ordered]@{
            id = $id; outcome = 'ok'; moved = $false; statusBefore = 'Draft'; statusAfter = 'Draft'
            finishedAt = $now.AddMinutes(-$k).ToString('s')
        } | ConvertTo-Json -Compress))
    }
    Write-Utf8 (Join-Path $repo 'temp\spec-queue\runs-01.jsonl') (($runLines -join "`n") + "`n")

    # Add a few extra registered repos to simulate realistic portfolio registry size (10 repos)
    $repoEntries = New-Object System.Collections.Generic.List[object]
    $repoEntries.Add([ordered]@{ key = 'bench-repo'; path = $repo; enabled = $true; rank = 1; maxWorkers = 1; permissionMode = 'bypassPermissions' })
    for ($r = 1; $r -le 9; $r++) {
        $other = Join-Path $scratch "extra-$r"
        Write-Utf8 (Join-Path $other '.sza-profile.json') '{"version":"1"}'
        Write-Utf8 (Join-Path $other 'PLAN\RELEASE_QUEUE.md') "current-next-release: 1`r`n`r`n1`r`n"
        $repoEntries.Add([ordered]@{ key = "extra-$r"; path = $other; enabled = $true; rank = (10 + $r); maxWorkers = 1; permissionMode = 'bypassPermissions' })
    }
    Write-Utf8 (Join-Path $pqRoot 'repos.json') ([ordered]@{ schemaVersion = '1.0'; repos = $repoEntries.ToArray() } | ConvertTo-Json -Depth 5)
    Write-Utf8 (Join-Path $pqRoot 'PORTFOLIO_QUEUE.md') ("1`r`n" + "bench-repo:S0001_bench-item-1  26-12-13 10:00  In Progress`r`n")

    $benchEnv = @{
        SZA_PROJECT_ROOT    = $repo
        SZA_PORTFOLIO_ROOT  = $pqRoot
        SZA_HARNESS_ROOT    = $Harness
        SZA_AGENT_ID        = '00000000-0000-0000-0000-00000000b34c'
        SZA_PASS_LEASE      = $null
        SZA_SPEC_CATALOG_DIR = $null
        SZA_SKIP_RELEASE_QUEUE = $null
        SZA_PQ_NO_PROJECTION = $null
        SZA_PQ_IN_SYNC      = $null
        SZA_CMD_TIMINGS_PATH = 'off'
    }

    # Component breakdown
    $components = New-Object System.Collections.Generic.List[object]
    $c1 = Invoke-BenchProcess -IsCommand -FileOrCmd 'exit 0' -WorkDir $repo -Env $benchEnv
    $components.Add([ordered]@{ name = 'pwsh -NoProfile startup'; ms = $c1.ms; exit = $c1.code })
    $c2 = Invoke-BenchProcess -IsCommand -FileOrCmd ". '$Harness\spec_catalog\_lib.ps1'; exit 0" -WorkDir $repo -Env $benchEnv
    $components.Add([ordered]@{ name = 'load _profile.ps1 + _lib.ps1'; ms = $c2.ms; exit = $c2.code })
    $c3 = Invoke-BenchProcess -IsCommand -FileOrCmd ". '$Harness\spec_catalog\_lib.ps1'; `$null = Read-Catalog; exit 0" -WorkDir $repo -Env $benchEnv
    $components.Add([ordered]@{ name = 'load + Read-Catalog (60 active)'; ms = $c3.ms; exit = $c3.code })
    $c4 = Invoke-BenchProcess -IsCommand -FileOrCmd ". '$Harness\spec_catalog\_lib.ps1'; `$null = Read-Catalog -IncludeArchived; exit 0" -WorkDir $repo -Env $benchEnv
    $components.Add([ordered]@{ name = 'load + Read-Catalog -IncludeArchived (560)'; ms = $c4.ms; exit = $c4.code })
    $c5 = Invoke-BenchProcess -IsCommand -FileOrCmd ". '$Harness\spec_catalog\_lib.ps1'; `$null = Get-ReleaseQueueIdleMap -Refresh; exit 0" -WorkDir $repo -Env $benchEnv
    $components.Add([ordered]@{ name = 'load + Get-ReleaseQueueIdleMap (100 runs)'; ms = $c5.ms; exit = $c5.code })
    $c6 = Invoke-BenchProcess -FileOrCmd (Join-Path $Harness 'portfolio\sync-project.ps1') -Arguments @('-ProjectRoot', $repo) -WorkDir $repo -Env $benchEnv
    $components.Add([ordered]@{ name = 'portfolio/sync-project.ps1'; ms = $c6.ms; exit = $c6.code })

    # 10 everyday commands
    $commands = New-Object System.Collections.Generic.List[object]
    $r1 = Invoke-BenchProcess -FileOrCmd (Join-Path $Harness 'spec_catalog\select.ps1') -Arguments @('-Id', 'S0001', '-Format', 'json') -WorkDir $repo -Env $benchEnv
    $commands.Add([ordered]@{ name = '1. select.ps1 -Id S0001 -Format json'; ms = $r1.ms; exit = $r1.code })

    $r2 = Invoke-BenchProcess -FileOrCmd (Join-Path $Harness 'spec_catalog\search.ps1') -Arguments @('-Query', 'bench-item-10', '-IncludeArchived', '-Format', 'json') -WorkDir $repo -Env $benchEnv
    $commands.Add([ordered]@{ name = '2. search.ps1 -IncludeArchived -Format json'; ms = $r2.ms; exit = $r2.code })

    $r3 = Invoke-BenchProcess -FileOrCmd (Join-Path $Harness 'spec_catalog\spec-preamble.ps1') -Arguments @('-Id', 'S0002') -WorkDir $repo -Env $benchEnv
    $commands.Add([ordered]@{ name = '3. spec-preamble.ps1 -Id S0002 (lease+drift)'; ms = $r3.ms; exit = $r3.code })

    $r4 = Invoke-BenchProcess -FileOrCmd (Join-Path $Harness 'spec_catalog\drift-check.ps1') -Arguments @('-Id', 'S0002', '-Format', 'json') -WorkDir $repo -Env $benchEnv
    $commands.Add([ordered]@{ name = '4. drift-check.ps1 -Id S0002 -Format json'; ms = $r4.ms; exit = $r4.code })

    $r5 = Invoke-BenchProcess -FileOrCmd (Join-Path $Harness 'spec_catalog\update.ps1') -Arguments @('-Id', 'S0003', '-Status', 'In Progress') -WorkDir $repo -Env $benchEnv
    $commands.Add([ordered]@{ name = '5. update.ps1 -Id S0003 -Status In Progress'; ms = $r5.ms; exit = $r5.code })

    $r6 = Invoke-BenchProcess -IsCommand -FileOrCmd "& '$Harness\spec_catalog\bulk-update.ps1' -Id @('S0011','S0012','S0013','S0014','S0015') -Status Approved" -WorkDir $repo -Env $benchEnv
    $commands.Add([ordered]@{ name = '6. bulk-update.ps1 (5 ids -> Approved)'; ms = $r6.ms; exit = $r6.code })

    $r7 = Invoke-BenchProcess -FileOrCmd (Join-Path $Harness 'spec_catalog\insert.ps1') -Arguments @('-Name', 'bench-ins-1', '-Slug', 'bench-ins-1') -WorkDir $repo -Env $benchEnv
    $commands.Add([ordered]@{ name = '7. insert.ps1 -Slug bench-ins-1'; ms = $r7.ms; exit = $r7.code })

    $r8 = Invoke-BenchProcess -FileOrCmd (Join-Path $Harness 'spec_catalog\capture-draft.ps1') -Arguments @('-Slug', 'bench-cap-1', '-Text', 'Bench capture text') -WorkDir $repo -Env $benchEnv
    $commands.Add([ordered]@{ name = '8. capture-draft.ps1 -Slug bench-cap-1'; ms = $r8.ms; exit = $r8.code })

    $tf = Join-Path $scratch 'draft-text.txt'
    Write-Utf8 $tf 'Portfolio cross-project capture text.'
    $r9 = Invoke-BenchProcess -FileOrCmd (Join-Path $Harness 'portfolio\spec-draft.ps1') -Arguments @('-Project', 'bench-repo', '-Slug', 'bench-pq-1', '-TextFile', $tf) -WorkDir $repo -Env $benchEnv
    $commands.Add([ordered]@{ name = '9. portfolio/spec-draft.ps1 -Project bench-repo'; ms = $r9.ms; exit = $r9.code })

    $devLogs = '[{"file":"PLAN/DONE/S0060_bench-item-60.md","target":"bench","desc":"close bench ticket"}]'
    $r10 = Invoke-BenchProcess -FileOrCmd (Join-Path $Harness 'spec_catalog\close-and-log.ps1') -Arguments @('-Id', 'S0060', '-Status', 'Verified', '-DevLogs', $devLogs, '-SkipCatalogSync', '-SkipFuncLog') -WorkDir $repo -Env $benchEnv
    $r10Entry = [ordered]@{ name = '10. close-and-log.ps1 -Id S0060 -Status Verified'; ms = $r10.ms; exit = $r10.code }
    if ($r10.code -ne 0) { $r10Entry['err'] = ($r10.stderr + $r10.stdout).Trim() }
    $commands.Add($r10Entry)

    $batch = New-Object System.Collections.Generic.List[object]
    if ($IncludeBatch) {
        $capBatch = Join-Path $scratch 'cap-batch.json'
        Write-Utf8 $capBatch (@(1..5 | ForEach-Object { @{ slug = "batch-cap-$_"; text = "Batch capture $_"; awaitApproval = $true } }) | ConvertTo-Json -Depth 4)
        $b1 = Invoke-BenchProcess -FileOrCmd (Join-Path $Harness 'spec_catalog\capture-draft.ps1') -Arguments @('-BatchFile', $capBatch) -WorkDir $repo -Env $benchEnv
        $batch.Add([ordered]@{ name = 'B1. capture-draft.ps1 -BatchFile (5 items)'; ms = $b1.ms; exit = $b1.code })

        $updBatch = Join-Path $scratch 'upd-batch.json'
        Write-Utf8 $updBatch (@(21..25 | ForEach-Object { @{ id = ('S{0:0000}' -f $_); status = 'BlockQuestions'; statusNote = 'Q: confirm batch?' } }) | ConvertTo-Json -Depth 4)
        $b2 = Invoke-BenchProcess -FileOrCmd (Join-Path $Harness 'spec_catalog\bulk-update.ps1') -Arguments @('-BatchFile', $updBatch) -WorkDir $repo -Env $benchEnv
        $b2Entry = [ordered]@{ name = 'B2. bulk-update.ps1 -BatchFile (5 items)'; ms = $b2.ms; exit = $b2.code }
        if ($b2.code -ne 0) { $b2Entry['err'] = ($b2.stderr + $b2.stdout).Trim() }
        $batch.Add($b2Entry)

        $draftBatch = Join-Path $scratch 'draft-batch.json'
        Write-Utf8 $draftBatch (@(1..5 | ForEach-Object { @{ project = 'bench-repo'; slug = "batch-sd-$_"; text = "Batch spec-draft $_" } }) | ConvertTo-Json -Depth 4)
        $b3 = Invoke-BenchProcess -FileOrCmd (Join-Path $Harness 'portfolio\spec-draft.ps1') -Arguments @('-BatchFile', $draftBatch) -WorkDir $repo -Env $benchEnv
        $batch.Add([ordered]@{ name = 'B3. portfolio/spec-draft.ps1 -BatchFile (5 items)'; ms = $b3.ms; exit = $b3.code })
    }

    $result = [ordered]@{
        measuredAt = (Get-Date).ToString('s')
        components = $components.ToArray()
        commands   = $commands.ToArray()
        batch      = $batch.ToArray()
    }

    if ($Json) {
        $result | ConvertTo-Json -Depth 6
    } else {
        Write-Host '=== Components ===' -ForegroundColor Cyan
        foreach ($c in $components) { Write-Host ("  {0,-48} {1,6} ms  (exit={2})" -f $c.name, $c.ms, $c.exit) }
        Write-Host '=== 10 Ticket Commands ===' -ForegroundColor Cyan
        foreach ($c in $commands) { Write-Host ("  {0,-48} {1,6} ms  (exit={2})" -f $c.name, $c.ms, $c.exit) }
        if ($batch.Count -gt 0) {
            Write-Host '=== Batch Commands ===' -ForegroundColor Cyan
            foreach ($c in $batch) { Write-Host ("  {0,-48} {1,6} ms  (exit={2})" -f $c.name, $c.ms, $c.exit) }
        }
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}
exit 0
