<#
deploy.ps1 - stage everything in this repo (`git add -A`), commit, push, then update this machine's plugin.

Operator tool: the owner runs it. An agent does not run it on its own initiative - committing and
pushing happen only when asked (INVARIANTS 18).

The repo's own gate runs first and there is no flag to skip it: `git add -A` would otherwise sweep a
broken rules edit past tools/check-rules.ps1, which is the one thing CLAUDE.md requires before
anything under rules/ is committed. -Yes skips the confirmation prompt, never the gate
(INVARIANTS 9).

Right after it, the other three fast gates run and every one of the four is named with its exit code
(check-rules, check-contracts, check-documents, assert-portable); a gate that cannot run is named
'unavailable' with the reason. Those three are advisory - they never block and never change the exit code.

The version pair is raised here, not by hand. A commit carrying anything consumers run is shipped by
the plugin version and nothing else, so tools/bump-canon-version.ps1 writes CANON_VERSION and
.claude-plugin/plugin.json before staging. The rule used to live in prose in three canon documents and
was missed anyway - on 2026-09-03 with the harness lock fix, and again on 2026-09-07 with three
spec_catalog files - each time leaving every consumer on the cached copy of the previous version while
this script and `claude plugin update` both reported success. -NoVersionBump is for a commit that ships
nothing to a consumer.

  pwsh -File deploy.ps1                      # gate, bump, stage, confirm, commit, push
  pwsh -File deploy.ps1 "Fix the digest"     # same, with an explicit commit message
  pwsh -File deploy.ps1 -DryRun              # gate + show what would be committed and bumped, change nothing; also
                                             # lists the release suites changed since their last recorded pass
  pwsh -File deploy.ps1 -Yes                 # no prompt (for a scheduled or piped run)
  pwsh -File deploy.ps1 -NoVersionBump       # commit without raising the version
  pwsh -File deploy.ps1 -NoPluginUpdate      # push, but leave this machine's plugin where it is
  pwsh -File deploy.ps1 -AllowNew            # accept a new file or folder at the repo root (see below)

With no message the commit subject is generated, not a date: the ids of the tickets the deploy carries and
the first title ('CANONR-0201, CANONR-0203: <title>'). A ticket is one whose PLAN ledger row reached
Implemented, Verified, BlockNeedUserTest or Partial since the last deploy commit, or one named in an
unpushed commit subject; when neither names any, the ids with a ledger row in the added diff lines. The
commit body holds one 'id: title' line per ticket, and the publish row of the release ledger (RELEASES.md
History, Note) holds the ids. Only when no id is found is the subject built from the subjects of the local
commits not yet on the remote, the changed rule documents by name, and a count of the other changed paths
per top-level folder ('rules: AUTHOR, TESTING_AND_QA; tools 2, skills 1'). The subject line is also the
note of the release-ledger build row, and the body names the plugin version the commit raised.
'Canon update <date>' remains only for a change set that is nothing but the deploy's own bookkeeping (the
version pair, docs/releases/).

A NEW untracked path ships only when it lies inside a top-level folder that already holds tracked files
(rules, skills, hooks, tools, templates, docs ..), or inside .muse-plugin/. Any other new root path stops the deploy
before anything is written: staging is `git add -A`, so a stray root file - another tool's history dump,
a scratch script - used to ride into the plugin payload of every consumer. Add it to .gitignore, or pass
-AllowNew when it is meant to ship. Modified tracked files and new files inside those folders stage as before.

After the push, on main and when this machine's plugin cache is behind the pushed version, it runs
`claude plugin marketplace update sza-unified-rules` and `claude plugin update sza@sza-unified-rules`
and checks that the cache reached the version. A failure there only warns and prints the commands to
run by hand; it never changes the exit code, because the commit is already on the remote. Open Claude
sessions keep what they loaded - restart them.

The same step then runs for ZCode when the plugin is installed there (its own cache under .zcode), with
ZCode's own CLI under ZCode's runtime, and for Muse Code when the plugin is installed there, with the binary
.muse-version names; the same rules apply, and -NoPluginUpdate skips all three.

When the version was raised and this machine's plugin reached it, the deploy also ships the canon's own release
package: tools/harness/spec_catalog/ship-package.ps1 records the finished rows of the plan as a shipment on their
ledger rows, advances current-next-release by one (TASK-FLOW 0.55 rule 16), and archives the Verified tickets a
recorded shipment proves. Best effort, like the release-ledger steps.

Exit codes: 0 = pushed, or nothing to push; 1 = gate failed, the version bump failed, a git step
failed, or a new path at the repo root (without -AllowNew); 2 = cannot verify (not a repo, gate script
missing, no remote, version files unreadable).
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Message,
    [switch]$DryRun,
    [switch]$Yes,
    [switch]$NoVersionBump,
    [switch]$NoPluginUpdate,
    [switch]$AllowNew
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$filedoCliLib = Join-Path $root 'tools\harness\lib\filedo-cli.ps1'
# native-guard: runs before the library is loaded
if (Test-Path -LiteralPath $filedoCliLib -PathType Leaf) { . $filedoCliLib }
else {
    function Test-SzaFileDoPath {
        param([string]$Path, [string]$PathType = 'Any')
        Test-Path -LiteralPath $Path -PathType $PathType # native-guard: standalone copy without the library
    }
    function Test-SzaFileDoPaths {
        param([AllowEmptyCollection()][object[]]$Path, [string]$PathType = 'Any')
        foreach ($p in $Path) { Test-SzaFileDoPath -Path $p -PathType $PathType }
    }
}

function Fail([string]$text, [int]$code) {
    Write-Host "deploy: $text" -ForegroundColor Red
    exit $code
}

