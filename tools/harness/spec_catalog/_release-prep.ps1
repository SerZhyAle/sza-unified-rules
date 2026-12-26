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
if (-not (Test-Path -LiteralPath 'Function:\ConvertFrom-SzaComplexityValue')) {
    $rpCgPath = Join-Path $PSScriptRoot 'lib\complexity-grade.ps1'
    if (Test-SzaFileDoPath -Path $rpCgPath -PathType Leaf) { . $rpCgPath }
}
if (-not (Test-Path -LiteralPath 'Function:\Get-BlockerLinks')) {
    $rpBlPath = Join-Path $PSScriptRoot '_blocker-links.ps1'
    if (Test-SzaFileDoPath -Path $rpBlPath -PathType Leaf) { . $rpBlPath }
}

$script:ReleasePrepFileName = 'release-prep.json'
$script:ReleasePrepPhases = @('runs', 'fixes', 'window-freeze', 'docs', 'gate')
$script:ReleasePrepFreezePhases = @('window-freeze', 'docs', 'gate')
$script:ReleasePrepEligibleStatuses = @(
    'Draft', 'Approved', 'Tactical', 'In Progress',
    'Partial', 'Broken', 'BlockByOtherTask'
)
$script:ReleasePrepUnstartedStatuses = @('Draft', 'Approved', 'Tactical')
$script:ReleasePrepReleaseWords = [Collections.Generic.HashSet[string]]::new([string[]]@('release', 'releases', 'publish', 'publication'), [StringComparer]::OrdinalIgnoreCase)
$script:ReleasePrepNotReleaseWords = [Collections.Generic.HashSet[string]]::new([string[]]@('gate', 'gates', 'walk', 'walks', 'check', 'checks', 'verify', 'verification', 'test', 'tests', 'audit', 'audits'), [StringComparer]::OrdinalIgnoreCase)
$script:ReleasePrepDefectWords = [Collections.Generic.HashSet[string]]::new([string[]]@('bug', 'bugfix', 'hotfix', 'defect', 'crash', 'regression'), [StringComparer]::OrdinalIgnoreCase)
$script:ReleasePrepDefectTypes = [Collections.Generic.HashSet[string]]::new([string[]]@('bug', 'defect', 'bugfix', 'fix', 'hotfix', 'regression'), [StringComparer]::OrdinalIgnoreCase)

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

function Test-ReleasePrepReleaseSlug {
    param([AllowNull()][AllowEmptyString()][string]$Slug)
    if ([string]::IsNullOrWhiteSpace($Slug)) { return $false }
    $words = @($Slug -split '[-_\s]+' | Where-Object { $_ })
    $named = $false
    foreach ($w in $words) {
        if ($script:ReleasePrepNotReleaseWords.Contains($w)) { return $false }
        if ($script:ReleasePrepReleaseWords.Contains($w)) { $named = $true }
    }
    return $named
}

function Get-ReleasePrepTicketSlug {
    param($Record, [AllowNull()][AllowEmptyString()][string]$SpecText = '')
    $name = [string](Get-ReleasePrepProp $Record 'name' '')
    if (-not [string]::IsNullOrWhiteSpace($name)) { return $name.Trim() }
    if (-not [string]::IsNullOrEmpty($SpecText)) {
        $m = [regex]::Match($SpecText, '(?m)^#\s+[^\s_]+_([^\r\n]+?)\s*$')
        if ($m.Success) { return $m.Groups[1].Value.Trim() }
    }
    $fileRel = [string](Get-ReleasePrepProp $Record 'file' '')
    if (-not [string]::IsNullOrWhiteSpace($fileRel)) {
        $leaf = [IO.Path]::GetFileNameWithoutExtension($fileRel)
        $u = $leaf.IndexOf('_')
        if ($u -ge 0 -and $u + 1 -lt $leaf.Length) { return $leaf.Substring($u + 1) }
    }
    return ''
}

function Get-ReleasePrepHeaderType {
    param([AllowNull()][AllowEmptyString()][string]$SpecText)
    $header = Get-SpecHeaderBlock -SpecText $SpecText
    if (-not $header) { return '' }
    $m = [regex]::Match($header, '(?m)^\*\*Type:\*\*[ \t]*([^\r\n]+?)[ \t]*\r?$')
    if ($m.Success) { return $m.Groups[1].Value.Trim().ToLowerInvariant() }
    return ''
}

