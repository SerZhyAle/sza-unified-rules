<#
check-rules.ps1 - self-check gate for the canon's own text.

Validates the canon; check-compliance.ps1 validates a project against it.

Checks (core docs = rules/*.md; contrib/ and contrib/history/ get link-check only - a facts record and its dated history):
  1. Relative markdown links resolve to existing files.
  2. Numbered "## N." headings in each core doc are unique and gapless.
  3. Section references ("DOC.md §N", "DOC §N-M", bare "§N") point at existing headings.
  4. House text style: no em/en-dash, no "..." or ellipsis in prose (outside code spans/fences).
  5. Every skills/<name>/SKILL.md carries a frontmatter block its host can read: closed, YAML-safe, with a
     non-empty name and description, the description 220 characters at most.
  6. The canon-controlled SessionStart stdout fits its UTF-8 byte budget.
  7. Every core doc and every skills/<name>/SKILL.md fits its line in tools/rules-size-budget.json, every one has
     a line and every line a file, and each line carries a date and a reason. A core doc is named by its file name,
     a skill by its repository path. A tree without that file is not judged, and the verdict says so.
  8. .muse-plugin/plugin.json lists exactly the skills on disk, names only hook scripts that exist, and carries the
     name and version of .claude-plugin/plugin.json. A tree without it is not judged, and the verdict says so.
 10. templates/agy-hooks.json PreToolUse matcher covers every tool name handled by hooks/agy-hook.cjs and every
     referenced hook script exists. A tree without them is not judged, and the verdict says so.

Exit codes: 0 = clean; 1 = violations found; 2 = internal error.
Usage: pwsh -File tools/check-rules.ps1
#>
[CmdletBinding()]
param(
    [switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot 'harness/_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

$ErrorActionPreference = 'Stop'

# Standalone copies (e.g. size-budget/skill-frontmatter tests) omit tools/harness/lib/filedo-cli.ps1 and fall back natively.
$fileDoLib = Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1'
# native-guard: runs before the library is loaded
$script:HasFileDo = (Test-Path -LiteralPath $fileDoLib -PathType Leaf)
if ($script:HasFileDo) { . $fileDoLib }
else {
    function Test-SzaFileDoPath {
        param([string]$Path, [string]$PathType = 'Any')
        Test-Path -LiteralPath $Path -PathType $PathType # native-guard: standalone copy without the library
    }
    function Test-SzaFileDoPaths {
        param([AllowEmptyCollection()][object[]]$Path, [string]$PathType = 'Any')
        foreach ($p in $Path) { Test-SzaFileDoPath -Path $p -PathType $PathType }
    }
}

function Read-RuleText([string]$Path) {
    if ($script:HasFileDo) { return (Get-SzaFileDoText -Path $Path -PreserveEol) }
    return [System.IO.File]::ReadAllText($Path)
}
function Read-RuleLines([string]$Path) {
    if ($script:HasFileDo) { return @(Get-SzaFileDoTextLines -Path $Path) }
    return @(Get-Content -LiteralPath $Path)
}
function Get-RuleFiles([string]$Path, [string]$Filter = '*.md') {
    if ($script:HasFileDo) { return @(Get-SzaFileDoChildFiles -Path $Path -Filter $Filter) }
    return @(Get-ChildItem -LiteralPath $Path -Filter $Filter -File -ErrorAction SilentlyContinue)
}
function Get-RulePatternFiles([string]$Pattern) {
    if ($script:HasFileDo) { return @(Get-SzaFileDoPatternFiles -Pattern $Pattern) }
    return @(Get-ChildItem -Path $Pattern -File -ErrorAction SilentlyContinue)
}
function New-RuleDirectory([string]$Path) {
    if ($script:HasFileDo) { New-SzaFileDoDirectory -Path $Path -Permanent; return }
    New-Item -ItemType Directory -Path $Path | Out-Null
}
function Write-RuleText([string]$Path, [string]$Content) {
    if ($script:HasFileDo) { Set-SzaFileDoText -Path $Path -Content $Content -Replace; return }
    [IO.File]::WriteAllText($Path, $Content)
}
function Remove-RuleDirectory([string]$Path) {
    if ($script:HasFileDo) { Remove-SzaFileDoItem -Path $Path -Permanent -NoUndo -IgnoreErrors; return }
    Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
}

# One skill's frontmatter, judged as the host's YAML reader would judge it: a block that does not parse loads as
# empty metadata and the skill is not listed, and a host may drop oversized metadata. PowerShell ships no
# YAML reader, so only a stated subset is read - 'key: value' on one line (plain, 'single' or "double" quoted) and
# a block value ('>' or '|') - and every other form is reported, valid YAML included. A new form is taught here
# before it ships. Emits one '<line>: <reason>' string per problem and nothing for a good file.
function Test-SkillFrontmatter {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $maxDescription = 220

    $lines = @($Text -split "\r?\n")
    if ($lines[0] -notmatch '^--- *$') { return "1: no frontmatter - the first line is not '---'" }
    $end = 0
    for ($i = 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^--- *$') { $end = $i; break }
    }
    if (-not $end) { return "1: the frontmatter is not closed - there is no second '---' line" }
    for ($i = 1; $i -lt $end; $i++) {
        # U+0085, U+2028 and U+2029 are line breaks to a YAML 1.1 reader, a byte order mark belongs to the file start
        if ($lines[$i] -cmatch '[^\t\x20-\x7E -‧‪-﻾＀-�]') { "$($i + 1): a control character or a Unicode line break" }
    }

    $values = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)
    $lineOf = @{}
    $i = 1
    while ($i -lt $end) {
        $line = $lines[$i]
        $no = $i + 1
        $i++
        if ($line -match '^ *(#.*)?$') { continue }
        $pair = [regex]::Match($line, '^([A-Za-z0-9_][A-Za-z0-9_.-]*):(?: +(.*))?$')
        if (-not $pair.Success) {
            "$($no): not a 'key: value' line (a space follows the colon; continuation and nested lines are not read)"
            continue
        }
        $key = $pair.Groups[1].Value
        $raw = $pair.Groups[2].Value.TrimEnd(' ')
        $value = $raw
        if ($values.ContainsKey($key)) { "$($no): the key '$key' is repeated" }

        if ($raw -cmatch '^[>|][+-]?$') {
            $block = [System.Collections.Generic.List[string]]::new()
            $indent = 0
            while ($i -lt $end) {
                $next = $lines[$i]
                $lead = $next.Length - $next.TrimStart(' ').Length
                if ($lead -eq $next.Length) {
                    $block.Add($(if ($indent -and $lead -gt $indent) { $next.Substring($indent) } else { '' }))
                    $i++
                    continue
                }
                if ($lead -eq 0 -or $lead -lt $indent) { break }
                if (-not $indent) { $indent = $lead }
                $block.Add($next.Substring($indent))
                $i++
            }
            $value = $block -join "`n"
            if ($raw.StartsWith('>')) {
                $value = [regex]::Replace($value, '(?m)^([^ \t\n][^\n]*)\n(\n*)(?=[^ \t\n])', {
                    param($match)
                    $gap = $match.Groups[2].Value
                    $match.Groups[1].Value + $(if ($gap) { $gap } else { ' ' })
                })
            }
            if ($raw.EndsWith('+')) {
                if ($block.Count) { $value += "`n" }
            }
            else {
                $value = $value.TrimEnd("`n")
                if ($value -and -not $raw.EndsWith('-')) { $value += "`n" }
            }
        }
        elseif ($raw.StartsWith("'")) {
            $quoted = [regex]::Match($raw, "^'((?:[^']|'')*)'(?: +#.*)?$")
            if ($quoted.Success) { $value = $quoted.Groups[1].Value.Replace("''", "'") }
            else { "$($no): $key - the single-quoted value is not one closed string (write an apostrophe inside it twice)" }
        }
        elseif ($raw.StartsWith('"')) {
            $escape = '\\(?:[0abtnvfre "/\\N_LP\t]|x[0-9A-Fa-f]{2}|u[0-9A-Fa-f]{4}|U[0-9A-Fa-f]{8})'
            $quoted = [regex]::Match($raw, ('^"((?:[^"\\]|' + $escape + ')*)"(?: +#.*)?$'))
            # one character per escape: only emptiness and length are judged
            if ($quoted.Success) { $value = [regex]::Replace($quoted.Groups[1].Value, $escape, '_') }
            else { "$($no): $key - the double-quoted value is not one closed string with valid escapes" }
        }
        elseif (-not $raw) {
            if ($key -cnotin 'name', 'description') { "$($no): $key - no value on its line (nested forms are not read)" }
        }
        elseif ($raw -match '^(?:[\[\]{},#&*!|>%@`]|[-?:](?: |$)|(?:=|<<)$)') {
            "$($no): $key - a plain value starts with a character YAML reads as syntax; quote the value"
        }
        elseif ($raw.Contains("`t")) {
            "$($no): $key - a tab inside a plain value; use spaces"
        }
        elseif ($raw -match ':(?:[ \t]|$)') {
            "$($no): $key - a colon before a space or at the end of a plain value is read as a nested key; quote the value or use ' - '"
        }
        elseif ($raw -match '[ \t]#') {
            "$($no): $key - YAML reads ' #' in a plain value as a comment and drops the rest; quote the value"
        }
        $values[$key] = $value
        $lineOf[$key] = $no
    }

    foreach ($key in 'name', 'description') {
        if (-not $values.ContainsKey($key)) { "1: '$key' is missing" }
        elseif (-not $values[$key].Trim()) { "$($lineOf[$key]): '$key' is empty" }
    }
    if ($values.ContainsKey('description') -and $values['description'].Length -gt $maxDescription) {
        "$($lineOf['description']): the description is $($values['description'].Length) characters, the limit is $maxDescription (canon skill listing budget)"
    }
}

# The Muse Code manifest lists its skills and hook scripts by hand: Muse discovers nothing from the folders, so a
# skill missing from the list is silently absent from every Muse pass. Emits one string per problem.
function Test-MusePlugin {
    param([Parameter(Mandatory)][string]$RepoRoot)

    # Also invoked standalone via AST extraction (muse-plugin.tests.ps1), so guard FileDO helper lookup.
    $useFdText = Test-Path -LiteralPath 'function:Get-SzaFileDoText'
    $useFdGlob = Test-Path -LiteralPath 'function:Get-SzaFileDoPatternFiles'
    $musePath = Join-Path $RepoRoot '.muse-plugin/plugin.json'
    $claudePath = Join-Path $RepoRoot '.claude-plugin/plugin.json'
    $museRaw = if ($useFdText) { Get-SzaFileDoText -Path $musePath -PreserveEol } else { Get-Content -LiteralPath $musePath -Raw }
    $claudeRaw = if ($useFdText) { Get-SzaFileDoText -Path $claudePath -PreserveEol } else { Get-Content -LiteralPath $claudePath -Raw }
    $muse = $museRaw | ConvertFrom-Json
    $claude = $claudeRaw | ConvertFrom-Json
    if ($muse.version -cne $claude.version) { "version $($muse.version) differs from .claude-plugin/plugin.json $($claude.version)" }
    if ($muse.name -cne $claude.name) { "name '$($muse.name)' differs from .claude-plugin/plugin.json '$($claude.name)'" }

    $skillPattern = Join-Path $RepoRoot 'skills' '*' 'SKILL.md'
    $skillEntries = if ($useFdGlob) { @(Get-SzaFileDoPatternFiles -Pattern $skillPattern) } else { @(Get-ChildItem -Path $skillPattern -File -ErrorAction SilentlyContinue) }
    $onDisk = @($skillEntries | ForEach-Object { "skills/$($_.Directory.Name)/SKILL.md" })
    $listed = @($muse.capabilities.skills | ForEach-Object { "$($_.path)" })
    foreach ($path in $onDisk) { if ($listed -cnotcontains $path) { "the skill $path is not listed" } }
    foreach ($path in $listed) { if ($onDisk -cnotcontains $path) { "the listed skill $path does not exist" } }

    $named = @(foreach ($hook in @($muse.capabilities.hooks)) {
            foreach ($arg in @($hook.command)) {
                if ($arg -match '\.ps1$') { [pscustomobject]@{ id = $hook.id; arg = $arg } }
            }
        })
    $namedIsFile = @(Test-SzaFileDoPaths -Path @($named | ForEach-Object { Join-Path $RepoRoot $_.arg }) -PathType Leaf)
    for ($i = 0; $i -lt $named.Count; $i++) {
        if (-not $namedIsFile[$i]) { "hook '$($named[$i].id)' names the missing script $($named[$i].arg)" }
    }
}

# The Antigravity hooks template is kept in step with hooks/agy-hook.cjs so a new tool route cannot be silently
# skipped by the external ~/.gemini/config/plugins/sza/hooks.json matcher. Emits one string per problem.
function Test-AgyHooksTemplate {
    param([Parameter(Mandatory)][string]$RepoRoot)
    $lib = Join-Path $RepoRoot 'tools/lib/agy-hooks.ps1'
    if (-not (Get-Command Test-SzaAgyHooksConfig -CommandType Function -ErrorAction SilentlyContinue)) {
        if (-not (Test-SzaFileDoPath -Path $lib -PathType Leaf)) { return "missing helper $lib" }
        . $lib
    }
    return @(Test-SzaAgyHooksConfig `
        -HooksJsonPath (Join-Path $RepoRoot 'templates/agy-hooks.json') `
        -DispatcherPath (Join-Path $RepoRoot 'hooks/agy-hook.cjs') `
        -RepoRoot $RepoRoot)
}

# The type memory part, measured over this user's real memory with a stamp that matches every type at once: no
# project can match more.
function Get-TypeMemoryChars {
    param([string]$RepoRoot)

    $claudeHome = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path ([Environment]::GetFolderPath('UserProfile')) '.claude' }
    $memoryRoot = if ($env:SZA_MEMORY_ROOT) { $env:SZA_MEMORY_ROOT } else { Join-Path $claudeHome 'memory' }
    $typesDir = Join-Path $memoryRoot 'types'
    if (-not (Test-SzaFileDoPath -Path $typesDir -PathType Container)) { return 0 }

    $want = @{ overlay = @(); channels = @(); site = @(); role = @() }
    foreach ($spec in Get-RulePatternFiles (Join-Path $typesDir '*' 'type.json')) {
        try { $match = ((Read-RuleText $spec.FullName) | ConvertFrom-Json).match } catch { continue }
        foreach ($key in @($want.Keys)) { $want[$key] = @($want[$key]) + @($match.$key | Where-Object { $_ }) }
    }
    $probe = Join-Path ([IO.Path]::GetTempPath()) ('sza-check-rules-' + [guid]::NewGuid().ToString('N'))
    New-RuleDirectory $probe
    try {
        $stamp = @{ overlay = $want.overlay; channels = $want.channels; site = @{ kind = $want.site }; role = $want.role }
        Write-RuleText (Join-Path $probe '.sza-canon.json') ($stamp | ConvertTo-Json -Depth 4)
        return (Get-SessionStartSize -RepoRoot $RepoRoot -Part TypeMemory -ProjectDir $probe -MemoryRoot $memoryRoot).chars
    }
    finally { Remove-RuleDirectory $probe }
}

function Get-SessionStartSize {
    param([string]$RepoRoot, [string]$Part, [string]$ProjectDir, [string]$MemoryRoot)

    $hook = Join-Path $RepoRoot 'hooks/session-start.ps1'
    if (-not (Test-SzaFileDoPath -Path (Join-Path $ProjectDir '.sza-canon.json') -PathType Leaf)) {
        throw 'SessionStart budget requires the shipped adopter stamp template.'
    }
    $start = [System.Diagnostics.ProcessStartInfo]::new('pwsh')
    foreach ($argument in '-NoProfile', '-File', $hook, '-Part', $Part) { $start.ArgumentList.Add($argument) }
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.StandardInputEncoding = [System.Text.UTF8Encoding]::new($false)
    $start.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false, $true)

    $start.Environment['SZA_MEMORY_ROOT'] = $MemoryRoot
    $null = $start.Environment.Remove('MUSE_PLUGIN_ROOT')
    $inputJson = @{ cwd = $ProjectDir } | ConvertTo-Json -Compress
    $process = [System.Diagnostics.Process]::Start($start)
    try {
        $process.StandardInput.WriteLine($inputJson)
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw "SessionStart hook exited $($process.ExitCode)" }
        # No type folder matches: the type memory part prints nothing.
        if ($Part -eq 'TypeMemory' -and -not $stdout) { return [pscustomobject]@{ bytes = 0; chars = 0 } }
        $payload = ($stdout | ConvertFrom-Json).hookSpecificOutput
        if ($payload.hookEventName -ne 'SessionStart' -or -not $payload.additionalContext) {
            throw 'SessionStart hook returned no context for the shipped adopter template.'
        }
        return [pscustomobject]@{
            bytes = $start.StandardOutputEncoding.GetByteCount($stdout)
            chars = $payload.additionalContext.Length
        }
    }
    finally {
        $process.Dispose()
    }
}

try {
    $repoRoot = Split-Path $PSScriptRoot -Parent
    $root = Join-Path $repoRoot 'rules'
    $coreDocs = @(Get-RuleFiles $root '*.md')
    $contribDir = Join-Path $root 'contrib'
    $contribDocs = @()
    if (Test-SzaFileDoPath -Path $contribDir) {
        $contribDocs = @(Get-RuleFiles $contribDir '*.md')
    }
    # The frozen history of each record sits one folder down (rules/contrib/history/<project>.md) and is read
    # by no skill. It gets the same link check, so a moved rule doc cannot leave it with a dead link.
    $historyDir = Join-Path $contribDir 'history'
    $historyDocs = @()
    if (Test-SzaFileDoPath -Path $historyDir) {
        $historyDocs = @(Get-RuleFiles $historyDir '*.md')
    }
    $violations = New-Object System.Collections.Generic.List[string]

    # Heading map per core doc: the numbers of "## N." sections, in file order.
    $headings = @{}
    foreach ($doc in $coreDocs) {
        $nums = @()
        foreach ($line in (Read-RuleLines $doc.FullName)) {
            if ($line -match '^## (\d+)\.') { $nums += [int]$Matches[1] }
        }
        $headings[$doc.Name] = $nums
    }

    # Check 2: unique + gapless numbering.
    foreach ($doc in $coreDocs) {
        $nums = $headings[$doc.Name]
        if ($nums.Count -eq 0) { continue }
        foreach ($d in ($nums | Group-Object | Where-Object Count -gt 1)) {
            $violations.Add("$($doc.Name): duplicate section number $($d.Name)")
        }
        $min = ($nums | Measure-Object -Minimum).Minimum
        $max = ($nums | Measure-Object -Maximum).Maximum
        for ($i = $min; $i -le $max; $i++) {
            if ($nums -notcontains $i) { $violations.Add("$($doc.Name): numbering gap - no section $i") }
        }
    }

    # Check 1: relative markdown links resolve.
    foreach ($doc in (@($coreDocs) + $contribDocs + $historyDocs)) {
        $label = if ($doc.Directory.Name -eq 'history') { "history/$($doc.Name)" } else { $doc.Name }
        $lineNo = 0
        $links = [System.Collections.Generic.List[object]]::new()
        foreach ($line in (Read-RuleLines $doc.FullName)) {
            $lineNo++
            foreach ($m in [regex]::Matches($line, '\[[^\]]*\]\(([^)\s]+)\)')) {
                $target = $m.Groups[1].Value
                if ($target -match '^(https?|mailto):' -or $target.StartsWith('#')) { continue }
                $file = ($target -split '#')[0]
                $links.Add([pscustomobject]@{ line = $lineNo; target = $target; path = (Join-Path $doc.DirectoryName $file) })
            }
        }
        $linkExists = @(Test-SzaFileDoPaths -Path @($links | ForEach-Object { $_.path }))
        for ($k = 0; $k -lt $links.Count; $k++) {
            if (-not $linkExists[$k]) { $violations.Add("$($label):$($links[$k].line): broken link -> $($links[$k].target)") }
        }
    }

    # Check 3: § references. Lookback window may cross a line break (wrapped prose).
    foreach ($doc in $coreDocs) {
        $text = Read-RuleText $doc.FullName
        foreach ($m in [regex]::Matches($text, '§(\d+)(?:-(\d+))?')) {
            $from = [int]$m.Groups[1].Value
            $to = if ($m.Groups[2].Success) { [int]$m.Groups[2].Value } else { $from }
            $start = [Math]::Max(0, $m.Index - 120)
            $window = $text.Substring($start, $m.Index - $start)
            $targetDoc = $doc.Name
            $tokens = [regex]::Matches($window, '([A-Z][A-Z_]{3,})(?:\.md)?')
            for ($t = $tokens.Count - 1; $t -ge 0; $t--) {
                $cand = $tokens[$t].Groups[1].Value + '.md'
                if ($cand -ne 'README.md' -and $headings.ContainsKey($cand)) { $targetDoc = $cand; break }
            }
            $lineNo = ($text.Substring(0, $m.Index) -split "`n").Count
            for ($n = $from; $n -le $to; $n++) {
                if ($headings[$targetDoc] -notcontains $n) {
                    $violations.Add("$($doc.Name):$($lineNo): reference to $targetDoc §$n but no '## $n.' heading exists there")
                }
            }
        }
    }

    # Check 4: house text style in core-doc prose.
    foreach ($doc in $coreDocs) {
        $inFence = $false
        $lineNo = 0
        foreach ($line in (Read-RuleLines $doc.FullName)) {
            $lineNo++
            if ($line -match '^\s*```') { $inFence = -not $inFence; continue }
            if ($inFence) { continue }
            $prose = [regex]::Replace($line, '`[^`]*`', '')
            if ($prose -match '[–—―]') {
                $violations.Add("$($doc.Name):$($lineNo): em/en-dash in prose (house style: plain '-')")
            }
            if ($prose -match '\.{3,}' -or $prose -match '…') {
                $violations.Add("$($doc.Name):$($lineNo): '...' in prose (house style: '..')")
            }
        }
    }

    # Check 5: every shipped skill has frontmatter its host can read.
    $skillGlob = Join-Path (Split-Path $PSScriptRoot -Parent) 'skills' '*' 'SKILL.md'
    $skillDocs = @(Get-RulePatternFiles $skillGlob)
    foreach ($doc in $skillDocs) {
        $text = Read-RuleText $doc.FullName
        foreach ($problem in @(Test-SkillFrontmatter -Text $text)) {
            $violations.Add("skills/$($doc.Directory.Name)/SKILL.md:$problem")
        }
    }

    # Check 6: the measured 6,759-byte wire payload plus 10%, rounded up.
    $maxSessionStartBytes = 7435
    # The invariants part runs over the shipped adopter template, with no per-user memory in the budget.
    $invariantsSize = Get-SessionStartSize -RepoRoot $repoRoot -Part Invariants `
        -ProjectDir (Join-Path $repoRoot 'templates') -MemoryRoot (Join-Path $repoRoot 'hooks/session-start.ps1')
    $sessionStartBytes = $invariantsSize.bytes
    if ($sessionStartBytes -gt $maxSessionStartBytes) {
        $violations.Add("hooks/session-start.ps1: payload $sessionStartBytes UTF-8 bytes exceeds budget $maxSessionStartBytes")
    }

    # Check 9: the Claude CLI cuts one hook's text at 10,000 characters; each of the two outputs stays under 9,000.
    $maxHookChars = 9000
    $typeMemoryChars = Get-TypeMemoryChars -RepoRoot $repoRoot
    foreach ($pair in @(@('invariants', $invariantsSize.chars), @('type memory', $typeMemoryChars))) {
        if ($pair[1] -ge $maxHookChars) {
            $violations.Add("hooks/session-start.ps1: the $($pair[0]) output is $($pair[1]) characters, the limit is under $maxHookChars")
        }
    }

    # Check 7: the size budget of every core doc.
    $budgetName = 'tools/rules-size-budget.json'
    $budgetPath = Join-Path $PSScriptRoot 'rules-size-budget.json'
    $budgetNote = "no size budget ($budgetName is absent)"
    if (Test-SzaFileDoPath -Path $budgetPath -PathType Leaf) {
        . (Join-Path $PSScriptRoot 'lib/size-budget.ps1')
        $budgets = @(((Read-RuleText $budgetPath) | ConvertFrom-Json).budgets)
        foreach ($d in ($budgets | Group-Object file | Where-Object Count -gt 1)) {
            $violations.Add("$($budgetName): $($d.Name) has $($d.Count) budget lines")
        }
        foreach ($row in $budgets) {
            $base = if ("$($row.file)".StartsWith('skills/')) { $repoRoot } else { $root }
            $problems = Test-SzaSizeBudget -Path (Join-Path $base "$($row.file)") -Budget "$($row.bytes)" `
                -Date "$($row.date)" -Reason "$($row.reason)" -BudgetFile $budgetName
            foreach ($problem in @($problems)) { $violations.Add("$($row.file): $problem") }
        }
        foreach ($doc in $coreDocs) {
            if (@($budgets.file) -cnotcontains $doc.Name) { $violations.Add("$($doc.Name): no budget line in $budgetName") }
        }
        foreach ($doc in $skillDocs) {
            $rel = "skills/$($doc.Directory.Name)/SKILL.md"
            if (@($budgets.file) -cnotcontains $rel) { $violations.Add("$($rel): no budget line in $budgetName") }
        }
        $budgetNote = "$($budgets.Count) size budgets kept"
    }

    # Check 8: the Muse Code package lists what is on disk and carries the version of the Claude one.
    $museNote = 'no Muse manifest (.muse-plugin/plugin.json is absent)'
    if (Test-SzaFileDoPath -Path (Join-Path $repoRoot '.muse-plugin/plugin.json') -PathType Leaf) {
        foreach ($problem in @(Test-MusePlugin -RepoRoot $repoRoot)) { $violations.Add(".muse-plugin/plugin.json: $problem") }
        $museNote = 'Muse manifest in step'
    }

    # Check 10: the Antigravity hooks template covers every pretool tool name handled by hooks/agy-hook.cjs.
    $agyNote = 'no Antigravity hooks check (templates/agy-hooks.json, hooks/agy-hook.cjs, or tools/lib/agy-hooks.ps1 absent)'
    if ((Test-SzaFileDoPath -Path (Join-Path $repoRoot 'templates/agy-hooks.json') -PathType Leaf) -and
        (Test-SzaFileDoPath -Path (Join-Path $repoRoot 'hooks/agy-hook.cjs') -PathType Leaf) -and
        (Test-SzaFileDoPath -Path (Join-Path $repoRoot 'tools/lib/agy-hooks.ps1') -PathType Leaf)) {
        foreach ($problem in @(Test-AgyHooksTemplate -RepoRoot $repoRoot)) { $violations.Add("templates/agy-hooks.json: $problem") }
        $agyNote = 'Antigravity hooks template in step'
    }

    if ($violations.Count -gt 0) {
        $violations | ForEach-Object { Write-Host "FAIL $_" }
        Write-Error "check-rules: $($violations.Count) violation(s)" -ErrorAction Continue
        exit 1
    }
    Write-Host "check-rules: OK ($($coreDocs.Count) core docs, $($contribDocs.Count) contrib docs, $($historyDocs.Count) history docs, $($skillDocs.Count) skills; SessionStart $sessionStartBytes/$maxSessionStartBytes UTF-8 bytes; $($invariantsSize.chars) + $typeMemoryChars characters per hook; $budgetNote; $museNote; $agyNote)"
    exit 0
}
catch {
    Write-Error "check-rules: internal error: $_" -ErrorAction Continue
    exit 2
}
