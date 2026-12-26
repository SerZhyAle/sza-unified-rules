#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0442: the load guard of a library that keeps $script: state, read from a script run in-process.

.DESCRIPTION
    A dot-sourced library keeps its state in $script: variables of the script that loaded it, while its functions stay
    visible to every script that script runs in-process. A guard that asks only for the function skips the load, and the
    inherited function reads state the running script never set. Child processes of the harness's own scripts only,
    against a throwaway project and a throwaway portfolio root under the system temp directory; the real registry and
    the real PORTFOLIO_QUEUE.md are never read or written. Starts no agent.

    Cases:
      capture - portfolio/spec-draft.ps1, which loads queue-file.ps1 and then runs capture-draft.ps1 in the same
                process, captures into a registered project: exit 0, no "not refreshed" line, the ticket's row in
                PORTFOLIO_QUEUE.md
      guards  - run in-process by a script that already holds events.ps1 and picker.ps1: queue-file.ps1 and
                registry.ps1 bring events.ps1 into the running script's scope, resources.ps1 brings picker.ps1
      repeat  - Invoke-PortfolioProjectionChild called twice in one process (CANONR-0574): the second call still finds
                Sync-PqRegisteredQueues and events.ps1 functions after the first child & { ... } scope exits
    Exit 0 when every case passed, 1 on any failure.

    Run:  pwsh -NoProfile -File tools/tests/library-scope-guard.tests.ps1 [-KeepScratch]
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$Harness = Join-Path $SourceRoot 'tools\harness'
$Pwsh = Join-Path $Harness 'portfolio\lib'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string] $What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

