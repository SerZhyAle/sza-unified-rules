#requires -Version 7.0
<#
    document_registry/validate.ps1 and query.ps1 over a throwaway project (CANONR-0235): HARNESS-PROFILE rule 18,
    the local registry of DOC-INTERNAL-QUALITY item K, and the generator and check fields of item W.

    Cases:
      1. item W errors: a half declaration, a missing script, a generator of none, a non-string command and a
         generator on a source record are refused; a full declaration and a source record's own check are not.
      2. item W advisories: a generated record with neither field and a check of none pass with an advisory.
      3. -Strict refuses a generated record with neither field.
      4. a declared local registry is read: its records are counted, a published local record and an id held
         by both registries are refused.
      5. a declared local registry that is absent is passed over in silence.
      6. query.ps1 lists a local record as local:<id>; generate.ps1 never names the key.
      7. validate.ps1 names every defect of a record of neither shape, of a path-shaped record and of a line that is not
         an object, and exits 1 without a throw.
      8. query.ps1 -RepoRoot reads the named repository's own profile and registry, both shapes, and counts the records
         it skips.
      9. query.ps1 refuses a registry none of whose records has a shape it reads (exit 2, the reason named).
      10. generate.ps1 -RepoRoot checks the target profile's map without writing in -Check mode.
      11. query.ps1 matches part of a path record's trigger sentence.
      12. query.ps1 counts trigger sentences instead of listing them, and says that path records state no publication.

    Cases 2 to 6 carry path-shaped records too: a render without commands (advisory, refused under -Strict), `file`,
    `triggers`, a glob, and the ignore and root rows that are not records.

    Builds one scratch project under the profile's tempDir and removes it (-KeepScratch leaves it).
    Exit 0 on success, 1 on a failed case.
#>
param([switch] $KeepScratch)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '../harness/_profile.ps1')

$validate = Join-Path $PSScriptRoot '../harness/document_registry/validate.ps1'
$query = Join-Path $PSScriptRoot '../harness/document_registry/query.ps1'
$generate = Join-Path $PSScriptRoot '../harness/document_registry/generate.ps1'
$failures = 0

function Assert-Case([bool] $Condition, [string] $Case, [string[]] $Output) {
    if ($Condition) {
        Write-Host "PASS $Case"
        return
    }
    Write-Host "FAIL $Case" -ForegroundColor Red
    $Output | ForEach-Object { Write-Host "    $_" }
    $script:failures++
}

function Write-Registry([string] $Path, [object[]] $Records) {
    $lines = @($Records | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 5 })
    [IO.File]::WriteAllText($Path, ($lines -join "`n") + "`n")
}

function New-Record([string] $Id, [hashtable] $Extra = @{}) {
    $record = [ordered]@{
        id = $Id; title = $Id; category = 'technical'; audience = 'developer'; paths = @('docs/page.md')
        published = $false; indexable = $false; product_areas = @('area'); update_triggers = @('trigger')
        generated = $false
    }
    foreach ($key in $Extra.Keys) { $record[$key] = $Extra[$key] }
    return [pscustomobject]$record
}

function New-PathRecord([string] $Path, [hashtable] $Extra = @{}) {
    $record = [ordered]@{ path = $Path; topic = 'Page'; area = 'area'; update_triggers = @('trigger'); role = 'source' }
    foreach ($key in $Extra.Keys) { $record[$key] = $Extra[$key] }
    return [pscustomobject]$record
}

function Invoke-Tool([string] $Script, [string[]] $Arguments = @()) {
    $output = @(& pwsh -NoProfile -File $Script @Arguments 2>&1 | ForEach-Object { "$_".Trim() })
    return [pscustomobject]@{ Code = $LASTEXITCODE; Output = $output }
}

function Invoke-InProcess([string] $Script, [hashtable] $Arguments) {
    # The way spec-preamble.ps1 calls query.ps1, and no process start. -RepoRoot writes the variable; put it back.
    $before = $env:SZA_PROJECT_ROOT
    $output = @(& { Set-StrictMode -Off; & $Script @Arguments *>&1 } | ForEach-Object { "$_".Trim() })
    $code = $LASTEXITCODE
    $env:SZA_PROJECT_ROOT = $before
    return [pscustomobject]@{ Code = $code; Output = $output }
}

