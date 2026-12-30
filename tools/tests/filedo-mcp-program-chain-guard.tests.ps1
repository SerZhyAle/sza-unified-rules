#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for run_chain, a call with a host and task register in hooks/guard-filedo-mcp-program.ps1 (CANONR-1508),
    and for the shell wrappers added by CANONR-1506.

.DESCRIPTION
    Runs the hook in-process against a throwaway portfolio root where HELD is leased by another session and FREE is
    not. No program of a case is ever started.

    Exit codes: 0 all passed; 1 a case failed.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$hooks = Join-Path $repoRoot 'hooks'
$run = 0
$failed = 0

function Assert-Case([string]$Name, [bool]$Ok, [string]$Detail) {
    $script:run++
    if ($Ok) { Write-Host "PASS  $Name" }
    else { $script:failed++; Write-Host "FAIL  $Name - $Detail" }
}

function Invoke-Guard([string]$Script, [string]$InputText) {
    $oldIn = [Console]::In; $oldErr = [Console]::Error; $oldOut = [Console]::Out
    $stderr = [IO.StringWriter]::new(); $stdout = [IO.StringWriter]::new()
    try {
        [Console]::SetIn([IO.StringReader]::new($InputText)); [Console]::SetError($stderr); [Console]::SetOut($stdout)
        $global:LASTEXITCODE = 0
        $piped = & (Join-Path $hooks $Script)
        $code = $global:LASTEXITCODE
    }
    finally { [Console]::SetIn($oldIn); [Console]::SetError($oldErr); [Console]::SetOut($oldOut) }
    $out = (@($piped) + @($stdout.ToString()) -join "`n").Trim()
    return [pscustomobject]@{ code = $code; err = $stderr.ToString().Trim(); out = $out }
}

function New-Call([string]$Program, [string[]]$ProgramArgs, [hashtable]$Extra = @{}, [string]$Agent = '') {
    $in = @{ program = $Program; args = @($ProgramArgs) } + $Extra
    $call = @{ tool_name = 'mcp__filedo__run_program'; tool_input = $in; cwd = $repoRoot }
    if ($Agent) { $call.agent_id = $Agent }
    return ($call | ConvertTo-Json -Compress -Depth 5)
}

function ConvertTo-Encoded([string]$Text) { [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Text)) }

$envSet = @{
    SZA_HOOKS_OFF = $null; SZA_ALLOW_HOST_GUI = $null; SZA_PASS_TICKET = $null; SZA_OWN_PROGRAMS_FALLBACK = $null
    SZA_NO_OWN_PROGRAMS_GUARD = $null; SZA_OWN_PROGRAMS_GUARD = '1'; SZA_OWN_PROGRAMS_FAMILIES = $null
    SZA_PORTFOLIO_ROOT = $null; SZA_STAGE_CONFIG = $null; SZA_AGENT_ID = $null; SZA_DEVICE_HOLDER = $null
}
$saved = @{}
foreach ($n in $envSet.Keys) { $saved[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $envSet[$n]) }

