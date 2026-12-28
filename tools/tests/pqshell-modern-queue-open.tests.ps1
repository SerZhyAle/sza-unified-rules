#requires -Version 7.0
<#
.SYNOPSIS
    Fast isolated-portfolio behavioral and static wiring checks for PQShell.Modern
    Open Queue / -Init parity (CANONR-1405).
.DESCRIPTION
    Compiles the pure-.NET data and dashboard coordinator slice in memory via .NET 10
    Add-Type (zero WPF, zero dotnet build subprocess) and exercises
    DashboardActionCoordinator.OpenPortfolioQueueAsync against an isolated scratch portfolio.
    Cases:
      1  Existing PORTFOLIO_QUEUE.md dispatches 'pq queue' without confirmation
      2  Absent PORTFOLIO_QUEUE.md confirmed dispatches 'pq queue -Init'
      3  Absent PORTFOLIO_QUEUE.md cancelled dispatches zero CLI calls and leaves file absent
      4  CLI error (exit != 0, ANSI-wrapped stderr) returns Failed for both existing and -Init
      5  registry.json portfolioQueueOverride resolves custom queue path in isolated portfolio
      6  QueuePanelModule.cs toolbar command, confirmation dialog, and InboxQuizPanelModule wiring
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modernRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern'
$queuePanelPath = Join-Path $modernRoot 'Ui\Panels\QueuePanelModule.cs'
$inboxPanelPath = Join-Path $modernRoot 'InboxQuiz\InboxQuizPanelModule.cs'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-queue-open-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)
$utf8 = [Text.UTF8Encoding]::new($false)

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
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

$savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
$savedLegacyFileDoDisable = $env:FILEDO_CLI_DISABLE

