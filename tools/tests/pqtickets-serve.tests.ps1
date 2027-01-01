#requires -Version 7.0
<#
.SYNOPSIS
    `pqtickets serve` and its PowerShell client over two fixture projects (CANONR-1537).
.DESCRIPTION
    Compiles the app with Roslyn into temp/pqtickets-suite (shared with the store suite), then serves a scratch
    portfolio. Its pipe name comes from that root, so a live program is not touched.
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$app = Join-Path $repo 'tools/harness/portfolio/gui/tickets'
$build = Join-Path $repo 'temp/pqtickets-suite'
$work = Join-Path $build "serve-$PID"
$script:failed = 0
$script:cases = 0
. (Join-Path $repo 'tools/harness/lib/ticket-engine.ps1')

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

function Open-Raw {
    $pipe = [IO.Pipes.NamedPipeClientStream]::new('.', (Get-SzaTicketPipeName), [IO.Pipes.PipeDirection]::InOut, [IO.Pipes.PipeOptions]::Asynchronous)
    $pipe.Connect(3000)
    return $pipe
}

function Send-Raw($Pipe, [string]$Text) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    $Pipe.Write($bytes, 0, $bytes.Length)
}

function Read-Raw($Pipe) {
    $read = [IO.StreamReader]::new($Pipe, [Text.UTF8Encoding]::new($false), $false, 4096, $true).ReadLineAsync()
    if (-not $read.Wait(3000) -or $null -eq $read.Result) { return $null }
    return $read.Result | ConvertFrom-Json
}

