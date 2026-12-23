#requires -Version 7.0
<#
    Fast sandbox suite for CANONR-0716 (TASK-FLOW 0.82 section 57 item E): refusal of published documentation while
    working (path and command readers) and at closing, in every release-preparation state, and every line of
    "Never refused". Runs in one process over one throwaway repository; the closing gate runs through its script.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$harness = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'tools/harness'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('published-docs-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:failures = 0
$script:checks = 0

function Write-Utf8([string]$Path, [string]$Text) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}
function Assert($Name, $Condition) {
    $script:checks++
    if ($Condition) { Write-Host "PASS  $Name" } else { Write-Host "FAIL  $Name"; $script:failures++ }
}

$saved = $env:SZA_PROJECT_ROOT
try {
    Write-Utf8 (Join-Path $scratch '.sza-profile.json') (@{ version = '1'; projectName = 'p'; probes = @{ enabled = $false }
            publishedDocs = @{ paths = @('site/', 'README*.md', 'PLAN/', 'temp/', 'CLAUDE.md', 'docs/contracts/'); scripts = @('tools/shot.ps1') } } | ConvertTo-Json -Depth 4)
    $rows = foreach ($id in 'S0001', 'S0002') {
        $file = "PLAN/${id}_case.md"
        Write-Utf8 (Join-Path $scratch $file) "# ${id}_case`n`n**Status:** In Progress`n"
        @{ id = $id; name = "${id}_case"; status = 'In Progress'; priority = 50; file = $file } | ConvertTo-Json -Compress
    }
    Write-Utf8 (Join-Path $scratch 'PLAN/spec-catalog.jsonl') (($rows -join "`n") + "`n")
    Write-Utf8 (Join-Path $scratch 'temp/S0001/pass-a/result.json') '{"files":["site/index.html"]}'
    Write-Utf8 (Join-Path $scratch 'temp/S0002/pass-a/result.json') '{"files":["src/app.cs","PLAN/S0002_case.md"]}'

    $env:SZA_PROJECT_ROOT = $scratch
    . (Join-Path $harness '_profile.ps1')
    . (Join-Path $harness 'spec_catalog/_published-docs.ps1')
    Reset-SzaProfileCache
    $specs = Get-SzaPath 'specsDir'
    $gate = Join-Path $harness 'spec_catalog/check-published-docs.ps1'
    function Get-Gate($Id) { $null = & $gate -Id $Id; return $LASTEXITCODE }

    $never = [ordered]@{
        'release note in the ticket'    = 'PLAN/S0001_case.md'
        'in-program text'               = 'src/strings.resx'
        'evidence picture'              = 'temp/S0001/shot.png'
        'agent rules'                   = 'CLAUDE.md'
        'contracts'                     = 'docs/contracts/X.md'
        'internal engineering document' = 'docs/design/notes.md'
    }
    foreach ($stateName in 'closed', 'runs', 'window-freeze', 'closed again') {
        switch ($stateName) {
            'runs' { $null = Open-ReleasePrepState -SpecsDir $specs }
            'window-freeze' { $null = Set-ReleasePrepPhase -SpecsDir $specs -Phase 'window-freeze' }
            'closed again' { $null = Close-ReleasePrepState -SpecsDir $specs -ProjectRoot $scratch }
        }
        $open = $stateName -eq 'window-freeze'
        Assert "$stateName : documentation open = $open" ((Get-PublishedDocsOpening).open -eq $open)
        Assert "$stateName : published paths are published" ((Test-PublishedDocPath 'site/index.html') -and (Test-PublishedDocPath 'README.ru.md'))
        foreach ($k in $never.Keys) { Assert "$stateName : never refused - $k" (-not (Test-PublishedDocPath $never[$k])) }
        Assert "$stateName : closing gate" ((Get-Gate 'S0001') -eq $(if ($open) { 0 } else { 1 }))
        Assert "$stateName : ticket without published files closes" ((Get-Gate 'S0002') -eq 0)
    }

    foreach ($cmd in 'echo x > site/a.html', 'Set-Content -Path site\a.html -Value x', 'cp shot.png site/img/', 'rm README.md',
        'pwsh -NoProfile -File tools/shot.ps1', './tools/shot.ps1', 'ls; sed -i s/a/b/ README.md') {
        Assert "command refused: $cmd" ($null -ne (Find-PublishedDocsCommandHit -Command $cmd -Root $scratch))
    }
    foreach ($cmd in 'cat site/a.html', 'cp site/a.html temp/a.html', 'git status', 'pwsh -File tools/build.ps1', 'echo site/ > temp/x.txt') {
        Assert "command allowed: $cmd" ($null -eq (Find-PublishedDocsCommandHit -Command $cmd -Root $scratch))
    }

    $null = Add-ReleasePrepDocsAllowance -SpecsDir $specs -Id 'S0001' -Words 'fix the page now'
    Assert 'allowance opens the named ticket' ((Get-Gate 'S0001') -eq 0)
    Assert 'allowance opens only that ticket' (-not (Get-PublishedDocsOpening -TicketId 'S0002').open)
    Assert 'preamble line says CLOSED' ((Get-PublishedDocsLine -TicketId 'S0002') -like 'documentation: CLOSED*Release note*')

    Write-Utf8 (Join-Path $scratch '.sza-profile.json') '{"version":"1","projectName":"p"}'
    Reset-SzaProfileCache
    Assert 'no release boundary declared: nothing adopted' (-not (Test-PublishedDocsAdopted))
}
finally {
    $env:SZA_PROJECT_ROOT = $saved
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Host "published-docs: $($script:checks - $script:failures)/$($script:checks) passed"
if ($script:failures) { exit 1 }
exit 0
