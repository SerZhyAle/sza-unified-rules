#requires -Version 7.0
<#
.SYNOPSIS
    pqtickets scheme check, activate, back and show, and fields and link types taken from the registries (CANONR-1552).
.DESCRIPTION
    Compiles the app with Roslyn into temp/pqtickets-suite (shared with the other ticket store suites) and runs it over a
    scratch portfolio and a scratch contracts catalog. A status, a field and a link type are added by data files only.
#>
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$app = Join-Path $repo 'tools/harness/portfolio/gui/tickets'
$build = Join-Path $repo 'temp/pqtickets-suite'
$work = Join-Path $build "scheme-$PID"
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

function Invoke-App([string[]]$Arguments) {
    $out = (& dotnet $script:dll @Arguments 2>&1 | Out-String)
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = $out }
}

function Invoke-Ask([string[]]$Arguments) {
    $out = & dotnet $script:dll @Arguments --json
    if (-not $out) { return $null }
    return ($out | Select-Object -Last 1) | ConvertFrom-Json
}

# One folder of a catalog: the scheme, its history copy and the three registries.
function Write-Scheme([string]$Folder, $Scheme, $Fields, $Links) {
    $json = $Scheme | ConvertTo-Json -Depth 8
    Write-Text "$Folder/canon-ticket.scheme.json" $json
    Write-Text "$Folder/history/canon-ticket@$($Scheme.version).json" $json
    Write-Text "$Folder/fields.registry.json" (@{ format = 'sza-field-registry'; schemaVersion = 1; version = '1.0'; fields = $Fields } | ConvertTo-Json -Depth 6)
    Write-Text "$Folder/links.registry.json" (@{ format = 'sza-link-registry'; schemaVersion = 1; version = '1.0'; links = $Links } | ConvertTo-Json -Depth 6)
    Write-Text "$Folder/gates.registry.json" (@{ format = 'sza-gate-registry'; schemaVersion = 1; version = '1.0'; gates = @(@{ id = 'audit-recorded' }) } | ConvertTo-Json -Depth 4)
}

function New-Scheme([string]$Version) {
    return [ordered]@{
        format = 'sza-workflow-scheme'; schemaVersion = 1; id = 'canon-ticket'; version = $Version
        contract = @{ id = 'TASK-FLOW'; version = '0.103' }; transitionPolicy = 'open'
        categories = @('todo', 'in-work', 'waiting', 'done', 'removed')
        statuses = @(
            @{ id = 'Draft'; category = 'todo'; queued = $true; guidance = 'Capture only.' }
            @{ id = 'In Progress'; category = 'in-work'; queued = $true }
            @{ id = 'BlockQuestions'; category = 'waiting'; waitsFor = 'owner' }
            @{ id = 'Implemented'; category = 'done'; releaseReady = $true }
            @{ id = 'Archived'; category = 'removed' }
        )
        sets = @{ active = @('Draft', 'In Progress'); queued = @('Draft', 'In Progress'); releaseReady = @('Implemented') }
        transitions = @(
            @{ id = 'park'; from = '*'; to = 'BlockQuestions'; requires = @(@{ kind = 'note' }) }
            @{ id = 'implement'; from = '*'; to = 'Implemented'; requires = @(@{ kind = 'gate'; gate = 'audit-recorded' }) }
        )
    }
}

