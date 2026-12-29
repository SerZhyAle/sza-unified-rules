# The live view of a pass (S0016 R53): what the agent is doing right now, read from the session transcript the pass writes
# as it goes - the runner itself buffers an agent's output until the pass ends, so the transcript is the only live source.
#
# Dot-source this file after loop.ps1 and occupancy.ps1; it defines functions only, sets no preference and prints nothing.
#
#   Format-PqTranscriptRecord -Line <json>   zero or more display lines for one transcript record: the agent's words
#                                            (`> text`), a tool it called (`. Read path`), a tool error (`! text`). Cut to
#                                            one line each; anything else gives nothing.
#   Get-PqLiveTarget -Workers <list> -Target <repo:id> -Slot <n>
#                                            the live worker the owner means: by ticket, by slot, or the first one with a pass.
#   Get-PqLiveTranscript -Repo <registry record> -TicketId <id>
#                                            @{ ok; path; session; why } - the lease the runner took for the pass names the
#                                            session, and the session is the transcript's file name.
#   Read-PqTail -Path <file> -Offset <long> -Carry <string>
#                                            @{ lines; offset; carry } the complete records written after Offset.
#   New-PqPassFollower / Step-PqPassFollower
#                                            the same live view inside the worker window (see the block above them).

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoSessionOutput')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-session.ps1') }
$script:PqAgyBrainCache = @{}

function Format-PqTranscriptRecord([string]$Line) {
    $out = [Collections.Generic.List[string]]::new()
    $cut = { param($t, $n) $s = ([string]$t -replace '\s+', ' ').Trim(); if ($s.Length -gt $n) { $s.Substring(0, $n - 1) + '..' } else { $s } }
    try { $rec = ConvertFrom-Json -InputObject $Line -DateKind String } catch { return @() }
    $type = [string](Get-PqValue $rec 'type' '')
    $msg = Get-PqValue $rec 'message'
    if ($null -eq $msg) { return @() }
    $content = Get-PqValue $msg 'content'
    if ($content -is [string]) {
        if ($type -ceq 'assistant' -and $content.Trim()) { $out.Add('> ' + (& $cut $content 240)) }
        return @($out)
    }
    foreach ($block in @($content)) {
        $bt = [string](Get-PqValue $block 'type' '')
        if ($type -ceq 'assistant' -and $bt -ceq 'text') {
            $t = [string](Get-PqValue $block 'text' '')
            if ($t.Trim()) { $out.Add('> ' + (& $cut $t 240)) }
        }
        elseif ($type -ceq 'assistant' -and $bt -ceq 'tool_use') {
            $in = Get-PqValue $block 'input'
            $arg = ''
            foreach ($k in @('file_path', 'command', 'pattern', 'path', 'description', 'prompt', 'url')) {
                $v = Get-PqValue $in $k
                if ($v) { $arg = [string]$v; break }
            }
            $out.Add('. ' + [string](Get-PqValue $block 'name' 'tool') + $(if ($arg) { ' ' + (& $cut $arg 120) } else { '' }))
        }
        elseif ($type -ceq 'user' -and $bt -ceq 'tool_result' -and (Get-PqValue $block 'is_error' $false) -eq $true) {
            $c = Get-PqValue $block 'content'
            $text = if ($c -is [string]) { $c } else { (@($c) | ForEach-Object { [string](Get-PqValue $_ 'text' '') }) -join ' ' }
            $out.Add('! ' + (& $cut $text 160))
        }
    }
    return @($out)
}

function Get-PqLiveTarget {
    param($Workers, [string]$Target = '', [int]$Slot = 0)
    $with = @(@($Workers) | Where-Object { $_.key })
    if ($Target) { return ($with | Where-Object { $_.key -ceq $Target } | Select-Object -First 1) }
    if ($Slot -gt 0) { return ($with | Where-Object { $_.slot -eq $Slot } | Select-Object -First 1) }
    return ($with | Select-Object -First 1)
}

function Get-PqLiveTranscript {
    param([Parameter(Mandatory)]$Repo, [Parameter(Mandatory)][string]$TicketId)
    try {
        $paths = Get-PqRepoPaths -RepoPath ([string]$Repo.path)
        $lease = Read-PqState (Join-Path $paths.LeasesDir "$TicketId.json")
        $sid = [string](Get-PqValue $lease 'sessionId' '')
        if (-not $sid) { return @{ ok = $false; path = $null; session = ''; why = 'the pass has not taken its lease yet (or took none)' } }
        $dir = Get-PqTranscriptDir ([string]$Repo.path)
        if ($null -eq $dir) { return @{ ok = $false; path = $null; session = $sid; why = 'no transcript folder for this repository' } }
        $file = Join-Path $dir "$sid.jsonl"
        if (-not [IO.File]::Exists($file)) { return @{ ok = $false; path = $file; session = $sid; why = 'the transcript is not written yet' } } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        return @{ ok = $true; path = $file; session = $sid; why = $null }
    }
    catch { return @{ ok = $false; path = $null; session = ''; why = $_.Exception.Message } }
}

# Codex writes its own session file while it works, `~\.codex\sessions\<yyyy>\<MM>\<dd>\rollout-*.jsonl`. Its first record
# names the working folder (`cwd`) and the originator (`codex_exec` for a headless run), and the prompt in it names the
# ticket, so the file of a pass is found by folder, ticket and start time, not by a session id the runner never learns.
#
#   Format-PqCodexRecord -Line <json>        the same display lines as Format-PqTranscriptRecord, from one rollout record:
#                                            the agent's words (`> text`), a command it ran (`. Shell cmd`), a patch it
#                                            applied (`. Edit path`), a failed command (`! exit code n`).
#   Find-PqCodexRollout -RepoPath -TicketId -Since
#                                            the path of the newest headless rollout of that folder and ticket made at or
#                                            after Since (15 s of slack), or $null.
function Format-PqCodexRecord([string]$Line) {
    $out = [Collections.Generic.List[string]]::new()
    $cut = { param($t, $n) $s = ([string]$t -replace '\s+', ' ').Trim(); if ($s.Length -gt $n) { $s.Substring(0, $n - 1) + '..' } else { $s } }
    $unq = { param($v) try { [string](ConvertFrom-Json -InputObject ('"' + $v + '"')) } catch { [string]$v } }
    try { $rec = ConvertFrom-Json -InputObject $Line -DateKind String } catch { return @() }
    if ([string](Get-PqValue $rec 'type' '') -cne 'response_item') { return @() }
    $p = Get-PqValue $rec 'payload'
    if ($null -eq $p) { return @() }
    $pt = [string](Get-PqValue $p 'type' '')
    if ($pt -ceq 'message') {
        if ([string](Get-PqValue $p 'role' '') -cne 'assistant') { return @() }
        foreach ($b in @(Get-PqValue $p 'content' @())) {
            $t = [string](Get-PqValue $b 'text' '')
            if ($t.Trim()) { $out.Add('> ' + (& $cut $t 240)) }
        }
    }
    elseif ($pt -ceq 'reasoning') {
        foreach ($b in @(Get-PqValue $p 'summary' @())) {
            $t = [string](Get-PqValue $b 'text' '')
            if ($t.Trim()) { $out.Add('~ ' + (& $cut $t 240)) }
        }
    }
    elseif ($pt -cin @('custom_tool_call', 'function_call')) {
        $name = [string](Get-PqValue $p 'name' 'tool')
        $in = [string](Get-PqValue $p 'input' (Get-PqValue $p 'arguments' ''))
        $n = 0
        foreach ($m in [regex]::Matches($in, '\b(?:cmd|command)\s*:\s*"((?:[^"\\]|\\.)*)"')) { $out.Add('. Shell ' + (& $cut (& $unq $m.Groups[1].Value) 120)); $n++ }
        foreach ($m in [regex]::Matches($in, '\b(?:cmd|command)\s*:\s*''((?:[^''\\]|\\.)*)''')) { $out.Add('. Shell ' + (& $cut $m.Groups[1].Value 120)); $n++ }
        foreach ($m in [regex]::Matches($in, '"(?:cmd|command)"\s*:\s*"((?:[^"\\]|\\.)*)"')) { $out.Add('. Shell ' + (& $cut (& $unq $m.Groups[1].Value) 120)); $n++ }
        foreach ($m in [regex]::Matches($in, '"(?:cmd|command)"\s*:\s*\[([^\]]*)\]')) { $out.Add('. Shell ' + (& $cut (& $unq (($m.Groups[1].Value -replace '"\s*,\s*"', ' ') -replace '^\s*"|"\s*$', '')) 120)); $n++ }
        foreach ($m in [regex]::Matches($in, '\*\*\* (Add|Update|Delete) File: ([^\r\n\\"'']+)')) { $out.Add('. Edit ' + (& $cut $m.Groups[2].Value 120)); $n++ }
        if ($n -eq 0) {
            # A script that calls a tool other than a shell (`tools.web__run({..})`) is named by that tool.
            $tm = [regex]::Match($in, 'tools\.([A-Za-z0-9_]+)\((.*)', 'Singleline')
            if ($tm.Success) { $out.Add('. ' + $tm.Groups[1].Value + ' ' + (& $cut $tm.Groups[2].Value 100)) }
            else { $out.Add('. ' + $name + $(if ($in.Trim()) { ' ' + (& $cut $in 100) } else { '' })) }
        }
    }
    elseif ($pt -cin @('custom_tool_call_output', 'function_call_output')) {
        $o = Get-PqValue $p 'output'
        $text = if ($o -is [string]) { $o } else { (@($o) | ForEach-Object { [string](Get-PqValue $_ 'text' '') }) -join ' ' }
        $m = [regex]::Match($text, 'exit_code\\*"\s*:\s*([1-9]\d*)')
        if ($m.Success) { $out.Add('! exit code ' + $m.Groups[1].Value) }
    }
    return @($out)
}

