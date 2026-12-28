#requires -Version 7.0
<#
.SYNOPSIS
    Fast checks of the PQShell Remote Bridge triage, reader, attachment, report, and decision API
    (CANONR-1059, child 1/6 of CANONR-0945).
.DESCRIPTION
    Compiles RemoteBridge/*.cs and pure-.NET InboxQuiz/Health/Workbench/Data/Observatory/Terminal seam files
    in memory via Add-Type (zero WPF, zero dotnet build, zero TLS sockets) against throwaway repos and an
    injectable fake IInboxCliRunner so the entire suite completes fast.
    Cases:
      1  manifest & guard: docs/cli-commands.pqshell.json agrees verb by verb with RemoteCommandCatalog,
         zero batch ApproveAll verbs/methods, batch approval targets rejected, and static purity guard on
         RemoteTriageAndReaderService.cs with negative self-checks
      2  triage list: signed remote dispatch across 2 scratch repos returns individual approvals (6-line summary,
         open choices, updatedAtUtc, freesCount), grouped routine questions by shareKey, owner actions with
         unblock counts, and waiting device tests with platform + Device check steps, sorted by freesCount desc,
         with --project/--platform filters and zero file mutations
      3  ticket reader & attachment: reader returns full Markdown, attachment metadata (image/audio) and
         runs.jsonl pass-history timeline; attachment returns bounded/chunked base64 bytes, SHA-256 and MIME type
         and refuses path traversal (../, ..\, subdir, rooted, ADS :)
      4  report show: structured dark/light-friendly payloads for daily-watch, nightly, and releases with zero HTML
         or hex colors, plus invalid report name refusal
      5  approval decide: approve, request-changes (stays BlockQuestions, zero duplicate ticket), reject/decline
         (Archived with not needed:), mandatory feedback/reason refusals, expected-updated-at staleness refusal
         with zero disk/CLI mutation, and update.ps1 routing with zero direct ledger edits
      6  quiz answer & owner-action decide: shared shareKey settles all linked tickets across 2 repos via
         InboxQuizDecisionService; owner-action done requires observed result and routes to update.ps1, defer
         routes to owner-acts.ps1 -Defer
      7  device-test decide, audit & local CLI: pass/fail with optional note, invalid base64/format/traversal
         screenshot refusals, valid PNG/JPEG base64 saved non-overwriting into <ticketFolder>/attachments/
         (visible immediately via TicketAttachmentService.Discover), duplicate filename gets -2 suffix, audit log
         redacts feedback/reason/observed/note/screenshot-base64, and LocalAppCommandHandler accepts all new flags
         without colliding with global --result
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modernRoot = Join-Path $root 'tools\harness\portfolio\gui\modern'
$srcDir = Join-Path $modernRoot 'RemoteBridge'
$manifestPath = Join-Path $root 'docs\cli-commands.pqshell.json'

$script:failed = 0
$script:cases = 0
$clock = [Diagnostics.Stopwatch]::StartNew()
function Assert-Case([string]$Name, [bool]$Ok, [string]$Detail = '') {
    $script:cases++
    if ($Ok) { "PASS $Name" } else { "FAIL $Name$(if ($Detail) { " :: $Detail" })"; $script:failed++ }
}

Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
$refs = @(
    'System.Text.Json', 'System.Text.RegularExpressions', 'System.Collections', 'System.Collections.Concurrent',
    'System.Linq', 'System.Runtime', 'System.Memory', 'System.Text.Encoding.Extensions', 'System.Threading',
    'System.Threading.Thread', 'System.Threading.Tasks', 'System.Threading.Channels', 'System.Runtime.Extensions', 'System.IO.FileSystem', 'System.IO.Compression',
    'System.Console', 'System.ObjectModel', 'System.Security.Cryptography', 'Microsoft.Win32.Primitives',
    'System.Security.Cryptography.X509Certificates', 'System.Security.Claims', 'System.Security.Principal.Windows',
    'System.Diagnostics.Process', 'System.ComponentModel.Primitives', 'System.Runtime.InteropServices',
    'System.Net.Primitives', 'System.Net.Sockets', 'System.Net.Security', 'netstandard',
    [System.Security.Cryptography.ProtectedData].Assembly.Location
)

$rbSources = @([IO.Directory]::GetFiles($srcDir, '*.cs') | Where-Object {
    [IO.Path]::GetFileName($_) -notin @('ExternalControlViewModel.cs', 'RemoteBridgeRuntime.cs')
})
$seamSources = @(
    (Join-Path $modernRoot 'Data\PortfolioModels.cs'),
    (Join-Path $modernRoot 'Data\PqCheckout.cs'),
    (Join-Path $modernRoot 'Data\IPortfolioDataService.cs'),
    (Join-Path $modernRoot 'Observatory\ObservatoryModels.cs'),
    (Join-Path $modernRoot 'Observatory\TranscriptFileLocator.cs'),
    (Join-Path $modernRoot 'Observatory\StructuredTranscriptParser.cs'),
    (Join-Path $modernRoot 'Observatory\WorkerStallDetector.cs'),
    (Join-Path $modernRoot 'Observatory\WorkerObservatoryCoordinator.cs'),
    (Join-Path $modernRoot 'Terminal\ConPtyNative.cs'),
    (Join-Path $modernRoot 'Terminal\ConPtyProcess.cs'),
    (Join-Path $modernRoot 'Terminal\TerminalSession.cs'),
    (Join-Path $modernRoot 'Terminal\TerminalSessionManager.cs'),
    (Join-Path $modernRoot 'InboxQuiz\InboxQuizModels.cs'),
    (Join-Path $modernRoot 'InboxQuiz\InboxQuizSpecParser.cs'),
    (Join-Path $modernRoot 'InboxQuiz\InboxQuizScanner.cs'),
    (Join-Path $modernRoot 'InboxQuiz\InboxQuizSpecWriter.cs'),
    (Join-Path $modernRoot 'InboxQuiz\InboxQuizDecisionService.cs'),
    (Join-Path $modernRoot 'Health\HealthHubModels.cs'),
    (Join-Path $modernRoot 'Health\NightlyStateReader.cs'),
    (Join-Path $modernRoot 'Health\DailyWatchFeedReader.cs'),
    (Join-Path $modernRoot 'Workbench\TicketWorkbenchDocument.cs'),
    (Join-Path $modernRoot 'Workbench\TicketAttachmentService.cs'),
    (Join-Path $modernRoot 'Workbench\TicketTimelineService.cs')
)

$testFakesCs = @'
#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.InboxQuiz;
using PQShell.Modern.RemoteBridge;

namespace PQShell.Modern.RemoteBridge.TriageTests
{
    public sealed class RecordingInboxCliRunner : IInboxCliRunner
    {
        public List<InboxCliRequest> Requests { get; } = new List<InboxCliRequest>();
        public int ExitCodeToReturn { get; set; } = 0;
        public string OutputToReturn { get; set; } = "ok";

        public Task<InboxCliResult> RunAsync(InboxCliRequest request, CancellationToken ct = default)
        {
            Requests.Add(request);
            return Task.FromResult(new InboxCliResult
            {
                ExitCode = ExitCodeToReturn,
                Output = OutputToReturn,
                CommandPreview = Path.GetFileName(request.ScriptPath) + " " + string.Join(" ", request.Arguments),
            });
        }
    }

    public sealed class StubPortfolioDataService : IPortfolioDataService
    {
        public string PortfolioRoot { get; set; } = "";
        public string DataSourceName { get; set; } = "stub";
        public Dictionary<string, string> SpecPaths { get; } = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        public PortfolioReleasesSnapshot Releases { get; set; } = new PortfolioReleasesSnapshot { Ok = true };

        public Task<PortfolioSnapshot> GetSnapshotAsync(int recentPassLimit = 30, CancellationToken ct = default) => Task.FromResult(new PortfolioSnapshot());
        public Task<IReadOnlyList<PortfolioRepoItem>> GetRepositoriesAsync(CancellationToken ct = default) => Task.FromResult<IReadOnlyList<PortfolioRepoItem>>(Array.Empty<PortfolioRepoItem>());
        public Task<PortfolioQueueSnapshot> GetQueueAsync(CancellationToken ct = default) => Task.FromResult(new PortfolioQueueSnapshot());
        public Task<IReadOnlyList<PortfolioWorkerItem>> GetWorkersAsync(CancellationToken ct = default) => Task.FromResult<IReadOnlyList<PortfolioWorkerItem>>(Array.Empty<PortfolioWorkerItem>());
        public Task<IReadOnlyList<PortfolioPassItem>> GetRecentPassesAsync(int count = 30, CancellationToken ct = default) => Task.FromResult<IReadOnlyList<PortfolioPassItem>>(Array.Empty<PortfolioPassItem>());
        public Task<IReadOnlyList<PortfolioProviderItem>> GetProvidersAsync(CancellationToken ct = default) => Task.FromResult<IReadOnlyList<PortfolioProviderItem>>(Array.Empty<PortfolioProviderItem>());
        public Task<PortfolioStopState> GetStopStateAsync(CancellationToken ct = default) => Task.FromResult(new PortfolioStopState());
        public Task<PortfolioReleasesSnapshot> GetReleasesAsync(bool probe = false, CancellationToken ct = default) => Task.FromResult(Releases);
        public Task<PortfolioDryRunSnapshot> RunDryRunPreviewAsync(CancellationToken ct = default) => Task.FromResult(new PortfolioDryRunSnapshot { Ok = true });
        public Task<PortfolioCliResult> PauseAsync(CancellationToken ct = default) => Task.FromResult(new PortfolioCliResult { ExitCode = 0 });
        public Task<PortfolioCliResult> ResumeAsync(CancellationToken ct = default) => Task.FromResult(new PortfolioCliResult { ExitCode = 0 });
        public Task<PortfolioCliResult> StopAsync(string? level = null, string? targetKind = null, string? target = null, CancellationToken ct = default) => Task.FromResult(new PortfolioCliResult { ExitCode = 0 });
        public Task<PortfolioCliResult> HoldRepositoryAsync(string repoKey, bool hold, CancellationToken ct = default) => Task.FromResult(new PortfolioCliResult { ExitCode = 0 });
        public Task<PortfolioCliResult> HoldTargetAsync(string target, bool hold, CancellationToken ct = default) => Task.FromResult(new PortfolioCliResult { ExitCode = 0 });
        public Task<PortfolioCliResult> PinTicketAsync(string repoKey, string ticketId, bool pin, CancellationToken ct = default) => Task.FromResult(new PortfolioCliResult { ExitCode = 0 });
        public Task<PortfolioCliResult> ArrangeQueueAsync(CancellationToken ct = default) => Task.FromResult(new PortfolioCliResult { ExitCode = 0 });
        public Task<PortfolioCliResult> RankProjectsAsync(IReadOnlyList<string> orderedRepoKeys, CancellationToken ct = default) => Task.FromResult(new PortfolioCliResult { ExitCode = 0 });
        public Task<PortfolioCliResult> RunTicketNowAsync(string target, CancellationToken ct = default) => Task.FromResult(new PortfolioCliResult { ExitCode = 0 });
        public Task<PortfolioCliResult> SyncQueueAsync(CancellationToken ct = default) => Task.FromResult(new PortfolioCliResult { ExitCode = 0 });
        public Task<PortfolioCliResult> DraftSpecAsync(DraftSpecRequest request, CancellationToken ct = default)
        {
            LastDraftProject = request.ProjectKey;
            LastDraftText = request.TextContent;
            return Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "drafted " + request.ProjectKey + ":SANDBOX-0099" });
        }
        public string LastDraftProject { get; private set; } = "";
        public string LastDraftText { get; private set; } = "";
        public Task<PortfolioCliResult> UpdateTicketStatusAsync(string repoKey, string ticketId, string newStatus, string? statusNote = null, string? expectedStatus = null, CancellationToken ct = default) => Task.FromResult(new PortfolioCliResult { ExitCode = 0 });
        public Task<PortfolioCliResult> RunPqCommandAsync(IReadOnlyList<string> arguments, CancellationToken ct = default) => Task.FromResult(new PortfolioCliResult { ExitCode = 0 });
        public string? FindTicketSpecPath(string repoKey, string ticketId) => SpecPaths.TryGetValue(repoKey + ":" + ticketId, out string? p) ? p : null;
        public string? GetProjectTicketQueuePath(string repoKey) => null;
        public string? GetProjectReleaseNotesPath(PortfolioReleaseRepoItem releaseRepo) => null;
    }

    public sealed class StubCallerVerifier : ILocalCallerSessionVerifier
    {
        public LocalSessionCheckResult VerifyCurrentCaller() => new LocalSessionCheckResult(true, "ok", 1337);
    }

    public sealed class MutationCounter
    {
        public int Count { get; private set; }
        public void OnMutation(object? sender, EventArgs e) => Count++;
    }
}
'@

$scratch = Join-Path ([IO.Path]::GetTempPath()) "pqshell-rb-triage-$PID"
$null = New-Item -ItemType Directory -Force $scratch
$fakePath = Join-Path $scratch 'TriageTestFakes.cs'
[IO.File]::WriteAllText($fakePath, $testFakesCs, [Text.UTF8Encoding]::new($false))
$savedPortfolio = $env:SZA_PORTFOLIO_ROOT

function Write-Utf8([string]$Path, [string]$Text) {
    $dir = Split-Path -Parent $Path
    if (-not [IO.Directory]::Exists($dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function New-SignedReq([string]$Verb, [string]$DevId, [hashtable]$ArgsMap, $Key, [DateTimeOffset]$NowUtc) {
    $envReq = [PQShell.Modern.RemoteBridge.RemoteCommandEnvelope]::new()
    $envReq.RequestId = [guid]::NewGuid().ToString()
    $envReq.ControllerDeviceId = $DevId
    $envReq.Verb = $Verb
    foreach ($k in $ArgsMap.Keys) { $envReq.Args[[string]$k] = [string]$ArgsMap[$k] }
    $envReq.IssuedAtUtc = $NowUtc
    $envReq.TtlSeconds = 60
    return [PQShell.Modern.RemoteBridge.RemoteRequestAuthenticator]::SignEnvelope($envReq, $Key)
}

function Find-ArgValue([string[]]$List, [string]$Flag) {
    for ($i = 0; $i -lt $List.Length - 1; $i++) {
        if ($List[$i] -ceq $Flag) { return $List[$i + 1] }
    }
    return ''
}

try {
    $savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
    $env:PQSHELL_FILEDO_DISABLE = '1'
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $root -ScratchDir $scratch
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $root
    . (Join-Path $PSScriptRoot '_pqshell-exchangekitcore-ref.ps1')
    $ekcSupport = Get-PqExchangeKitCoreTestSupport -RepoRoot $root
    Add-Type -Path ($seamSources + $rbSources + @($feSupport.BridgeSourcePath, $fakePath)) -ReferencedAssemblies ($refs + $feSupport.ExtraRefs + $atomicSupport.ExtraRefs + $ekcSupport.ExtraRefs) -IgnoreWarnings

    $Catalog = [PQShell.Modern.RemoteBridge.RemoteCommandCatalog]
    $Config = [PQShell.Modern.RemoteBridge.RemoteBridgeConfig]
    $Origin = [PQShell.Modern.RemoteBridge.RemoteChangeOrigin]
    $Level = [PQShell.Modern.RemoteBridge.RemoteGrantLevel]
    $fixedNow = [DateTimeOffset]::Parse('2026-12-25T17:00:00Z')
    $clk = [Func[DateTimeOffset]] { $fixedNow }

    # ---- Build 2 scratch repositories & portfolio root ----
    $pfRoot = Join-Path $scratch 'portfolio'
    $alphaRepo = Join-Path $scratch 'repo-alpha'
    $betaRepo = Join-Path $scratch 'repo-beta'
    $null = New-Item -ItemType Directory -Force $pfRoot, (Join-Path $alphaRepo 'PLAN'), (Join-Path $betaRepo 'PLAN')

    $reposJson = @{
        repos = @(
            @{ key = 'alpha'; path = $alphaRepo; enabled = $true; rank = 10 },
            @{ key = 'beta';  path = $betaRepo;  enabled = $true; rank = 20 }
        )
    } | ConvertTo-Json -Depth 4
    Write-Utf8 (Join-Path $pfRoot 'repos.json') $reposJson
    Write-Utf8 (Join-Path $alphaRepo '.sza-canon.json') '{"overlay":"B"}'
    Write-Utf8 (Join-Path $betaRepo '.sza-canon.json') '{"overlay":"A"}'

    $specA1 = @'
# ALPHA-101_mobile-triage-deck

**Status:** BlockQuestions
**Status note:** APPROVE: Approve mobile triage deck specification
**Created:** 2026-12-24
**Complexity:** 35 - triage deck

## 1. What it is
Mobile triage deck for quick approvals.

## 2. Who needs it
Owner away from the desk.

## 3. How it will look and work
Cards with explicit Approve, Request Changes, and Reject actions.

## 4. What is deliberately not included
Batch approval buttons.

## 5. What it costs
Medium size, low risk.

## 7. Open choices
- Confirmation sheet vs typed word.

### 3.3 Owner inputs (Approval gate)
- **Related tickets:** ALPHA-102
- **APPROVE:** Approve mobile triage deck specification

### Questions (v1, 2026-12-24)
- APPROVE: Approve mobile triage deck specification
  - What it is: Mobile triage deck for quick owner decisions
  - Who needs it: Owner reviewing specs away from the PC
  - What the user will see: Individual cards with confirmation sheet
  - What is not included: Batch Approve All shortcuts
  - Size and main risk: Medium size; accidental tap risk
  - Open choices (recommended): Bottom confirmation sheet naming spec title
'@
    Write-Utf8 (Join-Path $alphaRepo 'PLAN\ALPHA-101_mobile-triage-deck.md') $specA1

    $specA2 = @'
# ALPHA-102_downstream-blocked

**Status:** BlockByOtherTask
**Status note:** Blocker: ALPHA-101
**Complexity:** 25 - waiting

## 10. Blockers
Blocker: ALPHA-101
'@
    Write-Utf8 (Join-Path $alphaRepo 'PLAN\ALPHA-102_downstream-blocked.md') $specA2

    $specA3 = @'
# ALPHA-103_shared-question-alpha

**Status:** BlockQuestions
**Status note:** Q: Should exports use UTF-8 without BOM?
**Complexity:** 20 - question

### Questions (v1, 2026-12-24)
- Q: Should exports use UTF-8 without BOM?
  - (Recommended) Yes, UTF-8 without BOM - widest compatibility
  - No, keep BOM - legacy editors
'@
    Write-Utf8 (Join-Path $alphaRepo 'PLAN\ALPHA-103_shared-question-alpha.md') $specA3

    $specA4 = @'
# ALPHA-104_owner-action

**Status:** BlockQuestions
**Status note:** DO: Confirm the store account billing email is active
**Complexity:** 15 - owner action

### 3.3 Owner inputs (Approval gate)
- **Related tickets:** ALPHA-105
- **DO:** Confirm the store account billing email is active
'@
    Write-Utf8 (Join-Path $alphaRepo 'PLAN\ALPHA-104_owner-action.md') $specA4

    $specA5 = @'
# ALPHA-105_blocked-by-do

**Status:** BlockByOtherTask
**Status note:** Blocker: ALPHA-104
**Complexity:** 15 - waiting
'@
    Write-Utf8 (Join-Path $alphaRepo 'PLAN\ALPHA-105_blocked-by-do.md') $specA5

    $specA6 = @'
# ALPHA-106_android-device-check

**Status:** BlockNeedUserTest
**Complexity:** 25 - phone test
**Device check:** Open the app on Android, rotate the screen, and confirm layout stays clean.

## Last Audit

**Date:** 2026-12-25 12:00 | **Mode:** static | **Outcome:** Implemented
**Counts:** PASS 2 | WARN 0 | FAIL 0 | MANUAL 1 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 1

### Checks run
- `pwsh -NoProfile -Command "Write-Host ok"` - exit 0 - expected: ok | actual: ok
'@
    Write-Utf8 (Join-Path $alphaRepo 'PLAN\ALPHA-106_android-device-check.md') $specA6

    $specB1 = @'
# BETA-201_shared-question-beta

**Status:** BlockQuestions
**Status note:** Q: Should exports use UTF-8 without BOM?
**Complexity:** 20 - question

### Questions (v1, 2026-12-24)
- Q: Should exports use UTF-8 without BOM?
  - (Recommended) Yes, UTF-8 without BOM - widest compatibility
  - No, keep BOM - legacy editors
'@
    Write-Utf8 (Join-Path $betaRepo 'PLAN\BETA-201_shared-question-beta.md') $specB1

    $specB2 = @'
# BETA-202_windows-check

**Status:** BlockNeedUserTest
**Complexity:** 20 - desktop check
**Device check:** Open Settings on Windows and verify theme switch.
'@
    Write-Utf8 (Join-Path $betaRepo 'PLAN\BETA-202_windows-check.md') $specB2

    $specB3 = @'
# BETA-203_downstream-of-q

**Status:** BlockByOtherTask
**Status note:** Blocker: BETA-201
**Complexity:** 10 - waiting
'@
    Write-Utf8 (Join-Path $betaRepo 'PLAN\BETA-203_downstream-of-q.md') $specB3

    $specB4 = @'
# BETA-204_downstream-of-q2

**Status:** BlockByOtherTask
**Status note:** Blocker: BETA-201
**Complexity:** 10 - waiting
'@
    Write-Utf8 (Join-Path $betaRepo 'PLAN\BETA-204_downstream-of-q2.md') $specB4

    $specA7 = @'
# ALPHA-107_second-approval

**Status:** BlockQuestions
**Status note:** APPROVE: Approve second sample spec
**Created:** 2026-12-24
**Complexity:** 20 - second approval

### 3.3 Owner inputs (Approval gate)
- **APPROVE:** Approve second sample spec
'@
    Write-Utf8 (Join-Path $alphaRepo 'PLAN\ALPHA-107_second-approval.md') $specA7

    # Ledgers (JSONL)
    $alphaLedger = @(
        '{"id":"ALPHA-101","name":"mobile-triage-deck","title":"Approve triage deck","status":"BlockQuestions","priority":90,"updated":"2026-12-25T15:00:00Z","file":"PLAN/ALPHA-101_mobile-triage-deck.md","statusNote":"APPROVE: Approve mobile triage deck specification"}'
        '{"id":"ALPHA-102","name":"downstream-blocked","title":"Downstream A","status":"BlockByOtherTask","priority":50,"updated":"2026-12-25T14:00:00Z","file":"PLAN/ALPHA-102_downstream-blocked.md","statusNote":"Blocker: ALPHA-101"}'
        '{"id":"ALPHA-103","name":"shared-question-alpha","title":"Question A","status":"BlockQuestions","priority":60,"updated":"2026-12-25T14:30:00Z","file":"PLAN/ALPHA-103_shared-question-alpha.md","statusNote":"Q: Should exports use UTF-8 without BOM?"}'
        '{"id":"ALPHA-104","name":"owner-action","title":"Owner Billing Check","status":"BlockQuestions","priority":70,"updated":"2026-12-25T13:00:00Z","file":"PLAN/ALPHA-104_owner-action.md","statusNote":"DO: Confirm the store account billing email is active"}'
        '{"id":"ALPHA-105","name":"blocked-by-do","title":"Blocked by DO","status":"BlockByOtherTask","priority":40,"updated":"2026-12-25T12:00:00Z","file":"PLAN/ALPHA-105_blocked-by-do.md","statusNote":"Blocker: ALPHA-104"}'
        '{"id":"ALPHA-106","name":"android-device-check","title":"Android Rotate Check","status":"BlockNeedUserTest","priority":80,"updated":"2026-12-25T15:30:00Z","file":"PLAN/ALPHA-106_android-device-check.md","formerIds":["OLD-106"]}'
        '{"id":"ALPHA-107","name":"second-approval","title":"Approve second spec","status":"BlockQuestions","priority":45,"updated":"2026-12-25T15:10:00Z","file":"PLAN/ALPHA-107_second-approval.md","statusNote":"APPROVE: Approve second sample spec"}'
    ) -join "`n"
    Write-Utf8 (Join-Path $alphaRepo 'PLAN\spec-catalog.jsonl') ($alphaLedger + "`n")

    $betaLedger = @(
        '{"id":"BETA-201","name":"shared-question-beta","title":"Question B","status":"BlockQuestions","priority":65,"updated":"2026-12-25T14:40:00Z","file":"PLAN/BETA-201_shared-question-beta.md","statusNote":"Q: Should exports use UTF-8 without BOM?"}'
        '{"id":"BETA-202","name":"windows-check","title":"Windows Theme Check","status":"BlockNeedUserTest","priority":50,"updated":"2026-12-25T14:10:00Z","file":"PLAN/BETA-202_windows-check.md"}'
        '{"id":"BETA-203","name":"downstream-of-q","title":"Downstream B1","status":"BlockByOtherTask","priority":30,"updated":"2026-12-25T14:00:00Z","file":"PLAN/BETA-203_downstream-of-q.md","statusNote":"Blocker: BETA-201"}'
        '{"id":"BETA-204","name":"downstream-of-q2","title":"Downstream B2","status":"BlockByOtherTask","priority":30,"updated":"2026-12-25T14:00:00Z","file":"PLAN/BETA-204_downstream-of-q2.md","statusNote":"Blocker: BETA-201"}'
    ) -join "`n"
    Write-Utf8 (Join-Path $betaRepo 'PLAN\spec-catalog.jsonl') ($betaLedger + "`n")

    # Attachments on ALPHA-106 (image + voice clip)
    $pngBytes = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89)
    $jpegBytes = [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0xFF, 0xD9)
    $attDirA6 = Join-Path $alphaRepo 'PLAN\ALPHA-106_android-device-check\attachments'
    $null = New-Item -ItemType Directory -Force $attDirA6
    $shotPath = Join-Path $attDirA6 'screen.png'
    $voicePath = Join-Path $attDirA6 'note.wav'
    [IO.File]::WriteAllBytes($shotPath, $pngBytes)
    [IO.File]::WriteAllBytes($voicePath, [byte[]]@(0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00, 0x57, 0x41, 0x56, 0x45))

    # runs.jsonl timeline (matching current id and formerId)
    $runsJsonl = @(
        '{"pass":"p1","repo":"alpha","id":"OLD-106","agent":"claude","model":"sonnet","statusBefore":"Draft","statusAfter":"In Progress","outcome":"ok","exitCode":0,"seconds":42,"finishedAt":"2026-12-25T13:00:00Z"}'
        '{"pass":"p2","repo":"alpha","id":"ALPHA-106","agent":"gemini","model":"neon","statusBefore":"In Progress","statusAfter":"BlockNeedUserTest","outcome":"moved","exitCode":0,"seconds":58,"finishedAt":"2026-12-25T15:00:00Z"}'
    ) -join "`n"
    Write-Utf8 (Join-Path $pfRoot 'runs.jsonl') ($runsJsonl + "`n")

    # Daily Watch & Nightly feeds
    Write-Utf8 (Join-Path $pfRoot 'daily-watch-run.json') '{"startedAt":"2026-12-25T06:00:00Z","finishedAt":"2026-12-25T06:04:00Z","exitCode":0,"attempts":1}'
    Write-Utf8 (Join-Path $pfRoot 'daily-watch-report.md') "# Daily Watch`n`n## Waiting for an answer`n- **Review by Jane** - 2 stars on Google Play (since 2026-12-24)`n  - ticket alpha:ALPHA-106 BlockNeedUserTest - checking`n"
    Write-Utf8 (Join-Path $pfRoot 'nightly.json') '{"rows":{"alpha":{"state":"red","at":"2026-12-25T04:00:00Z","redSince":"2026-12-24T04:00:00Z","failures":["LayoutCheck failed"],"ticket":"ALPHA-106"},"beta":{"state":"green","at":"2026-12-25T04:30:00Z"}}}'

    # ---- Case 1: manifest sync, zero batch ApproveAll, static purity guard ----
    $manifest = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
    $byName = @{}
    foreach ($c in @($manifest.commands)) { $byName[[string]$c.name] = $c }
    $syncProblems = [Collections.Generic.List[string]]::new()
    if ($manifest.schemaVersion -ne 1) { $syncProblems.Add("schemaVersion=$($manifest.schemaVersion)") }
    if ($manifest.product -cne 'PQShell') { $syncProblems.Add("product=$($manifest.product)") }
    if ($manifest.commands.Count -ne $Catalog::All.Count) { $syncProblems.Add("count $($manifest.commands.Count) != $($Catalog::All.Count)") }
    foreach ($v in $Catalog::All) {
        if (-not $byName.ContainsKey($v.Name)) { $syncProblems.Add("missing:$($v.Name)"); continue }
        $c = $byName[$v.Name]
        $hasRemote = $null -ne $c.PSObject.Properties['remote']
        if ($c.risk -cne $v.RiskClass) { $syncProblems.Add("risk:$($v.Name)") }
        if ($hasRemote -ne $v.IsRemote) { $syncProblems.Add("remote:$($v.Name)") }
        if ($v.IsRemote) {
            if ($c.remote.confirm -cne $v.Confirm.ToString().ToLowerInvariant()) { $syncProblems.Add("confirm:$($v.Name)") }
            if ($c.remote.title -cne $v.Title -or $v.Title.Length -gt 40 -or $v.Title -cnotmatch '^[A-Z][a-z]+ ') { $syncProblems.Add("title:$($v.Name)") }
        }
        foreach ($a in $v.RequiredArgs) {
            if (@($c.args | Where-Object { $_.name -ceq $a -and $_.required -eq $true }).Count -ne 1) { $syncProblems.Add("arg:$($v.Name).$a") }
        }
    }
    $batchNames = @($Catalog::All | Where-Object { $_.Name -match '(?i)all|batch' }).Count
    $batchMethods = @([PQShell.Modern.RemoteBridge.RemoteTriageAndReaderService].GetMethods() | Where-Object { $_.Name -match '(?i)(ApproveAll|BatchApprove|ApproveBatch)' }).Count
    $svcRaw = [IO.File]::ReadAllText((Join-Path $srcDir 'RemoteTriageAndReaderService.cs'))
    $svcCode = ([regex]'(?s)/\*.*?\*/|//[^\r\n]*').Replace($svcRaw, '')
    $rxBad = [regex]'\b(TcpListener|TcpClient|HttpListener|HttpClient|Socket|SslStream|Process\.Start|ProcessStartInfo|Process\.Kill)\b|(?m)^\s*using\s+(?:System\.Windows|Sza\.UiKit)\b|\bEnabled\s*=\s*true\b'
    $selfNegOk = $rxBad.IsMatch('new TcpListener(x)') -and $rxBad.IsMatch('Process.Start(x)') -and $rxBad.IsMatch('using System.Windows;')
    $guardOk = $selfNegOk -and (-not $rxBad.IsMatch($svcCode)) -and (-not $svcRaw.Contains('...')) -and ($svcRaw.Split("`n").Count -lt 1500)
    $manifestOk = ($syncProblems.Count -eq 0)
    Assert-Case 'manifest & guard: 100% catalog sync, zero batch ApproveAll API, static purity guard' ($manifestOk -and $batchNames -eq 0 -and $batchMethods -eq 0 -and $guardOk) "m=$manifestOk(sync=$($syncProblems -join ',')) bn=$batchNames bm=$batchMethods g=$guardOk(neg=$selfNegOk,bad=$($rxBad.IsMatch($svcCode)),ell=$($svcRaw.Contains('...')))"

    # ---- Set up RemoteBridge dispatcher wired to real scanner + decisionService (fake runner) ----
    $bridgeDir = Join-Path $scratch 'bridge-state'
    $null = New-Item -ItemType Directory -Force $bridgeDir
    $store = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($bridgeDir)
    $cfg = $Config::CreateDefault(); $cfg.Enabled = $true; $cfg.ListenPort = 47831
    $store.Save($cfg)
    $ring = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($bridgeDir, $clk)
    $audit = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($bridgeDir, $clk)
    $pairing = [PQShell.Modern.RemoteBridge.RemotePairingService]::new($store, $clk)
    $cq = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new(8, [TimeSpan]::FromSeconds(60), $clk, $pairing)
    $devKey = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
    try {
        $sess = $pairing.StartPairingSession('localhost', '127.0.0.1', 47831, ('a' * 64), ('b' * 64))
        $er = [PQShell.Modern.RemoteBridge.RemotePairingEnrollmentRequest]::new()
        $er.Token = $sess.Token; $er.DeviceId = 'phone-1'; $er.DeviceName = 'Pixel'; $er.PublicKeySpkiBase64 = [Convert]::ToBase64String($devKey.ExportSubjectPublicKeyInfo())
        $null = $pairing.CompletePairing($er)
        $dev = $store.Load().Config.FindDevice('phone-1').Clone()
        $dev.ReadOnlyGrant = $Level::Always; $dev.EverydayGrant = $Level::Always
        $null = $store.TryUpdateDevice($Origin::LocalPerson, $dev)

        $runner = [PQShell.Modern.RemoteBridge.TriageTests.RecordingInboxCliRunner]::new()
        $stubData = [PQShell.Modern.RemoteBridge.TriageTests.StubPortfolioDataService]::new()
        $stubData.PortfolioRoot = $pfRoot
        $stubData.SpecPaths['alpha:ALPHA-106'] = (Join-Path $alphaRepo 'PLAN\ALPHA-106_android-device-check.md')
        $stubData.Releases = [PQShell.Modern.Data.PortfolioReleasesSnapshot]::new()
        $stubData.Releases.Ok = $true
        $relRepo = [PQShell.Modern.Data.PortfolioReleaseRepoItem]::new()
        $relRepo.Key = 'alpha'; $relRepo.CurrentRelease = '2026.12.25'; $relRepo.HasLedger = $true
        $relCell = [PQShell.Modern.Data.PortfolioReleaseChannelCell]::new()
        $relCell.Kind = 'play'; $relCell.Text = 'live 2026.12.25'; $relCell.Severity = 1; $relCell.StatusBadge = '[LIVE]'
        $relRepo.Channels['play'] = $relCell
        $stubData.Releases.Repos.Add($relRepo)

        $scanner = [PQShell.Modern.InboxQuiz.InboxQuizScanner]::new($clk)
        $writer = [PQShell.Modern.InboxQuiz.InboxQuizSpecWriter]::new($clk)
        $decisionSvc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new((Join-Path $root 'tools\harness'), $pfRoot, $runner, $writer, $stubData, $clk)
        $triageSvc = [PQShell.Modern.RemoteBridge.RemoteTriageAndReaderService]::new($pfRoot, $scanner, $decisionSvc, $stubData, $null, $null, $clk)
        $mutCounter = [PQShell.Modern.RemoteBridge.TriageTests.MutationCounter]::new()
        $triageSvc.add_MutationApplied([EventHandler]::CreateDelegate([EventHandler], $mutCounter, 'OnMutation'))
        $dispOpts = [PQShell.Modern.RemoteBridge.RemoteDispatchOptions]::new()
        $dispOpts.TriageAndReader = $triageSvc
        $dispOpts.PortfolioRoot = $pfRoot
        $dispOpts.Clock = $clk
        $portfolioMutatedCount = [ref]0
        $dispOpts.OnPortfolioMutatedAsync = [Func[Threading.CancellationToken, Threading.Tasks.Task]]{
            param($ct)
            $portfolioMutatedCount.Value++
            return [Threading.Tasks.Task]::CompletedTask
        }
        $disp = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($store, $ring, $audit, $cq, $stubData, $null, $null, $null, $dispOpts)

        # ---- Case 2: triage list ----
        $ledgerHashBefore = (Get-FileHash -LiteralPath (Join-Path $alphaRepo 'PLAN\spec-catalog.jsonl') -Algorithm SHA256).Hash
        $tRes = $disp.DispatchSignedRemoteAsync((New-SignedReq 'triage list' 'phone-1' @{} $devKey $fixedNow)).GetAwaiter().GetResult()
        $tJson = $tRes.Result.Data | ConvertFrom-Json
        $tAndroid = $disp.DispatchSignedRemoteAsync((New-SignedReq 'triage list' 'phone-1' @{ platform = 'android' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $tAndJson = $tAndroid.Result.Data | ConvertFrom-Json
        $tBadPlat = $disp.DispatchSignedRemoteAsync((New-SignedReq 'triage list' 'phone-1' @{ platform = 'symbian' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $ledgerHashAfter = (Get-FileHash -LiteralPath (Join-Path $alphaRepo 'PLAN\spec-catalog.jsonl') -Algorithm SHA256).Hash
        $c2Ok = (
            $tRes.Result.Outcome.ToString() -ceq 'Done' -and
            $tJson.approvals.Count -eq 2 -and
            $tJson.approvals[0].ticketRef -ceq 'alpha:ALPHA-101' -and
            $tJson.approvals[0].freesCount -eq 1 -and
            $tJson.approvals[0].whatItIs.Length -gt 0 -and
            $tJson.approvals[0].openChoices.Length -gt 0 -and
            $null -ne $tJson.approvals[0].updatedAtUtc -and
            $tJson.questions.Count -eq 1 -and
            $tJson.questions[0].isShared -eq $true -and
            $tJson.questions[0].affectedTickets.Count -eq 2 -and
            $tJson.questions[0].freesCount -eq 2 -and
            $tJson.ownerActions.Count -eq 1 -and
            $tJson.ownerActions[0].freesCount -eq 1 -and
            $tJson.deviceTests.Count -eq 2 -and
            $tAndJson.deviceTests.Count -eq 1 -and
            $tAndJson.deviceTests[0].platform -ceq 'android' -and
            $tAndJson.deviceTests[0].deviceChecks.Count -eq 1 -and
            $tBadPlat.Result.Outcome.ToString() -ceq 'BadArgument' -and
            $ledgerHashBefore -ceq $ledgerHashAfter
        )
        Assert-Case 'triage list: approvals 6-line card, grouped shareKey Q:, owner actions, device tests, filters & read-only' $c2Ok

        # ---- Case 3: ticket reader & attachment (incl. traversal rejection) ----
        $rRes = $disp.DispatchSignedRemoteAsync((New-SignedReq 'ticket reader' 'phone-1' @{ project = 'alpha'; id = 'ALPHA-106' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $rJson = $rRes.Result.Data | ConvertFrom-Json
        $attFull = $disp.DispatchSignedRemoteAsync((New-SignedReq 'ticket attachment' 'phone-1' @{ project = 'alpha'; id = 'ALPHA-106'; name = 'screen.png' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $attJson = $attFull.Result.Data | ConvertFrom-Json
        $attChunk = $disp.DispatchSignedRemoteAsync((New-SignedReq 'ticket attachment' 'phone-1' @{ project = 'alpha'; id = 'ALPHA-106'; name = 'screen.png'; offset = '8'; 'max-bytes' = '10' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $attChJson = $attChunk.Result.Data | ConvertFrom-Json
        $decodedFull = [Convert]::FromBase64String($attJson.dataBase64)
        $shaWant = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($pngBytes))
        $travOk = $true
        foreach ($bad in '../ALPHA-106_android-device-check.md', '..\secret.txt', 'sub/screen.png', 'C:\Windows\win.ini', 'screen.png:stream', '') {
            $tr = $disp.DispatchSignedRemoteAsync((New-SignedReq 'ticket attachment' 'phone-1' @{ project = 'alpha'; id = 'ALPHA-106'; name = $bad } $devKey $fixedNow)).GetAwaiter().GetResult()
            if ($tr.Result.Outcome.ToString() -cne 'BadArgument') { $travOk = $false }
        }
        $c3Ok = (
            $rRes.Result.Outcome.ToString() -ceq 'Done' -and
            $rJson.content.Contains('ALPHA-106_android-device-check') -and
            $rJson.attachments.Count -eq 2 -and
            $rJson.timeline.totalPasses -eq 2 -and
            $rJson.timeline.entries[0].passId -ceq 'p2' -and
            $attFull.Result.Outcome.ToString() -ceq 'Done' -and
            $attJson.mimeType -ceq 'image/png' -and
            $attJson.sha256 -ceq $shaWant -and
            [Convert]::ToHexString($decodedFull) -ceq [Convert]::ToHexString($pngBytes) -and
            $attChJson.offset -eq 8 -and $attChJson.length -eq 10 -and $attChJson.hasMore -eq $true -and
            $travOk
        )
        Assert-Case 'ticket reader & attachment: Markdown, media metadata, timeline, chunked base64, SHA-256 & traversal refusal' $c3Ok

        # ---- Case 4: report show (daily-watch, nightly, releases) ----
        $repDw = $disp.DispatchSignedRemoteAsync((New-SignedReq 'report show' 'phone-1' @{ name = 'daily-watch' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $alphaCatalog = Join-Path $alphaRepo 'PLAN\spec-catalog.jsonl'
        try {
            Write-Utf8 $alphaCatalog ($alphaLedger.Replace('"BlockNeedUserTest"', '"Verified"') + "`n")
            $repNi = $disp.DispatchSignedRemoteAsync((New-SignedReq 'report show' 'phone-1' @{ name = 'nightly' } $devKey $fixedNow)).GetAwaiter().GetResult()
        } finally {
            Write-Utf8 $alphaCatalog ($alphaLedger + "`n")
        }
        $nightReport = $repNi.Result.Data | ConvertFrom-Json
        $alphaNight = $nightReport.rows | Where-Object repo -eq 'alpha'
        $betaNight = $nightReport.rows | Where-Object repo -eq 'beta'
        $repRe = $disp.DispatchSignedRemoteAsync((New-SignedReq 'report show' 'phone-1' @{ name = 'releases' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $repBad = $disp.DispatchSignedRemoteAsync((New-SignedReq 'report show' 'phone-1' @{ name = 'unknown' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $noHexHtml = ($repDw.Result.Data + $repNi.Result.Data + $repRe.Result.Data) -notmatch '<html|<div|#[0-9a-fA-F]{6}'
        $c4Ok = (
            $repDw.Result.Outcome.ToString() -ceq 'Done' -and $repDw.Result.Data.Contains('"freshness"') -and $repDw.Result.Data.Contains('Review by Jane') -and
            $repNi.Result.Outcome.ToString() -ceq 'Done' -and $repNi.Result.Data.Contains('LayoutCheck failed') -and
            $alphaNight.awaitingNextNightRun -and $alphaNight.state -ceq 'red' -and $nightReport.counts.red -eq 1 -and
            $alphaNight.statusSummary.EndsWith(' (fix closed, awaiting next night run)') -and
            $betaNight.awaitingNextNightRun -eq $false -and
            $repRe.Result.Outcome.ToString() -ceq 'Done' -and $repRe.Result.Data.Contains('[LIVE]') -and
            $repBad.Result.Outcome.ToString() -ceq 'BadArgument' -and
            $noHexHtml
        )
        Assert-Case 'report show: structured daily-watch, nightly & releases payloads without HTML/hex' $c4Ok "dw=$($repDw.Result.Outcome)/$($repDw.Result.Reason) ni=$($repNi.Result.Outcome)/$($repNi.Result.Data) re=$($repRe.Result.Outcome)/$($repRe.Result.Reason) bad=$($repBad.Result.Outcome) hex=$noHexHtml"

        # ---- Case 5: approval decide (batch refusal, feedback/reason, staleness, request-changes, approve, reject) ----
        $batchRef1 = $disp.DispatchSignedRemoteAsync((New-SignedReq 'approval decide' 'phone-1' @{ approval = 'all'; decision = 'approve' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $batchRef2 = $disp.DispatchSignedRemoteAsync((New-SignedReq 'approval decide' 'phone-1' @{ approval = 'alpha:ALPHA-101,beta:BETA-201'; decision = 'approve' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $noFb = $disp.DispatchSignedRemoteAsync((New-SignedReq 'approval decide' 'phone-1' @{ approval = 'alpha:ALPHA-101'; decision = 'request-changes' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $noRsn = $disp.DispatchSignedRemoteAsync((New-SignedReq 'approval decide' 'phone-1' @{ approval = 'alpha:ALPHA-101'; decision = 'reject' } $devKey $fixedNow)).GetAwaiter().GetResult()

        $reqsBeforeStale = $runner.Requests.Count
        $staleRef = $disp.DispatchSignedRemoteAsync((New-SignedReq 'approval decide' 'phone-1' @{ approval = 'alpha:ALPHA-101'; decision = 'approve'; 'expected-updated-at' = '2026-12-20T00:00:00Z' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $reqsAfterStale = $runner.Requests.Count

        $chgRes = $disp.DispatchSignedRemoteAsync((New-SignedReq 'approval decide' 'phone-1' @{ approval = 'alpha:ALPHA-101'; decision = 'request-changes'; feedback = 'Add offline note'; 'expected-updated-at' = '2026-12-25T15:00:00Z' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $lastChgReq = $runner.Requests[$runner.Requests.Count - 1]
        $chgStatus = Find-ArgValue $lastChgReq.Arguments '-Status'

        $appRes = $disp.DispatchSignedRemoteAsync((New-SignedReq 'approval decide' 'phone-1' @{ approval = 'alpha:ALPHA-101'; decision = 'approve'; note = 'Approved on phone' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $lastAppReq = $runner.Requests[$runner.Requests.Count - 1]
        $appStatus = Find-ArgValue $lastAppReq.Arguments '-Status'

        $rejRes = $disp.DispatchSignedRemoteAsync((New-SignedReq 'approval decide' 'phone-1' @{ approval = 'alpha:ALPHA-107'; decision = 'reject'; reason = 'Out of scope' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $lastRejReq = $runner.Requests[$runner.Requests.Count - 1]
        $rejStatus = Find-ArgValue $lastRejReq.Arguments '-Status'
        $rejNote = Find-ArgValue $lastRejReq.Arguments '-StatusNote'

        $c5Ok = (
            $batchRef1.Result.Outcome.ToString() -ceq 'BadArgument' -and $batchRef1.Result.Reason -ceq 'batch-approval-forbidden' -and
            $batchRef2.Result.Outcome.ToString() -ceq 'BadArgument' -and
            $noFb.Result.Outcome.ToString() -ceq 'BadArgument' -and $noFb.Result.Reason -ceq 'feedback-required' -and
            $noRsn.Result.Outcome.ToString() -ceq 'BadArgument' -and $noRsn.Result.Reason -ceq 'reason-required' -and
            $staleRef.Result.Outcome.ToString() -ceq 'Refused' -and $staleRef.Result.Reason -ceq 'stale-approval' -and
            $reqsBeforeStale -eq $reqsAfterStale -and
            $chgRes.Result.Outcome.ToString() -ceq 'Done' -and $chgStatus -ceq 'BlockQuestions' -and
            $appRes.Result.Outcome.ToString() -ceq 'Done' -and $appStatus -ceq 'Approved' -and
            $rejRes.Result.Outcome.ToString() -ceq 'Done' -and $rejStatus -ceq 'Archived' -and $rejNote.StartsWith('not needed: Out of scope') -and
            [IO.Path]::GetFileName($lastAppReq.ScriptPath) -ceq 'update.ps1'
        )
        Assert-Case 'approval decide: batch/feedback/reason/staleness guards + approve, request-changes & reject via update.ps1' $c5Ok "b1=$($batchRef1.Result.Outcome)/$($batchRef1.Result.Reason) b2=$($batchRef2.Result.Outcome) fb=$($noFb.Result.Outcome)/$($noFb.Result.Reason) rsn=$($noRsn.Result.Outcome)/$($noRsn.Result.Reason) st=$($staleRef.Result.Outcome)/$($staleRef.Result.Reason) req=$($reqsBeforeStale)->$($reqsAfterStale) chg=$($chgRes.Result.Outcome)/$($chgRes.Result.Reason)/$chgStatus app=$($appRes.Result.Outcome)/$($appRes.Result.Reason)/$appStatus rej=$($rejRes.Result.Outcome)/$($rejRes.Result.Reason)/$rejStatus/$rejNote"

        # ---- Case 6: quiz answer (shared shareKey) & owner-action decide ----
        $shareKey = $tJson.questions[0].shareKey
        $countBeforeQuiz = $runner.Requests.Count
        $quizRes = $disp.DispatchSignedRemoteAsync((New-SignedReq 'quiz answer' 'phone-1' @{ question = $shareKey; answer = 'Yes, UTF-8 without BOM'; reason = 'Owner choice' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $quizReqs = @($runner.Requests | Select-Object -Skip $countBeforeQuiz)
        $quizJson = $quizRes.Result.Data | ConvertFrom-Json

        $doNoObs = $disp.DispatchSignedRemoteAsync((New-SignedReq 'owner-action decide' 'phone-1' @{ target = 'alpha:ALPHA-104'; decision = 'done' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $doDone = $disp.DispatchSignedRemoteAsync((New-SignedReq 'owner-action decide' 'phone-1' @{ target = 'alpha:ALPHA-104'; decision = 'done'; observed = 'Verified billing email active' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $doDoneReq = $runner.Requests[$runner.Requests.Count - 1]
        $doDefer = $disp.DispatchSignedRemoteAsync((New-SignedReq 'owner-action decide' 'phone-1' @{ target = 'alpha:ALPHA-104'; decision = 'defer' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $doDeferReq = $runner.Requests[$runner.Requests.Count - 1]

        $c6Ok = (
            $quizRes.Result.Outcome.ToString() -ceq 'Done' -and
            $quizJson.affectedTickets.Count -eq 2 -and
            $quizReqs.Count -eq 2 -and
            ($quizReqs | Where-Object { [IO.Path]::GetFileName($_.ScriptPath) -ceq 'update.ps1' }).Count -eq 2 -and
            $doNoObs.Result.Outcome.ToString() -ceq 'BadArgument' -and
            $doDone.Result.Outcome.ToString() -ceq 'Done' -and
            [IO.Path]::GetFileName($doDoneReq.ScriptPath) -ceq 'update.ps1' -and
            $doDefer.Result.Outcome.ToString() -ceq 'Done' -and
            [IO.Path]::GetFileName($doDeferReq.ScriptPath) -ceq 'owner-acts.ps1' -and
            ($doDeferReq.Arguments -contains '-Defer')
        )
        Assert-Case 'quiz answer & owner-action decide: shared shareKey settles both repos; done -> update.ps1, defer -> owner-acts.ps1' $c6Ok

        # ---- Case 7: device-test decide (screenshot validation, non-overwrite save, audit redaction, CLI flags) ----
        $badB64 = $disp.DispatchSignedRemoteAsync((New-SignedReq 'device-test decide' 'phone-1' @{ project = 'alpha'; id = 'ALPHA-106'; decision = 'fail'; 'screenshot-base64' = '%%%not-base64%%%' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $badFmt = $disp.DispatchSignedRemoteAsync((New-SignedReq 'device-test decide' 'phone-1' @{ project = 'alpha'; id = 'ALPHA-106'; decision = 'fail'; 'screenshot-base64' = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('NOT_AN_IMAGE_DATA')) } $devKey $fixedNow)).GetAwaiter().GetResult()
        $badName = $disp.DispatchSignedRemoteAsync((New-SignedReq 'device-test decide' 'phone-1' @{ project = 'alpha'; id = 'ALPHA-106'; decision = 'fail'; 'screenshot-base64' = [Convert]::ToBase64String($pngBytes); 'screenshot-name' = '../evil.png' } $devKey $fixedNow)).GetAwaiter().GetResult()

        $dtFail = $disp.DispatchSignedRemoteAsync((New-SignedReq 'device-test decide' 'phone-1' @{ project = 'alpha'; id = 'ALPHA-106'; decision = 'fail'; note = 'Clipped button'; 'screenshot-base64' = [Convert]::ToBase64String($jpegBytes); 'screenshot-name' = 'screen.png' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $dtFailJson = $dtFail.Result.Data | ConvertFrom-Json
        $savedFailName = [string]$dtFailJson.copiedAttachments[0]
        $dtPass = $disp.DispatchSignedRemoteAsync((New-SignedReq 'device-test decide' 'phone-1' @{ project = 'alpha'; id = 'ALPHA-106'; decision = 'pass'; 'screenshot-base64' = [Convert]::ToBase64String($pngBytes); 'screenshot-name' = 'screen.png' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $dtPassJson = $dtPass.Result.Data | ConvertFrom-Json
        $savedPassName = [string]$dtPassJson.copiedAttachments[0]

        $discoveredNow = [PQShell.Modern.Workbench.TicketAttachmentService]::Discover((Join-Path $alphaRepo 'PLAN\ALPHA-106_android-device-check.md'), '')
        $discNames = @($discoveredNow | ForEach-Object { $_.DisplayName })
        $savedPassBytes = [IO.File]::ReadAllBytes((Join-Path $attDirA6 $savedPassName))

        # Audit log redaction check
        $auditText = [IO.File]::ReadAllText($audit.FilePath)
        $auditClean = (
            -not $auditText.Contains('Add offline note') -and
            -not $auditText.Contains('Out of scope') -and
            -not $auditText.Contains('Verified billing email active') -and
            -not $auditText.Contains('Clipped button') -and
            -not $auditText.Contains([Convert]::ToBase64String($pngBytes))
        )

        # LocalAppCommandHandler accepts new flags cleanly without colliding with --result
        $cli = [PQShell.Modern.RemoteBridge.LocalAppCommandHandler]::new($store, $pairing, $audit, $disp, $cq, [PQShell.Modern.RemoteBridge.TriageTests.StubCallerVerifier]::new())
        $resultOutFile = Join-Path $scratch 'triage-out.json'
        $swOut = [IO.StringWriter]::new(); $swErr = [IO.StringWriter]::new()
        $cliCode = $cli.ExecuteAndWriteAsync([string[]]@('triage', 'list', '--project', 'alpha', '--platform', 'android', '--json', '--result', $resultOutFile), $swOut, $swErr).GetAwaiter().GetResult()
        $cliDoBad = $cli.ExecuteAsync([string[]]@('owner-action', 'decide', '--target', 'alpha:ALPHA-104', '--decision', 'done', '--observed', '')).GetAwaiter().GetResult()

        # Regression guard (CANONR-0945): CreateDefault, MutationApplied event, and desktop/CLI wiring
        $harnessPath = Join-Path $root 'tools\harness'
        $resolvedHarness = [PQShell.Modern.RemoteBridge.RemoteTriageAndReaderService]::ResolveDefaultHarnessRoot($harnessPath)
        $defaultSvc = [PQShell.Modern.RemoteBridge.RemoteTriageAndReaderService]::CreateDefault($pfRoot, $stubData, $harnessPath, $null, $null, $clk)
        $regSrc = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        $shellSrc = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\ModernShellWindow.cs'))
        $cliSrc = [IO.File]::ReadAllText((Join-Path $modernRoot 'RemoteBridge\LocalAppCommandHandler.cs'))
        $iqModSrc = [IO.File]::ReadAllText((Join-Path $modernRoot 'InboxQuiz\InboxQuizPanelModule.cs'))
        $dataSvcSrc = [IO.File]::ReadAllText((Join-Path $modernRoot 'Data\FilePortfolioDataService.cs'))
        $voiceNoProj = $disp.DispatchSignedRemoteAsync((New-SignedReq 'voice task' 'phone-1' @{ text = 'Auto project capture'; packetId = 'pkt-auto-1' } $devKey $fixedNow)).GetAwaiter().GetResult()
        $voiceNoProjJson = $voiceNoProj.Result.Data | ConvertFrom-Json
        $voiceAutoOk = (
            $voiceNoProj.Result.Outcome.ToString() -ceq 'Done' -and
            $stubData.LastDraftProject -ceq 'alpha' -and
            $voiceNoProjJson.project -ceq 'alpha' -and
            $portfolioMutatedCount.Value -ge 8 -and
            $dataSvcSrc.Contains('psi.Environment["SZA_PORTFOLIO_ROOT"] = PortfolioRoot;')
        )
        $wiringOk = (
            $resolvedHarness -ceq ([IO.Path]::GetFullPath($harnessPath)) -and
            $null -ne $defaultSvc -and
            $mutCounter.Count -ge 7 -and
            $voiceAutoOk -and
            $regSrc.Contains('RemoteTriageAndReaderService.CreateDefault') -and $regSrc.Contains('TriageAndReader = triageAndReader') -and $regSrc.Contains('MutationApplied') -and $regSrc.Contains('RefreshAsync') -and
            $shellSrc.Contains('RemoteTriageAndReaderService.CreateDefault') -and $shellSrc.Contains('TriageAndReader = triageAndReader') -and $shellSrc.Contains('MutationApplied') -and $shellSrc.Contains('RefreshAsync') -and
            $cliSrc.Contains('RemoteTriageAndReaderService.CreateDefault') -and $cliSrc.Contains('TriageAndReader =') -and
            $iqModSrc.Contains('public InboxQuizScanner Scanner => _scanner;') -and $iqModSrc.Contains('public InboxQuizDecisionService DecisionService => _decisionService;')
        )

        $c7Ok = (
            $badB64.Result.Outcome.ToString() -ceq 'BadArgument' -and $badB64.Result.Reason -ceq 'invalid-screenshot-base64' -and
            $badFmt.Result.Outcome.ToString() -ceq 'BadArgument' -and $badFmt.Result.Reason -ceq 'invalid-screenshot-format' -and
            $badName.Result.Outcome.ToString() -ceq 'BadArgument' -and $badName.Result.Reason -ceq 'path-traversal-refused' -and
            $dtFail.Result.Outcome.ToString() -ceq 'Done' -and $dtFailJson.targetStatus -ceq 'Partial' -and $savedFailName.EndsWith('.jpg') -and
            $dtPass.Result.Outcome.ToString() -ceq 'Done' -and $savedPassName -cne 'screen.png' -and $savedPassName.EndsWith('screen.png') -and
            ($discNames -contains 'screen.png') -and ($discNames -contains $savedFailName) -and ($discNames -contains $savedPassName) -and
            [Convert]::ToHexString($savedPassBytes) -ceq [Convert]::ToHexString($pngBytes) -and
            $auditClean -and
            $cliCode -eq 0 -and (Test-Path -LiteralPath $resultOutFile) -and
            $cliDoBad.ExitCode -eq 10 -and
            $wiringOk
        )
        Assert-Case 'device-test decide, audit, CLI & wiring: screenshot validation, non-overwriting save, discovery, redaction, --observed & MutationApplied' $c7Ok "b64=$($badB64.Result.Outcome)/$($badB64.Result.Reason) fmt=$($badFmt.Result.Outcome)/$($badFmt.Result.Reason) name=$($badName.Result.Outcome)/$($badName.Result.Reason) fail=$($dtFail.Result.Outcome)/$($dtFail.Result.Reason)/$($dtFailJson.targetStatus)/$savedFailName pass=$($dtPass.Result.Outcome)/$($dtPass.Result.Reason)/$savedPassName disc=$($discNames -join ',') audit=$auditClean cli=$cliCode doBad=$($cliDoBad.ExitCode) wiring=$wiringOk mut=$($mutCounter.Count)"
    } finally {
        $devKey.Dispose()
        $cq.Dispose()
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolio
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}

$secs = [math]::Round($clock.Elapsed.TotalSeconds, 2)
"pqshell-remote-bridge-triage: $($script:cases) case(s), $($script:cases - $script:failed) passed, $($script:failed) failed, $secs s"
if ($script:failed) { exit 1 }
exit 0
