# TASK-FLOW rule 7 question blocks are shared by quiz discovery and the status writer.
$script:QuizEntryPattern = '<!-- BlockQuestions entered: (\d{4}-\d{2}-\d{2}) -->'

function ConvertTo-QuizFlatText([string] $Text) {
    return [regex]::Replace([string]$Text, '\s+', ' ').Trim()
}

function Get-QuizQuestionBlocks {
    param([string[]] $Lines)

    $heading = [regex]'^### Questions \((v\d+), (\d{4}-\d{2}-\d{2})\)(.*)$'   # '### Questions (v1, 2026-11-12)'
    $edge = [regex]'^(#{1,3}(\s|$))'                                        # a heading of level 3 or above ends it
    $qText = [regex]'^-\s+Q:\s*(.+?)\s*$'                                   # '- Q: <question>?'
    $qMalformed = [regex]'(?-i)^\s*(?:(?:\d+[.)]|[-*+])\s+)?(?:\*\*)?Q:(?:\*\*)?\s*\S'
    $doText = [regex]'^-\s+DO:\s*(.+?)\s*$'
    $approveText = [regex]'^-\s+APPROVE:\s*(.+?)\s*$'

    $open = $null
    foreach ($line in $lines) {
        $m = $heading.Match($line)
        if ($m.Success) {
            $open = [pscustomobject]@{
                version = $m.Groups[1].Value
                date = $m.Groups[2].Value
                answered = [regex]::Match($m.Groups[3].Value, '^\s+- answered (\d{4}-\d{2}-\d{2})\s*$').Groups[1].Value
                questions = [Collections.Generic.List[string]]::new()
                malformedQuestions = [Collections.Generic.List[string]]::new()
                actions = [Collections.Generic.List[string]]::new()
                approvals = [Collections.Generic.List[string]]::new()
            }
            $open
            continue
        }
        if ($null -ne $open -and $edge.IsMatch($line)) { $open = $null; continue }
        if ($null -eq $open) { continue }
        $q = $qText.Match($line)
        if ($q.Success) { $open.questions.Add($q.Groups[1].Value) }
        elseif ($qMalformed.IsMatch($line)) { $open.malformedQuestions.Add($line.Trim()) }
        $action = $doText.Match($line)
        if ($action.Success) { $open.actions.Add($action.Groups[1].Value) }
        $approval = $approveText.Match($line)
        if ($approval.Success) { $open.approvals.Add($approval.Groups[1].Value) }
    }
}

function Get-QuizNoteQuestions([string] $Note) {
    foreach ($match in [regex]::Matches($Note, '(?<![A-Za-z0-9])Q:\s*([^?]*\?)')) {
        ConvertTo-QuizFlatText $match.Groups[1].Value
    }
}

function Get-QuizNoteActions([string] $Note) {
    $flat = ConvertTo-QuizFlatText $Note
    if (-not $flat) { return }
    foreach ($match in [regex]::Matches($flat, '(?-i)(?<![A-Za-z0-9])DO:\s*(.+?)(?=(?:\s*;\s*|\s+)(?:APPROVE|DO|Q):\s*|$)')) {
        $val = (ConvertTo-QuizFlatText $match.Groups[1].Value).TrimEnd(';', ' ')
        if ($val) { $val }
    }
}

function Get-QuizNoteApprovals([string] $Note) {
    $flat = ConvertTo-QuizFlatText $Note
    if (-not $flat) { return }
    foreach ($match in [regex]::Matches($flat, '(?-i)(?<![A-Za-z0-9])APPROVE:\s*(.+?)(?=(?:\s*;\s*|\s+)(?:APPROVE|DO|Q):\s*|$)')) {
        $val = (ConvertTo-QuizFlatText $match.Groups[1].Value).TrimEnd(';', ' ')
        if ($val) { $val }
    }
}