# A porcelain line is 'XY path', and a rename is 'XY old -> new'; the new path is the one that ships.
function Get-PendingPath([string]$line) {
    $path = $line.Substring(3).Trim()
    $arrow = $path.IndexOf(' -> ')
    if ($arrow -ge 0) { $path = $path.Substring($arrow + 4) }
    return $path.Trim('"')
}

# Everything in this repo reaches a consumer through the plugin payload except the files below, so the
# question is which paths do NOT ship rather than which do: a new shipped directory then defaults to
# being shipped, and forgetting to list it costs a harmless bump instead of an undelivered canon.
function Test-ShipsToConsumers([string[]]$paths) {
    $exempt = @('README.md', 'LICENSE', 'CANON_VERSION', '.claude-plugin/plugin.json', '.gitignore')
    # A facts record (rules/contrib/<project>.md) is read by skills from the plugin cache, so it ships and
    # raises the version; only the dated history beside it, which no skill reads, is exempt.
    $exemptDirs = @('rules/contrib/history/', 'docs/releases/')
    foreach ($path in $paths) {
        $normalized = $path -replace '\\', '/'
        if ($exempt -contains $normalized) { continue }
        if ($exemptDirs | Where-Object { $normalized.StartsWith($_) }) { continue }
        return $true
    }
    return $false
}

# --- 0. The repo has to be a repo, with somewhere to push to. -------------------------------------
if (-not (Test-SzaFileDoPath -Path (Join-Path $root '.git'))) { Fail 'not a git repository' 2 }

$branch = (git -C $root rev-parse --abbrev-ref HEAD 2>$null)
if ($LASTEXITCODE -ne 0 -or -not $branch) { Fail 'cannot read the current branch' 2 }
if ($branch -eq 'HEAD') { Fail 'detached HEAD - check out a branch first' 2 }

$remote = (git -C $root remote 2>$null | Select-Object -First 1)
if (-not $remote) { Fail 'no remote configured - nothing to push to' 2 }

# --- 1. Gate. Not skippable. ----------------------------------------------------------------------
$gate = Join-Path $root 'tools\check-rules.ps1'
if (-not (Test-SzaFileDoPath -Path $gate)) { Fail 'tools/check-rules.ps1 is missing - cannot verify' 2 }

Write-Host 'deploy: running tools/check-rules.ps1' -ForegroundColor Cyan
& pwsh -NoProfile -File $gate
$gateCode = $LASTEXITCODE
if ($gateCode -eq 2) { Fail "the gate could not verify the canon (exit 2) - fix that before deploying" 2 }
if ($gateCode -ne 0) { Fail "the gate found violations (exit $gateCode) - nothing was staged" 1 }

# The four fast gates (CLAUDE.md "Working here") are named at every deploy, so a red one cannot sit for
# weeks as somebody else's problem (2026-10-28 .. 11-10: assert-portable and check-documents were red and
# called "not mine" in 17 reports). The canon gate above already blocked on anything but 0; the other three
# are advisory - the contracts catalog lives outside this repo, so a machine without
# P:\Contracts must still be able to ship a rule fix - and a gate that cannot run is reported as
# 'unavailable', never silently skipped. Nothing here changes the exit code.
function Invoke-FastGateReport {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][int]$CanonCode,
        [Parameter(Mandatory)][string]$ContractsRoot,
        [string]$Pwsh = 'pwsh',
        [string[]]$PythonCandidates = @('py', 'python')
    )
    $python = $PythonCandidates | Where-Object { Get-Command $_ -ErrorAction SilentlyContinue } | Select-Object -First 1
    $gates = @(
        @{ Name = 'check-contracts'; Script = 'tools\check-contracts.ps1'; Tool = $Pwsh; Args = @('-NoProfile', '-File', '{script}', '-CatalogRoot', $ContractsRoot); Needs = $ContractsRoot; NeedsText = "contracts catalog $ContractsRoot is not there" }
        @{ Name = 'check-documents'; Script = 'tools\docs\check-documents.py'; Tool = $python; Args = @('{script}'); ToolText = "none of $($PythonCandidates -join ', ') is on PATH" }
        @{ Name = 'assert-portable'; Script = 'tools\harness\assert-portable.ps1'; Tool = $Pwsh; Args = @('-NoProfile', '-File', '{script}') }
    )
    $report = @([pscustomobject]@{ name = 'check-rules'; code = $CanonCode; state = if ($CanonCode -eq 0) { 'ok' } else { 'red' }; why = '' })
    $scriptThere = @(Test-SzaFileDoPaths -Path @($gates | ForEach-Object { Join-Path $Root $_.Script }))
    $needsThere = -not $ContractsRoot -or (Test-SzaFileDoPath -Path $ContractsRoot)
    $gateIndex = -1
    foreach ($gate in $gates) {
        $gateIndex++
        $script = Join-Path $Root $gate.Script
        $why = ''
        if (-not $scriptThere[$gateIndex]) { $why = "$($gate.Script) is missing" }
        elseif (-not $gate.Tool) { $why = $gate['ToolText'] }
        elseif (-not (Get-Command $gate.Tool -ErrorAction SilentlyContinue)) { $why = "'$($gate.Tool)' is not on PATH" }
        elseif ($gate['Needs'] -and -not $needsThere) { $why = $gate['NeedsText'] }
        if ($why) {
            $report += [pscustomobject]@{ name = $gate.Name; code = $null; state = 'unavailable'; why = $why }
            continue
        }
        $argList = @($gate.Args | ForEach-Object { $_ -replace '\{script\}', $script })
        try {
            $out = @(& $gate.Tool @argList 2>&1)
            $code = $LASTEXITCODE
        }
        catch {
            $report += [pscustomobject]@{ name = $gate.Name; code = $null; state = 'unavailable'; why = $_.Exception.Message }
            continue
        }
        $tail = if ($code -ne 0) { (@($out | ForEach-Object { "$_" } | Where-Object { $_.Trim() } | Select-Object -Last 3) -join "`n") } else { '' }
        $report += [pscustomobject]@{ name = $gate.Name; code = $code; state = if ($code -eq 0) { 'ok' } else { 'red' }; why = $tail }
    }
    foreach ($item in $report) {
        $shown = if ($null -eq $item.code) { 'unavailable' } else { "exit $($item.code)" }
        $color = if ($item.state -eq 'ok') { 'Green' } else { 'Yellow' }
        Write-Host "deploy:   $($item.name.PadRight(16)) $shown$(if ($item.state -eq 'unavailable') { " - $($item.why)" })" -ForegroundColor $color
        if ($item.state -eq 'red' -and $item.why) { ($item.why -split "`n") | ForEach-Object { Write-Host "deploy:     $_" } }
    }
    return $report
}

