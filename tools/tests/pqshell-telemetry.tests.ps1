#requires -Version 7.0
<#
.SYNOPSIS
    Standalone checks for PQShell.Modern Telemetry DTOs, incremental runs.jsonl store,
    single-pass trends/cost aggregator, Compare-PqRuns parity engine (CANONR-1054),
    RouteBreakerEngine parity, CrossAuditAdoptionService, CLI delegation (CANONR-1055),
    and read-only Agent-Chat monitor service (CANONR-1056), plus TelemetryObservabilityCoordinator
    and static W2/W3/W8 UI-standard guards over the 6 WPF Telemetry views (CANONR-1057).
.DESCRIPTION
    Compiles pure-.NET PQShell.Modern Telemetry sources together with IRichSurfaceHost,
    TelemetryChartModel, PortfolioModels, and IPortfolioDataService via Add-Type (zero WPF,
    zero dotnet build, zero network calls) and cross-checks parity against
    tools/harness/portfolio/lib/{analysis,breaker,cross-audit,health}.ps1.
    Cases:
      1  sources inventory, pure-.NET Add-Type compile, static purity guards over the 8 pure-.NET
         files, and W2/W3/W8 + zero-xaml + zero-hex + zero-network + UI contract guards over the
         6 WPF *View.cs files
      2  TelemetryRunStore: archived runs-*.jsonl + live runs.jsonl ordering, non-locking
         shared read with live open writer, malformed line skipping, stamp cache hit,
         byte-offset incremental tail append (including trailing unterminated line completion),
         truncation/replacement fallback, missing dir handling, and default minutes calculation
      3  All 4 time windows (Last24Hours, Last7Days default, Last30Days, AllTime), repo/provider
         filtering, daily buckets, duration stats, and TelemetryChartSurfaceController wiring
      4  Honest Unknown cost tracking and "List-price estimate" disclaimer (priced, explicit 0.0,
         usage-without-cost, cost-without-usage, missing-both, negative cost)
      5  CompareRuns parity across all 6 dimensions (Canon, Plugin, Agent, Model, ComplexityBand,
         Repo), neutral exclusion, minSample=5, +/-15 pp thresholds, complexity bands, and direct
         cross-check against Get-PqRunStats / Compare-PqRuns in analysis.ps1
      6  20,000-row synthetic aggregation latency sanity check (< 50 ms each)
      7  RouteBreakerEngine: settings defaults/loading/shared-read, no-progress & self-yield trip
         thresholds, unjudged outcomes, probe reopen/re-trip/-NoProbe, held passes/minutes,
         direct parity with breaker.ps1, 7-day lookback & enabled=false, replay slider step
         indexing, and zero disable/override/reset methods
      8  CrossAuditAdoptionService: cross-audit.json schema 1.0 & crossModelAudit config parsing,
         shared-read & corrupt/missing fallback, direct parity with cross-audit.ps1 & health.ps1,
         CLI delegation (on/off/requeue) & invalid input refusal with zero direct file mutation,
         and own-programs-adoption.json parsing/merging/sorting
      9  AgentChatMonitorService: progress + finding parsing (13 kinds, nickname fallback, evidence
         badges, shared read), custom agentChatDir profile resolution, TTL countdown calculation,
         expired / scope-changed / scope-missing invalidation, path-traversal guard, instant
         filtering with preserved facets, read-only non-deletion guarantee, and trust-notice presence
      10 TelemetryObservabilityCoordinator: defaults (Trends, Last7Days, Canon) & token round-trips,
         RefreshAllAsync + instant window/repo/provider/compare filtering, breaker replay slider
         0..StepCount scrubbing, web report export CLI args (charts -Days/-Since all), cross-audit
         queue filtering / toggle / requeue / invalid refusal, and agent-chat repo switching /
         filtering / live refresh / persistent descriptive-only TrustNotice
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modernRoot = Join-Path $root 'tools\harness\portfolio\gui\modern'
$telemetryDir = Join-Path $modernRoot 'Telemetry'
$script:failed = 0
$script:cases = 0
$clock = [Diagnostics.Stopwatch]::StartNew()

function Assert-Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    $script:cases++
    if ($Ok) {
        Write-Host "PASS $Name"
    }
    else {
        $suffix = if ($Detail) { " ($Detail)" } else { '' }
        Write-Host "FAIL $Name$suffix"
        $script:failed++
    }
}

function Write-Utf8([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not [IO.Directory]::Exists($dir)) {
        $null = [IO.Directory]::CreateDirectory($dir)
    }
    [IO.File]::WriteAllText($Path, $Content, [Text.UTF8Encoding]::new($false))
}

