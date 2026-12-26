#requires -Version 7.0
<#
.SYNOPSIS
    Shared test helper for loading the vendored Sza.FileEngineKit assembly and
    PQShell.Modern PqFileEngineBridge source during fast pure-.NET Add-Type tests.
#>
Set-StrictMode -Version Latest

function Get-PqFileEngineTestSupport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$RepoRoot,
        [string]$ScratchDir = ''
    )

    $null = $ScratchDir
    $nupkg = Join-Path $RepoRoot 'tools\harness\portfolio\gui\packages\fileenginekit\Sza.FileEngineKit.0.1.0.nupkg'
    $bridge = Join-Path $RepoRoot 'tools\harness\portfolio\gui\modern\Engine\PqFileEngineBridge.cs'
    if (-not (Test-Path -LiteralPath $nupkg -PathType Leaf)) {
        throw "Vendored Sza.FileEngineKit package not found: $nupkg"
    }
    if (-not (Test-Path -LiteralPath $bridge -PathType Leaf)) {
        throw "Missing PqFileEngineBridge.cs: $bridge"
    }

    # Cache extracted reference DLL outside per-test scratch directories so LoadFrom locks never break cleanup.
    $refDir = Join-Path ([IO.Path]::GetTempPath()) 'pqshell-fileenginekit-0.1.0-ref'
    $null = [IO.Directory]::CreateDirectory($refDir)
    $dllPath = Join-Path $refDir 'Sza.FileEngineKit.dll'
    if (-not (Test-Path -LiteralPath $dllPath -PathType Leaf)) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $tmpDll = $dllPath + '.' + $PID + '.' + ([guid]::NewGuid().ToString('N').Substring(0, 8)) + '.tmp'
        $zip = [IO.Compression.ZipFile]::OpenRead($nupkg)
        try {
            $entry = $zip.GetEntry('lib/net10.0-windows7.0/Sza.FileEngineKit.dll')
            if ($null -eq $entry) {
                throw "Missing lib/net10.0-windows7.0/Sza.FileEngineKit.dll inside $nupkg"
            }
            $srcStream = $entry.Open()
            try {
                $dstStream = [IO.File]::Create($tmpDll)
                try {
                    $srcStream.CopyTo($dstStream)
                }
                finally {
                    $dstStream.Dispose()
                }
            }
            finally {
                $srcStream.Dispose()
            }
        }
        finally {
            $zip.Dispose()
        }
        try {
            if (-not (Test-Path -LiteralPath $dllPath -PathType Leaf)) {
                [IO.File]::Move($tmpDll, $dllPath)
            }
            else {
                [IO.File]::Delete($tmpDll)
            }
        }
        catch {
            if (Test-Path -LiteralPath $tmpDll -PathType Leaf) {
                Remove-Item -LiteralPath $tmpDll -Force -ErrorAction SilentlyContinue
            }
            if (-not (Test-Path -LiteralPath $dllPath -PathType Leaf)) { throw }
        }
    }

    $loaded = [AppDomain]::CurrentDomain.GetAssemblies() | Where-Object {
        $_.GetName().Name -eq 'Sza.FileEngineKit'
    } | Select-Object -First 1
    if ($null -eq $loaded) {
        $null = [System.Reflection.Assembly]::LoadFrom($dllPath)
    }

    return [pscustomobject]@{
        BridgeSourcePath = $bridge
        AssemblyPath     = $dllPath
        ExtraRefs        = @(
            $dllPath,
            'System.Diagnostics.Process',
            'System.Diagnostics.TraceSource',
            'System.ComponentModel.Primitives',
            'System.Runtime.InteropServices',
            'Microsoft.Win32.Registry'
        )
    }
}
