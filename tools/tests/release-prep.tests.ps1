<#
    Fast sandbox suite for CANONR-0709 (TASK-FLOW 0.82 section 57 items A-C):
    per-repository release preparation state (PLAN/release-prep.json), **Stage:** release-prep and
    **Stage:** after-release headers in the local picker and pq, named-ticket override, pq status counts,
    ship-package closing, missing/unreadable state fallback with warning, and PQShell parity.

    Cases:
      1. release-prep ticket: held when state missing, offered when open, held again when closed, skip-cache override.
      2. after-release ticket: offered before window-freeze (closed, runs, fixes), held in window-freeze/docs/gate,
         offered again when closed directly and after lift (which strips **Stage:** after-release only).
      3. Another project in the sandbox registry is unaffected; body prose **Stage:** does not hold an ordinary ticket;
         a spec file with CRLF line endings (BB0001) is held like an LF one.
      4. Named ticket always runs: spec-preamble (session) and Get-PqNextRank -NamedTicket (pq -Ticket) bypass stage holds.
      5. Missing state -> ordinary work without warning; corrupt JSON / bad phase / non-bool open -> ordinary work with warning.
      6. ship-package.ps1 closes open state on publish (not on -DryRun) and removes after-release headers.
      7. pq status -Json reports per-project held counts, open/phase, and warnings.
      8. release-prep.ps1 CLI open/phase/lift round-trip and phase refusal when closed.
      9. PQShell PortfolioState.vb and MainForm.vb read and display the same release-prep state.

    Uses a throwaway sandbox directory and throwaway SZA_PORTFOLIO_ROOT; touches no real repo or portfolio state.
    -KeepScratch leaves the sandbox for inspection.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$SourceRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$harness = Join-Path $SourceRoot 'tools/harness'
$preflight = Join-Path $harness 'spec_catalog/spec-next-preflight.ps1'
$preamble = Join-Path $harness 'spec_catalog/spec-preamble.ps1'
$rpCli = Join-Path $harness 'spec_catalog/release-prep.ps1'
$shipCli = Join-Path $harness 'spec_catalog/ship-package.ps1'
$pqCli = Join-Path $harness 'portfolio/pq.ps1'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source

. (Join-Path $harness 'spec_catalog/_release-prep.ps1')
. (Join-Path $harness 'portfolio/lib/picker.ps1')
. (Join-Path $harness 'portfolio/lib/paths.ps1')
. (Join-Path $harness 'portfolio/lib/events.ps1')
. (Join-Path $harness 'portfolio/lib/delivery.ps1')
. (Join-Path $harness 'portfolio/lib/registry.ps1')
. (Join-Path $harness 'portfolio/lib/queue-file.ps1')
. (Join-Path $harness 'portfolio/lib/ledger-watch.ps1')
. (Join-Path $harness 'portfolio/lib/xrepo.ps1')
. (Join-Path $harness 'portfolio/lib/rank.ps1')
. (Join-Path $harness 'portfolio/lib/loop.ps1')

