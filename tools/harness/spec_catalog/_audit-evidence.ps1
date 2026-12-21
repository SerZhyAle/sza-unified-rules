# What a `## Last Audit` block must hold before a ticket may enter Implemented, BlockNeedUserTest, or Verified
# (TASK-FLOW 0.48 section 24; TASK-FLOW 0.72 section 48 items A and B).
# Read by check-audit-recorded.ps1 (the gate) and list-thin-verified.ps1 (the report), so the two cannot disagree.
# Dot-source; the functions judge lines and touch no file.

# An executed-check line: a command between backticks and, after the closing backtick, `exit 0` on the same line -
# also spelled `exit code 0`, `exit: 0`, `exit=0`, any letter case. An unticked list item is a check still to run.
$script:SzaExecutedCheckPattern = '(?i)^(?!\s*(?:(?:\d+\.|[-*+])\s+)?\[ \])[^`]*`([^`]+)`.*?\bexit(?:\s+code)?\s*[:=]?\s*0\b'

# A line that opens a release item: RELEASE in capitals first on the line, after an optional list marker, check box
# and bold mark. A line that reads only `RELEASE: none` or `RELEASE - 0` says there is none. RELEASE_QUEUE.md and
# RELEASE-LEDGER are names, not items.
$script:SzaReleaseItemPattern = '^\s*(?:(?:\d+\.|[-*+])\s+)?(?:\[[ xX]\]\s*)?(?:\*\*)?RELEASE(?![\w-])(?!(?i:\s*(?:\*\*)?\s*[:-]\s*(?:\*\*)?\s*(?:none|0)\s*\.?\s*$))'

# The tallies of the block's `**Counts:**` line.
$script:SzaReleaseCountPattern = '^\s*(?:\*\*)?Counts:(?:\*\*)?.*?\bRELEASE\s+(\d+)'
$script:SzaPassCountPattern    = '^\s*(?:\*\*)?Counts:(?:\*\*)?.*?\bPASS\s+(\d+)'

# Explicit no-check exemption line (TASK-FLOW 0.72 section 48 item A).
$script:SzaNoCheckLinePattern  = '(?i)^\s*(?:(?:\d+\.|[-*+])\s+)?(?:\[[ xX]\]\s*)?(?:\*\*)?No(?:\s+fast)?\s+check\s+applies(?:\*\*)?\s*:\s*(?:\*\*)?(.*)$'
$script:SzaFiveSecExcusePattern = '(?i)(?:\b5\s*(?:s|sec|secs|second|seconds)\b|between[- ]releases?\b|over\s+5\s*(?:s|sec)|exceeds?\s+5\s*(?:s|sec)|slow\s+(?:build|test|check|suite))'

# Default generic ticket-id grammar (portable, no project-specific prefix).
$script:SzaDefaultTicketIdPattern = '(?<![A-Za-z0-9_-])(?:[A-Z][A-Z0-9]{1,9}-\d{3,6}|S\d{4})(?![A-Za-z0-9_-])'

# Trivial output/formatting sinks that do not turn a bare existence/listing probe into a semantic check.
$script:SzaTrivialPipeSinkPattern = '(?i)^\s*(?:Out-Null|Out-String|Format-Table|ft|Format-List|fl|Write-Host|Write-Output)\b'

# Bare path-existence or directory-listing probes (TASK-FLOW 0.72 section 48 item B.1).
$script:SzaBareExistenceProbePattern = '(?i)^(?:(?:!|-not)\s+)?(?:Test-Path|Get-Item|gi|Get-ChildItem|gci|ls|dir|stat)\b|^(?:test\s+-[efdsrwLx]\b|\[\s+-[efdsrwLx]\b.*\]|if\s+(?:not\s+)?exist\b)'

