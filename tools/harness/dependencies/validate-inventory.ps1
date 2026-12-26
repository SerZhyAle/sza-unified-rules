#requires -Version 7.5
<#
.SYNOPSIS
    Validate dependency-library inventories and research records against DEPENDENCY-LIBRARY schema "1".

.DESCRIPTION
    -Path <file> checks one file; -All checks every projects/*.json and research/*.json under -LibraryRoot.
    A file under a "research" folder, or one carrying a "license" key, is judged as a research record; every other
    file as a project inventory. Under "projects" the projectKey must equal the file name; under "research" the file
    name must equal the safe key of the componentId.

.PARAMETER Path
    One file to check.

.PARAMETER All
    Check every inventory and research file of the library.

.PARAMETER LibraryRoot
    The library folder. Default: dependency-library under SZA_CONTRACTS_ROOT, else under the shared catalog root.

Exit codes:
  0  every checked file is valid
  1  at least one validation error (each printed as <file>: <message>)
  2  bad arguments or an unreadable path
#>
[CmdletBinding()]
param(
    [string] $Path,
    [switch] $All,
    [string] $LibraryRoot
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lib.ps1')

if (-not $Path -and -not $All) { Write-Host 'validate-inventory: give -Path <file> or -All'; exit 2 }
$LibraryRoot = Resolve-DlLibraryRoot $LibraryRoot
$files = [System.Collections.Generic.List[string]]::new()
if ($Path) {
    if (-not (Test-SzaFileDoPath -Path $Path -PathType Leaf)) { Write-Host "validate-inventory: file not found: $Path"; exit 2 }
    $files.Add((Resolve-Path -LiteralPath $Path).Path)
}
if ($All) {
    if (-not (Test-SzaFileDoPath -Path $LibraryRoot -PathType Container)) { Write-Host "validate-inventory: library not found: $LibraryRoot"; exit 2 }
    foreach ($sub in 'projects', 'research') {
        $dir = Join-Path $LibraryRoot $sub
        if (Test-SzaFileDoPath -Path $dir -PathType Container) {
            foreach ($f in (@(Get-SzaFileDoChildFiles -Path $dir -Filter '*.json' | ForEach-Object { $_.FullName }) | Sort-Object)) { $files.Add($f) }
        }
    }
}

$bad = 0
foreach ($f in $files) {
    $name = [IO.Path]::GetFileNameWithoutExtension($f)
    $folder = Split-Path -Leaf (Split-Path -Parent $f)
    try { $obj = Read-DlJson $f }
    catch { Write-Host "${f}: not valid JSON: $($_.Exception.Message)"; $bad++; continue }
    $isResearch = ($folder -eq 'research') -or ((Test-DlHas $obj 'license') -and $folder -ne 'projects')
    if ($isResearch) {
        $errs = Test-DlResearch $obj $name
        if ($folder -eq 'research' -and (Test-DlHas $obj 'componentId') -and $obj.componentId -is [string] -and (Get-DlSafeKey $obj.componentId) -cne $name) {
            $errs.Add("$name`: file name differs from the safe key '$(Get-DlSafeKey $obj.componentId)'")
        }
    }
    else {
        $errs = Test-DlProject $obj $name $(if ($folder -eq 'projects') { $name } else { '' })
    }
    foreach ($e in $errs) { Write-Host "${f}: $e" }
    if ($errs.Count -gt 0) { $bad++ } else { Write-Host "OK    $f" }
}
if ($bad -gt 0) { Write-Host "validate-inventory: $bad of $($files.Count) file(s) invalid"; exit 1 }
Write-Host "validate-inventory: $($files.Count) file(s) valid"
exit 0
