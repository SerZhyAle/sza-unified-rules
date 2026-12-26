#requires -Version 7.0
<# CANONR-1198, TASK-FLOW 0.89 section 64: domain-disjoint worker admission (portfolio/lib registry, domain-admission,
loop, rank, rank-cache, occupancy). A throwaway portfolio root and repository; live workers are state files that name
this process. Exit 0 on success, 1 on any failed case. #>
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$lib = Join-Path (Split-Path -Parent $PSScriptRoot) 'harness/portfolio/lib'
$scratch = [IO.Directory]::CreateTempSubdirectory('pq-domain-admission-').FullName
$priorRoot = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
$run = [IO.Directory]::CreateDirectory((Join-Path $env:SZA_PORTFOLIO_ROOT 'run')).FullName
$repoPath = [IO.Directory]::CreateDirectory((Join-Path $scratch 'demo')).FullName
$null = [IO.Directory]::CreateDirectory((Join-Path $repoPath 'PLAN'))
foreach ($f in @('paths', 'events', 'registry', 'rank', 'loop', 'agents', 'occupancy', 'resources')) { . (Join-Path $lib "$f.ps1") }

$script:failed = 0
$script:passed = 0
function Assert-Eq($Actual, $Expected, [string]$What) { if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; $script:passed++; Write-Host "PASS $Name" }
    catch { $script:failed++; Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red }
}

function New-Repo([hashtable]$More = @{}) {
    $r = [ordered]@{ key = 'demo'; path = $repoPath; enabled = $true; maxWorkers = 3 }
    foreach ($k in $More.Keys) { $r[$k] = $More[$k] }
    return [pscustomobject]$r
}
function Get-Problems($Repo, $Agent = $null, [int]$LockDomains = 2) {
    $doc = [ordered]@{ maxWorkers = 5; repos = @($Repo) }
    if ($null -ne $Agent) { $doc.agents = @($Agent) }
    return (@((Test-PqRegistry -Registry ([pscustomobject]$doc) -ProfileReader { $LockDomains }).errors | ForEach-Object { $_.name }) -join ',')
}
$selfProc = Get-SzaFileDoProcessStart -ProcessId $PID
$selfStart = $selfProc.Utc.ToString('o')
# Every live process of this suite is this one: asked once.
function Get-SzaFileDoProcessStart { param([int]$ProcessId) return $selfProc }
# One live worker of another slot; no -Fields writes the record of a worker older than 0.89.
function Set-Worker([int]$Slot, [string]$Ticket, [hashtable]$Fields = @{}) {
    $s = [ordered]@{ pid = $PID; startedAt = $selfStart; repository = 'demo'; ticket = $Ticket; agent = 'other' }
    foreach ($k in $Fields.Keys) { $s[$k] = $Fields[$k] }
    [IO.File]::WriteAllText((Join-Path $run "worker-$Slot.json"), ($s | ConvertTo-Json -Compress))
}
function Clear-Workers { foreach ($f in [IO.Directory]::GetFiles($run)) { [IO.File]::Delete($f) } }
$claimA = @{ domainMode = 'disjoint'; domains = @('Code.A'); buildDomains = @('Build.A') }
$memo = @{}
function Request-Slot1($Repo, [string]$Ticket, [switch]$NoHook, [switch]$NoClaim, [switch]$ReadOnly) {
    [IO.File]::WriteAllText((Join-Path $run 'worker-1.json'), (@{ pid = $PID; startedAt = $selfStart; repository = $null; ticket = $null } | ConvertTo-Json -Compress))
    $claim = if ($NoClaim) { $null } else { Get-PqTicketDomainClaim -Repo $Repo -TicketId $Ticket -SpecPath (Join-Path $repoPath "PLAN/$Ticket.md") -ReadOnly:$ReadOnly -Memo $memo }
    $ok = Request-PqWorkerAssignment -Slot 1 -Repo $Repo -Ticket $Ticket -Title '' -Agent 'claude' -AgentMax 9 -Claim $claim -HookEnforced:(-not $NoHook)
    $reason = if ($null -ne $script:PqAssignmentConflict) { $script:PqAssignmentConflict.reason } else { '' }
    return "$ok/$($script:PqAssignmentWhy)/$reason"
}
function Read-Slot1 {
    $s = Get-Content -Raw -LiteralPath (Join-Path $run 'worker-1.json') | ConvertFrom-Json
    if ($null -eq $s.PSObject.Properties['domainMode']) { return 'none' }
    return "$($s.domainMode)|$(@($s.domains) -join ',')|$(@($s.buildDomains) -join ',')"
}