$scratch = Join-Path (Get-SzaPath 'tempDir') ('document-registry-tests-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$priorRoot = $env:SZA_PROJECT_ROOT
try {
    foreach ($folder in 'docs', 'dev', 'tools') { New-Item -ItemType Directory -Force -Path (Join-Path $scratch $folder) | Out-Null }
    [IO.File]::WriteAllText((Join-Path $scratch 'docs/page.md'), "# Page`n")
    [IO.File]::WriteAllText((Join-Path $scratch 'dev/note.md'), "# Note`n")
    [IO.File]::WriteAllText((Join-Path $scratch 'dev/other.md'), "# Other note`n")
    [IO.File]::WriteAllText((Join-Path $scratch 'tools/gen.ps1'), "exit 0`n")
    $profilePath = Join-Path $scratch '.sza-profile.json'
    [IO.File]::WriteAllText($profilePath, '{"version":"1"}')
    $env:SZA_PROJECT_ROOT = $scratch
    $tracked = Join-Path $scratch 'docs/DOCUMENT_REGISTRY.jsonl'
    $local = Join-Path $scratch 'dev/DOCUMENT_REGISTRY.jsonl'
    $generator = 'pwsh -NoProfile -File tools/gen.ps1'

    # 1. Item W errors.
    Write-Registry $tracked @(
        (New-Record 'gen-ok' @{ generated = $true; generator = $generator; check = "$generator -Check" })
        (New-Record 'gen-half' @{ generated = $true; generator = $generator })
        (New-Record 'gen-missing-script' @{ generated = $true; generator = 'pwsh -File tools/missing.ps1 and tools/gen.ps1'; check = $generator })
        (New-Record 'gen-generator-none' @{ generated = $true; generator = 'none'; check = $generator })
        (New-Record 'gen-not-string' @{ generated = $true; generator = $generator; check = 5 })
        (New-Record 'src-generator' @{ generator = $generator })
        (New-Record 'src-check' @{ check = 'tools/gen.ps1' })
    )
    $run = Invoke-Tool $validate
    $text = $run.Output -join "`n"
    Assert-Case ($run.Code -eq 1) 'item W errors exit 1' $run.Output
    Assert-Case ($text.Contains("gen-half: generated record has no 'check' field")) 'a half declaration is refused' $run.Output
    Assert-Case ($text.Contains("gen-missing-script: 'generator' names a script that does not exist: tools/missing.ps1")) 'a missing first script is refused' $run.Output
    Assert-Case ($text.Contains("gen-generator-none: 'generator' cannot be none")) 'a generator of none is refused' $run.Output
    Assert-Case ($text.Contains("gen-not-string: 'check' is not a command line")) 'a non-string command is refused' $run.Output
    Assert-Case ($text.Contains("src-generator: carries 'generator' but is not generated")) 'a generator on a source is refused' $run.Output
    Assert-Case (-not ($text -match '(?m)^(gen-ok|src-check):')) 'a full declaration and a source check pass' $run.Output
    Assert-Case ($text.Contains('Document registry FAILED: 5 error(s)')) 'exactly the five refusals' $run.Output

    # 2. Item W advisories.
    Write-Registry $tracked @(
        (New-Record 'gen-ok' @{ generated = $true; generator = $generator; check = "$generator -Check" })
        (New-Record 'gen-bare' @{ generated = $true })
        (New-Record 'gen-check-none' @{ generated = $true; generator = $generator; check = 'none yet: rerun by hand' })
        (New-PathRecord 'docs/page.md' @{ role = 'render' })
    )
    $run = Invoke-Tool $validate
    $text = $run.Output -join "`n"
    Assert-Case ($run.Code -eq 0 -and $text.Contains('Document registry PASS: 4 record(s), 3 advisory')) 'advisories keep the pass' $run.Output
    Assert-Case ($text.Contains("advisory: gen-bare: generated record names no 'generator' and no 'check'")) 'neither field is an advisory' $run.Output
    Assert-Case ($text.Contains('advisory: gen-check-none: render has no drift check')) 'a check of none with its reason is an advisory' $run.Output
    Assert-Case ($text.Contains("advisory: 1 render record(s) do not name both 'generator' and 'check'")) 'path renders without commands are one advisory' $run.Output

    # 3. -Strict.
    $run = Invoke-Tool $validate @('-Strict')
    $text = $run.Output -join "`n"
    Assert-Case ($run.Code -eq 1 -and $text.Contains('Document registry FAILED: 2 error(s)') -and
        $text.Contains("gen-bare: generated record names no 'generator'") -and
        $text.Contains("docs/page.md: render record does not name both 'generator' and 'check'")) '-Strict refuses neither field, keeps none an advisory' $run.Output

    # 4. A declared local registry is read.
    [IO.File]::WriteAllText($profilePath, '{"version":"1","paths":{"localDocumentRegistry":"dev/DOCUMENT_REGISTRY.jsonl"}}')
    Write-Registry $tracked @((New-Record 'tracked-page'))
    Write-Registry $local @(
        (New-Record 'local-note' @{ paths = @('dev/note.md'); product_areas = @('local-area') })
        (New-Record 'tracked-page' @{ paths = @('dev/note.md') })
        (New-Record 'local-published' @{ paths = @('dev/note.md'); published = $true })
    )
    $run = Invoke-Tool $validate
    $text = $run.Output -join "`n"
    Assert-Case ($run.Code -eq 1 -and $text.Contains('Document registry FAILED: 2 error(s)')) 'local registry errors exit 1' $run.Output
    Assert-Case ($text.Contains('local:tracked-page: duplicate id')) 'an id held by both registries is refused' $run.Output
    Assert-Case ($text.Contains('local:local-published: a local registry record is never published')) 'a published local record is refused' $run.Output
    Write-Registry $local @(
        (New-Record 'local-note' @{ paths = @('dev/note.md'); product_areas = @('local-area') })
        [pscustomobject]@{ file = 'dev/other.md'; topic = 'Other note'; area = 'local-area'; triggers = @('the other note changes'); role = 'source' }
        (New-PathRecord 'dev/*.md')
        [pscustomobject]@{ ignore = 'PLAN/'; reason = 'working documents' }
        [pscustomobject]@{ root = 'dev'; reason = 'local corpus' }
    )
    $run = Invoke-Tool $validate
    Assert-Case ($run.Code -eq 0 -and ($run.Output -join "`n") -eq 'Document registry PASS: 1 record(s), 3 local record(s)') 'local records of both shapes are counted, ignore and root rows are not' $run.Output

    # 6. query.ps1 reads the local registry; generate.ps1 never does.
    $run = Invoke-Tool $query @('-ProductArea', 'local-area')
    $text = $run.Output -join "`n"
    Assert-Case ($run.Code -eq 0 -and $text.Contains('local:local-note | local-note | areas=local-area') -and
        $text.Contains('local:dev/other.md | Other note | areas=local-area | triggers=the other note changes')) 'query lists a local record as local:<id>' $run.Output
    Assert-Case (-not (Select-String -LiteralPath $generate -Pattern 'localDocumentRegistry' -SimpleMatch -Quiet)) 'generate.ps1 never reads the local registry' @()

    # 5. A declared local registry that is absent.
    Remove-Item -LiteralPath $local -Force
    $run = Invoke-Tool $validate
    Assert-Case ($run.Code -eq 0 -and ($run.Output -join "`n") -eq 'Document registry PASS: 1 record(s)') 'an absent local registry is passed over in silence' $run.Output

    # 7. Records of neither shape, broken path records and lines that are not objects: each is named, and none throws.
    $foreign = '{"topic":"Page"}'
    $broken = @(
        $foreign, 'null', '[1,2]'
        '{"path":"docs/page.md","area":"x","update_triggers":["t"],"role":"copy"}'
        '{"file":"docs/absent.md","topic":"A","area":"x","role":"source"}'
        '{"path":"docs/page.md","topic":"Page","area":"x","triggers":["t"],"role":"source"}'
        '{"path":"../up.md","topic":"Up","area":"x","triggers":["t"],"role":"source"}'
        '{"ignore":"PLAN/"}'
        '{"path":"dev/note.md","topic":"N","area":"x","triggers":["t"],"role":"source","generator":"pwsh tools/gen.ps1"}'
        '{"path":"dev/*.none","topic":"G","area":"x","triggers":["t"],"role":"source"}'
        '{"path":"dev/other.md","topic":"O","area":"x","triggers":["t"],"role":"render","generator":"tools/absent.ps1","check":"tools/gen.ps1"}'
    )
    [IO.File]::WriteAllText($tracked, ($broken -join "`n") + "`n")
    $run = Invoke-Tool $validate
    $text = $run.Output -join "`n"
    Assert-Case ($run.Code -eq 1 -and $text.Contains('L1: missing id') -and $text.Contains('L2: not a JSON object') -and
        $text.Contains('L3: not a JSON object') -and -not $text.Contains('Exception')) 'records of neither shape and non-object lines are named and not thrown on' $run.Output
    $expected = @(
        'docs/page.md: missing topic', "docs/page.md: role 'copy' is neither source nor render", 'docs/absent.md: file does not exist',
        'docs/absent.md: missing triggers', 'docs/page.md: duplicate record', '../up.md: path escapes repo',
        'L8: an ignore or root row needs a reason', "dev/note.md: carries 'generator' but its role is not render",
        'dev/*.none: no file matches', "dev/other.md: 'generator' names a script that does not exist: tools/absent.ps1")
    $absent = @($expected | Where-Object { -not $text.Contains($_) })
    Assert-Case ($absent.Count -eq 0) 'each defect of a path record is named' (@($absent | ForEach-Object { "not reported: $_" }) + $run.Output)

    # 8. -RepoRoot reads the named repository's own profile and registry; a record of neither shape is skipped and counted.
    $other = Join-Path $scratch 'other'
    New-Item -ItemType Directory -Force -Path (Join-Path $other 'dev') | Out-Null
    [IO.File]::WriteAllText((Join-Path $other '.sza-profile.json'), '{"version":"1","paths":{"documentRegistry":"dev/REG.jsonl"}}')
    $otherLine = New-Record 'other-page' | ConvertTo-Json -Compress -Depth 5
    $pathLine = New-PathRecord 'docs/page.md' @{ update_triggers = @('the page changes') } | ConvertTo-Json -Compress -Depth 5
    [IO.File]::WriteAllText((Join-Path $other 'dev/REG.jsonl'), "$otherLine`n$pathLine`n$foreign`n")
    $run = Invoke-Tool $query @('-RepoRoot', $other, '-Query', 'page')
    $text = $run.Output -join "`n"
    Assert-Case ($run.Code -eq 0 -and $text.Contains('other-page | other-page | areas=area | triggers=trigger') -and
        $text.Contains('docs/page.md | Page | areas=area | triggers=the page changes') -and
        $text.Contains('skipped: 1 record(s) without an id or a path')) 'query -RepoRoot reads that repository''s profile and registry' $run.Output

    # 11. Part of a path record's trigger sentence is enough; the id record's trigger word does not hold it.
    $run = Invoke-InProcess $query @{ RepoRoot = $other; Trigger = 'PAGE chang' }
    $text = $run.Output -join "`n"
    Assert-Case ($run.Code -eq 0 -and $text.Contains('docs/page.md | Page |') -and -not $text.Contains('other-page |')) 'query matches part of a trigger sentence' $run.Output

    # 12. A miss lists words only and counts the sentences; a publication filter cannot judge a path record.
    $run = Invoke-InProcess $query @{ RepoRoot = $other; Query = 'nothing-here'; Publication = 'internal' }
    $text = $run.Output -join "`n"
    Assert-Case ($run.Code -eq 0 -and $text.Contains('No document registry records matched.') -and
        $text.Contains('triggers=trigger(1) (+1 trigger sentence(s) not listed') -and
        $text.Contains('skipped: 1 path-shaped record(s) state no publication')) 'trigger sentences are counted, not listed' $run.Output

    # 9. A registry none of whose records has a shape is not answerable: query exits 2 and says why.
    [IO.File]::WriteAllText($tracked, "$foreign`n$foreign`n")
    $run = Invoke-Tool $query @('-Query', 'page')
    Assert-Case ($run.Code -eq 2 -and ($run.Output -join "`n").Contains("none carries an 'id' or a 'path'")) 'query refuses a registry in another shape' $run.Output

    # 10. generate -RepoRoot reads the target profile before checking its map and does not write in -Check mode.
    New-Item -ItemType Directory -Force -Path (Join-Path $other 'docs') | Out-Null
    $env:SZA_PROJECT_ROOT = $other
    $run = Invoke-Tool $generate @('-MapOnly')
    Assert-Case ($run.Code -eq 0) 'target map baseline generated from its profile' $run.Output
    $targetMapPath = Join-Path $other 'docs/DOCS_MAP.md'
    $mapBefore = [IO.File]::ReadAllText($targetMapPath)
    $env:SZA_PROJECT_ROOT = $scratch
    $run = Invoke-Tool $generate @('-RepoRoot', $other, '-MapOnly', '-Check')
    $text = $run.Output -join "`n"
    Assert-Case ($run.Code -eq 0 -and $text.Contains('Generated document map is current.') -and
        [IO.File]::ReadAllText($targetMapPath) -ceq $mapBefore) 'generate -RepoRoot checks the target profile map without writing' $run.Output

} finally {
    if ($null -eq $priorRoot) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_PROJECT_ROOT = $priorRoot }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}

if ($failures -gt 0) {
    Write-Host "document-registry.tests: $failures case(s) failed" -ForegroundColor Red
    exit 1
}
Write-Host 'document-registry.tests: all cases passed' -ForegroundColor Green
exit 0
