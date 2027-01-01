<#
.SYNOPSIS
  Insert a new spec catalog record. Supply the spec path with -File, or with
  -Slug to auto-build PLAN/Sxxxx_<slug>.md from the freshly allocated id.
.NOTES
  Exit codes: 0 ok; 1 error (bad call shape, invalid slug, duplicate id,
  active name clash, or record validation failure); 4 the robot filing throttle
  refused the request (TASK-FLOW section 71; only when the effective source is
  robot and no critical defect is claimed).
#>
# PositionalBinding = $false (S1504): same exposure as update.ps1 - $Name leads the param block,
# so any stray unnamed token would become the new record's name rather than failing the call.
[CmdletBinding(PositionalBinding = $false)]
param(
    # Not [Parameter(Mandatory)]: a mandatory parameter makes the host prompt before the
    # body runs, so -Help could never print. Absence is reported explicitly below instead.
    [string] $Name,
    [string] $File,
    # Validated against the profile's status vocabulary in the body - a ValidateSet cannot read
    # the profile, and a second copy of the list here is what S2402 removed.
    [string] $Status = 'Draft',
    [int]    $Tier   = -1,
    [ValidateRange(0,100)]
    [int]    $Priority = 50,
    [string] $Id,
    # Alternative to -File: build PLAN/Sxxxx_<slug>.md after id allocation,
    # collapsing the old next-id.ps1 + insert.ps1 two-step into one call.
    [string] $Slug,
    <# How the ticket was born (TASK-FLOW rule 3): owner, robot, import, inbox or campaign. Left out, it is
       resolved by Resolve-TicketSource: the queue sync's child, then SZA_TICKET_SOURCE, then owner. #>
    [string] $Source = '',
    [ValidateSet('', 'data-loss', 'build-break')]
    [string] $CriticalDefect = '',
    [ValidateSet('finding', 'split')]
    [string] $FollowUpKind = 'finding',
    [Alias('Note')]
    [string] $StatusNote = '',
    [switch] $Sync,
    [switch] $Help
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')

if ($Help) {
    Show-SzaHelp $PSCommandPath
    exit $LASTEXITCODE
}

# CANONR-1547: while the write mode of this project is `program`, the resident ticket program makes the ticket (this
# same script, in its warm process). No answer or any error: the code below runs as before. A call nested in
# capture-draft does not ask: that capture has already chosen its way.
if (-not (Get-Variable -Name SzaNewTicketHere -ValueOnly -ErrorAction Ignore)) {
    $programAnswer = $null
    try {
        . (Join-Path $PSScriptRoot '..\lib\ticket-write-client.ps1')
        $programAnswer = Get-SzaProgramNew -Harness (Split-Path -Parent $PSScriptRoot) -Action insert -Bound $PSBoundParameters
    } catch { $programAnswer = $null }
    if ($null -ne $programAnswer) {
        Write-SzaProgramAnswer $programAnswer
        exit ([int]$programAnswer.exit)
    }
}
if (-not $Name) {
    Write-Error 'insert.ps1 requires -Name <ticket name>. Run with -Help for the parameter list.' -ErrorAction Continue
    exit 1
}

# Convert terminating errors (Write-Error, throw, provider errors) into
# the documented `exit 1` so callers can rely on $LASTEXITCODE.
$cmdTimer = $null
trap {
    if ($null -ne $cmdTimer) { Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 1 }
    Write-Host $_ -ForegroundColor Red
    exit 1
}

. (Join-Path $PSScriptRoot '_lib.ps1')
. (Join-Path $PSScriptRoot '_ticket-source.ps1')
. (Join-Path $PSScriptRoot '_robot-throttle.ps1')
$script:SzaWriteSync = [bool]$Sync
$cmdTimer = Start-SzaCommandTiming -Command 'insert'
Repair-PendingOverviewRefresh

# -File and -Slug are mutually exclusive; exactly one supplies the spec path.
# Validated up front so a bad call shape fails before New-CatalogId burns an id.
if ($File -and $Slug)          { throw "Provide either -File or -Slug, not both." }
if (-not $File -and -not $Slug) { throw "Provide -File <path> or -Slug <slug>." }
if ($Slug) {
    if ($Slug -notmatch '^[a-z0-9][a-z0-9_-]*$') {
        throw "Invalid -Slug '$Slug' - lowercase [a-z0-9_-], must start alphanumeric."
    }
    if ($Slug -match '^spec_') { throw "Invalid -Slug '$Slug' - must not start with 'spec_'." }
}

<# TASK-FLOW rule 3. Resolved before the lock: a value outside the list throws here, the trap above exits 1,
   and no id is allocated. #>
$ticketSource = Resolve-TicketSource -Explicit $Source

if ($StatusNote -match '[\x00-\x1f]') {
    throw 'Invalid -StatusNote - it is one line, with no line break or control character.'
}
if ($Status -eq 'BlockQuestions' -and $ticketSource -cne 'import') {
    if ([string]::IsNullOrWhiteSpace($StatusNote) -or $StatusNote -cnotmatch '(?<![A-Za-z])(?:Q:\s*[^?]*\?|DO:\s*\S|APPROVE:\s*\S)') {
        throw "Status 'BlockQuestions' at insert requires -StatusNote carrying a literal Q: ..?, DO: <action>, or APPROVE: <summary> token."
    }
}

<# TASK-FLOW section 71. The throttle is checked after validation (a malformed call keeps its own
   error) and before Enter-CatalogLock, so a refusal burns no id and leaves the journals alone.
   A nested call from capture-draft carries the guard and is allowed through once. #>
