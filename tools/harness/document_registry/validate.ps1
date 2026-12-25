<#
.SYNOPSIS
    Validate the document registry - the tracked one and, where the profile declares it, the local one - and the
    files they register.

.DESCRIPTION
    The tracked registry is paths.documentRegistry. paths.localDocumentRegistry (HARNESS-PROFILE rule 18) names the
    registry of the local, ignored corpus (DOC-INTERNAL-QUALITY item K). It is validated by the same record rules
    when the file exists and passed over in silence when it does not, because a clone does not carry an ignored
    file. A local record is never published, and an id is unique across both registries.

    A record is read in one of two shapes, told apart by _record.ps1. A record with an `id` is judged by the rules
    below. A record without one that carries `path` or `file` is judged by DOC-INTERNAL-QUALITY rule 1: topic, area,
    at least one trigger, a role of `source` or `render`, a file that exists, one record per path. A row that holds
    only `ignore` or `root` with its `reason` is not a record. A path-shaped render that does not name both
    `generator` and `check` is counted in one advisory, not refused, because item W lets the product's gate name them
    in its own config; -Strict refuses each.

    DOC-INTERNAL-QUALITY item W: a record with generated true names its generator and its drift check in two
    fields, `generator` and `check`, each a command line; a `check` of `none`, optionally followed by its reason,
    says that no drift check exists yet and is printed as an advisory. A field that is present is always judged:
    it is a non-empty string, the first script it names (a token ending in .ps1, .py, .sh, .cmd, .bat, .js or .mjs)
    exists, a generated record that names one names the other, and a record that is not generated carries no
    `generator` (it may carry a `check`, the command that validates the source). A generated record that names
    neither is an advisory by default, because an adopter owes item W at its next alignment run and not before
    (the Decision of PROPOSAL-2026-10-27-maintained-corpus-and-generated-render.md); -Strict makes it an error.

    Exit codes: 0 = valid (advisories may be printed), 1 = validation errors, 2 = invalid invocation or
    unreadable registry.
