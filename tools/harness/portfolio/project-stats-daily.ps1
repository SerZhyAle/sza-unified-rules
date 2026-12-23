#requires -Version 7.0
<#
.SYNOPSIS
    Daily project statistics collection: the entry of the 'SZA project stats' scheduled task.

.DESCRIPTION
    Runs `pq project-stats -NoOpen`, independent of running robots. install-daily-routine.ps1 passes -Quiet.

.PARAMETER Quiet
    Print nothing on success.

.Exit codes
    The exit code of `pq project-stats`.
#>
[CmdletBinding(PositionalBinding = $false)]
param([switch] $Quiet)

$out = & (Join-Path $PSScriptRoot 'pq.ps1') project-stats -NoOpen
$code = $LASTEXITCODE
if (-not $Quiet -or $code -ne 0) { $out }
exit $code
