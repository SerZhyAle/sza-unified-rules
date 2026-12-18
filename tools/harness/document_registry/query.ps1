<#
.SYNOPSIS
    Query the document registry by text, product area, trigger, or publication state.

.DESCRIPTION
    "No records matched" is a normal answer to a query, not a failure, so it exits 0 like any
    other successful lookup. Non-zero is reserved for the query not being answerable at all.

    A query that misses is answered, never left empty (S1597). An exact miss on -ProductArea /
    -Trigger is retried through a resolution ladder - case, singular/plural and separator form,
    then the opposite facet, then substring - and the applied resolution is printed above the
    matches so a substituted query can never read as an exact hit. Still nothing: the vocabulary
    of both facets is printed, so the caller can re-query in the same turn. The vocabulary is
    derived from the registry itself, never from a list held in this script.

    The registry is paths.documentRegistry plus, where the profile declares paths.localDocumentRegistry
    and the file exists, the local corpus's registry (HARNESS-PROFILE rule 18); a local record prints
    as `local:<id>`.

    A record is read in one of two shapes, told apart by _record.ps1. A path-shaped record (no `id`; `path` or
    `file`, topic, area, triggers) is listed by its path: the path stands for the id, the topic for the title. Its
    triggers are sentences, so -Trigger also matches a part of one, and the vocabulary counts them instead of listing
    them. It states no publication, so -Publication public or internal leaves it out and says how many.

    Exit codes: 0 = query answered (matches printed, or the no-match message plus vocabulary),
                2 = invalid invocation / registry unreadable, or no record of it in either shape.
    A rejected parameter value (ValidateSet) is refused by the PowerShell host before the body
    runs and surfaces as the host's own exit 1 - that path is outside this script's contract.
#>
[CmdletBinding()]
param(
    # -Query is the canonical free-text parameter shared by the catalog and registry
    # query CLIs; -Text was this script's former spelling and stays as an alias.
    [Alias('Text','Search','Name')]
    [string] $Query,
    [string] $ProductArea,
    [string] $Trigger,
    [ValidateSet('any', 'public', 'internal')]
    [string] $Publication = 'any',
    # Print the known product areas and update triggers, then exit without searching.
    [switch] $ListVocabulary,
    [string] $RepoRoot = '',
    [switch] $Help
)