$ctrRoot = if ($env:SZA_CONTRACTS_ROOT) { $env:SZA_CONTRACTS_ROOT } else { 'P:\Contracts' }
Write-Host 'deploy: fast gates (the canon gate blocked above; the rest are advisory)' -ForegroundColor Cyan
$fastGates = @(Invoke-FastGateReport -Root $root -CanonCode $gateCode -ContractsRoot $ctrRoot)
$notGreen = @($fastGates | Where-Object { $_.state -ne 'ok' })
if ($notGreen.Count -gt 0) {
    Write-Host "deploy: $($notGreen.Count) of $($fastGates.Count) fast gates are red or unavailable ($(($notGreen | ForEach-Object { $_.name }) -join ', ')) - not a blocker here, but fix them" -ForegroundColor Yellow
}

# A dry run also names the release suites that are behind the code (information only, no suite is run).
if ($DryRun) {
    $tierScript = Join-Path $root 'tools\tests\run-tier.ps1'
    if (Test-SzaFileDoPath -Path $tierScript) {
        Write-Host 'deploy: DRY RUN - release suites behind their last recorded pass (information, not a block)' -ForegroundColor Cyan
        & pwsh -NoProfile -File $tierScript -Stale
    }
}

# --- 2. Look at what would go in, without touching the index yet. ---------------------------------
# `git status --porcelain` already honours .gitignore and lists untracked files, so the preview and
# the -DryRun path never have to stage anything to find out what they would stage.
$pending = @(git -C $root status --porcelain)
if ($LASTEXITCODE -ne 0) { Fail 'cannot read the working tree status' 2 }
if ($pending.Count -eq 0) {
    Write-Host 'deploy: nothing to commit, working tree clean' -ForegroundColor Green
    exit 0
}

# --- 2b. A new path outside the payload folders does not ship by accident. ------------------------
# Untracked paths ('??') whose first segment is not a top-level folder that already holds tracked files.
# Everything inside such a folder still defaults to shipped (the reason Test-ShipsToConsumers names), so a
# new shipped directory under rules/, skills/, tools/ .. is never left out; only the repo root is fenced.
function Get-StrayNewPath {
    param([string[]]$Lines, [string[]]$TrackedRoots)
    foreach ($line in $Lines) {
        if ($line.Length -lt 4) { continue }
        # A new path is an untracked one ('??') or one already in the index as added, renamed or copied - an
        # editor's stage-all must not carry a stray root file past this check. An untracked line never holds a
        # rename arrow, so its path is taken as written.
        $untracked = $line.StartsWith('??')
        if (-not $untracked -and 'ARC'.IndexOf($line[0]) -lt 0 -and 'ARC'.IndexOf($line[1]) -lt 0) { continue }
        $path = if ($untracked) { $line.Substring(3).Trim().Trim('"') } else { Get-PendingPath $line }
        $path = $path -replace '\\', '/'
        $first = ($path -split '/')[0]
        if ($path.Contains('/') -and $TrackedRoots -contains $first) { continue }
        $path
    }
}
# The folders of the last commit, not of the index: one staged file under a brand-new root folder must not make
# that folder a payload root. An unborn branch has none. .muse-plugin is named outright: it is the Muse Code
# manifest, part of the payload from its first commit.
$trackedRoots = @(git -C $root ls-tree -d --name-only HEAD 2>$null | ForEach-Object { "$_".Trim('"') } | Where-Object { $_ }) + '.muse-plugin'
$strayNew = @(Get-StrayNewPath -Lines $pending -TrackedRoots $trackedRoots)
if ($strayNew.Count -gt 0 -and -not $AllowNew) {
    Fail "new path(s) outside the payload folders: $($strayNew -join ', ') - add each to .gitignore, or pass -AllowNew if it is meant to ship. Nothing was staged or bumped." 1
}

# Best-effort release-ledger step: missing script, non-zero exit, or exception warns and never fails the deploy.
function Invoke-ReleaseLedgerStep {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string[]]$Arguments,
        [string]$Pwsh = 'pwsh',
        [string]$ScriptRel = 'tools\harness\releases\release-ledger.ps1',
        [string]$Label = 'release-ledger'
    )
    $script = Join-Path $Root $ScriptRel
    if (-not (Test-SzaFileDoPath -Path $script -PathType Leaf)) {
        Write-Host "deploy: $Label skipped ($ScriptRel not found)" -ForegroundColor Yellow
        return 'missing'
    }
    $prevEap = $ErrorActionPreference
    # The root is pinned for the child: a caller in the same process (consolidate-close after spec-draft) may
    # have left SZA_PROJECT_ROOT on another project, and the step would then read that project's channels.
    $prevRoot = $env:SZA_PROJECT_ROOT
    try {
        $ErrorActionPreference = 'Continue'
        $env:SZA_PROJECT_ROOT = $Root
        $out = @(& $Pwsh -NoProfile -File $script @Arguments 2>&1)
        $code = $LASTEXITCODE
    }
    catch {
        Write-Host "deploy: $Label failed - $($_.Exception.Message)" -ForegroundColor Yellow
        return 'failed'
    }
    finally {
        $ErrorActionPreference = $prevEap
        $env:SZA_PROJECT_ROOT = $prevRoot
    }
    if ($code -ne 0) {
        $detail = (@($out | ForEach-Object { "$_" } | Where-Object { $_.Trim() } | Select-Object -Last 2) -join '; ')
        Write-Host "deploy: $Label exited $code$(if ($detail) { " - $detail" })" -ForegroundColor Yellow
        return 'failed'
    }
    foreach ($line in @($out | ForEach-Object { "$_" } | Where-Object { $_.Trim() })) {
        Write-Host "deploy:   $line" -ForegroundColor DarkGray
    }
    return 'ok'
}

