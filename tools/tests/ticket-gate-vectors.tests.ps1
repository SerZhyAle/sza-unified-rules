<#
.SYNOPSIS
    Runs the ticket gate vectors through spec_catalog/update.ps1 (CANONR-1561).

.DESCRIPTION
    A vector is data and names no engine: the check number, the fixture ticket and the rows beside it, the move
    (from, to, note, extra arguments, write or judge only) and the expected exit code and text. Format:
    tools/tests/fixtures/ticket-gate-vectors/README.md. Each vector gets a fresh copy of the fixture project under the
    temporary folder. Exit code and text are compared whole; only time stamps and temporary paths are replaced, by
    <time> and <root>. The run fails when a vector differs or a listed check lacks a pass or a refusal; rows 27
    and 30 never refuse and need two passes. Files named in `watch` are compared too.

.PARAMETER Record
    Write the present answer of update.ps1 into each vector's `expect`. Read the diff before keeping it.

.PARAMETER Program
    Judge through the resident ticket program in write mode `program` (CANONR-1577): its scheme judge, then the script
    in its warm process. A vector the program did not take fails.

.PARAMETER Row
    Run only these rows; the pass-and-refusal count is then judged for them alone.
#>
[CmdletBinding()]
param(
    [switch] $Record,
    [switch] $KeepScratch,
    [switch] $Program,
    [int[]] $Row
)

$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
$harness = Join-Path (Split-Path -Parent $PSScriptRoot) 'harness'
$update = Join-Path $harness 'spec_catalog/update.ps1'
$vectorDir = Join-Path $PSScriptRoot 'fixtures/ticket-gate-vectors'
# The rows of the gate table: each needs a pass and a refusal, except the two that never refuse.
$requiredChecks = @(1..32)
$neverRefuse = @(27, 30)
if ($Row) { $requiredChecks = $Row }
# Argument names of a vector -> parameters of update.ps1.
$parameterNames = @{ id = 'Id'; priority = 'Priority'; title = 'Title'; expectedStatus = 'ExpectedStatus'; file = 'File'; name = 'Name' }

