#requires -Version 7.0
<#
.SYNOPSIS
    Shared test helper for reading the pinned vendored Sza.UiKit package metadata, uikit-tokens.json,
    and embedded KitGlyphPack.Default glyph IDs during fast PQShell.Modern test suites.
#>
Set-StrictMode -Version Latest

function Get-PqUiKitTestSupport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$RepoRoot
    )

    $version = '26.1227.1748'
    $sha256 = '884c04dc8cf75dea1cc09f8909ac5fa8aba701fa44ad4faba248ae5fb9797442'
    $nupkg = Join-Path $RepoRoot "tools\harness\portfolio\gui\modern\packages\uikit\Sza.UiKit.$version.nupkg"
    if (-not (Test-Path -LiteralPath $nupkg -PathType Leaf)) {
        throw "Vendored Sza.UiKit package not found: $nupkg"
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $tokensObj = $null
    $embeddedGlyphIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)

    $zip = [IO.Compression.ZipFile]::OpenRead($nupkg)
    try {
        $tokEntry = $zip.GetEntry('content/uikit-tokens.json')
        if ($null -eq $tokEntry) {
            throw "Missing content/uikit-tokens.json inside $nupkg"
        }
        $sr = [IO.StreamReader]::new($tokEntry.Open())
        try {
            $tokensObj = $sr.ReadToEnd() | ConvertFrom-Json
        }
        finally {
            $sr.Dispose()
        }

        $dllEntry = $zip.GetEntry('lib/net10.0-windows7.0/Sza.UiKit.dll')
        if ($null -eq $dllEntry) {
            throw "Missing lib/net10.0-windows7.0/Sza.UiKit.dll inside $nupkg"
        }
        $dllMs = [IO.MemoryStream]::new()
        $dllStream = $dllEntry.Open()
        try {
            $dllStream.CopyTo($dllMs)
        }
        finally {
            $dllStream.Dispose()
        }
        $dllBytes = $dllMs.ToArray()
        $dllMs.Dispose()

        # Extract embedded Sza.UiKit.uikit-glyphs.json JSON payload directly from the DLL bytes
        # without loading WPF PresentationFramework into headless test processes.
        $utf8 = [Text.Encoding]::UTF8
        $marker = $utf8.GetBytes('"iconSetVersion"')
        $markerPos = -1
        for ($i = 0; $i -le ($dllBytes.Length - $marker.Length); $i++) {
            $match = $true
            for ($j = 0; $j -lt $marker.Length; $j++) {
                if ($dllBytes[$i + $j] -ne $marker[$j]) { $match = $false; break }
            }
            if ($match) { $markerPos = $i; break }
        }
        if ($markerPos -lt 0) {
            throw "Missing embedded uikit-glyphs.json payload inside Sza.UiKit.dll"
        }
        $jsonStart = $markerPos
        while ($jsonStart -gt 0 -and $dllBytes[$jsonStart] -ne 0x7B) { $jsonStart-- }
        $depth = 0
        $inStr = $false
        $esc = $false
        $jsonEnd = -1
        for ($i = $jsonStart; $i -lt $dllBytes.Length; $i++) {
            $b = $dllBytes[$i]
            if ($inStr) {
                if ($esc) { $esc = $false }
                elseif ($b -eq 0x5C) { $esc = $true }
                elseif ($b -eq 0x22) { $inStr = $false }
            }
            else {
                if ($b -eq 0x22) { $inStr = $true }
                elseif ($b -eq 0x7B) { $depth++ }
                elseif ($b -eq 0x7D) {
                    $depth--
                    if ($depth -eq 0) { $jsonEnd = $i; break }
                }
            }
        }
        if ($jsonEnd -le $jsonStart) {
            throw "Could not parse embedded uikit-glyphs.json JSON bounds inside Sza.UiKit.dll"
        }
        $glyphsJson = $utf8.GetString($dllBytes, $jsonStart, ($jsonEnd - $jsonStart + 1))
        $glyphsObj = $glyphsJson | ConvertFrom-Json
        foreach ($prop in $glyphsObj.glyphs.PSObject.Properties) {
            $null = $embeddedGlyphIds.Add($prop.Name)
        }
    }
    finally {
        $zip.Dispose()
    }

    return [pscustomobject]@{
        Version          = $version
        Sha256           = $sha256
        PackagePath      = $nupkg
        Tokens           = $tokensObj
        EmbeddedGlyphIds = $embeddedGlyphIds
    }
}

function Test-PqGlyphAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$GlyphId,
        [Parameter(Mandatory)][string]$PqKitGlyphsText,
        [Parameter(Mandatory)]$UiKitSupport
    )

    if ($PqKitGlyphsText -match "\[`"$([regex]::Escape($GlyphId))`"\]") {
        return $true
    }
    return $UiKitSupport.EmbeddedGlyphIds.Contains($GlyphId)
}
