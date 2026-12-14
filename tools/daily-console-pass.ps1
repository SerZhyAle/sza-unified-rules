#requires -Version 7.0
<#
.SYNOPSIS
    Read the store consoles and forum topics that need the owner's signed-in Chrome, with an unattended read-only model.

.DESCRIPTION
    Starts one `claude -p` run per group in the owner's Chrome (the Claude in Chrome extension) and takes back one JSON
    answer per group, checked against a schema:
      play       Play Console: the app list, the publishing overview and the policy status of each listed app, and the
                 reviews page of an app that still has an unanswered review.
      microsoft  Partner Center: status, reviews and health per product, and the Edge add-ons section.
      forums     the topics whose watcher mode needs a signed-in browser (4PDA, Ru-Board).
      mail       only with mail.reddit = true in the targets file: Reddit's letters about answers to the owner's posts, by
                 one fixed Gmail search of the claude.ai connector. It needs no Chrome.
    The groups are independent: one that fails leaves the others, and its last good answer is kept with its own date. A
    page that did not load is asked for once more in the same run.

    Read-only is a property of the launch, not of the prompt. The run has no built-in tool and no user settings, and of
    the browser tools it holds only those that open, read and close a tab. It cannot click, type, upload or run a script,
    and it cannot read a file of this computer. The mail run is another launch: tools/daily-mail-guard.ps1 stands before
    every call there and refuses any tool but the search and any query but the fixed one.

    The answer is written to -StatePath and, when asked, as the two snapshot files that tools/store-watch.ps1 and
    tools/forum-thread-watcher.ps1 merge (-ChromeSnapshotPath). A page that did not load is reported as not read, never as
    "nothing there".

    Exit codes:
      0 - every requested group was read (or -Help / -DryRun printed).
      1 - at least one group was not read; the state names the reason.
      2 - invalid arguments, or a targets file that is missing or does not parse.

.PARAMETER TargetsPath
    JSON file with the consoles to read: play (developerId, apps), microsoft (products, edge), forums (accounts), mail (reddit).

.PARAMETER StatePath
    JSON state written by the pass: per group its status, time, cost, reason and last good answer.

.PARAMETER StoreStatePath
    State of tools/store-watch.ps1; its unanswered Play reviews are re-checked in the console.

.PARAMETER ForumStatePath
    State of tools/forum-thread-watcher.ps1; its topics in a browser-only mode are the forum group's input.

.PARAMETER StoreSnapshotPath
    Optional output: the snapshot file for tools/store-watch.ps1.

.PARAMETER ForumSnapshotPath
    Optional output: the snapshot file for tools/forum-thread-watcher.ps1.

.PARAMETER Group
    Groups to read: play, microsoft, forums, mail (default: all).

.PARAMETER OnlyMissing
    Skip a group that was already read today, and of a group read in part ask only for the missing pages.

.PARAMETER Model
    Model alias or id passed to the CLI (default: sonnet).

.PARAMETER MaxBudgetUsd
    Spending cap of one group's run, by the CLI's own count (default: 3).

.PARAMETER TimeoutMin
    Wall-clock limit of one group's run in minutes (default: 15).

.PARAMETER DryRun
    Print the prompts and the launch arguments; start no model and write nothing.

.PARAMETER Json
    Emit a single JSON summary object.

.PARAMETER Help
    Print help text and exit 0.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string] $TargetsPath = '',
    [string] $StatePath = (Join-Path (Get-Location).Path 'console-watch-state.json'),
    [string] $StoreStatePath = '',
    [string] $ForumStatePath = '',
    [string] $StoreSnapshotPath = '',
    [string] $ForumSnapshotPath = '',
    [ValidateSet('play', 'microsoft', 'forums', 'mail')][string[]] $Group = @('play', 'microsoft', 'forums', 'mail'),
    [switch] $OnlyMissing,
    [string] $Model = 'sonnet',
    [double] $MaxBudgetUsd = 3,
    [int] $TimeoutMin = 15,
    [switch] $DryRun,
    [switch] $Json,
    [switch] $Help
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($Help) {
    Get-Help $PSCommandPath -Detailed
    exit 0
}

. (Join-Path $PSScriptRoot 'daily-console-lib.ps1')

if (-not $TargetsPath -or $TimeoutMin -lt 1 -or $MaxBudgetUsd -le 0) {
    Write-Error 'daily-console-pass: -TargetsPath is required; -TimeoutMin and -MaxBudgetUsd must be positive.' -ErrorAction Continue
    exit 2
}
$targets = Read-DcJson $TargetsPath
if ($null -eq $targets) {
    Write-Error "daily-console-pass: the targets file is missing or does not parse: $TargetsPath" -ErrorAction Continue
    exit 2
}
$now = Get-Date
$state = Read-DcJson $StatePath
$prevGroups = Get-DcProp $state 'groups' $null
$threads = @(Get-DcForumThreads (Read-DcJson $ForumStatePath))
$openReviews = @(Get-DcOpenReviews (Read-DcJson $StoreStatePath))
$today = $now.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
$chrome = $DryRun -or (Test-DcChromeRunning)

