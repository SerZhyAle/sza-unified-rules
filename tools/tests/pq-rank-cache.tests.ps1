#requires -Version 7.0
<# Fast unit suite for CANONR-1185: shared run/rank-cache.json with extended fingerprint invalidation,
TTL, kill-switch, atomic slot reservations, dynamic walk depth, Start-PqLoop wiring, and lock-purity guards.
Exit 0 on success, 1 on any failed assertion.

Cases:
  1. Get-PqPath -Kind rankCache, Get-PqRankCacheExtraFingerprint (STOP, STOP-*, PAUSE, devices/*.json,
     session-hold-*.json, session-noyield-*.json, route-breaker runs.jsonl stamp), and Get-PqRankCacheKey SHA-256 + modeKey.
  2. Write-PqRankCache + consecutive multi-worker Try-PqClaimFromRankCache (#1..#4, exhaustion),
     Read-PqTextShared compatibility, and stats tracking (hits, misses, reservations).
  3. TTL default (10 s) and expiry invalidation, kill-switch (rankCacheTtlSeconds = 0 creates nothing),
     and fingerprint/mode mismatch invalidation (staleInvalidations incremented).
  4. Reservation expiry (15 s) and dead PID reclamation (Test-PqProcessAlive false).
  5. Claim filtering: $Exclude, $Occupied, repo maxWorkers (live worker-*.json + repo-*.lock + active cache claims,
     deduplicated for concurrent repos), and caller fresh ResourceSnapshot (skips saturated emulator, picks edit).
  6. Release-PqRankCacheClaim and Clear-PqRankCache (ticket, repo, resource, full clear preserving stats).
  7. Dynamic walk depth via Get-PqRankCacheDepth (1 for mono / 1 worker / maxWorkers=1; 4..12 for multiple idle workers).
  7b. Two writers that both missed: the second carries the first's live claim and takes the next free entry; claims
     outlive a fingerprint invalidation, not their expiry.
  8. Start-PqLoop integration: cache hit avoids second Get-PqNextRank; Step 6 Test-PqShouldYieldSlot yields and calls
     Release-PqRankCacheClaim; Step 6 xrepo/occupancy/resource failures invalidate cache; bypass parity for
     -OnlyTicket, carryOn, and crossAudit; static check that Invoke-PqStateLock blocks in rank-cache.ps1 never call
     pickers or child processes.

Touches: portfolio/lib (paths, events, registry, queue-file, picker, rank, ledger-watch, xrepo, loop, agents,
stop, occupancy, resources, waiting, rank-cache) and a throwaway directory under the system temp directory. #>

[CmdletBinding()]
param([switch]$KeepScratch, [switch]$Loop)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$pqLib = Join-Path $harness 'portfolio/lib'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-rank-cache-' + [guid]::NewGuid().ToString('N'))
$portfolio = Join-Path $scratch 'portfolio'
$demoRepo = Join-Path $scratch 'demo-repo'
foreach ($d in @($portfolio, (Join-Path $portfolio 'run'), (Join-Path $portfolio 'log'), (Join-Path $portfolio 'devices'), (Join-Path $demoRepo 'PLAN'), (Join-Path $demoRepo 'temp/spec-queue'))) {
    $null = [IO.Directory]::CreateDirectory($d)
}
$utf8 = [Text.UTF8Encoding]::new($false)
$priorRoot = $env:SZA_PORTFOLIO_ROOT
$priorProject = $env:SZA_PROJECT_ROOT
$env:SZA_PORTFOLIO_ROOT = $portfolio
$env:SZA_PROJECT_ROOT = $demoRepo

foreach ($f in @('paths', 'events', 'registry', 'queue-file', 'picker', 'rank', 'ledger-watch', 'xrepo', 'loop', 'agents', 'stop', 'occupancy', 'resources', 'waiting', 'rank-cache')) {
    . (Join-Path $pqLib "$f.ps1")
}

$script:passed = 0
$script:failed = 0
function Assert-That([bool]$Cond, [string]$Msg) {
    if (-not $Cond) { throw $Msg }
}
function Assert-Eq($Actual, $Expected, [string]$Msg) {
    if ("$Actual" -cne "$Expected") { throw "$Msg - expected '$Expected', got '$Actual'" }
}
function Test-Case([string]$Name, [scriptblock]$Body) {
    try {
        & $Body
        $script:passed++
        Write-Host "PASS $Name" -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Reset-PortfolioFiles {
    $runDir = Join-Path $portfolio 'run'
    $devDir = Join-Path $portfolio 'devices'
    foreach ($dir in @($runDir, $devDir)) {
        if ([IO.Directory]::Exists($dir)) {
            foreach ($f in [IO.Directory]::GetFiles($dir)) { [IO.File]::Delete($f) }
        }
    }
    foreach ($name in @('STOP', 'STOP-repo__a', 'PAUSE', 'runs.jsonl')) {
        $p = Join-Path $portfolio $name
        if ([IO.File]::Exists($p)) { [IO.File]::Delete($p) }
    }
}

function New-TestRegistry([hashtable]$Extra = @{}) {
    $obj = [ordered]@{
        schemaVersion = '1.0'
        maxWorkers    = 6
        pollSeconds   = 1
        fill          = 'depth'
        queueOrder    = 'rank'
        resources     = [pscustomobject]@{ build = 3; emulator = 1 }
        repos         = @(
            [pscustomobject]@{ key = 'r1'; path = $demoRepo; enabled = $true; hold = $false; rank = 10; concurrent = $false; maxWorkers = 1; permissionMode = 'bypassPermissions' }
            [pscustomobject]@{ key = 'r2'; path = 'C:\none\r2'; enabled = $true; hold = $false; rank = 20; concurrent = $true; maxWorkers = 2; permissionMode = 'bypassPermissions' }
            [pscustomobject]@{ key = 'r3'; path = 'C:\none\r3'; enabled = $true; hold = $false; rank = 30; concurrent = $false; maxWorkers = 1; permissionMode = 'bypassPermissions' }
            [pscustomobject]@{ key = 'r4'; path = 'C:\none\r4'; enabled = $true; hold = $false; rank = 40; concurrent = $false; maxWorkers = 1; permissionMode = 'bypassPermissions' }
        )
        agents        = @([pscustomobject]@{ name = 'gemini'; command = 'agy'; model = 'neon'; effort = 'default'; maxParallel = 2 })
        agentOrder    = @('gemini')
    }
    foreach ($k in $Extra.Keys) { $obj[$k] = $Extra[$k] }
    return [pscustomobject]$obj
}

function New-TestRank([array]$Items) {
    $cands = foreach ($it in $Items) {
        [ordered]@{
            repo     = [string]$it.repo
            id       = [string]$it.id
            rule     = 'queueFile'
            source   = 'queueFile'
            score    = 10
            package  = 1
            row      = 1
            priority = 50
            status   = 'Approved'
            title    = "Title $($it.id)"
            verify   = $(if ($it.ContainsKey('verify')) { [string]$it.verify } else { 'edit' })
        }
    }
    return @{ candidates = @($cands) }
}

function Write-FakeWorker {
    param([int]$Slot, [int]$ProcId = $PID, [string]$StartedAt = '', [string]$Repo = '', [string]$Ticket = '')
    $sa = if ($StartedAt) { $StartedAt } else { (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o') }
    $now = [DateTimeOffset]::UtcNow.ToString('o')
    $obj = [ordered]@{ pid = $ProcId; startedAt = $sa; repository = $Repo; ticket = $Ticket; title = ''; agent = 'gemini'; since = $now; seen = $now }
    [IO.File]::WriteAllText((Join-Path $portfolio "run\worker-$Slot.json"), ($obj | ConvertTo-Json -Compress), $utf8)
}

function Write-FakeRepoLock {
    param([string]$RepoKey, [int]$ProcId = $PID, [string]$StartedAt = '')
    $sa = if ($StartedAt) { $StartedAt } else { (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o') }
    $obj = [ordered]@{ pid = $ProcId; startedAt = $sa }
    [IO.File]::WriteAllText((Join-Path $portfolio "run\repo-$RepoKey.lock"), ($obj | ConvertTo-Json -Compress), $utf8)
}

try {
    Test-Case '1. rankCache path, extended fingerprint parts, and SHA-256 cache key' {
        Reset-PortfolioFiles
        $expectedPath = Join-Path $portfolio 'run\rank-cache.json'
        Assert-Eq (Get-PqPath -Kind rankCache) $expectedPath 'Get-PqPath -Kind rankCache'

        $reg = New-TestRegistry
        $base = Get-PqRankCacheExtraFingerprint -Registry $reg
        $baseKeys = (@($base.Keys | Sort-Object) -join ',')
        Assert-Eq $baseKeys 'devices,pause,routeBreaker,sessionHolds,sessionNoYield,stops' 'exact 6 extra fingerprint keys'
        $k0 = Get-PqRankCacheKey -Registry $reg -Order 'rank' -Fill 'depth' -OnlyRepo ''
        Assert-Eq $k0.modeKey 'rank|depth|' 'modeKey format'
        Assert-That ($k0.fingerprintHash -cmatch '^[0-9a-f]{64}$') 'fingerprintHash is 64-char lowercase SHA-256'

        # Each extra source must change the extra fingerprint part; STOP also verified through full SHA-256 key
        [IO.File]::WriteAllText((Join-Path $portfolio 'STOP'), '{}', $utf8)
        $fpStop = Get-PqRankCacheExtraFingerprint -Registry $reg
        Assert-That ($fpStop.stops -cne $base.stops) 'STOP changes extra fingerprint stops'
        $kStop = Get-PqRankCacheKey -Registry $reg -Order 'rank' -Fill 'depth'
        Assert-That ($kStop.fingerprintHash -cne $k0.fingerprintHash) 'STOP changes fingerprintHash'
        [IO.File]::Delete((Join-Path $portfolio 'STOP'))

        [IO.File]::WriteAllText((Join-Path $portfolio 'STOP-repo__a'), '{}', $utf8)
        $fpStopT = Get-PqRankCacheExtraFingerprint -Registry $reg
        Assert-That ($fpStopT.stops -cne $base.stops) 'STOP-* changes extra fingerprint stops'
        [IO.File]::Delete((Join-Path $portfolio 'STOP-repo__a'))

        [IO.File]::WriteAllText((Join-Path $portfolio 'PAUSE'), '{}', $utf8)
        $fpPause = Get-PqRankCacheExtraFingerprint -Registry $reg
        Assert-That ($fpPause.pause -cne $base.pause) 'PAUSE changes extra fingerprint pause'
        [IO.File]::Delete((Join-Path $portfolio 'PAUSE'))

        [IO.File]::WriteAllText((Join-Path $portfolio 'devices\avd_test.json'), '{}', $utf8)
        $fpDev = Get-PqRankCacheExtraFingerprint -Registry $reg
        Assert-That ($fpDev.devices -cne $base.devices) 'devices/*.json changes extra fingerprint devices'
        [IO.File]::Delete((Join-Path $portfolio 'devices\avd_test.json'))

        [IO.File]::WriteAllText((Join-Path $portfolio 'run\session-hold-r1-1.json'), '{}', $utf8)
        $fpHold = Get-PqRankCacheExtraFingerprint -Registry $reg
        Assert-That ($fpHold.sessionHolds -cne $base.sessionHolds) 'session-hold-*.json changes extra fingerprint sessionHolds'
        [IO.File]::Delete((Join-Path $portfolio 'run\session-hold-r1-1.json'))

        [IO.File]::WriteAllText((Join-Path $portfolio 'run\session-noyield-1.json'), '{}', $utf8)
        $fpNy = Get-PqRankCacheExtraFingerprint -Registry $reg
        Assert-That ($fpNy.sessionNoYield -cne $base.sessionNoYield) 'session-noyield-*.json changes extra fingerprint sessionNoYield'
        [IO.File]::Delete((Join-Path $portfolio 'run\session-noyield-1.json'))

        [IO.File]::WriteAllText((Join-Path $portfolio 'runs.jsonl'), '{"outcome":"ok"}' + "`n", $utf8)
        $fpRb = Get-PqRankCacheExtraFingerprint -Registry $reg
        Assert-That ($fpRb.routeBreaker -cne $base.routeBreaker) 'runs.jsonl route-breaker stamp changes extra fingerprint routeBreaker'
    }

    Test-Case '2. Write-PqRankCache and consecutive multi-worker claims (#1..#4) with stats and shared read' {
        Reset-PortfolioFiles
        $reg = New-TestRegistry
        $key = [ordered]@{ modeKey = 'rank|depth|'; fingerprintHash = ('a' * 64) }
        $rank = New-TestRank @(
            @{ repo = 'r1'; id = 'T1' }
            @{ repo = 'r2'; id = 'T2' }
            @{ repo = 'r3'; id = 'T3' }
            @{ repo = 'r4'; id = 'T4' }
        )
        $t0 = [DateTimeOffset]::UtcNow
        $wr = Write-PqRankCache -Registry $reg -CacheKey $key -Rank $rank -WriterSlot 1 -Depth 4 -ClaimSlot 1 -FromMiss -NowUtc $t0
        Assert-Eq $wr.written $true 'cache written'
        Assert-Eq $wr.claim.key 'r1:T1' 'writer claimed #1'
        Assert-Eq $wr.count 4 '4 candidates stored'

        # Read-PqTextShared compatibility alongside another shared reader
        $cacheFile = Get-PqPath -Kind rankCache
        $fs = [IO.FileStream]::new($cacheFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $shared = Read-PqTextShared $cacheFile
            Assert-That ($shared -match 'r4' -and $shared -match 'T4') 'Read-PqTextShared reads cache alongside shared reader'
        }
        finally { $fs.Dispose() }

        $c2 = Try-PqClaimFromRankCache -Registry $reg -CacheKey $key -Slot 2 -NowUtc $t0.AddSeconds(1)
        $c3 = Try-PqClaimFromRankCache -Registry $reg -CacheKey $key -Slot 3 -NowUtc $t0.AddSeconds(2)
        $c4 = Try-PqClaimFromRankCache -Registry $reg -CacheKey $key -Slot 4 -NowUtc $t0.AddSeconds(3)
        $c5 = Try-PqClaimFromRankCache -Registry $reg -CacheKey $key -Slot 5 -NowUtc $t0.AddSeconds(4)

        Assert-Eq "$($c2.hit)/$($c2.candidate.repo):$($c2.candidate.id)" 'True/r2:T2' 'worker 2 claims #2'
        Assert-Eq "$($c3.hit)/$($c3.candidate.repo):$($c3.candidate.id)" 'True/r3:T3' 'worker 3 claims #3'
        Assert-Eq "$($c4.hit)/$($c4.candidate.repo):$($c4.candidate.id)" 'True/r4:T4' 'worker 4 claims #4'
        Assert-Eq "$($c5.hit)/$($c5.reason)" 'False/exhausted' 'worker 5 sees exhausted'
        Assert-Eq "$($c5.stats.hits)/$($c5.stats.misses)/$($c5.stats.reservations)" '3/2/4' 'stats track hits/misses/reservations'
    }

    Test-Case '3. TTL default (10 s), kill-switch (0), and fingerprint/mode mismatch invalidation' {
        Reset-PortfolioFiles
        $reg = New-TestRegistry
        Assert-Eq (Get-PqRankCacheTtlSeconds -Registry $reg) 10 'default TTL is 10 s'
        $regOff = New-TestRegistry @{ rankCacheTtlSeconds = 0 }
        Assert-Eq (Get-PqRankCacheTtlSeconds -Registry $regOff) 0 'rankCacheTtlSeconds=0 disables cache'
        $key = [ordered]@{ modeKey = 'rank|depth|'; fingerprintHash = ('a' * 64) }
        $rank = New-TestRank @(@{ repo = 'r1'; id = 'T1' })
        $wrOff = Write-PqRankCache -Registry $regOff -CacheKey $key -Rank $rank -WriterSlot 1 -Depth 1
        Assert-Eq "$($wrOff.written)/$($wrOff.reason)" 'False/disabled' 'write disabled when TTL=0'
        Assert-That (-not [IO.File]::Exists((Get-PqPath -Kind rankCache))) 'no cache file created when TTL=0'
        $clOff = Try-PqClaimFromRankCache -Registry $regOff -CacheKey $key -Slot 1
        Assert-Eq "$($clOff.hit)/$($clOff.reason)" 'False/disabled' 'claim disabled when TTL=0'

        # Expiry after 10 s
        $t0 = [DateTimeOffset]::UtcNow
        $null = Write-PqRankCache -Registry $reg -CacheKey $key -Rank $rank -WriterSlot 1 -Depth 1 -NowUtc $t0
        $expRes = Try-PqClaimFromRankCache -Registry $reg -CacheKey $key -Slot 2 -NowUtc $t0.AddSeconds(10)
        Assert-Eq "$($expRes.hit)/$($expRes.reason)/$($expRes.stats.staleInvalidations)" 'False/expired/1' 'expired at TTL boundary'

        # Fingerprint mismatch
        $null = Write-PqRankCache -Registry $reg -CacheKey $key -Rank $rank -WriterSlot 1 -Depth 1 -NowUtc $t0
        $badFpKey = [ordered]@{ modeKey = $key.modeKey; fingerprintHash = ('0' * 64) }
        $fpRes = Try-PqClaimFromRankCache -Registry $reg -CacheKey $badFpKey -Slot 2 -NowUtc $t0.AddSeconds(1)
        Assert-Eq "$($fpRes.hit)/$($fpRes.reason)/$($fpRes.stats.staleInvalidations)" 'False/fingerprintMismatch/2' 'fingerprint mismatch invalidates'

        # Mode mismatch
        $null = Write-PqRankCache -Registry $reg -CacheKey $key -Rank $rank -WriterSlot 1 -Depth 1 -NowUtc $t0
        $badModeKey = [ordered]@{ modeKey = 'list|breadth|'; fingerprintHash = $key.fingerprintHash }
        $modeRes = Try-PqClaimFromRankCache -Registry $reg -CacheKey $badModeKey -Slot 2 -NowUtc $t0.AddSeconds(1)
        Assert-Eq "$($modeRes.hit)/$($modeRes.reason)/$($modeRes.stats.staleInvalidations)" 'False/modeMismatch/3' 'mode mismatch invalidates'
    }

    Test-Case '4. Reservation expiry (15 s) and dead PID reclamation' {
        Reset-PortfolioFiles
        $reg = New-TestRegistry @{ rankCacheTtlSeconds = 30 }
        $key = [ordered]@{ modeKey = 'rank|depth|'; fingerprintHash = ('a' * 64) }
        $rank = New-TestRank @(@{ repo = 'r1'; id = 'T1' })
        $t0 = [DateTimeOffset]::UtcNow
        $null = Write-PqRankCache -Registry $reg -CacheKey $key -Rank $rank -WriterSlot 1 -Depth 1 -ClaimSlot 1 -NowUtc $t0

        # Still alive at +14 s
        $alive = Try-PqClaimFromRankCache -Registry $reg -CacheKey $key -Slot 2 -NowUtc $t0.AddSeconds(14)
        Assert-Eq "$($alive.hit)/$($alive.reason)" 'False/exhausted' 'live claim blocks reclaim at +14 s'

        # Expired at +15 s
        $reclaimed = Try-PqClaimFromRankCache -Registry $reg -CacheKey $key -Slot 2 -NowUtc $t0.AddSeconds(15)
        Assert-Eq "$($reclaimed.hit)/$($reclaimed.candidate.id)/$($reclaimed.claim.claimedBy)" 'True/T1/w2' 'claim expires at +15 s and is reclaimed'

        # Dead PID reclaimed immediately inside 15 s
        $cachePath = Get-PqPath -Kind rankCache
        $doc = ConvertFrom-Json (Read-PqTextShared $cachePath) -DateKind String
        $doc.candidates[0].claimedBy = 'w9'
        $doc.candidates[0].claimedPid = 99999999
        $doc.candidates[0].claimedProcStart = '2020-01-01T00:00:00.0000000Z'
        $doc.candidates[0].claimedAtUtc = $t0.AddSeconds(16).ToString('o')
        [IO.File]::WriteAllText($cachePath, ($doc | ConvertTo-Json -Depth 12 -Compress), $utf8)
        $deadReclaim = Try-PqClaimFromRankCache -Registry $reg -CacheKey $key -Slot 3 -NowUtc $t0.AddSeconds(17)
        Assert-Eq "$($deadReclaim.hit)/$($deadReclaim.claim.claimedBy)" 'True/w3' 'dead PID reservation reclaimed immediately'
    }

    Test-Case '5. Claim skips Exclude, Occupied, repo maxWorkers (worker+lock+claim), and saturated ResourceSnapshot' {
        Reset-PortfolioFiles
        $reg = New-TestRegistry
        $key = [ordered]@{ modeKey = 'rank|depth|'; fingerprintHash = ('a' * 64) }
        $rank = New-TestRank @(
            @{ repo = 'r1'; id = 'T1'; verify = 'edit' }
            @{ repo = 'r2'; id = 'T2A'; verify = 'edit' }
            @{ repo = 'r2'; id = 'T2B'; verify = 'edit' }
            @{ repo = 'r3'; id = 'T3'; verify = 'emulator' }
            @{ repo = 'r4'; id = 'T4'; verify = 'edit' }
        )
        $t0 = [DateTimeOffset]::UtcNow
        $null = Write-PqRankCache -Registry $reg -CacheKey $key -Rank $rank -WriterSlot 1 -Depth 5 -NowUtc $t0

        # r2 is concurrent with maxWorkers=2: live worker + same-PID lock counts as 1 (deduplicated), + 1 live cache claim on T2A => full (2/2)!
        Write-FakeWorker -Slot 1 -Repo 'r2' -Ticket 'T2X'
        Write-FakeRepoLock -RepoKey 'r2'
        $clR2 = Try-PqClaimFromRankCache -Registry $reg -CacheKey $key -Slot 2 -Exclude @('r1:T1') -NowUtc $t0.AddSeconds(1)
        Assert-Eq "$($clR2.hit)/$($clR2.candidate.repo):$($clR2.candidate.id)" 'True/r2:T2A' 'deduplicated worker+lock allows 2nd slot on concurrent r2'

        $resSnap = @{
            at     = $t0
            tokens = [ordered]@{
                build    = @{ held = 0; cap = 3 }
                emulator = @{ held = 1; cap = 1 }
                stage    = @{ held = 0; cap = 0 }
            }
        }
        # Now r2 has 1 worker + 1 active cache claim = 2/2 (so T2B skipped), r3 needs saturated emulator (skipped), r4:T4 wins!
        $clFinal = Try-PqClaimFromRankCache -Registry $reg -CacheKey $key -Slot 3 -Exclude @('r1:T1') -ResourceSnapshot $resSnap -NowUtc $t0.AddSeconds(2)
        Assert-Eq "$($clFinal.hit)/$($clFinal.candidate.repo):$($clFinal.candidate.id)" 'True/r4:T4' 'skips excluded r1:T1, full r2:T2B, saturated emulator r3:T3'

        # Occupied param skips r4
        $clOcc = Try-PqClaimFromRankCache -Registry $reg -CacheKey $key -Slot 4 -Occupied @('r1', 'r2', 'r3', 'r4') -NowUtc $t0.AddSeconds(3)
        Assert-Eq "$($clOcc.hit)/$($clOcc.reason)" 'False/exhausted' 'Occupied repos skipped cleanly'
    }

    Test-Case '6. Release-PqRankCacheClaim and Clear-PqRankCache preserve stats' {
        Reset-PortfolioFiles
        $reg = New-TestRegistry
        $key = [ordered]@{ modeKey = 'rank|depth|'; fingerprintHash = ('a' * 64) }
        $rank = New-TestRank @(
            @{ repo = 'r1'; id = 'T1'; verify = 'edit' }
            @{ repo = 'r2'; id = 'T2'; verify = 'emulator' }
            @{ repo = 'r3'; id = 'T3'; verify = 'edit' }
        )
        $t0 = [DateTimeOffset]::UtcNow
        $null = Write-PqRankCache -Registry $reg -CacheKey $key -Rank $rank -WriterSlot 1 -Depth 3 -ClaimSlot 1 -NowUtc $t0
        $rel = Release-PqRankCacheClaim -Slot 1 -RepoKey 'r1' -TicketId 'T1'
        Assert-Eq "$($rel.released)/$($rel.count)" 'True/1' 'Release-PqRankCacheClaim cleared w1 claim'

        # Worker 2 can now claim released r1:T1
        $c2 = Try-PqClaimFromRankCache -Registry $reg -CacheKey $key -Slot 2 -NowUtc $t0.AddSeconds(1)
        Assert-Eq "$($c2.hit)/$($c2.candidate.repo):$($c2.candidate.id)" 'True/r1:T1' 'released claim immediately claimable'

        # Clear ticket + resource in one call
        $clTr = Clear-PqRankCache -TicketKey 'r1:T1' -Resource 'emulator' -NowUtc $t0.AddSeconds(2)
        Assert-Eq "$($clTr.cleared)/$($clTr.removed)/$($clTr.stats.staleInvalidations)" 'True/2/1' 'ticket+resource clear removed r1:T1 and r2:T2'

        $doc = ConvertFrom-Json (Read-PqTextShared (Get-PqPath -Kind rankCache)) -DateKind String
        Assert-Eq (@($doc.candidates).Count) 1 'r3:T3 kept after targeted clear'
        Assert-Eq $doc.candidates[0].id 'T3' 'kept entry is T3'

        # Clear repo
        $clRepo = Clear-PqRankCache -RepoKey 'r3' -NowUtc $t0.AddSeconds(3)
        Assert-Eq "$($clRepo.cleared)/$($clRepo.removed)/$($clRepo.stats.staleInvalidations)" 'True/1/2' 'repo clear removed r3:T3'

        # Full clear preserves stats
        $null = Write-PqRankCache -Registry $reg -CacheKey $key -Rank $rank -WriterSlot 1 -Depth 3 -NowUtc $t0.AddSeconds(4)
        $clAll = Clear-PqRankCache -NowUtc $t0.AddSeconds(5)
        Assert-Eq "$($clAll.cleared)/$($clAll.removed)/$($clAll.stats.staleInvalidations)/$($clAll.stats.hits)" 'True/3/3/1' 'full clear empties cache and preserves stats'
    }

    Test-Case '7. Dynamic cache depth scales with idle workers and stays 1 when mono or single-worker' {
        $reg1 = New-TestRegistry @{ maxWorkers = 1 }
        Assert-Eq (Get-PqRankCacheDepth -Registry $reg1 -WorkerFiles @(@{}, @{}, @{})) 1 'maxWorkers=1 -> depth 1'

        $reg4 = New-TestRegistry @{ maxWorkers = 6 }
        Assert-Eq (Get-PqRankCacheDepth -Registry $reg4 -WorkerFiles @(@{ repository = ''; ticket = '' })) 1 'single live worker -> depth 1'
        Assert-Eq (Get-PqRankCacheDepth -Registry $reg4 -WorkerFiles @(@{ repository = ''; ticket = '' }, @{ repository = ''; ticket = '' }) -Mono) 1 '-Mono -> depth 1'

        $twoIdle = @(@{ repository = ''; ticket = '' }, @{ repository = ''; ticket = '' })
        Assert-Eq (Get-PqRankCacheDepth -Registry $reg4 -WorkerFiles $twoIdle) 4 '2 idle workers -> depth 4'

        $fourIdle = @(@{ repository = ''; ticket = '' }, @{ repository = ''; ticket = '' }, @{ repository = ''; ticket = '' }, @{ repository = ''; ticket = '' })
        Assert-Eq (Get-PqRankCacheDepth -Registry $reg4 -WorkerFiles $fourIdle) 6 '4 idle workers -> depth 6'

        $manyIdle = 1..15 | ForEach-Object { @{ repository = ''; ticket = '' } }
        Assert-Eq (Get-PqRankCacheDepth -Registry $reg4 -WorkerFiles $manyIdle) 12 '15 idle workers capped at depth 12'
    }

    Test-Case '7b. Two workers that both missed never claim one ticket; an invalidation keeps the live claim' {
        Reset-PortfolioFiles
        $reg = New-TestRegistry
        $key = [ordered]@{ modeKey = 'rank|depth|'; fingerprintHash = ('a' * 64) }
        $key2 = [ordered]@{ modeKey = 'rank|depth|'; fingerprintHash = ('b' * 64) }
        $rank = New-TestRank @(@{ repo = 'r1'; id = 'T1' }, @{ repo = 'r1'; id = 'T1B' }, @{ repo = 'r2'; id = 'T2' }, @{ repo = 'r3'; id = 'T3' })
        $t0 = [DateTimeOffset]::UtcNow
        $w1 = Write-PqRankCache -Registry $reg -CacheKey $key -Rank $rank -WriterSlot 1 -Depth 4 -ClaimSlot 1 -NowUtc $t0
        $w2 = Write-PqRankCache -Registry $reg -CacheKey $key -Rank $rank -WriterSlot 2 -Depth 4 -ClaimSlot 2 -NowUtc $t0.AddSeconds(1)
        Assert-Eq "$($w1.claim.key)/$($w2.claim.key)" 'r1:T1/r2:T2' 'second writer skips the claimed ticket and its full serial repository'
        $doc = ConvertFrom-Json (Read-PqTextShared (Get-PqPath -Kind rankCache)) -DateKind String
        Assert-Eq (@($doc.candidates | ForEach-Object { [string]$_.claimedBy }) -join ',') 'w1,,w2,' 'the first claim survives the second write'

        # A changed fingerprint invalidates the list, not the claims in flight.
        $miss = Try-PqClaimFromRankCache -Registry $reg -CacheKey $key2 -Slot 3 -NowUtc $t0.AddSeconds(2)
        Assert-Eq "$($miss.hit)/$($miss.reason)" 'False/fingerprintMismatch' 'changed fingerprint misses'
        $w3 = Write-PqRankCache -Registry $reg -CacheKey $key2 -Rank $rank -WriterSlot 3 -Depth 4 -ClaimSlot 3 -NowUtc $t0.AddSeconds(3)
        Assert-Eq $w3.claim.key 'r3:T3' 'claims survive an invalidation'
        $w4 = Write-PqRankCache -Registry $reg -CacheKey $key2 -Rank $rank -WriterSlot 4 -Depth 4 -ClaimSlot 4 -NowUtc $t0.AddSeconds(4)
        Assert-That ($w4.written -and $null -eq $w4.claim) 'nothing free: no claim is stolen'
        $w5 = Write-PqRankCache -Registry $reg -CacheKey $key2 -Rank $rank -WriterSlot 5 -Depth 4 -ClaimSlot 5 -NowUtc $t0.AddSeconds(30)
        Assert-Eq $w5.claim.key 'r1:T1' 'expired claims are not carried'
    }

    # Case 8 drives Start-PqLoop and pushes the suite past 5 s: pq-rank-cache-loop.tests.ps1 runs it (-Loop).
    if ($Loop) { Test-Case '8. Start-PqLoop wiring, Step 6 yield/invalidation, bypass parity, and state-lock purity' {
        Reset-PortfolioFiles
        $loopReg = New-TestRegistry @{ maxWorkers = 4; rankCacheTtlSeconds = 30 }
        foreach ($rpRec in @($loopReg.repos)) { $rpRec.path = $demoRepo }
        [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'), ($loopReg | ConvertTo-Json -Depth 10), $utf8)
        [IO.File]::WriteAllText((Join-Path $portfolio 'PORTFOLIO_QUEUE.md'), "# Q`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $demoRepo 'PLAN\T1_one.md'), "# T1`n`n**Status:** Approved`n**Complexity:** 20`n**Verify:** edit - ok`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $demoRepo 'PLAN\T2_two.md'), "# T2`n`n**Status:** Approved`n**Complexity:** 20`n**Verify:** edit - ok`n", $utf8)

        $savedFunctions = @{}
        foreach ($fnName in @(
            'Read-PqRegistry', 'Get-PqQueuePath', 'Get-PqCodeMaxWriteTime', 'Sync-PqRegisteredQueues',
            'Invoke-PqDiscovery', 'Invoke-PqLedgerWatch', 'Get-PqTranscriptOccupiedRepos', 'Write-PqOwnerAction',
            'Get-PqNextRank', 'Get-PqXrepoBlock', 'Get-PqRepoOccupancy', 'Get-PqTicketRecord',
            'Get-PqTicketLevelInfo', 'Get-PqTicketVerify', 'Get-PqLiveResourceSnapshot', 'Get-PqLiveProviderSnapshot',
            'Request-PqResources', 'Lock-PqRepo', 'Unlock-PqRepo', 'Invoke-PqPassChild',
            'Select-PqAgent', 'Get-PqPrimaryResetWait', 'Get-PqDropMark', 'Get-PqYieldedAgent',
            'Test-PqRaterDue', 'Get-PqThrashHeld', 'Get-PqIntakeCapped', 'Get-PqTicketIds', 'Get-PqRobotLook',
            'Read-PqPassOutcome', 'Invoke-PqPostPassCrossAudit', 'Get-PqPreflightModule', 'Update-PqClaudeMode',
            'Invoke-PqUsageFlush', 'Invoke-PqLogArchive', 'Get-PqHostInfo', 'Select-PqPendingCrossAuditCandidate',
            'Close-SzaFileDoMcpClient', 'Get-PqStoppedRepos', 'Get-PqBreakerState', 'Invoke-PqTicketEscalation',
            'Get-PqQueueOrder', 'Open-PqLog', 'Close-PqLog', 'Write-PqEvent', 'Test-PqShouldYieldSlot',
            'Invoke-PqSlotYieldWait', 'Get-PqFingerprint', 'Compare-PqFingerprint', 'Get-PqStopFiles', 'Test-PqPaused',
            'Get-PqOccupiedRepos', 'Get-PqAgentHold', 'Remove-PqAgentHoldAfterPass', 'Get-PqSpecOwnerHash'
        )) {
            if (Test-Path "Function:\$fnName") { $savedFunctions[$fnName] = (Get-Item "Function:\$fnName").ScriptBlock }
        }

        try {
            $script:loopNextRankCalls = 0
            $script:loopLaunched = [Collections.Generic.List[string]]::new()
            $script:yieldCount = 0
            $script:releasedOnYield = $false
            $script:xrepoCleared = $false
            $script:occCleared = $false
            $script:resCleared = $false
            $script:resFailOnce = $false
            $script:inNamedCheck = $false

            function Read-PqRegistry { return @{ ok = $true; hash = 'h1'; registry = $loopReg } }
            function Get-PqQueuePath($Registry) { return (Join-Path $portfolio 'PORTFOLIO_QUEUE.md') }
            function Get-PqCodeMaxWriteTime { return [datetime]::MinValue }
            function Sync-PqRegisteredQueues { param($Path, $Registry, $Key, [switch]$Log) return $null }
            function Invoke-PqDiscovery { param($Registry, $Seen, $HarnessRoot, $Log, $Run, $Worker) return $null }
            function Invoke-PqLedgerWatch { param($Registry, $Log, $Run, $Worker, $Repos, $LivePasses, $PathsCache) return $null }
            function Get-PqTranscriptOccupiedRepos { param($Registry, $HarnessRoot) return @{} }
            function Write-PqOwnerAction { param($Verb) return $null }
            function Get-PqXrepoBlock {
                param($Registry, $RepoKey, $TicketId, $Snapshots)
                if (-not $script:inNamedCheck -and $script:releasedOnYield -and $RepoKey -ceq 'r1' -and $TicketId -ceq 'T1' -and -not $script:xrepoCleared) {
                    $script:xrepoCleared = $true
                    return @{ blocker = 'r9:Z1'; state = 'open'; status = 'Draft'; why = 'open' }
                }
                return $null
            }
            function Get-PqRepoOccupancy {
                param($Repo, $Registry, $HarnessRoot, [switch]$SkipTranscript, $TicketId)
                if (-not $script:inNamedCheck -and [string]$Repo.key -ceq 'r2' -and -not $script:occCleared) {
                    $script:occCleared = $true
                    return @{ occupied = $true; by = 'transcript'; holderKind = 'manual'; ageSeconds = 10; freeInSeconds = 300 }
                }
                return @{ occupied = $false }
            }
            function Get-PqTicketRecord { param($RepoPath, $Id, $HarnessRoot) return [pscustomobject]@{ id = $Id; name = $Id; title = "t $Id"; status = 'Approved'; updated = '2026-12-26 10:00'; file = "PLAN/$($Id)_x.md" } }
            function Get-PqTicketLevelInfo { param($RepoPath, $TicketId, $Snapshot) return [pscustomobject]@{ id = $TicketId; level = 'medium'; why = 'declared'; captureDefault = $false; grade = 20; numeric = $true; pinned = $false; spec = (Join-Path $demoRepo "PLAN\$($TicketId)_x.md"); parallel = $false } }
            function Get-PqTicketVerify {
                param($RepoPath, $TicketId, $Snapshots, $RepoKey)
                if ($TicketId -ceq 'T3') { return 'emulator' }
                return 'edit'
            }
            function Get-PqLiveResourceSnapshot { param($Registry) return @{ at = [DateTimeOffset]::UtcNow; tokens = [ordered]@{ build = @{ held = 0; cap = 3 }; emulator = @{ held = 0; cap = 1 }; stage = @{ held = 0; cap = 0 } } } }
            function Get-PqLiveProviderSnapshot { param($Registry, $Skip) return $null }
            function Request-PqResources {
                param($Registry, $RepoKey, $TicketId, $Verify, $PassId)
                if (-not $script:inNamedCheck -and $TicketId -ceq 'T3' -and -not $script:resFailOnce) {
                    $script:resFailOnce = $true
                    $script:resCleared = $true
                    return @{ ok = $false; held = @(); stale = @(); why = 'resource'; resource = 'emulator'; heldCount = 1; cap = 1 }
                }
                return @{ ok = $true; held = @(); stale = @(); why = $null; resource = $null; heldCount = 0; cap = 0 }
            }
            function Lock-PqRepo { param([string]$RepoKey) return (Join-Path $portfolio "run\repo-$RepoKey.lock") }
            function Unlock-PqRepo { param($LockFile) return $null }
            function Get-PqPrimaryResetWait { param($Registry, $TicketStatus, $PickedAgent) return $null }
            function Get-PqDropMark { param($RepoPath, $TicketId, $Snapshot) return @{ status = 'Approved'; updated = '2026-12-26 10:00'; specMtime = '2026-12-26T10:00:00.0000000Z'; specFile = (Join-Path $demoRepo "PLAN\$($TicketId)_x.md") } }
            function Get-PqYieldedAgent { param([string]$Root, [string]$RepoKey, [string]$TicketId) return '' }
            function Test-PqRaterDue { param($Registry, $Info, [string]$Key, $Tried) return $false }
            function Get-PqThrashHeld { param($Registry, $Snapshots) return @() }
            function Get-PqIntakeCapped { param($Registry, [string]$Day) return @() }
            function Get-PqTicketIds { param($RepoPath) return @('T1', 'T2', 'T3', 'T4') }
            function Get-PqRobotLook { param($Repos, $Days, $Cap) return @{ rows = @{} } }
            function Read-PqPassOutcome { param($RepoPath, $Instance, $TicketId, $StatusBefore, $ChildExitCode, $HarnessRoot, $JournalOffset) return @{ model = 'neon'; complexity = 'medium'; statusAfter = 'Implemented'; moved = $true; progressed = $false; outcome = 'ok'; exitCode = 0; launches = 1; limits = 0; usage = $null; costUsd = $null; finalSummary = ''; finalChecks = ''; finalNext = ''; finalLines = @(); changedFiles = 0; logFile = '' } }
            function Invoke-PqPostPassCrossAudit { return @{ action = 'none' } }
            function Get-PqPreflightModule { param($HarnessRoot, $InitRepoPath) return $null }
            function Update-PqClaudeMode { param($Registry) return $null }
            function Invoke-PqUsageFlush { param($Root, [switch]$OncePerUtcDay) return @{ ran = $false; ok = $true; reason = '' } }
            function Invoke-PqLogArchive { param($Root) return @{ files = 0; days = 0 } }
            function Get-PqHostInfo { return [ordered]@{ cpu = 4; ramGb = 16; os = 'win' } }
            function Select-PqPendingCrossAuditCandidate { return $null }
            function Close-SzaFileDoMcpClient { return $null }
            function Get-PqStoppedRepos { param($Registry) return [string[]]@() }
            function Get-PqBreakerState { param($Registry, $Root, $Now) return @{} }
            function Invoke-PqTicketEscalation { return $null }
            function Get-PqQueueOrder { param($Registry) return 'rank' }
            function Open-PqLog { param($Writer, $Run) return @{ Path = ''; Written = 0; Errors = 0 } }
            function Close-PqLog { param($Log) return $null }
            function Write-PqEvent { param($Log, [string]$Ev, [string]$Run, [string]$Repo, [string]$Id, [string]$Pass, [int]$Worker, [string]$Agent, $Model, $Cx, $D) if ($null -ne $Log) { $Log.Written++ }; return $true }
            function Get-PqFingerprint { param($Registry, $PathsCache, $Extra) return [ordered]@{ k = '1' } }
            function Compare-PqFingerprint { param($Old, $New) return @{ changed = $false; files = @(); repos = @() } }
            function Get-PqStopFiles { $sp = Join-Path $portfolio 'STOP'; if ([IO.File]::Exists($sp)) { return @([pscustomobject]@{ kind = 'all'; target = $null; level = 'pass'; file = $sp }) }; return @() }
            function Test-PqPaused { return $false }
            function Get-PqOccupiedRepos { param($Registry, [switch]$ReadOnly) return [string[]]@() }
            function Get-PqAgentHold { param([string]$Name) return $null }
            function Remove-PqAgentHoldAfterPass { return $null }
            function Get-PqSpecOwnerHash { param([string]$SpecPath) return '' }
            function Select-PqAgent {
                param($Registry, $RepoPath, $Level, $Skip, $Score, $Avoid)
                $routeObj = [pscustomobject]@{ ok = $true; min = 0; max = 100; model = 'neon'; effort = '' }
                return @{ agent = 'gemini'; template = ''; score = 20; fallbacks = @(); route = $routeObj; record = [pscustomobject]@{ name = 'gemini'; command = 'agy'; argsTemplate = @('--print', '{prompt}'); maxParallel = 2; promptForm = 'file'; routes = @($routeObj) } }
            }
            function Get-PqNextRank {
                $script:loopNextRankCalls++
                return @{
                    candidates = @(
                        [ordered]@{ repo = 'r1'; id = 'T1'; status = 'Approved'; title = 't1'; priority = 50; rule = 'queueFile'; source = 'queueFile'; score = 10 }
                        [ordered]@{ repo = 'r2'; id = 'T2'; status = 'Approved'; title = 't2'; priority = 50; rule = 'queueFile'; source = 'queueFile'; score = 20 }
                        [ordered]@{ repo = 'r3'; id = 'T3'; status = 'Approved'; title = 't3'; priority = 50; rule = 'queueFile'; source = 'queueFile'; score = 30 }
                        [ordered]@{ repo = 'r4'; id = 'T4'; status = 'Approved'; title = 't4'; priority = 50; rule = 'queueFile'; source = 'queueFile'; score = 40 }
                    )
                    events = @(); skipped = @(); autoSkipReasons = $null; heads = @(); lifts = @(); thrashHeld = @(); availabilityRefused = @()
                }
            }
            function Test-PqShouldYieldSlot {
                param([string]$Agent, [int]$SelfSlot, [int]$AgentMax, [string]$SelfWaitSince, [bool]$AlreadyYielded)
                $script:yieldCount++
                if ($script:yieldCount -eq 1) {
                    return @{ yield = $true; senior = [pscustomobject]@{ slot = 9; waitSince = '2026-12-26T00:00:00Z' } }
                }
                return @{ yield = $false; senior = $null }
            }
            function Invoke-PqSlotYieldWait {
                $doc = ConvertFrom-Json (Read-PqTextShared (Get-PqPath -Kind rankCache)) -DateKind String
                $script:releasedOnYield = ([string]::IsNullOrEmpty([string]$doc.candidates[0].claimedBy))
                return @{ waited = $false; why = 'test' }
            }
            function Invoke-PqPassChild {
                param($Script, $RepoPath, $TicketId, $TicketTitle, $Instance, $PermissionMode, $OnStarted, $AgentArgs, $OnTick, $StopWatcher, $OnBeat, $Follow, $Agent)
                $script:loopLaunched.Add($TicketId)
                [IO.File]::WriteAllText((Join-Path $portfolio 'STOP'), '{"level":"pass","by":"test"}', $utf8)
                return @{ code = 0; pid = 12345; killed = $false; halted = $false; failed = $false; error = '' }
            }

            # Single continuous loop proves:
            # Turn 1: miss -> writes 4 cands, yields on r1:T1 (Release-PqRankCacheClaim)
            # Turn 2: hit -> xrepo block on r1:T1 clears r1:T1 from cache
            # Turn 3: hit -> occupancy on r2:T2 clears r2 from cache
            # Turn 4: hit -> resource saturation on r3:T3 clears emulator cands from cache
            # Turn 5: hit -> launches r4:T4 (total Get-PqNextRank calls == 1!)
            $null = Start-PqLoop -Registry $loopReg -MaxTickets 1 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
            Assert-Eq $script:loopNextRankCalls 1 'all 4 cache hits avoided extra Get-PqNextRank calls'
            Assert-Eq $script:releasedOnYield $true 'yield in Step 6 called Release-PqRankCacheClaim'
            Assert-Eq "$($script:xrepoCleared)/$($script:occCleared)/$($script:resCleared)" 'True/True/True' 'Step 6 xrepo, occupancy, and resource paths exercised'
            Assert-Eq ($script:loopLaunched -join ',') 'T4' 'launched r4:T4 from cache after yield + 3 invalidations'
            $docAfter = ConvertFrom-Json (Read-PqTextShared (Get-PqPath -Kind rankCache)) -DateKind String
            Assert-Eq (@($docAfter.candidates | ForEach-Object { $_.id }) -join ',') 'T4' 'cache kept only T4 after xrepo/occ/resource clears'

            # Verify -OnlyTicket bypasses cache completely (never calls Try-PqClaimFromRankCache or Write-PqRankCache)
            $script:inNamedCheck = $true
            [IO.File]::Delete((Join-Path $portfolio 'STOP'))
            [IO.File]::Delete((Get-PqPath -Kind rankCache))
            $script:loopNextRankCalls = 0
            $null = Start-PqLoop -Registry $loopReg -OnlyTicket 'r1:T1' -MaxTickets 1 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
            Assert-Eq $script:loopNextRankCalls 1 '-OnlyTicket called Get-PqNextRank directly'
            Assert-That (-not [IO.File]::Exists((Get-PqPath -Kind rankCache))) '-OnlyTicket did not write rank cache'

            # Static checks: carryOn and crossAudit bypass cache; Invoke-PqStateLock never calls pickers or child processes
            $loopText = [IO.File]::ReadAllText((Join-Path $pqLib 'loop.ps1'))
            $carryBlock = ([regex]::Match($loopText, '(?s)elseif \(\$carryOn\) \{.*?continue\s*\}')).Value
            Assert-That ($carryBlock -and $carryBlock -notmatch 'Try-PqClaimFromRankCache|Write-PqRankCache') 'carryOn branch bypasses rank cache'
            $caBlock = ([regex]::Match($loopText, '(?s)if \(\$isCrossAuditPass\) \{\s*\}')).Value
            Assert-That ($caBlock -and $caBlock -notmatch 'Try-PqClaimFromRankCache|Write-PqRankCache') 'crossAudit branch bypasses rank cache'

            $rcText = [IO.File]::ReadAllText((Join-Path $pqLib 'rank-cache.ps1'))
            $lockBlocks = [regex]::Matches($rcText, '(?s)Invoke-PqStateLock\s*\{(.*?)\n\s*\}\)')
            Assert-That ($lockBlocks.Count -ge 3) "found Invoke-PqStateLock blocks in rank-cache.ps1 ($($lockBlocks.Count))"
            foreach ($m in $lockBlocks) {
                $body = $m.Groups[1].Value
                Assert-That ($body -notmatch 'Get-PqPickerHead|Get-PqNextRank|Get-PqRank\b|Invoke-PqRepoChild|Get-PqDeviceLeases|Start-Process') 'no picker or child process inside Invoke-PqStateLock'
            }
        }
        finally {
            foreach ($fnName in $savedFunctions.Keys) {
                Set-Item "Function:\$fnName" -Value $savedFunctions[$fnName]
            }
        }
    } }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $priorRoot
    $env:SZA_PROJECT_ROOT = $priorProject
    if (-not $KeepScratch) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($script:failed -gt 0) {
    Write-Host "pq-rank-cache: FAIL ($($script:failed) failed, $($script:passed) passed)" -ForegroundColor Red
    exit 1
}
Write-Host "pq-rank-cache: PASS ($($script:passed) cases)" -ForegroundColor Green
exit 0
exit 0
