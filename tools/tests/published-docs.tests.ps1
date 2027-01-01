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
    Write-Utf8 (Join-Path $scratch 'site/style.css') 'body {}'
    Write-Utf8 (Join-Path $scratch 'site/assets/sza-kit.css') 'body {}'
    Write-Utf8 (Join-Path $scratch 'site/sibling.md') '# Sibling'
    Write-Utf8 (Join-Path $scratch 'site/check.ps1') 'exit 0'
    $rows = foreach ($id in 'S0001', 'S0002', 'S0003', 'S0004', 'S0005', 'S0006') {
        $file = "PLAN/${id}_case.md"
        $stageLine = if ($id -eq 'S0006') { "**Stage:** release-prep-docs`n" } else { '' }
        $extra = switch ($id) {
            'S0003' { "`n## Last Audit`n`n- ``site/assets/sza-kit.css:4`` and ``site/style.css`` changed (sibling record ``site/sibling.md`` unchanged).`n- Unchanged: ``site/sibling.md```n- ``site/sibling.md`` (sibling record, not edited)`n- ``pwsh -File site/check.ps1`` - exit 0`n`n### Risks / untested edge cases`n- Sibling doc ``site/sibling.md`` was not re-checked.`n`n### Criteria coverage`n- EXEMPT: ``site/sibling.md`` | out of scope`n" }
            'S0005' { "`n## Last Audit`n`n- ``site/style.css:1`` changed.`n" }
            default { '' }
        }
        Write-Utf8 (Join-Path $scratch $file) "# ${id}_case`n`n**Status:** In Progress`n$stageLine$extra"
        @{ id = $id; name = "${id}_case"; status = 'In Progress'; priority = 50; file = $file } | ConvertTo-Json -Compress
    }
    Write-Utf8 (Join-Path $scratch 'PLAN/spec-catalog.jsonl') (($rows -join "`n") + "`n")
    Write-Utf8 (Join-Path $scratch 'temp/S0001/pass-a/result.json') '{"files":["site/index.html"]}'
    Write-Utf8 (Join-Path $scratch 'temp/S0002/pass-a/result.json') '{"files":["src/app.cs","PLAN/S0002_case.md"]}'
    Write-Utf8 (Join-Path $scratch 'temp/S0003/pass-a/result.json') '{"files":["PLAN/S0003_case.md"]}'
    Write-Utf8 (Join-Path $scratch 'temp/S0004/pass-a/result.json') '{"files":["site/index.html"]}'
    Write-Utf8 (Join-Path $scratch 'temp/S0004/pass-b/result.json') '{"files":["PLAN/S0004_case.md"]}'

    $env:SZA_PROJECT_ROOT = $scratch
    . (Join-Path $harness '_profile.ps1')
    . (Join-Path $harness 'spec_catalog/_lib.ps1')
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

    $u3 = Get-ReleaseNoteChangedFiles -Id 'S0003' -SpecPath (Join-Path $scratch 'PLAN/S0003_case.md') -Root $scratch
    Assert 'union keeps both sources and ignores exit check lines and sibling/risk/exempt notes' (
        $u3.source -eq 'pass result, audit file references' -and
        ($u3.files -contains 'PLAN/S0003_case.md') -and
        ($u3.files -contains 'site/assets/sza-kit.css') -and
        ($u3.files -contains 'site/style.css') -and
        ($u3.files -notcontains 'site/check.ps1') -and
        ($u3.files -notcontains 'site/sibling.md')
    )
    $u4 = Get-ReleaseNoteChangedFiles -Id 'S0004' -SpecPath (Join-Path $scratch 'PLAN/S0004_case.md') -Root $scratch
    Assert 'multi-pass union lists both pass files' (
        $u4.source -eq 'pass result' -and
        ($u4.files -contains 'site/index.html') -and
        ($u4.files -contains 'PLAN/S0004_case.md')
    )
    $u5 = Get-ReleaseNoteChangedFiles -Id 'S0005' -SpecPath (Join-Path $scratch 'PLAN/S0005_case.md') -Root $scratch
    Assert 'audit-only keeps audit source' (
        $u5.source -eq 'audit file references' -and
        ($u5.files -contains 'site/style.css')
    )
    $refusal3 = (& $gate -Id 'S0003') -join "`n"
    Assert 'partial pass refusal names audit published files only' (
        $LASTEXITCODE -eq 1 -and
        $refusal3.Contains('site/assets/sza-kit.css') -and
        $refusal3.Contains('site/style.css') -and
        -not $refusal3.Contains('site/check.ps1')
    )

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
    Assert 'preamble line says CLOSED and recommends release-prep-docs' (
        (Get-PublishedDocsLine -TicketId 'S0002') -like 'documentation: CLOSED*Release note*release-prep-docs*'
    )

    # CANONR-0812: release-prep-docs stage hold aligns with Get-PublishedDocsOpening (closed, runs, fixes -> held; window-freeze/docsAllowed -> open).
    $stClosed = Read-ReleasePrepState -SpecsDir $specs
    $hClosed = Test-SpecStageHold -Stage 'release-prep-docs' -State $stClosed -TicketId 'S0006'
    Assert 'release-prep-docs held when closed' ($null -ne $hClosed -and $hClosed.reason -ceq 'stage-release-prep-docs')
    $null = Open-ReleasePrepState -SpecsDir $specs -Phase 'runs'
    $stRuns = Read-ReleasePrepState -SpecsDir $specs
    $hRuns = Test-SpecStageHold -Stage 'release-prep-docs' -State $stRuns -TicketId 'S0006'
    Assert 'release-prep-docs held in phase runs' ($null -ne $hRuns -and $hRuns.reason -ceq 'stage-release-prep-docs')
    Assert 'release-prep still offered in phase runs' ($null -eq (Test-SpecStageHold -Stage 'release-prep' -State $stRuns -TicketId 'S0006'))
    $heldRuns = Get-ReleasePrepHeldCounts -SpecsDir $specs -ProjectRoot $scratch -Records @([pscustomobject]@{ id = 'S0006'; status = 'In Progress'; file = 'PLAN/S0006_case.md' }) -State $stRuns
    Assert 'held counts include release-prep-docs in phase runs' ($heldRuns.releasePrep -eq 1 -and ($heldRuns.releasePrepIds -ccontains 'S0006'))
    $null = Add-ReleasePrepDocsAllowance -SpecsDir $specs -Id 'S0006' -Words 'owner allows docs now'
    $stAllowed = Read-ReleasePrepState -SpecsDir $specs
    Assert 'release-prep-docs offered in runs when in docsAllowed' ($null -eq (Test-SpecStageHold -Stage 'release-prep-docs' -State $stAllowed -TicketId 'S0006'))
    $null = Set-ReleasePrepPhase -SpecsDir $specs -Phase 'window-freeze'
    $stFreeze = Read-ReleasePrepState -SpecsDir $specs
    Assert 'release-prep-docs offered in window-freeze' ($null -eq (Test-SpecStageHold -Stage 'release-prep-docs' -State $stFreeze -TicketId 'S0002'))
    $null = Close-ReleasePrepState -SpecsDir $specs -ProjectRoot $scratch

    # CANONR-1578: the publish closes the preparation before the release ticket closes.
    Write-Utf8 (Join-Path $scratch 'site/index.html') 'before'
    $null = Open-ReleasePrepState -SpecsDir $specs -Phase 'gate'
    [IO.File]::SetLastWriteTimeUtc((Join-Path $scratch 'site/index.html'), [datetime]::UtcNow)
    $null = Close-ReleasePrepState -SpecsDir $specs -ClosedBy 'release' -ProjectRoot $scratch
    Assert 'edit inside the window closes after the release' ((Get-Gate 'S0004') -eq 0)
    [IO.File]::SetLastWriteTimeUtc((Join-Path $scratch 'site/index.html'), [datetime]::UtcNow.AddMinutes(5))
    Assert 'edit after the release is refused' ((Get-Gate 'S0004') -eq 1)
    [IO.File]::SetLastWriteTimeUtc((Join-Path $scratch 'site/index.html'), [datetime]::UtcNow.AddDays(-1))
    Assert 'edit before the preparation is refused' ((Get-Gate 'S0004') -eq 1)
    $null = Open-ReleasePrepState -SpecsDir $specs -Phase 'gate'
    [IO.File]::SetLastWriteTimeUtc((Join-Path $scratch 'site/index.html'), [datetime]::UtcNow)
    $null = Close-ReleasePrepState -SpecsDir $specs -ProjectRoot $scratch
    Assert 'a lifted preparation keeps the refusal' ((Get-Gate 'S0004') -eq 1)

    # CANONR-0898: split children of a docsAllowed ticket do not inherit the allowance; unheld ones are named.
    $kids = @(
        [pscustomobject]@{ id = 'S0002'; origin = 'S0001'; kind = 'split'; file = 'PLAN/S0002_case.md' }
        [pscustomobject]@{ id = 'S0004'; origin = 'S0001'; kind = 'finding'; file = 'PLAN/S0004_case.md' }
        [pscustomobject]@{ id = 'S0006'; origin = 'S0001'; kind = 'split'; file = 'PLAN/S0006_case.md' }
    )
    $parentAllowed = [pscustomobject]@{ freezeActive = $false; docsAllowed = @([pscustomobject]@{ id = 'S0001' }) }
    $unheld = @(Get-ReleasePrepUnheldSplitChildren -ProjectRoot $scratch -Records $kids -State $parentAllowed -Id 'S0001')
    Assert 'only the unheld split child is named' (($unheld -join ',') -ceq 'S0002')
    $noAllow = [pscustomobject]@{ freezeActive = $false; docsAllowed = @() }
    Assert 'no warning for a parent outside docsAllowed' (@(Get-ReleasePrepUnheldSplitChildren -ProjectRoot $scratch -Records $kids -State $noAllow -Id 'S0001').Count -eq 0)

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
