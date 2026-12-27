# Shared resolver for a spec's DIRECTIONAL blocker links.
#
# Dot-sourced, never invoked: this file sets no preferences, holds no mutable state and
# knows nothing about the catalog journal, so a consumer inherits only these functions.
# That is the point of it being separate from `_lib.ps1` - `preview.ps1` sits on the
# `/spec-next` hot path and cannot afford `_lib.ps1`'s `Set-StrictMode -Version Latest`,
# under which its own `$rec.statusNote` read throws on any record without a note (S1621).
#
# Consumers: `preview.ps1` (the auto-skip verdict) and `check-block-note.ps1` (the closing
# gate on entry into BlockByOtherTask, S2581). One resolution, one answer: the gate refuses
# exactly what the picker would later call `blocker-unresolvable`, rather than holding a
# second opinion about it. Before S2581 only the picker knew, and it said so silently and
# late - S1126 sat unselectable for two weeks with its diagnosis reaching nobody.
#
# Compatible with PowerShell 5.1 and 7+, and safe to load under Set-StrictMode Latest.

function Get-DependsOnValue {
    # The text of the spec's `**Depends on:**` line, or $null when the spec has none (TASK-FLOW rule 9:
    # "a line"). The line runs on through wrapped continuation lines and stops at a blank line, a heading,
    # another bold field, a list item, a table row or a quote. When the label line itself is empty, the
    # list directly under it (blank lines allowed between) is the value - the one multi-line shape found on
    # disk (FastMediaSorter S0296).
    #
    # Until 2026-11-13 the capture ran to the next line STARTING with `**` or the next `## ` heading, so it
    # swallowed a `### 3.3` block's `Related tickets` bullet (OneClickRunner T0031 read T0025 and T0028 as
    # blockers and the picker skipped it as blocker-not-verified), a `- **Blocks/Enables:**` line and
    # "no longer a blocker" neighbour bullets - the S1482 inversion again. Measured over every registered
    # repository: 6260 files carry the label, 21 read differently, and every spec among them reads right now.
    param([string] $Text)
    if (-not $Text) { return $null }
    $line = [regex]::Match($Text, '(?m)\*\*Depends on:\*\*[ \t]*(?<v>[^\r\n]*(?:\r?\n(?![ \t]*(?:\r?$|#|\*\*|[-*+][ \t]|\||>))[^\r\n]*)*)')
    if (-not $line.Success) { return $null }
    $value = $line.Groups['v'].Value
    if ($value.Trim()) { return $value }
    $list = [regex]::Match($Text, '(?m)\*\*Depends on:\*\*[ \t]*\r?\n(?:[ \t]*\r?\n)*(?<v>(?:[ \t]*[-*+][ \t][^\r\n]*(?:\r?\n|$))+)')
    if ($list.Success) { return $list.Groups['v'].Value }
    return ''
}

function Get-BlockerListPattern {
    # The id list that may follow one token (TASK-FLOW rule 9): ids, bare or `<repoKey>:<id>`, separated by a comma,
    # `;`, `+`, `&`, `and` or blanks; only a comma-like separator may wrap to the next line. Any other word or sign
    # ends the list. Until CANONR-0525 one token gave one id, so `Blocker: A, B` released the ticket on A alone.
    $item = '(?:[A-Za-z][A-Za-z0-9-]*:)?[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*'
    $sep = '\**(?:[ \t]*(?:[,;+&]|\band\b)[ \t]*(?:\r?\n[ \t]*)?|[ \t]+)\**'
    return $item + '(?:' + $sep + $item + ')*'
}

function Get-BlockerTokenItems {
    # Every id of every `Blocker:` / `Блокер:` token in the text, as @{ Key; Id } (Key is '' for a local id). A token
    # right after a backtick or an angle bracket is an example in prose, never a claim.
    param([string] $Text)
    if (-not $Text) { return }
    $token = '(?i)(?<![`<])(?:Blocker|Блокер)\s*:\s*\**\s*(?<list>' + (Get-BlockerListPattern) + ')'
    $one = '(?<![A-Za-z0-9_:-])(?:(?<k>[A-Za-z][A-Za-z0-9-]*):)?(?<i>[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)'
    foreach ($m in [regex]::Matches($Text, $token)) {
        foreach ($i in [regex]::Matches($m.Groups['list'].Value, $one)) {
            @{ Key = $i.Groups['k'].Value.ToLowerInvariant(); Id = $i.Groups['i'].Value }
        }
    }
}

