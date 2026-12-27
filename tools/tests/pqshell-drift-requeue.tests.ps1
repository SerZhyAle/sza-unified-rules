#requires -Version 7.0
<#
.SYNOPSIS
    Static source checks for drift-requeue neutral outcome parity in PQShell (CANONR-1223).
.DESCRIPTION
    Verifies every PQShell file listed in CANONR-1223 (child 3/5 of CANONR-1199,
    TASK-FLOW 0.89 section 64 item E) treats drift-requeue as neutral where required,
    uses the same tone as self-yield on summary surfaces, and keeps RouteBreakerEngine.cs
    JudgedOutcomes free of drift-requeue.
    Cases:
      1  IdleNeutralOutcomes lists (PortfolioState.vb, DaemonStateCache.vb,
         TicketFlowBoardService.cs, InboxQuizScanner.cs) contain drift-requeue
      2  TelemetryModels.cs IsNeutral checks drift-requeue
      3  PortfolioState.vb ClassifyPassOutcome returns neutral before moved/ok check
      4  PortfolioState.vb FormatPassOutcomeLabel returns Requeued
      5  PortfolioState.vb FormatPassOutcomeTooltip returns the required description
      6  DashboardControllers.cs ClassifyPassOutcome matches self-yield tone (warning)
      7  TicketTimelineService.cs IsFailure matches self-yield (returns false)
      8  ObservatorySurfaceControllers.cs ToneForOutcome matches self-yield arm
      9  RouteBreakerEngine.cs JudgedOutcomes does not contain drift-requeue
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$guiRoot = Join-Path $root 'tools\harness\portfolio\gui'
$script:failed = 0
$script:cases = 0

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

function Read-GuiFile([string]$RelPath) {
    $full = Join-Path $guiRoot $RelPath
    if (-not [IO.File]::Exists($full)) {
        throw "Missing file: $full"
    }
    return [IO.File]::ReadAllText($full)
}

function Get-FunctionBody([string]$Text, [string]$StartPattern, [string]$EndPattern) {
    $m = [regex]::Match($Text, $StartPattern, [Text.RegularExpressions.RegexOptions]::Singleline)
    if (-not $m.Success) { return '' }
    $rest = $Text.Substring($m.Index)
    $end = [regex]::Match($rest, $EndPattern)
    if (-not $end.Success) { return $rest }
    return $rest.Substring(0, $end.Index + $end.Length)
}

$portfolioState = Read-GuiFile 'src\PortfolioState.vb'
$daemonCache = Read-GuiFile 'src\Daemon\DaemonStateCache.vb'
$flowBoard = Read-GuiFile 'modern\FlowBoard\TicketFlowBoardService.cs'
$inboxQuiz = Read-GuiFile 'modern\InboxQuiz\InboxQuizScanner.cs'
$telemetryModels = Read-GuiFile 'modern\Telemetry\TelemetryModels.cs'
$dashboard = Read-GuiFile 'modern\Dashboard\DashboardControllers.cs'
$timeline = Read-GuiFile 'modern\Workbench\TicketTimelineService.cs'
$observatory = Read-GuiFile 'modern\Observatory\ObservatorySurfaceControllers.cs'
$routeBreaker = Read-GuiFile 'modern\Telemetry\RouteBreakerEngine.cs'

# Case 1: IdleNeutralOutcomes in all four files
$idleChecks = @(
    @{ Name = '1a PortfolioState.vb IdleNeutralOutcomes contains drift-requeue'; Text = $portfolioState; Pattern = 'IdleNeutralOutcomes\s+As\s+String\(\)\s*=\s*\{[^}]*"drift-requeue"[^}]*\}' },
    @{ Name = '1b DaemonStateCache.vb IdleNeutralOutcomes contains drift-requeue'; Text = $daemonCache; Pattern = 'IdleNeutralOutcomes\s+As\s+String\(\)\s*=\s*\{[^}]*"drift-requeue"[^}]*\}' },
    @{ Name = '1c TicketFlowBoardService.cs IdleNeutralOutcomes contains drift-requeue'; Text = $flowBoard; Pattern = 'IdleNeutralOutcomes\s*=\s*new\s+HashSet<string>\(\s*new\[\]\s*\{[^}]*"drift-requeue"[^}]*\}' },
    @{ Name = '1d InboxQuizScanner.cs IdleNeutralOutcomes contains drift-requeue'; Text = $inboxQuiz; Pattern = 'IdleNeutralOutcomes\s*=\s*new\s+HashSet<string>\(\s*new\[\]\s*\{[^}]*"drift-requeue"[^}]*\}' }
)
foreach ($c in $idleChecks) {
    Assert-Check $c.Name ([regex]::IsMatch($c.Text, $c.Pattern)) 'pattern not found'
}

# Case 2: TelemetryModels.cs IsNeutral
$isNeutralBody = Get-FunctionBody $telemetryModels 'public static bool IsNeutral\(' 'public static bool IsOk\('
Assert-Check '2 TelemetryModels.cs IsNeutral checks drift-requeue' `
    ($isNeutralBody -match 'string\.Equals\(\s*outcome\s*,\s*"drift-requeue"\s*,\s*StringComparison\.Ordinal\s*\)') `
    'drift-requeue check missing in IsNeutral'