function Get-ReleasePrepRecordTags {
    param($Record)
    $raw = Get-ReleasePrepProp $Record 'tags' $null
    if ($null -eq $raw) { return [string[]]@() }
    $list = [Collections.Generic.List[string]]::new()
    foreach ($t in @($raw)) {
        if ($t -is [string] -and -not [string]::IsNullOrWhiteSpace($t)) {
            $list.Add($t.Trim().ToLowerInvariant())
        }
    }
    return [string[]]$list.ToArray()
}

function Get-ReleasePrepComplexityGrade {
    param([AllowNull()][AllowEmptyString()][string]$SpecText)
    if ([string]::IsNullOrEmpty($SpecText)) { return -1 }
    if (-not (Test-Path -LiteralPath 'Function:\Find-SzaComplexityLine') -or -not (Test-Path -LiteralPath 'Function:\ConvertFrom-SzaComplexityValue')) { return -1 }
    $lines = @($SpecText -split "`r?`n")
    $found = Find-SzaComplexityLine -Lines $lines
    if ($found.index -lt 0 -or [string]::IsNullOrWhiteSpace($found.value)) { return -1 }
    $parsed = ConvertFrom-SzaComplexityValue -Value $found.value
    if ($parsed.recognised -and $parsed.numeric) { return [int]$parsed.grade }
    return -1
}

function Test-ReleasePrepTicketIsRelease {
    param($Record, [AllowNull()][AllowEmptyString()][string]$SpecText = '')
    $recType = [string](Get-ReleasePrepProp $Record 'type' '')
    if ($recType.Trim().ToLowerInvariant() -ceq 'release') { return $true }
    foreach ($tag in (Get-ReleasePrepRecordTags -Record $Record)) {
        if ($tag -ceq 'release') { return $true }
    }
    $hdrType = Get-ReleasePrepHeaderType -SpecText $SpecText
    if ($hdrType -cmatch '^release(?:\b|$)') { return $true }
    $slug = Get-ReleasePrepTicketSlug -Record $Record -SpecText $SpecText
    return (Test-ReleasePrepReleaseSlug -Slug $slug)
}

function Test-ReleasePrepTicketIsDefect {
    param($Record, [AllowNull()][AllowEmptyString()][string]$SpecText = '')
    $status = [string](Get-ReleasePrepProp $Record 'status' '')
    if ($status -ieq 'Broken') { return $true }
    $recType = ([string](Get-ReleasePrepProp $Record 'type' '')).Trim().ToLowerInvariant()
    if ($recType -and $script:ReleasePrepDefectTypes.Contains($recType)) { return $true }
    foreach ($tag in (Get-ReleasePrepRecordTags -Record $Record)) {
        if ($script:ReleasePrepDefectTypes.Contains($tag)) { return $true }
    }
    $hdrType = Get-ReleasePrepHeaderType -SpecText $SpecText
    if ($hdrType) {
        $first = ($hdrType -split '[-_\s]+', 2)[0]
        if ($first -and $script:ReleasePrepDefectTypes.Contains($first)) { return $true }
    }
    $slug = Get-ReleasePrepTicketSlug -Record $Record -SpecText $SpecText
    if ($slug) {
        if ($slug -imatch '^fix[-_]') { return $true }
        foreach ($w in @($slug -split '[-_\s]+' | Where-Object { $_ })) {
            if ($script:ReleasePrepDefectWords.Contains($w)) { return $true }
        }
    }
    return $false
}

function Test-ReleasePrepTicketIsOwner {
    param($Record)
    $kind = ([string](Get-ReleasePrepProp $Record 'kind' '')).Trim().ToLowerInvariant()
    if ($kind -ceq 'owner') { return $true }
    $source = ([string](Get-ReleasePrepProp $Record 'source' '')).Trim().ToLowerInvariant()
    if ($source -ceq 'owner' -or $source -ceq 'inbox') { return $true }
    return $false
}

