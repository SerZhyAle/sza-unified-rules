#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for hooks/guard-filedo-mcp-program.ps1 behind Antigravity and Muse Code (CANONR-1509).

.DESCRIPTION
    No program of a case is ever started. Cases:
      1. Antigravity: the call_mcp_tool payload (Arguments as object and JSON string) and the agy-hook.cjs route.
      2. Muse Code: muse-tool-call.ps1 refuses and allows a run_program call with the real hook behind it.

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

function New-Call([string]$Program, [string[]]$ProgramArgs) {
    return (@{ tool_name = 'mcp__filedo__run_program'; tool_input = @{ program = $Program; args = @($ProgramArgs) }; cwd = $repoRoot } | ConvertTo-Json -Compress -Depth 5)
}

function New-AgyCall($Arguments, [string]$Tool = 'run_program', [string]$Server = 'filedo') {
    return (@{ toolCall = @{ name = 'call_mcp_tool'; args = @{ ServerName = $Server; ToolName = $Tool; Arguments = $Arguments } }; workspacePaths = @($repoRoot) } | ConvertTo-Json -Compress -Depth 6)
}

$envSet = @{
    SZA_HOOKS_OFF = $null; SZA_ALLOW_HOST_GUI = $null; SZA_PASS_TICKET = $null; SZA_OWN_PROGRAMS_FALLBACK = $null
    SZA_NO_OWN_PROGRAMS_GUARD = $null; SZA_OWN_PROGRAMS_GUARD = '1'; SZA_OWN_PROGRAMS_FAMILIES = $null
    SZA_NO_AGENT_MESSAGES_HOOK = '1'; SZA_PORTFOLIO_ROOT = $null; SZA_STAGE_CONFIG = $null; SZA_AGENT_ID = $null
    SZA_DEVICE_HOLDER = $null
}
$saved = @{}
foreach ($n in $envSet.Keys) { $saved[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $envSet[$n]) }
$spy = Join-Path ([IO.Path]::GetTempPath()) "sza-program-spy-$([guid]::NewGuid().ToString('N')).cjs"

try {
    $hashArgs = @('-hashfile', 'C:\data\a.bin', 'SHA256')
    $refused = @{ program = 'certutil'; args = $hashArgs }
    $allowed = @{ program = 'git'; args = @('status') }
    foreach ($c in @(
        @{ name = 'object'; j = (New-AgyCall $refused) }
        @{ name = 'JSON string'; j = (New-AgyCall ($refused | ConvertTo-Json -Compress)) }
    )) {
        $r = Invoke-Guard 'guard-filedo-mcp-program.ps1' $c.j
        Assert-Case "agy refuse: Arguments as $($c.name)" ($r.code -eq 2 -and $r.err.Contains('(run_program starts certutil)')) "code=$($r.code) err=$($r.err)"
    }
    $r = Invoke-Guard 'guard-filedo-mcp-program.ps1' (New-AgyCall $allowed)
    Assert-Case 'agy allow: git status' ($r.code -eq 0 -and -not $r.err) "code=$($r.code) err=$($r.err)"
    $env:SZA_OWN_PROGRAMS_GUARD = '0'
    $r = Invoke-Guard 'guard-filedo-mcp-program.ps1' (New-AgyCall $refused)
    $verdict = try { $r.out | ConvertFrom-Json } catch { $null }
    Assert-Case 'agy advisory: allow with a reason' ($r.code -eq 0 -and $verdict.decision -eq 'allow' -and [bool]$verdict.reason) "code=$($r.code) out=$($r.out)"
    $env:SZA_OWN_PROGRAMS_GUARD = '1'

    # agy-hook.cjs: child processes it starts are named by a spy. The node processes run together to stay in the tier.
    [IO.File]::WriteAllText($spy, "const cp=require('child_process');cp.spawnSync=(f,a)=>{process.stderr.write('SPAWN '+a[a.length-1]);return {status:2,stdout:'',stderr:'refused by spy'};};")
    $started = foreach ($c in @(
        @{ name = 'run_program'; j = (New-AgyCall $refused); want = 'deny' }
        @{ name = 'run_chain'; j = (New-AgyCall @{ steps = @() } 'run_chain'); want = 'deny' }
        @{ name = 'task register'; j = (New-AgyCall '{"action":"register"}' 'task'); want = 'deny' }
        @{ name = 'task show'; j = (New-AgyCall @{ action = 'show' } 'task'); want = 'allow' }
        @{ name = 'another server'; j = (New-AgyCall $refused 'run_program' 'other'); want = 'allow' }
    )) {
        $psi = [Diagnostics.ProcessStartInfo]::new('node')
        foreach ($a in '-r', $spy, (Join-Path $hooks 'agy-hook.cjs'), 'pretool') { $psi.ArgumentList.Add($a) }
        $psi.RedirectStandardInput = $psi.RedirectStandardOutput = $psi.RedirectStandardError = $true
        $p = [Diagnostics.Process]::Start($psi)
        $p.StandardInput.Write($c.j); $p.StandardInput.Close()
        @{ c = $c; p = $p; err = $p.StandardError.ReadToEndAsync(); out = $p.StandardOutput.ReadToEndAsync() }
    }
    foreach ($s in $started) {
        $out = $s.out.Result; $err = $s.err.Result; $s.p.WaitForExit()
        $spawned = if ($s.c.want -eq 'deny') { $err.EndsWith('guard-filedo-mcp-program.ps1') } else { -not $err }
        Assert-Case "agy route: $($s.c.name)" (($out | ConvertFrom-Json).decision -eq $s.c.want -and $spawned) "out=$out err=$err"
    }

    foreach ($c in @(
        @{ name = 'muse refuse: certutil'; j = (New-Call 'certutil' $hashArgs); code = 2 }
        @{ name = 'muse allow: git status'; j = (New-Call 'git' @('status')); code = 0 }
    )) {
        $r = Invoke-Guard 'muse-tool-call.ps1' $c.j
        Assert-Case $c.name ($r.code -eq $c.code -and [bool]$r.err -eq ($c.code -eq 2)) "code=$($r.code) err=$($r.err)"
    }
}
finally {
    Remove-Item -LiteralPath $spy -Force -ErrorAction SilentlyContinue
    foreach ($n in $envSet.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
}

if ($failed -gt 0) { Write-Host "filedo-mcp-program-runtime-guard: $failed of $run case(s) failed"; exit 1 }
Write-Host "filedo-mcp-program-runtime-guard: OK ($run cases)"
exit 0