function Remove-CsComments([string]$Source) {
    $noBlock = [regex]::Replace($Source, '(?s)/\*.*?\*/', { param($m) $m.Value -replace '[^\r\n]', ' ' })
    return [regex]::Replace($noBlock, '(?m)//[^\r\n]*$', '')
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-telemetry-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

try {
    # ---- 1: Sources inventory, pure-.NET compile, and static purity / W2-W3-W8 guards ----
    $telFiles = @([IO.Directory]::GetFiles($telemetryDir, '*.cs') | Sort-Object)
    $actualNameList = @($telFiles | ForEach-Object { [IO.Path]::GetFileName($_) })
    $coreNames = @('AgentChatModels.cs', 'AgentChatMonitorService.cs', 'CrossAuditAdoptionService.cs', 'RouteBreakerEngine.cs', 'TelemetryAnalyticsEngine.cs', 'TelemetryModels.cs', 'TelemetryObservabilityCoordinator.cs', 'TelemetryRunStore.cs')
    $viewNames = @('AgentChatStreamView.cs', 'CrossAuditAdoptionView.cs', 'RouteBreakerBoardView.cs', 'TelemetryCompareView.cs', 'TelemetryObservabilityView.cs', 'TelemetryTrendsView.cs')
    $requiredNames = @($coreNames + $viewNames)
    $missingNames = @($requiredNames | Where-Object { $actualNameList -cnotcontains $_ })
    Assert-Check '1.1 Telemetry sources inventory (8 pure-.NET + 6 WPF views)' ($missingNames.Count -eq 0) "missing=$($missingNames -join ',') actual=$($actualNameList -join ',')"

    $coreFiles = @($telFiles | Where-Object { $coreNames -ccontains [IO.Path]::GetFileName($_) })
    $viewFiles = @($telFiles | Where-Object { $viewNames -ccontains [IO.Path]::GetFileName($_) })

    $compileDir = Join-Path $scratch 'cs'
    $null = [IO.Directory]::CreateDirectory($compileDir)
    $sourcePaths = @(
        (Join-Path $modernRoot 'Data\PortfolioModels.cs'),
        (Join-Path $modernRoot 'Data\IPortfolioDataService.cs'),
        (Join-Path $modernRoot 'Surfaces\IRichSurfaceHost.cs'),
        (Join-Path $modernRoot 'Surfaces\TelemetryChartModel.cs')
    ) + $coreFiles

    $staged = New-Object 'System.Collections.Generic.List[string]'
    foreach ($sp in $sourcePaths) {
        $dest = Join-Path $compileDir ([IO.Path]::GetFileName($sp))
        [IO.File]::WriteAllText($dest, "#nullable enable`n" + [IO.File]::ReadAllText($sp), [Text.UTF8Encoding]::new($false))
        $staged.Add($dest)
    }

    # Scratch C# benchmark generator so 20,000-row creation avoids PowerShell loop overhead.
    $benchCs = @'
#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.Telemetry;

namespace PQShell.Modern.Telemetry.Bench
{
    public sealed class FakePortfolioDataService : IPortfolioDataService
    {
        public string PortfolioRoot { get; set; } = string.Empty;
        public string DataSourceName => "fake";
        public List<string[]> RecordedCommands { get; } = new List<string[]>();
        public List<PortfolioRepoItem> Repositories { get; } = new List<PortfolioRepoItem>();
        public PortfolioCliResult NextResult { get; set; } = new PortfolioCliResult { ExitCode = 0, Output = "{\"ok\":true}" };
        public Func<IReadOnlyList<string>, Task<PortfolioCliResult>>? CommandHandler { get; set; }

        public Task<PortfolioCliResult> RunPqCommandAsync(IReadOnlyList<string> arguments, CancellationToken ct = default)
        {
            var copy = new string[arguments.Count];
            for (int i = 0; i < arguments.Count; i++) copy[i] = arguments[i];
            RecordedCommands.Add(copy);
            if (CommandHandler != null) return CommandHandler(copy);
            return Task.FromResult(NextResult);
        }

        public Task<PortfolioSnapshot> GetSnapshotAsync(int recentPassLimit = 30, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<IReadOnlyList<PortfolioRepoItem>> GetRepositoriesAsync(CancellationToken ct = default) => Task.FromResult<IReadOnlyList<PortfolioRepoItem>>(Repositories);
        public Task<PortfolioQueueSnapshot> GetQueueAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task<IReadOnlyList<PortfolioWorkerItem>> GetWorkersAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task<IReadOnlyList<PortfolioPassItem>> GetRecentPassesAsync(int count = 30, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<IReadOnlyList<PortfolioProviderItem>> GetProvidersAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioStopState> GetStopStateAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioReleasesSnapshot> GetReleasesAsync(bool probe = false, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioDryRunSnapshot> RunDryRunPreviewAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioCliResult> PauseAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioCliResult> ResumeAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioCliResult> StopAsync(string? level = null, string? targetKind = null, string? target = null, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioCliResult> HoldRepositoryAsync(string repoKey, bool hold, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioCliResult> HoldTargetAsync(string target, bool hold, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioCliResult> PinTicketAsync(string repoKey, string ticketId, bool pin, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioCliResult> ArrangeQueueAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioCliResult> RankProjectsAsync(IReadOnlyList<string> orderedRepoKeys, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioCliResult> RunTicketNowAsync(string target, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioCliResult> SyncQueueAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioCliResult> DraftSpecAsync(DraftSpecRequest request, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PortfolioCliResult> UpdateTicketStatusAsync(string repoKey, string ticketId, string newStatus, string? statusNote = null, string? expectedStatus = null, CancellationToken ct = default) => throw new NotSupportedException();
        public string? FindTicketSpecPath(string repoKey, string ticketId) => null;
        public string? GetProjectTicketQueuePath(string repoKey) => null;
        public string? GetProjectReleaseNotesPath(PortfolioReleaseRepoItem releaseRepo) => null;
    }

    public sealed class TelemetryBenchResult
    {
        public int RowCount { get; init; }
        public int TrendsPasses { get; init; }
        public int CompareGroups { get; init; }
        public double TrendsMs { get; init; }
        public double CompareMs { get; init; }
    }

    public static class TelemetryBenchRunner
    {
        public static bool TestBomSpanParse(byte[] utf8WithBom, out string id)
        {
            id = string.Empty;
            if (TelemetryRunStore.TryParseRunLine(utf8WithBom.AsSpan(), out TelemetryRunRecord? rec) && rec != null)
            {
                id = rec.Id;
                return true;
            }
            return false;
        }

        public static TelemetryBenchResult Run(int count)
        {
            var now = new DateTimeOffset(2026, 12, 25, 12, 0, 0, TimeSpan.Zero);
            string[] repos = { "alpha", "beta", "gamma", "delta", "epsilon" };
            string[] agents = { "claude", "gemini", "codex", "mistral" };
            string[] models = { "model-a", "model-b", "model-c" };
            string[] outcomes = { "ok", "ok", "ok", "no-progress", "self-yield", "limit-hit", "child-failed" };
            string[] canons = { "2026.12.20", "2026.12.23", "2026.12.25" };
            string[] plugins = { "1.0.0", "1.1.0" };

            var rows = new List<TelemetryRunRecord>(count);
            for (int i = 0; i < count; i++)
            {
                bool hasUsage = (i % 5) != 0;
                bool hasPrice = hasUsage && (i % 7) != 0;
                string outcome = outcomes[i % outcomes.Length];
                rows.Add(new TelemetryRunRecord
                {
                    Run = "r" + (i / 100),
                    Pass = "p" + i,
                    FinishedAt = now.AddMinutes(-(i % (60 * 24 * 6))),
                    HasFinishedAt = true,
                    Repo = repos[i % repos.Length],
                    Id = "TICK-" + i,
                    Agent = agents[i % agents.Length],
                    Model = models[i % models.Length],
                    ComplexityRaw = ((i % 100) + 1).ToString(),
                    ComplexityGrade = (i % 100) + 1,
                    Moved = (i % 2) == 0,
                    Outcome = outcome,
                    Seconds = 30 + (i % 600),
                    Minutes = Math.Round((30 + (i % 600)) / 60.0, 2),
                    Canon = canons[i % canons.Length],
                    Plugin = plugins[i % plugins.Length],
                    Usage = hasUsage ? new TelemetryUsageTokens { Input = 1000, Output = 200, Complete = true } : null,
                    CostUsd = hasPrice ? 0.01 * ((i % 20) + 1) : null
                });
            }

            var engine = new TelemetryAnalyticsEngine(() => now);
            var filter = TelemetryFilter.Default;

            // Warm up once
            _ = engine.ComputeTrends(rows, filter, now);
            _ = engine.CompareRuns(rows, TelemetryCompareDimension.Model, filter, now);

            var swTrends = Stopwatch.StartNew();
            TelemetryTrendsSnapshot trends = engine.ComputeTrends(rows, filter, now);
            swTrends.Stop();

            var swCompare = Stopwatch.StartNew();
            TelemetryCompareResult compare = engine.CompareRuns(rows, TelemetryCompareDimension.Model, filter, now);
            swCompare.Stop();

            return new TelemetryBenchResult
            {
                RowCount = rows.Count,
                TrendsPasses = trends.TotalPasses,
                CompareGroups = compare.Groups.Count,
                TrendsMs = swTrends.Elapsed.TotalMilliseconds,
                CompareMs = swCompare.Elapsed.TotalMilliseconds
            };
        }
    }
}
'@
    $benchPath = Join-Path $compileDir 'TelemetryBenchRunner.cs'
    Write-Utf8 $benchPath $benchCs
    $staged.Add($benchPath)

    $savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
    $env:PQSHELL_FILEDO_DISABLE = '1'
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $root -ScratchDir $scratch
    $staged.Add($feSupport.BridgeSourcePath)

    $refDlls = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')) + @($feSupport.AssemblyPath)
    $asmName = 'pqtelemetry-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.dll'
    $asmPath = Join-Path $compileDir $asmName
    Add-Type -Path $staged.ToArray() -ReferencedAssemblies $refDlls -IgnoreWarnings -OutputAssembly $asmPath -ErrorAction Stop
    $null = [System.Reflection.Assembly]::LoadFrom($asmPath)
    Assert-Check '1.2 pure-.NET Add-Type compile' (
        $null -ne ('PQShell.Modern.Telemetry.TelemetryRunStore' -as [type]) -and
        $null -ne ('PQShell.Modern.Telemetry.TelemetryAnalyticsEngine' -as [type]) -and
        $null -ne ('PQShell.Modern.Telemetry.RouteBreakerEngine' -as [type]) -and
        $null -ne ('PQShell.Modern.Telemetry.CrossAuditAdoptionService' -as [type]) -and
        $null -ne ('PQShell.Modern.Telemetry.AgentChatMessage' -as [type]) -and
        $null -ne ('PQShell.Modern.Telemetry.AgentChatMonitorService' -as [type]) -and
        $null -ne ('PQShell.Modern.Telemetry.TelemetryObservabilityCoordinator' -as [type])
    )

    $rxWpf = [regex]::new('using\s+(?:System\.Windows|Sza\.UiKit)\b')
    $rxColor = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter|SolidColorBrush)\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
    $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
    $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
    $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
    $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
    $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
    $rxNetwork = [regex]::new('\b(?:HttpListener|TcpListener|TcpClient|UdpClient|WebListener|IPEndPoint|IPAddress|Socket|WebSocket|HttpClient)\b')
    $rxProduct = [regex]::new('(?i)\b(?:FastMediaSorter|serzhyale|FMS_)\b')
    $rxTripleDot = [regex]::new('\.\.\.')
    $rxFileWrite = [regex]::new('\b(?:File\.Write|File\.Delete|File\.Move|File\.Copy|File\.Append|FileMode\.(?:Create|OpenOrCreate|Append)\b|FileAccess\.Write\b|StreamWriter\b|Directory\.CreateDirectory\b|Directory\.Delete\b)')
    $rxChatWrite = [regex]::new('\b(?:File\.Delete|File\.Write|File\.Move|File\.Copy|File\.Append|Directory\.Delete|Directory\.CreateDirectory|Process\.Start|Invoke-AgentChatSweep)\b')

    Assert-Check '1.3 guard negative self-checks' (
        $rxWpf.IsMatch('using System.Windows;') -and
        $rxColor.IsMatch('var c = "#112233";') -and
        $rxW2Control.IsMatch('var b = new Button();') -and
        $rxW2Template.IsMatch('var d = new DataTemplate();') -and
        $rxW2KitStyle.IsMatch('var s = "Kit.PrimaryButton";') -and
        $rxW2WinSub.IsMatch('public class BadWin : Window') -and
        $rxW8WinForms.IsMatch('MessageBox.Show("x");') -and
        $rxNetwork.IsMatch('new HttpClient()') -and
        $rxProduct.IsMatch('FastMediaSorter') -and
        $rxTripleDot.IsMatch('Loading...') -and
        $rxFileWrite.IsMatch('File.WriteAllText(p, s)') -and
        $rxChatWrite.IsMatch('File.Delete(path);')
    )

    $guardErrors = New-Object 'System.Collections.Generic.List[string]'
    foreach ($f in $coreFiles) {
        $name = [IO.Path]::GetFileName($f)
        $code = Remove-CsComments ([IO.File]::ReadAllText($f))
        if ($rxWpf.IsMatch($code)) { $guardErrors.Add("$name`: WPF/UiKit import") }
        if ($rxColor.IsMatch($code)) { $guardErrors.Add("$name`: color/hex literal") }
        if ($rxW8WinForms.IsMatch($code)) { $guardErrors.Add("$name`: WinForms API") }
        if ($rxNetwork.IsMatch($code)) { $guardErrors.Add("$name`: network API (invariant 11)") }
        if ($rxProduct.IsMatch($code)) { $guardErrors.Add("$name`: product literal") }
        if ($rxTripleDot.IsMatch($code)) { $guardErrors.Add("$name`: triple-dot ellipsis") }
        if ($rxFileWrite.IsMatch($code)) { $guardErrors.Add("$name`: direct file-write API") }
        if (($name -eq 'AgentChatModels.cs' -or $name -eq 'AgentChatMonitorService.cs') -and $rxChatWrite.IsMatch($code)) {
            $guardErrors.Add("$name`: mutating/delete/process API (read-only violation)")
        }
    }
    Assert-Check '1.4 pure-.NET static purity & safety guards (8 files)' ($guardErrors.Count -eq 0) ($guardErrors -join '; ')

    $viewErrors = New-Object 'System.Collections.Generic.List[string]'
    $xamlInTel = @([IO.Directory]::GetFiles($telemetryDir, '*.xaml'))
    if ($xamlInTel.Count -gt 0) {
        $viewErrors.Add("W2-xaml: $($xamlInTel.Count) .xaml file(s) found under Telemetry/")
    }

    . (Join-Path $PSScriptRoot '_pqshell-uikit-ref.ps1')
    $uikitSupport = Get-PqUiKitTestSupport -RepoRoot $root
    $glyphText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Host\PqKitGlyphs.cs'))
    $knownGlyphs = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($gm in [regex]::Matches($glyphText, '\["([^"]+)"\]\s*=')) {
        $null = $knownGlyphs.Add($gm.Groups[1].Value)
    }
    foreach ($kitGid in $uikitSupport.EmbeddedGlyphIds) {
        $null = $knownGlyphs.Add($kitGid)
    }

    $viewTextByName = @{}
    foreach ($vf in $viewFiles) {
        $name = [IO.Path]::GetFileName($vf)
        $raw = [IO.File]::ReadAllText($vf)
        $viewTextByName[$name] = $raw
        $code = Remove-CsComments $raw
        if ($rxW2Control.IsMatch($code)) { $viewErrors.Add("$name`: W2-control violation") }
        if ($rxW2Template.IsMatch($code)) { $viewErrors.Add("$name`: W2-template violation") }
        if ($rxW2KitStyle.IsMatch($code)) { $viewErrors.Add("$name`: W2-kit-style violation") }
        if ($rxW2WinSub.IsMatch($code)) { $viewErrors.Add("$name`: W2-window-subclass violation") }
        if ($rxColor.IsMatch($code)) { $viewErrors.Add("$name`: W3-colour/hex violation") }
        if ($rxW8WinForms.IsMatch($code)) { $viewErrors.Add("$name`: W8-winforms violation") }
        if ($rxNetwork.IsMatch($code)) { $viewErrors.Add("$name`: network API (invariant 11)") }
        if ($rxProduct.IsMatch($code)) { $viewErrors.Add("$name`: product literal") }
        if ($rxTripleDot.IsMatch($code)) { $viewErrors.Add("$name`: triple-dot ellipsis") }
        if ($rxFileWrite.IsMatch($code)) { $viewErrors.Add("$name`: direct file-write/delete API") }
        if (-not $code.Contains('RichSurfacePaletteResolver')) { $viewErrors.Add("$name`: missing RichSurfacePaletteResolver") }
        if (-not $code.Contains('AutomationProperties.SetName')) { $viewErrors.Add("$name`: missing AutomationProperties.SetName") }
        if (-not $code.Contains('AutomationProperties.SetAutomationId')) { $viewErrors.Add("$name`: missing AutomationProperties.SetAutomationId") }
        if ($name -eq 'AgentChatStreamView.cs' -and $rxChatWrite.IsMatch($code)) {
            $viewErrors.Add("$name`: mutating/delete/process API (read-only violation)")
        }
        foreach ($gm in [regex]::Matches($code, '(?:Glyph\s*=\s*"([^"]+)"|BuildTabCommand\("[^"]+",\s*"[^"]+",\s*"([^"]+)")')) {
            $gid = if ($gm.Groups[1].Success) { $gm.Groups[1].Value } else { $gm.Groups[2].Value }
            if (-not $knownGlyphs.Contains($gid)) {
                $viewErrors.Add("$name`: unknown glyph '$gid'")
            }
        }
    }

    # Contract-specific view tokens (Section 0 of CANONR-1057)
    if ($viewTextByName['TelemetryTrendsView.cs'] -notmatch 'TelemetryChartHost' -or
        $viewTextByName['TelemetryTrendsView.cs'] -notmatch 'List-price estimate' -or
        $viewTextByName['TelemetryTrendsView.cs'] -notmatch 'Unknown' -or
        $viewTextByName['TelemetryTrendsView.cs'] -notmatch 'Export Web Report\.\.') {
        $viewErrors.Add('TelemetryTrendsView.cs: missing required chart/disclaimer/unknown/export contract')
    }
    if ($viewTextByName['TelemetryCompareView.cs'] -notmatch 'NO EVIDENCE' -or
        $viewTextByName['TelemetryCompareView.cs'] -notmatch 'Passes \(n\)' -or
        $viewTextByName['TelemetryCompareView.cs'] -notmatch 'Est\. cost \(List-price\)') {
        $viewErrors.Add('TelemetryCompareView.cs: missing required compare verdict/columns contract')
    }
    if ($viewTextByName['RouteBreakerBoardView.cs'] -notmatch 'Read-only replay' -or
        $viewTextByName['RouteBreakerBoardView.cs'] -match 'DisableBreaker|OverrideBreaker|ResetBreaker') {
        $viewErrors.Add('RouteBreakerBoardView.cs: missing read-only replay cue or exposes forbidden mutation')
    }
    if ($viewTextByName['CrossAuditAdoptionView.cs'] -notmatch 'Re-queue Audit' -or
        $viewTextByName['CrossAuditAdoptionView.cs'] -notmatch 'Cross-Model Audit:' -or
        $viewTextByName['CrossAuditAdoptionView.cs'] -notmatch 'Own-Program Adoption') {
        $viewErrors.Add('CrossAuditAdoptionView.cs: missing toggle/requeue/adoption contract')
    }
    if ($viewTextByName['AgentChatStreamView.cs'] -notmatch 'DESCRIPTIVE ONLY' -or
        $viewTextByName['AgentChatStreamView.cs'] -notmatch 'TrustNotice' -or
        $viewTextByName['AgentChatStreamView.cs'] -notmatch 'DispatcherTimer') {
        $viewErrors.Add('AgentChatStreamView.cs: missing persistent trust banner or live countdown timer')
    }
    if ($viewTextByName['TelemetryObservabilityView.cs'] -notmatch 'SetRecentPassesView' -or
        $viewTextByName['TelemetryObservabilityView.cs'] -notmatch 'Export Web Report\.\.' -or
        $viewTextByName['TelemetryObservabilityView.cs'] -notmatch 'Project Stats\.\.' -or
        $viewTextByName['TelemetryObservabilityView.cs'] -notmatch 'telemetry\.project-stats' -or
        $viewTextByName['TelemetryObservabilityView.cs'] -notmatch 'Collecting Stats\.\.' -or
        $viewTextByName['TelemetryObservabilityView.cs'] -notmatch 'Ctrl\+6') {
        $viewErrors.Add('TelemetryObservabilityView.cs: missing Recent Passes host, export, project-stats, or keyboard switcher')
    }
    Assert-Check '1.5 WPF views W2/W3/W8 + zero-xaml + zero-hex + zero-network + contract guards (6 files)' ($viewErrors.Count -eq 0) ($viewErrors -join '; ')

    # ---- 2: TelemetryRunStore caching, shared-read, incremental tail append, truncation ----
    $store = [PQShell.Modern.Telemetry.TelemetryRunStore]::new()
    $missingDir = Join-Path $scratch 'no-such-portfolio'
    $missingRes = $store.Load($missingDir)
    Assert-Check '2.1 missing portfolio dir returns empty' ($missingRes.Runs.Count -eq 0 -and $missingRes.FilesLoaded -eq 0)

    $pfDir = Join-Path $scratch 'portfolio'
    $null = [IO.Directory]::CreateDirectory($pfDir)
    $archivedPath = Join-Path $pfDir 'runs-2026-11.jsonl'
    $livePath = Join-Path $pfDir 'runs.jsonl'

    $rowArch = '{"run":"r0","pass":"p0","finishedAt":"2026-11-15T10:00:00+00:00","repo":"alpha","id":"T-0","agent":"claude","model":"m1","complexity":"25","moved":true,"outcome":"ok","seconds":120,"canon":"c1","plugin":"v1"}'
    Write-Utf8 $archivedPath ("$rowArch`n`nnot-json`n")

    $rowLive1 = '{"run":"r1","pass":"p1","finishedAt":"2026-12-24T10:00:00+00:00","repo":"alpha","id":"T-1","agent":"claude","model":"m1","complexity":"35 pinned - fast","moved":true,"outcome":"ok","seconds":90,"minutes":1.5,"canon":"c1","plugin":"v1","usage":{"input":100,"output":50,"cacheRead":10,"cacheWrite":5,"complete":true},"costUsd":0.25}'
    $rowLive2 = '{"run":"r1","pass":"p2","finishedAt":"2026-12-24T12:00:00+00:00","repo":"beta","id":"T-2","agent":"gemini","model":"m2","complexity":"medium","moved":false,"outcome":"no-progress","seconds":180,"canon":"c1","plugin":"v1"}'

    # Keep writer open with shared read/write/delete to verify non-locking reads.
    $writer = [IO.FileStream]::new(
        $livePath,
        [IO.FileMode]::Create,
        [IO.FileAccess]::Write,
        ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    )
    try {
        $enc = [Text.UTF8Encoding]::new($false)
        $initBytes = $enc.GetBytes("$rowLive1`n{broken`n$rowLive2") # intentional trailing unterminated JSON line
        $writer.Write($initBytes, 0, $initBytes.Length)
        $writer.Flush()

        $load1 = $store.Load($pfDir)
        Assert-Check '2.2 archived+live ordering, shared-read, malformed skip, default minutes' (
            $load1.FilesLoaded -eq 2 -and
            $load1.Runs.Count -eq 3 -and
            $load1.Runs[0].Id -eq 'T-0' -and
            $load1.Runs[1].Id -eq 'T-1' -and
            $load1.Runs[2].Id -eq 'T-2' -and
            $load1.Runs[0].Minutes -eq 2.0 -and
            $load1.Runs[2].Minutes -eq 3.0 -and
            $load1.MalformedLinesSkipped -eq 2 -and
            $load1.FullReads -eq 2 -and
            $load1.IncrementalTailReads -eq 0
        ) "count=$($load1.Runs.Count) mal=$($load1.MalformedLinesSkipped) full=$($load1.FullReads)"

        $load2 = $store.Load($pfDir)
        Assert-Check '2.3 exact stamp cache hit (zero reads)' (
            $load2.Runs.Count -eq 3 -and
            $load2.CacheHits -eq 2 -and
            $load2.FullReads -eq 0 -and
            $load2.IncrementalTailReads -eq 0 -and
            $load2.MalformedLinesSkipped -eq 2
        ) "hits=$($load2.CacheHits) full=$($load2.FullReads) tail=$($load2.IncrementalTailReads)"

        # Complete trailing unterminated line and append another line
        $rowLive3 = '{"run":"r1","pass":"p3","finishedAt":"2026-12-25T09:00:00+00:00","repo":"beta","id":"T-3","agent":"gemini","model":"m2","complexity":"hard","moved":true,"outcome":"ok","seconds":60,"minutes":1.0,"canon":"c2","plugin":"v2"}'
        $appendBytes = $enc.GetBytes("`n$rowLive3`n")
        $writer.Write($appendBytes, 0, $appendBytes.Length)
        $writer.Flush()

        $load3 = $store.Load($pfDir)
        Assert-Check '2.4 incremental byte-offset tail append without duplicate' (
            $load3.Runs.Count -eq 4 -and
            $load3.Runs[2].Id -eq 'T-2' -and
            $load3.Runs[3].Id -eq 'T-3' -and
            $load3.CacheHits -eq 1 -and
            $load3.IncrementalTailReads -eq 1 -and
            $load3.FullReads -eq 0
        ) "count=$($load3.Runs.Count) hits=$($load3.CacheHits) tail=$($load3.IncrementalTailReads) full=$($load3.FullReads)"

        # Truncate and rewrite live file -> fallback to full read
        $writer.SetLength(0)
        $writer.Seek(0, [IO.SeekOrigin]::Begin) | Out-Null
        $rowNew = '{"run":"r2","pass":"pn","finishedAt":"2026-12-25T11:00:00+00:00","repo":"gamma","id":"T-NEW","agent":"codex","model":"mx","complexity":"45","moved":true,"outcome":"ok","seconds":30}'
        $newBytes = $enc.GetBytes("$rowNew`n")
        $writer.Write($newBytes, 0, $newBytes.Length)
        $writer.Flush()

        $load4 = $store.Load($pfDir)
        Assert-Check '2.5 truncation triggers full-read fallback' (
            $load4.Runs.Count -eq 2 -and
            $load4.Runs[1].Id -eq 'T-NEW' -and
            $load4.FullReads -eq 1 -and
            $load4.IncrementalTailReads -eq 0 -and
            $load4.CacheHits -eq 1
        ) "count=$($load4.Runs.Count) full=$($load4.FullReads) tail=$($load4.IncrementalTailReads)"
    }
    finally {
        $writer.Dispose()
    }

    # Check BOM handling (via C# ReadOnlySpan<byte> helper) and malformed trailing tokens
    $bomId = ''
    [byte[]]$bomBytes = [Text.UTF8Encoding]::new($true).GetPreamble() + [Text.UTF8Encoding]::new($false).GetBytes($rowLive1)
    $bomOk = [PQShell.Modern.Telemetry.Bench.TelemetryBenchRunner]::TestBomSpanParse($bomBytes, [ref]$bomId)
    $trailBad = $null
    $trailBadOk = [PQShell.Modern.Telemetry.TelemetryRunStore]::TryParseRunLine("$rowLive1 trailing", [ref]$trailBad)
    $arrBad = $null
    $arrBadOk = [PQShell.Modern.Telemetry.TelemetryRunStore]::TryParseRunLine('[1,2,3]', [ref]$arrBad)
    Assert-Check '2.6 TryParseRunLine BOM accepted, trailing junk and JSON array rejected' ($bomOk -and $bomId -eq 'T-1' -and -not $trailBadOk -and -not $arrBadOk) "bomOk=$bomOk bomId=$bomId trailBadOk=$trailBadOk arrBadOk=$arrBadOk"

    $store.ClearCache()
    $afterClear = $store.Load($pfDir)
    Assert-Check '2.7 ClearCache forces fresh full reads' ($afterClear.FullReads -eq 2 -and $afterClear.CacheHits -eq 0)

    # ---- 3: Time windows (Last7Days default), filters, daily buckets, chart controller wiring ----
    $now = [DateTimeOffset]::Parse('2026-12-25T12:00:00+00:00', [Globalization.CultureInfo]::InvariantCulture)
    $engine = [PQShell.Modern.Telemetry.TelemetryAnalyticsEngine]::new([Func[DateTimeOffset]]{ return $now })

    Assert-Check '3.1 TelemetryFilter.Default window is Last7Days' (
        [PQShell.Modern.Telemetry.TelemetryFilter]::Default.Window -eq [PQShell.Modern.Telemetry.TelemetryTimeWindow]::Last7Days -and
        [PQShell.Modern.Telemetry.TelemetryFilter]::ToWindowToken([PQShell.Modern.Telemetry.TelemetryTimeWindow]::Last24Hours) -eq '24h' -and
        [PQShell.Modern.Telemetry.TelemetryFilter]::ParseWindowToken('30d') -eq [PQShell.Modern.Telemetry.TelemetryTimeWindow]::Last30Days
    )

    $winRows = New-Object 'System.Collections.Generic.List[PQShell.Modern.Telemetry.TelemetryRunRecord]'
    $mkRow = {
        param([string]$At, [string]$Repo, [string]$Agent, [string]$Model, [string]$Outcome, [bool]$Moved, [double]$Minutes, $Usage, $Cost, [string]$PassKind = '', [string]$Canon = 'c1', [string]$Plugin = 'p1', [string]$Cx = '30')
        $dto = [DateTimeOffset]::Parse($At, [Globalization.CultureInfo]::InvariantCulture)
        return [PQShell.Modern.Telemetry.TelemetryRunRecord]@{
            FinishedAt = $dto; HasFinishedAt = $true; FinishedAtRaw = $At
            Repo = $Repo; Agent = $Agent; Model = $Model; Outcome = $Outcome; Moved = $Moved
            Minutes = $Minutes; Seconds = $Minutes * 60.0; Usage = $Usage; CostUsd = $Cost
            PassKind = $PassKind; Canon = $Canon; Plugin = $Plugin
            ComplexityRaw = $Cx; ComplexityGrade = [PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade($Cx)
        }
    }

    $uFull = [PQShell.Modern.Telemetry.TelemetryUsageTokens]@{ Input = 1000; Output = 250; CacheRead = 50; CacheWrite = 10; Complete = $true }
    $winRows.Add((& $mkRow '2026-12-25T10:00:00+00:00' 'alpha' 'claude' 'sonnet' 'ok' $true 2.0 $uFull 0.25))
    $winRows.Add((& $mkRow '2026-12-25T08:00:00+00:00' 'beta' 'gemini' 'neon' 'limit-hit' $false 4.0 $uFull 0.0))
    $winRows.Add((& $mkRow '2026-12-23T09:00:00+00:00' 'alpha' 'gemini' 'neon' 'no-progress' $false 6.0 $uFull $null))
    $winRows.Add((& $mkRow '2026-12-22T09:00:00+00:00' 'alpha' 'claude' 'sonnet' 'child-failed' $false 8.0 $null 0.50))
    $winRows.Add((& $mkRow '2026-12-21T09:00:00+00:00' 'beta' 'codex' 'terra' 'self-yield' $false 10.0 $null $null))
    $winRows.Add((& $mkRow '2026-12-10T09:00:00+00:00' 'alpha' 'claude' 'sonnet' 'ok' $true 12.0 $uFull -0.10))
    $winRows.Add((& $mkRow '2026-11-01T09:00:00+00:00' 'gamma' 'mistral' 'vibe' 'ok' $true 14.0 $uFull 1.25))

    $t24 = $engine.ComputeTrends($winRows, [PQShell.Modern.Telemetry.TelemetryFilter]@{ Window = [PQShell.Modern.Telemetry.TelemetryTimeWindow]::Last24Hours }, $now)
    $t7 = $engine.ComputeTrends($winRows, [PQShell.Modern.Telemetry.TelemetryFilter]::Default, $now)
    $t30 = $engine.ComputeTrends($winRows, [PQShell.Modern.Telemetry.TelemetryFilter]@{ Window = [PQShell.Modern.Telemetry.TelemetryTimeWindow]::Last30Days }, $now)
    $tAll = $engine.ComputeTrends($winRows, [PQShell.Modern.Telemetry.TelemetryFilter]@{ Window = [PQShell.Modern.Telemetry.TelemetryTimeWindow]::AllTime }, $now)

    Assert-Check '3.2 window counts (24h=2, 7d=5, 30d=6, All=7)' (
        $t24.TotalPasses -eq 2 -and $t7.TotalPasses -eq 5 -and $t30.TotalPasses -eq 6 -and $tAll.TotalPasses -eq 7
    ) "24h=$($t24.TotalPasses) 7d=$($t7.TotalPasses) 30d=$($t30.TotalPasses) all=$($tAll.TotalPasses)"

    $tFiltered = $engine.ComputeTrends($winRows, [PQShell.Modern.Telemetry.TelemetryFilter]@{
        Window = [PQShell.Modern.Telemetry.TelemetryTimeWindow]::Last7Days
        RepoKey = 'alpha'
        ProviderKey = 'claude'
    }, $now)
    Assert-Check '3.3 repo+provider filter preserves AvailableRepos/Providers' (
        $tFiltered.TotalPasses -eq 2 -and
        $tFiltered.AvailableRepos.Count -eq 2 -and
        $tFiltered.AvailableProviders.Count -eq 3 -and
        $tFiltered.OkPasses -eq 1 -and
        $tFiltered.FailedPasses -eq 1
    )

    Assert-Check '3.4 daily buckets & duration stats' (
        $t7.DailyBuckets.Count -ge 4 -and
        $t7.NeutralPasses -eq 1 -and
        $t7.LimitHitPasses -eq 1 -and
        $t7.StalledPasses -eq 1 -and
        $t7.FailedPasses -eq 1 -and
        $t7.JudgedPasses -eq 4 -and
        $t7.OkSharePct -eq 25.0 -and
        $t7.MovedSharePct -eq 20.0 -and
        $t7.AverageDurationMinutes -eq 6.0 -and
        $t7.DurationP50Minutes -eq 6.0 -and
        $t7.DurationP90Minutes -eq 10.0
    )

    $chartCtrl = [PQShell.Modern.Surfaces.TelemetryChartSurfaceController]::new('tel-daily', 'Daily passes')
    $chartCtrl.SetSeries($t7.DailyPassSeries)
    $layout = $chartCtrl.ComputeLayout(640.0, 320.0)
    Assert-Check '3.5 TelemetrySeries feeds TelemetryChartSurfaceController' (
        $t7.DailyPassSeries.Count -eq 6 -and
        $t7.DailyDurationSeries.Count -eq 3 -and
        $t7.ProviderCostSeries.Count -eq 1 -and
        $layout.Points.Count -gt 0
    )

    # ---- 4: Honest Unknown cost tracking & List-price estimate disclaimer ----
    Assert-Check '4.1 cost integrity: priced/0.0 vs usage-only/cost-only/missing/negative' (
        $tAll.PricedPasses -eq 3 -and
        $tAll.UnknownCostPasses -eq 4 -and
        $tAll.TotalEstimatedCostUsd -eq 1.5 -and
        $tAll.CostDisclaimer -eq 'List-price estimate' -and
        @($tAll.ProviderCosts | Where-Object { $_.CostDisclaimer -ne 'List-price estimate' }).Count -eq 0
    ) "priced=$($tAll.PricedPasses) unknown=$($tAll.UnknownCostPasses) total=$($tAll.TotalEstimatedCostUsd)"

    # Verify cost-without-usage row specifically has HasPrice == false
    $costNoUsage = $winRows[3]
    $usageNoCost = $winRows[2]
    $explicitZero = $winRows[1]
    $negCost = $winRows[5]
    Assert-Check '4.2 HasPrice rules' (
        -not $costNoUsage.HasPrice -and
        -not $usageNoCost.HasPrice -and
        $explicitZero.HasPrice -and
        -not $negCost.HasPrice
    )

    # ---- 5: CompareRuns parity across all 6 dimensions & analysis.ps1 cross-check ----
    $cxOk = (
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('0')) -eq '0-35' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('35 pinned - note')) -eq '0-35' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('36')) -eq '36-50' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('50')) -eq '36-50' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('51')) -eq '51-70' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('70')) -eq '51-70' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('71')) -eq '71-100' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('100')) -eq '71-100' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('101')) -eq 'Unknown' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('light')) -eq '0-35' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('medium')) -eq '36-50' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('hard')) -eq '71-100' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('heavy')) -eq '71-100' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade("$([char]0x043B)$([char]0x0451)$([char]0x0433)$([char]0x043A)$([char]0x0438)$([char]0x0439)")) -eq '0-35' -and
        [PQShell.Modern.Telemetry.TelemetryComplexity]::GetBand([PQShell.Modern.Telemetry.TelemetryComplexity]::ParseGrade('gibberish')) -eq 'Unknown'
    )
    Assert-Check '5.1 complexity parsing & band bucketing' $cxOk

    # Build a deterministic comparison dataset exercising all 6 dimensions + neutral exclusions + small sample
    $cmpRows = New-Object 'System.Collections.Generic.List[PQShell.Modern.Telemetry.TelemetryRunRecord]'
    $psCmpRows = New-Object 'System.Collections.Generic.List[object]'
    $addPair = {
        param([string]$Canon, [string]$Plugin, [string]$Agent, [string]$Model, [string]$Repo, [string]$Cx, [string]$Outcome, [bool]$Moved, [double]$Minutes, [string]$PassKind = '')
        $cmpRows.Add((& $mkRow '2026-12-25T10:00:00+00:00' $Repo $Agent $Model $Outcome $Moved $Minutes $uFull 0.10 $PassKind $Canon $Plugin $Cx))
        $obj = [pscustomobject]@{
            finishedAt = '2026-12-25T10:00:00+00:00'; repo = $Repo; agent = $Agent; model = $Model
            canon = $Canon; plugin = $Plugin; complexity = $Cx; outcome = $Outcome; moved = $Moved
            minutes = $Minutes; passKind = $PassKind
        }
        $psCmpRows.Add($obj)
    }

    # Group c1: 5 judged (2 ok = 40.0%) + 3 neutral (self-yield, cross-audit-pass, passKind=cross-audit) -> n=8
    & $addPair 'c1' 'pl1' 'claude' 'm1' 'rA' '20' 'ok' $true 2.0
    & $addPair 'c1' 'pl1' 'claude' 'm1' 'rA' '25' 'ok' $true 4.0
    & $addPair 'c1' 'pl1' 'claude' 'm1' 'rA' '30' 'no-progress' $false 6.0
    & $addPair 'c1' 'pl1' 'claude' 'm1' 'rA' '35' 'child-failed' $false 8.0
    & $addPair 'c1' 'pl1' 'claude' 'm1' 'rA' '40' 'no-progress' $false 10.0
    & $addPair 'c1' 'pl1' 'claude' 'm1' 'rA' '45' 'self-yield' $false 1.0
    & $addPair 'c1' 'pl1' 'claude' 'm1' 'rA' '50' 'cross-audit-pass' $false 1.0
    & $addPair 'c1' 'pl1' 'claude' 'm1' 'rA' '60' 'ok' $false 1.0 'cross-audit'

    # Group c2: 5 judged (4 ok = 80.0%) + 1 neutral (cross-audit-bounce) -> n=6, delta = +40.0 -> Better
    & $addPair 'c2' 'pl2' 'gemini' 'm2' 'rB' '75' 'ok' $true 3.0
    & $addPair 'c2' 'pl2' 'gemini' 'm2' 'rB' '80' 'ok' $true 5.0
    & $addPair 'c2' 'pl2' 'gemini' 'm2' 'rB' '85' 'ok' $true 7.0
    & $addPair 'c2' 'pl2' 'gemini' 'm2' 'rB' '90' 'ok' $true 9.0
    & $addPair 'c2' 'pl2' 'gemini' 'm2' 'rB' '95' 'no-progress' $false 11.0
    & $addPair 'c2' 'pl2' 'gemini' 'm2' 'rB' 'bad' 'cross-audit-bounce' $false 2.0

    # Verify all 6 dimensions work and preserve first-seen order
    $dimsOk = $true
    foreach ($dim in @('Canon', 'Plugin', 'Agent', 'Model', 'ComplexityBand', 'Repo')) {
        $dEnum = [PQShell.Modern.Telemetry.TelemetryCompareDimension]$dim
        $res = $engine.CompareRuns($cmpRows, $dEnum, [PQShell.Modern.Telemetry.TelemetryFilter]::Default, $now)
        if ($res.Groups.Count -lt 2) { $dimsOk = $false }
    }
    Assert-Check '5.2 CompareRuns executes across all 6 dimensions' $dimsOk

    # Cross-check directly against analysis.ps1
    . (Join-Path $root 'tools\harness\portfolio\lib\paths.ps1')
    . (Join-Path $root 'tools\harness\portfolio\lib\analysis.ps1')

    $psStats = Get-PqRunStats -Runs $psCmpRows.ToArray()
    $netTrends = $engine.ComputeTrends($cmpRows, [PQShell.Modern.Telemetry.TelemetryFilter]::Default, $now)
    Assert-Check '5.3 exact Get-PqRunStats parity (n, ok, moved, neutral, shares, p50, p90)' (
        $netTrends.TotalPasses -eq $psStats.n -and
        $netTrends.OkPasses -eq $psStats.ok -and
        $netTrends.MovedPasses -eq $psStats.moved -and
        $netTrends.OkSharePct -eq $psStats.okShare -and
        $netTrends.MovedSharePct -eq $psStats.movedShare -and
        $netTrends.DurationP50Minutes -eq $psStats.minutesP50 -and
        $netTrends.DurationP90Minutes -eq $psStats.minutesP90
    ) "net=$($netTrends.OkSharePct)/$($netTrends.MovedSharePct) ps=$($psStats.okShare)/$($psStats.movedShare)"

    $psCmp = Compare-PqRuns -Runs $psCmpRows.ToArray() -By 'canon'
    $netCmp = $engine.CompareRuns($cmpRows, [PQShell.Modern.Telemetry.TelemetryCompareDimension]::Canon, [PQShell.Modern.Telemetry.TelemetryFilter]::Default, $now)
    Assert-Check '5.4 exact Compare-PqRuns parity (first-seen order, okShare, movedShare, p50, Better)' (
        $netCmp.Groups.Count -eq $psCmp.groups.Count -and
        $netCmp.Groups[0].Value -eq $psCmp.groups[0].value -and
        $netCmp.Groups[1].Value -eq $psCmp.groups[1].value -and
        $netCmp.Groups[0].OkSharePct -eq $psCmp.groups[0].okShare -and
        $netCmp.Groups[1].OkSharePct -eq $psCmp.groups[1].okShare -and
        $netCmp.Groups[0].MovedSharePct -eq $psCmp.groups[0].movedShare -and
        $netCmp.Groups[1].MovedSharePct -eq $psCmp.groups[1].movedShare -and
        $netCmp.Groups[0].MinutesP50 -eq $psCmp.groups[0].minutesP50 -and
        $netCmp.Groups[1].MinutesP50 -eq $psCmp.groups[1].minutesP50 -and
        $netCmp.FromValue -eq $psCmp.from -and
        $netCmp.ToValue -eq $psCmp.to -and
        $netCmp.VerdictLabel.ToLowerInvariant() -eq $psCmp.verdict -and
        $netCmp.Verdict -eq [PQShell.Modern.Telemetry.TelemetryCompareVerdict]::Better
    ) "net=$($netCmp.VerdictLabel)/$($netCmp.Groups[0].OkSharePct)->$($netCmp.Groups[1].OkSharePct) ps=$($psCmp.verdict)"

    # Small sample < 5 badge and verdict
    $smallRows = New-Object 'System.Collections.Generic.List[PQShell.Modern.Telemetry.TelemetryRunRecord]'
    for ($i = 0; $i -lt 5; $i++) { $smallRows.Add((& $mkRow '2026-12-25T10:00:00+00:00' 'r' 'a' 'm' 'ok' $true 1.0 $uFull 0.1 '' 'old')) }
    for ($i = 0; $i -lt 4; $i++) { $smallRows.Add((& $mkRow '2026-12-25T10:00:00+00:00' 'r' 'a' 'm' 'no-progress' $false 1.0 $uFull 0.1 '' 'new')) }
    $smallRes = $engine.CompareRuns($smallRows, [PQShell.Modern.Telemetry.TelemetryCompareDimension]::Canon, [PQShell.Modern.Telemetry.TelemetryFilter]::Default, $now)
    Assert-Check '5.5 small sample (n=4 < 5) yields No evidence (n < 5)' (
        $smallRes.Verdict -eq [PQShell.Modern.Telemetry.TelemetryCompareVerdict]::NoEvidence -and
        $smallRes.VerdictLabel -eq 'No evidence (n < 5)' -and
        $smallRes.Groups[1].EvidenceBadge -eq 'No evidence (n < 5)'
    )

    # +/-15 pp threshold edge checks (using 1000 rows per group for exact 0.1% precision)
    $mkThresholdRes = {
        param([int]$OkA, [int]$OkB)
        $list = New-Object 'System.Collections.Generic.List[PQShell.Modern.Telemetry.TelemetryRunRecord]'
        for ($i = 0; $i -lt 1000; $i++) {
            $list.Add([PQShell.Modern.Telemetry.TelemetryRunRecord]@{ FinishedAt = $now; HasFinishedAt = $true; Canon = 'A'; Outcome = $(if ($i -lt $OkA) { 'ok' } else { 'no-progress' }) })
        }
        for ($i = 0; $i -lt 1000; $i++) {
            $list.Add([PQShell.Modern.Telemetry.TelemetryRunRecord]@{ FinishedAt = $now; HasFinishedAt = $true; Canon = 'B'; Outcome = $(if ($i -lt $OkB) { 'ok' } else { 'no-progress' }) })
        }
        return $engine.CompareRuns($list, [PQShell.Modern.Telemetry.TelemetryCompareDimension]::Canon, [PQShell.Modern.Telemetry.TelemetryFilter]::Default, $now)
    }
    $rBetter15 = & $mkThresholdRes 500 650
    $rNone149 = & $mkThresholdRes 500 649
    $rWorse15 = & $mkThresholdRes 500 350
    $rNoneNeg149 = & $mkThresholdRes 500 351
    Assert-Check '5.6 +/-15.0 pp threshold (+15 Better, +14.9 NoEvidence, -15 Worse, -14.9 NoEvidence)' (
        $rBetter15.Verdict -eq [PQShell.Modern.Telemetry.TelemetryCompareVerdict]::Better -and
        $rNone149.Verdict -eq [PQShell.Modern.Telemetry.TelemetryCompareVerdict]::NoEvidence -and
        $rWorse15.Verdict -eq [PQShell.Modern.Telemetry.TelemetryCompareVerdict]::Worse -and
        $rNoneNeg149.Verdict -eq [PQShell.Modern.Telemetry.TelemetryCompareVerdict]::NoEvidence
    )

    # ---- 6: 20,000-row synthetic aggregation latency sanity check ----
    $bench = [PQShell.Modern.Telemetry.Bench.TelemetryBenchRunner]::Run(20000)
    Assert-Check '6.1 20,000-row ComputeTrends & CompareRuns each under 50 ms' (
        $bench.RowCount -eq 20000 -and
        $bench.TrendsPasses -eq 20000 -and
        $bench.CompareGroups -eq 3 -and
        $bench.TrendsMs -lt 50.0 -and
        $bench.CompareMs -lt 50.0
    ) ("trendsMs={0:N2} compareMs={1:N2}" -f $bench.TrendsMs, $bench.CompareMs)

    # ---- 7: RouteBreakerEngine parity, probe lifecycle, 7-day lookback, replay steps ----
    $origPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
    $env:SZA_PORTFOLIO_ROOT = $scratch
    try {
        . (Join-Path $root 'tools\harness\portfolio\lib\breaker.ps1')
        . (Join-Path $root 'tools\harness\portfolio\lib\health.ps1')
        . (Join-Path $root 'tools\harness\portfolio\lib\cross-audit.ps1')

        $cfgDir = Join-Path $scratch 'breaker-cfg'
        $null = [IO.Directory]::CreateDirectory($cfgDir)
        $reposJsonPath = Join-Path $cfgDir 'repos.json'
        $legacyCfgDir = Join-Path $scratch 'breaker-cfg-legacy'
        $null = [IO.Directory]::CreateDirectory($legacyCfgDir)
        $legacyJsonPath = Join-Path $legacyCfgDir 'registry.json'
        Write-Utf8 $legacyJsonPath '{"routeBreaker":{"enabled":true,"window":4,"noProgressShare":0.5,"holdHours":1,"selfYieldShare":7}}'

        $cfgWriter = [IO.FileStream]::new($reposJsonPath, [IO.FileMode]::Create, [IO.FileAccess]::Write, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $bBytes = [Text.UTF8Encoding]::new($false).GetBytes('{"routeBreaker":{"enabled":true,"window":4,"noProgressShare":0.5,"holdHours":1.5,"selfYieldShare":7}}')
            $cfgWriter.Write($bBytes, 0, $bBytes.Length)
            $cfgWriter.Flush()
            $loadedCfg = [PQShell.Modern.Telemetry.RouteBreakerSettings]::LoadFromPortfolio($cfgDir)
        }
        finally {
            $cfgWriter.Dispose()
        }
        $legacyCfg = [PQShell.Modern.Telemetry.RouteBreakerSettings]::LoadFromPortfolio($legacyCfgDir)
        $defCfg = [PQShell.Modern.Telemetry.RouteBreakerSettings]::Default
        $psCfg = Get-PqBreakerSettings ([pscustomobject]@{ routeBreaker = [pscustomobject]@{ window = 4; noProgressShare = 0.5; holdHours = 1.5; selfYieldShare = 7 } })
        Assert-Check '7.1 RouteBreakerSettings defaults, repos.json/registry.json fallback, shared read & parity' (
            $defCfg.Enabled -and $defCfg.Window -eq 20 -and $defCfg.NoProgressShare -eq 0.35 -and $defCfg.SelfYieldShare -eq 0.5 -and $defCfg.HoldHours -eq 6.0 -and
            $loadedCfg.Window -eq $psCfg.window -and $loadedCfg.NoProgressShare -eq $psCfg.noProgressShare -and $loadedCfg.HoldHours -eq $psCfg.holdHours -and $loadedCfg.SelfYieldShare -eq $psCfg.selfYieldShare -and
            $legacyCfg.Window -eq 4 -and $legacyCfg.SelfYieldShare -eq 0.5
        ) "loaded=$($loadedCfg.Window)/$($loadedCfg.NoProgressShare)/$($loadedCfg.HoldHours)/$($loadedCfg.SelfYieldShare)"

        $bt0 = [DateTimeOffset]::Parse('2026-12-20T10:00:00+00:00', [Globalization.CultureInfo]::InvariantCulture)
        $mkBrSeq = {
            param([string[]]$Outcomes, [DateTimeOffset]$End, [string]$Agent = 'codex', [string]$Model = 'luna', [string]$Repo = 'alpha')
            $list = New-Object 'System.Collections.Generic.List[PQShell.Modern.Telemetry.TelemetryRunRecord]'
            for ($i = 0; $i -lt $Outcomes.Count; $i++) {
                $at = $End.AddMinutes($i + 1 - $Outcomes.Count)
                $list.Add([PQShell.Modern.Telemetry.TelemetryRunRecord]@{
                    FinishedAt = $at; HasFinishedAt = $true; FinishedAtRaw = $at.ToString('o')
                    Repo = $Repo; Id = "B-$i"; Pass = "bp-$i"; Agent = $Agent; Model = $Model
                    Outcome = $Outcomes[$i]; Seconds = 30.0; Minutes = 0.5
                })
            }
            return ,$list
        }

        $bEngine = [PQShell.Modern.Telemetry.RouteBreakerEngine]::new([Func[DateTimeOffset]]{ return $bt0 })
        $rNp7 = $bEngine.Replay((& $mkBrSeq (@('ok') * 13 + @('no-progress') * 6 + @('no-progress-or-claim-lost')) $bt0), $defCfg, $bt0, $false, $null, $null)
        $rNp6 = $bEngine.Replay((& $mkBrSeq (@('ok') * 14 + @('no-progress') * 6) $bt0), $defCfg, $bt0, $false, $null, $null)
        $rNp19 = $bEngine.Replay((& $mkBrSeq (@('no-progress') * 19) $bt0), $defCfg, $bt0, $false, $null, $null)
        $rSy10 = $bEngine.Replay((& $mkBrSeq (@('ok') * 10 + @('self-yield') * 10) $bt0), $defCfg, $bt0, $false, $null, $null)
        $rSy9 = $bEngine.Replay((& $mkBrSeq (@('ok') * 11 + @('self-yield') * 9) $bt0), $defCfg, $bt0, $false, $null, $null)
        $unjudged = @('limit-hit', 'ceiling-hit', 'provider-error', 'killed', 'timeout', 'orphaned') * 5
        $rUnj = $bEngine.Replay((& $mkBrSeq $unjudged $bt0), $defCfg, $bt0, $false, $null, $null)
        Assert-Check '7.2 trip thresholds (no-progress 7/20 incl. claim-lost, self-yield 10/20, unjudged ignored)' (
            $rNp7.Trips.Count -eq 1 -and $rNp7.Trips[0].Why -eq 'no-progress 7 of 20' -and $rNp7.Trips[0].Until -eq $bt0.AddHours(6) -and
            $rNp6.Trips.Count -eq 0 -and $rNp19.Trips.Count -eq 0 -and
            $rSy10.Trips.Count -eq 1 -and $rSy10.Trips[0].Why -eq 'self-yield 10 of 20' -and $rSy9.Trips.Count -eq 0 -and
            $rUnj.Trips.Count -eq 0
        ) "np7=$($rNp7.Trips.Count) sy10=$($rSy10.Trips.Count) unj=$($rUnj.Trips.Count)"

        $tripBase = New-Object 'System.Collections.Generic.List[PQShell.Modern.Telemetry.TelemetryRunRecord]'
        $tripBase.AddRange((& $mkBrSeq (@('no-progress') * 20) $bt0))
        $goodSeq = New-Object 'System.Collections.Generic.List[PQShell.Modern.Telemetry.TelemetryRunRecord]'
        $goodSeq.AddRange($tripBase)
        $goodSeq.AddRange((& $mkBrSeq @('ok') $bt0.AddHours(7)))
        $goodSeq.AddRange((& $mkBrSeq (@('no-progress') * 6) $bt0.AddHours(8)))
        $rGood = $bEngine.Replay($goodSeq, $defCfg, $bt0.AddHours(9), $false, $null, $null)

        $badSeq = New-Object 'System.Collections.Generic.List[PQShell.Modern.Telemetry.TelemetryRunRecord]'
        $badSeq.AddRange($tripBase)
        $badSeq.AddRange((& $mkBrSeq @('no-progress') $bt0.AddHours(7)))
        $rBad = $bEngine.Replay($badSeq, $defCfg, $bt0.AddHours(8), $false, $null, $null)
        $rNoProbe = $bEngine.Replay($badSeq, $defCfg, $bt0.AddHours(8), $true, $null, $null)

        $heldSeq = New-Object 'System.Collections.Generic.List[PQShell.Modern.Telemetry.TelemetryRunRecord]'
        $heldSeq.AddRange($tripBase)
        $heldSeq.AddRange((& $mkBrSeq @('ok', 'ok') $bt0.AddHours(1)))
        $rHeld = $bEngine.Replay($heldSeq, $defCfg, $bt0.AddHours(2), $false, $null, $null)
        $rProbing = $bEngine.Replay($tripBase, $defCfg, $bt0.AddHours(7), $false, $null, $null)

        Assert-Check '7.3 probe reopen/re-trip/-NoProbe, Tripped/Probing/Open states & held passes/minutes' (
            $rGood.Trips.Count -eq 1 -and $rGood.RoutesByKey['codex|luna'].Status -eq [PQShell.Modern.Telemetry.RouteBreakerStatus]::Open -and
            $rBad.Trips.Count -eq 2 -and $rBad.Trips[1].Why -eq 'probe no-progress' -and $rBad.Trips[1].Until -eq $bt0.AddHours(13) -and
            $rNoProbe.Trips.Count -eq 1 -and
            $rHeld.RoutesByKey['codex|luna'].Status -eq [PQShell.Modern.Telemetry.RouteBreakerStatus]::Tripped -and
            $rHeld.HeldPasses -eq 2 -and $rHeld.HeldMinutes -eq 1 -and
            $rProbing.RoutesByKey['codex|luna'].Status -eq [PQShell.Modern.Telemetry.RouteBreakerStatus]::Probing
        ) "good=$($rGood.Trips.Count) bad=$($rBad.Trips.Count) noProbe=$($rNoProbe.Trips.Count) held=$($rHeld.HeldPasses)/$($rHeld.HeldMinutes)"

        # Direct cross-check against breaker.ps1 over multi-route rows (chronological for breaker.ps1,
        # reversed for RouteBreakerEngine to also verify chronological sorting of out-of-order inputs;
        # breaker.ps1 has a separate out-of-order Array::Sort coercion bug).
        $multiNet = New-Object 'System.Collections.Generic.List[PQShell.Modern.Telemetry.TelemetryRunRecord]'
        $multiNet.AddRange((& $mkBrSeq @('ok', 'no-progress', 'no-progress', 'self-yield') $bt0.AddMinutes(10) 'codex' 'luna'))
        $multiNet.AddRange((& $mkBrSeq @('ok', 'ok', 'self-yield', 'self-yield') $bt0.AddMinutes(12) 'claude' 'sonnet'))
        $multiNet.AddRange((& $mkBrSeq @('ok') $bt0.AddMinutes(40) 'codex' 'luna'))
        $multiNet.AddRange((& $mkBrSeq @('no-progress') $bt0.AddHours(2) 'codex' 'luna'))
        $multiNetSorted = @($multiNet | Sort-Object FinishedAt)
        $multiNetRev = New-Object 'System.Collections.Generic.List[PQShell.Modern.Telemetry.TelemetryRunRecord]'
        for ($i = $multiNetSorted.Count - 1; $i -ge 0; $i--) { $multiNetRev.Add($multiNetSorted[$i]) }
        $psMulti = @($multiNetSorted | ForEach-Object {
            [pscustomobject]@{
                agent = $_.Agent; model = $_.Model; outcome = $_.Outcome; seconds = $_.Seconds; minutes = $_.Minutes
                finishedAt = $_.FinishedAt.ToString('yyyy-MM-ddTHH:mm:ss')
            }
        })
        $smallBrCfg = [PQShell.Modern.Telemetry.RouteBreakerSettings]@{ Window = 4; NoProgressShare = 0.5; SelfYieldShare = 0.5; HoldHours = 1.0 }
        $psSmallCfg = Get-PqBreakerSettings ([pscustomobject]@{ routeBreaker = [pscustomobject]@{ window = 4; noProgressShare = 0.5; selfYieldShare = 0.5; holdHours = 1.0 } })
        $psReplay = Invoke-PqBreakerReplay -Rows $psMulti -Settings $psSmallCfg
        $netReplay = $bEngine.Replay($multiNetRev, $smallBrCfg, $bt0.AddHours(3), $false, $null, $null)
        Assert-Check '7.4 direct breaker.ps1 parity (multi-route trips, held, heldMinutes & out-of-order sort)' (
            $netReplay.Trips.Count -eq $psReplay.trips.Count -and
            $netReplay.HeldPasses -eq $psReplay.held -and
            $netReplay.HeldMinutes -eq $psReplay.heldMinutes -and
            $netReplay.Trips[0].RouteKey -eq "$($psReplay.trips[0].agent)|$($psReplay.trips[0].model)" -and
            $netReplay.Trips[0].Why -eq $psReplay.trips[0].why -and
            $netReplay.Trips[1].Why -eq $psReplay.trips[1].why -and
            $netReplay.Trips[2].Why -eq $psReplay.trips[2].why
        ) "netTrips=$($netReplay.Trips.Count)/$($netReplay.HeldPasses) psTrips=$($psReplay.trips.Count)/$($psReplay.held)"

        # EvaluateLive 7-day lookback & enabled=false
        $oldRows = New-Object 'System.Collections.Generic.List[PQShell.Modern.Telemetry.TelemetryRunRecord]'
        $oldRows.AddRange((& $mkBrSeq (@('no-progress') * 20) $bt0.AddDays(-8)))
        $oldRows.AddRange((& $mkBrSeq @('ok') $bt0.AddDays(-1)))
        $liveLookback = $bEngine.EvaluateLive($oldRows, $defCfg, $bt0)
        $disabledCfg = [PQShell.Modern.Telemetry.RouteBreakerSettings]@{ Enabled = $false }
        $liveDisabled = $bEngine.EvaluateLive($tripBase, $disabledCfg, $bt0)
        Assert-Check '7.5 EvaluateLive 7-day lookback cutoff and enabled=false' (
            $liveLookback.Trips.Count -eq 0 -and
            $liveLookback.RoutesByKey['codex|luna'].Status -eq [PQShell.Modern.Telemetry.RouteBreakerStatus]::Open -and
            -not $liveDisabled.BreakerEnabled -and
            $liveDisabled.Trips.Count -eq 0 -and
            $liveDisabled.StepCount -eq 0 -and
            $liveDisabled.RoutesByKey['codex|luna'].Status -eq [PQShell.Modern.Telemetry.RouteBreakerStatus]::Open
        )

        # Replay slider step indexing & pre-clear window shares
        $tripStep = $rNp7.GetStep(19)
        $clampedLow = $rNp7.GetStep(-5)
        $clampedHigh = $rNp7.GetStep(999)
        $outRef = $null
        $tryMiss = $rNp7.TryGetStep(999, [ref]$outRef)
        Assert-Check '7.6 replay slider step indexing, clamping, pre-clear shares & route snapshot' (
            $rNp7.StepCount -eq 20 -and
            $null -ne $tripStep -and
            $tripStep.Action -eq [PQShell.Modern.Telemetry.RouteBreakerStepAction]::Tripped -and
            $tripStep.WindowCount -eq 20 -and
            $tripStep.NoProgressCount -eq 7 -and
            [Math]::Abs($tripStep.NoProgressShare - 0.35) -lt 0.0001 -and
            $tripStep.Why -eq 'no-progress 7 of 20' -and
            $tripStep.RouteStatesAtStep.Count -eq 1 -and
            $tripStep.RouteStatesAtStep[0].Status -eq [PQShell.Modern.Telemetry.RouteBreakerStatus]::Tripped -and
            $clampedLow.StepIndex -eq 0 -and
            $clampedHigh.StepIndex -eq 19 -and
            -not $tryMiss
        )

        # Zero disable/override/reset methods on RouteBreakerEngine
        $badMethods = @([PQShell.Modern.Telemetry.RouteBreakerEngine].GetMethods([Reflection.BindingFlags]'Public,Instance,Static') |
            Where-Object { $_.Name -match '(?i)disable|override|reset|clear|force|bypass|write|save|delete' })
        Assert-Check '7.7 RouteBreakerEngine exposes zero disable/override/reset methods' ($badMethods.Count -eq 0) (($badMethods | ForEach-Object { $_.Name }) -join ',')

        # ---- 8: CrossAuditAdoptionService ----
        $caDir = Join-Path $scratch 'cross-audit-pf'
        $caRunDir = Join-Path $caDir 'run'
        $null = [IO.Directory]::CreateDirectory($caRunDir)
        $caReposPath = Join-Path $caDir 'repos.json'
        $caJsonPath = Join-Path $caRunDir 'cross-audit.json'
        $adoptJsonPath = Join-Path $caDir 'own-programs-adoption.json'

        $caReposText = '{"schemaVersion":"1.0","crossModelAudit":{"enabled":true,"minGrade":40,"auditCheckFreeImplemented":false,"allowSameProviderStronger":true,"allowMetered":false,"maxBounces":3},"repos":[{"key":"alpha","path":"C:/work/AlphaProj"},{"key":"beta","path":"C:/work/beta-repo"}]}'
        Write-Utf8 $caReposPath $caReposText

        $caStateText = @'
{
  "schemaVersion": "1.0",
  "entries": {
    "alpha:T-1": { "repo": "alpha", "id": "T-1", "status": "pending", "trigger": "grade", "grade": 55, "statusAtClose": "Implemented", "implementerAgent": "claude", "implementerModel": "sonnet", "bounces": 0, "auditAttempts": 0, "queuedAt": "2026-12-25T10:00:00Z", "updatedAt": "2026-12-25T10:00:00Z" },
    "beta:T-2": { "repo": "beta", "id": "T-2", "status": "skipped", "trigger": "both", "grade": 60, "statusAtClose": "Implemented", "implementerAgent": "codex", "implementerModel": "luna", "bounces": 1, "auditAttempts": 1, "skipReason": "noQualifyingReviewer", "queuedAt": "2026-12-25T09:00:00Z", "updatedAt": "2026-12-25T11:00:00Z" },
    "alpha:T-3": { "repo": "alpha", "id": "T-3", "status": "capped", "trigger": "grade", "grade": 70, "statusAtClose": "Implemented", "implementerAgent": "gemini", "implementerModel": "neon", "bounces": 3, "auditAttempts": 3, "queuedAt": "2026-12-25T08:00:00Z", "updatedAt": "2026-12-25T12:00:00Z" },
    "alpha:T-4": { "repo": "alpha", "id": "T-4", "status": "passed", "trigger": "grade", "grade": 50, "statusAtClose": "Verified", "implementerAgent": "claude", "implementerModel": "sonnet", "reviewerAgent": "codex", "reviewerModel": "terra", "bounces": 0, "auditAttempts": 1, "queuedAt": "2026-12-25T07:00:00Z", "updatedAt": "2026-12-25T13:00:00Z" },
    "beta:T-5": { "repo": "beta", "id": "T-5", "status": "bounced", "trigger": "checkFreeImplemented", "grade": 35, "statusAtClose": "Implemented", "implementerAgent": "codex", "implementerModel": "luna", "reviewerAgent": "claude", "reviewerModel": "sonnet", "bounces": 1, "auditAttempts": 1, "queuedAt": "2026-12-25T06:00:00Z", "updatedAt": "2026-12-25T14:00:00Z" }
  }
}
'@
        $caWriter = [IO.FileStream]::new($caJsonPath, [IO.FileMode]::Create, [IO.FileAccess]::Write, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        $fakeDs = [PQShell.Modern.Telemetry.Bench.FakePortfolioDataService]::new()
        $fakeDs.PortfolioRoot = $caDir
        $caSvc = [PQShell.Modern.Telemetry.CrossAuditAdoptionService]::new($fakeDs)
        try {
            $caBytes = [Text.UTF8Encoding]::new($false).GetBytes($caStateText)
            $caWriter.Write($caBytes, 0, $caBytes.Length)
            $caWriter.Flush()
            $caSnap = $caSvc.ReadCrossAuditSnapshot($caDir)
        }
        finally {
            $caWriter.Dispose()
        }

        $missingCaDir = Join-Path $scratch 'ca-missing'
        $caMissingSnap = $caSvc.ReadCrossAuditSnapshot($missingCaDir)
        $caCorruptDir = Join-Path $scratch 'ca-corrupt'
        $null = [IO.Directory]::CreateDirectory((Join-Path $caCorruptDir 'run'))
        Write-Utf8 (Join-Path $caCorruptDir 'run\cross-audit.json') '{not-json'
        $caCorruptSnap = $caSvc.ReadCrossAuditSnapshot($caCorruptDir)

        Assert-Check '8.1 ReadCrossAuditSnapshot schema 1.0, config, shared-read & missing/corrupt fallback' (
            $caSnap.Present -and
            $caSnap.SchemaVersion -eq '1.0' -and
            $caSnap.Config.Enabled -and $caSnap.Config.MinGrade -eq 40 -and (-not $caSnap.Config.AuditCheckFreeImplemented) -and $caSnap.Config.MaxBounces -eq 3 -and
            $caSnap.PendingCount -eq 1 -and $caSnap.SkippedCount -eq 1 -and $caSnap.SkippedNoReviewerCount -eq 1 -and
            $caSnap.CappedCount -eq 1 -and $caSnap.PassedCount -eq 1 -and $caSnap.BouncedCount -eq 1 -and $caSnap.TotalCount -eq 5 -and
            (-not $caMissingSnap.Present) -and [string]::IsNullOrEmpty($caMissingSnap.Error) -and
            (-not $caCorruptSnap.Present) -and (-not [string]::IsNullOrEmpty($caCorruptSnap.Error))
        ) "present=$($caSnap.Present) total=$($caSnap.TotalCount) skipNoRev=$($caSnap.SkippedNoReviewerCount)"

        $psCaSum = Get-PqCrossAuditSummary -Path $caJsonPath
        $psCaDoc = ConvertFrom-Json -InputObject $caReposText -DateKind String
        $psCaCfg = Get-PqCrossAuditConfig -Registry $psCaDoc
        Assert-Check '8.2 direct cross-audit.ps1 & Get-PqCrossAuditConfig parity' (
            $caSnap.PendingCount -eq $psCaSum.pending -and
            $caSnap.SkippedCount -eq $psCaSum.skipped -and
            $caSnap.SkippedNoReviewerCount -eq $psCaSum.skippedNoReviewer -and
            $caSnap.CappedCount -eq $psCaSum.capped -and
            $caSnap.PassedCount -eq $psCaSum.passed -and
            $caSnap.BouncedCount -eq $psCaSum.bounced -and
            $caSnap.Config.Enabled -eq $psCaCfg.enabled -and
            $caSnap.Config.MinGrade -eq $psCaCfg.minGrade -and
            $caSnap.Config.MaxBounces -eq $psCaCfg.maxBounces
        )

        $caReposBefore = [IO.File]::ReadAllText($caReposPath)
        $caJsonBefore = [IO.File]::ReadAllText($caJsonPath)
        $rOn = $caSvc.SetCrossAuditEnabledAsync($true).GetAwaiter().GetResult()
        $rOff = $caSvc.SetCrossAuditEnabledAsync($false).GetAwaiter().GetResult()
        $rReq = $caSvc.RequeueTicketAsync('alpha', 'TICK-0001').GetAwaiter().GetResult()
        $rBad1 = $caSvc.RequeueTicketAsync('', 'TICK-0001').GetAwaiter().GetResult()
        $rBad2 = $caSvc.RequeueTicketAsync('alpha:evil', 'TICK-0001').GetAwaiter().GetResult()
        $rBad3 = $caSvc.RequeueTicketAsync('alpha', '../escape').GetAwaiter().GetResult()
        Assert-Check '8.3 CLI delegation (on/off/requeue), invalid refusal & zero direct file mutation' (
            $rOn.Success -and $rOff.Success -and $rReq.Success -and
            $rBad1.ExitCode -eq 2 -and $rBad2.ExitCode -eq 2 -and $rBad3.ExitCode -eq 2 -and
            $fakeDs.RecordedCommands.Count -eq 3 -and
            (($fakeDs.RecordedCommands[0] -join ' ') -ceq 'cross-audit on -Json') -and
            (($fakeDs.RecordedCommands[1] -join ' ') -ceq 'cross-audit off -Json') -and
            (($fakeDs.RecordedCommands[2] -join ' ') -ceq 'cross-audit alpha:TICK-0001 -Json') -and
            ([IO.File]::ReadAllText($caReposPath) -ceq $caReposBefore) -and
            ([IO.File]::ReadAllText($caJsonPath) -ceq $caJsonBefore)
        ) "cmds=$($fakeDs.RecordedCommands.Count)"

        $adoptText = @'
{
  "generatedAt": "2026-12-25T15:00:00Z",
  "period": { "since": "2026-12-18", "until": "2026-12-25" },
  "totals": { "own": 18, "bypass": 6, "sharePct": 75.0, "fallbackReason": { "missing": 2 } },
  "byProject": {
    "AlphaProj": { "own": 4, "bypass": 4, "fallbackReasonMissing": 1 },
    "alpha": { "own": 2, "bypass": 2, "fallbackReasonMissing": 0 },
    "beta-repo": { "own": 12, "bypass": 0, "fallbackReasonMissing": 1 },
    "empty-proj": { "own": 0, "bypass": 0, "fallbackReasonMissing": 0 }
  }
}
'@
        $adWriter = [IO.FileStream]::new($adoptJsonPath, [IO.FileMode]::Create, [IO.FileAccess]::Write, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $adBytes = [Text.UTF8Encoding]::new($false).GetBytes($adoptText)
            $adWriter.Write($adBytes, 0, $adBytes.Length)
            $adWriter.Flush()
            $adSnap = $caSvc.ReadOwnProgramsAdoption($caDir)
        }
        finally {
            $adWriter.Dispose()
        }
        $psAdopt = Read-PqOwnProgramsAdoption -Path $adoptJsonPath -Registry $psCaDoc
        $adMissing = $caSvc.ReadOwnProgramsAdoption($missingCaDir)
        $adBadDir = Join-Path $scratch 'ad-bad'
        $null = [IO.Directory]::CreateDirectory($adBadDir)
        Write-Utf8 (Join-Path $adBadDir 'own-programs-adoption.json') '{"generatedAt":"2026-12-25"}'
        $adBad = $caSvc.ReadOwnProgramsAdoption($adBadDir)

        Assert-Check '8.4 ReadOwnProgramsAdoption parity (folder merge, lowest-share sort, shared-read & missing fallback)' (
            $adSnap.Present -and
            $adSnap.Date -eq $psAdopt.date -and
            $adSnap.PeriodDisplay -eq "$($psAdopt.period.since)..$($psAdopt.period.until)" -and
            $adSnap.Own -eq $psAdopt.totals.own -and
            $adSnap.Bypass -eq $psAdopt.totals.bypass -and
            $adSnap.SharePct -eq $psAdopt.totals.sharePct -and
            $adSnap.MissingReason -eq $psAdopt.totals.missingReason -and
            $adSnap.Projects.Count -eq $psAdopt.projects.Count -and
            $adSnap.Projects.Count -eq 2 -and
            $adSnap.Projects[0].Project -eq $psAdopt.projects[0].project -and
            $adSnap.Projects[0].SharePct -eq $psAdopt.projects[0].sharePct -and
            $adSnap.Projects[0].Own -eq $psAdopt.projects[0].own -and
            $adSnap.Projects[1].Project -eq $psAdopt.projects[1].project -and
            (-not $adMissing.Present) -and
            (-not $adBad.Present)
        ) "count=$($adSnap.Projects.Count) first=$($adSnap.Projects[0].Project):$($adSnap.Projects[0].SharePct)%"
    }
    finally {
        $env:SZA_PORTFOLIO_ROOT = $origPortfolioRoot
    }

    # ---- 9: AgentChatMonitorService (CANONR-1056) ----
    $chatNow = [DateTimeOffset]::Parse('2026-12-25T12:00:00+00:00', [Globalization.CultureInfo]::InvariantCulture)
    $chatClock = [Func[DateTimeOffset]]{ return $chatNow }
    $chatSvc = [PQShell.Modern.Telemetry.AgentChatMonitorService]::new($chatClock)

    $repoDir = Join-Path $scratch 'chat-repo'
    $siblingDir = Join-Path $scratch 'chat-repo2'
    $null = [IO.Directory]::CreateDirectory($repoDir)
    $null = [IO.Directory]::CreateDirectory($siblingDir)

    $outsideSecret = Join-Path $scratch 'outside-secret.txt'
    $siblingFile = Join-Path $siblingDir 'file.txt'
    Write-Utf8 $outsideSecret 'outside'
    Write-Utf8 $siblingFile 'sibling'
    [IO.File]::SetLastWriteTimeUtc($outsideSecret, $chatNow.AddHours(-2).UtcDateTime)
    [IO.File]::SetLastWriteTimeUtc($siblingFile, $chatNow.AddHours(-2).UtcDateTime)

    $stableFile = Join-Path $repoDir 'src\stable.cs'
    $changedFile = Join-Path $repoDir 'src\changed.cs'
    $nestedDir = Join-Path $repoDir 'src\nested'
    $nestedChild = Join-Path $nestedDir 'deep.cs'
    Write-Utf8 $stableFile 'stable'
    Write-Utf8 $changedFile 'changed'
    Write-Utf8 $nestedChild 'nested'
    [IO.File]::SetLastWriteTimeUtc($stableFile, $chatNow.AddHours(-2).UtcDateTime)
    [IO.File]::SetLastWriteTimeUtc($changedFile, $chatNow.AddMinutes(-10).UtcDateTime)
    [IO.File]::SetLastWriteTimeUtc($nestedChild, $chatNow.AddMinutes(-5).UtcDateTime)

    $customChatDir = Join-Path $repoDir 'custom\chat'
    $progDir = Join-Path $customChatDir 'progress'
    $findDir = Join-Path $customChatDir 'findings'
    $namesDir = Join-Path $customChatDir 'names'
    $null = [IO.Directory]::CreateDirectory($progDir)
    $null = [IO.Directory]::CreateDirectory($findDir)
    $null = [IO.Directory]::CreateDirectory($namesDir)

    # Profile resolution with custom paths.agentChatDir
    Write-Utf8 (Join-Path $repoDir '.sza-profile.json') '{"paths":{"agentChatDir":"custom/chat"}}'
    Write-Utf8 (Join-Path $namesDir 'agent-b.json') '{"id":"agent-b","name":"brisk-otter-1225-1100"}'

    # 13 store kinds check
    $expectedKinds = 'abandon,build,check,device,heartbeat,lock,note,phase,session,status,ticket,verdict,wait'
    $actualKinds = (@([PQShell.Modern.Telemetry.AgentChatKinds]::All) | Sort-Object) -join ','

    $atActive = $chatNow.AddMinutes(-55).ToString('o')
    $expActive = $chatNow.AddMinutes(65).ToString('o')
    $expAtBoundary = $chatNow.ToString('o')
    $atOld = $chatNow.AddMinutes(-120).ToString('o')
    $expOld = $chatNow.AddMinutes(-10).ToString('o')

    $p1Path = Join-Path $progDir '20261225T115000000Z_phase_agent-a_aaaa.json'
    $p2Path = Join-Path $progDir '20261225T114000000Z_note_agent-b_bbbb.json'
    $pBadSchema = Join-Path $progDir '20261225T115500000Z_note_agent-a_cccc.json'
    $pMalformed = Join-Path $progDir '20261225T115600000Z_note_agent-a_dddd.json'
    $pWrongName = Join-Path $progDir 'notes.json'
    $pTmp = Join-Path $progDir '20261225T100000000Z_note_agent-a_eeee.json.tmp-9999'

    Write-Utf8 $p1Path ('{"schema":1,"stream":"progress","at":"' + $chatNow.AddMinutes(-10).ToString('o') + '","agent":{"id":"agent-a","name":"amber-lynx","runtime":"claude-code","model":"sonnet","instance":"main"},"kind":"phase","ticket":"TICK-1","phase":"02","domains":["Code.Harness"],"note":"Implementing reader"}')
    Write-Utf8 $pBadSchema ('{"schema":99,"stream":"progress","at":"' + $chatNow.AddMinutes(-5).ToString('o') + '","agent":{"id":"agent-a"},"kind":"note","note":"future schema"}')
    Write-Utf8 $pMalformed '{not valid json'
    Write-Utf8 $pWrongName '{"schema":1,"stream":"progress","kind":"note","note":"bad filename"}'
    Write-Utf8 $pTmp 'stale staging file'

    $fActive = Join-Path $findDir '20261225T110500000Z_check_agent-a_1111.json'
    $fExpired = Join-Path $findDir '20261225T100000000Z_build_agent-b_2222.json'
    $fBoundary = Join-Path $findDir '20261225T110000000Z_verdict_agent-a_3333.json'
    $fChangedFile = Join-Path $findDir '20261225T113000000Z_check_agent-a_4444.json'
    $fChangedDir = Join-Path $findDir '20261225T113500000Z_check_agent-a_5555.json'
    $fMissing = Join-Path $findDir '20261225T114500000Z_device_agent-b_6666.json'
    $fTraversal = Join-Path $findDir '20261225T114600000Z_check_agent-a_7777.json'
    $fTmp = Join-Path $findDir '20261225T100000000Z_check_agent-a_8888.json.tmp-9999'

    Write-Utf8 $fActive ('{"schema":1,"stream":"finding","at":"' + $atActive + '","agent":{"id":"agent-a","name":"amber-lynx","runtime":"claude-code","model":"sonnet"},"kind":"check","ticket":"TICK-1","topic":"build:stable","note":"All green","scope":["src/stable.cs"],"ttlMinutes":120,"expiresAt":"' + $expActive + '","evidence":{"command":"pwsh check","exitCode":0,"artifact":"report.json"},"device":""}')
    Write-Utf8 $fExpired ('{"schema":1,"stream":"finding","at":"' + $atOld + '","agent":{"id":"agent-b","runtime":"gemini","model":"neon"},"kind":"build","ticket":"TICK-2","topic":"build:old","note":"Expired","scope":["src/stable.cs"],"ttlMinutes":110,"expiresAt":"' + $expOld + '","evidence":{"command":"build","exitCode":2,"artifact":""}}')
    Write-Utf8 $fBoundary ('{"schema":1,"stream":"finding","at":"' + $atActive + '","agent":{"id":"agent-a","name":"amber-lynx"},"kind":"verdict","ticket":"TICK-1","topic":"expiry:exact","note":"At boundary","scope":["src/stable.cs"],"ttlMinutes":55,"expiresAt":"' + $expAtBoundary + '","evidence":{"command":"verify","exitCode":0}}')
    Write-Utf8 $fChangedFile ('{"schema":1,"stream":"finding","at":"' + $chatNow.AddMinutes(-30).ToString('o') + '","agent":{"id":"agent-a","name":"amber-lynx"},"kind":"check","ticket":"TICK-1","topic":"scope:file","note":"File changed","scope":["src/changed.cs"],"ttlMinutes":120,"expiresAt":"' + $expActive + '","evidence":{"command":"lint","exitCode":0}}')
    Write-Utf8 $fChangedDir ('{"schema":1,"stream":"finding","at":"' + $chatNow.AddMinutes(-25).ToString('o') + '","agent":{"id":"agent-a","name":"amber-lynx"},"kind":"check","ticket":"TICK-1","topic":"scope:dir","note":"Nested changed","scope":["src/nested"],"ttlMinutes":120,"expiresAt":"' + $expActive + '","evidence":{"command":"scan","exitCode":0}}')
    Write-Utf8 $fMissing ('{"schema":1,"stream":"finding","at":"' + $chatNow.AddMinutes(-15).ToString('o') + '","agent":{"id":"agent-b","runtime":"gemini"},"kind":"device","ticket":"TICK-2","topic":"device:gone","note":"Missing path","scope":["src/does-not-exist.cs"],"ttlMinutes":120,"expiresAt":"' + $expActive + '","device":"emu-5554"}')
    Write-Utf8 $fTraversal ('{"schema":1,"stream":"finding","at":"' + $chatNow.AddMinutes(-14).ToString('o') + '","agent":{"id":"agent-a","name":"amber-lynx"},"kind":"check","ticket":"TICK-3","topic":"scope:escape","note":"Traversal","scope":["../outside-secret.txt"],"ttlMinutes":120,"expiresAt":"' + $expActive + '"}')
    Write-Utf8 $fTmp 'stale finding staging'

    # Hold one progress file open with shared ReadWrite|Delete to verify non-locking reads
    $chatWriter = [IO.FileStream]::new(
        $p2Path,
        [IO.FileMode]::Create,
        [IO.FileAccess]::Write,
        ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    )
    try {
        $p2Bytes = [Text.UTF8Encoding]::new($false).GetBytes('{"schema":1,"stream":"progress","at":"' + $chatNow.AddMinutes(-20).ToString('o') + '","agent":{"id":"agent-b","runtime":"gemini","model":"neon"},"kind":"note","ticket":"TICK-2","note":"Shared-read note"}')
        $chatWriter.Write($p2Bytes, 0, $p2Bytes.Length)
        $chatWriter.Flush()

        $beforeInventory = @(
            ([IO.Directory]::GetFiles($progDir) + [IO.Directory]::GetFiles($findDir)) |
            Sort-Object |
            ForEach-Object { '{0}|{1}' -f [IO.Path]::GetFileName($_), ([IO.FileInfo]::new($_)).Length }
        ) -join ';'

        $snapAll = $chatSvc.ReadSnapshot('demo', $repoDir, [PQShell.Modern.Telemetry.AgentChatFilter]@{
            RepoKey        = 'demo'
            IncludeExpired = $true
        })
        $snapDefault = $chatSvc.ReadSnapshot('demo', $repoDir, [PQShell.Modern.Telemetry.AgentChatFilter]::Default)

        $byTopic = @{}
        foreach ($m in $snapAll.Messages) {
            if ($m.Stream -eq [PQShell.Modern.Telemetry.AgentChatStreamKind]::Finding) {
                $byTopic[$m.FindingTopic] = $m
            }
        }
        $p2Msg = @($snapAll.Messages | Where-Object { $_.AgentId -eq 'agent-b' -and $_.Kind -eq 'note' })[0]
        $p1Msg = @($snapAll.Messages | Where-Object { $_.AgentId -eq 'agent-a' -and $_.Kind -eq 'phase' })[0]

        Assert-Check '9.1 progress+finding parsing, 13 kinds, nickname fallback, evidence badges, shared read, skip count' (
            $actualKinds -ceq $expectedKinds -and
            $snapAll.Messages.Count -eq 9 -and
            $snapAll.SkippedFileCount -eq 3 -and
            $snapAll.Messages[0].TimestampUtc -ge $snapAll.Messages[1].TimestampUtc -and
            $p2Msg.AgentName -eq 'brisk-otter-1225-1100' -and
            $p1Msg.AgentRole -eq 'claude-code/sonnet' -and
            $byTopic['build:stable'].Evidence.StatusBadge -eq 'PASS (exit 0)' -and
            $byTopic['build:old'].Evidence.StatusBadge -eq 'FAIL (exit 2)'
        ) "msgs=$($snapAll.Messages.Count) skipped=$($snapAll.SkippedFileCount) kinds=$actualKinds"

        # 9.2 custom agentChatDir + default fallback
        $defaultRepo = Join-Path $scratch 'default-chat-repo'
        $badProfRepo = Join-Path $scratch 'bad-prof-repo'
        $null = [IO.Directory]::CreateDirectory($defaultRepo)
        $null = [IO.Directory]::CreateDirectory($badProfRepo)
        Write-Utf8 (Join-Path $badProfRepo '.sza-profile.json') '{broken'
        Assert-Check '9.2 custom agentChatDir resolution and default fallback' (
            $snapAll.ChatRootPath -eq [IO.Path]::GetFullPath($customChatDir) -and
            [PQShell.Modern.Telemetry.AgentChatMonitorService]::ResolveChatRoot($defaultRepo) -eq [IO.Path]::GetFullPath((Join-Path $defaultRepo 'temp\AGENT-CHAT')) -and
            [PQShell.Modern.Telemetry.AgentChatMonitorService]::ResolveChatRoot($badProfRepo) -eq [IO.Path]::GetFullPath((Join-Path $badProfRepo 'temp\AGENT-CHAT'))
        )

        # 9.3 injectable clock & remaining-TTL countdown
        $activeRem = $byTopic['build:stable'].RemainingValidity
        $boundaryRem = $byTopic['expiry:exact'].RemainingValidity
        Assert-Check '9.3 remaining-TTL countdown calculation and expiry boundary' (
            $null -ne $activeRem -and
            [Math]::Abs($activeRem.TotalMinutes - 65.0) -lt 0.01 -and
            $byTopic['build:stable'].RemainingValidityLabel -eq '1h05m' -and
            $byTopic['expiry:exact'].ValidityState -eq [PQShell.Modern.Telemetry.AgentChatValidityState]::Expired -and
            $boundaryRem -eq [TimeSpan]::Zero -and
            $byTopic['expiry:exact'].RemainingValidityLabel -eq 'Expired'
        ) "activeRem=$($activeRem.TotalMinutes) label=$($byTopic['build:stable'].RemainingValidityLabel)"

        # 9.4 invalidation matrix + IncludeExpired default false
        Assert-Check '9.4 active, expired, scope-changed (file & nested dir), scope-missing, IncludeExpired' (
            $byTopic['build:stable'].ValidityState -eq [PQShell.Modern.Telemetry.AgentChatValidityState]::Active -and
            $byTopic['build:old'].ValidityState -eq [PQShell.Modern.Telemetry.AgentChatValidityState]::Expired -and
            $byTopic['scope:file'].ValidityState -eq [PQShell.Modern.Telemetry.AgentChatValidityState]::ScopeChanged -and
            $byTopic['scope:dir'].ValidityState -eq [PQShell.Modern.Telemetry.AgentChatValidityState]::ScopeChanged -and
            $byTopic['device:gone'].ValidityState -eq [PQShell.Modern.Telemetry.AgentChatValidityState]::ScopeMissing -and
            $snapDefault.ActiveFindingCount -eq 1 -and
            $snapDefault.TotalActiveFindingCount -eq 1 -and
            $snapDefault.Messages.Count -eq 3
        ) "defaultCount=$($snapDefault.Messages.Count) active=$($snapDefault.ActiveFindingCount)"

        # 9.5 path-traversal guard (relative, nested relative, rooted outside, prefix collision sibling)
        $resolved = ''
        $okParent = [PQShell.Modern.Telemetry.AgentChatMonitorService]::TryResolveSafeScopePath($repoDir, '../outside-secret.txt', [ref]$resolved)
        $okNested = [PQShell.Modern.Telemetry.AgentChatMonitorService]::TryResolveSafeScopePath($repoDir, 'sub/../../outside-secret.txt', [ref]$resolved)
        $okRooted = [PQShell.Modern.Telemetry.AgentChatMonitorService]::TryResolveSafeScopePath($repoDir, $outsideSecret, [ref]$resolved)
        $okSibling = [PQShell.Modern.Telemetry.AgentChatMonitorService]::TryResolveSafeScopePath($repoDir, $siblingFile, [ref]$resolved)
        $okInside = [PQShell.Modern.Telemetry.AgentChatMonitorService]::TryResolveSafeScopePath($repoDir, 'src/stable.cs', [ref]$resolved)
        Assert-Check '9.5 path-traversal guard blocks outside & sibling-prefix paths' (
            -not $okParent -and
            -not $okNested -and
            -not $okRooted -and
            -not $okSibling -and
            $okInside -and
            $byTopic['scope:escape'].ValidityState -eq [PQShell.Modern.Telemetry.AgentChatValidityState]::ScopeMissing -and
            $byTopic['scope:escape'].ValidityReason -like '*outside repository*'
        )

        # 9.6 instant filtering by Stream, Ticket, Agent (id & name), Kind with preserved facets
        $fProgOnly = $chatSvc.ReadSnapshot('demo', $repoDir, [PQShell.Modern.Telemetry.AgentChatFilter]@{ Stream = [PQShell.Modern.Telemetry.AgentChatStreamKind]::Progress; IncludeExpired = $true })
        $fFindOnly = $chatSvc.ReadSnapshot('demo', $repoDir, [PQShell.Modern.Telemetry.AgentChatFilter]@{ Stream = [PQShell.Modern.Telemetry.AgentChatStreamKind]::Finding; IncludeExpired = $true })
        $fTicket = $chatSvc.ReadSnapshot('demo', $repoDir, [PQShell.Modern.Telemetry.AgentChatFilter]@{ Ticket = 'TICK-2'; IncludeExpired = $true })
        $fAgentId = $chatSvc.ReadSnapshot('demo', $repoDir, [PQShell.Modern.Telemetry.AgentChatFilter]@{ Agent = 'agent-b'; IncludeExpired = $true })
        $fAgentName = $chatSvc.ReadSnapshot('demo', $repoDir, [PQShell.Modern.Telemetry.AgentChatFilter]@{ Agent = 'brisk-otter-1225-1100'; IncludeExpired = $true })
        $fKind = $chatSvc.ReadSnapshot('demo', $repoDir, [PQShell.Modern.Telemetry.AgentChatFilter]@{ Kind = 'check'; IncludeExpired = $true })
        Assert-Check '9.6 filtering by Stream/Ticket/Agent/Kind preserves repo facets' (
            $fProgOnly.Messages.Count -eq 2 -and
            $fFindOnly.Messages.Count -eq 7 -and
            $fTicket.Messages.Count -eq 3 -and
            $fAgentId.Messages.Count -eq 3 -and
            $fAgentName.Messages.Count -eq 3 -and
            $fKind.Messages.Count -eq 4 -and
            $fKind.AvailableTickets.Count -eq 3 -and
            $fKind.AvailableAgents.Count -eq 2 -and
            $fKind.AvailableKinds.Count -eq 6
        ) "prog=$($fProgOnly.Messages.Count) find=$($fFindOnly.Messages.Count) ticket=$($fTicket.Messages.Count) aid=$($fAgentId.Messages.Count) aname=$($fAgentName.Messages.Count) kind=$($fKind.Messages.Count) facets=$($fKind.AvailableTickets.Count)/$($fKind.AvailableAgents.Count)/$($fKind.AvailableKinds.Count)"
    }
    finally {
        $chatWriter.Dispose()
    }

    # 9.7 read-only non-deletion guarantee
    $afterInventory = @(
        ([IO.Directory]::GetFiles($progDir) + [IO.Directory]::GetFiles($findDir)) |
        Sort-Object |
        ForEach-Object { '{0}|{1}' -f [IO.Path]::GetFileName($_), ([IO.FileInfo]::new($_)).Length }
    ) -join ';'
    Assert-Check '9.7 read-only non-deletion guarantee (expired, malformed, bad-schema, .tmp untouched)' (
        $beforeInventory -ceq $afterInventory -and
        [IO.File]::Exists($fExpired) -and
        [IO.File]::Exists($pBadSchema) -and
        [IO.File]::Exists($pMalformed) -and
        [IO.File]::Exists($pTmp) -and
        [IO.File]::Exists($fTmp)
    )

    # 9.8 trust-notice presence on populated and missing chat directory snapshots
    $missingSnap = $chatSvc.ReadSnapshot('empty', $defaultRepo)
    Assert-Check '9.8 TrustNotice descriptive-only present on populated and missing snapshots' (
        -not $missingSnap.ChatDirectoryExists -and
        $snapAll.TrustNotice -like '*descriptive only*' -and
        $snapAll.TrustNotice -like '*never grants locks, leases, or permissions*' -and
        $snapAll.TrustNotice -notmatch '\.\.\.' -and
        $missingSnap.TrustNotice -ceq $snapAll.TrustNotice
    )

    # ---- 10: TelemetryObservabilityCoordinator (CANONR-1057) ----
    $coordNow = [DateTimeOffset]::Parse('2026-12-25T12:00:00+00:00', [Globalization.CultureInfo]::InvariantCulture)
    $coordClock = [Func[DateTimeOffset]]{ return $coordNow }
    $coordPf = Join-Path $scratch 'coord-pf'
    $coordRepoA = Join-Path $scratch 'coord-repo-a'
    $coordRepoB = Join-Path $scratch 'coord-repo-b'
    $null = [IO.Directory]::CreateDirectory((Join-Path $coordPf 'run'))
    $null = [IO.Directory]::CreateDirectory((Join-Path $coordRepoA 'temp\AGENT-CHAT\progress'))
    $null = [IO.Directory]::CreateDirectory((Join-Path $coordRepoA 'temp\AGENT-CHAT\findings'))
    $null = [IO.Directory]::CreateDirectory((Join-Path $coordRepoB 'temp\AGENT-CHAT\progress'))

    # Seed repos.json with breaker (small window=3 so it trips cleanly) and crossModelAudit
    Write-Utf8 (Join-Path $coordPf 'repos.json') (@'
{
  "routeBreaker": { "enabled": true, "window": 3, "noProgressShare": 0.6, "selfYieldShare": 0.6, "holdHours": 2 },
  "crossModelAudit": { "enabled": true, "minGrade": 45, "maxBounces": 2 },
  "repos": [
    { "key": "alpha", "path": "REPO_A_PATH" },
    { "key": "beta", "path": "REPO_B_PATH" }
  ]
}
'@ -replace 'REPO_A_PATH', ($coordRepoA -replace '\\', '\\') -replace 'REPO_B_PATH', ($coordRepoB -replace '\\', '\\'))

    # Seed runs.jsonl across 24h, 7d, 30d, AllTime with enough judged passes to trip alpha|m1
    $coordRunsLines = @(
        '{"run":"r1","pass":"p1","finishedAt":"2026-12-25T11:00:00+00:00","repo":"alpha","id":"A-1","agent":"claude","model":"m1","complexity":"30","moved":true,"outcome":"ok","seconds":60,"canon":"c2","plugin":"v2","usage":{"input":100,"output":50,"complete":true},"costUsd":0.20}',
        '{"run":"r1","pass":"p2","finishedAt":"2026-12-25T10:00:00+00:00","repo":"alpha","id":"A-2","agent":"claude","model":"m1","complexity":"30","moved":false,"outcome":"no-progress","seconds":120,"canon":"c2","plugin":"v2","usage":{"input":100,"output":50,"complete":true},"costUsd":0.10}',
        '{"run":"r1","pass":"p3","finishedAt":"2026-12-25T09:00:00+00:00","repo":"alpha","id":"A-3","agent":"claude","model":"m1","complexity":"30","moved":false,"outcome":"no-progress","seconds":90,"canon":"c2","plugin":"v2"}',
        '{"run":"r1","pass":"p4","finishedAt":"2026-12-25T08:00:00+00:00","repo":"alpha","id":"A-4","agent":"claude","model":"m1","complexity":"30","moved":false,"outcome":"no-progress","seconds":90,"canon":"c1","plugin":"v1"}',
        '{"run":"r1","pass":"p5","finishedAt":"2026-12-22T09:00:00+00:00","repo":"beta","id":"B-1","agent":"gemini","model":"m2","complexity":"60","moved":true,"outcome":"ok","seconds":180,"canon":"c1","plugin":"v1","usage":{"input":200,"output":80,"complete":true},"costUsd":0.05}',
        '{"run":"r1","pass":"p6","finishedAt":"2026-12-10T09:00:00+00:00","repo":"beta","id":"B-2","agent":"gemini","model":"m2","complexity":"60","moved":true,"outcome":"ok","seconds":120,"canon":"c1","plugin":"v1"}',
        '{"run":"r1","pass":"p7","finishedAt":"2026-10-15T09:00:00+00:00","repo":"alpha","id":"A-OLD","agent":"codex","model":"m3","complexity":"80","moved":true,"outcome":"ok","seconds":60,"canon":"c0","plugin":"v0"}'
    )
    Write-Utf8 (Join-Path $coordPf 'runs.jsonl') (($coordRunsLines -join "`n") + "`n")

    # Seed cross-audit.json (1 pending, 1 skipped, 1 capped) and own-programs-adoption.json
    Write-Utf8 (Join-Path $coordPf 'run\cross-audit.json') @'
{
  "schemaVersion": "1.0",
  "entries": {
    "alpha:A-1": { "repo": "alpha", "id": "A-1", "status": "pending", "trigger": "grade>=45", "grade": 50, "updatedAt": "2026-12-25T11:30:00Z" },
    "beta:B-1": { "repo": "beta", "id": "B-1", "status": "skipped", "skipReason": "noQualifyingReviewer", "grade": 60, "updatedAt": "2026-12-25T11:00:00Z" },
    "alpha:A-2": { "repo": "alpha", "id": "A-2", "status": "capped", "bounces": 2, "grade": 55, "updatedAt": "2026-12-25T10:30:00Z" }
  }
}
'@
    Write-Utf8 (Join-Path $coordPf 'own-programs-adoption.json') @'
{
  "generatedAt": "2026-12-25T10:00:00Z",
  "period": { "since": "2026-12-18", "until": "2026-12-25" },
  "totals": { "own": 8, "bypass": 2, "sharePct": 80.0, "fallbackReason": { "missing": 1 } },
  "byProject": { "alpha": { "own": 8, "bypass": 2, "fallbackReasonMissing": 1 } }
}
'@

    # Seed agent-chat files in repo A (1 progress + 1 active finding + 1 expired finding) and repo B (1 progress)
    Write-Utf8 (Join-Path $coordRepoA 'temp\AGENT-CHAT\progress\20261225T115000000Z_phase_agent-1_aa11.json') (
        '{"schema":1,"stream":"progress","at":"' + $coordNow.AddMinutes(-10).ToString('o') + '","agent":{"id":"agent-1","name":"calm-fox","runtime":"claude","model":"m1"},"kind":"phase","ticket":"A-1","note":"Working"}'
    )
    Write-Utf8 (Join-Path $coordRepoA 'temp\AGENT-CHAT\findings\20261225T114000000Z_check_agent-1_bb22.json') (
        '{"schema":1,"stream":"finding","at":"' + $coordNow.AddMinutes(-20).ToString('o') + '","agent":{"id":"agent-1","name":"calm-fox","runtime":"claude","model":"m1"},"kind":"check","ticket":"A-1","topic":"gate:ok","note":"Green","scope":[],"ttlMinutes":60,"expiresAt":"' + $coordNow.AddMinutes(40).ToString('o') + '","evidence":{"command":"test","exitCode":0}}'
    )
    Write-Utf8 (Join-Path $coordRepoA 'temp\AGENT-CHAT\findings\20261225T100000000Z_build_agent-2_cc33.json') (
        '{"schema":1,"stream":"finding","at":"' + $coordNow.AddMinutes(-120).ToString('o') + '","agent":{"id":"agent-2","name":"swift-owl","runtime":"gemini","model":"m2"},"kind":"build","ticket":"A-2","topic":"build:old","note":"Old","scope":[],"ttlMinutes":30,"expiresAt":"' + $coordNow.AddMinutes(-90).ToString('o') + '"}'
    )
    Write-Utf8 (Join-Path $coordRepoB 'temp\AGENT-CHAT\progress\20261225T115500000Z_note_agent-b_dd44.json') (
        '{"schema":1,"stream":"progress","at":"' + $coordNow.AddMinutes(-5).ToString('o') + '","agent":{"id":"agent-b","runtime":"gemini"},"kind":"note","ticket":"B-1","note":"Repo B note"}'
    )

    $coordFakeSvc = [PQShell.Modern.Telemetry.Bench.FakePortfolioDataService]::new()
    $coordFakeSvc.PortfolioRoot = $coordPf
    $coordFakeSvc.Repositories.Add([PQShell.Modern.Data.PortfolioRepoItem]@{ Key = 'alpha'; Path = $coordRepoA })
    $coordFakeSvc.Repositories.Add([PQShell.Modern.Data.PortfolioRepoItem]@{ Key = 'beta'; Path = $coordRepoB })
    $coordStore = [PQShell.Modern.Telemetry.TelemetryRunStore]::new()
    $coord = [PQShell.Modern.Telemetry.TelemetryObservabilityCoordinator]::new($coordFakeSvc, $coordStore, $null, $null, $null, $null, $coordClock)
    try {
        # 10.1 Defaults and token round-trips
        $secRoundTrip = (
            [PQShell.Modern.Telemetry.TelemetryObservabilityCoordinator]::ParseSubSectionToken([PQShell.Modern.Telemetry.TelemetryObservabilityCoordinator]::ToSubSectionToken([PQShell.Modern.Telemetry.TelemetrySubSection]::Breakers)) -eq [PQShell.Modern.Telemetry.TelemetrySubSection]::Breakers -and
            [PQShell.Modern.Telemetry.TelemetryObservabilityCoordinator]::ParseSubSectionToken('audit') -eq [PQShell.Modern.Telemetry.TelemetrySubSection]::AuditAdoption -and
            [PQShell.Modern.Telemetry.TelemetryObservabilityCoordinator]::ParseSubSectionToken('recent-passes') -eq [PQShell.Modern.Telemetry.TelemetrySubSection]::RecentPasses -and
            [PQShell.Modern.Telemetry.TelemetryObservabilityCoordinator]::ParseCompareDimensionToken([PQShell.Modern.Telemetry.TelemetryObservabilityCoordinator]::ToCompareDimensionToken([PQShell.Modern.Telemetry.TelemetryCompareDimension]::ComplexityBand)) -eq [PQShell.Modern.Telemetry.TelemetryCompareDimension]::ComplexityBand
        )
        Assert-Check '10.1 coordinator defaults (Trends, Last7Days, Canon) & token round-trips' (
            $coord.ActiveSubSection -eq [PQShell.Modern.Telemetry.TelemetrySubSection]::Trends -and
            $coord.Filter.Window -eq [PQShell.Modern.Telemetry.TelemetryTimeWindow]::Last7Days -and
            $coord.CompareDimension -eq [PQShell.Modern.Telemetry.TelemetryCompareDimension]::Canon -and
            $coord.ChatSnapshot.TrustNotice -ceq [PQShell.Modern.Telemetry.AgentChatSnapshot]::DefaultTrustNotice -and
            $secRoundTrip
        )

        # 10.2 RefreshAllAsync + instant filtering & compare dimension switching without re-reading disk
        $null = $coord.RefreshAllAsync().GetAwaiter().GetResult()
        $readsAfterRefresh = $coordStore.TotalFullReads + $coordStore.TotalIncrementalTailReads
        $t7Count = $coord.TrendsSnapshot.TotalPasses
        $coord.SetTimeWindow([PQShell.Modern.Telemetry.TelemetryTimeWindow]::Last24Hours)
        $t24Count = $coord.TrendsSnapshot.TotalPasses
        $coord.SetTimeWindow([PQShell.Modern.Telemetry.TelemetryTimeWindow]::AllTime)
        $tAllCount = $coord.TrendsSnapshot.TotalPasses
        $coord.SetRepoFilter('alpha')
        $tAlphaCount = $coord.TrendsSnapshot.TotalPasses
        $coord.SetProviderFilter('claude')
        $tAlphaClaude = $coord.TrendsSnapshot.TotalPasses
        $coord.ClearTrendsFilters()
        $coord.SetTimeWindow([PQShell.Modern.Telemetry.TelemetryTimeWindow]::Last7Days)
        $coord.SetCompareDimension([PQShell.Modern.Telemetry.TelemetryCompareDimension]::Model)
        $readsAfterFilters = $coordStore.TotalFullReads + $coordStore.TotalIncrementalTailReads
        Assert-Check '10.2 RefreshAllAsync & instant window/repo/provider/compare filtering (zero extra disk reads)' (
            $t7Count -eq 5 -and
            $t24Count -eq 4 -and
            $tAllCount -eq 7 -and
            $tAlphaCount -eq 5 -and
            $tAlphaClaude -eq 4 -and
            $coord.CompareResult.Dimension -eq [PQShell.Modern.Telemetry.TelemetryCompareDimension]::Model -and
            $coord.CompareResult.Groups.Count -eq 2 -and
            $readsAfterRefresh -eq 1 -and
            $readsAfterFilters -eq $readsAfterRefresh
        ) "7d=$t7Count 24h=$t24Count all=$tAllCount alpha=$tAlphaCount reads=$readsAfterRefresh->$readsAfterFilters"

        # 10.3 Breaker replay slider 0..StepCount scrubbing & clamping
        $maxStep = $coord.BreakerReplayStepCount
        $liveFollow = $coord.BreakerReplayFollowLive
        $coord.SetBreakerReplayIndex(0)
        $step0Null = ($null -eq $coord.SelectedReplayStep)
        $step0AllOpen = (@($coord.DisplayedBreakerRoutes | Where-Object { $_.Status -ne [PQShell.Modern.Telemetry.RouteBreakerStatus]::Open }).Count -eq 0)
        $coord.SetBreakerReplayIndex(999)
        $clampedToMax = ($coord.BreakerReplayIndex -eq $maxStep -and $coord.BreakerReplayFollowLive)
        $coord.SetBreakerReplayIndex(2)
        $midStepOk = ($null -ne $coord.SelectedReplayStep -and -not $coord.BreakerReplayFollowLive)
        $coord.StepBreakerReplay(-1)
        $steppedBack = ($coord.BreakerReplayIndex -eq 1)
        Assert-Check '10.3 breaker replay slider 0..StepCount scrubbing, clamping & route snapshot' (
            $maxStep -ge 3 -and
            $liveFollow -and
            $step0Null -and
            $step0AllOpen -and
            $clampedToMax -and
            $midStepOk -and
            $steppedBack
        ) "max=$maxStep live=$liveFollow step0Open=$step0AllOpen mid=$midStepOk idx=$($coord.BreakerReplayIndex)"

        # 10.4 Web report export CLI args & ActionFeedbackRaised
        $coord.add_ActionFeedbackRaised({ param($s, $fb) $script:lastCoordFeedback = $fb })
        $script:lastCoordFeedback = $null
        $coordFakeSvc.RecordedCommands.Clear()
        $coord.SetTimeWindow([PQShell.Modern.Telemetry.TelemetryTimeWindow]::Last24Hours)
        $null = $coord.ExportWebReportAsync().GetAwaiter().GetResult()
        $coord.SetTimeWindow([PQShell.Modern.Telemetry.TelemetryTimeWindow]::Last7Days)
        $null = $coord.ExportWebReportAsync().GetAwaiter().GetResult()
        $coord.SetTimeWindow([PQShell.Modern.Telemetry.TelemetryTimeWindow]::AllTime)
        $null = $coord.ExportWebReportAsync().GetAwaiter().GetResult()
        $cmd0 = $coordFakeSvc.RecordedCommands[0] -join ' '
        $cmd1 = $coordFakeSvc.RecordedCommands[1] -join ' '
        $cmd2 = $coordFakeSvc.RecordedCommands[2] -join ' '
        Assert-Check '10.4 ExportWebReportAsync delegates charts -Days/-Since all & raises feedback' (
            $coordFakeSvc.RecordedCommands.Count -eq 3 -and
            $cmd0 -ceq 'charts -Days 1' -and
            $cmd1 -ceq 'charts -Days 7' -and
            $cmd2 -ceq 'charts -Since all' -and
            $null -ne $coord.LastFeedback -and
            $coord.LastFeedback.Success -and
            $null -ne $script:lastCoordFeedback
        ) "cmds=[$cmd0 | $cmd1 | $cmd2]"

        # 10.5 Cross-audit queue filtering, toggle, requeue & invalid refusal
        $coord.SetAuditQueueFilter([PQShell.Modern.Telemetry.CrossAuditQueueFilter]::Pending)
        $pendCount = $coord.FilteredAuditItems.Count
        $coord.SetAuditQueueFilter([PQShell.Modern.Telemetry.CrossAuditQueueFilter]::Skipped)
        $skipCount = $coord.FilteredAuditItems.Count
        $coord.SetAuditQueueFilter([PQShell.Modern.Telemetry.CrossAuditQueueFilter]::Capped)
        $capCount = $coord.FilteredAuditItems.Count
        $coord.SetAuditQueueFilter([PQShell.Modern.Telemetry.CrossAuditQueueFilter]::All)
        $allAuditCount = $coord.FilteredAuditItems.Count
        $coordFakeSvc.RecordedCommands.Clear()
        $null = $coord.SetCrossAuditEnabledAsync($false).GetAwaiter().GetResult()
        $null = $coord.SetCrossAuditEnabledAsync($true).GetAwaiter().GetResult()
        $null = $coord.RequeueCrossAuditTicketAsync('alpha', 'A-1').GetAwaiter().GetResult()
        $badReq = $coord.RequeueCrossAuditTicketAsync('bad repo', 'A-1').GetAwaiter().GetResult()
        Assert-Check '10.5 cross-audit queue filter, toggle, requeue CLI & invalid refusal' (
            $pendCount -eq 1 -and
            $skipCount -eq 1 -and
            $capCount -eq 1 -and
            $allAuditCount -eq 3 -and
            $coord.AdoptionSnapshot.Present -and
            $coord.AdoptionSnapshot.SharePct -eq 80.0 -and
            $coordFakeSvc.RecordedCommands.Count -eq 3 -and
            ($coordFakeSvc.RecordedCommands[0] -join ' ') -ceq 'cross-audit off -Json' -and
            ($coordFakeSvc.RecordedCommands[1] -join ' ') -ceq 'cross-audit on -Json' -and
            ($coordFakeSvc.RecordedCommands[2] -join ' ') -ceq 'cross-audit alpha:A-1 -Json' -and
            $badReq.ExitCode -eq 2
        ) "pend=$pendCount skip=$skipCount cap=$capCount all=$allAuditCount cmds=$($coordFakeSvc.RecordedCommands.Count)"

        # 10.6 Agent-chat repo switching, filtering, live refresh & persistent TrustNotice
        $alphaDefaultMsgs = $coord.ChatSnapshot.Messages.Count
        $coord.SetChatIncludeExpired($true)
        $alphaAllMsgs = $coord.ChatSnapshot.Messages.Count
        $coord.SetChatStreamFilter([PQShell.Modern.Telemetry.AgentChatStreamKind]::Finding)
        $alphaFindings = $coord.ChatSnapshot.Messages.Count
        $coord.SetChatTicketFilter('A-1')
        $alphaA1 = $coord.ChatSnapshot.Messages.Count
        $coord.SetChatAgentFilter('agent-1')
        $alphaAgent1 = $coord.ChatSnapshot.Messages.Count
        $coord.SetChatKindFilter('check')
        $alphaCheck = $coord.ChatSnapshot.Messages.Count
        $coord.SelectChatRepo('beta')
        $betaClearedFilters = ($null -eq $coord.ChatFilter.Ticket -and $null -eq $coord.ChatFilter.Agent -and $null -eq $coord.ChatFilter.Kind)
        $coord.ClearChatFilters()
        $betaAll = $coord.ChatSnapshot.Messages.Count
        Assert-Check '10.6 agent-chat repo switching, stream/ticket/agent/kind filtering & TrustNotice' (
            $alphaDefaultMsgs -eq 2 -and
            $alphaAllMsgs -eq 3 -and
            $alphaFindings -eq 2 -and
            $alphaA1 -eq 1 -and
            $alphaAgent1 -eq 1 -and
            $alphaCheck -eq 1 -and
            $betaClearedFilters -and
            $betaAll -eq 1 -and
            $coord.ChatSnapshot.TrustNotice -like '*descriptive only*'
        ) "def=$alphaDefaultMsgs all=$alphaAllMsgs f=$alphaFindings a1=$alphaA1 beta=$betaAll"

        # 10.7 Project statistics report: command args, busy guard, success, and failure paths (CANONR-1406)
        $statsSvc = [PQShell.Modern.Telemetry.Bench.FakePortfolioDataService]::new()
        $statsSvc.PortfolioRoot = $coordFakeSvc.PortfolioRoot
        $openedPaths = New-Object 'System.Collections.Generic.List[string]'
        $script:openReturnErr = $null
        $opener = [Func[string, string]]{ param([string]$p) $openedPaths.Add($p); return $script:openReturnErr }
        $statsCoord = [PQShell.Modern.Telemetry.TelemetryObservabilityCoordinator]::new($statsSvc, $null, $null, $null, $null, $null, $null, $opener)
        try {
            $statsHtml = Join-Path $scratch 'project-stats.html'
            Write-Utf8 $statsHtml '<html><body>stats</body></html>'
            $statsJsonOk = (@{ report = $statsHtml; projects = @('alpha', 'beta'); skipped = @('gamma') } | ConvertTo-Json -Compress)

            $tcs = [System.Threading.Tasks.TaskCompletionSource[PQShell.Modern.Data.PortfolioCliResult]]::new()
            $statsSvc.CommandHandler = [Func[System.Collections.Generic.IReadOnlyList[string], System.Threading.Tasks.Task[PQShell.Modern.Data.PortfolioCliResult]]]{
                param($args)
                return $tcs.Task
            }

            $inFlight = $statsCoord.ExportProjectStatsReportAsync()
            $busyDuringRun = $statsCoord.IsExportingProjectStats
            $reentry = $statsCoord.ExportProjectStatsReportAsync().GetAwaiter().GetResult()
            $tcs.SetResult([PQShell.Modern.Data.PortfolioCliResult]@{ ExitCode = 0; Output = $statsJsonOk })
            $okRes = $inFlight.GetAwaiter().GetResult()
            $busyAfterOk = $statsCoord.IsExportingProjectStats
            $okFb = $statsCoord.LastFeedback
            $okCmd = $statsSvc.RecordedCommands[0] -join ' '

            $statsSvc.CommandHandler = $null
            $statsSvc.NextResult = [PQShell.Modern.Data.PortfolioCliResult]@{ ExitCode = 2; ErrorOutput = 'collector failed' }
            $cliFailRes = $statsCoord.ExportProjectStatsReportAsync().GetAwaiter().GetResult()
            $cliFailFb = $statsCoord.LastFeedback

            $statsSvc.NextResult = [PQShell.Modern.Data.PortfolioCliResult]@{ ExitCode = 0; Output = 'not-json' }
            $badJsonRes = $statsCoord.ExportProjectStatsReportAsync().GetAwaiter().GetResult()
            $badJsonFb = $statsCoord.LastFeedback

            $statsSvc.NextResult = [PQShell.Modern.Data.PortfolioCliResult]@{ ExitCode = 0; Output = '{"projects":[]}' }
            $noPathRes = $statsCoord.ExportProjectStatsReportAsync().GetAwaiter().GetResult()
            $noPathFb = $statsCoord.LastFeedback

            $missingHtml = Join-Path $scratch 'does-not-exist-stats.html'
            $statsSvc.NextResult = [PQShell.Modern.Data.PortfolioCliResult]@{
                ExitCode = 0
                Output = (@{ report = $missingHtml; projects = @('alpha'); skipped = @() } | ConvertTo-Json -Compress)
            }
            $missingRes = $statsCoord.ExportProjectStatsReportAsync().GetAwaiter().GetResult()
            $missingFb = $statsCoord.LastFeedback

            $script:openReturnErr = 'no associated browser'
            $statsSvc.NextResult = [PQShell.Modern.Data.PortfolioCliResult]@{ ExitCode = 0; Output = $statsJsonOk }
            $openFailRes = $statsCoord.ExportProjectStatsReportAsync().GetAwaiter().GetResult()
            $openFailFb = $statsCoord.LastFeedback

            Assert-Check '10.7 ExportProjectStatsReportAsync args, busy guard, success & failure paths' (
                $okCmd -ceq 'project-stats -NoOpen -Json' -and
                $busyDuringRun -and
                (-not $reentry.Success) -and
                $reentry.ErrorOutput -like '*already running*' -and
                $okRes.Success -and
                (-not $busyAfterOk) -and
                $okFb.Success -and
                $okFb.Message -like '*2 projects, 1 skipped*' -and
                (-not $cliFailRes.Success) -and (-not $cliFailFb.Success) -and $cliFailFb.Message -like '*collector failed*' -and
                (-not $badJsonRes.Success) -and (-not $badJsonFb.Success) -and $badJsonFb.Message -like '*could not be parsed*' -and
                (-not $noPathRes.Success) -and (-not $noPathFb.Success) -and $noPathFb.Message -like '*did not return a report path*' -and
                (-not $missingRes.Success) -and (-not $missingFb.Success) -and $missingFb.Message -like '*was not created*' -and
                (-not $openFailRes.Success) -and (-not $openFailFb.Success) -and $openFailFb.Message -like '*no associated browser*' -and
                $openedPaths.Count -eq 2 -and
                $openedPaths[0] -ceq $statsHtml
            ) "cmd=[$okCmd] busy=$busyDuringRun/$busyAfterOk opened=$($openedPaths.Count) ok=$($okFb.Message) miss=$($missingFb.Message)"
        }
        finally {
            $statsCoord.Dispose()
        }
    }
    finally {
        $coord.Dispose()
    }
}
finally {
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        try {
            Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
        }
        catch {
            # Ignore locked DLL on cleanup; temp path is unique.
        }
    }
}

$clock.Stop()
$summary = 'pqshell-telemetry: {0} check(s), {1} passed, {2} failed, {3:N2} s' -f $script:cases, ($script:cases - $script:failed), $script:failed, $clock.Elapsed.TotalSeconds
Write-Host $summary
if ($script:failed -gt 0) { exit 1 }
exit 0
