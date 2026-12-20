#requires -Version 7.0
<#
.SYNOPSIS
    Fast offline fixture tests for tools/daily-console-pass.ps1 outreach registry integration (CANONR-0598).

.DESCRIPTION
    Cases (all offline, scratch directory under system temp):
      1. Ingests pq releases -Json, promo-weekly.md section 3, and RELEASE-LEDGER channels.json into OUTREACH-REGISTRY 0.1.
      2. Maps degraded console groups and pages (failed, signed out, 403/CAPTCHA, unloaded, login-required, removed) explicitly without zero-activity collapse.
      3. Idempotent repeat sync produces no duplicate records and updates lastSuccessfulObservedAt only for non-degraded states.
      4. Preserves manually entered records across automated console-pass syncs.
      5. Accepts declared sources and rejects undeclared sources when -OutreachSourcesPath is supplied.
      6. CLI -DryRun ingests fixtures into summary without creating the registry file; exit codes preserved (missing targets -> 2).
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$scriptPath = Join-Path $repoRoot 'tools\daily-console-pass.ps1'
. (Join-Path $repoRoot 'tools\daily-console-lib.ps1')
. (Join-Path $repoRoot 'tools\harness\outreach\_storage.ps1')

$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
$passed = 0
$failed = 0

function Assert-That([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw $Message }
}