function Get-DeployTickets {
    # The tickets this deploy carries, sorted by id, each with the title of its ledger row (empty when it has
    # none - never the slug, which may hold the owner's own words). Two direct sources are joined: the ledger
    # rows that stand at a finished status and were written in or after the minute of -Since (the last deploy
    # commit), and the ids in the unpushed commit subjects. Only when both are silent are the added diff lines
    # read, and then only for ids that have a row: new text also cites old tickets.
    param(
        [object[]]$Rows = @(),
        [string]$Since = '',
        [string[]]$Subjects = @(),
        [string[]]$AddedLines = @()
    )
    $idPattern = '\bCANONR-\d{4}\b'
    $field = { param($row, $name) $p = $row.PSObject.Properties[$name]; if ($p) { "$($p.Value)" } else { '' } }
    $titles = @{}
    foreach ($row in $Rows) { $titles[(& $field $row 'id')] = (& $field $row 'title') }
    $found = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::Ordinal)

    if ($Since) {
        $at = [datetimeoffset]::Parse($Since, [cultureinfo]::InvariantCulture).LocalDateTime
        $floor = $at.AddTicks(-($at.Ticks % [TimeSpan]::TicksPerMinute))   # the ledger keeps minutes only
        foreach ($row in $Rows) {
            if (@('Implemented', 'Verified', 'BlockNeedUserTest', 'Partial') -cnotcontains (& $field $row 'status')) { continue }
            $updated = [datetime]::MinValue
            if (-not [datetime]::TryParseExact((& $field $row 'updated'), 'yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture, 'None', [ref]$updated)) { continue }
            $id = & $field $row 'id'
            if ($updated -ge $floor -and $id -cmatch "^$idPattern$") { $null = $found.Add($id) }
        }
    }
    foreach ($match in [regex]::Matches(($Subjects -join "`n"), $idPattern)) { $null = $found.Add($match.Value) }
    if ($found.Count -eq 0) {
        foreach ($match in [regex]::Matches(($AddedLines -join "`n"), $idPattern)) {
            if ($titles.ContainsKey($match.Value)) { $null = $found.Add($match.Value) }
        }
    }
    foreach ($id in $found) {
        [pscustomobject]@{ id = $id; title = ("$($titles[$id])" -replace '[\x00-\x1F\x7F]+', ' ').Trim() }
    }
}

function Get-DeployChangeNote {
    # One line that says what this deploy carries. With tickets it is their ids and the first title
    # ('CANONR-0201, CANONR-0203: <title>'). Without any it is built from what the script already holds: the
    # subjects of the local commits not yet on the remote, the rule documents that changed, and a count of the
    # other changed paths per top-level folder. An explicit message replaces all of it. The line becomes the
    # commit subject and the note of the release-ledger build row. The
    # deploy's own bookkeeping (the version pair, docs/releases/) is not counted. Double quotes and a leading
    # hyphen are removed because the line travels as one argument of `pwsh -File`, where a value that starts
    # with a hyphen binds as a parameter name.
    param(
        [string]$Message = '',
        [string[]]$Paths = @(),
        [string[]]$Subjects = @(),
        [object[]]$Tickets = @(),
        [int]$MaxSubjects = 4
    )
    $parts = [System.Collections.Generic.List[string]]::new()
    if ($Message -and $Message.Trim()) {
        $parts.Add((($Message.Trim() -split '\r?\n')[0]))
    }
    elseif ($Tickets.Count -gt 0) {
        $ids = @($Tickets | ForEach-Object { $_.id }) -join ', '
        $parts.Add($(if ($Tickets[0].title) { "${ids}: $($Tickets[0].title)" } else { $ids }))
    }
    else {
        $kept = @($Subjects | ForEach-Object { "$_".Trim() } | Where-Object { $_ -and $_ -notmatch '^Canon update \d{4}-\d{2}-\d{2}$' } | Select-Object -Unique)
        $extra = $kept.Count - $MaxSubjects
        if ($extra -gt 0) { $kept = @($kept | Select-Object -First $MaxSubjects) + "+$extra more" }
        foreach ($subject in $kept) { $parts.Add($subject) }

        $ruleDocs = [System.Collections.Generic.List[string]]::new()
        $counts = @{}
        foreach ($raw in $Paths) {
            $path = ("$raw" -replace '\\', '/').Trim()
            if (-not $path) { continue }
            if ($path -eq 'CANON_VERSION' -or $path -eq '.claude-plugin/plugin.json' -or $path.StartsWith('docs/releases/')) { continue }
            if ($path -match '^rules/([^/]+)\.md$') {
                if (-not $ruleDocs.Contains($Matches[1])) { $ruleDocs.Add($Matches[1]) }
                continue
            }
            $key = if ($path.StartsWith('rules/contrib/')) { 'contrib' } elseif ($path.Contains('/')) { ($path -split '/')[0] } else { 'root' }
            $counts[$key] = 1 + [int]$counts[$key]
        }
        if ($ruleDocs.Count -gt 0) { $parts.Add('rules: ' + (@($ruleDocs | Sort-Object) -join ', ')) }
        $countText = @($counts.GetEnumerator() | Sort-Object @{ Expression = 'Value'; Descending = $true }, @{ Expression = 'Key'; Descending = $false } | ForEach-Object { "$($_.Key) $($_.Value)" }) -join ', '
        if ($countText) { $parts.Add($countText) }
    }
    $line = ($parts -join '; ') -replace '[\x00-\x1F\x7F]+', ' ' -replace '"', "'" -replace ' {2,}', ' '
    return $line.Trim().TrimStart('-').Trim()
}

$unpushed = @(git -C $root log --reverse --format=%s "${remote}/${branch}..HEAD" 2>$null)
if ($LASTEXITCODE -ne 0) { $unpushed = @() }   # a branch never pushed has no remote ref: git answers 128
$changedPaths = @($pending | ForEach-Object { Get-PendingPath $_ })
$tickets = @()
# A change set that is only the deploy's own bookkeeping carries no ticket. Read here, before the ledger step.
if (Get-DeployChangeNote -Paths $changedPaths -Subjects $unpushed) {
    try {
        $journal = Join-Path $root 'PLAN\spec-catalog.jsonl'
        $rows = @(if (Test-SzaFileDoPath -Path $journal -PathType Leaf) {
                $journalLines = if (Test-Path -LiteralPath 'function:Get-SzaFileDoTextLines') { Get-SzaFileDoTextLines -Path $journal } else { Get-Content -LiteralPath $journal -Encoding utf8 }
                $journalLines | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json }
            })
        $lastDeploy = "$(git -C $root log -1 '--grep=^Plugin version ' --format=%cI 2>$null)"
        $added = @(git -C $root diff HEAD --unified=0 -- . ':(exclude)docs/releases' 2>$null | Where-Object { $_ -match '^\+(?!\+\+)' })
        $tickets = @(Get-DeployTickets -Rows $rows -Since $lastDeploy -Subjects $unpushed -AddedLines $added)
    }
    catch { Write-Host "deploy: the ticket ids were not collected - $($_.Exception.Message)" -ForegroundColor Yellow }
}
$changeNote = Get-DeployChangeNote -Message $Message -Paths $changedPaths -Subjects $unpushed -Tickets $tickets

