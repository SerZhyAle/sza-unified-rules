<#
guard-host-gui.ps1 - PreToolUse hook (Claude Code Bash, Muse Code powershell via muse-tool-call.ps1,
and Antigravity), shipped by the sza plugin.

Refuses running GUI `--selftest` / `-SelfTest` commands or WPF/WinForms/SelfTest* test harnesses directly
on the owner's host desktop outside `windows-stage.ps1` (CANONR-0666).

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

What it allows (load-bearing):
  - A console self-test: python running a readable .py file that names no GUI toolkit (CANONR-0722).
  - Calls delegated through `windows-stage.ps1` (which run on STAGING/STAGING2, not the host).
  - Read-only / search / VCS / formatting commands (`git`, `rg`, `grep`, `echo`, `cat`, etc.).
  - Checked-in test suites under `tools/tests/` or `hooks/tests/` and normal builds without `-SelfTest`.
  - A console self-test: a readable .ps1 file (pwsh/powershell -File, or a direct path) that names no
    window toolkit and starts no window program (CANONR-0806).
  - Heredoc bodies (stripped before scanning), and PowerShell literal here-string bodies of a command that
    only writes files and starts nothing (CANONR-0806).
  - Explicit escape hatches: `SZA_HOOKS_OFF=1` or `SZA_ALLOW_HOST_GUI=1`.

Contract:
  exit 2 = block the tool call (reason on stderr)
  exit 0 = allow (prints {"decision":"allow"} for Antigravity payloads)
Fail-open on any parse or IO error so a malformed payload never breaks the shell.

Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract):
  0  allow - not a host GUI selftest/harness, delegated to windows-stage, or payload unreadable.
  2  block - host GUI selftest or WPF/WinForms harness outside windows-stage.ps1.
#>

$script:isAgy = $false

function Allow {
    if ($script:isAgy) { [Console]::Out.WriteLine('{"decision":"allow"}') }
    exit 0
}
function Deny([string]$msg) { [Console]::Error.WriteLine($msg); exit 2 }

if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE')) { Allow }
if ($env:SZA_ALLOW_HOST_GUI -in @('1', 'true', 'TRUE')) { Allow }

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

function Split-UnquotedSegments([string]$text) {
    $segs = New-Object System.Collections.Generic.List[string]
    $sb = New-Object System.Text.StringBuilder
    $inS = $false; $inD = $false
    foreach ($c in $text.ToCharArray()) {
        $ch = [string]$c
        if ($inS) { if ($ch -eq "'") { $inS = $false }; [void]$sb.Append($ch); continue }
        if ($inD) { if ($ch -eq '"') { $inD = $false }; [void]$sb.Append($ch); continue }
        switch ($ch) {
            "'"  { $inS = $true; [void]$sb.Append($ch) }
            '"'  { $inD = $true; [void]$sb.Append($ch) }
            '|'  { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            ';'  { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            '&'  { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            '('  { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            ')'  { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            '`'  { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            "`n" { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            default { [void]$sb.Append($ch) }
        }
    }
    [void]$segs.Add($sb.ToString())
    return $segs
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

$stageAdvice = 'Run it on the stage pool (STAGING/STAGING2) via tools/harness/devices/windows-stage.ps1 (skill windows-stage), or set SZA_ALLOW_HOST_GUI=1 only on the owner''s explicit word.'

$runDir = $cwd
foreach ($seg in (Split-UnquotedSegments $scanned)) {
    if ([string]::IsNullOrWhiteSpace($seg)) { continue }
    $s = $seg.Trim().TrimStart('(', '{', ' ')
    if ($s -eq '') { continue }

    $tokens = @($s -split '\s+' | Where-Object { $_ -ne '' })
    if ($tokens.Count -eq 0) { continue }

    $i = 0
    while ($i -lt $tokens.Count -and ($tokens[$i] -match '^[A-Za-z_]\w*=' -or $prefixTokens -contains $tokens[$i])) { $i++ }
    if ($i -ge $tokens.Count) { continue }

    $rawHead = $tokens[$i]
    if ($rawHead.StartsWith("'") -or $rawHead.StartsWith('"')) { continue }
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

    # Check 1: direct --selftest / -SelfTest / /selftest flag on the host.
    $invocation = $tokens[$i..($tokens.Count - 1)] -join ' '
    if ($s -match $reSelfTestFlag -and -not (Test-ConsolePythonSelfTest $invocation $runDir) -and -not (Test-ConsolePowerShellSelfTest $invocation $runDir)) {
        Deny("Blocked by sza guard-host-gui (canon TESTING_AND_QA.md section 4): running GUI --selftest / -SelfTest directly on the host desktop is forbidden (neither -WindowStyle Hidden nor 'shows no window' comments prove headless). $stageAdvice")
    }

    # Check 2: inline WPF/WinForms load, window/dialog show, or SelfTest* invocation.
    if ($s -match $reWpfWinFormsLoad -or $s -match $reWindowShow -or $s -match $reSelfTestCall) {
        Deny("Blocked by sza guard-host-gui (canon TESTING_AND_QA.md section 4): running a WPF/WinForms or SelfTest* harness directly on the host desktop is forbidden (neither -WindowStyle Hidden nor 'shows no window' comments prove headless). $stageAdvice")
    }

    # Check 3: scratch (.ps1 under temp/) or *selftest*.ps1 script invocation. Only a segment that RUNS the
    # script counts: pwsh/powershell -File, or a direct path call. Naming the path as an argument of cp, rm,
    # python or any other tool executes nothing (CANONR-0668: a copy of a GUI probe was refused).
    $runsScript = ($leaf -in @('pwsh', 'powershell')) -or ($head -match '(?i)\.ps1$')
    if (-not $runsScript) { continue }
    foreach ($m in [regex]::Matches($s, '(?i)(?:^|[\s"''])([^\s"'']+\.ps1)(?=$|[\s"''])')) {
        $rawPath = $m.Groups[1].Value
        $norm = ($rawPath -replace '\\', '/').ToLowerInvariant()
        if ($norm -match '(?:^|/)(?:tools|hooks)/tests/') { continue }

        $isSelfTestName = ([IO.Path]::GetFileName($rawPath)) -match '(?i)self-?test'
        $isTempScript = $norm -match '(?:^|/)temp/'

        if ($isSelfTestName) {
            Deny("Blocked by sza guard-host-gui (canon TESTING_AND_QA.md section 4): running selftest script '$rawPath' directly on the host desktop is forbidden (neither -WindowStyle Hidden nor 'shows no window' comments prove headless). $stageAdvice")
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
                        if ($noComments -match $reScriptGuiBody) {
                            Deny("Blocked by sza guard-host-gui (canon TESTING_AND_QA.md section 4): scratch script '$rawPath' loads WPF/WinForms or invokes a GUI SelfTest directly on the host desktop (neither -WindowStyle Hidden nor 'shows no window' comments prove headless). $stageAdvice")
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
