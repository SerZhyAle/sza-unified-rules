<#
.SYNOPSIS
    Build PqStop.exe, the emergency window over the pq workers, with the C# compiler that ships with Windows.
.PARAMETER Task
    build (default) - compile into -OutDir
    publish         - compile into the delivery folder (SZA_DELIVERY_ROOT, default C:\GD\tc\SZA\_APP)
    autostart       - publish, then start it hidden in the tray at every logon of this user
.PARAMETER OutDir
    Output folder of the build task; default tmp\ next to this script.
#>
[CmdletBinding()]
param(
    [ValidateSet('build', 'publish', 'autostart')]
    [string]$Task = 'build',
    [string]$OutDir = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not [IO.File]::Exists($csc)) { throw "C# compiler not found: $csc" }

if ($Task -ne 'build') {
    $OutDir = if (-not [string]::IsNullOrWhiteSpace($env:SZA_DELIVERY_ROOT)) { [IO.Path]::GetFullPath($env:SZA_DELIVERY_ROOT) } else { 'C:\GD\tc\SZA\_APP' }
}
elseif (-not $OutDir) { $OutDir = Join-Path $PSScriptRoot 'tmp' }
$null = [IO.Directory]::CreateDirectory($OutDir)
$exe = Join-Path $OutDir 'PqStop.exe'

& $csc /nologo /target:winexe /platform:x64 /optimize+ /warnaserror+ "/out:$exe" `
    /reference:System.dll /reference:System.Drawing.dll /reference:System.Windows.Forms.dll /reference:System.Web.Extensions.dll `
    (Join-Path $PSScriptRoot 'PqStop.cs')
if ($LASTEXITCODE -ne 0) { throw "csc exited with code $LASTEXITCODE" }

if ($Task -eq 'autostart') {
    $link = Join-Path ([Environment]::GetFolderPath('Startup')) 'PQ Stop.lnk'
    $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
    $shortcut.TargetPath = $exe
    $shortcut.Arguments = '--tray'
    $shortcut.Save()
    Write-Host "Autostart: $link"
}
Write-Host "$Task OK: $exe"
