<#
.SYNOPSIS
    Appends a structured entry to the configured development changelog, or redacts one existing row.

.DESCRIPTION
    Every code modification by an AI agent or developer must be logged.
    By default this script appends a timestamped line to the configured dev-log in a
    machine-readable, grep-friendly format.

    With -Redact it performs a narrow, lock-serialised rewrite of a single existing data row:
    selects one row using at least one selector (-Timestamp, -MatchTarget, -LineNumber),
    replaces all literal occurrences of -Find in its File, Target and Description columns with
    -Replace (default "[redacted]"), and appends "[redacted yyyy-MM-dd: <reason>]" to the
    Description cell. Refuses zero matches, ambiguous multi-row matches, non-data rows, or
    replacements that leave -Find present.

.PARAMETER FilePath
    Relative path to the modified file (e.g. app_v2/src/.../MyClass.kt).

.PARAMETER Target
    Class name, function name, or module affected (e.g. "GoogleDriveRestClient" or "shouldRefreshToken").

.PARAMETER Description
    Short English description of the change and its purpose.

.PARAMETER Branch
    Optional git branch label for the appended row (auto-detected when omitted).

.PARAMETER AllowDuplicate
    Bypass the recent-duplicate guard (e.g. a genuine second identical-desc change).

.PARAMETER Redact
    Switch into single-row redaction mode instead of appending a new row.

.PARAMETER Timestamp
    Exact row timestamp selector (yyyy-MM-dd HH:mm:ss or yyyy-MM-dd HH:mm).

.PARAMETER MatchTarget
    Exact Target cell value selector (with surrounding backticks ignored).

.PARAMETER LineNumber
    1-based file line number selector (must point to a dev-log data row).

.PARAMETER Find
    Non-empty literal string to replace across the matched row's File, Target and Description cells.

.PARAMETER Replace
    Replacement literal for -Find (defaults to [redacted]; empty string deletes -Find).

.PARAMETER Reason
    Short single-line reason recorded inline as [redacted yyyy-MM-dd: <reason>].

.PARAMETER DryRun
    Print the matched row before and after redaction without modifying the changelog file.

.EXAMPLE
    .\scripts\add_to_dev_log.ps1 "app_v2/src/.../GlideAppModule.kt" "GlideAppModule" "Fixed memory cache formula: heap*10% cap 64MB instead of availMem*40%"

.EXAMPLE
    .\scripts\add_to_dev_log.ps1 -Redact -Timestamp "2026-11-15 18:54:55" -Find "local-path/" -Replace "<catalog>/" -Reason "remove local path"

.NOTES
    Exit codes:
    0 - the entry was appended, skipped as a recent duplicate, redacted (or previewed with -DryRun),
        or explicitly not applicable because paths.changelog is empty (no file is created).
    1 - the changelog lock could not be taken within the timeout, or the atomic write failed.
    2 - invalid redaction arguments, missing changelog file, non-data line, or zero rows matched.
    3 - ambiguous redaction match (multiple data rows matched; candidate lines are printed).
#>
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Mandatory = $true, Position = 0, ParameterSetName = 'Run')][Parameter(ParameterSetName = 'Help')]
    [string]$FilePath,

    [Parameter(Mandatory = $true, Position = 1, ParameterSetName = 'Run')][Parameter(ParameterSetName = 'Help')]
    [string]$Target,

    [Parameter(Mandatory = $true, Position = 2, ParameterSetName = 'Run')][Parameter(ParameterSetName = 'Help')]
    [string]$Description,

    [Parameter(Mandatory = $false, ParameterSetName = 'Run')]
    [string]$Branch = "",

    # Bypass the recent-duplicate guard (e.g. a genuine second identical-desc change).
    [Parameter(Mandatory = $false, ParameterSetName = 'Run')]
    [switch]$AllowDuplicate,

    [Parameter(Mandatory = $true, ParameterSetName = 'Redact')]
    [switch]$Redact,

    [Parameter(Mandatory = $false, ParameterSetName = 'Redact')]
    [string]$Timestamp = "",

    [Parameter(Mandatory = $false, ParameterSetName = 'Redact')]
    [string]$MatchTarget = "",

    [Parameter(Mandatory = $false, ParameterSetName = 'Redact')]
    [int]$LineNumber = 0,

    [Parameter(Mandatory = $true, ParameterSetName = 'Redact')]
    [AllowEmptyString()]
    [string]$Find,

    [Parameter(Mandatory = $false, ParameterSetName = 'Redact')]
    [AllowEmptyString()]
    [string]$Replace = '[redacted]',

    [Parameter(Mandatory = $true, ParameterSetName = 'Redact')]
    [AllowEmptyString()]
    [string]$Reason,

    [Parameter(Mandatory = $false, ParameterSetName = 'Redact')]
    [switch]$DryRun,

    [Parameter(ParameterSetName = 'Help')][switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

. (Join-Path $PSScriptRoot '..\_profile.ps1')

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace([string](Get-SzaProfileValue 'paths.changelog'))) {
    Write-Host 'dev-log: NOT APPLICABLE (paths.changelog is empty; no dev-log is configured)'
    exit 0
}