$groups = [ordered]@{}
foreach ($g in $script:DcGroupNames) {
    $prev = Get-DcProp $prevGroups $g $null
    $doneToday = ($null -ne $prev -and [string](Get-DcProp $prev 'status' '') -ceq 'ok' -and [string](Get-DcProp $prev 'date' '') -ceq $today)
    if ($Group -cnotcontains $g -or ($OnlyMissing -and $doneToday)) { if ($null -ne $prev) { $groups[$g] = $prev }; continue }
    $expected = @(Get-DcGroupIds -GroupName $g -Targets $targets -Threads $threads)
    if ($expected.Count -eq 0) { continue }
    $ids = $expected
    if ($OnlyMissing -and $null -ne $prev -and [string]$prev.status -ceq 'partial' -and [string]$prev.date -ceq $today) { $ids = @(Get-DcMissingIds -GroupName $g -Data $prev.data -ExpectedIds $expected) }
    if ($DryRun) {
        Write-Output "=== $g ==="; Write-Output (New-DcGroupPrompt -GroupName $g -Targets $targets -Threads $threads -OpenReviews $openReviews -Ids $ids -Now $now)
        $form = @{ Schema = (Get-DcSchema $g); Model = $Model; MaxBudgetUsd = $MaxBudgetUsd }
        Write-Output ('claude ' + (($(if ($g -ceq 'mail') { Get-DcMailLaunchArguments @form } else { Get-DcLaunchArguments @form }) | ForEach-Object { if ($_ -match '\s|^$|"') { "'$_'" } else { $_ } }) -join ' '))
        continue
    }
    $skip = if (-not $chrome -and $g -cne 'mail') { 'Chrome is closed' } else { '' }
    $ask = {
        param([string[]] $Wanted)
        Invoke-DcGroup -GroupName $g -Prompt (New-DcGroupPrompt -GroupName $g -Targets $targets -Threads $threads -OpenReviews $openReviews -Ids $Wanted -Now (Get-Date)) `
            -ExpectedIds $Wanted -Previous $prev -SkipReason $skip -Model $Model -MaxBudgetUsd $MaxBudgetUsd -TimeoutSec ($TimeoutMin * 60) -Now (Get-Date)
    }
    $read = & $ask $ids
    if ($ids.Count -lt $expected.Count) { $read = Merge-DcGroup -GroupName $g -First $prev -Second $read -Ids $ids -ExpectedIds $expected }
    # The consoles load slowly, so a page that stayed empty is asked for once more, alone.
    if ([string]$read.status -ceq 'partial' -and -not $skip) {
        $left = @(Get-DcMissingIds -GroupName $g -Data $read.data -ExpectedIds $expected)
        $read = Merge-DcGroup -GroupName $g -First $read -Second (& $ask $left) -Ids $left -ExpectedIds $expected -SameRun
    }
    $groups[$g] = $read
    # Written after every group, so a run that is ended halfway keeps what it has read.
    $all = [ordered]@{}
    foreach ($k in $script:DcGroupNames) {
        $v = if ($groups.Contains($k)) { $groups[$k] } else { Get-DcProp $prevGroups $k $null }
        if ($null -ne $v) { $all[$k] = $v }
    }
    Write-DcJson -Path $StatePath -Value ([ordered]@{ schema = 1; checkedAt = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK', [Globalization.CultureInfo]::InvariantCulture); groups = $all })
}
if ($DryRun) { exit 0 }
if ($StoreSnapshotPath) { Write-DcJson -Path $StoreSnapshotPath -Value (ConvertTo-DcStoreSnapshot -Groups $groups -Targets $targets) }
if ($ForumSnapshotPath) { Write-DcJson -Path $ForumSnapshotPath -Value (ConvertTo-DcForumSnapshot -Groups $groups) }

$bad = @($groups.Keys | Where-Object { $Group -ccontains $_ -and [string]$groups[$_].status -cne 'ok' })
$summary = [ordered]@{ checkedAt = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK', [Globalization.CultureInfo]::InvariantCulture); groups = [ordered]@{} }
foreach ($k in $groups.Keys) { $x = $groups[$k]; $summary.groups[$k] = [ordered]@{ status = $x.status; reason = $x.reason; seconds = $x.seconds; costUsd = $x.costUsd; dataAt = $x.dataAt } }
if ($Json) { $summary | ConvertTo-Json -Depth 6 }
else { foreach ($k in $groups.Keys) { $x = $groups[$k]; Write-Output ("{0,-10} {1,-8} {2,4} s  {3:0.00} USD  {4}" -f $k, $x.status, $x.seconds, [double]$x.costUsd, $x.reason) } }
if ($bad.Count -gt 0) { exit 1 }
exit 0
