#requires -Version 7.0
<#
.SYNOPSIS
    Closing gate of the `## Release note` section (TASK-FLOW 0.82 section 57 item D, CANONR-0711).
.DESCRIPTION
    Refuses a ticket that changed product files and has no `## Release note`, or has one without `Now false`;
    `None - <reason>` passes. A repository whose profile does not set releaseNote.gate is never refused.
    Exit codes: 0 pass; 1 refused, the form is printed; 2 the ticket or its spec file cannot be read.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string] $Id)

. (Join-Path $PSScriptRoot '..\_profile.ps1')
. (Join-Path $PSScriptRoot '_lib.ps1')
. (Join-Path $PSScriptRoot '_release-note.ps1')

if (-not (Test-ReleaseNoteGate)) { Write-Output "PASS $Id (release-note gate not adopted)"; exit 0 }

$chkCtx = Get-Variable -Name SzaSpecCheckContext -ValueOnly -ErrorAction Ignore
$useCtx = ($null -ne $chkCtx -and $chkCtx.Id -ceq $Id)
$record = if ($useCtx) { $chkCtx.Record } else { Find-Record -Id $Id }
if (-not $record) { Write-Output "FAIL $Id - no record in the spec catalog."; exit 2 }
$specPath = if ($useCtx) { [string]$chkCtx.SpecPath } else { Resolve-SpecPath -PathRef $record.file }
if (-not $useCtx -and -not (Test-SzaFileDoPath -Path $specPath -PathType Leaf)) { Write-Output "FAIL $Id - spec file not found: $specPath"; exit 2 }

$note = if ($useCtx) {
    Get-ReleaseNote -SpecPath $specPath -Lines ([string[]]@($chkCtx.Lines))
} else {
    Get-ReleaseNote -SpecPath $specPath
}
if ($null -ne $note.none) { Write-Output "PASS $Id (release note: None - $($note.none))"; exit 0 }
if ($note.present -and $note.nowFalse) { Write-Output "PASS $Id (release note present)"; exit 0 }

if ($useCtx -and $chkCtx.ContainsKey('ChangedFiles')) {
    $changed = $chkCtx['ChangedFiles']
} else {
    $changed = if ($useCtx) {
        Get-ReleaseNoteChangedFiles -Id $Id -SpecPath $specPath -Root (Get-SzaProjectRoot) -Lines ([string[]]@($chkCtx.Lines))
    } else {
        Get-ReleaseNoteChangedFiles -Id $Id -SpecPath $specPath -Root (Get-SzaProjectRoot)
    }
    if ($useCtx) { $chkCtx['ChangedFiles'] = $changed }
}
if ($changed.source -ne 'none' -and $changed.product.Count -eq 0) {
    Write-Output "PASS $Id (no product files changed, source: $($changed.source))"
    exit 0
}

$what = if ($note.present) { "'## Release note' lacks 'Now false'" } else { "no filled '## Release note'" }
$why = if ($changed.source -eq 'none') {
    'the ticket records neither a pass result file list nor audit file references, so the note is asked for'
}
else {
    "product files changed (source: $($changed.source)): $(($changed.product | Select-Object -First 5) -join ', ')"
}
Write-Output "FAIL $Id"
Write-Output "- $($record.file): $what; $why."
Write-Output ''
Write-Output 'Fill in this section of the ticket, in English, about ten lines at most:'
Write-Output ''
Get-ReleaseNoteForm | ForEach-Object { Write-Output $_ }
exit 1
