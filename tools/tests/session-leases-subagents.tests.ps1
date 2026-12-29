#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-1472: ticket leases, android-device leases, build-order self check, and build queues keep sibling subagents
    of one session apart.

.DESCRIPTION
    Every case runs in-process over a scratch project and scratch portfolio root under one shared session id, with
    FileDO CLI disabled and an in-process stub adb so the suite finishes inside the fast tier (<= 5 s).

.NOTES
    Exit codes: 0 all cases passed; 1 a case failed.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$ticketLease = Join-Path $harness 'locks\ticket-lease.ps1'
$preamble = Join-Path $harness 'spec_catalog\spec-preamble.ps1'
$androidCli = Join-Path $harness 'devices\android-device.ps1'
$enterCode = Join-Path $harness 'locks\enter-code-lock.ps1'
$withdrawTicket = Join-Path $harness 'locks\withdraw-lock-ticket.ps1'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    try { & $Body; $script:passed++; Write-Host "  PASS  $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "  FAIL  $Name - $($_.Exception.Message)" -ForegroundColor Red }
}

function Invoke-Script([string]$Script, [hashtable]$ScriptArgs) {
    $global:LASTEXITCODE = 0
    $streams = & {
        Set-StrictMode -Off
        $ErrorActionPreference = 'Continue'
        & $Script @ScriptArgs
    } 2>&1 6>&1
    $code = $global:LASTEXITCODE
    $text = (@($streams) | ForEach-Object { "$_" }) -join "`n"
    $stdoutLines = @($streams | Where-Object { -not ($_ -is [System.Management.Automation.ErrorRecord]) -and -not ($_ -is [System.Management.Automation.InformationRecord]) } | ForEach-Object { "$_" })
    return [pscustomobject]@{ code = $code; text = $text; stdout = ($stdoutLines -join "`n") }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('subagent-leases-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolioRoot = Join-Path $scratch 'portfolio'
$projRoot = Join-Path $scratch 'proj'
$homeDir = Join-Path $scratch 'home'
New-Item -ItemType Directory -Path $portfolioRoot, (Join-Path $projRoot 'PLAN'), (Join-Path $projRoot 'temp'), $homeDir | Out-Null

$saved = @{}
$envNames = @(
    'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_PORTFOLIO_ROOT', 'SZA_TICKET_LEASE_ROOT',
    'SZA_TICKET_HOLDER', 'SZA_DEVICE_HOLDER', 'SZA_PASS_LEASE', 'SZA_SKIP_RELEASE_QUEUE',
    'SZA_BUILD_LOCK_HELD_BY', 'SZA_ANDROID_ADB', 'SZA_ANDROID_CLI', 'SZA_ANDROID_SKIP_START_SERVER',
    'SZA_AGENT_ID', 'FMS_AGENT_ID', 'CLAUDE_CODE_SESSION_ID', 'CODEX_SESSION_ID',
    'FILEDO_CLI_DISABLE', 'FILEDO_CLI_EXE', 'USERPROFILE'
)
foreach ($n in $envNames) { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }

function global:Invoke-StubAdb {
    param([Parameter(ValueFromRemainingArguments)][string[]]$AdbArgs)
    $global:LASTEXITCODE = 0
    $a = @($AdbArgs)
    if ($a.Count -eq 0 -or $a[0] -eq 'start-server') { return }
    if ($a[0] -eq 'devices') {
        Write-Output 'List of devices attached'
        Write-Output "SUBTESTSER1`tdevice"
        return
    }
    if ($a -contains 'getprop') { Write-Output '14'; return }
    if ($a -contains 'id') { Write-Output 'uid=2000(shell)'; return }
}

try {
    foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $null) }
    $env:SZA_PROJECT_ROOT = $projRoot
    $env:SZA_PORTFOLIO_ROOT = $portfolioRoot
    $env:SZA_SKIP_RELEASE_QUEUE = '1'
    $env:CLAUDE_CODE_SESSION_ID = 'subagent-shared-session'
    $env:SZA_ANDROID_ADB = 'function:Invoke-StubAdb'
    $env:SZA_ANDROID_CLI = 'off'
    $env:SZA_ANDROID_SKIP_START_SERVER = '1'
    $env:FILEDO_CLI_DISABLE = '1'
    $env:USERPROFILE = $homeDir

    $profileObj = [ordered]@{
        version     = '1'
        projectName = 'subagent-lease-test'
        envPrefix   = 'SZA'
        grammar     = [ordered]@{ specFilePattern = '^PLAN/S\d{4}_'; ticketIdPattern = '^S\d{4}$' }
        locks       = [ordered]@{
            domains   = @(
                [ordered]@{ name = 'Build.Phone'; type = 'Build'; rank = 1 }
                [ordered]@{ name = 'Code.Phone'; type = 'Code'; rank = 2 }
                [ordered]@{ name = 'Code.Scripts'; type = 'Code'; rank = 3 }
            )
            pathRules = @(
                [ordered]@{ pattern = '^PLAN/'; domain = $null }
                [ordered]@{ pattern = '^phone/'; domain = 'Code.Phone' }
                [ordered]@{ pattern = '^scripts/'; domain = 'Code.Scripts' }
            )
        }
        android     = [ordered]@{
            packageId     = 'com.example.sub'
            defaultModule = 'mobile'
            modules       = [ordered]@{ mobile = [ordered]@{ formFactor = 'phone'; mainActivity = 'com.example.sub.MainActivity'; flavors = @('standard') } }
        }
    }
    [IO.File]::WriteAllText((Join-Path $projRoot '.sza-profile.json'), ($profileObj | ConvertTo-Json -Depth 8))
    [IO.File]::WriteAllText((Join-Path $projRoot 'PLAN\S0001_demo.md'), "# S0001_demo`n`n**Status:** Draft`n")
    [IO.File]::WriteAllText((Join-Path $projRoot 'PLAN\spec-catalog.jsonl'),
        (@{ id = 'S0001'; name = 'demo'; status = 'Draft'; priority = 50; file = 'PLAN/S0001_demo.md'; created = '2026-12-29'; updated = '2026-12-29 10:00' } | ConvertTo-Json -Compress) + "`n")

    Push-Location -LiteralPath $projRoot

    Run-Case 'ticket-lease: invalid holder exits 1 without creating lease dir' {
        $r = Invoke-Script $ticketLease @{ Verb = 'Claim'; Id = 'S0001'; Holder = 'bad label!' }
        Assert-That ($r.code -eq 1 -and $r.text -match 'not a plain label') "exit $($r.code): $($r.text)"
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $projRoot 'temp\SPEC-TICKET.LEASES'))) 'lease dir was created'
    }

    Run-Case 'ticket-lease: two holders contend, same holder re-enters case-insensitively, unlabeled contends' {
        $cA = Invoke-Script $ticketLease @{ Verb = 'Claim'; Id = 'S0001'; Holder = 'subA'; Reason = 'work A'; Json = $true }
        $pA = $cA.stdout | ConvertFrom-Json
        Assert-That ($cA.code -eq 0 -and $pA.outcome -ceq 'claimed' -and $pA.holder -ceq 'subA') "claim A failed: $($cA.text)"

        $cRe = Invoke-Script $ticketLease @{ Verb = 'Claim'; Id = 'S0001'; Holder = 'SUBA'; Reason = 'work A'; Json = $true }
        $pRe = $cRe.stdout | ConvertFrom-Json
        Assert-That ($cRe.code -eq 0 -and $pRe.outcome -ceq 'already-mine') "re-claim A failed: $($cRe.text)"

        $cB = Invoke-Script $ticketLease @{ Verb = 'Claim'; Id = 'S0001'; Holder = 'subB'; Reason = 'work B'; Json = $true }
        $pB = $cB.stdout | ConvertFrom-Json
        Assert-That ($cB.code -eq 3 -and $pB.outcome -ceq 'claim-lost' -and $pB.heldByHolder -ceq 'subA') "claim B expected 3/subA, got $($cB.code): $($cB.text)"

        $cUn = Invoke-Script $ticketLease @{ Verb = 'Claim'; Id = 'S0001'; Reason = 'unlabeled'; Json = $true }
        $pUn = $cUn.stdout | ConvertFrom-Json
        Assert-That ($cUn.code -eq 3 -and $pUn.heldByHolder -ceq 'subA') "unlabeled claim expected 3/subA, got $($cUn.code): $($cUn.text)"
    }

    Run-Case 'ticket-lease: Status mine/holder, Release exit 4 across holders/unlabeled, own Release exit 0' {
        $stA = (@((Invoke-Script $ticketLease @{ Verb = 'Status'; Id = 'S0001'; Holder = 'subA'; Json = $true }).stdout | ConvertFrom-Json))[0]
        $stB = (@((Invoke-Script $ticketLease @{ Verb = 'Status'; Id = 'S0001'; Holder = 'subB'; Json = $true }).stdout | ConvertFrom-Json))[0]
        Assert-That ($stA.mine -eq $true -and $stA.holder -ceq 'subA') 'Status subA should be mine'
        Assert-That ($stB.mine -eq $false -and $stB.holder -ceq 'subA') 'Status subB should not be mine'

        $relB = Invoke-Script $ticketLease @{ Verb = 'Release'; Id = 'S0001'; Holder = 'subB'; Json = $true }
        Assert-That ($relB.code -eq 4 -and (($relB.stdout | ConvertFrom-Json).heldByHolder -ceq 'subA')) "Release subB expected 4: $($relB.text)"

        $relUn = Invoke-Script $ticketLease @{ Verb = 'Release'; Id = 'S0001'; Json = $true }
        Assert-That ($relUn.code -eq 4) "unlabeled Release expected 4: $($relUn.text)"

        $relA = Invoke-Script $ticketLease @{ Verb = 'Release'; Id = 'S0001'; Holder = 'subA'; Json = $true }
        Assert-That ($relA.code -eq 0 -and (($relA.stdout | ConvertFrom-Json).outcome -ceq 'released')) "Release subA expected 0: $($relA.text)"
    }

    Run-Case 'ticket-lease: SZA_TICKET_HOLDER fallback, SZA_PASS_LEASE isolation, and spec-preamble -Holder' {
        $env:SZA_TICKET_HOLDER = 'envSub'
        try {
            $cEnv = Invoke-Script $ticketLease @{ Verb = 'Claim'; Id = 'S0001'; Reason = 'env claim'; Json = $true }
            Assert-That ($cEnv.code -eq 0 -and (($cEnv.stdout | ConvertFrom-Json).holder -ceq 'envSub')) "env claim failed: $($cEnv.text)"
        }
        finally { $env:SZA_TICKET_HOLDER = $null }

        $preOther = Invoke-Script $preamble @{ Id = 'S0001'; Holder = 'otherSub'; NoDrift = $true; Json = $true }
        Assert-That ($preOther.code -eq 3) "preamble otherSub expected 3, got $($preOther.code): $($preOther.text)"

        $preSame = Invoke-Script $preamble @{ Id = 'S0001'; Holder = 'envSub'; NoDrift = $true; Json = $true }
        Assert-That ($preSame.code -eq 0) "preamble envSub expected 0, got $($preSame.code): $($preSame.text)"

        $null = Invoke-Script $ticketLease @{ Verb = 'Release'; Id = 'S0001'; Holder = 'envSub'; Json = $true }

        # Runner holds unlabeled reservation via SZA_PASS_LEASE; labeled subagent must not adopt it.
        $null = Invoke-Script $ticketLease @{ Verb = 'Claim'; Id = 'S0001'; Reason = 'runner reserve'; Json = $true }
        $env:SZA_PASS_LEASE = 'S0001:subagent-shared-session'
        try {
            $cLabeled = Invoke-Script $ticketLease @{ Verb = 'Claim'; Id = 'S0001'; Holder = 'sub1'; Json = $true }
            Assert-That ($cLabeled.code -eq 3) "labeled subagent adopted runner reservation: $($cLabeled.text)"
        }
        finally { $env:SZA_PASS_LEASE = $null }
        $null = Invoke-Script $ticketLease @{ Verb = 'Release'; Id = 'S0001'; Json = $true }
    }

    Run-Case 'android-device: invalid -Holder exits 1 and two holders isolate device leases' {
        $bad = Invoke-Script $androidCli @{ Verb = 'devices'; Holder = 'bad holder!'; Json = $true }
        Assert-That ($bad.code -eq 1 -and $bad.text -match 'not a plain label') "bad holder expected 1, got $($bad.code): $($bad.text)"

        $devLease = Join-Path $harness 'devices\device-lease.ps1'
        $cl = Invoke-Script $devLease @{ Verb = 'Claim'; Id = @('SUBTESTSER1'); Holder = 'devA'; Reason = 'subA test'; Json = $true }
        Assert-That ($cl.code -eq 0) "device claim A failed: $($cl.text)"

        $rB = Invoke-Script $androidCli @{ Verb = 'ready'; Claim = $true; StrictExit = $true; DeviceId = 'SUBTESTSER1'; Holder = 'devB'; Json = $true }
        Assert-That ($rB.code -eq 7 -and $rB.text -match 'device-leased' -and $rB.text -match 'devA') "android-device devB expected 7/device-leased/devA, got $($rB.code): $($rB.text)"

        $rA = Invoke-Script $androidCli @{ Verb = 'ready'; Claim = $true; KeepLease = $true; DeviceId = 'SUBTESTSER1'; Holder = 'devA'; Json = $true }
        Assert-That ($rA.code -ne 7 -or $rA.text -notmatch 'device-leased') "android-device devA was blocked by its own lease: $($rA.text)"

        $null = Invoke-Script $devLease @{ Verb = 'Release'; Id = @('SUBTESTSER1'); Holder = 'devA'; KeepRunning = $true; Json = $true }
    }

    . (Join-Path $harness 'locks\agent-lock.ps1')
    $parent = (Get-Process -Id $PID).Parent
    $selfProc = Get-Process -Id $PID
    Assert-That ($null -ne $parent) 'test requires a live parent process'
    $tempDir = Join-Path $projRoot 'temp'
    $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()

    function Write-TestLock([string]$Domain, [int]$HolderPid, [int64]$ProcStart, [string]$Session) {
        $body = [ordered]@{
            schema = 2; lockType = $Domain; pid = $HolderPid; procStart = $ProcStart; acquiredAt = $nowMs
            reason = "test $Domain"; host = $env:COMPUTERNAME; sessionId = $Session; transcriptPath = $null
        } | ConvertTo-Json -Compress
        [IO.File]::WriteAllText((Join-Path $tempDir "$($Domain.ToUpper()).LOCK"), $body)
    }

    Run-Case 'build-order: same-session sibling process blocks Code.Phone; same PID and inherited stamp pass' {
        Write-TestLock -Domain 'Build.Phone' -HolderPid $parent.Id -ProcStart $parent.StartTime.Ticks -Session 'subagent-shared-session'
        Assert-That ($null -ne (Get-AgentLockCompilingBuild -CodeDomains @('Code.Phone'))) 'sibling build did not block Code.Phone'

        $e = Invoke-Script $enterCode @{ Reason = 'edit under sibling build'; Domain = 'Code.Phone' }
        Assert-That ($e.code -eq 4 -and $e.text -match 'another process of this session') "enter-code-lock expected 4/same-session msg, got $($e.code): $($e.text)"

        $env:SZA_BUILD_LOCK_HELD_BY = "$($parent.Id):$($parent.StartTime.Ticks)"
        try { Assert-That ($null -eq (Get-AgentLockCompilingBuild -CodeDomains @('Code.Phone'))) 'inherited stamp was blocked' }
        finally { $env:SZA_BUILD_LOCK_HELD_BY = $null }

        Write-TestLock -Domain 'Build.Phone' -HolderPid $PID -ProcStart $selfProc.StartTime.Ticks -Session 'subagent-shared-session'
        Assert-That ($null -eq (Get-AgentLockCompilingBuild -CodeDomains @('Code.Phone'))) 'own PID build blocked itself'
        Remove-Item -LiteralPath (Join-Path $tempDir 'BUILD.PHONE.LOCK') -Force -ErrorAction SilentlyContinue
        Get-ChildItem -LiteralPath $tempDir -Recurse -Filter '*.json' -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    }

    Run-Case 'build queue: live sibling process ticket kept distinct, own reuses, dead sibling evicted, unnamed withdraw refused' {
        $qDir = Get-AgentLockQueueDir -Name 'Build.Phone'
        # Live sibling process ticket (parent PID)
        $sibTicketPath = Join-Path $qDir '0001__subagent-shared-session.json'
        $sibTicket = [ordered]@{
            schema = 1; seq = 1; lockType = 'Build.Phone'; sessionId = 'subagent-shared-session'
            host = $env:COMPUTERNAME; pid = $parent.Id; procStart = [long]$parent.StartTime.Ticks
            reason = 'sibling build'; enqueuedAt = $nowMs; lastSeenAt = $nowMs; transcriptPath = $null
        } | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($sibTicketPath, $sibTicket)

        $mine1 = New-AgentLockTicket -Name 'Build.Phone' -Reason 'my build'
        Assert-That ([int]$mine1.seq -ne 1) "my build reused live sibling ticket #1"
        Assert-That ((Get-Content -LiteralPath $sibTicketPath -Raw | ConvertFrom-Json).pid -eq $parent.Id) 'sibling ticket pid was overwritten'

        $mine2 = New-AgentLockTicket -Name 'Build.Phone' -Reason 'my build'
        Assert-That ([int]$mine2.seq -eq [int]$mine1.seq) "same process did not reuse its own ticket ($($mine1.seq) vs $($mine2.seq))"

        # Unnamed withdraw refuses while two reasons exist in Build.Phone queue
        $wRef = Invoke-Script $withdrawTicket @{ Name = 'Build.Phone' }
        Assert-That ($wRef.code -eq 3 -and $wRef.text -match 'queued under 2 reasons') "unnamed Build withdraw expected 3, got $($wRef.code): $($wRef.text)"

        # Acquire sweep drops own ticket and keeps live sibling ticket
        [void](Remove-AgentSessionTickets -Name 'Build.Phone' -SessionId 'subagent-shared-session' -Reason 'my build' -Acquiring)
        $afterSweep = @(Get-AgentLockQueue -Name 'Build.Phone')
        Assert-That ($afterSweep.Count -eq 1 -and [int]$afterSweep[0].seq -eq 1) "expected only sibling #1 left, got $($afterSweep.Count)"

        # Dead sibling build ticket of same session is evicted by Remove-StaleAgentLockTickets
        $deadPath = Join-Path $qDir '0009__subagent-shared-session.json'
        $deadTicket = [ordered]@{
            schema = 1; seq = 9; lockType = 'Build.Phone'; sessionId = 'subagent-shared-session'
            host = $env:COMPUTERNAME; pid = $parent.Id; procStart = 12345L
            reason = 'dead sibling'; enqueuedAt = $nowMs; transcriptPath = $null
        } | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($deadPath, $deadTicket)
        [void](Remove-StaleAgentLockTickets -Name 'Build.Phone')
        Assert-That (-not (Test-Path -LiteralPath $deadPath)) 'dead sibling build ticket of same session was not evicted'

        # Clean up named sibling ticket
        $wOk = Invoke-Script $withdrawTicket @{ Name = 'Build.Phone'; Reason = 'sibling build' }
        Assert-That ($wOk.code -eq 0 -and @(Get-AgentLockQueue -Name 'Build.Phone').Count -eq 0) "named Build withdraw failed: $($wOk.text)"
    }
}
finally {
    if (Get-Location | Where-Object { $_.Path -eq $projRoot }) { Pop-Location }
    foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    Remove-Item -Path Function:\Invoke-StubAdb -ErrorAction SilentlyContinue
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "session-leases-subagents: $passed/$run passed" -ForegroundColor $(if ($failed -eq 0) { 'Green' } else { 'Red' })
exit $(if ($failed -eq 0) { 0 } else { 1 })
