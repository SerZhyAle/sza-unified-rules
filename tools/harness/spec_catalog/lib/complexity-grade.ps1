# The `**Complexity:**` line of a spec file (TASK-FLOW rule 51, amended in 0.32 by canon ticket S0139).
#
# Dot-sourced, never invoked. Defines functions only, keeps no state and prints nothing. Compatible with
# PowerShell 5.1 and 7+ and safe under Set-StrictMode Latest; the Russian words are written as \u escapes so the
# file reads the same with or without a byte-order mark.
#
#   ConvertFrom-SzaComplexityValue -Value <text after the label>
#       @{ recognised; level; score; grade; numeric; pinned; reason }. A grade is one to three digits at the start,
#       optionally followed by the word `pinned`, and then the end of the value or ` - <reason>`; two or three digits
#       are the grade 0-100 (above 100 is not recognised), one digit d reads as d*10+5. A word is light/medium/hard or
#       its Russian spelling. The level is the band of the grade (0-39 light, 40-69 medium, 70-100 hard); a word reads
#       as the grade 15, 50 or 80. The score is floor(grade/10), at most 9, so legacy input keeps its score.
#       Anything else (`5pinned`, `7-9`, `0/10`, `3 files`, `101`) is not recognised: level '', score -1 and
#       grade -1, never a guess.
#   Get-SzaGradeBand -Grade <0-100>          the level word of a grade
#   Get-SzaComplexityBand -Score <0-9>       the level word of a legacy 0-9 score (kept for callers that pass a score)
#   Get-SzaComplexityWordScore -Level <word> the score a level word reads as (1, 5, 8), or -1
#   Find-SzaComplexityLine -Lines <string[]> @{ index; value } of the line within the first 40 lines, index -1 if none
#   Format-SzaComplexityLine -Score -Reason [-Pinned]   the whole header line
#   Get-SzaParallelFlag -Lines <string[]>    @{ flagged; reason } of the `**Parallel:**` line (S0140)
#   Get-SzaAgentLane -Lines <string[]>       [string[]] of exact agent names from `**Agent:**` (TASK-FLOW 0.108)
#   ConvertTo-SzaAgentLaneList -Value <str>  validates comma-separated agent names and returns deduplicated [string[]]
#   Format-SzaAgentLine -Names <string[]>    `**Agent:** <names>` header line
#   Set-SzaAgentLineInText -Text -Line       @{ changed; text } inserting or replacing `**Agent:**` within first 40 lines

$script:SzaComplexityHeaderWindow = 40

function Get-SzaGradeBand([int]$Grade) {
    if ($Grade -lt 0 -or $Grade -gt 100) { return '' }
    if ($Grade -le 39) { return 'light' }
    if ($Grade -le 69) { return 'medium' }
    return 'hard'
}

function Get-SzaComplexityBand([int]$Score) {
    if ($Score -lt 0 -or $Score -gt 9) { return '' }
    if ($Score -le 3) { return 'light' }
    if ($Score -le 6) { return 'medium' }
    return 'hard'
}

function Get-SzaComplexityWordScore([string]$Level) {
    switch ($Level) {
        'light' { return 1 }
        'medium' { return 5 }
        'hard' { return 8 }
    }
    return -1
}

