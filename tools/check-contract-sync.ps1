#requires -Version 7.0
<#
.SYNOPSIS
    Is this repository in sync with the shared contracts it adopted - by its registry rows, its declared
    exceptions, its pointers and its copies of the conformance vectors.

.DESCRIPTION
    Read-only and offline. An exception is a normal answer; an undeclared difference is not. Four findings fail:

      ROW      an adoption row of this repository is behind its contract by a breaking or an additive entry, is
               pending, ahead or unreadable, or its Product cell does not start with the repository key
      PARTIAL  a row says `partial` and no open row of registry section 3 names that contract for this repository
      POINTER  <contractsDir>/<ID>.md (paths.contractsDir, dev/contracts, or docs/contracts) does not name the
               contract's current version in its first 20 lines, or names a contract this repository has no adoption row for
      VECTOR   a file of this repository has the name of a catalog conformance vector and other content (line
               endings are ignored); only names that occur once among the catalog's vectors are compared

    One finding is printed and does not fail: REVIEW, the same comparison for the catalog's reference/ files, which a
    product may adapt. It cannot see code: a row is true only when somebody read the contract against the code.

    It reads tools/contract-lag.ps1 for the row states and runs no git command in the catalog. Designed for a direct
    run in a repository and for `spec-draft.ps1 -Tracking -Check tools/check-contract-sync.ps1`.

    Exit codes: 0 = in sync; 1 = at least one finding that fails; 2 = could not verify.

.PARAMETER RepoRoot
    The repository. Default: SZA_PROJECT_ROOT, then the current folder.

.PARAMETER Product
    The repository key. Default: the key of the portfolio registry record whose path is RepoRoot. A key that is not
    registered yet is accepted (RULES.md section 16 of the catalog): its rows are found by their Product cell, and one
    NOTE line says so.

.PARAMETER Help
    Print this help.

.EXAMPLE
    pwsh -NoProfile -File tools/check-contract-sync.ps1 -RepoRoot P:\WINDOWS\CyrFlip
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = '',
    [string]$Product = '',
    [string]$CatalogRoot = '',
    [string]$PortfolioRoot = '',
    [switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot 'harness/_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

# Registry rows written before the repository key became the first word of the Product cell (REGISTRY section 2).
$legacyNames = @{
    'fms-a' = 'FastMediaSorter Android'; 'fms-web' = 'FastMediaSorter website'; 'fms-lite' = 'FMS Companion'
    'streams-win' = 'StreamsPlayer'; 'cyrflip' = 'CyrFlip(?: website)?'; 'uak' = 'universal-agent-kit'
    'win-suite' = 'SZA Windows Suite'; 'deviceinfo-mob' = 'DeviceInfo Android'; 'canon' = 'sza-unified-rules'
}

function Get-ContentHash([string]$Path) {
    # Latin-1 maps every byte to one character, so dropping CR before LF is safe for a binary file too.
    $text = [Text.Encoding]::Latin1.GetString((Read-SzaFileDoBytes -Path $Path)).Replace("`r`n", "`n")
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::Latin1.GetBytes($text)))
}

function Test-SameContent([string]$Left, [string]$Right) {
    # Byte-identical copies pass via filedo hash; differing hashes fall back to CRLF-normalized bytes (filedo:FILEDO-1171).
    if ((Get-SzaFileDoSha256 -Path $Left -Upper) -ceq (Get-SzaFileDoSha256 -Path $Right -Upper)) { return $true }
    return ((Get-ContentHash $Left) -ceq (Get-ContentHash $Right))
}

