[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Id
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')

# Repair step run by Assert-ClosingGates immediately before check-evidence-durable, on the
# Implemented / Verified branch only.
#
# Contract:
#   - For every citation of an existing FILE under THIS ticket's scratch directory (<tempDir>/<id>/..., its
#     formerIds included) outside section 0 of the spec or anywhere in its phase files, copy the file into
#     <specsDir>/<Id>_<slug>/attachments/ and rewrite the citation to the copy.
#   - CANONR-1528: another ticket's scratch path is a mention, not this ticket's evidence. It stays as
#     written and nothing is copied: a foreign source file under the plans directory was compiled by the
#     product's gate.
#   - Only files up to 64 KB move - the cap check-evidence-durable states for durable evidence.
#     A larger file, a missing file and a bare directory citation are left untouched, and the gate
#     refuses them with its own remedy: those need a human choice (an extract, or a reproducing
#     command), which a copy cannot make.
#   - An attachment with the same name and identical content is reused; a different one gets a
#     numeric suffix. Nothing under the scratch directory is deleted.
#   - The citation names the folder where the spec stands NOW. TASK-FLOW rule 70 then moves the
#     spec and its folder into paths.specArchiveDir, after the gates; Move-SpecToStatusHome
#     (_lib.ps1) rewrites the citations of the old path in the moved files (S0084), and the
#     evidence gate refuses a cited own-folder file that does not exist.
#   - Why a repair and not a longer refusal: the refusal already spelled out the move step by step,
#     and the agent then performed exactly that move by hand and re-ran the transition (measured on
#     the consumer repository, 2026-09-24). A remedy with no judgement in it belongs to the tool.
#
# Exit codes: 0 = done (including nothing to move). 2 = bad invocation. The caller treats any exit
# as advisory: the gate that follows is what decides the transition.

. (Join-Path $PSScriptRoot '_lib.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoFileTime)) { . (Join-Path $PSScriptRoot '../lib/filedo-cli.ps1') }

if (-not (Test-SzaTicketId $Id)) {
    Write-Error "Invalid -Id '$Id' (must match $(Get-SzaTicketIdDisplay))." -ErrorAction Continue
    exit 2
}

$chkCtx = Get-Variable -Name SzaSpecCheckContext -ValueOnly -ErrorAction Ignore
$useCtx = ($null -ne $chkCtx -and $chkCtx.Id -ceq $Id)
if ($useCtx) {
    $record = $chkCtx.Record
} else {
    $record = $null
    foreach ($r in (Read-Catalog)) { if ($r.id -eq $Id) { $record = $r; break } }
}
if (-not $record) { exit 0 }

$repoRoot = (Get-SzaProjectRoot)
$specPath = if ($useCtx) { [string]$chkCtx.SpecPath } else { Join-Path $repoRoot ($record.file -replace '/', [IO.Path]::DirectorySeparatorChar) }
if (-not $useCtx -and -not (Test-SzaFileDoPath -Path $specPath)) { exit 0 }

$maxBytes = 64KB
$ownIds = @($Id)
if ($record.PSObject.Properties['formerIds']) { $ownIds += @($record.formerIds | Where-Object { $_ } | ForEach-Object { [string]$_ }) }
$tempRel = (Get-SzaPath 'tempDir' -Relative).TrimEnd('/')
# The citation grammar: a ticket's scratch directory, then a relative path made of the
# characters a path token carries in Markdown prose - stops at whitespace, a backtick, a quote,
# a bracket or a closing parenthesis.
$citation = [regex]::new('(?<![\w/])' + [regex]::Escape("$tempRel/") + '(?<owner>' + (Get-SzaTicketIdFragment) + ')/(?<rest>[^\s`''"\)\]\[<>|,;]+)')

$specDirRel = ($record.file -replace '\\', '/') -replace '\.md$', ''
$attachDirRel = "$specDirRel/attachments"
$attachDir = Join-Path $repoRoot ($attachDirRel -replace '/', [IO.Path]::DirectorySeparatorChar)

$targets = @($specPath)
$specDir = if ($useCtx) { [string]$chkCtx.SpecDir } else { Join-Path $repoRoot ($specDirRel -replace '/', [IO.Path]::DirectorySeparatorChar) }
$specDirExists = if ($useCtx) { [bool]$chkCtx.SpecDirExists } else { Test-SzaFileDoPath -Path $specDir }
if ($specDirExists) {
    foreach ($f in (Get-SzaFileDoChildFiles -Path $specDir -Filter '*.md' -Recurse)) { $targets += $f.FullName }
}

$moved = @{}

function Get-AttachmentFor([string]$SourceFull) {
    if ($moved.ContainsKey($SourceFull)) { return $moved[$SourceFull] }
    $name = [IO.Path]::GetFileName($SourceFull)
    $stem = [IO.Path]::GetFileNameWithoutExtension($name)
    $ext = [IO.Path]::GetExtension($name)
    $sourceHash = Get-SzaFileDoSha256 -Path $SourceFull -Upper
    $n = 1
    $candidate = $name
    while ($true) {
        $candidateFull = Join-Path $attachDir $candidate
        if (-not (Test-SzaFileDoPath -Path $candidateFull)) {
            New-SzaFileDoDirectory -Path $attachDir -Permanent
            Copy-SzaFileDoItem -Source $SourceFull -Destination $candidateFull -Permanent
            break
        }
        if ((Get-SzaFileDoSha256 -Path $candidateFull -Upper) -eq $sourceHash) { break }
        $n++
        $candidate = "$stem-$n$ext"
    }
    $moved[$SourceFull] = "$attachDirRel/$candidate"
    return $moved[$SourceFull]
}

foreach ($target in $targets) {
    $raw = if ($useCtx -and $target -ceq $specPath) { [string]$chkCtx.Text } else { Get-SzaFileDoText -Path $target -PreserveEol }
    if ($raw.IndexOf("$tempRel/", [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
    $newline = if ($raw.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = @($raw -split '\r?\n')
    $changed = $false
    $inSectionZero = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        # Section 0 is verbatim captured material - the same exemption the gate applies.
        if ($line -match '^##\s+0\.') { $inSectionZero = $true; continue }
        if ($inSectionZero -and $line -match '^##\s+(?!0\.)') { $inSectionZero = $false }
        if ($inSectionZero) { continue }

        $rewritten = $citation.Replace($line, {
                param($m)
                $rest = $m.Groups['rest'].Value.TrimEnd('.', ':')
                $trail = $m.Groups['rest'].Value.Substring($rest.Length)
                if ($ownIds -notcontains $m.Groups['owner'].Value) { return $m.Value }
                $sourceRel = "$tempRel/$($m.Groups['owner'].Value)/$rest"
                $sourceFull = Join-Path $repoRoot ($sourceRel -replace '/', [IO.Path]::DirectorySeparatorChar)
                if (-not (Test-SzaFileDoPath -Path $sourceFull -PathType Leaf)) { return $m.Value }
                $srcInfo = Get-SzaFileDoFileInfo -Path $sourceFull
                if (-not $srcInfo -or $srcInfo.SizeBytes -gt $maxBytes) { return $m.Value }
                $dest = Get-AttachmentFor $sourceFull
                Write-Host ("evidence: {0} -> {1}" -f $sourceRel, $dest)
                return $dest + $trail
            })
        if ($rewritten -ne $line) { $lines[$i] = $rewritten; $changed = $true }
    }
    if ($changed) {
        $newContent = $lines -join $newline
        Set-SzaFileDoText -Path $target -Content $newContent -Replace
        if ($useCtx -and $target -ceq $specPath) {
            $chkCtx.Text = $newContent
            $chkCtx.Lines = [string[]]@(ConvertTo-SzaFileDoLines $newContent)
            $chkCtx.SpecDirExists = [IO.Directory]::Exists($specDir)
            Set-SzaFileDoStoredText -Path $target -Text $newContent -HasBom $false
        }
    }
}

exit 0
