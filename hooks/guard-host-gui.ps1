<#
guard-host-gui.ps1 - PreToolUse hook (Claude Code Bash, Muse Code powershell via muse-tool-call.ps1,
and Antigravity), shipped by the sza plugin.

Refuses running GUI `--selftest` / `-SelfTest` commands or WPF/WinForms/SelfTest* test harnesses directly
on the owner's host desktop outside `windows-stage.ps1` (CANONR-0666), a change of this PC's power state
without the owner's word (CANONR-1430), and raw `adb shell` commands that raise volume, toggle mute, or
mutate ring/alarm streams without the owner's word (CANONR-1491).

Canon home: TESTING_AND_QA.md section 4 ("A Windows visual check runs on the stage machine, not on the
owner's desktop") and skills/windows-stage/SKILL.md.

What it refuses:
  1. Direct `--selftest` / `--self-test` / `-SelfTest` / `/selftest` invocation on the host.
  2. Inline WPF/WinForms assembly loads, window/dialog creation or run (`PresentationFramework`,
     `PresentationCore`, `System.Windows.Forms`, `ShowDialog`, `Application::Run`, `MessageBox::Show`),
     or direct `SelfTest*` type/method invocation.
  3. Running a scratch `.ps1` script under `temp/` (or any `*selftest*.ps1` script) whose body loads
     WPF/WinForms or invokes `SelfTest*` / `--selftest` / `-SelfTest`. Only `pwsh`/`powershell` or a direct
     path call runs it; a path named as an argument of another command (cp, rm, python) is allowed.
     3b. Running ANY .ps1 - a project's checked-in script too, also behind `long-run.ps1 -- ..` - whose code shows a
     window, captures the screen or injects input: a screen or input API call (`CopyFromScreen`, `PrintWindow`,
     `SendInput`, `SetCursorPos`, `SetForegroundWindow`, `SendKeys`, gdigrab), or a WPF/WinForms load together with a
     `Show` / `Run` / `Activate` / assembly load. A library it dot-sources from its own folder counts. A window moved off
     the screen edge is still a window. Also a test run that selects window tests (`Kind=UiForm`). Passes with
     `# owner-word: <what the owner wrote>`. Owner order 2026-12-31: a help generator did this on the owner's desktop.
  4. Shutdown, restart, sleep, hibernation, sign-out or screen-off of THIS PC: `filedo power` without `--host`,
     `shutdown`, `Restart-Computer`, `Stop-Computer`, `SetSuspendState`, `nircmd`, and the `device` verbs of CyrFlip
     and the Share Manager. A hook cannot know what the owner said, so the command carries it: it passes with
     `# owner-word: <what the owner wrote>` at its end. Another computer (`--host`, `/m`, `-ComputerName`, ssh,
     windows-host.ps1), `status`, `cancel`, `screen-on`, `wake` and `shutdown /a` pass. Canon: OWN_PROGRAMS_FIRST.md section 8.
  5. Raw `adb shell` commands that raise volume, toggle mute, or mutate ring/alarm streams:
     `(cmd media_session|media) volume` with `--set <N>` (`N > 0`), `--adj` other than `lower`, or non-media
     streams (`--stream 2`/`4`, etc.); `input keyevent` with `24`/`KEYCODE_VOLUME_UP`/`VOLUME_UP` or
     `164`/`KEYCODE_VOLUME_MUTE`/`VOLUME_MUTE`; and `settings put|delete system volume_music*` (non-zero or delete)
     or `volume_ring*`/`volume_alarm*`. Passes with `# owner-word: <what the owner wrote>`.
  6. A direct Android emulator start, which takes no slot lease: `emulator` / `emulator.exe` / the headless qemu
     program with an AVD (also through `Start-Process`, `nohup`, `filedo run --`, a nested shell, a variable holding
     the program, or a scratch script under `temp/`), `flutter emulators --launch` and `android emulator start`. The
     `boot` verb of android-device.ps1 is the way to start one. `-list-avds`, `-version`, `-help*`, `-accel-check`,
     `-webcam-list` and `-snapshot-list` pass. Passes with `# owner-word: <what the owner wrote>`.

What it allows (load-bearing):
  - Read-only volume queries and mute/lower calls: `--get`, `--stream 3 --set 0`, `--adj lower`,
    `input keyevent 25`/`KEYCODE_VOLUME_DOWN`/`VOLUME_DOWN`, `settings get`, `settings put system volume_music* 0`,
    and `dumpsys media_session` / `dumpsys audio`.
  - A console self-test: python running a readable .py file that names no GUI toolkit (CANONR-0722).
  - Calls delegated through `windows-stage.ps1` (which run on STAGING/STAGING2, not the host), including a variable set once in the same command to a plain literal ending in `windows-stage.ps1` (CANONR-1100).
  - Read-only / search / VCS / formatting commands (`git`, `rg`, `grep`, `echo`, `cat`, etc.).
  - Checked-in test suites under `tools/tests/` or `hooks/tests/`, the harness's own scripts (`tools/harness/`) and
    normal builds without `-SelfTest`.
  - A script that sends its window work to the stage itself: its code (not a comment) names `windows-stage`.
  - A console self-test: a readable .ps1 file (pwsh/powershell -File, or a direct path) that names no
    window toolkit and starts no window program (CANONR-0806).
  - Heredoc bodies (stripped before scanning), and PowerShell literal here-string bodies of a command that
    only writes files and starts nothing (CANONR-0806).
  - Explicit escape hatches: `SZA_HOOKS_OFF=1`, or `SZA_ALLOW_HOST_GUI=1` for items 1 to 3.

Contract:
  exit 2 = block the tool call (reason on stderr)
  exit 0 = allow (prints {"decision":"allow"} for Antigravity payloads)
Fail-open on any parse or IO error so a malformed payload never breaks the shell.

Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract):
  0  allow - not a host GUI selftest/harness, delegated to windows-stage, or payload unreadable.
  2  block - host GUI selftest or WPF/WinForms harness outside windows-stage.ps1, a power change of this PC
     without the owner's word, a raw adb volume-raising/mute-toggle/ring-alarm mutation without the owner's word,
     or a direct Android emulator start without the owner's word.
#>

$script:isAgy = $false

function Allow {
    if ($script:isAgy) { [Console]::Out.WriteLine('{"decision":"allow"}') }
    exit 0
}
function Deny([string]$msg) { [Console]::Error.WriteLine($msg); exit 2 }

if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE')) { Allow }
$guiAllowed = $env:SZA_ALLOW_HOST_GUI -in @('1', 'true', 'TRUE')

$fdCli = Join-Path (Split-Path $PSScriptRoot -Parent) 'tools/harness/lib/filedo-cli.ps1'
$script:HasFileDoCli = [IO.File]::Exists($fdCli) # native-guard: probes for the library before it is loaded
if ($script:HasFileDoCli) { . $fdCli }

function Get-HookFileLength([string]$Path) {
    if ($script:HasFileDoCli) {
        $WarningPreference = 'SilentlyContinue'
        $info = Get-SzaFileDoFileInfo -Path $Path
        if ($null -eq $info) { return -1L }
        return [long]$info.SizeBytes
    }
    return [long][IO.FileInfo]::new($Path).Length
}