function Format-DraftApprovalSummary([string] $Summary, [string] $FallbackSlug) {
    $clean = ConvertTo-QuizFlatText $Summary
    if ($clean -cmatch '^APPROVE:\s*(.+)$') { $clean = ConvertTo-QuizFlatText $Matches[1] }
    if ([string]::IsNullOrWhiteSpace($clean)) { $clean = ConvertTo-QuizFlatText $FallbackSlug }
    return $clean
}

function Set-DraftApprovalBody {
    param(
        [Parameter(Mandatory)][string] $Body,
        [Parameter(Mandatory)][string] $Summary,
        [Parameter(Mandatory)][string] $Note,
        [Parameter(Mandatory)][string] $Today,
        [Parameter(Mandatory)][string] $Newline
    )
    $statusRx = [regex]::new('^\*\*Status:\*\*[^\r\n]*', [System.Text.RegularExpressions.RegexOptions]::Multiline)
    $statusBlock = "**Status:** BlockQuestions${Newline}**Status note:** ${Note}${Newline}<!-- BlockQuestions entered: $Today -->"
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $statusBlock }.GetNewClosure()
    $out = $statusRx.Replace($Body, $evaluator, 1)

    $ownerMatch = [regex]::Match($out, '(?mi)^(?<hashes>#{2,4})\s+(?:\d+(?:\.\d+)*\.?\s+)?Owner inputs[^\r\n]*')
    $bullet = "- **APPROVE:** $Summary"
    if (-not $ownerMatch.Success) {
        return ($out.TrimEnd("`r", "`n") + "${Newline}${Newline}### 3.3 Owner inputs (Approval gate)${Newline}${Newline}- **Related tickets:** none${Newline}${bullet}${Newline}")
    }
    $ownerLevel = $ownerMatch.Groups['hashes'].Value.Length
    $afterHeaderIdx = $ownerMatch.Index + $ownerMatch.Length
    $nextHeading = $null
    foreach ($hm in [regex]::Matches($out.Substring($afterHeaderIdx), '(?m)^(#{1,6})\s+')) {
        if ($hm.Groups[1].Value.Length -le $ownerLevel) {
            $nextHeading = $afterHeaderIdx + $hm.Index
            break
        }
    }
    if ($null -eq $nextHeading) {
        return ($out.TrimEnd("`r", "`n") + "${Newline}${bullet}${Newline}")
    }
    $before = $out.Substring(0, $nextHeading).TrimEnd("`r", "`n")
    $after = $out.Substring($nextHeading).TrimStart("`r", "`n")
    return ($before + "${Newline}${bullet}${Newline}${Newline}" + $after)
}

function Get-QuizDecisionBlocks {
    param([string[]] $Lines)

    $heading = [regex]'^### Quiz decisions \((\d{4}-\d{2}-\d{2})(?:[^)]*)\)\s*$'
    $edge = [regex]'^(#{1,3}(\s|$))'
    $entryRx = [regex]'^\s*-\s+(.+?)\s*->\s*(.+?)\s*$'

    $open = $null
    foreach ($line in $Lines) {
        $m = $heading.Match($line)
        if ($m.Success) {
            $open = [pscustomobject]@{
                date = $m.Groups[1].Value
                entries = [Collections.Generic.List[object]]::new()
            }
            $open
            continue
        }
        if ($null -ne $open -and $edge.IsMatch($line)) { $open = $null; continue }
        if ($null -eq $open) { continue }
        $e = $entryRx.Match($line)
        if ($e.Success) {
            $open.entries.Add([pscustomobject]@{
                subject = $e.Groups[1].Value.Trim()
                answer = $e.Groups[2].Value.Trim()
            })
        }
    }
}

