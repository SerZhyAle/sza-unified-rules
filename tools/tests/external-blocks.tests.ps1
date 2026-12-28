#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for BlockExternal re-checks and winget PR action-label inspection (CANONR-0381).

      1. ConvertFrom-RlWingetPrState & ConvertFrom-RlWingetPulls: OPEN waiting vs Validation-Guide alone vs
         Needs-Author-Feedback / Validation-*-Failed / Validation-*-Error, CLOSED unmerged, MERGED, bad JSON.
      2. Get-ExtBlockTargets: winget PR refs, winget-only in-flight fallback, Store Partner Center vs manual
         staging exclusion, Google Play URL & channels.json track resolution.
      3. Test-ExtStoreSubmissionAction & Test-ExtPlayLifecycleAction: *Failed vs version mismatch vs Published;
         NOT_APPROVED vs IN_REVIEW mitigation vs unverified.
      4. End-to-end check-external-blocks.ps1 over a throwaway repository with SZA_EXT_BLOCKS_STUB (-DryRun -Json
         leaves files byte-identical; apply moves actionable failures to Partial with spec notes + CRLF kept).
      5. block-links.ps1 -Sweep -AllRepos -CheckExternal across a two-repo throwaway portfolio registry (plain
         -Sweep leaves BlockExternal untouched; -Check -CheckExternal exits 2; -Sweep -AllRepos -CheckExternal
         releases BlockByOtherTask and moves actionable BlockExternal to Partial).

    Everything uses throwaway folders and stub files; no network and no real repository.
    Takes -KeepScratch to leave the throwaway folder for inspection.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent)
$specCatalog = Join-Path $SourceRoot 'tools/harness/spec_catalog'
$checkExt = Join-Path $specCatalog 'check-external-blocks.ps1'
$blockLinks = Join-Path $specCatalog 'block-links.ps1'
$pwshExe = [Environment]::ProcessPath
if (-not $pwshExe -or -not (Test-Path -LiteralPath $pwshExe)) { $pwshExe = 'pwsh' }

function Invoke-HarnessCli([string]$ScriptPath, [hashtable]$Arguments = @{}, [string[]]$Switches = @()) {
    # Run in-process (child script scope; exit ends only the called script) so the suite stays in the fast tier.
    $splat = @{}
    foreach ($k in $Arguments.Keys) { $splat[$k] = $Arguments[$k] }
    foreach ($s in $Switches) { $splat[$s] = $true }
    $global:LASTEXITCODE = 0
    $out = & $ScriptPath @splat *>&1
    $code = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
    return [pscustomobject]@{ code = $code; text = (@($out | ForEach-Object { "$_" }) -join "`n") }
}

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

. (Join-Path $specCatalog '_external-blocks.ps1')

$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ('canonr0381-ext-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch | Out-Null

$savedRoot = $env:SZA_PROJECT_ROOT
$savedProfile = $env:SZA_PROFILE_PATH
$savedPortfolio = $env:SZA_PORTFOLIO_ROOT
$savedStub = $env:SZA_EXT_BLOCKS_STUB

function New-ThrowawayRepo {
    param([string]$Name, [string]$Prefix, [string]$ChannelsJson = '')
    $root = Join-Path $scratch $Name
    New-Item -ItemType Directory -Path (Join-Path $root 'PLAN') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $root 'PLAN/archive') -Force | Out-Null
    $profile = @{
        schema  = 1
        paths   = @{
            specsDir       = 'PLAN'
            specArchiveDir = 'PLAN/archive'
            journal        = 'PLAN/spec-catalog.jsonl'
            journalArchive = 'PLAN/spec-catalog-archive.jsonl'
            releasesDir    = 'docs/releases'
        }
        grammar = @{
            ticketIdPattern = "^$Prefix-\d{4}$"
            ticketIdDisplay = "$Prefix-XXXX"
            specFilePattern = "^PLAN/(?:archive/)?${Prefix}-\d{4}_[a-z0-9-]+\.md$"
        }
        probes  = @{ enabled = $false; scanRoots = @() }
    } | ConvertTo-Json -Depth 6
    [IO.File]::WriteAllText((Join-Path $root '.sza-profile.json'), $profile, [Text.UTF8Encoding]::new($false))
    if ($ChannelsJson) {
        New-Item -ItemType Directory -Path (Join-Path $root 'docs/releases') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $root 'docs/releases/channels.json'), $ChannelsJson, [Text.UTF8Encoding]::new($false))
    }
    return $root
}

