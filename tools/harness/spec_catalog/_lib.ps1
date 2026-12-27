# Shared helpers for spec_catalog scripts.
# Compatible with PowerShell 5.1 and 7+.

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoFileTime)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}
. (Join-Path $PSScriptRoot '..\_profile.ps1')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$libDir = $PSScriptRoot
if (-not $libDir) { $libDir = Split-Path -Parent $MyInvocation.MyCommand.Path }

# CANONR-1207: under Invoke-WithSpecCatalogReuse every function of this library is already visible from the caller's
# scope. A function's `$script:` variables resolve in the script that calls it, so this script gets its own fresh set,
# exactly the values a full load gives - never the caller's live ones: a held mutex or a pending projection stays with
# the writer that owns it.
$szaReuseToken = Get-Variable -Name SzaSpecCatalogReuse -ValueOnly -ErrorAction Ignore
if ($null -ne $szaReuseToken -and $szaReuseToken.LibDir -ceq $libDir -and $szaReuseToken.Context -ceq (Get-SzaReuseContext)) {
    $repoRoot = (Get-SzaProjectRoot)
    Initialize-SpecCatalogState -ReuseContext $szaReuseToken.CatalogContext
    return
}

function Invoke-WithSpecCatalogReuse {
    # Runs a harness script in this process without a second load of this library and of _profile.ps1. The token is a
    # local of this function, so it is visible to what the block runs and gone when the block returns.
    param([Parameter(Mandatory)][scriptblock] $ScriptBlock)
    $SzaSpecCatalogReuse = New-SzaReuseToken
    $SzaSpecCatalogReuse.LibDir = $libDir
    $SzaSpecCatalogReuse.CatalogContext = @{
        SpecCatalogDir       = (Get-SzaEnv 'SPEC_CATALOG_DIR')
        RepoRoot             = $script:RepoRoot
        CatalogPath          = $script:CatalogPath
        ArchivePath          = $script:ArchivePath
        BurnedIdsPath        = $script:BurnedIdsPath
        ReleaseQueuePath     = $script:ReleaseQueuePath
        ReleaseReadyPath     = $script:ReleaseReadyPath
        ReleaseQueueDonePath = $script:ReleaseQueueDonePath
        SpecsDirPath         = $script:SpecsDirPath
        StatusEnum           = $script:StatusEnum
        IdPattern            = $script:IdPattern
        FilePattern          = $script:FilePattern
    }
    & $ScriptBlock
}

function Initialize-SpecCatalogContext {
    param($ReuseContext = $null)
    if ($null -ne $ReuseContext -and [string]$ReuseContext.SpecCatalogDir -ceq [string](Get-SzaEnv 'SPEC_CATALOG_DIR')) {
        $script:RepoRoot             = $ReuseContext.RepoRoot
        $script:CatalogPath          = $ReuseContext.CatalogPath
        $script:ArchivePath          = $ReuseContext.ArchivePath
        $script:BurnedIdsPath        = $ReuseContext.BurnedIdsPath
        $script:ReleaseQueuePath     = $ReuseContext.ReleaseQueuePath
        $script:ReleaseReadyPath     = $ReuseContext.ReleaseReadyPath
        $script:ReleaseQueueDonePath = $ReuseContext.ReleaseQueueDonePath
        $script:SpecsDirPath         = $ReuseContext.SpecsDirPath
        $script:ReleaseQueueDuplicatesDropped = 0
        $script:ReleaseQueueMissingNoted = $false
        $script:ReleaseQueueLeaseMap = $null
        $script:StatusEnum           = $ReuseContext.StatusEnum
        $script:IdPattern            = $ReuseContext.IdPattern
        $script:FilePattern          = $ReuseContext.FilePattern
        return
    }
    $repoRoot = (Get-SzaProjectRoot)
    $script:RepoRoot = $repoRoot

    $script:CatalogPath = (Get-SzaPath 'journal')
    $script:ArchivePath = (Get-SzaPath 'journalArchive')
    $script:BurnedIdsPath = (Get-SzaPath 'burnedIds')
    if ((Get-SzaEnv 'SPEC_CATALOG_DIR')) {
        $altDir = (Get-SzaEnv 'SPEC_CATALOG_DIR')
        if (-not (Test-SzaFileDoPath -Path $altDir -PathType Container)) {
            throw "$(Get-SzaEnvName 'SPEC_CATALOG_DIR') points at '$altDir', which is not an existing directory."
        }
        $script:CatalogPath = Join-Path $altDir 'spec-catalog.jsonl'
        $script:ArchivePath = Join-Path $altDir 'spec-catalog-archive.jsonl'
        $script:BurnedIdsPath = Join-Path $altDir 'spec-catalog-burned-ids.jsonl'
    }
    $script:ReleaseQueuePath     = (Get-SzaPath 'releaseQueue')
    $script:ReleaseReadyPath     = (Get-SzaPath 'releaseReady')
    $script:ReleaseQueueDonePath = (Get-SzaPath 'releaseQueueDone')
    $script:SpecsDirPath         = (Get-SzaPath 'specsDir')
    $script:ReleaseQueueDuplicatesDropped = 0
    $script:ReleaseQueueMissingNoted = $false
    $script:ReleaseQueueLeaseMap = $null
    $script:StatusEnum       = @(Get-SzaProfileValue 'grammar.statusVocabulary')
    $script:IdPattern        = [string](Get-SzaProfileValue 'grammar.ticketIdPattern')
    $script:FilePattern      = [string](Get-SzaProfileValue 'grammar.specFilePattern')
}

$repoRoot = (Get-SzaProjectRoot)

# The leaf files below load _profile.ps1 for callers that use them alone; here it is loaded, so its caches stay.
$szaHeldReuseProfile = Get-Variable -Name SzaReuseProfile -Scope Local -ErrorAction Ignore
$SzaReuseProfile = $true

# S1621: the research-section parser lives in its own leaf file so preview.ps1 can load it
# WITHOUT this library. Re-exported from here unchanged, so every existing caller of
# Get-SpecSectionLines / Get-OpenStatusPattern / Get-ResearchSectionHeadingPattern is
# untouched by the move.
. (Join-Path $libDir '_research-items.ps1')
. (Join-Path $libDir '_quiz-questions.ps1')

# S1864: the lifecycle-status sets live in their own leaf file for the same reason, so
# preview.ps1's auto-skip verdict and this library's release-file routing answer from one
# definition. Re-exported unchanged - Test-ReleaseReadyStatus keeps every caller it had.
. (Join-Path $libDir '_status-sets.ps1')

# S2921: and the owner-gate marker, so the row preview.ps1 refuses to hand out automatically is
# the row Add-ReleaseLines never appends below.
. (Join-Path $libDir '_owner-gate.ps1')

# TASK-FLOW 0.52: package assignment and shipment history live on the ledger row, and the one reason gate every
# archiving path calls.
. (Join-Path $libDir '_plan-ledger.ps1')
. (Join-Path $libDir '_archive-reason.ps1')
. (Join-Path $libDir '_spec-links.ps1')
. (Join-Path $libDir '_overview-dirty.ps1')
. (Join-Path $libDir '_sync-dirty.ps1')
. (Join-Path $libDir '..\lib\command-timing.ps1')

# The refusal journal, so a status gate that blocks a transition leaves a row a reader can find
# after the tool output has scrolled away. Shared with every other harness cluster rather than
# owned here: one journal is what makes one reader able to answer for all of them.
. (Join-Path $libDir '..' 'lib' 'tool-failure-journal.ps1')
if ($null -eq $szaHeldReuseProfile) { Remove-Variable -Name SzaReuseProfile -Scope Local }

function Initialize-SpecCatalogState {
    param($ReuseContext = $null)
    # Every `$script:` value this library and its leaf files start with, in the script scope of the caller. Runs at the end
    # of a full load and instead of one (Invoke-WithSpecCatalogReuse). A new library variable gets its start value here;
    # tools/tests/spec-catalog-reuse.tests.ps1 compares the two loads.
    $script:CatalogPath = $null
    # Archived records live in a separate journal so the hot read path scans only
    # active tickets. See PLAN/S0454_spec-catalog-journal-compaction.md.
    $script:ArchivePath = $null
    # S1534: ids that were allocated and then removed from both journals. An id lands here only via
    # purge-probe-records.ps1, and only ever gains rows. It exists because deleting a record is the one
    # way an id can silently return to circulation: New-CatalogId is max+1 over what the journals hold,
    # so removing the highest record would hand its id to the next ticket, and two different tickets
    # would answer to one id in the dev log, the changelog and every commit message already written.
    # Reading it here also lets validate.ps1 tell a deliberate hole from a lost record.
    $script:BurnedIdsPath = $null
    # S1534: redirect BOTH journals to an alternate directory. SCHEMA.md already named
    # "alternate-catalog runs" a supported mode via $env:FMS_SKIP_RELEASE_QUEUE, but the paths
    # themselves were hardcoded, so a test harness spawning CLI children had no way to write
    # anywhere but production - which is how throwaway probes burned 21 real spec ids and raced a
    # genuine insert into "Duplicate id". $script:RepoRoot is deliberately NOT redirected: spec .md
    # files still resolve from the real PLAN/, so a sandboxed run reads live spec bodies.
    # Fails loudly on a missing directory - silently creating a second production journal would
    # split the catalog in two and neither half would know.
    # Owner-facing release queue: which release package each open ticket belongs to, in the
    # owner's hand-kept order. The catalog stays the source of truth for STATUS; the queue owns
    # ORDER and RELEASE ASSIGNMENT of unfinished work, which no script may reshuffle. Finished work and
    # shipments are ledger fields (TASK-FLOW 0.52, _plan-ledger.ps1): the ready and the done path are read
    # once, for the import of what an older tool left there, and never written. See PLAN/RELEASE_QUEUE.md.
    $script:ReleaseQueuePath     = $null
    $script:ReleaseReadyPath     = $null
    $script:ReleaseQueueDonePath = $null
    $script:ReleaseQueueBacklog  = '--'
    # S2921: where a queue row's spec body is read from. A row carries the spec file's base name and
    # nothing else, so placing it above the package's owner-gated boundary row needs the directory the
    # profile declares - never a literal, which assert-portable.ps1 refuses in a shipped script body.
    $script:SpecsDirPath         = $null
    # S1698: how many duplicate ticket lines the last Sync-ReleaseQueue collapsed. Reported by
    # release-queue.ps1 -Reconcile, because a silent repair of a line the owner can see is
    # indistinguishable from the reconcile having done nothing - which is what the defect looked like.
    $script:ReleaseQueueDuplicatesDropped = 0

    $script:ReleaseQueueMissingNoted = $false   # set once the missing-queue-file line was printed: one line per process

    $script:RequiredFields = @('id', 'name', 'status', 'priority', 'file', 'created', 'updated')
    # S2402: the vocabulary and the two grammars come from the project profile; the defaults in
    # _profile.ps1 are the canon's own (Sxxxx ids, PLAN/, the thirteen statuses).
    $script:StatusEnum       = $null
    $script:IdPattern        = $null
    # S1620: an archived record's file lives in the archive directory, so the pattern admits that
    # one optional segment. The `_spec_` ban and the id prefix still apply in both locations -
    # archiving must not become a way to smuggle a non-conforming name into the journal.
    $script:FilePattern      = $null
    $script:PriorityMin      = 0
    $script:PriorityMax      = 100
    $script:PriorityDefault  = 50
    $script:StaleWarnDays    = 14
    $script:StaleAlertDays   = 30
    # The leaf files' own: _research-items.ps1, _quiz-questions.ps1, _owner-gate.ps1, _plan-ledger.ps1.
    $script:ResearchSpecRoot = (Get-SzaProjectRoot)
    $script:QuizEntryPattern = '<!-- BlockQuestions entered: (\d{4}-\d{2}-\d{2}) -->'
    $script:OwnerGateVerdictCache = @{}
    $script:PackageFields = @('package', 'packageOrder', 'packageChanged', 'packageNotes')
    if (-not (Get-Variable -Name OverviewRepairRunning -Scope Script -ErrorAction Ignore)) { $script:OverviewRepairRunning = $false }
    # The catalog mutex this script holds; see Enter-CatalogLock.
    $script:CatalogMutex = $null
    # S0144: a portfolio projection asked for while this process holds the lock is noted here and run by
    # Exit-CatalogLock once the lock is free (see Sync-PortfolioProjection).
    $script:ProjectionPending = $false
    # CANONR-1219: defers Clear-OverviewDirtyMarker -LocalOnly from Write-Catalog to Exit-CatalogLock so one delete clears both flags.
    $script:OverviewDirtyLocalPendingClear = $false
    # CANONR-1207: coalesce deferred block-links ops with the portfolio dirty-spool write after Exit-CatalogLock.
    $script:PendingDeferredBlockLinks = $null
    $script:DeferredBlockLinksHandled = $false
    # CANONR-1192: a writer sets this from its -Sync switch right after dot-sourcing this library.
    $script:SzaWriteSync = $false
    # The occupancy and idle markers of a queue row, and the column they start at: see Remove-ReleaseQueueLeaseMarker.
    $script:ReleaseQueueLeaseMarkerPattern = '\s*\[taken\s[^\]]*\]\s*$'
    $script:ReleaseQueueIdleMarkerPattern = '\s*\[idle\s[^\]]*\]\s*$'
    $script:ReleaseQueueIdleMap = $null
    $script:ReleaseQueueMarkerColumn = 98
    Initialize-SpecCatalogContext -ReuseContext $ReuseContext
}
Initialize-SpecCatalogState

function Get-CatalogPath {
    return $script:CatalogPath
}

function Get-ArchivePath {
    return $script:ArchivePath
}

function Get-Now {
    return (Get-Date -Format 'yyyy-MM-dd HH:mm')
}

function Get-Today {
    return (Get-Date -Format 'yyyy-MM-dd')
}

function Get-ReleaseChangedStamp {
    # The release files' `changed` column: minute precision on a two-digit year. A ticket can move
    # status several times in one working day, and a date-only column cannot order those moves -
    # which is the whole question the column is read to answer.
    return (Get-Date -Format 'yy-MM-dd HH:mm')
}

function ConvertTo-ReleaseChangedStamp {
    # Normalise whatever a release row or a catalog record carries into the column's own shape.
    # Three inputs are real: the catalog's `yyyy-MM-dd HH:mm`, a pre-S2852 row's date-only
    # `yyyy-MM-dd`, and a row already in the new shape. A date with no time keeps its date and
    # takes 00:00 rather than today's clock, because inventing a minute would read as a status
    # move that never happened.
    param([AllowEmptyString()][AllowNull()][string] $Value)
    $text = "$Value".Trim()
    if ($text -match '^\d{2}-\d{2}-\d{2} \d{2}:\d{2}$') { return $text }
    if ($text -match '^(\d{2})(\d{2}-\d{2}-\d{2})(?:[ T](\d{2}:\d{2}))?') {
        $time = if ($Matches[3]) { $Matches[3] } else { '00:00' }
        return ('{0} {1}' -f $Matches[2], $time)
    }
    if ($text -match '^(\d{2}-\d{2}-\d{2})$') { return ('{0} 00:00' -f $Matches[1]) }
    return (Get-ReleaseChangedStamp)
}

function Get-SzaJsonlCache {
    $cache = [AppDomain]::CurrentDomain.GetData('SzaSpecCatalogJsonlCache')
    if ($null -eq $cache) {
        $cache = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
        [AppDomain]::CurrentDomain.SetData('SzaSpecCatalogJsonlCache', $cache)
    }
    return $cache
}

function Clear-SzaJsonlCache {
    param([string] $Path = '')
    $cache = [AppDomain]::CurrentDomain.GetData('SzaSpecCatalogJsonlCache')
    if ($null -eq $cache) { return }
    if ([string]::IsNullOrWhiteSpace($Path)) { $cache.Clear(); return }
    $norm = [IO.Path]::GetFullPath($Path)
    $removed = $null
    [void]$cache.TryRemove($norm, [ref]$removed)
}

function Read-JsonlFile {
    # Parse one JSONL journal file into a sorted-by-id object array.
    # Missing file -> empty array. Parse errors carry the file name + line.
    # Returns through `return ,` against unrolling, so never pipe a BARE call into a filter: the
    # pipeline enumerates only the outer wrapper and the next command receives the whole
    # collection as one object, which makes a per-member test pass everything through. Wrapping
    # the call - or the pipeline - in @(..) does not fix it (measured 2026-09-03, S2420).
    # Assign the call to a variable first, which unrolls the wrapper, then pipe that variable.
    # In an assignment the extra layer comes straight back off, so @(..) there is harmless -
    # which is why the safe and the broken form look identical at a call site.
    param([Parameter(Mandatory)][string] $Path)
    $normPath = [IO.Path]::GetFullPath($Path)
    $fi = [IO.FileInfo]::new($normPath)
    if (-not $fi.Exists) {
        return ,@()
    }
    $ticks = $fi.LastWriteTimeUtc.Ticks
    $len = $fi.Length
    $cache = Get-SzaJsonlCache
    $cached = $null
    if ($cache.TryGetValue($normPath, [ref]$cached) -and $cached.Ticks -eq $ticks -and $cached.Length -eq $len) {
        return ,$cached.Records
    }
    # The whole text: its read has the compiled fast path, the line form has not (CANONR-1207).
    $raw = ([string](Get-SzaFileDoText -Path $normPath)).Split([char]10)
    if ($null -eq $raw -or $raw.Length -eq 0) {
        $empty = [object[]]@()
        $cache[$normPath] = @{ Ticks = $ticks; Length = $len; Records = $empty }
        return ,$empty
    }
    $fileName = [IO.Path]::GetFileName($normPath)
    $lines = [Collections.Generic.List[string]]::new($raw.Length)
    foreach ($r in $raw) {
        $t = $r.Trim()
        if ($t.Length -gt 0) { $lines.Add($t) }
    }
    $records = New-Object System.Collections.Generic.List[object]
    # One parse for the whole journal. A per-line ConvertFrom-Json costs ~8x more on a file this
    # size, and every catalog script pays it before it can answer anything. The per-line loop is
    # kept as the FALLBACK, because it is the only thing that can name the offending line number -
    # a bulk failure reports an offset into a string nobody can look at.
    try {
        if ($lines.Count -gt 0) {
            foreach ($record in (ConvertFrom-Json -InputObject ('[' + [string]::Join(',', $lines) + ']') -NoEnumerate)) { $records.Add($record) }
        }
    }
    catch {
        $records.Clear()
        $lineNo = 0
        foreach ($trim in $lines) {
            $lineNo++
            try {
                $records.Add(($trim | ConvertFrom-Json))
            } catch {
                throw "Catalog parse error in ${fileName} at line ${lineNo}: $($_.Exception.Message)"
            }
        }
    }
    $sorted = [object[]]@($records | Sort-Object -Property id)
    $cache[$normPath] = @{ Ticks = $ticks; Length = $len; Records = $sorted }
    return ,$sorted
}

function Read-Catalog {
    # Default: active journal only (non-Archived). -IncludeArchived merges the
    # archive journal so full-catalog reviews still see every record.
    param([switch] $IncludeArchived)
    $active = Read-JsonlFile -Path $script:CatalogPath
    if (-not $IncludeArchived) {
        return ,([object[]]@($active))
    }
    $archived = Read-JsonlFile -Path $script:ArchivePath
    $merged = [object[]]@(@($active) + @($archived) | Sort-Object -Property id)
    return ,$merged
}

function Assert-Record {
    param([Parameter(Mandatory)] $Record)
    $props = $Record.PSObject.Properties
    foreach ($f in $script:RequiredFields) {
        $prop = $props[$f]
        if ($null -eq $prop) {
            throw "Record missing required field '$f'."
        }
        if ($null -eq $prop.Value -or "$($prop.Value)" -eq '') {
            throw "Record field '$f' is empty."
        }
    }
    # TASK-FLOW 0.37: a migrated repository keeps the old ids of its closed tickets, so a legacy shape still validates.
    if (-not (Test-SzaTicketId ([string]$Record.id))) {
        throw "Invalid id '$($Record.id)' - must match $((Get-SzaTicketIdPatterns) -join ' or ')."
    }
    # S1504: a ticket name is a slug or a short title - a quote, a backslash or a control character
    # can only arrive from a mis-bound argument fragment, which is how S1474 was silently renamed
    # by a fragment of its own status note. Every one of the 1504 records at the time of writing
    # passes, so this rejects corruption without rejecting any legitimate name.
    if ([string]$Record.name -match '["\\\x00-\x1f]') {
        throw ("Invalid name '{0}' for {1} - a name must not contain a quote, a backslash or a control character (a mis-bound argument fragment is the usual source)." -f $Record.name, $Record.id)
    }
    if ($script:StatusEnum -notcontains $Record.status) {
        throw "Invalid status '$($Record.status)'. Allowed: $($script:StatusEnum -join ', ')."
    }
    $pri = [int]$Record.priority
    if ($pri -lt $script:PriorityMin -or $pri -gt $script:PriorityMax) {
        throw "Invalid priority '$($Record.priority)' - must be in $script:PriorityMin..$script:PriorityMax."
    }
    $fileNorm = ($Record.file -replace '\\', '/')
    if ($fileNorm -notmatch $script:FilePattern) {
        throw "Invalid file path '$($Record.file)' - must match $script:FilePattern (no '_spec_' segment)."
    }
    if ($fileNorm -match '\.\.') {
        throw "Invalid file path '$($Record.file)' - must not contain '..' segments."
    }
}

function Format-CatalogLines {
    # Validate + shape records into stable-key-order compact JSONL lines.
    # Shared by the active (Write-Catalog) and archive (Write-ArchiveCatalog) writers.
    # S2400: an empty set formats to zero lines; Mandatory rejected it while Write-ArchiveCatalog
    # advertised "empty set allowed", so the claim held only until the first empty write.
    param([AllowEmptyCollection()][object[]] $Records = @())
    $sorted = @($Records | Sort-Object -Property id)
    foreach ($r in $sorted) { Assert-Record -Record $r }
    $lines = [System.Collections.Generic.List[string]]::new($sorted.Length)
    # Use ConvertTo-Json's serializer directly to avoid starting a pipeline per row.
    $jsonContext = [Microsoft.PowerShell.Commands.JsonObject+ConvertToJsonContext]::new(5, $false, $true)
    $fixedSet = [System.Collections.Generic.HashSet[string]]::new([string[]]@('id','name','status','priority','tier','file','created','updated'), [StringComparer]::Ordinal)
    foreach ($r in $sorted) {
        # Re-shape to a fixed key order for stable diffs.
        $props = $r.PSObject.Properties
        $ordered = [ordered]@{
            id       = [string]$r.id
            name     = [string]$r.name
            status   = [string]$r.status
            priority = [int]$r.priority
        }
        $tierProp = $props['tier']
        if ($null -ne $tierProp -and $null -ne $tierProp.Value -and "$($tierProp.Value)" -ne '') {
            $ordered['tier'] = [int]$tierProp.Value
        }
        $ordered['file']    = [string]$r.file
        $ordered['created'] = [string]$r.created
        $ordered['updated'] = [string]$r.updated
        $extraKeys = [System.Collections.Generic.List[string]]::new()
        foreach ($prop in $props) {
            if (-not $fixedSet.Contains($prop.Name)) { $extraKeys.Add($prop.Name) }
        }
        $extraKeys.Sort([StringComparer]::Ordinal)
        foreach ($k in $extraKeys) {
            $ordered[$k] = $props[$k].Value
        }
        $lines.Add([Microsoft.PowerShell.Commands.JsonObject]::ConvertToJson($ordered, [ref]$jsonContext))
    }
    return $lines
}

