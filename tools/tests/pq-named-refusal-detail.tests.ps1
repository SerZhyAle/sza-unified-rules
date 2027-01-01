#requires -Version 7.0
<#
.SYNOPSIS
    Fast unit tests for CANONR-1595: named-ticket refusal detail propagation and formatting.

.DESCRIPTION
    Calls Resolve-PqHeadFromPayload, Get-PqPickerHead, Get-PqRank, and Get-PqNamedNotRunReason in-process
    with mock payloads (no subprocesses, no portfolio root writes). Covers:
      1. Resolve-PqHeadFromPayload preserves auto_skipped[].detail and leased_ids[] metadata (and handles missing fields).
      2. Get-PqPickerHead preserves detail and lease on direct cache hits, <any> hits, and <complete> hits.
      3. Get-PqRank -NamedTicket propagates detail and lease to result.named without altering rank.result event keys.
      4. Get-PqNamedNotRunReason formats not-before, leased, blocker-not-verified, blocker-cross-repo, and
         blocker-unresolvable with safe fallbacks when detail or lease metadata is absent.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$lib = Join-Path $SourceRoot 'tools\harness\portfolio\lib'
. (Join-Path $lib 'picker.ps1')
. (Join-Path $lib 'rank.ps1')

$sw = [Diagnostics.Stopwatch]::StartNew()
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$completePayload = [pscustomobject]@{
    scan_complete = $true
    selected      = [pscustomobject]@{ id = 'S0010'; name = 'head'; status = 'Draft'; priority = 80 }
    ranked        = @(
        [pscustomobject]@{ id = 'S0010'; name = 'head'; status = 'Draft'; priority = 80 },
        [pscustomobject]@{ id = 'S0011'; name = 'nb'; status = 'Approved'; priority = 70 },
        [pscustomobject]@{ id = 'S0012'; name = 'bnv'; status = 'Draft'; priority = 60 },
        [pscustomobject]@{ id = 'S0013'; name = 'bxr'; status = 'BlockByOtherTask'; priority = 50 },
        [pscustomobject]@{ id = 'S0014'; name = 'bun'; status = 'BlockByOtherTask'; priority = 40 },
        [pscustomobject]@{ id = 'S0015'; name = 'nodet'; status = 'Draft'; priority = 30 }
    )
    auto_skipped  = @(
        [pscustomobject]@{ id = 'S0011'; reason = 'not-before'; detail = 'Not before 2027-01-03' },
        [pscustomobject]@{ id = 'S0012'; reason = 'blocker-not-verified'; detail = 'Depends on S0001(Implemented, phases 1/2), S0002(Draft)' },
        [pscustomobject]@{ id = 'S0013'; reason = 'blocker-cross-repo'; detail = 'Depends on cross-repo beta:S0001, gamma:S0002' },
        [pscustomobject]@{ id = 'S0014'; reason = 'blocker-unresolvable'; detail = 'Status is BlockByOtherTask but no blocker is recorded' },
        [pscustomobject]@{ id = 'S0015'; reason = 'not-before' }
    )
    leased_ids    = @(
        [pscustomobject]@{ id = 'S0020'; sessionId = 'sess-42'; host = 'W25'; reason = 'run-spec-queue'; last_seen_minutes = 4.6 },
        'S0021'
    )
    excluded_ids  = @()
    malformed     = @()
    claim_lost    = @()
}

Run-Case 'Resolve-PqHeadFromPayload preserves detail and lease metadata and handles missing fields' {
    $nb = Resolve-PqHeadFromPayload -Payload $completePayload -ForceId 'S0011'
    Assert-That ($nb.ok -and $null -eq $nb.head -and $nb.why -ceq 'not-before') "unexpected why: $($nb.why)"
    Assert-That ($nb.detail -ceq 'Not before 2027-01-03' -and $null -eq $nb.lease) "unexpected detail: $($nb.detail)"

    $bnv = Resolve-PqHeadFromPayload -Payload $completePayload -ForceId 'S0012'
    Assert-That ($bnv.why -ceq 'blocker-not-verified' -and $bnv.detail -ceq 'Depends on S0001(Implemented, phases 1/2), S0002(Draft)') "bnv detail lost: $($bnv.detail)"

    $nodet = Resolve-PqHeadFromPayload -Payload $completePayload -ForceId 'S0015'
    Assert-That ($nodet.why -ceq 'not-before' -and $null -eq $nodet.detail) "missing detail should be null: $($nodet.detail)"

    $leased = Resolve-PqHeadFromPayload -Payload $completePayload -ForceId 'S0020'
    Assert-That ($leased.why -ceq 'leased' -and $null -ne $leased.lease) 'leased metadata missing'
    Assert-That ($leased.lease.sessionId -ceq 'sess-42' -and $leased.lease.host -ceq 'W25' -and $leased.lease.last_seen_minutes -eq 4.6) 'leased fields mismatch'

    $legacyLeased = Resolve-PqHeadFromPayload -Payload $completePayload -ForceId 'S0021'
    Assert-That ($legacyLeased.why -ceq 'leased' -and $null -eq $legacyLeased.lease) 'legacy string lease should yield null metadata'
}

