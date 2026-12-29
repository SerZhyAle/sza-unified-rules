#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for hooks/guard-filedo-mcp-lease.ps1 and hooks/agy-hook.cjs call_mcp_tool routing (CANONR-1360).

.DESCRIPTION
    Runs guard-filedo-mcp-lease.ps1 in-process against a throwaway portfolio root (stage.json + devices/) and
    runs agy-hook.cjs with a node spawn spy to verify zero pwsh spawns on local and read-only calls:
      1. Allows local calls, read-only tools, dry-run: true, undo without positive run-id, android_packages
         without install, copy from-host only, to-host 'local', and unknown non-catalog hosts.
      2. Refuses foreign-live leases (by name, ssh alias, leaseKey, adb:<serial>, move from-host, copy to-host,
         replace_text, delete, undo with run-id, android_packages with install) naming the holder and
         device-lease.ps1.
      3. Refuses owner-hold (naming owner-hold and reason) and same-session different-holder leases.
      4. Allows own lease (matching session and holder), stale leases past SessionStaleMinutes, abandoned leases
         past TicketCeilingMinutes, and dead-owner leases past DeviceDeadOwnerGraceMinutes.
      5. Fails open on malformed JSON, missing stage.json, and SZA_HOOKS_OFF=1, and leaves lease files untouched.
      6. Verifies both Claude Code (exit 2, stderr) and Antigravity (exit 0, stdout deny JSON) shapes, plus
         agy-hook.cjs zero-spawn pre-filtering and deny forwarding.
      7. power (CANONR-1430): a lease guards every action with host except status and wake; without host the five
         actions that change this PC are refused and name the shell form with the owner's word.

    Exit codes: 0 all passed; 1 assertion failed.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$hook = Join-Path $repoRoot 'hooks\guard-filedo-mcp-lease.ps1'