function Get-QuizDeferredActions {
    param([string[]] $Lines, [string] $EntryDay, [hashtable] $CompletedWithResultDate)

    $blocks = @(Get-QuizDecisionBlocks -Lines $Lines)
    if ($blocks.Count -eq 0) { return }
    $maxDate = ($blocks | ForEach-Object { $_.date } | Sort-Object | Select-Object -Last 1)
    if ($EntryDay -and $maxDate -lt $EntryDay) { return }

    $deferRx = '(?i)\b(?:in\s+(?:the\s+same|an?|the\s+next|a\s+later)\s+attended\s+(?:run|sitting|session)|(?:next|later)\s+attended\s+(?:run|sitting|session)|agent\s+(?:will\s+do|does)\s+(?:it|them|this)\s+in\s+(?:the\s+same|an?|the\s+next|a\s+later)\s+attended\b|deferred\s+to\s+(?:an?|the\s+next|a\s+later)\s+attended\b)'
    foreach ($block in $blocks) {
        if ($block.date -cne $maxDate) { continue }
        foreach ($entry in $block.entries) {
            $isAction = ($entry.subject -cmatch '^(?:\*\*)?DO:(?:\*\*)?\s*') -or ($entry.subject -cnotmatch '^Q:\s*' -and -not $entry.subject.TrimEnd().EndsWith('?'))
            if (-not $isAction) { continue }
            if ($entry.answer -notmatch $deferRx) { continue }
            $clean = ConvertTo-QuizFlatText ($entry.subject -creplace '^(?:\*\*)?DO:(?:\*\*)?\s*', '')
            $subKey = Get-QuizShareKey $clean @()
            if ($null -ne $CompletedWithResultDate -and $CompletedWithResultDate.ContainsKey($subKey) -and $CompletedWithResultDate[$subKey] -ge $block.date) { continue }
            $clean
        }
    }
}

function Get-QuizEntryDay([string] $Updated, [string[]] $Lines) {
    foreach ($line in $Lines) {
        if ($line -match "^$script:QuizEntryPattern$") { return $Matches[1] }
        if ($line -match '^##\s') { break }
    }
    # Legacy specs have no entry marker. Their ledger's last update is the existing quiz fallback.
    return [regex]::Match($Updated, '\d{4}-\d{2}-\d{2}').Value
}

function Get-QuizNewestOpenBlock($Blocks) {
    return ($Blocks | Where-Object { -not $_.answered } | Sort-Object -Property date -Stable | Select-Object -Last 1)
}

function Get-QuizBlockStaleReason($Block, [string]$Note, [string]$EntryDay) {
    if ($EntryDay -and $Block.date -lt $EntryDay) { return "dated $($Block.date), older than the block entry $EntryDay" }
    $flat = @($Block.questions | ForEach-Object { ConvertTo-QuizFlatText $_ })
    foreach ($question in (Get-QuizNoteQuestions $Note)) {
        if ($flat -cnotcontains $question) { return "missing the note's Q: '$question'" }
    }
}

# The comparison key of one question or owner action across tickets: ticket ids (bare, <key>:<id> or <id>_<slug>)
# become one word, so two tickets that name only themselves differently read the same. The prefixes come from the
# ledgers read, never from this file. Markdown emphasis, letter case, run-on white space and a final full stop do
# not count.
function Get-QuizShareKey([string] $Text, [string[]] $IdPrefixes) {
    $flat = $Text -replace '[`*]', ''
    if ($IdPrefixes) {
        $any = @($IdPrefixes | Sort-Object -Property Length -Descending | ForEach-Object { [regex]::Escape($_) }) -join '|'
        $flat = $flat -replace "(?<![A-Za-z0-9])(?:[a-z][a-z0-9_-]*:)?(?:$any)\d{3,}(?:_[a-z0-9-]+)?(?![A-Za-z0-9])", '<id>'
    }
    return (ConvertTo-QuizFlatText $flat).TrimEnd('.', ' ').ToLowerInvariant()
}

