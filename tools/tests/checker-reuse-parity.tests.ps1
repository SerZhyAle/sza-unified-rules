#requires -Version 7.0
<#
  CANONR-1220: Standalone vs nested (Invoke-WithSpecCatalogReuse) parity tests for all 14
  tools/harness/spec_catalog/check-*.ps1 scripts.
    - Runs every checker against a single throwaway repository with probes, release-note gate,
      publishedDocs, ALL_FEATURES.jsonl, and stubbed external blocks enabled.
    - Standalone cases run in one separate child pwsh process, each inside its own brand-new
      InitialSessionState::CreateDefault2() runspace (parallelized, zero reused functions or
      reuse token, separate AppDomain from the parent).
    - Nested cases run in the parent process under Invoke-WithSpecCatalogReuse.
    - Asserts exact exit code and exact output text parity for accepted, refused, and key
      edge/error cases across all 14 check-*.ps1 scripts.
  Everything runs against throwaway fixtures; nothing real is read or written.
  Takes -KeepScratch to leave the throwaway folder for inspection.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$catalogDir = Join-Path $repoRoot 'tools/harness/spec_catalog'
$libFile = Join-Path $catalogDir '_lib.ps1'
$pwshExe = [Environment]::ProcessPath
if (-not $pwshExe -or -not (Test-Path -LiteralPath $pwshExe)) { $pwshExe = 'pwsh' }

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    } catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-checker-parity-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
function Write-Utf8([string]$Path, [string]$Text) {
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function Add-Ticket([System.Collections.Generic.List[string]]$Rows, [string]$Repo, [string]$Id, [string]$Status, [string]$Body, [string]$StatusNote = '') {
    $rel = "PLAN/${Id}_t.md"
    $row = [ordered]@{
        id       = $Id
        name     = 't'
        status   = $Status
        priority = 50
        file     = $rel
        created  = '2026-11-01'
        updated  = '2026-11-01 10:00'
    }
    if ($StatusNote) { $row['statusNote'] = $StatusNote }
    $Rows.Add(($row | ConvertTo-Json -Compress))
    Write-Utf8 (Join-Path $Repo $rel) $Body
}

function Normalize-Text([string]$Text) {
    return (($Text -replace "`r`n", "`n").Trim())
}

$saved = @{}
$envMap = @{
    SZA_PROFILE_PATH       = $null
    SZA_SPEC_CATALOG_DIR   = $null
    SZA_SKIP_RELEASE_QUEUE = $null
    SZA_PQ_IN_SYNC         = '1'
    SZA_PQ_NO_PROJECTION   = '1'
    SZA_BLOCK_LINKS        = '0'
}
foreach ($k in @($envMap.Keys) + 'SZA_PROJECT_ROOT', 'SZA_EXT_BLOCKS_STUB', 'SZA_PORTFOLIO_ROOT') {
    $saved[$k] = [Environment]::GetEnvironmentVariable($k)
}

try {
    $fixture = Join-Path $scratch 'repo'
    $profileJson = @'
{
  "version": "1",
  "projectName": "parity",
  "probes": {
    "enabled": true,
    "scanRoots": ["src"],
    "sourceRoots": ["src"],
    "callTemplate": "Timber.d(\"{Id}: {Message}\")",
    "callName": "Timber.d",
    "ownLineRegex": "^Timber\\.d\\(.*\\)$"
  },
  "releaseNote": {
    "gate": true,
    "nonProductPaths": ["^tools/"]
  },
  "publishedDocs": {
    "paths": ["docs/"]
  }
}
'@
    Write-Utf8 (Join-Path $fixture '.sza-profile.json') $profileJson
    Write-Utf8 (Join-Path $fixture 'PLAN/RELEASE_QUEUE.md') "current-next-release: 1`r`n`r`n1`r`nS0005_t  26-11-01 10:00  In Progress`r`n"
    Write-Utf8 (Join-Path $fixture 'docs/guide.md') "# Guide`n"
    Write-Utf8 (Join-Path $fixture 'docs/ALL_FEATURES.jsonl') ''
    Write-Utf8 (Join-Path $fixture 'src/App.kt') @"
fun main() {
    Timber.d("S0012: reached")
    if (true) Timber.d("S0013: inline")
}
"@
    $stubPath = Join-Path $scratch 'ext-stub.json'
    Write-Utf8 $stubPath '{"winget:101":{"state":"OPEN","labels":[{"name":"Validation-Guide"}]},"winget:102":{"state":"OPEN","labels":[{"name":"Needs-Author-Feedback"}]}}'

    $rows = [System.Collections.Generic.List[string]]::new()

    # S0005: no executed check (bare existence line exercises $script:SzaExecutedCheckPattern), no Owner inputs, no probe, no Device check.
    Add-Ticket $rows $fixture 'S0005' 'In Progress' @"
# S0005_t

**Status:** In Progress
**Complexity:** 25 - light

## Last Audit

- ``Test-Path x`` - exit 0
"@

    # S0006: clean passing ticket for audit, owner inputs, headings, spec size, evidence, plan contract (<40), capability (no §8), probe absent.
    Add-Ticket $rows $fixture 'S0006' 'In Progress' @"
# S0006_t

**Status:** In Progress
**Complexity:** 25 - light

### 3.3 Owner inputs (Approval gate)

- **Related tickets:** none

## Last Audit

- ``pwsh -File x.ps1`` - exit 0 - expected: 1 | actual: 1
"@

    # S0007: disposable temp/ evidence citation outside section 0.
    Add-Ticket $rows $fixture 'S0007' 'In Progress' @"
# S0007_t

**Status:** In Progress

## Last Audit

- Verified from temp/S0007/proof.txt (PASS).
"@

    # S0008: section 8 claims user-visible change with no ALL_FEATURES record (reminder printed, exit 0).
    Add-Ticket $rows $fixture 'S0008' 'In Progress' @"
# S0008_t

**Status:** In Progress

## 8. User impact

Added a brand new visible toggle in the main toolbar for switching display mode.
"@

    # S0010: BlockExternal waiting on winget:101.
    Add-Ticket $rows $fixture 'S0010' 'BlockExternal' "# S0010_t`n`n**Status:** BlockExternal`n" 'Pending microsoft/winget-pkgs#101'

    # S0011: BlockExternal needing author action on winget:102.
    Add-Ticket $rows $fixture 'S0011' 'BlockExternal' "# S0011_t`n`n**Status:** BlockExternal`n" 'Pending microsoft/winget-pkgs#102'

    # S0012: valid own-line probe in src/App.kt.
    Add-Ticket $rows $fixture 'S0012' 'In Progress' "# S0012_t`n`n**Status:** In Progress`n"

    # S0013: malformed inline probe in src/App.kt.
    Add-Ticket $rows $fixture 'S0013' 'In Progress' "# S0013_t`n`n**Status:** In Progress`n"

    # S0014 / S0015: cycle candidate pair for check-block-note -> block-links.ps1 -Entry.
    Add-Ticket $rows $fixture 'S0014' 'In Progress' "# S0014_t`n`n**Status:** In Progress`n"
    Add-Ticket $rows $fixture 'S0015' 'BlockByOtherTask' "# S0015_t`n`n**Status:** BlockByOtherTask`n" 'Blocker: S0014'

    # S0016: pass result touches only src/app.txt (not published docs).
    Add-Ticket $rows $fixture 'S0016' 'In Progress' "# S0016_t`n`n**Status:** In Progress`n"
    Write-Utf8 (Join-Path $fixture 'temp/S0016/pass-1/result.json') '{"summary":"ok","files":["src/app.txt"]}'

    # S0017: pass result touches docs/guide.md (published docs closed -> exit 1).
    Add-Ticket $rows $fixture 'S0017' 'In Progress' "# S0017_t`n`n**Status:** In Progress`n"
    Write-Utf8 (Join-Path $fixture 'temp/S0017/pass-1/result.json') '{"summary":"doc","files":["docs/guide.md"]}'

    # S0018: release note None - internal test.
    Add-Ticket $rows $fixture 'S0018' 'In Progress' @"
# S0018_t

**Status:** In Progress

## Release note

None - internal test fixture.
"@

    # S0019: no release note and pass result records product file src/app.txt.
    Add-Ticket $rows $fixture 'S0019' 'In Progress' "# S0019_t`n`n**Status:** In Progress`n"
    Write-Utf8 (Join-Path $fixture 'temp/S0019/pass-1/result.json') '{"summary":"prod","files":["src/app.txt"]}'

    # S0021: complexity 50 with no plan contract.
    Add-Ticket $rows $fixture 'S0021' 'Draft' "# S0021_t`n`n**Status:** Draft`n**Complexity:** 50 - complex`n"

    # S0022: complexity 50 WITH plan contract section outside Last Audit.
    Add-Ticket $rows $fixture 'S0022' 'Draft' @"
# S0022_t

**Status:** Draft
**Complexity:** 50 - complex

## Files Touched

- src/App.kt
"@

    # S0023: research/open-questions section with Resolved item.
    Add-Ticket $rows $fixture 'S0023' 'In Progress' @"
# S0023_t

**Status:** In Progress

## 6. Open questions

### 1. Default format
- **Status:** Resolved
- Keep existing JSONL format.
"@

    # S0024: research/open-questions section with Open uncarried item.
    Add-Ticket $rows $fixture 'S0024' 'In Progress' @"
# S0024_t

**Status:** In Progress

## 6. Open questions

### 1. Default format
- **Status:** Open
"@

    # S0025: duplicate ## Last Audit heading inside one # block.
    Add-Ticket $rows $fixture 'S0025' 'In Progress' @"
# S0025_t

**Status:** In Progress

## Last Audit

First copy.

## Last Audit

Second copy.
"@

    # S0026: oversized spec (> 40960 bytes) with no Evidence: link.
    $filler = ('a' * 100 + "`n") * 420
    Add-Ticket $rows $fixture 'S0026' 'In Progress' "# S0026_t`n`n**Status:** In Progress`n`n$filler"

    Write-Utf8 (Join-Path $fixture 'PLAN/spec-catalog.jsonl') (($rows -join "`n") + "`n")

    foreach ($k in $envMap.Keys) { [Environment]::SetEnvironmentVariable($k, $envMap[$k]) }
    $env:SZA_PROJECT_ROOT = $fixture
    $env:SZA_EXT_BLOCKS_STUB = $stubPath
    $env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'no-portfolio'

    # Case table covering all 14 check-*.ps1 scripts with accepted, refused, and key edge cases.
    $cases = @(
        @{ name = 'check-audit-recorded accept';            script = 'check-audit-recorded.ps1';        args = @{ Id = 'S0006'; NewStatus = 'Implemented' };                 switches = @();                        expectCode = 0 }
        @{ name = 'check-audit-recorded refuse bare-exist'; script = 'check-audit-recorded.ps1';        args = @{ Id = 'S0005'; NewStatus = 'Implemented' };                 switches = @();                        expectCode = 1 }

        @{ name = 'check-block-note accept blocker';        script = 'check-block-note.ps1';            args = @{ Id = 'S0005'; NewStatus = 'BlockByOtherTask'; StatusNote = 'Blocker: S0006' };                 switches = @('NoteSupplied'); expectCode = 0 }
        @{ name = 'check-block-note refuse cycle';          script = 'check-block-note.ps1';            args = @{ Id = 'S0014'; NewStatus = 'BlockByOtherTask'; StatusNote = 'Blocker: S0015' };                 switches = @('NoteSupplied'); expectCode = 1 }
        @{ name = 'check-block-note refuse device-check';   script = 'check-block-note.ps1';            args = @{ Id = 'S0005'; NewStatus = 'BlockNeedUserTest'; StatusNote = 'verify on device' };              switches = @('NoteSupplied'); expectCode = 1 }
        @{ name = 'check-block-note refuse external-owner'; script = 'check-block-note.ps1';            args = @{ Id = 'S0005'; NewStatus = 'BlockExternal';    StatusNote = 'sign in to console and publish' }; switches = @('NoteSupplied'); expectCode = 1 }

        @{ name = 'check-capability-recorded reminder';     script = 'check-capability-recorded.ps1';   args = @{ Id = 'S0008' };                                            switches = @();                        expectCode = 0 }
        @{ name = 'check-capability-recorded unknown';      script = 'check-capability-recorded.ps1';   args = @{ Id = 'S9999' };                                            switches = @();                        expectCode = 2 }

        @{ name = 'check-evidence-durable accept';          script = 'check-evidence-durable.ps1';      args = @{ Id = 'S0006' };                                            switches = @();                        expectCode = 0 }
        @{ name = 'check-evidence-durable refuse temp';     script = 'check-evidence-durable.ps1';      args = @{ Id = 'S0007' };                                            switches = @();                        expectCode = 1 }

        @{ name = 'check-external-blocks waiting json';     script = 'check-external-blocks.ps1';       args = @{ Id = 'S0010' };                                            switches = @('DryRun', 'Json');        expectCode = 0 }
        @{ name = 'check-external-blocks would-move text';  script = 'check-external-blocks.ps1';       args = @{ Id = 'S0011' };                                            switches = @('DryRun');                expectCode = 0 }
        @{ name = 'check-external-blocks bad-combo';        script = 'check-external-blocks.ps1';       args = @{ Id = 'S0010' };                                            switches = @('AllRepos');              expectCode = 2 }

        @{ name = 'check-damaged-file-blocks accept';       script = 'check-damaged-file-blocks.ps1';   args = @{ Id = 'S0006' };                                            switches = @('NoCompile');            expectCode = 0 }
        @{ name = 'check-damaged-file-blocks refuse';       script = 'check-damaged-file-blocks.ps1';   args = @{ Id = 'S9999' };                                            switches = @('NoCompile');            expectCode = 2 }

        @{ name = 'check-headings-unique accept';           script = 'check-headings-unique.ps1';       args = @{ Id = 'S0006' };                                            switches = @();                        expectCode = 0 }
        @{ name = 'check-headings-unique refuse';           script = 'check-headings-unique.ps1';       args = @{ Id = 'S0025' };                                            switches = @();                        expectCode = 1 }

        @{ name = 'check-open-items-carried accept';        script = 'check-open-items-carried.ps1';    args = @{ Id = 'S0023' };                                            switches = @();                        expectCode = 0 }
        @{ name = 'check-open-items-carried refuse';        script = 'check-open-items-carried.ps1';    args = @{ Id = 'S0024' };                                            switches = @();                        expectCode = 1 }

        @{ name = 'check-owner-inputs accept';              script = 'check-owner-inputs.ps1';          args = @{ Id = 'S0006' };                                            switches = @();                        expectCode = 0 }
        @{ name = 'check-owner-inputs refuse';              script = 'check-owner-inputs.ps1';          args = @{ Id = 'S0005' };                                            switches = @();                        expectCode = 1 }

        @{ name = 'check-plan-contract accept planned';     script = 'check-plan-contract.ps1';         args = @{ Id = 'S0022'; NewStatus = 'Implemented' };                 switches = @();                        expectCode = 0 }
        @{ name = 'check-plan-contract refuse';             script = 'check-plan-contract.ps1';         args = @{ Id = 'S0021'; NewStatus = 'Implemented' };                 switches = @();                        expectCode = 1 }

        @{ name = 'check-probe-absent accept';              script = 'check-probe-absent.ps1';          args = @{ Id = 'S0006' };                                            switches = @();                        expectCode = 0 }
        @{ name = 'check-probe-absent refuse';              script = 'check-probe-absent.ps1';          args = @{ Id = 'S0012' };                                            switches = @();                        expectCode = 1 }

        @{ name = 'check-probe-present accept';             script = 'check-probe-present.ps1';         args = @{ Id = 'S0012' };                                            switches = @();                        expectCode = 0 }
        @{ name = 'check-probe-present refuse inline';      script = 'check-probe-present.ps1';         args = @{ Id = 'S0013' };                                            switches = @();                        expectCode = 1 }

        @{ name = 'check-published-docs accept';            script = 'check-published-docs.ps1';        args = @{ Id = 'S0016' };                                            switches = @();                        expectCode = 0 }
        @{ name = 'check-published-docs refuse';            script = 'check-published-docs.ps1';        args = @{ Id = 'S0017' };                                            switches = @();                        expectCode = 1 }

        @{ name = 'check-release-note accept none';         script = 'check-release-note.ps1';          args = @{ Id = 'S0018' };                                            switches = @();                        expectCode = 0 }
        @{ name = 'check-release-note refuse';              script = 'check-release-note.ps1';          args = @{ Id = 'S0019' };                                            switches = @();                        expectCode = 1 }

        @{ name = 'check-spec-size accept';                 script = 'check-spec-size.ps1';             args = @{ Id = 'S0006' };                                            switches = @();                        expectCode = 0 }
        @{ name = 'check-spec-size refuse';                 script = 'check-spec-size.ps1';             args = @{ Id = 'S0026' };                                            switches = @();                        expectCode = 1 }
    )

    # Guard: every check-*.ps1 on disk must appear in the case table.
    $onDisk = @(Get-ChildItem -LiteralPath $catalogDir -Filter 'check-*.ps1' -File | Sort-Object Name | ForEach-Object { $_.Name })
    $covered = @($cases | ForEach-Object { $_.script } | Sort-Object -Unique)
    Test-Case 'case table covers every check-*.ps1 on disk' {
        $missing = @($onDisk | Where-Object { $covered -notcontains $_ })
        Assert-That ($missing.Count -eq 0) "Missing checkers in parity table: $($missing -join ', ')"
    }

    # Run all standalone cases in ONE separate child pwsh process; each case gets a fresh Runspace
    # (zero reused functions, zero reuse token, fresh script scope) across a bounded wave.
    $manifestPath = Join-Path $scratch 'cases.json'
    $standaloneOutPath = Join-Path $scratch 'standalone.json'
    $runnerScript = Join-Path $scratch 'standalone-runner.ps1'

    $manifest = foreach ($c in $cases) {
        [ordered]@{
            name     = $c.name
            script   = (Join-Path $catalogDir $c.script)
            args     = $c.args
            switches = [string[]]@($c.switches)
        }
    }
    Write-Utf8 $manifestPath (ConvertTo-Json -InputObject @($manifest) -Depth 5)

    Write-Utf8 $runnerScript @'
param([string]$ManifestPath, [string]$OutPath)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$items = @(Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json)
$results = @{}
$maxParallel = [Math]::Min(12, [Math]::Max(4, [Environment]::ProcessorCount))
$worker = {
    param($ScriptPath, $ArgPairs, $Switches)
    $splat = @{}
    foreach ($p in $ArgPairs) { $splat[$p.Key] = $p.Value }
    foreach ($s in $Switches) { $splat[$s] = $true }
    $global:LASTEXITCODE = 0
    $lines = @(& $ScriptPath @splat *>&1 | ForEach-Object { "$_" })
    [pscustomobject]@{
        code = [int]$LASTEXITCODE
        text = (($lines -join "`n") -replace "`r`n", "`n").Trim()
    }
}
$active = [System.Collections.Generic.List[object]]::new()
function Wait-OneSlot {
    while ($true) {
        for ($i = 0; $i -lt $active.Count; $i++) {
            if ($active[$i].handle.IsCompleted) {
                $slot = $active[$i]
                $active.RemoveAt($i)
                try {
                    $res = $slot.ps.EndInvoke($slot.handle)
                    if ($slot.ps.HadErrors -and $res.Count -eq 0) {
                        $err = ($slot.ps.Streams.Error | ForEach-Object { "$_" }) -join "`n"
                        $results[$slot.name] = [ordered]@{ code = -1; text = "RUNSPACE_ERROR: $err" }
                    } else {
                        $r = $res[0]
                        $results[$slot.name] = [ordered]@{ code = [int]$r.code; text = [string]$r.text }
                    }
                } finally {
                    $slot.ps.Dispose()
                }
                return
            }
        }
        Start-Sleep -Milliseconds 10
    }
}
foreach ($it in $items) {
    if ($active.Count -ge $maxParallel) { Wait-OneSlot }
    $pairs = [System.Collections.Generic.List[object]]::new()
    if ($null -ne $it.args) {
        foreach ($prop in $it.args.PSObject.Properties) {
            $pairs.Add([pscustomobject]@{ Key = [string]$prop.Name; Value = $prop.Value })
        }
    }
    $sw = [string[]]@($it.switches)
    $iss = [Management.Automation.Runspaces.InitialSessionState]::CreateDefault2()
    $ps = [powershell]::Create($iss)
    $null = $ps.AddScript($worker).AddArgument([string]$it.script).AddArgument($pairs.ToArray()).AddArgument($sw)
    $active.Add([pscustomobject]@{ name = [string]$it.name; ps = $ps; handle = $ps.BeginInvoke() })
}
while ($active.Count -gt 0) { Wait-OneSlot }
[IO.File]::WriteAllText($OutPath, (ConvertTo-Json -InputObject $results -Depth 4 -Compress), [Text.UTF8Encoding]::new($false))
'@

    # Start standalone cases in ONE separate child pwsh process while the parent loads _lib.ps1
    # and runs nested cases under Invoke-WithSpecCatalogReuse, overlapping both waves cleanly.
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    $psi.ArgumentList.Add('-NoProfile')
    $psi.ArgumentList.Add('-File')
    $psi.ArgumentList.Add($runnerScript)
    $psi.ArgumentList.Add('-ManifestPath')
    $psi.ArgumentList.Add($manifestPath)
    $psi.ArgumentList.Add('-OutPath')
    $psi.ArgumentList.Add($standaloneOutPath)
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $childProc = [Diagnostics.Process]::Start($psi)
    $stdoutTask = $childProc.StandardOutput.ReadToEndAsync()
    $stderrTask = $childProc.StandardError.ReadToEndAsync()

    # Load catalog library across 3 parallel nested runspaces (each loading _lib.ps1 once and
    # running its slice of checkers under Invoke-WithSpecCatalogReuse with dirty caller writer state)
    # so the full 14-checker parity suite stays comfortably inside the fast tier under load.
    $nestedWorker = {
        param($LibFile, $CatalogDir, $Slice)
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        . $LibFile
        $outMap = @{}
        $savedMutex = $script:CatalogMutex
        $savedPending = $script:ProjectionPending
        $savedSync = Get-Variable -Name SzaWriteSync -Scope Script -ValueOnly -ErrorAction Ignore
        try {
            $script:CatalogMutex = 'held'
            $script:ProjectionPending = $true
            $script:SzaWriteSync = $true
            $active = Invoke-WithSpecCatalogReuse {
                $tok = Get-Variable -Name SzaSpecCatalogReuse -ValueOnly -ErrorAction Ignore
                ($null -ne $tok -and
                    [IO.Path]::GetFullPath([string]$tok.LibDir) -ceq [IO.Path]::GetFullPath($CatalogDir) -and
                    [string]$tok.Context -ceq (Get-SzaReuseContext))
            }
            foreach ($c in $Slice) {
                $scriptPath = Join-Path $CatalogDir $c.script
                $splat = @{}
                foreach ($k in $c.args.Keys) { $splat[$k] = $c.args[$k] }
                foreach ($s in $c.switches) { $splat[$s] = $true }
                $lines = Invoke-WithSpecCatalogReuse {
                    $global:LASTEXITCODE = 0
                    @(& $scriptPath @splat *>&1 | ForEach-Object { "$_" })
                }
                $outMap[$c.name] = [ordered]@{
                    code = [int]$LASTEXITCODE
                    text = (($lines -join "`n") -replace "`r`n", "`n").Trim()
                }
            }
        } finally {
            $script:CatalogMutex = $savedMutex
            $script:ProjectionPending = $savedPending
            $script:SzaWriteSync = $savedSync
        }
        [pscustomobject]@{ active = [bool]$active; map = $outMap }
    }

    $nestedBuckets = @(@(), @(), @())
    for ($ci = 0; $ci -lt $cases.Count; $ci++) {
        $nestedBuckets[$ci % 3] += $cases[$ci]
    }
    $nestedSlots = [System.Collections.Generic.List[object]]::new()
    try {
        foreach ($bucket in $nestedBuckets) {
            if ($bucket.Count -eq 0) { continue }
            $iss = [Management.Automation.Runspaces.InitialSessionState]::CreateDefault2()
            $ps = [powershell]::Create($iss)
            $null = $ps.AddScript($nestedWorker).AddArgument($libFile).AddArgument($catalogDir).AddArgument($bucket)
            $nestedSlots.Add([pscustomobject]@{ ps = $ps; handle = $ps.BeginInvoke() })
        }
        $nestedMap = @{}
        $reuseActive = $true
        foreach ($slot in $nestedSlots) {
            $res = $slot.ps.EndInvoke($slot.handle)
            if ($slot.ps.HadErrors -and $res.Count -eq 0) {
                $err = ($slot.ps.Streams.Error | ForEach-Object { "$_" }) -join "`n"
                throw "nested worker failed: $err"
            }
            if (-not [bool]$res[0].active) { $reuseActive = $false }
            foreach ($k in $res[0].map.Keys) { $nestedMap[$k] = $res[0].map[$k] }
        }
    } finally {
        foreach ($slot in $nestedSlots) {
            try { $slot.ps.Dispose() } catch {}
        }
    }

    Test-Case 'Invoke-WithSpecCatalogReuse activates matching token' {
        Assert-That ([bool]$reuseActive) 'reuse token was missing or did not match catalogDir/context'
    }

    $exited = $childProc.WaitForExit(15000)
    if (-not $exited) {
        try { $childProc.Kill($true) } catch {}
        throw 'standalone runner timed out after 15 s'
    }
    $childCode = $childProc.ExitCode
    $childErr = ($stderrTask.GetAwaiter().GetResult() + ' ' + $stdoutTask.GetAwaiter().GetResult()).Trim()
    Assert-That ($childCode -eq 0 -and (Test-Path -LiteralPath $standaloneOutPath)) "standalone runner failed (exit $childCode): $childErr"
    $standaloneMap = Get-Content -LiteralPath $standaloneOutPath -Raw | ConvertFrom-Json -AsHashtable

    foreach ($c in $cases) {
        Test-Case "$($c.name) (parity)" {
            $alone = $standaloneMap[$c.name]
            $nested = $nestedMap[$c.name]
            $aloneCode = [int]$alone['code']
            $aloneText = Normalize-Text ([string]$alone['text'])
            $nestedCode = [int]$nested['code']
            $nestedText = [string]$nested['text']
            Assert-That ($aloneCode -eq $c.expectCode) "standalone exit $aloneCode, expected $($c.expectCode); output: $aloneText"
            Assert-That ($nestedCode -eq $aloneCode) "exit mismatch: standalone $aloneCode, nested $nestedCode`n  standalone: $aloneText`n  nested:     $nestedText"
            Assert-That ($nestedText -ceq $aloneText) "output mismatch:`n  standalone: $aloneText`n  nested:     $nestedText"
        }
    }
} finally {
    if ($null -ne (Get-Variable -Name childProc -ValueOnly -ErrorAction Ignore)) {
        try { if (-not $childProc.HasExited) { $childProc.Kill($true) } } catch {}
        try { $childProc.Dispose() } catch {}
    }
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}

Write-Host "checker-reuse-parity: $passed of $run passed, $failed failed"
exit $(if ($failed) { 1 } else { 0 })
