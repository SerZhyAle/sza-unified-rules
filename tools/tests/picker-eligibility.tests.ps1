<#
    Fast tests for the eligible set of the ranking (tools/harness/spec_catalog/spec-next-preflight.ps1; TASK-FLOW 0.42 rule 18,
    canon ticket CANONR-0175): the ranking offers the queued statuses and no others, in every run mode.
     1. A project holding one ticket in each of twelve statuses: the ranked list is exactly the seven queued statuses
        (Draft, Approved, Tactical, In Progress, Partial, Broken, BlockByOtherTask) and the eligible count is 7 of 12,
        with SZA_PQ_PICKER unset - the run mode of /spec-next and of a repository's own runner.
     2. The same project with SZA_PQ_PICKER=1 - the dispatcher's picker - gives the same ranked list.
     3. A project whose only tickets are Implemented, Verified and BlockNeedUserTest: nothing is selected, the eligible
        count is 0 and a reason is given, so a runner finds nothing to do instead of an idle audit pass.
     4. An explicit id is not ranking: spec-preamble.ps1 -Id of an Implemented ticket resolves it and claims its lease.
     5. The script no longer adds a status to the eligible set from the environment.
     6. A local Implemented or Archived blocker releases its dependents, old accept lines and at: fields being inert;
        an Implemented blocker with an unfinished tactical plan still holds (TASK-FLOW 0.54).
     7. The qualified resolver releases on Implemented with no line in the waiting spec and holds on an unfinished one.
     8. A 'Not before: YYYY-MM-DD' line holds a ticket until that day; a past day or today releases it.
    Throwaway projects built by hand and four child processes started together; no real repository, registry, queue file
    or lease is touched, and no environment variable of this process is changed. -KeepScratch leaves the folder. #>
