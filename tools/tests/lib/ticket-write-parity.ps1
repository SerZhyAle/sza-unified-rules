# Parity of the ticket writers (CANONR-1544 and the writer tickets after it). Dot-source it.
#
# A change is made twice, each time on a fresh copy of one fixture project: the present way (the harness script with the
# program turned off) and through the resident program. Then every file of the two copies is compared byte for byte,
# and so are the output and the exit code. Only these time stamps are left out:
#   - the value of `updated` in a ledger row;
#   - `ts`, `ms` and `phases` of a timing row in cmd-timings.jsonl;
#   - `at` of an agent chat message, the stamp and random part of its file name, and the sender's `parentPid`, `takenAt`
#     and drawn `name` (a new one in every checkout);
#   - `updatedAt` / `time` / `ts` / `timestampUtc` / `pid` / `ms` of a journal line below temp/;
#   - a release plan stamp of today (`yy-MM-dd HH:mm`, the `changed` column and `packageChanged`);
#   - in the dirty spool entry of the portfolio projection: the project key, `seq`, `nonce` and its two times.
# The path of each copy reads <root> before the comparison.

$script:SzaParityRepo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..'))
$script:SzaParityHarness = Join-Path $script:SzaParityRepo 'tools\harness'
. (Join-Path $script:SzaParityHarness 'lib\ticket-engine.ps1')

function Write-SzaParityText([string]$Path, [string]$Text) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

