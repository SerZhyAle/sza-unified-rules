<#
guard-bash.ps1 - Claude Code PreToolUse hook (matcher: Bash), shipped by the sza plugin.

One script, seven checks, one interpreter start. Each of the first five refuses something that CANNOT WORK
in the Bash tool on a Windows machine - none of them is a convention:

  1. `find` with a disk-wide root; or, without -maxdepth, with no start path or one outside the project
     (an orphaned scan floods OS handles). A relative or in-repository start path needs no -maxdepth.
  2. a `.ps1` in command-head position                          (bash cannot execute it, and still exits 0)
  3. a PowerShell `Verb-Noun` cmdlet in command-head position   (not a program on PATH: exit 127, no output)
  4. an interpreter name that resolves nowhere for Bash         (exit 127, no output). A script of that
     name in ~/bin is read first: a shim whose `exec` target is missing is refused too.
  5. the PowerShell `& { .. }` batching idiom at command start  (bash backgrounds an empty group)

Plus one corruption check that is not a refusal of the head but of an argument:

  6. an argument value beginning with a slash that names a COMMAND rather than a path - MSYS rewrites
     `-Reason "/spec-dev .."` into `C:/Program Files/Git/spec-dev ..` silently, exit code 0, and the
     mangled text lands in whatever file that value was the only record in.

And one limit on a shape that keeps failing:

  7. a heredoc in a command over 7000 characters (bash dies with 'unexpected EOF while looking for
     matching'), or an unquoted delimiter with a body over 15 lines (the shell expands that body) - write
     the file with the Write tool instead. A quoted heredoc below the length limit passes.

Canon home: GITHUB_INTERACTION.md section 6 "Bash / tooling safety", which names these traps and points
at hooks/README.md. This file is the enforcement and holds their detail.

WHY ONE SCRIPT AND NOT FIVE. Starting PowerShell costs 170-250 ms on Windows and a Bash guard pays it on
every call that trips its pre-filter. Five registrations on the same event would pay it up to five times
for one command. The canon's own rule - batch the fast gates into one process (DEVELOPMENT.md section 15)
- is what hooks.json already applies to the two prompt-submit advisories; this is the same rule applied to
the Bash event. The three checks that need quote-aware segmentation share one parse, which is the second
reason: five scripts would have carried five copies of it.

Applies in every repository, not only in canon adopters: every failure above is a property of the
operating system or of the harness, not of a project's conventions. Escape hatch: set SZA_HOOKS_OFF=1.

Contract:
  exit 2 = block the tool call (stderr is shown to Claude)
  exit 0 = allow
Fail-open on any parse error so a malformed payload never breaks Bash globally.

Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract):
  0  allow - nothing impossible found, or the payload could not be judged.
  2  block - one of the seven above, named in the message with the working form to use instead.

Heredoc bodies are removed before segmentation for ALL checks, so a command quoted inside a heredoc body
is data and not a command head. That is a deliberate relaxation of the older stand-alone find guard,
which scanned the raw string: `cat <<EOF ... find / ... EOF` writes a document, it does not start a scan.
#>

function Allow { exit 0 }
function Deny([string]$msg) { [Console]::Error.WriteLine($msg); exit 2 }

if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE')) { Allow }

$fdCli = Join-Path (Split-Path $PSScriptRoot -Parent) 'tools/harness/lib/filedo-cli.ps1'
$script:HasFileDoCli = [IO.File]::Exists($fdCli) # native-guard: probes for the library before it is loaded
if ($script:HasFileDoCli) { . $fdCli }
else {
    function Test-SzaFileDoPath([string]$Path, [string]$PathType = 'Any') { Test-Path -LiteralPath $Path -PathType $PathType } # native-guard: library absent
    function Test-SzaFileDoPaths([string[]]$Path) { foreach ($p in $Path) { Test-Path -LiteralPath $p } } # native-guard: library absent
}

# --------------------------------------------------------------------------- shared parsing

