# Shared per-repository release preparation state and stage-header helpers (TASK-FLOW 0.82 section 57, CANONR-0709).
#
# Dot-sourced, never invoked: defines functions only, sets no strict mode and holds no mutable state across calls,
# so both strict-mode callers (spec-next-preflight.ps1, _rank-projection.ps1, pq.ps1, ship-package.ps1) and
# non-strict callers (preview.ps1) get identical answers (same convention as _auto-skip.ps1).
#
# State file: <specsDir>/release-prep.json (one per repository, shared with CANONR-0684).
# Phases (in order): runs, fixes, window-freeze, docs, gate.
# Freeze holds (**Stage:** after-release skipped) from window-freeze through docs and gate until the state closes.
# Compatible with PowerShell 5.1 and 7+, safe under Set-StrictMode Latest.

if (-not (Test-Path -LiteralPath 'Function:\Set-SzaFileDoFileTime')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

$script:ReleasePrepFileName = 'release-prep.json'
$script:ReleasePrepPhases = @('runs', 'fixes', 'window-freeze', 'docs', 'gate')
$script:ReleasePrepFreezePhases = @('window-freeze', 'docs', 'gate')
$script:ReleasePrepEligibleStatuses = @(
    'Draft', 'Approved', 'Tactical', 'In Progress',
    'Partial', 'Broken', 'BlockByOtherTask'
)

function Get-ReleasePrepProp {
    param($Object, [Parameter(Mandatory)][string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p) { return $Default }
    return $p.Value
}

function Get-ReleasePrepNowUtc {
    return [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-ReleasePrepStatePath {
    param([Parameter(Mandatory)][string]$SpecsDir)
    return (Join-Path $SpecsDir $script:ReleasePrepFileName)
}

function New-ReleasePrepStateObject {
    param(
        [Parameter(Mandatory)][string]$Path,
        [bool]$Exists,
        [bool]$Valid,
        [bool]$Open,
        [AllowNull()][string]$Phase,
        [AllowNull()][string]$Note = $null,
        [AllowNull()][string]$OpenedAt = $null,
        [AllowNull()][string]$ClosedAt = $null,
        [AllowNull()][string]$ClosedBy = $null,
        [AllowNull()][string]$UpdatedAt = $null,
        [AllowNull()][string]$Warning = $null,
        [AllowNull()][object[]]$DocsAllowed = @()
    )
    $freezeActive = ($Open -and -not [string]::IsNullOrEmpty($Phase) -and ($script:ReleasePrepFreezePhases -ccontains $Phase))
    return [PSCustomObject]@{
        path         = $Path
        exists       = $Exists
        valid        = $Valid
        open         = $Open
        phase        = $(if ($Open) { $Phase } else { $null })
        freezeActive = $freezeActive
        note         = $Note
        openedAt     = $OpenedAt
        closedAt     = $ClosedAt
        closedBy     = $ClosedBy
        updatedAt    = $UpdatedAt
        warning      = $Warning
        docsAllowed  = @($DocsAllowed | Where-Object { $_ })
    }
}

function Read-ReleasePrepSharedText {
    param([Parameter(Mandatory)][string]$Path)
    return (Get-SzaFileDoText -Path $Path -PreserveEol)
}

function Write-ReleasePrepAtomicText {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text)
    $dir = [IO.Path]::GetDirectoryName($Path)
    if ($dir -and -not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) {
        New-SzaFileDoDirectory -Path $dir -Permanent
    }
    $tmp = "$Path.tmp.$PID.$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
    try {
        Set-SzaFileDoText -Path $tmp -Content $Text -Replace
        Move-SzaFileDoReplace -Source $tmp -Destination $Path
    }
    catch {
        try { if (Test-SzaFileDoPath -Path $tmp -PathType Leaf -DotNet) { Remove-SzaFileDoItem -Path $tmp -Permanent -NoUndo -IgnoreErrors } } catch { }
        throw
    }
}

function Read-ReleasePrepState {
    param(
        [Parameter(Mandatory)][string]$SpecsDir,
        [switch]$EmitWarning
    )
    $path = Get-ReleasePrepStatePath -SpecsDir $SpecsDir
    if (-not (Test-SzaFileDoPath -Path $path -PathType Leaf -DotNet)) {
        return (New-ReleasePrepStateObject -Path $path -Exists $false -Valid $true -Open $false -Phase $null)
    }
    $raw = $null
    try {
        $raw = Read-ReleasePrepSharedText -Path $path
    }
    catch {
        $warn = "release-prep state unreadable ($path): $($_.Exception.Message) - treating as ordinary work"
        if ($EmitWarning) { [Console]::Error.WriteLine("warning: $warn") }
        return (New-ReleasePrepStateObject -Path $path -Exists $true -Valid $false -Open $false -Phase $null -Warning $warn)
    }
    if ([string]::IsNullOrWhiteSpace($raw)) {
        $warn = "release-prep state unreadable ($path): file is empty - treating as ordinary work"
        if ($EmitWarning) { [Console]::Error.WriteLine("warning: $warn") }
        return (New-ReleasePrepStateObject -Path $path -Exists $true -Valid $false -Open $false -Phase $null -Warning $warn)
    }
    $doc = $null
    try {
        $doc = ConvertFrom-Json -InputObject $raw -ErrorAction Stop
    }
    catch {
        $warn = "release-prep state unreadable ($path): invalid JSON ($($_.Exception.Message)) - treating as ordinary work"
        if ($EmitWarning) { [Console]::Error.WriteLine("warning: $warn") }
        return (New-ReleasePrepStateObject -Path $path -Exists $true -Valid $false -Open $false -Phase $null -Warning $warn)
    }
    if ($null -eq $doc -or ($doc -isnot [Management.Automation.PSCustomObject] -and $doc -isnot [Collections.IDictionary])) {
        $warn = "release-prep state unreadable ($path): root value is not a JSON object - treating as ordinary work"
        if ($EmitWarning) { [Console]::Error.WriteLine("warning: $warn") }
        return (New-ReleasePrepStateObject -Path $path -Exists $true -Valid $false -Open $false -Phase $null -Warning $warn)
    }
    $openRaw = Get-ReleasePrepProp $doc 'open'
    if ($openRaw -isnot [bool]) {
        $warn = "release-prep state unreadable ($path): 'open' must be a boolean - treating as ordinary work"
        if ($EmitWarning) { [Console]::Error.WriteLine("warning: $warn") }
        return (New-ReleasePrepStateObject -Path $path -Exists $true -Valid $false -Open $false -Phase $null -Warning $warn)
    }
    $open = [bool]$openRaw
    $phaseRaw = Get-ReleasePrepProp $doc 'phase'
    $phase = if ($null -ne $phaseRaw -and -not [string]::IsNullOrWhiteSpace([string]$phaseRaw)) { ([string]$phaseRaw).Trim().ToLowerInvariant() } else { $null }
    if ($open -and ($null -eq $phase -or $script:ReleasePrepPhases -cnotcontains $phase)) {
        $warn = "release-prep state unreadable ($path): unknown or missing phase '$phaseRaw' while open (expected: $($script:ReleasePrepPhases -join ', ')) - treating as ordinary work"
        if ($EmitWarning) { [Console]::Error.WriteLine("warning: $warn") }
        return (New-ReleasePrepStateObject -Path $path -Exists $true -Valid $false -Open $false -Phase $null -Warning $warn)
    }
    $noteVal = Get-ReleasePrepProp $doc 'note'
    $openedAt = Get-ReleasePrepProp $doc 'openedAt'
    $closedAt = Get-ReleasePrepProp $doc 'closedAt'
    $closedBy = Get-ReleasePrepProp $doc 'closedBy'
    $updatedAt = Get-ReleasePrepProp $doc 'updatedAt'
    return (New-ReleasePrepStateObject -Path $path -Exists $true -Valid $true -Open $open -Phase $phase `
        -Note $(if ($null -ne $noteVal) { [string]$noteVal } else { $null }) `
        -OpenedAt $(if ($null -ne $openedAt) { [string]$openedAt } else { $null }) `
        -ClosedAt $(if ($null -ne $closedAt) { [string]$closedAt } else { $null }) `
        -ClosedBy $(if ($null -ne $closedBy) { [string]$closedBy } else { $null }) `
        -UpdatedAt $(if ($null -ne $updatedAt) { [string]$updatedAt } else { $null }) `
        -DocsAllowed @(Get-ReleasePrepProp $doc 'docsAllowed'))
}

function Write-ReleasePrepState {
    param(
        [Parameter(Mandatory)][string]$SpecsDir,
        [Parameter(Mandatory)][bool]$Open,
        [AllowNull()][string]$Phase,
        [AllowNull()][string]$Note = $null,
        [AllowNull()][string]$OpenedAt = $null,
        [AllowNull()][string]$ClosedAt = $null,
        [AllowNull()][string]$ClosedBy = $null,
        [AllowNull()][string]$UpdatedAt = $null,
        [AllowNull()][object[]]$DocsAllowed = @()
    )
    if ($Open -and ($null -eq $Phase -or $script:ReleasePrepPhases -cnotcontains $Phase)) {
        throw "ReleasePrepInvalidPhase: '$Phase' is not one of $($script:ReleasePrepPhases -join ', ')"
    }
    if (-not $UpdatedAt) { $UpdatedAt = Get-ReleasePrepNowUtc }
    $path = Get-ReleasePrepStatePath -SpecsDir $SpecsDir
    $payload = [ordered]@{
        schema    = 1
        open      = $Open
        phase     = $(if ($Open) { $Phase } else { $null })
        openedAt  = $OpenedAt
        closedAt  = $(if ($Open) { $null } else { $ClosedAt })
        closedBy  = $(if ($Open) { $null } else { $ClosedBy })
        updatedAt = $UpdatedAt
        note      = $(if ([string]::IsNullOrWhiteSpace($Note)) { $null } else { $Note.Trim() })
    }
    $allowed = @($DocsAllowed | Where-Object { $_ })
    if ($allowed.Count) { $payload.docsAllowed = $allowed }
    $json = ($payload | ConvertTo-Json -Depth 4) -replace "`r`n", "`n"
    Write-ReleasePrepAtomicText -Path $path -Text ($json + "`n")
    return (New-ReleasePrepStateObject -Path $path -Exists $true -Valid $true -Open $Open -Phase $Phase `
        -Note $payload.note -OpenedAt $payload.openedAt -ClosedAt $payload.closedAt -ClosedBy $payload.closedBy -UpdatedAt $payload.updatedAt -DocsAllowed $allowed)
}

function Get-SpecHeaderBlock {
    param([AllowNull()][AllowEmptyString()][string]$SpecText)
    if ([string]::IsNullOrEmpty($SpecText)) { return '' }
    $m = [regex]::Match($SpecText, '(?m)^##\s')
    if ($m.Success) { return $SpecText.Substring(0, $m.Index) }
    return $SpecText
}

function Read-SpecHeaderForStage {
    param([Parameter(Mandatory)][string]$Path)
    if (-not [IO.File]::Exists($Path)) { return '' } # native-guard: header read called once per record, a wrapper call costs about 21 ms
    $sb = [Text.StringBuilder]::new()
    $sr = [IO.StringReader]::new((Get-SzaFileDoText -Path $Path -NormalizeEol))
    try {
        while ($sb.Length -lt 8192) {
            $line = $sr.ReadLine()
            if ($null -eq $line) { break }
            if ($line -match '^##\s') { break }
            $null = $sb.Append($line).Append("`n")
        }
    }
    finally { $sr.Dispose() }
    return $sb.ToString()
}

function Get-SpecStage {
    # Returns normalized lowercase value of **Stage:** <value> (or YAML stage: <value>) in the header block
    # before the first ## heading. Prose or code examples inside body sections never match.
    param([AllowNull()][AllowEmptyString()][string]$SpecText)
    $header = Get-SpecHeaderBlock -SpecText $SpecText
    if (-not $header) { return '' }
    $m = [regex]::Match($header, '(?m)^\*\*Stage:\*\*[ \t]*([^\r\n]+?)[ \t]*\r?$')
    if ($m.Success) { return $m.Groups[1].Value.Trim().ToLowerInvariant() }
    $ym = [regex]::Match($header, '(?s)^---\s*\r?\n(.*?)\r?\n---\s*(?:\r?\n|$)')
    if ($ym.Success) {
        $sm = [regex]::Match($ym.Groups[1].Value, '(?m)^\s*stage\s*:\s*([^\r\n#]+?)\s*$')
        if ($sm.Success) { return $sm.Groups[1].Value.Trim().ToLowerInvariant() }
    }
    return ''
}

function Test-SpecStageHold {
    # Returns $null (not held) or [pscustomobject]@{ reason; detail }.
    # Absent or unknown Stage values mean ordinary work (no hold).
    param(
        [AllowNull()][AllowEmptyString()][string]$Stage,
        [AllowNull()]$State,
        [AllowNull()][string]$TicketId = ''
    )
    if ($null -eq $State -or [string]::IsNullOrWhiteSpace($Stage)) { return $null }
    $s = $Stage.Trim().ToLowerInvariant()
    if ($s -ceq 'release-prep' -and -not [bool](Get-ReleasePrepProp $State 'open' $false)) {
        return [PSCustomObject]@{
            reason = 'stage-release-prep'
            detail = 'Held for release preparation (project is in ordinary work; an explicit id always runs)'
        }
    }
    if ($s -ceq 'release-prep-docs') {
        if (-not [bool](Get-ReleasePrepProp $State 'freezeActive' $false)) {
            $allowed = $false
            if (-not [string]::IsNullOrWhiteSpace($TicketId)) {
                foreach ($a in @(Get-ReleasePrepProp $State 'docsAllowed' @())) {
                    if ($a -and [string](Get-ReleasePrepProp $a 'id' '') -ieq $TicketId) { $allowed = $true; break }
                }
            }
            if (-not $allowed) {
                $open = [bool](Get-ReleasePrepProp $State 'open' $false)
                $phase = [string](Get-ReleasePrepProp $State 'phase' '')
                $detail = if ($open) {
                    "Held for release preparation documentation (phase '$phase', before window-freeze; an explicit id or release-prep allow runs)"
                } else {
                    'Held for release preparation documentation (project is in ordinary work; an explicit id or release-prep allow runs)'
                }
                return [PSCustomObject]@{
                    reason = 'stage-release-prep-docs'
                    detail = $detail
                }
            }
        }
        return $null
    }
    if ($s -ceq 'after-release' -and [bool](Get-ReleasePrepProp $State 'freezeActive' $false)) {
        $phase = [string](Get-ReleasePrepProp $State 'phase' '')
        return [PSCustomObject]@{
            reason = 'stage-after-release'
            detail = "Held during release preparation window freeze (phase '$phase'; an explicit id always runs)"
        }
    }
    return $null
}

function Remove-AfterReleaseHeaderFromText {
    param([AllowNull()][AllowEmptyString()][string]$SpecText)
    if ([string]::IsNullOrEmpty($SpecText)) {
        return [PSCustomObject]@{ changed = $false; text = $SpecText }
    }
    $m = [regex]::Match($SpecText, '(?m)^##\s')
    $header = if ($m.Success) { $SpecText.Substring(0, $m.Index) } else { $SpecText }
    $body = if ($m.Success) { $SpecText.Substring($m.Index) } else { '' }
    $newHeader = [regex]::Replace($header, '(?m)^[ \t]*\*\*Stage:\*\*[ \t]*after-release[ \t]*\r?\n', '')
    if (-not $m.Success) {
        $newHeader = [regex]::Replace($newHeader, '(?m)\r?\n?[ \t]*\*\*Stage:\*\*[ \t]*after-release[ \t]*$', '')
    }
    if ($newHeader -ceq $header) {
        return [PSCustomObject]@{ changed = $false; text = $SpecText }
    }
    return [PSCustomObject]@{ changed = $true; text = ($newHeader + $body) }
}

function Remove-AfterReleaseHeaders {
    param(
        [Parameter(Mandatory)][string]$SpecsDir,
        [string]$ProjectRoot = ''
    )
    $removed = [Collections.Generic.List[string]]::new()
    if (-not (Test-SzaFileDoPath -Path $SpecsDir -PathType Container -DotNet)) { return [string[]]@() }
    if (-not $ProjectRoot) {
        $parent = [IO.Directory]::GetParent($SpecsDir)
        $ProjectRoot = if ($null -ne $parent) { $parent.FullName } else { $SpecsDir }
    }
    $targets = [Collections.Generic.List[string]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $journalPath = Join-Path $SpecsDir 'spec-catalog.jsonl'
    if (Test-SzaFileDoPath -Path $journalPath -PathType Leaf -DotNet) {
        try {
            $raw = Read-ReleasePrepSharedText -Path $journalPath
            foreach ($line in ($raw -split "`r?`n")) {
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                try { $rec = ConvertFrom-Json -InputObject $line -ErrorAction Stop } catch { continue }
                $status = [string](Get-ReleasePrepProp $rec 'status' '')
                if ($status -cin @('Archived', 'Verified')) { continue }
                $fileRel = [string](Get-ReleasePrepProp $rec 'file' '')
                if (-not $fileRel) { continue }
                $full = if ([IO.Path]::IsPathFullyQualified($fileRel)) { $fileRel } else { Join-Path $ProjectRoot $fileRel }
                if ([IO.File]::Exists($full) -and $seen.Add($full)) { $targets.Add($full) } # native-guard: loop site, a wrapper call costs about 21 ms per pass
            }
        }
        catch {
            # Fall back to top-level spec files below when the ledger cannot be read.
        }
    }
    if ($targets.Count -eq 0 -and -not (Test-SzaFileDoPath -Path $journalPath -PathType Leaf -DotNet)) {
        foreach ($fi in @(Get-SzaFileDoChildFiles -Path $SpecsDir -Filter '*.md' -IncludeHidden)) {
            $f = $fi.FullName
            $name = $fi.Name
            if ($name -match '^(RELEASE_QUEUE|RELEASE_READY|TICKET_TEMPLATE)') { continue }
            if ($seen.Add($f)) { $targets.Add($f) }
        }
    }
    $rootPrefix = [IO.Path]::GetFullPath($ProjectRoot).TrimEnd('\', '/')
    foreach ($full in $targets) {
        try {
            $text = Read-ReleasePrepSharedText -Path $full
            $res = Remove-AfterReleaseHeaderFromText -SpecText $text
            if ($res.changed) {
                Write-ReleasePrepAtomicText -Path $full -Text $res.text
                $fullNorm = [IO.Path]::GetFullPath($full)
                $rel = if ($fullNorm.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
                    $fullNorm.Substring($rootPrefix.Length).TrimStart('\', '/').Replace('\', '/')
                } else { $fullNorm }
                $removed.Add($rel)
            }
        }
        catch { }
    }
    return [string[]]$removed.ToArray()
}

function Open-ReleasePrepState {
    param(
        [Parameter(Mandatory)][string]$SpecsDir,
        [string]$Phase = 'runs',
        [string]$Note = ''
    )
    $normPhase = $Phase.Trim().ToLowerInvariant()
    if ($script:ReleasePrepPhases -cnotcontains $normPhase) {
        throw "ReleasePrepInvalidPhase: '$Phase' is not one of $($script:ReleasePrepPhases -join ', ')"
    }
    $prev = Read-ReleasePrepState -SpecsDir $SpecsDir
    $now = Get-ReleasePrepNowUtc
    $openedAt = if ($prev.open -and $prev.openedAt) { $prev.openedAt } else { $now }
    $noteToWrite = if ($PSBoundParameters.ContainsKey('Note')) { $Note } else { [string]$prev.note }
    $state = Write-ReleasePrepState -SpecsDir $SpecsDir -Open $true -Phase $normPhase -Note $noteToWrite -OpenedAt $openedAt -UpdatedAt $now -DocsAllowed $prev.docsAllowed
    return [PSCustomObject]@{ state = $state; wasOpen = [bool]$prev.open }
}

function Set-ReleasePrepPhase {
    param(
        [Parameter(Mandatory)][string]$SpecsDir,
        [Parameter(Mandatory)][string]$Phase,
        [string]$Note = ''
    )
    $normPhase = $Phase.Trim().ToLowerInvariant()
    if ($script:ReleasePrepPhases -cnotcontains $normPhase) {
        throw "ReleasePrepInvalidPhase: '$Phase' is not one of $($script:ReleasePrepPhases -join ', ')"
    }
    $prev = Read-ReleasePrepState -SpecsDir $SpecsDir
    if (-not $prev.open) {
        throw "ReleasePrepNotOpen: release preparation is closed (open it first with 'release-prep.ps1 open')"
    }
    $noteToWrite = if ($PSBoundParameters.ContainsKey('Note')) { $Note } else { [string]$prev.note }
    $state = Write-ReleasePrepState -SpecsDir $SpecsDir -Open $true -Phase $normPhase -Note $noteToWrite -OpenedAt $prev.openedAt -UpdatedAt (Get-ReleasePrepNowUtc) -DocsAllowed $prev.docsAllowed
    return [PSCustomObject]@{ state = $state; previousPhase = $prev.phase }
}

function Close-ReleasePrepState {
    param(
        [Parameter(Mandatory)][string]$SpecsDir,
        [ValidateSet('lift', 'release')][string]$ClosedBy = 'lift',
        [string]$Note = '',
        [string]$ProjectRoot = ''
    )
    $prev = Read-ReleasePrepState -SpecsDir $SpecsDir
    $now = Get-ReleasePrepNowUtc
    $noteToWrite = if ($PSBoundParameters.ContainsKey('Note')) { $Note } else { [string]$prev.note }
    $state = Write-ReleasePrepState -SpecsDir $SpecsDir -Open $false -Phase $null -Note $noteToWrite -OpenedAt $prev.openedAt -ClosedAt $now -ClosedBy $ClosedBy -UpdatedAt $now
    $removed = @(Remove-AfterReleaseHeaders -SpecsDir $SpecsDir -ProjectRoot $ProjectRoot)
    return [PSCustomObject]@{ state = $state; wasOpen = [bool]$prev.open; removedFrom = [string[]]$removed }
}

function Add-ReleasePrepDocsAllowance {
    # The owner's word opens published documentation for one named ticket (TASK-FLOW 57 item C).
    param([Parameter(Mandatory)][string]$SpecsDir, [Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$Words)
    $prev = Read-ReleasePrepState -SpecsDir $SpecsDir
    $now = Get-ReleasePrepNowUtc
    $allowed = @($prev.docsAllowed | Where-Object { [string](Get-ReleasePrepProp $_ 'id' '') -ine $Id })
    $allowed += [ordered]@{ id = $Id; words = $Words.Trim(); at = $now }
    return (Write-ReleasePrepState -SpecsDir $SpecsDir -Open $prev.open -Phase $prev.phase -Note $prev.note -OpenedAt $prev.openedAt `
            -ClosedAt $prev.closedAt -ClosedBy $prev.closedBy -UpdatedAt $now -DocsAllowed $allowed)
}

function Get-ReleasePrepUnheldSplitChildren {
    # Split children of a docsAllowed ticket that carry no release-prep-docs stage and no allowance of their own:
    # the owner's word names one ticket and is never inherited, so these are offered while documentation is closed.
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [AllowNull()][AllowEmptyCollection()][object[]]$Records = @(),
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)][string]$Id
    )
    $allowed = @(Get-ReleasePrepProp $State 'docsAllowed' @() | ForEach-Object { [string](Get-ReleasePrepProp $_ 'id' '') })
    if ([bool](Get-ReleasePrepProp $State 'freezeActive' $false) -or $allowed -inotcontains $Id) { return [string[]]@() }
    $found = [Collections.Generic.List[string]]::new()
    foreach ($rec in @($Records)) {
        if ([string](Get-ReleasePrepProp $rec 'origin' '') -ine $Id -or [string](Get-ReleasePrepProp $rec 'kind' '') -cne 'split') { continue }
        $child = [string](Get-ReleasePrepProp $rec 'id' '')
        $fileRel = [string](Get-ReleasePrepProp $rec 'file' '')
        if (-not $fileRel -or $allowed -icontains $child) { continue }
        $full = if ([IO.Path]::IsPathFullyQualified($fileRel)) { $fileRel } else { Join-Path $ProjectRoot $fileRel }
        if (-not [IO.File]::Exists($full)) { continue } # native-guard: loop site, a wrapper call costs about 21 ms per pass
        if ((Get-SpecStage -SpecText (Read-SpecHeaderForStage -Path $full)) -cne 'release-prep-docs') { $found.Add($child) }
    }
    return [string[]]$found.ToArray()
}

function Get-ReleasePrepHeldCounts {
    param(
        [Parameter(Mandatory)][string]$SpecsDir,
        [Parameter(Mandatory)][string]$ProjectRoot,
        [AllowNull()][AllowEmptyCollection()][object[]]$Records = @(),
        [Parameter(Mandatory)]$State
    )
    $rpIds = [Collections.Generic.List[string]]::new()
    $arIds = [Collections.Generic.List[string]]::new()
    # One FileDO read for all the headers the loop below opens.
    $specPaths = foreach ($rec in @($Records)) {
        if ($null -eq $rec -or $script:ReleasePrepEligibleStatuses -cnotcontains [string](Get-ReleasePrepProp $rec 'status' '')) { continue }
        $fileRel = [string](Get-ReleasePrepProp $rec 'file' '')
        if ($fileRel) { if ([IO.Path]::IsPathFullyQualified($fileRel)) { $fileRel } else { Join-Path $ProjectRoot $fileRel } }
    }
    Add-SzaFileDoTextCache -Path ([string[]]@($specPaths))
    foreach ($rec in @($Records)) {
        if ($null -eq $rec) { continue }
        $status = [string](Get-ReleasePrepProp $rec 'status' '')
        if ($script:ReleasePrepEligibleStatuses -cnotcontains $status) { continue }
        $fileRel = [string](Get-ReleasePrepProp $rec 'file' '')
        if (-not $fileRel) { continue }
        $full = if ([IO.Path]::IsPathFullyQualified($fileRel)) { $fileRel } else { Join-Path $ProjectRoot $fileRel }
        if (-not [IO.File]::Exists($full)) { continue } # native-guard: loop site, a wrapper call costs about 21 ms per pass
        try {
            $header = Read-SpecHeaderForStage -Path $full
            $stage = Get-SpecStage -SpecText $header
            $id = [string](Get-ReleasePrepProp $rec 'id' '')
            $hold = Test-SpecStageHold -Stage $stage -State $State -TicketId $id
            if ($null -eq $hold) { continue }
            if ($hold.reason -ceq 'stage-release-prep' -or $hold.reason -ceq 'stage-release-prep-docs') { $rpIds.Add($id) }
            elseif ($hold.reason -ceq 'stage-after-release') { $arIds.Add($id) }
        }
        catch { }
    }
    return [PSCustomObject]@{
        releasePrep     = $rpIds.Count
        afterRelease    = $arIds.Count
        total           = ($rpIds.Count + $arIds.Count)
        releasePrepIds  = [string[]]$rpIds.ToArray()
        afterReleaseIds = [string[]]$arIds.ToArray()
    }
}