# S2402: the root and the journal path come from the profile.
$repoRoot = (Get-SzaProjectRoot)
$logFile = (Get-SzaPath 'changelog')

# S2338: the changelog is appended by a READ-MODIFY-WRITE - the dedup scan below reads every row,
# decides, and only then appends - so two concurrent closures can both read a log without the
# other's row and both append, or both create the header. Until this ticket the only thing
# serialising that was the Code.Scripts domain lock, taken incidentally because dev/ is in its
# prefix list; S2338 removes PLAN/ from that domain, and 55% of recent closures touch PLAN/ and
# nothing else, so the incidental cover was about to disappear for the majority of writers.
#
# Same shape and same reason as scripts/spec_catalog/_lib.ps1 (S1437) and scripts/all_features/
# _lib.ps1 (S1537), which measured eight concurrent unlocked writers landing four records. A
# system mutex, not a lock file: an append is milliseconds, while the BUILD/CODE lock family is
# sized for edits and builds (3-60 min windows, queue directories, reservations). The mutex also
# dies with its process, so a crashed holder cannot wedge the changelog - that is what the
# AbandonedMutexException branch is for.
$script:DevLogMutex = $null

function Get-DevLogMutexName {
    # Per-checkout, so two clones on one machine do not serialize against each other. Mutex names
    # cannot contain '\' beyond the Global\ prefix, hence the hash rather than the path.
    param([Parameter(Mandatory = $true)][string]$RepoRoot)
    $hash = [System.BitConverter]::ToString(
        [System.Security.Cryptography.MD5]::HashData([System.Text.Encoding]::UTF8.GetBytes($RepoRoot.ToLowerInvariant()))
    ).Replace('-', '')
    return "Global\FMS-DevLog-$hash"
}

function Enter-DevLogLock {
    param([int]$TimeoutSeconds = 30)

    if ($script:DevLogMutex) { return }   # re-entrant within one process
    $mutex = New-Object System.Threading.Mutex($false, (Get-DevLogMutexName -RepoRoot $repoRoot))
    $acquired = $false
    try {
        $acquired = $mutex.WaitOne([TimeSpan]::FromSeconds($TimeoutSeconds))
    }
    catch [System.Threading.AbandonedMutexException] {
        # The previous holder died mid-append. The mutex is ours; the changelog itself is intact
        # because Add-Content either wrote a whole line or none. Proceeding is correct - refusing
        # would wedge every closure in the repository until a reboot.
        $acquired = $true
    }
    if (-not $acquired) {
        $mutex.Dispose()
        throw "$(Get-SzaPath 'changelog' -Relative) is locked by another process (waited ${TimeoutSeconds}s). Log: $logFile"
    }
    $script:DevLogMutex = $mutex
}

function Exit-DevLogLock {
    # Safe to call unconditionally from a finally, including when the lock was never taken.
    if (-not $script:DevLogMutex) { return }
    try { $script:DevLogMutex.ReleaseMutex() } catch { }
    $script:DevLogMutex.Dispose()
    $script:DevLogMutex = $null
}

function Invoke-LiteralCellReplace {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Cell,
        [Parameter(Mandatory = $true)][string]$Search,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Replacement
    )
    $count = 0
    $pos = 0
    while ($true) {
        $idx = $Cell.IndexOf($Search, $pos, [System.StringComparison]::Ordinal)
        if ($idx -lt 0) { break }
        $count++
        $pos = $idx + $Search.Length
    }
    $updated = if ($count -gt 0) { $Cell.Replace($Search, $Replacement) } else { $Cell }
    return [pscustomobject]@{ Value = $updated; Count = $count }
}

