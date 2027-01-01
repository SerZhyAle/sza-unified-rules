#requires -Version 7.0
<#
.SYNOPSIS
    Closing gate of published documentation outside release preparation (TASK-FLOW 0.82 section 57 item E, CANONR-0716).
.DESCRIPTION
    Refuses a ticket whose recorded files include a published documentation path while documentation is closed.
    A repository whose profile names no publishedDocs is never refused, nor is a ticket whose published files were all
    written during the release preparation that a published release closed (section 81).
    Exit codes: 0 pass; 1 refused; 2 the ticket or its spec file cannot be read.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string] $Id)

. (Join-Path $PSScriptRoot '..\_profile.ps1')
. (Join-Path $PSScriptRoot '_lib.ps1')
. (Join-Path $PSScriptRoot '_published-docs.ps1')

if (-not (Test-PublishedDocsAdopted)) { Write-Output "PASS $Id (no published documentation declared)"; exit 0 }
$opening = Get-PublishedDocsOpening -TicketId $Id
if ($opening.open) { Write-Output "PASS $Id (documentation open: $($opening.why))"; exit 0 }

$chkCtx = Get-Variable -Name SzaSpecCheckContext -ValueOnly -ErrorAction Ignore
$useCtx = ($null -ne $chkCtx -and $chkCtx.Id -ceq $Id)
$record = if ($useCtx) { $chkCtx.Record } else { Find-Record -Id $Id }
if (-not $record) { Write-Output "FAIL $Id - no record in the spec catalog."; exit 2 }
$specPath = if ($useCtx) { [string]$chkCtx.SpecPath } else { Resolve-SpecPath -PathRef $record.file }
if (-not $useCtx -and -not (Test-SzaFileDoPath -Path $specPath -PathType Leaf)) { Write-Output "FAIL $Id - spec file not found: $specPath"; exit 2 }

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
$hits = @($changed.files | Where-Object { Test-PublishedDocPath $_ })
if (-not $hits.Count) { Write-Output "PASS $Id (no published documentation among the recorded files)"; exit 0 }
if (Test-PublishedDocsWrittenInReleaseWindow -RelativePaths $hits -Root (Get-SzaProjectRoot)) {
    Write-Output "PASS $Id (published documentation written during the release preparation that the publish closed)"; exit 0
}
Write-Output "FAIL $Id"
Write-Output "- published documentation is closed ($($opening.why)), but the ticket records: $(($hits | Select-Object -First 5) -join ', ')."
Write-Output (Get-PublishedDocsAdvice)
exit 1
