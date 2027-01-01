<#
.SYNOPSIS
    Build / clean / publish helper for the headless ticket store (pqtickets.exe).
.PARAMETER Task
    build (default) | clean | rebuild | publish
.PARAMETER Configuration
    Debug (default) | Release
.PARAMETER DryRun
    Print planned dotnet commands and resolved delivery path without invoking dotnet or copying files.
.EXAMPLE
    .\build.ps1 publish -Configuration Release
#>
[CmdletBinding()]
param(
    [ValidateSet('build', 'clean', 'rebuild', 'publish')]
    [string]$Task = 'build',

    [ValidateSet('Debug', 'Release')]
    [string]$Configuration = 'Debug',

    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\..\..\lib\filedo-cli.ps1')

$Project    = Join-Path $PSScriptRoot 'PQShell.Tickets.csproj'
$PublishDir = Join-Path $PSScriptRoot 'tmp\publish'
$DeployDir  = if (-not [string]::IsNullOrWhiteSpace($env:SZA_DELIVERY_ROOT)) {
    [IO.Path]::GetFullPath($env:SZA_DELIVERY_ROOT)
} else {
    'C:\GD\tc\SZA\_APP'
}
$ExeName = 'pqtickets.exe'

function Invoke-Dotnet {
    param([string[]]$DotnetArgs)
    Write-Host "> dotnet $($DotnetArgs -join ' ')" -ForegroundColor Cyan
    if ($DryRun) { return }
    & dotnet @DotnetArgs
    if ($LASTEXITCODE -ne 0) { throw "dotnet exited with code $LASTEXITCODE" }
}

switch ($Task) {
    'build'   { Invoke-Dotnet @('build', $Project, '-c', $Configuration) }
    'clean'   { Invoke-Dotnet @('clean', $Project, '-c', $Configuration) }
    'rebuild' {
        Invoke-Dotnet @('clean', $Project, '-c', $Configuration)
        Invoke-Dotnet @('build', $Project, '-c', $Configuration)
    }
    'publish' {
        Invoke-Dotnet @('publish', $Project, '-c', $Configuration, '-r', 'win-x64', '--self-contained', 'false', '-p:PublishSingleFile=true', '-o', $PublishDir)
        $target = Join-Path $DeployDir $ExeName
        if ($DryRun) {
            Write-Host "DryRun publish target -> $target" -ForegroundColor Cyan
            break
        }
        $exe = Get-SzaFileDoFileInfo -Path (Join-Path $PublishDir $ExeName)
        if (-not $exe) { throw "Publish reported success but $ExeName was not found in $PublishDir" }
        if (-not (Test-SzaFileDoPath -Path $DeployDir)) {
            Write-Host "No delivery folder $DeployDir; the build stays in $PublishDir" -ForegroundColor Yellow
            break
        }
        $previous = "$target.old"
        if (Test-SzaFileDoPath -Path $previous) { Remove-SzaFileDoItem -Path $previous -Permanent -IgnoreErrors }
        try {
            Copy-SzaFileDoItem -Source $exe.Path -Destination $target -Replace -Permanent
            Write-Host "Copied $ExeName -> $DeployDir" -ForegroundColor Green
        }
        catch {
            $copyError = $_
            if (-not (Test-SzaFileDoPath -Path $target)) { throw }
            try { Move-SzaFileDoItem -Source $target -Destination $previous -Replace -Permanent }
            catch { throw "$ExeName in $DeployDir is in use and cannot be renamed aside ($($copyError.Exception.Message))" }
            Copy-SzaFileDoItem -Source $exe.Path -Destination $target -Replace -Permanent
            Write-Host "$ExeName was running: copied the new build, the old one stays as $ExeName.old." -ForegroundColor Yellow
        }
    }
}

Write-Host "$Task ($Configuration) OK" -ForegroundColor Green
