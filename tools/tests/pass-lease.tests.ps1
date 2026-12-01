<#
    CANONR-0267: a queue runner's child keeps the lease of its pass whatever agent id it gives itself.
    Cases, over a throwaway project and its real lease store:
      1. the variable a runner builds names the reservation, and drops an inherited value;
      2. a child with its own id is refused without the variable, for another ticket and for another session;
      3. with the variable it gets 'already-mine' and the lease keeps the reservation's id;
      4. the runner's renewal refreshes its own lease and leaves another session's alone;
      5. the child releases the pass's lease, and a renewal afterwards creates nothing.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$harness = Join-Path $repo 'tools/harness'
$scratchRoot = [IO.Path]::GetFullPath((Join-Path $repo 'temp/CANONR-0267'))
$fixture = Join-Path $scratchRoot ([guid]::NewGuid().ToString('N'))
$id = 'S0001'
$runnerSession = [guid]::NewGuid().ToString()
$childSession = 'child-own-id'

function Assert-That([bool]$Condition, [string]$Expectation) {
    if (-not $Condition) { throw "FAIL $Expectation" }
}

function Invoke-Claim([string]$TicketId) {
    $line = & $leaseScript -Verb Claim -Id $TicketId -Reason 'pass-lease fixture' -Json 6>$null | Select-Object -Last 1
    return @{ code = $LASTEXITCODE; payload = ($line | ConvertFrom-Json) }
}

function Read-FixtureLease { Get-Content -LiteralPath $leasePath -Raw | ConvertFrom-Json }

$priorRoot = $env:SZA_PROJECT_ROOT
$priorAgent = $env:SZA_AGENT_ID
$priorPass = $env:SZA_PASS_LEASE
$priorLeaseRoot = $env:SZA_TICKET_LEASE_ROOT
[void][IO.Directory]::CreateDirectory($fixture)
Push-Location -LiteralPath $fixture
try {
    $env:SZA_PROJECT_ROOT = $fixture
    $env:SZA_TICKET_LEASE_ROOT = $null
    $env:SZA_PASS_LEASE = $null
    '{}' | Set-Content -LiteralPath '.sza-profile.json'
    . (Join-Path $harness '_profile.ps1')
    . (Join-Path $harness 'batch/_pass-bookkeeping.ps1')
    $leaseScript = Get-SzaHarnessScript 'locks/ticket-lease.ps1'
    $leaseDir = Get-SzaPath 'leasesDir'
    $leasePath = Join-Path $leaseDir "$id.json"
    $reservation = @{ session_id = $runnerSession }

    $childEnv = [Diagnostics.ProcessStartInfo]::new().Environment
    $childEnv['SZA_PASS_LEASE'] = 'S9999:inherited'
    Set-PassLeaseVariable -Environment $childEnv -Id $id -Reservation $null
    Assert-That (-not $childEnv.ContainsKey('SZA_PASS_LEASE')) 'an inherited variable is dropped when nothing is reserved'
    Set-PassLeaseVariable -Environment $childEnv -Id $id -Reservation $reservation
    $variable = $childEnv['SZA_PASS_LEASE']
    Assert-That ($variable -ceq "${id}:$runnerSession") 'the variable names the ticket and the reservation'
    Write-Host 'PASS the runner builds the pass variable'

    $env:SZA_AGENT_ID = $runnerSession
    Assert-That ((Invoke-Claim $id).code -eq 0) 'the runner reserves the ticket'
    $env:SZA_AGENT_ID = $childSession
    Assert-That ((Invoke-Claim $id).code -eq 3) 'a child with its own id and no variable is refused'
    $env:SZA_PASS_LEASE = "S0002:$runnerSession"
    Assert-That ((Invoke-Claim $id).code -eq 3) 'the variable of another ticket proves nothing'
    $env:SZA_PASS_LEASE = "${id}:$([guid]::NewGuid())"
    Assert-That ((Invoke-Claim $id).code -eq 3) 'a variable naming a session that does not hold the lease proves nothing'
    Write-Host 'PASS refusals stay as before'

    $env:SZA_PASS_LEASE = $variable
    $own = Invoke-Claim $id
    Assert-That ($own.code -eq 0 -and $own.payload.outcome -ceq 'already-mine') 'the child of the pass holds its ticket'
    Assert-That ((Read-FixtureLease).sessionId -ceq $runnerSession) 'the lease still names the reservation'
    Write-Host 'PASS a child with its own id keeps the lease of its pass'

    $env:SZA_PASS_LEASE = $null
    $lease = Read-FixtureLease
    $old = [DateTimeOffset]::UtcNow.AddMinutes(-30).ToUnixTimeMilliseconds()
    $lease.lastSeenAt = $old
    $lease | ConvertTo-Json -Compress | Set-Content -LiteralPath $leasePath
    Update-PassLeaseHeartbeat -Id $id -LeaseScript $leaseScript -LeaseDir $leaseDir -Reservation @{ session_id = [guid]::NewGuid().ToString() }
    Assert-That ((Read-FixtureLease).lastSeenAt -eq $old) 'a runner leaves a lease of another session alone'
    Update-PassLeaseHeartbeat -Id $id -LeaseScript $leaseScript -LeaseDir $leaseDir -Reservation $reservation
    Assert-That ((Read-FixtureLease).lastSeenAt -gt $old) 'the runner renews its reservation'
    Assert-That (-not $env:SZA_PASS_LEASE -and $env:SZA_AGENT_ID -ceq $childSession) 'the renewal restores the environment'
    Write-Host 'PASS the renewal touches its own lease only'

    $env:SZA_PASS_LEASE = $variable
    & $leaseScript -Verb Release -Id $id *> $null
    Assert-That ($LASTEXITCODE -eq 0 -and -not (Test-Path -LiteralPath $leasePath)) 'the child releases the lease of its pass'
    Update-PassLeaseHeartbeat -Id $id -LeaseScript $leaseScript -LeaseDir $leaseDir -Reservation $reservation
    Assert-That (-not (Test-Path -LiteralPath $leasePath)) 'a renewal never creates a lease'
    Write-Host 'PASS release by the child and no lease recreated'
} finally {
    Pop-Location
    $env:SZA_PROJECT_ROOT = $priorRoot
    $env:SZA_AGENT_ID = $priorAgent
    $env:SZA_PASS_LEASE = $priorPass
    $env:SZA_TICKET_LEASE_ROOT = $priorLeaseRoot
    if (-not $KeepScratch -and [IO.Directory]::Exists($fixture)) {
        $resolved = (Resolve-Path -LiteralPath $fixture).Path
        $prefix = $scratchRoot + [IO.Path]::DirectorySeparatorChar
        if ($resolved.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}
