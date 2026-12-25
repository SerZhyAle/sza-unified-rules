#requires -Version 7.0
<#
.SYNOPSIS
    One definition of what a BlockNeedUserTest debug probe is, shared by the tree gate
    and the closing gate.

.DESCRIPTION
    Two scripts have to agree on the sentence "ticket Sxxxx carries a probe":

      scripts/quality/assert-no-ticket-logs.ps1   - judges the whole tree, after the fact.
      scripts/spec_catalog/check-probe-present.ps1 - judges one ticket, at the moment its
                                                     status is about to become BlockNeedUserTest.

    They must not answer differently for the same ticket, or the closing gate refuses a
    transition the tree gate would have passed (and the operator learns to route around it).
    That is the S1621 rule, and it is not hypothetical here: a Timber call may span several
    physical lines, so a per-line search finds a strictly smaller set than the reconstruction
    below - `Timber.d(\n    "Sxxxx: ..")` is a real probe that a naive grep misses.

    Everything that decides the answer therefore lives here and nowhere else: the probe form,
    the multi-line call reconstruction, and the baseline allow-list parse.
#>

. (Join-Path $PSScriptRoot '..\..\_profile.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Set-SzaFileDoFileTime')) {
    . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')
}
. (Join-Path $PSScriptRoot 'probe-candidates.ps1')
Set-StrictMode -Version Latest

# S2402: the three regexes are the project's (probes.* in the profile). The names keep their
# Timber spelling because every caller uses them; the shapes behind them are whatever log call
# the project instruments with. Opener: the call's start, with a named `level` group. Form: the
# probe shape from that start, where the string may sit on a later physical line, so \s spans
# newlines.
function Get-TimberOpenerRegex {
    return [regex]([string](Get-SzaProfileValue 'probes.openerRegex'))
}

function Get-TimberProbeFormRegex {
    return [regex]([string](Get-SzaProfileValue 'probes.formRegex'))
}

function Get-TimberProbeFormRegexForId {
    # The same form, pinned to one ticket. Built from the id rather than filtered afterwards so a
    # single-ticket caller cannot accidentally accept a neighbour's probe.
    param([Parameter(Mandatory)][string] $Id)
    return (Get-SzaProbeFormRegexForId -Id $Id)
}

