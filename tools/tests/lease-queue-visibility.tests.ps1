<#
    CANONR-0394: ticket lease mutations (Claim, Release, Sweep, Clean) immediately refresh
    `[taken ...]` occupancy markers in PLAN/RELEASE_QUEUE.md and propagate them to PORTFOLIO_QUEUE.md
    without touching spec-catalog.jsonl or corrupting -Json stdout.

    Cases, over a throwaway project and a throwaway portfolio root:
      1. Claim immediately writes `[taken HH:mm, run-spec-queue pq2, <session8>]` into
         PLAN/RELEASE_QUEUE.md and PORTFOLIO_QUEUE.md, leaves spec-catalog.jsonl untouched, and
         emits clean JSON.
      2. Re-claiming (already-mine heartbeat) does not rewrite PLAN/RELEASE_QUEUE.md.
      3. Release immediately clears `[taken ...]` from PLAN/RELEASE_QUEUE.md and PORTFOLIO_QUEUE.md
         without touching spec-catalog.jsonl.
      4. Sweep of a stale lease clears `[taken ...]` from PLAN/RELEASE_QUEUE.md and PORTFOLIO_QUEUE.md.
      5. Clean -Force clears `[taken ...]` from PLAN/RELEASE_QUEUE.md.
      6. An isolated SZA_TICKET_LEASE_ROOT outside SZA_PROJECT_ROOT does not mutate PLAN/RELEASE_QUEUE.md.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$harness = Join-Path $repo 'tools/harness'
$scratchRoot = [IO.Path]::GetFullPath((Join-Path $repo 'temp/CANONR-0394'))
$runToken = [guid]::NewGuid().ToString('N')
$fixture = Join-Path $scratchRoot $runToken
$projRoot = Join-Path $fixture 'demo-repo'
$pqRoot = Join-Path ([IO.Path]::GetTempPath()) ("sza-lease-vis-$runToken")
$isolatedLeaseRoot = Join-Path $fixture 'isolated-leases'
$id = 'S0001'
$ticketToken = 'S0001_demo-task'
$session = '34a6a9e1-d1e3-4697-a8dd-314faae655c6'
$shortSession = $session.Substring(0, 8)
$siblingSession = 'bbbbbbbb-1111-2222-3333-444444444444'

function Assert-That([bool]$Condition, [string]$Expectation) {
    if (-not $Condition) { throw "FAIL $Expectation" }
}

$priorRoot = $env:SZA_PROJECT_ROOT
$priorAgent = $env:SZA_AGENT_ID
$priorPass = $env:SZA_PASS_LEASE
$priorLeaseRoot = $env:SZA_TICKET_LEASE_ROOT
$priorPqRoot = $env:SZA_PORTFOLIO_ROOT
$priorNoProj = $env:SZA_PQ_NO_PROJECTION
$priorSkipQueue = $env:SZA_SKIP_RELEASE_QUEUE
$priorSyncMode = $env:SZA_SYNC_MODE

