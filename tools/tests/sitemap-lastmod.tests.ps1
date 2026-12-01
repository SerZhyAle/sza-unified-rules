#requires -Version 7.0
<#
    document_registry/generate.ps1, the sitemap lastmod (CANONR-0271, HARNESS-PROFILE rule 19), over a throwaway git
    repository whose commits carry fixed dates.

    Cases:
      1. each sitemap <url> gets a lastmod equal to its source's last commit date, and an address no file declares
         the newest date of its record's files.
      2. -Check right after a generation exits 0.
      3. a changed or untracked source is dated today.
      4. site.sitemapLastmod false writes no lastmod.
      5. outside a git work tree no lastmod is written and the generator exits 0.

    Builds one scratch repository under the profile's tempDir and removes it (-KeepScratch leaves it).
    Exit 0 on success, 1 on a failed case.
#>
param([switch] $KeepScratch)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '../harness/_profile.ps1')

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
        id = $Id; title = $Id; category = 'technical'; audience = 'developer'; paths = @()
        published = $true; indexable = $true; product_areas = @('area'); update_triggers = @('trigger')
        generated = $false
    }
    foreach ($key in $Extra.Keys) { $record[$key] = $Extra[$key] }
    return [pscustomobject]$record
}

function Invoke-Tool([string] $Script, [string[]] $Arguments = @()) {
    $output = @(& pwsh -NoProfile -File $Script @Arguments 2>&1 | ForEach-Object { "$_".Trim() })
    return [pscustomobject]@{ Code = $LASTEXITCODE; Output = $output }
}

