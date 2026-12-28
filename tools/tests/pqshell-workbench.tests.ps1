#requires -Version 7.0
<#
.SYNOPSIS
    Pure-.NET contract and behavioral checks for the PQShell.Modern Ticket Workbench document model,
    BOM/EOL-preserving atomic persistence, conflict guard, status-edit guard, and plain-text editor
    controller (CANONR-0995), plus the ticket attachment gallery model: discovery, non-destructive
    intake, clipboard rules, and audio playback state machine (CANONR-0996).
.DESCRIPTION
    Compiles the pure-.NET Workbench slice (plus its minimal Data/State/Surfaces dependencies) once
    into a throwaway DLL and exercises it against scratch ticket repositories. Cases:
      1  TicketWorkbenchDocument and TicketHeaderMetadata: non-locking read while another writer holds
         FileShare.ReadWrite | FileShare.Delete; parses title, slug, status, priority from ledger,
         complexity grade/raw, created date + deterministic age, formerIds, and release package from
         RELEASE_QUEUE.md and ledger fallback
      2  Archived read-only detection: PLAN/DONE/ path, custom .sza-profile.json specArchiveDir, and
         Archived ledger/header status all set IsReadOnly = true with a clear reason and block edits/saves
      3  Exact UTF-8 BOM and line-ending round-trip preservation: all 4 combinations (no-BOM/BOM x LF/CRLF)
         keep identical SHA-256 on unchanged save, preserve original BOM/EOL on edited save, and leave
         zero stray .tmp files
      4  Concurrent robot-edit conflict refusal and all 4 resolution paths: InspectDiff (via
         CodeDiffSurfaceController), SaveBackupCopy (sibling .conflict-<timestamp>.md with -2 collision
         suffix), ReloadFromDisk, and OverwriteDeliberately (still enforcing read-only and status guards)
      5  Safe status boundary: TicketStatusEditGuard blocks modified/removed/added header **Status:**,
         ignores **Status:** inside body sections and fenced code blocks, RevertStatusHeaderLine restores
         only the header line, and TicketCatalogStatusAction delegates update.ps1 through
         IPortfolioDataService.UpdateTicketStatusAsync (plus missing-repo/status validation)
      6  TicketEditorController: Undo/Redo history stack and dirty round-trip, Preview/Split/Edit mode
         toggling with read-only Preview default, and incremental Find/FindNext/FindPrevious with match
         count and 1-based line/column accuracy
      7  Static hygiene guards over Workbench/*.cs (zero network/socket APIs, zero raw hex color strings,
         zero WPF/Sza.UiKit imports, zero product literals) with provable-failable negative self-checks
      8  TicketAttachmentService: folder + Markdown-link discovery, kinds, sizes, Missing placeholders
      9  TicketAttachmentIntakeService: byte-for-byte non-overwriting copy, link helper, read-only guard
     10  Clipboard intake rules: timestamped PNG, file-drop list wins, invalid data refused
     11  TicketAudioPlayerController: state transitions, seek clamp, fallback notices, default player
     12  WPF-side static guards over the gallery control and MediaPlayer backend
     24  TicketWorkbenchTabManager: repo:id deduplication, multi-tab state, badges, and spec resolver
     25  Dirty-close guard: clean close, fail-closed null prompt, Cancel, SaveAndClose, conflict/status-lock block, Discard
     26  Tear-off and re-dock state continuity: same editor instance, undo/redo/find/viewMode, bounds persistence
     27  Archived read-only UI state and TicketWorkbenchStatusBadge WCAG AA role/label coverage
     28  ModernUiStateStore Workbench preferences round-trip, clamping, and legacy state backward compatibility
     29  WPF-side W2/W3/W8 static guards, glyph coverage, and wiring checks for TicketWorkbenchView/Module and PqKitHost
     30  TicketWorkbenchTerminalRouter + DefaultTerminalReferenceRouter end-to-end (ProjectKey, WorkingDirectory, cross-repo & formerIds, unknown)
     31  DependencyGraphController wired directly to TicketWorkbenchTabManager opener and Pin/Hold/Release/RunNow actions
     32  Shell, panel modules, TerminalDeck, glyphs, Coordinator RunNow, and F1 context-help wiring + house-style guards
     33  CANONR-0933 Section 6.1-6.4 end-to-end proof assertions
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modernRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern'
$workbenchRoot = Join-Path $modernRoot 'Workbench'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()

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

function Remove-CsComments([string]$Source) {
    $noBlock = [regex]::Replace($Source, '(?s)/\*.*?\*/', { param($m) $m.Value -replace '[^\r\n]', ' ' })
    return [regex]::Replace($noBlock, '(?m)//[^\r\n]*$', '')
}

function Find-NetworkApiHits([string]$Source) {
    $code = Remove-CsComments $Source
    $pattern = 'System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bNetworkStream\b|\bHttpClient\b'
    return @([regex]::Matches($code, $pattern) | ForEach-Object { $_.Value })
}

function Find-RawHexColorHits([string]$Source) {
    $code = Remove-CsComments $Source
    return @([regex]::Matches($code, '"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"') | ForEach-Object { $_.Value })
}

function Find-WpfOrUiKitHits([string]$Source) {
    $code = Remove-CsComments $Source
    return @([regex]::Matches($code, 'using\s+(?:System\.Windows|Sza\.UiKit)\b') | ForEach-Object { $_.Value })
}