function Move-ReplaceFile {
    # Atomic replace of $Destination by $Source (MoveFileEx REPLACE_EXISTING), retried while a reader holds the
    # destination open. Every reader of a ledger or a spec (the pq rank reads all ledgers, the pickers read specs)
    # opens it without FileShare.Delete for a few milliseconds, and a replace that lands inside that window fails with
    # "Access denied" (File.Move) or "Cannot create a file when that file already exists" (Move-Item -Force). One
    # failed try used to lose the status write. The wait is bounded; after it the error is the caller's.
    param(
        [Parameter(Mandatory)][string] $Source,
        [Parameter(Mandatory)][string] $Destination,
        [int] $TimeoutMs = 3000
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $delay = 10
    while ($true) {
        try { Move-SzaFileDoReplace -Source $Source -Destination $Destination; return }
        catch [System.IO.IOException], [System.UnauthorizedAccessException] {
            if ($sw.ElapsedMilliseconds -ge $TimeoutMs) { throw }
            Start-Sleep -Milliseconds $delay
            if ($delay -lt 100) { $delay *= 2 }
        }
    }
}

function Write-JsonlFile {
    # Atomic write of pre-formatted JSONL lines: temp file + Move-ReplaceFile, UTF-8 no BOM.
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][AllowEmptyCollection()] $Lines
    )
    $payload = (@($Lines) -join "`n")
    if ($payload.Length -gt 0) { $payload += "`n" }
    # TASK-FLOW rule 35: the first write into a project with no PLAN/ creates the directory; failing on
    # the .tmp path below named a file nobody asked for and told the caller nothing about the cause.
    $dir = Split-Path -Parent $Path
    if ($dir -and -not [IO.Directory]::Exists($dir)) { New-SzaFileDoDirectory -Path $dir -Permanent } # native-guard: hot-path journal directory check matching _overview-dirty.ps1
    $tmp = "$Path.tmp"
    Set-SzaFileDoText -Path $tmp -Content $payload -Replace
    Move-ReplaceFile -Source $tmp -Destination $Path
    Clear-SzaJsonlCache -Path $Path
}

# ── Cross-process serialization (S1437) ──────────────────────────────────────────────────────
#
# Write-JsonlFile above is atomic against a TORN read - temp file plus rename - and that was
# never the failure. The failure is a lost update: two processes call Read-Catalog, both hold the
# same snapshot, and the second Write-Catalog replaces the whole file with its own stale base
# plus its own change. The first change vanishes with no error. So the critical section has to
# span read -> mutate -> write, which is why this is a caller-level lock and not something
# Write-Catalog could do on its own.
#
# A system mutex, not a lock file: a journal rewrite is milliseconds, while the BUILD/CODE lock
# family is sized for edits and builds (3-60 min windows, queue directories, reservations) and
# would be absurd here. The mutex also dies with its process, so a crashed holder cannot wedge
# the catalog - that is what the AbandonedMutexException branch is for.

function Test-SzaWriteAsync {
    return ((Get-SzaSyncMode -Sync:([bool]$script:SzaWriteSync)) -ceq 'async')
}

function Add-SzaDeferredWork {
    # CANONR-1192, TASK-FLOW 0.88 section 63: in async mode, put the portfolio projection or the block-link
    # operations into the dirty spool and make sure a flusher will drain it. Call it only outside the catalog
    # lock. $false = nothing was deferred (sync mode, unregistered repository, or a spool failure), so the
    # caller does the work inline.
    param([switch] $Portfolio, [object[]] $BlockLinks = @())
    if (-not (Test-SzaWriteAsync)) { return $false }
    try {
        # Loaded in this scope: Import-SzaDirtyPathsLib's own dot-source ends with that function.
        if (-not (Test-SzaFunction Find-PqRegisteredRepo)) { . (Join-Path $libDir '../portfolio/lib/paths.ps1') }
        $target = Resolve-SzaPortfolioDirtyPath -ProjectRoot $script:RepoRoot -Detailed
        if (-not $target.IsSpool) { return $false }
        $null = Write-SzaDirtySpoolEntry -Path $target.Path -Repo $target.Repo -RepoRoot $target.RepoRoot `
            -NeedsPortfolio ([bool]$Portfolio) -NeedsArrange ([bool]$Portfolio) -BlockLinks $BlockLinks
    } catch {
        Write-Host ("  dirty spool not written, running inline: {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow
        return $false
    }
    try { $null = Start-SzaSyncFlusherIfNeeded -PortfolioRoot $target.PortfolioRoot }
    catch { Write-Host ("  sync flusher not started: {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow }
    return $true
}

function Get-CatalogMutexName {
    # Per-checkout, so two clones on one machine do not serialize against each other. Mutex names
    # cannot contain '\' beyond the Global\ prefix, hence the hash rather than the path.
    $hash = [System.BitConverter]::ToString(
        [System.Security.Cryptography.MD5]::HashData([System.Text.Encoding]::UTF8.GetBytes($script:RepoRoot.ToLowerInvariant()))
    ).Replace('-', '')
    return "Global\FMS-SpecCatalog-$hash"
}

function Enter-CatalogLock {
    <#
    .SYNOPSIS
        Take the catalog write lock. Pair with Exit-CatalogLock in a finally.
    #>
    param([int]$TimeoutSeconds = 30)

    if ($script:CatalogMutex) { return }   # re-entrant within one process
    $mutex = New-Object System.Threading.Mutex($false, (Get-CatalogMutexName))
    $acquired = $false
    $lockWatch = [Diagnostics.Stopwatch]::StartNew()
    try {
        $acquired = $mutex.WaitOne([TimeSpan]::FromSeconds($TimeoutSeconds))
    }
    catch [System.Threading.AbandonedMutexException] {
        # The previous holder died mid-write. The mutex is ours; the journal itself is intact
        # because every write lands by rename. Proceeding is correct - refusing would wedge the
        # catalog until a reboot.
        $acquired = $true
    }
    if (-not $acquired) {
        $mutex.Dispose()
        throw "Catalog is locked by another process (waited ${TimeoutSeconds}s). Journal: $script:CatalogPath"
    }
    $script:CatalogMutex = $mutex
    Add-SzaPhaseSince 'lockWait' $lockWatch
    Clear-SzaJsonlCache
}

function Exit-CatalogLock {
    # Safe to call unconditionally from a finally, including when the lock was never taken.
    if (-not $script:CatalogMutex) { return }
    try { $script:CatalogMutex.ReleaseMutex() } catch { }
    $script:CatalogMutex.Dispose()
    $script:CatalogMutex = $null
    # S0144: the projection a write asked for under the lock runs now that the lock is free. Its `pq sync` child may
    # start insert.ps1 or update.ps1 (TASK-FLOW rules 65 and 68), which take this mutex. Best effort, like the call
    # in Write-Catalog it replaces: the journal write has landed and the projection is rebuildable on demand.
    if ($script:ProjectionPending) {
        $script:ProjectionPending = $false
        try { Sync-PortfolioProjection }
        catch {
            if ($script:OverviewDirtyLocalPendingClear) {
                $script:OverviewDirtyLocalPendingClear = $false
                Clear-OverviewDirtyMarker -LocalOnly
            }
            Write-Host ("  portfolio queue not refreshed: {0}; run pq sync -Path `"{1}`"" -f $_.Exception.Message, $script:RepoRoot) -ForegroundColor DarkYellow
        }
    } elseif ($script:OverviewDirtyLocalPendingClear) {
        $script:PendingDeferredBlockLinks = $null
        $script:OverviewDirtyLocalPendingClear = $false
        Clear-OverviewDirtyMarker -LocalOnly
    } else {
        $script:PendingDeferredBlockLinks = $null
    }
}

function Invoke-CatalogTransaction {
    <#
    .SYNOPSIS
        Run a scriptblock holding the catalog write lock.
    .DESCRIPTION
        Convenience wrapper for callers whose whole mutation fits one scriptblock. A caller that
        needs its variables in its OWN scope - most of the mutators do, because they exit or
        print after writing - should use Enter-CatalogLock / Exit-CatalogLock with try/finally
        instead, since a scriptblock runs in a child scope and its assignments do not escape.
    #>
    param(
        [Parameter(Mandatory)][scriptblock]$Body,
        [int]$TimeoutSeconds = 30
    )
    Enter-CatalogLock -TimeoutSeconds $TimeoutSeconds
    try { & $Body }
    finally { Exit-CatalogLock }
}

