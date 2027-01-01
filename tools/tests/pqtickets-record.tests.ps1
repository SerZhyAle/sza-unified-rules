#requires -Version 7.0
<#
.SYNOPSIS
    One record over several projects in pqtickets: the parts of a campaign (CANONR-1555).
.DESCRIPTION
    Compiles the app with Roslyn into temp/pqtickets-suite (shared with the other ticket store suites) and asks it about
    fixture projects under a scratch portfolio. Its pipe name comes from that root, so a live program is not touched.
.PARAMETER Forms
    Instead of the hand-written fixtures, files a campaign and a tracking campaign with spec-draft.ps1 into scaffolded
    projects and asks the program about them. Takes well over 5 s.
#>
param([switch]$Forms)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$app = Join-Path $repo 'tools/harness/portfolio/gui/tickets'
$build = Join-Path $repo 'temp/pqtickets-suite'
# pq refuses a portfolio root inside a working tree, so the forms work under the user's temp folder.
$work = if ($Forms) { Join-Path ([IO.Path]::GetTempPath()) "pqtickets-record-$PID" } else { Join-Path $build "record-$PID" }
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

# The running program follows the files with a delay, so an answer after a change is asked until it holds.
function Wait-Chain([string]$Ticket, [scriptblock]$Holds) {
    for ($i = 0; $i -lt 50; $i++) {
        $answer = Invoke-Ask chain, $Ticket
        if (& $Holds $answer) { return $answer }
        Start-Sleep -Milliseconds 100
    }
    return $answer
}

# Ledger rows and ticket files of one fixture project; a ticket is @(id, name, status, created, body).
function Set-Project([string]$Name, [object[]]$Tickets) {
    $root = Join-Path $work $Name
    $rows = foreach ($t in $Tickets) {
        $id, $slug, $status, $created, $body = $t
        Write-Text "$root/PLAN/${id}_$slug.md" "# ${id}_$slug`n`n$body`n"
        [ordered]@{ id = $id; name = $slug; status = $status; created = $created; file = "PLAN/${id}_$slug.md" } | ConvertTo-Json -Compress
    }
    Write-Text "$root/PLAN/spec-catalog.jsonl" (($rows -join "`n") + "`n")
}

