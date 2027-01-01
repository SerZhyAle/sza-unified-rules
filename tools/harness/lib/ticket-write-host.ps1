#requires -Version 7.0
# The warm PowerShell process of pqtickets for the actions `update` (CANONR-1544), `insert` and `capture`
# (CANONR-1547). One per project: it loads the ticket libraries once and runs spec_catalog/update.ps1, insert.ps1 or
# capture-draft.ps1 in this process for every request, so the checks, the refusal texts,
# the exit codes and the files written are that script's own. Requests and answers are one JSON line each on the pipe
# the program opened. A change that needs more than the program covers is answered supported:false and not run.
param(
    [Parameter(Mandatory)][string] $Pipe,
    [Parameter(Mandatory)][string] $Harness,
    [Parameter(Mandatory)][string] $Root
)

$env:SZA_PROJECT_ROOT = $Root
Set-Location -LiteralPath $Root
. (Join-Path $Harness 'spec_catalog\_lib.ps1')
foreach ($part in '_lib-write.ps1', '_status-sets.ps1', '_plan-ledger.ps1', '_quiz-questions.ps1', '_research-items.ps1') {
    . Import-SzaSpecCatalogPart $part
}
. (Join-Path $Harness 'spec_catalog\_block-links-hook.ps1')
. (Join-Path $Harness 'lib\ticket-engine.ps1')
# CANONR-1546: in this process the block-link tools and the status changes they make run here, not in new processes.
[AppDomain]::CurrentDomain.SetData('SzaTicketWarm', $true)
# CANONR-1545: ledger lines Format-CatalogLines has produced here; a row that has not changed is not shaped again.
[AppDomain]::CurrentDomain.SetData('SzaCatalogLines', [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal))
$updateScript = Join-Path $Harness 'spec_catalog\update.ps1'
$blockScript = Join-Path $Harness 'spec_catalog\block-links.ps1'
$newScripts = @{ insert = (Join-Path $Harness 'spec_catalog\insert.ps1'); capture = (Join-Path $Harness 'spec_catalog\capture-draft.ps1') }
# CANONR-1565: the other writer scripts a caller may name (`WriterScript`); a name not listed here is not run.
$writerScripts = @{ close = (Join-Path $Harness 'spec_catalog\close.ps1'); delete = (Join-Path $Harness 'spec_catalog\delete.ps1'); 'plan-tick' = (Join-Path $Harness 'spec_catalog\plan-tick.ps1') }
# CANONR-1568: the header lines the tools write into an existing ticket.
$writerScripts['header-line'] = Join-Path $Harness 'spec_catalog\header-line.ps1'
# CANONR-1566: the batch writers.
foreach ($name in 'bulk-update', 'archive') { $writerScripts[$name] = Join-Path $Harness "spec_catalog\$name.ps1" }
$ownEnvironment = [Environment]::GetEnvironmentVariables()

# Replaces the environment of this process: a check reads the caller's variables, not those of the program.
function Set-HostEnvironment($Variables) {
    foreach ($name in @([Environment]::GetEnvironmentVariables().Keys)) {
        if (-not $Variables.Contains($name)) { [Environment]::SetEnvironmentVariable($name, $null) }
    }
    foreach ($name in @($Variables.Keys)) {
        if ($name -and -not $name.StartsWith('=')) { [Environment]::SetEnvironmentVariable($name, [string]$Variables[$name]) }
    }
}

# Why this change is left to the caller's own run of the script, or '' when the program makes it.
function Get-UnsupportedReason($Change) {
    if ($Change.ContainsKey('Sync') -and $Change['Sync']) { return 'sync' }
    # -Check writes nothing, so none of the effects below happens.
    if ($Change.ContainsKey('Check') -and $Change['Check']) { return '' }
    if (Get-SzaEnv 'SPEC_CATALOG_DIR') { return 'alternate-catalog' }
    # CANONR-1545: the release plan, the archive ledger and the projection request are the script's own writes in this
    # process. In async mode the portfolio queue is only asked for (the dirty spool and its flusher); the synchronous
    # escape hatch rewrites that file inline, and this process does not.
    # CANONR-1546: the home move of the spec file and the block links are the script's own work in this process too.
    $projects = -not (Get-SzaEnv 'SKIP_RELEASE_QUEUE') -and $env:SZA_PQ_IN_SYNC -ne '1' -and $env:SZA_PQ_NO_PROJECTION -ne '1'
    if ($projects -and (Get-SzaSyncMode) -ceq 'sync') { return 'projection' }
    return ''
}

function ConvertTo-HostLine($Item) {
    if ($Item -is [Management.Automation.InformationRecord]) {
        $data = $Item.MessageData
        if ($data -is [Management.Automation.HostInformationMessage]) {
            $color = if ($null -ne $data.ForegroundColor) { [string]$data.ForegroundColor } else { '' }
            return @{ s = 'host'; t = [string]$data.Message; c = $color }
        }
        return @{ s = 'host'; t = [string]$data; c = '' }
    }
    if ($Item -is [Management.Automation.WarningRecord]) { return @{ s = 'warn'; t = [string]$Item.Message } }
    if ($Item -is [Management.Automation.ErrorRecord]) { return @{ s = 'error'; t = [string]$Item } }
    if ($Item -is [Management.Automation.VerboseRecord] -or $Item -is [Management.Automation.DebugRecord]) { return $null }
    return @{ s = 'out'; t = [string]$Item }
}

# A refusal leaves update.ps1 through its trap, past Exit-CatalogLock. A process that ends releases the lock; this one
# goes on, so whatever the run still holds is released here.
function Clear-HeldCatalogLock {
    $mutex = [Threading.Mutex]::new($false, (Get-CatalogMutexName))
    try { while ($true) { $mutex.ReleaseMutex() } }
    catch { }
    finally { $mutex.Dispose(); Add-CatalogLockHeld -1000 }
}