if ($Redact) {
    if ($LineNumber -lt 0) {
        Write-Error 'dev-log redact: -LineNumber must be 1 or greater.' -ErrorAction Continue
        exit 2
    }
    $tsFilter = $Timestamp.Trim()
    $targetFilter = $MatchTarget.Trim().Trim('`').Trim()
    $hasTimestamp = -not [string]::IsNullOrWhiteSpace($tsFilter)
    $hasTarget = -not [string]::IsNullOrWhiteSpace($targetFilter)
    $hasLine = $LineNumber -gt 0
    if (-not ($hasTimestamp -or $hasTarget -or $hasLine)) {
        Write-Error 'dev-log redact: specify at least one selector (-Timestamp, -MatchTarget, or -LineNumber).' -ErrorAction Continue
        exit 2
    }
    if ([string]::IsNullOrEmpty($Find)) {
        Write-Error 'dev-log redact: -Find must not be empty.' -ErrorAction Continue
        exit 2
    }
    if ([string]::IsNullOrWhiteSpace($Reason)) {
        Write-Error 'dev-log redact: -Reason must not be empty.' -ErrorAction Continue
        exit 2
    }
    foreach ($val in @($Find, $Replace, $Reason, $Timestamp, $MatchTarget)) {
        if ($val -match '[\r\n]') {
            Write-Error 'dev-log redact: parameters must be single-line (no CR or LF).' -ErrorAction Continue
            exit 2
        }
    }

    $safeReplace = $Replace -replace '(?<!\\)\|', '\|'
    $safeReason = ($Reason.Trim()) -replace '(?<!\\)\|', '\|'

    if ($safeReplace -ceq $Find -or $safeReplace.Contains($Find)) {
        Write-Error 'dev-log redact: -Replace must remove the literal -Find text.' -ErrorAction Continue
        exit 2
    }
    if ($safeReason.Contains($Find)) {
        Write-Error 'dev-log redact: -Reason must not contain the literal -Find text.' -ErrorAction Continue
        exit 2
    }

    $rowRegex = [regex]'^\|\s*(?<ts>\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}(?::\d{2})?)\s*\|\s*(?<file>(?:\\\||[^|])*?)\s*\|\s*(?<target>(?:\\\||[^|])*?)\s*\|\s*(?<desc>(?:\\\||[^|])*?)\s*\|(?:\s*)$'

    Enter-DevLogLock
    try {
        if (-not (Test-SzaFileDoPath -Path $logFile -PathType Leaf)) {
            Write-Error "dev-log redact: changelog file not found ($(Get-SzaPath 'changelog' -Relative))." -ErrorAction Continue
            exit 2
        }

        $meta = Get-SzaFileDoTextExact -Path $logFile
        $hasBom = [bool]$meta.HasBom
        $encoding = [System.Text.UTF8Encoding]::new($hasBom)
        $raw = [string]$meta.Text
        $eol = if ($raw.Contains("`r`n")) { "`r`n" } else { "`n" }
        $hasTrailingEol = $raw.EndsWith($eol)
        $body = if ($hasTrailingEol) { $raw.Substring(0, $raw.Length - $eol.Length) } else { $raw }
        [string[]]$lines = if ($body.Length -eq 0) { @() } else { [regex]::Split($body, '\r?\n') }

        if ($hasLine) {
            if ($LineNumber -gt $lines.Length) {
                Write-Error "dev-log redact: -LineNumber $LineNumber is out of range (file has $($lines.Length) line(s))." -ErrorAction Continue
                exit 2
            }
            if (-not $rowRegex.IsMatch($lines[$LineNumber - 1])) {
                Write-Error "dev-log redact: line $LineNumber is not a dev-log data row." -ErrorAction Continue
                exit 2
            }
        }

        $selectorHits = [System.Collections.Generic.List[object]]::new()
        $matchesList = [System.Collections.Generic.List[object]]::new()

        for ($i = 0; $i -lt $lines.Length; $i++) {
            if ($hasLine -and ($i + 1) -ne $LineNumber) { continue }
            $m = $rowRegex.Match($lines[$i])
            if (-not $m.Success) { continue }

            $rowTs = $m.Groups['ts'].Value.Trim()
            $rowFile = $m.Groups['file'].Value
            $rowTargetRaw = $m.Groups['target'].Value
            $rowTargetUnwrapped = $rowTargetRaw.Trim().Trim('`').Trim()
            $rowDesc = $m.Groups['desc'].Value

            if ($hasTimestamp -and $rowTs -cne $tsFilter) { continue }
            if ($hasTarget -and $rowTargetUnwrapped -cne $targetFilter) { continue }

            $entryObj = [pscustomobject]@{
                Index      = $i
                LineNumber = ($i + 1)
                Timestamp  = $rowTs
                File       = $rowFile
                TargetRaw  = $rowTargetRaw
                Target     = $rowTargetUnwrapped
                Desc       = $rowDesc
            }
            $selectorHits.Add($entryObj)

            if ($rowFile.Contains($Find) -or $rowTargetRaw.Contains($Find) -or $rowDesc.Contains($Find)) {
                $matchesList.Add($entryObj)
            }
        }

        if ($matchesList.Count -eq 0) {
            if ($selectorHits.Count -gt 0) {
                Write-Error "dev-log redact: selector matched $($selectorHits.Count) data row(s), but none contained the literal -Find text." -ErrorAction Continue
            } else {
                Write-Error 'dev-log redact: no data row matched the selector and literal -Find text.' -ErrorAction Continue
            }
            exit 2
        }

        if ($matchesList.Count -gt 1) {
            $previewCount = [Math]::Min(10, $matchesList.Count)
            for ($c = 0; $c -lt $previewCount; $c++) {
                $cand = $matchesList[$c]
                Write-Host "  line $($cand.LineNumber) | $($cand.Timestamp) | $($cand.Target)"
            }
            Write-Error "dev-log redact: ambiguous match ($($matchesList.Count) data rows matched); narrow with -Timestamp or -LineNumber." -ErrorAction Continue
            exit 3
        }

        $hit = $matchesList[0]
        $fileRes = Invoke-LiteralCellReplace -Cell $hit.File -Search $Find -Replacement $safeReplace
        $targetRes = Invoke-LiteralCellReplace -Cell $hit.TargetRaw -Search $Find -Replacement $safeReplace
        $descRes = Invoke-LiteralCellReplace -Cell $hit.Desc -Search $Find -Replacement $safeReplace
        $occurrences = $fileRes.Count + $targetRes.Count + $descRes.Count

        $redactDate = Get-Date -Format 'yyyy-MM-dd'
        $redactTag = "[redacted ${redactDate}: $safeReason]"
        $newDesc = if ([string]::IsNullOrWhiteSpace($descRes.Value)) { $redactTag } else { "$($descRes.Value) $redactTag" }
        $newLine = "| $($hit.Timestamp) | $($fileRes.Value) | $($targetRes.Value) | $newDesc |"

        if (-not $rowRegex.IsMatch($newLine)) {
            Write-Error 'dev-log redact: refused write because the redacted line broke the 4-column table shape.' -ErrorAction Continue
            exit 1
        }

        if ($DryRun) {
            Write-Host "[DEV_LOG] DRY-RUN redact line $($hit.LineNumber) | $($hit.Timestamp) | $occurrences occurrence(s) | $redactTag" -ForegroundColor Cyan
            Write-Host "  BEFORE: $($lines[$hit.Index])"
            Write-Host "  AFTER:  $newLine"
            exit 0
        }

        $lines[$hit.Index] = $newLine
        $newContent = ($lines -join $eol) + $(if ($hasTrailingEol) { $eol } else { '' })
        $tmpFile = "$logFile.redact.$([guid]::NewGuid().ToString('N')).tmp"
        try {
            Set-SzaFileDoText -Path $tmpFile -Content $newContent -Replace -Bom:($encoding.GetPreamble().Length -gt 0)
            $moved = $false
            for ($attempt = 1; $attempt -le 5; $attempt++) {
                try {
                    Move-SzaFileDoReplace -Source $tmpFile -Destination $logFile
                    $moved = $true
                    break
                }
                catch [System.IO.IOException], [System.UnauthorizedAccessException] {
                    if ($attempt -eq 5) { throw }
                    Start-Sleep -Milliseconds 50
                }
            }
            if (-not $moved) {
                throw "Failed to replace $(Get-SzaPath 'changelog' -Relative)."
            }
        }
        catch {
            if (Test-SzaFileDoPath -Path $tmpFile) { Remove-SzaFileDoItem -Path $tmpFile -Permanent -NoUndo -IgnoreErrors }
            Write-Error "dev-log redact: write failed - $($_.Exception.Message)" -ErrorAction Continue
            exit 1
        }

        Write-Host "[DEV_LOG] REDACT line $($hit.LineNumber) | $($hit.Timestamp) | $occurrences occurrence(s) | $redactTag" -ForegroundColor Green
        exit 0
    }
    finally {
        Exit-DevLogLock
    }
}

