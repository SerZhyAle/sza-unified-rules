<#
.SYNOPSIS
    "What is next" of pqtickets against today's picker over fixture projects (CANONR-1540).
.DESCRIPTION
    Serves a scratch portfolio whose projects hold the cases of the picker-eligibility, finish-release-order and
    portfolio-queue suites. Every project is asked twice through Invoke-PqPicker, of the scripts and of the program, and the
    whole payloads must be equal. Its pipe name comes from the scratch root, so a live program is not touched.
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$work = Join-Path $repo "temp/pqtickets-suite/next-$PID"
. (Join-Path $PSScriptRoot 'lib/pqtickets-next-fixture.ps1')

$serve = $null
try {
    $script:dll = Build-App

    # picker-eligibility: twelve statuses, finished work only, the night check.
    $i = 0
    $null = New-Project 'mixed' @(foreach ($s in 'Draft', 'Approved', 'Tactical', 'In Progress', 'Partial', 'Broken', 'BlockByOtherTask', 'Implemented', 'Verified', 'BlockNeedUserTest', 'BlockQuestions', 'BlockExternal') {
            $i++; @{ id = 'S{0:0000}' -f $i; status = $s } })
    $null = New-Project 'finished' @(@{ id = 'S0001'; status = 'Implemented' }, @{ id = 'S0002'; status = 'Verified' }, @{ id = 'S0003'; status = 'BlockNeedUserTest' })
    $null = New-Project 'empty' @()
    $night = New-Project 'night' @(@{ id = 'S0001'; status = 'Draft'; pri = 95 }, @{ id = 'S0002'; status = 'Draft'; pri = 80 }, @{ id = 'S0003'; status = 'Broken'; pri = 40 })
    Write-Text (Join-Path $night 'PLAN/RELEASE_QUEUE.md') "current-next-release: 1`n`n1`nS0001_case  26-12-28 10:00  Draft`nS0002_case  26-12-28 09:00  Draft`n2`nS0003_case  26-12-28 08:00  Broken`n"

    # finish-release-order: an id shape of its own, the release file, the packages of the ledger, priorities and ties.
    $alpha = New-Project 'alpha' @(
        @{ id = 'AA0001'; status = 'BlockByOtherTask'; note = 'Blocker: AA0002'; more = @{ source = 'owner'; kind = 'owner'; type = 'release' } }
        @{ id = 'AA0002'; status = 'Draft'; pri = 40 }
        @{ id = 'AA0003'; status = 'Draft'; updated = '2026-12-26 11:00' }
        @{ id = 'AA0004'; status = 'Draft'; updated = '2026-12-26 12:00'; more = @{ source = 'owner' } }
        @{ id = 'AA0005'; status = 'Draft'; pri = 80 }
        @{ id = 'AA0006'; status = 'Draft'; pri = 90; more = @{ package = '7'; packageOrder = 2 } }
        @{ id = 'AA0007'; status = 'Draft'; pri = 90; more = @{ package = '7'; packageOrder = 1 } }
        @{ id = 'AA0008'; status = 'Draft'; pri = 10 }
        @{ id = 'AA0009'; status = 'Draft'; pri = 10 }
        @{ id = 'OLD012'; status = 'Draft'; pri = 10 }) '{"version":"1","grammar":{"ticketIdPattern":"^AA\\d{4}$","legacyTicketIdPatterns":["^OLD\\d{3}$"]}}'
    Write-Text (Join-Path $alpha 'PLAN/RELEASE_QUEUE.md') ("current-next-release: 1`r`n`r`n## Release 2 - next`r`nAA0008_case  2026-12-26 10:00  Draft [idle 2 runs]`r`n" +
        "1`r`nAA0009_case  26-12-26  Draft [taken by x] [idle 1]`r`nOLD012_case  26-12-26 10:00  Draft`r`n--`r`nAA0005_case  26-12-26 10:00  Draft`r`n1 AA0002_case  26-12-26 10:00  Draft`r`nAA0008_case  26-12-26 10:00  Draft`r`n")

    # portfolio-queue: a sibling's lease.
    $leased = New-Project 'leased' @(@{ id = 'S0001'; status = 'Draft'; pri = 40 }, @{ id = 'S0002'; status = 'Draft'; pri = 80 }, @{ id = 'S0003'; status = 'Draft'; pri = 60 })
    New-Lease $leased 'S0002' 3
    $taken = New-Project 'taken' @(@{ id = 'S0001'; status = 'Draft' })
    New-Lease $taken 'S0001' 3

    Write-Registry
    Set-PickMode 'program'
    Write-Text (Join-Path $work 'pf/nightly.json') '{"version":1,"rows":{"night":{"state":"red","at":"2026-12-28T01:00:00Z","redSince":"2026-12-28T01:00:00Z","ticket":"S0003"}}}'
    $serve = Start-Serve
    Wait-Serve

    $p = Test-Same 'mixed'
    Assert-That ($p.eligible_count -eq 7 -and $p.total -eq 12 -and (Get-Reasons $p) -ceq 'S0007=blocker-unresolvable') "mixed: seven of twelve, the blocked one skipped ($(Get-Reasons $p))"
    $p = Test-Same 'mixed' @('S0006', 'S0001,s0002') 'excluded ids'
    Assert-That (@($p.ranked).Count -eq 4 -and @($p.excluded_ids).Count -eq 3) 'excluded ids leave the order'
    $p = Test-Same 'finished'
    Assert-That ($p.selected_none_reason -ceq 'queue-exhausted') 'finished: nothing to do'
    $null = Test-Same 'empty'
    $p = Test-Same 'night'
    Assert-That ($p.selected.id -ceq 'S0003') "night: the ticket of the red check is first ($($p.selected.id))"
    $p = Test-Same 'alpha'
    Assert-That ((@($p.ranked.id) -join ' ') -ceq 'AA0009 OLD012 AA0002 AA0008 AA0007 AA0006 AA0005 AA0004 AA0003 AA0001') "alpha: $(@($p.ranked.id) -join ' ')"
    $p = Test-Same 'leased'
    Assert-That ($p.leased_ids[0].id -ceq 'S0002' -and $p.selected.id -ceq 'S0003') "leased: head $($p.selected.id)"
    $p = Test-Same 'taken'
    Assert-That ($p.selected_none_reason -ceq 'all-leased') "taken: $($p.selected_none_reason)"

    # A file is seen at the next question: nothing is answered from a copy.
    [IO.File]::AppendAllText((Join-Path $leased 'PLAN/S0003_case.md'), "**Not before:** 2099-01-01`n")
    New-Lease $leased 'S0001' 1
    $p = Test-Same 'leased' @() 'changed files'
    Assert-That ($null -eq $p.selected -and $p.selected_none_reason -ceq 'no-candidate') 'changed files: read at the question'
}
finally { Close-Suite $serve }
Write-Host "pqtickets-next: $($script:cases) checks, $($script:failed) failed"
exit ([int]($script:failed -gt 0))