function ConvertFrom-SzaComplexityValue([string]$Value) {
    $r = [pscustomobject]@{ recognised = $false; level = ''; score = -1; grade = -1; numeric = $false; pinned = $false; reason = '' }
    if ([string]::IsNullOrWhiteSpace($Value)) { return $r }
    $v = $Value.Trim()
    # A grade: one to three digits, an optional `pinned`, then nothing or ` - <reason>`. Anything glued to either
    # is no grade. Two or three digits are the grade 0-100; one digit d reads as d*10+5.
    $m = [regex]::Match($v, '^(?<n>[0-9]{1,3})(?:\s+(?<pin>pinned))?(?<rest>\s+-(?:\s.*)?)?$', 'IgnoreCase')
    if ($m.Success) {
        $digits = $m.Groups['n'].Value
        if ($digits.Length -gt 1) {
            $grade = [int]$digits
            if ($grade -gt 100) { return $r }
        }
        else {
            $grade = [int]$digits * 10 + 5
        }
        $r.recognised = $true
        $r.numeric = $true
        $r.grade = $grade
        $r.score = [Math]::Min(9, [Math]::Floor($grade / 10))
        $r.level = Get-SzaGradeBand $grade
        $r.pinned = $m.Groups['pin'].Success
        $r.reason = ($m.Groups['rest'].Value -replace '^\s*-\s*', '').Trim()
        return $r
    }
    $words = @(
        @{ level = 'light'; grade = 15; pattern = '^(light|\u043B\u0451\u0433\u043A\u0438\u0439|\u043B\u0435\u0433\u043A\u0438\u0439)\b' },
        @{ level = 'medium'; grade = 50; pattern = '^(medium|\u0441\u0440\u0435\u0434\u043D\u0438\u0439)\b' },
        @{ level = 'hard'; grade = 80; pattern = '^(hard|\u0441\u043B\u043E\u0436\u043D\u044B\u0439)\b' }
    )
    foreach ($w in $words) {
        $wm = [regex]::Match($v, $w.pattern + '(?<rest>.*)$', 'IgnoreCase')
        if ($wm.Success) {
            $r.recognised = $true
            $r.level = $w.level
            $r.grade = [int]$w.grade
            $r.score = [Math]::Min(9, [Math]::Floor($r.grade / 10))
            $r.reason = ($wm.Groups['rest'].Value -replace '^\s*-\s*', '').Trim()
            return $r
        }
    }
    return $r
}

function Find-SzaComplexityLine([string[]]$Lines) {
    $n = [Math]::Min(@($Lines).Count, $script:SzaComplexityHeaderWindow)
    for ($i = 0; $i -lt $n; $i++) {
        # The literal prefix first: a ranking asks this of every header line of every ticket (CANONR-1296).
        $line = [string]$Lines[$i]
        if (-not $line.StartsWith('**Complexity:**', [StringComparison]::Ordinal)) { continue }
        $m = [regex]::Match($line, '^\*\*Complexity:\*\*\s*(.+?)\s*$')
        if ($m.Success) { return @{ index = $i; value = $m.Groups[1].Value } }
    }
    return @{ index = -1; value = '' }
}

# The `**Parallel:**` line (S0140): the ticket's work splits into independent parts, written by the pass that plans
# them or by the owner, never by the rater. Present with a reason -> flagged; empty, `no` or `none` -> not flagged.
# Read within the same header window as the grade. @{ flagged; reason }.
function Get-SzaParallelFlag([string[]]$Lines) {
    $n = [Math]::Min(@($Lines).Count, $script:SzaComplexityHeaderWindow)
    for ($i = 0; $i -lt $n; $i++) {
        $m = [regex]::Match([string]$Lines[$i], '^\*\*Parallel:\*\*\s*(.*?)\s*$')
        if ($m.Success) {
            $v = $m.Groups[1].Value
            $off = [string]::IsNullOrWhiteSpace($v) -or [regex]::IsMatch($v, '^(no|none)\b', 'IgnoreCase')
            return @{ flagged = -not $off; reason = ($v -replace '^\s*(yes)?\s*-\s*', '').Trim() }
        }
    }
    return @{ flagged = $false; reason = '' }
}

# The `**Agent:**` line (TASK-FLOW 0.108, CANONR-1607): strict provider-lane list within the header window.
# Strips an optional trailing ` - <reason>`, splits on `,`, trims whitespace, deduplicates in order.
# Empty, `any`, or `none` returns an empty [string[]].
function Get-SzaAgentLane([string[]]$Lines) {
    $n = [Math]::Min(@($Lines).Count, $script:SzaComplexityHeaderWindow)
    for ($i = 0; $i -lt $n; $i++) {
        $line = [string]$Lines[$i]
        if (-not $line.StartsWith('**Agent:**', [StringComparison]::Ordinal)) { continue }
        $m = [regex]::Match($line, '^\*\*Agent:\*\*\s*(.*?)\s*$')
        if (-not $m.Success) { return [string[]]@() }
        $v = ($m.Groups[1].Value -replace '\s+-(?:\s.*)?$', '').Trim()
        if ([string]::IsNullOrWhiteSpace($v) -or [regex]::IsMatch($v, '^(any|none)$', 'IgnoreCase')) {
            return [string[]]@()
        }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $out = [Collections.Generic.List[string]]::new()
        foreach ($part in $v.Split(',')) {
            $name = $part.Trim()
            if (-not $name) { continue }
            if ([regex]::IsMatch($name, '^(any|none)$', 'IgnoreCase')) { continue }
            if ($seen.Add($name)) { [void]$out.Add($name) }
        }
        return [string[]]@($out.ToArray())
    }
    return [string[]]@()
}