function Find-PqCodexRollout {
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$TicketId, [Parameter(Mandatory)][datetime]$Since)
    $profileDir = $env:USERPROFILE
    if ([string]::IsNullOrWhiteSpace($profileDir)) { $profileDir = [Environment]::GetFolderPath('UserProfile') }
    $codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $profileDir '.codex' }
    $base = Join-Path $codexHome 'sessions'
    if (-not [IO.Directory]::Exists($base)) { return $null } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    $sinceUtc = $Since.ToUniversalTime()
    # The day folder is the local or the UTC date, whichever the CLI uses; a pass may also cross midnight.
    $days = [Collections.Generic.HashSet[string]]::new()
    foreach ($t in @($sinceUtc, $sinceUtc.ToLocalTime(), [datetime]::UtcNow, [datetime]::Now)) { [void]$days.Add($t.ToString('yyyy\\MM\\dd')) }
    $want = ([IO.Path]::GetFullPath($RepoPath)).TrimEnd('\')
    $found = [Collections.Generic.List[object]]::new()
    foreach ($d in $days) {
        $dir = Join-Path $base $d
        if (-not [IO.Directory]::Exists($dir)) { continue } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        foreach ($fi in @(Get-SzaFileDoChildFiles -Path $dir -Filter 'rollout-*.jsonl' -IncludeHidden)) {
            if ($fi.CreationTimeUtc -lt $sinceUtc.AddSeconds(-15)) { continue }
            try {
                $bytes = Read-SzaFileDoBytes -Path $fi.FullName -MaxBytes 262144
                $head = [Text.Encoding]::UTF8.GetString($bytes)
                $nl = $head.IndexOf("`n")
                $first = if ($nl -ge 0) { $head.Substring(0, $nl) } else { $head }
                $meta = ConvertFrom-Json -InputObject $first -DateKind String
                $mp = Get-PqValue $meta 'payload'
                if ([string](Get-PqValue $mp 'originator' '') -cne 'codex_exec') { continue }
                $cwd = [string](Get-PqValue $mp 'cwd' '')
                if (-not $cwd -or ([IO.Path]::GetFullPath($cwd)).TrimEnd('\') -ine $want) { continue }
                if ($head.IndexOf($TicketId, [StringComparison]::Ordinal) -lt 0) { continue }
                $found.Add($fi)
            }
            catch { continue }
        }
    }
    if ($found.Count -eq 0) { return $null }
    return @($found | Sort-Object CreationTimeUtc -Descending)[0].FullName
}

# Antigravity CLI (agy) writes its session transcript to ~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript_full.jsonl.
# Its first record is USER_INPUT with created_at and content naming the repository path and ticket id.
#
#   Format-PqAgyRecord -Line <json>          display lines from one transcript record: planner words (`> text`),
#                                            tool calls (`. tool arg`), and non-zero command exits (`! exit code n`).
#   Find-PqAgyTranscript -RepoPath -TicketId -Since [-BrainRoot]
#                                            newest matching transcript_full.jsonl made/updated at or after Since.
function Format-PqAgyRecord([string]$Line) {
    $out = [Collections.Generic.List[string]]::new()
    $cut = { param($t, $n) $s = ([string]$t -replace '\s+', ' ').Trim(); if ($s.Length -gt $n) { $s.Substring(0, $n - 1) + '..' } else { $s } }
    try { $rec = ConvertFrom-Json -InputObject $Line -DateKind String } catch { return @() }
    $type = [string](Get-PqValue $rec 'type' '')
    if ($type -ceq 'PLANNER_RESPONSE') {
        $text = [string](Get-PqValue $rec 'content' '')
        if ($text.Trim()) { $out.Add('> ' + (& $cut $text 240)) }
        foreach ($tc in @(Get-PqValue $rec 'tool_calls' @())) {
            $name = [string](Get-PqValue $tc 'name' 'tool')
            $argsObj = Get-PqValue $tc 'args'
            $arg = ''
            if ($null -ne $argsObj) {
                foreach ($k in @('Path', 'path', 'file_path', 'CommandLine', 'command', 'toolSummary', 'query', 'Target', 'pattern', 'url')) {
                    $v = Get-PqValue $argsObj $k
                    if ($v) { $arg = [string]$v; break }
                }
            }
            $out.Add('. ' + $name + $(if ($arg) { ' ' + (& $cut $arg 120) } else { '' }))
        }
    }
    elseif ($type -ceq 'GENERIC') {
        $content = [string](Get-PqValue $rec 'content' '')
        if ($content -match 'Command exited with code ([1-9]\d*)') {
            $out.Add('! exit code ' + $Matches[1])
        }
    }
    return @($out)
}

function Get-PqAgyBrainRoot([string]$BrainRoot = '') {
    if ($BrainRoot) { return $BrainRoot }
    $profileDir = $env:USERPROFILE
    if ([string]::IsNullOrWhiteSpace($profileDir)) { $profileDir = [Environment]::GetFolderPath('UserProfile') }
    return (Join-Path $profileDir '.gemini\antigravity-cli\brain')
}

function Find-PqAgyTranscript {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$TicketId,
        [Parameter(Mandatory)][datetime]$Since,
        [string]$BrainRoot = ''
    )
    $BrainRoot = Get-PqAgyBrainRoot $BrainRoot
    if (-not [IO.Directory]::Exists($BrainRoot)) { return $null } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    $normBrain = [IO.Path]::GetFullPath($BrainRoot).TrimEnd('\', '/')
    $brainMtimeTicks = [IO.Directory]::GetLastWriteTimeUtc($normBrain).Ticks # native-guard: mtime check avoids repeated brain directory scans
    if ($script:PqAgyBrainCache.Count -gt 16) { $script:PqAgyBrainCache.Clear() }
    $cache = if ($script:PqAgyBrainCache.ContainsKey($normBrain)) { $script:PqAgyBrainCache[$normBrain] } else { $null }
    if ($null -eq $cache -or [long]$cache.mtimeTicks -ne $brainMtimeTicks) {
        $prevFiles = if ($null -ne $cache -and $cache.files.Count -le 512) { $cache.files } else { @{} }
        $dirs = [string[]]@(Get-SzaFileDoChildDirectories -Path $normBrain -IncludeHidden)
        $cache = @{ mtimeTicks = $brainMtimeTicks; dirs = $dirs; files = $prevFiles }
        $script:PqAgyBrainCache[$normBrain] = $cache
    }
    $from = $Since.ToUniversalTime().AddSeconds(-15)
    $idPattern = '(?<![\w-])' + [regex]::Escape($TicketId) + '(?![\w-])'
    $normRoot = ([IO.Path]::GetFullPath($RepoPath)).Replace('\', '/').TrimEnd('/')
    $rootPattern = [regex]::Escape($normRoot) + '(?![\w-])'
    $matchKey = "$normRoot|$TicketId"
    $found = [Collections.Generic.List[object]]::new()
    foreach ($dir in @($cache.dirs)) {
        $file = Join-Path $dir '.system_generated\logs\transcript_full.jsonl'
        if (-not [IO.File]::Exists($file)) { continue } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        $fi = [IO.FileInfo]::new($file)
        if ($fi.LastWriteTimeUtc -lt $from) { continue }
        try {
            $fiLen = [long]$fi.Length
            $fiMtime = [long]$fi.LastWriteTimeUtc.Ticks
            $fiCtime = [long]$fi.CreationTimeUtc.Ticks
            $meta = if ($cache.files.ContainsKey($file)) { $cache.files[$file] } else { $null }
            $metaValid = $null -ne $meta -and $meta.parsed -and [long]$meta.ctimeTicks -eq $fiCtime -and (([long]$meta.len -eq $fiLen -and [long]$meta.mtimeTicks -eq $fiMtime) -or ($fiLen -gt [long]$meta.len))
            if ($metaValid) {
                if (-not $meta.isUserInput -or $meta.createdUtc -lt $from) { continue }
                if ($meta.matches.ContainsKey($matchKey)) {
                    if ([bool]$meta.matches[$matchKey]) { $found.Add($fi) }
                    continue
                }
            }
            $firstLine = Get-SzaFileDoTextLines -Path $file -Head 1 | Select-Object -First 1
            if (-not $firstLine) { continue }
            $first = ConvertFrom-Json -InputObject $firstLine -DateKind String
            $isUserInput = ([string](Get-PqValue $first 'type' '') -ceq 'USER_INPUT')
            $createdUtc = [DateTime]::MinValue
            if ($isUserInput) {
                $createdRaw = [string](Get-PqValue $first 'created_at' '')
                if ($createdRaw) {
                    $createdUtc = [DateTimeOffset]::Parse($createdRaw, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime
                }
                else { $isUserInput = $false }
            }
            if (-not $metaValid) {
                if ($cache.files.Count -ge 512) { $cache.files.Clear() }
                $meta = @{ parsed = $true; len = $fiLen; mtimeTicks = $fiMtime; ctimeTicks = $fiCtime; isUserInput = $isUserInput; createdUtc = $createdUtc; matches = @{} }
                $cache.files[$file] = $meta
            }
            if (-not $isUserInput -or $createdUtc -lt $from) { continue }
            $asked = ([string](Get-PqValue $first 'content' '')).Replace('\', '/')
            $isMatch = ($asked -match $idPattern -and $asked -match $rootPattern)
            $meta.matches[$matchKey] = $isMatch
            if ($isMatch) { $found.Add($fi) }
        }
        catch { continue }
    }
    if ($found.Count -eq 0) { return $null }
    return @($found | Sort-Object LastWriteTimeUtc -Descending)[0].FullName
}

# The follower is the built-in form of `pq tail`: the worker window of a pass prints what the agent does while the pass
# runs, so no second window is needed. State is a hashtable the caller keeps between steps.
#
#   New-PqPassFollower -RepoPath <path> -TicketId <id> -Since <datetime> [-Kind claude|codex|agy|log] [-BrainRoot <path>] [-LogPath <path>] [-Mode raw|compact]
#   Step-PqPassFollower -State <hashtable> [-MaxLines <n>]
#                                            the display lines written since the last step, at most MaxLines (the rest is
#                                            counted in one `(+n more)` line). Kind claude (also z.ai, which is the same CLI)
#                                            reads the session transcript the pass's lease names; a session whose transcript
#                                            existed before the pass began is followed from its end, never replayed, and a new
#                                            session of the same ticket (a context handoff) from its start. Kind codex reads
#                                            the headless rollout file Find-PqCodexRollout finds, from its start, and moves to
#                                            a newer one of the same ticket if the agent starts another. Kind agy reads the
#                                            Antigravity CLI transcript_full.jsonl Find-PqAgyTranscript finds. Kind log tails
#                                            a live stdout log file (e.g. muse, mistral). Mode 'raw' (default) preserves the
#                                            original output; Mode 'compact' folds consecutive reads/searches, shortens paths,
#                                            strips shell wrappers, highlights checks/edits/errors, and surfaces [STAGE: ..],
#                                            update_focus/update_steps, TodoWrite/TaskUpdate/Agent, and reasoning intent.
#   New-PqPassMilestoneMonitor / Step-PqPassMilestoneMonitor
#                                            harness-side stat/mtime-guarded monitor emitting * STAGE, * PLAN, and * GRADE
#                                            milestones during a running pass. Never throws.

function Format-PqShortPath([string]$Path, [string]$RepoPath = '') {
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $p = $Path.Trim().Trim('"', "'").Replace('\', '/')
    if ($RepoPath) {
        $rp = $RepoPath.Trim().Trim('"', "'").Replace('\', '/').TrimEnd('/')
        if ($rp -and $p.StartsWith($rp + '/', [StringComparison]::OrdinalIgnoreCase)) {
            $p = $p.Substring($rp.Length + 1)
        }
        elseif ($rp -and [string]::Equals($p, $rp, [StringComparison]::OrdinalIgnoreCase)) {
            $p = '.'
        }
    }
    if ($p.Length -gt 72) {
        $parts = $p -split '/'
        if ($parts.Count -gt 3) { $p = '..' + '/' + ($parts[($parts.Count - 3)..($parts.Count - 1)] -join '/') }
        if ($p.Length -gt 72) { $p = '..' + $p.Substring($p.Length - 70) }
    }
    return $p
}

function Get-PqLiveLineColor([string]$Line) {
    if ([string]::IsNullOrEmpty($Line)) { return 'DarkCyan' }
    if ($Line.StartsWith('* ', [StringComparison]::Ordinal)) { return 'Yellow' }
    if ($Line.StartsWith('+ ', [StringComparison]::Ordinal)) { return 'Cyan' }
    if ($Line.StartsWith('ok ', [StringComparison]::Ordinal) -or $Line.StartsWith('~ ', [StringComparison]::Ordinal)) { return 'Green' }
    if ($Line.StartsWith('! ', [StringComparison]::Ordinal)) { return 'Red' }
    if ($Line.StartsWith('.. ', [StringComparison]::Ordinal) -or $Line.StartsWith('(', [StringComparison]::Ordinal)) { return 'DarkGray' }
    if ($Line.StartsWith('  edit ', [StringComparison]::Ordinal)) { return 'White' }
    if ($Line.StartsWith('> ', [StringComparison]::Ordinal)) { return 'Gray' }
    return 'DarkCyan'
}

function Format-PqCompactCommand([string]$Cmd, [string]$RepoPath = '') {
    $cut = { param($t, $n) $s = ([string]$t -replace '\s+', ' ').Trim(); if ($s.Length -gt $n) { $s.Substring(0, $n - 2).TrimEnd() + '..' } else { $s } }
    $c = ([string]$Cmd -replace '\s+', ' ').Trim()
    if (-not $c) { return '. cmd' }
    # A PowerShell call often opens by entering the repository; that prefix says nothing about the step.
    $c = $c -replace '^(?i)(?:Set-Location|Push-Location|cd|sl)\s+(?:-(?:Literal)?Path\s+)?(?:"[^"]*"|''[^'']*''|[^\s;]+)\s*;\s*', ''
    $c = $c -replace '^(?i)(?:&\s*)?(?:pwsh|powershell)(?:\.exe)?\s+(?:(?:-NoProfile|-NoLogo|-NonInteractive|-ExecutionPolicy\s+\S+|-WorkingDirectory\s+(?:"[^"]*"|\S+))\s+)*-File\s+', ''
    if ($RepoPath) {
        $rpBack = $RepoPath.Trim().TrimEnd('\', '/')
        $rpFwd = $rpBack.Replace('\', '/')
        $c = $c.Replace($rpBack + '\', '').Replace($rpFwd + '/', '')
    }
    $c = $c -replace '^"([^"]+)"', '$1'
    if ($c -match 'spec_catalog[\\/]+update\.ps1\b(.*)$') {
        $arg = (& $cut $Matches[1].Trim() 90)
        return ('* Status ' + $arg).TrimEnd()
    }
    if ($c -match 'spec_catalog[\\/]+plan-tick\.ps1\b(.*)$') {
        $arg = (& $cut $Matches[1].Trim() 90)
        return ('* Tick ' + $arg).TrimEnd()
    }
    if ($c -match 'portfolio[\\/]+spec-draft\.ps1\b(.*)$') {
        $arg = (& $cut $Matches[1].Trim() 90)
        return ('* Draft ' + $arg).TrimEnd()
    }
    if ($c -match '(?i)(?:check-rules|check-contracts|check-documents|assert-portable|validate\.ps1|run-tier|\.tests\.ps1|\bpytest\b|\bdotnet\s+(?:build|test)\b|\bgradlew\b|\bnpm\s+test\b|\bcargo\s+test\b|\bgo\s+test\b|build\.ps1)') {
        return ('ok Check ' + (& $cut $c 100)).TrimEnd()
    }
    # A read folds into the `.. read N files` line unless the same call also writes (a chained Set-Content, a redirect).
    $writes = '(?i)\b(?:Set-Content|Add-Content|Out-File|Remove-Item|Move-Item|Copy-Item|Rename-Item|New-Item|WriteAllText|WriteAllLines|WriteAllBytes|AppendAllText)\b|(?<![0-9*&>=?\-])>{1,2}\s*[\w"''$./\\~]'
    if ($c -match '(?i)^(Get-Content|gc|cat|type|head|tail|Get-ChildItem|gci|ls|dir|Select-String|sls|rg|grep|findstr|fd)\b\s*(.*)$' -and $c -notmatch $writes) {
        # The target is named by the first statement: the -Path value, else a positional argument - the last one of a
        # search (pattern first, path last), the first one of a reader. A hyphen inside a path is not a flag.
        $verb = [string]$Matches[1]
        $search = $verb -in @('Select-String', 'sls', 'rg', 'grep', 'findstr')
        $tokens = @([regex]::Matches([string]$Matches[2], '"[^"]*"|''[^'']*''|[;|]|[^\s;|]+') | ForEach-Object { $_.Value })
        $target = ''
        $positional = [Collections.Generic.List[string]]::new()
        for ($i = 0; $i -lt $tokens.Count; $i++) {
            $tok = $tokens[$i]
            if ($tok -cin @(';', '|')) { break }
            if ($tok -match '(?i)^-(?:Literal)?Path$') { if ($i + 1 -lt $tokens.Count) { $target = $tokens[$i + 1] }; break }
            if ($tok -match '(?i)^-(?:Pattern|Filter|Include|Exclude|TotalCount|Tail|First|Last|Skip|Context|Encoding|Depth|Delimiter)$') { $i++; continue }
            if ($tok.StartsWith('-') -or $tok -match '^\d+$') { continue }
            $positional.Add($tok)
        }
        if (-not $target -and $positional.Count -gt 0) { $target = if ($search) { $positional[$positional.Count - 1] } else { $positional[0] } }
        return "__READ__:$($target.Trim('"', "'"))"
    }
    return ('. cmd ' + (& $cut $c 100)).TrimEnd()
}

function Format-PqStageText([string]$Text, [switch]$HasTools) {
    $cut = { param($t, $n) $s = ([string]$t -replace '\s+', ' ').Trim(); if ($s.Length -gt $n) { $s.Substring(0, $n - 2).TrimEnd() + '..' } else { $s } }
    $out = [Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
    $foundStage = $false
    foreach ($ln in ($Text -split '\r?\n')) {
        if ($ln -match '\[STAGE:\s*([^\]]+)\]\s*(.*)$') {
            $foundStage = $true
            $stage = $Matches[1].Trim()
            $why = $Matches[2].Trim()
            $out.Add(('+ {0,-10} {1}' -f $stage, (& $cut $why 120)).TrimEnd())
        }
    }
    if ($foundStage) { return @($out) }
    $first = ''
    foreach ($ln in ($Text -split '\r?\n')) {
        $t = $ln.Trim() -replace '^#{1,6}\s+', '' -replace '\[([^\]]+)\]\([^\)]+\)', '$1' -replace '\*\*([^*]+)\*\*', '$1' -replace '`([^`]+)`', '$1'
        $t = ($t -replace '^[-*•]\s+', '' -replace '\s+', ' ').Trim()
        if (-not $t -or $t -match '^[-=_|:\s]{3,}$') { continue }
        # Final-result blocks are rendered cleanly in the end card; suppress duplicate live echoes.
        if ($t -match '^(?i)(?:Summary|Checks?|Next)\s*:') { return @() }
        if (-not $first) { $first = $t }
    }
    if (-not $first) { return @() }
    if ($first -match '^(?i)(?:Ожидаю завершения|Выполняю быстрые|Waiting for .* to finish)\b') { return @() }
    if ($HasTools -and $first -match '(?i)^(?:I will|I''ll|Let me|Now I''ll|Checking|Reading|Let''s)\b' -and $first.Length -lt 140) { return @() }
    $out.Add('> ' + (& $cut $first 140))
    return @($out)
}

function Add-PqFoldedItem {
    param([Parameter(Mandatory)]$State, [string]$Item)
    if (-not $State.ContainsKey('readBatch')) { $State.readBatch = [Collections.Generic.List[string]]::new() }
    if (-not $State.ContainsKey('readSeen')) { $State.readSeen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase) }
    $leaf = ''
    if (-not [string]::IsNullOrWhiteSpace($Item)) {
        $clean = $Item.Trim().Trim('"', "'").Replace('\', '/')
        $slash = $clean.LastIndexOf('/')
        $leaf = if ($slash -ge 0 -and $slash -lt $clean.Length - 1) { $clean.Substring($slash + 1) } else { $clean }
    }
    if (-not $leaf) { $leaf = 'item' }
    if ($leaf.Length -gt 32) { $leaf = $leaf.Substring(0, 30) + '..' }
    if ($State.readSeen.Add($leaf)) { $State.readBatch.Add($leaf) }
    $State.readCount = [int]($(if ($State.ContainsKey('readCount')) { $State.readCount } else { 0 })) + 1
}

function Flush-PqReadBatch {
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Out)
    if (-not $State.ContainsKey('readCount') -or [int]$State.readCount -le 0) { return }
    $count = [int]$State.readCount
    $items = @($State.readBatch)
    $State.readCount = 0
    if ($State.ContainsKey('readBatch')) { $State.readBatch.Clear() }
    if ($State.ContainsKey('readSeen')) { $State.readSeen.Clear() }
    $shown = @($items | Select-Object -First 3)
    $extra = $items.Count - $shown.Count
    $list = ($shown -join ', ') + $(if ($extra -gt 0) { " +$extra" } else { '' })
    $noun = if ($count -eq 1) { 'file' } else { 'files' }
    $Out.Add(".. read $count $noun ($list)")
}

function Add-PqCompactLine {
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Out, [string]$Line)
    if ([string]::IsNullOrWhiteSpace($Line)) { return }
    if ($Line.StartsWith('__READ__:', [StringComparison]::Ordinal)) {
        Add-PqFoldedItem -State $State -Item $Line.Substring(9)
        return
    }
    if ($Line.StartsWith('  edit  ', [StringComparison]::Ordinal)) {
        Flush-PqReadBatch -State $State -Out $Out
        $target = $Line.Substring(8).Trim()
        if ($Out.Count -gt 0) {
            $prev = $Out[$Out.Count - 1]
            if ($prev -ceq "  edit  $target") {
                $Out[$Out.Count - 1] = "  edit  $target (x2)"
                return
            }
            $em = [regex]::Match($prev, "^  edit  $([regex]::Escape($target)) \(x(\d+)\)$")
            if ($em.Success) {
                $n = [int]$em.Groups[1].Value + 1
                $Out[$Out.Count - 1] = "  edit  $target (x$n)"
                return
            }
        }
        $Out.Add("  edit  $target")
        return
    }
    Flush-PqReadBatch -State $State -Out $Out
    if ($Line.StartsWith('+ ', [StringComparison]::Ordinal) -and $State.ContainsKey('lastIntent') -and $State.lastIntent -ceq $Line) { return }
    if ($Line.StartsWith('+ ', [StringComparison]::Ordinal)) { $State.lastIntent = $Line }
    $Out.Add($Line)
}

function Format-PqLogLine {
    param(
        [string]$Line,
        [string]$RepoPath = '',
        [ValidateSet('raw', 'compact')][string]$Mode = 'compact'
    )
    $cut = { param($t, $n) $s = ([string]$t -replace '\s+', ' ').Trim(); if ($s.Length -gt $n) { $s.Substring(0, $n - 2).TrimEnd() + '..' } else { $s } }
    $t = ([string]$Line).TrimEnd("`r")
    if (-not $t.Trim()) { return @() }
    $trim = $t.Trim()
    if ($Mode -ceq 'raw') { return @($trim) }
    if ($trim -match '^\[muse\] (?:usage |subscription used:|run completed\b)' -or $trim -match '^\[vibe\] USAGE\b') { return @() }
    if ($trim -match '^\[muse\] LIMIT reached:' -or $trim -match '^\[vibe\] limit reached' -or $trim.StartsWith('! ', [StringComparison]::Ordinal) -or $trim.StartsWith('[tool failed]', [StringComparison]::OrdinalIgnoreCase)) {
        return @('! ' + (& $cut ($trim -replace '^!\s*', '') 150))
    }
    if ($trim -match '\[STAGE:\s*([^\]]+)\]\s*(.*)$') { return @(Format-PqStageText -Text $trim) }
    if ($trim -match '^(?i)(?:[-*•]\s+)?(?:\*\*)?(?:Summary|Checks?|Next)(?:\*\*)?\s*:') { return @() }
    if ($trim -match '^\.\s+(\S+)\s*(.*)$') {
        $tool = $Matches[1]; $arg = $Matches[2].Trim()
        if ($tool -in @('Read', 'Glob', 'Grep', 'LS', 'read_file', 'find_text', 'list', 'file_info', 'exists', 'sizes', 'read_text')) {
            return @("__READ__:$(Format-PqShortPath $arg $RepoPath)")
        }
        if ($tool -in @('Edit', 'Write', 'MultiEdit', 'edit_file', 'write_file', 'replace_text')) {
            return @("  edit  $(Format-PqShortPath $arg $RepoPath)")
        }
        if ($tool -in @('Bash', 'PowerShell', 'Shell', 'shell', 'run_command', 'bash')) {
            return @(Format-PqCompactCommand -Cmd $arg -RepoPath $RepoPath)
        }
        return @(('. ' + $tool + $(if ($arg) { ' ' + (& $cut (Format-PqShortPath $arg $RepoPath) 100) } else { '' })))
    }
    if ($trim -match '^\[tool\]\s+(.+)$') {
        $desc = $Matches[1].Trim()
        if ($desc -match '^(?:read|search|find|list|grep|glob)\b\s*(.*)$') { return @("__READ__:$($Matches[1])") }
        return @(Format-PqCompactCommand -Cmd $desc -RepoPath $RepoPath)
    }
    return @('> ' + (& $cut $trim 140))
}

function ConvertTo-PqCompactRecords {
    param(
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][string]$Line,
        [Parameter(Mandatory)]$State
    )
    $cut = { param($t, $n) $s = ([string]$t -replace '\s+', ' ').Trim(); if ($s.Length -gt $n) { $s.Substring(0, $n - 2).TrimEnd() + '..' } else { $s } }
    $repo = [string]$State.repo
    if ($Kind -ceq 'log') { return @(Format-PqLogLine -Line $Line -RepoPath $repo -Mode 'compact') }
    try { $rec = ConvertFrom-Json -InputObject $Line -DateKind String } catch { return @() }
    $out = [Collections.Generic.List[string]]::new()
    if ($Kind -ceq 'agy') {
        $type = [string](Get-PqValue $rec 'type' '')
        if ($type -ceq 'PLANNER_RESPONSE') {
            $calls = @(Get-PqValue $rec 'tool_calls' @())
            $text = [string](Get-PqValue $rec 'content' '')
            foreach ($s in @(Format-PqStageText -Text $text -HasTools:($calls.Count -gt 0))) { $out.Add($s) }
            foreach ($tc in $calls) {
                $name = [string](Get-PqValue $tc 'name' 'tool')
                $argsObj = Get-PqValue $tc 'args'
                if ($name -ceq 'update_focus') {
                    $focus = [string](Get-PqValue $argsObj 'focus' '')
                    if ($focus.Trim()) { $out.Add('+ Focus      ' + (& $cut $focus 120)) }
                    continue
                }
                if ($name -ceq 'update_steps') {
                    foreach ($st in @(Get-PqValue $argsObj 'steps' @())) {
                        if ([string](Get-PqValue $st 'status' '') -ceq 'in_progress') {
                            $title = [string](Get-PqValue $st 'title' '')
                            if ($title.Trim()) { $out.Add('+ Step       ' + (& $cut $title 120)); break }
                        }
                    }
                    continue
                }
                if ($name -ceq 'call_mcp_tool') {
                    $mTool = [string](Get-PqValue $argsObj 'ToolName' '')
                    $mArgs = Get-PqValue $argsObj 'Arguments'
                    $mp = [string](Get-PqValue $mArgs 'path' (Get-PqValue $mArgs 'paths' ''))
                    if ($mTool -in @('list', 'find_text', 'read_text', 'file_info', 'exists', 'sizes', 'checksum', 'compare')) {
                        $out.Add("__READ__:$(Format-PqShortPath $mp $repo)")
                        continue
                    }
                    if ($mTool -in @('replace_text', 'copy', 'move', 'delete')) {
                        $out.Add("  edit  $(Format-PqShortPath $mp $repo)")
                        continue
                    }
                }
                if ($name -in @('read_file', 'find_text', 'list', 'file_info', 'exists', 'sizes', 'read_text')) {
                    $p = [string](Get-PqValue $argsObj 'Path' (Get-PqValue $argsObj 'path' ''))
                    $out.Add("__READ__:$(Format-PqShortPath $p $repo)")
                    continue
                }
                if ($name -in @('edit_file', 'write_file', 'replace_text')) {
                    $p = [string](Get-PqValue $argsObj 'Path' (Get-PqValue $argsObj 'path' ''))
                    $out.Add("  edit  $(Format-PqShortPath $p $repo)")
                    continue
                }
                if ($name -ceq 'run_command') {
                    $cmd = [string](Get-PqValue $argsObj 'CommandLine' '')
                    $sum = [string](Get-PqValue $argsObj 'toolSummary' '')
                    $lineCmd = Format-PqCompactCommand -Cmd $cmd -RepoPath $repo
                    if ($lineCmd -cmatch '^\. cmd\b' -and $sum.Trim()) { $out.Add('. cmd ' + (& $cut $sum 100)) }
                    else { $out.Add($lineCmd) }
                    continue
                }
                $arg = ''
                foreach ($k in @('Path', 'path', 'file_path', 'toolSummary', 'query', 'url')) {
                    $v = Get-PqValue $argsObj $k
                    if ($v) { $arg = Format-PqShortPath ([string]$v) $repo; break }
                }
                $out.Add(('. ' + $name + $(if ($arg) { ' ' + (& $cut $arg 90) } else { '' })))
            }
        }
        elseif ($type -ceq 'GENERIC') {
            $content = [string](Get-PqValue $rec 'content' '')
            if ($content -match 'Command exited with code ([1-9]\d*)') {
                $out.Add('! exit code ' + $Matches[1])
            }
        }
        return @($out)
    }
    if ($Kind -ceq 'codex') {
        if ([string](Get-PqValue $rec 'type' '') -cne 'response_item') { return @() }
        $p = Get-PqValue $rec 'payload'
        if ($null -eq $p) { return @() }
        $pt = [string](Get-PqValue $p 'type' '')
        if ($pt -ceq 'message' -and [string](Get-PqValue $p 'role' '') -ceq 'assistant') {
            foreach ($b in @(Get-PqValue $p 'content' @())) {
                foreach ($s in @(Format-PqStageText -Text ([string](Get-PqValue $b 'text' '')))) { $out.Add($s) }
            }
        }
        elseif ($pt -ceq 'reasoning') {
            foreach ($b in @(Get-PqValue $p 'summary' @())) {
                $t = [string](Get-PqValue $b 'text' '')
                if ($t.Trim()) { $out.Add('+ Think      ' + (& $cut $t 120)) }
            }
        }
        elseif ($pt -cin @('custom_tool_call', 'function_call')) {
            $in = [string](Get-PqValue $p 'input' (Get-PqValue $p 'arguments' ''))
            $unq = { param($v) try { [string](ConvertFrom-Json -InputObject ('"' + $v + '"')) } catch { [string]$v } }
            $n = 0
            foreach ($m in [regex]::Matches($in, '\*\*\* (?:Add|Update|Delete) File: ([^\r\n\\"'']+)')) {
                $out.Add("  edit  $(Format-PqShortPath $m.Groups[1].Value $repo)"); $n++
            }
            if ($n -eq 0) {
                foreach ($m in [regex]::Matches($in, '(?:"(?:cmd|command)"\s*:\s*"((?:[^"\\]|\\.)*)"|\b(?:cmd|command)\s*:\s*"((?:[^"\\]|\\.)*)"|\b(?:cmd|command)\s*:\s*''((?:[^''\\]|\\.)*)'')')) {
                    $rawCmd = if ($m.Groups[1].Success) { & $unq $m.Groups[1].Value } elseif ($m.Groups[2].Success) { & $unq $m.Groups[2].Value } else { $m.Groups[3].Value }
                    $out.Add((Format-PqCompactCommand -Cmd $rawCmd -RepoPath $repo)); $n++
                }
            }
            if ($n -eq 0) {
                $name = [string](Get-PqValue $p 'name' 'tool')
                $out.Add(('. ' + $name + $(if ($in.Trim()) { ' ' + (& $cut $in 80) } else { '' })))
            }
        }
        elseif ($pt -cin @('custom_tool_call_output', 'function_call_output')) {
            $o = Get-PqValue $p 'output'
            $text = if ($o -is [string]) { $o } else { (@($o) | ForEach-Object { [string](Get-PqValue $_ 'text' '') }) -join ' ' }
            $m = [regex]::Match($text, 'exit_code\\*"\s*:\s*([1-9]\d*)')
            if ($m.Success) { $out.Add('! exit code ' + $Matches[1]) }
        }
        return @($out)
    }
    # claude
    $type = [string](Get-PqValue $rec 'type' '')
    $msg = Get-PqValue $rec 'message'
    if ($null -eq $msg) { return @() }
    $content = Get-PqValue $msg 'content'
    if ($content -is [string]) {
        if ($type -ceq 'assistant') { foreach ($s in @(Format-PqStageText -Text $content)) { $out.Add($s) } }
        return @($out)
    }
    $blocks = @($content)
    $hasTools = @($blocks | Where-Object { [string](Get-PqValue $_ 'type' '') -ceq 'tool_use' }).Count -gt 0
    foreach ($block in $blocks) {
        $bt = [string](Get-PqValue $block 'type' '')
        if ($type -ceq 'assistant' -and $bt -ceq 'text') {
            foreach ($s in @(Format-PqStageText -Text ([string](Get-PqValue $block 'text' '')) -HasTools:$hasTools)) { $out.Add($s) }
        }
        elseif ($type -ceq 'assistant' -and $bt -ceq 'tool_use') {
            $name = [string](Get-PqValue $block 'name' 'tool')
            $in = Get-PqValue $block 'input'
            if ($name -ceq 'TodoWrite') {
                foreach ($td in @(Get-PqValue $in 'todos' @())) {
                    if ([string](Get-PqValue $td 'status' '') -ceq 'in_progress') {
                        $lbl = [string](Get-PqValue $td 'activeForm' (Get-PqValue $td 'content' ''))
                        if ($lbl.Trim()) { $out.Add('+ Step       ' + (& $cut $lbl 120)); break }
                    }
                }
                continue
            }
            if ($name -in @('TaskCreate', 'TaskUpdate')) {
                $lbl = [string](Get-PqValue $in 'activeForm' (Get-PqValue $in 'subject' ''))
                if ($lbl.Trim()) { $out.Add('+ Step       ' + (& $cut $lbl 120)) }
                continue
            }
            if ($name -ceq 'Agent') {
                $desc = [string](Get-PqValue $in 'description' (Get-PqValue $in 'prompt' ''))
                if ($desc.Trim()) { $out.Add('+ Subagent   ' + (& $cut $desc 120)) }
                continue
            }
            if ($name -in @('Read', 'Glob', 'Grep', 'LS') -or $name -match '^mcp__filedo__(list|find_text|read_text|file_info|exists|sizes)$') {
                $p = [string](Get-PqValue $in 'file_path' (Get-PqValue $in 'path' (Get-PqValue $in 'paths' (Get-PqValue $in 'pattern' ''))))
                $out.Add("__READ__:$(Format-PqShortPath $p $repo)")
                continue
            }
            if ($name -in @('Edit', 'Write', 'MultiEdit', 'NotebookEdit', 'mcp__filedo__replace_text')) {
                # filedo replace_text names its files in `paths`, a list: the first one stands for the call.
                $p = [string](Get-PqValue $in 'file_path' (Get-PqValue $in 'path' (Get-PqValue $in 'notebook_path' (@(Get-PqValue $in 'paths' @()) | Select-Object -First 1))))
                $out.Add("  edit  $(Format-PqShortPath $p $repo)")
                continue
            }
            if ($name -cin @('Bash', 'PowerShell')) {
                # Both shells carry the step in `command`; a call the classifier cannot name shows its description.
                $lineCmd = Format-PqCompactCommand -Cmd ([string](Get-PqValue $in 'command' '')) -RepoPath $repo
                $desc = [string](Get-PqValue $in 'description' '')
                if ($lineCmd -cmatch '^\. cmd\b' -and $desc.Trim()) { $out.Add('. cmd ' + (& $cut $desc 100)) }
                else { $out.Add($lineCmd) }
                continue
            }
            $arg = ''
            foreach ($k in @('file_path', 'path', 'pattern', 'description', 'url')) {
                $v = Get-PqValue $in $k
                if ($v) { $arg = Format-PqShortPath ([string]$v) $repo; break }
            }
            $out.Add(('. ' + $name + $(if ($arg) { ' ' + (& $cut $arg 90) } else { '' })))
        }
        elseif ($type -ceq 'user' -and $bt -ceq 'tool_result' -and (Get-PqValue $block 'is_error' $false) -eq $true) {
            $c = Get-PqValue $block 'content'
            $text = if ($c -is [string]) { $c } else { (@($c) | ForEach-Object { [string](Get-PqValue $_ 'text' '') }) -join ' ' }
            $out.Add('! ' + (& $cut $text 140))
        }
    }
    return @($out)
}

function Resolve-PqFollowerHostInfo {
    param([Parameter(Mandatory)]$State)
    $ticket = if ($State.ContainsKey('ticket')) { [string]$State.ticket } else { '' }
    $repo = if ($State.ContainsKey('repo')) { [string]$State.repo } else { '' }
    $instance = if ($State.ContainsKey('instance')) { [string]$State.instance } else { '' }
    $slot = if ($State.ContainsKey('slot')) { [int]$State.slot } else { 0 }
    $acPath = if ($State.ContainsKey('activeChildPath')) { [string]$State.activeChildPath } else { '' }

    $candidates = [Collections.Generic.List[string]]::new()
    if ($acPath) {
        $candidates.Add($acPath)
    }
    elseif ($instance -and $repo) {
        try {
            $paths = Get-PqRepoPaths -RepoPath $repo
            $primary = Join-Path $paths.TempDir "active-child.$instance.json"
            $State.activeChildPath = $primary
            $candidates.Add($primary)
            $fallback = Join-Path $paths.RunsDir "child-$instance.json"
            if ($fallback -cne $primary) { $candidates.Add($fallback) }
        }
        catch { }
    }
    if ($slot -gt 0) {
        try {
            $wf = Join-Path (Join-Path (Get-PqRoot) 'run') "worker-$slot.json"
            $candidates.Add($wf)
        }
        catch { }
    }

    foreach ($cand in $candidates) {
        if (-not $cand -or -not [IO.File]::Exists($cand)) { continue } # native-guard: polled live tail
        $rec = Read-PqState $cand
        if ($null -eq $rec) { continue }
        $recTicket = [string](Get-PqValue $rec 'ticket' '')
        if ($ticket -and $recTicket -and $recTicket -cne $ticket) { continue }
        $lb = [string](Get-PqValue $rec 'launchBackend' '')
        $sid = [string](Get-PqValue $rec 'sessionId' '')
        if ($lb -or $sid) {
            return @{
                launchBackend  = $lb
                sessionId      = $sid
                sessionLogPath = [string](Get-PqValue $rec 'sessionLogPath' '')
                filedoExe      = [string](Get-PqValue $rec 'filedoExe' '')
                fallbackReason = [string](Get-PqValue $rec 'fallbackReason' '')
            }
        }
    }
    return $null
}

function Read-PqSessionLogFallback {
    param([string]$Path, [long]$Offset = 0)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.File]::Exists($Path)) { # native-guard: polled live tail
        return @{ text = ''; nextOffset = $Offset }
    }
    $fs = $null
    try {
        $fs = [IO.FileStream]::new($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        if ($Offset -gt $fs.Length) { $Offset = [long]0 }
        if ($fs.Length -le $Offset) {
            return @{ text = ''; nextOffset = $Offset }
        }
        $null = $fs.Seek($Offset, [IO.SeekOrigin]::Begin)
        $remaining = [int][Math]::Min([long]65536, $fs.Length - $Offset)
        $buf = [byte[]]::new($remaining)
        $read = 0
        while ($read -lt $remaining) {
            $n = $fs.Read($buf, $read, $remaining - $read)
            if ($n -le 0) { break }
            $read += $n
        }
        return @{
            text       = [Text.Encoding]::UTF8.GetString($buf, 0, $read)
            nextOffset = $Offset + [long]$read
        }
    }
    catch {
        return @{ text = ''; nextOffset = $Offset }
    }
    finally {
        if ($null -ne $fs) { $fs.Dispose() }
    }
}

function Get-PqHostTextContent {
    param($Obj)
    if ($null -eq $Obj) { return '' }
    if ($Obj -is [string]) { return $Obj }
    if ($Obj -is [Collections.IEnumerable] -and $Obj -isnot [Collections.IDictionary]) {
        $parts = [Collections.Generic.List[string]]::new()
        foreach ($el in $Obj) {
            if ($null -eq $el) { continue }
            if ($el -is [string]) { if ($el) { $parts.Add($el) }; continue }
            $t = [string](Get-PqValue $el 'text' (Get-PqValue $el 'content' ''))
            if ($t) { $parts.Add($t) }
        }
        return ($parts -join ' ')
    }
    return [string](Get-PqValue $Obj 'text' (Get-PqValue $Obj 'content' ''))
}

function Flush-PqFollowerDelta {
    param(
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)]$Out,
        [ValidateSet('raw', 'compact')][string]$Mode = 'compact'
    )
    $buf = if ($State.ContainsKey('deltaBuf')) { [string]$State.deltaBuf } else { '' }
    if ([string]::IsNullOrWhiteSpace($buf)) {
        $State.deltaBuf = ''
        return
    }
    $cut = { param($t, $n) $s = ([string]$t -replace '\s+', ' ').Trim(); if ($s.Length -gt $n) { $s.Substring(0, $n - 1) + '..' } else { $s } }
    foreach ($ln in ($buf -split '\r?\n')) {
        if (-not $ln.Trim()) { continue }
        if ($Mode -ceq 'compact') {
            foreach ($s in @(Format-PqStageText -Text $ln)) { Add-PqCompactLine -State $State -Out $Out -Line $s }
        }
        else {
            $Out.Add('> ' + (& $cut $ln 240))
        }
    }
    $State.deltaBuf = ''
    $State.deltaEmitted = $true
    $itemId = if ($State.ContainsKey('deltaItemId')) { [string]$State.deltaItemId } else { '' }
    if ($itemId -and $State.ContainsKey('emittedAgentItems') -and $null -ne $State.emittedAgentItems) {
        [void]$State.emittedAgentItems.Add($itemId)
    }
}

function Add-PqFollowerDeltaChunk {
    param(
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)]$Out,
        [ValidateSet('raw', 'compact')][string]$Mode = 'compact',
        [string]$Text = '',
        [string]$ItemId = ''
    )
    if ([string]::IsNullOrEmpty($Text)) { return }
    $curId = if ($State.ContainsKey('deltaItemId')) { [string]$State.deltaItemId } else { '' }
    if ($ItemId -and $curId -and $ItemId -cne $curId) {
        Flush-PqFollowerDelta -State $State -Out $Out -Mode $Mode
    }
    if ($ItemId) { $State.deltaItemId = $ItemId }
    $State.deltaBuf = ([string]($(if ($State.ContainsKey('deltaBuf')) { $State.deltaBuf } else { '' }))) + $Text
    $cut = { param($t, $n) $s = ([string]$t -replace '\s+', ' ').Trim(); if ($s.Length -gt $n) { $s.Substring(0, $n - 1) + '..' } else { $s } }
    $nl = $State.deltaBuf.LastIndexOf("`n")
    if ($nl -ge 0) {
        $complete = $State.deltaBuf.Substring(0, $nl)
        $State.deltaBuf = $State.deltaBuf.Substring($nl + 1)
        foreach ($ln in ($complete -split '\r?\n')) {
            if (-not $ln.Trim()) { continue }
            if ($Mode -ceq 'compact') {
                foreach ($s in @(Format-PqStageText -Text $ln)) { Add-PqCompactLine -State $State -Out $Out -Line $s }
            }
            else {
                $Out.Add('> ' + (& $cut $ln 240))
            }
        }
        $State.deltaEmitted = $true
        $effId = if ($State.ContainsKey('deltaItemId')) { [string]$State.deltaItemId } else { '' }
        if ($effId -and $State.ContainsKey('emittedAgentItems') -and $null -ne $State.emittedAgentItems) {
            [void]$State.emittedAgentItems.Add($effId)
        }
    }
}

function Format-PqSessionHostRecord {
    param(
        [string]$Line = '',
        [Parameter(Mandatory)]$State,
        [ValidateSet('raw', 'compact')][string]$Mode = 'compact',
        [Parameter(Mandatory)]$Out
    )
    if ([string]::IsNullOrWhiteSpace($Line)) { return }
    $cut = { param($t, $n) $s = ([string]$t -replace '\s+', ' ').Trim(); if ($s.Length -gt $n) { $s.Substring(0, $n - 1) + '..' } else { $s } }
    $repo = [string]$State.repo
    $raw = $Line.TrimEnd("`r")
    $stream = ''
    $stripped = $raw.Trim()
    if ($stripped -match '^\[(stdout|stderr|stdin|message|user)\]\s*(.*)$') {
        $stream = $Matches[1].ToLowerInvariant()
        $stripped = $Matches[2].Trim()
    }
    if (-not $stripped) { return }

    $emitLine = {
        param([string]$Display)
        if ([string]::IsNullOrWhiteSpace($Display)) { return }
        Flush-PqFollowerDelta -State $State -Out $Out -Mode $Mode
        if ($Mode -ceq 'compact') { Add-PqCompactLine -State $State -Out $Out -Line $Display }
        else { $Out.Add($Display) }
    }
    $emitUserMessage = {
        param([string]$Text, [string]$Sender = '')
        $clean = (& $cut $Text $(if ($Mode -ceq 'compact') { 140 } else { 240 }))
        if (-not $clean) { return }
        $attr = if ($Sender) { "[$Sender] " } else { '' }
        if ($Mode -ceq 'compact') { & $emitLine ('* Message    ' + $attr + $clean) }
        else { & $emitLine ('* user: ' + $attr + $clean) }
    }

    if (-not $State.ContainsKey('seenUserItems') -or $null -eq $State.seenUserItems) { $State.seenUserItems = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal) }
    if (-not $State.ContainsKey('seenEditItems') -or $null -eq $State.seenEditItems) { $State.seenEditItems = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal) }
    if (-not $State.ContainsKey('emittedAgentItems') -or $null -eq $State.emittedAgentItems) { $State.emittedAgentItems = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal) }

    if ($stripped.StartsWith('{')) {
        $rec = $null
        try { $rec = ConvertFrom-Json -InputObject $stripped -DateKind String } catch { $rec = $null }
        if ($null -ne $rec) {
            $method = [string](Get-PqValue $rec 'method' '')
            $type = [string](Get-PqValue $rec 'type' '')
            $params = Get-PqValue $rec 'params'

            if ($method) {
                if ($method -ceq 'item/agentMessage/delta') {
                    $deltaText = [string](Get-PqValue $params 'delta' (Get-PqValue $params 'text' ''))
                    $itemId = [string](Get-PqValue $params 'itemId' (Get-PqValue $params 'item_id' ''))
                    Add-PqFollowerDeltaChunk -State $State -Out $Out -Mode $Mode -Text $deltaText -ItemId $itemId
                    return
                }
                if ($method -cin @('item/reasoning/summaryTextDelta', 'item/reasoning/textDelta')) {
                    $t = [string](Get-PqValue $params 'delta' (Get-PqValue $params 'text' ''))
                    if ($t.Trim()) {
                        if ($Mode -ceq 'compact') { & $emitLine ('+ Think      ' + (& $cut $t 120)) }
                        else { & $emitLine ('~ ' + (& $cut $t 240)) }
                    }
                    return
                }
                if ($method -ceq 'turn/started') {
                    if ($Mode -ceq 'compact') { & $emitLine '+ Turn       started' }
                    else { & $emitLine '* turn started' }
                    return
                }
                if ($method -ceq 'turn/completed') {
                    $turnObj = Get-PqValue $params 'turn'
                    $st = [string](Get-PqValue $turnObj 'status' (Get-PqValue $params 'status' 'completed'))
                    if ($st -ceq 'failed') {
                        $errObj = Get-PqValue $turnObj 'error'
                        if ($null -eq $errObj) { $errObj = Get-PqValue $params 'error' }
                        $msg = [string](Get-PqValue $errObj 'message' 'turn failed')
                        & $emitLine ('! ' + (& $cut $msg 160))
                    }
                    elseif ($st -ceq 'interrupted') {
                        if ($Mode -ceq 'compact') { & $emitLine '* Turn       interrupted' }
                        else { & $emitLine '* turn interrupted' }
                    }
                    else {
                        if ($Mode -ceq 'compact') { & $emitLine '* Turn       completed' }
                        else { & $emitLine '* turn completed' }
                    }
                    return
                }
                if ($method -cin @('item/started', 'item/completed')) {
                    $item = Get-PqValue $params 'item'
                    if ($null -eq $item) { $item = $params }
                    $itemType = [string](Get-PqValue $item 'type' '')
                    $itemId = [string](Get-PqValue $item 'id' '')
                    $isCompleted = ($method -ceq 'item/completed')

                    if ($itemType -cin @('userMessage', 'user_message')) {
                        if ($itemId -and -not $State.seenUserItems.Add($itemId)) { return }
                        $uText = Get-PqHostTextContent (Get-PqValue $item 'content')
                        if (-not $uText) { $uText = [string](Get-PqValue $item 'text' (Get-PqValue $params 'text' '')) }
                        $sender = [string](Get-PqValue $item 'sender' (Get-PqValue $params 'sender' ''))
                        & $emitUserMessage $uText $sender
                        return
                    }
                    if ($itemType -cin @('agentMessage', 'assistantMessage')) {
                        if (-not $isCompleted) {
                            if ($itemId -and -not $State.emittedAgentItems.Contains($itemId)) {
                                $State.deltaEmitted = $false
                                $State.deltaItemId = $itemId
                            }
                            return
                        }
                        Flush-PqFollowerDelta -State $State -Out $Out -Mode $Mode
                        if ($itemId -and $State.emittedAgentItems.Contains($itemId)) {
                            $State.deltaEmitted = $false
                            return
                        }
                        if (-not $itemId -and [bool]($(if ($State.ContainsKey('deltaEmitted')) { $State.deltaEmitted } else { $false }))) {
                            $State.deltaEmitted = $false
                            return
                        }
                        $aText = [string](Get-PqValue $item 'text' '')
                        if (-not $aText) { $aText = Get-PqHostTextContent (Get-PqValue $item 'content') }
                        if ($aText.Trim()) {
                            if ($itemId) { [void]$State.emittedAgentItems.Add($itemId) }
                            if ($Mode -ceq 'compact') {
                                foreach ($s in @(Format-PqStageText -Text $aText)) { & $emitLine $s }
                            }
                            else {
                                & $emitLine ('> ' + (& $cut $aText 240))
                            }
                        }
                        return
                    }
                    if ($itemType -ceq 'reasoning') {
                        if (-not $isCompleted) { return }
                        $rText = Get-PqHostTextContent (Get-PqValue $item 'summary')
                        if (-not $rText) { $rText = Get-PqHostTextContent (Get-PqValue $item 'text' (Get-PqValue $item 'content')) }
                        if ($rText.Trim()) {
                            if ($Mode -ceq 'compact') { & $emitLine ('+ Think      ' + (& $cut $rText 120)) }
                            else { & $emitLine ('~ ' + (& $cut $rText 240)) }
                        }
                        return
                    }
                    if ($itemType -ceq 'commandExecution') {
                        if (-not $isCompleted) {
                            $rawCmd = Get-PqValue $item 'command' (Get-PqValue $item 'cmd' '')
                            $cmdStr = if ($rawCmd -is [Collections.IEnumerable] -and $rawCmd -isnot [string]) { (@($rawCmd) | ForEach-Object { [string]$_ }) -join ' ' } else { [string]$rawCmd }
                            if ($cmdStr.Trim()) {
                                if ($Mode -ceq 'compact') { & $emitLine (Format-PqCompactCommand -Cmd $cmdStr -RepoPath $repo) }
                                else { & $emitLine ('. Shell ' + (& $cut $cmdStr 120)) }
                            }
                        }
                        else {
                            $ec = Get-PqValue $item 'exitCode' (Get-PqValue $item 'exit_code' $null)
                            if ($null -ne $ec -and [int]$ec -gt 0) { & $emitLine ('! exit code ' + [int]$ec) }
                        }
                        return
                    }
                    if ($itemType -cin @('fileChange', 'patch')) {
                        if ($itemId -and -not $State.seenEditItems.Add($itemId)) { return }
                        $pathsList = [Collections.Generic.List[string]]::new()
                        foreach ($ch in @(Get-PqValue $item 'changes' @())) {
                            $cp = [string](Get-PqValue $ch 'path' (Get-PqValue $ch 'file' ''))
                            if ($cp) { $pathsList.Add($cp) }
                        }
                        if ($pathsList.Count -eq 0) {
                            $sp = [string](Get-PqValue $item 'path' (Get-PqValue $item 'file' ''))
                            if ($sp) { $pathsList.Add($sp) }
                        }
                        foreach ($fp in $pathsList) {
                            $short = Format-PqShortPath $fp $repo
                            if ($Mode -ceq 'compact') { & $emitLine "  edit  $short" }
                            else { & $emitLine ". Edit $short" }
                        }
                        return
                    }
                    if ($itemType -cin @('mcpToolCall', 'toolCall', 'dynamicToolCall')) {
                        if (-not $isCompleted) {
                            $tName = [string](Get-PqValue $item 'tool' (Get-PqValue $item 'name' $itemType))
                            $tArgs = Get-PqValue $item 'arguments' (Get-PqValue $item 'input' $null)
                            $argStr = ''
                            if ($tArgs -is [string]) { $argStr = $tArgs }
                            elseif ($null -ne $tArgs) {
                                foreach ($k in @('path', 'file_path', 'command', 'pattern', 'query', 'url', 'paths')) {
                                    $v = Get-PqValue $tArgs $k
                                    if ($null -ne $v) {
                                        $argStr = if ($v -is [Collections.IEnumerable] -and $v -isnot [string]) { [string](@($v) | Select-Object -First 1) } else { [string]$v }
                                        if ($argStr) { break }
                                    }
                                }
                            }
                            if ($Mode -ceq 'compact') {
                                if ($tName -match '(?i)(?:^|__)(read|read_file|read_text|find_text|list|glob|grep|ls|file_info|exists|sizes)$') {
                                    & $emitLine "__READ__:$(Format-PqShortPath $argStr $repo)"
                                }
                                elseif ($tName -match '(?i)(?:^|__)(edit|write|edit_file|write_file|replace_text|multiedit)$') {
                                    & $emitLine "  edit  $(Format-PqShortPath $argStr $repo)"
                                }
                                elseif ($tName -match '(?i)(?:^|__)(shell|bash|powershell|run_command)$' -and $argStr) {
                                    & $emitLine (Format-PqCompactCommand -Cmd $argStr -RepoPath $repo)
                                }
                                else {
                                    $shortArg = if ($argStr) { ' ' + (& $cut (Format-PqShortPath $argStr $repo) 100) } else { '' }
                                    & $emitLine ('. ' + $tName + $shortArg)
                                }
                            }
                            else {
                                $shortArg = if ($argStr) { ' ' + (& $cut $argStr 120) } else { '' }
                                & $emitLine ('. ' + $tName + $shortArg)
                            }
                        }
                        else {
                            $st = [string](Get-PqValue $item 'status' '')
                            $errObj = Get-PqValue $item 'error' $null
                            if ($st -ceq 'failed' -or $null -ne $errObj) {
                                $errMsg = if ($errObj -is [string]) { $errObj } elseif ($null -ne $errObj) { [string](Get-PqValue $errObj 'message' 'tool failed') } else { 'tool failed' }
                                & $emitLine ('! ' + (& $cut $errMsg 160))
                            }
                        }
                        return
                    }
                    return
                }
                if ($method -cin @('userMessage', 'user_message') -or ($stream -ceq 'stdin' -and $method -cin @('turn/steer', 'turn/start', 'session/prompt'))) {
                    $inText = Get-PqHostTextContent (Get-PqValue $params 'input')
                    if (-not $inText) { $inText = Get-PqHostTextContent (Get-PqValue $params 'prompt') }
                    if (-not $inText) { $inText = [string](Get-PqValue $params 'text' (Get-PqValue $params 'message' '')) }
                    $sender = [string](Get-PqValue $params 'sender' '')
                    & $emitUserMessage $inText $sender
                    return
                }
                if ($method -ceq 'session/update') {
                    $upd = Get-PqValue $params 'update'
                    if ($null -eq $upd) { $upd = $params }
                    $kind = [string](Get-PqValue $upd 'sessionUpdate' '')
                    if ($kind -ceq 'agent_message_chunk') {
                        $cText = Get-PqHostTextContent (Get-PqValue $upd 'content')
                        if (-not $cText) { $cText = [string](Get-PqValue $upd 'text' '') }
                        Add-PqFollowerDeltaChunk -State $State -Out $Out -Mode $Mode -Text $cText -ItemId 'acp-agent'
                        return
                    }
                    if ($kind -ceq 'agent_thought_chunk') {
                        $tText = Get-PqHostTextContent (Get-PqValue $upd 'content')
                        if (-not $tText) { $tText = [string](Get-PqValue $upd 'text' '') }
                        if ($tText.Trim()) {
                            if ($Mode -ceq 'compact') { & $emitLine ('+ Think      ' + (& $cut $tText 120)) }
                            else { & $emitLine ('~ ' + (& $cut $tText 240)) }
                        }
                        return
                    }
                    if ($kind -ceq 'tool_call') {
                        $title = [string](Get-PqValue $upd 'title' (Get-PqValue $upd 'name' 'tool'))
                        $tk = [string](Get-PqValue $upd 'kind' '')
                        if ($Mode -ceq 'compact') {
                            $rawIn = Get-PqValue $upd 'rawInput'
                            $locPath = ''
                            foreach ($loc in @(Get-PqValue $upd 'locations' @())) {
                                $lp = [string](Get-PqValue $loc 'path' '')
                                if ($lp) { $locPath = $lp; break }
                            }
                            if ($tk -cin @('read', 'search') -or $title -match '(?i)^(?:read|search|find|list|grep|glob)\b') {
                                $target = $locPath
                                if (-not $target -and $null -ne $rawIn) {
                                    foreach ($rk in @('path', 'Path', 'file_path', 'paths', 'pattern', 'query')) {
                                        $rv = Get-PqValue $rawIn $rk
                                        if ($null -ne $rv) {
                                            $target = if ($rv -is [Collections.IEnumerable] -and $rv -isnot [string]) { [string](@($rv) | Select-Object -First 1) } else { [string]$rv }
                                            if ($target) { break }
                                        }
                                    }
                                }
                                if (-not $target) { $target = ($title -replace '(?i)^(?:read|search|find|list|grep|glob)\s*', '') }
                                & $emitLine "__READ__:$(Format-PqShortPath $target $repo)"
                            }
                            elseif ($tk -ceq 'edit') {
                                $target = $locPath
                                if (-not $target -and $null -ne $rawIn) {
                                    foreach ($rk in @('path', 'Path', 'file_path', 'paths')) {
                                        $rv = Get-PqValue $rawIn $rk
                                        if ($null -ne $rv) {
                                            $target = if ($rv -is [Collections.IEnumerable] -and $rv -isnot [string]) { [string](@($rv) | Select-Object -First 1) } else { [string]$rv }
                                            if ($target) { break }
                                        }
                                    }
                                }
                                if (-not $target) { $target = ($title -replace '(?i)^(?:edit|write|update|patch|modify|replace_text|edit_file|write_file)\s+', '') }
                                & $emitLine "  edit  $(Format-PqShortPath $target $repo)"
                            }
                            elseif ($tk -ceq 'execute') {
                                $cmdText = $title
                                if ($title -match '(?i)^(?:run_command|shell|bash|powershell|execute)$' -and $null -ne $rawIn) {
                                    $rc = [string](Get-PqValue $rawIn 'command' (Get-PqValue $rawIn 'CommandLine' ''))
                                    if ($rc) { $cmdText = $rc }
                                }
                                & $emitLine (Format-PqCompactCommand -Cmd $cmdText -RepoPath $repo)
                            }
                            else {
                                & $emitLine ('. ' + (& $cut $title 120))
                            }
                        }
                        else {
                            & $emitLine ('. ' + (& $cut $title 120))
                        }
                        return
                    }
                    if ($kind -ceq 'tool_call_update') {
                        if ([string](Get-PqValue $upd 'status' '') -ceq 'failed') {
                            $detail = [string](Get-PqValue $upd 'title' '')
                            if (-not $detail.Trim()) { $detail = Get-PqHostTextContent (Get-PqValue $upd 'content') }
                            if (-not $detail.Trim()) {
                                $ro = Get-PqValue $upd 'rawOutput'
                                if ($ro -is [string]) { $detail = $ro }
                                elseif ($null -ne $ro) { $detail = [string](Get-PqValue $ro 'error' (Get-PqValue $ro 'message' '')) }
                            }
                            if (-not $detail.Trim()) { $detail = [string](Get-PqValue $upd 'toolCallId' '') }
                            if (-not $detail.Trim()) { $detail = 'tool failed' }
                            & $emitLine ('! ' + (& $cut $detail 140))
                        }
                        return
                    }
                    if ($kind -ceq 'plan') {
                        if ($Mode -ceq 'compact') {
                            foreach ($entry in @(Get-PqValue $upd 'entries' @())) {
                                if ([string](Get-PqValue $entry 'status' '') -ceq 'in_progress') {
                                    $pc = [string](Get-PqValue $entry 'content' '')
                                    if ($pc.Trim()) {
                                        & $emitLine ('+ Step       ' + (& $cut $pc 120))
                                        break
                                    }
                                }
                            }
                        }
                        return
                    }
                    if ($kind -cin @('user_message_chunk', 'user_message')) {
                        $uText = Get-PqHostTextContent (Get-PqValue $upd 'content')
                        if (-not $uText) { $uText = [string](Get-PqValue $upd 'text' '') }
                        & $emitUserMessage $uText ([string](Get-PqValue $upd 'sender' ''))
                        return
                    }
                    if ($kind -cin @('usage_update', 'config_option_update', 'session_info_update', 'available_commands_update', 'current_mode_update')) {
                        return
                    }
                    return
                }
                if ($method -ceq 'error') {
                    $errObj = Get-PqValue $params 'error'
                    $msg = [string](Get-PqValue $errObj 'message' (Get-PqValue $params 'message' 'error'))
                    & $emitLine ('! ' + (& $cut $msg 160))
                    return
                }
                if ($method -cin @('thread/tokenUsage/updated', 'account/rateLimits/updated', 'thread/started', 'thread/status/changed', 'item/commandExecution/outputDelta')) {
                    return
                }
                return
            }

            if ($type) {
                if ($type -ceq 'assistant') {
                    Flush-PqFollowerDelta -State $State -Out $Out -Mode $Mode
                    $hadStream = ($State.ContainsKey('deltaEmitted') -and [bool]$State.deltaEmitted -and $State.ContainsKey('deltaItemId') -and [string]$State.deltaItemId -ceq 'claude-stream')
                    $State.deltaEmitted = $false
                    $State.deltaItemId = ''
                    $isApiErr = (Get-PqValue $rec 'isApiErrorMessage' $false) -eq $true
                    $apiErr = [string](Get-PqValue $rec 'apiError' '')
                    $errVal = Get-PqValue $rec 'error' $null
                    $errStr = if ($errVal -is [string]) { $errVal } elseif ($null -ne $errVal) { [string](Get-PqValue $errVal 'message' '') } else { '' }
                    if ($isApiErr -or -not [string]::IsNullOrWhiteSpace($apiErr) -or -not [string]::IsNullOrWhiteSpace($errStr)) {
                        $errText = Get-PqHostTextContent (Get-PqValue (Get-PqValue $rec 'message') 'content')
                        if (-not $errText) { $errText = if ($errStr) { $errStr } else { $apiErr } }
                        & $emitLine ('! ' + (& $cut $errText 160))
                        return
                    }
                    $items = if ($Mode -ceq 'compact') { @(ConvertTo-PqCompactRecords -Kind 'claude' -Line $stripped -State $State) } else { @(Format-PqTranscriptRecord $stripped) }
                    foreach ($d in $items) {
                        if ($hadStream -and ($d.StartsWith('> ', [StringComparison]::Ordinal) -or $d.StartsWith('+ Stage ', [StringComparison]::Ordinal))) { continue }
                        if ($Mode -ceq 'compact') { Add-PqCompactLine -State $State -Out $Out -Line $d }
                        else { $Out.Add($d) }
                    }
                    return
                }
                if ($type -ceq 'user') {
                    Flush-PqFollowerDelta -State $State -Out $Out -Mode $Mode
                    $msg = Get-PqValue $rec 'message'
                    $content = Get-PqValue $msg 'content'
                    $hasToolResult = $false
                    if ($null -ne $content -and $content -isnot [string]) {
                        foreach ($b in @($content)) {
                            if ([string](Get-PqValue $b 'type' '') -ceq 'tool_result') {
                                $hasToolResult = $true
                                break
                            }
                        }
                    }
                    if ($hasToolResult) {
                        $items = if ($Mode -ceq 'compact') { @(ConvertTo-PqCompactRecords -Kind 'claude' -Line $stripped -State $State) } else { @(Format-PqTranscriptRecord $stripped) }
                        foreach ($d in $items) {
                            if ($Mode -ceq 'compact') { Add-PqCompactLine -State $State -Out $Out -Line $d }
                            else { $Out.Add($d) }
                        }
                    }
                    else {
                        $uText = Get-PqHostTextContent $content
                        if (-not $uText) { $uText = [string](Get-PqValue $rec 'text' '') }
                        $sender = [string](Get-PqValue $rec 'sender' (Get-PqValue $msg 'sender' ''))
                        & $emitUserMessage $uText $sender
                    }
                    return
                }
                if ($type -cin @('userMessage', 'user_message', 'host_message')) {
                    $uText = [string](Get-PqValue $rec 'text' '')
                    if (-not $uText) { $uText = Get-PqHostTextContent (Get-PqValue $rec 'content') }
                    $sender = [string](Get-PqValue $rec 'sender' '')
                    & $emitUserMessage $uText $sender
                    return
                }
                if ($type -ceq 'stream_event') {
                    $ev = Get-PqValue $rec 'event'
                    $evType = [string](Get-PqValue $ev 'type' '')
                    if ($evType -ceq 'content_block_delta') {
                        $dl = Get-PqValue $ev 'delta'
                        $dlType = [string](Get-PqValue $dl 'type' '')
                        if ($dlType -ceq 'text_delta') {
                            Add-PqFollowerDeltaChunk -State $State -Out $Out -Mode $Mode -Text ([string](Get-PqValue $dl 'text' '')) -ItemId 'claude-stream'
                        }
                        elseif ($dlType -ceq 'thinking_delta') {
                            $th = [string](Get-PqValue $dl 'thinking' (Get-PqValue $dl 'text' ''))
                            if ($th.Trim()) {
                                if ($Mode -ceq 'compact') { & $emitLine ('+ Think      ' + (& $cut $th 120)) }
                                else { & $emitLine ('~ ' + (& $cut $th 240)) }
                            }
                        }
                    }
                    elseif ($evType -ceq 'message_stop') {
                        Flush-PqFollowerDelta -State $State -Out $Out -Mode $Mode
                    }
                    return
                }
                if ($type -ceq 'result') {
                    Flush-PqFollowerDelta -State $State -Out $Out -Mode $Mode
                    $State.deltaEmitted = $false
                    $State.deltaItemId = ''
                    $isErr = (Get-PqValue $rec 'is_error' $false) -eq $true
                    $sub = [string](Get-PqValue $rec 'subtype' '')
                    if ($isErr -or $sub -match '^error') {
                        $errText = [string](Get-PqValue $rec 'result' '')
                        if (-not $errText) {
                            $evErr = Get-PqValue $rec 'error' $null
                            if ($evErr -is [string]) { $errText = $evErr }
                            elseif ($null -ne $evErr) { $errText = [string](Get-PqValue $evErr 'message' '') }
                        }
                        if (-not $errText) {
                            $errsArr = Get-PqValue $rec 'errors' $null
                            if ($null -ne $errsArr) {
                                $errParts = @(@($errsArr) | ForEach-Object { if ($_ -is [string]) { $_ } else { [string](Get-PqValue $_ 'message' '') } } | Where-Object { $_ })
                                $errText = $errParts -join ' '
                            }
                        }
                        if (-not $errText) { $errText = $sub }
                        & $emitLine ('! ' + (& $cut $errText 160))
                    }
                    elseif ($sub -ceq 'success') {
                        if ($Mode -ceq 'compact') { & $emitLine '* Turn       completed' }
                        else { & $emitLine '* turn completed' }
                    }
                    return
                }
                if ($type -ceq 'rate_limit_event') {
                    $rlInfo = Get-PqValue $rec 'rate_limit_info'
                    if ([string](Get-PqValue $rlInfo 'status' '') -ceq 'rejected') {
                        $rlType = [string](Get-PqValue $rlInfo 'rateLimitType' '')
                        $rlMsg = if ($rlType) { "! rate limit rejected ($rlType)" } else { '! rate limit rejected' }
                        & $emitLine $rlMsg
                    }
                    return
                }
                if ($type -ceq 'system') {
                    if ([string](Get-PqValue $rec 'subtype' '') -ceq 'compact_boundary') {
                        if ($Mode -ceq 'compact') { & $emitLine '* Compact    context compacted' }
                        else { & $emitLine '* context compacted' }
                    }
                    return
                }
                return
            }

            $respResult = Get-PqValue $rec 'result' $null
            if ($null -ne $respResult) {
                $stopReason = ([string](Get-PqValue $respResult 'stopReason' '')).Trim().ToLowerInvariant()
                if ($stopReason -ceq 'end_turn') {
                    if ($Mode -ceq 'compact') { & $emitLine '* Turn       completed' }
                    else { & $emitLine '* turn completed' }
                }
                elseif ($stopReason -cin @('cancelled', 'canceled')) {
                    if ($Mode -ceq 'compact') { & $emitLine '* Turn       interrupted' }
                    else { & $emitLine '* turn interrupted' }
                }
                elseif ($stopReason -cin @('refusal', 'error', 'failed')) {
                    & $emitLine ("! turn $stopReason")
                }
                return
            }
            $respErr = Get-PqValue $rec 'error' $null
            if ($null -ne $respErr) {
                $errMsg = if ($respErr -is [string]) { $respErr } else { [string](Get-PqValue $respErr 'message' $respErr) }
                & $emitLine ('! ' + (& $cut $errMsg 160))
            }
            return
        }
    }

    if ($stream -cin @('stdin', 'message', 'user')) {
        & $emitUserMessage $stripped
        return
    }
    if ($stream -ceq 'stderr') {
        if ($Mode -ceq 'raw') { & $emitLine $stripped; return }
        if ($stripped -match '(?i)\b(error|failed|fatal|exception|denied)\b') {
            & $emitLine ('! ' + (& $cut $stripped 150))
            return
        }
        foreach ($d in @(Format-PqLogLine -Line $stripped -RepoPath $repo -Mode 'compact')) { & $emitLine $d }
        return
    }
    foreach ($d in @(Format-PqLogLine -Line $stripped -RepoPath $repo -Mode $Mode)) { & $emitLine $d }
}