# --- 2a. Raise the version pair, before staging, so both files ride in this commit. ----------------
$bumpedVersion = $null
$ships = Test-ShipsToConsumers (@($pending) | ForEach-Object { Get-PendingPath $_ })
if ($NoVersionBump) {
    Write-Host 'deploy: -NoVersionBump - the version pair is left where it is' -ForegroundColor Yellow
} elseif (-not $ships) {
    Write-Host 'deploy: nothing in this change set reaches a consumer - no version bump' -ForegroundColor Yellow
} else {
    $bump = Join-Path $root 'tools\bump-canon-version.ps1'
    if (-not (Test-SzaFileDoPath -Path $bump)) { Fail 'tools/bump-canon-version.ps1 is missing - cannot verify the version pair' 2 }
    if ($DryRun) { & pwsh -NoProfile -File $bump -DryRun } else { & pwsh -NoProfile -File $bump }
    $bumpCode = $LASTEXITCODE
    if ($bumpCode -ne 0) { Fail "the version bump failed (exit $bumpCode) - nothing was staged" $bumpCode }

    if (-not $DryRun) {
        $pluginJsonPath = Join-Path $root '.claude-plugin/plugin.json'
        $pluginText = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $pluginJsonPath -PreserveEol } else { Get-Content -LiteralPath $pluginJsonPath -Raw }
        if ($pluginText -match '"version"\s*:\s*"([^"]+)"') { $bumpedVersion = $Matches[1] }
        if ($bumpedVersion) {
            $ledgerArgs = @('build', '-Package', 'sza', '-Kind', 'release', '-Version', $bumpedVersion)
            if ($changeNote) { $ledgerArgs += @('-Note', $changeNote) }
            $null = Invoke-ReleaseLedgerStep -Root $root -Arguments $ledgerArgs
        }
    }

    # The two version files (and the release ledger) are themselves changes; re-read so they appear in the preview and reach git add.
    $pending = @(git -C $root status --porcelain)
    if ($LASTEXITCODE -ne 0) { Fail 'cannot re-read the working tree status after the version bump' 2 }
}

Write-Host ''
Write-Host "deploy: $($pending.Count) change(s) on '$branch' -> $remote" -ForegroundColor Cyan
$pending | ForEach-Object { Write-Host "  $_" }
Write-Host ''

$commitBody = @()
if (-not $Message) {
    # No message given: the generated line is the subject. A line too long for a subject is cut there and
    # carried whole in the body.
    if ($changeNote) {
        $Message = $changeNote
        if ($Message.Length -gt 72) {
            $Message = $changeNote.Substring(0, 70).TrimEnd() + '..'
            $commitBody += $changeNote
        }
    }
    else {
        $Message = "Canon update $(Get-Date -Format 'yyyy-MM-dd')"
    }
}
if ($tickets.Count -gt 0) {
    $commitBody += @($tickets | ForEach-Object { if ($_.title) { "$($_.id): $($_.title)" } else { $_.id } }) -join "`n"
}
if ($bumpedVersion) { $commitBody += "Plugin version $bumpedVersion" }   # `git log --grep <version>` then finds the commit