function ConvertTo-SzaAgentLaneList([string]$Value) {
    if ([string]::IsNullOrWhiteSpace($Value)) {
        throw [ArgumentException]::new('agent list is empty - expected comma-separated agent name(s)')
    }
    if ($Value -match '[\r\n\x00-\x1f]') {
        throw [ArgumentException]::new('agent list must be a single line without control characters')
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $out = [Collections.Generic.List[string]]::new()
    foreach ($part in $Value.Split(',')) {
        $name = $part.Trim()
        if (-not $name) {
            throw [ArgumentException]::new("invalid agent list '$Value' - empty entry between commas")
        }
        if ([regex]::IsMatch($name, '^(any|none)$', 'IgnoreCase')) {
            throw [ArgumentException]::new("invalid agent name '$name' - pass concrete provider name(s)")
        }
        if ($name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
            throw [ArgumentException]::new("invalid agent name '$name' - expected [A-Za-z0-9][A-Za-z0-9_-]*")
        }
        if ($seen.Add($name)) { [void]$out.Add($name) }
    }
    return [string[]]@($out.ToArray())
}

function Format-SzaAgentLine([string[]]$Names) {
    return ('**Agent:** ' + ($Names -join ', '))
}

function Set-SzaAgentLineInText([string]$Text, [string]$Line) {
    $parts = [Collections.Generic.List[string]]::new([string[]][regex]::Split($Text, '(\r\n|\n)'))
    $lines = [string[]]@(for ($i = 0; $i -lt $parts.Count; $i += 2) { $parts[$i] })
    $limit = [Math]::Min($lines.Count, $script:SzaComplexityHeaderWindow)
    for ($i = 0; $i -lt $limit; $i++) {
        if ($lines[$i].StartsWith('**Agent:**', [StringComparison]::Ordinal)) {
            if ($lines[$i] -ceq $Line) { return @{ changed = $false; text = $Text } }
            $parts[2 * $i] = $Line
            return @{ changed = $true; text = ($parts.ToArray() -join '') }
        }
    }
    $at = -1
    $byName = @{}
    $lastLabel = -1
    for ($i = 0; $i -lt $limit; $i++) {
        $cur = $lines[$i]
        if ($cur -match '^##\s') { break }
        foreach ($name in @('Complexity', 'Created', 'Status')) {
            if (-not $byName.ContainsKey($name) -and $cur -cmatch ('^\*\*' + $name + ':\*\*')) {
                $byName[$name] = $i
            }
        }
        if ($cur -match '^\*\*[^*]+:\*\*') { $lastLabel = $i }
    }
    foreach ($name in @('Complexity', 'Created', 'Status')) {
        if ($byName.ContainsKey($name)) { $at = [int]$byName[$name]; break }
    }
    if ($at -lt 0) { $at = if ($lastLabel -ge 0) { $lastLabel } else { 0 } }
    if ($at -ge ($script:SzaComplexityHeaderWindow - 1)) {
        $idx = 2 * $at
        $nl = if ($idx + 1 -lt $parts.Count) { $parts[$idx + 1] } elseif ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
        $parts.InsertRange($idx, [string[]]@($Line, $nl))
    }
    else {
        $end = 2 * $at + 1
        if ($end -lt $parts.Count) {
            $parts.InsertRange($end + 1, [string[]]@($Line, $parts[$end]))
        }
        else {
            $nl = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
            $parts.AddRange([string[]]@($nl, $Line))
        }
    }
    return @{ changed = $true; text = ($parts.ToArray() -join '') }
}

function Format-SzaComplexityLine([int]$Score, [string]$Reason, [switch]$Pinned) {
    $text = ([string]$Reason -replace '[\r\n\t]+', ' ').Trim()
    if (-not $text) { $text = 'no reason given' }
    $pin = if ($Pinned) { ' pinned' } else { '' }
    return ('**Complexity:** {0}{1} - {2}' -f $Score, $pin, $text)
}
