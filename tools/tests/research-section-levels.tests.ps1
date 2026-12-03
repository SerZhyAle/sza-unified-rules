# Tests for CANONR-0323: Get-SpecSectionLines matches ATX headings at any level (## through ######)
# and ends the section at the next heading of the same or higher level, so check-open-items-carried.ps1
# guards tickets written from PLAN/TICKET_TEMPLATE.md (### 3.2 Open questions).
#
# Cases:
#   1. Level-2 section (## Open questions) keeps ### sub-headings and stops at next ##.
#   2. Level-3 section (### 3.2 Open questions) keeps #### sub-headings and stops at sibling ###.
#   3. Level-3 section (### 3.2 Open questions) stops at higher-level ##.
#   4. Level-4 section (#### Open questions) stops at #### or higher.
#   5. check-open-items-carried.ps1 refuses uncarried Status: Open under ### 3.2 Open questions (exit 1)
#      and passes a carried one with an item count rather than "No research / open-questions section" (exit 0).
#
# Touches: throwaway repo under $env:TEMP (removed unless -KeepScratch).

[CmdletBinding()]
param(
    [switch] $KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$researchLib = Join-Path $repoRoot 'tools\harness\spec_catalog\_research-items.ps1'
$carriedGate = Join-Path $repoRoot 'tools\harness\spec_catalog\check-open-items-carried.ps1'

. $researchLib

$script:Passed = 0
$script:Failed = 0

function Assert-True {
    param([bool] $Condition, [string] $Name, [string] $Detail = '')
    if ($Condition) {
        $script:Passed++
        Write-Output "PASS: $Name"
    } else {
        $script:Failed++
        Write-Output "FAIL: $Name$(if ($Detail) { " - $Detail" })"
    }
}

$pattern = Get-ResearchSectionHeadingPattern

# Case 1: ## Open questions keeps ### inside and stops at next ##
$lines1 = @(
    '# TESTPR-0001',
    '## 1. Problem',
    'text',
    '## 2. Open questions',
    '### Sub-group',
    '- **Q1.** Status: Open',
    '## 3. Plan',
    '- **After.** Status: Open'
)
$sec1 = @(Get-SpecSectionLines -Lines $lines1 -HeadingPattern $pattern)
$texts1 = @($sec1 | ForEach-Object { $_.Text })
Assert-True ($sec1.Count -eq 2 -and $texts1[0] -eq '### Sub-group' -and $texts1[1] -eq '- **Q1.** Status: Open') `
    'Case 1: ## section keeps ### sub-heading and stops at next ##' `
    "got count=$($sec1.Count) texts=[$($texts1 -join ' | ')]"

# Case 2: ### 3.2 Open questions keeps #### inside and stops at ### 3.3
$lines2 = @(
    '# TESTPR-0001',
    '## 3. Approach',
    '### 3.1 Scope',
    'scope text',
    '### 3.2 Open questions',
    '#### Detail',
    '- **Q2.** Status: Open',
    '### 3.3 Owner inputs (Approval gate)',
    '- **After.** Status: Open'
)
$sec2 = @(Get-SpecSectionLines -Lines $lines2 -HeadingPattern $pattern)
$texts2 = @($sec2 | ForEach-Object { $_.Text })
Assert-True ($sec2.Count -eq 2 -and $texts2[0] -eq '#### Detail' -and $texts2[1] -eq '- **Q2.** Status: Open') `
    'Case 2: ### section keeps #### sub-heading and stops at sibling ###' `
    "got count=$($sec2.Count) texts=[$($texts2 -join ' | ')]"

# Case 3: ### 3.2 Open questions stops at higher-level ## 4. Next
$lines3 = @(
    '# TESTPR-0001',
    '## 3. Approach',
    '### 3.2 Open questions',
    '- **Q3.** Status: Open',
    '## 4. Next',
    '- **After.** Status: Open'
)
$sec3 = @(Get-SpecSectionLines -Lines $lines3 -HeadingPattern $pattern)
$texts3 = @($sec3 | ForEach-Object { $_.Text })
Assert-True ($sec3.Count -eq 1 -and $texts3[0] -eq '- **Q3.** Status: Open') `
    'Case 3: ### section stops at higher-level ##' `
    "got count=$($sec3.Count) texts=[$($texts3 -join ' | ')]"

# Case 4: #### Open questions stops at #### or higher
$lines4 = @(
    '# TESTPR-0001',
    '### 3.2 Notes',
    '#### Open questions',
    '- **Q4.** Status: Open',
    '#### Other notes',
    '- **After.** Status: Open'
)
$sec4 = @(Get-SpecSectionLines -Lines $lines4 -HeadingPattern $pattern)
$texts4 = @($sec4 | ForEach-Object { $_.Text })
Assert-True ($sec4.Count -eq 1 -and $texts4[0] -eq '- **Q4.** Status: Open') `
    'Case 4: #### section stops at sibling ####' `
    "got count=$($sec4.Count) texts=[$($texts4 -join ' | ')]"

# Case 5: end-to-end check-open-items-carried.ps1 on ### 3.2 Open questions
$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ("sza-research-levels-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
try {
    New-Item -ItemType Directory -Path (Join-Path $scratch 'PLAN') -Force | Out-Null
    $profileJson = @{
        project = @{ name = 'TestProj'; shortName = 'TESTPR' }
    } | ConvertTo-Json -Depth 4
    Set-Content -LiteralPath (Join-Path $scratch '.sza-profile.json') -Value $profileJson -Encoding UTF8

    $catalogLines = @(
        (@{ id = 'S0001'; name = 'uncarried'; status = 'In Progress'; file = 'PLAN/S0001_uncarried.md' } | ConvertTo-Json -Compress),
        (@{ id = 'S0002'; name = 'carried';   status = 'In Progress'; file = 'PLAN/S0002_carried.md' } | ConvertTo-Json -Compress)
    )
    Set-Content -LiteralPath (Join-Path $scratch 'PLAN\spec-catalog.jsonl') -Value $catalogLines -Encoding UTF8

    $uncarriedSpec = @(
        '# S0001_uncarried',
        '**Status:** In Progress',
        '## 3. Approach',
        '### 3.2 Open questions',
        '- **Should we cache?** Status: Open',
        '### 3.3 Owner inputs (Approval gate)',
        '- **Related tickets:** none'
    ) -join "`n"
    Set-Content -LiteralPath (Join-Path $scratch 'PLAN\S0001_uncarried.md') -Value $uncarriedSpec -Encoding UTF8

    $carriedSpec = @(
        '# S0002_carried',
        '**Status:** In Progress',
        '## 3. Approach',
        '### 3.2 Open questions',
        '- **Should we cache?** Status: Open',
        '  - Carrier: S0001',
        '### 3.3 Owner inputs (Approval gate)',
        '- **Related tickets:** none'
    ) -join "`n"
    Set-Content -LiteralPath (Join-Path $scratch 'PLAN\S0002_carried.md') -Value $carriedSpec -Encoding UTF8

    $prevRoot = $env:SZA_PROJECT_ROOT
    try {
        $env:SZA_PROJECT_ROOT = $scratch
        $outUncarried = & pwsh -NoProfile -File $carriedGate -Id S0001 2>&1
        $ecUncarried = $LASTEXITCODE
        $textUncarried = ($outUncarried | Out-String)
        Assert-True ($ecUncarried -eq 1 -and $textUncarried -match 'FAIL S0001') `
            'Case 5a: check-open-items-carried.ps1 refuses uncarried open item under ### 3.2' `
            "exit=$ecUncarried out=$textUncarried"

        $outCarried = & pwsh -NoProfile -File $carriedGate -Id S0002 2>&1
        $ecCarried = $LASTEXITCODE
        $textCarried = ($outCarried | Out-String)
        Assert-True ($ecCarried -eq 0 -and $textCarried -match 'Research section: 1 item\(s\); every open one names a carrier\.') `
            'Case 5b: check-open-items-carried.ps1 sees carried open item under ### 3.2' `
            "exit=$ecCarried out=$textCarried"
    } finally {
        if ($null -eq $prevRoot) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue }
        else { $env:SZA_PROJECT_ROOT = $prevRoot }
    }
} finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Output "Summary: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failed -gt 0) { exit 1 }
exit 0