try {
    $rank = 0
    $names = foreach ($n in @('Build.A', 'Build.B', 'Code.A', 'Code.B', 'Code.C')) { @{ name = $n; type = $n.Split('.')[0]; rank = ++$rank } }
    @{ locks = @{ domains = @($names); pathRules = @(@{ pattern = '^a/'; domain = 'Code.A' }, @{ pattern = '^b/'; domain = 'Code.B' }, @{ pattern = '^c/'; domain = 'Code.C' }) } } |
        ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $repoPath '.sza-profile.json')
    $specs = @{ T1 = '**Domains:** Code.A'; T2 = '**Domains:** Code.B'; T3 = 'no plan'; T4 = '**Domains:** none'; T5 = '**Domains:** Code.C' }
    foreach ($t in $specs.Keys) { Set-Content -LiteralPath (Join-Path $repoPath "PLAN/$t.md") -Value "# $t`n`n$($specs[$t])" }
    # A serial record that opts in: `concurrent` stays false, which is the case every consumer of the flag must get right.
    $domainRepo = New-Repo @{ concurrent = $false; concurrencyMode = 'domain' }
    $logRepo = New-Repo @{ concurrent = $true }

    Test-Case '1 registry: concurrencyMode and hookEnforced' {
        Assert-Eq (Get-Problems $domainRepo) '' 'domain mode allows maxWorkers without concurrent'
        Assert-Eq (Get-Problems $domainRepo -LockDomains 0) 'ConcurrentWithoutLockDomains' 'domain mode needs lock domains'
        Assert-Eq (Get-Problems (New-Repo @{ concurrencyMode = 'log-only' })) 'MaxWorkersRequiresConcurrent' 'log-only is no opt-in'
        foreach ($bad in @('Domain', 1, $true)) { Assert-Eq (Get-Problems (New-Repo @{ concurrent = $true; concurrencyMode = $bad })) 'ConcurrencyModeInvalid' "mode $bad" }
        $agent = @{ name = 'codex'; command = 'node'; model = 'm'; effort = 'e'; hookEnforced = 'yes' }
        Assert-Eq (Get-Problems $logRepo $agent) 'AgentHookEnforcedInvalid' 'hookEnforced type'
        $agent.hookEnforced = $true
        Assert-Eq (Get-Problems $logRepo $agent) '' 'hookEnforced true'
    }

    Test-Case '2 effective mode, worker limit and hook default' {
        $got = foreach ($r in @($domainRepo, $logRepo, (New-Repo), (New-Repo @{ concurrent = $true; concurrencyMode = 'serial' }), (New-Repo @{ concurrencyMode = 'log-only' }))) {
            "$(Get-PqRepoConcurrencyMode $r):$(Get-PqRepoWorkerLimit $r)"
        }
        Assert-Eq ($got -join ' ') 'domain:3 log-only:3 serial:1 serial:1 serial:1' 'mode and limit'
        $agents = @(@{ name = 'claude'; command = 'x' }, @{ name = 'gemini'; command = 'x' }, @{ name = 'zai'; command = 'claude' }, @{ name = 'g2'; command = 'C:\a b\agy.exe' },
            @{ name = 'codex'; command = 'node' }, @{ name = 'claude'; command = 'claude'; hookEnforced = $false }, @{ name = 'codex'; command = 'node'; hookEnforced = $true })
        Assert-Eq (@($agents | ForEach-Object { [int](Test-PqAgentHookEnforced $_) }) -join '') '1111001' 'hook enforcement'
    }

    Test-Case '3 domain mode: disjoint admitted with its claim, overlap refused' {
        Clear-Workers; Set-Worker 2 'X1' $claimA
        Assert-Eq (Request-Slot1 $domainRepo 'T2') 'True//' 'disjoint'
        Assert-Eq (Read-Slot1) 'disjoint|Code.B|Build.B' 'claim in worker-1.json'
        Update-PqWorkerSeen -Slot 1
        Set-PqWorkerPass -Slot 1 -Run 'r' -Pass 'p' -StatusBefore 'Approved' -Model 'm'
        Assert-Eq (Read-Slot1) 'disjoint|Code.B|Build.B' 'claim survives the heartbeat and the pass facts'
        Assert-Eq (Request-Slot1 $domainRepo 'T1') 'False/domainConflict/codeOverlap' 'overlap'
        Assert-Eq (Read-Slot1) 'none' 'a refusal writes no claim'
    }

    Test-Case '4 log-only: the same conflict is noted and the pass runs' {
        Clear-Workers; Set-Worker 2 'X1' $claimA
        Assert-Eq (Request-Slot1 $logRepo 'T1') 'True//codeOverlap' 'advisory'
        Assert-Eq (Request-Slot1 $logRepo 'T2') 'True//' 'no conflict, and the last one is forgotten'
        Assert-Eq (Request-Slot1 $logRepo 'T2' -NoClaim) 'True//candidateExclusive' 'a caller without a claim still runs'
    }

    Test-Case '5 exclusive: legacy worker, undeclared ticket, unknown claims' {
        Clear-Workers; Set-Worker 2 'X1'
        Assert-Eq (Request-Slot1 $domainRepo 'T2') 'False/domainConflict/activeExclusive' 'legacy worker'
        foreach ($f in @(@{ domains = @('Code.A'); domainMode = 'new-mode' }, @{ domains = @(); domainMode = 'disjoint' }, @{ domains = @('Code'); domainMode = 'disjoint' })) {
            Set-Worker 2 'X1' $f
            Assert-Eq (Request-Slot1 $domainRepo 'T2') 'False/domainConflict/activeExclusive' "claim $($f | ConvertTo-Json -Compress)"
        }
        Set-Worker 2 'X1' $claimA
        Assert-Eq (Request-Slot1 $domainRepo 'T3') 'False/domainConflict/candidateExclusive' 'a ticket without a plan'
        Clear-Workers
        Assert-Eq (Request-Slot1 $domainRepo 'T3') 'True//' 'a ticket without a plan alone'
        Assert-Eq (Read-Slot1) 'exclusive|Code|' 'its claim'
    }

    Test-Case '6 Build.<Name> pairs with Code.<Name> both ways' {
        $build = @{ domainMode = 'disjoint'; domains = @('Code.C'); buildDomains = @('Build.B') }
        Clear-Workers; Set-Worker 2 'X1' $build
        Assert-Eq (Request-Slot1 $domainRepo 'T2') 'False/domainConflict/buildOverlap' 'candidate code under an active build'
        $c = New-PqDomainClaim -Mode disjoint -Domains 'Code.C' -BuildDomains 'Build.A'
        $a = ConvertTo-PqActiveDomainClaim ([pscustomobject]$claimA) 2
        Assert-Eq (Get-PqDomainConflict -Claim $c -Active @($a)).reason 'buildOverlap' 'candidate build over active code'
    }

    Test-Case '7 a runtime without hooks stays solo or read-only' {
        Clear-Workers; Set-Worker 2 'X1' $claimA
        Assert-Eq (Request-Slot1 $domainRepo 'T2' -NoHook) 'False/domainConflict/candidateExclusive' 'beside another pass'
        Assert-Eq (Request-Slot1 $domainRepo 'T4' -NoHook) 'True//' 'a ticket that names no code'
        Assert-Eq (Read-Slot1) 'readonly||' 'its claim'
        Assert-Eq (Request-Slot1 $domainRepo 'T1' -NoHook -ReadOnly) 'True//' 'a cross-model audit'
        Clear-Workers
        Assert-Eq (Request-Slot1 $domainRepo 'T2' -NoHook) 'True//' 'alone'
        Assert-Eq (Read-Slot1) 'exclusive|Code|' 'and nothing may start beside it'
    }

    Test-Case '8 worker cap and lease come before domains; a serial repository keeps one worker' {
        Clear-Workers; Set-Worker 2 'X1' $claimA
        Assert-Eq (Request-Slot1 (New-Repo) 'T2') 'False/maxWorkers/' 'serial'
        Assert-Eq (Request-Slot1 $domainRepo 'X1') 'False/leased/' 'same ticket'
    }

    $registry = [pscustomobject]@{ repos = @($domainRepo); maxWorkers = 5; fill = 'depth'; queueOrder = 'rank'; rankCacheTtlSeconds = 60 }
    # Specs are found without a ledger here; the claim itself is resolved from the files above.
    function Get-PqTicketLevelInfo { param($RepoPath, $TicketId, $Snapshot) return [pscustomobject]@{ spec = (Join-Path $RepoPath "PLAN/$TicketId.md") } }
    $rows = @(foreach ($t in @('T1', 'T3', 'T2', 'T5')) { [pscustomobject]@{ repo = 'demo'; kind = 'ticket'; id = $t; line = 1; package = $null; text = $t } })
    $queue = [pscustomobject]@{ rows = $rows; held = @(); bad = @() }
    $heads = { param($Repo, $Ex, $ForceId) return @{ ok = $true; head = @{ id = $ForceId; status = 'Approved'; priority = 50; title = $ForceId }; payload = $null; why = $null } }

    Test-Case '9 fresh walk: busy domains are passed over inside the rank' {
        Clear-Workers; Set-Worker 2 'X1' $claimA
        $busyDomains = Get-PqBusyDomains -Registry $registry -ExceptSlot 1
        $filter = { param($k, $i, $head) Test-PqDomainAvailable -Repo $domainRepo -TicketId $i -Busy $busyDomains -Memo $memo }
        $plain = Get-PqRank -Registry $registry -Queue $queue -HeadProvider $heads -Slots 5
        Assert-Eq (@($plain.plan | ForEach-Object { $_.id }) -join ',') 'T1,T3,T2' 'three workers of a record whose concurrent is false'
        $r = Get-PqRank -Registry $registry -Queue $queue -HeadProvider $heads -Slots 5 -AvailabilityFilter $filter
        Assert-Eq (@($r.candidates | ForEach-Object { $_.id }) -join ',') 'T2,T5' 'candidates'
        Assert-Eq (@($r.availabilityRefused | ForEach-Object { "$($_.id)/$($_.kind)/$($_.resource)/$($_.why)" }) -join ' ') 'T1/domain/X1/domainConflict T3/domain/X1/domainConflict' 'refusals'
        $keys = { param($x) $d = @($x.events | Where-Object { $_.ev -ceq 'rank.result' })[0].d; "$($d.Keys -join ',')|$($d.excluded | ConvertTo-Json -Compress)" }
        Assert-Eq (& $keys $r) (& $keys $plain) 'rank.result d'
        Assert-Eq (Get-PqBusyDomains -Registry $registry -ExceptSlot 2).Count 0 'the own slot is not busy'
        Assert-Eq (Get-PqBusyDomains -Registry ([pscustomobject]@{ repos = @($logRepo) })).Count 0 'log-only filters nothing'
    }

    Test-Case '10 cached pick: a colliding head does not hide a disjoint ticket' {
        Clear-Workers; Set-Worker 2 'X1' $claimA
        $key = @{ modeKey = 'rank|depth|'; fingerprintHash = 'h' }
        $cands = @(foreach ($t in @('T1', 'T3', 'T2')) { [pscustomobject]@{ repo = 'demo'; id = $t; status = 'Approved' } })
        $null = Write-PqRankCache -Registry $registry -CacheKey $key -Rank @{ candidates = $cands }
        $busyDomains = Get-PqBusyDomains -Registry $registry -ExceptSlot 1
        $check = { param($c) $null -eq (Test-PqDomainAvailable -Repo $domainRepo -TicketId $c.id -Busy $busyDomains -Memo $memo) }
        $hit = Try-PqClaimFromRankCache -Registry $registry -CacheKey $key -Slot 1 -ResourceCheck $check
        Assert-Eq "$($hit.hit)/$(if ($hit.hit) { $hit.candidate.id })" 'True/T2' 'claimed from the cache beside a live worker'
    }

    Test-Case '11 the other readers of the flag follow the effective mode' {
        Clear-Workers
        [IO.File]::WriteAllText((Join-Path $run 'repo-demo.lock'), (@{ pid = $PID; startedAt = $selfStart } | ConvertTo-Json -Compress))
        Assert-Eq (@(Get-PqOccupiedRepos -Registry $registry -ReadOnly) -join ',') '' 'a repository lock does not occupy a domain-mode repository'
        Assert-Eq (@(Get-PqOccupiedRepos -Registry ([pscustomobject]@{ repos = @(New-Repo) }) -ReadOnly) -join ',') 'demo' 'it does occupy a serial one'
        $raw = foreach ($f in [IO.Directory]::GetFiles($lib, '*.ps1')) {
            if ([IO.Path]::GetFileName($f) -cne 'registry.ps1' -and [IO.File]::ReadAllText($f) -match "Value \S+ 'concurrent'") { [IO.Path]::GetFileName($f) }
        }
        Assert-Eq (@($raw) -join ',') '' 'files that read the raw flag'
        $loop = [IO.File]::ReadAllText((Join-Path $lib 'loop.ps1'))
        Assert-Eq ([regex]::Matches($loop, 'Try-PqClaimFromRankCache -Registry[^\r\n]*@cacheCheck').Count) ([regex]::Matches($loop, 'Try-PqClaimFromRankCache -Registry').Count) 'cache claims that check domains'
    }

    Test-Case '12 event names' {
        Assert-Eq (Test-PqEventName 'domain.drift') 'True' 'the advisory conflict is a catalogued event'
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $priorRoot
    [IO.Directory]::Delete($scratch, $true)
}
Write-Host "pq-domain-admission: $($script:passed) passed, $($script:failed) failed"
exit ([int]($script:failed -gt 0))
