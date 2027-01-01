<#
.SYNOPSIS
    Holds the status words of every registry project equal to those of its scheme (CANONR-1574).

.DESCRIPTION
    For each project of <portfolio>/repos.json the resolved grammar.statusVocabulary (declared, or the harness
    default) must hold the same words as `statuses` of the scheme the project uses: its pointer in
    tickets/scheme.json, else its own docs/contracts copy, else the catalog. A difference names the project and the
    words. Fixtures first: a differing word is found, and update.ps1 and bulk-update.ps1 take a word that only the
    profile holds.
#>
$ErrorActionPreference = 'Stop'
$harness = Join-Path (Split-Path -Parent $PSScriptRoot) 'harness'
. (Join-Path $harness 'portfolio/lib/queue-file.ps1')

$failures = [Collections.Generic.List[string]]::new()
function Assert-That([bool] $Condition, [string] $Text) { if (-not $Condition) { $failures.Add($Text) } }
function Write-Text([string] $Path, [string] $Text) {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

# One line per project whose words differ from its scheme.
function Get-VocabularyDifference([string] $PortfolioRoot, [string] $CatalogRoot) {
    $registry = [IO.File]::ReadAllText((Join-Path $PortfolioRoot 'repos.json')) | ConvertFrom-Json -AsHashtable
    $pointerFile = Join-Path $PortfolioRoot 'tickets/scheme.json'
    $pointers = if ([IO.File]::Exists($pointerFile)) { ([IO.File]::ReadAllText($pointerFile) | ConvertFrom-Json -AsHashtable)['projects'] } else { $null }
    $schemes = @{}
    foreach ($repo in @($registry['repos'])) {
        $path = [string]$repo['path']
        if (-not [IO.Directory]::Exists($path)) { continue }
        $file = if ($pointers -and $pointers[$repo['key']]) { [string]$pointers[$repo['key']]['current']['file'] } else { '' }
        if (-not $file -or -not [IO.File]::Exists($file)) {
            $file = Join-Path $path 'docs/contracts/task-flow/scheme/canon-ticket.scheme.json'
            if (-not [IO.File]::Exists($file)) { $file = Join-Path $CatalogRoot 'task-flow/scheme/canon-ticket.scheme.json' }
        }
        if (-not $schemes.ContainsKey($file)) {
            $schemes[$file] = @(([IO.File]::ReadAllText($file) | ConvertFrom-Json -AsHashtable)['statuses'] | ForEach-Object { $_['id'] })
        }
        $words = @(Get-PqRepoProfileValue -RepoPath $path -Section 'grammar' -Key 'statusVocabulary')
        $onlyProfile = @($words | Where-Object { $schemes[$file] -cnotcontains $_ })
        $onlyScheme = @($schemes[$file] | Where-Object { $words -cnotcontains $_ })
        if ($onlyProfile.Count + $onlyScheme.Count -gt 0) {
            "$($repo['key']): only in the profile [$($onlyProfile -join ', ')], only in the scheme [$($onlyScheme -join ', ')]"
        }
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('status-words-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$names = 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_PORTFOLIO_ROOT', 'SZA_SKIP_RELEASE_QUEUE', 'SZA_TICKET_ENGINE',
    'SZA_TICKET_SOURCE', 'SZA_PASS_PREAMBLE', 'SZA_PASS_RESULT'
$saved = @{}
foreach ($n in $names) { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
try {
    $words = @((Get-PqProfileDefaults)['grammar']['statusVocabulary'])
    $root = Join-Path $scratch 'alpha'
    Write-Text "$scratch/catalog/task-flow/scheme/canon-ticket.scheme.json" (@{ statuses = @($words | ForEach-Object { @{ id = $_ } }) } | ConvertTo-Json -Depth 4)
    Write-Text "$scratch/portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = $root }) } | ConvertTo-Json -Depth 4)
    $fixture = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures/ticket-gate-vectors/project.json')) | ConvertFrom-Json -AsHashtable
    $profileData = $fixture.profile
    if (-not $profileData.grammar) { $profileData.grammar = @{} }

    Write-Text "$root/.sza-profile.json" ($profileData | ConvertTo-Json -Depth 8)
    $same = @(Get-VocabularyDifference "$scratch/portfolio" "$scratch/catalog")
    Assert-That ($same.Count -eq 0) "fixture without a difference: $($same -join '; ')"

    $profileData.grammar.statusVocabulary = @($words) + 'Frozen'
    Write-Text "$root/.sza-profile.json" ($profileData | ConvertTo-Json -Depth 8)
    $differs = @(Get-VocabularyDifference "$scratch/portfolio" "$scratch/catalog")
    Assert-That ($differs.Count -eq 1 -and $differs[0] -like 'alpha:*`[Frozen`]*') "one differing word is not named: $($differs -join '; ')"

    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $null) }
    $env:SZA_PROJECT_ROOT = $root
    $env:SZA_PORTFOLIO_ROOT = "$scratch/portfolio"
    $env:SZA_SKIP_RELEASE_QUEUE = '1'
    $env:SZA_TICKET_ENGINE = 'off'
    $id = [string]$fixture.ticket.id
    $row = [ordered]@{ id = $id; name = 'vector'; status = 'Draft'; priority = 50; file = "PLAN/${id}_vector.md"
        created = $fixture.ticket.created; updated = $fixture.ticket.updated }
    Write-Text "$root/PLAN/${id}_vector.md" "# ${id}_vector`n`n**Status:** Draft`n**Complexity:** 5 - a fixture`n"
    Write-Text "$root/PLAN/spec-catalog.jsonl" (($row | ConvertTo-Json -Compress) + "`n")
    Write-Text "$root/PLAN/spec-catalog-archive.jsonl" ''
    foreach ($call in @(@{ script = 'update.ps1'; word = 'Frozen' }, @{ script = 'bulk-update.ps1'; word = 'Draft' }, @{ script = 'bulk-update.ps1'; word = 'Frozen' })) {
        $global:LASTEXITCODE = 0
        $out = & (Join-Path $harness "spec_catalog/$($call.script)") -Id $id -Status $call.word *>&1
        Assert-That ($global:LASTEXITCODE -eq 0) "$($call.script) -Status $($call.word) exited $($global:LASTEXITCODE): $($out -join ' / ')"
        $ledger = [IO.File]::ReadAllText("$root/PLAN/spec-catalog.jsonl")
        Assert-That ($ledger.Contains("`"status`":`"$($call.word)`"")) "$($call.script): the ledger row does not hold $($call.word)"
        $header = [IO.File]::ReadAllText("$root/PLAN/${id}_vector.md")
        Assert-That ($header.Contains("**Status:** $($call.word)")) "$($call.script): the header does not hold $($call.word)"
    }
    foreach ($script in 'bulk-update.ps1', 'select.ps1', 'close-and-log.ps1') {
        $global:LASTEXITCODE = 0
        $out = & (Join-Path $harness "spec_catalog/$script") -Id $id -Status 'Nonsense' *>&1
        Assert-That ($global:LASTEXITCODE -eq 1 -and "$out" -like '*does not belong to the set*') "$script takes an unknown word: $out"
    }
    $out = & (Join-Path $harness 'spec_catalog/select.ps1') -Status 'Frozen' -Format json *>&1
    Assert-That ("$out".Contains($id)) "select.ps1 does not filter by a profile word: $out"

    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    $portfolio = if ($env:SZA_PORTFOLIO_ROOT) { $env:SZA_PORTFOLIO_ROOT } else { Join-Path ([Environment]::GetFolderPath('UserProfile')) '.sza/portfolio' }
    $catalog = if ($env:SZA_CONTRACTS_ROOT) { $env:SZA_CONTRACTS_ROOT } else { 'P:\Contracts' }
    if ([IO.File]::Exists((Join-Path $portfolio 'repos.json'))) {
        foreach ($line in @(Get-VocabularyDifference $portfolio $catalog)) { $failures.Add($line) }
    }
    else { Write-Host "no registry at $portfolio - only the fixtures ran" }
}
finally {
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

foreach ($f in $failures) { Write-Host "FAIL $f" -ForegroundColor Red }
Write-Host "status-vocabulary: $($failures.Count) failures"
if ($failures.Count -gt 0) { exit 1 }
exit 0
