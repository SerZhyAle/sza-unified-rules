<#
guard-rules-budget.ps1 - Claude Code PreToolUse hook (matcher: Edit|Write and FileDO write_text|replace_text), shipped
by the sza plugin.

Stops an always-loaded file from growing without a limit, at the moment it grows.

Canon home: AI_USAGE.md section 5, "The always-loaded set has a budget", and section 4 for the memory index.
Measured on the portfolio, 2026-11-25: one repository's rules file had reached 304,000 characters - about
80,000 tokens on every request of every session - because each ticket appended its notes to the one file that
always loads, and nothing looked at it at the time of the write. The compliance gate (SZA-RULES07) judges the
same budget for every agent, but only when somebody runs it.

What it judges, from the size each file of the call would have AFTER it:
  CLAUDE.md, AGENTS.md or GEMINI.md at the root of a canon-adopting repository (.sza-canon.json beside it)
      above 40,000 characters and growing   -> refused
      above 20,000 characters and growing   -> allowed, with a notice
  a Claude auto-memory index (MEMORY.md under .claude) or a repo memory index (memory/MEMORY.md beside .sza-canon.json)
      above 8,000 characters and growing    -> allowed, with a notice (a memory write is never refused)
An edit that does not make the file longer is always allowed, so a file over the limit can be shrunk.

It refuses instead of rewriting because only the author knows which area the text belongs to.
Escape hatch: SZA_HOOKS_OFF=1. Fails open on any parse, path or IO error. Characters, not bytes.

Contract:
  exit 0, no output            = allow
  exit 0, JSON additionalContext = allow with a notice (no permission decision is made)
  exit 2, reason on stderr     = refuse

Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract): 0 and 2 as above.
#>

$CoreWarn = 20000
$CoreLimit = 40000
$IndexWarn = 8000
$script:isAgy = $false

function Allow {
    if ($script:isAgy) { [Console]::Out.WriteLine('{"decision":"allow"}') }
    exit 0
}

if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE')) { Allow }

$fdCli = Join-Path (Split-Path $PSScriptRoot -Parent) 'tools/harness/lib/filedo-cli.ps1'
$script:HasFileDoCli = [IO.File]::Exists($fdCli) # native-guard: probes for the library before it is loaded
if ($script:HasFileDoCli) { . $fdCli }
else {
    function Test-SzaFileDoPaths([string[]]$Path) { foreach ($p in $Path) { Test-Path -LiteralPath $p } } # native-guard: library absent
    function Test-SzaFileDoPath([string]$Path, [string]$PathType = 'Any') { Test-Path -LiteralPath $Path -PathType $PathType } # native-guard: library absent
}

function Get-LengthWithBreaks([string]$Text, [string]$LineEndings, [string]$Current) {
    # Characters of a text once FileDO's line-endings option (crlf, lf; auto: the file's main one) is applied.
    $plain = $Text.Replace("`r`n", "`n")
    $newlines = $plain.Length - $plain.Replace("`n", '').Length
    if ($LineEndings -ceq 'auto') {
        $breaks = $Current.Length - $Current.Replace("`n", '').Length
        if (-not $breaks) { return $Text.Length }
        $LineEndings = if (2 * ($Current.Length - $Current.Replace("`r`n", "`n").Length) -gt $breaks) { 'crlf' } else { 'lf' }
    }
    if ($LineEndings -ceq 'crlf') { return $plain.Length + $newlines }
    if ($LineEndings -ceq 'lf') { return $plain.Length }
    return $Text.Length
}

function Get-ReplacedLength([string]$Text, $Call) {
    # replace_text applies the pairs in order; a \n matches any line ending and is written as the file has it.
    $plain = $Text.Replace("`r`n", "`n")
    $out = $plain
    foreach ($pair in @($Call.pairs)) {
        $old = ([string]$pair.old).Replace("`r`n", "`n")
        $new = ([string]$pair.new).Replace("`r`n", "`n")
        if (-not $old) { continue }
        $out = if ($Call.regex -eq $true) { [regex]::Replace($out, $old, $new, 'Multiline', [TimeSpan]::FromSeconds(2)) }
        else { $out.Replace($old, $new) }
    }
    if ($Call.'line-endings') { return Get-LengthWithBreaks $out $Call.'line-endings' $Text }
    $newlines = $out.Length - $out.Replace("`n", '').Length
    $had = $plain.Length - $plain.Replace("`n", '').Length
    $crlf = 2 * ($Text.Length - $plain.Length) -gt $had
    return $Text.Length + $out.Length - $plain.Length + $(if ($crlf) { $newlines - $had } else { 0 })
}