# Remove heredoc BODIES, keeping the line that opens them (that line is a real command).
# `<<TAG`, `<<'TAG'`, `<<"TAG"`, `<<-TAG` are all recognised; `<<<` (herestring) is not a heredoc and is
# left alone. An unterminated heredoc swallows the rest of the payload, which is the safe direction:
# fewer segments, so fewer chances to over-block.
# Only TERMINATED heredocs are recorded for check 7: an unterminated match is more likely a `<<` that was
# never a heredoc (a shift, a quoted mention), and must not be counted.
$heredocSeen = $false
$longestUnquoted = 0
function Remove-HeredocBodies([string]$text) {
    $lines = $text -split "`r?`n"
    $out = New-Object System.Collections.Generic.List[string]
    $tag = $null
    $bodyLines = 0
    foreach ($line in $lines) {
        if ($null -ne $tag) {
            if ($line.Trim() -eq $tag) {
                $tag = $null
                $script:heredocSeen = $true
                if (-not $quoted -and $bodyLines -gt $script:longestUnquoted) { $script:longestUnquoted = $bodyLines }
            }
            else { $bodyLines++ }
            continue
        }
        $out.Add($line)
        $m = [regex]::Match($line, '(?<!<)<<-?\s*(?:''([^'']+)''|"([^"]+)"|([A-Za-z_][A-Za-z0-9_]*))(?!<)')
        if ($m.Success) {
            $tag = @($m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value |
                Where-Object { $_ })[0]
            $bodyLines = 0
            $quoted = -not $m.Groups[3].Success
        }
    }
    return ($out -join "`n")
}

# Split on bash command separators that sit OUTSIDE single/double quotes, so a `find` inside a quoted
# grep pattern, or a cmdlet name inside a quoted string, is never mistaken for a command head.
# Separators: | ; & ( ) ` and newline (covers ||, &&, |, ;, &, $( ), subshells).
# { } are intentionally NOT separators - a .ps1 inside a pwsh `& { .. }` block must stay attached to its
# `pwsh` head so it is recognised as an interpreter argument.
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

# --------------------------------------------------------------------------- paths

# `/p/dir` is how MSYS spells `P:\dir`; every other form is returned as it came.
function ConvertFrom-MsysPath([string]$path) {
    $m = [regex]::Match($path, '^/([A-Za-z])(/.*)?$')
    if ($m.Success) { return $m.Groups[1].Value + ':/' + $m.Groups[2].Value.TrimStart('/') }
    return $path
}

$homeDir = ConvertFrom-MsysPath ([string]$(if ($env:HOME) { $env:HOME } else { $env:USERPROFILE }))

