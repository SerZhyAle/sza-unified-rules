<#
.SYNOPSIS
    Gate: a direct Draft -> Implemented or Draft -> Verified transition on a ticket graded 40 or
    above requires a recorded plan or file-level verification contract (TASK-FLOW 0.72 section 48 item C).

.PARAMETER Id
    Ticket id matching the repository profile.

.PARAMETER NewStatus
    The target status being entered (Implemented or Verified). Used in the verdict message.

.NOTES
    Complexity grade is parsed from the spec header via lib/complexity-grade.ps1
    (Find-SzaComplexityLine + ConvertFrom-SzaComplexityValue). Missing or unrecognised complexity
    reads as 50 (TASK-FLOW 0.71 section 47 item C).

    Exit codes:
      0 - complexity grade is below 40 (0-39 or light), or a qualifying plan / verification contract exists.
      1 - complexity grade is 40 or above and no qualifying plan or verification contract was found.
      2 - bad invocation (malformed id, unknown record, or missing spec file).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Id,
    [ValidateSet('Implemented', 'Verified')]
    [string] $NewStatus = 'Implemented'
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')
. (Join-Path $PSScriptRoot '_lib.ps1')
. (Join-Path $PSScriptRoot '_plan-contract.ps1')

if (-not (Test-SzaTicketId $Id)) {
    # -ErrorAction Continue: _lib.ps1 sets 'Stop', under which a bare Write-Error throws and `exit 2` is never reached.
    Write-Error "Invalid -Id '$Id' (must match $(Get-SzaTicketIdDisplay))." -ErrorAction Continue
    exit 2
}

$record = Find-Record -Id $Id
if (-not $record) {
    Write-Error "No record with id '$Id' in the spec catalog." -ErrorAction Continue
    exit 2
}

$specPath = Resolve-SpecPath -PathRef $record.file
if (-not (Test-SzaFileDoPath -Path $specPath -PathType Leaf)) {
    Write-Error "Spec file not found on disk: $specPath" -ErrorAction Continue
    exit 2
}

$lines = @(Get-SzaFileDoTextLines -Path $specPath)
$gradeInfo = Get-SzaPlanContractGrade -Lines $lines

if ($gradeInfo.Grade -lt 40) {
    Write-Output "PASS $Id"
    Write-Output ("Complexity grade {0} (< 40): no plan contract required for Draft -> {1}." -f $gradeInfo.Grade, $NewStatus)
    exit 0
}

$specDir = [IO.Path]::GetDirectoryName($specPath)
$folders = @(Find-SpecFolders -Record $record -Directory $specDir -FileAbs $specPath)
$folderCheck = Test-PlanFolderContract -Folders $folders
if ($folderCheck.Found) {
    Write-Output "PASS $Id"
    Write-Output ("Plan contract found for complexity grade {0}: {1}." -f $gradeInfo.Label, $folderCheck.Reason)
    exit 0
}

$specCheck = Test-SpecPlanContract -Lines $lines
if ($specCheck.Found) {
    Write-Output "PASS $Id"
    Write-Output ("Plan contract found for complexity grade {0}: {1}." -f $gradeInfo.Label, $specCheck.Reason)
    exit 0
}

$rel = $record.file
Write-Output "FAIL $Id"
Write-Output ("- {0}: complexity grade {1} (>= 40) cannot transition directly via Draft -> {2} without a recorded plan or file-level verification contract (TASK-FLOW 0.72 section 48 item C)." -f $rel, $gradeInfo.Label, $NewStatus)
Write-Output ""
Write-Output "To satisfy this gate, do one of:"
Write-Output "  1. record a tactical plan folder beside the spec containing a non-empty PHASE_*.md or INDEX.md;"
Write-Output "  2. add a non-empty plan or verification section outside '## Last Audit' (heading matching Phase <N>, Plan, Tactical Plan, Implementation Plan, Files Touched, or Verification Contract), or explicit '**Status:** ``[x]``'/'``[ ]``'/'``[~]``', '**Files touched:**', '**Domains:**', or '**Check:**' lines;"
Write-Output "  3. advance the ticket through Approved -> Tactical -> In Progress (or set an accurate **Complexity:** grade below 40 if genuinely light)."
Write-Output ""
exit 1
