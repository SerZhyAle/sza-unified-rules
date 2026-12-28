[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Id,
    [Parameter(Mandatory)][string] $NewStatus,
    # The note being WRITTEN, not the one on the record. See the contract note below.
    [Alias('Note')]
    [string] $StatusNote,
    # Whether the caller passed -StatusNote at all. '' and "omitted" are different intents in
    # update.ps1 (clear vs preserve), and only the mutator can tell them apart.
    #
    # [switch], not [bool]: this file is invoked BOTH in-process by Assert-ClosingGates and as a
    # CLI by its test suite, and `pwsh -File .. -NoteSupplied $false` hands the binder the STRING
    # '$false', which [bool] refuses outright - "Cannot convert value System.String to type
    # System.Boolean". The parameter would then fail to bind at all, so every CLI case returned
    # the binder's exit 1 instead of the documented code, and a suite asserting exit 2 for a
    # malformed id would have been reading a bind error as a verdict. A switch binds from both:
    # present/absent at the command line, `NoteSupplied = $true` through the dispatcher's splat.
    [switch] $NoteSupplied
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')

# Gate for a transition INTO any Block* status - see S2581.
#
# Contract:
#   - CLAUDE.md section 4 has listed this first among the gated transitions since it was
#     written: "every entry INTO a Block* status needs -StatusNote '<reason>', and
#     BlockByOtherTask a literal Blocker: Sxxxx token". The same statement stands in
#     .claude/rules/spec-catalog.md and in AGENTS.md. No gate implemented it. Three documents
#     asserted a mechanical refusal that never came, so a reader deciding "the note is
#     optional, the script will stop me anyway" was never stopped.
#   - Measured 2026-09-05 on the live journal: 301 records, 151 in Block*, and exactly ONE
#     carried no note - S1126. The rule was being obeyed by hand at 99.3%, which is the
#     cheapest possible moment to introduce a gate: it lands green and needs no baseline file.
#   - The one violation was not free. preview.ps1 skipped S1126 as `blocker-unresolvable`
#     from 2026-08-21, and that verdict means "fix the spec", not "wait" - so the ticket was
#     unselectable for two weeks while its own diagnosis reached nobody. This gate moves that
#     message from the picker, where it arrives silently and late, to the write that causes it.
#   - The note it judges is the INCOMING one, passed down from the mutator, never the one on
#     the record. At gate time the journal still holds the previous note, and on a
#     Block* -> Block* transition that note describes a different blocker entirely - so a
#     checker reading the record would validate the text being replaced.
#   - Assert-ClosingGates is the one point every status-writing path reaches, which is why the
#     gate sits there rather than in a mutator. There are two such paths into Block*
#     (update.ps1 and bulk-update.ps1; close.ps1 is limited to Verified/Archived by its
#     ValidateSet and complete.ps1 delegates to it), and S1607 measured what happens when a
#     gate is wired into only one of them: it guards the path used least.
#   - BlockByOtherTask needs more than prose. The blocker id must be readable as a literal
#     `Blocker: Sxxxx` token or a `**Depends on:**` line, because section 10 lists consumers
#     and neighbours beside blockers and as often DENIES the dependency it mentions, so a bare
#     id there cannot state which way the arrow points (S1482). "Carries a directional
#     blocker" is decided by _blocker-links.ps1, the same code preview.ps1's auto-skip uses:
#     a second implementation would let this gate refuse what the picker accepts, or worse
#     accept what the picker later skips - which is the exact failure this ticket exists to end.
#   - S0039: a BlockQuestions note is the question itself. The study behind that ticket measured
#     99 of 461 unattended passes ending in BlockQuestions and found 6 of the 11 tickets waiting
#     at the time were not questions at all - owner actions, a tool defect, a deferred idea -
#     and the quiz that drains this status asks exactly what the note asks. So a transition into
#     BlockQuestions is refused unless the note carries a literal `Q:` token whose text ends in
#     `?`, and the refusal names where a non-question impediment belongs instead: an action only
#     the owner can perform goes to BlockNeedUserTest (the list Sweep mode drains), a tool defect
#     becomes a Draft ticket against that tool, a deferred idea its own Draft. Rows already
#     standing in BlockQuestions without the token are untouched: the gate judges the note being
#     written, never the one on the record.
#
# Exit codes: 0 = a reason was supplied (and, for BlockByOtherTask, a directional blocker
#                 resolves; for BlockQuestions, the note carries the Q: question), or the status
#                 is not a Block* one.
#             1 = missing reason, question or action token, device check, or directional blocker,
#                 or a blocker that closes a dependency cycle.
#             2 = bad invocation (malformed id, or an id no record carries), or the spec file
#                 needed to resolve the blocker cannot be read. Kept distinct from 1 because
#                 "could not look" and "found nothing" call for opposite reactions: exit 1
#                 phrases the refusal as a missing note, and telling the operator to write one
#                 for an id that names nothing is unactionable.

. (Join-Path $PSScriptRoot '_lib.ps1')

if (-not (Test-SzaTicketId $Id)) {
    # -ErrorAction Continue, not a bare Write-Error: _lib.ps1 sets $ErrorActionPreference = 'Stop',
    # under which a bare Write-Error throws and the documented `exit 2` is never reached (S1070).
    Write-Error "Invalid -Id '$Id' (must match $(Get-SzaTicketIdDisplay))." -ErrorAction Continue
    exit 2
}

# Defensive: the dispatcher already filters by status, but a direct caller must not be told
# to write a note for a transition that does not require one.
if ($NewStatus -notlike 'Block*') { exit 0 }

$record = Find-Record -Id $Id
if (-not $record) {
    Write-Error "No record with id '$Id' in the spec catalog." -ErrorAction Continue
    exit 2
}

$note = if ($NoteSupplied) { [string]$StatusNote } else { '' }

if (-not $NoteSupplied -or [string]::IsNullOrWhiteSpace($note)) {
    Write-Output ""
    Write-Output ("{0} -> {1} carries no reason." -f $Id, $NewStatus)
    Write-Output ""
    Write-Output "A Block* status parks a ticket, and the note is the only record of what it is"
    Write-Output "waiting for. Re-run the transition with the reason:"
    Write-Output ""
    Write-Output ("  update.ps1 -Id {0} -Status {1} -StatusNote '<what blocks it, and what resolves it>'" -f $Id, $NewStatus)
    Write-Output ""
    if ($NewStatus -eq 'BlockNeedUserTest') {
        Write-Output "For BlockNeedUserTest, name what the owner must observe on the device or in the UI."
        Write-Output "For a project command deferred to release, use Implemented and record '**Release gate:** <suite or command>' in the spec."
    }
    elseif ($NewStatus -eq 'BlockQuestions') {
        Write-Output "For BlockQuestions the reason is the question, owner action, or pending approval itself: a literal 'Q:'"
        Write-Output "token ending in '?', a literal 'DO:' token, or a literal 'APPROVE:' token, because the quiz that"
        Write-Output "drains this status asks exactly what the note asks (S0039, CANONR-0426)."
    }
    else {
        Write-Output "Describe the blocker and what would clear it - not merely that one exists."
    }
    Write-Output ""
    Write-Output "Why this is refused rather than reported later (S2581): without the note the ticket"
    Write-Output 'is skipped by the picker as `blocker-unresolvable`, which means "fix the spec", not'
    Write-Output '"wait". Measured 2026-09-05, S1126 sat unselectable that way for two weeks and the'
    Write-Output "diagnosis reached nobody, because it is printed where only the picker looks."
    exit 1
}

# The tokens are LITERAL (TASK-FLOW rule 7): exact case, so "need to do: x" is prose and not a DO: token (S0083).
if ($NewStatus -eq 'BlockQuestions' -and $note -notmatch '(?-i)(?<![A-Za-z])(?:Q:\s*[^?]*\?|DO:\s*\S|APPROVE:\s*\S)') {
    Write-Output ""
    Write-Output ("{0} -> BlockQuestions is not a question, pre-implementation DO: action, or APPROVE: proposal." -f $Id)
    Write-Output ""
    Write-Output "BlockQuestions is the quiz queue: its note must carry a literal 'Q:' token whose text"
    Write-Output "ends in '?' (S0039), a pre-implementation owner action as a literal 'DO:' token (S0042),"
    Write-Output "or a proposed specification awaiting owner approval as a literal 'APPROVE:' token (CANONR-0426),"
    Write-Output "because the quiz that drains this status presents what the note records. This note states:"
    Write-Output ""
    Write-Output ("  {0}" -f $note)
    Write-Output ""
    Write-Output "Where an impediment of that kind belongs instead:"
    Write-Output ""
    Write-Output "  - a pre-implementation owner action    -> BlockQuestions with 'DO: <action>' (and - **DO:** in 3.3)"
    Write-Output "  - a proposed spec awaiting approval    -> BlockQuestions with 'APPROVE: <summary>' (and - **APPROVE:** in 3.3)"
    Write-Output "  - post-implementation device test      -> BlockNeedUserTest, the list Sweep mode drains"
    Write-Output "  - a defect in a tool or a script       -> a Draft ticket against that tool"
    Write-Output "                                           (a canon tool gets its draft in the canon)"
    Write-Output "  - an idea deferred, not decided        -> its own Draft, parked"
    Write-Output ""
    Write-Output "Re-run with the question, DO: action, or APPROVE: token, or park where the impediment is drained:"
    Write-Output ""
    Write-Output ("  update.ps1 -Id {0} -Status BlockQuestions -StatusNote 'Q: <the question this ticket waits on>?'" -f $Id)
    Write-Output ("  update.ps1 -Id {0} -Status BlockQuestions -StatusNote 'DO: <pre-implementation owner action>'" -f $Id)
    Write-Output ("  update.ps1 -Id {0} -Status BlockQuestions -StatusNote 'APPROVE: <proposed specification summary>'" -f $Id)
    Write-Output ""
    Write-Output "A question with a clearly optimal researched, reversible option was not for the owner:"
    Write-Output "take it silently and record it under '### Assumed (unattended, <date>)' in the ticket,"
    Write-Output "with the alternative and 'owner may overrule' (S0039). Never emit filler alternatives"
    Write-Output "or park routine engineering choices (minSdk, variant shape, defaults, existing config)"
    Write-Output "in BlockQuestions. Reserve Q: for one-way/outward steps, unapproved contract changes,"
    Write-Output "product scope, money, secrets/owner-only facts, or genuine trade-offs with no dominant option."
    exit 1
}

# CANONR-1403: a damaged-file DO against already-whole files is not a wait. Fast offline
# disk probe (-NoCompile, so Enter-CatalogLock is never held by a compile): refuse entry
# when explicitly named tracked files are clean vs HEAD and intact on disk, else allow
# entry with a one-line backup-and-restore reminder.
if ($NewStatus -eq 'BlockQuestions') {
    . (Join-Path $PSScriptRoot '_damaged-file-blocks.ps1')
    $probeLines = @()
    try {
        $probeSpec = Resolve-SpecPath -PathRef ([string]$record.file)
        if (Test-SzaFileDoPath -Path $probeSpec -PathType Leaf) { $probeLines = @(Get-SzaFileDoTextLines -Path $probeSpec) }
    } catch { $probeLines = @() }
    $probeSrc = Get-OpenQuizItemSources -Note $note -Updated ([string]$record.updated) -Lines $probeLines -IncludeCurrentBlock
    $probeActions = @($probeSrc.noteActions + $probeSrc.ownerActions + $probeSrc.blockActions | Where-Object {
        Test-DamagedFileDoAction $_
    } | Select-Object -Unique)
    if ($probeActions.Count -gt 0) {
        $probeRoot = Get-SzaProjectRoot
        $probeTempDir = ([string](Get-SzaProfileValue 'paths.tempDir')).TrimEnd('\', '/')
        if (-not $probeTempDir) { $probeTempDir = [string]$Script:SzaProfileDefaults.paths.tempDir }
        $probePaths = @(Get-DamagedFileDoPaths -RepoRoot $probeRoot -Texts $probeActions)
        # A clean named file cannot prove a second, pathless request: that needs the compile gate.
        $probeNeedsCompile = $false
        foreach ($probeAction in $probeActions) {
            if (!@(Get-DamagedFileDoPaths -RepoRoot $probeRoot -Texts $probeAction).Count) { $probeNeedsCompile = $true }
        }
        $probeDisk = Test-DamagedFileDiskState -RepoRoot $probeRoot -Paths $probePaths -CompileCommand '' -NoCompile -RequireCompile:$probeNeedsCompile
        if ($probeDisk.state -eq 'whole') {
            Write-Output ""
            Write-Output ("{0} -> BlockQuestions refused: the damaged-file DO: names files already whole on disk ({1})." -f $Id, $probeDisk.evidence)
            Write-Output ""
            Write-Output "No owner restore is waited on: clear the marked DO: instead of parking the ticket:"
            Write-Output ""
            Write-Output ("  check-damaged-file-blocks.ps1 -Id {0}" -f $Id)
            Write-Output ""
            Write-Output ("When files really are damaged, back them up to {0}/{1}/ before restoring (DEVELOPMENT.md" -f $probeTempDir, $Id)
            Write-Output "section 3); on damage restore from your own copies, never BlockQuestions for recovery."
            exit 1
        }
        Write-Output ("reminder: {0} DO: names files not yet whole on disk - back them up to {1}/{0}/ before restoring (DEVELOPMENT.md section 3)." -f $Id, $probeTempDir)
    }
}

if ($NewStatus -eq 'BlockQuestions') {
    $specPath = Resolve-SpecPath -PathRef ([string]$record.file)
    if (Test-SzaFileDoPath -Path $specPath -PathType Leaf) {
        $specLines = @(Get-SzaFileDoTextLines -Path $specPath)
        $blocks = @(Get-QuizQuestionBlocks -Lines $specLines)
        $current = Get-QuizNewestOpenBlock $blocks
        if ($null -ne $current) {
            $malformed = @($current.malformedQuestions)
            $flat = @($current.questions | ForEach-Object { ConvertTo-QuizFlatText $_ })
            $missing = @(foreach ($q in (Get-QuizNoteQuestions $note)) {
                if ($flat -cnotcontains $q) { $q }
            })
            if ($malformed.Count -gt 0 -or $missing.Count -gt 0) {
                Write-Output ""
                Write-Output ("{0} -> BlockQuestions: the open '### Questions ({1}, {2})' block does not match the note." -f $Id, $current.version, $current.date)
                Write-Output ""
                if ($malformed.Count -gt 0) {
                    Write-Output "Malformed question line(s) in the block (must start with '- Q: '):"
                    foreach ($bad in $malformed) { Write-Output ("  {0}" -f $bad) }
                    Write-Output ""
                }
                if ($missing.Count -gt 0) {
                    Write-Output "Missing verbatim note question(s) in the block. Add each as its own line with nothing after it:"
                    foreach ($q in $missing) { Write-Output ("  - Q: {0}" -f $q) }
                    Write-Output ""
                }
                Write-Output "The status writer matches each note 'Q:' character for character against '- Q: <question>' lines"
                Write-Output "in a stamped v1 block. Numbering (e.g. '1. Q:') or trailing remarks in brackets break the restore."
                exit 1
            }
        }
    }
}

if ($NewStatus -eq 'BlockNeedUserTest') {
    . (Join-Path $PSScriptRoot 'lib/device-check.ps1')
    try {
        $deviceChecks = @(Get-SpecDeviceCheck -Path (Resolve-SpecPath -PathRef $record.file))
    } catch {
        Write-Error ("Cannot read the spec file for {0}: {1}" -f $Id, $_.Exception.Message) -ErrorAction Continue
        exit 2
    }
    if ($deviceChecks.Count -gt 0) { exit 0 }

    Write-Output "FAIL $Id -> BlockNeedUserTest"
    Write-Output "- $($record.file) needs a non-empty '**Device check:**' line."
    Write-Output "Name the step the owner must perform on a device or in the UI and why no project command covers it."
    Write-Output "For a project command deferred to release, use Implemented and record '**Release gate:** <suite or command>' in the spec."
    exit 1
}

# TASK-FLOW 0.78 section 54 item E: advice only - a DO: says why only the owner can do it.
if ($NewStatus -eq 'BlockQuestions' -and $note -cmatch '(?<![A-Za-z])DO:' -and
    $note -notmatch '(?i)\b(account|sign[- ]?in|log[- ]?in|password|secret|consent|switch|grant|by ear|listen|outdoor|money|pay|buy|purchase|one[- ]way|irreversible|publish|submit|store|console)') {
    Write-Output ("advice: {0} DO: names no reason only the owner can do it (own account, own switch, by ear, outdoors, money, one-way step). A build, a stage capture or a test-machine install is not a DO: - record it as RELEASE or Device check." -f $Id)
}

if ($NewStatus -eq 'BlockExternal') {
    . (Join-Path $PSScriptRoot '_block-external-owner.ps1')
    $ownerAct = Get-BlockExternalOwnerAction -Note $note
    if ($null -ne $ownerAct) {
        Write-Output ""
        Write-Output ("{0} -> BlockExternal waits on an owner action ({1}), not an external party." -f $Id, $ownerAct.signal)
        Write-Output ""
        Write-Output "BlockExternal is strictly for external parties outside the portfolio (store review,"
        Write-Output "upstream maintainer, third-party vendor). Owner console clicks, sign-ins, and attended"
        Write-Output "sessions never enter the owner inbox when parked in BlockExternal (CANONR-0430):"
        Write-Output ""
        Write-Output ("  {0}" -f $note)
        Write-Output ""
        Write-Output "Park this in BlockQuestions with a literal 'DO:' token (and '- **DO:**' in section 3.3),"
        Write-Output "or use BlockNeedUserTest for a post-implementation device/UI verification:"
        Write-Output ""
        Write-Output ("  update.ps1 -Id {0} -Status BlockQuestions -StatusNote 'DO: <owner action>'" -f $Id)
        exit 1
    }
    exit 0
}

if ($NewStatus -ne 'BlockByOtherTask') { exit 0 }

# CANONR-0689: a busy device or stage is not a ticket dependency. Judged clause by clause on the
# incoming note only; "the device-lease script must learn X" names a feature, not a busy machine.
$busy = '(?:leased|held|busy|occupied|taken)'
$machine = '(?:device|stage|emulator|phone|watch)'
$lease = '(?:lease(?!d)s?(?![\s-]+(?:script|feature|tool|command|gate|file|header|logic|code|module|registry|support|CLI)s?\b))'
$busyPatterns = @(
    "\b(?:node:\S+|STAGING2?)(?![A-Za-z0-9]).*\b(?:$busy|$lease)\b"
    "\b(?:$busy|$lease)\b.*\b(?:node:\S+|STAGING2?)(?![A-Za-z0-9])"
    "\b$machine[\s-]+$lease\b"
    "\b$lease\s+(?:on|of|for)\s+(?:the\s+|a\s+)?$machine\b"
    "\b$machine\b.{0,30}?\b(?:is|are|was|were|still)\s+(?:leased|busy|occupied)\b"
)
foreach ($clause in ($note -split '[;\r\n]|\.\s')) {
    if (@($busyPatterns | Where-Object { $clause -match $_ }).Count -eq 0) { continue }
    Write-Output ""
    Write-Output ("{0} -> BlockByOtherTask names a busy resource as the reason: {1}" -f $Id, $clause.Trim())
    Write-Output ""
    Write-Output "A busy machine is not a ticket dependency: keep the status, take another target or come back later."
    exit 1
}

# BlockByOtherTask additionally needs the blocker to be machine-readable, from the note or
# from the spec file - the same channels preview.ps1 and the portfolio dispatcher resolve.
$specText = ''
try {
    $specPath = Resolve-SpecPath -PathRef ([string]$record.file)
    $stored = Get-SzaFileDoStoredText (ConvertTo-SzaFileDoFullPath $specPath)
    if ($null -ne $stored) {
        $specText = [string]$stored.Text
    }
    elseif (Test-SzaFileDoPath -Path $specPath -PathType Leaf) {
        $specText = Get-SzaFileDoText -Path $specPath -PreserveEol
        Set-SzaFileDoStoredText -Path $specPath -Text $specText -HasBom $false
    }
    else {
        Write-Error ("Spec file not found for {0}: {1}" -f $Id, $specPath) -ErrorAction Continue
        exit 2
    }
} catch {
    Write-Error ("Cannot read the spec file for {0}: {1}" -f $Id, $_.Exception.Message) -ErrorAction Continue
    exit 2
}

. (Join-Path $PSScriptRoot '_blocker-links.ps1')
$blockers = @(Get-BlockerLinks -SpecText $specText -StatusNote $note -SelfId $Id)
$qualified = @(Get-QualifiedBlockerLinks -SpecText $specText -StatusNote $note)

if ($blockers.Count -eq 0 -and $qualified.Count -eq 0) {
    Write-Output ""
    Write-Output ("{0} -> BlockByOtherTask records no blocker in a directional channel." -f $Id)
    Write-Output ""
    Write-Output "The note is present, but nothing in it or in the spec says WHICH ticket blocks this"
    Write-Output "one in a form the tooling can read. Three channels are accepted:"
    Write-Output ""
    Write-Output ("  1. a local token, in the note (-StatusNote):         Blocker: Sxxxx")
    Write-Output ("  2. a cross-repo token, in the note or the spec file: Blocker: <repoKey>:<id>")
    Write-Output ("  3. a line in the spec file:                          **Depends on:** Sxxxx")
    Write-Output ""
    Write-Output "A local token written in the spec file is read only under a heading that begins '## 10.';"
    Write-Output "the canon ticket form ends at 3.3 and has no such section, so there use the note or channel 3."
    Write-Output "Naming the ticket in prose is not enough. A 'related tickets' list records consumers,"
    Write-Output "successors and neighbours beside blockers, and of its lines that mention blocking most"
    Write-Output "DENY the dependency ('не блокирует', 'зависимость снята') - so a bare id there would"
    Write-Output "invert the arrow exactly where the author took care to say there is none (S1482)."
    Write-Output ""
    Write-Output "This is the same resolution preview.ps1 uses, so a transition that passes here cannot"
    Write-Output 'be skipped as `blocker-unresolvable` afterwards.'
    exit 1
}

# CANONR-0691: a blocker that already waits on this ticket would hold both for good. The walk is block-links',
# with the incoming note in place of the recorded one.
$global:LASTEXITCODE = 0
try { & (Join-Path $PSScriptRoot 'block-links.ps1') -Entry -Id $Id -StatusNote $note }
catch {
    Write-Error ("Cannot walk the blocker graph of {0}: {1}" -f $Id, $_.Exception.Message) -ErrorAction Continue
    exit 2
}
if ($LASTEXITCODE -eq 1) {
    Write-Output ""
    Write-Output ("{0} -> BlockByOtherTask would close a dependency cycle (path above)." -f $Id)
    Write-Output "A named blocker already waits on this ticket. Remove that Blocker: token from the note or the spec."
    exit 1
}
exit $LASTEXITCODE
