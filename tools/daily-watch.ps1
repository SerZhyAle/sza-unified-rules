#requires -Version 7.0
<#
.SYNOPSIS
    Run the daily read-only portfolio watch routine: store reviews/crashes, forum threads, release probes, and external blocks.

.DESCRIPTION
    Orchestrates scheduled portfolio watch operations in one idempotent command:
      1. Store watch (`tools/store-watch.ps1`): Google Play reviews & crash/ANR error issues, Microsoft Store
         Display Catalog ratings, VS Code Marketplace ratings, and Chrome/Edge console status.
      2. Forum thread watch (`tools/forum-thread-watcher.ps1`): active forum threads + Gmail notification fallback
         (runs when forum inputs or -UsePqReleasesForForum are provided).
      3. Release channel probe (`pq releases -Probe`): read-only channel probe updating local release ledgers on change.
      4. External blocks check (`spec_catalog/check-external-blocks.ps1 -AllRepos`): checks BlockExternal store/PR waits.

    Writes a compact summary JSON (`StatePath`, plus optional `PortfolioSummaryPath` read by `pq brief`) and a
    Markdown digest (`ReportPath`) only when alerts exist or state changed (never rewrites unchanged files).

    Exit codes:
      0 - all enabled steps completed without errors (or -Help printed).
      1 - one or more enabled steps reported an error.
      2 - invalid arguments.

.PARAMETER StoreStatePath
    Path to the persisted store-watch JSON snapshot.

.PARAMETER StoreChannelsJsonPath
    Optional explicit `channels.json` paths passed to `store-watch.ps1` (instead of `-UsePqRegistry`).

.PARAMETER ForumStatePath
    Path to the persisted forum-thread-watcher JSON snapshot.

.PARAMETER ForumReportPath
    Optional promotion report Markdown path passed to `forum-thread-watcher.ps1`.

.PARAMETER ForumLedgerPath
    Optional thread ledger Markdown paths passed to `forum-thread-watcher.ps1`.

.PARAMETER UsePqReleasesForForum
    Pass `-UsePqReleases` to `forum-thread-watcher.ps1`.

.PARAMETER StoreChromeSnapshotPath
    Optional Chrome snapshot JSON path passed to `store-watch.ps1`.

.PARAMETER ForumChromeSnapshotPath
    Optional Chrome snapshot JSON path passed to `forum-thread-watcher.ps1`.

.PARAMETER StatePath
    Path to the unified daily-watch summary JSON (default: daily-watch-state.json in current directory).

.PARAMETER ReportPath
    Optional Markdown digest path written when alerts or changes occur.

.PARAMETER PortfolioSummaryPath
    Optional path to mirror the compact daily-watch summary JSON for `pq brief`
    (defaults to `<portfolioRoot>/daily-watch-state.json` when not `-DryRun`).

.PARAMETER SkipStoreWatch
    Skip the store reviews/ratings/crashes step.

.PARAMETER SkipForumWatch
    Skip the forum thread watcher step.

.PARAMETER SkipReleaseProbe
    Skip `pq releases -Probe`.

.PARAMETER SkipExternalBlocks
    Skip `spec_catalog/check-external-blocks.ps1 -AllRepos`.

.PARAMETER SkipGmail
    Skip Gmail fallback in the forum watcher.

.PARAMETER TimeoutSec
    Per-request HTTP timeout in seconds (default: 15).

.PARAMETER Offline
    Pass `-Offline` to store and forum watchers and skip live network probes.

.PARAMETER DryRun
    Compute results without writing state, summary, or report files.

.PARAMETER Quiet
    Suppress console output when nothing changed and there are no alerts.

.PARAMETER Json
    Emit a single JSON summary object.