function Find-ProductLiteralHits([string]$Source) {
    $code = Remove-CsComments $Source
    $pattern = '\bFMS_|\bFastMediaSorter\b|\bserzhyale\b|\bTimber\.|\bapp_v2\b|settings\.gradle'
    return @([regex]::Matches($code, $pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase) | ForEach-Object { $_.Value })
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-workbench-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

try {
    $pureSourceRels = @(
        'State\ModernUiState.cs',
        'Data\PortfolioModels.cs',
        'Data\IPortfolioDataService.cs',
        'Data\FilePortfolioDataService.cs',
        'Surfaces\IRichSurfaceHost.cs',
        'Surfaces\CodeDiffModel.cs',
        'Terminal\ITerminalReferenceRouter.cs',
        'Workbench\TicketWorkbenchDocument.cs',
        'Workbench\TicketStatusEditGuard.cs',
        'Workbench\TicketFilePersistenceService.cs',
        'Workbench\TicketEditorController.cs',
        'Workbench\TicketWorkbenchTabManager.cs',
        'Workbench\TicketWorkbenchTerminalRouter.cs',
        'Workbench\TicketAttachmentService.cs',
        'Workbench\TicketAttachmentIntakeService.cs',
        'Workbench\TicketAudioPlayerController.cs',
        'Workbench\TicketTimelineService.cs',
        'Workbench\TicketActionStripController.cs',
        'Workbench\DependencyGraphModels.cs',
        'Workbench\DependencyGraphService.cs',
        'Workbench\DependencyGraphLayoutEngine.cs',
        'Workbench\DependencyGraphController.cs'
    )
    $compileDir = Join-Path $scratch 'pure-cs'
    $null = [IO.Directory]::CreateDirectory($compileDir)
    $tempCsFiles = New-Object 'System.Collections.Generic.List[string]'
    foreach ($rel in $pureSourceRels) {
        $srcPath = Join-Path $modernRoot $rel
        Assert-That (Test-Path -LiteralPath $srcPath -PathType Leaf) "Missing pure C# source: $rel"
        $destPath = Join-Path $compileDir ([IO.Path]::GetFileName($rel))
        [IO.File]::WriteAllText($destPath, "#nullable enable`n" + [IO.File]::ReadAllText($srcPath))
        $tempCsFiles.Add($destPath)
    }

    # Test-only fake playback engine, compiled into the same throwaway assembly as the pure Workbench slice.
    $fakeBackendSource = @'
#nullable enable
using System;
namespace PQShell.Modern.Workbench.Tests
{
    public sealed class FakeAudioBackend : IAudioPlaybackBackend
    {
        public event EventHandler? MediaOpened;
        public event EventHandler? MediaEnded;
        public event EventHandler<AudioPlaybackFailedEventArgs>? MediaFailed;
        public TimeSpan Position { get; set; }
        public TimeSpan? Duration { get; set; } = TimeSpan.FromSeconds(90);
        public string? Opened;
        public int OpenCalls, PlayCalls, PauseCalls, StopCalls, CloseCalls;
        public bool ThrowOnOpen, Disposed;
        public void Open(string path)
        {
            OpenCalls++;
            if (ThrowOnOpen) throw new InvalidOperationException("codec missing");
            Opened = path;
            Position = TimeSpan.Zero;
            MediaOpened?.Invoke(this, EventArgs.Empty);
        }
        public void Play() { PlayCalls++; }
        public void Pause() { PauseCalls++; }
        public void Stop() { StopCalls++; Position = TimeSpan.Zero; }
        public void Seek(TimeSpan position) { Position = position; }
        public void Close() { CloseCalls++; }
        public void Dispose() { Disposed = true; }
        public void RaiseEnded() { MediaEnded?.Invoke(this, EventArgs.Empty); }
        public void RaiseFailed(string message) { MediaFailed?.Invoke(this, new AudioPlaybackFailedEventArgs(message)); }
    }
}
'@
    $fakePath = Join-Path $compileDir 'FakeAudioBackend.cs'
    [IO.File]::WriteAllText($fakePath, $fakeBackendSource)
    $tempCsFiles.Add($fakePath)

    # Test-only seams for the action strip (queue, shell, selective launcher, voice provider).
    $fakeStripSource = @'
#nullable enable
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
namespace PQShell.Modern.Workbench.Tests
{
    public sealed class FakeQueueActions : ITicketQueueActions
    {
        public readonly List<string> Calls = new List<string>();
        public int ExitCode;
        private PortfolioCliResult Result() => new PortfolioCliResult { ExitCode = ExitCode, Output = "fake" };
        public Task<PortfolioCliResult> PinAsync(string repoKey, string ticketId, bool pin, CancellationToken ct) { Calls.Add((pin ? "pin " : "unpin ") + repoKey + ":" + ticketId); return Task.FromResult(Result()); }
        public Task<PortfolioCliResult> HoldAsync(string target, bool hold, CancellationToken ct) { Calls.Add((hold ? "hold " : "release ") + target); return Task.FromResult(Result()); }
        public Task<PortfolioCliResult> RunNowAsync(string target, CancellationToken ct) { Calls.Add("run " + target); return Task.FromResult(Result()); }
    }
    public sealed class FakeShell : ITicketShellServices
    {
        public string? Folder; public string? Copied;
        public bool OpenFolder(string path) { Folder = path; return true; }
        public bool CopyText(string text) { Copied = text; return true; }
    }
    public sealed class FakeLauncher : ISelectiveSessionLauncher
    {
        public SelectiveSessionRequest? Last;
        public Task<SelectiveSessionLaunchResult> LaunchAsync(SelectiveSessionRequest request, CancellationToken ct) { Last = request; return Task.FromResult(new SelectiveSessionLaunchResult { Launched = true, Message = "launched" }); }
    }
    public sealed class FakeVoice : ITicketVoiceNoteProvider
    {
        public int Calls;
        public Task<TicketVoiceNoteResult> RecordAsync(TicketVoiceNoteRequest request, CancellationToken ct) { Calls++; return Task.FromResult(new TicketVoiceNoteResult { Saved = true, Message = "saved" }); }
    }
    public sealed class FakeWorkbenchOpener : ITicketWorkbenchOpener
    {
        public readonly List<string> Opened = new List<string>();
        public bool ReturnValue = true;
        public bool OpenTicket(string repoKey, string ticketId, string? specPath = null)
        {
            Opened.Add(repoKey + ":" + ticketId + (string.IsNullOrEmpty(specPath) ? "" : "|" + specPath));
            return ReturnValue;
        }
    }
    public sealed class FakeClosePrompt : ITicketWorkbenchClosePrompt
    {
        public readonly List<TicketWorkbenchClosePromptRequest> Requests = new List<TicketWorkbenchClosePromptRequest>();
        public TicketWorkbenchUnsavedCloseChoice Choice = TicketWorkbenchUnsavedCloseChoice.Cancel;
        public Task<TicketWorkbenchUnsavedCloseChoice> ConfirmUnsavedCloseAsync(TicketWorkbenchClosePromptRequest request, CancellationToken ct = default)
        {
            Requests.Add(request);
            return Task.FromResult(Choice);
        }
    }
    public sealed class TabManagerWorkbenchOpener : ITicketWorkbenchOpener
    {
        private readonly TicketWorkbenchTabManager _tabs;
        private readonly string _portfolioRoot;
        public TabManagerWorkbenchOpener(TicketWorkbenchTabManager tabs, string portfolioRoot)
        {
            _tabs = tabs;
            _portfolioRoot = portfolioRoot;
        }
        public bool OpenTicket(string repoKey, string ticketId, string? specPath = null)
        {
            string resolved = specPath ?? "";
            string repoRoot = "";
            if (string.IsNullOrWhiteSpace(resolved) && !TicketWorkbenchSpecResolver.TryResolveSpecPath(_portfolioRoot, repoKey, ticketId, out resolved, out repoRoot))
            {
                return false;
            }
            _ = _tabs.OpenOrFocusFromPath(resolved, repoKey, string.IsNullOrWhiteSpace(repoRoot) ? null : repoRoot, ticketId);
            return true;
        }
    }
    public sealed class RecordingShellFileOpener : PQShell.Modern.Terminal.ISafeShellFileOpener
    {
        public readonly List<string> OpenedPaths = new List<string>();
        public bool TryOpenFile(string fullPath, int? lineNumber, int? columnNumber, out string? error)
        {
            OpenedPaths.Add(fullPath);
            error = null;
            return true;
        }
    }
}
'@
    $fakeStripPath = Join-Path $compileDir 'FakeStripSeams.cs'
    [IO.File]::WriteAllText($fakeStripPath, $fakeStripSource)
    $tempCsFiles.Add($fakeStripPath)

    $savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
    $env:PQSHELL_FILEDO_DISABLE = '1'
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $repoRoot -ScratchDir $scratch
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $repoRoot
    $tempCsFiles.Add($feSupport.BridgeSourcePath)

    $refDlls = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')) + @($feSupport.AssemblyPath, $atomicSupport.AssemblyPath)
    $typeSuffix = [guid]::NewGuid().ToString('N').Substring(0, 6)
    $dllPath = Join-Path $compileDir "pqworkbench-pure-$typeSuffix.dll"
    $pureCompiled = $false
    $compileErr = ''
    try {
        if (-not ('PQShell.Modern.Workbench.TicketWorkbenchDocumentReader' -as [type])) {
            Add-Type -Path $tempCsFiles.ToArray() -ReferencedAssemblies $refDlls -IgnoreWarnings -OutputAssembly $dllPath -ErrorAction Stop
            $null = [System.Reflection.Assembly]::LoadFrom($dllPath)
        }
        $pureCompiled = $true
    }
    catch {
        $compileErr = $_.Exception.Message
    }

    $utf8NoBom = [Text.UTF8Encoding]::new($false)
    $utf8Bom = [Text.UTF8Encoding]::new($true)

    function Write-RepoFixture([string]$Name, [string]$ArchiveDir = 'PLAN/archive') {
        $root = Join-Path $scratch $Name
        $planDir = Join-Path $root 'PLAN'
        $null = [IO.Directory]::CreateDirectory($planDir)
        $null = [IO.Directory]::CreateDirectory((Join-Path $planDir 'DONE'))
        $customArch = Join-Path $root ($ArchiveDir.Replace('/', '\'))
        $null = [IO.Directory]::CreateDirectory($customArch)
        $profile = "{`"version`":`"1`",`"paths`":{`"specsDir`":`"PLAN`",`"specArchiveDir`":`"$ArchiveDir`",`"journal`":`"PLAN/spec-catalog.jsonl`",`"releaseQueue`":`"PLAN/RELEASE_QUEUE.md`"}}"
        [IO.File]::WriteAllText((Join-Path $root '.sza-profile.json'), $profile, $utf8NoBom)
        return $root
    }

    Run-Case '1. TicketWorkbenchDocument non-locking read and header/ledger/queue metadata parsing' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $repo = Write-RepoFixture 'repo-meta'
        $specPath = Join-Path $repo 'PLAN\DEMO-0042_sample-ticket.md'
        $specText = "# DEMO-0042_sample-ticket`n`n**Status:** Approved`n**Complexity:** 35 - safe editor foundation`n**Created:** 2026-12-20`n`n## 1. Problem`n`nBody text.`n"
        [IO.File]::WriteAllText($specPath, $specText, $utf8NoBom)

        $ledgerPath = Join-Path $repo 'PLAN\spec-catalog.jsonl'
        $ledgerRow = '{"id":"DEMO-0042","name":"sample-ticket","title":"Sample workbench title","status":"Approved","priority":25,"created":"2026-12-20","formerIds":["D0042"],"file":"PLAN/DEMO-0042_sample-ticket.md"}' + "`n"
        $ledgerRow2 = '{"id":"DEMO-0043","name":"ledger-pkg-ticket","title":"Ledger pkg","status":"Draft","priority":40,"created":"2026-12-25","package":"108","file":"PLAN/DEMO-0043_ledger-pkg-ticket.md"}' + "`n"
        [IO.File]::WriteAllText($ledgerPath, ($ledgerRow + $ledgerRow2), $utf8NoBom)

        $queuePath = Join-Path $repo 'PLAN\RELEASE_QUEUE.md'
        $queueText = "# Release Queue`n107`nDEMO-0042_sample-ticket 26-12-20 10:00 Approved`n--`nDEMO-0099_other 26-12-20 10:00 Draft`n"
        [IO.File]::WriteAllText($queuePath, $queueText, $utf8NoBom)

        $refDate = [DateOnly]::new(2026, 12, 25)
        $lockStream = [IO.FileStream]::new($specPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $doc = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($specPath, 'demo', $null, $null, $refDate)
        }
        finally {
            $lockStream.Dispose()
        }

        $m = $doc.Metadata
        Assert-That ($m.RepoKey -eq 'demo' -and $m.TicketId -eq 'DEMO-0042' -and $m.Target -eq 'demo:DEMO-0042') "Unexpected target: $($m.Target)"
        Assert-That ($m.Slug -eq 'sample-ticket' -and $m.Title -eq 'Sample workbench title') "Unexpected slug/title: $($m.Slug) / $($m.Title)"
        Assert-That ($m.Status -eq 'Approved' -and $m.LedgerStatus -eq 'Approved') "Unexpected status: $($m.Status) / $($m.LedgerStatus)"
        Assert-That ($m.Priority -eq 25) "Expected priority 25, got $($m.Priority)"
        Assert-That ($m.ComplexityGrade -eq 35 -and $m.ComplexityRaw -eq '35 - safe editor foundation') "Unexpected complexity: $($m.ComplexityGrade) / $($m.ComplexityRaw)"
        Assert-That ($m.CreatedDate -eq [DateOnly]::new(2026, 12, 20) -and $m.AgeDays -eq 5 -and $m.AgeDisplay -eq '5d') "Unexpected age: $($m.AgeDays) / $($m.AgeDisplay)"
        Assert-That ($m.ReleasePackage -eq '107') "Expected release package 107 from RELEASE_QUEUE.md, got '$($m.ReleasePackage)'"
        Assert-That ($m.FormerIds.Count -eq 1 -and $m.FormerIds[0] -eq 'D0042') 'Expected formerIds D0042'
        Assert-That (-not $m.IsArchived -and -not $m.IsReadOnly) 'Active ticket must not be read-only'

        # Ledger package fallback + age == today
        $specPath2 = Join-Path $repo 'PLAN\DEMO-0043_ledger-pkg-ticket.md'
        [IO.File]::WriteAllText($specPath2, "# DEMO-0043`n`n**Status:** Draft`n**Created:** 2026-12-25`n", $utf8NoBom)
        $doc2 = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($specPath2, 'demo', $repo, $null, $refDate)
        Assert-That ($doc2.Metadata.ReleasePackage -eq '108') "Expected ledger package fallback 108, got '$($doc2.Metadata.ReleasePackage)'"
        Assert-That ($doc2.Metadata.AgeDays -eq 0 -and $doc2.Metadata.AgeDisplay -eq 'today') "Expected ageDisplay 'today', got '$($doc2.Metadata.AgeDisplay)'"
    }

    Run-Case '2. Archived read-only detection (DONE, custom specArchiveDir, Archived status)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $repo = Write-RepoFixture 'repo-arch' 'PLAN/custom-archive'
        $svc = [PQShell.Modern.Workbench.TicketFilePersistenceService]::new()
        $ctrl = [PQShell.Modern.Workbench.TicketEditorController]::new()

        # Trigger 1: PLAN/DONE/
        $donePath = Join-Path $repo 'PLAN\DONE\ARCH-0001_done.md'
        [IO.File]::WriteAllText($donePath, "# ARCH-0001`n`n**Status:** Verified`n", $utf8NoBom)
        $doneDoc = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($donePath, 'arch', $repo)
        Assert-That ($doneDoc.Metadata.IsArchived -and $doneDoc.Metadata.IsReadOnly -and $doneDoc.Metadata.ReadOnlyReason -match 'DONE') 'DONE ticket must be archived read-only'
        $save1 = $svc.Save($doneDoc, "# ARCH-0001`n`n**Status:** Verified`nEdited`n")
        Assert-That ($save1.Outcome -eq [PQShell.Modern.Workbench.TicketSaveOutcome]::BlockedReadOnly) 'Persistence must refuse saving DONE ticket'

        # Trigger 2: custom specArchiveDir in .sza-profile.json
        $customPath = Join-Path $repo 'PLAN\custom-archive\ARCH-0002_custom.md'
        [IO.File]::WriteAllText($customPath, "# ARCH-0002`n`n**Status:** Implemented`n", $utf8NoBom)
        $customDoc = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($customPath, 'arch', $repo)
        Assert-That ($customDoc.Metadata.IsArchived -and $customDoc.Metadata.IsReadOnly -and $customDoc.Metadata.ReadOnlyReason -match 'custom-archive') 'Custom archive ticket must be read-only'

        # Trigger 3: Archived ledger status while sitting in active PLAN/
        $ledgerPath = Join-Path $repo 'PLAN\spec-catalog.jsonl'
        [IO.File]::WriteAllText($ledgerPath, '{"id":"ARCH-0003","name":"status-arch","status":"Archived","file":"PLAN/ARCH-0003_status-arch.md"}' + "`n", $utf8NoBom)
        $archStatusPath = Join-Path $repo 'PLAN\ARCH-0003_status-arch.md'
        [IO.File]::WriteAllText($archStatusPath, "# ARCH-0003`n`n**Status:** Draft`n", $utf8NoBom)
        $archStatusDoc = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($archStatusPath, 'arch', $repo)
        Assert-That ($archStatusDoc.Metadata.IsArchived -and $archStatusDoc.Metadata.IsReadOnly -and $archStatusDoc.Metadata.ReadOnlyReason -match 'Archived') 'Ledger Archived ticket must be read-only'

        $ctrl.LoadDocument($archStatusDoc)
        Assert-That ($ctrl.ViewMode -eq [PQShell.Modern.Workbench.TicketWorkbenchViewMode]::Preview) 'Read-only ticket should default to Preview view mode'
        Assert-That (-not $ctrl.ApplyEdit("# ARCH-0003`n`nChanged`n")) 'Editor controller must block edits on read-only ticket'
    }

    Run-Case '3. Exact UTF-8 BOM and CRLF/LF round-trip preservation with atomic writes' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $repo = Write-RepoFixture 'repo-bom'
        $svc = [PQShell.Modern.Workbench.TicketFilePersistenceService]::new()

        $combos = @(
            @{ Name = 'nobom-lf';   Bom = $false; Eol = "`n";   Style = [PQShell.Modern.Workbench.TicketLineEndingStyle]::Lf },
            @{ Name = 'nobom-crlf'; Bom = $false; Eol = "`r`n"; Style = [PQShell.Modern.Workbench.TicketLineEndingStyle]::CrLf },
            @{ Name = 'bom-lf';     Bom = $true;  Eol = "`n";   Style = [PQShell.Modern.Workbench.TicketLineEndingStyle]::Lf },
            @{ Name = 'bom-crlf';   Bom = $true;  Eol = "`r`n"; Style = [PQShell.Modern.Workbench.TicketLineEndingStyle]::CrLf }
        )

        foreach ($c in $combos) {
            $path = Join-Path $repo "PLAN\EOL-0001_$($c.Name).md"
            $body = "# EOL-0001$($c.Eol)$($c.Eol)**Status:** Draft$($c.Eol)$($c.Eol)## 1. Problem$($c.Eol)$($c.Eol)Line one.$($c.Eol)"
            $enc = if ($c.Bom) { $utf8Bom } else { $utf8NoBom }
            $origBytes = $enc.GetPreamble() + $enc.GetBytes($body)
            [IO.File]::WriteAllBytes($path, $origBytes)

            $doc = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($path, 'eol', $repo)
            Assert-That ($doc.Fingerprint.HasUtf8Bom -eq $c.Bom) "$($c.Name): BOM mismatch"
            Assert-That ($doc.Fingerprint.LineEndingStyle -eq $c.Style) "$($c.Name): EOL mismatch ($($doc.Fingerprint.LineEndingStyle))"

            # Round-trip unchanged content (normalized LF input) must reproduce identical bytes + SHA-256
            $saveSame = $svc.Save($doc, $doc.NormalizedText)
            Assert-That ($saveSame.Success) "$($c.Name): unchanged save failed: $($saveSame.Message)"
            $afterSameBytes = [IO.File]::ReadAllBytes($path)
            Assert-That ([Convert]::ToHexString($afterSameBytes) -eq [Convert]::ToHexString($origBytes)) "$($c.Name): unchanged save altered bytes"
            Assert-That ($saveSame.UpdatedDocument.Fingerprint.Sha256Hex -eq $doc.Fingerprint.Sha256Hex) "$($c.Name): SHA-256 changed on unchanged round-trip"

            # Edit with LF input must preserve original BOM + EOL style
            $edited = $saveSame.UpdatedDocument.NormalizedText + "Line two.`n"
            $saveEdit = $svc.Save($saveSame.UpdatedDocument, $edited)
            Assert-That ($saveEdit.Success) "$($c.Name): edited save failed: $($saveEdit.Message)"
            $afterEditBytes = [IO.File]::ReadAllBytes($path)
            $hasBomAfter = $afterEditBytes.Length -ge 3 -and $afterEditBytes[0] -eq 0xEF -and $afterEditBytes[1] -eq 0xBB -and $afterEditBytes[2] -eq 0xBF
            Assert-That ($hasBomAfter -eq $c.Bom) "$($c.Name): BOM not preserved after edit"
            $afterEditText = [Text.Encoding]::UTF8.GetString($afterEditBytes, $(if ($hasBomAfter) { 3 } else { 0 }), $afterEditBytes.Length - $(if ($hasBomAfter) { 3 } else { 0 }))
            if ($c.Eol -eq "`r`n") {
                Assert-That ($afterEditText.Contains("`r`n") -and ($afterEditText.Replace("`r`n", '') -notmatch "`n")) "$($c.Name): CRLF not preserved after edit"
            }
            else {
                Assert-That (-not $afterEditText.Contains("`r`n") -and $afterEditText.Contains("`n")) "$($c.Name): LF not preserved after edit"
            }
        }

        $leftoverTmp = @(Get-ChildItem -LiteralPath (Join-Path $repo 'PLAN') -Filter '*.tmp' -File)
        Assert-That ($leftoverTmp.Count -eq 0) "Unexpected leftover temp files: $(($leftoverTmp | ForEach-Object { $_.Name }) -join ', ')"
    }

    Run-Case '4. Concurrent robot-edit conflict refusal and all 4 resolution paths' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $repo = Write-RepoFixture 'repo-conflict'
        $path = Join-Path $repo 'PLAN\CONF-0001_race.md'
        $initial = "# CONF-0001`r`n`r`n**Status:** Draft`r`n`r`n## 1. Problem`r`n`r`nOriginal line.`r`n"
        [IO.File]::WriteAllBytes($path, ($utf8Bom.GetPreamble() + $utf8Bom.GetBytes($initial)))

        $svc = [PQShell.Modern.Workbench.TicketFilePersistenceService]::new()
        $ctrl = [PQShell.Modern.Workbench.TicketEditorController]::new()
        $loaded = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($path, 'conf', $repo)
        $ctrl.LoadDocument($loaded)
        Assert-That ($ctrl.ApplyEdit($ctrl.Text + "Owner draft line.`n")) 'ApplyEdit should mark dirty'

        # Simulate background robot updating file on disk after load
        $robotText = "# CONF-0001`r`n`r`n**Status:** Draft`r`n`r`n## 1. Problem`r`n`r`nRobot updated line.`r`n"
        [IO.File]::WriteAllBytes($path, ($utf8Bom.GetPreamble() + $utf8Bom.GetBytes($robotText)))

        $blocked = $ctrl.Save($svc)
        Assert-That ($blocked.Outcome -eq [PQShell.Modern.Workbench.TicketSaveOutcome]::ConflictDetected) "Expected ConflictDetected, got $($blocked.Outcome)"
        Assert-That ($null -ne $ctrl.ActiveConflict -and $ctrl.ActiveConflict.AvailableResolutions.Count -eq 4) 'Expected structured conflict with 4 resolution modes'
        Assert-That ([IO.File]::ReadAllText($path) -match 'Robot updated line\.') 'Conflict refusal must not overwrite robot edit on disk'

        # Resolution 1: InspectDiff via CodeDiffSurfaceController
        $diffRes = $ctrl.ResolveConflict($svc, [PQShell.Modern.Workbench.TicketConflictResolution]::InspectDiff)
        Assert-That ($diffRes.Success -and $null -ne $diffRes.DiffController) 'InspectDiff must return CodeDiffSurfaceController'
        Assert-That ($diffRes.DiffController.AddedCount -ge 1 -and $diffRes.DiffController.RemovedCount -ge 1) 'Conflict diff must show both added and removed lines'
        Assert-That ($null -ne $ctrl.ActiveConflict) 'InspectDiff must keep conflict active'

        # Resolution 2: SaveBackupCopy (plus collision suffix -2)
        $ts = [DateTimeOffset]::new(2026, 12, 25, 14, 30, 0, [TimeSpan]::Zero)
        $bak1 = $ctrl.ResolveConflict($svc, [PQShell.Modern.Workbench.TicketConflictResolution]::SaveBackupCopy, $ts)
        $bak2 = $ctrl.ResolveConflict($svc, [PQShell.Modern.Workbench.TicketConflictResolution]::SaveBackupCopy, $ts)
        Assert-That ($bak1.Success -and $bak1.BackupFilePath -like '*.conflict-20261225-143000.md') "Unexpected backup path 1: $($bak1.BackupFilePath)"
        Assert-That ($bak2.Success -and $bak2.BackupFilePath -like '*.conflict-20261225-143000-2.md') "Unexpected backup path 2: $($bak2.BackupFilePath)"
        Assert-That ((Test-Path -LiteralPath $bak1.BackupFilePath) -and (Test-Path -LiteralPath $bak2.BackupFilePath)) 'Both backup files must exist'
        $bakBytes = [IO.File]::ReadAllBytes($bak1.BackupFilePath)
        Assert-That ($bakBytes.Length -ge 3 -and $bakBytes[0] -eq 0xEF -and $bakBytes[1] -eq 0xBB -and $bakBytes[2] -eq 0xBF) 'Backup copy must preserve original UTF-8 BOM'
        Assert-That ([IO.File]::ReadAllText($path) -match 'Robot updated line\.') 'SaveBackupCopy must leave target file untouched'

        # Resolution 3: ReloadFromDisk
        $reloadRes = $ctrl.ResolveConflict($svc, [PQShell.Modern.Workbench.TicketConflictResolution]::ReloadFromDisk)
        Assert-That ($reloadRes.Success -and -not $ctrl.IsDirty -and $null -eq $ctrl.ActiveConflict -and $ctrl.Text -match 'Robot updated line\.') 'ReloadFromDisk must clear conflict/dirty and load disk text'

        # Resolution 4: OverwriteDeliberately (plus Invariant 9 status guard enforcement)
        Assert-That ($ctrl.ApplyEdit($ctrl.Text.Replace('**Status:** Draft', '**Status:** Verified'))) 'Edit status line'
        $external2 = "# CONF-0001`r`n`r`n**Status:** Draft`r`n`r`n## 1. Problem`r`n`r`nSecond robot update.`r`n"
        [IO.File]::WriteAllBytes($path, ($utf8Bom.GetPreamble() + $utf8Bom.GetBytes($external2)))
        $c2 = $svc.Save($ctrl.Document, $ctrl.Text.Replace('**Status:** Verified', '**Status:** Draft'))
        Assert-That ($c2.Outcome -eq [PQShell.Modern.Workbench.TicketSaveOutcome]::ConflictDetected) 'Expected second conflict'
        $badOverwriteConflict = [PQShell.Modern.Workbench.TicketSaveConflict]@{
            FilePath = $c2.Conflict.FilePath
            LoadedFingerprint = $c2.Conflict.LoadedFingerprint
            CurrentDiskFingerprint = $c2.Conflict.CurrentDiskFingerprint
            DiskText = $c2.Conflict.DiskText
            ProposedText = $ctrl.Text
        }
        $badOverwriteRes = $svc.ResolveConflict($ctrl.Document, $badOverwriteConflict, [PQShell.Modern.Workbench.TicketConflictResolution]::OverwriteDeliberately)
        Assert-That (-not $badOverwriteRes.Success -and $badOverwriteRes.SaveResult.Outcome -eq [PQShell.Modern.Workbench.TicketSaveOutcome]::BlockedStatusEdit) 'OverwriteDeliberately must still enforce status-edit guard (Invariant 9)'

        $goodOverwriteConflict = [PQShell.Modern.Workbench.TicketSaveConflict]@{
            FilePath = $c2.Conflict.FilePath
            LoadedFingerprint = $c2.Conflict.LoadedFingerprint
            CurrentDiskFingerprint = $c2.Conflict.CurrentDiskFingerprint
            DiskText = $c2.Conflict.DiskText
            ProposedText = $c2.Conflict.ProposedText + "Deliberate owner line.`n"
        }
        $goodOverwriteRes = $svc.ResolveConflict($ctrl.Document, $goodOverwriteConflict, [PQShell.Modern.Workbench.TicketConflictResolution]::OverwriteDeliberately)
        Assert-That ($goodOverwriteRes.Success -and ([IO.File]::ReadAllText($path) -match 'Deliberate owner line\.')) 'OverwriteDeliberately with valid content must succeed'
    }

    Run-Case '5. Safe status boundary: TicketStatusEditGuard and catalog update.ps1 delegation' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $orig = "# STAT-0001`n`n**Status:** Approved`n`n## 1. Body`n`nExample:`n``````markdown`n**Status:** Broken`n``````"
        $sameWithBodyEdit = "# STAT-0001`n`n**Status:** Approved`n`n## 1. Body`n`n**Status:** Verified`n``````markdown`n**Status:** Archived`n``````"
        $checkBody = [PQShell.Modern.Workbench.TicketStatusEditGuard]::Inspect($orig, $sameWithBodyEdit)
        Assert-That (-not $checkBody.StatusWasEdited) 'Must ignore **Status:** mentions inside body sections or fenced code blocks'

        $editedStatus = $orig.Replace('**Status:** Approved', '**Status:** Verified')
        $checkMod = [PQShell.Modern.Workbench.TicketStatusEditGuard]::Inspect($orig, $editedStatus)
        Assert-That ($checkMod.StatusWasEdited -and $checkMod.OriginalStatus -eq 'Approved' -and $checkMod.ProposedStatus -eq 'Verified') 'Must detect modified header **Status:**'

        $removedStatus = $orig.Replace("**Status:** Approved`n", '')
        $checkRem = [PQShell.Modern.Workbench.TicketStatusEditGuard]::Inspect($orig, $removedStatus)
        Assert-That ($checkRem.StatusWasEdited -and $checkRem.OriginalStatus -eq 'Approved' -and $checkRem.ProposedStatus -eq '') 'Must detect removed header **Status:**'

        $noHeaderOrig = "# STAT-0002`n`n## 1. Body`n"
        $addedHeaderProp = "# STAT-0002`n**Status:** Implemented`n`n## 1. Body`n"
        $checkAdd = [PQShell.Modern.Workbench.TicketStatusEditGuard]::Inspect($noHeaderOrig, $addedHeaderProp)
        Assert-That ($checkAdd.StatusWasEdited -and $checkAdd.OriginalStatus -eq '' -and $checkAdd.ProposedStatus -eq 'Implemented') 'Must detect added header **Status:**'

        $reverted = [PQShell.Modern.Workbench.TicketStatusEditGuard]::RevertStatusHeaderLine($orig, ($editedStatus + "`nKeep body edit.`n"))
        Assert-That ($reverted -match '\*\*Status:\*\* Approved' -and $reverted -match 'Keep body edit\.') 'RevertStatusHeaderLine must restore only the header status line'

        # Persistence blocks raw status edit
        $repo = Write-RepoFixture 'repo-status'
        $specPath = Join-Path $repo 'PLAN\STAT-0001_guard.md'
        [IO.File]::WriteAllText($specPath, $orig, $utf8NoBom)
        $doc = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($specPath, 'demo', $repo)
        $svc = [PQShell.Modern.Workbench.TicketFilePersistenceService]::new()
        $blocked = $svc.Save($doc, $editedStatus)
        Assert-That ($blocked.Outcome -eq [PQShell.Modern.Workbench.TicketSaveOutcome]::BlockedStatusEdit) 'Save must block raw header status edit'

        # Catalog delegation via IPortfolioDataService.UpdateTicketStatusAsync
        $pfRoot = Join-Path $scratch 'pf-status'
        $null = [IO.Directory]::CreateDirectory($pfRoot)
        $escapedRepo = $repo.Replace('\', '\\')
        [IO.File]::WriteAllText((Join-Path $pfRoot 'repos.json'), "{`"repos`":[{`"key`":`"demo`",`"path`":`"$escapedRepo`",`"enabled`":true}]}", $utf8NoBom)

        $captured = New-Object 'System.Collections.Generic.List[string]'
        $runner = [System.Func[string, System.Collections.Generic.IReadOnlyList[string], System.Threading.CancellationToken, System.Threading.Tasks.Task[PQShell.Modern.Data.PortfolioCliResult]]]{
            param($scriptPath, $argsList, $ct)
            $captured.Add(([IO.Path]::GetFileName($scriptPath) + '|' + ($argsList -join ' ')))
            $r = [PQShell.Modern.Data.PortfolioCliResult]::new()
            $r.ExitCode = 0
            $r.Output = 'updated'
            return [System.Threading.Tasks.Task]::FromResult($r)
        }

        $dataSvc = [PQShell.Modern.Data.FilePortfolioDataService]::new($pfRoot, 'X:\fake\portfolio\pq.ps1', 'X:\fake\portfolio\spec-draft.ps1', $null, $runner)
        Assert-That ($dataSvc.UpdateScriptPath -like '*\spec_catalog\update.ps1') "Unexpected UpdateScriptPath: $($dataSvc.UpdateScriptPath)"

        $action = [PQShell.Modern.Workbench.TicketCatalogStatusAction]::new($dataSvc)
        $badStatus = $action.ChangeStatusAsync($doc, 'NotARealStatus').GetAwaiter().GetResult()
        Assert-That ($badStatus.ExitCode -eq 2 -and $captured.Count -eq 0) 'Invalid status must be rejected before invoking update.ps1'

        $okRes = $action.ChangeStatusAsync($doc, 'in progress', 'Started work').GetAwaiter().GetResult()
        Assert-That ($okRes.Success -and $captured.Count -eq 1) 'Valid status transition must delegate to update.ps1'
        Assert-That ($captured[0] -eq 'update.ps1|-Id STAT-0001 -Status In Progress -StatusNote Started work -ExpectedStatus Approved') "Unexpected update.ps1 call: $($captured[0])"

        # Without custom runner, unknown repo key returns exit code 2
        $realDataSvc = [PQShell.Modern.Data.FilePortfolioDataService]::new($pfRoot)
        $missingRepoRes = $realDataSvc.UpdateTicketStatusAsync('ghost', 'STAT-0001', 'Approved').GetAwaiter().GetResult()
        Assert-That ($missingRepoRes.ExitCode -eq 2 -and $missingRepoRes.ErrorOutput -match 'ghost') 'Missing repository key must return exit code 2'
    }

    Run-Case '6. TicketEditorController Undo/Redo, dirty state, view modes, and incremental Find' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $repo = Write-RepoFixture 'repo-editor'
        $specPath = Join-Path $repo 'PLAN\EDIT-0001_ctrl.md'
        $text = "# EDIT-0001`n`n**Status:** Draft`n`nAlpha beta alpha.`nSecond line ALPHA here.`n"
        [IO.File]::WriteAllText($specPath, $text, $utf8NoBom)

        $doc = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($specPath, 'demo', $repo)
        $ctrl = [PQShell.Modern.Workbench.TicketEditorController]::new(3)
        $events = [ref]0
        $ctrl.add_StateChanged({ $events.Value++ })
        $ctrl.LoadDocument($doc)

        Assert-That (-not $ctrl.IsDirty -and -not $ctrl.CanUndo -and -not $ctrl.CanRedo) 'Freshly loaded document must be clean with empty stacks'
        Assert-That ($ctrl.ViewMode -eq [PQShell.Modern.Workbench.TicketWorkbenchViewMode]::Split) 'Default view mode must be Split'
        Assert-That ($ctrl.CycleViewMode() -eq [PQShell.Modern.Workbench.TicketWorkbenchViewMode]::Edit) 'Split -> Edit'
        Assert-That ($ctrl.CycleViewMode() -eq [PQShell.Modern.Workbench.TicketWorkbenchViewMode]::Preview) 'Edit -> Preview'
        Assert-That ($ctrl.CycleViewMode() -eq [PQShell.Modern.Workbench.TicketWorkbenchViewMode]::Split) 'Preview -> Split'

        # Undo/Redo + dirty round-trip + bounded stack depth (max 3)
        Assert-That ($ctrl.ApplyEdit($ctrl.Text + "edit1`n")) 'edit1 failed'
        Assert-That ($ctrl.IsDirty -and $ctrl.CanUndo -and $ctrl.UndoDepth -eq 1) 'Expected dirty after edit1'
        Assert-That ($ctrl.Undo() -and -not $ctrl.IsDirty -and $ctrl.CanRedo) 'Undo to baseline must clear IsDirty'
        Assert-That ($ctrl.Redo() -and $ctrl.IsDirty -and -not $ctrl.CanRedo) 'Redo must restore edit1 and IsDirty'

        $null = $ctrl.ApplyEdit($ctrl.Text + "edit2`n")
        $null = $ctrl.ApplyEdit($ctrl.Text + "edit3`n")
        $null = $ctrl.ApplyEdit($ctrl.Text + "edit4`n")
        Assert-That ($ctrl.UndoDepth -eq 3) "UndoDepth must cap at MaxHistoryDepth (3), got $($ctrl.UndoDepth)"

        # Incremental Find / FindNext / FindPrevious
        Assert-That ($ctrl.Find('alpha', $false) -eq 3) "Expected 3 case-insensitive hits for 'alpha', got $($ctrl.FindMatchCount)"
        Assert-That ($ctrl.ActiveFindMatchIndex -eq 0 -and $ctrl.ActiveFindMatch.LineNumber -eq 5 -and $ctrl.ActiveFindMatch.ColumnNumber -eq 1) 'Unexpected first hit position'
        $h2 = $ctrl.FindNext()
        Assert-That ($ctrl.ActiveFindMatchIndex -eq 1 -and $h2.LineNumber -eq 5 -and $h2.ColumnNumber -eq 12) 'Unexpected second hit position'
        $h3 = $ctrl.FindNext()
        Assert-That ($ctrl.ActiveFindMatchIndex -eq 2 -and $h3.LineNumber -eq 6 -and $h3.ColumnNumber -eq 13) 'Unexpected third hit position'
        $hWrap = $ctrl.FindNext()
        Assert-That ($ctrl.ActiveFindMatchIndex -eq 0 -and $hWrap.LineNumber -eq 5) 'FindNext must wrap to index 0'
        $hBack = $ctrl.FindPrevious()
        Assert-That ($ctrl.ActiveFindMatchIndex -eq 2 -and $hBack.LineNumber -eq 6) 'FindPrevious must wrap to last hit'

        Assert-That ($ctrl.Find('alpha', $true) -eq 1) 'Expected 1 case-sensitive hit for alpha'
        $ctrl.ClearFind()
        Assert-That ($ctrl.FindMatchCount -eq 0 -and $ctrl.ActiveFindMatchIndex -eq -1) 'ClearFind must reset hits'
        Assert-That ($events.Value -ge 10) 'StateChanged event must fire on controller transitions'
    }

    Run-Case '7. Static hygiene guards over Workbench/*.cs with provable-failable negative self-checks' {
        # Negative self-checks proving each guard catches synthetic violations
        Assert-That (@(Find-NetworkApiHits 'var x = new HttpListener();').Count -gt 0) 'Network guard failed self-check'
        Assert-That (@(Find-RawHexColorHits 'const string c = "#112233";').Count -gt 0) 'Hex color guard failed self-check'
        Assert-That (@(Find-WpfOrUiKitHits 'using System.Windows.Controls;').Count -gt 0) 'WPF import guard failed self-check'
        Assert-That (@(Find-ProductLiteralHits 'var p = "FastMediaSorter";').Count -gt 0) 'Product literal guard failed self-check'

        $files = @(Get-ChildItem -LiteralPath $workbenchRoot -Filter '*.cs' -File | Sort-Object Name)
        Assert-That ($files.Count -ge 4) "Expected at least 4 C# files under Workbench/, found $($files.Count)"

        foreach ($f in $files) {
            $src = [IO.File]::ReadAllText($f.FullName)
            $net = @(Find-NetworkApiHits $src)
            $hex = @(Find-RawHexColorHits $src)
            $wpf = @(Find-WpfOrUiKitHits $src)
            $prod = @(Find-ProductLiteralHits $src)
            Assert-That ($net.Count -eq 0) "$($f.Name): forbidden network/socket API hit(s): $($net -join ', ')"
            Assert-That ($hex.Count -eq 0) "$($f.Name): forbidden raw hex color literal(s): $($hex -join ', ')"
            Assert-That ($wpf.Count -eq 0) "$($f.Name): pure-.NET Workbench file must not import WPF/Sza.UiKit: $($wpf -join ', ')"
            Assert-That ($prod.Count -eq 0) "$($f.Name): forbidden product literal(s): $($prod -join ', ')"
        }
    }

    $pngBytes = [Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==')

    Run-Case '8. TicketAttachmentService: folder + Markdown-link discovery, kinds, Missing placeholders' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $repo = Write-RepoFixture 'repo-att-discover'
        $specPath = Join-Path $repo 'PLAN\ATT-0001_gallery.md'
        $attDir = Join-Path $repo 'PLAN\ATT-0001_gallery\attachments'
        $null = [IO.Directory]::CreateDirectory($attDir)
        [IO.File]::WriteAllBytes((Join-Path $attDir '01__shot.png'), $pngBytes)
        [IO.File]::WriteAllBytes((Join-Path $attDir '02__voice.wav'), [byte[]](1..40))
        [IO.File]::WriteAllText((Join-Path $attDir '03__run log.txt'), 'log line', $utf8NoBom)
        [IO.File]::WriteAllBytes((Join-Path $attDir '04__blob.bin'), [byte[]](1..5))
        [IO.File]::WriteAllText((Join-Path $repo 'PLAN\notes.log'), 'notes', $utf8NoBom)
        $specText = "# ATT-0001`n`n**Status:** Draft`n`n![shot](ATT-0001_gallery/attachments/01__shot.png)`n[voice](ATT-0001_gallery/attachments/02__voice.wav)`n[log](ATT-0001_gallery/attachments/03__run%20log.txt)`n![gone](ATT-0001_gallery/attachments/99__gone.png)`n![up](../outside.png)`n[notes](notes.log)`n[web](https://example.com/x.png)`n[ticket](ATT-0002_other.md)`n[anchor](#section)`n``````markdown`n![fenced](ATT-0001_gallery/attachments/fenced.png)`n``````"
        [IO.File]::WriteAllText($specPath, $specText, $utf8NoBom)

        $doc = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($specPath, 'att', $repo)
        $items = @([PQShell.Modern.Workbench.TicketAttachmentService]::Discover($doc))
        $names = @($items | ForEach-Object { $_.DisplayName })
        Assert-That ($items.Count -eq 7) "Expected 7 items (4 folder + gone + outside + notes), got $($items.Count): $($names -join ', ')"
        Assert-That (@($names | Where-Object { $_ -match 'fenced|x\.png|other|section' }).Count -eq 0) 'Fenced, web, ticket and anchor links must be ignored'
        $K = [PQShell.Modern.Workbench.TicketAttachmentKind]
        $byName = @{}
        foreach ($i in $items) { $byName[$i.DisplayName] = $i }
        Assert-That ($byName['01__shot.png'].Kind -eq $K::Image -and $byName['01__shot.png'].SizeBytes -eq $pngBytes.Length) 'PNG must classify as Image with its real size'
        Assert-That ($byName['01__shot.png'].LastWriteTimeUtc -ne $null -and $byName['01__shot.png'].SizeDisplay -eq "$($pngBytes.Length) B") 'Item must carry a timestamp and size text'
        Assert-That ([int]$byName['01__shot.png'].Source -eq 3) 'Folder file that is also linked must carry Folder|MarkdownLink'
        Assert-That ($byName['02__voice.wav'].Kind -eq $K::Audio) 'wav must classify as Audio'
        Assert-That ($byName['03__run log.txt'].Kind -eq $K::LogText) 'txt must classify as LogText'
        Assert-That ($byName['04__blob.bin'].Kind -eq $K::Other -and [int]$byName['04__blob.bin'].Source -eq 1) 'Unlinked bin must be Other from the folder only'
        Assert-That ($byName['notes.log'].Kind -eq $K::LogText -and $byName['notes.log'].ResolvedPath -eq (Join-Path $repo 'PLAN\notes.log')) 'Relative log link must resolve beside the spec'
        $gone = $byName['99__gone.png']
        Assert-That ($gone.Kind -eq $K::Missing -and $gone.ExpectedKind -eq $K::Image -and -not $gone.Exists -and $gone.SizeBytes -eq 0) 'Missing target must be an honest Missing placeholder'
        Assert-That ($byName['outside.png'].Kind -eq $K::Missing) 'Link escaping the folder must resolve and be Missing, not throw'

        # No attachments folder and no links: empty list, no throw
        $bare = Join-Path $repo 'PLAN\ATT-0003_bare.md'
        [IO.File]::WriteAllText($bare, "# ATT-0003`n`n**Status:** Draft`n", $utf8NoBom)
        Assert-That (@([PQShell.Modern.Workbench.TicketAttachmentService]::Discover($bare, "# x`n")).Count -eq 0) 'Bare ticket must yield zero items'
    }

    Run-Case '9. TicketAttachmentIntakeService: byte-for-byte non-overwriting copy, link helper, read-only guard' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $repo = Write-RepoFixture 'repo-att-intake'
        $specPath = Join-Path $repo 'PLAN\ATT-0010_intake.md'
        [IO.File]::WriteAllText($specPath, "# ATT-0010`n`n**Status:** Draft`n", $utf8NoBom)
        $attDir = Join-Path $repo 'PLAN\ATT-0010_intake\attachments'
        $null = [IO.Directory]::CreateDirectory($attDir)
        $sentinel = Join-Path $attDir '01__a.txt'
        [IO.File]::WriteAllText($sentinel, 'do not touch', $utf8NoBom)
        $sentinelHash = (Get-FileHash -LiteralPath $sentinel -Algorithm SHA256).Hash

        $srcDir1 = Join-Path $scratch 'src1'; $srcDir2 = Join-Path $scratch 'src2'
        $null = [IO.Directory]::CreateDirectory($srcDir1); $null = [IO.Directory]::CreateDirectory($srcDir2)
        $rnd = [byte[]]::new(2048); [Random]::new(7).NextBytes($rnd)
        [IO.File]::WriteAllBytes((Join-Path $srcDir1 'a.txt'), $rnd)
        [IO.File]::WriteAllBytes((Join-Path $srcDir2 'a.txt'), $rnd[0..99])
        [IO.File]::WriteAllBytes((Join-Path $srcDir1 'my file.png'), $pngBytes)

        $doc = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($specPath, 'att', $repo)
        $svc = [PQShell.Modern.Workbench.TicketAttachmentIntakeService]::new()
        $O = [PQShell.Modern.Workbench.TicketAttachmentIntakeOutcome]
        $res = $svc.ImportFiles($doc, [string[]]@((Join-Path $srcDir1 'a.txt'), (Join-Path $srcDir2 'a.txt'), (Join-Path $srcDir1 'my file.png')))
        Assert-That ($res.Outcome -eq $O::Imported -and $res.Items.Count -eq 3) "Expected Imported x3, got $($res.Outcome): $($res.Message)"
        Assert-That ((Get-FileHash -LiteralPath $sentinel -Algorithm SHA256).Hash -eq $sentinelHash) 'Existing attachment must never be overwritten'
        Assert-That ((Split-Path $res.Items[0].DestinationPath -Leaf) -eq '02__a.txt' -and (Split-Path $res.Items[1].DestinationPath -Leaf) -eq '03__a.txt') 'Collisions must take the next free NN__ prefix'
        Assert-That ([IO.File]::ReadAllBytes($res.Items[0].DestinationPath).Length -eq 2048 -and (Get-FileHash -LiteralPath $res.Items[0].DestinationPath).Hash -eq (Get-FileHash -LiteralPath (Join-Path $srcDir1 'a.txt')).Hash) 'Copy must be byte-for-byte'
        Assert-That ((Test-Path -LiteralPath (Join-Path $srcDir1 'a.txt')) -and (Test-Path -LiteralPath (Join-Path $srcDir2 'a.txt'))) 'Intake must leave the source files in place'

        # A second import of the same file never replaces the first copy
        $again = $svc.ImportFiles($doc, [string[]]@((Join-Path $srcDir1 'a.txt')))
        Assert-That ((Split-Path $again.Items[0].DestinationPath -Leaf) -eq '04__a.txt') 'Re-import must produce a new unique name'

        # Partial: one missing source
        $part = $svc.ImportFiles($doc, [string[]]@((Join-Path $srcDir1 'a.txt'), (Join-Path $srcDir1 'nope.bin')))
        Assert-That ($part.Outcome -eq $O::PartiallyImported -and $part.Success -and $part.MarkdownLinks.Count -eq 1) 'One missing source must give PartiallyImported with one link'
        Assert-That ($svc.ImportFiles($doc, [string[]]@()).Outcome -eq $O::NothingToImport) 'No files must report NothingToImport'

        # Link helper and Markdown insertion
        Assert-That ($res.Items[2].MarkdownLink -eq '![my file.png](ATT-0010_intake/attachments/01__my%20file.png)') "Unexpected image link: $($res.Items[2].MarkdownLink)"
        Assert-That ($res.Items[0].MarkdownLink -eq '[a.txt](ATT-0010_intake/attachments/02__a.txt)') "Unexpected file link: $($res.Items[0].MarkdownLink)"
        $appended = [PQShell.Modern.Workbench.TicketAttachmentIntakeService]::AppendAttachmentLinks("# T`n`nBody.`n", [string[]]@('[x](t/attachments/01__x.txt)'))
        Assert-That ($appended -eq "# T`n`nBody.`n`n**Attachments:**`n- [x](t/attachments/01__x.txt)`n") "Unexpected new Attachments block: $appended"
        $extended = [PQShell.Modern.Workbench.TicketAttachmentIntakeService]::AppendAttachmentLinks("# T`n`n**Attachments:**`n- [a](t/attachments/01__a.txt)`n`nTail.`n", [string[]]@('[b](t/attachments/02__b.txt)'))
        Assert-That ($extended -eq "# T`n`n**Attachments:**`n- [a](t/attachments/01__a.txt)`n- [b](t/attachments/02__b.txt)`n`nTail.`n") "Unexpected extended block: $extended"

        # Read-only (archived) ticket: refused before any write
        $donePath = Join-Path $repo 'PLAN\DONE\ATT-0011_done.md'
        [IO.File]::WriteAllText($donePath, "# ATT-0011`n`n**Status:** Verified`n", $utf8NoBom)
        $doneDoc = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($donePath, 'att', $repo)
        $ro = $svc.ImportFiles($doneDoc, [string[]]@((Join-Path $srcDir1 'a.txt')))
        Assert-That ($ro.Outcome -eq $O::BlockedReadOnly -and $ro.Message -match 'DONE') "Archived ticket must be refused with its reason: $($ro.Message)"
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $repo 'PLAN\DONE\ATT-0011_done'))) 'A refused intake must not create the attachments folder'
    }

    Run-Case '10. Clipboard intake rules: timestamped PNG, file-drop list wins, invalid data refused' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $repo = Write-RepoFixture 'repo-att-clip'
        $specPath = Join-Path $repo 'PLAN\ATT-0020_clip.md'
        [IO.File]::WriteAllText($specPath, "# ATT-0020`n`n**Status:** Draft`n", $utf8NoBom)
        $doc = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($specPath, 'att', $repo)
        $attDir = Join-Path $repo 'PLAN\ATT-0020_clip\attachments'
        $ts = [DateTimeOffset]::new(2026, 12, 25, 14, 30, 0, [TimeSpan]::Zero)
        $clock = [Func[DateTimeOffset]]({ $ts }.GetNewClosure())
        $svc = [PQShell.Modern.Workbench.TicketAttachmentIntakeService]::new($clock)
        $O = [PQShell.Modern.Workbench.TicketAttachmentIntakeOutcome]

        $r1 = $svc.ImportPng($doc, $pngBytes)
        Assert-That ($r1.Outcome -eq $O::Imported -and (Split-Path $r1.Items[0].DestinationPath -Leaf) -eq '01__clipboard-20261225-143000.png') "Unexpected clipboard name: $($r1.Message)"
        Assert-That ([Convert]::ToHexString([IO.File]::ReadAllBytes($r1.Items[0].DestinationPath)) -eq [Convert]::ToHexString($pngBytes)) 'Clipboard PNG must be written byte-for-byte'
        $r2 = $svc.ImportPng($doc, $pngBytes)
        Assert-That ((Split-Path $r2.Items[0].DestinationPath -Leaf) -eq '02__clipboard-20261225-143000.png') 'Same-second paste must not overwrite'

        $before = @(Get-ChildItem -LiteralPath $attDir -File).Count
        Assert-That ($svc.ImportPng($doc, [byte[]](1..20)).Outcome -eq $O::Failed) 'Non-PNG clipboard data must be refused'
        Assert-That ($svc.ImportPng($doc, $null).Outcome -eq $O::NothingToImport) 'Empty clipboard image must report NothingToImport'
        Assert-That (@(Get-ChildItem -LiteralPath $attDir -File).Count -eq $before) 'Refused clipboard data must write nothing'

        # File-drop list wins over the preview bitmap that Explorer also puts on the clipboard
        $src = Join-Path $scratch 'clip-src.txt'
        [IO.File]::WriteAllText($src, 'dropped', $utf8NoBom)
        $rf = $svc.ImportClipboard($doc, $pngBytes, [string[]]@($src))
        Assert-That ($rf.Outcome -eq $O::Imported -and $rf.Items.Count -eq 1 -and (Split-Path $rf.Items[0].DestinationPath -Leaf) -like '*__clip-src.txt') 'File-drop list must win over the clipboard image'
        $rp = $svc.ImportClipboard($doc, $pngBytes, $null)
        Assert-That ($rp.Outcome -eq $O::Imported -and (Split-Path $rp.Items[0].DestinationPath -Leaf) -like '*__clipboard-*.png') 'Bare image must be saved as PNG'
        Assert-That ($svc.ImportClipboard($doc, $null, $null).Outcome -eq $O::NothingToImport) 'Empty clipboard must report NothingToImport'

        $donePath = Join-Path $repo 'PLAN\DONE\ATT-0021_done.md'
        [IO.File]::WriteAllText($donePath, "# ATT-0021`n`n**Status:** Verified`n", $utf8NoBom)
        $doneDoc = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($donePath, 'att', $repo)
        Assert-That ($svc.ImportClipboard($doneDoc, $pngBytes, $null).Outcome -eq $O::BlockedReadOnly) 'Clipboard intake must be blocked on an archived ticket'
    }

    Run-Case '11. TicketAudioPlayerController: transitions, seek clamp, fallback notices, default player' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $wav = Join-Path $scratch 'voice.wav'; [IO.File]::WriteAllBytes($wav, [byte[]](1..64))
        $ogg = Join-Path $scratch 'voice.ogg'; [IO.File]::WriteAllBytes($ogg, [byte[]](1..64))
        $launched = New-Object 'System.Collections.Generic.List[string]'
        $launcher = [Func[string, bool]]({ param($p) $launched.Add($p); $true }.GetNewClosure())

        $fake = [PQShell.Modern.Workbench.Tests.FakeAudioBackend]::new()
        $ctl = [PQShell.Modern.Workbench.TicketAudioPlayerController]::new($fake, $launcher)
        $S = [PQShell.Modern.Workbench.TicketAudioPlaybackState]
        $events = [ref]0
        $ctl.add_StateChanged({ $events.Value++ })
        Assert-That ($ctl.State -eq $S::None -and -not $ctl.CanPlay -and $ctl.TotalDisplay -eq '--:--') 'Fresh controller must be idle'

        $ctl.Load($wav)
        Assert-That ($ctl.State -eq $S::Ready -and $fake.Opened -eq $wav -and $ctl.TotalDisplay -eq '1:30' -and $ctl.ElapsedDisplay -eq '0:00') 'wav must load Ready with 1:30 total'
        Assert-That (-not $ctl.Pause() -and -not $ctl.Stop()) 'Pause/Stop must be refused while Ready'
        Assert-That ($ctl.Play() -and $ctl.State -eq $S::Playing -and $fake.PlayCalls -eq 1) 'Play from Ready'
        Assert-That ($ctl.Pause() -and $ctl.State -eq $S::Paused -and $fake.PauseCalls -eq 1) 'Pause from Playing'
        Assert-That ($ctl.TogglePlayPause() -and $ctl.State -eq $S::Playing) 'Toggle resumes'
        Assert-That ($ctl.Seek([TimeSpan]::FromSeconds(200)) -and $ctl.Position -eq [TimeSpan]::FromSeconds(90) -and $ctl.State -eq $S::Playing) 'Seek past the end clamps to duration and keeps the state'
        Assert-That ($ctl.Seek([TimeSpan]::FromSeconds(-5)) -and $ctl.Position -eq [TimeSpan]::Zero) 'Negative seek clamps to zero'
        Assert-That ($ctl.SeekRelative([TimeSpan]::FromSeconds(65)) -and $ctl.ElapsedDisplay -eq '1:05') 'Relative seek'
        Assert-That ($ctl.Stop() -and $ctl.State -eq $S::Stopped -and $ctl.Position -eq [TimeSpan]::Zero -and $fake.StopCalls -eq 1) 'Stop rewinds'
        Assert-That (-not $ctl.Stop() -and $ctl.CanPlay) 'Stop is refused twice; Play stays available'
        $null = $ctl.Play(); $fake.RaiseEnded()
        Assert-That ($ctl.State -eq $S::Stopped) 'MediaEnded must land in Stopped'

        # Unsupported codec: Fallback notice, no backend open, default player offered
        $opens = $fake.OpenCalls
        $ctl.Load($ogg)
        Assert-That ($ctl.State -eq $S::Fallback -and $ctl.Notice -match 'ogg' -and $fake.OpenCalls -eq $opens -and -not $ctl.CanPlay) 'ogg must fall back without opening the backend'
        Assert-That ($ctl.CanOpenInDefaultPlayer -and $ctl.OpenInDefaultPlayer() -and $launched.Count -eq 1 -and $launched[0] -eq $ogg) 'Fallback must offer the default player'
        Assert-That (-not $ctl.Play()) 'Play must be refused in Fallback'

        # Missing file: Fallback, nothing to launch
        $ctl.Load((Join-Path $scratch 'absent.wav'))
        Assert-That ($ctl.State -eq $S::Fallback -and $ctl.Notice -match 'missing' -and -not $ctl.CanOpenInDefaultPlayer) 'Missing audio file must fall back honestly'

        # Backend that throws on Open and a backend failure event: no crash, Fallback notice
        $fake.ThrowOnOpen = $true
        $ctl.Load($wav)
        Assert-That ($ctl.State -eq $S::Fallback -and $ctl.Notice -match 'codec missing') 'A throwing backend must fall back, not crash'
        $fake.ThrowOnOpen = $false
        $ctl.Load($wav)
        $fake.RaiseFailed('device lost')
        Assert-That ($ctl.State -eq $S::Fallback -and $ctl.Notice -match 'Playback failed: device lost') 'MediaFailed must fall back with the reason'
        $ctl.Load($null)
        Assert-That ($ctl.State -eq $S::None -and $ctl.CurrentPath -eq '') 'Load(null) must reset'

        Assert-That ([PQShell.Modern.Workbench.TicketAudioPlayerController]::FormatTime([TimeSpan]::FromSeconds(3725)) -eq '1:02:05') 'Hour formatting'
        Assert-That ($events.Value -ge 15) "StateChanged must fire on transitions, got $($events.Value)"
        $ctl.Dispose()
        Assert-That $fake.Disposed 'Dispose must release the backend'
    }

    Run-Case '12. WPF-side static guards: gallery control and MediaPlayer backend' {
        $gallery = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\TicketAttachmentGalleryControl.cs'))
        $backend = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\WpfMediaPlayerAudioBackend.cs'))
        foreach ($pair in @(@('gallery', $gallery), @('backend', $backend))) {
            Assert-That (@(Find-RawHexColorHits $pair[1]).Count -eq 0) "$($pair[0]): raw hex color literal"
            Assert-That (@(Find-NetworkApiHits $pair[1]).Count -eq 0) "$($pair[0]): network API use"
            Assert-That (@(Find-ProductLiteralHits $pair[1]).Count -eq 0) "$($pair[0]): product literal"
        }
        foreach ($needle in @('ImagePreviewHost', 'AllowDrop', 'OnDrop', 'GetFileDropList', 'GetImage', 'PngBitmapEncoder', 'TicketAudioPlayerController', 'IRichSurfaceHost', 'RichSurfacePaletteResolver')) {
            Assert-That ($gallery.Contains($needle)) "Gallery control must use $needle"
        }
        Assert-That ($backend.Contains('IAudioPlaybackBackend') -and $backend.Contains('MediaPlayer')) 'Backend must wrap MediaPlayer behind IAudioPlaybackBackend'
        Assert-That (-not [regex]::IsMatch($gallery, '\bnew\s+(?:Button|TextBox|ListBox|Image|Border|Slider)\b')) 'Gallery must not instantiate raw WPF controls (W2)'
        Assert-That (-not [regex]::IsMatch($gallery, 'File\.Delete|Directory\.Delete|FileMode\.Create\b|FileMode\.Truncate')) 'Gallery must never delete or overwrite attachments'
    }

    function New-RunLine([string]$Repo, [string]$Id, [string]$Pass, [string]$Before, [string]$After, [string]$Outcome, [int]$Exit, [double]$Seconds, $Cost, [string]$Finished) {
        $o = [ordered]@{ run = 'R1'; pass = $Pass; repo = $Repo; id = $Id; agent = 'agentx'; model = 'modely'; statusBefore = $Before; statusAfter = $After; outcome = $Outcome; exitCode = $Exit; seconds = $Seconds; finishedAt = $Finished }
        if ($null -ne $Cost) { $o['costUsd'] = $Cost }
        return ($o | ConvertTo-Json -Compress)
    }

    Run-Case '13. TicketTimelineService: runs.jsonl + archives, formerIds, malformed lines, shared read' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $root = Join-Path $scratch 'portfolio-timeline'
        $null = [IO.Directory]::CreateDirectory((Join-Path $root 'runs'))
        $lines = @(
            (New-RunLine 'demo' 'DEMO-0002' 'P.2' 'Approved' 'Approved' 'no-op' 0 30 0.5 '2026-12-02T10:00:00'),
            (New-RunLine 'demo' 'DEMO-0001' 'P.3' 'Draft' 'Draft' 'error' 1 60 $null '2026-12-03T10:00:00'),
            (New-RunLine 'other' 'DEMO-0002' 'P.4' 'Draft' 'Approved' 'ok' 0 10 9 '2026-12-04T10:00:00'),
            'this is not json',
            '{"repo":"demo","id":"DEMO-0002","pass":"P.5"',
            (New-RunLine 'demo' 'OLD-0009' 'P.6' 'Draft' 'Approved' 'ok' 0 90 1.25 '2026-12-01T10:00:00')
        )
        $archived = @(
            (New-RunLine 'demo' 'DEMO-0002' 'P.1' 'Draft' 'Draft' 'idle-stall' 0 5 0.1 '2026-11-30T10:00:00'),
            (New-RunLine 'demo' 'DEMO-0002' 'P.2' 'Approved' 'Approved' 'no-op' 0 30 0.5 '2026-12-02T10:00:00')
        )
        [IO.File]::WriteAllText((Join-Path $root 'runs.jsonl'), (($lines -join "`n") + "`n"), $utf8NoBom)
        [IO.File]::WriteAllText((Join-Path $root 'runs\2026-11.jsonl'), (($archived -join "`n") + "`n"), $utf8NoBom)

        $svc = [PQShell.Modern.Workbench.TicketTimelineService]::new($root)
        # A writer keeps the ledger open with ReadWrite|Delete sharing: the reader must not be blocked.
        $writer = [IO.FileStream]::new((Join-Path $root 'runs.jsonl'), [IO.FileMode]::Open, [IO.FileAccess]::Write, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $entries = @($svc.ReadEntries('demo', 'DEMO-0002', [string[]]@('OLD-0009')))
        }
        finally { $writer.Dispose() }

        $ids = @($entries | ForEach-Object { $_.PassId })
        Assert-That (($ids -join ',') -eq 'P.1,P.6,P.2') "Expected P.1,P.6,P.2 chronologically (formerIds, archive, dedupe, other repo and malformed dropped), got: $($ids -join ',')"
        Assert-That ($entries[1].StatusMove -eq 'Draft -> Approved' -and $entries[1].Advanced -and -not $entries[1].Failed) 'Status move / Advanced mapping wrong'
        Assert-That ($entries[1].Provider -eq 'agentx' -and $entries[1].Model -eq 'modely' -and $entries[1].DurationSeconds -eq 90 -and $entries[1].CostUsd -eq 1.25 -and $entries[1].ExitCode -eq 0) 'Field mapping wrong'

        $none = @($svc.ReadEntries('demo', 'DEMO-0404', $null))
        Assert-That ($none.Count -eq 0) 'Unknown ticket must give no entries'
        $missing = [PQShell.Modern.Workbench.TicketTimelineService]::new((Join-Path $scratch 'no-such-root'))
        Assert-That (@($missing.ReadEntries('demo', 'DEMO-0002', $null)).Count -eq 0) 'Missing portfolio root must give no entries'

        $failed = @($svc.ReadEntries('demo', 'DEMO-0001', $null))
        Assert-That ($failed.Count -eq 1 -and $failed[0].Failed -and -not $failed[0].Advanced -and $null -eq $failed[0].CostUsd) 'error outcome must map to Failed with no cost'
    }

    Run-Case '14. TicketTimelineSummary: totals, thrash and repeated-failure streak, order toggle' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        function New-Entry([string]$Id, [bool]$Advanced, [bool]$Failed, [double]$Sec, $Cost) {
            $e = [PQShell.Modern.Workbench.TicketPassTimelineEntry]::new()
            $e.PassId = $Id; $e.Advanced = $Advanced; $e.Failed = $Failed; $e.DurationSeconds = $Sec; $e.CostUsd = $Cost
            return $e
        }
        $oldest = [PQShell.Modern.Workbench.TicketTimelineOrder]::OldestFirst
        $newest = [PQShell.Modern.Workbench.TicketTimelineOrder]::NewestFirst
        $sum = { param($list, $order) [PQShell.Modern.Workbench.TicketTimelineService]::Summarize([PQShell.Modern.Workbench.TicketPassTimelineEntry[]]$list, $order) }

        $empty = & $sum @() $newest
        Assert-That ($empty.TotalPasses -eq 0 -and -not $empty.HasWarning -and $empty.NonAdvancingStreak -eq 0) 'Empty timeline: no passes, no warning'

        $a = New-Entry 'a' $true $false 10 0.5
        $b = New-Entry 'b' $false $false 20 $null
        $c = New-Entry 'c' $false $true 30 1.5
        $d = New-Entry 'd' $false $true 40 1.0

        $s1 = & $sum @($a, $b) $newest
        Assert-That ($s1.NonAdvancingStreak -eq 1 -and -not $s1.HasWarning) 'A streak of 1 must not warn'

        $s2 = & $sum @($a, $b, $c) $newest
        Assert-That ($s2.NonAdvancingStreak -eq 2 -and $s2.WarningBadge -eq '[THRASH]' -and $s2.WarningText -like '*[THRASH]*') 'Mixed non-advancing streak of 2 must show [THRASH]'
        Assert-That ($s2.TotalPasses -eq 3 -and $s2.TotalDurationSeconds -eq 60 -and $s2.TotalCostUsd -eq 2.0 -and $s2.CostedPasses -eq 2) 'Totals wrong'
        Assert-That (@($s2.Entries)[0].PassId -eq 'c') 'NewestFirst must list the newest pass first'

        $s3 = & $sum @($a, $c, $d) $oldest
        Assert-That ($s3.NonAdvancingStreak -eq 2 -and $s3.FailedInStreak -eq 2 -and $s3.WarningBadge -eq '[REPEAT FAIL]') 'All-failed streak of 2 must show [REPEAT FAIL]'
        Assert-That (@($s3.Entries)[0].PassId -eq 'a') 'OldestFirst must list the oldest pass first'

        $s4 = & $sum @($c, $d, $a) $newest
        Assert-That ($s4.NonAdvancingStreak -eq 0 -and -not $s4.HasWarning) 'A newest advancing pass resets the streak'

        Assert-That ([PQShell.Modern.Workbench.TicketTimelineService]::FormatDuration(3725) -eq '1h 2m') 'Duration format (hours)'
        Assert-That ([PQShell.Modern.Workbench.TicketTimelineService]::FormatDuration(75) -eq '1m 15s') 'Duration format (minutes)'
        Assert-That ([PQShell.Modern.Workbench.TicketTimelineService]::FormatCost($null) -eq '-') 'Missing cost shows a dash'
    }

    Run-Case '15. TicketActionStripController: enablement for active vs archived, voice seam hidden until registered' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $repo = Write-RepoFixture 'repo-strip'
        $activePath = Join-Path $repo 'PLAN\STRIP-0001_active.md'
        [IO.File]::WriteAllText($activePath, "# STRIP-0001`n`n**Status:** Draft`n", $utf8NoBom)
        $donePath = Join-Path $repo 'PLAN\DONE\STRIP-0002_done.md'
        [IO.File]::WriteAllText($donePath, "# STRIP-0002`n`n**Status:** Verified`n", $utf8NoBom)
        $active = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($activePath, 'strip', $repo)
        $done = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($donePath, 'strip', $repo)
        Assert-That ($active.Metadata.Target -eq 'strip:STRIP-0001') "Unexpected target: $($active.Metadata.Target)"

        $queue = [PQShell.Modern.Workbench.Tests.FakeQueueActions]::new()
        $shell = [PQShell.Modern.Workbench.Tests.FakeShell]::new()
        $strip = [PQShell.Modern.Workbench.TicketActionStripController]::new($queue, $shell)
        $labels = { param($c) (@($c.GetActions()) | ForEach-Object { $_.Label }) -join '|' }

        Assert-That (@(@($strip.GetActions()) | Where-Object { $_.MutatesQueue -and $_.Enabled }).Count -eq 0) 'With no ticket loaded every queue action is disabled'
        $strip.SetTicket($active)
        Assert-That ((& $labels $strip) -eq 'Pin|Hold|Run Now|Open Folder|Copy Ticket ID') "No selective launcher and no voice provider: those buttons must be absent, got: $(& $labels $strip)"
        Assert-That (-not (@($strip.GetActions()) | Where-Object { -not $_.Enabled })) 'Active ticket: every shown action enabled'

        $r = $strip.ExecuteAsync([PQShell.Modern.Workbench.TicketActionKind]::Pin).GetAwaiter().GetResult()
        Assert-That ($r.Success -and $queue.Calls[0] -eq 'pin strip:STRIP-0001' -and $strip.IsPinned) 'Pin must delegate and flip the toggle'
        Assert-That ((& $labels $strip) -like 'Unpin|*') 'After Pin the slot must offer Unpin'
        $null = $strip.ExecuteAsync([PQShell.Modern.Workbench.TicketActionKind]::Unpin).GetAwaiter().GetResult()
        $null = $strip.ExecuteAsync([PQShell.Modern.Workbench.TicketActionKind]::Hold).GetAwaiter().GetResult()
        $null = $strip.ExecuteAsync([PQShell.Modern.Workbench.TicketActionKind]::Release).GetAwaiter().GetResult()
        $null = $strip.ExecuteAsync([PQShell.Modern.Workbench.TicketActionKind]::RunNow).GetAwaiter().GetResult()
        Assert-That (($queue.Calls -join ';') -eq 'pin strip:STRIP-0001;unpin strip:STRIP-0001;hold strip:STRIP-0001;release strip:STRIP-0001;run strip:STRIP-0001') "Unexpected queue calls: $($queue.Calls -join ';')"

        $queue.ExitCode = 3
        $bad = $strip.ExecuteAsync([PQShell.Modern.Workbench.TicketActionKind]::Pin).GetAwaiter().GetResult()
        Assert-That (-not $bad.Success -and -not $strip.IsPinned) 'A failed CLI result must not flip the pin toggle'
        $queue.ExitCode = 0

        $copy = $strip.ExecuteAsync([PQShell.Modern.Workbench.TicketActionKind]::CopyTicketId).GetAwaiter().GetResult()
        Assert-That ($copy.Success -and $shell.Copied -eq 'strip:STRIP-0001') 'Copy Ticket ID must copy repo:id'
        $open = $strip.ExecuteAsync([PQShell.Modern.Workbench.TicketActionKind]::OpenFolder).GetAwaiter().GetResult()
        Assert-That ($open.Success -and $shell.Folder -eq (Join-Path $repo 'PLAN')) "Open Folder must open the spec folder, got: $($shell.Folder)"

        # Archived ticket: mutating actions disabled and refused, Copy and Open Folder stay active.
        $queue.Calls.Clear()
        $launcher = [PQShell.Modern.Workbench.Tests.FakeLauncher]::new()
        $voice = [PQShell.Modern.Workbench.Tests.FakeVoice]::new()
        $full = [PQShell.Modern.Workbench.TicketActionStripController]::new($queue, $shell, $launcher, $voice)
        $full.SetTicket($active)
        Assert-That ((& $labels $full) -eq 'Pin|Hold|Run Now|Launch Selective Session|Open Folder|Copy Ticket ID|Dictate Voice Note') "Registered seams must show their buttons, got: $(& $labels $full)"
        $strip.SetSessionLauncher($launcher)
        Assert-That ((& $labels $strip) -like '*|Launch Selective Session|*') "SetSessionLauncher must expose Launch Selective Session, got: $(& $labels $strip)"
        $strip.SetSessionLauncher($null)
        Assert-That ((& $labels $strip) -notlike '*Launch Selective Session*') "SetSessionLauncher(`$null) must hide Launch Selective Session, got: $(& $labels $strip)"
        $sel = $full.ExecuteAsync([PQShell.Modern.Workbench.TicketActionKind]::LaunchSelectiveSession).GetAwaiter().GetResult()
        Assert-That ($sel.Success -and $launcher.Last.Target -eq 'strip:STRIP-0001' -and $launcher.Last.WorkingDirectory -eq $repo) 'Selective launch request wrong'
        $full.SetTicket($done)
        foreach ($item in @($full.GetActions())) {
            $isFree = $item.Kind -in @([PQShell.Modern.Workbench.TicketActionKind]::OpenFolder, [PQShell.Modern.Workbench.TicketActionKind]::CopyTicketId)
            Assert-That ($item.Enabled -eq $isFree) "Archived ticket: '$($item.Label)' enabled=$($item.Enabled), expected $isFree"
            if (-not $isFree) { Assert-That ($item.DisabledReason -match 'Archived') "Disabled reason must explain archive: $($item.DisabledReason)" }
        }
        $refused = $full.ExecuteAsync([PQShell.Modern.Workbench.TicketActionKind]::RunNow).GetAwaiter().GetResult()
        Assert-That (-not $refused.Success -and $queue.Calls.Count -eq 0) 'Archived ticket must refuse Run Now without calling the queue'
        $voiceRefused = $full.ExecuteAsync([PQShell.Modern.Workbench.TicketActionKind]::DictateVoiceNote).GetAwaiter().GetResult()
        Assert-That (-not $voiceRefused.Success -and $voice.Calls -eq 0) 'Archived ticket must not record a voice note'
        $copyArch = $full.ExecuteAsync([PQShell.Modern.Workbench.TicketActionKind]::CopyTicketId).GetAwaiter().GetResult()
        Assert-That ($copyArch.Success -and $shell.Copied -eq 'strip:STRIP-0002') 'Copy must still work on an archived ticket'
    }

    Run-Case '16. WPF-side static guards: timeline pane and action strip bar' {
        $pane = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\TicketTimelinePane.cs'))
        $bar = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\TicketActionStripBar.cs'))
        foreach ($pair in @(@('pane', $pane), @('bar', $bar))) {
            Assert-That (@(Find-RawHexColorHits $pair[1]).Count -eq 0) "$($pair[0]): raw hex color literal"
            Assert-That (@(Find-NetworkApiHits $pair[1]).Count -eq 0) "$($pair[0]): network API use"
            Assert-That (@(Find-ProductLiteralHits $pair[1]).Count -eq 0) "$($pair[0]): product literal"
            Assert-That (-not [regex]::IsMatch($pair[1], '\bColor\.From|\bnew\s+SolidColorBrush|\bBrushes\.|\bnew\s+(?:Button|TextBox|ListBox|ComboBox)\b')) "$($pair[0]): raw color or raw WPF control (W2)"
        }
        foreach ($needle in @('IRichSurfaceHost', 'RichSurfacePaletteResolver', 'TicketTimelineService', '[THRASH]', 'EmptyText', 'WarningInk', 'DangerInk')) {
            Assert-That (($pane + [IO.File]::ReadAllText((Join-Path $workbenchRoot 'TicketTimelineService.cs'))).Contains($needle)) "Timeline pane must use $needle"
        }
        Assert-That ($pane.Contains('No recorded passes yet for this ticket')) 'Pane must carry the empty-state text'
        foreach ($needle in @('KitCommandBar', 'TicketActionStripController', 'DashboardActionCoordinator', 'ExternalTerminalLauncher', 'CanRun', 'DisabledReason')) {
            Assert-That ($bar.Contains($needle)) "Action strip bar must use $needle"
        }
    }

    function Write-GraphRepo([string]$PortfolioRoot, [string]$Key, [string]$Prefix, [object[]]$Rows, [hashtable]$Specs = @{}, [hashtable]$Indexes = @{}, [bool]$Enabled = $true, [bool]$Hold = $false) {
        $repoDir = Join-Path $PortfolioRoot ("repos\" + $Key)
        $planDir = Join-Path $repoDir 'PLAN'
        $null = [IO.Directory]::CreateDirectory($planDir)
        $null = [IO.Directory]::CreateDirectory((Join-Path $planDir 'DONE'))
        $profile = (@{
            version = '1'
            paths = @{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/DONE'; journal = 'PLAN/spec-catalog.jsonl' }
            grammar = @{ ticketIdPattern = "^$Prefix-\d{4}$"; legacyTicketIdPatterns = @('^L\d{4}$') }
        } | ConvertTo-Json -Depth 5 -Compress)
        [IO.File]::WriteAllText((Join-Path $repoDir '.sza-profile.json'), $profile, $utf8NoBom)

        $ledgerLines = New-Object 'System.Collections.Generic.List[string]'
        foreach ($r in $Rows) {
            $ledgerLines.Add(($r | ConvertTo-Json -Depth 5 -Compress))
        }
        [IO.File]::WriteAllText((Join-Path $planDir 'spec-catalog.jsonl'), (($ledgerLines -join "`n") + "`n"), $utf8NoBom)

        foreach ($rel in $Specs.Keys) {
            $target = Join-Path $repoDir ($rel.Replace('/', '\'))
            $dir = Split-Path -Parent $target
            if (-not (Test-Path -LiteralPath $dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
            [IO.File]::WriteAllText($target, [string]$Specs[$rel], $utf8NoBom)
        }
        foreach ($rel in $Indexes.Keys) {
            $target = Join-Path $repoDir ($rel.Replace('/', '\'))
            $dir = Split-Path -Parent $target
            if (-not (Test-Path -LiteralPath $dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
            [IO.File]::WriteAllText($target, [string]$Indexes[$rel], $utf8NoBom)
        }

        return [ordered]@{ key = $Key; path = $repoDir; enabled = $Enabled; hold = $Hold }
    }

    Run-Case '17. DependencyGraphService: cross-project parsing, formerIds, fence ignore, shared read, enrichment' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $pfRoot = Join-Path $scratch 'pf-graph-parse'
        $null = [IO.Directory]::CreateDirectory($pfRoot)

        $rAlpha = Write-GraphRepo $pfRoot 'alpha' 'ALP' @(
            @{ id = 'ALP-0001'; title = 'Alpha root'; status = 'Approved'; formerIds = @('L0001'); file = 'PLAN/ALP-0001_root.md' }
            @{ id = 'ALP-0002'; title = 'Alpha mid'; status = 'BlockByOtherTask'; statusNote = 'Blocker: ALP-0001'; file = 'PLAN/ALP-0002_mid.md' }
            @{ id = 'ALP-0003'; title = 'Alpha dep'; status = 'Draft'; file = 'PLAN/ALP-0003_dep.md' }
        ) @{
            'PLAN/ALP-0001_root.md' = "# ALP-0001`n`n``````markdown`nBlocker: beta:BET-9999`n```````nExample ``Blocker: beta:BET-8888`` ignored.`n"
            'PLAN/ALP-0002_mid.md' = "# ALP-0002`n`n## 10. Blockers`n`nBlocker: L0001`n"
            'PLAN/ALP-0003_dep.md' = "# ALP-0003`n`n**Depends on:**`n- ALP-0002`n"
        }
        $rBeta = Write-GraphRepo $pfRoot 'beta' 'BET' @(
            @{ id = 'BET-0001'; title = 'Beta waits on alpha'; status = 'BlockByOtherTask'; file = 'PLAN/BET-0001_wait.md' }
            @{ id = 'BET-0002'; title = 'Beta uses statusNote'; status = 'Draft'; statusNote = 'Blocker: alpha:L0001'; file = 'PLAN/BET-0002_note.md' }
        ) @{
            'PLAN/BET-0001_wait.md' = "# BET-0001`n`n## 10. Blockers`n`nBlocker: alpha:ALP-0002`n"
            'PLAN/BET-0002_note.md' = "# BET-0002`n`nBody.`n"
        }

        [IO.File]::WriteAllText((Join-Path $pfRoot 'repos.json'), (@{ repos = @($rAlpha, $rBeta) } | ConvertTo-Json -Depth 5 -Compress), $utf8NoBom)
        [IO.File]::WriteAllText((Join-Path $pfRoot 'PORTFOLIO_QUEUE.md'), "1`nalpha:ALP-0001_root # pin`nbeta:BET-0001_wait`n`nhold`nalpha:ALP-0002`n", $utf8NoBom)

        $dryRun = [PQShell.Modern.Data.PortfolioDryRunSnapshot]::new()
        $dryRun.Ok = $true
        $wr = [PQShell.Modern.Data.PortfolioWalkRow]::new()
        $wr.Repo = 'beta'; $wr.Id = 'BET-0001'; $wr.State = 'waiting'; $wr.StateText = 'Waiting on alpha:ALP-0002'; $wr.Pinned = $false
        $dryRun.Rows.Add($wr)
        $enrich = [PQShell.Modern.Workbench.DependencyGraphEnrichment]::new()
        $enrich.DryRun = $dryRun
        $enrich.InboxJson = '{"heldBlockers":[{"pair":"alpha:ALP-0002","why":"queue hold"}]}'

        $svc = [PQShell.Modern.Workbench.DependencyGraphService]::new()
        $ledgerFile = Join-Path $rAlpha.path 'PLAN\spec-catalog.jsonl'
        $writer = [IO.FileStream]::new($ledgerFile, [IO.FileMode]::Open, [IO.FileAccess]::Write, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $snap = $svc.BuildFromPortfolio($pfRoot, $null, $enrich)
        }
        finally {
            $writer.Dispose()
        }

        Assert-That ($snap.Nodes.Count -eq 5) "Expected 5 active chain nodes, got $($snap.Nodes.Count)"
        Assert-That ($snap.Edges.Count -eq 4) "Expected 4 edges (ALP-1->ALP-2, ALP-2->ALP-3, ALP-2->BET-1, ALP-1->BET-2), got $($snap.Edges.Count)"
        $root = $snap.FindNode('alpha:ALP-0001')
        Assert-That ($null -ne $root -and $root.IsPinned) 'ALP-0001 must carry # pin from PORTFOLIO_QUEUE.md'
        $bet1 = $snap.FindNode('beta:BET-0001')
        Assert-That ($null -ne $bet1 -and $bet1.DryRunState -eq 'waiting') 'Dry-run enrichment must populate DryRunState'
        Assert-That ($null -eq $snap.FindNode('beta:BET-9999') -and $null -eq $snap.FindNode('beta:BET-8888')) 'Fenced and backticked Blocker: examples must be ignored'
        Assert-That ($null -ne ($snap.Edges | Where-Object { $_.BlockerKey -eq 'alpha:ALP-0001' -and $_.DependentKey -eq 'beta:BET-0002' -and $_.IsCrossProject })) 'Cross-project statusNote using formerId L0001 must resolve to alpha:ALP-0001'
    }

    Run-Case '18. DependencyGraphService: default exclusion of completed/archived/isolated tickets and mid-plan/published rules' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $svc = [PQShell.Modern.Workbench.DependencyGraphService]::new()
        $repos = [PQShell.Modern.Workbench.DependencyGraphRepoInput[]]@(
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'core' },
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'app' }
        )
        $tickets = [PQShell.Modern.Workbench.DependencyGraphTicketInput[]]@(
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'core'; TicketId = 'COR-0001'; Status = 'Verified'; Title = 'Old done' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'core'; TicketId = 'COR-0002'; Status = 'Archived'; Title = 'Archived' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'core'; TicketId = 'COR-0003'; Status = 'Implemented'; Title = 'Mid-plan'; TacticalPhasesDone = 1; TacticalPhasesTotal = 3 },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'core'; TicketId = 'COR-0004'; Status = 'Implemented'; Title = 'Unpublished'; HasPublishedShipment = $false },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'core'; TicketId = 'COR-0005'; Status = 'Implemented'; Title = 'Published'; HasPublishedShipment = $true },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'app';  TicketId = 'APP-0001'; Status = 'Draft';    Title = 'Isolated open' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'app';  TicketId = 'APP-0002'; Status = 'Draft';    Title = 'Cleared waits'; SpecText = "## 10. Blockers`nBlocker: core:COR-0001, core:COR-0002`n" },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'app';  TicketId = 'APP-0005'; Status = 'Draft';    Title = 'Cleared publish'; SpecText = "## 10. Blockers`nWait until: published`nBlocker: core:COR-0005`n" },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'app';  TicketId = 'APP-0003'; Status = 'BlockByOtherTask'; Title = 'Waits mid-plan'; SpecText = "## 10. Blockers`nBlocker: core:COR-0003`n" },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'app';  TicketId = 'APP-0004'; Status = 'BlockByOtherTask'; Title = 'Waits publish'; SpecText = "## 10. Blockers`nWait until: published`nBlocker: core:COR-0004`n" }
        )

        $snap = $svc.BuildFromInputs($repos, $tickets)
        Assert-That ($snap.ExcludedCompletedCount -eq 3) "Expected 3 excluded completed/archived tickets (COR-1, COR-2, COR-5), got $($snap.ExcludedCompletedCount)"
        Assert-That ($null -eq $snap.FindNode('core:COR-0001') -and $null -eq $snap.FindNode('core:COR-0002') -and $null -eq $snap.FindNode('core:COR-0005')) 'Released/archived tickets must be excluded by default'
        Assert-That ($null -eq $snap.FindNode('app:APP-0001') -and $null -eq $snap.FindNode('app:APP-0002') -and $null -eq $snap.FindNode('app:APP-0005')) 'Isolated open tickets with no active blockers must be excluded by default'
        Assert-That ($null -ne $snap.FindNode('core:COR-0003') -and $null -ne $snap.FindNode('app:APP-0003')) 'Mid-plan Implemented blocker (1/3 done) must stay active'
        Assert-That ($null -ne $snap.FindNode('core:COR-0004') -and $null -ne $snap.FindNode('app:APP-0004')) 'Unpublished Wait-until-published blocker must stay active'

        $searchArch = [PQShell.Modern.Workbench.DependencyGraphFilter]@{ SearchQuery = 'COR-0002'; IncludeArchivedOrReleased = $true }
        $snapArch = $svc.BuildFromInputs($repos, $tickets, $null, $searchArch)
        Assert-That ($snapArch.Nodes.Count -eq 1 -and $snapArch.Nodes[0].Key -eq 'core:COR-0002' -and $snapArch.Nodes[0].IsArchived) 'Explicit search with IncludeArchivedOrReleased must surface archived ticket'
    }

    Run-Case '19. DependencyGraphSnapshot: transitive unblock counts and top-root impact ranking' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $svc = [PQShell.Modern.Workbench.DependencyGraphService]::new()
        $repos = [PQShell.Modern.Workbench.DependencyGraphRepoInput[]]@(
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'p1' },
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'p2' },
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'p3' }
        )
        # Big diamond root p1:A1 -> p1:B1, p2:C1; both -> p3:D1 -> p3:E1 (unblocks 4 total, 3 cross-project)
        # Small root p2:X1 -> p2:Y1 (unblocks 1 total, 0 cross-project)
        $tickets = [PQShell.Modern.Workbench.DependencyGraphTicketInput[]]@(
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'p1'; TicketId = 'A1'; Status = 'Approved'; Title = 'Big root' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'p1'; TicketId = 'B1'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: p1:A1' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'p2'; TicketId = 'C1'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: p1:A1' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'p3'; TicketId = 'D1'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: p1:B1, p2:C1' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'p3'; TicketId = 'E1'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: p3:D1' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'p2'; TicketId = 'X1'; Status = 'Approved'; Title = 'Small root' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'p2'; TicketId = 'Y1'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: p2:X1' }
        )

        $snap = $svc.BuildFromInputs($repos, $tickets)
        $rootA = $snap.FindNode('p1:A1')
        Assert-That ($null -ne $rootA -and $rootA.UnblocksCount -eq 4 -and $rootA.CrossProjectUnblocksCount -eq 3 -and $rootA.IsChainRoot) "Expected p1:A1 Unblocks=4 Cross=3, got $($rootA.UnblocksCount)/$($rootA.CrossProjectUnblocksCount)"
        Assert-That ($snap.TopRoots.Count -eq 2 -and $snap.TopRoots[0].Key -eq 'p1:A1' -and $snap.TopRoots[1].Key -eq 'p2:X1') 'TopRoots must rank p1:A1 ahead of p2:X1'
        Assert-That ($snap.FindNode('p3:D1').UnblocksCount -eq 1 -and -not $snap.FindNode('p3:D1').IsChainRoot) 'Mid-chain node must not be flagged as root'
    }

    Run-Case '20. DependencyGraphSnapshot: held cross-project blocker flagging and severity badges' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $svc = [PQShell.Modern.Workbench.DependencyGraphService]::new()
        $repos = [PQShell.Modern.Workbench.DependencyGraphRepoInput[]]@(
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'r1'; Enabled = $false },
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'r2'; RegistryHold = $true },
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'r3' },
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'r4' }
        )
        $holds = [PQShell.Modern.Workbench.DependencyGraphQueueHold[]]@(
            [PQShell.Modern.Workbench.DependencyGraphQueueHold]@{ RepoKey = 'r3'; TicketId = $null },
            [PQShell.Modern.Workbench.DependencyGraphQueueHold]@{ RepoKey = 'r4'; TicketId = 'H4' }
        )
        $tickets = [PQShell.Modern.Workbench.DependencyGraphTicketInput[]]@(
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'r1'; TicketId = 'H1'; Status = 'Draft' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'r2'; TicketId = 'H2'; Status = 'Draft' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'r3'; TicketId = 'H3'; Status = 'Draft' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'r4'; TicketId = 'H4'; Status = 'Draft' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'r4'; TicketId = 'W1'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: r1:H1, r2:H2, r3:H3, r4:H4' }
        )

        $snap = $svc.BuildFromInputs($repos, $tickets, $holds)
        $S = [PQShell.Modern.Workbench.DependencyGraphHoldSeverity]
        $h1 = $snap.FindNode('r1:H1'); $h2 = $snap.FindNode('r2:H2'); $h3 = $snap.FindNode('r3:H3'); $h4 = $snap.FindNode('r4:H4')
        Assert-That ($h1.IsHeldBlockingOtherProjects -and $h1.HoldReason -eq 'project disabled' -and $h1.HoldSeverity -eq $S::Danger -and $h1.HeldBadge -eq '[HELD BLOCKING 1]') 'Disabled project holding other project must be Danger'
        Assert-That ($h2.IsHeldBlockingOtherProjects -and $h2.HoldReason -eq 'registry hold' -and $h2.HoldSeverity -eq $S::Danger) 'Registry hold blocking other project must be Danger'
        Assert-That ($h3.IsHeldBlockingOtherProjects -and $h3.HoldReason -eq 'project under queue hold' -and $h3.HoldSeverity -eq $S::Danger) 'Project queue hold blocking other project must be Danger'
        Assert-That ($h4.IsHeldBlocker -and -not $h4.IsHeldBlockingOtherProjects -and $h4.HoldReason -eq 'queue hold' -and $h4.HoldSeverity -eq $S::Warning) 'Same-project queue hold must be Warning'
        Assert-That ($snap.HeldBlockers.Count -eq 4) "Expected 4 held blockers, got $($snap.HeldBlockers.Count)"
    }

    Run-Case '21. DependencyGraphService & LayoutEngine: cycle detection (2-cycle, 3-cycle, self-loop) without recursion hang' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $svc = [PQShell.Modern.Workbench.DependencyGraphService]::new()
        $repos = [PQShell.Modern.Workbench.DependencyGraphRepoInput[]]@(
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'a' },
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'b' },
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'c' }
        )
        $tickets = [PQShell.Modern.Workbench.DependencyGraphTicketInput[]]@(
            # 2-cycle: a:C1 <-> b:C2
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'a'; TicketId = 'C1'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: b:C2' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'b'; TicketId = 'C2'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: a:C1' },
            # 3-cycle: a:T1 -> b:T2 -> c:T3 -> a:T1
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'a'; TicketId = 'T1'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: c:T3' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'b'; TicketId = 'T2'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: a:T1' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'c'; TicketId = 'T3'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: b:T2' },
            # Non-cyclic diamond control: a:D1 -> b:D2, c:D3 -> a:D4
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'a'; TicketId = 'D1'; Status = 'Approved' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'b'; TicketId = 'D2'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: a:D1' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'c'; TicketId = 'D3'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: a:D1' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'a'; TicketId = 'D4'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: b:D2, c:D3' }
        )

        $snap = $svc.BuildFromInputs($repos, $tickets)
        Assert-That ($snap.HasCycles -and $snap.Cycles.Count -eq 2) "Expected exactly 2 cycles (2-cycle and 3-cycle), got $($snap.Cycles.Count)"
        Assert-That ($snap.FindNode('a:C1').IsInCycle -and $snap.FindNode('a:C1').CycleBadge -eq '[CYCLE]') 'a:C1 must carry [CYCLE] badge'
        Assert-That ($snap.FindNode('b:T2').IsInCycle -and $snap.FindNode('c:T3').IsInCycle) '3-cycle members must be flagged cyclic'
        Assert-That (-not $snap.FindNode('a:D1').IsInCycle -and -not $snap.FindNode('a:D4').IsInCycle) 'Non-cyclic diamond must not be flagged as a cycle'
        Assert-That ((@($snap.Edges | Where-Object { $_.IsCyclic })).Count -eq 5) 'Expected 5 cyclic edges (2 + 3)'
        Assert-That ($snap.Cycles[0].Path[0] -eq $snap.Cycles[0].Path[-1]) 'Cycle path must close back to its start node'

        # Layout must terminate cleanly and produce zero overlaps even with cycles
        $layout = [PQShell.Modern.Workbench.DependencyGraphLayoutEngine]::ComputeLayout($snap)
        Assert-That ($layout.Nodes.Count -eq $snap.Nodes.Count -and (@($layout.Edges | Where-Object { $_.IsBackEdge })).Count -ge 2) 'Layout must break cycle back-edges'
        for ($i = 0; $i -lt $layout.Nodes.Count; $i++) {
            for ($j = $i + 1; $j -lt $layout.Nodes.Count; $j++) {
                Assert-That (-not $layout.Nodes[$i].Bounds.Intersects($layout.Nodes[$j].Bounds)) "Overlapping nodes: $($layout.Nodes[$i].Node.Key) and $($layout.Nodes[$j].Node.Key)"
            }
        }
    }

    Run-Case '22. Layout determinism, viewport zoom/pan/fit math, filter/search scoping, and controller seams' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $svc = [PQShell.Modern.Workbench.DependencyGraphService]::new()
        $repos = [PQShell.Modern.Workbench.DependencyGraphRepoInput[]]@(
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'p1' },
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'p2' },
            [PQShell.Modern.Workbench.DependencyGraphRepoInput]@{ Key = 'p3' }
        )
        $tickets = [PQShell.Modern.Workbench.DependencyGraphTicketInput[]]@(
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'p1'; TicketId = 'R1'; Title = 'Shared root'; Status = 'Approved' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'p2'; TicketId = 'W2'; Title = 'Cross waiter'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: p1:R1' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'p3'; TicketId = 'L1'; Title = 'Local root'; Status = 'Approved' },
            [PQShell.Modern.Workbench.DependencyGraphTicketInput]@{ RepoKey = 'p3'; TicketId = 'L2'; Title = 'Local waiter'; Status = 'BlockByOtherTask'; StatusNote = 'Blocker: p3:L1' }
        )
        $snap = $svc.BuildFromInputs($repos, $tickets)

        $l1 = [PQShell.Modern.Workbench.DependencyGraphLayoutEngine]::ComputeLayout($snap)
        $l2 = [PQShell.Modern.Workbench.DependencyGraphLayoutEngine]::ComputeLayout($snap)
        Assert-That ($l1.Nodes.Count -eq $l2.Nodes.Count) 'Determinism node count mismatch'
        for ($i = 0; $i -lt $l1.Nodes.Count; $i++) {
            Assert-That ($l1.Nodes[$i].Bounds.X -eq $l2.Nodes[$i].Bounds.X -and $l1.Nodes[$i].Bounds.Y -eq $l2.Nodes[$i].Bounds.Y) 'Layout must be bit-identical across runs'
        }
        foreach ($el in $l1.Edges) {
            if (-not $el.IsBackEdge) {
                $from = $l1.FindNodeLayout($el.Edge.BlockerKey)
                $to = $l1.FindNodeLayout($el.Edge.DependentKey)
                Assert-That ($from.Layer -lt $to.Layer -and $from.Bounds.Right -le $to.Bounds.X) "DAG edge $($el.Edge.BlockerKey)->$($el.Edge.DependentKey) must flow left-to-right"
            }
        }

        # Filter scoping: project filter, cross-project only, search query
        $projSnap = $svc.BuildFromInputs($repos, $tickets, $null, [PQShell.Modern.Workbench.DependencyGraphFilter]@{ ProjectKey = 'p2' })
        Assert-That ($projSnap.Nodes.Count -eq 2 -and $null -ne $projSnap.FindNode('p1:R1') -and $null -ne $projSnap.FindNode('p2:W2')) 'Project filter must keep connected cross-project context and exclude unrelated p3'
        $crossSnap = $svc.BuildFromInputs($repos, $tickets, $null, [PQShell.Modern.Workbench.DependencyGraphFilter]@{ OnlyCrossProjectChains = $true })
        Assert-That ($crossSnap.Nodes.Count -eq 2 -and $null -eq $crossSnap.FindNode('p3:L1')) 'OnlyCrossProjectChains must exclude purely local p3 chain'
        $searchSnap = $svc.BuildFromInputs($repos, $tickets, $null, [PQShell.Modern.Workbench.DependencyGraphFilter]@{ SearchQuery = 'Local waiter'; IncludeConnectedContext = $false })
        Assert-That ($searchSnap.Nodes.Count -eq 1 -and $searchSnap.Nodes[0].Key -eq 'p3:L2') 'Search without connected context must return exact match only'

        # Controller + viewport + opener + queue actions
        $opener = [PQShell.Modern.Workbench.Tests.FakeWorkbenchOpener]::new()
        $queue = [PQShell.Modern.Workbench.Tests.FakeQueueActions]::new()
        $ctl = [PQShell.Modern.Workbench.DependencyGraphController]::new($svc, $opener, $queue)
        $ctl.Viewport.SetViewportSize(800, 600)
        $ctl.LoadSnapshot($snap, $true)
        Assert-That ($ctl.Viewport.Zoom -ge 0.2 -and $ctl.Viewport.Zoom -le 2.5) 'FitToGraph zoom must stay clamped'
        $r1 = $ctl.Layout.FindNodeLayout('p1:R1')
        $screenPt = $ctl.Viewport.WorldToScreen($r1.Bounds.CenterX, $r1.Bounds.CenterY)
        $hit = $ctl.SelectNodeAtScreenPoint($screenPt.X, $screenPt.Y)
        Assert-That ($null -ne $hit -and $hit.Key -eq 'p1:R1') 'Hit test must select node under screen point'
        Assert-That ($ctl.OpenSelectedInWorkbench() -and $opener.Opened[0] -eq 'p1:R1') 'OpenSelectedInWorkbench must invoke ITicketWorkbenchOpener'
        Assert-That (($ctl.PinSelectedAsync().GetAwaiter().GetResult()).Success -and $queue.Calls[0] -eq 'pin p1:R1') 'PinSelectedAsync must delegate'
        Assert-That (($ctl.HoldOrReleaseSelectedAsync().GetAwaiter().GetResult()).Success -and $queue.Calls[1] -eq 'hold p1:R1') 'HoldOrReleaseSelectedAsync must delegate'
        Assert-That (($ctl.RunSelectedNowAsync().GetAwaiter().GetResult()).Success -and $queue.Calls[2] -eq 'run p1:R1') 'RunSelectedNowAsync must delegate'
        Assert-That (-not $ctl.HasSessionLauncher) 'Controller constructed without launcher must report HasSessionLauncher = false'
        $ctl.SetSessionLauncher([PQShell.Modern.Workbench.Tests.FakeLauncher]::new())
        Assert-That ($ctl.HasSessionLauncher) 'SetSessionLauncher must set HasSessionLauncher = true'
        Assert-That (($ctl.LaunchSelectedSessionAsync().GetAwaiter().GetResult()).Launched) 'LaunchSelectedSessionAsync must delegate to launcher'
        $ctl.SetSessionLauncher($null)
        Assert-That (-not $ctl.HasSessionLauncher) 'SetSessionLauncher($null) must clear HasSessionLauncher'

        $ctl.Viewport.ZoomAt(2.0, 400, 300)
        $ctl.Viewport.ResetZoom($ctl.Layout)
        Assert-That ($ctl.Viewport.Zoom -eq 1.0) 'ResetZoom must restore zoom to 1.0'
    }

    Run-Case '23. WPF-side static guards: DependencyGraphCanvas and DependencyGraphModule' {
        $canvas = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\DependencyGraphCanvas.cs'))
        $module = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\DependencyGraphModule.cs'))
        foreach ($pair in @(@('canvas', $canvas), @('module', $module))) {
            Assert-That (@(Find-RawHexColorHits $pair[1]).Count -eq 0) "$($pair[0]): raw hex color literal"
            Assert-That (@(Find-NetworkApiHits $pair[1]).Count -eq 0) "$($pair[0]): network API use"
            Assert-That (@(Find-ProductLiteralHits $pair[1]).Count -eq 0) "$($pair[0]): product literal"
            Assert-That (-not [regex]::IsMatch($pair[1], '\bColor\.From|\bColors\.|\bSystemColors\.|\bnew\s+SolidColorBrush|\bBrushes\.|\bnew\s+(?:Button|TextBox|ListBox|ComboBox|Border|TextBlock|ScrollViewer|Slider|Image)\b')) "$($pair[0]): raw color or raw WPF control (W2/W3)"
            Assert-That (-not [regex]::IsMatch($pair[1], '\bSystem\.Windows\.Forms|\bMessageBox\.Show')) "$($pair[0]): WinForms forbidden (W8)"
        }
        foreach ($needle in @('RichSurfacePaletteResolver', 'KitCommandBar', 'KitTextBox', 'EmptyStateText', 'No active blocker chains match the current filter.', '[CYCLE', 'HeldBadge', 'OpenSelectedInWorkbench', 'FitToGraph', 'ResetZoom')) {
            Assert-That ($canvas.Contains($needle)) "DependencyGraphCanvas must use $needle"
        }
        foreach ($needle in @('IPqPanelModule', 'PqModuleHostMode.Both', 'PqModuleHostMode.TearOffWindow', 'CreateTearOffWindowSpec', 'ITicketWorkbenchOpener', 'DependencyGraphController', 'DashboardActionCoordinator')) {
            Assert-That ($module.Contains($needle)) "DependencyGraphModule must use $needle"
        }
    }

    Run-Case '24. TicketWorkbenchTabManager: repo:id deduplication, multi-tab state, badges, and spec resolver' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $pfRoot = Join-Path $scratch 'pf-wb-tabs'
        $null = [IO.Directory]::CreateDirectory($pfRoot)
        $rDemo = Write-GraphRepo $pfRoot 'demo' 'DMO' @(
            @{ id = 'DMO-0001'; title = 'First tab'; status = 'Approved'; formerIds = @('L0101'); file = 'PLAN/DMO-0001_first.md' }
            @{ id = 'DMO-0002'; title = 'Second tab'; status = 'Draft'; file = 'PLAN/DMO-0002_second.md' }
            @{ id = 'DMO-0003'; title = 'Third tab'; status = 'In Progress'; file = 'PLAN/DMO-0003_third.md' }
        ) @{
            'PLAN/DMO-0001_first.md' = "# DMO-0001`n`n**Status:** Approved`n`nBody one.`n"
            'PLAN/DMO-0002_second.md' = "# DMO-0002`n`n**Status:** Draft`n`nBody two.`n"
            'PLAN/DMO-0003_third.md' = "# DMO-0003`n`n**Status:** In Progress`n`nBody three.`n"
        }
        [IO.File]::WriteAllText((Join-Path $pfRoot 'repos.json'), (@{ repos = @($rDemo) } | ConvertTo-Json -Depth 5 -Compress), $utf8NoBom)

        $spec1 = Join-Path $rDemo.path 'PLAN\DMO-0001_first.md'
        $spec2 = Join-Path $rDemo.path 'PLAN\DMO-0002_second.md'
        $spec3 = Join-Path $rDemo.path 'PLAN\DMO-0003_third.md'

        # Spec resolver handles current id and formerIds
        [string]$resolved = ''; [string]$resolvedRoot = ''
        $found1 = [PQShell.Modern.Workbench.TicketWorkbenchSpecResolver]::TryResolveSpecPath($pfRoot, 'demo', 'L0101', [ref]$resolved, [ref]$resolvedRoot)
        Assert-That ($found1 -and $resolved -eq $spec1) "Expected formerId L0101 to resolve to $spec1, got $resolved"

        $mgr = [PQShell.Modern.Workbench.TicketWorkbenchTabManager]::new()
        $open1 = $mgr.OpenOrFocusFromPath($spec1, 'demo', $rDemo.path, 'DMO-0001')
        Assert-That (-not $open1.WasAlreadyOpen -and $mgr.Tabs.Count -eq 1 -and $mgr.ActiveTabKey -eq 'demo:DMO-0001') 'First open should create and focus tab'
        Assert-That ($open1.Entry.Editor.ApplyEdit($open1.Entry.Editor.Text + "Local unsaved line.`n")) 'Edit tab 1'
        Assert-That ($open1.Entry.IsDirty -and $open1.Entry.BadgeText -eq '[MODIFIED]') 'Dirty tab must expose [MODIFIED] badge'

        # Open tab 2 and tab 3 simultaneously
        $open2 = $mgr.OpenOrFocusFromPath($spec2, 'demo', $rDemo.path, 'DMO-0002')
        $open3 = $mgr.OpenOrFocusFromPath($spec3, 'demo', $rDemo.path, 'DMO-0003')
        Assert-That ($mgr.Tabs.Count -eq 3 -and $mgr.ActiveTabKey -eq 'demo:DMO-0003') 'Should hold 3 simultaneous tabs'

        # Re-open tab 1 with mixed casing: focuses existing tab without duplicating or losing edit
        $reopen1 = $mgr.OpenOrFocusFromPath($spec1, 'DEMO', $rDemo.path, 'dmo-0001')
        Assert-That ($reopen1.WasAlreadyOpen -and -not $reopen1.WasTornOff -and $mgr.Tabs.Count -eq 3) 'Duplicate open must reuse existing tab'
        Assert-That ($mgr.ActiveTabKey -eq 'demo:DMO-0001' -and $reopen1.Entry.Editor.Text -match 'Local unsaved line\.') 'Re-focus must preserve unsaved text'

        # Status-edit lock badge takes precedence over [MODIFIED]
        Assert-That ($open2.Entry.Editor.ApplyEdit($open2.Entry.Editor.Text.Replace('**Status:** Draft', '**Status:** Verified'))) 'Edit status line on tab 2'
        Assert-That ($open2.Entry.HasStatusEditBlock -and $open2.Entry.BadgeText -eq '[STATUS LOCK]') 'Status-locked tab must expose [STATUS LOCK] badge'

        # Conflict badge takes precedence over [MODIFIED]
        [IO.File]::WriteAllText($spec1, "# DMO-0001`n`n**Status:** Approved`n`nRobot external edit.`n", $utf8NoBom)
        $saveConflict = $open1.Entry.Editor.Save($mgr.PersistenceService)
        Assert-That ($saveConflict.Outcome -eq [PQShell.Modern.Workbench.TicketSaveOutcome]::ConflictDetected) 'Expected conflict on tab 1'
        Assert-That ($open1.Entry.HasConflict -and $open1.Entry.BadgeText -eq '[CONFLICT]') 'Conflicted tab must expose [CONFLICT] badge'
    }

    Run-Case '25. Dirty-close guard: fail-closed prompt, Cancel, SaveAndClose, conflict/status block, Discard' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $repo = Write-RepoFixture 'repo-wb-close'
        $pClean = Join-Path $repo 'PLAN\CLS-0001_clean.md'
        $pDirty = Join-Path $repo 'PLAN\CLS-0002_dirty.md'
        $pStatus = Join-Path $repo 'PLAN\CLS-0003_status.md'
        $pConf = Join-Path $repo 'PLAN\CLS-0004_conf.md'
        [IO.File]::WriteAllText($pClean, "# CLS-0001`n`n**Status:** Draft`n`nClean.`n", $utf8NoBom)
        [IO.File]::WriteAllText($pDirty, "# CLS-0002`n`n**Status:** Draft`n`nInitial.`n", $utf8NoBom)
        [IO.File]::WriteAllText($pStatus, "# CLS-0003`n`n**Status:** Draft`n`nBody.`n", $utf8NoBom)
        [IO.File]::WriteAllText($pConf, "# CLS-0004`n`n**Status:** Draft`n`nBase.`n", $utf8NoBom)

        $mgr = [PQShell.Modern.Workbench.TicketWorkbenchTabManager]::new()
        $prompt = [PQShell.Modern.Workbench.Tests.FakeClosePrompt]::new()
        $C = [PQShell.Modern.Workbench.TicketWorkbenchUnsavedCloseChoice]

        # Clean tab closes immediately with zero prompt
        $null = $mgr.OpenOrFocusFromPath($pClean, 'cls', $repo, 'CLS-0001')
        $rClean = $mgr.CloseTabAsync('cls:CLS-0001', $prompt).GetAwaiter().GetResult()
        Assert-That ($rClean.Closed -and -not $rClean.RequiredPrompt -and $prompt.Requests.Count -eq 0) 'Clean tab must close without prompt'

        # Dirty tab with null prompt fails closed
        $tDirty = ($mgr.OpenOrFocusFromPath($pDirty, 'cls', $repo, 'CLS-0002')).Entry
        Assert-That ($tDirty.Editor.ApplyEdit($tDirty.Editor.Text + "Saved edit.`n")) 'Edit dirty tab'
        $rNull = $mgr.CloseTabAsync('cls:CLS-0002', $null).GetAwaiter().GetResult()
        Assert-That (-not $rNull.Closed -and $rNull.RequiredPrompt -and $null -ne $mgr.FindTab('cls:CLS-0002')) 'Dirty close without prompt must fail closed'

        # Cancel keeps tab open
        $prompt.Choice = $C::Cancel
        $rCancel = $mgr.CloseTabAsync('cls:CLS-0002', $prompt).GetAwaiter().GetResult()
        Assert-That (-not $rCancel.Closed -and $prompt.Requests.Count -eq 1 -and $null -ne $mgr.FindTab('cls:CLS-0002')) 'Cancel must keep dirty tab open'

        # SaveAndClose saves edit and closes tab
        $prompt.Choice = $C::SaveAndClose
        $rSave = $mgr.CloseTabAsync('cls:CLS-0002', $prompt).GetAwaiter().GetResult()
        Assert-That ($rSave.Closed -and $null -eq $mgr.FindTab('cls:CLS-0002') -and ([IO.File]::ReadAllText($pDirty) -match 'Saved edit\.')) 'SaveAndClose must persist and close'

        # SaveAndClose refused on raw status edit
        $tStat = ($mgr.OpenOrFocusFromPath($pStatus, 'cls', $repo, 'CLS-0003')).Entry
        Assert-That ($tStat.Editor.ApplyEdit($tStat.Editor.Text.Replace('**Status:** Draft', '**Status:** Verified'))) 'Edit status'
        $prompt.Choice = $C::SaveAndClose
        $rStat = $mgr.CloseTabAsync('cls:CLS-0003', $prompt).GetAwaiter().GetResult()
        Assert-That (-not $rStat.Closed -and $rStat.SaveResult.Outcome -eq [PQShell.Modern.Workbench.TicketSaveOutcome]::BlockedStatusEdit -and $null -ne $mgr.FindTab('cls:CLS-0003')) 'SaveAndClose must refuse status-line edit'

        # SaveAndClose refused on external conflict, then DiscardAndClose exits cleanly without overwriting disk
        $tConf = ($mgr.OpenOrFocusFromPath($pConf, 'cls', $repo, 'CLS-0004')).Entry
        Assert-That ($tConf.Editor.ApplyEdit($tConf.Editor.Text + "Local draft.`n")) 'Edit conflict tab'
        [IO.File]::WriteAllText($pConf, "# CLS-0004`n`n**Status:** Draft`n`nExternal robot update.`n", $utf8NoBom)
        $prompt.Choice = $C::SaveAndClose
        $rConf = $mgr.CloseTabAsync('cls:CLS-0004', $prompt).GetAwaiter().GetResult()
        Assert-That (-not $rConf.Closed -and $rConf.SaveResult.Outcome -eq [PQShell.Modern.Workbench.TicketSaveOutcome]::ConflictDetected) 'SaveAndClose must refuse conflicting overwrite'

        $prompt.Choice = $C::DiscardAndClose
        $rDisc = $mgr.CloseTabAsync('cls:CLS-0004', $prompt).GetAwaiter().GetResult()
        Assert-That ($rDisc.Closed -and $null -eq $mgr.FindTab('cls:CLS-0004') -and ([IO.File]::ReadAllText($pConf) -match 'External robot update\.')) 'DiscardAndClose must close without overwriting disk'
    }

    Run-Case '26. Tear-off and re-dock state continuity with persisted bounds' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $repo = Write-RepoFixture 'repo-wb-tear'
        $p1 = Join-Path $repo 'PLAN\TEAR-0001_one.md'
        $p2 = Join-Path $repo 'PLAN\TEAR-0002_two.md'
        [IO.File]::WriteAllText($p1, "# TEAR-0001`n`n**Status:** Draft`n`nAlpha token beta.`n", $utf8NoBom)
        [IO.File]::WriteAllText($p2, "# TEAR-0002`n`n**Status:** Draft`n`nSecond.`n", $utf8NoBom)

        $savedPrefs = New-Object 'System.Collections.Generic.List[PQShell.Modern.State.WorkbenchPreferencesRecord]'
        $persistCb = [Action[PQShell.Modern.State.WorkbenchPreferencesRecord]]{ param($p) $savedPrefs.Add($p) }.GetNewClosure()
        $mgr = [PQShell.Modern.Workbench.TicketWorkbenchTabManager]::new($null, $null, $persistCb)

        $t1 = ($mgr.OpenOrFocusFromPath($p1, 'tear', $repo, 'TEAR-0001')).Entry
        $null = $mgr.OpenOrFocusFromPath($p2, 'tear', $repo, 'TEAR-0002')
        $null = $mgr.FocusTab($t1.TabKey)
        $origEditor = $t1.Editor
        $t1.Editor.SetViewMode([PQShell.Modern.Workbench.TicketWorkbenchViewMode]::Edit)
        Assert-That ($t1.Editor.ApplyEdit($t1.Editor.Text + "Floating edit.`n")) 'Edit before tear-off'
        Assert-That ($t1.Editor.Find('token', $false) -eq 1) 'Set find query before tear-off'

        $tearBounds = [PQShell.Modern.State.PlacementRecord]@{ Left = 120; Top = 80; Width = 980; Height = 700 }
        Assert-That ($mgr.TearOffTab($t1.TabKey, $tearBounds)) 'TearOffTab must succeed'
        Assert-That ($t1.HostState -eq [PQShell.Modern.Workbench.TicketWorkbenchTabHostState]::TornOff) 'HostState must be TornOff'
        Assert-That ($mgr.DockedTabs.Count -eq 1 -and $mgr.TornOffTabs.Count -eq 1 -and $mgr.ActiveTabKey -eq 'tear:TEAR-0002') 'Docked focus must shift to remaining docked tab'

        # Re-opening torn-off ticket reports WasAlreadyOpen + WasTornOff without duplicating
        $reopen = $mgr.OpenOrFocusFromPath($p1, 'tear', $repo, 'TEAR-0001')
        Assert-That ($reopen.WasAlreadyOpen -and $reopen.WasTornOff -and $mgr.Tabs.Count -eq 2) 'Re-opening torn-off ticket must report WasTornOff'
        Assert-That ([object]::ReferenceEquals($reopen.Entry.Editor, $origEditor)) 'Editor instance must remain identical while torn off'

        $redockBounds = [PQShell.Modern.State.PlacementRecord]@{ Left = 200; Top = 140; Width = 1100; Height = 760 }
        Assert-That ($mgr.RedockTab($t1.TabKey, $redockBounds)) 'RedockTab must succeed'
        Assert-That ($t1.HostState -eq [PQShell.Modern.Workbench.TicketWorkbenchTabHostState]::Docked -and $mgr.ActiveTabKey -eq 'tear:TEAR-0001') 'Redock must restore tab as active docked tab'
        Assert-That ([object]::ReferenceEquals($mgr.ActiveTab.Editor, $origEditor)) 'Editor instance must survive tear-off/re-dock'
        Assert-That ($t1.IsDirty -and $t1.Editor.CanUndo -and $t1.Editor.FindQuery -eq 'token' -and $t1.Editor.ViewMode -eq [PQShell.Modern.Workbench.TicketWorkbenchViewMode]::Edit) 'Dirty, undo, find, and view mode must survive tear-off/re-dock'
        Assert-That ($savedPrefs.Count -ge 1 -and $mgr.ResolveSavedTearOffBounds($t1.TabKey).Width -eq 1100) 'Last tear-off bounds must persist on re-dock'
    }

    Run-Case '27. Archived read-only UI state and TicketWorkbenchStatusBadge WCAG AA role coverage' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $repo = Write-RepoFixture 'repo-wb-arch'
        $donePath = Join-Path $repo 'PLAN\DONE\ARC-0001_done.md'
        [IO.File]::WriteAllText($donePath, "# ARC-0001`n`n**Status:** Verified`n`nDone.`n", $utf8NoBom)

        $mgr = [PQShell.Modern.Workbench.TicketWorkbenchTabManager]::new()
        $mgr.SetDefaultViewMode([PQShell.Modern.Workbench.TicketWorkbenchViewMode]::Edit)
        $entry = ($mgr.OpenOrFocusFromPath($donePath, 'arc', $repo, 'ARC-0001')).Entry
        Assert-That ($entry.IsArchived -and $entry.IsReadOnly -and $entry.BadgeText -eq '[ARCHIVED]') 'Archived ticket must expose [ARCHIVED] read-only badge'
        Assert-That ($entry.Editor.ViewMode -eq [PQShell.Modern.Workbench.TicketWorkbenchViewMode]::Preview) 'Archived ticket must override Edit default and open in Preview'
        Assert-That (-not $entry.Editor.ApplyEdit('tampered')) 'Archived ticket must reject edits'
        Assert-That ([PQShell.Modern.Workbench.TicketWorkbenchTabManager]::ArchivedReadOnlyBadge -eq '[ARCHIVED - READ ONLY]') 'Archived header badge constant mismatch'
        Assert-That ([PQShell.Modern.Workbench.TicketWorkbenchTabManager]::EmptyStateMessage -eq 'Double-click any ticket in Projects, Queue, Workers, Passes, or Dependency Graph to inspect it here.') 'Empty state message mismatch'

        $knownRoles = [PQShell.Modern.Surfaces.RichSurfaceThemeTokenMap]::KnownUiKitRoles
        foreach ($st in [PQShell.Modern.Workbench.TicketStatusEditGuard]::KnownStatuses) {
            $b = [PQShell.Modern.Workbench.TicketWorkbenchStatusBadge]::FromStatus($st, $false)
            Assert-That ($b.Label.StartsWith('[') -and $b.Label.EndsWith(']')) "Badge for '$st' must carry non-color bracketed text"
            Assert-That ($knownRoles.Contains($b.ToneRole) -and $knownRoles.Contains($b.FillRole)) "Badge for '$st' uses unknown Sza.UiKit role: $($b.ToneRole)/$($b.FillRole)"
        }
        $ab = [PQShell.Modern.Workbench.TicketWorkbenchStatusBadge]::FromStatus('Verified', $true)
        Assert-That ($ab.Label -eq '[ARCHIVED]' -and $ab.FillRole -eq 'LockTint') 'Archived flag must override status badge with [ARCHIVED] and LockTint'
    }

    Run-Case '28. ModernUiStateStore Workbench preferences round-trip, clamping, and backward compat' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $pfRoot = Join-Path $scratch 'pf-wb-state'
        $null = [IO.Directory]::CreateDirectory($pfRoot)

        # Older modern-ui-state.json without Workbench section loads cleanly with defaults
        [IO.File]::WriteAllText((Join-Path $pfRoot 'modern-ui-state.json'), '{"SchemaVersion":1,"Theme":"Dark","Density":"Compact"}', $utf8NoBom)
        $legacyLoaded = [PQShell.Modern.State.ModernUiStateStore]::Load($pfRoot)
        Assert-That ($null -ne $legacyLoaded.Workbench -and $legacyLoaded.Workbench.DefaultViewMode -eq 'Split' -and $legacyLoaded.Workbench.TimelineVisible -and $legacyLoaded.Workbench.GalleryVisible) 'Missing Workbench block must default cleanly'

        # Out-of-range values clamp properly and persist across Load/Save round-trip
        $legacyLoaded.Workbench.DefaultViewMode = 'preview'
        $legacyLoaded.Workbench.TimelineVisible = $false
        $legacyLoaded.Workbench.TimelineWidth = 9999
        $legacyLoaded.Workbench.GalleryVisible = $false
        $legacyLoaded.Workbench.GalleryHeight = 12
        $legacyLoaded.Workbench.TearOffBounds = [PQShell.Modern.State.PlacementRecord]@{ Left = 50; Top = 60; Width = 100; Height = 100 }
        $legacyLoaded.Workbench.TicketTearOffBounds['demo:DMO-0001'] = [PQShell.Modern.State.PlacementRecord]@{ Left = 90; Top = 100; Width = 1080; Height = 740 }
        [PQShell.Modern.State.ModernUiStateStore]::Save($legacyLoaded, $pfRoot)

        $reloaded = [PQShell.Modern.State.ModernUiStateStore]::Load($pfRoot)
        $wb = $reloaded.Workbench
        Assert-That ($wb.DefaultViewMode -eq 'Preview') "Expected normalized Preview, got $($wb.DefaultViewMode)"
        Assert-That (-not $wb.TimelineVisible -and -not $wb.GalleryVisible) 'Pane visibility flags must round-trip'
        Assert-That ($wb.TimelineWidth -eq [PQShell.Modern.State.ModernUiStateStore]::MaxWorkbenchTimelineWidth) "TimelineWidth must clamp to max, got $($wb.TimelineWidth)"
        Assert-That ($wb.GalleryHeight -eq [PQShell.Modern.State.ModernUiStateStore]::MinWorkbenchGalleryHeight) "GalleryHeight must clamp to min, got $($wb.GalleryHeight)"
        Assert-That ($wb.TearOffBounds.Width -eq [PQShell.Modern.State.ModernUiStateStore]::MinWorkbenchTearOffWidth -and $wb.TearOffBounds.Height -eq [PQShell.Modern.State.ModernUiStateStore]::MinWorkbenchTearOffHeight) 'TearOffBounds must clamp to min dimensions'
        Assert-That ($wb.TicketTearOffBounds.ContainsKey('DEMO:DMO-0001') -and $wb.TicketTearOffBounds['DEMO:DMO-0001'].Width -eq 1080) 'Per-ticket tear-off bounds must round-trip case-insensitively'
    }

    Run-Case '29. WPF-side W2/W3/W8 static guards, glyph coverage, and wiring for TicketWorkbenchView/Module' {
        $viewPath = Join-Path $modernRoot 'Ui\TicketWorkbenchView.cs'
        $modulePath = Join-Path $modernRoot 'Ui\TicketWorkbenchModule.cs'
        $hostPath = Join-Path $modernRoot 'Host\PqKitHost.cs'
        . (Join-Path $PSScriptRoot '_pqshell-uikit-ref.ps1')
        $uikitSupport = Get-PqUiKitTestSupport -RepoRoot $repoRoot
        $glyphsPath = Join-Path $modernRoot 'Host\PqKitGlyphs.cs'
        $view = [IO.File]::ReadAllText($viewPath)
        $module = [IO.File]::ReadAllText($modulePath)
        $hostText = [IO.File]::ReadAllText($hostPath)
        $glyphs = [IO.File]::ReadAllText($glyphsPath)

        foreach ($pair in @(@('view', $view), @('module', $module))) {
            $code = Remove-CsComments $pair[1]
            Assert-That (@(Find-RawHexColorHits $code).Count -eq 0) "$($pair[0]): raw hex color literal"
            Assert-That (@(Find-NetworkApiHits $code).Count -eq 0) "$($pair[0]): network API use"
            Assert-That (@(Find-ProductLiteralHits $code).Count -eq 0) "$($pair[0]): product literal"
            Assert-That (-not [regex]::IsMatch($code, '\bColor\.From|\bColors\.|\bSystemColors\.|\bnew\s+SolidColorBrush|\bBrushes\.|\bColorConverter|\bBrushConverter')) "$($pair[0]): raw color violation (W3)"
            Assert-That (-not [regex]::IsMatch($code, '\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')) "$($pair[0]): raw WPF control (W2)"
            Assert-That (-not [regex]::IsMatch($code, '\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')) "$($pair[0]): template/style violation (W2)"
            Assert-That (-not [regex]::IsMatch($code, ':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')) "$($pair[0]): window subclass violation (W2)"
            Assert-That (-not [regex]::IsMatch($code, '\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')) "$($pair[0]): WinForms violation (W8)"

            # Every Glyph/IconId literal must exist in PqKitGlyphs.cs or KitGlyphPack.Default
            foreach ($gm in [regex]::Matches($code, '(?:Glyph|IconId)\s*=\s*"([^"]+)"')) {
                $gid = $gm.Groups[1].Value
                Assert-That (Test-PqGlyphAvailable -GlyphId $gid -PqKitGlyphsText $glyphs -UiKitSupport $uikitSupport) "$($pair[0]): missing glyph id '$gid' in PqKitGlyphs.cs / KitGlyphPack.Default"
            }
        }

        foreach ($needle in @('MarkdownViewerHost', 'TicketAttachmentGalleryControl', 'TicketTimelinePane', 'TicketActionStripBar', 'TicketCatalogStatusAction', 'CodeDiffViewerHost', 'KitTextBox', 'KitCommandBar', 'QuestionDialog', 'KitDialogs.ShowAsync', 'TicketWorkbenchTabManager.ArchivedReadOnlyBadge', 'TicketWorkbenchTabManager.EmptyStateMessage', 'Ctrl+Z', 'Ctrl+Y', 'Ctrl+F', 'Ctrl+S', 'Key.V', 'AllowDrop')) {
            Assert-That ($view.Contains($needle)) "TicketWorkbenchView must use $needle"
        }
        foreach ($needle in @('IPqPanelModule', 'ITicketWorkbenchOpener', 'PqModuleHostMode.Both', 'CreateTearOffWindowSpec', 'CreateTicketTearOffWindowSpec', 'TearOffTabToWindow', 'RedockFloatingTab', 'UpdateWorkbenchPreferences')) {
            Assert-That ($module.Contains($needle)) "TicketWorkbenchModule must use $needle"
        }
        foreach ($needle in @('WorkbenchPreferences', 'UpdateWorkbenchPreferences', 'GetTicketTearOffBounds', 'SaveTicketTearOffBounds')) {
            Assert-That ($hostText.Contains($needle)) "PqKitHost must expose $needle"
        }
    }

    Run-Case '30. Terminal reference routing to Ticket Workbench (context, cwd, cross-repo, formerIds, unknown)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $pfRoot = Join-Path $scratch 'pf-wb-term'
        $null = [IO.Directory]::CreateDirectory($pfRoot)
        $rAlpha = Write-GraphRepo $pfRoot 'alpha' 'ALP' @(
            @{ id = 'ALP-0001'; title = 'Alpha spec'; status = 'Approved'; file = 'PLAN/ALP-0001_alpha.md' }
            @{ id = 'ALP-0002'; title = 'Alpha cwd spec'; status = 'Draft'; file = 'PLAN/ALP-0002_cwd.md' }
        ) @{
            'PLAN/ALP-0001_alpha.md' = "# ALP-0001`n`n**Status:** Approved`n`nAlpha body.`n"
            'PLAN/ALP-0002_cwd.md' = "# ALP-0002`n`n**Status:** Draft`n`nCwd body.`n"
        }
        $rBeta = Write-GraphRepo $pfRoot 'beta' 'BET' @(
            @{ id = 'BET-0007'; title = 'Beta cross repo'; status = 'In Progress'; formerIds = @('B0007'); file = 'PLAN/BET-0007_cross.md' }
        ) @{
            'PLAN/BET-0007_cross.md' = "# BET-0007`n`n**Status:** In Progress`n`nBeta cross body.`n"
        }
        [IO.File]::WriteAllText((Join-Path $pfRoot 'repos.json'), (@{ repos = @($rAlpha, $rBeta) } | ConvertTo-Json -Depth 5 -Compress), $utf8NoBom)

        $mgr = [PQShell.Modern.Workbench.TicketWorkbenchTabManager]::new()
        $opener = [PQShell.Modern.Workbench.Tests.TabManagerWorkbenchOpener]::new($mgr, $pfRoot)
        $ext = [PQShell.Modern.Workbench.Tests.RecordingShellFileOpener]::new()
        $router = [PQShell.Modern.Terminal.DefaultTerminalReferenceRouter]::new($ext)
        $null = [PQShell.Modern.Workbench.TicketWorkbenchTerminalRouter]::AttachTo($router, $opener, [Func[string]]{ return $pfRoot }.GetNewClosure())
        Assert-That $router.HasTicketWorkbenchHandler 'TicketWorkbenchTerminalRouter must attach to DefaultTerminalReferenceRouter'

        $kindTicket = [PQShell.Modern.Terminal.TerminalReferenceKind]::TicketId
        # 1) Explicit ProjectKey
        $m1 = [PQShell.Modern.Terminal.TerminalReferenceMatch]::new($kindTicket, 'ALP-0001', 0, 8, 0, 8, 'ALP-0001')
        $ctx1 = [PQShell.Modern.Terminal.TerminalReferenceContext]@{ ProjectKey = 'alpha' }
        $res1 = $router.Route($m1, $ctx1)
        Assert-That ($res1.Handled -and $res1.HandlerName -eq 'ticket-workbench' -and $mgr.ActiveTabKey -eq 'alpha:ALP-0001') "ProjectKey route failed: $($res1.Message)"

        # 2) Blank ProjectKey, WorkingDirectory resolves repo
        $subDir = Join-Path $rAlpha.path 'PLAN'
        $m2 = [PQShell.Modern.Terminal.TerminalReferenceMatch]::new($kindTicket, 'ALP-0002', 0, 8, 0, 8, 'ALP-0002')
        $ctx2 = [PQShell.Modern.Terminal.TerminalReferenceContext]@{ WorkingDirectory = $subDir }
        $res2 = $router.Route($m2, $ctx2)
        Assert-That ($res2.Handled -and $res2.HandlerName -eq 'ticket-workbench' -and $mgr.ActiveTabKey -eq 'alpha:ALP-0002') "WorkingDirectory route failed: $($res2.Message)"

        # 3) Cross-repo search when ProjectKey points at alpha and ticket lives in beta
        $m3 = [PQShell.Modern.Terminal.TerminalReferenceMatch]::new($kindTicket, 'BET-0007', 0, 8, 0, 8, 'BET-0007')
        $res3 = $router.Route($m3, $ctx1)
        Assert-That ($res3.Handled -and $mgr.ActiveTabKey -eq 'beta:BET-0007' -and $mgr.Tabs.Count -eq 3) "Cross-repo route failed: $($res3.Message)"

        # 4) formerIds alias resolves across repos and focuses existing tab without duplicate
        $mAlias = [PQShell.Modern.Terminal.TerminalReferenceMatch]::new($kindTicket, 'B0007', 0, 5, 0, 5, 'B0007')
        $resAlias = $router.Route($mAlias, $null)
        Assert-That ($resAlias.Handled -and $mgr.ActiveTabKey -eq 'beta:BET-0007' -and $mgr.Tabs.Count -eq 3) "formerIds cross-repo route should reuse tab: $($resAlias.Message)"

        # 5) Unknown ticket returns Handled = false and never launches external editor
        $mGhost = [PQShell.Modern.Terminal.TerminalReferenceMatch]::new($kindTicket, 'ZZZ-9999', 0, 8, 0, 8, 'ZZZ-9999')
        $resGhost = $router.Route($mGhost, $ctx1)
        Assert-That (-not $resGhost.Handled) 'Unknown ticket must not be handled'
        Assert-That ($ext.OpenedPaths.Count -eq 0) 'External editor opener must never run for workbench-routed or unknown tickets'
    }

    Run-Case '31. DependencyGraph wired directly to TicketWorkbenchTabManager and Pin/Hold/Release/RunNow' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $pfRoot = Join-Path $scratch 'pf-wb-graph-wire'
        $null = [IO.Directory]::CreateDirectory($pfRoot)
        $rCore = Write-GraphRepo $pfRoot 'core' 'COR' @(
            @{ id = 'COR-0001'; title = 'Shared root blocker'; status = 'Approved'; file = 'PLAN/COR-0001_root.md' }
        ) @{
            'PLAN/COR-0001_root.md' = "# COR-0001`n`n**Status:** Approved`n`nRoot blocker.`n"
        }
        $rApp = Write-GraphRepo $pfRoot 'app' 'APP' @(
            @{ id = 'APP-0010'; title = 'Waiting UI ticket'; status = 'BlockByOtherTask'; statusNote = 'Blocker: core:COR-0001'; file = 'PLAN/APP-0010_ui.md' }
        ) @{
            'PLAN/APP-0010_ui.md' = "# APP-0010`n`n**Status:** BlockByOtherTask`n`n## 10. Blockers`n`nBlocker: core:COR-0001`n"
        }
        [IO.File]::WriteAllText((Join-Path $pfRoot 'repos.json'), (@{ repos = @($rCore, $rApp) } | ConvertTo-Json -Depth 5 -Compress), $utf8NoBom)
        [IO.File]::WriteAllText((Join-Path $pfRoot 'PORTFOLIO_QUEUE.md'), "1`n`nhold`ncore:COR-0001`n", $utf8NoBom)

        $mgr = [PQShell.Modern.Workbench.TicketWorkbenchTabManager]::new()
        $opener = [PQShell.Modern.Workbench.Tests.TabManagerWorkbenchOpener]::new($mgr, $pfRoot)
        $queue = [PQShell.Modern.Workbench.Tests.FakeQueueActions]::new()
        $graphSvc = [PQShell.Modern.Workbench.DependencyGraphService]::new()
        $graphCtl = [PQShell.Modern.Workbench.DependencyGraphController]::new($graphSvc, $opener, $queue)

        $graphCtl.Reload($pfRoot, $null, $true)
        Assert-That ($graphCtl.Snapshot.TopRoots.Count -ge 1 -and $graphCtl.Snapshot.TopRoots[0].Key -eq 'core:COR-0001') 'Top chain root must be core:COR-0001'
        $rootNode = $graphCtl.Snapshot.FindNode('core:COR-0001')
        Assert-That ($null -ne $rootNode -and $rootNode.IsHeldBlockingOtherProjects -and $rootNode.HeldBadge -eq '[HELD BLOCKING 1]') 'Held cross-project blocker must carry [HELD BLOCKING 1]'

        Assert-That ($graphCtl.FocusNode('core:COR-0001') -and $graphCtl.OpenSelectedInWorkbench()) 'Double-click/open on root node must open workbench tab'
        Assert-That ($mgr.ActiveTabKey -eq 'core:COR-0001' -and $mgr.Tabs.Count -eq 1) 'Expected active tab core:COR-0001'

        # Open dependent then re-open root: deduplicates tab
        Assert-That ($graphCtl.OpenNodeInWorkbench('app:APP-0010') -and $mgr.Tabs.Count -eq 2 -and $mgr.ActiveTabKey -eq 'app:APP-0010') 'Expected second tab app:APP-0010'
        Assert-That ($graphCtl.OpenNodeInWorkbench('core:COR-0001') -and $mgr.Tabs.Count -eq 2 -and $mgr.ActiveTabKey -eq 'core:COR-0001') 'Re-clicking root must focus existing tab without duplicate'

        # Pin / Release / Hold / RunNow delegation
        Assert-That (($graphCtl.PinSelectedAsync().GetAwaiter().GetResult()).Success -and $queue.Calls[0] -eq 'pin core:COR-0001') 'PinSelectedAsync mismatch'
        Assert-That (($graphCtl.HoldOrReleaseSelectedAsync().GetAwaiter().GetResult()).Success -and $queue.Calls[1] -eq 'release core:COR-0001') 'Held node HoldOrRelease must release first'
        Assert-That (($graphCtl.HoldOrReleaseSelectedAsync().GetAwaiter().GetResult()).Success -and $queue.Calls[2] -eq 'hold core:COR-0001') 'Unheld node HoldOrRelease must hold'
        Assert-That (($graphCtl.RunSelectedNowAsync().GetAwaiter().GetResult()).Success -and $queue.Calls[3] -eq 'run core:COR-0001') 'RunSelectedNowAsync mismatch'
    }

    Run-Case '32. Shell, panels, TerminalDeck, glyphs, Coordinator RunNow, and F1 help wiring guards' {
        $descText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleDescriptor.cs'))
        $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        $glyphText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Host\PqKitGlyphs.cs'))
        $shellText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\ModernShellWindow.cs'))
        $helpersText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\Panels\DashboardUiHelpers.cs'))
        $projText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\Panels\ProjectsPanelModule.cs'))
        $queueText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\Panels\QueuePanelModule.cs'))
        $workersText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\Panels\ActiveWorkersPanelModule.cs'))
        $passesText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\Panels\RecentPassesPanelModule.cs'))
        $stripText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\TicketActionStripBar.cs'))
        $termModText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Terminal\TerminalDeckModule.cs'))
        $helpCatText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Help\PqContextHelpCatalog.cs'))
        $helpTopicsText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Help\PqContextHelpTopics.cs'))

        foreach ($tok in @('TicketWorkbench = "ticket-workbench"', 'DependencyGraph = "dependency-graph"', 'IconId = "pq.workbench"', 'IconId = "pq.graph"')) {
            Assert-That ($descText.Contains($tok)) "PqModuleDescriptor.cs missing '$tok'"
        }
        foreach ($tok in @('["pq.workbench"]', '["pq.graph"]')) {
            Assert-That ($glyphText.Contains($tok)) "PqKitGlyphs.cs missing '$tok'"
        }
        foreach ($tok in @('TicketWorkbenchModule', 'DependencyGraphModule', 'CreateDependencyGraphModule', 'RegisterTicketWorkbenchOpener(', 'PqSurfaceIds.TicketWorkbench => workbenchModule', 'PqSurfaceIds.DependencyGraph => CreateDependencyGraphModule')) {
            Assert-That ($regText.Contains($tok)) "PqModuleRegistry.cs missing '$tok'"
        }
        foreach ($tok in @('TicketWorkbenchModule', 'DependencyGraphModule', 'OpenTicketInWorkbench(', 'FocusWorkbenchRequested', 'OnWorkbenchFocusRequested', 'CreateSelectiveSessionLauncher()', 'TicketWorkbenchModule?.SetSessionLauncher(', 'DependencyGraphModule?.SetSessionLauncher(')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }
        $wbModText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\TicketWorkbenchModule.cs'))
        $dgModText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\DependencyGraphModule.cs'))
        foreach ($tok in @('SetSessionLauncher(', '_redockingTabs', 'CloseTabAsync(tabKey, prompt: null)')) {
            Assert-That ($wbModText.Contains($tok)) "TicketWorkbenchModule.cs missing '$tok'"
        }
        Assert-That ($dgModText.Contains('SetSessionLauncher(')) 'DependencyGraphModule.cs missing SetSessionLauncher('
        foreach ($tok in @('"Open ticket"', 'ITicketWorkbenchOpener? workbenchOpener = null', 'CreateOpenExternalEditorCommand', '"Open in external editor"')) {
            Assert-That ($helpersText.Contains($tok)) "DashboardUiHelpers.cs missing '$tok'"
        }
        foreach ($pair in @(@('ProjectsPanelModule', $projText), @('QueuePanelModule', $queueText), @('ActiveWorkersPanelModule', $workersText), @('RecentPassesPanelModule', $passesText))) {
            Assert-That ($pair[1].Contains('ITicketWorkbenchOpener? workbenchOpener = null') -and $pair[1].Contains('CreateOpenExternalEditorCommand')) "$($pair[0]) missing workbench opener or external-editor escape hatch"
        }
        Assert-That ($stripText.Contains('_coordinator.RunTicketNowAsync(target, null, ct)')) 'CoordinatorTicketQueueActions.RunNowAsync must delegate through DashboardActionCoordinator'
        Assert-That ($termModText.Contains('RegisterTicketWorkbenchOpener(') -and $termModText.Contains('TicketWorkbenchTerminalRouter.AttachTo(')) 'TerminalDeckModule must wire TicketWorkbenchTerminalRouter'
        foreach ($tok in @('AddModule("ticket-workbench", "Ticket Workbench")', 'AddModule("dependency-graph", "Dependency Graph")')) {
            Assert-That ($helpCatText.Contains($tok)) "PqContextHelpCatalog.cs missing '$tok'"
        }
        foreach ($tok in @('BuildTicketWorkbench()', 'BuildDependencyGraph()', '"module.ticket-workbench"', '"module.dependency-graph"')) {
            Assert-That ($helpTopicsText.Contains($tok)) "PqContextHelpTopics.cs missing '$tok'"
        }
        Assert-That ($helpTopicsText -notmatch '\.\.\.' -and $helpTopicsText -notmatch '[\u2013\u2014]') 'PqContextHelpTopics.cs must obey house text style (.. and plain hyphen)'
    }

    Run-Case '33. CANONR-0933 Section 6.1-6.4 end-to-end proof assertions' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        # 6.1: Dashboard double-click commands route through TicketWorkbenchOpener without external editor fallback when wired
        $helpersText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\Panels\DashboardUiHelpers.cs'))
        Assert-That ($helpersText.Contains('if (workbenchOpener != null)') -and $helpersText.Contains('workbenchOpener.OpenTicket(repo, ticket, path)')) 'Section 6.1: Open ticket must route to TicketWorkbenchOpener'
        Assert-That ($null -ne ('PQShell.Modern.Workbench.TicketWorkbenchTabManager' -as [type]) -and $null -ne ('PQShell.Modern.Workbench.TicketWorkbenchTerminalRouter' -as [type])) 'Section 6.1: Workbench tab manager and terminal router must exist'

        # 6.2: Attachment discovery/lightbox/audio/clipboard paste wired into TicketWorkbenchView
        $viewText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\TicketWorkbenchView.cs'))
        Assert-That ($viewText.Contains('TicketAttachmentGalleryControl') -and $viewText.Contains('Key.V') -and $viewText.Contains('AllowDrop')) 'Section 6.2: Gallery, clipboard paste, and drag-drop must be wired in TicketWorkbenchView'
        Assert-That ($null -ne ('PQShell.Modern.Workbench.TicketAudioPlayerController' -as [type]) -and $null -ne ('PQShell.Modern.Workbench.TicketAttachmentIntakeService' -as [type])) 'Section 6.2: Audio and attachment intake controllers must exist'

        # 6.3: Multi-pass lifecycle timeline wired into TicketWorkbenchView
        Assert-That ($viewText.Contains('TicketTimelinePane')) 'Section 6.3: TicketTimelinePane must be wired in TicketWorkbenchView'
        Assert-That ($null -ne ('PQShell.Modern.Workbench.TicketTimelineService' -as [type])) 'Section 6.3: TicketTimelineService must exist'

        # 6.4: Cross-project dependency graph highlights roots + held cross-project blockers + click-to-open + Pin/Release
        $modText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\DependencyGraphModule.cs'))
        $canvasText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\DependencyGraphCanvas.cs'))
        Assert-That ($modText.Contains('PqSurfaceIds.DependencyGraph') -and $modText.Contains('ITicketWorkbenchOpener') -and $canvasText.Contains('HeldBadge') -and $canvasText.Contains('OpenSelectedInWorkbench')) 'Section 6.4: DependencyGraph module/canvas wiring incomplete'
    }
}
finally {
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$clock.Stop()
$sec = [Math]::Round($clock.Elapsed.TotalSeconds, 2)
Write-Host ("pqshell-workbench: {0} case(s), {1} passed, {2} failed, {3} s" -f $run, $passed, $failed, $sec)
exit $(if ($failed -gt 0) { 1 } else { 0 })
