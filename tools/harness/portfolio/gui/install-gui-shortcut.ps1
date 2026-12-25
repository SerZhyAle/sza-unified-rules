#requires -Version 7.0
<#
.SYNOPSIS
    Install the single master "PQ Control Panel" desktop shortcut, and optionally clean up legacy shortcuts.

.DESCRIPTION
    Creates "PQ Control Panel.lnk" on the Desktop pointing to PQShell.exe in C:\GD\tc\SZA\_APP
    (or the local publish build if the deploy folder does not exist).
    With -SideBySide, creates "PQ Control Panel (Modern).lnk" pointing to PQShellModern.exe
    while leaving the legacy "PQ Control Panel.lnk" shortcut untouched.
    With -Modern (without -SideBySide), switches "PQ Control Panel.lnk" to PQShellModern.exe
    and also keeps a fallback "PQ Control Panel (Legacy).lnk" when PQShell.exe is present.
    With -CleanLegacy, removes the 13+ individual "PQ *.lnk" shortcuts that cluttered the desktop.

.PARAMETER Modern
    Target PQShellModern.exe instead of legacy PQShell.exe. Without -SideBySide, replaces
    "PQ Control Panel.lnk" and maintains "PQ Control Panel (Legacy).lnk" as fallback.

.PARAMETER SideBySide
    Create or remove "PQ Control Panel (Modern).lnk" pointing to PQShellModern.exe without
    modifying the legacy "PQ Control Panel.lnk" shortcut.

.PARAMETER CleanLegacy
    Also remove the old individual "PQ *.lnk" shortcuts from the Desktop.

.PARAMETER Remove
    Remove the selected shortcut.

.PARAMETER DryRun
    Print what would happen and write nothing.

.EXAMPLE
    pwsh -NoProfile -File tools/harness/portfolio/gui/install-gui-shortcut.ps1 -CleanLegacy
.EXAMPLE
    pwsh -NoProfile -File tools/harness/portfolio/gui/install-gui-shortcut.ps1 -SideBySide
.EXAMPLE
    pwsh -NoProfile -File tools/harness/portfolio/gui/install-gui-shortcut.ps1 -Modern