function New-PqPassFollower {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$TicketId,
        [datetime]$Since = [datetime]::Now,
        [ValidateSet('claude', 'codex', 'agy', 'log', 'sessionHost')][string]$Kind = 'claude',
        [string]$BrainRoot = '',
        [string]$LogPath = '',
        [ValidateSet('raw', 'compact')][string]$Mode = 'raw',
        [string]$SessionId = '',
        [string]$SessionLogPath = '',
        [string]$FileDoExe = '',
        [string]$Instance = '',
        [int]$Slot = 0,
        [string]$ActiveChildPath = '',
        [ValidateSet('', 'claude', 'codex', 'agy', 'log')][string]$FallbackKind = ''
    )
    return @{
        kind              = $Kind
        mode              = $Mode
        repo              = $RepoPath
        ticket            = $TicketId
        since             = $Since.ToUniversalTime()
        brainRoot         = $BrainRoot
        logPath           = $LogPath
        session           = ''
        path              = ''
        offset            = [long]0
        carry             = ''
        sessionId         = $SessionId
        sessionLogPath    = $SessionLogPath
        filedoExe         = $FileDoExe
        instance          = $Instance
        slot              = $Slot
        activeChildPath   = $ActiveChildPath
        fallbackKind      = $FallbackKind
        hostOffset        = [long]0
        hostCarry         = ''
        deltaBuf          = ''
        deltaItemId       = ''
        deltaEmitted      = $false
        seenUserItems     = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        seenEditItems     = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        emittedAgentItems = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        steps             = 0
        agyNextScanMs     = [long]0
        agyBackoffMs      = 2000
        agyBrainMtime     = [long]-1
        readCount         = 0
        readBatch         = [Collections.Generic.List[string]]::new()
        readSeen          = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        lastIntent        = ''
    }
}

