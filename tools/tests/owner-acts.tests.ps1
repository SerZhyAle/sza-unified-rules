#requires -Version 7.0

<#
.SYNOPSIS
    Cases for tools/harness/portfolio/owner-acts.ps1 and lib/owner-act-class.ps1 (/spec-quiz --do).

.DESCRIPTION
    Runs over a throwaway repository and portfolio root; the real registry and ledgers are never read.
      1. A release, publication, money, account, permission or switch act is the owner's even when its text also
         names a test machine or says an agent may do it; so is an act nobody recognises.
      2. Reversible test-machine work is agent work; 'release build' is a build, not a release.
      3. Rows carry the tickets freed (transitively) and what still holds a waiting release; no ledger is written.
      4. A deferred ticket stays away until it or what it frees changes; a new ticket of the same sitting is offered.
      5. However many tickets wait, the owner rows stay under ten; every ticket is in exactly one, none is lost.
      6. An act dated in the future is not offered; a ticket with several acts is freed only by all of them.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$script_ = Join-Path $SourceRoot 'tools\harness\portfolio\owner-acts.ps1'
. (Join-Path $SourceRoot 'tools\harness\portfolio\lib\owner-act-class.ps1')

$run = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    try { & $Body; Write-Host "CASE  $Name ... PASS" }
    catch { $script:failed++; Write-Host "CASE  $Name ... FAIL: $($_.Exception.Message)" }
}

Run-Case 'owner acts never become agent work' {
    foreach ($text in @(
            'On the stage machine, publish the release; the agent may do this'
            'Run /release for the app on the emulator'
            'Push the v1 tag after the local build'
            'Upload the captured screenshots to the Microsoft Store listing'
            'Buy the certificate, then check on the emulator'
            'Sign in to Partner Center on STAGING'
            'Grant the permission on the test phone'
            'Turn on the External control switch on the stage VM'
            'Enable the setting, then capture on the emulator'
            'Reset the app on the emulator'
            'Think about it'
        )) {
        Assert-That ((Get-OwnerActClass $text).class -ceq 'owner') "agent class for: $text"
    }
}

