# release-queue.ps1 - operator CLI for the release plan: the queue file and the two views the ledger renders.
#
# The plan answers "what ships in which release package, in what order" - a question status alone cannot answer.
# One home per fact (TASK-FLOW rules 14-16, amended 0.52):
#
#   catalog (PLAN/spec-catalog.jsonl)  owns  status, priority, dates - and, for finished work, its package, its place
#                                            and the history of what shipped
#   queue   (PLAN/RELEASE_QUEUE.md)    owns  release assignment + local fallback order of unfinished work
#
# The finished content and the shipment history are views rendered from the ledger (-Show Ready | Done). The files an
# older tool kept them in are read once into the ledger and never written again.
#
# Every catalog mutation reconciles the plan automatically (Write-Catalog in _lib.ps1), so no skill needs to know
# these files exist. That sync never reorders rows: a script may add, update a status/date, move a row between the
# queue file and the finished side, or drop an archived ticket, but the sequence itself stays untouched.
#
# Actions:
#   -Reconcile            Force a sync against the catalog now (the automatic path, on demand). It holds the
#                         catalog lock for the read and the rewrite of the ledger and the queue file, like every
#                         mutator; the portfolio projection is refreshed after the lock is released.
#   -SyncLeases           Refresh only the live `[taken ...]` occupancy markers in the queue file (and the
#                         portfolio projection when the queue file changed), without touching the ledger.
#                         Called by locks/ticket-lease.ps1 on lease mutations (CANONR-0394).
#   -Validate [-Json]     Report drift: unknown tickets, duplicates, status mismatches. It compares the plan with
#                         the catalog, and the catalog does not know the queue file's packages, so a clean -Validate
#                         says nothing about package membership: a row moved to the wrong package validates clean.
#                         Before a queue mutator, copy the file; after it, diff membership against the copy (PLAN/ is
#                         often outside git). It ends with a `note` line when ready ledger rows are on neither side and
#                         record no shipment - not drift, and no exit code: they shipped before the plan recorded it,
#                         or the ledger was never seeded (-Seed). For registered projects it also warns about
#                         obsolete work-order headers and ordering comments; these are advisory (no exit-code change).
#                         With -Json it emits structured JSON diagnostics (problems, counts, syntaxWarnings,
#                         orderWarnings, missingFile, unlistedReadyCount) with the same exit codes (0/1/2).
#   -MoveTicket <id>      Safely reorder a ticket or move it across existing release packages (or `--` unscheduled)
#                         under the catalog lock, then refresh the portfolio projection after releasing the lock.
#                         Preserves owner `#` comments, blank lines, preamble prose, existing headings, and line
#                         endings verbatim. Refuses unknown ticket IDs and non-existent numeric target packages with
#                         exit 1 (never auto-inventing release packages; `--` is always accepted).
#         -Delta N        Move N ticket positions up (-1) or down (+1) inside the ticket's current package.
#         -BeforeTicket X Place the ticket directly before anchor ticket X.
#         -AfterTicket X  Place the ticket directly after anchor ticket X.
#         -Position Top|Bottom  Move to the top or bottom of the current or -ToPackage package.
#         -ToPackage P    Move to existing numeric package P or `--` unscheduled (under pwsh -File pass
#                         -ToPackage:-- so PowerShell does not parse bare -- as a parameter name).
#   -Show Ready | Done    Print a view rendered from the ledger: the finished content by package, or what shipped,
#                         newest block first. Writes nothing.
#   -Seed -Release N [-Since "<yyyy-MM-dd HH:mm>"] [-Apply]
#                         The one-off that moves an existing ledger onto the plan (S0151). The sync never adds a READY
#                         ticket that stands on neither side (it shipped earlier, is the premise); for a project that
#                         adopts the plan with built, unshipped work already in its ledger that is false. The seed,
#                         over the active ledger:
#                           - puts every ready ticket on neither side whose ledger `updated` is at or after -Since
#                             (every one of them when -Since is absent) into package N of the finished side, in id
#                             order; a ticket that records a shipment is left out;
#                           - splits a hand-kept queue file by status the way the sync does, and brings the owner's
#                             `#` group comment lines along: a ready row goes to the finished side, in its own package,
#                             under the same comment (the queue file keeps its comments);
#                           - adds the unfinished tickets that are listed nowhere to the queue at the open package;
#                           - prints what it added, moved and left out, and why.
#                         A dry run unless -Apply is given: without it nothing is written, and the output is exactly
#                         what -Apply would do. With -Apply it holds the catalog lock for the read and the rewrite,
#                         like -Reconcile. Nothing existing is reordered and no row changes its package. -Since reads
#                         the same stamp the ledger keeps (`yyyy-MM-dd HH:mm`, or a bare `yyyy-MM-dd` for midnight);
#                         name the time of the last release.
#   -List [-Release N] [-Ready] [-WithLeases]
#                         Print the queue (-Ready: the finished side), optionally one release block. -WithLeases marks
#                         each taken row inline and appends the holder detail block.
#   -SetCurrent N         Point the "current-next-release:" marker at package N. A label only: the queue
#                         ranking reads package headings and line order, never this marker. Holds the
#                         catalog lock for the read and the rewrite, like -Reconcile (S0144).
#   -Ship -Release N      Record all finished rows of numeric packages <= N under release N on their ledger rows
#                         and advance current-next-release unconditionally to N+1. Refuses if -Release does not match
#                         current-next-release or if N was already shipped (TASK-FLOW 0.55). Holds the catalog lock
#                         from the first read to the last write (S0144).
#         [-Version X]    Stamp the shipment with the released version name.
#         [-Exclude A,B]  Leave the named ready rows out of the shipment (CANONR-0334): each keeps its package on
#                         the ledger row and ships with the next release, because the marker advances past it as
#                         always. An id that names no ready row with a numeric package <= N is refused with exit 1,
#                         a dry run included, so a typo cannot ship a ticket that stayed out.
#         [-DryRun]       Show what -Ship would record, change nothing.
#         [-KeepCurrent]  Retired (TASK-FLOW 0.55): refused with exit 1.
#
# Usage:
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -Reconcile
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -Show Done
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -Seed -Release 14 -Since "2026-11-13 01:30"
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -Seed -Release 14 -Since "2026-11-13 01:30" -Apply
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -MoveTicket S0123 -Delta -1
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -MoveTicket S0123 -ToPackage 30 -Position Top
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -Validate -Json
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -List -Release 30
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -MoveTicket S0123 -Delta -1
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -MoveTicket S0123 -ToPackage 30 -Position Top
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -Validate -Json
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -List -Release 30 -WithLeases
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -Ship -Release 30 -Version 2.60.7300.900
#   pwsh -NoProfile -File scripts/spec_catalog/release-queue.ps1 -Ship -Release 30 -Version 2.60.7300.900 -Exclude S0123,S0124
#
# Exit codes:
#   0  success (for -Validate: no drift).
#   1  error, or -Validate found drift.
#   2  cannot verify - PLAN/RELEASE_QUEUE.md is missing (seed it before using the queue). -List and -Show are
#      the exceptions: a missing plan file lists as empty and exits 0.
[CmdletBinding(DefaultParameterSetName = 'List')]
param(
    [Parameter(ParameterSetName = 'Reconcile')][switch] $Reconcile,
    [Parameter(ParameterSetName = 'SyncLeases')][switch] $SyncLeases,
    [Parameter(ParameterSetName = 'Validate', Mandatory = $true)][switch] $Validate,
    [Parameter(ParameterSetName = 'Validate')][switch] $Json,
    [Parameter(ParameterSetName = 'MoveTicket', Mandatory = $true)][string] $MoveTicket,
    [Parameter(ParameterSetName = 'MoveTicket')][Nullable[int]] $Delta = $null,
    [Parameter(ParameterSetName = 'MoveTicket')][string] $BeforeTicket = '',
    [Parameter(ParameterSetName = 'MoveTicket')][string] $AfterTicket = '',
    [Parameter(ParameterSetName = 'MoveTicket')][ValidateSet('', 'Top', 'Bottom')][string] $Position = '',
    [Parameter(ParameterSetName = 'MoveTicket')][string] $ToPackage = '',
    [Parameter(ParameterSetName = 'List')][switch] $List,
    # List the finished side (rendered from the ledger) instead of the work-remaining queue.
    [Parameter(ParameterSetName = 'List')][switch] $Ready,
    # Mark each taken row inline, and append a read-only projection of active ticket leases.
    [Parameter(ParameterSetName = 'List')][switch] $WithLeases,
    [Parameter(ParameterSetName = 'SetCurrent', Mandatory = $true)][int] $SetCurrent,
    [Parameter(ParameterSetName = 'Ship', Mandatory = $true)][switch] $Ship,
    [Parameter(ParameterSetName = 'Ship', Mandatory = $true)]
    [Parameter(ParameterSetName = 'Seed', Mandatory = $true)]
    [Parameter(ParameterSetName = 'List')][string] $Release = '',
    [Parameter(ParameterSetName = 'Ship')][string] $Version = '',
    # CANONR-0334: comma-separated ticket ids to leave out of the shipment; each keeps its package and ships with
    # the next release. An id that names no ready row with a numeric package <= -Release refuses the ship.
    [Parameter(ParameterSetName = 'Ship')][string] $Exclude = '',
    [Parameter(ParameterSetName = 'Ship')][switch] $DryRun,
    [Parameter(ParameterSetName = 'Ship')][switch] $KeepCurrent,
    [Parameter(ParameterSetName = 'Seed', Mandatory = $true)][switch] $Seed,
    # Print one view the ledger renders: the finished content (Ready) or the shipment history (Done).
    [Parameter(ParameterSetName = 'Show', Mandatory = $true)][ValidateSet('Ready', 'Done')][string] $Show,
    # The time of the last release, in the ledger's own stamp shape; ready tickets last updated before it are left out.
    [Parameter(ParameterSetName = 'Seed')][string] $Since = '',
    # Write the seed. Without it the action is a dry run.
    [Parameter(ParameterSetName = 'Seed')][switch] $Apply,
    [switch] $Sync,
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

. (Join-Path $PSScriptRoot '..\_profile.ps1')

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lib.ps1')
$script:SzaWriteSync = [bool]$Sync
Repair-PendingOverviewRefresh -Quiet:($PSCmdlet.ParameterSetName -in @('List', 'Show', 'Validate'))

trap {
    Write-Error $_ -ErrorAction Continue
    exit 1
}

$queuePath = Get-ReleaseQueuePath
# A listing of a plan file that does not exist yet is an empty listing (TASK-FLOW rules 15 and 35), the
# way every write path already treats it. The other actions need the file to act on or to compare with,
# so they keep saying "cannot verify".
if (-not (Test-SzaFileDoPath -Path $queuePath) -and @('List', 'Show', 'SyncLeases') -notcontains $PSCmdlet.ParameterSetName) {
    if ($PSCmdlet.ParameterSetName -eq 'Validate' -and $Json) {
        $missingPayload = [ordered]@{
            ok                 = $false
            status             = 'missing'
            exitCode           = 2
            queuePath          = (Get-SzaPath 'releaseQueue' -Relative)
            missingFile        = $true
            ticketCount        = 0
            currentRelease     = $null
            unlistedReadyCount = 0
            problems           = @()
            counts             = [ordered]@{
                totalProblems    = 0
                duplicateLines   = 0
                notInCatalog     = 0
                statusDrift      = 0
                reopenedOnReady  = 0
                renamedSpec      = 0
                missingFromQueue = 0
                syntaxWarnings   = 0
                orderWarnings    = 0
            }
            syntaxWarnings     = @()
            orderWarnings      = @()
            registeredProject  = $null
            error              = "Release queue not found: $queuePath"
        }
        Write-Output ($missingPayload | ConvertTo-Json -Depth 6)
        exit 2
    }
    Write-Error "Release queue not found: $queuePath" -ErrorAction Continue
    exit 2
}

function Get-QueueTickets {
    param([Parameter(Mandatory)][AllowEmptyCollection()] $Lines)
    return @($Lines | Where-Object { $_.Kind -eq 'ticket' })
}

function Get-ActiveTicketLeases {
    $leaseScript = (Get-SzaHarnessScript 'locks/ticket-lease.ps1')
    $fixturePath = (Get-SzaEnv 'TICKET_LEASE_STATUS_FIXTURE')
    if (-not [string]::IsNullOrWhiteSpace($fixturePath)) {
        if (-not (Test-SzaFileDoPath -Path $fixturePath)) {
            throw "Ticket lease fixture not found: $fixturePath"
        }
        $raw = Get-SzaFileDoText -Path $fixturePath
        if (-not $raw) { return @() }
        return @($raw | ConvertFrom-Json)
    }
    $raw = & { Set-StrictMode -Off; & $leaseScript -Verb Status -Json }
    if ($LASTEXITCODE -ne 0) {
        throw "ticket-lease Status failed with exit code $LASTEXITCODE"
    }
    if (-not $raw) { return @() }
    return @($raw | ConvertFrom-Json)
}

switch ($PSCmdlet.ParameterSetName) {

    'SyncLeases' {
        # CANONR-0394: refresh only the live `[taken ...]` markers in PLAN/RELEASE_QUEUE.md (and the portfolio
        # projection when the queue file changed), without rewriting spec-catalog.jsonl.
        if ((Get-SzaEnv 'SKIP_RELEASE_QUEUE') -or -not (Test-SzaFileDoPath -Path $queuePath)) { exit 0 }
        $changed = $false
        Enter-CatalogLock
        try {
            if (Test-SzaFileDoPath -Path $queuePath) {
                $before = Get-SzaFileDoText -Path $queuePath -PreserveEol
                $lines = Read-ReleaseQueue
                $after = Format-ReleaseFilePayload -Lines $lines -RefreshLeases
                if ($after -cne $before) {
                    $tmp = "$queuePath.tmp"
                    Set-SzaFileDoText -Path $tmp -Content $after -Replace
                    Move-ReplaceFile -Source $tmp -Destination $queuePath
                    $changed = $true
                }
            }
        }
        finally { Exit-CatalogLock }
        if ($changed) { Sync-PortfolioProjection }
        exit 0
    }

    'Reconcile' {
        # Under the catalog lock every mutator holds (S1437): the catalog read and the rewrite of the ledger and
        # the queue file are one critical section. Without it, a mutator that wrote the catalog and re-rendered the
        # plan files between this read and this write would be overwritten by this older snapshot - the lost
        # update the lock exists to stop. run-spec-queue.ps1 calls this branch after a forced lease release,
        # while sibling instances keep writing the same catalog, so the race is real there.
        #
        # The portfolio projection is not part of the critical section: it is a `pq sync` child that may start
        # insert.ps1 or update.ps1 (rules 65 and 68), and both take this mutex, which a child cannot win while
        # its parent holds it. So the sync below is told to skip it, and it runs after Exit-CatalogLock - the
        # order _block-links-hook.ps1 keeps for the same reason.
        $before = 0
        $after = 0
        $dropped = 0
        Enter-CatalogLock
        try {
            $records = Read-Catalog
            $before = @(Get-QueueTickets -Lines (Read-ReleaseQueue)).Count
            Write-Catalog -Records $records -SkipProjection
            $after = @(Get-QueueTickets -Lines (Read-ReleaseQueue)).Count
            $dropped = Get-ReleaseQueueDuplicatesDropped
        }
        finally { Exit-CatalogLock }
        Sync-PortfolioProjection
        Write-Output ("release-queue: reconciled - {0} ticket(s) before, {1} after" -f $before, $after)
        # The counts above cover the QUEUE file only, so a duplicate collapsed on the finished side
        # moves neither number - reporting it separately is the only proof the repair happened.
        if ($dropped -gt 0) {
            Write-Output ("release-queue: removed {0} duplicate line(s)" -f $dropped)
        }
        exit 0
    }

    'MoveTicket' {
        # Hold the catalog lock across read and atomic write; refresh the portfolio projection only after
        # Exit-CatalogLock so a child sync cannot deadlock against the parent's mutex.
        $moveRes = $null
        $changed = $false
        Enter-CatalogLock
        try {
            $before = Get-SzaFileDoText -Path $queuePath -PreserveEol
            $moveRes = Invoke-ReleaseQueueMoveOnText -RawText $before -TicketId $MoveTicket `
                -Delta $Delta -BeforeTicket $BeforeTicket -AfterTicket $AfterTicket `
                -Position $Position -ToPackage $ToPackage
            if ($moveRes.Ok -and $moveRes.Changed) {
                $tmp = "$queuePath.tmp"
                Set-SzaFileDoText -Path $tmp -Content $moveRes.Text -Replace
                Move-ReplaceFile -Source $tmp -Destination $queuePath
                Clear-SzaJsonlCache -Path $queuePath
                $changed = $true
            }
        }
        finally { Exit-CatalogLock }
        if (-not $moveRes.Ok) {
            Write-Error $moveRes.Error -ErrorAction Continue
            exit 1
        }
        if ($changed) {
            Sync-PortfolioProjection
            if ($moveRes.FromPackage -cne $moveRes.ToPackage) {
                Write-Output ("release-queue: moved {0} ({1} -> {2})" -f $moveRes.TicketId, $moveRes.FromPackage, $moveRes.ToPackage)
            } else {
                Write-Output ("release-queue: reordered {0} in package {1}" -f $moveRes.TicketId, $moveRes.ToPackage)
            }
        } else {
            Write-Output ("release-queue: move - {0} unchanged (package {1})" -f $moveRes.TicketId, $moveRes.ToPackage)
        }
        exit 0
    }

    'Validate' {
        # With the old files' facts imported in memory, so a shipment not yet written to its row still counts.
        $records = (Read-PlanRecords).Active
        $byId = @{}
        foreach ($r in $records) { $byId[$r.id] = $r }

        $queueLines = Read-ReleaseQueue
        $tickets = @()
        $tickets += Get-QueueTickets -Lines $queueLines
        $readyIds = @{}
        foreach ($t in @(Get-QueueTickets -Lines (Read-ReleaseReady))) { $tickets += $t; $readyIds[$t.Id] = $true }
        $problems = New-Object System.Collections.Generic.List[string]
        $problemItems = New-Object System.Collections.Generic.List[object]
        $seen = @{}

        foreach ($t in $tickets) {
            if ($seen.ContainsKey($t.Id)) {
                $msg = "duplicate line: $($t.Ticket)"
                $problems.Add($msg)
                $problemItems.Add([ordered]@{ kind = 'duplicate'; ticket = [string]$t.Ticket; id = [string]$t.Id; message = $msg })
                continue
            }
            $seen[$t.Id] = $true
            if (-not $byId.ContainsKey($t.Id)) {
                $msg = "not in the active catalog (archived or deleted?): $($t.Ticket)"
                $problems.Add($msg)
                $problemItems.Add([ordered]@{ kind = 'notInCatalog'; ticket = [string]$t.Ticket; id = [string]$t.Id; message = $msg })
                continue
            }
            $rec = $byId[$t.Id]
            if ($rec.status -ne $t.Status) {
                $msg = "status drift: $($t.Ticket) queue='$($t.Status)' catalog='$($rec.status)'"
                $problems.Add($msg)
                $problemItems.Add([ordered]@{ kind = 'statusDrift'; ticket = [string]$t.Ticket; id = [string]$t.Id; queueStatus = [string]$t.Status; catalogStatus = [string]$rec.status; message = $msg })
            }
            elseif ($readyIds.ContainsKey($t.Id) -and -not (Test-ReleaseReadyStatus -Status $rec.status)) {
                $msg = "reopened ticket still on the finished side: $($t.Ticket) [$($rec.status)]"
                $problems.Add($msg)
                $problemItems.Add([ordered]@{ kind = 'reopenedOnReady'; ticket = [string]$t.Ticket; id = [string]$t.Id; catalogStatus = [string]$rec.status; message = $msg })
            }
            $expected = Get-TicketBaseName -File $rec.file
            if ($expected -ne $t.Ticket) {
                $msg = "renamed spec file: queue='$($t.Ticket)' catalog='$expected'"
                $problems.Add($msg)
                $problemItems.Add([ordered]@{ kind = 'renamedSpec'; ticket = [string]$t.Ticket; id = [string]$t.Id; expectedTicket = [string]$expected; message = $msg })
            }
        }

        $unlisted = 0
        foreach ($r in $records) {
            # A ready ticket in neither file shipped in an earlier package - not drift. It is counted, though
            # (S0151): in a project that adopted the plan files with built, unshipped work already in its ledger
            # the same state is a release content that is incomplete, and the line above would hide it.
            if (Test-ReleaseReadyStatus -Status $r.status) {
                if (-not $seen.ContainsKey($r.id) -and @(Get-RecordShipments -Record $r).Count -eq 0) { $unlisted++ }
                continue
            }
            if (-not $seen.ContainsKey($r.id)) {
                $baseName = Get-TicketBaseName -File $r.file
                $msg = "missing from the queue: $baseName [$($r.status)]"
                $problems.Add($msg)
                $problemItems.Add([ordered]@{ kind = 'missingFromQueue'; ticket = [string]$baseName; id = [string]$r.id; catalogStatus = [string]$r.status; message = $msg })
            }
        }

        # Collect syntax diagnostics on the queue file snapshot (advisory: does not change exit code).
        $syntaxWarnings = [Collections.Generic.List[object]]::new()
        $seenAnyHeading = $false
        $seenHeadings = @{}
        $idFragment = Get-SzaTicketIdFragment
        $malformedTicketPattern = '^' + $idFragment + '(?:[_:\s]|$)'
        for ($i = 0; $i -lt $queueLines.Count; $i++) {
            $line = $queueLines[$i]
            $lineNo = $i + 1
            if ($line.Kind -eq 'ticket') {
                if (-not $seenAnyHeading) {
                    $syntaxWarnings.Add([ordered]@{ kind = 'ticketBeforeHeading'; line = $lineNo; message = "line ${lineNo}: ticket '$($line.Ticket)' appears before any package heading" })
                }
                continue
            }
            $text = [string]$line.Text
            $heading = Get-ReleaseSectionHeading -Text $text
            if ($null -ne $heading) {
                $seenAnyHeading = $true
                if ($seenHeadings.ContainsKey($heading)) {
                    $syntaxWarnings.Add([ordered]@{ kind = 'duplicateHeading'; line = $lineNo; message = "line ${lineNo}: duplicate package heading '$heading'" })
                } else {
                    $seenHeadings[$heading] = $true
                }
                continue
            }
            if (-not $seenAnyHeading) { continue }
            $trimmed = $text.Trim()
            if ($trimmed.Length -eq 0 -or $trimmed.StartsWith('#')) { continue }
            if ($trimmed -match $malformedTicketPattern) {
                $syntaxWarnings.Add([ordered]@{ kind = 'malformedTicketRow'; line = $lineNo; message = "line ${lineNo}: malformed ticket row '$trimmed'" })
            } else {
                $syntaxWarnings.Add([ordered]@{ kind = 'unrecognizedBodyLine'; line = $lineNo; message = "line ${lineNo}: unrecognized queue line '$trimmed'" })
            }
        }

        # The local file's prose can promise an order that the portfolio ignores for its named tickets.
        # Inspect the same snapshot as the drift check, and look up registration only when a warning is needed.
        $header = [Collections.Generic.List[string]]::new()
        $orderComments = [Collections.Generic.List[string]]::new()
        $orderCommentEntries = [Collections.Generic.List[object]]::new()
        $inHeader = $true
        for ($i = 0; $i -lt $queueLines.Count; $i++) {
            $line = $queueLines[$i]
            if ($line.Kind -eq 'ticket') { $inHeader = $false; continue }
            if ($null -ne (Get-ReleaseSectionHeading -Text $line.Text)) { $inHeader = $false }
            if ($inHeader) { $header.Add($line.Text) }
            if ($line.Text -match '^\s*#+\s*(?:\d+(?:[.)](?=\s|$)|\s*[-:])|(?:first|next|last|then|before|after)(?=\s|[:,.]|$)|.*\b(?:before|after|then)\b|.*\b(?:first|last|next)\s*(?:[,;:.!]|$))') {
                $commentText = "line $($i + 1): $($line.Text.Trim())"
                $orderComments.Add($commentText)
                $orderCommentEntries.Add([ordered]@{ kind = 'orderComment'; line = ($i + 1); message = "possible work-order comment at $commentText" })
            }
        }
        $legacyHeader = ($header -join ' ') -match '\bthe\s+owner\s+orders\s+the\s+work\s+here\s+and\s+only\s+here\b|\bwithin\s+a\s+package,?\s+the\s+runner\s+takes\s+rows\s+in\s+line\s+order\b'
        $orderWarnings = [Collections.Generic.List[object]]::new()
        $registeredProject = $null
        if ($legacyHeader -or $orderComments.Count -gt 0) {
            . (Join-Path $PSScriptRoot '_portfolio-order.ps1')
            $portfolio = Get-PortfolioQueueOrder -ProjectRoot (Get-SzaProjectRoot)
            if ($portfolio.key) {
                $registeredProject = [string]$portfolio.key
                if ($legacyHeader) {
                    $orderWarnings.Add([ordered]@{ kind = 'obsoleteHeader'; line = 1; message = 'obsolete work-order header: update it to describe the portfolio queue and local fallback.' })
                }
                foreach ($entry in $orderCommentEntries) { $orderWarnings.Add($entry) }
                if (-not $Json) {
                    Write-Output "release-queue: warning - registered project '$($portfolio.key)': PORTFOLIO_QUEUE.md orders its named tickets; local line order applies only to tickets that file does not name. Use Blocker: <id> for prerequisites (or Blocker: <repoKey>:<id> across projects)."
                    if ($legacyHeader) { Write-Output '  obsolete work-order header: update it to describe the portfolio queue and local fallback.' }
                    foreach ($comment in $orderComments) { Write-Output "  possible work-order comment at $comment" }
                }
            }
        }

        if ($Json) {
            $dupCount = @($problemItems | Where-Object { $_.kind -ceq 'duplicate' }).Count
            $notCatCount = @($problemItems | Where-Object { $_.kind -ceq 'notInCatalog' }).Count
            $driftCount = @($problemItems | Where-Object { $_.kind -ceq 'statusDrift' }).Count
            $reopenCount = @($problemItems | Where-Object { $_.kind -ceq 'reopenedOnReady' }).Count
            $renameCount = @($problemItems | Where-Object { $_.kind -ceq 'renamedSpec' }).Count
            $missingCount = @($problemItems | Where-Object { $_.kind -ceq 'missingFromQueue' }).Count
            $exitCode = if ($problemItems.Count -eq 0) { 0 } else { 1 }
            $payload = [ordered]@{
                ok                 = ($exitCode -eq 0)
                status             = $(if ($exitCode -eq 0) { 'ok' } else { 'drift' })
                exitCode           = $exitCode
                queuePath          = (Get-SzaPath 'releaseQueue' -Relative)
                missingFile        = $false
                ticketCount        = $tickets.Count
                currentRelease     = [string](Get-CurrentRelease -QueueLines $queueLines)
                unlistedReadyCount = $unlisted
                problems           = @($problemItems.ToArray())
                counts             = [ordered]@{
                    totalProblems    = $problemItems.Count
                    duplicateLines   = $dupCount
                    notInCatalog     = $notCatCount
                    statusDrift      = $driftCount
                    reopenedOnReady  = $reopenCount
                    renamedSpec      = $renameCount
                    missingFromQueue = $missingCount
                    syntaxWarnings   = $syntaxWarnings.Count
                    orderWarnings    = $orderWarnings.Count
                }
                syntaxWarnings     = @($syntaxWarnings.ToArray())
                orderWarnings      = @($orderWarnings.ToArray())
                registeredProject  = $registeredProject
            }
            Write-Output ($payload | ConvertTo-Json -Depth 6)
            exit $exitCode
        }

        if ($syntaxWarnings.Count -gt 0) {
            foreach ($sw in $syntaxWarnings) {
                Write-Output ("release-queue: syntax note - {0}" -f $sw.message)
            }
        }

        $unlistedNote = ''
        if ($unlisted -gt 0) {
            $unlistedNote = ("release-queue: note - {0} ready ledger row(s) are on neither side of the plan and record no shipment: shipped before the plan recorded it, or never seeded. -Seed -Release <N> [-Since ""<yyyy-MM-dd HH:mm>""] lists them and writes nothing without -Apply." -f $unlisted)
        }
        if ($problems.Count -eq 0) {
            Write-Output ("release-queue: OK - {0} ticket(s), no drift" -f $tickets.Count)
            if ($unlistedNote) { Write-Output $unlistedNote }
            exit 0
        }
        Write-Output ("release-queue: DRIFT - {0} problem(s)" -f $problems.Count)
        foreach ($p in $problems) { Write-Output "  $p" }
        if ($unlistedNote) { Write-Output $unlistedNote }
        Write-Output "Fix with: release-queue.ps1 -Reconcile"
        exit 1
    }

    'Seed' {
        # S0151. -Release is the package that takes the ready tickets listed nowhere: a number, because the ready
        # file holds finished content of a package that is going to ship, and `--` is never shipped.
        if ($Release -notmatch '^\d+$') {
            Write-Error "-Release must be a package number, got '$Release'" -ErrorAction Continue
            exit 1
        }
        # Not `$since`: PowerShell names are case-insensitive, and the parameter is a [string].
        $sinceMoment = $null
        if (-not [string]::IsNullOrWhiteSpace($Since)) {
            $sinceMoment = ConvertTo-ReleaseSeedMoment -Text $Since
            if ($null -eq $sinceMoment) {
                Write-Error "-Since must read 'yyyy-MM-dd HH:mm' or 'yyyy-MM-dd', got '$Since'" -ErrorAction Continue
                exit 1
            }
        }
        $report = $null
        # The read and, with -Apply, the rewrite of the plan are one critical section, as in -Reconcile. A dry
        # run takes the lock as well: a preview read between another writer's two files shows a state that never was.
        Enter-CatalogLock
        try {
            $records = Read-Catalog
            $report = Invoke-ReleaseSeed -Records $records -Release $Release -SinceMoment $sinceMoment -Apply:$Apply
        }
        finally { Exit-CatalogLock }
        if ($Apply) { Sync-PortfolioProjection }

        $queueRel = Get-SzaPath 'releaseQueue' -Relative
        $sinceText = if ($null -ne $sinceMoment) { $sinceMoment.ToString('yyyy-MM-dd HH:mm') } else { 'none' }
        if ($Apply) {
            Write-Output ("release-queue: seed - package {0}, since {1}" -f $Release, $sinceText)
        } else {
            Write-Output ("release-queue: seed - DRY RUN, nothing written (add -Apply to write); package {0}, since {1}" -f $Release, $sinceText)
        }
        if ($null -eq $sinceMoment) {
            Write-Output "  no -Since: every ready ticket listed nowhere is taken, shipped in an earlier package or not - name the time of the last release to leave those out"
        }
        foreach ($t in $report.Added) {
            Write-Output ("  add       {0,-48} {1,-17} updated {2}  -> ready, package {3}" -f $t.Ticket, $t.Status, $t.Updated, $Release)
        }
        foreach ($t in $report.Moved) {
            $groupText = ''
            if ($null -ne $t.Group) { $groupText = ('  under "{0}"' -f (([string] @($t.Group.Lines)[-1]).Trim())) }
            Write-Output ("  move      {0,-48} {1,-17} {2} -> ready, package {3}{4}" -f $t.Ticket, $t.Status, $queueRel, $t.Release, $groupText)
        }
        foreach ($t in $report.Returned) {
            Write-Output ("  back      {0,-48} {1,-17} ready -> {2}, package {3}" -f $t.Ticket, $t.Status, $queueRel, $t.Release)
        }
        foreach ($t in $report.QueueAdded) {
            Write-Output ("  new       {0,-48} {1,-17} -> {2}, package {3}" -f $t.Ticket, $t.Status, $queueRel, $t.Release)
        }
        foreach ($t in $report.LeftOut) {
            Write-Output ("  left out  {0,-48} {1,-17} updated {2}  - {3}" -f $t.Ticket, $t.Status, $t.Updated, $t.Reason)
        }
        $verb = if ($Apply) { 'added' } else { 'would add' }
        Write-Output ("release-queue: seed - {0} {1} ready ticket(s) to package {2}, moved {3} from the queue file, put {4} back in the queue, queued {5} new, left out {6}" -f `
                $verb, $report.Added.Count, $Release, $report.Moved.Count, $report.Returned.Count, $report.QueueAdded.Count, $report.LeftOut.Count)
        if ($report.DuplicatesDropped -gt 0) {
            Write-Output ("release-queue: seed - {0} duplicate line(s) collapsed" -f $report.DuplicatesDropped)
        }
        exit 0
    }

    'SetCurrent' {
        # S0144: under the catalog lock like every other writer of the plan. A mutator's Write-Catalog
        # re-renders this file from its own read, and an older snapshot written back here would undo that.
        Enter-CatalogLock
        $lines = Read-ReleaseQueue
        $updated = $false
        foreach ($line in $lines) {
            if ($line.Kind -eq 'verbatim' -and $line.Text -match '^\s*current-(?:next-)?release:\s*\d+\s*$') {
                $line.Text = "current-next-release: $SetCurrent"
                $updated = $true
            }
        }
        if (-not $updated) {
            Exit-CatalogLock
            Write-Error "No 'current-next-release:' marker in $queuePath" -ErrorAction Continue
            exit 1
        }
        Write-ReleaseQueue -Lines $lines
        Exit-CatalogLock
        Write-Output "release-queue: current release -> $SetCurrent"
        # S3273: the marker labels, it does not order. The bare confirmation above read as "the queue
        # now starts at N", while the runner never reads it - declaring a package current with a lower
        # package still open handed the runner the deferred work and both files looked correct.
        Write-Output 'release-queue: ranking is unaffected - the runner orders by package number ascending, then line order inside a package; the marker only labels the current release (new-ticket placement, the monitor line, the -Ship bump).'
        exit 0
    }

    'Show' {
        # The two views the ledger renders (TASK-FLOW 0.52). They write nothing.
        if ($Show -eq 'Ready') { Get-ReleaseReadyViewLines | ForEach-Object { Write-Output $_ } }
        else { Get-ReleaseDoneViewLines | ForEach-Object { Write-Output $_ } }
        exit 0
    }

    'Ship' {
        if ($KeepCurrent) {
            Write-Error "-KeepCurrent is retired (TASK-FLOW 0.55): every shipment spends its release number and advances current-next-release by 1" -ErrorAction Continue
            exit 1
        }
        $shipVersion = ''
        if (-not [string]::IsNullOrWhiteSpace($Version)) {
            $shipVersion = Resolve-ShipVersion -Version $Version
            if ($shipVersion -notmatch '^\d\S*$') {
                Write-Error "release-queue: -Version '$Version' is not a parsable release version (expected a leading digit, optional single 'v' prefix) - nothing shipped" -ErrorAction Continue
                exit 1
            }
        }
        # S0144: the read of the plan and its rewrite are one critical section under the catalog lock, as in
        # -Reconcile. No child is started in between, so the lock cannot starve one.
        Enter-CatalogLock
        $currentBefore = [string](Get-CurrentRelease)
        if ($currentBefore -notmatch '^\d+$' -or [int]$currentBefore -lt 1) {
            Exit-CatalogLock
            Write-Error "No positive numeric 'current-next-release:' marker in $queuePath (got '$currentBefore')" -ErrorAction Continue
            exit 1
        }
        if ($Release -cne $currentBefore) {
            Exit-CatalogLock
            Write-Error "release-queue: -Release '$Release' does not match current-next-release: $currentBefore (TASK-FLOW 0.55: only the current release package may ship)" -ErrorAction Continue
            exit 1
        }
        if (-not $DryRun) { Save-LegacyPlanImport }
        $plan = Read-PlanRecords
        $records = $plan.Active
        $highestShipped = Get-HighestShippedRelease -Records (@($records) + @($plan.Archived))
        if ($highestShipped -ge [int]$Release) {
            Exit-CatalogLock
            Write-Error "release-queue: release $Release was already shipped (highest shipped is $highestShipped; TASK-FLOW 0.55 forbids reusing release numbers)" -ErrorAction Continue
            exit 1
        }
        # The shipped content is the finished side - the queue holds what did NOT make it.
        # Late-finishing ready rows in earlier numeric packages (<= current release) ship under the current release number.
        $readyLines = Get-ReadyLinesFromRecords -Records $records
        if ($null -ne $plan.Import) { Add-ReadyRows -Target $readyLines -Additions $plan.Import.ReadyRows }
        $byId = @{}
        foreach ($r in $records) { $byId[[string]$r.id] = $r }
        $releaseNo = [int]$Release
        $candidates = @(Get-QueueTickets -Lines $readyLines |
                Where-Object { $_.Release -match '^\d+$' -and [int]$_.Release -le $releaseNo -and (Test-ReleaseReadyStatus -Status $byId[[string]$_.Id].status) })
        # CANONR-0334: -Exclude names ready rows that stay out of this shipment. Every named id must be a candidate:
        # an id that is not refuses the ship, so a typo cannot record a ticket as shipped that stayed out.
        $excludeIds = @{}
        if (-not [string]::IsNullOrWhiteSpace($Exclude)) {
            foreach ($token in ($Exclude -split ',')) {
                $name = $token.Trim()
                if ($name) { $excludeIds[$name] = $true }
            }
        }
        $candidateIds = @{}
        foreach ($row in $candidates) { $candidateIds[[string]$row.Id] = $true }
        $unknown = @($excludeIds.Keys | Where-Object { -not $candidateIds.ContainsKey($_) })
        if ($unknown.Count -gt 0) {
            Exit-CatalogLock
            Write-Error ("release-queue: -Exclude names id(s) that are not ready rows with a numeric package <= {0}: {1} - nothing shipped" -f $Release, ($unknown -join ', ')) -ErrorAction Continue
            exit 1
        }
        $shipping = @($candidates | Where-Object { -not $excludeIds.ContainsKey([string]$_.Id) })
        $excluded = @($candidates | Where-Object { $excludeIds.ContainsKey([string]$_.Id) })
        if ($shipping.Count -eq 0) {
            Exit-CatalogLock
            if ($excluded.Count -gt 0) {
                Write-Error "Nothing left to ship for release $Release - every ready row of the package was named in -Exclude" -ErrorAction Continue
            }
            else {
                Write-Error "Nothing ready for release $Release" -ErrorAction Continue
            }
            exit 1
        }
        # A left-out row keeps its package fields, so it is a ready row of a numeric package <= the new marker and
        # ships under the next release number - the same late-finish rule that picks it up in the first place.
        if ($excluded.Count -gt 0) {
            Write-Output ("release-queue: {0} ready row(s) left out by -Exclude, package kept for the next release: {1}" -f $excluded.Count, (($excluded | ForEach-Object { $_.Ticket }) -join ', '))
        }

        # Leftovers stay the owner's call: they are re-sorted into a later package by hand.
        $leftover = @(Get-QueueTickets -Lines (Read-ReleaseQueue) | Where-Object { $_.Release -match '^\d+$' -and [int]$_.Release -le $releaseNo })
        if ($leftover.Count -gt 0) {
            Write-Output ("release-queue: WARNING - {0} unfinished ticket(s) still assigned to release {1}:" -f $leftover.Count, $Release)
            foreach ($u in $leftover) { Write-Output ("  {0,-18} {1}" -f $u.Status, $u.Ticket) }
            Write-Output "  Move them to a later package (or --) in $(Get-SzaPath 'releaseQueue' -Relative); they do not ship."
        }

        if ($DryRun) {
            Exit-CatalogLock
            Write-Output ("release-queue: DRY RUN - would ship {0} ready ticket(s) of release {1}" -f $shipping.Count, $Release)
            if (-not $shipVersion) {
                Write-Output 'release-queue: note - no -Version given; shipment records would carry no release version and will not auto-archive'
            }
            exit 0
        }

        # One shipment block of the whole project, so a package shipped twice stays two blocks.
        $block = Get-NextShipBlock -Records (@($records) + @($plan.Archived))
        $title = Format-ShipTitle -Release $Release -Version $shipVersion -Date (Get-Today)
        $order = 0
        foreach ($row in $shipping) {
            $order++
            $record = $byId[[string]$row.Id]
            $entry = New-ShipmentEntry -Release $Release -Block $block -Order $order -Title $title `
                -Changed ([string]$row.Changed) -Status ([string]$record.status)
            Add-RecordShipment -Record $record -Shipment $entry
            Remove-PackageFields -Record $record
        }
        Write-Catalog -Records $records

        # Advance the marker, which lives in the queue - the file the owner plans in.
        $queueLines = Read-ReleaseQueue
        $nextRelease = $releaseNo + 1
        foreach ($line in $queueLines) {
            if ($line.Kind -eq 'verbatim' -and $line.Text -match '^\s*current-(?:next-)?release:\s*\d+\s*$') {
                $line.Text = "current-next-release: $nextRelease"
            }
        }
        Write-ReleaseQueue -Lines $queueLines
        Exit-CatalogLock

        Write-Output ("release-queue: shipped release {0} - {1} ticket(s) recorded as shipped in the ledger (view: -Show Done)" -f $Release, $shipping.Count)
        Write-Output ("release-queue: current release -> {0}" -f $nextRelease)
        if (-not $shipVersion) {
            Write-Output 'release-queue: note - shipped without -Version; shipment records carry no release version and will not auto-archive'
        }
        exit 0
    }

    default {
        $source = if ($Ready) { Read-ReleaseReady } else { Read-ReleaseQueue }
        # An empty result unrolls to $null at the call site, and `.Count` on $null throws under
        # StrictMode - the array is rebuilt here, not left to the -Release branch below.
        $tickets = @(Get-QueueTickets -Lines $source)
        if ($Release) { $tickets = @($tickets | Where-Object { $_.Release -eq $Release }) }
        # Read the leases once and use them twice. The inline marker answers "is anyone on this
        # right now" in the same scan as the plan itself - a lease lives minutes, so it can never
        # be written into the queue FILE, and a reader who has to consult a second block below
        # the table reads the plan and the occupancy as two separate questions. The block stays
        # because the marker deliberately omits what only matters once occupancy is established:
        # the full session id and host, needed before stealing or clearing a lease.
        $leaseById = @{}
        if ($WithLeases) {
            foreach ($lease in (Get-ActiveTicketLeases)) { $leaseById[[string] $lease.id] = $lease }
        }
        # S2852: the row no longer carries its package, so the listing prints the heading the file
        # prints. Without it a multi-package -List is a flat list of tickets whose package is
        # unknowable, which is the one thing this command is read for.
        $section = $null
        foreach ($t in $tickets) {
            $release = Format-ReleaseQueueSection -Release ([string] $t.Release)
            if ($release -ne $section) {
                Write-Output $release
                $section = $release
            }
            $row = Format-ReleaseQueueLine -Ticket $t.Ticket -Changed $t.Changed -Status $t.Status
            $ticketId = [string] $t.Id
            if ($leaseById.ContainsKey($ticketId)) {
                $lease = $leaseById[$ticketId]
                $sessionId = [string] $lease.sessionId
                # Probed, not read: `mine` is emitted by ticket-lease Status but absent from the
                # test fixture, and a bare read of a missing property throws under StrictMode.
                $mine = $false
                if ($lease.PSObject.Properties['mine']) { $mine = [bool] $lease.mine }
                $holder = if ($mine) {
                    'this session'
                } elseif ($sessionId.Length -ge 8) {
                    'session ' + $sessionId.Substring(0, 8)
                } else {
                    "session $sessionId"
                }
                $reason = if ([string]::IsNullOrWhiteSpace([string] $lease.reason)) { 'no reason given' } else { [string] $lease.reason }
                # Pad to a fixed column so the markers line up: the status column is ragged
                # (4 characters for 'Dead' against 17 for 'BlockNeedUserTest') and an unpadded
                # marker zig-zags across the block, which is the one thing this row is for.
                $row = '{0}[taken {1}m, {2}, {3}]' -f $row.PadRight($script:ReleaseQueueMarkerColumn), $lease.ageMinutes, $reason, $holder
            }
            Write-Output $row
        }
        Write-Output ("--- {0} ticket(s); current release: {1}" -f $tickets.Count, (Get-CurrentRelease))
        if ($WithLeases) {
            $visibleIds = @{}
            foreach ($ticket in $tickets) { $visibleIds[$ticket.Id] = $true }
            $leases = @($leaseById.Values | Where-Object { $visibleIds.ContainsKey([string] $_.id) } | Sort-Object id)
            Write-Output '--- active ticket leases'
            if ($leases.Count -eq 0) {
                Write-Output '(none)'
            } else {
                foreach ($lease in $leases) {
                    Write-Output ("[lease] {0} session={1} age={2}m liveness={3} reason={4}" -f `
                            $lease.id, $lease.sessionId, $lease.ageMinutes, $lease.liveness, $lease.reason)
                }
            }
        }
        exit 0
    }
}
