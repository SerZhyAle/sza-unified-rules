#requires -Version 7.0
<#
.SYNOPSIS
    Cases for the Windows stage tool (canon TESTING_AND_QA section 4, skill windows-stage):
    tools/harness/devices/windows-stage.ps1.
.DESCRIPTION
    No network and no stage machine: SZA_STAGE_SSH and SZA_STAGE_SCP name stub scripts that map the stage folder to a
    scratch folder and answer as the stage driver would. Portfolio root, user profile and project are scratch folders.
    Cases: 1 no config is exit 2 and nothing is called; 2 run pushes the layout under -Base, writes the command, pulls
    the outputs under -Out, keeps the log and releases the lease it took; 3 a failed command and a missing -Pull item are
    exit 1; 4 a lease held by another session is exit 3 with no call to the stage; 5 -Hold keeps the lease and release
    gives it back; 6 an unreachable stage is exit 2 and leaves no lease; 7 nobody signed in and the time limit are
    exit 2; 8 check is ready at the configured screen and not ready at another; 9 a -Pull outside the work folder is
    refused; 10 setup -Scale reboots only when the applied scale differs, check is not ready at a left-over scale and
    setup puts it back; 11 with `vm` in the config a stage that is off is started and a guest at the sign-in screen is
    rebooted (SZA_STAGE_HYPERV stubs Hyper-V); 12 an attached viewer is not ready and stops setup, run and shot; 13 a
    locked or disconnected session is named, stops run and shot and is rebooted by up; 14 a healthy shot reports the
    desktop size and DPI.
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
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('windows-stage-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolio = Join-Path $scratch 'portfolio'
$profileDir = Join-Path $scratch 'home'
$project = Join-Path $scratch 'proj'
$fake = Join-Path $scratch 'stage'
$seen = Join-Path $scratch 'seen'
New-Item -ItemType Directory -Path $portfolio, $profileDir, $project, $fake, $seen | Out-Null
$utf8 = [Text.UTF8Encoding]::new($false)
$names = 'SZA_PORTFOLIO_ROOT', 'SZA_PROJECT_ROOT', 'SZA_AGENT_ID', 'USERPROFILE', 'SZA_STAGE_SSH', 'SZA_STAGE_SCP',
    'SZA_STAGE_CONFIG', 'SZA_STAGE_HYPERV', 'STAGE_STUB_FAKE', 'STAGE_STUB_SEEN', 'FILEDO_CLI_DISABLE'
$saved = @{}
foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }

# The stub of ssh: the last words are the remote command; the control file says how the stage behaves.
$sshStub = @'
$fake = $env:STAGE_STUB_FAKE; $seen = $env:STAGE_STUB_SEEN
Add-Content -LiteralPath (Join-Path $seen 'calls.txt') -Value ($args -join ' ')
$control = Get-Content -LiteralPath (Join-Path $seen 'control.json') -Raw | ConvertFrom-Json
if ($control.unreachable -and -not (Test-Path -LiteralPath (Join-Path $seen 'started'))) { 'ssh: connect to host stub: Connection timed out'; exit 255 }
$line = $args -join ' '
# A reboot applies the DPI the setup job asked for and signs the user in.
if ($line -match 'shutdown /r') {
    $command = Join-Path $seen 'command.ps1'
    if ((Test-Path -LiteralPath $command) -and (Get-Content -LiteralPath $command -Raw) -match '-Dpi (\d+)') { $control.dpi = [int]$Matches[1] }
    $control.boot++; $control.session = 1; $control.sessionState = ''
    Set-Content -LiteralPath (Join-Path $seen 'control.json') -Value ($control | ConvertTo-Json -Compress)
    exit 0
}
function ConvertTo-Fake([string]$Path) { $Path.Replace('C:/SzaStage', $fake) }
if ($line -match 'New-Item .* -Path (\S+)') { $null = New-Item -ItemType Directory -Force -Path (ConvertTo-Fake $Matches[1]); exit 0 }
if ($line -match 'Remove-Item .* -LiteralPath (\S+)') { Remove-Item -LiteralPath (ConvertTo-Fake $Matches[1]) -Recurse -Force; exit 0 }
if ($line -match '-File (\S+)/check\.ps1') {
    $desktop = if ($control.sessionState) { '"sessionState":"' + $control.sessionState + '",' } else { '' }
    if ($control.viewer) { $desktop += '"viewer":true,' }
    'SZA-STAGE-RESULT {' + $desktop + '"computer":"STUB","session":' + $control.session + ',"width":' + $control.width + ',"height":1080,"dpi":' + $control.dpi + ',"boot":"' + $control.boot + '","pwsh":true,"freeGB":10}'
    exit 0
}
if ($line -match '-File (\S+)/driver\.ps1') {
    $job = ConvertTo-Fake $Matches[1]
    Copy-Item -Path (Join-Path $job '*') -Destination $seen -Force
    $refusal = if ($control.sessionState) { "session-$($control.sessionState)" } elseif ($control.viewer) { 'viewer-attached' }
    if ($refusal) { 'SZA-STAGE-RESULT {"state":"' + $refusal + '","width":2390,"height":1344,"dpi":168}'; exit 0 }
    if ($control.state -in @('no-session', 'no-pwsh')) { 'SZA-STAGE-RESULT {"state":"' + $control.state + '"}'; exit 0 }
    $out = Join-Path $job 'out'
    $null = New-Item -ItemType Directory -Force -Path (Join-Path $out 'pull/out')
    Set-Content -LiteralPath (Join-Path $out 'log.txt') -Value 'stub log line'
    if (Test-Path -LiteralPath (Join-Path $job 'shot.ps1')) {
        Set-Content -LiteralPath (Join-Path $out 'pull/shot.png') -Value 'png'
        Add-Content -LiteralPath (Join-Path $out 'log.txt') -Value 'shot: 1920x1080 at 100% (dpi 96)'
    }
    if (-not $control.missing) { Set-Content -LiteralPath (Join-Path $out 'pull/out/result.txt') -Value 'from the stage' }
    [IO.Compression.ZipFile]::CreateFromDirectory($out, (Join-Path $job 'out.zip'))
    $missing = if ($control.missing) { '["out/result.txt"]' } else { '[]' }
    'SZA-STAGE-RESULT {"state":"' + $control.state + '","exit":' + $control.exit + ',"missing":' + $missing + '}'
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

function Set-Control([string]$State = 'done', [int]$Exit = 0, [bool]$Missing = $false, [bool]$Unreachable = $false, [int]$Width = 1920, [int]$Session = 1, [string]$SessionState = '', [bool]$Viewer = $false) {
    $control = [ordered]@{ state = $State; exit = $Exit; missing = $Missing; unreachable = $Unreachable; width = $Width; session = $Session; sessionState = $SessionState; viewer = $Viewer; dpi = 96; boot = 1 }
    [IO.File]::WriteAllText((Join-Path $seen 'control.json'), ($control | ConvertTo-Json -Compress), $utf8)
    foreach ($name in 'calls.txt', 'command.ps1', 'vm.txt', 'started') { Remove-Item -LiteralPath (Join-Path $seen $name) -ErrorAction SilentlyContinue }
}
function Get-RebootCount { return @(Get-Content -LiteralPath (Join-Path $seen 'calls.txt') | Where-Object { $_ -match 'shutdown /r' }).Count }
# Runs the tool in this process; its refusals go to Console.Error, captured so a green run stays quiet.
function Invoke-Tool([hashtable]$Arguments, [string]$Verb) {
    $errors = [IO.StringWriter]::new()
    $original = [Console]::Error
    [Console]::SetError($errors)
    try { $lines = @(& $tool $Verb @Arguments 2>&1 | ForEach-Object { "$_" }) }
    finally { [Console]::SetError($original) }
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($lines -join "`n") + "`n" + $errors.ToString() }
}
function Get-CallCount { $file = Join-Path $seen 'calls.txt'; if (Test-Path -LiteralPath $file) { return @(Get-Content -LiteralPath $file).Count }; return 0 }
$leaseFile = Join-Path $portfolio 'devices\node_stub.json'

