#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for hooks/nudge-own-programs.ps1 covering FileDO 1.1 step kinds across Claude Code and Antigravity payloads.

.DESCRIPTION
    Invokes hooks/nudge-own-programs.ps1 in parallel over synthetic PreToolUse JSON payloads for copy,
    listing/sizes, checksums, delete/move, archives, text replacement, sleep/wait loops, system/process
    queries, pwsh -Command unwrapping, filedo bypass-free calls, git mv/rm, quoted strings, and
    SZA_NO_OWN_PROGRAMS_NUDGE=1.

    Exit codes: 0 all passed; 1 assertion failed.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$hookScript = Join-Path $repoRoot 'hooks/nudge-own-programs.ps1'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source

function Claude-Payload([string]$command) {
    return (@{ tool_name = 'Bash'; tool_input = @{ command = $command } } | ConvertTo-Json -Compress)
}
function Agy-Payload([string]$command) {
    return (@{ toolCall = @{ args = @{ CommandLine = $command } } } | ConvertTo-Json -Compress -Depth 5)
}

$cases = @(
    @{ name = 'cp -r warns';                  json = (Claude-Payload 'cp -r src dst');                                                    expectWarn = $true;  contain = 'filedo copy';         agy = $false }
    @{ name = 'sha256sum warns';              json = (Claude-Payload 'sha256sum app.zip');                                                expectWarn = $true;  contain = 'filedo hash';         agy = $false }
    @{ name = 'tar -czf warns';               json = (Claude-Payload 'tar -czf out.tar.gz dir');                                          expectWarn = $true;  contain = 'filedo backup';       agy = $false }
    @{ name = 'du -sh warns';                 json = (Claude-Payload 'du -sh .');                                                         expectWarn = $true;  contain = 'filedo sizes';        agy = $false }
    @{ name = 'ls -la warns';                 json = (Claude-Payload 'ls -la');                                                           expectWarn = $true;  contain = 'filedo list';         agy = $false }
    @{ name = 'pwsh Get-ChildItem warns';     json = (Claude-Payload 'pwsh -NoProfile -Command "Get-ChildItem src"');                      expectWarn = $true;  contain = 'filedo list';         agy = $false }
    @{ name = 'rm -rf warns';                 json = (Claude-Payload 'rm -rf tmp');                                                       expectWarn = $true;  contain = 'filedo delete';       agy = $false }
    @{ name = 'mv warns';                     json = (Claude-Payload 'mv a b');                                                           expectWarn = $true;  contain = 'filedo move';         agy = $false }
    @{ name = 'pwsh Remove-Item warns';       json = (Claude-Payload 'pwsh -NoProfile -Command "Remove-Item tmp"');                        expectWarn = $true;  contain = 'filedo delete';       agy = $false }
    @{ name = 'sed -i warns';                 json = (Claude-Payload "sed -i 's/a/b/g' f.txt");                                          expectWarn = $true;  contain = 'filedo replace-text'; agy = $false }
    @{ name = 'pwsh Set-Content -replace';    json = (Claude-Payload "pwsh -NoProfile -Command `"(Get-Content f) -replace 'a','b' | Set-Content f`""); expectWarn = $true; contain = 'filedo replace-text'; agy = $false }
    @{ name = 'sleep warns';                  json = (Claude-Payload 'sleep 5');                                                          expectWarn = $true;  contain = 'filedo wait';         agy = $false }
    @{ name = 'pwsh Start-Sleep warns';       json = (Claude-Payload 'pwsh -NoProfile -Command "Start-Sleep -Seconds 2"');                 expectWarn = $true;  contain = 'filedo wait';         agy = $false }
    @{ name = 'tasklist warns';               json = (Claude-Payload 'tasklist');                                                         expectWarn = $true;  contain = 'filedo query';        agy = $false }
    @{ name = 'ps aux warns';                 json = (Claude-Payload 'ps aux');                                                           expectWarn = $true;  contain = 'filedo query';        agy = $false }
    @{ name = 'pwsh Get-CimInstance warns';   json = (Claude-Payload 'pwsh -NoProfile -Command "Get-CimInstance Win32_OperatingSystem"');  expectWarn = $true;  contain = 'filedo query';        agy = $false }
    @{ name = 'agy Get-Process warns';        json = (Agy-Payload 'Get-Process');                                                         expectWarn = $true;  contain = 'filedo query';        agy = $true }
    @{ name = 'filedo copy silent';           json = (Claude-Payload 'filedo copy src dst');                                              expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'filedo query system silent';   json = (Claude-Payload 'filedo query system --json');                                       expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'git status silent';            json = (Claude-Payload 'git status');                                                       expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'git rm silent';                json = (Claude-Payload 'git rm foo.txt');                                                   expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'git mv silent';                json = (Claude-Payload 'git mv a b');                                                       expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'echo cp quoted silent';        json = (Claude-Payload 'echo "cp a b"');                                                    expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'echo rm quoted silent';        json = (Claude-Payload 'echo "rm -rf /"');                                                  expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'pwsh -File silent';            json = (Claude-Payload 'pwsh -NoProfile -File tools/check-rules.ps1');                      expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'agy filedo silent';            json = (Agy-Payload 'filedo list . --json');                                                expectWarn = $false; contain = '';                    agy = $true }
    @{ name = 'opt-out env silent';           json = (Claude-Payload 'cp -r src dst');                                                    expectWarn = $false; contain = '';                    agy = $false; envOff = '1' }
)

$results = $cases | ForEach-Object -ThrottleLimit 8 -Parallel {
    $c = $_
    $psi = [Diagnostics.ProcessStartInfo]::new($using:pwshExe)
    $psi.ArgumentList.Add('-NoProfile')
    $psi.ArgumentList.Add('-File')
    $psi.ArgumentList.Add($using:hookScript)
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $psi.StandardOutputEncoding = $utf8
    $psi.StandardErrorEncoding = $utf8
    $psi.Environment.Remove('SZA_HOOKS_OFF') | Out-Null
    if ($c.ContainsKey('envOff')) { $psi.Environment['SZA_NO_OWN_PROGRAMS_NUDGE'] = [string]$c.envOff }
    else { $psi.Environment.Remove('SZA_NO_OWN_PROGRAMS_NUDGE') | Out-Null }

    $proc = [Diagnostics.Process]::Start($psi)
    $inBytes = $utf8.GetBytes([string]$c.json)
    $proc.StandardInput.BaseStream.Write($inBytes, 0, $inBytes.Length)
    $proc.StandardInput.BaseStream.Flush()
    $proc.StandardInput.Close()
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()
    if (-not $proc.WaitForExit(15000)) { $proc.Kill($true) }
    $proc.WaitForExit()
    [pscustomobject]@{
        case   = $c
        code   = $proc.ExitCode
        stdout = $outTask.Result.Trim()
        stderr = $errTask.Result.Trim()
    }
}

$passed = 0
$failed = 0
foreach ($r in $results) {
    $c = $r.case
    $err = $null
    if ($r.code -ne 0) {
        $err = "exit expected: 0 | actual: $($r.code) ($($r.stderr))"
    }
    elseif ($c.agy) {
        if ($c.expectWarn) {
            if ($r.stdout -notmatch '"decision":"allow"' -or $r.stdout -notmatch [regex]::Escape($c.contain)) {
                $err = "expected agy reason containing '$($c.contain)' | actual: $($r.stdout)"
            }
        }
        else {
            if ($r.stdout -cne '{"decision":"allow"}') {
                $err = "expected silent agy allow | actual: $($r.stdout)"
            }
        }
    }
    else {
        if ($c.expectWarn) {
            if ($r.stdout -notmatch [regex]::Escape($c.contain)) {
                $err = "expected warning containing '$($c.contain)' | actual: $($r.stdout)"
            }
        }
        else {
            if (-not [string]::IsNullOrWhiteSpace($r.stdout)) {
                $err = "expected empty stdout | actual: $($r.stdout)"
            }
        }
    }

    if ($null -eq $err) {
        $passed++
        Write-Host ("PASS  {0}" -f $c.name)
    }
    else {
        $failed++
        Write-Host ("FAIL  {0} - {1}" -f $c.name, $err) -ForegroundColor Red
    }
}

if ($failed -gt 0) {
    Write-Host ("nudge-own-programs.tests: FAILED ({0} failed, {1} passed)" -f $failed, $passed) -ForegroundColor Red
    exit 1
}
Write-Host ("nudge-own-programs.tests: OK ({0} cases)" -f $passed) -ForegroundColor Green
exit 0
