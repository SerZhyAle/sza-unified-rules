<#
.SYNOPSIS
    Generate DOCS_MAP.md and sitemap.xml from the document registry.

.DESCRIPTION
    Exit codes: 0 = generated or current, 1 = generated output drifted in -Check mode, 2 = invalid invocation.
#>
[CmdletBinding()]
param(
    [switch] $Check,
    [switch] $MapOnly,
    [string] $RepoRoot = ''
)

# -RepoRoot names the repository to read and write, so its profile supplies paths.documentRegistry.
# Pin it for this process before loading the profile, matching query.ps1 and validate.ps1.
if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
    if (-not (Test-Path -LiteralPath $RepoRoot -PathType Container)) {
        Write-Error "-RepoRoot is not a folder: $RepoRoot" -ErrorAction Continue
        exit 2
    }
    $RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path
    $env:SZA_PROJECT_ROOT = $RepoRoot
}
. (Join-Path $PSScriptRoot '..\_profile.ps1')
if ([string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot = Get-SzaProjectRoot }

$ErrorActionPreference = 'Stop'

function Get-PagePermalink {
    <#
        S1803: a page declares its own address in its front matter, and that declaration is the only
        place the address cannot drift from what the site actually serves. A file that declares none
        is not a page - that is what lets a user-facing group hold an authoring checklist beside its
        guides without the checklist reaching search.
    #>
    param([string] $Path)
    $head = @(Get-Content -LiteralPath $Path -TotalCount 12 -Encoding utf8 -ErrorAction SilentlyContinue)
    if ($head.Count -eq 0) { return $null }
    foreach ($line in $head) {
        if ($line -match '^\s*permalink:\s*(\S+)\s*$') { return $Matches[1].Trim("'", '"') }
    }
    return $null
}

function Get-RecordFiles {
    <#
        Resolve one record's path patterns to its files, minus the ones the record deliberately
        withholds. Each file carries its repository-relative path and the address its page declares
        ($null for a file that declares none); the caller decides what to do with them.
    #>
    param([object] $Record, [string] $RepoRoot)
    $excluded = @()
    if ($Record.PSObject.Properties.Name -contains 'sitemap_exclude') {
        $excluded = @($Record.sitemap_exclude | ForEach-Object { $_.path })
    }
    $files = [System.Collections.Generic.List[object]]::new()
    foreach ($pattern in @($Record.paths)) {
        $full = Join-Path $RepoRoot $pattern
        foreach ($file in @(Get-ChildItem -Path $full -File -ErrorAction SilentlyContinue)) {
            $relative = $file.FullName.Substring($RepoRoot.Length).TrimStart('\', '/').Replace('\', '/')
            if ($excluded -contains $relative) { continue }
            [void]$files.Add([pscustomobject]@{ Path = $relative; Address = (Get-PagePermalink -Path $file.FullName) })
        }
    }
    return $files
}

function Get-SourceDates {
    <#
        CANONR-0271, HARNESS-PROFILE rule 19: the date each source file last changed, as the
        sitemap's lastmod (PROMOTION section 3). A committed file is dated by the last commit that
        touched it (`git log -1 --format=%cs -- <path>`); a file with uncommitted changes, or not
        committed yet, by today, the date its commit will carry - so a generation committed the same
        day leaves -Check green. Two git processes in all, never one per page: one history walk over
        the files' folders, the first date per path winning, and one status call. Returns a map from
        the repository-relative path to yyyy-MM-dd, or $null outside a git work tree.
    #>
    param([string] $RepoRoot, [string[]] $Files)
    $dates = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ($Files.Count -eq 0) { return $dates }
    if (-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) { return $null }
    $priorEncoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
        $prefix = @(& git -C $RepoRoot rev-parse --show-prefix 2>$null)
        if ($LASTEXITCODE -ne 0) { return $null }
        # git prints paths from the top of the work tree; the registry's are from the project root.
        $prefix = if ($prefix.Count -gt 0) { [string]$prefix[0] } else { '' }
        $wanted = [System.Collections.Generic.HashSet[string]]::new([string[]]$Files, [System.StringComparer]::OrdinalIgnoreCase)
        $folders = @($Files | ForEach-Object { $d = [IO.Path]::GetDirectoryName($_); if ($d) { $d.Replace('\', '/') } else { '.' } } |
            Sort-Object -Unique)
        $date = $null
        foreach ($line in @(& git -C $RepoRoot -c core.quotepath=off log --no-renames --format='%x01%cs' --name-only -- @folders 2>$null)) {
            if ($line.StartsWith([char]1)) { $date = $line.Substring(1); continue }
            if (-not $line -or -not $date -or -not $line.StartsWith($prefix)) { continue }
            $path = $line.Substring($prefix.Length)
            if ($wanted.Contains($path) -and -not $dates.ContainsKey($path)) { $dates[$path] = $date }
        }
        $today = (Get-Date).ToString('yyyy-MM-dd')
        # -z: no quoting, and a rename's entry is followed by its old path as an entry of its own.
        $status = (@(& git -C $RepoRoot status --porcelain -z --untracked-files=all -- @folders 2>$null) -join "`n").Split([char]0)
        for ($i = 0; $i -lt $status.Count; $i++) {
            $entry = $status[$i]
            if ($entry.Length -lt 4) { continue }
            if ($entry[0] -in 'R', 'C') { $i++ }
            $path = $entry.Substring(3)
            if (-not $path.StartsWith($prefix)) { continue }
            $path = $path.Substring($prefix.Length)
            if ($wanted.Contains($path)) { $dates[$path] = $today }
        }
        return $dates
    } finally {
        [Console]::OutputEncoding = $priorEncoding
    }
}

function Get-NewestDate {
    param([object] $Dates, [string[]] $Paths)
    if ($null -eq $Dates) { return $null }
    $newest = $null
    foreach ($path in $Paths) {
        if (-not $path -or -not $Dates.ContainsKey($path)) { continue }
        if ($null -eq $newest -or [string]::CompareOrdinal($Dates[$path], $newest) -gt 0) { $newest = $Dates[$path] }
    }
    return $newest
}

function Set-GeneratedFile {
    param([string] $Path, [string] $Content)
    $current = if (Test-Path -LiteralPath $Path) { Get-Content -LiteralPath $Path -Raw -Encoding utf8 } else { $null }
    if ($current -eq $Content) { return $false }
    if (-not $Check) { [IO.File]::WriteAllText($Path, $Content, [Text.UTF8Encoding]::new($false)) }
    return $true
}

try {
    $registryPath = (Join-Path $RepoRoot (Get-SzaPath 'documentRegistry' -Relative))
    $records = @(Get-Content -LiteralPath $registryPath -Encoding utf8 | Where-Object { $_.Trim() } |
        ForEach-Object { $_ | ConvertFrom-Json } | Sort-Object category, title)
    $map = [System.Text.StringBuilder]::new()
    [void]$map.AppendLine('---')
    [void]$map.AppendLine('layout: default')
    [void]$map.AppendLine('title: Project Documentation Map')
    [void]$map.AppendLine('permalink: /docs/DOCS_MAP.html')
    [void]$map.AppendLine('---')
    [void]$map.AppendLine()
    [void]$map.AppendLine('# Project Documentation Map')
    [void]$map.AppendLine()
    [void]$map.AppendLine(('Generated from `{0}`. Do not edit this file by hand.' -f (Get-SzaPath 'documentRegistry' -Relative)))
    foreach ($group in ($records | Group-Object category)) {
        [void]$map.AppendLine()
        [void]$map.AppendLine(('## {0}' -f $group.Name))
        [void]$map.AppendLine()
        [void]$map.AppendLine('| Document group | Audience | Published | Product areas | Files |')
        [void]$map.AppendLine('|---|---|---|---|---|')
        foreach ($record in ($group.Group | Sort-Object title)) {
            $files = (@($record.paths) -join '<br>') -replace '\|', '\\|'
            $areas = @($record.product_areas) -join ', '
            [void]$map.AppendLine(('| {0} | {1} | {2} | {3} | `{4}` |' -f $record.title, $record.audience, $record.published, $areas, $files))
        }
    }
    $mapContent = $map.ToString()
    if ($MapOnly) {
        $mapDrift = Set-GeneratedFile -Path (Join-Path $RepoRoot 'docs/DOCS_MAP.md') -Content $mapContent
        if ($Check -and $mapDrift) { Write-Host 'Generated document map is stale.' -ForegroundColor Red; exit 1 }
        $message = if ($Check) { 'Generated document map is current.' } else { 'Generated document map written.' }
        Write-Host $message -ForegroundColor Green
        exit 0
    }
    $sitemap = [System.Text.StringBuilder]::new()
    [void]$sitemap.AppendLine('<?xml version="1.0" encoding="UTF-8"?>')
    [void]$sitemap.AppendLine('<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">')
    $siteBase = ([string](Get-SzaProfileValue 'site.baseUrl')).TrimEnd('/')
    $indexable = @($records | Where-Object { $_.published -and $_.indexable })
    # CANONR-0271: every indexable record's files, read once; their dates feed lastmod.
    $recordFiles = @{}
    foreach ($record in $indexable) { $recordFiles[[string]$record.id] = @(Get-RecordFiles -Record $record -RepoRoot $RepoRoot) }
    $dates = $null
    if ([bool](Get-SzaProfileValue 'site.sitemapLastmod')) {
        $allFiles = @($recordFiles.Values | ForEach-Object { $_ } | ForEach-Object { $_.Path } | Sort-Object -Unique)
        $dates = Get-SourceDates -RepoRoot $RepoRoot -Files $allFiles
    }
    # The date of an address is the newest date among the files that declare it.
    $addressFiles = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[string]]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($file in @($recordFiles.Values | ForEach-Object { $_ })) {
        if (-not $file.Address) { continue }
        if (-not $addressFiles.ContainsKey($file.Address)) { $addressFiles[$file.Address] = [System.Collections.Generic.List[string]]::new() }
        $addressFiles[$file.Address].Add($file.Path)
    }
    function Add-Lastmod([string] $Address, [object] $Record) {
        if ($null -eq $dates) { return }
        $date = if ($addressFiles.ContainsKey($Address)) { Get-NewestDate -Dates $dates -Paths $addressFiles[$Address] } else { $null }
        # An entry point no file declares takes the newest date of its record's files.
        if (-not $date -and $Record) { $date = Get-NewestDate -Dates $dates -Paths @($recordFiles[[string]$Record.id] | ForEach-Object { $_.Path }) }
        if ($date) { [void]$sitemap.AppendLine("    <lastmod>$date</lastmod>") }
    }
    # S1803: addresses this pass already announced, so the page-expansion pass below does not repeat
    # a group's entry point or any of its translated siblings.
    $announced = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($record in ($indexable | Sort-Object url)) {
        $localized = $record.localized_urls
        if (-not $localized) {
            # Single-language record: one entry, no hreflang cluster to describe.
            [void]$sitemap.AppendLine('  <url>')
            [void]$sitemap.AppendLine("    <loc>$siteBase$($record.url)</loc>")
            Add-Lastmod -Address ([string]$record.url) -Record $record
            [void]$sitemap.AppendLine('  </url>')
            [void]$announced.Add([string]$record.url)
            continue
        }
        # Translated record: every language is its own indexable page, and each entry repeats the
        # whole cluster including a self-reference - a version listed only as someone else's
        # alternate is routinely left unindexed.
        $langs = @($record.languages | Where-Object { $localized.PSObject.Properties.Name -contains $_ })
        $default = if ($langs -contains 'en') { 'en' } else { $langs[0] }
        foreach ($lang in $langs) {
            [void]$sitemap.AppendLine('  <url>')
            [void]$sitemap.AppendLine("    <loc>$siteBase$($localized.$lang)</loc>")
            Add-Lastmod -Address ([string]$localized.$lang) -Record $record
            foreach ($alt in $langs) {
                [void]$sitemap.AppendLine(('    <xhtml:link rel="alternate" hreflang="{0}" href="{1}{2}"/>' -f $alt, $siteBase, $localized.$alt))
            }
            [void]$sitemap.AppendLine(('    <xhtml:link rel="alternate" hreflang="x-default" href="{0}{1}"/>' -f $siteBase, $localized.$default))
            [void]$sitemap.AppendLine('  </url>')
            [void]$announced.Add([string]$localized.$lang)
        }
    }
    # S1803: the loop above announces one address per record - the group's entry point. Every other
    # page the group holds was built by the site, answered on its own address and was announced to
    # nobody: 52 of the site's 71 pages, measured 2026-08-18. This pass announces them, taking each
    # address from the page itself rather than from the record, and skipping the ones the record
    # deliberately withholds. Language alternates are deliberately not derived here - the repository
    # carries three locale-naming conventions and choosing between them belongs to S1211.
    $expanded = [System.Collections.Generic.List[string]]::new()
    foreach ($record in $indexable) {
        foreach ($address in @($recordFiles[[string]$record.id] | Where-Object { $_.Address } | ForEach-Object { $_.Address })) {
            if ($announced.Contains($address)) { continue }
            if ($expanded.Contains($address)) { continue }
            [void]$expanded.Add($address)
        }
    }
    foreach ($address in ($expanded | Sort-Object)) {
        [void]$sitemap.AppendLine('  <url>')
        [void]$sitemap.AppendLine("    <loc>$siteBase$address</loc>")
        Add-Lastmod -Address $address -Record $null
        [void]$sitemap.AppendLine('  </url>')
    }
    [void]$sitemap.AppendLine('</urlset>')
    $mapDrift = Set-GeneratedFile -Path (Join-Path $RepoRoot 'docs/DOCS_MAP.md') -Content $mapContent
    $siteDrift = Set-GeneratedFile -Path (Join-Path $RepoRoot 'sitemap.xml') -Content ($sitemap.ToString())
    if ($Check -and ($mapDrift -or $siteDrift)) { Write-Host 'Generated document views are stale.' -ForegroundColor Red; exit 1 }
    $message = if ($Check) { 'Generated document views are current.' } else { 'Generated document views written.' }
    Write-Host $message -ForegroundColor Green
    exit 0
} catch {
    Write-Error $_.Exception.Message -ErrorAction Continue
    exit 2
}
