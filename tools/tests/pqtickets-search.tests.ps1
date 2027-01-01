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

# Many questions over one connection: the command line would start a process for each.
function Invoke-Pipe([string]$Action, [hashtable]$Arguments) {
    if (-not $script:reader) {
        $pipe = [IO.Pipes.NamedPipeClientStream]::new('.', (Get-SzaTicketPipeName), [IO.Pipes.PipeDirection]::InOut)
        $pipe.Connect(3000)
        $script:writer = [IO.StreamWriter]::new($pipe, [Text.UTF8Encoding]::new($false))
        $script:reader = [IO.StreamReader]::new($pipe, [Text.UTF8Encoding]::new($false))
    }
    $script:writer.Write((@{ v = 1; id = 1; action = $Action; args = $Arguments } | ConvertTo-Json -Compress) + "`n")
    $script:writer.Flush()
    return $script:reader.ReadLine() | ConvertFrom-Json -Depth 20
}

# The ids of project delta a search returns, or the refusal.
function Find-Delta([hashtable]$Arguments) {
    $all = @{ project = 'delta'; limit = 100; maxBytes = 100000 }
    foreach ($name in $Arguments.Keys) { $all[$name] = $Arguments[$name] }
    $answer = Invoke-Pipe search $all
    if (-not $answer.ok) { return $answer.error.code }
    return (@($answer.data.tickets.id) | Sort-Object) -join ','
}