Run-Case 'Get-PqPickerHead preserves detail and lease across direct, <any>, and <complete> cache paths' {
    $nonComplete = [pscustomobject]@{
        selected     = [pscustomobject]@{ id = 'S0010'; name = 'head'; status = 'Draft'; priority = 80 }
        ranked       = @([pscustomobject]@{ id = 'S0010' }, [pscustomobject]@{ id = 'S0011' })
        auto_skipped = @([pscustomobject]@{ id = 'S0011'; reason = 'not-before'; detail = 'Not before 2027-02-01' })
        leased_ids   = @([pscustomobject]@{ id = 'S0020'; sessionId = 'sess-9'; host = 'HW11'; reason = 'manual'; last_seen_minutes = 1.2 })
        excluded_ids = @()
        malformed    = @()
    }
    $directCache = @{ 'fake-repo|' = @{ ok = $true; ms = 1; payload = $nonComplete } }
    $r1 = Get-PqPickerHead -RepoPath 'fake-repo' -ForceId 'S0011' -Cache $directCache
    Assert-That ($r1.why -ceq 'not-before' -and $r1.detail -ceq 'Not before 2027-02-01') "direct cache detail: $($r1.detail)"
    $r2 = Get-PqPickerHead -RepoPath 'fake-repo' -ForceId 'S0020' -Cache $directCache
    Assert-That ($r2.why -ceq 'leased' -and $r2.lease.sessionId -ceq 'sess-9' -and $r2.lease.host -ceq 'HW11') 'direct cache lease lost'

    $anyCache = @{ 'fake-repo|<any>' = @{ ok = $true; ms = 1; payload = $nonComplete } }
    $r3 = Get-PqPickerHead -RepoPath 'fake-repo' -Exclude @('S0010') -ForceId 'S0011' -Cache $anyCache
    Assert-That ($r3.why -ceq 'not-before' -and $r3.detail -ceq 'Not before 2027-02-01') "<any> cache detail: $($r3.detail)"
    $r4 = Get-PqPickerHead -RepoPath 'fake-repo' -Exclude @('S0010') -ForceId 'S0020' -Cache $anyCache
    Assert-That ($r4.why -ceq 'leased' -and $r4.lease.last_seen_minutes -eq 1.2) '<any> cache lease lost'

    $completeCache = @{ 'fake-repo|<complete>' = @($completePayload) }
    $r5 = Get-PqPickerHead -RepoPath 'fake-repo' -Exclude @('S0010') -ForceId 'S0012' -Cache $completeCache
    Assert-That ($r5.why -ceq 'blocker-not-verified' -and $r5.detail -like 'Depends on S0001*') '<complete> cache detail lost'
}

Run-Case 'Get-PqRank -NamedTicket propagates detail and lease into named without changing rank.result keys' {
    $registry = [pscustomobject]@{
        maxWorkers = 1
        repos      = @([pscustomobject]@{ key = 'alpha'; path = 'fake-alpha'; enabled = $true; hold = $false; rank = 10; maxWorkers = 1 })
    }
    $provider = {
        param($Repo, $Exclude, $ForceId)
        return (Resolve-PqHeadFromPayload -Payload $completePayload -Exclude $Exclude -ForceId $ForceId)
    }

    $rankNb = Get-PqRank -Registry $registry -HeadProvider $provider -NamedTicket 'alpha:S0011'
    Assert-That ($rankNb.named.why -ceq 'not-before' -and $rankNb.named.detail -ceq 'Not before 2027-01-03') 'named detail lost in Get-PqRank'
    $ev = @($rankNb.events | Where-Object { $_.ev -ceq 'rank.result' })[0]
    Assert-That ((@($ev.d.Keys) -join ',') -ceq 'heads,excluded,autoSkipReasons,fill,ms,queueRows,queueBad,named,heldBypassed') "rank.result keys changed: $($ev.d.Keys -join ',')"
    $msgNb = Get-PqNamedNotRunReason -Rank $rankNb -Key 'alpha' -Id 'S0011'
    Assert-That ($msgNb -ceq 'held until 2027-01-03 (Not before)') "got '$msgNb'"

    $rankLease = Get-PqRank -Registry $registry -HeadProvider $provider -NamedTicket 'alpha:S0020'
    Assert-That ($rankLease.named.why -ceq 'leased' -and $null -ne $rankLease.named.lease) 'named lease lost in Get-PqRank'
    $msgLease = Get-PqNamedNotRunReason -Rank $rankLease -Key 'alpha' -Id 'S0020'
    Assert-That ($msgLease -ceq 'leased by sess-42 on W25, last seen 5 min ago') "got '$msgLease'"
}