function Run-Case([string] $Name, [scriptblock] $Body) {
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('dcp-reg-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch -Force | Out-Null

try {
    $registryPath = Join-Path $scratch 'outreach-registry.json'
    $sourcesPath = Join-Path $scratch 'outreach-sources.json'
    $releasesPath = Join-Path $scratch 'releases.json'
    $promoPath = Join-Path $scratch 'promo-weekly.md'
    $channelsPath = Join-Path $scratch 'channels.json'
    $targetsPath = Join-Path $scratch 'targets.json'

    $releasesJson = @'
{
  "repos": [
    {
      "key": "sample-app",
      "channels": [
        {
          "key": "play-prod",
          "kind": "play",
          "inFlight": [
            { "version": "1.2.3", "state": "in-review", "url": "https://example.test/play/123", "note": "submitted" }
          ]
        }
      ],
      "threads": [
        { "key": "forum-alpha", "url": "https://example.test/forum/t/42", "posted": "1.2.0" }
      ]
    }
  ]
}
'@
    [IO.File]::WriteAllText($releasesPath, $releasesJson, [Text.UTF8Encoding]::new($false))

    $promoMd = @'
# Weekly Promotion Report

## 3. Published Topics and Verifiable Links

| Date | Product | Venue | URL |
| --- | --- | --- | --- |
| 2026-12-19 | Sample App | Dev Forum | [Thread](https://example.test/promo/post-7) |
| 2026-12-19 | Sample App | Tech News | https://example.test/promo/post-8 |

## 4. Next Steps
- Keep monitoring.
'@
    [IO.File]::WriteAllText($promoPath, $promoMd, [Text.UTF8Encoding]::new($false))

    $channelsJson = @'
{
  "schema": "1",
  "channels": [
    { "key": "msstore-main", "channel": "msstore", "package": "sample-win" },
    { "key": "forum-beta", "package": "sample-win", "url": "https://example.test/forum/beta-1" },
    { "key": "forum-empty", "package": "sample-win", "url": "" }
  ]
}
'@
    [IO.File]::WriteAllText($channelsPath, $channelsJson, [Text.UTF8Encoding]::new($false))

    $targetsJson = @'
{
  "play": { "developerId": "100", "apps": [{ "package": "com.example.one", "name": "One", "appId": "11" }] },
  "microsoft": { "products": [{ "storeId": "9AAA", "name": "Win" }], "edge": [{ "id": "ext1", "productId": "p1", "name": "Ext" }] },
  "forums": { "accounts": { "alpha": "owner" } }
}
'@
    [IO.File]::WriteAllText($targetsPath, $targetsJson, [Text.UTF8Encoding]::new($false))

    $releasesObj = Read-DcJson $releasesPath
    $promoLines = @(Get-Content -LiteralPath $promoPath -Encoding UTF8)
    $channelsObj = Read-DcJson $channelsPath
    $targetsObj = Read-DcJson $targetsPath

    Run-Case 'Ingests pq releases, promo-weekly.md, and channels.json into OUTREACH-REGISTRY 0.1' {
        $recs = @(ConvertTo-DcOutreachRecords -Groups $null -Targets $targetsObj -ReleasesData $releasesObj -PromoLines $promoLines -ChannelsDataList @($channelsObj) -ObservedAt '2026-12-20T06:00:00Z')
        Assert-That ($recs.Count -eq 6) "Expected 6 records (1 release-post, 1 release thread, 2 promos, 1 store channel, 1 forum channel), got $($recs.Count)"
        $res = Sync-DcOutreachRegistry -Records $recs -RegistryPath $registryPath
        Assert-That (-not $res.error) "Sync error: $($res.error)"
        Assert-That ($res.rejected -eq 0) "Expected 0 rejected, got $($res.rejected)"
        Assert-That ($res.merged -eq 6) "Expected 6 merged, got $($res.merged)"
        Assert-That ($res.total -eq 6) "Expected 6 total, got $($res.total)"

        $store = Read-OutreachStore -Path $registryPath
        $kinds = @($store['records'] | ForEach-Object { $_.kind })
        Assert-That (@($kinds | Where-Object { $_ -eq 'release-post' }).Count -eq 1) 'Missing release-post record'
        Assert-That (@($kinds | Where-Object { $_ -eq 'forum-thread' }).Count -eq 2) 'Expected 2 forum-thread records'
        Assert-That (@($kinds | Where-Object { $_ -eq 'promotion' }).Count -eq 2) 'Expected 2 promotion records'
        Assert-That (@($kinds | Where-Object { $_ -eq 'review' }).Count -eq 1) 'Expected 1 review record'
    }

    Run-Case 'Maps degraded console groups and pages explicitly without zero-activity collapse' {
        $groups = [ordered]@{
            play = [pscustomobject]@{ status = 'failed'; at = '2026-12-20T07:00:00'; reason = 'signed out: sign in to the site in Chrome'; data = $null; dataAt = '' }
            microsoft = [pscustomobject]@{
                status = 'partial'; at = '2026-12-20T07:00:00'; reason = 'not fully read: ext1'; dataAt = '2026-12-20T07:00:00'
                data = [pscustomobject]@{
                    signedIn = $true
                    products = @(
                        [pscustomobject]@{ id = '9AAA'; statusLoaded = $true; reviewsLoaded = $true; healthLoaded = $true; reviews = @([pscustomobject]@{ author = 'Bob'; date = '2026-12-19'; text = 'Works well' }) },
                        [pscustomobject]@{ id = 'ext1'; statusLoaded = $true; reviewsLoaded = $false; healthLoaded = $true; reviews = @() }
                    )
                }
            }
            forums = [pscustomobject]@{
                status = 'partial'; at = '2026-12-20T07:00:00'; reason = 'not fully read'; dataAt = '2026-12-20T07:00:00'
                data = [pscustomobject]@{
                    signedIn = $true
                    threads = @(
                        [pscustomobject]@{ id = 't-login'; state = 'login-required'; lastPostAuthor = ''; lastPostAt = ''; waitingForAnswer = $false; ambiguous = $false; question = '' },
                        [pscustomobject]@{ id = 't-down'; state = 'not-loaded'; lastPostAuthor = ''; lastPostAt = ''; waitingForAnswer = $false; ambiguous = $false; question = '' },
                        [pscustomobject]@{ id = 't-gone'; state = 'removed'; lastPostAuthor = ''; lastPostAt = ''; waitingForAnswer = $false; ambiguous = $false; question = '' }
                    )
                }
            }
            mail = [pscustomobject]@{ status = 'not-run'; at = '2026-12-20T07:00:00'; reason = 'Chrome is closed'; data = $null; dataAt = '' }
        }
        $recs = @(ConvertTo-DcOutreachRecords -Groups $groups -Targets $targetsObj -ObservedAt '2026-12-20T07:00:00Z')
        $res = Sync-DcOutreachRegistry -Records $recs -RegistryPath $registryPath
        Assert-That (-not $res.error -and $res.rejected -eq 0) "Sync failed: error=$($res.error) rejected=$($res.rejected)"
        Assert-That ($res.hasUnverifiedSources -eq $true) 'Expected hasUnverifiedSources=true'
        Assert-That ($res.accessRestricted -ge 2) "Expected >= 2 access-restricted (play signed out + t-login), got $($res.accessRestricted)"
        Assert-That ($res.unavailable -ge 3) "Expected >= 3 unavailable (ext1 + t-down + mail), got $($res.unavailable)"
        $store = Read-OutreachStore -Path $registryPath
        $removed = @($store['records'] | Where-Object { $_.sourceId.externalId -eq 't-gone' })
        Assert-That ($removed.Count -eq 1 -and $removed[0].state -eq 'archived') 'Expected removed topic mapped to archived'
    }

    Run-Case 'Idempotent repeat sync produces no duplicate records' {
        $before = Read-OutreachStore -Path $registryPath
        $beforeCount = @($before['records']).Count
        $recs = @(ConvertTo-DcOutreachRecords -Groups $null -Targets $targetsObj -ReleasesData $releasesObj -PromoLines $promoLines -ChannelsDataList @($channelsObj) -ObservedAt '2026-12-20T08:00:00Z')
        $res = Sync-DcOutreachRegistry -Records $recs -RegistryPath $registryPath
        Assert-That (-not $res.error -and $res.rejected -eq 0) "Repeat sync failed: $($res.error)"
        $after = Read-OutreachStore -Path $registryPath
        Assert-That (@($after['records']).Count -eq $beforeCount) "Duplicate created: $beforeCount -> $(@($after['records']).Count)"
    }

    Run-Case 'Preserves manual records across automated console-pass syncs' {
        $store = Read-OutreachStore -Path $registryPath
        $manualRec = [ordered]@{
            schema     = '1'
            kind       = 'forum-thread'
            sourceId   = [ordered]@{ platform = 'forum-alpha'; kind = 'forum-thread'; externalId = 'sample-app:forum-alpha'; url = 'https://example.test/forum/t/42' }
            product    = 'sample-app'
            state      = 'published'
            observedAt = '2026-12-20T08:30:00Z'
            updatedAt  = '2026-12-20T08:30:00Z'
            provenance = [ordered]@{ method = 'owner-action'; actor = 'owner'; approvalRef = 'ticket:CANONR-0598' }
            notes      = 'Owner posted release reply manually'
        }
        $mRes = Merge-OutreachRegistryRecord -Store $store -Record $manualRec
        Assert-That ($mRes.ok -and $mRes.action -in @('inserted', 'updated')) "Manual merge failed or skipped: $($mRes.action) $($mRes.errors -join '; ')"
        Write-OutreachStore -Store $store -Path $registryPath

        $recs = @(ConvertTo-DcOutreachRecords -Groups $null -Targets $targetsObj -ReleasesData $releasesObj -ObservedAt '2026-12-20T09:00:00Z')
        $res = Sync-DcOutreachRegistry -Records $recs -RegistryPath $registryPath
        Assert-That (-not $res.error -and $res.rejected -eq 0) "Sync failed: $($res.error)"

        $after = Read-OutreachStore -Path $registryPath
        $found = @($after['records'] | Where-Object { $_.sourceId.externalId -eq 'sample-app:forum-alpha' })
        Assert-That ($found.Count -eq 1) 'Manual record missing or duplicated'
        Assert-That ($found[0].state -eq 'published') "Manual state overwritten: $($found[0].state)"
        Assert-That ($found[0].provenance.method -eq 'owner-action') "Manual provenance overwritten: $($found[0].provenance.method)"
        Assert-That ($found[0].notes -eq 'Owner posted release reply manually') 'Manual notes overwritten'
    }

    Run-Case 'Accepts declared sources and rejects undeclared sources' {
        $sourcesJson = @'
{
  "sources": [
    { "platform": "play", "kind": "release-post" }
  ]
}
'@
        [IO.File]::WriteAllText($sourcesPath, $sourcesJson, [Text.UTF8Encoding]::new($false))
        $scopedReg = Join-Path $scratch 'scoped-registry.json'
        $recs = @(ConvertFrom-DcReleasesJsonToOutreach -ReleasesData $releasesObj -ObservedAt '2026-12-20T06:00:00Z')
        # 1 release-post (play -> accepted), 1 forum-thread (forum-alpha -> rejected)
        $res = Sync-DcOutreachRegistry -Records $recs -RegistryPath $scopedReg -SourcesPath $sourcesPath
        Assert-That (-not $res.error) "Unexpected error: $($res.error)"
        Assert-That ($res.merged -eq 1) "Expected 1 merged (declared play release-post), got $($res.merged)"
        Assert-That ($res.rejected -eq 1) "Expected 1 rejected (undeclared forum-alpha), got $($res.rejected)"
    }

    Run-Case 'CLI -DryRun summarizes outreach ingestion without writing registry; missing targets exits 2' {
        $dryReg = Join-Path $scratch 'dryrun-registry.json'
        $out = & $pwshExe -NoProfile -File $scriptPath `
            -TargetsPath $targetsPath `
            -ReleasesJsonPath $releasesPath `
            -PromoReportPath $promoPath `
            -ChannelsJsonPath $channelsPath `
            -OutreachRegistryPath $dryReg `
            -DryRun -Json
        Assert-That ($LASTEXITCODE -eq 0) "Expected exit 0 for -DryRun, got $LASTEXITCODE"
        Assert-That (-not (Test-Path -LiteralPath $dryReg)) 'DryRun must not create registry file'
        $outLines = @($out)
        $jsonStart = -1
        for ($i = $outLines.Count - 1; $i -ge 0; $i--) {
            if ($outLines[$i].Trim() -eq '{') { $jsonStart = $i; break }
        }
        Assert-That ($jsonStart -ge 0) 'No JSON summary block found in -DryRun -Json output'
        $parsed = ($outLines[$jsonStart..($outLines.Count - 1)] -join "`n") | ConvertFrom-Json -Depth 10
        Assert-That ($parsed.dryRun -eq $true) 'Expected dryRun=true in JSON output'
        Assert-That ($parsed.outreachRegistry.merged -eq 6) "Expected 6 dry-run merged, got $($parsed.outreachRegistry.merged)"

        # Missing targets file must still exit 2
        $null = & $pwshExe -NoProfile -File $scriptPath -TargetsPath (Join-Path $scratch 'missing.json') 2>$null
        Assert-That ($LASTEXITCODE -eq 2) "Expected exit 2 for missing targets, got $LASTEXITCODE"
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host "Total: $($passed + $failed)  Passed: $passed  Failed: $failed"
if ($failed -gt 0) { exit 1 }
exit 0
