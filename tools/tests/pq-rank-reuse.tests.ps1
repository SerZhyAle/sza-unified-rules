#requires -Version 7.0
# CANONR-1299: a repository's rank projection is reused across processes only while none of its inputs changed.
$ErrorActionPreference = 'Stop'
$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$lib = Join-Path $harness 'portfolio/lib'
. (Join-Path $lib 'paths.ps1')
. (Join-Path $lib 'ledger-watch.ps1')
. (Join-Path $lib 'picker.ps1')
. (Join-Path $lib 'registry.ps1')
. (Join-Path $lib 'xrepo.ps1')
. (Join-Path $lib 'inbox.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-reuse-' + [guid]::NewGuid().ToString('N'))
$repo = Join-Path $scratch 'repo'
$null = [IO.Directory]::CreateDirectory((Join-Path $repo 'PLAN'))
$saved = @{}
foreach ($n in 'SZA_PORTFOLIO_ROOT', 'SZA_PQ_RANK_REUSE') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
$env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
$env:SZA_PQ_RANK_REUSE = $null
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:old = [DateTime]::UtcNow.AddHours(-1)

# Every input is dated in the past, so the two-second quiet rule does not keep a result out of the store; each write
# gets its own time.
function Set-Input([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text)
    $script:old = $script:old.AddSeconds(1)
    [IO.File]::SetLastWriteTimeUtc($Path, $script:old)
}
function Set-Ledger([int]$Priority2) {
    Set-Input (Join-Path $repo 'PLAN/spec-catalog.jsonl') ((@(
                @{ id = 'S0001'; name = 'one'; title = 'one'; status = 'Draft'; priority = 80; updated = '2026-01-01 00:00'; file = 'PLAN/S0001_one.md' }
                @{ id = 'S0002'; name = 'two'; title = 'two'; status = 'Draft'; priority = $Priority2; updated = '2026-01-01 00:00'; file = 'PLAN/S0002_two.md' }
            ) | ForEach-Object { ConvertTo-Json $_ -Compress }) -join "`n")
}
function Get-Rank {
    $r = Invoke-PqPicker -RepoPath $repo -RankProjection
    if (-not $r.ok) { throw "picker failed: $($r.message)" }
    return $r.payload
}
function Get-Order($P) { return (@($P.ranked | ForEach-Object id) -join ',') }
function Get-Stored { return @(Get-ChildItem -LiteralPath (Join-Path $env:SZA_PORTFOLIO_ROOT 'run/rank-projection') -Filter '*.json' -ErrorAction SilentlyContinue) }
# Changes the stored answer only, so an answer that carries the mark came from the store.
function Set-Mark {
    foreach ($f in Get-Stored) { [IO.File]::WriteAllText($f.FullName, [IO.File]::ReadAllText($f.FullName).Replace('"title":"one"', '"title":"stored"')) }
}
function Assert-That($Condition, [string]$Message) { if (-not $Condition) { throw $Message } }

$failed = 0
$run = 0
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    try { & $Body; Write-Host "PASS  $Name" }
    catch { $script:failed++; Write-Host "FAIL  $Name - $($_.Exception.Message)" }
}

