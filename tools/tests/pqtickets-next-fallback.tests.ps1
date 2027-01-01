<#
.SYNOPSIS
    When the dispatcher asks the scripts and not pqtickets, and `pqtickets next --compare` (CANONR-1540).
.DESCRIPTION
    Over a scratch portfolio: pick mode files with the hook in place, release preparation open, a profile key the program
    does not know, a lease that may be dead, the program not running (a repository's own picker: pqtickets-next-skips); and the comparison
    command with equal answers, with a project that declines and with a picker that says something else.
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$work = Join-Path $repo "temp/pqtickets-suite/next-fallback-$PID"
. (Join-Path $PSScriptRoot 'lib/pqtickets-next-fixture.ps1')

$serve = $null
try {
    $script:dll = Build-App
    $today = Get-Date -Format 'yyyy-MM-dd'
    $i = 0
    $null = New-Project 'mixed' @(foreach ($s in 'Draft', 'Approved', 'Tactical', 'In Progress', 'Partial', 'Broken', 'BlockByOtherTask', 'Implemented', 'Verified', 'BlockNeedUserTest', 'BlockQuestions', 'BlockExternal') {
            $i++; @{ id = 'S{0:0000}' -f $i; status = $s } })
    $null = New-Project 'dated' @(@{ id = 'S0001'; status = 'Draft'; body = '**Not before:** 2099-01-01' }, @{ id = 'S0002'; status = 'Draft'; body = 'Not before: 2020-01-01' },
        @{ id = 'S0003'; status = 'Draft'; pri = 60; body = "**Not before:** $today" })
    # The cases in which the program must not answer.
    $prep = New-Project 'prep' @(@{ id = 'S0001'; status = 'Draft' })
    Write-Text (Join-Path $prep 'PLAN/release-prep.json') '{"open":true,"phase":"runs","openedAt":"2026-12-28 10:00"}'
    $null = New-Project 'newkey' @(@{ id = 'S0001'; status = 'Draft' }) '{"runner":{"orderByMood":true}}'
    $quiet = New-Project 'quiet' @(@{ id = 'S0001'; status = 'Draft' }, @{ id = 'S0002'; status = 'Draft' })
    New-Lease $quiet 'S0002' 500

    Write-Registry
    $serve = Start-Serve
    Wait-Serve

    # The comparison over all runs beside the cases below. The scripts remove the dead lease of `quiet` when they are asked,
    # so that project counts as compared or not by who came first.
    $info = [Diagnostics.ProcessStartInfo]::new('dotnet')
    foreach ($a in $script:dll, 'next', '--compare') { $info.ArgumentList.Add($a) }
    $info.RedirectStandardOutput = $true
    $all = [Diagnostics.Process]::Start($info)
    $allText = $all.StandardOutput.ReadToEndAsync()
    # A picker that says something else is a difference.
    Write-Text (Join-Path $work 'other/portfolio/picker-answers.ps1') ('while ($null -ne ($p = [Console]::In.ReadLine())) { [Console]::Out.WriteLine(''' +
        (@{ ok = $true; payload = @{ total = 3; eligible_count = 2; ranked = @(@{ id = 'S0002' }, @{ id = 'S0003' }); selected = @{ id = 'S0002' } } } | ConvertTo-Json -Depth 6 -Compress) + ''') }')
    $info.ArgumentList.Add('--project')
    $info.ArgumentList.Add('dated')
    $info.Environment['SZA_HARNESS_ROOT'] = Join-Path $work 'other'
    $other = [Diagnostics.Process]::Start($info)
    $otherText = $other.StandardOutput.ReadToEndAsync()

    # The hook is in place and every project is on the files: the program is not asked, the pick is today's.
    Test-FallBack 'mixed' 'no mode file'
    Set-PickMode 'files'
    Test-FallBack 'mixed' 'mode files'
    $no = Invoke-SzaTicketEngine -Action next -Arguments @{ project = 'mixed' }
    Assert-That ($no.supported -eq $false -and $no.reason -ceq 'mode') 'mode files: the program itself declines'
    Assert-That (-not [IO.File]::Exists((Join-Path $work 'pf/tickets/fallback.jsonl'))) 'mode files: no fall-back line'
    Set-PickMode 'program'

    # The scripts answer: preparation open, a key the program does not know, a lease that may be dead.
    Test-FallBack 'prep' 'release preparation open' 'release-prep'
    Test-FallBack 'newkey' 'unknown profile key' 'profile-key runner.orderByMood'
    Test-FallBack 'quiet' 'a lease that may be dead' 'lease-doubt'
    foreach ($child in $all, $other) { if (-not $child.WaitForExit(30000)) { $child.Kill($true) } }
    $text = $allText.Result
    Assert-That ($all.ExitCode -eq 0 -and $text -match '(?m)^TOTAL: [23] of 5 projects compared, 0 differences') "next --compare over all: exit $($all.ExitCode) ($($text.Substring([Math]::Max(0, $text.Length - 600))))"
    Assert-That ($text -match '(?m)^prep: not compared, the scripts answer: release-prep runs') 'next --compare names a project that declines'
    $text = $otherText.Result
    Assert-That ($other.ExitCode -eq 1 -and $text -match 'head: program \[S0003\], picker \[S0002\]' -and $text -match 'skipped: program \[S0001 not-before') "next --compare names a difference, exit $($other.ExitCode): $text"

    # Not running: the scripts again.
    $null = Invoke-SzaTicketEngine -Action stop
    Close-SzaTicketEngine
    $null = $serve.WaitForExit(5000)
    Test-FallBack 'mixed' 'program not running' 'the program does not answer'
}
finally { Close-Suite $serve }
Write-Host "pqtickets-next-fallback: $($script:cases) checks, $($script:failed) failed"
exit ([int]($script:failed -gt 0))
