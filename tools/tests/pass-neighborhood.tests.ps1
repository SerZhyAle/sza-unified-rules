<#
    The prefetched ticket neighborhood (CANONR-1203) over a small fixture tree: terms, ranking, the byte cap,
    secrets, the arms, a failing or slow search and the repository facts lines (CANONR-1204).
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$scratchRoot = [IO.Path]::GetFullPath((Join-Path $repo 'temp/CANONR-1203-tests'))
$fixture = Join-Path $scratchRoot ([guid]::NewGuid().ToString('N'))

function Assert-That([bool]$Condition, [string]$Expectation) {
    if (-not $Condition) { throw $Expectation }
}

function Write-Fixture([string]$Path, [string]$Text) {
    $full = Join-Path $fixture $Path
    [void][IO.Directory]::CreateDirectory((Split-Path $full))
    [IO.File]::WriteAllText($full, $Text)
}

$priorRoot = $env:SZA_PROJECT_ROOT
$priorSwitch = $env:SZA_PASS_NEIGHBORHOOD
[void][IO.Directory]::CreateDirectory($fixture)
try {
    $env:SZA_PROJECT_ROOT = $fixture
    . (Join-Path $repo 'tools/harness/_profile.ps1')
    . (Join-Path $repo 'tools/harness/batch/_pass-neighborhood.ps1')

    $request = 'Change `Get-WidgetCount` and widgetTotal in widget-store.ps1, see empty_helper.py. ' +
        'Not -Force, CANONR-0001, CLAUDE.md, result.json, BlockQuestions, `abc`. ' + ('padding ' * 20)
    Write-Fixture 'PLAN/S0001_fixture.md' "# S0001`n`n## 0. Owner request`n`n$request`n`n## 1. Problem`n`nIgnoredTermHere`n"
    $terms = @(Get-SzaPassNeighborhoodTerms ([IO.File]::ReadAllText((Join-Path $fixture 'PLAN/S0001_fixture.md'))))
    Assert-That (($terms -join ',') -ceq 'Get-WidgetCount,widgetTotal,widget-store.ps1,empty_helper.py') "Unexpected terms: $($terms -join ',')"
    Write-Host 'PASS term extraction'

    Write-Fixture 'src/widget-store.ps1' "function Get-WidgetCount {`n    `$widgetTotal = 1`n    `$apiToken = 'widgetTotal-hidden'`n}`n"
    Write-Fixture 'src/other.ps1' "# widgetTotal is read here`n"
    Write-Fixture 'src/empty_helper.py' "pass`n"
    Write-Fixture 'src/my-secret.ps1' "Get-WidgetCount`n"
    Write-Fixture '.env.local' "widgetTotal`n"
    Write-Fixture 'temp/scratch.ps1' "Get-WidgetCount`n"

    $block = @(Get-SzaPassNeighborhood -Root $fixture -SpecPath 'PLAN/S0001_fixture.md')
    $text = $block -join "`n"
    Assert-That ($block.Count -gt 0 -and $block[0].StartsWith('neighborhood (')) 'Expected a block with a header.'
    Assert-That ($block[1] -ceq 'src/widget-store.ps1') "Expected the named file first, got: $($block[1])"
    Assert-That ($text.Contains('src/other.ps1') -and $text.Contains('src/empty_helper.py')) 'Expected content and name hits.'
    Assert-That ($text -notmatch 'my-secret|\.env|scratch\.ps1|PLAN/|hidden') "Expected secrets and excluded folders left out: $text"
    Write-Host 'PASS ranking, secrets and excluded folders'

    foreach ($index in 1..12) {
        Write-Fixture ("src/" + ('n' * 100) + "$index.ps1") ((("Get-WidgetCount widgetTotal " + ('x' * 200) + "`n") * 3))
    }
    $block = @(Get-SzaPassNeighborhood -Root $fixture -SpecPath 'PLAN/S0001_fixture.md')
    $bytes = [Text.Encoding]::UTF8.GetByteCount(($block -join [Environment]::NewLine) + [Environment]::NewLine)
    Assert-That ($block.Count -gt 1 -and $bytes -le 4096) "Expected at most 4096 bytes, got $bytes."
    Assert-That (@($block | Where-Object { $_.StartsWith('  ') -and $_.Length -gt 122 }).Count -eq 0) 'Expected rows of at most 120 characters.'
    Write-Host 'PASS byte cap'

    $ids = 1..40 | ForEach-Object { 'S{0:d4}' -f $_ }
    $env:SZA_PASS_NEIGHBORHOOD = $null
    if ([string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable('SZA_PASS_NEIGHBORHOOD', 'User'))) {
        $control = $ids | Where-Object { -not (Test-SzaPassNeighborhoodArm -Id $_) } | Select-Object -First 1
        Assert-That ($null -ne $control) 'Expected a control-arm id.'
        Assert-That ((Get-SzaPassNeighborhoodText -Id $control -Root $fixture -SpecPath 'PLAN/S0001_fixture.md') -ceq '') 'Expected nothing for the control arm.'
    }
    $env:SZA_PASS_NEIGHBORHOOD = '0'
    Assert-That (@($ids | Where-Object { Test-SzaPassNeighborhoodArm -Id $_ }).Count -eq 0) 'Expected 0 to switch every id off.'
    Assert-That ((Get-SzaPassNeighborhoodText -Id 'S0001' -Root $fixture -SpecPath 'PLAN/S0001_fixture.md') -ceq '') 'Expected nothing when switched off.'
    $env:SZA_PASS_NEIGHBORHOOD = '1'
    Assert-That (@($ids | Where-Object { -not (Test-SzaPassNeighborhoodArm -Id $_) }).Count -eq 0) 'Expected 1 to switch every id on.'
    Write-Host 'PASS arms'

    function Set-FixtureProfile([string]$Commands) {
        Write-Fixture '.sza-profile.json' "{`"schema`":1,`"commands`":{$Commands}}"
        Reset-SzaProfileCache
    }
    Set-FixtureProfile '"compileCheck":"pwsh -File check.ps1"'
    $text = Get-SzaPassNeighborhoodText -Id 'S0001' -Root $fixture -SpecPath 'PLAN/S0001_fixture.md' -NonClaude
    Assert-That ($text.StartsWith('compile gate: pwsh -File check.ps1') -and $text.Contains('neighborhood (')) "Expected the gate above the block: $text"
    Assert-That (-not $text.Contains('rule files')) 'Expected no rules line without .claude/rules.'
    Write-Host 'PASS compile gate declared, no rules folder'

    Set-FixtureProfile '"compileCheck":"","compileCheckSkipReason":"scripts only"'
    $facts = @(Get-SzaPassFacts -Root $fixture -Files @())
    Assert-That (($facts -join '|') -ceq 'compile gate: none declared - scripts only') "Unexpected facts: $($facts -join '|')"
    Write-Host 'PASS compile gate absent with a skip reason'

    Write-Fixture '.claude/rules/source.md' "---`npaths:`n  - `"src/**/*.{ps1,py}`"`n---`n# Source`n"
    Write-Fixture '.claude/rules/docs.md' "---`npaths:`n  - `"docs/**`"`n---`n# Docs`n"
    $text = Get-SzaPassNeighborhoodText -Id 'S0001' -Root $fixture -SpecPath 'PLAN/S0001_fixture.md' -NonClaude
    Assert-That ($text -match '(?m)^rule files covering these files: \.claude/rules/source\.md\r?$') "Expected the matching rule only: $text"
    Write-Host 'PASS rule file matched by a paths: glob'

    $text = Get-SzaPassNeighborhoodText -Id 'S0001' -Root $fixture -SpecPath 'PLAN/S0001_fixture.md'
    Assert-That ($text.StartsWith('compile gate:') -and -not $text.Contains('rule files')) "Expected no rules line for a Claude child: $text"
    Write-Host 'PASS no rules line for a Claude child'

    Write-Fixture 'fake/fail.cmd' "@exit /b 1`r`n"
    Write-Fixture 'fake/slow.cmd' "@ping -n 8 127.0.0.1 >nul`r`n"
    foreach ($fake in 'fail.cmd', 'slow.cmd') {
        $script:fakeExe = Join-Path $fixture "fake/$fake"
        function Resolve-SzaFileDoCli { @{ Exe = $script:fakeExe } }
        $clock = [Diagnostics.Stopwatch]::StartNew()
        Assert-That ((Get-SzaPassNeighborhoodText -Id 'S0001' -Root $fixture -SpecPath 'PLAN/S0001_fixture.md').Contains('neighborhood (') -eq $false) "Expected no block from $fake."
        Assert-That ($clock.Elapsed.TotalSeconds -lt 3.5) "Expected $fake to be cut off."
    }
    Write-Host 'PASS failing and slow search'
} finally {
    $env:SZA_PROJECT_ROOT = $priorRoot
    $env:SZA_PASS_NEIGHBORHOOD = $priorSwitch
    if (-not $KeepScratch -and [IO.Directory]::Exists($fixture)) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