.PARAMETER Help
    Print help text and exit 0.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string] $StoreStatePath = (Join-Path (Get-Location).Path 'store-watch-state.json'),
    [string[]] $StoreChannelsJsonPath = @(),
    [string] $ForumStatePath = (Join-Path (Get-Location).Path 'forum-threads-state.json'),
    [string] $ForumReportPath = '',
    [string[]] $ForumLedgerPath = @(),
    [switch] $UsePqReleasesForForum,
    [string] $StoreChromeSnapshotPath = '',
    [string] $ForumChromeSnapshotPath = '',
    [string] $StatePath = (Join-Path (Get-Location).Path 'daily-watch-state.json'),
    [string] $ReportPath = '',
    [string] $PortfolioSummaryPath = '',
    [switch] $SkipStoreWatch,
    [switch] $SkipForumWatch,
    [switch] $SkipReleaseProbe,
    [switch] $SkipExternalBlocks,
    [switch] $SkipGmail,
    [int] $TimeoutSec = 15,
    [switch] $Offline,
    [switch] $DryRun,
    [switch] $Quiet,
    [switch] $Json,
    [switch] $Help
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($Help) {
    Get-Help $PSCommandPath -Detailed
    exit 0
}

if ($TimeoutSec -lt 1) {
    Write-Error 'TimeoutSec must be at least 1.' -ErrorAction Continue
    exit 2
}

$toolsDir = Split-Path -Parent $PSCommandPath
$storeWatcher = Join-Path $toolsDir 'store-watch.ps1'
$forumWatcher = Join-Path $toolsDir 'forum-thread-watcher.ps1'
$pqScript = Join-Path $toolsDir 'harness/portfolio/pq.ps1'
$extBlocksScript = Join-Path $toolsDir 'harness/spec_catalog/check-external-blocks.ps1'
$pqPathsLib = Join-Path $toolsDir 'harness/portfolio/lib/paths.ps1'

function Get-DwProp {
    param([AllowNull()] $Obj, [Parameter(Mandatory)][string] $Name, $Default = $null)
    if ($null -eq $Obj) { return $Default }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $Default
    }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -ne $p) { return $p.Value }
    return $Default
}

function Invoke-DwSubprocessJson {
    param(
        [Parameter(Mandatory)][string] $ScriptPath,
        [Parameter(Mandatory)][string[]] $Arguments
    )
    $raw = @(& pwsh -NoProfile -File $ScriptPath @Arguments 2>&1)
    $code = $LASTEXITCODE
    $stdoutLines = @($raw | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })
    $stderrLines = @($raw | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })
    $joined = ($stdoutLines -join "`n").Trim()
    $parsed = $null
    $start = $joined.IndexOf('{')
    $end = $joined.LastIndexOf('}')
    if ($start -ge 0 -and $end -gt $start) {
        try {
            $parsed = ($joined.Substring($start, $end - $start + 1) | ConvertFrom-Json -Depth 20)
        } catch {
            $parsed = $null
        }
    }
    return [pscustomobject]@{
        exitCode = $code
        data     = $parsed
        stdout   = $stdoutLines
        stderr   = $stderrLines
    }
}

$checkedAt = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK', [Globalization.CultureInfo]::InvariantCulture)
$checkedDate = (Get-Date).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
$steps = [ordered]@{}
$alerts = [System.Collections.Generic.List[object]]::new()
$errorCount = 0
$anyChanged = $false

# 1. Store watch
if (-not $SkipStoreWatch) {
    $storeArgs = @('-StatePath', $StoreStatePath, '-TimeoutSec', "$TimeoutSec", '-Json')
    if ($StoreChannelsJsonPath.Count -gt 0) {
        $storeArgs += @('-ChannelsJsonPath')
        $storeArgs += $StoreChannelsJsonPath
    } else {
        $storeArgs += '-UsePqRegistry'
    }
    if ($StoreChromeSnapshotPath) { $storeArgs += @('-ChromeSnapshotPath', $StoreChromeSnapshotPath) }
    if ($Offline) { $storeArgs += '-Offline' }
    if ($DryRun) { $storeArgs += '-DryRun' }

    $res = Invoke-DwSubprocessJson -ScriptPath $storeWatcher -Arguments $storeArgs
    $ok = ($res.exitCode -eq 0)
    if (-not $ok) { $errorCount++ }
    $d = $res.data
    $stChanged = [bool](Get-DwProp $d 'changed' $false)
    if ($stChanged) { $anyChanged = $true }
    $stAlerts = @(Get-DwProp $d 'alerts' @() | Where-Object { $null -ne $_ })
    foreach ($a in $stAlerts) {
        $alerts.Add([pscustomobject]@{
            source   = 'store'
            severity = [string](Get-DwProp $a 'severity' 'info')
            kind     = [string](Get-DwProp $a 'kind' 'store-alert')
            message  = [string](Get-DwProp $a 'message' '')
        })
    }
    $steps['store'] = [ordered]@{
        ok               = $ok
        exitCode         = $res.exitCode
        changed          = $stChanged
        channelCount     = [int](Get-DwProp $d 'channelCount' 0)
        unrepliedReviews = [int](Get-DwProp $d 'unrepliedTotal' 0)
        errorIssues      = [int](Get-DwProp $d 'errorIssuesTotal' 0)
        alertCount       = $stAlerts.Count
        errorCount       = [int](Get-DwProp $d 'errorCount' 0)
    }
}