function Write-Utf8([string] $Path, [string] $Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if (-not [IO.Directory]::Exists($dir)) { [IO.Directory]::CreateDirectory($dir) | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function Start-HarnessChild {
    param([Parameter(Mandatory)][string] $ScriptPath, [string[]] $Arguments = @(), [Parameter(Mandatory)][string] $WorkDir, [hashtable] $Env)
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($a in (@('-NoProfile', '-File', $ScriptPath) + $Arguments)) { $psi.ArgumentList.Add([string]$a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $WorkDir
    foreach ($k in $Env.Keys) {
        if ($null -eq $Env[$k]) { [void]$psi.Environment.Remove($k) }
        else { $psi.Environment[$k] = [string]$Env[$k] }
    }
    $p = [Diagnostics.Process]::Start($psi)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    return [pscustomobject]@{ Process = $p; OutTask = $outTask; ErrTask = $errTask; Clock = [Diagnostics.Stopwatch]::StartNew() }
}
function Complete-HarnessChild($Child, [string] $What) {
    if (-not $Child.Process.WaitForExit(60000)) {
        try { $Child.Process.Kill($true) } catch { }
        throw "$What timed out"
    }
    $Child.Process.WaitForExit()
    $Child.Clock.Stop()
    Write-Host -NoNewline "($([int]$Child.Clock.Elapsed.TotalMilliseconds) ms) "
    return [pscustomobject]@{ Code = $Child.Process.ExitCode; Out = ([string]$Child.OutTask.Result + [string]$Child.ErrTask.Result) }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('lib-scope-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$pqRoot = Join-Path $scratch 'portfolio'
$repo = Join-Path $scratch 'proj-a'
$queueFile = Join-Path $pqRoot 'PORTFOLIO_QUEUE.md'
$capture = $null; $guards = $null

try {
    Write-Utf8 (Join-Path $repo '.sza-profile.json') (@{
        version = '1'
        projectName = 'proj-a'
        envPrefix = 'SZA'
        paths = @{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/DONE' }
        grammar = @{ specFilePattern = '^PLAN/(DONE/)?S\d{4}_(?!spec_)'; ticketIdPattern = '^S\d{4}$' }
        probes = @{ enabled = $false }
    } | ConvertTo-Json -Depth 5)
    Write-Utf8 (Join-Path $repo 'PLAN\TICKET_TEMPLATE.md') "# {{ID}}_{{SLUG}}`n`n**Status:** Draft`n**Created:** {{DATE}}`n**Complexity:** {{COMPLEXITY}}`n`n## 0. Owner request (verbatim)`n`n{{TEXT}}`n"
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') ''
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog-archive.jsonl') ''
    Write-Utf8 (Join-Path $repo 'PLAN\RELEASE_QUEUE.md') "# Release queue`r`n`r`ncurrent-next-release: 1`r`n`r`n"
    Write-Utf8 (Join-Path $pqRoot 'repos.json') ([ordered]@{
        schemaVersion = '1.0'
        repos = @([ordered]@{ key = 'proj-a'; path = $repo; enabled = $true; rank = 1; maxWorkers = 1; permissionMode = 'bypassPermissions' })
    } | ConvertTo-Json -Depth 5)
    Write-Utf8 $queueFile "1`r`n"

    # A null value removes the variable from the child: this suite may itself run inside a pass.
    $childEnv = @{
        SZA_PORTFOLIO_ROOT = $pqRoot
        SZA_HARNESS_ROOT = $Harness
        SZA_PROJECT_ROOT = $null
        SZA_PROFILE_PATH = $null; SZA_SPEC_CATALOG_DIR = $null; SZA_SKIP_RELEASE_QUEUE = $null
        SZA_PQ_NO_PROJECTION = $null; SZA_PQ_IN_SYNC = $null; SZA_PQ_SCRIPT = $null; SZA_TICKET_SOURCE = $null
        SZA_DEFER_OVERVIEW = $null; SZA_DEFER_LOCAL_QUEUE = $null
        SZA_SYNC_MODE = 'sync'   # the capture case reads the queue file right after spec-draft
    }

    $ownerText = Join-Path $scratch 'owner.txt'
    Write-Utf8 $ownerText 'A ticket captured through spec-draft.ps1.'
    $capture = Start-HarnessChild -ScriptPath (Join-Path $Harness 'portfolio\spec-draft.ps1') `
        -Arguments @('-Project', 'proj-a', '-Slug', 'bugfix-scope-refresh', '-TextFile', $ownerText) -WorkDir $scratch -Env $childEnv

    # The holder loads two libraries into its own scope, then runs the inner script three times in the same process;
    # each run loads one library whose guard stands between the holder's functions and the state they read.
    $inner = Join-Path $scratch 'inner.ps1'
    Write-Utf8 $inner @'
param([Parameter(Mandatory)][string] $Lib, [Parameter(Mandatory)][ValidateSet('queue-file', 'registry', 'resources')][string] $Library)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $Lib "$Library.ps1")
switch ($Library) {
    'queue-file' { $null = Get-PqNow; 'events=' + [bool](Get-Variable -Name PqLogs -Scope Script -ErrorAction Ignore) }
    'registry' { $null = Get-PqNow; 'key=' + (Test-PqKeyValue 'proj-a') }
    'resources' { $r = Get-PqDeviceLeases; "why=$($r.why) ok=$($r.ok)" }
}
'@
    $holder = Join-Path $scratch 'holder.ps1'
    Write-Utf8 $holder @'
param([Parameter(Mandatory)][string] $Lib, [Parameter(Mandatory)][string] $Inner)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $Lib 'events.ps1')
. (Join-Path $Lib 'picker.ps1')
foreach ($library in 'queue-file', 'registry', 'resources') {
    $out = @(); $code = 1
    try { $out = & { Set-StrictMode -Off; $global:LASTEXITCODE = 0; & $Inner -Lib $Lib -Library $library *>&1 }; $code = $LASTEXITCODE }
    catch { $out = @($_.Exception.Message) }
    '{0}={1}|{2}' -f $library, $code, ((@($out) | ForEach-Object { "$_".Trim() }) -join ' ')
}
'@
    # One lease file makes Get-PqDeviceLeases reach the guard on its way to the lease tool.
    Write-Utf8 (Join-Path $pqRoot 'devices\stub.json') '{}'
    $probeEnv = $childEnv.Clone()
    $probeEnv['SZA_PROJECT_ROOT'] = $repo
    $guards = Start-HarnessChild -ScriptPath $holder -Arguments @('-Lib', $Pwsh, '-Inner', $inner) -WorkDir $scratch -Env $probeEnv

    Run-Case 'capture: spec-draft.ps1 refreshes the portfolio queue of the ticket it captures' {
        $r = Complete-HarnessChild $capture 'spec-draft.ps1'
        Assert-Equal $r.Code 0 "spec-draft.ps1 exit ($($r.Out))"
        Assert-That ($r.Out -match '(?m)^drafted proj-a:S0001 file=PLAN/S0001_bugfix-scope-refresh\.md priority=90 pq=dispatchable\r?$') "no result line: $($r.Out)"
        Assert-That ($r.Out -notmatch 'not refreshed') "the projection failed: $($r.Out)"
        Assert-That ([IO.File]::ReadAllText($queueFile) -match '(?m)^proj-a:S0001_bugfix-scope-refresh[^\r\n]*Draft') 'no row for the ticket in PORTFOLIO_QUEUE.md'
    }

    Run-Case 'guards: a library loaded by a script run in-process brings its own state' {
        $r = Complete-HarnessChild $guards 'the holder'
        $got = @{}
        foreach ($l in ($r.Out -split '\r?\n')) { if ($l -match '^(?<k>queue-file|registry|resources)=(?<c>-?\d+)\|(?<v>.*)$') { $got[$Matches['k']] = @{ code = $Matches['c']; value = $Matches['v'] } } }
        Assert-That ($got.ContainsKey('resources')) "the holder's lines: $($r.Out)"
        Assert-Equal $got['queue-file'].code '0' "queue-file.ps1 read events.ps1 from the holder's scope ($($got['queue-file'].value))"
        Assert-Equal $got['queue-file'].value 'events=True' 'the events state is not in the running script''s scope'
        Assert-Equal $got['registry'].code '0' "registry.ps1 read events.ps1 from the holder's scope ($($got['registry'].value))"
        Assert-Equal $got['registry'].value 'key=True' 'the registry state is not in the running script''s scope'
        Assert-Equal $got['resources'].code '0' "resources.ps1 ($($got['resources'].value))"
        Assert-That ($got['resources'].value -match '^why=(?!error\b)' -and $got['resources'].value -notmatch 'cannot be retrieved') "picker.ps1 was read from the holder's scope ($($got['resources'].value))"
    }

    Run-Case 'repeat: Invoke-PortfolioProjectionChild reloads functions on a second call' {
        $savedPq = $env:SZA_PORTFOLIO_ROOT; $savedProj = $env:SZA_PROJECT_ROOT
        $savedDefer = $env:SZA_DEFER_OVERVIEW; $savedDeferLocal = $env:SZA_DEFER_LOCAL_QUEUE
        try {
            $env:SZA_PORTFOLIO_ROOT = $pqRoot
            $env:SZA_PROJECT_ROOT = $repo
            Remove-Item Env:SZA_DEFER_OVERVIEW, Env:SZA_DEFER_LOCAL_QUEUE -ErrorAction SilentlyContinue
            $repeatScript = Join-Path $scratch 'repeat-projection.ps1'
            Write-Utf8 $repeatScript @'
param([Parameter(Mandatory)][string] $Harness, [Parameter(Mandatory)][string] $Repo)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $Harness 'spec_catalog\_lib.ps1')
$script:RepoRoot = $Repo
$pqSync = Join-Path $Harness 'portfolio\sync-project.ps1'
$r1 = Invoke-PortfolioProjectionChild -ToolPath $pqSync
$r2 = Invoke-PortfolioProjectionChild -ToolPath $pqSync
"r1=$($r1.code)|$($r1.out)"
"r2=$($r2.code)|$($r2.out)"
'@
            $r = Complete-HarnessChild (Start-HarnessChild -ScriptPath $repeatScript -Arguments @('-Harness', $Harness, '-Repo', $repo) -WorkDir $repo -Env $childEnv) 'repeat-projection.ps1'
            Assert-Equal $r.Code 0 "repeat-projection.ps1 exit ($($r.Out))"
            Assert-That ($r.Out -notmatch 'not recognized') "second call lost functions: $($r.Out)"
            Assert-That ($r.Out -match '(?m)^r1=0\|\r?$' -and $r.Out -match '(?m)^r2=0\|\r?$') "unexpected projection result: $($r.Out)"
        } finally {
            if ($null -eq $savedPq) { Remove-Item Env:SZA_PORTFOLIO_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_PORTFOLIO_ROOT = $savedPq }
            if ($null -eq $savedProj) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_PROJECT_ROOT = $savedProj }
            if ($null -eq $savedDefer) { Remove-Item Env:SZA_DEFER_OVERVIEW -ErrorAction SilentlyContinue } else { $env:SZA_DEFER_OVERVIEW = $savedDefer }
            if ($null -eq $savedDeferLocal) { Remove-Item Env:SZA_DEFER_LOCAL_QUEUE -ErrorAction SilentlyContinue } else { $env:SZA_DEFER_LOCAL_QUEUE = $savedDeferLocal }
        }
    }
}
finally {
    # A case that threw early leaves its child running: the scratch folder cannot go while it holds files.
    foreach ($c in @($capture, $guards)) {
        if ($null -ne $c) { try { [void]$c.Process.WaitForExit(10000) } catch { } }
    }
    if ($KeepScratch) { Write-Host "scratch kept: $scratch" }
    else { try { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction Stop } catch { Write-Host "scratch not removed: $scratch" } }
}

Write-Host ''
Write-Host "library-scope-guard: $passed/$run passed, $failed failed"
exit $(if ($failed -gt 0 -or $run -eq 0) { 1 } else { 0 })