. (Join-Path $repo 'tools/harness/lib/ticket-engine.ps1')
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

    # CANONR-1525, the audit fixes: a project of its own, so the counts above stay as they are.
    $delta = Join-Path $work 'delta'
    Write-Text "$portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = $alpha }, @{ key = 'beta'; path = $beta }, @{ key = 'gamma'; path = "$work/gamma"; prefix = 'GAMMAX' }, @{ key = 'delta'; path = $delta; prefix = 'DELTAX' }) } | ConvertTo-Json -Depth 4)
    $row = { param($number, $status, $more) "{`"id`":`"DELTAX-000$number`",`"name`":`"t$number`",`"status`":`"$status`",`"file`":`"PLAN/DELTAX-000$($number)_t.md`",$more}" }
    Write-Text "$delta/PLAN/spec-catalog.jsonl" (@(
            & $row 1 'Draft' '"priority":90,"updated":"2026-12-31 10:00"'
            & $row 2 'Implemented' '"priority":5,"updated":"2026-12-01","formerIds":["S0100"]'
            & $row 3 'Draft' '"priority":5,"updated":"2026-12-01","origin":"DELTAX-0001","kind":"split"'
            & $row 4 'BlockByOtherTask' '"priority":5,"updated":"2026-12-01"'
            & $row 5 'Archived' '"priority":5,"updated":"2026-12-01"'
            & $row 6 'Implemented' '"priority":5,"updated":"2026-12-01","statusNote":"Blocker: DELTAX-0001"'
        ) -join "`n")
    $audit = "`n## Last Audit`n`n"
    Write-Text "$delta/PLAN/DELTAX-0001_t.md" "# t1`n**Complexity:** 5`n$audit**Date:** 2026-12-30`n**Verdict:** Implemented - the release run is left.`n`n### A note of 2027-01-05`n`nNothing was run.`n`n### Earlier run`n`n**Date:** 2026-12-28 | **Outcome:** Partial`n"
    Write-Text "$delta/PLAN/DELTAX-0002_t.md" "# t2`n**Complexity:** 35`nformerword`n$audit**Outcome:** Verified (by hand)`n"
    Write-Text "$delta/PLAN/DELTAX-0003_t.md" "# t3`n**Depends on:** S0100`n$audit**Date:** 2026-10-01 | **Outcome:** Partial`n`n### A later check`n`n**Date:** 2026-12-31`n**Outcome:** Verified`n"
    # A token outside section 10 is a mention; in it the list ends at the first word that is no id.
    Write-Text "$delta/PLAN/DELTAX-0004_t.md" "# t4`nBlocker: DELTAX-0003`n`n## 10. Blockers`n`n**Blocker:** DELTAX-0001 - see DELTAX-0005`n"
    Write-Text "$delta/PLAN/DELTAX-0005_t.md" "# t5`n## Blocked tickets`n`n- Blocks: DELTAX-0001 | since: 2026-12-01 | released: 2026-12-02 -> Draft`n"
    Write-Text "$delta/PLAN/DELTAX-0006_t.md" "# t6`n"
    Write-Text "$delta/PLAN/S0100_t/notes.md" "formerword`n"
    Write-Text "$delta/PLAN/DONE/100/FINDINGS.md" "numberedword`n"
    Write-Text "$delta/PLAN/DONE/Idea_Spec_v1.md" "looseword`n"
    Write-Text "$delta/PLAN/reports/study.md" "reportword`n"
    Write-Text "$delta/PLAN/notes/copy/.git" 'gitdir: elsewhere'
    Write-Text "$delta/PLAN/notes/copy/README.md" "copyword`n"
    [void][IO.Directory]::CreateDirectory("$delta/PLAN/DELTAX-0006_t")
    [IO.File]::WriteAllText("$delta/PLAN/DELTAX-0006_t/wide.txt", "wideword`n", [Text.Encoding]::Unicode)
    Write-Text "$delta/PLAN/DELTAX-0001_t/fix.patch" "patchword`n"
    Write-Text "$delta/PLAN/DELTAX-0001_t/big.log" ("startword`n" + ('x ' * 300000) + "endword`n")

    for ($i = 0; $i -lt 50 -and (Find-Delta @{ words = 'startword' }) -ne 'DELTAX-0001'; $i++) { Start-Sleep -Milliseconds 100 }
    Assert-That ((Find-Delta @{ words = 'startword' }) -eq 'DELTAX-0001' -and (Find-Delta @{ words = 'endword' }) -eq '') 'the start of a large text file'
    Assert-That ((Find-Delta @{ words = 'patchword' }) -eq 'DELTAX-0001') 'a .patch companion'
    Assert-That ((Find-Delta @{ words = 'wideword' }) -eq 'DELTAX-0006') 'a UTF-16 file'
    Assert-That ((Find-Delta @{ words = 'numberedword' }) -eq 'DELTAX-0002') 'a folder named by the old number'
    Assert-That ((Find-Delta @{ words = 'looseword' }) -ceq 'DONE/Idea_Spec_v1' -and (Find-Delta @{ words = 'reportword' }) -ceq 'reports/study' -and (Find-Delta @{ words = 'copyword' }) -eq '') 'documents outside the ledger, not those of a source copy'

    Assert-That ((Find-Delta @{ field = 'priority=90' }) -eq 'DELTAX-0001' -and (Find-Delta @{ field = 'status=Implemented' }) -eq 'DELTAX-0002,DELTAX-0006') 'a field of a ledger column'
    Assert-That ((Find-Delta @{ field = 'grade=5' }) -eq 'DELTAX-0001') 'a grade is a number, not a part of one'
    Assert-That ((Find-Delta @{ since = '2026-12-31T00:00' }) -eq 'DELTAX-0001' -and (Find-Delta @{ since = '31.12.2026' }) -eq 'bad-args') 'since is a date'
    $refused = @(@{ status = 'InProgress' }, @{ field = 'nonsense=1' }, @{ link = 'nonsense' }, @{ type = 'nonsense' }, @{ category = 'nonsense' }, @{ waits = 'nonsense' },
        @{ waits = 'delta:DELTAX-0999' }, @{ project = 'nonsense' }, @{ words = 'how to' }) | Where-Object { (Find-Delta $_) -ne 'bad-args' } | ForEach-Object { $_.Values }
    Assert-That (@($refused).Count -eq 0) "an unknown value is refused: $($refused -join ', ')"
    Assert-That ((Find-Delta @{ category = 'todo' }) -eq 'DELTAX-0001,DELTAX-0003' -and (Find-Delta @{ type = 'split' }) -eq 'DELTAX-0003') 'category of the scheme and type'

    Assert-That ((Invoke-Pipe get @{ id = 'delta:deltax-0001' }).data.id -ceq 'DELTAX-0001') 'an id in small letters'
    Assert-That ((Find-Delta @{ cites = 'delta:DELTAX-0002' }) -match 'DELTAX-0003' -and (Find-Delta @{ cites = 'delta:S0100' }) -match 'DELTAX-0003') 'cites by the present and the former id'
    Assert-That ((Find-Delta @{ waits = 'delta:DELTAX-0002' }) -eq 'DELTAX-0003' -and (Find-Delta @{ link = 'depends-on' }) -eq 'DELTAX-0002,DELTAX-0003') 'a former id in an edge'
    $once = (Invoke-Pipe search @{ words = 'formerword'; project = 'delta' }).data
    Assert-That ($once.total -eq 1 -and $once.tickets[0].id -eq 'DELTAX-0002') 'one ticket with files under a former id is listed once'
    Assert-That ((Find-Delta @{ waits = 'any' }) -eq 'DELTAX-0004') 'waits any leaves out closed tickets'

    $blockers = @((Invoke-Pipe now @{ id = 'delta:DELTAX-0004' }).data.blockers)
    $back = @((Invoke-Pipe now @{ id = 'delta:DELTAX-0001' }).data.blockers)
    Assert-That ($blockers.Count -eq 1 -and $blockers[0] -eq 'delta:DELTAX-0001 Draft' -and $back.Count -eq 0) "blockers by the harness grammar, none from a Blocks line: $($blockers -join '; ') / $($back -join '; ')"

    $audits = foreach ($n in 1, 2, 3) { (Invoke-Pipe now @{ id = "delta:DELTAX-000$n" }).data.lastAudit }
    Assert-That (($audits -join ' / ') -ceq '2026-12-30 Implemented / Verified / 2026-12-31 Verified') "the newest run of the audit: $($audits -join ' / ')"

    $tree = (Invoke-Pipe chain @{ id = 'delta:DELTAX-0001' }).data
    Assert-That ($tree.total.waitedForBy -eq 2 -and $tree.total.children -eq 1 -and $tree.children[0].ticket -eq 'delta:DELTAX-0003' -and $tree.children[0].relation -eq 'split-of' -and $tree.total.openChildren -eq 1 -and -not $tree.truncated) "chain totals and branches: $($tree | ConvertTo-Json -Compress -Depth 5)"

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