try {
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:USERPROFILE = $profileDir
    $env:SZA_PROJECT_ROOT = $project
    $env:SZA_AGENT_ID = 'sess-A'
    $env:STAGE_STUB_FAKE = $fake
    $env:STAGE_STUB_SEEN = $seen
    $env:SZA_STAGE_CONFIG = $null
    # Local copies use the native fallback, which keeps the suite fast; case 2 goes through FileDO.
    $env:FILEDO_CLI_DISABLE = '1'
    $env:SZA_STAGE_SSH = Join-Path $scratch 'ssh-stub.ps1'
    $env:SZA_STAGE_SCP = Join-Path $scratch 'scp-stub.ps1'
    [IO.File]::WriteAllText($env:SZA_STAGE_SSH, $sshStub, $utf8)
    [IO.File]::WriteAllText($env:SZA_STAGE_SCP, $scpStub, $utf8)
    New-Item -ItemType Directory -Path (Join-Path $project 'scripts'), (Join-Path $project 'bin') | Out-Null
    Set-Content -LiteralPath (Join-Path $project 'scripts\shoot.ps1') -Value '1'
    Set-Content -LiteralPath (Join-Path $project 'bin\app.txt') -Value 'app'
    $job = @{ Base = $project; Push = 'scripts,bin\app.txt'; Command = '& .\scripts\shoot.ps1'; Pull = 'out\result.txt'; Out = (Join-Path $scratch 'pulled') }

    Run-Case '1. no config is exit 2 and nothing is called' {
        Set-Control
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 2 -and $r.Text -like '*stage.json*') "no config: $($r.Code) $($r.Text)"
        Assert-That ((Get-CallCount) -eq 0) 'the stage must not be called'
    }
    [IO.File]::WriteAllText((Join-Path $portfolio 'stage.json'), '{"ssh":"stub","leaseKey":"node:stub","root":"C:/SzaStage","width":1920,"height":1080}', $utf8)

    Run-Case '2. run pushes the layout, writes the command, pulls the outputs and releases the lease it took' {
        Set-Control
        $env:FILEDO_CLI_DISABLE = $saved['FILEDO_CLI_DISABLE']
        try { $r = Invoke-Tool -Verb run -Arguments $job }
        finally { $env:FILEDO_CLI_DISABLE = '1' }
        Assert-That ($r.Code -eq 0) "run: $($r.Code) $($r.Text)"
        $zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $seen 'push.zip'))
        try { $entries = @($zip.Entries | ForEach-Object FullName | Sort-Object) } finally { $zip.Dispose() }
        Assert-That (($entries -join ',') -ceq 'bin/app.txt,scripts/shoot.ps1') "push layout: $($entries -join ',')"
        $command = Get-Content -LiteralPath (Join-Path $seen 'command.ps1') -Raw
        Assert-That ($command.Contains('& .\scripts\shoot.ps1')) 'the command must be written for the stage'
        $spec = Get-Content -LiteralPath (Join-Path $seen 'job.json') -Raw | ConvertFrom-Json
        Assert-That ($spec.push -and @($spec.clear).Count -eq 2 -and @($spec.pull)[0] -ceq 'out\result.txt') 'the job names what to clear and pull'
        Assert-That ((Get-Content -LiteralPath (Join-Path $scratch 'pulled\out\result.txt')) -ceq 'from the stage') 'the output lands under -Out with its path'
        Assert-That (@(Get-ChildItem -LiteralPath (Join-Path $project 'temp\stage') -Recurse -Filter log.txt).Count -eq 1) 'the log is kept under the base temp'
        Assert-That (-not (Test-Path -LiteralPath $leaseFile)) 'a one-shot run leaves no lease'
        Assert-That (@(Get-ChildItem -LiteralPath (Join-Path $fake 'jobs')).Count -eq 0) 'the job folder is removed'
    }
    Run-Case '3. a failed command and a missing -Pull item are exit 1' {
        Set-Control -Exit 3
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 1 -and $r.Text -like '*command exit 3*') "failed command: $($r.Code) $($r.Text)"
        Set-Control -Missing $true
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 1 -and $r.Text -like '*not produced on the stage*') "missing output: $($r.Code) $($r.Text)"
    }
    Run-Case '4. a lease held by another session is exit 3 with no call to the stage' {
        Set-Control
        $env:SZA_AGENT_ID = 'sess-B'
        . (Join-Path $harness 'devices\_device-lease.ps1')
        $null = Invoke-DeviceLease -Verb Claim -Id 'node:stub' -Reason 'sibling'
        $env:SZA_AGENT_ID = 'sess-A'
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 3 -and $r.Text -like '*sibling*') "held: $($r.Code) $($r.Text)"
        Assert-That ((Get-CallCount) -eq 0) 'a held stage must not be touched'
        Remove-Item -LiteralPath $leaseFile
    }
    Run-Case '5. -Hold keeps the lease and release gives it back' {
        Set-Control
        $r = Invoke-Tool -Verb run -Arguments ($job + @{ Hold = $true })
        Assert-That ($r.Code -eq 0 -and (Test-Path -LiteralPath $leaseFile)) "hold: $($r.Code) $($r.Text)"
        $r = Invoke-Tool -Verb release -Arguments @{}
        Assert-That ($r.Code -eq 0 -and -not (Test-Path -LiteralPath $leaseFile)) "release: $($r.Code) $($r.Text)"
    }
    Run-Case '6. an unreachable stage is exit 2 and leaves no lease' {
        Set-Control -Unreachable $true
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 2 -and $r.Text -like '*unreachable*') "unreachable: $($r.Code) $($r.Text)"
        Assert-That (-not (Test-Path -LiteralPath $leaseFile)) 'no lease may stay behind a failure'
    }
    Run-Case '7. nobody signed in and the time limit are exit 2' {
        Set-Control -State 'no-session'
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 2 -and $r.Text -like '*signed in*') "no session: $($r.Code) $($r.Text)"
        Set-Control -State 'timeout'
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 2 -and $r.Text -like '*time limit*') "timeout: $($r.Code) $($r.Text)"
    }
    Run-Case '8. check is ready at the configured screen and not ready at another' {
        Set-Control
        $r = Invoke-Tool -Verb check -Arguments @{}
        Assert-That ($r.Code -eq 0 -and $r.Text -like '*ready*') "check: $($r.Code) $($r.Text)"
        Set-Control -Width 1024
        $r = Invoke-Tool -Verb check -Arguments @{}
        Assert-That ($r.Code -eq 1 -and $r.Text -like '*1024x1080*') "check at another screen: $($r.Code) $($r.Text)"
        Assert-That (-not (Test-Path -LiteralPath $leaseFile)) 'check takes no lease'
    }
    Run-Case '9. a -Pull outside the work folder is refused' {
        Set-Control
        $r = Invoke-Tool -Verb run -Arguments @{ Base = $project; Command = '1'; Pull = '..\secret' }
        Assert-That ($r.Code -eq 2 -and (Get-CallCount) -eq 0) "outside pull: $($r.Code) $($r.Text)"
    }
    Run-Case '10. setup -Scale reboots only on a change, check flags a left-over scale, setup puts it back' {
        Set-Control
        $r = Invoke-Tool -Verb setup -Arguments @{ Scale = 150 }
        Assert-That ($r.Code -eq 0 -and $r.Text -like '*scale 150%*' -and (Get-RebootCount) -eq 1) "scale up: $($r.Code) $($r.Text)"
        $r = Invoke-Tool -Verb setup -Arguments @{ Scale = 150 }
        Assert-That ($r.Code -eq 0 -and (Get-RebootCount) -eq 1) "same scale must not reboot: $($r.Code) $($r.Text)"
        $r = Invoke-Tool -Verb check -Arguments @{}
        Assert-That ($r.Code -eq 1 -and $r.Text -like '*scale is 150%*') "left-over scale: $($r.Code) $($r.Text)"
        $r = Invoke-Tool -Verb setup -Arguments @{}
        Assert-That ($r.Code -eq 0 -and $r.Text -like '*scale 100%*' -and (Get-RebootCount) -eq 2) "scale back: $($r.Code) $($r.Text)"
        Assert-That (-not (Test-Path -LiteralPath $leaseFile)) 'a one-shot setup leaves no lease'
    }
    Run-Case '11. a configured VM is started when the stage is off, a sign-in screen is rebooted' {
        $env:SZA_STAGE_HYPERV = Join-Path $scratch 'hyperv-stub.ps1'
        [IO.File]::WriteAllText($env:SZA_STAGE_HYPERV, "Add-Content -LiteralPath (Join-Path `$env:STAGE_STUB_SEEN 'vm.txt') -Value (`$args -join ' ')`nSet-Content -LiteralPath (Join-Path `$env:STAGE_STUB_SEEN 'started') -Value 1", $utf8)
        [IO.File]::WriteAllText((Join-Path $portfolio 'stage.json'), '{"ssh":"stub","leaseKey":"node:stub","root":"C:/SzaStage","width":1920,"height":1080,"vm":"STUBVM"}', $utf8)
        Set-Control -Unreachable $true
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 0) "run against a stage that is off: $($r.Code) $($r.Text)"
        Assert-That ((@(Get-Content -LiteralPath (Join-Path $seen 'vm.txt')) -join ',') -ceq 'STUBVM start,STUBVM save') 'the machine is started once and saved when the run ends'
        Set-Control -Session 0
        $r = Invoke-Tool -Verb up -Arguments @{}
        Assert-That ($r.Code -eq 0 -and $r.Text -like '*session 1*' -and (Get-RebootCount) -eq 1) "sign-in screen: $($r.Code) $($r.Text)"
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $seen 'vm.txt'))) 'a running machine is not powered, and up leaves it awake'
    }
    Run-Case '12. an attached viewer is not ready and stops setup, run and shot' {
        Set-Control -Viewer $true
        $r = Invoke-Tool -Verb check -Arguments @{}
        Assert-That ($r.Code -eq 1 -and $r.Text -like '*viewer attached*' -and $r.Text -like '*1920x1080 at 100%*') "check: $($r.Code) $($r.Text)"
        $picture = Join-Path $scratch 'refused.png'
        foreach ($case in @(@{ Verb = 'setup'; Arguments = @{ Scale = 150 } }, @{ Verb = 'run'; Arguments = $job }, @{ Verb = 'shot'; Arguments = @{ Out = $picture } })) {
            $r = Invoke-Tool -Verb $case.Verb -Arguments $case.Arguments
            Assert-That ($r.Code -eq 2 -and $r.Text -like '*viewer is attached*' -and $r.Text -like '*2390x1344 at 175%, dpi 168*') "$($case.Verb): $($r.Code) $($r.Text)"
        }
        Assert-That (-not (Test-Path -LiteralPath $picture) -and (Get-RebootCount) -eq 0) 'no picture and no reboot'
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $seen 'vm.txt'))) 'a watched desktop is not put to sleep'
    }
    Run-Case '13. a locked or disconnected session is named, stops run and shot, and up reboots it' {
        foreach ($state in 'locked', 'disconnected') {
            Set-Control -SessionState $state
            $r = Invoke-Tool -Verb check -Arguments @{}
            Assert-That ($r.Code -eq 1 -and $r.Text -like "*session is $state*") "check: $($r.Code) $($r.Text)"
            foreach ($verb in 'run', 'shot') {
                $r = Invoke-Tool -Verb $verb -Arguments $(if ($verb -eq 'run') { $job } else { @{} })
                Assert-That ($r.Code -eq 2 -and $r.Text -like "*session is $state*") "${verb}: $($r.Code) $($r.Text)"
            }
            $r = Invoke-Tool -Verb up -Arguments @{}
            Assert-That ($r.Code -eq 0 -and (Get-RebootCount) -eq 1) "up: $($r.Code) $($r.Text)"
        }
    }
    Run-Case '14. a healthy shot reports the desktop size and DPI' {
        Set-Control
        $picture = Join-Path $scratch 'healthy.png'
        $r = Invoke-Tool -Verb shot -Arguments @{ Out = $picture }
        Assert-That ($r.Code -eq 0 -and (Test-Path -LiteralPath $picture) -and $r.Text -like '*1920x1080 at 100% (dpi 96)*') "shot: $($r.Code) $($r.Text)"
    }
    Run-Case '15. a held stage stays awake until release, -KeepRunning skips the sleep, a failed save still frees the lease' {
        $vmLog = Join-Path $seen 'vm.txt'
        Set-Control
        $r = Invoke-Tool -Verb run -Arguments ($job + @{ Hold = $true })
        Assert-That ($r.Code -eq 0 -and -not (Test-Path -LiteralPath $vmLog)) "a held stage must stay awake: $($r.Text)"
        $r = Invoke-Tool -Verb release -Arguments @{}
        Assert-That ($r.Code -eq 0 -and (Get-Content -LiteralPath $vmLog) -ceq 'STUBVM save' -and -not (Test-Path -LiteralPath $leaseFile)) "release: $($r.Code) $($r.Text)"
        Set-Control
        $r = Invoke-Tool -Verb release -Arguments @{}
        Assert-That (-not (Test-Path -LiteralPath $vmLog)) 'a release of nothing touches no machine'
        $r = Invoke-Tool -Verb run -Arguments ($job + @{ KeepRunning = $true })
        Assert-That ($r.Code -eq 0 -and -not (Test-Path -LiteralPath $vmLog) -and -not (Test-Path -LiteralPath $leaseFile)) "-KeepRunning: $($r.Code) $($r.Text)"
        [IO.File]::WriteAllText($env:SZA_STAGE_HYPERV, "'save refused'", $utf8)
        $r = Invoke-Tool -Verb run -Arguments $job
        Assert-That ($r.Code -eq 0 -and $r.Text -like '*left running: save refused*' -and -not (Test-Path -LiteralPath $leaseFile)) "failed save: $($r.Code) $($r.Text)"
    }
}
finally {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if ($KeepScratch) { Write-Host "scratch kept: $scratch" }
    else { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Host ("windows-stage tests: {0} run, {1} passed, {2} failed ({3:n1} s)" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