$clock = [Diagnostics.Stopwatch]::StartNew()
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
function Write-Utf8([string]$Path, [string]$Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}
function New-SandboxRepo([string]$Dir, [string]$Prefix, [object[]]$Tickets, [string]$QueueText = '') {
    $profileJson = [ordered]@{
        version = '1'
        projectName = (Split-Path -Leaf $Dir)
        envPrefix = 'SZA'
        grammar = [ordered]@{
            ticketIdPattern = "^${Prefix}\d{4}$"
            specFilePattern = "^PLAN/(archive/)?${Prefix}\d{4}_"
            specFileTemplate = 'PLAN/{0}_{1}.md'
        }
    } | ConvertTo-Json -Depth 5
    Write-Utf8 (Join-Path $Dir '.sza-profile.json') $profileJson
    $rows = foreach ($t in $Tickets) {
        $file = "PLAN/$($t.id)_$($t.slug).md"
        $stageLine = if ($t.stage) { "**Stage:** $($t.stage)`n" } else { '' }
        $body = if ($t.body) { $t.body } else { "## 0. Owner request`n`nBody.`n" }
        $specText = "# $($t.id)_$($t.slug)`n`n**Status:** $($t.status)`n${stageLine}`n$body"
        if ($t.crlf) { $specText = $specText.Replace("`n", "`r`n") }
        Write-Utf8 (Join-Path $Dir $file) $specText
        ([ordered]@{ id = $t.id; name = $t.slug; status = $t.status; priority = $t.pri; file = $file; created = '2026-12-23'; updated = '2026-12-23 00:00' } | ConvertTo-Json -Compress)
    }
    Write-Utf8 (Join-Path $Dir 'PLAN/spec-catalog.jsonl') (($rows -join "`n") + "`n")
    if ($QueueText) { Write-Utf8 (Join-Path $Dir 'PLAN/RELEASE_QUEUE.md') $QueueText }
    return $Dir
}
function Start-ChildTool([string]$RepoDir, [string]$Script, [string[]]$ToolArgs, [hashtable]$ExtraEnv = @{}) {
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($a in (@('-NoProfile', '-File', $Script) + $ToolArgs)) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $RepoDir
    $psi.Environment['SZA_PROJECT_ROOT'] = $RepoDir
    $psi.Environment['SZA_PORTFOLIO_ROOT'] = $portfolioRoot
    foreach ($k in $ExtraEnv.Keys) { $psi.Environment[[string]$k] = [string]$ExtraEnv[$k] }
    $p = [Diagnostics.Process]::Start($psi)
    [pscustomobject]@{ script = $Script; process = $p; out = $p.StandardOutput.ReadToEndAsync(); err = $p.StandardError.ReadToEndAsync() }
}
function Wait-ChildTool($Started) {
    if (-not $Started.process.WaitForExit(30000)) { try { $Started.process.Kill($true) } catch { }; throw "child timed out: $($Started.script)" }
    $Started.process.WaitForExit()
    [pscustomobject]@{ code = $Started.process.ExitCode; out = [string]$Started.out.Result; err = [string]$Started.err.Result }
}
function Invoke-ChildTool([string]$RepoDir, [string]$Script, [string[]]$ToolArgs, [hashtable]$ExtraEnv = @{}) {
    Wait-ChildTool (Start-ChildTool $RepoDir $Script $ToolArgs $ExtraEnv)
}
function Read-JsonLine([string]$Text) {
    $line = @($Text -split "`r?`n" | Where-Object { $_.Trim().StartsWith('{') } | Select-Object -Last 1)
    Assert-That ($line.Count -eq 1) "no JSON object in output: $Text"
    return ($line[0] | ConvertFrom-Json)
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('release-prep-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolioRoot = Join-Path $scratch 'portfolio'
New-Item -ItemType Directory -Path $portfolioRoot -Force | Out-Null

$savedRoot = [Environment]::GetEnvironmentVariable('SZA_PROJECT_ROOT')
$savedPortfolio = [Environment]::GetEnvironmentVariable('SZA_PORTFOLIO_ROOT')
$savedPicker = [Environment]::GetEnvironmentVariable('SZA_PQ_PICKER')
$savedProfile = [Environment]::GetEnvironmentVariable('SZA_PROFILE_PATH')

try {
    [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $portfolioRoot)
    [Environment]::SetEnvironmentVariable('SZA_PROFILE_PATH', $null)

    $repoA = New-SandboxRepo (Join-Path $scratch 'repo-a') 'AA' @(
        [pscustomobject]@{ id = 'AA0001'; slug = 'full-run';      status = 'Draft'; pri = 90; stage = 'release-prep' }
        [pscustomobject]@{ id = 'AA0002'; slug = 'ui-change';     status = 'Draft'; pri = 80; stage = 'after-release' }
        [pscustomobject]@{ id = 'AA0003'; slug = 'ordinary-work'; status = 'Draft'; pri = 50; stage = ''; body = "## 0. Owner request`n`nMentions header:`n**Stage:** release-prep`n" }
    ) "current-next-release: 2`n`n## 2`n- AA0001`n- AA0002`n- AA0003`n"

    $repoB = New-SandboxRepo (Join-Path $scratch 'repo-b') 'BB' @(
        [pscustomobject]@{ id = 'BB0001'; slug = 'other-rp';   status = 'Draft'; pri = 90; stage = 'release-prep'; crlf = $true }
        [pscustomobject]@{ id = 'BB0002'; slug = 'other-ar';   status = 'Draft'; pri = 80; stage = 'after-release' }
        [pscustomobject]@{ id = 'BB0003'; slug = 'other-work'; status = 'Draft'; pri = 50; stage = '' }
    )

    $repoBad = New-SandboxRepo (Join-Path $scratch 'repo-bad') 'CC' @(
        [pscustomobject]@{ id = 'CC0001'; slug = 'bad-rp';   status = 'Draft'; pri = 90; stage = 'release-prep' }
        [pscustomobject]@{ id = 'CC0002'; slug = 'bad-work'; status = 'Draft'; pri = 50; stage = '' }
    )
    Write-Utf8 (Join-Path $repoBad 'PLAN/release-prep.json') '{not-valid-json'

    $repoShip = New-SandboxRepo (Join-Path $scratch 'repo-ship') 'DD' @(
        [pscustomobject]@{ id = 'DD0001'; slug = 'ship-ar'; status = 'Draft'; pri = 80; stage = 'after-release' }
    ) "current-next-release: 2`n`n## 2`n- DD0001`n"
    $null = Open-ReleasePrepState -SpecsDir (Join-Path $repoShip 'PLAN') -Phase 'gate' -Note 'release candidate'

    $repoStatus = New-SandboxRepo (Join-Path $scratch 'repo-status') 'EE' @(
        [pscustomobject]@{ id = 'EE0001'; slug = 'st-ar'; status = 'Draft'; pri = 80; stage = 'after-release' }
    )
    $null = Open-ReleasePrepState -SpecsDir (Join-Path $repoStatus 'PLAN') -Phase 'window-freeze'

    $registry = [ordered]@{
        schemaVersion = '1.0'
        permissionMode = 'acceptEdits'
        maxWorkers = 2
        repos = @(
            [ordered]@{ key = 'alpha'; path = $repoA; enabled = $true; rank = 10 }
            [ordered]@{ key = 'beta';  path = $repoB; enabled = $true; rank = 20 }
            [ordered]@{ key = 'gamma'; path = $repoBad; enabled = $true; rank = 30 }
        )
    }
    $statusRegistry = [ordered]@{
        schemaVersion = '1.0'
        permissionMode = 'acceptEdits'
        maxWorkers = 2
        repos = @(
            [ordered]@{ key = 'alpha'; path = $repoStatus; enabled = $true; rank = 10 }
            [ordered]@{ key = 'beta';  path = $repoB; enabled = $true; rank = 20 }
            [ordered]@{ key = 'gamma'; path = $repoBad; enabled = $true; rank = 30 }
        )
    }
    Write-Utf8 (Join-Path $portfolioRoot 'repos.json') (($registry | ConvertTo-Json -Depth 6) + "`n")
    $statusPortfolioRoot = Join-Path $scratch 'portfolio-status'
    New-Item -ItemType Directory -Path $statusPortfolioRoot -Force | Out-Null
    Write-Utf8 (Join-Path $statusPortfolioRoot 'repos.json') (($statusRegistry | ConvertTo-Json -Depth 6) + "`n")
    $regRead = Read-PqRegistry
    Assert-That $regRead.ok "sandbox registry failed validation: $($regRead.errors | ConvertTo-Json -Compress)"
    $regObj = $regRead.registry

    # Launch independent CLI children in parallel so the whole suite stays well inside the fast tier.
    $pPre = Start-ChildTool $repoB $preamble @('-Id', 'BB0001', '-NoLease', '-NoDrift')
    $pBad = Start-ChildTool $repoBad $preflight @('-NoDrift', '-Format', 'json')
    $pDry = Start-ChildTool $repoShip $shipCli @('-Version', '2026.1223.1', '-DryRun')
    $pStatus = Start-ChildTool $repoStatus $pqCli @('status', '-Json') @{ SZA_PORTFOLIO_ROOT = $statusPortfolioRoot }
    $pCliShow = Start-ChildTool $repoBad $rpCli @('show', '-Json')

    $specsA = Join-Path $repoA 'PLAN'
    $specsB = Join-Path $repoB 'PLAN'
    $specsBad = Join-Path $repoBad 'PLAN'

    Test-Case '1. release-prep ticket held in ordinary work, offered when open, held again when closed, overrides skip-cache' {
        # Missing state = ordinary work, no warning.
        $r0 = Invoke-PqPicker -RepoPath $repoA -RankProjection
        Assert-That $r0.ok "picker failed: $($r0.message)"
        Assert-That ($r0.payload.selected.id -ceq 'AA0002') "expected AA0002 (ordinary/after-release), got $($r0.payload.selected.id)"
        $rpSkip = @($r0.payload.auto_skipped | Where-Object { $_.id -ceq 'AA0001' })
        Assert-That ($rpSkip.Count -eq 1 -and $rpSkip[0].reason -ceq 'stage-release-prep') 'AA0001 should be skipped as stage-release-prep'
        Assert-That ([string]::IsNullOrEmpty([string]$r0.payload.release_prep.warning)) 'missing state must produce no warning'

        # Seed a stale skip-cache entry for AA0001 to verify stage-* is overridden when state opens.
        Write-Utf8 (Join-Path $repoA 'temp/spec-next-skip-cache.json') '{"AA0001":{"reason":"stage-release-prep","at":"2026-12-23"}}'

        $null = Open-ReleasePrepState -SpecsDir $specsA -Phase 'runs' -Note 'owner go'
        $r1 = Invoke-PqPicker -RepoPath $repoA -RankProjection
        Assert-That ($r1.ok -and $r1.payload.selected.id -ceq 'AA0001') "expected AA0001 offered when open, got $($r1.payload.selected.id)"
        Assert-That ($r1.payload.skip_cache_overridden_ids -ccontains 'AA0001') 'stale stage-release-prep cache must be overridden'
        [IO.File]::Delete((Join-Path $repoA 'temp/spec-next-skip-cache.json'))

        # Close state directly (open=false): AA0001 held again.
        $null = Write-ReleasePrepState -SpecsDir $specsA -Open $false -Phase $null -ClosedAt (Get-ReleasePrepNowUtc) -ClosedBy 'lift'
        $r2 = Invoke-PqPicker -RepoPath $repoA -RankProjection
        Assert-That ($r2.ok -and $r2.payload.selected.id -ceq 'AA0002') "expected AA0001 held again after close, got $($r2.payload.selected.id)"
    }

    Test-Case '2. after-release ticket offered before window-freeze, held in window-freeze/docs/gate, offered again on close/lift' {
        # Before window-freeze: runs and fixes offer AA0002.
        $null = Open-ReleasePrepState -SpecsDir $specsA -Phase 'runs'
        $rRuns = Invoke-PqPicker -RepoPath $repoA -RankProjection -Exclude @('AA0001')
        Assert-That ($rRuns.payload.selected.id -ceq 'AA0002') "expected AA0002 offered in runs, got $($rRuns.payload.selected.id)"

        $null = Set-ReleasePrepPhase -SpecsDir $specsA -Phase 'fixes'
        $rFixes = Invoke-PqPicker -RepoPath $repoA -RankProjection -Exclude @('AA0001')
        Assert-That ($rFixes.payload.selected.id -ceq 'AA0002') "expected AA0002 offered in fixes, got $($rFixes.payload.selected.id)"

        # window-freeze, docs, gate all hold AA0002; AA0003 (with **Stage:** in body prose) stays offered!
        foreach ($ph in @('window-freeze', 'docs', 'gate')) {
            $null = Set-ReleasePrepPhase -SpecsDir $specsA -Phase $ph
            $rPh = Invoke-PqPicker -RepoPath $repoA -RankProjection -Exclude @('AA0001')
            Assert-That ($rPh.payload.selected.id -ceq 'AA0003') "expected AA0003 in phase $ph (AA0002 held, AA0003 body prose ignored), got $($rPh.payload.selected.id)"
            $arSkip = @($rPh.payload.auto_skipped | Where-Object { $_.id -ceq 'AA0002' })
            Assert-That ($arSkip.Count -eq 1 -and $arSkip[0].reason -ceq 'stage-after-release') "AA0002 should be stage-after-release in $ph"
        }

        # Direct close (even before header removal) stops holding AA0002.
        $null = Write-ReleasePrepState -SpecsDir $specsA -Open $false -Phase $null -ClosedAt (Get-ReleasePrepNowUtc) -ClosedBy 'lift'
        $rClosed = Invoke-PqPicker -RepoPath $repoA -RankProjection
        Assert-That ($rClosed.payload.selected.id -ceq 'AA0002') "expected AA0002 offered again after direct close, got $($rClosed.payload.selected.id)"

        # Lift via helper removes **Stage:** after-release header and preserves **Stage:** release-prep header.
        $null = Open-ReleasePrepState -SpecsDir $specsA -Phase 'window-freeze'
        $lifted = Close-ReleasePrepState -SpecsDir $specsA -ClosedBy 'lift' -ProjectRoot $repoA
        Assert-That ($lifted.wasOpen -and $lifted.removedFrom.Count -eq 1 -and $lifted.removedFrom[0] -like '*AA0002*') "lift must strip AA0002 header only, got $($lifted.removedFrom -join ',')"
        $aa1Text = [IO.File]::ReadAllText((Join-Path $repoA 'PLAN/AA0001_full-run.md'))
        $aa2Text = [IO.File]::ReadAllText((Join-Path $repoA 'PLAN/AA0002_ui-change.md'))
        Assert-That ($aa1Text -match '(?m)^\*\*Stage:\*\*\s*release-prep$') 'lift must keep release-prep header on AA0001'
        Assert-That ($aa2Text -notmatch '(?m)^\*\*Stage:\*\*\s*after-release$') 'lift must remove after-release header on AA0002'
        # Restore header on AA0002 for subsequent tests.
        Write-Utf8 (Join-Path $repoA 'PLAN/AA0002_ui-change.md') $aa2Text.Replace("**Status:** Draft`n", "**Status:** Draft`n**Stage:** after-release`n")
    }

    Test-Case '3. another project is unaffected by open or window-freeze in alpha' {
        $null = Open-ReleasePrepState -SpecsDir $specsA -Phase 'window-freeze'
        $rb = Invoke-PqPicker -RepoPath $repoB -RankProjection
        Assert-That ($rb.ok -and $rb.payload.selected.id -ceq 'BB0002') "beta must be unaffected (BB0001 held, BB0002 offered), got $($rb.payload.selected.id)"
        $bRp = @($rb.payload.auto_skipped | Where-Object { $_.id -ceq 'BB0001' })
        Assert-That ($bRp.Count -eq 1 -and $bRp[0].reason -ceq 'stage-release-prep') 'BB0001 must remain held in beta'
        Assert-That (-not $rb.payload.release_prep.open) 'beta state must remain closed'
    }

    Test-Case '4. named ticket always runs in session preamble and pq -NamedTicket' {
        # alpha is in window-freeze (AA0002 held); beta is closed (BB0001 held).
        $null = Open-ReleasePrepState -SpecsDir $specsA -Phase 'window-freeze'
        $namedAr = Get-PqNextRank -Registry $regObj -HarnessRoot $harness -NamedTicket 'alpha:AA0002' -Slots 1 -StopAfter 1
        Assert-That ($namedAr.named.offered -and $namedAr.candidates.Count -eq 1 -and $namedAr.candidates[0].id -ceq 'AA0002') "named after-release ticket must run in window-freeze (why=$($namedAr.named.why))"

        $namedRp = Get-PqNextRank -Registry $regObj -HarnessRoot $harness -NamedTicket 'beta:BB0001' -Slots 1 -StopAfter 1
        Assert-That ($namedRp.named.offered -and $namedRp.candidates.Count -eq 1 -and $namedRp.candidates[0].id -ceq 'BB0001') "named release-prep ticket must run while closed (why=$($namedRp.named.why))"

        $pre = Wait-ChildTool $pPre
        Assert-That ($pre.code -eq 0 -and $pre.out -match 'spec-preamble BB0001') "session preamble must resolve BB0001: $($pre.err)$($pre.out)"
    }

    Test-Case '5. unreadable state files fall back to ordinary work and emit a warning' {
        # Corrupt JSON tested via real local picker child (spec-next-preflight.ps1) for stderr + JSON warning.
        $res = Wait-ChildTool $pBad
        Assert-That ($res.code -eq 0) "spec-next-preflight exited $($res.code): $($res.err)"
        $pl = Read-JsonLine $res.out
        Assert-That ($pl.selected.id -ceq 'CC0002') "corrupt state must act as ordinary work (CC0001 held, CC0002 selected), got $($pl.selected.id)"
        Assert-That (-not [string]::IsNullOrEmpty([string]$pl.release_prep.warning) -and $res.err -match 'warning:') "expected warning in JSON and stderr, err=$($res.err)"

        $cliShow = Wait-ChildTool $pCliShow
        Assert-That ($cliShow.code -eq 0 -and $cliShow.err -match 'warning:') "release-prep show must exit 0 and warn on corrupt file: $($cliShow.err)"
        $cliObj = $cliShow.out | ConvertFrom-Json
        Assert-That (-not $cliObj.valid -and -not $cliObj.open -and $cliObj.held.releasePrep -eq 1) 'release-prep show JSON must report closed with held count 1'

        # Unknown phase while open and non-bool open via helper.
        Write-Utf8 (Join-Path $specsBad 'release-prep.json') '{"open":true,"phase":"bogus"}'
        $s1 = Read-ReleasePrepState -SpecsDir $specsBad
        Assert-That (-not $s1.valid -and -not $s1.open -and $s1.warning -match 'unknown or missing phase') 'unknown phase must warn and close'

        Write-Utf8 (Join-Path $specsBad 'release-prep.json') '{"open":"yes","phase":"runs"}'
        $s2 = Read-ReleasePrepState -SpecsDir $specsBad
        Assert-That (-not $s2.valid -and -not $s2.open -and $s2.warning -match 'boolean') 'non-boolean open must warn and close'

        # Restore corrupt JSON.
        Write-Utf8 (Join-Path $specsBad 'release-prep.json') '{not-valid-json'
    }

    Test-Case '6. ship-package closes open release-prep on publish (not DryRun) and strips after-release header' {
        $dry = Wait-ChildTool $pDry
        $specsShip = Join-Path $repoShip 'PLAN'
        Assert-That ($dry.code -eq 0 -and $dry.out -match 'DRY RUN - would close release preparation') "dry run output unexpected: $($dry.err)$($dry.out)"
        Assert-That ((Read-ReleasePrepState -SpecsDir $specsShip).open) 'DryRun must leave state open'
        Assert-That ([IO.File]::ReadAllText((Join-Path $repoShip 'PLAN/DD0001_ship-ar.md')) -match '\*\*Stage:\*\*\s*after-release') 'DryRun must leave header intact'

        $pub = Invoke-ChildTool $repoShip $shipCli @('-Version', '2026.1223.1')
        Assert-That ($pub.code -eq 0 -and $pub.out -match 'closed release preparation') "publish output unexpected: $($pub.err)$($pub.out)"
        $after = Read-ReleasePrepState -SpecsDir $specsShip
        Assert-That (-not $after.open -and $after.closedBy -ceq 'release') 'publish must close state with closedBy=release'
        Assert-That ([IO.File]::ReadAllText((Join-Path $repoShip 'PLAN/DD0001_ship-ar.md')) -notmatch '\*\*Stage:\*\*\s*after-release') 'publish must remove after-release header'
    }

    Test-Case '7. pq status -Json counts held tickets per project and surfaces state/phase/warnings' {
        $st = Wait-ChildTool $pStatus
        Assert-That ($st.code -eq 0) "pq status exited $($st.code): $($st.err)"
        $json = $st.out | ConvertFrom-Json
        $byRepo = @{}
        foreach ($e in @($json.releasePrep)) { $byRepo[[string]$e.repo] = $e }
        Assert-That ($byRepo.ContainsKey('alpha') -and $byRepo['alpha'].open -and $byRepo['alpha'].phase -ceq 'window-freeze' -and $byRepo['alpha'].heldAfterRelease -eq 1 -and $byRepo['alpha'].heldReleasePrep -eq 0) "alpha status wrong: $($byRepo['alpha'] | ConvertTo-Json -Compress)"
        Assert-That ($byRepo.ContainsKey('beta') -and -not $byRepo['beta'].open -and $byRepo['beta'].heldReleasePrep -eq 1 -and $byRepo['beta'].heldAfterRelease -eq 0) "beta status wrong: $($byRepo['beta'] | ConvertTo-Json -Compress)"
        Assert-That ($byRepo.ContainsKey('gamma') -and -not $byRepo['gamma'].open -and $byRepo['gamma'].heldReleasePrep -eq 1 -and -not [string]::IsNullOrEmpty([string]$byRepo['gamma'].warning)) "gamma status wrong: $($byRepo['gamma'] | ConvertTo-Json -Compress)"
    }

    Test-Case '8. release-prep.ps1 CLI open/phase/lift round-trip and phase refusal when closed' {
        $cliRepo = New-SandboxRepo (Join-Path $scratch 'repo-cli') 'FF' @(
            [pscustomobject]@{ id = 'FF0001'; slug = 'cli-ar'; status = 'Draft'; pri = 50; stage = 'after-release' }
        )
        $rPhaseClosed = Invoke-ChildTool $cliRepo $rpCli @('phase', '-Phase', 'docs')
        Assert-That ($rPhaseClosed.code -eq 1) "phase while closed must exit 1, got $($rPhaseClosed.code)"
        $rOpen = Invoke-ChildTool $cliRepo $rpCli @('open', '-Note', 'owner go', '-Json')
        Assert-That ($rOpen.code -eq 0 -and ($rOpen.out | ConvertFrom-Json).state.phase -ceq 'runs') "open failed: $($rOpen.err)$($rOpen.out)"
        $rMove = Invoke-ChildTool $cliRepo $rpCli @('phase', '-Phase', 'window-freeze', '-Json')
        Assert-That ($rMove.code -eq 0 -and ($rMove.out | ConvertFrom-Json).state.freezeActive) "phase move failed: $($rMove.err)$($rMove.out)"
        $rLift = Invoke-ChildTool $cliRepo $rpCli @('lift', '-Json')
        Assert-That ($rLift.code -eq 0 -and -not ($rLift.out | ConvertFrom-Json).state.open) "lift failed: $($rLift.err)$($rLift.out)"
        Assert-That ([IO.File]::ReadAllText((Join-Path $cliRepo 'PLAN/FF0001_cli-ar.md')) -notmatch '\*\*Stage:\*\*\s*after-release') 'CLI lift must strip after-release header'
    }

    Test-Case '9. PQShell PortfolioState.vb and MainForm.vb read and display release-prep state' {
        $psVb = [IO.File]::ReadAllText((Join-Path $harness 'portfolio/gui/src/PortfolioState.vb'))
        $mfVb = [IO.File]::ReadAllText((Join-Path $harness 'portfolio/gui/src/MainForm.vb'))
        Assert-That ($psVb.Contains('Public Property ReleasePrepOpen As Boolean = False') -and
                     $psVb.Contains('Public Property ReleasePrepPhase As String = ""') -and
                     $psVb.Contains('Public Property ReleasePrepWarning As String = ""') -and
                     $psVb.Contains('Function GetReleasePrepState(') -and
                     $psVb.Contains('release-prep.json')) 'PortfolioState.vb missing release-prep state reader'
        Assert-That ($mfVb.Contains('prep: {r.ReleasePrepPhase}') -and $mfVb.Contains('Release preparation open')) 'MainForm.vb missing release-prep status display'
    }
}
finally {
    [Environment]::SetEnvironmentVariable('SZA_PROJECT_ROOT', $savedRoot)
    [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $savedPortfolio)
    [Environment]::SetEnvironmentVariable('SZA_PQ_PICKER', $savedPicker)
    [Environment]::SetEnvironmentVariable('SZA_PROFILE_PATH', $savedProfile)
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ("RESULT  run={0}  passed={1}  failed={2}  {3} s" -f $run, $passed, $failed, [math]::Round($clock.Elapsed.TotalSeconds, 1))
if ($failed -gt 0) { exit 1 } else { exit 0 }
