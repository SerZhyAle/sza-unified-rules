#requires -Version 7.0
<#
.SYNOPSIS
    Portable Gradle build helper for PQ Control (standalone Android companion app).
.DESCRIPTION
    Thin wrapper around gradlew.bat for internal sideload-only builds and JVM unit tests.
    Refuses Play Store AAB packaging tasks (bundleRelease / publish).
.PARAMETER Task
    compile (default) | test | assemble-debug | clean | check
.PARAMETER DryRun
    Print the gradlew.bat command without executing Gradle.
.PARAMETER GradleArgs
    Extra arguments forwarded to gradlew.bat.
.EXAMPLE
    .\build.ps1 -Task compile -DryRun
.EXAMPLE
    .\build.ps1 -Task test
.EXAMPLE
    .\build.ps1 -Task assemble-debug
Exit codes:
  0  succeeded or dry-run printed
  1  Gradle exited non-zero
  2  wrapper missing or forbidden Play Store task requested
#>
[CmdletBinding()]
param(
    [ValidateSet('compile', 'test', 'assemble-debug', 'clean', 'check')]
    [string]$Task = 'compile',

    [switch]$DryRun,

    [string[]]$GradleArgs = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')

$wrapperPath = Join-Path $PSScriptRoot 'gradlew.bat'
if (-not (Test-SzaFileDoPath -Path $wrapperPath -PathType Leaf)) {
    Write-Error "Gradle wrapper not found: $wrapperPath" -ErrorAction Continue
    exit 2
}

foreach ($extra in $GradleArgs) {
    $lower = $extra.ToLowerInvariant()
    if ($lower -match 'bundlerelease|publish|^bundle$|:bundle$') {
        Write-Error "Refused argument '$extra': PQ Control is internal sideload-only (no Play Store bundles or publishing)." -ErrorAction Continue
        exit 2
    }
}

$mappedTasks = switch ($Task) {
    'compile'        { @(':app:compileDebugKotlin', ':app:processDebugResources') }
    'test'           { @(':app:testDebugUnitTest') }
    'assemble-debug' { @(':app:assembleDebug') }
    'clean'          { @(':app:clean') }
    'check'          { @(':app:compileDebugKotlin', ':app:testDebugUnitTest') }
}

$invokeArgs = @($mappedTasks) + @($GradleArgs)
$displayCmd = "gradlew.bat $($invokeArgs -join ' ')"

if ($DryRun) {
    Write-Output "DRYRUN: $displayCmd"
    exit 0
}

Write-Host "> $displayCmd" -ForegroundColor Cyan
$prevAndroidHome = $env:ANDROID_HOME
$setAndroidHome = $false
if ([string]::IsNullOrWhiteSpace($env:ANDROID_HOME) -and
    [string]::IsNullOrWhiteSpace($env:ANDROID_SDK_ROOT) -and
    -not (Test-SzaFileDoPath -Path (Join-Path $PSScriptRoot 'local.properties') -PathType Leaf)) {
    $sdkCandidates = @()
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $sdkCandidates += (Join-Path $env:LOCALAPPDATA 'Android\Sdk')
    }
    $sdkCandidates += 'C:\Android\Sdk'
    foreach ($candidate in $sdkCandidates) {
        if (Test-SzaFileDoPath -Path $candidate -PathType Container) {
            $env:ANDROID_HOME = $candidate
            $setAndroidHome = $true
            break
        }
    }
}
Push-Location -LiteralPath $PSScriptRoot
try {
    & $wrapperPath @invokeArgs
    $code = $LASTEXITCODE
}
finally {
    Pop-Location
    if ($setAndroidHome) {
        if ($null -eq $prevAndroidHome) {
            Remove-Item Env:ANDROID_HOME -ErrorAction SilentlyContinue
        } else {
            $env:ANDROID_HOME = $prevAndroidHome
        }
    }
}

if ($code -ne 0) {
    Write-Error "gradlew.bat exited with code $code" -ErrorAction Continue
    exit 1
}

Write-Host "$Task OK" -ForegroundColor Green
exit 0