$project = [IO.File]::ReadAllText((Join-Path $vectorDir 'project.json')) | ConvertFrom-Json -AsHashtable
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('gate-vectors-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

function Write-Text([string] $Path, [string] $Text) {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

# A vector's `profile` over the fixture profile: maps merge key by key, everything else is replaced.
function Merge-Map($Base, $Over) {
    $merged = [ordered]@{}
    foreach ($key in $Base.Keys) { $merged[$key] = $Base[$key] }
    foreach ($key in $Over.Keys) {
        $merged[$key] = if ($merged[$key] -is [Collections.IDictionary] -and $Over[$key] -is [Collections.IDictionary]) {
            Merge-Map $merged[$key] $Over[$key]
        }
        else { $Over[$key] }
    }
    return $merged
}

# Replaces what differs between runs and machines: the temporary folder, the harness folder and time stamps.
function ConvertTo-StableText([string] $Text, [string] $Root) {
    $Text = $Text.Replace("`r`n", "`n")
    # Through the program the fixture project is a registered one, so a report names its key beside an id.
    if ($Program) { $Text = $Text.Replace('alpha:', '') }
    foreach ($path in @($Root, $Root.Replace('\', '/'))) { $Text = $Text.Replace($path, '<root>') }
    foreach ($path in @($harness, $harness.Replace('\', '/'))) { $Text = $Text.Replace($path, '<harness>') }
    return ($Text -replace '\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}(?::\d{2})?', '<time>')
}

if ($Program) {
    . (Join-Path $PSScriptRoot 'lib/ticket-write-parity.ps1')
    if ($Record) { throw '-Record records the script way only' }
}

function New-FixtureProject([string] $Root, $Vector) {
    $profileData = if ($Vector.profile) { Merge-Map $project.profile $Vector.profile } else { $project.profile }
    Write-Text "$Root/.sza-profile.json" ($profileData | ConvertTo-Json -Depth 8)
    $rows = @()
    $tickets = @(@{ row = $Vector.ticket; status = $Vector.from })
    foreach ($n in @($Vector.neighbours | Where-Object { $_ })) { $tickets += @{ row = $n; status = $n.status } }
    foreach ($t in $tickets) {
        $source = if ($t.row) { $t.row } else { @{} }
        $id = if ($source.id) { $source.id } else { $project.ticket.id }
        $file = "PLAN/${id}_vector.md"
        $row = [ordered]@{ id = $id; name = 'vector'; status = $t.status; priority = $project.ticket.priority; file = $file
            created = $project.ticket.created; updated = $project.ticket.updated }
        if ($source.statusNote) { $row.statusNote = $source.statusNote }
        if ($source.formerIds) { $row.formerIds = @($source.formerIds) }
        $rows += ($row | ConvertTo-Json -Compress)
        $grade = if ($source.complexity) { $source.complexity } else { 5 }
        $spec = @("# ${id}_vector", '', "**Status:** $($t.status)", "**Complexity:** $grade - a vector fixture", '') + @($source.spec | Where-Object { $null -ne $_ })
        # `padBytes`: one filler line of that length, for the size limit.
        if ($source.padBytes) { $spec += 'x' * [int]$source.padBytes }
        Write-Text "$Root/$file" (($spec -join "`n") + "`n")
    }
    Write-Text "$Root/PLAN/spec-catalog.jsonl" (($rows -join "`n") + "`n")
    Write-Text "$Root/PLAN/spec-catalog-archive.jsonl" ''
    # Files beside the ticket (a source root, a damaged file); `git` commits them all, so a file is clean vs HEAD.
    if ($Vector.files) {
        foreach ($name in $Vector.files.Keys) { Write-Text "$Root/$name" ((@($Vector.files[$name]) -join "`n") + "`n") }
    }
    if ($Vector.git) {
        $git = @('-C', $Root, '-c', 'user.name=vector', '-c', 'user.email=vector@example.invalid', '-c', 'core.autocrlf=false',
            '-c', "core.hooksPath=$Root/no-hooks", '-c', 'commit.gpgsign=false')
        foreach ($step in @(@('init', '-q'), @('add', '-A'), @('commit', '-q', '-m', 'fixture'))) {
            & git @git @step
            if ($LASTEXITCODE -ne 0) { throw "git $($step[0]) failed in the fixture project" }
        }
    }
}

function Invoke-Vector($Vector, [string] $Root) {
    $env:SZA_PROJECT_ROOT = $Root
    if (-not $Program) { $env:SZA_PORTFOLIO_ROOT = "$Root-portfolio" }
    $call = @{ Id = if ($Vector.ticket.id) { $Vector.ticket.id } else { $project.ticket.id } }
    if ($Vector.to) { $call.Status = $Vector.to }
    if ($null -ne $Vector.note) { $call.StatusNote = $Vector.note }
    if (-not $Vector.write) { $call.Check = $true }
    if ($Vector.arguments) {
        foreach ($key in $Vector.arguments.Keys) {
            if (-not $parameterNames.ContainsKey($key)) { throw "unknown argument '$key'" }
            $call[$parameterNames[$key]] = $Vector.arguments[$key]
        }
    }
    $lines = [Collections.Generic.List[string]]::new()
    $global:LASTEXITCODE = 0
    try {
        & $update @call *>&1 | ForEach-Object { $lines.Add("$_") }
        $code = [int]$global:LASTEXITCODE
    }
    catch {
        $lines.Add($_.Exception.Message)
        $code = 1
    }
    $text = ConvertTo-StableText ($lines -join "`n") $Root
    $files = [ordered]@{}
    foreach ($name in @($Vector.watch | Where-Object { $_ })) {
        $files[$name] = $null
        if ([IO.File]::Exists("$Root/$name")) {
            $files[$name] = @((ConvertTo-StableText ([IO.File]::ReadAllText("$Root/$name")) $Root).TrimEnd("`n") -split "`n")
        }
    }
    return @{ exit = $code; text = @($text -split "`n"); files = $files }
}

$saved = @{}
$names = 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_PORTFOLIO_ROOT', 'SZA_SKIP_RELEASE_QUEUE', 'SZA_TICKET_ENGINE',
    'SZA_TICKET_SOURCE', 'SZA_PASS_PREAMBLE', 'SZA_PASS_RESULT', 'SZA_TICKET_IN_PROGRAM', 'SZA_TICKET_PROGRAM_TRACE',
    'SZA_HARNESS_ROOT', 'SZA_PQ_NO_PROJECTION', 'SZA_SPEC_CATALOG_DIR'
foreach ($n in $names) { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
$total = 0
$failures = [Collections.Generic.List[string]]::new()
$seen = @{}
$watch = [Diagnostics.Stopwatch]::StartNew()
try {
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $null) }
    $env:SZA_SKIP_RELEASE_QUEUE = '1'
    $env:SZA_TICKET_ENGINE = 'off'
    if ($Program) {
        # One project for every vector, emptied between them: the program reads its registry once.
        $env:SZA_TICKET_ENGINE = $null
        $env:SZA_HARNESS_ROOT = $harness
        $env:SZA_PQ_NO_PROJECTION = '1'
        $env:SZA_PORTFOLIO_ROOT = "$scratch/portfolio"
        $env:SZA_TICKET_PROGRAM_TRACE = "$scratch/trace.txt"
        $programRoot = Join-Path $scratch 'repo'
        [void][IO.Directory]::CreateDirectory($programRoot)
        Write-Text "$scratch/portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = $programRoot }) } | ConvertTo-Json -Depth 4)
        $state = @{ Dll = (Build-SzaTicketApp) }
        $null = & dotnet $state.Dll mode --write program --project alpha
        if ($LASTEXITCODE -ne 0) { throw 'pqtickets mode failed' }
        $state.Server = Start-SzaParityServer $state
    }
    foreach ($path in ([IO.Directory]::GetFiles($vectorDir, 'row-*.json') | Sort-Object)) {
        $set = [IO.File]::ReadAllText($path) | ConvertFrom-Json -AsHashtable
        if ($Row -and $set.check -notin $Row) { continue }
        foreach ($vector in $set.vectors) {
            $total++
            $label = "row $($set.check) $($vector.id)"
            $root = if ($Program) { $programRoot } else { Join-Path $scratch "v$total" }
            if ($Program) {
                Get-ChildItem -LiteralPath $root -Force | Remove-Item -Recurse -Force
                [IO.File]::Delete($env:SZA_TICKET_PROGRAM_TRACE)
            }
            New-FixtureProject $root $vector
            $got = Invoke-Vector $vector $root
            # Row 1 refuses an unknown word before anything is asked.
            if ($Program -and $set.check -ne 1) {
                $way = if ([IO.File]::Exists($env:SZA_TICKET_PROGRAM_TRACE)) { [IO.File]::ReadAllText($env:SZA_TICKET_PROGRAM_TRACE).Trim() } else { 'not asked' }
                if ($way -notmatch '^program') { $failures.Add("$label - not judged by the program: $way") }
            }
            if ($Record) {
                $vector.expect = [ordered]@{ exit = $got.exit; text = $got.text }
                if ($vector.watch) { $vector.expect.files = $got.files }
            }
            $wrongFiles = @(foreach ($name in @($vector.watch | Where-Object { $_ })) {
                    if ((ConvertTo-Json @($got.files[$name]) -Compress) -cne (ConvertTo-Json @($vector.expect.files[$name]) -Compress)) { $name }
                })
            if ($got.exit -ne $vector.expect.exit) {
                $failures.Add("$label - exit $($got.exit), expected $($vector.expect.exit): $($got.text -join ' / ')")
            }
            elseif (($got.text -join "`n") -cne (@($vector.expect.text) -join "`n")) {
                $failures.Add("$label - text differs: $($got.text -join ' / ')")
            }
            elseif ($wrongFiles.Count -gt 0) {
                $failures.Add("$label - file differs: $($wrongFiles -join ', ')")
            }
            else {
                $kind = if ($got.exit -eq 0) { 'pass' } else { 'refusal' }
                $seen["$($set.check) $kind"] = 1 + $seen["$($set.check) $kind"]
            }
        }
        if ($Record) { Write-Text $path ((($set | ConvertTo-Json -Depth 8).Replace("`r`n", "`n")) + "`n") }
    }
}
finally {
    if ($state) { Stop-SzaParityServer $state; Start-Sleep -Milliseconds 500 }
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    if ($KeepScratch) { Write-Host "scratch kept: $scratch" }
    elseif (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

foreach ($check in $requiredChecks) {
    $passes = [int]$seen["$check pass"]
    $refusals = [int]$seen["$check refusal"]
    Write-Host ("row {0,2}: {1} pass, {2} refusal" -f $check, $passes, $refusals)
    if ($check -in $neverRefuse) {
        if ($passes -lt 2) { $failures.Add("row $check lacks its two passes") }
    }
    elseif ($passes -lt 1 -or $refusals -lt 1) { $failures.Add("row $check lacks a pass or a refusal") }
}
foreach ($f in $failures) { Write-Host "FAIL $f" -ForegroundColor Red }
Write-Host ("ticket-gate-vectors: {0} vectors, {1} failures, {2:n1} s" -f $total, $failures.Count, $watch.Elapsed.TotalSeconds)
if ($failures.Count -gt 0) { exit 1 }
exit 0