try {
    . (Join-Path $PSScriptRoot 'lib/payload-targets.ps1')
    $payload = Read-SzaHookPayload | ConvertFrom-Json
    $script:isAgy = ($null -ne $payload) -and ($null -ne $payload.PSObject.Properties['toolCall'])
    if ($script:isAgy) {
        $rawTool = [string]$payload.toolCall.name
        $tool = if ($rawTool -ceq 'write_file') { 'Write' } elseif ($rawTool -ceq 'edit_file') { 'Edit' } else { $rawTool }
        $in = $payload.toolCall.args
        $path = if ($null -ne $in -and $null -ne $in.PSObject.Properties['Path']) { [string]$in.Path } else { '' }
    } else {
        $tool = [string]$payload.tool_name
        $in = $payload.tool_input
        $path = [string]$in.file_path
    }
    if ($tool -notin (@('Edit', 'Write') + $SzaFileDoTextTools)) { Allow }
    $targets = if ($script:isAgy) { @{ path = $path; item = $in } }
    else {
        $cwd = if ($payload.cwd) { [string]$payload.cwd } elseif ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR } else { (Get-Location).Path }
        Get-SzaPayloadTargets -Tool $tool -ToolInput $in -BaseDir $cwd
    }

    $notes = @()
    foreach ($target in @($targets)) {
        $path = [string]$target.path
        $item = $target.item
        if (-not $path) { continue }
        $leaf = [IO.Path]::GetFileName($path)
        $dir = [IO.Path]::GetDirectoryName($path)
        $parentDir = if ($dir) { [IO.Path]::GetDirectoryName($dir) } else { $null }
        $isClaudeIndex = $leaf -eq 'MEMORY.md' -and $path -match '[\\/]\.claude[\\/].*memory[\\/]'
        $isRepoIndex = $leaf -eq 'MEMORY.md' -and
            $dir -and ([IO.Path]::GetFileName($dir) -eq 'memory') -and $parentDir
        $isCore = $leaf -in @('CLAUDE.md', 'AGENTS.md', 'GEMINI.md') -and $dir
        if (-not ($isClaudeIndex -or $isRepoIndex -or $isCore)) { continue }

        # The edited file and, outside the Claude memory folder, the stamp that puts it under the budget.
        $asked = @($path)
        if ($isRepoIndex) { $asked += Join-Path $parentDir '.sza-canon.json' }
        elseif ($isCore) { $asked += Join-Path $dir '.sza-canon.json' }
        $there = @(Test-SzaFileDoPaths -Path $asked)
        $isRepoIndex = $isRepoIndex -and $there[1]
        $isCore = $isCore -and $there[1]
        $isIndex = $isClaudeIndex -or $isRepoIndex
        if (-not ($isIndex -or $isCore)) { continue }

        $current = if ($there[0]) {
            if ($script:HasFileDoCli) {
                $WarningPreference = 'SilentlyContinue'
                Get-SzaFileDoText -Path $path -PreserveEol
            } else { [IO.File]::ReadAllText($path) }
        } else { '' }
        $before = $current.Length
        if ($tool -eq 'Write') {
            if ($script:isAgy) {
                $cLen = ([string]$in.Content).Length
                $after = if ($null -ne $in.PSObject.Properties['Append'] -and $in.Append) { $before + $cLen } else { $cLen }
            } else {
                $after = ([string]$in.content).Length
            }
        }
        elseif ($tool -eq 'Edit') {
            $old = if ($script:isAgy) { [string]$in.Target } else { [string]$in.old_string }
            $new = if ($script:isAgy) { [string]$in.Replacement } else { [string]$in.new_string }
            $replaceAll = if ($script:isAgy) { $true } else { [bool]$in.replace_all }
            $delta = $new.Length - $old.Length
            $count = 1
            if ($replaceAll -and $old) { $count = [regex]::Matches($current, [regex]::Escape($old)).Count }
            $after = $before + $delta * $count
        }
        elseif ($tool -ceq 'mcp__filedo__write_text') {
            if ($item.kind -ceq 'dir') { continue }
            $text = if ($item.base64) { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($item.base64)).TrimStart([char]0xFEFF) }
            else { [string]$item.text }
            $mode = if ($item.mode) { $item.mode } else { $in.mode }
            $after = Get-LengthWithBreaks $text $in.'line-endings' $current
            if ($mode -ceq 'append') { $after += $before }
        }
        else { $after = Get-ReplacedLength $current $in }
        if ($after -le $before) { continue }

        if ($isCore -and $after -gt $CoreLimit) {
            $msg = "REFUSED (sza rules budget): $leaf would grow to $after characters; the hard limit of an always-loaded rules file is $CoreLimit, because every request of every session pays for it. Put the detail into .claude/rules/<area>.md with a paths: list (or into a tracked document) and keep at most one line or one table row here. An edit that does not lengthen the file is allowed. AI_USAGE.md section 5."
            if ($script:isAgy) {
                [Console]::Out.WriteLine((@{ decision = 'deny'; reason = $msg } | ConvertTo-Json -Compress))
                exit 0
            }
            [Console]::Error.WriteLine($msg)
            exit 2
        }

        if ($isCore -and $after -gt $CoreWarn) {
            $notes += "sza rules budget: $leaf is now $after characters, over the $CoreWarn budget (refused above $CoreLimit). Move this detail to .claude/rules/<area>.md with a paths: list and keep one line here. AI_USAGE.md section 5."
        }
        elseif ($isIndex -and $after -gt $IndexWarn) {
            $notes += "sza memory budget: this MEMORY.md is now $after characters, over $IndexWarn, and loads in every session. Keep one short line per durable note; move ticket and campaign state into state/ with its line in state/INDEX.md. AI_USAGE.md section 4."
        }
    }
    $note = $notes -join ' '
    if ($note) {
        if ($script:isAgy) {
            @{ decision = 'allow'; reason = $note } | ConvertTo-Json -Compress -Depth 4
        } else {
            @{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; additionalContext = $note } } | ConvertTo-Json -Compress -Depth 4
        }
        exit 0
    }
    Allow
}
catch {
    Allow
}
exit 0