#>
[CmdletBinding()]
param(
    [string] $RepoRoot = '',
    # Refuse a generated record that names neither `generator` nor `check` (DOC-INTERNAL-QUALITY item W).
    [switch] $Strict
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')
. (Join-Path $PSScriptRoot '_record.ps1')
# -RepoRoot names the repository to check, so that repository's own profile supplies paths.documentRegistry (see query.ps1).
# Set for this process only; the profile is read once.
if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
    if (-not (Test-SzaFileDoPath -Path $RepoRoot -PathType Container)) {
        Write-Error "-RepoRoot is not a folder: $RepoRoot" -ErrorAction Continue
        exit 2
    }
    $RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path
    $env:SZA_PROJECT_ROOT = $RepoRoot
}
if ([string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot = Get-SzaProjectRoot }

$ErrorActionPreference = 'Stop'

$Script:ScriptExtensions = @('.ps1', '.py', '.sh', '.cmd', '.bat', '.js', '.mjs')

function Get-Matches {
    param([string] $Pattern)
    $fullPattern = Join-Path $RepoRoot ($Pattern -replace '/', [IO.Path]::DirectorySeparatorChar)
    @(Get-SzaFileDoPatternFiles -Pattern $fullPattern)
}

function Get-PagePermalink {
    param([string] $Path)
    $head = try { @(Get-SzaFileDoTextLines -Path $Path -Head 12) } catch { @() }
    if ($head.Count -eq 0) { return $null }
    foreach ($line in $head) {
        if ($line -match '^\s*permalink:\s*(\S+)\s*$') { return $Matches[1].Trim("'", '"') }
    }
    return $null
}

function Get-DeclaredAddresses {
    <#
        S1803: every address a record announces by hand - its entry point and its translated
        siblings. The expanded per-page addresses are not here: those come from the pages themselves
        and cannot point at a file that does not exist.
    #>
    param([object] $Record)
    $addresses = [System.Collections.Generic.List[string]]::new()
    if ($Record.url) { [void]$addresses.Add([string]$Record.url) }
    if ($Record.localized_urls) {
        foreach ($property in $Record.localized_urls.PSObject.Properties) { [void]$addresses.Add([string]$property.Value) }
    }
    return $addresses
}

function Get-LocalRegistryPath {
    <#
        HARNESS-PROFILE rule 18. Read through Get-SzaProfileValue rather than Get-SzaPath, because an
        empty value is the shipped default ("no local registry") and Get-SzaPath refuses an empty key.
    #>
    $value = [string](Get-SzaProfileValue 'paths.localDocumentRegistry')
    if ([string]::IsNullOrWhiteSpace($value)) { return $null }
    if ([IO.Path]::IsPathRooted($value)) { return $value }
    return (Join-Path $RepoRoot ($value -replace '/', [IO.Path]::DirectorySeparatorChar))
}

function Read-Registry {
    param([string] $Path, [string] $Label, $Errors)
    $records = [System.Collections.Generic.List[object]]::new()
    $lineNumber = 0
    foreach ($line in @(Get-SzaFileDoTextLines -Path $Path)) {
        $lineNumber++
        if (-not $line.Trim()) { continue }
        try {
            $parsed = $line | ConvertFrom-Json
        } catch {
            $Errors.Add("${Label}L${lineNumber}: invalid JSON")
            continue
        }
        # A line that parses to something other than an object (null, an array, a bare value) has no fields to judge.
        # It is named here, so that no record check below meets a $null record.
        if ($parsed -isnot [pscustomobject]) {
            $Errors.Add("${Label}L${lineNumber}: not a JSON object")
            continue
        }
        $shape = Get-SzaRegistryShape $parsed
        if ($shape -eq 'policy') {
            if (-not ([string]$parsed.reason).Trim()) { $Errors.Add("${Label}L${lineNumber}: an ignore or root row needs a reason") }
            continue
        }
        $records.Add([pscustomobject]@{ Record = $parsed; Label = $Label; Line = $lineNumber; Shape = $shape })
    }
    return $records
}

function Test-CommandField {
    <#
        A command line is judged by the first script it names - the program the line runs. Later
        tokens are its arguments or a reader's note, and a command that names no script (`npm run`,
        a tool on PATH) is not refused: this gate catches a script that was moved or renamed.
        Returns $false when the value is `none`, optionally followed by its reason (`none yet: ..`).
    #>
    param([object] $Record, [string] $Field, [string] $Name, $Errors)
    $value = $Record.$Field
    if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) {
        $Errors.Add("${Name}: '$Field' is not a command line - write the command as one non-empty string")
        return $true
    }
    if ($value.Trim() -match '^(?i)none\b') { return $false }
    foreach ($token in ($value -split '\s+')) {
        $candidate = $token.Trim("'", '"')
        if (-not $candidate) { continue }
        if ($Script:ScriptExtensions -notcontains ([IO.Path]::GetExtension($candidate)).ToLowerInvariant()) { continue }
        $scriptPath = if ([IO.Path]::IsPathRooted($candidate)) { $candidate } else {
            Join-Path $RepoRoot ($candidate -replace '/', [IO.Path]::DirectorySeparatorChar)
        }
        if (-not (Test-SzaFileDoPath -Path $scriptPath -PathType Leaf)) {
            $Errors.Add("${Name}: '$Field' names a script that does not exist: $candidate")
        }
        break
    }
    return $true
}

