<#
smoke-prefilters.ps1 - prove the REGISTERED pre-filters still reach the payloads their hooks must judge.

This suite exists because of a real regression, and it is the one the canon had no equivalent of. A hook
is wired behind a bash `case` test so PowerShell is spawned only on a payload that could possibly trip it
(AI_USAGE.md section 3). If that pattern matches nothing, the hook is correct and simply never runs - and
a guard that never runs looks exactly like a guard that was never needed. The observed instance: a
pattern `*[A-Z]-[A-Z]*`, intended to catch `Verb-Noun` cmdlets, matched no real cmdlet at all, because in
`Select-Object` the character before the hyphen is lowercase.

So this suite asserts the PATTERN, not the script: it recovers the literal `case` pattern list out of
hooks.json and runs it under Git Bash - the shell the harness actually uses. Testing under the WSL bash
on PATH would test the wrong shell and prove nothing about the registration.

  pwsh -NoProfile -File hooks/tests/smoke-prefilters.ps1

Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract):
  0  every payload landed on the side of the filter it must
  1  at least one did not
  2  could not verify (hooks.json unreadable, a pattern not recoverable, or no Git Bash found)
#>
$ErrorActionPreference = 'Stop'

$hooksDir = Split-Path $PSScriptRoot -Parent
$repoRoot = Split-Path $hooksDir -Parent
$hooksJson = Join-Path $hooksDir 'hooks.json'
$fdCli = Join-Path $repoRoot 'tools/harness/lib/filedo-cli.ps1'
$script:HasFileDoCli = [IO.File]::Exists($fdCli)
if ($script:HasFileDoCli) { . $fdCli }

function Ensure-PrefilterDir([string]$Path) {
    if ($script:HasFileDoCli) { New-SzaFileDoDirectory -Path $Path -Permanent }
    else { $null = New-Item -ItemType Directory -Force -Path $Path }
}
function Write-PrefilterUtf8([string]$Path, [string]$Text) {
    if ($script:HasFileDoCli) { Set-SzaFileDoText -Path $Path -Content $Text -Replace }
    else { [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding $false)) }
}
function Read-PrefilterUtf8([string]$Path) {
    if ($script:HasFileDoCli) { return (Get-SzaFileDoText -Path $Path -PreserveEol) }
    return (Get-Content -LiteralPath $Path -Raw)
}
function Remove-PrefilterPath([string]$Path) {
    if ($script:HasFileDoCli) { Remove-SzaFileDoItem -Path $Path -Permanent -NoUndo -IgnoreErrors }
    else { Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue }
}
$failures = 0
$cases = 0

function Cannot-Verify([string]$msg) {
    Write-Error "smoke-prefilters: $msg - cannot verify" -ErrorAction Continue
    exit 2
}

if (-not (Test-Path -LiteralPath $hooksJson)) { Cannot-Verify 'hooks.json is missing' }

# Git Bash specifically. `bash` on PATH may be WSL, which is a different shell with different pattern
# behaviour and a different PATH - asserting there would prove nothing about the live registration.
$bash = $null
foreach ($cand in @(
    (Join-Path $env:ProgramFiles 'Git\bin\bash.exe'),
    (Join-Path ${env:ProgramFiles(x86)} 'Git\bin\bash.exe'),
    (Join-Path $env:LOCALAPPDATA 'Programs\Git\bin\bash.exe')
)) {
    if ($cand -and (Test-Path -LiteralPath $cand)) { $bash = $cand; break }
}
if (-not $bash) { Cannot-Verify 'Git Bash (Git\bin\bash.exe) not found' }

try { $registered = (Read-PrefilterUtf8 $hooksJson) | ConvertFrom-Json }
catch { Cannot-Verify "hooks.json is not valid JSON: $_" }

# An inline command that is too long cannot be passed on Windows: Claude Code then refuses the whole tool call. A
# long filter belongs in a script file (prefilter-docs.sh, prefilter-own-programs.sh).
$inlineLimit = 2000
$overLimit = @($registered.hooks.PSObject.Properties.Value.hooks.command | Where-Object { $_.Length -gt $inlineLimit })
$cases++
if ($overLimit.Count -eq 0) { Write-Host "PASS  every registered command is at most $inlineLimit characters" }
else {
    $failures++
    foreach ($c in $overLimit) { Write-Host ("FAIL  registered command of {0} characters: {1}.." -f $c.Length, $c.Substring(0, 80)) }
}

# Recover the command string of the PreToolUse registration that invokes a given script.
function Get-RegisteredCommand([string]$scriptName) {
    foreach ($group in $registered.hooks.PreToolUse) {
        foreach ($h in $group.hooks) {
            if ($h.command -like "*$scriptName*") { return [string]$h.command }
        }
    }
    return $null
}

# Recover the literal pattern list out of `case "$input" in <PATTERNS>)`.
function Get-CasePattern([string]$command) {
    $m = [regex]::Match($command, 'case\s+"\$input"\s+in\s+(?<pat>[^)]+)\)')
    if (-not $m.Success) { return $null }
    return $m.Groups['pat'].Value.Trim()
}

# Run the recovered pattern under Git Bash against one payload. Returns 'match' or 'nomatch'.
function Test-Pattern([string]$pattern, [string]$payload) {
    $snippet = "input=`"`$1`"`ncase `"`$input`" in $pattern) echo MATCH ;; esac`n"
    $tmp = [System.IO.Path]::GetTempFileName() + '.sh'
    try {
        Write-PrefilterUtf8 $tmp ($snippet -replace "`r`n", "`n")
        $out = & $bash $tmp $payload 2>&1
        if (($out -join ' ') -match 'MATCH') { return 'match' }
        return 'nomatch'
    }
    finally { Remove-PrefilterPath $tmp }
}

function Json([string]$command) {
    # Build the payload the way the harness does, so quoting inside the command is escaped as it will be
    # live - the slash-argument cases below depend on exactly that escaping.
    return (@{ tool_name = 'Bash'; tool_input = @{ command = $command } } | ConvertTo-Json -Compress)
}

$script:pendingCases = [System.Collections.Generic.List[object]]::new()

# Queue a pattern case; all queued cases run inside one Git Bash process for fast tier execution (< 5 s).
function Assert-Case([string]$label, [string]$pattern, [string]$payload, [string]$expected) {
    $script:cases++
    $script:pendingCases.Add([pscustomobject]@{ idx = $script:pendingCases.Count; label = $label; pattern = $pattern; payload = $payload; expected = $expected })
}

function Invoke-PendingCases {
    if ($script:pendingCases.Count -eq 0) { return }
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('set -f')
    foreach ($item in $script:pendingCases) {
        if ($item.payload -match '[\r\n]') {
            $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($item.payload))
            $lines.Add("input=`$(printf '%s' '$b64' | base64 -d)")
        }
        else {
            $sq = $item.payload.Replace("'", "'\''")
            $lines.Add("input='$sq'")
        }
        $lines.Add("case `"`$input`" in $($item.pattern)) echo '$($item.idx):match' ;; *) echo '$($item.idx):nomatch' ;; esac")
    }
    $tmp = [System.IO.Path]::GetTempFileName() + '.sh'
    $map = @{}
    try {
        Write-PrefilterUtf8 $tmp (($lines -join "`n") + "`n")
        $out = @(& $bash $tmp 2>&1)
        foreach ($ln in $out) {
            if ([string]$ln -match '^(\d+):(match|nomatch)$') { $map[[int]$Matches[1]] = $Matches[2] }
        }
    }
    finally { Remove-PrefilterPath $tmp }
    foreach ($item in $script:pendingCases) {
        $actual = if ($map.ContainsKey($item.idx)) { $map[$item.idx] } else { 'missing' }
        if ($actual -eq $item.expected) {
            Write-Host ("PASS  {0,-52} {1}" -f $item.label, $actual)
        }
        else {
            Write-Host ("FAIL  {0,-52} expected: {1} | actual: {2}" -f $item.label, $item.expected, $actual)
            $script:failures++
        }
    }
}

