#requires -Version 7.0
<#
.SYNOPSIS
    Multi-stage pool cases for the Windows stage tool (tools/harness/devices/windows-stage.ps1).
.DESCRIPTION
    No network and no stage machine: SZA_STAGE_SSH and SZA_STAGE_SCP name stub scripts that map the stage folder to a
    scratch folder and answer per host alias. Portfolio root, user profile and project are scratch folders.
    Cases: 1 pool auto-claims a free stage and exits 3 when all are held; 2 session affinity keeps run, shot and
    release on the held stage; 3 explicit -Stage selects one stage and refuses an unknown name; 4 multi-stage check
    probes every stage and returns 0/1/2; 5 two -Holder labels of one session take separate stages, a third is refused
    (exit 3 naming a holder), release drops only the caller's stage and a bad label exits 2 before any stage call;
    6 an owner-held stage is skipped by every verb without a single stage call and keeps its hold file;
    7 unreachable first physical stage falls back to the next free stage and all unreachable exits 2 with no lease;
    8 first physical stage with viewer attached or no session falls back to next free stage on run;
    9 a byNameOnly stage is never picked by the pool, -Stage takes it with a warning and a held one is reused.
#>
[CmdletBinding()]
param([switch]$KeepScratch)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$tool = Join-Path $harness 'devices\windows-stage.ps1'
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('windows-stage-pool-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolio = Join-Path $scratch 'portfolio'
$profileDir = Join-Path $scratch 'home'
$project = Join-Path $scratch 'proj'
$fake = Join-Path $scratch 'stage'
$seen = Join-Path $scratch 'seen'
New-Item -ItemType Directory -Path $portfolio, $profileDir, $project, $fake, $seen | Out-Null
$utf8 = [Text.UTF8Encoding]::new($false)
$names = 'SZA_PORTFOLIO_ROOT', 'SZA_PROJECT_ROOT', 'SZA_AGENT_ID', 'USERPROFILE', 'SZA_STAGE_SSH', 'SZA_STAGE_SCP',
    'SZA_STAGE_CONFIG', 'SZA_STAGE_HYPERV', 'STAGE_STUB_FAKE', 'STAGE_STUB_SEEN', 'FILEDO_CLI_DISABLE', 'SZA_DEVICE_HOLDER'
$saved = @{}
foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }

$sshStub = @'
$fake = $env:STAGE_STUB_FAKE; $seen = $env:STAGE_STUB_SEEN
Add-Content -LiteralPath (Join-Path $seen 'calls.txt') -Value ($args -join ' ')
$hostAlias = ''
$remoteArgs = [Collections.Generic.List[string]]::new()
for ($i = 0; $i -lt $args.Count; $i++) {
    if ($args[$i] -eq '-o') { $i++; continue }
    if (-not $hostAlias) { $hostAlias = [string]$args[$i]; continue }
    $remoteArgs.Add([string]$args[$i])
}
$controlPath = Join-Path $seen "control-$hostAlias.json"
if (-not (Test-Path -LiteralPath $controlPath)) { $controlPath = Join-Path $seen 'control.json' }
$control = Get-Content -LiteralPath $controlPath -Raw | ConvertFrom-Json
if ($control.unreachable) { "ssh: connect to host ${hostAlias}: Connection timed out"; exit 255 }
$line = $remoteArgs -join ' '
function ConvertTo-Fake([string]$Path) { $Path.Replace('C:/SzaStage', $fake) }
if ($line -match 'New-Item .* -Path (\S+)') { $null = New-Item -ItemType Directory -Force -Path (ConvertTo-Fake $Matches[1]); exit 0 }
if ($line -match 'Remove-Item .* -LiteralPath (\S+)') { Remove-Item -LiteralPath (ConvertTo-Fake $Matches[1]) -Recurse -Force; exit 0 }
if ($line -match '-File (\S+)/check\.ps1') {
    $desktop = if ($control.viewer) { '"viewer":true,' } else { '' }
    'SZA-STAGE-RESULT {' + $desktop + '"computer":"' + $hostAlias.ToUpperInvariant() + '","session":' + $control.session + ',"width":' + $control.width + ',"height":1080,"dpi":' + $control.dpi + ',"boot":"' + $control.boot + '","pwsh":true,"freeGB":10}'
    exit 0
}
if ($line -match '-File (\S+)/driver\.ps1') {
    $job = ConvertTo-Fake $Matches[1]
    Copy-Item -Path (Join-Path $job '*') -Destination $seen -Force
    $out = Join-Path $job 'out'
    $null = New-Item -ItemType Directory -Force -Path (Join-Path $out 'pull/out')
    Set-Content -LiteralPath (Join-Path $out 'log.txt') -Value "stub log from $hostAlias"
    Set-Content -LiteralPath (Join-Path $out 'pull/out/result.txt') -Value "from $hostAlias"
    if (Test-Path -LiteralPath (Join-Path $job 'shot.ps1')) {
        Set-Content -LiteralPath (Join-Path $out 'pull/shot.png') -Value "png-$hostAlias"
    }
    [IO.Compression.ZipFile]::CreateFromDirectory($out, (Join-Path $job 'out.zip'))
    'SZA-STAGE-RESULT {"state":"done","exit":0,"missing":[]}'
    exit 0
}
exit 1
'@
$scpStub = @'
$fake = $env:STAGE_STUB_FAKE
$paths = [Collections.Generic.List[string]]::new()
for ($i = 0; $i -lt $args.Count; $i++) {
    if ($args[$i] -eq '-q') { continue }
    if ($args[$i] -eq '-o') { $i++; continue }
    $local = ([string]$args[$i]) -replace '^[^:]{2,}:C:/SzaStage', $fake
    $paths.Add($local)
}
$destination = $paths[$paths.Count - 1]
for ($i = 0; $i -lt $paths.Count - 1; $i++) { Copy-Item -LiteralPath $paths[$i] -Destination $destination -Force }
exit 0
'@

function Set-Control {
    $control = [ordered]@{ state = 'done'; exit = 0; missing = $false; unreachable = $false; width = 1920; session = 1; viewer = $false; dpi = 96; boot = 1 }
    [IO.File]::WriteAllText((Join-Path $seen 'control.json'), ($control | ConvertTo-Json -Compress), $utf8)
    foreach ($name in 'calls.txt', 'command.ps1', 'control-stub1.json', 'control-stub2.json') { Remove-Item -LiteralPath (Join-Path $seen $name) -ErrorAction SilentlyContinue }
}
function Set-HostControl([string]$HostAlias, [bool]$Unreachable = $false, [int]$Width = 1920, [int]$Session = 1, [bool]$Viewer = $false) {
    $control = [ordered]@{ state = 'done'; exit = 0; missing = $false; unreachable = $Unreachable; width = $Width; session = $Session; viewer = $Viewer; dpi = 96; boot = 1 }
    [IO.File]::WriteAllText((Join-Path $seen "control-$HostAlias.json"), ($control | ConvertTo-Json -Compress), $utf8)
}
function Invoke-Tool([hashtable]$Arguments, [string]$Verb) {
    $errors = [IO.StringWriter]::new()
    $original = [Console]::Error
    [Console]::SetError($errors)
    try { $lines = @(& $tool $Verb @Arguments 2>&1 | ForEach-Object { "$_" }) }
    finally { [Console]::SetError($original) }
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($lines -join "`n") + "`n" + $errors.ToString() }
}
function Get-CallCount { $file = Join-Path $seen 'calls.txt'; if (Test-Path -LiteralPath $file) { return @(Get-Content -LiteralPath $file).Count }; return 0 }

