#requires -Version 7.0
<#
.SYNOPSIS
    Close a canon consolidation round from a decision manifest: render, verify, draft owed tickets,
    write CONSOLIDATION-<date>.md, snapshot P:\Contracts, release the lock, and optionally deploy (CANONR-0316).

.DESCRIPTION
    Reads a JSON manifest describing the decisions already edited into P:\Contracts and any owed Draft tickets,
    then performs the mechanical closeout steps in order:
      1. Runs tools/check-contracts.ps1 -Render (skipped in -DryRun).
      2. Runs tools/check-contracts.ps1 -Json and refuses on any error, or on open proposals unless -AllowOpen.
      3. Runs git -C <CatalogRoot> -c core.whitespace=cr-at-eol diff --check (when .git exists).
      4. Files each owed Draft ticket via tools/harness/portfolio/spec-draft.ps1 (skipped in -DryRun).
      5. Writes the next free _meta/CONSOLIDATION-<date>[b..].md in UTF-8 LF without trailing spaces.
      6. Re-runs tools/check-contracts.ps1 and diff --check to verify the generated record.
      7. Commits the closing snapshot in P:\Contracts and releases tools/contracts-writer-lock.ps1.
      8. Runs deploy.ps1 -Yes only when -Deploy is passed.

    Manifest JSON fields:
      title (required string)        - short round title for heading and commit subject
      decisions (required array)     - each: { proposal, applied, alternative, produced }
      date (optional yyyy-MM-dd)     - defaults to today
      ticket (optional string)       - defaults to consolidation-<date>
      summary (optional string)      - custom intro text (otherwise generated from round facts)
      owed (optional array)          - each: { project, slug, text, summary }
      otherConsumersNote (optional)  - bullet text for remaining consumers
      commitMessage (optional)       - defaults to "<ticket>: <title>"

    Exit codes:
      0 - closeout (and optional deploy) succeeded, or -DryRun passed.
      1 - gate failure, trailing whitespace, open proposal without -AllowOpen, draft failure, commit/lock/deploy failure.
      2 - missing or invalid manifest, catalog, or tool script.

.EXAMPLE
    pwsh -NoProfile -File tools/consolidate-close.ps1 -ManifestPath temp/round.json -DryRun
    pwsh -NoProfile -File tools/consolidate-close.ps1 -ManifestPath temp/round.json -Deploy
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ManifestPath,
    [string]$CatalogRoot,
    [string]$CanonRoot = (Split-Path $PSScriptRoot -Parent),
    [string]$LockPath,
    [string]$CheckContractsScript = (Join-Path $PSScriptRoot 'check-contracts.ps1'),
    [string]$SpecDraftScript = (Join-Path $PSScriptRoot 'harness\portfolio\spec-draft.ps1'),
    [string]$DeployScript = (Join-Path (Split-Path $PSScriptRoot -Parent) 'deploy.ps1'),
    [switch]$AllowOpen,
    [switch]$Deploy,
    [switch]$DryRun,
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

function Get-OptionalProp([object]$Obj, [string]$Name, $Default = $null) {
    if ($null -eq $Obj) { return $Default }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $Default }
    return $prop.Value
}

