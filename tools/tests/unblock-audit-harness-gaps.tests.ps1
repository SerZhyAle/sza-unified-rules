#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for CANONR-0430: ghost quarantine under pre-rename ids, store approvals / Edge
    Add-ons probe / Play no-data reporting in check-external-blocks, and BlockExternal owner-action
    refusal + pq doctor warning.

.DESCRIPTION
    1. Gap 1: Get-PqThrashHeld resolves pre-rename run rows and stored quarantine entries via
       formerIds, drops nonexistent/closed ids, and Clear-PqQuarantine / pq release clears both old
       and current keys without re-quarantining from 7-day history.
    2. Gap 2: Play APPROVED_NOT_PUBLISHED, matching Play PUBLISHED, Store Published, and Edge Add-ons
       live versions resolve to action-required (BlockExternal -> Partial); Play quota-exceeded,
       empty lifecycle, and listing-only notes report as unverified (no data), never waiting.
    3. Gap 3: Get-BlockExternalOwnerAction, check-block-note.ps1, and Test-PqDoctorRepo refuse/warn
       on owner clicks, sign-ins, attended sessions, and DO:/Q: tokens in BlockExternal while
       allowing genuine external review waits and staged manual Partner Center upload notes.

    Uses only throwaway folders and stub files; no network and no real repository.
    Takes -KeepScratch to leave the throwaway folder for inspection.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$HarnessRoot = Join-Path $SourceRoot 'tools\harness'
$PortfolioDir = Join-Path $HarnessRoot 'portfolio'
$PortfolioLib = Join-Path $PortfolioDir 'lib'
$SpecCatalogDir = Join-Path $HarnessRoot 'spec_catalog'

$utf8 = [Text.UTF8Encoding]::new($false)
$clockFormat = "yyyy-MM-dd'T'HH:mm:ss"

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    } catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

function Write-Utf8([string]$Path, [string]$Text) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function Invoke-Cli([string]$ScriptPath, [hashtable]$Arguments = @{}, [string[]]$Switches = @()) {
    $splat = @{}
    foreach ($k in $Arguments.Keys) { $splat[$k] = $Arguments[$k] }
    foreach ($s in $Switches) { $splat[$s] = $true }
    $global:LASTEXITCODE = 0
    $out = & $ScriptPath @splat *>&1
    $code = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
    return [pscustomobject]@{ code = $code; text = (@($out | ForEach-Object { "$_" }) -join "`n") }
}

