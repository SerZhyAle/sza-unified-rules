#requires -Version 7.0
<#
.SYNOPSIS
    Put the portfolio queue shortcuts (PQ ...) on the Desktop and in the canon working tree root, or take them off again.

.DESCRIPTION
    One shortcut per everyday pq command. Every shortcut opens a PowerShell 7 window that stays open
    (-NoExit), the same way the repository launchers' shortcuts do, and runs this folder's pq.ps1, so
    the shortcuts follow the checkout they were made from. Run this script from the canon working tree,
    not from the plugin cache: the cache path changes with every plugin version.

    The two text files the owner steers by:

      PQ Projects         pq queue                  open PORTFOLIO_QUEUE.md, synced first: every ticket of every
                                                    registered project, one row each, new ones at the bottom; the
                                                    order of the rows is the order of the work; `hold` pauses
      PQ Tickets <key>    pq tickets <key>          open that repository's own ticket queue file, where its plan tool
                                                    adds new tickets (one shortcut per enabled repository; run this
                                                    script again after a repository is enabled, disabled or removed)

    The rest:

      PQ Dry-run          pq dry-run                the order the loop would take; launches nothing
      PQ Start            pq start                  one worker; waits a minute when nothing is ranked; pq itself starts it
                                                    again when its own code changed (exit 75 of the child), and only then
      PQ Start 1 ticket   pq start -MaxTickets 1    one pass, then the window stays open (the attended first run)
      PQ Start Drain      pq start -Drain           work until nothing is ranked, then end
      PQ Status           pq status                 workers, today's passes, the next ticket, STOP
      PQ Log              pq log -Last 60           the last events across all writers
      PQ Stop             pq stop                   workers end after the pass they are on
      PQ Stop Kill        pq stop -Kill             also ends the runner children now (the ticket in flight is lost)
      PQ Pause            pq pause                  no worker launches a new pass until PQ Resume
      PQ Resume           pq resume                 undo PQ Pause
      PQ Report           pq report                 the last seven days in numbers, with the open findings
      PQ Doctor           pq doctor                 check the enabled repositories and the queue file
      PQ Repos            pq list                   the registered repositories
      PQ Answer questions claude "/sza:spec-quiz --all"    an interactive Claude session in the canon checkout that answers
                                                    the waiting questions of every project in one sitting (S0026)
      PQ Guide           README.md of this folder  the operator's instruction

    The set goes into the Desktop and into the root of the canon working tree (the root copies are ignored by git:
    deploy.ps1 stages everything else). A shortcut is replaced only when the file already there is one of ours (its
    target runs pq.ps1 or the portfolio quiz, or it is the guide). Any other file with the same name is reported and left alone. A refresh
    also drops our own shortcut of the former name `PQ Queue` and our `PQ Tickets` shortcuts of repositories that are
    no longer registered or enabled. -Remove takes off the same set under the same test. Nothing is written outside the two
    folders.

    Exit codes: 0 done; 2 invalid invocation (no such folder, no pq.ps1 beside this script, no COM shell).

.PARAMETER Where
    Both (default), Desktop or Root.

.PARAMETER Desktop
    The folder that stands for the Desktop. Default: the user's Desktop (a OneDrive-redirected one is honoured).

.PARAMETER RootDir
    The folder that stands for the canon working tree root. Default: the root of the checkout this script sits in.

.PARAMETER Remove
    Delete the PQ shortcuts instead of writing them.

.PARAMETER DryRun
    Print what would happen and write nothing.

.EXAMPLE
    pwsh -NoProfile -File tools/harness/portfolio/install-shortcuts.ps1

.EXAMPLE
    pwsh -NoProfile -File tools/harness/portfolio/install-shortcuts.ps1 -Where Desktop -Remove