[CmdletBinding()]
param([switch]$KeepScratch)
$ErrorActionPreference = 'Stop'
$SourceRoot = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent)
$harness = Join-Path $SourceRoot 'tools/harness'
$preflight = Join-Path $harness 'spec_catalog/spec-next-preflight.ps1'
$preamble = Join-Path $harness 'spec_catalog/spec-preamble.ps1'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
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
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}
# One project: .sza-profile.json, the ledger and one spec file per ticket. $Tickets is a list of id/status pairs.
function New-Project([string]$Name, [object[]]$Tickets) {
    $root = Join-Path $scratch $Name
    Write-Utf8 (Join-Path $root '.sza-profile.json') '{}'
    $rows = foreach ($t in $Tickets) {
        $slug = ([string]$t.status).ToLowerInvariant() -replace '[^a-z]+', '-'
        $file = "PLAN/$($t.id)_$slug.md"
        Write-Utf8 (Join-Path $root $file) "# $($t.id)_$slug`n`n**Status:** $($t.status)`n"
        ([ordered]@{ id = $t.id; name = $slug; status = $t.status; priority = 50; file = $file; created = '2026-11-24'; updated = '2026-11-24 00:00' } | ConvertTo-Json -Compress)
    }
    Write-Utf8 (Join-Path $root 'PLAN/spec-catalog.jsonl') (($rows -join "`n") + "`n")
    return $root
}
# Start a child without waiting; the picker variable is set or removed on the child only.
function Start-Tool([string]$Project, [string]$Script, [string[]]$ToolArgs, [string]$Picker = '', [string]$PortfolioRoot = '') {
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($a in (@('-NoProfile', '-File', $Script) + $ToolArgs)) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $Project
    $psi.Environment['SZA_PROJECT_ROOT'] = $Project
    if ($Picker) { $psi.Environment['SZA_PQ_PICKER'] = $Picker } else { [void]$psi.Environment.Remove('SZA_PQ_PICKER') }
    if ($PortfolioRoot) { $psi.Environment['SZA_PORTFOLIO_ROOT'] = $PortfolioRoot } else { [void]$psi.Environment.Remove('SZA_PORTFOLIO_ROOT') }
    $proc = [Diagnostics.Process]::Start($psi)
    [pscustomobject]@{ process = $proc; out = $proc.StandardOutput.ReadToEndAsync(); err = $proc.StandardError.ReadToEndAsync() }
}
function Wait-Tool($Started) {
    if (-not $Started.process.WaitForExit(60000)) { try { $Started.process.Kill($true) } catch { }; throw 'a child did not finish in 60 s' }
    $Started.process.WaitForExit()
    [pscustomobject]@{ code = $Started.process.ExitCode; out = [string]$Started.out.Result; err = [string]$Started.err.Result }
}
function Read-Payload($Result) {
    Assert-That ($Result.code -eq 0) "spec-next-preflight exited $($Result.code): $($Result.err)$($Result.out)"
    $line = @($Result.out -split "`r?`n" | Where-Object { $_.Trim().StartsWith('{') } | Select-Object -Last 1)
    Assert-That ($line.Count -eq 1) "no JSON payload: $($Result.out)"
    return ($line[0] | ConvertFrom-Json)
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('picker-eligibility-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch -Force | Out-Null
try {
    $queued = [ordered]@{ S0001 = 'Draft'; S0002 = 'Approved'; S0003 = 'Tactical'; S0004 = 'In Progress'; S0005 = 'Partial'; S0006 = 'Broken'; S0007 = 'BlockByOtherTask' }
    $other = [ordered]@{ S0008 = 'Implemented'; S0009 = 'Verified'; S0010 = 'BlockNeedUserTest'; S0011 = 'BlockQuestions'; S0012 = 'BlockExternal' }
    $all = @(); foreach ($d in @($queued, $other)) { foreach ($k in $d.Keys) { $all += [pscustomobject]@{ id = $k; status = $d[$k] } } }
    $mixed = New-Project 'mixed' $all
    $finished = New-Project 'finished' @(
        [pscustomobject]@{ id = 'S0001'; status = 'Implemented' }, [pscustomobject]@{ id = 'S0002'; status = 'Verified' },
        [pscustomobject]@{ id = 'S0003'; status = 'BlockNeedUserTest' })
    $named = New-Project 'named' @([pscustomobject]@{ id = 'S0001'; status = 'Implemented' })
    $dependencies = New-Project 'dependencies' @(
        [pscustomobject]@{ id = 'S0001'; status = 'Implemented' },
        [pscustomobject]@{ id = 'S0002'; status = 'BlockByOtherTask' },
        [pscustomobject]@{ id = 'S0003'; status = 'BlockByOtherTask' },
        [pscustomobject]@{ id = 'S0004'; status = 'BlockByOtherTask' },
        [pscustomobject]@{ id = 'S0005'; status = 'BlockByOtherTask' },
        [pscustomobject]@{ id = 'S0006'; status = 'Archived' },
        [pscustomobject]@{ id = 'S0007'; status = 'BlockByOtherTask' },
        [pscustomobject]@{ id = 'S0008'; status = 'Implemented' },
        [pscustomobject]@{ id = 'S0009'; status = 'BlockByOtherTask' })
    Write-Utf8 (Join-Path $dependencies 'PLAN/S0008_implemented/INDEX.md') "**Phases:** 1 / 2 done`n"
    Add-Content (Join-Path $dependencies 'PLAN/S0009_blockbyothertask.md') '**Depends on:** S0008'
    $links = @'

## Blocked tickets
- Blocks: S0002 | was: Draft | since: 2026-11-24 | at: Implemented
- Blocks: S0004 | was: Draft | since: 2026-11-24
- Blocks: S0005 | was: Draft | since: 2026-11-24 | at: Verified
'@
    Add-Content (Join-Path $dependencies 'PLAN/S0001_implemented.md') $links
    Add-Content (Join-Path $dependencies 'PLAN/S0006_archived.md') "`n## Blocked tickets`n- Blocks: S0007 | since: 2026-11-24 | at: Archived"
    foreach ($id in 'S0002', 'S0003', 'S0004', 'S0005', 'S0007') {
        $blocker = if ($id -eq 'S0007') { 'S0006' } else { 'S0001' }
        $path = Join-Path $dependencies "PLAN/${id}_blockbyothertask.md"
        Add-Content $path "**Depends on:** $blocker"
        if ($id -ne 'S0003') { Add-Content $path "**Accepts Implemented:** other:S0010, $blocker" }
    }

    $dated = New-Project 'dated' @(
        [pscustomobject]@{ id = 'S0001'; status = 'Draft' }, [pscustomobject]@{ id = 'S0002'; status = 'Draft' },
        [pscustomobject]@{ id = 'S0003'; status = 'Draft' })
    $days = @{ S0001 = '2099-01-01'; S0002 = '2020-01-01'; S0003 = (Get-Date -Format 'yyyy-MM-dd') }
    foreach ($id in $days.Keys) { Add-Content (Join-Path $dated "PLAN/${id}_draft.md") "**Not before:** $($days[$id])" }

    # CANONR-1389: registered project with an active red night-check fix ticket (lower priority and later in queues).
    $nightRepo = Join-Path $scratch 'night-repo'
    Write-Utf8 (Join-Path $nightRepo '.sza-profile.json') '{}'
    $nightRows = @(
        ([ordered]@{ id = 'S0001'; name = 'high-prio'; status = 'Draft'; priority = 95; file = 'PLAN/S0001_high-prio.md'; created = '2026-12-28'; updated = '2026-12-28 10:00' } | ConvertTo-Json -Compress)
        ([ordered]@{ id = 'S0002'; name = 'mid-prio'; status = 'Draft'; priority = 80; file = 'PLAN/S0002_mid-prio.md'; created = '2026-12-28'; updated = '2026-12-28 09:00' } | ConvertTo-Json -Compress)
        ([ordered]@{ id = 'S0003'; name = 'night-fix'; status = 'Broken'; priority = 40; file = 'PLAN/S0003_night-fix.md'; created = '2026-12-28'; updated = '2026-12-28 08:00' } | ConvertTo-Json -Compress)
    )
    Write-Utf8 (Join-Path $nightRepo 'PLAN/S0001_high-prio.md') "# S0001_high-prio`n`n**Status:** Draft`n"
    Write-Utf8 (Join-Path $nightRepo 'PLAN/S0002_mid-prio.md') "# S0002_mid-prio`n`n**Status:** Draft`n"
    Write-Utf8 (Join-Path $nightRepo 'PLAN/S0003_night-fix.md') "# S0003_night-fix`n`n**Status:** Broken`n"
    Write-Utf8 (Join-Path $nightRepo 'PLAN/spec-catalog.jsonl') (($nightRows -join "`n") + "`n")
    Write-Utf8 (Join-Path $nightRepo 'PLAN/RELEASE_QUEUE.md') "current-next-release: 1`n`n1`nS0001_high-prio  26-12-28 10:00  Draft`nS0002_mid-prio  26-12-28 09:00  Draft`n2`nS0003_night-fix  26-12-28 08:00  Broken`n"
    $nightPqRoot = Join-Path $scratch 'night-pq'
    Write-Utf8 (Join-Path $nightPqRoot 'repos.json') (ConvertTo-Json -Depth 5 -InputObject @{ repos = @(@{ key = 'night-app'; path = $nightRepo }) })
    Write-Utf8 (Join-Path $nightPqRoot 'PORTFOLIO_QUEUE.md') "1`nnight-app:S0001_high-prio`nnight-app:S0002_mid-prio`nnight-app:S0003_night-fix`n"
    Write-Utf8 (Join-Path $nightPqRoot 'nightly.json') (ConvertTo-Json -Depth 5 -InputObject @{
        version = 1; rows = @{ 'night-app' = @{ state = 'red'; at = '2026-12-28T01:00:00Z'; redSince = '2026-12-28T01:00:00Z'; ticket = 'S0003' } }
    })

    # One wave keeps the suite inside the five-second line.
    $wave = [ordered]@{
        attended     = Start-Tool $mixed $preflight @('-NoDrift', '-Format', 'json')
        picker       = Start-Tool $mixed $preflight @('-NoDrift', '-Format', 'json') '1'
        finished     = Start-Tool $finished $preflight @('-NoDrift', '-Format', 'json')
        named        = Start-Tool $named $preamble @('-Id', 'S0001', '-Reason', 'picker-eligibility')
        dated        = Start-Tool $dated $preflight @('-NoDrift', '-Format', 'json') '1'
        dependencies = Start-Tool $dependencies $preflight @('-NoDrift', '-Format', 'json') '1'
        nightAttend  = Start-Tool $nightRepo $preflight @('-NoDrift', '-Format', 'json') '' $nightPqRoot
        nightPicker  = Start-Tool $nightRepo $preflight @('-NoDrift', '-Format', 'json') '1' $nightPqRoot
    }
    $got = [ordered]@{}
    foreach ($k in $wave.Keys) { $got[$k] = Wait-Tool $wave[$k] }

    $expected = ($queued.Keys | Sort-Object) -join ','
    Test-Case 'unset SZA_PQ_PICKER: the ranked list is the seven queued statuses, and no finished or blocked one' {
        $p = Read-Payload $got.attended
        Assert-That ((@($p.ranked | ForEach-Object { $_.id } | Sort-Object) -join ',') -ceq $expected) "ranked is '$(@($p.ranked | ForEach-Object { $_.id }) -join ',')', not $expected"
        Assert-That ($p.eligible_count -eq 7 -and $p.total -eq 12) "eligible_count $($p.eligible_count) of total $($p.total), not 7 of 12"
        Assert-That (@($p.ranked | Where-Object { $_.status -ceq 'Implemented' }).Count -eq 0) 'an Implemented ticket was ranked'
    }
    Test-Case 'SZA_PQ_PICKER=1: the dispatcher''s picker ranks the same seven' {
        $p = Read-Payload $got.picker
        Assert-That ((@($p.ranked | ForEach-Object { $_.id } | Sort-Object) -join ',') -ceq $expected) "ranked is '$(@($p.ranked | ForEach-Object { $_.id }) -join ',')', not $expected"
        Assert-That ($p.eligible_count -eq 7) "eligible_count is $($p.eligible_count), not 7"
    }
    Test-Case 'a project with only Implemented, Verified and BlockNeedUserTest tickets selects nothing' {
        $p = Read-Payload $got.finished
        Assert-That ($null -eq $p.selected) "selected is '$($p.selected.id)', not null"
        Assert-That ($p.eligible_count -eq 0 -and $p.total -eq 3) "eligible_count $($p.eligible_count) of total $($p.total), not 0 of 3"
        Assert-That (-not [string]::IsNullOrWhiteSpace([string]$p.selected_none_reason)) 'no reason is given for selecting nothing'
    }
    Test-Case 'an explicit id is not ranking: spec-preamble of an Implemented ticket resolves it and claims the lease' {
        $r = $got.named
        Assert-That ($r.code -eq 0) "spec-preamble exited $($r.code): $($r.err)$($r.out)"
        Assert-That ($r.out -match '(?m)^\s*status:\s+Implemented\b') "the status line is missing: $($r.out)"
        Assert-That ($r.out -match 'claimed S0001') "the lease was not claimed: $($r.out)"
    }
    Test-Case 'the script adds no status to the eligible set from the environment' {
        $src = Get-Content -LiteralPath $preflight -Raw
        Assert-That ($src -notmatch '\$eligibleStatuses\s*\+=') 'the script appends to the eligible set'
        Assert-That ($src -notmatch '(?s)if \(\$env:SZA_PQ_PICKER[^{]*\{[^}]*\$eligibleStatuses') 'the picker variable still feeds the eligible set'
    }
    Test-Case 'a local Implemented blocker releases every dependent; only an unfinished plan holds' {
        $p = Read-Payload $got.dependencies
        Assert-That $p.scan_complete 'every candidate must have a verdict'
        $held = @($p.auto_skipped | Where-Object reason -eq 'blocker-not-verified' | ForEach-Object { $_.id } | Sort-Object)
        Assert-That (($held -join ',') -ceq 'S0009') "expected only the unfinished plan to hold; held $($held -join ',')"
        Assert-That ($p.selected.id -ceq 'S0002') "expected to select the first released dependent; selected $($p.selected.id)"
    }
    Test-Case 'a Not before day in the future holds the ticket; a past day or today does not' {
        $p = Read-Payload $got.dated
        $held = @($p.auto_skipped | Where-Object reason -eq 'not-before' | ForEach-Object { $_.id })
        Assert-That (($held -join ',') -ceq 'S0001') "expected only S0001 to be held; held '$($held -join ',')'"
        Assert-That ($p.selected.id -ceq 'S0002') "expected S0002; selected $($p.selected.id)"
    }
    Test-Case 'in-process rank matches the child verdict and observes the next repository and ledger edit' {
        . (Join-Path $harness 'portfolio/lib/picker.ps1')
        $originalRoot = [Environment]::GetEnvironmentVariable('SZA_PROJECT_ROOT')
        $originalProfile = [Environment]::GetEnvironmentVariable('SZA_PROFILE_PATH')
        $originalAgent = [Environment]::GetEnvironmentVariable('SZA_AGENT_ID')
        $originalLocation = (Get-Location).Path
        $ledger = Join-Path $finished 'PLAN/spec-catalog.jsonl'
        $originalLedger = [IO.File]::ReadAllText($ledger)
        try {
            [Environment]::SetEnvironmentVariable('SZA_PROJECT_ROOT', $finished)
            [Environment]::SetEnvironmentVariable('SZA_PROFILE_PATH', (Join-Path $scratch 'missing-profile.json'))
            [Environment]::SetEnvironmentVariable('SZA_AGENT_ID', 'picker-caller')
            $child = Read-Payload $got.picker
            $rank = Invoke-PqPicker -RepoPath $mixed -RankProjection
            Assert-That $rank.ok "in-process picker failed: $($rank.message)"
            foreach ($key in 'ranked', 'auto_skipped', 'malformed', 'scan_complete', 'claimed') {
                Assert-That ((ConvertTo-Json -InputObject $rank.payload.$key -Depth 8 -Compress) -ceq
                    (ConvertTo-Json -InputObject $child.$key -Depth 8 -Compress)) "the $key projection differs from the child"
            }
            Assert-That ($rank.payload.selected.id -ceq $child.selected.id) 'the selected ticket differs from the child'
            $head = Get-PqPickerHead -RepoPath $mixed -RankProjection -Exclude @('S0001') -ForceId S0002
            Assert-That ($head.head.id -ceq 'S0002') 'the named head or exclusion was lost'
            $other = Invoke-PqPicker -RepoPath $finished -RankProjection
            Assert-That ($other.ok -and $other.payload.eligible_count -eq 0) 'profile or catalog state leaked between repositories'
            $custom = Join-Path $scratch 'custom-grammar'
            Write-Utf8 (Join-Path $custom '.sza-profile.json') '{"version":"1","grammar":{"ticketIdPattern":"^CUST-\\d{4}$"}}'
            Write-Utf8 (Join-Path $custom 'PLAN/CUST-0001_custom.md') "# CUST-0001_custom`n`n**Status:** Draft`n"
            Write-Utf8 (Join-Path $custom 'PLAN/spec-catalog.jsonl') (([ordered]@{ id = 'CUST-0001'; name = 'custom'; status = 'Draft'; priority = 50; file = 'PLAN/CUST-0001_custom.md'; created = '2026-11-24'; updated = '2026-11-24 00:00' } | ConvertTo-Json -Compress) + "`n")
            $customRank = Invoke-PqPicker -RepoPath $custom -RankProjection
            Assert-That ($customRank.ok -and $customRank.payload.selected.id -ceq 'CUST-0001' -and @($customRank.payload.malformed).Count -eq 0) 'profile grammar leaked across cached module calls'
            $changed = $originalLedger.Replace('"status":"Implemented"', '"status":"Draft"')
            Write-Utf8 $ledger $changed
            $fresh = Invoke-PqPicker -RepoPath $finished -RankProjection
            Assert-That ($fresh.ok -and $fresh.payload.selected.id -ceq 'S0001') 'a new rank missed the ledger write'
            $leaseFile = Join-Path $finished 'temp/SPEC-TICKET.LEASES/S0001.json'
            $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
            $foreignLease = @{ id = 'S0001'; sessionId = [guid]::NewGuid().ToString(); host = $env:COMPUTERNAME
                pid = $PID; reason = 'test fixture'; claimedAt = $now; lastSeenAt = $now; transcriptPath = '' }
            Write-Utf8 $leaseFile (ConvertTo-Json -InputObject $foreignLease -Compress)
            $leased = Invoke-PqPicker -RepoPath $finished -RankProjection
            Assert-That ($leased.ok -and $null -eq $leased.payload.selected -and $leased.payload.leased_ids[0].id -ceq 'S0001') 'a new foreign lease did not exclude the ticket'
            [IO.File]::Delete($leaseFile)
            $released = Invoke-PqPicker -RepoPath $finished -RankProjection
            Assert-That ($released.ok -and $released.payload.selected.id -ceq 'S0001') 'a removed lease held the ticket on the next rank'
            Assert-That ((Get-Location).Path -ceq $originalLocation -and $env:SZA_PROJECT_ROOT -ceq $finished -and
                $env:SZA_PROFILE_PATH -like '*missing-profile.json' -and $env:SZA_AGENT_ID -ceq 'picker-caller') 'picker context leaked to the caller'
        }
        finally {
            [Environment]::SetEnvironmentVariable('SZA_PROJECT_ROOT', $originalRoot)
            [Environment]::SetEnvironmentVariable('SZA_PROFILE_PATH', $originalProfile)
            [Environment]::SetEnvironmentVariable('SZA_AGENT_ID', $originalAgent)
            Write-Utf8 $ledger $originalLedger
        }
    }
    Test-Case 'status waiting projection counts all five waiting states and accepts escaped status text' {
        . (Join-Path $harness 'portfolio/lib/inbox.ps1')
        $ledgerPath = Join-Path $mixed 'PLAN/spec-catalog.jsonl'
        $original = [IO.File]::ReadAllText($ledgerPath)
        try {
            Write-Utf8 $ledgerPath ($original.Replace('"status":"BlockQuestions"', '"status":"Block\u0051uestions"'))
            $reg = @{ repos = @(@{ key = 'mixed'; path = $mixed }) }
            $full = Get-PqInboxCounts -Rows (Get-PqInboxRows $reg).rows
            $fast = Get-PqInboxCounts -Rows (Get-PqInboxRows $reg -WaitingOnly).rows
            Assert-That (($fast.Keys -join ',') -ceq 'questions,tests,outside,chain,unbuilt,approvals') "unexpected waiting keys: $($fast.Keys -join ',')"
            Assert-That (($fast.Values -join ',') -ceq '1,1,1,1,1,0') "unexpected waiting counts: $($fast.Values -join ',')"
            Assert-That (($fast.Values -join ',') -ceq ($full.Values -join ',')) 'filtered and unfiltered waiting counts differ'
        }
        finally { Write-Utf8 $ledgerPath $original }
    }
    Test-Case 'CANONR-1389: local picker selects red-night fix first, respects holds, and fails soft when nightly.json is missing/invalid or project unregistered' {
        $pa = Read-Payload $got.nightAttend
        $pp = Read-Payload $got.nightPicker
        Assert-That ($pa.selected.id -ceq 'S0003') "attended night pick selected '$($pa.selected.id)', expected S0003"
        Assert-That ($pp.selected.id -ceq 'S0003') "picker-mode night pick selected '$($pp.selected.id)', expected S0003"
        Assert-That ((@($pa.ranked | ForEach-Object { $_.id }) -join ',') -ceq 'S0003,S0001,S0002') "attended ranked: $(@($pa.ranked | ForEach-Object { $_.id }) -join ',')"
        Assert-That ((@($pp.ranked | ForEach-Object { $_.id }) -join ',') -ceq 'S0003,S0001,S0002') "picker ranked: $(@($pp.ranked | ForEach-Object { $_.id }) -join ',')"

        . (Join-Path $harness 'portfolio/lib/picker.ps1')
        $origPq = [Environment]::GetEnvironmentVariable('SZA_PORTFOLIO_ROOT')
        $nightlyPath = Join-Path $nightPqRoot 'nightly.json'
        $origNightly = [IO.File]::ReadAllText($nightlyPath)
        $fixSpecPath = Join-Path $nightRepo 'PLAN/S0003_night-fix.md'
        $origFixSpec = [IO.File]::ReadAllText($fixSpecPath)
        $leaseFile = Join-Path $nightRepo 'temp/SPEC-TICKET.LEASES/S0003.json'
        try {
            [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $nightPqRoot)
            # In-process rank projection selects red-night fix first (also during started run with active redSince).
            $rRed = Invoke-PqPicker -RepoPath $nightRepo -RankProjection
            Assert-That ($rRed.ok -and $rRed.payload.selected.id -ceq 'S0003') "in-process red pick: $($rRed.payload.selected.id)"
            Write-Utf8 $nightlyPath (ConvertTo-Json -Depth 5 -InputObject @{
                version = 1; rows = @{ 'night-app' = @{ state = 'started'; at = '2026-12-28T02:00:00Z'; redSince = '2026-12-28T01:00:00Z'; ticket = 'S0003' } }
            })
            $rStarted = Invoke-PqPicker -RepoPath $nightRepo -RankProjection
            Assert-That ($rStarted.ok -and $rStarted.payload.selected.id -ceq 'S0003') "in-process started+redSince pick: $($rStarted.payload.selected.id)"

            # Held by foreign lease -> skips S0003 and selects S0001.
            $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
            Write-Utf8 $leaseFile (ConvertTo-Json -Compress -InputObject @{
                id = 'S0003'; sessionId = [guid]::NewGuid().ToString(); host = $env:COMPUTERNAME
                pid = $PID; reason = 'night-lease-test'; claimedAt = $nowMs; lastSeenAt = $nowMs; transcriptPath = ''
            })
            $rLeased = Invoke-PqPicker -RepoPath $nightRepo -RankProjection
            Assert-That ($rLeased.ok -and $rLeased.payload.selected.id -ceq 'S0001' -and @($rLeased.payload.leased_ids | Where-Object { $_.id -ceq 'S0003' }).Count -eq 1) "leased fix pick: $($rLeased.payload.selected.id)"
            [IO.File]::Delete($leaseFile)

            # Held by unverified blocker -> skips S0003 and selects S0001.
            Write-Utf8 $fixSpecPath ($origFixSpec + "`n**Depends on:** S0002`n")
            $rBlocked = Invoke-PqPicker -RepoPath $nightRepo -RankProjection
            Assert-That ($rBlocked.ok -and $rBlocked.payload.selected.id -ceq 'S0001' -and @($rBlocked.payload.auto_skipped | Where-Object { $_.id -ceq 'S0003' -and $_.reason -ceq 'blocker-not-verified' }).Count -eq 1) "blocked fix pick: $($rBlocked.payload.selected.id)"
            Write-Utf8 $fixSpecPath $origFixSpec

            # Invalid nightly.json -> fail-soft, normal order S0001 first.
            Write-Utf8 $nightlyPath '{ invalid json'
            $rInvalid = Invoke-PqPicker -RepoPath $nightRepo -RankProjection
            Assert-That ($rInvalid.ok -and $rInvalid.payload.selected.id -ceq 'S0001') "invalid nightly.json pick: $($rInvalid.payload.selected.id)"

            # Absent nightly.json -> fail-soft, normal order S0001 first.
            [IO.File]::Delete($nightlyPath)
            $rMissing = Invoke-PqPicker -RepoPath $nightRepo -RankProjection
            Assert-That ($rMissing.ok -and $rMissing.payload.selected.id -ceq 'S0001') "absent nightly.json pick: $($rMissing.payload.selected.id)"

            # Unregistered project -> fail-soft even when nightly.json has an active red ticket.
            Write-Utf8 $nightlyPath $origNightly
            $rUnreg = Invoke-PqPicker -RepoPath $mixed -RankProjection
            Assert-That ($rUnreg.ok -and $rUnreg.payload.selected.id -ceq 'S0001') "unregistered project pick: $($rUnreg.payload.selected.id)"
        }
        finally {
            [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $origPq)
            Write-Utf8 $nightlyPath $origNightly
            Write-Utf8 $fixSpecPath $origFixSpec
            if ([IO.File]::Exists($leaseFile)) { [IO.File]::Delete($leaseFile) }
        }
    }
    Test-Case 'the qualified resolver releases on Implemented with no line in the waiting spec' {
        $lib = Join-Path $harness 'portfolio/lib'
        . (Join-Path $lib 'registry.ps1')
        . (Join-Path $lib 'ledger-watch.ps1')
        . (Join-Path $lib 'xrepo.ps1')
        $reg = @{ repos = @(@{ key = 'mixed'; path = $mixed }, @{ key = 'finished'; path = $finished }) }
        $path = Join-Path $mixed 'PLAN/S0007_blockbyothertask.md'
        Add-Content $path 'Blocker: finished:S0001'
        Assert-That ($null -eq (Get-PqXrepoBlock -Registry $reg -RepoKey mixed -TicketId S0007)) 'a qualified Implemented blocker still holds'
        Add-Content $path 'Blocker: mixed:S0001'
        $held = Get-PqXrepoBlock -Registry $reg -RepoKey mixed -TicketId S0007
        Assert-That ($held.blocker -eq 'mixed:S0001' -and $held.why -match 'is Draft') "an unfinished blocker was released: $($held.why)"
    }
} finally {
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Host ("RESULT  run={0}  passed={1}  failed={2}  {3} s" -f $run, $passed, $failed, [math]::Round($clock.Elapsed.TotalSeconds, 1))
if ($failed -gt 0) { exit 1 } else { exit 0 }