# The start paths of one `find` segment: what stands between the head and the first expression token.
function Get-FindStartPaths([string]$segment, [string]$rawHead) {
    $m = [regex]::Match($segment, '(?:^|\s)' + [regex]::Escape($rawHead) + '(?=\s|$)')
    if (-not $m.Success) { return }
    $words = @([regex]::Matches($segment.Substring($m.Index + $m.Length), '(?:"[^"]*"|''[^'']*''|[^\s"''])+') |
        ForEach-Object { $_.Value })
    for ($n = 0; $n -lt $words.Count; $n++) {
        $w = $words[$n]
        if ($w -cmatch '^-([HLP]|O\d*)$') { continue }
        if ($w -ceq '-D') { $n++; continue }
        if ($w -match '^\d*[<>]') { if ($w -match '^\d*[<>]+$') { $n++ }; continue }
        if ($w.StartsWith('-') -or $w -in @('!', '\', '\!', ',')) { break }
        $w
    }
}

# True for a start path that stays inside the project: a relative one, or an absolute one under the git root
# of the call's working directory. A variable, `~`, the home folder and a drive root are never that.
function Test-ProjectPath([string]$word, [string]$cwd) {
    $p = $word -replace '["'']', ''
    if ($p -eq '' -or $p -match '[$`]' -or $p.StartsWith('~')) { return $false }
    $absolute = $p -match '^([\\/]|[A-Za-z]:)'
    $climbs = $p -match '(^|[\\/])\.\.([\\/]|$)'
    if (-not $cwd) { return (-not $absolute -and -not $climbs) }
    try {
        $base = [System.IO.Path]::GetFullPath((ConvertFrom-MsysPath $cwd))
        $full = [System.IO.Path]::GetFullPath((ConvertFrom-MsysPath $p), $base).TrimEnd('\', '/')
        if ($full -eq [System.IO.Path]::GetPathRoot($full).TrimEnd('\', '/')) { return $false }
        if ($homeDir -and $full -eq [System.IO.Path]::GetFullPath($homeDir).TrimEnd('\', '/')) { return $false }
        if (-not $absolute -and -not $climbs) { return $true }
        $dir = $base
        $ancestors = @(while ($dir) { $dir; $dir = [System.IO.Path]::GetDirectoryName($dir) })
        $hasGit = @(Test-SzaFileDoPaths -Path @($ancestors | ForEach-Object { [System.IO.Path]::Combine($_, '.git') }))
        $at = [Array]::IndexOf($hasGit, [object]$true)
        $dir = if ($at -ge 0) { $ancestors[$at] } else { $null }
        if (-not $dir) { return $false }
        $root = $dir.TrimEnd('\', '/')
        $sep = [System.IO.Path]::DirectorySeparatorChar
        return ($full -eq $root -or $full.StartsWith($root + $sep, [System.StringComparison]::OrdinalIgnoreCase))
    }
    catch { return (-not $absolute -and -not $climbs) }
}

# True for a start path under a registered repository (the canon checkout is one) or under the plugin cache.
# The registry is read only when a `find` would otherwise be refused; unreadable means no extra root.
function Test-KnownRootPath([string]$word, [string]$cwd) {
    $p = $word -replace '["'']', ''
    if ($homeDir) { $p = $p -replace '^~(?=[\\/])', $homeDir }
    if ($p -eq '' -or $p -match '[$`]' -or $p.StartsWith('~')) { return $false }
    try {
        $p = ConvertFrom-MsysPath $p
        if (-not [System.IO.Path]::IsPathFullyQualified($p)) {
            if (-not $cwd) { return $false }
            $p = [System.IO.Path]::Combine((ConvertFrom-MsysPath $cwd), $p)
        }
        $full = [System.IO.Path]::GetFullPath($p).TrimEnd('\', '/')
        $roots = @(if ($homeDir) { [System.IO.Path]::Combine($homeDir, '.claude', 'plugins', 'cache') })
        $portfolio = if ($env:SZA_PORTFOLIO_ROOT) { $env:SZA_PORTFOLIO_ROOT } else { [System.IO.Path]::Combine([string]$env:USERPROFILE, '.sza', 'portfolio') }
        $registry = [System.IO.Path]::Combine($portfolio, 'repos.json')
        if ([System.IO.File]::Exists($registry)) { # native-guard: hook hot path, the wrapper costs about 21 ms per call
            try {
                $regText = if ($script:HasFileDoCli) {
                    $WarningPreference = 'SilentlyContinue'
                    Get-SzaFileDoText -Path $registry -PreserveEol
                } else { [System.IO.File]::ReadAllText($registry) }
                $roots += @(($regText | ConvertFrom-Json).repos.path)
            } catch { }
        }
        foreach ($r in $roots) {
            if (-not $r) { continue }
            $root = [System.IO.Path]::GetFullPath([string]$r).TrimEnd('\', '/')
            if ($root -eq [System.IO.Path]::GetPathRoot($root).TrimEnd('\', '/')) { continue }
            if ($full -eq $root -or $full.StartsWith($root + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
    }
    catch { return $false }
    return $false
}

# --------------------------------------------------------------------------- interpreter resolution

# What Bash would run for a bare name. A script in ~/bin comes first (Git Bash puts that folder early on its
# PATH) and its `exec` line names the real target; a shim onto a missing target is as dead as a missing name.
# Anything this cannot judge counts as resolving.
function Test-BashResolves([string]$name, [int]$depth = 0) {
    try {
        $shim = if ($homeDir) { [System.IO.Path]::Combine($homeDir, 'bin', $name) } else { $null }
        if ($shim -and (Test-SzaFileDoPath -Path $shim -PathType Leaf)) {
            $target = $null
            $shimLines = if ($script:HasFileDoCli) {
                $WarningPreference = 'SilentlyContinue'
                @(Get-SzaFileDoTextLines -Path $shim -Head 40)
            } else {
                @(Get-Content -LiteralPath $shim -TotalCount 40 -ErrorAction Stop)
            }
            foreach ($line in $shimLines) {
                $m = [regex]::Match($line, '^\s*exec\s+(?:"([^"]+)"|''([^'']+)''|([^\s"'']+))')
                if ($m.Success) { $target = $m.Groups[1].Value + $m.Groups[2].Value + $m.Groups[3].Value }
            }
            if (-not $target -or $target -match '[$`]') { return $true }
            if ($target -match '[\\/]') {
                $win = ConvertFrom-MsysPath $target
                if ($win -notmatch '^[A-Za-z]:') { return $true }     # /usr/bin/.. - visible to MSYS only
                return (Test-SzaFileDoPath -Path $win)
            }
            if (@('py', 'python', 'python3', 'node', 'npm', 'npx') -notcontains $target) { return $true }
            if ($depth -ge 3) { return $false }                      # shims that only call each other
            return (Test-BashResolves $target ($depth + 1))
        }
        return [bool](Get-Command -Name $name -ErrorAction SilentlyContinue)
    }
    catch { return $true }
}

# --------------------------------------------------------------------------- payload

try {
    $raw = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($raw)) { Allow }
    $payload = $raw | ConvertFrom-Json
    $cmd = [string]($payload.tool_input.command)
    $cwd = [string]($payload.cwd)
} catch {
    # Never break Bash on a malformed hook payload.
    Allow
}

if ([string]::IsNullOrWhiteSpace($cmd)) { Allow }

$scanned = Remove-HeredocBodies $cmd

# --------------------------------------------------------------------------- check 5: `& { .. }` head

# Anchored at the start of the command or of a list element, so `cmd && { ... }` - a real bash brace
# group after `&&`, which is NOT command-head position - is left alone. Quoted spans are blanked first,
# so the idiom quoted as text (a doc line, an echo, a pwsh -Command string) is never mistaken for one
# being run: that is the same over-block the head checks below avoid by segmenting quote-aware.
$unquoted = [regex]::Replace($scanned, '''[^'']*''|"[^"]*"', ' ')
if ($unquoted -match '(?m)(?:^|;|\n)\s*&\s*\{') {
    Deny("Blocked by sza guard-bash (canon GITHUB_INTERACTION.md section 6): '& { .. }' is PowerShell's batching idiom and a syntax error in Bash - `$LASTEXITCODE is unset here and '& { .. }' backgrounds an empty group, so the chain reports success having run nothing. Hand it to the interpreter: pwsh -NoProfile -Command `"& { cmd1; cmd2 }`" , or call one script per step.")
}

# --------------------------------------------------------------------------- per-segment head checks

# A start path that maps to a disk-wide root (each matched against a single token).
$broadRoot = @(
    '^/$',                # POSIX root
    '^//$',               # UNC / MSYS double-slash root
    '^~/?$',              # home root
    '^[A-Za-z]:[\\/]?$',  # drive root: c:  c:/  c:\
    '^/[A-Za-z]/?$',      # MSYS drive root: /c  /c/
    '^//[^/\s]+/?$'       # UNC host root: //host  //host/
)
# Benign leading tokens that precede the real command head.
$prefixTokens = @('sudo', 'time', 'nice', 'command', 'env', 'builtin', 'exec', '\')
# Interpreters that legitimately take a .ps1 as an ARGUMENT (head is the interpreter).
$psInterpreters = @('pwsh', 'pwsh.exe', 'powershell', 'powershell.exe', 'pwsh-preview')
# Approved PowerShell verbs. The head must be Verb-Noun with BOTH parts capitalised and the verb on this
# list, which is what keeps a real hyphenated binary (docker-compose, pre-commit, x86_64-w64-mingw32-gcc)
# out of the net. A cmdlet is blocked because bash answers exit 127 and returns nothing at all.
$psVerbs = @(
    'Get', 'Set', 'New', 'Remove', 'Add', 'Clear', 'Copy', 'Move', 'Rename', 'Select', 'Where',
    'ForEach', 'Sort', 'Measure', 'Out', 'Write', 'Read', 'Test', 'Invoke', 'Start', 'Stop', 'Restart',
    'Import', 'Export', 'ConvertTo', 'ConvertFrom', 'Convert', 'Join', 'Split', 'Format', 'Group',
    'Compare', 'Resolve', 'Push', 'Pop', 'Enter', 'Exit', 'Update', 'Install', 'Uninstall', 'Find',
    'Save', 'Wait', 'Receive', 'Send', 'Show', 'Open', 'Close', 'Enable', 'Disable', 'Register',
    'Unregister', 'Expand', 'Compress'
)
# Interpreter NAMES that Git Bash does not ship, so a miss here is a genuine "not installed on this
# machine" and not a PATH difference between the two shells. Deliberately short: perl, awk, sed and tclsh
# DO ship with Git for Windows under /usr/bin, are invisible to Get-Command, and would be false blocks.
$fragileInterpreters = @('python', 'python3', 'node', 'npm', 'npx')
# POSIX first path segments that are real locations under MSYS, not commands. `/c`, `/d`.. are the MSYS
# drive roots, and a single letter is always one.
$posixRoots = @(
    'dev', 'tmp', 'usr', 'bin', 'sbin', 'etc', 'var', 'proc', 'sys', 'mnt', 'opt', 'home', 'root',
    'lib', 'run', 'srv', 'cygdrive'
)
# Command heads for which MSYS argument conversion actually fires: a native Windows executable. An
# MSYS-to-MSYS call converts nothing, so restricting the check to these keeps the false-positive rate at
# zero - a quoted grep pattern starting with a slash is not touched.
$nativeHeads = @('pwsh', 'pwsh.exe', 'powershell', 'powershell.exe', 'cmd', 'cmd.exe')

$findAdvice = 'Use the filedo MCP list or find_text function, or the project''s own catalog/index query script where it has one.'

foreach ($seg in (Split-UnquotedSegments $scanned)) {
    if ([string]::IsNullOrWhiteSpace($seg)) { continue }
    $s = $seg.Trim().TrimStart('(', '{', ' ')
    if ($s -eq '') { continue }

    $tokens = @($s -split '\s+' | Where-Object { $_ -ne '' })
    if ($tokens.Count -eq 0) { continue }

    # Skip leading env-assignments (VAR=val) and benign command prefixes.
    $i = 0
    while ($i -lt $tokens.Count -and ($tokens[$i] -match '^[A-Za-z_]\w*=' -or $prefixTokens -contains $tokens[$i])) { $i++ }
    if ($i -ge $tokens.Count) { continue }

    $rawHead = $tokens[$i]
    # A quoted token in head position is a string literal, not a path bash would exec - blocking it is
    # the over-block this guard must not commit.
    if ($rawHead.StartsWith("'") -or $rawHead.StartsWith('"')) { continue }
    $head = $rawHead.Trim('"', "'")
    if ($head -eq '') { continue }

    $rest = @(if ($i + 1 -le $tokens.Count - 1) { $tokens[($i + 1)..($tokens.Count - 1)] } else { @() })
    $headLower = $head.ToLowerInvariant()

    # ---- check 1: find
    if ($head -match '(^|[\\/])find(\.exe)?$') {
        $broad = $false
        foreach ($t in $rest) {
            $p = $t.Trim('"', "'")
            foreach ($rx in $broadRoot) { if ($p -match $rx) { $broad = $true; break } }
            if ($broad) { break }
        }
        if ($broad) {
            Deny("Blocked by sza guard-bash (canon GITHUB_INTERACTION.md section 6): find with a disk-wide root path (/, ~, drive root, /c/, //host). On Windows/MSYS an orphaned find.exe from a dropped session keeps scanning the whole disk and floods handles. $findAdvice If you truly need find, give it a concrete start path: a relative or in-repository one is enough.")
        }
        if (($rest -join ' ') -notmatch '(^|\s)-maxdepth(\s|=|$)') {
            $starts = @(Get-FindStartPaths $s $rawHead)
            if ($starts.Count -eq 0 -or @($starts | Where-Object { -not (Test-ProjectPath $_ $cwd) -and -not (Test-KnownRootPath $_ $cwd) }).Count -gt 0) {
                Deny("Blocked by sza guard-bash (canon GITHUB_INTERACTION.md section 6): find without -maxdepth and without a project start path (none given, a variable, ~, or a path outside this repository, the registered repositories and the plugin cache). Such a find can orphan on Windows/MSYS and scan the whole disk, flooding handles. $findAdvice If you truly need find, start it at a relative or in-repository path, or add -maxdepth N to a concrete one.")
            }
        }
    }

    # ---- check 2: a .ps1 as the executable
    # An interpreter head is fine - its .ps1 is an argument, not the executable.
    if ($head -match '(?i)\.ps1$' -and $psInterpreters -notcontains $headLower) {
        Deny("Blocked by sza guard-bash (canon GITHUB_INTERACTION.md section 6): '$head' is a PowerShell script run directly as a Bash command. Bash cannot execute a .ps1 - it chokes on the BOM + '<#' block ('syntax error near unexpected token newline') and a backgrounded task still reports exit 0, so a failed build/check looks like it passed. Run it through the interpreter: pwsh -NoProfile -File $head <args>  (bare 'pwsh' resolves via the Git Bash shim; run from the repo root). To READ a .ps1, use the Read tool or put a real command first (grep/head .. $head).")
    }

    # ---- check 3: a PowerShell cmdlet as the executable
    $cm = [regex]::Match($head, '^(?<verb>[A-Z][A-Za-z]*)-(?<noun>[A-Z][A-Za-z0-9]*)$')
    if ($cm.Success -and $psVerbs -contains $cm.Groups['verb'].Value) {
        Deny("Blocked by sza guard-bash (canon GITHUB_INTERACTION.md section 6): '$head' is a PowerShell cmdlet, not a program on PATH - Bash answers 'command not found' (exit 127) and returns nothing, so the turn produces no output at all. Either use the POSIX equivalent (head/tail/sed/sort/wc/grep), or issue the WHOLE line from the PowerShell tool. A cmdlet name is fine as an argument or inside quotes; only command-head position is the trap.")
    }

    # ---- check 4: an interpreter that resolves nowhere
    # Only a bare name is judged. An explicit path is the caller's own claim about where it lives, and a
    # name that can be MADE to work (a shim onto PATH) must not be refused - so this asks the machine.
    # Every segment head comes through here, so the second command of a chain is judged like the first.
    if ($fragileInterpreters -contains $headLower -and $head -notmatch '[\\/]') {
        if (-not (Test-BashResolves $head)) {
            Deny("Blocked by sza guard-bash (canon GITHUB_INTERACTION.md section 6): '$head' resolves to nothing for Bash on this machine (not on PATH, or its ~/bin shim execs a missing target), so Bash would answer 'command not found' (exit 127) and return no output - and no hook can fix and retry a failed command. Use the PowerShell tool, put a working shim in ~/bin (the canon's preference: make the name work rather than guard it), or call the interpreter by its full path.")
        }
    }

    # ---- check 6: MSYS argument conversion on a slash-command value
    if ($nativeHeads -contains $headLower -or $headLower -match '\.exe$') {
        foreach ($qm in [regex]::Matches($s, '(["''])(?<val>[^"'']*)\1')) {
            $val = $qm.Groups['val'].Value
            $vm = [regex]::Match($val, '^/(?<first>[A-Za-z][\w.+-]*)(\s|$)')
            if (-not $vm.Success) { continue }
            $first = $vm.Groups['first'].Value
            if ($first.Length -eq 1) { continue }                       # /c , /d - MSYS drive roots
            if ($posixRoots -contains $first.ToLowerInvariant()) { continue }
            Deny("Blocked by sza guard-bash (canon GITHUB_INTERACTION.md section 6): the argument value '$val' begins with a slash and names a command rather than a path, and MSYS rewrites it SILENTLY - '/$first ..' becomes 'C:/Program Files/Git/$first ..', exit code 0, nothing fails, and the corrupted text lands in whatever record that value was written into. Three accepted forms: double the leading slash ('//$first ..'), prefix the call with MSYS2_ARG_CONV_EXCL='*', or issue the call from the PowerShell tool.")
        }
    }
}

# --------------------------------------------------------------------------- check 7: a long heredoc

# Last, so a more specific refusal above names its own cause first.
if ($heredocSeen -and $cmd.Length -gt 7000) {
    Deny("Blocked by sza guard-bash (canon GITHUB_INTERACTION.md section 6): a heredoc command of $($cmd.Length) characters (the limit is 7000). A command that long dies with 'unexpected EOF while looking for matching' - write the file with the Write tool (scratch under temp/<ticket>/) and run 'python <file>' or 'pwsh -NoProfile -File <file>'.")
}
if ($longestUnquoted -gt 15) {
    Deny("Blocked by sza guard-bash (canon GITHUB_INTERACTION.md section 6): an unquoted heredoc body of $longestUnquoted lines (the limit is 15). The shell expands `$, backticks and backslashes in it without failing - quote the delimiter (<<'EOF'), or write the file with the Write tool.")
}

Allow
