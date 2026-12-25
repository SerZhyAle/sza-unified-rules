# drift-check.ps1 - Detect "fix already in code" drift for a spec
#
# Pattern this catches:
#   Spec is written at time T0 describing a broken behaviour.
#   Code fix is committed at time T1 > T0 with a // Sxxxx: marker.
#   No one updates the spec.
#   /spec-all on the spec wastes 5+ minutes "implementing" what is already done.
#
# Usage:
#   pwsh -File scripts/spec_catalog/drift-check.ps1 -Id Sxxxx
#   pwsh -File scripts/spec_catalog/drift-check.ps1 -Id Sxxxx -Format json
#
# Output (table):
#   S0235 drift-check (since 2026-05-17 01:52)
#     commit history: not consulted (S1634)
#     code lines with // Sxxxx::      3  in 2 files
#     verdict: DRIFT - fix likely in code, spec stale
#
# Output (json):
#   {"id":"S0235","verdict":"DRIFT","commits":[],"code_markers":[...]}
#
# Verdicts (S1429, narrowed by S1634):
#   CLEAN       - no inline marker carries the id.
#   DRIFT       - inline `// Sxxxx:` markers exist: work is in the tree that nothing accounts for.
#   COMMIT_ONLY - retired. Kept in the contract so an older caller still parses, never returned.
#                 It reported that a commit mentioned the id, which in a one-developer,
#                 one-branch, commit-the-whole-tree repository was true of nearly every ticket.
#
# Header drift (TASK-FLOW 0.52): the spec file's **Status:** line is written from the ledger by the catalog tools
# and by nothing else. A line that differs is reported - `HEADER DRIFT` in the table, `header_status` and
# `header_mismatch` in the JSON - and leaves the verdict and the exit code, which speak of the markers, as they are.
# The repair is update.ps1 -Id <id> -Status <ledger status>.
#
# Exit codes:
#   0 - no drift detected (CLEAN)
#   1 - drift detected (inline markers found post-spec-creation)
#   2 - usage / resolution error

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Id,
    [ValidateSet('table', 'json')]
    [string]$Format = 'table'
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')

$ErrorActionPreference = 'Stop'

if (-not (Test-SzaTicketId $Id)) {
    Write-Error "Invalid -Id '$Id' (must match $(Get-SzaTicketIdDisplay))" -ErrorAction Continue
    exit 2
}

. (Join-Path $PSScriptRoot '_status-sets.ps1')
. (Join-Path $PSScriptRoot '_lib.ps1')

$cmdTimer = Start-SzaCommandTiming -Command 'drift-check'
$root = (Get-SzaProjectRoot)

# Resolve spec metadata in-process via Find-Record
$rec = Find-Record -Id $Id
if (-not $rec) {
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 2
    Write-Error "Spec $Id not found in catalog" -ErrorAction Continue
    exit 2
}
$Id = [string]$rec.id

$created = $rec.created
$updated = $rec.updated
$specFile = Join-Path $root $rec.file
$headerStatus = Get-SpecHeaderStatus -Path $specFile -Vocabulary @(Get-SzaProfileValue 'grammar.statusVocabulary')
$headerMismatch = $null -ne $headerStatus -and $headerStatus -cne [string]$rec.status

# Retained for the JSON contract only - it is no longer a git window, just the earlier of the two
# catalog dates, reported so a reader can see how old the ticket is.
$gitSince = $created
if ($updated -match '^\d{4}-\d{2}-\d{2}') {
    $gitSince = ($created, $updated | Sort-Object | Select-Object -First 1)
}

