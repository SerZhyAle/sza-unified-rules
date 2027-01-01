#requires -Version 7.0
<#
.SYNOPSIS
    Search, chain, now and the thin command of pqtickets over two fixture projects (CANONR-1538).
.DESCRIPTION
    Compiles the app with Roslyn into temp/pqtickets-suite (shared with the other ticket store suites), loads a scratch
    portfolio and asks it through the thin command, which starts the program itself. Its pipe name comes from that
    root, so a live program is not touched.
#>
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$app = Join-Path $repo 'tools/harness/portfolio/gui/tickets'
$build = Join-Path $repo 'temp/pqtickets-suite'
$work = Join-Path $build "search-$PID"
$script:failed = 0
$script:cases = 0

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

function Build-App {
    $sources = @([IO.Directory]::GetFiles($app, '*.cs')) + @([IO.Directory]::GetFiles("$app/data", '*.json')) | Sort-Object
    $text = ($sources | ForEach-Object { "$_ " + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($_))) }) -join "`n"
    $stamp = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text))).Substring(0, 16)
    $out = Join-Path $build $stamp
    $dll = Join-Path $out 'pqtickets.dll'
    if ([IO.File]::Exists($dll)) { return $dll }
    [void][IO.Directory]::CreateDirectory($out)
    $dotnet = "$env:ProgramFiles/dotnet"
    $newest = { param($dir, $filter) [IO.Directory]::GetDirectories($dir, $filter) | Sort-Object { [version]((Split-Path -Leaf $_) -replace '-.*') } | Select-Object -Last 1 }
    $sdk = & $newest "$dotnet/sdk" '*'
    $refs = & $newest "$dotnet/packs/Microsoft.NETCore.App.Ref" '10.*'
    $rsp = @('/nologo', '/noconfig', '/nostdlib+', '/target:exe', '/nullable:enable', '/langversion:latest', '/nowarn:1701,1702', "/out:`"$out/part.dll`"")
    $rsp += [IO.Directory]::GetFiles("$refs/ref/net10.0", '*.dll') | ForEach-Object { "/reference:`"$_`"" }
    $rsp += $sources | ForEach-Object { if ($_.EndsWith('.json')) { "/resource:`"$_`",$(Split-Path -Leaf $_)" } else { "`"$_`"" } }
    [IO.File]::WriteAllLines("$out/compile.rsp", [string[]]$rsp)
    $log = & dotnet "$sdk/Roslyn/bincore/csc.dll" "@$out/compile.rsp" 2>&1
    if ($LASTEXITCODE -ne 0) { $log | Select-Object -First 20 | Out-Host; throw 'compile failed' }
    [IO.File]::WriteAllText("$out/pqtickets.runtimeconfig.json", '{"runtimeOptions":{"tfm":"net10.0","framework":{"name":"Microsoft.NETCore.App","version":"10.0.0"}}}')
    [IO.File]::Move("$out/part.dll", $dll, $true)
    return $dll
}

function Write-Text([string]$Path, [string]$Text) {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function Invoke-Ask([string[]]$Arguments) {
    $out = & dotnet $script:dll @Arguments --json
    if (-not $out) { return $null }
    return ($out | Select-Object -Last 1) | ConvertFrom-Json
}

function Get-Ids($Answer) { return (@($Answer.tickets | ForEach-Object { "$($_.project):$($_.id)" }) | Sort-Object) -join ',' }

$saved = $env:SZA_PORTFOLIO_ROOT
try {
    $script:dll = Build-App
    $portfolio = Join-Path $work 'portfolio'
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $alpha = Join-Path $work 'alpha'
    $beta = Join-Path $work 'beta'
    Write-Text "$portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = $alpha }, @{ key = 'beta'; path = $beta }, @{ key = 'gamma'; path = "$work/gamma"; prefix = 'GAMMAX' }) } | ConvertTo-Json -Depth 4)
    Write-Text "$work/gamma/PLAN/spec-catalog.jsonl" '{"id":"GAMMAX-0001","name":"alone","status":"Draft","updated":"2026-12-02","file":"PLAN/GAMMAX-0001_alone.md"}'
    Write-Text "$work/gamma/PLAN/GAMMAX-0001_alone.md" "# alone`n"
    # yo and ye, a Russian case form, a loop of blockers across projects.
    $yo = [char]0x451
    $queue = -join [char[]](0x43E, 0x447, 0x435, 0x440, 0x435, 0x434, 0x44C)
    $queueOther = -join [char[]](0x43E, 0x447, 0x435, 0x440, 0x435, 0x434, 0x438)
    $still = -join [char[]](0x435, 0x449, $yo)
    $stillPlain = $still.Replace($yo, [char]0x435)
    $tree = -join [char[]](0x435, 0x43B, 0x43A, 0x430)
    $treeYo = -join [char[]]($yo, 0x43B, 0x43A, 0x430)
    Write-Text "$alpha/PLAN/spec-catalog.jsonl" (@(
            '{"id":"S0001","name":"first","status":"BlockByOtherTask","updated":"2026-12-01","statusNote":"Blocker: beta:S0002","file":"PLAN/S0001_first.md"}'
            '{"id":"S0003","name":"third","status":"Implemented","updated":"2026-11-01","file":"PLAN/S0003_third.md","shipments":[{"version":"1.2.3.4","date":"2026-11-02"}]}'
        ) -join "`n")
    Write-Text "$alpha/PLAN/S0001_first.md" "# first`n`nBlocker: beta:S0002`n$queue $still $treeYo DEVICE-EXCHANGE`n- [ ] **Step 1: open one**`nQ: which way?`n`n## Last Audit`n`n**Date:** 26-12-30 | **Outcome:** Partial`n"
    Write-Text "$alpha/PLAN/S0003_third.md" "# third`n`n$queue $stillPlain`n"
    Write-Text "$alpha/PLAN/S0003_third/notes.txt" "attachmentword`n"
    Write-Text "$alpha/PLAN/S0099_stray.md" "# stray`n`noutsideword`n"
    Write-Text "$beta/PLAN/spec-catalog.jsonl" '{"id":"S0002","name":"second","status":"Draft","updated":"2026-12-02","file":"PLAN/S0002_second.md"}'
    Write-Text "$beta/PLAN/S0002_second.md" "# second`n`nBlocker: alpha:S0001`n"
    Write-Text "$portfolio/runs.jsonl" "{`"repo`":`"alpha`",`"id`":`"S0001`",`"statusBefore`":`"Draft`",`"statusAfter`":`"Partial`",`"finishedAt`":`"2026-12-03T10:00:00`",`"outcome`":`"ok`"}`n"

    $null = & dotnet $script:dll load
    Assert-That ($LASTEXITCODE -eq 0) 'load'
    $first = Invoke-Ask search, attachmentword
    Assert-That ((Get-Ids $first) -eq 'alpha:S0003') "the command starts the program and finds a companion file: $($first | ConvertTo-Json -Compress -Depth 5)"
    for ($i = 0; $i -lt 50 -and -not (& dotnet $script:dll search outsideword --json | Out-String).Contains('S0099'); $i++) { Start-Sleep -Milliseconds 100 }
    Assert-That ((Get-Ids (Invoke-Ask search, outsideword)) -eq 'alpha:S0099') 'a ticket file outside the ledger'
    Assert-That ((Get-Ids (Invoke-Ask search, $still)) -eq 'alpha:S0001,alpha:S0003') 'yo in the question finds ye'
    Assert-That ((Get-Ids (Invoke-Ask search, $stillPlain)) -eq 'alpha:S0001,alpha:S0003') 'ye in the question finds yo'
    Assert-That ((Get-Ids (Invoke-Ask search, $tree)) -eq 'alpha:S0001') 'yo in the text is folded'
    Assert-That ((Get-Ids (Invoke-Ask search, $queueOther)) -eq 'alpha:S0001,alpha:S0003') 'another case form'
    Assert-That ((Get-Ids (Invoke-Ask search, $queue, --status, open, --cites, DEVICE-EXCHANGE, --waits, any, --project, alpha, --since, 2026-11-15)) -eq 'alpha:S0001') 'filters combine'
    Assert-That ((Get-Ids (Invoke-Ask search, 1.2.3.4)) -eq 'alpha:S0003') 'a release version'
    $small = Invoke-Ask search, $queue, --max-bytes, 300
    Assert-That ($small.total -eq 2 -and $small.shown -lt 2 -and ($small | ConvertTo-Json -Compress -Depth 5).Length -le 300) 'the size limit holds'
    $chain = Invoke-Ask chain, alpha:S0001
    Assert-That ($chain.waitsFor.Count -eq 1 -and $chain.waitsFor[0].ticket -eq 'beta:S0002' -and $chain.waitedForBy.Count -eq 1) "a loop ends: $($chain | ConvertTo-Json -Compress -Depth 5)"
    $now = Invoke-Ask now, alpha:S0001
    Assert-That ($now.status -eq 'BlockByOtherTask' -and $now.blockers[0] -eq 'beta:S0002 Draft' -and $now.openStepCount -eq 1 -and $now.openQuestions[0] -eq 'Q: which way?' -and $now.lastAudit -eq '26-12-30 Partial' -and $now.passes.Count -eq 1) "now: $($now | ConvertTo-Json -Compress)"
    Assert-That ([Text.Encoding]::UTF8.GetByteCount(($now | ConvertTo-Json -Compress)) -le 1536) 'now holds 1.5 KB'
    Assert-That ((Invoke-Ask get, alpha:S0003).status -eq 'Implemented') 'get'
    Assert-That ((Invoke-Ask now, GAMMAX-0001).ticket -eq 'gamma:GAMMAX-0001') 'an id alone finds its project by its prefix'
    $refused = & dotnet $script:dll now S0001 2>&1 | Out-String
    Assert-That ($LASTEXITCODE -eq 1 -and $refused -match 'use <key>:<id>') "an id without a prefix says what is missing: $refused"

    $null = & dotnet $script:dll stop
    $null = & dotnet $script:dll load
    $again = Invoke-Ask search, attachmentword
    $passes = (Invoke-Ask now, alpha:S0001).passes.Count
    Assert-That ($again.total -eq 1 -and $passes -eq 1) "a second load adds nothing: $($again.total), $passes"
}
finally {
    if ($script:dll) { $null = & dotnet $script:dll stop 2>&1 }
    $env:SZA_PORTFOLIO_ROOT = $saved
    Start-Sleep -Milliseconds 200
    if ([IO.Directory]::Exists($work)) { try { [IO.Directory]::Delete($work, $true) } catch { Write-Host "scratch left: $work" } }
}

if ($script:failed) { Write-Host "pqtickets-search: $($script:failed) of $($script:cases) cases FAILED" -ForegroundColor Red; exit 1 }
Write-Host "pqtickets-search: $($script:cases) cases passed" -ForegroundColor Green
exit 0
