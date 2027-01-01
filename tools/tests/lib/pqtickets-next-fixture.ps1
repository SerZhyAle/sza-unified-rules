# Fixture projects, the compiled app and both pickers for the pqtickets-next suites (CANONR-1540). Dot-source it after setting
# $repo and $work; the app is compiled once into temp/pqtickets-suite for all pqtickets suites.
$app = Join-Path $repo 'tools/harness/portfolio/gui/tickets'
$build = Join-Path $repo 'temp/pqtickets-suite'
$script:failed = 0
$script:cases = 0
. (Join-Path $repo 'tools/harness/lib/ticket-engine.ps1')
. (Join-Path $repo 'tools/harness/portfolio/lib/picker.ps1')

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

function Start-Serve {
    $info = [Diagnostics.ProcessStartInfo]::new('dotnet')
    foreach ($a in $script:dll, 'serve') { $info.ArgumentList.Add($a) }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    return [Diagnostics.Process]::Start($info)
}

$script:repos = [Collections.Generic.List[object]]::new()

# One registered project. A ticket is @{ id; status } and, when needed, name, pri, updated, note, body (after the header),
# text (the whole file), file = $false (a row without a file) and more (further ledger fields).
function New-Project([string]$Key, [object[]]$Tickets, [string]$ProfileText = '{}') {
    $root = Join-Path $work $Key
    Write-Text (Join-Path $root '.sza-profile.json') $ProfileText
    $rows = foreach ($t in $Tickets) {
        $name = if ($t.name) { $t.name } else { 'case' }
        $file = "PLAN/$($t.id)_$name.md"
        if ($t.file -ne $false) {
            $path = Join-Path $root $file
            Write-Text $path $(if ($t.ContainsKey('text')) { $t.text } else { "# $($t.id)_$name`n`n**Status:** $($t.status)`n$($t.body)`n" })
            [IO.File]::SetLastWriteTime($path, [datetime]'2026-12-01T10:00:00')
        }
        $row = [ordered]@{ id = $t.id; name = $name; title = "Case $($t.id)"; status = $t.status; priority = $(if ($t.pri) { $t.pri } else { 50 }); file = $file
            created = '2026-11-24'; updated = $(if ($t.updated) { $t.updated } else { '2026-11-24 00:00' }) }
        if ($t.note) { $row.statusNote = $t.note }
        foreach ($k in @(if ($t.more) { $t.more.Keys })) { $row[$k] = $t.more[$k] }
        $row | ConvertTo-Json -Compress
    }
    Write-Text (Join-Path $root 'PLAN/spec-catalog.jsonl') ((@($rows) -join "`n") + "`n")
    $script:repos.Add([ordered]@{ key = $Key; path = $root })
    return $root
}

function New-Lease([string]$Root, [string]$Id, [int]$QuietMinutes) {
    $seen = [DateTimeOffset]::UtcNow.AddMinutes(-$QuietMinutes).ToUnixTimeMilliseconds()
    Write-Text (Join-Path $Root "temp/SPEC-TICKET.LEASES/$Id.json") ([ordered]@{ id = $Id; sessionId = [guid]::NewGuid().ToString(); host = [Environment]::MachineName
            reason = 'fixture'; claimedAt = $seen; lastSeenAt = $seen } | ConvertTo-Json -Compress)
}

# The same value written the same way: properties by name, without what only the program says and the running clock.
function Get-Canon($Value) {
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [string]) { return ConvertTo-Json $Value -Compress }
    if ($Value -is [Collections.IEnumerable]) { return '[' + (@(foreach ($x in $Value) { Get-Canon $x }) -join ',') + ']' }
    if ($Value -is [pscustomobject]) {
        $names = @($Value.PSObject.Properties.Name | Where-Object { $_ -notin 'supported', 'project', 'last_seen_minutes' } | Sort-Object)
        return '{' + (@(foreach ($n in $names) { "${n}:" + (Get-Canon $Value.$n) }) -join ",`n") + '}'
    }
    return [string]$Value
}