function Read-HookText([string]$Path) {
    if ($script:HasFileDoCli) {
        $WarningPreference = 'SilentlyContinue'
        return (Get-SzaFileDoText -Path $Path -PreserveEol)
    }
    return [IO.File]::ReadAllText($Path)
}

function Remove-HeredocBodies([string]$text) {
    $lines = $text -split "`r?`n"
    $out = New-Object System.Collections.Generic.List[string]
    $tag = $null
    foreach ($line in $lines) {
        if ($null -ne $tag) {
            if ($line.Trim() -eq $tag) { $tag = $null }
            continue
        }
        $out.Add($line)
        $m = [regex]::Match($line, '(?<!<)<<-?\s*(?:''([^'']+)''|"([^"]+)"|([A-Za-z_][A-Za-z0-9_]*))(?!<)')
        if ($m.Success) {
            $tag = @($m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value | Where-Object { $_ })[0]
        }
    }
    return ($out -join "`n")
}

# A literal here-string is data only when the rest of the command writes a file and can run nothing; in any
# other case the body stays in the scan.
function Remove-WrittenHereStrings([string]$text) {
    $re = "(?ms)@'[ \t]*\r?$\n(?:.*?\n)??'@"
    if ($text -notmatch $re) { return $text }
    $rest = [regex]::Replace($text, $re, "''")
    if ($rest -notmatch '(?i)\b(?:Set-Content|Add-Content|Out-File|WriteAllText|AppendAllText)\b') { return $text }
    if ($rest -match '(?i)\b(?:pwsh|powershell|iex|Invoke-Expression|Invoke-Command|icm|Start-Process|saps|Start-Job|ScriptBlock|python|py|node|cmd|bash|sh)\b|&\s*[\$\(\{''"]|(?:^|[\s;|])\.\s+\S|\.(?:ps1|cmd|bat)\b') { return $text }
    return $rest
}

function Split-CommandSegments([string]$text) {
    $segs = New-Object System.Collections.Generic.List[object]
    $sb = New-Object System.Text.StringBuilder
    $inS = $false; $inD = $false
    $braceDepth = 0; $parenDepth = 0
    $segPrevSep = ''; $segDepth = 0
    $chars = $text.ToCharArray()
    for ($k = 0; $k -lt $chars.Length; $k++) {
        $ch = [string]$chars[$k]
        if ($inS) { if ($ch -eq "'") { $inS = $false }; [void]$sb.Append($ch); continue }
        if ($inD) { if ($ch -eq '"') { $inD = $false }; [void]$sb.Append($ch); continue }
        switch ($ch) {
            "'"  { $inS = $true; [void]$sb.Append($ch) }
            '"'  { $inD = $true; [void]$sb.Append($ch) }
            '{'  { $braceDepth++; [void]$sb.Append($ch) }
            '}'  { if ($braceDepth -gt 0) { $braceDepth-- }; [void]$sb.Append($ch) }
            '|'  {
                [void]$segs.Add([pscustomobject]@{ text = $sb.ToString(); prevSep = $segPrevSep; depth = $segDepth })
                [void]$sb.Clear()
                if (($k + 1) -lt $chars.Length -and $chars[$k + 1] -eq '|') { $k++; $segPrevSep = '||' }
                else { $segPrevSep = '|' }
                $segDepth = $parenDepth + $braceDepth
            }
            ';'  {
                [void]$segs.Add([pscustomobject]@{ text = $sb.ToString(); prevSep = $segPrevSep; depth = $segDepth })
                [void]$sb.Clear()
                $segPrevSep = ';'
                $segDepth = $parenDepth + $braceDepth
            }
            '&'  {
                [void]$segs.Add([pscustomobject]@{ text = $sb.ToString(); prevSep = $segPrevSep; depth = $segDepth })
                [void]$sb.Clear()
                if (($k + 1) -lt $chars.Length -and $chars[$k + 1] -eq '&') { $k++; $segPrevSep = '&&' }
                else { $segPrevSep = '&' }
                $segDepth = $parenDepth + $braceDepth
            }
            '('  {
                [void]$segs.Add([pscustomobject]@{ text = $sb.ToString(); prevSep = $segPrevSep; depth = $segDepth })
                [void]$sb.Clear()
                $parenDepth++
                $segPrevSep = '('
                $segDepth = $parenDepth + $braceDepth
            }
            ')'  {
                [void]$segs.Add([pscustomobject]@{ text = $sb.ToString(); prevSep = $segPrevSep; depth = $segDepth })
                [void]$sb.Clear()
                if ($parenDepth -gt 0) { $parenDepth-- }
                $segPrevSep = ')'
                $segDepth = $parenDepth + $braceDepth
            }
            '`'  {
                [void]$segs.Add([pscustomobject]@{ text = $sb.ToString(); prevSep = $segPrevSep; depth = $segDepth })
                [void]$sb.Clear()
                $segPrevSep = '`'
                $segDepth = $parenDepth + $braceDepth
            }
            "`n" {
                [void]$segs.Add([pscustomobject]@{ text = $sb.ToString(); prevSep = $segPrevSep; depth = $segDepth })
                [void]$sb.Clear()
                $segPrevSep = "`n"
                $segDepth = $parenDepth + $braceDepth
            }
            default { [void]$sb.Append($ch) }
        }
    }
    [void]$segs.Add([pscustomobject]@{ text = $sb.ToString(); prevSep = $segPrevSep; depth = $segDepth })
    return $segs
}

function Remove-QuotedSpans([string]$text) {
    $sb = New-Object System.Text.StringBuilder
    $inS = $false; $inD = $false
    foreach ($c in $text.ToCharArray()) {
        $ch = [string]$c
        if ($inS) { if ($ch -eq "'") { $inS = $false }; continue }
        if ($inD) { if ($ch -eq '"') { $inD = $false }; continue }
        if ($ch -eq "'" ) { $inS = $true; [void]$sb.Append(' '); continue }
        if ($ch -eq '"') { $inD = $true; [void]$sb.Append(' '); continue }
        [void]$sb.Append($ch)
    }
    return $sb.ToString()
}

function ConvertFrom-MsysPath([string]$path) {
    $m = [regex]::Match($path, '^/([A-Za-z])(/.*)?$')
    if ($m.Success) { return $m.Groups[1].Value + ':/' + $m.Groups[2].Value.TrimStart('/') }
    return $path
}

try {
    $raw = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($raw)) { Allow }
    $payload = $raw | ConvertFrom-Json
    $script:isAgy = ($null -ne $payload) -and ($null -ne $payload.PSObject.Properties['toolCall'])
    if ($script:isAgy) {
        $in = $payload.toolCall.args
        $cmd = if ($null -ne $in -and $null -ne $in.PSObject.Properties['CommandLine']) { [string]$in.CommandLine } else { '' }
        $cwd = if ($null -ne $payload.PSObject.Properties['cwd']) { [string]$payload.cwd } else { '' }
    }
    else {
        $cmd = [string]($payload.tool_input.command)
        $cwd = [string]($payload.cwd)
    }
}
catch {
    Allow
}

if ([string]::IsNullOrWhiteSpace($cmd)) { Allow }