# 2. Forum thread watch
$hasForumInputs = ($UsePqReleasesForForum -or $ForumReportPath -or $ForumLedgerPath.Count -gt 0)
if (-not $SkipForumWatch -and $hasForumInputs) {
    $forumArgs = @('-StatePath', $ForumStatePath, '-TimeoutSec', "$TimeoutSec", '-Json')
    if ($UsePqReleasesForForum) { $forumArgs += '-UsePqReleases' }
    if ($ForumReportPath) { $forumArgs += @('-ReportPath', $ForumReportPath) }
    if ($ForumLedgerPath.Count -gt 0) {
        $forumArgs += @('-LedgerPath')
        $forumArgs += $ForumLedgerPath
    }
    if (-not $SkipGmail -and -not $Offline) { $forumArgs += '-CheckGmail' }
    if ($ForumChromeSnapshotPath) { $forumArgs += @('-ChromeSnapshotPath', $ForumChromeSnapshotPath) }
    if ($Offline) { $forumArgs += '-Offline' }
    if ($DryRun) { $forumArgs += '-DryRun' }

    $res = Invoke-DwSubprocessJson -ScriptPath $forumWatcher -Arguments $forumArgs
    $ok = ($res.exitCode -eq 0)
    if (-not $ok) { $errorCount++ }
    $d = $res.data
    $fmChanged = [bool](Get-DwProp $d 'changed' $false)
    if ($fmChanged) { $anyChanged = $true }
    $fmChanges = @(Get-DwProp $d 'changes' @() | Where-Object { $null -ne $_ })
    $fmRoutes = @(Get-DwProp $d 'replyRoutes' @() | Where-Object { $null -ne $_ })
    $fmAlertCount = $fmChanges.Count + $fmRoutes.Count
    foreach ($r in $fmRoutes) {
        $alerts.Add([pscustomobject]@{
            source   = 'forum'
            severity = 'action'
            kind     = [string](Get-DwProp $r 'action' 'forum-reply')
            message  = "$([string](Get-DwProp $r 'product' '')) ($([string](Get-DwProp $r 'venue' ''))): $([string](Get-DwProp $r 'reason' 'new forum comment'))"
        })
    }
    $steps['forum'] = [ordered]@{
        ok          = $ok
        exitCode    = $res.exitCode
        changed     = $fmChanged
        threadCount = [int](Get-DwProp $d 'threadCount' 0)
        alertCount  = $fmAlertCount
        errorCount  = [int](Get-DwProp $d 'errorCount' 0)
    }
}

# 3. Release channel probe (read-only on channels; skipped in -Offline)
if (-not $SkipReleaseProbe -and -not $Offline) {
    $probeArgs = @('releases', '-Probe')
    if ($DryRun) { $probeArgs += '-DryRun' }
    $raw = @(& pwsh -NoProfile -File $pqScript @probeArgs 2>&1)
    $code = $LASTEXITCODE
    $ok = ($code -eq 0)
    if (-not $ok) { $errorCount++ }
    $lines = @($raw | ForEach-Object { "$_" })
    $summaryLine = @($lines | Where-Object { $_ -like 'pq releases -Probe:*' } | Select-Object -Last 1)
    $changedChannels = @($lines | Where-Object { $_ -match '^\s+\S+\s+changed:' }).Count
    if ($changedChannels -gt 0) {
        $anyChanged = $true
        $alerts.Add([pscustomobject]@{
            source   = 'releases'
            severity = 'info'
            kind     = 'channel-changed'
            message  = "pq releases -Probe recorded $changedChannels channel change(s)"
        })
    }
    $steps['releases'] = [ordered]@{
        ok              = $ok
        exitCode        = $code
        changedChannels = $changedChannels
        summary         = if ($summaryLine.Count -gt 0) { $summaryLine[0] } else { '' }
    }
}