Push-Location $root
try {
    # 1. S1634: this check no longer asks git anything.
    #
    # It used to run `git log -S "<id>"` and report every commit whose patch mentioned the id. That
    # answer was never usable here: this repository has one developer on one branch who commits the
    # whole tree under a timestamp subject, so a routine snapshot carries dozens of ticket ids and
    # dates later than every tactical plan. The one consumer of the result - the freshness proof in
    # spec-next-preflight.ps1 - then declared every in-flight plan stale at once, and on 2026-08-14
    # deferred the two top tickets of the release package in consecutive rounds, both false, both
    # provable false by reading the tree.
    #
    # The working tree is the truth (CLAUDE.md "Working tree = truth"), and the tree already carries
    # the fact this check exists for: an inline `// Sxxxx:` marker is work sitting in the source that
    # nothing has accounted for. That is measured below, without a subprocess and without history.
    $commits = @()

    # 2. inline code markers under app_v2/src (PLAN/ is outside it, so the spec never counts itself)
    #
    # S1800: one pattern string feeds every backend. The two branches used to carry their own
    # regex - ripgrep matched `\s*` after the comment opener and git grep `\s+` - so `//Sxxxx:`
    # written without a space was drift down one path and clean down the other.
    $markerRegex = "(//|#|<!--)\s*$Id[:\s]"
    # S2402: the source trees and the file types are the project's (probes.sourceRoots and
    # probes.sourceExtensions in the profile). Roots that do not exist are skipped, not errors.
    $scanRootsRel = @((Get-SzaProfileValue 'probes.sourceRoots') | ForEach-Object { [string]$_ })
    $scanRootAbs = [string[]]@($scanRootsRel | ForEach-Object { Join-Path $root $_ })
    $scanRootExists = if ($scanRootAbs.Count -gt 0) { @(Test-SzaFileDoPaths -Path $scanRootAbs) } else { @() }
    $scanRoots = @(for ($ri = 0; $ri -lt $scanRootsRel.Count; $ri++) { if ($scanRootExists[$ri]) { $scanRootAbs[$ri] } })
    $scanIncludes = @((Get-SzaProfileValue 'probes.sourceExtensions') | ForEach-Object { '*' + [string]$_ })
    $markers = @()

    # Use ripgrep when it is on PATH (much faster on Windows); otherwise walk the tree in-process.
    $rgExe = Get-Command rg -ErrorAction SilentlyContinue
    if ($scanRoots.Count -gt 0 -and $rgExe) {
        $rgRoots = @(for ($ri = 0; $ri -lt $scanRootsRel.Count; $ri++) { if ($scanRootExists[$ri]) { $scanRootsRel[$ri] } })
        $rgOut = & rg --no-heading --line-number --color=never $markerRegex @rgRoots 2>$null
        if ($rgOut) {
            $markers = @($rgOut | ForEach-Object {
                    $parts = $_ -split ':', 3
                    if ($parts.Count -ge 3) {
                        [PSCustomObject]@{
                            file = ($parts[0] -replace '\\', '/')
                            line = [int]$parts[1]
                            text = ($parts[2].Trim() -replace '\s+', ' ')
                        }
                    }
                } | Where-Object { $_ })
        }
    }
    elseif ($scanRoots.Count -gt 0) {
        # S1800: the fallback used to be `git grep`, which reads the index and therefore cannot see
        # a marker in a file that is new and not yet committed. That made the verdict depend on
        # whether rg happened to be on PATH: the same marker in the same second read DRIFT from a
        # shell that had rg and CLEAN from one that did not, and CLEAN is the reassuring answer, so
        # the miss was silent. Here the working tree is the authority, so the fallback walks it.
        $rootPrefix = $root.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        $includePatterns = @($scanIncludes | ForEach-Object { [Management.Automation.WildcardPattern]::new($_, 'IgnoreCase') })
        $scanFiles = New-Object System.Collections.Generic.List[string]
        foreach ($sr in $scanRoots) {
            foreach ($fi in @(Get-SzaFileDoChildFiles -Path $sr -Recurse)) {
                foreach ($wp in $includePatterns) {
                    if ($wp.IsMatch($fi.Name)) { $scanFiles.Add($fi.FullName); break }
                }
            }
        }
        if ($scanFiles.Count -gt 0) {
            $markers = @(
                Select-String -LiteralPath $scanFiles.ToArray() -Pattern $markerRegex -Encoding UTF8 -ErrorAction SilentlyContinue |
                    ForEach-Object {
                        $abs = $_.Path
                        $rel = if ($abs.StartsWith($rootPrefix)) { $abs.Substring($rootPrefix.Length) } else { $abs }
                        [PSCustomObject]@{
                            file = ($rel -replace '\\', '/')
                            line = $_.LineNumber
                            text = ($_.Line.Trim() -replace '\s+', ' ')
                        }
                    }
            )
        }
    }

    # 3. Verdict
    # S1429 split markers from commits so that a commit carrying the id could not park a ticket on
    # its own. S1634 finished the job: the commit half is gone, so only the tree can produce a
    # verdict. COMMIT_ONLY is kept in the contract as a value that is never returned any more -
    # a caller that still branches on it keeps working, it just never takes that branch.
    $verdict = if ($markers.Count -gt 0) { 'DRIFT' } else { 'CLEAN' }

    if ($Format -eq 'json') {
        $result = [PSCustomObject]@{
            id            = $Id
            verdict       = $verdict
            spec_file     = $rec.file
            spec_status   = $rec.status
            spec_created  = $created
            spec_updated  = $updated
            git_since     = $gitSince
            commits       = $commits
            code_markers  = $markers
            commits_count = $commits.Count
            markers_count = $markers.Count
            header_status = $headerStatus
            header_mismatch = $headerMismatch
        }
        $result | ConvertTo-Json -Depth 6 -Compress
    }
    else {
        Write-Host "$Id drift-check (spec dated $gitSince, status=$($rec.status))" -ForegroundColor Cyan
        Write-Host "  spec file: $($rec.file)" -ForegroundColor DarkGray
        Write-Host "  commit history: not consulted (S1634)" -ForegroundColor DarkGray
        $mColor = if ($markers.Count -gt 0) { 'Yellow' } else { 'DarkGray' }
        # @(..): an empty or single-marker set has no .Count where strict mode is in force.
        $files = @($markers | Select-Object -ExpandProperty file -Unique).Count
        Write-Host "  code markers ($Id`:): $($markers.Count) in $files file(s)" -ForegroundColor $mColor
        if ($markers.Count -gt 0) {
            $markers | Select-Object -First 3 | ForEach-Object {
                Write-Host "    $($_.file):$($_.line)" -ForegroundColor DarkGray
            }
            if ($markers.Count -gt 3) {
                Write-Host "    .. ($($markers.Count - 3) more)" -ForegroundColor DarkGray
            }
        }
        if ($headerMismatch) {
            Write-Host "  HEADER DRIFT: the spec says '$headerStatus', the ledger says '$($rec.status)' (ledger authoritative)" -ForegroundColor Yellow
        }
        $vColor = if ($verdict -eq 'DRIFT') { 'Yellow' } else { 'Green' }
        Write-Host "  verdict: $verdict" -ForegroundColor $vColor
        if ($verdict -eq 'DRIFT') {
            Write-Host "  -> /spec-all may be partly/fully redundant; consider review-only audit + BlockNeedUserTest." -ForegroundColor DarkYellow
        }
    }

    $driftCode = if ($verdict -eq 'DRIFT') { 1 } else { 0 }
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode $driftCode
    exit $driftCode
}
finally {
    Pop-Location
}
