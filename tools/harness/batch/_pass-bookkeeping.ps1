# Private handoff between the runner and its canon lifecycle child.

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoText)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}
. (Join-Path $PSScriptRoot '_pass-neighborhood.ps1')

function Get-ManagedPassSkill([string]$Prompt) {
    if ($Prompt -match '^/sza:(spec-to-audit|spec-all)(?=\s|$)' -or
        $Prompt -match '^You have no slash commands\..* as the command /sza:(spec-to-audit|spec-all) would, with this argument string:') {
        return $Matches[1]
    }
}

# CANONR-0671: a pass launched without a reservation gets no managed bookkeeping; say so and keep a record.
function Write-UnreservedLaunch([string]$Id, [string]$Instance, [string]$RunDir, [string]$Reason) {
    Write-Warning "run-spec-queue: $Id is launched without a reservation ($Reason) - no managed bookkeeping."
    try {
        New-SzaFileDoDirectory -Path $RunDir -Permanent
        $line = [ordered]@{ ev = 'launch.unreserved'; ts = [DateTimeOffset]::UtcNow.ToString('o'); id = $Id; instance = $Instance; reason = $Reason } | ConvertTo-Json -Compress
        Add-SzaFileDoText -Path (Join-Path $RunDir 'unreserved-launches.jsonl') -Content ($line + [Environment]::NewLine) -NoBom
    } catch {
        Write-Warning "run-spec-queue: could not record the unreserved launch of ${Id} - $($_.Exception.Message)"
    }
}