function Step-PqPassFollower {
    param([Parameter(Mandatory)]$State, [int]$MaxLines = 30)
    $out = [Collections.Generic.List[string]]::new()
    $mode = if ($State.ContainsKey('mode') -and $State.mode) { [string]$State.mode } else { 'raw' }
    $emit = {
        param([string]$Line)
        if ($mode -ceq 'compact') { Add-PqCompactLine -State $State -Out $out -Line $Line }
        elseif (-not [string]::IsNullOrEmpty($Line)) { $out.Add($Line) }
    }
    try {
        # Live auto-switch to sessionHost before touching any CLI-private transcript or rollout file.
        if ($State.kind -cne 'sessionHost' -and (
            ($State.ContainsKey('activeChildPath') -and $State.activeChildPath) -or
            ($State.ContainsKey('instance') -and $State.instance) -or
            ($State.ContainsKey('slot') -and [int]$State.slot -gt 0)
        )) {
            $hostInfo = Resolve-PqFollowerHostInfo -State $State
            if ($null -ne $hostInfo -and $hostInfo.launchBackend -ceq 'filedoHost' -and $hostInfo.sessionId) {
                $State.kind = 'sessionHost'
                $State.sessionId = $hostInfo.sessionId
                $State.sessionLogPath = $hostInfo.sessionLogPath
                $State.filedoExe = $hostInfo.filedoExe
                $State.hostOffset = [long]0
                $State.hostCarry = ''
                $State.deltaBuf = ''
                $State.deltaItemId = ''
                $State.deltaEmitted = $false
            }
        }

        if ($State.kind -ceq 'sessionHost') {
            if (-not ($State.ContainsKey('sessionId') -and $State.sessionId)) {
                $hostInfo = Resolve-PqFollowerHostInfo -State $State
                if ($null -ne $hostInfo -and $hostInfo.launchBackend -ceq 'filedoHost' -and $hostInfo.sessionId) {
                    $State.sessionId = $hostInfo.sessionId
                    $State.sessionLogPath = $hostInfo.sessionLogPath
                    $State.filedoExe = $hostInfo.filedoExe
                }
                elseif ($null -ne $hostInfo -and $hostInfo.launchBackend -ceq 'direct' -and ($State.ContainsKey('fallbackKind') -and $State.fallbackKind)) {
                    $State.kind = [string]$State.fallbackKind
                }
                else {
                    return @()
                }
            }
        }

        if ($State.kind -ceq 'sessionHost') {
            $sid = [string]$State.sessionId
            $fExe = if ($State.ContainsKey('filedoExe')) { [string]$State.filedoExe } else { '' }
            $hOff = if ($State.ContainsKey('hostOffset')) { [long]$State.hostOffset } else { [long]0 }
            $chunk = ''
            $res = Get-SzaFileDoSessionOutput -SessionId $sid -Offset $hOff -MaxBytes 65536 -FileDoPath $fExe
            if ($res.ok) {
                if (-not [string]::IsNullOrWhiteSpace($res.logPath)) {
                    $State.sessionLogPath = [string]$res.logPath
                }
                $chunk = [string]$res.text
                if ($res.nextOffset -ge $hOff) {
                    $State.hostOffset = [long]$res.nextOffset
                }
                elseif ($res.totalSize -gt 0 -and $res.totalSize -lt $hOff) {
                    $State.hostOffset = [long]$res.nextOffset
                }
            }
            else {
                if (-not ($State.ContainsKey('sessionLogPath') -and $State.sessionLogPath)) {
                    $hostInfo = Resolve-PqFollowerHostInfo -State $State
                    if ($null -ne $hostInfo -and $hostInfo.sessionLogPath) {
                        $State.sessionLogPath = $hostInfo.sessionLogPath
                    }
                }
                $sLog = if ($State.ContainsKey('sessionLogPath')) { [string]$State.sessionLogPath } else { '' }
                if (-not $sLog) { return @() }
                $fb = Read-PqSessionLogFallback -Path $sLog -Offset $hOff
                $chunk = [string]$fb.text
                $State.hostOffset = [long]$fb.nextOffset
            }
            $carry = if ($State.ContainsKey('hostCarry')) { [string]$State.hostCarry } else { '' }
            $text = $carry + $chunk
            if ($text.Length -gt 0) {
                $parts = $text -split "`n"
                $State.hostCarry = [string]$parts[$parts.Count - 1]
                for ($i = 0; $i -lt $parts.Count - 1; $i++) {
                    if ($parts[$i].Trim()) {
                        Format-PqSessionHostRecord -Line $parts[$i] -State $State -Mode $mode -Out $out
                    }
                }
            }
            Flush-PqFollowerDelta -State $State -Out $Out -Mode $mode
            $State.steps++
        }
        elseif ($State.kind -ceq 'log') {
            $lp = [string]$State.logPath
            if (-not $lp -or -not [IO.File]::Exists($lp)) { return @() } # native-guard: polled live tail
            if ($lp -cne $State.path) { $State.path = $lp; $State.offset = [long]0; $State.carry = '' }
            $r = Read-PqTail -Path $State.path -Offset $State.offset -Carry $State.carry
            $State.offset = $r.offset
            $State.carry = $r.carry
            foreach ($l in @($r.lines)) {
                foreach ($d in @(Format-PqLogLine -Line $l -RepoPath ([string]$State.repo) -Mode $mode)) { & $emit $d }
            }
        }
        elseif ($State.kind -ceq 'codex') {
            if (-not $State.path -or $State.steps % 5 -eq 0) {
                $f = Find-PqCodexRollout -RepoPath $State.repo -TicketId $State.ticket -Since $State.since
                if ($f -and $f -cne $State.path) { $State.path = $f; $State.offset = [long]0; $State.carry = '' }
            }
            $State.steps++
            if (-not $State.path) { return @() }
            $r = Read-PqTail -Path $State.path -Offset $State.offset -Carry $State.carry
            $State.offset = $r.offset
            $State.carry = $r.carry
            foreach ($l in @($r.lines)) {
                $items = if ($mode -ceq 'compact') { @(ConvertTo-PqCompactRecords -Kind 'codex' -Line $l -State $State) } else { @(Format-PqCodexRecord $l) }
                foreach ($d in $items) { & $emit $d }
            }
        }
        elseif ($State.kind -ceq 'agy') {
            if (-not $State.ContainsKey('agyNextScanMs')) {
                $State.agyNextScanMs = [long]0
                $State.agyBackoffMs = 2000
                $State.agyBrainMtime = [long]-1
            }
            $effectiveBrain = Get-PqAgyBrainRoot ([string]$State.brainRoot)
            $brainMtime = if ([IO.Directory]::Exists($effectiveBrain)) { [IO.Directory]::GetLastWriteTimeUtc($effectiveBrain).Ticks } else { [long]0 } # native-guard: mtime check avoids repeated brain directory scans
            $nowMs = [Environment]::TickCount64
            $needScan = if (-not $State.path) {
                ($brainMtime -ne [long]$State.agyBrainMtime) -or ($nowMs -ge [long]$State.agyNextScanMs)
            }
            else {
                ($brainMtime -ne [long]$State.agyBrainMtime) -and ($nowMs -ge [long]$State.agyNextScanMs)
            }
            if ($needScan) {
                $f = Find-PqAgyTranscript -RepoPath $State.repo -TicketId $State.ticket -Since $State.since -BrainRoot ([string]$State.brainRoot)
                $State.agyBrainMtime = $brainMtime
                if ($f) {
                    $State.agyBackoffMs = 2000
                    $State.agyNextScanMs = $nowMs + 10000
                    if ($f -cne $State.path) { $State.path = $f; $State.offset = [long]0; $State.carry = '' }
                }
                else {
                    $delay = [int]$State.agyBackoffMs
                    $State.agyNextScanMs = $nowMs + $delay
                    $State.agyBackoffMs = [Math]::Min(15000, $delay * 2)
                }
            }
            $State.steps++
            if (-not $State.path) { return @() }
            $r = Read-PqTail -Path $State.path -Offset $State.offset -Carry $State.carry
            $State.offset = $r.offset
            $State.carry = $r.carry
            foreach ($l in @($r.lines)) {
                $items = if ($mode -ceq 'compact') { @(ConvertTo-PqCompactRecords -Kind 'agy' -Line $l -State $State) } else { @(Format-PqAgyRecord $l) }
                foreach ($d in $items) { & $emit $d }
            }
        }
        else {
            $tx = Get-PqLiveTranscript -Repo @{ path = $State.repo } -TicketId $State.ticket
            if (-not $tx.ok) { return @() }
            if ($tx.session -cne $State.session) {
                $info = [IO.FileInfo]::new($tx.path)
                $State.session = $tx.session
                $State.path = $tx.path
                $State.carry = ''
                $State.offset = if ($info.CreationTimeUtc -ge $State.since.AddSeconds(-15)) { [long]0 } else { [long]$info.Length }
            }
            $r = Read-PqTail -Path $State.path -Offset $State.offset -Carry $State.carry
            $State.offset = $r.offset
            $State.carry = $r.carry
            foreach ($l in @($r.lines)) {
                $items = if ($mode -ceq 'compact') { @(ConvertTo-PqCompactRecords -Kind 'claude' -Line $l -State $State) } else { @(Format-PqTranscriptRecord $l) }
                foreach ($d in $items) { & $emit $d }
            }
        }
        if ($mode -ceq 'compact') { Flush-PqReadBatch -State $State -Out $out }
    }
    catch { return @() }
    if ($out.Count -gt $MaxLines) {
        $more = $out.Count - $MaxLines
        $out.RemoveRange($MaxLines, $more)
        $out.Add("(+$more more)")
    }
    return @($out)
}

