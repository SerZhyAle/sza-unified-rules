#requires -Version 7.0
<#
.SYNOPSIS
    Fast conformance tests for the outreach registry schema and storage layer (OUTREACH-REGISTRY 0.1).

.DESCRIPTION
    Dot-sources tools/harness/outreach/_storage.ps1 (which loads _schema.ps1) and exercises
    tools/harness/outreach/store.ps1 in a throwaway scratch directory.

      1. Schema validation: accepts valid record, rejects missing required fields and invalid enum values.
      2. Normalization & round-trip: normalizes canonical fields and preserves unknown fields.
      3. Deduplication: idempotent merge keyed on canonical sourceId produces no duplicates.
      4. Staleness rejection: older observedAt/updatedAt never overwrites fresher state.
      5. Manual-entry preservation: manual/owner-action records are not overwritten by automated ingests.
      6. Unavailable & access-restricted reporting: explicit state + lastKnownState + non-zero-activity summary.
      7. Bounded retry fallback: Invoke-OutreachWithRetry retries transient failures and falls back cleanly.
      8. CLI store.ps1: ingests records and outputs summary JSON with explicit unavailable/access-restricted counts.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$outreachDir = Join-Path $repoRoot 'tools\harness\outreach'
. (Join-Path $outreachDir '_storage.ps1')