[void][IO.Directory]::CreateDirectory((Join-Path $projRoot 'PLAN'))
[void][IO.Directory]::CreateDirectory($pqRoot)
[void][IO.Directory]::CreateDirectory($isolatedLeaseRoot)
Push-Location -LiteralPath $projRoot
try {
    $env:SZA_PROJECT_ROOT = $projRoot
    $env:SZA_PORTFOLIO_ROOT = $pqRoot
    $env:SZA_TICKET_LEASE_ROOT = $null
    $env:SZA_PASS_LEASE = $null
    $env:SZA_PQ_NO_PROJECTION = $null
    $env:SZA_SKIP_RELEASE_QUEUE = $null
    $env:SZA_SYNC_MODE = 'sync'

    '{}' | Set-Content -LiteralPath (Join-Path $projRoot '.sza-profile.json') -Encoding utf8NoBOM
    "# $ticketToken`n`n**Status:** Draft`n" | Set-Content -LiteralPath (Join-Path $projRoot "PLAN/$ticketToken.md") -Encoding utf8NoBOM

    $catalogPath = Join-Path $projRoot 'PLAN/spec-catalog.jsonl'
    $row = [ordered]@{
        id = $id; name = 'demo task'; status = 'Draft'; priority = 50
        file = "PLAN/$ticketToken.md"; created = '2026-12-11'; updated = '2026-12-11 10:00'
    }
    ($row | ConvertTo-Json -Compress) | Set-Content -LiteralPath $catalogPath -Encoding utf8NoBOM
    $catalogBefore = [IO.File]::ReadAllText($catalogPath)
    $catalogMtimeBefore = (Get-Item -LiteralPath $catalogPath).LastWriteTimeUtc

    $queuePath = Join-Path $projRoot 'PLAN/RELEASE_QUEUE.md'
    @(
        'current-next-release: 1'
        ''
        '1'
        ('{0,-62} {1,-15} {2}' -f $ticketToken, '26-12-11 10:00', 'Draft')
    ) -join "`r`n" | Set-Content -LiteralPath $queuePath -Encoding utf8NoBOM

    $registryPath = Join-Path $pqRoot 'repos.json'
    ([ordered]@{
        schemaVersion = '1.0'
        repos         = @(
            [ordered]@{
                key        = 'demo'
                path       = $projRoot
                enabled    = $true
                rank       = 1
                maxWorkers = 1
                hold       = $false
            }
        )
    } | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath $registryPath -Encoding utf8NoBOM

    $pqQueuePath = Join-Path $pqRoot 'PORTFOLIO_QUEUE.md'
    @(
        '1'
        "demo:$ticketToken  26-12-11 10:00  Draft"
    ) -join "`r`n" | Set-Content -LiteralPath $pqQueuePath -Encoding utf8NoBOM

    $leaseScript = Join-Path $harness 'locks/ticket-lease.ps1'

    # Case 1: Claim immediately renders [taken ...] in RELEASE_QUEUE.md and PORTFOLIO_QUEUE.md without touching spec-catalog.jsonl.
    $env:SZA_AGENT_ID = $session
    $claimLines = @(& $leaseScript -Verb Claim -Id $id -Reason 'run-spec-queue pq2' -Json 6>$null)
    Assert-That ($LASTEXITCODE -eq 0 -and $claimLines.Count -eq 1) "Claim -Json exited $LASTEXITCODE with $($claimLines.Count) stdout line(s)"
    $claimPayload = $claimLines[0] | ConvertFrom-Json
    Assert-That ($claimPayload.outcome -ceq 'claimed') "Claim outcome was '$($claimPayload.outcome)'"

    $queueAfterClaim = [IO.File]::ReadAllText($queuePath)
    Assert-That ($queueAfterClaim -match "\[taken [0-9:-]+, run-spec-queue pq2, $shortSession\]") "RELEASE_QUEUE.md missing taken marker: $queueAfterClaim"
    $pqAfterClaim = [IO.File]::ReadAllText($pqQueuePath)
    Assert-That ($pqAfterClaim -match "demo:$ticketToken.*\[taken [0-9:-]+, run-spec-queue pq2, $shortSession\]") "PORTFOLIO_QUEUE.md missing taken marker: $pqAfterClaim"
    Assert-That ([IO.File]::ReadAllText($catalogPath) -ceq $catalogBefore -and (Get-Item -LiteralPath $catalogPath).LastWriteTimeUtc -eq $catalogMtimeBefore) 'spec-catalog.jsonl must stay untouched on Claim'
    Write-Host 'PASS Claim immediately shows [taken ...] in RELEASE_QUEUE.md and PORTFOLIO_QUEUE.md'

    # Case 2: Re-claiming (already-mine heartbeat) does not rewrite RELEASE_QUEUE.md.
    $queueMtimeAfterClaim = (Get-Item -LiteralPath $queuePath).LastWriteTimeUtc
    Start-Sleep -Milliseconds 30
    $renewLines = @(& $leaseScript -Verb Claim -Id $id -Reason 'run-spec-queue pq2' -Json 6>$null)
    Assert-That ($LASTEXITCODE -eq 0 -and $renewLines.Count -eq 1 -and (($renewLines[0] | ConvertFrom-Json).outcome -ceq 'already-mine')) 'Re-claim returned already-mine'
    Assert-That ((Get-Item -LiteralPath $queuePath).LastWriteTimeUtc -eq $queueMtimeAfterClaim) 'Re-claim must not rewrite RELEASE_QUEUE.md'
    Write-Host 'PASS already-mine heartbeat leaves RELEASE_QUEUE.md untouched'

    # Case 3: Release immediately clears [taken ...] from both lists without touching spec-catalog.jsonl.
    $relLines = @(& $leaseScript -Verb Release -Id $id -Json 6>$null)
    Assert-That ($LASTEXITCODE -eq 0 -and $relLines.Count -eq 1 -and (($relLines[0] | ConvertFrom-Json).outcome -ceq 'released')) 'Release -Json returned released'
    Assert-That (-not [IO.File]::ReadAllText($queuePath).Contains('[taken')) 'RELEASE_QUEUE.md still contains [taken after Release'
    Assert-That (-not [IO.File]::ReadAllText($pqQueuePath).Contains('[taken')) 'PORTFOLIO_QUEUE.md still contains [taken after Release'
    Assert-That ([IO.File]::ReadAllText($catalogPath) -ceq $catalogBefore) 'spec-catalog.jsonl must stay untouched on Release'
    Write-Host 'PASS Release immediately clears [taken ...] from RELEASE_QUEUE.md and PORTFOLIO_QUEUE.md'

    # Case 4: Sweep of a stale lease clears [taken ...] from both lists.
    $null = & $leaseScript -Verb Claim -Id $id -Reason 'run-spec-queue pq2' -Json 6>$null
    Assert-That ($LASTEXITCODE -eq 0 -and [IO.File]::ReadAllText($queuePath).Contains('[taken')) 'Second claim restored [taken marker'
    $leasePath = Join-Path $projRoot "temp/SPEC-TICKET.LEASES/$id.json"
    $leaseObj = Get-Content -LiteralPath $leasePath -Raw | ConvertFrom-Json
    $staleMs = [DateTimeOffset]::UtcNow.AddMinutes(-120).ToUnixTimeMilliseconds()
    $leaseObj.claimedAt = $staleMs
    $leaseObj.lastSeenAt = $staleMs
    $leaseObj | ConvertTo-Json -Compress | Set-Content -LiteralPath $leasePath -Encoding utf8NoBOM
    $env:SZA_AGENT_ID = $siblingSession
    $sweepLines = @(& $leaseScript -Verb Sweep -Json 6>$null)
    Assert-That ($LASTEXITCODE -eq 0 -and $sweepLines.Count -eq 1 -and @((($sweepLines[0] | ConvertFrom-Json).removed)) -contains $id) 'Sweep dropped stale lease'
    Assert-That (-not [IO.File]::ReadAllText($queuePath).Contains('[taken')) 'RELEASE_QUEUE.md still contains [taken after Sweep'
    Assert-That (-not [IO.File]::ReadAllText($pqQueuePath).Contains('[taken')) 'PORTFOLIO_QUEUE.md still contains [taken after Sweep'
    Write-Host 'PASS Sweep clears stale [taken ...] from RELEASE_QUEUE.md and PORTFOLIO_QUEUE.md'

    # Case 5: Clean -Force clears [taken ...] from RELEASE_QUEUE.md (skip projection to keep suite fast).
    $env:SZA_PQ_NO_PROJECTION = '1'
    $env:SZA_AGENT_ID = $session
    $null = & $leaseScript -Verb Claim -Id $id -Reason 'run-spec-queue pq3' -Json 6>$null
    Assert-That ($LASTEXITCODE -eq 0 -and [IO.File]::ReadAllText($queuePath).Contains('[taken')) 'Claim before Clean wrote [taken'
    $cleanLines = @(& $leaseScript -Verb Clean -Force -Json 6>$null)
    Assert-That ($LASTEXITCODE -eq 0 -and $cleanLines.Count -eq 1 -and @((($cleanLines[0] | ConvertFrom-Json).dropped) | ForEach-Object { $_.id }) -contains $id) 'Clean -Force dropped lease'
    Assert-That (-not [IO.File]::ReadAllText($queuePath).Contains('[taken')) 'RELEASE_QUEUE.md still contains [taken after Clean -Force'
    Write-Host 'PASS Clean -Force clears [taken ...] from RELEASE_QUEUE.md'

    # Case 6: Isolated SZA_TICKET_LEASE_ROOT outside SZA_PROJECT_ROOT does not mutate RELEASE_QUEUE.md.
    $env:SZA_TICKET_LEASE_ROOT = $isolatedLeaseRoot
    $isoLines = @(& $leaseScript -Verb Claim -Id $id -Reason 'isolated-test' -Json 6>$null)
    Assert-That ($LASTEXITCODE -eq 0 -and $isoLines.Count -eq 1 -and (($isoLines[0] | ConvertFrom-Json).outcome -ceq 'claimed')) 'Isolated claim succeeded'
    Assert-That (-not [IO.File]::ReadAllText($queuePath).Contains('[taken')) 'Isolated SZA_TICKET_LEASE_ROOT must not mutate project RELEASE_QUEUE.md'
    Write-Host 'PASS isolated SZA_TICKET_LEASE_ROOT leaves project RELEASE_QUEUE.md untouched'
} finally {
    Pop-Location
    $env:SZA_PROJECT_ROOT = $priorRoot
    $env:SZA_AGENT_ID = $priorAgent
    $env:SZA_PASS_LEASE = $priorPass
    $env:SZA_TICKET_LEASE_ROOT = $priorLeaseRoot
    $env:SZA_PORTFOLIO_ROOT = $priorPqRoot
    $env:SZA_PQ_NO_PROJECTION = $priorNoProj
    $env:SZA_SKIP_RELEASE_QUEUE = $priorSkipQueue
    $env:SZA_SYNC_MODE = $priorSyncMode
    if (-not $KeepScratch -and [IO.Directory]::Exists($fixture)) {
        $resolved = (Resolve-Path -LiteralPath $fixture).Path
        $prefix = $scratchRoot + [IO.Path]::DirectorySeparatorChar
        if ($resolved.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
    if (-not $KeepScratch -and [IO.Directory]::Exists($pqRoot)) {
        Remove-Item -LiteralPath $pqRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