function Add-ThrowawayTicket {
    param([string]$Root, [string]$Id, [string]$Slug, [string]$Status, [string]$Note = '', [string]$BodyExtra = '', [switch]$Crlf)
    $relFile = "PLAN/${Id}_${Slug}.md"
    $absFile = Join-Path $Root ($relFile -replace '/', '\')
    $nl = if ($Crlf) { "`r`n" } else { "`n" }
    $noteBlock = if ($Note) { "${nl}**Status Note:** $Note" } else { '' }
    $lines = @(
        "# ${Id}_${Slug}",
        '',
        "**Status:** $Status$noteBlock",
        '**Created:** 2026-12-08',
        '',
        '## 0. Owner request (verbatim)',
        '',
        "Request for $Id."
    )
    if ($BodyExtra) { $lines += @('', $BodyExtra) }
    $lines += @('', '## Last Audit', '', '**Date:** 26-12-08 | **Mode:** static | **Outcome:** Partial', '**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 0 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0')
    [IO.File]::WriteAllText($absFile, (($lines -join $nl) + $nl), [Text.UTF8Encoding]::new($false))
    $row = [ordered]@{
        id       = $Id
        name     = $Slug
        status   = $Status
        priority = 50
        file     = $relFile
        created  = '2026-12-08'
        updated  = '2026-12-08 10:00'
    }
    if ($Note) { $row.statusNote = $Note }
    $ledger = Join-Path $Root 'PLAN/spec-catalog.jsonl'
    [IO.File]::AppendAllText($ledger, (($row | ConvertTo-Json -Compress) + "`n"), [Text.UTF8Encoding]::new($false))
    return $absFile
}

function Get-FileSha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

try {
    Test-Case 'winget PR state and pulls parsers distinguish waiting, action-required, closed, and merged' {
        $openWait = ConvertFrom-RlWingetPrState -Json '{"state":"OPEN","labels":[{"name":"Validation-Guide"}],"url":"https://github.com/microsoft/winget-pkgs/pull/1","title":"New version"}' -PrNumber 1
        Assert-That ($openWait.ok -and -not $openWait.actionRequired -and -not $openWait.merged -and $openWait.outcome -ceq 'waiting') 'OPEN with Validation-Guide alone must stay waiting'

        $openFail = ConvertFrom-RlWingetPrState -Json '{"state":"OPEN","labels":[{"name":"Validation-Unattended-Failed"},{"name":"Needs-Author-Feedback"},{"name":"Validation-Guide"}],"url":"https://github.com/microsoft/winget-pkgs/pull/499308","title":"New version"}' -PrNumber 499308
        Assert-That ($openFail.ok -and $openFail.actionRequired -and $openFail.outcome -ceq 'action-required' -and ($openFail.actionLabels -join ',') -ceq 'Validation-Unattended-Failed,Needs-Author-Feedback') 'OPEN with Needs-Author-Feedback + Validation-Unattended-Failed must require action'

        $openErr = ConvertFrom-RlWingetPrState -Json '{"state":"OPEN","labels":[{"name":"Validation-Line-Endings-Error"}]}' -PrNumber 2
        Assert-That ($openErr.ok -and $openErr.actionRequired -and $openErr.actionLabels[0] -ceq 'Validation-Line-Endings-Error') 'Validation-*-Error must require action'

        $closed = ConvertFrom-RlWingetPrState -Json '{"state":"CLOSED","labels":[]}' -PrNumber 3
        Assert-That ($closed.ok -and $closed.actionRequired -and $closed.outcome -ceq 'action-required' -and $closed.reason -match 'closed without merge') 'CLOSED unmerged PR must require action'

        $merged = ConvertFrom-RlWingetPrState -Json '{"state":"MERGED","labels":[]}' -PrNumber 4
        Assert-That ($merged.ok -and -not $merged.actionRequired -and $merged.merged -and $merged.outcome -ceq 'merged') 'MERGED PR must be merged and not actionRequired'

        $bad = ConvertFrom-RlWingetPrState -Json 'not-json' -PrNumber 5
        Assert-That (-not $bad.ok -and -not $bad.actionRequired -and $bad.outcome -ceq 'unverified') 'malformed JSON must be unverified'

        $pulls = @(ConvertFrom-RlWingetPulls -Json '[{"number":10,"title":"New version: Pub.App version 1.2","url":"u1","labels":[{"name":"Validation-Guide"}]},{"number":11,"title":"New version: Pub.App version 1.3","url":"u2","labels":[{"name":"Needs-Author-Feedback"}]}]' -Id 'Pub.App')
        Assert-That ($pulls.Count -eq 2 -and $pulls[0].state -ceq 'submitted' -and $pulls[1].state -ceq 'rejected' -and $pulls[1].note -match 'Needs-Author-Feedback') 'ConvertFrom-RlWingetPulls must map action labels to rejected'
    }

    Test-Case 'target extraction covers winget PRs, in-flight fallback, Store, and Play without staging false positives' {
        $ch = @(
            [pscustomobject]@{ key = 'msstore'; kind = 'msstore'; spec = [pscustomobject]@{ storeId = '9NBLGGH4NNS1' } },
            [pscustomobject]@{ key = 'play'; kind = 'play'; spec = [pscustomobject]@{ id = 'com.example.app'; track = 'production' } },
            [pscustomobject]@{ key = 'play-beta'; kind = 'play'; spec = [pscustomobject]@{ id = 'com.example.app'; track = 'beta' } }
        )

        $t1 = @(Get-ExtBlockTargets -StatusNote 'Microsoft winget review pending (microsoft/winget-pkgs#499308)' -Channels $ch)
        Assert-That ($t1.Count -eq 1 -and $t1[0].kind -ceq 'winget-pr' -and $t1[0].pr -eq 499308) 'shorthand winget-pkgs#499308 failed'

        $t2 = @(Get-ExtBlockTargets -StatusNote 'See https://github.com/microsoft/winget-pkgs/pull/499309 for 26.1207.1' -Channels $ch)
        Assert-That ($t2.Count -eq 1 -and $t2[0].pr -eq 499309 -and $t2[0].versionHint -ceq '26.1207.1') 'URL winget PR + versionHint failed'

        $t3 = @(Get-ExtBlockTargets -StatusNote 'Waiting for winget moderation' -Channels $ch -InFlightWingetPrs @{ '51234' = @{} })
        Assert-That ($t3.Count -eq 1 -and $t3[0].pr -eq 51234) 'winget fallback to in-flight PR failed'

        $t4 = @(Get-ExtBlockTargets -StatusNote 'store submission staged: app.msix - awaiting the owner''s manual Partner Center upload' -Channels $ch)
        Assert-That ($t4.Count -eq 0) 'manual Partner Center staging wait must be excluded'

        $t5 = @(Get-ExtBlockTargets -StatusNote 'Partner Center certification pending for 26.1207.1' -Channels $ch)
        Assert-That ($t5.Count -eq 1 -and $t5[0].kind -ceq 'msstore' -and $t5[0].storeId -ceq '9NBLGGH4NNS1' -and $t5[0].versionHint -ceq '26.1207.1') 'Partner Center target extraction failed'

        $t6 = @(Get-ExtBlockTargets -StatusNote 'Google Play policy review pending' -Channels $ch)
        Assert-That ($t6.Count -eq 2 -and $t6[0].kind -ceq 'play' -and $t6[0].track -ceq 'production' -and $t6[1].track -ceq 'beta') 'Play channel target extraction failed'
    }

    Test-Case 'Store and Play lifecycle evaluators classify failure, version mismatch, IN_REVIEW, and unverified' {
        $storeFail = Test-ExtStoreSubmissionAction -ProbeResult (New-RlProbeResult -Ok $true -Observed @(New-RlObservation -Version '26.1207.1.0' -State 'rejected' -Note 'Store status CertificationFailed')) -StoreId '9NBLGGH4NNS1' -VersionHint '26.1207.1'
        Assert-That ($storeFail.actionRequired -and $storeFail.outcome -ceq 'action-required') 'matching Store CertificationFailed must require action'

        $storeOld = Test-ExtStoreSubmissionAction -ProbeResult (New-RlProbeResult -Ok $true -Observed @(New-RlObservation -Version '26.1001.1.0' -State 'rejected' -Note 'Store status CertificationFailed')) -StoreId '9NBLGGH4NNS1' -VersionHint '26.1207.1'
        Assert-That (-not $storeOld.actionRequired -and $storeOld.outcome -ceq 'waiting') 'older Store version rejection must stay waiting'

        $storeLive = Test-ExtStoreSubmissionAction -ProbeResult (New-RlProbeResult -Ok $true -Observed @(New-RlObservation -Version '26.1207.1.0' -State 'live' -Note 'Store status Published')) -StoreId '9NBLGGH4NNS1' -VersionHint '26.1207.1'
        Assert-That ($storeLive.actionRequired -and $storeLive.outcome -ceq 'action-required') 'matching Published Store submission must trigger actionRequired'

        $storeLiveOld = Test-ExtStoreSubmissionAction -ProbeResult (New-RlProbeResult -Ok $true -Observed @(New-RlObservation -Version '26.1001.1.0' -State 'live' -Note 'Store status Published')) -StoreId '9NBLGGH4NNS1' -VersionHint '26.1207.1'
        Assert-That (-not $storeLiveOld.actionRequired -and $storeLiveOld.outcome -ceq 'waiting') 'older Published Store version must stay waiting'

        $storeCert = Test-ExtStoreSubmissionAction -ProbeResult (New-RlProbeResult -Ok $true -Observed @(New-RlObservation -Version '26.1207.1.0' -State 'submitted' -Note 'Store status Certification')) -StoreId '9NBLGGH4NNS1' -VersionHint '26.1207.1'
        Assert-That (-not $storeCert.actionRequired -and $storeCert.outcome -ceq 'waiting') 'in-flight Store Certification must stay waiting'

        $playRej = Test-ExtPlayLifecycleAction -ProbeResult (New-RlProbeResult -Ok $true -Diagnostics @([pscustomobject]@{ kind = 'play-lifecycle'; release = '2.1'; lifecycle = 'NOT_APPROVED' })) -AppId 'com.x.y' -Track 'production'
        Assert-That ($playRej.actionRequired -and $playRej.outcome -ceq 'action-required') 'Play NOT_APPROVED alone must require action'

        $playMit = Test-ExtPlayLifecycleAction -ProbeResult (New-RlProbeResult -Ok $true -Diagnostics @([pscustomobject]@{ kind = 'play-lifecycle'; release = '2.0'; lifecycle = 'NOT_APPROVED' }, [pscustomobject]@{ kind = 'play-lifecycle'; release = '2.1'; lifecycle = 'IN_REVIEW' })) -AppId 'com.x.y' -Track 'production'
        Assert-That (-not $playMit.actionRequired -and $playMit.outcome -ceq 'waiting') 'Play NOT_APPROVED alongside IN_REVIEW must stay waiting'

        $playUnv = Test-ExtPlayLifecycleAction -ProbeResult (New-RlProbeResult -Ok $false -Reason 'no credential') -AppId 'com.x.y' -Track 'production'
        Assert-That (-not $playUnv.actionRequired -and $playUnv.outcome -ceq 'unverified') 'Play failed probe must be unverified'
    }

    Test-Case 'a Chrome Web Store wait never targets msstore, and Store needs the named version (CANONR-0551)' {
        $note = 'Waiting for Chrome Web Store review and Edge Add-ons certification of 26.1216.1321; both public probes still serve 26.1212.215.'
        $ch = @([pscustomobject]@{ kind = 'msstore'; spec = [pscustomobject]@{ storeId = '9NBLGGH4NNS1' } })
        $t = @(Get-ExtBlockTargets -StatusNote $note -Channels $ch)
        Assert-That ($t.Count -eq 1 -and $t[0].kind -ceq 'chrome') 'expected only the unresolved chrome target'
        $newer = Test-ExtStoreSubmissionAction -ProbeResult (New-RlProbeResult -Ok $true -Observed @(New-RlObservation -Version '26.1217.13.0' -State 'live')) -StoreId '9NBLGGH4NNS1' -VersionHint '26.1216.1321'
        Assert-That (-not $newer.actionRequired -and $newer.outcome -ceq 'waiting') 'a different Store version must not count as passed'
        $repo = New-ThrowawayRepo -Name 'twowaits' -Prefix 'TWOWAI' -ChannelsJson '{"schema":"1","packages":[{"id":"ext"}],"channels":[{"key":"edge","channel":"edge","package":"ext","id":"abcdefghijklmnopabcdefghijklmnop"},{"key":"chrome","channel":"chrome","package":"ext","id":"ponmlkjihgfedcbaponmlkjihgfedcba"}]}'
        [void](Add-ThrowawayTicket -Root $repo -Id 'TWOWAI-0001' -Slug 'two-stores' -Status 'BlockExternal' -Note $note)
        $env:SZA_PROJECT_ROOT = $repo; $env:SZA_PROFILE_PATH = $null; $env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'no-portfolio'
        $env:SZA_EXT_BLOCKS_STUB = Join-Path $scratch 'twowaits-stub.json'
        foreach ($pair in @(@('26.1212.215', 'waiting'), @('26.1216.1321', 'would-move'))) {
            $stub = @{ 'edge:abcdefghijklmnopabcdefghijklmnop' = @{ version = '26.1216.1321' }; 'chrome:ponmlkjihgfedcbaponmlkjihgfedcba' = @{ version = $pair[0] } } | ConvertTo-Json
            [IO.File]::WriteAllText($env:SZA_EXT_BLOCKS_STUB, $stub)
            $res = Invoke-HarnessCli -ScriptPath $checkExt -Switches @('DryRun', 'Json')
            $row = @($res.text | ConvertFrom-Json)[0]
            Assert-That ($row.action -ceq $pair[1]) "chrome $($pair[0]): expected $($pair[1]), got $($row.action): $($row.reason)"
        }
    }

    Test-Case 'check-external-blocks.ps1 dry-run is read-only and apply moves only actionable BlockExternal tickets to Partial' {
        $channelsJson = '{"schema":"1","packages":[{"id":"app"}],"channels":[{"key":"msstore","channel":"msstore","storeId":"9NBLGGH4NNS1"},{"key":"play","channel":"play","id":"com.example.app","track":"production"}]}'
        $repo = New-ThrowawayRepo -Name 'repo1' -Prefix 'WINSUT' -ChannelsJson $channelsJson

        $fFail = Add-ThrowawayTicket -Root $repo -Id 'WINSUT-0047' -Slug 'winget-fail' -Status 'BlockExternal' -Note 'Pending microsoft/winget-pkgs#499308' -Crlf
        $fClosed = Add-ThrowawayTicket -Root $repo -Id 'WINSUT-0048' -Slug 'winget-closed' -Status 'BlockExternal' -Note 'Pending https://github.com/microsoft/winget-pkgs/pull/499309'
        $fWait = Add-ThrowawayTicket -Root $repo -Id 'WINSUT-0049' -Slug 'winget-wait' -Status 'BlockExternal' -Note 'Pending microsoft/winget-pkgs#499310'
        $fMerged = Add-ThrowawayTicket -Root $repo -Id 'WINSUT-0050' -Slug 'winget-merged' -Status 'BlockExternal' -Note 'Pending microsoft/winget-pkgs#499311'
        $fUnv = Add-ThrowawayTicket -Root $repo -Id 'WINSUT-0051' -Slug 'winget-unverified' -Status 'BlockExternal' -Note 'Pending microsoft/winget-pkgs#499312'
        $fStore = Add-ThrowawayTicket -Root $repo -Id 'WINSUT-0052' -Slug 'store-fail' -Status 'BlockExternal' -Note 'Partner Center certification pending for 26.1207.1'
        $fPlay = Add-ThrowawayTicket -Root $repo -Id 'WINSUT-0053' -Slug 'play-fail' -Status 'BlockExternal' -Note 'Google Play review pending'
        $fSkip = Add-ThrowawayTicket -Root $repo -Id 'WINSUT-0054' -Slug 'hardware-wait' -Status 'BlockExternal' -Note 'Waiting for test phone delivery'

        $stubPath = Join-Path $scratch 'ext-stub.json'
        $stubObj = @{
            'winget:499308'          = @{ state = 'OPEN'; labels = @(@{ name = 'Validation-Unattended-Failed' }, @{ name = 'Needs-Author-Feedback' }, @{ name = 'Validation-Guide' }); url = 'https://github.com/microsoft/winget-pkgs/pull/499308' }
            'winget:499309'          = @{ state = 'CLOSED'; labels = @(); url = 'https://github.com/microsoft/winget-pkgs/pull/499309' }
            'winget:499310'          = @{ state = 'OPEN'; labels = @(@{ name = 'Validation-Guide' }); url = 'https://github.com/microsoft/winget-pkgs/pull/499310' }
            'winget:499311'          = @{ state = 'MERGED'; labels = @(); url = 'https://github.com/microsoft/winget-pkgs/pull/499311' }
            'winget:499312'          = @{ ok = $false; reason = 'gh pr view failed: HTTP 502' }
            'msstore:9NBLGGH4NNS1'   = @{ raw = '{"Id":"2","Status":"CertificationFailed","ApplicationPackages":[{"Version":"26.1207.1.0"}]}' }
            'play:com.example.app/production' = @{ response = @{ releases = @(@{ releaseName = '2.0'; track = 'production'; releaseLifecycleState = 'RELEASE_LIFECYCLE_STATE_NOT_APPROVED' }) } }
        }
        [IO.File]::WriteAllText($stubPath, ($stubObj | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))

        $ledgerPath = Join-Path $repo 'PLAN/spec-catalog.jsonl'
        $ledgerHash0 = Get-FileSha256 $ledgerPath
        $failHash0 = Get-FileSha256 $fFail

        $env:SZA_PROJECT_ROOT = $repo
        $env:SZA_PROFILE_PATH = $null
        $env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'no-portfolio'
        $env:SZA_EXT_BLOCKS_STUB = $stubPath

        $dryRes = Invoke-HarnessCli -ScriptPath $checkExt -Switches @('DryRun', 'Json')
        Assert-That ($dryRes.code -eq 0) "dry-run failed: $($dryRes.text)"
        $dryRows = @(($dryRes.text | ConvertFrom-Json))
        Assert-That ($dryRows.Count -eq 8) "expected 8 dry-run rows, got $($dryRows.Count)"
        $byId = @{}; foreach ($r in $dryRows) { $byId[$r.id] = $r }
        Assert-That ($byId['WINSUT-0047'].action -ceq 'would-move' -and $byId['WINSUT-0048'].action -ceq 'would-move' -and $byId['WINSUT-0052'].action -ceq 'would-move' -and $byId['WINSUT-0053'].action -ceq 'would-move') 'expected 4 would-move rows'
        Assert-That ($byId['WINSUT-0049'].action -ceq 'waiting' -and $byId['WINSUT-0050'].action -ceq 'merged' -and $byId['WINSUT-0051'].action -ceq 'unverified' -and $byId['WINSUT-0054'].action -ceq 'skipped') 'unexpected non-actionable dry-run actions'
        Assert-That ((Get-FileSha256 $ledgerPath) -ceq $ledgerHash0 -and (Get-FileSha256 $fFail) -ceq $failHash0) 'dry-run modified files'

        # Exercise Add-ExtBlockSpecNote directly in-process (written, before Last Audit, CRLF preserved, idempotent).
        $w1 = Add-ExtBlockSpecNote -File $fFail -HeadingDate '2026-12-10' -SourceText 'microsoft/winget-pkgs#499308' -StateText 'OPEN' -LabelsText 'Validation-Unattended-Failed, Needs-Author-Feedback' -Reason 'winget-pkgs PR#499308 requires author action' -PreviousNote 'Pending microsoft/winget-pkgs#499308'
        $w2 = Add-ExtBlockSpecNote -File $fFail -HeadingDate '2026-12-10' -SourceText 'microsoft/winget-pkgs#499308' -StateText 'OPEN' -LabelsText 'Validation-Unattended-Failed, Needs-Author-Feedback' -Reason 'winget-pkgs PR#499308 requires author action' -PreviousNote 'Pending microsoft/winget-pkgs#499308'
        Assert-That ($w1 -ceq 'written' -and $w2 -ceq 'unchanged') "Add-ExtBlockSpecNote expected written/unchanged, got $w1/$w2"

        $failText = [IO.File]::ReadAllText($fFail)
        Assert-That ($failText.Contains("`r`n")) 'CRLF line endings were not preserved on WINSUT-0047'
        Assert-That ($failText -match '### External block check \(' -and $failText.IndexOf('### External block check') -lt $failText.IndexOf('## Last Audit')) 'External block check section was not inserted before Last Audit'
        Assert-That ($failText -match 'Request for WINSUT-0047\.') 'Owner request was disturbed'
    }

    Test-Case 'check-external-blocks -AllRepos and block-links.ps1 -Sweep -CheckExternal integrate cleanly' {
        $repoA = New-ThrowawayRepo -Name 'repoA' -Prefix 'ALPHAA'
        $repoB = New-ThrowawayRepo -Name 'repoB' -Prefix 'BETABB'

        [void](Add-ThrowawayTicket -Root $repoA -Id 'ALPHAA-0001' -Slug 'ext-wait' -Status 'BlockExternal' -Note 'Pending microsoft/winget-pkgs#5002')
        [void](Add-ThrowawayTicket -Root $repoB -Id 'BETABB-0003' -Slug 'blocker-local' -Status 'In Progress' -BodyExtra "## Blocked tickets`n`n- Blocks: BETABB-0001 | was: Draft | since: 2026-12-01")
        [void](Add-ThrowawayTicket -Root $repoB -Id 'BETABB-0001' -Slug 'waiting-task' -Status 'BlockByOtherTask' -Note 'Blocker: BETABB-0003')
        [void](Add-ThrowawayTicket -Root $repoB -Id 'BETABB-0002' -Slug 'ext-winget' -Status 'BlockExternal' -Note 'Pending microsoft/winget-pkgs#5001')

        $pfRoot = Join-Path $scratch 'portfolio'
        New-Item -ItemType Directory -Path $pfRoot -Force | Out-Null
        $regJson = @{
            schema = 1
            repos  = @(
                @{ key = 'alphaa'; path = $repoA; enabled = $true },
                @{ key = 'betabb'; path = $repoB; enabled = $true }
            )
        } | ConvertTo-Json -Depth 4
        [IO.File]::WriteAllText((Join-Path $pfRoot 'repos.json'), $regJson, [Text.UTF8Encoding]::new($false))

        $stubPath2 = Join-Path $scratch 'ext-stub2.json'
        [IO.File]::WriteAllText($stubPath2, '{"winget:5001":{"state":"OPEN","labels":[{"name":"Needs-Author-Feedback"}]},"winget:5002":{"state":"OPEN","labels":[{"name":"Validation-Guide"}]}}', [Text.UTF8Encoding]::new($false))

        $env:SZA_PORTFOLIO_ROOT = $pfRoot
        $env:SZA_EXT_BLOCKS_STUB = $stubPath2
        $env:SZA_PROJECT_ROOT = $repoB
        $env:SZA_PROFILE_PATH = $null

        $allDryRes = Invoke-HarnessCli -ScriptPath $checkExt -Switches @('AllRepos', 'DryRun', 'Json')
        Assert-That ($allDryRes.code -eq 0) "-AllRepos -DryRun -Json failed: $($allDryRes.text)"
        $allDryRows = @(($allDryRes.text | ConvertFrom-Json))
        Assert-That ($allDryRows.Count -eq 2) "expected 2 -AllRepos rows, got $($allDryRows.Count)"
        $byRepoId = @{}; foreach ($r in $allDryRows) { $byRepoId["$($r.repo):$($r.id)"] = $r }
        Assert-That ($byRepoId['alphaa:ALPHAA-0001'].action -ceq 'waiting' -and $byRepoId['betabb:BETABB-0002'].action -ceq 'would-move') '-AllRepos -DryRun -Json verdicts wrong'

        $env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'no-portfolio'

        $badFlagRes = Invoke-HarnessCli -ScriptPath $blockLinks -Arguments @{ Id = 'BETABB-0001' } -Switches @('Check', 'CheckExternal')
        Assert-That ($badFlagRes.code -eq 2) "-Check -CheckExternal must exit 2, got $($badFlagRes.code) ($($badFlagRes.text))"

        $plainSweepRes = Invoke-HarnessCli -ScriptPath $blockLinks -Switches @('Sweep')
        Assert-That ($plainSweepRes.code -eq 0) "plain -Sweep failed: $($plainSweepRes.text)"
        $bRows1 = @{}; foreach ($ln in [IO.File]::ReadAllLines((Join-Path $repoB 'PLAN/spec-catalog.jsonl'))) { if ($ln.Trim()) { $o = $ln | ConvertFrom-Json; $bRows1[$o.id] = $o } }
        Assert-That ($bRows1['BETABB-0002'].status -ceq 'BlockExternal' -and $bRows1['BETABB-0001'].status -ceq 'BlockByOtherTask') 'plain -Sweep should leave BETABB-0001 held and BETABB-0002 untouched'

        # Dry-run with BETABB-0003 Implemented verifies both blocker-release and external-check composition without spawning update.ps1 twice.
        $bLedger = Join-Path $repoB 'PLAN/spec-catalog.jsonl'
        $bLedgerOrig = [IO.File]::ReadAllText($bLedger)
        [IO.File]::WriteAllText($bLedger, ($bLedgerOrig -replace '"status":"In Progress"', '"status":"Implemented"'), [Text.UTF8Encoding]::new($false))
        $drySweepRes = Invoke-HarnessCli -ScriptPath $blockLinks -Switches @('Sweep', 'CheckExternal', 'DryRun')
        Assert-That ($drySweepRes.code -eq 0 -and $drySweepRes.text -match 'BETABB-0001 released: would move' -and $drySweepRes.text -match 'BETABB-0002 would move BlockExternal -> Partial') "-Sweep -CheckExternal -DryRun failed: $($drySweepRes.text)"

        # Restore BETABB-0003 In Progress so apply exercises block-links.ps1 -Sweep -CheckExternal moving BETABB-0002 -> Partial.
        [IO.File]::WriteAllText($bLedger, $bLedgerOrig, [Text.UTF8Encoding]::new($false))
        $fullSweepRes = Invoke-HarnessCli -ScriptPath $blockLinks -Switches @('Sweep', 'CheckExternal')
        Assert-That ($fullSweepRes.code -eq 0) "-Sweep -CheckExternal failed: $($fullSweepRes.text)"
        $bRows2 = @{}; foreach ($ln in [IO.File]::ReadAllLines($bLedger)) { if ($ln.Trim()) { $o = $ln | ConvertFrom-Json; $bRows2[$o.id] = $o } }
        Assert-That ($bRows2['BETABB-0001'].status -ceq 'BlockByOtherTask') "BETABB-0001 should remain BlockByOtherTask while BETABB-0003 is In Progress (got $($bRows2['BETABB-0001'].status))"
        Assert-That ($bRows2['BETABB-0002'].status -ceq 'Partial' -and $bRows2['BETABB-0002'].statusNote -match 'Needs-Author-Feedback') "-Sweep -CheckExternal must move BETABB-0002 to Partial with Needs-Author-Feedback (got $($bRows2['BETABB-0002'].status))"
    }

    Test-Case 'Play versionCode (versionName) parsing and internal track filtering prevent false BlockExternal unblocks (CANONR-0448)' {
        Assert-That ((ConvertFrom-ExtPlayReleaseVersion '261117170 (2.61.1171.702)') -ceq '2.61.1171.702') 'ConvertFrom-ExtPlayReleaseVersion must extract parenthesized versionName'
        Assert-That ($null -eq (Compare-ExtVersion '261117170' '2.61.2120.355')) 'Compare-ExtVersion must not compare bare numeric versionCode against dotted versionName'

        $oldPub = Test-ExtPlayLifecycleAction `
            -ProbeResult (New-RlProbeResult -Ok $true -Diagnostics @([pscustomobject]@{ kind = 'play-lifecycle'; release = '261117170 (2.61.1171.702)'; lifecycle = 'PUBLISHED' })) `
            -AppId 'com.example.app' -Track 'production' -VersionHint '2.61.2120.355'
        Assert-That (-not $oldPub.actionRequired -and $oldPub.outcome -ceq 'waiting') "Old Play release '261117170 (2.61.1171.702)' must stay waiting for 2.61.2120.355 (got $($oldPub.outcome): $($oldPub.reason))"

        $bareCodePub = Test-ExtPlayLifecycleAction `
            -ProbeResult (New-RlProbeResult -Ok $true -Diagnostics @([pscustomobject]@{ kind = 'play-lifecycle'; release = '261117170'; lifecycle = 'PUBLISHED' })) `
            -AppId 'com.example.app' -Track 'production' -VersionHint '2.61.2120.355'
        Assert-That (-not $bareCodePub.actionRequired -and $bareCodePub.outcome -ceq 'waiting') 'Bare numeric versionCode PUBLISHED must not match dotted VersionHint'

        $matchPub = Test-ExtPlayLifecycleAction `
            -ProbeResult (New-RlProbeResult -Ok $true -Diagnostics @([pscustomobject]@{ kind = 'play-lifecycle'; release = '261212035 (2.61.2120.355)'; lifecycle = 'PUBLISHED' })) `
            -AppId 'com.example.app' -Track 'production' -VersionHint '2.61.2120.355'
        Assert-That ($matchPub.actionRequired -and $matchPub.outcome -ceq 'action-required' -and $matchPub.state -ceq 'PUBLISHED') 'Matching Play release versionName must trigger action-required PUBLISHED'

        $playChannels = @(
            [pscustomobject]@{ key = 'play-prod'; kind = 'play'; spec = [pscustomobject]@{ id = 'com.example.app'; track = 'production' } },
            [pscustomobject]@{ key = 'play-wear-prod'; kind = 'play'; spec = [pscustomobject]@{ id = 'com.example.app'; track = 'wear:production' } },
            [pscustomobject]@{ key = 'play-int'; kind = 'play'; spec = [pscustomobject]@{ id = 'com.example.app'; track = 'internal' } },
            [pscustomobject]@{ key = 'play-wear-int'; kind = 'play'; spec = [pscustomobject]@{ id = 'com.example.app'; track = 'wear:internal' } }
        )

        $prodTargets = @(Get-ExtBlockTargets -StatusNote 'Google Play production and wear:production review pending for 2.61.2120.355' -Channels $playChannels)
        $prodTracks = @($prodTargets | ForEach-Object { $_.track })
        Assert-That ($prodTracks.Count -eq 2 -and ($prodTracks -contains 'production') -and ($prodTracks -contains 'wear:production')) "Production note must exclude internal tracks, got: $($prodTracks -join ', ')"

        $urlTargets = @(Get-ExtBlockTargets -StatusNote 'Waiting for https://play.google.com/store/apps/details?id=com.example.app review of 2.61.2120.355' -Channels $playChannels)
        $urlTracks = @($urlTargets | ForEach-Object { $_.track })
        Assert-That ($urlTracks.Count -eq 2 -and ($urlTracks -contains 'production') -and ($urlTracks -contains 'wear:production')) "Play URL note without internal mention must exclude internal tracks, got: $($urlTracks -join ', ')"

        $intTargets = @(Get-ExtBlockTargets -StatusNote 'Google Play internal testing review pending for 2.61.2120.355' -Channels $playChannels)
        $intTracks = @($intTargets | ForEach-Object { $_.track })
        Assert-That ($intTracks.Count -eq 4 -and ($intTracks -contains 'internal') -and ($intTracks -contains 'wear:internal')) "Internal testing note must include internal tracks, got: $($intTracks -join ', ')"
    }

    Test-Case 'Play versionCode-only notes match PUBLISHED readings by versionCode without internal-track leaks (CANONR-0660)' {
        Assert-That (((Get-ExtVersionCodes 'Google Play review of com.example.app versionCodes 261217213/261217218, sent 2026-12-17') -join ',') -ceq '261217213,261217218') 'versionCodes slash list must extract both codes'
        Assert-That (((Get-ExtVersionCodes 'Google Play review versionCode=261217213, 2026-12-17') -join ',') -ceq '261217213') 'single versionCode= must extract one code and ignore date'
        Assert-That (@(Get-ExtVersionCodes 'Google Play review of 2.61.2172.130').Count -eq 0) 'dotted version alone must yield no versionCodes'
        Assert-That (@(Get-ExtVersionCodes 'Google Play error code 403').Count -eq 0) 'generic error code must yield no versionCodes'

        $dottedMatch = Test-ExtPlayLifecycleAction `
            -ProbeResult (New-RlProbeResult -Ok $true -Diagnostics @([pscustomobject]@{ kind = 'play-lifecycle'; release = '2.61.2172.130'; versionCodes = @('261217213'); lifecycle = 'PUBLISHED' })) `
            -AppId 'com.example.app' -Track 'production' -VersionCodes @('261217213', '261217218')
        Assert-That ($dottedMatch.actionRequired -and $dottedMatch.outcome -ceq 'action-required' -and $dottedMatch.state -ceq 'PUBLISHED' -and $dottedMatch.passed) 'Dotted release with matching versionCodes must report PUBLISHED passed'

        $bareMatch = Test-ExtPlayLifecycleAction `
            -ProbeResult (New-RlProbeResult -Ok $true -Diagnostics @([pscustomobject]@{ kind = 'play-lifecycle'; release = '261217218'; lifecycle = 'PUBLISHED' })) `
            -AppId 'com.example.app' -Track 'wear:production' -VersionCodes @('261217213', '261217218')
        Assert-That ($bareMatch.actionRequired -and $bareMatch.outcome -ceq 'action-required' -and $bareMatch.state -ceq 'PUBLISHED' -and $bareMatch.passed) 'Bare numeric release matching versionCodes must report PUBLISHED passed'

        $olderCode = Test-ExtPlayLifecycleAction `
            -ProbeResult (New-RlProbeResult -Ok $true -Diagnostics @([pscustomobject]@{ kind = 'play-lifecycle'; release = '2.61.1171.702'; versionCodes = @('261117170'); lifecycle = 'PUBLISHED' })) `
            -AppId 'com.example.app' -Track 'production' -VersionCodes @('261217213', '261217218')
        Assert-That (-not $olderCode.actionRequired -and $olderCode.outcome -ceq 'waiting') 'Older non-matching versionCode PUBLISHED must stay waiting'

        $inRevPlusOldPub = Test-ExtPlayLifecycleAction `
            -ProbeResult (New-RlProbeResult -Ok $true -Diagnostics @(
                    [pscustomobject]@{ kind = 'play-lifecycle'; release = '2.61.2172.130'; versionCodes = @('261217213'); lifecycle = 'IN_REVIEW' },
                    [pscustomobject]@{ kind = 'play-lifecycle'; release = '2.61.1171.702'; versionCodes = @('261117170'); lifecycle = 'PUBLISHED' }
                )) `
            -AppId 'com.example.app' -Track 'production' -VersionCodes @('261217213', '261217218')
        Assert-That (-not $inRevPlusOldPub.actionRequired -and $inRevPlusOldPub.outcome -ceq 'waiting') 'Matching IN_REVIEW alongside older PUBLISHED must stay waiting'

        $matchPubPlusOldRej = Test-ExtPlayLifecycleAction `
            -ProbeResult (New-RlProbeResult -Ok $true -Diagnostics @(
                    [pscustomobject]@{ kind = 'play-lifecycle'; release = '2.61.2172.130'; versionCodes = @('261217213'); lifecycle = 'PUBLISHED' },
                    [pscustomobject]@{ kind = 'play-lifecycle'; release = '2.61.1171.702'; versionCodes = @('261117170'); lifecycle = 'NOT_APPROVED' }
                )) `
            -AppId 'com.example.app' -Track 'production' -VersionCodes @('261217213', '261217218')
        Assert-That ($matchPubPlusOldRej.actionRequired -and $matchPubPlusOldRej.state -ceq 'PUBLISHED' -and $matchPubPlusOldRej.passed) 'Matching PUBLISHED must not be masked by older NOT_APPROVED'

        $channelsJson = '{"schema":"1","packages":[{"id":"app"}],"channels":[{"key":"play-prod","channel":"play","id":"com.example.app","track":"production"},{"key":"play-wear-prod","channel":"play","id":"com.example.app","track":"wear:production"},{"key":"play-int","channel":"play","id":"com.example.app","track":"internal"},{"key":"play-wear-int","channel":"play","id":"com.example.app","track":"wear:internal"}]}'
        $repo = New-ThrowawayRepo -Name 'playvc' -Prefix 'PLAYVC' -ChannelsJson $channelsJson
        [void](Add-ThrowawayTicket -Root $repo -Id 'PLAYVC-0001' -Slug 'play-vc-wait' -Status 'BlockExternal' -Note 'Google Play review of com.example.app versionCodes 261217213/261217218, sent 2026-12-17')

        $env:SZA_PROJECT_ROOT = $repo
        $env:SZA_PROFILE_PATH = $null
        $env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'no-portfolio'
        $stubFile = Join-Path $scratch 'playvc-stub.json'
        $env:SZA_EXT_BLOCKS_STUB = $stubFile

        # Sub-check A: internal tracks PUBLISHED with matching codes must not unblock production wait (CANONR-0448 guard).
        $stubA = @{
            'play:com.example.app/internal'        = @{ response = @{ releases = @(@{ releaseName = '2.61.2172.130'; track = 'internal'; releaseLifecycleState = 'RELEASE_LIFECYCLE_STATE_PUBLISHED'; activeArtifacts = @(@{ versionCode = '261217213' }) }) } }
            'play:com.example.app/wear:internal'   = @{ response = @{ releases = @(@{ releaseName = '261217218'; track = 'wear:internal'; releaseLifecycleState = 'RELEASE_LIFECYCLE_STATE_PUBLISHED'; activeArtifacts = @(@{ versionCode = '261217218' }) }) } }
            'play:com.example.app/production'      = @{ response = @{ releases = @(@{ releaseName = '2.61.1171.702'; track = 'production'; releaseLifecycleState = 'RELEASE_LIFECYCLE_STATE_PUBLISHED'; activeArtifacts = @(@{ versionCode = '261117170' }) }) } }
            'play:com.example.app/wear:production' = @{ response = @{ releases = @(@{ releaseName = '261217218'; track = 'wear:production'; releaseLifecycleState = 'RELEASE_LIFECYCLE_STATE_IN_REVIEW'; activeArtifacts = @(@{ versionCode = '261217218' }) }) } }
        } | ConvertTo-Json -Depth 8
        [IO.File]::WriteAllText($stubFile, $stubA, [Text.UTF8Encoding]::new($false))
        $resA = Invoke-HarnessCli -ScriptPath $checkExt -Arguments @{ Id = 'PLAYVC-0001' } -Switches @('DryRun', 'Json')
        Assert-That ($resA.code -eq 0) "playvc sub-check A failed: $($resA.text)"
        $rowA = @($resA.text | ConvertFrom-Json)[0]
        Assert-That ($rowA.action -ceq 'waiting') "internal PUBLISHED must not satisfy production wait, got $($rowA.action): $($rowA.reason)"

        # Sub-check B: production and wear:production PUBLISHED with matching versionCodes unblock the ticket.
        $stubB = @{
            'play:com.example.app/production'      = @{ response = @{ releases = @(@{ releaseName = '2.61.2172.130'; track = 'production'; releaseLifecycleState = 'RELEASE_LIFECYCLE_STATE_PUBLISHED'; activeArtifacts = @(@{ versionCode = '261217213' }) }) } }
            'play:com.example.app/wear:production' = @{ response = @{ releases = @(@{ releaseName = '261217218'; track = 'wear:production'; releaseLifecycleState = 'RELEASE_LIFECYCLE_STATE_PUBLISHED'; activeArtifacts = @(@{ versionCode = '261217218' }) }) } }
        } | ConvertTo-Json -Depth 8
        [IO.File]::WriteAllText($stubFile, $stubB, [Text.UTF8Encoding]::new($false))
        $resB = Invoke-HarnessCli -ScriptPath $checkExt -Arguments @{ Id = 'PLAYVC-0001' } -Switches @('DryRun', 'Json')
        Assert-That ($resB.code -eq 0) "playvc sub-check B failed: $($resB.text)"
        $rowB = @($resB.text | ConvertFrom-Json)[0]
        Assert-That ($rowB.action -ceq 'would-move' -and $rowB.targetStatus -ceq 'Partial') "expected would-move -> Partial, got $($rowB.action)/$($rowB.targetStatus): $($rowB.reason)"
        Assert-That ($rowB.reason -match '2\.61\.2172\.130.*PUBLISHED' -and $rowB.reason -match '261217218.*PUBLISHED') "unexpected reason: $($rowB.reason)"
    }

    Test-Case 'Store Health/WER diagnostic waits and version-less Published responses never unlock (CANONR-1370)' {
        $ch = @([pscustomobject]@{ key = 'msstore'; kind = 'msstore'; spec = [pscustomobject]@{ storeId = '9N59Z73WZ53C' } })

        $werNote = 'Waiting for Microsoft WER / Partner Center Health diagnostic data and stacks (all 10 30-day hits on 9N59Z73WZ53C are Uncategorized with no stacks; Store Submission 15 version 26.1217.23.0 was already Published since 2026-12-17).'
        Assert-That (Test-ExtStoreHealthWaitNote -StatusNote $werNote) 'WER / Partner Center Health note must be classified as Health wait'
        Assert-That (@(Get-ExtBlockTargets -StatusNote $werNote -Channels $ch).Count -eq 0) 'WER / Partner Center Health note must produce no msstore target'

        $urlHealth = 'Waiting for WER crash/hang telemetry on https://apps.microsoft.com/detail/9N59Z73WZ53C (crashCount 5, hangCount 4)'
        Assert-That (@(Get-ExtBlockTargets -StatusNote $urlHealth -Channels $ch).Count -eq 0) 'Store detail URL with Health/WER context must produce no msstore target'

        $noVerHealth = 'Partner Center Health: waiting for stack traces on Microsoft Store app'
        Assert-That (@(Get-ExtBlockTargets -StatusNote $noVerHealth -Channels $ch).Count -eq 0) 'Health note without version must produce no msstore target'

        $subCrashFix = 'Partner Center certification pending for 26.1217.23.0 crash fix'
        Assert-That (-not (Test-ExtStoreHealthWaitNote -StatusNote $subCrashFix)) 'Submission review wait mentioning crash fix must not be excluded'
        $subTargets = @(Get-ExtBlockTargets -StatusNote $subCrashFix -Channels $ch)
        Assert-That ($subTargets.Count -eq 1 -and $subTargets[0].kind -ceq 'msstore' -and $subTargets[0].storeId -ceq '9N59Z73WZ53C') 'Submission review wait mentioning crash fix must still target msstore'

        $subDumpFix = 'Partner Center submission pending for crash dump fix (26.1217.23.0)'
        Assert-That (-not (Test-ExtStoreHealthWaitNote -StatusNote $subDumpFix)) 'Active submission pending wait mentioning crash dump must not be excluded'
        Assert-That (@(Get-ExtBlockTargets -StatusNote $subDumpFix -Channels $ch).Count -eq 1) 'Active submission pending wait must still target msstore'

        $noHintPub = Test-ExtStoreSubmissionAction -ProbeResult (New-RlProbeResult -Ok $true -Observed @(New-RlObservation -Version '26.1217.23.0' -State 'live' -Note 'Store status Published')) -StoreId '9N59Z73WZ53C'
        Assert-That (-not $noHintPub.actionRequired -and $noHintPub.outcome -ceq 'unverified' -and $noHintPub.state -ceq 'NO_DATA') "Published without VersionHint must be unverified, got $($noHintPub.outcome)/$($noHintPub.actionRequired)"

        $matchPub = Test-ExtStoreSubmissionAction -ProbeResult (New-RlProbeResult -Ok $true -Observed @(New-RlObservation -Version '26.1217.23.0' -State 'live' -Note 'Store status Published')) -StoreId '9N59Z73WZ53C' -VersionHint '26.1217.23.0'
        Assert-That ($matchPub.actionRequired -and $matchPub.outcome -ceq 'action-required' -and $matchPub.passed) 'Published matching VersionHint must still unlock'

        $channelsJson = '{"schema":"1","packages":[{"id":"app"}],"channels":[{"key":"msstore","channel":"msstore","storeId":"9N59Z73WZ53C"}]}'
        $repo = New-ThrowawayRepo -Name 'storehealth' -Prefix 'STHLTH' -ChannelsJson $channelsJson
        [void](Add-ThrowawayTicket -Root $repo -Id 'STHLTH-0001' -Slug 'wer-health-wait' -Status 'BlockExternal' -Note $werNote)
        [void](Add-ThrowawayTicket -Root $repo -Id 'STHLTH-0002' -Slug 'store-sub-wait' -Status 'BlockExternal' -Note $subCrashFix)

        $env:SZA_PROJECT_ROOT = $repo
        $env:SZA_PROFILE_PATH = $null
        $env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'no-portfolio'
        $stubFile = Join-Path $scratch 'storehealth-stub.json'
        [IO.File]::WriteAllText($stubFile, '{"msstore:9N59Z73WZ53C":{"raw":"{\"Id\":\"15\",\"Status\":\"Published\",\"ApplicationPackages\":[{\"Version\":\"26.1217.23.0\"}]}"}}', [Text.UTF8Encoding]::new($false))
        $env:SZA_EXT_BLOCKS_STUB = $stubFile

        $res = Invoke-HarnessCli -ScriptPath $checkExt -Switches @('DryRun', 'Json')
        Assert-That ($res.code -eq 0) "storehealth dry-run failed: $($res.text)"
        $byId = @{}; foreach ($r in @($res.text | ConvertFrom-Json)) { $byId[$r.id] = $r }
        Assert-That ($byId['STHLTH-0001'].action -ceq 'skipped' -and $byId['STHLTH-0001'].targetStatus -ceq 'BlockExternal') "STHLTH-0001 must stay BlockExternal (skipped), got $($byId['STHLTH-0001'].action)/$($byId['STHLTH-0001'].targetStatus)"
        Assert-That ($byId['STHLTH-0002'].action -ceq 'would-move' -and $byId['STHLTH-0002'].targetStatus -ceq 'Partial') "STHLTH-0002 must unlock to Partial, got $($byId['STHLTH-0002'].action)/$($byId['STHLTH-0002'].targetStatus)"
    }
} finally {
    $env:SZA_PROJECT_ROOT = $savedRoot
    $env:SZA_PROFILE_PATH = $savedProfile
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolio
    $env:SZA_EXT_BLOCKS_STUB = $savedStub
    if ($KeepScratch) { Write-Host "scratch kept: $scratch" } else { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host "external-blocks tests: $passed of $run passed, $failed failed"
if ($failed -gt 0) { exit 1 }
exit 0