$saved = $env:SZA_PORTFOLIO_ROOT
$savedEngine = $env:SZA_TICKET_ENGINE
$server = $null
try {
    $script:dll = Build-App
    $portfolio = Join-Path $work 'portfolio'
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:SZA_TICKET_ENGINE = $null
    $alpha = Join-Path $work 'alpha'
    $beta = Join-Path $work 'beta'
    Write-Text "$portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = $alpha }) } | ConvertTo-Json -Depth 4)
    $first = '{"id":"S0001","name":"first","status":"Draft","file":"PLAN/S0001_first.md","formerIds":["S0007"]}'
    $journal = "$alpha/PLAN/spec-catalog.jsonl"
    Write-Text $journal "$first`n"
    Write-Text "$alpha/PLAN/S0001_first.md" "# first`n`n- [x] **Step 1: a**`n- [ ] **Step 2: b**`n"
    Write-Text "$beta/PLAN/spec-catalog.jsonl" "{`"id`":`"S0002`",`"name`":`"b`",`"status`":`"Draft`"}`n"

    $watch = [Diagnostics.Stopwatch]::StartNew()
    Assert-That ($null -eq (Invoke-SzaTicketEngine -Action info)) 'no program: the client returns $null'
    Assert-That ($watch.ElapsedMilliseconds -lt 1000) "no program: no wait ($($watch.ElapsedMilliseconds) ms)"

    # Started below normal, as the task scheduler and a robot pass start it: the program raises itself.
    $self = [Diagnostics.Process]::GetCurrentProcess()
    $class = $self.PriorityClass
    try { $self.PriorityClass = 'BelowNormal'; $server = Start-Serve } finally { $self.PriorityClass = $class }
    $info = $null
    for ($i = 0; $i -lt 50 -and $null -eq $info; $i++) { $info = Invoke-SzaTicketEngine -Action info; if ($null -eq $info) { Start-Sleep -Milliseconds 100 } }
    Assert-That ($info.pid -eq $server.Id -and $info.rows.ticket -eq 1) "info: $($info | ConvertTo-Json -Compress)"
    $server.Refresh()
    Assert-That ($server.PriorityClass -eq 'Normal') "runs at normal priority: $($server.PriorityClass)"

    $second = Start-Serve
    Assert-That ($second.WaitForExit(5000) -and $second.ExitCode -eq 4) 'a second instance refuses'

    $pipe = Open-Raw
    $rules = @([IO.Pipes.PipesAclExtensions]::GetAccessControl($pipe).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    Assert-That ($rules.Count -ge 1 -and @($rules | Where-Object { $_.IdentityReference.Value -ne $me }).Count -eq 0) "access list: $($rules.IdentityReference.Value -join ', ')"

    # A client that stops in the middle of a line holds nobody up.
    Send-Raw $pipe '{"v":1,'
    $watch.Restart()
    $got = Invoke-SzaTicketEngine -Action get -Arguments @{ id = 'alpha:S0007' }
    Assert-That ($got.id -eq 'S0001' -and $got.alias -eq 'former' -and $watch.ElapsedMilliseconds -lt 1000) "get beside a slow client: $($watch.ElapsedMilliseconds) ms"
    Send-Raw $pipe "`"id`":5,`"action`":`"nothing`"}`n"
    $answer = Read-Raw $pipe
    Assert-That (-not $answer.ok -and $answer.id -eq 5 -and $answer.error.code -eq 'unknown-action') "unknown action: $($answer | ConvertTo-Json -Compress)"
    Send-Raw $pipe ('x' * (16MB + 1))
    Assert-That ((Read-Raw $pipe).error.code -eq 'line-too-long') 'too long line'
    $pipe.Dispose()

    $rows = Invoke-SzaTicketEngine -Action rows -Arguments @{ project = 'alpha' }
    Assert-That (@($rows.rows).Count -eq 1 -and $rows.rows[0] -ceq $first) "rows are the file's bytes: $($rows.rows)"

    $start = Invoke-SzaTicketEngine -Action wait -Arguments @{ timeoutMs = 0 }
    $watch.Restart()
    $none = Invoke-SzaTicketEngine -Action wait -Arguments @{ since = $start.change; timeoutMs = 300 }
    Assert-That ($none.timedOut -and $watch.ElapsedMilliseconds -ge 280 -and $watch.ElapsedMilliseconds -lt 2000) "wait ends at timeoutMs: $($watch.ElapsedMilliseconds) ms"

    # Two writes between two calls: since loses neither.
    $approved = $first.Replace('Draft', 'Approved')
    Write-Text $journal "$approved`n"
    $watch.Restart()
    $one = Invoke-SzaTicketEngine -Action wait -Arguments @{ since = $start.change; project = 'alpha'; kinds = @('status'); timeoutMs = 3000 }
    Assert-That (-not $one.timedOut -and $one.tickets[0].status -eq 'Approved' -and $watch.ElapsedMilliseconds -lt 1000) "wait wakes on a ledger write: $($watch.ElapsedMilliseconds) ms"
    Write-Text "$alpha/PLAN/S0001_first/PHASE_01__a.md" "### Step 01.1 - x`n**Status:** ``[x]`` done`n"
    $steps = Invoke-SzaTicketEngine -Action wait -Arguments @{ since = $one.change; id = 'alpha:S0001'; kinds = @('steps'); timeoutMs = 3000 }
    Assert-That (-not $steps.timedOut -and $steps.ticket.steps -eq 2) "steps of both layouts: $($steps | ConvertTo-Json -Compress -Depth 5)"
    $both = Invoke-SzaTicketEngine -Action wait -Arguments @{ since = $start.change; timeoutMs = 0 }
    Assert-That (@($both.tickets[0].kinds) -contains 'status' -and @($both.tickets[0].kinds) -contains 'steps') "since loses no change: $($both.tickets[0].kinds)"
    Assert-That ((Invoke-SzaTicketEngine -Action wait -Arguments @{ since = 5; timeoutMs = 3000 }).reset) 'a number of another run says reset'
    $rows = Invoke-SzaTicketEngine -Action rows -Arguments @{ project = 'alpha' }
    Assert-That ($rows.rows[0] -ceq $approved) 'rows follow the file'

    # A row added, another reordered: only the new one is read, and the rows stay the file's.
    $third = '{"id":"S0003","name":"third","status":"Draft","file":"PLAN/S0003_third.md"}'
    Write-Text "$alpha/PLAN/S0003_third.md" "# third`n"
    Write-Text $journal "$third`n$approved`n"
    $rows = Invoke-SzaTicketEngine -Action rows -Arguments @{ project = 'alpha' }
    Assert-That (($rows.rows -join "`n") -ceq "$third`n$approved" -and (Invoke-SzaTicketEngine -Action get -Arguments @{ id = 'alpha:S0007' }).id -eq 'S0001') "incremental load: $($rows.rows)"

    # CANONR-1525: two writes of one size within one step of the system clock leave the same size and time.
    $tick = [DateTime]::UtcNow.AddMilliseconds(300)
    $seen = foreach ($word in 'In Progress', 'Implemented', 'In Progress') {
        $written = $first.Replace('Draft', $word)
        Write-Text $journal "$third`n$written`n"
        [IO.File]::SetLastWriteTimeUtc($journal, $tick)
        (Get-SzaTicketRow -Project alpha -Id S0001) -ceq $written
        (Invoke-SzaTicketEngine -Action rows -Arguments @{ project = 'alpha' }).rows[1] -ceq $written
    }
    Assert-That (@($seen | Where-Object { -not $_ }).Count -eq 0) "a second write of the same size and time is seen: $($seen -join ', ')"

    # The runner's look right after a pass shows the write made a moment ago, whatever the watcher did.
    $seen = foreach ($word in 'Tactical', 'In Progress', 'Implemented', 'Approved') {
        $written = $first.Replace('Draft', $word)
        Write-Text $journal "$third`n$written`n"
        (Get-SzaTicketRow -Project alpha -Id S0001) -ceq $written
    }
    Assert-That (@($seen | Where-Object { -not $_ }).Count -eq 0) "a fresh row after each write: $($seen -join ', ')"
    Assert-That ((Get-SzaTicketRow -Project alpha -Id S0007) -ceq $approved) 'a fresh row by a former id'
    Assert-That ($null -eq (Get-SzaTicketRow -Project alpha -Id S0404) -and $null -eq (Get-SzaTicketRow -Project nobody -Id S0001)) 'no row: $null, the caller starts select.ps1'

    # The runner's own function, taken from its script: the program's row, and select.ps1 only without the program.
    $tree = [Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'tools/harness/batch/run-spec-queue.ps1'), [ref]$null, [ref]$null)
    $look = $tree.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-RunnerStatusLook' }, $true)
    . ([scriptblock]::Create($look.Extent.Text))
    $ticketProject = 'alpha'
    $select = "$work/select.ps1"
    Write-Text $select 'param($Id, $Format) "started for $Id"'
    Assert-That ((Invoke-RunnerStatusLook 'S0001') -ceq $approved) 'the runner takes the row from the program'
    $env:SZA_TICKET_ENGINE = 'off'
    Assert-That ((Invoke-RunnerStatusLook 'S0001').Trim() -ceq 'started for S0001') 'without the program the runner starts select.ps1'
    $env:SZA_TICKET_ENGINE = $null

    # A project added to the registry is followed without a restart.
    $last = (Invoke-SzaTicketEngine -Action wait -Arguments @{ timeoutMs = 0 }).change
    Write-Text "$portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = $alpha }, @{ key = 'beta'; path = $beta }) } | ConvertTo-Json -Depth 4)
    $added = Invoke-SzaTicketEngine -Action wait -Arguments @{ since = $last; timeoutMs = 3000 }
    Assert-That (@($added.tickets | Where-Object project -eq 'beta').Count -eq 1 -and (Invoke-SzaTicketEngine -Action counts).beta.active.Draft -eq 1) 'new project followed'

    Assert-That ((Invoke-SzaTicketEngine -Action compare).differences -eq 0) 'compare over the pipe'
    Assert-That ([IO.File]::ReadAllText("$portfolio/tickets/compare.jsonl") -match '"differences":0') 'compare log line'

    $env:SZA_TICKET_ENGINE = 'off'
    Assert-That ($null -eq (Invoke-SzaTicketEngine -Action info) -and $null -eq (Get-SzaTicketRow -Project alpha -Id S0001)) 'off: the client returns $null'
    $env:SZA_TICKET_ENGINE = $null

    # CANONR-1525: one ticket file held closed stops neither another project nor its own rows, and what could not be
    # read is read once the file opens, with no further write.
    function Find-Word([string]$Word, [int]$Tries) {
        for ($i = 0; $i -lt $Tries; $i++) {
            if ((Invoke-SzaTicketEngine -Action search -Arguments @{ words = $Word }).total -ge 1) { return $true }
            Start-Sleep -Milliseconds 100
        }
        return $false
    }
    $held = [IO.File]::Open("$alpha/PLAN/S0001_first.md", 'Open', 'ReadWrite', 'None')
    $mark = (Invoke-SzaTicketEngine -Action wait -Arguments @{ timeoutMs = 0 }).change
    Write-Text "$beta/PLAN/spec-catalog.jsonl" "{`"id`":`"S0002`",`"name`":`"b`",`"status`":`"Approved`",`"file`":`"PLAN/S0002_b.md`"}`n"
    $other = Invoke-SzaTicketEngine -Action wait -Arguments @{ since = $mark; project = 'beta'; kinds = @('status'); timeoutMs = 3000 }
    Assert-That (-not $other.timedOut) 'a locked file holds no other project'
    Write-Text $journal "$third`n$($first.Replace('Draft', 'Tactical'))`n"
    $own = Invoke-SzaTicketEngine -Action wait -Arguments @{ since = $mark; project = 'alpha'; kinds = @('status'); timeoutMs = 3000 }
    Assert-That (-not $own.timedOut -and (Invoke-SzaTicketEngine -Action get -Arguments @{ id = 'alpha:S0001'; fresh = $true }).status -eq 'Tactical') 'a locked file holds no row of its own project'
    $held.Dispose()

    $notes = "$alpha/PLAN/S0003_third/notes.md"
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $notes))
    # Moved in while held against readers: the move is the only event, so nothing later says it opened.
    Write-Text "$work/held.md" "heldword`n"
    $held = [IO.File]::Open("$work/held.md", 'Open', 'ReadWrite', 'Delete')
    [IO.File]::Move("$work/held.md", $notes)
    Start-Sleep -Milliseconds 200
    $held.Dispose()
    Assert-That (Find-Word 'heldword' 120) 'a file that was locked while indexed is read later'

    # A text companion marks its project at once, and a ledger folder made anew is watched again.
    Write-Text "$alpha/PLAN/S0003_third/run.log" "loggedword`n"
    Assert-That (Find-Word 'loggedword' 30) 'a .log companion is indexed at once'
    [IO.Directory]::Delete("$beta/PLAN", $true)
    Start-Sleep -Milliseconds 100
    Write-Text "$beta/PLAN/spec-catalog.jsonl" "{`"id`":`"S0002`",`"name`":`"b`",`"status`":`"Draft`",`"file`":`"PLAN/S0002_b.md`"}`n"
    Write-Text "$beta/PLAN/S0002_b.md" "# b`n"
    # The sweep makes a lost watcher again; waiting for it is not for a test.
    Write-Text "$portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = $alpha }, @{ key = 'beta'; path = $beta }, @{ key = 'gone'; path = "$work/gone" }) } | ConvertTo-Json -Depth 4)
    Start-Sleep -Milliseconds 300
    Write-Text "$beta/PLAN/S0002_b/notes.txt" "remadeword`n"
    Assert-That (Find-Word 'remadeword' 30) 'a folder made anew is watched'

    # A start with a ticket file locked reads everything else.
    $null = Invoke-SzaTicketEngine -Action stop
    $null = $server.WaitForExit(5000)
    Close-SzaTicketEngine
    $held = [IO.File]::Open("$alpha/PLAN/S0001_first.md", 'Open', 'ReadWrite', 'None')
    $server = Start-Serve
    $info = $null
    for ($i = 0; $i -lt 50 -and $null -eq $info; $i++) { $info = Invoke-SzaTicketEngine -Action info; if ($null -eq $info) { Start-Sleep -Milliseconds 100 } }
    Assert-That (-not $server.HasExited -and (Invoke-SzaTicketEngine -Action get -Arguments @{ id = 'alpha:S0003' }).id -eq 'S0003') 'a start with a locked file serves'
    $mark = (Invoke-SzaTicketEngine -Action wait -Arguments @{ timeoutMs = 0 }).change
    $held.Dispose()
    $read = Invoke-SzaTicketEngine -Action wait -Arguments @{ since = $mark; id = 'alpha:S0001'; kinds = @('content'); timeoutMs = 10000 }
    Assert-That (-not $read.timedOut) 'the file is read once it opens, with no write'

    # Killed during a wait: $null, no error and no hang. The kill runs on another thread while the client waits.
    $now = (Invoke-SzaTicketEngine -Action wait -Arguments @{ timeoutMs = 0 }).change
    $killer = [Diagnostics.Process]::Start([Diagnostics.ProcessStartInfo]@{ FileName = 'pwsh'; Arguments = "-NoProfile -Command `"Start-Sleep -Milliseconds 100; Stop-Process -Id $($server.Id) -Force`""; CreateNoWindow = $true })
    $watch.Restart()
    $dead = Invoke-SzaTicketEngine -Action wait -Arguments @{ since = $now; timeoutMs = 10000 }
    Assert-That ($null -eq $dead -and $watch.ElapsedMilliseconds -lt 5000) "killed during wait: $($watch.ElapsedMilliseconds) ms $($dead | ConvertTo-Json -Compress -Depth 5) since $now"
    $killer.WaitForExit()
}
finally {
    Close-SzaTicketEngine
    if ($server -and -not $server.HasExited) { $server.Kill() }
    if ($server) { $null = $server.WaitForExit(3000) }
    $env:SZA_PORTFOLIO_ROOT = $saved
    $env:SZA_TICKET_ENGINE = $savedEngine
    if ([IO.Directory]::Exists($work)) { [IO.Directory]::Delete($work, $true) }
}

if ($script:failed) { Write-Host "pqtickets-serve: $($script:failed) of $($script:cases) cases FAILED" -ForegroundColor Red; exit 1 }
Write-Host "pqtickets-serve: $($script:cases) cases passed" -ForegroundColor Green
exit 0