function Get-SanitizedTimberCallSpan {
    # Reconstruct a Timber call from its 'Timber.<level>' start through the ')' that closes its
    # opening '(', tracking string and comment state. Comments are blanked to spaces so a
    # `// Sxxxx` rationale note between arguments is not mistaken for log text; string literals
    # stay verbatim because that is exactly where a probe id lives. Parens inside strings and
    # comments do not skew the depth count. Kotlin raw triple-quoted strings and char literals
    # holding a quote are rare in Timber arguments and out of scope.
    param(
        [Parameter(Mandatory)][string] $Content,
        [Parameter(Mandatory)][int] $PrefixStart,
        [Parameter(Mandatory)][int] $OpenParenIndex
    )
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append($Content.Substring($PrefixStart, $OpenParenIndex - $PrefixStart))
    $depth = 0
    $inStr = $false
    $inLine = $false
    $inBlock = $false
    $i = $OpenParenIndex
    $len = $Content.Length
    $end = -1
    while ($i -lt $len) {
        $c = $Content[$i]
        if ($inLine) {
            if ($c -eq "`n") { $inLine = $false; [void]$sb.Append($c) } else { [void]$sb.Append(' ') }
            $i++; continue
        }
        if ($inBlock) {
            if ($c -eq '*' -and ($i + 1) -lt $len -and $Content[$i + 1] -eq '/') {
                $inBlock = $false; [void]$sb.Append('  '); $i += 2; continue
            }
            [void]$sb.Append($(if ($c -eq "`n") { $c } else { ' ' })); $i++; continue
        }
        if ($inStr) {
            [void]$sb.Append($c)
            if ($c -eq '\' -and ($i + 1) -lt $len) { [void]$sb.Append($Content[$i + 1]); $i += 2; continue }
            if ($c -eq '"') { $inStr = $false }
            $i++; continue
        }
        if ($c -eq '"') { $inStr = $true; [void]$sb.Append($c); $i++; continue }
        if ($c -eq '/' -and ($i + 1) -lt $len -and $Content[$i + 1] -eq '/') { $inLine = $true; [void]$sb.Append('  '); $i += 2; continue }
        if ($c -eq '/' -and ($i + 1) -lt $len -and $Content[$i + 1] -eq '*') { $inBlock = $true; [void]$sb.Append('  '); $i += 2; continue }
        [void]$sb.Append($c)
        if ($c -eq '(') { $depth++ }
        elseif ($c -eq ')') { $depth--; if ($depth -eq 0) { $end = $i; break } }
        $i++
    }
    if ($end -lt 0) { $end = [Math]::Min($len - 1, $OpenParenIndex + 2000) }
    return @{ End = $end; Span = $sb.ToString() }
}

function Get-ProbeSourceFile {
    # Sources under the given roots, excluding build output. Shared so the two gates cannot
    # disagree about which files even count as source. The file types are the project's
    # (probes.sourceExtensions), as in drift-check and unverified-backlog: a hard '*.kt' let a
    # JS/Go/VB repo's probe gates pass vacuously.
    param([Parameter(Mandatory)][string[]] $SourceRoots)
    $extensions = @((Get-SzaProfileValue 'probes.sourceExtensions') | ForEach-Object { ([string]$_).ToLowerInvariant() })
    $rootFlags = if ($SourceRoots.Count -gt 0) { @(Test-SzaFileDoPaths -Path $SourceRoots) } else { @() }
    for ($ri = 0; $ri -lt $SourceRoots.Count; $ri++) {
        if (-not $rootFlags[$ri]) { continue }
        $root = $SourceRoots[$ri]
        Get-SzaFileDoChildFiles -Path $root -Recurse |
            Where-Object { $extensions -contains $_.Extension.ToLowerInvariant() } |
            Where-Object { $_.FullName -notmatch '[\\/](build|\.gradle|\.kotlin)[\\/]' }
    }
}

function Get-ProbeHitAt {
    # S0056 - the part of a hit that does not depend on WHICH ticket matched: given an opener match
    # whose reconstructed call already matched a ticket's probe form, return the hit record
    # (File, Line, LineText) or $null when the opener sits in a comment. Extracted from
    # Test-TicketProbeInSource so the one-ticket scan and the many-ticket scan below cannot disagree
    # about what a hit is - the S1621 rule, kept by having one body instead of two copies.
    #
    # LineText is the trimmed PHYSICAL opener line - not the reconstructed call span - because the
    # sentence it feeds ("a probe owns its line, whole") is about what a line-wise bulk delete sees.
    param(
        [Parameter(Mandatory)][string] $Content,
        [Parameter(Mandatory)] $Match,
        [Parameter(Mandatory)][string] $FullName
    )
    # An opener sitting in a comment is not log text - the tree gate skips those too.
    $lineStart = $Content.LastIndexOf("`n", $Match.Index) + 1
    $lineText = $Content.Substring($lineStart, $Match.Index - $lineStart)
    if ($lineText.Contains('//')) { return $null }
    $trimmed = $lineText.TrimStart()
    if ($trimmed.StartsWith('*') -or $trimmed.StartsWith('/*')) { return $null }
    $lineNo = ($Content.Substring(0, $Match.Index) -split "`n").Count
    $lineEnd = $Content.IndexOf("`n", $Match.Index)
    if ($lineEnd -lt 0) { $lineEnd = $Content.Length }
    $wholeLine = $Content.Substring($lineStart, $lineEnd - $lineStart).TrimEnd("`r").Trim()
    return @{ File = $FullName; Line = $lineNo; LineText = $wholeLine }
}

function Find-TicketProbesInSource {
    # S0056 - the probes of MANY tickets in ONE pass over the tree. Returns a hashtable keyed by id,
    # each value the array of that ticket's hits (File, Line, LineText) exactly as
    # Test-TicketProbeInSource -All would return them for that ticket alone - empty when it carries
    # none. Every requested id is a key, so a caller never has to tell "clean" from "not asked".
    #
    # Why it exists: a release archives dozens of tickets in one call, and the per-ticket scan read
    # every source file once per ticket - 63 tickets, 63 full reads of the tree, twice (before the
    # removal and again in the checker). Here each file is read once, and only the ids it mentions
    # are matched against its calls; each call is reconstructed once however many ids are asked for.
    param(
        [Parameter(Mandatory)][string[]] $Id,
        [Parameter(Mandatory)][string[]] $SourceRoots
    )
    $ids = @($Id | Select-Object -Unique)
    $result = @{}
    $probeRxById = @{}
    foreach ($oneId in $ids) {
        $result[$oneId] = [System.Collections.Generic.List[object]]::new()
        $probeRxById[$oneId] = Get-TimberProbeFormRegexForId -Id $oneId
    }
    $openerRx = Get-TimberOpenerRegex
    $sources = @(Get-ProbeSourceFile -SourceRoots $SourceRoots)
    foreach ($file in (Select-SzaProbeCandidateFile -Files $sources -Id $ids -SourceRoots $SourceRoots)) {
        $content = Get-SzaFileDoText -Path $file.FullName -PreserveEol
        if ([string]::IsNullOrEmpty($content)) { continue }
        $mentioned = @($ids | Where-Object { $content.Contains($_) })
        if ($mentioned.Count -eq 0) { continue }
        foreach ($m in $openerRx.Matches($content)) {
            $openParenIdx = $m.Index + $m.Length - 1
            $span = (Get-SanitizedTimberCallSpan -Content $content -PrefixStart $m.Index -OpenParenIndex $openParenIdx).Span
            $hit = $null
            $hitComputed = $false
            foreach ($oneId in $mentioned) {
                if (-not $probeRxById[$oneId].IsMatch($span)) { continue }
                if (-not $hitComputed) {
                    $hit = Get-ProbeHitAt -Content $content -Match $m -FullName $file.FullName
                    $hitComputed = $true
                }
                if ($null -ne $hit) { $result[$oneId].Add($hit) }
            }
        }
    }
    $out = @{}
    foreach ($oneId in $ids) { $out[$oneId] = @($result[$oneId]) }
    return $out
}

function Test-TicketProbeInSource {
    # Does exactly one ticket carry a probe? Returns the first hit as
    # @{ Found = $true; File = <path>; Line = <n>; LineText = <s>; Hits = @(..) },
    # or @{ Found = $false; Hits = @() }.
    #
    # Stops at the first match by default: the presence caller needs presence, not an inventory.
    # -All collects every hit instead, which two callers need and presence does not (S2934):
    # shape is a property of EVERY probe a ticket carries, so an entry gate that judged only the
    # first would admit a malformed second one, and an exit gate that named only the first would
    # send the operator back for a second refusal.
    #
    # LineText is the trimmed PHYSICAL opener line - not the reconstructed call span - because the
    # sentence it feeds ("a probe owns its line, whole") is about what a line-wise bulk delete sees.
    param(
        [Parameter(Mandatory)][string] $Id,
        [Parameter(Mandatory)][string[]] $SourceRoots,
        [switch] $All
    )
    $hits = [System.Collections.Generic.List[object]]::new()
    $openerRx = Get-TimberOpenerRegex
    $probeRx = Get-TimberProbeFormRegexForId -Id $Id
    $sources = @(Get-ProbeSourceFile -SourceRoots $SourceRoots)
    foreach ($file in (Select-SzaProbeCandidateFile -Files $sources -Id $Id -SourceRoots $SourceRoots)) {
        $content = Get-SzaFileDoText -Path $file.FullName -PreserveEol
        if ([string]::IsNullOrEmpty($content)) { continue }
        # Cheap reject before the per-call reconstruction: a file with no mention of the id at
        # all cannot hold its probe, and most files are in that class.
        if (-not $content.Contains($Id)) { continue }
        foreach ($m in $openerRx.Matches($content)) {
            $openParenIdx = $m.Index + $m.Length - 1
            $span = (Get-SanitizedTimberCallSpan -Content $content -PrefixStart $m.Index -OpenParenIndex $openParenIdx).Span
            if (-not $probeRx.IsMatch($span)) { continue }
            # S0056: the comment test and the line facts are Get-ProbeHitAt's, shared with the
            # many-ticket scan.
            $hit = Get-ProbeHitAt -Content $content -Match $m -FullName $file.FullName
            if ($null -eq $hit) { continue }
            $hits.Add($hit)
            if (-not $All) {
                return @{ Found = $true; File = $hit.File; Line = $hit.Line; LineText = $hit.LineText; Hits = @($hits) }
            }
        }
    }
    if ($hits.Count -gt 0) {
        $first = $hits[0]
        return @{ Found = $true; File = $first.File; Line = $first.Line; LineText = $first.LineText; Hits = @($hits) }
    }
    return @{ Found = $false; Hits = @() }
}

function Get-ExcusedProbeTickets {
    # Ids allowed to sit in BlockNeedUserTest with no probe, each with a stated reason.
    # Format: "Sxxxx  <reason>", '#' comments and blank lines ignored. A row with an id and no
    # reason does not count - the reason is the whole point of an allow-list over a counter.
    param([Parameter(Mandatory)][string] $BaselinePath)
    $excused = [System.Collections.Generic.HashSet[string]]::new()
    # Comma for the same reason as the tail return below - and this is the branch that actually
    # crashed, because a project with no baseline file at all reaches it with the set still empty.
    if (-not (Test-SzaFileDoPath -Path $BaselinePath)) { return ,$excused }
    foreach ($line in @(Get-SzaFileDoTextLines -Path $BaselinePath)) {
        $trimmedLine = $line.Trim()
        if ($trimmedLine -eq '' -or $trimmedLine.StartsWith('#')) { continue }
        if ($trimmedLine -match ('^(?<id>' + (Get-SzaTicketIdFragment) + ')\s+\S')) { [void]$excused.Add($Matches['id']) }
    }
    # S2934: the comma is load-bearing. PowerShell unrolls any IEnumerable written to the pipeline,
    # so a bare `return $excused` hands back the set's ELEMENTS - an object[] when the baseline has
    # rows, which still answers .Contains() and hid this for two tickets, and $null when it has none
    # or the file is absent. The caller's next line is `$excused.Contains($Id)`, so an empty baseline
    # crashed the checker with "You cannot call a method on a null-valued expression" and exit 1 -
    # a refusal phrased as a missing probe, on a tree where nothing was wrong. Measured 2026-09-11
    # in a throwaway project root with no baseline file.
    return ,$excused
}

function Get-ProbeBaselinePath {
    param([Parameter(Mandatory)][string] $RepoRoot)
    return (Get-SzaPath 'probeBaseline')
}

function Get-ProbeSourceRoot {
    # Module roots, not their src/ subdirectories, matching assert-no-ticket-logs.ps1 exactly.
    # The narrower pair would make the single-ticket check STRICTER than the tree gate - it would
    # refuse a close over a probe the tree gate is content with - and a gate that is stricter than
    # the rule it enforces is the one people route around.
    param([Parameter(Mandatory)][string] $RepoRoot)
    $scanRoots = [string[]]@(Get-SzaProfileValue 'probes.scanRoots' |
        ForEach-Object { Join-Path $RepoRoot ([string]$_) })
    if ($scanRoots.Count -eq 0) { return @() }
    $scanFlags = @(Test-SzaFileDoPaths -Path $scanRoots)
    return @(for ($ri = 0; $ri -lt $scanRoots.Count; $ri++) { if ($scanFlags[$ri]) { $scanRoots[$ri] } })
}