# pqtickets compiled with Roslyn into temp/pqtickets-suite (shared with the other pqtickets suites).
function Build-SzaTicketApp {
    $app = Join-Path $script:SzaParityHarness 'portfolio\gui\tickets'
    $sources = @([IO.Directory]::GetFiles($app, '*.cs')) + @([IO.Directory]::GetFiles("$app/data", '*.json')) | Sort-Object
    $text = ($sources | ForEach-Object { "$_ " + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($_))) }) -join "`n"
    $stamp = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text))).Substring(0, 16)
    $out = Join-Path $script:SzaParityRepo "temp/pqtickets-suite/$stamp"
    $dll = Join-Path $out 'pqtickets.dll'
    if ([IO.File]::Exists($dll)) { return $dll }
    [void][IO.Directory]::CreateDirectory($out)
    $dotnet = "$env:ProgramFiles/dotnet"
    $newest = { param($dir, $filter) [IO.Directory]::GetDirectories($dir, $filter) | Sort-Object { [version]((Split-Path -Leaf $_) -replace '-.*') } | Select-Object -Last 1 }
    $sdk = & $newest "$dotnet/sdk" '*'
    $refs = & $newest "$dotnet/packs/Microsoft.NETCore.App.Ref" '10.*'
    $rsp = @('/nologo', '/nostdlib+', '/target:exe', '/nullable:enable', '/langversion:latest', '/nowarn:1701,1702', "/out:`"$out/part.dll`"")
    $rsp += [IO.Directory]::GetFiles("$refs/ref/net10.0", '*.dll') | ForEach-Object { "/reference:`"$_`"" }
    $rsp += $sources | ForEach-Object { if ($_.EndsWith('.json')) { "/resource:`"$_`",$(Split-Path -Leaf $_)" } else { "`"$_`"" } }
    [IO.File]::WriteAllLines("$out/compile.rsp", [string[]]$rsp)
    $log = & dotnet "$sdk/Roslyn/bincore/csc.dll" "@$out/compile.rsp" 2>&1
    if ($LASTEXITCODE -ne 0) { $log | Select-Object -First 20 | Out-Host; throw 'compile failed' }
    [IO.File]::WriteAllText("$out/pqtickets.runtimeconfig.json", '{"runtimeOptions":{"tfm":"net10.0","framework":{"name":"Microsoft.NETCore.App","version":"10.0.0"}}}')
    [IO.File]::Move("$out/part.dll", $dll, $true)
    return $dll
}

# A scratch portfolio outside every repository, its project `alpha` at <work>/b/repo in write mode `program` (`beta`,
# the present way's copy, stays on `files`), and `pqtickets serve` over it. Sets the environment both ways share; Stop-SzaParity puts it back.
function Start-SzaParity {
    param([Parameter(Mandatory)][string]$Template)
    $work = Join-Path ([IO.Path]::GetTempPath()) ('ticket-parity-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $state = @{
        Work = $work; Template = $Template; Portfolio = (Join-Path $work 'portfolio')
        Present = (Join-Path $work 'a\repo'); Program = (Join-Path $work 'b\repo'); Saved = @{}; Dll = (Build-SzaTicketApp)
    }
    $variables = @{
        SZA_PORTFOLIO_ROOT = $state.Portfolio; SZA_HARNESS_ROOT = $script:SzaParityHarness
        SZA_PQ_NO_PROJECTION = '1'; SZA_PQ_IN_SYNC = $null; SZA_SYNC_MODE = 'sync'; SZA_BLOCK_LINKS = $null; SZA_PROFILE_PATH = $null; SZA_PROJECT_ROOT = $null
        SZA_SPEC_CATALOG_DIR = $null; SZA_SKIP_RELEASE_QUEUE = $null; SZA_TICKET_ENGINE = $null; SZA_TICKET_IN_PROGRAM = $null
        SZA_TICKET_PROGRAM_TRACE = $null; SZA_CMD_TIMINGS_PATH = $null; SZA_CMD_TIMING_ORIGIN = $null
        SZA_AGENT_ID = 'parity'; SZA_AGENT_HOST_WALK = '0'; SZA_PQ_CROSS_AUDIT = $null; SZA_TICKET_SOURCE = $null
    }
    foreach ($name in $variables.Keys) {
        $state.Saved[$name] = [Environment]::GetEnvironmentVariable($name)
        [Environment]::SetEnvironmentVariable($name, $variables[$name])
    }
    Copy-SzaParityTree $Template $state.Program
    Write-SzaParityText (Join-Path $state.Portfolio 'repos.json') (@{ repos = @(@{ key = 'alpha'; path = $state.Program }, @{ key = 'beta'; path = $state.Present }) } | ConvertTo-Json -Depth 4)
    $null = & dotnet $state.Dll mode --write program --project alpha
    if ($LASTEXITCODE -ne 0) { throw 'pqtickets mode failed' }
    $state.Server = Start-SzaParityServer $state
    return $state
}

function Start-SzaParityServer($State) {
    $info = [Diagnostics.ProcessStartInfo]::new('dotnet')
    foreach ($a in $State.Dll, 'serve') { $info.ArgumentList.Add($a) }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $process = [Diagnostics.Process]::Start($info)
    for ($i = 0; $i -lt 100; $i++) {
        if ($null -ne (Invoke-SzaTicketEngine -Action info)) { break }
        Start-Sleep -Milliseconds 100
    }
    Close-SzaTicketEngine
    return $process
}

function Stop-SzaParityServer($State) {
    Close-SzaTicketEngine
    if ($State.Server -and -not $State.Server.HasExited) {
        $null = & dotnet $State.Dll stop
        if (-not $State.Server.WaitForExit(40000)) { $State.Server.Kill($true) }
    }
}

function Stop-SzaParity($State) {
    Stop-SzaParityServer $State
    foreach ($name in $State.Saved.Keys) { [Environment]::SetEnvironmentVariable($name, $State.Saved[$name]) }
    # The warm process stands in the fixture folder until the closed pipe ends it.
    for ($i = 0; $i -lt 30 -and [IO.Directory]::Exists($State.Work); $i++) {
        try { [IO.Directory]::Delete($State.Work, $true) } catch { Start-Sleep -Milliseconds 200 }
    }
}

# A fresh copy of the fixture, file times kept.
function Copy-SzaParityTree([string]$From, [string]$To) {
    [void][IO.Directory]::CreateDirectory($To)
    foreach ($file in [IO.Directory]::GetFiles($To, '*', 'AllDirectories')) { [IO.File]::Delete($file) }
    foreach ($file in [IO.Directory]::GetFiles($From, '*', 'AllDirectories')) {
        $target = Join-Path $To ([IO.Path]::GetRelativePath($From, $file))
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        [IO.File]::Copy($file, $target, $true)
    }
}

# Every file of a copy as relative path -> content, the named time stamps left out.
function Get-SzaParityTree([string]$Root, [string[]]$Roots) {
    $tree = [Collections.Generic.SortedDictionary[string, string]]::new([StringComparer]::Ordinal)
    $seen = @{}
    foreach ($file in ([IO.Directory]::GetFiles($Root, '*', 'AllDirectories') | Sort-Object)) {
        $name = [IO.Path]::GetRelativePath($Root, $file).Replace('\', '/')
        $bytes = [IO.File]::ReadAllBytes($file)
        # Latin-1 keeps every byte as one character, so the replacements below change nothing else.
        $text = [Text.Encoding]::Latin1.GetString($bytes)
        foreach ($r in $Roots) {
            $text = $text.Replace($r.Replace('\', '\\'), '<root>').Replace($r, '<root>').Replace($r.Replace('\', '/'), '<root>')
        }
        if ($name -like 'PLAN/*') { $text = $text -replace ((Get-Date -Format 'yy-MM-dd') + ' \d{2}:\d{2}'), '<now>' }
        if ($name -like 'PLAN/*.jsonl') { $text = $text -replace '"updated":"[^"]*"', '"updated":"-"' }
        if ($name -like 'temp/*') {
            $text = $text -replace '"(at|ts|time|updatedAt|timestampUtc|takenAt)":"[^"]*"', '"$1":"-"'
            $text = $text -replace '"(ms|pid|parentPid)":\d+', '"$1":0'
            if ($name -like 'temp/AGENT-CHAT/*') { $text = $text -replace '"name":"[a-z]+-[a-z]+-\d{4}-\d{4}"', '"name":"-"' }
            $name = $name -replace '\d{8}T\d{9}Z_', 'stamp_' -replace '_[0-9a-f]{4}\.json$', '.json'
            $seen[$name] = 1 + [int]$seen[$name]
            if ($seen[$name] -gt 1) { $name = "$name#$($seen[$name])" }
        }
        $tree[$name] = $text
    }
    return $tree
}

# The projection request of one project: its dirty spool entry, '' when there is none.
function Get-SzaParitySpool($State, [string]$Key, [string]$Root) {
    $path = Join-Path $State.Portfolio "run\dirty\$Key.json"
    if (-not [IO.File]::Exists($path)) { return '' }
    $text = [IO.File]::ReadAllText($path).Replace($Root.Replace('\', '\\'), '<root>').Replace($Root.Replace('\', '/'), '<root>')
    $text = $text -replace '"(nonce|firstAtUtc|updatedAtUtc)":"[^"]*"', '"$1":"-"' -replace '"seq":\d+', '"seq":0'
    return $text.Replace("`"repo`":`"$Key`"", '"repo":"-"')
}

function Get-SzaParityTimings([string]$Path) {
    if (-not [IO.File]::Exists($Path)) { return '' }
    return @([IO.File]::ReadAllLines($Path) | Where-Object { $_ } | ForEach-Object {
            $row = $_ | ConvertFrom-Json
            "$($row.cmd) $($row.repo) exit $($row.exit)"
        }) -join "`n"
}

# One run of a harness script on a copy, in a process of its own as a caller starts it.
function Invoke-SzaParityRun {
    param($State, [string]$Root, [string]$Script, [string[]]$Arguments, [hashtable]$Variables, [string]$Folder = '')
    $info = [Diagnostics.ProcessStartInfo]::new('pwsh')
    foreach ($a in @('-NoProfile', '-NonInteractive', '-File', (Join-Path $script:SzaParityHarness $Script)) + $Arguments) { $info.ArgumentList.Add($a) }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.WorkingDirectory = $Folder ? (Join-Path $Root $Folder) : $Root
    $info.Environment['SZA_PROJECT_ROOT'] = $Root
    foreach ($name in $Variables.Keys) { $info.Environment[$name] = [string]$Variables[$name] }
    $process = [Diagnostics.Process]::Start($info)
    $errors = $process.StandardError.ReadToEndAsync()
    $output = $process.StandardOutput.ReadToEnd()
    $process.WaitForExit()
    return @{ Code = $process.ExitCode; Out = $output; Err = $errors.Result }
}

# Output as text: colors and line wrapping are the console's, not the command's.
function ConvertTo-SzaParityOutput($Run, [string[]]$Roots) {
    $text = ($Run.Out + $Run.Err) -replace "`e\[[0-9;]*m", ''
    foreach ($r in $Roots) { $text = $text.Replace($r, '<root>').Replace($r.Replace('\', '/'), '<root>') }
    # CANONR-1565: the step and total times close-and-log.ps1 prints.
    $text = $text -replace '(?m)\b\d+ ms\b', '<n> ms' -replace '\b(Done in|FAILED in) [\d.,]+ s\b', '$1 <n> s'
    # The two copies are two projects of the scratch registry; their keys are all that may differ in a report line.
    $text = $text -replace '\b(alpha|beta)(?=:| is\b| has\b)', '<key>'
    $rows = @($text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    # CANONR-1567: opt-in for a suite whose command reports with Write-Error. The frame around the message names the
    # calling line, which through the program is the line that replays it.
    if ($script:SzaParityNoErrorFrame) {
        $rows = @($rows | Where-Object { $_ -notmatch '^(\|\s*~+|\d+ \|.*|Line \||[\w-]+: .+\.ps1:\d+)$' })
    }
    return (@($rows | Sort-Object -CaseSensitive) -join "`n")
}

# Makes one change both ways and returns what differs ('' list = parity), with the way the program side went
# (`program`, or `fallback <reason>`), the exit code, the output and whether any fixture file changed.
function Compare-SzaTicketWrite {
    param($State, [Parameter(Mandatory)][string[]]$Arguments, [string]$Script = 'spec_catalog/update.ps1', [hashtable]$Variables = @{},
        [string]$Folder = '')
    Copy-SzaParityTree $State.Template $State.Present
    Copy-SzaParityTree $State.Template $State.Program
    $roots = @($State.Present, $State.Program)
    $trace = Join-Path $State.Work 'trace.txt'
    if ([IO.File]::Exists($trace)) { [IO.File]::Delete($trace) }
    $timings = @((Join-Path $State.Work 'a.timings.jsonl'), (Join-Path $State.Work 'b.timings.jsonl'))
    foreach ($t in $timings) { if ([IO.File]::Exists($t)) { [IO.File]::Delete($t) } }
    $spoolDir = Join-Path $State.Portfolio 'run\dirty'
    if ([IO.Directory]::Exists($spoolDir)) { foreach ($f in [IO.Directory]::GetFiles($spoolDir)) { [IO.File]::Delete($f) } }

    $present = Invoke-SzaParityRun $State $State.Present $Script $Arguments ($Variables + @{ SZA_TICKET_ENGINE = 'off'; SZA_CMD_TIMINGS_PATH = $timings[0] }) $Folder
    $program = Invoke-SzaParityRun $State $State.Program $Script $Arguments ($Variables + @{ SZA_TICKET_PROGRAM_TRACE = $trace; SZA_CMD_TIMINGS_PATH = $timings[1] }) $Folder

    $differences = [Collections.Generic.List[string]]::new()
    if ($present.Code -ne $program.Code) { $differences.Add("exit code $($present.Code) / $($program.Code)") }
    $outA = ConvertTo-SzaParityOutput $present $roots
    $outB = ConvertTo-SzaParityOutput $program $roots
    if ($outA -cne $outB) { $differences.Add("output:`n$outA`n--- through the program:`n$outB") }
    $a = Get-SzaParityTree $State.Present $roots
    $b = Get-SzaParityTree $State.Program $roots
    foreach ($name in @($a.Keys) + @($b.Keys) | Sort-Object -Unique) {
        if (-not $a.ContainsKey($name)) { $differences.Add("only through the program: $name") }
        elseif (-not $b.ContainsKey($name)) { $differences.Add("only the present way: $name") }
        elseif ($a[$name] -cne $b[$name]) {
            $differences.Add("bytes differ: $name")
            if ($env:SZA_PARITY_SHOW) { $differences.Add("A=$($a[$name])`nB=$($b[$name])") }
        }
    }
    if ((Get-SzaParityTimings $timings[0]) -cne (Get-SzaParityTimings $timings[1])) {
        $differences.Add("timing rows: '$(Get-SzaParityTimings $timings[0])' / '$(Get-SzaParityTimings $timings[1])'")
    }
    $spoolA = Get-SzaParitySpool $State 'beta' $State.Present
    $spoolB = Get-SzaParitySpool $State 'alpha' $State.Program
    if ($spoolA -cne $spoolB) { $differences.Add("projection request: '$spoolA' / '$spoolB'") }
    # Untouched: every file of the fixture is in the program's copy with its bytes, time stamps included.
    $untouched = @([IO.Directory]::GetFiles($State.Template, '*', 'AllDirectories') | Where-Object {
            $copy = Join-Path $State.Program ([IO.Path]::GetRelativePath($State.Template, $_))
            -not [IO.File]::Exists($copy) -or [Convert]::ToBase64String([IO.File]::ReadAllBytes($_)) -cne [Convert]::ToBase64String([IO.File]::ReadAllBytes($copy))
        }).Count -eq 0
    return @{
        Differences = @($differences)
        Way = if ([IO.File]::Exists($trace)) { [IO.File]::ReadAllText($trace).Trim() } else { '' }
        Code = $program.Code; Output = $outB; Untouched = $untouched; Spool = $spoolB
    }
}