function Invoke-Change($Request) {
    $variables = $Request['env']
    # What a process started by the run and outliving it is given back (Start-SzaSyncFlusherIfNeeded).
    [AppDomain]::CurrentDomain.SetData('SzaTicketCallerRoot', $variables['SZA_PROJECT_ROOT'])
    $variables['SZA_PROJECT_ROOT'] = $Root
    # CANONR-1546: the projects whose write queue this chain of requests holds. A status change of another project made
    # on the way may ask the program; one of a project named here writes by itself.
    $held = @(if ($variables['SZA_TICKET_IN_PROGRAM'] -eq '1') { "$($variables['SZA_TICKET_LANES'])" -split ';' | Where-Object { $_ } })
    $variables['SZA_TICKET_IN_PROGRAM'] = '1'
    $timingDepth = [int]$variables['SZA_TICKET_TIMING_DEPTH']
    $variables.Remove('SZA_TICKET_TIMING_DEPTH')
    Set-HostEnvironment $variables
    $env:SZA_TICKET_LANES = @($held + (Get-SzaTicketProjectKey $Root)) -join ';'
    Set-Location -LiteralPath $Root
    [AppDomain]::CurrentDomain.SetData('SzaCommandTimingDepth', $timingDepth)
    [AppDomain]::CurrentDomain.SetData('SzaCommandTimer', $null)
    # A new process has no file cache, and this one answers as a new process does.
    Clear-SzaJsonlCache
    $texts = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoTextStore')
    if ($null -ne $texts) { $texts.Map.Clear() }

    $change = $Request['params']
    $reason = Get-UnsupportedReason $change
    if ($reason) { return @{ supported = $false; reason = $reason } }

    $splat = @{}
    $script = $updateScript
    if ($change.ContainsKey('BlockCheck')) {
        # CANONR-1546: the release of tickets of this project that another project's blocker holds.
        $script = $blockScript
        $splat = @{ Check = $true; Id = [string]$change['Id']; Was = [string]$change['Was']; DryRun = [bool]$change['DryRun'] }
    }
    else {
        foreach ($name in $change.Keys) { $splat[$name] = $change[$name] }
        if ($splat.ContainsKey('WriterScript')) {
            $script = $writerScripts[[string]$splat['WriterScript']]
            if (-not $script) { return @{ supported = $false; reason = 'writer-script' } }
            $splat.Remove('WriterScript')
        }
        foreach ($name in 'Sync', 'Check', 'AllowClosedDuplicate', 'AwaitApproval') {
            if ($splat.ContainsKey($name)) { $splat[$name] = [switch][bool]$splat[$name] }
        }
    }
    # CANONR-1547: a new ticket. The script stands in the caller's folder, so its relative paths are the caller's.
    $verb = "$($Request['verb'])"
    $creates = $newScripts.ContainsKey($verb)
    if ($creates) { $script = $newScripts[$verb] }
    # A new ticket and a named writer may name files (-TextFile, -BatchFile): their relative paths are the caller's.
    $standsWithCaller = $creates -or $change.ContainsKey('WriterScript')
    if ($standsWithCaller) {
        $here = "$($Request['cwd'])"
        if ($here -and [IO.Directory]::Exists($here)) { Set-Location -LiteralPath $here }
        $processHere = "$($Request['processCwd'])"
        if ($processHere -and [IO.Directory]::Exists($processHere)) { [Environment]::CurrentDirectory = $processHere }
    }
    $lines = [Collections.Generic.List[object]]::new()
    $console = [IO.StringWriter]::new()
    $stdout = [Console]::Out
    $global:LASTEXITCODE = 0
    try {
        [Console]::SetOut($console)
        Invoke-WithSpecCatalogReuse { & $script @splat *>&1 } | ForEach-Object { $lines.Add((ConvertTo-HostLine $_)) }
        $code = $global:LASTEXITCODE
    }
    catch {
        if (-not $creates) { throw }
        # A new ticket may be half made: a second run by the caller would be the worse answer.
        $lines.Add(@{ s = 'error'; t = "$_" })
        $code = 1
    }
    finally {
        [Console]::SetOut($stdout)
        Clear-HeldCatalogLock
        # This process holds no folder of a caller between requests.
        if ($standsWithCaller) {
            [Environment]::CurrentDirectory = $Root
            Set-Location -LiteralPath $Root
        }
    }
    if ($console.ToString()) { $lines.Add(@{ s = 'host'; t = $console.ToString().TrimEnd(); c = '' }) }
    return @{ supported = $true; exit = $code; output = @($lines | Where-Object { $null -ne $_ }) }
}

$client = [IO.Pipes.NamedPipeClientStream]::new('.', $Pipe, [IO.Pipes.PipeDirection]::InOut,
    ([IO.Pipes.PipeOptions]::Asynchronous -bor [IO.Pipes.PipeOptions]::CurrentUserOnly))
$client.Connect(15000)
$reader = [IO.StreamReader]::new($client, [Text.UTF8Encoding]::new($false))
while ($null -ne ($line = $reader.ReadLine())) {
    try {
        $answer = Invoke-Change ($line | ConvertFrom-Json -AsHashtable -DateKind String)
    }
    catch {
        # Nothing was run or the run itself failed: the caller goes the present way.
        $answer = @{ supported = $false; reason = "host error: $($_.Exception.Message)" }
    }
    finally { Set-HostEnvironment $ownEnvironment }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($answer | ConvertTo-Json -Compress -Depth 5) + "`n")
    $client.Write($bytes, 0, $bytes.Length)
    $client.Flush()
}
exit 0
