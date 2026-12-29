#requires -Version 7.0
<#
.SYNOPSIS
    Install or check the Antigravity sza plugin hooks.json from templates/agy-hooks.json.

.DESCRIPTION
    Single source of truth: templates/agy-hooks.json, validated statically against hooks/agy-hook.cjs
    using tools/lib/agy-hooks.ps1. Installs or checks <HomeDir>/.gemini/config/plugins/sza/hooks.json
    (or an explicit -TargetPath). Writes UTF-8 without BOM.

    Refuses to install a template whose PreToolUse matcher omits any tool name handled by agy-hook.cjs.
    Opt-in: deploy.ps1 also keeps an existing Antigravity plugin folder synced via Sync-AgyPluginManifest.

    Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract):
      0  target clean, updated, created, or dry-run completed
      1  template invalid against agy-hook.cjs, -Check found missing or drifted target, or write failed
      2  cannot verify (empty -HomeDir, missing template/dispatcher, invalid template JSON, or no parsed tools)
#>
[CmdletBinding()]
param(
    [switch] $Check,
    [switch] $DryRun,
    [string] $HomeDir = $HOME,
    [string] $TargetPath = '',
    [string] $TemplatePath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'templates/agy-hooks.json'),
    [string] $DispatcherPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'hooks/agy-hook.cjs')
)
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')
. (Join-Path $PSScriptRoot 'lib/agy-hooks.ps1')

if ([string]::IsNullOrWhiteSpace($TargetPath) -and [string]::IsNullOrWhiteSpace($HomeDir)) {
    Write-Error 'install-agy-hooks: -HomeDir is empty - cannot verify' -ErrorAction Continue
    exit 2
}
if (-not (Test-SzaFileDoPath -Path $TemplatePath -PathType Leaf)) {
    Write-Error "install-agy-hooks: template not found at '$TemplatePath' - cannot verify" -ErrorAction Continue
    exit 2
}
if (-not (Test-SzaFileDoPath -Path $DispatcherPath -PathType Leaf)) {
    Write-Error "install-agy-hooks: dispatcher not found at '$DispatcherPath' - cannot verify" -ErrorAction Continue
    exit 2
}

$templateRaw = Get-SzaFileDoText -Path $TemplatePath -PreserveEol
try {
    $null = $templateRaw | ConvertFrom-Json -ErrorAction Stop
}
catch {
    Write-Error "install-agy-hooks: template '$TemplatePath' is not valid JSON - cannot verify: $_" -ErrorAction Continue
    exit 2
}

$parsedTools = @(Get-SzaAgyHookToolNames -DispatcherPath $DispatcherPath)
if ($parsedTools.Count -eq 0) {
    Write-Error "install-agy-hooks: no pretool tool names found in '$DispatcherPath' - cannot verify" -ErrorAction Continue
    exit 2
}

$templateProblems = @(Test-SzaAgyHooksConfig -HooksJsonPath $TemplatePath -DispatcherPath $DispatcherPath)
if ($templateProblems.Count -gt 0) {
    foreach ($p in $templateProblems) {
        Write-Host "FAIL    template       $TemplatePath ($p)"
    }
    Write-Host "install-agy-hooks: REFUSED (template failed validation against agy-hook.cjs)"
    exit 1
}

$resolvedTarget = if (-not [string]::IsNullOrWhiteSpace($TargetPath)) {
    $TargetPath
} else {
    Join-Path $HomeDir '.gemini/config/plugins/sza/hooks.json'
}
$canonical = ($templateRaw -replace "`r`n", "`n").TrimEnd("`n") + "`n"
$changed = 0

if (-not (Test-SzaFileDoPath -Path $resolvedTarget -PathType Leaf)) {
    if ($Check) {
        Write-Host "DRIFT   agy-hooks      $resolvedTarget (missing file)"
        Write-Host "install-agy-hooks: DRIFT (1 target needs update)"
        exit 1
    }
    if ($DryRun) {
        Write-Host "CREATE  agy-hooks      $resolvedTarget (dry-run)"
        Write-Host "install-agy-hooks: OK (mode=dry-run changed=1)"
        exit 0
    }
    try {
        $parent = Split-Path -Parent $resolvedTarget
        if ($parent -and -not (Test-SzaFileDoPath -Path $parent -PathType Container)) {
            New-SzaFileDoDirectory -Path $parent -Permanent
        }
        Set-SzaFileDoText -Path $resolvedTarget -Content $canonical -Replace
        Write-Host "CREATED agy-hooks      $resolvedTarget"
        $changed = 1
    }
    catch {
        Write-Error "install-agy-hooks: failed writing '$resolvedTarget': $_" -ErrorAction Continue
        exit 1
    }
    Write-Host "install-agy-hooks: OK (mode=apply changed=$changed)"
    exit 0
}

$targetRaw = Get-SzaFileDoText -Path $resolvedTarget -PreserveEol
$eol = if ($targetRaw.Contains("`r`n")) { "`r`n" } else { "`n" }
$targetNorm = ($targetRaw -replace "`r`n", "`n").TrimEnd("`n") + "`n"
$targetProblems = @(Test-SzaAgyHooksConfig -HooksJsonPath $resolvedTarget -DispatcherPath $DispatcherPath)
$reasons = [Collections.Generic.List[string]]::new()
foreach ($p in $targetProblems) { $reasons.Add($p) }
if ($targetNorm -cne $canonical) {
    $reasons.Add('differs from template')
}

if ($reasons.Count -eq 0) {
    Write-Host "OK      agy-hooks      $resolvedTarget"
    $mode = if ($Check) { 'check' } elseif ($DryRun) { 'dry-run' } else { 'apply' }
    Write-Host "install-agy-hooks: OK (mode=$mode changed=0)"
    exit 0
}

$reasonText = $reasons -join '; '
if ($Check) {
    Write-Host "DRIFT   agy-hooks      $resolvedTarget ($reasonText)"
    Write-Host "install-agy-hooks: DRIFT (1 target needs update)"
    exit 1
}
if ($DryRun) {
    Write-Host "UPDATE  agy-hooks      $resolvedTarget ($reasonText, dry-run)"
    Write-Host "install-agy-hooks: OK (mode=dry-run changed=1)"
    exit 0
}
try {
    $outText = if ($eol -eq "`r`n") { $canonical -replace "`n", "`r`n" } else { $canonical }
    Set-SzaFileDoText -Path $resolvedTarget -Content $outText -Replace
    Write-Host "UPDATED agy-hooks      $resolvedTarget ($reasonText)"
    $changed = 1
}
catch {
    Write-Error "install-agy-hooks: failed writing '$resolvedTarget': $_" -ErrorAction Continue
    exit 1
}
Write-Host "install-agy-hooks: OK (mode=apply changed=$changed)"
exit 0