$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('outreach-reg-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch | Out-Null

function New-ValidRecord {
    param(
        [string] $Platform = 'reddit',
        [string] $Kind = 'forum-thread',
        [string] $ExternalId = 'post123',
        [string] $State = 'published',
        [string] $ObservedAt = '2026-12-20T10:00:00Z',
        [string] $UpdatedAt = '2026-12-20T10:00:00Z',
        [string] $Method = 'api',
        [string] $Actor = 'test-collector'
    )
    return [ordered]@{
        schema     = '1'
        kind       = $Kind
        sourceId   = [ordered]@{
            platform   = $Platform
            kind       = $Kind
            externalId = $ExternalId
        }
        state      = $State
        observedAt = $ObservedAt
        updatedAt  = $UpdatedAt
        provenance = [ordered]@{
            method = $Method
            actor  = $Actor
        }
    }
}

try {
    Run-Case 'Schema validation accepts valid and rejects invalid records' {
        $valid = New-ValidRecord
        $res = Test-OutreachRegistryRecord -Record $valid
        Assert-That ($res.valid -eq $true) "Expected valid record to pass, got: $($res.errors -join '; ')"

        $missingSource = New-ValidRecord
        $missingSource.Remove('sourceId')
        $res2 = Test-OutreachRegistryRecord -Record $missingSource
        Assert-That ($res2.valid -eq $false) 'Expected missing sourceId to fail validation'

        $badState = New-ValidRecord -State 'nonexistent-state'
        $res3 = Test-OutreachRegistryRecord -Record $badState
        Assert-That ($res3.valid -eq $false) 'Expected invalid state enum to fail validation'
    }

    Run-Case 'Merge accepts declared sources and rejects undeclared sources' {
        $allowed = @([ordered]@{ platform = 'reddit'; kind = 'forum-thread' })
        $acceptedStore = Read-OutreachStore -Path (Join-Path $scratch 'declared-source.json')
        $accepted = Merge-OutreachRegistryRecord -Store $acceptedStore -Record (New-ValidRecord -Platform 'reddit') -Sources $allowed
        Assert-That ($accepted.ok -and $acceptedStore.records.Count -eq 1) 'Declared source was not accepted by merge'

        $rejectedStore = Read-OutreachStore -Path (Join-Path $scratch 'undeclared-source.json')
        $rejected = Merge-OutreachRegistryRecord -Store $rejectedStore -Record (New-ValidRecord -Platform 'github') -Sources $allowed
        Assert-That (-not $rejected.ok -and $rejected.action -eq 'rejected') 'Undeclared source was not rejected by merge'
        Assert-That ($rejected.errors -join '; ' -match 'unsupported source') 'Undeclared-source rejection did not report the source declaration rule'
    }

    Run-Case 'Normalization and unknown-field round-trip preservation' {
        $rec = New-ValidRecord -Platform '  REDDIT  ' -ExternalId 'post123'
        $rec['customExtra'] = [ordered]@{ tag = 'keep-me'; count = 42 }
        $norm = ConvertTo-NormalizedOutreachRecord -Record $rec
        Assert-That ($norm.customExtra.tag -eq 'keep-me') 'Unknown field customExtra.tag lost in normalization'
        Assert-That ($norm.customExtra.count -eq 42) 'Unknown field customExtra.count lost in normalization'

        $storePath = Join-Path $scratch 'roundtrip.json'
        $store = Read-OutreachStore -Path $storePath
        $null = Merge-OutreachRegistryRecord -Store $store -Record $rec
        Write-OutreachStore -Store $store -Path $storePath
        $reloaded = Read-OutreachStore -Path $storePath
        Assert-That ($reloaded.records.Count -eq 1) "Expected 1 record, got $($reloaded.records.Count)"
        Assert-That ($reloaded.records[0].customExtra.tag -eq 'keep-me') 'Unknown field lost after Write/Read round-trip'
    }

    Run-Case 'Deduplication by canonical sourceId' {
        $store = Read-OutreachStore -Path (Join-Path $scratch 'missing-dedup.json')
        $r1 = New-ValidRecord -Platform 'reddit' -ExternalId 'post1' -ObservedAt '2026-12-20T10:00:00Z'
        $r2 = New-ValidRecord -Platform 'reddit' -ExternalId 'post1' -ObservedAt '2026-12-20T11:00:00Z'
        $m1 = Merge-OutreachRegistryRecord -Store $store -Record $r1
        $m2 = Merge-OutreachRegistryRecord -Store $store -Record $r2
        Assert-That ($m1.action -eq 'inserted') "Expected inserted, got $($m1.action)"
        Assert-That ($m2.action -eq 'updated') "Expected updated, got $($m2.action)"
        Assert-That ($store.records.Count -eq 1) "Expected 1 deduped record, got $($store.records.Count)"
    }

    Run-Case 'Staleness rejection preserves fresher state' {
        $store = Read-OutreachStore -Path (Join-Path $scratch 'missing-stale.json')
        $fresh = New-ValidRecord -Platform 'github' -ExternalId 'issue1' -State 'published' -ObservedAt '2026-12-20T12:00:00Z' -UpdatedAt '2026-12-20T12:00:00Z'
        $stale = New-ValidRecord -Platform 'github' -ExternalId 'issue1' -State 'archived' -ObservedAt '2026-12-20T08:00:00Z' -UpdatedAt '2026-12-20T08:00:00Z'
        $null = Merge-OutreachRegistryRecord -Store $store -Record $fresh
        $mStale = Merge-OutreachRegistryRecord -Store $store -Record $stale
        Assert-That ($mStale.action -eq 'skipped-stale') "Expected skipped-stale, got $($mStale.action)"
        Assert-That ($store.records[0].state -eq 'published') "Fresher state was overwritten: $($store.records[0].state)"
    }

    Run-Case 'Manual-entry preservation across automated ingests' {
        $store = Read-OutreachStore -Path (Join-Path $scratch 'missing-manual.json')
        $manual = New-ValidRecord -Platform 'email' -ExternalId 'partner@example.com' -State 'published' -ObservedAt '2026-12-20T09:00:00Z' -Method 'manual' -Actor 'owner'
        $manual['notes'] = 'Owner-authored outreach note'
        $manual['approvalRef'] = 'APPROVE:CANONR-0594'
        $null = Merge-OutreachRegistryRecord -Store $store -Record $manual

        $auto = New-ValidRecord -Platform 'email' -ExternalId 'partner@example.com' -State 'archived' -ObservedAt '2026-12-20T12:00:00Z' -Method 'api' -Actor 'collector'
        $auto['notes'] = 'Automated overwrite attempt'
        $mAuto = Merge-OutreachRegistryRecord -Store $store -Record $auto
        Assert-That ($store.records[0].state -eq 'published') "Manual state overwritten: $($store.records[0].state)"
        Assert-That ($store.records[0].notes -eq 'Owner-authored outreach note') "Manual notes overwritten: $($store.records[0].notes)"
        Assert-That ($store.records[0].approvalRef -eq 'APPROVE:CANONR-0594') 'Manual approvalRef lost'
    }

    Run-Case 'Unavailable and access-restricted reporting never collapses to zero activity' {
        $store = Read-OutreachStore -Path (Join-Path $scratch 'missing-unavail.json')
        $ok = New-ValidRecord -Platform 'devto' -ExternalId 'post1' -State 'published' -ObservedAt '2026-12-20T10:00:00Z'
        $unavail = New-ValidRecord -Platform '4pda' -ExternalId 'topic1' -State 'unavailable' -ObservedAt '2026-12-20T10:05:00Z'
        $unavail['reason'] = 'HTTP 503'
        $restricted = New-ValidRecord -Platform 'reddit' -ExternalId 'private-post2' -State 'access-restricted' -ObservedAt '2026-12-20T10:06:00Z'
        $restricted['reason'] = 'HTTP 403'

        $null = Merge-OutreachRegistryRecord -Store $store -Record $ok
        $null = Merge-OutreachRegistryRecord -Store $store -Record $unavail
        $null = Merge-OutreachRegistryRecord -Store $store -Record $restricted

        $summary = Get-OutreachStoreSummary -Store $store
        Assert-That ($summary.totalRecords -eq 3) "Expected 3 totalRecords, got $($summary.totalRecords)"
        Assert-That ($summary.unavailableCount -eq 1) "Expected 1 unavailableCount, got $($summary.unavailableCount)"
        Assert-That ($summary.accessRestrictedCount -eq 1) "Expected 1 accessRestrictedCount, got $($summary.accessRestrictedCount)"
        Assert-That ($summary.hasUnverifiedSources -eq $true) 'Expected hasUnverifiedSources to be true'
    }

    Run-Case 'Bounded retry helper falls back to unavailable on exhaustion' {
        $res = Invoke-OutreachWithRetry -MaxAttempts 2 -DelayMs 0 -Action {
            throw 'transient network error'
        }
        Assert-That ($res.ok -eq $false) 'Expected ok=false after exhausted retries'
        Assert-That ($res.state -eq 'unavailable') "Expected state=unavailable, got $($res.state)"
        Assert-That ($res.attempts -eq 2) "Expected 2 attempts, got $($res.attempts)"
    }

    Run-Case 'CLI store.ps1 ingests records and outputs summary' {
        $cliStore = Join-Path $scratch 'cli-store.json'
        $cliInput = Join-Path $scratch 'cli-input.json'
        $records = @(
            (New-ValidRecord -Platform 'devto' -ExternalId 'cli1' -State 'published'),
            (New-ValidRecord -Platform '4pda' -ExternalId 'cli2' -State 'unavailable')
        )
        $records | ConvertTo-Json -Depth 10 | Set-Content -Path $cliInput -Encoding utf8NoBOM

        $out = & $pwshExe -NoProfile -File (Join-Path $outreachDir 'store.ps1') -StorePath $cliStore -InputPath $cliInput -Summary
        Assert-That ($LASTEXITCODE -eq 0) "store.ps1 exited with $LASTEXITCODE"
        $json = ($out -join "`n") | ConvertFrom-Json
        Assert-That ($json.summary.totalRecords -eq 2) "Expected 2 totalRecords from CLI, got $($json.summary.totalRecords)"
        Assert-That ($json.summary.unavailableCount -eq 1) "Expected 1 unavailableCount from CLI, got $($json.summary.unavailableCount)"
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path $scratch)) {
        Remove-Item -Path $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host ("Total: $run  Passed: $passed  Failed: $failed")
if ($failed -gt 0) { exit 1 }
exit 0