function Test-Fixtures {
    $portfolio = Join-Path $work 'portfolio'
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    Write-Text "$portfolio/repos.json" (@{ repos = @('alpha', 'beta', 'gamma' | ForEach-Object { @{ key = $_; path = (Join-Path $work $_) } }) } | ConvertTo-Json -Depth 4)

    # A campaign over three projects, the same name on another day, a name of one project, a tracking checklist.
    $table = "## Campaign checklist`n`n| Repo | Needs work? | Check | Done |`n| --- | --- | --- | --- |`n| alpha | no | PASS | yes |`n| beta | yes | pending | no (beta:S0003) |`n| gamma | yes | PASS | yes (gamma:S0003) |"
    $alpha = @(
        , @('S0001', 'copy-the-thing', 'Draft', '2026-12-01', 'One request.')
        , @('S0002', 'copy-the-thing', 'Draft', '2026-11-01', 'An older one.')
        , @('S0003', 'sweep-tracking', 'Draft', '2026-12-02', $table)
    )
    $beta = @(
        , @('S0001', 'copy-the-thing', 'Draft', '2026-12-01', 'One request.')
        , @('S0002', 'lonely', 'Draft', '2026-12-01', 'Alone.')
        , @('S0003', 'sweep', 'Draft', '2026-12-02', 'A child.')
    )
    $gamma = @(
        , @('S0001', 'copy-the-thing', 'Draft', '2026-12-01', 'One request.')
        , @('S0003', 'sweep', 'Draft', '2026-12-02', 'A child.')
    )
    Set-Project 'alpha' $alpha
    Set-Project 'beta' $beta
    Set-Project 'gamma' $gamma

    $null = & dotnet $script:dll load
    Assert-That ($LASTEXITCODE -eq 0) 'load'
    $whole = Invoke-Ask chain, alpha:S0001
    Assert-That ($whole.record.parts -eq 3 -and $whole.record.open -eq 3 -and $whole.record.state -eq 'open' -and ($whole.record.list -join ',') -eq 'alpha:S0001 Draft,beta:S0001 Draft,gamma:S0001 Draft') "one record with three parts: $($whole.record | ConvertTo-Json -Compress)"
    $now = Invoke-Ask now, gamma:S0001
    Assert-That ($now.record.parts -eq 3 -and $now.record.list.Count -eq 3 -and -not $now.record.tracker) "now shows the parts: $($now | ConvertTo-Json -Compress -Depth 5)"
    $text = (& dotnet $script:dll chain beta:S0001) -join "`n"
    Assert-That ($text -match '(?m)^record: 3 parts, 3 open \(open\)' -and $text -match '(?m)^  gamma:S0001 Draft') "the printed chain: $text"
    Assert-That ($null -eq (Invoke-Ask chain, alpha:S0002).record) 'the same name on another day is no part'
    Assert-That ($null -eq (Invoke-Ask chain, beta:S0002).record) 'a name of one project is no record'

    $tracking = Invoke-Ask chain, alpha:S0003
    Assert-That ($tracking.record.parts -eq 2 -and -not $tracking.record.tracker -and ($tracking.record.list -join ',') -eq 'beta:S0003 Draft,gamma:S0003 Draft') "the checklist is a record: $($tracking.record | ConvertTo-Json -Compress)"
    $child = Invoke-Ask now, gamma:S0003
    Assert-That ($child.record.parts -eq 2 -and $child.record.tracker -eq 'alpha:S0003 Draft' -and -not $child.links.'is tracked by') "a child names its checklist once: $($child | ConvertTo-Json -Compress -Depth 5)"

    $alpha[0][2] = 'Verified'
    Set-Project 'alpha' $alpha
    $one = Wait-Chain 'beta:S0001' { param($a) $a.record.open -eq 2 }
    Assert-That ($one.status -eq 'Draft' -and $one.record.parts -eq 3 -and $one.record.open -eq 2 -and $one.record.state -eq 'open' -and ($one.record.list -join ',') -eq 'beta:S0001 Draft,gamma:S0001 Draft,alpha:S0001 Verified') "one part closed leaves two open: $($one | ConvertTo-Json -Compress -Depth 5)"
    $beta[0][2] = 'Implemented'
    $gamma[0][2] = 'Archived'
    Set-Project 'beta' $beta
    Set-Project 'gamma' $gamma
    $done = Wait-Chain 'alpha:S0001' { param($a) $a.record.open -eq 0 }
    Assert-That ($done.record.parts -eq 3 -and $done.record.open -eq 0 -and $done.record.state -eq 'closed') "the last part closes the whole: $($done.record | ConvertTo-Json -Compress)"

    # A copy filed while the program runs joins, whatever its name says.
    $gamma += , @('S0002', 'lonely', 'Draft', '2026-12-01', 'Alone no more.')
    Set-Project 'gamma' $gamma
    $late = Wait-Chain 'beta:S0002' { param($a) $a.record.parts -eq 2 }
    Assert-That ($late.record.parts -eq 2) "a later copy joins: $($late | ConvertTo-Json -Compress -Depth 5)"
    $gamma[-1] = @('S0002', 'renamed', 'Draft', '2026-12-01', 'Another job now.')
    Set-Project 'gamma' $gamma
    $left = Wait-Chain 'beta:S0002' { param($a) $null -eq $a.record }
    Assert-That ($null -eq $left.record -and (Invoke-Ask chain, alpha:S0001).record.parts -eq 3) "a renamed copy leaves and the other record stays: $($left | ConvertTo-Json -Compress -Depth 5)"

    $compared = (& dotnet $script:dll compare) -join "`n"
    Assert-That ($LASTEXITCODE -eq 0 -and $compared -match ', 0 differences,') "compare: $compared"
}