function Test-ReleasePrepHasExplicitEpicMarker {
    param($Record, [AllowNull()][AllowEmptyString()][string]$SpecText = '')
    $recType = ([string](Get-ReleasePrepProp $Record 'type' '')).Trim().ToLowerInvariant()
    if ($recType -ceq 'epic') { return $true }
    foreach ($tag in (Get-ReleasePrepRecordTags -Record $Record)) {
        if ($tag -ceq 'epic') { return $true }
    }
    $hdrType = Get-ReleasePrepHeaderType -SpecText $SpecText
    if ($hdrType -cmatch '^epic(?:\b|$)') { return $true }
    $header = Get-SpecHeaderBlock -SpecText $SpecText
    if ($header -and [regex]::IsMatch($header, '(?m)^\*\*Tier:\*\*[ \t]*5(?:\b|$)')) { return $true }
    $slug = Get-ReleasePrepTicketSlug -Record $Record -SpecText $SpecText
    if ($slug) {
        foreach ($w in @($slug -split '[-_\s]+' | Where-Object { $_ })) {
            if ($w -ieq 'epic') { return $true }
        }
    }
    return $false
}

function Test-ReleasePrepTicketIsNewEpic {
    param(
        $Record,
        [AllowNull()][AllowEmptyString()][string]$SpecText = '',
        [bool]$InReleaseChain = $false,
        [bool]$IsBlocker = $false
    )
    if ($InReleaseChain -or $IsBlocker) { return $false }
    if (Test-ReleasePrepTicketIsRelease -Record $Record -SpecText $SpecText) { return $false }
    if (Test-ReleasePrepTicketIsDefect -Record $Record -SpecText $SpecText) { return $false }
    $status = [string](Get-ReleasePrepProp $Record 'status' '')
    if ($script:ReleasePrepUnstartedStatuses -cnotcontains $status) { return $false }
    if (Test-ReleasePrepHasExplicitEpicMarker -Record $Record -SpecText $SpecText) { return $true }
    if (Test-ReleasePrepTicketIsOwner -Record $Record) { return $false }
    return ((Get-ReleasePrepComplexityGrade -SpecText $SpecText) -ge 50)
}