function Test-AuditBareExistenceCommand {
    <#
    .SYNOPSIS
      Returns $true when every command segment is only a bare path-existence/listing probe
      without a content/semantic check pipe (TASK-FLOW 0.72 section 48 item B.1).
    #>
    param(
        [AllowEmptyString()]
        [string] $Command = ''
    )

    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }
    $body = $Command.Trim()

    # Unwrap a single outer pwsh/powershell -NoProfile -Command/-c wrapper if present.
    if ($body -match '(?i)^(?:pwsh|powershell)(?:\.exe)?\s+(?:(?:-(?:NoProfile|NoLogo|NonInteractive)|-ExecutionPolicy\s+\S+)\s+)*-(?:Command|c)\s+(.+)$') {
        $inner = $Matches[1].Trim()
        if ($inner.Length -ge 2) {
            if (($inner.StartsWith('"') -and $inner.EndsWith('"')) -or ($inner.StartsWith("'") -and $inner.EndsWith("'"))) {
                $inner = $inner.Substring(1, $inner.Length - 2).Trim()
            }
        }
        if ([string]::IsNullOrWhiteSpace($inner)) { return $false }
        $body = $inner
    }

    # Split on command separators: ;, &&, ||
    $segments = @($body -split '(?:\s*(?:;|&&|\|\|)\s*)' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($segments.Count -eq 0) { return $false }

    foreach ($seg in $segments) {
        $trimmed = $seg.Trim()
        # Split on single pipe (|| was already split above).
        $pipeStages = @($trimmed -split '\s*\|\s*' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($pipeStages.Count -eq 0) { return $false }

        $head = $pipeStages[0].Trim()
        # Strip outer parentheses around a single probe expression if present.
        while ($head.StartsWith('(') -and $head.EndsWith(')') -and $head.Length -gt 2) {
            $head = $head.Substring(1, $head.Length - 2).Trim()
        }

        if ($head -notmatch $script:SzaBareExistenceProbePattern) {
            return $false
        }

        # Any pipe stage beyond trivial formatting/null sinks makes this a content/semantic check.
        for ($i = 1; $i -lt $pipeStages.Count; $i++) {
            if ($pipeStages[$i].Trim() -notmatch $script:SzaTrivialPipeSinkPattern) {
                return $false
            }
        }
    }

    return $true
}

function Test-AuditBorrowedTicketLine {
    <#
    .SYNOPSIS
      Returns $true when prose outside backtick commands attributes execution to a ticket id
      other than TicketId and outside FormerIds (TASK-FLOW 0.72 section 48 item B.2).
    #>
    param(
        [AllowEmptyString()]
        [string] $Line = '',
        [AllowEmptyString()]
        [string] $TicketId = '',
        [string[]] $FormerIds = @(),
        [string] $TicketIdPattern = ''
    )

    if ([string]::IsNullOrWhiteSpace($Line) -or [string]::IsNullOrWhiteSpace($TicketId)) { return $false }

    $pattern = if ([string]::IsNullOrWhiteSpace($TicketIdPattern)) { $script:SzaDefaultTicketIdPattern } else { $TicketIdPattern }

    # Remove backtick-delimited command spans so only surrounding prose is inspected.
    $prose = [regex]::Replace($Line, '`[^`]*`', ' ')

    $ownSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    [void]$ownSet.Add($TicketId.Trim())
    foreach ($fid in $FormerIds) {
        if (-not [string]::IsNullOrWhiteSpace($fid)) { [void]$ownSet.Add($fid.Trim()) }
    }

    $idMatches = [regex]::Matches($prose, $pattern)
    if ($idMatches.Count -eq 0) { return $false }

    $otherIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($m in $idMatches) {
        $val = $m.Value.Trim()
        if ($val -and -not $ownSet.Contains($val)) { [void]$otherIds.Add($val) }
    }
    if ($otherIds.Count -eq 0) { return $false }

    $attrVerbs = '(?:from|in|per|see|via|by|under|during|carried(?:\s+(?:from|over\s+from))?|borrowed(?:\s+from)?|copied(?:\s+from)?|inherited(?:\s+from)?|reused(?:\s+from)?|(?:verified|ran|run|executed|checked|proven|closed)\s+in|covered\s+by|same\s+as|already\s+(?:run|ran|verified|passed)\s+in)'

    foreach ($other in $otherIds) {
        $esc = [regex]::Escape($other)

        # 1. Attribution phrase before the other ticket id.
        if ($prose -match "(?i)\b$attrVerbs\s+(?:ticket\s+|#)?[\(\[]?$esc(?![A-Za-z0-9_-])") {
            return $true
        }

        # 2. Leading ticket-id label: <otherId>:, [<otherId>], (<otherId>).
        if ($prose -match "(?i)^\s*(?:(?:\d+\.|[-*+])\s+)?(?:\[[ xX]\]\s*)?(?:\*\*)?(?:$esc\s*:|\[$esc\]|\($esc\))") {
            return $true
        }

        # 3. Trailing parenthetical or bracketed other-ticket citation.
        if ($prose -match "(?i)(?:\(\s*$esc\s*\)|\[\s*$esc\s*\])\s*\.?\s*$") {
            return $true
        }
    }

    return $false
}

function Get-AuditNoCheckReason {
    <#
    .SYNOPSIS
      Parses explicit `No [fast] check applies: <reason>` lines, rejecting placeholders and
      (when -HasCompileCheck is set) 5-second/between-release excuses (TASK-FLOW 0.72 section 48 item A).
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]] $Lines,
        [switch] $HasCompileCheck
    )

    foreach ($line in $Lines) {
        if ($line -match $script:SzaNoCheckLinePattern) {
            $reason = $Matches[1].Trim()
            $reason = ($reason -replace '\*\*$', '').Trim()
            if ([string]::IsNullOrWhiteSpace($reason)) { continue }

            # Reject placeholders.
            if ($reason -match '^\s*(?:\[.*\]|<.*>)\s*$') { continue }
            if ($reason -match '(?i)^\s*(?:TODO|TBD|N/A|NA|none|-+|[.]{2,})\s*$') { continue }
            if (($reason -replace '\s+', '').Length -lt 10) { continue }

            # Reject 5-second/between-release excuses when compileCheck is configured.
            if ($HasCompileCheck -and ($reason -match $script:SzaFiveSecExcusePattern)) { continue }

            return $reason
        }
    }

    return $null
}