Run-Case 'reversible test-machine work is agent work' {
    foreach ($text in @('Capture the help pictures on STAGING', 'Run the matrix on an emulator', 'Check the release build on the test phone', 'Exit with a back swipe on the emulator')) {
        Assert-That ((Get-OwnerActClass $text).class -ceq 'agent') "owner class for: $text"
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('owner-acts-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$savedRoot = $env:SZA_PORTFOLIO_ROOT
try {
    $repo = Join-Path $scratch 'alpha'
    $portfolio = Join-Path $scratch 'portfolio'
    New-Item -ItemType Directory -Path (Join-Path $repo 'PLAN'), $portfolio -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $repo '.sza-profile.json'), '{}')
    [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'), (@{ schemaVersion = '1.0'; repos = @(@{ key = 'alpha'; path = $repo; enabled = $true; rank = 1 }) } | ConvertTo-Json -Depth 5))
    $ledger = Join-Path $repo 'PLAN\spec-catalog.jsonl'
    function Set-Ledger([string] $FirstNote, [string] $SingleNote, [object[]] $Extra = @()) {
        $rows = @(
            @{ id = 'S0001'; name = 'walk'; status = 'BlockQuestions'; statusNote = $FirstNote }
            @{ id = 'S0002'; name = 'follow'; status = 'BlockByOtherTask'; statusNote = 'Blocker: S0001' }
            @{ id = 'S0003'; name = 'product-release'; status = 'BlockByOtherTask'; statusNote = 'Blocker: S0002, S0004' }
            @{ id = 'S0004'; name = 'single'; status = 'BlockQuestions'; statusNote = $SingleNote }
        ) + $Extra
        [IO.File]::WriteAllText($ledger, (($rows | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n")
    }
    function Invoke-Acts([string[]] $More) {
        # In this process (the script's `exit` returns here), so four runs stay within the fast tier.
        $splat = if ($More[0] -ceq '-Defer') { @{ Defer = $More[1] } } else { @{ Json = $true } }
        $out = & $script_ @splat 6>&1 | Out-String
        Assert-That ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE : $out"
        return $out
    }
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    Set-Ledger 'DO: Sign in to the console' 'DO: Capture on the emulator'
    $before = (Get-FileHash -LiteralPath $ledger).Hash
    $first = Invoke-Acts @('-Json') | ConvertFrom-Json

    Run-Case 'rows carry freed tickets and what still holds the release' {
        $row = @($first.owner)[0]
        Assert-That (($row.frees -join ',') -ceq 'alpha:S0001,alpha:S0002') "frees: $($row.frees -join ',')"
        Assert-That ($row.releases[0].release -ceq 'alpha:S0003' -and (@($row.releases[0].stillNeeds) -join ',') -ceq 'alpha:S0004') 'release holds'
        Assert-That (@($first.agent).Count -eq 1) 'one agent row'
        Assert-That ((Get-FileHash -LiteralPath $ledger).Hash -ceq $before) 'ledger written'
    }

    Run-Case 'later stays away until the ticket changes' {
        $null = Invoke-Acts @('-Defer', 'account')
        Set-Ledger 'DO: Sign in to the console' 'DO: Capture on the emulator and on STAGING'
        $unrelated = Invoke-Acts @('-Json') | ConvertFrom-Json
        Assert-That (@($unrelated.owner).Count -eq 0 -and $unrelated.deferred -eq 1) 'deferred row offered'
        Set-Ledger 'DO: Sign in to the console; a new fact' 'DO: Capture on the emulator'
        $changed = Invoke-Acts @('-Json') | ConvertFrom-Json
        Assert-That (@($changed.owner).Count -eq 1) 'a changed ticket stays hidden'
        Set-Ledger 'DO: Sign in to the console' 'DO: Capture on the emulator' @(@{ id = 'S0005'; name = 'new'; status = 'BlockQuestions'; statusNote = 'DO: Sign in to the account' })
        $new = Invoke-Acts @('-Json') | ConvertFrom-Json
        Assert-That ((@($new.owner)[0].tickets -join ',') -ceq 'alpha:S0005') 'a new ticket of a deferred sitting is hidden, or the old one is back'
    }

    Run-Case 'the owner list stays under ten rows and loses no ticket' {
        $words = @('Publish the post', 'Run /release; owner go 2026-12-20', 'Buy the plan', 'Sign in to the console', 'Grant the right', 'Turn on the option', 'Listen by ear', 'Wipe the disk', 'Think about it')
        $extra = @(foreach ($i in 0..44) { @{ id = 'S01{0:00}' -f $i; name = "t$i"; status = 'BlockQuestions'; statusNote = "DO: $($words[$i % 9]) number $i" } })
        Set-Ledger 'DO: Think' 'DO: Capture on the emulator' $extra
        $many = Invoke-Acts @('-Json') | ConvertFrom-Json
        $refs = @($many.owner | ForEach-Object { $_.tickets })
        Assert-That (@($many.owner).Count -eq 9) "rows: $(@($many.owner.key) -join ',')"
        Assert-That ($refs.Count -eq 46 -and @($refs | Sort-Object -Unique).Count -eq 46) "tickets: $($refs.Count)"
        Assert-That (-not @($many.owner | Where-Object { -not $_.why }).Count) 'a row without a reason'
    }

    Run-Case 'future acts wait and a half-done ticket is not called freed' {
        $extra = @(@{ id = 'S0005'; name = 'dated'; status = 'BlockQuestions'; statusNote = 'DO: On or after 2999-01-01 publish the post' }
            @{ id = 'S0006'; name = 'two'; status = 'BlockQuestions'; statusNote = 'DO: Listen by ear; DO: Capture on the emulator' })
        Set-Ledger 'DO: Listen by ear' 'DO: Think' $extra
        $got = Invoke-Acts @('-Json') | ConvertFrom-Json
        Assert-That ((@($got.notDue) -join ',') -ceq 'alpha:S0005' -and @($got.owner | ForEach-Object { $_.tickets }) -cnotcontains 'alpha:S0005') 'a future act is offered'
        $row = @($got.owner | Where-Object { $_.key -ceq 'physical' })[0]
        Assert-That ($row.tickets -ccontains 'alpha:S0006' -and $row.frees -cnotcontains 'alpha:S0006') "tickets $($row.tickets -join ',') frees $($row.frees -join ',')"
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $savedRoot
    if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}

Write-Host "owner-acts.tests: $($run - $failed)/$run passed"
exit ([int]($failed -gt 0))
