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
# Stand-in for User scope (SZA_USER_ENV_FILE): absent by default, so the machine's own switches never leak in.
$noUserScope = Join-Path ([IO.Path]::GetTempPath()) ('sza-userscope-missing-' + [guid]::NewGuid().ToString('N'))

# Isolated temp dirs for per-project pilot switch and PATH-absent filedo checks.
$tmpRoot = Join-Path ([IO.Path]::GetTempPath()) ('sza-nudge-guard-' + [guid]::NewGuid().ToString('N'))
$pilotDir = Join-Path $tmpRoot 'pilot'
$pilotSub = Join-Path $pilotDir 'sub'
$pilotOptInDir = Join-Path $tmpRoot 'pilot-optin'
$pilotOptInSub = Join-Path $pilotOptInDir 'sub'
$pilotOnlyDir = Join-Path $tmpRoot 'pilot-only'
$pilotBadTypeDir = Join-Path $tmpRoot 'pilot-badtype'
$otherDir = Join-Path $tmpRoot 'other'
$fakeBinWith = Join-Path $tmpRoot 'bin-with'
$fakeBinEmpty = Join-Path $tmpRoot 'bin-empty'
foreach ($d in @($pilotSub, $pilotOptInSub, $pilotOnlyDir, $pilotBadTypeDir, $otherDir, $fakeBinWith, $fakeBinEmpty)) {
    [void][IO.Directory]::CreateDirectory($d)
}
[IO.File]::WriteAllText((Join-Path $pilotDir '.sza-profile.json'), '{"version":"1","ownProgramsGuard":true}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $pilotOptInDir '.sza-profile.json'), '{"version":"1","ownProgramsGuard":true,"ownProgramsGuardPilot":true}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $pilotOnlyDir '.sza-profile.json'), '{"version":"1","ownProgramsGuardPilot":true}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $pilotBadTypeDir '.sza-profile.json'), '{"version":"1","ownProgramsGuard":true,"ownProgramsGuardPilot":"true"}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $otherDir '.sza-profile.json'), '{"version":"1"}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $fakeBinWith 'filedo.exe'), '', [System.Text.UTF8Encoding]::new($false))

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
    @{ name = 'guard gci multi-path allows';  json = (Claude-CwdPayload 'Get-ChildItem cmd,. -Directory' $otherDir 'PowerShell');         expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci multi-Filter ok';    json = (Claude-CwdPayload "Get-ChildItem PLAN,PLAN/DONE -Filter 'FILEDO-1105*'" $otherDir 'PowerShell'); expectExit = 0; expectWarn = $false;                   guard = '1'; pathOverride = $fakeBinWith }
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
    @{ name = 'guard find multi-root allows'; json = (Claude-Payload 'find /p/a /c/b -name "spec-draft*"');                              expectExit = 0; expectWarn = $false;                                guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard find pipe -o no bleed';  json = (Claude-Payload 'find . -name "*.go" | sort -o out.txt');                           expectExit = 2; contain = 'filedo list <dir> --name <glob> --type all --json'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard Get-WinEvent refuses';   json = (Claude-CwdPayload 'Get-WinEvent -LogName Application -MaxEvents 10' $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo query events --log <name>'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard Get-EventLog System';    json = (Claude-CwdPayload 'Get-EventLog -LogName System -Newest 5' $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo query events --log <name>'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard wevtutil qe refuses';    json = (Claude-Payload 'wevtutil qe System /c:5');                                          expectExit = 2; contain = 'filedo query events --log <name>';       guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard Win32_Process refuses';  json = (Claude-CwdPayload 'Get-CimInstance Win32_Process' $otherDir 'PowerShell');          expectExit = 2; contain = 'filedo query processes';                 guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gproc details refuses';  json = (Claude-CwdPayload 'Get-Process | Select-Object Name,Id,Path' $otherDir 'PowerShell'); expectExit = 2; contain = 'filedo query processes';               guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard wmic process refuses';   json = (Claude-Payload 'wmic process get name,commandline');                                expectExit = 2; contain = 'filedo query processes';                 guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard advisory cp stays warn'; json = (Claude-Payload 'cp -r src dst');                                                    expectWarn = $true; contain = 'filedo copy';                          guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard gci plain stays warn';   json = (Claude-CwdPayload 'Get-ChildItem src' $otherDir 'PowerShell');                       expectWarn = $true; contain = 'filedo list';                          guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'guard agy deny payload';       json = (Agy-CwdPayload 'du -sh .' $otherDir);                                               expectAgyDeny = $true; contain = 'filedo sizes <dir> --json';       guard = '1'; pathOverride = $fakeBinWith; agy = $true }
    # Proven-unequal and non-FileDO steps never refuse (exit 0).
    @{ name = 'guard allows trailing dot';    json = (Claude-CwdPayload 'Get-ChildItem "C:\tmp\bad." -Recurse' $pilotDir 'PowerShell');  expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows trailing space';  json = (Claude-CwdPayload 'du -sh "C:\tmp\bad "' $pilotDir);                               expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
    @{ name = 'guard allows LastWriteTime';   json = (Claude-CwdPayload 'Get-ChildItem src -Recurse | Select-Object Name,LastWriteTime' $pilotDir 'PowerShell'); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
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
    @{ name = 'guard allows rg search';       json = (Claude-CwdPayload 'rg -n foo src/' $pilotDir);                                      expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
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
    @{ name = 'inline fallback env allows';   json = (Claude-CwdPayload 'SZA_OWN_PROGRAMS_FALLBACK=1 du -sh .' $pilotDir);                 expectWarn = $true; contain = 'filedo sizes'; pathOverride = $fakeBinWith }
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
    @{ name = '0946 rg FileSystemWatcher ok'; json = (Claude-Payload 'rg FileSystemWatcher src/');                                         expectWarn = $false; contain = '';                    agy = $false }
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
    @{ name = 'tx pass sed -n read lines';    json = (Claude-CwdPayload "sed -n '1,10p' f.txt" $pilotOptInDir);                           expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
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
    @{ name = 'tx pass python write_text';    json = (Claude-CwdPayload "python -c `"p.write_text(p.read_text().replace('a','b'))`"" $pilotOptInDir); expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass pwsh Set-Content';     json = (Claude-CwdPayload "(Get-Content f.txt) -replace 'a','b' | Set-Content f.txt" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass pwsh WriteAllText';    json = (Claude-CwdPayload "File::WriteAllText('f.txt', [IO.File]::ReadAllText('f.txt').Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass pwsh IO.File WriteAll'; json = (Claude-CwdPayload "[IO.File]::WriteAllText('f.txt', [IO.File]::ReadAllText('f.txt').Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'tx pass pwsh Sys.IO WriteAll'; json = (Claude-CwdPayload "[System.IO.File]::WriteAllText('f.txt', [System.IO.File]::ReadAllText('f.txt').Replace('a','b'))" $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'filedo replace-text'; guard = '1'; pathOverride = $fakeBinWith }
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
    @{ name = 'ch non-pilot sha256sum warns'; json = (Claude-CwdPayload 'sha256sum a.txt' $pilotDir);                                      expectExit = 0; expectWarn = $true; contain = 'filedo hash'; guard = '1'; pathOverride = $fakeBinWith }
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
    @{ name = 'wp non-pilot sleep warns';     json = (Claude-CwdPayload 'sleep 2' $pilotDir);                                              expectExit = 0; expectWarn = $true; contain = 'filedo wait'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pass sleep 0';              json = (Claude-CwdPayload 'sleep 0' $pilotOptInDir);                                         expectExit = 0; expectWarn = $true; contain = 'filedo wait'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pass sleep 0s';             json = (Claude-CwdPayload 'sleep 0s' $pilotOptInDir);                                        expectExit = 0; expectWarn = $true; contain = 'filedo wait'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pass sleep infinity';       json = (Claude-CwdPayload 'sleep infinity' $pilotOptInDir);                                  expectExit = 0; expectWarn = $true; contain = 'filedo wait'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pass Start-Sleep 0';        json = (Claude-CwdPayload 'Start-Sleep -Seconds 0' $pilotOptInDir 'PowerShell');             expectExit = 0; expectWarn = $true; contain = 'filedo wait'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pass Start-Sleep Duration'; json = (Claude-CwdPayload 'Start-Sleep -Duration $ts' $pilotOptInDir 'PowerShell');          expectExit = 0; expectWarn = $true; contain = 'filedo wait'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'wp pass timeout /t silent';    json = (Claude-CwdPayload 'timeout /t 1 /nobreak' $pilotOptInDir);                           expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    # data_ops pilot rules (CANONR-0854)
    @{ name = 'do pilot Add-Content jsonl';   json = (Claude-CwdPayload "Add-Content log.jsonl '{`"id`":2}'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = "filedo data append <file.jsonl> --record '<json>' --json"; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'do pilot ac -LiteralPath';     json = (Claude-CwdPayload "ac -LiteralPath a.jsonl -Value '{`"k`":`"v`"}'" $pilotOptInDir 'PowerShell'); expectExit = 2; contain = "filedo data append <file.jsonl> --record '<json>' --json"; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'do non-pilot ac warns';        json = (Claude-CwdPayload "Add-Content log.jsonl '{`"id`":2}'" $pilotDir 'PowerShell');      expectExit = 0; expectWarn = $true; contain = 'filedo data'; guard = '1'; pathOverride = $fakeBinWith }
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
    @{ name = 'fm non-pilot Unblock warns';   json = (Claude-CwdPayload 'Unblock-File app.zip' $pilotDir 'PowerShell');                    expectExit = 0; expectWarn = $true; contain = 'filedo unblock'; guard = '1'; pathOverride = $fakeBinWith }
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
    @{ name = 'nf non-pilot netstat warns';   json = (Claude-CwdPayload 'netstat -ano' $pilotDir);                                         expectExit = 0; expectWarn = $true; contain = 'filedo query ports'; guard = '1'; pathOverride = $fakeBinWith }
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
    @{ name = 'ab non-pilot tar warns';       json = (Claude-CwdPayload 'tar -tzf a.tar.gz' $pilotDir);                                    expectExit = 0; expectWarn = $true; contain = 'archives/backups'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab pass Expand no -Force';     json = (Claude-CwdPayload 'Expand-Archive a.zip -DestinationPath out' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'archives/backups'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab pass Compress-Archive';     json = (Claude-CwdPayload 'Compress-Archive -Path src -DestinationPath a.zip' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $true; contain = 'archives/backups'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab pass tar -xzf';             json = (Claude-CwdPayload 'tar -xzf a.tar.gz -C out' $pilotOptInDir);                        expectExit = 0; expectWarn = $true; contain = 'archives/backups'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab pass tar.xz list';          json = (Claude-CwdPayload 'tar -tf a.tar.xz' $pilotOptInDir);                                expectExit = 0; expectWarn = $true; contain = 'archives/backups'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'ab pass 7z';                   json = (Claude-CwdPayload '7z l a.7z' $pilotOptInDir);                                       expectExit = 0; expectWarn = $true; contain = 'archives/backups'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'lw pilot tail -n 0 -F';        json = (Claude-CwdPayload 'tail -n 0 -F g.log' $pilotOptInDir);                              expectExit = 2; contain = 'filedo tail <file> --quiet'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'lw pilot gc -Wait -Tail 0';    json = (Claude-CwdPayload 'Get-Content g.log -Wait -Tail 0' $pilotOptInDir 'PowerShell');    expectExit = 2; contain = 'filedo tail <file> --quiet'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'lw pilot gc -Wait';            json = (Claude-CwdPayload 'Get-Content g.log -Wait' $pilotOptInDir 'PowerShell');            expectExit = 2; contain = 'filedo tail <file> --from-start --quiet'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'lw pass tail -f';              json = (Claude-CwdPayload 'tail -f g.log' $pilotOptInDir);                                   expectExit = 0; expectWarn = $true; contain = 'locks/watch/tail'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'lw pass tail in pipe';         json = (Claude-CwdPayload 'tail -n 0 -F g.log | grep x' $pilotOptInDir);                     expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'lw pass gc -Wait -Tail 5';     json = (Claude-CwdPayload 'Get-Content g.log -Wait -Tail 5' $pilotOptInDir 'PowerShell');    expectExit = 0; expectWarn = $true; contain = 'locks/watch/tail'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'pm pass Stop-Process -Id';     json = (Claude-CwdPayload 'Stop-Process -Id 1234 -Force' $pilotOptInDir 'PowerShell');       expectExit = 0; expectWarn = $true; contain = '--name <exe>'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'pm pass taskkill /IM';         json = (Claude-CwdPayload 'taskkill /F /IM app.exe' $pilotOptInDir);                         expectExit = 0; expectWarn = $true; contain = 'filedo process stop'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'pm pass taskkill /PID';        json = (Claude-CwdPayload 'taskkill /F /PID 1234' $pilotOptInDir);                           expectExit = 0; expectWarn = $true; contain = 'filedo process stop'; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'pr pass RunAs';                json = (Claude-CwdPayload 'Start-Process pwsh -Verb RunAs -Wait' $pilotOptInDir 'PowerShell'); expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'pr pass window program';       json = (Claude-CwdPayload 'Start-Process notepad' $pilotOptInDir 'PowerShell');              expectExit = 0; expectWarn = $false; guard = '1'; pathOverride = $fakeBinWith }
    @{ name = 'pr pass timeout cmd';          json = (Claude-CwdPayload 'timeout 30s make test' $pilotOptInDir);                           expectExit = 0; expectWarn = $true; contain = 'filedo run'; guard = '1'; pathOverride = $fakeBinWith }
)

$envNames = @('SZA_HOOKS_OFF', 'SZA_NO_OWN_PROGRAMS_NUDGE', 'SZA_OWN_PROGRAMS_FAMILIES', 'SZA_OWN_PROGRAMS_GUARD', 'SZA_NO_OWN_PROGRAMS_GUARD', 'SZA_OWN_PROGRAMS_FALLBACK', 'SZA_TICKET_SOURCE', 'CLAUDE_PROJECT_DIR', 'SZA_PROJECT_ROOT', 'SZA_USER_ENV_FILE', 'PATH')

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
    @{ name = 'proc smoke user-scope guard';  json = (Claude-CwdPayload 'du -sh .' $otherDir); expectExit = 2; contain = 'filedo sizes <dir> --json'; userScope = $userGuardOn; pathOverride = $fakeBinWith }
    @{ name = 'proc smoke allow exit 0';      json = (Claude-CwdPayload 'git status' $pilotDir); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
)
$procResults = $procSmoke | ForEach-Object -ThrottleLimit 3 -Parallel {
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
    foreach ($k in @('SZA_HOOKS_OFF', 'SZA_NO_OWN_PROGRAMS_NUDGE', 'SZA_OWN_PROGRAMS_FAMILIES', 'SZA_OWN_PROGRAMS_GUARD', 'SZA_NO_OWN_PROGRAMS_GUARD', 'SZA_OWN_PROGRAMS_FALLBACK', 'SZA_TICKET_SOURCE', 'CLAUDE_PROJECT_DIR', 'SZA_PROJECT_ROOT')) {
        $psi.Environment.Remove($k) | Out-Null
    }
    $psi.Environment['SZA_USER_ENV_FILE'] = if ($c.ContainsKey('userScope')) { [string]$c.userScope } else { [string]$using:noUserScope }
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
        if ($r.stderr -notmatch [regex]::Escape($c.contain)) {
            $err = "expected stderr containing '$($c.contain)' | actual: $($r.stderr)"
        }
    }
    elseif ($isAgyDeny) {
        if ($r.stdout -notmatch '"decision":"deny"' -or $r.stdout -notmatch [regex]::Escape($c.contain)) {
            $err = "expected agy deny containing '$($c.contain)' | actual: $($r.stdout)"
        }
    }
    elseif ($isAgy) {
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
    if (Test-Path -LiteralPath $tmpRoot) { Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