function Get-AuditEvidence {
    # Lines of one audit block, without its heading. Returns the parsed counts, exemption, and what is missing.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]] $Lines,
        [string] $TicketId = '',
        [string[]] $FormerIds = @(),
        [string] $TicketIdPattern = '',
        [ValidateSet('Verified', 'Implemented', 'BlockNeedUserTest')]
        [string] $TargetStatus = 'Verified',
        [switch] $HasCompileCheck
    )

    $rawExecuted = 0
    $executed = 0
    $ignoredBareExistence = 0
    $ignoredBorrowed = 0

    foreach ($line in $Lines) {
        if ($line -cmatch $script:SzaExecutedCheckPattern) {
            $rawExecuted++
            $cmd = $Matches[1]
            if (Test-AuditBareExistenceCommand -Command $cmd) {
                $ignoredBareExistence++
                continue
            }
            if (-not [string]::IsNullOrWhiteSpace($TicketId) -and (Test-AuditBorrowedTicketLine -Line $line -TicketId $TicketId -FormerIds $FormerIds -TicketIdPattern $TicketIdPattern)) {
                $ignoredBorrowed++
                continue
            }
            $executed++
        }
    }

    $items = @($Lines | Where-Object { $_ -cmatch $script:SzaReleaseItemPattern }).Count
    $counted = 0
    foreach ($line in $Lines) {
        if ($line -cmatch $script:SzaReleaseCountPattern) { $counted = [int]$Matches[1]; break }
    }
    $unrun = [Math]::Max($counted, $items)

    $passCount = $null
    foreach ($line in $Lines) {
        if ($line -cmatch $script:SzaPassCountPattern) { $passCount = [int]$Matches[1]; break }
    }

    $noCheckReason = Get-AuditNoCheckReason -Lines $Lines -HasCompileCheck:$HasCompileCheck

    $missing = [System.Collections.Generic.List[string]]::new()
    $exempt = ($TargetStatus -ne 'Verified') -and (-not [string]::IsNullOrWhiteSpace($noCheckReason))

    if (-not $exempt) {
        if ($executed -eq 0) {
            if ($ignoredBareExistence -gt 0 -and $ignoredBorrowed -gt 0) {
                $missing.Add("no executed-check line: $ignoredBareExistence bare existence check(s) and $ignoredBorrowed borrowed-ticket citation(s) were ignored")
            }
            elseif ($ignoredBareExistence -gt 0) {
                $missing.Add("no executed-check line: $ignoredBareExistence bare existence check(s) were ignored")
            }
            elseif ($ignoredBorrowed -gt 0) {
                $missing.Add("no executed-check line: $ignoredBorrowed borrowed-ticket citation(s) were ignored")
            }
            else {
                $missing.Add('no executed-check line: a command between backticks followed by `exit 0`')
            }
        }
        if ($null -ne $passCount -and $passCount -eq 0) {
            $missing.Add('**Counts:** reports PASS 0')
        }
    }

    if ($TargetStatus -eq 'Verified' -and $unrun -gt 0) {
        $missing.Add("open RELEASE items: $unrun")
    }

    return [pscustomobject]@{
        Executed             = $executed
        RawExecuted          = $rawExecuted
        IgnoredBareExistence = $ignoredBareExistence
        IgnoredBorrowed      = $ignoredBorrowed
        PassCount            = $passCount
        Unrun                = $unrun
        NoCheckReason        = $noCheckReason
        Missing              = $missing.ToArray()
    }
}
