<#
.SYNOPSIS
    One-shot move of open specification files and the portfolio registry to the 0-100 grade
    (TASK-FLOW 0.71 section 47 item F step 3).

.DESCRIPTION
    Every repository of the registry: in each ticket-named specification file directly in paths.specsDir and in the
    ticket folders there (the archive directory is left alone), a one-digit **Complexity:** grade d in the first 40
    lines becomes d*10+5 in two digits. Only that digit is replaced, byte for byte, so the encoding, the byte-order
    mark, the line ends, `pinned` and the reason stay, and the file's write time is restored (an idle hold or a
    quarantine reads it).

    The registry: routes[].max becomes max*10+9 (9 as 100), escalateBy becomes escalateBy*10 and gradeScale is set
    to 100. A registry that already holds gradeScale is left alone, so a second run changes nothing.

    Run it only when every dispatcher runs the 0-100 reader and the installed plugin carries it: a reader of the old
    scale refuses a registry with a route ceiling above 9.

.PARAMETER WhatIf
    List every change and write nothing.

.PARAMETER RegistryPath
    The registry file. Default: repos.json of the portfolio root.

.PARAMETER Help
    Print this text.

.EXAMPLE
    pwsh -NoProfile -File tools/harness/portfolio/migrate-grade-scale.ps1 -WhatIf

.EXIT CODES
    0 - every change was made, or listed under -WhatIf.
    1 - something was skipped (a missing repository, a file that changed underneath or could not be written) or the
        registry could not be written.
    2 - no registry, or the registry is invalid; nothing was touched.