# -RepoRoot names the repository to read, so that repository's own profile supplies paths.documentRegistry. Without
# this pin the ambient project (the folder the script runs from, or SZA_PROJECT_ROOT) supplies the profile, and the
# argument is only joined onto that project's relative path. Set for this process only; the profile is read once.
if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
    if (-not (Test-Path -LiteralPath $RepoRoot -PathType Container)) {
        Write-Error "-RepoRoot is not a folder: $RepoRoot" -ErrorAction Continue
        exit 2
    }
    $RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path
    $env:SZA_PROJECT_ROOT = $RepoRoot
}
. (Join-Path $PSScriptRoot '..\_profile.ps1')
. (Join-Path $PSScriptRoot '_record.ps1')
if ([string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot = Get-SzaProjectRoot }

if ($Help) {
    Show-SzaHelp $PSCommandPath
    exit $LASTEXITCODE
}

$ErrorActionPreference = 'Stop'

function Get-Vocabulary {
    param([object[]] $Records, [string] $Field)
    $counts = @{}
    foreach ($record in $Records) {
        foreach ($value in @($record.$Field)) {
            if (-not $value) { continue }
            $counts[$value] = 1 + [int]$counts[$value]
        }
    }
    $counts
}

function Format-Vocabulary {
    param([hashtable] $Counts)
    (($Counts.Keys | Sort-Object | ForEach-Object { "$_($($Counts[$_]))" }) -join ', ')
}

function ConvertTo-PathView {
    # A path-shaped record, read as the fields the matching and printing below use. `__path` marks it.
    param([object] $Record)
    $location = [string](Get-SzaRegistryLocation $Record)
    $view = [pscustomobject]@{
        id = $location; title = [string]$Record.topic; category = [string]$Record.role; audience = $null
        product_areas = @($Record.area | Where-Object { $_ }); update_triggers = @(Get-SzaRegistryTriggers $Record)
        paths = @($location); published = $null; __path = $true
    }
    if ($Record.PSObject.Properties['__local']) { $view | Add-Member -NotePropertyName '__local' -NotePropertyValue $true }
    $view
}

function Get-NormalForm {
    param([string] $Value)
    # Fold case, treat spaces/underscores as hyphens, and drop a trailing plural 's' so
    # 'Device Test', 'device_test' and 'spec' all reduce onto the same key as their
    # registry spelling. Deliberately crude: the vocabulary is ~30 short kebab-case words.
    $folded = $Value.Trim().ToLowerInvariant() -replace '[\s_]+', '-'
    $folded -replace 's$', ''
}

function Resolve-FacetValue {
    param([string] $Value, [hashtable] $Primary, [hashtable] $Secondary, [string] $SecondaryName)
    $normal = Get-NormalForm $Value
    foreach ($candidate in ($Primary.Keys | Sort-Object)) {
        if ((Get-NormalForm $candidate) -eq $normal) {
            return [pscustomobject]@{ Facet = 'primary'; Value = $candidate; How = 'form' }
        }
    }
    foreach ($candidate in ($Secondary.Keys | Sort-Object)) {
        if ((Get-NormalForm $candidate) -eq $normal) {
            return [pscustomobject]@{ Facet = 'secondary'; Value = $candidate; How = $SecondaryName }
        }
    }
    foreach ($candidate in ($Primary.Keys | Sort-Object)) {
        if ((Get-NormalForm $candidate).Contains($normal) -or $normal.Contains((Get-NormalForm $candidate))) {
            return [pscustomobject]@{ Facet = 'primary'; Value = $candidate; How = 'substring' }
        }
    }
    foreach ($candidate in ($Secondary.Keys | Sort-Object)) {
        if ((Get-NormalForm $candidate).Contains($normal) -or $normal.Contains((Get-NormalForm $candidate))) {
            return [pscustomobject]@{ Facet = 'secondary'; Value = $candidate; How = $SecondaryName }
        }
    }
    return $null
}

try {
    $registryPath = Join-Path $RepoRoot (Get-SzaPath 'documentRegistry' -Relative)
    if (-not (Test-Path -LiteralPath $registryPath)) {
        throw "Registry not found: $registryPath"
    }
    $records = @(Get-Content -LiteralPath $registryPath -Encoding utf8 | Where-Object { $_.Trim() } |
        ForEach-Object { $_ | ConvertFrom-Json })
    # HARNESS-PROFILE rule 18: the local corpus's registry joins the facets when it is declared and
    # present, and is passed over in silence when a clone does not carry it. Its records print with
    # a `local:` prefix so a reader knows the file behind the id is not in every checkout.
    $localValue = [string](Get-SzaProfileValue 'paths.localDocumentRegistry')
    if (-not [string]::IsNullOrWhiteSpace($localValue)) {
        $localPath = if ([IO.Path]::IsPathRooted($localValue)) { $localValue } else {
            Join-Path $RepoRoot ($localValue -replace '/', [IO.Path]::DirectorySeparatorChar)
        }
        if (Test-Path -LiteralPath $localPath -PathType Leaf) {
            $records += @(Get-Content -LiteralPath $localPath -Encoding utf8 | Where-Object { $_.Trim() } |
                ForEach-Object { $_ | ConvertFrom-Json } |
                ForEach-Object { $_ | Add-Member -NotePropertyName '__local' -NotePropertyValue $true -PassThru })
        }
    }

    # A record of neither shape has no name or facet this query can match. When no record has a shape, this query
    # cannot answer from the registry: exit 2 says so, where a "no match" would read as a true negative. A mixed
    # registry is answered from its readable records, and the count of the others is printed above the matches.
    $readable = [System.Collections.Generic.List[object]]::new()
    $skipped = 0
    foreach ($record in $records) {
        switch (Get-SzaRegistryShape $record) {
            'id' { $readable.Add($record) }
            'path' { $readable.Add((ConvertTo-PathView $record)) }
            'policy' { }
            default { $skipped++ }
        }
    }
    if ($readable.Count -eq 0 -and $skipped -gt 0) {
        throw "Registry $registryPath has $skipped record(s) and none carries an 'id' or a 'path': this query reads neither shape (id, title, product_areas, update_triggers; or path, topic, area, triggers). validate.ps1 names each defect."
    }
    $records = @($readable)
    $skipLines = @()
    if ($skipped -gt 0) { $skipLines += "skipped: $skipped record(s) without an id or a path - validate.ps1 names them" }
    if ($Publication -ne 'any') {
        $unstated = @($records | Where-Object { $_.PSObject.Properties['__path'] }).Count
        if ($unstated -gt 0) { $skipLines += "skipped: $unstated path-shaped record(s) state no publication - -Publication cannot judge them" }
    }

    # The vocabulary lists words a caller can re-query with. A trigger sentence of a path-shaped record is not one.
    $sentences = 0
    $triggerSources = @(foreach ($record in $records) {
            if (-not $record.PSObject.Properties['__path']) { $record; continue }
            $words = @($record.update_triggers | Where-Object { $_ -notmatch '\s' })
            $sentences += @($record.update_triggers).Count - $words.Count
            [pscustomobject]@{ update_triggers = $words }
        })
    $areaVocabulary = Get-Vocabulary -Records $records -Field 'product_areas'
    $triggerVocabulary = Get-Vocabulary -Records $triggerSources -Field 'update_triggers'
    $triggerLine = "triggers={0}" -f (Format-Vocabulary $triggerVocabulary)
    if ($sentences -gt 0) { $triggerLine += " (+$sentences trigger sentence(s) not listed: -Trigger or -Query match their words)" }
    $vocabularyLines = @(
        ("areas={0}" -f (Format-Vocabulary $areaVocabulary)),
        $triggerLine
    )

    if ($ListVocabulary) {
        $vocabularyLines | ForEach-Object { Write-Output $_ }
        exit 0
    }

    $findMatches = {
        param([string] $Area, [string] $Trig)
        @($records | Where-Object {
            $record = $_
            $haystack = (($record.id, $record.title, $record.category, $record.audience,
                    $record.product_areas, $record.update_triggers, $record.paths) -join ' ').ToLowerInvariant()
            $textMatch = -not $Query -or $haystack.Contains($Query.ToLowerInvariant())
            $areaMatch = -not $Area -or $record.product_areas -contains $Area
            $isPath = [bool]$record.PSObject.Properties['__path']
            $triggerMatch = -not $Trig -or $record.update_triggers -contains $Trig -or
                ($isPath -and (@($record.update_triggers) -join "`n").ToLowerInvariant().Contains($Trig.ToLowerInvariant()))
            $publicationMatch = $Publication -eq 'any' -or (-not $isPath -and (
                    ($Publication -eq 'public' -and $record.published) -or
                    ($Publication -eq 'internal' -and -not $record.published)))
            $textMatch -and $areaMatch -and $triggerMatch -and $publicationMatch
        })
    }

    # @() around the call, not just inside the scriptblock: a scriptblock that emits an empty
    # array has its output unrolled to nothing, so $hits lands as $null and the .Count reads
    # below throw under any caller running Set-StrictMode. The registry loop dot-sources this
    # set from strict scopes, and the same read exited 2 on every filtered query (S2425).
    $hits = @(& $findMatches $ProductArea $Trigger)
    $resolutionLines = @()

    if ($hits.Count -eq 0 -and ($ProductArea -or $Trigger)) {
        $resolvedArea = $ProductArea
        $resolvedTrigger = $Trigger
        if ($ProductArea) {
            $hit = Resolve-FacetValue -Value $ProductArea -Primary $areaVocabulary -Secondary $triggerVocabulary -SecondaryName 'trigger'
            if ($hit) {
                if ($hit.Facet -eq 'primary') {
                    $resolvedArea = $hit.Value
                    $resolutionLines += "resolved: -ProductArea '$ProductArea' -> area '$($hit.Value)'"
                } else {
                    $resolvedArea = ''
                    $resolvedTrigger = $hit.Value
                    $resolutionLines += "resolved: -ProductArea '$ProductArea' -> trigger '$($hit.Value)'"
                }
            }
        }
        if ($Trigger) {
            $hit = Resolve-FacetValue -Value $Trigger -Primary $triggerVocabulary -Secondary $areaVocabulary -SecondaryName 'area'
            if ($hit) {
                if ($hit.Facet -eq 'primary') {
                    $resolvedTrigger = $hit.Value
                    $resolutionLines += "resolved: -Trigger '$Trigger' -> trigger '$($hit.Value)'"
                } else {
                    $resolvedTrigger = ''
                    $resolvedArea = $hit.Value
                    $resolutionLines += "resolved: -Trigger '$Trigger' -> area '$($hit.Value)'"
                }
            }
        }
        if ($resolutionLines.Count -gt 0) {
            $hits = @(& $findMatches $resolvedArea $resolvedTrigger)
        }
    }

    if ($hits.Count -eq 0) {
        $skipLines | ForEach-Object { Write-Output $_ }
        Write-Host 'No document registry records matched.' -ForegroundColor Yellow
        Write-Host 'Known values (re-query with one of these):' -ForegroundColor Yellow
        $vocabularyLines | ForEach-Object { Write-Output $_ }
        exit 0
    }
    $skipLines | ForEach-Object { Write-Output $_ }
    $resolutionLines | ForEach-Object { Write-Output $_ }
    $hits | Sort-Object id | ForEach-Object {
        $areas = $_.product_areas -join ','
        $triggers = $_.update_triggers -join $(if ($_.PSObject.Properties['__path']) { '; ' } else { ',' })
        $shownId = if ($_.PSObject.Properties.Name -contains '__local') { "local:$($_.id)" } else { $_.id }
        Write-Output ("{0} | {1} | areas={2} | triggers={3}" -f $shownId, $_.title, $areas, $triggers)
    }
    exit 0
} catch {
    Write-Error $_.Exception.Message -ErrorAction Continue
    exit 2
}