if ($DryRun) {
    Write-Host "deploy: DRY RUN - would commit with message: $Message" -ForegroundColor Yellow
    foreach ($paragraph in $commitBody) { Write-Host $paragraph }
    Write-Host "deploy: DRY RUN - would push to $remote/$branch. Nothing was staged." -ForegroundColor Yellow
    exit 0
}

# --- 3. Confirm. Pushing is one-way; the default branch deserves a second look. --------------------
if (-not $Yes) {
    $default = (git -C $root symbolic-ref --quiet --short "refs/remotes/$remote/HEAD" 2>$null) -replace "^$remote/", ''
    $target = if ($default -and $branch -eq $default) { "$remote/$branch (the DEFAULT branch)" } else { "$remote/$branch" }
    # ${target} braced on purpose: "$target?" would parse the '?' as part of the variable name.
    $answer = Read-Host "deploy: commit and push $($pending.Count) change(s) to ${target}? [y/N]"
    if ($answer -notmatch '^(y|yes)$') {
        Write-Host 'deploy: aborted. Nothing was staged.' -ForegroundColor Yellow
        exit 0
    }
}

# --- 4. Stage, commit, push. ----------------------------------------------------------------------
# The same fence once more, on a fresh status: the bump, the ledger step and the prompt took time, and the file
# this guards against is written by another program whenever it starts.
$strayLate = @(Get-StrayNewPath -Lines @(git -C $root status --porcelain) -TrackedRoots $trackedRoots)
if ($strayLate.Count -gt 0 -and -not $AllowNew) {
    Fail "new path(s) outside the payload folders appeared after the first check: $($strayLate -join ', ') - nothing was staged; the version pair is already raised, so ignore the path and run the deploy again." 1
}
git -C $root add -A
if ($LASTEXITCODE -ne 0) { Fail 'git add failed' 1 }

$commitArgs = @('-m', $Message)
foreach ($paragraph in $commitBody) { $commitArgs += @('-m', $paragraph) }
git -C $root commit @commitArgs
if ($LASTEXITCODE -ne 0) { Fail 'git commit failed - staging left in place' 1 }

git -C $root push $remote $branch
if ($LASTEXITCODE -ne 0) { Fail "git push failed - the commit exists locally, push it by hand" 1 }

$sha = (git -C $root rev-parse --short HEAD)
Write-Host ''
Write-Host "deploy: pushed $sha to $remote/$branch - $Message" -ForegroundColor Green

# --- 5. Bring this machine's plugin cache to the version just pushed. ------------------------------
# The cache is a directory named for the version, so "is this machine current" is readable without a
# network call. The update is part of the deploy because it was the step left to the operator and the one
# that was forgotten: the push succeeded and the machine kept running the previous copy (2026-10-29: three
# deploys in, the cache still held the version from before the first). Two calls, in this order - the
# marketplace refresh is what makes the new version visible, the plugin update is what installs it.
# Only on main: the marketplace is a GitHub source with no ref and follows main, so an update after a push
# from another branch delivers nothing. This never fails the deploy - the commit is on the remote either
# way - it says what happened and prints the manual commands when it could not finish. The new version is
# loaded by a session that starts after this; an open one keeps what it loaded.
function Update-PluginCache {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Branch,
        [string]$CacheRoot = (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.claude\plugins\cache\sza-unified-rules\sza'),
        [string]$Cli = 'claude',
        [string[]]$CliPrefix = @(),
        [hashtable]$CliEnv = @{},
        [string]$Product = 'Claude',
        [string]$Manual = 'claude plugin marketplace update sza-unified-rules; claude plugin update sza@sza-unified-rules',
        [switch]$Skip
    )
    if (-not (Test-SzaFileDoPath -Path $CacheRoot)) { return 'no-cache' }
    $pluginJsonPath = Join-Path $Root '.claude-plugin/plugin.json'
    $pluginText = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $pluginJsonPath -PreserveEol } else { Get-Content -LiteralPath $pluginJsonPath -Raw }
    if ($pluginText -match '"version"\s*:\s*"([^"]+)"') { $pushed = $Matches[1] } else { return 'no-version' }

    $newest = {
        $dirNames = if (Test-Path -LiteralPath 'function:Get-SzaFileDoChildDirectories') {
            @(Get-SzaFileDoChildDirectories -Path $CacheRoot | ForEach-Object { Split-Path -Leaf $_ })
        } else {
            @(Get-ChildItem -LiteralPath $CacheRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
        }
        $dirNames |
            Sort-Object -Property { try { [version]$_ } catch { [version]'0.0.0' } } |
            Select-Object -Last 1
    }
    $cached = & $newest
    if (-not $cached -or $cached -eq $pushed) { return 'current' }

    Write-Host ''
    Write-Host "deploy: the $Product plugin cache on this machine is at $cached, the canon is now at $pushed" -ForegroundColor Yellow
    if ($Skip) {
        Write-Host "deploy: -NoPluginUpdate - run: $Manual" -ForegroundColor Yellow
        return 'skipped'
    }
    if ($Branch -ne 'main') {
        Write-Host "deploy: this was pushed from '$Branch' and the marketplace follows main - fast-forward main and push it, then run: $Manual" -ForegroundColor Yellow
        return 'not-main'
    }
    if (-not (Get-Command $Cli -ErrorAction SilentlyContinue)) {
        Write-Host "deploy: '$Cli' is not on PATH - run: $Manual" -ForegroundColor Yellow
        return 'no-cli'
    }

    Write-Host "deploy: updating the $Product plugin on this machine" -ForegroundColor Cyan
    $before = @{}
    try {
        foreach ($name in $CliEnv.Keys) {
            $before[$name] = [Environment]::GetEnvironmentVariable($name)
            [Environment]::SetEnvironmentVariable($name, [string]$CliEnv[$name])
        }
        # The pipe also makes PowerShell wait for a GUI-subsystem executable (ZCode.exe).
        & $Cli @CliPrefix plugin marketplace update sza-unified-rules | Out-Host
        & $Cli @CliPrefix plugin update 'sza@sza-unified-rules' | Out-Host
    }
    catch { Write-Host "deploy: the $Product plugin update failed - $($_.Exception.Message)" -ForegroundColor Yellow }
    finally {
        foreach ($name in @($before.Keys)) { [Environment]::SetEnvironmentVariable($name, $before[$name]) }
    }

    $cached = & $newest
    if ($cached -eq $pushed) {
        Write-Host "deploy: this machine now has plugin $pushed in $Product - restart open $Product sessions to load it" -ForegroundColor Green
        return 'updated'
    }
    Write-Host "deploy: the $Product cache is still at $cached, the canon is at $pushed - run: $Manual" -ForegroundColor Yellow
    return 'stale'
}