$throttleRoot = ''
try { $throttleRoot = Get-SzaProjectRoot } catch { $throttleRoot = '' }
$throttle = Test-RobotFilingAllowed -RepoRoot $throttleRoot -EffectiveSource $ticketSource `
    -FollowUpKind $FollowUpKind -CriticalDefect $CriticalDefect -BatchCount 1
if (-not [bool]$throttle.Allowed) {
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 4
    Write-Host "insert: $($throttle.Diagnostic)" -ForegroundColor Red
    exit 4
}

# S1437: the read, the id allocation, the duplicate check and the write are one critical section.
# New-CatalogId is "max + 1" with no reservation, so two concurrent inserts outside this lock can
# compute the same id, and the later write would drop the earlier record entirely.
# Released on the success path below; a throw hits the trap above and exits, and the OS releases
# the mutex with the process.
if ($throttleRoot) {
    . (Join-Path $PSScriptRoot '_row-project.ps1')
    Initialize-SzaRowTicketFiles
}
Enter-CatalogLock

$records = Read-Catalog

$idSupplied = -not [string]::IsNullOrWhiteSpace($Id)
if (-not $idSupplied) {
    $Id = New-CatalogId -ActiveRecords $records
} else {
    if (-not (Test-SzaTicketId $Id)) { throw "Invalid -Id '$Id' (must match $(Get-SzaTicketIdDisplay))." }
}

if (-not (Test-SzaStatusName $Status)) {
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 2
    Write-Error ("Unknown status '{0}'. Allowed: {1}" -f $Status, ((Get-SzaProfileValue 'grammar.statusVocabulary') -join ', ')) -ErrorAction Continue
    exit 2
}

# -Slug path is built now that the id is final (e.g. S0123 -> <specsDir>/S0123_<slug>.md).
if ($Slug) { $File = [string](Get-SzaProfileValue 'grammar.specFileTemplate') -f $Id, $Slug }

# Id uniqueness is global (an archived id must never be reissued); name clash is
# checked against active records only below (archived names may be reused).
if ($idSupplied -and (Find-Record -Id $Id)) { throw "Duplicate id '$Id'." }
$activeNameClash = $records | Where-Object { $_.name -eq $Name -and $_.status -ne 'Archived' }
if ($activeNameClash) {
    throw "Active record with name '$Name' already exists (id $($activeNameClash[0].id))."
}

$now = Get-Now
$today = Get-Today

$record = [pscustomobject]@{
    id       = $Id
    name     = $Name
    status   = $Status
    priority = $Priority
    file     = ($File -replace '\\', '/')
    created  = $today
    updated  = $now
}
if ($Tier -ge 0) {
    $record | Add-Member -NotePropertyName 'tier' -NotePropertyValue $Tier
}

$record | Add-Member -NotePropertyName 'source' -NotePropertyValue $ticketSource
$born = Resolve-TicketKind -Source $ticketSource -Name $Name
foreach ($field in 'origin', 'kind') {
    if ($born[$field]) { $record | Add-Member -NotePropertyName $field -NotePropertyValue $born[$field] }
}
if ($CriticalDefect -ne '') {
    $record | Add-Member -NotePropertyName 'criticalDefect' -NotePropertyValue $CriticalDefect
}
if ($FollowUpKind -ceq 'split') {
    if ($null -eq $record.PSObject.Properties['kind']) {
        $record | Add-Member -NotePropertyName 'kind' -NotePropertyValue 'split'
    } else { $record.kind = 'split' }
}
if (-not [string]::IsNullOrWhiteSpace($StatusNote)) {
    $record | Add-Member -NotePropertyName 'statusNote' -NotePropertyValue $StatusNote
}
Assert-Record -Record $record

$list = [System.Collections.Generic.List[object]]::new()
foreach ($r in $records) { $list.Add($r) }
$list.Add($record)
Write-Catalog -Records $list.ToArray()

Exit-CatalogLock

Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 0
Write-Output $Id
exit 0
