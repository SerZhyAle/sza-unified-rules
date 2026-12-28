#requires -Version 7.0
<#
.SYNOPSIS
    Fast contract and behavioral checks for PQShell.Modern InboxQuiz pure-.NET models,
    spec parsers, non-locking portfolio scanner (CANONR-1031), atomic spec write-back
    engine, official CLI decision coordinator (CANONR-1032), Tab 1-2 approvals &
    interactive questions controllers/hooks/UI-standard guards (CANONR-1033), and Tab 3-5
    owner actions, manual device tests & external/stalled recovery (CANONR-1034), and the
    5-tab workbench host, toast feedback, InboxQuizPanelModule & ModernUiState (CANONR-1035), and
    shell wiring adapters, AI quiz escalation, glyphs, F1 help & regression checks (CANONR-1036).
.DESCRIPTION
    Compiles the InboxQuiz slice (with PQSHELL_INBOX_CORE_ONLY + PQSHELL_TERMINAL_CORE_ONLY)
    and minimal dependencies in memory via .NET 10 Add-Type (zero WPF, zero dotnet build
    subprocess). Cases:
      1  Static contract guard (#nullable enable, <= 1500 lines, zero WPF/WinForms/hex/network/
         unsafe/product literals/ellipsis; read-only file-write ban on scanner/parser/models/hooks;
         zero batch-approval or timer APIs; full W2/W3/W8 UI guard over *View.cs/*Module.cs) +
         provable-failable negative fixtures
      2  Approval 6-line card parsing (question-block sub-bullets + H2 fallback) and
         individual-only approval isolation across repos
      3  ComputeShareKey parity with _quiz-questions.ps1 Get-QuizShareKey + cross-repo shared
         Q: grouping, option/consequence/IsRecommended parsing, and distinct question separation
      4  All 9 fixed owner-action sittings, release-build agent exclusion, on-or-after date
         filtering, and owner-acts-later.json deferral fingerprint hiding & change re-appearance
      5  **Device check:** parsing, ManualTestPlatform inference (canon overlays B/A/C/D/E +
         keyword override), platform filter, and BuildHintPath
      6  BlockExternal 5-kind target parsing (winget-pr, msstore, play+listingOnly, edge, chrome,
         staging-wait skip) and all 4 StalledTicketKind detections with lift/cutoff/dropLifted
      7  Transitive FreesCount & UnblockChain across local + cross-repo Blocker: edges,
         Impact (default) vs Oldest vs Project sorting, and InboxFilterCriteria filtering
      8  Non-locking shared reads under held FileAccess.ReadWrite handles + zero file writes
      9  Approve -> Approved (overlapped real update.ps1), Request Changes (BlockQuestions, zero
         Draft window), and Reject -> Archived (real Test-ArchiveReason rule 17 check)
     10  Shared Q: across 2 repos (real Get-OpenQuizItems), restore status inference (In Progress /
         Tactical / Approved / Draft; never Draft for APPROVE:), partial narrowing, empty refusal
     11  DO: Done (full vs partial via real Get-OpenQuizItems) & DO: Defer routing to owner-acts.ps1
     12  Manual Test Pass (Verified vs Implemented via real Get-AuditEvidence) & Fail (Partial) with
         non-overwriting byte-for-byte screenshot attachments + evidence/log.md links
     13  Optimistic concurrency conflict refusal, BOM/CRLF preservation, status-header safety guard,
         external Re-check JSON parsing, stalled Resume, BuildEncodedCommand & zero batch-approve
     14  Individual-only Spec Approvals controller, 6-line summary, full Markdown binding,
         immediate write-back state transitions, reflection ban & view wiring (CANONR-1033)
     15  Shared & single Interactive Questions controller, affected ticket chips, no auto-answer
         for (Recommended), immediate write-back, partial failure retention & view wiring (CANONR-1033)
     16  Voice dictation seam hidden-when-null, live AvailabilityChanged toggle, and
         non-auto-submit dictation merging on both controllers (CANONR-1033)
     17  AI Quiz escalation (/sq <repo>:<id>), workbench, selective-session, build launcher, and
         InboxQuizHooks.Empty safe fallbacks (CANONR-1033)
     18  Owner Actions controller: 9 fixed sittings, TotalFreesCount, Done/Defer enablement,
         owner-acts.ps1 -Defer routing, voice dictation & view wiring (CANONR-1034)
     19  Manual Device Tests controller: platform chips, search filter, build launcher,
         file/clipboard PNG staging, Pass/Fail write-back, voice & view wiring (CANONR-1034)
     20  External Waits explicit-only Re-check (zero auto-network), 5 target formats,
         banner state, moved removal & AI Quiz escalation (CANONR-1034)
     21  Stalled Recovery 4 stall kinds, Resume/Workbench/Selective Session/AI Quiz routing,
         empty hooks & view wiring (CANONR-1034)
     22  5-tab badge totals, filter/sort composition (Impact/Oldest/Project), calm empty states &
         keyboard shortcuts Ctrl+1..5 / Ctrl+F / Esc / F5 (CANONR-1035)
     23  Immediate write-back toast banner state (non-color prefix, ticket ref, dismiss) & live
         tab badge decrement after child decision (CANONR-1035)
     24  ModernUiState InboxQuizPreferencesRecord backward compat, defaults, normalization &
         save/load round-trip (CANONR-1035)
     25  InboxQuizModuleController view-mode switching (workbench <-> queue), read-only
         GetCurrentSnapshot(), zero network APIs & WPF host/module static wiring (CANONR-1035)
     26  InboxQuizShellAdapters (AI quiz escalation deck+fallback, workbench opener fallback,
         read-only build launcher, InboxSummarySnapshot) & shell/glyph/help wiring (CANONR-1036)
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$inboxRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern\InboxQuiz'
$quizLib = Join-Path $repoRoot 'tools\harness\spec_catalog\_quiz-questions.ps1'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-inbox-quiz-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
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

$rxStripCs = [regex]::new('(?s)//[^\n]*|/\*.*?\*/|@"(?:""|[^"])*"|"(?:\\.|[^"\\])*"', 'Compiled')
function Remove-CsCommentsAndStrings([string]$Source) {
    return $rxStripCs.Replace($Source, {
        param($m)
        if ($m.Value[0] -eq '/') { return '' }
        return '""'
    })
}

$rxWpf = [regex]::new('\b(?:System\.Windows|PresentationFramework|PresentationCore|WindowsBase|Sza\.UiKit)\b')
$rxWinForms = [regex]::new('\b(?:System\.Windows\.Forms|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
$rxNetwork = [regex]::new('\b(?:HttpListener|TcpListener|UdpClient|Socket|WebSocket|HttpClient|WebClient|WebRequest|System\.Net\.Http|System\.Net\.Sockets)\b')
$rxFileWrite = [regex]::new('\b(?:File\.(?:WriteAll(?:Text|Lines|Bytes)?|AppendAll(?:Text|Lines)?|Delete|Move|Copy|Create)|Directory\.(?:CreateDirectory|Delete)|StreamWriter)\b|FileAccess\.(?:Write|ReadWrite)')
$rxUnsafe = [regex]::new('\bunsafe\b')
$rxHexString = [regex]::new('"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
$rxProductLiteral = [regex]::new('(?i)\b(?:FastMediaSorter|CyrFlip|PhotoSorter|SmartAlbum|FMS_|serzhyale)\b')
$rxEllipsis = [regex]::new('\.\.\.')
$rxBatchApprove = [regex]::new('(?i)\b(?:ApproveAll|BatchApprove|ApproveBatch|ApproveMultiple|ApproveMany)\b')
$rxTimers = [regex]::new('\b(?:DispatcherTimer|System\.Timers\.Timer|System\.Threading\.Timer|PeriodicTimer)\b')
$rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
$rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
$rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
$rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
$rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
$rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')

function Test-StaticContract([string]$FileName, [string]$Raw, [bool]$AllowFileWrite = $false) {
    $code = Remove-CsCommentsAndStrings $Raw
    if (-not $Raw.StartsWith('#nullable enable')) { return "$FileName must start with #nullable enable" }
    if ($Raw.Split("`n").Count -gt 1500) { return "$FileName exceeds 1500 lines" }
    if ($rxWpf.IsMatch($code)) { return "WPF reference forbidden in $FileName" }
    if ($rxWinForms.IsMatch($code)) { return "WinForms reference forbidden in $FileName" }
    if ($rxNetwork.IsMatch($code)) { return "Network API forbidden in $FileName" }
    if (-not $AllowFileWrite -and $rxFileWrite.IsMatch($code)) { return "File write API forbidden in $FileName" }
    if ($rxUnsafe.IsMatch($code)) { return "unsafe keyword forbidden in $FileName" }
    if ($rxHexString.IsMatch($Raw)) { return "Raw hex literal forbidden in $FileName" }
    if ($rxProductLiteral.IsMatch($Raw)) { return "Product literal forbidden in $FileName" }
    if ($rxEllipsis.IsMatch($Raw)) { return "House style violation ('...') in $FileName; use '..'" }
    if ($rxBatchApprove.IsMatch($code)) { return "Batch approval API forbidden in $FileName" }
    if ($rxTimers.IsMatch($code)) { return "Background timer forbidden in $FileName" }
    return ''
}

function Test-UiStaticContract([string]$FileName, [string]$Raw) {
    $code = Remove-CsCommentsAndStrings $Raw
    if (-not $Raw.StartsWith('#nullable enable')) { return "$FileName must start with #nullable enable" }
    if ($Raw.Split("`n").Count -gt 1500) { return "$FileName exceeds 1500 lines" }
    if ($rxW2Control.IsMatch($code)) { return "W2-control violation in $FileName" }
    if ($rxW2Template.IsMatch($code)) { return "W2-template violation in $FileName" }
    if ($rxW2KitStyle.IsMatch($Raw)) { return "W2-kit-style violation in $FileName" }
    if ($rxW2WinSub.IsMatch($code)) { return "W2-window-subclass violation in $FileName" }
    if ($rxW3Colour.IsMatch($Raw)) { return "W3-colour/hex violation in $FileName" }
    if ($rxW8WinForms.IsMatch($code)) { return "W8-winforms violation in $FileName" }
    if ($rxNetwork.IsMatch($code)) { return "Network API forbidden in $FileName" }
    if ($rxUnsafe.IsMatch($code)) { return "unsafe keyword forbidden in $FileName" }
    if ($rxProductLiteral.IsMatch($Raw)) { return "Product literal forbidden in $FileName" }
    if ($rxEllipsis.IsMatch($Raw)) { return "House style violation ('...') in $FileName; use '..'" }
    if ($rxBatchApprove.IsMatch($code)) { return "Batch approval API forbidden in $FileName" }
    if ($rxTimers.IsMatch($code)) { return "Background timer forbidden in $FileName" }
    return ''
}

$modelsPath = Join-Path $inboxRoot 'InboxQuizModels.cs'
$parserPath = Join-Path $inboxRoot 'InboxQuizSpecParser.cs'
$scannerPath = Join-Path $inboxRoot 'InboxQuizScanner.cs'
$writerPath = Join-Path $inboxRoot 'InboxQuizSpecWriter.cs'
$decisionPath = Join-Path $inboxRoot 'InboxQuizDecisionService.cs'
$hooksPath = Join-Path $inboxRoot 'InboxQuizHooks.cs'
$approvalsViewPath = Join-Path $inboxRoot 'SpecApprovalsTabView.cs'
$questionsViewPath = Join-Path $inboxRoot 'InteractiveQuestionsTabView.cs'
$ownerActionsViewPath = Join-Path $inboxRoot 'OwnerActionsTabView.cs'
$manualTestsViewPath = Join-Path $inboxRoot 'ManualTestsTabView.cs'
$externalStalledViewPath = Join-Path $inboxRoot 'ExternalAndStalledTabView.cs'
$workbenchViewPath = Join-Path $inboxRoot 'InboxWorkbenchView.cs'
$panelModulePath = Join-Path $inboxRoot 'InboxQuizPanelModule.cs'
$shellAdaptersPath = Join-Path $inboxRoot 'InboxQuizShellAdapters.cs'
$modernRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern'
$modernStatePath = Join-Path $modernRoot 'State\ModernUiState.cs'
$kitHostPath = Join-Path $modernRoot 'Host\PqKitHost.cs'
$glyphsPath = Join-Path $modernRoot 'Host\PqKitGlyphs.cs'
$registryPath = Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'
$descriptorPath = Join-Path $modernRoot 'Modules\PqModuleDescriptor.cs'
$shellWindowPath = Join-Path $modernRoot 'Ui\ModernShellWindow.cs'
$helpTopicsPath = Join-Path $modernRoot 'Help\PqContextHelpTopics.cs'
$helpCatalogPath = Join-Path $modernRoot 'Help\PqContextHelpCatalog.cs'
$queueModulePath = Join-Path $modernRoot 'Ui\Panels\QueuePanelModule.cs'
$dataRoot = Join-Path $modernRoot 'Data'
$portfolioModelsPath = Join-Path $dataRoot 'PortfolioModels.cs'
$portfolioServiceIfacePath = Join-Path $dataRoot 'IPortfolioDataService.cs'
$richSurfaceIfacePath = Join-Path $modernRoot 'Surfaces\IRichSurfaceHost.cs'
$markdownModelPath = Join-Path $modernRoot 'Surfaces\MarkdownDocumentModel.cs'
$depGraphModelsPath = Join-Path $modernRoot 'Workbench\DependencyGraphModels.cs'
$workbenchDocPath = Join-Path $modernRoot 'Workbench\TicketWorkbenchDocument.cs'
$actionStripPath = Join-Path $modernRoot 'Workbench\TicketActionStripController.cs'
$voiceBarPath = Join-Path $modernRoot 'Terminal\TerminalVoiceReplyBar.cs'
$harnessRoot = Join-Path $repoRoot 'tools\harness'
$ownerActsScript = Join-Path $harnessRoot 'portfolio\owner-acts.ps1'
$extBlocksScript = Join-Path $harnessRoot 'spec_catalog\check-external-blocks.ps1'
$updateScript = Join-Path $harnessRoot 'spec_catalog\update.ps1'
$readOnlyFiles = @('InboxQuizModels.cs', 'InboxQuizSpecParser.cs', 'InboxQuizScanner.cs', 'InboxQuizHooks.cs', 'InboxQuizShellAdapters.cs')
$pureNetFiles = @('InboxQuizModels.cs', 'InboxQuizSpecParser.cs', 'InboxQuizScanner.cs', 'InboxQuizSpecWriter.cs', 'InboxQuizDecisionService.cs', 'InboxQuizHooks.cs', 'InboxQuizShellAdapters.cs')

function Write-Text([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if (-not [IO.Directory]::Exists($dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $Content, $utf8)
}

function Write-TextWithFormat([string]$Path, [string]$Content, [bool]$Bom, [bool]$CrLf) {
    $dir = Split-Path -Parent $Path
    if (-not [IO.Directory]::Exists($dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
    $normalized = $Content.Replace("`r`n", "`n").Replace("`r", "`n")
    $formatted = if ($CrLf) { $normalized.Replace("`n", "`r`n") } else { $normalized }
    [IO.File]::WriteAllText($Path, $formatted, [Text.UTF8Encoding]::new($Bom))
}

function Read-LedgerRow([string]$RepoDir, [string]$TicketId) {
    $active = Join-Path $RepoDir 'PLAN\spec-catalog.jsonl'
    $archive = Join-Path $RepoDir 'PLAN\spec-catalog-archive.jsonl'
    foreach ($p in @($active, $archive)) {
        if (-not [IO.File]::Exists($p)) { continue }
        foreach ($line in [IO.File]::ReadAllLines($p, $utf8)) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            $row = $line | ConvertFrom-Json
            if ($row.id -ceq $TicketId) { return $row }
        }
    }
    return $null
}

function New-ThrowawayRepo([string]$Dir, [string]$Id, [string]$Name, [string]$Status, [string]$StatusNote, [string]$SpecBody, [string]$Today, [bool]$Bom = $false, [bool]$CrLf = $false) {
    $profileJson = '{"grammar":{"ticketIdPattern":"^(?:ALPA|BETA)-\\d{4}$","specFilePattern":"^PLAN/(DONE/)?(?:ALPA|BETA)-\\d{4}_(?!spec_)"},"probes":{"enabled":false}}'
    Write-Text (Join-Path $Dir '.sza-profile.json') $profileJson
    $specRel = "PLAN/${Id}_${Name}.md"
    $specFull = Join-Path $Dir ($specRel -replace '/', '\')
    Write-TextWithFormat $specFull $SpecBody $Bom $CrLf
    $row = [ordered]@{
        id = $Id; name = $Name; title = $Name; status = $Status; priority = 50
        file = $specRel; created = $Today; updated = "$Today 10:00"
    }
    if ($StatusNote) { $row['statusNote'] = $StatusNote }
    Write-Text (Join-Path $Dir 'PLAN\spec-catalog.jsonl') (($row | ConvertTo-Json -Compress) + "`n")
    return $specFull
}

$savedNoProj = $env:SZA_PQ_NO_PROJECTION
$savedSkipQueue = $env:SZA_SKIP_RELEASE_QUEUE
$savedExtStub = $env:SZA_EXT_BLOCKS_STUB

try {
    Run-Case '1. Static pure-.NET & W2/W3/W8 UI contract guard + negative fixtures' {
        $files = @(Get-ChildItem -LiteralPath $inboxRoot -Filter '*.cs' -File | Sort-Object Name)
        Assert-That ($files.Count -ge 14) "Expected >= 14 .cs files in InboxQuiz/, got $($files.Count)"
        foreach ($reqName in @('InboxQuizModels.cs', 'InboxQuizSpecParser.cs', 'InboxQuizScanner.cs', 'InboxQuizSpecWriter.cs', 'InboxQuizDecisionService.cs', 'InboxQuizHooks.cs', 'InboxQuizShellAdapters.cs', 'SpecApprovalsTabView.cs', 'InteractiveQuestionsTabView.cs', 'OwnerActionsTabView.cs', 'ManualTestsTabView.cs', 'ExternalAndStalledTabView.cs', 'InboxWorkbenchView.cs', 'InboxQuizPanelModule.cs')) {
            Assert-That (($files.Name -contains $reqName)) "Missing required file $reqName in InboxQuiz/"
        }
        foreach ($f in $files) {
            $raw = [IO.File]::ReadAllText($f.FullName)
            if ($pureNetFiles -contains $f.Name) {
                $allowWrite = $readOnlyFiles -notcontains $f.Name
                $err = Test-StaticContract $f.Name $raw $allowWrite
            }
            else {
                $err = Test-UiStaticContract $f.Name $raw
            }
            Assert-That ($err -eq '') $err
        }
        $scannerRaw = [IO.File]::ReadAllText($scannerPath)
        Assert-That ($scannerRaw.Contains('FileShare.ReadWrite | FileShare.Delete')) 'InboxQuizScanner must use FileShare.ReadWrite | FileShare.Delete'
        $writerRaw = [IO.File]::ReadAllText($writerPath)
        Assert-That ($writerRaw.Contains('AssertStatusHeaderUnchanged')) 'InboxQuizSpecWriter must enforce AssertStatusHeaderUnchanged'

        # Negative fixture check: pure-.NET and UI guards must actually catch violations.
        Assert-That ((Test-StaticContract 'Bad.cs' "#nullable enable`nusing System.Windows;").Contains('WPF')) 'Guard missed WPF'
        Assert-That ((Test-StaticContract 'Bad.cs' "#nullable enable`nvar c = `"#FF00AA`";").Contains('hex')) 'Guard missed hex'
        Assert-That ((Test-StaticContract 'Bad.cs' "#nullable enable`nFile.WriteAllText(`"a`", `"b`");").Contains('write')) 'Guard missed File.WriteAllText'
        Assert-That ((Test-StaticContract 'Bad.cs' "#nullable enable`n// wait...").Contains('House style')) 'Guard missed ellipsis'
        Assert-That ((Test-StaticContract 'Bad.cs' "#nullable enable`npublic void ApproveAll() {}" $true).Contains('Batch approval')) 'Guard missed ApproveAll'
        Assert-That ((Test-StaticContract 'Bad.cs' "#nullable enable`nSystem.Threading.Timer t;" $true).Contains('timer')) 'Guard missed timer'

        Assert-That ((Test-UiStaticContract 'BadView.cs' "#nullable enable`nvar b = new Button();").Contains('W2-control')) 'UI guard missed W2-control'
        Assert-That ((Test-UiStaticContract 'BadView.cs' "#nullable enable`nvar t = new DataTemplate();").Contains('W2-template')) 'UI guard missed W2-template'
        Assert-That ((Test-UiStaticContract 'BadView.cs' "#nullable enable`nvar k = `"Kit.PrimaryButton`";").Contains('W2-kit-style')) 'UI guard missed W2-kit-style'
        Assert-That ((Test-UiStaticContract 'BadView.cs' "#nullable enable`npublic class MyWin : KitWindow {}").Contains('W2-window-subclass')) 'UI guard missed W2-window-subclass'
        Assert-That ((Test-UiStaticContract 'BadView.cs' "#nullable enable`nvar c = `"#AABBCC`";").Contains('W3-colour')) 'UI guard missed W3-colour hex'
        Assert-That ((Test-UiStaticContract 'BadView.cs' "#nullable enable`nvar c = Colors.Red;").Contains('W3-colour')) 'UI guard missed W3-colour Colors'
        Assert-That ((Test-UiStaticContract 'BadView.cs' "#nullable enable`nMessageBox.Show(`"hi`");").Contains('W8-winforms')) 'UI guard missed W8-winforms'
        Assert-That ((Test-UiStaticContract 'BadView.cs' "#nullable enable`npublic void BatchApprove() {}").Contains('Batch approval')) 'UI guard missed BatchApprove'
        Assert-That ((Test-UiStaticContract 'BadView.cs' "#nullable enable`n// wait...").Contains('House style')) 'UI guard missed ellipsis'
    }

    # Compile pure-.NET sources + tiny test doubles once in memory (same warning-as-error set as PQShell.Modern.csproj).
    $mockHelperPath = Join-Path $scratch 'InboxQuizTestDoubles.cs'
    Write-Text $mockHelperPath @'
#nullable enable
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.InboxQuiz;
using PQShell.Modern.Workbench;

namespace PQShell.Modern.Terminal
{
    public sealed class TerminalSessionMetadataStub
    {
        public string ProjectKey { get; set; } = string.Empty;
    }

    public sealed class TerminalSession
    {
        public string SessionId { get; set; } = "stub-session";
        public TerminalSessionMetadataStub Metadata { get; } = new TerminalSessionMetadataStub();
        public bool IsAlive { get; set; }
        public void WriteInput(string data, string source = "user") { }
    }
}

public sealed class DelegateCliRunner : IInboxCliRunner
{
    private readonly Func<InboxCliRequest, InboxCliResult> _handler;
    public DelegateCliRunner(Func<InboxCliRequest, InboxCliResult> handler) { _handler = handler; }
    public Task<InboxCliResult> RunAsync(InboxCliRequest request, CancellationToken ct = default)
        => Task.FromResult(_handler(request));
}

public sealed class TestCliRunner : IInboxCliRunner
{
    public List<string> Calls { get; } = new List<string>();
    public Task<InboxCliResult> RunAsync(InboxCliRequest request, CancellationToken ct = default)
    {
        Calls.Add(System.IO.Path.GetFileName(request.ScriptPath) + " " + string.Join(" ", request.Arguments));
        return Task.FromResult(new InboxCliResult { ExitCode = 0, Output = "released" });
    }
}

public sealed class MockAiQuizEscalator : IInboxAiQuizEscalator
{
    public List<InboxAiQuizEscalationRequest> Requests { get; } = new List<InboxAiQuizEscalationRequest>();
    public Task<InboxAiQuizEscalationResult> EscalateAsync(InboxAiQuizEscalationRequest request, CancellationToken ct = default)
    {
        Requests.Add(request);
        return Task.FromResult(InboxAiQuizEscalationResult.Succeeded("Opened quiz for " + request.Target, "quiz-1"));
    }
}

public sealed class MockTicketWorkbenchOpener : ITicketWorkbenchOpener
{
    public List<string> Opened { get; } = new List<string>();
    public bool OpenTicket(string repoKey, string ticketId, string? specPath = null)
    {
        Opened.Add(repoKey + ":" + ticketId + "|" + (specPath ?? string.Empty));
        return true;
    }
}

public sealed class MockSelectiveSessionLauncher : ISelectiveSessionLauncher
{
    public List<SelectiveSessionRequest> Requests { get; } = new List<SelectiveSessionRequest>();
    public Task<SelectiveSessionLaunchResult> LaunchAsync(SelectiveSessionRequest request, CancellationToken ct)
    {
        Requests.Add(request);
        return Task.FromResult(new SelectiveSessionLaunchResult { Launched = true, Message = "Launched " + request.Target });
    }
}

public sealed class MockBuildLauncher : IInboxBuildLauncher
{
    public List<InboxBuildLaunchRequest> Requests { get; } = new List<InboxBuildLaunchRequest>();
    public Task<InboxBuildLaunchResult> OpenBuildOrFolderAsync(InboxBuildLaunchRequest request, CancellationToken ct = default)
    {
        Requests.Add(request);
        return Task.FromResult(InboxBuildLaunchResult.Succeeded(request.BuildHintPath, "Opened build"));
    }
}

public sealed class MockVoiceInputProvider : PQShell.Modern.Terminal.IVoiceInputProvider
{
    private bool _isAvailable;
    public string ProviderId => "mock-voice";
    public string DisplayName => "Mock Voice";
    public bool IsAvailable
    {
        get => _isAvailable;
        set
        {
            if (_isAvailable != value)
            {
                _isAvailable = value;
                AvailabilityChanged?.Invoke(this, value);
            }
        }
    }
    public string NextText { get; set; } = "voice note text";
    public bool CancelCalled { get; private set; }
    public int CaptureCalls { get; private set; }
    public event EventHandler<bool>? AvailabilityChanged;
    public event EventHandler<PQShell.Modern.Terminal.VoiceDictationStatusEventArgs>? StatusChanged;
    public Task<PQShell.Modern.Terminal.VoiceDictationResult> CaptureOnceAsync(PQShell.Modern.Terminal.VoiceDictationRequest request, CancellationToken cancellationToken = default)
    {
        CaptureCalls++;
        StatusChanged?.Invoke(this, new PQShell.Modern.Terminal.VoiceDictationStatusEventArgs(PQShell.Modern.Terminal.VoiceInputState.Listening, 0.5, TimeSpan.FromSeconds(1)));
        return Task.FromResult(PQShell.Modern.Terminal.VoiceDictationResult.FromText(NextText));
    }
    public void CancelActiveCapture() { CancelCalled = true; }
}

public sealed class TestPortfolioDataService : IPortfolioDataService
{
    public List<string> HoldCalls { get; } = new List<string>();
    public string PortfolioRoot => string.Empty;
    public string DataSourceName => "test";
    public Task<PortfolioSnapshot> GetSnapshotAsync(int recentPassLimit = 30, CancellationToken ct = default) => throw new NotImplementedException();
    public Task<IReadOnlyList<PortfolioRepoItem>> GetRepositoriesAsync(CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioQueueSnapshot> GetQueueAsync(CancellationToken ct = default) => throw new NotImplementedException();
    public Task<IReadOnlyList<PortfolioWorkerItem>> GetWorkersAsync(CancellationToken ct = default) => throw new NotImplementedException();
    public Task<IReadOnlyList<PortfolioPassItem>> GetRecentPassesAsync(int count = 30, CancellationToken ct = default) => throw new NotImplementedException();
    public Task<IReadOnlyList<PortfolioProviderItem>> GetProvidersAsync(CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioStopState> GetStopStateAsync(CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioReleasesSnapshot> GetReleasesAsync(bool probe = false, CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioDryRunSnapshot> RunDryRunPreviewAsync(CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioCliResult> PauseAsync(CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioCliResult> ResumeAsync(CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioCliResult> StopAsync(string? level = null, string? targetKind = null, string? target = null, CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioCliResult> HoldRepositoryAsync(string repoKey, bool hold, CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioCliResult> HoldTargetAsync(string target, bool hold, CancellationToken ct = default)
    {
        HoldCalls.Add(target + ":" + (hold ? "hold" : "release"));
        return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "released" });
    }
    public Task<PortfolioCliResult> PinTicketAsync(string repoKey, string ticketId, bool pin, CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioCliResult> ArrangeQueueAsync(CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioCliResult> RankProjectsAsync(IReadOnlyList<string> orderedRepoKeys, CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioCliResult> RunTicketNowAsync(string target, CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioCliResult> SyncQueueAsync(CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioCliResult> DraftSpecAsync(DraftSpecRequest request, CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioCliResult> UpdateTicketStatusAsync(string repoKey, string ticketId, string newStatus, string? statusNote = null, string? expectedStatus = null, CancellationToken ct = default) => throw new NotImplementedException();
    public Task<PortfolioCliResult> RunPqCommandAsync(IReadOnlyList<string> arguments, CancellationToken ct = default) => throw new NotImplementedException();
    public string? FindTicketSpecPath(string repoKey, string ticketId) => null;
    public string? GetProjectTicketQueuePath(string repoKey) => null;
    public string? GetProjectReleaseNotesPath(PortfolioReleaseRepoItem releaseRepo) => null;
}
'@
    $savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
    $env:PQSHELL_FILEDO_DISABLE = '1'
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $repoRoot -ScratchDir $scratch
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $repoRoot
    $refs = @(
        'System.Text.Json', 'System.Text.RegularExpressions', 'System.Collections', 'System.Linq',
        'System.Runtime', 'System.Memory', 'System.Text.Encoding.Extensions', 'System.Security.Cryptography',
        'System.Threading', 'System.Threading.Thread', 'System.Threading.Tasks', 'System.Diagnostics.Process', 'System.ComponentModel.Primitives',
        'System.Runtime.Extensions', 'System.IO.FileSystem', 'System.ObjectModel', 'netstandard'
    ) + $feSupport.ExtraRefs + $atomicSupport.ExtraRefs
    $srcPaths = @(
        $modernStatePath,
        $portfolioModelsPath, $portfolioServiceIfacePath,
        $richSurfaceIfacePath, $markdownModelPath,
        $depGraphModelsPath, $workbenchDocPath, $actionStripPath,
        $voiceBarPath,
        $modelsPath, $parserPath, $scannerPath, $writerPath, $decisionPath,
        $hooksPath, $shellAdaptersPath, $approvalsViewPath, $questionsViewPath,
        $ownerActionsViewPath, $manualTestsViewPath, $externalStalledViewPath,
        $workbenchViewPath, $panelModulePath,
        $feSupport.BridgeSourcePath,
        $mockHelperPath
    )
    Add-Type -Path $srcPaths -ReferencedAssemblies $refs -CompilerOptions @('/define:PQSHELL_INBOX_CORE_ONLY;PQSHELL_TERMINAL_CORE_ONLY', '/nullable:enable', '/warnaserror:CS0108,CS0162,CS0164,CS0168,CS0219,CS0414,CS0649,CS1998') -ErrorAction Stop

    $today = Get-Date -Format 'yyyy-MM-dd'
    $pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
    $e2ePf = Join-Path $scratch 'e2e-pf'
    $env:SZA_PQ_NO_PROJECTION = '1'
    $env:SZA_SKIP_RELEASE_QUEUE = '1'
    $writer = [PQShell.Modern.InboxQuiz.InboxQuizSpecWriter]::new($null)

    # Start the one real DefaultInboxCliRunner (pwsh.exe) call immediately so it overlaps with Cases 2-8.
    $rApprove = Join-Path $scratch 'e2e-approve'
    $sApprove = New-ThrowawayRepo $rApprove 'ALPA-0001' 'app-spec' 'BlockQuestions' 'APPROVE: Ship unified inbox' @"
# ALPA-0001_app-spec

**Status:** BlockQuestions
**Status note:** APPROVE: Ship unified inbox
<!-- BlockQuestions entered: $today -->

### 3.3 Owner inputs (Approval gate)

- **Related tickets:** none
- **APPROVE:** Ship unified inbox

### Questions (v1, $today)

- APPROVE: Ship unified inbox
"@ $today -Bom $true -CrLf $true
    $realCliRunner = [PQShell.Modern.InboxQuiz.DefaultInboxCliRunner]::new($pwshExe)
    $realSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $realCliRunner, $writer, $null, $null)
    $appItem = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem]@{ Repo = 'app'; TicketId = 'ALPA-0001'; TicketRef = 'app:ALPA-0001'; SpecPath = $sApprove; SummaryLine = 'Ship unified inbox'; StatusNote = 'APPROVE: Ship unified inbox' }
    $tApprove = $realSvc.ApproveSpecAsync($appItem, 'Looks good', $null, $rApprove, [Threading.CancellationToken]::None)

    $fixedNow = [DateTimeOffset]::Parse('2026-12-25T12:00:00Z')
    $scanner = [PQShell.Modern.InboxQuiz.InboxQuizScanner]::new([Func[DateTimeOffset]]{ return $fixedNow })

    Run-Case '2. Approval 6-line parsing (block + H2 fallback) & individual isolation' {
        $pf = Join-Path $scratch 'case2-pf'
        $rA = Join-Path $scratch 'case2-alpha'
        $rB = Join-Path $scratch 'case2-beta'

        $specA = @"
# ALPA-0001_idea

**Status:** BlockQuestions
**Status note:** APPROVE: Ship unified search
<!-- BlockQuestions entered: 2026-12-20 -->

### 3.3 Owner inputs (Approval gate)

- **APPROVE:** Ship unified search

### Questions (v1, 2026-12-20)

- APPROVE: Ship unified search
  - What it is: Fast cross-view search bar.
  - Who needs it: Power users jumping across panels.
  - What the user will see: Single search input with live matches.
  - What is not included: Regex query syntax.
  - Size and main risk: Small; keeping debounce snappy.
  - Open choices: Instant filter vs Enter (recommended: instant).
"@
        $specB = @"
# BETA-0001_idea

**Status:** BlockQuestions
**Status note:** APPROVE: Ship unified search
<!-- BlockQuestions entered: 2026-12-21 -->

## 1. What it is
Fallback description for unified search.

## 2. Who needs it
Operators working across multiple queues.

## 3. How it will look and work
Unified toolbar input showing matching rows.

## 4. What stays as it is and what is deliberately not included
Legacy filters remain unchanged.

## 5. What it costs
Medium size with minimal regression risk.

## 7. Open choices
Instant filter recommended over submit button.

### 3.3 Owner inputs (Approval gate)

- **APPROVE:** Ship unified search
"@
        Write-Text (Join-Path $rA 'PLAN\ALPA-0001_idea.md') $specA
        Write-Text (Join-Path $rB 'PLAN\BETA-0001_idea.md') $specB
        Write-Text (Join-Path $rA 'PLAN\spec-catalog.jsonl') '{"id":"ALPA-0001","name":"idea","title":"Unified Search Alpha","status":"BlockQuestions","statusNote":"APPROVE: Ship unified search","priority":60,"updated":"2026-12-20 10:00","file":"PLAN/ALPA-0001_idea.md"}'
        Write-Text (Join-Path $rB 'PLAN\spec-catalog.jsonl') '{"id":"BETA-0001","name":"idea","title":"Unified Search Beta","status":"BlockQuestions","statusNote":"APPROVE: Ship unified search","priority":50,"updated":"2026-12-21 10:00","file":"PLAN/BETA-0001_idea.md"}'
        Write-Text (Join-Path $pf 'repos.json') ('{"repos":[{"key":"alpha","path":' + (ConvertTo-Json $rA) + '},{"key":"beta","path":' + (ConvertTo-Json $rB) + '}]}')

        $snap = $scanner.Scan($pf, $null)
        Assert-That ($snap.SpecApprovals.Count -eq 2) "Expected 2 isolated approval cards, got $($snap.SpecApprovals.Count)"
        Assert-That ($snap.QuestionGroups.Count -eq 0) "Approvals must never enter QuestionGroups, got $($snap.QuestionGroups.Count)"
        $cardA = $snap.SpecApprovals | Where-Object { $_.TicketRef -eq 'alpha:ALPA-0001' }
        $cardB = $snap.SpecApprovals | Where-Object { $_.TicketRef -eq 'beta:BETA-0001' }
        Assert-That ($cardA.WhatItIs -eq 'Fast cross-view search bar.') "Block WhatItIs mismatch: $($cardA.WhatItIs)"
        Assert-That ($cardA.WhoNeedsIt -eq 'Power users jumping across panels.') 'Block WhoNeedsIt mismatch'
        Assert-That ($cardA.WhatUserWillSee -eq 'Single search input with live matches.') 'Block WhatUserWillSee mismatch'
        Assert-That ($cardA.NotIncluded -eq 'Regex query syntax.') 'Block NotIncluded mismatch'
        Assert-That ($cardA.SizeAndRisk -eq 'Small; keeping debounce snappy.') 'Block SizeAndRisk mismatch'
        Assert-That ($cardA.OpenChoices -like '*instant*') 'Block OpenChoices mismatch'
        Assert-That ($cardB.WhatItIs -like 'Fallback description*') "H2 fallback WhatItIs mismatch: $($cardB.WhatItIs)"
        Assert-That ($cardB.OpenChoices -like 'Instant filter*') 'H2 fallback OpenChoices mismatch'
    }

    Run-Case '3. ComputeShareKey parity with _quiz-questions.ps1 + cross-repo Q grouping' {
        . $quizLib
        $prefixes = [string[]]@('ALPA-', 'BETA-', 'S', 'T')
        $samples = @(
            'Should `ALPA-0042` keep **legacy** mode?  ',
            'Should beta:BETA-0199_foo-bar keep legacy mode.',
            'Compare T0012 and S0345 output format!'
        )
        foreach ($s in $samples) {
            $psKey = Get-QuizShareKey -Text $s -IdPrefixes $prefixes
            $csKey = [PQShell.Modern.InboxQuiz.InboxQuizSpecParser]::ComputeShareKey($s, $prefixes)
            Assert-That ($psKey -ceq $csKey) "ShareKey mismatch for '$s': PS='$psKey' CS='$csKey'"
        }

        $pf = Join-Path $scratch 'case3-pf'
        $rA = Join-Path $scratch 'case3-alpha'
        $rB = Join-Path $scratch 'case3-beta'
        Write-Text (Join-Path $rA 'PLAN\ALPA-0010_q.md') @"
# ALPA-0010_q
**Status:** BlockQuestions
<!-- BlockQuestions entered: 2026-12-22 -->
### Questions (v1, 2026-12-22)
- Q: Should ALPA-0010 use strict JSON validation?
  - Strict - Fail immediately on unknown fields (recommended)
  - Lenient - Ignore unknown fields
- Q: Should ALPA-0010 also emit XML?
"@
        Write-Text (Join-Path $rB 'PLAN\BETA-0020_q.md') @"
# BETA-0020_q
**Status:** BlockQuestions
<!-- BlockQuestions entered: 2026-12-22 -->
### Questions (v1, 2026-12-22)
- Q: Should **BETA-0020** use strict JSON validation?
"@
        Write-Text (Join-Path $rA 'PLAN\spec-catalog.jsonl') '{"id":"ALPA-0010","name":"q","title":"Strict Alpha","status":"BlockQuestions","statusNote":"Q: Should ALPA-0010 use strict JSON validation?","priority":40,"updated":"2026-12-22 09:00","file":"PLAN/ALPA-0010_q.md"}'
        Write-Text (Join-Path $rB 'PLAN\spec-catalog.jsonl') '{"id":"BETA-0020","name":"q","title":"Strict Beta","status":"BlockQuestions","statusNote":"Q: Should BETA-0020 use strict JSON validation?","priority":70,"updated":"2026-12-20 09:00","file":"PLAN/BETA-0020_q.md"}'
        Write-Text (Join-Path $pf 'repos.json') ('{"repos":[{"key":"alpha","path":' + (ConvertTo-Json $rA) + '},{"key":"beta","path":' + (ConvertTo-Json $rB) + '}]}')

        $snap = $scanner.Scan($pf, $null)
        Assert-That ($snap.QuestionGroups.Count -eq 2) "Expected 2 question groups, got $($snap.QuestionGroups.Count)"
        $shared = $snap.QuestionGroups | Where-Object { $_.IsShared }
        Assert-That ($null -ne $shared) 'Expected one shared question group'
        Assert-That ($shared.AffectedTickets.Count -eq 2) 'Shared group must list both tickets'
        Assert-That ($shared.MaxPriority -eq 70) "Expected max priority 70, got $($shared.MaxPriority)"
        Assert-That ($shared.Options.Count -eq 2) "Expected 2 parsed options, got $($shared.Options.Count)"
        Assert-That ($shared.Options[0].IsRecommended -and $shared.Options[0].Label -eq 'Strict') 'First option should be recommended Strict'
        Assert-That ($shared.Options[0].Consequence -like 'Fail immediately*') 'Option consequence mismatch'
    }

    Run-Case '4. 9 fixed sittings, release-build exclusion, on-or-after & deferral fingerprint' {
        $parser = [PQShell.Modern.InboxQuiz.InboxQuizSpecParser]
        $cases = @(
            @{ text = 'Start release with owner go 2026-12-20'; kind = 'Go' },
            @{ text = 'Submit package to the store and publish'; kind = 'Release' },
            @{ text = 'Pay billing invoice for $25 credit'; kind = 'Money' },
            @{ text = 'Sign in to console and rotate api key'; kind = 'Account' },
            @{ text = 'Grant UAC permission to proceed'; kind = 'Permission' },
            @{ text = 'Turn on opt-in switch left off'; kind = 'Switch' },
            @{ text = 'Listen by ear on your real phone outdoor'; kind = 'Physical' },
            @{ text = 'Delete old cache directory'; kind = 'Destructive' },
            @{ text = 'Review obscure legacy item'; kind = 'Unsorted' }
        )
        foreach ($c in $cases) {
            $got = $parser::ClassifySitting($c.text).ToString()
            Assert-That ($got -eq $c.kind) "Sitting mismatch for '$($c.text)': expected $($c.kind), got $got"
        }
        $rbClass = $parser::ClassifyOwnerAct('Test the release build on staging VM')
        Assert-That (-not $rbClass.IsOwner) 'release build on staging VM must classify as agent work'
        Assert-That ($parser::ParseNotBeforeDate('Check again on or after 2026-12-30') -eq '2026-12-30') 'NotBefore parse mismatch'

        $pf = Join-Path $scratch 'case4-pf'
        $rA = Join-Path $scratch 'case4-alpha'
        $dueText = 'Sign in to console and verify token'
        $futureText = 'Verify store listing on or after 2027-01-15'
        Write-Text (Join-Path $rA 'PLAN\ALPA-0101_due.md') "# due`n**Status:** BlockQuestions`n<!-- BlockQuestions entered: 2026-12-20 -->`n### 3.3 Owner inputs (Approval gate)`n- **DO:** $dueText`n"
        Write-Text (Join-Path $rA 'PLAN\ALPA-0102_future.md') "# future`n**Status:** BlockQuestions`n<!-- BlockQuestions entered: 2026-12-20 -->`n### 3.3 Owner inputs (Approval gate)`n- **DO:** $futureText`n"
        Write-Text (Join-Path $rA 'PLAN\spec-catalog.jsonl') (@(
            ('{"id":"ALPA-0101","name":"due","title":"Due Act","status":"BlockQuestions","statusNote":"DO: ' + $dueText + '","priority":50,"updated":"2026-12-20 10:00","file":"PLAN/ALPA-0101_due.md"}'),
            ('{"id":"ALPA-0102","name":"future","title":"Future Act","status":"BlockQuestions","statusNote":"DO: ' + $futureText + '","priority":50,"updated":"2026-12-20 10:00","file":"PLAN/ALPA-0102_future.md"}')
        ) -join "`n")
        Write-Text (Join-Path $pf 'repos.json') ('{"repos":[{"key":"alpha","path":' + (ConvertTo-Json $rA) + '}]}')

        $snap1 = $scanner.Scan($pf, $null)
        Assert-That ($snap1.Counts.OwnerActions -eq 1) "Future action should be hidden, expected 1 due action, got $($snap1.Counts.OwnerActions)"
        $fp = $snap1.OwnerSittings[0].Items[0].DeferFingerprint
        Assert-That ($fp.Length -eq 8) "Expected 8-char fingerprint, got '$fp'"

        # Exact owner-acts.ps1 formula check: hash(status + \n + note + \n + act + \n + ref)
        $expectedRaw = "BlockQuestions`nDO: $dueText`n$dueText`nalpha:ALPA-0101"
        $expectedFp = $parser::ComputeShortHash($expectedRaw)
        Assert-That ($fp -ceq $expectedFp) "Fingerprint mismatch: expected $expectedFp, got $fp"

        # Hide via owner-acts-later.json, then verify re-appearance on changed note.
        Write-Text (Join-Path $pf 'owner-acts-later.json') ('{"alpha:ALPA-0101":"' + $fp + '"}')
        $snap2 = $scanner.Scan($pf, $null)
        Assert-That ($snap2.Counts.OwnerActions -eq 0 -and $snap2.Counts.DeferredOwnerActions -eq 1) 'Deferred item must be hidden and counted'

        $filterInc = [PQShell.Modern.InboxQuiz.InboxFilterCriteria]::new()
        $filterInc.IncludeDeferredOwnerActions = $true
        $filterInc.IncludeNotYetDueOwnerActions = $true
        $snap3 = $scanner.Scan($pf, $filterInc)
        $allItems = @($snap3.OwnerSittings | ForEach-Object { $_.Items })
        Assert-That ($allItems.Count -eq 2) 'Include flags must show deferred and not-yet-due items'

        Write-Text (Join-Path $rA 'PLAN\spec-catalog.jsonl') (@(
            ('{"id":"ALPA-0101","name":"due","title":"Due Act Changed","status":"BlockQuestions","statusNote":"DO: ' + $dueText + ' v2","priority":50,"updated":"2026-12-20 10:00","file":"PLAN/ALPA-0101_due.md"}')
        ) -join "`n")
        $snap4 = $scanner.Scan($pf, $null)
        Assert-That ($snap4.Counts.OwnerActions -eq 1) 'Changed ticket note must invalidate saved deferral fingerprint'
    }

    Run-Case '5. Device check parsing, platform inference & BuildHintPath' {
        $pf = Join-Path $scratch 'case5-pf'
        $rAndroid = Join-Path $scratch 'case5-and'
        $rWin = Join-Path $scratch 'case5-win'
        $rWeb = Join-Path $scratch 'case5-web'
        Write-Text (Join-Path $rAndroid '.sza-canon.json') '{"overlay":["B"]}'
        Write-Text (Join-Path $rAndroid 'docs\release-ledger.json') '{"builds":[{"version":"2.0","path":"build/app-release.apk"}]}'
        Write-Text (Join-Path $rAndroid 'PLAN\ANDR-0001_t.md') "**Status:** BlockNeedUserTest`n**Device check:** Verify rotation on device`n"
        Write-Text (Join-Path $rAndroid 'PLAN\spec-catalog.jsonl') '{"id":"ANDR-0001","name":"t","title":"Rotate Check","status":"BlockNeedUserTest","priority":50,"updated":"2026-12-24 10:00","file":"PLAN/ANDR-0001_t.md"}'

        Write-Text (Join-Path $rWin '.sza-canon.json') '{"overlay":["A"]}'
        Write-Text (Join-Path $rWin 'PLAN\WINP-0001_t.md') "**Status:** BlockNeedUserTest`n**Device check:** Check tray menu scaling`n"
        Write-Text (Join-Path $rWin 'PLAN\spec-catalog.jsonl') '{"id":"WINP-0001","name":"t","title":"Tray Check","status":"BlockNeedUserTest","priority":40,"updated":"2026-12-24 10:00","file":"PLAN/WINP-0001_t.md"}'

        # Keyword override: overlay is A (Windows), check text mentions Android APK.
        Write-Text (Join-Path $rWeb '.sza-canon.json') '{"overlay":["D"]}'
        Write-Text (Join-Path $rWeb 'PLAN\WEBP-0001_t.md') "**Status:** BlockNeedUserTest`n**Device check:** Check popup badge`n"
        Write-Text (Join-Path $rWeb 'PLAN\spec-catalog.jsonl') '{"id":"WEBP-0001","name":"t","title":"Popup Check","status":"BlockNeedUserTest","priority":30,"updated":"2026-12-24 10:00","file":"PLAN/WEBP-0001_t.md"}'
        Write-Text (Join-Path $pf 'repos.json') ('{"repos":[{"key":"andr","path":' + (ConvertTo-Json $rAndroid) + '},{"key":"winp","path":' + (ConvertTo-Json $rWin) + '},{"key":"webp","path":' + (ConvertTo-Json $rWeb) + '}]}')

        $snap = $scanner.Scan($pf, $null)
        Assert-That ($snap.ManualTests.Count -eq 3) "Expected 3 manual tests, got $($snap.ManualTests.Count)"
        $mAnd = $snap.ManualTests | Where-Object { $_.TicketRef -eq 'andr:ANDR-0001' }
        $mWin = $snap.ManualTests | Where-Object { $_.TicketRef -eq 'winp:WINP-0001' }
        $mWeb = $snap.ManualTests | Where-Object { $_.TicketRef -eq 'webp:WEBP-0001' }
        Assert-That ($mAnd.Platform -eq [PQShell.Modern.InboxQuiz.ManualTestPlatform]::Android) 'Overlay B must infer Android'
        Assert-That ($mAnd.BuildHintPath -eq 'build/app-release.apk') "BuildHintPath mismatch: $($mAnd.BuildHintPath)"
        Assert-That ($mWin.Platform -eq [PQShell.Modern.InboxQuiz.ManualTestPlatform]::Windows) 'Overlay A must infer Windows'
        Assert-That ($mWeb.Platform -eq [PQShell.Modern.InboxQuiz.ManualTestPlatform]::Web) 'Overlay D must infer Web'

        $filterWeb = [PQShell.Modern.InboxQuiz.InboxFilterCriteria]::new()
        $filterWeb.Platform = [PQShell.Modern.InboxQuiz.ManualTestPlatform]::Web
        $snapWeb = $scanner.Scan($pf, $filterWeb)
        Assert-That ($snapWeb.ManualTests.Count -eq 1 -and $snapWeb.ManualTests[0].TicketRef -eq 'webp:WEBP-0001') 'Platform filter must keep only Web'

        $override = [PQShell.Modern.InboxQuiz.InboxQuizSpecParser]::InferManualTestPlatform([string[]]@('A'), [string[]]@('Install APK on emulator'))
        Assert-That ($override -eq [PQShell.Modern.InboxQuiz.ManualTestPlatform]::Android) 'Text keyword must override overlay'
    }

    Run-Case '6. External 5-kind target parsing + all 4 StalledTicketKind detections' {
        $extId = 'abcdefghijklmnopabcdefghijklmnop'
        $channels = [PQShell.Modern.InboxQuiz.ExternalChannelConfig[]]@(
            [PQShell.Modern.InboxQuiz.ExternalChannelConfig]@{ Kind = 'msstore'; StoreId = '9NBLGGH12345' },
            [PQShell.Modern.InboxQuiz.ExternalChannelConfig]@{ Kind = 'play'; Id = 'com.example.app'; Track = 'production' },
            [PQShell.Modern.InboxQuiz.ExternalChannelConfig]@{ Kind = 'edge'; Id = $extId },
            [PQShell.Modern.InboxQuiz.ExternalChannelConfig]@{ Kind = 'chrome'; Id = $extId }
        )
        $parser = [PQShell.Modern.InboxQuiz.InboxQuizSpecParser]
        $tWinget = $parser::ParseExternalTargets('Waiting on winget-pkgs PR #12345 for v1.2.3', $channels)
        Assert-That ($tWinget.Count -eq 1 -and $tWinget[0].Kind -eq 'winget-pr' -and $tWinget[0].VersionHint -eq '1.2.3') 'winget-pr target mismatch'

        $tStore = $parser::ParseExternalTargets('Waiting on Partner Center submission', $channels)
        Assert-That ($tStore.Count -eq 1 -and $tStore[0].Kind -eq 'msstore') 'msstore target mismatch'
        $tSkip = $parser::ParseExternalTargets("awaiting the owner's manual Microsoft Store upload", $channels)
        Assert-That ($tSkip.Count -eq 0) 'Staging wait must skip msstore target'

        $tPlay = $parser::ParseExternalTargets('Google Play data safety listing update in review', $channels)
        Assert-That ($tPlay.Count -eq 1 -and $tPlay[0].Kind -eq 'play' -and $tPlay[0].ListingOnly) 'play listingOnly target mismatch'

        $tEdge = $parser::ParseExternalTargets('Edge Add-ons review pending', $channels)
        Assert-That ($tEdge.Count -eq 1 -and $tEdge[0].Kind -eq 'edge') 'edge target mismatch'

        $tChrome = $parser::ParseExternalTargets('Chrome Web Store review pending', $channels)
        Assert-That ($tChrome.Count -eq 1 -and $tChrome[0].Kind -eq 'chrome') 'chrome target mismatch'

        # All 4 stall kinds + lifts.
        $pf = Join-Path $scratch 'case6-pf'
        $rA = Join-Path $scratch 'case6-alpha'
        $specQ = Join-Path $rA 'PLAN\ALPA-0201_q.md'
        $specD = Join-Path $rA 'PLAN\ALPA-0202_d.md'
        $specI = Join-Path $rA 'PLAN\ALPA-0203_i.md'
        $specH = Join-Path $rA 'PLAN\ALPA-0204_h.md'
        $specLifted = Join-Path $rA 'PLAN\ALPA-0205_l.md'
        foreach ($p in @($specQ, $specD, $specI, $specH, $specLifted)) { Write-Text $p "# spec`n**Status:** Draft`n" }
        [IO.File]::SetLastWriteTimeUtc($specQ, [DateTime]::Parse('2026-12-24T09:00:00Z').ToUniversalTime())
        [IO.File]::SetLastWriteTimeUtc($specI, [DateTime]::Parse('2026-12-24T09:00:00Z').ToUniversalTime())
        [IO.File]::SetLastWriteTimeUtc($specLifted, [DateTime]::Parse('2026-12-24T12:00:00Z').ToUniversalTime())

        Write-Text (Join-Path $rA 'PLAN\spec-catalog.jsonl') (@(
            '{"id":"ALPA-0201","name":"q","title":"Quar","status":"Draft","priority":50,"updated":"2026-12-24 10:00","file":"PLAN/ALPA-0201_q.md"}',
            '{"id":"ALPA-0202","name":"d","title":"Drop","status":"Draft","priority":50,"updated":"2026-12-24 10:00","file":"PLAN/ALPA-0202_d.md"}',
            '{"id":"ALPA-0203","name":"i","title":"Idle","status":"Draft","priority":50,"updated":"2026-12-24 10:00","file":"PLAN/ALPA-0203_i.md"}',
            '{"id":"ALPA-0204","name":"h","title":"Hold","status":"Draft","priority":50,"updated":"2026-12-24 10:00","file":"PLAN/ALPA-0204_h.md"}',
            '{"id":"ALPA-0205","name":"l","title":"Lift","status":"Draft","priority":50,"updated":"2026-12-24 10:00","file":"PLAN/ALPA-0205_l.md"}'
        ) -join "`n")
        Write-Text (Join-Path $pf 'run\quarantine.json') '{"entries":{"alpha:ALPA-0201":{"reason":"repeat-thrash","newest":"2026-12-24T10:00:00"}},"released":{}}'
        Write-Text (Join-Path $pf 'log\events-2026-12-24.w1.jsonl') '{"ev":"ticket.dropped","repo":"alpha","id":"ALPA-0202","d":{"statusAt":"Draft"}}'
        Write-Text (Join-Path $rA 'temp\spec-queue\runs-a.jsonl') (@(
            '{"id":"ALPA-0203","statusBefore":"Draft","statusAfter":"Draft","moved":false,"outcome":"no-progress","finishedAt":"2026-12-24T10:00:00"}',
            '{"id":"ALPA-0203","statusBefore":"Draft","statusAfter":"Draft","moved":false,"outcome":"timeout","finishedAt":"2026-12-24T10:05:00"}',
            '{"id":"ALPA-0205","statusBefore":"Draft","statusAfter":"Draft","moved":false,"outcome":"no-progress","finishedAt":"2026-12-24T10:00:00"}',
            '{"id":"ALPA-0205","statusBefore":"Draft","statusAfter":"Draft","moved":false,"outcome":"no-progress","finishedAt":"2026-12-24T10:05:00"}'
        ) -join "`n")
        Write-Text (Join-Path $pf 'PORTFOLIO_QUEUE.md') "1`nalpha:ALPA-0201`n`nhold`nalpha:ALPA-0204  # owner pause`n"
        Write-Text (Join-Path $pf 'repos.json') ('{"repos":[{"key":"alpha","path":' + (ConvertTo-Json $rA) + '}]}')

        $snap = $scanner.Scan($pf, $null)
        Assert-That ($snap.StalledTickets.Count -eq 4) "Expected 4 stalled tickets (1 lifted), got $($snap.StalledTickets.Count)"
        Assert-That (($snap.StalledTickets | Where-Object { $_.TicketId -eq 'ALPA-0201' }).StallKind.ToString() -eq 'Quarantined') 'Expected Quarantined'
        Assert-That (($snap.StalledTickets | Where-Object { $_.TicketId -eq 'ALPA-0202' }).StallKind.ToString() -eq 'Dropped') 'Expected Dropped'
        Assert-That (($snap.StalledTickets | Where-Object { $_.TicketId -eq 'ALPA-0203' }).StallKind.ToString() -eq 'IdleHold') 'Expected IdleHold'
        Assert-That (($snap.StalledTickets | Where-Object { $_.TicketId -eq 'ALPA-0204' }).StallKind.ToString() -eq 'QueueHold') 'Expected QueueHold'
    }

    Run-Case '7. Transitive FreesCount, Impact vs Oldest vs Project sort, filters' {
        $pf = Join-Path $scratch 'case7-pf'
        $rA = Join-Path $scratch 'case7-alpha'
        $rB = Join-Path $scratch 'case7-beta'

        # alpha:ALPA-0001 (new, p30) -> frees alpha:ALPA-0002 -> frees beta:BETA-0002 (2 downstream)
        # beta:BETA-0001 (old, p90) -> frees 0
        Write-Text (Join-Path $rA 'PLAN\ALPA-0001_root.md') "**Status:** BlockQuestions`n### 3.3 Owner inputs (Approval gate)`n- **APPROVE:** High impact root`n"
        Write-Text (Join-Path $rA 'PLAN\ALPA-0002_mid.md') "**Status:** BlockByOtherTask`n## 10. Blockers`nBlocker: ALPA-0001`n"
        Write-Text (Join-Path $rB 'PLAN\BETA-0001_old.md') "**Status:** BlockQuestions`n### 3.3 Owner inputs (Approval gate)`n- **APPROVE:** Oldest standalone`n"
        Write-Text (Join-Path $rB 'PLAN\BETA-0002_leaf.md') "**Status:** BlockByOtherTask`n## 10. Blockers`nBlocker: alpha:ALPA-0002`n"

        Write-Text (Join-Path $rA 'PLAN\spec-catalog.jsonl') (@(
            '{"id":"ALPA-0001","name":"root","title":"Root","status":"BlockQuestions","statusNote":"APPROVE: High impact root","priority":30,"updated":"2026-12-24 10:00","file":"PLAN/ALPA-0001_root.md"}',
            '{"id":"ALPA-0002","name":"mid","title":"Mid","status":"BlockByOtherTask","statusNote":"Blocker: ALPA-0001","priority":50,"updated":"2026-12-24 10:00","file":"PLAN/ALPA-0002_mid.md"}'
        ) -join "`n")
        Write-Text (Join-Path $rB 'PLAN\spec-catalog.jsonl') (@(
            '{"id":"BETA-0001","name":"old","title":"Old","status":"BlockQuestions","statusNote":"APPROVE: Oldest standalone","priority":90,"updated":"2026-11-10 10:00","file":"PLAN/BETA-0001_old.md"}',
            '{"id":"BETA-0002","name":"leaf","title":"Leaf","status":"BlockByOtherTask","statusNote":"Blocker: alpha:ALPA-0002","priority":50,"updated":"2026-12-24 10:00","file":"PLAN/BETA-0002_leaf.md"}'
        ) -join "`n")
        Write-Text (Join-Path $pf 'repos.json') ('{"repos":[{"key":"beta","path":' + (ConvertTo-Json $rB) + '},{"key":"alpha","path":' + (ConvertTo-Json $rA) + '}]}')

        # Default sort: Impact (highest FreesCount first).
        $sImpact = $scanner.Scan($pf, $null)
        Assert-That ($sImpact.SpecApprovals[0].TicketRef -eq 'alpha:ALPA-0001') 'Impact sort must place root first'
        Assert-That ($sImpact.SpecApprovals[0].FreesCount -eq 2) "Expected FreesCount 2, got $($sImpact.SpecApprovals[0].FreesCount)"
        Assert-That (($sImpact.SpecApprovals[0].UnblockChain -join ',') -eq 'alpha:ALPA-0002,beta:BETA-0002') 'UnblockChain mismatch'

        $fOld = [PQShell.Modern.InboxQuiz.InboxFilterCriteria]::new()
        $fOld.SortMode = [PQShell.Modern.InboxQuiz.InboxSortMode]::Oldest
        $sOld = $scanner.Scan($pf, $fOld)
        Assert-That ($sOld.SpecApprovals[0].TicketRef -eq 'beta:BETA-0001') 'Oldest sort must place BETA-0001 first'

        $fProj = [PQShell.Modern.InboxQuiz.InboxFilterCriteria]::new()
        $fProj.ProjectKey = 'beta'
        $fProj.MinPriority = 80
        $fProj.AgeBucket = [PQShell.Modern.InboxQuiz.InboxAgeBucket]::OverThirtyDays
        $fProj.SearchText = 'standalone'
        $sFilt = $scanner.Scan($pf, $fProj)
        Assert-That ($sFilt.SpecApprovals.Count -eq 1 -and $sFilt.SpecApprovals[0].TicketRef -eq 'beta:BETA-0001') 'Combined filter mismatch'
    }

    Run-Case '8. Non-locking shared reads under held ReadWrite handles + zero file writes' {
        $pf = Join-Path $scratch 'case8-pf'
        $rA = Join-Path $scratch 'case8-alpha'
        $reposFile = Join-Path $pf 'repos.json'
        $ledgerFile = Join-Path $rA 'PLAN\spec-catalog.jsonl'
        $queueFile = Join-Path $pf 'PORTFOLIO_QUEUE.md'
        $laterFile = Join-Path $pf 'owner-acts-later.json'
        $quarFile = Join-Path $pf 'run\quarantine.json'
        $specFile = Join-Path $rA 'PLAN\ALPA-0301_lock.md'

        Write-Text $specFile "**Status:** BlockQuestions`n### 3.3 Owner inputs (Approval gate)`n- **APPROVE:** Lock resilience check`n"
        Write-Text $ledgerFile '{"id":"ALPA-0301","name":"lock","title":"Lock Test","status":"BlockQuestions","statusNote":"APPROVE: Lock resilience check","priority":50,"updated":"2026-12-25 10:00","file":"PLAN/ALPA-0301_lock.md"}'
        Write-Text $queueFile "1`nalpha:ALPA-0301`n"
        Write-Text $laterFile '{}'
        Write-Text $quarFile '{"entries":{},"released":{}}'
        Write-Text $reposFile ('{"repos":[{"key":"alpha","path":' + (ConvertTo-Json $rA) + '}]}')

        $paths = @($reposFile, $ledgerFile, $queueFile, $laterFile, $quarFile, $specFile)
        $beforeStamps = @{}
        foreach ($p in $paths) { $beforeStamps[$p] = (Get-Item -LiteralPath $p).LastWriteTimeUtc.Ticks }

        $handles = [Collections.Generic.List[IO.FileStream]]::new()
        try {
            foreach ($p in $paths) {
                $handles.Add([IO.FileStream]::new($p, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
            }
            $snap = $scanner.Scan($pf, $null)
            Assert-That ($snap.SpecApprovals.Count -eq 1 -and $snap.SpecApprovals[0].TicketRef -eq 'alpha:ALPA-0301') 'Scan failed under held ReadWrite handles'
        }
        finally {
            foreach ($h in $handles) { $h.Dispose() }
        }

        foreach ($p in $paths) {
            $afterTicks = (Get-Item -LiteralPath $p).LastWriteTimeUtc.Ticks
            Assert-That ($afterTicks -eq $beforeStamps[$p]) "Scanner modified file: $p"
        }
    }

    # Cases 9-13 keep the suite in fast tier (<= 5 s) using DelegateCliRunner + dot-sourced real
    # gate helpers (_quiz-questions.ps1, _archive-reason.ps1, _audit-evidence.ps1) alongside the
    # single overlapped real DefaultInboxCliRunner call ($tApprove) started above.
    . (Join-Path $harnessRoot 'spec_catalog\_quiz-questions.ps1')
    . (Join-Path $harnessRoot 'spec_catalog\_archive-reason.ps1')
    . (Join-Path $harnessRoot 'spec_catalog\_audit-evidence.ps1')

    $rChanges = Join-Path $scratch 'e2e-changes'
    $rReject = Join-Path $scratch 'e2e-reject'
    $rSharedA = Join-Path $scratch 'e2e-shared-a'
    $rSharedB = Join-Path $scratch 'e2e-shared-b'
    $rPartialQ = Join-Path $scratch 'e2e-partial-q'
    $rDoFull = Join-Path $scratch 'e2e-do-full'
    $rDoPart = Join-Path $scratch 'e2e-do-part'
    $rDoDefer = Join-Path $scratch 'e2e-do-defer'
    $rManVer = Join-Path $scratch 'e2e-man-ver'
    $rManImp = Join-Path $scratch 'e2e-man-imp'
    $rManFail = Join-Path $scratch 'e2e-man-fail'
    $rExt = Join-Path $scratch 'e2e-ext'

    $sChanges = New-ThrowawayRepo $rChanges 'ALPA-0002' 'chg-spec' 'BlockQuestions' 'APPROVE: Add dark panel' @"
# ALPA-0002_chg-spec

**Status:** BlockQuestions
**Status note:** APPROVE: Add dark panel
<!-- BlockQuestions entered: $today -->

### 3.3 Owner inputs (Approval gate)

- **Related tickets:** none
- **APPROVE:** Add dark panel
"@ $today

    $sReject = New-ThrowawayRepo $rReject 'ALPA-0003' 'rej-spec' 'BlockQuestions' 'APPROVE: Old widget' @"
# ALPA-0003_rej-spec

**Status:** BlockQuestions
**Status note:** APPROVE: Old widget
<!-- BlockQuestions entered: $today -->

### 3.3 Owner inputs (Approval gate)

- **Related tickets:** none
- **APPROVE:** Old widget
"@ $today

    $sSharedA = New-ThrowawayRepo $rSharedA 'ALPA-0010' 'qa' 'BlockQuestions' 'Q: Should ALPA-0010 use strict mode?' @"
# ALPA-0010_qa

**Status:** BlockQuestions
**Status note:** Q: Should ALPA-0010 use strict mode?
<!-- BlockQuestions entered: $today -->

### Phase 1: Impl
- **Status:** ``[x]`` step one

### Questions (v1, $today)

- Q: Should ALPA-0010 use strict mode?
"@ $today

    $sSharedB = New-ThrowawayRepo $rSharedB 'BETA-0020' 'qb' 'BlockQuestions' 'Q: Should BETA-0020 use strict mode?' @"
# BETA-0020_qb

**Status:** BlockQuestions
**Status note:** Q: Should BETA-0020 use strict mode?
<!-- BlockQuestions entered: $today -->

### Phase 1: Plan
- **Status:** ``[ ]`` step one
"@ $today

    $sPartialQ = New-ThrowawayRepo $rPartialQ 'ALPA-0011' 'pq' 'BlockQuestions' 'Q: First choice? Q: Second choice?' @"
# ALPA-0011_pq

**Status:** BlockQuestions
**Status note:** Q: First choice? Q: Second choice?
<!-- BlockQuestions entered: $today -->

### Questions (v1, $today)

- Q: First choice?
- Q: Second choice?
"@ $today

    $sDoFull = New-ThrowawayRepo $rDoFull 'ALPA-0030' 'dof' 'BlockQuestions' 'DO: Sign in to console' @"
# ALPA-0030_dof

**Status:** BlockQuestions
**Status note:** DO: Sign in to console
<!-- BlockQuestions entered: $today -->

### 3.3 Owner inputs (Approval gate)

- **Related tickets:** none
- **DO:** Sign in to console
"@ $today

    $sDoPart = New-ThrowawayRepo $rDoPart 'ALPA-0031' 'dop' 'BlockQuestions' 'DO: Sign in to console; Q: Keep legacy?' @"
# ALPA-0031_dop

**Status:** BlockQuestions
**Status note:** DO: Sign in to console; Q: Keep legacy?
<!-- BlockQuestions entered: $today -->

### 3.3 Owner inputs (Approval gate)

- **Related tickets:** none
- **DO:** Sign in to console

### Questions (v1, $today)

- Q: Keep legacy?
"@ $today

    $sDoDefer = New-ThrowawayRepo $rDoDefer 'ALPA-0032' 'dod' 'BlockQuestions' 'DO: Sign in to console and verify token' @"
# ALPA-0032_dod

**Status:** BlockQuestions
**Status note:** DO: Sign in to console and verify token
<!-- BlockQuestions entered: $today -->

### 3.3 Owner inputs (Approval gate)

- **Related tickets:** none
- **DO:** Sign in to console and verify token
"@ $today

    $sManVer = New-ThrowawayRepo $rManVer 'ALPA-0040' 'mv' 'BlockNeedUserTest' 'Check rotation' @"
# ALPA-0040_mv

**Status:** BlockNeedUserTest
**Device check:** Verify rotation on device

## Last Audit

**Date:** 26-12-25 10:00 | **Mode:** static | **Outcome:** Implemented
**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 1 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0

### Checks run
- ``pwsh -NoProfile -Command "Write-Output ok"`` - exit 0 - expected: ok | actual: ok

### Manual / on-target
- [ ] Verify rotation on device
"@ $today

    $sManImp = New-ThrowawayRepo $rManImp 'ALPA-0041' 'mi' 'BlockNeedUserTest' 'Check tray' @"
# ALPA-0041_mi

**Status:** BlockNeedUserTest
**Device check:** Verify tray scaling

## Last Audit

**Date:** 26-12-25 10:00 | **Mode:** static | **Outcome:** Implemented
**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 1 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 1

### Checks run
- ``pwsh -NoProfile -Command "Write-Output ok"`` - exit 0 - expected: ok | actual: ok

### Manual / on-target
- [ ] Verify tray scaling
- RELEASE: Full build check
"@ $today

    $sManFail = New-ThrowawayRepo $rManFail 'ALPA-0042' 'mf' 'BlockNeedUserTest' 'Check badge' @"
# ALPA-0042_mf

**Status:** BlockNeedUserTest
**Device check:** Verify badge contrast

## Last Audit

**Date:** 26-12-25 10:00 | **Mode:** static | **Outcome:** Implemented
**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 1 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0

### Checks run
- ``pwsh -NoProfile -Command "Write-Output ok"`` - exit 0 - expected: ok | actual: ok

### Manual / on-target
- [ ] Verify badge contrast
"@ $today

    $sExt = New-ThrowawayRepo $rExt 'ALPA-0050' 'ext' 'BlockExternal' 'Waiting on winget-pkgs PR #99999 for v1.0.0' @"
# ALPA-0050_ext

**Status:** BlockExternal
**Status note:** Waiting on winget-pkgs PR #99999 for v1.0.0
"@ $today

    $extStubPath = Join-Path $scratch 'ext-stub.json'
    Write-Text $extStubPath '{"winget:99999":{"state":"OPEN","labels":["Needs-Author-Feedback"],"url":"https://github.com/microsoft/winget-pkgs/pull/99999","title":"test"}}'
    $env:SZA_EXT_BLOCKS_STUB = $extStubPath

    $reposCfg = [ordered]@{
        schemaVersion = '1.0'
        repos = @(
            [ordered]@{ key = 'app'; path = $rApprove; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 1 },
            [ordered]@{ key = 'chg'; path = $rChanges; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 2 },
            [ordered]@{ key = 'rej'; path = $rReject; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 3 },
            [ordered]@{ key = 'sha'; path = $rSharedA; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 4 },
            [ordered]@{ key = 'shb'; path = $rSharedB; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 5 },
            [ordered]@{ key = 'prq'; path = $rPartialQ; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 6 },
            [ordered]@{ key = 'dof'; path = $rDoFull; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 7 },
            [ordered]@{ key = 'dop'; path = $rDoPart; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 8 },
            [ordered]@{ key = 'dod'; path = $rDoDefer; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 9 },
            [ordered]@{ key = 'mnv'; path = $rManVer; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 10 },
            [ordered]@{ key = 'mni'; path = $rManImp; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 11 },
            [ordered]@{ key = 'mnf'; path = $rManFail; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 12 },
            [ordered]@{ key = 'ext'; path = $rExt; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 13 }
        )
    } | ConvertTo-Json -Depth 4
    Write-Text (Join-Path $e2ePf 'repos.json') $reposCfg

    $pngBytes = [byte[]](0x89,0x50,0x4E,0x47,0x0D,0x0A,0x1A,0x0A,0x00,0x00,0x00,0x0D,0x49,0x48,0x44,0x52,0x01,0x02,0x03,0x04)
    $shot1 = Join-Path $scratch 'shot.png'
    $shot2Dir = Join-Path $scratch 'dup'
    $null = [IO.Directory]::CreateDirectory($shot2Dir)
    $shot2 = Join-Path $shot2Dir 'shot.png'
    [IO.File]::WriteAllBytes($shot1, $pngBytes)
    [IO.File]::WriteAllBytes($shot2, [byte[]]($pngBytes + 0x05))

    $recordedCli = [Collections.Generic.List[object]]::new()
    $fastHandler = [Func[PQShell.Modern.InboxQuiz.InboxCliRequest, PQShell.Modern.InboxQuiz.InboxCliResult]]{
        param($req)
        $scriptName = [IO.Path]::GetFileName($req.ScriptPath)
        $recordedCli.Add([pscustomobject]@{ Script = $scriptName; Args = @($req.Arguments); ProjectRoot = $req.ProjectRoot; PortfolioRoot = $req.PortfolioRoot })
        if ($scriptName -ceq 'check-external-blocks.ps1') {
            $json = '[{"repo":"ext","id":"ALPA-0050","status":"Partial","action":"moved","targetStatus":"Partial","reason":"Needs-Author-Feedback","targets":[{"kind":"winget-pr","key":"winget:99999","ref":"microsoft/winget-pkgs#99999","outcome":"action-required","state":"OPEN","actionRequired":true,"merged":false,"reason":"Needs-Author-Feedback"}]}]'
            return [PQShell.Modern.InboxQuiz.InboxCliResult]@{ ExitCode = 0; Output = $json; CommandPreview = $scriptName }
        }
        return [PQShell.Modern.InboxQuiz.InboxCliResult]@{ ExitCode = 0; Output = 'ok'; CommandPreview = $scriptName }
    }
    $cliRunner = [DelegateCliRunner]::new($fastHandler)
    $svc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $cliRunner, $writer, $null, $null)

    $chgItem = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem]@{ Repo = 'chg'; TicketId = 'ALPA-0002'; TicketRef = 'chg:ALPA-0002'; SpecPath = $sChanges; SummaryLine = 'Add dark panel'; StatusNote = 'APPROVE: Add dark panel' }
    $rejItem = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem]@{ Repo = 'rej'; TicketId = 'ALPA-0003'; TicketRef = 'rej:ALPA-0003'; SpecPath = $sReject; SummaryLine = 'Old widget'; StatusNote = 'APPROVE: Old widget' }

    $sharedGroup = [PQShell.Modern.InboxQuiz.SharedQuizQuestionGroup]@{
        ShareKey = 'should <id> use strict mode'
        QuestionText = 'Should ALPA-0010 use strict mode?'
        AffectedTickets = [string[]]@('sha:ALPA-0010', 'shb:BETA-0020')
        Items = [PQShell.Modern.InboxQuiz.QuizQuestionItem[]]@(
            [PQShell.Modern.InboxQuiz.QuizQuestionItem]@{ Repo = 'sha'; TicketId = 'ALPA-0010'; TicketRef = 'sha:ALPA-0010'; SpecPath = $sSharedA; QuestionText = 'Should ALPA-0010 use strict mode?' },
            [PQShell.Modern.InboxQuiz.QuizQuestionItem]@{ Repo = 'shb'; TicketId = 'BETA-0020'; TicketRef = 'shb:BETA-0020'; SpecPath = $sSharedB; QuestionText = 'Should BETA-0020 use strict mode?' }
        )
    }
    $partQItem = [PQShell.Modern.InboxQuiz.QuizQuestionItem]@{ Repo = 'prq'; TicketId = 'ALPA-0011'; TicketRef = 'prq:ALPA-0011'; SpecPath = $sPartialQ; QuestionText = 'First choice?' }
    $doFullItem = [PQShell.Modern.InboxQuiz.OwnerActionItem]@{ Repo = 'dof'; TicketId = 'ALPA-0030'; TicketRef = 'dof:ALPA-0030'; SpecPath = $sDoFull; Status = 'BlockQuestions'; StatusNote = 'DO: Sign in to console'; PrimaryActionText = 'Sign in to console'; ActionTexts = [string[]]@('Sign in to console') }
    $doPartItem = [PQShell.Modern.InboxQuiz.OwnerActionItem]@{ Repo = 'dop'; TicketId = 'ALPA-0031'; TicketRef = 'dop:ALPA-0031'; SpecPath = $sDoPart; Status = 'BlockQuestions'; StatusNote = 'DO: Sign in to console; Q: Keep legacy?'; PrimaryActionText = 'Sign in to console'; ActionTexts = [string[]]@('Sign in to console') }
    $doDeferItem = [PQShell.Modern.InboxQuiz.OwnerActionItem]@{ Repo = 'dod'; TicketId = 'ALPA-0032'; TicketRef = 'dod:ALPA-0032'; SpecPath = $sDoDefer; Status = 'BlockQuestions'; StatusNote = 'DO: Sign in to console and verify token'; PrimaryActionText = 'Sign in to console and verify token'; ActionTexts = [string[]]@('Sign in to console and verify token') }
    $manVerItem = [PQShell.Modern.InboxQuiz.ManualDeviceTestItem]@{ Repo = 'mnv'; TicketId = 'ALPA-0040'; TicketRef = 'mnv:ALPA-0040'; SpecPath = $sManVer }
    $manImpItem = [PQShell.Modern.InboxQuiz.ManualDeviceTestItem]@{ Repo = 'mni'; TicketId = 'ALPA-0041'; TicketRef = 'mni:ALPA-0041'; SpecPath = $sManImp }
    $manFailItem = [PQShell.Modern.InboxQuiz.ManualDeviceTestItem]@{ Repo = 'mnf'; TicketId = 'ALPA-0042'; TicketRef = 'mnf:ALPA-0042'; SpecPath = $sManFail }
    $extItem = [PQShell.Modern.InboxQuiz.ExternalWaitItem]@{ Repo = 'ext'; TicketId = 'ALPA-0050'; TicketRef = 'ext:ALPA-0050'; SpecPath = $sExt }

    $prefixes = [string[]]@('ALPA-', 'BETA-')
    # Execute remaining real harness scripts synchronously on main runspace (zero cold pwsh startups).
    $tChanges = $svc.RequestSpecChangesAsync($chgItem, 'Add keyboard shortcut', $null, $null, $rChanges, [Threading.CancellationToken]::None)
    $tReject = $svc.RejectSpecAsync($rejItem, 'superseded by inbox', $null, $rReject, [Threading.CancellationToken]::None)
    $tShared = $svc.AnswerSharedQuestionGroupAsync($sharedGroup, 'strict', 'safer', $null, $null, $null, $prefixes, [Threading.CancellationToken]::None)
    $tPartQ = $svc.AnswerQuestionAsync($partQItem, 'A', $null, $null, $null, $prefixes, $null, $rPartialQ, [Threading.CancellationToken]::None)
    $tDoFull = $svc.CompleteOwnerActionAsync($doFullItem, 'token verified', $null, $prefixes, $null, $rDoFull, [Threading.CancellationToken]::None)
    $tDoPart = $svc.CompleteOwnerActionAsync($doPartItem, 'signed in', $null, $prefixes, $null, $rDoPart, [Threading.CancellationToken]::None)
    $tDoDefer = $svc.DeferOwnerActionAsync($doDeferItem, [Threading.CancellationToken]::None)
    $tManVer = $svc.RecordManualTestPassAsync($manVerItem, 'rotated cleanly', [string[]]@($shot1), $null, $null, $rManVer, [Threading.CancellationToken]::None)
    $tManImp = $svc.RecordManualTestPassAsync($manImpItem, 'tray ok', $null, $null, $null, $rManImp, [Threading.CancellationToken]::None)
    $tManFail = $svc.RecordManualTestFailAsync($manFailItem, 'badge low contrast', [string[]]@($shot1), $pngBytes, $null, $rManFail, [Threading.CancellationToken]::None)
    $tExt = $svc.RecheckExternalWaitAsync($extItem, $rExt, [Threading.CancellationToken]::None)

    [void]$tApprove.GetAwaiter().GetResult()

    Run-Case '9. Approve (real update.ps1), Request Changes (no Draft), Reject (rule 17)' {
        $rA = $tApprove.Result; $rC = $tChanges.Result; $rR = $tReject.Result
        Assert-That $rA.Success "Approve failed: $($rA.Message)"
        Assert-That $rC.Success "RequestChanges failed: $($rC.Message)"
        Assert-That $rR.Success "Reject failed: $($rR.Message)"

        $rowA = Read-LedgerRow $rApprove 'ALPA-0001'
        Assert-That ($rowA.status -ceq 'Approved') "Expected Approved, got $($rowA.status)"
        $textA = [IO.File]::ReadAllText($sApprove, $utf8)
        Assert-That ($textA.Contains("`r`n") -and -not ($textA.Replace("`r`n", '').Contains("`n"))) 'CRLF lost on Approve'
        Assert-That ($textA.Contains("- **APPROVE:** Ship unified inbox - approved ${today}: Looks good")) 'Missing approved mark'
        Assert-That ($textA.Contains("### Quiz decisions ($today)")) 'Missing Quiz decisions'
        Assert-That ($textA.Contains("### Questions (v1, $today) - answered $today")) 'Questions heading not stamped'

        Assert-That ($rC.TargetStatus -ceq 'BlockQuestions') "RequestChanges must stay BlockQuestions, got $($rC.TargetStatus)"
        $textC = [IO.File]::ReadAllText($sChanges, $utf8)
        Assert-That ($textC.Contains('- **APPROVE:** Add dark panel') -and -not $textC.Contains(' - approved ')) 'APPROVE must stay unmarked on RequestChanges'
        Assert-That ($textC.Contains("- **Owner feedback ($today):** Add keyboard shortcut")) 'Missing owner feedback'
        Assert-That (-not ($svc.RequestSpecChangesAsync($chgItem, '   ', $null, $null, $rChanges, [Threading.CancellationToken]::None).GetAwaiter().GetResult().Success)) 'Empty feedback must fail'

        $rejCall = $recordedCli | Where-Object { $_.Args -contains 'ALPA-0003' } | Select-Object -First 1
        Assert-That ($rejCall.Script -ceq 'update.ps1' -and $rejCall.Args -contains 'Archived' -and $rejCall.Args -contains 'not needed: superseded by inbox') 'Reject must call update.ps1 Archived with rule 17 reason'
        Assert-That ($null -eq (Test-ArchiveReason -Record ([pscustomobject]@{ id = 'ALPA-0003' }) -Reason 'not needed: superseded by inbox')) 'Test-ArchiveReason rejected reason'
        Assert-That (-not ($svc.RejectSpecAsync($rejItem, '  ', $null, $rReject, [Threading.CancellationToken]::None).GetAwaiter().GetResult().Success)) 'Empty reject reason must fail'
    }

    Run-Case '10. Shared Q: across 2 repos, restore inference & partial narrowing' {
        $shRes = $tShared.Result
        Assert-That $shRes.AllSucceeded "Shared Q failed: $($shRes.Message)"
        Assert-That ($shRes.TicketResults[0].TargetStatus -ceq 'In Progress') "Ticked plan must restore In Progress, got $($shRes.TicketResults[0].TargetStatus)"
        Assert-That ($shRes.TicketResults[1].TargetStatus -ceq 'Tactical') "Unticked plan must restore Tactical, got $($shRes.TicketResults[1].TargetStatus)"
        $linesSA = [IO.File]::ReadAllLines($sSharedA, $utf8)
        $linesSB = [IO.File]::ReadAllLines($sSharedB, $utf8)
        Assert-That (@(Get-OpenQuizItems -Note 'Q: Should ALPA-0010 use strict mode?' -Updated "$today 10:00" -Lines $linesSA).Count -eq 0) 'Shared A still has open quiz items'
        Assert-That (@(Get-OpenQuizItems -Note 'Q: Should BETA-0020 use strict mode?' -Updated "$today 10:00" -Lines $linesSB).Count -eq 0) 'Shared B still has open quiz items'

        Assert-That ([PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::InferRestoreStatus($sApprove, [string[]]@('# x', '### 3.3 Owner inputs', '- **Related tickets:** none'), $true) -ceq 'Approved') 'APPROVE must never infer Draft'
        Assert-That ([PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::InferRestoreStatus($sReject, [string[]]@('# x', '### 3.3 Owner inputs', '- **Related tickets:** none'), $false) -ceq 'Draft') 'Bare ticket should infer Draft'

        $pRes = $tPartQ.Result
        Assert-That $pRes.Success "Partial Q failed: $($pRes.Message)"
        $pCall = $recordedCli | Where-Object { $_.Args -contains 'ALPA-0011' } | Select-Object -First 1
        Assert-That ($pRes.TargetStatus -ceq 'BlockQuestions' -and $pCall.Args -contains 'Q: Second choice?') "Expected narrowed note 'Q: Second choice?'"
        Assert-That (-not ([IO.File]::ReadAllText($sPartialQ, $utf8).Contains(' - answered '))) 'Partial Q must not stamp heading answered'
        $partLines = [IO.File]::ReadAllLines($sPartialQ, $utf8)
        $partSrc = [PQShell.Modern.InboxQuiz.InboxQuizSpecParser]::ParseOpenQuizSources('Q: Second choice?', "$today 10:00", [string[]]$partLines, $true)
        Assert-That (@($partSrc.BlockQuestions) -notcontains 'First choice?' -and @($partSrc.BlockQuestions) -contains 'Second choice?') 'Answered Q must leave the open block'
        $partItems = @(Get-OpenQuizItems -Note 'Q: Second choice?' -Updated "$today 10:00" -Lines $partLines -IncludeCurrentBlock)
        Assert-That ($partItems -notcontains 'Q: First choice?' -and $partItems -contains 'Q: Second choice?') 'PowerShell reader still lists the answered Q'
        Assert-That (-not ($writer.RecordQuestionAnswer($sPartialQ, 'Second choice?', '   ').Success)) 'Empty answer must be rejected'
    }

    Run-Case '11. DO: Done (full vs partial) & DO: Defer routing' {
        Assert-That $tDoFull.Result.Success "DO full failed: $($tDoFull.Result.Message)"
        Assert-That ($tDoFull.Result.TargetStatus -ceq 'Approved') "DO full should restore Approved"
        Assert-That (@(Get-OpenQuizItems -Note 'DO: Sign in to console' -Updated "$today 10:00" -Lines ([IO.File]::ReadAllLines($sDoFull, $utf8))).Count -eq 0) 'DO full still has open items'
        Assert-That ([IO.File]::ReadAllText($sDoFull, $utf8).Contains("- **DO:** Sign in to console - done ${today}: token verified")) 'DO done mark missing'

        Assert-That $tDoPart.Result.Success "DO partial failed: $($tDoPart.Result.Message)"
        $dpCall = $recordedCli | Where-Object { $_.Args -contains 'ALPA-0031' } | Select-Object -First 1
        Assert-That ($tDoPart.Result.TargetStatus -ceq 'BlockQuestions' -and $dpCall.Args -contains 'Q: Keep legacy?') 'DO partial should narrow to Q: Keep legacy?'
        Assert-That (-not ($writer.RecordOwnerActionDone($sDoFull, 'Sign in', '   ').Success)) 'Empty DO result must be rejected'

        Assert-That $tDoDefer.Result.Success "DO defer failed: $($tDoDefer.Result.Message)"
        $defCall = $recordedCli | Where-Object { $_.Script -ceq 'owner-acts.ps1' } | Select-Object -First 1
        Assert-That ($null -ne $defCall -and ($defCall.Args -join ' ') -ceq '-Defer dod:ALPA-0032') 'Defer must invoke owner-acts.ps1 -Defer dod:ALPA-0032'
        Assert-That (-not ([IO.File]::ReadAllText($sDoDefer, $utf8).Contains(' - done '))) 'Defer must not mark DO done'
    }

    Run-Case '12. Manual Test Pass (Verified vs Implemented) & Fail + non-overwriting attachments' {
        $rV = $tManVer.Result; $rI = $tManImp.Result; $rF = $tManFail.Result
        Assert-That ($rV.Success -and $rV.TargetStatus -ceq 'Verified') "Clean audit Pass must target Verified, got $($rV.TargetStatus)"
        Assert-That ($rI.Success -and $rI.TargetStatus -ceq 'Implemented') "Open RELEASE Pass must target Implemented, got $($rI.TargetStatus)"
        Assert-That ($rF.Success -and $rF.TargetStatus -ceq 'Partial') "Fail must target Partial, got $($rF.TargetStatus)"

        $evV = Get-AuditEvidence -Lines ([IO.File]::ReadAllLines($sManVer, $utf8)) -TargetStatus 'Verified'
        Assert-That ($evV.Missing.Count -eq 0) "Verified audit evidence missing: $($evV.Missing -join '; ')"
        $evI = Get-AuditEvidence -Lines ([IO.File]::ReadAllLines($sManImp, $utf8)) -TargetStatus 'Implemented'
        Assert-That ($evI.Missing.Count -eq 0 -and $evI.Unrun -ge 1) 'Implemented audit should retain open RELEASE item'

        $vSpecDir = Split-Path -Parent $sManVer
        $att1 = Join-Path $vSpecDir 'ALPA-0040_mv\attachments\01__shot.png'
        Assert-That ([IO.File]::Exists($att1)) "Expected attachment $att1"
        Assert-That ([Convert]::ToBase64String([IO.File]::ReadAllBytes($att1)) -ceq [Convert]::ToBase64String($pngBytes)) 'Attachment bytes differ'
        $evLogV = Join-Path $vSpecDir 'ALPA-0040_mv\evidence\log.md'
        Assert-That ([IO.File]::Exists($evLogV) -and [IO.File]::ReadAllText($evLogV, $utf8).Contains('manual test PASS')) 'Evidence log missing PASS'

        $fpNow = [PQShell.Modern.InboxQuiz.InboxQuizSpecWriter]::CaptureFingerprint($sManVer)
        $w2 = $writer.RecordManualTestResult($sManVer, $true, 'second check', [string[]]@($shot2), $null, $null, $fpNow)
        Assert-That $w2.Success "Second attachment copy failed: $($w2.Message)"
        $att2 = Join-Path $vSpecDir 'ALPA-0040_mv\attachments\02__shot.png'
        Assert-That ([IO.File]::Exists($att2)) 'Second attachment must use 02__ prefix'
        Assert-That ([IO.File]::ReadAllBytes($att1).Length -eq $pngBytes.Length) '01__shot.png must not be overwritten'
    }

    Run-Case '13. Conflict guard, safety guard, external Re-check, Resume & zero batch-approve API' {
        $cPath = Join-Path $scratch 'conflict.md'
        Write-TextWithFormat $cPath "# C`n**Status:** BlockQuestions`n### 3.3 Owner inputs`n- **APPROVE:** Item`n" $false $false
        $staleFp = [PQShell.Modern.InboxQuiz.InboxQuizSpecWriter]::CaptureFingerprint($cPath)
        Write-TextWithFormat $cPath "# C`n**Status:** BlockQuestions`n<!-- robot edit -->`n### 3.3 Owner inputs`n- **APPROVE:** Item`n" $false $false
        $cRes = $writer.ApproveSpec($cPath, 'ok', 'APPROVE: Item', $today, 'Item', $staleFp)
        Assert-That ($cRes.Outcome -eq [PQShell.Modern.InboxQuiz.InboxSpecWriteOutcome]::ConflictDetected) "Expected ConflictDetected, got $($cRes.Outcome)"
        Assert-That ([IO.File]::ReadAllText($cPath, $utf8).Contains('<!-- robot edit -->')) 'Conflict must preserve disk edit'

        $safeMsg = ''
        Assert-That (-not [PQShell.Modern.InboxQuiz.InboxQuizSpecWriter]::AssertStatusHeaderUnchanged("**Status:** BlockQuestions`n", "**Status:** Approved`n", [ref]$safeMsg)) 'Status header guard must refuse mutation'

        $extRes = $tExt.Result
        Assert-That ($extRes.Success -and $extRes.Action -ceq 'moved' -and $extRes.TargetStatus -ceq 'Partial') "External recheck mismatch: $($extRes.Action) -> $($extRes.TargetStatus)"
        $extCall = $recordedCli | Where-Object { $_.Script -ceq 'check-external-blocks.ps1' } | Select-Object -First 1
        Assert-That ($null -ne $extCall -and ($extCall.Args -join ' ') -ceq '-Id ALPA-0050 -Json') 'External recheck CLI args mismatch'

        $bomPath = Join-Path $scratch 'bom-crlf.md'
        Write-TextWithFormat $bomPath "# B`n**Status:** BlockQuestions`n### 3.3 Owner inputs`n- **APPROVE:** Keep format`n" $true $true
        $bRes = $writer.ApproveSpec($bomPath, 'ok', 'APPROVE: Keep format', $today, 'Keep format', $null)
        Assert-That $bRes.Success "BOM/CRLF ApproveSpec failed: $($bRes.Message)"
        $bBytes = [IO.File]::ReadAllBytes($bomPath)
        Assert-That ($bBytes[0] -eq 0xEF -and $bBytes[1] -eq 0xBB -and $bBytes[2] -eq 0xBF) 'InboxQuizSpecWriter dropped UTF-8 BOM'
        $bText = [Text.UTF8Encoding]::new($true).GetString($bBytes)
        Assert-That ($bText.Contains("`r`n") -and -not ($bText.Replace("`r`n", '').Contains("`n"))) 'InboxQuizSpecWriter broke CRLF'

        $mockRunner = [TestCliRunner]::new()
        $mockSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $mockRunner, $writer, $null, $null)
        $stalled = [PQShell.Modern.InboxQuiz.StalledTicketItem]@{ Repo = 'ext'; TicketId = 'ALPA-0050'; TicketRef = 'ext:ALPA-0050' }
        $resSt = $mockSvc.ResumeStalledTicketAsync($stalled, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($resSt.Success -and $mockRunner.Calls.Count -eq 1 -and $mockRunner.Calls[0] -ceq 'pq.ps1 release ext:ALPA-0050') "Resume command mismatch: $($mockRunner.Calls -join '|')"

        $mockDs = [TestPortfolioDataService]::new()
        $mockDsSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $mockRunner, $writer, $mockDs, $null)
        $resDs = $mockDsSvc.ResumeStalledTicketAsync($stalled, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($resDs.Success -and $mockDs.HoldCalls.Count -eq 1 -and $mockDs.HoldCalls[0] -ceq 'ext:ALPA-0050:release') "HoldTargetAsync mismatch: $($mockDs.HoldCalls -join '|')"

        $enc = [PQShell.Modern.InboxQuiz.DefaultInboxCliRunner]::BuildEncodedCommand("C:\a'b\update.ps1", [string[]]@('-Id', 'ALPA-1', '-Status', 'In Progress'))
        $dec = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($enc))
        Assert-That ($dec.Contains("'C:\a''b\update.ps1'") -and $dec.Contains(' -Id ') -and $dec.Contains("'In Progress'")) "BuildEncodedCommand mismatch: $dec"

        foreach ($t in @([PQShell.Modern.InboxQuiz.InboxQuizSpecWriter], [PQShell.Modern.InboxQuiz.InboxQuizDecisionService])) {
            foreach ($m in $t.GetMethods()) {
                Assert-That ($m.Name -notmatch '(?i)ApproveAll|BatchApprove|ApproveBatch|ApproveMultiple|ApproveMany') "Forbidden method $($t.Name).$($m.Name)"
            }
        }
    }

    Run-Case '14. Spec Approvals controller, summary+markdown binding, individual-only guard (CANONR-1033)' {
        $u14Dir = Join-Path $scratch 'case14'
        $r14A = Join-Path $u14Dir 'a'
        $r14B = Join-Path $u14Dir 'b'
        $spec14A = New-ThrowawayRepo $r14A 'ALPA-0501' 's1' 'BlockQuestions' 'APPROVE: First idea' "# ALPA-0501_s1`n`n**Status:** BlockQuestions`n**Status note:** APPROVE: First idea`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **APPROVE:** First idea`n`nUniqueSearchTokenOne`n" $today
        $spec14B = New-ThrowawayRepo $r14B 'BETA-0502' 's2' 'BlockQuestions' 'APPROVE: Second idea' "# BETA-0502_s2`n`n**Status:** BlockQuestions`n**Status note:** APPROVE: Second idea`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **APPROVE:** Second idea`n`nUniqueSearchTokenTwo`n" $today

        $copied = [Collections.Generic.List[string]]::new()
        $hooks = [PQShell.Modern.InboxQuiz.InboxQuizHooks]@{
            CopyTextHandler = [Action[string]]{ param($t) $copied.Add($t) }
        }
        $uiCli = [TestCliRunner]::new()
        $uiSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $uiCli, $writer, $null, $null)
        $ctrl = [PQShell.Modern.InboxQuiz.SpecApprovalsTabController]::new($uiSvc, $hooks, $null, $null)
        $toasts = [Collections.Generic.List[PQShell.Modern.InboxQuiz.InboxToastEventArgs]]::new()
        $ctrl.add_ToastRaised({ param($s, $e) $toasts.Add($e) })

        $cardA = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem]@{
            Repo = 'alpha'; TicketId = 'ALPA-0501'; TicketRef = 'alpha:ALPA-0501'; Title = 'First Idea'; SpecPath = $spec14A; FullMarkdownPath = $spec14A
            SummaryLine = 'First idea'; StatusNote = 'APPROVE: First idea'; AgeDays = 3.2; FreesCount = 4
            WhatItIs = 'Feature one'; WhoNeedsIt = 'Owner'; WhatUserWillSee = 'Card A'; NotIncluded = 'Batch approve'; SizeAndRisk = 'Small'; OpenChoices = 'Default A'
        }
        $cardB = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem]@{
            Repo = 'beta'; TicketId = 'BETA-0502'; TicketRef = 'beta:BETA-0502'; Title = 'Second Idea'; SpecPath = $spec14B; FullMarkdownPath = $spec14B
            SummaryLine = 'Second idea'; StatusNote = 'APPROVE: Second idea'; AgeDays = 0.4; FreesCount = 0
        }
        $ctrl.SetItems([PQShell.Modern.InboxQuiz.SpecApprovalCardItem[]]@($cardA, $cardB))

        # 6-line summary + full markdown search/scroll/copy binding
        $sum = $ctrl.GetSelectedSummary()
        Assert-That ($null -ne $sum -and $sum.WhatItIs -ceq 'Feature one' -and $sum.OpenChoices -ceq 'Default A' -and $sum.AgeBadge -ceq '3d' -and $sum.ImpactBadge -ceq 'Frees 4') '6-line summary mismatch'
        Assert-That ($ctrl.MarkdownController.Document.Blocks.Count -gt 0 -and $ctrl.MarkdownController.Search('UniqueSearchTokenOne') -eq 1) 'Full markdown binding/search failed'
        Assert-That ($ctrl.CopySelectedMarkdown() -and $copied.Count -eq 1 -and $copied[0].Contains('UniqueSearchTokenOne')) 'CopySelectedMarkdown failed'

        # Request changes requires non-empty feedback, keeps card in BlockQuestions, reloads markdown
        Assert-That (-not $ctrl.CanRequestChanges) 'RequestChanges must be disabled with blank feedback'
        $badChg = $ctrl.RequestChangesSelectedAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That (-not $badChg.Success -and $uiCli.Calls.Count -eq 0) 'Blank feedback must fail without CLI call'
        $ctrl.FeedbackText = 'Clarify layout spacing'
        Assert-That $ctrl.CanRequestChanges 'RequestChanges must enable with feedback'
        $okChg = $ctrl.RequestChangesSelectedAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($okChg.Success -and $okChg.TargetStatus -ceq 'BlockQuestions' -and $ctrl.Items.Count -eq 2 -and $ctrl.LoadedMarkdownText.Contains('Clarify layout spacing')) 'RequestChanges reload failed'

        # Approve removes card A and advances to card B; Reject requires reason and removes card B
        $okApp = $ctrl.ApproveSelectedAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($okApp.Success -and $ctrl.Items.Count -eq 1 -and $ctrl.SelectedItem.TicketRef -ceq 'beta:BETA-0502') 'Approve must remove card A and advance to B'
        Assert-That ($ctrl.MarkdownController.Search('UniqueSearchTokenTwo') -eq 1) 'Advancing selection must reload markdown for B'
        Assert-That (-not $ctrl.CanReject) 'Reject must be disabled with blank reason'
        $ctrl.RejectReasonText = 'superseded'
        $okRej = $ctrl.RejectSelectedAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($okRej.Success -and $okRej.TargetStatus -ceq 'Archived' -and $ctrl.Items.Count -eq 0) 'Reject must archive and empty list'
        Assert-That (($toasts | Where-Object { $_.Kind -eq [PQShell.Modern.InboxQuiz.InboxToastKind]::Success }).Count -ge 3) 'Expected confirmation toasts on decisions'

        # Reflection guard: zero batch-approve / multi-select APIs on controller or hooks
        foreach ($t in @([PQShell.Modern.InboxQuiz.SpecApprovalsTabController], [PQShell.Modern.InboxQuiz.InboxQuizHooks])) {
            foreach ($m in $t.GetMethods()) {
                Assert-That ($m.Name -notmatch '(?i)ApproveAll|BatchApprove|ApproveBatch|ApproveMultiple|ApproveMany|SelectAll') "Forbidden method $($t.Name).$($m.Name)"
            }
        }
        $viewRaw = [IO.File]::ReadAllText($approvalsViewPath)
        Assert-That ($viewRaw.Contains('MarkdownViewerHost') -and $viewRaw.Contains('KitSplit') -and $viewRaw.Contains('KitCommandBar') -and $viewRaw.Contains('Discuss in AI Quiz session') -and $viewRaw.Contains('Request Changes') -and $viewRaw.Contains('Reject')) 'SpecApprovalsTabView missing required UI elements'
        $ctrl.Dispose()
    }

    Run-Case '15. Interactive Questions controller, affected chips, no auto-answer, partial retry (CANONR-1033)' {
        $u15Dir = Join-Path $scratch 'case15'
        $r15A = Join-Path $u15Dir 'a'
        $r15B = Join-Path $u15Dir 'b'
        $spec15A = New-ThrowawayRepo $r15A 'ALPA-0601' 'qa' 'BlockQuestions' 'Q: Pick mode?' "# QA`n**Status:** BlockQuestions`n**Status note:** Q: Pick mode?`n### Questions (v1, $today)`n- Q: Pick mode?`n" $today
        $spec15B = New-ThrowawayRepo $r15B 'BETA-0602' 'qb' 'BlockQuestions' 'Q: Pick mode?' "# QB`n**Status:** BlockQuestions`n**Status note:** Q: Pick mode?`n### Questions (v1, $today)`n- Q: Pick mode?`n" $today

        $cliCalls = [Collections.Generic.List[string]]::new()
        $retryState = @{ failOnce = $true }
        $qRunner = [DelegateCliRunner]::new([Func[PQShell.Modern.InboxQuiz.InboxCliRequest, PQShell.Modern.InboxQuiz.InboxCliResult]]{
            param($req)
            $cliCalls.Add(($req.Arguments -join ' '))
            if ($retryState.failOnce -and ($req.Arguments -contains 'BETA-0602')) {
                $retryState.failOnce = $false
                return [PQShell.Modern.InboxQuiz.InboxCliResult]@{ ExitCode = 1; ErrorOutput = 'simulated lock' }
            }
            return [PQShell.Modern.InboxQuiz.InboxCliResult]@{ ExitCode = 0; Output = 'ok' }
        })
        $qSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $qRunner, $writer, $null, $null)
        $qCtrl = [PQShell.Modern.InboxQuiz.InteractiveQuestionsTabController]::new($qSvc, $null, [string[]]@('ALPA-', 'BETA-'))

        $shared = [PQShell.Modern.InboxQuiz.SharedQuizQuestionGroup]@{
            ShareKey = 'pick mode'
            QuestionText = 'Pick output mode?'
            AffectedTickets = [string[]]@('alpha:ALPA-0601', 'beta:BETA-0602')
            Options = [PQShell.Modern.InboxQuiz.QuizQuestionOption[]]@(
                [PQShell.Modern.InboxQuiz.QuizQuestionOption]@{ Label = 'Strict'; Consequence = 'Fails fast on bad input'; IsRecommended = $true; RawText = 'Strict - Fails fast (recommended)' },
                [PQShell.Modern.InboxQuiz.QuizQuestionOption]@{ Label = 'Lenient'; Consequence = 'Ignores unknown fields'; IsRecommended = $false; RawText = 'Lenient - Ignores unknown fields' }
            )
            Items = [PQShell.Modern.InboxQuiz.QuizQuestionItem[]]@(
                [PQShell.Modern.InboxQuiz.QuizQuestionItem]@{ Repo = 'alpha'; TicketId = 'ALPA-0601'; TicketRef = 'alpha:ALPA-0601'; Title = 'Alpha Q'; SpecPath = $spec15A; QuestionText = 'Pick mode?' },
                [PQShell.Modern.InboxQuiz.QuizQuestionItem]@{ Repo = 'beta'; TicketId = 'BETA-0602'; TicketRef = 'beta:BETA-0602'; Title = 'Beta Q'; SpecPath = $spec15B; QuestionText = 'Pick mode?' }
            )
        }
        $qCtrl.SetGroups([PQShell.Modern.InboxQuiz.SharedQuizQuestionGroup[]]@($shared))

        # Affected chips list every ticket; (Recommended) is NEVER auto-selected or auto-answered
        $chips = $qCtrl.GetAffectedTicketChips()
        Assert-That ($chips.Count -eq 2 -and $chips[0].TicketRef -ceq 'alpha:ALPA-0601' -and $chips[1].TicketRef -ceq 'beta:BETA-0602') 'Affected ticket chips mismatch'
        Assert-That ($qCtrl.SelectedOptionIndex -eq -1 -and -not $qCtrl.CanSubmitAnswer -and $qCtrl.SubmitButtonCaption -ceq 'Answer 2 tickets') 'Recommended option must never auto-select'
        $emptySub = $qCtrl.SubmitAnswerAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($emptySub.TicketResults.Count -eq 0 -and $cliCalls.Count -eq 0) 'Submit without explicit click must not run CLI'

        # Partial failure keeps only failed ticket so owner can retry cleanly
        Assert-That ($qCtrl.SelectOption(0) -and $qCtrl.CanSubmitAnswer -and $qCtrl.EffectiveAnswerText -ceq 'Strict') 'Explicit option selection failed'
        $partRes = $qCtrl.SubmitAnswerAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That (-not $partRes.AllSucceeded -and $qCtrl.Groups.Count -eq 1 -and $qCtrl.AffectedTickets.Count -eq 1 -and $qCtrl.AffectedTickets[0] -ceq 'beta:BETA-0602') 'Partial failure must retain only failed ticket'

        # Custom answer overrides option and clears group on success
        $qCtrl.CustomAnswerText = 'Custom strict'
        Assert-That ($qCtrl.SelectedOptionIndex -eq -1 -and $qCtrl.EffectiveAnswerText -ceq 'Custom strict') 'Custom answer must override option'
        $retryRes = $qCtrl.SubmitAnswerAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($retryRes.AllSucceeded -and $qCtrl.Groups.Count -eq 0) 'Retry must succeed and remove group'

        $qViewRaw = [IO.File]::ReadAllText($questionsViewPath)
        Assert-That ($qViewRaw.Contains('KitChipStrip') -and $qViewRaw.Contains('(Recommended)') -and $qViewRaw.Contains('Custom answer') -and $qViewRaw.Contains('Discuss in AI Quiz session')) 'InteractiveQuestionsTabView missing required UI elements'
        $qCtrl.Dispose()
    }

    Run-Case '16. Voice seam hidden-when-null, live availability toggle & non-auto-submit (CANONR-1033)' {
        $vCli = [TestCliRunner]::new()
        $vSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $vCli, $writer, $null, $null)

        # Unregistered provider => hidden on both tabs
        $aNull = [PQShell.Modern.InboxQuiz.SpecApprovalsTabController]::new($vSvc, [PQShell.Modern.InboxQuiz.InboxQuizHooks]::Empty, $null, $null)
        $qNull = [PQShell.Modern.InboxQuiz.InteractiveQuestionsTabController]::new($vSvc, [PQShell.Modern.InboxQuiz.InboxQuizHooks]::Empty, $null)
        Assert-That (-not $aNull.IsVoiceDictationVisible -and -not $qNull.IsVoiceDictationVisible) 'Voice buttons must stay hidden when provider is null'
        $aNull.Dispose(); $qNull.Dispose()

        $mockVoice = [MockVoiceInputProvider]::new()
        $vHooks = [PQShell.Modern.InboxQuiz.InboxQuizHooks]@{ VoiceInputProvider = $mockVoice }
        $aCtrl = [PQShell.Modern.InboxQuiz.SpecApprovalsTabController]::new($vSvc, $vHooks, $null, $null)
        $qCtrl = [PQShell.Modern.InboxQuiz.InteractiveQuestionsTabController]::new($vSvc, $vHooks, $null)
        $vCounts = @{ a = 0; q = 0 }
        $aCtrl.add_StateChanged({ $vCounts.a++ })
        $qCtrl.add_StateChanged({ $vCounts.q++ })

        Assert-That (-not $aCtrl.IsVoiceDictationVisible -and -not $qCtrl.IsVoiceDictationVisible) 'Unavailable provider must keep voice hidden'
        $mockVoice.IsAvailable = $true
        Assert-That ($aCtrl.IsVoiceDictationVisible -and $qCtrl.IsVoiceDictationVisible -and $vCounts.a -gt 0 -and $vCounts.q -gt 0) 'AvailabilityChanged must reveal voice buttons'

        $aCtrl.FeedbackText = 'Initial note'
        $mockVoice.NextText = "extra spoken`nline"
        $vResA = $aCtrl.DictateFeedbackAsync('en', [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($vResA.Succeeded -and $aCtrl.FeedbackText -ceq 'Initial note extra spoken line' -and $vCli.Calls.Count -eq 0) 'DictateFeedback must merge without auto-submit'

        $mockVoice.NextText = 'spoken answer'
        $vResQ = $qCtrl.DictateCustomAnswerAsync('en', [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($vResQ.Succeeded -and $qCtrl.CustomAnswerText -ceq 'spoken answer' -and $vCli.Calls.Count -eq 0) 'DictateCustomAnswer must merge without auto-submit'

        $mockVoice.IsAvailable = $false
        Assert-That (-not $aCtrl.IsVoiceDictationVisible -and -not $qCtrl.IsVoiceDictationVisible) 'Disabling provider must hide voice buttons again'
        $aCtrl.Dispose(); $qCtrl.Dispose()
    }

    Run-Case '17. AI Quiz escalation, workbench, selective session, build & empty hooks (CANONR-1033)' {
        $emptyHooks = [PQShell.Modern.InboxQuiz.InboxQuizHooks]::Empty
        Assert-That (-not $emptyHooks.CanEscalateToAiQuiz -and -not $emptyHooks.CanOpenWorkbench -and -not $emptyHooks.CanLaunchSelectiveSession -and -not $emptyHooks.CanDictateVoice -and -not $emptyHooks.CanLaunchBuild) 'Empty hooks must report all seams disabled'
        Assert-That (-not $emptyHooks.EscalateToAiQuizAsync([PQShell.Modern.InboxQuiz.InboxAiQuizEscalationRequest]@{ Repo = 'a'; TicketId = 'T-1' }).GetAwaiter().GetResult().Launched) 'Empty escalation must fail safely'
        Assert-That (-not $emptyHooks.TryOpenWorkbench('a', 'T-1')) 'Empty workbench opener must return false'
        Assert-That (-not $emptyHooks.LaunchBuildOrFolderAsync([PQShell.Modern.InboxQuiz.InboxBuildLaunchRequest]@{ Repo = 'a' }).GetAwaiter().GetResult().Opened) 'Empty build launcher must fail safely'

        $esc = [MockAiQuizEscalator]::new()
        $wb = [MockTicketWorkbenchOpener]::new()
        $sel = [MockSelectiveSessionLauncher]::new()
        $bld = [MockBuildLauncher]::new()
        $hooks = [PQShell.Modern.InboxQuiz.InboxQuizHooks]@{
            AiQuizEscalator = $esc
            TicketWorkbenchOpener = $wb
            SelectiveSessionLauncher = $sel
            BuildLauncher = $bld
        }
        $hSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, [TestCliRunner]::new(), $writer, $null, $null)
        $aCtrl = [PQShell.Modern.InboxQuiz.SpecApprovalsTabController]::new($hSvc, $hooks, $null, $null)
        $aCtrl.SetItems([PQShell.Modern.InboxQuiz.SpecApprovalCardItem[]]@(
            [PQShell.Modern.InboxQuiz.SpecApprovalCardItem]@{ Repo = 'canon'; TicketId = 'CANONR-1033'; TicketRef = 'canon:CANONR-1033'; SpecPath = 'PLAN/a.md'; SummaryLine = 'Approve UI' }
        ))
        $escRes = $aCtrl.DiscussSelectedInAiQuizAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($escRes.Launched -and $esc.Requests.Count -eq 1 -and $esc.Requests[0].SlashCommand -ceq '/sq canon:CANONR-1033' -and $esc.Requests[0].SourceTab -eq [PQShell.Modern.InboxQuiz.InboxTabKind]::SpecApprovals) 'Approval AI Quiz escalation mismatch'
        Assert-That ($aCtrl.OpenSelectedInWorkbench() -and $wb.Opened[0] -ceq 'canon:CANONR-1033|PLAN/a.md') 'Workbench opener hook mismatch'

        $qCtrl = [PQShell.Modern.InboxQuiz.InteractiveQuestionsTabController]::new($hSvc, $hooks, $null)
        $qCtrl.SetGroups([PQShell.Modern.InboxQuiz.SharedQuizQuestionGroup[]]@(
            [PQShell.Modern.InboxQuiz.SharedQuizQuestionGroup]@{
                ShareKey = 'k'; QuestionText = 'Q?'; AffectedTickets = [string[]]@('proj:PRJ-99')
                Items = [PQShell.Modern.InboxQuiz.QuizQuestionItem[]]@([PQShell.Modern.InboxQuiz.QuizQuestionItem]@{ Repo = 'proj'; TicketId = 'PRJ-99'; TicketRef = 'proj:PRJ-99'; SpecPath = 'PLAN/q.md'; QuestionText = 'Q?' })
            }
        ))
        $escQ = $qCtrl.DiscussSelectedInAiQuizAsync($null, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($escQ.Launched -and $esc.Requests[1].SlashCommand -ceq '/sq proj:PRJ-99' -and $esc.Requests[1].SourceTab -eq [PQShell.Modern.InboxQuiz.InboxTabKind]::Questions) 'Question AI Quiz escalation mismatch'

        $selRes = $hooks.LaunchSelectiveSessionAsync([PQShell.Modern.Workbench.SelectiveSessionRequest]@{ RepoKey = 'proj'; TicketId = 'PRJ-99'; Target = 'proj:PRJ-99' }).GetAwaiter().GetResult()
        $bldRes = $hooks.LaunchBuildOrFolderAsync([PQShell.Modern.InboxQuiz.InboxBuildLaunchRequest]@{ Repo = 'proj'; TicketId = 'PRJ-99'; BuildHintPath = 'bin/app.apk' }).GetAwaiter().GetResult()
        Assert-That ($selRes.Launched -and $sel.Requests.Count -eq 1 -and $bldRes.Opened -and $bld.Requests[0].BuildHintPath -ceq 'bin/app.apk') 'Selective session or build launcher hook mismatch'
        $aCtrl.Dispose(); $qCtrl.Dispose()
    }

    Run-Case '18. Owner Actions 9 sittings, Done/Defer enablement & routing (CANONR-1034)' {
        $u18Dir = Join-Path $scratch 'case18'
        $r18 = Join-Path $u18Dir 'r'
        $spec18 = New-ThrowawayRepo $r18 'ALPA-0701' 'act1' 'BlockQuestions' 'DO: Sign in to console' "# ALPA-0701_act1`n`n**Status:** BlockQuestions`n**Status note:** DO: Sign in to console`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **Related tickets:** none`n- **DO:** Sign in to console`n" $today
        $spec18b = New-ThrowawayRepo $r18 'ALPA-0702' 'act2' 'BlockQuestions' 'DO: Listen on phone' "# ALPA-0702_act2`n`n**Status:** BlockQuestions`n**Status note:** DO: Listen on phone`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **Related tickets:** none`n- **DO:** Listen on phone`n" $today

        $oaCli = [TestCliRunner]::new()
        $oaEsc = [MockAiQuizEscalator]::new()
        $oaWb = [MockTicketWorkbenchOpener]::new()
        $oaVoice = [MockVoiceInputProvider]::new()
        $oaHooks = [PQShell.Modern.InboxQuiz.InboxQuizHooks]@{
            AiQuizEscalator = $oaEsc
            TicketWorkbenchOpener = $oaWb
            VoiceInputProvider = $oaVoice
        }
        $oaSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $oaCli, $writer, $null, $null)
        $oaCtrl = [PQShell.Modern.InboxQuiz.OwnerActionsTabController]::new($oaSvc, $oaHooks, [string[]]@('ALPA-'))
        $oaToasts = [Collections.Generic.List[PQShell.Modern.InboxQuiz.InboxToastEventArgs]]::new()
        $oaCtrl.add_ToastRaised({ param($s, $e) $oaToasts.Add($e) })

        # All 9 fixed sitting types in canonical order.
        $fixedKeys = (@([PQShell.Modern.InboxQuiz.OwnerActionsTabController]::GetFixedSittings()) | ForEach-Object { $_.Key }) -join ','
        Assert-That ($fixedKeys -ceq 'go,release,money,account,permission,switch,physical,destructive,unsorted') "Fixed sitting order mismatch: $fixedKeys"
        Assert-That (-not $oaCtrl.IsVoiceDictationVisible) 'Voice button must stay hidden when unavailable'

        $actA = [PQShell.Modern.InboxQuiz.OwnerActionItem]@{
            Repo = 'alpha'; TicketId = 'ALPA-0701'; TicketRef = 'alpha:ALPA-0701'; Title = 'Console Login'; SpecPath = $spec18
            Status = 'BlockQuestions'; StatusNote = 'DO: Sign in to console'; PrimaryActionText = 'Sign in to console'
            ActionTexts = [string[]]@('Sign in to console'); SittingKind = [PQShell.Modern.InboxQuiz.OwnerSittingKind]::Account; SittingKey = 'account'
            FreesCount = 3; UnblockChain = [string[]]@('alpha:ALPA-0801', 'alpha:ALPA-0802', 'beta:BETA-0803')
        }
        $actB = [PQShell.Modern.InboxQuiz.OwnerActionItem]@{
            Repo = 'alpha'; TicketId = 'ALPA-0702'; TicketRef = 'alpha:ALPA-0702'; Title = 'Audio Check'; SpecPath = $spec18b
            Status = 'BlockQuestions'; StatusNote = 'DO: Listen on phone'; PrimaryActionText = 'Listen on phone'
            ActionTexts = [string[]]@('Listen on phone'); SittingKind = [PQShell.Modern.InboxQuiz.OwnerSittingKind]::Physical; SittingKey = 'physical'
            FreesCount = 1; UnblockChain = [string[]]@('alpha:ALPA-0804')
        }
        $oaCtrl.SetItems([PQShell.Modern.InboxQuiz.OwnerActionItem[]]@($actA, $actB))

        $summaries = $oaCtrl.GetAllSittingSummaries()
        Assert-That ($summaries.Count -eq 9) "Expected 9 sitting summaries, got $($summaries.Count)"
        $accSum = $summaries | Where-Object { $_.SittingKey -ceq 'account' }
        $phySum = $summaries | Where-Object { $_.SittingKey -ceq 'physical' }
        Assert-That ($accSum.ItemCount -eq 1 -and $accSum.TotalFreesCount -eq 3) 'Account sitting FreesCount mismatch'
        Assert-That ($phySum.ItemCount -eq 1 -and $phySum.TotalFreesCount -eq 1) 'Physical sitting FreesCount mismatch'
        Assert-That ($oaCtrl.DisplayRows.Count -eq 4 -and $oaCtrl.DisplayRows[0].IsSittingHeader -and $oaCtrl.DisplayRows[1].Item.TicketRef -ceq 'alpha:ALPA-0701') 'DisplayRows grouping mismatch'

        # Done strictly disabled until observed result entered; blank submit refuses with zero CLI calls.
        Assert-That (-not $oaCtrl.CanMarkDone -and $oaCtrl.CanDeferItem -and $oaCtrl.CanDeferSitting) 'Initial Done/Defer enablement mismatch'
        $badDone = $oaCtrl.CompleteSelectedAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That (-not $badDone.Success -and $oaCli.Calls.Count -eq 0) 'Blank Done must fail without CLI call'

        # Voice dictation merges without auto-submit.
        $oaVoice.IsAvailable = $true
        Assert-That $oaCtrl.IsVoiceDictationVisible 'Voice must reveal when available'
        $oaVoice.NextText = 'token renewed'
        $vRes = $oaCtrl.DictateObservedResultAsync('en', [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($vRes.Succeeded -and $oaCtrl.ObservedResultText -ceq 'token renewed' -and $oaCtrl.CanMarkDone -and $oaCli.Calls.Count -eq 0) 'Voice dictation must enable Done without auto-submit'

        # AI Quiz escalation & workbench opener.
        $escRes = $oaCtrl.DiscussSelectedInAiQuizAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($escRes.Launched -and $oaEsc.Requests[0].SlashCommand -ceq '/sq alpha:ALPA-0701' -and $oaEsc.Requests[0].SourceTab -eq [PQShell.Modern.InboxQuiz.InboxTabKind]::OwnerActions) 'OwnerActions AI Quiz escalation mismatch'
        Assert-That ($oaCtrl.OpenSelectedInWorkbench() -and $oaWb.Opened[0] -ceq "alpha:ALPA-0701|$spec18") 'OwnerActions workbench hook mismatch'

        # Defer single item routes to owner-acts.ps1 -Defer <ref> and removes it.
        $defItem = $oaCtrl.DeferSelectedAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($defItem.Success -and $oaCli.Calls[0] -ceq 'owner-acts.ps1 -Defer alpha:ALPA-0701' -and $oaCtrl.Items.Count -eq 1 -and $oaCtrl.SelectedItem.TicketRef -ceq 'alpha:ALPA-0702') 'Defer item routing mismatch'

        # Defer sitting routes to owner-acts.ps1 -Defer <sittingKey>.
        $defSit = $oaCtrl.DeferSelectedSittingAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($defSit.Success -and $oaCli.Calls[1] -ceq 'owner-acts.ps1 -Defer physical' -and $oaCtrl.Items.Count -eq 0) 'Defer sitting routing mismatch'

        # Done completes spec write-back and removes settled item.
        $oaCtrl.SetItems([PQShell.Modern.InboxQuiz.OwnerActionItem[]]@($actA))
        $oaCtrl.ObservedResultText = 'Signed in cleanly'
        $okDone = $oaCtrl.CompleteSelectedAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($okDone.Success -and $oaCtrl.Items.Count -eq 0 -and ([IO.File]::ReadAllText($spec18, $utf8)).Contains('Signed in cleanly')) 'CompleteSelectedAsync failed'
        Assert-That (@($oaToasts | Where-Object { $_.Kind -eq [PQShell.Modern.InboxQuiz.InboxToastKind]::Success }).Count -ge 1) 'Expected success toast'

        $oaRaw = [IO.File]::ReadAllText($ownerActionsViewPath)
        Assert-That ($oaRaw.Contains('KitSplit') -and $oaRaw.Contains('KitCommandBar') -and $oaRaw.Contains('KitTextBox') -and $oaRaw.Contains('Discuss in AI Quiz session') -and $oaRaw.Contains('"Defer"') -and $oaRaw.Contains('"Done"')) 'OwnerActionsTabView missing required UI elements'
        $oaCtrl.Dispose()
    }

    Run-Case '19. Manual Device Tests filter, build launch, attachments & Pass/Fail (CANONR-1034)' {
        $u19Dir = Join-Path $scratch 'case19'
        $r19 = Join-Path $u19Dir 'r'
        $s19And = New-ThrowawayRepo $r19 'ANDR-0710' 'rot' 'BlockNeedUserTest' 'Check rotation' ("# ANDR-0710_rot`n`n**Status:** BlockNeedUserTest`n**Device check:** Verify rotation on phone`n`n## Last Audit`n`n**Date:** 26-12-25 10:00 | **Mode:** static | **Outcome:** Implemented`n**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 1 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0`n`n### Checks run`n- " + '`' + 'pwsh -NoProfile -Command "Write-Output ok"' + '`' + " - exit 0 - expected: ok | actual: ok`n") $today
        $s19Win = New-ThrowawayRepo $r19 'WINP-0711' 'dpi' 'BlockNeedUserTest' 'Check scaling' ("# WINP-0711_dpi`n`n**Status:** BlockNeedUserTest`n**Device check:** Verify 150% scaling`n`n## Last Audit`n`n**Date:** 26-12-25 10:00 | **Mode:** static | **Outcome:** Implemented`n**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 1 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0`n`n### Checks run`n- " + '`' + 'pwsh -NoProfile -Command "Write-Output ok"' + '`' + " - exit 0 - expected: ok | actual: ok`n") $today

        $mCli = [TestCliRunner]::new()
        $mBuild = [MockBuildLauncher]::new()
        $mEsc = [MockAiQuizEscalator]::new()
        $mVoice = [MockVoiceInputProvider]::new()
        $mHooks = [PQShell.Modern.InboxQuiz.InboxQuizHooks]@{
            BuildLauncher = $mBuild
            AiQuizEscalator = $mEsc
            VoiceInputProvider = $mVoice
        }
        $mSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $mCli, $writer, $null, $null)
        $mCtrl = [PQShell.Modern.InboxQuiz.ManualTestsTabController]::new($mSvc, $mHooks)

        $mAnd = [PQShell.Modern.InboxQuiz.ManualDeviceTestItem]@{
            Repo = 'andr'; TicketId = 'ANDR-0710'; TicketRef = 'andr:ANDR-0710'; Title = 'Rotation'; SpecPath = $s19And
            Platform = [PQShell.Modern.InboxQuiz.ManualTestPlatform]::Android; DeviceChecks = [string[]]@('Verify rotation on phone')
            BuildHintPath = 'build/app.apk'; FreesCount = 2
        }
        $mWin = [PQShell.Modern.InboxQuiz.ManualDeviceTestItem]@{
            Repo = 'winp'; TicketId = 'WINP-0711'; TicketRef = 'winp:WINP-0711'; Title = 'DPI Scaling'; SpecPath = $s19Win
            Platform = [PQShell.Modern.InboxQuiz.ManualTestPlatform]::Windows; DeviceChecks = [string[]]@('Verify 150% scaling')
            BuildHintPath = 'dist/app.exe'; FreesCount = 1
        }
        $mCtrl.SetItems([PQShell.Modern.InboxQuiz.ManualDeviceTestItem[]]@($mAnd, $mWin))

        # Platform filter chips + search filtering.
        $chipsAll = $mCtrl.GetPlatformChips()
        Assert-That ($chipsAll.Count -eq 5 -and ($chipsAll | Where-Object { $_.Label -ceq 'All' }).Count -eq 2 -and ($chipsAll | Where-Object { $_.Label -ceq 'Android' }).Count -eq 1 -and ($chipsAll | Where-Object { $_.Label -ceq 'Windows' }).Count -eq 1) 'Platform chip counts mismatch'
        $mCtrl.SetPlatformFilter([PQShell.Modern.InboxQuiz.ManualTestPlatform]::Android)
        Assert-That ($mCtrl.Items.Count -eq 1 -and $mCtrl.SelectedItem.TicketRef -ceq 'andr:ANDR-0710') 'Android platform filter mismatch'
        $mCtrl.SearchText = 'scaling'
        Assert-That ($mCtrl.Items.Count -eq 0) 'Combined Android + scaling search must yield 0'
        $mCtrl.ClearFilters()
        Assert-That ($mCtrl.Items.Count -eq 2) 'ClearFilters must restore both items'

        # Build launcher + AI Quiz escalation.
        $mCtrl.SelectByTicketRef('andr:ANDR-0710') | Out-Null
        $bldRes = $mCtrl.LaunchSelectedBuildAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($bldRes.Opened -and $mBuild.Requests.Count -eq 1 -and $mBuild.Requests[0].BuildHintPath -ceq 'build/app.apk' -and $mCli.Calls.Count -eq 0) 'Build launcher must not invoke publish/CLI'
        $escM = $mCtrl.DiscussSelectedInAiQuizAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($escM.Launched -and $mEsc.Requests[0].SourceTab -eq [PQShell.Modern.InboxQuiz.InboxTabKind]::ManualTests) 'ManualTests AI Quiz escalation mismatch'

        # Screenshot staging rejects non-PNG bytes and stages valid file + PNG.
        Assert-That (-not $mCtrl.SetClipboardScreenshotPng([byte[]](1,2,3,4))) 'Non-PNG bytes must be rejected'
        Assert-That ($mCtrl.AddAttachmentFile($shot1) -and -not $mCtrl.AddAttachmentFile($shot1)) 'File staging/dedup failed'

        # Pass removes item and copies screenshot non-overwriting to attachments/.
        $passRes = $mCtrl.PassSelectedAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($passRes.Success -and $mCtrl.AllItems.Count -eq 1 -and $mCtrl.Items.Count -eq 1 -and $mCtrl.SelectedItem.TicketRef -ceq 'winp:WINP-0711') 'Pass must remove item from waiting list'
        $attAnd = Join-Path (Split-Path -Parent $s19And) 'ANDR-0710_rot\attachments\01__shot.png'
        Assert-That ([IO.File]::Exists($attAnd)) "Expected copied attachment $attAnd"

        # Fail requires non-empty notes, supports voice dictation without auto-submit, copies file + clipboard PNG.
        Assert-That (-not $mCtrl.CanFail) 'Fail must be disabled with blank notes'
        $badFail = $mCtrl.FailSelectedAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That (-not $badFail.Success) 'Blank Fail must be refused'
        $mVoice.IsAvailable = $true
        $mVoice.NextText = 'clipped header at 150%'
        $vM = $mCtrl.DictateNotesAsync('en', [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($vM.Succeeded -and $mCtrl.NotesText -ceq 'clipped header at 150%' -and $mCtrl.CanFail) 'Manual test dictation mismatch'
        Assert-That ($mCtrl.AddAttachmentFile($shot1) -and $mCtrl.SetClipboardScreenshotPng($pngBytes)) 'Staging file + clipboard PNG failed'
        $failRes = $mCtrl.FailSelectedAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($failRes.Success -and $failRes.TargetStatus -ceq 'Partial' -and $mCtrl.AllItems.Count -eq 0) 'Fail must move to Partial and remove item'
        $winAttDir = Join-Path (Split-Path -Parent $s19Win) 'WINP-0711_dpi\attachments'
        Assert-That (@(Get-ChildItem -LiteralPath $winAttDir -File).Count -eq 2) 'Expected 2 non-overwriting attachments on Fail'

        # Empty hooks hide build launcher & voice.
        $mEmpty = [PQShell.Modern.InboxQuiz.ManualTestsTabController]::new($mSvc, [PQShell.Modern.InboxQuiz.InboxQuizHooks]::Empty)
        Assert-That (-not $mEmpty.IsLaunchBuildVisible -and -not $mEmpty.IsVoiceDictationVisible) 'Unregistered launcher/voice must stay hidden'
        $mEmpty.Dispose(); $mCtrl.Dispose()

        $mtRaw = [IO.File]::ReadAllText($manualTestsViewPath)
        Assert-That ($mtRaw.Contains('KitChipStrip') -and $mtRaw.Contains('OpenFileDialog') -and $mtRaw.Contains('Clipboard.ContainsImage') -and $mtRaw.Contains('PngBitmapEncoder') -and $mtRaw.Contains('Launch Build / Open Folder') -and $mtRaw.Contains('Attach Screenshot') -and $mtRaw.Contains('Fail with notes') -and $mtRaw.Contains('Discuss in AI Quiz session')) 'ManualTestsTabView missing required UI elements'
    }

    Run-Case '20. External Waits explicit-only Re-check (zero auto-network) & 5 formats (CANONR-1034)' {
        $extCalls = [Collections.Generic.List[string]]::new()
        $extRunner = [DelegateCliRunner]::new([Func[PQShell.Modern.InboxQuiz.InboxCliRequest, PQShell.Modern.InboxQuiz.InboxCliResult]]{
            param($req)
            $extCalls.Add([IO.Path]::GetFileName($req.ScriptPath) + ' ' + ($req.Arguments -join ' '))
            if ($req.Arguments -contains 'ALPA-0801') {
                return [PQShell.Modern.InboxQuiz.InboxCliResult]@{ ExitCode = 0; Output = '[{"repo":"a","id":"ALPA-0801","action":"moved","targetStatus":"Partial","reason":"PR needs changes"}]' }
            }
            return [PQShell.Modern.InboxQuiz.InboxCliResult]@{ ExitCode = 0; Output = '[{"repo":"b","id":"BETA-0802","action":"none","targetStatus":"BlockExternal","reason":"Still in review"}]' }
        })
        $extEsc = [MockAiQuizEscalator]::new()
        $extHooks = [PQShell.Modern.InboxQuiz.InboxQuizHooks]@{ AiQuizEscalator = $extEsc }
        $extSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $extRunner, $writer, $null, $null)
        $extCtrl = [PQShell.Modern.InboxQuiz.ExternalAndStalledTabController]::new($extSvc, $extHooks)

        # Verify all 5 parsed target label formats.
        Assert-That ([PQShell.Modern.InboxQuiz.ExternalAndStalledTabController]::FormatTargetLabel([PQShell.Modern.InboxQuiz.ExternalTargetInfo]@{ Kind = 'winget-pr'; Ref = '#123' }) -ceq 'winget PR: #123') 'winget-pr format mismatch'
        Assert-That ([PQShell.Modern.InboxQuiz.ExternalAndStalledTabController]::FormatTargetLabel([PQShell.Modern.InboxQuiz.ExternalTargetInfo]@{ Kind = 'msstore'; Ref = '9NBL' }) -ceq 'MS Store: 9NBL') 'msstore format mismatch'
        Assert-That ([PQShell.Modern.InboxQuiz.ExternalAndStalledTabController]::FormatTargetLabel([PQShell.Modern.InboxQuiz.ExternalTargetInfo]@{ Kind = 'play'; Ref = 'com.app'; ListingOnly = $true }) -ceq 'Google Play (listing): com.app') 'play listing format mismatch'
        Assert-That ([PQShell.Modern.InboxQuiz.ExternalAndStalledTabController]::FormatTargetLabel([PQShell.Modern.InboxQuiz.ExternalTargetInfo]@{ Kind = 'chrome'; Ref = 'abc' }) -ceq 'Chrome Web Store: abc') 'chrome format mismatch'
        Assert-That ([PQShell.Modern.InboxQuiz.ExternalAndStalledTabController]::FormatTargetLabel([PQShell.Modern.InboxQuiz.ExternalTargetInfo]@{ Kind = 'edge'; Ref = 'def' }) -ceq 'Edge Add-ons: def') 'edge format mismatch'

        $w1 = [PQShell.Modern.InboxQuiz.ExternalWaitItem]@{ Repo = 'a'; TicketId = 'ALPA-0801'; TicketRef = 'a:ALPA-0801'; Title = 'Winget'; SpecPath = $sExt; StatusNote = 'PR #1' }
        $w2 = [PQShell.Modern.InboxQuiz.ExternalWaitItem]@{ Repo = 'b'; TicketId = 'BETA-0802'; TicketRef = 'b:BETA-0802'; Title = 'Store'; SpecPath = $sExt; StatusNote = 'MS Store' }

        # Loading and selecting items MUST execute zero CLI/network calls.
        $extCtrl.SetExternalWaits([PQShell.Modern.InboxQuiz.ExternalWaitItem[]]@($w1, $w2))
        $extCtrl.SelectExternalIndex(1) | Out-Null
        $extCtrl.SelectExternalIndex(0) | Out-Null
        Assert-That ($extCalls.Count -eq 0 -and -not $extCtrl.HasExternalBanner) 'External Waits must never poll automatically on load/select'

        # Explicit single-ticket Re-check moves w1 out and updates banner.
        $r1 = $extCtrl.RecheckSelectedExternalAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($r1.Success -and $extCalls.Count -eq 1 -and $extCalls[0] -ceq 'check-external-blocks.ps1 -Id ALPA-0801 -Json') 'Single re-check CLI call mismatch'
        Assert-That ($extCtrl.ExternalWaits.Count -eq 1 -and $extCtrl.HasExternalBanner -and $extCtrl.ExternalBannerKind -eq [PQShell.Modern.InboxQuiz.InboxToastKind]::Success) 'Moved wait must be removed with success banner'

        # Explicit visible-list Re-check keeps still-waiting w2 and records result.
        $vis = $extCtrl.RecheckVisibleExternalAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($vis.Count -eq 1 -and $extCalls.Count -eq 2 -and $extCtrl.ExternalWaits.Count -eq 1 -and $extCtrl.LastRecheckResults.ContainsKey('b:BETA-0802')) 'Visible re-check mismatch'

        $escExt = $extCtrl.DiscussSelectedExternalInAiQuizAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($escExt.Launched -and $extEsc.Requests[0].SourceTab -eq [PQShell.Modern.InboxQuiz.InboxTabKind]::ExternalAndStalled) 'External AI Quiz escalation mismatch'
        $extCtrl.Dispose()
    }

    Run-Case '21. Stalled Recovery 4 kinds, action routing & view contract (CANONR-1034)' {
        $stCli = [TestCliRunner]::new()
        $stEsc = [MockAiQuizEscalator]::new()
        $stWb = [MockTicketWorkbenchOpener]::new()
        $stSel = [MockSelectiveSessionLauncher]::new()
        $stHooks = [PQShell.Modern.InboxQuiz.InboxQuizHooks]@{
            AiQuizEscalator = $stEsc
            TicketWorkbenchOpener = $stWb
            SelectiveSessionLauncher = $stSel
        }
        $stSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $stCli, $writer, $null, $null)
        $stCtrl = [PQShell.Modern.InboxQuiz.ExternalAndStalledTabController]::new($stSvc, $stHooks)

        Assert-That ([PQShell.Modern.InboxQuiz.ExternalAndStalledTabController]::FormatStallKindBadge([PQShell.Modern.InboxQuiz.StalledTicketKind]::IdleHold) -ceq '[IDLE HOLD]') 'IdleHold badge mismatch'
        Assert-That ([PQShell.Modern.InboxQuiz.ExternalAndStalledTabController]::FormatStallKindBadge([PQShell.Modern.InboxQuiz.StalledTicketKind]::Quarantined) -ceq '[QUARANTINED]') 'Quarantined badge mismatch'
        Assert-That ([PQShell.Modern.InboxQuiz.ExternalAndStalledTabController]::FormatStallKindBadge([PQShell.Modern.InboxQuiz.StalledTicketKind]::Dropped) -ceq '[DROPPED]') 'Dropped badge mismatch'
        Assert-That ([PQShell.Modern.InboxQuiz.ExternalAndStalledTabController]::FormatStallKindBadge([PQShell.Modern.InboxQuiz.StalledTicketKind]::QueueHold) -ceq '[QUEUE HOLD]') 'QueueHold badge mismatch'

        $st1 = [PQShell.Modern.InboxQuiz.StalledTicketItem]@{ Repo = 'alpha'; TicketId = 'ALPA-0901'; TicketRef = 'alpha:ALPA-0901'; Title = 'Quarantined'; SpecPath = $sExt; StallKind = [PQShell.Modern.InboxQuiz.StalledTicketKind]::Quarantined; Reason = 'repeat-thrash' }
        $st2 = [PQShell.Modern.InboxQuiz.StalledTicketItem]@{ Repo = 'beta'; TicketId = 'BETA-0902'; TicketRef = 'beta:BETA-0902'; Title = 'Held'; SpecPath = $sExt; StallKind = [PQShell.Modern.InboxQuiz.StalledTicketKind]::QueueHold; Reason = 'held in PORTFOLIO_QUEUE.md' }
        $stCtrl.SetStalledTickets([PQShell.Modern.InboxQuiz.StalledTicketItem[]]@($st1, $st2))

        Assert-That ($stCtrl.OpenSelectedStalledInWorkbench() -and $stWb.Opened[0] -ceq "alpha:ALPA-0901|$sExt") 'Stalled workbench opener mismatch'
        $selRes = $stCtrl.LaunchSelectedStalledSessionAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($selRes.Launched -and $stSel.Requests[0].Target -ceq 'alpha:ALPA-0901') 'Stalled selective session mismatch'
        $escSt = $stCtrl.DiscussSelectedStalledInAiQuizAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($escSt.Launched -and $stEsc.Requests[0].SourceTab -eq [PQShell.Modern.InboxQuiz.InboxTabKind]::ExternalAndStalled) 'Stalled AI Quiz escalation mismatch'

        $resSt = $stCtrl.ResumeSelectedStalledAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($resSt.Success -and $stCli.Calls[0] -ceq 'pq.ps1 release alpha:ALPA-0901' -and $stCtrl.StalledTickets.Count -eq 1 -and $stCtrl.SelectedStalledItem.TicketRef -ceq 'beta:BETA-0902') 'Stalled Resume routing mismatch'

        $stEmpty = [PQShell.Modern.InboxQuiz.ExternalAndStalledTabController]::new($stSvc, [PQShell.Modern.InboxQuiz.InboxQuizHooks]::Empty)
        Assert-That (-not $stEmpty.IsEscalateVisible -and -not $stEmpty.IsOpenWorkbenchVisible -and -not $stEmpty.IsLaunchSelectiveSessionVisible) 'Empty hooks must hide optional stalled actions'
        $stEmpty.Dispose(); $stCtrl.Dispose()

        $esRaw = [IO.File]::ReadAllText($externalStalledViewPath)
        Assert-That ($esRaw.Contains('KitSplit') -and $esRaw.Contains('"Re-check"') -and $esRaw.Contains('"Resume"') -and $esRaw.Contains('Open Workbench') -and $esRaw.Contains('Launch Selective Session') -and $esRaw.Contains('Discuss in AI Quiz session')) 'ExternalAndStalledTabView missing required UI elements'
    }

    Run-Case '22. 5-tab badge totals, filter/sort composition, empty states & shortcuts (CANONR-1035)' {
        $wbCli = [TestCliRunner]::new()
        $wbSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $wbCli, $writer, $null, $null)
        $savedPrefs = [Collections.Generic.List[PQShell.Modern.State.InboxQuizPreferencesRecord]]::new()
        $wbCtrl = [PQShell.Modern.InboxQuiz.InboxWorkbenchController]::new(
            '',
            $scanner,
            $wbSvc,
            [PQShell.Modern.InboxQuiz.InboxQuizHooks]::Empty,
            $null,
            [Action[PQShell.Modern.State.InboxQuizPreferencesRecord]]{ param($p) $savedPrefs.Add($p) },
            [Func[DateTimeOffset]]{ return $fixedNow })

        Assert-That ($wbCtrl.ActiveTab -eq [PQShell.Modern.InboxQuiz.InboxTabKind]::SpecApprovals) 'Default ActiveTab must be SpecApprovals'
        Assert-That ($wbCtrl.SortMode -eq [PQShell.Modern.InboxQuiz.InboxSortMode]::Impact) 'Default SortMode must be Impact per Section 7.3'

        $a1 = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem]@{ Repo = 'zeta'; TicketId = 'ZETA-0001'; TicketRef = 'zeta:ZETA-0001'; Title = 'Low frees old'; SummaryLine = 'alpha keyword'; Priority = 40; AgeDays = 20.0; FreesCount = 1 }
        $a2 = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem]@{ Repo = 'alpha'; TicketId = 'ALPA-0002'; TicketRef = 'alpha:ALPA-0002'; Title = 'High frees new'; SummaryLine = 'beta feature'; Priority = 80; AgeDays = 2.0; FreesCount = 5 }
        $q1 = [PQShell.Modern.InboxQuiz.SharedQuizQuestionGroup]@{ ShareKey = 'k1'; QuestionText = 'Which mode?'; AffectedTickets = [string[]]@('alpha:ALPA-0010', 'beta:BETA-0011'); MaxPriority = 60; MaxAgeDays = 3.0; TotalFreesCount = 2 }
        $o1 = [PQShell.Modern.InboxQuiz.OwnerActionItem]@{ Repo = 'alpha'; TicketId = 'ALPA-0020'; TicketRef = 'alpha:ALPA-0020'; Title = 'Sign in'; PrimaryActionText = 'Sign in to console'; SittingKind = [PQShell.Modern.InboxQuiz.OwnerSittingKind]::Account; SittingKey = 'account'; Priority = 70; AgeDays = 4.0; FreesCount = 1 }
        $oGroup = [PQShell.Modern.InboxQuiz.OwnerSittingGroup]@{ SittingKind = [PQShell.Modern.InboxQuiz.OwnerSittingKind]::Account; SittingKey = 'account'; SittingTitle = 'Account'; Items = [PQShell.Modern.InboxQuiz.OwnerActionItem[]]@($o1); TotalFreesCount = 1; MaxPriority = 70; MaxAgeDays = 4.0 }
        $m1 = [PQShell.Modern.InboxQuiz.ManualDeviceTestItem]@{ Repo = 'alpha'; TicketId = 'ALPA-0030'; TicketRef = 'alpha:ALPA-0030'; Title = 'Phone rotation'; Platform = [PQShell.Modern.InboxQuiz.ManualTestPlatform]::Android; DeviceChecks = [string[]]@('Rotate phone'); Priority = 75; AgeDays = 1.5; FreesCount = 1 }
        $m2 = [PQShell.Modern.InboxQuiz.ManualDeviceTestItem]@{ Repo = 'beta'; TicketId = 'BETA-0031'; TicketRef = 'beta:BETA-0031'; Title = 'DPI check'; Platform = [PQShell.Modern.InboxQuiz.ManualTestPlatform]::Windows; DeviceChecks = [string[]]@('Check 150% DPI'); Priority = 55; AgeDays = 10.0; FreesCount = 0 }
        $e1 = [PQShell.Modern.InboxQuiz.ExternalWaitItem]@{ Repo = 'beta'; TicketId = 'BETA-0040'; TicketRef = 'beta:BETA-0040'; Title = 'Store review'; StatusNote = 'MS Store'; Priority = 50; AgeDays = 8.0; FreesCount = 0 }
        $st1 = [PQShell.Modern.InboxQuiz.StalledTicketItem]@{ Repo = 'alpha'; TicketId = 'ALPA-0050'; TicketRef = 'alpha:ALPA-0050'; Title = 'Idle task'; StallKind = [PQShell.Modern.InboxQuiz.StalledTicketKind]::IdleHold; Reason = 'idle hold'; Priority = 65; AgeDays = 12.0; FreesCount = 2 }

        $snap = [PQShell.Modern.InboxQuiz.InboxWorkbenchSnapshot]@{
            PortfolioRoot = 'memory'
            CapturedAtUtc = $fixedNow
            AvailableProjects = [string[]]@('alpha', 'beta', 'zeta')
            SpecApprovals = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem[]]@($a1, $a2)
            QuestionGroups = [PQShell.Modern.InboxQuiz.SharedQuizQuestionGroup[]]@($q1)
            OwnerSittings = [PQShell.Modern.InboxQuiz.OwnerSittingGroup[]]@($oGroup)
            ManualTests = [PQShell.Modern.InboxQuiz.ManualDeviceTestItem[]]@($m1, $m2)
            ExternalWaits = [PQShell.Modern.InboxQuiz.ExternalWaitItem[]]@($e1)
            StalledTickets = [PQShell.Modern.InboxQuiz.StalledTicketItem[]]@($st1)
            Counts = [PQShell.Modern.InboxQuiz.InboxTabCounts]@{
                SpecApprovals = 2; Questions = 1; QuestionTickets = 2; OwnerActions = 1; ManualTests = 2; ExternalWaits = 1; StalledTickets = 1
            }
        }
        $wbCtrl.ApplySnapshot($snap)

        $badges = $wbCtrl.GetTabBadges()
        Assert-That ($badges.Count -eq 5) 'Expected exactly 5 tabs'
        Assert-That ($badges[0].BadgeText -ceq 'Spec Approvals (2)' -and $badges[0].Shortcut -ceq 'Ctrl+1' -and $badges[0].IsActive) 'Tab 1 badge mismatch'
        Assert-That ($badges[1].BadgeText -ceq 'Questions (1)' -and $badges[1].Shortcut -ceq 'Ctrl+2') 'Tab 2 badge mismatch'
        Assert-That ($badges[2].BadgeText -ceq 'Owner Actions (1)' -and $badges[2].Shortcut -ceq 'Ctrl+3') 'Tab 3 badge mismatch'
        Assert-That ($badges[3].BadgeText -ceq 'Manual Tests (2)' -and $badges[3].Shortcut -ceq 'Ctrl+4') 'Tab 4 badge mismatch'
        Assert-That ($badges[4].BadgeText -ceq 'External & Stalled (2)' -and $badges[4].Shortcut -ceq 'Ctrl+5') 'Tab 5 badge mismatch'
        Assert-That ($wbCtrl.CurrentCounts.TotalWaiting -eq 8) 'TotalWaiting badge sum mismatch'

        # Sort checks: Impact default (a2 frees=5 before a1 frees=1), Oldest (a1 age=20 before a2 age=2), Project (alpha before zeta).
        Assert-That ($wbCtrl.ApprovalsController.Items[0].TicketRef -ceq 'alpha:ALPA-0002') 'Impact sort must place highest FreesCount first'
        $wbCtrl.SetSortMode([PQShell.Modern.InboxQuiz.InboxSortMode]::Oldest)
        Assert-That ($wbCtrl.ApprovalsController.Items[0].TicketRef -ceq 'zeta:ZETA-0001') 'Oldest sort must place highest AgeDays first'
        $wbCtrl.SetSortMode([PQShell.Modern.InboxQuiz.InboxSortMode]::Project)
        Assert-That ($wbCtrl.ApprovalsController.Items[0].TicketRef -ceq 'alpha:ALPA-0002') 'Project sort must sort repo ascending'
        $wbCtrl.SetSortMode([PQShell.Modern.InboxQuiz.InboxSortMode]::Impact)

        # Shared filter composition (Project + Priority + Age + Search) and calm empty states.
        $wbCtrl.SetProjectFilter('alpha')
        Assert-That ($wbCtrl.CurrentCounts.SpecApprovals -eq 1 -and $wbCtrl.CurrentCounts.ManualTests -eq 1 -and $wbCtrl.CurrentCounts.ExternalWaits -eq 0 -and $wbCtrl.CurrentCounts.StalledTickets -eq 1) 'Project filter mismatch'
        $wbCtrl.SetPriorityFilter(85)
        Assert-That ($wbCtrl.CurrentCounts.SpecApprovals -eq 0 -and $wbCtrl.GetTabBadges()[0].EmptyTitle -ceq 'No items match the current filters.') 'Filtered calm empty state mismatch'
        Assert-That ($wbCtrl.HandleShortcut('Escape', $false) -eq [PQShell.Modern.InboxQuiz.InboxWorkbenchShortcutAction]::ClearFiltersOrToast) 'Esc must clear active filters'
        Assert-That (-not $wbCtrl.HasActiveFilters -and $wbCtrl.CurrentCounts.TotalWaiting -eq 8) 'Cleared filters must restore all items'

        $wbCtrl.SetAgeFilter([PQShell.Modern.InboxQuiz.InboxAgeBucket]::OverSevenDays)
        Assert-That ($wbCtrl.CurrentCounts.SpecApprovals -eq 1 -and $wbCtrl.CurrentCounts.ManualTests -eq 1 -and $wbCtrl.CurrentCounts.StalledTickets -eq 1) 'Age filter mismatch'
        $wbCtrl.ClearFilters() | Out-Null
        $wbCtrl.SetSearchText('rotation')
        Assert-That ($wbCtrl.CurrentCounts.ManualTests -eq 1 -and $wbCtrl.CurrentCounts.SpecApprovals -eq 0) 'Search filter mismatch'
        $wbCtrl.ClearFilters() | Out-Null

        # Keyboard shortcuts: Ctrl+1..5, Ctrl+F, F5.
        Assert-That ($wbCtrl.HandleShortcut('D4', $true) -eq [PQShell.Modern.InboxQuiz.InboxWorkbenchShortcutAction]::SelectTab -and $wbCtrl.ActiveTab -eq [PQShell.Modern.InboxQuiz.InboxTabKind]::ManualTests) 'Ctrl+4 shortcut mismatch'
        Assert-That ($wbCtrl.HandleShortcut('5', $true) -eq [PQShell.Modern.InboxQuiz.InboxWorkbenchShortcutAction]::SelectTab -and $wbCtrl.ActiveTab -eq [PQShell.Modern.InboxQuiz.InboxTabKind]::ExternalAndStalled) 'Ctrl+5 shortcut mismatch'
        Assert-That ($wbCtrl.HandleShortcut('F', $true) -eq [PQShell.Modern.InboxQuiz.InboxWorkbenchShortcutAction]::FocusSearch) 'Ctrl+F shortcut mismatch'
        Assert-That ($wbCtrl.HandleShortcut('F5', $false) -eq [PQShell.Modern.InboxQuiz.InboxWorkbenchShortcutAction]::Refresh) 'F5 shortcut mismatch'
        Assert-That ($savedPrefs.Count -gt 0 -and $savedPrefs[$savedPrefs.Count - 1].LastTab -ceq 'ExternalAndStalled') 'Tab/sort changes must notify preferences callback'

        $unfilteredEmpty = [PQShell.Modern.InboxQuiz.InboxWorkbenchController]::GetCalmEmptyState([PQShell.Modern.InboxQuiz.InboxTabKind]::OwnerActions, $false)
        Assert-That ($unfilteredEmpty.Item1 -ceq 'No owner actions waiting.') 'Unfiltered calm empty state mismatch'
        $wbCtrl.Dispose()
    }

    Run-Case '23. Immediate toast feedback banner state & live tab badge decrement (CANONR-1035)' {
        $r23 = Join-Path $scratch 'case23-repo'
        $s23 = New-ThrowawayRepo $r23 'ALPA-2301' 'approve-toast' 'BlockQuestions' 'APPROVE: Ship toast banner' @"
# ALPA-2301_approve-toast

**Status:** BlockQuestions
**Status note:** APPROVE: Ship toast banner
<!-- BlockQuestions entered: $today -->

### 3.3 Owner inputs (Approval gate)

- **APPROVE:** Ship toast banner

### Questions (v1, $today)

- APPROVE: Ship toast banner
"@ $today
        $cli23 = [TestCliRunner]::new()
        $svc23 = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $cli23, $writer, $null, $null)
        $wb23 = [PQShell.Modern.InboxQuiz.InboxWorkbenchController]::new('', $scanner, $svc23, [PQShell.Modern.InboxQuiz.InboxQuizHooks]::Empty, $null, $null, [Func[DateTimeOffset]]{ return $fixedNow })

        $toastEvents = [Collections.Generic.List[PQShell.Modern.InboxQuiz.InboxToastState]]::new()
        $wb23.add_ToastChanged([EventHandler[PQShell.Modern.InboxQuiz.InboxToastState]]{ param($s, $t) $toastEvents.Add($t) })

        Assert-That (-not $wb23.CurrentToast.IsVisible -and $wb23.CurrentToast.DisplayText -ceq '') 'Initial toast must be hidden'
        Assert-That ([PQShell.Modern.InboxQuiz.InboxWorkbenchController]::FormatToastPrefix([PQShell.Modern.InboxQuiz.InboxToastKind]::Success) -ceq '[OK]') 'Success prefix mismatch'
        Assert-That ([PQShell.Modern.InboxQuiz.InboxWorkbenchController]::FormatToastPrefix([PQShell.Modern.InboxQuiz.InboxToastKind]::Info) -ceq '[INFO]') 'Info prefix mismatch'
        Assert-That ([PQShell.Modern.InboxQuiz.InboxWorkbenchController]::FormatToastPrefix([PQShell.Modern.InboxQuiz.InboxToastKind]::Warning) -ceq '[WARN]') 'Warning prefix mismatch'
        Assert-That ([PQShell.Modern.InboxQuiz.InboxWorkbenchController]::FormatToastPrefix([PQShell.Modern.InboxQuiz.InboxToastKind]::Error) -ceq '[ERR]') 'Error prefix mismatch'

        $a23 = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem]@{ Repo = 'alpha'; TicketId = 'ALPA-2301'; TicketRef = 'alpha:ALPA-2301'; Title = 'Ship toast banner'; SpecPath = $s23; SummaryLine = 'Ship toast banner'; StatusNote = 'APPROVE: Ship toast banner' }
        $wb23.ApplySnapshot([PQShell.Modern.InboxQuiz.InboxWorkbenchSnapshot]@{
            SpecApprovals = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem[]]@($a23)
            Counts = [PQShell.Modern.InboxQuiz.InboxTabCounts]@{ SpecApprovals = 1 }
        })
        Assert-That ($wb23.CurrentCounts.SpecApprovals -eq 1) 'Expected 1 approval before decision'

        $wb23.ApprovalsController.OwnerNoteText = 'Approved now'
        $dec23 = $wb23.ApprovalsController.ApproveSelectedAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($dec23.Success -and $wb23.CurrentCounts.SpecApprovals -eq 0 -and $wb23.GetCurrentSnapshot().SpecApprovals.Count -eq 0) 'Approval decision must decrement live badge and snapshot immediately'
        Assert-That ($wb23.CurrentToast.IsVisible -and $wb23.CurrentToast.PrefixBadge -ceq '[OK]' -and $wb23.CurrentToast.TicketRef -ceq 'alpha:ALPA-2301' -and $wb23.CurrentToast.DisplayText.StartsWith('[OK] alpha:ALPA-2301 - ')) 'Immediate write-back toast state mismatch'

        Assert-That ($wb23.HandleShortcut('Esc', $false) -eq [PQShell.Modern.InboxQuiz.InboxWorkbenchShortcutAction]::ClearFiltersOrToast -and -not $wb23.CurrentToast.IsVisible) 'Esc with no active filters must dismiss visible toast'
        Assert-That ($toastEvents.Count -ge 2) 'ToastChanged event must fire on show and dismiss'
        $wb23.Dispose()
    }

    Run-Case '24. ModernUiState InboxQuizPreferencesRecord defaults, normalization & round-trip (CANONR-1035)' {
        $stRoot = Join-Path $scratch 'case24-state'
        $null = [IO.Directory]::CreateDirectory($stRoot)
        $legacyJson = '{"SchemaVersion":1,"Theme":"Dark","Density":"Compact","AutoRefresh":true}'
        Write-Text (Join-Path $stRoot 'modern-ui-state.json') $legacyJson

        $loaded = [PQShell.Modern.State.ModernUiStateStore]::Load($stRoot)
        Assert-That ($null -ne $loaded.InboxQuiz) 'Legacy modern-ui-state.json must initialize InboxQuiz preferences'
        Assert-That ($loaded.InboxQuiz.DefaultSort -ceq 'Impact' -and $loaded.InboxQuiz.LastTab -ceq 'SpecApprovals' -and $loaded.InboxQuiz.ViewMode -ceq 'workbench' -and $loaded.InboxQuiz.PlatformFilter -ceq 'All') 'InboxQuiz normalization defaults mismatch'

        $store = [PQShell.Modern.State.ModernUiStateStore]
        Assert-That ($store::NormalizeInboxQuizSort('OLDEST') -ceq 'Oldest' -and $store::NormalizeInboxQuizSort('project') -ceq 'Project' -and $store::NormalizeInboxQuizSort('bogus') -ceq 'Impact') 'NormalizeInboxQuizSort mismatch'
        Assert-That ($store::NormalizeInboxQuizTab('questions') -ceq 'Questions' -and $store::NormalizeInboxQuizTab('owneractions') -ceq 'OwnerActions' -and $store::NormalizeInboxQuizTab('manualtests') -ceq 'ManualTests' -and $store::NormalizeInboxQuizTab('ExternalStalled') -ceq 'ExternalAndStalled' -and $store::NormalizeInboxQuizTab('bad') -ceq 'SpecApprovals') 'NormalizeInboxQuizTab mismatch'
        Assert-That ($store::NormalizeInboxQuizViewMode('portfolio-queue') -ceq 'queue' -and $store::NormalizeInboxQuizViewMode('QUEUE') -ceq 'queue' -and $store::NormalizeInboxQuizViewMode('invalid') -ceq 'workbench') 'NormalizeInboxQuizViewMode mismatch'
        Assert-That ($store::NormalizeInboxQuizPlatformFilter('android') -ceq 'Android' -and $store::NormalizeInboxQuizPlatformFilter('windows') -ceq 'Windows' -and $store::NormalizeInboxQuizPlatformFilter('web') -ceq 'Web' -and $store::NormalizeInboxQuizPlatformFilter('other') -ceq 'Other' -and $store::NormalizeInboxQuizPlatformFilter('invalid') -ceq 'All') 'NormalizeInboxQuizPlatformFilter mismatch'

        $loaded.InboxQuiz.DefaultSort = 'Oldest'
        $loaded.InboxQuiz.LastTab = 'ManualTests'
        $loaded.InboxQuiz.ViewMode = 'queue'
        $loaded.InboxQuiz.PlatformFilter = 'Android'
        [PQShell.Modern.State.ModernUiStateStore]::Save($loaded, $stRoot)

        $reloaded = [PQShell.Modern.State.ModernUiStateStore]::Load($stRoot)
        Assert-That ($reloaded.Theme -ceq 'Dark' -and $reloaded.InboxQuiz.DefaultSort -ceq 'Oldest' -and $reloaded.InboxQuiz.LastTab -ceq 'ManualTests' -and $reloaded.InboxQuiz.ViewMode -ceq 'queue' -and $reloaded.InboxQuiz.PlatformFilter -ceq 'Android') 'InboxQuiz round-trip persistence mismatch'
    }

    Run-Case '25. InboxQuizPanelModule view-mode switching, GetCurrentSnapshot & static wiring (CANONR-1035)' {
        $mCli = [TestCliRunner]::new()
        $mSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $mCli, $writer, $null, $null)
        $mPrefs = [Collections.Generic.List[PQShell.Modern.State.InboxQuizPreferencesRecord]]::new()
        $wb = [PQShell.Modern.InboxQuiz.InboxWorkbenchController]::new('', $scanner, $mSvc, [PQShell.Modern.InboxQuiz.InboxQuizHooks]::Empty, $null, $null, [Func[DateTimeOffset]]{ return $fixedNow })
        $mod = [PQShell.Modern.InboxQuiz.InboxQuizModuleController]::new($wb, 'workbench', [Action[PQShell.Modern.State.InboxQuizPreferencesRecord]]{ param($p) $mPrefs.Add($p) })

        Assert-That ($mod.IsWorkbenchView -and -not $mod.IsPortfolioQueueView -and $mod.ActiveViewMode -ceq 'workbench') 'Module default view mode must be workbench'
        $mod.SetActiveViewMode('portfolio-queue', $true)
        Assert-That ($mod.IsPortfolioQueueView -and -not $mod.IsWorkbenchView -and $mod.ActiveViewMode -ceq 'queue' -and $mPrefs.Count -eq 1 -and $mPrefs[0].ViewMode -ceq 'queue') 'Switching to Portfolio Queue failed'
        $mod.SetActiveViewMode('workbench', $false)
        Assert-That ($mod.IsWorkbenchView -and $mPrefs.Count -eq 1) 'Switching back to workbench without notify failed'

        $wb.ApplySnapshot([PQShell.Modern.InboxQuiz.InboxWorkbenchSnapshot]@{
            SpecApprovals = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem[]]@([PQShell.Modern.InboxQuiz.SpecApprovalCardItem]@{ Repo = 'a'; TicketId = 'ALPA-2501'; TicketRef = 'a:ALPA-2501'; Title = 'Snap item' })
            Counts = [PQShell.Modern.InboxQuiz.InboxTabCounts]@{ SpecApprovals = 1 }
        })
        $readOnlySnap = $mod.GetCurrentSnapshot()
        Assert-That ($readOnlySnap.Counts.SpecApprovals -eq 1 -and $readOnlySnap.SpecApprovals.Count -eq 1 -and $readOnlySnap.SpecApprovals[0].TicketRef -ceq 'a:ALPA-2501') 'GetCurrentSnapshot() mismatch'

        $mod.Dispose()
        $wb.Dispose()

        $wbViewRaw = [IO.File]::ReadAllText($workbenchViewPath)
        Assert-That ($wbViewRaw.Contains('SpecApprovalsTabView') -and $wbViewRaw.Contains('InteractiveQuestionsTabView') -and $wbViewRaw.Contains('OwnerActionsTabView') -and $wbViewRaw.Contains('ManualTestsTabView') -and $wbViewRaw.Contains('ExternalAndStalledTabView') -and $wbViewRaw.Contains('InboxToastBannerElement') -and $wbViewRaw.Contains('BuildSortChips') -and $wbViewRaw.Contains('Ctrl+F')) 'InboxWorkbenchView missing required composite elements'

        $pmRaw = [IO.File]::ReadAllText($panelModulePath)
        Assert-That ($pmRaw.Contains('class InboxQuizPanelModule : IPqPanelModule') -and $pmRaw.Contains('CreateTearOffWindowSpec') -and $pmRaw.Contains('BuildQueueTable') -and $pmRaw.Contains('GetCurrentSnapshot()') -and $pmRaw.Contains('Portfolio Queue') -and $pmRaw.Contains('Inbox & Quiz Workbench')) 'InboxQuizPanelModule missing required IPqPanelModule/tear-off/queue elements'

        $hostRaw = [IO.File]::ReadAllText($kitHostPath)
        Assert-That ($hostRaw.Contains('InboxQuizPreferences') -and $hostRaw.Contains('InboxQuizPreferencesChanged') -and $hostRaw.Contains('UpdateInboxQuizPreferences')) 'PqKitHost missing InboxQuiz preference wrappers'

        $qRaw = [IO.File]::ReadAllText($queueModulePath)
        Assert-That ($qRaw.Contains('internal (PqDataTableHost<QueueDisplayRow> Host, ListSpec<QueueDisplayRow> Spec) BuildQueueTable(string contextKey)')) 'QueuePanelModule missing BuildQueueTable helper'
    }

    Run-Case '26. InboxQuizShellAdapters AI quiz escalation, fallbacks, InboxSummarySnapshot & shell wiring (CANONR-1036)' {
        $case26Dir = Join-Path $scratch 'case26'
        $repo26 = Join-Path $case26Dir 'alpha'
        $spec26Dir = Join-Path $repo26 'PLAN'
        $spec26 = Join-Path $spec26Dir 'ALPA-2601_quiz.md'
        $bin26 = Join-Path $repo26 'bin\app.exe'
        $null = [IO.Directory]::CreateDirectory($spec26Dir)
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $bin26))
        [IO.File]::WriteAllText($spec26, '# test', $utf8)
        [IO.File]::WriteAllBytes($bin26, [byte[]]@(0x4D, 0x5A))

        $deckPlans = [Collections.Generic.List[PQShell.Modern.InboxQuiz.InboxAiQuizLaunchPlan]]::new()
        $extPlans = [Collections.Generic.List[PQShell.Modern.InboxQuiz.InboxAiQuizLaunchPlan]]::new()
        $deckOk = [PQShell.Modern.InboxQuiz.InboxAiQuizEscalator]::new(
            [Func[PQShell.Modern.InboxQuiz.InboxAiQuizLaunchPlan, PQShell.Modern.InboxQuiz.InboxAiQuizEscalationResult]]{
                param($p)
                $deckPlans.Add($p)
                return [PQShell.Modern.InboxQuiz.InboxAiQuizEscalationResult]::Succeeded('deck ok', 'sess-26', $false)
            },
            [Func[PQShell.Modern.InboxQuiz.InboxAiQuizLaunchPlan, PQShell.Modern.InboxQuiz.InboxAiQuizEscalationResult]]{
                param($p)
                $extPlans.Add($p)
                return [PQShell.Modern.InboxQuiz.InboxAiQuizEscalationResult]::Succeeded('ext ok', 'ext-26', $true)
            },
            $null,
            $case26Dir)

        # Empty target refused without launching deck or external fallback.
        $emptyReq = [PQShell.Modern.InboxQuiz.InboxAiQuizEscalationRequest]::new()
        $emptyRes = $deckOk.EscalateAsync($emptyReq, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ((-not $emptyRes.Launched) -and $deckPlans.Count -eq 0 -and $extPlans.Count -eq 0) 'Empty AI quiz request must be refused'

        # Primary Session Deck route infers repo root from spec path and sets /sq + SZA_QUIZ_* env vars.
        $qReq = [PQShell.Modern.InboxQuiz.InboxAiQuizEscalationRequest]@{
            Repo = 'alpha'
            TicketId = 'ALPA-2601'
            SpecPath = $spec26
            ContextSummary = 'Check open choices'
            SourceTab = [PQShell.Modern.InboxQuiz.InboxTabKind]::SpecApprovals
        }
        $rDeck = $deckOk.EscalateAsync($qReq, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($rDeck.Launched -and (-not $rDeck.UsedFallback) -and $rDeck.SessionId -ceq 'sess-26' -and $extPlans.Count -eq 0) 'Primary deck escalation mismatch'
        $plan0 = $deckPlans[0]
        Assert-That ($plan0.SlashCommand -ceq '/sq alpha:ALPA-2601' -and $plan0.WorkingDirectory -ceq $repo26 -and $plan0.EnvironmentVariables['SZA_QUIZ_COMMAND'] -ceq '/sq alpha:ALPA-2601' -and $plan0.EnvironmentVariables['SZA_QUIZ_TARGET'] -ceq 'alpha:ALPA-2601' -and $plan0.EnvironmentVariables['SZA_QUIZ_SPEC'] -ceq $spec26 -and $plan0.EnvironmentVariables['SZA_QUIZ_SOURCE_TAB'] -ceq 'SpecApprovals') 'AI Quiz launch plan metadata mismatch'

        # Fallback to external terminal when deck returns Launched=false or throws.
        $deckFail = [PQShell.Modern.InboxQuiz.InboxAiQuizEscalator]::new(
            [Func[PQShell.Modern.InboxQuiz.InboxAiQuizLaunchPlan, PQShell.Modern.InboxQuiz.InboxAiQuizEscalationResult]]{
                param($p)
                return [PQShell.Modern.InboxQuiz.InboxAiQuizEscalationResult]::Failed('no deck')
            },
            [Func[PQShell.Modern.InboxQuiz.InboxAiQuizLaunchPlan, PQShell.Modern.InboxQuiz.InboxAiQuizEscalationResult]]{
                param($p)
                $extPlans.Add($p)
                return [PQShell.Modern.InboxQuiz.InboxAiQuizEscalationResult]::Succeeded('ext ok', 'ext-1', $false)
            },
            [Func[string, string]]{ param($k) if ($k -ceq 'alpha') { return $repo26 } return $null },
            $null)
        $rFb = $deckFail.EscalateAsync($qReq, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($rFb.Launched -and $rFb.UsedFallback -and $extPlans.Count -eq 1) 'Deck-failure fallback to external terminal failed'

        $deckThrow = [PQShell.Modern.InboxQuiz.InboxAiQuizEscalator]::new(
            [Func[PQShell.Modern.InboxQuiz.InboxAiQuizLaunchPlan, PQShell.Modern.InboxQuiz.InboxAiQuizEscalationResult]]{
                param($p)
                throw 'ConPTY failed'
            },
            [Func[PQShell.Modern.InboxQuiz.InboxAiQuizLaunchPlan, PQShell.Modern.InboxQuiz.InboxAiQuizEscalationResult]]{
                param($p)
                $extPlans.Add($p)
                return [PQShell.Modern.InboxQuiz.InboxAiQuizEscalationResult]::Succeeded('ext ok', 'ext-2', $true)
            },
            $null,
            $null)
        $rThrow = $deckThrow.EscalateAsync($qReq, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($rThrow.Launched -and $rThrow.UsedFallback -and $extPlans.Count -eq 2) 'Deck-throw fallback to external terminal failed'

        # Workbench opener adapter: primary vs spec-file fallback.
        $openedFiles = [Collections.Generic.List[string]]::new()
        $wbPrimary = [PQShell.Modern.InboxQuiz.InboxTicketWorkbenchOpenerAdapter]::new(
            [Func[string, string, string, bool]]{ param($r, $i, $s) return ($i -ceq 'ALPA-2601') },
            [Func[string, string, string]]{ param($r, $i) return $spec26 },
            [Func[string, bool]]{ param($p) $openedFiles.Add($p); return $true })
        Assert-That ($wbPrimary.OpenTicket('alpha', 'ALPA-2601', $null) -and $openedFiles.Count -eq 0) 'Primary workbench opener must short-circuit fallback'
        Assert-That ($wbPrimary.OpenTicket('alpha', 'ALPA-2602', $null) -and $openedFiles.Count -eq 1 -and $openedFiles[0] -ceq $spec26) 'Fallback spec opener must resolve and open spec path'

        # Build launcher: file open, folder open, parent-folder open, repo fallback, and missing failure.
        $openedDirs = [Collections.Generic.List[string]]::new()
        $openedFiles.Clear()
        $bld = [PQShell.Modern.InboxQuiz.InboxBuildLauncher]::new(
            [Func[string, string]]{ param($r) if ($r -ceq 'alpha') { return $repo26 } return $null },
            [Func[string, bool]]{ param($p) $openedFiles.Add($p); return $true },
            [Func[string, bool]]{ param($p) $openedDirs.Add($p); return $true })

        $bFile = $bld.OpenBuildOrFolderAsync([PQShell.Modern.InboxQuiz.InboxBuildLaunchRequest]@{ Repo = 'alpha'; BuildHintPath = 'bin/app.exe' }, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($bFile.Opened -and $openedFiles.Count -eq 1 -and $openedFiles[0] -ceq $bin26) 'Build launcher must open existing relative build file'
        $bDir = $bld.OpenBuildOrFolderAsync([PQShell.Modern.InboxQuiz.InboxBuildLaunchRequest]@{ Repo = 'alpha'; BuildHintPath = 'bin' }, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($bDir.Opened -and $openedDirs[$openedDirs.Count - 1] -ceq (Split-Path -Parent $bin26)) 'Build launcher must open existing directory hint'
        $bParent = $bld.OpenBuildOrFolderAsync([PQShell.Modern.InboxQuiz.InboxBuildLaunchRequest]@{ Repo = 'alpha'; BuildHintPath = 'bin/missing.exe' }, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($bParent.Opened -and $openedDirs[$openedDirs.Count - 1] -ceq (Split-Path -Parent $bin26)) 'Build launcher must fall back to existing parent directory'
        $bRepo = $bld.OpenBuildOrFolderAsync([PQShell.Modern.InboxQuiz.InboxBuildLaunchRequest]@{ Repo = 'alpha'; BuildHintPath = '' }, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That ($bRepo.Opened -and $openedDirs[$openedDirs.Count - 1] -ceq $repo26) 'Build launcher must fall back to repo root folder'
        $bMiss = $bld.OpenBuildOrFolderAsync([PQShell.Modern.InboxQuiz.InboxBuildLaunchRequest]@{ Repo = 'missing'; BuildHintPath = 'Z:\no-such-folder-26\app.exe' }, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That (-not $bMiss.Opened) 'Build launcher must fail cleanly when no file/folder exists'

        # InboxSummarySnapshot projection and Empty handling.
        $emptySum = [PQShell.Modern.InboxQuiz.InboxSummarySnapshot]::FromSnapshot($null, '', [PQShell.Modern.InboxQuiz.InboxTabKind]::SpecApprovals)
        Assert-That ($emptySum.TotalWaitingCount -eq 0 -and $emptySum.ActiveViewMode -ceq 'workbench') 'Empty InboxSummarySnapshot mismatch'
        $sum = [PQShell.Modern.InboxQuiz.InboxSummarySnapshot]::FromSnapshot([PQShell.Modern.InboxQuiz.InboxWorkbenchSnapshot]@{
            CapturedAtUtc = $fixedNow
            AvailableProjects = [string[]]@('alpha', 'beta')
            Counts = [PQShell.Modern.InboxQuiz.InboxTabCounts]@{ SpecApprovals = 2; Questions = 3; QuestionTickets = 5; OwnerActions = 1; DeferredOwnerActions = 4; ManualTests = 6; ExternalWaits = 2; StalledTickets = 1 }
        }, 'queue', [PQShell.Modern.InboxQuiz.InboxTabKind]::ManualTests)
        Assert-That ($sum.SpecApprovalsCount -eq 2 -and $sum.QuestionsCount -eq 3 -and $sum.QuestionTicketsCount -eq 5 -and $sum.OwnerActionsCount -eq 1 -and $sum.DeferredOwnerActionsCount -eq 4 -and $sum.ManualTestsCount -eq 6 -and $sum.ExternalAndStalledCount -eq 3 -and $sum.TotalWaitingCount -eq 15 -and $sum.ActiveViewMode -ceq 'queue' -and $sum.ActiveTab -eq [PQShell.Modern.InboxQuiz.InboxTabKind]::ManualTests -and $sum.AvailableProjects.Count -eq 2) 'InboxSummarySnapshot projection mismatch'

        # Static shell, glyphs, and F1 help verification.
        $regRaw = [IO.File]::ReadAllText($registryPath)
        foreach ($tok in @('using PQShell.Modern.InboxQuiz;', 'InboxQuizPanelModule? InboxQuizModule', 'PqSurfaceIds.InboxQuiz => CreateInboxQuizModule', 'new QueuePanelModule(', 'new InboxQuizPanelModule(')) {
            Assert-That ($regRaw.Contains($tok)) "PqModuleRegistry.cs missing '$tok'"
        }
        $shellRaw = [IO.File]::ReadAllText($shellWindowPath)
        foreach ($tok in @('using PQShell.Modern.InboxQuiz;', 'public InboxQuizPanelModule? InboxQuizModule', 'GetCurrentInboxSnapshot()', 'GetInboxSummary()', 'BuildInboxQuizHooks()', 'InboxAiQuizEscalator', 'ExternalTerminalLauncher', 'InboxTicketWorkbenchOpenerAdapter', 'SelectiveSessionLauncher', 'InboxBuildLauncher', 'OnInboxQuizSnapshotUpdated', 'Registry.InboxQuizModule?.Dispose();')) {
            Assert-That ($shellRaw.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }
        $glyphRaw = [IO.File]::ReadAllText($glyphsPath)
        foreach ($g in @('action.approve', 'action.reject', 'action.quiz', 'action.test-pass', 'action.test-fail')) {
            Assert-That ($glyphRaw -match "\[`"$([regex]::Escape($g))`"\]") "PqKitGlyphs.cs missing '$g'"
        }
        $helpCatRaw = [IO.File]::ReadAllText($helpCatalogPath)
        Assert-That ($helpCatRaw.Contains('AddModule("inbox-quiz", "Inbox & Quiz")')) 'PqContextHelpCatalog.cs missing Inbox & Quiz title'
        $helpTopRaw = [IO.File]::ReadAllText($helpTopicsPath)
        Assert-That ($helpTopRaw.Contains('BuildInboxQuiz()') -and $helpTopRaw.Contains('"module.inbox-quiz"') -and $helpTopRaw.Contains('Discuss in AI Quiz session') -and $helpTopRaw.Contains('Portfolio Queue')) 'PqContextHelpTopics.cs missing updated module.inbox-quiz topic'
    }
}
finally {
    $env:SZA_PQ_NO_PROJECTION = $savedNoProj
    $env:SZA_SKIP_RELEASE_QUEUE = $savedSkipQueue
    $env:SZA_EXT_BLOCKS_STUB = $savedExtStub
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host ("pqshell-inbox-quiz: {0} case(s), {1} passed, {2} failed, {3} s" -f $run, $passed, $failed, [math]::Round($clock.Elapsed.TotalSeconds, 2))
if ($failed -gt 0) { exit 1 }
exit 0