function Write-Catalog {
    # Writes the ACTIVE journal only. Archive records are never passed here.
    # S2400: an empty set is legal - a batch archive of the last active records leaves none.
    #
    # Single choke point for every catalog mutation (insert/update/complete/archive/delete/
    # bulk-update), so the release plan follows along without any skill knowing about it: the plan
    # fields travel in the same journal write as the status, and the queue file is rewritten after it.
    #
    # -SkipProjection leaves the portfolio projection (Sync-PortfolioProjection) to the caller. A caller that
    # holds the catalog lock passes it and refreshes the projection after Exit-CatalogLock.
    #
    # S2512: a failure to compute or RE-RENDER the plan must not abort the caller. Letting a throw escape
    # after the journal moved left the caller's spec header unsynced and reported a projection's error as
    # if the transition itself had failed. Warn, name the repair, carry on.
    param(
        [AllowEmptyCollection()][object[]] $Records = @(),
        [switch] $SkipProjection
    )
    $plan = $null
    $planWatch = [Diagnostics.Stopwatch]::StartNew()
    try {
        $plan = Update-ReleasePlan -Records $Records
    } catch {
        Write-Host ("  release plan not updated: {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow
        Write-Host "  the journal is written and authoritative - rebuild the plan with release-queue.ps1 -Reconcile" -ForegroundColor DarkYellow
    }
    Add-SzaPhaseSince 'plan' $planWatch
    $skipLocal = [bool](Get-SzaEnv 'SKIP_RELEASE_QUEUE')
    $wantPortfolio = (-not $SkipProjection) -and (-not $skipLocal) -and ($env:SZA_PQ_IN_SYNC -ne '1') -and ($env:SZA_PQ_NO_PROJECTION -ne '1')
    try {
        # @() - an empty set formats to $null, which Write-JsonlFile refuses (S2400).
        $lines = @(Format-CatalogLines -Records $Records)
        Write-JsonlFile -Path $script:CatalogPath -Lines $lines
        if ($null -ne $plan -or $wantPortfolio) {
            Set-OverviewDirtyMarker -NeedsLocal:($null -ne $plan) -NeedsPortfolio:$wantPortfolio -Reason 'write-catalog'
        }
        $deferLocal = ($env:SZA_DEFER_OVERVIEW -eq '1' -and $env:SZA_DEFER_LOCAL_QUEUE -eq '1')
        $localDone = $false
        if ($null -ne $plan -and -not $deferLocal) {
            try {
                $planWatch.Restart()
                Complete-ReleasePlan -Plan $plan -Records $Records
                Add-SzaPhaseSince 'plan' $planWatch
                $localDone = $true
            } catch {
                Write-Host ("  release queue not re-rendered: {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow
                Write-Host "  the journal is written and authoritative - rebuild the file with release-queue.ps1 -Reconcile" -ForegroundColor DarkYellow
            }
        }
        if ($localDone) {
            if ($script:CatalogMutex -and $wantPortfolio -and -not $SkipProjection) {
                $script:OverviewDirtyLocalPendingClear = $true
            } else {
                Clear-OverviewDirtyMarker -LocalOnly
            }
        }
    } finally {
        Clear-SzaJsonlCache -Path $script:CatalogPath
    }
    if (-not $SkipProjection -and -not $skipLocal) {
        try { Sync-PortfolioProjection }
        catch { Write-Host ("  portfolio queue not refreshed: {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow }
    }
}

# ── Release queue (PLAN/RELEASE_QUEUE.md) ────────────────────────────────────────────────────

function Get-ReleaseQueuePath { return $script:ReleaseQueuePath }

function Get-ReleaseQueueDuplicatesDropped { return $script:ReleaseQueueDuplicatesDropped }

function Get-TicketBaseName {
    # 'PLAN/S1291_slug.md' -> 'S1291_slug'. The queue shows the spec FILE name, so one column
    # carries both the id and the human-readable slug.
    param([Parameter(Mandatory)][string] $File)
    return [System.IO.Path]::GetFileNameWithoutExtension($File)
}

# -- Live occupancy markers in the release files (owner ruling 2026-09-01) --------------------
#
# A ticket taken by a live agent session is marked on its own row, in the file the owner reads:
# `[taken 15:42, /spec-all, be08adb0]`. The lease store under temp/ stays the source of truth -
# this is a rendering of it, rewritten on every catalog mutation, so a session that died loses
# its marker on the next write instead of sitting in the plan as work in progress.
#
# The marker carries a CLAIM TIME, never an age: an age is wrong the second after it is written,
# and it would turn every sync into a diff on every taken row. Its pattern: Initialize-SpecCatalogState.
# The second marker (S2695): `[idle 2, timeout]` on a ticket automatic ranking is passing over
# because two runs in a row handed it back without moving its status. Same contract as the one
# above - derived from the run journals on every write, never stored - so the first status move
# erases it with nothing to clear.

function Remove-ReleaseQueueLeaseMarker {
    # Strip before parsing: status is the LAST field on the line, so an unstripped marker is read
    # as part of the status and drifts the whole file against the catalog.
    #
    # Both marker shapes, repeatedly: a row can carry the occupancy marker and the idle marker at
    # once, and each pattern is anchored to the end of the line, so one pass would leave whichever
    # sits further left glued to the status field.
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Line)
    if (-not $Line.Contains('[')) { return $Line }
    $stripped = $Line
    while ($true) {
        $before = $stripped
        $stripped = $stripped -replace $script:ReleaseQueueIdleMarkerPattern, ''
        $stripped = $stripped -replace $script:ReleaseQueueLeaseMarkerPattern, ''
        if ($stripped -eq $before) { break }
    }
    return $stripped
}

function Get-ReleaseQueueIdleMap {
    <#
        Ticket id -> `[idle <count>, <last outcome>]`, for tickets at or above the project's idle
        threshold. The counting is the runner library's, never a second copy of it: the ranker's
        refusal and this marker have to name the same set, and two implementations of "held" would
        eventually disagree in the file the owner uses to pick the next task (the S1621 rule).
    #>
    param(
        [switch] $Refresh,
        [string[]] $OnlyId,
        [object[]] $Records
    )
    $hasOnlyId = $PSBoundParameters.ContainsKey('OnlyId')
    if ($hasOnlyId -and @($OnlyId).Count -eq 0) { return @{} }
    if (-not $hasOnlyId -and $null -ne $script:ReleaseQueueIdleMap -and -not $Refresh) { return $script:ReleaseQueueIdleMap }

    $map = @{}
    if (-not $hasOnlyId) { $script:ReleaseQueueIdleMap = $map }
    $runsDir = $null
    try { $runsDir = (Get-SzaPath 'queueRunsDir') } catch { return $map }
    if (-not $runsDir -or -not [System.IO.Directory]::Exists($runsDir)) { return $map }
    if ([System.IO.Directory]::GetFiles($runsDir, 'runs-*.jsonl').Count -eq 0) { return $map }
    try {
        if (-not (Test-SzaFunction Get-IdleRunMap) -or $null -eq (Get-Variable -Name IdleRunDefaultThreshold -Scope Script -ErrorAction Ignore)) {
            $SzaSpecCatalogReuse = New-SzaReuseToken    # no second profile load (CANONR-1207)
            . (Get-SzaHarnessScript 'batch/_idle-runs.ps1')
        }
    } catch {
        # No library means no honest marker: render none rather than a guess.
        return $map
    }
    try {
        $threshold = (Get-IdleRunPolicy).Threshold
        $specFiles = $null
        $runMap = if ($hasOnlyId) { Get-IdleRunMap -Refresh:$Refresh -OnlyId $OnlyId } else { Get-IdleRunMap -Refresh:$Refresh }
        foreach ($series in $runMap.Values) {
            if ($series.Count -lt $threshold) { continue }
            # The picker's own test, lift included, so the marker leaves the row when the hold does. The
            # ledger is read once, and only when some ticket is at the threshold.
            if ($null -eq $specFiles) {
                $specFiles = @{}
                $cat = if ($PSBoundParameters.ContainsKey('Records') -and $null -ne $Records) { $Records } else { Read-Catalog }
                foreach ($rec in $cat) {
                    $idProp = $rec.PSObject.Properties['id']
                    $fileProp = $rec.PSObject.Properties['file']
                    if ($null -ne $idProp -and $null -ne $fileProp) { $specFiles[[string] $idProp.Value] = [string] $fileProp.Value }
                }
            }
            $specPath = ''
            if ($specFiles.ContainsKey([string] $series.Id) -and $specFiles[[string] $series.Id]) {
                $specPath = Resolve-SpecPath -PathRef $specFiles[[string] $series.Id]
            }
            if (-not (Test-IdleRunHeld -Id ([string] $series.Id) -SpecPath $specPath -Series $series)) { continue }
            $outcome = if ([string]::IsNullOrWhiteSpace([string] $series.LastOutcome)) { 'no outcome' } else { [string] $series.LastOutcome }
            $map[[string] $series.Id] = ('[idle {0}, {1}]' -f $series.Count, $outcome)
        }
    } catch {
        return $map
    }
    return $map
}

function Get-ReleaseQueueLeaseMap {
    # Ticket id -> marker text, for leases a live session still holds. Read straight off the lease
    # files: this runs inside every catalog write, and spawning ticket-lease.ps1 here would put a
    # child process on the hot path of every single status change.
    #
    # Liveness is NOT decided here - Get-AgentTicketLiveness in locks/agent-liveness.ps1 owns
    # that rule and a second copy would drift from it. One refinement of ticket-lease.ps1 is
    # deliberately not reproduced: it promotes a quiet session back to live while that session
    # still holds a build or code lock. Missing it can only drop a marker, never invent one.
    param(
        [switch] $Refresh,
        [string[]] $OnlyId
    )
    $hasOnlyId = $PSBoundParameters.ContainsKey('OnlyId')
    if ($hasOnlyId -and @($OnlyId).Count -eq 0) { return @{} }
    if (-not $hasOnlyId -and $null -ne $script:ReleaseQueueLeaseMap -and -not $Refresh) { return $script:ReleaseQueueLeaseMap }

    $map = @{}
    if (-not $hasOnlyId) { $script:ReleaseQueueLeaseMap = $map }
    $leaseRoot = (Get-SzaEnv 'TICKET_LEASE_ROOT')
    if ([string]::IsNullOrWhiteSpace($leaseRoot)) { $leaseRoot = (Get-SzaProjectRoot) }
    $leaseDir = Join-Path $leaseRoot (Get-SzaPath 'leasesDir' -Relative)
    # .NET reads: a FileDO listing starts a process, over 100 ms on every queue-file write (CANONR-1207).
    if (-not [System.IO.Directory]::Exists($leaseDir)) { return $map }
    $leaseFiles = @([System.IO.DirectoryInfo]::new($leaseDir).GetFiles('*.json'))
    if ($hasOnlyId -and $leaseFiles.Count -gt 0) {
        $idSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($oid in $OnlyId) { if ($oid) { [void]$idSet.Add([string]$oid) } }
        $leaseFiles = @($leaseFiles | Where-Object { $idSet.Contains([System.IO.Path]::GetFileNameWithoutExtension($_.Name)) })
    }
    if ($leaseFiles.Count -eq 0) { return $map }

    try {
        # Only the lock timings table first; agent-identity and agent-liveness load lazily when a lease's
        # lastSeenAt is missing or older than staleMinutes (CANONR-1207, CANONR-1219).
        if ($null -eq (Get-Variable -Name AgentLockTimings -Scope Script -ErrorAction Ignore)) {
            $SzaSpecCatalogReuse = New-SzaReuseToken
            . (Get-SzaHarnessScript 'locks/agent-lock-base.ps1')
        }
        $staleMinutes = [int] $Script:AgentLockTimings.SpecTicket.SessionStaleMinutes
    } catch {
        # No liveness rule available means no honest marker: render none rather than a guess.
        return $map
    }

    $today = (Get-Date).Date
    $nowUtcMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $staleWindowMs = [int64]$staleMinutes * 60000L
    foreach ($file in $leaseFiles) {
        try { $lease = Get-SzaFileDoText -Path $file.FullName | ConvertFrom-Json } catch { continue }
        if ($null -eq $lease -or [string]::IsNullOrWhiteSpace([string] $lease.id)) { continue }
        $ownerId = if ($lease.PSObject.Properties['sessionId']) { [string]$lease.sessionId } else { '' }
        if ([string]::IsNullOrWhiteSpace($ownerId)) { continue }
        $hasLastSeen = ($lease.PSObject.Properties['lastSeenAt'] -and $lease.lastSeenAt)
        # Fast-live proof: a non-empty owner with a heartbeat inside staleMinutes can only be 'self' or 'foreign-live',
        # never 'foreign-stale', matching Get-AgentTicketLiveness without loading agent-identity/liveness (CANONR-1219).
        $freshHeartbeat = $false
        if ($hasLastSeen) {
            try { $freshHeartbeat = (($nowUtcMs - [int64]$lease.lastSeenAt) -le $staleWindowMs) } catch { $freshHeartbeat = $false }
        }
        if (-not $freshHeartbeat) {
            if (-not (Test-SzaFunction Get-AgentTicketLiveness)) {
                $SzaSpecCatalogReuse = New-SzaReuseToken
                . (Get-SzaHarnessScript 'locks/agent-identity.ps1')
                . (Get-SzaHarnessScript 'locks/agent-liveness.ps1')
            }
            $hasTranscript = ($lease.PSObject.Properties['transcriptPath'] -and -not [string]::IsNullOrWhiteSpace([string]$lease.transcriptPath))
            if (-not $hasLastSeen -and -not $hasTranscript -and -not (Test-SzaFunction Get-AgentChatLastSeen)) {
                try {
                    $SzaSpecCatalogReuse = New-SzaReuseToken
                    . (Get-SzaHarnessScript 'chat/agent-chat-store.ps1')
                } catch { }
            }
            if ((Get-AgentTicketLiveness -Ticket $lease -StaleMinutes $staleMinutes) -eq 'foreign-stale') { continue }
        }

        $claimed = $file.LastWriteTime
        if ($lease.PSObject.Properties['claimedAt'] -and $lease.claimedAt) {
            try { $claimed = [DateTimeOffset]::FromUnixTimeMilliseconds([int64] $lease.claimedAt).LocalDateTime } catch { }
        }
        # The date shows only when the claim is not from today, so a marker left by yesterday's run
        # reads as old at a glance instead of looking like this morning's work.
        $when = if ($claimed.Date -eq $today) { $claimed.ToString('HH:mm') } else { $claimed.ToString('MM-dd HH:mm') }
        $reason = if ([string]::IsNullOrWhiteSpace([string] $lease.reason)) { 'unnamed run' } else { [string] $lease.reason }
        $session = [string] $lease.sessionId
        if ($session.Length -ge 8) { $session = $session.Substring(0, 8) }
        $map[[string] $lease.id] = ('[taken {0}, {1}, {2}]' -f $when, $reason, $session)
    }
    return $map
}

# The column the occupancy and idle markers start at. Held in one place because three call sites
# pad to it - the writer, the -List renderer and the tests - and a marker one space out of line
# zig-zags down the block, which is the one thing a fixed column is for.

function Get-ReleaseSectionHeading {
    # The package a line names, or $null when the line is not a heading at all. Both shapes the
    # release files use: the bare number the two plan files carry (S2852), and the shipped-block
    # title in the done file. One definition because four call sites ask the same question - the
    # reader, the writer, the -List renderer and the placement below - and a fifth copy is exactly
    # how a row ends up filed under a heading nobody meant (S2921).
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Text)
    $probe = Remove-ReleaseQueueLeaseMarker -Line $Text
    if ($probe -match '^\s*(\d+|--)\s*$') { return $Matches[1] }
    if ($probe -match '^##\s+release\s+(\d+|--)\b') { return $Matches[1] }
    return $null
}

function Format-ReleaseQueueSection {
    # The package heading (S2852): a line holding the package number and nothing else. Everything
    # below it belongs to that package until the next heading, so re-packaging a ticket is a line
    # move and nothing else - which is what the owner does to this file by hand.
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Release)
    $text = "$Release".Trim()
    if ($text -eq '') { $text = $script:ReleaseQueueBacklog }
    return $text
}

function Format-ReleaseQueueLine {
    # No package column: the section heading above the row carries it (S2852). A row that repeated
    # the package could disagree with the section it sits under, and the disagreement would be
    # invisible and authoritative.
    param(
        [Parameter(Mandatory)][string] $Ticket,
        [Parameter(Mandatory)][string] $Changed,
        [Parameter(Mandatory)][string] $Status
    )
    return ('{0,-62} {1,-15} {2}' -f $Ticket, (ConvertTo-ReleaseChangedStamp -Value $Changed), $Status).TrimEnd()
}

function Read-ReleaseQueue { return ,(Read-ReleaseFile -Path $script:ReleaseQueuePath) }

function Read-ReleaseFile {
    # Returns the file as an ordered list of line objects. Data lines are parsed; everything
    # else (heading, prose, blanks, the owner's own notes) is carried through verbatim so a
    # reconcile never rewrites anything the owner typed.
    # Returns through `return ,` against unrolling, so never pipe a BARE call into a filter: the
    # pipeline enumerates only the outer wrapper and the next command receives the whole
    # collection as one object, which makes a per-member test pass everything through. Wrapping
    # the call - or the pipeline - in @(..) does not fix it (measured 2026-09-03, S2420).
    # Assign the call to a variable first, which unrolls the wrapper, then pipe that variable.
    # In an assignment the extra layer comes straight back off, so @(..) there is harmless -
    # which is why the safe and the broken form look identical at a call site.
    param([Parameter(Mandatory)][string] $Path)
    $result = New-Object System.Collections.Generic.List[object]
    if (-not (Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) { return ,$result }
    # The whole text split here: that read has the compiled fast path, the line form has not (CANONR-1207). Exact line
    # ends, or a blank last line of the file is lost on every write.
    $raw = @(ConvertTo-SzaFileDoLines (Get-SzaFileDoText -Path $Path -PreserveEol))
    # The package a row belongs to is the nearest heading above it (S2852). A file that opens with
    # rows before any heading is malformed rather than unscheduled, but reading them as backlog is
    # the only answer that loses nothing: the writer then emits the heading the file was missing.
    $section = $script:ReleaseQueueBacklog
    $changedPattern = '(\d{4}-\d{2}-\d{2}(?: \d{2}:\d{2})?|\d{2}-\d{2}-\d{2}(?: \d{2}:\d{2})?)'
    $idFragment = Get-SzaTicketIdFragment
    $rowPattern = '^\s*(' + $idFragment + '_\S*)\s+' + $changedPattern + '\s+(\S.*?)\s*$'
    $legacyRowPattern = '^\s*(\d+|--)\s+(' + $idFragment + '_\S*)\s+' + $changedPattern + '\s+(\S.*?)\s*$'
    foreach ($line in @($raw)) {
        # A data line is: <Sxxxx_slug> <yy-MM-dd HH:mm> <Status>. Anchoring on the id shape keeps
        # prose and the column header from ever being mistaken for data. The pre-S2852 shape - a
        # leading package column, a date with no time - still parses, so a half-migrated file or a
        # stale copy is read rather than silently dropped; the writer emits only the new shape.
        $parsable = Remove-ReleaseQueueLeaseMarker -Line "$line"
        # Both heading shapes answer through one helper: the bare number in the plan files, and
        # the shipped-block title RELEASE_QUEUE_DONE.md names its packages with.
        $heading = Get-ReleaseSectionHeading -Text $parsable
        if ($null -ne $heading) {
            $section = $heading
            $result.Add([pscustomobject]@{ Kind = 'verbatim'; Text = "$line" })
            continue
        }
        if ($parsable -match $rowPattern) {
            $result.Add([pscustomobject]@{
                Kind    = 'ticket'
                Release = $section
                Ticket  = $Matches[1]
                Changed = (ConvertTo-ReleaseChangedStamp -Value $Matches[2])
                Status  = $Matches[3]
                Id      = ($Matches[1] -split '_', 2)[0]
            })
        } elseif ($parsable -match $legacyRowPattern) {
            $result.Add([pscustomobject]@{
                Kind    = 'ticket'
                Release = $Matches[1]
                Ticket  = $Matches[2]
                Changed = (ConvertTo-ReleaseChangedStamp -Value $Matches[3])
                Status  = $Matches[4]
                Id      = ($Matches[2] -split '_', 2)[0]
            })
        } else {
            $result.Add([pscustomobject]@{ Kind = 'verbatim'; Text = "$line" })
        }
    }
    return ,$result
}

function Write-ReleaseQueue {
    param([Parameter(Mandatory)][AllowEmptyCollection()] $Lines)
    Write-ReleaseFile -Path $script:ReleaseQueuePath -Lines $Lines
}

function Remove-EmptyReleaseHeadings {
    # Drop empty bare numeric headings (such as leftover `3`, `4`, ..) so retired packages do not
    # pile up after their tickets finish. Keeps `--`, any heading carrying tickets or non-blank text
    # (owner `#` comments/notes), and keeps one empty heading for `current-next-release` when that
    # package has no active content so an empty queue stays a valid section file.
    param([Parameter(Mandatory)][AllowEmptyCollection()] $Lines)

    $currentMarker = $null
    foreach ($line in $Lines) {
        if ($line.Kind -ne 'ticket' -and ([string]$line.Text) -match '^\s*current-(?:next-)?release:\s*(\d+)\s*$') {
            $currentMarker = $Matches[1]
            break
        }
    }

    $preamble = New-Object System.Collections.Generic.List[object]
    $blocks = New-Object System.Collections.Generic.List[object]
    $currentBlock = $null

    foreach ($line in $Lines) {
        $heading = $null
        if ($line.Kind -ne 'ticket') {
            $heading = Get-ReleaseSectionHeading -Text ([string]$line.Text)
        }
        if ($null -ne $heading) {
            $currentBlock = [pscustomobject]@{
                HeadingLine   = $line
                Heading       = $heading
                IsBareNumeric = (([string]$line.Text).Trim() -match '^\d+$')
                Body          = (New-Object System.Collections.Generic.List[object])
                HasContent    = $false
            }
            $blocks.Add($currentBlock)
            continue
        }
        if ($null -eq $currentBlock) {
            $preamble.Add($line)
        } else {
            $currentBlock.Body.Add($line)
            if ($line.Kind -eq 'ticket' -or -not [string]::IsNullOrWhiteSpace([string]$line.Text)) {
                $currentBlock.HasContent = $true
            }
        }
    }

    $currentHasContent = $false
    if ($null -ne $currentMarker) {
        foreach ($b in $blocks) {
            if ($b.Heading -eq $currentMarker -and $b.HasContent) {
                $currentHasContent = $true
                break
            }
        }
    }

    $keptBlocks = New-Object System.Collections.Generic.List[object]
    $keptCurrentEmpty = $false
    foreach ($b in $blocks) {
        if (-not $b.IsBareNumeric -or $b.HasContent) {
            $keptBlocks.Add($b)
        } elseif ($null -ne $currentMarker -and $b.Heading -eq $currentMarker -and -not $currentHasContent -and -not $keptCurrentEmpty) {
            $keptBlocks.Add($b)
            $keptCurrentEmpty = $true
        }
    }

    $rebuilt = New-Object System.Collections.Generic.List[object]
    $preambleHasTicket = $false
    foreach ($line in $preamble) {
        if ($line.Kind -eq 'ticket') { $preambleHasTicket = $true }
        $rebuilt.Add($line)
    }
    foreach ($b in $keptBlocks) {
        $rebuilt.Add($b.HeadingLine)
        foreach ($bodyLine in $b.Body) { $rebuilt.Add($bodyLine) }
    }
    if ($keptBlocks.Count -eq 0 -and -not $preambleHasTicket -and $null -ne $currentMarker) {
        $rebuilt.Add([pscustomobject]@{ Kind = 'verbatim'; Text = $currentMarker })
    }

    return ,$rebuilt
}

function Format-ReleaseFilePayload {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()] $Lines,
        [switch] $RefreshLeases,
        [AllowEmptyCollection()][object[]] $Records
    )
    $Lines = Remove-EmptyReleaseHeadings -Lines $Lines
    $out = New-Object System.Collections.Generic.List[string]
    $seenIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($ln in $Lines) {
        if ($ln.Kind -eq 'ticket' -and $ln.Id) { [void]$seenIds.Add([string]$ln.Id) }
    }
    $queueIds = [string[]]::new($seenIds.Count)
    $seenIds.CopyTo($queueIds)
    $leaseMap = Get-ReleaseQueueLeaseMap -Refresh:$RefreshLeases -OnlyId $queueIds
    $idleMap = if ($PSBoundParameters.ContainsKey('Records') -and $null -ne $Records) {
        Get-ReleaseQueueIdleMap -OnlyId $queueIds -Records $Records
    } else {
        Get-ReleaseQueueIdleMap -OnlyId $queueIds
    }
    # S2852: the section heading is what carries the package now, so the writer tracks which one it
    # is standing under and emits a missing heading rather than letting a row be re-homed by the
    # section it happens to land in. This is what makes the round trip closed - read, write, read
    # gives every ticket back the package it had - and it is the only place a heading is created,
    # so an addition appended past the end of the file grows its own section.
    $section = $script:ReleaseQueueBacklog
    $sectionSeen = $false
    $pad = $script:ReleaseQueueMarkerColumn
    # Iterate the List directly: @(..) around a List[object] of PSCustomObject throws
    # "Argument types do not match" (the array subexpression cannot build the PSObject[] copy).
    foreach ($l in $Lines) {
        if ($l.Kind -eq 'ticket') {
            $release = Format-ReleaseQueueSection -Release ([string] $l.Release)
            if (-not $sectionSeen -or $release -ne $section) {
                $out.Add($release)
                $section = $release
                $sectionSeen = $true
            }
            $row = Format-ReleaseQueueLine -Ticket $l.Ticket -Changed $l.Changed -Status $l.Status
            $marker = $leaseMap[[string] $l.Id]
            # Padded to a fixed column: the status field is ragged ('Draft' against
            # 'BlockNeedUserTest'), and an unpadded marker zig-zags down the block.
            if ($marker) { $row = ('{0}{1}' -f $row.PadRight($pad), $marker) }
            $idleMarker = $idleMap[[string] $l.Id]
            # The idle marker follows the occupancy one when both apply, and takes the same fixed
            # column when it stands alone, so the two never overlap and the block stays aligned.
            if ($idleMarker) {
                $row = if ($marker) { '{0} {1}' -f $row, $idleMarker } else { '{0}{1}' -f $row.PadRight($pad), $idleMarker }
            }
            $out.Add($row)
        } else {
            $out.Add($l.Text)
            $heading = Get-ReleaseSectionHeading -Text $l.Text
            if ($null -ne $heading) {
                $section = $heading
                $sectionSeen = $true
            }
        }
    }
    $payload = [string]::Join("`r`n", $out.ToArray())
    if ($payload.Length -gt 0) { $payload += "`r`n" }
    return $payload
}

function Write-ReleaseFile {
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][AllowEmptyCollection()] $Lines,
        [AllowEmptyCollection()][object[]] $Records
    )
    $payload = if ($PSBoundParameters.ContainsKey('Records') -and $null -ne $Records) {
        Format-ReleaseFilePayload -Lines $Lines -Records $Records
    } else {
        Format-ReleaseFilePayload -Lines $Lines
    }
    $tmp = "$Path.tmp"
    Set-SzaFileDoText -Path $tmp -Content $payload -Replace
    Move-ReplaceFile -Source $tmp -Destination $Path
    Clear-SzaJsonlCache -Path $Path
}

function Invoke-ReleaseQueueMoveOnText {
    # Byte-preserving reorder or cross-package move inside a release queue file.
    # Keeps preamble prose, owner `#` comments, blank lines, existing headings, and line endings verbatim.
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string] $RawText,
        [Parameter(Mandatory)][string] $TicketId,
        [Nullable[int]] $Delta = $null,
        [string] $BeforeTicket = '',
        [string] $AfterTicket = '',
        [string] $Position = '',
        [string] $ToPackage = ''
    )

    $fail = {
        param([string] $Message, [string] $FromPkg = '', [string] $ToPkg = '')
        return [pscustomobject]@{
            Ok          = $false
            Changed     = $false
            Error       = $Message
            Text        = $RawText
            TicketId    = $TicketId
            Ticket      = ''
            FromPackage = $FromPkg
            ToPackage   = $ToPkg
        }
    }

    $hasDelta = ($null -ne $Delta)
    $hasBefore = -not [string]::IsNullOrWhiteSpace($BeforeTicket)
    $hasAfter = -not [string]::IsNullOrWhiteSpace($AfterTicket)
    $hasPosition = -not [string]::IsNullOrWhiteSpace($Position)
    $hasToPackage = -not [string]::IsNullOrWhiteSpace($ToPackage)

    if (-not ($hasDelta -or $hasBefore -or $hasAfter -or $hasPosition -or $hasToPackage)) {
        return (& $fail 'Specify at least one move target: -Delta, -BeforeTicket, -AfterTicket, -Position, or -ToPackage.')
    }
    $placementCount = @($hasDelta, $hasBefore, $hasAfter, $hasPosition | Where-Object { $_ }).Count
    if ($placementCount -gt 1) {
        return (& $fail 'Specify only one of -Delta, -BeforeTicket, -AfterTicket, or -Position.')
    }
    if ($hasDelta) {
        if ([int]$Delta -eq 0) {
            return (& $fail '-Delta must be non-zero (e.g. -1 or 1).')
        }
        if ($hasToPackage) {
            return (& $fail '-Delta cannot be combined with -ToPackage; use -Position Top|Bottom or -BeforeTicket/-AfterTicket.')
        }
    }
    if ($hasPosition -and $Position -notin @('Top', 'Bottom')) {
        return (& $fail "-Position must be 'Top' or 'Bottom', got '$Position'.")
    }
    $pkgTarget = ''
    if ($hasToPackage) {
        $pkgTarget = $ToPackage.Trim()
        if ($pkgTarget -notmatch '^(?:\d+|--)$') {
            return (& $fail "-ToPackage must be a numeric package or '--', got '$ToPackage'.")
        }
    }

    $eol = if ($RawText.Contains("`r`n")) { "`r`n" } else { "`n" }
    $hasTrailingNewline = $RawText.EndsWith("`n")
    $rawLines = [Collections.Generic.List[string]]::new()
    if ($RawText.Length -gt 0) {
        foreach ($part in ($RawText -split '\r?\n')) { $rawLines.Add($part) }
        if ($hasTrailingNewline -and $rawLines.Count -gt 0 -and $rawLines[$rawLines.Count - 1] -eq '') {
            $rawLines.RemoveAt($rawLines.Count - 1)
        }
    }

    $entries = [Collections.Generic.List[object]]::new()
    $section = $script:ReleaseQueueBacklog
    $changedPattern = '(\d{4}-\d{2}-\d{2}(?: \d{2}:\d{2})?|\d{2}-\d{2}-\d{2}(?: \d{2}:\d{2})?)'
    $idFragment = Get-SzaTicketIdFragment
    $rowPattern = '^\s*(' + $idFragment + '_\S*)\s+' + $changedPattern + '\s+(\S.*?)\s*$'
    $legacyRowPattern = '^\s*(\d+|--)\s+(' + $idFragment + '_\S*)\s+' + $changedPattern + '\s+(\S.*?)\s*$'

    foreach ($rawLine in $rawLines) {
        $parsable = Remove-ReleaseQueueLeaseMarker -Line $rawLine
        $heading = Get-ReleaseSectionHeading -Text $parsable
        if ($null -ne $heading) {
            $section = $heading
            $entries.Add([pscustomobject]@{
                Kind     = 'heading'
                Heading  = $heading
                Release  = $heading
                Raw      = $rawLine
                Id       = $null
                Ticket   = $null
                Changed  = $null
                Status   = $null
                IsLegacy = $false
            })
            continue
        }
        if ($parsable -match $rowPattern) {
            $entries.Add([pscustomobject]@{
                Kind     = 'ticket'
                Heading  = $null
                Release  = $section
                Raw      = $rawLine
                Id       = ($Matches[1] -split '_', 2)[0]
                Ticket   = $Matches[1]
                Changed  = (ConvertTo-ReleaseChangedStamp -Value $Matches[2])
                Status   = $Matches[3]
                IsLegacy = $false
            })
        } elseif ($parsable -match $legacyRowPattern) {
            $entries.Add([pscustomobject]@{
                Kind     = 'ticket'
                Heading  = $null
                Release  = $Matches[1]
                Raw      = $rawLine
                Id       = ($Matches[2] -split '_', 2)[0]
                Ticket   = $Matches[2]
                Changed  = (ConvertTo-ReleaseChangedStamp -Value $Matches[3])
                Status   = $Matches[4]
                IsLegacy = $true
            })
        } else {
            $entries.Add([pscustomobject]@{
                Kind     = 'verbatim'
                Heading  = $null
                Release  = $section
                Raw      = $rawLine
                Id       = $null
                Ticket   = $null
                Changed  = $null
                Status   = $null
                IsLegacy = $false
            })
        }
    }

    $resolveTicketMatches = {
        param([string] $Query)
        $q = $Query.Trim()
        $hits = [Collections.Generic.List[int]]::new()
        for ($i = 0; $i -lt $entries.Count; $i++) {
            $e = $entries[$i]
            if ($e.Kind -eq 'ticket' -and ($e.Id -ieq $q -or $e.Ticket -ieq $q)) {
                $hits.Add($i)
            }
        }
        if ($hits.Count -eq 0) {
            $resolved = Resolve-CatalogId -Id $q
            if ($resolved -and $resolved -ine $q) {
                for ($i = 0; $i -lt $entries.Count; $i++) {
                    $e = $entries[$i]
                    if ($e.Kind -eq 'ticket' -and $e.Id -ieq $resolved) {
                        $hits.Add($i)
                    }
                }
            }
        }
        return $hits.ToArray()
    }

    $getSectionBounds = {
        param([string] $Pkg)
        $start = -1
        $end = $entries.Count - 1
        for ($i = 0; $i -lt $entries.Count; $i++) {
            if ($entries[$i].Kind -ne 'heading') { continue }
            if ($start -lt 0) {
                if ($entries[$i].Heading -ceq $Pkg) { $start = $i }
                continue
            }
            $end = $i - 1
            break
        }
        if ($start -lt 0) { return $null }
        return @{ Start = $start; End = $end }
    }

    $getExistingPackages = {
        $seenPkg = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $listPkg = [Collections.Generic.List[string]]::new()
        foreach ($e in $entries) {
            if ($e.Kind -eq 'heading' -and $seenPkg.Add([string]$e.Heading)) {
                $listPkg.Add([string]$e.Heading)
            }
        }
        return $listPkg.ToArray()
    }

    $formatMovedRaw = {
        param($Entry, [string] $NewPkg)
        if ($Entry.IsLegacy -and $Entry.Release -cne $NewPkg) {
            $parsable = Remove-ReleaseQueueLeaseMarker -Line ([string]$Entry.Raw)
            $suffix = if (([string]$Entry.Raw).Length -gt $parsable.Length) {
                ([string]$Entry.Raw).Substring($parsable.Length)
            } else { '' }
            $base = Format-ReleaseQueueLine -Ticket ([string]$Entry.Ticket) -Changed ([string]$Entry.Changed) -Status ([string]$Entry.Status)
            return ($base + $suffix)
        }
        return [string]$Entry.Raw
    }

    $srcMatches = @(& $resolveTicketMatches $TicketId)
    if ($srcMatches.Count -eq 0) {
        return (& $fail "Ticket '$TicketId' not found in release queue.")
    }
    if ($srcMatches.Count -gt 1) {
        return (& $fail "Ticket '$TicketId' appears multiple times in release queue; run -Reconcile first.")
    }

    $srcIdx = [int]$srcMatches[0]
    $srcEntry = $entries[$srcIdx]
    $srcPkg = [string]$srcEntry.Release
    $finalPkg = $srcPkg

    if ($hasDelta) {
        $pkgTickets = [Collections.Generic.List[int]]::new()
        for ($i = 0; $i -lt $entries.Count; $i++) {
            if ($entries[$i].Kind -eq 'ticket' -and $entries[$i].Release -ceq $srcPkg) {
                $pkgTickets.Add($i)
            }
        }
        $pos = $pkgTickets.IndexOf($srcIdx)
        $targetPos = [Math]::Max(0, [Math]::Min($pkgTickets.Count - 1, $pos + [int]$Delta))
        if ($targetPos -ne $pos) {
            $anchorIdx = $pkgTickets[$targetPos]
            $entries.RemoveAt($srcIdx)
            $entries.Insert($anchorIdx, $srcEntry)
        }
        $finalPkg = $srcPkg
    } elseif ($hasBefore -or $hasAfter) {
        $anchorQuery = if ($hasBefore) { $BeforeTicket } else { $AfterTicket }
        $anchorMatches = @(& $resolveTicketMatches $anchorQuery)
        if ($anchorMatches.Count -eq 0) {
            return (& $fail "Anchor ticket '$anchorQuery' not found in release queue." $srcPkg)
        }
        if ($anchorMatches.Count -gt 1) {
            return (& $fail "Anchor ticket '$anchorQuery' appears multiple times in release queue; run -Reconcile first." $srcPkg)
        }
        $anchorIdx = [int]$anchorMatches[0]
        $targetPkg = [string]$entries[$anchorIdx].Release
        if ($hasToPackage -and $pkgTarget -cne $targetPkg) {
            return (& $fail "Anchor ticket '$anchorQuery' is in package '$targetPkg', not in -ToPackage '$pkgTarget'." $srcPkg $pkgTarget)
        }
        if ($anchorIdx -ne $srcIdx) {
            $entries.RemoveAt($srcIdx)
            if ($hasBefore) {
                $insertIdx = if ($srcIdx -lt $anchorIdx) { $anchorIdx - 1 } else { $anchorIdx }
            } else {
                $insertIdx = if ($srcIdx -lt $anchorIdx) { $anchorIdx } else { $anchorIdx + 1 }
            }
            $srcEntry.Raw = (& $formatMovedRaw $srcEntry $targetPkg)
            $srcEntry.Release = $targetPkg
            $entries.Insert($insertIdx, $srcEntry)
        }
        $finalPkg = $targetPkg
    } else {
        $targetPkg = if ($hasToPackage) { $pkgTarget } else { $srcPkg }
        $posMode = if ($hasPosition) { $Position } else { 'Bottom' }
        $boundsBefore = & $getSectionBounds $targetPkg
        if ($null -eq $boundsBefore -and $targetPkg -cne $script:ReleaseQueueBacklog) {
            $existing = (@(& $getExistingPackages) -join ', ')
            return (& $fail "Target package '$targetPkg' does not exist in release queue (never auto-inventing release packages; existing: $existing; use '--' for unscheduled)." $srcPkg $targetPkg)
        }
        $entries.RemoveAt($srcIdx)
        $srcEntry.Raw = (& $formatMovedRaw $srcEntry $targetPkg)
        $srcEntry.Release = $targetPkg
        $bounds = & $getSectionBounds $targetPkg
        if ($null -eq $bounds) {
            $entries.Add([pscustomobject]@{
                Kind     = 'heading'
                Heading  = $script:ReleaseQueueBacklog
                Release  = $script:ReleaseQueueBacklog
                Raw      = $script:ReleaseQueueBacklog
                Id       = $null
                Ticket   = $null
                Changed  = $null
                Status   = $null
                IsLegacy = $false
            })
            $entries.Add($srcEntry)
        } elseif ($posMode -eq 'Top') {
            $firstTicket = -1
            for ($i = $bounds.Start + 1; $i -le $bounds.End; $i++) {
                if ($entries[$i].Kind -eq 'ticket') { $firstTicket = $i; break }
            }
            if ($firstTicket -ge 0) {
                $entries.Insert($firstTicket, $srcEntry)
            } else {
                $tail = $bounds.End
                while ($tail -gt $bounds.Start -and [string]::IsNullOrWhiteSpace([string]$entries[$tail].Raw)) { $tail-- }
                $entries.Insert($tail + 1, $srcEntry)
            }
        } else {
            $lastTicket = -1
            for ($i = $bounds.Start + 1; $i -le $bounds.End; $i++) {
                if ($entries[$i].Kind -eq 'ticket') { $lastTicket = $i }
            }
            if ($lastTicket -ge 0) {
                $entries.Insert($lastTicket + 1, $srcEntry)
            } else {
                $tail = $bounds.End
                while ($tail -gt $bounds.Start -and [string]::IsNullOrWhiteSpace([string]$entries[$tail].Raw)) { $tail-- }
                $entries.Insert($tail + 1, $srcEntry)
            }
        }
        $finalPkg = $targetPkg
    }

    $outLines = [string[]]::new($entries.Count)
    for ($i = 0; $i -lt $entries.Count; $i++) { $outLines[$i] = [string]$entries[$i].Raw }
    $afterText = [string]::Join($eol, $outLines)
    if ($hasTrailingNewline -and $entries.Count -gt 0) { $afterText += $eol }

    return [pscustomobject]@{
        Ok          = $true
        Changed     = ($afterText -cne $RawText)
        Error       = ''
        Text        = $afterText
        TicketId    = [string]$srcEntry.Id
        Ticket      = [string]$srcEntry.Ticket
        FromPackage = $srcPkg
        ToPackage   = $finalPkg
    }
}