# ------------------------------------------------------------------ guard-docs: a script pre-filter
if (-not (Get-RegisteredCommand 'prefilter-docs.sh')) { Cannot-Verify 'no PreToolUse registration invokes prefilter-docs.sh' }
$docsRepo = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-docs-pf-' + [guid]::NewGuid().ToString('N'))
try {
    Ensure-PrefilterDir $docsRepo
    Write-PrefilterUtf8 (Join-Path $docsRepo '.sza-profile.json') "{`n  `"publishedDocs`": {`n    `"paths`": [`"site/`", `"README*.md`"],`n    `"scripts`": [`"tools/shot.ps1`"]`n  }`n}`n"
    $env:SZA_DOCS_PWSH = 'echo STARTED'
    $env:CLAUDE_PROJECT_DIR = $docsRepo
    $sh = (Join-Path $hooksDir 'prefilter-docs.sh').Replace('\', '/')
    $docsOther = Join-Path $docsRepo 'other'
    Ensure-PrefilterDir $docsOther
    Write-PrefilterUtf8 (Join-Path $docsOther '.sza-profile.json') '{"publishedDocs":{"paths":["guide/"]}}'
    $bigRows = @(1..4 | ForEach-Object { [ordered]@{ text = ('some "quoted" line' + "`n") * 4000; path = (Join-Path $docsRepo "src\f$_.txt") } })
    foreach ($c in @(
            @('docs: write_text path', @{ path = (Join-Path $docsRepo 'site\a.html'); text = 'x' }, 'match'),
            @('docs: write_text relative path', @{ path = 'site/a.html'; text = 'x' }, 'match'),
            @('docs: write_text writes, second repository', @{ writes = @(@{ path = (Join-Path $docsRepo 'src\a.cs') }, @{ path = (Join-Path $docsOther 'guide\a.md') }) }, 'match'),
            @('docs: replace_text paths, [ ] in a name', @{ paths = @((Join-Path $docsRepo 'src\[id]\a.cs'), (Join-Path $docsOther 'guide\a.md')); pairs = @() }, 'match'),
            @('docs: write_text outside the paths', @{ path = (Join-Path $docsRepo 'src\a.cs'); text = 'x' }, 'nomatch'),
            @('docs: replace_text outside the paths', @{ paths = @((Join-Path $docsRepo 'src\a.cs')); pairs = @() }, 'nomatch'),
            @('docs: edit of a listed path', @{ file_path = (Join-Path $docsRepo 'site\a.html') }, 'match'),
            @('docs: wildcard entry', @{ file_path = (Join-Path $docsRepo 'README.ru.md') }, 'match'),
            @('docs: listed script run', @{ command = 'pwsh -File tools\shot.ps1' }, 'match'),
            @('docs: edit outside the paths', @{ file_path = (Join-Path $docsRepo 'src\a.cs') }, 'nomatch'),
            @('docs: ordinary command', @{ command = 'git status' }, 'nomatch'),
            @('docs: replace_text wildcard for a folder', @{ paths = @((Join-Path $docsRepo 's*\a.html')); pairs = @() }, 'match'),
            @('docs: relative path, cwd inside the folder', @{ path = 'a.html'; text = 'x' }, 'match', (Join-Path $docsRepo 'site')),
            # Ordered: the long text stands before the path, and the last path is 300 KB away from the first.
            @('docs: 300 KB, last row published', @{ writes = @($bigRows + [ordered]@{ text = 'x'; path = (Join-Path $docsRepo 'site\a.html') }) }, 'match'),
            @('docs: 300 KB, nothing published', @{ writes = $bigRows }, 'nomatch'))) {
        $script:cases++
        $json = @{ tool_name = 'Edit'; cwd = $(if ($c.Count -gt 3) { $c[3] } else { $docsRepo }); tool_input = $c[1] } | ConvertTo-Json -Compress -Depth 5
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $out = $json | & $bash $sh 2>&1
        $actual = if ($clock.Elapsed.TotalSeconds -gt 6) { 'slow' } elseif (($out -join ' ') -match 'STARTED') { 'match' } else { 'nomatch' }
        if ($actual -eq $c[2]) { Write-Host ("PASS  {0,-52} {1}" -f $c[0], $actual) }
        else { Write-Host ("FAIL  {0,-52} expected: {1} | actual: {2}" -f $c[0], $c[2], $actual); $script:failures++ }
    }
}
finally {
    Remove-Item Env:SZA_DOCS_PWSH, Env:CLAUDE_PROJECT_DIR -ErrorAction SilentlyContinue
    Remove-PrefilterPath $docsRepo
}

# ------------------------------------------------------------------ the Bash guard: match => the hook runs

$bashCmd = Get-RegisteredCommand 'guard-bash.ps1'
if (-not $bashCmd) { Cannot-Verify 'no PreToolUse registration invokes guard-bash.ps1' }
$bashPat = Get-CasePattern $bashCmd
if (-not $bashPat) { Cannot-Verify 'could not recover the case pattern from the guard-bash registration' }

Write-Host "--- guard-bash pre-filter (must REACH: a payload the script could refuse) ---"
Write-Host "    pattern: $bashPat"
# One per check the script performs, plus the two cmdlet shapes that broke the original pattern.
Assert-Case 'find, no -maxdepth'            $bashPat (Json 'find . -name x') 'match'
Assert-Case 'find, disk-wide root'          $bashPat (Json 'find / -name x') 'match'
Assert-Case '.ps1 in head position'         $bashPat (Json './a.ps1 fk') 'match'
Assert-Case 'cmdlet after a pipe'           $bashPat (Json 'ls | Select-Object -First 3') 'match'
Assert-Case 'cmdlet in head position'       $bashPat (Json 'Get-ChildItem -Recurse') 'match'
Assert-Case 'cmdlet after a separator'      $bashPat (Json 'cd x; Measure-Object') 'match'
Assert-Case 'ps batching idiom, spaced'     $bashPat (Json '& { cmd1; cmd2 }') 'match'
Assert-Case 'ps batching idiom, tight'      $bashPat (Json '&{ cmd1; cmd2 }') 'match'
Assert-Case 'fragile interpreter'           $bashPat (Json 'node -e 1') 'match'
Assert-Case 'fragile npm'                   $bashPat (Json 'npm install') 'match'
Assert-Case 'fragile npx'                   $bashPat (Json 'npx something') 'match'
Assert-Case 'heredoc'                       $bashPat (Json "cat <<'EOF' > x.md`na`nEOF") 'match'
Assert-Case 'slash arg, double-quoted'      $bashPat (Json 'pwsh -File a.ps1 -Reason "/spec-dev now"') 'match'
Assert-Case 'slash arg, single-quoted'      $bashPat (Json "pwsh -File a.ps1 -Reason '/spec-dev now'") 'match'

Write-Host '--- guard-bash pre-filter (must SKIP: the spawn would be pure overhead) ---'
Assert-Case 'plain git'                     $bashPat (Json 'git status') 'nomatch'
Assert-Case 'plain ls'                      $bashPat (Json 'ls -la') 'nomatch'
Assert-Case 'plain cat'                     $bashPat (Json 'cat CANON_VERSION') 'nomatch'
Assert-Case 'plain echo'                    $bashPat (Json 'echo hello world') 'nomatch'
Assert-Case 'grep with a plain pattern'     $bashPat (Json 'grep -n exit tools/check-rules.ps') 'nomatch'
Assert-Case 'git log'                       $bashPat (Json 'git log --oneline -5') 'nomatch'

# ------------------------------------------------------- the fire-and-forget guard: match => the hook runs

$ffCmd = Get-RegisteredCommand 'guard-fire-and-forget.ps1'
if (-not $ffCmd) { Cannot-Verify 'no PreToolUse registration invokes guard-fire-and-forget.ps1' }
$ffPat = Get-CasePattern $ffCmd
if (-not $ffPat) { Cannot-Verify 'could not recover the case pattern from the guard-fire-and-forget registration' }

# This filter tests for the literal field, in both the compact and the spaced JSON form, because the
# harness has emitted both. Matching the bare field NAME would spawn on every foreground call as well -
# which is nearly all of them - so the two must-skip cases below are the load-bearing ones.
Write-Host '--- guard-fire-and-forget pre-filter (must REACH: a backgrounded call) ---'
Write-Host "    pattern: $ffPat"
function BgJson([string]$command, [bool]$spaced) {
    $json = (@{ tool_name = 'Bash'; tool_input = @{ command = $command; run_in_background = $true } } | ConvertTo-Json -Compress)
    if ($spaced) { return ($json -replace '"run_in_background":true', '"run_in_background": true') }
    return $json
}
Assert-Case 'backgrounded, compact form'      $ffPat (BgJson './a.ps1 fk' $false) 'match'
Assert-Case 'backgrounded, spaced form'       $ffPat (BgJson './a.ps1 fk' $true)  'match'
Assert-Case 'backgrounded closure facade'     $ffPat (BgJson 'pwsh -File scripts/post-change.ps1 -File a.kt' $false) 'match'

Write-Host '--- guard-fire-and-forget pre-filter (must SKIP: an ordinary foreground call) ---'
Assert-Case 'foreground call'                 $ffPat (Json './a.ps1 fk') 'nomatch'
Assert-Case 'foreground build'                $ffPat (Json 'pwsh -File ./a.ps1 d') 'nomatch'

# ------------------------------------------------------------------ the Read guard: match => the hook is SKIPPED

$readCmd = Get-RegisteredCommand 'guard-uncapped-read.ps1'
if (-not $readCmd) { Cannot-Verify 'no PreToolUse registration invokes guard-uncapped-read.ps1' }
$readPat = Get-CasePattern $readCmd
if (-not $readPat) { Cannot-Verify 'could not recover the case pattern from the guard-uncapped-read registration' }

# This filter is INVERTED: a match exits 0 early, so `match` here means the hook does NOT run. The
# escape hatch is the thing being asserted, which is why it is tested from this side.
Write-Host '--- guard-uncapped-read pre-filter, inverted (match => hook skipped) ---'
Write-Host "    pattern: $readPat"
$withLimit  = (@{ tool_name = 'Read'; tool_input = @{ file_path = 'x.md'; limit = 50 } } | ConvertTo-Json -Compress)
$withOffset = (@{ tool_name = 'Read'; tool_input = @{ file_path = 'x.md'; offset = 10 } } | ConvertTo-Json -Compress)
$uncapped   = (@{ tool_name = 'Read'; tool_input = @{ file_path = 'x.md' } } | ConvertTo-Json -Compress)
Assert-Case 'explicit limit - hook skipped'   $readPat $withLimit  'match'
Assert-Case 'explicit offset - hook skipped'  $readPat $withOffset 'match'
Assert-Case 'uncapped - hook must run'        $readPat $uncapped   'nomatch'

# ------------------------------------------------------- the rules-budget guard: match => the hook runs

$budgetCmd = Get-RegisteredCommand 'guard-rules-budget.ps1'
if (-not $budgetCmd) { Cannot-Verify 'no PreToolUse registration invokes guard-rules-budget.ps1' }
$budgetPat = Get-CasePattern $budgetCmd
if (-not $budgetPat) { Cannot-Verify 'could not recover the case pattern from the guard-rules-budget registration' }

function EditJson([string]$path) {
    return (@{ tool_name = 'Write'; tool_input = @{ file_path = $path; content = 'x' } } | ConvertTo-Json -Compress)
}

Write-Host '--- guard-rules-budget pre-filter (must REACH: rules files and memory indexes) ---'
Write-Host "    pattern: $budgetPat"
Assert-Case 'CLAUDE.md write'                 $budgetPat (EditJson 'P:/repo/CLAUDE.md') 'match'
Assert-Case 'AGENTS.md write'                 $budgetPat (EditJson 'P:/repo/AGENTS.md') 'match'
Assert-Case 'GEMINI.md write'                 $budgetPat (EditJson 'P:/repo/GEMINI.md') 'match'
Assert-Case '.claude memory MEMORY.md write'  $budgetPat (EditJson 'C:/Users/me/.claude/projects/p/memory/MEMORY.md') 'match'
Assert-Case 'repo memory/MEMORY.md write'     $budgetPat (EditJson 'P:/repo/memory/MEMORY.md') 'match'

function FileDoJson([string]$tool, [hashtable]$in) {
    return (@{ tool_name = "mcp__filedo__$tool"; tool_input = $in } | ConvertTo-Json -Compress -Depth 5)
}
Assert-Case 'write_text CLAUDE.md'            $budgetPat (FileDoJson 'write_text' @{ path = 'P:/repo/CLAUDE.md'; text = 'x' }) 'match'
Assert-Case 'write_text writes AGENTS.md'     $budgetPat (FileDoJson 'write_text' @{ writes = @(@{ path = 'P:/repo/AGENTS.md'; text = 'x' }) }) 'match'
Assert-Case 'replace_text GEMINI.md'          $budgetPat (FileDoJson 'replace_text' @{ paths = @('P:/repo/GEMINI.md') }) 'match'
Assert-Case 'write_text source file'          $budgetPat (FileDoJson 'write_text' @{ path = 'P:/repo/src/app.cs'; text = 'x' }) 'nomatch'

Write-Host '--- guard-rules-budget pre-filter (must SKIP: ordinary files) ---'
Assert-Case 'README.md write'                 $budgetPat (EditJson 'P:/repo/README.md') 'nomatch'
Assert-Case 'source file write'               $budgetPat (EditJson 'P:/repo/src/app.cs') 'nomatch'

# ------------------------------------------------------- the own-programs nudge: match => the hook runs

$ownCmd = Get-RegisteredCommand 'prefilter-own-programs.sh'
if (-not $ownCmd) { Cannot-Verify 'no PreToolUse registration invokes prefilter-own-programs.sh' }
$ownPat = Get-CasePattern (Read-PrefilterUtf8 (Join-Path $hooksDir 'prefilter-own-programs.sh'))
if (-not $ownPat) { Cannot-Verify 'could not recover the case pattern from the nudge-own-programs registration' }

Write-Host '--- nudge-own-programs pre-filter (must REACH: copy, list/size, checksum, delete/move, archive, replace-text, wait, sys-query) ---'
Write-Host "    pattern: $ownPat"
Assert-Case 'cp command'                      $ownPat (Json 'cp -r src dst') 'match'
Assert-Case 'robocopy command'                $ownPat (Json 'robocopy src dst /E') 'match'
Assert-Case 'sha256sum command'               $ownPat (Json 'sha256sum file.bin') 'match'
Assert-Case 'Get-FileHash command'            $ownPat (Json 'pwsh -Command "Get-FileHash a.txt"') 'match'
Assert-Case 'tar archive command'             $ownPat (Json 'tar -czf out.tar.gz dir') 'match'
Assert-Case 'Compress-Archive command'        $ownPat (Json 'pwsh -Command "Compress-Archive a b.zip"') 'match'
Assert-Case 'du size command'                 $ownPat (Json 'du -sh .') 'match'
Assert-Case 'ls -la listing command'          $ownPat (Json 'ls -la') 'match'
Assert-Case 'plain ls alone'                              $ownPat (Json 'ls') 'match'
Assert-Case 'plain ls dir'                                $ownPat (Json 'ls src') 'match'
Assert-Case 'ls before semicolon'                         $ownPat (Json 'ls;echo x') 'match'
Assert-Case 'ls after &&'                                 $ownPat (Json 'cd src && ls') 'match'
Assert-Case 'ls on a new line'                            $ownPat (Json "echo x`nls") 'match'
Assert-Case 'pwsh quoted ls'                              $ownPat (Json 'pwsh -Command "ls"') 'match'
Assert-Case 'Get-ChildItem command'           $ownPat (Json 'pwsh -Command "Get-ChildItem src"') 'match'
Assert-Case 'rm delete command'               $ownPat (Json 'rm -rf tmp') 'match'
Assert-Case 'mv move command'                 $ownPat (Json 'mv a b') 'match'
Assert-Case 'Remove-Item command'             $ownPat (Json 'pwsh -Command "Remove-Item x"') 'match'
Assert-Case 'sed -i replace command'          $ownPat (Json "sed -i 's/a/b/g' f.txt") 'match'
Assert-Case 'Set-Content replace command'     $ownPat (Json "pwsh -Command `"(Get-Content f) -replace 'a','b' | Set-Content f`"") 'match'
Assert-Case 'PS lowercase writealltext'       $ownPat (Json "[io.file]::writealltext('f.txt', [io.file]::readalltext('f.txt').Replace('a','b'))") 'match'
Assert-Case 'PS .Replace( call'               $ownPat (Json "pwsh -Command `"`$s.Replace('a','b')`"") 'match'
Assert-Case 'Python re.sub write command'     $ownPat (Json "python -c `"import re; open('f','w').write(re.sub('a','b',open('f').read()))`"") 'match'
Assert-Case 'Python write_text command'       $ownPat (Json "python -c `"from pathlib import Path; p=Path('f'); p.write_text(p.read_text())`"") 'match'
Assert-Case 'sleep wait command'              $ownPat (Json 'sleep 5') 'match'
Assert-Case 'Start-Sleep command'             $ownPat (Json 'pwsh -Command "Start-Sleep -Seconds 2"') 'match'
Assert-Case 'tasklist process query'          $ownPat (Json 'tasklist') 'match'
Assert-Case 'ps aux process query'            $ownPat (Json 'ps aux') 'match'
Assert-Case 'Get-Process command'             $ownPat (Json 'pwsh -Command "Get-Process"') 'match'
Assert-Case 'gps alias command'               $ownPat (Json 'pwsh -Command "gps"') 'match'
Assert-Case 'find -name command'              $ownPat (Json 'find . -name "*.cs"') 'match'
Assert-Case 'find -iname command'             $ownPat (Json 'cd src && find . -iname "*.md"') 'match'
Assert-Case 'gci semicolon command'           $ownPat (Json 'cd src;gci -Recurse') 'match'
Assert-Case 'dir /s command'                  $ownPat (Json 'dir /s C:\proj') 'match'
Assert-Case 'Get-WinEvent command'            $ownPat (Json 'Get-WinEvent -LogName Application') 'match'
Assert-Case 'Get-EventLog command'            $ownPat (Json 'Get-EventLog -LogName System') 'match'
Assert-Case 'wevtutil qe command'             $ownPat (Json 'wevtutil qe System /c:5') 'match'
Assert-Case 'Get-CimInstance command'         $ownPat (Json 'pwsh -Command "Get-CimInstance Win32_OperatingSystem"') 'match'
Assert-Case 'CopyFromScreen capture'          $ownPat (Json 'pwsh -Command "$g.CopyFromScreen(0,0,0,0,$sz)"') 'match'
Assert-Case 'PrintWindow capture'             $ownPat (Json 'pwsh -Command "Add-Type -MemberDefinition ''[DllImport(\"user32.dll\")] bool PrintWindow();''"') 'match'
Assert-Case 'FindWindow user32 P/Invoke'      $ownPat (Json 'pwsh -Command "Add-Type -MemberDefinition ''[DllImport(\"user32.dll\")] IntPtr FindWindow();''"') 'match'
Assert-Case 'MainWindowHandle query'          $ownPat (Json 'pwsh -Command "$p.MainWindowHandle"') 'match'
Assert-Case 'System.Windows.Automation'       $ownPat (Json 'pwsh -Command "[System.Windows.Automation.AutomationElement]::RootElement"') 'match'
Assert-Case 'ffmpeg gdigrab capture'          $ownPat (Json 'ffmpeg -f gdigrab -i desktop out.mp4') 'match'
Assert-Case 'ssh to another PC'               $ownPat (Json 'ssh SZAMEDIA type a.log') 'match'
Assert-Case 'scp from another PC'             $ownPat (Json 'scp SZAMEDIA:a.log temp/') 'match'
Assert-Case 'adb pull file'                   $ownPat (Json 'adb pull /sdcard/a.log temp/') 'match'
Assert-Case 'adb -s pull file'                $ownPat (Json 'adb -s emulator-5554 pull /sdcard/a.log .') 'match'
Assert-Case 'adb.exe -s pull file'            $ownPat (Json 'adb.exe -s SER1 pull /sdcard/a.log .') 'match'
Assert-Case 'Invoke-Command remote session'   $ownPat (Json 'pwsh -Command "Invoke-Command -ComputerName SZAMEDIA {1}"') 'match'

# PowerShell matcher registration for nudge-own-programs.ps1 (CANONR-0761).
$psOwnGroup = @($registered.hooks.PreToolUse | Where-Object { $_.matcher -eq 'PowerShell' })
$psOwn = @($psOwnGroup | ForEach-Object { $_.hooks } | Where-Object { $_.command -like '*prefilter-own-programs.sh*' })
$psOwnPat = $null
if ($psOwn.Count -eq 0) { $failures++; Write-Host 'FAIL: no PowerShell-matcher registration invokes prefilter-own-programs.sh' }
else {
    Write-Host 'PASS: nudge-own-programs is registered under the PowerShell matcher'
    $psOwnPat = $ownPat   # both matchers run the same script, so there is one pattern
    Assert-Case 'PS Get-ChildItem -Recurse'       $psOwnPat (Json 'Get-ChildItem src -Recurse') 'match'
    Assert-Case 'PS Get-WinEvent'                 $psOwnPat (Json 'Get-WinEvent -LogName Application') 'match'
    Assert-Case 'PS Get-EventLog'                 $psOwnPat (Json 'Get-EventLog -LogName System') 'match'
    Assert-Case 'PS wevtutil qe'                  $psOwnPat (Json 'wevtutil qe System /c:5') 'match'
    Assert-Case 'PS re.sub write'                 $psOwnPat (Json "python -c `"import re; open('f','w').write(re.sub('a','b',open('f').read()))`"") 'match'
    Assert-Case 'PS write_text'                   $psOwnPat (Json "python -c `"from pathlib import Path; p=Path('f'); p.write_text(p.read_text())`"") 'match'
    Assert-Case 'PS writealltext lower'           $psOwnPat (Json "[io.file]::writealltext('f.txt', [io.file]::readalltext('f.txt').Replace('a','b'))") 'match'
    Assert-Case 'PS git status skip'              $psOwnPat (Json 'git status') 'nomatch'
    Assert-Case 'PS python script skip'           $psOwnPat (Json 'python tools/docs/check-documents.py') 'nomatch'
    Assert-Case 'PS python print skip'            $psOwnPat (Json 'python -c "print(1)"') 'nomatch'
}

# Named FileDO family cases required by CANONR-0851.
foreach ($named in @(
    'handle64 x',
    'openfiles',
    'gwmi Win32_Process',
    'dir C:\x /s',
    'taskkill /pid 1',
    'Stop-Process -Id 1',
    'jq . a.json',
    'netstat -ano',
    'Get-Content a.log -Wait',
    'Get-Content a.log',
    'gc a.log',
    'schtasks /query',
    'where.exe git',
    'New-Object IO.FileSystemWatcher',
    '(Get-Item CLAUDE.md).Length',
    'Get-Item P:\ | Select-Object Length',
    'ls CLAUDE.md',
    'ls -d src',
    'cat a.md',
    'head -20 a.md',
    'rg foo',
    'grep -n x a.md',
    'x; cat a.md'
)) {
    Assert-Case "named Bash: $named" $ownPat (Json $named) 'match'
    if ($psOwnPat) { Assert-Case "named PS: $named" $psOwnPat (Json $named) 'match' }
}

# Generated coverage for every head in tools/own-programs-families.json (CANONR-0851).
$familiesPath = Join-Path $repoRoot 'tools/own-programs-families.json'
if (-not (Test-Path -LiteralPath $familiesPath)) { Cannot-Verify 'tools/own-programs-families.json is missing' }
try { $familySpec = (Read-PrefilterUtf8 $familiesPath) | ConvertFrom-Json -Depth 12 }
catch { Cannot-Verify "tools/own-programs-families.json is not valid JSON: $_" }

function Get-FamilySampleCommand([string]$famId, [string]$head, [string]$source) {
    $h = $head.ToLowerInvariant()
    switch ($h) {
        'certutil'           { return 'certutil -hashfile a.txt SHA256' }
        'ls'                 { return 'ls -la' }
        'dir'                { return 'dir C:\x /s' }
        'find'               { return 'find . -name x' }
        'sed'                { return "sed -i 's/a/b/' f.txt" }
        'perl'               { return "perl -pi -e 's/a/b/' f.txt" }
        'python'             { return 'python -c "a.replace(''x'',''y''); open(''z'',''w'').write(a)"' }
        'python3'            { return 'python3 -c "a.replace(''x'',''y''); open(''z'',''w'').write(a)"' }
        'py'                 { return 'py -c "a.replace(''x'',''y''); open(''z'',''w'').write(a)"' }
        'timeout'            { if ($famId -eq 'proc_run') { return 'timeout 30s make test' } return 'timeout /t 5' }
        'pnputil'            { return 'pnputil /enum-devices' }
        'wevtutil'           { return 'wevtutil qe System /c:5' }
        'sc'                 { return 'sc query wuauserv' }
        'schtasks'           { return 'schtasks /query' }
        'winget'             { return 'winget list' }
        'reg'                { return 'reg query HKCU\Software\Demo' }
        'get-command'        { return 'get-command git' }
        'gcm'                { return 'gcm git' }
        'start-process'      { return 'start-process tool.exe -Wait' }
        'saps'               { return 'saps tool.exe -Wait' }
        'add-content'        { return 'add-content a.jsonl "{}"' }
        'ac'                 { return 'ac a.jsonl "{}"' }
        'new-item'           { return 'new-item -ItemType Junction -Path a -Target b' }
        'ni'                 { return 'ni -ItemType Junction -Path a -Target b' }
        'curl'               { return 'curl -o out.zip https://example.com/a.zip' }
        'invoke-webrequest'  { return 'invoke-webrequest https://example.com/a.zip -OutFile out.zip' }
        'iwr'                { return 'iwr https://example.com/a.zip -OutFile out.zip' }
        'wget'               { return 'wget -O out.zip https://example.com/a.zip' }
        'tail'               { return 'tail -f app.log' }
        'get-content'        { return 'get-content a.log -Wait' }
        'gc'                 { return 'gc a.log -Wait' }
        'cat'                { return 'cat a.log -Wait' }
        'ffmpeg'             { return 'ffmpeg -f gdigrab -i desktop out.mp4' }
        'nircmd'             { if ($famId -eq 'power') { return 'nircmd standby' } return 'nircmd setsysvolume 32768' }
        'shutdown'           { return 'shutdown /r /t 0' }
        'rundll32'           { return 'rundll32 powrprof.dll,SetSuspendState 0,1,0' }
        'invoke-command'     { return 'invoke-command -ComputerName SZAMEDIA { 1 }' }
        'icm'                { return 'icm -ComputerName SZAMEDIA { 1 }' }
        'copy-item'          { if ($famId -eq 'exchange_schedule') { return 'copy-item -FromSession $s a.log .' } return 'copy-item a b' }
        'cpi'                { return 'cpi -FromSession $s a.log .' }
        'get-ciminstance'    { return 'get-ciminstance Win32_Process' }
        'get-wmiobject'      { return 'get-wmiobject Win32_Process' }
        'gwmi'               { return 'gwmi Win32_Process' }
        'wmic'               { return 'wmic process get name' }
        'get-process'        { if ($source -eq 'guardRules') { return 'get-process | select Name,Path' } return 'get-process' }
        'gps'                { if ($source -eq 'guardRules') { return 'gps | select Name,Path' } return 'gps' }
        'get-item'           { return '(Get-Item CLAUDE.md).Length' }
        'adb'                { return 'adb -s SER1 pull /sdcard/a.txt .' }
        default              { return "$head x" }
    }
}

$seenFamilyHeads = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($fam in @($familySpec.families)) {
    $famId = [string]$fam.id
    $entries = [System.Collections.Generic.List[object]]::new()
    if ($fam.PSObject.Properties['bypassHeads'] -and $fam.bypassHeads) {
        foreach ($h in @($fam.bypassHeads)) { $entries.Add([pscustomobject]@{ head = [string]$h; src = 'bypassHeads' }) }
    }
    if ($fam.PSObject.Properties['bypassHeadsRequireArg'] -and $fam.bypassHeadsRequireArg) {
        foreach ($h in @($fam.bypassHeadsRequireArg)) { $entries.Add([pscustomobject]@{ head = [string]$h; src = 'bypassHeadsRequireArg' }) }
    }
    if ($fam.PSObject.Properties['bypassConditional'] -and $fam.bypassConditional) {
        foreach ($cond in @($fam.bypassConditional)) {
            foreach ($h in @($cond.heads)) { $entries.Add([pscustomobject]@{ head = [string]$h; src = 'bypassConditional' }) }
        }
    }
    if ($fam.PSObject.Properties['guardRules'] -and $fam.guardRules) {
        foreach ($rule in @($fam.guardRules)) {
            foreach ($h in @($rule.heads)) { $entries.Add([pscustomobject]@{ head = [string]$h; src = 'guardRules' }) }
        }
    }
    foreach ($e in $entries) {
        $sample = Get-FamilySampleCommand $famId $e.head $e.src
        $key = "$($e.head)|$sample"
        if (-not $seenFamilyHeads.Add($key)) { continue }
        Assert-Case "fam Bash $($e.src): $($e.head)" $ownPat (Json $sample) 'match'
        if ($psOwnPat) { Assert-Case "fam PS $($e.src): $($e.head)" $psOwnPat (Json $sample) 'match' }
    }
}

Write-Host '--- nudge-own-programs pre-filter (must SKIP: ordinary commands) ---'
foreach ($skip in @(
    'git status',
    'npm test',
    'git ls-files',
    'echo tools false also pulls',
    'node x.js',
    'filedo copy src dst',
    'filedo query system --json',
    'CyrFlip.exe screenshot window --window-title Demo --out a.png',
    'pwsh -NoProfile -File tools/check-rules.ps1',
    'fms-agent run SZAMEDIA device status --json',
    'adb devices',
    'adb shell getprop ro.product.model',
    'adb --version',
    'filedo android log --host adb:SER1 --json',
    'echo action package script unit skill regex parent desktop concat handle_error',
    'New-Item a.txt',
    'Add-Content a.log hi',
    'echo --timeout 30',
    'Get-Date | where { $_.Year }',
    'dir C:\x',
    'sc start svc',
    'reg add HKCU\Demo',
    'python tools/docs/check-documents.py',
    'python -c "print(1)"'
)) {
    Assert-Case "skip Bash: $skip" $ownPat (Json $skip) 'nomatch'
    if ($psOwnPat -and $skip -in @('git status', 'npm test', 'node x.js')) {
        Assert-Case "skip PS: $skip" $psOwnPat (Json $skip) 'nomatch'
    }
}

# ------------------------------------------------------- the host-GUI guard: match => the hook runs

$guiCmd = Get-RegisteredCommand 'guard-host-gui.ps1'
if (-not $guiCmd) { Cannot-Verify 'no PreToolUse registration invokes guard-host-gui.ps1' }
$guiPat = Get-CasePattern $guiCmd
if (-not $guiPat) { Cannot-Verify 'could not recover the case pattern from the guard-host-gui registration' }

Write-Host '--- guard-host-gui pre-filter (must REACH: host GUI selftest / WPF / WinForms / temp scripts) ---'
Write-Host "    pattern: $guiPat"
Assert-Case 'direct --selftest'               $guiPat (Json '.\FileDo.exe --selftest') 'match'
Assert-Case 'build.ps1 -SelfTest'             $guiPat (Json 'pwsh -NoProfile -File build.ps1 -SelfTest') 'match'
Assert-Case 'temp selftest script (slash)'    $guiPat (Json 'pwsh -NoProfile -File temp/FILEDO-0776/run-selftests.ps1') 'match'
Assert-Case 'temp generic script (backslash)' $guiPat (Json 'pwsh -NoProfile -File temp\FILEDO-0776\verify.ps1') 'match'
Assert-Case 'PresentationFramework load'      $guiPat (Json 'pwsh -Command "Add-Type -AssemblyName PresentationFramework"') 'match'
Assert-Case 'System.Windows.Forms load'       $guiPat (Json 'pwsh -Command "Add-Type -AssemblyName System.Windows.Forms"') 'match'
Assert-Case 'SelfTestSettings invocation'     $guiPat (Json 'pwsh -Command "[SelfTestSettings]::Run()"') 'match'
Assert-Case 'filedo power restart'            $guiPat (Json 'filedo power restart --yes --json') 'match'
Assert-Case 'shutdown.exe'                    $guiPat (Json 'C:\Windows\System32\shutdown.exe /r /t 0') 'match'
Assert-Case 'Restart-Computer'                $guiPat (Json 'Restart-Computer -Force') 'match'
Assert-Case 'CyrFlip device sleep'            $guiPat (Json 'CyrFlip.exe device sleep') 'match'
Assert-Case 'adb media_session volume raise'  $guiPat (Json 'adb shell cmd media_session volume --stream 3 --set 1') 'match'
Assert-Case 'adb media volume raise'          $guiPat (Json 'adb shell media volume --stream 3 --set 7') 'match'
Assert-Case 'adb input keyevent 24'           $guiPat (Json 'adb shell input keyevent 24') 'match'
Assert-Case 'adb settings volume_music'       $guiPat (Json 'adb shell settings put system volume_music_speaker 5') 'match'
Assert-Case 'adb settings volume_ring'        $guiPat (Json 'adb shell settings put system volume_ring_speaker 0') 'match'
Assert-Case 'adb settings volume_alarm'       $guiPat (Json 'adb shell settings put system volume_alarm_speaker 3') 'match'
Assert-Case 'emulator -avd'                   $guiPat (Json 'emulator -no-window -avd Pixel_9') 'match'
Assert-Case 'emulator.exe start-process'      $guiPat (Json 'Start-Process emulator.exe -ArgumentList $a') 'match'
Assert-Case 'emulator @avd'                   $guiPat (Json 'emulator @Pixel_9') 'match'
Assert-Case 'flutter emulators launch'        $guiPat (Json 'flutter emulators --launch Pixel_9') 'match'
Assert-Case 'android emulator start'          $guiPat (Json 'android emulator start Pixel_9') 'match'

# The PowerShell tool has its own matcher: the same guard must be registered there too (CANONR-0668).
$psGroup = @($registered.hooks.PreToolUse | Where-Object { $_.matcher -eq 'PowerShell' })
$psGui = @($psGroup | ForEach-Object { $_.hooks } | Where-Object { $_.command -like '*guard-host-gui.ps1*' })
if ($psGui.Count -eq 0) { $failures++; Write-Host 'FAIL: no PowerShell-matcher registration invokes guard-host-gui.ps1' }
else {
    Write-Host 'PASS: guard-host-gui is registered under the PowerShell matcher'
    $psGuiPat = Get-CasePattern ([string]$psGui[0].command)
    $cases++
    if ($psGuiPat -eq $guiPat) { Write-Host 'PASS: guard-host-gui PowerShell pre-filter matches Bash pre-filter' }
    else { $failures++; Write-Host "FAIL: guard-host-gui PowerShell pre-filter differs from Bash pre-filter ($psGuiPat)" }
}

Write-Host '--- guard-host-gui pre-filter (must SKIP: ordinary commands) ---'
Assert-Case 'plain git status'                $guiPat (Json 'git status') 'nomatch'
Assert-Case 'plain build.ps1'                 $guiPat (Json 'pwsh -NoProfile -File build.ps1') 'nomatch'
Assert-Case 'plain check-rules.ps1'           $guiPat (Json 'pwsh -NoProfile -File tools/check-rules.ps1') 'nomatch'
Assert-Case 'plain rg search'                 $guiPat (Json 'rg -n exit tools/check-rules.ps') 'nomatch'
Assert-Case 'plain adb devices'               $guiPat (Json 'adb devices') 'nomatch'
Assert-Case 'adb on an emulator serial'       $guiPat (Json 'adb -s emulator-5554 shell getprop sys.boot_completed') 'nomatch'
Assert-Case 'plain adb getprop'               $guiPat (Json 'adb shell getprop ro.product.model') 'nomatch'
Assert-Case 'plain adb dumpsys audio'         $guiPat (Json 'adb shell dumpsys audio') 'nomatch'

# ------------------------------------------------------- the domain-scope guard: env-var pre-filter

# The three write guards: Edit, Write and the two FileDO text calls reach them; no read does.
foreach ($script in @('prefilter-docs.sh', 'guard-domain-scope.ps1', 'guard-rules-budget.ps1')) {
    $matcher = [string](@($registered.hooks.PreToolUse | Where-Object { @($_.hooks.command) -like "*$script*" })[0].matcher)
    foreach ($row in @(
            @('Edit', $true), @('Write', $true), @('mcp__filedo__write_text', $true), @('mcp__filedo__replace_text', $true),
            @('Read', $false), @('mcp__filedo__read_text', $false), @('mcp__filedo__find_text', $false))) {
        $cases++
        $label = "$script matcher $(if ($row[1]) { 'takes' } else { 'skips' }) $($row[0])"
        if (($row[0] -cmatch "^(?:$matcher)`$") -eq $row[1]) { Write-Host "PASS  $label" }
        else { $failures++; Write-Host "FAIL  $label ($matcher)" }
    }
}

$domGroup = @($registered.hooks.PreToolUse | Where-Object { @($_.hooks.command) -like '*guard-domain-scope.ps1*' })
$domCmd = @($domGroup | ForEach-Object { $_.hooks } | Where-Object { $_.command -like '*guard-domain-scope.ps1*' } | Select-Object -First 1 -ExpandProperty command)
if (-not $domCmd) { Cannot-Verify 'no PreToolUse registration invokes guard-domain-scope.ps1' }
if ($domCmd -notmatch 'test\s+-n\s+"\$SZA_PASS_ALLOWED_DOMAINS"') {
    Cannot-Verify 'guard-domain-scope registration does not pre-filter on test -n "$SZA_PASS_ALLOWED_DOMAINS"'
}
$domStub = [regex]::Replace($domCmd, 'pwsh\s+[^;]+guard-domain-scope\.ps1"?', 'echo STARTED')
if ($domStub -eq $domCmd) { Cannot-Verify 'could not stub pwsh in the guard-domain-scope registration' }
$domFailStub = [regex]::Replace($domCmd, 'pwsh\s+[^;]+guard-domain-scope\.ps1"?', '{ echo STARTED; exit 2; }')
Write-Host '--- guard-domain-scope pre-filter (env var unset/empty skips pwsh; set invokes and propagates exit) ---'
$domScript = @(
    "unset SZA_PASS_ALLOWED_DOMAINS; out=`$($domStub); rc=`$?; echo `"unset:`$rc:`$out`""
    "SZA_PASS_ALLOWED_DOMAINS=''; export SZA_PASS_ALLOWED_DOMAINS; out=`$($domStub); rc=`$?; echo `"empty:`$rc:`$out`""
    "SZA_PASS_ALLOWED_DOMAINS='Code.Harness'; export SZA_PASS_ALLOWED_DOMAINS; out=`$($domStub); rc=`$?; echo `"set:`$rc:`$out`""
    "SZA_PASS_ALLOWED_DOMAINS='Code.Harness'; export SZA_PASS_ALLOWED_DOMAINS; out=`$($domFailStub); rc=`$?; echo `"deny:`$rc:`$out`""
) -join "`n"
$domTmp = [System.IO.Path]::GetTempFileName() + '.sh'
try {
    Write-PrefilterUtf8 $domTmp ($domScript + "`n")
    $domOut = @(& $bash $domTmp 2>&1)
    $domMap = @{}
    foreach ($ln in $domOut) {
        if ([string]$ln -match '^(unset|empty|set|deny):(\d+):(.*)$') { $domMap[$Matches[1]] = "$($Matches[2]):$($Matches[3])" }
    }
    foreach ($exp in @(
        @('unset', '0:'),
        @('empty', '0:'),
        @('set', '0:STARTED'),
        @('deny', '2:STARTED')
    )) {
        $script:cases++
        $actual = if ($domMap.ContainsKey($exp[0])) { $domMap[$exp[0]] } else { 'missing' }
        if ($actual -eq $exp[1]) { Write-Host ("PASS  {0,-52} {1}" -f "domain-scope: $($exp[0])", $actual) }
        else { Write-Host ("FAIL  {0,-52} expected: {1} | actual: {2}" -f "domain-scope: $($exp[0])", $exp[1], $actual); $script:failures++ }
    }
}
finally { Remove-PrefilterPath $domTmp }

# ------------------------------------------------------- the FileDO MCP host-lease guard: pre-filter

$mcpGroup = @($registered.hooks.PreToolUse | Where-Object { $_.matcher -like 'mcp__filedo__*' })
$mcpCmd = @($mcpGroup | ForEach-Object { $_.hooks } | Where-Object { $_.command -like '*guard-filedo-mcp-lease.ps1*' } | Select-Object -First 1 -ExpandProperty command)
if (-not $mcpCmd) { Cannot-Verify 'no mcp__filedo__* PreToolUse registration invokes guard-filedo-mcp-lease.ps1' }
$mcpMatcher = [string]($mcpGroup[0].matcher)
$mcpStub = [regex]::Replace($mcpCmd, 'pwsh\s+[^;]+guard-filedo-mcp-lease\.ps1"?', 'echo STARTED')
if ($mcpStub -eq $mcpCmd) { Cannot-Verify 'could not stub pwsh in the guard-filedo-mcp-lease registration' }
Write-Host '--- guard-filedo-mcp-lease matcher & pre-filter ---'
foreach ($rt in @('list', 'exists', 'file_info', 'read_text', 'find_text', 'checksum', 'compare', 'sizes', 'processes', 'past', 'read_archive', 'wait', 'android_log')) {
    $script:cases++
    if ("mcp__filedo__$rt" -notmatch $mcpMatcher) { Write-Host ("PASS  {0,-52} skipped" -f "mcp matcher skips read-only: $rt") }
    else { Write-Host ("FAIL  {0,-52} matcher unexpectedly caught read-only tool" -f "mcp matcher skips read-only: $rt"); $script:failures++ }
}
foreach ($mt in @('copy', 'copy_batch', 'move', 'move_batch', 'delete', 'write_text', 'replace_text', 'undo', 'android_packages', 'power')) {
    $script:cases++
    if ("mcp__filedo__$mt" -match $mcpMatcher) { Write-Host ("PASS  {0,-52} matched" -f "mcp matcher catches mutating: $mt") }
    else { Write-Host ("FAIL  {0,-52} matcher missed mutating tool" -f "mcp matcher catches mutating: $mt"); $script:failures++ }
}
$mcpCases = @(
    @{ id = 'wt_local';   label = 'mcp local write_text skipped';          expect = '0:';        json = (@{ tool_name = 'mcp__filedo__write_text'; tool_input = @{ path = 'a.txt'; text = 'hi' } } | ConvertTo-Json -Compress) }
    @{ id = 'wt_remote';  label = 'mcp remote write_text reaches';         expect = '0:STARTED'; json = (@{ tool_name = 'mcp__filedo__write_text'; tool_input = @{ host = 'BOX1'; path = 'C:/a.txt'; text = 'hi' } } | ConvertTo-Json -Compress) }
    @{ id = 'cp_from';    label = 'mcp copy from-host only skipped';       expect = '0:';        json = (@{ tool_name = 'mcp__filedo__copy'; tool_input = @{ 'from-host' = 'BOX1'; sources = @('C:/a'); destination = 'C:/b' } } | ConvertTo-Json -Compress) }
    @{ id = 'cp_to';      label = 'mcp copy to-host reaches';              expect = '0:STARTED'; json = (@{ tool_name = 'mcp__filedo__copy'; tool_input = @{ 'from-host' = 'BOX1'; 'to-host' = 'BOX2'; sources = @('C:/a'); destination = 'C:/b' } } | ConvertTo-Json -Compress) }
    @{ id = 'mv_from';    label = 'mcp move from-host reaches';            expect = '0:STARTED'; json = (@{ tool_name = 'mcp__filedo__move'; tool_input = @{ 'from-host' = 'BOX1'; sources = @('C:/a'); destination = 'C:/b' } } | ConvertTo-Json -Compress) }
    @{ id = 'ap_list';    label = 'mcp remote android_packages list skip'; expect = '0:';        json = (@{ tool_name = 'mcp__filedo__android_packages'; tool_input = @{ host = 'adb:SER1' } } | ConvertTo-Json -Compress) }
    @{ id = 'ap_inst';    label = 'mcp remote android_packages install';   expect = '0:STARTED'; json = (@{ tool_name = 'mcp__filedo__android_packages'; tool_input = @{ host = 'adb:SER1'; install = 'a.apk' } } | ConvertTo-Json -Compress) }
    @{ id = 'undo_list';  label = 'mcp remote undo list skipped';          expect = '0:';        json = (@{ tool_name = 'mcp__filedo__undo'; tool_input = @{ host = 'BOX1' } } | ConvertTo-Json -Compress) }
    @{ id = 'undo_run';   label = 'mcp remote undo run-id reaches';        expect = '0:STARTED'; json = (@{ tool_name = 'mcp__filedo__undo'; tool_input = @{ host = 'BOX1'; 'run-id' = 7 } } | ConvertTo-Json -Compress) }
    @{ id = 'pw_local';   label = 'mcp local power restart reaches';       expect = '0:STARTED'; json = (@{ tool_name = 'mcp__filedo__power'; tool_input = @{ action = 'restart' } } | ConvertTo-Json -Compress) }
    @{ id = 'pw_host';    label = 'mcp remote power restart reaches';      expect = '0:STARTED'; json = (@{ tool_name = 'mcp__filedo__power'; tool_input = @{ action = 'restart'; host = 'BOX1' } } | ConvertTo-Json -Compress) }
    @{ id = 'pw_status';  label = 'mcp remote power status skipped';       expect = '0:';        json = (@{ tool_name = 'mcp__filedo__power'; tool_input = @{ action = 'status'; host = 'BOX1' } } | ConvertTo-Json -Compress) }
    @{ id = 'mv_batch';   label = 'mcp move_batch from-host reaches';      expect = '0:STARTED'; json = (@{ tool_name = 'mcp__filedo__move_batch'; tool_input = @{ 'from-host' = 'BOX1'; items = @(@{ src = 'C:/a'; dst = 'C:/b' }) } } | ConvertTo-Json -Compress -Depth 5) }
    @{ id = 'cpb_from';   label = 'mcp copy_batch from-host only skipped'; expect = '0:';        json = (@{ tool_name = 'mcp__filedo__copy_batch'; tool_input = @{ 'from-host' = 'BOX1'; items = @(@{ src = 'C:/a'; dst = 'C:/b' }) } } | ConvertTo-Json -Compress -Depth 5) }
    @{ id = 'cpb_host';   label = 'mcp copy_batch host reaches';           expect = '0:STARTED'; json = (@{ tool_name = 'mcp__filedo__copy_batch'; tool_input = @{ host = 'BOX1'; items = @(@{ src = 'C:/a'; dst = 'C:/b' }) } } | ConvertTo-Json -Compress -Depth 5) }
)
$mcpLines = foreach ($mc in $mcpCases) {
    $sq = $mc.json.Replace("'", "'\''")
    "out=`$(printf '%s' '$sq' | { $mcpStub; }); rc=`$?; echo `"$($mc.id):`$rc:`$out`""
}
$mcpTmp = [System.IO.Path]::GetTempFileName() + '.sh'
try {
    Write-PrefilterUtf8 $mcpTmp (($mcpLines -join "`n") + "`n")
    $mcpOut = @(& $bash $mcpTmp 2>&1)
    $mcpMap = @{}
    foreach ($ln in $mcpOut) {
        if ([string]$ln -match '^([a-z_]+):(\d+):(.*)$') { $mcpMap[$Matches[1]] = "$($Matches[2]):$($Matches[3])" }
    }
    foreach ($mc in $mcpCases) {
        $script:cases++
        $actual = if ($mcpMap.ContainsKey($mc.id)) { $mcpMap[$mc.id] } else { 'missing' }
        if ($actual -eq $mc.expect) { Write-Host ("PASS  {0,-52} {1}" -f $mc.label, $actual) }
        else { Write-Host ("FAIL  {0,-52} expected: {1} | actual: {2}" -f $mc.label, $mc.expect, $actual); $script:failures++ }
    }
}
finally { Remove-PrefilterPath $mcpTmp }

# ------------------------------------------------------- the FileDO MCP program guard: matcher and pre-filter

$pgGroup = @($registered.hooks.PreToolUse | Where-Object { @($_.hooks | Where-Object { $_.command -like '*guard-filedo-mcp-program.ps1*' }).Count -gt 0 })
if ($pgGroup.Count -ne 1) { Cannot-Verify 'exactly one PreToolUse registration must invoke guard-filedo-mcp-program.ps1' }
$pgMatcher = [string]$pgGroup[0].matcher
$pgCmd = [string]@($pgGroup[0].hooks)[0].command
$pgStub = [regex]::Replace($pgCmd, 'pwsh\s+[^;]+guard-filedo-mcp-program\.ps1"?', 'echo STARTED')
if ($pgStub -eq $pgCmd) { Cannot-Verify 'could not stub pwsh in the guard-filedo-mcp-program registration' }
Write-Host '--- guard-filedo-mcp-program matcher & pre-filter ---'
foreach ($m in @(@('run_program', $true), @('run_chain', $true), @('task', $true), @('run_script', $false), @('list', $false), @('session', $false))) {
    $script:cases++
    if (("mcp__filedo__$($m[0])" -match "^(?:$pgMatcher)$") -eq $m[1]) { Write-Host ("PASS  {0,-52} {1}" -f "program matcher: $($m[0])", $m[1]) }
    else { Write-Host ("FAIL  {0,-52} expected: {1}" -f "program matcher: $($m[0])", $m[1]); $script:failures++ }
}
$pgCases = @(
    @{ id = 'program';  label = 'mcp run_program reaches';    expect = '0:STARTED'; json = (@{ tool_name = 'mcp__filedo__run_program'; tool_input = @{ program = 'git' } } | ConvertTo-Json -Compress) }
    @{ id = 'chain';    label = 'mcp run_chain reaches';      expect = '0:STARTED'; json = (@{ tool_name = 'mcp__filedo__run_chain'; tool_input = @{ steps = @() } } | ConvertTo-Json -Compress) }
    @{ id = 'register'; label = 'mcp task register reaches';  expect = '0:STARTED'; json = (@{ tool_name = 'mcp__filedo__task'; tool_input = @{ action = 'register'; args = @{ program = 'git' } } } | ConvertTo-Json -Compress) }
    @{ id = 'show';     label = 'mcp task show skipped';      expect = '0:';        json = (@{ tool_name = 'mcp__filedo__task'; tool_input = @{ action = 'show' } } | ConvertTo-Json -Compress) }
)
$pgLines = foreach ($pc in $pgCases) {
    $sq = $pc.json.Replace("'", "'\''")
    "out=`$(printf '%s' '$sq' | { $pgStub; }); rc=`$?; echo `"$($pc.id):`$rc:`$out`""
}
$pgTmp = [System.IO.Path]::GetTempFileName() + '.sh'
try {
    Write-PrefilterUtf8 $pgTmp (($pgLines -join "`n") + "`n")
    $pgMap = @{}
    foreach ($ln in @(& $bash $pgTmp 2>&1)) {
        if ([string]$ln -match '^([a-z_]+):(\d+):(.*)$') { $pgMap[$Matches[1]] = "$($Matches[2]):$($Matches[3])" }
    }
    foreach ($pc in $pgCases) {
        $script:cases++
        $actual = if ($pgMap.ContainsKey($pc.id)) { $pgMap[$pc.id] } else { 'missing' }
        if ($actual -eq $pc.expect) { Write-Host ("PASS  {0,-52} {1}" -f $pc.label, $actual) }
        else { Write-Host ("FAIL  {0,-52} expected: {1} | actual: {2}" -f $pc.label, $pc.expect, $actual); $script:failures++ }
    }
}
finally { Remove-PrefilterPath $pgTmp }

# ------------------------------------------------------- AGENT-MESSAGES pre-filter (PreToolUse all-tools & Stop)

$amPreGroup = @($registered.hooks.PreToolUse | Where-Object {
    @($_.hooks | Where-Object { $_.command -like '*prefilter-agent-messages.sh*pretool*' }).Count -gt 0
})
$amStopGroup = @($registered.hooks.Stop | Where-Object {
    @($_.hooks | Where-Object { $_.command -like '*prefilter-agent-messages.sh*stop*' }).Count -gt 0
})
$cases++
if ($amPreGroup.Count -ge 1 -and (-not $amPreGroup[0].PSObject.Properties['matcher'] -or [string]::IsNullOrWhiteSpace([string]$amPreGroup[0].matcher))) {
    Write-Host 'PASS  agent-messages registered on PreToolUse (all tools) match'
}
else {
    Write-Host 'FAIL  agent-messages PreToolUse match-all registration missing or has matcher'
    $failures++
}
$cases++
if ($amStopGroup.Count -ge 1) {
    Write-Host 'PASS  agent-messages registered on Stop                      match'
}
else {
    Write-Host 'FAIL  agent-messages Stop registration missing'
    $failures++
}

$amRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-am-pf-' + [guid]::NewGuid().ToString('N'))
try {
    $amRepo = Join-Path $amRoot 'repo'
    $amEmpty = Join-Path $amRoot 'empty-store'
    $amMissing = Join-Path $amRoot 'missing-store'
    $amUnconfState = Join-Path $amRoot 'unconf-state'
    $amConfState = Join-Path $amRoot 'conf-state'
    $amOtherProj = Join-Path $amRoot 'other-proj-store'
    $amOtherAgent = Join-Path $amRoot 'other-agent-store'
    $amOtherTicket = Join-Path $amRoot 'other-ticket-store'
    $amStopStore = Join-Path $amRoot 'stop-store'
    $amPauseStore = Join-Path $amRoot 'pause-store'
    $amInfoStore = Join-Path $amRoot 'info-store'
    $amAttnStore = Join-Path $amRoot 'attn-store'

    foreach ($d in @(
        $amRepo,
        (Join-Path $amEmpty 'messages'),
        $amUnconfState,
        $amConfState,
        (Join-Path $amOtherProj 'messages'),
        (Join-Path $amOtherAgent 'messages'),
        (Join-Path $amOtherTicket 'messages'),
        (Join-Path $amStopStore 'messages'),
        (Join-Path $amPauseStore 'messages'),
        (Join-Path $amInfoStore 'messages'),
        (Join-Path $amAttnStore 'messages')
    )) { [void][System.IO.Directory]::CreateDirectory($d) }

    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText((Join-Path $amRepo '.sza-profile.json'), '{"version":"1","projectName":"demo-proj","envPrefix":"SZA"}', $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $amUnconfState 'cli-settings.json'), '{"agents":{}}', $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $amConfState 'cli-settings.json'), (@{ agents = @{ messagesDir = $amAttnStore } } | ConvertTo-Json -Compress), $utf8NoBom)

    # The shape of a live settings file: the nested activityRegistry object stands before messagesDir (CANONR-1505).
    $amRegState = Join-Path $amRoot 'reg-state'
    $amRegStore = Join-Path $amRoot 'reg-store'
    $amRegFile = Join-Path $amRoot 'repos.json'
    foreach ($d in @($amRegState, (Join-Path $amRegStore 'messages'))) { [void][System.IO.Directory]::CreateDirectory($d) }
    [System.IO.File]::WriteAllText($amRegFile, ([ordered]@{ repos = @([ordered]@{ key = 'other'; path = 'Z:\none' }, [ordered]@{ key = 'reg-key'; path = $amRepo; rank = 1 }) } | ConvertTo-Json -Depth 4), $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $amRegState 'cli-settings.json'), ([ordered]@{ gateway = @{ enabled = $true }; agents = [ordered]@{ activityRegistry = [ordered]@{ path = $amRegFile; subDir = 'temp/AGENT-CHAT' }; messagesDir = $amRegStore; idEnv = @('SZA_AGENT_ID') } } | ConvertTo-Json -Depth 5), $utf8NoBom)

    $amStamp = '20261229T080000000Z'
    [System.IO.File]::WriteAllText((Join-Path $amRegStore 'messages' "${amStamp}_stop_project_reg-key_m8.json"), '{}', $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $amOtherProj 'messages' "${amStamp}_stop_project_other-proj_m1.json"), '{}', $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $amOtherAgent 'messages' "${amStamp}_stop_agent_agent-beta_m2.json"), '{}', $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $amOtherTicket 'messages' "${amStamp}_stop_ticket_DEMO-9999_m3.json"), '{}', $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $amStopStore 'messages' "${amStamp}_stop_project_demo-proj_m4.json"), '{}', $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $amPauseStore 'messages' "${amStamp}_pause_agent_agent-alpha_m5.json"), '{}', $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $amInfoStore 'messages' "${amStamp}_info_ticket_DEMO-0001_m6.json"), '{}', $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $amAttnStore 'messages' "${amStamp}_attention_project_demo-proj_m7.json"), '{}', $utf8NoBom)

    $amSh = (Join-Path $hooksDir 'prefilter-agent-messages.sh').Replace('\', '/')
    $amRootBash = $amRoot.Replace('\', '/')
    $amPayload = (@{ tool_name = 'Edit'; cwd = $amRepo; tool_input = @{ file_path = (Join-Path $amRepo 'a.txt') } } | ConvertTo-Json -Compress)
    $amPayloadSq = $amPayload.Replace("'", "'\''")

    $amLines = @(
        "cd '$amRootBash'"
        "PAYLOAD='$amPayloadSq'"
        'stub_ok() { echo "STARTED $1"; return 0; }'
        'stub_deny() { echo "DENIED $1"; return 2; }'
        'stub_err() { return 1; }'
        "run_am() {"
        "  local id=`"`$1`" mode=`"`$2`" stub=`"`$3`" dir=`"`$4`" st=`"`$5`" extra=`"`$6`""
        "  local out rc"
        "  out=`$( ("
        "    unset SZA_AGENT_MESSAGES_DIR FILEDO_STATE_DIR LOCALAPPDATA SZA_HOOKS_OFF SZA_NO_AGENT_MESSAGES_HOOK SZA_AGENT_ID SZA_PROJECT_KEY SZA_PROJECT_NAME SZA_PASS_TICKET SZA_TICKET_ID CLAUDE_CODE_SESSION_ID SZA_PROJECT_ROOT CLAUDE_PROJECT_DIR"
        "    export SZA_AGENT_MESSAGES_PWSH=`"`$stub`""
        "    export SZA_AGENT_ID='agent-alpha'"
        "    export SZA_PASS_TICKET='DEMO-0001'"
        "    if [ -n `"`$dir`" ]; then export SZA_AGENT_MESSAGES_DIR=`"`$dir`"; fi"
        "    if [ -n `"`$st`" ]; then export FILEDO_STATE_DIR=`"`$st`"; fi"
        "    if [ -n `"`$extra`" ]; then eval `"`$extra`"; fi"
        "    source '$amSh' `"`$mode`" <<< `"`$PAYLOAD`""
        "  ) 2>&1 )"
        "  rc=`$?"
        "  echo `"`${id}:`${rc}:`${out}`""
        "}"
        "run_am unconf      pretool stub_ok   ''                                '$($amUnconfState.Replace('\', '/'))' ''"
        "run_am missing     pretool stub_ok   '$($amMissing.Replace('\', '/'))' '' ''"
        "run_am empty       pretool stub_ok   '$($amEmpty.Replace('\', '/'))'   '' ''"
        "run_am other_proj  pretool stub_ok   '$($amOtherProj.Replace('\', '/'))' '' ''"
        "run_am other_agent pretool stub_ok   '$($amOtherAgent.Replace('\', '/'))' '' ''"
        "run_am other_tick  pretool stub_ok   '$($amOtherTicket.Replace('\', '/'))' '' ''"
        "run_am hooks_off   pretool stub_ok   '$($amStopStore.Replace('\', '/'))' '' 'export SZA_HOOKS_OFF=1'"
        "run_am no_am_hook  pretool stub_ok   '$($amStopStore.Replace('\', '/'))' '' 'export SZA_NO_AGENT_MESSAGES_HOOK=1'"
        "run_am stop_empty  stop    stub_ok   '$($amEmpty.Replace('\', '/'))'   '' ''"
        "run_am hit_stop    pretool stub_ok   '$($amStopStore.Replace('\', '/'))' '' ''"
        "run_am hit_pause   pretool stub_ok   '$($amPauseStore.Replace('\', '/'))' '' ''"
        "run_am hit_info    pretool stub_ok   '$($amInfoStore.Replace('\', '/'))' '' ''"
        "run_am hit_attn    pretool stub_ok   ''                                '$($amConfState.Replace('\', '/'))' ''"
        "run_am hit_reg     pretool stub_ok   ''                                '$($amRegState.Replace('\', '/'))' ''"
        "run_am reg_other   pretool stub_ok   ''                                '$($amRegState.Replace('\', '/'))' 'export SZA_PROJECT_KEY=other'"
        "run_am hit_stop_ev stop    stub_ok   '$($amInfoStore.Replace('\', '/'))' '' ''"
        "run_am deny_prop   pretool stub_deny '$($amStopStore.Replace('\', '/'))' '' ''"
        "run_am err_open    pretool stub_err  '$($amStopStore.Replace('\', '/'))' '' ''"
        "run_am stop_open   stop    stub_deny '$($amInfoStore.Replace('\', '/'))' '' ''"
        "out=`$( (unset SZA_AGENT_MESSAGES_DIR FILEDO_STATE_DIR LOCALAPPDATA SZA_HOOKS_OFF SZA_NO_AGENT_MESSAGES_HOOK SZA_PROJECT_KEY SZA_PROJECT_NAME SZA_PASS_TICKET SZA_TICKET_ID CLAUDE_CODE_SESSION_ID SZA_PROJECT_ROOT CLAUDE_PROJECT_DIR; export SZA_AGENT_MESSAGES_PWSH='echo STARTED' SZA_AGENT_ID='agent-alpha' SZA_AGENT_MESSAGES_DIR='$($amStopStore.Replace('\', '/'))'; printf '%s' `"`$PAYLOAD`" | bash '$amSh' pretool) 2>&1 ); rc=`$?; echo `"standalone:`${rc}:`${out}`""
    )
    $amExpect = @(
        @{ id = 'unconf';      label = 'am: unconfigured store skips';              expect = '0:' }
        @{ id = 'missing';     label = 'am: missing store skips';                   expect = '0:' }
        @{ id = 'empty';       label = 'am: empty store skips';                     expect = '0:' }
        @{ id = 'other_proj';  label = 'am: non-matching project skips';            expect = '0:' }
        @{ id = 'other_agent'; label = 'am: non-matching agent skips';              expect = '0:' }
        @{ id = 'other_tick';  label = 'am: non-matching ticket skips';             expect = '0:' }
        @{ id = 'hooks_off';   label = 'am: SZA_HOOKS_OFF=1 skips';                 expect = '0:' }
        @{ id = 'no_am_hook';  label = 'am: SZA_NO_AGENT_MESSAGES_HOOK=1 skips';    expect = '0:' }
        @{ id = 'stop_empty';  label = 'am: stop mode empty store skips';           expect = '0:' }
        @{ id = 'hit_stop';    label = 'am: matching stop reaches pretool';         expect = '0:STARTED pretool' }
        @{ id = 'hit_pause';   label = 'am: matching pause reaches pretool';        expect = '0:STARTED pretool' }
        @{ id = 'hit_info';    label = 'am: matching info reaches pretool';         expect = '0:STARTED pretool' }
        @{ id = 'hit_attn';    label = 'am: attention via cli-settings reaches';    expect = '0:STARTED pretool' }
        @{ id = 'hit_reg';     label = 'am: nested registry settings, registry key'; expect = '0:STARTED pretool' }
        @{ id = 'reg_other';   label = 'am: env project key wins over registry';    expect = '0:' }
        @{ id = 'hit_stop_ev'; label = 'am: matching info reaches stop mode';       expect = '0:STARTED stop' }
        @{ id = 'deny_prop';   label = 'am: pretool propagates exit 2 refusal';     expect = '2:DENIED pretool' }
        @{ id = 'err_open';    label = 'am: pretool fails open on exit 1';          expect = '0:' }
        @{ id = 'stop_open';   label = 'am: stop mode fails open on stub exit 2';   expect = '0:DENIED stop' }
        @{ id = 'standalone';  label = 'am: standalone bash invocation reaches';    expect = '0:STARTED pretool' }
    )
    Write-Host '--- prefilter-agent-messages.sh (PreToolUse all-tools & Stop) ---'
    $amTmp = Join-Path $amRoot 'run.sh'
    [System.IO.File]::WriteAllText($amTmp, (($amLines -join "`n") + "`n"), $utf8NoBom)
    $amOut = @(& $bash $amTmp 2>&1)
    $amMap = @{}
    foreach ($ln in $amOut) {
        if ([string]$ln -match '^([a-z_]+):(\d+):(.*)$') { $amMap[$Matches[1]] = "$($Matches[2]):$($Matches[3])" }
    }
    foreach ($e in $amExpect) {
        $script:cases++
        $actual = if ($amMap.ContainsKey($e.id)) { $amMap[$e.id] } else { 'missing' }
        if ($actual -eq $e.expect) { Write-Host ("PASS  {0,-52} {1}" -f $e.label, $actual) }
        else { Write-Host ("FAIL  {0,-52} expected: {1} | actual: {2}" -f $e.label, $e.expect, $actual); $script:failures++ }
    }
}
finally {
    if ([System.IO.Directory]::Exists($amRoot)) { [System.IO.Directory]::Delete($amRoot, $true) }
}

# ------------------------------------------------------------------ guard-lock-release: nested case
$lockReleaseCmd = Get-RegisteredCommand 'guard-lock-release.ps1'
if (-not $lockReleaseCmd) { Cannot-Verify 'no PreToolUse registration invokes guard-lock-release.ps1' }
$lockReleaseInner = [regex]::Match($lockReleaseCmd, 'case\s+"\$input"\s+in\s+\*''"agent_id"''\*\)\s*case\s+"\$input"\s+in\s+(?<pat>[^)]+)\)')
if (-not $lockReleaseInner.Success) { Cannot-Verify 'could not recover guard-lock-release inner case pattern from hooks.json' }
$lockReleasePat = $lockReleaseInner.Groups['pat'].Value.Trim()
$lockReleaseScript = $lockReleaseCmd -replace 'pwsh\s+-NoProfile\s+-File\s+"[^"]*guard-lock-release\.ps1"', 'echo MATCH'
$lrRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-lr-pf-' + [guid]::NewGuid().ToString('N'))
try {
    Ensure-PrefilterDir $lrRoot
    $lrPayloads = @(
        @{ id = 'code_sub';    label = 'lock-release: subagent exit-code-lock matches';    expect = 'match';   json = (@{ agent_id = 'a1'; tool_name = 'PowerShell'; tool_input = @{ command = 'pwsh -File tools/harness/locks/exit-code-lock.ps1' } } | ConvertTo-Json -Compress) }
        @{ id = 'ticket_sub';  label = 'lock-release: subagent ticket-lease matches';      expect = 'match';   json = (@{ agent_id = 'a1'; tool_name = 'PowerShell'; tool_input = @{ command = 'pwsh -File tools/harness/locks/ticket-lease.ps1 -Verb Claim -Id CANONR-0001' } } | ConvertTo-Json -Compress) }
        @{ id = 'preamb_sub';  label = 'lock-release: subagent spec-preamble matches';     expect = 'match';   json = (@{ agent_id = 'a1'; tool_name = 'PowerShell'; tool_input = @{ command = 'pwsh -File tools/harness/spec_catalog/spec-preamble.ps1 -Id CANONR-0001' } } | ConvertTo-Json -Compress) }
        @{ id = 'device_sub';  label = 'lock-release: subagent device-lease matches';      expect = 'match';   json = (@{ agent_id = 'a1'; tool_name = 'PowerShell'; tool_input = @{ command = 'pwsh -File tools/harness/devices/device-lease.ps1 -Verb Claim -Id avd:Pixel_9' } } | ConvertTo-Json -Compress) }
        @{ id = 'android_sub'; label = 'lock-release: subagent android-device matches';    expect = 'match';   json = (@{ agent_id = 'a1'; tool_name = 'PowerShell'; tool_input = @{ command = 'pwsh -File tools/harness/devices/android-device.ps1 shell -Cmd id' } } | ConvertTo-Json -Compress) }
        @{ id = 'main_ticket'; label = 'lock-release: main session ticket-lease skips';    expect = 'nomatch'; json = (@{ tool_name = 'PowerShell'; tool_input = @{ command = 'pwsh -File tools/harness/locks/ticket-lease.ps1 -Verb Claim -Id CANONR-0001' } } | ConvertTo-Json -Compress) }
        @{ id = 'unrel_sub';   label = 'lock-release: subagent unrelated command skips';   expect = 'nomatch'; json = (@{ agent_id = 'a1'; tool_name = 'PowerShell'; tool_input = @{ command = 'pwsh -File tools/check-rules.ps1' } } | ConvertTo-Json -Compress) }
    )
    $lrLines = [System.Collections.Generic.List[string]]::new()
    $lrLines.Add('set -f')
    foreach ($p in $lrPayloads) {
        $sq = $p.json.Replace("'", "'\''")
        $lrLines.Add("out=`$(printf '%s' '$sq' | { $lockReleaseScript ; }); if [ `"`$out`" = MATCH ]; then echo '$($p.id):match'; else echo '$($p.id):nomatch'; fi")
    }
    Write-Host '--- guard-lock-release.ps1 (PreToolUse Bash|PowerShell) ---'
    $lrTmp = Join-Path $lrRoot 'run.sh'
    Write-PrefilterUtf8 $lrTmp (($lrLines -join "`n") + "`n")
    $lrOut = @(& $bash $lrTmp 2>&1)
    $lrMap = @{}
    foreach ($ln in $lrOut) {
        if ([string]$ln -match '^([a-z_]+):(match|nomatch)$') { $lrMap[$Matches[1]] = $Matches[2] }
    }
    foreach ($p in $lrPayloads) {
        $script:cases++
        $actual = if ($lrMap.ContainsKey($p.id)) { $lrMap[$p.id] } else { 'missing' }
        if ($actual -eq $p.expect) { Write-Host ("PASS  {0,-52} {1}" -f $p.label, $actual) }
        else { Write-Host ("FAIL  {0,-52} expected: {1} | actual: {2}" -f $p.label, $p.expect, $actual); $script:failures++ }
    }
}
finally {
    Remove-PrefilterPath $lrRoot
}

Invoke-PendingCases
Write-Host ''
if ($failures -gt 0) {
    Write-Error "smoke-prefilters: $failures case(s) failed" -ErrorAction Continue
    exit 1
}
Write-Host "smoke-prefilters: OK ($cases cases)"
exit 0