# Detect current git branch for changelog context
if ([string]::IsNullOrEmpty($Branch)) {
    $detectedBranch = (git branch --show-current 2>$null).Trim()
    if ([string]::IsNullOrEmpty($detectedBranch)) {
        # Detached HEAD - use short SHA
        $shortSha = (git rev-parse --short HEAD 2>$null).Trim()
        $detectedBranch = if ($shortSha) { "detached/$shortSha" } else { "unknown" }
    }
    $Branch = $detectedBranch
}

Enter-DevLogLock

try {

# Create log file with header if it doesn't exist
if (-not (Test-SzaFileDoPath -Path $logFile)) {
    $header = @"
# Development Changelog

Auto-generated log of all code modifications.
Format: `| datetime | file | target | description |`

---

| DateTime | File | Target | Description |
|----------|------|--------|-------------|
"@
    $logDir = Split-Path -Parent $logFile
    if ($logDir -and -not (Test-SzaFileDoPath -Path $logDir -PathType Container)) {
        New-SzaFileDoDirectory -Path $logDir -Permanent
    }
    Set-SzaFileDoText -Path $logFile -Content ($header + [Environment]::NewLine) -Replace
}

# Generate timestamp
$timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"

# Sanitize inputs (escape pipe characters for Markdown table)
$safeFile = $FilePath -replace '\|', '\|'
$safeTarget = $Target -replace '\|', '\|'
$safeDesc = $Description -replace '\|', '\|'

# Dedup guard: a retried post-change / facade re-run must not append an identical
# entry. Compare the semantic signature (file | target | desc), ignoring the
# timestamp and branch tag, against the most recent entries. Observed failure:
# three identical S1181 rows within 6 min from repeated post-change runs.
#
# S1622: the `[set of N: ..]` tail is written by post-change.ps1, not by the caller, and
# it is the one part of the description that CHANGES between two runs of the same closure -
# fixing what an advisory named usually regenerates a file, which then joins the set. So it
# is normalised out of both sides: it may not identify the change. Everything the caller
# actually wrote still does. Measured 2026-08-13: since the tail appeared on 2026-08-08 the
# guard caught every exact repeat, and the only two rows that escaped it were of this shape.
#
# The signature closes on the `[branch:` marker that follows the description in every row,
# so it matches a whole description and not a prefix of one - before this, a row described
# as "Fix A" counted as a duplicate of a row described as "Fix A and B".
#
# S2072: the anchor file is NOT part of the key either. post-change.ps1 writes the first element
# of the caller's -Files set into the File column, so the anchor encodes file ORDER, not the
# identity of the change - and the closure rule asks the caller to name the whole set, which an
# agent re-running a closure after fixing a gate naturally rebuilds shorter or in another order.
# That moved the anchor, the signature missed, and a second permanent row landed for one logical
# change (observed on S2000: same target, same description, 37-file set then 16-file set). What
# identifies a change is what the caller asserted about it - target plus description - so those
# are the whole key. Two genuinely distinct changes sharing both, inside the 8-row window, are
# what -AllowDuplicate is for; collapsing them is also what Rule 12 journalling granularity asks.
$setSuffixInDesc = '\s*\[set of \d+:[^\]]*\]\s*$'
# In a written row the tail sits immediately before the branch tag; anchoring there keeps a
# `[set of ..]` a caller typed inside its own prose out of it.
$setSuffixInRow  = '\s*\[set of \d+:[^\]]*\](?=\s*\[branch:)'
$coreDesc = $safeDesc -replace $setSuffixInDesc, ''
$signature = "``$safeTarget`` | $coreDesc [branch:"
# The scan and the append are one critical section: deciding "not a duplicate" against a log that
# a sibling appends to a moment later is the same lost update as two blind appends.
$isDuplicate = $false
if (-not $AllowDuplicate) {
    $dataRows = @(Get-SzaFileDoTextLines -Path $logFile | Where-Object { $_ -match '^\|\s\d{4}-\d{2}-\d{2}' })
    if ($dataRows.Count -gt 0) {
        $windowStart = [Math]::Max(0, $dataRows.Count - 8)
        $recent = $dataRows[$windowStart..($dataRows.Count - 1)]
        foreach ($row in $recent) {
            if (($row -replace $setSuffixInRow, '').Contains($signature)) {
                $isDuplicate = $true
                break
            }
        }
    }
}

# Append entry
$branchTag = "[branch: $Branch]"
if (-not $isDuplicate) {
    $entry = "| $timestamp | ``$safeFile`` | ``$safeTarget`` | $safeDesc $branchTag |"
    Add-SzaFileDoText -Path $logFile -Content ($entry + [Environment]::NewLine) -NoBom
}

}
finally {
    Exit-DevLogLock
}

if ($isDuplicate) {
    Write-Host "[DEV_LOG] SKIP duplicate (identical to a recent entry): $safeFile | $safeTarget | $safeDesc" -ForegroundColor Yellow
    exit 0
}

Write-Host "[DEV_LOG] $timestamp | $safeFile | $safeTarget | $safeDesc $branchTag" -ForegroundColor Green
exit 0
