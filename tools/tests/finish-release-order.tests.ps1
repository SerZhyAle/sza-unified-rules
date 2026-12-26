<#
    Fast sandbox suite for CANONR-0684 (TASK-FLOW 0.87 section 62):
    finishing a release before new epics on the shared <specsDir>/release-prep.json state.

    Cases:
      1. Finishing order under list mode (Invoke-PqDependencyArrange + Get-PqNextRank):
         release chain (AA0002 -> AA0001) -> defect (AA0003) -> owner (AA0004) -> rest (AA0005);
         unstarted new epics (AA0006 robot grade 75, AA0007 owner explicit epic) skipped as finishing-new-epic.
         After AA0002 closes, AA0001 moves to #1 ahead of defects/owner/rest.
      2. Finishing order under rank mode and local picker (Invoke-PqPicker -RankProjection).
      3. Another repository (beta, ordinary work) is unaffected: new epic BB0001 dispatched; release BB0002 stays last.
      4. 2026-11-25 order preserved in finishing mode: high-grade defect, active blocker epic, ordinary owner ticket,
         already-started epic (In Progress), and explicit -NamedTicket are all dispatched.
      5. Single lift command and no auto-start: nothing opens release-prep.json automatically; pq finish alpha opens it;
         pq finish -Json reports releaseChain and heldNewEpics; pq finish alpha -Lift clears it and overrides stale
         finishing-new-epic skip-cache entries.
      6. PQShell parity: PortfolioState.vb and MainForm.vb expose finishing chain count/summary and keep release-prep markers.

    Throwaway sandbox directory and SZA_PORTFOLIO_ROOT; touches no real repository or portfolio state.
    -KeepScratch leaves the sandbox for inspection.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$SourceRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$harness = Join-Path $SourceRoot 'tools/harness'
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
. (Join-Path $harness 'portfolio/lib/inbox.ps1')
. (Join-Path $harness 'portfolio/lib/queue-order.ps1')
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
function New-SandboxRepo([string]$Dir, [string]$Prefix, [object[]]$Tickets) {
    $profileJson = [ordered]@{
        version = '1'
        projectName = (Split-Path -Leaf $Dir)
        envPrefix = 'SZA'
        grammar = [ordered]@{
            ticketIdPattern = "^${Prefix}\d{4}$"
            specFilePattern = "^PLAN/(DONE/)?${Prefix}\d{4}_"
            specFileTemplate = 'PLAN/{0}_{1}.md'
        }
    } | ConvertTo-Json -Depth 5
    Write-Utf8 (Join-Path $Dir '.sza-profile.json') $profileJson
    $rows = foreach ($t in $Tickets) {
        $file = "PLAN/$($t.id)_$($t.slug).md"
        $hdr = [Collections.Generic.List[string]]::new()
        $hdr.Add("# $($t.id)_$($t.slug)")
        $hdr.Add('')
        $hdr.Add("**Status:** $($t.status)")
        if ($t.complexity) { $hdr.Add("**Complexity:** $($t.complexity)") }
        if ($t.specType) { $hdr.Add("**Type:** $($t.specType)") }
        if ($t.tier) { $hdr.Add("**Tier:** $($t.tier)") }
        if ($t.stage) { $hdr.Add("**Stage:** $($t.stage)") }
        if ($t.blocker) { $hdr.Add("`n## 10. Links`n`nBlocker: $($t.blocker)") }
        $hdr.Add('')
        $hdr.Add('## 0. Owner request')
        $hdr.Add('')
        $hdr.Add('Sandbox fixture.')
        Write-Utf8 (Join-Path $Dir $file) (($hdr -join "`n") + "`n")
        $row = [ordered]@{
            id = $t.id; name = $t.slug; status = $t.status; priority = $t.pri; file = $file
            created = '2026-12-26'; updated = '2026-12-26 00:00'
        }
        if ($t.source) { $row.source = $t.source }
        if ($t.kind) { $row.kind = $t.kind }
        if ($t.type) { $row.type = $t.type }
        if ($t.tags) { $row.tags = @($t.tags) }
        if ($t.statusNote) { $row.statusNote = $t.statusNote }
        ($row | ConvertTo-Json -Compress)
    }
    Write-Utf8 (Join-Path $Dir 'PLAN/spec-catalog.jsonl') (($rows -join "`n") + "`n")
    Write-Utf8 (Join-Path $Dir 'PLAN/RELEASE_QUEUE.md') "current-next-release: 1`n`n1`n"
    return $Dir
}
function Start-PqCliChild([string]$PortfolioRoot, [string]$Cwd, [string[]]$PqArgs) {
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($a in (@('-NoProfile', '-File', $pqCli) + $PqArgs)) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $Cwd
    $psi.Environment['SZA_PORTFOLIO_ROOT'] = $PortfolioRoot
    $psi.Environment['SZA_PROJECT_ROOT'] = $Cwd
    $p = [Diagnostics.Process]::Start($psi)
    [pscustomobject]@{ args = ($PqArgs -join ' '); process = $p; out = $p.StandardOutput.ReadToEndAsync(); err = $p.StandardError.ReadToEndAsync() }
}
function Wait-PqCliChild($Started) {
    if (-not $Started.process.WaitForExit(30000)) { try { $Started.process.Kill($true) } catch { }; throw "pq timed out: $($Started.args)" }
    $Started.process.WaitForExit()
    [pscustomobject]@{ code = $Started.process.ExitCode; out = [string]$Started.out.Result; err = [string]$Started.err.Result }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('finish-release-order-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolioRoot = Join-Path $scratch 'portfolio'
New-Item -ItemType Directory -Path $portfolioRoot -Force | Out-Null

$savedRoot = [Environment]::GetEnvironmentVariable('SZA_PROJECT_ROOT')
$savedPortfolio = [Environment]::GetEnvironmentVariable('SZA_PORTFOLIO_ROOT')
$savedPicker = [Environment]::GetEnvironmentVariable('SZA_PQ_PICKER')
$savedProfile = [Environment]::GetEnvironmentVariable('SZA_PROFILE_PATH')

try {
    [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $portfolioRoot)
    [Environment]::SetEnvironmentVariable('SZA_PROFILE_PATH', $null)

    # Repo alpha: mixed tickets for cases 1 & 2.
    $alphaTickets = @(
        [pscustomobject]@{ id = 'AA0001'; slug = 'release-v2';           status = 'BlockByOtherTask'; pri = 50; source = 'owner'; kind = 'owner';   type = 'release'; blocker = 'AA0002'; statusNote = 'Blocker: AA0002' }
        [pscustomobject]@{ id = 'AA0002'; slug = 'chain-prep-fix';       status = 'Draft';            pri = 40; source = 'robot'; kind = 'finding'; complexity = '30 - chain blocker' }
        [pscustomobject]@{ id = 'AA0003'; slug = 'bugfix-save-crash';    status = 'Draft';            pri = 50; source = 'robot'; kind = 'finding'; complexity = '25 - crash fix' }
        [pscustomobject]@{ id = 'AA0004'; slug = 'owner-preference';     status = 'Draft';            pri = 50; source = 'owner'; kind = 'owner';   complexity = '30 - owner request' }
        [pscustomobject]@{ id = 'AA0005'; slug = 'ordinary-refactor';    status = 'Draft';            pri = 80; source = 'robot'; kind = 'finding'; complexity = '25 - tidy' }
        [pscustomobject]@{ id = 'AA0006'; slug = 'robot-new-feature';    status = 'Draft';            pri = 90; source = 'robot'; kind = 'finding'; complexity = '75 - new feature epic' }
        [pscustomobject]@{ id = 'AA0007'; slug = 'owner-new-milestone';  status = 'Draft';            pri = 90; source = 'owner'; kind = 'owner';   type = 'epic'; complexity = '60 - explicit epic' }
    )
    $repoA = New-SandboxRepo (Join-Path $scratch 'repo-alpha') 'AA' $alphaTickets

    # Repo beta: ordinary work (never finishing).
    $betaTickets = @(
        [pscustomobject]@{ id = 'BB0001'; slug = 'big-new-feature'; status = 'Draft'; pri = 90; source = 'robot'; kind = 'finding'; complexity = '75 - new epic' }
        [pscustomobject]@{ id = 'BB0002'; slug = 'release-v1';      status = 'Draft'; pri = 80; source = 'owner'; kind = 'owner';   type = 'release'; complexity = '30 - release' }
    )
    $repoB = New-SandboxRepo (Join-Path $scratch 'repo-beta') 'BB' $betaTickets

    # Repo gamma: 2026-11-25 order preservation in finishing mode (case 4).
    $gammaTickets = @(
        [pscustomobject]@{ id = 'GG0001'; slug = 'bugfix-critical';   status = 'Draft';       pri = 50; source = 'robot'; kind = 'finding'; complexity = '60 - high grade defect' }
        [pscustomobject]@{ id = 'GG0002'; slug = 'blocked-consumer';  status = 'BlockByOtherTask'; pri = 50; source = 'robot'; kind = 'finding'; blocker = 'GG0003'; statusNote = 'Blocker: GG0003' }
        [pscustomobject]@{ id = 'GG0003'; slug = 'active-blocker';    status = 'Draft';       pri = 50; source = 'robot'; kind = 'finding'; complexity = '70 - blocks GG0002' }
        [pscustomobject]@{ id = 'GG0004'; slug = 'owner-plain-task';  status = 'Draft';       pri = 50; source = 'owner'; kind = 'owner';   complexity = '55 - owner task without epic marker' }
        [pscustomobject]@{ id = 'GG0005'; slug = 'started-epic';      status = 'In Progress'; pri = 50; source = 'robot'; kind = 'finding'; type = 'epic'; complexity = '75 - already started' }
        [pscustomobject]@{ id = 'GG0006'; slug = 'unstarted-epic';    status = 'Draft';       pri = 95; source = 'robot'; kind = 'finding'; complexity = '75 - held unstarted epic' }
    )
    $repoG = New-SandboxRepo (Join-Path $scratch 'repo-gamma') 'GG' $gammaTickets
    $null = Open-ReleasePrepState -SpecsDir (Join-Path $repoG 'PLAN') -Phase 'runs' -Note 'case 4'

    $registryList = [ordered]@{
        schemaVersion = '1.0'
        permissionMode = 'acceptEdits'
        maxWorkers = 2
        queueOrder = 'list'
        repos = @(
            [ordered]@{ key = 'alpha'; path = $repoA; enabled = $true; rank = 10 }
            [ordered]@{ key = 'beta';  path = $repoB; enabled = $true; rank = 20 }
        )
    }
    $registryRank = [ordered]@{
        schemaVersion = '1.0'
        permissionMode = 'acceptEdits'
        maxWorkers = 2
        queueOrder = 'rank'
        repos = @(
            [ordered]@{ key = 'alpha'; path = $repoA; enabled = $true; rank = 10 }
            [ordered]@{ key = 'beta';  path = $repoB; enabled = $true; rank = 20 }
        )
    }
    $qp = Join-Path $portfolioRoot 'PORTFOLIO_QUEUE.md'
    $initialQueue = "1`nalpha:AA0006_robot-new-feature`nalpha:AA0005_ordinary-refactor`nalpha:AA0004_owner-preference`nalpha:AA0003_bugfix-save-crash`nalpha:AA0007_owner-new-milestone`nalpha:AA0001_release-v2`nalpha:AA0002_chain-prep-fix`nbeta:BB0002_release-v1`nbeta:BB0001_big-new-feature`n"
    Write-Utf8 $qp $initialQueue
    Write-Utf8 (Join-Path $portfolioRoot 'repos.json') (($registryList | ConvertTo-Json -Depth 6) + "`n")
    $regListObj = (Read-PqRegistry).registry
    $regRankObj = (ConvertFrom-Json -InputObject ($registryRank | ConvertTo-Json -Depth 6))

    # Independent sandbox copies for Case 5 so all three pq.ps1 CLI calls run in parallel during Cases 1-4.
    $repoOpen = New-SandboxRepo (Join-Path $scratch 'repo-open') 'AA' $alphaTickets
    $repoList = New-SandboxRepo (Join-Path $scratch 'repo-list') 'AA' $alphaTickets
    $repoLift = New-SandboxRepo (Join-Path $scratch 'repo-lift') 'AA' $alphaTickets
    $null = Open-ReleasePrepState -SpecsDir (Join-Path $repoList 'PLAN') -Phase 'runs' -Note 'list test'
    $null = Open-ReleasePrepState -SpecsDir (Join-Path $repoLift 'PLAN') -Phase 'runs' -Note 'lift test'
    Write-Utf8 (Join-Path $repoLift 'temp/spec-next-skip-cache.json') '{"AA0006":{"reason":"finishing-new-epic","at":"2026-12-26"}}'
    $pRootOpen = Join-Path $scratch 'portfolio-open'
    $pRootList = Join-Path $scratch 'portfolio-list'
    $pRootLift = Join-Path $scratch 'portfolio-lift'
    foreach ($pair in @(@($pRootOpen, $repoOpen), @($pRootList, $repoList), @($pRootLift, $repoLift))) {
        $pr, $rr = $pair
        $regCase = [ordered]@{
            schemaVersion = '1.0'
            permissionMode = 'acceptEdits'
            maxWorkers = 2
            queueOrder = 'list'
            repos = @([ordered]@{ key = 'alpha'; path = $rr; enabled = $true; rank = 10 })
        }
        Write-Utf8 (Join-Path $pr 'repos.json') (($regCase | ConvertTo-Json -Depth 6) + "`n")
        Write-Utf8 (Join-Path $pr 'PORTFOLIO_QUEUE.md') "1`nalpha:AA0006_robot-new-feature`nalpha:AA0001_release-v2`nalpha:AA0002_chain-prep-fix`n"
    }
    $pOpen = Start-PqCliChild $pRootOpen $repoOpen @('finish', 'alpha', '-Note', 'owner go', '-Json')
    $pList = Start-PqCliChild $pRootList $repoList @('finish', '-Json')
    $pLift = Start-PqCliChild $pRootLift $repoLift @('finish', 'alpha', '-Lift', '-Json')

    Test-Case '1. list mode orders finishing alpha as chain -> defect -> owner -> rest and holds new epics' {
        # No auto-start: alpha has no release-prep.json yet.
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $repoA 'PLAN/release-prep.json'))) 'release-prep.json must not exist before explicit open'
        $null = Open-ReleasePrepState -SpecsDir (Join-Path $repoA 'PLAN') -Phase 'runs' -Note 'owner go'
        $arr = Invoke-PqDependencyArrange -Path $qp -Registry $regListObj
        Assert-That $arr.ok "arrange failed: $($arr.message)"
        $q = Read-PqQueueFile -Path $qp
        $alphaOrder = @($q.rows | Where-Object { $_.repo -ceq 'alpha' } | ForEach-Object { $_.id })
        Assert-That (($alphaOrder[0..3] -join ',') -ceq 'AA0002,AA0003,AA0004,AA0005') "expected alpha head AA0002,AA0003,AA0004,AA0005, got $($alphaOrder -join ',')"

        $rank1 = Get-PqNextRank -Registry $regListObj -HarnessRoot $harness -Slots 1 -StopAfter 4 -CheckXrepo
        $cIds = @($rank1.candidates | Where-Object { $_.repo -ceq 'alpha' } | ForEach-Object { $_.id })
        Assert-That (($cIds -join ',') -ceq 'AA0002,AA0003,AA0004,AA0005') "expected alpha candidates AA0002,AA0003,AA0004,AA0005, got $($cIds -join ',')"
        Assert-That ($cIds -cnotcontains 'AA0006' -and $cIds -cnotcontains 'AA0007') 'new epics must not be dispatched in finishing mode'

        # Close AA0002 -> AA0001 (release) becomes #1 ahead of defect/owner/rest.
        $ledgerPath = Join-Path $repoA 'PLAN/spec-catalog.jsonl'
        $updated = [IO.File]::ReadAllText($ledgerPath).Replace('"id":"AA0002","name":"chain-prep-fix","status":"Draft"', '"id":"AA0002","name":"chain-prep-fix","status":"Implemented"')
        Write-Utf8 $ledgerPath $updated
        $null = Invoke-PqDependencyArrange -Path $qp -Registry $regListObj
        $rank2 = Get-PqNextRank -Registry $regListObj -HarnessRoot $harness -Slots 1 -StopAfter 2 -CheckXrepo
        Assert-That ($rank2.candidates[0].repo -ceq 'alpha' -and $rank2.candidates[0].id -ceq 'AA0001') "expected AA0001 first after AA0002 closes, got $($rank2.candidates[0].repo):$($rank2.candidates[0].id)"

        # Restore AA0002 for subsequent tests.
        Write-Utf8 $ledgerPath $updated.Replace('"id":"AA0002","name":"chain-prep-fix","status":"Implemented"', '"id":"AA0002","name":"chain-prep-fix","status":"Draft"')
    }

    Test-Case '2. rank mode and local picker preserve finishing order and skip new epics' {
        Write-Utf8 $qp $initialQueue
        $null = Open-ReleasePrepState -SpecsDir (Join-Path $repoA 'PLAN') -Phase 'runs'
        $rank = Get-PqNextRank -Registry $regRankObj -HarnessRoot $harness -Slots 1 -StopAfter 4 -CheckXrepo
        $cIds = @($rank.candidates | Where-Object { $_.repo -ceq 'alpha' } | ForEach-Object { $_.id })
        Assert-That (($cIds -join ',') -ceq 'AA0002,AA0003,AA0004,AA0005') "rank mode expected AA0002,AA0003,AA0004,AA0005, got $($cIds -join ',')"

        $pk = Invoke-PqPicker -RepoPath $repoA -RankProjection
        Assert-That ($pk.ok -and $pk.payload.selected.id -ceq 'AA0002') "local picker expected AA0002, got $($pk.payload.selected.id)"
        $sk6 = @($pk.payload.auto_skipped | Where-Object { $_.id -ceq 'AA0006' })
        $sk7 = @($pk.payload.auto_skipped | Where-Object { $_.id -ceq 'AA0007' })
        Assert-That ($sk6.Count -eq 1 -and $sk6[0].reason -ceq 'finishing-new-epic') 'AA0006 must be skipped as finishing-new-epic'
        Assert-That ($sk7.Count -eq 1 -and $sk7[0].reason -ceq 'finishing-new-epic') 'AA0007 must be skipped as finishing-new-epic'
    }

    Test-Case '3. another repository (beta) is unaffected by finishing mode in alpha' {
        $null = Invoke-PqDependencyArrange -Path $qp -Registry $regListObj
        $q = Read-PqQueueFile -Path $qp
        $betaOrder = @($q.rows | Where-Object { $_.repo -ceq 'beta' } | ForEach-Object { $_.id })
        Assert-That (($betaOrder -join ',') -ceq 'BB0001,BB0002') "beta must keep BB0001 before release BB0002, got $($betaOrder -join ',')"

        $pkB = Invoke-PqPicker -RepoPath $repoB -RankProjection
        Assert-That ($pkB.ok -and $pkB.payload.selected.id -ceq 'BB0001') "beta new epic BB0001 must remain dispatchable, got $($pkB.payload.selected.id)"
    }

    Test-Case '4. 2026-11-25 order preserved: defects, blockers, ordinary owner tickets, started epics and named tickets run' {
        $pkG = Invoke-PqPicker -RepoPath $repoG -RankProjection
        Assert-That $pkG.ok "gamma picker failed: $($pkG.message)"
        $skipped = @($pkG.payload.auto_skipped | ForEach-Object { "$($_.id):$($_.reason)" })
        Assert-That ($skipped -ccontains 'GG0006:finishing-new-epic') "unstarted non-owner epic GG0006 must be skipped, got $($skipped -join ',')"
        foreach ($keep in @('GG0001', 'GG0003', 'GG0004', 'GG0005')) {
            $hit = @($pkG.payload.auto_skipped | Where-Object { $_.id -ceq $keep -and $_.reason -ceq 'finishing-new-epic' })
            Assert-That ($hit.Count -eq 0) "$keep must never be held by finishing-new-epic"
        }

        $named = Get-PqNextRank -Registry $regRankObj -HarnessRoot $harness -NamedTicket 'alpha:AA0006' -Slots 1 -StopAfter 1
        Assert-That ($named.named.offered -and $named.candidates[0].id -ceq 'AA0006') "named epic alpha:AA0006 must bypass finishing-new-epic (why=$($named.named.why))"
    }

    Test-Case '5. pq finish opens, reports and lifts finishing mode in one command' {
        $openRes = Wait-PqCliChild $pOpen
        Assert-That ($openRes.code -eq 0) "pq finish alpha failed: $($openRes.err)$($openRes.out)"
        $openObj = $openRes.out | ConvertFrom-Json
        Assert-That ($openObj.open -and $openObj.action -ceq 'open' -and @($openObj.releaseChain).Count -eq 2 -and @($openObj.heldNewEpics).Count -eq 2) "unexpected open output: $($openRes.out)"

        $listRes = Wait-PqCliChild $pList
        Assert-That ($listRes.code -eq 0) "pq finish -Json failed: $($listRes.err)$($listRes.out)"
        $listArr = @($listRes.out | ConvertFrom-Json)
        Assert-That ($listArr.Count -eq 1 -and $listArr[0].repo -ceq 'alpha' -and $listArr[0].remainingPasses -eq 2) "unexpected list output: $($listRes.out)"

        $liftRes = Wait-PqCliChild $pLift
        Assert-That ($liftRes.code -eq 0) "pq finish alpha -Lift failed: $($liftRes.err)$($liftRes.out)"
        $liftObj = $liftRes.out | ConvertFrom-Json
        Assert-That (-not $liftObj.open -and $liftObj.action -ceq 'lift') "unexpected lift output: $($liftRes.out)"

        $pkAfter = Invoke-PqPicker -RepoPath $repoLift -RankProjection
        Assert-That ($pkAfter.ok -and $pkAfter.payload.skip_cache_overridden_ids -ccontains 'AA0006') 'stale finishing-new-epic skip-cache must be overridden'
        $stillHeld = @($pkAfter.payload.auto_skipped | Where-Object { $_.reason -ceq 'finishing-new-epic' })
        Assert-That ($stillHeld.Count -eq 0) 'lifting finishing mode must release all new epics'
    }

    Test-Case '6. PQShell exposes finishing chain summary and preserves release-prep markers' {
        $psVb = [IO.File]::ReadAllText((Join-Path $harness 'portfolio/gui/src/PortfolioState.vb'))
        $mfVb = [IO.File]::ReadAllText((Join-Path $harness 'portfolio/gui/src/MainForm.vb'))
        Assert-That ($psVb.Contains('Public Property FinishingChainCount As Integer = 0') -and
                     $psVb.Contains('Public Property FinishingChainSummary As String = ""') -and
                     $psVb.Contains('Function GetFinishingChainSummary(') -and
                     $psVb.Contains('Public Property ReleasePrepOpen As Boolean = False') -and
                     $psVb.Contains('Function GetReleasePrepState(')) 'PortfolioState.vb missing finishing or release-prep members'
        Assert-That ($mfVb.Contains('finishing, prep: {r.ReleasePrepPhase}') -and
                     $mfVb.Contains('Release preparation open - finishing release')) 'MainForm.vb missing finishing display strings'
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