function Get-OpenQuizItemSources {
    param([string] $Note, [string] $Updated, [string[]] $Lines, [switch]$IncludeCurrentBlock)

    $day = Get-QuizEntryDay $Updated $Lines
    $answered = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $blocks = @(Get-QuizQuestionBlocks -Lines $Lines)
    foreach ($block in $blocks) {
        if ($block.version -cne 'v1' -or -not $block.answered -or $block.date -lt $day -or $block.answered -lt $day) { continue }
        foreach ($question in $block.questions) {
            [void]$answered.Add((ConvertTo-QuizFlatText $question))
        }
    }
    # A recorded quiz decision settles its question even while the block stays open for other items (a DO:, an APPROVE:).
    $decidedOn = @{}
    foreach ($decisions in @(Get-QuizDecisionBlocks -Lines $Lines)) {
        if ($day -and $decisions.date -lt $day) { continue }
        foreach ($entry in $decisions.entries) {
            if ($entry.subject -cnotmatch '^Q:\s*' -and ($entry.subject -cmatch '^(?:\*\*)?DO:' -or -not $entry.subject.TrimEnd().EndsWith('?'))) { continue }
            $key = Get-QuizShareKey ($entry.subject -creplace '^Q:\s*', '') @()
            if (-not $decidedOn.ContainsKey($key) -or $decisions.date -gt $decidedOn[$key]) { $decidedOn[$key] = $decisions.date }
        }
    }
    $noteQuestions = [Collections.Generic.List[string]]::new()
    foreach ($question in (Get-QuizNoteQuestions $Note)) {
        if (-not $answered.Contains($question) -and -not $decidedOn.ContainsKey((Get-QuizShareKey $question @()))) { $noteQuestions.Add($question) }
    }

    $ownerLevel = 0
    $freshAction = $false
    $completedActions = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $completedActionKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $completedWithResultDate = @{}
    $ownerActions = [Collections.Generic.List[string]]::new()
    $freshApproval = $false
    $completedApprovals = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $completedApprovalKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $ownerApprovals = [Collections.Generic.List[string]]::new()
    foreach ($line in $Lines) {
        if ($line -match '^(#{1,6})\s+') {
            if ($Matches[1].Length -le $ownerLevel) { $ownerLevel = 0 }
            if ($line -match '^(#{2,4})\s+(?:\d+(?:\.\d+)*\.?\s+)?Owner inputs\b') {
                $ownerLevel = $Matches[1].Length
            }
        }
        if (-not $ownerLevel) { continue }
        if ($line -cmatch '^\s*-\s+\*\*APPROVE:\*\*\s*(.*?)\s*$') {
            $approval = $Matches[1]
            if ($approval -cmatch '^(.*?) - approved (\d{4}-\d{2}-\d{2})(?::(.*))?$') {
                $appText = ConvertTo-QuizFlatText $Matches[1]
                $appDate = $Matches[2]
                $appKey = Get-QuizShareKey $appText @()
                if ($appDate -ge $day) {
                    $freshApproval = $true
                    [void]$completedApprovals.Add($appText)
                    [void]$completedApprovalKeys.Add($appKey)
                }
            }
            else { $ownerApprovals.Add($approval) }
            continue
        }
        if ($line -cnotmatch '^\s*-\s+\*\*DO:\*\*\s*(.*?)\s*$') { continue }
        $action = $Matches[1]
        if ($action -cmatch '^(.*?) - (?:done|dropped) (\d{4}-\d{2}-\d{2})(?::(.*))?$') {
            $actText = ConvertTo-QuizFlatText $Matches[1]
            $markDate = $Matches[2]
            $resultText = if ($Matches[3]) { $Matches[3].Trim() } else { '' }
            $actKey = Get-QuizShareKey $actText @()
            if (-not [string]::IsNullOrWhiteSpace($resultText)) {
                if (-not $completedWithResultDate.ContainsKey($actKey) -or $markDate -gt $completedWithResultDate[$actKey]) {
                    $completedWithResultDate[$actKey] = $markDate
                }
            }
            if ($markDate -ge $day) {
                $freshAction = $true
                [void]$completedActions.Add($actText)
                [void]$completedActionKeys.Add($actKey)
            }
        }
        else { $ownerActions.Add($action) }
    }

    $noteActions = [Collections.Generic.List[string]]::new()
    foreach ($action in (Get-QuizNoteActions $Note)) {
        $flat = ConvertTo-QuizFlatText $action
        $key = Get-QuizShareKey $flat @()
        $completed = if ($IncludeCurrentBlock) { $completedActions.Contains($flat) -or $completedActionKeys.Contains($key) } else { $freshAction }
        if (-not $completed) { $noteActions.Add($action) }
    }

    $noteApprovals = [Collections.Generic.List[string]]::new()
    foreach ($approval in (Get-QuizNoteApprovals $Note)) {
        $flat = ConvertTo-QuizFlatText $approval
        $key = Get-QuizShareKey $flat @()
        $completed = if ($IncludeCurrentBlock) { $completedApprovals.Contains($flat) -or $completedApprovalKeys.Contains($key) } else { $freshApproval }
        if (-not $completed) { $noteApprovals.Add($approval) }
    }

    $deferredActions = @(Get-QuizDeferredActions -Lines $Lines -EntryDay $day -CompletedWithResultDate $completedWithResultDate)

    $blockQuestions = [Collections.Generic.List[string]]::new()
    $blockActions = [Collections.Generic.List[string]]::new()
    $blockApprovals = [Collections.Generic.List[string]]::new()
    if ($IncludeCurrentBlock) {
        $current = Get-QuizNewestOpenBlock $blocks
        if ($null -ne $current -and $current.version -ceq 'v1' -and -not (Get-QuizBlockStaleReason $current $Note $day)) {
            foreach ($question in $current.questions) {
                $key = Get-QuizShareKey (ConvertTo-QuizFlatText $question) @()
                if (-not $decidedOn.ContainsKey($key) -or $decidedOn[$key] -lt $current.date) { $blockQuestions.Add($question) }
            }
            foreach ($action in $current.actions) {
                $flat = ConvertTo-QuizFlatText $action
                if (-not $completedActions.Contains($flat) -and -not $completedActionKeys.Contains((Get-QuizShareKey $flat @()))) {
                    $blockActions.Add($action)
                }
            }
            foreach ($approval in $current.approvals) {
                $flat = ConvertTo-QuizFlatText $approval
                if (-not $completedApprovals.Contains($flat) -and -not $completedApprovalKeys.Contains((Get-QuizShareKey $flat @()))) {
                    $blockApprovals.Add($approval)
                }
            }
        }
    }

    return [ordered]@{
        noteQuestions   = @($noteQuestions)
        blockQuestions  = @($blockQuestions)
        noteActions     = @($noteActions)
        ownerActions    = @($ownerActions)
        blockActions    = @($blockActions)
        deferredActions = @($deferredActions)
        noteApprovals   = @($noteApprovals)
        ownerApprovals  = @($ownerApprovals)
        blockApprovals  = @($blockApprovals)
    }
}