. (Join-Path $PortfolioLib 'paths.ps1')
. (Join-Path $PortfolioLib 'events.ps1')
. (Join-Path $PortfolioLib 'registry.ps1')
. (Join-Path $PortfolioLib 'health.ps1')
. (Join-Path $PortfolioLib 'ledger-watch.ps1')
. (Join-Path $PortfolioLib 'loop.ps1')
. (Join-Path $PortfolioLib 'doctor.ps1')
. (Join-Path $SpecCatalogDir '_external-blocks.ps1')
. (Join-Path $SpecCatalogDir '_block-external-owner.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('canonr0430-gaps-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($scratch)

$savedRoot = $env:SZA_PROJECT_ROOT
$savedProfile = $env:SZA_PROFILE_PATH
$savedPortfolio = $env:SZA_PORTFOLIO_ROOT
$savedStub = $env:SZA_EXT_BLOCKS_STUB
$savedClaude = $env:SZA_CLAUDE_CONFIG
$savedSkipQueue = $env:SZA_SKIP_RELEASE_QUEUE

try {
    Test-Case 'Gap 1: ghost quarantine resolves pre-rename ids, ignores missing/closed, and pq release clears old & new keys' {
        $pf = Join-Path $scratch 'gap1-pf'
        $repo = Join-Path $scratch 'gap1-repo'
        [void][IO.Directory]::CreateDirectory((Join-Path $pf 'run'))
        [void][IO.Directory]::CreateDirectory((Join-Path $repo 'PLAN'))

        $profile = @{
            schema  = 1
            paths   = @{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/archive'; journal = 'PLAN/spec-catalog.jsonl'; journalArchive = 'PLAN/spec-catalog-archive.jsonl' }
            grammar = @{ ticketIdPattern = '^DEMO-\d{4}$'; ticketIdDisplay = 'DEMO-XXXX'; specFilePattern = '^PLAN/(?:archive/)?DEMO-\d{4}_[a-z0-9-]+\.md$' }
            probes  = @{ enabled = $false; scanRoots = @() }
        } | ConvertTo-Json -Depth 5
        Write-Utf8 (Join-Path $repo '.sza-profile.json') $profile

        $spec5526 = Join-Path $repo 'PLAN/DEMO-5526_capture.md'
        $spec5527 = Join-Path $repo 'PLAN/DEMO-5527_closed.md'
        Write-Utf8 $spec5526 "# DEMO-5526`n`n**Status:** Partial`n`nBody.`n"
        Write-Utf8 $spec5527 "# DEMO-5527`n`n**Status:** Implemented`n`nClosed body.`n"
        $now = [datetime]::Now
        [IO.File]::SetLastWriteTime($spec5526, $now.AddDays(-6))
        [IO.File]::SetLastWriteTime($spec5527, $now.AddDays(-6))
        $hash5526 = Get-PqSpecOwnerHash -SpecPath $spec5526

        $ledgerRows = @(
            (@{ id = 'DEMO-5526'; name = 'capture'; status = 'Partial'; priority = 50; file = 'PLAN/DEMO-5526_capture.md'; created = '2026-12-10'; updated = '2026-12-11 10:00'; formerIds = @('S5526') } | ConvertTo-Json -Compress),
            (@{ id = 'DEMO-5527'; name = 'closed'; status = 'Implemented'; priority = 50; file = 'PLAN/DEMO-5527_closed.md'; created = '2026-12-10'; updated = '2026-12-11 10:00'; formerIds = @('S5527') } | ConvertTo-Json -Compress)
        ) -join "`n"
        Write-Utf8 (Join-Path $repo 'PLAN/spec-catalog.jsonl') ($ledgerRows + "`n")
        Write-Utf8 (Join-Path $repo 'PLAN/spec-catalog-archive.jsonl') ''

        $regObj = @{
            schemaVersion = '1.0'
            repos = @(@{ key = 'demo'; path = $repo; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 10 })
        }
        Write-Utf8 (Join-Path $pf 'repos.json') ($regObj | ConvertTo-Json -Depth 5)
        Write-Utf8 (Join-Path $pf 'PORTFOLIO_QUEUE.md') "## 1`n"

        $runsFile = Join-Path $pf 'runs.jsonl'
        $runs = @(
            @{ repo = 'demo'; id = 'S5526'; statusBefore = 'In Progress'; statusAfter = 'In Progress'; outcome = 'ok'; minutes = 46; specHash = $hash5526; finishedAt = $now.AddDays(-2).ToString($clockFormat) },
            @{ repo = 'demo'; id = 'S5526'; statusBefore = 'In Progress'; statusAfter = 'In Progress'; outcome = 'ok'; minutes = 47; specHash = $hash5526; finishedAt = $now.AddDays(-2).AddMinutes(10).ToString($clockFormat) },
            @{ repo = 'demo'; id = 'S5527'; statusBefore = 'In Progress'; statusAfter = 'In Progress'; outcome = 'ok'; minutes = 95; finishedAt = $now.AddDays(-2).ToString($clockFormat) },
            @{ repo = 'demo'; id = 'S9999'; statusBefore = 'In Progress'; statusAfter = 'In Progress'; outcome = 'ok'; minutes = 95; finishedAt = $now.AddDays(-2).ToString($clockFormat) }
        ) | ForEach-Object { $_ | ConvertTo-Json -Compress }
        Write-Utf8 $runsFile (($runs -join "`n") + "`n")

        # Seed persisted ghost quarantine entry under the old pre-rename id.
        $qFile = Join-Path $pf 'run\quarantine.json'
        $qSeed = @{
            entries = @{
                'demo:S5526' = @{
                    repo = 'demo'; id = 'S5526'; reason = 'unmoved-minutes'; passes = 2
                    statuses = @('In Progress', 'In Progress'); newest = $now.AddDays(-2).AddMinutes(10).ToString($clockFormat)
                    specHash = $hash5526; unmovedMinutes = 93; noProgressStreak = 0; thrashCount = 0
                    quarantinedAt = $now.AddDays(-1).ToString($clockFormat)
                }
            }
            released = @{}
        }
        Write-Utf8 $qFile ($qSeed | ConvertTo-Json -Depth 6 -Compress)

        $env:SZA_PORTFOLIO_ROOT = $pf
        $reg = (Read-PqRegistry).registry

        # Get-PqThrashHeld must migrate demo:S5526 -> demo:DEMO-5526, and ignore closed S5527 and ghost S9999.
        $held = @(Get-PqThrashHeld -Registry $reg -Now $now -Root $pf)
        Assert-That ($held.Count -eq 1 -and $held[0].key -ceq 'demo:DEMO-5526' -and $held[0].id -ceq 'DEMO-5526') "expected only demo:DEMO-5526 held, got: $($held | ConvertTo-Json -Compress)"
        $qAfterScan = Read-PqQuarantineState -Root $pf
        Assert-That (-not $qAfterScan.entries.Contains('demo:S5526') -and $qAfterScan.entries.Contains('demo:DEMO-5526')) 'old ghost key demo:S5526 must be migrated to demo:DEMO-5526'

        # Reset quarantine.json back to the raw old key demo:S5526 and run pq.ps1 release demo:S5526 directly!
        Write-Utf8 $qFile ($qSeed | ConvertTo-Json -Depth 6 -Compress)
        $pqScript = Join-Path $PortfolioDir 'pq.ps1'
        $relRes = Invoke-Cli -ScriptPath $pqScript -Arguments @{ Verb = 'release'; Target = 'demo:S5526' }
        Assert-That ($relRes.code -eq 0 -and $relRes.text -notmatch 'not held' -and $relRes.text -match 'release demo:DEMO-5526') "pq release demo:S5526 failed: $($relRes.text)"

        $heldAfterRel = @(Get-PqThrashHeld -Registry $reg -Now ($now.AddMinutes(1)) -Root $pf)
        Assert-That ($heldAfterRel.Count -eq 0) "released ticket must stay clear across old 7d runs, got: $($heldAfterRel | ConvertTo-Json -Compress)"

        # Also prove Clear-PqQuarantine via new key clears a stored entry under the old key.
        Write-Utf8 $qFile ($qSeed | ConvertTo-Json -Depth 6 -Compress)
        $clNew = Clear-PqQuarantine -Key 'demo:DEMO-5526' -Root $pf -Now ($now.AddMinutes(2)) -Registry $reg
        Assert-That ($clNew.ok -and $clNew.changed -and $clNew.wasQuarantined) 'Clear-PqQuarantine by new key must report changed & wasQuarantined for stored old key'
        $heldAfterNew = @(Get-PqThrashHeld -Registry $reg -Now ($now.AddMinutes(3)) -Root $pf)
        Assert-That ($heldAfterNew.Count -eq 0) 'ticket must stay unheld after release by new key'
    }

    Test-Case 'Gap 2: Store approvals, Edge Add-ons probe, and Play APPROVED_NOT_PUBLISHED / listing-only / quota no-data' {
        # Direct evaluator checks
        $playApp = Test-ExtPlayLifecycleAction -ProbeResult (New-RlProbeResult -Ok $true -Diagnostics @([pscustomobject]@{ kind = 'play-lifecycle'; release = '2.61'; lifecycle = 'APPROVED_NOT_PUBLISHED' })) -AppId 'com.sza.demo' -Track 'production'
        Assert-That ($playApp.actionRequired -and $playApp.outcome -ceq 'action-required' -and $playApp.state -ceq 'APPROVED_NOT_PUBLISHED' -and $playApp.reason -match 'managed publishing is ON' -and $playApp.reason -match 'Publish' -and $playApp.reason -notmatch 'press Publish') 'Play APPROVED_NOT_PUBLISHED must require action and flag managed publishing ON'

        $playPub = Test-ExtPlayLifecycleAction -ProbeResult (New-RlProbeResult -Ok $true -Diagnostics @([pscustomobject]@{ kind = 'play-lifecycle'; release = '2.61.2'; lifecycle = 'PUBLISHED' })) -AppId 'com.sza.demo' -Track 'production' -VersionHint '2.61.2'
        Assert-That ($playPub.actionRequired -and $playPub.outcome -ceq 'action-required' -and $playPub.state -ceq 'PUBLISHED') 'Play PUBLISHED matching versionHint must require action'

        $playList = Test-ExtPlayLifecycleAction -ProbeResult (New-RlProbeResult -Ok $true -Diagnostics @([pscustomobject]@{ kind = 'play-lifecycle'; release = '2.50'; lifecycle = 'PUBLISHED' })) -AppId 'com.sza.demo' -Track 'production' -ListingOnly $true
        Assert-That (-not $playList.actionRequired -and $playList.outcome -ceq 'unverified' -and $playList.state -ceq 'NO_DATA' -and $playList.reason -match 'no data') 'Play listing-only submission must report NO_DATA'

        $playQuota = Test-ExtPlayLifecycleAction -ProbeResult (New-RlProbeResult -Ok $false -Reason 'the Play API did not return the release lifecycle of track ''production'' (HTTP 403: Listing releases quota exceeded.)') -AppId 'com.sza.demo' -Track 'production'
        Assert-That (-not $playQuota.actionRequired -and $playQuota.outcome -ceq 'unverified' -and $playQuota.state -ceq 'NO_DATA' -and $playQuota.reason -match 'no data.*quota') 'Play quota error must report NO_DATA'

        $edgeMatch = Test-ExtEdgeSubmissionAction -ProbeResult (New-RlProbeResult -Ok $true -Observed @(New-RlObservation -Version '2.4.0' -State 'live')) -EdgeId 'anokfnnfiboaccbbpfkdaphejnkkhajh' -VersionHint '2.4'
        Assert-That ($edgeMatch.actionRequired -and $edgeMatch.outcome -ceq 'action-required') 'Edge matching version must require action'

        $edgeOlder = Test-ExtEdgeSubmissionAction -ProbeResult (New-RlProbeResult -Ok $true -Observed @(New-RlObservation -Version '2.3.0' -State 'live')) -EdgeId 'anokfnnfiboaccbbpfkdaphejnkkhajh' -VersionHint '2.4.0'
        Assert-That (-not $edgeOlder.actionRequired -and $edgeOlder.outcome -ceq 'waiting') 'Edge older live version must stay waiting'

        $edgeBaseSame = Test-ExtEdgeSubmissionAction -ProbeResult (New-RlProbeResult -Ok $true -Observed @(New-RlObservation -Version '2.3.0' -State 'live')) -EdgeId 'anokfnnfiboaccbbpfkdaphejnkkhajh' -BaselineVersion '2.3.0'
        Assert-That (-not $edgeBaseSame.actionRequired -and $edgeBaseSame.outcome -ceq 'waiting') 'Edge unchanged from baseline must stay waiting'

        $edgeBaseNewer = Test-ExtEdgeSubmissionAction -ProbeResult (New-RlProbeResult -Ok $true -Observed @(New-RlObservation -Version '2.4.0' -State 'live')) -EdgeId 'anokfnnfiboaccbbpfkdaphejnkkhajh' -BaselineVersion '2.3.0'
        Assert-That ($edgeBaseNewer.actionRequired -and $edgeBaseNewer.outcome -ceq 'action-required') 'Edge newer than baseline must require action'

        # End-to-end check-external-blocks.ps1 over throwaway repo
        $repo = Join-Path $scratch 'gap2-repo'
        [void][IO.Directory]::CreateDirectory((Join-Path $repo 'PLAN'))
        [void][IO.Directory]::CreateDirectory((Join-Path $repo 'docs/releases'))
        Write-Utf8 (Join-Path $repo '.sza-profile.json') (@{
            schema = 1
            paths = @{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/archive'; journal = 'PLAN/spec-catalog.jsonl'; journalArchive = 'PLAN/spec-catalog-archive.jsonl'; releasesDir = 'docs/releases' }
            grammar = @{ ticketIdPattern = '^EXT-\d{4}$'; ticketIdDisplay = 'EXT-XXXX'; specFilePattern = '^PLAN/(?:archive/)?EXT-\d{4}_[a-z0-9-]+\.md$' }
            probes = @{ enabled = $false; scanRoots = @() }
        } | ConvertTo-Json -Depth 5)
        Write-Utf8 (Join-Path $repo 'docs/releases/channels.json') (@{
            schema = '1'
            packages = @(@{ id = 'app'; title = 'App' }, @{ id = 'ext'; title = 'Ext' })
            channels = @(
                @{ key = 'msstore'; channel = 'msstore'; package = 'app'; storeId = '9PMHSWQPR6V1' },
                @{ key = 'play'; channel = 'play'; package = 'app'; id = 'com.sza.exttest'; track = 'production' },
                @{ key = 'play-wear'; channel = 'play'; package = 'app'; id = 'com.sza.exttest'; track = 'wear:production' },
                @{ key = 'edge'; channel = 'edge'; package = 'ext'; id = 'anokfnnfiboaccbbpfkdaphejnkkhajh' }
            )
        } | ConvertTo-Json -Depth 5)

        $tickets = @(
            @{ id = 'EXT-0001'; slug = 'play-managed'; note = 'Google Play review of batch 4 (managed publishing On): after approval press Publish' },
            @{ id = 'EXT-0002'; slug = 'msstore-pub'; note = 'Partner Center certification pending for 26.1207.1' },
            @{ id = 'EXT-0003'; slug = 'edge-live'; note = 'Edge Add-ons review pending for 2.4.0' },
            @{ id = 'EXT-0004'; slug = 'play-listing'; note = 'Google Play store listing text update review pending' },
            @{ id = 'EXT-0005'; slug = 'play-quota'; note = 'Google Play review of https://play.google.com/store/apps/details?id=com.sza.quota 2.61 pending' }
        )
        $ledgerLines = [Collections.Generic.List[string]]::new()
        foreach ($tk in $tickets) {
            $rel = "PLAN/$($tk.id)_$($tk.slug).md"
            Write-Utf8 (Join-Path $repo $rel) "# $($tk.id)_$($tk.slug)`n`n**Status:** BlockExternal`n**Status Note:** $($tk.note)`n`n## 0. Owner request (verbatim)`n`nReq.`n"
            $ledgerLines.Add((@{ id = $tk.id; name = $tk.slug; status = 'BlockExternal'; priority = 50; file = $rel; created = '2026-12-13'; updated = '2026-12-13 10:00'; statusNote = $tk.note } | ConvertTo-Json -Compress))
        }
        Write-Utf8 (Join-Path $repo 'PLAN/spec-catalog.jsonl') (($ledgerLines -join "`n") + "`n")

        $stubPath = Join-Path $scratch 'gap2-stub.json'
        Write-Utf8 $stubPath (@{
            'play:com.sza.exttest/production'      = @{ response = @{ releases = @(@{ releaseName = '2.61'; track = 'production'; releaseLifecycleState = 'RELEASE_LIFECYCLE_STATE_APPROVED_NOT_PUBLISHED' }) } }
            'play:com.sza.exttest/wear:production' = @{ response = @{ releases = @(@{ releaseName = '2.61'; track = 'wear:production'; releaseLifecycleState = 'RELEASE_LIFECYCLE_STATE_IN_REVIEW' }) } }
            'msstore:9PMHSWQPR6V1'                 = @{ raw = '{"Id":"17","Status":"Published","ApplicationPackages":[{"Version":"26.1207.1.0"}]}' }
            'edge:anokfnnfiboaccbbpfkdaphejnkkhajh' = @{ raw = '{"version":"2.4.0"}' }
            'play:com.sza.quota/production'        = @{ ok = $false; reason = "the Play API did not return the release lifecycle of track 'production' (HTTP 403: Listing releases quota exceeded.)" }
        } | ConvertTo-Json -Depth 8)

        $env:SZA_PROJECT_ROOT = $repo
        $env:SZA_PROFILE_PATH = $null
        $env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'no-pf'
        $env:SZA_EXT_BLOCKS_STUB = $stubPath
        $env:SZA_SKIP_RELEASE_QUEUE = '1'

        $checkExt = Join-Path $SpecCatalogDir 'check-external-blocks.ps1'
        $dryText = Invoke-Cli -ScriptPath $checkExt -Switches @('DryRun')
        Assert-That ($dryText.code -eq 0) "check-external-blocks -DryRun failed: $($dryText.text)"
        Assert-That ($dryText.text -match 'EXT-0001 would move BlockExternal -> Partial .*APPROVED_NOT_PUBLISHED') "EXT-0001 dry-run text wrong: $($dryText.text)"
        Assert-That ($dryText.text -match 'EXT-0002 would move BlockExternal -> Partial .*Published') "EXT-0002 dry-run text wrong: $($dryText.text)"
        Assert-That ($dryText.text -match 'EXT-0003 would move BlockExternal -> Partial .*Edge Add-ons.*2\.4\.0') "EXT-0003 dry-run text wrong: $($dryText.text)"
        Assert-That ($dryText.text -match 'EXT-0004 no data' -and $dryText.text -notmatch 'EXT-0004 still waiting') "EXT-0004 dry-run text wrong: $($dryText.text)"
        Assert-That ($dryText.text -match 'EXT-0005 no data.*quota' -and $dryText.text -notmatch 'EXT-0005 still waiting') "EXT-0005 dry-run text wrong: $($dryText.text)"

        # Verify -DryRun -Json structured output on EXT-0003 (Edge live) and EXT-0005 (Play quota no-data).
        $dryJson = Invoke-Cli -ScriptPath $checkExt -Switches @('DryRun', 'Json')
        Assert-That ($dryJson.code -eq 0) "check-external-blocks -DryRun -Json failed: $($dryJson.text)"
        $jsonRows = @(($dryJson.text | ConvertFrom-Json))
        $byId = @{}; foreach ($r in $jsonRows) { $byId[$r.id] = $r }
        Assert-That ($byId['EXT-0001'].action -ceq 'would-move' -and $byId['EXT-0001'].targetStatus -ceq 'Partial') "EXT-0001 JSON wrong: $($dryJson.text)"
        Assert-That ($byId['EXT-0002'].action -ceq 'would-move' -and $byId['EXT-0002'].targetStatus -ceq 'Partial') "EXT-0002 JSON wrong: $($dryJson.text)"
        Assert-That ($byId['EXT-0003'].action -ceq 'would-move' -and $byId['EXT-0003'].targetStatus -ceq 'Partial') "EXT-0003 JSON wrong: $($dryJson.text)"
        Assert-That ($byId['EXT-0004'].action -ceq 'unverified' -and $byId['EXT-0004'].reason -match 'no data') "EXT-0004 JSON wrong: $($dryJson.text)"
        Assert-That ($byId['EXT-0005'].action -ceq 'unverified' -and $byId['EXT-0005'].reason -match 'no data.*quota') "EXT-0005 JSON wrong: $($dryJson.text)"
    }

    Test-Case 'Gap 3: BlockExternal owner-action gate refuses owner clicks/sign-ins and pq doctor warns' {
        # Direct detector tests: positives vs negatives
        Assert-That ($null -ne (Get-BlockExternalOwnerAction 'DO: owner clicks Proceed in Google Auth Platform')) 'must catch literal DO:'
        Assert-That ($null -ne (Get-BlockExternalOwnerAction 'Q: Proceed with Store publish?')) 'must catch literal Q:'
        Assert-That ($null -ne (Get-BlockExternalOwnerAction 'Owner must sign in to Partner Center and click Submit')) 'must catch owner sign-in/click'
        Assert-That ($null -ne (Get-BlockExternalOwnerAction 'Start an attended agent session with your signed-in Chrome')) 'must catch attended session'
        Assert-That ($null -ne (Get-BlockExternalOwnerAction 'Awaiting owner console click in Edge Partner Center')) 'must catch awaiting owner console click'
        Assert-That ($null -eq (Get-BlockExternalOwnerAction 'Google Play review of batch 4 (managed publishing On): after approval press Publish changes')) 'must allow external review with after-approval reminder'
        Assert-That ($null -eq (Get-BlockExternalOwnerAction 'Waiting on microsoft/winget-pkgs#502414 to merge')) 'must allow winget wait'
        Assert-That ($null -eq (Get-BlockExternalOwnerAction "store submission staged: app.msix - awaiting the owner's manual Partner Center upload")) 'must allow staged manual Partner Center upload note'

        # Gate check via check-block-note.ps1
        $repo = Join-Path $scratch 'gap3-repo'
        [void][IO.Directory]::CreateDirectory((Join-Path $repo 'PLAN'))
        Write-Utf8 (Join-Path $repo '.sza-profile.json') (@{
            schema = 1
            paths = @{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/archive'; journal = 'PLAN/spec-catalog.jsonl'; journalArchive = 'PLAN/spec-catalog-archive.jsonl' }
            grammar = @{ ticketIdPattern = '^OWN-\d{4}$'; ticketIdDisplay = 'OWN-XXXX'; specFilePattern = '^PLAN/(?:archive/)?OWN-\d{4}_[a-z0-9-]+\.md$' }
            probes = @{ enabled = $false; scanRoots = @() }
        } | ConvertTo-Json -Depth 5)
        Write-Utf8 (Join-Path $repo 'PLAN/OWN-0001_click.md') "# OWN-0001`n`n**Status:** BlockExternal`n**Complexity:** 2 - low`n"
        Write-Utf8 (Join-Path $repo 'PLAN/OWN-0002_review.md') "# OWN-0002`n`n**Status:** BlockExternal`n**Complexity:** 2 - low`n"
        $lRows = @(
            (@{ id = 'OWN-0001'; name = 'click'; status = 'BlockExternal'; priority = 50; file = 'PLAN/OWN-0001_click.md'; created = '2026-12-13'; updated = '2026-12-13 10:00'; statusNote = 'Waiting on owner sign-in to Google Play Console' } | ConvertTo-Json -Compress),
            (@{ id = 'OWN-0002'; name = 'review'; status = 'BlockExternal'; priority = 50; file = 'PLAN/OWN-0002_review.md'; created = '2026-12-13'; updated = '2026-12-13 10:00'; statusNote = 'Waiting on Google Play review; after approval press Publish' } | ConvertTo-Json -Compress)
        ) -join "`n"
        Write-Utf8 (Join-Path $repo 'PLAN/spec-catalog.jsonl') ($lRows + "`n")
        Write-Utf8 (Join-Path $repo 'PLAN/spec-catalog-archive.jsonl') ''
        Write-Utf8 (Join-Path $repo '.sza-canon.json') '{"schemaVersion":"1.0","canon":{"version":"2026.12.13.1","coreDigest":"abc","model":"reference"},"overlay":"A","ledgerShape":"jsonl"}'
        Write-Utf8 (Join-Path $repo 'r0.ps1') '# stub'

        $env:SZA_PROJECT_ROOT = $repo
        $env:SZA_PROFILE_PATH = $null
        $gateScript = Join-Path $SpecCatalogDir 'check-block-note.ps1'

        $badGate = Invoke-Cli -ScriptPath $gateScript -Arguments @{ Id = 'OWN-0001'; NewStatus = 'BlockExternal'; StatusNote = 'Owner needs to sign in to Partner Center and click Publish' } -Switches @('NoteSupplied')
        Assert-That ($badGate.code -eq 1 -and $badGate.text -match 'BlockQuestions' -and $badGate.text -match 'DO:') "check-block-note must refuse owner action in BlockExternal: $($badGate.text)"

        $okGate = Invoke-Cli -ScriptPath $gateScript -Arguments @{ Id = 'OWN-0002'; NewStatus = 'BlockExternal'; StatusNote = 'Google Play review pending; after approval press Publish' } -Switches @('NoteSupplied')
        Assert-That ($okGate.code -eq 0) "check-block-note must accept external review wait: $($okGate.text)"

        # pq doctor warning via Test-PqDoctorRepo
        $outWarn = [Collections.Generic.List[string]]::new()
        $canonInfo = @{ ok = $true; digest = 'abc'; version = '2026.12.13.1'; error = $null }
        $fakeVal = @{ code = 0; stdout = ''; stderr = ''; timedOut = $false; ms = 1 }
        $repoEntry = [pscustomobject]@{ key = 'own'; path = $repo }
        Test-PqDoctorRepo $repoEntry $outWarn $canonInfo $null $fakeVal
        Assert-That (@($outWarn | Where-Object { $_ -cmatch '^WARN own block-external .*OWN-0001' }).Count -eq 1) "pq doctor must warn on OWN-0001: $($outWarn -join ' | ')"
        Assert-That (@($outWarn | Where-Object { $_ -cmatch 'OWN-0002' }).Count -eq 0) "pq doctor must not warn on OWN-0002: $($outWarn -join ' | ')"
    }
} finally {
    $env:SZA_PROJECT_ROOT = $savedRoot
    $env:SZA_PROFILE_PATH = $savedProfile
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolio
    $env:SZA_EXT_BLOCKS_STUB = $savedStub
    $env:SZA_CLAUDE_CONFIG = $savedClaude
    $env:SZA_SKIP_RELEASE_QUEUE = $savedSkipQueue
    if ($KeepScratch) { Write-Host "scratch kept: $scratch" } else { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host "unblock-audit-harness-gaps tests: $passed of $run passed, $failed failed"
if ($failed -gt 0) { exit 1 }
exit 0
