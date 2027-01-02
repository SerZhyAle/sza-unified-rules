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
    AfterRelease (-SpecsDir [-ProjectRoot]; removes `**Stage:** after-release` and prints each changed file),
    Agent (-Path -Line; inserts or replaces `**Agent:**` within the first 40 lines and prints True when it wrote, else False).

.EXIT CODES
    0 - done. 1 - the write failed.
#>
[CmdletBinding()]
param(
    [ValidateSet('Complexity', 'GradeDigit', 'AfterRelease', 'Agent')][string] $Kind,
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
    'Agent' {
        . (Join-Path $PSScriptRoot 'lib\complexity-grade.ps1')
        . (Join-Path $PSScriptRoot '..\lib\ticket-header-line.ps1')
        if (-not $Path -or -not (Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) {
            throw "header-line: target spec '$Path' does not exist"
        }
        if ([string]::IsNullOrWhiteSpace($Line) -or $Line -match '[\r\n]' -or $Line -cnotmatch '^\*\*Agent:\*\*[ \t]*\S') {
            throw "header-line: invalid -Line '$Line' for -Kind Agent"
        }
        $asked = Invoke-SzaProgramHeaderLine -Root (Get-SzaHeaderLineRoot $Path) -Change @{ Kind = 'Agent'; Path = $Path; Line = $Line }
        if ($null -ne $asked -and $asked.lines.Count -eq 1) {
            Write-Output $asked.lines[0]
            break
        }
        $bytes = Read-SzaFileDoBytes -Path $Path
        $bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        $skip = if ($bom) { 3 } else { 0 }
        $wrote = $false
        $text = $null
        try { $text = [Text.UTF8Encoding]::new($false, $true).GetString($bytes, $skip, $bytes.Length - $skip) } catch { $text = $null }
        if ($null -ne $text) {
            $res = Set-SzaAgentLineInText -Text $text -Line $Line
            if ($res.changed) {
                $tmp = "$Path.agent.tmp"
                if ($bom) { Set-SzaFileDoText -Path $tmp -Content $res.text -Bom -Replace }
                else { Set-SzaFileDoText -Path $tmp -Content $res.text -Replace }
                Move-SzaFileDoReplace -Source $tmp -Destination $Path
                $wrote = $true
            }
        }
        Write-Output ("$wrote")
    }
}
$global:LASTEXITCODE = 0