# ZCode (z.ai) keeps its own copy of the plugin. Its CLI is a script inside the app and runs only under the app's
# own runtime: under a system Node it exits 0 and does nothing (2026-11-25). A machine where the plugin was never
# installed into ZCode has no cache folder, and the step is silent there.
function Get-ZCodeUpdateArgs {
    param(
        [string]$AppRoot = (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Programs\ZCode'),
        [string]$HomeRoot = [Environment]::GetFolderPath('UserProfile')
    )
    $exe = Join-Path $AppRoot 'ZCode.exe'
    $script = Join-Path $AppRoot 'resources\glm\zcode.cjs'
    $run = "& '$exe' '$script' plugin"
    return @{
        Product   = 'ZCode'
        CacheRoot = Join-Path $HomeRoot '.zcode\cli\plugins\cache\sza-unified-rules\sza'
        Cli       = $exe
        CliPrefix = @($script)
        CliEnv    = @{ ELECTRON_RUN_AS_NODE = '1' }
        Manual    = "`$env:ELECTRON_RUN_AS_NODE='1'; $run marketplace update sza-unified-rules | Out-Host; $run update sza@sza-unified-rules | Out-Host; Remove-Item Env:ELECTRON_RUN_AS_NODE"
    }
}

$cacheState = Update-PluginCache -Root $root -Branch $branch -Skip:$NoPluginUpdate
if ($bumpedVersion -and $cacheState -in @('updated', 'current')) {
    $publishArgs = @(
        'publish', '-Key', 'marketplace', '-Version', $bumpedVersion, '-State', 'live',
        '-Ref', $sha, '-Url', 'https://github.com/SerZhyAle/sza-unified-rules/blob/main/.claude-plugin/plugin.json'
    )
    # The history row of RELEASES.md says which tickets the version carries.
    if ($tickets.Count -gt 0) { $publishArgs += @('-Note', (@($tickets | ForEach-Object { $_.id }) -join ', ')) }
    $null = Invoke-ReleaseLedgerStep -Root $root -Arguments $publishArgs
    # TASK-FLOW 0.55 rule 16, steps 2 and 3: this deploy released everything finished in the tree, so the ready rows
    # leave the plan, current-next-release advances by 1, and the verified tickets leave the ledger. Best effort like
    # the ledger steps: a problem warns and never changes
    # the exit code. The project root is pinned for the child, because the harness would otherwise take the first
    # profile above the caller's working directory.
    $prevProjectRoot = $env:SZA_PROJECT_ROOT
    try {
        $env:SZA_PROJECT_ROOT = $root
        $null = Invoke-ReleaseLedgerStep -Root $root -Label 'ship-package' -ScriptRel 'tools\harness\spec_catalog\ship-package.ps1' -Arguments @('-Version', $bumpedVersion)
    }
    finally { $env:SZA_PROJECT_ROOT = $prevProjectRoot }
}
$zcode = Get-ZCodeUpdateArgs
$null = Update-PluginCache -Root $root -Branch $branch -Skip:$NoPluginUpdate @zcode

# Muse Code keeps its own copy, of the package .muse-plugin/plugin.json describes, and records what it holds in
# installed.json; a machine where the plugin was never installed into Muse has no record, and the step is silent
# there. The binary is the one .muse-version names, never the `muse` shim: the shim updates Muse itself.
function Update-MusePlugin {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Branch,
        [string]$DataRoot = $(if ($env:XDG_DATA_HOME) { $env:XDG_DATA_HOME } else { Join-Path ([Environment]::GetFolderPath('UserProfile')) '.local\share' }),
        [string]$AppRoot = (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Programs\muse'),
        [string]$Cli,
        [switch]$Skip
    )
    $record = Join-Path $DataRoot 'muse\plugins\installed.json'
    $installed = {
        try {
            $recText = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $record -PreserveEol } else { Get-Content -LiteralPath $record -Raw }
            "$(($recText | ConvertFrom-Json).plugins.sza.version)"
        }
        catch { '' }
    }
    if (-not (Test-SzaFileDoPath -Path $record)) { return 'not-installed' }
    $held = & $installed
    if (-not $held) { return 'not-installed' }
    $pluginJsonPath = Join-Path $Root '.claude-plugin/plugin.json'
    $pluginText = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $pluginJsonPath -PreserveEol } else { Get-Content -LiteralPath $pluginJsonPath -Raw }
    if ($pluginText -match '"version"\s*:\s*"([^"]+)"') { $pushed = $Matches[1] } else { return 'no-version' }
    if ($held -eq $pushed) { return 'current' }

    $manual = 'muse plugins marketplace update sza-unified-rules; muse plugins update sza'
    Write-Host ''
    Write-Host "deploy: the Muse plugin copy on this machine is at $held, the canon is now at $pushed" -ForegroundColor Yellow
    if ($Skip) {
        Write-Host "deploy: -NoPluginUpdate - run: $manual" -ForegroundColor Yellow
        return 'skipped'
    }
    if ($Branch -ne 'main') {
        Write-Host "deploy: this was pushed from '$Branch' and the marketplace follows main - fast-forward main and push it, then run: $manual" -ForegroundColor Yellow
        return 'not-main'
    }
    if (-not $Cli) {
        $state = Join-Path $AppRoot '.muse-version'
        if (Test-SzaFileDoPath -Path $state) {
            $stateText = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $state -PreserveEol } else { Get-Content -LiteralPath $state -Raw }
            $Cli = Join-Path $AppRoot "muse-bin-$($stateText.Trim()).exe"
        }
    }
    if (-not $Cli -or -not (Get-Command $Cli -ErrorAction SilentlyContinue)) {
        Write-Host "deploy: the Muse binary was not found - run: $manual" -ForegroundColor Yellow
        return 'no-cli'
    }

    Write-Host 'deploy: updating the Muse plugin on this machine' -ForegroundColor Cyan
    try {
        & $Cli plugins marketplace update sza-unified-rules | Out-Host
        & $Cli plugins update sza | Out-Host
    }
    catch { Write-Host "deploy: the Muse plugin update failed - $($_.Exception.Message)" -ForegroundColor Yellow }

    $held = & $installed
    if ($held -eq $pushed) {
        Write-Host "deploy: this machine now has plugin $pushed in Muse - a hook this version added runs only after: muse plugins approve sza" -ForegroundColor Green
        return 'updated'
    }
    Write-Host "deploy: the Muse copy is still at $held, the canon is at $pushed - run: $manual" -ForegroundColor Yellow
    return 'stale'
}
$null = Update-MusePlugin -Root $root -Branch $branch -Skip:$NoPluginUpdate