function Get-CurrentRelease {
    param($QueueLines = (Read-ReleaseQueue))
    # Authority order: the queue's own header marker, then the DEBUG-v0NN branch name, then
    # the backlog bucket. The marker wins so the queue keeps working with no git available.
    foreach ($line in $QueueLines) {
        if ($line.Kind -eq 'verbatim' -and $line.Text -match '^\s*current-(?:next-)?release:\s*(\d+)\s*$') {
            return $Matches[1]
        }
    }
    try {
        $branch = (& git rev-parse --abbrev-ref HEAD 2>$null)
        if ($LASTEXITCODE -eq 0 -and "$branch" -match 'DEBUG-v0*(\d+)') { return $Matches[1] }
    } catch {
        # git absent or not a repo - fall through to the backlog bucket.
    }
    return $script:ReleaseQueueBacklog
}

# Test-ReleaseReadyStatus and Test-BlockerReleasedStatus now live in _status-sets.ps1,
# dot-sourced above (S1864).

function Sync-PortfolioProjection {
    # The catalog remains authoritative. A failed portfolio projection must not undo a status write.
    # A child of the queue sync itself (rule 65 insert, rule 68 relink) carries SZA_PQ_IN_SYNC: that sync refreshes
    # the projection after its children, and a nested one would start the next child again, one level deeper each row.
    # SZA_PQ_NO_PROJECTION says only that the caller runs the sync itself (the campaign form of spec-draft.ps1). It is
    # a variable of its own because SZA_PQ_IN_SYNC also records a new row as `import` (_ticket-source.ps1).
    if ($env:SZA_PQ_IN_SYNC -eq '1' -or $env:SZA_PQ_NO_PROJECTION -eq '1') {
        if ($script:OverviewDirtyLocalPendingClear) {
            $script:OverviewDirtyLocalPendingClear = $false
            Clear-OverviewDirtyMarker -LocalOnly
        }
        return
    }
    # S0144: the projection is a `pq sync` child that may start insert.ps1 or update.ps1 (rules 65 and 68), and both
    # take the catalog mutex. A process cannot win a lock its own parent holds, so every such grandchild waited the
    # full 30 s of Enter-CatalogLock and failed. While this process holds the lock the request is only noted;
    # Exit-CatalogLock runs it right after the release - the order _block-links-hook.ps1 keeps for the same reason.
    if ($script:CatalogMutex) { $script:ProjectionPending = $true; return }
    $projectionWatch = [Diagnostics.Stopwatch]::StartNew()
    $clearLocal = [bool]$script:OverviewDirtyLocalPendingClear
    $script:OverviewDirtyLocalPendingClear = $false
    $pendingLinks = @(if ($null -ne $script:PendingDeferredBlockLinks) { $script:PendingDeferredBlockLinks })
    $script:PendingDeferredBlockLinks = $null
    $script:DeferredBlockLinksHandled = $false
    try {
        # CANONR-1192: the spool now owes the projection, so the marker must not make the next writer run it inline.
        $deferred = if ($pendingLinks.Count -gt 0) {
            Add-SzaDeferredWork -Portfolio -BlockLinks $pendingLinks
        } else {
            Add-SzaDeferredWork -Portfolio
        }
        if ($deferred) {
            if ($pendingLinks.Count -gt 0) { $script:DeferredBlockLinksHandled = $true }
            if ($clearLocal) { Clear-OverviewDirtyMarker } else { Clear-OverviewDirtyMarker -PortfolioOnly }
            return
        }
        $pqSync = Join-Path $libDir '../portfolio/sync-project.ps1'
        if (Test-SzaFileDoPath -Path $pqSync) {
            $result = Invoke-PortfolioProjectionChild -ToolPath $pqSync
            if ($result.code -ne 0) {
                if ($clearLocal) { Clear-OverviewDirtyMarker -LocalOnly }
                Write-Host "  portfolio queue not refreshed: $($result.out); restore and reconcile the local release queue if missing, then run pq sync -Path `"$script:RepoRoot`"" -ForegroundColor DarkYellow
            } elseif (-not ($result.ContainsKey('deferred') -and $result.deferred)) {
                if ($clearLocal) { Clear-OverviewDirtyMarker } else { Clear-OverviewDirtyMarker -PortfolioOnly }
            } elseif ($clearLocal) {
                Clear-OverviewDirtyMarker -LocalOnly
            }
        } elseif ($clearLocal) {
            Clear-OverviewDirtyMarker -LocalOnly
        }
    } finally {
        Add-SzaPhaseSince 'projection' $projectionWatch
    }
}

function Invoke-PortfolioProjectionChild {
    # The one place the projection child is started: a seam the lock-order case of
    # tools/tests/taskflow-ledger-conformance.tests.ps1 replaces to see whether the lock is free at that moment.
    param([Parameter(Mandatory)][string] $ToolPath)
    if ($env:SZA_DEFER_OVERVIEW -eq '1') {
        $marker = Get-OverviewDirtyMarkerPath
        if ($env:SZA_DEFER_LOCAL_QUEUE -eq '1') {
            return @{ code = 0; out = ''; deferred = $true }
        }
        $existingMarker = Read-OverviewDirtyMarker -Path $marker
        if ($null -ne $existingMarker -and $existingMarker.PSObject.Properties['needsLocal'] -and [bool]$existingMarker.needsLocal) {
            return @{ code = 0; out = ''; deferred = $true }
        }
        $selfProc = Get-SzaFileDoProcesses -ProcessId $PID | Select-Object -First 1
        $pwshExe = if ($selfProc -and $selfProc.Path) { [string]$selfProc.Path } else { (Get-Process -Id $PID).Path }
        $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
        $psi.ArgumentList.Add('-NoProfile')
        $psi.ArgumentList.Add('-File')
        $psi.ArgumentList.Add($ToolPath)
        $psi.ArgumentList.Add('-ProjectRoot')
        $psi.ArgumentList.Add($script:RepoRoot)
        $psi.ArgumentList.Add('-Fast')
        if ($marker) {
            $psi.ArgumentList.Add('-DirtyMarker')
            $psi.ArgumentList.Add($marker)
        }
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.WorkingDirectory = $script:RepoRoot
        [void][Diagnostics.Process]::Start($psi)
        return @{ code = 0; out = ''; deferred = $true }
    }
    try {
        $portfolioLibDir = Join-Path $libDir '../portfolio/lib'
        $pathsLib = Join-Path $portfolioLibDir 'paths.ps1'
        $qfLib = Join-Path $portfolioLibDir 'queue-file.ps1'
        $libFlags = @(Test-SzaFileDoPaths -Path @($pathsLib, $qfLib))
        if (-not $libFlags[0] -or -not $libFlags[1]) {
            $selfProc = Get-SzaFileDoProcesses -ProcessId $PID | Select-Object -First 1
            $pwshExe = if ($selfProc -and $selfProc.Path) { [string]$selfProc.Path } else { (Get-Process -Id $PID).Path }
            $out = & $pwshExe -NoProfile -File $ToolPath -ProjectRoot $script:RepoRoot -Fast 2>&1
            return @{ code = $LASTEXITCODE; out = ($out -join ' ') }
        }
        $syncResult = & {
            Set-StrictMode -Version Latest
            $ErrorActionPreference = 'Stop'
            # Decided by both function and state (CANONR-0442, CANONR-0574): a dot-sourced library keeps its state in
            # $script: variables of the script that loaded it (which outlive a child & { ... } scope), while its
            # functions stay in the loading scope (discarded when & { ... } exits, or inherited from an outer caller).
            # paths.ps1 keeps no state, so its function is enough.
            if (-not (Test-SzaFunction Find-PqRegisteredRepo)) { . $pathsLib }
            if (-not (Test-SzaFunction Sync-PqRegisteredQueues) -or $null -eq (Get-Variable -Name PqQueueRowPattern -Scope Script -ErrorAction Ignore)) { . $qfLib }
            $lookup = Find-PqRegisteredRepo -ProjectRoot $script:RepoRoot
            if (-not $lookup.ok) { return @{ code = 2; out = $lookup.error } }
            if (-not $lookup.found) { return @{ code = 0; out = '' } }
            $qp = [string]$lookup.queuePath
            if (-not (Test-SzaFileDoPath -Path $qp -PathType Leaf -DotNet)) { return @{ code = 2; out = "portfolio queue not found: $qp (run pq queue -Init)" } }
            $res = Sync-PqRegisteredQueues -Path $qp -Registry $lookup.registry -Key ([string]$lookup.repo.key) -Fast
            if (-not $res.ok) { return @{ code = 2; out = "$($res.error): $($res.message)" } }
            return @{ code = 0; out = '' }
        }
        return $syncResult
    } catch {
        return @{ code = 2; out = $_.Exception.Message }
    }
}

function Get-ReleaseReadyHeaderLines {
    # The header of the ready view (release-queue.ps1 -Show Ready).
    return @(
        '# Release Content (ready)'
        ''
        'Finished as far as its package is concerned. A view of the ticket ledger, sorted by nobody.'
        ''
        ('{0,-62} {1,-15} {2}' -f 'ticket', 'changed', 'status').TrimEnd()
        ''
    )
}

function Get-ReleaseDoneHeaderLines {
    # The header of the shipped view (release-queue.ps1 -Show Done).
    return @(
        '# Shipped Release Packages'
        ''
        'What actually went out, newest first. Each block is one shipment of one release package, rendered'
        'from the ticket ledger.'
        ''
    )
}

function Select-ReleaseLines {
    # Walk one side of the plan - the queue file's lines or the ledger's finished side: refresh each
    # ticket from the catalog, keep the ones that still belong here, and hand the rest to [$Moved] for
    # the sibling side.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()] $Lines,
        [Parameter(Mandatory)][hashtable] $ById,
        [Parameter(Mandatory)][hashtable] $Seen,
        [Parameter(Mandatory)][string] $Stamp,
        [Parameter(Mandatory)][bool] $WantReady,
        [Parameter(Mandatory)] $Moved
    )
    # ,$kept on every exit: a bare `return $list` unrolls into a fixed-size object[], and the
    # caller's later .Insert() would fail with "Collection was of a fixed size".
    $kept = New-Object System.Collections.Generic.List[object]

    # S1725: the id of the ticket line standing directly above the current one, within this file.
    # A line that crosses to the sibling file carries it as an anchor, so coming back it can be put
    # where the owner had it instead of at the end of its package. Before this the package survived a
    # round trip and the position did not - and the position is what the ticket picker reads as the
    # order of work, so a status that went ready and came back silently re-prioritised its own ticket.
    $previousTicketId = $null
    # One answer per status name, not per row: this walks every finished row of the ledger on each write (CANONR-1207).
    $readyByStatus = @{}

    foreach ($line in $Lines) {
        if ($line.Kind -ne 'ticket') { $kept.Add($line); continue }
        # S1698: one line per id, across BOTH files. $Seen is shared by the two passes, so this
        # collapses a line duplicated inside one file and a ticket listed in queue AND ready
        # alike. Dropping the later occurrence is what makes -Reconcile the remedy -Validate
        # prints for "duplicate line": before this, both copies were refreshed and written back,
        # so the validator kept failing however many times the operator ran the fix.
        if ($Seen.ContainsKey($line.Id)) {
            $script:ReleaseQueueDuplicatesDropped++
            continue
        }
        if (-not $ById.ContainsKey($line.Id)) { continue }   # archived / deleted

        $rec = $ById[$line.Id]
        $Seen[$line.Id] = $true
        $changed = if ($line.Status -ne $rec.status) { $Stamp } else { $line.Changed }
        $status = [string]$rec.status
        $ready = $readyByStatus[$status]
        if ($null -eq $ready) {
            $ready = [bool](Test-ReleaseReadyStatus -Status $status)
            $readyByStatus[$status] = $ready
        }
        if ($ready -eq $WantReady -and $WantReady) {
            # Reuse unchanged finished row objects in place to avoid allocating thousands of copies per write (CANONR-1207).
            $ticket = [System.IO.Path]::GetFileNameWithoutExtension([string]$rec.file)
            if ($line.Ticket -cne $ticket) { $line.Ticket = $ticket }
            if ($line.Changed -cne $changed) { $line.Changed = $changed }
            if ($line.Status -cne $status) { $line.Status = $rec.status }
            $previousTicketId = $line.Id
            $kept.Add($line)
            continue
        }
        $notesProp = $line.PSObject.Properties['Notes']
        $row = [pscustomobject]@{
            Kind    = 'ticket'
            Release = $line.Release                      # the owner's package assignment survives
            Ticket  = [System.IO.Path]::GetFileNameWithoutExtension([string]$rec.file)
            Changed = $changed
            Status  = $rec.status
            Id      = $line.Id
            After   = $previousTicketId                  # S1725: and so does its place in the block
            Notes   = @(if ($null -ne $notesProp) { $notesProp.Value })
        }
        $previousTicketId = $line.Id
        if ($ready -eq $WantReady) { $kept.Add($row) } else { $Moved.Add($row) }
    }
    return ,$kept
}

function Test-ReleaseQueueOwnerGatedRow {
    # A queue row whose spec says the owner starts it by hand. In a hand-sorted plan such a row
    # terminates the block it stands in - it is the package's release line - so nothing may be
    # appended below it. The spec is found by the row's own name, which IS the spec file's base
    # name, so no catalog lookup is needed on this path.
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Ticket)
    if ([string]::IsNullOrWhiteSpace($Ticket)) { return $false }
    return (Test-OwnerGatedSpec -Path (Join-Path $script:SpecsDirPath "$Ticket.md"))
}

function Find-ReleaseBlockInsertIndex {
    # Where a row with no anchor belongs: inside its package's own block, above the owner-gated
    # boundary row that ends it. Returns the index to insert AFTER, or -1 when the file carries no
    # heading for that package - the caller then appends at the end and the writer creates the
    # section, which is right for a package the plan has not opened yet.
    #
    # S2921: before this the search knew only "the last ticket line of the same package", which
    # answers both questions wrong. A package that ends with its boundary ticket got every new row
    # BELOW the release line, where the owner reads it as the next package while every script reads
    # it as this one; and a package holding a heading but no rows yet was indistinguishable from a
    # package that does not exist, so the row went to the very end of the file and grew a SECOND
    # heading with the same number, splitting the owner's plan in two.
    param(
        [Parameter(Mandatory)] $Target,
        [Parameter(Mandatory)][AllowEmptyString()][string] $Release
    )
    $wanted = Format-ReleaseQueueSection -Release $Release
    $blockStart = -1
    $blockEnd = -1
    for ($i = 0; $i -lt $Target.Count; $i++) {
        if ($Target[$i].Kind -eq 'ticket') { continue }
        $heading = Get-ReleaseSectionHeading -Text ([string] $Target[$i].Text)
        if ($null -eq $heading) { continue }
        if ($blockStart -lt 0) {
            if ($heading -eq $wanted) { $blockStart = $i }
            continue
        }
        # The first heading after ours closes the block, whatever package it names.
        $blockEnd = $i - 1
        break
    }
    if ($blockStart -lt 0) { return -1 }
    if ($blockEnd -lt 0) { $blockEnd = $Target.Count - 1 }

    $lastTicket = -1
    for ($i = $blockStart + 1; $i -le $blockEnd; $i++) {
        if ($Target[$i].Kind -ne 'ticket') { continue }
        # Stop at the FIRST gated row rather than scanning to the end: it is the release line, and
        # stopping is also what keeps the cost down - the spec bodies below it are never read.
        if (Test-ReleaseQueueOwnerGatedRow -Ticket ([string] $Target[$i].Ticket)) { return $i - 1 }
        $lastTicket = $i
    }
    if ($lastTicket -ge 0) { return $lastTicket }

    # No ticket rows at all: land after the block's last written line - its heading, or the owner's
    # note under it - rather than under the blank lines that separate it from the next package.
    $tail = $blockEnd
    while ($tail -gt $blockStart -and $Target[$tail].Kind -ne 'ticket' -and
        [string]::IsNullOrWhiteSpace([string] $Target[$tail].Text)) { $tail-- }
    return $tail
}

function Add-ReleaseLines {
    # Place each addition inside its own release block, so blocks stay grouped and nothing jumps
    # above work the owner already ordered - or below the boundary row that ends the package.
    param(
        [Parameter(Mandatory)] $Target,
        [Parameter(Mandatory)] $Additions
    )
    # S1698: an id already standing in the target file is never appended a second time. The
    # Select pass makes this unreachable for well-formed input; it stays as the last barrier,
    # because this is the only place a line is created rather than carried over.
    $present = @{}
    foreach ($t in $Target) { if ($t.Kind -eq 'ticket') { $present[$t.Id] = $true } }

    foreach ($add in $Additions) {
        if ($present.ContainsKey($add.Id)) {
            $script:ReleaseQueueDuplicatesDropped++
            continue
        }
        $present[$add.Id] = $true
        $insertAt = -1
        # S1725: put the line back where it stood, when we know where that was. The anchor is the id
        # of the line it used to follow; if that line is still here, the returning ticket goes right
        # after it. Only when the anchor is gone - or was never recorded, as for a brand-new ticket -
        # does it fall back to the end of its package block, which is the correct place for something
        # the owner has not ordered yet.
        $anchorId = if ($add.PSObject.Properties['After']) { $add.After } else { $null }
        if ($anchorId) {
            for ($i = 0; $i -lt $Target.Count; $i++) {
                if ($Target[$i].Kind -eq 'ticket' -and $Target[$i].Id -eq $anchorId) { $insertAt = $i; break }
            }
        }
        if ($insertAt -lt 0) {
            $insertAt = Find-ReleaseBlockInsertIndex -Target $Target -Release ([string] $add.Release)
        }
        if ($insertAt -ge 0) { $Target.Insert($insertAt + 1, $add) } else { $Target.Add($add) }
    }
}

# -- The seed (S0151): moving an existing ledger onto the plan files --------------------------------
#
# The sync never adds a READY ticket that stands in neither file - it shipped in an earlier package, is the premise.
# For a project that adopts the plan files with built-and-unshipped work already in its ledger the premise is false,
# and the sync cannot repair it. The seed is the owner's one-off for that moment: it adds those tickets to one
# package of the ready file, and splits a hand-kept queue file by status the way the sync does - keeping the
# owner's `#` group comment lines with the rows that move.

function ConvertTo-ReleaseSeedMoment {
    # `yyyy-MM-dd HH:mm` (the ledger's `updated`) or `yyyy-MM-dd` (midnight) -> [datetime]; $null for any other shape.
    param([AllowEmptyString()][AllowNull()][string] $Text)
    $probe = "$Text".Trim()
    $moment = [datetime]::MinValue
    foreach ($format in 'yyyy-MM-dd HH:mm', 'yyyy-MM-dd') {
        if ([datetime]::TryParseExact($probe, $format, [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref] $moment)) {
            return $moment
        }
    }
    return $null
}

function Get-ReleaseRowGroups {
    # Ticket id -> the group its row stands in: the `#` lines written above the row inside its package block, since
    # the previous row. A row with no `#` line of its own inherits the group of the row above it, so one comment
    # covers every row beneath it until the next `#` line or the next package heading. The `#` lines that open the
    # file, above its first package heading, are the file's own header and belong to no group.
    param([Parameter(Mandatory)] $Lines)
    $map = @{}
    $pending = New-Object System.Collections.Generic.List[string]
    $current = $null
    $count = 0
    $opened = $false
    foreach ($l in $Lines) {
        if ($l.Kind -eq 'ticket') {
            if ($pending.Count -gt 0) {
                $count++
                $current = @{ Key = "group$count"; Lines = $pending.ToArray() }
                $pending.Clear()
            }
            if ($null -ne $current) { $map[[string] $l.Id] = $current }
            continue
        }
        $text = [string] $l.Text
        if ($null -ne (Get-ReleaseSectionHeading -Text $text)) {
            $opened = $true
            $pending.Clear()
            $current = $null
            continue
        }
        if ($opened -and $text.TrimStart().StartsWith('#')) { $pending.Add($text) }
    }
    return $map
}

function Add-ReleaseSeedRows {
    # Put each row at the end of its package block in the target file, in the order given. The first row of a group
    # is preceded by the group's `#` lines. A package the file has no heading for gets its heading as a written line
    # here, before the comments: the writer emits a missing heading only right above a row, which would put the
    # comments in the package above.
    param(
        [Parameter(Mandatory)] $Target,
        [Parameter(Mandatory)][AllowEmptyCollection()] $Additions
    )
    $byPackage = [ordered]@{}
    foreach ($add in $Additions) {
        $key = Format-ReleaseQueueSection -Release ([string] $add.Release)
        if (-not $byPackage.Contains($key)) { $byPackage[$key] = New-Object System.Collections.Generic.List[object] }
        $byPackage[$key].Add($add)
    }
    foreach ($key in @($byPackage.Keys)) {
        $insert = New-Object System.Collections.Generic.List[object]
        $lastGroup = $null
        foreach ($add in $byPackage[$key]) {
            $groupKey = $null
            if ($null -ne $add.Group) {
                $groupKey = [string] $add.Group.Key
                if ($groupKey -ne $lastGroup) {
                    foreach ($text in $add.Group.Lines) { $insert.Add([pscustomobject]@{ Kind = 'verbatim'; Text = [string] $text }) }
                }
            }
            $lastGroup = $groupKey
            $insert.Add($add)
        }
        $at = Find-ReleaseBlockInsertIndex -Target $Target -Release $key
        if ($at -ge 0) {
            $Target.InsertRange($at + 1, $insert)
        } else {
            $Target.Add([pscustomobject]@{ Kind = 'verbatim'; Text = $key })
            $Target.AddRange($insert)
        }
    }
}

function Invoke-ReleaseSeed {
    # Computes the seed over the plan as it stands and, with -Apply, writes it. The caller holds the catalog
    # lock for the whole call. Without -Apply nothing is written, so the report is exactly what -Apply would do.
    #
    #   moved      queue-file rows whose ledger status is ready -> the finished side, same package, group lines kept
    #   returned   finished-side rows whose ledger status fell below Implemented -> the queue file (the sync's move)
    #   added      ready tickets of the ledger on neither side, last updated at or after -Since -> package $Release
    #   leftOut    ready tickets of the ledger on neither side that -Since excludes, or that already shipped
    #   queueAdded unfinished tickets on neither side -> the queue at the open package (what every ledger write does)
    #
    # Nothing existing is reordered and no row changes its package.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]] $Records,
        [Parameter(Mandatory)][string] $Release,
        [AllowNull()] $SinceMoment = $null,
        [switch] $Apply
    )
    $report = [pscustomobject]@{
        Release           = $Release
        Since             = $SinceMoment
        Applied           = [bool] $Apply
        Moved             = (New-Object System.Collections.Generic.List[object])
        Returned          = (New-Object System.Collections.Generic.List[object])
        Added             = (New-Object System.Collections.Generic.List[object])
        LeftOut           = (New-Object System.Collections.Generic.List[object])
        QueueAdded        = (New-Object System.Collections.Generic.List[object])
        DuplicatesDropped = 0
    }

    $byId = @{}
    foreach ($r in $Records) { $byId[$r.id] = $r }
    $stamp = Get-ReleaseChangedStamp
    $seen = @{}
    $toReady = New-Object System.Collections.Generic.List[object]
    $toQueue = New-Object System.Collections.Generic.List[object]
    $script:ReleaseQueueDuplicatesDropped = 0

    $archived = @()
    $import = $null
    if (-not (Test-LegacyPlanImported)) {
        $archived = Read-JsonlFile -Path $script:ArchivePath
        $import = Import-LegacyReleaseFiles -Records $Records -ArchiveRecords $archived -QueueIds (Get-QueueIdSet)
    }
    $readyLines = Get-ReadyLinesFromRecords -Records $Records
    if ($null -ne $import) { Add-ReadyRows -Target $readyLines -Additions $import.ReadyRows }

    $queueLines = Read-ReleaseQueue
    $groups = Get-ReleaseRowGroups -Lines $queueLines
    $keptQueue = Select-ReleaseLines -Lines $queueLines -ById $byId -Seen $seen `
        -Stamp $stamp -WantReady $false -Moved $toReady
    $keptReady = Select-ReleaseLines -Lines $readyLines -ById $byId -Seen $seen `
        -Stamp $stamp -WantReady $true -Moved $toQueue
    foreach ($row in $toQueue) { $report.Returned.Add($row) }

    $readyAdds = New-Object System.Collections.Generic.List[object]
    foreach ($row in $toReady) {
        $group = $null
        if ($groups.ContainsKey([string] $row.Id)) { $group = $groups[[string] $row.Id] }
        $moved = [pscustomobject]@{
            Kind = 'ticket'; Release = $row.Release; Ticket = $row.Ticket; Changed = $row.Changed
            Status = $row.Status; Id = $row.Id; Group = $group
            Notes = @(if ($null -ne $group) { $group.Lines })
        }
        $readyAdds.Add($moved)
        $report.Moved.Add($moved)
    }

    $current = Get-CurrentRelease
    foreach ($r in ($Records | Sort-Object -Property id)) {
        if ($seen.ContainsKey($r.id)) { continue }
        $updatedProp = $r.PSObject.Properties['updated']
        $updatedText = if ($null -ne $updatedProp) { [string] $updatedProp.Value } else { '' }
        if (-not (Test-ReleaseReadyStatus -Status $r.status)) {
            $queueRow = [pscustomobject]@{
                Kind = 'ticket'; Release = $current; Ticket = (Get-TicketBaseName -File $r.file)
                Changed = (ConvertTo-ReleaseChangedStamp -Value $updatedText); Status = $r.status; Id = $r.id
            }
            $toQueue.Add($queueRow)
            $report.QueueAdded.Add($queueRow)
            continue
        }
        $reason = ''
        if (@(Get-RecordShipments -Record $r).Count -gt 0) { $reason = 'recorded as shipped' }
        elseif ($null -ne $SinceMoment) {
            $moment = ConvertTo-ReleaseSeedMoment -Text $updatedText
            if ($null -eq $moment) { $reason = 'no readable updated stamp to place against -Since' }
            elseif ($moment -lt $SinceMoment) { $reason = 'last updated before -Since' }
        }
        $item = [pscustomobject]@{
            Kind = 'ticket'; Release = $Release; Ticket = (Get-TicketBaseName -File $r.file)
            Changed = (ConvertTo-ReleaseChangedStamp -Value $updatedText); Status = $r.status; Id = $r.id
            Group = $null; Notes = @(); Updated = $updatedText; Reason = $reason
        }
        if ($reason) { $report.LeftOut.Add($item) } else { $readyAdds.Add($item); $report.Added.Add($item) }
    }

    Add-ReleaseLines -Target $keptQueue -Additions $toQueue
    Add-ReleaseSeedRows -Target $keptReady -Additions $readyAdds
    $report.DuplicatesDropped = $script:ReleaseQueueDuplicatesDropped

    if ($Apply) {
        $kept = Set-PackageFields -ById $byId -Lines $keptReady
        foreach ($r in $Records) { if (-not $kept.ContainsKey([string]$r.id)) { Remove-PackageFields -Record $r } }
        Write-ReleaseFile -Path $script:ReleaseQueuePath -Lines $keptQueue
        Write-JsonlFile -Path $script:CatalogPath -Lines @(Format-CatalogLines -Records $Records)
        if ($null -ne $import) {
            if ($import.ArchiveChanged) { Write-ArchiveCatalog -Records $archived }
            Set-LegacyPlanImported
        }
    }
    return $report
}

function Write-ArchiveCatalog {
    # Writes the ARCHIVE journal. Empty set allowed (e.g. nothing archived yet). An archived ticket is on no
    # side of the plan, so the package fields leave it here; its shipment history stays.
    param([AllowEmptyCollection()][object[]] $Records = @())
    try {
        foreach ($r in $Records) { if ($null -ne $r) { Remove-PackageFields -Record $r } }
        # @() - an empty set formats to $null, which Write-JsonlFile refuses (S2400).
        $lines = @(Format-CatalogLines -Records $Records)
        Write-JsonlFile -Path $script:ArchivePath -Lines $lines
    } finally {
        Clear-SzaJsonlCache -Path $script:ArchivePath
    }
}

function Add-ArchiveRecord {
    # Append (or replace-by-id) a single record into the archive journal.
    # Idempotent: re-archiving the same id replaces its row, never duplicates.
    param([Parameter(Mandatory)] $Record)
    # Direct assignment (not @()) - Read-JsonlFile uses the ,$arr anti-unroll
    # idiom, which @() would re-nest into a single element.
    $existing = Read-JsonlFile -Path $script:ArchivePath
    $kept = @($existing | Where-Object { $_.id -ne $Record.id })
    $kept += $Record
    Write-ArchiveCatalog -Records ([object[]]$kept)
}

function Get-BurnedIdsPath {
    return $script:BurnedIdsPath
}

function Read-BurnedIds {
    # Ids allocated and later removed from both journals. Missing file -> empty, never an error:
    # a repo that has never purged anything is the normal case.
    # Direct assignment (not @()) - Read-JsonlFile uses the ,$arr anti-unroll idiom, which @() would
    # re-nest into a single element, and the caller would then read .id off a bare array.
    $rows = Read-JsonlFile -Path $script:BurnedIdsPath
    return ,$rows
}

function Add-BurnedIds {
    # Append-only, deduplicated by id. Never removes: an id that returns to circulation is exactly
    # the failure this registry exists to prevent.
    param(
        [Parameter(Mandatory)][string[]] $Ids,
        [Parameter(Mandatory)][string] $Reason
    )
    $existing = Read-JsonlFile -Path $script:BurnedIdsPath
    $known = @{}
    foreach ($e in $existing) { $known[$e.id] = $true }
    $rows = New-Object System.Collections.Generic.List[string]
    foreach ($e in $existing) { $rows.Add(($e | ConvertTo-Json -Compress)) }
    $added = 0
    foreach ($id in ($Ids | Sort-Object -Unique)) {
        if ($known.ContainsKey($id)) { continue }
        $rows.Add(([pscustomobject]@{ id = $id; reason = $Reason; burned = (Get-Today) } | ConvertTo-Json -Compress))
        $added++
    }
    Write-JsonlFile -Path $script:BurnedIdsPath -Lines ([string[]]$rows)
    return $added
}

function Get-MaxTicketNumberInJsonl {
    # Fast max-id scan for New-CatalogId: extracts `"id":"..."` from line-anchored JSONL rows without
    # full ConvertFrom-Json + Sort-Object; falls back to Read-JsonlFile if any non-empty line differs.
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][regex] $CurrentRegex
    )
    if (-not [IO.File]::Exists($Path)) { return 0 }
    $normPath = [IO.Path]::GetFullPath($Path)
    $fi = [IO.FileInfo]::new($normPath)
    if (-not $fi.Exists -or $fi.Length -eq 0) { return 0 }
    $cache = Get-SzaJsonlCache
    $cached = $null
    if ($cache.TryGetValue($normPath, [ref]$cached) -and $cached.Ticks -eq $fi.LastWriteTimeUtc.Ticks -and $cached.Length -eq $fi.Length) {
        $maxC = 0
        foreach ($r in $cached.Records) {
            $m = $CurrentRegex.Match([string]$r.id)
            $n = if ($m.Success) { [int]$m.Groups[1].Value } else { ConvertTo-SzaTicketNumber ([string]$r.id) }
            if ($null -ne $n -and $n -gt $maxC) { $maxC = $n }
        }
        return $maxC
    }
    $raw = [string](Get-SzaFileDoText -Path $normPath)
    if ([string]::IsNullOrWhiteSpace($raw)) { return 0 }
    $idRx = [regex]::new('^\s*\{\s*"id"\s*:\s*"([^"\\]+)"')
    $max = 0
    foreach ($line in $raw.Split([char]10)) {
        $t = $line.Trim()
        if ($t.Length -eq 0) { continue }
        $lm = $idRx.Match($t)
        if (-not $lm.Success) {
            # Unexpected key ordering or escaping: fall back to full JSONL parse for exactness.
            $maxFb = 0
            foreach ($r in (Read-JsonlFile -Path $normPath)) {
                $m = $CurrentRegex.Match([string]$r.id)
                $n = if ($m.Success) { [int]$m.Groups[1].Value } else { ConvertTo-SzaTicketNumber ([string]$r.id) }
                if ($null -ne $n -and $n -gt $maxFb) { $maxFb = $n }
            }
            return $maxFb
        }
        $idVal = $lm.Groups[1].Value
        $m = $CurrentRegex.Match($idVal)
        $n = if ($m.Success) { [int]$m.Groups[1].Value } else { ConvertTo-SzaTicketNumber $idVal }
        if ($null -ne $n -and $n -gt $max) { $max = $n }
    }
    return $max
}

function New-CatalogId {
    # Must scan archive too - an archived id must never be reissued - and the burned registry, whose
    # ids are gone from both journals yet just as spent (S1534).
    param([AllowEmptyCollection()][object[]] $ActiveRecords)
    $active = if ($PSBoundParameters.ContainsKey('ActiveRecords') -and $null -ne $ActiveRecords) { $ActiveRecords } else { Read-Catalog }
    $spec = Get-SzaTicketIdSpec
    $max = 0
    # The current shape is matched here, once per ledger row; ConvertTo-SzaTicketNumber answers for any other id.
    $current = [regex]::new('^' + [regex]::Escape($spec.prefix) + '(\d{' + $spec.width + '})$', 'IgnoreCase')
    foreach ($r in $active) {
        $m = $current.Match([string]$r.id)
        $n = if ($m.Success) { [int]$m.Groups[1].Value } else { ConvertTo-SzaTicketNumber ([string]$r.id) }
        if ($null -ne $n -and $n -gt $max) { $max = $n }
    }
    $archMax = Get-MaxTicketNumberInJsonl -Path $script:ArchivePath -CurrentRegex $current
    if ($archMax -gt $max) { $max = $archMax }
    $burnMax = Get-MaxTicketNumberInJsonl -Path $script:BurnedIdsPath -CurrentRegex $current
    if ($burnMax -gt $max) { $max = $burnMax }
    $next = $max + 1
    $last = [int][Math]::Pow(10, $spec.width) - 1
    if ($next -gt $last) { throw "Id space exhausted ($(Format-SzaTicketId $last) reached)." }
    return (Format-SzaTicketId $next)
}

function Find-Record {
    # Resolve by id against the active journal, falling back to the archive
    # journal on a miss so archived tickets stay reachable transparently.
    # TASK-FLOW 0.37: an id a prefix migration replaced resolves to the record that carries it in `formerIds`.
    param([Parameter(Mandatory)][string] $Id)
    $active = Read-JsonlFile -Path $script:CatalogPath
    foreach ($r in $active) {
        if ($r.id -eq $Id) { return $r }
    }
    foreach ($r in $active) {
        if (Test-RecordFormerId -Record $r -Id $Id) { return $r }
    }
    $archived = Read-JsonlFile -Path $script:ArchivePath
    foreach ($r in $archived) {
        if ($r.id -eq $Id) { return $r }
    }
    foreach ($r in $archived) {
        if (Test-RecordFormerId -Record $r -Id $Id) { return $r }
    }
    return $null
}

function Test-RecordFormerId {
    # Whether a record lists the id among the old ids a prefix migration gave it (the optional field `formerIds`).
    param($Record, [string] $Id)
    if ($null -eq $Record -or -not $Id) { return $false }
    $p = $Record.PSObject.Properties['formerIds']
    if ($null -eq $p -or $null -eq $p.Value) { return $false }
    foreach ($f in @($p.Value)) { if ([string]$f -ieq $Id) { return $true } }
    return $false
}

function Resolve-CatalogId {
    # The current id for an id or a former id (TASK-FLOW 0.37). An id no record carries is returned unchanged, so the
    # caller's own "not found" message still names what was asked for.
    param([Parameter(Mandatory)][string] $Id)
    # Check an already-cached active journal before touching disk again (CANONR-1219).
    if ($script:CatalogPath -and [System.IO.File]::Exists($script:CatalogPath)) {
        $normCat = [IO.Path]::GetFullPath($script:CatalogPath)
        $fiCat = [IO.FileInfo]::new($normCat)
        $catCache = Get-SzaJsonlCache
        $cachedCat = $null
        if ($catCache.TryGetValue($normCat, [ref]$cachedCat) -and $cachedCat.Ticks -eq $fiCat.LastWriteTimeUtc.Ticks -and $cachedCat.Length -eq $fiCat.Length) {
            foreach ($r in $cachedCat.Records) { if ($r.id -eq $Id) { return [string]$r.id } }
            foreach ($r in $cachedCat.Records) { if (Test-RecordFormerId -Record $r -Id $Id) { return [string]$r.id } }
        } elseif ($Id -cmatch '\A[A-Za-z0-9-]+\z') {
            # The usual answer without a parse: the ledger writer puts the id first, so a line that opens with this very id is
            # its record. The caller parses the journal again under the lock anyway (CANONR-1207).
            $text = "`n" + (Get-SzaFileDoText -Path $script:CatalogPath)
            if ($text.Contains("`n{`"id`":`"$Id`",", [StringComparison]::Ordinal)) { return $Id }
        }
    }
    $active = Read-JsonlFile -Path $script:CatalogPath
    foreach ($r in $active) { if ($r.id -eq $Id) { return [string]$r.id } }
    foreach ($r in $active) { if (Test-RecordFormerId -Record $r -Id $Id) { return [string]$r.id } }
    $archived = Read-JsonlFile -Path $script:ArchivePath
    foreach ($r in $archived) { if ($r.id -eq $Id) { return [string]$r.id } }
    foreach ($r in $archived) { if (Test-RecordFormerId -Record $r -Id $Id) { return [string]$r.id } }
    return $Id
}

function Resolve-SpecPath {
    # Resolve a record's `file` (repo-relative, e.g. 'PLAN/S0290_*.md') or an
    # already-absolute path to an absolute filesystem path.
    param([Parameter(Mandatory)][string] $PathRef)
    $p = $PathRef -replace '/', '\'
    if ([System.IO.Path]::IsPathRooted($p)) { return $p }
    return (Join-Path $script:RepoRoot $p)
}

function Move-PathWithRetry {
    # Rename a file or a folder, retried for a short while when a reader holds it open - the same window
    # Move-ReplaceFile waits out (every reader of a spec opens it without FileShare.Delete for a few
    # milliseconds, and a rename that lands inside it fails). The wait is bounded; after it the error is the caller's.
    param(
        [Parameter(Mandatory)][string] $Source,
        [Parameter(Mandatory)][string] $Destination,
        [switch] $Directory,
        [int] $TimeoutMs = 3000
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $delay = 10
    while ($true) {
        try {
            Move-SzaFileDoItem -Source $Source -Destination $Destination -Permanent -NoUndo
            return
        }
        catch [System.IO.IOException], [System.UnauthorizedAccessException] {
            if ($sw.ElapsedMilliseconds -ge $TimeoutMs) { throw }
            Start-Sleep -Milliseconds $delay
            if ($delay -lt 100) { $delay *= 2 }
        }
        catch {
            if ($_.Exception.Message -notmatch 'exit 12|Access is denied|being used by another process') { throw }
            if ($sw.ElapsedMilliseconds -ge $TimeoutMs) { throw }
            Start-Sleep -Milliseconds $delay
            if ($delay -lt 100) { $delay *= 2 }
        }
    }
}

function Update-SpecSelfCitations {
    # S0084: a spec that cites its own place by a repository-rooted path - the attachments the evidence relocator
    # copied (relocate-temp-evidence.ps1 writes "<specsDir>/<id>_<slug>/attachments/<name>") or any other file in its
    # folder, or the spec file itself - cites a path that stops existing when TASK-FLOW rule 70 moves the file and
    # folder into the other directory. Called by Move-SpecToStatusHome after both renames, on the moved files, with the
    # row's old and new `file`: every citation of the old base path (the file path without ".md", followed by "/" or
    # ".md") becomes the new one. The citations are rewritten for the home the files actually reached, so a refused
    # move (a collision, an alternate-catalog run, a repository with one directory) leaves them as they were.
    #
    # Section 0 is verbatim captured material and is left alone, the exemption the evidence gate and the relocator
    # apply. Relative Markdown links to targets that stay behind are rewritten separately by
    # Update-SpecRelativeLinks (_spec-links.ps1); links within the moved spec/folder move together. Returns
    # how many citations were rewritten.
    param(
        [Parameter(Mandatory)][string] $OldFileRel,
        [Parameter(Mandatory)][string] $NewFileRel,
        [Parameter(Mandatory)][string[]] $Files
    )
    $oldBase = ($OldFileRel -replace '\\', '/') -replace '\.md$', ''
    $newBase = ($NewFileRel -replace '\\', '/') -replace '\.md$', ''
    if ($oldBase -ceq $newBase) { return 0 }
    # The lookbehind keeps "PLAN/DONE/S1_t" and "sub/PLAN/S1_t" from matching "PLAN/S1_t".
    $citation = [regex]::new('(?<![\w/.\-])' + [regex]::Escape($oldBase) + '(?=/|\.md(?!\w))')
    $replacement = $newBase.Replace('$', '$$')
    $count = 0
    foreach ($target in $Files) {
        $raw = Get-SzaFileDoText -Path $target -PreserveEol
        if (-not $citation.IsMatch($raw)) {
            Set-SzaFileDoStoredText -Path $target -Text $raw -HasBom $false
            continue
        }
        $newline = if ($raw.Contains("`r`n")) { "`r`n" } else { "`n" }
        $lines = $raw -split '\r?\n'
        $changed = $false
        $inSectionZero = $false
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $line = $lines[$i]
            if ($line -match '^##\s+0\.') { $inSectionZero = $true; continue }
            if ($inSectionZero -and $line -match '^##\s+(?!0\.)') { $inSectionZero = $false }
            if ($inSectionZero) { continue }
            $hits = $citation.Matches($line).Count
            if ($hits -eq 0) { continue }
            $lines[$i] = $citation.Replace($line, $replacement)
            $count += $hits
            $changed = $true
        }
        if ($changed) {
            $updatedText = $lines -join $newline
            Set-SzaFileDoText -Path $target -Content $updatedText -Replace
            Set-SzaFileDoStoredText -Path $target -Text $updatedText -HasBom $false
        } else {
            Set-SzaFileDoStoredText -Path $target -Text $raw -HasBom $false
        }
    }
    return $count
}

function Find-SpecFolders {
    <#
    .SYNOPSIS
        Find all top-level subdirectories under $Directory that belong to $Record.
    #>
    param(
        [Parameter(Mandatory)] $Record,
        [Parameter(Mandatory)][string] $Directory,
        [string] $ExcludeDir = '',
        [string] $FileAbs = ''
    )
    if ([string]::IsNullOrWhiteSpace($Directory) -or -not (Test-SzaFileDoPath -Path $Directory -PathType Container)) {
        return ,([string[]]@())
    }
    $dirNorm = [System.IO.Path]::GetFullPath($Directory).TrimEnd('\', '/')
    $exclNorm = if ([string]::IsNullOrWhiteSpace($ExcludeDir)) { '' } else { [System.IO.Path]::GetFullPath($ExcludeDir).TrimEnd('\', '/') }
    $sep = [System.IO.Path]::DirectorySeparatorChar

    $stem = ''
    if (-not [string]::IsNullOrWhiteSpace($FileAbs) -and $FileAbs.EndsWith('.md', [System.StringComparison]::OrdinalIgnoreCase)) {
        $stem = [System.IO.Path]::GetFileNameWithoutExtension($FileAbs)
    }
    $nameProp = $Record.PSObject.Properties['name']
    $slug = if ($null -ne $nameProp -and $null -ne $nameProp.Value) { [string]$nameProp.Value } else { '' }
    $recId = [string]$Record.id
    $idSlug = if (-not [string]::IsNullOrWhiteSpace($slug)) { "${recId}_${slug}" } else { '' }

    $formerIdPatterns = [System.Collections.Generic.List[string]]::new()
    $idSeen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if (-not [string]::IsNullOrWhiteSpace($recId)) { [void]$idSeen.Add($recId) }
    $formerProp = $Record.PSObject.Properties['formerIds']
    if ($null -ne $formerProp -and $null -ne $formerProp.Value) {
        foreach ($fid in @($formerProp.Value)) {
            $fs = "$fid".Trim()
            if ($fs -and $idSeen.Add($fs)) {
                $formerIdPatterns.Add('^' + [regex]::Escape($fs) + '(?:$|[_ -])')
            }
        }
    }
    $currentSlugFallbackPattern = if (-not [string]::IsNullOrWhiteSpace($recId)) { '^' + [regex]::Escape($recId) + '[_ -]' } else { '' }

    $legacyNumPattern = ''
    if (-not [string]::IsNullOrWhiteSpace($slug)) {
        $num = $null
        try { $num = ConvertTo-SzaTicketNumber $recId } catch { $num = $null }
        if ($null -eq $num -and $recId -match '(\d+)$') { $num = [int]$Matches[1] }
        if ($null -ne $num) {
            $legacyNumPattern = '^0*' + [string]$num + '[_ -]' + [regex]::Escape($slug) + '$'
        }
    }

    $candidates = [System.Collections.Generic.List[string]]::new()
    foreach ($sub in @(Get-SzaFileDoChildDirectories -Path $dirNorm -IncludeHidden)) {
        $subNorm = $sub.TrimEnd('\', '/')
        if ($exclNorm) {
            if ($subNorm -ieq $exclNorm) { continue }
            if ($exclNorm.StartsWith($subNorm + $sep, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        }
        $candidates.Add($sub)
    }

    $hasExactPrimary = $false
    foreach ($sub in $candidates) {
        $subName = [System.IO.Path]::GetFileName($sub)
        if (($stem -and $subName -ieq $stem) -or ($idSlug -and $subName -ieq $idSlug)) {
            $hasExactPrimary = $true
            break
        }
    }

    $matchesList = [System.Collections.Generic.List[string]]::new()
    foreach ($sub in $candidates) {
        $subName = [System.IO.Path]::GetFileName($sub)
        $matched = $false
        if ($stem -and $subName -ieq $stem) { $matched = $true }
        elseif ($idSlug -and $subName -ieq $idSlug) { $matched = $true }
        elseif ($recId -and $subName -ieq $recId) { $matched = $true }
        else {
            foreach ($rx in $formerIdPatterns) {
                if ($subName -imatch $rx) { $matched = $true; break }
            }
            if (-not $matched -and $legacyNumPattern -and $subName -imatch $legacyNumPattern) {
                $matched = $true
            }
            if (-not $matched -and -not $hasExactPrimary -and $currentSlugFallbackPattern -and $subName -imatch $currentSlugFallbackPattern) {
                $matched = $true
            }
        }
        if ($matched) { $matchesList.Add($sub) }
    }
    return @($matchesList | Sort-Object -Unique)
}

function Move-SpecToStatusHome {
    # TASK-FLOW rules 17 and 70: a closed/finished ticket's spec file leaves the working folder with its status.
    # Entering Implemented, Verified, BlockNeedUserTest or Archived moves the spec file, and its matching folders
    # when any exist, from paths.specsDir into paths.specArchiveDir; leaving that set moves them back.
    #
    # Called by every writer of a status (update.ps1, close.ps1, bulk-update.ps1, delete.ps1) AFTER the gates of the
    # target status passed - they read the spec at the path the row still names - and under the catalog lock, BEFORE
    # the journal write, so the caller writes the returned `file` in the same write.
    #
    # Best effort, and it never throws: the status change is the contract, the folder is housekeeping. Every
    # case that cannot be moved cleanly returns moved = $false with the reason in `note`; a row the move left
    # behind is healed by reconcile-spec-homes.ps1 or the queue sync (rule 68). Silent no-ops (note empty): a status
    # that moves nothing, a file that is already at home with no stray folders, a file outside the top level of the
    # folder it would leave, and a repository whose two directories are one (that is how a repository opts out).
    #
    # Returns @{ moved; file; note; foldersMoved }: `file` is the row's `file` to write (unchanged unless moved).
    param(
        [Parameter(Mandatory)] $Record,
        [string] $OldStatus,
        [Parameter(Mandatory)][string] $NewStatus
    )
    $result = [pscustomobject]@{ moved = $false; file = [string]$Record.file; note = ''; foldersMoved = 0 }
    $toArchive = Test-ArchiveHomeStatus -Status $NewStatus
    $leaving = (-not $toArchive) -and (-not [string]::IsNullOrEmpty($OldStatus)) -and (Test-ArchiveHomeStatus -Status $OldStatus)
    if (-not $toArchive -and -not $leaving) { return $result }

    try {
        # An alternate-catalog run reads the real spec bodies but writes a sandbox journal: moving a real file
        # there would leave the real ledger naming a path that no longer exists.
        if (Get-SzaEnv 'SPEC_CATALOG_DIR') {
            $result.note = 'not moved: alternate catalog run'
            return $result
        }
        $specsAbs   = [System.IO.Path]::GetFullPath((Get-SzaPath 'specsDir')).TrimEnd('\', '/')
        $archiveAbs = [System.IO.Path]::GetFullPath((Get-SzaPath 'specArchiveDir')).TrimEnd('\', '/')
        if ($specsAbs -ieq $archiveAbs) { return $result }

        $fromDir = if ($toArchive) { $specsAbs } else { $archiveAbs }
        $toDir   = if ($toArchive) { $archiveAbs } else { $specsAbs }
        $fromKey = if ($toArchive) { 'specsDir' } else { 'specArchiveDir' }
        $toKey   = if ($toArchive) { 'specArchiveDir' } else { 'specsDir' }
        $fromRel = ([string](Get-SzaPath -Key $fromKey -Relative) -replace '\\', '/').TrimEnd('/')
        $toRel   = ([string](Get-SzaPath -Key $toKey -Relative) -replace '\\', '/').TrimEnd('/')

        $fileAbs = [System.IO.Path]::GetFullPath((Resolve-SpecPath -PathRef ([string]$Record.file)))
        $fileDir = ([System.IO.Path]::GetDirectoryName($fileAbs)).TrimEnd('\', '/')
        $leaf = [System.IO.Path]::GetFileName($fileAbs)
        $specStem = $leaf -replace '\.md$', ''
        $newFile = "$toRel/$leaf"
        $dstFile = Join-Path $toDir $leaf

        $moveFoldersAndRewrite = {
            param(
                [string[]] $Folders,
                [bool] $MoveSpecFile,
                [string] $OldSpecPathForLinks,
                [string] $NewSpecPathForLinks
            )
            $folderList = @($Folders)
            if ($folderList.Count -gt 0) {
                $dstFolders = [string[]]@($folderList | ForEach-Object { Join-Path $toDir ([System.IO.Path]::GetFileName($_)) })
                $dstExists = @(Test-SzaFileDoPaths -Path $dstFolders)
                for ($fi = 0; $fi -lt $folderList.Count; $fi++) {
                    if ($dstExists[$fi]) {
                        $fLeaf = [System.IO.Path]::GetFileName($folderList[$fi])
                        return [pscustomobject]@{ ok = $false; note = "not moved: $toRel/$fLeaf/ already exists"; pairs = @(); selfCount = 0; relCount = 0 }
                    }
                }
            }
            if (-not (Test-SzaFileDoPath -Path $toDir -PathType Container)) {
                New-SzaFileDoDirectory -Path $toDir -Permanent
            }
            $movedPairs = [System.Collections.Generic.List[hashtable]]::new()
            # Folders first: they are the part a running process can hold (a shell standing in one), and a refusal
            # there must leave the pair untouched. The file goes second; if it fails the folders go back.
            foreach ($sf in @($Folders)) {
                $fLeaf = [System.IO.Path]::GetFileName($sf)
                $df = Join-Path $toDir $fLeaf
                Move-PathWithRetry -Source $sf -Destination $df -Directory
                $movedPairs.Add(@{ Src = $sf; Dst = $df; Leaf = $fLeaf })
            }
            if ($MoveSpecFile) {
                try {
                    Move-PathWithRetry -Source $fileAbs -Destination $dstFile
                }
                catch {
                    for ($ri = $movedPairs.Count - 1; $ri -ge 0; $ri--) {
                        try { Move-PathWithRetry -Source $movedPairs[$ri].Dst -Destination $movedPairs[$ri].Src -Directory } catch { }
                    }
                    throw
                }
            }

            $oldRel = if ($OldSpecPathForLinks.StartsWith($script:RepoRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
                ($OldSpecPathForLinks.Substring($script:RepoRoot.Length).TrimStart('\', '/')) -replace '\\', '/'
            } else { ([string]$Record.file) -replace '\\', '/' }
            $allMovedFiles = [System.Collections.Generic.List[string]]::new()
            if ($MoveSpecFile) { $allMovedFiles.Add($dstFile) }
            $primaryFolderPair = $null
            foreach ($mp in $movedPairs) {
                if ($mp.Leaf -ceq $specStem) { $primaryFolderPair = $mp }
                foreach ($mf in @(Get-SzaFileDoChildFiles -Path $mp.Dst -Filter '*.md' -Recurse)) {
                    $allMovedFiles.Add($mf.FullName)
                }
            }

            $selfCount = 0
            $selfErr = ''
            if ($allMovedFiles.Count -gt 0) {
                try {
                    $selfCount += Update-SpecSelfCitations -OldFileRel $oldRel -NewFileRel $newFile -Files @($allMovedFiles)
                    foreach ($mp in $movedPairs) {
                        if ($mp.Leaf -cne $specStem) {
                            $selfCount += Update-SpecSelfCitations -OldFileRel "$fromRel/$($mp.Leaf).md" -NewFileRel "$toRel/$($mp.Leaf).md" -Files @($allMovedFiles)
                        }
                    }
                }
                catch { $selfErr = $_.Exception.Message }
            }

            $relCount = 0
            $relErr = ''
            if ($allMovedFiles.Count -gt 0) {
                try {
                    if ($MoveSpecFile -or $null -ne $primaryFolderPair) {
                        $primTargets = [System.Collections.Generic.List[string]]::new()
                        if ($MoveSpecFile) { $primTargets.Add($dstFile) }
                        if ($null -ne $primaryFolderPair) {
                            foreach ($mf in @(Get-SzaFileDoChildFiles -Path $primaryFolderPair.Dst -Filter '*.md' -Recurse)) {
                                $primTargets.Add($mf.FullName)
                            }
                        }
                        if ($primTargets.Count -gt 0) {
                            $relCount += Update-SpecRelativeLinks `
                                -OldSpecFile $OldSpecPathForLinks `
                                -NewSpecFile $NewSpecPathForLinks `
                                -OldSpecFolder $(if ($null -ne $primaryFolderPair) { $primaryFolderPair.Src } else { '' }) `
                                -NewSpecFolder $(if ($null -ne $primaryFolderPair) { $primaryFolderPair.Dst } else { '' }) `
                                -Files @($primTargets)
                        }
                    }
                    foreach ($mp in $movedPairs) {
                        if ($null -ne $primaryFolderPair -and $mp.Leaf -ceq $primaryFolderPair.Leaf) { continue }
                        $extraMds = @(Get-SzaFileDoChildFiles -Path $mp.Dst -Filter '*.md' -Recurse | ForEach-Object { $_.FullName })
                        if ($extraMds.Count -gt 0) {
                            $relCount += Update-SpecRelativeLinks `
                                -OldSpecFile $OldSpecPathForLinks `
                                -NewSpecFile $NewSpecPathForLinks `
                                -OldSpecFolder $mp.Src `
                                -NewSpecFolder $mp.Dst `
                                -Files $extraMds
                        }
                    }
                }
                catch { $relErr = $_.Exception.Message }
            }

            return [pscustomobject]@{
                ok = $true; note = ''; pairs = @($movedPairs)
                selfCount = $selfCount; selfErr = $selfErr
                relCount = $relCount; relErr = $relErr
            }
        }

        # Branch 1: row already names destination home -> sweep any stray matching folders still left in $fromDir.
        if ($fileDir -ieq $toDir) {
            $strayFolders = @(Find-SpecFolders -Record $Record -Directory $fromDir -ExcludeDir $toDir -FileAbs (Join-Path $fromDir $leaf))
            if ($strayFolders.Count -eq 0) { return $result }
            $outcome = & $moveFoldersAndRewrite -Folders $strayFolders -MoveSpecFile $false -OldSpecPathForLinks (Join-Path $fromDir $leaf) -NewSpecPathForLinks $fileAbs
            if (-not $outcome.ok) {
                $result.note = $outcome.note
                return $result
            }
            $result.foldersMoved = @($outcome.pairs).Count
            $folderNames = (@($outcome.pairs) | ForEach-Object { $_.Leaf + '/' }) -join ', '
            $result.note = "folder(s) moved to $toRel/: $folderNames"
            if ($outcome.selfErr) { $result.note += "; citations of its old path not rewritten: $($outcome.selfErr)" }
            elseif ($outcome.selfCount -gt 0) { $result.note += "; $($outcome.selfCount) citation(s) of its old path rewritten" }
            if ($outcome.relErr) { $result.note += "; relative links not rewritten: $($outcome.relErr)" }
            elseif ($outcome.relCount -gt 0) { $result.note += "; $($outcome.relCount) relative link(s) rewritten" }
            return $result
        }

        # Branch 2: file lives outside both top-level directories -> silent no-op.
        if ($fileDir -ine $fromDir) { return $result }

        # Branch 3: source file is missing at $fileAbs -> check if it already sits in $dstFile (relink) or fail.
        $movePairFlags = @(Test-SzaFileDoPaths -Path @($fileAbs, $dstFile) -PathType Leaf)
        if (-not $movePairFlags[0]) {
            if (-not $movePairFlags[1]) {
                $result.note = "not moved: $($Record.file) does not exist"
                return $result
            }
            if ($newFile -notmatch $script:FilePattern) {
                $result.note = "not moved: '$newFile' does not match the profile's grammar.specFilePattern"
                return $result
            }
            $strayFolders = @(Find-SpecFolders -Record $Record -Directory $fromDir -ExcludeDir $toDir -FileAbs $fileAbs)
            $outcome = & $moveFoldersAndRewrite -Folders $strayFolders -MoveSpecFile $false -OldSpecPathForLinks $fileAbs -NewSpecPathForLinks $dstFile
            if (-not $outcome.ok) {
                $result.note = $outcome.note
                return $result
            }
            $result.moved = $true
            $result.file = $newFile
            $result.foldersMoved = @($outcome.pairs).Count
            $result.note = "relinked to $newFile (already there)"
            if (@($outcome.pairs).Count -gt 0) {
                $result.note += " (moved folders: $((@($outcome.pairs) | ForEach-Object { $_.Leaf + '/' }) -join ', '))"
            }
            if ($outcome.selfErr) { $result.note += "; citations of its old path not rewritten: $($outcome.selfErr)" }
            elseif ($outcome.selfCount -gt 0) { $result.note += "; $($outcome.selfCount) citation(s) of its old path rewritten" }
            if ($outcome.relErr) { $result.note += "; relative links not rewritten: $($outcome.relErr)" }
            elseif ($outcome.relCount -gt 0) { $result.note += "; $($outcome.relCount) relative link(s) rewritten" }
            return $result
        }

        # Branch 4: normal move of spec file and all matching folders from $fromDir to $toDir.
        if ($newFile -notmatch $script:FilePattern) {
            $result.note = "not moved: '$newFile' does not match the profile's grammar.specFilePattern"
            return $result
        }
        if (Test-SzaFileDoPath -Path $dstFile) {
            $result.note = "not moved: $newFile already exists"
            return $result
        }

        $srcFolders = @(Find-SpecFolders -Record $Record -Directory $fromDir -ExcludeDir $toDir -FileAbs $fileAbs)
        $outcome = & $moveFoldersAndRewrite -Folders $srcFolders -MoveSpecFile $true -OldSpecPathForLinks $fileAbs -NewSpecPathForLinks $dstFile
        if (-not $outcome.ok) {
            $result.note = $outcome.note
            return $result
        }

        $movedPairs = @($outcome.pairs)
        $result.moved = $true
        $result.file = $newFile
        $result.foldersMoved = $movedPairs.Count
        $folderNote = if ($movedPairs.Count -eq 1 -and $movedPairs[0].Leaf -ceq $specStem) { ' (with its folder)' }
                      elseif ($movedPairs.Count -gt 0) { " (with $($movedPairs.Count) folder(s))" }
                      else { '' }
        $result.note = "moved to $newFile$folderNote"
        if ($outcome.selfErr) { $result.note += "; citations of its old path not rewritten: $($outcome.selfErr)" }
        elseif ($outcome.selfCount -gt 0) { $result.note += "; $($outcome.selfCount) citation(s) of its old path rewritten" }
        if ($outcome.relErr) { $result.note += "; relative links not rewritten: $($outcome.relErr)" }
        elseif ($outcome.relCount -gt 0) { $result.note += "; $($outcome.relCount) relative link(s) rewritten" }
    }
    catch {
        $result.moved = $false
        $result.file = [string]$Record.file
        $result.foldersMoved = 0
        $result.note = "not moved: $($_.Exception.Message)"
    }
    return $result
}

function Invoke-SpecCheckers {
    # Run a list of checker scripts, all of them, and refuse the transition once with every refusal printed
    # (CANONR-0675). With -Refusals the caller collects them and throws itself.
    #
    # Extracted by S2581 so the Block*-only path and the closing path run checkers through
    # identical code. Duplicating the loop for the early return would have given the refusal
    # two spellings and two chances to drift - the same reason the checkers themselves are
    # invoked from one function rather than from each mutator (S1607).
    param(
        [Parameter(Mandatory)][string] $Id,
        [Parameter(Mandatory)][string] $NewStatus,
        [Parameter(Mandatory)] $Checkers,
        [hashtable] $CheckerArgs = @{},
        [System.Collections.Generic.List[string]] $Refusals
    )
    $found = [System.Collections.Generic.List[string]]::new()
    $checkerList = @($Checkers)
    for ($ci = 0; $ci -lt $checkerList.Count; $ci++) {
        $name = $checkerList[$ci]
        $checker = Join-Path $PSScriptRoot $name
        # A missing checker is tolerated, matching how the owner-inputs gate call behaves:
        # a partial checkout must not make the catalog unwritable.
        if (-not [IO.File]::Exists($checker)) { continue } # native-guard: own harness sibling script check
        # Splatted per checker: most declare -Id alone and [CmdletBinding()] throws on an
        # unknown named parameter, so the extras cannot be passed to all of them.
        $extra = if ($CheckerArgs.ContainsKey($name)) { $CheckerArgs[$name] } else { @{} }
        $output = Invoke-WithSpecCatalogReuse { & $checker -Id $Id @extra 2>&1 }
        # Exit 2 fails too: "could not look" is not "found nothing".
        if ($LASTEXITCODE -ne 0) {
            $checkerExit = $LASTEXITCODE
            Write-Host ""
            Write-Host ("Status gate blocked {0} -> {1} ({2}):" -f $Id, $NewStatus, $name) -ForegroundColor Yellow
            $output | ForEach-Object { Write-Host $_ }
            Write-Host ""
            # The refusal is journalled with the text the checker printed, not merely its code: a
            # mutator's refusal scrolls out of an agent's reach within a turn, and the reason is
            # the half that decides what to do about it. Best-effort by construction - the writer
            # swallows its own IO, so a journal problem cannot displace the refusal below.
            Write-SzaToolFailureRecord `
                -Tool 'spec_catalog' `
                -Command ("spec_catalog status gate -Id {0} -Status '{1}' :: {2}" -f $Id, $NewStatus, $name) `
                -ExitCode $checkerExit `
                -OutputTail (($output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine)
            $found.Add(("{0} reported exit {1}" -f $name, $checkerExit))
        }
        else {
            # A passing checker's advisory and repair lines still reach the caller.
            $output | Where-Object { [string]$_ -like 'advice:*' } | ForEach-Object { Write-Host $_ }
        }
    }
    if ($null -ne $Refusals) { $Refusals.AddRange($found) }
    elseif ($found.Count -gt 0) { Stop-SzaRefusedTransition -Id $Id -NewStatus $NewStatus -Refusals $found }
}

function Stop-SzaRefusedTransition {
    param([string] $Id, [string] $NewStatus, [System.Collections.Generic.List[string]] $Refusals)
    throw ("Cannot set '{0}' to '{1}': {2}. Fix what it names, then re-run." -f $Id, $NewStatus, ($Refusals -join '; '))
}

function Add-SzaQuizNoteQuestions {
    # CANONR-0675: the writer holds both the note and the open question block, so it appends the note's missing
    # '- Q:' lines itself. A block with a malformed line is left alone for check-block-note.ps1 to refuse.
    param([Parameter(Mandatory)][string] $Id, [string] $StatusNote)
    $record = Find-Record -Id $Id
    if (-not $record) { return }
    $path = Resolve-SpecPath -PathRef ([string]$record.file)
    if (-not (Test-SzaFileDoPath -Path $path -PathType Leaf)) { return }
    $exact = Get-SzaFileDoTextExact -Path $path
    $bom = [bool]$exact.HasBom
    $raw = [string]$exact.Text
    $newline = if ($raw.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = [System.Collections.Generic.List[string]]::new([string[]]($raw -split '\r?\n'))
    $current = Get-QuizNewestOpenBlock @(Get-QuizQuestionBlocks -Lines $lines.ToArray())
    if ($null -eq $current -or $current.malformedQuestions.Count -gt 0) { return }
    $flat = @($current.questions | ForEach-Object { ConvertTo-QuizFlatText $_ })
    $missing = @(Get-QuizNoteQuestions $StatusNote | Where-Object { $flat -cnotcontains $_ })
    if ($missing.Count -eq 0) { return }

    $heading = '^### Questions \({0}, {1}\)' -f $current.version, $current.date
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match $heading -and $lines[$i] -notmatch ' - answered ') { $start = $i }
    }
    if ($start -lt 0) { return }
    $end = $start + 1
    while ($end -lt $lines.Count -and $lines[$end] -notmatch '^#{1,3}(\s|$)') { $end++ }
    while ($end - 1 -gt $start -and [string]::IsNullOrWhiteSpace($lines[$end - 1])) { $end-- }
    foreach ($question in $missing) {
        $lines.Insert($end, "- Q: $question")
        $end++
        Write-Host "added: - Q: $question"
    }
    Set-SzaFileDoText -Path $path -Content ($lines -join $newline) -Replace -Bom:([bool]$bom)
}

function Invoke-ProbeRemovalBatch {
    # S0056 - the remover half of the BlockNeedUserTest exit for ONE OR MANY tickets under ONE code
    # lock. Originally (S4270) this was Invoke-ProbeRemovalOnExit, one ticket per call: it scanned the
    # whole tree for the ticket, entered the code lock for the files that carried its probes, ran the
    # remover and released. A release archives dozens of tickets in one call, so the lock was entered
    # and released once per ticket and the tree was read once per ticket - measured on a release that
    # archived 63 tickets (46 of them in BlockNeedUserTest): 27 minutes, about 35 s per ticket.
    #
    # What changed, and what did not:
    #   * one scan of the tree for every id (Find-TicketProbesInSource), not one scan per id;
    #   * one lock over the UNION of the files that carry any of the probes, taken once before the
    #     first remover and released once after the last - the same resolver a source edit uses, the
    #     same top-up and the same give-back as before, none of it re-derived;
    #   * the remover itself is still run once per ticket: probes.removeCommand carries a {Id}
    #     placeholder, and a batch form of it would be a change to the project profile's contract, not
    #     to this function. What the batch removes is the lock round trip and the tree scans around it;
    #   * with -SkipVerify absent, the absence of every cleared ticket's probes is judged by ONE more
    #     scan after the release (the checker only reads - S2419), and a ticket that still carries
    #     probes goes through check-probe-absent.ps1 itself, so its refusal prints exactly what the
    #     per-ticket gate has always printed.
    #
    # Lock decision (S2934 asked for this, and it is answered here, not dropped): option (a). The
    # S2934 objection to deleting from a catalog mutator was that it writes source outside any code
    # lock. So the lock is taken, from the same resolver a source edit uses (enter-code-lock.ps1
    # -Files), and released in finally as soon as the removers have finished - not after the checker,
    # which only reads (S2419). Not waited on: a held lock (exit 4) withdraws this request from the
    # queue and refuses every ticket that had probes to clear, printing the queue state and the
    # command. A mutator that waited would park its session at the head of the queue for the length of
    # another session's edit, and the queue would not grant the place from the outside (S2098, S2200).
    #
    # Ordering inside the caller: this runs before the journal write. Nothing here touches the journal.
    #
    # Contract, as the caller sees it: returns a hashtable keyed by id. A value of $null means the
    # ticket is clear - its probes are gone, or there were none to remove. A string is the refusal for
    # that ticket and the status must not move: a configuration error, a held lock, a remover that
    # exited non-zero, or (unless -SkipVerify) probes the remover left. One ticket's refusal never
    # stops the tickets beside it, which is the batch contract archive.ps1 and bulk-update.ps1 already
    # keep. Throws only for an id that is not a ticket id, which is a caller bug.
    param(
        [Parameter(Mandatory)][string[]] $Id,
        # The status the tickets are leaving for. Used only to word the checker's refusal.
        [string] $NewStatus = 'Archived',
        # The caller runs check-probe-absent.ps1 itself afterwards (the single-ticket gate path), so
        # judging absence here too would scan the tree twice for nothing.
        [switch] $SkipVerify
    )
    $ids = @($Id | Select-Object -Unique)
    foreach ($oneId in $ids) {
        if (-not (Test-SzaTicketId $oneId)) { throw "Invoke-ProbeRemovalBatch: invalid id '$oneId'." }
    }
    $results = @{}
    foreach ($oneId in $ids) { $results[$oneId] = $null }
    if ($ids.Count -eq 0) { return $results }

    # Configuration first, before anything is scanned or locked: a key set with no command to run
    # must never pass silently, which is what a missing remover would do if it were checked last.
    $removeCommand = [string](Get-SzaProfileValue 'probes.removeCommand')
    if ([string]::IsNullOrWhiteSpace($removeCommand)) {
        foreach ($oneId in $ids) {
            $results[$oneId] = ("Cannot leave BlockNeedUserTest for '{0}': probes.removeOnExit is true but probes.removeCommand is empty. Set probes.removeCommand in the project profile, or set probes.removeOnExit to false." -f $oneId)
        }
        return $results
    }

    . (Get-SzaHarnessScript 'spec_catalog/lib/blockneedusertest-probes.ps1')
    $repoRoot = Get-SzaProjectRoot
    $sourceRoots = @(Get-ProbeSourceRoot -RepoRoot $repoRoot)
    if ($sourceRoots.Count -eq 0) {
        foreach ($oneId in $ids) {
            $results[$oneId] = ("Cannot leave BlockNeedUserTest for '{0}': no source root to scan under {1}." -f $oneId, $repoRoot)
        }
        return $results
    }

    $hitsById = Find-TicketProbesInSource -Id $ids -SourceRoots $sourceRoots
    $withProbes = @($ids | Where-Object { @($hitsById[$_]).Count -gt 0 })
    if ($withProbes.Count -eq 0) { return $results }

    # The files that carry the probes - the set a source edit would name, so the domain resolver
    # sees the same paths the lock is judged on. The union across the batch: one lock covers them all.
    $files = @($withProbes | ForEach-Object { @($hitsById[$_]) } | ForEach-Object {
        ($_.File.Substring($repoRoot.Length).TrimStart('\', '/')) -replace '\\', '/'
    } | Select-Object -Unique)

    . (Get-SzaHarnessScript 'locks/agent-lock.ps1')
    $domains = @(Resolve-CodeDomainsForPaths -Path $files)
    # Recorded before the acquire, because the release below must give back only what this call
    # took. A domain this session already held is not ours to release.
    $acquired = @()
    if ($domains.Count -gt 0) {
        $topUp = Resolve-AgentLockTopUp -Domains $domains
        $acquired = @($topUp.Missing)
    }

    # What the lock's reason names: the ticket alone when there is one (the text the per-ticket path
    # always wrote), otherwise the count and the first few ids, so a queue reader sees one batch.
    $reasonLabel = if ($withProbes.Count -eq 1) { $withProbes[0] }
    else {
        $shown = @($withProbes | Select-Object -First 3) -join ','
        $more = if ($withProbes.Count -gt 3) { ' +{0}' -f ($withProbes.Count - 3) } else { '' }
        '{0} tickets ({1}{2})' -f $withProbes.Count, $shown, $more
    }

    $enterOut = @()
    $enterExit = 0
    if ($domains.Count -gt 0) {
        $enterOut = & (Get-SzaHarnessScript 'locks/enter-code-lock.ps1') -Reason ("{0} probe removal on BlockNeedUserTest exit" -f $reasonLabel) -Files $files 2>&1
        $enterExit = $LASTEXITCODE
    }
    $enterText = (@($enterOut) | ForEach-Object { [string]$_ }) -join [Environment]::NewLine

    if ($enterExit -eq 4) {
        # Withdraw the queue place this call just took (S2098). Leaving it would park this session
        # at the head of the Code queue with nothing to do under it.
        & (Get-SzaHarnessScript 'locks/withdraw-lock-ticket.ps1') -Name 'Code' | Out-Null
        foreach ($oneId in $withProbes) {
            $results[$oneId] = ("Cannot clear the probes of '{0}' now: a code lock for {1} is held by another session, and this request was queued and then withdrawn. Queue state:{2}{3}{2}When the lock is free, re-run this transition after running: {4}" -f $oneId, ($domains -join ', '), [Environment]::NewLine, $enterText, $removeCommand.Replace('{Id}', $oneId))
        }
        return $results
    }
    if ($enterExit -ne 0) {
        # A top-up can take some domains before it fails; give those back before refusing.
        foreach ($domain in $acquired) {
            & (Get-SzaHarnessScript 'locks/exit-code-lock.ps1') -Name $domain | Out-Null
        }
        foreach ($oneId in $withProbes) {
            $results[$oneId] = ("Cannot clear the probes of '{0}': enter-code-lock.ps1 exited {1}.{2}{3}" -f $oneId, $enterExit, [Environment]::NewLine, $enterText)
        }
        return $results
    }

    $cleared = [System.Collections.Generic.List[string]]::new()
    try {
        Push-Location -LiteralPath $repoRoot
        try {
            foreach ($oneId in $withProbes) {
                # Reset in the global scope, where a native command writes it: a plain assignment
                # inside this function would create a local copy the remover never updates, and a
                # stale non-zero from the ticket before would be read as this one's verdict.
                $global:LASTEXITCODE = 0
                try {
                    $removeOut = Invoke-Expression ($removeCommand.Replace('{Id}', $oneId)) 2>&1
                    $removeExit = $LASTEXITCODE
                }
                catch {
                    $removeOut = @($_.Exception.Message)
                    $removeExit = 1
                }
                $removeText = (@($removeOut) | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
                if ($removeExit -ne 0) {
                    $results[$oneId] = ("Cannot leave BlockNeedUserTest for '{0}': the probe remover exited {1}; the transition is refused and the status is unchanged.{2}{3}" -f $oneId, $removeExit, [Environment]::NewLine, $removeText)
                    continue
                }
                Write-Host ("Probe remover for {0} exited 0:" -f $oneId) -ForegroundColor DarkGray
                $removeOut | ForEach-Object { Write-Host $_ }
                $cleared.Add($oneId)
            }
        }
        finally { Pop-Location }
    }
    finally {
        foreach ($domain in $acquired) {
            & (Get-SzaHarnessScript 'locks/exit-code-lock.ps1') -Name $domain | Out-Null
        }
    }

    if ($SkipVerify -or $cleared.Count -eq 0) { return $results }

    # The lock is released; what is left is reading. One scan judges every ticket whose remover
    # succeeded, and only a ticket that still carries a probe is handed to the per-ticket checker,
    # whose refusal text is the one an operator already knows. A ticket the scan finds clean would
    # get PASS from that checker, by the same definition (Test-TicketProbeInSource's body is shared).
    $after = Find-TicketProbesInSource -Id @($cleared) -SourceRoots $sourceRoots
    foreach ($oneId in $cleared) {
        if (@($after[$oneId]).Count -eq 0) { continue }
        try { Invoke-SpecCheckers -Id $oneId -NewStatus $NewStatus -Checkers @('check-probe-absent.ps1') }
        catch { $results[$oneId] = $_.Exception.Message }
    }
    return $results
}

function Invoke-ProbeRemovalOnExit {
    # S4270 - the remover half of the BlockNeedUserTest exit for ONE ticket, run only when
    # probes.removeOnExit is true. Since S0056 a thin wrapper over Invoke-ProbeRemovalBatch with one
    # id, so a single transition and a release archiving sixty tickets run the same lock, scan and
    # remover code - there is no second copy to drift. Read that function for the lock decision.
    #
    # -SkipVerify: the caller of this function (Assert-ClosingGates) runs check-probe-absent.ps1
    # right after, so the batch's own absence check would only repeat it.
    #
    # Exit contract, as the caller sees it: returns when the probes are gone or there were none to
    # remove; throws (the transition is refused) on a configuration error, a held lock, or a remover
    # that exits non-zero. The remover's own output is part of the message.
    param(
        [Parameter(Mandatory)][string] $Id
    )
    if (-not (Test-SzaTicketId $Id)) { throw "Invoke-ProbeRemovalOnExit: invalid id '$Id'." }
    $results = Invoke-ProbeRemovalBatch -Id @($Id) -SkipVerify
    $refusal = $results[$Id]
    if ($null -ne $refusal) { throw ([string]$refusal) }
}

function Assert-ClosingGates {
    # Run every gate that guards a transition INTO a gated status, from the one place
    # all three status-change paths reach (update.ps1, close.ps1, bulk-update.ps1).
    #
    # The name says "Closing" for the statuses it originally guarded; since S2324 the set
    # also holds BlockNeedUserTest, which closes nothing, and since S2934 the function also
    # judges one transition OUT of a status rather than into one. Kept rather than renamed
    # because the name appears in three call sites and in the gate output operators already read.
    #
    # Why here and not in update.ps1: the canonical closure path is /spec-check, which
    # runs close-and-log.ps1 -> close.ps1, and close.ps1 invoked no gate at all. A gate
    # wired only into update.ps1 guards the path used less often - which is the state
    # the S1606 durable-evidence gate was in until S1607 moved the call here.
    #
    # Archived is deliberately absent from the gated list: it closes a ticket that
    # already passed these gates, and blocking cleanup would make tidying the catalog
    # harder than leaving it untidy. The one thing it owes is a one-line reason (TASK-FLOW 0.52),
    # asked first so a refusal comes before the probe removal below touches a file.
    param(
        [Parameter(Mandatory)][string] $Id,
        [string] $OldStatus,
        [Parameter(Mandatory)][string] $NewStatus,
        # S2581 - the note being WRITTEN, and whether the caller supplied one at all. The gate
        # cannot read this off the record: at this point the journal still carries the previous
        # note, and on a Block* -> Block* transition that note describes a different blocker.
        # Only the mutator knows the incoming value, and only it can tell '' (clear) from
        # omitted (preserve), which are different intents in update.ps1.
        [string] $StatusNote,
        [bool] $NoteSupplied,
        # S0056 - the caller already cleared this ticket's probes AND judged their absence through
        # Invoke-ProbeRemovalBatch, for a whole bulk transition at once. The per-ticket removal and
        # check-probe-absent.ps1 below are then skipped; every other gate still runs. Meaningful
        # only on the way out of BlockNeedUserTest, and only with probes.removeOnExit true.
        [switch] $ProbesCleared,
        # CANONR-0236 - the caller runs Invoke-ProbeExitStep itself, after gates of its own.
        [switch] $DeferProbeExit
    )
    # S2324 - BlockNeedUserTest joins the gated set. It is NOT a closed status, and the
    # difference decides which checkers run: the two contracts below ask what a FINISHED
    # ticket left behind, which is not a question about one still waiting to be observed.
    # It brings exactly one checker of its own, and the transition is gated because that is
    # the moment the probe invariant becomes violable - measured 2026-09-02, 20 tickets sat
    # in this status with no probe, and the set had turned over in a day rather than sitting
    # still, so a sweep alone would refill.
    if ($NewStatus -eq 'Archived') {
        Assert-ArchiveReason -Id $Id -OldStatus "$OldStatus" -Reason $StatusNote -Supplied $NoteSupplied
    }

    $gatedStatuses = @('Implemented', 'Verified', 'BlockNeedUserTest')

    # S2581 - the other three Block* statuses enter this function now, but they are NOT added to
    # $gatedStatuses: they bring the note checker and nothing else. Widening that list instead
    # would have pulled check-headings-unique.ps1 into them, and BlockQuestions is /spec-tech's
    # standard escape hatch when a placement decision is missing and asking is forbidden. Refusing
    # THAT transition leaves a stuck pipeline with nowhere to park its ticket, which is a worse
    # failure than the duplicate heading it would be refusing over.
    # S2934 - the OTHER direction, and it has to be asked before the early return below, because
    # that return is the hole: this function judges $NewStatus only, so BlockNeedUserTest ->
    # In Progress - a status in neither list - left through it with no checker reached at all.
    # Rule 2 states the probe invariant as an equivalence ("if and only if") and exactly half of it
    # was guarded. What the unguarded half costs: the leftover probe is visible to every session and
    # owned by none - a scoped closure prints it as outside its changed set and passes, the
    # project-wide run fails for whoever happens to run it - so it was cleaned three times in five
    # weeks (S2639, S2656, S2929) and refilled each time, because the symptom was what got fixed.
    #
    # S4270 - the S2934 rule "a refusal, not a deletion" is withdrawn by owner ruling 2026-10-15. The
    # refusal alone left 84 of 248 consumer runs red in one week (34%, against 22% the week before),
    # and in 35 of them ticket-log-audit was the first gate to fail: the closing ticket's own probes
    # were left for a human to clear by hand, and nothing else could clear them. With
    # probes.removeOnExit true the remover runs here first, under the code lock of the files that
    # carry those probes (Invoke-ProbeRemovalOnExit); check-probe-absent.ps1 then judges what the
    # remover left, so a probe the remover could not own still refuses the transition. With the key
    # false the path is exactly the S2934 one: refuse, and print the command.
    #
    # The remover runs before the journal write. A refused removal or a refused check therefore
    # leaves the status where it was. The probes it deleted are backed up by the remover itself.
    #
    # archive.ps1 does not come through here - it writes Archived inside its own catalog critical
    # section, so it runs the same two steps itself, before that section is entered (see archive.ps1).
    # A hand-written update.ps1 -Status Archived does come through here, like any other exit.
    #
    # S0056 - bulk-update.ps1 clears the probes of every leaving ticket in ONE batch (one lock, one
    # scan) before it calls this function per ticket, and says so with -ProbesCleared. Without it the
    # sixty-ticket release archive took a lock round trip and a full tree scan per ticket.
    #
    # CANONR-0236 - the exit step now runs LAST, after every refusing checker below has passed.
    # It used to run first, so a later refusal (check-evidence-durable.ps1, measured 2026-11-25 on
    # fms-a:S4819) rejected the transition with the probes already deleted: the ticket stayed in
    # BlockNeedUserTest with no probe. The checkers are read-only, so judging them first loses
    # nothing. A mutator with gates of its own after this function (update.ps1: Owner inputs,
    # Assert-Record) passes -DeferProbeExit and calls Invoke-ProbeExitStep itself once they passed.
    $checksArgs = @{ Id = $Id; OldStatus = $OldStatus; NewStatus = $NewStatus; StatusNote = $StatusNote; NoteSupplied = $NoteSupplied }
    Assert-TransitionChecks @checksArgs
    if (-not $ProbesCleared -and -not $DeferProbeExit) {
        Invoke-ProbeExitStep -Id $Id -OldStatus $OldStatus -NewStatus $NewStatus
    }
}

function Invoke-ProbeExitStep {
    # CANONR-0236 - the BlockNeedUserTest exit step (S2934, S4270): the remover when
    # probes.removeOnExit is true, then check-probe-absent.ps1 on what it left. A no-op for any
    # other transition. Called only after every read-only gate of the transition has passed.
    param(
        [Parameter(Mandatory)][string] $Id,
        [string] $OldStatus,
        [Parameter(Mandatory)][string] $NewStatus
    )
    if ($OldStatus -ne 'BlockNeedUserTest' -or $NewStatus -eq 'BlockNeedUserTest') { return }
    if ([bool](Get-SzaProfileValue 'probes.removeOnExit')) {
        Invoke-ProbeRemovalOnExit -Id $Id
    }
    Invoke-SpecCheckers -Id $Id -NewStatus $NewStatus -Checkers @('check-probe-absent.ps1')
}

function Assert-TransitionChecks {
    # CANONR-0236 - every read-only refusing check of Assert-ClosingGates, without the probe exit step.
    param(
        [Parameter(Mandatory)][string] $Id,
        [string] $OldStatus,
        [Parameter(Mandatory)][string] $NewStatus,
        [string] $StatusNote,
        [bool] $NoteSupplied
    )
    $isBlockEntry = $NewStatus -like 'Block*'
    $refusals = [System.Collections.Generic.List[string]]::new()
    if ($NewStatus -eq 'BlockQuestions' -and $NoteSupplied) { Add-SzaQuizNoteQuestions -Id $Id -StatusNote $StatusNote }
    if ($OldStatus -eq 'BlockQuestions' -and -not $isBlockEntry -and $NewStatus -ne 'Archived') {
        $record = Find-Record -Id $Id
        $note = $record.PSObject.Properties['statusNote']
        $noteText = if ($note) { [string]$note.Value } else { '' }
        $path = Resolve-SpecPath -PathRef $record.file
        $lines = if (Test-SzaFileDoPath -Path $path -PathType Leaf) { [string[]]@(Get-SzaFileDoTextLines -Path $path) }
        $items = @(Get-OpenQuizItems -Note $noteText -Updated $record.updated -Lines $lines)
        if ($items.Count -gt 0) {
            $hasOpenQ = @($items | Where-Object { $_ -like 'Q: *' }).Count -gt 0
            $hasOpenApprove = @($items | Where-Object { $_ -like 'APPROVE: *' }).Count -gt 0
            $hint = ''
            if ($hasOpenQ) {
                $hint += "`nTo clear each open Q:, put it verbatim as its own '- Q: <question>' line (with nothing after it, no numbering or trailing remarks) inside a current '### Questions (v1, <yyyy-MM-dd>) - answered <yyyy-MM-dd>' block."
            }
            if ($hasOpenApprove) {
                $hint += "`nTo clear an APPROVE: proposal: mark '- **APPROVE:** <summary> - approved <yyyy-MM-dd>' in Owner inputs to promote to Approved, edit inline while staying in BlockQuestions for requested changes, or move to Archived with 'not needed: <why>'."
            }
            $openText = "Cannot move '{0}' from BlockQuestions to {1}. Open owner items:`n- {2}{3}" -f $Id, $NewStatus, ($items -join "`n- "), $hint
            if ($gatedStatuses -notcontains $NewStatus) { throw $openText }
            Write-Host $openText -ForegroundColor Yellow
            $refusals.Add('open owner items (listed above)')
        }
        if ($NewStatus -eq 'Draft' -and @(Get-QuizNoteApprovals $noteText).Count -gt 0) {
            throw ("Cannot move '{0}' from BlockQuestions (APPROVE:) to Draft. Approved specifications promote to Approved; requested changes are edited inline while staying in BlockQuestions, and rejected specifications move to Archived with a valid archive reason." -f $Id)
        }
    }
    if ($gatedStatuses -notcontains $NewStatus -and -not $isBlockEntry) { return }

    # S2656 - a re-affirmation (the same status written again, typically to replace a -StatusNote)
    # used to leave through the line above with every checker unreached. That is right for most of
    # them and wrong for exactly one, and the split is by what each checker's subject IS:
    #
    #   * check-evidence-durable / check-open-items-carried / check-audit-recorded /
    #     check-headings-unique / check-block-note ask what the ticket ACHIEVED, or what its own
    #     spec file says. That was answered at the entry transition and does not decay on its own,
    #     so re-judging it turns a housekeeping rewrite into a refusal.
    #   * check-probe-present asks what is TRUE OF THE TICKET NOW, and its subject is not the spec
    #     but the source tree, which changes under a standing ticket by other hands - a release
    #     sweep, remove-ticket-probes.ps1 (closed off in S2639), a probe deleted alongside the code
    #     it sat in. It is the only checker in this function whose answer goes stale with no status
    #     transition at all, which is why it is the only one a re-affirmation re-runs.
    #
    # This does not make the invariant continuously enforced and is not meant to: a ticket nobody
    # re-affirms still drifts, and the project-wide assert-fast-gates run stays the sweep that
    # catches that. It closes the last path that wrote the status while skipping the gate.
    # Measured 2026-09-06 on the consumer repo: 134 tickets in BlockNeedUserTest, 127 carrying a
    # probe and 29 excused in the baseline, none missing - so this refuses no ticket alive today.
    if ($OldStatus -eq $NewStatus) {
        if ($NewStatus -eq 'BlockNeedUserTest') {
            Invoke-SpecCheckers -Id $Id -NewStatus $NewStatus -Checkers @('check-probe-present.ps1')
        }
        # S0039 - one exception to the re-affirmation split: check-block-note's subject on a
        # BlockQuestions entry is the INCOMING note (the question the quiz will ask), not what
        # the ticket achieved, and rewriting the note of a standing BlockQuestions ticket - the
        # quiz's own "narrow the note" move - writes a new one. A re-affirmation that omits
        # -StatusNote preserves the standing note and stays housekeeping, and a standing row
        # without the Q: token is grandfathered by the same rule that grandfathered the rows
        # at rollout: the gate judges notes being written, never the one on the record.
        if ($NewStatus -eq 'BlockQuestions' -and $NoteSupplied) {
            $reaffirmArgs = @{}
            $reaffirmArgs['check-block-note.ps1'] = @{
                NewStatus    = $NewStatus
                StatusNote   = $StatusNote
                NoteSupplied = $NoteSupplied
            }
            Invoke-SpecCheckers -Id $Id -NewStatus $NewStatus -Checkers @('check-block-note.ps1') -CheckerArgs $reaffirmArgs
        }
        return
    }

    $checkers = New-Object System.Collections.Generic.List[string]
    # Extra arguments per checker, splatted at the call. A hashtable rather than widening the
    # shared invocation: every other checker declares -Id alone, and [CmdletBinding()] throws on
    # an unknown named parameter, so passing -StatusNote to all of them would break the five that
    # do not want it.
    $checkerArgs = @{}

    if ($isBlockEntry) {
        # S2581 - every entry INTO a Block* status must state what it is waiting for. CLAUDE.md
        # section 4 has listed this first among the gated transitions since it was written, and
        # nothing implemented it; measured 2026-09-05, the rule held by hand on 150 of 151 records,
        # and the one exception cost S1126 two weeks of being silently unselectable.
        $checkers.Add('check-block-note.ps1')
        $checkerArgs['check-block-note.ps1'] = @{
            NewStatus    = $NewStatus
            StatusNote   = $StatusNote
            NoteSupplied = $NoteSupplied
        }
    }

    if ($isBlockEntry -and $NewStatus -ne 'BlockNeedUserTest') {
        # The three lightweight Block* entries are done: a reason, and for BlockByOtherTask a
        # readable blocker. Everything below asks what a ticket ACHIEVED, which is not a question
        # about one being parked.
        Invoke-SpecCheckers -Id $Id -NewStatus $NewStatus -Checkers $checkers -CheckerArgs $checkerArgs
        return
    }

    # S2357 - added before the split because it is the one check here that does not ask what
    # the ticket achieved: it asks whether its files contradict themselves, which is equally
    # true of a finished ticket and of one parked for a human. A section written twice is
    # invisible to every other gate - the shared parser stops at the next '## ', so all of
    # them read the first copy - and it can invert their verdict rather than merely add
    # noise: measured 2026-09-02, S1884's split audit block made check-audit-recorded.ps1
    # answer PASS on a three-line stub carrying no '**Outcome:**' at all.
    # CANONR-1219: pre-read the spec once through FileDO and skip read-only checkers that
    # are mathematically guaranteed to pass with zero output/advice (same pattern as check-spec-size.ps1).
    . (Join-Path $PSScriptRoot '_spec-size.ps1')
    $sized = Find-Record -Id $Id
    $sizedPath = if ($sized) { Resolve-SpecPath -PathRef $sized.file }
    $sizedFi = if ($sizedPath) { [IO.FileInfo]::new($sizedPath) } else { $null }
    $sizedExists = ($null -ne $sizedFi -and $sizedFi.Exists)

    $SzaSpecCheckContext = $null
    if ($sizedExists) {
        try {
            $specText = Get-SzaFileDoText -Path $sizedPath -PreserveEol
            Set-SzaFileDoStoredText -Path $sizedPath -Text $specText -HasBom $false
            $specDirPath = Join-Path (Split-Path -Parent $sizedPath) ([IO.Path]::GetFileNameWithoutExtension($sizedPath))
            $SzaSpecCheckContext = @{
                Id            = [string]$Id
                Record        = $sized
                SpecPath      = $sizedPath
                Text          = [string]$specText
                HasBom        = $false
                Lines         = [string[]]@(ConvertTo-SzaFileDoLines $specText)
                SpecDir       = $specDirPath
                SpecDirExists = [IO.Directory]::Exists($specDirPath)
            }
        } catch { $SzaSpecCheckContext = $null }
    }

    $needHeadingsChecker = $true
    if ($null -ne $SzaSpecCheckContext -and -not $SzaSpecCheckContext.SpecDirExists) {
        $hBlock = '(file start)'
        $hSeen = @{}
        $hFence = $false
        $hDup = $false
        foreach ($hLine in $SzaSpecCheckContext.Lines) {
            if ($hLine -match '^\s*(?:```|~~~)') { $hFence = -not $hFence; continue }
            if ($hFence) { continue }
            if ($hLine -match '^#\s+(.+?)\s*$') { $hBlock = $Matches[1].Trim(); $hSeen = @{}; continue }
            if ($hLine -match '^##\s+(.+?)\s*$') {
                $hKey = $hBlock + '||' + $Matches[1].Trim()
                if ($hSeen.ContainsKey($hKey)) { $hDup = $true; break }
                $hSeen[$hKey] = $true
            }
        }
        $needHeadingsChecker = $hDup
    }
    if ($needHeadingsChecker) { $checkers.Add('check-headings-unique.ps1') }

    # CANONR-0711, TASK-FLOW 0.82 section 57 item D - the release note, in a repository that adopted the gate.
    $releaseNoteGate = Get-SzaProfileValue 'releaseNote.gate'
    if ($releaseNoteGate -is [bool] -and $releaseNoteGate -and $NewStatus -in @('Implemented', 'Verified', 'BlockNeedUserTest')) {
        $checkers.Add('check-release-note.ps1')
    }

    # CANONR-0716, TASK-FLOW 0.82 section 57 item E - published documentation outside release preparation.
    if ($NewStatus -in @('Implemented', 'Verified', 'BlockNeedUserTest') -and
        @(@(Get-SzaProfileValue 'publishedDocs.paths') + @(Get-SzaProfileValue 'publishedDocs.scripts') | Where-Object { $_ }).Count) {
        $checkers.Add('check-published-docs.ps1')
    }

    # CANONR-0210, TASK-FLOW 0.53 - a spec file above 40 KB is handed on only with a link to its evidence log. Both
    # halves of the split need it: every later pass reads the file whole, whether it waits for a human or is finished.
    # The size is read here so that the checker, which loads this library again, is started only for a file it can
    # refuse; a spec that cannot be sized goes to it too, and it answers "could not look".
    if (-not $sizedExists -or $sizedFi.Length -gt (Get-SpecSizeLimit)) {
        $checkers.Add('check-spec-size.ps1')
    }

    if ($NewStatus -eq 'BlockNeedUserTest') {
        # S2324 - a ticket parked for a human to watch must carry the probe that lets the
        # human tell "the scenario ran the new code" from "it never got there", or name in
        # the baseline why no executable path exists to carry one.
        $checkers.Add('check-probe-present.ps1')

        # S2367 / TASK-FLOW 0.72 section 48 item A - BlockNeedUserTest must carry a qualifying
        # audit block as well as a probe.
        $checkers.Add('check-audit-recorded.ps1')
        $checkerArgs['check-audit-recorded.ps1'] = @{ NewStatus = $NewStatus }
    }
    else {
        # CANONR-0617 / TASK-FLOW 0.72 section 48 item C - block direct Draft -> Implemented/Verified
        # leaps on tickets graded 40 or above without a recorded plan or verification contract.
        # Runs before relocate-temp-evidence.ps1 so a refused Draft leap leaves files untouched.
        if ($OldStatus -eq 'Draft' -and $NewStatus -in @('Implemented', 'Verified')) {
            Invoke-SpecCheckers -Id $Id -NewStatus $NewStatus -Checkers @('check-plan-contract.ps1') -Refusals $refusals -CheckerArgs @{
                'check-plan-contract.ps1' = @{ NewStatus = $NewStatus }
            }
        }

        $tempRelPrefix = ((Get-SzaPath 'tempDir' -Relative).TrimEnd('/')) + '/'
        $specBaseRelPrefix = if ($sizedPath -and $sizedPath.StartsWith($script:RepoRoot, [StringComparison]::OrdinalIgnoreCase)) {
            ((($sizedPath.Substring($script:RepoRoot.Length).TrimStart('\', '/')) -replace '\\', '/') -replace '\.md$', '') + '/'
        } else { '' }

        # S3515 - before the evidence gate reads the spec, copy every cited scratch file it could
        # move by itself into the spec's attachments/ and rewrite the citation. What is left - an
        # oversized, missing or directory citation - is a human choice, and the gate still refuses it.
        # Advisory by construction: its exit code is not read, the gate below decides.
        $needRelocator = ($null -eq $SzaSpecCheckContext -or $SzaSpecCheckContext.SpecDirExists -or
            $SzaSpecCheckContext.Text.IndexOf($tempRelPrefix, [StringComparison]::OrdinalIgnoreCase) -ge 0)
        $relocator = Join-Path $PSScriptRoot 'relocate-temp-evidence.ps1'
        if ($needRelocator -and $refusals.Count -eq 0 -and [IO.File]::Exists($relocator)) { Invoke-WithSpecCatalogReuse { & $relocator -Id $Id 2>&1 | ForEach-Object { Write-Host $_ } } } # native-guard: own harness sibling script check

        # S1606 - a closed spec must not cite evidence under disposable temp/.
        $needEvidenceChecker = ($null -eq $SzaSpecCheckContext -or $SzaSpecCheckContext.SpecDirExists -or
            $SzaSpecCheckContext.Text.IndexOf($tempRelPrefix, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            ($specBaseRelPrefix -and $SzaSpecCheckContext.Text.IndexOf($specBaseRelPrefix, [StringComparison]::OrdinalIgnoreCase) -ge 0))
        if ($needEvidenceChecker) { $checkers.Add('check-evidence-durable.ps1') }

        # S1607 - a closed spec must not strand an open question nobody owns.
        $needOpenItemsChecker = ($null -eq $SzaSpecCheckContext -or
            @(Get-SpecSectionLines -Lines ([string[]]@($SzaSpecCheckContext.Lines)) -HeadingPattern (Get-ResearchSectionHeadingPattern)).Count -gt 0)
        if ($needOpenItemsChecker) { $checkers.Add('check-open-items-carried.ps1') }

        # S2298 / TASK-FLOW 0.48 / TASK-FLOW 0.72 section 48 items A & B - Implemented and Verified
        # both require a qualifying `## Last Audit` block (reaffirmations and Archived stay ungated).
        if ($NewStatus -in @('Implemented', 'Verified')) {
            $checkers.Add('check-audit-recorded.ps1')
            $checkerArgs['check-audit-recorded.ps1'] = @{ NewStatus = $NewStatus }
        }
    }

    Invoke-SpecCheckers -Id $Id -NewStatus $NewStatus -Checkers $checkers -CheckerArgs $checkerArgs -Refusals $refusals
    if ($refusals.Count -gt 0) { Stop-SzaRefusedTransition -Id $Id -NewStatus $NewStatus -Refusals $refusals }

    # S1665 - advisories run after the hard gates and are structurally unable to stop a close: their
    # output is shown, their exit code is not read. The list is separate rather than a flag on the loop
    # above so that "this one can refuse" stays a property of the list a checker is in, not of a branch
    # someone can invert later by accident.
    #
    # Why advisory and not a gate: a capability record is mandatory only for a ticket that shipped
    # something user-facing, and the closing path cannot tell that apart from a tooling or documentation
    # ticket without reading intent. Refusing on a guess would make those tickets unclosable, which is a
    # worse failure than the reminder being ignored.
    #
    # S2324 - closing statuses only. A capability record answers "what did this ticket ship",
    # which a ticket entering BlockNeedUserTest has not finished doing; printing the reminder
    # there would train the operator to scroll past it at the one moment it means nothing.
    $advisories = if ($NewStatus -eq 'BlockNeedUserTest') { @() } else { @('check-capability-recorded.ps1') }
    foreach ($name in $advisories) {
        if ($name -ceq 'check-capability-recorded.ps1' -and $null -ne $SzaSpecCheckContext -and
            $SzaSpecCheckContext.Text -notmatch '##\s*8\.') { continue }
        $checker = Join-Path $PSScriptRoot $name
        if (-not [IO.File]::Exists($checker)) { continue } # native-guard: own harness sibling script check
        Invoke-WithSpecCatalogReuse { & $checker -Id $Id 2>&1 | ForEach-Object { Write-Host $_ } }
    }
}


function Sync-SpecHeaderStatus {
    # Mirror a status change (and optional human note) into the FIRST
    # '**Status:**' header block of a spec .md so the owner can read both
    # the status and its reason at a glance. Fail-soft: missing file or
    # absent header returns $false without throwing - the journal write is
    # never rolled back by a header problem. Only the first **Status:** match
    # is rewritten; deeper ones (ADR / Proposal blocks) keep their own values.
    #
    # StatusNote semantics:
    #   $null (omitted) - preserve any existing '**Status note:**' line as-is.
    #   non-empty string - upsert '**Status note:** <note>' right after **Status:**.
    #   empty string     - remove '**Status note:**' line if present.
    #
    # Returns $true when the header now reads the target Status - which includes the case where
    # it already did and nothing was written. A caller that wants to announce a REPAIR needs to
    # tell those two apart, so -Wrote reports whether the file was actually rewritten (S2512):
    # the callers below now sync on every status-bearing call rather than only on a journal move,
    # and without this they would print 'header synced' on every no-op.
    param(
        [Parameter(Mandatory)][string] $PathRef,
        [Parameter(Mandatory)][string] $Status,
        [object] $StatusNote,
        # No ` = $null` default: PowerShell coerces a parameter's DEFAULT through its type, and
        # [ref] refuses $null with "Reference type is expected in argument" - so a default would
        # have thrown on every caller that omits this, which is archive.ps1 and bulk-update.ps1,
        # i.e. the release archive sweep. Left undefaulted the parameter is simply $null when
        # omitted, and the guards below already test for that.
        [ref] $Wrote,
        [ref] $TextOut,
        [string] $QuizEntryDay,
        [switch] $PreserveMtime
    )
    if ($null -ne $Wrote) { $Wrote.Value = $false }
    if ($null -ne $TextOut) { $TextOut.Value = $null }
    try {
        $abs = Resolve-SpecPath -PathRef $PathRef
        $stored = Get-SzaFileDoStoredText (ConvertTo-SzaFileDoFullPath $abs)
        if ($null -ne $stored) {
            $raw = [string]$stored.Text
        } else {
            if (-not (Test-SzaFileDoPath -Path $abs -PathType Leaf)) { return $false }
            $raw = Get-SzaFileDoText -Path $abs -PreserveEol
        }

        # Capture: (1) **Status:** line body  (2) its line ending
        #          (3) optional **Status note:** line, (4) optional quiz entry marker
        $rx = [regex]("(?m)(^\*\*Status:\*\*[^\r\n]*)(\r?\n)(\*\*Status note:\*\*[^\r\n]*\r?\n?)?(?<quiz>$script:QuizEntryPattern(?:\r?\n|$))?")
        $m  = $rx.Match($raw)
        if (-not $m.Success) { return $false }

        $lineEnd       = $m.Groups[2].Value   # \r\n or \n
        $newStatusLine = '**Status:** ' + $Status

        # Build replacement block: status line + optional note line
        if ($null -ne $StatusNote -and $StatusNote -ne '') {
            # Upsert note
            $newBlock = $newStatusLine + $lineEnd + '**Status note:** ' + $StatusNote + $lineEnd
        } elseif ($StatusNote -eq '') {
            # Clear note line
            $newBlock = $newStatusLine + $lineEnd
        } else {
            # $null - preserve existing note line verbatim (or nothing if absent)
            $newBlock = $newStatusLine + $lineEnd
            if ($m.Groups[3].Success -and $m.Groups[3].Value -ne '') {
                $newBlock += $m.Groups[3].Value
            }
        }
        if ($Status -eq 'BlockQuestions') {
            if ($QuizEntryDay) { $newBlock += "<!-- BlockQuestions entered: $QuizEntryDay -->" + $lineEnd }
            else { $newBlock += $m.Groups['quiz'].Value }
        }

        # Splice: everything before the header block + the new block + everything after,
        # so an unrelated in-flight edit to the body survives verbatim - only the matched
        # lines are ever replaced.
        $patched = $raw.Substring(0, $m.Index) + $newBlock + $raw.Substring($m.Index + $m.Length)
        # No-op writes are skipped outright. A rewrite bumps mtime, which invalidates any
        # open editor/agent read state and produces a stale-file Edit failure - so a header
        # that already reads the target status must not touch the file at all.
        if ($patched -ne $raw) {
            $stamp = $null
            if ($PreserveMtime) { try { $stamp = Get-SzaFileDoLastWriteTimeUtc -Path $abs } catch { $stamp = $null } }
            $tmp = "$abs.tmp"
            Set-SzaFileDoText -Path $tmp -Content $patched -Replace
            Move-ReplaceFile -Source $tmp -Destination $abs
            if ($null -ne $stamp) { try { Set-SzaFileDoFileTime -Path $abs -LastWriteTimeUtc $stamp -Permanent -NoUndo } catch { } }
            Set-SzaFileDoStoredText -Path $abs -Text $patched -HasBom $false
            if ($null -ne $Wrote) { $Wrote.Value = $true }
        }
        if ($null -ne $TextOut) { $TextOut.Value = $patched }
        return $true
    } catch {
        Write-Host ("  header sync warning ({0}): {1}" -f $PathRef, $_.Exception.Message) -ForegroundColor DarkYellow
        return $false
    }
}

function Get-DaysSinceUpdated {
    param([Parameter(Mandatory)][string] $Updated)
    try {
        $dt = [datetime]::ParseExact($Updated, 'yyyy-MM-dd HH:mm', $null)
        $span = (Get-Date) - $dt
        return [int][math]::Floor($span.TotalDays)
    } catch {
        return -1
    }
}

function Get-StaleLevel {
    param([Parameter(Mandatory)][string] $Status, [Parameter(Mandatory)][int] $Days)
    # Frozen states ignore staleness.
    $frozen = @('Verified', 'Archived', 'Implemented')
    if ($frozen -contains $Status) { return 'fresh' }
    if ($Days -lt 0)                          { return 'unknown' }
    if ($Days -ge $script:StaleAlertDays)     { return 'alert' }
    if ($Days -ge $script:StaleWarnDays)      { return 'warn' }
    return 'fresh'
}