function Test-RenderFields {
    <#
        DOC-INTERNAL-QUALITY item W, as FastMediaSorter Android records it (its S4895): `generator` and
        `check` are command lines, and `check` = `none` is the honest word for a render that has no drift
        check yet - listed on every run rather than hidden as free text. A source record may carry a
        `check` of its own (the command that validates it), so only `generator` is refused there.
    #>
    param([object] $Record, [string] $Name, $Errors, $Advisories)
    $names = @($Record.PSObject.Properties.Name)
    $present = @('generator', 'check' | Where-Object { $names -contains $_ })
    $isGenerated = ($names -contains 'generated') -and ($Record.generated -eq $true)
    if (-not $isGenerated) {
        if ($present -contains 'generator') {
            $Errors.Add("${Name}: carries 'generator' but is not generated - drop the field or set generated true")
        }
        if ($present -contains 'check') { [void](Test-CommandField -Record $Record -Field 'check' -Name $Name -Errors $Errors) }
        return
    }
    if ($present.Count -eq 0) {
        $message = "${Name}: generated record names no 'generator' and no 'check' (DOC-INTERNAL-QUALITY item W)"
        if ($Strict) { $Errors.Add($message) } else { $Advisories.Add($message) }
        return
    }
    foreach ($field in 'generator', 'check') {
        if ($present -notcontains $field) {
            $Errors.Add("${Name}: generated record has no '$field' field - name the command (DOC-INTERNAL-QUALITY item W)")
            continue
        }
        $isCommand = Test-CommandField -Record $Record -Field $field -Name $Name -Errors $Errors
        if ($isCommand) { continue }
        if ($field -eq 'check') {
            $Advisories.Add("${Name}: render has no drift check (check = none)")
        } else {
            $Errors.Add("${Name}: 'generator' cannot be none - a render without a generator is recorded as a source")
        }
    }
}

