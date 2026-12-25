<#
.SYNOPSIS
    Build / run / clean / rebuild / restore / publish helper for PQShell.Modern (.NET 10 WPF).
.DESCRIPTION
    Thin wrapper over the dotnet CLI for building, running, and publishing the side-by-side
    modern PQShell desktop host (PQShellModern.exe).
.PARAMETER Task
    build (default) | run | clean | rebuild | restore | publish
.PARAMETER Configuration
    Debug (default) | Release
.PARAMETER DryRun
    Print planned dotnet commands and resolved delivery path without invoking dotnet or copying files.
.EXAMPLE
    .\build.ps1
.EXAMPLE
    .\build.ps1 publish -Configuration Release -DryRun
#>
[CmdletBinding()]
param(
    [ValidateSet('build', 'run', 'clean', 'rebuild', 'restore', 'publish')]
    [string]$Task = 'build',

    [ValidateSet('Debug', 'Release')]
    [string]$Configuration = 'Debug',

    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\..\..\lib\filedo-cli.ps1')

$ScriptRoot = $PSScriptRoot
$Project    = Join-Path $ScriptRoot 'PQShell.Modern.csproj'
$PublishDir = Join-Path $ScriptRoot 'tmp\publish'
$DeployDir  = if (-not [string]::IsNullOrWhiteSpace($env:SZA_DELIVERY_ROOT)) {
    [IO.Path]::GetFullPath($env:SZA_DELIVERY_ROOT)
} else {
    'C:\GD\tc\SZA\_APP'
}
$ExeName = 'PQShellModern.exe'

function Invoke-Dotnet {
    param([string[]]$DotnetArgs)
    Write-Host "> dotnet $($DotnetArgs -join ' ')" -ForegroundColor Cyan
    if ($DryRun) { return }
    & dotnet @DotnetArgs
    if ($LASTEXITCODE -ne 0) {
        throw "dotnet exited with code $LASTEXITCODE"
    }
}

switch ($Task) {
    'restore' {
        Invoke-Dotnet @('restore', $Project)
    }
    'build' {
        Invoke-Dotnet @('build', $Project, '-c', $Configuration)
    }
    'rebuild' {
        Invoke-Dotnet @('clean', $Project, '-c', $Configuration)
        Invoke-Dotnet @('build', $Project, '-c', $Configuration)
    }
    'clean' {
        Invoke-Dotnet @('clean', $Project, '-c', $Configuration)
    }
    'run' {
        Invoke-Dotnet @('run', '--project', $Project, '-c', $Configuration)
    }
    'publish' {
        Invoke-Dotnet @(
            'publish', $Project,
            '-c', $Configuration,
            '-r', 'win-x64',
            '--self-contained', 'false',
            '-p:PublishSingleFile=true',
            '-o', $PublishDir
        )
        $target = Join-Path $DeployDir $ExeName
        if ($DryRun) {
            Write-Host "DryRun publish target -> $target" -ForegroundColor Cyan
            break
        }
        Write-Host "Published to $PublishDir" -ForegroundColor Green

        $exe = Get-SzaFileDoFileInfo -Path (Join-Path $PublishDir $ExeName)
        if (-not $exe) {
            throw "Publish reported success but $ExeName was not found in $PublishDir"
        }
        if (Test-SzaFileDoPath -Path $DeployDir) {
            $legacyExe = Join-Path $DeployDir 'PQShell.exe'
            $hasLegacy = Test-SzaFileDoPath -Path $legacyExe
            $previous = "$target.old"
            if (Test-SzaFileDoPath -Path $previous) {
                Remove-SzaFileDoItem -Path $previous -Permanent -IgnoreErrors
            }
            try {
                Copy-SzaFileDoItem -Source $exe.Path -Destination $target -Replace -Permanent
                Write-Host "Copied $ExeName -> $DeployDir" -ForegroundColor Green
            }
            catch {
                $copyError = $_
                if (-not (Test-SzaFileDoPath -Path $target)) { throw }
                try { Move-SzaFileDoItem -Source $target -Destination $previous -Replace -Permanent }
                catch { throw "$ExeName in $DeployDir is in use and cannot be renamed aside: close the panel and publish again ($($copyError.Exception.Message))" }
                Copy-SzaFileDoItem -Source $exe.Path -Destination $target -Replace -Permanent
                Write-Host "$ExeName was running: copied the new build, the old one stays as $ExeName.old. Restart the panel to pick it up." -ForegroundColor Yellow
            }
            if ($hasLegacy) {
                Write-Host "Preserved legacy PQShell.exe side by side in $DeployDir" -ForegroundColor Cyan
            }
        }
    }
}

Write-Host "$Task ($Configuration) OK" -ForegroundColor Green
