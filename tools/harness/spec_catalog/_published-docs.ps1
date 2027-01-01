# Published documentation outside release preparation (TASK-FLOW 0.82 section 57 item E, HARNESS-PROFILE rule 24,
# CANONR-0716). Read by check-published-docs.ps1 (the closing gate), hooks/guard-docs.ps1 and spec-preamble.ps1.
# Dot-source after _profile.ps1; dot-sources _release-prep.ps1 and _release-note.ps1; defines functions only.

. (Join-Path $PSScriptRoot '_release-prep.ps1')
. (Join-Path $PSScriptRoot '_release-note.ps1')

function Get-PublishedDocsEntries {
    param([Parameter(Mandatory)][ValidateSet('paths', 'scripts')][string] $Kind)
    return @(@(Get-SzaProfileValue "publishedDocs.$Kind") | Where-Object { $_ } |
            ForEach-Object { ([string]$_).Replace('\', '/') -replace '^(\./)+', '' })
}

function Test-PublishedDocsAdopted {
    return (@(Get-PublishedDocsEntries paths).Count + @(Get-PublishedDocsEntries scripts).Count) -gt 0
}

function Test-PublishedDocsEntryMatch {
    param([string] $RelativePath, [string[]] $Entries)
    foreach ($e in @($Entries)) {
        if (-not $e) { continue }
        if ($e.EndsWith('/')) { if ($RelativePath.StartsWith($e, [StringComparison]::OrdinalIgnoreCase)) { return $true } }
        elseif ($e -match '[*?]') { if ($RelativePath -like $e) { return $true } }
        elseif ($RelativePath -ieq $e) { return $true }
    }
    return $false
}

function Test-PublishedDocPath {
    # Tickets, scratch, agent rules and contracts are never published documentation.
    param([string] $RelativePath)
    if (-not $RelativePath) { return $false }
    return ((Test-PublishedDocsEntryMatch $RelativePath (Get-PublishedDocsEntries paths)) -and
        (Test-ReleaseNoteProductPath -RelativePath $RelativePath))
}

function Get-PublishedDocsOpening {
    # { open; why }. Open from window-freeze until the state closes, or for one ticket on the owner's recorded word.
    param([string] $TicketId = '')
    $state = Read-ReleasePrepState -SpecsDir (Get-SzaPath 'specsDir')
    if ($state.freezeActive) { return [pscustomobject]@{ open = $true; why = "release preparation, phase $($state.phase)" } }
    if ($TicketId) {
        foreach ($a in @($state.docsAllowed)) {
            if ($a -and [string](Get-ReleasePrepProp $a 'id' '') -ieq $TicketId) {
                return [pscustomobject]@{ open = $true; why = "owner's word for $TicketId" }
            }
        }
    }
    $why = if ($state.open) { "release preparation is in phase $($state.phase), before window-freeze" } else { 'no release preparation is open' }
    return [pscustomobject]@{ open = $false; why = $why }
}

function Test-PublishedDocsWrittenInReleaseWindow {
    # TASK-FLOW 0.106 section 81: the publish closes the preparation before the release ticket can close. True when a
    # published release closed it and every file exists and was last written between its opening and closing.
    param([AllowEmptyCollection()][string[]] $RelativePaths, [Parameter(Mandatory)][string] $Root)
    $state = Read-ReleasePrepState -SpecsDir (Get-SzaPath 'specsDir')
    if ($state.open -or $state.closedBy -cne 'release' -or -not $state.openedAt -or -not $state.closedAt) { return $false }
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $utc = [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal'
    $from = [datetime]::MinValue
    $to = [datetime]::MinValue
    if (-not [datetime]::TryParse($state.openedAt, $culture, $utc, [ref]$from)) { return $false }
    if (-not [datetime]::TryParse($state.closedAt, $culture, $utc, [ref]$to)) { return $false }
    foreach ($path in @($RelativePaths)) {
        $file = [IO.FileInfo]::new([IO.Path]::Combine($Root, $path)) # native-guard: write time read, once per published file
        # Both stamps are whole seconds, so each bound gets one second of slack.
        if (-not $file.Exists -or $file.LastWriteTimeUtc -lt $from.AddSeconds(-1) -or $file.LastWriteTimeUtc -gt $to.AddSeconds(1)) { return $false }
    }
    return (@($RelativePaths).Count -gt 0)
}

function Get-PublishedDocsAdvice {
    return "Write the facts into the '## Release note' section of the ticket instead; a ticket that is only documentation gets '**Stage:** release-prep-docs' (held until window-freeze) and is put back. Only the owner opens documentation for one ticket (release-prep.ps1 allow -Id <id> -Note '<owner words>')."
}

function Get-PublishedDocsLine {
    param([string] $TicketId = '')
    $o = Get-PublishedDocsOpening -TicketId $TicketId
    if ($o.open) { return "documentation: open ($($o.why))" }
    return "documentation: CLOSED ($($o.why)). $(Get-PublishedDocsAdvice)"
}

function Find-PublishedDocsCommandHit {
    # The first published path a shell command writes, or publishing script it runs; $null when none is readable.
    param([string] $Command, [Parameter(Mandatory)][string] $Root)
    $scripts = Get-PublishedDocsEntries scripts
    $doc = {
        param($t)
        $r = ConvertTo-ReleaseNoteRelativePath -Path $t -Root $Root
        if ($r -and ((Test-PublishedDocPath $r) -or (Test-PublishedDocPath "$r/"))) { $r }
    }
    $run = {
        param($t)
        $r = ConvertTo-ReleaseNoteRelativePath -Path $t -Root $Root
        if ($r -and (Test-PublishedDocsEntryMatch $r $scripts)) { $r }
    }
    foreach ($segment in ($Command -split '\r?\n|;|&&|\|\||\|')) {
        $tokens = @([regex]::Matches($segment, '"([^"]*)"|''([^'']*)''|(>>?)|([^\s"''>]+)') | ForEach-Object {
                $_.Groups[1].Value + $_.Groups[2].Value + $_.Groups[3].Value + $_.Groups[4].Value })
        for ($i = 0; $i -lt $tokens.Count - 1; $i++) {
            if ($tokens[$i] -in '>', '>>') { $h = & $doc $tokens[$i + 1]; if ($h) { return $h } }
        }
        $i = 0
        while ($i -lt $tokens.Count -and ($tokens[$i] -in '&', '.', 'sudo' -or $tokens[$i] -match '^\w+=')) { $i++ }
        if ($i -ge $tokens.Count) { continue }
        $head = $tokens[$i]
        $rest = @($tokens | Select-Object -Skip ($i + 1))
        $plain = @($rest | Where-Object { $_ -notmatch '^-' -and $_ -notin '>', '>>' })
        $verb = ([IO.Path]::GetFileName($head.Replace('\', '/')) -replace '\.exe$', '').ToLowerInvariant()
        if ($verb -in 'pwsh', 'powershell', 'python', 'python3', 'py', 'node', 'bash', 'sh') {
            foreach ($t in $plain) { $h = & $run $t; if ($h) { return $h } }
        }
        else { $h = & $run $head; if ($h) { return $h } }
        $targets = @()
        if ($verb -in 'set-content', 'add-content', 'out-file', 'tee', 'tee-object', 'new-item', 'remove-item', 'move-item', 'rename-item', 'rm', 'del', 'mv', 'touch', 'truncate') { $targets = $plain }
        elseif ($verb -eq 'sed' -and @($rest -match '^-i').Count) { $targets = $plain }
        elseif ($verb -in 'copy-item', 'cp', 'copy' -and $plain.Count) {
            $d = [Array]::FindIndex([string[]]$rest, [Predicate[string]] { param($x) $x -ieq '-Destination' })
            $targets = if ($d -ge 0 -and $d + 1 -lt $rest.Count) { @($rest[$d + 1]) } else { @($plain[-1]) }
        }
        foreach ($t in $targets) { $h = & $doc $t; if ($h) { return $h } }
    }
    return $null
}