function Get-PqStatStamp([string]$Path) {
    if (-not $Path) { return '' }
    try {
        $fi = [IO.FileInfo]::new($Path)
        if (-not $fi.Exists) { return '-' }
        return "$($fi.Length)/$($fi.LastWriteTimeUtc.Ticks)"
    } catch { return '' }
}

function New-PqPassMilestoneMonitor {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$TicketId,
        [string]$StatusBefore = '',
        [string]$GradeBefore = ''
    )
    $ledger = ''
    $archive = ''
    $specsDir = ''
    try {
        $paths = Get-PqRepoPaths -RepoPath $RepoPath
        $ledger = [string]$paths.Ledger
        $archive = [string]$paths.Archive
        $specsDir = [string]$paths.SpecsDir
    } catch { }
    return @{
        repo         = $RepoPath
        ticket       = $TicketId
        ledger       = $ledger
        archive      = $archive
        specsDir     = $specsDir
        ledgerStamp  = (Get-PqStatStamp $ledger) + '|' + (Get-PqStatStamp $archive)
        specPath     = ''
        specStamp    = ''
        planStamp    = ''
        status       = $StatusBefore
        grade        = $GradeBefore
        planDone     = -1
        planTotal    = -1
        planPhase    = ''
    }
}

function Step-PqPassMilestoneMonitor {
    param([Parameter(Mandatory)]$State)
    $lines = [Collections.Generic.List[string]]::new()
    $changed = $false
    try {
        $lStamp = (Get-PqStatStamp $State.ledger) + '|' + (Get-PqStatStamp $State.archive)
        if ($lStamp -cne $State.ledgerStamp -and ($State.ledger -or $State.archive)) {
            $State.ledgerStamp = $lStamp
            $needle = '"id":"' + $State.ticket + '"'
            foreach ($jf in @($State.ledger, $State.archive)) {
                if (-not $jf -or -not [IO.File]::Exists($jf)) { continue } # native-guard: polled monitor
                $found = $null
                foreach ($raw in (Read-PqTextShared $jf) -split '\r?\n') {
                    if ($raw -and $raw.IndexOf($needle, [StringComparison]::Ordinal) -ge 0) {
                        try { $row = ConvertFrom-Json -InputObject $raw -DateKind String; if ([string]$row.id -ceq $State.ticket) { $found = $row; break } } catch { }
                    }
                }
                if ($null -ne $found) {
                    $newStatus = [string](Get-PqValue $found 'status' '')
                    if ($newStatus -and $newStatus -cne $State.status) {
                        $old = if ($State.status) { $State.status } else { '?' }
                        $lines.Add("* STAGE      $old -> $newStatus")
                        $State.status = $newStatus
                        $changed = $true
                    }
                    $relFile = [string](Get-PqValue $found 'file' '')
                    if ($relFile) {
                        $fullSpec = Join-Path $State.repo $relFile
                        if ($fullSpec -cne $State.specPath) { $State.specPath = $fullSpec; $State.specStamp = '' }
                    }
                    break
                }
            }
        }
        if (-not $State.specPath -and $State.specsDir -and [IO.Directory]::Exists($State.specsDir)) { # native-guard: polled monitor
            foreach ($fi in @(Get-SzaFileDoChildFiles -Path $State.specsDir -Filter "$($State.ticket)_*.md")) {
                $State.specPath = $fi.FullName
                break
            }
        }
        if ($State.specPath -and [IO.File]::Exists($State.specPath)) { # native-guard: polled monitor
            $sStamp = Get-PqStatStamp $State.specPath
            if ($sStamp -cne $State.specStamp) {
                $State.specStamp = $sStamp
                $text = Read-PqTextShared $State.specPath
                if ($text -match '(?m)^\*\*Complexity:\*\*\s*([^\s—–-]+)') {
                    $g = $Matches[1].Trim()
                    if ($g -and $State.grade -and $g -cne $State.grade) {
                        $lines.Add("* GRADE      $($State.grade) -> $g")
                        $changed = $true
                    }
                    $State.grade = $g
                }
                # Compact plan steps inside spec when no folder layout exists
                $planMatches = [regex]::Matches($text, '(?m)^\s*-\s*\[(x|X| |~)\]\s+')
                if ($planMatches.Count -gt 0 -and -not $State.planStamp) {
                    $total = $planMatches.Count
                    $done = @($planMatches | Where-Object { $_.Groups[1].Value -in @('x', 'X') }).Count
                    if ($State.planDone -ge 0 -and $done -gt $State.planDone) {
                        $lines.Add("* PLAN       $done/$total steps done")
                        $changed = $true
                    }
                    $State.planDone = $done
                    $State.planTotal = $total
                }
            }
            $planDir = [IO.Path]::Combine([IO.Path]::GetDirectoryName($State.specPath), [IO.Path]::GetFileNameWithoutExtension($State.specPath))
            if ([IO.Directory]::Exists($planDir)) { # native-guard: polled monitor
                $phaseFiles = @(try { [IO.Directory]::EnumerateFiles($planDir, 'PHASE_*.md') | Sort-Object } catch [IO.DirectoryNotFoundException] { }) # native-guard: polled every 2 s by pass monitor
                if ($phaseFiles.Count -gt 0) {
                    $pStamp = (@($phaseFiles | ForEach-Object { "$([IO.Path]::GetFileName($_))=$(Get-PqStatStamp $_)" }) -join '|')
                    if ($pStamp -cne $State.planStamp) {
                        $State.planStamp = $pStamp
                        $tot = 0; $dn = 0; $curPhase = ''
                        foreach ($pf in $phaseFiles) {
                            $ptxt = Read-PqTextShared $pf
                            $ms = [regex]::Matches($ptxt, '(?m)(?:^\s*-\s*\[(x|X| |~)\]\s+|^#{2,4}\s*\[?(x|X| |~)\]?\s*\d+\.\d+)')
                            $pd = 0; $pt = $ms.Count
                            foreach ($m in $ms) {
                                if ($m.Groups[1].Value -in @('x', 'X') -or $m.Groups[2].Value -in @('x', 'X')) { $pd++ }
                            }
                            $tot += $pt; $dn += $pd
                            if (-not $curPhase -and $pd -lt $pt) {
                                $fn = [IO.Path]::GetFileNameWithoutExtension($pf)
                                $curPhase = if ($fn -match '^PHASE_(\d+)') { "Phase $($Matches[1])" } else { $fn }
                            }
                        }
                        if ($tot -gt 0) {
                            if ($State.planDone -ge 0 -and $dn -gt $State.planDone) {
                                $lbl = if ($curPhase) { "${curPhase}: " } else { '' }
                                $lines.Add("* PLAN       ${lbl}$dn/$tot done")
                                $changed = $true
                            }
                            $State.planDone = $dn
                            $State.planTotal = $tot
                            $State.planPhase = $curPhase
                        }
                    }
                }
            }
        }
    } catch { }
    $planTag = if ($State.planTotal -gt 0) { "$($State.planDone)/$($State.planTotal)" } else { '' }
    return @{ lines = [string[]]@($lines); status = [string]$State.status; planTag = $planTag; changed = $changed }
}

function Read-PqTail {
    param([Parameter(Mandatory)][string]$Path, [long]$Offset = 0, [string]$Carry = '')
    $lines = [Collections.Generic.List[string]]::new()
    $length = [IO.FileInfo]::new($Path).Length
    if ($Offset -gt $length) { $Offset = 0; $Carry = '' }
    $bytes = if ($length -gt $Offset) { Read-SzaFileDoBytes -Path $Path -Offset $Offset } else { [byte[]]::new(0) }
    $read = $bytes.Length
    $text = $Carry + [Text.Encoding]::UTF8.GetString($bytes, 0, $read)
    $newOffset = $Offset + $read
    $parts = $text -split "`n"
    # The last part has no line end yet: it is carried to the next read.
    for ($i = 0; $i -lt $parts.Count - 1; $i++) { if ($parts[$i].Trim()) { $lines.Add($parts[$i]) } }
    return @{ lines = @($lines); offset = $newOffset; carry = [string]$parts[$parts.Count - 1] }
}