try {
    $hashArgs = @('-hashfile', 'C:\data\a.bin', 'SHA256')
    $gate = 'tools\assert-x.ps1'
    # A throwaway fleet: HELD has a lease of another live session, FREE has none.
    $scratch = Join-Path ([IO.Path]::GetTempPath()) ('filedo-mcp-program-guard-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = [IO.Directory]::CreateDirectory((Join-Path $scratch 'devices'))
    $env:SZA_PORTFOLIO_ROOT = $scratch
    $env:SZA_STAGE_CONFIG = $null
    $env:SZA_AGENT_ID = 'self-session-00001111'
    $env:SZA_DEVICE_HOLDER = $null
    [IO.File]::WriteAllText((Join-Path $scratch 'stage.json'), '{"hosts":[{"name":"HELD","leaseKey":"node-HELD"},{"name":"FREE","leaseKey":"node-FREE"}]}')
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    [IO.File]::WriteAllText((Join-Path $scratch 'devices\node-HELD.json'), (@{ schema = 1; id = 'node-HELD'; sessionId = 'foreign-session-12345678'; holder = ''; project = 'Other'; host = 'TESTPC'; pid = 0; reason = 'test'; claimedAt = $now; lastSeenAt = $now; transcriptPath = '' } | ConvertTo-Json -Compress))

    function New-Function([string]$Function, [hashtable]$ToolInput) {
        return (@{ tool_name = "mcp__filedo__$Function"; tool_input = $ToolInput; cwd = $repoRoot } | ConvertTo-Json -Compress -Depth 8)
    }
    $ok = @{ kind = 'program'; program = 'git'; args = @('status') }
    $bad = @{ kind = 'program'; program = 'certutil'; args = $hashArgs }
    $restart = @{ kind = 'filedo'; tool = 'power'; arguments = @{ action = 'restart' } }
    $ref = @{ '$ref' = 'prev.stdout' }
    $shutdown = @{ program = 'shutdown'; args = @('/s') }

    foreach ($c in @(
        @{ name = 'chain: refused program step'; want = 'run_chain step 2 starts certutil'; j = (New-Function 'run_chain' @{ steps = @($ok, $bad) }) }
        @{ name = 'chain: local power restart step'; want = "without 'host'"; j = (New-Function 'run_chain' @{ steps = @($ok, $restart) }) }
        @{ name = 'chain: step on a held host'; want = '(node-HELD), held by'; j = (New-Function 'run_chain' @{ host = 'HELD'; steps = @($restart) }) }
        @{ name = 'run_program on a held host'; want = '(node-HELD), held by'; j = (New-Call 'git' @('status') @{ host = 'HELD' }) }
        @{ name = 'run_chain on a held host'; want = '(node-HELD), held by'; j = (New-Function 'run_chain' @{ host = 'HELD'; steps = @($ok) }) }
        @{ name = 'remote gate in the background'; want = 'guard-fire-and-forget'; j = (New-Call 'pwsh' @('-File', $gate) @{ host = 'FREE'; background = $true }) }
        @{ name = 'task register shutdown'; want = 'task register starts shutdown'; j = (New-Function 'task' @{ action = 'register'; args = $shutdown }) }
        @{ name = 'powershell bare command'; want = 'run_program starts powershell'; j = (New-Call 'powershell' (@('-ExecutionPolicy', 'Bypass', 'certutil') + $hashArgs)) }
        @{ name = 'encoded shell inside cmd /c'; want = 'run_program starts cmd'; j = (New-Call 'cmd' @('/c', "pwsh -e $(ConvertTo-Encoded "certutil $($hashArgs -join ' ')")")) }
    )) {
        $r = Invoke-Guard 'guard-filedo-mcp-program.ps1' $c.j
        Assert-Case "refuse: $($c.name)" ($r.code -eq 2 -and $r.err.Contains($c.want)) "code=$($r.code) err=$($r.err)"
    }

    foreach ($c in @(
        @{ name = 'chain: ordinary steps and a ref argument'; j = (New-Function 'run_chain' @{ steps = @($ok, @{ kind = 'program'; program = 'git'; args = @('show', $ref) }) }) }
        @{ name = 'run_program on a free host'; j = (New-Call 'shutdown' @('/r') @{ host = 'FREE' }) }
        @{ name = 'run_chain on a free host'; j = (New-Function 'run_chain' @{ host = 'FREE'; steps = @($bad, $restart) }) }
        @{ name = 'task register git gc'; j = (New-Function 'task' @{ action = 'register'; args = @{ program = 'git'; args = @('gc'); 'start-in' = $repoRoot } }) }
        @{ name = 'task show'; j = (New-Function 'task' @{ action = 'show'; args = $shutdown }) }
        @{ name = 'powershell switch value before -File'; j = (New-Call 'powershell' @('-ExecutionPolicy', 'Bypass', '-File', 'x.ps1', 'certutil -hashfile a')) }
    )) {
        $r = Invoke-Guard 'guard-filedo-mcp-program.ps1' $c.j
        Assert-Case "allow: $($c.name)" ($r.code -eq 0 -and -not $r.err) "code=$($r.code) err=$($r.err)"
    }
    [IO.Directory]::Delete($scratch, $true)
}
finally {
    foreach ($n in $envSet.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
}

if ($failed -gt 0) { Write-Host "filedo-mcp-program-chain-guard: $failed of $run case(s) failed"; exit 1 }
Write-Host "filedo-mcp-program-chain-guard: OK ($run cases)"
exit 0
