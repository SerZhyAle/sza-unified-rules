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
$missingFamilies = Join-Path ([IO.Path]::GetTempPath()) ('sza-families-missing-' + [guid]::NewGuid().ToString('N'))
# Stand-in for User scope (SZA_USER_ENV_FILE) and MCP user config (SZA_MCP_CONFIG_FILE): absent by default, so host config never leaks in.
$noUserScope = Join-Path ([IO.Path]::GetTempPath()) ('sza-userscope-missing-' + [guid]::NewGuid().ToString('N'))
$noMcpConfig = Join-Path ([IO.Path]::GetTempPath()) ('sza-mcpconfig-missing-' + [guid]::NewGuid().ToString('N'))

# Isolated temp dirs for per-project pilot switch and PATH-absent filedo checks.
$tmpRoot = Join-Path ([IO.Path]::GetTempPath()) ('sza-nudge-guard-' + [guid]::NewGuid().ToString('N'))
$pilotDir = Join-Path $tmpRoot 'pilot'
$pilotSub = Join-Path $pilotDir 'sub'
$pilotOptInDir = Join-Path $tmpRoot 'pilot-optin'
$pilotOptInSub = Join-Path $pilotOptInDir 'sub'
$pilotOnlyDir = Join-Path $tmpRoot 'pilot-only'
$pilotBadTypeDir = Join-Path $tmpRoot 'pilot-badtype'
$otherDir = Join-Path $tmpRoot 'other'
$mcpRepoDir = Join-Path $tmpRoot 'mcp-repo'
$mcpRepoSub = Join-Path $mcpRepoDir 'sub'
$mcpProjDir = Join-Path $tmpRoot 'mcp-proj'
$mcpProjSub = Join-Path $mcpProjDir 'sub'
$mcpProjSib = Join-Path $tmpRoot 'mcp-proj-sib'
$fakeBinWith = Join-Path $tmpRoot 'bin-with'
$fakeBinEmpty = Join-Path $tmpRoot 'bin-empty'
foreach ($d in @($pilotSub, $pilotOptInSub, $pilotOnlyDir, $pilotBadTypeDir, $otherDir, $mcpRepoSub, $mcpProjSub, $mcpProjSib, $fakeBinWith, $fakeBinEmpty)) {
    [void][IO.Directory]::CreateDirectory($d)
}
[IO.File]::WriteAllText((Join-Path $pilotDir '.sza-profile.json'), '{"version":"1","ownProgramsGuard":true}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $pilotOptInDir '.sza-profile.json'), '{"version":"1","ownProgramsGuard":true,"ownProgramsGuardPilot":true}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $pilotOnlyDir '.sza-profile.json'), '{"version":"1","ownProgramsGuardPilot":true}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $pilotBadTypeDir '.sza-profile.json'), '{"version":"1","ownProgramsGuard":true,"ownProgramsGuardPilot":"true"}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $otherDir '.sza-profile.json'), '{"version":"1"}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $mcpRepoDir '.sza-profile.json'), '{"version":"1","ownProgramsGuard":true,"ownProgramsGuardPilot":true}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $mcpRepoDir '.mcp.json'), '{"mcpServers":{"filedo":{"command":"filedo","args":["mcp"]}}}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $mcpProjDir '.sza-profile.json'), '{"version":"1","ownProgramsGuard":true,"ownProgramsGuardPilot":true}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $mcpProjSib '.sza-profile.json'), '{"version":"1","ownProgramsGuard":true,"ownProgramsGuardPilot":true}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $fakeBinWith 'filedo.exe'), '', [System.Text.UTF8Encoding]::new($false))
$mcpUserWith = Join-Path $tmpRoot 'mcp-user-with.json'
$mcpUserOther = Join-Path $tmpRoot 'mcp-user-other.json'
$mcpUserNull = Join-Path $tmpRoot 'mcp-user-null.json'
$mcpUserBad = Join-Path $tmpRoot 'mcp-user-bad.json'
$mcpUserProj = Join-Path $tmpRoot 'mcp-user-proj.json'
$mcpProjKey = $mcpProjDir.Replace('\', '/')
[IO.File]::WriteAllText($mcpUserWith, '{"mcpServers":{"filedo":{"command":"filedo","args":["mcp"]}}}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText($mcpUserOther, '{"mcpServers":{"other":{"command":"other"}}}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText($mcpUserNull, '{"mcpServers":{"filedo":null}}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText($mcpUserBad, '{not valid json', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText($mcpUserProj, ('{"projects":{"P:/CaseDup":{},"p:/CaseDup":{},"' + $mcpProjKey + '":{"mcpServers":{"filedo":{"command":"filedo","args":["mcp"]}}}}}'), [System.Text.UTF8Encoding]::new($false))

# Custom families table covering pilot-stage family, rule-level pilot override, enforced override, and unknown stage.
$pilotFamilies = Join-Path $tmpRoot 'pilot-families.json'
$pilotFamiliesJson = @{
    schema = 1
    programs = @{ filedo = @{ label = 'FileDO'; leaves = @('filedo') } }
    uiSkipHeads = @('echo')
    families = @(
        @{
            id = 'pilot_fam_no_rules'
            program = 'filedo'
            guard = $true
            guardStage = 'pilot'
            bypassHeads = @('pilot-bare-cmd')
            hookHint = "pilot bare: 'filedo pilot-bare'"
            guardHint = 'filedo pilot-bare --json'
        },
        @{
            id = 'pilot_fam_with_rules'
            program = 'filedo'
            guard = $true
            guardStage = 'pilot'
            bypassHeads = @('pilot-rule-cmd')
            hookHint = "pilot rule: 'filedo pilot-rule'"
            guardRules = @(
                @{
                    heads = @('pilot-rule-cmd')
                    regex = '(?i)--skip'
                    excludeRegex = '\S'
                    guardHint = $null
                },
                @{
                    heads = @('pilot-rule-cmd')
                    regex = '(?i)--enforced'
                    guardStage = 'enforced'
                    guardHint = 'filedo pilot-rule --enforced --json'
                },
                @{
                    heads = @('pilot-rule-cmd')
                    guardHint = 'filedo pilot-rule --json'
                }
            )
        },
        @{
            id = 'enforced_fam_mixed'
            program = 'filedo'
            guard = $true
            bypassHeads = @('mix-cmd')
            hookHint = "mixed: 'filedo mix'"
            guardRules = @(
                @{
                    heads = @('mix-cmd')
                    regex = '(?i)--pilot'
                    guardStage = 'pilot'
                    guardHint = 'filedo mix --pilot --json'
                },
                @{
                    heads = @('mix-cmd')
                    regex = '(?i)--typo'
                    guardStage = 'piolt'
                    guardHint = 'filedo mix --typo --json'
                },
                @{
                    heads = @('mix-cmd')
                    guardHint = 'filedo mix --json'
                }
            )
        },
        @{
            id = 'pilot_rule_no_bypass'
            program = 'filedo'
            guard = $true
            hookHint = "pilot-extra: 'filedo extra'"
            guardRules = @(
                @{
                    heads = @('pilot-extra-cmd')
                    guardStage = 'pilot'
                    guardHint = 'filedo extra --json'
                }
            )
        }
    )
} | ConvertTo-Json -Depth 8
[IO.File]::WriteAllText($pilotFamilies, $pilotFamiliesJson, [System.Text.UTF8Encoding]::new($false))
function New-UserScope([string]$name, [string]$value) {
    $path = Join-Path $tmpRoot ('user-' + $name + '-' + $value + '.json')
    [IO.File]::WriteAllText($path, (@{ $name = $value } | ConvertTo-Json -Compress), [System.Text.UTF8Encoding]::new($false))
    return $path
}
$userGuardOn = New-UserScope 'SZA_OWN_PROGRAMS_GUARD' '1'
$userGuardZero = New-UserScope 'SZA_OWN_PROGRAMS_GUARD' '0'
$userNoGuard = New-UserScope 'SZA_NO_OWN_PROGRAMS_GUARD' '1'

function Claude-CwdPayload([string]$command, [string]$cwd, [string]$toolName = 'Bash') {
    return (@{ tool_name = $toolName; cwd = $cwd; tool_input = @{ command = $command } } | ConvertTo-Json -Compress)
}
function Agy-CwdPayload([string]$command, [string]$cwd) {
    return (@{ toolCall = @{ args = @{ CommandLine = $command; Cwd = $cwd } } } | ConvertTo-Json -Compress -Depth 5)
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
    @{ name = 'rg FindWindow silent';         json = (Claude-Payload 'rg FindWindow src/');                                               expectWarn = $true;  contain = 'filedo find-text'; agy = $false }
    @{ name = 'gdigrab names video verb';     json = (Claude-Payload 'ffmpeg -f gdigrab -i desktop out.mp4');                             expectWarn = $true;  contain = 'CyrFlip.exe record';  agy = $false }
    @{ name = 'SendKeys warns';               json = (Claude-Payload 'pwsh -NoProfile -Command "[System.Windows.Forms.SendKeys]::SendWait(''a'')"'); expectWarn = $true; contain = 'CyrFlip.exe control'; agy = $false }
    @{ name = 'theme registry write warns';   json = (Claude-Payload 'pwsh -NoProfile -Command "Set-ItemProperty -Path $p -Name AppsUseLightTheme -Value 0"'); expectWarn = $true; contain = 'screen look'; agy = $false }
    @{ name = 'nircmd volume warns';          json = (Claude-Payload 'nircmd setsysvolume 32768');                                        expectWarn = $true;  contain = 'device volume-set';   agy = $false }
    # CANONR-1430: the power family.
    @{ name = 'Restart-Computer warns';       json = (Claude-Payload 'Restart-Computer -Force');                                          expectWarn = $true;  contain = 'filedo power';        agy = $false }
    @{ name = 'shutdown /r warns';            json = (Claude-Payload 'shutdown /r /t 0');                                                 expectWarn = $true;  contain = 'filedo power';        agy = $false }
    @{ name = 'SetSuspendState warns';        json = (Claude-Payload 'rundll32 powrprof.dll,SetSuspendState 0,1,0');                      expectWarn = $true;  contain = 'filedo power';        agy = $false }
    @{ name = 'nircmd standby warns';         json = (Claude-Payload 'nircmd standby');                                                   expectWarn = $true;  contain = 'filedo power';        agy = $false }
    @{ name = 'filedo power silent';          json = (Claude-Payload 'filedo power status --json');                                       expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'shutdown /? silent';           json = (Claude-Payload 'shutdown /?');                                                      expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'CyrFlip record silent';        json = (Claude-Payload 'CyrFlip.exe record window --seconds 5');                            expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'CyrFlip volume silent';        json = (Claude-Payload 'CyrFlip.exe device volume-set --level 20');                         expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'rg SendKeys silent';           json = (Claude-Payload 'rg SendKeys src/');                                                 expectWarn = $true;  contain = 'filedo find-text'; agy = $false }
    @{ name = 'ssh to owner PC warns';        json = (Claude-Payload 'ssh SZAMEDIA type C:\logs\app.log');                                expectWarn = $true;  contain = 'fms-agent run';       agy = $false }
    @{ name = 'scp from owner PC warns';      json = (Claude-Payload 'scp SZAMEDIA:C:/logs/app.log temp/');                               expectWarn = $true;  contain = 'section 8';           agy = $false }
    @{ name = 'Invoke-Command remote warns';  json = (Claude-Payload 'pwsh -NoProfile -Command "Invoke-Command -ComputerName SZAMEDIA -ScriptBlock { 1 }"'); expectWarn = $true; contain = 'fms-agent run'; agy = $false }
    @{ name = 'Copy-Item -FromSession warns'; json = (Claude-Payload 'pwsh -NoProfile -Command "Copy-Item -FromSession $s C:\a.log -Destination ."'); expectWarn = $true; contain = 'filedo copy'; agy = $false }
    @{ name = 'agy Enter-PSSession warns';    json = (Agy-Payload 'Enter-PSSession SZAMEDIA');                                            expectWarn = $true;  contain = 'fms-agent run';       agy = $true }
    @{ name = 'ssh stage machine silent';     json = (Claude-Payload 'ssh STAGING hostname');                                             expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'ssh git host silent';          json = (Claude-Payload 'ssh -T git@github.com');                                            expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'Invoke-Command local silent';  json = (Claude-Payload 'pwsh -NoProfile -Command "Invoke-Command -ScriptBlock { 1 }"');      expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'fms-agent run silent';         json = (Claude-Payload 'fms-agent run SZAMEDIA device status --json');                      expectWarn = $false; contain = '';                    agy = $false }
    # CANONR-1363: updated remote Windows SSH/SCP hints, adb pull advisory family, exclusions, and fallback signals.
    @{ name = 'ssh names FileDO host hint';   json = (Claude-Payload 'ssh W25 type C:\logs\app.log');                                     expectWarn = $true;  contain = 'windows-host.ps1 run'; agy = $false }
    @{ name = 'scp names FileDO to/from';     json = (Claude-Payload 'scp W25:C:/logs/app.log temp/');                                    expectWarn = $true;  contain = '--to-host|--from-host'; agy = $false }
    @{ name = 'ssh lab host silent';          json = (Claude-Payload 'ssh lab-01 hostname');                                              expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'adb pull warns FileDO';        json = (Claude-Payload 'adb pull /sdcard/app.log temp/');                                   expectWarn = $true;  contain = 'android-device.ps1 pull'; agy = $false }
    @{ name = 'adb -s pull warns MCP';        json = (Claude-Payload 'adb -s emulator-5554 pull /sdcard/app.log .');                      expectWarn = $true;  contain = 'android_log';         agy = $false }
    @{ name = 'adb.exe -s pull warns CLI';    json = (Claude-Payload 'adb.exe -s SER1 pull /sdcard/app.log .');                           expectWarn = $true;  contain = 'filedo copy --host adb:<serial>'; agy = $false }
    @{ name = 'agy adb pull warns';           json = (Agy-Payload 'adb pull /sdcard/app.log .');                                          expectWarn = $true;  contain = 'adb:<serial>';        agy = $true }
    @{ name = 'adb shell ls silent';          json = (Claude-Payload 'adb shell ls /sdcard');                                             expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'adb shell echo pull silent';   json = (Claude-Payload 'adb shell echo pull');                                              expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'adb pull run-as silent';       json = (Claude-Payload 'adb pull run-as:pkg/files/a .');                                    expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'adb --version silent';         json = (Claude-Payload 'adb --version');                                                    expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'filedo or adb pull silent';    json = (Claude-Payload 'filedo copy --host adb:SER1 /sdcard/a.log . || adb pull /sdcard/a.log .'); expectWarn = $false; contain = '';             agy = $false }
    @{ name = 'filedo or scp silent';         json = (Claude-Payload 'filedo copy --to-host W25 a.txt C:/x/ || scp a.txt W25:C:/x/');    expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'filedo and ssh still warns';   json = (Claude-Payload 'filedo list . && ssh SZAMEDIA hostname');                           expectWarn = $true;  contain = 'fms-agent run';       agy = $false }
    @{ name = 'adb pull guard fallback cmt';  json = (Claude-CwdPayload 'adb pull /sdcard/a.log . # filedo: no-command older build' $pilotOptInDir); expectExit = 0; expectWarn = $true; contain = 'adb:<serial>'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'adb pull guard fallback env';  json = (Claude-CwdPayload 'SZA_OWN_PROGRAMS_FALLBACK=refused adb pull /sdcard/a.log .' $pilotOptInDir); expectExit = 0; expectWarn = $true; contain = 'adb:<serial>'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'filedo android log silent';    json = (Claude-Payload 'filedo android log --host adb:SER1 --limit 20 --json');             expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'filedo copy adb host silent';  json = (Claude-Payload 'filedo copy --host adb:SER1 /sdcard/a.log . replace --json');      expectWarn = $false; contain = '';                    agy = $false }
    @{ name = 'custom family JSON override';  json = (Claude-Payload 'fake-copy-tool a b');                                               expectWarn = $true;  contain = 'filedo custom-copy';  agy = $false; envFamilies = $customFamilies }
    @{ name = 'missing family JSON fails open'; json = (Claude-Payload 'cp a b');                                                         expectWarn = $false; contain = '';                    agy = $false; envFamilies = $missingFamilies }
    # Guard mode (CANONR-0761, CANONR-0790): guarded rules emit matching --depth/--type flags or pass on unequal forms.
    @{ name = 'guard find -name refuses';     json = (Claude-Payload 'find . -name "*.cs"');                                              expectExit = 2; contain = 'filedo list <dir> --name <glob> --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find -iname refuses';    json = (Claude-Payload 'find src -iname "*.md"');                                           expectExit = 2; contain = 'filedo list <dir> --name <glob> --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard du refuses';             json = (Claude-Payload 'du -sh .');                                                         expectExit = 2; contain = 'filedo sizes <dir> --json';              guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci -Recurse refuses';   json = (Claude-CwdPayload 'gci src -Recurse -Filter *.cs' $otherDir 'PowerShell');          expectExit = 2; contain = 'filedo list <dir> --name <glob> --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci -Include no-rec ok'; json = (Claude-CwdPayload 'Get-ChildItem src -Include *.ps1' $otherDir 'PowerShell');       expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci size sum refuses';   json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | Measure-Object -Property Length -Sum' $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard dir /s refuses';         json = (Claude-Payload 'dir /s C:\proj');                                                   expectExit = 2; contain = 'filedo list <dir> --type all --json (or filedo sizes <dir> --json)'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'probe gci -Filter top level';  json = (Claude-CwdPayload "Get-ChildItem PLAN -Filter 'FILEDO-115*'" $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --name <glob> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'probe gci -Include no-rec';    json = (Claude-CwdPayload 'gci cmd -Include *.go' $otherDir 'PowerShell');                  expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'probe gci -Recurse -Dir';      json = (Claude-CwdPayload 'Get-ChildItem . -Recurse -Directory' $otherDir 'PowerShell');    expectExit = 2; contain = 'filedo list <dir> --type dir --json';    guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'probe find -maxdepth 1';       json = (Claude-Payload 'find . -maxdepth 1 -name "*.go"');                                  expectExit = 2; contain = 'filedo list <dir> --name <glob> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'probe find -type d';           json = (Claude-Payload 'find . -type d -name shellext');                                    expectExit = 2; contain = 'filedo list <dir> --name <glob> --type dir --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci -Filter -File';      json = (Claude-CwdPayload "Get-ChildItem PLAN -Filter 'FILEDO-*.md' -File" $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --name <glob> --depth 1 --type file --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci -Filter -Dir';       json = (Claude-CwdPayload "Get-ChildItem . -Directory -Filter 'FileDO*'" $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --name <glob> --depth 1 --type dir --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci -Recurse -File';     json = (Claude-CwdPayload 'Get-ChildItem . -Recurse -File' $otherDir 'PowerShell');         expectExit = 2; contain = 'filedo list <dir> --type file --json';   guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci -Rec -File -Filter'; json = (Claude-CwdPayload 'Get-ChildItem . -Recurse -File -Filter *.go' $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --name <glob> --type file --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci -Rec -Dir -Filter';  json = (Claude-CwdPayload 'Get-ChildItem . -Recurse -Directory -Filter shellext' $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --name <glob> --type dir --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci -Rec -Include';      json = (Claude-CwdPayload 'Get-ChildItem src -Recurse -Include *.ps1' $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --name <glob> --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci -Recurse plain';     json = (Claude-CwdPayload 'Get-ChildItem src -Recurse' $otherDir 'PowerShell');             expectExit = 2; contain = 'filedo list <dir> --type all --json';    guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci -Depth 1 allows';    json = (Claude-CwdPayload 'Get-ChildItem src -Depth 1' $otherDir 'PowerShell');             expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci -Rec -Depth allows'; json = (Claude-CwdPayload 'Get-ChildItem PLAN -Recurse -Depth 4 -File -Filter *.md' $otherDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci -Exclude allows';    json = (Claude-CwdPayload 'Get-ChildItem src -Recurse -Exclude *.tmp' $otherDir 'PowerShell'); expectExit = 0; expectWarn = $false;                             guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci multi-path warns non-pilot'; json = (Claude-CwdPayload 'Get-ChildItem cmd,. -Directory' $otherDir 'PowerShell');         expectExit = 0; expectWarn = $true; contain = 'filedo list';                  guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci multi-Filter warns non-pilot'; json = (Claude-CwdPayload "Get-ChildItem PLAN,PLAN/DONE -Filter 'FILEDO-1105*'" $otherDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo list';            guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci wildcard path ok';   json = (Claude-CwdPayload "Get-ChildItem 'PLAN/*.md' -Filter 'FILEDO-*'" $otherDir 'PowerShell'); expectExit = 0; expectWarn = $false;                          guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci filter sum allows';  json = (Claude-CwdPayload 'Get-ChildItem src -Recurse -Filter *.go | Measure-Object -Property Length -Sum' $otherDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci measure alias sum';  json = (Claude-CwdPayload 'Get-ChildItem src -Recurse -File | measure Length -Sum' $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard dir /s /ad refuses';     json = (Claude-Payload 'dir /s /ad C:\proj');                                               expectExit = 2; contain = 'filedo list <dir> --type dir --json';    guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard dir /s /a-d refuses';    json = (Claude-Payload 'dir /s /a-d C:\proj');                                              expectExit = 2; contain = 'filedo list <dir> --type file --json';   guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard dir /s /a refuses';      json = (Claude-Payload 'dir /s /a C:\proj');                                                expectExit = 2; contain = 'filedo list <dir> --type all --json';    guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard dir /s /ar allows';      json = (Claude-Payload 'dir /s /ar C:\proj');                                               expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard dir /s /ah allows';      json = (Claude-Payload 'dir /s /ah C:\proj');                                               expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard dir /s /a-h allows';     json = (Claude-Payload 'dir /s /a-h C:\proj');                                              expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard dir /s /a:r allows';     json = (Claude-Payload 'dir /s /a:r C:\proj');                                              expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard dir /s /adh allows';     json = (Claude-Payload 'dir /s /adh C:\proj');                                              expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find maxd1 type d';      json = (Claude-Payload 'find . -maxdepth 1 -type d -name shellext');                       expectExit = 2; contain = 'filedo list <dir> --name <glob> --depth 1 --type dir --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find maxd1 type f';      json = (Claude-Payload 'find . -maxdepth 1 -type f -name "*.go"');                          expectExit = 2; contain = 'filedo list <dir> --name <glob> --depth 1 --type file --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find maxd2 refuses';     json = (Claude-Payload 'find . -maxdepth 2 -name "*.go"');                                  expectExit = 2; contain = 'filedo list <dir> --name <glob> --depth <N> --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find maxd2 type d';      json = (Claude-Payload 'find . -maxdepth 2 -type d -name shellext');                        expectExit = 2; contain = 'filedo list <dir> --name <glob> --depth <N> --type dir --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find type f refuses';    json = (Claude-Payload 'find . -type f -name "*.go"');                                      expectExit = 2; contain = 'filedo list <dir> --name <glob> --type file --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find maxd0 allows';      json = (Claude-Payload 'find . -maxdepth 0 -name "*.go"');                                  expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find -mindepth allows';  json = (Claude-Payload 'find . -mindepth 2 -name "*.go"');                                  expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find -not allows';       json = (Claude-Payload 'find . -name "*.go" -not -name "*_test.go"');                       expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find ! allows';          json = (Claude-Payload 'find . ! -name "*_test.go"');                                       expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find -newer allows';     json = (Claude-Payload 'find . -name "*.go" -newer ref.txt');                               expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find -size allows';      json = (Claude-Payload 'find . -name "*.go" -size +10k');                                   expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find -path allows';      json = (Claude-Payload 'find . -path "./src/*" -name "*.go"');                              expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find -prune -o allows';  json = (Claude-Payload 'find . -path ./temp -prune -o -name "*diskfollow*" -print');        expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find -type l allows';    json = (Claude-Payload 'find . -type l -name "*.go"');                                      expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find multi-root warns non-pilot'; json = (Claude-CwdPayload 'find /p/a /c/b -name "spec-draft*"' $otherDir);         expectExit = 0; expectWarn = $true; contain = 'filedo list';                  guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find pipe -o no bleed';  json = (Claude-Payload 'find . -name "*.go" | sort -o out.txt');                           expectExit = 2; contain = 'filedo list <dir> --name <glob> --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard Get-WinEvent refuses';   json = (Claude-CwdPayload 'Get-WinEvent -LogName Application -MaxEvents 10' $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo query events --log <name>'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard Get-EventLog System';    json = (Claude-CwdPayload 'Get-EventLog -LogName System -Newest 5' $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo query events --log <name>'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard wevtutil qe refuses';    json = (Claude-Payload 'wevtutil qe System /c:5');                                          expectExit = 2; contain = 'filedo query events --log <name>';       guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard Win32_Process refuses';  json = (Claude-CwdPayload 'Get-CimInstance Win32_Process' $otherDir 'PowerShell');          expectExit = 2; contain = 'filedo query processes';                 guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gproc details refuses';  json = (Claude-CwdPayload 'Get-Process | Select-Object Name,Id,Path' $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo query processes';               guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard wmic process refuses';   json = (Claude-Payload 'wmic process get name,commandline');                                expectExit = 2; contain = 'filedo query processes';                 guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard advisory cp stays warn'; json = (Claude-Payload 'cp -r src dst');                                                    expectWarn = $true; contain = 'filedo copy';                          guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'promoted gci plain refuses';   json = (Claude-CwdPayload 'Get-ChildItem src' $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json';                          guard = '1'; pathOverride = $fakeBinWith }
    # Pilot-stage plain one-folder ls / gci (CANONR-0863).
    @{ name = '0863 refuses ls'; json = (Claude-CwdPayload 'ls' $pilotOptInDir 'Bash'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 refuses ls dir'; json = (Claude-CwdPayload 'ls src' $pilotOptInDir 'Bash'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 refuses ls -la dir'; json = (Claude-CwdPayload 'ls -la src/' $pilotOptInDir 'Bash'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 refuses ls -1 -a quoted'; json = (Claude-CwdPayload 'ls -1 -a "C:\my dir"' $pilotOptInDir 'Bash'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 refuses ls .claude'; json = (Claude-CwdPayload 'ls .claude' $pilotOptInDir 'Bash'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 refuses ls after cd'; json = (Claude-CwdPayload 'cd src && ls' $pilotOptInDir 'Bash'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 refuses pwsh -c ls'; json = (Claude-CwdPayload 'pwsh -NoProfile -Command "ls src"' $pilotOptInDir 'Bash'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 refuses gci'; json = (Claude-CwdPayload 'gci' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 refuses gci dir'; json = (Claude-CwdPayload 'Get-ChildItem src' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 refuses gci -LiteralPath'; json = (Claude-CwdPayload 'Get-ChildItem -LiteralPath "C:\my dir"' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 refuses gci -File'; json = (Claude-CwdPayload 'Get-ChildItem src -File' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type file --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 refuses gci -Dir -Path'; json = (Claude-CwdPayload 'gci -Dir -Path src' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type dir --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows ssh SZAMEDIA ls C:/x'; json = (Claude-CwdPayload 'ssh SZAMEDIA ls C:/x' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows adb shell ls /sdcard'; json = (Claude-CwdPayload 'adb shell ls /sdcard' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows adb shell ''cd /sdcard && ls'''; json = (Claude-CwdPayload 'adb shell ''cd /sdcard && ls''' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows wsb exec --id 1 -c ls'; json = (Claude-CwdPayload 'wsb exec --id 1 -c ls' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows pwsh -File tools/windows-stage.ps1 run -Command "gci C:/x"'; json = (Claude-CwdPayload 'pwsh -File tools/windows-stage.ps1 run -Command "gci C:/x"' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows fms-agent run SZAMEDIA ls'; json = (Claude-CwdPayload 'fms-agent run SZAMEDIA ls' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows ls | head -5'; json = (Claude-CwdPayload 'ls | head -5' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci src | Select-Object Name'; json = (Claude-CwdPayload 'gci src | Select-Object Name' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci src | Where-Object Length'; json = (Claude-CwdPayload 'gci src | Where-Object Length' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci src | ForEach-Object Name'; json = (Claude-CwdPayload 'gci src | ForEach-Object Name' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci src | Sort-Object Name'; json = (Claude-CwdPayload 'gci src | Sort-Object Name' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci | Select-String x'; json = (Claude-CwdPayload 'gci | Select-String x' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows ls > out.txt'; json = (Claude-CwdPayload 'ls > out.txt' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows ls 2>/dev/null'; json = (Claude-CwdPayload 'ls 2>/dev/null' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows for f in $(ls src); do echo $f; done'; json = (Claude-CwdPayload 'for f in $(ls src); do echo $f; done' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci Env:'; json = (Claude-CwdPayload 'gci Env:' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci HKLM:\SOFTWARE'; json = (Claude-CwdPayload 'gci HKLM:\SOFTWARE' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci HKCU:\Software'; json = (Claude-CwdPayload 'gci HKCU:\Software' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci Cert:\'; json = (Claude-CwdPayload 'gci Cert:\' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci Alias:'; json = (Claude-CwdPayload 'gci Alias:' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci Function:'; json = (Claude-CwdPayload 'gci Function:' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci Variable:'; json = (Claude-CwdPayload 'gci Variable:' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci WSMan:'; json = (Claude-CwdPayload 'gci WSMan:' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci Registry::HKEY_USERS'; json = (Claude-CwdPayload 'gci Registry::HKEY_USERS' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci Environment::'; json = (Claude-CwdPayload 'gci Environment::' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot refuses ls *.ps1'; json = (Claude-CwdPayload 'ls *.ps1' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot refuses gci src/*'; json = (Claude-CwdPayload 'gci src/*' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot refuses ls a b'; json = (Claude-CwdPayload 'ls a b' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot refuses gci a,b'; json = (Claude-CwdPayload 'gci a,b' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows ls -R src'; json = (Claude-CwdPayload 'ls -R src' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows ls -lt'; json = (Claude-CwdPayload 'ls -lt' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows ls -lS'; json = (Claude-CwdPayload 'ls -lS' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 non-pilot warns ls -d src'; json = (Claude-CwdPayload 'ls -d src' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci -Depth 1'; json = (Claude-CwdPayload 'gci -Depth 1' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci -Exclude x'; json = (Claude-CwdPayload 'gci -Exclude x' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci -Attributes Hidden'; json = (Claude-CwdPayload 'gci -Attributes Hidden' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci -Force'; json = (Claude-CwdPayload 'gci -Force' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci -Hidden'; json = (Claude-CwdPayload 'gci -Hidden' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows gci -Name'; json = (Claude-CwdPayload 'gci -Name' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 non-pilot warns ls notes.txt'; json = (Claude-CwdPayload 'ls notes.txt' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows ls "C:\tmp\bad."'; json = (Claude-CwdPayload 'ls "C:\tmp\bad."' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows ls "C:\tmp\bad "'; json = (Claude-CwdPayload 'ls "C:\tmp\bad "' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows ls /proc'; json = (Claude-CwdPayload 'ls /proc' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows ls $HOME'; json = (Claude-CwdPayload 'ls $HOME' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows git ls-files'; json = (Claude-CwdPayload 'git ls-files' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 allows ls filedo absent'; json = (Claude-CwdPayload 'ls' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinEmpty }
    @{ name = '0865 ls refuses non-pilot'; json = (Claude-CwdPayload 'ls src' $otherDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0863 names MCP list first'; json = (Claude-CwdPayload 'ls src' $pilotOptInDir); expectExit = 2; contain = 'filedo MCP list(path=<dir>, depth=1, type="all")'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard agy deny payload';       json = (Agy-CwdPayload 'du -sh .' $otherDir);                                               expectAgyDeny = $true; contain = 'filedo sizes <dir> --json';       guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    # Proven-unequal and non-FileDO steps never refuse (exit 0).
    @{ name = 'guard allows trailing dot';    json = (Claude-CwdPayload 'Get-ChildItem "C:\tmp\bad." -Recurse' $pilotDir 'PowerShell');  expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows trailing space';  json = (Claude-CwdPayload 'du -sh "C:\tmp\bad "' $pilotDir);                               expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows LastWriteTime';   json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | Select-Object Name,LastWriteTime' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo list'; pathOverride = $fakeBinWith }
    @{ name = 'guard allows CreationTime';    json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | Select-Object Name,CreationTime' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows LastAccessTime';  json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | Select-Object Name,LastAccessTime' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows SetLastWrite';    json = (Claude-CwdPayload '[IO.File]::SetLastWriteTime("a.txt", (Get-Date))' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows mtime assign';    json = (Claude-CwdPayload '(Get-ChildItem src -File | Select-Object -First 1).LastWriteTime = (Get-Date)' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows find -newermt';   json = (Claude-CwdPayload 'find . -name "*.cs" -newermt "2026-12-01"' $pilotDir);          expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows Security log';    json = (Claude-CwdPayload 'Get-WinEvent -LogName Security -MaxEvents 5' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows EventLog Sec';    json = (Claude-CwdPayload 'Get-EventLog Security -Newest 5' $pilotDir 'PowerShell');        expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows wevtutil Sec';    json = (Claude-CwdPayload 'wevtutil qe Security /c:5' $pilotDir);                           expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows HKLM hive';       json = (Claude-CwdPayload 'Get-ChildItem HKLM:\SOFTWARE -Recurse' $pilotDir 'PowerShell');  expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows HKCU hive';       json = (Claude-CwdPayload 'Get-ChildItem HKCU:\Software -Recurse' $pilotDir 'PowerShell');  expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows NTUSER.DAT';      json = (Claude-CwdPayload 'Get-ChildItem C:\Users\u\NTUSER.DAT -Recurse' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows SAM hive';        json = (Claude-CwdPayload 'Get-ChildItem C:\hives\SAM -Recurse' $pilotDir 'PowerShell');    expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows SYSTEM hive';     json = (Claude-CwdPayload 'Get-ChildItem C:\hives\SYSTEM -Recurse' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows SOFTWARE hive';   json = (Claude-CwdPayload 'Get-ChildItem C:\hives\SOFTWARE -Recurse' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows env provider';    json = (Claude-CwdPayload 'Get-ChildItem env: -Filter SZA*' $pilotDir 'PowerShell');        expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows cert provider';   json = (Claude-CwdPayload 'Get-ChildItem cert:\LocalMachine\My -Recurse' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows alias provider';  json = (Claude-CwdPayload 'Get-ChildItem alias: -Recurse' $pilotDir 'PowerShell');          expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows function provider'; json = (Claude-CwdPayload 'Get-ChildItem function: -Recurse' $pilotDir 'PowerShell');     expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows variable provider'; json = (Claude-CwdPayload 'Get-ChildItem variable: -Recurse' $pilotDir 'PowerShell');     expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows wsman provider';  json = (Claude-CwdPayload 'Get-ChildItem wsman: -Recurse' $pilotDir 'PowerShell');          expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows Environment::';   json = (Claude-CwdPayload 'Get-ChildItem Microsoft.PowerShell.Core\Environment:: -Recurse' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard refuses $env: walk';     json = (Claude-CwdPayload 'Get-ChildItem $env:TEMP -Recurse' $pilotDir 'PowerShell');       expectExit = 2; contain = 'filedo list <dir> --type all --json'; pathOverride = $fakeBinWith }
    @{ name = 'guard allows Get-VM';          json = (Claude-CwdPayload 'Get-VM' $pilotDir 'PowerShell');                                 expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows pipe search';     json = (Claude-CwdPayload 'git log | grep foo' $pilotDir);                                  expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows gci|Select-Str';  json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | Select-String foo' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows query past';      json = (Claude-CwdPayload 'filedo query past processes --json' $pilotDir);                  expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows filedo absent';   json = (Claude-CwdPayload 'du -sh .' $pilotDir);                                             expectExit = 0; expectWarn = $false; pathOverride = $fakeBinEmpty }
    @{ name = 'guard allows fallback env';    json = (Claude-CwdPayload 'du -sh .' $pilotDir);                                             expectWarn = $true; contain = 'filedo sizes'; fallback = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard allows fallback cmt';    json = (Claude-CwdPayload 'du -sh . # filedo: refused exit 12' $pilotDir);                  expectWarn = $true; contain = 'filedo sizes'; pathOverride = $fakeBinWith }
    @{ name = 'guard allows same-cmd ||';     json = (Claude-CwdPayload 'filedo sizes . --json || du -sh .' $pilotDir);                   expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    # Per-project pilot switch, robot env, and global off switches.
    @{ name = 'pilot subdir refuses';         json = (Claude-CwdPayload 'du -sh .' $pilotSub);                                             expectExit = 2; contain = 'filedo sizes <dir> --json'; pathOverride = $fakeBinWith }
    @{ name = 'non-pilot repo only warns';    json = (Claude-CwdPayload 'du -sh .' $otherDir);                                             expectWarn = $true; contain = 'filedo sizes'; pathOverride = $fakeBinWith }
    @{ name = 'robot pass pilot refuses';     json = (Claude-CwdPayload 'du -sh .' $pilotDir);                                             expectExit = 2; contain = 'filedo sizes <dir> --json'; ticketSource = 'robot'; pathOverride = $fakeBinWith }
    @{ name = 'SZA_OWN_PROGRAMS_GUARD=0 off'; json = (Claude-CwdPayload 'du -sh .' $pilotDir);                                             expectWarn = $true; contain = 'filedo sizes'; guard = '0'; pathOverride = $fakeBinWith }
    @{ name = 'SZA_OWN_PROGRAMS_GUARD=off';   json = (Claude-CwdPayload 'du -sh .' $pilotDir);                                             expectWarn = $true; contain = 'filedo sizes'; guard = 'off'; pathOverride = $fakeBinWith }
    @{ name = 'SZA_OWN_PROGRAMS_GUARD=false'; json = (Claude-CwdPayload 'du -sh .' $pilotDir);                                             expectWarn = $true; contain = 'filedo sizes'; guard = 'false'; pathOverride = $fakeBinWith }
    @{ name = 'SZA_OWN_PROGRAMS_GUARD=on';    json = (Claude-CwdPayload 'du -sh .' $otherDir);                                             expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = 'on'; pathOverride = $fakeBinWith }
    @{ name = 'SZA_OWN_PROGRAMS_GUARD=true';  json = (Claude-CwdPayload 'du -sh .' $otherDir);                                             expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = 'true'; pathOverride = $fakeBinWith }
    @{ name = 'SZA_NO_OWN_PROGRAMS_GUARD=1';  json = (Claude-CwdPayload 'du -sh .' $pilotDir);                                             expectWarn = $true; contain = 'filedo sizes'; noGuard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'inline fallback env allows';   json = (Claude-CwdPayload 'SZA_OWN_PROGRAMS_FALLBACK=refused du -sh .' $pilotDir);           expectWarn = $true; contain = 'filedo sizes'; pathOverride = $fakeBinWith }
    @{ name = 'bare inline marker refused';   json = (Claude-CwdPayload 'SZA_OWN_PROGRAMS_FALLBACK=1 du -sh .' $pilotDir);                 expectExit = 2; contain = 'no-command|refused|not-running'; pathOverride = $fakeBinWith }
    @{ name = 'bare comment marker refused';  json = (Claude-CwdPayload 'du -sh . # filedo:' $pilotDir);                                   expectExit = 2; contain = 'a bare marker is refused'; pathOverride = $fakeBinWith }
    @{ name = 'no-command comment allows';    json = (Claude-CwdPayload 'du -sh . # filedo: no-command' $pilotDir);                        expectWarn = $true; contain = 'filedo sizes'; pathOverride = $fakeBinWith }
    @{ name = 'not-running comment allows';   json = (Claude-CwdPayload 'du -sh . # filedo: not-running' $pilotDir);                       expectWarn = $true; contain = 'filedo sizes'; pathOverride = $fakeBinWith }
    @{ name = 'SZA_HOOKS_OFF=1 disables all'; json = (Claude-CwdPayload 'du -sh .' $pilotDir);                                             expectExit = 0; expectWarn = $false; hooksOff = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nudge off keeps active guard'; json = (Claude-CwdPayload 'du -sh .' $pilotDir);                                             expectExit = 2; contain = 'filedo sizes <dir> --json'; envOff = '1'; pathOverride = $fakeBinWith }
    # User-scope fallback of the two guard switches (CANONR-0842).
    @{ name = 'user-scope GUARD=1 refuses';   json = (Claude-CwdPayload 'du -sh .' $otherDir);                                             expectExit = 2; contain = 'filedo sizes <dir> --json'; userScope = $userGuardOn; pathOverride = $fakeBinWith }
    @{ name = 'process 0 beats user 1';       json = (Claude-CwdPayload 'du -sh .' $otherDir);                                             expectWarn = $true; contain = 'filedo sizes'; guard = '0'; userScope = $userGuardOn; pathOverride = $fakeBinWith }
    @{ name = 'user-scope GUARD=0 off';       json = (Claude-CwdPayload 'du -sh .' $pilotDir);                                             expectWarn = $true; contain = 'filedo sizes'; userScope = $userGuardZero; pathOverride = $fakeBinWith }
    @{ name = 'user-scope NO_GUARD=1 off';    json = (Claude-CwdPayload 'du -sh .' $pilotDir);                                             expectWarn = $true; contain = 'filedo sizes'; userScope = $userNoGuard; pathOverride = $fakeBinWith }
    # FILEDO-0946 batch families (CANONR-0831): advisory reminders, exclusions, and file_holders guard.
    @{ name = '0946 Start-Job warns';         json = (Claude-CwdPayload 'Start-Job { 1 }' $otherDir 'PowerShell');                         expectWarn = $true;  contain = 'filedo run';          agy = $false }
    @{ name = '0946 Start-Process -Wait';     json = (Claude-CwdPayload 'Start-Process tool.exe -Wait' $otherDir 'PowerShell');            expectWarn = $true;  contain = 'filedo run';          agy = $false }
    @{ name = '0946 Start-Process RunAs ok';  json = (Claude-CwdPayload 'Start-Process pwsh -Verb RunAs -Wait' $otherDir 'PowerShell');    expectWarn = $false; contain = '';                    agy = $false }
    @{ name = '0946 gnu timeout warns';       json = (Claude-Payload 'timeout 30s make test');                                             expectWarn = $true;  contain = 'filedo run';          agy = $false }
    @{ name = '0946 filedo run silent';       json = (Claude-Payload 'filedo run --timeout 30s --json -- make test');                      expectWarn = $false; contain = '';                    agy = $false }
    @{ name = '0946 Stop-Process warns';      json = (Claude-CwdPayload 'Stop-Process -Id 1234' $otherDir 'PowerShell');                   expectWarn = $true;  contain = 'filedo process stop'; agy = $false }
    @{ name = '0946 taskkill warns';          json = (Claude-Payload 'taskkill /pid 1234 /f');                                             expectWarn = $true;  contain = 'filedo process stop'; agy = $false }
    @{ name = '0946 filedo process silent';   json = (Claude-Payload 'filedo process stop --pid 1234 --json');                             expectWarn = $false; contain = '';                    agy = $false }
    @{ name = '0946 jq warns';                json = (Claude-Payload "jq '.version' package.json");                                        expectWarn = $true;  contain = 'filedo data';         agy = $false }
    @{ name = '0946 Add-Content jsonl warns'; json = (Claude-CwdPayload 'Add-Content log.jsonl "{}"' $otherDir 'PowerShell');              expectWarn = $true;  contain = 'filedo data';         agy = $false }
    @{ name = '0946 filedo data silent';      json = (Claude-Payload 'filedo data get package.json version --json');                       expectWarn = $false; contain = '';                    agy = $false }
    @{ name = '0946 guard handle refuses';    json = (Claude-CwdPayload 'handle.exe app.log' $pilotDir);                                   expectExit = 2; contain = 'filedo holders <file|folder>'; pathOverride = $fakeBinWith }
    @{ name = '0946 guard openfiles refuses'; json = (Claude-CwdPayload 'openfiles /query' $pilotDir);                                     expectExit = 2; contain = 'filedo holders <file|folder>'; pathOverride = $fakeBinWith }
    @{ name = '0946 handle warns non-guard';  json = (Claude-CwdPayload 'handle.exe app.log' $otherDir);                                   expectWarn = $true;  contain = 'filedo holders';      pathOverride = $fakeBinWith }
    @{ name = '0946 handle absent filedo ok'; json = (Claude-CwdPayload 'handle.exe app.log' $pilotDir);                                   expectExit = 0; expectWarn = $false;                  pathOverride = $fakeBinEmpty }
    @{ name = '0946 filedo holders silent';   json = (Claude-CwdPayload 'filedo holders app.log --json' $pilotDir);                        expectExit = 0; expectWarn = $false;                  pathOverride = $fakeBinWith }
    @{ name = '0946 Unblock-File warns';      json = (Claude-CwdPayload 'Unblock-File app.zip' $otherDir 'PowerShell');                    expectWarn = $true;  contain = 'filedo unblock';      agy = $false }
    @{ name = '0946 mklink warns';            json = (Claude-Payload 'mklink /J dst src');                                                 expectWarn = $true;  contain = 'filedo unblock|link|prune'; agy = $false }
    @{ name = '0946 New-Item Junction warns'; json = (Claude-CwdPayload 'New-Item -ItemType Junction -Path a -Target b' $otherDir 'PowerShell'); expectWarn = $true; contain = 'filedo unblock|link|prune'; agy = $false }
    @{ name = '0946 find mtime delete warns'; json = (Claude-CwdPayload 'find logs -mtime +7 -delete' $pilotDir);                          expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = '0946 Get-Service warns';       json = (Claude-CwdPayload 'Get-Service wuauserv' $pilotDir 'PowerShell');                    expectExit = 0; expectWarn = $true; contain = 'filedo query'; pathOverride = $fakeBinWith }
    @{ name = '0946 sc query warns';          json = (Claude-Payload 'sc query wuauserv');                                                 expectWarn = $true;  contain = 'filedo query';        agy = $false }
    @{ name = '0946 schtasks /query warns';   json = (Claude-Payload 'schtasks /query /fo list');                                          expectWarn = $true;  contain = 'filedo query';        agy = $false }
    @{ name = '1427 schtasks /create warns';  json = (Claude-Payload 'schtasks /create /tn Demo /tr a.exe /sc daily');                     expectWarn = $true;  contain = 'filedo task show|register|remove'; agy = $false }
    @{ name = '1427 Register-ScheduledTask';  json = (Claude-CwdPayload 'Register-ScheduledTask -TaskName Demo -Action $a' $otherDir 'PowerShell'); expectWarn = $true; contain = 'filedo task show|register|remove'; agy = $false }
    @{ name = '1427 attrib warns';            json = (Claude-Payload 'attrib +r a.txt');                                                   expectWarn = $true;  contain = 'touch|attrib';        agy = $false }
    @{ name = '1427 touch warns';             json = (Claude-Payload 'touch a.txt');                                                       expectWarn = $true;  contain = 'touch|attrib';        agy = $false }
    @{ name = '1427 ping warns';              json = (Claude-Payload 'ping HW11');                                                         expectWarn = $true;  contain = 'filedo ping <host>';  agy = $false }
    @{ name = '0946 winget list warns';       json = (Claude-Payload 'winget list');                                                       expectWarn = $true;  contain = 'filedo query';        agy = $false }
    @{ name = '0946 where.exe warns';         json = (Claude-Payload 'where.exe git');                                                     expectWarn = $true;  contain = 'filedo query';        agy = $false }
    @{ name = '0946 ps where alias silent';   json = (Claude-CwdPayload 'Get-Item . | where { $_.Exists }' $otherDir 'PowerShell');        expectWarn = $false; contain = '';                    agy = $false }
    @{ name = '0946 reg query key warns';     json = (Claude-Payload 'reg query HKCU\Software\Demo');                                      expectWarn = $true;  contain = 'filedo query';        agy = $false }
    @{ name = '0946 reg query SAM silent';    json = (Claude-Payload 'reg query HKLM\SAM');                                                expectWarn = $false; contain = '';                    agy = $false }
    @{ name = '0946 netstat warns';           json = (Claude-Payload 'netstat -ano');                                                      expectWarn = $true;  contain = 'filedo query ports';  agy = $false }
    @{ name = '0946 nslookup warns';          json = (Claude-Payload 'nslookup example.com');                                              expectWarn = $true;  contain = 'filedo query ports';  agy = $false }
    @{ name = '0946 curl -o warns';           json = (Claude-Payload 'curl -o out.zip https://example.com/a.zip');                         expectWarn = $true;  contain = 'filedo fetch';        agy = $false }
    @{ name = '0946 curl api silent';         json = (Claude-Payload 'curl https://example.com/api');                                      expectWarn = $false; contain = '';                    agy = $false }
    @{ name = '0946 filedo query ports ok';   json = (Claude-Payload 'filedo query ports --listen --json');                                expectWarn = $false; contain = '';                    agy = $false }
    @{ name = '0946 tail -f warns';           json = (Claude-Payload 'tail -f app.log');                                                   expectWarn = $true;  contain = 'filedo tail';         agy = $false }
    @{ name = '0946 Get-Content -Wait warns'; json = (Claude-CwdPayload 'Get-Content app.log -Wait' $otherDir 'PowerShell');               expectWarn = $true;  contain = 'filedo tail';         agy = $false }
    @{ name = '0946 FileSystemWatcher warns'; json = (Claude-CwdPayload 'New-Object IO.FileSystemWatcher' $otherDir 'PowerShell');         expectWarn = $true;  contain = 'filedo watch';        agy = $false }
    @{ name = '0946 rg FileSystemWatcher ok'; json = (Claude-Payload 'rg FileSystemWatcher src/');                                         expectWarn = $true;  contain = 'filedo find-text'; agy = $false }
    @{ name = '0946 filedo lock silent';      json = (Claude-Payload 'filedo lock acquire a.lock --json');                                 expectWarn = $false; contain = '';                    agy = $false }
    # Pilot-stage guard rules (CANONR-0846): opt-in via ownProgramsGuardPilot:true while guard is active.
    @{ name = 'pilot bare refuses opt-in';    json = (Claude-CwdPayload 'pilot-bare-cmd a' $pilotOptInDir);                                 expectExit = 2; contain = 'filedo pilot-bare --json'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot bare subdir refuses';    json = (Claude-CwdPayload 'pilot-bare-cmd a' $pilotOptInSub);                                 expectExit = 2; contain = 'filedo pilot-bare --json'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot bare warns non-pilot';   json = (Claude-CwdPayload 'pilot-bare-cmd a' $pilotDir);                                      expectWarn = $true; contain = 'filedo pilot-bare';      envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot bare warns global on';   json = (Claude-CwdPayload 'pilot-bare-cmd a' $otherDir);                                      expectWarn = $true; contain = 'filedo pilot-bare';      guard = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot-only global on refuses'; json = (Claude-CwdPayload 'pilot-bare-cmd a' $pilotOnlyDir);                                  expectExit = 2; contain = 'filedo pilot-bare --json'; guard = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot-only env unset warns';   json = (Claude-CwdPayload 'pilot-bare-cmd a' $pilotOnlyDir);                                  expectWarn = $true; contain = 'filedo pilot-bare';      envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot non-bool fails closed';  json = (Claude-CwdPayload 'pilot-bare-cmd a' $pilotBadTypeDir);                               expectWarn = $true; contain = 'filedo pilot-bare';      guard = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot rule refuses opt-in';    json = (Claude-CwdPayload 'pilot-rule-cmd x' $pilotOptInDir);                                 expectExit = 2; contain = 'filedo pilot-rule --json'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot rule warns non-pilot';   json = (Claude-CwdPayload 'pilot-rule-cmd x' $otherDir);                                      expectWarn = $true; contain = 'filedo pilot-rule';      guard = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot excl silent opt-in';     json = (Claude-CwdPayload 'pilot-rule-cmd --skip x' $pilotOptInDir);                          expectExit = 0; expectWarn = $false;                    envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot excl silent non-pilot';  json = (Claude-CwdPayload 'pilot-rule-cmd --skip x' $otherDir);                               expectExit = 0; expectWarn = $false;                    guard = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot fam enforced rule ref';  json = (Claude-CwdPayload 'pilot-rule-cmd --enforced x' $otherDir);                           expectExit = 2; contain = 'filedo pilot-rule --enforced --json'; guard = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'mixed pilot rule opt-in ref';  json = (Claude-CwdPayload 'mix-cmd --pilot' $pilotOptInDir);                                  expectExit = 2; contain = 'filedo mix --pilot --json'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'mixed pilot rule warns other'; json = (Claude-CwdPayload 'mix-cmd --pilot' $otherDir);                                       expectWarn = $true; contain = 'filedo mix';             guard = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'mixed enforced rule refuses';  json = (Claude-CwdPayload 'mix-cmd --std' $otherDir);                                         expectExit = 2; contain = 'filedo mix --json';        guard = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'mixed unknown stage warns';    json = (Claude-CwdPayload 'mix-cmd --typo' $pilotOptInDir);                                   expectWarn = $true; contain = 'filedo mix';             envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot extra warns non-pilot';  json = (Claude-CwdPayload 'pilot-extra-cmd a' $otherDir);                                     expectWarn = $true; contain = 'filedo extra';           guard = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot extra refuses opt-in';   json = (Claude-CwdPayload 'pilot-extra-cmd a' $pilotOptInDir);                                expectExit = 2; contain = 'filedo extra --json';    guard = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot GUARD=0 turns off';      json = (Claude-CwdPayload 'pilot-bare-cmd a' $pilotOptInDir);                                 expectWarn = $true; contain = 'filedo pilot-bare';      guard = '0'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot NO_GUARD=1 turns off';   json = (Claude-CwdPayload 'pilot-bare-cmd a' $pilotOptInDir);                                 expectWarn = $true; contain = 'filedo pilot-bare';      noGuard = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot HOOKS_OFF=1 disables';   json = (Claude-CwdPayload 'pilot-bare-cmd a' $pilotOptInDir);                                 expectExit = 0; expectWarn = $false;                    hooksOff = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot filedo absent silent';   json = (Claude-CwdPayload 'pilot-bare-cmd a' $pilotOptInDir);                                 expectExit = 0; expectWarn = $false;                    guard = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinEmpty }
    @{ name = 'pilot fallback env allows';    json = (Claude-CwdPayload 'pilot-bare-cmd a' $pilotOptInDir);                                 expectWarn = $true; contain = 'filedo pilot-bare';      guard = '1'; fallback = '1'; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot user-scope GUARD=1 ref'; json = (Claude-CwdPayload 'pilot-bare-cmd a' $pilotOnlyDir);                                  expectExit = 2; contain = 'filedo pilot-bare --json'; userScope = $userGuardOn; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    @{ name = 'pilot user-scope non-pilot';   json = (Claude-CwdPayload 'pilot-bare-cmd a' $otherDir);                                      expectWarn = $true; contain = 'filedo pilot-bare';      userScope = $userGuardOn; envFamilies = $pilotFamilies; pathOverride = $fakeBinWith }
    # Copy family pilot-stage guard rules (CANONR-0847): refuse proven-equal forms in pilot only; pass all others.
    @{ name = 'copy pilot cp refuses';        json = (Claude-CwdPayload 'cp a.txt b.txt' $pilotOptInDir);                                   expectExit = 2; contain = 'filedo copy <src> <dst> replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot cp -f refuses';     json = (Claude-CwdPayload 'cp -f a.txt b.txt' $pilotOptInDir);                                expectExit = 2; contain = 'filedo copy <src> <dst> replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot cp -n refuses';     json = (Claude-CwdPayload 'cp -n a.txt b.txt' $pilotOptInDir);                                expectExit = 2; contain = 'filedo copy <src> <dst> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot cp --no-clobber';   json = (Claude-CwdPayload 'cp --no-clobber a.txt b.txt' $pilotOptInDir);                      expectExit = 2; contain = 'filedo copy <src> <dst> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot cp wildcard';       json = (Claude-CwdPayload 'cp src/*.txt dst/' $pilotOptInDir);                                expectExit = 2; contain = 'filedo copy <src> <dst> replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot xcopy /e';          json = (Claude-CwdPayload 'xcopy /e /i /q C:\src C:\dst' $pilotOptInDir);                     expectExit = 2; contain = 'filedo copy <src> <dst> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot xcopy /e /y';       json = (Claude-CwdPayload 'xcopy /e /i /y /q C:\src C:\dst' $pilotOptInDir);                  expectExit = 2; contain = 'filedo copy <src> <dst> replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot xcopy /e /s /y';    json = (Claude-CwdPayload 'xcopy /e /s /i /y C:\src C:\dst' $pilotOptInDir);                  expectExit = 2; contain = 'filedo copy <src> <dst> replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot xcopy /s';          json = (Claude-CwdPayload 'xcopy /s /i /q C:\src C:\dst' $pilotOptInDir);                     expectExit = 2; contain = 'filedo copy <src> <dst> --no-keep-empty-dirs --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot xcopy /s /y';       json = (Claude-CwdPayload 'xcopy /s /i /y /q C:\src C:\dst' $pilotOptInDir);                  expectExit = 2; contain = 'filedo copy <src> <dst> replace --no-keep-empty-dirs --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot robocopy /e';       json = (Claude-CwdPayload 'robocopy C:\src C:\dst /e' $pilotOptInDir);                        expectExit = 2; contain = 'filedo copy <src> <dst> replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot robocopy /e quiet'; json = (Claude-CwdPayload 'robocopy C:\src C:\dst /e /njh /njs /nfl /ndl /np' $pilotOptInDir); expectExit = 2; contain = 'filedo copy <src> <dst> replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot robocopy /s';       json = (Claude-CwdPayload 'robocopy C:\src C:\dst /s' $pilotOptInDir);                        expectExit = 2; contain = 'filedo copy <src> <dst> replace --no-keep-empty-dirs --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot Copy-Item';         json = (Claude-CwdPayload 'Copy-Item a.txt b.txt' $pilotOptInDir 'PowerShell');               expectExit = 2; contain = 'filedo copy <src> <dst> replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot Copy-Item wild';    json = (Claude-CwdPayload 'Copy-Item -Path src\*.txt -Destination dst -Force' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo copy <src> <dst> replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot Copy-Item $env:';   json = (Claude-CwdPayload 'Copy-Item $env:TEMP\a.txt $env:TEMP\b.txt' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo copy <src> <dst> replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pilot agy cp deny';       json = (Agy-CwdPayload 'cp a.txt b.txt' $pilotOptInDir);                                      expectAgyDeny = $true; contain = 'filedo copy <src> <dst> replace --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = 'copy non-pilot cp ref';      json = (Claude-CwdPayload 'cp a.txt b.txt' $otherDir);                                        expectExit = 2; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy non-pilot robocopy ref'; json = (Claude-CwdPayload 'robocopy C:\src C:\dst /e' $otherDir);                             expectExit = 2; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy non-pilot Copy-Item ref'; json = (Claude-CwdPayload 'Copy-Item a.txt b.txt' $otherDir 'PowerShell');                    expectExit = 2; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass cp -r';              json = (Claude-CwdPayload 'cp -r src dst' $pilotOptInDir);                                    expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass cp -rf';             json = (Claude-CwdPayload 'cp -rf src dst' $pilotOptInDir);                                   expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass cp -p';              json = (Claude-CwdPayload 'cp -p a.txt b.txt' $pilotOptInDir);                                expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass cp -a';              json = (Claude-CwdPayload 'cp -a src dst' $pilotOptInDir);                                    expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass cp -u';              json = (Claude-CwdPayload 'cp -u a.txt b.txt' $pilotOptInDir);                                expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass cp --parents';       json = (Claude-CwdPayload 'cp --parents a/b dst' $pilotOptInDir);                             expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass trailing dot';       json = (Claude-CwdPayload 'cp "C:\tmp\bad." dst' $pilotOptInDir);                             expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass trailing space';     json = (Claude-CwdPayload 'cp "C:\tmp\bad " dst' $pilotOptInDir);                             expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass sub-second mtime';   json = (Claude-CwdPayload 'cp a.txt b.txt # sub-second mtime' $pilotOptInDir);                expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass xcopy /d';           json = (Claude-CwdPayload 'xcopy /e /i /d C:\src C:\dst' $pilotOptInDir);                     expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass xcopy /exclude';     json = (Claude-CwdPayload 'xcopy /e /i /exclude:list.txt C:\src C:\dst' $pilotOptInDir);      expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass xcopy plain';        json = (Claude-CwdPayload 'xcopy a.txt b.txt' $pilotOptInDir);                                expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass robocopy /mir';      json = (Claude-CwdPayload 'robocopy C:\src C:\dst /mir' $pilotOptInDir);                      expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass robocopy /xf';       json = (Claude-CwdPayload 'robocopy C:\src C:\dst /e /xf *.tmp' $pilotOptInDir);              expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass robocopy /xo';       json = (Claude-CwdPayload 'robocopy C:\src C:\dst /e /xo' $pilotOptInDir);                    expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass robocopy pos glob';  json = (Claude-CwdPayload 'robocopy C:\src C:\dst *.txt /e' $pilotOptInDir);                  expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass robocopy /mov';      json = (Claude-CwdPayload 'robocopy C:\src C:\dst /mov' $pilotOptInDir);                      expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass Copy-Item -Recurse'; json = (Claude-CwdPayload 'Copy-Item src dst -Recurse' $pilotOptInDir 'PowerShell');          expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass Copy-Item -Filter';  json = (Claude-CwdPayload 'Copy-Item src dst -Filter *.txt' $pilotOptInDir 'PowerShell');     expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass Copy-Item -Include'; json = (Claude-CwdPayload 'Copy-Item src dst -Include *.txt' $pilotOptInDir 'PowerShell');    expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass Copy-Item -Exclude'; json = (Claude-CwdPayload 'Copy-Item src dst -Exclude *.tmp' $pilotOptInDir 'PowerShell');    expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass Copy-Item -FromSes'; json = (Claude-CwdPayload 'Copy-Item -FromSession $s C:\a.log -Destination .' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass Copy-Item Env:';     json = (Claude-CwdPayload 'Copy-Item Env:PATH Env:PATH2' $pilotOptInDir 'PowerShell');        expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass Copy-Item HKCU:';    json = (Claude-CwdPayload 'Copy-Item HKCU:\Software\A HKCU:\Software\B' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass Copy-Item -WhatIf';  json = (Claude-CwdPayload 'Copy-Item a.txt b.txt -WhatIf' $pilotOptInDir 'PowerShell');       expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass stage -Command';     json = (Claude-CwdPayload 'pwsh -NoProfile -File tools/harness/devices/windows-stage.ps1 run -Command "cp a.txt b.txt"' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass ssh remote';         json = (Claude-CwdPayload 'ssh STAGING "cp a.txt b.txt"' $pilotOptInDir);                     expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass adb shell';          json = (Claude-CwdPayload 'adb shell "cp a.txt b.txt"' $pilotOptInDir);                       expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'copy pass filedo absent';      json = (Claude-CwdPayload 'cp a.txt b.txt' $pilotOptInDir);                                   expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinEmpty }
    @{ name = 'copy pass GUARD=0 off';        json = (Claude-CwdPayload 'cp a.txt b.txt' $pilotOptInDir);                                   expectExit = 0; expectWarn = $true; contain = 'filedo copy'; guard = '0'; pathOverride = $fakeBinWith }
    # Delete/move family pilot-stage guard rules (CANONR-0848): refuse proven-equal forms in pilot only; pass all others.
    @{ name = 'dm pilot rm file refuses';     json = (Claude-CwdPayload 'rm a.txt' $pilotOptInDir);                                         expectExit = 2; contain = 'filedo delete <target>.. --permanent --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot rm -r refuses';       json = (Claude-CwdPayload 'rm -r build' $pilotOptInDir);                                      expectExit = 2; contain = 'filedo delete <target>.. --permanent --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot rm --recursive ref';  json = (Claude-CwdPayload 'rm --recursive "dir with spaces"' $pilotOptInDir);                expectExit = 2; contain = 'filedo delete <target>.. --permanent --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot rmdir /s /q refuses'; json = (Claude-CwdPayload 'rmdir /s /q out' $pilotOptInDir);                                  expectExit = 2; contain = 'filedo delete <target>.. --permanent --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot Remove-Item -R -F';   json = (Claude-CwdPayload 'Remove-Item out -Recurse -Force' $pilotOptInDir 'PowerShell');    expectExit = 2; contain = 'filedo delete <target>.. --permanent --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot RI $env:TEMP child';  json = (Claude-CwdPayload 'Remove-Item $env:TEMP\sub -Recurse -Force' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo delete <target>.. --permanent --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot mv refuses replace';  json = (Claude-CwdPayload 'mv a.txt b.txt' $pilotOptInDir);                                   expectExit = 2; contain = 'filedo move <src>.. <dst> --replace --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot mv -f refuses';       json = (Claude-CwdPayload 'mv -f "a b.txt" "c d.txt"' $pilotOptInDir);                        expectExit = 2; contain = 'filedo move <src>.. <dst> --replace --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot mv wildcard refuses'; json = (Claude-CwdPayload 'mv src/*.txt dst/' $pilotOptInDir);                                expectExit = 2; contain = 'filedo move <src>.. <dst> --replace --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot mv -n keeps';         json = (Claude-CwdPayload 'mv -n a.txt dst/' $pilotOptInDir);                                 expectExit = 2; contain = 'filedo move <src>.. <dst> --on-conflict keep --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot mv --no-clobber';     json = (Claude-CwdPayload 'mv --no-clobber a.txt dst/' $pilotOptInDir);                       expectExit = 2; contain = 'filedo move <src>.. <dst> --on-conflict keep --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot move /y refuses';     json = (Claude-CwdPayload 'move /y a.txt dst' $pilotOptInDir);                                expectExit = 2; contain = 'filedo move <src>.. <dst> --replace --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot move -Force refuses'; json = (Claude-CwdPayload 'move a.txt b.txt -Force' $pilotOptInDir 'PowerShell');             expectExit = 2; contain = 'filedo move <src>.. <dst> --replace --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot Move-Item refuses';   json = (Claude-CwdPayload 'Move-Item a.txt b.txt' $pilotOptInDir 'PowerShell');               expectExit = 2; contain = 'filedo move <src>.. <dst> --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot Move-Item -Force';    json = (Claude-CwdPayload 'Move-Item -LiteralPath a.txt -Destination dst -Force' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo move <src>.. <dst> --replace --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pilot agy mv deny';         json = (Agy-CwdPayload 'mv a.txt b.txt' $pilotOptInDir);                                      expectAgyDeny = $true; contain = 'filedo move <src>.. <dst> --replace --yes --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = 'dm non-pilot rm refuses';        json = (Claude-CwdPayload 'rm a.txt' $otherDir);                                              expectExit = 2; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm non-pilot mv refuses';        json = (Claude-CwdPayload 'mv a.txt b.txt' $otherDir);                                        expectExit = 2; expectWarn = $true; contain = 'filedo move'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm non-pilot Move-Item refuses'; json = (Claude-CwdPayload 'Move-Item a.txt b.txt' $otherDir 'PowerShell');                    expectExit = 2; expectWarn = $true; contain = 'filedo move'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass git rm silent';        json = (Claude-CwdPayload 'git rm foo.txt' $pilotOptInDir);                                   expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass git mv silent';        json = (Claude-CwdPayload 'git mv a.txt b.txt' $pilotOptInDir);                               expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass rm -f';                json = (Claude-CwdPayload 'rm -f missing.txt' $pilotOptInDir);                                expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass rm -rf';               json = (Claude-CwdPayload 'rm -rf tmp' $pilotOptInDir);                                       expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass rm -i';                json = (Claude-CwdPayload 'rm -i a.txt' $pilotOptInDir);                                      expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass rm --force';           json = (Claude-CwdPayload 'rm --force a.txt' $pilotOptInDir);                                 expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass del missing/RO';       json = (Claude-CwdPayload 'del a.txt' $pilotOptInDir);                                        expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass del /f /q';            json = (Claude-CwdPayload 'del /f /q a.txt' $pilotOptInDir);                                  expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass erase';                json = (Claude-CwdPayload 'erase a.txt' $pilotOptInDir);                                      expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass rmdir plain';          json = (Claude-CwdPayload 'rmdir junc' $pilotOptInDir);                                       expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass rmdir /s no /q';       json = (Claude-CwdPayload 'rmdir /s out' $pilotOptInDir);                                     expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass RI no -Force';         json = (Claude-CwdPayload 'Remove-Item out -Recurse' $pilotOptInDir 'PowerShell');            expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass RI no -Recurse';       json = (Claude-CwdPayload 'Remove-Item a.txt -Force' $pilotOptInDir 'PowerShell');            expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass RI -ErrorAction';      json = (Claude-CwdPayload 'Remove-Item out -Recurse -Force -ErrorAction SilentlyContinue' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass RI wildcard';          json = (Claude-CwdPayload 'Remove-Item *.tmp -Recurse -Force' $pilotOptInDir 'PowerShell');   expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass RI -WhatIf';           json = (Claude-CwdPayload 'Remove-Item out -Recurse -Force -WhatIf' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass mv -u';                json = (Claude-CwdPayload 'mv -u a.txt dst/' $pilotOptInDir);                                 expectExit = 0; expectWarn = $true; contain = 'filedo move'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass mv -t';                json = (Claude-CwdPayload 'mv -t dst a.txt' $pilotOptInDir);                                  expectExit = 0; expectWarn = $true; contain = 'filedo move'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass move plain';           json = (Claude-CwdPayload 'move a.txt dst' $pilotOptInDir);                                   expectExit = 0; expectWarn = $true; contain = 'filedo move'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass move /-y';             json = (Claude-CwdPayload 'move /-y a.txt dst' $pilotOptInDir);                               expectExit = 0; expectWarn = $true; contain = 'filedo move'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass ren bare name';        json = (Claude-CwdPayload 'ren path\a.txt b.txt' $pilotOptInDir);                             expectExit = 0; expectWarn = $true; contain = 'filedo move'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass Rename-Item';          json = (Claude-CwdPayload 'Rename-Item path\a.txt b.txt' $pilotOptInDir 'PowerShell');        expectExit = 0; expectWarn = $true; contain = 'filedo move'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass Move-Item -WhatIf';    json = (Claude-CwdPayload 'Move-Item a.txt b.txt -WhatIf' $pilotOptInDir 'PowerShell');       expectExit = 0; expectWarn = $true; contain = 'filedo move'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass Move-Item -Filter';    json = (Claude-CwdPayload 'Move-Item src dst -Filter *.txt' $pilotOptInDir 'PowerShell');     expectExit = 0; expectWarn = $true; contain = 'filedo move'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass root C:\ silent';      json = (Claude-CwdPayload 'Remove-Item C:\ -Recurse -Force' $pilotOptInDir 'PowerShell');    expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass root P:\ silent';      json = (Claude-CwdPayload 'rmdir /s /q P:\' $pilotOptInDir);                                  expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass root / silent';        json = (Claude-CwdPayload 'rm -r /' $pilotOptInDir);                                          expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass C:\Windows silent';    json = (Claude-CwdPayload 'Remove-Item C:\Windows -Recurse -Force' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass %TEMP% root silent';   json = (Claude-CwdPayload 'rmdir /s /q %TEMP%' $pilotOptInDir);                               expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass $env:TEMP silent';     json = (Claude-CwdPayload 'Remove-Item $env:TEMP -Recurse -Force' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass /tmp root silent';     json = (Claude-CwdPayload 'rm -r /tmp' $pilotOptInDir);                                       expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass USERPROFILE silent';   json = (Claude-CwdPayload 'Remove-Item $env:USERPROFILE -Recurse -Force' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass Program Files silent'; json = (Claude-CwdPayload 'Move-Item "C:\Program Files\Demo" dst' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass $RECYCLE.BIN silent';  json = (Claude-CwdPayload 'rmdir /s /q P:\$RECYCLE.BIN' $pilotOptInDir);                      expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass dot root silent';      json = (Claude-CwdPayload 'rm -r .' $pilotOptInDir);                                          expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass Env: PSDrive silent';  json = (Claude-CwdPayload 'Remove-Item Env:FOO -Recurse -Force' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass HKCU: PSDrive silent'; json = (Claude-CwdPayload 'Remove-Item HKCU:\Software\Demo -Recurse -Force' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass Move Env: silent';     json = (Claude-CwdPayload 'Move-Item Env:A Env:B' $pilotOptInDir 'PowerShell');               expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass trailing dot';         json = (Claude-CwdPayload 'Remove-Item "\\?\C:\tmp\bad." -Recurse -Force' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass trailing space';       json = (Claude-CwdPayload 'Move-Item "C:\tmp\bad " dst' $pilotOptInDir 'PowerShell');         expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass stage -Command';       json = (Claude-CwdPayload 'pwsh -NoProfile -File tools/harness/devices/windows-stage.ps1 run -Command "rm a.txt; mv b c"' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass ssh remote';           json = (Claude-CwdPayload 'ssh STAGING "rm -r /tmp/build"' $pilotOptInDir);                   expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass adb shell';            json = (Claude-CwdPayload 'adb shell "rm /data/local/tmp/a"' $pilotOptInDir);                 expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass fms-agent run';        json = (Claude-CwdPayload 'fms-agent run SZAMEDIA "device exec" --args "{\"command\":\"rm a.txt\"}"' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass wsb exec';             json = (Claude-CwdPayload 'wsb exec --command "rmdir /s /q C:\out"' $pilotOptInDir);           expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass filedo absent';        json = (Claude-CwdPayload 'mv a.txt b.txt' $pilotOptInDir);                                   expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinEmpty }
    @{ name = 'dm pass GUARD=0 off';          json = (Claude-CwdPayload 'rm a.txt' $pilotOptInDir);                                         expectExit = 0; expectWarn = $true; contain = 'filedo delete'; guard = '0'; pathOverride = $fakeBinWith }
    @{ name = 'dm pass fallback cmt';         json = (Claude-CwdPayload 'mv junc dst # filedo: refused reparse point' $pilotOptInDir);      expectExit = 0; expectWarn = $true; contain = 'filedo move'; guard = '1'; pathOverride = $fakeBinWith }
    # Text edit pilot rules (CANONR-0849): only proven-equal in-place edits refuse in pilot-opted-in repos.
    @{ name = 'tx pilot sed lit global';      json = (Claude-CwdPayload "sed -i 's/foo/bar/g' f.txt" $pilotOptInDir);                     expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot sed alt pipe delim';  json = (Claude-CwdPayload "sed -i 's|old/path|new/path|g' f.txt" $pilotOptInDir);           expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot sed hash delim';      json = (Claude-CwdPayload "sed -i 's#foo#bar#g' f.txt" $pilotOptInDir);                     expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot sed --in-place';      json = (Claude-CwdPayload "sed --in-place 's/foo/bar/g' f.txt" $pilotOptInDir);             expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot sed double quoted';   json = (Claude-CwdPayload 'sed -i "s/foo/bar/g" "my file.txt"' $pilotOptInDir);             expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot sed multi files';     json = (Claude-CwdPayload "sed -i 's/foo/bar/g' a.txt b.txt" $pilotOptInDir);               expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot sed single -e';       json = (Claude-CwdPayload "sed -i -e 's/foo/bar/g' f.txt" $pilotOptInDir);                  expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot sed unquoted expr';   json = (Claude-CwdPayload 'sed -i s/foo/bar/g f.txt' $pilotOptInDir);                       expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot sed multi -e pairs';  json = (Claude-CwdPayload "sed -i -e 's/a/X/g' -e 's/c/Z/g' f.txt" $pilotOptInDir);         expectExit = 2; contain = 'filedo replace-text <file>.. --pairs <pairs.json> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot sed delete line';     json = (Claude-CwdPayload "sed -i '2d' f.txt" $pilotOptInDir);                              expectExit = 2; contain = 'filedo replace-text <file>.. --delete-lines <from>-<to> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot sed delete range';    json = (Claude-CwdPayload "sed -i '2,5d' f.txt" $pilotOptInDir);                            expectExit = 2; contain = 'filedo replace-text <file>.. --delete-lines <from>-<to> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot sed insert-after';    json = (Claude-CwdPayload "sed -i '2aNEW' f.txt" $pilotOptInDir);                           expectExit = 2; contain = 'filedo replace-text <file>.. --insert-after <N> --new-file <f> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot sed insert-before';   json = (Claude-CwdPayload "sed -i '2iNEW' f.txt" $pilotOptInDir);                           expectExit = 2; contain = 'filedo replace-text <file>.. --insert-before <N> --new-file <f> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot perl lit global';     json = (Claude-CwdPayload "perl -pi -e 's/foo/bar/g' f.txt" $pilotOptInDir);               expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot perl -ip -e';         json = (Claude-CwdPayload "perl -ip -e 's|foo|bar|g' f.txt" $pilotOptInDir);               expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot perl -p -i -e';       json = (Claude-CwdPayload "perl -p -i -e 's#foo#bar#g' f.txt" $pilotOptInDir);             expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pilot agy deny sed';        json = (Agy-CwdPayload "sed -i 's/foo/bar/g' f.txt" $pilotOptInDir);                        expectAgyDeny = $true; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = 'tx non-pilot sed refuses';  json = (Claude-CwdPayload "sed -i 's/foo/bar/g' f.txt" $pilotDir);                          expectExit = 2; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx other repo sed refuses'; json = (Claude-CwdPayload "perl -pi -e 's/foo/bar/g' f.txt" $otherDir);                    expectExit = 2; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    # Text edit non-in-place / pipe / stdout / read-only MUST pass (exit 0).
    @{ name = 'tx pass sed stdout no -i';     json = (Claude-CwdPayload "sed 's/foo/bar/g' f.txt" $pilotOptInDir);                        expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass cat pipe sed';         json = (Claude-CwdPayload "cat f.txt | sed 's/foo/bar/g'" $pilotOptInDir);                  expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed pipe head';        json = (Claude-CwdPayload "sed 's/foo/bar/g' f.txt | head -n 5" $pilotOptInDir);           expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx refuses sed -n lines';      json = (Claude-CwdPayload "sed -n '1,10p' f.txt" $pilotOptInDir);                           expectExit = 2; contain = 'filedo read-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed -i no filename';   json = (Claude-CwdPayload "sed -i 's/foo/bar/g'" $pilotOptInDir);                          expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass cat pipe sed -i';      json = (Claude-CwdPayload "cat f.txt | sed -i 's/foo/bar/g'" $pilotOptInDir);               expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass perl -pe stdout';      json = (Claude-CwdPayload "perl -pe 's/foo/bar/g' f.txt" $pilotOptInDir);                  expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass echo pipe perl -ne';   json = (Claude-CwdPayload "echo hi | perl -ne 'print'" $pilotOptInDir);                     expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    # Text edit unproven / divergent forms MUST pass (exit 0).
    @{ name = 'tx pass sed no /g flag';       json = (Claude-CwdPayload "sed -i 's/foo/bar/' f.txt" $pilotOptInDir);                       expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed /gi flag';         json = (Claude-CwdPayload "sed -i 's/foo/bar/gi' f.txt" $pilotOptInDir);                     expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed regex dot';        json = (Claude-CwdPayload "sed -i 's/a.b/X/g' f.txt" $pilotOptInDir);                        expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed regex star';       json = (Claude-CwdPayload "sed -i 's/a.*b/X/g' f.txt" $pilotOptInDir);                       expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed bre backref';      json = (Claude-CwdPayload "sed -i 's/\\(foo\\)/[\\1]/g' f.txt" $pilotOptInDir);             expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed ampersand rep';    json = (Claude-CwdPayload "sed -i 's/foo/[&]/g' f.txt" $pilotOptInDir);                     expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed empty rep';        json = (Claude-CwdPayload "sed -i 's/foo//g' f.txt" $pilotOptInDir);                        expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed -E flag';          json = (Claude-CwdPayload "sed -i -E 's/(foo)+/X/g' f.txt" $pilotOptInDir);                 expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed -i.bak';           json = (Claude-CwdPayload "sed -i.bak 's/foo/bar/g' f.txt" $pilotOptInDir);                 expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed -ie trap';         json = (Claude-CwdPayload "sed -ie 's/foo/bar/g' f.txt" $pilotOptInDir);                     expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed upper G flag';     json = (Claude-CwdPayload "sed -i 's/foo/bar/G' f.txt" $pilotOptInDir);                      expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed addr subst';       json = (Claude-CwdPayload "sed -i '2s/foo/bar/g' f.txt" $pilotOptInDir);                     expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed pat delete';       json = (Claude-CwdPayload "sed -i '/drop/d' f.txt" $pilotOptInDir);                          expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed dollar range d';   json = (Claude-CwdPayload 'sed -i ''2,$d'' f.txt' $pilotOptInDir);                            expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed zero line d';      json = (Claude-CwdPayload "sed -i '0d' f.txt" $pilotOptInDir);                               expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed upper D';          json = (Claude-CwdPayload "sed -i '2D' f.txt" $pilotOptInDir);                               expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed multi-e regex';    json = (Claude-CwdPayload "sed -i -e 's/a/b/g' -e 's/c.d/e/g' f.txt" $pilotOptInDir);       expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed semicolon expr';   json = (Claude-CwdPayload "sed -i 's/a/b/g; s/c/d/g' f.txt" $pilotOptInDir);                expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass sed backslash insert'; json = (Claude-CwdPayload "sed -i '2a\\NEW' f.txt" $pilotOptInDir);                         expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass perl -pi.bak';         json = (Claude-CwdPayload "perl -pi.bak -e 's/foo/bar/g' f.txt" $pilotOptInDir);            expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass perl /gi flag';        json = (Claude-CwdPayload "perl -pi -e 's/foo/bar/gi' f.txt" $pilotOptInDir);               expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass perl regex capture';   json = (Claude-CwdPayload 'perl -pi -e ''s/(foo)/[$1]/g'' f.txt' $pilotOptInDir);            expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass perl backslash rep';   json = (Claude-CwdPayload "perl -pi -e 's/foo/a\\nb/g' f.txt" $pilotOptInDir);              expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass perl -lpi flag';       json = (Claude-CwdPayload "perl -lpi -e 's/foo/bar/g' f.txt" $pilotOptInDir);               expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    # Read-replace-write pilot rules (CANONR-0864): refuse proven-equal single-command PS/Python scripts in pilot only.
    @{ name = '0864 pilot py write_text';     json = (Claude-CwdPayload "python -c `"p.write_text(p.read_text().replace('a','b'))`"" $pilotOptInDir); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot pwsh Set-Content';  json = (Claude-CwdPayload "(Get-Content f.txt) -replace 'a','b' | Set-Content f.txt" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --regex --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot pwsh WriteAllText'; json = (Claude-CwdPayload "File::WriteAllText('f.txt', [IO.File]::ReadAllText('f.txt').Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot pwsh IO.File WA';   json = (Claude-CwdPayload "[IO.File]::WriteAllText('f.txt', [IO.File]::ReadAllText('f.txt').Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot pwsh Sys.IO WA';    json = (Claude-CwdPayload "[System.IO.File]::WriteAllText('f.txt', [System.IO.File]::ReadAllText('f.txt').Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot ps -Raw .Replace';  json = (Claude-CwdPayload "(Get-Content -Raw f.txt).Replace('foo','bar') | Set-Content f.txt -NoNewline" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot ps multi-clause';   json = (Claude-CwdPayload "`$t = [IO.File]::ReadAllText('f.txt'); [IO.File]::WriteAllText('f.txt', `$t.Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot ps -creplace lit';  json = (Claude-CwdPayload "(Get-Content f.txt) -creplace 'foo','bar' | Set-Content f.txt" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot ps gc alias';       json = (Claude-CwdPayload "(gc -LiteralPath 'f.txt' -Raw) -replace 'Привет','Пока' | Set-Content -LiteralPath 'f.txt'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --regex --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot ps WA -replace';    json = (Claude-CwdPayload "[IO.File]::WriteAllText('f.txt', ([IO.File]::ReadAllText('f.txt') -replace 'foo','bar'))" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --regex --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot ps str select';     json = (Claude-CwdPayload "(Get-Content f.txt -Raw).Replace('select','choose') | Set-Content f.txt" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot pwsh -c unwrap';    json = (Claude-CwdPayload 'pwsh -NoProfile -Command "[IO.File]::WriteAllText(''f.txt'', [IO.File]::ReadAllText(''f.txt'').Replace(''a'',''b''))"' $pilotOptInDir); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot py open .replace';  json = (Claude-CwdPayload "python -c `"open('f.txt','w').write(open('f.txt').read().replace('a','b'))`"" $pilotOptInDir); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot py3 with open';     json = (Claude-CwdPayload "python3 -c `"with open('f.txt') as f: s=f.read(); with open('f.txt','w') as f: f.write(s.replace('a','b'))`"" $pilotOptInDir); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot py -3 re.sub lit';  json = (Claude-CwdPayload "py -3 -c `"import re; p='f.txt'; open(p,'w').write(re.sub('foo','bar',open(p).read()))`"" $pilotOptInDir); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot py cyrillic quote'; json = (Claude-CwdPayload 'python -c "from pathlib import Path; p=Path(''f.txt''); p.write_text(p.read_text(encoding=''utf-8'').replace(''Привет \"мир\"'', \"Пока ''мир''\"))"' $pilotOptInDir); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot py str for word';   json = (Claude-CwdPayload "python -c `"p='f.txt'; open(p,'w').write(open(p).read().replace('waiting for x','done'))`"" $pilotOptInDir); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot py esc quotes';     json = (Claude-CwdPayload 'python -c "p=\"f.txt\"; open(p,\"w\").write(open(p).read().replace(\"a\",\"b\"))"' $pilotOptInDir); expectExit = 2; contain = 'filedo replace-text <file>.. --old-file <f> --new-file <f> --expect all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 pilot agy deny py';       json = (Agy-CwdPayload "python -c `"p.write_text(p.read_text().replace('a','b'))`"" $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '0864 pilot agy deny ps';       json = (Agy-CwdPayload "[IO.File]::WriteAllText('f.txt', [IO.File]::ReadAllText('f.txt').Replace('a','b'))" $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '0865 non-pilot ps refuses';      json = (Claude-CwdPayload "[IO.File]::WriteAllText('f.txt', [IO.File]::ReadAllText('f.txt').Replace('a','b'))" $pilotDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0865 non-pilot py refuses';      json = (Claude-CwdPayload "python -c `"p.write_text(p.read_text().replace('a','b'))`"" $otherDir); expectExit = 2; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 mcp ps literal first';    json = (Claude-CwdPayload "[IO.File]::WriteAllText('f.txt', [IO.File]::ReadAllText('f.txt').Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'quotes and Cyrillic without temporary files'; orderBefore = @('filedo MCP replace_text(', 'filedo replace-text <file>..'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 mcp ps -replace regex';   json = (Claude-CwdPayload "(Get-Content f.txt) -replace 'foo','bar' | Set-Content f.txt" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'regex=true'; orderBefore = @('filedo MCP replace_text(', 'filedo replace-text <file>..'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 mcp py re.sub first';     json = (Claude-CwdPayload "python -c `"import re; p='f.txt'; open(p,'w').write(re.sub('foo','bar',open(p).read()))`"" $pilotOptInDir); expectExit = 2; contain = 'quotes and Cyrillic without temporary files'; orderBefore = @('filedo MCP replace_text(', 'filedo replace-text <file>..'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    # CANONR-0865: a write-back of anything but the replaced text is not replace-text; a file operand has its own command.
    @{ name = '0865 allows ps splice';        json = (Claude-CwdPayload "`$t = [IO.File]::ReadAllText('f.txt'); `$t = `$t.Substring(0, 5) + `$new; `$t = `$t.Replace('a','a'); [IO.File]::WriteAllText('f.txt', `$t)" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0865 allows ps concat';        json = (Claude-CwdPayload "`$t = [IO.File]::ReadAllText('f.txt').Replace('a','b'); [IO.File]::WriteAllText('f.txt', `$t + `$add)" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0865 allows ps trim';          json = (Claude-CwdPayload "`$t = [IO.File]::ReadAllText('f.txt').Replace('a','b'); [IO.File]::WriteAllText('f.txt', `$t.TrimEnd())" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0865 allows ps piped tail';    json = (Claude-CwdPayload "(Get-Content f.txt -Raw).Replace('a','b') + 'tail' | Set-Content f.txt" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0865 allows py concat';        json = (Claude-CwdPayload "python -c `"p='f.txt'; s=open(p).read().replace('a','b'); s=s+x; open(p,'w').write(s)`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0865 allows py slice';         json = (Claude-CwdPayload "python -c `"p='f.txt'; s=open(p).read().replace('a','b'); open(p,'w').write(s[:10])`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0865 refuses ps hyphen path';  json = (Claude-CwdPayload "(Get-Content temp/A-0001/m.py -Raw).Replace('a','b') | Set-Content temp/A-0001/m.py -NoNewline" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0865 refuses ps Set value';    json = (Claude-CwdPayload "`$s = (Get-Content f.ps1 -Raw).Replace('a','b'); Set-Content f.ps1 `$s" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0865 refuses py io.open';      json = (Claude-CwdPayload "python -c `"import io; p='f.txt'; s=io.open(p,encoding='utf-8').read().replace('a','b'); io.open(p,'w',encoding='utf-8').write(s)`"" $pilotOptInDir); expectExit = 2; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0865 ls file names info';      json = (Claude-CwdPayload 'ls LICENSE' $otherDir 'Bash'); expectExit = 2; contain = 'filedo file <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0865 gci file names info';     json = (Claude-CwdPayload 'Get-ChildItem LICENSE' $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo file <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    # False-stop probes that MUST pass (exit 0) in pilot mode.
    @{ name = '0864 allows ssh remote';       json = (Claude-CwdPayload 'ssh STAGING "python3 -c \"p=open(''f'').read(); open(''f'',''w'').write(p.replace(''a'',''b''))\""' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows adb shell';        json = (Claude-CwdPayload 'adb shell "python3 -c \"p=open(''f'').read(); open(''f'',''w'').write(p.replace(''a'',''b''))\""' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows wsb exec';         json = (Claude-CwdPayload 'wsb exec --command "(Get-Content f.txt) -replace ''a'',''b'' | Set-Content f.txt"' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows stage -Command';   json = (Claude-CwdPayload 'pwsh -File tools/harness/devices/windows-stage.ps1 run -Command "(Get-Content f.txt) -replace ''a'',''b'' | Set-Content f.txt"' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows fms-agent run';    json = (Claude-CwdPayload 'fms-agent run SZAMEDIA "device exec" --args "{\"command\":\"python -c ''open(f,w).write(open(f).read().replace(a,b))''\"}"' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows filedo absent';    json = (Claude-CwdPayload "python -c `"p.write_text(p.read_text().replace('a','b'))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinEmpty }
    @{ name = '0864 allows fallback cmt';     json = (Claude-CwdPayload "python -c `"p.write_text(p.read_text().replace('a','b'))`" # filedo: refused zero matches" $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows GUARD=0 off';      json = (Claude-CwdPayload "[IO.File]::WriteAllText('f.txt', [IO.File]::ReadAllText('f.txt').Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '0'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps stdout only';   json = (Claude-CwdPayload "(Get-Content f.txt) -replace 'a','b'" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps pipe select';   json = (Claude-CwdPayload "(Get-Content f.txt) -replace 'a','b' | Select-Object -First 5" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps diff output';   json = (Claude-CwdPayload "(Get-Content in.txt) -replace 'a','b' | Set-Content out.txt" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps WA diff out';   json = (Claude-CwdPayload "[IO.File]::WriteAllText('out.txt', [IO.File]::ReadAllText('in.txt').Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps Where-Object';  json = (Claude-CwdPayload "(Get-Content f.txt | Where-Object { `$_ -ne '' }) -replace 'a','b' | Set-Content f.txt" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps ForEach-Obj';   json = (Claude-CwdPayload "Get-Content f.txt | ForEach-Object { `$_ -replace 'a','b' } | Set-Content f.txt" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps regex dot';     json = (Claude-CwdPayload "(Get-Content f.txt) -replace 'a.*b','x' | Set-Content f.txt" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps backref';       json = (Claude-CwdPayload "(Get-Content f.txt) -replace '(foo)','[`$1]' | Set-Content f.txt" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps callback';      json = (Claude-CwdPayload "(Get-Content f.txt) -replace 'foo', { `$_.Value.ToUpper() } | Set-Content f.txt" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps 3arg Replace';  json = (Claude-CwdPayload "[IO.File]::WriteAllText('f.txt', [IO.File]::ReadAllText('f.txt').Replace('a','b',[StringComparison]::OrdinalIgnoreCase))" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps WA 3arg enc';   json = (Claude-CwdPayload "[IO.File]::WriteAllText('f.txt', [IO.File]::ReadAllText('f.txt').Replace('a','b'), [Text.Encoding]::Unicode)" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps RA 2arg enc';   json = (Claude-CwdPayload "[IO.File]::WriteAllText('f.txt', [IO.File]::ReadAllText('f.txt', [Text.Encoding]::UTF8).Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps -Encoding';     json = (Claude-CwdPayload "(Get-Content f.txt) -replace 'a','b' | Set-Content f.txt -Encoding Unicode" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps -TotalCount';   json = (Claude-CwdPayload "(Get-Content f.txt -TotalCount 5) -replace 'a','b' | Set-Content f.txt" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps Env: drive';    json = (Claude-CwdPayload "(Get-Content Env:FOO) -replace 'a','b' | Set-Content Env:FOO" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps HKCU: drive';   json = (Claude-CwdPayload "(Get-Content HKCU:\Software\Demo) -replace 'a','b' | Set-Content HKCU:\Software\Demo" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps TestDrive:';    json = (Claude-CwdPayload "(Get-Content TestDrive:\f.txt) -replace 'a','b' | Set-Content TestDrive:\f.txt" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps trailing dot';  json = (Claude-CwdPayload "[IO.File]::WriteAllText('C:\tmp\bad.', [IO.File]::ReadAllText('C:\tmp\bad.').Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows ps trail space';   json = (Claude-CwdPayload "[IO.File]::WriteAllText('C:\tmp\bad ', [IO.File]::ReadAllText('C:\tmp\bad ').Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py stdout print';  json = (Claude-CwdPayload "python -c `"print(open('f.txt').read().replace('a','b'))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py diff output';   json = (Claude-CwdPayload "python -c `"from pathlib import Path; Path('out.txt').write_text(Path('in.txt').read_text().replace('a','b'))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py derived path';  json = (Claude-CwdPayload "python -c `"p='f.txt'; open(p+'.bak','w').write(open(p).read().replace('a','b'))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py replace cnt';   json = (Claude-CwdPayload "python -c `"open('f.txt','w').write(open('f.txt').read().replace('a','b',1))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py re.sub regex';  json = (Claude-CwdPayload "python -c `"import re; p='f.txt'; open(p,'w').write(re.sub(r'a\db','x',open(p).read()))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py re.sub bkref';  json = (Claude-CwdPayload "python -c `"import re; p='f.txt'; open(p,'w').write(re.sub(r'(foo)',r'[\1]',open(p).read()))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py re.sub flags';  json = (Claude-CwdPayload "python -c `"import re; p='f.txt'; open(p,'w').write(re.sub('foo','bar',open(p).read(),flags=re.I))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py re.sub count';  json = (Claude-CwdPayload "python -c `"import re; p='f.txt'; open(p,'w').write(re.sub('foo','bar',open(p).read(),count=1))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py re.sub lambda'; json = (Claude-CwdPayload "python -c `"import re; p='f.txt'; open(p,'w').write(re.sub('foo',lambda m: m.group(0).upper(),open(p).read()))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py append mode';   json = (Claude-CwdPayload "python -c `"open('f.txt','a').write(open('f.txt').read().replace('a','b'))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py binary mode';   json = (Claude-CwdPayload "python -c `"open('f.txt','wb').write(open('f.txt','rb').read().replace(b'a',b'b'))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py cp1251 enc';    json = (Claude-CwdPayload "python -c `"p='f.txt'; open(p,'w',encoding='cp1251').write(open(p,encoding='cp1251').read().replace('a','b'))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py newline arg';   json = (Claude-CwdPayload "python -c `"p='f.txt'; open(p,'w',newline='\n').write(open(p).read().replace('a','b'))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py loop';          json = (Claude-CwdPayload "python -c `"for p in ['a','b']: open(p,'w').write(open(p).read().replace('x','y'))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py script -c';     json = (Claude-CwdPayload "python script.py -c `"p.write_text(p.read_text().replace('a','b'))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0864 allows py trailing dot';  json = (Claude-CwdPayload "python -c `"p=r'C:\tmp\bad.'; open(p,'w').write(open(p).read().replace('a','b'))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass trailing dot file';    json = (Claude-CwdPayload 'sed -i ''s/foo/bar/g'' "C:\tmp\bad."' $pilotOptInDir);            expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass trailing space file';  json = (Claude-CwdPayload 'perl -pi -e ''s/foo/bar/g'' "C:\tmp\bad "' $pilotOptInDir);       expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass stage -Command';       json = (Claude-CwdPayload 'pwsh -NoProfile -File tools/harness/devices/windows-stage.ps1 run -Command "sed -i ''s/a/b/g'' f.txt"' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass ssh remote';           json = (Claude-CwdPayload 'ssh STAGING "sed -i ''s/foo/bar/g'' /tmp/a.txt"' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass filedo absent';        json = (Claude-CwdPayload "sed -i 's/foo/bar/g' f.txt" $pilotOptInDir);                     expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinEmpty }
    @{ name = 'tx pass GUARD=0 off';          json = (Claude-CwdPayload "sed -i 's/foo/bar/g' f.txt" $pilotOptInDir);                     expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '0'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass HOOKS_OFF=1';          json = (Claude-CwdPayload "sed -i 's/foo/bar/g' f.txt" $pilotOptInDir);                     expectExit = 0; expectWarn = $false; hooksOff = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass fallback cmt';         json = (Claude-CwdPayload "sed -i 's/foo/bar/g' f.txt # filedo: lacks zero-match mode" $pilotOptInDir); expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    # compare_hash pilot rules (CANONR-0854)
    @{ name = 'ch pilot sha256sum file';      json = (Claude-CwdPayload 'sha256sum a.txt' $pilotOptInDir);                                 expectExit = 2; contain = 'filedo hash <path> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pilot sha256sum -b';        json = (Claude-CwdPayload 'sha256sum -b "my file.txt"' $pilotOptInDir);                      expectExit = 2; contain = 'filedo hash <path> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pilot sha256sum -t';        json = (Claude-CwdPayload 'sha256sum -t a.txt' $pilotOptInDir);                              expectExit = 2; contain = 'filedo hash <path> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pilot sha1sum file';        json = (Claude-CwdPayload 'sha1sum a.txt' $pilotOptInDir);                                   expectExit = 2; contain = 'filedo hash <path> --algo sha1 --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pilot sha512sum file';      json = (Claude-CwdPayload 'sha512sum a.txt' $pilotOptInDir);                                 expectExit = 2; contain = 'filedo hash <path> --algo sha512 --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pilot md5sum file';         json = (Claude-CwdPayload 'md5sum a.txt' $pilotOptInDir);                                    expectExit = 2; contain = 'filedo hash <path> --algo md5 --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pilot Get-FileHash def';    json = (Claude-CwdPayload 'Get-FileHash a.txt' $pilotOptInDir 'PowerShell');                 expectExit = 2; contain = 'filedo hash <path> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pilot Get-FileHash 384';    json = (Claude-CwdPayload 'Get-FileHash -LiteralPath a.txt -Algorithm SHA384' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo hash <path> --algo sha384 --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pilot Get-FileHash MD5 r';  json = (Claude-CwdPayload 'Get-FileHash -Algorithm MD5 a.txt' $pilotOptInDir 'PowerShell');  expectExit = 2; contain = 'filedo hash <path> --algo md5 --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pilot certutil SHA256';     json = (Claude-CwdPayload 'certutil -hashfile a.txt SHA256' $pilotOptInDir);                 expectExit = 2; contain = 'filedo hash <path> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pilot certutil default';    json = (Claude-CwdPayload 'certutil -hashfile a.txt' $pilotOptInDir);                        expectExit = 2; contain = 'filedo hash <path> --algo sha1 --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch non-pilot sha256sum ref';   json = (Claude-CwdPayload 'sha256sum a.txt' $pilotDir);                                      expectExit = 2; expectWarn = $true; contain = 'filedo hash'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pass pipe sha256sum';       json = (Claude-CwdPayload "printf 'hi' | sha256sum" $pilotOptInDir);                         expectExit = 0; expectWarn = $true; contain = 'filedo hash'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pass pipe md5sum file';     json = (Claude-CwdPayload 'cat a.txt | md5sum a.txt' $pilotOptInDir);                        expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pass sha256sum stdin -';    json = (Claude-CwdPayload 'sha256sum -' $pilotOptInDir);                                     expectExit = 0; expectWarn = $true; contain = 'filedo hash'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pass sha256sum -c';         json = (Claude-CwdPayload 'sha256sum -c sums.txt' $pilotOptInDir);                           expectExit = 0; expectWarn = $true; contain = 'filedo hash'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pass sha256sum multi';      json = (Claude-CwdPayload 'sha256sum a.txt b.txt' $pilotOptInDir);                           expectExit = 0; expectWarn = $true; contain = 'filedo hash'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pass sha256sum glob';       json = (Claude-CwdPayload 'sha256sum *.txt' $pilotOptInDir);                                 expectExit = 0; expectWarn = $true; contain = 'filedo hash'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pass cksum silent';         json = (Claude-CwdPayload 'cksum a.txt' $pilotOptInDir);                                     expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pass gfh -InputStream';     json = (Claude-CwdPayload 'Get-FileHash -InputStream $ms' $pilotOptInDir 'PowerShell');      expectExit = 0; expectWarn = $true; contain = 'filedo hash'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pass certutil MD2';         json = (Claude-CwdPayload 'certutil -hashfile a.txt MD2' $pilotOptInDir);                    expectExit = 0; expectWarn = $true; contain = 'filedo hash'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ch pass stage -Command';       json = (Claude-CwdPayload 'pwsh -NoProfile -File tools/harness/devices/windows-stage.ps1 run -Command "Get-FileHash a.txt"' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    # wait_poll pilot rules (CANONR-0854)
    @{ name = 'wp pilot sleep int';           json = (Claude-CwdPayload 'sleep 2' $pilotOptInDir);                                         expectExit = 2; contain = 'filedo wait --for <dur> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pilot sleep decimal';       json = (Claude-CwdPayload 'sleep 0.2' $pilotOptInDir);                                       expectExit = 2; contain = 'filedo wait --for <dur> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pilot sleep 1s';            json = (Claude-CwdPayload 'sleep 1s' $pilotOptInDir);                                        expectExit = 2; contain = 'filedo wait --for <dur> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pilot Start-Sleep -Sec';    json = (Claude-CwdPayload 'Start-Sleep -Seconds 2' $pilotOptInDir 'PowerShell');             expectExit = 2; contain = 'filedo wait --for <dur> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pilot Start-Sleep -Ms';     json = (Claude-CwdPayload 'Start-Sleep -Milliseconds 200' $pilotOptInDir 'PowerShell');      expectExit = 2; contain = 'filedo wait --for <dur> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pilot Start-Sleep pos';     json = (Claude-CwdPayload 'Start-Sleep 1' $pilotOptInDir 'PowerShell');                      expectExit = 2; contain = 'filedo wait --for <dur> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp non-pilot sleep ref';       json = (Claude-CwdPayload 'sleep 2' $pilotDir);                                              expectExit = 2; expectWarn = $true; contain = 'filedo wait'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pass sleep 0';              json = (Claude-CwdPayload 'sleep 0' $pilotOptInDir);                                         expectExit = 0; expectWarn = $true; contain = 'filedo wait'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pass sleep 0s';             json = (Claude-CwdPayload 'sleep 0s' $pilotOptInDir);                                        expectExit = 0; expectWarn = $true; contain = 'filedo wait'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pass sleep infinity';       json = (Claude-CwdPayload 'sleep infinity' $pilotOptInDir);                                  expectExit = 0; expectWarn = $true; contain = 'filedo wait'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pass Start-Sleep 0';        json = (Claude-CwdPayload 'Start-Sleep -Seconds 0' $pilotOptInDir 'PowerShell');             expectExit = 0; expectWarn = $true; contain = 'filedo wait'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pass Start-Sleep Duration'; json = (Claude-CwdPayload 'Start-Sleep -Duration $ts' $pilotOptInDir 'PowerShell');          expectExit = 0; expectWarn = $true; contain = 'filedo wait'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pass timeout /t silent';    json = (Claude-CwdPayload 'timeout /t 1 /nobreak' $pilotOptInDir);                           expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    # data_ops pilot rules (CANONR-0854)
    @{ name = 'do pilot Add-Content jsonl';   json = (Claude-CwdPayload "Add-Content log.jsonl '{`"id`":2}'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = "filedo data append <file.jsonl> --record '<json>' --json"; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'do pilot ac -LiteralPath';     json = (Claude-CwdPayload "ac -LiteralPath a.jsonl -Value '{`"k`":`"v`"}'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = "filedo data append <file.jsonl> --record '<json>' --json"; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'do non-pilot ac ref';          json = (Claude-CwdPayload "Add-Content log.jsonl '{`"id`":2}'" $pilotDir 'PowerShell');      expectExit = 2; expectWarn = $true; contain = 'filedo data'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'do pass Add-Content raw text'; json = (Claude-CwdPayload "Add-Content log.jsonl 'not-json'" $pilotOptInDir 'PowerShell');   expectExit = 0; expectWarn = $true; contain = 'filedo data'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'do pass Add-Content var';      json = (Claude-CwdPayload 'Add-Content log.jsonl $row' $pilotOptInDir 'PowerShell');         expectExit = 0; expectWarn = $true; contain = 'filedo data'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'do pass Add-Content Encoding'; json = (Claude-CwdPayload "Add-Content log.jsonl '{`"id`":2}' -Encoding UTF8" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo data'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'do pass pipe jq';              json = (Claude-CwdPayload "cat a.json | jq '.a'" $pilotOptInDir);                            expectExit = 0; expectWarn = $true; contain = 'filedo data'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'do pass jq keys';              json = (Claude-CwdPayload "jq 'keys' a.json" $pilotOptInDir);                                 expectExit = 0; expectWarn = $true; contain = 'filedo data'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'do pass jq file dot path';     json = (Claude-CwdPayload "jq '.a' a.json" $pilotOptInDir);                                   expectExit = 0; expectWarn = $true; contain = 'filedo data'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'do pass jq map';               json = (Claude-CwdPayload "jq '.items | map(.v)' a.json" $pilotOptInDir);                     expectExit = 0; expectWarn = $true; contain = 'filedo data'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'do pass jq -n';                json = (Claude-CwdPayload "jq -n '{a:1}'" $pilotOptInDir);                                    expectExit = 0; expectWarn = $true; contain = 'filedo data'; guard = '1'; pathOverride = $fakeBinWith }
    # fs_meta pilot rules (CANONR-0854)
    @{ name = 'fm pilot Unblock-File';        json = (Claude-CwdPayload 'Unblock-File app.zip' $pilotOptInDir 'PowerShell');               expectExit = 2; contain = 'filedo unblock <file> --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'fm pilot Unblock -Literal';    json = (Claude-CwdPayload 'Unblock-File -LiteralPath "my app.zip"' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo unblock <file> --yes --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'fm pilot mklink /j';           json = (Claude-CwdPayload 'mklink /j link target' $pilotOptInDir);                           expectExit = 2; contain = 'filedo link <new-link> <target> --junction --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'fm pilot mklink /d';           json = (Claude-CwdPayload 'mklink /d link target' $pilotOptInDir);                           expectExit = 2; contain = 'filedo link <new-link> <target> --symlink --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'fm pilot mklink file sym';     json = (Claude-CwdPayload 'mklink slink.txt a.txt' $pilotOptInDir);                          expectExit = 2; contain = 'filedo link <new-link> <target> --symlink --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'fm pilot New-Item Junction';   json = (Claude-CwdPayload 'New-Item -ItemType Junction -Path j1 -Target t1' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo link <new-link> <target> --junction --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'fm pilot ni SymbolicLink';     json = (Claude-CwdPayload 'ni -ItemType SymbolicLink -Path s1 -Value t1' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo link <new-link> <target> --symlink --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'fm non-pilot Unblock ref';     json = (Claude-CwdPayload 'Unblock-File app.zip' $pilotDir 'PowerShell');                    expectExit = 2; expectWarn = $true; contain = 'filedo unblock'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'fm pass Unblock glob';         json = (Claude-CwdPayload 'Unblock-File *.zip' $pilotOptInDir 'PowerShell');                 expectExit = 0; expectWarn = $true; contain = 'filedo unblock'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'fm pass Unblock pipe';         json = (Claude-CwdPayload 'Get-ChildItem *.zip | Unblock-File' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo unblock|link|prune'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'fm pass mklink /h hardlink';   json = (Claude-CwdPayload 'mklink /h hl.txt a.txt' $pilotOptInDir);                          expectExit = 0; expectWarn = $true; contain = 'filedo unblock|link|prune'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'fm pass New-Item HardLink';    json = (Claude-CwdPayload 'New-Item -ItemType HardLink -Path hl -Target a.txt' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo unblock|link|prune'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'fm pass AuthSignature';        json = (Claude-CwdPayload 'Get-AuthenticodeSignature app.exe' $pilotOptInDir 'PowerShell');  expectExit = 0; expectWarn = $true; contain = 'filedo'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'fm pass find -mtime -delete';  json = (Claude-CwdPayload 'find logs -mtime +7 -delete' $pilotOptInDir);                     expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    # net_fetch pilot rules (CANONR-0854)
    @{ name = 'nf pilot netstat -ano';        json = (Claude-CwdPayload 'netstat -ano' $pilotOptInDir);                                    expectExit = 2; contain = 'filedo query ports --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pilot netstat -a -n -o';    json = (Claude-CwdPayload 'netstat -a -n -o' $pilotOptInDir);                                expectExit = 2; contain = 'filedo query ports --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pilot tnc -Port';           json = (Claude-CwdPayload 'Test-NetConnection -ComputerName 127.0.0.1 -Port 8080' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo probe <host:port> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pilot tnc positional';      json = (Claude-CwdPayload 'tnc 127.0.0.1 -Port 443' $pilotOptInDir 'PowerShell');            expectExit = 2; contain = 'filedo probe <host:port> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pilot curl -sSL -o';        json = (Claude-CwdPayload 'curl -sSL -o dl.txt http://127.0.0.1:8080/ok' $pilotOptInDir);    expectExit = 2; contain = 'filedo fetch get <url> <dst> --replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pilot curl --location';     json = (Claude-CwdPayload 'curl --location --output "out file.bin" https://example.com/a.bin' $pilotOptInDir); expectExit = 2; contain = 'filedo fetch get <url> <dst> --replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pilot iwr -OutFile';        json = (Claude-CwdPayload 'Invoke-WebRequest -Uri http://127.0.0.1:8080/ok -OutFile dl.txt' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo fetch get <url> <dst> --replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pilot agy deny netstat';    json = (Agy-CwdPayload 'netstat -ano' $pilotOptInDir);                                       expectAgyDeny = $true; contain = 'filedo query ports --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = 'nf non-pilot netstat ref';     json = (Claude-CwdPayload 'netstat -ano' $pilotDir);                                         expectExit = 2; expectWarn = $true; contain = 'filedo query ports'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass curl no -L';           json = (Claude-CwdPayload 'curl -sS -o dl.txt http://127.0.0.1:8080/ok' $pilotOptInDir);     expectExit = 0; expectWarn = $true; contain = 'filedo fetch'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass curl -L -o -';         json = (Claude-CwdPayload 'curl -sSL -o - http://127.0.0.1:8080/ok' $pilotOptInDir);         expectExit = 0; expectWarn = $true; contain = 'filedo fetch'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass curl -L -H header';    json = (Claude-CwdPayload "curl -sSL -H 'X-Test: 1' -o dl.txt http://127.0.0.1:8080/ok" $pilotOptInDir); expectExit = 0; expectWarn = $true; contain = 'filedo fetch'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass curl -L -X POST -d';   json = (Claude-CwdPayload "curl -L -X POST -d 'k=v' -o dl.txt http://127.0.0.1:8080/ok" $pilotOptInDir); expectExit = 0; expectWarn = $true; contain = 'filedo fetch'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass curl -O basename';     json = (Claude-CwdPayload 'curl -LO http://127.0.0.1:8080/ok' $pilotOptInDir);               expectExit = 0; expectWarn = $true; contain = 'filedo fetch'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass iwr -Headers';         json = (Claude-CwdPayload 'Invoke-WebRequest -Uri http://127.0.0.1:8080/ok -Headers @{a=1} -OutFile dl.txt' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo fetch'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass iwr -Method Post';     json = (Claude-CwdPayload "Invoke-WebRequest -Uri http://127.0.0.1:8080/ok -Method Post -Body 'k=v' -OutFile dl.txt" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo fetch'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass iwr -MaxRedir 0';      json = (Claude-CwdPayload 'Invoke-WebRequest -Uri http://127.0.0.1:8080/ok -MaximumRedirection 0 -OutFile dl.txt' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo fetch'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass netstat -e';           json = (Claude-CwdPayload 'netstat -e' $pilotOptInDir);                                      expectExit = 0; expectWarn = $true; contain = 'filedo query ports'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass Get-NetTCPConnection'; json = (Claude-CwdPayload 'Get-NetTCPConnection -State Listen' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo query ports'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass ipconfig /flushdns';   json = (Claude-CwdPayload 'ipconfig /flushdns' $pilotOptInDir);                              expectExit = 0; expectWarn = $true; contain = 'filedo query'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass Get-NetAdapter';       json = (Claude-CwdPayload 'Get-NetAdapter' $pilotOptInDir 'PowerShell');                     expectExit = 0; expectWarn = $true; contain = 'filedo query'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass nslookup';             json = (Claude-CwdPayload 'nslookup localhost 1.1.1.1' $pilotOptInDir);                      expectExit = 0; expectWarn = $true; contain = 'filedo query ports|adapters|dns'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass Resolve-DnsName';      json = (Claude-CwdPayload 'Resolve-DnsName localhost' $pilotOptInDir 'PowerShell');          expectExit = 0; expectWarn = $true; contain = 'filedo query ports|adapters|dns'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass tnc no -Port';         json = (Claude-CwdPayload 'Test-NetConnection 127.0.0.1' $pilotOptInDir 'PowerShell');       expectExit = 0; expectWarn = $true; contain = 'filedo probe'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass wget';                 json = (Claude-CwdPayload 'wget -O dl.txt http://127.0.0.1:8080/ok' $pilotOptInDir);         expectExit = 0; expectWarn = $true; contain = 'filedo fetch'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass ssh remote curl';      json = (Claude-CwdPayload 'ssh STAGING "curl -sSL -o /tmp/a http://x/y"' $pilotOptInDir);    expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass adb shell sleep';      json = (Claude-CwdPayload 'adb shell "sleep 1"' $pilotOptInDir);                             expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass fms-agent run';        json = (Claude-CwdPayload 'fms-agent run SZAMEDIA "device exec" --args "{\"command\":\"netstat -ano\"}"' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass wsb exec';             json = (Claude-CwdPayload 'wsb exec --command "netstat -ano"' $pilotOptInDir);               expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass filedo absent';        json = (Claude-CwdPayload 'netstat -ano' $pilotOptInDir);                                    expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinEmpty }
    @{ name = 'nf pass fallback cmt';         json = (Claude-CwdPayload 'netstat -ano # filedo: unavailable on host' $pilotOptInDir);      expectExit = 0; expectWarn = $true; contain = 'filedo query ports'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass GUARD=0 off';          json = (Claude-CwdPayload 'netstat -ano' $pilotOptInDir);                                    expectExit = 0; expectWarn = $true; contain = 'filedo query ports'; guard = '0'; pathOverride = $fakeBinWith }
    @{ name = 'nf pass HOOKS_OFF=1';          json = (Claude-CwdPayload 'netstat -ano' $pilotOptInDir);                                    expectExit = 0; expectWarn = $false; hooksOff = '1'; pathOverride = $fakeBinWith }
    # archive_backup, proc_run, proc_manage, lock_watch pilot rules (CANONR-0855)
    @{ name = 'ab pilot Expand -Force';       json = (Claude-CwdPayload 'Expand-Archive a.zip -DestinationPath out -Force' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo archive extract <zip> to <dir> --replace --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab pilot Expand named';        json = (Claude-CwdPayload 'Expand-Archive -Force -LiteralPath "my a.zip" out' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo archive extract'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab pilot tar -tzf';            json = (Claude-CwdPayload 'tar -tzf a.tar.gz' $pilotOptInDir);                               expectExit = 2; contain = 'filedo archive list <tar.gz> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab pilot tar tf tgz';          json = (Claude-CwdPayload 'tar tf a.tgz' $pilotOptInDir);                                    expectExit = 2; contain = 'filedo archive list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab non-pilot tar ref';         json = (Claude-CwdPayload 'tar -tzf a.tar.gz' $pilotDir);                                    expectExit = 2; expectWarn = $true; contain = 'filedo archive list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab pass Expand no -Force';     json = (Claude-CwdPayload 'Expand-Archive a.zip -DestinationPath out' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'archives/backups'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab pass Compress-Archive';     json = (Claude-CwdPayload 'Compress-Archive -Path src -DestinationPath a.zip' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'archives/backups'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab pass tar -xzf';             json = (Claude-CwdPayload 'tar -xzf a.tar.gz -C out' $pilotOptInDir);                        expectExit = 0; expectWarn = $true; contain = 'archives/backups'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab pass tar.xz list';          json = (Claude-CwdPayload 'tar -tf a.tar.xz' $pilotOptInDir);                                expectExit = 0; expectWarn = $true; contain = 'archives/backups'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab pass 7z';                   json = (Claude-CwdPayload '7z l a.7z' $pilotOptInDir);                                       expectExit = 0; expectWarn = $true; contain = 'archives/backups'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'lw pilot tail -n 0 -F';        json = (Claude-CwdPayload 'tail -n 0 -F g.log' $pilotOptInDir);                              expectExit = 2; contain = 'filedo tail <file> --quiet'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'lw pilot gc -Wait -Tail 0';    json = (Claude-CwdPayload 'Get-Content g.log -Wait -Tail 0' $pilotOptInDir 'PowerShell');    expectExit = 2; contain = 'filedo tail <file> --quiet'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'lw pilot gc -Wait';            json = (Claude-CwdPayload 'Get-Content g.log -Wait' $pilotOptInDir 'PowerShell');            expectExit = 2; contain = 'filedo tail <file> --from-start --quiet'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'lw non-pilot tail ref';        json = (Claude-CwdPayload 'tail -n 0 -F g.log' $pilotDir);                                   expectExit = 2; expectWarn = $true; contain = 'filedo tail <file> --quiet'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'lw pass tail -f';              json = (Claude-CwdPayload 'tail -f g.log' $pilotOptInDir);                                   expectExit = 0; expectWarn = $true; contain = 'locks/watch/tail'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'lw pass tail in pipe';         json = (Claude-CwdPayload 'tail -n 0 -F g.log | grep x' $pilotOptInDir);                     expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'lw pass gc -Wait -Tail 5';     json = (Claude-CwdPayload 'Get-Content g.log -Wait -Tail 5' $pilotOptInDir 'PowerShell');    expectExit = 0; expectWarn = $true; contain = 'locks/watch/tail'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'pm pass Stop-Process -Id';     json = (Claude-CwdPayload 'Stop-Process -Id 1234 -Force' $pilotOptInDir 'PowerShell');       expectExit = 0; expectWarn = $true; contain = '--name <exe>'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'pm pass taskkill /IM';         json = (Claude-CwdPayload 'taskkill /F /IM app.exe' $pilotOptInDir);                         expectExit = 0; expectWarn = $true; contain = 'filedo process stop'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'pm pass taskkill /PID';        json = (Claude-CwdPayload 'taskkill /F /PID 1234' $pilotOptInDir);                           expectExit = 0; expectWarn = $true; contain = 'filedo process stop'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'pr pass RunAs';                json = (Claude-CwdPayload 'Start-Process pwsh -Verb RunAs -Wait' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'pr pass window program';       json = (Claude-CwdPayload 'Start-Process notepad' $pilotOptInDir 'PowerShell');              expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'pr pass timeout cmd';          json = (Claude-CwdPayload 'timeout 30s make test' $pilotOptInDir);                           expectExit = 0; expectWarn = $true; contain = 'filedo run'; guard = '1'; pathOverride = $fakeBinWith }
    # MCP-first guard refusal hints (CANONR-0862): MCP function first + CLI second when available; CLI only otherwise.
    @{ name = 'mcp user du sizes first';      json = (Claude-CwdPayload 'du -sh .' $pilotOptInDir);                                         expectExit = 2; contain = "use 'filedo MCP sizes(path=<dir>)' (or CLI 'filedo sizes <dir> --json')"; orderBefore = @('filedo MCP sizes(path=<dir>)', 'filedo sizes <dir> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp user find list first';     json = (Claude-CwdPayload 'find . -maxdepth 1 -type f -name "*.go"' $pilotOptInDir);          expectExit = 2; contain = 'filedo MCP list(path=<dir>, name=[<glob>], depth=1, type="file")'; orderBefore = @('filedo MCP list(', 'filedo list <dir>'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp user gci rec first';       json = (Claude-CwdPayload 'Get-ChildItem src -Recurse -File' $pilotOptInDir 'PowerShell');    expectExit = 2; contain = 'filedo MCP list(path=<dir>, type="file")'; orderBefore = @('filedo MCP list(', 'filedo list <dir>'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp user dir /s first';        json = (Claude-CwdPayload 'dir /s C:\proj' $pilotOptInDir);                                   expectExit = 2; contain = 'filedo MCP list(path=<dir>, type="all") (or sizes(path=<dir>))'; orderBefore = @('filedo MCP list(', 'filedo list <dir> --type all --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp user cp cli only';        json = (Claude-CwdPayload 'cp a.txt b.txt' $pilotOptInDir);                                   expectExit = 2; contain = 'filedo copy <src> <dst> replace --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp user cp -n cli only';      json = (Claude-CwdPayload 'cp -n a.txt b.txt' $pilotOptInDir);                                expectExit = 2; contain = 'filedo copy <src> <dst> --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp user mv cli only';        json = (Claude-CwdPayload 'mv a.txt b.txt' $pilotOptInDir);                                   expectExit = 2; contain = 'filedo move <src>.. <dst> --replace --yes --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp user Move-Item cli only';     json = (Claude-CwdPayload 'Move-Item a.txt b.txt' $pilotOptInDir 'PowerShell');               expectExit = 2; contain = 'filedo move <src>.. <dst> --yes --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp user sha256sum first';     json = (Claude-CwdPayload 'sha256sum a.txt' $pilotOptInDir);                                  expectExit = 2; contain = 'filedo MCP checksum(path=<path>)'; orderBefore = @('filedo MCP checksum(', 'filedo hash <path> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp user gfh SHA384 first';    json = (Claude-CwdPayload 'Get-FileHash -LiteralPath a.txt -Algorithm SHA384' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo MCP checksum(path=<path>, algo="sha384")'; orderBefore = @('filedo MCP checksum(', 'filedo hash <path> --algo sha384 --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp user sed lit first';       json = (Claude-CwdPayload "sed -i 's/foo/bar/g' f.txt" $pilotOptInDir);                      expectExit = 2; contain = 'filedo MCP replace_text(paths=[<file>..], pairs=[{old:<old>, new:<new>, expect:"all"}])'; orderBefore = @('filedo MCP replace_text(', 'filedo replace-text <file>..'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp user sed pairs first';     json = (Claude-CwdPayload "sed -i -e 's/a/X/g' -e 's/c/Z/g' f.txt" $pilotOptInDir);          expectExit = 2; contain = 'filedo MCP replace_text(paths=[<file>..], pairs=[{old,new,expect},..])'; orderBefore = @('filedo MCP replace_text(', 'filedo replace-text <file>.. --pairs'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp user perl first';          json = (Claude-CwdPayload "perl -pi -e 's/foo/bar/g' f.txt" $pilotOptInDir);                expectExit = 2; contain = 'filedo MCP replace_text(paths=[<file>..], pairs=[{old:<old>, new:<new>, expect:"all"}])'; orderBefore = @('filedo MCP replace_text(', 'filedo replace-text <file>..'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp user Win32_Process first'; json = (Claude-CwdPayload 'Get-CimInstance Win32_Process' $pilotOptInDir 'PowerShell');      expectExit = 2; contain = 'filedo MCP processes(name=[<exe>], pid=[<N>], details=true)'; orderBefore = @('filedo MCP processes(', 'filedo query processes'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp proj + case-dup keys';     json = (Claude-CwdPayload 'du -sh .' $mcpProjSub);                                            expectExit = 2; contain = 'filedo MCP sizes(path=<dir>)'; orderBefore = @('filedo MCP sizes(', 'filedo sizes <dir> --json'); mcpConfig = $mcpUserProj; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp proj sibling no match';    json = (Claude-CwdPayload 'du -sh .' $mcpProjSib);                                            expectExit = 2; contain = 'filedo sizes <dir> --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserProj; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp repo .mcp.json parent';    json = (Claude-CwdPayload 'du -sh .' $mcpRepoSub);                                            expectExit = 2; contain = 'filedo MCP sizes(path=<dir>)'; orderBefore = @('filedo MCP sizes(', 'filedo sizes <dir> --json'); mcpConfig = $noMcpConfig; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp trial context on path';    json = (Claude-CwdPayload 'du -sh .' $pilotOptInDir);                                         expectExit = 2; contain = 'filedo MCP sizes(path=<dir>)'; orderBefore = @('filedo MCP sizes(', 'filedo sizes <dir> --json'); mcpConfig = $noMcpConfig; trialContext = '1'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp absent cli only';          json = (Claude-CwdPayload 'du -sh .' $pilotOptInDir);                                         expectExit = 2; contain = 'filedo sizes <dir> --json'; notContain = 'filedo MCP'; mcpConfig = $noMcpConfig; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp other server cli only';    json = (Claude-CwdPayload 'du -sh .' $pilotOptInDir);                                         expectExit = 2; contain = 'filedo sizes <dir> --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserOther; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp null entry cli only';      json = (Claude-CwdPayload 'du -sh .' $pilotOptInDir);                                         expectExit = 2; contain = 'filedo sizes <dir> --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserNull; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp bad json fails soft';      json = (Claude-CwdPayload 'du -sh .' $pilotOptInDir);                                         expectExit = 2; contain = 'filedo sizes <dir> --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserBad; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp agy user cfg first';       json = (Agy-CwdPayload 'du -sh .' $pilotOptInDir);                                            expectAgyDeny = $true; contain = 'filedo MCP sizes(path=<dir>)'; orderBefore = @('filedo MCP sizes(', 'filedo sizes <dir> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = 'mcp agy repo .mcp.json';       json = (Agy-CwdPayload 'du -sh .' $mcpRepoSub);                                               expectAgyDeny = $true; contain = 'filedo MCP sizes(path=<dir>)'; orderBefore = @('filedo MCP sizes(', 'filedo sizes <dir> --json'); mcpConfig = $noMcpConfig; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = 'mcp agy absent ignores trial'; json = (Agy-CwdPayload 'du -sh .' $pilotOptInDir);                                            expectAgyDeny = $true; contain = 'filedo sizes <dir> --json'; notContain = 'filedo MCP'; mcpConfig = $noMcpConfig; trialContext = '1'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = 'mcp nomap WinEvent cli only';  json = (Claude-CwdPayload 'Get-WinEvent -LogName Application -MaxEvents 10' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo query events --log <name>'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp nomap sleep cli only';     json = (Claude-CwdPayload 'sleep 2' $pilotOptInDir);                                          expectExit = 2; contain = 'filedo wait --for <dur> --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp nomap rm perm cli only';   json = (Claude-CwdPayload 'rm a.txt' $pilotOptInDir);                                         expectExit = 2; contain = 'filedo delete <target>.. --permanent --yes --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp nomap xcopy /s cli only';  json = (Claude-CwdPayload 'xcopy /s /i /q C:\src C:\dst' $pilotOptInDir);                     expectExit = 2; contain = 'filedo copy <src> <dst> --no-keep-empty-dirs --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp nomap sed 2d cli only';    json = (Claude-CwdPayload "sed -i '2d' f.txt" $pilotOptInDir);                               expectExit = 2; contain = 'filedo replace-text <file>.. --delete-lines <from>-<to> --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp nomap mv -n cli only';     json = (Claude-CwdPayload 'mv -n a.txt dst/' $pilotOptInDir);                                 expectExit = 2; contain = 'filedo move <src>.. <dst> --on-conflict keep --yes --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp nomap handle cli only';    json = (Claude-CwdPayload 'handle.exe app.log' $pilotOptInDir);                               expectExit = 2; contain = 'filedo holders <file|folder>'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp nomap netstat cli only';   json = (Claude-CwdPayload 'netstat -ano' $pilotOptInDir);                                     expectExit = 2; contain = 'filedo query ports --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'mcp mixed du + WinEvent';      json = (Claude-CwdPayload 'du -sh .; Get-WinEvent -LogName Application -MaxEvents 1' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo query events --log <name>'; orderBefore = @('filedo MCP sizes(', 'filedo sizes <dir> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    # Clause-scoped usedPrograms (CANONR-0866): unrelated ;/&&/\n clauses still refuse; || and failure if/else fallbacks pass.
    @{ name = '0866 agy repro filedo; gci';   json = (Agy-CwdPayload 'filedo ls PLAN/ --json 2>$null | Out-Null; Get-ChildItem PLAN/ -Filter "FILEDO-1407*" -Recurse | Select-Object FullName' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo list <dir> --name <glob> --type all --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '0866 filedo; echo; WinEvent';  json = (Claude-CwdPayload 'filedo list "C:\ProgramData\FastMediaSorterCompanion" --name "*.log" --type f --json; echo "---"; Get-WinEvent -FilterHashtable @{LogName=''Application''; Id=100}' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo query events --log <name>'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 WinEvent; echo; filedo';  json = (Claude-CwdPayload 'Get-WinEvent -FilterHashtable @{LogName=''Application''; Id=100}; echo "---"; filedo list temp/spec-queue --name "*1234*" --type f --json' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo query events --log <name>'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 filedo && du refuses';    json = (Claude-CwdPayload 'filedo sizes . --json && du -sh .' $pilotOptInDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 if eq 0 du refuses';      json = (Claude-CwdPayload 'filedo sizes . --json; if ($LASTEXITCODE -eq 0) { du -sh . }' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 after if block refuses';  json = (Claude-CwdPayload 'filedo sizes . --json; if ($LASTEXITCODE -ne 0) { echo fallback }; du -sh .' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 else of ne 0 refuses';    json = (Claude-CwdPayload 'filedo sizes . --json; if ($LASTEXITCODE -ne 0) { echo fallback } else { du -sh . }' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 || then ; du refuses';    json = (Claude-CwdPayload 'filedo sizes . --json || echo fail; du -sh .' $pilotOptInDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 || brace then ; refuses'; json = (Claude-CwdPayload 'filedo sizes . --json || { echo fail; }; du -sh .' $pilotOptInDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 bare if ne 0 refuses';    json = (Claude-CwdPayload 'if ($LASTEXITCODE -ne 0) { du -sh . }' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 newline sep refuses';     json = (Claude-CwdPayload "filedo sizes . --json`ndu -sh ." $pilotOptInDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 du && filedo refuses';    json = (Claude-CwdPayload 'du -sh . && filedo sizes . --json' $pilotOptInDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 du || filedo refuses';    json = (Claude-CwdPayload 'du -sh . || filedo sizes . --json' $pilotOptInDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 echo breaks if chain';    json = (Claude-CwdPayload 'filedo sizes . --json; echo ok; if ($LASTEXITCODE -ne 0) { du -sh . }' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 dup key covered+raw';     json = (Claude-CwdPayload 'filedo sizes . --json || du -sh .; du -sh other' $pilotOptInDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 ; pwsh -c du refuses';    json = (Claude-CwdPayload 'filedo sizes . --json; pwsh -NoProfile -Command "du -sh ."' $pilotOptInDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 pwsh -c filedo; du ref';  json = (Claude-CwdPayload 'pwsh -NoProfile -Command "filedo sizes . --json; du -sh ."' $pilotOptInDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 cyrflip || du refuses';   json = (Claude-CwdPayload 'cyrflip window list --json || du -sh .' $pilotOptInDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 filedo; py rrw refuses';  json = (Claude-CwdPayload "filedo list . --json; python -c `"p.write_text(p.read_text().replace('a','b'))`"" $pilotOptInDir); expectExit = 2; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 filedo; ps rrw refuses';  json = (Claude-CwdPayload "filedo list . --json; `$t = [IO.File]::ReadAllText('f.txt'); [IO.File]::WriteAllText('f.txt', `$t.Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 advisory filedo; cp';     json = (Claude-CwdPayload 'filedo list . --json; cp a.txt b.txt' $otherDir); expectExit = 0; expectWarn = $true; contain = 'filedo copy'; pathOverride = $fakeBinWith }
    @{ name = '0866 bash after fi refuses';   json = (Claude-CwdPayload 'if ! filedo sizes . --json; then echo fail; fi; du -sh .' $pilotOptInDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 bash if then ok refuses'; json = (Claude-CwdPayload 'if filedo sizes . --json; then du -sh .; fi' $pilotOptInDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow || brace fallback'; json = (Claude-CwdPayload 'filedo sizes . --json || { echo fail; du -sh .; }' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow chained ||';        json = (Claude-CwdPayload 'filedo sizes . --json || echo fail || du -sh .' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow agy || fallback';   json = (Agy-CwdPayload 'filedo sizes . --json || du -sh .' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '0866 allow if ne 0';           json = (Claude-CwdPayload 'filedo list src --json; if ($LASTEXITCODE -ne 0) { Get-ChildItem src -Recurse }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow if gt 0';           json = (Claude-CwdPayload 'filedo list src --json; if ($LASTEXITCODE -gt 0) { Get-ChildItem src -Recurse }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow if -not $?';        json = (Claude-CwdPayload 'filedo list src --json; if (-not $?) { Get-ChildItem src -Recurse }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow if !$?';            json = (Claude-CwdPayload 'filedo list src --json; if (!$?) { Get-ChildItem src -Recurse }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow if eq 0 else';      json = (Claude-CwdPayload 'filedo list src --json; if ($LASTEXITCODE -eq 0) { echo ok } else { Get-ChildItem src -Recurse }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow if $? else';        json = (Claude-CwdPayload 'filedo list src --json; if ($?) { echo ok } else { Get-ChildItem src -Recurse }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow $out = filedo if';  json = (Claude-CwdPayload '$out = filedo list src --json; if ($LASTEXITCODE -ne 0) { Get-ChildItem src -Recurse }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow multiline if ne 0'; json = (Claude-CwdPayload "filedo list src --json`nif (`$LASTEXITCODE -ne 0) {`n    Get-ChildItem src -Recurse`n}" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow pipe Out-Null if';  json = (Claude-CwdPayload 'filedo list src --json 2>$null | Out-Null; if ($LASTEXITCODE -ne 0) { Get-ChildItem src -Recurse }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow nested if in fall'; json = (Claude-CwdPayload 'filedo list src --json; if ($LASTEXITCODE -ne 0) { if ($true) { Get-ChildItem src -Recurse } }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow bash if ! then';    json = (Claude-CwdPayload 'if ! filedo sizes . --json; then du -sh .; fi' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow bash if else';      json = (Claude-CwdPayload 'if filedo sizes . --json; then echo ok; else du -sh .; fi' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow || pwsh -c du';     json = (Claude-CwdPayload 'filedo sizes . --json || pwsh -NoProfile -Command "du -sh ."' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow if ne 0 ps rrw';    json = (Claude-CwdPayload "filedo replace-text f.txt --old a --new b --json; if (`$LASTEXITCODE -ne 0) { `$t = [IO.File]::ReadAllText('f.txt'); [IO.File]::WriteAllText('f.txt', `$t.Replace('a','b')) }" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 allow || py rrw';         json = (Claude-CwdPayload "filedo replace-text f.txt --old a --new b --json || python -c `"p.write_text(p.read_text().replace('a','b'))`"" $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '0866 hash Security stays ok';  json = (Claude-CwdPayload "filedo list . --json; Get-WinEvent -FilterHashtable @{ProviderName='x'; LogName='Security'}" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    # CANONR-1096: pilot piped ls/gci display/sort/limit, ls 2>/dev/null, narrowed LastWriteTime.
    @{ name = '1096 ls | head -5';            json = (Claude-CwdPayload 'ls | head -5' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --limit <N> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 ls -la src | head -n 10'; json = (Claude-CwdPayload 'ls -la src | head -n 10' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --limit <N> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 ls -lt PLAN | head -n 5'; json = (Claude-CwdPayload 'ls -lt PLAN | head -n 5' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --sort mtime --desc --limit <N> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 ls -R docs | head -20';   json = (Claude-CwdPayload 'ls -R tools/docs | head -20' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --type all --limit <N> --json'; notContain = '--depth 1'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 ls -lRt PLAN 2>n | head'; json = (Claude-CwdPayload 'ls -lRt PLAN 2>/dev/null | head -n 3' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --type all --sort mtime --desc --limit <N> --json'; notContain = '--depth 1'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 ls 2>/dev/null';          json = (Claude-CwdPayload 'ls 2>/dev/null' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 ls -la src 2>/dev/null';  json = (Claude-CwdPayload 'ls -la src 2>/dev/null' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 ls -lt src 2>/dev/null';  json = (Claude-CwdPayload 'ls -lt src 2>/dev/null' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --sort mtime --desc --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 ls -R src';               json = (Claude-CwdPayload 'ls -R src' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --type all --json'; notContain = '--depth 1'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 ls -lt';                  json = (Claude-CwdPayload 'ls -lt' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --sort mtime --desc --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 ls -lRt src 2>/dev/null'; json = (Claude-CwdPayload 'ls -lRt src 2>/dev/null' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --type all --sort mtime --desc --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 cd && ls -lt | head -5';  json = (Claude-CwdPayload 'cd src && ls -lt | head -5' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --sort mtime --desc --limit <N> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 ls -la .claude | head';   json = (Claude-CwdPayload 'ls -la .claude | head -5' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --limit <N> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 gci mtime desc top 3';    json = (Claude-CwdPayload 'Get-ChildItem PLAN -File | Sort-Object LastWriteTime -Descending | Select-Object -First 3 -ExpandProperty Name' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type file --sort mtime --desc --limit 3 --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 gci sort name top 5';     json = (Claude-CwdPayload 'Get-ChildItem tools/docs | Sort-Object Name | Select-Object -First 5 -ExpandProperty Name' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --sort name --asc --limit 5 --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 gci -Depth 1 -> depth 2'; json = (Claude-CwdPayload 'Get-ChildItem tools -File -Recurse -Depth 1 | Select-Object Name,Length,LastWriteTime' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 2 --type file --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 gci dir FT Out-String';   json = (Claude-CwdPayload 'gci src -Directory | Select-Object Name,FullName | Format-Table -AutoSize | Out-String -Width 200' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type dir --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 gci -Rec Select LWT';     json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | Select-Object Name,LastWriteTime' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --type all --json'; notContain = '--depth 1'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 gci Sort LWT -Desc';      json = (Claude-CwdPayload 'gci src | Sort-Object LastWriteTime -Descending' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --sort mtime --desc --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 gci Select Name';         json = (Claude-CwdPayload 'gci src | Select-Object Name' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pwsh -c gci mtime top 3'; json = (Claude-CwdPayload 'pwsh -NoProfile -Command "Get-ChildItem PLAN -File | Sort-Object LastWriteTime -Descending | Select-Object -First 3 Name"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --type file --sort mtime --desc --limit 3 --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 mcp ls -lt | head';       json = (Claude-CwdPayload 'ls -lt PLAN | head -n 5' $pilotOptInDir); expectExit = 2; orderBefore = @('filedo MCP list(path=<dir>, depth=1, type="all", sort="mtime", desc=true, limit=<N>)', 'filedo list <dir> --depth 1 --type all --sort mtime --desc --limit <N> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 mcp gci mtime top 3';     json = (Claude-CwdPayload 'Get-ChildItem PLAN -File | Sort-Object LastWriteTime -Descending | Select-Object -First 3 -ExpandProperty Name' $pilotOptInDir 'PowerShell'); expectExit = 2; orderBefore = @('filedo MCP list(path=<dir>, depth=1, type="file", sort="mtime", desc=true, limit=3)', 'filedo list <dir> --depth 1 --type file --sort mtime --desc --limit 3 --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 agy deny ls -lt | head';  json = (Agy-CwdPayload 'ls -lt PLAN | head -n 5' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo list <dir> --depth 1 --type all --sort mtime --desc --limit <N> --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1096 agy deny gci mtime';      json = (Agy-CwdPayload 'Get-ChildItem PLAN -File | Sort-Object LastWriteTime -Descending | Select-Object -First 3 Name' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo list <dir> --depth 1 --type file --sort mtime --desc --limit 3 --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1096 non-pilot gci warns';     json = (Claude-CwdPayload 'Get-ChildItem PLAN -File | Sort-Object LastWriteTime -Descending | Select-Object -First 3 Name' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 non-pilot ls warns';      json = (Claude-CwdPayload 'ls -lt PLAN 2>/dev/null | head -n 5' $otherDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass ls | grep -E';       json = (Claude-CwdPayload 'ls -la src | grep -E "foo|bar"' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass ls | grep -v';       json = (Claude-CwdPayload 'ls -la src | grep -v test' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass ls | grep -c';       json = (Claude-CwdPayload 'ls -la src | grep -c md' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass ls | awk';           json = (Claude-CwdPayload "ls -la src | awk '{print `$9}'" $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass ls | tr';            json = (Claude-CwdPayload "ls -la src | tr 'a-z' 'A-Z'" $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass ls | wc -l';         json = (Claude-CwdPayload 'ls -la src | wc -l' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass ls | tail -n 5';     json = (Claude-CwdPayload 'ls -la src | tail -n 5' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci | ForEach';      json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | ForEach-Object { $_.Name }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci | %';            json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | % { $_.LastWriteTime }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci | Where';        json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | Where-Object { $_.LastWriteTime -gt (Get-Date).AddDays(-1) }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci | ?';            json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | ? { $_.Length -gt 100 }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci | Select-Str';   json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | Select-String foo' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci CreationTime';   json = (Claude-CwdPayload 'Get-ChildItem src | Select-Object Name,CreationTime' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci LastAccessTime'; json = (Claude-CwdPayload 'Get-ChildItem src | Select-Object Name,LastAccessTime' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci ForEach mtime';  json = (Claude-CwdPayload 'Get-ChildItem src -File | ForEach-Object { $_.LastWriteTime = (Get-Date) }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci mtime assign';   json = (Claude-CwdPayload '(Get-ChildItem src -File | Select-Object -First 1).LastWriteTime = (Get-Date)' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci Set-ItemProp';   json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | Set-ItemProperty -Name LastWriteTime -Value (Get-Date)' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci Env: Select';    json = (Claude-CwdPayload 'Get-ChildItem Env: | Select-Object Name' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci HKLM: Select';   json = (Claude-CwdPayload 'Get-ChildItem HKLM:\SOFTWARE | Select-Object Name' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci Cert: Select';   json = (Claude-CwdPayload 'Get-ChildItem Cert:\LocalMachine\My | Select-Object Name' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass adb ls | head';      json = (Claude-CwdPayload 'adb shell ls -la /sdcard | head -5' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass adb ls 2>/dev/null'; json = (Claude-CwdPayload 'adb shell "ls -la /sdcard 2>/dev/null"' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass ls -lrt | head';     json = (Claude-CwdPayload 'ls -lrt src | head -5' $pilotOptInDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass ls -lS | head';      json = (Claude-CwdPayload 'ls -lS src | head -5' $pilotOptInDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 non-pilot ls file 2>null'; json = (Claude-CwdPayload 'ls notes.txt 2>/dev/null' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass ls file | head';     json = (Claude-CwdPayload 'ls notes.txt | head -5' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass ls head -n -5';      json = (Claude-CwdPayload 'ls src | head -n -5' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass ls head -c 100';     json = (Claude-CwdPayload 'ls src | head -c 100' $pilotOptInDir); expectExit = 0; expectWarn = $false; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci Select -Last 3'; json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | Select-Object -Last 3 Name' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci Select Attrs';   json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | Select-Object Name,Attributes' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci Select calc';    json = (Claude-CwdPayload "Get-ChildItem src | Select-Object Name,@{N='K';E={`$_.Length}}" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci -Exclude Sel';   json = (Claude-CwdPayload 'Get-ChildItem src -Exclude *.tmp | Select-Object Name' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1096 pass gci multi-path Sel'; json = (Claude-CwdPayload 'Get-ChildItem a,b | Select-Object Name' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot refuses gci src/* | Select'; json = (Claude-CwdPayload 'Get-ChildItem src/* | Select-Object Name' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    # Multi-directory literal ls, find, and gci pilot rules (CANONR-1097)
    @{ name = '1097 pilot ls mcp-first';      json = (Claude-CwdPayload 'ls PLAN/DONE tools/docs' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=1, type="all")', 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot ls -la';            json = (Claude-CwdPayload 'ls -la PLAN/DONE tools/docs' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot ls -1 -a quoted';   json = (Claude-CwdPayload 'ls -1 -a "C:\dir 1" "C:\dir 2"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot ls 2>/dev/null';    json = (Claude-CwdPayload 'ls PLAN/DONE tools/docs 2>/dev/null' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot ls | head -n 5';    json = (Claude-CwdPayload 'ls PLAN/DONE tools/docs | head -n 5' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --limit <N> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot ls -1al devnull h'; json = (Claude-CwdPayload 'ls -1al PLAN/DONE tools/docs 2>/dev/null | head -5' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --limit <N> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot ls 3 dirs | head';  json = (Claude-CwdPayload 'ls PLAN/DONE tools/docs tools/tests | head' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --limit <N> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot cd && ls multi';    json = (Claude-CwdPayload 'cd repo && ls PLAN/DONE tools/docs' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot agy ls mcp-first';  json = (Agy-CwdPayload 'ls PLAN/DONE tools/docs' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=1, type=\"all\")', 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1097 pilot find mcp-first';    json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -name "*.md"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type all --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], type="all", name=[<glob>])', 'filedo list <dir1> <dir2> .. --type all --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot find d1 f';         json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -maxdepth 1 -type f -name "*.md"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type file --name <glob> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot find d1 d iname';   json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -maxdepth 1 -type d -iname "*test*"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type dir --name <glob> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot find d2';           json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -maxdepth 2 -name "*.ps1"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth <N> --type all --name <glob> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot find type f iname'; json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -type f -iname "*.json"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type file --name <glob> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot find /p/a /c/b';    json = (Claude-CwdPayload 'find /p/a /c/b -name "spec-draft*"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type all --name <glob> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot agy find deny';     json = (Agy-CwdPayload 'find PLAN/DONE tools/docs -name "*.md"' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo list <dir1> <dir2> .. --type all --name <glob> --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1097 pilot gci mcp-first';     json = (Claude-CwdPayload 'Get-ChildItem PLAN/DONE,tools/docs' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=1, type="all")', 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot gci cmd,. -Dir';    json = (Claude-CwdPayload 'Get-ChildItem cmd,. -Directory' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type dir --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot gci Filter';        json = (Claude-CwdPayload "Get-ChildItem PLAN,PLAN/DONE -Filter 'FILEDO-1105*'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --name <glob> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot gci -File';         json = (Claude-CwdPayload 'gci PLAN,tools -File' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type file --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot gci -File -Filter'; json = (Claude-CwdPayload "gci PLAN,tools -File -Filter '*.md'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type file --name <glob> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot gci -Recurse';      json = (Claude-CwdPayload 'gci PLAN,tools -Recurse' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot gci -Rec -File -F'; json = (Claude-CwdPayload "gci PLAN,tools -Recurse -File -Filter '*.ps1'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type file --name <glob> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot gci LitPath q d';   json = (Claude-CwdPayload 'Get-ChildItem -LiteralPath "C:\dir 1","C:\dir 2" -Recurse -Directory' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type dir --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot gci -Rec -Path sp'; json = (Claude-CwdPayload "gci -Recurse -Path PLAN, tools -Filter '*.md'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type all --name <glob> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 pilot agy gci deny';      json = (Agy-CwdPayload 'Get-ChildItem PLAN,tools -File' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type file --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1097 non-pilot ls warns';      json = (Claude-CwdPayload 'ls PLAN/DONE tools/docs' $otherDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 non-pilot ls | head w';   json = (Claude-CwdPayload 'ls PLAN/DONE tools/docs | head -n 5' $otherDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls wild 1st';        json = (Claude-CwdPayload 'ls src/* tools' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls wild 2nd';        json = (Claude-CwdPayload 'ls src tools/*' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls wild ?';          json = (Claude-CwdPayload 'ls src/? tools' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls brace';           json = (Claude-CwdPayload 'ls {src,tools} docs' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl find wild 1st';      json = (Claude-CwdPayload 'find src/* tools -name "*.cs"' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl find wild 2nd';      json = (Claude-CwdPayload 'find src tools/* -name "*.cs"' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl find brace';         json = (Claude-CwdPayload 'find src {a,b} -name "*.cs"' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci wild 1st';       json = (Claude-CwdPayload 'gci src/*,tools' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci wild 2nd';       json = (Claude-CwdPayload 'gci src,tools/*' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci wild ?';         json = (Claude-CwdPayload 'gci src,tools?' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci brace';          json = (Claude-CwdPayload 'gci src,{a,b}' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci -Rec wild 2nd';  json = (Claude-CwdPayload 'gci -Recurse src,tools/*' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls two files';       json = (Claude-CwdPayload 'ls a.txt b.txt' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls dir+file';        json = (Claude-CwdPayload 'ls PLAN notes.txt' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls file+dir';        json = (Claude-CwdPayload 'ls notes.txt PLAN' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl find dir+file';      json = (Claude-CwdPayload 'find PLAN notes.txt -name "*.txt"' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci two files';      json = (Claude-CwdPayload 'gci a.txt,b.txt' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci dir+file';       json = (Claude-CwdPayload 'gci PLAN,notes.txt' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls | grep';          json = (Claude-CwdPayload 'ls PLAN tools | grep foo' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls | awk';           json = (Claude-CwdPayload "ls PLAN tools | awk '{print `$1}'" $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls | tail';          json = (Claude-CwdPayload 'ls PLAN tools | tail -5' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls | wc';            json = (Claude-CwdPayload 'ls PLAN tools | wc -l' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls | head -n -5';    json = (Claude-CwdPayload 'ls PLAN tools | head -n -5' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl find | grep';        json = (Claude-CwdPayload 'find PLAN tools -name "*.md" | grep foo' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl find | awk';         json = (Claude-CwdPayload "find PLAN tools -name `"*.md`" | awk '{print `$1}'" $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl find | tail';        json = (Claude-CwdPayload 'find PLAN tools -name "*.md" | tail -5' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl find | wc';          json = (Claude-CwdPayload 'find PLAN tools -name "*.md" | wc -l' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci | ForEach';      json = (Claude-CwdPayload 'gci PLAN,tools | ForEach-Object Name' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci | Where';        json = (Claude-CwdPayload 'gci PLAN,tools | Where-Object Length' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci | Select-Str';   json = (Claude-CwdPayload 'gci PLAN,tools | Select-String foo' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci Env:,Alias:';    json = (Claude-CwdPayload 'gci Env:,Alias:' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci HKLM,HKCU';      json = (Claude-CwdPayload 'gci HKLM:\SOFTWARE,HKCU:\Software' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci Cert:,Env:';     json = (Claude-CwdPayload 'gci Cert:\,Env:' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl adb ls multi';       json = (Claude-CwdPayload 'adb shell ls /sdcard/a /sdcard/b' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl adb find multi';     json = (Claude-CwdPayload "adb shell 'find /sdcard/a /sdcard/b -name `"*.jpg`"'" $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ssh ls multi';       json = (Claude-CwdPayload "ssh STAGING 'ls /tmp/a /tmp/b'" $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl stage gci multi';    json = (Claude-CwdPayload 'pwsh -File tools/harness/devices/windows-stage.ps1 run -Command "gci C:/a,C:/b"' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls -R multi';        json = (Claude-CwdPayload 'ls -R PLAN tools' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl ls -lt multi';       json = (Claude-CwdPayload 'ls -lt PLAN tools' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl find -not multi';    json = (Claude-CwdPayload 'find PLAN tools -name "*.md" -not -name "*tmp*"' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl find maxd0 multi';   json = (Claude-CwdPayload 'find PLAN tools -maxdepth 0 -name "*.md"' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci -Force multi';   json = (Claude-CwdPayload 'gci PLAN,tools -Force' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci -Depth 1 multi'; json = (Claude-CwdPayload 'gci PLAN,tools -Depth 1' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci -Exclude multi'; json = (Claude-CwdPayload 'gci PLAN,tools -Exclude *.tmp' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl gci -File -Dir';     json = (Claude-CwdPayload 'gci PLAN,tools -File -Directory' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl filedo absent';      json = (Claude-CwdPayload 'ls PLAN tools' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinEmpty }
    @{ name = '1097 excl fallback comment';   json = (Claude-CwdPayload 'ls PLAN tools # filedo: refused exit 11' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1097 excl || fallback';        json = (Claude-CwdPayload 'filedo list PLAN tools --depth 1 --type all --json || ls PLAN tools' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    # CANONR-1141: MCP-first hints (list paths=[...]) and MCP-absent CLI fallbacks for multi-path list rules.
    @{ name = '1141 mcp-absent ls cli';       json = (Claude-CwdPayload 'ls PLAN/DONE tools/docs' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'; notContain = 'filedo MCP'; mcpConfig = $noMcpConfig; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp-absent find cli';     json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -name "*.md"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type all --name <glob> --json'; notContain = 'filedo MCP'; mcpConfig = $noMcpConfig; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp-absent gci cli';      json = (Claude-CwdPayload 'Get-ChildItem PLAN/DONE,tools/docs' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'; notContain = 'filedo MCP'; mcpConfig = $noMcpConfig; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp-absent agy ls cli';   json = (Agy-CwdPayload 'ls PLAN/DONE tools/docs' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --json'; notContain = 'filedo MCP'; mcpConfig = $noMcpConfig; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1141 mcp ls | head -n 5';      json = (Claude-CwdPayload 'ls PLAN/DONE tools/docs | head -n 5' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --limit <N> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=1, type="all", limit=<N>)', 'filedo list <dir1> <dir2> .. --depth 1 --type all --limit <N> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp find d1 dir';         json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -maxdepth 1 -type d -name "*test*"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type dir --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=1, type="dir", name=[<glob>])', 'filedo list <dir1> <dir2> .. --depth 1 --type dir --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp find d1 file';        json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -maxdepth 1 -type f -name "*.md"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type file --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=1, type="file", name=[<glob>])', 'filedo list <dir1> <dir2> .. --depth 1 --type file --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp find d1 all';         json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -maxdepth 1 -name "*.md"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=1, type="all", name=[<glob>])', 'filedo list <dir1> <dir2> .. --depth 1 --type all --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp find d2 dir';         json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -maxdepth 2 -type d -name "*test*"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth <N> --type dir --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=<N>, type="dir", name=[<glob>])', 'filedo list <dir1> <dir2> .. --depth <N> --type dir --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp find d2 file';        json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -maxdepth 2 -type f -name "*.ps1"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth <N> --type file --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=<N>, type="file", name=[<glob>])', 'filedo list <dir1> <dir2> .. --depth <N> --type file --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp find d2 all';         json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -maxdepth 2 -name "*.ps1"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth <N> --type all --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=<N>, type="all", name=[<glob>])', 'filedo list <dir1> <dir2> .. --depth <N> --type all --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp find dir';            json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -type d -name "*test*"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type dir --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], type="dir", name=[<glob>])', 'filedo list <dir1> <dir2> .. --type dir --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp find file';           json = (Claude-CwdPayload 'find PLAN/DONE tools/docs -type f -iname "*.json"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type file --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], type="file", name=[<glob>])', 'filedo list <dir1> <dir2> .. --type file --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp agy find all';        json = (Agy-CwdPayload 'find PLAN/DONE tools/docs -name "*.md"' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo list <dir1> <dir2> .. --type all --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], type=\"all\", name=[<glob>])', 'filedo list <dir1> <dir2> .. --type all --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1141 mcp gci rec dir flt';     json = (Claude-CwdPayload "gci PLAN,tools -Recurse -Directory -Filter '*test*'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type dir --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], type="dir", name=[<glob>])', 'filedo list <dir1> <dir2> .. --type dir --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp gci rec file flt';    json = (Claude-CwdPayload "gci PLAN,tools -Recurse -File -Filter '*.ps1'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type file --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], type="file", name=[<glob>])', 'filedo list <dir1> <dir2> .. --type file --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp gci rec flt';         json = (Claude-CwdPayload "gci -Recurse -Path PLAN, tools -Filter '*.md'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type all --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], type="all", name=[<glob>])', 'filedo list <dir1> <dir2> .. --type all --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp gci rec dir';         json = (Claude-CwdPayload 'Get-ChildItem -LiteralPath "C:\dir 1","C:\dir 2" -Recurse -Directory' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type dir --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], type="dir")', 'filedo list <dir1> <dir2> .. --type dir --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp gci rec file';        json = (Claude-CwdPayload 'gci PLAN,tools -Recurse -File' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type file --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], type="file")', 'filedo list <dir1> <dir2> .. --type file --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp gci rec all';         json = (Claude-CwdPayload 'gci PLAN,tools -Recurse' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --type all --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], type="all")', 'filedo list <dir1> <dir2> .. --type all --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp gci dir flt';         json = (Claude-CwdPayload "gci PLAN,tools -Directory -Filter '*test*'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type dir --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=1, type="dir", name=[<glob>])', 'filedo list <dir1> <dir2> .. --depth 1 --type dir --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp gci file flt';        json = (Claude-CwdPayload "gci PLAN,tools -File -Filter '*.md'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type file --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=1, type="file", name=[<glob>])', 'filedo list <dir1> <dir2> .. --depth 1 --type file --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp gci flt';             json = (Claude-CwdPayload "Get-ChildItem PLAN,PLAN/DONE -Filter 'FILEDO-1105*'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type all --name <glob> --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=1, type="all", name=[<glob>])', 'filedo list <dir1> <dir2> .. --depth 1 --type all --name <glob> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp gci dir';             json = (Claude-CwdPayload 'Get-ChildItem cmd,. -Directory' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type dir --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=1, type="dir")', 'filedo list <dir1> <dir2> .. --depth 1 --type dir --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp gci file';            json = (Claude-CwdPayload 'gci PLAN,tools -File' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type file --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=1, type="file")', 'filedo list <dir1> <dir2> .. --depth 1 --type file --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1141 mcp agy gci file';        json = (Agy-CwdPayload 'Get-ChildItem PLAN,tools -File' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo list <dir1> <dir2> .. --depth 1 --type file --json'; orderBefore = @('filedo MCP list(paths=[<dir1>, <dir2>, ..], depth=1, type=\"file\")', 'filedo list <dir1> <dir2> .. --depth 1 --type file --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    # CANONR-1099: pilot single-file ls, literal ls -d, and read-only single-path Get-Item metadata rules.
    @{ name = '1099 ls file';                 json = (Claude-CwdPayload 'ls CLAUDE.md' $pilotOptInDir); expectExit = 2; contain = 'filedo <file> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 ls -la notes.txt';        json = (Claude-CwdPayload 'ls -la notes.txt' $pilotOptInDir); expectExit = 2; contain = 'filedo <file> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 ls -1al path 2>null';     json = (Claude-CwdPayload 'ls -1al src/app.cs 2>/dev/null' $pilotOptInDir); expectExit = 2; contain = 'filedo <file> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 ls -l quoted file';       json = (Claude-CwdPayload 'ls -l "C:\my dir\file.txt"' $pilotOptInDir); expectExit = 2; contain = 'filedo <file> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 ls dotfile';              json = (Claude-CwdPayload 'ls .sza-profile.json' $pilotOptInDir); expectExit = 2; contain = 'filedo <file> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 cd && ls file';           json = (Claude-CwdPayload 'cd repo && ls CLAUDE.md' $pilotOptInDir); expectExit = 2; contain = 'filedo <file> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 mcp ls file';             json = (Claude-CwdPayload 'ls CLAUDE.md' $pilotOptInDir); expectExit = 2; orderBefore = @('filedo MCP file_info(path=<file>)', 'filedo <file> info --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 agy deny ls file';        json = (Agy-CwdPayload 'ls CLAUDE.md' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo <file> info --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1099 non-pilot ls file warns'; json = (Claude-CwdPayload 'ls CLAUDE.md' $otherDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 ls -d single';            json = (Claude-CwdPayload 'ls -d src' $pilotOptInDir); expectExit = 2; contain = 'filedo <path> info --json (or filedo exists <path> --json)'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 ls -ld single file';      json = (Claude-CwdPayload 'ls -ld CLAUDE.md' $pilotOptInDir); expectExit = 2; contain = 'filedo <path> info --json (or filedo exists <path> --json)'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 ls -lad single 2>null';   json = (Claude-CwdPayload 'ls -lad src 2>/dev/null' $pilotOptInDir); expectExit = 2; contain = 'filedo <path> info --json (or filedo exists <path> --json)'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 mcp ls -d single';        json = (Claude-CwdPayload 'ls -d src' $pilotOptInDir); expectExit = 2; orderBefore = @('filedo MCP file_info(path=<path>)', 'filedo <path> info --json (or filedo exists <path> --json)'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 ls -d multi cli-only';    json = (Claude-CwdPayload 'ls -d CLAUDE.md tools' $pilotOptInDir); expectExit = 2; contain = 'filedo exists <path>.. --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 ls -ld multi 2>null';     json = (Claude-CwdPayload 'ls -ld src tools/docs 2>/dev/null' $pilotOptInDir); expectExit = 2; contain = 'filedo exists <path>.. --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 agy ls -d single';        json = (Agy-CwdPayload 'ls -d src' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo <path> info --json (or filedo exists <path> --json)'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1099 agy ls -d multi';         json = (Agy-CwdPayload 'ls -d CLAUDE.md tools' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo exists <path>.. --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1099 non-pilot ls -d warns';   json = (Claude-CwdPayload 'ls -d CLAUDE.md tools' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi Length';               json = (Claude-CwdPayload '(Get-Item CLAUDE.md).Length' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi LitPath LWT';          json = (Claude-CwdPayload '(Get-Item -LiteralPath "C:\my dir\file.txt").LastWriteTime' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi LWTUtc';               json = (Claude-CwdPayload '(Get-Item CLAUDE.md).LastWriteTimeUtc' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi CreationTime';         json = (Claude-CwdPayload '(Get-Item CLAUDE.md).CreationTime' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi CreationTimeUtc';      json = (Claude-CwdPayload '(Get-Item CLAUDE.md).CreationTimeUtc' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi VersionInfo';          json = (Claude-CwdPayload '(Get-Item filedo.exe).VersionInfo' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi FileVersion';          json = (Claude-CwdPayload '(Get-Item filedo.exe).VersionInfo.FileVersion' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi ProductVersion';       json = (Claude-CwdPayload '(Get-Item -LiteralPath filedo.exe).VersionInfo.ProductVersion' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi VersionInfo Select';   json = (Claude-CwdPayload '(Get-Item filedo.exe).VersionInfo | Select-Object FileVersion,ProductVersion' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi P:\ PSDrive.Free cli'; json = (Claude-CwdPayload '(Get-Item P:\).PSDrive.Free' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi . PSDrive.Free cli';   json = (Claude-CwdPayload '(Get-Item .).PSDrive.Free' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi bare file';            json = (Claude-CwdPayload 'Get-Item CLAUDE.md' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi bare drive cli-only';  json = (Claude-CwdPayload 'Get-Item P:\' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; notContain = 'filedo MCP'; mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi Select meta';          json = (Claude-CwdPayload 'Get-Item CLAUDE.md | Select-Object Length,LastWriteTime,CreationTime' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 gi LitPath FL Out-Str';   json = (Claude-CwdPayload 'Get-Item -LiteralPath CLAUDE.md | Format-List Name,Length | Out-String' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 pwsh -c gi Length';       json = (Claude-CwdPayload 'pwsh -NoProfile -Command "(Get-Item CLAUDE.md).Length"' $pilotOptInDir); expectExit = 2; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 mcp gi Length';           json = (Claude-CwdPayload '(Get-Item CLAUDE.md).Length' $pilotOptInDir 'PowerShell'); expectExit = 2; orderBefore = @('filedo MCP file_info(path=<path>)', 'filedo <path> info --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 agy gi Length';           json = (Agy-CwdPayload '(Get-Item CLAUDE.md).Length' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1099 non-pilot gi warns';      json = (Claude-CwdPayload '(Get-Item CLAUDE.md).Length' $otherDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 non-pilot gi pilotDir';   json = (Claude-CwdPayload '(Get-Item CLAUDE.md).Length' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo <path> info --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 fallback || gi';          json = (Claude-CwdPayload 'filedo CLAUDE.md info --json || (Get-Item CLAUDE.md).Length' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 fallback cmt gi';         json = (Claude-CwdPayload '(Get-Item CLAUDE.md).Length # filedo: refused' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 filedo absent gi';        json = (Claude-CwdPayload '(Get-Item CLAUDE.md).Length' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinEmpty }
    # CANONR-1099 explicit exclusions (must pass without refusal)
    @{ name = '1099 excl gi foreach loop';    json = (Claude-CwdPayload 'foreach ($f in $files) { (Get-Item $f).Length }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi ForEach-Object';  json = (Claude-CwdPayload '1..3 | ForEach-Object { (Get-Item "a$_.txt").Length }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi LWT assign';      json = (Claude-CwdPayload '(Get-Item CLAUDE.md).LastWriteTime = (Get-Date)' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi CTime assign';    json = (Claude-CwdPayload '(Get-Item CLAUDE.md).CreationTime = (Get-Date)' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi Set-ItemProp';    json = (Claude-CwdPayload 'Get-Item CLAUDE.md | Set-ItemProperty -Name LastWriteTime -Value (Get-Date)' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi var assign';      json = (Claude-CwdPayload '$f = Get-Item CLAUDE.md' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi wildcard *.md';   json = (Claude-CwdPayload 'Get-Item *.md' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi wildcard src/*';  json = (Claude-CwdPayload '(Get-Item src/*).Length' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi wild quoted';     json = (Claude-CwdPayload 'Get-Item "PLAN/*.md" | Select-Object Length' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl ls -d dir*/';        json = (Claude-CwdPayload 'ls -d dir*/' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl ls -d src/*';        json = (Claude-CwdPayload 'ls -d src/*' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl ls -d *.md';         json = (Claude-CwdPayload 'ls -d *.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi Env:PATH';        json = (Claude-CwdPayload 'Get-Item Env:PATH' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi Env:TEMP Value';  json = (Claude-CwdPayload '(Get-Item Env:TEMP).Value' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi HKLM:';           json = (Claude-CwdPayload 'Get-Item HKLM:\SOFTWARE' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi Cert:';           json = (Claude-CwdPayload 'Get-Item Cert:\LocalMachine\My' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi Alias:';          json = (Claude-CwdPayload 'Get-Item Alias:ls' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi Registry::';      json = (Claude-CwdPayload 'Get-Item Registry::HKEY_USERS' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi | ForEach';       json = (Claude-CwdPayload 'Get-Item CLAUDE.md | ForEach-Object { $_.Name }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi | Where';         json = (Claude-CwdPayload 'Get-Item CLAUDE.md | Where-Object { $_.Length -gt 0 }' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi | Select-Str';    json = (Claude-CwdPayload 'Get-Item CLAUDE.md | Select-String foo' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi LastAccessTime';  json = (Claude-CwdPayload '(Get-Item CLAUDE.md).LastAccessTime' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi Attributes';      json = (Claude-CwdPayload '(Get-Item CLAUDE.md).Attributes' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi CompanyName';     json = (Claude-CwdPayload '(Get-Item filedo.exe).VersionInfo.CompanyName' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi -Stream *';       json = (Claude-CwdPayload 'Get-Item CLAUDE.md -Stream *' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl gi multi-path';      json = (Claude-CwdPayload 'Get-Item a.txt,b.txt' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl ls -d | head';       json = (Claude-CwdPayload 'ls -d src | head -5' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl ls -dR src';         json = (Claude-CwdPayload 'ls -dR src' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl ls -lt CLAUDE.md';   json = (Claude-CwdPayload 'ls -lt CLAUDE.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl ls notes | grep';    json = (Claude-CwdPayload 'ls notes.txt | grep foo' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl ls bad.';            json = (Claude-CwdPayload 'ls "C:\tmp\bad."' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl ls -d bad space';    json = (Claude-CwdPayload 'ls -d "C:\tmp\bad "' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1099 excl adb ls -d';          json = (Claude-CwdPayload 'adb shell ls -d /sdcard' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    # Single-folder leaf-only glob ls and gci pilot rules (CANONR-1098)
    @{ name = '1098 pilot ls PLAN/glob';      json = (Claude-CwdPayload 'ls PLAN/CANONR-09*.md' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot ls -1al ci stem';   json = (Claude-CwdPayload 'ls -1al PLAN/canonr-0921*' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot ls -la 2>null';     json = (Claude-CwdPayload 'ls -la PLAN/CANONR-09*.md 2>/dev/null' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot ls | head -n 5';    json = (Claude-CwdPayload 'ls PLAN/CANONR-09*.md | head -n 5' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --limit <N> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot ls -1 2>n | h -5';  json = (Claude-CwdPayload 'ls -1 PLAN/CANONR-09*.md 2>/dev/null | head -5' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --limit <N> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot ls -lt';            json = (Claude-CwdPayload 'ls -lt PLAN/CANONR-09*.md' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --sort mtime --desc --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot ls -lat 2>null';    json = (Claude-CwdPayload 'ls -lat PLAN/CANONR-09*.md 2>/dev/null' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --sort mtime --desc --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot ls -lt 2>n | h';    json = (Claude-CwdPayload 'ls -lt PLAN/CANONR-09*.md 2>/dev/null | head -n 5' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --sort mtime --desc --limit <N> --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot ls ? wildcard';     json = (Claude-CwdPayload 'ls PLAN/a?.txt' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot ls quoted drive';   json = (Claude-CwdPayload 'ls "C:\my dir\CANONR-*.md"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot cd && ls glob';     json = (Claude-CwdPayload 'cd repo && ls PLAN/CANONR-09*.md' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot pwsh -c ls glob';   json = (Claude-CwdPayload 'pwsh -NoProfile -Command "ls PLAN/CANONR-09*.md"' $pilotOptInDir); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 mcp ls glob';             json = (Claude-CwdPayload 'ls PLAN/CANONR-09*.md' $pilotOptInDir); expectExit = 2; orderBefore = @('filedo MCP list(path=<dir>, depth=1, name=["<leaf-glob>"], type="all")', 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 mcp ls -lt | head';       json = (Claude-CwdPayload 'ls -lt PLAN/CANONR-09*.md | head -n 5' $pilotOptInDir); expectExit = 2; orderBefore = @('filedo MCP list(path=<dir>, depth=1, name=["<leaf-glob>"], type="all", sort="mtime", desc=true, limit=<N>)', 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --sort mtime --desc --limit <N> --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 agy deny ls glob';        json = (Agy-CwdPayload 'ls PLAN/CANONR-09*.md' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo list <dir> --depth 1 --name \"<leaf-glob>\" --type all --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1098 pilot gci default';       json = (Claude-CwdPayload 'Get-ChildItem PLAN/CANONR-09*.md' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot gci -File';         json = (Claude-CwdPayload 'gci PLAN/CANONR-09*.md -File' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type file --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot gci -File -Path';   json = (Claude-CwdPayload 'gci -File -Path PLAN/CANONR-09*.md' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type file --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot gci -Directory';    json = (Claude-CwdPayload 'Get-ChildItem PLAN/CANONR-09* -Directory' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type dir --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot gci -Dir';          json = (Claude-CwdPayload 'gci -Dir PLAN/CANONR-09*' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type dir --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot gci quoted drive';  json = (Claude-CwdPayload "Get-ChildItem 'C:\my dir\*.md' -File" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type file --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot gci bare *.ps1';    json = (Claude-CwdPayload 'gci *.ps1' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot gci 2>$null';       json = (Claude-CwdPayload 'gci PLAN/CANONR-09*.md 2>$null' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot gci piped Select';  json = (Claude-CwdPayload 'Get-ChildItem PLAN/CANONR-09*.md | Select-Object Name,Length,LastWriteTime' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot gci piped mtime 3'; json = (Claude-CwdPayload 'Get-ChildItem PLAN/CANONR-09*.md -File | Sort-Object LastWriteTime -Descending | Select-Object -First 3 -ExpandProperty Name' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type file --sort mtime --desc --limit 3 --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 pilot gci piped dir FT';  json = (Claude-CwdPayload 'gci PLAN/CANONR-09*.md -Directory | Select-Object Name,FullName | Format-Table -AutoSize | Out-String' $pilotOptInDir 'PowerShell'); expectExit = 2; contain = 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type dir --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 mcp gci -File';           json = (Claude-CwdPayload 'gci PLAN/CANONR-09*.md -File' $pilotOptInDir 'PowerShell'); expectExit = 2; orderBefore = @('filedo MCP list(path=<dir>, depth=1, name=["<leaf-glob>"], type="file")', 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type file --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 mcp gci piped mtime 3';   json = (Claude-CwdPayload 'Get-ChildItem PLAN/CANONR-09*.md -File | Sort-Object LastWriteTime -Descending | Select-Object -First 3 Name' $pilotOptInDir 'PowerShell'); expectExit = 2; orderBefore = @('filedo MCP list(path=<dir>, depth=1, name=["<leaf-glob>"], type="file", sort="mtime", desc=true, limit=3)', 'filedo list <dir> --depth 1 --name "<leaf-glob>" --type file --sort mtime --desc --limit 3 --json'); mcpConfig = $mcpUserWith; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 agy deny gci -File';      json = (Agy-CwdPayload 'Get-ChildItem PLAN/CANONR-09*.md -File' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo list <dir> --depth 1 --name \"<leaf-glob>\" --type file --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1098 agy deny gci piped';      json = (Agy-CwdPayload 'gci PLAN/CANONR-09*.md | Select-Object Name' $pilotOptInDir); expectAgyDeny = $true; contain = 'filedo list <dir> --depth 1 --name \"<leaf-glob>\" --type all --json'; guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    @{ name = '1098 non-pilot ls warns';      json = (Claude-CwdPayload 'ls PLAN/CANONR-09*.md' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 non-pilot other warns';   json = (Claude-CwdPayload 'ls PLAN/CANONR-09*.md' $otherDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 non-pilot ls *.ps1';      json = (Claude-CwdPayload 'ls *.ps1' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 non-pilot gci -File';     json = (Claude-CwdPayload 'gci PLAN/CANONR-09*.md -File' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 non-pilot gci src/*';     json = (Claude-CwdPayload 'gci src/*' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 non-pilot gci piped';     json = (Claude-CwdPayload 'Get-ChildItem PLAN/CANONR-09*.md | Select-Object Name' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo list'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls a/*/b';           json = (Claude-CwdPayload 'ls a/*/b' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls a/*/b*.md';       json = (Claude-CwdPayload 'ls a/*/b*.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls */foo.md';        json = (Claude-CwdPayload 'ls */foo.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls a/?/b.md';        json = (Claude-CwdPayload 'ls a/?/b.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci a/*/b';          json = (Claude-CwdPayload 'gci a/*/b' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci a/*/b*.md -F';   json = (Claude-CwdPayload 'gci a/*/b*.md -File' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci a/*/b | Sel';    json = (Claude-CwdPayload 'gci a/*/b | Select-Object Name' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls **/*.md';         json = (Claude-CwdPayload 'ls src/**/*.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci **/*.md';        json = (Claude-CwdPayload 'gci src/**/*.md' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls dir*/';           json = (Claude-CwdPayload 'ls dir*/' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls PLAN/dir*/';      json = (Claude-CwdPayload 'ls PLAN/dir*/' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls -la dir*/';       json = (Claude-CwdPayload 'ls -la dir*/' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci dir*/';          json = (Claude-CwdPayload 'gci dir*/' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci PLAN/dir*/';     json = (Claude-CwdPayload 'gci PLAN/dir*/' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci dir*/ | Sel';    json = (Claude-CwdPayload 'gci dir*/ | Select-Object Name' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci backslash/';     json = (Claude-CwdPayload "gci 'PLAN\dir*\'" $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls brace leaf';      json = (Claude-CwdPayload 'ls PLAN/{a,b}*.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls brace dir';       json = (Claude-CwdPayload 'ls {src,tools}/*.ps1' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci brace';          json = (Claude-CwdPayload 'gci PLAN/{a,b}*' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci brace | Sel';    json = (Claude-CwdPayload 'gci PLAN/{a,b}* | Select-Object Name' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls bracket';         json = (Claude-CwdPayload 'ls PLAN/a[0-9]*.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci bracket';        json = (Claude-CwdPayload 'gci PLAN/a[0-9]*.md' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl f=$(ls glob)';       json = (Claude-CwdPayload 'f=$(ls PLAN/*.md)' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl files=$(ls head)';   json = (Claude-CwdPayload 'files=$(ls -1 PLAN/CANONR-09*.md 2>/dev/null | head -n 5)' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl backtick ls glob';   json = (Claude-CwdPayload 'f=`ls PLAN/*.md`' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl for $(ls glob)';     json = (Claude-CwdPayload 'for f in $(ls PLAN/*.md); do echo $f; done' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl for do ls var';      json = (Claude-CwdPayload 'for d in a b; do ls "$d"/*.md; done' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl $files = gci';       json = (Claude-CwdPayload '$files = Get-ChildItem PLAN/*.md' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl foreach gci';        json = (Claude-CwdPayload 'foreach ($f in Get-ChildItem PLAN/*.md) { $f.Name }' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls | grep -E';       json = (Claude-CwdPayload 'ls -la PLAN/*.md | grep -E "foo|bar"' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls | awk';           json = (Claude-CwdPayload "ls -la PLAN/*.md | awk '{print `$9}'" $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls | wc -l';         json = (Claude-CwdPayload 'ls PLAN/*.md | wc -l' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls | tr';            json = (Claude-CwdPayload "ls PLAN/*.md | tr 'a-z' 'A-Z'" $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls | tail -n 5';     json = (Claude-CwdPayload 'ls PLAN/*.md | tail -n 5' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci | ForEach';      json = (Claude-CwdPayload 'Get-ChildItem PLAN/*.md | ForEach-Object { $_.Name }' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci | Where';        json = (Claude-CwdPayload 'Get-ChildItem PLAN/*.md | Where-Object Length -gt 100' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci | Select-Str';   json = (Claude-CwdPayload 'Get-ChildItem PLAN/*.md | Select-String foo' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci | Measure';      json = (Claude-CwdPayload 'Get-ChildItem PLAN/*.md | Measure-Object Length -Sum' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls -R glob';         json = (Claude-CwdPayload 'ls -R PLAN/*.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls -d glob';         json = (Claude-CwdPayload 'ls -d PLAN/*.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls -lrt glob';       json = (Claude-CwdPayload 'ls -lrt PLAN/*.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls -lS glob';        json = (Claude-CwdPayload 'ls -lS PLAN/*.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls two globs';       json = (Claude-CwdPayload 'ls PLAN/*.md tools/*.ps1' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci -Recurse glob';  json = (Claude-CwdPayload 'gci PLAN/*.md -Recurse' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci glob -Filter';   json = (Claude-CwdPayload "gci 'PLAN/*.md' -Filter 'FILEDO-*'" $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci glob -F | Sel';  json = (Claude-CwdPayload "gci PLAN/*.md -Filter 'FILEDO-*' | Select-Object Name" $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci -LiteralPath';   json = (Claude-CwdPayload "gci -LiteralPath 'PLAN/*.md'" $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci -LitPath | Sel'; json = (Claude-CwdPayload "gci -LiteralPath 'PLAN/*.md' | Select-Object Name" $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci -File -Dir';     json = (Claude-CwdPayload 'gci PLAN/*.md -File -Directory' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci -Exclude';       json = (Claude-CwdPayload 'gci PLAN/*.md -Exclude foo' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci Env:*';          json = (Claude-CwdPayload 'gci Env:*' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci HKLM:*';         json = (Claude-CwdPayload 'gci HKLM:\SOFTWARE\*' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci Cert:* | Sel';   json = (Claude-CwdPayload 'gci Cert:\* | Select-Object Name' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls /proc/*';         json = (Claude-CwdPayload 'ls /proc/*' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls "$dir/*.md"';     json = (Claude-CwdPayload 'ls "$dir/*.md"' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl ls ~/*.md';          json = (Claude-CwdPayload 'ls ~/*.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl gci C:*.md';         json = (Claude-CwdPayload 'gci C:*.md' $pilotOptInDir 'PowerShell'); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl adb ls glob';        json = (Claude-CwdPayload 'adb shell ls /sdcard/*.jpg' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl fallback comment';   json = (Claude-CwdPayload 'ls PLAN/*.md # filedo: refused exit 11' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl || fallback';        json = (Claude-CwdPayload 'filedo list PLAN --depth 1 --name "*.md" --type all --json || ls PLAN/*.md' $pilotOptInDir); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = '1098 excl filedo absent';      json = (Claude-CwdPayload 'ls PLAN/*.md' $pilotOptInDir); expectExit = 0; anyStdout = $true; guard = '1'; pathOverride = $fakeBinEmpty }
    # Shell file reading and searching (CANONR-1422): refused on the first pipeline stage only.
    @{ name = 'sr cat'; json = (Claude-CwdPayload 'cat a.md' $pilotDir 'Bash'); expectExit = 2; contain = 'filedo read-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr sed -n'; json = (Claude-CwdPayload 'sed -n ''10,40p'' a.md' $pilotDir 'Bash'); expectExit = 2; contain = 'filedo read-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr head'; json = (Claude-CwdPayload 'head -20 a.md' $pilotDir 'Bash'); expectExit = 2; contain = 'filedo read-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr cat pipe grep'; json = (Claude-CwdPayload 'cat a.md | grep x' $pilotDir 'Bash'); expectExit = 2; contain = 'filedo read-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr grep -v'; json = (Claude-CwdPayload 'grep -v foo a.log' $pilotDir 'Bash'); expectExit = 2; contain = 'filedo find-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr rg tree'; json = (Claude-CwdPayload 'rg -n foo src/' $pilotDir 'Bash'); expectExit = 2; contain = 'filedo find-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr sls'; json = (Claude-CwdPayload 'Select-String -Path a.md -Pattern foo' $pilotDir 'PowerShell'); expectExit = 2; contain = 'filedo find-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr gc pipe sls'; json = (Claude-CwdPayload 'gc a.md | Select-String foo' $pilotDir 'PowerShell'); expectExit = 2; contain = 'filedo read-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr git pipe grep'; json = (Claude-CwdPayload 'git log | grep fix' $pilotDir); expectExit = 0; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr ps pipe grep'; json = (Claude-CwdPayload 'ps aux | grep node' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'system/process/OS queries'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr cat pipe jq'; json = (Claude-CwdPayload 'cat a.json | jq .' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'filedo data validate'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr cat redirect'; json = (Claude-CwdPayload 'cat a b > c' $pilotDir); expectExit = 0; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr grep -q'; json = (Claude-CwdPayload 'grep -q foo a.md && echo y' $pilotDir); expectExit = 0; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr grep stdin'; json = (Claude-CwdPayload 'grep foo' $pilotDir); expectExit = 0; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr cat var'; json = (Claude-CwdPayload 'cat "$f"' $pilotDir); expectExit = 0; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr cat tmp'; json = (Claude-CwdPayload 'cat /tmp/x.log' $pilotDir); expectExit = 0; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr sed transform'; json = (Claude-CwdPayload 'sed ''s/a/b/'' f.txt' $pilotDir); expectExit = 0; expectWarn = $true; contain = 'Call is allowed'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'sr grep pipe wc'; json = (Claude-CwdPayload 'grep foo a.md | wc -l' $pilotDir); expectExit = 0; guard = '1'; pathOverride = $fakeBinWith }
)

$envNames = @('SZA_HOOKS_OFF', 'SZA_NO_OWN_PROGRAMS_NUDGE', 'SZA_OWN_PROGRAMS_FAMILIES', 'SZA_OWN_PROGRAMS_GUARD', 'SZA_NO_OWN_PROGRAMS_GUARD', 'SZA_OWN_PROGRAMS_FALLBACK', 'SZA_TICKET_SOURCE', 'CLAUDE_PROJECT_DIR', 'SZA_PROJECT_ROOT', 'SZA_USER_ENV_FILE', 'SZA_MCP_CONFIG_FILE', 'SZA_PQ_TRIAL_CONTEXT', 'PATH')

function Invoke-HookInProcess($c) {
    Set-StrictMode -Off
    $saved = @{}
    foreach ($k in $envNames) { $saved[$k] = [Environment]::GetEnvironmentVariable($k) }
    $oldIn = [Console]::In; $oldOut = [Console]::Out; $oldErr = [Console]::Error
    $stdout = [IO.StringWriter]::new(); $stderr = [IO.StringWriter]::new()
    try {
        foreach ($k in $envNames) {
            if ($k -ne 'PATH') { [Environment]::SetEnvironmentVariable($k, $null) }
        }
        if ($c.ContainsKey('hooksOff')) { [Environment]::SetEnvironmentVariable('SZA_HOOKS_OFF', [string]$c.hooksOff) }
        if ($c.ContainsKey('envOff')) { [Environment]::SetEnvironmentVariable('SZA_NO_OWN_PROGRAMS_NUDGE', [string]$c.envOff) }
        if ($c.ContainsKey('envFamilies')) { [Environment]::SetEnvironmentVariable('SZA_OWN_PROGRAMS_FAMILIES', [string]$c.envFamilies) }
        if ($c.ContainsKey('guard')) { [Environment]::SetEnvironmentVariable('SZA_OWN_PROGRAMS_GUARD', [string]$c.guard) }
        if ($c.ContainsKey('noGuard')) { [Environment]::SetEnvironmentVariable('SZA_NO_OWN_PROGRAMS_GUARD', [string]$c.noGuard) }
        if ($c.ContainsKey('fallback')) { [Environment]::SetEnvironmentVariable('SZA_OWN_PROGRAMS_FALLBACK', [string]$c.fallback) }
        if ($c.ContainsKey('ticketSource')) { [Environment]::SetEnvironmentVariable('SZA_TICKET_SOURCE', [string]$c.ticketSource) }
        [Environment]::SetEnvironmentVariable('SZA_USER_ENV_FILE', $(if ($c.ContainsKey('userScope')) { [string]$c.userScope } else { $noUserScope }))
        [Environment]::SetEnvironmentVariable('SZA_MCP_CONFIG_FILE', $(if ($c.ContainsKey('mcpConfig')) { [string]$c.mcpConfig } else { $noMcpConfig }))
        if ($c.ContainsKey('trialContext')) { [Environment]::SetEnvironmentVariable('SZA_PQ_TRIAL_CONTEXT', [string]$c.trialContext) }
        if ($c.ContainsKey('pathOverride')) { [Environment]::SetEnvironmentVariable('PATH', [string]$c.pathOverride) }
        [Console]::SetIn([IO.StringReader]::new([string]$c.json))
        [Console]::SetOut($stdout)
        [Console]::SetError($stderr)
        $global:LASTEXITCODE = 0
        $piped = @(& $hookScript) -join "`n"
        $code = $global:LASTEXITCODE
    }
    finally {
        [Console]::SetIn($oldIn); [Console]::SetOut($oldOut); [Console]::SetError($oldErr)
        foreach ($k in $envNames) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    }
    return [pscustomobject]@{
        case   = $c
        code   = $code
        stdout = ($piped + $stdout.ToString()).Trim()
        stderr = $stderr.ToString().Trim()
    }
}

try {
# Run the matrix in-process for fast execution (< 5 s); smoke 2 real subprocess exits below.
$results = [System.Collections.Generic.List[object]]::new()
foreach ($c in $cases) {
    $results.Add((Invoke-HookInProcess $c))
}
$procSmoke = @(
    @{ name = 'proc smoke guard exit 2';      json = (Claude-CwdPayload 'du -sh .' $pilotDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; pathOverride = $fakeBinWith }
    @{ name = 'proc smoke mcp-first exit 2';  json = (Claude-CwdPayload 'du -sh .' $pilotDir); expectExit = 2; contain = 'filedo MCP sizes(path=<dir>)'; orderBefore = @('filedo MCP sizes(', 'filedo sizes <dir> --json'); mcpConfig = $mcpUserWith; pathOverride = $fakeBinWith }
    @{ name = 'proc smoke user-scope guard';  json = (Claude-CwdPayload 'du -sh .' $otherDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; userScope = $userGuardOn; pathOverride = $fakeBinWith }
    @{ name = 'proc smoke allow exit 0';      json = (Claude-CwdPayload 'git status' $pilotDir); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
)
$procResults = $procSmoke | ForEach-Object -ThrottleLimit 4 -Parallel {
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
    foreach ($k in @('SZA_HOOKS_OFF', 'SZA_NO_OWN_PROGRAMS_NUDGE', 'SZA_OWN_PROGRAMS_FAMILIES', 'SZA_OWN_PROGRAMS_GUARD', 'SZA_NO_OWN_PROGRAMS_GUARD', 'SZA_OWN_PROGRAMS_FALLBACK', 'SZA_TICKET_SOURCE', 'SZA_PQ_TRIAL_CONTEXT', 'CLAUDE_PROJECT_DIR', 'SZA_PROJECT_ROOT')) {
        $psi.Environment.Remove($k) | Out-Null
    }
    $psi.Environment['SZA_USER_ENV_FILE'] = if ($c.ContainsKey('userScope')) { [string]$c.userScope } else { [string]$using:noUserScope }
    $psi.Environment['SZA_MCP_CONFIG_FILE'] = if ($c.ContainsKey('mcpConfig')) { [string]$c.mcpConfig } else { [string]$using:noMcpConfig }
    if ($c.ContainsKey('pathOverride')) { $psi.Environment['PATH'] = [string]$c.pathOverride }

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
foreach ($pr in $procResults) { $results.Add($pr) }

$passed = 0
$failed = 0
foreach ($r in $results) {
    $c = $r.case
    $err = $null
    $expectedExit = if ($c.ContainsKey('expectExit')) { [int]$c.expectExit } else { 0 }
    $isAgy = $c.ContainsKey('agy') -and [bool]$c.agy
    $isAgyDeny = $c.ContainsKey('expectAgyDeny') -and [bool]$c.expectAgyDeny
    if ($r.code -ne $expectedExit) {
        $err = "exit expected: $expectedExit | actual: $($r.code) (out=$($r.stdout) err=$($r.stderr))"
    }
    elseif ($expectedExit -eq 2) {
        if ($c.ContainsKey('contain') -and $r.stderr -notmatch [regex]::Escape($c.contain)) {
            $err = "expected stderr containing '$($c.contain)' | actual: $($r.stderr)"
        }
        elseif ($c.ContainsKey('notContain') -and $r.stderr -match [regex]::Escape($c.notContain)) {
            $err = "expected stderr NOT containing '$($c.notContain)' | actual: $($r.stderr)"
        }
        elseif ($c.ContainsKey('orderBefore')) {
            $pFirst = $r.stderr.IndexOf([string]$c.orderBefore[0], [StringComparison]::Ordinal)
            $pSecond = $r.stderr.IndexOf([string]$c.orderBefore[1], [StringComparison]::Ordinal)
            if ($pFirst -lt 0 -or $pSecond -lt 0 -or $pFirst -ge $pSecond) {
                $err = "expected '$($c.orderBefore[0])' before '$($c.orderBefore[1])' | actual: $($r.stderr)"
            }
        }
    }
    elseif ($isAgyDeny) {
        if ($r.stdout -notmatch '"decision":"deny"' -or ($c.ContainsKey('contain') -and $r.stdout -notmatch [regex]::Escape($c.contain))) {
            $err = "expected agy deny containing '$(if ($c.ContainsKey('contain')) { $c.contain })' | actual: $($r.stdout)"
        }
        elseif ($c.ContainsKey('notContain') -and $r.stdout -match [regex]::Escape($c.notContain)) {
            $err = "expected agy deny NOT containing '$($c.notContain)' | actual: $($r.stdout)"
        }
        elseif ($c.ContainsKey('orderBefore')) {
            $pFirst = $r.stdout.IndexOf([string]$c.orderBefore[0], [StringComparison]::Ordinal)
            $pSecond = $r.stdout.IndexOf([string]$c.orderBefore[1], [StringComparison]::Ordinal)
            if ($pFirst -lt 0 -or $pSecond -lt 0 -or $pFirst -ge $pSecond) {
                $err = "expected '$($c.orderBefore[0])' before '$($c.orderBefore[1])' | actual: $($r.stdout)"
            }
        }
    }
    elseif ($isAgy) {
        if ($c.ContainsKey('expectWarn') -and $c.expectWarn) {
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
        if ($c.ContainsKey('expectWarn') -and $c.expectWarn) {
            if ($r.stdout -notmatch [regex]::Escape($c.contain)) {
                $err = "expected warning containing '$($c.contain)' | actual: $($r.stdout)"
            }
        }
        elseif (-not $c.ContainsKey('anyStdout')) {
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
    if (Test-Path -LiteralPath $tmpRoot) { Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