# Case 3: PortfolioState.vb ClassifyPassOutcome returns neutral before moved/ok check
$classifyVb = Get-FunctionBody $portfolioState 'Public Shared Function ClassifyPassOutcome\(' 'End Function'
$idxNeutral = $classifyVb.IndexOf('s = "drift-requeue"', [StringComparison]::Ordinal)
$idxReturnNeutral = $classifyVb.IndexOf('Return "neutral"', [StringComparison]::Ordinal)
$idxMoved = $classifyVb.IndexOf('If moved OrElse s = "ok"', [StringComparison]::Ordinal)
Assert-Check '3 PortfolioState.vb ClassifyPassOutcome returns neutral before moved/ok check' `
    ($idxNeutral -ge 0 -and $idxReturnNeutral -gt $idxNeutral -and $idxMoved -gt $idxReturnNeutral) `
    "idxNeutral=$idxNeutral idxReturnNeutral=$idxReturnNeutral idxMoved=$idxMoved"

# Case 4: PortfolioState.vb FormatPassOutcomeLabel returns Requeued
$labelVb = Get-FunctionBody $portfolioState 'Public Shared Function FormatPassOutcomeLabel\(' 'End Function'
Assert-Check '4 PortfolioState.vb FormatPassOutcomeLabel returns Requeued' `
    ([regex]::IsMatch($labelVb, 'Case\s+"drift-requeue"\s*:\s*Return\s+"Requeued"')) `
    'Case "drift-requeue" : Return "Requeued" not found'

# Case 5: PortfolioState.vb FormatPassOutcomeTooltip description
$tooltipVb = Get-FunctionBody $portfolioState 'Public Shared Function FormatPassOutcomeTooltip\(' 'End Function'
$expectedDesc = 'The pass met code outside its declared domains; the ticket was widened and queued again.'
Assert-Check '5 PortfolioState.vb FormatPassOutcomeTooltip description matches' `
    ([regex]::IsMatch($tooltipVb, 'Case\s+"drift-requeue"\s*:\s*description\s*=\s*"' + [regex]::Escape($expectedDesc) + '"')) `
    'tooltip description missing or differs'

# Case 6: DashboardControllers.cs ClassifyPassOutcome same tone as self-yield (warning)
$dashClassify = Get-FunctionBody $dashboard 'public static string ClassifyPassOutcome\(' 'return "danger";\s*\}'
Assert-Check '6 DashboardControllers.cs ClassifyPassOutcome matches self-yield tone (warning)' `
    ([regex]::IsMatch($dashClassify, 'if\s*\([^)]*norm\s*==\s*"self-yield"[^)]*norm\s*==\s*"drift-requeue"[^)]*\)\s*\{\s*return\s+"warning";')) `
    'drift-requeue not in warning branch with self-yield'

# Case 7: TicketTimelineService.cs IsFailure same non-failure branch as self-yield
$timelineFail = Get-FunctionBody $timeline 'private static bool IsFailure\(' 'default:\s*return\s+true;\s*\}\s*\}'
Assert-Check '7 TicketTimelineService.cs IsFailure matches self-yield (returns false)' `
    ([regex]::IsMatch($timelineFail, 'case\s+"self-yield":\s*case\s+"drift-requeue":.*?return\s+false;', [Text.RegularExpressions.RegexOptions]::Singleline)) `
    'case "drift-requeue" not grouped with self-yield returning false'

# Case 8: ObservatorySurfaceControllers.cs ToneForOutcome same arm as self-yield
$obsTone = Get-FunctionBody $observatory 'public static ObservatoryTone ToneForOutcome\(' ';\s*\}'
Assert-Check '8 ObservatorySurfaceControllers.cs ToneForOutcome matches self-yield arm' `
    ([regex]::IsMatch($obsTone, '"partial"\s+or\s+"self-yield"\s+or\s+"drift-requeue"\s+or\s+"yield"\s+or\s+"idle"\s*=>\s*new\s+ObservatoryTone\("WarningTint",\s*"WarningInk",\s*"Warning",\s*"\[PARTIAL\]"\)')) `
    'drift-requeue not in self-yield WarningTint/[PARTIAL] arm'

# Case 9: RouteBreakerEngine.cs JudgedOutcomes must NOT gain drift-requeue
$judgedMatch = [regex]::Match($routeBreaker, 'JudgedOutcomes\s*=\s*new\s+HashSet<string>\([^)]*\)\s*\{(?<body>[^}]*)\}', [Text.RegularExpressions.RegexOptions]::Singleline)
$judgedClean = $judgedMatch.Success -and ($judgedMatch.Groups['body'].Value -notmatch 'drift-requeue')
$rbClean = $routeBreaker -notmatch 'drift-requeue'
Assert-Check '9 RouteBreakerEngine.cs JudgedOutcomes does not contain drift-requeue' `
    ($judgedClean -and $rbClean) `
    "judgedMatch=$($judgedMatch.Success) judgedClean=$judgedClean rbClean=$rbClean"

Write-Host "SUMMARY cases=$($script:cases) failed=$($script:failed)"
if ($script:failed -gt 0) { exit 1 }
exit 0
