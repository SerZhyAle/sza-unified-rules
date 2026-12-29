#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-1471: a code lock is held by (session, reason), so two agents of one session exclude each other.

.DESCRIPTION
    Every case runs in one process under one scratch project and one fake session id, which is exactly
    what two subagents of one session look like to the lock scripts.

.NOTES
    Exit codes: 0 all cases passed; 1 a case failed.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$harness = Join-Path (Split-Path -Parent $PSScriptRoot) 'harness'
$script:run = 0
$script:failed = 0

function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    try { & $Body; Write-Host "  PASS  $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "  FAIL  $Name - $($_.Exception.Message)" -ForegroundColor Red }
}
# `exit` inside a &-invoked script returns here, so the entry scripts are run without a child process.
function Invoke-Entry([string] $Script, [hashtable] $ScriptArgs) {
    $global:LASTEXITCODE = 0
    $out = & (Join-Path $harness "locks\$Script") @ScriptArgs *>&1 | Out-String
    return [pscustomobject]@{ code = $LASTEXITCODE; output = $out }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('lock-holder-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch | Out-Null
$saved = @{}
$names = 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'CLAUDE_CODE_SESSION_ID', 'CODEX_SESSION_ID', 'SZA_AGENT_ID', 'FMS_AGENT_ID'
foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }

try {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $null) }
    $env:SZA_PROJECT_ROOT = $scratch
    $env:CLAUDE_CODE_SESSION_ID = 'lock-holder-session'
    # One probe-bearing source file and a remover of this file, for the probe removal of a status exit.
    $profileBody = [ordered]@{
        version = '1'; projectName = 'lock-holder-test'; envPrefix = 'SZA'
        probes  = [ordered]@{ removeOnExit = $true; removeCommand = 'Remove-TestProbe -Id {Id}' }
    } | ConvertTo-Json -Depth 5
    [IO.File]::WriteAllText((Join-Path $scratch '.sza-profile.json'), $profileBody)
    $source = Join-Path $scratch 'src\A.kt'
    New-Item -ItemType Directory -Path (Split-Path -Parent $source) | Out-Null
    function Reset-Probe { [IO.File]::WriteAllLines($source, [string[]]@('fun f() {', '    Timber.d("S0001: probe")', '}')) }
    function Remove-TestProbe([string] $Id) {
        [IO.File]::WriteAllLines($source, [string[]]@(Get-Content -LiteralPath $source | Where-Object { $_ -notmatch ('"' + $Id + ':') }))
        $global:LASTEXITCODE = 0
    }
    . (Join-Path $harness 'spec_catalog\_lib.ps1')
    . (Join-Path $harness 'locks\agent-lock.ps1')
    $probeDomains = @(Resolve-CodeDomainsForPaths -Path 'src/A.kt')
    function Invoke-ProbeExit { @(& { Invoke-ProbeRemovalBatch -Id @('S0001') -NewStatus 'Archived' } 6>$null | Where-Object { $_ -is [hashtable] })[0] }

    $first = 'FILEDO-1924 engine'
    $second = "FILEDO-1980 sibling's scripts"

    function Get-Holder { $s = Get-AgentLockStatus -Name 'Code.Scripts'; if ($s.Exists) { [string]$s.Reason } else { '' } }

    Run-Case 'the same reason re-enters, ignoring case and spacing' {
        Assert-That ((Enter-AgentLock -Name 'Code' -Domains @('Code.Scripts') -Reason $first).Acquired) 'the first acquire failed'
        $r = Invoke-Entry 'enter-code-lock.ps1' @{ Reason = 'filedo-1924   ENGINE'; Domain = 'Code.Scripts' }
        Assert-That ($r.code -eq 0 -and $r.output -match 'already held') "exit $($r.code): $($r.output)"
    }

    Run-Case 'another reason of the same session queues instead of reusing the lock' {
        $r = Invoke-Entry 'enter-code-lock.ps1' @{ Reason = $second; Domain = 'Code.Scripts' }
        Assert-That ($r.code -eq 4) "exit $($r.code), expected 4: $($r.output)"
        Assert-That ($r.output -match 'another holder of this session') "the holder is not named: $($r.output)"
        Assert-That ((Get-Holder) -ceq $first) "the lock changed hands: $(Get-Holder)"
    }

    Run-Case 'an acquire keeps a polled sibling place and retires an abandoned one' {
        $queued = @(Get-AgentLockQueue -Name 'Code.Scripts' | Where-Object { $_.reason -ceq $second })
        Assert-That ($queued.Count -eq 1) "expected one queued ticket, found $($queued.Count)"
        $mine = New-AgentLockTicket -Name 'Code.Scripts' -Reason $first
        Assert-That ([int]$mine.seq -ne [int]$queued[0].seq) 'the holder was handed the sibling ticket'
        [void](Set-AgentTicketHeartbeat -Ticket $queued[0])
        [void](New-AgentLockTicket -Name 'Code.Scripts' -Reason 'abandoned step')
        [void](Remove-AgentSessionTickets -Name 'Code.Scripts' -SessionId 'lock-holder-session' -Reason $first -Acquiring)
        $left = @(Get-AgentLockQueue -Name 'Code.Scripts' | ForEach-Object { [string]$_.reason })
        Assert-That ($left.Count -eq 1 -and $left[0] -ceq $second) "wrong places left: $($left -join ' | ')"
    }

    Run-Case 'a release naming the other reason leaves the lock' {
        $r = Invoke-Entry 'exit-code-lock.ps1' @{ Reason = $second }
        Assert-That ((Get-Holder) -ceq $first) "released by a sibling: $($r.output)"
        Assert-That ($r.output -match 'left in place') "not reported: $($r.output)"
    }

    Run-Case 'withdraw without a reason is refused while two reasons are queued' {
        [void](New-AgentLockTicket -Name 'Code.Scripts' -Reason 'third')
        $r = Invoke-Entry 'withdraw-lock-ticket.ps1' @{ Name = 'Code.Scripts' }
        Assert-That ($r.code -eq 3) "exit $($r.code), expected 3: $($r.output)"
        Assert-That (@(Get-AgentLockQueue -Name 'Code.Scripts').Count -eq 2) 'a ticket was withdrawn'
        foreach ($reason in 'third', $second) { [void](Invoke-Entry 'withdraw-lock-ticket.ps1' @{ Name = 'Code.Scripts'; Reason = $reason }) }
        Assert-That (@(Get-AgentLockQueue -Name 'Code.Scripts').Count -eq 0) 'a named withdraw left a ticket'
    }

    Run-Case 'a release naming none keeps both locks while two reasons hold them' {
        $other = @(Resolve-AgentLockDomains -Name 'Code' | Where-Object { $_ -ne 'Code.Scripts' })[0]
        Assert-That ((Enter-AgentLock -Name 'Code' -Domains @($other) -Reason $second).Acquired) "could not take $other"
        $r = Invoke-Entry 'exit-code-lock.ps1' @{}
        Assert-That ((Get-AgentLockStatus -Name $other).Exists -and (Get-Holder) -ceq $first) "a lock was released: $($r.output)"
        Assert-That ($r.output -match [regex]::Escape("-Reason '$($second -replace "'", "''")'")) "no command for the holder: $($r.output)"
        $r = Invoke-Entry 'exit-code-lock.ps1' @{ Reason = $second }
        Assert-That (-not (Get-AgentLockStatus -Name $other).Exists) "the named release kept $($other): $($r.output)"
        Assert-That ((Get-Holder) -ceq $first) "the named release took the sibling lock: $($r.output)"
    }

    Run-Case 'a release naming none still releases while one reason holds' {
        $r = Invoke-Entry 'exit-code-lock.ps1' @{}
        Assert-That ((Get-Holder) -ceq '') "the lock stayed: $($r.output)"
    }

    Run-Case 'probe removal reuses a hold that names its ticket and leaves it held' {
        Reset-Probe
        Assert-That ((Enter-AgentLock -Name 'Code' -Domains $probeDomains -Reason 'S0001: edit').Acquired) 'could not hold the source'
        $verdict = Invoke-ProbeExit
        Assert-That ($null -eq $verdict['S0001']) "refused: $($verdict['S0001'])"
        Assert-That ((Get-Content -LiteralPath $source -Raw) -notmatch 'S0001') 'the probe stayed'
        Assert-That ([string](Get-AgentLockStatus -Name $probeDomains[0]).Reason -ceq 'S0001: edit') 'the caller lost its own hold'
        Exit-AgentLock -Name 'Code' -Domains $probeDomains -Reason 'S0001: edit'
    }

    Run-Case 'probe removal is refused under a sibling hold and leaves no queue place' {
        Reset-Probe
        Assert-That ((Enter-AgentLock -Name 'Code' -Domains $probeDomains -Reason 'S00012 sibling').Acquired) 'could not hold the source'
        $verdict = Invoke-ProbeExit
        Assert-That ([string]$verdict['S0001'] -match 'held by another holder') "not refused: $($verdict['S0001'])"
        Assert-That ((Get-Content -LiteralPath $source -Raw) -match 'S0001') 'the source was edited under a sibling lock'
        Assert-That (@(Get-AgentLockQueue -Name $probeDomains[0]).Count -eq 0) 'a queue place was left behind'
        Assert-That ((Get-AgentLockStatus -Name $probeDomains[0]).Exists) 'the sibling lock was released'
    }
}
finally {
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "lock-holder-reason: $($script:run - $script:failed)/$($script:run) passed" -ForegroundColor $(if ($script:failed -eq 0) { 'Green' } else { 'Red' })
exit $(if ($script:failed -eq 0) { 0 } else { 1 })
