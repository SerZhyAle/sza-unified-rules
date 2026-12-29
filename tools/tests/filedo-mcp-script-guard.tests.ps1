#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for hooks/guard-filedo-mcp-script.ps1, its registration and its agy-hook.cjs route (CANONR-1429).

.DESCRIPTION
    Runs the hook in-process with its registry list redirected to a scratch key under HKCU (the shipped file knows HKLM
    only) and the real guards behind it. No listed script is ever started. Cases:
      1. Refused: a self-test flag on a script that starts a window program, given by the caller or fixed in the entry;
         a gate and a forwarded catalog script in the background; a picture script of published documentation.
      2. Allowed: the same scripts without the flag or in the foreground, a console self-test, a long job in the
         background, an argument with spaces and quotes.
      3. Allowed because FileDO refuses them itself or nothing is readable: switch off, unlisted action, incomplete
         entry, no list, malformed JSON, another function; and SZA_HOOKS_OFF=1.
      4. The Antigravity payload, with Arguments as an object and as a JSON string.
      5. hooks.json names the function in one group; agy-hook.cjs starts one process for run_script and none for
         background_run or another server; muse-tool-call.ps1 hands the call over unchanged and returns the refusal.

    Exit codes: 0 all passed; 1 a case failed.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$hook = Join-Path $repoRoot 'hooks\guard-filedo-mcp-script.ps1'
$tag = 'sza-script-guard-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
# Not under a folder named temp: guard-host-gui reads every script there.
$scratch = Join-Path $env:LOCALAPPDATA $tag
$keyPath = "Software\$tag"
$run = 0
$failed = 0

function Assert-Case([string]$Name, [bool]$Ok, [string]$Detail) {
    $script:run++
    if ($Ok) { Write-Host "PASS  $Name" }
    else { $script:failed++; Write-Host "FAIL  $Name - $Detail" }
}

# The hook as a script block: the list from the scratch key, `exit` as a marked throw.
$source = [regex]::Replace([IO.File]::ReadAllText($hook), '(?s)<#.*?#>', '')
foreach ($pair in @(@("'LocalMachine'", "'CurrentUser'"), @("'Software\FileDO\McpScripts'", "'$keyPath'"))) {
    if (-not $source.Contains($pair[0])) { throw "the hook no longer holds $($pair[0]); this test would read the owner's list" }
    $source = $source.Replace($pair[0], $pair[1])
}
$source = $source.Replace('$PSScriptRoot', "'" + (Split-Path $hook -Parent) + "'")
$source = [regex]::Replace($source, '\bcatch\s*\{', 'catch { if ($$_.Exception.Message -eq ''__EXIT__'') { throw };')
$source = [regex]::Replace($source, '\bexit\s+(0|2)\b', '$global:LASTEXITCODE = $1; throw ''__EXIT__''')
$hookBlock = [scriptblock]::Create($source)

function Invoke-Hook([string]$InputText) {
    $oldIn = [Console]::In; $oldErr = [Console]::Error; $oldOut = [Console]::Out
    $stderr = [IO.StringWriter]::new(); $stdout = [IO.StringWriter]::new()
    try {
        [Console]::SetIn([IO.StringReader]::new($InputText)); [Console]::SetError($stderr); [Console]::SetOut($stdout)
        $global:LASTEXITCODE = 0
        try { & $hookBlock } catch { if ($_.Exception.Message -ne '__EXIT__') { throw } }
        $code = $global:LASTEXITCODE
    }
    finally { [Console]::SetIn($oldIn); [Console]::SetError($oldErr); [Console]::SetOut($oldOut) }
    return [pscustomobject]@{ code = $code; err = $stderr.ToString().Trim(); out = $stdout.ToString().Trim() }
}