function Test-Forms {
    $harness = Join-Path $repo 'tools/harness'
    $pwshExe = (Get-Process -Id $PID).Path
    $env:SZA_PORTFOLIO_ROOT = Join-Path $work 'portfolio'
    $env:USERPROFILE = $work
    $env:SZA_PROJECT_ROOT = $null
    $env:SZA_PROFILE_PATH = $null
    $env:SZA_TICKET_SOURCE = $null
    [void][IO.Directory]::CreateDirectory($work)

    $keys = 'canon', 'one', 'two', 'three'
    foreach ($key in $keys) {
        $root = Join-Path $work $key
        [void][IO.Directory]::CreateDirectory($root)
        $null = & $pwshExe -NoProfile -File "$harness/scaffold/init-task-flow.ps1" -Root $root -NoLaunchers
        $stamp = [ordered]@{ schemaVersion = '1.0'; canon = @{ version = '2026.1'; coreDigest = '0' * 64; model = 'reference' }; overlay = 'powershell-tooling'; ledgerShape = 'spec-catalog' }
        if ($key -eq 'canon') { $stamp.role = 'canon-home' }
        Write-Text "$root/.sza-canon.json" ($stamp | ConvertTo-Json -Depth 5)
        $registered = & $pwshExe -NoProfile -File "$harness/portfolio/pq.ps1" register -Path $root -Key $key -Enable -PermissionMode bypassPermissions 2>&1
        if ($LASTEXITCODE -ne 0) { throw "register ${key}: $($registered -join ' ')" }
    }
    $null = & $pwshExe -NoProfile -File "$harness/portfolio/pq.ps1" queue -Init -NoOpen 2>&1
    $request = Join-Path $work 'request.txt'
    Write-Text $request 'One request for several projects.'

    $drafted = (& $pwshExe -NoProfile -File "$harness/portfolio/spec-draft.ps1" -Projects 'one,two,three' -Slug 'wake-the-host' -TextFile $request 2>&1) -join "`n"
    Assert-That ($LASTEXITCODE -eq 0) "the campaign form: $drafted"
    $tracked = (& $pwshExe -NoProfile -File "$harness/portfolio/spec-draft.ps1" -Projects 'one,two' -Tracking -NeedsWork 'one,two' -Slug 'sweep-the-host' -TextFile $request 2>&1) -join "`n"
    Assert-That ($LASTEXITCODE -eq 0) "the tracking form: $tracked"

    $null = & dotnet $script:dll load
    Assert-That ($LASTEXITCODE -eq 0) 'load'
    $campaignId = if ($drafted -match '(?m)^drafted one:(\S+) file=\S*wake-the-host') { $Matches[1] }
    $record = (Invoke-Ask chain, "one:$campaignId").record
    Assert-That ($record.parts -eq 3 -and $record.open -eq 3) "the campaign form makes one record of three parts: $($record | ConvertTo-Json -Compress) / $drafted"
    $trackerId = if ($tracked -match '(?m)^tracking canon:(\S+) ') { $Matches[1] }
    $record = (Invoke-Ask chain, "canon:$trackerId").record
    Assert-That ($record.parts -eq 2 -and ($record.list -join ',') -match '^one:\S+ Draft,two:\S+ Draft$') "the tracking form makes one record of its children: $($record | ConvertTo-Json -Compress) / $tracked"
}

$names = 'SZA_PORTFOLIO_ROOT', 'USERPROFILE', 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_TICKET_SOURCE'
$saved = @{}
foreach ($n in $names) { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
try {
    $script:dll = Build-App
    if ($Forms) { Test-Forms } else { Test-Fixtures }
}
finally {
    if ($script:dll) { $null = & dotnet $script:dll stop 2>&1 }
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    Start-Sleep -Milliseconds 200
    if ([IO.Directory]::Exists($work)) { try { [IO.Directory]::Delete($work, $true) } catch { Write-Host "scratch left: $work" } }
}

if ($script:failed) { Write-Host "pqtickets-record: $($script:failed) of $($script:cases) cases FAILED" -ForegroundColor Red; exit 1 }
Write-Host "pqtickets-record: $($script:cases) cases passed" -ForegroundColor Green
exit 0
