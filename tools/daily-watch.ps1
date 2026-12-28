#requires -Version 7.0
<#
.SYNOPSIS
    Run the daily read-only portfolio watch: what can be published, what is stuck, who waits for an answer, what crashes.

.DESCRIPTION
    Orchestrates the scheduled portfolio watch in one command:
      0. Console pass (`tools/daily-console-pass.ps1`, only with -ConsoleTargetsPath): an unattended model without any
         click or type tool reads Play Console, Partner Center and the browser-only forum topics in the owner's signed-in
         Chrome. Its answer feeds the two watchers below. With mail.reddit = true in the targets file it also makes one
         fixed Gmail search for Reddit's letters about answers.
      1. Store watch (`tools/store-watch.ps1`): Google Play reviews & crash/ANR error issues, Microsoft Store
         Display Catalog ratings, VS Code Marketplace and Chrome Web Store ratings, and Edge console status.
      2. Forum thread watch (`tools/forum-thread-watcher.ps1`): active forum threads + Gmail notification fallback
         (runs when forum inputs or -UsePqReleasesForForum are provided).
      3. Release channel probe (`pq releases -Probe`): read-only channel probe updating local release ledgers on change.
      4. External blocks check (`spec_catalog/check-external-blocks.ps1 -AllRepos`): checks BlockExternal store/PR waits.
      5. Damaged-file DO re-check (`spec_catalog/check-damaged-file-blocks.ps1 -AllRepos -NoCompile`): unblocks
         BlockQuestions tickets whose named files are already whole on disk (local disk-only, also in -Offline).

    Every run writes the report (-ReportPath) and the run record `daily-watch-run.json` that `pq brief` reads: when the
    routine ran, its counts, and which part was not read. The older summary JSON (-StatePath and its portfolio mirror)
    is rewritten only when alerts exist or the state changed. Nothing is published, answered or confirmed.

    Exit codes:
      0 - all enabled steps completed without errors (or -Help printed). A console that was not read is no error of the
          run: the report and the record name it.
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
    Optional Chrome snapshot JSON path passed to `store-watch.ps1` (default: the console pass's own snapshot).

.PARAMETER ForumChromeSnapshotPath
    Optional Chrome snapshot JSON path passed to `forum-thread-watcher.ps1` (default: the console pass's own snapshot).

.PARAMETER ConsoleTargetsPath
    JSON file with the consoles and forum accounts to read (see `tools/daily-console-pass.ps1`). Empty: no console pass.

.PARAMETER ConsoleStatePath
    State of the console pass (default: console-watch-state.json beside -StatePath).

.PARAMETER ConsoleModel
    Model alias or id of the console pass (default: sonnet).

.PARAMETER SkipConsolePass
    Start no model; use what the last console pass read, with its date.

.PARAMETER OncePerDay
    For a task that repeats within the day: exit at once when today's run is complete or had three attempts, and read only
    the consoles that are still missing otherwise.

.PARAMETER StatePath
    Path to the unified daily-watch summary JSON (default: daily-watch-state.json in current directory).

.PARAMETER ReportPath
    Optional Markdown report path, rewritten by every run.

.PARAMETER PortfolioSummaryPath
    Optional path to mirror the compact daily-watch summary JSON for `pq brief`
    (defaults to `<portfolioRoot>/daily-watch-state.json` when not `-DryRun`).

.PARAMETER RunRecordPath
    Optional path of the run record (default: daily-watch-run.json beside -PortfolioSummaryPath, else in the portfolio root).

.PARAMETER OutreachRegistryPath
    Optional path to the unified outreach registry JSON (OUTREACH-REGISTRY 0.1). Defaults to `<portfolioRoot>/outreach-registry.json` when available.

.PARAMETER OutreachSourcesPath
    Optional path to the portfolio outreach source declarations JSON.

.PARAMETER SkipStoreWatch
    Skip the store reviews/ratings/crashes step.

.PARAMETER SkipForumWatch
    Skip the forum thread watcher step.

.PARAMETER SkipReleaseProbe
    Skip `pq releases -Probe`.

.PARAMETER SkipExternalBlocks
    Skip `spec_catalog/check-external-blocks.ps1 -AllRepos`.

.PARAMETER SkipDamagedFileBlocks
    Skip `spec_catalog/check-damaged-file-blocks.ps1 -AllRepos -NoCompile`.

.PARAMETER SkipGmail
    Skip Gmail fallback in the forum watcher.

.PARAMETER TimeoutSec
    Per-request HTTP timeout in seconds (default: 15).

.PARAMETER Offline
    Pass `-Offline` to store and forum watchers and skip live network probes and the console pass.

.PARAMETER DryRun
    Compute results without writing state, summary, record or report files; starts no model.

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
    [string] $ConsoleTargetsPath = '',
    [string] $ConsoleStatePath = '',
    [string] $ConsoleModel = 'sonnet',
    [switch] $SkipConsolePass,
    [switch] $OncePerDay,
    [string] $StatePath = (Join-Path (Get-Location).Path 'daily-watch-state.json'),
    [string] $ReportPath = '',
    [string] $PortfolioSummaryPath = '',
    [string] $RunRecordPath = '',
    [string] $OutreachRegistryPath = '',
    [string] $OutreachSourcesPath = '',
    [switch] $SkipStoreWatch,
    [switch] $SkipForumWatch,
    [switch] $SkipReleaseProbe,
    [switch] $SkipExternalBlocks,
    [switch] $SkipDamagedFileBlocks,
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
$consolePass = Join-Path $toolsDir 'daily-console-pass.ps1'
$pqScript = Join-Path $toolsDir 'harness/portfolio/pq.ps1'
$extBlocksScript = Join-Path $toolsDir 'harness/spec_catalog/check-external-blocks.ps1'
$damagedBlocksScript = Join-Path $toolsDir 'harness/spec_catalog/check-damaged-file-blocks.ps1'
$pqPathsLib = Join-Path $toolsDir 'harness/portfolio/lib/paths.ps1'
. (Join-Path $toolsDir 'daily-console-lib.ps1')
. (Join-Path $toolsDir 'daily-watch-report.ps1')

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
            $parsed = ($joined.Substring($start, $end - $start + 1) | ConvertFrom-Json -Depth 30 -DateKind String)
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

function Get-DwStepError {
    # One sentence for the report when a step failed as a whole; '' when its own items name what went wrong.
    param([Parameter(Mandatory)][string] $Name, [Parameter(Mandatory)] $Result)
    if ($null -ne $Result.data) { return '' }
    $why = @(@($Result.stderr) + @($Result.stdout) | Where-Object { $_ } | Select-Object -First 1) -join ''
    return "${Name}: the step failed (exit $($Result.exitCode))$(if ($why) { ": $(($why -replace '\s+', ' ').Trim())" })"
}

$started = Get-Date
$checkedAt = $started.ToString('yyyy-MM-ddTHH:mm:ssK', [Globalization.CultureInfo]::InvariantCulture)
$checkedDate = $started.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
$steps = [ordered]@{}
$partStatus = @{}
$alerts = [System.Collections.Generic.List[object]]::new()
$stepErrors = [System.Collections.Generic.List[string]]::new()
$errorCount = 0
$anyChanged = $false

# Where `pq brief` looks: the portfolio root, unless the caller names the files.
$pqRoot = ''
if (Test-SzaFileDoPath -Path $pqPathsLib -PathType Leaf -DotNet) {
    try {
        . $pqPathsLib
        $pqRoot = [string](Get-PqRoot)
        if (-not (Test-SzaFileDoPath -Path $pqRoot -PathType Container -DotNet)) { $pqRoot = '' }
    } catch { $pqRoot = '' }
}
if (-not $RunRecordPath) {
    $recordDir = if ($PortfolioSummaryPath) { Split-Path -Parent $PortfolioSummaryPath } else { $pqRoot }
    if ($recordDir) { $RunRecordPath = Join-Path $recordDir 'daily-watch-run.json' }
}
$previousRun = Read-DcJson $RunRecordPath
$sameDay = ([string](Get-DcProp $previousRun 'date' '') -ceq $checkedDate)

# A later start of the same day: nothing to do when the day is read, and only the missing consoles otherwise.
$catchUp = $false
if ($OncePerDay -and $sameDay) {
    if (Test-DwRunComplete -Record $previousRun -Now $started) {
        if (-not $Quiet) { Write-Output "Daily watch ($checkedDate): already complete." }
        exit 0
    }
    if (-not (Test-DcChromeRunning)) {
        if (-not $Quiet) { Write-Output "Daily watch ($checkedDate): Chrome is still closed, nothing more can be read." }
        exit 0
    }
    $catchUp = $true
}

# 0. Console pass
$targets = Read-DcJson $ConsoleTargetsPath
$console = $null
$costUsd = 0.0
$consoleReads = 0
if ($ConsoleTargetsPath -and $null -eq $targets) {
    $errorCount++; $partStatus['console'] = 'failed'
    $stepErrors.Add("Consoles: the targets file is missing or does not parse ($ConsoleTargetsPath)")
}
if ($null -ne $targets) {
    if (-not $ConsoleStatePath) { $ConsoleStatePath = Join-Path (Split-Path -Parent $StatePath) 'console-watch-state.json' }
    $consoleDir = Split-Path -Parent $ConsoleStatePath
    $storeSnapshot = Join-Path $consoleDir 'console-store-snapshot.json'
    $forumSnapshot = Join-Path $consoleDir 'console-forum-snapshot.json'
    if (-not $SkipConsolePass -and -not $Offline -and -not $DryRun) {
        $passArgs = @('-TargetsPath', $ConsoleTargetsPath, '-StatePath', $ConsoleStatePath, '-StoreStatePath', $StoreStatePath, '-ForumStatePath', $ForumStatePath,
            '-StoreSnapshotPath', $storeSnapshot, '-ForumSnapshotPath', $forumSnapshot, '-Model', $ConsoleModel, '-Json')
        if ($catchUp) { $passArgs += '-OnlyMissing' }
        $res = Invoke-DwSubprocessJson -ScriptPath $consolePass -Arguments $passArgs
        $ok = ($null -ne $res.data)
        if (-not $ok) { $errorCount++; $partStatus['console'] = 'failed'; $stepErrors.Add((Get-DwStepError 'Consoles' $res)) }
        $steps['console'] = [ordered]@{ ok = $ok; exitCode = $res.exitCode; groups = (Get-DcProp $res.data 'groups') }
    }
    $console = Read-DcJson $ConsoleStatePath
    foreach ($g in $script:DcGroupNames) {
        $x = Get-DcProp (Get-DcProp $console 'groups') $g
        if ($null -eq $x -or $null -eq (ConvertTo-DwDate ([string]$x.at)) -or (ConvertTo-DwDate ([string]$x.at)) -lt $started.AddSeconds(-1)) { continue }
        $costUsd += [double]$x.costUsd
        if ([string]$x.status -cne 'not-run' -and $g -cne 'mail') { $consoleReads++ }
    }
    if (-not $StoreChromeSnapshotPath -and (Test-SzaFileDoPath -Path $storeSnapshot -PathType Leaf)) { $StoreChromeSnapshotPath = $storeSnapshot }
    if (-not $ForumChromeSnapshotPath -and (Test-SzaFileDoPath -Path $forumSnapshot -PathType Leaf)) { $ForumChromeSnapshotPath = $forumSnapshot }
}

# 1. Store watch
$storeItems = @()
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
    $partStatus['store'] = if ($ok) { 'ok' } elseif ($null -ne $res.data) { 'partial' } else { 'failed' }
    if (-not $ok) { $errorCount++; $stepErrors.Add((Get-DwStepError 'Store watch' $res)) }
    $d = $res.data
    $storeItems = @(Get-DcProp $d 'items' @() | Where-Object { $null -ne $_ })
    $stChanged = [bool](Get-DcProp $d 'changed' $false)
    if ($stChanged) { $anyChanged = $true }
    $stAlerts = @(Get-DcProp $d 'alerts' @() | Where-Object { $null -ne $_ })
    foreach ($a in $stAlerts) {
        $alerts.Add([pscustomobject]@{
            source   = 'store'
            severity = [string](Get-DcProp $a 'severity' 'info')
            kind     = [string](Get-DcProp $a 'kind' 'store-alert')
            message  = [string](Get-DcProp $a 'message' '')
        })
    }
    $steps['store'] = [ordered]@{
        ok               = $ok
        exitCode         = $res.exitCode
        changed          = $stChanged
        channelCount     = [int](Get-DcProp $d 'channelCount' 0)
        unrepliedReviews = [int](Get-DcProp $d 'unrepliedTotal' 0)
        errorIssues      = [int](Get-DcProp $d 'errorIssuesTotal' 0)
        alertCount       = $stAlerts.Count
        errorCount       = [int](Get-DcProp $d 'errorCount' 0)
    }
}

# 2. Forum thread watch
$forumItems = @()
$fmChanges = @()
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
    $partStatus['forum'] = if ($ok) { 'ok' } elseif ($null -ne $res.data) { 'partial' } else { 'failed' }
    if (-not $ok) { $errorCount++; $stepErrors.Add((Get-DwStepError 'Forum watch' $res)) }
    $d = $res.data
    $forumItems = @(Get-DcProp $d 'items' @() | Where-Object { $null -ne $_ })
    $fmChanged = [bool](Get-DcProp $d 'changed' $false)
    if ($fmChanged) { $anyChanged = $true }
    $fmChanges = @(Get-DcProp $d 'changes' @() | Where-Object { $null -ne $_ })
    $fmRouted = @($fmChanges | Where-Object { $null -ne (Get-DcProp $_ 'routing') })
    foreach ($c in $fmRouted) {
        $alerts.Add([pscustomobject]@{
            source   = 'forum'
            severity = 'action'
            kind     = [string](Get-DcProp $c.routing 'action' 'forum-reply')
            message  = "$([string](Get-DcProp $c 'product' '')) ($([string](Get-DcProp $c 'id' ''))): $([string](Get-DcProp $c.routing 'reason' 'new forum comment'))"
        })
    }
    $steps['forum'] = [ordered]@{
        ok          = $ok
        exitCode    = $res.exitCode
        changed     = $fmChanged
        threadCount = [int](Get-DcProp $d 'threadCount' 0)
        alertCount  = $fmRouted.Count
        errorCount  = [int](Get-DcProp $d 'errorCount' 0)
    }
}

