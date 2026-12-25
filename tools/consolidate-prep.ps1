#requires -Version 7.0
<#
.SYNOPSIS
    One-call startup inspection (and optional lock/snapshot) for a canon consolidation round (CANONR-0316).

.DESCRIPTION
    Collects everything a canon consolidation session needs before editing:
      - Optionally acquires tools/contracts-writer-lock.ps1 and commits the opening P:\Contracts snapshot (-Acquire).
      - Runs tools/check-contracts.ps1 -Json once and inspects every open PROPOSAL-*.md (target contract id,
        current version, sibling contract doc vs domain README mirror, SIZE_BUDGET.md, FUNCTION-PARITY links,
        and line endings).
      - Computes the next free _meta/CONSOLIDATION-<yyyy-MM-dd>[b..].md path for today.
      - Classifies open Draft and BlockQuestions tickets in PLAN/spec-catalog.jsonl (attended_do,
        campaign_or_scope, review_candidate).
      - Summarizes pending canon working-tree changes and whether they ship to consumers (deploy preview).

    Read-only by default; pass -Acquire to take the catalog writer lock and snapshot P:\Contracts.

    Exit codes:
      0 - inspection succeeded (and lock acquired if -Acquire), zero catalog errors.
      1 - catalog errors found (CTR-* errors reported).
      2 - missing catalog/script or internal/lock error.
      4 - catalog writer lock is held by another live session (when -Acquire is passed).

.EXAMPLE
    pwsh -NoProfile -File tools/consolidate-prep.ps1
    pwsh -NoProfile -File tools/consolidate-prep.ps1 -Acquire -Json
#>
[CmdletBinding()]
param(
    [string]$CatalogRoot,
    [string]$CanonRoot = (Split-Path $PSScriptRoot -Parent),
    [switch]$Acquire,
    [string]$Ticket = ("consolidation-" + (Get-Date -Format 'yyyy-MM-dd')),
    [string]$LockPath,
    [string]$CheckContractsScript = (Join-Path $PSScriptRoot 'check-contracts.ps1'),
    [switch]$SkipDeployPreview,
    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$filedoCliLib = Join-Path $PSScriptRoot 'harness\lib\filedo-cli.ps1'
if (Test-Path -LiteralPath $filedoCliLib -PathType Leaf) { . $filedoCliLib } # native-guard: runs before the library is loaded
else {
    function Test-SzaFileDoPath {
        param([string]$Path, [string]$PathType = 'Any')
        Test-Path -LiteralPath $Path -PathType $PathType # native-guard: standalone copy without the library
    }
    function Test-SzaFileDoPaths {
        param([AllowEmptyCollection()][object[]]$Path, [string]$PathType = 'Any')
        foreach ($p in $Path) { Test-SzaFileDoPath -Path $p -PathType $PathType }
    }
}

function Invoke-GitCatalogSnapshot {
    param([string]$RepoRoot, [string]$Message)
    if (-not (Test-SzaFileDoPath -Path (Join-Path $RepoRoot '.git'))) {
        return 'no-git'
    }
    for ($attempt = 0; $attempt -lt 2; $attempt++) {
        & git -C $RepoRoot add -A 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            if ($attempt -eq 0) { Wait-SzaFileDoDuration -Duration '2s'; continue }
            throw "git add -A failed in '$RepoRoot' (exit $LASTEXITCODE)"
        }
        $porcelain = @(& git -C $RepoRoot status --porcelain 2>&1)
        if ($LASTEXITCODE -ne 0) {
            if ($attempt -eq 0) { Wait-SzaFileDoDuration -Duration '2s'; continue }
            throw "git status --porcelain failed in '$RepoRoot' (exit $LASTEXITCODE)"
        }
        if ($porcelain.Count -eq 0) { return 'clean' }
        $commitOut = @(& git -C $RepoRoot commit -q -m $Message 2>&1)
        if ($LASTEXITCODE -eq 0) { return 'committed' }
        $joined = ($commitOut | ForEach-Object { "$_" }) -join "`n"
        if ($attempt -eq 0 -and $joined -match 'index\.lock') {
            Wait-SzaFileDoDuration -Duration '2s'
            continue
        }
        throw "git commit failed in '$RepoRoot' (exit $LASTEXITCODE): $joined"
    }
    return 'clean'
}

function Get-PendingPathFromPorcelain([string]$Line) {
    if ($Line.Length -lt 4) { return '' }
    $path = $Line.Substring(3).Trim()
    $arrow = $path.IndexOf(' -> ')
    if ($arrow -ge 0) { $path = $path.Substring($arrow + 4) }
    return ($path.Trim('"') -replace '\\', '/')
}

