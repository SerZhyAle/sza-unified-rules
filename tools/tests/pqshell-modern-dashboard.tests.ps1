#requires -Version 7.0
<#
.SYNOPSIS
    Fast checks for the Dashboard page of PQShell.Modern (CANONR-1463).
.DESCRIPTION
    Compiles the pure-.NET slice in memory (no WPF, no dotnet build) and reads scratch ledgers.
    Cases:
      1  Ledger counts per status: the last line of a ticket wins, broken lines are skipped
      2  A project without a ledger shows a dash, an empty count shows nothing
      3  An unchanged file is not parsed again; a changed one is
      4  .sza-profile.json moves the ledger and the release queue
      5  Dashboard columns of the Projects table: set, order, visibility
      6  Descriptor: first in Workspace, tab and window, own help topic
      7  Static wiring: every control of the original screen has a command, shell hooks are complete
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modernRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern'
$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-dashboard-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)
$utf8 = [Text.UTF8Encoding]::new($false)

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Invoke-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name .. "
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

function New-ScratchProject([string]$Name, [string[]]$Ledger, [string]$ReleaseQueue, [string]$Folder = 'PLAN') {
    $root = Join-Path $scratch $Name
    $null = [IO.Directory]::CreateDirectory((Join-Path $root $Folder))
    if ($null -ne $Ledger) {
        [IO.File]::WriteAllText((Join-Path $root "$Folder\spec-catalog.jsonl"), ($Ledger -join "`n") + "`n", $utf8)
    }
    if ($ReleaseQueue) {
        [IO.File]::WriteAllText((Join-Path $root "$Folder\RELEASE_QUEUE.md"), $ReleaseQueue, $utf8)
    }
    $repo = [PQShell.Modern.Data.PortfolioRepoItem]::new()
    $repo.Key = $Name
    $repo.Path = $root
    return $repo
}

function Read-Metrics($Reader, $Repo) {
    $list = [System.Collections.Generic.List[PQShell.Modern.Data.PortfolioRepoItem]]::new()
    $list.Add($Repo)
    return $Reader.Read($list)[$Repo.Key]
}

$savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
try {
    $env:PQSHELL_FILEDO_DISABLE = '1'
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $repoRoot -ScratchDir $scratch
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $repoRoot

    $sources = @(
        'State\ModernUiState.cs', 'Tables\PqTableState.cs', 'Data\PortfolioModels.cs', 'Data\PqCheckout.cs',
        'Data\IPortfolioDataService.cs', 'Data\FilePortfolioDataService.cs', 'Modules\PqModuleDescriptor.cs',
        'Dashboard\CommandLogConsoleController.cs', 'Dashboard\DashboardControllers.cs', 'Dashboard\DashboardProjectMetrics.cs'
    )
    $compileDir = Join-Path $scratch 'pure-cs'
    $null = [IO.Directory]::CreateDirectory($compileDir)
    $files = @(foreach ($rel in $sources) {
        $dest = Join-Path $compileDir ([IO.Path]::GetFileName($rel))
        [IO.File]::WriteAllText($dest, "#nullable enable`n" + [IO.File]::ReadAllText((Join-Path $modernRoot $rel)), $utf8)
        $dest
    }) + @($feSupport.BridgeSourcePath)
    $refs = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')) + @($feSupport.AssemblyPath, $atomicSupport.AssemblyPath)
    $dll = Join-Path $compileDir ('pqmodern-dashboard-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.dll')
    Add-Type -Path $files -ReferencedAssemblies $refs -IgnoreWarnings -OutputAssembly $dll
    $null = [Reflection.Assembly]::LoadFrom($dll)

    $ledger = @(
        '{"id":"A-1","status":"Draft"}',
        '{"id":"A-1","status":"BlockQuestions"}',
        '{"id":"A-2","status":"BlockQuestions"}',
        '{"id":"A-3","status":"BlockNeedUserTest"}',
        '{"id":"A-4","status":"BlockExternal"}',
        '{"id":"A-5","status":"BlockByOtherTask"}',
        '{"id":"A-6","status":"Implemented"}',
        '{"id":"A-7","status":"Verified"}',
        '',
        'not json',
        '{"id":"A-8","sta'
    )

    Invoke-Case '1. Ledger counts per status, last line of a ticket wins' {
        $repo = New-ScratchProject 'counts' $ledger '<!-- current-next-release: 12 -->'
        $m = Read-Metrics ([PQShell.Modern.Dashboard.DashboardProjectMetricsReader]::new()) $repo
        $actual = "$($m.HasLedger) $($m.Release) $($m.Questions) $($m.ManualTests) $($m.External) $($m.Blocked) $($m.ToVerify)"
        Assert-That ($actual -ceq 'True 12 2 1 1 1 1') "expected 'True 12 2 1 1 1 1' | actual '$actual'"
    }

    Invoke-Case '2. No ledger shows a dash, a zero count shows nothing' {
        $reader = [PQShell.Modern.Dashboard.DashboardProjectMetricsReader]::new()
        $none = Read-Metrics $reader (New-ScratchProject 'no-ledger' $null '')
        Assert-That (-not $none.HasLedger -and $none.FormatCount($none.Questions) -ceq '-') "expected '-' | actual '$($none.FormatCount($none.Questions))'"
        $empty = Read-Metrics $reader (New-ScratchProject 'empty' @('{"id":"B-1","status":"Draft"}') '')
        Assert-That ($empty.HasLedger -and $empty.FormatCount(0) -ceq '' -and $empty.FormatCount(3) -ceq '3') 'a known count must be blank for 0 and a number above it'
        $gone = [PQShell.Modern.Data.PortfolioRepoItem]::new(); $gone.Key = 'gone'; $gone.Path = Join-Path $scratch 'not-there'
        Assert-That (-not (Read-Metrics $reader $gone).HasLedger) 'a missing folder must not look like an empty ledger'
        Assert-That ($reader.Read($null).Count -eq 0) 'a null project list must give no rows'
    }

    Invoke-Case '3. An unchanged file is parsed once, a changed one again' {
        $repo = New-ScratchProject 'cache' $ledger ''
        $reader = [PQShell.Modern.Dashboard.DashboardProjectMetricsReader]::new()
        $null = Read-Metrics $reader $repo
        $first = $reader.ParsedFileCount
        $null = Read-Metrics $reader $repo
        Assert-That ($first -gt 0 -and $reader.ParsedFileCount -eq $first) "expected $first parsed files | actual $($reader.ParsedFileCount)"
        [IO.File]::AppendAllText((Join-Path $repo.Path 'PLAN\spec-catalog.jsonl'), "`n" + '{"id":"A-2","status":"Verified"}' + "`n", $utf8)
        $m = Read-Metrics $reader $repo
        Assert-That ($m.Questions -eq 1 -and $reader.ParsedFileCount -eq ($first + 1)) "expected 1 question and $($first + 1) parsed files | actual $($m.Questions) and $($reader.ParsedFileCount)"
    }

    Invoke-Case '4. The profile moves the ledger and the release queue' {
        $repo = New-ScratchProject 'profiled' $ledger 'current-next-release: 7' 'work\tickets'
        [IO.File]::WriteAllText((Join-Path $repo.Path '.sza-profile.json'),
            '{"paths":{"journal":"work/tickets/spec-catalog.jsonl","releaseQueue":"work/tickets/RELEASE_QUEUE.md"}}', $utf8)
        $m = Read-Metrics ([PQShell.Modern.Dashboard.DashboardProjectMetricsReader]::new()) $repo
        Assert-That ($m.HasLedger -and $m.Release -ceq '7' -and $m.Questions -eq 2) "expected release 7 and 2 questions | actual '$($m.Release)' and $($m.Questions)"
    }

    Invoke-Case '5. Dashboard columns of the Projects table' {
        $wide = [PQShell.Modern.Dashboard.PqDashboardColumns]::GetDashboardProjectsColumns()
        $shown = @($wide | Where-Object DefaultVisible | ForEach-Object Id) -join ' '
        $expected = 'order key release state queued runnable questions manualTests external blocked toVerify lastBuild github'
        Assert-That ($shown -ceq $expected) "expected '$expected' | actual '$shown'"
        $plain = @([PQShell.Modern.Dashboard.PqDashboardColumns]::GetProjectsColumns() | ForEach-Object Id)
        Assert-That ('questions' -notin $plain) 'the Project Workspace column set must stay as it was'
        $queue = [PQShell.Modern.Dashboard.PqDashboardColumns]::GetQueueColumns()
        [PQShell.Modern.Dashboard.PqDashboardColumns]::ShowByDefault($queue, 'title')
        Assert-That (($queue | Where-Object Id -CEQ 'title').DefaultVisible) 'ShowByDefault must turn the title on'
        Assert-That (-not ([PQShell.Modern.Dashboard.PqDashboardColumns]::GetQueueColumns() | Where-Object Id -CEQ 'line').DefaultVisible) 'other optional columns must stay off'
    }

    Invoke-Case '6. Descriptor is first in Workspace and opens in a window' {
        $all = [PQShell.Modern.Modules.PqModuleDescriptor]::CreateDefaultWaveDescriptors()
        $first = $all | Where-Object SectionId -CEQ 'workspace' | Sort-Object Order | Select-Object -First 1
        Assert-That ($first.Id -ceq 'dashboard' -and $first.Title -ceq 'Dashboard') "expected dashboard first | actual $($first.Id)"
        Assert-That ($first.SupportsTabHost -and $first.SupportsTearOffWindow) 'Dashboard must open as a page and as a window'
        Assert-That ($first.HelpTopicKey -ceq 'module.dashboard') "unexpected help topic $($first.HelpTopicKey)"
        $help = [IO.File]::ReadAllText((Join-Path $modernRoot 'Help\PqContextHelpTopics.cs'))
        Assert-That ($help.Contains('BuildDashboard(),') -and $help.Contains('"module.dashboard",')) 'the help topic module.dashboard is not registered'
    }

    Invoke-Case '7. Every control of the original screen is wired' {
        $view = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\Dashboard\DashboardView.cs'))
        foreach ($id in 'start', 'start.one-pass', 'start.drain', 'stop', 'kill', 'pause', 'resume', 'questions', 'new-spec', 'dictate',
            'problems', 'report', 'charts', 'stats', 'providers', 'limits', 'sessions', 'workspaces', 'tools.register', 'tools.doctor',
            'tools.routes', 'tools.voice', 'tools.theme', 'tools.guide', 'tools.about', 'pin-top', 'run-now', 'hold', 'release', 'up', 'down',
            'queue.sort', 'queue.preview', 'queue.open', 'log.live', 'log.refresh', 'log.clear', 'log.copy', 'log.window', 'log.folder') {
            Assert-That ($view.Contains("`"dashboard.$id`"")) "DashboardView.cs has no command dashboard.$id"
        }
        Assert-That ($view -match '(?s)"dashboard\.kill".{0,900}Confirm = ') 'Force kill must ask first'
        Assert-That (-not $view.Contains('null!')) 'command bars must get the real page session'
        # Seen on the stage: the Releases tab stayed empty, and the tables filled one after another.
        Assert-That ($view -match '(?s)Task RefreshAllAsync\(\)\s*\{\s*if \(_activeTab == TabReleases\)\s*\{\s*_ = ReadReleasesTableAsync\(\);') 'opening the Releases tab must read its table'
        Assert-That ($view.Contains('await Task.WhenAll(reads)')) 'the tables must be read side by side'
        $hooks = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\Dashboard\DashboardShellHooks.cs'))
        $shell = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\ModernShellWindow.cs'))
        $body = [regex]::Match($shell, '(?s)DashboardShellHooks BuildDashboardHooks\(\).*?private ObservatoryNavigationHooks BuildObservatoryNavigationHooks').Value
        foreach ($m in [regex]::Matches($hooks, 'public [^\r\n]+? (\w+) \{ get; set; \}')) {
            $name = $m.Groups[1].Value
            Assert-That ($body -match "\b$name = ") "ModernShellWindow does not set the Dashboard hook $name"
        }
        Assert-That ($shell.Contains('Registry.DashboardModule?.SetShellHooks(BuildDashboardHooks());')) 'the shell never hands the hooks over'
    }
}
finally {
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ("SUMMARY: {0}/{1} passed, {2} failed ({3:F2} s)" -f $passed, $run, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