$agyHook = Join-Path $repoRoot 'hooks\agy-hook.cjs'
. (Join-Path $repoRoot 'tools\harness\devices\_device-lease.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('filedo-mcp-lease-guard-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$pqRoot = Join-Path $scratch 'portfolio'
$devicesDir = Join-Path $pqRoot 'devices'
$null = New-Item -ItemType Directory -Path $devicesDir -Force

$run = 0
$failed = 0

$hookSource = [regex]::Replace([IO.File]::ReadAllText($hook), '(?s)<#.*?#>', '')
$hookSource = $hookSource.Replace('$PSScriptRoot', ("'" + (Split-Path $hook -Parent).Replace("'", "''") + "'"))
$hookSource = [regex]::Replace($hookSource, '\bcatch\s*\{', { param($m) 'catch { if ($_.Exception.Message -eq ''__SZA_HOOK_EXIT__'') { throw };' })
$hookSource = [regex]::Replace($hookSource, '\bexit\s+(0|2)\b', '$global:LASTEXITCODE = $1; throw ''__SZA_HOOK_EXIT__''')
$hookSb = [scriptblock]::Create($hookSource)

function Invoke-Guard([string]$InputText) {
    Set-StrictMode -Off
    $oldIn = [Console]::In; $oldErr = [Console]::Error; $oldOut = [Console]::Out
    $stderr = [IO.StringWriter]::new(); $stdout = [IO.StringWriter]::new()
    try {
        [Console]::SetIn([IO.StringReader]::new($InputText))
        [Console]::SetError($stderr)
        [Console]::SetOut($stdout)
        $global:LASTEXITCODE = 0
        try { & $hookSb } catch { if ($_.Exception.Message -ne '__SZA_HOOK_EXIT__') { throw } }
        $code = $global:LASTEXITCODE
    }
    finally {
        [Console]::SetIn($oldIn); [Console]::SetError($oldErr); [Console]::SetOut($oldOut)
    }
    return [pscustomobject]@{ code = $code; out = $stdout.ToString().Trim(); err = $stderr.ToString().Trim() }
}

function Claude-Call([string]$Tool, [hashtable]$ToolInput) {
    return (@{ tool_name = "mcp__filedo__$Tool"; tool_input = $ToolInput } | ConvertTo-Json -Compress -Depth 6)
}

function Agy-Call([string]$Tool, $ToolArgs, [string]$Server = 'filedo') {
    return (@{ toolCall = @{ name = 'call_mcp_tool'; args = @{ ServerName = $Server; ToolName = $Tool; Arguments = $ToolArgs } } } | ConvertTo-Json -Compress -Depth 6)
}

function Write-Lease([string]$Key, [hashtable]$Fields) {
    $path = Join-Path $devicesDir (($Key -replace ':', '_') + '.json')
    $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $obj = [ordered]@{
        schema         = 1
        id             = $Key
        sessionId      = 'foreign-session-12345678'
        holder         = ''
        project        = 'OtherProj'
        host           = 'TESTPC'
        pid            = 0
        reason         = 'other scenario'
        claimedAt      = $nowMs
        lastSeenAt     = $nowMs
        transcriptPath = ''
    }
    foreach ($k in $Fields.Keys) { $obj[$k] = $Fields[$k] }
    [IO.File]::WriteAllText($path, ($obj | ConvertTo-Json -Compress -Depth 4), [Text.UTF8Encoding]::new($false))
    return $path
}

function Assert-Case([string]$Name, [bool]$Ok, [string]$Detail) {
    $script:run++
    if ($Ok) { Write-Host "PASS  $Name" }
    else { $script:failed++; Write-Host "FAIL  $Name - $Detail" }
}

$envNames = 'SZA_HOOKS_OFF', 'SZA_PORTFOLIO_ROOT', 'SZA_STAGE_CONFIG', 'SZA_AGENT_ID', 'SZA_DEVICE_HOLDER'
$saved = @{}
foreach ($n in $envNames) { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }

try {
    $env:SZA_HOOKS_OFF = $null
    $env:SZA_PORTFOLIO_ROOT = $pqRoot
    $env:SZA_STAGE_CONFIG = $null
    $env:SZA_AGENT_ID = 'self-session-00001111'
    $env:SZA_DEVICE_HOLDER = ''

    $stagePath = Join-Path $pqRoot 'stage.json'
    $stageJson = @{
        stages = @(
            @{ name = 'STAGEBOX'; ssh = 'stage-ssh'; leaseKey = 'node:STAGEBOX' }
        )
        hosts  = @(
            @{ name = 'BOXA'; ssh = 'boxa-ssh'; leaseKey = 'node:BOXA' },
            @{ name = 'BOXB'; ssh = 'boxb-ssh'; leaseKey = 'node:BOXB' },
            @{ name = 'BOXFREE'; ssh = 'boxfree-ssh'; leaseKey = 'node:BOXFREE' },
            @{ name = 'BOXMINE'; ssh = 'boxmine-ssh'; leaseKey = 'node:BOXMINE' },
            @{ name = 'BOXSTALE'; ssh = 'boxstale-ssh'; leaseKey = 'node:BOXSTALE' },
            @{ name = 'BOXOLD'; ssh = 'boxold-ssh'; leaseKey = 'node:BOXOLD' },
            @{ name = 'BOXDEAD'; ssh = 'boxdead-ssh'; leaseKey = 'node:BOXDEAD' },
            @{ name = 'BOXOWNER'; ssh = 'boxowner-ssh'; leaseKey = 'node:BOXOWNER' }
        )
    } | ConvertTo-Json -Depth 5
    [IO.File]::WriteAllText($stagePath, $stageJson, [Text.UTF8Encoding]::new($false))

    $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $oldStaleMs = [DateTimeOffset]::UtcNow.AddMinutes(-120).ToUnixTimeMilliseconds()
    $oldCeilingMs = [DateTimeOffset]::UtcNow.AddHours(-12).ToUnixTimeMilliseconds()

    $null = Write-Lease 'node:BOXA' @{ sessionId = 'other-sess-aaaa1111'; project = 'Alpha'; reason = 'ui check' }
    $null = Write-Lease 'node:BOXB' @{ sessionId = 'other-sess-bbbb2222'; project = 'Beta'; reason = 'build copy' }
    $null = Write-Lease 'node:STAGEBOX' @{ sessionId = 'self-session-00001111'; holder = 'sub-other'; project = 'Self'; reason = 'subagent run' }
    $null = Write-Lease 'node:BOXMINE' @{ sessionId = 'self-session-00001111'; holder = ''; project = 'Self'; reason = 'my work' }
    $stalePath = Write-Lease 'node:BOXSTALE' @{ sessionId = 'stale-sess-11112222'; claimedAt = $oldStaleMs; lastSeenAt = $oldStaleMs }
    $null = Write-Lease 'node:BOXOLD' @{ sessionId = 'old-sess-33334444'; claimedAt = $oldCeilingMs; lastSeenAt = $nowMs }
    # Dead PID (999999) quiet past dead-owner grace (10 min), within session stale window (45 min).
    $deadQuietMs = [DateTimeOffset]::UtcNow.AddMinutes(-20).ToUnixTimeMilliseconds()
    $null = Write-Lease 'node:BOXDEAD' @{ sessionId = 'dead-sess-55556666'; pid = 999999; claimedAt = $deadQuietMs; lastSeenAt = $deadQuietMs }
    $null = Write-Lease 'node:BOXOWNER' @{ sessionId = 'owner-hold'; project = 'Owner'; reason = 'manual editing' }
    $null = Write-Lease 'SER1234' @{ sessionId = 'phone-sess-77778888'; project = 'Mob'; reason = 'device walk' }

    # 1. Local and read-only calls allow
    foreach ($tc in @(
        @{ name = 'local write_text'; j = (Claude-Call 'write_text' @{ path = 'a.txt'; text = 'x' }) }
        @{ name = 'to-host local write/copy'; j = (Claude-Call 'copy' @{ 'from-host' = 'BOXA'; 'to-host' = 'local'; sources = @('C:/a'); destination = 'C:/b' }) }
        @{ name = 'copy from-host held only (read-only src)'; j = (Claude-Call 'copy' @{ 'from-host' = 'BOXA'; sources = @('C:/a'); destination = 'C:/b' }) }
        @{ name = 'read-only list on held host'; j = (Claude-Call 'list' @{ host = 'BOXA'; path = 'C:/' }) }
        @{ name = 'android_packages without install on held phone'; j = (Claude-Call 'android_packages' @{ host = 'adb:SER1234' }) }
        @{ name = 'undo without run-id on held host'; j = (Claude-Call 'undo' @{ host = 'BOXA' }) }
        @{ name = 'undo run-id 0 on held host'; j = (Claude-Call 'undo' @{ host = 'BOXA'; 'run-id' = 0 }) }
        @{ name = 'dry-run true on held host'; j = (Claude-Call 'delete' @{ host = 'BOXA'; paths = @('C:/x'); 'dry-run' = $true; yes = $true }) }
        @{ name = 'unleased catalog host'; j = (Claude-Call 'write_text' @{ host = 'BOXFREE'; path = 'C:/a.txt'; text = 'x' }) }
        @{ name = 'unknown non-catalog host'; j = (Claude-Call 'write_text' @{ host = 'EXTERNAL99'; path = 'C:/a.txt'; text = 'x' }) }
        @{ name = 'own lease matching session and holder'; j = (Claude-Call 'write_text' @{ host = 'BOXMINE'; path = 'C:/a.txt'; text = 'x' }) }
        @{ name = 'stale lease allowed'; j = (Claude-Call 'write_text' @{ host = 'BOXSTALE'; path = 'C:/a.txt'; text = 'x' }) }
        @{ name = 'ceiling-expired lease allowed'; j = (Claude-Call 'write_text' @{ host = 'BOXOLD'; path = 'C:/a.txt'; text = 'x' }) }
        @{ name = 'power status on held host'; j = (Claude-Call 'power' @{ action = 'status'; host = 'BOXA' }) }
        @{ name = 'power wake (mac names another computer)'; j = (Claude-Call 'power' @{ action = 'wake'; host = 'BOXA'; mac = '00-11-22-AA-BB-CC' }) }
        @{ name = 'power restart on own lease'; j = (Claude-Call 'power' @{ action = 'restart'; host = 'BOXMINE'; yes = $true }) }
        @{ name = 'local power status'; j = (Claude-Call 'power' @{ action = 'status' }) }
        @{ name = 'local power cancel'; j = (Claude-Call 'power' @{ action = 'cancel' }) }
        @{ name = 'local power screen-on'; j = (Claude-Call 'power' @{ action = 'screen-on' }) }
        @{ name = 'dead-owner past grace allowed'; j = (Claude-Call 'write_text' @{ host = 'BOXDEAD'; path = 'C:/a.txt'; text = 'x' }) }
    )) {
        $r = Invoke-Guard $tc.j
        Assert-Case "allow: $($tc.name)" ($r.code -eq 0 -and -not $r.err -and -not $r.out) "code=$($r.code) err=$($r.err) out=$($r.out)"
    }

    # Stale lease file must NOT be swept/deleted by read-only guard.
    Assert-Case 'read-only check keeps stale lease file' ([IO.File]::Exists($stalePath)) 'stale lease file was deleted'

    # 2. Refusals (Claude exit 2 + stderr naming holder and device-lease.ps1)
    foreach ($tc in @(
        @{ name = 'write_text by name'; j = (Claude-Call 'write_text' @{ host = 'BOXA'; path = 'C:/a'; text = 'x' }); want = 'Alpha'; key = 'node:BOXA' }
        @{ name = 'replace_text by ssh alias'; j = (Claude-Call 'replace_text' @{ host = 'boxa-ssh'; paths = @('C:/a'); pairs = @(@{ old = 'a'; new = 'b' }) }); want = 'Alpha'; key = 'node:BOXA' }
        @{ name = 'delete by leaseKey'; j = (Claude-Call 'delete' @{ host = 'node:BOXA'; paths = @('C:/a'); yes = $true }); want = 'Alpha'; key = 'node:BOXA' }
        @{ name = 'copy to-host held'; j = (Claude-Call 'copy' @{ 'from-host' = 'BOXFREE'; 'to-host' = 'BOXB'; sources = @('C:/a'); destination = 'C:/b' }); want = 'Beta'; key = 'node:BOXB' }
        @{ name = 'copy_batch host held'; j = (Claude-Call 'copy_batch' @{ host = 'BOXA'; items = @(@{ src = 'C:/a'; dst = 'C:/b' }) }); want = 'Alpha'; key = 'node:BOXA' }
        @{ name = 'move from-host held'; j = (Claude-Call 'move' @{ 'from-host' = 'BOXA'; 'to-host' = 'local'; sources = @('C:/a'); destination = 'C:/b'; yes = $true }); want = 'Alpha'; key = 'node:BOXA' }
        @{ name = 'move_batch both held names both'; j = (Claude-Call 'move_batch' @{ 'from-host' = 'BOXA'; 'to-host' = 'BOXB'; items = @(@{ src = 'C:/a'; dst = 'C:/b' }); yes = $true }); want = 'Beta'; key = 'node:BOXA' }
        @{ name = 'undo with positive run-id'; j = (Claude-Call 'undo' @{ host = 'BOXA'; 'run-id' = 3 }); want = 'Alpha'; key = 'node:BOXA' }
        @{ name = 'android_packages with install'; j = (Claude-Call 'android_packages' @{ host = 'adb:SER1234'; install = 'app.apk' }); want = 'Mob'; key = 'SER1234' }
        @{ name = 'power restart on held host'; j = (Claude-Call 'power' @{ action = 'restart'; host = 'BOXA'; yes = $true }); want = 'Alpha'; key = 'node:BOXA' }
        @{ name = 'power cancel on held host'; j = (Claude-Call 'power' @{ action = 'cancel'; host = 'BOXA' }); want = 'Alpha'; key = 'node:BOXA' }
        @{ name = 'power sleep on owner-hold'; j = (Claude-Call 'power' @{ action = 'sleep'; host = 'BOXOWNER'; yes = $true }); want = 'owner-hold'; key = 'node:BOXOWNER' }
        @{ name = 'owner-hold refused'; j = (Claude-Call 'write_text' @{ host = 'BOXOWNER'; path = 'C:/a'; text = 'x' }); want = 'owner-hold'; key = 'node:BOXOWNER' }
        @{ name = 'same session different holder refused'; j = (Claude-Call 'write_text' @{ host = 'STAGEBOX'; path = 'C:/a'; text = 'x' }); want = 'sub-other'; key = 'node:STAGEBOX' }
    )) {
        $r = Invoke-Guard $tc.j
        $ok = $r.code -eq 2 -and $r.err -match [regex]::Escape($tc.want) -and $r.err -match [regex]::Escape($tc.key) -and $r.err -match 'device-lease\.ps1'
        Assert-Case "refuse claude: $($tc.name)" $ok "code=$($r.code) err=$($r.err)"
    }

    foreach ($action in 'shutdown', 'restart', 'sleep', 'hibernate', 'screen-off') {
        foreach ($extra in @{}, @{ host = 'local' }) {
            $r = Invoke-Guard (Claude-Call 'power' (@{ action = $action; yes = $true } + $extra))
            Assert-Case "refuse claude: power $action on this PC ($($extra.Count) host field)" ($r.code -eq 2 -and $r.err -match "filedo power $action" -and $r.err -match 'owner-word:') "code=$($r.code) err=$($r.err)"
        }
    }

    # 3. Antigravity payload shape (exit 0 + stdout JSON decision deny/allow), including JSON-string Arguments
    $agyDeny = Invoke-Guard (Agy-Call 'write_text' @{ host = 'BOXOWNER'; path = 'C:/a'; text = 'x' })
    $agyDenyObj = try { $agyDeny.out | ConvertFrom-Json } catch { $null }
    Assert-Case 'refuse agy: owner-hold JSON deny' ($agyDeny.code -eq 0 -and $agyDenyObj.decision -eq 'deny' -and $agyDenyObj.reason -match 'owner-hold' -and $agyDenyObj.reason -match 'device-lease\.ps1') "code=$($agyDeny.code) out=$($agyDeny.out)"

    $agyStrDeny = Invoke-Guard (Agy-Call 'move' (@{ 'from-host' = 'BOXA'; 'to-host' = 'local'; sources = @('C:/a'); yes = $true } | ConvertTo-Json -Compress))
    $agyStrObj = try { $agyStrDeny.out | ConvertFrom-Json } catch { $null }
    Assert-Case 'refuse agy: string Arguments JSON deny' ($agyStrDeny.code -eq 0 -and $agyStrObj.decision -eq 'deny' -and $agyStrObj.reason -match 'Alpha') "code=$($agyStrDeny.code) out=$($agyStrDeny.out)"

    $agyAllow = Invoke-Guard (Agy-Call 'write_text' @{ host = 'BOXMINE'; path = 'C:/a'; text = 'x' })
    Assert-Case 'allow agy: own lease JSON allow' ($agyAllow.code -eq 0 -and $agyAllow.out -eq '{"decision":"allow"}') "code=$($agyAllow.code) out=$($agyAllow.out)"

    # 4. Fail-open and SZA_HOOKS_OFF
    $bad = Invoke-Guard '{not json'
    Assert-Case 'fail open: malformed JSON' ($bad.code -eq 0 -and -not $bad.err) "code=$($bad.code) err=$($bad.err)"

    $env:SZA_STAGE_CONFIG = Join-Path $scratch 'missing-stage.json'
    $miss = Invoke-Guard (Claude-Call 'write_text' @{ host = 'BOXA'; path = 'C:/a'; text = 'x' })
    Assert-Case 'fail open: missing stage.json' ($miss.code -eq 0 -and -not $miss.err) "code=$($miss.code) err=$($miss.err)"
    $env:SZA_STAGE_CONFIG = $null

    $env:SZA_HOOKS_OFF = '1'
    $off = Invoke-Guard (Claude-Call 'write_text' @{ host = 'BOXOWNER'; path = 'C:/a'; text = 'x' })
    Assert-Case 'SZA_HOOKS_OFF=1 allows owner-hold' ($off.code -eq 0 -and -not $off.err) "code=$($off.code) err=$($off.err)"
    $env:SZA_HOOKS_OFF = $null

    # Start real child pwsh (Claude exit 2) and node agy-hook.cjs spy driver concurrently (~2 s total).
    $cpPsi = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    foreach ($a in '-NoProfile', '-File', $hook) { $cpPsi.ArgumentList.Add($a) }
    $cpPsi.RedirectStandardInput = $cpPsi.RedirectStandardOutput = $cpPsi.RedirectStandardError = $true
    $cpPsi.Environment['SZA_PORTFOLIO_ROOT'] = $pqRoot
    $cpPsi.Environment['SZA_AGENT_ID'] = 'self-session-00001111'
    foreach ($k in 'SZA_HOOKS_OFF', 'SZA_STAGE_CONFIG', 'SZA_DEVICE_HOLDER') { [void]$cpPsi.Environment.Remove($k) }
    $cp = [Diagnostics.Process]::Start($cpPsi)
    $cp.StandardInput.Write((Claude-Call 'write_text' @{ host = 'BOXA'; path = 'C:/a'; text = 'x' }))
    $cp.StandardInput.Close()
    $cpErrTask = $cp.StandardError.ReadToEndAsync()
    $cpOutTask = $cp.StandardOutput.ReadToEndAsync()

    # 5. agy-hook.cjs spawn spy: zero pwsh spawns on local/read-only/non-filedo; forwards deny on remote held mutation
    $spy = Join-Path $scratch 'spy.cjs'
    [IO.File]::WriteAllText($spy, @'
const cp = require('child_process');
const real = cp.spawnSync;
cp.spawnSync = (file, argv, opt) => { process.stderr.write('SPAWN ' + argv[argv.length - 1] + '\n'); return real(file, argv, opt); };
'@, [Text.UTF8Encoding]::new($false))

    $agyCases = @(
        @{ name = 'agy spy: list remote = 0 spawns'; json = (Agy-Call 'list' @{ host = 'BOXA'; path = 'C:/' }); want = 'allow'; spawns = 0 }
        @{ name = 'agy spy: local write_text = 0 spawns'; json = (Agy-Call 'write_text' @{ path = 'a.txt'; text = 'x' }); want = 'allow'; spawns = 0 }
        @{ name = 'agy spy: copy from-host only = 0 spawns'; json = (Agy-Call 'copy' @{ 'from-host' = 'BOXA'; sources = @('C:/a') }); want = 'allow'; spawns = 0 }
        @{ name = 'agy spy: android_packages list = 0 spawns'; json = (Agy-Call 'android_packages' @{ host = 'adb:SER1234' }); want = 'allow'; spawns = 0 }
        @{ name = 'agy spy: undo list = 0 spawns'; json = (Agy-Call 'undo' @{ host = 'BOXA' }); want = 'allow'; spawns = 0 }
        @{ name = 'agy spy: dry-run true = 0 spawns'; json = (Agy-Call 'delete' @{ host = 'BOXA'; paths = @('C:/x'); 'dry-run' = $true }); want = 'allow'; spawns = 0 }
        @{ name = 'agy spy: power status = 0 spawns'; json = (Agy-Call 'power' @{ action = 'status'; host = 'BOXA' }); want = 'allow'; spawns = 0 }
        @{ name = 'agy spy: local power cancel = 0 spawns'; json = (Agy-Call 'power' @{ action = 'cancel' }); want = 'allow'; spawns = 0 }
        @{ name = 'agy spy: local power restart = 1 spawn deny'; json = (Agy-Call 'power' @{ action = 'restart'; yes = $true }); want = 'deny'; spawns = 1; match = 'owner-word:' }
        @{ name = 'agy spy: remote power restart held = 1 spawn deny'; json = (Agy-Call 'power' @{ action = 'restart'; host = 'BOXA'; yes = $true }); want = 'deny'; spawns = 1 }
        @{ name = 'agy spy: non-filedo MCP = 0 spawns'; json = (Agy-Call 'write_text' @{ host = 'BOXA'; path = 'C:/a' } 'github'); want = 'allow'; spawns = 0 }
        @{ name = 'agy spy: remote write_text held = 1 spawn deny'; json = (Agy-Call 'write_text' @{ host = 'BOXA'; path = 'C:/a'; text = 'x' }); want = 'deny'; spawns = 1 }
    )
    # Run all spy cases inside one node driver (avoids that many pwsh parallel runspaces while still exercising real agy-hook.cjs).
    $driver = Join-Path $scratch 'driver.cjs'
    $casesPath = Join-Path $scratch 'agy-cases.json'
    [IO.File]::WriteAllText($casesPath, ($agyCases | ConvertTo-Json -Depth 6 -Compress), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($driver, @'
const fs = require('fs');
const cp = require('child_process');
const [, , spy, agyHook, casesPath] = process.argv;
const cases = JSON.parse(fs.readFileSync(casesPath, 'utf8'));
const run = c => new Promise(resolve => {
  const p = cp.spawn(process.execPath, ['-r', spy, agyHook, 'pretool']);
  const res = { stdout: '', stderr: '' };
  p.stdout.setEncoding('utf8').on('data', d => { res.stdout += d; });
  p.stderr.setEncoding('utf8').on('data', d => { res.stderr += d; });
  p.on('close', code => resolve({ ...res, status: code }));
  p.stdin.end(c.json);
});
Promise.all(cases.map(async c => {
  const res = await run(c);
  const spawns = (res.stderr || '').split(/\r?\n/).filter(l => l.startsWith('SPAWN ')).length;
  let v = null;
  try { v = JSON.parse((res.stdout || '').trim()); } catch {}
  const ok = res.status === 0 && v !== null && v.decision === c.want && spawns === c.spawns && (c.want !== 'deny' || new RegExp(c.match || 'device-lease\\.ps1').test(v.reason || ''));
  return { ok, name: c.name, detail: `exit=${res.status} spawns=${spawns} out=${(res.stdout || '').trim()}` };
})).then(out => process.stdout.write(JSON.stringify(out)));
'@, [Text.UTF8Encoding]::new($false))
    $psi = [Diagnostics.ProcessStartInfo]::new('node')
    foreach ($a in $driver, $spy, $agyHook, $casesPath) { $psi.ArgumentList.Add($a) }
    $psi.RedirectStandardOutput = $psi.RedirectStandardError = $true
    $psi.Environment['SZA_PORTFOLIO_ROOT'] = $pqRoot
    $psi.Environment['SZA_AGENT_ID'] = 'self-session-00001111'
    foreach ($k in 'SZA_HOOKS_OFF', 'SZA_STAGE_CONFIG', 'SZA_DEVICE_HOLDER') { [void]$psi.Environment.Remove($k) }
    $np = [Diagnostics.Process]::Start($psi)
    $drvOutTask = $np.StandardOutput.ReadToEndAsync()
    $drvErrTask = $np.StandardError.ReadToEndAsync()

    $cp.WaitForExit()
    $cpErr = $cpErrTask.Result.Trim()
    [void]$cpOutTask.Result
    Assert-Case 'real child pwsh: claude exit 2 stderr' ($cp.ExitCode -eq 2 -and $cpErr -match 'Alpha' -and $cpErr -match 'device-lease\.ps1') "code=$($cp.ExitCode) err=$cpErr"

    $np.WaitForExit()
    if ($np.ExitCode -ne 0) { throw "agy driver failed (exit $($np.ExitCode)): $($drvErrTask.Result)" }
    foreach ($ar in ($drvOutTask.Result | ConvertFrom-Json)) { Assert-Case $ar.name ([bool]$ar.ok) ([string]$ar.detail) }
}
finally {
    foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
if ($failed -gt 0) {
    Write-Error "filedo-mcp-lease-guard: $failed of $run case(s) failed" -ErrorAction Continue
    exit 1
}
Write-Host "filedo-mcp-lease-guard: OK ($run cases)"
exit 0