# Antigravity loads sza through junctions under ~/.gemini/config/plugins/sza; keep its manifest, CANON_VERSION and hooks.json in step.
function Sync-AgyPluginManifest {
    param(
        [Parameter(Mandatory)][string]$Root,
        [string]$AgyPluginDir = (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.gemini\config\plugins\sza'),
        [switch]$Skip
    )
    if ($Skip) { return 'skipped' }
    $agyManifest = Join-Path $AgyPluginDir 'plugin.json'
    if (-not (Test-SzaFileDoPath -Path $agyManifest -PathType Leaf)) { return 'absent' }
    try {
        $srcPath = Join-Path $Root '.claude-plugin/plugin.json'
        $srcText = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $srcPath -PreserveEol } else { Get-Content -LiteralPath $srcPath -Raw }
        if ($srcText -notmatch '"version"\s*:\s*"([^"]+)"') { return 'no-version' }
        $pushed = $Matches[1]
        $agyText = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $agyManifest -PreserveEol } else { Get-Content -LiteralPath $agyManifest -Raw }
        if ($agyText -match '"version"\s*:\s*"([^"]+)"' -and $Matches[1] -ne $pushed) {
            $updated = [regex]::Replace($agyText, '("version"\s*:\s*")[^"]+(")', "`${1}$pushed`${2}", 1)
            if (Test-Path -LiteralPath 'function:Set-SzaFileDoText') { Set-SzaFileDoText -Path $agyManifest -Content $updated -Replace }
            else { [IO.File]::WriteAllText($agyManifest, $updated, (New-Object System.Text.UTF8Encoding $false)) }
            Write-Host "deploy: synced Antigravity sza plugin manifest to $pushed" -ForegroundColor Green
        }
        $canonSrc = Join-Path $Root 'CANON_VERSION'
        if (Test-SzaFileDoPath -Path $canonSrc -PathType Leaf) {
            $canonDst = Join-Path $AgyPluginDir 'CANON_VERSION'
            if (Test-Path -LiteralPath 'function:Copy-SzaFileDoItem') { Copy-SzaFileDoItem -Source $canonSrc -Destination $canonDst -Replace -Permanent }
            else { Copy-Item -LiteralPath $canonSrc -Destination $canonDst -Force }
        }
        $hooksSrc = Join-Path $Root 'templates/agy-hooks.json'
        if (Test-SzaFileDoPath -Path $hooksSrc -PathType Leaf) {
            $hooksDst = Join-Path $AgyPluginDir 'hooks.json'
            $hooksTplText = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $hooksSrc -PreserveEol } else { Get-Content -LiteralPath $hooksSrc -Raw }
            $hooksTplNorm = ($hooksTplText -replace "`r`n", "`n").TrimEnd("`n") + "`n"
            $hooksCurNorm = $null
            if (Test-SzaFileDoPath -Path $hooksDst -PathType Leaf) {
                $hooksCurText = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $hooksDst -PreserveEol } else { Get-Content -LiteralPath $hooksDst -Raw }
                $hooksCurNorm = ($hooksCurText -replace "`r`n", "`n").TrimEnd("`n") + "`n"
            }
            if ($hooksCurNorm -cne $hooksTplNorm) {
                if (Test-Path -LiteralPath 'function:Set-SzaFileDoText') { Set-SzaFileDoText -Path $hooksDst -Content $hooksTplNorm -Replace }
                else { [IO.File]::WriteAllText($hooksDst, $hooksTplNorm, (New-Object System.Text.UTF8Encoding $false)) }
                Write-Host 'deploy: synced Antigravity sza hooks.json from templates/agy-hooks.json' -ForegroundColor Green
            }
        }
        return 'synced'
    }
    catch {
        Write-Host "deploy: Antigravity sza manifest sync skipped - $($_.Exception.Message)" -ForegroundColor Yellow
        return 'failed'
    }
}
$null = Sync-AgyPluginManifest -Root $root -Skip:$NoPluginUpdate
exit 0