#>
[CmdletBinding()]
param(
    [ValidateSet('Both', 'Desktop', 'Root')][string]$Where = 'Both',
    [string]$Desktop,
    [string]$RootDir,
    [switch]$Remove,
    [switch]$DryRun,
    [switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')

$pq = Join-Path $PSScriptRoot 'pq.ps1'
$guide = Join-Path $PSScriptRoot 'README.md'
$workDir = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..'))
$pwshExe = Join-Path $PSHOME 'pwsh.exe'

if (-not (Test-SzaFileDoPath -Path $pq -PathType Leaf -DotNet)) {
    [Console]::Error.WriteLine("install-shortcuts: pq.ps1 not found beside this script ($pq)")
    exit 2
}

$folders = [Collections.Generic.List[object]]::new()
if ($Where -ne 'Root') {
    if (-not $Desktop) { $Desktop = [Environment]::GetFolderPath('Desktop') }
    if (-not $Desktop -or -not (Test-SzaFileDoPath -Path $Desktop -PathType Container -DotNet)) {
        [Console]::Error.WriteLine("install-shortcuts: no such folder '$Desktop'")
        exit 2
    }
    $folders.Add(@{ Label = 'Desktop'; Path = $Desktop })
}
if ($Where -ne 'Desktop') {
    if (-not $RootDir) { $RootDir = $workDir }
    if (-not (Test-SzaFileDoPath -Path $RootDir -PathType Container -DotNet)) {
        [Console]::Error.WriteLine("install-shortcuts: no such folder '$RootDir'")
        exit 2
    }
    $folders.Add(@{ Label = 'Root'; Path = $RootDir })
}

# The enabled repositories, for the PQ Tickets shortcuts. A missing or unreadable registry means none.
$portfolioRoot = if ($env:SZA_PORTFOLIO_ROOT) { $env:SZA_PORTFOLIO_ROOT } else { Join-Path $env:USERPROFILE '.sza\portfolio' }
$keys = [Collections.Generic.List[string]]::new()
$registryFile = Join-Path $portfolioRoot 'repos.json'
if (Test-SzaFileDoPath -Path $registryFile -PathType Leaf -DotNet) {
    try {
        $reg = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $registryFile) -DateKind String
        foreach ($r in @($reg.repos)) {
            $k = [string]$r.key
            $on = $null -ne $r.PSObject.Properties['enabled'] -and $r.enabled -eq $true
            if ($on -and $k -match '^[A-Za-z0-9._-]+$') { $keys.Add($k) }
        }
    }
    catch { }
}

# The set, as data. Pq is the argument string after pq.ps1; Guide marks the one shortcut that opens a document.
$set = [Collections.Generic.List[hashtable]]::new()
$set.Add(@{ Name = 'PQ Projects'; Pq = 'queue'; Text = 'Portfolio queue: open PORTFOLIO_QUEUE.md, every ticket of every project in the order of the work (new ones at the bottom; hold pauses)' })
foreach ($k in $keys) {
    $set.Add(@{ Name = "PQ Tickets $k"; Pq = "tickets $k"; Text = "Portfolio queue: open the ticket queue file of $k, the order of its tickets" })
}
$set.Add(@{ Name = 'PQ Dry-run'; Pq = 'dry-run'; Text = 'Portfolio queue: the order the loop would take; launches nothing' })
$set.Add(@{ Name = 'PQ Start'; Pq = 'start'; Text = 'Portfolio queue: one worker over the registered repositories; waits when nothing is ranked' })
$set.Add(@{ Name = 'PQ Start 1 ticket'; Pq = 'start -MaxTickets 1'; Text = 'Portfolio queue: one pass on the first ranked ticket, then stop (attended first run)' })
$set.Add(@{ Name = 'PQ Start Drain'; Pq = 'start -Drain'; Text = 'Portfolio queue: work until nothing is ranked, then end' })
$set.Add(@{ Name = 'PQ Status'; Pq = 'status'; Text = 'Portfolio queue: workers, passes today, the next ticket, STOP' })
$set.Add(@{ Name = 'PQ Log'; Pq = 'log -Last 60'; Text = 'Portfolio queue: the last 60 events across all writers' })
$set.Add(@{ Name = 'PQ Stop'; Pq = 'stop'; Text = 'Portfolio queue: workers end after the pass they are on' })
$set.Add(@{ Name = 'PQ Stop Kill'; Pq = 'stop -Kill'; Text = 'Portfolio queue: stop now - the runner children are terminated and the ticket in flight is abandoned' })
$set.Add(@{ Name = 'PQ Pause'; Pq = 'pause'; Text = 'Portfolio queue: no worker launches a new pass until PQ Resume' })
$set.Add(@{ Name = 'PQ Resume'; Pq = 'resume'; Text = 'Portfolio queue: undo PQ Pause' })
$set.Add(@{ Name = 'PQ Report'; Pq = 'report'; Text = 'Portfolio queue: the last seven days in numbers, with the open findings' })
$set.Add(@{ Name = 'PQ Doctor'; Pq = 'doctor'; Text = 'Portfolio queue: check the enabled repositories and the queue file' })
$set.Add(@{ Name = 'PQ Repos'; Pq = 'list'; Text = 'Portfolio queue: the registered repositories' })
$set.Add(@{ Name = 'PQ Answer questions'; Quiz = $true; Text = 'Portfolio queue: answer the waiting questions of every project in one sitting - claude /sza:spec-quiz --all in the canon checkout' })
$set.Add(@{ Name = 'PQ Guide'; Guide = $true; Text = 'Portfolio queue: the operator''s instruction' })

try { $shell = New-Object -ComObject WScript.Shell }
catch {
    [Console]::Error.WriteLine("install-shortcuts: the Windows shell COM object is unavailable ($($_.Exception.Message))")
    exit 2
}

# A shortcut already on disk is ours when it runs this pq.ps1, the portfolio quiz, or opens the guide.
$quizCommand = "claude '/sza:spec-quiz --all'"
$quizCommandFormer = "claude '/sza:sq --all'"   # written until 2026-11-18; still ours, so a re-run replaces it
function Test-Ours([string]$LnkPath) {
    $l = $shell.CreateShortcut($LnkPath)
    $arg = [string]$l.Arguments
    $tgt = [string]$l.TargetPath
    return ($arg -match '(?i)portfolio[\\/]pq\.ps1') -or $arg.Contains($quizCommand) -or $arg.Contains($quizCommandFormer) -or ($tgt -ieq $guide)
}

foreach ($folder in $folders) {
    $dir0 = $folder.Path
    $counts = [ordered]@{ created = 0; updated = 0; removed = 0; foreign = 0; unchanged = 0 }

    foreach ($s in $set) {
        $lnk = Join-Path $dir0 ($s.Name + '.lnk')
        $exists = [IO.File]::Exists($lnk) # native-guard: per-item loop, the wrapper costs about 21 ms per call

        if ($exists -and -not (Test-Ours $lnk)) {
            "skipped      $($s.Name).lnk ($($folder.Label)) - a shortcut of that name exists and is not a PQ one; left alone"
            $counts.foreign++
            continue
        }

        if ($Remove) {
            if (-not $exists) { continue }
            if ($DryRun) { "would remove $($s.Name).lnk ($($folder.Label))" }
            else { Remove-SzaFileDoItem -Path $lnk -Permanent; "removed      $($s.Name).lnk ($($folder.Label))" }
            $counts.removed++
            continue
        }

        $isGuide = $s.ContainsKey('Guide') -and $s.Guide
        $isQuiz = $s.ContainsKey('Quiz') -and $s.Quiz
        $target = if ($isGuide) { $guide } else { $pwshExe }
        $arguments = if ($isGuide) { '' }
                     elseif ($isQuiz) { "-NoExit -Command `"$quizCommand`"" }   # the profile loads, so claude is found as in the owner's terminal (PQShell's Session cell does the same)
                     else { "-NoExit -NoProfile -File `"$pq`" $($s.Pq)" }
        $icon = if ($isGuide) { '' } else { "$pwshExe,0" }
        $dir = if ($isGuide) { $PSScriptRoot } else { $workDir }

        if ($DryRun) {
            "would $(if ($exists) { 'update' } else { 'create' }) $($s.Name).lnk ($($folder.Label)) -> $(if ($isGuide) { $guide } elseif ($isQuiz) { $quizCommand } else { 'pq.ps1 ' + $s.Pq })"
            if ($exists) { $counts.updated++ } else { $counts.created++ }
            continue
        }

        $l = $shell.CreateShortcut($lnk)
        $same = $exists -and ([string]$l.TargetPath -ieq $target) -and ([string]$l.Arguments -ceq $arguments) -and
                ([string]$l.WorkingDirectory -ieq $dir) -and ([string]$l.Description -ceq $s.Text)
        if ($same) { "unchanged    $($s.Name).lnk ($($folder.Label))"; $counts.unchanged++; continue }
        $l.TargetPath = $target
        $l.Arguments = $arguments
        $l.WorkingDirectory = $dir
        $l.Description = $s.Text
        $l.WindowStyle = 1
        if ($icon) { $l.IconLocation = $icon }
        $l.Save()
        if ($exists) { "updated      $($s.Name).lnk ($($folder.Label))"; $counts.updated++ } else { "created      $($s.Name).lnk ($($folder.Label))"; $counts.created++ }
    }

    # Ours that no longer belong: the former name of the projects shortcut, and a PQ Tickets one whose repository is gone.
    # On -Remove every PQ Tickets shortcut of ours goes, registered or not.
    $current = @($set | ForEach-Object { $_.Name })
    $candidates = @('PQ Queue') + @(Get-SzaFileDoChildFiles -Path $dir0 -Filter 'PQ Tickets *.lnk' |
            ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_.Name) })
    foreach ($name in ($candidates | Sort-Object -Unique)) {
        if (-not $Remove -and $current -contains $name) { continue }
        $lnk = Join-Path $dir0 ($name + '.lnk')
        if (-not [IO.File]::Exists($lnk) -or -not (Test-Ours $lnk)) { continue } # native-guard: per-item loop, the wrapper costs about 21 ms per call
        if ($DryRun) { "would remove $name.lnk ($($folder.Label)) - no longer part of the set" }
        else { Remove-SzaFileDoItem -Path $lnk -Permanent; "removed      $name.lnk ($($folder.Label)) - no longer part of the set" }
        $counts.removed++
    }

    "install-shortcuts: $($counts.created) created, $($counts.updated) updated, $($counts.unchanged) unchanged, $($counts.removed) removed, $($counts.foreign) foreign in $dir0$(if ($DryRun) { ' (dry run)' })"
}
exit 0