$scratch = Join-Path (Get-SzaPath 'tempDir') ('sitemap-lastmod-tests-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$git = Join-Path $scratch 'repo'
$priorRoot = $env:SZA_PROJECT_ROOT
$priorCeiling = $env:GIT_CEILING_DIRECTORIES
try {
    # A git repository with four pages committed on fixed dates; the second record's ru page declares no address.
    foreach ($folder in 'docs', 'p', 'l') { New-Item -ItemType Directory -Force -Path (Join-Path $git $folder) | Out-Null }
    $profilePath = Join-Path $git '.sza-profile.json'
    [IO.File]::WriteAllText($profilePath, '{"version":"1","site":{"baseUrl":"https://example.invalid"}}')
    $env:SZA_PROJECT_ROOT = $git
    Write-Registry (Join-Path $git 'docs/DOCUMENT_REGISTRY.jsonl') @(
        (New-Record 'single' @{ paths = @('p/*.md'); url = '/a.html' })
        (New-Record 'translated' @{ paths = @('l/*.md'); url = '/l/en.html'
            languages = @('en', 'ru'); localized_urls = [ordered]@{ en = '/l/en.html'; ru = '/l/ru.html' } })
    )
    function Write-Page([string] $Path, [string] $Permalink, [string] $Body = 'Text') {
        $head = if ($Permalink) { "---`npermalink: $Permalink`n---`n" } else { '' }
        [IO.File]::WriteAllText((Join-Path $git $Path), "$head$Body`n")
    }
    function Invoke-Commit([string] $Path, [string] $Date) {
        $env:GIT_AUTHOR_DATE = "${Date}T12:00:00+00:00"; $env:GIT_COMMITTER_DATE = $env:GIT_AUTHOR_DATE
        & git -C $git -c core.autocrlf=false add -- $Path
        & git -C $git -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -q --no-verify -m $Path | Out-Null
    }
    & git -C $git init -q
    Write-Page 'p/a.md' '/a.html'; Invoke-Commit 'p/a.md' '2026-01-02'
    Write-Page 'p/b.md' '/b.html'; Invoke-Commit 'p/b.md' '2026-01-05'
    Write-Page 'l/en.md' '/l/en.html'; Invoke-Commit 'l/en.md' '2026-02-01'
    Write-Page 'l/ru.md' ''; Invoke-Commit 'l/ru.md' '2026-02-03'
    Remove-Item Env:GIT_AUTHOR_DATE, Env:GIT_COMMITTER_DATE
    $sitemapPath = Join-Path $git 'sitemap.xml'
    function Get-Lastmod([string] $Loc) {
        $text = [IO.File]::ReadAllText($sitemapPath)
        $m = [regex]::Match($text, "<loc>https://example\.invalid$([regex]::Escape($Loc))</loc>\r?\n    <lastmod>([0-9-]+)</lastmod>")
        if ($m.Success) { return $m.Groups[1].Value } else { return '' }
    }

    # 1. committed sources: the last commit date of the page's own file, the record's newest for an undeclared address.
    $run = Invoke-Tool $generate
    $got = '{0} {1} {2} {3}' -f (Get-Lastmod '/a.html'), (Get-Lastmod '/b.html'), (Get-Lastmod '/l/en.html'), (Get-Lastmod '/l/ru.html')
    Assert-Case ($run.Code -eq 0 -and $got -eq '2026-01-02 2026-01-05 2026-02-01 2026-02-03') "lastmod is the source's commit date (got: $got)" $run.Output

    # 2. -Check right after a generation is green: the dates are deterministic.
    $run = Invoke-Tool $generate @('-Check')
    Assert-Case ($run.Code -eq 0) '-Check after a generation exits 0' $run.Output

    # 3. a changed or not yet committed source is dated today.
    $today = (Get-Date).ToString('yyyy-MM-dd')
    Write-Page 'p/b.md' '/b.html' 'Changed'
    Write-Page 'p/c.md' '/c.html'
    $run = Invoke-Tool $generate
    $got = '{0} {1} {2}' -f (Get-Lastmod '/a.html'), (Get-Lastmod '/b.html'), (Get-Lastmod '/c.html')
    Assert-Case ($run.Code -eq 0 -and $got -eq "2026-01-02 $today $today") "an uncommitted source is dated today (got: $got)" $run.Output

    # 4. site.sitemapLastmod false writes no lastmod.
    [IO.File]::WriteAllText($profilePath, '{"version":"1","site":{"baseUrl":"https://example.invalid","sitemapLastmod":false}}')
    $run = Invoke-Tool $generate
    Assert-Case ($run.Code -eq 0 -and -not [IO.File]::ReadAllText($sitemapPath).Contains('<lastmod>')) 'site.sitemapLastmod false writes no lastmod' $run.Output

    # 5. outside a git work tree no lastmod is written and the generator still succeeds.
    [IO.File]::WriteAllText($profilePath, '{"version":"1","site":{"baseUrl":"https://example.invalid"}}')
    Remove-Item -LiteralPath (Join-Path $git '.git') -Recurse -Force
    $env:GIT_CEILING_DIRECTORIES = $scratch
    $run = Invoke-Tool $generate
    $text = [IO.File]::ReadAllText($sitemapPath)
    Assert-Case ($run.Code -eq 0 -and $text.Contains('<loc>https://example.invalid/a.html</loc>') -and -not $text.Contains('<lastmod>')) 'outside a git work tree no lastmod is written' $run.Output
} finally {
    Remove-Item Env:GIT_AUTHOR_DATE, Env:GIT_COMMITTER_DATE -ErrorAction SilentlyContinue
    if ($null -eq $priorCeiling) { Remove-Item Env:GIT_CEILING_DIRECTORIES -ErrorAction SilentlyContinue } else { $env:GIT_CEILING_DIRECTORIES = $priorCeiling }
    if ($null -eq $priorRoot) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_PROJECT_ROOT = $priorRoot }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}

if ($failures -gt 0) {
    Write-Host "sitemap-lastmod.tests: $failures case(s) failed" -ForegroundColor Red
    exit 1
}
Write-Host 'sitemap-lastmod.tests: all cases passed' -ForegroundColor Green
exit 0
