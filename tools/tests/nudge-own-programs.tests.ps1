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

# Isolated temp dirs for per-project pilot switch and PATH-absent filedo checks.
$tmpRoot = Join-Path ([IO.Path]::GetTempPath()) ('sza-nudge-guard-' + [guid]::NewGuid().ToString('N'))
$pilotDir = Join-Path $tmpRoot 'pilot'
$pilotSub = Join-Path $pilotDir 'sub'
$otherDir = Join-Path $tmpRoot 'other'
$fakeBinWith = Join-Path $tmpRoot 'bin-with'
$fakeBinEmpty = Join-Path $tmpRoot 'bin-empty'
foreach ($d in @($pilotSub, $otherDir, $fakeBinWith, $fakeBinEmpty)) {
    [void][IO.Directory]::CreateDirectory($d)
}
[IO.File]::WriteAllText((Join-Path $pilotDir '.sza-profile.json'), '{"version":"1","ownProgramsGuard":true}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $otherDir '.sza-profile.json'), '{"version":"1"}', [System.Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $fakeBinWith 'filedo.exe'), '', [System.Text.UTF8Encoding]::new($false))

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
    @{ name = '0946 find mtime delete warns'; json = (Claude-CwdPayload 'find logs -mtime +7 -delete' $pilotDir);                          expectExit = 0; expectWarn = $true; contain = 'filedo unblock|link|prune'; pathOverride = $fakeBinWith }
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
)

$envNames = @('SZA_HOOKS_OFF', 'SZA_NO_OWN_PROGRAMS_NUDGE', 'SZA_OWN_PROGRAMS_FAMILIES', 'SZA_OWN_PROGRAMS_GUARD', 'SZA_NO_OWN_PROGRAMS_GUARD', 'SZA_OWN_PROGRAMS_FALLBACK', 'SZA_TICKET_SOURCE', 'CLAUDE_PROJECT_DIR', 'SZA_PROJECT_ROOT', 'PATH')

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
    @{ name = 'proc smoke allow exit 0';      json = (Claude-CwdPayload 'git status' $pilotDir); expectExit = 0; expectWarn = $false; pathOverride = $fakeBinWith }
)
$procResults = $procSmoke | ForEach-Object -ThrottleLimit 2 -Parallel {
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
