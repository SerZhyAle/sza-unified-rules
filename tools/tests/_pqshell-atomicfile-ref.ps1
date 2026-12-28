#requires -Version 7.0
<#
.SYNOPSIS
    Shared test helper for loading the vendored Sza.AtomicFile assembly during fast pure-.NET Add-Type tests.
#>
Set-StrictMode -Version Latest

function Get-PqAtomicFileTestSupport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$RepoRoot
    )

    $version = '26.1227.1405'
    $nupkg = Join-Path $RepoRoot "tools\harness\portfolio\gui\packages\atomicfile\Sza.AtomicFile.$version.nupkg"
    if (-not (Test-Path -LiteralPath $nupkg -PathType Leaf)) {
        throw "Vendored Sza.AtomicFile package not found: $nupkg"
    }

    # Cache extracted reference DLL outside per-test scratch directories so LoadFrom locks never break cleanup.
    $refDir = Join-Path ([IO.Path]::GetTempPath()) "pqshell-atomicfile-$version-ref"
    $null = [IO.Directory]::CreateDirectory($refDir)
    $dllPath = Join-Path $refDir 'Sza.AtomicFile.dll'
    if (-not (Test-Path -LiteralPath $dllPath -PathType Leaf)) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $tmpDll = $dllPath + '.' + $PID + '.' + ([guid]::NewGuid().ToString('N').Substring(0, 8)) + '.tmp'
        $zip = [IO.Compression.ZipFile]::OpenRead($nupkg)
        try {
            $entry = $zip.GetEntry('lib/net10.0/Sza.AtomicFile.dll')
            if ($null -eq $entry) {
                throw "Missing lib/net10.0/Sza.AtomicFile.dll inside $nupkg"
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
        $_.GetName().Name -eq 'Sza.AtomicFile'
    } | Select-Object -First 1
    if ($null -eq $loaded) {
        $null = [System.Reflection.Assembly]::LoadFrom($dllPath)
    }

    return [pscustomobject]@{
        PackagePath  = $nupkg
        AssemblyPath = $dllPath
        ExtraRefs    = @($dllPath)
    }
}
