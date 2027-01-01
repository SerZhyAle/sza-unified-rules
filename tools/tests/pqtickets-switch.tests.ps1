#requires -Version 7.0
<#
.SYNOPSIS
    The pick and write modes of pqtickets, its evidence report and ticket-switch.ps1 (CANONR-1543).
.DESCRIPTION
    Compiles the app with Roslyn into temp/pqtickets-suite (shared with the store suite). The scratch portfolio lies in
    the user's temp folder, because the portfolio root may not be inside a repository; its pipe name comes from that
    root, so a live program is not touched.
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$app = Join-Path $repo 'tools/harness/portfolio/gui/tickets'
$build = Join-Path $repo 'temp/pqtickets-suite'
$switch = Join-Path $repo 'tools/harness/portfolio/ticket-switch.ps1'
$work = Join-Path ([IO.Path]::GetTempPath()) "pqtickets-switch-$PID"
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

function Write-Text([string]$Path, [string]$Text) {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function Start-Serve {
    $info = [Diagnostics.ProcessStartInfo]::new('dotnet')
    foreach ($a in $script:dll, 'serve') { $info.ArgumentList.Add($a) }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $process = [Diagnostics.Process]::Start($info)
    for ($i = 0; $i -lt 50; $i++) {
        if ($null -ne (Invoke-SzaTicketEngine -Action info)) { break }
        Start-Sleep -Milliseconds 100
    }
    return $process
}

function Stop-Serve($Process) {
    Close-SzaTicketEngine
    $null = & dotnet $script:dll stop
    $null = $Process.WaitForExit(5000)
}

# The mode file itself once it exists (one process start less per look); the command before that.
function Get-Modes {
    $file = "$portfolio/tickets/mode.json"
    if (-not [IO.File]::Exists($file)) { return (& dotnet $script:dll mode --json | ConvertFrom-Json).projects }
    # A project nobody ever switched has no entry: it is on the files.
    $set = ([IO.File]::ReadAllText($file) | ConvertFrom-Json -AsHashtable).projects
    $all = @{}
    foreach ($key in 'alpha', 'beta') { $all[$key] = if ($set.Contains($key)) { $set[$key] } else { @{ pick = 'files'; write = 'files' } } }
    return $all
}

# Comparison lines every half hour (or at the named hours back), ending now.
function Write-Night([int]$Differences = 0, [double[]]$HoursBack = @(0..26 | ForEach-Object { $_ / 2 })) {
    $lines = $HoursBack | Sort-Object -Descending | ForEach-Object {
        '{"time":"' + [DateTimeOffset]::Now.AddHours(-$_).ToString('o') + '","differences":' + $Differences + ',"ms":500}'
    }
    Write-Text "$portfolio/tickets/compare.jsonl" (($lines -join "`n") + "`n")
}

# In this process: a new pwsh per call would keep the suite out of the fast tier.
function Invoke-Switch([hashtable]$Arguments) {
    $errors = [IO.StringWriter]::new()
    $console = [Console]::Error
    [Console]::SetError($errors)
    try { $out = & $switch @Arguments -Exe $script:dll *>&1 }
    finally { [Console]::SetError($console) }
    return [pscustomobject]@{ code = $LASTEXITCODE; text = ($out | Out-String) + $errors.ToString() }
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
    Write-Text "$portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = $alpha }, @{ key = 'beta'; path = $beta }) } | ConvertTo-Json -Depth 4)
    Write-Text "$alpha/PLAN/spec-catalog.jsonl" "{`"id`":`"S0001`",`"name`":`"a`",`"status`":`"Draft`"}`n"
    Write-Text "$beta/PLAN/spec-catalog.jsonl" "{`"id`":`"S0002`",`"name`":`"b`",`"status`":`"Draft`"}`n"
    $null = & dotnet $script:dll load

    $modes = Get-Modes
    Assert-That ($modes.alpha.pick -eq 'files' -and $modes.alpha.write -eq 'files' -and $modes.beta.pick -eq 'files' -and -not [IO.File]::Exists("$portfolio/tickets/mode.json")) 'modes start as files'
    $null = & dotnet $script:dll mode --pick program 2>&1
    Assert-That ($LASTEXITCODE -eq 2) 'a change without --project or --all is refused'

    $server = Start-Serve
    $since = (Invoke-SzaTicketEngine -Action wait -Arguments @{ timeoutMs = 0 }).change
    $null = & dotnet $script:dll mode --pick program --project alpha
    $told = Invoke-SzaTicketEngine -Action wait -Arguments @{ since = $since; timeoutMs = 3000 }
    Assert-That (-not $told.timedOut -and $told.modes.alpha.pick -eq 'program' -and @($told.tickets).Count -eq 0) "a waiting client learns of it: $($told | ConvertTo-Json -Compress -Depth 5)"
    Stop-Serve $server
    $server = Start-Serve
    $info = Invoke-SzaTicketEngine -Action info
    Assert-That ($info.modes.alpha.pick -eq 'program' -and $info.modes.alpha.write -eq 'files' -and $info.modes.beta.pick -eq 'files') 'a mode survives a restart and changes one project only'
    Stop-Serve $server
    $server = $null
    Assert-That ([IO.File]::ReadAllText("$portfolio/tickets/mode.jsonl") -match '"caller":".+","project":"alpha"') 'the change is logged with its caller'
    $null = & dotnet $script:dll mode --pick files --project alpha

    Write-Night -HoursBack 24, 0
    $null = & dotnet $script:dll evidence
    Assert-That ($LASTEXITCODE -eq 1) 'two lines a day apart are not a night'
    Write-Night
    $report = & dotnet $script:dll evidence | Out-String
    Assert-That ($LASTEXITCODE -eq 0 -and $report -match 'evidence: clean') "a clean night: $report"

    $before = [IO.File]::ReadAllText("$portfolio/tickets/mode.json")
    $plan = Invoke-Switch @{ Pick = 'program'; All = $true }
    Assert-That ($plan.code -eq 0 -and $plan.text -match 'nothing changed' -and [IO.File]::ReadAllText("$portfolio/tickets/mode.json") -ceq $before) "without -Apply nothing changes: $($plan.text)"

    Write-Text "$portfolio/run/worker-1.json" "{`"pid`":$PID,`"repository`":`"alpha`",`"ticket`":`"S0001`"}"
    $held = Invoke-Switch @{ Pick = 'program'; All = $true; Apply = $true }
    Assert-That ($held.code -eq 1 -and $held.text -match 'worker 1' -and $held.text -match 'pq stop' -and (Get-Modes).alpha.pick -eq 'files') "a live worker refuses: $($held.text)"
    [IO.File]::Delete("$portfolio/run/worker-1.json")

    Write-Text "$beta/temp/spec-queue/child-1.json" "{`"pid`":$PID}"
    $pass = Invoke-Switch @{ Pick = 'program'; All = $true; Apply = $true }
    Assert-That ($pass.code -eq 1 -and $pass.text -match 'pass of beta' -and (Get-Modes).beta.pick -eq 'files') "a live pass refuses: $($pass.text)"
    [IO.File]::Delete("$beta/temp/spec-queue/child-1.json")

    Write-Night -Differences 1
    $dirty = Invoke-Switch @{ Pick = 'program'; All = $true; Apply = $true }
    Assert-That ($dirty.code -eq 1 -and $dirty.text -match 'differences in the window' -and (Get-Modes).alpha.pick -eq 'files') "a difference refuses: $($dirty.text)"

    Write-Night
    $done = Invoke-Switch @{ Pick = 'program'; Project = 'alpha'; Apply = $true }
    $modes = Get-Modes
    Assert-That ($done.code -eq 0 -and $done.text -match 'turn back:' -and $modes.alpha.pick -eq 'program' -and $modes.beta.pick -eq 'files') "the switch: $($done.text)"
    $back = Invoke-Switch @{ Back = $true; Project = 'alpha'; Apply = $true }
    Assert-That ($back.code -eq 0 -and (Get-Modes).alpha.pick -eq 'files') "back to files: $($back.text)"
}
finally {
    Close-SzaTicketEngine
    if ($server -and -not $server.HasExited) { $server.Kill() }
    if ($server) { $null = $server.WaitForExit(3000) }
    $env:SZA_PORTFOLIO_ROOT = $saved
    $env:SZA_TICKET_ENGINE = $savedEngine
    if ([IO.Directory]::Exists($work)) { [IO.Directory]::Delete($work, $true) }
}

if ($script:failed) { Write-Host "pqtickets-switch: $($script:failed) of $($script:cases) cases FAILED" -ForegroundColor Red; exit 1 }
Write-Host "pqtickets-switch: $($script:cases) cases passed" -ForegroundColor Green
exit 0
