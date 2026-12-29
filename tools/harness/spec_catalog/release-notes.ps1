#requires -Version 7.0
<#
.SYNOPSIS
    Print the release notes of the current package (TASK-FLOW 0.82 section 57 item D, CANONR-0711).
.DESCRIPTION
    Read-only: writes nothing. The package is the queue file's current-next-release marker, or -Release <N>: the
    queued rows of that package plus the ready rows of it and of earlier numeric packages (they ship with it).
    Order: the `Now false` lines, the notes grouped by surface, the `None` tickets, the tickets without a note.
    Exit codes: 0 printed; 2 no queue file or no numeric package.
#>
[CmdletBinding()]
param([string] $Release = '')

. (Join-Path $PSScriptRoot '..\_profile.ps1')
. (Join-Path $PSScriptRoot '_lib.ps1')
. (Join-Path $PSScriptRoot '_release-note.ps1')

if (-not (Test-SzaFileDoPath -Path (Get-ReleaseQueuePath))) {
    Write-Output "release-notes: no queue file at $(Get-SzaPath 'releaseQueue' -Relative)"; exit 2
}
$package = if ($Release) { $Release } else { [string](Get-CurrentRelease) }
if ($package -notmatch '^\d+$') { Write-Output "release-notes: no numeric package (got '$package')"; exit 2 }

$ids = [ordered]@{}
$queue = Read-ReleaseQueue
foreach ($line in $queue) {
    if ($line.Kind -eq 'ticket' -and [string]$line.Release -eq $package) { $ids[[string]$line.Id] = $true }
}
$ready = Read-ReleaseReady
foreach ($line in $ready) {
    if ($line.Kind -eq 'ticket' -and [string]$line.Release -match '^\d+$' -and [int]$line.Release -le [int]$package) {
        $ids[[string]$line.Id] = $true
    }
}

$files = @{}
foreach ($record in (Read-Catalog -IncludeArchived)) { $files[[string]$record.id] = [string]$record.file }

# A caption or a parenthetical description can itself contain a list.
function Split-ReleaseSurfaces([string]$Text) {
    $start = 0
    $depth = 0
    $quoted = $false
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]
        if ($ch -eq '"') { $quoted = -not $quoted }
        if ($quoted) { continue }
        if ($ch -eq '(') { $depth++ }
        if ($ch -eq ')' -and $depth -gt 0) { $depth-- }
        if ($depth -eq 0 -and $ch -in ',', ';') {
            $Text.Substring($start, $i - $start).Trim()
            $start = $i + 1
        }
    }
    $Text.Substring($start).Trim()
}

$nowFalse = [Collections.Generic.List[string]]::new()
$surfaces = [ordered]@{}
$invisible = [Collections.Generic.List[string]]::new()
$missing = [Collections.Generic.List[string]]::new()
$sortedIds = @($ids.Keys | Sort-Object)
$idPaths = @($sortedIds | ForEach-Object { if ($files.ContainsKey($_)) { Resolve-SpecPath -PathRef $files[$_] } else { '' } })
$nonEmptyPaths = [string[]]@($idPaths | Where-Object { $_ } | Select-Object -Unique)
$pathExists = [Collections.Generic.Dictionary[string, bool]]::new([StringComparer]::OrdinalIgnoreCase)
if ($nonEmptyPaths.Count -gt 0) {
    $flags = @(Test-SzaFileDoPaths -Path $nonEmptyPaths -PathType Leaf)
    for ($pi = 0; $pi -lt $nonEmptyPaths.Count; $pi++) { $pathExists[$nonEmptyPaths[$pi]] = [bool]$flags[$pi] }
}
for ($ii = 0; $ii -lt $sortedIds.Count; $ii++) {
    $id = $sortedIds[$ii]
    $path = $idPaths[$ii]
    if (-not $path -or -not $pathExists[$path]) { $missing.Add("$id (no spec file)"); continue }
    $note = Get-ReleaseNote -SpecPath $path
    if ($null -ne $note.none) { $invisible.Add("$id - $($note.none)"); continue }
    if (-not $note.present) { $missing.Add($id); continue }
    if (-not $note.nowFalse) { $missing.Add("$id (note without 'Now false')") }
    elseif ($note.nowFalse -notmatch '^(?i)nothing\.?$') { $nowFalse.Add("${id}: $($note.nowFalse)") }
    $names = @(Split-ReleaseSurfaces $note.fields['Surfaces'] | Where-Object { $_ } | Sort-Object -Unique)
    if ($names.Count -eq 0) { $names = @('(no surface named)') }
    foreach ($name in $names) {
        if (-not $surfaces.Contains($name)) { $surfaces[$name] = [Collections.Generic.List[string]]::new() }
        $surfaces[$name].Add("### $id")
        foreach ($key in $note.fields.Keys) {
            if ($key -notin @('Surfaces', 'Now false') -and $note.fields[$key]) { $surfaces[$name].Add("- ${key}: $($note.fields[$key])") }
        }
    }
}

Write-Output "# Release notes - package $package ($($ids.Count) ticket(s))"
Write-Output ''
Write-Output '## Now false'
if ($nowFalse.Count -eq 0) { Write-Output 'nothing' } else { $nowFalse | ForEach-Object { Write-Output "- $_" } }
foreach ($name in @($surfaces.Keys | Sort-Object)) {
    Write-Output ''
    Write-Output "## Surface: $name"
    $surfaces[$name] | ForEach-Object { Write-Output $_ }
}
if ($invisible.Count -gt 0) {
    Write-Output ''
    Write-Output '## No visible change'
    $invisible | ForEach-Object { Write-Output "- $_" }
}
if ($missing.Count -gt 0) {
    Write-Output ''
    Write-Output '## Without a note'
    $missing | ForEach-Object { Write-Output "- $_" }
}
exit 0