# 4. External blocks check (skipped in -Offline)
if (-not $SkipExternalBlocks -and -not $Offline) {
    $ebArgs = @('-AllRepos')
    if ($DryRun) { $ebArgs += '-DryRun' }
    $raw = @(& pwsh -NoProfile -File $extBlocksScript @ebArgs 2>&1)
    $code = $LASTEXITCODE
    $ok = ($code -eq 0)
    if (-not $ok) { $errorCount++ }
    $lines = @($raw | ForEach-Object { "$_" })
    $movedCount = @($lines | Where-Object { $_ -match '\bPartial\b|\baction-required\b' }).Count
    if ($movedCount -gt 0) {
        $anyChanged = $true
        $alerts.Add([pscustomobject]@{
            source   = 'external-blocks'
            severity = 'action'
            kind     = 'external-action-required'
            message  = "check-external-blocks surfaced $movedCount actionable item(s)"
        })
    }
    $steps['externalBlocks'] = [ordered]@{
        ok             = $ok
        exitCode       = $code
        actionableHits = $movedCount
    }
}

$storeStep = if ($steps.Contains('store')) { $steps['store'] } else { $null }
$forumStep = if ($steps.Contains('forum')) { $steps['forum'] } else { $null }

$summary = [ordered]@{
    checkedAt        = $checkedAt
    checkedDate      = $checkedDate
    changed          = $anyChanged
    errorCount       = $errorCount
    alertCount       = $alerts.Count
    unrepliedReviews = if ($storeStep) { [int]$storeStep.unrepliedReviews } else { 0 }
    errorIssues      = if ($storeStep) { [int]$storeStep.errorIssues } else { 0 }
    forumAlerts      = if ($forumStep) { [int]$forumStep.alertCount } else { 0 }
    alerts           = @($alerts.ToArray())
    steps            = $steps
}

# Compare normalized summary (without checkedAt or transient step.changed flags) to avoid unnecessary rewrites
$normCurrent = ([ordered]@{
    errorCount       = $summary.errorCount
    alertCount       = $summary.alertCount
    unrepliedReviews = $summary.unrepliedReviews
    errorIssues      = $summary.errorIssues
    forumAlerts      = $summary.forumAlerts
    alerts           = $summary.alerts
} | ConvertTo-Json -Depth 10 -Compress)

$prevNorm = ''
if (Test-Path -LiteralPath $StatePath -PathType Leaf) {
    try {
        $prevObj = [IO.File]::ReadAllText($StatePath, [Text.UTF8Encoding]::new($false)) | ConvertFrom-Json -Depth 10
        $prevNorm = ([ordered]@{
            errorCount       = [int](Get-DwProp $prevObj 'errorCount' 0)
            alertCount       = [int](Get-DwProp $prevObj 'alertCount' 0)
            unrepliedReviews = [int](Get-DwProp $prevObj 'unrepliedReviews' 0)
            errorIssues      = [int](Get-DwProp $prevObj 'errorIssues' 0)
            forumAlerts      = [int](Get-DwProp $prevObj 'forumAlerts' 0)
            alerts           = @(Get-DwProp $prevObj 'alerts' @())
        } | ConvertTo-Json -Depth 10 -Compress)
    } catch {
        $prevNorm = ''
    }
}

$summaryChanged = ($anyChanged -or ($normCurrent -cne $prevNorm) -or -not (Test-Path -LiteralPath $StatePath -PathType Leaf))
$summary.changed = $summaryChanged
$stateSaved = $false
$reportSaved = $false

