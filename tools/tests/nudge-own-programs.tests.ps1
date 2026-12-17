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

$customFamilies = Join-Path ([IO.Path]::GetTempPath()) ('sza-families-' + [guid]::NewGuid().ToString('N') + '.json')
$customFamiliesJson = @{
    schema = 1
    programs = @{ filedo = @{ label = 'FileDO'; leaves = @('filedo') } }
    uiSkipHeads = @('echo')
    families = @(
        @{
            id = 'custom_copy'
            program = 'filedo'
            bypassHeads = @('fake-copy-tool')
            hookHint = "custom: 'filedo custom-copy'"
        }
    )
} | ConvertTo-Json -Depth 6
[IO.File]::WriteAllText($customFamilies, $customFamiliesJson, [System.Text.UTF8Encoding]::new($false))
$missingFamilies = Join-Path ([IO.Path]::GetTempPath()) ('sza-families-missing-' + [guid]::NewGuid().ToString('N') + '.json')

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
    @{ name = 'CopyFromScreen warns';         json = (Claude-Payload 'pwsh -NoProfile -Command "$g.CopyFromScreen(0,0,0,0,$sz)"');        expectWarn = $true;  contain = 'CyrFlip.exe screenshot'; agy = $false }
    @{ name = 'Add-Type user32 PrintWindow';  json = (Claude-Payload 'pwsh -NoProfile -Command "Add-Type -MemberDefinition ''[DllImport(\"user32.dll\")] public static extern bool PrintWindow(IntPtr h, IntPtr d, uint f);'' -Name U -Namespace W"'); expectWarn = $true; contain = 'CyrFlip.exe screenshot'; agy = $false }
    @{ name = 'Add-Type user32 FindWindow';   json = (Claude-Payload 'pwsh -NoProfile -Command "Add-Type -MemberDefinition ''[DllImport(\"user32.dll\")] public static extern IntPtr FindWindow(string c, string t);'' -Name U -Namespace W"'); expectWarn = $true; contain = 'CyrFlip.exe window'; agy = $false }
    @{ name = 'Add-Type user32 EnumWindows';  json = (Claude-Payload 'pwsh -NoProfile -Command "Add-Type -MemberDefinition ''[DllImport(\"user32.dll\")] public static extern bool EnumWindows(IntPtr cb, IntPtr p);'' -Name U -Namespace W"'); expectWarn = $true; contain = 'CyrFlip.exe window'; agy = $false }
    @{ name = 'SetForegroundWindow warns';    json = (Claude-Payload 'pwsh -NoProfile -Command "[Win32]::SetForegroundWindow($h)"');      expectWarn = $true;  contain = 'CyrFlip.exe window'; agy = $false }
    @{ name = 'ShowWindow warns';             json = (Claude-Payload 'pwsh -NoProfile -Command "[Win32]::ShowWindow($h, 9)"');            expectWarn = $true;  contain = 'CyrFlip.exe window'; agy = $false }
    @{ name = 'MainWindowHandle warns';       json = (Claude-Payload 'pwsh -NoProfile -Command "$p.MainWindowHandle"');                   expectWarn = $true;  contain = 'CyrFlip.exe window'; agy = $false }
    @{ name = 'System.Windows.Automation';    json = (Claude-Payload 'pwsh -NoProfile -Command "[System.Windows.Automation.AutomationElement]::RootElement"'); expectWarn = $true; contain = 'CyrFlip.exe window read'; agy = $false }
    @{ name = 'ffmpeg gdigrab warns';         json = (Claude-Payload 'ffmpeg -f gdigrab -i desktop out.mp4');                             expectWarn = $true;  contain = 'CyrFlip.exe screenshot'; agy = $false }
    @{ name = 'agy CopyFromScreen warns';     json = (Agy-Payload 'pwsh -NoProfile -Command "$g.CopyFromScreen(0,0,0,0,$sz)"');           expectWarn = $true;  contain = 'CyrFlip.exe screenshot'; agy = $true }
    @{ name = 'CyrFlip screenshot silent';    json = (Claude-Payload 'CyrFlip.exe screenshot window --window-title Demo --out a.png');    expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'CyrFlip window list silent';   json = (Claude-Payload 'CyrFlip.exe window list --json');                                   expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'echo CopyFromScreen silent';   json = (Claude-Payload 'echo "CopyFromScreen"');                                            expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'rg FindWindow silent';         json = (Claude-Payload 'rg FindWindow src/');                                               expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'gdigrab names video verb';     json = (Claude-Payload 'ffmpeg -f gdigrab -i desktop out.mp4');                             expectWarn = $true;  contain = 'CyrFlip.exe record';  agy = $false }
    @{ name = 'SendKeys warns';               json = (Claude-Payload 'pwsh -NoProfile -Command "[System.Windows.Forms.SendKeys]::SendWait(''a'')"'); expectWarn = $true; contain = 'CyrFlip.exe control'; agy = $false }
    @{ name = 'theme registry write warns';   json = (Claude-Payload 'pwsh -NoProfile -Command "Set-ItemProperty -Path $p -Name AppsUseLightTheme -Value 0"'); expectWarn = $true; contain = 'screen look'; agy = $false }
    @{ name = 'nircmd volume warns';          json = (Claude-Payload 'nircmd setsysvolume 32768');                                        expectWarn = $true;  contain = 'device volume-set';   agy = $false }
    @{ name = 'CyrFlip record silent';        json = (Claude-Payload 'CyrFlip.exe record window --seconds 5');                            expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'CyrFlip volume silent';        json = (Claude-Payload 'CyrFlip.exe device volume-set --level 20');                         expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'rg SendKeys silent';           json = (Claude-Payload 'rg SendKeys src/');                                                 expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'ssh to owner PC warns';        json = (Claude-Payload 'ssh SZAMEDIA type C:\logs\app.log');                                expectWarn = $true;  contain = 'fms-agent run';       agy = $false }
    @{ name = 'scp from owner PC warns';      json = (Claude-Payload 'scp SZAMEDIA:C:/logs/app.log temp/');                               expectWarn = $true;  contain = 'section 8';           agy = $false }
    @{ name = 'Invoke-Command remote warns';  json = (Claude-Payload 'pwsh -NoProfile -Command "Invoke-Command -ComputerName SZAMEDIA -ScriptBlock { 1 }"'); expectWarn = $true; contain = 'fms-agent run'; agy = $false }
    @{ name = 'Copy-Item -FromSession warns'; json = (Claude-Payload 'pwsh -NoProfile -Command "Copy-Item -FromSession $s C:\a.log -Destination ."'); expectWarn = $true; contain = 'filedo copy'; agy = $false }
    @{ name = 'agy Enter-PSSession warns';    json = (Agy-Payload 'Enter-PSSession SZAMEDIA');                                            expectWarn = $true;  contain = 'fms-agent run';       agy = $true }
    @{ name = 'ssh stage machine silent';     json = (Claude-Payload 'ssh STAGING hostname');                                             expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'ssh git host silent';          json = (Claude-Payload 'ssh -T git@github.com');                                            expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'Invoke-Command local silent';  json = (Claude-Payload 'pwsh -NoProfile -Command "Invoke-Command -ScriptBlock { 1 }"');      expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'fms-agent run silent';         json = (Claude-Payload 'fms-agent run SZAMEDIA device status --json');                      expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'custom family JSON override';  json = (Claude-Payload 'fake-copy-tool a b');                                               expectWarn = $true;  contain = 'filedo custom-copy';  agy = $false; envFamilies = $customFamilies }
    @{ name = 'missing family JSON fails open'; json = (Claude-Payload 'cp a b');                                                         expectWarn = $false; contain = '';                    agy = $false; envFamilies = $missingFamilies }
)

try {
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
    if ($c.ContainsKey('envFamilies')) { $psi.Environment['SZA_OWN_PROGRAMS_FAMILIES'] = [string]$c.envFamilies }
    else { $psi.Environment.Remove('SZA_OWN_PROGRAMS_FAMILIES') | Out-Null }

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
}
finally {
    if (Test-Path -LiteralPath $customFamilies) { Remove-Item -LiteralPath $customFamilies -Force -ErrorAction SilentlyContinue }
}