try {
    $env:PQSHELL_FILEDO_DISABLE = '1'
    $env:FILEDO_CLI_DISABLE = $null

    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $repoRoot -ScratchDir $scratch
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $repoRoot

    $pureSourceRels = @(
        'State\ModernUiState.cs',
        'Tables\PqTableState.cs',
        'Data\PortfolioModels.cs',
        'Data\PqCheckout.cs',
        'Data\IPortfolioDataService.cs',
        'Data\FilePortfolioDataService.cs',
        'Dashboard\CommandLogConsoleController.cs',
        'Dashboard\DashboardControllers.cs'
    )
    $compileDir = Join-Path $scratch 'pure-cs'
    $null = [IO.Directory]::CreateDirectory($compileDir)
    $tempCsFiles = [System.Collections.Generic.List[string]]::new()
    foreach ($rel in $pureSourceRels) {
        $srcPath = Join-Path $modernRoot $rel
        Assert-That (Test-Path -LiteralPath $srcPath -PathType Leaf) "Missing pure C# source: $rel"
        $destPath = Join-Path $compileDir ([IO.Path]::GetFileName($rel))
        [IO.File]::WriteAllText($destPath, "#nullable enable`n" + [IO.File]::ReadAllText($srcPath), $utf8)
        $tempCsFiles.Add($destPath)
    }
    $tempCsFiles.Add($feSupport.BridgeSourcePath)

    $refDlls = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')) + @($feSupport.AssemblyPath, $atomicSupport.AssemblyPath)
    $typeSuffix = [guid]::NewGuid().ToString('N').Substring(0, 6)
    $outDll = Join-Path $compileDir "pqmodern-queue-open-$typeSuffix.dll"

    if (-not ('PQShell.Modern.Dashboard.OpenPortfolioQueueOutcome' -as [type])) {
        Add-Type -Path $tempCsFiles.ToArray() -ReferencedAssemblies $refDlls -IgnoreWarnings -OutputAssembly $outDll -ErrorAction Stop
        $null = [System.Reflection.Assembly]::LoadFrom($outDll)
    }

    # Compile a tiny C# test harness helper for clean async delegate invocation without PowerShell runspace threading issues.
    $helperCs = @"
#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;

namespace PQShell.Modern.Tests.QueueOpen
{
    public sealed class RecordedCall
    {
        public string ScriptPath { get; set; } = string.Empty;
        public string[] Args { get; set; } = Array.Empty<string>();
    }

    public sealed class QueueOpenHarness
    {
        public List<RecordedCall> Calls { get; } = new List<RecordedCall>();
        public List<string> ConfirmPrompts { get; } = new List<string>();
        public int NextExitCode { get; set; } = 0;
        public string NextOutput { get; set; } = string.Empty;
        public string NextError { get; set; } = string.Empty;
        public bool CreateFileOnInit { get; set; } = false;
        public CommandLogConsoleController Console { get; } = new CommandLogConsoleController();
        public DashboardSteeringState Steering { get; } = new DashboardSteeringState();
        public FilePortfolioDataService DataService { get; }
        public DashboardActionCoordinator Coordinator { get; }

        public QueueOpenHarness(string portfolioRoot, string pqScriptPath)
        {
            FilePortfolioDataService? svc = null;
            svc = new FilePortfolioDataService(
                portfolioRootOverride: portfolioRoot,
                pqScriptPathOverride: pqScriptPath,
                scriptRunner: (script, args, ct) =>
                {
                    var argArr = new string[args.Count];
                    for (int i = 0; i < args.Count; i++) argArr[i] = args[i];
                    Calls.Add(new RecordedCall { ScriptPath = script, Args = argArr });

                    if (CreateFileOnInit && NextExitCode == 0 && svc != null && argArr.Length >= 2 &&
                        string.Equals(argArr[0], "queue", StringComparison.OrdinalIgnoreCase) &&
                        string.Equals(argArr[1], "-Init", StringComparison.OrdinalIgnoreCase))
                    {
                        string qp = svc.GetPortfolioQueuePath();
                        string? dir = Path.GetDirectoryName(qp);
                        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
                        File.WriteAllText(qp, "# Portfolio Queue\n");
                    }

                    return Task.FromResult(new PortfolioCliResult
                    {
                        ExitCode = NextExitCode,
                        Output = NextOutput,
                        ErrorOutput = NextError
                    });
                });
            DataService = svc;
            Coordinator = new DashboardActionCoordinator(DataService, Console, Steering);
        }

        public string ConsoleText()
        {
            var sb = new System.Text.StringBuilder();
            foreach (CommandLogEntry e in Console.Entries)
            {
                sb.AppendLine(e.FormattedLine);
            }
            return sb.ToString();
        }

        public OpenPortfolioQueueResult RunOpen(bool? confirmResponse)
        {
            Func<string, Task<bool>>? cb = confirmResponse.HasValue
                ? path =>
                {
                    ConfirmPrompts.Add(path);
                    return Task.FromResult(confirmResponse.Value);
                }
                : null;
            return Coordinator.OpenPortfolioQueueAsync(cb).GetAwaiter().GetResult();
        }
    }
}
"@
    if (-not ('PQShell.Modern.Tests.QueueOpen.QueueOpenHarness' -as [type])) {
        $loadedModern = [PQShell.Modern.Dashboard.OpenPortfolioQueueOutcome].Assembly.Location
        Add-Type -TypeDefinition $helperCs -ReferencedAssemblies ($refDlls + @($loadedModern)) -IgnoreWarnings -ErrorAction Stop
    }

    $fakePq = Join-Path $scratch 'fake-pq.ps1'
    [IO.File]::WriteAllText($fakePq, '# stub', $utf8)

    Run-Case '1. Existing PORTFOLIO_QUEUE.md dispatches pq queue without confirmation' {
        $pf = Join-Path $scratch 'pf-existing'
        $null = [IO.Directory]::CreateDirectory($pf)
        $qp = Join-Path $pf 'PORTFOLIO_QUEUE.md'
        [IO.File]::WriteAllText($qp, "10`nalpa:ALPA-0001`n", $utf8)

        $h = [PQShell.Modern.Tests.QueueOpen.QueueOpenHarness]::new($pf, $fakePq)
        $h.NextExitCode = 0
        $h.NextOutput = "synced $qp - 0 added, 0 updated, 0 removed"

        $res = $h.RunOpen($false)
        Assert-That ($res.Outcome -eq [PQShell.Modern.Dashboard.OpenPortfolioQueueOutcome]::Opened) "Expected Opened, got $($res.Outcome)"
        Assert-That ($res.Succeeded) 'Expected Succeeded=true'
        Assert-That ($res.FileExisted) 'Expected FileExisted=true'
        Assert-That (-not $res.UsedInit) 'Expected UsedInit=false'
        Assert-That ($res.QueuePath -eq $qp) "Expected QueuePath '$qp', got '$($res.QueuePath)'"
        Assert-That ($h.ConfirmPrompts.Count -eq 0) "Confirmation must not be shown when file exists (got $($h.ConfirmPrompts.Count))"
        Assert-That ($h.Calls.Count -eq 1) "Expected 1 CLI call, got $($h.Calls.Count)"
        Assert-That (($h.Calls[0].Args -join ' ') -ceq 'queue') "Expected args 'queue', got '$($h.Calls[0].Args -join ' ')'"
        Assert-That ($h.ConsoleText().Contains("Running 'pq queue'..")) 'Console missing pq queue log entry'
    }

    Run-Case '2. Absent PORTFOLIO_QUEUE.md confirmed dispatches pq queue -Init' {
        $pf = Join-Path $scratch 'pf-absent-init'
        $null = [IO.Directory]::CreateDirectory($pf)
        $qp = Join-Path $pf 'PORTFOLIO_QUEUE.md'
        Assert-That (-not (Test-Path -LiteralPath $qp)) 'Precondition: PORTFOLIO_QUEUE.md must be absent'

        $h = [PQShell.Modern.Tests.QueueOpen.QueueOpenHarness]::new($pf, $fakePq)
        $h.NextExitCode = 0
        $h.NextOutput = "written $qp"
        $h.CreateFileOnInit = $true

        $res = $h.RunOpen($true)
        Assert-That ($res.Outcome -eq [PQShell.Modern.Dashboard.OpenPortfolioQueueOutcome]::Initialized) "Expected Initialized, got $($res.Outcome)"
        Assert-That ($res.Succeeded) 'Expected Succeeded=true'
        Assert-That (-not $res.FileExisted) 'Expected FileExisted=false'
        Assert-That ($res.UsedInit) 'Expected UsedInit=true'
        Assert-That ($h.ConfirmPrompts.Count -eq 1 -and $h.ConfirmPrompts[0] -eq $qp) "Expected 1 confirm prompt with '$qp'"
        Assert-That ($h.Calls.Count -eq 1) "Expected 1 CLI call, got $($h.Calls.Count)"
        Assert-That (($h.Calls[0].Args -join ' ') -ceq 'queue -Init') "Expected args 'queue -Init', got '$($h.Calls[0].Args -join ' ')'"
        Assert-That (Test-Path -LiteralPath $qp -PathType Leaf) 'Expected PORTFOLIO_QUEUE.md to be created on -Init'
        Assert-That ($h.ConsoleText().Contains("Running 'pq queue -Init'..")) 'Console missing pq queue -Init log entry'
    }

    Run-Case '3. Absent PORTFOLIO_QUEUE.md cancelled dispatches zero CLI calls' {
        $pf = Join-Path $scratch 'pf-absent-cancel'
        $null = [IO.Directory]::CreateDirectory($pf)
        $qp = Join-Path $pf 'PORTFOLIO_QUEUE.md'

        $h = [PQShell.Modern.Tests.QueueOpen.QueueOpenHarness]::new($pf, $fakePq)
        $h.CreateFileOnInit = $true

        $res = $h.RunOpen($false)
        Assert-That ($res.Outcome -eq [PQShell.Modern.Dashboard.OpenPortfolioQueueOutcome]::Cancelled) "Expected Cancelled, got $($res.Outcome)"
        Assert-That (-not $res.Succeeded) 'Expected Succeeded=false on cancel'
        Assert-That (-not $res.FileExisted) 'Expected FileExisted=false'
        Assert-That (-not $res.UsedInit) 'Expected UsedInit=false'
        Assert-That ($null -eq $res.CliResult) 'Expected CliResult=null on cancel'
        Assert-That ($h.ConfirmPrompts.Count -eq 1 -and $h.ConfirmPrompts[0] -eq $qp) "Expected 1 confirm prompt with '$qp'"
        Assert-That ($h.Calls.Count -eq 0) "Expected 0 CLI calls on cancel, got $($h.Calls.Count)"
        Assert-That (-not (Test-Path -LiteralPath $qp)) 'PORTFOLIO_QUEUE.md must remain absent after cancel'
        Assert-That ($h.ConsoleText().Contains('Cancelled creating PORTFOLIO_QUEUE.md.')) 'Console missing cancel log entry'
    }

    Run-Case '4. CLI error returns Failed with stripped message for existing and -Init' {
        # Existing file, CLI fails
        $pf1 = Join-Path $scratch 'pf-err-existing'
        $null = [IO.Directory]::CreateDirectory($pf1)
        [IO.File]::WriteAllText((Join-Path $pf1 'PORTFOLIO_QUEUE.md'), "10`n", $utf8)

        $h1 = [PQShell.Modern.Tests.QueueOpen.QueueOpenHarness]::new($pf1, $fakePq)
        $h1.NextExitCode = 2
        $h1.NextError = "`e[31mQueueLockBusy: queue file locked`e[0m"
        $r1 = $h1.RunOpen($true)
        Assert-That ($r1.Outcome -eq [PQShell.Modern.Dashboard.OpenPortfolioQueueOutcome]::Failed) "Expected Failed, got $($r1.Outcome)"
        Assert-That (-not $r1.Succeeded) 'Expected Succeeded=false'
        Assert-That ($r1.FileExisted -and -not $r1.UsedInit) 'Expected FileExisted=true, UsedInit=false'
        Assert-That ($null -ne $r1.CliResult -and $r1.CliResult.ExitCode -eq 2) 'Expected CliResult.ExitCode=2'
        Assert-That ($r1.Message.Contains('QueueLockBusy: queue file locked') -and -not $r1.Message.Contains("`e[")) "Expected ANSI-stripped error message, got '$($r1.Message)'"

        # Absent file, confirmed -Init, CLI fails
        $pf2 = Join-Path $scratch 'pf-err-init'
        $null = [IO.Directory]::CreateDirectory($pf2)

        $h2 = [PQShell.Modern.Tests.QueueOpen.QueueOpenHarness]::new($pf2, $fakePq)
        $h2.NextExitCode = 2
        $h2.NextError = "`e[31mRegistryMissing: no registry.json`e[0m"
        $r2 = $h2.RunOpen($true)
        Assert-That ($r2.Outcome -eq [PQShell.Modern.Dashboard.OpenPortfolioQueueOutcome]::Failed) "Expected Failed, got $($r2.Outcome)"
        Assert-That (-not $r2.Succeeded) 'Expected Succeeded=false'
        Assert-That ((-not $r2.FileExisted) -and $r2.UsedInit) 'Expected FileExisted=false, UsedInit=true'
        Assert-That ($null -ne $r2.CliResult -and $r2.CliResult.ExitCode -eq 2) 'Expected CliResult.ExitCode=2'
        Assert-That ($r2.Message.Contains('RegistryMissing: no registry.json') -and -not $r2.Message.Contains("`e[")) "Expected ANSI-stripped error message, got '$($r2.Message)'"
    }

    Run-Case '5. registry.json portfolioQueueOverride resolves custom path in isolated portfolio' {
        $pf = Join-Path $scratch 'pf-override'
        $null = [IO.Directory]::CreateDirectory($pf)
        $reg = @{ paths = @{ portfolioQueue = 'custom\MY_QUEUE.md' }; repos = @() } | ConvertTo-Json -Depth 4
        [IO.File]::WriteAllText((Join-Path $pf 'registry.json'), $reg, $utf8)
        $expectedPath = [IO.Path]::GetFullPath((Join-Path $pf 'custom\MY_QUEUE.md'))

        $h = [PQShell.Modern.Tests.QueueOpen.QueueOpenHarness]::new($pf, $fakePq)
        Assert-That ($h.DataService.GetPortfolioQueuePath() -eq $expectedPath) "Expected override path '$expectedPath', got '$($h.DataService.GetPortfolioQueuePath())'"

        # Absent override -> prompts with override path
        $rAbsent = $h.RunOpen($false)
        Assert-That ($rAbsent.Outcome -eq [PQShell.Modern.Dashboard.OpenPortfolioQueueOutcome]::Cancelled) 'Expected Cancelled for absent override'
        Assert-That ($h.ConfirmPrompts.Count -eq 1 -and $h.ConfirmPrompts[0] -eq $expectedPath) 'Confirm prompt must receive override path'

        # Existing override -> opens without prompt
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $expectedPath))
        [IO.File]::WriteAllText($expectedPath, "10`n", $utf8)
        $rPresent = $h.RunOpen($false)
        Assert-That ($rPresent.Outcome -eq [PQShell.Modern.Dashboard.OpenPortfolioQueueOutcome]::Opened) 'Expected Opened for existing override'
        Assert-That ($h.Calls.Count -eq 1 -and ($h.Calls[0].Args -join ' ') -ceq 'queue') 'Expected pq queue dispatch for existing override'
    }

    Run-Case '6. QueuePanelModule.cs toolbar command, dialog, and InboxQuizPanelModule wiring' {
        $queueText = [IO.File]::ReadAllText($queuePanelPath)
        foreach ($tok in @(
            '"queue.open-file"',
            '"Open Queue"',
            'OpenPortfolioQueueAsync(',
            'BuildInitQueueConfirmDialog(',
            'ctx.Session.ShowAsync(dialog).ConfigureAwait(true)',
            'outcome.IsAffirmative',
            'Glyph = "action.open"',
            'Place = CommandPlace.Bar',
            '"queue.open-file.init-confirm"',
            '"Create & Open"'
        )) {
            Assert-That ($queueText.Contains($tok)) "QueuePanelModule.cs missing '$tok'"
        }
        Assert-That (-not $queueText.Contains('...')) 'QueuePanelModule.cs violates house style (found ...)'

        $inboxText = [IO.File]::ReadAllText($inboxPanelPath)
        Assert-That ($inboxText.Contains('_legacyQueueModule.BuildQueueTable(contextKey)')) 'InboxQuizPanelModule.cs must host QueuePanelModule table and toolbar commands'
    }
}
finally {
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    $env:FILEDO_CLI_DISABLE = $savedLegacyFileDoDisable
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$clock.Stop()
Write-Host ''
Write-Host ("SUMMARY: {0}/{1} passed, {2} failed ({3:F2} s)" -f $passed, $run, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
