#requires -Version 7.0
<#
.SYNOPSIS
    Write one header line of existing ticket files (CANONR-1568).

.DESCRIPTION
    The writer the resident ticket program runs in its warm process for the tools that change a header line. Each kind
    is the tool's own function, which asks the program first while the write mode of the project is `program` and
    writes by itself otherwise.

.PARAMETER Kind
    Complexity (-Path -Line [-AllowPinned]; prints True when it wrote, else False),
    GradeDigit (-Path; prints done, none or moved),
    AfterRelease (-SpecsDir [-ProjectRoot]; removes `**Stage:** after-release` and prints each changed file).

.EXIT CODES
    0 - done. 1 - the write failed.
#>
[CmdletBinding()]
param(
    [ValidateSet('Complexity', 'GradeDigit', 'AfterRelease')][string] $Kind,
    [string] $Path,
    [string] $Line,
    [switch] $AllowPinned,
    [string] $SpecsDir,
    [string] $ProjectRoot,
    [switch] $Help
)

if ($Help -or -not $Kind) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1') }
if ($Path) { $Path = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path) }
switch ($Kind) {
    'Complexity' {
        . (Join-Path $PSScriptRoot 'lib\complexity-grade.ps1')
        . (Join-Path $PSScriptRoot '..\portfolio\lib\rater.ps1')
        Write-Output ("$(Set-PqSpecComplexity -SpecPath $Path -Line $Line -AllowPinned:$AllowPinned)")
    }
    'GradeDigit' {
        . (Join-Path $PSScriptRoot '..\portfolio\lib\grade-digit.ps1')
        Write-Output (Set-PqOneDigitGrade $Path)
    }
    'AfterRelease' {
        . (Join-Path $PSScriptRoot '_release-prep.ps1')
        Remove-AfterReleaseHeaders -SpecsDir $PSCmdlet.GetUnresolvedProviderPathFromPSPath($SpecsDir) -ProjectRoot $ProjectRoot | Write-Output
    }
}
exit 0