function New-Call([string]$Action, [string[]]$CallArgs, [bool]$Background, [string]$Tool = 'run_script') {
    $in = @{ action = $Action }
    if ($CallArgs) { $in.args = $CallArgs }
    if ($Background) { $in.background = $true }
    return (@{ tool_name = "mcp__filedo__$Tool"; tool_input = $in; cwd = 'C:\' } | ConvertTo-Json -Compress -Depth 5)
}

function New-AgyCall($Arguments, [string]$Tool = 'run_script', [string]$Server = 'filedo') {
    return (@{ toolCall = @{ name = 'call_mcp_tool'; args = @{ ServerName = $Server; ToolName = $Tool; Arguments = $Arguments } } } | ConvertTo-Json -Compress -Depth 6)
}

$envNames = 'SZA_HOOKS_OFF', 'SZA_ALLOW_HOST_GUI', 'SZA_PROJECT_ROOT', 'SZA_PASS_TICKET'
$saved = @{}
foreach ($n in $envNames) { $saved[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $null) }

try {
    $null = New-Item -ItemType Directory -Path (Join-Path $scratch 'tools'), (Join-Path $scratch 'PLAN') -Force
    $files = @{
        '.sza-profile.json'  = '{"version":"1","projectName":"d","publishedDocs":{"paths":["site/"],"scripts":["tools/shot.ps1"]}}'
        'window.ps1'         = "param([switch]`$SelfTest)`nStart-Process notepad.exe"
        'console.ps1'        = "param([switch]`$SelfTest)`n'ok'"
        'harness.ps1'        = "'forwarder'"
        'tools/assert-x.ps1' = "'gate'"
        'tools/shot.ps1'     = "'pictures'"
        'a.ps1'              = "'build'"
    }
    foreach ($name in $files.Keys) { [IO.File]::WriteAllText((Join-Path $scratch $name), $files[$name]) }

    $list = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($keyPath)
    $list.SetValue('Enabled', 1, 'DWord')
    $entries = @(
        @{ name = 'd.window'; script = 'window.ps1'; fixed = @() }
        @{ name = 'd.window-test'; script = 'window.ps1'; fixed = @('-SelfTest') }
        @{ name = 'd.console'; script = 'console.ps1'; fixed = @() }
        @{ name = 'd.status'; script = 'harness.ps1'; fixed = @('spec_catalog/update') }
        @{ name = 'd.gate'; script = 'tools\assert-x.ps1'; fixed = @() }
        @{ name = 'd.shot'; script = 'tools\shot.ps1'; fixed = @() }
        @{ name = 'd.build'; script = 'a.ps1'; fixed = @('d') }
    )
    foreach ($e in $entries) {
        $k = $list.CreateSubKey($e.name)
        $k.SetValue('Project', $scratch, 'String')
        $k.SetValue('Script', $e.script, 'String')
        $k.SetValue('Args', [string[]]$e.fixed, 'MultiString')
        $k.Dispose()
    }
    $k = $list.CreateSubKey('d.incomplete'); $k.SetValue('Project', $scratch, 'String'); $k.Dispose()

    foreach ($c in @(
        @{ name = 'self-test flag from the caller'; j = (New-Call 'd.window' @('-SelfTest')); want = 'guard-host-gui' }
        @{ name = 'self-test flag fixed in the entry'; j = (New-Call 'd.window-test'); want = 'guard-host-gui' }
        @{ name = 'gate in the background'; j = (New-Call 'd.gate' $null $true); want = 'guard-fire-and-forget' }
        @{ name = 'forwarded catalog script in the background'; j = (New-Call 'd.status' @('-Id', 'X-1') $true); want = 'guard-fire-and-forget' }
        @{ name = 'picture script between releases'; j = (New-Call 'd.shot'); want = 'published documentation' }
        @{ name = 'agy: Arguments as an object'; j = (New-AgyCall @{ action = 'd.window'; args = @('-SelfTest') }); want = 'guard-host-gui' }
        @{ name = 'agy: Arguments as a JSON string'; j = (New-AgyCall '{"action":"d.gate","background":true}'); want = 'guard-fire-and-forget' }
    )) {
        $r = Invoke-Hook $c.j
        Assert-Case "refuse: $($c.name)" ($r.code -eq 2 -and $r.err.Contains($c.want) -and $r.err.Contains("starts $scratch")) "code=$($r.code) err=$($r.err)"
    }

    $allowed = @(
        @{ name = 'window script without the flag'; j = (New-Call 'd.window') }
        @{ name = 'console self-test'; j = (New-Call 'd.console' @('-SelfTest')) }
        @{ name = 'gate in the foreground'; j = (New-Call 'd.gate') }
        @{ name = 'status move in the foreground'; j = (New-Call 'd.status' @('-Id', 'X-1', '-StatusNote', "it's a note; two words")) }
        @{ name = 'long job in the background'; j = (New-Call 'd.build' $null $true) }
        @{ name = 'unlisted action'; j = (New-Call 'd.none' @('-SelfTest')) }
        @{ name = 'nested key name'; j = (New-Call 'd.window\x' @('-SelfTest')) }
        @{ name = 'incomplete entry'; j = (New-Call 'd.incomplete' @('-SelfTest')) }
        @{ name = 'another function'; j = (New-Call 'd.window' @('-SelfTest') $false 'background_run') }
        @{ name = 'agy: another server'; j = (New-AgyCall @{ action = 'd.window'; args = @('-SelfTest') } 'run_script' 'other') }
        @{ name = 'malformed JSON'; j = '{not json' }
    )
    foreach ($c in $allowed) {
        $r = Invoke-Hook $c.j
        Assert-Case "allow: $($c.name)" ($r.code -eq 0 -and -not $r.err) "code=$($r.code) err=$($r.err)"
    }

    $bad = New-Call 'd.window' @('-SelfTest')
    $env:SZA_HOOKS_OFF = '1'
    Assert-Case 'allow: SZA_HOOKS_OFF=1' ((Invoke-Hook $bad).code -eq 0) 'refused'
    $env:SZA_HOOKS_OFF = $null
    $list.SetValue('Enabled', 0, 'DWord')
    Assert-Case 'allow: switch off' ((Invoke-Hook $bad).code -eq 0) 'refused'
    $list.Dispose()
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($keyPath)
    Assert-Case 'allow: no list' ((Invoke-Hook $bad).code -eq 0) 'refused'

    # Registration: exactly one group matches run_script and none of its hooks is the lease guard.
    $groups = @(([IO.File]::ReadAllText((Join-Path $repoRoot 'hooks\hooks.json')) | ConvertFrom-Json).hooks.PreToolUse |
        Where-Object { $_.matcher -and 'mcp__filedo__run_script' -match "^(?:$($_.matcher))$" })
    Assert-Case 'hooks.json: one group for run_script' ($groups.Count -eq 1 -and @($groups[0].hooks).Count -eq 1 -and $groups[0].hooks[0].command -like '*guard-filedo-mcp-script.ps1*') "groups=$($groups.Count)"
    Assert-Case 'hooks.json: background_run stays free' ('mcp__filedo__background_run' -notmatch "^(?:$($groups[0].matcher))$") $groups[0].matcher

    # agy-hook.cjs: child processes it starts are named by a spy; the real list is never consulted for a verdict here.
    $spy = Join-Path $scratch 'spy.cjs'
    [IO.File]::WriteAllText($spy, "const cp=require('child_process');cp.spawnSync=(f,a)=>{process.stderr.write('SPAWN '+a[a.length-1]);return {status:2,stdout:'',stderr:'refused by spy'};};")
    foreach ($c in @(
        @{ name = 'run_script reaches the hook'; j = (New-AgyCall @{ action = 'x' }); want = 'deny'; spawn = 'guard-filedo-mcp-script.ps1' }
        @{ name = 'background_run starts nothing'; j = (New-AgyCall @{ id = 1 } 'background_run'); want = 'allow'; spawn = '' }
        @{ name = 'another server starts nothing'; j = (New-AgyCall @{ action = 'x' } 'run_script' 'other'); want = 'allow'; spawn = '' }
    )) {
        $psi = [Diagnostics.ProcessStartInfo]::new('node')
        foreach ($a in '-r', $spy, (Join-Path $repoRoot 'hooks\agy-hook.cjs'), 'pretool') { $psi.ArgumentList.Add($a) }
        $psi.RedirectStandardInput = $psi.RedirectStandardOutput = $psi.RedirectStandardError = $true
        $p = [Diagnostics.Process]::Start($psi)
        $p.StandardInput.Write($c.j); $p.StandardInput.Close()
        $errTask = $p.StandardError.ReadToEndAsync()
        $out = $p.StandardOutput.ReadToEnd(); $p.WaitForExit()
        $ok = ($out | ConvertFrom-Json).decision -eq $c.want -and $(if ($c.spawn) { $errTask.Result.EndsWith($c.spawn) } else { -not $errTask.Result })
        Assert-Case "agy: $($c.name)" $ok "out=$out err=$($errTask.Result)"
    }

    # muse-tool-call.ps1 beside a stub guard that echoes its input and refuses.
    [IO.File]::Copy((Join-Path $repoRoot 'hooks\muse-tool-call.ps1'), (Join-Path $scratch 'muse-tool-call.ps1'))
    [IO.File]::WriteAllText((Join-Path $scratch 'guard-filedo-mcp-script.ps1'), '[Console]::Error.WriteLine([Console]::In.ReadToEnd()); exit 2')
    $oldIn = [Console]::In; $oldErr = [Console]::Error; $stderr = [IO.StringWriter]::new()
    try {
        [Console]::SetIn([IO.StringReader]::new((New-Call 'd.gate' @('a b') $true))); [Console]::SetError($stderr)
        & (Join-Path $scratch 'muse-tool-call.ps1')
        $code = $LASTEXITCODE
    }
    finally { [Console]::SetIn($oldIn); [Console]::SetError($oldErr) }
    $seen = $stderr.ToString() | ConvertFrom-Json
    Assert-Case 'muse: call handed over, refusal returned' ($code -eq 2 -and $seen.tool_name -ceq 'mcp__filedo__run_script' -and $seen.tool_input.action -eq 'd.gate' -and $seen.tool_input.args[0] -eq 'a b' -and $seen.tool_input.background -eq $true) "code=$code in=$stderr"
}
finally {
    foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($keyPath, $false)
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($failed -gt 0) { Write-Host "filedo-mcp-script-guard: $failed of $run case(s) failed"; exit 1 }
Write-Host "filedo-mcp-script-guard: OK ($run cases)"
exit 0
