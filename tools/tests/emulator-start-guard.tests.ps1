#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests of the Android emulator start refusal (hooks/guard-host-gui.ps1) and of the `boot` verb's flags.

.DESCRIPTION
    Runs the hooks in-process. No emulator and no program of a case is started.
      1. Refused: a direct emulator start in the shell forms, and through run_program.
      2. Allowed: the `boot` verb, information queries, commands that only name the emulator, an owner word.
      3. A scratch script under temp/ that starts an emulator.
      4. The Antigravity pattern names the start forms (hooks.json pre-filters: hooks/tests/smoke-prefilters.ps1).
      5. Get-AndroidEmulatorBootFlags and Start-AndroidEmulator pass the optional flags on.
    The slot rules of the lease tool: emulator-slot-cap.tests.ps1.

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
        $null = & (Join-Path $hooks $Script)
        $code = $global:LASTEXITCODE
    }
    finally { [Console]::SetIn($oldIn); [Console]::SetError($oldErr); [Console]::SetOut($oldOut) }
    return [pscustomobject]@{ code = $code; err = $stderr.ToString().Trim() }
}

function Invoke-ShellCase([string]$Command, [string]$Cwd = $repoRoot) {
    $call = @{ tool_name = 'PowerShell'; tool_input = @{ command = $Command }; cwd = $Cwd }
    return (Invoke-Guard 'guard-host-gui.ps1' ($call | ConvertTo-Json -Compress -Depth 5))
}

$saved = @{}
foreach ($n in @('SZA_HOOKS_OFF', 'SZA_ALLOW_HOST_GUI')) { $saved[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $null) }
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('emu-guard-' + [Guid]::NewGuid().ToString('N'))