# 3. Release channel probe (read-only on channels; skipped in -Offline). A catch-up run keeps the morning's reading: the
# Play API lists releases only a few times a day per app.
$changeLines = [System.Collections.Generic.List[string]]::new()
if ($sameDay) { foreach ($l in @(Get-DcProp $previousRun 'changes' @() | Where-Object { $_ })) { $changeLines.Add([string]$l) } }
$probe = if ($sameDay) { Get-DcProp $previousRun 'probe' } else { $null }
if ($catchUp) {
    foreach ($k in @('releases', 'externalBlocks', 'damagedBlocks')) {
        $was = Get-DcProp (Get-DcProp $previousRun 'parts') $k
        if ($null -ne $was) { $partStatus[$k] = [string]$was.status }
    }
}
if (-not $SkipReleaseProbe -and -not $Offline -and -not $catchUp) {
    $probeArgs = @('releases', '-Probe')
    if ($DryRun) { $probeArgs += '-DryRun' }
    $raw = @(& pwsh -NoProfile -File $pqScript @probeArgs 2>&1)
    $code = $LASTEXITCODE
    $ok = ($code -eq 0)
    $partStatus['releases'] = if ($ok) { 'ok' } else { 'failed' }
    $lines = @($raw | ForEach-Object { "$_" })
    if (-not $ok) { $errorCount++; $stepErrors.Add("Release probe: exit $code$(if ($lines.Count -gt 0) { ": $($lines[-1])" })") }
    $probe = ConvertFrom-DwProbeLines -Lines ([string[]]$lines)
    foreach ($x in @($probe.changes)) { $changeLines.Add("$($x.repo) on $($x.key): $($x.text)") }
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

# What is still on its way to a store, from the ledgers as they stand after the probe (no network).
$flights = @()
if (-not $Offline) {
    $res = Invoke-DwSubprocessJson -ScriptPath $pqScript -Arguments @('releases', '-Json')
    if ($null -eq $res.data) { $errorCount++; $stepErrors.Add((Get-DwStepError 'Release ledgers' $res)) }
    else { $flights = @(Get-DwFlights -ReleaseRepos @(Get-DcProp $res.data 'repos' @())) }
}

# 4. External blocks check (skipped in -Offline)
if (-not $SkipExternalBlocks -and -not $Offline -and -not $catchUp) {
    $ebArgs = @('-AllRepos')
    if ($DryRun) { $ebArgs += '-DryRun' }
    $raw = @(& pwsh -NoProfile -File $extBlocksScript @ebArgs 2>&1)
    $code = $LASTEXITCODE
    $ok = ($code -eq 0)
    $partStatus['externalBlocks'] = if ($ok) { 'ok' } else { 'failed' }
    if (-not $ok) { $errorCount++; $stepErrors.Add("External waits: exit $code") }
    $lines = @($raw | ForEach-Object { "$_" })
    $moved = @($lines | Where-Object { $_ -match '\bPartial\b|\baction-required\b' })
    $movedCount = $moved.Count
    foreach ($l in $moved) { $changeLines.Add("external wait: $(($l -replace '^\s*check-external-blocks:\s*', '').Trim())") }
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

# 5. Damaged-file DO re-check (local disk-only, so it also runs in -Offline; skipped in a catch-up run).
if (-not $SkipDamagedFileBlocks -and -not $catchUp) {
    $dbArgs = @('-AllRepos', '-NoCompile')
    if ($DryRun) { $dbArgs += '-DryRun' }
    $raw = @(& pwsh -NoProfile -File $damagedBlocksScript @dbArgs 2>&1)
    $code = $LASTEXITCODE
    $ok = ($code -eq 0)
    $partStatus['damagedBlocks'] = if ($ok) { 'ok' } else { 'failed' }
    if (-not $ok) { $errorCount++; $stepErrors.Add("Damaged-file waits: exit $code") }
    $lines = @($raw | ForEach-Object { "$_" })
    $unblocked = @($lines | Where-Object { $_ -match '^\S+\s+\S+\s+(?:moved|would-move|partial-cleared)\s+\(' })
    $unblockedCount = $unblocked.Count
    foreach ($l in $unblocked) { $changeLines.Add("damaged-file wait cleared: $(($l -replace '^\s*', '').Trim())") }
    if ($unblockedCount -gt 0) {
        $anyChanged = $true
        $alerts.Add([pscustomobject]@{
            source   = 'damaged-blocks'
            severity = 'action'
            kind     = 'damaged-file-unblocked'
            message  = "check-damaged-file-blocks unblocked $unblockedCount damaged-file wait(s)"
        })
    }
    $steps['damagedBlocks'] = [ordered]@{
        ok              = $ok
        exitCode        = $code
        unblockedTickets = $unblockedCount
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
if (Test-SzaFileDoPath -Path $StatePath -PathType Leaf) {
    try {
        $prevObj = Get-SzaFileDoText -Path $StatePath -PreserveEol | ConvertFrom-Json -Depth 10
        $prevNorm = ([ordered]@{
            errorCount       = [int](Get-DcProp $prevObj 'errorCount' 0)
            alertCount       = [int](Get-DcProp $prevObj 'alertCount' 0)
            unrepliedReviews = [int](Get-DcProp $prevObj 'unrepliedReviews' 0)
            errorIssues      = [int](Get-DcProp $prevObj 'errorIssues' 0)
            forumAlerts      = [int](Get-DcProp $prevObj 'forumAlerts' 0)
            alerts           = @(Get-DcProp $prevObj 'alerts' @())
        } | ConvertTo-Json -Depth 10 -Compress)
    } catch {
        $prevNorm = ''
    }
}

$summaryChanged = ($anyChanged -or ($normCurrent -cne $prevNorm) -or -not (Test-SzaFileDoPath -Path $StatePath -PathType Leaf))
$summary.changed = $summaryChanged
$stateSaved = $false
$reportSaved = $false

# The findings of this run, from everything above.
$specRoots = @{}
if ($null -ne $targets -and $pqRoot) {
    foreach ($r in @(Get-DcProp (Read-DcJson (Join-Path $pqRoot 'repos.json')) 'repos' @() | Where-Object { $null -ne $_ })) { $specRoots[[string]$r.key] = Join-Path ([string]$r.path) 'PLAN' }
}
foreach ($a in @($alerts | Where-Object { $_.kind -ceq 'rating-changed' })) { $changeLines.Add($a.message) }
$browserIds = [string[]]@($forumItems | Where-Object { [string](Get-DcProp $_ 'monitorMode' '') -ceq 'chrome-or-gmail' } | ForEach-Object { [string]$_.id })
$ownNames = @()
$accounts = Get-DcProp (Get-DcProp $targets 'forums') 'accounts'
if ($null -ne $accounts) { $ownNames = [string[]]@($accounts.PSObject.Properties | ForEach-Object { [string]$_.Value } | Where-Object { $_ }) }
$forumOpen = @(Update-DwForumOpen -Previous @(Get-DcProp $previousRun 'forumOpen' @()) -Items $forumItems -Changes $fmChanges -BrowserIds $browserIds -OwnNames $ownNames -Now $started)
$findings = @(Get-DwFindings -Console $console -Targets $targets -StoreItems $storeItems -ForumItems $forumItems -ForumOpen $forumOpen -Probe $probe -Flights $flights `
        -SpecRoots $specRoots -PreviousOpen @(Get-DcProp $previousRun 'open' @()) -FirstRun:($null -eq $previousRun) -Now $started)
$gaps = @(Get-DwGaps -Console $console -StoreItems $storeItems -ForumItems $forumItems -Probe $probe -StepErrors $stepErrors.ToArray())
$behind = @(Get-DwBehind -Console $console -Targets $targets -Probe $probe -Flights $flights -Now $started)
$changeLines = @($changeLines | Select-Object -Unique)

function ConvertTo-DwOutreachRecords {
    param(
        [array] $StoreItems = @(),
        [array] $ForumItems = @(),
        [array] $Gaps = @(),
        [string] $CheckedAt = ''
    )
    $obsAt = if ($CheckedAt -and $CheckedAt -match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}') { $CheckedAt } else { (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
    $records = New-Object 'System.Collections.Generic.List[object]'

    foreach ($item in @($StoreItems | Where-Object { $null -ne $_ })) {
        $ch = [string](Get-DcProp $item 'channel' 'store')
        if (-not $ch) { $ch = 'store' }
        $prod = [string](Get-DcProp $item 'package' '')
        if (-not $prod) { $prod = [string](Get-DcProp $item 'repo' 'portfolio') }
        if (-not $prod) { $prod = 'portfolio' }
        $itemStatus = [string](Get-DcProp $item 'status' 'ok')
        $recState = if ($itemStatus -match 'access|401|403|denied|login') { 'access-restricted' } elseif ($itemStatus -match 'error|fail|unavailable|timeout') { 'unavailable' } else { 'discovered' }

        $reviews = @(Get-DcProp $item 'unrepliedReviews' @())
        if ($reviews.Count -gt 0) {
            foreach ($rev in $reviews) {
                $rid = [string](Get-DcProp $rev 'reviewId' '')
                if (-not $rid) { $rid = [string](Get-DcProp $rev 'id' '') }
                if (-not $rid) { $rid = [string](Get-DcProp $rev 'author' 'unknown') }
                $records.Add([ordered]@{
                    schema     = '1'
                    kind       = 'review'
                    sourceId   = [ordered]@{ platform = $ch; kind = 'review'; externalId = "${prod}:${rid}" }
                    product    = $prod
                    state      = $recState
                    observedAt = $obsAt
                    updatedAt  = $obsAt
                    provenance = [ordered]@{ method = 'daily-watch'; actor = 'daily-watch.ps1' }
                    title      = [string](Get-DcProp $rev 'author' 'Store review')
                    text       = [string](Get-DcProp $rev 'text' '')
                })
            }
        } elseif ($recState -in @('unavailable', 'access-restricted')) {
            $records.Add([ordered]@{
                schema     = '1'
                kind       = 'review'
                sourceId   = [ordered]@{ platform = $ch; kind = 'review'; externalId = "${prod}:store-watch" }
                product    = $prod
                state      = $recState
                observedAt = $obsAt
                updatedAt  = $obsAt
                provenance = [ordered]@{ method = 'daily-watch'; actor = 'daily-watch.ps1' }
                note       = [string](Get-DcProp $item 'error' $itemStatus)
            })
        }
    }

    foreach ($fi in @($ForumItems | Where-Object { $null -ne $_ })) {
        $fid = [string](Get-DcProp $fi 'id' '')
        if (-not $fid) { continue }
        $fch = [string](Get-DcProp $fi 'platform' '')
        if (-not $fch) { $fch = [string](Get-DcProp $fi 'channel' 'forum') }
        $fprod = [string](Get-DcProp $fi 'product' '')
        if (-not $fprod) { $fprod = [string](Get-DcProp $fi 'repo' 'portfolio') }
        if (-not $fprod) { $fprod = 'portfolio' }
        $fstatus = [string](Get-DcProp $fi 'status' 'ok')
        $fstate = if ($fstatus -match 'access|401|403|denied|login') { 'access-restricted' } elseif ($fstatus -match 'error|fail|unavailable|timeout') { 'unavailable' } else { 'discovered' }
        $records.Add([ordered]@{
            schema     = '1'
            kind       = 'forum-thread'
            sourceId   = [ordered]@{ platform = $fch; kind = 'forum-thread'; externalId = $fid }
            product    = $fprod
            state      = $fstate
            observedAt = $obsAt
            updatedAt  = $obsAt
            provenance = [ordered]@{ method = 'daily-watch'; actor = 'daily-watch.ps1' }
            title      = [string](Get-DcProp $fi 'title' $fid)
            url        = [string](Get-DcProp $fi 'url' '')
        })
    }

    $gapIdx = 0
    foreach ($g in @($Gaps | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })) {
        $gapIdx++
        $gText = [string]$g
        $gState = if ($gText -match 'access|401|403|denied|login|sign-in') { 'access-restricted' } else { 'unavailable' }
        $slug = ($gText.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
        if ($slug.Length -gt 48) { $slug = $slug.Substring(0, 48).Trim('-') }
        if (-not $slug) { $slug = "gap-$gapIdx" }
        $records.Add([ordered]@{
            schema     = '1'
            kind       = 'forum-thread'
            sourceId   = [ordered]@{ platform = 'daily-watch'; kind = 'forum-thread'; externalId = "gap:${slug}" }
            product    = 'portfolio'
            state      = $gState
            observedAt = $obsAt
            updatedAt  = $obsAt
            provenance = [ordered]@{ method = 'daily-watch'; actor = 'daily-watch.ps1' }
            note       = $gText
        })
    }

    return @($records.ToArray())
}

function Sync-DwOutreachRegistry {
    param(
        [array] $Records = @(),
        [string] $RegistryPath = '',
        [string] $SourcesPath = '',
        [switch] $DryRun
    )
    if (-not $RegistryPath) {
        return [ordered]@{ enabled = $false; path = ''; total = 0; merged = 0; rejected = 0; error = '' }
    }
    $storageLib = Join-Path $PSScriptRoot 'harness/outreach/_storage.ps1'
    if (-not (Test-SzaFileDoPath -Path $storageLib -PathType Leaf -DotNet)) {
        return [ordered]@{ enabled = $true; path = $RegistryPath; total = $Records.Count; merged = 0; rejected = 0; error = "Missing outreach storage library: $storageLib" }
    }
    try {
        . $storageLib
        $sources = $null
        if ($SourcesPath) {
            if (-not (Test-SzaFileDoPath -Path $SourcesPath -PathType Leaf -DotNet)) {
                return [ordered]@{ enabled = $true; path = $RegistryPath; total = $Records.Count; merged = 0; rejected = 0; error = "Sources file not found: $SourcesPath" }
            }
            $sourcesRaw = Get-SzaFileDoText -Path $SourcesPath -PreserveEol | ConvertFrom-Json -Depth 16
            if ($sourcesRaw -is [System.Array]) { $sources = @($sourcesRaw) }
            elseif ($null -ne (Get-OutreachPropertyValue -Object $sourcesRaw -Name 'sources')) { $sources = @(Get-OutreachPropertyValue -Object $sourcesRaw -Name 'sources') }
            else { $sources = @($sourcesRaw) }
        }

        $store = Read-OutreachStore -Path $RegistryPath
        $merged = 0
        $rejected = 0
        foreach ($rec in $Records) {
            $res = Merge-OutreachRegistryRecord -Store $store -Record $rec -Sources $sources
            if ($res.ok) { $merged++ } else { $rejected++ }
        }
        if (-not $DryRun) {
            Write-OutreachStore -Store $store -Path $RegistryPath
        }
        $regSummary = Get-OutreachStoreSummary -Store $store
        return [ordered]@{
            enabled           = $true
            path              = $RegistryPath
            dryRun            = [bool]$DryRun
            total             = $regSummary.totalRecords
            merged            = $merged
            rejected          = $rejected
            unavailable       = $regSummary.unavailableCount
            accessRestricted  = $regSummary.accessRestrictedCount
            error             = ''
        }
    } catch {
        return [ordered]@{ enabled = $true; path = $RegistryPath; total = 0; merged = 0; rejected = 0; error = $_.Exception.Message }
    }
}

$effectiveRegistryPath = $OutreachRegistryPath
if (-not $effectiveRegistryPath -and $pqRoot) { $effectiveRegistryPath = Join-Path $pqRoot 'outreach-registry.json' }
$outreachRecords = @(ConvertTo-DwOutreachRecords -StoreItems $storeItems -ForumItems $forumItems -Gaps $gaps -CheckedAt $checkedAt)
$outreachRegistryResult = Sync-DwOutreachRegistry -Records $outreachRecords -RegistryPath $effectiveRegistryPath -SourcesPath $OutreachSourcesPath -DryRun:$DryRun
if ($outreachRegistryResult.error) {
    $errorCount++
    $stepErrors.Add("Outreach registry: $($outreachRegistryResult.error)")
}
$exitCode = if ($errorCount -gt 0) { 1 } else { 0 }
$finished = Get-Date

if (-not $DryRun) {
    if ($ReportPath) {
        $rDir = Split-Path -Parent $ReportPath
        if ($rDir -and -not (Test-SzaFileDoPath -Path $rDir -PathType Container -DotNet)) { New-SzaFileDoDirectory -Path $rDir -Permanent }
        $text = Format-DwReport -Findings $findings -Gaps $gaps -Changes $changeLines -Behind $behind -Notes @(Get-DwNotes -Console $console -Now $started) `
            -Limits @(Get-DwLimits -ForumItems $forumItems -ByMail:([bool](Get-DcProp (Get-DcProp $targets 'mail') 'reddit' $false))) `
            -Now $started -Seconds ([int]($finished - $started).TotalSeconds) -CostUsd $costUsd
        Set-SzaFileDoText -Path $ReportPath -Content $text -Replace
        $reportSaved = $true
    }
    if ($RunRecordPath) {
        $attempts = $(if ($sameDay) { [int](Get-DcProp $previousRun 'attempts' 0) } else { 0 }) + $(if ($consoleReads -gt 0) { 1 } else { 0 })
        Write-DcJson -Path $RunRecordPath -Value (New-DwRunRecord -Findings $findings -Console $console -Probe $probe -Steps $partStatus -ReportPath $ReportPath `
                -ForumOpen $forumOpen -Changes $changeLines -Started $started -Finished $finished -ExitCode $exitCode -Attempts $attempts)
    }
}

if (-not $DryRun -and $summaryChanged) {
    $stDir = Split-Path -Parent $StatePath
    if ($stDir -and -not (Test-SzaFileDoPath -Path $stDir -PathType Container -DotNet)) { New-SzaFileDoDirectory -Path $stDir -Permanent }
    $jsonText = ($summary | ConvertTo-Json -Depth 10) + "`n"
    Set-SzaFileDoText -Path $StatePath -Content $jsonText -Replace
    $stateSaved = $true

    # Mirror compact summary to portfolio root for `pq brief`
    $targetPortfolioSummary = $PortfolioSummaryPath
    if (-not $targetPortfolioSummary -and $pqRoot) { $targetPortfolioSummary = Join-Path $pqRoot 'daily-watch-state.json' }
    if ($targetPortfolioSummary) {
        $pDir = Split-Path -Parent $targetPortfolioSummary
        if ($pDir -and -not (Test-SzaFileDoPath -Path $pDir -PathType Container -DotNet)) { New-SzaFileDoDirectory -Path $pDir -Permanent }
        Set-SzaFileDoText -Path $targetPortfolioSummary -Content $jsonText -Replace
    }
}

$counts = Get-DwCounts -Findings $findings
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
    counts           = $counts
    findings         = $findings
    notRead          = $gaps
    ledgerBehind     = $behind
    outreachRegistry = $outreachRegistryResult
}

if ($Json) {
    $output | ConvertTo-Json -Depth 10
} elseif (-not $Quiet -or $summaryChanged -or $summary.alertCount -gt 0 -or $errorCount -gt 0) {
    Write-Output ("Daily watch ({0}): {1} to publish, {2} stuck, {3} to answer, {4} with crashes, {5} in review, {6} not read, errors={7}" -f `
        $checkedDate, $counts.publish, $counts.stuck, $counts.answer, $counts.crash, $counts.review, $gaps.Count, $errorCount)
    foreach ($f in @($findings | Where-Object { $_.section -cne 'review' })) {
        Write-Output ("  [{0}] {1} - {2}" -f $f.section, $f.title, $f.text)
    }
    foreach ($g in $gaps) { Write-Output "  [not read] $g" }
    if ($reportSaved) { Write-Output "Report: $ReportPath" }
    if (-not $summaryChanged) {
        Write-Output 'NO_CHANGE: daily watch state unchanged.'
    }
}

exit $exitCode
