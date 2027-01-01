#requires -Version 7.0
<#
.SYNOPSIS
    Fast in-process tests for hooks/guard-host-gui.ps1 (CANONR-0666).

.DESCRIPTION
    Exercises hooks/guard-host-gui.ps1 in-process (no child pwsh spawn per case) across Claude Code,
    Muse Code (via muse-tool-call.ps1), and Antigravity payloads:
      1. Refuses direct --selftest / --self-test / -SelfTest / /selftest invocations (including -WindowStyle Hidden).
      2. Refuses inline WPF/WinForms assembly loads, window/dialog show calls, and SelfTest* invocations.
      3. Refuses scratch .ps1 scripts under temp/ that load WPF/WinForms or invoke SelfTest* (including the
         observed FILEDO-0776 run-selftests.ps1 and generic temp/verify.ps1 shapes), while allowing harmless
         non-GUI temp scripts and checked-in tools/tests/ suites.
      4. Allows windows-stage.ps1 delegations (including single-assigned plain-literal variable paths via
         pwsh -File or & / . call), read-only/search/VCS commands, normal build.ps1 without -SelfTest,
         heredoc mentions, console python self-tests, malformed/empty JSON (fail-open), and explicit
         SZA_ALLOW_HOST_GUI=1 / SZA_HOOKS_OFF=1.
      5. Refuses unreadable, reassigned, computed, non-stage, or unset script variables with a literal-path hint.
      6. Refuses a change of this PC's power state without `# owner-word: ..` (CANONR-1430); another computer,
         status, cancel, wake, and a mention of the command pass.
      7. Refuses raw `adb shell` commands that raise volume, toggle mute, or mutate ring/alarm streams without
         `# owner-word: ..` (CANONR-1491); `--get`, `--stream 3 --set 0`, `--adj lower`, `keyevent 25`,
         `settings get`, `settings put system volume_music* 0`, `dumpsys`, mentions, and here-strings pass.

      8. Refuses any script that shows a window, captures the screen or injects input - a project's checked-in one,
         behind long-run.ps1, or through a dot-sourced library - and a test run that selects window tests; a script
         path that is only an argument, a headless build script, a stage or remote call, a script that delegates to
         the stage, and `# owner-word: ..` pass. The bash pre-filter gives the same verdicts.

    Exit codes: 0 all passed; 1 assertion failed.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$hook = Join-Path $repo 'hooks\guard-host-gui.ps1'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

function Invoke-Guard([string]$InputText) {
    Set-StrictMode -Off
    $oldIn = [Console]::In; $oldOut = [Console]::Out; $oldErr = [Console]::Error
    $stdout = [IO.StringWriter]::new(); $stderr = [IO.StringWriter]::new()
    try {
        [Console]::SetIn([IO.StringReader]::new($InputText))
        [Console]::SetOut($stdout)
        [Console]::SetError($stderr)
        $global:LASTEXITCODE = 0
        $piped = @(& $hook) -join "`n"
        $code = $global:LASTEXITCODE
    }
    finally { [Console]::SetIn($oldIn); [Console]::SetOut($oldOut); [Console]::SetError($oldErr) }
    return [pscustomobject]@{ code = $code; out = ($piped + $stdout.ToString()).Trim(); err = $stderr.ToString().Trim() }
}

function Bash-Payload([string]$Command, [string]$Cwd = '') {
    $p = @{ tool_name = 'Bash'; tool_input = @{ command = $Command } }
    if ($Cwd) { $p['cwd'] = $Cwd }
    return ($p | ConvertTo-Json -Depth 5 -Compress)
}

