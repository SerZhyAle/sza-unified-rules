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
}
finally {
    foreach ($name in @($saved.Keys)) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ("guard-host-gui tests: {0} run, {1} passed, {2} failed" -f $run, $passed, $failed)
exit $(if ($failed -eq 0) { 0 } else { 1 })
