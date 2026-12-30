#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for hooks/guard-filedo-mcp-program.ps1 and its registration (CANONR-1507).

.DESCRIPTION
    Runs the hook in-process with the real guards behind it, own-programs guard mode on. No program of a case is ever
    started. Cases:
      1. Refused: a checksum by bare name, by full path and through pwsh, an encoded command, stdin, cmd and bash; a
         restart; a gate in the background, also inside a shell; a subagent's unnamed lock release.
      2. Allowed: ordinary commands, a foreground gate, a call for another computer, another function, malformed JSON,
         SZA_HOOKS_OFF=1.
      3. An advisory of the guards arrives as one JSON object.
      4. The same two guard gaps closed in the shell form (nudge-own-programs.ps1).
      5. hooks.json names each function in one group.
      run_chain, a host, task register and the remaining shell wrappers: filedo-mcp-program-chain-guard.tests.ps1.
      Antigravity and Muse Code: filedo-mcp-program-runtime-guard.tests.ps1.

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
    $hash = 'certutil -hashfile C:\data\a.bin SHA256'
    $hashArgs = @('-hashfile', 'C:\data\a.bin', 'SHA256')
    $full = 'C:\Windows\System32\certutil.exe'
    $gate = 'tools\assert-x.ps1'
    $bg = @{ background = $true }
    foreach ($c in @(
        @{ name = 'bare name'; j = (New-Call 'certutil' $hashArgs) }
        @{ name = 'full System32 path'; j = (New-Call $full $hashArgs) }
        @{ name = 'pwsh -Command'; j = (New-Call 'pwsh' @('-NoProfile', '-Command', $hash)) }
        @{ name = 'pwsh prefix -com'; j = (New-Call 'pwsh.exe' @('-com', $hash)) }
        @{ name = 'pwsh -EncodedCommand'; j = (New-Call 'pwsh' @('-NoProfile', '-EncodedCommand', (ConvertTo-Encoded $hash))) }
        @{ name = 'powershell -enc'; j = (New-Call 'powershell' @('-ExecutionPolicy', 'Bypass', '-enc', (ConvertTo-Encoded $hash))) }
        @{ name = 'pwsh - with stdin'; j = (New-Call 'pwsh' @('-Command', '-') @{ stdin = $hash }) }
        @{ name = 'shell with stdin only'; j = (New-Call 'pwsh' @('-NoProfile') @{ stdin = $hash }) }
        @{ name = 'cmd /c'; j = (New-Call 'cmd' (@('/c', 'certutil') + $hashArgs)) }
        @{ name = 'cmd /k one word'; j = (New-Call 'cmd.exe' @('/k', $hash)) }
        @{ name = 'bash -c'; j = (New-Call 'bash' @('-lc', 'certutil -hashfile a.bin SHA256')) }
    )) {
        $r = Invoke-Guard 'guard-filedo-mcp-program.ps1' $c.j
        Assert-Case "refuse: $($c.name)" ($r.code -eq 2 -and $r.err.Contains('(run_program starts ')) "code=$($r.code) err=$($r.err)"
    }

    foreach ($c in @(
        @{ name = 'shutdown /r'; want = 'guard-host-gui'; j = (New-Call 'shutdown' @('/r', '/t', '0')) }
        @{ name = 'restart through cmd'; want = 'guard-host-gui'; j = (New-Call 'cmd' @('/c', 'shutdown /r')) }
        @{ name = 'gate in the background'; want = 'guard-fire-and-forget'; j = (New-Call 'pwsh' @('-NoProfile', '-File', $gate) $bg) }
        @{ name = 'encoded gate in the background'; want = 'guard-fire-and-forget'; j = (New-Call 'pwsh' @('-e', (ConvertTo-Encoded "& .\$gate")) $bg) }
        @{ name = 'subagent unnamed lock release'; want = 'sza code lock'; j = (New-Call 'pwsh' @('-File', 'tools\exit-code-lock.ps1') @{} 'agent-1') }
    )) {
        $r = Invoke-Guard 'guard-filedo-mcp-program.ps1' $c.j
        Assert-Case "refuse: $($c.name)" ($r.code -eq 2 -and $r.err.Contains($c.want)) "code=$($r.code) err=$($r.err)"
    }

    foreach ($c in @(
        @{ name = 'git status'; j = (New-Call 'git' @('status')) }
        @{ name = 'go version'; j = (New-Call 'go' @('version')) }
        @{ name = 'gate in the foreground'; j = (New-Call 'pwsh' @('-NoProfile', '-File', $gate)) }
        @{ name = '-File script with its own -Command'; j = (New-Call 'pwsh' @('-File', 'x.ps1', '-Command', $hash)) }
        @{ name = 'a computer outside the fleet'; j = (New-Call 'certutil' $hashArgs @{ host = 'W25' }) }
        @{ name = 'unreadable encoded command'; j = (New-Call 'pwsh' @('-e', '!!!')) }
        @{ name = 'no program'; j = (New-Call '' @()) }
        @{ name = 'another function'; j = (New-Call 'certutil' $hashArgs).Replace('run_program', 'run_script') }
        @{ name = 'malformed JSON'; j = '{not json' }
    )) {
        $r = Invoke-Guard 'guard-filedo-mcp-program.ps1' $c.j
        Assert-Case "allow: $($c.name)" ($r.code -eq 0 -and -not $r.err) "code=$($r.code) err=$($r.err)"
    }

    $env:SZA_HOOKS_OFF = '1'
    Assert-Case 'allow: SZA_HOOKS_OFF=1' ((Invoke-Guard 'guard-filedo-mcp-program.ps1' (New-Call 'certutil' $hashArgs)).code -eq 0) 'refused'
    $env:SZA_HOOKS_OFF = $null

    $env:SZA_OWN_PROGRAMS_GUARD = '0'
    $r = Invoke-Guard 'guard-filedo-mcp-program.ps1' (New-Call 'certutil' $hashArgs)
    $note = try { ($r.out | ConvertFrom-Json).hookSpecificOutput.additionalContext } catch { '' }
    Assert-Case 'advisory: one JSON object' ($r.code -eq 0 -and [bool]$note) "code=$($r.code) out=$($r.out)"
    $env:SZA_OWN_PROGRAMS_GUARD = '1'

    foreach ($command in "& '$full' -hashfile C:\data\a.bin SHA256", "cmd /c $hash", "cmd /c `"$hash`"") {
        $j = @{ tool_name = 'PowerShell'; tool_input = @{ command = $command }; cwd = $repoRoot } | ConvertTo-Json -Compress
        $r = Invoke-Guard 'nudge-own-programs.ps1' $j
        Assert-Case "shell refuse: $command" ($r.code -eq 2) "code=$($r.code) err=$($r.err)"
    }

    foreach ($function in 'run_program', 'run_chain', 'task') {
        $groups = @(([IO.File]::ReadAllText((Join-Path $hooks 'hooks.json')) | ConvertFrom-Json).hooks.PreToolUse |
            Where-Object { $_.matcher -and "mcp__filedo__$function" -match "^(?:$($_.matcher))$" })
        Assert-Case "hooks.json: one group for $function" ($groups.Count -eq 1 -and @($groups[0].hooks).Count -eq 1 -and $groups[0].hooks[0].command -like '*guard-filedo-mcp-program.ps1*') "groups=$($groups.Count)"
    }

}
finally {
    foreach ($n in $envSet.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
}

if ($failed -gt 0) { Write-Host "filedo-mcp-program-guard: $failed of $run case(s) failed"; exit 1 }
Write-Host "filedo-mcp-program-guard: OK ($run cases)"
exit 0
