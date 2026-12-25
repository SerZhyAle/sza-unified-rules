# Relative Markdown link rewriter for TASK-FLOW rule 70 spec relocations (CANONR-0276).
# Compatible with PowerShell 5.1 and 7+.

if (-not (Test-Path -LiteralPath 'Function:\Set-SzaFileDoFileTime')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

function Get-SpecRelativePath {
    param(
        [Parameter(Mandatory)][string] $FromDir,
        [Parameter(Mandatory)][string] $ToPath
    )
    $fromAbs = [System.IO.Path]::GetFullPath($FromDir)
    $toAbs = [System.IO.Path]::GetFullPath($ToPath)
    $fromRoot = [System.IO.Path]::GetPathRoot($fromAbs)
    $toRoot = [System.IO.Path]::GetPathRoot($toAbs)
    if ($fromRoot -ine $toRoot) { return $null }

    $fromRest = $fromAbs.Substring($fromRoot.Length).TrimEnd('\', '/')
    $toRest = $toAbs.Substring($toRoot.Length).TrimEnd('\', '/')
    $fromParts = if ([string]::IsNullOrEmpty($fromRest)) { @() } else { @($fromRest -split '[\\/]' | Where-Object { $_ -ne '' }) }
    $toParts = if ([string]::IsNullOrEmpty($toRest)) { @() } else { @($toRest -split '[\\/]' | Where-Object { $_ -ne '' }) }

    $common = 0
    $maxCommon = [Math]::Min($fromParts.Count, $toParts.Count)
    while ($common -lt $maxCommon -and ($fromParts[$common] -ieq $toParts[$common])) {
        $common++
    }

    $segments = New-Object System.Collections.Generic.List[string]
    for ($i = $common; $i -lt $fromParts.Count; $i++) {
        $segments.Add('..')
    }
    for ($i = $common; $i -lt $toParts.Count; $i++) {
        $segments.Add($toParts[$i])
    }
    if ($segments.Count -eq 0) { return '.' }
    return ($segments.ToArray() -join '/')
}

function Resolve-RelocatedLinkDestination {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string] $RawDest,
        [Parameter(Mandatory)][string] $OldDir,
        [Parameter(Mandatory)][string] $NewDir,
        [Parameter(Mandatory)][string] $OldSpecNorm,
        [Parameter(Mandatory)][bool] $HasFolder,
        [Parameter(Mandatory)][AllowEmptyString()][string] $OldFolderNorm,
        [Parameter(Mandatory)][AllowEmptyString()][string] $OldFolderPrefix
    )
    $isAngle = $RawDest.StartsWith('<') -and $RawDest.EndsWith('>') -and $RawDest.Length -ge 2
    $inner = if ($isAngle) { $RawDest.Substring(1, $RawDest.Length - 2) } else { $RawDest }

    $splitIdx = $inner.IndexOfAny([char[]]@('#', '?'))
    if ($splitIdx -ge 0) {
        $pathPart = $inner.Substring(0, $splitIdx)
        $tail = $inner.Substring($splitIdx)
    } else {
        $pathPart = $inner
        $tail = ''
    }

    if ([string]::IsNullOrWhiteSpace($pathPart)) { return $null }
    if ($pathPart -match '^[A-Za-z][A-Za-z0-9+.-]*:') { return $null }
    if ($pathPart.StartsWith('/') -or $pathPart.StartsWith('\')) { return $null }

    $hasTrailingSlash = $pathPart.EndsWith('/') -or $pathPart.EndsWith('\')
    $wasPercentEncoded = $false
    $resolvedOld = $null
    try {
        $candidate = [System.IO.Path]::GetFullPath((Join-Path $OldDir $pathPart))
        if (Test-SzaFileDoPath -Path $candidate) {
            $resolvedOld = $candidate
        } elseif (-not $isAngle -and $pathPart -match '%[0-9A-Fa-f]{2}') {
            $decoded = [System.Uri]::UnescapeDataString($pathPart)
            if ($decoded -ne $pathPart) {
                $decodedCandidate = [System.IO.Path]::GetFullPath((Join-Path $OldDir $decoded))
                if (Test-SzaFileDoPath -Path $decodedCandidate) {
                    $resolvedOld = $decodedCandidate
                    $wasPercentEncoded = $true
                }
            }
        }
    } catch {
        return $null
    }

    if ($null -eq $resolvedOld) { return $null }

    $resolvedNorm = $resolvedOld.TrimEnd('\', '/')
    if ($resolvedNorm -ieq $OldSpecNorm) { return $null }
    if ($HasFolder -and ($resolvedNorm -ieq $OldFolderNorm -or $resolvedNorm.StartsWith($OldFolderPrefix, [System.StringComparison]::OrdinalIgnoreCase))) {
        return $null
    }

    $newRel = Get-SpecRelativePath -FromDir $NewDir -ToPath $resolvedOld
    if ($null -eq $newRel) { return $null }
    if ($hasTrailingSlash -and -not $newRel.EndsWith('/')) { $newRel += '/' }

    if (-not $isAngle -and ($wasPercentEncoded -or $newRel -match '[\s#?]')) {
        $newRel = $newRel.Replace(' ', '%20').Replace('#', '%23').Replace('?', '%3F')
        if ($wasPercentEncoded) {
            if ($pathPart -match '%28') { $newRel = $newRel.Replace('(', '%28') }
            if ($pathPart -match '%29') { $newRel = $newRel.Replace(')', '%29') }
        }
    }

    $newDest = if ($isAngle) { "<$newRel$tail>" } else { "$newRel$tail" }
    if ($newDest -ceq $RawDest) { return $null }
    return $newDest
}

function Update-SpecRelativeLinks {
    <#
    .SYNOPSIS
        Rewrite relative Markdown links in relocated spec files whose targets stayed behind.
    #>
    param(
        [Parameter(Mandatory)][string] $OldSpecFile,
        [Parameter(Mandatory)][string] $NewSpecFile,
        [AllowEmptyString()][string] $OldSpecFolder = '',
        [AllowEmptyString()][string] $NewSpecFolder = '',
        [Parameter(Mandatory)][string[]] $Files
    )
    $oldSpecNorm = [System.IO.Path]::GetFullPath($OldSpecFile).TrimEnd('\', '/')
    $newSpecNorm = [System.IO.Path]::GetFullPath($NewSpecFile).TrimEnd('\', '/')
    if ($oldSpecNorm -ieq $newSpecNorm) { return 0 }

    $hasFolder = (-not [string]::IsNullOrWhiteSpace($OldSpecFolder)) -and (-not [string]::IsNullOrWhiteSpace($NewSpecFolder))
    $sep = [System.IO.Path]::DirectorySeparatorChar
    $oldFolderNorm = if ($hasFolder) { [System.IO.Path]::GetFullPath($OldSpecFolder).TrimEnd('\', '/') } else { '' }
    $newFolderNorm = if ($hasFolder) { [System.IO.Path]::GetFullPath($NewSpecFolder).TrimEnd('\', '/') } else { '' }
    $oldFolderPrefix = if ($hasFolder) { $oldFolderNorm + $sep } else { '' }
    $newFolderPrefix = if ($hasFolder) { $newFolderNorm + $sep } else { '' }

    $refRx = [regex]::new('^(\s*\[[^\]\r\n]+\]:\s*)(<[^>\r\n]+>|[^\s\r\n]+)(.*)$')
    $inlineRx = [regex]::new('(?<code>(?<bt>`+)(?:(?!\k<bt>)[^\r\n])*?\k<bt>)|(?<link>(?<prefix>!?\[(?:(?:\[[^\[\]\r\n]*\]|(?<lbt>`+)(?:(?!\k<lbt>)[^\r\n])*?\k<lbt>|[^\[\]`\r\n])*)\]\(\s*)(?<dest><[^>\r\n]+>|(?:[^\s()\r\n]|\([^\s()\r\n]*\))+)(?<suffix>(?:\s+[^)\r\n]*)?\)))')
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $count = 0

    foreach ($target in $Files) {
        $targetFull = [System.IO.Path]::GetFullPath($target)
        $targetNorm = $targetFull.TrimEnd('\', '/')
        if ($targetNorm -ieq $newSpecNorm) {
            $oldTargetFile = $oldSpecNorm
        } elseif ($hasFolder -and $targetNorm.StartsWith($newFolderPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            $oldTargetFile = $oldFolderNorm + $targetFull.Substring($newFolderNorm.Length)
        } else {
            continue
        }

        $oldDir = [System.IO.Path]::GetDirectoryName($oldTargetFile)
        $newDir = [System.IO.Path]::GetDirectoryName($targetFull)
        if ($oldDir -ieq $newDir) { continue }

        $raw = Get-SzaFileDoText -Path $targetFull -PreserveEol
        if (-not ($raw.Contains('](') -or $raw.Contains(']:'))) { continue }

        $newline = if ($raw.Contains("`r`n")) { "`r`n" } else { "`n" }
        $lines = $raw -split '\r?\n'
        $changed = $false
        $inSectionZero = $false
        $fenceChar = ''
        $fenceLen = 0

        for ($i = 0; $i -lt $lines.Count; $i++) {
            $line = $lines[$i]
            if ($fenceChar -ne '') {
                if ($line -match ('^\s*' + [regex]::Escape($fenceChar) + '{' + $fenceLen + ',}\s*$')) {
                    $fenceChar = ''
                    $fenceLen = 0
                }
                continue
            }
            if ($line -match '^\s*(`{3,})[^`]*$') {
                $fenceChar = '`'
                $fenceLen = $Matches[1].Length
                continue
            }
            if ($line -match '^\s*(~{3,})') {
                $fenceChar = '~'
                $fenceLen = $Matches[1].Length
                continue
            }
            if ($line -match '^##\s+0\.') { $inSectionZero = $true; continue }
            if ($inSectionZero -and $line -match '^##\s+(?!0\.)') { $inSectionZero = $false }
            if ($inSectionZero) { continue }

            $refMatch = $refRx.Match($line)
            if ($refMatch.Success) {
                $rewritten = Resolve-RelocatedLinkDestination `
                    -RawDest $refMatch.Groups[2].Value `
                    -OldDir $oldDir `
                    -NewDir $newDir `
                    -OldSpecNorm $oldSpecNorm `
                    -HasFolder $hasFolder `
                    -OldFolderNorm $oldFolderNorm `
                    -OldFolderPrefix $oldFolderPrefix
                if ($null -ne $rewritten) {
                    $lines[$i] = $refMatch.Groups[1].Value + $rewritten + $refMatch.Groups[3].Value
                    $count++
                    $changed = $true
                }
                continue
            }

            if (-not $line.Contains('](')) { continue }
            $state = @{ Count = 0 }
            $updatedLine = $inlineRx.Replace($line, [System.Text.RegularExpressions.MatchEvaluator]{
                param($m)
                if ($m.Groups['code'].Success) { return $m.Value }
                $rewritten = Resolve-RelocatedLinkDestination `
                    -RawDest $m.Groups['dest'].Value `
                    -OldDir $oldDir `
                    -NewDir $newDir `
                    -OldSpecNorm $oldSpecNorm `
                    -HasFolder $hasFolder `
                    -OldFolderNorm $oldFolderNorm `
                    -OldFolderPrefix $oldFolderPrefix
                if ($null -eq $rewritten) { return $m.Value }
                $state.Count++
                return ($m.Groups['prefix'].Value + $rewritten + $m.Groups['suffix'].Value)
            })
            if ($state.Count -gt 0) {
                $lines[$i] = $updatedLine
                $count += $state.Count
                $changed = $true
            }
        }

        if ($changed) {
            Set-SzaFileDoText -Path $targetFull -Content ($lines -join $newline) -Replace
        }
    }
    return $count
}