function Test-PathRecord {
    <#
        The path shape. `generator` and `check` are judged when present. A render that lacks one of them is not a
        proven defect - the gate may name it elsewhere - so it goes to $Uncommanded, or is refused under -Strict.
    #>
    param([object] $Record, [string] $Label, [int] $Line, [hashtable] $Seen, $Errors, $Advisories, $Uncommanded)
    $location = Get-SzaRegistryLocation $Record
    if ($location -isnot [string] -or [string]::IsNullOrWhiteSpace($location)) {
        $Errors.Add("${Label}L${Line}: 'path' is not a file path")
        return
    }
    $location = $location.Replace('\', '/')
    $name = "$Label$location"
    foreach ($field in 'topic', 'area', 'role') {
        if (-not ([string]$Record.$field).Trim()) { $Errors.Add("${name}: missing $field") }
    }
    if (@(Get-SzaRegistryTriggers $Record).Count -eq 0) { $Errors.Add("${name}: missing triggers (triggers or update_triggers)") }
    $role = [string]$Record.role
    if ($role.Trim() -and $role -notin 'source', 'render') { $Errors.Add("${name}: role '$role' is neither source nor render") }
    if ($Seen.ContainsKey($location)) { $Errors.Add("${name}: duplicate record") } else { $Seen[$location] = $true }

    if ($location -match '(^|/)\.\.($|/)' -or [IO.Path]::IsPathRooted($location)) {
        $Errors.Add("${name}: path escapes repo")
    } elseif ($location -match '[*?]') {
        if ((Get-Matches -Pattern $location).Count -eq 0) { $Errors.Add("${name}: no file matches") }
    } elseif (-not (Test-SzaFileDoPath -Path (Join-Path $RepoRoot $location) -PathType Leaf)) {
        $Errors.Add("${name}: file does not exist")
    }

    $names = @($Record.PSObject.Properties.Name)
    $isRender = $role -eq 'render'
    if ($names -contains 'generator') {
        if (-not $isRender) {
            $Errors.Add("${name}: carries 'generator' but its role is not render")
        } elseif (-not (Test-CommandField -Record $Record -Field 'generator' -Name $name -Errors $Errors)) {
            $Errors.Add("${name}: 'generator' cannot be none - a render without a generator is recorded as a source")
        }
    }
    if ($names -contains 'check') {
        $isCommand = Test-CommandField -Record $Record -Field 'check' -Name $name -Errors $Errors
        if (-not $isCommand -and $isRender) { $Advisories.Add("${name}: render has no drift check (check = none)") }
    }
    if ($isRender -and -not ($names -contains 'generator' -and $names -contains 'check')) {
        if ($Strict) {
            $Errors.Add("${name}: render record does not name both 'generator' and 'check' (DOC-INTERNAL-QUALITY item W)")
        } else {
            $Uncommanded.Add($name)
        }
    }
}

try {
    $registryPath = (Join-Path $RepoRoot (Get-SzaPath 'documentRegistry' -Relative))
    if (-not (Test-SzaFileDoPath -Path $registryPath)) { throw "Registry not found: $registryPath" }
    $errors = [System.Collections.Generic.List[string]]::new()
    $advisories = [System.Collections.Generic.List[string]]::new()
    $entries = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in (Read-Registry -Path $registryPath -Label '' -Errors $errors)) { $entries.Add($entry) }
    $trackedCount = $entries.Count
    $localPath = Get-LocalRegistryPath
    $localRead = $false
    if ($localPath -and (Test-SzaFileDoPath -Path $localPath -PathType Leaf)) {
        $localRead = $true
        foreach ($entry in (Read-Registry -Path $localPath -Label 'local:' -Errors $errors)) { $entries.Add($entry) }
    }
    $required = @('id', 'title', 'category', 'audience', 'paths', 'published', 'indexable', 'product_areas', 'update_triggers', 'generated')
    $seen = @{}
    $seenPaths = @{}
    $uncommanded = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in $entries) {
        $record = $entry.Record
        if ($entry.Shape -eq 'path') {
            Test-PathRecord -Record $record -Label $entry.Label -Line $entry.Line -Seen $seenPaths -Errors $errors `
                -Advisories $advisories -Uncommanded $uncommanded
            continue
        }
        $name = if ($record.id) { "$($entry.Label)$($record.id)" } else { "$($entry.Label)L$($entry.Line)" }
        foreach ($field in $required) {
            if (-not ($record.PSObject.Properties.Name -contains $field)) { $errors.Add("${name}: missing $field") }
        }
        if ($record.id -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$') { $errors.Add("${name}: invalid id") }
        # A record without an id has no key to look up; the required-field check above already names it.
        if ($record.id) {
            if ($seen.ContainsKey($record.id)) { $errors.Add("${name}: duplicate id") } else { $seen[$record.id] = $true }
        }
        if ($entry.Label -and ($record.published -or $record.indexable)) {
            # The amendment of 2026-10-17 to DOC-INTERNAL-QUALITY: no index of files a reader cannot open.
            $errors.Add("${name}: a local registry record is never published - set published and indexable false")
        }
        if ($record.indexable -and (-not $record.published -or -not $record.url)) { $errors.Add("${name}: indexable record needs published=true and url") }
        Test-RenderFields -Record $record -Name $name -Errors $errors -Advisories $advisories
        foreach ($relativePath in @($record.paths | Where-Object { $_ })) {
            if ($relativePath -match '(^|/|\\)\.\.($|/|\\)' -or [IO.Path]::IsPathRooted($relativePath)) {
                $errors.Add("${name}: path escapes repo: $relativePath")
                continue
            }
            if ((Get-Matches -Pattern $relativePath).Count -eq 0) { $errors.Add("${name}: no file matches $relativePath") }
        }
        # S1803: a page withheld from the sitemap has to say why, in words a reader can re-judge in a
        # year - an exclusion list whose entries read "internal" becomes a place things disappear into.
        $excluded = @(@($record.sitemap_exclude) | Where-Object { $_ -and $_.path } | ForEach-Object { Join-Path $RepoRoot $_.path })
        $excludedFound = @(if ($excluded.Count) { Test-SzaFileDoPaths -Path $excluded })
        $excludedIndex = -1
        foreach ($exclusion in @($record.sitemap_exclude)) {
            if (-not $exclusion) { continue }
            if (-not $exclusion.path) {
                $errors.Add("${name}: sitemap_exclude entry without a path")
                continue
            }
            $excludedIndex++
            if (-not $excludedFound[$excludedIndex]) {
                $errors.Add("${name}: sitemap_exclude names a missing file: $($exclusion.path)")
            }
            $words = @(($exclusion.reason -split '\s+') | Where-Object { $_ })
            if ($words.Count -lt 4) {
                $errors.Add("${name}: sitemap_exclude reason too thin for $($exclusion.path)")
            }
        }
        $excludedPaths = @(@($record.sitemap_exclude) | Where-Object { $_ -and $_.path } |
            ForEach-Object { ([string]$_.path).Replace('\', '/') })
        # S1803: an address written by hand in the record can point at a page that was renamed or never
        # existed, and a sitemap entry that answers with an error is worse than an unannounced page.
        # Expanded addresses are exempt by construction - they are read off the page they belong to.
        if ($record.published -and $record.indexable) {
            $pages = @{}
            foreach ($relativePath in @($record.paths | Where-Object { $_ })) {
                foreach ($file in (Get-Matches -Pattern $relativePath)) {
                    $permalink = Get-PagePermalink -Path $file.FullName
                    if ($permalink) { $pages[$permalink] = $file.FullName }
                }
            }
            foreach ($address in (Get-DeclaredAddresses -Record $record)) {
                if ($pages.Count -eq 0) { continue }
                if (-not $pages.ContainsKey($address)) {
                    $errors.Add("${name}: declared address resolves to no page: $address")
                }
            }

            # S1803: the other half of the same contract. Adding a page to an existing group must not
            # require a registry edit for it to be announced - so a page that must NOT be announced can
            # only be caught here. A file under an indexable record has to be one of three things: it
            # declares its own address, it is named in sitemap_exclude with a reason, or it is the
            # source of an address the record itself declares. Anything else is a page nobody decided
            # about, which is how an internal note reaches a search engine.
            $recordAddresses = @(Get-DeclaredAddresses -Record $record)
            foreach ($relativePath in @($record.paths | Where-Object { $_ })) {
                foreach ($file in (Get-Matches -Pattern $relativePath)) {
                    $relative = $file.FullName.Substring($RepoRoot.Length).TrimStart('\', '/').Replace('\', '/')
                    if ($excludedPaths -contains $relative) { continue }
                    if (Get-PagePermalink -Path $file.FullName) { continue }
                    # A record-level address has no front matter to read: its source is the file whose
                    # name the address ends in, and the site root is backed by index.html / README.md.
                    $backsRecordAddress = $false
                    foreach ($address in $recordAddresses) {
                        if ($address -eq "/$($file.Name)") { $backsRecordAddress = $true; break }
                        if ($address -eq '/' -and $file.Name -in @('index.html', 'README.md')) {
                            $backsRecordAddress = $true; break
                        }
                    }
                    if ($backsRecordAddress) { continue }
                    $errors.Add("${name}: $relative is neither announced nor excluded - give it a " +
                        "permalink, or add it to sitemap_exclude with a reason saying what it is and who it is for")
                }
            }
        }
    }
    if ($uncommanded.Count -gt 0) {
        $advisories.Add("$($uncommanded.Count) render record(s) do not name both 'generator' and 'check' - allowed " +
            "when the gate's own config names them (DOC-INTERNAL-QUALITY item W); -Strict names each")
    }
    $counts = "$trackedCount record(s)"
    if ($localRead) { $counts += ", $($entries.Count - $trackedCount) local record(s)" }
    if ($advisories.Count -gt 0) { $counts += ", $($advisories.Count) advisory" }
    if ($errors.Count -gt 0) {
        Write-Host "Document registry FAILED: $($errors.Count) error(s)" -ForegroundColor Red
        $errors | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
        $advisories | ForEach-Object { Write-Host "  advisory: $_" -ForegroundColor Yellow }
        exit 1
    }
    Write-Host "Document registry PASS: $counts" -ForegroundColor Green
    $advisories | ForEach-Object { Write-Host "  advisory: $_" -ForegroundColor Yellow }
    exit 0
} catch {
    Write-Error $_.Exception.Message -ErrorAction Continue
    exit 2
}
