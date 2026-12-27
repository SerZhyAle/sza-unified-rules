# The `## Release note` section (TASK-FLOW 0.82 section 57 item D, CANONR-0711): the form, the reader of a
# ticket's note, and the answer to "did this ticket change product files".
# Read by check-release-note.ps1 (the closing gate), release-notes.ps1 (the collector) and spec-preamble.ps1.
# Dot-source after _profile.ps1; defines functions only and writes nothing.

if (-not (Test-Path -LiteralPath 'Function:\Set-SzaFileDoFileTime')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

$script:ReleaseNoteHeadingPattern = '^(?:\d+\.[ \t]*)?Release note\b'
$script:ReleaseNoteFields = @('Surfaces', 'For the user', 'How it works', 'Limits', 'Now false', 'Picture')

function Test-ReleaseNoteGate {
    $value = Get-SzaProfileValue 'releaseNote.gate'
    return ($value -is [bool] -and $value)
}

function Get-ReleaseNoteForm {
    return @(
        '## Release note'
        ''
        '- **Surfaces:** <help-map ids, page names, listing fields>'
        '- **For the user:** <one task-first sentence>'
        '- **How it works:** <what a user sees and does, order of steps, defaults>'
        '- **Limits:** <what it does not do, edition or platform differences>'
        '- **Now false:** <sentences, pictures or claims this change made wrong, with the file; or nothing>'
        '- **Picture:** <how to bring the window to the state worth showing, demo content, scene name>'
        ''
        'A change nobody can see is written as one line under the heading: None - <reason>'
    )
}

function ConvertFrom-ReleaseNoteLines {
    # Lines of the section body -> { present; none; fields }. Comments and unfilled <placeholders> are no text.
    param([AllowEmptyCollection()][AllowEmptyString()][string[]] $Lines = @())
    $text = [regex]::Replace(($Lines -join "`n"), '(?s)<!--.*?-->', '')
    $fields = [ordered]@{}
    $current = $null
    $none = $null
    $first = $true
    foreach ($line in ($text -split "`n")) {
        $trim = $line.Trim()
        if (-not $trim) { continue }
        if ($first) {
            $first = $false
            if ($trim -cmatch '^None\s+-\s+([^<\s].*)$') { $none = $Matches[1].Trim() }
        }
        if ($trim -match '^[-*+]\s*\*\*([^*]+?):\*\*\s*(.*)$') {
            $current = $Matches[1].Trim()
            $fields[$current] = $Matches[2].Trim()
        }
        elseif ($current -and $line -match '^\s+\S') { $fields[$current] = ("{0} {1}" -f $fields[$current], $trim).Trim() }
        else { $current = $null }
    }
    foreach ($key in @($fields.Keys)) {
        if ($fields[$key] -match '^<[^>]*>$') { $fields[$key] = '' }
    }
    return [pscustomobject]@{ none = $none; fields = $fields }
}

function Get-ReleaseNote {
    param(
        [Parameter(Mandatory)][string] $SpecPath,
        [AllowEmptyCollection()][string[]] $Lines
    )
    $section = if ($PSBoundParameters.ContainsKey('Lines')) {
        @(Get-SpecSectionLines -Lines $Lines -HeadingPattern $script:ReleaseNoteHeadingPattern)
    } else {
        @(Get-SpecSectionLines -Path $SpecPath -HeadingPattern $script:ReleaseNoteHeadingPattern)
    }
    $note = ConvertFrom-ReleaseNoteLines -Lines @($section | ForEach-Object { $_.Text })
    $filled = @($note.fields.Values | Where-Object { $_ }).Count -gt 0
    return [pscustomobject]@{
        present  = ($null -ne $note.none -or $filled)
        none     = $note.none
        fields   = $note.fields
        nowFalse = $(if ($note.fields.Contains('Now false')) { [string]$note.fields['Now false'] } else { '' })
    }
}

function ConvertTo-ReleaseNoteRelativePath {
    # Repository-relative forward-slash form, or $null for a path outside the repository.
    param([string] $Path, [Parameter(Mandatory)][string] $Root)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $p = $Path.Trim().Replace('\', '/')
    if ([IO.Path]::IsPathRooted($p)) {
        $base = $Root.Replace('\', '/').TrimEnd('/') + '/'
        if (-not $p.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) { return $null }
        $p = $p.Substring($base.Length)
    }
    return ($p -replace '^(\./)+', '')
}

function Test-ReleaseNoteProductPath {
    param([Parameter(Mandatory)][string] $RelativePath)
    $own = foreach ($key in @('specsDir', 'specArchiveDir', 'tempDir')) {
        $dir = ([string](Get-SzaPath $key -Relative)).Replace('\', '/').TrimEnd('/')
        if ($dir) { '^' + [regex]::Escape($dir) + '/' }
    }
    foreach ($pattern in (@($own) + @(Get-SzaProfileValue 'releaseNote.nonProductPaths'))) {
        if ($pattern -and $RelativePath -match [string]$pattern) { return $false }
    }
    return $true
}

function Get-ReleaseNoteChangedFiles {
    # What the ticket already records: the union of all pass results' file lists and the audit's file references.
    # Returns { source; files; product }; source 'none' when the ticket records neither.
    param(
        [Parameter(Mandatory)][string] $Id,
        [Parameter(Mandatory)][string] $SpecPath,
        [Parameter(Mandatory)][string] $Root,
        [AllowEmptyCollection()][string[]] $Lines
    )
    $sources = [Collections.Generic.List[string]]::new()
    $files = [Collections.Generic.List[string]]::new()

    $dir = Join-Path (Get-SzaPath 'tempDir') $Id
    if ([IO.Directory]::Exists($dir)) { # native-guard: hot-path closing gate tempDir check
        $fromPass = $false
        $passDirs = @(Get-SzaFileDoChildDirectories -Path $dir -Filter 'pass-*')
        $resultPaths = [string[]]@($passDirs | ForEach-Object { Join-Path $_ 'result.json' })
        $resultExists = if ($resultPaths.Count -gt 0) { @(Test-SzaFileDoPaths -Path $resultPaths -PathType Leaf) } else { @() }
        for ($pi = 0; $pi -lt $resultPaths.Count; $pi++) {
            if (-not $resultExists[$pi]) { continue }
            $result = $resultPaths[$pi]
            try { $json = Get-SzaFileDoText -Path $result | ConvertFrom-Json } catch { continue }
            if (-not $json -or -not $json.PSObject.Properties['files']) { continue }
            foreach ($f in @($json.files)) {
                $rel = ConvertTo-ReleaseNoteRelativePath -Path ([string]$f) -Root $Root
                if ($rel) { $files.Add($rel); $fromPass = $true }
            }
        }
        if ($fromPass) { $sources.Add('pass result') }
    }

    $fromAudit = $false
    $section = if ($PSBoundParameters.ContainsKey('Lines')) {
        @(Get-SpecSectionLines -Lines $Lines -HeadingPattern (Get-AuditSectionHeadingPattern))
    } else {
        @(Get-SpecSectionLines -Path $SpecPath -HeadingPattern (Get-AuditSectionHeadingPattern))
    }
    $skipSubheading = $false
    $pathPattern = '(?<![\w.\\/:-])((?:[\w.-]+[\\/])*[\w.-]*\.[A-Za-z][A-Za-z0-9]{0,11})(?::\d+)?'
    $negTerms = '(?:unchanged|untouched|sibling(?:\s+record)?|not\s+(?:edited|changed|modified|touched)|no\s+changes?\s+(?:to|in))'
    $candidateRels = [Collections.Generic.List[string]]::new()
    foreach ($item in $section) {
        $text = [string]$item.Text
        if ($text -match '^###+\s+(.*)$') {
            $sub = $Matches[1].Trim()
            $skipSubheading = ($sub -match '^(?i)(?:Checks\s+run|Risks\b|Action\s+items|Manual\b)')
            continue
        }
        if ($skipSubheading) { continue }
        # An executed-check line names the script that ran, not a file the ticket changed.
        if ($text -match '\bexit(?:\s+code)?\s*[:=]?\s*\d') { continue }
        # Exempt criteria or lines explicitly marking unchanged/sibling records do not list changed files.
        if ($text -match "^\s*(?:[-*+]\s*)?(?:\*\*)?(?i)(?:EXEMPT\s*:|$negTerms\b)") { continue }
        $scanText = [regex]::Replace($text, "\([^)]*\b(?i)$negTerms\b[^)]*\)", {
            param($pm)
            if ([regex]::IsMatch($pm.Value, $pathPattern)) { return '' }
            return $pm.Value
        })
        $scanText = [regex]::Replace($scanText, "(?:[;,]|--?)\s*(?:\*\*)?\b(?i)$negTerms\b.*$", '')
        if ($scanText -match "\b(?i)$negTerms\b" -and $scanText -notmatch '\b(?i)(?:changed|edited|modified|updated|affected|added|removed|fixed)\b') { continue }
        foreach ($m in [regex]::Matches($scanText, $pathPattern)) {
            $rel = ConvertTo-ReleaseNoteRelativePath -Path $m.Groups[1].Value -Root $Root
            if ($rel) { $candidateRels.Add($rel) }
        }
    }
    if ($candidateRels.Count -gt 0) {
        $uniqueCandidates = [string[]]@($candidateRels | Select-Object -Unique)
        $absCandidates = [string[]]@($uniqueCandidates | ForEach-Object { Join-Path $Root $_ })
        $candidateFlags = @(Test-SzaFileDoPaths -Path $absCandidates -PathType Leaf)
        $existsSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        for ($ci = 0; $ci -lt $uniqueCandidates.Count; $ci++) {
            if ($candidateFlags[$ci]) { [void]$existsSet.Add($uniqueCandidates[$ci]) }
        }
        foreach ($rel in $candidateRels) {
            if ($existsSet.Contains($rel)) { $files.Add($rel); $fromAudit = $true }
        }
    }
    if ($fromAudit) { $sources.Add('audit file references') }

    $unique = @($files | Sort-Object -Unique)
    return [pscustomobject]@{
        source  = $(if ($sources.Count) { $sources -join ', ' } else { 'none' })
        files   = $unique
        product = @($unique | Where-Object { Test-ReleaseNoteProductPath -RelativePath $_ })
    }
}
