<#
.SYNOPSIS
    The skip reasons of pqtickets against today's picker over fixture projects (CANONR-1540).
.DESCRIPTION
    Serves a scratch portfolio whose projects hold tickets that wait, are gated, cached as skipped or held as idle. Every
    project is asked twice through Invoke-PqPicker, of the scripts and of the program, and the whole payloads must be equal.
    Then a ledger row, the statuses and a repository's own picker. Its pipe name comes from the scratch root, so a live program is not touched.
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$work = Join-Path $repo "temp/pqtickets-suite/next-skips-$PID"
. (Join-Path $PSScriptRoot 'lib/pqtickets-next-fixture.ps1')

$serve = $null
try {
    $script:dll = Build-App
    $today = Get-Date -Format 'yyyy-MM-dd'
    $deps = New-Project 'deps' @(
        @{ id = 'S0001'; status = 'Implemented'; more = @{ formerIds = @('S0901') } }
        @{ id = 'S0002'; status = 'BlockByOtherTask'; body = '**Depends on:** S0001' }
        @{ id = 'S0003'; status = 'BlockByOtherTask'; body = "**Depends on:** S0008, S0020`nS0404" }
        @{ id = 'S0004'; status = 'BlockByOtherTask'; body = "**Depends on:**`n- S0010`n- S0006" }
        @{ id = 'S0005'; status = 'BlockByOtherTask'; note = 'Blocker: S0010 and s0008' }
        @{ id = 'S0007'; status = 'BlockByOtherTask'; note = 'Blocker: other:S0010' }
        @{ id = 'S0008'; status = 'Implemented' }
        @{ id = 'S0009'; status = 'BlockByOtherTask'; body = 'Related: S0010' }
        @{ id = 'S0010'; status = 'Draft' }
        @{ id = 'S0011'; status = 'Draft'; body = "`n## 10. Links`n`n**Blocker:** S0010`n`n## 11. Other`n`nBlocker: S0008" }
        @{ id = 'S0012'; status = 'Draft'; body = "**Depends on:** S0001`nWait until: published" }
        @{ id = 'S0013'; status = 'Draft'; body = "**Depends on:** S0014`n**Wait until:** implemented" }
        @{ id = 'S0014'; status = 'BlockNeedUserTest' }
        @{ id = 'S0015'; status = 'Draft'; body = "**Depends on:** S0016`nWait until: published" }
        @{ id = 'S0016'; status = 'Verified'; more = @{ shipments = @(@{ version = '2026.1.1'; channel = 'x' }) } }
        @{ id = 'S0017'; status = 'Draft'; body = '**Depends on:** S0901, S0006, S0017' }
        @{ id = 'S0018'; status = 'Draft'; body = 'The text names `Blocker: S0010` as an example.' })
    Write-Text (Join-Path $deps 'PLAN/S0008_case/INDEX.md') "**Phases:** 1 / 2 done`n"
    Write-Text (Join-Path $deps 'PLAN/spec-catalog-archive.jsonl') '{"id":"S0006","name":"old","title":"Old","status":"Archived","priority":50,"file":"PLAN/S0006_old.md","updated":"2026-11-24"}'
    $null = New-Project 'dated' @(@{ id = 'S0001'; status = 'Draft'; body = '**Not before:** 2099-01-01' }, @{ id = 'S0002'; status = 'Draft'; body = 'Not before: 2020-01-01' },
        @{ id = 'S0003'; status = 'Draft'; pri = 60; body = "**Not before:** $today" })
    # The gates in the text, files that cannot be read.
    $texts = New-Project 'texts' @(
        @{ id = 'S0001'; status = 'Draft'; pri = 90; body = 'owner directive: the owner starts this one by hand' }
        @{ id = 'S0002'; status = 'Draft'; pri = 89; body = '**Tier:** 5 - epic' }
        @{ id = 'S0003'; status = 'Draft'; pri = 88; text = "---`ntier: 5`n---`n# S0003`n`n**Status:** Draft`n" }
        @{ id = 'S0004'; status = 'Draft'; pri = 87; name = 'talk-topic' }
        @{ id = 'S0005'; status = 'Draft'; pri = 86; body = '**Stage:** release-prep' }
        @{ id = 'S0006'; status = 'Draft'; pri = 85; body = '**Stage:** Release-Prep-Docs' }
        @{ id = 'S0007'; status = 'Draft'; pri = 84; body = '**Stage:** release-prep-docs' }
        @{ id = 'S0008'; status = 'Draft'; pri = 83; file = $false }
        @{ id = 'S0009'; status = 'Draft'; pri = 82; text = '' }
        @{ id = 'X0010'; status = 'Draft'; pri = 81 }
        @{ id = 'S0011'; status = 'Draft'; pri = 80; body = "## 1. Text`n`n**Stage:** release-prep" }
        @{ id = 'S0012'; status = 'Draft'; pri = 79; body = '**Stage:** after-release' })
    Write-Text (Join-Path $texts 'PLAN/release-prep.json') '{"open":false,"phase":"closed","docsAllowed":[{"id":"s0007"}]}'

    # The skip cache, and runs in a row without a move.
    $skips = New-Project 'skips' @(1..6 | ForEach-Object { @{ id = "S000$_"; status = 'Draft' } })
    Write-Text (Join-Path $skips 'temp/spec-next-skip-cache.json') (ConvertTo-Json -Compress -InputObject ([ordered]@{
                S0002 = @{ reason = 'owner said no' }; S0001 = @{ reason = 'blocker-not-verified: S9' }; S0003 = @{ reason = 'stage-release-prep'; expires = '2099-01-01T00:00:00' }
                S0004 = @{ reason = 'other'; expires = '2020-01-01T00:00:00' }; S0005 = @{ reason = 'other'; expires = 'never' }; S0099 = @{ reason = 'other' } }))
    $idle = New-Project 'idle' @(1..8 | ForEach-Object { @{ id = "S000$_"; status = 'Draft' } })
    $run = { param($id, $minute, $outcome, $moved = $false, $before = 'Draft', $after = 'Draft')
        [ordered]@{ id = $id; finishedAt = ('2026-12-20T10:{0:00}:07.1234567+01:00' -f $minute); outcome = $outcome; moved = $moved; statusBefore = $before; statusAfter = $after } | ConvertTo-Json -Compress }
    Write-Text (Join-Path $idle 'temp/spec-queue/runs-2.jsonl') ((@(
                & $run S0001 5 'ok'; & $run S0001 3 'timeout'                                   # held
                & $run S0002 1 'ok'; & $run S0002 2 'ok'; & $run S0002 3 'ok' $true              # moved since
                & $run S0003 1 'ok'; & $run S0003 2 'limit-hit'; & $run S0003 3 'no-progress'    # a neutral run between
                & $run S0004 1 'ok'; & $run S0004 2 'build-broken'; & $run S0004 3 'ok'          # another outcome between
                & $run S0005 1 'ok'; & $run S0005 2 'ok'                                         # the file is edited since
                & $run S0006 1 'ok'; & $run S0006 2 'x' $true 'Draft' 'BlockQuestions'; & $run S0006 3 'ok' $true 'Draft' 'BlockQuestions'; & $run S0006 4 'ok' $true 'Draft' 'BlockQuestions'
                '{"id":"S0007","outco'; & $run S0007 1 'ceiling-hit') -join "`n") + "`n")
    Write-Text (Join-Path $idle 'temp/spec-queue/runs-1.jsonl') ((& $run S0007 0 'timeout') + "`n")
    [IO.File]::SetLastWriteTime((Join-Path $idle 'PLAN/S0005_case.md'), [datetime]'2026-12-21T10:00:00')

    Write-Registry
    Set-PickMode 'program'
    $serve = Start-Serve
    Wait-Serve

    $p = Test-Same 'deps'
    Assert-That ((Get-Reasons $p) -ceq ('S0003=blocker-not-verified S0004=blocker-not-verified S0005=blocker-not-verified S0009=blocker-unresolvable ' +
            'S0011=blocker-not-verified S0012=blocker-not-verified S0013=blocker-not-verified')) "deps: $(Get-Reasons $p)"
    $p = Test-Same 'dated'
    Assert-That ((Get-Reasons $p) -ceq 'S0001=not-before') "dated: $(Get-Reasons $p)"
    $p = Test-Same 'texts'
    Assert-That ((@($p.malformed) -join ' ') -ceq 'S0008 S0009 X0010' -and $p.selected.id -ceq 'S0007') "texts: malformed $(@($p.malformed) -join ' '), head $($p.selected.id), $(Get-Reasons $p)"
    $p = Test-Same 'skips'
    Assert-That ((@($p.skip_cached_ids) -join ' ') -ceq 'S0002 S0005' -and (@($p.skip_cache_overridden_ids) -join ' ') -ceq 'S0001 S0003') "skips: $(@($p.skip_cached_ids) -join ' ') / $(@($p.skip_cache_overridden_ids) -join ' ')"
    $p = Test-Same 'idle'
    Assert-That ((Get-Reasons $p) -ceq 'S0001=idle-hold S0003=idle-hold S0006=idle-hold S0007=idle-hold') "idle: $(Get-Reasons $p)"

    # The other two readers of the dispatcher.
    $row = Get-PqTicketRecord -RepoPath $deps -Id 'S0006'
    Assert-That ($row.id -ceq 'S0006' -and $row.status -ceq 'Archived') 'record: a row of the archive'
    $map = Get-PqLedgerStatuses -RepoPath $deps
    Assert-That ($map.Count -eq 18 -and $map['S0006'] -ceq 'Archived' -and -not $map.ContainsKey('s0001')) "statuses: $($map.Count) ids, archive included"

    # TASK-FLOW rule 43: a picker of the repository itself is asked, never the program.
    $own = Join-Path $work 'own-picker.ps1'
    Write-Text $own '''{"selected":null,"own":true}'''
    $r = Invoke-PqPicker -RepoPath (Join-Path $work 'idle') -RankProjection -ScriptPath $own
    Assert-That ($r.ok -and $r.payload.own) 'a picker of the repository itself answers'
}
finally { Close-Suite $serve }
Write-Host "pqtickets-next-skips: $($script:cases) checks, $($script:failed) failed"
exit ([int]($script:failed -gt 0))