function Test-CanonPathShips([string]$NormalizedPath) {
    $exempt = @('README.md', 'LICENSE', 'CANON_VERSION', '.claude-plugin/plugin.json', '.gitignore')
    $exemptDirs = @('rules/contrib/history/', 'docs/releases/')
    if ($exempt -contains $NormalizedPath) { return $false }
    foreach ($dir in $exemptDirs) {
        if ($NormalizedPath.StartsWith($dir)) { return $false }
    }
    return $true
}

try {
    if (-not $CatalogRoot) {
        $CatalogRoot = if ($env:SZA_CONTRACTS_ROOT) { $env:SZA_CONTRACTS_ROOT } else { 'P:\Contracts' }
    }
    if (-not (Test-SzaFileDoPath -Path $CatalogRoot -PathType Container)) {
        Write-Error "consolidate-prep: contracts catalog not found at '$CatalogRoot'" -ErrorAction Continue
        exit 2
    }
    $CatalogRoot = (Resolve-SzaFileDoRealPath -Path $CatalogRoot)

    if (-not (Test-SzaFileDoPath -Path $CanonRoot -PathType Container)) {
        Write-Error "consolidate-prep: canon root not found at '$CanonRoot'" -ErrorAction Continue
        exit 2
    }
    $CanonRoot = (Resolve-SzaFileDoRealPath -Path $CanonRoot)

    if (-not (Test-SzaFileDoPath -Path $CheckContractsScript -PathType Leaf)) {
        Write-Error "consolidate-prep: check-contracts script not found at '$CheckContractsScript'" -ErrorAction Continue
        exit 2
    }
    $CheckContractsScript = (Resolve-SzaFileDoRealPath -Path $CheckContractsScript)

    $lockStatus = 'skipped'
    $snapshotState = 'skipped'
    if ($Acquire) {
        $lockScript = Join-Path $PSScriptRoot 'contracts-writer-lock.ps1'
        if (-not (Test-SzaFileDoPath -Path $lockScript -PathType Leaf)) {
            Write-Error "consolidate-prep: lock script not found at '$lockScript'" -ErrorAction Continue
            exit 2
        }
        $lockParams = @{ Acquire = $true; Ticket = $Ticket }
        if ($LockPath) { $lockParams.LockPath = $LockPath }
        $global:LASTEXITCODE = 0
        $lockOut = @(& $lockScript @lockParams 2>&1)
        $lockCode = $LASTEXITCODE
        $lockText = (($lockOut | ForEach-Object { "$_" }) -join "`n").Trim()
        if ($lockCode -eq 4) {
            if ($Json) {
                [pscustomobject]@{
                    catalog = $CatalogRoot; canon = $CanonRoot; ticket = $Ticket
                    lock = 'busy'; lockMessage = $lockText
                } | ConvertTo-Json -Depth 4
            }
            else {
                Write-Output $lockText
            }
            exit 4
        }
        if ($lockCode -ne 0) {
            Write-Error "consolidate-prep: failed to acquire lock (exit $lockCode): $lockText" -ErrorAction Continue
            exit 2
        }
        $lockStatus = $lockText
        $snapshotState = Invoke-GitCatalogSnapshot -RepoRoot $CatalogRoot -Message "Before ${Ticket}: the catalog as found"
    }

    . (Join-Path $PSScriptRoot 'lib\registry-tables.ps1')
    $blocks = @(Read-SzaContractBlocks $CatalogRoot)
    $blocksById = @{}
    $blocksByDomain = @{}
    foreach ($b in $blocks) {
        if (-not $blocksById.ContainsKey($b.id)) { $blocksById[$b.id] = $b }
        if (-not $blocksByDomain.ContainsKey($b.domain)) {
            $blocksByDomain[$b.domain] = New-Object System.Collections.Generic.List[object]
        }
        $blocksByDomain[$b.domain].Add($b)
    }

    $sizeBudgets = @{}
    $budgetFile = Join-Path $CatalogRoot '_meta\SIZE_BUDGET.md'
    if (Test-SzaFileDoPath -Path $budgetFile -PathType Leaf) {
        $budgetLines = if (Test-Path -LiteralPath 'function:Get-SzaFileDoTextLines') { Get-SzaFileDoTextLines -Path $budgetFile } else { Get-Content -LiteralPath $budgetFile }
        foreach ($line in $budgetLines) {
            if ($line -match '^\s*\|\s*`([^`]+)`\s*\|\s*(\d+)\s*\|') {
                $sizeBudgets[($Matches[1] -replace '\\', '/')] = [int]$Matches[2]
            }
        }
    }

    $fpMap = @{}
    $fpDir = Join-Path $CatalogRoot 'function-parity'
    if (Test-SzaFileDoPath -Path $fpDir -PathType Container) {
        $fpFiles = if (Test-Path -LiteralPath 'function:Get-SzaFileDoChildFiles') {
            @(Get-SzaFileDoChildFiles -Path $fpDir -Filter 'family-*.md')
        } else {
            @(Get-ChildItem -LiteralPath $fpDir -Filter 'family-*.md' -File -ErrorAction SilentlyContinue)
        }
        foreach ($fpFile in $fpFiles) {
            $fpLines = if (Test-Path -LiteralPath 'function:Get-SzaFileDoTextLines') { Get-SzaFileDoTextLines -Path $fpFile.FullName } else { Get-Content -LiteralPath $fpFile.FullName }
            foreach ($line in $fpLines) {
                if ($line -notmatch '^\s*\|\s*([A-Z]\d+)\s*\|') { continue }
                $funcId = $Matches[1]
                $cells = @($line.Trim().Trim('|') -split '(?<!\\)\|' | ForEach-Object { $_.Trim() })
                if ($cells.Count -lt 4) { continue }
                $contractCell = $cells[3]
                foreach ($cid in $blocksById.Keys) {
                    if ($contractCell -match "(?<![A-Z0-9-])$([regex]::Escape($cid))(?![A-Z0-9-])") {
                        if (-not $fpMap.ContainsKey($cid)) {
                            $fpMap[$cid] = New-Object System.Collections.Generic.List[string]
                        }
                        if (-not $fpMap[$cid].Contains($funcId)) { $fpMap[$cid].Add($funcId) }
                    }
                }
            }
        }
    }

    $global:LASTEXITCODE = 0
    $rawJson = @(& $CheckContractsScript -CatalogRoot $CatalogRoot -Json 2>&1)
    $checkCode = $LASTEXITCODE
    if ($checkCode -eq 2) {
        Write-Error ("consolidate-prep: check-contracts failed (exit 2): " + (($rawJson | ForEach-Object { "$_" }) -join "`n")) -ErrorAction Continue
        exit 2
    }
    $joinedJson = ($rawJson | ForEach-Object { "$_" }) -join "`n"
    $findings = @()
    if (-not [string]::IsNullOrWhiteSpace($joinedJson)) {
        $parsed = $joinedJson | ConvertFrom-Json
        if ($null -ne $parsed) { $findings = @($parsed) }
    }

    $catalogErrors = @($findings | Where-Object { $_.severity -eq 'error' })
    $catalogWarnings = @($findings | Where-Object { $_.severity -eq 'warn' })

    $openProposalPaths = New-Object System.Collections.Generic.List[string]
    foreach ($w in $catalogWarnings) {
        if ($w.id -eq 'CTR-PROP' -and $w.message -match 'await a decision:\s*(.+)$') {
            foreach ($part in ($Matches[1] -split ',\s*')) {
                $norm = ($part.Trim() -replace '\\', '/')
                if ($norm -and -not $openProposalPaths.Contains($norm)) {
                    $openProposalPaths.Add($norm)
                }
            }
        }
    }

    $utf8NoBom = [Text.UTF8Encoding]::new($false)
    $proposalsInfo = New-Object System.Collections.Generic.List[object]
    $openList = @($openProposalPaths)
    $openIsFile = @(Test-SzaFileDoPaths -Path @($openList | ForEach-Object { Join-Path $CatalogRoot ($_ -replace '/', '\') }) -PathType Leaf)
    $siblingKeys = @($blocksById.Keys)
    $siblingAnswers = @(Test-SzaFileDoPaths -Path @($siblingKeys | ForEach-Object { Join-Path $CatalogRoot "$($blocksById[$_].domain)\$($blocksById[$_].id).md" }) -PathType Leaf)
    $siblingIsFile = @{}
    for ($i = 0; $i -lt $siblingKeys.Count; $i++) { $siblingIsFile[$siblingKeys[$i]] = $siblingAnswers[$i] }
    for ($oi = 0; $oi -lt $openList.Count; $oi++) {
        $rel = $openList[$oi]
        $full = Join-Path $CatalogRoot ($rel -replace '/', '\')
        $domain = ($rel -split '/')[0]
        $title = ''
        $lineEnding = 'unknown'
        $mentionedIds = New-Object System.Collections.Generic.List[string]

        if ($blocksByDomain.ContainsKey($domain)) {
            foreach ($db in $blocksByDomain[$domain]) {
                if (-not $mentionedIds.Contains($db.id)) { $mentionedIds.Add($db.id) }
            }
        }
        if ($openIsFile[$oi]) {
            $rawText = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $full -PreserveEol } else { [IO.File]::ReadAllText($full, $utf8NoBom) }
            $lineEnding = if ($rawText.Contains("`r`n")) { 'CRLF' } else { 'LF' }
            if ($rawText -match '(?m)^#\s+(.+?)\s*$') { $title = $Matches[1] }
            foreach ($cid in ($blocksById.Keys | Sort-Object)) {
                if ($rawText -match "(?<![A-Z0-9-])$([regex]::Escape($cid))(?![A-Z0-9-])") {
                    if (-not $mentionedIds.Contains($cid)) { $mentionedIds.Add($cid) }
                }
            }
        }

        $contractDetails = New-Object System.Collections.Generic.List[object]
        foreach ($cid in $mentionedIds) {
            if (-not $blocksById.ContainsKey($cid)) { continue }
            $b = $blocksById[$cid]
            $readmeRel = "$($b.domain)/README.md"
            $siblingRel = "$($b.domain)/$($b.id).md"
            $siblingExists = $siblingIsFile[$cid]
            $mirrors = @($readmeRel)
            if ($siblingExists) { $mirrors += $siblingRel }

            $budgets = @{}
            foreach ($m in $mirrors) {
                if ($sizeBudgets.ContainsKey($m)) { $budgets[$m] = $sizeBudgets[$m] }
            }
            # WHY: an `if` expression whose branch yields @() returns $null, and a one-item ToArray() unrolls to a
            # scalar; under StrictMode the text report's .Count then throws. Keep it a typed array in every case.
            [string[]]$fpList = @()
            if ($fpMap.ContainsKey($cid)) { $fpList = [string[]]$fpMap[$cid].ToArray() }
            $contractDetails.Add([pscustomobject]@{
                id = $b.id
                version = $b.version
                status = $b.status
                domain = $b.domain
                readme = $readmeRel
                siblingDoc = if ($siblingExists) { $siblingRel } else { $null }
                mirrorFiles = $mirrors
                sizeBudgets = $budgets
                functionParityFunctions = $fpList
            })
        }

        $proposalsInfo.Add([pscustomobject]@{
            path = $rel
            domain = $domain
            title = $title
            lineEnding = $lineEnding
            contracts = $contractDetails.ToArray()
        })
    }

    $today = Get-Date -Format 'yyyy-MM-dd'
    $nextConsolidation = "_meta/CONSOLIDATION-$today.md"
    if (Test-SzaFileDoPath -Path (Join-Path $CatalogRoot ($nextConsolidation -replace '/', '\'))) {
        $picked = $false
        $cands = @(foreach ($code in [int][char]'b'..[int][char]'z') { "_meta/CONSOLIDATION-$today$([char]$code).md" })
        $taken = @(Test-SzaFileDoPaths -Path @($cands | ForEach-Object { Join-Path $CatalogRoot ($_ -replace '/', '\') }))
        for ($i = 0; $i -lt $cands.Count; $i++) {
            $cand = $cands[$i]
            if (-not $taken[$i]) {
                $nextConsolidation = $cand
                $picked = $true
                break
            }
        }
        if (-not $picked) { $nextConsolidation = "_meta/CONSOLIDATION-$today-extra.md" }
    }

    $canonTickets = New-Object System.Collections.Generic.List[object]
    $ledgerFile = Join-Path $CanonRoot 'PLAN\spec-catalog.jsonl'
    if (Test-SzaFileDoPath -Path $ledgerFile -PathType Leaf) {
        $ledgerLines = if (Test-Path -LiteralPath 'function:Get-SzaFileDoTextLines') { Get-SzaFileDoTextLines -Path $ledgerFile } else { Get-Content -LiteralPath $ledgerFile }
        $ledgerRows = @(foreach ($line in $ledgerLines) { if (-not [string]::IsNullOrWhiteSpace($line)) { $line | ConvertFrom-Json } })
        $specFiles = @($ledgerRows | Where-Object { $_.status -in @('Draft', 'BlockQuestions') -and $_.PSObject.Properties['file'] -and $_.file } | ForEach-Object { [string]$_.file })
        $specAnswers = @(Test-SzaFileDoPaths -Path @($specFiles | ForEach-Object { Join-Path $CanonRoot ($_ -replace '/', '\') }) -PathType Leaf)
        $specIsFile = @{}
        for ($i = 0; $i -lt $specFiles.Count; $i++) { $specIsFile[$specFiles[$i]] = $specAnswers[$i] }
        foreach ($row in $ledgerRows) {
            if ($row.status -notin @('Draft', 'BlockQuestions')) { continue }
            $statusNote = if ($row.PSObject.Properties['statusNote']) { [string]$row.statusNote } else { '' }
            $source = if ($row.PSObject.Properties['source']) { [string]$row.source } else { '' }
            $relFile = if ($row.PSObject.Properties['file']) { [string]$row.file } else { '' }
            $title = if ($row.PSObject.Properties['title']) { [string]$row.title } else { '' }

            $cls = 'review_candidate'
            if ($statusNote -match '\bDO:') {
                $cls = 'attended_do'
            }
            elseif ($source -eq 'campaign') {
                $cls = 'campaign_or_scope'
            }
            elseif ($relFile) {
                $specFull = Join-Path $CanonRoot ($relFile -replace '/', '\')
                if ($specIsFile[$relFile]) {
                    $specRaw = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $specFull -PreserveEol } else { [IO.File]::ReadAllText($specFull, $utf8NoBom) }
                    if ($specRaw -match 'no pass takes it by recommendation') {
                        $cls = 'campaign_or_scope'
                    }
                }
            }

            $canonTickets.Add([pscustomobject]@{
                id = [string]$row.id
                name = [string]$row.name
                status = [string]$row.status
                classification = $cls
                source = $source
                file = $relFile
                title = $title
                statusNote = $statusNote
            })
        }
    }

    $deployPreview = $null
    if (-not $SkipDeployPreview -and (Test-SzaFileDoPath -Path (Join-Path $CanonRoot '.git'))) {
        $pending = @(& git -C $CanonRoot status --porcelain 2>$null)
        if ($LASTEXITCODE -eq 0) {
            $changedFiles = @($pending | ForEach-Object { Get-PendingPathFromPorcelain $_ } | Where-Object { $_ })
            $ships = $false
            foreach ($cf in $changedFiles) {
                if (Test-CanonPathShips $cf) { $ships = $true; break }
            }
            $deployPreview = [pscustomobject]@{
                pendingCount = $changedFiles.Count
                shipsToConsumers = $ships
                changedFiles = $changedFiles
            }
        }
    }

    $result = [pscustomobject]@{
        catalog = $CatalogRoot
        canon = $CanonRoot
        ticket = $Ticket
        lock = $lockStatus
        snapshot = $snapshotState
        nextConsolidationFile = $nextConsolidation
        catalogErrorCount = $catalogErrors.Count
        catalogErrors = $catalogErrors
        openProposalCount = $proposalsInfo.Count
        openProposals = $proposalsInfo.ToArray()
        canonTicketCount = $canonTickets.Count
        canonTickets = $canonTickets.ToArray()
        deployPreview = $deployPreview
    }

    if ($Json) {
        $result | ConvertTo-Json -Depth 7
    }
    else {
        "consolidate-prep: catalog=$($result.catalog) lock=$($result.lock) snapshot=$($result.snapshot)"
        "next consolidation record: $($result.nextConsolidationFile)"
        "catalog errors: $($result.catalogErrorCount) | open proposals: $($result.openProposalCount)"
        foreach ($p in $result.openProposals) {
            "  PROPOSAL $($p.path) [$($p.lineEnding)] - $($p.title)"
            foreach ($c in $p.contracts) {
                $fp = if ($c.functionParityFunctions.Count -gt 0) { " fp=[$($c.functionParityFunctions -join ',')]" } else { '' }
                $sb = if ($c.sizeBudgets.Count -gt 0) { ' budget=yes' } else { '' }
                "    contract $($c.id) v$($c.version) ($($c.status)) mirrors=[$($c.mirrorFiles -join ', ')]$fp$sb"
            }
        }
        "canon Draft/BlockQuestions tickets: $($result.canonTicketCount)"
        foreach ($t in $result.canonTickets) {
            "  $($t.id) [$($t.status) / $($t.classification)] $($t.name) ($($t.file))"
        }
        if ($null -ne $result.deployPreview) {
            "deploy preview: $($result.deployPreview.pendingCount) pending path(s), shipsToConsumers=$($result.deployPreview.shipsToConsumers)"
        }
    }

    if ($catalogErrors.Count -gt 0) { exit 1 }
    exit 0
}
catch {
    Write-Error "consolidate-prep (line $($_.InvocationInfo.ScriptLineNumber)): $_" -ErrorAction Continue
    exit 2
}