try {
    if (-not $RepoRoot) { $RepoRoot = if ($env:SZA_PROJECT_ROOT) { $env:SZA_PROJECT_ROOT } else { (Get-Location).Path } }
    $RepoRoot = [IO.Path]::GetFullPath((Resolve-SzaFileDoRealPath -Path $RepoRoot)).TrimEnd('\', '/')
    if (-not $CatalogRoot) { $CatalogRoot = if ($env:SZA_CONTRACTS_ROOT) { $env:SZA_CONTRACTS_ROOT } else { 'P:\Contracts' } }
    if (-not (Test-SzaFileDoPath -Path $CatalogRoot)) { throw "contracts catalog not found at '$CatalogRoot'" }
    $CatalogRoot = [IO.Path]::GetFullPath((Resolve-SzaFileDoRealPath -Path $CatalogRoot)).TrimEnd('\', '/')
    if (-not $PortfolioRoot) {
        $PortfolioRoot = if ($env:SZA_PORTFOLIO_ROOT) { $env:SZA_PORTFOLIO_ROOT }
                         else { Join-Path ([Environment]::GetFolderPath('UserProfile')) '.sza/portfolio' }
    }
    if (-not $Product) {
        $repos = (Get-SzaFileDoText -Path (Join-Path $PortfolioRoot 'repos.json') -PreserveEol | ConvertFrom-Json).repos
        $Product = [string](@($repos | Where-Object { [IO.Path]::GetFullPath($_.path).TrimEnd('\', '/') -ieq $RepoRoot })[0].key)
        if (-not $Product) { throw "no registered repository at '$RepoRoot'; pass -Product <repository key>" }
    }

    $findings = [Collections.Generic.List[string]]::new()
    $review = [Collections.Generic.List[string]]::new()
    $legacy = $legacyNames[$Product]

    # ---- ROW ----
    $selfProc = @(Get-SzaFileDoProcesses -ProcessId $PID | Select-Object -First 1)
    $pwshExe = if ($selfProc.Count -and $selfProc[0].Path) { $selfProc[0].Path } else { (Get-Process -Id $PID).Path }
    $json = & $pwshExe -NoProfile -File (Join-Path $PSScriptRoot 'contract-lag.ps1') -Json `
        -CatalogRoot $CatalogRoot -PortfolioRoot $PortfolioRoot
    if ($LASTEXITCODE -ne 0) { throw "contract-lag.ps1 exited $LASTEXITCODE" }
    $lag = ($json -join "`n" | ConvertFrom-Json).rows
    $versions = @{}
    foreach ($row in $lag) { if ($row.current) { $versions[$row.contract] = $row.current } }
    # A project may own or adopt a contract before it joins the portfolio registry; the lag report gives such a row no key.
    $ownCell = if ($Product -cmatch '^[a-z][a-z0-9-]*$') { "^$Product(?:\s+\(.*\))?$" } else { '(?!)' }
    $unregistered = $false
    $unkeyed = "^(?:``$([regex]::Escape($Product))``" + $(if ($legacy) { "|$legacy" }) + ')(?: \(|$)'
    $mine = @(foreach ($row in $lag) {
        if ($row.key -ceq $Product) { $row; continue }
        if (-not $row.key -and $row.product -cmatch $ownCell) { $unregistered = $true; $row; continue }
        if (-not $row.key -and $row.product -cmatch $unkeyed) {
            $findings.Add("ROW $($row.contract) '$($row.product)': the Product cell does not start with the key $Product (registry line $($row.line))")
            $row
        }
    })
    if (-not $mine.Count) { throw "no adoption row carries the key '$Product'" }
    foreach ($row in $mine) {
        if ($row.state -in 'pending', 'ahead', 'unparsed' -or $row.lag -in 'breaking', 'additive') {
            $findings.Add("ROW $($row.contract) '$($row.product)': $($row.state) $($row.lag) synced '$($row.synced)' current '$($row.current)' verified $($row.verified)")
        }
    }

    # ---- PARTIAL ----
    . (Join-Path $PSScriptRoot 'lib/registry-tables.ps1')
    $namesMe = "^``?$([regex]::Escape($Product))``?(?:[ ,(]|$)" + $(if ($legacy) { "|^$legacy(?: \(|$)" })
    $excepted = @(foreach ($row in Read-SzaRegistryTables (Join-Path $CatalogRoot '_meta/REGISTRY.md')) {
        if ($row.section -notlike 'Exceptions*' -or $row.cells['Until'] -eq 'closed') { continue }
        if ($row.cells['Product'] -cnotmatch $namesMe) { continue }
        [regex]::Matches($row.cells['Contract'], '`([A-Z][A-Z0-9-]*)`') | ForEach-Object { $_.Groups[1].Value }
    })
    foreach ($row in $mine) {
        if ($row.state -eq 'partial' -and $row.contract -notin $excepted) {
            $findings.Add("PARTIAL $($row.contract) '$($row.product)': no open exception in registry section 3 says what is missing")
        }
    }

    # ---- POINTER ----
    $adopted = @($mine | ForEach-Object contract | Sort-Object -Unique)
    $applies = @($mine | Where-Object state -ne 'n/a' | ForEach-Object contract | Sort-Object -Unique)
    $pointersRel = $null
    $profilePath = Join-Path $RepoRoot '.sza-profile.json'
    if (Test-SzaFileDoPath -Path $profilePath -PathType Leaf) {
        try {
            $prof = Get-SzaFileDoText -Path $profilePath -PreserveEol | ConvertFrom-Json
            if ($prof.paths -and $prof.paths.PSObject.Properties['contractsDir'] -and
                -not [string]::IsNullOrWhiteSpace([string]$prof.paths.contractsDir)) {
                $normCtr = (([string]$prof.paths.contractsDir).Trim() -replace '\\', '/').Trim('/')
                if ($normCtr) { $pointersRel = $normCtr }
            }
        } catch { }
    }
    if (-not $pointersRel) {
        $pointersRel = if (Test-SzaFileDoPath -Path (Join-Path $RepoRoot 'dev/contracts') -PathType Container) { 'dev/contracts' } else { 'docs/contracts' }
    }
    $pointers = Join-Path $RepoRoot $pointersRel
    if (Test-SzaFileDoPath -Path $pointers -PathType Container) {
        foreach ($file in Get-SzaFileDoChildFiles -Path $pointers -Filter '*.md') {
            $id = $file.BaseName
            if (-not $versions.ContainsKey($id)) { continue }
            if ($id -notin $adopted) { $findings.Add("POINTER $($id): $pointersRel/$($file.Name) has no adoption row"); continue }
            if ($id -notin $applies) { continue }
            $head = (Get-SzaFileDoTextLines -Path $file.FullName -Head 20) -join "`n"
            if ($head -notmatch "(?<![\d.])$([regex]::Escape($versions[$id]))(?![\d])") {
                $findings.Add("POINTER $($id): $pointersRel/$($file.Name) does not name the current version $($versions[$id])")
            }
        }
    }

    # ---- VECTOR and REVIEW ----
    $names = @{}
    foreach ($file in Get-SzaFileDoChildFiles -Path $CatalogRoot -Filter '*' -Recurse) {
        $relative = [IO.Path]::GetRelativePath($CatalogRoot, $file.FullName).Replace('\', '/')
        if ($relative -notmatch '^[^/.][^/]*/(?:.+/)?(?:vectors|reference)/|^[^/]+/facet-[^/]+$') { continue }
        if ($relative -match '/proposed-vectors/' -or $file.Extension -in '.md', '.html' -or
            $file.Name -in 'PROVENANCE.txt', 'manifest.json', 'vectors.json', '.gitattributes') { continue }
        if (-not $names.ContainsKey($file.Name)) { $names[$file.Name] = @() }
        $names[$file.Name] += $relative
    }
    $listed = & git -C $RepoRoot ls-files -co --exclude-standard
    if ($LASTEXITCODE -ne 0) { throw "git ls-files failed in '$RepoRoot'" }
    $copies = 0
    $listedList = @($listed)
    $listedExists = @(Test-SzaFileDoPaths -Path @(foreach ($path in $listedList) { Join-Path $RepoRoot $path }))
    for ($li = 0; $li -lt $listedList.Count; $li++) {
        $path = $listedList[$li]
        $name = ($path -split '/')[-1]
        if (-not $names.ContainsKey($name) -or $names[$name].Count -ne 1 -or $path -match '^(?:PLAN|temp)/') { continue }
        $full = Join-Path $RepoRoot $path
        if (-not $listedExists[$li]) { continue }
        $copies++
        $source = $names[$name][0]
        if (Test-SameContent $full (Join-Path $CatalogRoot $source)) { continue }
        if ($source -match '/reference/') { $review.Add("REVIEW $path differs from the catalog's $source") }
        else { $findings.Add("VECTOR $path differs from the catalog's $source") }
    }

    $findings | ForEach-Object { Write-Output $_ }
    $review | ForEach-Object { Write-Output $_ }
    if ($unregistered) { Write-Output "NOTE '$Product' is not registered in the portfolio registry; its rows were found by their Product cell" }
    $total = "$($mine.Count) row(s), $($excepted.Count) exception(s), $copies copied artifact(s), $($review.Count) to review"
    if ($findings.Count) { Write-Output "CONTRACT-SYNC: FAIL - $($Product): $($findings.Count) finding(s); $total"; exit 1 }
    Write-Output "CONTRACT-SYNC: PASS - $($Product): 0 findings; $total"
    exit 0
}
catch {
    Write-Output "CONTRACT-SYNC: could not verify - $($_.Exception.Message)"
    exit 2
}
