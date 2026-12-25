#requires -Version 7.0
<#
.SYNOPSIS
    Check SZA-REL02 (sequential release numbering) in the current repository.
.DESCRIPTION
    Reusable tracking-campaign and CLI wrapper over tools/check-compliance.ps1 -Only SZA-REL02 -Strict.
    Exit codes: 0 = compliant (or no release queue file); 1 = SZA-REL02 violation; 2 = internal error.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$compliance = Join-Path $PSScriptRoot 'check-compliance.ps1'
if (-not (Test-Path -LiteralPath $compliance -PathType Leaf)) { # native-guard: one check, the library is not loaded here
    Write-Error "check-compliance.ps1 not found at $compliance" -ErrorAction Continue
    exit 2
}

& $compliance -RepoRoot (Get-Location).Path -Only SZA-REL02 -Strict
exit $LASTEXITCODE