function Initialize-PassBookkeeping([string]$Id, [string]$Root, [string]$TempDir, [string]$SpecPath = '', [switch]$NonClaude) {
    $preambleScript = Get-SzaHarnessScript 'spec_catalog/spec-preamble.ps1'
    $lines = @(& $preambleScript -Id $Id -NoLease *>&1)
    if ($LASTEXITCODE -ne 0) { throw "spec-preamble exited ${LASTEXITCODE}: $($lines -join ' ')" }

    $dir = Join-Path (Join-Path $TempDir $Id) ('pass-' + [guid]::NewGuid().ToString('N'))
    New-SzaFileDoDirectory -Path $dir -Permanent
    $preamble = Join-Path $dir 'preamble.txt'
    $preambleText = if (@($lines).Count -gt 0) { ([string[]]$lines -join [Environment]::NewLine) + [Environment]::NewLine } else { '' }
    $preambleText += Get-SzaPassNeighborhoodText -Id $Id -Root $Root -SpecPath $SpecPath -NonClaude:$NonClaude
    Set-SzaFileDoText -Path $preamble -Content $preambleText -Replace
    return @{
        preamble = [IO.Path]::GetRelativePath($Root, $preamble).Replace('\', '/')
        result   = [IO.Path]::GetRelativePath($Root, (Join-Path $dir 'result.json')).Replace('\', '/')
    }
}

function Add-PassBookkeepingPrompt([string]$Prompt, [string]$Skill, $Pass) {
    if ($Skill -ne 'spec-to-audit' -or -not $Pass) { return $Prompt }
    return "$Prompt Read the prepared ticket context at `"$($Pass.preamble)`". Query the document registry only if the ticket changes files under docs/. If you changed files, write the change summary and paths to `"$($Pass.result)`" using the unattended pass format."
}

# CANONR-0365 (TASK-FLOW 0.60 rule 29): tell a non-Claude child (non-slash prompt) the reserved id
# for its pass and forbid replacing the inherited <envPrefix>_AGENT_ID. Slash prompts stay untouched.
function Add-PassIdentityPrompt {
    param(
        [string]$Prompt,
        [bool]$IsClaudeChild,
        [string]$TicketId,
        [string]$SessionId,
        [string]$AgentIdVar,
        [bool]$HasReservation = $false
    )
    if ($IsClaudeChild -or [string]::IsNullOrWhiteSpace($SessionId) -or [string]::IsNullOrWhiteSpace($AgentIdVar)) {
        return $Prompt
    }
    if (-not [string]::IsNullOrWhiteSpace($Prompt) -and $Prompt.TrimStart().StartsWith('/')) {
        return $Prompt
    }
    $note = if ($HasReservation) {
        "Your ticket lease for $TicketId is already reserved under id $SessionId (exported in $AgentIdVar and SZA_PASS_LEASE). Keep the inherited $AgentIdVar value and do not overwrite or replace it."
    } else {
        "Your session id for $TicketId is $SessionId (exported in $AgentIdVar). Keep the inherited $AgentIdVar value and do not overwrite or replace it."
    }
    if ([string]::IsNullOrWhiteSpace($Prompt)) { return $note }
    $prefix = 'You have no slash commands.'
    if ($Prompt.StartsWith($prefix, [StringComparison]::Ordinal)) {
        $rest = $Prompt.Substring($prefix.Length).TrimStart()
        if ($rest) { return "$prefix $note $rest" }
        return "$prefix $note"
    }
    return "$note $Prompt"
}

# CANONR-0390 (CANONR-0368's rule, for every project): a pass launched on a ticket whose previous pass ended
# `ceiling-hit` is told not to retry the whole ticket. The runner owns this line because a project's own prompt
# template (for example its own spec-all command) never loads the canon skill that carries the rule.
function Get-CeilingSplitLine([string]$TicketId, [string]$PreviousOutcome) {
    if ($PreviousOutcome -cne 'ceiling-hit') { return '' }
    return "The previous pass on $TicketId stopped at the pass ceiling (ceiling-hit). Do not retry the whole ticket in this pass: split the unfinished slices into focused Draft tickets (spec-draft), record the child ids in the parent spec with Blocker: lines, and move the parent to BlockByOtherTask through the status tool; if the parent's own scope is already complete, run its self-audit and close it instead."
}

# A slash prompt keeps its argument clean (words after `/cmd <id>` are read as part of the argument), so the line
# goes to the system prompt there (Test-CeilingSplitInPrompt is $false); any other prompt carries it as text.
function Test-CeilingSplitInPrompt([string]$Prompt) {
    return ([string]::IsNullOrWhiteSpace($Prompt) -or -not $Prompt.TrimStart().StartsWith('/'))
}

function Add-CeilingSplitPrompt([string]$Prompt, [string]$Line) {
    if ([string]::IsNullOrWhiteSpace($Line) -or -not (Test-CeilingSplitInPrompt $Prompt)) { return $Prompt }
    if ([string]::IsNullOrWhiteSpace($Prompt)) { return $Line }
    return "$Prompt $Line"
}

# TASK-FLOW 0.73 section 49 item A (CANONR-0619): brief active launch lane line (<= 320 chars) naming the active
# provider, model, ticket grade, route grade ceiling, and the honest-yield triggers and escalation action.
function Get-PassLaneLine {
    param(
        [string]$Provider = '',
        [string]$Model = '',
        [int]$RouteMax = 100,
        [int]$TicketGrade = 50,
        [int]$AgentCeiling = -1,
        [switch]$GradeInPreamble
    )
    $prov = if ([string]::IsNullOrWhiteSpace($Provider)) { 'default' } else { $Provider.Trim() }
    $mod = if ([string]::IsNullOrWhiteSpace($Model)) { 'CLI default' } else { $Model.Trim() }
    $max = [Math]::Min(100, [Math]::Max(0, $RouteMax))
    $grade = [Math]::Min(100, [Math]::Max(0, $TicketGrade))
    $raiseRule = if ($max -lt 100) {
        "raise **Complexity:** by >=20 and >$max (max 100, never lower)"
    } else {
        "raise **Complexity:** by >=20 (max 100, never lower)"
    }
    $gradeText = if ($GradeInPreamble) { 'grade: see preamble' } else { "grade $grade" }
    return "Active lane: $prov/$mod ($gradeText, ceiling $max). If files or layers exceed it or 2 repairs fail: $raiseRule, set Partial/Broken, say why in ## Last Audit, stop. A missing build/stage/device is RELEASE, not a yield."
}

# CANONR-1264: robot passes of one lane share one system prompt, so the next pass reads it from the prompt cache.
# SZA_PQ_STABLE_PREFIX=0 in the runner's environment restores the arguments used before.
function Test-PassStablePrefix {
    return ($env:SZA_PQ_STABLE_PREFIX -cne '0')
}

function Add-PassStablePrefixFlag([string[]]$ChildArgs, [bool]$HelpLists) {
    $flag = '--exclude-dynamic-system-prompt-sections'
    if (-not (Test-PassStablePrefix) -or -not $HelpLists -or $ChildArgs -ccontains $flag) { return [string[]]$ChildArgs }
    return [string[]](@($ChildArgs) + $flag)
}

# CANONR-1505: Codex starts an MCP server without the pass's own variables, so FileDO could not tell whose messages to
# show and a Codex pass heard nothing. The names (never the values) go to the server's env_vars for this launch only.
# Nothing is added when the config has no filedo server or already lists env_vars for it, or the arguments name them.
function Add-PassCodexMessageIdentity([string[]]$ChildArgs, [string]$ConfigPath = '') {
    if (@($ChildArgs) -match 'mcp_servers\.filedo\.env_vars') { return [string[]]$ChildArgs }
    if (-not $ConfigPath) {
        $codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
        $ConfigPath = Join-Path $codexHome 'config.toml'
    }
    try { $toml = [System.IO.File]::ReadAllText($ConfigPath) } catch { return [string[]]$ChildArgs }
    $section = [regex]::Match($toml, '(?ms)^\s*\[mcp_servers\.filedo\]\s*?$(.*?)(?=^\s*\[|\z)')
    if (-not $section.Success -or $section.Groups[1].Value -match '(?m)^\s*env_vars\s*=') { return [string[]]$ChildArgs }
    return [string[]](@($ChildArgs) + @('--config', "mcp_servers.filedo.env_vars=['SZA_AGENT_ID','SZA_PROJECT_KEY','SZA_PASS_TICKET']"))
}

# The per-ticket words taken out of the system prompt go to the pass preamble (path relative to -Root).
function Add-PassPreambleLane($Pass, [string]$Root, [int]$TicketGrade, [int]$RouteMax) {
    $line = "lane: grade $TicketGrade, ceiling $RouteMax" + [Environment]::NewLine
    Add-SzaFileDoText -Path (Join-Path $Root $Pass.preamble) -Content $line -NoBom
}

function Add-PassLanePrompt([string]$Prompt, [string]$Line) {
    if ([string]::IsNullOrWhiteSpace($Line) -or -not (Test-CeilingSplitInPrompt $Prompt)) { return $Prompt }
    if ([string]::IsNullOrWhiteSpace($Prompt)) { return $Line }
    return "$Prompt $Line"
}

# CANONR-1151: concise stage-milestone and 3-line final summary directive for all unattended providers.
function Get-PassConsoleDirective {
    return 'Emit "[STAGE: Research|Spec|Plan|Implement|Verify|Audit] <why>" at stage boundaries. Final: 3 plain lines (no markdown/tables/file://): "Summary: <what changed & what is new>" | "Checks: <cmd:exit>" | "Next: <only if open/blocked/RELEASE>".'
}

function Add-PassConsolePrompt([string]$Prompt, [string]$Line) {
    if ([string]::IsNullOrWhiteSpace($Line) -or -not (Test-CeilingSplitInPrompt $Prompt)) { return $Prompt }
    if ([string]::IsNullOrWhiteSpace($Prompt)) { return $Line }
    return "$Prompt $Line"
}

# CANONR-1266: a .cmd/.bat launcher is run by cmd, which does not read .NET's \" escape: the quote state flips and a
# '|' or '&' inside an argument becomes syntax. For such a launcher the line is built here - every argument quoted,
# an inner quote doubled (cmd and the program behind the launcher both read it), a newline turned into a space.
function Set-PassChildCommand {
    param([Diagnostics.ProcessStartInfo]$StartInfo, [string]$Path, [string[]]$ChildArgs)
    if ($Path -notmatch '\.(cmd|bat)$') {
        $StartInfo.FileName = $Path
        foreach ($a in $ChildArgs) { $StartInfo.ArgumentList.Add($a) }
        return
    }
    $quoted = foreach ($a in @($Path) + @($ChildArgs)) {
        '"' + (($a -replace '\r\n|\r|\n', ' ') -replace '(\\*)"', '$1$1""' -replace '(\\+)$', '$1$1') + '"'
    }
    $StartInfo.FileName = if ($env:ComSpec) { $env:ComSpec } else { 'cmd.exe' }
    # /s strips exactly the outer pair, so a quoted launcher path with spaces survives.
    $StartInfo.Arguments = '/d /s /c "' + ($quoted -join ' ') + '"'
}

function Get-PassResultSnapshot {
    param(
        [string]$ResultPath = '',
        [string]$ResultSummary = '',
        [int]$ResultFilesCount = -1,
        [string]$LogBody = '',
        [string]$TranscriptPath = '',
        [string]$CommandName = ''
    )
    $cutWord = {
        param([string]$Text, [int]$MaxLen = 180)
        $s = ($Text -replace '\s+', ' ').Trim()
        if ($s.Length -le $MaxLen) { return $s }
        $limit = [Math]::Max(1, $MaxLen - 2)
        $slice = $s.Substring(0, $limit)
        $lastSpace = $slice.LastIndexOf(' ')
        if ($lastSpace -ge [int][Math]::Floor($MaxLen * 0.6)) {
            $slice = $slice.Substring(0, $lastSpace)
        }
        return $slice.TrimEnd(' ', ',', ';', ':', '-', '.') + '..'
    }
    $cleanText = {
        param([string]$Raw)
        if ([string]::IsNullOrWhiteSpace($Raw)) { return @() }
        $text = $Raw -replace '(?s)```.*?```', ''
        $out = [Collections.Generic.List[string]]::new()
        foreach ($ln in ($text -split '\r?\n')) {
            $t = $ln.Trim()
            if (-not $t) { continue }
            if ($t -match '^--- stderr ---$') { break }
            if ($t -match '^(\[muse\]|\[vibe\]|\[tool\]|\[tool failed\])') { continue }
            if ($t -match '^[\|\s:-]+$' -or $t -match '^[-=_]{3,}$') { continue }
            $t = $t -replace '^#{1,6}\s+', ''
            $t = $t -replace '\[([^\]]+)\]\([^\)]+\)', '$1'
            $t = $t -replace '\*\*([^*]+)\*\*', '$1'
            $t = $t -replace '`([^`]+)`', '$1'
            $t = $t -replace '^[-*•]\s+', ''
            $t = ($t -replace '\s+', ' ').Trim()
            if (-not $t -or $t.StartsWith('[STAGE:', [StringComparison]::OrdinalIgnoreCase)) { continue }
            $out.Add($t)
        }
        return [string[]]@($out)
    }

    $resultJsonSummary = $ResultSummary.Trim()
    $changedFiles = if ($ResultFilesCount -ge 0) { $ResultFilesCount } else { 0 }
    if ((-not $resultJsonSummary -or $ResultFilesCount -lt 0) -and $ResultPath -and (Test-SzaFileDoPath -Path $ResultPath -PathType Leaf -DotNet)) {
        try {
            $parsed = Get-SzaFileDoText -Path $ResultPath | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
            if ($parsed -is [Collections.IDictionary]) {
                if (-not $resultJsonSummary -and $parsed.Contains('summary') -and $parsed['summary'] -is [string]) {
                    $resultJsonSummary = $parsed['summary'].Trim()
                }
                if ($ResultFilesCount -lt 0 -and $parsed.Contains('files') -and $parsed['files'] -is [array]) {
                    $changedFiles = @($parsed['files']).Count
                }
            }
        } catch { }
    }

    $rawFinal = ''
    if (-not [string]::IsNullOrWhiteSpace($LogBody)) {
        $stdoutOnly = ($LogBody -split '(?m)^--- stderr ---\r?$', 2)[0]
        $rawFinal = $stdoutOnly.Trim()
    }
    if (-not $rawFinal -and $TranscriptPath -and (Test-SzaFileDoPath -Path $TranscriptPath -PathType Leaf -DotNet)) {
        try {
            $fi = [IO.FileInfo]::new($TranscriptPath)
            $maxBytes = 65536
            $offset = [Math]::Max([long]0, $fi.Length - $maxBytes)
            $fs = [IO.File]::Open($TranscriptPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
            try {
                $null = $fs.Seek($offset, [IO.SeekOrigin]::Begin)
                $buf = [byte[]]::new([int]($fi.Length - $offset))
                $read = $fs.Read($buf, 0, $buf.Length)
            } finally { $fs.Dispose() }
            $chunk = [Text.Encoding]::UTF8.GetString($buf, 0, $read)
            $lines = $chunk -split '\r?\n'
            for ($i = $lines.Count - 1; $i -ge 0; $i--) {
                $ln = $lines[$i].Trim()
                if (-not $ln -or -not $ln.StartsWith('{')) { continue }
                try { $rec = ConvertFrom-Json -InputObject $ln -DateKind String -ErrorAction Stop } catch { continue }
                $typeProp = $rec.PSObject.Properties['type']
                $type = if ($typeProp) { [string]$typeProp.Value } else { '' }
                if ($type -ceq 'PLANNER_RESPONSE') {
                    $cProp = $rec.PSObject.Properties['content']
                    if ($cProp -and $cProp.Value -and ([string]$cProp.Value).Trim()) { $rawFinal = [string]$cProp.Value; break }
                }
                elseif ($type -ceq 'assistant' -and $rec.PSObject.Properties['message'] -and $rec.message) {
                    $mc = $rec.message.content
                    if ($mc -is [string] -and $mc.Trim()) { $rawFinal = $mc; break }
                    $parts = [Collections.Generic.List[string]]::new()
                    foreach ($b in @($mc)) {
                        if ($null -ne $b -and $b.PSObject.Properties['type'] -and [string]$b.type -ceq 'text' -and $b.PSObject.Properties['text'] -and ([string]$b.text).Trim()) {
                            $parts.Add([string]$b.text)
                        }
                    }
                    if ($parts.Count -gt 0) { $rawFinal = $parts -join "`n"; break }
                }
                elseif ($type -ceq 'response_item' -and $rec.PSObject.Properties['payload'] -and $rec.payload -and
                    $rec.payload.PSObject.Properties['type'] -and [string]$rec.payload.type -ceq 'message' -and
                    $rec.payload.PSObject.Properties['role'] -and [string]$rec.payload.role -ceq 'assistant') {
                    $parts = [Collections.Generic.List[string]]::new()
                    foreach ($b in @($rec.payload.content)) {
                        if ($null -ne $b -and $b.PSObject.Properties['text'] -and ([string]$b.text).Trim()) {
                            $parts.Add([string]$b.text)
                        }
                    }
                    if ($parts.Count -gt 0) { $rawFinal = $parts -join "`n"; break }
                }
            }
        } catch { }
    }

    $cleaned = @(& $cleanText $rawFinal)
    # Discard everything before the last explicit Summary:/Done:/Result: so mid-turn chatter never leaks in.
    $lastSummaryIdx = -1
    for ($i = 0; $i -lt $cleaned.Count; $i++) {
        if ($cleaned[$i] -match '^(?i)(?:Summary|Done|Result)\s*:') { $lastSummaryIdx = $i }
    }
    if ($lastSummaryIdx -gt 0) {
        $cleaned = @($cleaned[$lastSummaryIdx..($cleaned.Count - 1)])
    }

    $agentSummary = ''
    $checks = ''
    $next = ''
    $other = [Collections.Generic.List[string]]::new()
    foreach ($ln in $cleaned) {
        if ($ln -match '^(?i)(?:Summary|Done|Result)\s*:\s*(.+)$') {
            $agentSummary = $Matches[1].Trim()
        }
        elseif ($ln -match '^(?i)checks?\s*:\s*(.+)$') {
            $checks = if ($checks) { "$checks | $($Matches[1].Trim())" } else { $Matches[1].Trim() }
        }
        elseif ($ln -match '^(?i)(?:next|open|remaining|blocked)\s*:\s*(.+)$') {
            $next = if ($next) { "$next | $($Matches[1].Trim())" } else { $Matches[1].Trim() }
        }
        elseif ($ln -notmatch '^(?i)(?:Ожидаю|Выполняю|Запускаю|Проверяю|Waiting for|Running |Checking )\b') {
            $other.Add($ln)
        }
    }

    # Prefer the agent's explicit Summary:/Done:/Result: over result.json's terse 1-line fallback.
    $hasExplicit = [bool]($agentSummary -or $checks -or $next)
    $summary = if ($agentSummary) { $agentSummary } elseif ($resultJsonSummary) { $resultJsonSummary } else { '' }
    if (-not $summary -and $other.Count -gt 0) {
        $summary = $other[0]
        $other.RemoveAt(0)
    }

    if ($checks.Length -gt 180) {
        $items = @($checks -split '[;,]' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($items.Count -gt 3) {
            $passCount = @($items | Where-Object { $_ -match '(?i)(?::\s*0\b|\bexit\s+0\b|\bpass(?:ed)?\b|\bok\b)' }).Count
            if ($passCount -ge [int][Math]::Ceiling($items.Count * 0.6)) {
                $rest = $items.Count - 3
                $checks = ((@($items | Select-Object -First 3)) -join '; ') + " (+$rest more PASS)"
            }
        }
    }

    if ($next -match '^(?i)(?:none|нет|n/a|done|closed|-|\(closed\))\s*\.?$') { $next = '' }

    $summaryOut = if ($summary) { & $cutWord $summary 420 } else { '' }
    $checksOut = if ($checks) { & $cutWord $checks 180 } else { '' }
    $nextOut = if ($next) { & $cutWord $next 220 } else { '' }

    $display = [Collections.Generic.List[string]]::new()
    if ($summaryOut) { $display.Add('Summary: ' + $summaryOut) }
    if ($checksOut) { $display.Add('Checks:  ' + $checksOut) }
    if ($nextOut) { $display.Add('Next:    ' + $nextOut) }
    if (-not $hasExplicit) {
        $added = 0
        foreach ($extra in $other) {
            if ($display.Count -ge 4 -or $added -ge 2) { break }
            if ($summary -and $extra -ceq $summary) { continue }
            $display.Add((& $cutWord $extra 180))
            $added++
        }
    }

    return [ordered]@{
        summary      = $summaryOut
        checks       = $checksOut
        next         = $nextOut
        lines        = [string[]]@($display | Select-Object -First 4)
        changedFiles = [int]$changedFiles
    }
}

# TASK-FLOW 0.74 section 50 item D (CANONR-0623): read-only cross-model audit prompt line, stamp verifier, and
# read-only guard. Follows the CANONR-0390 / CANONR-0619 prompt-form safety pattern (plain/file prompts append the
# line; slash prompts keep arguments untouched and carry the line via --append-system-prompt).
function Get-CrossAuditLine {
    param(
        [string]$TicketId = '',
        [string]$ImplAgent = '',
        [string]$ImplModel = '',
        [string]$Trigger = '',
        [int]$Bounce = 0
    )
    $idText = if ([string]::IsNullOrWhiteSpace($TicketId)) { 'this ticket' } else { $TicketId.Trim() }
    $ia = if ([string]::IsNullOrWhiteSpace($ImplAgent)) { 'unknown' } else { $ImplAgent.Trim() }
    $im = if ([string]::IsNullOrWhiteSpace($ImplModel)) { 'unknown' } else { $ImplModel.Trim() }
    $trig = if ([string]::IsNullOrWhiteSpace($Trigger)) { 'grade' } else { $Trigger.Trim() }
    $b = [Math]::Max(0, $Bounce)
    return ("CROSS-MODEL AUDIT (read-only) for $idText (author: $ia/$im, trigger: $trig, bounce: $b). " +
        'Inspect the spec, changed files, and ## Last Audit adversarially; edit ONLY the spec file (## Last Audit and optional **Complexity:** raise) and call update.ps1 (no source, test, or config edits). ' +
        'Clean sign-off: add "**Cross-audit:** PASS | reviewer: <agent>/<model> | author: ' + "$ia/$im" + ' | date: <yy-MM-dd>" inside ## Last Audit, and advance Implemented -> Verified via update.ps1 when zero open RELEASE items and qualifying executed checks exist (otherwise leave current status stamped). ' +
        'Defect bounce-back (contract, functional defect, or missing-proof findings only, never style nitpicks): add findings under "### Cross-model audit (<agent>/<model>, <yy-MM-dd>)" in ## Last Audit and run update.ps1 -Id ' + $idText + ' -Status Partial|Broken -StatusNote "Cross-audit defect: <reason>".')
}

function Add-CrossAuditPrompt([string]$Prompt, [string]$Line) {
    if ([string]::IsNullOrWhiteSpace($Line) -or -not (Test-CeilingSplitInPrompt $Prompt)) { return $Prompt }
    if ([string]::IsNullOrWhiteSpace($Prompt)) { return $Line }
    return "$Prompt $Line"
}

function Get-CrossAuditLastAuditLines {
    param(
        [string]$SpecPath = '',
        [AllowEmptyCollection()][AllowEmptyString()][string[]]$SpecLines
    )
    $lines = @()
    if ($PSBoundParameters.ContainsKey('SpecLines')) {
        $lines = @($SpecLines)
    } elseif ($SpecPath) {
        if (-not (Test-SzaFileDoPath -Path $SpecPath -PathType Leaf -DotNet)) { return [string[]]@() }
        try {
            $lines = @(Get-SzaFileDoTextLines -Path $SpecPath)
        } catch {
            return [string[]]@()
        }
    } else {
        return [string[]]@()
    }

    $inSection = $false
    $sectionLevel = 0
    $fenceChar = ''
    $fenceLen = 0
    $collected = [Collections.Generic.List[string]]::new()
    foreach ($line in $lines) {
        if ($fenceChar) {
            if ($line -match "^\s*$([regex]::Escape($fenceChar)){$fenceLen,}\s*$") {
                $fenceChar = ''
                $fenceLen = 0
            }
            continue
        }
        if ($line -match '^\s*(`{3,}|~{3,})') {
            $fenceChar = $Matches[1].Substring(0, 1)
            $fenceLen = $Matches[1].Length
            continue
        }
        if (-not $inSection) {
            if ($line -match '^\s*(#{2,6})\s+(?:\d+(?:\.\d+)*\.?\s+)?Last\s+Audit\b') {
                $inSection = $true
                $sectionLevel = $Matches[1].Length
            }
            continue
        }
        if ($line -match '^\s*(#{1,6})\s+') {
            if ($Matches[1].Length -le $sectionLevel) { break }
        }
        $collected.Add([string]$line)
    }
    return [string[]]$collected.ToArray()
}

function Test-CrossAuditPassStamp {
    param(
        [string]$SpecPath = '',
        [AllowEmptyCollection()][AllowEmptyString()][string[]]$SpecLines,
        [string]$ImplAgent = '',
        [string]$ImplModel = '',
        [string]$ReviewerAgent = '',
        [string]$ReviewerModel = ''
    )
    $sectionArgs = @{}
    if ($PSBoundParameters.ContainsKey('SpecLines')) { $sectionArgs['SpecLines'] = $SpecLines }
    else { $sectionArgs['SpecPath'] = $SpecPath }
    $lines = @(Get-CrossAuditLastAuditLines @sectionArgs)
    if ($lines.Count -eq 0) { return $false }

    $pattern = '^\s*(?:[-*]\s+)?\*\*Cross-audit:\*\*\s*PASS\s*\|\s*reviewer:\s*(?<reviewerAgent>[^/|\s][^/|]*?)/(?<reviewerModel>[^|]+?)\s*\|\s*author:\s*(?<authorAgent>[^/|\s][^/|]*?)/(?<authorModel>[^|]+?)\s*\|\s*date:\s*(?<date>\d{2}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01]))\s*$'
    $wantIA = if ($null -ne $ImplAgent) { $ImplAgent.Trim() } else { '' }
    $wantIM = if ($null -ne $ImplModel) { $ImplModel.Trim() } else { '' }
    $wantRA = if ($null -ne $ReviewerAgent) { $ReviewerAgent.Trim() } else { '' }
    $wantRM = if ($null -ne $ReviewerModel) { $ReviewerModel.Trim() } else { '' }

    foreach ($line in $lines) {
        if ($line -notmatch $pattern) { continue }
        $rAgent = $Matches['reviewerAgent'].Trim()
        $rModel = $Matches['reviewerModel'].Trim()
        $aAgent = $Matches['authorAgent'].Trim()
        $aModel = $Matches['authorModel'].Trim()
        if (-not $rAgent -or -not $rModel -or -not $aAgent -or -not $aModel) { continue }
        if ([string]::Equals($rAgent, $aAgent, [StringComparison]::OrdinalIgnoreCase) -and
            [string]::Equals($rModel, $aModel, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($wantIA -and -not [string]::Equals($aAgent, $wantIA, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($wantIM -and -not [string]::Equals($aModel, $wantIM, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($wantRA -and -not [string]::Equals($rAgent, $wantRA, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($wantRM -and -not [string]::Equals($rModel, $wantRM, [StringComparison]::OrdinalIgnoreCase)) { continue }
        return $true
    }
    return $false
}

function ConvertTo-CrossAuditRelPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $norm = $Path.Trim().Replace('\', '/')
    while ($norm.StartsWith('./', [StringComparison]::Ordinal)) { $norm = $norm.Substring(2) }
    return $norm.TrimEnd('/')
}

function Get-GitDirtyPaths([string]$RepoRoot) {
    if ([string]::IsNullOrWhiteSpace($RepoRoot) -or -not (Test-SzaFileDoPath -Path $RepoRoot -PathType Container -DotNet)) { return [string[]]@() }
    $proc = $null
    try {
        $psi = [Diagnostics.ProcessStartInfo]::new('git')
        foreach ($arg in @('-C', $RepoRoot, 'status', '--porcelain=v1', '-z', '--untracked-files=all')) {
            $psi.ArgumentList.Add($arg)
        }
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
        $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
        $proc = [Diagnostics.Process]::Start($psi)
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit(15000)) {
            $procName = ''; try { $procName = "$($proc.ProcessName).exe" } catch { }
            $stopped = $false
            if (Test-SzaFunction Stop-SzaFileDoProcess) {
                try { $null = Stop-SzaFileDoProcess -ProcessId $proc.Id -Name $procName -Tree -Force; $stopped = $true } catch { }
            }
            if (-not $stopped) { & taskkill.exe /PID $proc.Id /T /F 2>&1 | Out-Null }
            return [string[]]@()
        }
        [void]$errTask.Result
        if ($proc.ExitCode -ne 0) { return [string[]]@() }
        $raw = [string]$outTask.Result
        if ([string]::IsNullOrEmpty($raw)) { return [string[]]@() }

        $entries = $raw.Split([char]0)
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $paths = [Collections.Generic.List[string]]::new()
        for ($i = 0; $i -lt $entries.Length; $i++) {
            $e = $entries[$i]
            if ($e.Length -lt 4) { continue }
            $code = $e.Substring(0, 2)
            $rel = ConvertTo-CrossAuditRelPath ($e.Substring(3))
            if ($rel -and $seen.Add($rel)) { $paths.Add($rel) }
            if ($code -match '[RC]' -and ($i + 1) -lt $entries.Length) {
                $i++
                $orig = ConvertTo-CrossAuditRelPath $entries[$i]
                if ($orig -and $seen.Add($orig)) { $paths.Add($orig) }
            }
        }
        return [string[]]$paths.ToArray()
    } catch {
        return [string[]]@()
    } finally {
        if ($null -ne $proc) { try { $proc.Dispose() } catch { } }
    }
}

function Test-CrossAuditPathUnderDir([string]$RelPath, [string]$DirPath) {
    if (-not $RelPath -or -not $DirPath) { return $false }
    return ([string]::Equals($RelPath, $DirPath, [StringComparison]::OrdinalIgnoreCase) -or
        $RelPath.StartsWith("$DirPath/", [StringComparison]::OrdinalIgnoreCase))
}

function Test-CrossAuditReadOnlyClean {
    param(
        [string]$ResultPath = '',
        [AllowEmptyCollection()][AllowEmptyString()][string[]]$ResultFiles,
        [AllowEmptyCollection()][AllowEmptyString()][string[]]$GitDirtyBefore = @(),
        [AllowEmptyCollection()][AllowEmptyString()][string[]]$GitDirtyAfter = @(),
        [bool]$Concurrent = $false,
        [string]$SpecFile = '',
        [string]$SpecsDir = '',
        [string]$SpecArchiveDir = '',
        [string[]]$AllowedFiles = @()
    )
    $specsNorm = ConvertTo-CrossAuditRelPath $SpecsDir
    $archNorm = ConvertTo-CrossAuditRelPath $SpecArchiveDir
    $specNorm = ConvertTo-CrossAuditRelPath $SpecFile
    $specLeaf = if ($specNorm) { [IO.Path]::GetFileName($specNorm) } else { '' }
    $allowedSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($af in @($AllowedFiles)) {
        $n = ConvertTo-CrossAuditRelPath ([string]$af)
        if ($n) { [void]$allowedSet.Add($n) }
    }

    $violations = [Collections.Generic.List[string]]::new()
    $seenViolations = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $addViolation = {
        param([string]$Entry)
        if ($Entry -and $seenViolations.Add($Entry)) { $violations.Add($Entry) }
    }

    $hasBadRelPath = {
        param([string]$Raw)
        return ([string]::IsNullOrWhiteSpace($Raw) -or
            $Raw -match '[\x00-\x1f:]' -or
            $Raw -match '^[\\/]|(^|[\\/])\.\.([\\/]|$)')
    }

    $filesToCheck = $null
    if ($PSBoundParameters.ContainsKey('ResultFiles')) {
        $filesToCheck = @($ResultFiles)
    } elseif ($ResultPath -and (Test-SzaFileDoPath -Path $ResultPath -PathType Leaf -DotNet)) {
        try {
            $parsed = Get-SzaFileDoText -Path $ResultPath | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
            if ($parsed -isnot [Collections.IDictionary] -or -not $parsed.Contains('files') -or $parsed['files'] -isnot [array]) {
                & $addViolation 'result.json:<invalid>'
            } else {
                $filesToCheck = @($parsed['files'])
            }
        } catch {
            & $addViolation 'result.json:<invalid>'
        }
    }

    if ($null -ne $filesToCheck) {
        foreach ($item in $filesToCheck) {
            if ($item -isnot [string] -or (& $hasBadRelPath $item)) {
                & $addViolation "result.json:$([string]$item)"
                continue
            }
            $rel = ConvertTo-CrossAuditRelPath $item
            if (-not $rel) {
                & $addViolation "result.json:$item"
                continue
            }
            $ok = $allowedSet.Contains($rel)
            if (-not $ok) {
                if ($specNorm) {
                    $ok = ([string]::Equals($rel, $specNorm, [StringComparison]::OrdinalIgnoreCase) -or
                        ([string]::Equals([IO.Path]::GetFileName($rel), $specLeaf, [StringComparison]::OrdinalIgnoreCase) -and
                            ((Test-CrossAuditPathUnderDir $rel $specsNorm) -or (Test-CrossAuditPathUnderDir $rel $archNorm))))
                } else {
                    $ok = (((Test-CrossAuditPathUnderDir $rel $specsNorm) -or (Test-CrossAuditPathUnderDir $rel $archNorm)) -and
                        $rel.EndsWith('.md', [StringComparison]::OrdinalIgnoreCase))
                }
            }
            if (-not $ok) { & $addViolation "result.json:$rel" }
        }
    }

    if (-not $Concurrent) {
        $beforeSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($b in @($GitDirtyBefore)) {
            $nb = ConvertTo-CrossAuditRelPath ([string]$b)
            if ($nb) { [void]$beforeSet.Add($nb) }
        }
        foreach ($a in @($GitDirtyAfter)) {
            $na = ConvertTo-CrossAuditRelPath ([string]$a)
            if (-not $na -or $beforeSet.Contains($na)) { continue }
            $ok = ($allowedSet.Contains($na) -or
                (Test-CrossAuditPathUnderDir $na $specsNorm) -or
                (Test-CrossAuditPathUnderDir $na $archNorm))
            if (-not $ok) { & $addViolation "git:$na" }
        }
    }

    $vArr = [string[]]$violations.ToArray()
    return [pscustomobject]@{
        Clean      = ($vArr.Length -eq 0)
        Violations = $vArr
        Reason     = $(if ($vArr.Length -eq 0) { '' } else { 'readOnlyViolation: ' + ($vArr -join ', ') })
    }
}

function Clear-PassBookkeeping([string]$Root, $Pass) {
    try {
        $preamble = Join-Path $Root $Pass.preamble
        $directory = [IO.Path]::GetDirectoryName($preamble)
        Remove-SzaFileDoItem -Path $preamble -Permanent -NoUndo
        Remove-SzaFileDoItem -Path (Join-Path $Root $Pass.result) -Permanent -NoUndo
        if ((Test-SzaFileDoPath -Path $directory -PathType Container -DotNet) -and @(Get-SzaFileDoChildItems -Path $directory -IncludeHidden).Count -eq 0) {
            Remove-SzaFileDoItem -Path $directory -Permanent -NoUndo
        }
    } catch {
        Write-Warning "run-spec-queue: could not clear pass files - $($_.Exception.Message)"
    }
}

function Complete-PassBookkeeping([string]$Id, [string]$StatusBefore, $Record, [string]$ResultPath) {
    $status = [string]$Record.status
    if (-not $status -or $status -eq $StatusBefore) { return 0 }

    $devLogs = @()
    $resultInvalid = $false
    if (Test-SzaFileDoPath -Path $ResultPath -PathType Leaf -DotNet) {
        try {
            $result = Get-SzaFileDoText -Path $ResultPath | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
            if ($result -isnot [System.Collections.IDictionary] -or
                $result.summary -isnot [string] -or $result.summary -notmatch '\S' -or $result.summary -match '[\r\n]' -or
                $result.files -isnot [array]) {
                throw 'Expected a single-line summary and an array of repository-relative files.'
            }
            foreach ($file in $result.files) {
                if ($file -isnot [string] -or $file -notmatch '\S' -or
                    $file -match '[\x00-\x1f:]' -or $file -match '^[\\/]|(^|[\\/])\.\.([\\/]|$)') {
                    throw 'Expected a repository-relative file path.'
                }
            }
            $files = @($result.files | ForEach-Object { $_.Replace('\', '/') } | Select-Object -Unique)
            if ($files.Count -gt 0) {
                $description = $result.summary
                if ($files.Count -gt 1) { $description += " [set of $($files.Count): $($files -join ', ')]" }
                $devLogs += @{ file = $files[0]; target = $Id; desc = $description } | ConvertTo-Json -Compress
            }
        } catch {
            Write-Warning "run-spec-queue: invalid result for ${Id}: $($_.Exception.Message)"
            $resultInvalid = $true
        }
    }
    $devLogs += @{ file = [string]$Record.file; target = $Id; desc = "Status moved from $StatusBefore to $status." } | ConvertTo-Json -Compress
    $closeScript = Get-SzaHarnessScript 'spec_catalog/close-and-log.ps1'
    $compactOut = ($env:SZA_PQ_COMPACT -ceq '1') -and ($env:SZA_PQ_VERBOSE -cne '1')
    if ($compactOut) {
        $closeLines = @(& $closeScript -Id $Id -Status $status -PostStatus -DevLogs $devLogs 2>&1)
        if ($LASTEXITCODE -ne 0 -or $resultInvalid) {
            if ($LASTEXITCODE -ne 0 -and $closeLines.Count -gt 0) { $closeLines | Out-Host }
            return 1
        }
        return 0
    }
    & $closeScript -Id $Id -Status $status -PostStatus -DevLogs $devLogs | Out-Host
    if ($LASTEXITCODE -ne 0 -or $resultInvalid) { return 1 }
    return 0
}

# CANONR-0682. Fails open: a snapshot problem is a warning, never a failed pass. A repository whose snapshot takes
# 5 s or more is named in safety-net.json `afterPassOff`; the timer still covers it.
function Save-PassSnapshot([string]$Root, [string]$Id, $Pass) {
    try {
        $portfolio = if ($env:SZA_PORTFOLIO_ROOT) { $env:SZA_PORTFOLIO_ROOT } else { Join-Path $env:USERPROFILE '.sza\portfolio' }
        $config = Get-PqSafetyNetConfig $portfolio
        if (@($config['afterPassOff']) -contains (Split-Path -Leaf $Root)) { return }
        $mark = (Split-Path -Leaf (Split-Path -Parent $Pass.result)) -replace '^pass-', ''
        $label = "$Id-$($mark.Substring(0, [Math]::Min(8, $mark.Length)))"
        $force = (Test-SzaFileDoPath -Path (Join-Path $Root $Pass.result) -PathType Leaf -DotNet)
        $r = New-SzaTreeSnapshot -RepoRoot $Root -Label $label -Force:$force -KeepDays $config['keepDays'] -TimeoutSeconds 60
        if ($r.state -ceq 'failed') { Write-Warning "run-spec-queue: no snapshot after $Id - $($r.message)" }
        elseif ($r.state -ceq 'created' -and -not (($env:SZA_PQ_COMPACT -ceq '1') -and ($env:SZA_PQ_VERBOSE -cne '1'))) { Write-Host "  run-spec-queue: snapshot $($r.ref) ($($r.seconds) s)" -ForegroundColor DarkGray }
    }
    catch { Write-Warning "run-spec-queue: no snapshot after $Id - $($_.Exception.Message)" }
}

# Names the pass's reservation to the lease tool through the child's environment (CANONR-0267): a child that gives
# itself another agent id still holds the ticket of its pass. An inherited value is always dropped.
function Set-PassLeaseVariable($Environment, [string]$Id, $Reservation) {
    [void]$Environment.Remove('SZA_PASS_LEASE')
    if ($Reservation -and $Reservation.session_id) { $Environment['SZA_PASS_LEASE'] = "${Id}:$($Reservation.session_id)" }
}

# Renews the reservation of a running pass. A child with an id of its own posts nothing under the holder's id, so the
# lease of a working pass would read as quiet and a sibling would sweep it. Only an existing own lease is renewed: one
# the child released, or another session holds, is left alone.
function Update-PassLeaseHeartbeat([string]$Id, [string]$LeaseScript, [string]$LeaseDir, $Reservation) {
    if (-not $Reservation -or -not $Reservation.session_id) { return }
    $prior = $env:SZA_PASS_LEASE
    try {
        $leasePath = Join-Path $LeaseDir "$Id.json"
        if (-not (Test-SzaFileDoPath -Path $leasePath)) { return }
        if ([string](Get-SzaFileDoText -Path $leasePath | ConvertFrom-Json).sessionId -ne [string]$Reservation.session_id) { return }
        $env:SZA_PASS_LEASE = "${Id}:$($Reservation.session_id)"
        & $LeaseScript -Verb Claim -Id $Id *> $null
        if ($LASTEXITCODE -ne 0) { Write-Warning "run-spec-queue: could not renew the lease for $Id (exit $LASTEXITCODE)." }
    } catch {
        Write-Warning "run-spec-queue: lease renewal for ${Id} failed - $($_.Exception.Message)"
    } finally {
        $env:SZA_PASS_LEASE = $prior
    }
}

function Release-PassLease([string]$Id, [string]$LeaseScript, $Reservation) {
    if (-not (Test-SzaFileDoPath -Path $LeaseScript)) { return }
    try {
        $releaseArgs = @{ Verb = 'Release'; Id = $Id; Force = $true }
        if ($Reservation.session_id) { $releaseArgs.ExpectedSessionId = [string]$Reservation.session_id }
        if ($Reservation.handoff_path) { $releaseArgs.Handoff = [string]$Reservation.handoff_path }
        & $LeaseScript @releaseArgs *> $null
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "run-spec-queue: could not release the lease for $Id (exit $LASTEXITCODE)."
            return
        }
        # Re-render only when a status write left this lease's marker in the plan.
        $planFile = Get-SzaPath 'releaseQueue'
        if ($planFile -and (Test-SzaFileDoPath -Path $planFile -PathType Leaf -DotNet) -and
            (@(Get-SzaFileDoTextLines -Path $planFile) | Where-Object { $_.StartsWith($Id) -and $_.Contains('[taken') } | Select-Object -First 1)) {
            & pwsh -NoProfile -File (Get-SzaHarnessScript 'spec_catalog/release-queue.ps1') -Reconcile *> $null
            if ($LASTEXITCODE -eq 1) {
                Write-Warning "run-spec-queue: the plan file still shows $Id as taken - run release-queue.ps1 -Reconcile."
            }
        }
    } catch {
        Write-Warning "run-spec-queue: lease cleanup for ${Id} failed - $($_.Exception.Message)"
    }
}