#>
[CmdletBinding()]
param(
    [switch] $WhatIf,
    [string] $RegistryPath,
    [switch] $Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

$ErrorActionPreference = 'Stop'
$lib = Join-Path $PSScriptRoot 'lib'
foreach ($f in 'paths', 'registry', 'queue-file') { . (Join-Path $lib "$f.ps1") }
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1') }
if (-not $RegistryPath) { $RegistryPath = Get-PqPath -Kind registry }

$read = Read-PqRegistry -Path $RegistryPath
if (-not $read.ok) {
    $first = @($read.errors)[0]
    [Console]::Error.WriteLine("migrate-grade-scale: $($first.name) at $($first.where) - $($first.message)")
    exit 2
}
$document = $read.document

# A project prefix may hold a digit (EPUB2H-0001); a template or a queue file has no number.
$ticketName = '^[A-Za-z][A-Za-z0-9]*-?\d+(_|$)'
$latin1 = [Text.Encoding]::Latin1
$skipped = [Collections.Generic.List[string]]::new()

function Get-OpenSpecFile([string]$RepoPath) {
    $repoProfile = Read-PqRepoProfile $RepoPath
    $specs = (Get-PqRepoProfilePath -RepoPath $RepoPath -Key 'specsDir' -Profile $repoProfile).TrimEnd('\', '/')
    if (-not (Test-SzaFileDoPath -Path $specs -PathType Container -DotNet)) { return }
    $archive = (Get-PqRepoProfilePath -RepoPath $RepoPath -Key 'specArchiveDir' -Profile $repoProfile).TrimEnd('\', '/')
    foreach ($file in (Get-SzaFileDoChildFiles -Path $specs -Filter '*.md' -IncludeHidden | ForEach-Object { $_.FullName })) {
        if ([IO.Path]::GetFileNameWithoutExtension($file) -match $ticketName) { $file }
    }
    $queries = @(foreach ($dir in (Get-SzaFileDoChildDirectories -Path $specs -IncludeHidden)) {
            if ($dir -ieq $archive -or (Split-Path -Leaf $dir) -notmatch $ticketName) { continue }
            @{ Path = $dir; Filter = '*.md'; IncludeHidden = $true }
        })
    $found = Get-SzaFileDoListingSet -Query $queries
    foreach ($files in $found) { foreach ($file in $files) { $file.FullName } }
}

# The byte offset and value of a one-digit grade in the first 40 lines, or $null. Latin-1 maps one byte to one
# character, so an index in the decoded line is an offset in the file whatever the file's own encoding.
function Find-OneDigitGrade([byte[]]$Bytes) {
    $start = 0
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) { $start = 3 }
    for ($line = 0; $line -lt 40 -and $start -lt $Bytes.Length; $line++) {
        $end = [Array]::IndexOf($Bytes, [byte]10, $start)
        if ($end -lt 0) { $end = $Bytes.Length }
        $text = $latin1.GetString($Bytes, $start, $end - $start)
        if ($text -cmatch '^\*\*Complexity:\*\*') {
            $m = [regex]::Match($text, '^\*\*Complexity:\*\*[ \t]*(?<n>[0-9])(?=(?:[ \t]+pinned)?(?:[ \t]+-(?:[ \t].*)?)?[ \t]*\r?$)', 'IgnoreCase')
            if (-not $m.Success) { return $null }
            return @{ offset = $start + $m.Groups['n'].Index; digit = [int]$m.Groups['n'].Value }
        }
        $start = $end + 1
    }
    return $null
}

$fileCount = 0
foreach ($repo in @(Get-PqValue $document 'repos' @())) {
    $key = [string](Get-PqValue $repo 'key' '')
    $root = [string](Get-PqValue $repo 'path' '')
    if (-not [IO.Directory]::Exists($root)) { $skipped.Add("${key}: no directory at $root"); continue } # native-guard: per-item loop, the wrapper costs about 21 ms per call
    foreach ($file in @(Get-OpenSpecFile $root)) {
        $relative = [IO.Path]::GetRelativePath($root, $file).Replace('\', '/')
        try {
            $stamp = Get-SzaFileDoLastWriteTimeUtc $file
            $bytes = Read-SzaFileDoBytes -Path $file
            $hit = Find-OneDigitGrade $bytes
            if ($null -eq $hit) { continue }
            $grade = '{0:d2}' -f ($hit.digit * 10 + 5)
            if (-not $WhatIf) {
                $new = [byte[]]::new($bytes.Length + 1)
                [Array]::Copy($bytes, 0, $new, 0, $hit.offset)
                [Array]::Copy([Text.Encoding]::ASCII.GetBytes($grade), 0, $new, $hit.offset, 2)
                [Array]::Copy($bytes, $hit.offset + 1, $new, $hit.offset + 2, $bytes.Length - $hit.offset - 1)
                if ((Get-SzaFileDoLastWriteTimeUtc $file) -ne $stamp) { $skipped.Add("${key}: $relative changed while it was read"); continue }
                Set-SzaFileDoBytes -Path $file -Bytes $new
                Set-SzaFileDoFileTime -Path $file -LastWriteTimeUtc $stamp -Permanent -NoUndo
            }
            Write-Output "${key}: $relative $($hit.digit) -> $grade"
            $fileCount++
        }
        catch { $skipped.Add("${key}: $relative - $($_.Exception.Message)") }
    }
}

$registryLines = [Collections.Generic.List[string]]::new()
$registryFailed = $false
if (-not (Test-PqHasKey $document 'gradeScale')) {
    $after = Copy-PqJson $document
    Convert-PqRegistryToGrade100 $after
    $after | Add-Member -NotePropertyName gradeScale -NotePropertyValue 100 -Force
    $oldAgents = @(Get-PqValue $document 'agents' @())
    $newAgents = @(Get-PqValue $after 'agents' @())
    for ($i = 0; $i -lt $oldAgents.Count; $i++) {
        if (-not (Test-PqHasKey $oldAgents[$i] 'routes')) { continue }
        $oldRows = @($oldAgents[$i].routes)
        $newRows = @($newAgents[$i].routes)
        for ($j = 0; $j -lt $oldRows.Count; $j++) {
            $was = Get-PqValue $oldRows[$j] 'max'
            $now = Get-PqValue $newRows[$j] 'max'
            if ("$was" -cne "$now") { $registryLines.Add("registry: $($oldAgents[$i].name) route max $was -> $now") }
        }
    }
    if (Test-PqHasKey $document 'escalateBy') {
        $was = Get-PqValue $document 'escalateBy'
        $now = Get-PqValue $after 'escalateBy'
        if ("$was" -cne "$now") { $registryLines.Add("registry: escalateBy $was -> $now") }
    }
    $registryLines.Add('registry: gradeScale -> 100')
    if (-not $WhatIf) {
        $check = Test-PqRegistry -Registry $after
        if (-not $check.ok) {
            $first = @($check.errors)[0]
            $skipped.Add("registry: the converted document is invalid at $($first.where) - $($first.message)")
            $registryFailed = $true
        }
        else {
            $written = Write-PqRegistry -Registry $after -Path $RegistryPath -ExpectedHash $read.hash
            if (-not $written.ok) { $skipped.Add("registry: $($written.message)"); $registryFailed = $true }
        }
    }
}
if (-not $registryFailed) { $registryLines | Write-Output }
$valueCount = if ($registryFailed) { 0 } else { $registryLines.Count }

foreach ($s in $skipped) { Write-Output "skipped: $s" }
$verb = if ($WhatIf) { 'would change' } else { 'changed' }
Write-Output "migrate-grade-scale: $verb $fileCount specification file(s) and $valueCount registry value(s)"
if ($skipped.Count -gt 0) { exit 1 }
exit 0
