<#
.SYNOPSIS
    Build / run / clean / publish helper for PQShell (.NET 8 WinForms, VB.NET).
.DESCRIPTION
    Thin wrapper over the dotnet CLI for building, running, and publishing the PQShell
    portfolio control panel.
.PARAMETER Task
    build (default) | run | clean | rebuild | restore | publish
.PARAMETER Configuration
    Debug (default) | Release
.EXAMPLE
    .\build.ps1
.EXAMPLE
    .\build.ps1 run
.EXAMPLE
    .\build.ps1 publish -Configuration Release
#>
[CmdletBinding()]
param(
    [ValidateSet('build', 'run', 'clean', 'rebuild', 'restore', 'publish')]
    [string]$Task = 'build',

    [ValidateSet('Debug', 'Release')]
    [string]$Configuration = 'Debug'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')

$ScriptRoot = $PSScriptRoot
$Solution   = Join-Path $ScriptRoot 'PQShell.slnx'
$Project    = Join-Path $ScriptRoot 'src\PQShell.vbproj'
$PublishDir = Join-Path $ScriptRoot 'tmp\publish'
$DeployDir  = if (-not [string]::IsNullOrWhiteSpace($env:SZA_DELIVERY_ROOT)) { [IO.Path]::GetFullPath($env:SZA_DELIVERY_ROOT) } else { 'C:\GD\tc\SZA\_APP' }

function Invoke-Dotnet {
    param([string[]]$DotnetArgs)
    Write-Host "> dotnet $($DotnetArgs -join ' ')" -ForegroundColor Cyan
    & dotnet @DotnetArgs
    if ($LASTEXITCODE -ne 0) {
        throw "dotnet exited with code $LASTEXITCODE"
    }
}

switch ($Task) {
    'restore' {
        Invoke-Dotnet @('restore', $Solution)
    }
    'build' {
        Invoke-Dotnet @('build', $Solution, '-c', $Configuration)
    }
    'rebuild' {
        Invoke-Dotnet @('clean', $Solution, '-c', $Configuration)
        Invoke-Dotnet @('build', $Solution, '-c', $Configuration)
    }
    'clean' {
        Invoke-Dotnet @('clean', $Solution, '-c', $Configuration)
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
        Write-Host "Published to $PublishDir" -ForegroundColor Green

        $exe = Get-SzaFileDoFileInfo -Path (Join-Path $PublishDir 'PQShell.exe')
        if (-not $exe) {
            throw "Publish reported success but PQShell.exe was not found in $PublishDir"
        }
        if (Test-SzaFileDoPath -Path $DeployDir) {
            $target = Join-Path $DeployDir 'PQShell.exe'
            $previous = "$target.old"
            # A running exe cannot be overwritten but can be renamed: the open panel keeps running from the renamed
            # file and the next launch gets the new one.
            if (Test-SzaFileDoPath -Path $previous) { Remove-SzaFileDoItem -Path $previous -Permanent -IgnoreErrors }
            try {
                Copy-SzaFileDoItem -Source $exe.Path -Destination $target -Replace -Permanent
                Write-Host "Copied PQShell.exe -> $DeployDir" -ForegroundColor Green
            }
            catch {
                $copyError = $_
                if (-not (Test-SzaFileDoPath -Path $target)) { throw }
                try { Move-SzaFileDoItem -Source $target -Destination $previous -Replace -Permanent }
                catch { throw "PQShell.exe in $DeployDir is in use and cannot be renamed aside: close the panel and publish again ($($copyError.Exception.Message))" }
                Copy-SzaFileDoItem -Source $exe.Path -Destination $target -Replace -Permanent
                Write-Host "PQShell.exe was running: copied the new build, the old one stays as PQShell.exe.old. Restart the panel to pick it up." -ForegroundColor Yellow
            }
        }
    }
}

Write-Host "$Task ($Configuration) OK" -ForegroundColor Green
