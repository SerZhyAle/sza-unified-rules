#requires -Version 7.0
<#
    Tests for tools/contracts-writer-lock.ps1 (CANONR-0225, CANONR-0240, CANONR-0296):
     1. An -Acquire by a session-guid owner in a child pwsh process records hostId when the caller has a resolvable host ancestor (or omits it without error when the host walk yields none), and -Status prints the holder.
     2. A guid holder whose hostId process is gone is stale: -Status says free (stale), another session acquires.
     3. A guid holder whose hostId process is alive stays held: another session gets exit 4.
     4. A guid holder without hostId keeps the clock rule: fresh is busy, older than -StaleHours is taken over.
     5. A host- holder honours -StaleHours even when its host process is alive, and a dead host- frees at once.
     6. A legacy host- lock is freed when a newer foreign ticket lease supersedes it, not by an older foreign lease.
     7. A live host- owner with its own ticket lease stays busy when fresh or when lock since is fresh, and expires when both exceed -LeaseStaleMinutes.
     8. Acquiring under a matching direct or SZA_PASS_LEASE ticket lease records leaseSession/leaseClaimedAt, frees when released, and stale same-host re-acquire replaces the record.
    Each case runs against a throwaway lock and lease store; -KeepScratch leaves it. #>
[CmdletBinding()]
param([switch]$KeepScratch)
$ErrorActionPreference = 'Stop'
$SourceRoot = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent)
$script = Join-Path $SourceRoot 'tools/contracts-writer-lock.ps1'
. (Join-Path $SourceRoot 'tools/harness/locks/agent-identity.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ("cwlock-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch -Force | Out-Null
$lock = Join-Path $scratch 'contracts-writer.lock'
$leaseDir = Join-Path $scratch (Get-SzaPath 'leasesDir' -Relative)

# Child and in-process calls must answer with the identity set here, under a fixed name, writing no nickname file.
$idVar = Get-SzaEnvName 'AGENT_ID'
$nameVar = Get-SzaEnvName 'AGENT_NAME'
$leaseRootVar = Get-SzaEnvName 'TICKET_LEASE_ROOT'
$savedId = [Environment]::GetEnvironmentVariable($idVar)
$savedName = [Environment]::GetEnvironmentVariable($nameVar)
$savedLeaseRoot = [Environment]::GetEnvironmentVariable($leaseRootVar)
$savedSession = $env:CLAUDE_CODE_SESSION_ID
$savedPassLease = $env:SZA_PASS_LEASE
[Environment]::SetEnvironmentVariable($idVar, $null)
[Environment]::SetEnvironmentVariable($nameVar, 'lock-test')
[Environment]::SetEnvironmentVariable($leaseRootVar, $scratch)

$clock = [Diagnostics.Stopwatch]::StartNew()
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Remove-Item -LiteralPath $lock -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $leaseDir) { Remove-Item -LiteralPath $leaseDir -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
function Invoke-LockChild([string]$Session, [string[]]$LockArgs) {
    $env:CLAUDE_CODE_SESSION_ID = $Session
    $out = & pwsh -NoProfile -File $script @LockArgs -LockPath $lock 2>&1
    return [pscustomobject]@{ Exit = $LASTEXITCODE; Out = (@($out) -join "`n") }
}
function Invoke-LockInProc([string]$AgentId, [string]$SessionGuid, [string[]]$LockArgs, [string]$PassLease = $null) {
    $params = @{ LockPath = $lock }
    for ($i = 0; $i -lt $LockArgs.Count; $i++) {
        $a = $LockArgs[$i]
        if ($a -match '^-([A-Za-z]+)$') {
            $k = $Matches[1]
            if ($k -in @('Acquire', 'Release', 'Force', 'Status')) { $params[$k] = $true }
            elseif ($i + 1 -lt $LockArgs.Count) { $params[$k] = $LockArgs[++$i] }
        }
    }
    $priorAgent = [Environment]::GetEnvironmentVariable($idVar)
    $priorSession = $env:CLAUDE_CODE_SESSION_ID
    $priorPass = $env:SZA_PASS_LEASE
    try {
        [Environment]::SetEnvironmentVariable($idVar, $AgentId)
        $env:CLAUDE_CODE_SESSION_ID = $SessionGuid
        $env:SZA_PASS_LEASE = $PassLease
        $global:LASTEXITCODE = 0
        $out = & $script @params 2>&1
        return [pscustomobject]@{ Exit = $LASTEXITCODE; Out = (@($out) -join "`n") }
    }
    finally {
        [Environment]::SetEnvironmentVariable($idVar, $priorAgent)
        $env:CLAUDE_CODE_SESSION_ID = $priorSession
        $env:SZA_PASS_LEASE = $priorPass
    }
}
function Write-Holder([string]$Owner, [datetime]$Since, [string]$HostId, [string]$Ticket = 'CANONR-0000', [string]$LeaseSession = '', [int64]$LeaseClaimedAt = 0) {
    $rec = [ordered]@{ owner = $Owner; name = 'old-pass'; ticket = $Ticket; since = $Since.ToString('o') }
    if ($HostId) { $rec.hostId = $HostId }
    if ($LeaseSession) { $rec.leaseSession = $LeaseSession }
    if ($LeaseClaimedAt -gt 0) { $rec.leaseClaimedAt = $LeaseClaimedAt }
    Set-Content -LiteralPath $lock -Value ($rec | ConvertTo-Json -Compress) -NoNewline
}
function Write-Lease([string]$Ticket, [string]$SessionId, [datetime]$ClaimedAt, [datetime]$LastSeenAt) {
    if (-not (Test-Path -LiteralPath $leaseDir)) { New-Item -ItemType Directory -Path $leaseDir -Force | Out-Null }
    $rec = [ordered]@{
        schema     = 1
        id         = $Ticket
        sessionId  = $SessionId
        claimedAt  = ([DateTimeOffset]$ClaimedAt).ToUnixTimeMilliseconds()
        lastSeenAt = ([DateTimeOffset]$LastSeenAt).ToUnixTimeMilliseconds()
    }
    Set-Content -LiteralPath (Join-Path $leaseDir "$Ticket.json") -Value ($rec | ConvertTo-Json -Compress) -NoNewline
}

$liveHost = Format-AgentHostIdentityId -Process (Get-Process -Id $PID)
$deadHost = 'host-claude-999999-1'
$sessionA = [guid]::NewGuid().ToString()
$sessionB = [guid]::NewGuid().ToString()

try {
    Test-Case 'acquire by a session guid records hostId (child pwsh)' {
        $expectedHost = Get-AgentHostIdentity
        $r = Invoke-LockChild $sessionA @('-Acquire', '-Ticket', 'CANONR-0240')
        Assert-That ($r.Exit -eq 0) "acquire exit $($r.Exit): $($r.Out)"
        $rec = Get-Content -LiteralPath $lock -Raw | ConvertFrom-Json
        Assert-That ($rec.owner -eq $sessionA) "owner $($rec.owner)"
        if (-not [string]::IsNullOrWhiteSpace($expectedHost.Id)) {
            Assert-That ([string]$rec.hostId -match '^(host|pid)-') "hostId '$($rec.hostId)'"
            Assert-That ([string]$rec.hostId -eq $expectedHost.Id) "hostId '$($rec.hostId)' != expected '$($expectedHost.Id)'"
        }
        else {
            Assert-That ([string]::IsNullOrWhiteSpace([string]$rec.hostId)) "expected no hostId under '$($expectedHost.Outcome)', got '$($rec.hostId)'"
            Write-Host -NoNewline "(no host: $($expectedHost.Outcome)) " -ForegroundColor DarkGray
        }
        $s = Invoke-LockInProc $null $sessionB @('-Status')
        Assert-That ($s.Out -match '^held by ') "status: $($s.Out)"
    }
    Test-Case 'a dead host frees a fresh guid holder' {
        Write-Holder $sessionA (Get-Date) $deadHost
        $s = Invoke-LockInProc $null $sessionB @('-Status')
        Assert-That ($s.Out -match '^free \(stale') "status: $($s.Out)"
        $r = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0240')
        Assert-That ($r.Exit -eq 0) "acquire exit $($r.Exit): $($r.Out)"
        Assert-That ((Get-Content -LiteralPath $lock -Raw | ConvertFrom-Json).owner -eq $sessionB) 'owner not replaced'
    }
    Test-Case 'a live host keeps a guid holder' {
        Write-Holder $sessionA (Get-Date) $liveHost
        $r = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0240')
        Assert-That ($r.Exit -eq 4) "acquire exit $($r.Exit): $($r.Out)"
    }
    Test-Case 'no hostId keeps the clock rule' {
        Write-Holder $sessionA (Get-Date) ''
        $r = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0240')
        Assert-That ($r.Exit -eq 4) "fresh: acquire exit $($r.Exit): $($r.Out)"
        Write-Holder $sessionA (Get-Date).AddHours(-3) ''
        $r = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0240')
        Assert-That ($r.Exit -eq 0) "old: acquire exit $($r.Exit): $($r.Out)"
    }
    Test-Case 'host- owner honours StaleHours when alive and dead host- frees at once' {
        $now = Get-Date
        Write-Holder $liveHost $now.AddSeconds(-5) '' 'CANONR-0296'
        $r = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0296')
        Assert-That ($r.Exit -eq 4) "fresh live host-: acquire exit $($r.Exit): $($r.Out)"

        $s = Invoke-LockInProc $null $sessionB @('-Status', '-StaleHours', '0.0001')
        Assert-That ($s.Out -match '^free \(stale') "old live host- status: $($s.Out)"
        $r = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0296', '-StaleHours', '0.0001')
        Assert-That ($r.Exit -eq 0) "old live host-: acquire exit $($r.Exit): $($r.Out)"

        Write-Holder $liveHost $now.AddHours(-3) '' 'CANONR-0296'
        $rDefault = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0296')
        Assert-That ($rDefault.Exit -eq 0) "3h old host- under default StaleHours: acquire exit $($rDefault.Exit): $($rDefault.Out)"

        Write-Holder $deadHost $now '' 'CANONR-0296'
        $rDead = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0296')
        Assert-That ($rDead.Exit -eq 0) "fresh dead host-: acquire exit $($rDead.Exit): $($rDead.Out)"
    }
    Test-Case 'legacy host- lock superseded by newer ticket lease (CANONR-0292 scenario)' {
        $now = Get-Date
        $lockSince = $now.AddSeconds(-20)
        Write-Holder $liveHost $lockSince '' 'CANONR-0292'
        Write-Lease 'CANONR-0292' $sessionB $lockSince.AddSeconds(-10) $lockSince.AddSeconds(-5)
        $rOld = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0292')
        Assert-That ($rOld.Exit -eq 4) "older foreign lease should not evict: exit $($rOld.Exit): $($rOld.Out)"

        Write-Lease 'CANONR-0292' $sessionB $now $now
        $s = Invoke-LockInProc $null $sessionB @('-Status')
        Assert-That ($s.Out -match '^free \(stale') "newer lease status: $($s.Out)"
        $rNew = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0292')
        Assert-That ($rNew.Exit -eq 0) "newer lease acquire exit $($rNew.Exit): $($rNew.Out)"
        Assert-That ((Get-Content -LiteralPath $lock -Raw | ConvertFrom-Json).owner -eq $sessionB) 'owner not replaced'
    }
    Test-Case 'live host- owner with own ticket lease and max(lastSeenAt, since) guard' {
        $now = Get-Date
        Write-Holder $liveHost $now.AddSeconds(-10) '' 'CANONR-0296'
        Write-Lease 'CANONR-0296' $liveHost $now.AddSeconds(-20) $now
        $r1 = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0296')
        Assert-That ($r1.Exit -eq 4) "fresh lease should stay busy: exit $($r1.Exit): $($r1.Out)"

        # Old lease timestamp + fresh lock since -> must NOT falsely evict.
        Write-Holder $liveHost $now.AddSeconds(-10) '' 'CANONR-0296'
        Write-Lease 'CANONR-0296' $liveHost $now.AddMinutes(-90) $now.AddMinutes(-60)
        $r2 = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0296')
        Assert-That ($r2.Exit -eq 4) "fresh since guard should stay busy: exit $($r2.Exit): $($r2.Out)"

        # Both lease lastSeenAt and lock since older than -LeaseStaleMinutes (within 1-min process-start grace) -> stale.
        Write-Holder $liveHost $now.AddSeconds(-10) '' 'CANONR-0296'
        Write-Lease 'CANONR-0296' $liveHost $now.AddSeconds(-20) $now.AddSeconds(-10)
        $r3 = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0296', '-LeaseStaleMinutes', '0.001')
        Assert-That ($r3.Exit -eq 0) "quiet host- lease should free lock: exit $($r3.Exit): $($r3.Out)"
    }
    Test-Case 'leaseSession recorded for direct/SZA_PASS_LEASE, freed on lease release, stale same-host re-acquire' {
        $now = Get-Date
        Write-Lease 'CANONR-0296' $liveHost $now.AddMinutes(-5) $now
        $r1 = Invoke-LockInProc $liveHost $null @('-Acquire', '-Ticket', 'CANONR-0296')
        Assert-That ($r1.Exit -eq 0) "direct host- acquire exit $($r1.Exit): $($r1.Out)"
        $rec1 = Get-Content -LiteralPath $lock -Raw | ConvertFrom-Json
        Assert-That ($rec1.leaseSession -eq $liveHost -and $rec1.leaseClaimedAt -gt 0) 'leaseSession/leaseClaimedAt missing for direct host-'

        $rBusy = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0296')
        Assert-That ($rBusy.Exit -eq 4) "matching lease should stay busy: exit $($rBusy.Exit): $($rBusy.Out)"

        Remove-Item -LiteralPath (Join-Path $leaseDir 'CANONR-0296.json') -Force
        $rFreed = Invoke-LockInProc $null $sessionB @('-Acquire', '-Ticket', 'CANONR-0296')
        Assert-That ($rFreed.Exit -eq 0) "released lease should free lock: exit $($rFreed.Exit): $($rFreed.Out)"

        # SZA_PASS_LEASE reservation scenario (child guid under runner reservation)
        Remove-Item -LiteralPath $lock -Force -ErrorAction SilentlyContinue
        $runnerSession = [guid]::NewGuid().ToString()
        Write-Lease 'CANONR-0297' $runnerSession $now.AddMinutes(-2) $now
        $rRes = Invoke-LockInProc $sessionA $null @('-Acquire', '-Ticket', 'CANONR-0297') "CANONR-0297:$runnerSession"
        Assert-That ($rRes.Exit -eq 0) "SZA_PASS_LEASE acquire exit $($rRes.Exit): $($rRes.Out)"
        $recRes = Get-Content -LiteralPath $lock -Raw | ConvertFrom-Json
        Assert-That ($recRes.leaseSession -eq $runnerSession -and $recRes.leaseClaimedAt -gt 0) 'leaseSession missing for SZA_PASS_LEASE'

        # Re-acquiring a stale lock as the SAME host- owner replaces the stale record instead of "already yours".
        Write-Holder $liveHost $now.AddHours(-3) '' 'CANONR-0290'
        $rReacq = Invoke-LockInProc $liveHost $null @('-Acquire', '-Ticket', 'CANONR-0298')
        Assert-That ($rReacq.Exit -eq 0 -and $rReacq.Out -match '^acquired for CANONR-0298') "stale same-host re-acquire out: $($rReacq.Out)"
        $recReacq = Get-Content -LiteralPath $lock -Raw | ConvertFrom-Json
        Assert-That ($recReacq.ticket -eq 'CANONR-0298') "stale same-host ticket not updated: $($recReacq.ticket)"
    }
}
finally {
    $env:CLAUDE_CODE_SESSION_ID = $savedSession
    $env:SZA_PASS_LEASE = $savedPassLease
    [Environment]::SetEnvironmentVariable($idVar, $savedId)
    [Environment]::SetEnvironmentVariable($nameVar, $savedName)
    [Environment]::SetEnvironmentVariable($leaseRootVar, $savedLeaseRoot)
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ("{0} cases, {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0) { exit 1 }
exit 0