function Get-ReleasePrepFinishingMap {
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Records = @(),
        [Parameter(Mandatory)][string]$ProjectRoot,
        [AllowNull()]$State = $null,
        [AllowNull()]$Catalog = $null,
        [AllowNull()][AllowEmptyCollection()][string[]]$ExternalBlockerIds = @(),
        [AllowNull()][hashtable]$ExtraEdges = $null,
        [AllowNull()][scriptblock]$ReleaseTest = $null
    )
    $chainIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $blockerIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $buckets = @{}
    $newEpicIds = [Collections.Generic.List[string]]::new()

    $eligible = [Collections.Generic.List[object]]::new()
    $byId = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    $aliasToId = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    $specPaths = [Collections.Generic.List[string]]::new()

    foreach ($rec in @($Records)) {
        if ($null -eq $rec) { continue }
        $id = [string](Get-ReleasePrepProp $rec 'id' '')
        $status = [string](Get-ReleasePrepProp $rec 'status' '')
        if (-not $id -or $script:ReleasePrepEligibleStatuses -cnotcontains $status) { continue }
        $eligible.Add($rec)
        if (-not $byId.ContainsKey($id)) { $byId[$id] = $rec }
        foreach ($f in @(Get-ReleasePrepProp $rec 'formerIds' @())) {
            $fid = [string]$f
            if ($fid -and -not $aliasToId.ContainsKey($fid)) { $aliasToId[$fid] = $id }
        }
        $fileRel = [string](Get-ReleasePrepProp $rec 'file' '')
        if ($fileRel) {
            $full = if ([IO.Path]::IsPathFullyQualified($fileRel)) { $fileRel } else { Join-Path $ProjectRoot $fileRel }
            $specPaths.Add($full)
        }
    }

    if ($specPaths.Count -gt 0 -and (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache')) {
        Add-SzaFileDoTextCache -Path ([string[]]$specPaths.ToArray())
    }

    $specTexts = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($rec in $eligible) {
        $id = [string](Get-ReleasePrepProp $rec 'id' '')
        $fileRel = [string](Get-ReleasePrepProp $rec 'file' '')
        $text = ''
        if ($fileRel) {
            $full = if ([IO.Path]::IsPathFullyQualified($fileRel)) { $fileRel } else { Join-Path $ProjectRoot $fileRel }
            if ([IO.File]::Exists($full)) { # native-guard: loop site, a wrapper call costs about 21 ms per pass
                try { $text = Read-ReleasePrepSharedText -Path $full } catch { $text = '' }
            }
        }
        $specTexts[$id] = $text
    }

    $hasGetBlockerLinks = (Test-Path -LiteralPath 'Function:\Get-BlockerLinks')
    $hasTestBlockerReleased = (Test-Path -LiteralPath 'Function:\Test-BlockerReleased')
    $hasFindCatalog = ($null -ne $Catalog -and (Test-Path -LiteralPath 'Function:\Find-AutoSkipRecord'))
    $hasWaitFor = (Test-Path -LiteralPath 'Function:\Get-SpecWaitFor')
    $hasRowPublished = (Test-Path -LiteralPath 'Function:\Test-RowPublished')

    $blockersOf = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($rec in $eligible) {
        $id = [string](Get-ReleasePrepProp $rec 'id' '')
        $list = [Collections.Generic.List[string]]::new()
        $text = $specTexts[$id]
        $note = [string](Get-ReleasePrepProp $rec 'statusNote' '')
        $waitFor = if ($hasWaitFor -and $text) { Get-SpecWaitFor -SpecText $text } else { '' }
        if ($hasGetBlockerLinks -and ($text -or $note)) {
            $deps = @(Get-BlockerLinks -SpecText $text -StatusNote $note -SelfId $id)
            foreach ($depRaw in $deps) {
                if (-not $depRaw) { continue }
                $depId = if ($byId.ContainsKey($depRaw)) { $depRaw } elseif ($aliasToId.ContainsKey($depRaw)) { $aliasToId[$depRaw] } else { $depRaw }
                if ($depId -ieq $id) { continue }
                $depRec = if ($byId.ContainsKey($depId)) { $byId[$depId] } elseif ($hasFindCatalog) { Find-AutoSkipRecord -Catalog $Catalog -Id $depId } else { $null }
                if ($null -eq $depRec) { continue }
                $depStatus = [string](Get-ReleasePrepProp $depRec 'status' '')
                $depFile = [string](Get-ReleasePrepProp $depRec 'file' '')
                $depPublished = if ($hasRowPublished) { Test-RowPublished -Row $depRec } else { $false }
                $released = $false
                if ($null -ne $ReleaseTest) {
                    try { $released = [bool](& $ReleaseTest $depStatus $depId $depFile $waitFor $depPublished) } catch { $released = $false }
                }
                elseif ($hasTestBlockerReleased) {
                    try { $released = [bool](Test-BlockerReleased -Status $depStatus -Id $depId -File $depFile -WaitFor $waitFor -Published $depPublished) } catch { $released = $false }
                }
                else {
                    $released = ($depStatus -cin @('Implemented', 'Verified', 'BlockNeedUserTest', 'Archived'))
                    if ($waitFor -ceq 'implemented' -and $depStatus -ceq 'BlockNeedUserTest') { $released = $false }
                    if ($waitFor -ceq 'published' -and $depStatus -cne 'Archived' -and -not $depPublished) { $released = $false }
                }
                if ($released) { continue }
                if ($byId.ContainsKey($depId)) {
                    $resolvedKey = [string](Get-ReleasePrepProp $byId[$depId] 'id' $depId)
                    if (-not $list.Contains($resolvedKey)) { $list.Add($resolvedKey) }
                    $null = $blockerIds.Add($resolvedKey)
                }
            }
        }
        if ($null -ne $ExtraEdges -and $ExtraEdges.ContainsKey($id)) {
            foreach ($eb in @($ExtraEdges[$id])) {
                if (-not $eb -or $eb -ieq $id) { continue }
                if ($byId.ContainsKey($eb)) {
                    $resolvedKey = [string](Get-ReleasePrepProp $byId[$eb] 'id' $eb)
                    if (-not $list.Contains($resolvedKey)) { $list.Add($resolvedKey) }
                    $null = $blockerIds.Add($resolvedKey)
                }
            }
        }
        $blockersOf[$id] = $list
    }

    foreach ($extId in @($ExternalBlockerIds)) {
        if (-not $extId) { continue }
        $resolved = if ($byId.ContainsKey($extId)) { [string](Get-ReleasePrepProp $byId[$extId] 'id' $extId) } elseif ($aliasToId.ContainsKey($extId)) { $aliasToId[$extId] } else { '' }
        if ($resolved) { $null = $blockerIds.Add($resolved) }
    }

    $freezeActive = if ($null -ne $State) { [bool](Get-ReleasePrepProp $State 'freezeActive' $false) } else { $false }
    $docsAllowedIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    if ($null -ne $State) {
        foreach ($a in @(Get-ReleasePrepProp $State 'docsAllowed' @())) {
            $aid = [string](Get-ReleasePrepProp $a 'id' '')
            if ($aid) { $null = $docsAllowedIds.Add($aid) }
        }
    }

    $queue = [Collections.Generic.Queue[string]]::new()
    foreach ($rec in $eligible) {
        $id = [string](Get-ReleasePrepProp $rec 'id' '')
        $text = $specTexts[$id]
        $isSeed = $false
        if (Test-ReleasePrepTicketIsRelease -Record $rec -SpecText $text) {
            $isSeed = $true
        }
        else {
            $stage = Get-SpecStage -SpecText $text
            if ($stage -ceq 'release-prep') { $isSeed = $true }
            elseif ($stage -ceq 'release-prep-docs' -and ($freezeActive -or $docsAllowedIds.Contains($id))) { $isSeed = $true }
        }
        if ($isSeed -and $chainIds.Add($id)) { $queue.Enqueue($id) }
    }

    while ($queue.Count -gt 0) {
        $cur = $queue.Dequeue()
        if ($blockersOf.ContainsKey($cur)) {
            foreach ($bId in $blockersOf[$cur]) {
                if ($chainIds.Add($bId)) { $queue.Enqueue($bId) }
            }
        }
    }

    foreach ($rec in $eligible) {
        $id = [string](Get-ReleasePrepProp $rec 'id' '')
        $text = $specTexts[$id]
        if ($chainIds.Contains($id)) {
            $buckets[$id] = 0
        }
        elseif (Test-ReleasePrepTicketIsDefect -Record $rec -SpecText $text) {
            $buckets[$id] = 1
        }
        elseif (Test-ReleasePrepTicketIsNewEpic -Record $rec -SpecText $text -InReleaseChain $false -IsBlocker ($blockerIds.Contains($id))) {
            $buckets[$id] = 4
            $newEpicIds.Add($id)
        }
        elseif (Test-ReleasePrepTicketIsOwner -Record $rec) {
            $buckets[$id] = 2
        }
        else {
            $buckets[$id] = 3
        }
    }

    return [PSCustomObject]@{
        chainIds   = $chainIds
        blockerIds = $blockerIds
        buckets    = $buckets
        newEpicIds = [string[]]$newEpicIds.ToArray()
    }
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
    $neIds = [Collections.Generic.List[string]]::new()
    $rcIds = [Collections.Generic.List[string]]::new()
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
    if ([bool](Get-ReleasePrepProp $State 'open' $false) -and @($Records).Count -gt 0) {
        try {
            $fin = Get-ReleasePrepFinishingMap -Records $Records -ProjectRoot $ProjectRoot -State $State
            foreach ($id in @($fin.newEpicIds)) { $neIds.Add([string]$id) }
            foreach ($id in @($fin.chainIds)) { $rcIds.Add([string]$id) }
        }
        catch { }
    }
    return [PSCustomObject]@{
        releasePrep         = $rpIds.Count
        afterRelease        = $arIds.Count
        finishingNewEpic    = $neIds.Count
        releaseChainCount   = $rcIds.Count
        total               = ($rpIds.Count + $arIds.Count + $neIds.Count)
        releasePrepIds      = [string[]]$rpIds.ToArray()
        afterReleaseIds     = [string[]]$arIds.ToArray()
        finishingNewEpicIds = [string[]]$neIds.ToArray()
        releaseChainIds     = [string[]]$rcIds.ToArray()
    }
}