function Get-Scripts([string]$Root, [string[]]$Exclude) {
    $env:SZA_TICKET_ENGINE = 'off'
    try { $r = Invoke-PqPicker -RepoPath $Root -RankProjection -Exclude $Exclude } finally { $env:SZA_TICKET_ENGINE = $null }
    if (-not $r.ok) { throw "the scripts failed for ${Root}: $($r.message)" }
    return $r.payload | ConvertTo-Json -Depth 12 -Compress | ConvertFrom-Json -DateKind String
}

# Both answers about one project are equal; gives the program's.
function Test-Same([string]$Key, [string[]]$Exclude, [string]$Case = $Key) {
    $root = Join-Path $work $Key
    $program = (Invoke-PqPicker -RepoPath $root -RankProjection -Exclude $Exclude).payload
    Assert-That ($program.project -ceq $Key) "${Case}: the program answers"
    $want = (Get-Canon (Get-Scripts $root $Exclude)) -split "`n"
    $got = (Get-Canon $program) -split "`n"
    $differ = @(Compare-Object $want $got -SyncWindow 0 | Select-Object -First 4 | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" })
    Assert-That ($differ.Count -eq 0) "${Case}: the payloads are equal ($($differ -join ' '))"
    return $program
}

function Get-Reasons($Payload) { (@($Payload.auto_skipped | ForEach-Object { "$($_.id)=$($_.reason)" } | Sort-Object) -join ' ') }

# The scripts answer and the program does not; with -Reason the fall-back is a line of fallback.jsonl.
function Test-FallBack([string]$Key, [string]$Case, [string]$Reason) {
    $r = Invoke-PqPicker -RepoPath (Join-Path $work $Key) -RankProjection
    Assert-That ($r.ok -and $null -eq $r.payload.PSObject.Properties['supported']) "${Case}: the scripts answer"
    if (-not $Reason) { return }
    $last = [IO.File]::ReadAllLines((Join-Path $work 'pf/tickets/fallback.jsonl'))[-1] | ConvertFrom-Json
    Assert-That ($last.reason -clike "next ${Key}: $Reason*") "${Case}: fallback.jsonl says why ('$($last.reason)')"
}

# Environment of a suite: its own portfolio, no answer kept by the dispatcher, no lease of the pass that runs the suite.
$script:savedEnv = @{}
foreach ($n in 'SZA_PORTFOLIO_ROOT', 'SZA_TICKET_ENGINE', 'SZA_PQ_RANK_REUSE', 'SZA_PASS_LEASE', 'SZA_HARNESS_ROOT') { $script:savedEnv[$n] = [Environment]::GetEnvironmentVariable($n) }
$env:SZA_PORTFOLIO_ROOT = Join-Path $work 'pf'
$env:SZA_PQ_RANK_REUSE = '0'
$env:SZA_TICKET_ENGINE = $null
$env:SZA_PASS_LEASE = $null
$env:SZA_HARNESS_ROOT = Join-Path $repo 'tools/harness'

function Write-Registry {
    Write-Text (Join-Path $work 'pf/repos.json') (ConvertTo-Json -Depth 5 -InputObject @{ repos = $script:repos })
    # A comparison of today: the program does not start its daily one beside the cases.
    Write-Text (Join-Path $work 'pf/tickets/compare.jsonl') ("{`"time`":`"$([DateTimeOffset]::Now.ToString('o'))`",`"differences`":0}`n")
}

function Set-PickMode([string]$Pick) {
    $modes = @{}
    foreach ($r in $script:repos) { $modes[$r.key] = @{ pick = $Pick; write = 'files' } }
    Write-Text (Join-Path $work 'pf/tickets/mode.json') (ConvertTo-Json -Compress -Depth 5 -InputObject @{ projects = $modes })
}

function Wait-Serve {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($null -eq (Invoke-SzaTicketEngine -Action help) -and $clock.ElapsedMilliseconds -lt 5000) { [Threading.Thread]::Sleep(50) }
}

function Close-Suite([Diagnostics.Process]$Serve) {
    Close-SzaTicketEngine
    if ($Serve -and -not $Serve.HasExited) { $Serve.Kill($true); $null = $Serve.WaitForExit(3000) }
    foreach ($n in $script:savedEnv.Keys) { [Environment]::SetEnvironmentVariable($n, $script:savedEnv[$n]) }
    try { [IO.Directory]::Delete($work, $true) } catch { }
}
