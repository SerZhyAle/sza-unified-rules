#requires -Version 7.0
<#
.SYNOPSIS
    Narrows a probe scan to the files that mention a ticket id, asking FileDO once.

.DESCRIPTION
    A probe scan reads each source file in its own FileDO process. On a tree of thousands of files
    that takes minutes, while almost none of them mentions the ticket. One `filedo find-text` over
    the source roots names the files that do, and only those are read.

    The filter may only drop a file the scan would have rejected anyway. Whenever FileDO is missing,
    refuses, or did not search everything, every file is returned and the scan reads them all.
#>

if (-not (Test-Path -LiteralPath 'Function:\Set-SzaFileDoFileTime')) {
    . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')
}
Set-StrictMode -Version Latest

function Select-SzaProbeCandidateFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]] $Files,
        [Parameter(Mandatory)][string[]] $Id,
        [Parameter(Mandatory)][string[]] $SourceRoots,
        [switch] $IgnoreCase
    )
    if ($Files.Count -eq 0) { return @() }
    $rootFlags = if ($SourceRoots.Count -gt 0) { @(Test-SzaFileDoPaths -Path $SourceRoots) } else { @() }
    $roots = @(for ($ri = 0; $ri -lt $SourceRoots.Count; $ri++) { if ($rootFlags[$ri]) { ConvertTo-SzaFileDoFullPath $SourceRoots[$ri] } })
    if ($roots.Count -eq 0 -or -not (Test-SzaFileDoCliOperation 'find-text')) { return $Files }

    $argsList = [System.Collections.Generic.List[string]]::new()
    $argsList.Add('find-text')
    foreach ($root in $roots) { $argsList.Add($root) }
    foreach ($oneId in $Id) { $argsList.Add('--pattern'); $argsList.Add($oneId) }
    foreach ($extension in @($Files | ForEach-Object { $_.Extension.ToLowerInvariant() } | Select-Object -Unique)) {
        $argsList.Add('--name'); $argsList.Add("*$extension")
    }
    foreach ($skipped in 'build', '.gradle', '.kotlin') { $argsList.Add('--exclude-dir'); $argsList.Add($skipped) }
    $argsList.Add('--files-only')
    if ($IgnoreCase) { $argsList.Add('--ignore-case') }

    $res = Invoke-SzaFileDoJson -Operation 'find-text' -Arguments $argsList.ToArray() -AllowExitCodes @(0)
    if (-not ($res.Available -and $res.Ok -and $res.ExitCode -eq 0 -and $res.Json)) { return $Files }
    $numbers = $res.Json.numbers
    foreach ($name in 'skippedBinary', 'skippedEncoding', 'skippedTooLarge', 'unreadableCount') {
        if (-not $numbers.PSObject.Properties[$name] -or [int]$numbers.$name -ne 0) { return $Files }
    }
    $data = $res.Json.data
    foreach ($name in 'incomplete', 'truncated') {
        if ($data.PSObject.Properties[$name] -and [bool]$data.$name) { return $Files }
    }
    if ($data.PSObject.Properties['results'] -and @($data.results | Where-Object { $_ -and $_.PSObject.Properties['truncated'] -and $_.truncated }).Count -gt 0) {
        return $Files
    }

    $matched = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    if ($data.PSObject.Properties['files']) {
        foreach ($path in @($data.files)) { if ($path) { [void]$matched.Add([string]$path) } }
    }
    # A count that the list does not back means the answer was not read as intended.
    if (-not $numbers.PSObject.Properties['matchedFiles'] -or [int]$numbers.matchedFiles -ne $matched.Count) { return $Files }
    return @($Files | Where-Object { $matched.Contains($_.FullName) })
}