function Get-BlockerLinks {
    # Resolve the ids this spec is BLOCKED BY. Only sources whose FORM states the direction,
    # because "related to" is not "blocked by" (S1482). Two of them, read together: a
    # `**Depends on:**` line, and every explicit `Blocker:` / `Блокер:` token in the `## 10.`
    # section and in the catalog record's statusNote (the contract puts no section limit on the
    # local token - that narrowing is a recorded exception, S0083).
    #
    # Section 10 is deliberately NOT scraped for bare ids. Its heading is "Связи с другими
    # спеками" and it lists consumers, successors and neighbours next to blockers: 98 spec files
    # yield ids there against 15 with a real Depends-on line, so the scrape made a producer look
    # blocked by its own consumers. Direction is not recoverable from that prose either - of the
    # 20 section-10 lines containing "блокир", most use it to DENY a dependency ("не блокирует",
    # "блокирующей зависимости нет", "зависимость снята"), so a keyword filter would invert the
    # arrow exactly where the author took care to say there is none.
    #
    # The token source is S1073's, promoted ahead of the section body and widened: `Matches` not
    # `Match`, so a ticket recording two blockers no longer loses the second, and the same token
    # is honoured in the spec file as well as in the note. Only that token, never every Sxxxx
    # around it: S0426-S0429 each mention two ids (".. Blocker: S0404" plus a passing "for S0429,
    # external OAuth/CASA cost"), so scraping all of them names a sibling as a blocker - the right
    # verdict for the wrong reason.
    #
    # Returns the ids as a plain array, unrolled by the pipeline; a caller that needs a
    # guaranteed collection wraps the call in @(). No `return ,$array` here - that layer
    # survives a pipeline and reaches Where-Object as one object (S2420).
    param(
        [string] $SpecText,
        [string] $StatusNote,
        # Excluded from the result: a spec naming its own id in section 10 is describing
        # itself, and a ticket blocked by itself would deadlock the picker.
        [string] $SelfId,
        # Optional regex fragment matching this repository's ticket ids (without ^ / $ anchors).
        # Multi-repository callers (portfolio/lib/inbox.ps1) pass each project's own fragment so they
        # share this exact resolution without touching the single-project profile cache.
        [string] $TicketIdFragment
    )

    $text = if ($null -ne $SpecText) { [string]$SpecText } else { '' }
    $note = if ($null -ne $StatusNote) { [string]$StatusNote } else { '' }
    # CANONR-1296: most specs name no blocker at all, and both sources need one of these words - the ranking asks
    # this of every open spec, so say "none" before the regexes run.
    $named = $false
    foreach ($source in $text, $note) {
        if ($source.IndexOf('**Depends on:**', [StringComparison]::Ordinal) -ge 0 -or
            $source.IndexOf('blocker', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            $source.IndexOf('блокер', [StringComparison]::OrdinalIgnoreCase) -ge 0) { $named = $true; break }
    }
    if (-not $named) { return }
    $fragment = if ($TicketIdFragment) { $TicketIdFragment } else { Get-SzaTicketIdFragment }

    # The two sources are a UNION (TASK-FLOW rule 9: "a line `**Depends on:**` or a token `Blocker: <id>`"). Until
    # S0083 the line replaced the tokens, so a spec whose line named no id silenced the tokens of its note and could
    # be released early on the id of the line alone.
    $ids = @()
    $depValue = Get-DependsOnValue -Text $text
    if ($null -ne $depValue) {
        $ids += @([regex]::Matches($depValue, ('\b' + $fragment + '\b')) | ForEach-Object { $_.Value })
    }
    $tokenText = $note
    $sec10Match = [regex]::Match($text, '(?ms)^##\s+10\.[^\n]*\n(.+?)(?:\r?\n##\s|\z)')
    if ($sec10Match.Success) { $tokenText = $sec10Match.Groups[1].Value + "`n" + $tokenText }
    $ids += @(Get-BlockerTokenItems $tokenText | Where-Object { -not $_.Key -and $_.Id -match ('^' + $fragment + '$') } |
        ForEach-Object { $_.Id })

    $ids = @($ids | Sort-Object -Unique)
    if ($SelfId) { $ids = @($ids | Where-Object { $_ -ne $SelfId }) }
    return $ids
}

function Get-QualifiedBlockerLinks {
    # Resolve cross-repository directional blockers written as `Blocker: <repoKey>:<id>` (or
    # `Блокер: <repoKey>:<id>`) in the spec file or the catalog record's statusNote (TASK-FLOW
    # rule 52, S0042). Kept separate from Get-BlockerLinks so a local-id reader never mistakes
    # `<id>` for a local ticket id.
    param(
        [string] $SpecText,
        [string] $StatusNote
    )

    $text = if ($null -ne $SpecText) { [string]$SpecText } else { '' }
    $note = if ($null -ne $StatusNote) { [string]$StatusNote } else { '' }

    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $pairs = [System.Collections.Generic.List[string]]::new()
    foreach ($source in @($text, $note)) {
        foreach ($item in @(Get-BlockerTokenItems $source)) {
            if (-not $item.Key) { continue }
            $pair = $item.Key + ':' + $item.Id
            if ($seen.Add($pair)) { [void]$pairs.Add($pair) }
        }
    }
    return @($pairs.ToArray())
}