if (-not $DryRun -and $summaryChanged) {
    $stDir = Split-Path -Parent $StatePath
    if ($stDir -and -not [IO.Directory]::Exists($stDir)) { $null = New-Item -ItemType Directory -Path $stDir -Force }
    $jsonText = ($summary | ConvertTo-Json -Depth 10) + "`n"
    [IO.File]::WriteAllText($StatePath, $jsonText, [Text.UTF8Encoding]::new($false))
    $stateSaved = $true

    # Mirror compact summary to portfolio root for `pq brief`
    $targetPortfolioSummary = $PortfolioSummaryPath
    if (-not $targetPortfolioSummary -and [IO.File]::Exists($pqPathsLib)) {
        try {
            . $pqPathsLib
            $pqRoot = Get-PqRoot
            if ($pqRoot -and [IO.Directory]::Exists($pqRoot)) {
                $targetPortfolioSummary = Join-Path $pqRoot 'daily-watch-state.json'
            }
        } catch { }
    }
    if ($targetPortfolioSummary) {
        $pDir = Split-Path -Parent $targetPortfolioSummary
        if ($pDir -and -not [IO.Directory]::Exists($pDir)) { $null = New-Item -ItemType Directory -Path $pDir -Force }
        [IO.File]::WriteAllText($targetPortfolioSummary, $jsonText, [Text.UTF8Encoding]::new($false))
    }

    if ($ReportPath) {
        $rDir = Split-Path -Parent $ReportPath
        if ($rDir -and -not [IO.Directory]::Exists($rDir)) { $null = New-Item -ItemType Directory -Path $rDir -Force }
        $md = [System.Collections.Generic.List[string]]::new()
        $md.Add('# Daily Store and Forum Watch Digest')
        $md.Add('')
        $md.Add("**Checked:** $checkedAt | **Alerts:** $($summary.alertCount) | **Errors:** $errorCount")
        $md.Add('')
        $md.Add('## Summary')
        $md.Add('')
        if ($storeStep) {
            $md.Add("- **Store watch:** $($storeStep.channelCount) channel(s), $($storeStep.unrepliedReviews) unreplied review(s), $($storeStep.errorIssues) crash/ANR issue(s), errors=$($storeStep.errorCount)")
        }
        if ($forumStep) {
            $md.Add("- **Forum watch:** $($forumStep.threadCount) thread(s), $($forumStep.alertCount) alert(s), errors=$($forumStep.errorCount)")
        }
        if ($steps.Contains('releases')) {
            $md.Add("- **Release probe:** changed=$($steps['releases'].changedChannels) ($($steps['releases'].summary))")
        }
        if ($steps.Contains('externalBlocks')) {
            $md.Add("- **External blocks:** actionable=$($steps['externalBlocks'].actionableHits)")
        }
        $md.Add('')
        $md.Add('## Alerts')
        $md.Add('')
        if ($alerts.Count -eq 0) {
            $md.Add('None.')
        } else {
            foreach ($al in $alerts) {
                $md.Add("- [$($al.severity)/$($al.source)/$($al.kind)] $($al.message)")
            }
        }
        [IO.File]::WriteAllText($ReportPath, ($md -join "`n") + "`n", [Text.UTF8Encoding]::new($false))
        $reportSaved = $true
    }
}

$output = [pscustomobject]@{
    checkedAt        = $checkedAt
    checkedDate      = $checkedDate
    changed          = $summaryChanged
    stateSaved       = $stateSaved
    reportSaved      = $reportSaved
    errorCount       = $errorCount
    alertCount       = $summary.alertCount
    unrepliedReviews = $summary.unrepliedReviews
    errorIssues      = $summary.errorIssues
    forumAlerts      = $summary.forumAlerts
    alerts           = $summary.alerts
    steps            = $summary.steps
}

if ($Json) {
    $output | ConvertTo-Json -Depth 10
} elseif (-not $Quiet -or $summaryChanged -or $summary.alertCount -gt 0 -or $errorCount -gt 0) {
    Write-Output ("Daily watch ({0}): alerts={1}, unrepliedReviews={2}, errorIssues={3}, forumAlerts={4}, errors={5}" -f `
        $checkedDate, $summary.alertCount, $summary.unrepliedReviews, $summary.errorIssues, $summary.forumAlerts, $errorCount)
    foreach ($al in $alerts) {
        Write-Output ("  [{0}/{1}] {2}" -f $al.severity, $al.source, $al.message)
    }
    if (-not $summaryChanged) {
        Write-Output 'NO_CHANGE: daily watch state unchanged.'
    }
}

if ($errorCount -gt 0) { exit 1 }
exit 0