$scanned = Remove-WrittenHereStrings (Remove-HeredocBodies $cmd)
$prefixTokens = @('sudo', 'time', 'nice', 'command', 'env', 'builtin', 'exec', '\', '&', '.')
$readOnlyHeads = @(
    'git', 'rg', 'grep', 'egrep', 'fgrep', 'findstr', 'select-string', 'sls',
    'cat', 'type', 'get-content', 'gc', 'head', 'tail', 'less', 'more',
    'echo', 'printf', 'write-host', 'write-output', 'sed', 'awk', 'wc', 'diff',
    'ls', 'dir', 'gci', 'get-childitem', 'stat', 'gh', 'curl', 'jq',
    'sort', 'uniq', 'cut', 'tr'
)

$reSelfTestFlag = '(?i)(?:^|[\s"'',=(])(?:--self-?test(?:-[a-z0-9-]+)?|-selftest|/selftest)(?=$|[\s"'',)=:])'
$reWpfWinFormsLoad = '(?i)(?:Add-Type\b[^\n]*-AssemblyName\b[^\n]*(?:PresentationFramework|PresentationCore|System\.Windows\.Forms)|Assembly\]::Load(?:WithPartialName|From|File)?\s*\([^\n)]*(?:PresentationFramework|PresentationCore|System\.Windows\.Forms)|using\s+assembly\s+[''"]?(?:PresentationFramework|PresentationCore|System\.Windows\.Forms))'
$reWindowShow = '(?i)(?:New-Object\s+[''"]?(?:System\.Windows\.Forms\.(?:Form|Application|MessageBox)|System\.Windows\.(?:Window|Application))\b|\[(?:System\.Windows\.Forms\.)?Application\]::Run\s*\(|\[(?:System\.Windows\.)?MessageBox\]::Show\s*\(|\.\s*ShowDialog\s*\()'
$reSelfTestCall = '(?i)(?:\[[^\]]*SelfTest[^\]]*\]::\w+\s*\(|\bSelfTest[A-Za-z0-9_]*\.(?:Run|Execute|Main)\s*\(|GetType\s*\(\s*[''"][^''"]*SelfTest[^''"]*[''"]\s*\))'
$reScriptGuiBody = '(?i)(?:PresentationFramework|PresentationCore|System\.Windows\.Forms|\.\s*ShowDialog\s*\(|Application\]::Run\s*\(|MessageBox\]::Show\s*\(|\[[^\]]*SelfTest[^\]]*\]::\w+\s*\(|\bSelfTest[A-Za-z0-9_]*\.(?:Run|Execute|Main)\s*\(|GetType\s*\(\s*[''"][^''"]*SelfTest[^''"]*[''"]\s*\)|(?:^|[\s"''])(?:--self-?test|-selftest)(?=$|[\s"'']))'

$rePythonGuiBody = '(?i)(?:\b(?:tkinter|turtle|customtkinter|PyQt\d|PySide\d|wx|pygame|kivy|flet|webview|pyautogui|pywinauto|win32gui|win32ui|clr)\b|\buser32\b|PresentationFramework|System\.Windows)'

# A console self-test: python runs a readable .py file that names no GUI toolkit (CANONR-0722). Anything
# else (-c, -m, a missing or oversized file, a flag before the script) stays refused.
function Test-ConsolePythonSelfTest([string]$segment, [string]$dir) {
    $m = [regex]::Match($segment, '(?i)^(?:[^\s"'']*[\\/])?(?:py|python(?:\d+(?:\.\d+)?)?)(?:\.exe)?(?:\s+-(?:\d+(?:\.\d+)?|[uBIEsOq]+|[XW]\s+[^\s"'']+))*\s+(?:"([^"]+\.py)"|''([^'']+\.py)''|([^\s"''-][^\s"'']*\.py))(?=\s|$)')
    if (-not $m.Success) { return $false }
    if ($segment.Substring(0, $m.Length) -match $reSelfTestFlag) { return $false }
    try {
        $path = ConvertFrom-MsysPath (@($m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value | Where-Object { $_ })[0])
        if (-not [IO.Path]::IsPathRooted($path)) {
            if (-not $dir) { return $false }
            $path = [IO.Path]::GetFullPath($path, (ConvertFrom-MsysPath $dir))
        }
        if (-not [IO.File]::Exists($path)) { return $false } # native-guard: hook hot path, the wrapper costs about 21 ms per call
        $len = Get-HookFileLength $path
        if ($len -lt 0 -or $len -gt 524288) { return $false }
        $body = [regex]::Replace((Read-HookText $path), '(?m)^\s*#.*$', '')
        return ($body -notmatch $rePythonGuiBody)
    }
    catch { return $false }
}

# What makes a PowerShell script more than a console self-test: a window toolkit, a window program, or a
# GUI self-test flag handed on to another program. A launcher counts only where a statement can start, so a
# quoted sample of one (a classifier's test data) does not.
$rePsWindowBody = '(?i)(?:PresentationFramework|PresentationCore|WindowsBase|System\.Windows\.(?!Input\b)|\buser32\b|\.\s*ShowDialog\s*\(|Application\]::Run\s*\(|MessageBox\]::Show\s*\(|-ComObject\b|\[[^\]]*SelfTest[^\]]*\]::\w+\s*\(|--self-?test|(?m:(?:^|[;{|=&]|\$\()[ \t]*(?:Start-Process|saps|Invoke-Item|ii|mshta|notepad|explorer)(?:\.exe)?(?=\s|$)))'

# A console self-test: a readable .ps1 that opens no window (CANONR-0806). -Command, a missing or oversized
# file, or a flag before the script stays refused.
function Test-ConsolePowerShellSelfTest([string]$segment, [string]$dir) {
    $m = [regex]::Match($segment, '(?i)^(?:(?:[^\s"'']*[\\/])?(?:pwsh|powershell)(?:\.exe)?(?:\s+-(?:NoProfile|NonInteractive|NoLogo|nop|(?:ExecutionPolicy|ep)\s+\w+))*\s+-(?:File|f)\s+)?(?:"([^"]+\.ps1)"|''([^'']+\.ps1)''|([^\s"''-][^\s"'']*\.ps1))(?=\s|$)')
    if (-not $m.Success) { return $false }
    try {
        $path = ConvertFrom-MsysPath (@($m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value | Where-Object { $_ })[0])
        if (-not [IO.Path]::IsPathRooted($path)) {
            if (-not $dir) { return $false }
            $path = [IO.Path]::GetFullPath($path, (ConvertFrom-MsysPath $dir))
        }
        if (-not [IO.File]::Exists($path)) { return $false } # native-guard: hook hot path, the wrapper costs about 21 ms per call
        $len = Get-HookFileLength $path
        if ($len -lt 0 -or $len -gt 524288) { return $false }
        $body = [regex]::Replace((Read-HookText $path), '(?s)<#.*?#>', '')
        $body = [regex]::Replace($body, '(?m)^\s*#.*$', '')
        return ($body -notmatch $rePsWindowBody)
    }
    catch { return $false }
}

$reWindowApi = '(?i)(?:\.\s*CopyFromScreen\s*\(|(?:\]::|\bextern\s+\w+\s+)(?:PrintWindow|SendInput|SetCursorPos|mouse_event|keybd_event|SetForegroundWindow)\s*\(|-f\s+gdigrab\b|SendKeys\]::Send)'
$reWindowLoad = '(?i)(?:Add-Type\b[^\n]*(?:PresentationFramework|System\.Windows\.Forms)|LoadWithPartialName\s*\([^\n)]*(?:PresentationFramework|System\.Windows\.Forms))'
$reWindowUse = '(?i)(?:\.\s*Show(?:Dialog)?\s*\(|Application\]::Run\s*\(|\.\s*Activate\s*\(|Assembly\]::Load(?:From|File)\s*\()'
$reWindowTests = '(?i)\b(?:Kind|Category|TestCategory)\s*=\s*UiForm\b'
# A script in a position where the command runs it; a path that is only an argument of a script does not count.
$reRunScript = '(?i)(?:^|\s--\s+|\b(?:pwsh|powershell)(?:\.exe)?["'']?[\s,](?:[^;|]*?[\s"'',])?(?:-f(?:ile)?["'']?[\s,]+|-c(?:ommand)?\s+["'']?(?:[&.]\s*)?))(?:"(?<p>[^"]+?\.ps1)"|''(?<p>[^'']+?\.ps1)''|(?<p>[^\s"'',;]+\.ps1))(?=$|[\s"'',;])'

function Read-ScriptCode([string]$path) {
    $len = Get-HookFileLength $path
    if ($len -lt 0 -or $len -gt 1048576) { return '' }
    $code = [regex]::Replace((Read-HookText $path), '(?s)<#.*?#>', '')
    return [regex]::Replace($code, '(?m)^\s*#.*$', '')
}

# The first script of the segment that shows a window, captures the screen or injects input; '' when none does.
function Find-WindowScript([string]$segment, [string]$dir) {
    foreach ($m in [regex]::Matches($segment, $reRunScript)) {
        try {
            $path = ConvertFrom-MsysPath $m.Groups['p'].Value
            if (-not [IO.Path]::IsPathRooted($path)) {
                if (-not $dir) { continue }
                $path = [IO.Path]::GetFullPath($path, (ConvertFrom-MsysPath $dir))
            }
            if (($path -replace '\\', '/') -match '(?i)/(?:(?:tools|hooks)/tests|tools/harness)/') { continue }
            if (-not [IO.File]::Exists($path)) { continue } # native-guard: hook hot path, the wrapper costs about 21 ms per call
            $code = Read-ScriptCode $path
            if ($code -match '(?i)\bwindows-stage\b') { continue }
            foreach ($lib in [regex]::Matches($code, '(?m)^\s*\.\s[^\n]*?(?<n>[\w./\\-]+\.ps1)')) {
                $libPath = Join-Path (Split-Path $path) $lib.Groups['n'].Value.TrimStart('\', '/')
                if ([IO.File]::Exists($libPath)) { $code += "`n" + (Read-ScriptCode $libPath) } # native-guard: hook hot path
            }
            if ($code -match $reWindowApi -or $code -match $reWindowTests -or ($code -match $reWindowLoad -and $code -match $reWindowUse)) {
                return $m.Groups['p'].Value
            }
        }
        catch { continue }
    }
    return ''
}

# True when the call changes the power state of this PC. $Called: a call operator stands before the text, so a quoted
# name is a program and not a string.
function Test-HostPowerCall([string]$text, [bool]$called) {
    $m = [regex]::Match($text.Trim(), '(?s)^(?:(["''])(?<q>[^"'']+)\1|(?<u>[^\s"'']+))(?<rest>.*)$')
    if (-not $m.Success -or ($m.Groups['q'].Success -and -not $called)) { return $false }
    $name = ($m.Groups['q'].Value + $m.Groups['u'].Value) -replace '^.*[\\/]', '' -replace '(?i)\.exe$', ''
    $rest = $m.Groups['rest'].Value
    switch -Regex ($name) {
        '^(?:restart|stop)-computer$' { return ($rest -notmatch '(?i)\s-(?:Comp\w*|Cn|WhatIf)\b') }
        '^shutdown$' { return ($rest -match '(?i)\s["'']?[/-](?:r|s|p|g|sg|h|hybrid|o|l)\b' -and $rest -notmatch '(?i)[\s"''][/-]m\b') }
        '^rundll32$' { return ($rest -match '(?i)\bSetSuspendState\b') }
        '^nircmdc?$' { return ($rest -match '(?i)^\s+(?:monitor\s+(?:async_)?(?:off|low)|standby|hibernate|exitwin)\b') }
        '^(?:cyrflip|fastmediasortercompanion|fastmediasorter_lite)$' {
            return ($rest -match '(?i)^\s+device\s+(?:sleep|hibernate|restart|shutdown|screen-off)\b')
        }
        '^filedo$' {
            if ($rest -match '(?i)^\s+power\b(?:\s+\S+)*?\s+(?:shutdown|restart|sleep|hibernate|screen-off)(?=\s|$)') {
                return ($rest -notmatch '(?i)\s--?host[=\s]+["'']?(?!local\b)\S')
            }
            if ($rest -match '(?s)\s--\s+(?<inner>.+)$') { return (Test-HostPowerCall $Matches['inner'] $true) }
            return $false
        }
        '^(?:start-process|saps)$' { return (Test-HostPowerCall ($rest -replace '(?i)^\s+(?:-FilePath\s+)?', '') $true) }
        '^(?:pwsh|powershell|cmd)$' {
            # A script path before the switch makes -Command that script's own parameter (windows-host.ps1 run -Command).
            if ($rest -notmatch '(?is)^(?:\s+(?!-f(?:i|il|ile)?(?:\s|$))(?!\S*\.ps1\b)\S+)*?\s+[/-](?:c|k|command)\s+(?<inner>.+)$') { return $false }
            foreach ($part in ($Matches['inner'].Trim().Trim('"', "'") -split '\r?\n|;|&&|\|\|?')) {
                $part = $part.Trim()
                if ($part -and (Test-HostPowerCall ($part -replace '^&\s*', '') $part.StartsWith('&'))) { return $true }
            }
            return $false
        }
    }
    return $false
}

# True when a single adb shell segment raises volume, toggles mute, or mutates ring/alarm streams (CANONR-1491).
function Test-AndroidVolumeRaiseSegment([string]$segment) {
    $s = $segment.Trim()
    while ($s -match '^(?:(?:/(?:system/)?bin/)?(?:sh|su)(?:\s+(?!-c\b)\S+)*\s+-c|(?:/(?:system/)?bin/)?su\s+(?:0|root))\s+(?<inner>.+)$') {
        $inner = $Matches['inner'].Trim()
        if ($inner.Length -ge 2 -and (($inner.StartsWith('"') -and $inner.EndsWith('"')) -or ($inner.StartsWith("'") -and $inner.EndsWith("'")))) {
            $inner = $inner.Substring(1, $inner.Length - 2).Trim()
        }
        $s = $inner
    }
    $s = ($s -replace '\s+#[^"'']*$', '').Trim()
    if (-not $s) { return $false }

    # A. (cmd media_session | media) volume
    if ($s -match '(?i)^(?:(?:/system/bin/)?cmd\s+media_session\s+volume|(?:/system/bin/)?media\s+volume)(?:\s+(?<args>.*))?$') {
        $argsText = if ($Matches['args']) { $Matches['args'] } else { '' }
        $streamToken = '3'
        $sm = [regex]::Match($argsText, '(?i)--stream(?:=|\s+)(\S+)')
        if ($sm.Success) { $streamToken = $sm.Groups[1].Value.Trim('"', "'").ToLowerInvariant() }
        $isMusic = ($streamToken -in @('3', 'music', 'stream_music'))

        $setMatches = [regex]::Matches($argsText, '(?i)--set(?:=|\s+)(\S+)')
        $adjMatches = [regex]::Matches($argsText, '(?i)--adj(?:=|\s+)(\S+)')
        if ($setMatches.Count -gt 0 -or $adjMatches.Count -gt 0) {
            if (-not $isMusic) { return $true }
            foreach ($mSet in $setMatches) {
                $setVal = $mSet.Groups[1].Value.Trim('"', "'")
                $parsed = 0
                if (-not [int]::TryParse($setVal, [ref]$parsed) -or $parsed -ne 0) { return $true }
            }
            foreach ($mAdj in $adjMatches) {
                $adjVal = $mAdj.Groups[1].Value.Trim('"', "'")
                if ($adjVal -ine 'lower') { return $true }
            }
        }
        return $false
    }

    # B. input ... keyevent
    $inp = [regex]::Match($s, '(?i)^(?:/system/bin/)?input(?:\s+-d\s+\S+)?(?:\s+(?:keyboard|dpad|gamepad|touchscreen|trackball|stylus|touchpad|touchnavigation|joystick))?\s+keyevent\s+(?<args>.+)$')
    if ($inp.Success) {
        foreach ($tok in ($inp.Groups['args'].Value -split '\s+')) {
            if (-not $tok) { continue }
            if ($tok.StartsWith('#')) { break }
            $clean = $tok.Trim('"', "'").ToUpperInvariant()
            if ($clean -in @('--LONGPRESS', '--DOUBLETAP', '--ASYNC')) { continue }
            if ($clean -match '^\d+$') {
                $code = [int]$clean
                if ($code -eq 24 -or $code -eq 164) { return $true }
            }
            elseif ($clean -in @('KEYCODE_VOLUME_UP', 'VOLUME_UP', 'KEYCODE_VOLUME_MUTE', 'VOLUME_MUTE')) {
                return $true
            }
        }
        return $false
    }

    # C. settings ... (put|delete) system volume_*
    $setg = [regex]::Match($s, '(?i)^(?:/system/bin/)?settings(?:\s+--user\s+\S+)?\s+(?<act>put|delete)\s+system\s+(?<key>volume_\S+)(?:\s+(?<val>\S+))?')
    if ($setg.Success) {
        $act = $setg.Groups['act'].Value.ToLowerInvariant()
        $key = $setg.Groups['key'].Value.Trim('"', "'")
        if ($key -match '(?i)^volume_(?:ring|alarm)') { return $true }
        if ($key -match '(?i)^volume_music') {
            if ($act -eq 'delete') { return $true }
            $val = if ($setg.Groups['val'].Success) { $setg.Groups['val'].Value.Trim('"', "'") } else { '' }
            $parsed = 0
            if ([int]::TryParse($val, [ref]$parsed) -and $parsed -eq 0) { return $false }
            return $true
        }
    }

    return $false
}

# True when the call runs a raw adb shell command that raises volume, toggles mute, or mutates ring/alarm streams (CANONR-1491).
function Test-AndroidVolumeRaiseCall([string]$text, [bool]$called) {
    $m = [regex]::Match($text.Trim(), '(?s)^(?:(["''])(?<q>[^"'']+)\1|(?<u>[^\s"'']+))(?<rest>.*)$')
    if (-not $m.Success -or ($m.Groups['q'].Success -and -not $called)) { return $false }
    $name = ($m.Groups['q'].Value + $m.Groups['u'].Value) -replace '^.*[\\/]', '' -replace '(?i)\.exe$', ''
    $rest = $m.Groups['rest'].Value
    switch -Regex ($name) {
        '^adb$' {
            $r = $rest.Trim()
            if ($r -match '(?s)^(["''])(?<inner>[^"'']+)\1(?:\s+|$)') {
                $r = $Matches['inner'].Trim()
            }
            while ($r -match '(?s)^(?:-[ade]\b|-(?:s|t|H|P|L)(?:\s+(?:"[^"]*"|''[^'']*''|\S+)|\S+))\s*(?<tail>.*)$') {
                $r = $Matches['tail']
            }
            if ($r -notmatch '(?is)^shell(?:\s+(?<shRest>.*))?$') { return $false }
            $shRest = if ($Matches['shRest']) { $Matches['shRest'].Trim() } else { '' }
            while ($shRest -match '(?s)^(?:-[nTtx]\b|-e\s+\S+)\s*(?<tail>.*)$') {
                $shRest = $Matches['tail'].Trim()
            }
            $shRest = ($shRest -replace '\s+#[^"'']*$', '').Trim()
            $shRest = ($shRest -replace '(?:\s+\d*>>?(?:\s*\S*)?)+$', '').Trim()
            if ($shRest -match '(?s)^"(?<inner>[^"]*)"$' -or $shRest -match '(?s)^''(?<inner>[^'']*)''$') {
                $shRest = $Matches['inner'].Trim()
            }
            foreach ($part in ($shRest -split '(?:\r?\n|&&|\|\||[;|])')) {
                if (-not [string]::IsNullOrWhiteSpace($part) -and (Test-AndroidVolumeRaiseSegment $part)) {
                    return $true
                }
            }
            return $false
        }
        '^filedo$' {
            if ($rest -match '(?s)\s--\s+(?<inner>.+)$') { return (Test-AndroidVolumeRaiseCall $Matches['inner'] $true) }
            return $false
        }
        '^(?:start-process|saps)$' {
            $sp = ($rest -replace '(?i)^\s+(?:-FilePath\s+)?', '') -replace '(?i)(?<=\s)-(?:ArgumentList|Args)\s+', ''
            return (Test-AndroidVolumeRaiseCall $sp $true)
        }
        '^(?:pwsh|powershell|cmd|bash|sh)$' {
            if ($rest -notmatch '(?is)^(?:\s+(?!-f(?:i|il|ile)?(?:\s|$))(?!\S*\.ps1\b)\S+)*?\s+[/-](?:c|k|command)\s+(?<inner>.+)$') { return $false }
            $inner = $Matches['inner'].Trim()
            if ($inner.Length -ge 2 -and (($inner.StartsWith('"') -and $inner.EndsWith('"')) -or ($inner.StartsWith("'") -and $inner.EndsWith("'")))) {
                $inner = $inner.Substring(1, $inner.Length - 2).Trim()
            }
            foreach ($part in ($inner -split '\r?\n|;|&&|\|\|?')) {
                $part = $part.Trim()
                if ($part -and (Test-AndroidVolumeRaiseCall ($part -replace '^&\s*', '') $part.StartsWith('&'))) { return $true }
            }
            return $false
        }
    }
    return $false
}

# An Android emulator started outside `android-device boot` takes no slot lease. The information queries of the
# program start nothing and pass.
$reEmulatorInfo = '(?i)(?:^|[\s"''])-(?:list-avds|version|help(?:-[\w-]+)?|h|accel-check|webcam-list|snapshot-list)(?=$|[\s"''])'
$reEmulatorPath = '(?i)(?:\bemulator\.exe\b|\bemulator[\\/]+emulator\b)'
$reAvdArg = '(?:^|[\s"'',(])-avd(?=[\s"'',=]|$)'

# Variables a command assigns the emulator program to, so a later call through one of them is read as a start.
function Get-EmulatorVariables([string]$text) {
    $names = @{}
    foreach ($m in [regex]::Matches($text, '(?im)(?:^|[;{&|])[ \t]*(?:(?:export|local|readonly)[ \t]+)?\$?(?<n>[A-Za-z_][\w:]*)[ \t]*=(?!=)(?<v>[^;\r\n]*)')) {
        $value = $m.Groups['v'].Value
        if ($value -match $reEmulatorPath -or $value -match '(?i)\b(?:Get-Command|gcm|which)\s+emulator(?:\.exe)?\b') {
            $names[$m.Groups['n'].Value.ToLowerInvariant()] = $true
        }
    }
    return $names
}

# True when the call starts an Android emulator. $Called: a call operator stands before the text.
function Test-EmulatorStartCall([string]$text, [bool]$called, [hashtable]$emulatorVars) {
    $t = $text.Trim() -replace '^\$[A-Za-z_][\w:]*\s*=(?!=)\s*', ''
    if ($t -match '^&\s*(?<tail>.*)$') { $t = $Matches['tail']; $called = $true }
    $m = [regex]::Match($t, '(?s)^(?:(["''])(?<q>[^"'']+)\1|(?<u>[^\s"'']+))(?<rest>.*)$')
    if (-not $m.Success) { return $false }
    $head = $m.Groups['q'].Value + $m.Groups['u'].Value
    $rest = $m.Groups['rest'].Value
    # A quoted word without a call operator or an argument is a value, not a program.
    if ($m.Groups['q'].Success -and -not $called -and [string]::IsNullOrWhiteSpace($rest)) { return $false }

    # A call through a variable: the hook cannot read the program, so the arguments and the assignment decide.
    # `@name` is not read here: behind a variable it is argument splatting.
    if ($head -match '^\$\{?(?<v>[A-Za-z_][\w:]*)\}?$') {
        if ($emulatorVars.ContainsKey($Matches['v'].ToLowerInvariant())) { return ($rest -notmatch $reEmulatorInfo) }
        return ($rest -cmatch $reAvdArg -and $rest -notmatch '(?i)(?:^|\s)boot(?=\s|$)')
    }

    $name = $head -replace '^.*[\\/]', '' -replace '(?i)\.exe$', ''
    switch -Regex ($name) {
        '^(?:emulator|emulator64-[\w-]+|qemu-system-\w+-headless)$' {
            if ($rest -match $reEmulatorInfo) { return $false }
            if ($name -ine 'emulator' -or $head -match $reEmulatorPath) { return $true }
            return ($rest -cmatch $reAvdArg -or $rest -match '(?:^|\s)["'']?@[A-Za-z]')
        }
        '^(?:start-process|saps|start)$' {
            if ($rest -match $reEmulatorInfo) { return $false }
            if ($rest -match $reEmulatorPath) { return $true }
            foreach ($v in [regex]::Matches($rest, '\$\{?(?<v>[A-Za-z_][\w:]*)')) {
                if ($emulatorVars.ContainsKey($v.Groups['v'].Value.ToLowerInvariant())) { return $true }
            }
            return ($rest -cmatch $reAvdArg -and $rest -notmatch '(?i)\bboot\b')
        }
        '^(?:nohup|setsid)$' { return (Test-EmulatorStartCall $rest $true $emulatorVars) }
        '^filedo$' {
            if ($rest -match '(?s)\s--\s+(?<inner>.+)$') { return (Test-EmulatorStartCall $Matches['inner'] $true $emulatorVars) }
            return $false
        }
        '^flutter$' { return ($rest -match '(?i)^\s+emulators\b.*\s--launch\b') }
        '^android$' { return ($rest -match '(?i)^\s+emulator\s+start\b') }
        '^(?:pwsh|powershell|cmd|bash|sh)$' {
            if ($rest -notmatch '(?is)^(?:\s+(?!-f(?:i|il|ile)?(?:\s|$))(?!\S*\.ps1\b)\S+)*?\s+[/-](?:c|k|command)\s+(?<inner>.+)$') { return $false }
            $inner = $Matches['inner'].Trim()
            if ($inner.Length -ge 2 -and (($inner.StartsWith('"') -and $inner.EndsWith('"')) -or ($inner.StartsWith("'") -and $inner.EndsWith("'")))) {
                $inner = $inner.Substring(1, $inner.Length - 2).Trim()
            }
            $innerVars = Get-EmulatorVariables $inner
            foreach ($part in ($inner -split '\r?\n|;|&&|\|\|?')) {
                $part = $part.Trim()
                if ($part -and (Test-EmulatorStartCall $part $part.StartsWith('&') $innerVars)) { return $true }
            }
            return $false
        }
    }
    return $false
}

$emulatorAdvice = "Start it with the boot verb, which claims the avd:<name> slot lease first: pwsh -NoProfile -File tools/harness.ps1 devices/android-device boot -Avd <name> -Json, with -ReadOnly, -NoAudio, -MemoryMb <n>, -NoSnapshot or -NoSnapshotSave where the run needs them (skill android-device). Run emulators one after another; only a phone and a watch run together. If the owner asked for a direct start, end the command with '# owner-word: <what the owner wrote>'."

$ownerWord = $cmd -match '(?im)#\s*owner-word:\s*(?!<)\S[^\r\n]{2,}'

$stageAdvice = 'Run it on the stage pool (HW11, STAGING, STAGING2) via tools/harness/devices/windows-stage.ps1 (skill windows-stage), or set SZA_ALLOW_HOST_GUI=1 only on the owner''s explicit word.'

$segments = @(Split-CommandSegments $scanned)
$varWrites = @{}
$stageVarSegIndex = @{}
for ($idx = 0; $idx -lt $segments.Count; $idx++) {
    $segObj = $segments[$idx]
    $unq = Remove-QuotedSpans $segObj.text

    foreach ($m in [regex]::Matches($unq, '(?i)(?<![!<>])\$(?<name>[A-Za-z_][A-Za-z0-9_]*)\s*(?:[+\-*/%])?=(?!=)')) {
        $n = $m.Groups['name'].Value.ToLowerInvariant()
        $varWrites[$n] = $(if ($varWrites.ContainsKey($n)) { $varWrites[$n] + 1 } else { 1 })
    }

    if ($unq -match '(?i)^\s*\{?\s*(?:(?:export|local|readonly|declare(?:\s+-[A-Za-z]+)*)\s+)?(?<assigns>(?:[A-Za-z_][A-Za-z0-9_]*\+?=(?!=)\S*\s*)+)') {
        foreach ($m in [regex]::Matches($Matches['assigns'], '(?i)(?<name>[A-Za-z_][A-Za-z0-9_]*)\+?=(?!=)')) {
            $n = $m.Groups['name'].Value.ToLowerInvariant()
            $varWrites[$n] = $(if ($varWrites.ContainsKey($n)) { $varWrites[$n] + 1 } else { 1 })
        }
    }

    $headTrim = $segObj.text.Trim().TrimStart('{', ' ')
    if ($headTrim -match '(?i)^(?:Set-Variable|sv|New-Variable|nv|Remove-Variable|rv|Clear-Variable|clv|unset)\s+(?:-[A-Za-z]+\s+)*[''"]?(?<name>[A-Za-z_][A-Za-z0-9_]*)[''"]?(?=\s|$)') {
        $n = $Matches['name'].ToLowerInvariant()
        $varWrites[$n] = $(if ($varWrites.ContainsKey($n)) { $varWrites[$n] + 1 } else { 1 })
    }

    if ($segObj.depth -eq 0 -and $segObj.prevSep -notin @('||', '|')) {
        $trimmed = $segObj.text.Trim()
        $val = $null; $varName = $null
        if ($trimmed -match '^\$(?<name>[A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?:''(?<sq>[^''\r\n]+)''|"(?<dq>[^"\r\n$`]+)")$') {
            $varName = $Matches['name'].ToLowerInvariant()
            $val = if ($null -ne $Matches['sq'] -and $Matches['sq'] -ne '') { $Matches['sq'] } else { $Matches['dq'] }
        }
        elseif ($trimmed -match '^(?:(?:export|local|readonly)\s+)?(?<name>[A-Za-z_][A-Za-z0-9_]*)=(?:''(?<sq>[^''\r\n]+)''|"(?<dq>[^"\r\n$`]+)"|(?<uq>[A-Za-z0-9_.:/+-]+))$') {
            $varName = $Matches['name'].ToLowerInvariant()
            $val = if ($null -ne $Matches['sq'] -and $Matches['sq'] -ne '') { $Matches['sq'] } elseif ($null -ne $Matches['dq'] -and $Matches['dq'] -ne '') { $Matches['dq'] } else { $Matches['uq'] }
        }
        if ($null -ne $varName -and $null -ne $val -and $val -notmatch '[;|&<>]' -and $val -match '(?i)(?:^|[\\/])windows-stage\.ps1$') {
            $stageVarSegIndex[$varName] = $idx
        }
    }
}

$reSingleVar = '^(?:"\$(?:\{(?<n>[A-Za-z_][A-Za-z0-9_]*)\}|(?<n>[A-Za-z_][A-Za-z0-9_]*))"|\$(?:\{(?<n>[A-Za-z_][A-Za-z0-9_]*)\}|(?<n>[A-Za-z_][A-Za-z0-9_]*)))$'

$emulatorVars = Get-EmulatorVariables $scanned

$runDir = $cwd
for ($segIdx = 0; $segIdx -lt $segments.Count; $segIdx++) {
    $segObj = $segments[$segIdx]
    $seg = $segObj.text
    if ([string]::IsNullOrWhiteSpace($seg)) { continue }
    $s = $seg.Trim().TrimStart('(', '{', ' ')
    if ($s -eq '') { continue }

    $tokens = @($s -split '\s+' | Where-Object { $_ -ne '' })
    if ($tokens.Count -eq 0) { continue }

    $hadCallPrefix = ($segObj.prevSep -eq '&')
    $i = 0
    while ($i -lt $tokens.Count -and ($tokens[$i] -match '^[A-Za-z_]\w*=' -or $prefixTokens -contains $tokens[$i])) {
        if ($tokens[$i] -in @('&', '.')) { $hadCallPrefix = $true }
        $i++
    }
    if ($i -ge $tokens.Count) { continue }

    $segmentCmd = $tokens[$i..($tokens.Count - 1)] -join ' '

    # Check 4: the power state of this PC, on the owner's word only.
    if (-not $ownerWord -and (Test-HostPowerCall $segmentCmd $hadCallPrefix)) {
        Deny("Blocked by sza guard-host-gui (canon OWN_PROGRAMS_FIRST.md section 8): this changes the power state of the owner's PC, which needs the owner's word. If the owner asked for it in this session, end the command with their words, for example: filedo power restart --yes --json # owner-word: <what the owner wrote>. For another computer: FileDO MCP power(action, host, yes) or 'filedo power <action> --host <name> --yes --json' under its device lease.")
    }
    # Check 5: raw adb shell commands that raise volume, toggle mute, or mutate ring/alarm streams (CANONR-1491).
    if (-not $ownerWord -and (Test-AndroidVolumeRaiseCall $segmentCmd $hadCallPrefix)) {
        Deny("Blocked by sza guard-host-gui: raw adb volume-raising, mute-toggle, or ring/alarm stream mutation is refused. Keep test devices silent (media volume 0) and prove playback via 'dumpsys audio' (state:started) and 'dumpsys media_session' instead. If the owner explicitly asked for audible output in this session, end the command with '# owner-word: <what the owner wrote>'.")
    }
    # Check 6: an Android emulator started outside the slot lease.
    if (-not $ownerWord -and (Test-EmulatorStartCall $segmentCmd $hadCallPrefix $emulatorVars)) {
        Deny("Blocked by sza guard-host-gui (canon TESTING_AND_QA.md section 4): this starts an Android emulator outside the shared slot cap. $emulatorAdvice")
    }
    if ($guiAllowed) { continue }

    $rawHead = $tokens[$i]
    $isQuotedVarHead = ($rawHead -match '^"\$(?:\{[A-Za-z_][A-Za-z0-9_]*\}|[A-Za-z_][A-Za-z0-9_]*)"$')
    if (($rawHead.StartsWith("'") -or $rawHead.StartsWith('"')) -and -not ($isQuotedVarHead -and ($hadCallPrefix -or ($i + 1 -lt $tokens.Count -and $tokens[$i + 1] -notmatch '^(?:[+\-*/%])?=')))) { continue }
    $head = $rawHead.Trim('"', "'")
    if ($head -eq '') { continue }

    $leaf = ([IO.Path]::GetFileName($head)).ToLowerInvariant() -replace '\.exe$', ''

    # Follow a directory change so a later relative script path is read from where it will run.
    if ($leaf -in @('cd', 'pushd', 'set-location', 'sl')) {
        $target = [regex]::Match($s, '^\S+\s+(?:/d\s+|-(?:Literal)?Path\s+)?(?:"([^"]+)"|''([^'']+)''|([^\s"''-]\S*))\s*$')
        $next = ''
        if ($target.Success) {
            try {
                $next = ConvertFrom-MsysPath (@($target.Groups[1].Value, $target.Groups[2].Value, $target.Groups[3].Value | Where-Object { $_ })[0])
                if (-not [IO.Path]::IsPathRooted($next)) { $next = if ($runDir) { [IO.Path]::GetFullPath($next, (ConvertFrom-MsysPath $runDir)) } else { '' } }
            }
            catch { $next = '' }
        }
        $runDir = $next
        continue
    }

    if ($readOnlyHeads -contains $leaf) { continue }

    # Delegating through windows-stage.ps1 executes on STAGING/STAGING2, never on the host desktop.
    if ($s -match '(?i)(?:^|[\s"''])[^\s"'']*windows-stage\.ps1(?:[\s"'']|$)') { continue }

    # Recognize a script called through a variable (pwsh -File $s, & $s, & "$s", . $s).
    $isAssignment = ($rawHead -match '^\$[A-Za-z_][A-Za-z0-9_]*=') -or ($rawHead -match '^\$[A-Za-z_][A-Za-z0-9_]*$' -and ($i + 1) -lt $tokens.Count -and $tokens[$i + 1] -match '^(?:[+\-*/%])?=')
    $scriptVarName = $null; $callsViaVar = $false
    if ($leaf -in @('pwsh', 'powershell')) {
        for ($k = $i + 1; $k -lt $tokens.Count; $k++) {
            if ($tokens[$k] -match '(?i)^-c(?:o|om|omm|omma|omman|ommand)?$') { break }
            if ($tokens[$k] -match '(?i)^-f(?:i|il|ile)?$') {
                if (($k + 1) -lt $tokens.Count) {
                    $arg = $tokens[$k + 1]
                    if ($arg -match $reSingleVar) {
                        $scriptVarName = $Matches['n'].ToLowerInvariant()
                        $callsViaVar = $true
                    }
                    elseif ($arg -match '\$[A-Za-z_{]') {
                        $callsViaVar = $true
                    }
                }
                break
            }
        }
    }
    elseif ((-not $isAssignment) -and ($rawHead -match $reSingleVar)) {
        $scriptVarName = $Matches['n'].ToLowerInvariant()
        $callsViaVar = $true
    }
    elseif ((-not $isAssignment) -and $hadCallPrefix -and ($rawHead -match '\$[A-Za-z_{]')) {
        $callsViaVar = $true
    }

    if ($null -ne $scriptVarName -and $varWrites.ContainsKey($scriptVarName) -and $varWrites[$scriptVarName] -eq 1 -and $stageVarSegIndex.ContainsKey($scriptVarName) -and $stageVarSegIndex[$scriptVarName] -lt $segIdx) {
        continue
    }

    $advice = if ($callsViaVar) {
        "This segment calls a script through a variable the hook cannot read - write the windows-stage.ps1 path literally in the call. $stageAdvice"
    }
    else {
        $stageAdvice
    }

    # Check 1: direct --selftest / -SelfTest / /selftest flag on the host.
    $invocation = $tokens[$i..($tokens.Count - 1)] -join ' '
    if ($s -match $reSelfTestFlag -and -not (Test-ConsolePythonSelfTest $invocation $runDir) -and -not (Test-ConsolePowerShellSelfTest $invocation $runDir)) {
        Deny("Blocked by sza guard-host-gui (canon TESTING_AND_QA.md section 4): running GUI --selftest / -SelfTest directly on the host desktop is forbidden (neither -WindowStyle Hidden nor 'shows no window' comments prove headless). $advice")
    }

    # Check 2: inline WPF/WinForms load, window/dialog show, or SelfTest* invocation.
    if ($s -match $reWpfWinFormsLoad -or $s -match $reWindowShow -or $s -match $reSelfTestCall) {
        Deny("Blocked by sza guard-host-gui (canon TESTING_AND_QA.md section 4): running a WPF/WinForms or SelfTest* harness directly on the host desktop is forbidden (neither -WindowStyle Hidden nor 'shows no window' comments prove headless). $advice")
    }

    # Check 3b: any script that shows a window, and a test run that selects window tests (owner order 2026-12-31).
    if (-not $ownerWord -and $s -notmatch '(?i)windows-host\.ps1') {
        $windowScript = Find-WindowScript $invocation $(if ($runDir) { $runDir } else { $cwd })
        $windowTests = $invocation -match '(?i)\bdotnet(?:\.exe)?\s+(?:test|vstest)\b' -and $invocation -match $reWindowTests
        if ($windowScript -or $windowTests) {
            $what = if ($windowScript) { "'$windowScript' shows windows, captures the screen or injects input" } else { 'this test run selects window tests' }
            Deny("Blocked by sza guard-host-gui (canon TESTING_AND_QA.md section 4, owner order 2026-12-31): $what. The owner works on this PC, and a window placed off screen still takes the focus. Build here, then push the build and the script to a stage machine and pull the results back: tools/harness/devices/windows-stage.ps1 run -Base . -Push <items> -Command <script call> -Pull <results> (skill windows-stage). A busy or unreachable stage means later, never here. Only when the owner asked for this run on this PC, end the command with '# owner-word: <what the owner wrote>'.")
        }
    }

    # Check 3: scratch (.ps1 under temp/) or *selftest*.ps1 script invocation. Only a segment that RUNS the
    # script counts: pwsh/powershell -File, or a direct path call. Naming the path as an argument of cp, rm,
    # python or any other tool executes nothing (CANONR-0668: a copy of a GUI probe was refused).
    $runsScript = ($leaf -in @('pwsh', 'powershell')) -or ($head -match '(?i)\.ps1$') -or $callsViaVar
    if (-not $runsScript) { continue }
    foreach ($m in [regex]::Matches($s, '(?i)(?:^|[\s"''])([^\s"'']+\.ps1)(?=$|[\s"''])')) {
        $rawPath = $m.Groups[1].Value
        $norm = ($rawPath -replace '\\', '/').ToLowerInvariant()
        if ($norm -match '(?:^|/)(?:tools|hooks)/tests/') { continue }

        $isSelfTestName = ([IO.Path]::GetFileName($rawPath)) -match '(?i)self-?test'
        $isTempScript = $norm -match '(?:^|/)temp/'

        if ($isSelfTestName) {
            Deny("Blocked by sza guard-host-gui (canon TESTING_AND_QA.md section 4): running selftest script '$rawPath' directly on the host desktop is forbidden (neither -WindowStyle Hidden nor 'shows no window' comments prove headless). $advice")
        }

        if ($isTempScript) {
            try {
                $winPath = ConvertFrom-MsysPath $rawPath
                $resolved = if ([IO.Path]::IsPathRooted($winPath)) {
                    $winPath
                }
                elseif ($cwd) {
                    [IO.Path]::GetFullPath($winPath, (ConvertFrom-MsysPath $cwd))
                }
                else {
                    [IO.Path]::GetFullPath($winPath)
                }
                if ([IO.File]::Exists($resolved)) { # native-guard: hook hot path, the wrapper costs about 21 ms per call
                    $len = Get-HookFileLength $resolved
                    if ($len -ge 0 -and $len -le 524288) {
                        $body = Read-HookText $resolved
                        $noComments = [regex]::Replace($body, '(?m)^\s*#.*$', '')
                        # -avd in this case is the emulator's own flag; the boot verb's parameter is -Avd.
                        if (-not $ownerWord -and $noComments -cmatch $reAvdArg -and $noComments -match '(?i)\bemulator\b') {
                            Deny("Blocked by sza guard-host-gui (canon TESTING_AND_QA.md section 4): scratch script '$rawPath' starts an Android emulator outside the shared slot cap. $emulatorAdvice")
                        }
                        if ($noComments -match $reScriptGuiBody) {
                            Deny("Blocked by sza guard-host-gui (canon TESTING_AND_QA.md section 4): scratch script '$rawPath' loads WPF/WinForms or invokes a GUI SelfTest directly on the host desktop (neither -WindowStyle Hidden nor 'shows no window' comments prove headless). $advice")
                        }
                    }
                }
            }
            catch {
                # Fail open on IO errors.
            }
        }
    }
}

Allow