function Get-NextConsolidationRel([string]$CatalogRootPath, [string]$DateStr) {
    $rel = "_meta/CONSOLIDATION-$DateStr.md"
    if (-not (Test-SzaFileDoPath -Path (Join-Path $CatalogRootPath ($rel -replace '/', '\')))) {
        return $rel
    }
    $cands = @(foreach ($code in [int][char]'b'..[int][char]'z') { "_meta/CONSOLIDATION-$DateStr$([char]$code).md" })
    $taken = @(Test-SzaFileDoPaths -Path @($cands | ForEach-Object { Join-Path $CatalogRootPath ($_ -replace '/', '\') }))
    for ($i = 0; $i -lt $cands.Count; $i++) {
        if (-not $taken[$i]) { return $cands[$i] }
    }
    return "_meta/CONSOLIDATION-$DateStr-extra.md"
}

function Invoke-CatalogCheck([string]$Script, [string]$CatRoot) {
    $global:LASTEXITCODE = 0
    $jsonOut = @(& $Script -CatalogRoot $CatRoot -Json 2>&1)
    $jsonCode = $LASTEXITCODE
    $joined = ($jsonOut | ForEach-Object { "$_" }) -join "`n"
    if ($jsonCode -eq 2) {
        throw "check-contracts -Json returned exit 2: $joined"
    }
    $findings = @()
    if (-not [string]::IsNullOrWhiteSpace($joined)) {
        $parsed = $joined | ConvertFrom-Json
        if ($null -ne $parsed) { $findings = @($parsed) }
    }
    $errors = @($findings | Where-Object { $_.severity -eq 'error' })
    $warnings = @($findings | Where-Object { $_.severity -eq 'warn' })
    $openProps = New-Object System.Collections.Generic.List[string]
    foreach ($w in $warnings) {
        if ($w.id -eq 'CTR-PROP' -and $w.message -match 'await a decision:\s*(.+)$') {
            foreach ($part in ($Matches[1] -split ',\s*')) {
                $norm = ($part.Trim() -replace '\\', '/')
                if ($norm -and -not $openProps.Contains($norm)) { $openProps.Add($norm) }
            }
        }
    }

    $errLines = @($errors | ForEach-Object { "$($_.severity) $($_.id) $($_.path) - $($_.message)" })
    [pscustomobject]@{
        exitCode = $jsonCode
        errors = $errors
        warnings = $warnings
        openProposals = $openProps.ToArray()
        summaryLine = "$($errors.Count) error(s), $($warnings.Count) warning(s), $($openProps.Count) open proposal(s)"
        rawText = ($errLines -join "`n").Trim()
    }
}

function Escape-Cell([string]$Text) {
    return (($Text -replace '\r?\n', ' ').Trim() -replace '\|', '\|')
}

try {
    if (-not (Test-SzaFileDoPath -Path $ManifestPath -PathType Leaf)) {
        Write-Error "consolidate-close: manifest not found at '$ManifestPath'" -ErrorAction Continue
        exit 2
    }
    $ManifestPath = (Resolve-SzaFileDoRealPath -Path $ManifestPath)

    if (-not $CatalogRoot) {
        $CatalogRoot = if ($env:SZA_CONTRACTS_ROOT) { $env:SZA_CONTRACTS_ROOT } else { 'P:\Contracts' }
    }
    if (-not (Test-SzaFileDoPath -Path $CatalogRoot -PathType Container)) {
        Write-Error "consolidate-close: contracts catalog not found at '$CatalogRoot'" -ErrorAction Continue
        exit 2
    }
    $CatalogRoot = (Resolve-SzaFileDoRealPath -Path $CatalogRoot)

    if (-not (Test-SzaFileDoPath -Path $CheckContractsScript -PathType Leaf)) {
        Write-Error "consolidate-close: check-contracts script not found at '$CheckContractsScript'" -ErrorAction Continue
        exit 2
    }
    $CheckContractsScript = (Resolve-SzaFileDoRealPath -Path $CheckContractsScript)

    $utf8NoBom = [Text.UTF8Encoding]::new($false)
    $manifestText = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $ManifestPath -PreserveEol } else { [IO.File]::ReadAllText($ManifestPath, $utf8NoBom) }
    $manifest = $manifestText | ConvertFrom-Json
    $title = [string](Get-OptionalProp $manifest 'title' '')
    if ([string]::IsNullOrWhiteSpace($title)) {
        Write-Error "consolidate-close: manifest missing non-empty 'title'" -ErrorAction Continue
        exit 2
    }
    if ($null -eq $manifest.PSObject.Properties['decisions']) {
        Write-Error "consolidate-close: manifest missing 'decisions' array" -ErrorAction Continue
        exit 2
    }
    $decisions = @($manifest.decisions)
    foreach ($d in $decisions) {
        foreach ($reqField in @('proposal', 'applied', 'alternative', 'produced')) {
            if ([string]::IsNullOrWhiteSpace([string](Get-OptionalProp $d $reqField ''))) {
                Write-Error "consolidate-close: decision entry missing '$reqField'" -ErrorAction Continue
                exit 2
            }
        }
    }

    $dateStr = [string](Get-OptionalProp $manifest 'date' (Get-Date -Format 'yyyy-MM-dd'))
    $ticket = [string](Get-OptionalProp $manifest 'ticket' "consolidation-$dateStr")
    $commitMessage = [string](Get-OptionalProp $manifest 'commitMessage' "${ticket}: $title")
    $owedList = @()
    $owedProp = Get-OptionalProp $manifest 'owed' $null
    if ($null -ne $owedProp) {
        $owedList = @($owedProp)
        foreach ($o in $owedList) {
            foreach ($reqField in @('project', 'slug', 'text')) {
                if ([string]::IsNullOrWhiteSpace([string](Get-OptionalProp $o $reqField ''))) {
                    Write-Error "consolidate-close: owed entry missing '$reqField'" -ErrorAction Continue
                    exit 2
                }
            }
        }
    }

    if ($owedList.Count -gt 0 -and -not $DryRun -and -not (Test-SzaFileDoPath -Path $SpecDraftScript -PathType Leaf)) {
        Write-Error "consolidate-close: spec-draft script not found at '$SpecDraftScript'" -ErrorAction Continue
        exit 2
    }
    if ($Deploy -and -not $DryRun -and -not (Test-SzaFileDoPath -Path $DeployScript -PathType Leaf)) {
        Write-Error "consolidate-close: deploy script not found at '$DeployScript'" -ErrorAction Continue
        exit 2
    }

    # 1. Render registry mirrors (skipped in DryRun).
    $renderText = 'skipped (DryRun)'
    $renderExit = 0
    if (-not $DryRun) {
        $global:LASTEXITCODE = 0
        $renderOut = @(& $CheckContractsScript -CatalogRoot $CatalogRoot -Render 2>&1)
        $renderExit = $LASTEXITCODE
        $renderText = (($renderOut | ForEach-Object { "$_" }) -join '; ').Trim()
        if ($renderExit -ne 0) {
            Write-Error "consolidate-close: check-contracts -Render failed (exit $renderExit): $renderText" -ErrorAction Continue
            exit 1
        }
    }

    # 2. Check catalog errors and open proposals.
    $chk = Invoke-CatalogCheck -Script $CheckContractsScript -CatRoot $CatalogRoot
    if ($chk.exitCode -ne 0 -or $chk.errors.Count -gt 0) {
        Write-Error "consolidate-close: check-contracts found errors (exit $($chk.exitCode)):`n$($chk.rawText)" -ErrorAction Continue
        exit 1
    }
    if (-not $AllowOpen -and $chk.openProposals.Count -gt 0) {
        Write-Error ("consolidate-close: open proposals remain (pass -AllowOpen to override): " + ($chk.openProposals -join ', ')) -ErrorAction Continue
        exit 1
    }

    # 3. Trailing-whitespace check on P:\Contracts.
    $hasGit = (Test-SzaFileDoPath -Path (Join-Path $CatalogRoot '.git'))
    $diffCheckExit = 0
    if ($hasGit) {
        $dcOut = @(& git -C $CatalogRoot -c core.whitespace=cr-at-eol diff --check 2>&1)
        $diffCheckExit = $LASTEXITCODE
        if ($diffCheckExit -ne 0) {
            $dcText = (($dcOut | ForEach-Object { "$_" }) -join "`n").Trim()
            Write-Error "consolidate-close: git diff --check failed (exit $diffCheckExit):`n$dcText" -ErrorAction Continue
            exit 1
        }
    }

    $nextConsRel = Get-NextConsolidationRel -CatalogRootPath $CatalogRoot -DateStr $dateStr
    if ($DryRun) {
        $dryObj = [pscustomobject]@{
            dryRun = $true
            catalog = $CatalogRoot
            ticket = $ticket
            consolidationFile = $nextConsRel
            openProposalCount = $chk.openProposals.Count
            owedCount = $owedList.Count
            deploy = [bool]$Deploy
        }
        if ($Json) { $dryObj | ConvertTo-Json -Depth 4 }
        else {
            "consolidate-close DRY RUN: consolidationFile=$nextConsRel owed=$($owedList.Count) openProposals=$($chk.openProposals.Count) deploy=$([bool]$Deploy)"
        }
        exit 0
    }

    # 4. File owed Draft tickets.
    $drafted = New-Object System.Collections.Generic.List[object]
    # spec-draft runs in this process and leaves SZA_PROJECT_ROOT on the project it drafted into.
    $prevProjectRoot = $env:SZA_PROJECT_ROOT
    foreach ($o in $owedList) {
        $proj = [string]$o.project
        $slug = [string]$o.slug
        $body = ([string]$o.text) -replace "`r`n", "`n"
        $summaryText = [string](Get-OptionalProp $o 'summary' '')
        if ([string]::IsNullOrWhiteSpace($summaryText)) {
            $summaryText = (($body -split "`n" | Where-Object { $_.Trim() } | Select-Object -First 1) ?? '').Trim()
        }
        $tmpFile = Join-Path ([IO.Path]::GetTempPath()) ("sza-consolidate-draft-" + [guid]::NewGuid().ToString('N') + '.txt')
        try {
            if (Test-Path -LiteralPath 'function:Set-SzaFileDoText') { Set-SzaFileDoText -Path $tmpFile -Content $body -Replace }
            else { [IO.File]::WriteAllText($tmpFile, $body, $utf8NoBom) }
            $global:LASTEXITCODE = 0
            # spec-draft prints its drafted line with Write-Host (the information stream), so 6>&1 is part of the capture.
            $sdOut = @(& $SpecDraftScript -Project $proj -Slug $slug -TextFile $tmpFile 2>&1 6>&1)
            $sdExit = $LASTEXITCODE
            $sdText = ($sdOut | ForEach-Object { "$_" }) -join "`n"
            if ($sdExit -ne 0) {
                Write-Error "consolidate-close: spec-draft failed for '$proj' ($slug, exit $sdExit):`n$sdText" -ErrorAction Continue
                exit 1
            }
            if (-not ($sdText -match 'drafted\s+[^:\s]+:([^\s]+)\s+file=([^\s]+)\s+priority=([^\s]+)\s+pq=([^\s]+)')) {
                Write-Error "consolidate-close: spec-draft printed no drafted line for '$proj' ($slug):`n$sdText" -ErrorAction Continue
                exit 1
            }
            $tid = $Matches[1]; $tfile = $Matches[2]; $tprio = $Matches[3]; $tpq = $Matches[4]
            $drafted.Add([pscustomobject]@{
                project = $proj; id = $tid; slug = $slug; file = $tfile
                priority = $tprio; pq = $tpq; summary = $summaryText
            })
        }
        finally {
            $env:SZA_PROJECT_ROOT = $prevProjectRoot
            if (Test-SzaFileDoPath -Path $tmpFile) {
                if (Test-Path -LiteralPath 'function:Remove-SzaFileDoItem') { Remove-SzaFileDoItem -Path $tmpFile -Permanent -NoUndo -IgnoreErrors }
                else { Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    # 5. Write CONSOLIDATION-<date>[b..].md in UTF-8 LF without trailing spaces.
    $roundSuffix = if ($nextConsRel -match 'CONSOLIDATION-\d{4}-\d{2}-\d{2}([a-z]+)?\.md$') {
        if ($Matches[1]) { $Matches[1] } else { '' }
    } else { '' }
    $customSummary = [string](Get-OptionalProp $manifest 'summary' '')
    if ([string]::IsNullOrWhiteSpace($customSummary)) {
        $customSummary = "Portfolio owner's order of $dateStr to accept open recommendations in the contracts and the canon. Canon session. $($decisions.Count) proposal decision(s) were **applied by recommendation**; the owner may overrule any decision via a new dated amendment."
    }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("# Round of ${dateStr}${roundSuffix} - $title")
    $lines.Add('')
    $lines.Add($customSummary.Trim())
    $lines.Add('')
    $lines.Add('| Proposal | Applied by recommendation | Alternative | Produced |')
    $lines.Add('| --- | --- | --- | --- |')
    foreach ($d in $decisions) {
        $pCell = Escape-Cell ([string]$d.proposal)
        $aCell = Escape-Cell ([string]$d.applied)
        $altCell = Escape-Cell ([string]$d.alternative)
        $prodCell = Escape-Cell ([string]$d.produced)
        $lines.Add("| $pCell | $aCell | $altCell | $prodCell |")
    }
    $lines.Add('')
    $lines.Add('## Evidence')
    $lines.Add('')
    $lines.Add("- ``pwsh -NoProfile -File tools/check-contracts.ps1 -Render``: exit ``$renderExit`` ($renderText).")
    $lines.Add("- ``pwsh -NoProfile -File tools/check-contracts.ps1``: exit ``$($chk.exitCode)``, ``$($chk.errors.Count) error(s)``, ``$($chk.openProposals.Count) open`` ($($chk.summaryLine)).")
    if ($hasGit) {
        $lines.Add("- ``git -C $CatalogRoot -c core.whitespace=cr-at-eol diff --check``: exit ``$diffCheckExit``.")
    }
    $lines.Add('')
    $lines.Add('## What products owe')
    $lines.Add('')
    if ($drafted.Count -eq 0) {
        $lines.Add('- No new product Draft tickets were required by this round.')
    }
    else {
        foreach ($dr in $drafted) {
            $idPart = if ($dr.id) { "**$($dr.project):$($dr.id)**" } else { "**$($dr.project)**" }
            $filePart = if ($dr.file) { " (``$($dr.file)``)" } else { '' }
            $pqPart = if ($dr.pq) { " [``pq=$($dr.pq)``]" } else { '' }
            $lines.Add("- ${idPart}${filePart}${pqPart}: $($dr.summary)")
        }
    }
    $otherNote = [string](Get-OptionalProp $manifest 'otherConsumersNote' '')
    if (-not [string]::IsNullOrWhiteSpace($otherNote)) {
        $lines.Add("- $($otherNote.Trim())")
    }

    $cleanedLines = @($lines | ForEach-Object { $_.TrimEnd() })
    $consContent = ($cleanedLines -join "`n") + "`n"
    $consFullPath = Join-Path $CatalogRoot ($nextConsRel -replace '/', '\')
    if (Test-Path -LiteralPath 'function:Set-SzaFileDoText') { Set-SzaFileDoText -Path $consFullPath -Content $consContent -Replace }
    else { [IO.File]::WriteAllText($consFullPath, $consContent, $utf8NoBom) }

    # 6. Re-verify catalog after writing the consolidation record.
    $chk2 = Invoke-CatalogCheck -Script $CheckContractsScript -CatRoot $CatalogRoot
    if ($chk2.exitCode -ne 0 -or $chk2.errors.Count -gt 0) {
        Write-Error "consolidate-close: post-write check-contracts failed (exit $($chk2.exitCode)):`n$($chk2.rawText)" -ErrorAction Continue
        exit 1
    }
    if ($hasGit) {
        $dc2Out = @(& git -C $CatalogRoot -c core.whitespace=cr-at-eol diff --check 2>&1)
        if ($LASTEXITCODE -ne 0) {
            Write-Error ("consolidate-close: post-write diff --check failed:`n" + (($dc2Out | ForEach-Object { "$_" }) -join "`n")) -ErrorAction Continue
            exit 1
        }
    }

    # 7. Commit closing catalog snapshot.
    $commitState = 'no-git'
    if ($hasGit) {
        $committed = $false
        for ($attempt = 0; $attempt -lt 2; $attempt++) {
            & git -C $CatalogRoot add -A 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) {
                if ($attempt -eq 0) { Wait-SzaFileDoDuration -Duration '2s'; continue }
                Write-Error "consolidate-close: git add -A failed (exit $LASTEXITCODE)" -ErrorAction Continue
                exit 1
            }
            $porcelain = @(& git -C $CatalogRoot status --porcelain 2>&1)
            if ($porcelain.Count -eq 0) {
                $commitState = 'clean'
                $committed = $true
                break
            }
            $cmOut = @(& git -C $CatalogRoot commit -q -m $commitMessage 2>&1)
            if ($LASTEXITCODE -eq 0) {
                $commitState = 'committed'
                $committed = $true
                break
            }
            $cmText = ($cmOut | ForEach-Object { "$_" }) -join "`n"
            if ($attempt -eq 0 -and $cmText -match 'index\.lock') {
                Wait-SzaFileDoDuration -Duration '2s'
                continue
            }
            Write-Error "consolidate-close: closing catalog commit failed (exit $LASTEXITCODE): $cmText" -ErrorAction Continue
            exit 1
        }
        if (-not $committed) {
            Write-Error 'consolidate-close: closing catalog commit failed after retry' -ErrorAction Continue
            exit 1
        }
    }

    # 8. Release catalog writer lock.
    $lockScript = Join-Path $PSScriptRoot 'contracts-writer-lock.ps1'
    $relParams = @{ Release = $true }
    if ($LockPath) { $relParams.LockPath = $LockPath }
    $global:LASTEXITCODE = 0
    $relOut = @(& $lockScript @relParams 2>&1)
    $relExit = $LASTEXITCODE
    $relText = (($relOut | ForEach-Object { "$_" }) -join "`n").Trim()
    if ($relExit -ne 0) {
        Write-Error "consolidate-close: lock release failed (exit $relExit): $relText" -ErrorAction Continue
        exit 1
    }

    # 9. Optional deploy.
    $deployResult = [pscustomobject]@{ requested = [bool]$Deploy; exitCode = $null; output = '' }
    if ($Deploy) {
        $global:LASTEXITCODE = 0
        $depOut = @(& $DeployScript -Yes 2>&1)
        $depExit = $LASTEXITCODE
        $depText = (($depOut | ForEach-Object { "$_" }) -join "`n").Trim()
        $deployResult = [pscustomobject]@{ requested = $true; exitCode = $depExit; output = $depText }
        if ($depExit -ne 0) {
            Write-Error "consolidate-close: deploy failed (exit $depExit):`n$depText" -ErrorAction Continue
            exit 1
        }
    }

    $outObj = [pscustomobject]@{
        catalog = $CatalogRoot
        ticket = $ticket
        consolidationFile = $nextConsRel
        renderExit = $renderExit
        checkExit = $chk2.exitCode
        openProposals = @($chk2.openProposals)
        commit = $commitState
        lockRelease = $relText
        drafted = $drafted.ToArray()
        deploy = $deployResult
    }
    if ($Json) {
        $outObj | ConvertTo-Json -Depth 6
    }
    else {
        "consolidate-close: OK ($nextConsRel, commit=$commitState, lock=$relText)"
        foreach ($dr in $drafted) {
            "  drafted $($dr.project):$($dr.id) file=$($dr.file) pq=$($dr.pq)"
        }
        if ($Deploy) { "  deploy: exit $($deployResult.exitCode)" }
    }
    exit 0
}
catch {
    Write-Error "consolidate-close (line $($_.InvocationInfo.ScriptLineNumber)): $_" -ErrorAction Continue
    exit 2
}