#>
[CmdletBinding()]
param(
    [switch]$Modern,
    [switch]$SideBySide,
    [switch]$CleanLegacy,
    [switch]$Remove,
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')

$desktop = [Environment]::GetFolderPath('Desktop')
if (-not $desktop -or -not (Test-SzaFileDoPath -Path $desktop -PathType Container -DotNet)) {
    Write-Error "No desktop directory found."
    exit 2
}

$deployRoot = if (-not [string]::IsNullOrWhiteSpace($env:SZA_DELIVERY_ROOT)) { [IO.Path]::GetFullPath($env:SZA_DELIVERY_ROOT) } else { 'C:\GD\tc\SZA\_APP' }
$legacyDeployExe = Join-Path $deployRoot 'PQShell.exe'
$legacyLocalExe = Join-Path $PSScriptRoot 'tmp\publish\PQShell.exe'
$legacyTargetExe = if (Test-SzaFileDoPath -Path $legacyDeployExe -PathType Leaf -DotNet) { $legacyDeployExe } else { $legacyLocalExe }

$modernDeployExe = Join-Path $deployRoot 'PQShellModern.exe'
$modernLocalExe = Join-Path $PSScriptRoot 'modern\tmp\publish\PQShellModern.exe'
$modernTargetExe = if (Test-SzaFileDoPath -Path $modernDeployExe -PathType Leaf -DotNet) { $modernDeployExe } else { $modernLocalExe }

$useModernTarget = ($Modern -or $SideBySide)
$targetExe = if ($useModernTarget) { $modernTargetExe } else { $legacyTargetExe }

$primaryShortcutPath = Join-Path $desktop 'PQ Control Panel.lnk'
$modernShortcutPath = Join-Path $desktop 'PQ Control Panel (Modern).lnk'
$legacyFallbackShortcutPath = Join-Path $desktop 'PQ Control Panel (Legacy).lnk'

$shortcutPath = if ($SideBySide) { $modernShortcutPath } else { $primaryShortcutPath }
$shortcutDescription = if ($SideBySide) {
    'PQ Control Panel (Modern) - Portfolio Queue Shell (.NET 10 WPF)'
}
elseif ($Modern) {
    'PQ Control Panel - Portfolio Queue Shell (.NET 10 WPF)'
}
else {
    'PQ Control Panel - Portfolio Queue Shell (VB.NET WinForms)'
}
$buildHint = if ($useModernTarget) { 'modern/build.ps1 publish' } else { 'build.ps1 publish' }

if ($Remove) {
    if (Test-SzaFileDoPath -Path $shortcutPath -PathType Leaf -DotNet) {
        if ($DryRun) {
            Write-Host "[dry-run] Would remove: $shortcutPath" -ForegroundColor Yellow
        }
        else {
            Remove-SzaFileDoItem -Path $shortcutPath -Permanent
            Write-Host "Removed: $shortcutPath" -ForegroundColor Green
        }
    }
}
else {
    if (-not (Test-SzaFileDoPath -Path $targetExe -PathType Leaf -DotNet)) {
        Write-Error "Target executable not found at $targetExe. Please run $buildHint first."
        exit 2
    }

    if ($DryRun) {
        Write-Host "[dry-run] Would create: $shortcutPath -> $targetExe" -ForegroundColor Yellow
    }
    else {
        $ws = New-Object -ComObject WScript.Shell
        $sc = $ws.CreateShortcut($shortcutPath)
        $sc.TargetPath = $targetExe
        $sc.WorkingDirectory = [IO.Path]::GetDirectoryName($targetExe)
        $sc.Description = $shortcutDescription
        $sc.Save()
        Write-Host "Created shortcut: $shortcutPath -> $targetExe" -ForegroundColor Green
    }

    if ($Modern -and -not $SideBySide -and (Test-SzaFileDoPath -Path $legacyTargetExe -PathType Leaf -DotNet)) {
        if ($DryRun) {
            Write-Host "[dry-run] Would create fallback: $legacyFallbackShortcutPath -> $legacyTargetExe" -ForegroundColor Yellow
        }
        else {
            $wsFallback = New-Object -ComObject WScript.Shell
            $scFallback = $wsFallback.CreateShortcut($legacyFallbackShortcutPath)
            $scFallback.TargetPath = $legacyTargetExe
            $scFallback.WorkingDirectory = [IO.Path]::GetDirectoryName($legacyTargetExe)
            $scFallback.Description = 'PQ Control Panel (Legacy) - Portfolio Queue Shell (VB.NET WinForms)'
            $scFallback.Save()
            Write-Host "Created fallback shortcut: $legacyFallbackShortcutPath -> $legacyTargetExe" -ForegroundColor Green
        }
    }
}

if ($CleanLegacy) {
    $preservedNames = @(
        'PQ Control Panel.lnk',
        'PQ Control Panel (Modern).lnk',
        'PQ Control Panel (Legacy).lnk'
    )
    Write-Host "Scanning for legacy PQ shortcuts on Desktop..." -ForegroundColor Cyan
    $legacyFiles = @(Get-SzaFileDoChildFiles -Path $desktop -Filter 'PQ *.lnk' | Where-Object { $preservedNames -notcontains $_.Name })
    foreach ($f in $legacyFiles) {
        if ($DryRun) {
            Write-Host "[dry-run] Would delete legacy shortcut: $($f.Name)" -ForegroundColor Yellow
        }
        else {
            Remove-SzaFileDoItem -Path $f.FullName -Permanent
            Write-Host "Removed legacy shortcut: $($f.Name)" -ForegroundColor Gray
        }
    }
}