try {
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:USERPROFILE = $profileDir
    $env:SZA_PROJECT_ROOT = $project
    $env:SZA_AGENT_ID = 'sess-A'
    $env:STAGE_STUB_FAKE = $fake
    $env:STAGE_STUB_SEEN = $seen
    $env:SZA_STAGE_CONFIG = $null
    $env:SZA_STAGE_HYPERV = $null
    $env:SZA_DEVICE_HOLDER = $null
    $env:FILEDO_CLI_DISABLE = '1'
    $env:SZA_STAGE_SSH = Join-Path $scratch 'ssh-stub.ps1'
    $env:SZA_STAGE_SCP = Join-Path $scratch 'scp-stub.ps1'
    [IO.File]::WriteAllText($env:SZA_STAGE_SSH, $sshStub, $utf8)
    [IO.File]::WriteAllText($env:SZA_STAGE_SCP, $scpStub, $utf8)
    New-Item -ItemType Directory -Path (Join-Path $project 'scripts'), (Join-Path $project 'bin') | Out-Null
    Set-Content -LiteralPath (Join-Path $project 'scripts\shoot.ps1') -Value '1'
    Set-Content -LiteralPath (Join-Path $project 'bin\app.txt') -Value 'app'
    $job = @{ Base = $project; Push = 'scripts,bin\app.txt'; Command = '& .\scripts\shoot.ps1'; Pull = 'out\result.txt'; Out = (Join-Path $scratch 'pulled') }

    $poolConfig = '{"root":"C:/SzaStage","width":1920,"height":1080,"stages":[{"name":"stub1","ssh":"stub1","leaseKey":"node:stub1"},{"name":"stub2","ssh":"stub2","leaseKey":"node:stub2"}]}'
    $lease1 = Join-Path $portfolio 'devices\node_stub1.json'
    $lease2 = Join-Path $portfolio 'devices\node_stub2.json'
    [IO.File]::WriteAllText((Join-Path $portfolio 'stage.json'), $poolConfig, $utf8)
    . (Join-Path $harness 'devices\_device-lease.ps1')

    Run-Case '1. pool auto-claims a free stage and exits 3 when all are held' {
        Set-Control
        $env:SZA_AGENT_ID = 'sess-B'
        $null = Invoke-DeviceLease -Verb Claim -Id 'node:stub1' -Reason 'busy-1'
        $env:SZA_AGENT_ID = 'sess-A'
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 0 -and $r.Text -like '*[stub2]*') "auto-claim stub2: $($r.Code) $($r.Text)"
        $calls = Get-Content -LiteralPath (Join-Path $seen 'calls.txt')
        Assert-That (@($calls | Where-Object { $_ -match '\bstub2\b' }).Count -gt 0 -and @($calls | Where-Object { $_ -match '\bstub1\b' }).Count -eq 0) 'must call only stub2'
        Assert-That (-not (Test-Path -LiteralPath $lease2)) 'one-shot pool run must release stub2'
        Set-Control
        $env:SZA_AGENT_ID = 'sess-B'
        $null = Invoke-DeviceLease -Verb Claim -Id 'node:stub2' -Reason 'busy-2'
        $env:SZA_AGENT_ID = 'sess-A'
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 3 -and (Get-CallCount) -eq 0) "all held: $($r.Code) $($r.Text)"
        Remove-Item -LiteralPath $lease1, $lease2 -ErrorAction SilentlyContinue
    }
    Run-Case '2. session affinity keeps run, shot and release on the held stage' {
        Set-Control
        $env:SZA_AGENT_ID = 'sess-B'
        $null = Invoke-DeviceLease -Verb Claim -Id 'node:stub1' -Reason 'busy-1'
        $env:SZA_AGENT_ID = 'sess-A'
        $r = Invoke-Tool -Verb run -Arguments ($job + @{ Hold = $true })
        Assert-That ($r.Code -eq 0 -and (Test-Path -LiteralPath $lease2)) "hold stub2: $($r.Code) $($r.Text)"
        Remove-Item -LiteralPath $lease1 -ErrorAction SilentlyContinue
        Set-Control
        $r = Invoke-Tool -Verb run -Arguments ($job + @{ Hold = $true })
        $calls = Get-Content -LiteralPath (Join-Path $seen 'calls.txt')
        Assert-That ($r.Code -eq 0 -and $r.Text -like '*[stub2]*' -and @($calls | Where-Object { $_ -match '\bstub1\b' }).Count -eq 0) "affinity run: $($r.Code) $($r.Text)"
        Set-Control
        $r = Invoke-Tool -Verb shot -Arguments @{ Out = (Join-Path $scratch 'pool-shot.png') }
        $calls = Get-Content -LiteralPath (Join-Path $seen 'calls.txt')
        Assert-That ($r.Code -eq 0 -and $r.Text -like '*[stub2]*' -and @($calls | Where-Object { $_ -match '\bstub1\b' }).Count -eq 0) "affinity shot: $($r.Code) $($r.Text)"
        $r = Invoke-Tool -Verb release -Arguments @{}
        Assert-That ($r.Code -eq 0 -and -not (Test-Path -LiteralPath $lease2)) "affinity release: $($r.Code) $($r.Text)"
    }
    Run-Case '3. explicit -Stage selects one stage and refuses an unknown name' {
        Set-Control
        $r = Invoke-Tool -Verb run -Arguments ($job + @{ Stage = 'stub2' })
        $calls = Get-Content -LiteralPath (Join-Path $seen 'calls.txt')
        Assert-That ($r.Code -eq 0 -and $r.Text -like '*[stub2]*' -and @($calls | Where-Object { $_ -match '\bstub1\b' }).Count -eq 0) "explicit stub2: $($r.Code) $($r.Text)"
        Set-Control
        $r = Invoke-Tool -Verb run -Arguments ($job + @{ Stage = 'missing' })
        Assert-That ($r.Code -eq 2 -and $r.Text -like '*unknown stage*' -and (Get-CallCount) -eq 0) "unknown stage: $($r.Code) $($r.Text)"
    }
    Run-Case '4. multi-stage check probes every stage and returns 0/1/2' {
        Set-Control
        Set-HostControl -HostAlias 'stub1' -Unreachable $true
        Set-HostControl -HostAlias 'stub2' -Width 1920
        $r = Invoke-Tool -Verb check -Arguments @{}
        Assert-That ($r.Code -eq 0 -and $r.Text -like '*[stub1]*unreachable*' -and $r.Text -like '*[stub2]*ready*' -and $r.Text -like '*ready (1/2: stub2)*') "check 0: $($r.Code) $($r.Text)"
        Set-Control
        Set-HostControl -HostAlias 'stub1' -Unreachable $true
        Set-HostControl -HostAlias 'stub2' -Width 1024
        $r = Invoke-Tool -Verb check -Arguments @{}
        Assert-That ($r.Code -eq 1 -and $r.Text -like '*no stage is ready*') "check 1: $($r.Code) $($r.Text)"
        Set-Control
        Set-HostControl -HostAlias 'stub1' -Unreachable $true
        Set-HostControl -HostAlias 'stub2' -Unreachable $true
        $r = Invoke-Tool -Verb check -Arguments @{}
        Assert-That ($r.Code -eq 2 -and $r.Text -like '*no stage is reachable*') "check 2: $($r.Code) $($r.Text)"
    }
    Run-Case '5. two holders of one session take separate stages; release drops only the caller''s' {
        Set-Control
        $env:SZA_AGENT_ID = 'sess-A'
        $held = $job + @{ Hold = $true }
        $r = Invoke-Tool -Verb run -Arguments ($held + @{ Holder = 'agent-a' })
        Assert-That ($r.Code -eq 0 -and $r.Text -like '*[stub1]*') "agent-a takes stub1: $($r.Code) $($r.Text)"
        $r = Invoke-Tool -Verb run -Arguments ($held + @{ Holder = 'agent-b' })
        Assert-That ($r.Code -eq 0 -and $r.Text -like '*[stub2]*') "agent-b takes stub2: $($r.Code) $($r.Text)"
        Set-Control
        $r = Invoke-Tool -Verb run -Arguments ($held + @{ Holder = 'agent-c' })
        Assert-That ($r.Code -eq 3 -and $r.Text -like "*holder 'agent-a'*" -and (Get-CallCount) -eq 0) "third holder: $($r.Code) $($r.Text)"
        $r = Invoke-Tool -Verb release -Arguments @{ Holder = 'agent-b'; Stage = 'stub1' }
        Assert-That ($r.Code -eq 4 -and (Test-Path -LiteralPath $lease1)) "release of a sibling's stage: $($r.Code) $($r.Text)"
        $r = Invoke-Tool -Verb release -Arguments @{ Holder = 'agent-b' }
        Assert-That ($r.Code -eq 0 -and -not (Test-Path -LiteralPath $lease2) -and (Test-Path -LiteralPath $lease1)) "release of agent-b: $($r.Code) $($r.Text)"
        Set-Control
        $r = Invoke-Tool -Verb release -Arguments @{ Holder = 'a b' }
        Assert-That ($r.Code -eq 2 -and (Get-CallCount) -eq 0) "bad label: $($r.Code) $($r.Text)"
        $r = Invoke-Tool -Verb release -Arguments @{ Holder = 'agent-a' }
        Assert-That ($r.Code -eq 0 -and -not (Test-Path -LiteralPath $lease1)) "release of agent-a: $($r.Code) $($r.Text)"
    }
    Run-Case '6. an owner-held stage is never contacted, check and up included' {
        Set-Control
        $env:SZA_AGENT_ID = 'sess-A'
        $future = 4102444800000
        $hold = [ordered]@{ schema = 1; id = 'node:stub1'; sessionId = 'owner-hold'; holder = ''; project = 'owner'; host = 'x'; pid = 0; reason = 'OWNER HOLD test'; claimedAt = $future; lastSeenAt = $future; transcriptPath = '' }
        [IO.File]::WriteAllText($lease1, ($hold | ConvertTo-Json -Compress), $utf8)
        foreach ($verb in 'check', 'up', 'run') {
            Set-Control
            $arguments = if ($verb -eq 'run') { $job + @{ Stage = 'stub1' } } else { @{ Stage = 'stub1' } }
            $r = Invoke-Tool -Verb $verb -Arguments $arguments
            Assert-That ($r.Code -eq 3 -and $r.Text -like '*stub1] skipped*OWNER HOLD test*' -and (Get-CallCount) -eq 0) "held ${verb}: $($r.Code) $($r.Text)"
        }
        Set-Control
        $r = Invoke-Tool -Verb check -Arguments @{}
        $calls = Get-Content -LiteralPath (Join-Path $seen 'calls.txt')
        Assert-That ($r.Code -eq 0 -and $r.Text -like '*stub1] skipped*' -and @($calls | Where-Object { $_ -match '\bstub1\b' }).Count -eq 0) "pool check: $($r.Code) $($r.Text)"
        Assert-That (Test-Path -LiteralPath $lease1) 'the hold file must stay'
        Remove-Item -LiteralPath $lease1
    }
    Run-Case '7. unreachable first physical stage falls back to the next free stage; all unreachable exits 2 with no lease' {
        Set-Control
        Set-HostControl -HostAlias 'stub1' -Unreachable $true
        Set-HostControl -HostAlias 'stub2' -Unreachable $false
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 0 -and $r.Text.Contains('[stub1] unreachable, trying next stage') -and $r.Text.Contains('[stub2] command exit 0')) "fallback stub2: $($r.Code) $($r.Text)"
        Assert-That (-not (Test-Path -LiteralPath $lease1) -and -not (Test-Path -LiteralPath $lease2)) 'no lease may remain after fallback run'
        Set-Control
        Set-HostControl -HostAlias 'stub1' -Unreachable $true
        Set-HostControl -HostAlias 'stub2' -Unreachable $true
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 2 -and $r.Text.Contains('no free stage is usable')) "all unreachable: $($r.Code) $($r.Text)"
        Assert-That (-not (Test-Path -LiteralPath $lease1) -and -not (Test-Path -LiteralPath $lease2)) 'no lease may remain when all unreachable'
    }
    Run-Case '8. first physical stage with viewer attached or no session falls back to next free stage on run' {
        Set-Control
        Set-HostControl -HostAlias 'stub1' -Viewer $true
        Set-HostControl -HostAlias 'stub2'
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 0 -and $r.Text.Contains('[stub1] viewer attached, trying next stage') -and $r.Text.Contains('[stub2] command exit 0')) "viewer fallback: $($r.Code) $($r.Text)"
        Assert-That (-not (Test-Path -LiteralPath $lease1) -and -not (Test-Path -LiteralPath $lease2)) 'no lease may remain after viewer fallback'
        Set-Control
        Set-HostControl -HostAlias 'stub1' -Session 0
        Set-HostControl -HostAlias 'stub2'
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 0 -and $r.Text.Contains('[stub1] nobody signed in, trying next stage') -and $r.Text.Contains('[stub2] command exit 0')) "no-session fallback: $($r.Code) $($r.Text)"
        Assert-That (-not (Test-Path -LiteralPath $lease1) -and -not (Test-Path -LiteralPath $lease2)) 'no lease may remain after no-session fallback'
    }
    Run-Case '9. a byNameOnly stage is never picked by the pool; -Stage takes it with a warning and keeps it' {
        $flagged = $poolConfig.Replace('"leaseKey":"node:stub1"', '"leaseKey":"node:stub1","byNameOnly":true,"note":"signed-in browser"')
        [IO.File]::WriteAllText((Join-Path $portfolio 'stage.json'), $flagged, $utf8)
        Set-Control
        $env:SZA_AGENT_ID = 'sess-B'
        $null = Invoke-DeviceLease -Verb Claim -Id 'node:stub2' -Reason 'busy-2'
        $env:SZA_AGENT_ID = 'sess-A'
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 3 -and $r.Text.Contains('[stub1] skipped: taken by name only') -and (Get-CallCount) -eq 0) "pool must not take stub1: $($r.Code) $($r.Text)"
        Assert-That (-not (Test-Path -LiteralPath $lease1)) 'no lease on the flagged stage'
        Remove-Item -LiteralPath $lease2
        Set-Control
        $r = Invoke-Tool -Verb run -Arguments ($job + @{ Stage = 'stub1'; Hold = $true })
        Assert-That ($r.Code -eq 0 -and $r.Text.Contains('[stub1] WARNING') -and $r.Text.Contains('signed-in browser')) "explicit stub1: $($r.Code) $($r.Text)"
        Set-Control
        $r = Invoke-Tool -Verb run -Arguments ($job + @{ Hold = $true })
        Assert-That ($r.Code -eq 0 -and $r.Text.Contains('[stub1] command exit 0') -and $r.Text.Contains('[stub1] WARNING')) "held stub1 is reused: $($r.Code) $($r.Text)"
        $r = Invoke-Tool -Verb release -Arguments @{}
        Assert-That ($r.Code -eq 0 -and -not (Test-Path -LiteralPath $lease1)) "release of stub1: $($r.Code) $($r.Text)"
        [IO.File]::WriteAllText((Join-Path $portfolio 'stage.json'), $poolConfig, $utf8)
    }
}
finally {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if ($KeepScratch) { Write-Host "scratch kept: $scratch" }
    else { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Host ("windows-stage-pool tests: {0} run, {1} passed, {2} failed ({3:n1} s)" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