try {
    Set-Input (Join-Path $repo '.sza-profile.json') '{}'
    Set-Input (Join-Path $repo 'PLAN/S0001_one.md') "# one`n"
    Set-Input (Join-Path $repo 'PLAN/S0002_two.md') "# two`n"
    Set-Ledger 50

    Test-Case 'an unchanged repository answers from the store, equal to a computed answer' {
        $first = Get-Rank
        Assert-That (@(Get-Stored).Count -eq 1) "stored files: $(@(Get-Stored).Count)"
        $second = Get-Rank
        $env:SZA_PQ_RANK_REUSE = '0'
        try { $computed = Get-Rank } finally { $env:SZA_PQ_RANK_REUSE = $null }
        $json = ConvertTo-Json $computed -Depth 16 -Compress
        Assert-That ((ConvertTo-Json $first -Depth 16 -Compress) -ceq $json) 'the first answer differs from a computed one'
        Assert-That ((ConvertTo-Json $second -Depth 16 -Compress) -ceq $json) 'the reused answer differs from a computed one'
        Set-Mark
        Assert-That ((Get-Rank).ranked[0].title -ceq 'stored') 'the second run computed again'
    }
    Test-Case 'a ledger change is ranked afresh' {
        Assert-That ((Get-Order (Get-Rank)) -ceq 'S0001,S0002') 'unexpected starting order'
        Set-Ledger 90
        Assert-That ((Get-Order (Get-Rank)) -ceq 'S0002,S0001') 'the new priority was not seen'
    }
    Test-Case 'a spec change without a ledger write is ranked afresh' {
        Assert-That ((Get-Rank).selected.id -ceq 'S0002') 'unexpected starting head'
        Set-Input (Join-Path $repo 'PLAN/S0002_two.md') "# two`n`nNot before: 2999-01-01`n"
        $p = Get-Rank
        Assert-That ($p.selected.id -ceq 'S0001') "the head is $($p.selected.id)"
        Assert-That (@($p.auto_skipped)[0].reason -ceq 'not-before') 'S0002 is not held'
    }
    Test-Case "another session's lease is seen when it is claimed and when it is released" {
        $lease = Join-Path $harness 'locks/ticket-lease.ps1'
        $prevRoot = $env:SZA_PROJECT_ROOT
        $prevSession = $env:CLAUDE_CODE_SESSION_ID
        $env:SZA_PROJECT_ROOT = $repo
        $env:CLAUDE_CODE_SESSION_ID = 'other-session'
        try {
            $global:LASTEXITCODE = 0
            $out = & { Set-StrictMode -Off; & $lease -Verb Claim -Id S0001 -Reason 'test' } 2>&1
            Assert-That ($LASTEXITCODE -eq 0) "claim exited $LASTEXITCODE - $out"
            $env:SZA_PROJECT_ROOT = $prevRoot
            $env:CLAUDE_CODE_SESSION_ID = $prevSession
            $p = Get-Rank
            Assert-That (@($p.leased_ids).Count -eq 1 -and @($p.leased_ids)[0].id -ceq 'S0001') 'the claim was not seen'
            $p = Get-Rank
            Assert-That (@($p.leased_ids).Count -eq 1) 'the reused answer lost the lease'
            Get-ChildItem -LiteralPath (Join-Path $repo 'temp/SPEC-TICKET.LEASES') -Filter '*.json' | Remove-Item
            Assert-That (@((Get-Rank).leased_ids).Count -eq 0) 'the release was not seen'
        }
        finally { $env:SZA_PROJECT_ROOT = $prevRoot; $env:CLAUDE_CODE_SESSION_ID = $prevSession }
    }
    Test-Case 'the finishing map of an unchanged repository is reused, and a changed spec builds it again' {
        . (Join-Path $lib 'queue-order.ps1')
        Set-Input (Join-Path $repo 'PLAN/release-prep.json') '{"schema":1,"open":true,"phase":"runs"}'
        $registry = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'repo'; path = $repo }) }
        $first = Get-PqFinishingContext -Registry $registry
        Assert-That ($first.buckets.ContainsKey('repo:S0001')) 'no bucket for S0001'
        $real = $first.buckets['repo:S0001']
        foreach ($f in Get-Stored) { [IO.File]::WriteAllText($f.FullName, [IO.File]::ReadAllText($f.FullName).Replace("`"S0001`":$real", '"S0001":9')) }
        Assert-That ((Get-PqFinishingContext -Registry $registry).buckets['repo:S0001'] -eq 9) 'the second run built the map again'
        Set-Input (Join-Path $repo 'PLAN/S0001_one.md') "# one`n`nchanged`n"
        Assert-That ((Get-PqFinishingContext -Registry $registry).buckets['repo:S0001'] -eq $real) 'a spec change was not seen'
        [IO.File]::Delete((Join-Path $repo 'PLAN/release-prep.json'))
    }
    Test-Case "what a queue row waits on is reused until its repository or its blocker's repository changes" {
        . (Join-Path $lib 'queue-order.ps1')
        $other = Join-Path $scratch 'other'
        $null = [IO.Directory]::CreateDirectory((Join-Path $other 'PLAN'))
        $setOther = {
            param($Status)
            Set-Input (Join-Path $other 'PLAN/spec-catalog.jsonl') (ConvertTo-Json -Compress @{ id = 'S0009'; name = 'dep'; title = 'dep'; status = $Status; priority = 50; updated = '2026-01-01 00:00'; file = 'PLAN/S0009_dep.md' })
        }
        $registry = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'repo'; path = $repo }, [pscustomobject]@{ key = 'other'; path = $other }) }
        $ask = { Get-PqQueueDependencies -Registry $registry -Keys @('repo:S0001', 'other:S0009') -NoFinishing }
        Set-Input (Join-Path $other '.sza-profile.json') '{}'
        Set-Input (Join-Path $other 'PLAN/S0009_dep.md') "# dep`n"
        & $setOther 'Draft'
        Set-Input (Join-Path $repo 'PLAN/S0001_one.md') "# one`n`nBlocker: other:S0009`n"
        Set-Ledger 50
        $d = & $ask
        Assert-That ((@($d.edges['repo:S0001']) -join ' ') -ceq 'other:S0009') 'no edge to the open blocker'
        Assert-That ((@($d.blocked) -join ' ') -ceq 'repo:S0001') "blocked: $(@($d.blocked) -join ' ')"
        foreach ($f in Get-Stored) { [IO.File]::WriteAllText($f.FullName, [IO.File]::ReadAllText($f.FullName).Replace('"waits":false', '"waits":true')) }
        Assert-That (@((& $ask).blocked).Count -eq 2) 'the second run read the rows again'
        & $setOther 'Archived'
        $d = & $ask
        Assert-That (@($d.blocked).Count -eq 0 -and $d.edges.Count -eq 0) "a released blocker was not seen: $(@($d.blocked) -join ' ')"
        & $setOther 'Draft'
        Assert-That ((& $ask).edges.ContainsKey('repo:S0001')) 'a reopened blocker was not seen'
        Set-Input (Join-Path $repo 'PLAN/S0001_one.md') "# one`n"
        Assert-That (@((& $ask).blocked).Count -eq 0) 'a removed blocker line was not seen'
        $snaps = @{}
        $null = Get-PqQueueDependencies -Registry $registry -Keys @('repo:S0001', 'other:S0009') -NoFinishing -Snapshots $snaps
        $null = Get-PqXrepoTicket $registry.repos[0] 'S0001' $snaps
        $null = Get-PqXrepoTicket $registry.repos[1] 'S0009' $snaps
        foreach ($key in 'repo', 'other') { $snaps[$key].at = [DateTimeOffset]::UtcNow.AddHours(-3) }
        Get-Stored | ForEach-Object { [IO.File]::Delete($_.FullName) }
        $null = Get-PqQueueDependencies -Registry $registry -Keys @('repo:S0001', 'other:S0009') -NoFinishing -Snapshots $snaps
        Assert-That (@(Get-Stored).Count -eq 0) 'facts from a snapshot older than the files were stored'
    }
    Test-Case 'a non-empty skip cache and a spec outside the plan folder are never reused' {
        $harnessRoot = [IO.Path]::GetFullPath($harness)
        Assert-That ($null -ne (Get-PqRankReuseSlot -RepoPath $repo -HarnessRoot $harnessRoot)) 'no slot for a plain repository'
        $null = [IO.Directory]::CreateDirectory((Join-Path $repo 'temp'))
        $skip = Join-Path $repo 'temp/spec-next-skip-cache.json'
        [IO.File]::WriteAllText($skip, '{"S0001":{"reason":"x","expires":"2999-01-01"}}')
        Assert-That ($null -eq (Get-PqRankReuseSlot -RepoPath $repo -HarnessRoot $harnessRoot)) 'a skip cache was reused'
        [IO.File]::Delete($skip)
        Set-Input (Join-Path $repo 'PLAN/spec-catalog.jsonl') '{"id":"S0003","status":"Draft","file":"docs/S0003.md"}'
        Assert-That ($null -eq (Get-PqRankReuseSlot -RepoPath $repo -HarnessRoot $harnessRoot)) 'an outside spec was reused'
    }
}
finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host ("RESULT  run={0}  failed={1}  {2} s" -f $run, $failed, [math]::Round($clock.Elapsed.TotalSeconds, 1))
if ($failed -gt 0) { exit 1 } else { exit 0 }