function Agy-Payload([string]$Command, [string]$Cwd = '') {
    $p = @{ toolCall = @{ args = @{ CommandLine = $Command } } }
    if ($Cwd) { $p['cwd'] = $Cwd }
    return ($p | ConvertTo-Json -Depth 5 -Compress)
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('guard-host-gui-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$tempDir = Join-Path $scratch 'temp\FILEDO-0776'
$project = ''
New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

$saved = @{}
foreach ($name in 'SZA_HOOKS_OFF', 'SZA_ALLOW_HOST_GUI') {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $null)
}

try {
    # Scratch scripts for temp/ inspection cases
    $guiTemp = Join-Path $tempDir 'verify.ps1'
    [IO.File]::WriteAllText($guiTemp, "Add-Type -AssemblyName PresentationFramework`n[SelfTestSettings]::Run()`n")

    $winFormsTemp = Join-Path $tempDir 'check-forms.ps1'
    [IO.File]::WriteAllText($winFormsTemp, "Add-Type -AssemblyName System.Windows.Forms`n`$f = New-Object System.Windows.Forms.Form`n")

    $cleanTemp = Join-Path $tempDir 'harmless.ps1'
    [IO.File]::WriteAllText($cleanTemp, "# comment mentioning PresentationFramework and SelfTest`nWrite-Host 'ok'`n")

    Run-Case '1 direct --selftest and -SelfTest flags are refused' {
        foreach ($cmd in @(
            '.\bin\Release\FileDo.exe --selftest',
            '.\FileDo.exe --selftest-settings',
            'pwsh -NoProfile -File build.ps1 -SelfTest',
            'Start-Process .\FileDo.exe -ArgumentList "--selftest" -WindowStyle Hidden -Wait',
            'dotnet run -- --self-test'
        )) {
            $r = Invoke-Guard (Bash-Payload $cmd $scratch)
            Assert-That ($r.code -eq 2) "'$cmd' expected exit 2, got $($r.code)"
            Assert-That ($r.err.Contains('guard-host-gui')) "'$cmd' stderr: $($r.err)"
        }
    }

    Run-Case '2 inline WPF/WinForms/SelfTest* calls are refused' {
        foreach ($cmd in @(
            'pwsh -NoProfile -Command "Add-Type -AssemblyName PresentationFramework; [SelfTestSettings]::Run()"',
            'pwsh -NoProfile -Command "[System.Reflection.Assembly]::LoadWithPartialName(''System.Windows.Forms'')"',
            'pwsh -NoProfile -Command "$f = New-Object System.Windows.Forms.Form; $f.ShowDialog()"',
            'pwsh -NoProfile -Command "[System.Windows.Forms.Application]::Run($f)"',
            'pwsh -NoProfile -Command "[SelfTestSettings]::Run()"'
        )) {
            $r = Invoke-Guard (Bash-Payload $cmd $scratch)
            Assert-That ($r.code -eq 2) "'$cmd' expected exit 2, got $($r.code)"
            Assert-That ($r.err.Contains('windows-stage.ps1')) "'$cmd' stderr: $($r.err)"
        }
    }

    Run-Case '3 temp/ GUI scripts and *selftest*.ps1 are refused; clean temp script is allowed' {
        $r1 = Invoke-Guard (Bash-Payload 'pwsh -NoProfile -File temp/FILEDO-0776/run-selftests.ps1' $scratch)
        Assert-That ($r1.code -eq 2) "run-selftests.ps1 expected exit 2, got $($r1.code)"

        $r2 = Invoke-Guard (Bash-Payload 'pwsh -NoProfile -File temp/FILEDO-0776/verify.ps1' $scratch)
        Assert-That ($r2.code -eq 2) "temp WPF verify.ps1 expected exit 2, got $($r2.code)"

        $r3 = Invoke-Guard (Bash-Payload "pwsh -NoProfile -File `"$winFormsTemp`"" $scratch)
        Assert-That ($r3.code -eq 2) "temp WinForms script expected exit 2, got $($r3.code)"

        $r4 = Invoke-Guard (Bash-Payload 'pwsh -NoProfile -File temp/FILEDO-0776/harmless.ps1' $scratch)
        Assert-That ($r4.code -eq 0 -and -not $r4.err) "clean temp script expected exit 0, got $($r4.code): $($r4.err)"
    }

    Run-Case '4 windows-stage.ps1 delegation is allowed; chained host selftest is refused' {
        $ok = Invoke-Guard (Bash-Payload 'pwsh -NoProfile -File tools/harness/devices/windows-stage.ps1 run -Base . -Push "bin" -Command ".\FileDo.exe --selftest"' $scratch)
        Assert-That ($ok.code -eq 0 -and -not $ok.err) "windows-stage run expected exit 0, got $($ok.code): $($ok.err)"

        $chained = Invoke-Guard (Bash-Payload 'pwsh -NoProfile -File tools/harness/devices/windows-stage.ps1 check && .\FileDo.exe --selftest' $scratch)
        Assert-That ($chained.code -eq 2) "chained host selftest expected exit 2, got $($chained.code)"
    }

    Run-Case '5 read-only/search/VCS, normal build, heredoc, and tools/tests are allowed' {
        foreach ($cmd in @(
            'rg -n "PresentationFramework" src/',
            'grep -n "SelfTest" build.ps1',
            'git commit -m "block host --selftest outside stage"',
            'echo "System.Windows.Forms --selftest"',
            'pwsh -NoProfile -File build.ps1',
            'pwsh -NoProfile -File tools/tests/pqshell-state.tests.ps1',
            "cat <<'EOF' > note.md`n.\FileDo.exe --selftest`nAdd-Type -AssemblyName PresentationFramework`nEOF"
        )) {
            $r = Invoke-Guard (Bash-Payload $cmd $scratch)
            Assert-That ($r.code -eq 0 -and -not $r.err) "'$cmd' expected exit 0, got $($r.code): $($r.err)"
        }
    }

    Run-Case '6 Antigravity payloads: refuse on host GUI, allow JSON on safe command' {
        $deny = Invoke-Guard (Agy-Payload 'pwsh -NoProfile -File build.ps1 -SelfTest' $scratch)
        Assert-That ($deny.code -eq 2 -and $deny.err.Contains('guard-host-gui')) "agy deny: $($deny.code) $($deny.err)"

        $allow = Invoke-Guard (Agy-Payload 'git status' $scratch)
        Assert-That ($allow.code -eq 0 -and $allow.out -eq '{"decision":"allow"}') "agy allow: $($allow.code) $($allow.out)"
    }

    Run-Case '7 escape hatches and fail-open on malformed JSON' {
        foreach ($bad in @('{not json', '')) {
            $r = Invoke-Guard $bad
            Assert-That ($r.code -eq 0 -and -not $r.err) "malformed '$bad': $($r.code) $($r.err)"
        }

        $env:SZA_ALLOW_HOST_GUI = '1'
        try {
            $r = Invoke-Guard (Bash-Payload '.\FileDo.exe --selftest' $scratch)
            Assert-That ($r.code -eq 0 -and -not $r.err) "SZA_ALLOW_HOST_GUI=1: $($r.code) $($r.err)"
        }
        finally { $env:SZA_ALLOW_HOST_GUI = $null }

        $env:SZA_HOOKS_OFF = '1'
        try {
            $r = Invoke-Guard (Bash-Payload '.\FileDo.exe --selftest' $scratch)
            Assert-That ($r.code -eq 0 -and -not $r.err) "SZA_HOOKS_OFF=1: $($r.code) $($r.err)"
        }
        finally { $env:SZA_HOOKS_OFF = $null }
    }
    Run-Case '8 console python self-test is allowed; GUI or unreadable python self-test is refused' {
        $soak = Join-Path $scratch 'soak'
        New-Item -ItemType Directory -Path $soak -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $soak 'run_soak.py'), "# no tkinter here`nimport ctypes`nprint('ok')`n")
        [IO.File]::WriteAllText((Join-Path $soak 'gui.py'), "import tkinter`n")

        foreach ($cmd in @(
            'py -3 soak/run_soak.py --self-test > log 2>&1',
            'python soak/run_soak.py --self-test && git status',
            'cd soak && py -3 run_soak.py --self-test'
        )) {
            $r = Invoke-Guard (Bash-Payload $cmd $scratch)
            Assert-That ($r.code -eq 0 -and -not $r.err) "'$cmd' expected exit 0, got $($r.code): $($r.err)"
        }
        foreach ($cmd in @(
            'py -3 soak/gui.py --self-test',
            'py -3 soak/missing.py --self-test',
            'py -3 -m app --self-test',
            'py -3 -c "run()" soak/run_soak.py --self-test',
            'cd elsewhere && py -3 soak/run_soak.py --self-test',
            'py -3 soak/run_soak.py --self-test && .\FileDo.exe --selftest'
        )) {
            $r = Invoke-Guard (Bash-Payload $cmd $scratch)
            Assert-That ($r.code -eq 2) "'$cmd' expected exit 2, got $($r.code)"
        }
    }

    Run-Case '9 variable-held windows-stage.ps1 path is allowed for pwsh -File and & call' {
        $stagePath = 'C:\Users\tester\.claude\plugins\cache\sza-unified-rules\sza\2026.1225.7\tools\harness\devices\windows-stage.ps1'
        foreach ($cmd in @(
            "`$s='$stagePath'`npwsh -NoProfile -File `$s run -Stage STAGING -Command `"Copy-Item ..; & .\try-selftests.ps1`" -Push `"..`"",
            "`$s = `"C:\Users\test user\.claude\plugins\cache\sza\tools\harness\devices\windows-stage.ps1`"; pwsh -NoProfile -File `"`$s`" run -Command `".\FileDo.exe --selftest`"",
            "`$s='$stagePath'; & `$s run -Stage STAGING -Command `"Copy-Item ..; & .\try-selftests.ps1`"",
            "`$s='$stagePath'; & `"`$s`" run -Command `".\FileDo.exe --selftest`"",
            "`$s='$stagePath'; & `${s} run -Command `"Add-Type -AssemblyName PresentationFramework`"",
            "`$s='$stagePath'; . `$s run -Command `".\FileDo.exe --selftest`"",
            "s='tools/harness/devices/windows-stage.ps1'; pwsh -NoProfile -File `"`$s`" run -Command `".\FileDo.exe --selftest`""
        )) {
            $r = Invoke-Guard (Bash-Payload $cmd $scratch)
            Assert-That ($r.code -eq 0 -and -not $r.err) "'$cmd' expected exit 0, got $($r.code): $($r.err)"
        }

        $agy = Invoke-Guard (Agy-Payload "`$s='$stagePath'; pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"" $scratch)
        Assert-That ($agy.code -eq 0 -and $agy.out -eq '{"decision":"allow"}') "agy variable stage allow: $($agy.code) $($agy.out)"
    }

    Run-Case '10 unreadable, reassigned, computed, non-stage, or unset variables are refused with literal-path hint' {
        $hint = 'write the windows-stage.ps1 path literally in the call'
        $stagePath = 'C:\Users\tester\tools\harness\devices\windows-stage.ps1'
        foreach ($cmd in @(
            "`$s='$stagePath'; `$s='$stagePath'; pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"",
            "`$s='$stagePath'; `$s='C:\foo\other.ps1'; pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"",
            "`$s='$stagePath'; `$S='C:\foo\other.ps1'; pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"",
            "`$s='$stagePath'; pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"; `$s='C:\foo\other.ps1'",
            "`$s='$stagePath'; Set-Variable -Name s -Value 'C:\foo\other.ps1'; pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"",
            "`$s = Join-Path `$sza 'tools\harness\devices\windows-stage.ps1'; pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"",
            "`$s = `"`$sza\tools\harness\devices\windows-stage.ps1`"; pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"",
            "`$s = 'a\' + 'windows-stage.ps1'; pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"",
            "s=`"`$(pwd)/windows-stage.ps1`"; pwsh -NoProfile -File `"`$s`" run -Command `".\FileDo.exe --selftest`"",
            "`$s = Join-Path `$sza 'tools\harness\devices\windows-stage.ps1'; & `$s run -Command `"Copy-Item ..; & .\try-selftests.ps1`"",
            "`$s = 'C:\foo\other.ps1'; pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"",
            "`$s = 'C:\foo\my-windows-stage.ps1'; pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"",
            "`$s = 'C:\foo\windows-stage.ps1.bak'; pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"",
            "`$s = 'C:\foo\other.ps1'; & `$s run -Command `"Copy-Item ..; & .\try-selftests.ps1`"",
            "pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"",
            "& `$s run -Stage STAGING -Command `"Copy-Item ..; & .\try-selftests.ps1`"",
            "& `"`$s`" run -Command `".\FileDo.exe --selftest`"",
            "pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"; `$s='$stagePath'",
            "if (`$cond) { `$s='$stagePath' }; pwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`"",
            "if (`$cond) {`n`$s='$stagePath'`n}`npwsh -NoProfile -File `$s run -Command `".\FileDo.exe --selftest`""
        )) {
            $r = Invoke-Guard (Bash-Payload $cmd $scratch)
            Assert-That ($r.code -eq 2) "'$cmd' expected exit 2, got $($r.code)"
            Assert-That ($r.err.Contains($hint)) "'$cmd' expected hint '$hint', got: $($r.err)"
        }

        foreach ($cmd in @(
            "`$s = 'tools/harness/devices/windows-stage.ps1'; pwsh -NoProfile -File `$s check && .\FileDo.exe --selftest",
            "`$s = 'tools/harness/devices/windows-stage.ps1'; .\FileDo.exe --selftest `$s"
        )) {
            $r = Invoke-Guard (Bash-Payload $cmd $scratch)
            Assert-That ($r.code -eq 2) "'$cmd' expected exit 2, got $($r.code)"
            Assert-That (-not $r.err.Contains($hint)) "'$cmd' should not contain var hint, got: $($r.err)"
        }
    }

    Run-Case '11 a power change of this PC needs the owner''s word' {
        $refused = @(
            'filedo power restart --yes --json',
            'filedo.exe power shutdown --delay 1m --yes',
            'filedo power --yes --json screen-off',
            'filedo power sleep --host local --yes',
            '& "C:\Program Files\FileDO\filedo.exe" power hibernate --yes',
            'filedo run --json -- shutdown /r /t 0',
            'git status; shutdown /s /t 60',
            'C:\Windows\System32\shutdown.exe -r -t 0',
            'Restart-Computer -Force',
            'if ($ok) { Stop-Computer }',
            'cmd /c shutdown /r /t 0',
            'pwsh -NoProfile -Command "Start-Sleep 5; Restart-Computer -Force"',
            'Start-Process shutdown -ArgumentList ''/r /t 0'' -Verb RunAs',
            'rundll32.exe powrprof.dll,SetSuspendState 0,1,0',
            'nircmd monitor off',
            'CyrFlip.exe device sleep --json',
            'FastMediaSorterCompanion.exe device restart --json | Out-String'
        )
        foreach ($cmd in $refused) {
            $r = Invoke-Guard (Bash-Payload $cmd $scratch)
            Assert-That ($r.code -eq 2 -and $r.err.Contains('owner-word:')) "'$cmd' expected a refusal, got $($r.code): $($r.err)"
            $r = Invoke-Guard (Bash-Payload "$cmd # owner-word: restart it now" $scratch)
            Assert-That ($r.code -eq 0 -and -not $r.err) "'$cmd' with the owner's word, got $($r.code): $($r.err)"
        }
        foreach ($empty in '# owner-word:', '# owner-word: <what the owner wrote>') {
            $r = Invoke-Guard (Bash-Payload "filedo power restart --yes $empty" $scratch)
            Assert-That ($r.code -eq 2) "an empty owner's word '$empty' must not pass, got $($r.code)"
        }
        $env:SZA_ALLOW_HOST_GUI = '1'
        try { Assert-That ((Invoke-Guard (Bash-Payload 'Restart-Computer' $scratch)).code -eq 2) 'SZA_ALLOW_HOST_GUI must not open the power check' }
        finally { $env:SZA_ALLOW_HOST_GUI = $null }
    }

    Run-Case '12 other computers, harmless power calls and mentions are allowed' {
        foreach ($cmd in @(
            'filedo power status --json',
            'filedo power cancel --json',
            'filedo power screen-on',
            'filedo power wake --mac 00-11-22-AA-BB-CC',
            'filedo power restart --host SZAMEDIA --yes --json',
            'filedo can power --json',
            'filedo find-text docs --pattern "power restart" --json',
            'shutdown /a',
            'shutdown /r /m \\SZAMEDIA /t 0',
            'Restart-Computer -ComputerName SZAMEDIA',
            'Restart-Computer -WhatIf',
            'ssh STAGING shutdown /r /t 3',
            'pwsh -NoProfile -File tools/harness/devices/windows-host.ps1 run -Name W25 -Command "Restart-Computer" -AllowRestart',
            'pwsh tools/harness/devices/windows-host.ps1 run -Name W25 -Command "shutdown /r /t 0"',
            'fms-agent run SZAMEDIA "device restart" --json',
            'dotnet build-server shutdown',
            'filedo vm restart STAGING --json',
            'CyrFlip.exe device volume-get --json',
            'git commit -m "refuse filedo power restart; shutdown /r"',
            'rg -n "Restart-Computer" tools',
            '"shutdown /r /t 0" | Out-File note.txt',
            "cat <<'EOF' > note.md`nshutdown /r /t 0`nEOF"
        )) {
            $r = Invoke-Guard (Bash-Payload $cmd $scratch)
            Assert-That ($r.code -eq 0 -and -not $r.err) "'$cmd' expected exit 0, got $($r.code): $($r.err)"
        }
    }

    Run-Case '13 raw adb volume-raise, mute-toggle, and ring/alarm mutations are refused' {
        $refused = @(
            'adb shell cmd media_session volume --stream 3 --set 1',
            'adb -s R52X1234 shell media volume --stream 3 --set 7',
            'adb shell cmd media_session volume --stream=3 --set=3',
            'adb shell cmd media_session volume --set 2',
            'adb shell cmd media_session volume --stream 3 --adj raise',
            'adb shell media volume --adj raise',
            'adb shell cmd media_session volume --stream 2 --set 0',
            'adb shell cmd media_session volume --stream 4 --adj lower',
            'adb shell input keyevent 24',
            'adb shell input keyevent KEYCODE_VOLUME_UP',
            'adb shell input keyevent VOLUME_UP',
            'adb shell input keyevent 164',
            'adb shell input keyevent KEYCODE_VOLUME_MUTE',
            'adb shell input keyevent VOLUME_MUTE',
            'adb shell settings put system volume_music_speaker 5',
            'adb shell settings put system volume_music 3',
            'adb shell settings put system volume_ring_speaker 0',
            'adb shell settings put system volume_alarm_speaker 2',
            'adb shell "echo ok; input keyevent 24"',
            'adb shell sh -c "cmd media_session volume --stream 3 --set 1"',
            'adb shell cmd media_session volume --stream 3 --set 1 2>&1',
            '& "C:\Android\platform-tools\adb.exe" -s SER1 shell input keyevent 24',
            'pwsh -NoProfile -Command "adb shell ''cmd media_session volume --stream 3 --set 1''"'
        )
        foreach ($cmd in $refused) {
            $r = Invoke-Guard (Bash-Payload $cmd $scratch)
            Assert-That ($r.code -eq 2) "'$cmd' expected exit 2, got $($r.code): $($r.err)"
            Assert-That ($r.err.Contains('guard-host-gui') -and $r.err.Contains('dumpsys audio') -and $r.err.Contains('dumpsys media_session')) "'$cmd' stderr missing guidance: $($r.err)"
            $rOk = Invoke-Guard (Bash-Payload "$cmd # owner-word: test speaker output" $scratch)
            Assert-That ($rOk.code -eq 0 -and -not $rOk.err) "'$cmd' with owner-word expected exit 0, got $($rOk.code): $($rOk.err)"
        }
        foreach ($empty in '# owner-word:', '# owner-word: <what the owner wrote>') {
            $r = Invoke-Guard (Bash-Payload "adb shell input keyevent 24 $empty" $scratch)
            Assert-That ($r.code -eq 2) "an empty owner-word '$empty' must not pass, got $($r.code)"
        }
        $env:SZA_ALLOW_HOST_GUI = '1'
        try { Assert-That ((Invoke-Guard (Bash-Payload 'adb shell input keyevent 24' $scratch)).code -eq 2) 'SZA_ALLOW_HOST_GUI must not open the adb volume check' }
        finally { $env:SZA_ALLOW_HOST_GUI = $null }
        $env:SZA_HOOKS_OFF = '1'
        try { Assert-That ((Invoke-Guard (Bash-Payload 'adb shell input keyevent 24' $scratch)).code -eq 0) 'SZA_HOOKS_OFF must allow adb volume check' }
        finally { $env:SZA_HOOKS_OFF = $null }
        $agy = Invoke-Guard (Agy-Payload 'adb shell cmd media_session volume --stream 3 --set 1' $scratch)
        Assert-That ($agy.code -eq 2 -and $agy.err.Contains('guard-host-gui')) "agy adb volume deny: $($agy.code) $($agy.err)"
    }

    Run-Case '14 raw adb volume reads, mute/lower, mentions, and here-strings are allowed' {
        foreach ($cmd in @(
            'adb shell cmd media_session volume --stream 3 --get',
            'adb shell media volume --stream 3 --get',
            'adb shell cmd media_session volume --stream 2 --get',
            'adb shell cmd media_session volume --stream 3 --set 0',
            'adb shell media volume --stream 3 --set 0',
            'adb shell cmd media_session volume --set 0',
            'adb shell cmd media_session volume --stream 3 --adj lower',
            'adb shell media volume --adj lower',
            'adb shell input keyevent 25',
            'adb shell input keyevent KEYCODE_VOLUME_DOWN',
            'adb shell input keyevent VOLUME_DOWN',
            'adb shell input keyevent 4',
            'adb shell input keyevent 25 # not 24',
            'adb shell settings get system volume_music_speaker',
            'adb shell settings get system volume_ring_speaker',
            'adb shell settings put system volume_music_speaker 0',
            'adb shell settings put system volume_music 0',
            'adb shell dumpsys media_session',
            'adb shell dumpsys audio',
            'adb -s R52X1234 pull /sdcard/volume_music.log .',
            'grep -n "cmd media_session volume --stream 3 --set 1" tools/tests/android-device.tests.ps1',
            'rg -n "input keyevent 24" tools/',
            'echo "adb shell media volume --stream 3 --set 7"',
            'git commit -m "refuse adb shell input keyevent 24"',
            '"adb shell input keyevent 24" | Out-File note.txt',
            "cat <<'EOF' > note.md`nadb shell cmd media_session volume --stream 3 --set 7`nEOF",
            "@'`nadb shell input keyevent 24`n'@ | Set-Content note.txt"
        )) {
            $r = Invoke-Guard (Bash-Payload $cmd $scratch)
            Assert-That ($r.code -eq 0 -and -not $r.err) "'$cmd' expected exit 0, got $($r.code): $($r.err)"
        }
    }

    # A project with its own window scripts, not under a folder named temp (owner order 2026-12-31).
    $project = Join-Path $repo ('dist\guard-host-gui-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = New-Item -ItemType Directory -Path (Join-Path $project 'scripts\help\lib') -Force
    $files = @{
        'scripts/help/Generate-Help.ps1' = "Add-Type -AssemblyName System.Windows.Forms`n`$a = [Reflection.Assembly]::LoadFrom(`$dll)`n"
        'scripts/Capture-Shots.ps1'      = "`$g.CopyFromScreen(0, 0, 0, 0, `$size)`n"
        'scripts/help/Walk.ps1'          = ". (Join-Path `$PSScriptRoot 'lib\Input.ps1')`nInvoke-Walk`n"
        'scripts/help/lib/Input.ps1'     = "function Invoke-Walk { [Native]::SetCursorPos(1, 2) }`n"
        'scripts/Test-Forms.ps1'         = "dotnet test --filter 'Kind=UiForm'`n"
        'scripts/Delegate.ps1'           = "# CopyFromScreen runs there`n& `$canon/windows-stage.ps1 run -Command 'x'`n[W]::SetCursorPos(1, 1)`n"
        'scripts/make-card.ps1'          = "Add-Type -AssemblyName PresentationFramework`n`$b = [Windows.Media.Imaging.RenderTargetBitmap]::new(1, 1)`n"
        'scripts/Build.ps1'              = "# never calls CopyFromScreen or ShowDialog`ndotnet build`n"
    }
    foreach ($name in $files.Keys) { [IO.File]::WriteAllText((Join-Path $project $name), $files[$name]) }
    $projectSlash = $project -replace '\\', '/'

    $refusedRuns = @(
        'pwsh -NoProfile -File scripts/help/Generate-Help.ps1',
        'pwsh -NoProfile -File "$env:SZA_HARNESS_ROOT/batch/long-run.ps1" -Name genhelp -TimeoutMinutes 120 -- pwsh -NoProfile -File scripts/help/Generate-Help.ps1; "exit=$LASTEXITCODE"',
        '& .\scripts\Capture-Shots.ps1 -Locale en',
        "pwsh -NoProfile -File `"$projectSlash/scripts/Capture-Shots.ps1`"",
        'pwsh -NoProfile -Command "& ./scripts/Capture-Shots.ps1"',
        'filedo run --json -- pwsh -NoProfile -File scripts/Capture-Shots.ps1',
        'cd scripts; pwsh -NoProfile -File Capture-Shots.ps1',
        'pwsh -NoProfile -File scripts/help/Walk.ps1',
        'pwsh -NoProfile -File scripts/Test-Forms.ps1',
        'dotnet test tests/Ui.csproj --filter "Kind=UiForm"'
    )
    $allowedRuns = @(
        'pwsh -NoProfile -File scripts/Build.ps1',
        'pwsh -NoProfile -File scripts/make-card.ps1',
        'pwsh -NoProfile -File scripts/Delegate.ps1',
        'pwsh -NoProfile -File scripts/Build.ps1 -Files scripts/Capture-Shots.ps1',
        'pwsh -NoProfile -File tools/harness/devices/windows-stage.ps1 run -Base . -Push scripts -Command "& .\scripts\Capture-Shots.ps1" -Pull out',
        'pwsh -NoProfile -File tools/harness/devices/windows-host.ps1 run -Name W25 -Command "pwsh -File scripts/Capture-Shots.ps1"',
        'git diff -- scripts/Capture-Shots.ps1',
        'dotnet test tests/Ui.csproj --filter "Kind!=UiForm"',
        'pwsh -NoProfile -File scripts/Capture-Shots.ps1 # owner-word: take the pictures here'
    )

    Run-Case '15 any window script is refused on the host' {
        foreach ($cmd in $refusedRuns) {
            $r = Invoke-Guard (Bash-Payload $cmd $project)
            Assert-That ($r.code -eq 2) "'$cmd' expected exit 2, got $($r.code)"
            Assert-That ($r.err.Contains('windows-stage.ps1 run') -and $r.err.Contains('owner-word')) "'$cmd' stderr: $($r.err)"
        }
    }

    Run-Case '16 headless scripts, stage and remote calls, mentions and the owner word pass' {
        foreach ($cmd in $allowedRuns) {
            $r = Invoke-Guard (Bash-Payload $cmd $project)
            Assert-That ($r.code -eq 0 -and -not $r.err) "'$cmd' expected exit 0, got $($r.code): $($r.err)"
        }
    }

    Run-Case '17 the bash pre-filter starts the guard for every refused call and for no plain script' {
        $bash = @("$env:ProgramFiles\Git\bin\bash.exe", "$env:ProgramFiles\Git\usr\bin\bash.exe" | Where-Object { [IO.File]::Exists($_) })[0]
        Assert-That ([bool]$bash) 'Git Bash not found'
        # The pre-filter with the guard replaced by a marker, so the case costs no PowerShell start.
        $shim = Join-Path $project 'prefilter.sh'
        $body = [IO.File]::ReadAllText((Join-Path $repo 'hooks\prefilter-host-gui.sh'))
        $stubbed = [regex]::Replace($body, '(?m)^judge\(\).*$', 'judge() { echo STARTED; exit 0; }')
        Assert-That ($stubbed -ne $body) 'judge() not found in prefilter-host-gui.sh'
        [IO.File]::WriteAllText($shim, $stubbed)
        foreach ($cmd in $refusedRuns) {
            $out = (Bash-Payload $cmd $project) | & $bash $shim
            Assert-That ("$out" -eq 'STARTED') "'$cmd' did not reach the guard: $out"
        }
        foreach ($cmd in @('pwsh -NoProfile -File scripts/missing.ps1', 'pwsh -NoProfile -File "$env:X/none.ps1" -- git status')) {
            $out = (Bash-Payload $cmd $project) | & $bash $shim
            Assert-That (-not $out) "'$cmd' started the guard: $out"
        }
    }
}
finally {
    foreach ($name in @($saved.Keys)) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if (-not $KeepScratch) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
        if ($project) { Remove-Item -LiteralPath $project -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Write-Host ("guard-host-gui tests: {0} run, {1} passed, {2} failed" -f $run, $passed, $failed)
exit $(if ($failed -eq 0) { 0 } else { 1 })