try {
    $exe = 'C:\Android\Sdk\emulator\emulator.exe'
    $starts = @(
        'emulator -avd Pixel_9 -no-window -no-audio -memory 1536 -no-snapshot-save'
        'emulator.exe -avd Pixel_9 -read-only -no-snapshot'
        'emulator @Pixel_9'
        "& '$exe' -avd Pixel_9"
        "`"$exe`" -avd Pixel_9 &"
        '& "$env:ANDROID_HOME\emulator\emulator.exe" @emuArgs'
        "Start-Process -FilePath '$exe' -ArgumentList '-avd','Pixel_9' -WindowStyle Hidden"
        "`$p = Start-Process '$exe' -ArgumentList `$a -PassThru"
        '$emu = Join-Path $sdk ''emulator\emulator.exe''; & $emu -no-window @extra'
        '$emu = "$sdk\emulator\emulator.exe"; Start-Process $emu -ArgumentList $a'
        '& $emulatorBin -avd Pixel_9 -no-window'
        'nohup emulator -avd Pixel_9 > emu.log 2>&1 &'
        'cmd /c "emulator -avd Pixel_9"'
        'pwsh -NoProfile -Command "emulator -avd Pixel_9"'
        "filedo run --detach --json -- $exe -avd Pixel_9"
        'flutter emulators --launch Pixel_9'
        'android emulator start Pixel_9'
        'SZA_X=1 emulator -avd Pixel_9'
    )
    foreach ($command in $starts) {
        $r = Invoke-ShellCase $command
        Assert-Case "refuse: $command" ($r.code -eq 2 -and $r.err.Contains('devices/android-device boot -Avd')) "code=$($r.code) err=$($r.err)"
    }

    $env:SZA_ALLOW_HOST_GUI = '1'
    $r = Invoke-ShellCase 'emulator -avd Pixel_9'
    Assert-Case 'refuse: SZA_ALLOW_HOST_GUI does not open it' ($r.code -eq 2) "code=$($r.code)"
    $env:SZA_ALLOW_HOST_GUI = $null

    foreach ($command in @(
        'pwsh -NoProfile -File tools/harness.ps1 devices/android-device boot -Avd Pixel_9 -ReadOnly -NoAudio -MemoryMb 1536 -Json'
        '& $androidDevice boot -Avd Pixel_9 -Json'
        'emulator -list-avds'
        "& '$exe' -version"
        '$emu = "$sdk\emulator\emulator.exe"; & $emu -list-avds'
        'adb -s emulator-5554 shell getprop sys.boot_completed'
        'adb -s emulator-5554 emu kill'
        'Get-Process emulator, qemu-system-x86_64-headless'
        "Test-Path '$exe'"
        'rg -n "emulator -avd" skills'
        'firebase emulators:start'
        '& $tool @params'
        'emulator -avd Pixel_9 # owner-word: start it by hand'
    )) {
        $r = Invoke-ShellCase $command
        Assert-Case "allow: $command" ($r.code -eq 0) "code=$($r.code) err=$($r.err)"
    }

    $call = @{ tool_name = 'mcp__filedo__run_program'; cwd = $repoRoot; tool_input = @{ program = $exe; args = @('-avd', 'Pixel_9', '-read-only'); background = $true } }
    $r = Invoke-Guard 'guard-filedo-mcp-program.ps1' ($call | ConvertTo-Json -Compress -Depth 5)
    Assert-Case 'refuse: run_program emulator.exe' ($r.code -eq 2 -and $r.err.Contains('android-device boot')) "code=$($r.code) err=$($r.err)"

    $null = [IO.Directory]::CreateDirectory((Join-Path $scratch 'temp'))
    [IO.File]::WriteAllText((Join-Path $scratch 'temp/run-emu.ps1'), "`$emu = `"`$sdk\emulator\emulator.exe`"`nStart-Process `$emu -ArgumentList '-avd', 'Pixel_9'`n")
    [IO.File]::WriteAllText((Join-Path $scratch 'temp/run-boot.ps1'), "# emulator step`n& `$tool boot -Avd Pixel_9 -Json`n")
    $r = Invoke-ShellCase 'pwsh -NoProfile -File temp/run-emu.ps1' $scratch
    Assert-Case 'refuse: temp script starting an emulator' ($r.code -eq 2 -and $r.err.Contains('temp/run-emu.ps1')) "code=$($r.code) err=$($r.err)"
    $r = Invoke-ShellCase 'pwsh -NoProfile -File temp/run-boot.ps1' $scratch
    Assert-Case 'allow: temp script using the boot verb' ($r.code -eq 0) "code=$($r.code) err=$($r.err)"

    $agyText = [IO.File]::ReadAllText((Join-Path $hooks 'agy-hook.cjs'))
    $agy = if ($agyText -match 'const hostGuiPattern = /(?<p>.+)/i;') { $Matches['p'] } else { '(?!)' }
    foreach ($command in @('emulator -avd Pixel_9', 'Start-Process emulator.exe', 'emulator @Pixel_9', 'flutter emulators --launch x', 'android emulator start x')) {
        Assert-Case "agy pattern reaches: $command" ($command -match $agy) 'not matched'
    }

    . (Join-Path $repoRoot 'tools/harness/lib/function-check.ps1')
    . (Join-Path $repoRoot 'tools/harness/devices/_android-boot.ps1')
    $script:emuArgs = @()
    function Test-EmulatorStub { $script:emuArgs = @($args) }
    $flags = @(Get-AndroidEmulatorBootFlags -ReadOnly -NoAudio -NoSnapshot -NoSnapshotSave -MemoryMb 1536)
    $null = Start-AndroidEmulator -EmulatorPath 'Test-EmulatorStub' -Avd 'Pixel_9' -Port 5556 -Flags $flags
    $line = $script:emuArgs -join ' '
    Assert-Case 'boot: every optional flag reaches the emulator' ($line -ceq '-avd Pixel_9 -port 5556 -no-window -no-boot-anim -read-only -no-audio -no-snapshot -no-snapshot-save -memory 1536') $line
    $null = Start-AndroidEmulator -EmulatorPath 'Test-EmulatorStub' -Avd 'Pixel_9' -Port 5556 -Flags @(Get-AndroidEmulatorBootFlags)
    $line = $script:emuArgs -join ' '
    Assert-Case 'boot: no flag adds nothing' ($line -ceq '-avd Pixel_9 -port 5556 -no-window -no-boot-anim') $line
}
finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    if ([IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}

Write-Host "$($run - $failed)/$run passed"
if ($failed -gt 0) { exit 1 }
exit 0