function Get-OpenQuizItems {
    param([string] $Note, [string] $Updated, [string[]] $Lines, [switch]$IncludeCurrentBlock)

    $src = Get-OpenQuizItemSources -Note $Note -Updated $Updated -Lines $Lines -IncludeCurrentBlock:$IncludeCurrentBlock
    foreach ($q in $src.noteQuestions) { "Q: $q" }
    foreach ($a in $src.ownerActions) { "DO: $a" }
    foreach ($a in $src.noteActions) { "DO: $a (requires a current done or dropped mark in Owner inputs)" }
    foreach ($a in $src.deferredActions) { "DO: $a (deferred to a later attended run; execute and mark done or dropped with a result in Owner inputs)" }
    foreach ($ap in $src.ownerApprovals) {
        if ($ap -cmatch ' - (?:dropped|done) \d{4}-\d{2}-\d{2}') {
            "APPROVE: $ap (dropped/done is not an approval mark; use ' - approved <yyyy-MM-dd>' in Owner inputs, or archive with 'not needed: <why>')"
        }
        else { "APPROVE: $ap" }
    }
    foreach ($ap in $src.noteApprovals) { "APPROVE: $ap (requires a current ' - approved <yyyy-MM-dd>' mark in Owner inputs, or archive with 'not needed: <why>')" }
    if ($IncludeCurrentBlock) {
        foreach ($q in $src.blockQuestions) { "Q: $q" }
        foreach ($a in $src.blockActions) { "DO: $a" }
        foreach ($ap in $src.blockApprovals) { "APPROVE: $ap" }
    }
}