Run-Case 'Get-PqNamedNotRunReason formats all refusal details and missing-detail fallbacks' {
    $mk = {
        param($Why, $Detail = $null, $Lease = $null)
        return @{ named = @{ repo = 'alpha'; id = 'S0001'; offered = $false; why = $Why; detail = $Detail; lease = $Lease } }
    }

    Assert-That ((Get-PqNamedNotRunReason -Rank (& $mk 'not-before' 'Not before 2027-01-03') -Key 'alpha' -Id 'S0001') -ceq 'held until 2027-01-03 (Not before)') 'not-before date'
    Assert-That ((Get-PqNamedNotRunReason -Rank (& $mk 'not-before' $null) -Key 'alpha' -Id 'S0001') -ceq 'the picker holds it (not-before)') 'not-before fallback'

    $m1 = Get-PqNamedNotRunReason -Rank (& $mk 'leased' $null @{ sessionId = 's1'; host = ''; reason = 'q'; last_seen_minutes = 0.2 }) -Key 'alpha' -Id 'S0001'
    Assert-That ($m1 -ceq 'leased by s1, last seen 0 min ago') "leased session-only got '$m1'"
    $m2 = Get-PqNamedNotRunReason -Rank (& $mk 'leased' $null @{ sessionId = 's1'; host = 'W25'; reason = ''; last_seen_minutes = $null }) -Key 'alpha' -Id 'S0001'
    Assert-That ($m2 -ceq 'leased by s1 on W25, last seen unknown') "leased no-minutes got '$m2'"
    $m3 = Get-PqNamedNotRunReason -Rank (& $mk 'leased' $null @{ sessionId = ''; host = ''; reason = 'run-spec-queue'; last_seen_minutes = 12 }) -Key 'alpha' -Id 'S0001'
    Assert-That ($m3 -ceq 'leased by run-spec-queue, last seen 12 min ago') "leased reason-holder got '$m3'"
    $m4 = Get-PqNamedNotRunReason -Rank (& $mk 'leased' $null @{ sessionId = ''; host = ''; reason = ''; last_seen_minutes = 7.4 }) -Key 'alpha' -Id 'S0001'
    Assert-That ($m4 -ceq 'leased by another session, last seen 7 min ago') "leased minutes-only got '$m4'"
    $m5 = Get-PqNamedNotRunReason -Rank (& $mk 'leased' $null $null) -Key 'alpha' -Id 'S0001'
    Assert-That ($m5 -ceq 'the ticket holds a live lease (another session or pass is working it)') "leased fallback got '$m5'"

    $b1 = Get-PqNamedNotRunReason -Rank (& $mk 'blocker-not-verified' 'Depends on S0001(Draft)') -Key 'alpha' -Id 'S0001'
    Assert-That ($b1 -ceq 'waits for 1 blocker: S0001(Draft)') "1 blocker got '$b1'"
    $b2 = Get-PqNamedNotRunReason -Rank (& $mk 'blocker-not-verified' 'Depends on S0001(Implemented, phases 1/2), S0002(Draft)') -Key 'alpha' -Id 'S0001'
    Assert-That ($b2 -ceq 'waits for 2 blockers: S0001(Implemented, phases 1/2), S0002(Draft)') "2 blockers got '$b2'"
    $b3 = Get-PqNamedNotRunReason -Rank (& $mk 'blocker-not-verified' $null) -Key 'alpha' -Id 'S0001'
    Assert-That ($b3 -ceq 'the picker holds it (blocker-not-verified)') "bnv fallback got '$b3'"

    $x1 = Get-PqNamedNotRunReason -Rank (& $mk 'blocker-cross-repo' 'Depends on cross-repo beta:S0001, gamma:S0002') -Key 'alpha' -Id 'S0001'
    Assert-That ($x1 -ceq 'waits for 2 cross-repo blockers: beta:S0001, gamma:S0002') "xrepo got '$x1'"
    $x2 = Get-PqNamedNotRunReason -Rank (& $mk 'blocker-cross-repo' $null) -Key 'alpha' -Id 'S0001'
    Assert-That ($x2 -ceq 'the picker holds it (blocker-cross-repo)') "xrepo fallback got '$x2'"

    $u1 = Get-PqNamedNotRunReason -Rank (& $mk 'blocker-unresolvable' 'Status is BlockByOtherTask but no blocker is recorded') -Key 'alpha' -Id 'S0001'
    Assert-That ($u1 -ceq 'blocker link is missing: Status is BlockByOtherTask but no blocker is recorded') "unresolvable got '$u1'"
    $u2 = Get-PqNamedNotRunReason -Rank (& $mk 'blocker-unresolvable' $null) -Key 'alpha' -Id 'S0001'
    Assert-That ($u2 -ceq 'the picker holds it (blocker-unresolvable)') "unresolvable fallback got '$u2'"
}

$sw.Stop()
Write-Host ("{0} case(s): {1} passed, {2} failed in {3:N2} s" -f $run, $passed, $failed, $sw.Elapsed.TotalSeconds)
if ($failed -gt 0) { exit 1 }
exit 0
