#requires -Version 7.0
<#
CANONR-0853 / CANONR-1448: hooks/agy-hook.cjs, the Antigravity dispatcher, hands run_command to the
own-programs guard and performs pure-Node AGENT-MESSAGES 0.1 filename prefiltering before delegating
matching calls on pretool, preinvocation, and stop. Needs node and filedo on PATH.
Exit 0 = all cases pass, 1 = a case failed.
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$hook = Join-Path $root 'hooks/agy-hook.cjs'
$work = Join-Path ([IO.Path]::GetTempPath()) "agy-hook-tests-$PID"
$null = New-Item -ItemType Directory -Path $work -Force
$utf8 = [Text.UTF8Encoding]::new($false)

# Preloaded into node: every child process the dispatcher starts is named on stderr.
$spy = Join-Path $work 'spy.cjs'
[IO.File]::WriteAllText($spy, @'
const cp = require('child_process');
const real = cp.spawnSync;
cp.spawnSync = (file, argv, opt) => { process.stderr.write('SPAWN ' + argv[argv.length - 1] + '\n'); return real(file, argv, opt); };
'@, $utf8)

function Write-Utf8([string]$Path, [string]$Text) {
    $parent = [IO.Path]::GetDirectoryName($Path)
    if ($parent -and -not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function New-MsgStore([string]$Name) {
    $store = Join-Path $work "store-$Name"
    [void][IO.Directory]::CreateDirectory((Join-Path $store 'messages'))
    [void][IO.Directory]::CreateDirectory((Join-Path $store 'acks'))
    return $store
}

function StampUtc([DateTime]$Dt) {
    return $Dt.ToUniversalTime().ToString('yyyyMMddTHHmmssfff', [Globalization.CultureInfo]::InvariantCulture) + 'Z'
}

function IsoUtc([DateTime]$Dt) {
    return $Dt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
}

function Add-Msg([string]$Store, [string]$Id, [string]$Kind, [string]$TargetType, [string]$TargetValue, [string]$Text = 'Coordinate first.', [DateTime]$AtUtc = [DateTime]::UtcNow.AddMinutes(-1), [string]$ExpiresAt = '') {
    $safeKey = ($TargetValue.Trim() -replace '[^A-Za-z0-9\-]', '-' -replace '-{2,}', '-').Trim('-')
    if (-not $safeKey) { $safeKey = 'unknown' }
    $file = "$(StampUtc $AtUtc)_${Kind}_${TargetType}_${safeKey}_${Id}.json"
    $body = [ordered]@{
        schema    = 1
        id        = $Id
        at        = IsoUtc $AtUtc
        kind      = $Kind
        target    = [ordered]@{ type = $TargetType; value = $TargetValue }
        sender    = [ordered]@{ id = 'agent-alpha'; name = 'amber-falcon'; program = 'claude-code'; project = 'sample-a'; ticket = 'DEMO-0001' }
        authority = 'agent'
        text      = $Text
    }
    if ($ExpiresAt) { $body['expiresAt'] = $ExpiresAt }
    Write-Utf8 (Join-Path (Join-Path $Store 'messages') $file) ($body | ConvertTo-Json -Depth 6 -Compress)
}

function Invoke-AgyHook([string]$Mode, [string]$PayloadJson, [hashtable]$EnvMap) {
    $psi = [Diagnostics.ProcessStartInfo]::new('node')
    foreach ($a in '-r', $spy, $hook, $Mode) { $psi.ArgumentList.Add($a) }
    $psi.RedirectStandardInput = $psi.RedirectStandardOutput = $psi.RedirectStandardError = $true
    foreach ($k in 'SZA_HOOKS_OFF', 'SZA_NO_AGENT_MESSAGES_HOOK', 'SZA_OWN_PROGRAMS_GUARD', 'SZA_NO_OWN_PROGRAMS_GUARD', 'SZA_OWN_PROGRAMS_FALLBACK', 'SZA_OWN_PROGRAMS_FAMILIES', 'SZA_ALLOW_HOST_GUI', 'SZA_AGENT_MESSAGES_DIR', 'FILEDO_STATE_DIR', 'SZA_AGENT_ID', 'SZA_AGENT_NAME', 'SZA_PROJECT_KEY', 'SZA_PROJECT_NAME', 'SZA_PASS_TICKET', 'SZA_TICKET_ID', 'CLAUDE_CODE_SESSION_ID') {
        $null = $psi.Environment.Remove($k)
    }
    $psi.Environment['FILEDO_STATE_DIR'] = (Join-Path $work 'no-filedo-state')
    if ($EnvMap) {
        foreach ($k in $EnvMap.Keys) { $psi.Environment[$k] = [string]$EnvMap[$k] }
    }
    $p = [Diagnostics.Process]::Start($psi)
    $p.StandardInput.Write($PayloadJson)
    $p.StandardInput.Close()
    $errTask = $p.StandardError.ReadToEndAsync()
    $out = $p.StandardOutput.ReadToEnd()
    $p.WaitForExit()
    $err = $errTask.Result
    $spawns = [regex]::Matches($err, '(?m)^SPAWN ').Count
    $verdict = try { $out | ConvertFrom-Json } catch { $null }
    return [pscustomobject]@{
        exitCode = $p.ExitCode
        spawns   = $spawns
        raw      = $out.Trim()
        stderr   = $err.Trim()
        verdict  = $verdict
    }
}

$fakeRepo = Join-Path $work 'repo'
Write-Utf8 (Join-Path $fakeRepo '.sza-canon.json') '{ "overlay": [], "canon": { "model": "reference" } }'
Write-Utf8 (Join-Path $fakeRepo '.sza-profile.json') (@{ version = '1'; projectName = 'demo-proj'; envPrefix = 'SZA'; paths = @{ specsDir = 'PLAN' } } | ConvertTo-Json -Depth 4)
Write-Utf8 (Join-Path $fakeRepo 'PLAN\DEMO-0001_demo.md') '# DEMO-0001'
Write-Utf8 (Join-Path $fakeRepo 'CLAUDE.md') (('x' * 25000) + 'END')
$longFile = Join-Path $fakeRepo 'src\long.txt'
Write-Utf8 $longFile ((1..520 | ForEach-Object { "line $_" }) -join "`n")

$emptyStore = New-MsgStore 'empty'
$otherStore = New-MsgStore 'other'
$now = [DateTime]::UtcNow
Add-Msg $otherStore 'msg-other-1' 'stop' 'project' 'other-proj' 'Wrong project.'
Add-Msg $otherStore 'msg-other-2' 'stop' 'agent' 'agent-someone-else' 'Wrong agent.'
Add-Msg $otherStore 'msg-other-3' 'stop' 'ticket' 'DEMO-9999' 'Wrong ticket.'

$stopStore = New-MsgStore 'stop'
Add-Msg $stopStore 'msg-stop-agy' 'stop' 'agent' 'agent-agy' 'Halt edits now.'

$pauseActiveStore = New-MsgStore 'pause-active'
Add-Msg $pauseActiveStore 'msg-pause-act' 'pause' 'project' 'demo-proj' 'Pause active.' $now.AddMinutes(-5) (IsoUtc $now.AddMinutes(30))

$pauseExpStore = New-MsgStore 'pause-exp'
Add-Msg $pauseExpStore 'msg-pause-exp' 'pause' 'project' 'demo-proj' 'Pause expired.' $now.AddHours(-2) (IsoUtc $now.AddMinutes(-1))

$infoBudgetStore = New-MsgStore 'info-budget'
Add-Msg $infoBudgetStore 'msg-info-b' 'info' 'agent' 'agent-agy' 'Heads up budget.'

$infoReadStore = New-MsgStore 'info-read'
Add-Msg $infoReadStore 'msg-info-r' 'info' 'agent' 'agent-agy' 'Heads up read.'

$preInvStore = New-MsgStore 'preinv'
Add-Msg $preInvStore 'msg-preinv-1' 'attention' 'agent' 'agent-agy' 'Read before replying.'

$stopEvStore = New-MsgStore 'stopev'
Add-Msg $stopEvStore 'msg-stopev-1' 'attention' 'agent' 'agent-agy' 'Unread at stop.'

# A project message names the registry key, which differs from the profile name (CANONR-1505).
$regStore = New-MsgStore 'registry'
Add-Msg $regStore 'msg-reg-1' 'stop' 'project' 'reg-key' 'By registry key.'
$regState = Join-Path $work 'reg-state'
Write-Utf8 (Join-Path $work 'repos.json') (@{ repos = @(@{ key = 'reg-key'; path = $fakeRepo }) } | ConvertTo-Json -Depth 4)
Write-Utf8 (Join-Path $regState 'cli-settings.json') (@{ agents = @{ messagesDir = $regStore; idEnv = @('SZA_AGENT_ID'); activityRegistry = @{ path = (Join-Path $work 'repos.json'); subDir = 'temp/AGENT-CHAT' } } } | ConvertTo-Json -Depth 5)

$missingState = Join-Path $work 'no-filedo-state'
$on = @{ SZA_OWN_PROGRAMS_GUARD = '1' }
$baseMsgEnv = @{
    SZA_AGENT_ID    = 'agent-agy'
    SZA_AGENT_NAME  = 'nick-agy'
    SZA_PROJECT_KEY = 'demo-proj'
    SZA_PASS_TICKET = 'DEMO-0001'
}
function MsgEnv([string]$Store, [hashtable]$Extra = @{}) {
    $h = @{}
    foreach ($k in $baseMsgEnv.Keys) { $h[$k] = $baseMsgEnv[$k] }
    $h['SZA_AGENT_MESSAGES_DIR'] = $Store
    foreach ($k in $Extra.Keys) { $h[$k] = $Extra[$k] }
    return $h
}

$cases = @(
    @{ name = 'du is refused'; cmd = 'du -sh .'; env = $on; want = 'deny'; match = 'filedo sizes'; spawns = 1 }
    @{ name = 'recursive listing is refused'; cmd = 'Get-ChildItem -Recurse'; env = $on; want = 'deny'; match = 'filedo list'; spawns = 1 }
    @{ name = 'git status starts nothing'; cmd = 'git status'; env = $on; want = 'allow'; spawns = 0 }
    @{ name = 'plain ls is refused'; cmd = 'ls'; env = $on; want = 'deny'; match = 'filedo list'; spawns = 1 }
    @{ name = 'plain gci is refused'; cmd = 'gci src'; env = $on; want = 'deny'; match = 'filedo list'; spawns = 1 }
    @{ name = 'python replace is refused'; cmd = 'python -c "p.write_text(p.read_text().replace(''a'',''b''))"'; env = $on; want = 'deny'; match = 'filedo replace-text'; spawns = 1 }
    @{ name = 'python re.sub is refused'; cmd = 'python3 -c "import re; p=''f''; open(p,''w'').write(re.sub(''a'',''b'',open(p).read()))"'; env = $on; want = 'deny'; match = 'filedo replace-text'; spawns = 1 }
    @{ name = 'pwsh Set-Content is refused'; cmd = '(Get-Content f.txt) -replace ''a'',''b'' | Set-Content f.txt'; env = $on; want = 'deny'; match = 'filedo replace-text'; spawns = 1 }
    @{ name = 'pwsh WriteAllText is refused'; cmd = '[IO.File]::WriteAllText(''f.txt'', [IO.File]::ReadAllText(''f.txt'').Replace(''a'',''b''))'; env = $on; want = 'deny'; match = 'filedo replace-text'; spawns = 1 }
    @{ name = 'python script starts nothing'; cmd = 'python tools/docs/check-documents.py'; env = $on; want = 'allow'; spawns = 0 }
    @{ name = 'python stdout replace no spawn'; cmd = 'python -c "print(open(''f'').read().replace(''a'',''b''))"'; env = $on; want = 'allow'; spawns = 0 }
    @{ name = 'plain Set-Content no spawn'; cmd = 'Set-Content f.txt "hello"'; env = $on; want = 'allow'; spawns = 0 }
    @{ name = 'write-only WriteAllText no spawn'; cmd = '[IO.File]::WriteAllText(''f.txt'', ''hello'')'; env = $on; want = 'allow'; spawns = 0 }
    @{ name = 'git ls-files starts nothing'; cmd = 'git ls-files'; env = $on; want = 'allow'; spawns = 0 }
    @{ name = 'SZA_HOOKS_OFF allows'; cmd = 'du -sh .'; env = @{ SZA_OWN_PROGRAMS_GUARD = '1'; SZA_HOOKS_OFF = '1' }; want = 'allow'; spawns = 0 }
    @{ name = 'guard off allows'; cmd = 'du -sh .'; env = @{ SZA_OWN_PROGRAMS_GUARD = '0' }; want = 'allow'; spawns = 0 }
    @{ name = 'daemon gate is refused first'; cmd = 'pwsh tools/assert-x.ps1'; daemon = $true; env = $on; want = 'deny'; match = 'fire-and-forget'; spawns = 1 }
    @{ name = 'daemon also reaches the guard'; cmd = 'du -sh .'; daemon = $true; env = $on; want = 'deny'; match = 'filedo sizes'; spawns = 2 }
    @{ name = 'host GUI self-test is refused'; cmd = 'app.exe --selftest'; env = $on; want = 'deny'; match = 'guard-host-gui'; spawns = 1 }
    @{ name = 'raw adb media_session volume raise is refused'; cmd = 'adb shell cmd media_session volume --stream 3 --set 1'; env = $on; want = 'deny'; match = 'guard-host-gui'; spawns = 1 }
    @{ name = 'raw adb media volume raise is refused'; cmd = 'adb shell media volume --stream 3 --set 7'; env = $on; want = 'deny'; match = 'guard-host-gui'; spawns = 1 }
    @{ name = 'raw adb input keyevent 24 is refused'; cmd = 'adb shell input keyevent 24'; env = $on; want = 'deny'; match = 'guard-host-gui'; spawns = 1 }
    @{ name = 'raw adb settings volume_music raise is refused'; cmd = 'adb shell settings put system volume_music_speaker 5'; env = $on; want = 'deny'; match = 'guard-host-gui'; spawns = 1 }
    @{ name = 'raw adb settings volume_ring is refused'; cmd = 'adb shell settings put system volume_ring_speaker 0'; env = $on; want = 'deny'; match = 'guard-host-gui'; spawns = 1 }
    @{ name = 'raw adb settings volume_alarm is refused'; cmd = 'adb shell settings put system volume_alarm_speaker 2'; env = $on; want = 'deny'; match = 'guard-host-gui'; spawns = 1 }
    @{ name = 'raw adb volume mute --set 0 is allowed'; cmd = 'adb shell cmd media_session volume --stream 3 --set 0'; env = $on; want = 'allow'; spawns = 1 }
    @{ name = 'raw adb volume raise with owner-word is allowed'; cmd = 'adb shell input keyevent 24 # owner-word: test speaker'; env = $on; want = 'allow'; spawns = 1 }
    @{ name = 'plain adb dumpsys audio starts nothing'; cmd = 'adb shell dumpsys audio'; env = $on; want = 'allow'; spawns = 0 }
    @{ name = 'unreadable family table allows'; cmd = 'du -sh .'; env = @{ SZA_OWN_PROGRAMS_GUARD = '1'; SZA_OWN_PROGRAMS_FAMILIES = 'Z:/no-such-table.json' }; want = 'allow'; spawns = 0 }
    # AGENT-MESSAGES 0.1 prefilter & routing cases (CANONR-1448)
    @{ name = 'agent-msg unconfigured store skips'; cmd = 'git status'; env = $baseMsgEnv; want = 'allow'; spawns = 0 }
    @{ name = 'agent-msg missing store skips'; cmd = 'git status'; env = (MsgEnv (Join-Path $work 'no-such-store')); want = 'allow'; spawns = 0 }
    @{ name = 'agent-msg empty store skips'; cmd = 'git status'; env = (MsgEnv $emptyStore); want = 'allow'; spawns = 0 }
    @{ name = 'agent-msg non-matching store skips'; cmd = 'git status'; env = (MsgEnv $otherStore); want = 'allow'; spawns = 0 }
    @{ name = 'agent-msg no-hook switch skips stop'; env = (MsgEnv $stopStore @{ SZA_NO_AGENT_MESSAGES_HOOK = '1' }); payload = @{ toolCall = @{ name = 'edit_file'; args = @{ Path = (Join-Path $fakeRepo 'src\app.ps1') } }; cwd = $fakeRepo }; want = 'allow'; spawns = 0 }
    @{ name = 'agent-msg no-hook keeps own-programs guard'; cmd = 'du -sh .'; env = (MsgEnv $stopStore @{ SZA_NO_AGENT_MESSAGES_HOOK = '1'; SZA_OWN_PROGRAMS_GUARD = '1' }); want = 'deny'; match = 'filedo sizes'; spawns = 1 }
    @{ name = 'agent-msg stop denies edit_file'; env = (MsgEnv $stopStore); payload = @{ toolCall = @{ name = 'edit_file'; args = @{ Path = (Join-Path $fakeRepo 'src\app.ps1') } }; workspacePaths = @($fakeRepo); conversationId = 'agent-agy' }; want = 'deny'; match = 'msg-stop-agy'; spawns = 1 }
    @{ name = 'agent-msg stop denies run_command'; env = (MsgEnv $stopStore); payload = @{ toolCall = @{ name = 'run_command'; args = @{ CommandLine = 'git status'; Cwd = $fakeRepo } }; conversationId = 'agent-agy' }; want = 'deny'; match = 'msg-stop-agy'; spawns = 1 }
    @{ name = 'agent-msg stop denies call_mcp_tool write_text'; env = (MsgEnv $stopStore); payload = @{ toolCall = @{ name = 'call_mcp_tool'; args = @{ ServerName = 'filedo'; ToolName = 'write_text'; Arguments = @{ path = 'a.txt'; content = 'x' } } }; cwd = $fakeRepo }; want = 'deny'; match = 'msg-stop-agy'; spawns = 1 }
    @{ name = 'agent-msg stop denies read_file'; env = (MsgEnv $stopStore); payload = @{ toolCall = @{ name = 'read_file'; args = @{ Path = (Join-Path $fakeRepo 'src\app.ps1') } }; cwd = $fakeRepo }; want = 'deny'; match = 'msg-stop-agy'; spawns = 1 }
    @{ name = 'agent-msg stop allows filedo agents confirm'; env = (MsgEnv $stopStore); payload = @{ toolCall = @{ name = 'run_command'; args = @{ CommandLine = 'filedo agents confirm --id msg-stop-agy'; Cwd = $fakeRepo } } }; want = 'allow'; spawns = 1 }
    @{ name = 'agent-msg stop allows mcp filedo agents read'; env = (MsgEnv $stopStore); payload = @{ toolCall = @{ name = 'call_mcp_tool'; args = @{ ServerName = 'filedo'; ToolName = 'agents'; Arguments = @{ action = 'read' } } }; cwd = $fakeRepo }; want = 'allow'; spawns = 1 }
    @{ name = 'agent-msg stop allows active ticket spec edit'; env = (MsgEnv $stopStore); payload = @{ toolCall = @{ name = 'edit_file'; args = @{ Path = (Join-Path $fakeRepo 'PLAN\DEMO-0001_demo.md') } }; cwd = $fakeRepo }; want = 'allow'; spawns = 1 }
    @{ name = 'agent-msg active pause denies edit_file'; env = (MsgEnv $pauseActiveStore); payload = @{ toolCall = @{ name = 'edit_file'; args = @{ Path = (Join-Path $fakeRepo 'src\app.ps1') } }; cwd = $fakeRepo }; want = 'deny'; match = 'msg-pause-act'; spawns = 1 }
    @{ name = 'agent-msg project stop by registry key denies edit_file'; env = @{ SZA_AGENT_ID = 'agent-agy'; FILEDO_STATE_DIR = $regState }; payload = @{ toolCall = @{ name = 'edit_file'; args = @{ Path = (Join-Path $fakeRepo 'src\app.ps1') } }; cwd = $fakeRepo }; want = 'deny'; match = 'msg-reg-1'; spawns = 1 }
    @{ name = 'agent-msg expired pause allows edit_file'; env = (MsgEnv $pauseExpStore); payload = @{ toolCall = @{ name = 'edit_file'; args = @{ Path = (Join-Path $fakeRepo 'src\app.ps1') } }; cwd = $fakeRepo }; want = 'allow'; spawns = 1 }
    @{ name = 'agent-msg info merges with rules budget warning'; env = (MsgEnv $infoBudgetStore); payload = @{ toolCall = @{ name = 'edit_file'; args = @{ Path = (Join-Path $fakeRepo 'CLAUDE.md'); Target = 'END'; Replacement = ('y' * 100) } }; cwd = $fakeRepo }; want = 'allow'; match = 'msg-info-b[\s\S]*20000'; spawns = 2 }
    @{ name = 'agent-msg info merges with read_file overwrite'; env = (MsgEnv $infoReadStore); payload = @{ toolCall = @{ name = 'read_file'; args = @{ Path = $longFile } }; cwd = $fakeRepo }; want = 'allow'; match = 'msg-info-r'; requireOverwrite = $true; spawns = 2 }
    @{ name = 'agent-msg preinvocation empty skips'; mode = 'preinvocation'; env = (MsgEnv $emptyStore); payload = @{ conversationId = 'agent-agy'; workspacePaths = @($fakeRepo); invocationNum = 2 }; wantEmpty = $true; spawns = 0 }
    @{ name = 'agent-msg stop mode empty allows'; mode = 'stop'; env = (MsgEnv $emptyStore); payload = @{ conversationId = 'agent-agy'; workspacePaths = @($fakeRepo); terminationReason = 'NO_TOOL_CALL' }; want = 'allow'; spawns = 0 }
    @{ name = 'agent-msg stop mode USER_CANCELED skips'; mode = 'stop'; env = (MsgEnv $stopEvStore); payload = @{ conversationId = 'agent-agy'; workspacePaths = @($fakeRepo); terminationReason = 'USER_CANCELED' }; want = 'allow'; spawns = 0 }
    # Sequential once-only pairs run in parallel with other cases on their own isolated stores.
    @{
        name = 'agent-msg preinvocation delivers unread once'
        pair = 'preinvocation'
        mode = 'preinvocation'
        env = (MsgEnv $preInvStore)
        payload = @{ conversationId = 'agent-agy'; workspacePaths = @($fakeRepo); invocationNum = 2 }
        match = 'msg-preinv-1'
        spawns = 1
    }
    @{
        name = 'agent-msg stop mode continues once on unread'
        pair = 'stop'
        mode = 'stop'
        env = (MsgEnv $stopEvStore)
        payload = @{ conversationId = 'agent-agy'; workspacePaths = @($fakeRepo); terminationReason = 'NO_TOOL_CALL' }
        match = 'msg-stopev-1'
        spawns = 1
    }
)

try {
    $results = @($cases | ForEach-Object -ThrottleLimit 16 -Parallel {
        $c = $_
        $mode = if ($c.mode) { $c.mode } else { 'pretool' }
        function Run-Once([string]$RunMode, [string]$BodyJson) {
            $psi = [Diagnostics.ProcessStartInfo]::new('node')
            foreach ($a in '-r', $using:spy, $using:hook, $RunMode) { $psi.ArgumentList.Add($a) }
            $psi.RedirectStandardInput = $psi.RedirectStandardOutput = $psi.RedirectStandardError = $true
            foreach ($k in 'SZA_HOOKS_OFF', 'SZA_NO_AGENT_MESSAGES_HOOK', 'SZA_OWN_PROGRAMS_GUARD', 'SZA_NO_OWN_PROGRAMS_GUARD', 'SZA_OWN_PROGRAMS_FALLBACK', 'SZA_OWN_PROGRAMS_FAMILIES', 'SZA_ALLOW_HOST_GUI', 'SZA_AGENT_MESSAGES_DIR', 'FILEDO_STATE_DIR', 'SZA_AGENT_ID', 'SZA_AGENT_NAME', 'SZA_PROJECT_KEY', 'SZA_PROJECT_NAME', 'SZA_PASS_TICKET', 'SZA_TICKET_ID', 'CLAUDE_CODE_SESSION_ID') {
                $null = $psi.Environment.Remove($k)
            }
            $psi.Environment['FILEDO_STATE_DIR'] = $using:missingState
            foreach ($k in $c.env.Keys) { $psi.Environment[$k] = [string]$c.env[$k] }
            $p = [Diagnostics.Process]::Start($psi)
            $p.StandardInput.Write($BodyJson)
            $p.StandardInput.Close()
            $errTask = $p.StandardError.ReadToEndAsync()
            $out = $p.StandardOutput.ReadToEnd()
            $p.WaitForExit()
            $spawns = [regex]::Matches($errTask.Result, '(?m)^SPAWN ').Count
            $verdict = try { $out | ConvertFrom-Json } catch { $null }
            [pscustomobject]@{ exitCode = $p.ExitCode; spawns = $spawns; raw = $out.Trim(); verdict = $verdict }
        }

        if ($c.payload) {
            $body = $c.payload | ConvertTo-Json -Compress -Depth 6
        }
        else {
            $toolArgs = @{ CommandLine = $c.cmd; Cwd = $using:root }
            if ($c.daemon) { $toolArgs.IsDaemon = $true }
            $body = @{ toolCall = @{ name = 'run_command'; args = $toolArgs } } | ConvertTo-Json -Compress -Depth 5
        }

        if ($c.pair -eq 'preinvocation') {
            $r1 = Run-Once $mode $body
            $t1 = try { [string]$r1.verdict.injectSteps[0].systemMessage.systemMessage } catch { '' }
            $ok1 = ($r1.exitCode -eq 0 -and $r1.spawns -eq 1 -and $t1 -match $c.match -and $t1 -match 'amber-falcon' -and $t1 -match 'info only')
            $r2 = Run-Once $mode $body
            $ok2 = ($r2.exitCode -eq 0 -and $r2.spawns -eq 1 -and $null -ne $r2.verdict -and @($r2.verdict.PSObject.Properties).Count -eq 0)
            [pscustomobject]@{ ok = $ok1; name = $c.name; detail = "exit $($r1.exitCode), spawns $($r1.spawns), out $($r1.raw)" }
            [pscustomobject]@{ ok = $ok2; name = 'agent-msg preinvocation does not repeat delivered'; detail = "exit $($r2.exitCode), spawns $($r2.spawns), out $($r2.raw)" }
            return
        }
        if ($c.pair -eq 'stop') {
            $r1 = Run-Once $mode $body
            $ok1 = ($r1.exitCode -eq 0 -and $r1.spawns -eq 1 -and $r1.verdict.decision -eq 'continue' -and ([string]$r1.verdict.reason) -match $c.match)
            $r2 = Run-Once $mode $body
            $ok2 = ($r2.exitCode -eq 0 -and $r2.spawns -eq 1 -and $r2.verdict.decision -eq 'allow')
            [pscustomobject]@{ ok = $ok1; name = $c.name; detail = "exit $($r1.exitCode), spawns $($r1.spawns), out $($r1.raw)" }
            [pscustomobject]@{ ok = $ok2; name = 'agent-msg stop mode allows repeat without loop'; detail = "exit $($r2.exitCode), spawns $($r2.spawns), out $($r2.raw)" }
            return
        }

        $r = Run-Once $mode $body
        $ok = ($r.exitCode -eq 0) -and ($r.spawns -eq $c.spawns) -and ($null -ne $r.verdict)
        if ($ok -and $c.wantEmpty) {
            $ok = (@($r.verdict.PSObject.Properties).Count -eq 0)
        }
        elseif ($ok) {
            $ok = ($r.verdict.decision -eq $c.want) -and (-not $c.match -or ([string]$r.verdict.reason) -match $c.match)
        }
        if ($ok -and $c.requireOverwrite) {
            $ok = ($null -ne $r.verdict.PSObject.Properties['overwrite']) -and ($null -ne $r.verdict.overwrite)
        }
        [pscustomobject]@{ ok = $ok; name = $c.name; detail = "exit $($r.exitCode), spawns $($r.spawns), out $($r.raw)" }
    })
}
finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }

$failed = @($results | Where-Object { -not $_.ok })
foreach ($r in $results) { Write-Host ("{0} {1}" -f ($(if ($r.ok) { 'PASS' } else { 'FAIL' }), $r.name)) }
foreach ($r in $failed) { Write-Host "  $($r.name): $($r.detail)" }
Write-Host "agy-hook: $($results.Count - $failed.Count)/$($results.Count) passed"
exit ($failed.Count -gt 0 -or $results.Count -ne ($cases.Count + 2) ? 1 : 0)