$saved = $env:SZA_PORTFOLIO_ROOT
$savedCatalog = $env:SZA_CONTRACTS_ROOT
try {
    $script:dll = Build-App
    $portfolio = Join-Path $work 'portfolio'
    $catalog = Join-Path $work 'catalog'
    $published = "$catalog/task-flow/scheme"
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $alpha = Join-Path $work 'alpha'
    Write-Text "$portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = $alpha }) } | ConvertTo-Json -Depth 4)

    # The published catalog of this machine, when there is one: the real files pass the program's own checks.
    $real = 'P:/Contracts/task-flow/scheme/canon-ticket.scheme.json'
    if ([IO.File]::Exists($real)) {
        $env:SZA_CONTRACTS_ROOT = 'P:/Contracts'
        $answer = Invoke-App scheme, check, $real
        Assert-That ($answer.Code -eq 0) "the published scheme passes: $($answer.Text)"
    }
    $env:SZA_CONTRACTS_ROOT = $catalog

    $fields = @(@{ id = 'status'; type = 'text' }, @{ id = 'grade'; type = 'grade'; labels = @('Complexity') })
    $links = @(
        @{ id = 'blocked-by'; out = 'is blocked by'; in = 'blocks'; patterns = @('(?:^|[ ;,.*-])Blocker:[ \t]*([^;\n]*)') }
    )
    Write-Text "$catalog/task-flow/README.md" "# TASK-FLOW`n`nversion: 0.103`n"
    Write-Scheme $published (New-Scheme '1.0') $fields $links

    Write-Text "$alpha/PLAN/spec-catalog.jsonl" (@(
            '{"id":"S0001","name":"first","status":"Draft","updated":"2026-12-01","file":"PLAN/S0001_first.md"}'
            '{"id":"S0002","name":"second","status":"BlockQuestions","updated":"2026-12-02","file":"PLAN/S0002_second.md"}'
            '{"id":"S0003","name":"third","status":"Implemented","updated":"2026-12-03","file":"PLAN/S0003_third.md"}'
        ) -join "`n")
    Write-Text "$alpha/PLAN/S0001_first.md" "# first`n`n**Complexity:** 30`n**Color:** red`n`nHelps: S0003`n"
    Write-Text "$alpha/PLAN/S0002_second.md" "# second`n"
    Write-Text "$alpha/PLAN/S0003_third.md" "# third`n"
    $now = [DateTime]::Now.ToString('s')
    Write-Text "$portfolio/runs.jsonl" ((@(
                "{`"repo`":`"alpha`",`"id`":`"S0001`",`"statusBefore`":`"Draft`",`"statusAfter`":`"In Progress`",`"finishedAt`":`"$now`"}"
                "{`"repo`":`"alpha`",`"id`":`"S0002`",`"statusBefore`":`"In Progress`",`"statusAfter`":`"BlockQuestions`",`"finishedAt`":`"$now`"}"
                "{`"repo`":`"alpha`",`"id`":`"S0003`",`"statusBefore`":`"Draft`",`"statusAfter`":`"Implemented`",`"finishedAt`":`"2020-01-01T00:00:00`"}"
            ) -join "`n") + "`n")

    Assert-That ((Invoke-App load).Code -eq 0) 'load'
    $before = Invoke-App find, --project, alpha, --id, S0001
    Assert-That ($before.Text.Contains('"Color":"red"') -and -not $before.Text.Contains('helps')) "before the registries know them: $($before.Text)"

    # One status, one field and one link type, by data files only.
    $next = New-Scheme '1.1'
    $next.statuses += @{ id = 'Parked'; category = 'waiting'; waitsFor = 'owner'; guidance = 'Set aside.' }
    $moreFields = $fields + @(@{ id = 'color'; type = 'text'; labels = @('Color'); indexed = $true })
    $moreLinks = $links + @(@{ id = 'helps'; out = 'helps'; in = 'is helped by'; patterns = @('^Helps:[ \t]*(.*)$') })
    # Published in the catalog: the project keeps 1.0 until it is activated.
    Write-Scheme $published $next $moreFields $moreLinks
    Assert-That ((Invoke-App load).Code -eq 0) 'load after the publication'
    $pointer = [IO.File]::ReadAllText("$portfolio/tickets/scheme.json")
    Assert-That ($pointer.Contains('canon-ticket@1.0.json') -and -not $pointer.Contains('@1.1')) "a publication alone moves no project: $pointer"
    $check = Invoke-Ask scheme, check, "$published/canon-ticket.scheme.json"
    Assert-That ($check.accepted -and $check.replay.rows -eq 3 -and $check.replay.resolved -eq 3 -and $check.replay.open -eq 2 -and $check.replay.moves -eq 2) "replay: $($check | ConvertTo-Json -Compress -Depth 6)"

    # The pointer waits for a move in progress: the lock every ledger writer takes.
    $hash = [BitConverter]::ToString([Security.Cryptography.MD5]::HashData([Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($alpha).ToLowerInvariant()))).Replace('-', '')
    $lock = [Threading.Mutex]::new($false, "Global\FMS-SpecCatalog-$hash")
    [void]$lock.WaitOne()
    try {
        $held = Start-Process dotnet -ArgumentList "`"$script:dll`" scheme activate `"$published/canon-ticket.scheme.json`" --project alpha" -PassThru -WindowStyle Hidden
        Assert-That (-not $held.WaitForExit(600) -and [IO.File]::ReadAllText("$portfolio/tickets/scheme.json") -eq $pointer) 'no switch during a move'
    }
    finally { $lock.ReleaseMutex(); $lock.Dispose() }
    Assert-That ($held.WaitForExit(20000) -and $held.ExitCode -eq 0 -and [IO.File]::ReadAllText("$portfolio/tickets/scheme.json").Contains('canon-ticket@1.1.json')) 'activate after the move'

    Write-Text "$alpha/PLAN/spec-catalog.jsonl" ([IO.File]::ReadAllText("$alpha/PLAN/spec-catalog.jsonl") + "`n" + '{"id":"S0004","name":"fourth","status":"Parked","updated":"2026-12-04","file":"PLAN/S0004_fourth.md"}')
    Write-Text "$alpha/PLAN/S0004_fourth.md" "# fourth`n"
    Assert-That ((Invoke-App load).Code -eq 0) 'load with the new version'
    $after = Invoke-App find, --project, alpha, --id, S0001
    Assert-That ($after.Text.Contains('"color":"red"') -and $after.Text.Contains('"type":"helps"')) "find, a file that did not change: $($after.Text)"
    $what = Invoke-Ask now, alpha:S0001
    Assert-That ($what.status -eq 'Draft' -and $what.category -eq 'todo' -and $what.fields.color -eq 'red' -and $what.links.helps -eq 'alpha:S0003') "what now: $($what | ConvertTo-Json -Compress -Depth 5)"
    Assert-That ((Invoke-Ask search, --field, color=red).tickets.id -eq 'S0001') 'search by a new field'
    Assert-That (((Invoke-Ask search, --link, helps).tickets.id | Sort-Object) -join ',' -eq 'S0001,S0003') 'search by a new link type'
    Assert-That ((Invoke-Ask search, --status, Parked).tickets.id -eq 'S0004') 'search by a new status'
    $parked = Invoke-Ask now, alpha:S0004
    Assert-That ($parked.category -eq 'waiting' -and $parked.guidance -eq 'Set aside.') 'what now of a new status'
    # The moves of a status and what each needs; a status added by data only is one of them (CANONR-1576).
    $moves = @($what.moves)
    Assert-That (($moves -join '|').Contains('Parked') -and $moves -contains 'BlockQuestions: needs note' -and $moves -contains 'Implemented: needs audit-recorded') "moves of a draft: $($moves -join ' | ')"
    Write-Text "$alpha/PLAN/S0002_second.md" "# second`n`n- **DO:** an example in the text`n`n### 3.3 Owner inputs`n`n- **APPROVE:** take it`n- **DO:** plug it in - done 2026-12-01`n"
    Assert-That ((Invoke-App load).Code -eq 0) 'load with an owner item'
    $item = Invoke-Ask now, alpha:S0002
    Assert-That (@($item.openActions).Count -eq 1 -and $item.openActions[0] -eq 'APPROVE: take it' -and @($item.moves).Count -gt 0) "an open owner item: $($item | ConvertTo-Json -Compress -Depth 5)"
    Assert-That ((Invoke-Ask search, --status, open).total -eq 3) 'open follows the categories'

    $back = Invoke-App scheme, back, --project, alpha
    $pin = ([IO.File]::ReadAllText("$portfolio/tickets/scheme.json") | ConvertFrom-Json).projects.alpha
    Assert-That ($back.Code -eq 0 -and $pin.current.version -eq '1.0' -and $pin.previous.version -eq '1.1') "back: $($back.Text) $($pin | ConvertTo-Json -Compress -Depth 5)"

    # A closed flow without a rule out of BlockQuestions or into In Progress: an exit is gone and a MINOR number lies.
    $closed = New-Scheme '1.2'
    $closed.transitionPolicy = 'closed'
    $closed.transitions = @(@{ id = 'work'; from = @('Draft', 'In Progress', 'Implemented', 'Archived'); to = @('Draft', 'BlockQuestions', 'Implemented', 'Archived') })
    $broken = Join-Path $work 'broken'
    Write-Scheme $broken $closed $fields $links
    $pointer = [IO.File]::ReadAllText("$portfolio/tickets/scheme.json")
    $refused = Invoke-App scheme, activate, "$broken/canon-ticket.scheme.json", --project, alpha
    Assert-That ($refused.Code -eq 1 -and $refused.Text.Contains("status 'BlockQuestions' has no exit") -and $refused.Text -match 'stranded in BlockQuestions \(1\): alpha:S0002') "refused with the ticket: $($refused.Text)"
    Assert-That ($refused.Text.Contains('transitionPolicy changed - a MAJOR version')) "version check against the version in use: $($refused.Text)"
    Assert-That ($refused.Text.Contains('lost Draft -> In Progress (1): alpha:S0001') -and $refused.Text.Contains('refused: no rule (1)')) "lost move and a recorded move refused: $($refused.Text)"
    Assert-That ([IO.File]::ReadAllText("$portfolio/tickets/scheme.json") -eq $pointer) 'a refused version moves nothing'
    Assert-That ((Invoke-App scheme, activate, "$broken/canon-ticket.scheme.json").Code -eq 2) 'a change names its projects'

    # A registry 1.1: what binds maps to a registered check, and a named script exists (CANONR-1575).
    $checked = Join-Path $work 'checked'
    Write-Scheme $checked (New-Scheme '1.0') $fields $links
    $registry = [ordered]@{
        format = 'sza-gate-registry'; schemaVersion = 1; version = '1.1'
        gates = @(@{ id = 'audit-recorded'; script = 'spec_catalog/check-audit-recorded.ps1'; checks = @('audit-recorded') })
        checks = @(
            @{ id = 'audit-recorded'; row = 25; script = 'spec_catalog/check-audit-recorded.ps1' }
            @{ id = 'block-reason-present'; row = 11; script = 'spec_catalog/check-block-note.ps1' })
        requirements = @(@{ kind = 'note'; checks = @('block-reason-present') })
    }
    $gatesFile = "$checked/gates.registry.json"
    Write-Text $gatesFile ($registry | ConvertTo-Json -Depth 6)
    $answer = Invoke-App scheme, check, "$checked/canon-ticket.scheme.json"
    Assert-That ($answer.Code -eq 0) "a mapped registry passes: $($answer.Text)"

    $registry.requirements = @()
    Write-Text $gatesFile ($registry | ConvertTo-Json -Depth 6)
    $answer = Invoke-App scheme, check, "$checked/canon-ticket.scheme.json"
    Assert-That ($answer.Code -eq 1 -and $answer.Text.Contains("transition 'park' requirement 'note ' maps to no registered check")) "an unmapped requirement: $($answer.Text)"

    $registry.requirements = @(@{ kind = 'note'; checks = @('block-reason-present') })
    $registry.checks[1].script = 'spec_catalog/check-gone.ps1'
    Write-Text $gatesFile ($registry | ConvertTo-Json -Depth 6)
    $answer = Invoke-App scheme, check, "$checked/canon-ticket.scheme.json"
    Assert-That ($answer.Code -eq 1 -and $answer.Text.Contains("'block-reason-present' names a missing script 'spec_catalog/check-gone.ps1'")) "a missing script: $($answer.Text)"

    $next.statuses += @{ id = 'Shelved'; category = 'waiting'; waitsFor = 'owner' }
    $next.transitions += @{ id = 'shelve'; from = '*'; to = 'Shelved'; requires = @(@{ kind = 'gate'; gate = 'audit-recorded' }) }
    # S0001 is grade 30: a conditional rule counts only when its condition holds for the ticket.
    $next.transitions += @{ id = 'graded'; from = '*'; to = 'Shelved'; when = @{ field = 'grade'; op = '>='; value = 20 }; requires = @(@{ kind = 'note' }) }
    $next.transitions += @{ id = 'large'; from = '*'; to = 'Shelved'; when = @{ field = 'grade'; op = '>='; value = 40 }; requires = @(@{ kind = 'link'; type = 'blocked-by' }) }
    $next.version = '1.3'
    Write-Scheme $published $next $moreFields $moreLinks
    $answer = Invoke-App scheme, activate, "$published/canon-ticket.scheme.json", --project, alpha
    Assert-That ($answer.Code -eq 0) "activate a status added by data: $($answer.Text)"
    $shelve = @((Invoke-Ask now, alpha:S0001).moves)
    Assert-That (@($shelve | Where-Object { $_ -ceq 'Shelved: needs audit-recorded, note' }).Count -eq 1) "a new status is a move with its needs: $($shelve -join ' | ')"

    # CANONR-1525: a project with its own scheme folder never takes the catalog's version, not even while its file is
    # being replaced: the pointer would keep the foreign version for good.
    $own = Join-Path $work 'own'
    $ownFolder = "$own/docs/contracts/task-flow/scheme"
    [void][IO.Directory]::CreateDirectory($ownFolder)
    Write-Text "$own/PLAN/spec-catalog.jsonl" '{"id":"S0001","name":"first","status":"Draft","updated":"2026-12-01","file":"PLAN/S0001_first.md"}'
    Write-Text "$own/PLAN/S0001_first.md" "# first`n"
    Write-Text "$portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = $alpha }, @{ key = 'own'; path = $own }) } | ConvertTo-Json -Depth 4)
    Assert-That ((Invoke-App load).Code -eq 0) 'load while the own scheme file is absent'
    $pin = ([IO.File]::ReadAllText("$portfolio/tickets/scheme.json") | ConvertFrom-Json).projects.PSObject.Properties['own']
    Assert-That ($null -eq $pin) "no foreign version is taken: $($pin.Value | ConvertTo-Json -Compress -Depth 5)"
    Write-Scheme $ownFolder (New-Scheme '1.0') $fields $links
    Assert-That ((Invoke-App load).Code -eq 0) 'load with the own scheme file back'
    $pin = ([IO.File]::ReadAllText("$portfolio/tickets/scheme.json") | ConvertFrom-Json).projects.PSObject.Properties['own']
    Assert-That ($pin.Value.current.version -eq '1.0' -and [IO.Path]::GetFullPath($pin.Value.current.file).StartsWith([IO.Path]::GetFullPath($own))) "the own version is taken: $($pin.Value | ConvertTo-Json -Compress -Depth 5)"
}
finally {
    if ($script:dll) { $null = & dotnet $script:dll stop 2>&1 }
    $env:SZA_PORTFOLIO_ROOT = $saved
    $env:SZA_CONTRACTS_ROOT = $savedCatalog
    Start-Sleep -Milliseconds 200
    if ([IO.Directory]::Exists($work)) { try { [IO.Directory]::Delete($work, $true) } catch { Write-Host "scratch left: $work" } }
}

if ($script:failed) { Write-Host "pqtickets-scheme: $($script:failed) of $($script:cases) cases FAILED" -ForegroundColor Red; exit 1 }
Write-Host "pqtickets-scheme: $($script:cases) cases passed" -ForegroundColor Green
exit 0
