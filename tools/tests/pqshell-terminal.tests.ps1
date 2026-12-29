#requires -Version 7.0
<#
.SYNOPSIS
    Fast behavioral and static checks for PQShell ConPTY host, VT100/ANSI parser, scrollback, log export, viewport, input, search, Session Deck, badges, alerts, safe-close, links, pop-out, voice seam, shell wiring, and worker launch policy (CANONR-0977, CANONR-0980, CANONR-0982, CANONR-0984, CANONR-0985, CANONR-0986, CANONR-0987).
.DESCRIPTION
    Compiles tools/harness/portfolio/gui/modern/Terminal/*.cs (core-only define for the WPF adapter files)
    and ModernUiState.cs in memory via .NET 10 Add-Type (no dotnet build subprocess) alongside a fake IConPtyHost
    and ITerminalSessionMirror helper.
    Verifies:
      1  Win32 ConPTY P/Invoke contract, kernel32.dll-only DLL imports, zero unsafe code,
         UpdateProcThreadAttribute handle passing, COORD layout, and environment block builder
      2  Invariant 11 zero-network-port guard and W3-colour / zero-WPF guard (with negative fixtures),
         plus untouched legacy PQShell.vbproj
      3  Session grouping metadata (project key, Agent/Worker/Build/Shell, title, cwd, command),
         queries, and split multi-byte UTF-8 Cyrillic/Ukrainian streaming decode
      4  Live resize validation, UTF-8 input without BOM, graceful stop (Ctrl+C + exit wait),
         graceful timeout restore, and idempotent forced terminate
      5  Background session persistence across UI tab/window detach, DetachAllFromView,
         live remove guard, and re-attach snapshot preservation
      6  Thread-safe ITerminalSessionMirror seam: snapshot-then-delta ordering, resize/input/state
         events, subscriber fault isolation, unsubscribe, SubscribeAllMirrors, and replay ring cap
      7  VtAnsiParser CSI/SGR (16, 256, TrueColor semicolon/colon, semantic slots), cursor ops,
         erase ops, scroll regions, OSC window title, and 1-byte split escape sequences
      8  Alternate screen buffer transitions (CSI ?1049h/?1049l, ?47, ?1047) and scrollback isolation
      9  Streaming UTF-8 Cyrillic/Ukrainian and wide CJK/emoji split across chunk boundaries,
         wide wrap/overwrite cleanup, and combining marks
      10 TerminalScrollbackLines persistence/clamping in ModernUiStateStore, 10k scrollback cap
         enforcement, dynamic capacity shrink, and thread-safe dirty-line invalidation
      11 TerminalLogExporter plain text (ANSI stripped) and raw ANSI export (reconstructed SGR,
         raw log buffer, chunks, snapshot), Cyrillic fidelity, and atomic UTF-8-no-BOM file write
      12 Static W2/W3/W8, zero-hex, zero-unsafe, zero-network, house-style .., and WPF/Sza.UiKit
         contract guards on TerminalThemePalette.cs, TerminalViewportControl.cs, and TerminalSearchBar.cs
      13 TerminalThemeTokenTable and TerminalMetricsSnapshot verified against Sza.UiKit uikit-tokens.json
         (Light, Dark, High Contrast), WCAG AA >= 4.5:1 contrast, collision repair, Compact/Comfortable,
         and DPI pixel snapping (100%-200%)
      14 TerminalKeyTranslator interactive keys (arrows normal/DECCKM/modified, Enter, Escape, Tab,
         Ctrl+keys, Home/End/PageUp/PageDown, F1-F12), Copy/Paste/Search shortcuts, and Cyrillic/IME input
      15 TerminalPasteGuard (bracketed paste, multi-line/trailing-newline confirmation fail-closed,
         escape-injection sanitization), TerminalSelectionModel, and TerminalViewportController dirty tracking
      16 TerminalScrollbackSearchEngine incremental scrollback/active-screen search (Cyrillic, wide chars,
         case sensitivity, multiple matches/line, Next/Previous wrap, viewport scroll sync, status, clear)
      17 Static W2/W3/W8, zero-hex, zero-unsafe, zero-network, house-style .., DllImport, and WPF/Sza.UiKit
         composition guards on SplitPaneHost.cs, FloatingTabWindow.cs, SessionDeckControl.cs, SessionDeckWindow.cs
      18 SessionDeckController grouped multi-tab deck & filtering (project vs session type labels:
         Agent Sessions, Workers, Builds, Shells), search, reorder, presentation modes, and status summary
      19 SplitPaneLayoutController 1/2-horizontal/2-vertical/4-grid (2x2) layouts, duplicate-free auto-fill
         and slot swap, responsive ResizeByDelta clamping, ResetRatios, ComputePaneBounds, and HitTestSlot
      20 Uninterrupted tear-off/redock session identity and output/scrollback continuity across pre-, floating-,
         and post-redock ConPTY emissions, multi-monitor bounds clamping, and RedockAllFloatingTabs
      21 Static W2/W3/W8, zero-hex, zero-unsafe, zero-network, house-style .., DllImport, and WPF/Sza.UiKit
         guards on SessionStateDetector.cs, SessionAlertService.cs, SafeCloseSessionDialog.cs, and deck wiring
      22 SessionStateDetector live transitions (Y/N, AI prompt, Russian/Ukrainian prompt, quiescent prompt,
         input/output resume, Exited(0)/Exited(1)/Failed/Terminated), ANSI stripping, accessible non-color
         badge cues, Sza.UiKit semantic token mapping, and animation phase math
      23 SessionAlertService background waiting-input alerts + optional chime, focus muting (docked active
         window vs inactive window vs floating window), episode dedup + flap cooldown, re-alert after Working,
         toggle switches, and focus-on-click routing for docked and floating tabs
      24 SafeCloseSessionCoordinator and SafeCloseSessionDialog guards for single tab and deck window:
         skip when idle/exited, fail-closed on null presenter, exact 4 action captions, and execution of
         Keep running in background, Stop gracefully (exit + timeout), Terminate, and Cancel
      25 Static W2/W3/W8, zero-hex, zero-unsafe, zero-network, zero-DllImport, zero-..., zero-settings-mutation,
         zero-placeholder, and WPF/Sza.UiKit/SessionDeckControl wiring guards on link, pop-out, and voice files
      26 TerminalLinkDetector regexes (ticket IDs, file refs, negative cases, overlap precedence, wide-cell columns)
         and DefaultTerminalReferenceRouter (spec/file fallback, UNC/executable safety, CANONR-0933 workbench seam)
      27 ExternalTerminalLauncher wt.exe command construction, child-scoped context env vars, safe encoded banner,
         automatic pwsh.exe fallback (missing or failed wt.exe), and zero system settings mutation
      28 TerminalVoiceReplyController hidden-by-default IVoiceInputProvider hook, availability toggling, Cyrillic
         newline sanitization, zero auto-submit, draft insert, and explicit SubmitPrompt
      29 Static W2/W3/W8, zero-hex, zero-unsafe, Invariant 11 zero-network, zero-DllImport, zero-..., and
         shell/registry/settings wiring guards on TerminalDeckModule, TerminalSurfaceHostAdapter, WorkerDeckLaunchPolicy
      30 TerminalSurfaceHostAdapter full ITerminalSurfaceHost compliance (live ConPTY attach/detach, 10k scrollback,
         ANSI strip + tone badges, input/SIGINT/resize forwarding, search, ITerminalSessionMirror seam)
      31 WorkerDeckLaunchPolicy and ModernUiStateStore settings round-trip (HostWorkersInDeck=false default,
         scrollback, waiting-input alert/chime toggles, backward-compatible load, deck vs external toggle, Pop out)
      32 TerminalDeckRuntime end-to-end CANONR-0931 Section 6 proof (6 concurrent tabs + badges, 2-pane split +
         second-monitor tear-off/redock, AI menu keys + Cyrillic input, background alert/chime/focus, mirror hub)
      33 WorkerDeckLaunchRequest single-pass (-MaxTickets 1) and drain (-Drain) start modes (CANONR-1396)
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$guiRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui'
$terminalRoot = Join-Path $guiRoot 'modern\Terminal'
$legacyVbproj = Join-Path $guiRoot 'src\PQShell.vbproj'

$conPtyNativePath = Join-Path $terminalRoot 'ConPtyNative.cs'
$conPtyProcessPath = Join-Path $terminalRoot 'ConPtyProcess.cs'
$fileDoClientPath = Join-Path $terminalRoot 'FileDoSessionHostClient.cs'
$fileDoHostPath = Join-Path $terminalRoot 'FileDoSessionHost.cs'
$fileDoSyncPath = Join-Path $terminalRoot 'FileDoSessionSyncCoordinator.cs'
$terminalSessionPath = Join-Path $terminalRoot 'TerminalSession.cs'
$terminalManagerPath = Join-Path $terminalRoot 'TerminalSessionManager.cs'
$terminalCellPath = Join-Path $terminalRoot 'TerminalCell.cs'
$screenBufferPath = Join-Path $terminalRoot 'TerminalScreenBuffer.cs'
$vtParserPath = Join-Path $terminalRoot 'VtAnsiParser.cs'
$logExporterPath = Join-Path $terminalRoot 'TerminalLogExporter.cs'
$themePalettePath = Join-Path $terminalRoot 'TerminalThemePalette.cs'
$viewportControlPath = Join-Path $terminalRoot 'TerminalViewportControl.cs'
$searchBarPath = Join-Path $terminalRoot 'TerminalSearchBar.cs'
$splitPaneHostPath = Join-Path $terminalRoot 'SplitPaneHost.cs'
$floatingTabWindowPath = Join-Path $terminalRoot 'FloatingTabWindow.cs'
$sessionDeckControlPath = Join-Path $terminalRoot 'SessionDeckControl.cs'
$sessionDeckWindowPath = Join-Path $terminalRoot 'SessionDeckWindow.cs'
$stateDetectorPath = Join-Path $terminalRoot 'SessionStateDetector.cs'
$alertServicePath = Join-Path $terminalRoot 'SessionAlertService.cs'
$safeCloseDialogPath = Join-Path $terminalRoot 'SafeCloseSessionDialog.cs'
$referenceRouterPath = Join-Path $terminalRoot 'ITerminalReferenceRouter.cs'
$linkDetectorPath = Join-Path $terminalRoot 'TerminalLinkDetector.cs'
$externalLauncherPath = Join-Path $terminalRoot 'ExternalTerminalLauncher.cs'
$voiceReplyBarPath = Join-Path $terminalRoot 'TerminalVoiceReplyBar.cs'
$surfaceHostAdapterPath = Join-Path $terminalRoot 'TerminalSurfaceHostAdapter.cs'
$workerLaunchPolicyPath = Join-Path $terminalRoot 'WorkerDeckLaunchPolicy.cs'
$deckModulePath = Join-Path $terminalRoot 'TerminalDeckModule.cs'
$richSurfaceHostPath = Join-Path $guiRoot 'modern\Surfaces\IRichSurfaceHost.cs'
$moduleRegistryPath = Join-Path $guiRoot 'modern\Modules\PqModuleRegistry.cs'
$modernShellWindowPath = Join-Path $guiRoot 'modern\Ui\ModernShellWindow.cs'
$bootstrapShellSpecPath = Join-Path $guiRoot 'modern\Ui\BootstrapShellSpec.cs'
$pqKitHostPath = Join-Path $guiRoot 'modern\Host\PqKitHost.cs'
. (Join-Path $PSScriptRoot '_pqshell-uikit-ref.ps1')
$uikitSupport = Get-PqUiKitTestSupport -RepoRoot $repoRoot
$uikitNupkgPath = $uikitSupport.PackagePath
$modernUiStatePath = Join-Path $guiRoot 'modern\State\ModernUiState.cs'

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

function Find-DllImports([string]$Code) {
    $hits = @([regex]::Matches($Code, '\[\s*DllImport\s*\(\s*"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    return $hits
}

function Find-NetworkApiHits([string]$Source) {
    $pattern = 'System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bNetworkStream\b|\bSocketType\b|\bProtocolType\b'
    $code = Remove-CsComments $Source
    return @([regex]::Matches($code, $pattern) | ForEach-Object { $_.Value })
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-terminal-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

$helperSource = @'
#nullable enable
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Terminal.Tests
{
    public static class NativeContractProbe
    {
        public static int CoordSize => Marshal.SizeOf<ConPtyNative.COORD>();
        public static uint PseudoConsoleAttribute => ConPtyNative.PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE;
        public static int Validate(int cols, int rows)
        {
            ConPtyNative.COORD c = ConPtyNative.ValidateDimensions(cols, rows);
            return (c.X << 16) | (ushort)c.Y;
        }
        public static byte[] BuildEnvBlock(Dictionary<string, string>? overrides, bool ensureUtf8)
        {
            return ConPtyNative.BuildUnicodeEnvironmentBlock(overrides, ensureUtf8);
        }
        public static void RunConcurrentStress(TerminalScreenBuffer buffer, VtAnsiParser parser, int iterations)
        {
            Task writer = Task.Run(() =>
            {
                for (int i = 0; i < iterations; i++)
                {
                    parser.Feed("\x1B[31mthread-" + i + "\x1B[0m\r\n");
                }
            });
            Task reader = Task.Run(() =>
            {
                for (int i = 0; i < iterations / 2; i++)
                {
                    _ = buffer.ConsumeDirtyState();
                    _ = buffer.GetVisibleLinesSnapshot();
                }
            });
            Task.WaitAll(writer, reader);
        }
    }

    public sealed class FakeConPtyHost : IConPtyHost
    {
        private static int _nextPid = 41000;
        private readonly object _lock = new object();
        private readonly TaskCompletionSource<int> _exitTcs = new TaskCompletionSource<int>(TaskCreationOptions.RunContinuationsAsynchronously);

        public int ProcessId { get; private set; }
        public bool IsRunning { get; private set; }
        public int? ExitCode { get; private set; }
        public int Columns { get; private set; }
        public int Rows { get; private set; }
        public bool ExitOnCtrlC { get; set; } = true;
        public int CtrlCCount { get; private set; }
        public int TerminateCount { get; private set; }
        public int ResizeCount { get; private set; }
        public List<byte[]> WrittenBytes { get; } = new List<byte[]>();
        public ConPtyStartOptions? LastStartOptions { get; private set; }
        public bool Disposed { get; private set; }

        public event EventHandler<byte[]>? OutputReceived;
        public event EventHandler<int>? Exited;

        public void Start(ConPtyStartOptions options)
        {
            lock (_lock)
            {
                LastStartOptions = options;
                ProcessId = Interlocked.Increment(ref _nextPid);
                Columns = options.Columns;
                Rows = options.Rows;
                IsRunning = true;
                ExitCode = null;
            }
        }

        public void EmitOutput(byte[] bytes)
        {
            OutputReceived?.Invoke(this, bytes);
        }

        public void EmitUtf8(string text)
        {
            EmitOutput(Encoding.UTF8.GetBytes(text));
        }

        public void SimulateExit(int exitCode)
        {
            bool fire = false;
            lock (_lock)
            {
                if (IsRunning)
                {
                    IsRunning = false;
                    ExitCode = exitCode;
                    fire = true;
                }
            }
            if (fire)
            {
                _exitTcs.TrySetResult(exitCode);
                Exited?.Invoke(this, exitCode);
            }
        }

        public void WriteInput(byte[] data)
        {
            lock (_lock)
            {
                WrittenBytes.Add((byte[])data.Clone());
            }
        }

        public void WriteInput(string text)
        {
            WriteInput(new UTF8Encoding(false).GetBytes(text));
        }

        public void Resize(int columns, int rows)
        {
            ConPtyNative.ValidateDimensions(columns, rows);
            lock (_lock)
            {
                Columns = columns;
                Rows = rows;
                ResizeCount++;
            }
        }

        public void SendCtrlC()
        {
            bool shouldExit;
            lock (_lock)
            {
                CtrlCCount++;
                shouldExit = ExitOnCtrlC;
            }
            if (shouldExit)
            {
                SimulateExit(0);
            }
        }

        public async Task<bool> WaitForExitAsync(TimeSpan timeout, CancellationToken cancellationToken = default)
        {
            if (_exitTcs.Task.IsCompleted)
            {
                return true;
            }
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            Task delay = Task.Delay(timeout, cts.Token);
            Task done = await Task.WhenAny(_exitTcs.Task, delay).ConfigureAwait(false);
            if (done == _exitTcs.Task)
            {
                cts.Cancel();
                return true;
            }
            return false;
        }

        public async Task<bool> StopGracefullyAsync(TimeSpan gracefulTimeout, bool forceOnTimeout = false, CancellationToken cancellationToken = default)
        {
            if (!IsRunning)
            {
                return true;
            }
            SendCtrlC();
            bool exited = await WaitForExitAsync(gracefulTimeout, cancellationToken).ConfigureAwait(false);
            if (exited)
            {
                return true;
            }
            if (forceOnTimeout)
            {
                Terminate(1);
                await WaitForExitAsync(TimeSpan.FromSeconds(1), CancellationToken.None).ConfigureAwait(false);
            }
            return false;
        }

        public void Terminate(uint exitCode = 1)
        {
            lock (_lock)
            {
                TerminateCount++;
            }
            SimulateExit(unchecked((int)exitCode));
        }

        public void Dispose()
        {
            Disposed = true;
            IsRunning = false;
        }
    }

    public sealed class RecordingTerminalMirror : ITerminalSessionMirror
    {
        private readonly object _lock = new object();
        public bool ThrowOnAll { get; set; }
        public List<TerminalSessionSnapshot> Snapshots { get; } = new List<TerminalSessionSnapshot>();
        public List<TerminalMirrorChunk> Chunks { get; } = new List<TerminalMirrorChunk>();
        public List<TerminalMirrorResizeEvent> Resizes { get; } = new List<TerminalMirrorResizeEvent>();
        public List<TerminalMirrorInputEvent> Inputs { get; } = new List<TerminalMirrorInputEvent>();
        public List<TerminalMirrorStateEvent> States { get; } = new List<TerminalMirrorStateEvent>();
        public List<long> EventSequences { get; } = new List<long>();

        public void OnSnapshot(TerminalSessionSnapshot snapshot)
        {
            if (ThrowOnAll) throw new InvalidOperationException("mirror snapshot fault");
            lock (_lock) { Snapshots.Add(snapshot); }
        }

        public void OnOutputChunk(TerminalMirrorChunk chunk)
        {
            if (ThrowOnAll) throw new InvalidOperationException("mirror chunk fault");
            lock (_lock) { Chunks.Add(chunk); EventSequences.Add(chunk.Sequence); }
        }

        public void OnResized(TerminalMirrorResizeEvent resizeEvent)
        {
            if (ThrowOnAll) throw new InvalidOperationException("mirror resize fault");
            lock (_lock) { Resizes.Add(resizeEvent); EventSequences.Add(resizeEvent.Sequence); }
        }

        public void OnInput(TerminalMirrorInputEvent inputEvent)
        {
            if (ThrowOnAll) throw new InvalidOperationException("mirror input fault");
            lock (_lock) { Inputs.Add(inputEvent); EventSequences.Add(inputEvent.Sequence); }
        }

        public void OnStateChanged(TerminalMirrorStateEvent stateEvent)
        {
            if (ThrowOnAll) throw new InvalidOperationException("mirror state fault");
            lock (_lock) { States.Add(stateEvent); EventSequences.Add(stateEvent.Sequence); }
        }
    }

    public sealed class FakeChimePlayer : ISessionAlertChimePlayer
    {
        public int PlayCount { get; private set; }
        public void PlayWaitingInputChime() => PlayCount++;
    }

    public sealed class FakeAlertHandle : IDisposable
    {
        public bool Disposed { get; private set; }
        public void Dispose() => Disposed = true;
    }

    public sealed class FakeAlertSink : ISessionAlertNotificationSink
    {
        public List<SessionAttentionAlert> Alerts { get; } = new List<SessionAttentionAlert>();
        public List<Action> ActivateCallbacks { get; } = new List<Action>();
        public List<FakeAlertHandle> Handles { get; } = new List<FakeAlertHandle>();

        public IDisposable? ShowWaitingInputAlert(SessionAttentionAlert alert, Action onActivate)
        {
            var handle = new FakeAlertHandle();
            Alerts.Add(alert);
            ActivateCallbacks.Add(onActivate);
            Handles.Add(handle);
            return handle;
        }
    }

    public sealed class FakeFocusNavigator : ISessionFocusNavigator
    {
        public List<SessionFocusRequest> Requests { get; } = new List<SessionFocusRequest>();
        public bool FocusSession(SessionFocusRequest request)
        {
            Requests.Add(request);
            return true;
        }
    }

    public sealed class FakeClosePresenter : ISafeClosePromptPresenter
    {
        public SafeCloseAction NextAction { get; set; } = SafeCloseAction.Cancel;
        public List<SafeClosePromptRequest> Requests { get; } = new List<SafeClosePromptRequest>();

        public Task<SafeCloseAction> ShowPromptAsync(SafeClosePromptRequest request, CancellationToken cancellationToken = default)
        {
            Requests.Add(request);
            return Task.FromResult(NextAction);
        }
    }

    public sealed class RecordingShellFileOpener : ISafeShellFileOpener
    {
        public bool Succeed { get; set; } = true;
        public string? ErrorToReturn { get; set; }
        public List<(string Path, int? Line, int? Column)> Calls { get; } = new List<(string, int?, int?)>();

        public bool TryOpenFile(string fullPath, int? lineNumber, int? columnNumber, out string? error)
        {
            Calls.Add((fullPath, lineNumber, columnNumber));
            error = Succeed ? null : (ErrorToReturn ?? "simulated open failure");
            return Succeed;
        }
    }

    public sealed class FakeExecutableResolver : IExternalExecutableResolver
    {
        public Dictionary<string, string> Map { get; } = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

        public string? ResolveExecutable(string executableName)
        {
            return Map.TryGetValue(executableName, out string? path) ? path : null;
        }
    }

    public sealed class FakeExternalProcessStarter : IExternalProcessStarter
    {
        public bool ThrowOnWt { get; set; }
        public bool ThrowOnAll { get; set; }
        public int NextPid { get; set; } = 55001;
        public List<System.Diagnostics.ProcessStartInfo> Started { get; } = new List<System.Diagnostics.ProcessStartInfo>();

        public int Start(System.Diagnostics.ProcessStartInfo startInfo)
        {
            if (ThrowOnAll)
            {
                throw new InvalidOperationException("all launch failed");
            }
            if (ThrowOnWt && startInfo.FileName.EndsWith("wt.exe", StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidOperationException("wt launch failed");
            }
            Started.Add(startInfo);
            return NextPid++;
        }
    }

    public sealed class FakeVoiceInputProvider : IVoiceInputProvider
    {
        private bool _isAvailable;

        public FakeVoiceInputProvider(bool initialAvailable = false)
        {
            _isAvailable = initialAvailable;
        }

        public string ProviderId => "fake-voice";
        public string DisplayName => "Fake Voice";
        public bool IsAvailable => _isAvailable;
        public int CaptureCount { get; private set; }
        public int CancelCount { get; private set; }
        public VoiceDictationRequest? LastRequest { get; private set; }
        public VoiceDictationResult NextResult { get; set; } = VoiceDictationResult.FromText("Привіт\nрядок 2");

        public event EventHandler<bool>? AvailabilityChanged;
        public event EventHandler<VoiceDictationStatusEventArgs>? StatusChanged;

        public void SetAvailable(bool available)
        {
            _isAvailable = available;
            AvailabilityChanged?.Invoke(this, available);
        }

        public void EmitStatus(VoiceInputState state, string? message)
        {
            StatusChanged?.Invoke(this, new VoiceDictationStatusEventArgs(state, 0.5, TimeSpan.FromSeconds(1), null, message));
        }

        public Task<VoiceDictationResult> CaptureOnceAsync(VoiceDictationRequest request, CancellationToken cancellationToken = default)
        {
            CaptureCount++;
            LastRequest = request;
            return Task.FromResult(NextResult);
        }

        public void CancelActiveCapture()
        {
            CancelCount++;
        }
    }
}
'@

try {
    Assert-That (Test-Path -LiteralPath $conPtyNativePath -PathType Leaf) 'Missing ConPtyNative.cs'
    Assert-That (Test-Path -LiteralPath $conPtyProcessPath -PathType Leaf) 'Missing ConPtyProcess.cs'
    Assert-That (Test-Path -LiteralPath $fileDoClientPath -PathType Leaf) 'Missing FileDoSessionHostClient.cs'
    Assert-That (Test-Path -LiteralPath $fileDoHostPath -PathType Leaf) 'Missing FileDoSessionHost.cs'
    Assert-That (Test-Path -LiteralPath $fileDoSyncPath -PathType Leaf) 'Missing FileDoSessionSyncCoordinator.cs'
    Assert-That (Test-Path -LiteralPath $terminalSessionPath -PathType Leaf) 'Missing TerminalSession.cs'
    Assert-That (Test-Path -LiteralPath $terminalManagerPath -PathType Leaf) 'Missing TerminalSessionManager.cs'
    Assert-That (Test-Path -LiteralPath $terminalCellPath -PathType Leaf) 'Missing TerminalCell.cs'
    Assert-That (Test-Path -LiteralPath $screenBufferPath -PathType Leaf) 'Missing TerminalScreenBuffer.cs'
    Assert-That (Test-Path -LiteralPath $vtParserPath -PathType Leaf) 'Missing VtAnsiParser.cs'
    Assert-That (Test-Path -LiteralPath $logExporterPath -PathType Leaf) 'Missing TerminalLogExporter.cs'
    Assert-That (Test-Path -LiteralPath $themePalettePath -PathType Leaf) 'Missing TerminalThemePalette.cs'
    Assert-That (Test-Path -LiteralPath $viewportControlPath -PathType Leaf) 'Missing TerminalViewportControl.cs'
    Assert-That (Test-Path -LiteralPath $searchBarPath -PathType Leaf) 'Missing TerminalSearchBar.cs'
    Assert-That (Test-Path -LiteralPath $splitPaneHostPath -PathType Leaf) 'Missing SplitPaneHost.cs'
    Assert-That (Test-Path -LiteralPath $floatingTabWindowPath -PathType Leaf) 'Missing FloatingTabWindow.cs'
    Assert-That (Test-Path -LiteralPath $sessionDeckControlPath -PathType Leaf) 'Missing SessionDeckControl.cs'
    Assert-That (Test-Path -LiteralPath $sessionDeckWindowPath -PathType Leaf) 'Missing SessionDeckWindow.cs'
    Assert-That (Test-Path -LiteralPath $stateDetectorPath -PathType Leaf) 'Missing SessionStateDetector.cs'
    Assert-That (Test-Path -LiteralPath $alertServicePath -PathType Leaf) 'Missing SessionAlertService.cs'
    Assert-That (Test-Path -LiteralPath $safeCloseDialogPath -PathType Leaf) 'Missing SafeCloseSessionDialog.cs'
    Assert-That (Test-Path -LiteralPath $referenceRouterPath -PathType Leaf) 'Missing ITerminalReferenceRouter.cs'
    Assert-That (Test-Path -LiteralPath $linkDetectorPath -PathType Leaf) 'Missing TerminalLinkDetector.cs'
    Assert-That (Test-Path -LiteralPath $externalLauncherPath -PathType Leaf) 'Missing ExternalTerminalLauncher.cs'
    Assert-That (Test-Path -LiteralPath $voiceReplyBarPath -PathType Leaf) 'Missing TerminalVoiceReplyBar.cs'
    Assert-That (Test-Path -LiteralPath $surfaceHostAdapterPath -PathType Leaf) 'Missing TerminalSurfaceHostAdapter.cs'
    Assert-That (Test-Path -LiteralPath $workerLaunchPolicyPath -PathType Leaf) 'Missing WorkerDeckLaunchPolicy.cs'
    Assert-That (Test-Path -LiteralPath $deckModulePath -PathType Leaf) 'Missing TerminalDeckModule.cs'
    Assert-That (Test-Path -LiteralPath $richSurfaceHostPath -PathType Leaf) 'Missing IRichSurfaceHost.cs'
    Assert-That (Test-Path -LiteralPath $uikitNupkgPath -PathType Leaf) 'Missing vendored Sza.UiKit.26.1227.1748.nupkg'
    Assert-That (Test-Path -LiteralPath $modernUiStatePath -PathType Leaf) 'Missing ModernUiState.cs'

    $helperPath = Join-Path $scratch 'TerminalTestHelpers.cs'
    [IO.File]::WriteAllText($helperPath, $helperSource, [Text.UTF8Encoding]::new($false))
    $stateCompilePath = Join-Path $scratch 'ModernUiState.cs'
    [IO.File]::WriteAllText($stateCompilePath, "#nullable enable`n" + [IO.File]::ReadAllText($modernUiStatePath), [Text.UTF8Encoding]::new($false))

    # Compile WPF-backed terminal files with core-only define so host tests stay headless without loading PresentationFramework.
    $themePaletteCorePath = Join-Path $scratch 'TerminalThemePalette.cs'
    $viewportCorePath = Join-Path $scratch 'TerminalViewportControl.cs'
    $searchBarCorePath = Join-Path $scratch 'TerminalSearchBar.cs'
    $splitPaneHostCorePath = Join-Path $scratch 'SplitPaneHost.cs'
    $floatingTabWindowCorePath = Join-Path $scratch 'FloatingTabWindow.cs'
    $sessionDeckControlCorePath = Join-Path $scratch 'SessionDeckControl.cs'
    $sessionDeckWindowCorePath = Join-Path $scratch 'SessionDeckWindow.cs'
    $stateDetectorCorePath = Join-Path $scratch 'SessionStateDetector.cs'
    $alertServiceCorePath = Join-Path $scratch 'SessionAlertService.cs'
    $safeCloseDialogCorePath = Join-Path $scratch 'SafeCloseSessionDialog.cs'
    $voiceReplyBarCorePath = Join-Path $scratch 'TerminalVoiceReplyBar.cs'
    $deckModuleCorePath = Join-Path $scratch 'TerminalDeckModule.cs'
    [IO.File]::WriteAllText($themePaletteCorePath, "#define PQSHELL_TERMINAL_CORE_ONLY`n" + [IO.File]::ReadAllText($themePalettePath), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($viewportCorePath, "#define PQSHELL_TERMINAL_CORE_ONLY`n" + [IO.File]::ReadAllText($viewportControlPath), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($searchBarCorePath, "#define PQSHELL_TERMINAL_CORE_ONLY`n" + [IO.File]::ReadAllText($searchBarPath), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($splitPaneHostCorePath, "#define PQSHELL_TERMINAL_CORE_ONLY`n" + [IO.File]::ReadAllText($splitPaneHostPath), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($floatingTabWindowCorePath, "#define PQSHELL_TERMINAL_CORE_ONLY`n" + [IO.File]::ReadAllText($floatingTabWindowPath), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($sessionDeckControlCorePath, "#define PQSHELL_TERMINAL_CORE_ONLY`n" + [IO.File]::ReadAllText($sessionDeckControlPath), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($sessionDeckWindowCorePath, "#define PQSHELL_TERMINAL_CORE_ONLY`n" + [IO.File]::ReadAllText($sessionDeckWindowPath), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($stateDetectorCorePath, "#define PQSHELL_TERMINAL_CORE_ONLY`n" + [IO.File]::ReadAllText($stateDetectorPath), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($alertServiceCorePath, "#define PQSHELL_TERMINAL_CORE_ONLY`n" + [IO.File]::ReadAllText($alertServicePath), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($safeCloseDialogCorePath, "#define PQSHELL_TERMINAL_CORE_ONLY`n" + [IO.File]::ReadAllText($safeCloseDialogPath), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($voiceReplyBarCorePath, "#define PQSHELL_TERMINAL_CORE_ONLY`n" + [IO.File]::ReadAllText($voiceReplyBarPath), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($deckModuleCorePath, "#define PQSHELL_TERMINAL_CORE_ONLY`n" + [IO.File]::ReadAllText($deckModulePath), [Text.UTF8Encoding]::new($false))

    # Compile all 25 Terminal files (12 in core-only mode) + IRichSurfaceHost + ModernUiState + test helper once in memory (fast, no MSBuild subprocess).
    $savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
    $env:PQSHELL_FILEDO_DISABLE = '1'
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $repoRoot -ScratchDir $scratch
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $repoRoot
    $refDlls = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')) + @($feSupport.AssemblyPath, $atomicSupport.AssemblyPath)
    $null = Add-Type -Path @(
        $feSupport.BridgeSourcePath,
        $conPtyNativePath,
        $conPtyProcessPath,
        $fileDoClientPath,
        $fileDoHostPath,
        $fileDoSyncPath,
        $terminalSessionPath,
        $terminalManagerPath,
        $terminalCellPath,
        $screenBufferPath,
        $vtParserPath,
        $logExporterPath,
        $themePaletteCorePath,
        $viewportCorePath,
        $searchBarCorePath,
        $splitPaneHostCorePath,
        $floatingTabWindowCorePath,
        $sessionDeckControlCorePath,
        $sessionDeckWindowCorePath,
        $stateDetectorCorePath,
        $alertServiceCorePath,
        $safeCloseDialogCorePath,
        $referenceRouterPath,
        $linkDetectorPath,
        $externalLauncherPath,
        $voiceReplyBarCorePath,
        $richSurfaceHostPath,
        $surfaceHostAdapterPath,
        $workerLaunchPolicyPath,
        $deckModuleCorePath,
        $stateCompilePath,
        $helperPath
    ) -ReferencedAssemblies $refDlls -IgnoreWarnings

    $nativeText = [IO.File]::ReadAllText($conPtyNativePath)
    $processText = [IO.File]::ReadAllText($conPtyProcessPath)
    $allTerminalFiles = @(
        $conPtyNativePath,
        $conPtyProcessPath,
        $fileDoClientPath,
        $fileDoHostPath,
        $fileDoSyncPath,
        $terminalSessionPath,
        $terminalManagerPath,
        $terminalCellPath,
        $screenBufferPath,
        $vtParserPath,
        $logExporterPath
    )
    $wpfTerminalFiles = @(
        $themePalettePath,
        $viewportControlPath,
        $searchBarPath
    )

    Run-Case '1. Win32 ConPTY P/Invoke contract, kernel32.dll only, zero unsafe, COORD and env block' {
        $negImports = @(Find-DllImports '[DllImport("winpty.dll", SetLastError = true)] internal static extern int X();')
        Assert-That ($negImports.Count -eq 1 -and $negImports[0] -eq 'winpty.dll') 'DLL import guard negative self-check failed'

        foreach ($path in $allTerminalFiles) {
            $code = Remove-CsComments ([IO.File]::ReadAllText($path))
            Assert-That ($code -notmatch '\bunsafe\b') "Forbidden unsafe keyword in $([IO.Path]::GetFileName($path))"
            $imports = @(Find-DllImports $code)
            foreach ($dll in $imports) {
                Assert-That ($dll -ieq 'kernel32.dll') "Third-party/non-kernel32 DllImport '$dll' in $([IO.Path]::GetFileName($path))"
            }
        }

        foreach ($api in @(
            'CreatePseudoConsole',
            'ResizePseudoConsole',
            'ClosePseudoConsole',
            'InitializeProcThreadAttributeList',
            'UpdateProcThreadAttribute',
            'PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE',
            'CreatePipe',
            'CreateProcessW'
        )) {
            Assert-That ($nativeText.Contains($api)) "ConPtyNative.cs missing '$api'"
            if ($api -ne 'ClosePseudoConsole') {
                Assert-That ($processText.Contains($api)) "ConPtyProcess.cs missing '$api'"
            }
        }
        Assert-That ($processText.Contains('SafePseudoConsoleHandle')) 'ConPtyProcess.cs must own the pseudo-console via SafePseudoConsoleHandle'

        Assert-That ($processText -match 'UpdateProcThreadAttribute\(\s*attributeList,\s*0,\s*\(IntPtr\)ConPtyNative\.PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,\s*hPc,\s*\(IntPtr\)IntPtr\.Size') `
            'UpdateProcThreadAttribute must pass hPC directly as lpValue with size IntPtr.Size'
        Assert-That ($nativeText -match 'STARTF_USESTDHANDLES\s*=\s*0x00000100') 'ConPtyNative.cs missing STARTF_USESTDHANDLES = 0x00000100'
        Assert-That ($processText.Contains('dwFlags = ConPtyNative.STARTF_USESTDHANDLES')) 'ConPtyProcess.cs must set STARTF_USESTDHANDLES so redirected parent pipes do not swallow child output (CANONR-1288)'
        Assert-That ($processText.Contains('hStdOutput = IntPtr.Zero') -and $processText.Contains('hStdError = IntPtr.Zero') -and $processText.Contains('hStdInput = IntPtr.Zero')) `
            'ConPtyProcess.cs must zero hStdInput/hStdOutput/hStdError under STARTF_USESTDHANDLES'

        Assert-That ([PQShell.Modern.Terminal.Tests.NativeContractProbe]::CoordSize -eq 4) 'COORD struct size must be 4 bytes'
        Assert-That ([PQShell.Modern.Terminal.Tests.NativeContractProbe]::PseudoConsoleAttribute -eq [uint32]0x00020016) `
            'PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE must be 0x00020016'
        $packed = [PQShell.Modern.Terminal.Tests.NativeContractProbe]::Validate(120, 30)
        Assert-That ($packed -eq ((120 -shl 16) -bor 30)) "Unexpected ValidateDimensions result: $packed"

        foreach ($bad in @(@(0, 30), @(-1, 10), @(80, 0), @(40000, 24))) {
            $threw = $false
            try { $null = [PQShell.Modern.Terminal.Tests.NativeContractProbe]::Validate($bad[0], $bad[1]) }
            catch [ArgumentOutOfRangeException] { $threw = $true }
            Assert-That $threw "ValidateDimensions($($bad[0]), $($bad[1])) must throw ArgumentOutOfRangeException"
        }

        $overrides = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
        $overrides['PQSHELL_TEST_KEY'] = 'hello'
        $envBytes = [PQShell.Modern.Terminal.Tests.NativeContractProbe]::BuildEnvBlock($overrides, $true)
        $envText = [Text.Encoding]::Unicode.GetString($envBytes)
        Assert-That ($envText.EndsWith("`0`0")) 'Unicode environment block must end with double NUL'
        $entries = @($envText.TrimEnd("`0") -split "`0")
        if ([string]::IsNullOrEmpty($env:PYTHONUTF8)) {
            Assert-That ($entries -contains 'PYTHONUTF8=1') 'Env block missing PYTHONUTF8=1 default'
        } else {
            Assert-That ($entries -contains "PYTHONUTF8=$($env:PYTHONUTF8)") 'Env block did not preserve inherited PYTHONUTF8'
        }
        if ([string]::IsNullOrEmpty($env:TERM)) {
            Assert-That ($entries -contains 'TERM=xterm-256color') 'Env block missing TERM=xterm-256color default'
        } else {
            Assert-That ($entries -contains "TERM=$($env:TERM)") 'Env block did not preserve inherited TERM'
        }
        Assert-That ($entries -contains 'PQSHELL_TEST_KEY=hello') 'Env block missing custom override'
    }

    Run-Case '2. Invariant 11 zero-network-port guard, W3-colour/zero-WPF guard, and untouched legacy vbproj' {
        $negNet = @(Find-NetworkApiHits 'var l = new TcpListener(IPAddress.Loopback, 0);')
        Assert-That ($negNet.Count -ge 2) 'Network guard negative self-check failed'

        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxWpfWinForms = [regex]::new('\bSystem\.Windows(?:\.Controls|\.Forms|\.Media)?\b')
        Assert-That ($rxW3Colour.IsMatch('var c = "#AABBCC";')) 'W3-colour negative self-check failed'
        Assert-That ($rxWpfWinForms.IsMatch('using System.Windows.Controls;')) 'WPF/WinForms negative self-check failed'

        foreach ($path in $allTerminalFiles) {
            $raw = [IO.File]::ReadAllText($path)
            $name = [IO.Path]::GetFileName($path)
            $netHits = @(Find-NetworkApiHits $raw)
            Assert-That ($netHits.Count -eq 0) "$name uses forbidden network/socket API(s): $($netHits -join ', ')"
            $code = Remove-CsComments $raw
            Assert-That (-not $rxW3Colour.IsMatch($code)) "$name contains forbidden W3-colour literal"
            Assert-That (-not $rxWpfWinForms.IsMatch($code)) "$name must stay decoupled from WPF/WinForms"
        }

        $legacyText = [IO.File]::ReadAllText($legacyVbproj)
        Assert-That ($legacyText -cnotmatch 'ConPty') 'Legacy PQShell.vbproj must remain untouched'
    }

    Run-Case '3. Session grouping metadata, queries, and split UTF-8 Cyrillic/Ukrainian streaming decode' {
        $hosts = [Collections.Generic.List[PQShell.Modern.Terminal.Tests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new()
            $hosts.Add($h)
            return $h
        }

        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        try {
            $specs = @(
                @{ id = 's-agent';  proj = 'canon';   type = [PQShell.Modern.Terminal.TerminalSessionType]::Agent;  title = 'Planner'; cwd = 'P:\WEB\sza-unified-rules'; cmd = 'claude' },
                @{ id = 's-worker'; proj = 'canon';   type = [PQShell.Modern.Terminal.TerminalSessionType]::Worker; title = 'Worker 1'; cwd = 'P:\WEB\sza-unified-rules'; cmd = 'pwsh -File pq.ps1' },
                @{ id = 's-build';  proj = 'fms-win'; type = [PQShell.Modern.Terminal.TerminalSessionType]::Build;  title = 'Win Build'; cwd = 'P:\FMS\Win'; cmd = 'dotnet build' },
                @{ id = 's-shell';  proj = 'fms-win'; type = [PQShell.Modern.Terminal.TerminalSessionType]::Shell;  title = 'Shell'; cwd = 'P:\FMS\Win'; cmd = 'pwsh' }
            )
            foreach ($s in $specs) {
                $req = [PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                    SessionId        = $s.id
                    ProjectKey       = $s.proj
                    SessionType      = $s.type
                    Title            = $s.title
                    WorkingDirectory = $s.cwd
                    Command          = $s.cmd
                }
                $null = $mgr.CreateAndStartSession($req)
            }

            Assert-That ($mgr.Count -eq 4) "Expected 4 sessions, got $($mgr.Count)"
            Assert-That ($mgr.GetAllSessions().Count -eq 4) 'GetAllSessions count mismatch'
            Assert-That ($mgr.GetActiveSessions().Count -eq 4) 'GetActiveSessions count mismatch'
            Assert-That ($mgr.GetSessionsByProject('CANON').Count -eq 2) 'Project query must be case-insensitive'
            Assert-That ($mgr.GetSessionsByProject('fms-win').Count -eq 2) 'Expected 2 fms-win sessions'
            Assert-That ($mgr.GetSessionsByType([PQShell.Modern.Terminal.TerminalSessionType]::Worker).Count -eq 1) 'Expected 1 Worker session'
            Assert-That ($mgr.GroupByProject().Count -eq 2) 'Expected 2 project groups'
            Assert-That ($mgr.GroupByType().Count -eq 4) 'Expected 4 type groups'

            $agent = $mgr.GetSession('s-agent')
            Assert-That ($agent.Metadata.WorkingDirectory -eq 'P:\WEB\sza-unified-rules' -and $agent.Metadata.Command -eq 'claude') 'Metadata mismatch'
            $agent.UpdateTitle('Planner Updated')
            Assert-That ($agent.Metadata.Title -eq 'Planner Updated') 'UpdateTitle did not update metadata'

            # Split multi-byte UTF-8 Cyrillic/Ukrainian bytes mid-character across chunks.
            $original = "Привіт, світ! Привет"
            $allBytes = [Text.Encoding]::UTF8.GetBytes($original)
            $mirror = [PQShell.Modern.Terminal.Tests.RecordingTerminalMirror]::new()
            $sub = $mgr.SubscribeMirror('s-agent', $mirror)
            try {
                # Feed 1-byte and 3-byte slices to force multi-byte splits on Cyrillic characters.
                $pos = 0
                while ($pos -lt $allBytes.Length) {
                    $take = if (($pos % 2) -eq 0) { 1 } else { 3 }
                    if ($pos + $take -gt $allBytes.Length) { $take = $allBytes.Length - $pos }
                    $slice = [byte[]]::new($take)
                    [Array]::Copy($allBytes, $pos, $slice, 0, $take)
                    $hosts[0].EmitOutput($slice)
                    $pos += $take
                }
                $decoded = ($mirror.Chunks | ForEach-Object { $_.Text }) -join ''
                Assert-That ($decoded -ceq $original) "Split UTF-8 decode mismatch: expected '$original', got '$decoded'"
                Assert-That (-not $decoded.Contains([char]0xFFFD)) 'Decoded output must not contain replacement char U+FFFD'
            }
            finally {
                $sub.Dispose()
            }
        }
        finally {
            $mgr.Dispose()
        }
    }

    Run-Case '4. Live resize, UTF-8 input without BOM, graceful Ctrl+C stop, timeout restore, and forced terminate' {
        $hosts = [Collections.Generic.List[PQShell.Modern.Terminal.Tests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new()
            $hosts.Add($h)
            return $h
        }

        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        try {
            $s1 = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId  = 'graceful'
                ProjectKey = 'canon'
                Command    = 'pwsh'
            })
            $h1 = $hosts[0]

            $mgr.ResizeSession('graceful', 160, 48)
            Assert-That ($s1.Columns -eq 160 -and $s1.Rows -eq 48 -and $h1.Columns -eq 160 -and $h1.Rows -eq 48 -and $h1.ResizeCount -eq 1) `
                'Resize did not propagate to host and session'

            $badResize = $false
            try { $mgr.ResizeSession('graceful', 0, 20) } catch [ArgumentOutOfRangeException] { $badResize = $true }
            Assert-That $badResize 'Resize(0, 20) must throw ArgumentOutOfRangeException'

            $s1.WriteInput("привіт`n")
            Assert-That ($h1.WrittenBytes.Count -eq 1) 'Expected 1 input write'
            $expectedUtf8 = [Text.Encoding]::UTF8.GetBytes("привіт`n")
            Assert-That ($h1.WrittenBytes[0].Length -eq $expectedUtf8.Length) 'WriteInput must encode UTF-8 without BOM'
            $decodedIn = [Text.Encoding]::UTF8.GetString($h1.WrittenBytes[0])
            Assert-That ($decodedIn -ceq "привіт`n") "Input text mismatch: $decodedIn"

            $h1.ExitOnCtrlC = $true
            $stopped = $mgr.StopSessionGracefullyAsync('graceful', [TimeSpan]::FromMilliseconds(500), $false).GetAwaiter().GetResult()
            Assert-That ($stopped -and $h1.CtrlCCount -eq 1 -and $h1.TerminateCount -eq 0) 'Graceful stop should send Ctrl+C and exit without Terminate'
            Assert-That ($s1.State -eq [PQShell.Modern.Terminal.TerminalSessionState]::Exited -and $s1.ExitCode -eq 0) `
                "Expected Exited/0 after graceful stop, got $($s1.State)/$($s1.ExitCode)"

            # Second session ignores Ctrl+C: non-forced timeout returns false and restores Running; Terminate forces end.
            $s2 = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId  = 'stubborn'
                ProjectKey = 'canon'
                Command    = 'pwsh'
            })
            $h2 = $hosts[1]
            $h2.ExitOnCtrlC = $false

            $stopped2 = $mgr.StopSessionGracefullyAsync('stubborn', [TimeSpan]::FromMilliseconds(60), $false).GetAwaiter().GetResult()
            Assert-That ((-not $stopped2) -and $h2.CtrlCCount -eq 1 -and $h2.TerminateCount -eq 0) 'Timeout without force must return false without Terminate'
            Assert-That ($s2.State -eq [PQShell.Modern.Terminal.TerminalSessionState]::Running) `
                "Expected Running restored after graceful timeout, got $($s2.State)"

            $mgr.TerminateSession('stubborn', 9, 'forced')
            Assert-That ($s2.State -eq [PQShell.Modern.Terminal.TerminalSessionState]::Terminated -and $s2.ExitCode -eq 9 -and $h2.TerminateCount -eq 1) `
                "Expected Terminated/9, got $($s2.State)/$($s2.ExitCode)"
            $mgr.TerminateSession('stubborn', 99, 'repeat')
            Assert-That ($h2.TerminateCount -eq 1 -and $s2.ExitCode -eq 9) 'Repeat Terminate must be idempotent'
        }
        finally {
            $mgr.Dispose()
        }
    }

    Run-Case '5. Background persistence across UI tab/window detach and live remove guard' {
        $hosts = [Collections.Generic.List[PQShell.Modern.Terminal.Tests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new()
            $hosts.Add($h)
            return $h
        }

        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        try {
            $s = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId  = 'bg-1'
                ProjectKey = 'canon'
                Command    = 'pwsh'
            })
            $h = $hosts[0]

            $mgr.AttachUi('bg-1', 'tab-1')
            $mgr.AttachUi('bg-1', 'float-1')
            Assert-That ($s.AttachedUiCount -eq 2 -and -not $s.IsDetached) 'Expected 2 attached UI views'

            $mgr.DetachUi('bg-1', 'tab-1')
            Assert-That ($s.AttachedUiCount -eq 1 -and -not $s.IsDetached) 'Expected 1 attached UI view after tab close'

            $mgr.DetachAllFromView('float-1')
            Assert-That ($s.AttachedUiCount -eq 0 -and $s.IsDetached -and $s.IsAlive -and $h.IsRunning) `
                'Detaching all UI views must keep session alive and running in background'
            Assert-That ($mgr.GetDetachedSessions().Count -eq 1) 'GetDetachedSessions must report bg-1'

            $h.EmitUtf8("line-while-detached`n")

            $refused = $false
            try { $null = $mgr.RemoveSession('bg-1', $false) } catch [InvalidOperationException] { $refused = $true }
            Assert-That $refused 'RemoveSession(terminateIfRunning: false) must refuse removing a live detached session'

            $mgr.AttachUi('bg-1', 'tab-2')
            Assert-That ($s.AttachedUiCount -eq 1 -and -not $s.IsDetached) 'Re-attach should clear IsDetached'
            $snap = $s.GetSnapshot()
            $recentText = ($snap.RecentChunks | ForEach-Object { $_.Text }) -join ''
            Assert-That ($recentText.Contains('line-while-detached')) 'Output emitted while detached must persist in snapshot RecentChunks'
        }
        finally {
            $mgr.Dispose()
        }
    }

    Run-Case '6. ITerminalSessionMirror snapshot-then-delta sequencing, fault isolation, SubscribeAllMirrors, and replay cap' {
        $hosts = [Collections.Generic.List[PQShell.Modern.Terminal.Tests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new()
            $hosts.Add($h)
            return $h
        }

        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        try {
            $s = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId               = 'm-1'
                ProjectKey              = 'canon'
                Command                 = 'pwsh'
                MirrorReplayBufferBytes = 64
            })
            $h = $hosts[0]

            # Emit 4 x 20-byte chunks (80 bytes > 64-byte cap) so oldest is evicted.
            1..4 | ForEach-Object { $h.EmitUtf8(('A' * 19) + "$_") }

            $badMirror = [PQShell.Modern.Terminal.Tests.RecordingTerminalMirror]::new()
            $badMirror.ThrowOnAll = $true
            $goodMirror = [PQShell.Modern.Terminal.Tests.RecordingTerminalMirror]::new()

            $subBad = $mgr.SubscribeMirror('m-1', $badMirror)
            $subGood = $mgr.SubscribeMirror('m-1', $goodMirror)
            try {
                Assert-That ($goodMirror.Snapshots.Count -eq 1) 'Mirror must receive exactly one initial snapshot'
                $snap = $goodMirror.Snapshots[0]
                Assert-That ($snap.RecentChunks.Count -eq 3) "Replay buffer cap 64 should retain 3 x 20-byte chunks, got $($snap.RecentChunks.Count)"
                Assert-That ($snap.RecentChunks[0].Text.EndsWith('2') -and $snap.RecentChunks[2].Text.EndsWith('4')) `
                    'Oldest chunk must be evicted first'

                $h.EmitUtf8('delta-1')
                $s.Resize(100, 40)
                $s.WriteInput('echo ok', 'test')
                $h.SimulateExit(0)

                Assert-That ($goodMirror.Chunks.Count -eq 1 -and $goodMirror.Resizes.Count -eq 1 -and
                             $goodMirror.Inputs.Count -eq 1 -and $goodMirror.States.Count -eq 1) `
                    "Expected 1 chunk/resize/input/state delta, got $($goodMirror.Chunks.Count)/$($goodMirror.Resizes.Count)/$($goodMirror.Inputs.Count)/$($goodMirror.States.Count)"

                $prev = $snap.LatestSequence
                foreach ($seq in $goodMirror.EventSequences) {
                    Assert-That ($seq -gt $prev) "Mirror sequences must strictly increase (> $prev), saw $seq"
                    $prev = $seq
                }
            }
            finally {
                $subBad.Dispose()
                $subGood.Dispose()
            }

            $countBefore = $goodMirror.States.Count
            $s2 = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId  = 'm-2'
                ProjectKey = 'canon'
                Command    = 'pwsh'
            })
            Assert-That ($goodMirror.States.Count -eq $countBefore) 'Disposed mirror subscription must receive no further events'

            # SubscribeAllMirrors covers existing and subsequently created sessions.
            $allMirror = [PQShell.Modern.Terminal.Tests.RecordingTerminalMirror]::new()
            $subAll = $mgr.SubscribeAllMirrors($allMirror)
            try {
                Assert-That ($allMirror.Snapshots.Count -eq 2) "SubscribeAllMirrors must snapshot both existing sessions, got $($allMirror.Snapshots.Count)"
                $s3 = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                    SessionId  = 'm-3'
                    ProjectKey = 'fms-win'
                    Command    = 'pwsh'
                })
                Assert-That ($allMirror.Snapshots.Count -eq 3) "SubscribeAllMirrors must auto-snapshot new session, got $($allMirror.Snapshots.Count)"
                $hosts[2].EmitUtf8('from-m3')
                Assert-That (@($allMirror.Chunks | Where-Object { $_.SessionId -eq 'm-3' -and $_.Text -eq 'from-m3' }).Count -eq 1) `
                    'SubscribeAllMirrors must stream chunks from newly created session'
            }
            finally {
                $subAll.Dispose()
            }
        }
        finally {
            $mgr.Dispose()
        }
    }

    Run-Case '7. VtAnsiParser CSI/SGR (16, 256, TrueColor, semantic slots), cursor, erase, scroll region, OSC, split escapes' {
        $buf = [PQShell.Modern.Terminal.TerminalScreenBuffer]::new(40, 10, 100)
        $parser = [PQShell.Modern.Terminal.VtAnsiParser]::new($buf)

        # Feed SGR 16-color, 256-color (semicolon & colon), TrueColor (semicolon & colon), and attributes.
        $seq = "`e[1;31;44mR`e[0m`e[38;5;196;48:5:21mX`e[0m`e[38;2;10;200;40;48:2::20:20:20mT`e[0m`e[3;4;9mA`e[0m"
        # Feed 1 char at a time to exercise split escape sequences across chunk boundaries.
        $chars = $seq.ToCharArray()
        foreach ($ch in $chars) {
            $parser.Feed([string]$ch)
        }

        $cR = $buf.GetCell(0, 0)
        Assert-That ($cR.Text -ceq 'R') "Expected 'R', got '$($cR.Text)'"
        Assert-That (($cR.Style.Attributes -band [PQShell.Modern.Terminal.TerminalCellAttributes]::Bold) -ne 0) 'R must be Bold'
        Assert-That ($cR.Style.Foreground.Kind -eq [PQShell.Modern.Terminal.TerminalColorKind]::Indexed16 -and
                     $cR.Style.Foreground.SemanticSlot -eq [PQShell.Modern.Terminal.TerminalSemanticPaletteSlot]::AnsiRed) 'R FG must be Ansi16 Red'
        Assert-That ($cR.Style.Background.Kind -eq [PQShell.Modern.Terminal.TerminalColorKind]::Indexed16 -and
                     $cR.Style.Background.SemanticSlot -eq [PQShell.Modern.Terminal.TerminalSemanticPaletteSlot]::AnsiBlue) 'R BG must be Ansi16 Blue'

        $cX = $buf.GetCell(0, 1)
        Assert-That ($cX.Text -ceq 'X') "Expected 'X', got '$($cX.Text)'"
        Assert-That ($cX.Style.Foreground.Kind -eq [PQShell.Modern.Terminal.TerminalColorKind]::Indexed256 -and $cX.Style.Foreground.PaletteIndex -eq 196) 'X FG must be Ansi256(196)'
        Assert-That ($cX.Style.Foreground.SemanticSlot -eq [PQShell.Modern.Terminal.TerminalSemanticPaletteSlot]::AnsiBrightRed) "X FG semantic slot mismatch: $($cX.Style.Foreground.SemanticSlot)"
        Assert-That ($cX.Style.Background.Kind -eq [PQShell.Modern.Terminal.TerminalColorKind]::Indexed256 -and $cX.Style.Background.PaletteIndex -eq 21) 'X BG must be Ansi256(21) via colon syntax'

        $cT = $buf.GetCell(0, 2)
        Assert-That ($cT.Text -ceq 'T') "Expected 'T', got '$($cT.Text)'"
        Assert-That ($cT.Style.Foreground.Kind -eq [PQShell.Modern.Terminal.TerminalColorKind]::TrueColor -and
                     $cT.Style.Foreground.R -eq 10 -and $cT.Style.Foreground.G -eq 200 -and $cT.Style.Foreground.B -eq 40) 'T FG TrueColor mismatch'
        Assert-That ($cT.Style.Foreground.SemanticSlot -eq [PQShell.Modern.Terminal.TerminalSemanticPaletteSlot]::AnsiBrightGreen) "T FG semantic slot mismatch: $($cT.Style.Foreground.SemanticSlot)"
        Assert-That ($cT.Style.Foreground.ToSemanticRole() -eq [PQShell.Modern.Terminal.TerminalSemanticPaletteSlot]::Success) 'Green must map to Success role'
        Assert-That ($cT.Style.Background.Kind -eq [PQShell.Modern.Terminal.TerminalColorKind]::TrueColor -and
                     $cT.Style.Background.R -eq 20 -and $cT.Style.Background.SemanticSlot -eq [PQShell.Modern.Terminal.TerminalSemanticPaletteSlot]::Surface) 'T BG TrueColor colon-empty-cs mismatch'

        $cA = $buf.GetCell(0, 3)
        Assert-That ((($cA.Style.Attributes -band [PQShell.Modern.Terminal.TerminalCellAttributes]::Italic) -ne 0) -and
                     (($cA.Style.Attributes -band [PQShell.Modern.Terminal.TerminalCellAttributes]::Underline) -ne 0) -and
                     (($cA.Style.Attributes -band [PQShell.Modern.Terminal.TerminalCellAttributes]::Strikethrough) -ne 0)) 'A missing Italic/Underline/Strikethrough'

        # Cursor positioning, save/restore, and erase operations (EL, ED, ECH, ICH, DCH).
        $parser.Feed("`e[2;1Hhello world`e[2;7H`e[0K`e[2;1H`e[2@>>`e[2;1H`e[1P`e[2;2H`e[2X")
        Assert-That ($buf.GetVisibleLineText(1) -ceq '>  llo') "Unexpected edit line result: '$($buf.GetVisibleLineText(1))'"

        $parser.Feed("`e[4;5H`e7`e[8;20H!`e8*")
        Assert-That ($buf.GetCell(3, 4).Text -ceq '*' -and $buf.GetCell(7, 19).Text -ceq '!') 'DECSC/DECRC cursor save/restore failed'

        # OSC window title (both BEL and ST terminators).
        $parser.Feed("`e]0;PQShell Deck`a")
        Assert-That ($buf.WindowTitle -ceq 'PQShell Deck') "OSC 0 BEL title mismatch: '$($buf.WindowTitle)'"
        $parser.Feed("`e]2;Agent Session`e\")
        Assert-That ($buf.WindowTitle -ceq 'Agent Session') "OSC 2 ST title mismatch: '$($buf.WindowTitle)'"

        # Scroll region (DECSTBM rows 2..4) and SU/SD/RI/IL/DL must keep rows outside region intact.
        $parser.Feed("`e[2J`e[1;1HTOP`e[2;1HL1`e[3;1HL2`e[4;1HL3`e[5;1HBOT")
        $parser.Feed("`e[2;4r`e[4;1H`nL4")
        Assert-That ($buf.GetVisibleLineText(0) -ceq 'TOP' -and
                     $buf.GetVisibleLineText(1) -ceq 'L2' -and
                     $buf.GetVisibleLineText(2) -ceq 'L3' -and
                     $buf.GetVisibleLineText(3) -ceq 'L4' -and
                     $buf.GetVisibleLineText(4) -ceq 'BOT') `
            "Scroll region LF mismatch: [$($buf.GetVisibleLineText(0)),$($buf.GetVisibleLineText(1)),$($buf.GetVisibleLineText(2)),$($buf.GetVisibleLineText(3)),$($buf.GetVisibleLineText(4))]"
        Assert-That ($buf.ScrollbackCount -eq 0) 'Partial scroll region (ScrollTop != 0) must not push to scrollback'

        $parser.Feed("`e[2;1H`eM")
        Assert-That ($buf.GetVisibleLineText(1) -ceq '' -and $buf.GetVisibleLineText(2) -ceq 'L2' -and $buf.GetVisibleLineText(3) -ceq 'L3') 'ReverseIndex inside scroll region failed'

        $parser.Feed("`e[2;1H`e[1M")
        Assert-That ($buf.GetVisibleLineText(1) -ceq 'L2' -and $buf.GetVisibleLineText(2) -ceq 'L3') 'DeleteLines (DL) inside scroll region failed'

        $parser.Feed("`e[1;1H`e[2L")
        # Cursor is outside scroll region, so IL is a no-op.
        Assert-That ($buf.GetVisibleLineText(0) -ceq 'TOP') 'InsertLines outside scroll region must not alter top row'

        $parser.Feed("`e[2;1H`e[1L`e[1S`e[1T")
        Assert-That ($buf.GetVisibleLineText(1) -ceq '' -and $buf.GetVisibleLineText(2) -ceq 'L2') 'IL/SU/SD round-trip mismatch'

        # ED 0/1/2/3 checks.
        $parser.Feed("`e[r`e[2J`e[1;1HAAA`e[2;1HBBB`e[3;1HCCC`e[2;2H`e[0J")
        Assert-That ($buf.GetVisibleLineText(0) -ceq 'AAA' -and $buf.GetVisibleLineText(1) -ceq 'B' -and $buf.GetVisibleLineText(2) -ceq '') 'ED 0 mismatch'
        $parser.Feed("`e[2;1H`e[1J")
        Assert-That ($buf.GetVisibleLineText(0) -ceq '' -and $buf.GetVisibleLineText(1) -ceq '') 'ED 1 mismatch'
        1..15 | ForEach-Object { $parser.Feed("line-$_`r`n") }
        Assert-That ($buf.ScrollbackCount -gt 0) 'Expected scrollback lines before ED 3'
        $parser.Feed("`e[3J")
        Assert-That ($buf.ScrollbackCount -eq 0) 'ED 3 must clear scrollback'
    }

    Run-Case '8. Alternate screen buffer transitions (CSI ?1049h/?1049l, ?47, ?1047) and scrollback isolation' {
        $buf = [PQShell.Modern.Terminal.TerminalScreenBuffer]::new(30, 5, 100)
        $parser = [PQShell.Modern.Terminal.VtAnsiParser]::new($buf)

        1..8 | ForEach-Object { $parser.Feed("primary-$_`r`n") }
        $sbBefore = $buf.ScrollbackCount
        Assert-That ($sbBefore -eq 4) "Expected 4 scrollback lines, got $sbBefore"
        $parser.Feed("`e[3;7HMENU")
        $curRowBefore = $buf.CursorRow
        $curColBefore = $buf.CursorColumn
        $null = $buf.ConsumeDirtyState()

        $parser.Feed("`e[?1049;25l")
        # Multi-parameter private mode ?1049l stays primary; test ?1049h + ?25l properly.
        $parser.Feed("`e[?1049h`e[?25l")
        Assert-That ($buf.IsAlternateScreen -and -not $buf.CursorVisible) 'Expected alternate screen active and cursor hidden'
        Assert-That ($buf.HasFullRedrawPending) 'Entering alternate screen must mark full redraw dirty'
        $null = $buf.ConsumeDirtyState()

        $parser.Feed("`e[1;1HTUI-HEADER`r`n`r`n`r`n`r`n`r`n`r`nTUI-BOTTOM")
        Assert-That ($buf.ScrollbackCount -eq $sbBefore) 'Alternate screen scrolling must not push lines to scrollback'
        Assert-That ($buf.GetVisibleLineText(0).Contains('TUI-BOTTOM') -or $buf.GetVisibleLineText(4).Contains('TUI-BOTTOM')) 'Alternate screen content missing'

        $parser.Feed("`e[?1049l`e[?25h")
        Assert-That ((-not $buf.IsAlternateScreen) -and $buf.CursorVisible) 'Expected return to primary screen with cursor visible'
        Assert-That ($buf.HasFullRedrawPending) 'Exiting alternate screen must mark full redraw dirty'
        Assert-That ($buf.CursorRow -eq $curRowBefore -and $buf.CursorColumn -eq $curColBefore) 'Primary cursor must be restored after ?1049l'
        Assert-That ($buf.GetVisibleLineText(2).Contains('MENU')) 'Primary screen content must be preserved across alternate screen'
        Assert-That ($buf.ScrollbackCount -eq $sbBefore) 'Scrollback count must remain unchanged across alternate screen'

        # Verify ?47 (preserve alt) vs ?1047 (clear alt)
        $parser.Feed("`e[?47h")
        Assert-That ($buf.IsAlternateScreen -and $buf.GetVisibleLineText(4).Contains('TUI-BOTTOM')) '?47h must keep prior alternate content'
        $parser.Feed("`e[?47l`e[?1047h")
        Assert-That ($buf.IsAlternateScreen -and $buf.GetVisibleLineText(4) -ceq '') '?1047h must clear alternate screen'
        $parser.Feed("`e[?1047l")
        Assert-That (-not $buf.IsAlternateScreen) '?1047l must exit alternate screen'
    }

    Run-Case '9. Streaming UTF-8 Cyrillic/Ukrainian and wide CJK/emoji split decoding, wrap, overwrite, combining' {
        $buf = [PQShell.Modern.Terminal.TerminalScreenBuffer]::new(20, 6, 50)
        $parser = [PQShell.Modern.Terminal.VtAnsiParser]::new($buf)

        # Split Cyrillic/Ukrainian UTF-8 bytes 1 byte at a time.
        $cyrillic = 'Привіт, світ! Їєґ ё'
        $cBytes = [Text.Encoding]::UTF8.GetBytes($cyrillic)
        foreach ($b in $cBytes) {
            $parser.Feed([byte[]]@($b))
        }
        $line0 = $buf.GetVisibleLineText(0)
        Assert-That ($line0 -ceq $cyrillic) "Split Cyrillic mismatch: expected '$cyrillic', got '$line0'"
        Assert-That (-not $line0.Contains([char]0xFFFD)) 'Split Cyrillic must not produce U+FFFD'

        # Split wide CJK + emoji bytes across 1-byte and 2-byte slices.
        $parser.Feed("`r`n")
        $wide = '漢字🚀'
        $wBytes = [Text.Encoding]::UTF8.GetBytes($wide)
        $pos = 0
        while ($pos -lt $wBytes.Length) {
            $take = if (($pos % 2) -eq 0) { 1 } else { 2 }
            if ($pos + $take -gt $wBytes.Length) { $take = $wBytes.Length - $pos }
            $slice = [byte[]]::new($take)
            [Array]::Copy($wBytes, $pos, $slice, 0, $take)
            $parser.Feed($slice)
            $pos += $take
        }
        Assert-That ($buf.GetCell(1, 0).IsWideLeading -and $buf.GetCell(1, 1).IsWideContinuation) 'First CJK char must occupy 2 columns'
        Assert-That ($buf.GetCell(1, 2).IsWideLeading -and $buf.GetCell(1, 3).IsWideContinuation) 'Second CJK char must occupy 2 columns'
        Assert-That ($buf.GetCell(1, 4).IsWideLeading -and $buf.GetCell(1, 5).IsWideContinuation) 'Emoji must occupy 2 columns'
        Assert-That ($buf.GetVisibleLineText(1) -ceq $wide) "Wide line text mismatch: expected '$wide', got '$($buf.GetVisibleLineText(1))'"

        # Boundary wrap when wide char starts at last column (col 19 of 20).
        $parser.Feed("`e[3;20H漢")
        Assert-That ($buf.GetCell(2, 19).Text -ceq ' ') 'Last column before wrapped wide char must be blank'
        Assert-That ($buf.GetCell(3, 0).IsWideLeading -and $buf.GetCell(3, 1).IsWideContinuation -and $buf.GetCell(3, 0).Text -ceq '漢') 'Wide char at last column must wrap cleanly'

        # Overwriting continuation cell breaks the leading wide char cleanly.
        $parser.Feed("`e[4;2Hx")
        Assert-That ($buf.GetCell(3, 0).Text -ceq ' ' -and $buf.GetCell(3, 1).Text -ceq 'x') 'Overwriting wide continuation cell must blank its leading partner'

        # Combining acute accent attaches to preceding Cyrillic letter without advancing cursor.
        $parser.Feed("`e[5;1Hа`u{0301}б")
        Assert-That ($buf.GetCell(4, 0).Text -ceq "а`u{0301}" -and $buf.GetCell(4, 1).Text -ceq 'б') 'Combining mark must attach to previous cell'
    }

    Run-Case '10. TerminalScrollbackLines persistence, 10k scrollback cap, dynamic shrink, and thread-safe dirty lines' {
        # ModernUiStateStore default, normalization, clamping, persistence, and backward compat.
        $stateDir = Join-Path $scratch 'ui-state-scrollback'
        $null = [IO.Directory]::CreateDirectory($stateDir)
        $legacyShape = '{"SchemaVersion":1,"Theme":"Dark","Density":"Compact","AutoRefresh":true,"ConsoleHeight":180,"ConsoleCollapsed":false}'
        [IO.File]::WriteAllText((Join-Path $stateDir 'modern-ui-state.json'), $legacyShape, [Text.UTF8Encoding]::new($false))

        $loadedLegacy = [PQShell.Modern.State.ModernUiStateStore]::Load($stateDir)
        Assert-That ($loadedLegacy.TerminalScrollbackLines -eq 10000) "Missing TerminalScrollbackLines must default to 10000, got $($loadedLegacy.TerminalScrollbackLines)"

        $loadedLegacy.TerminalScrollbackLines = 25000
        [PQShell.Modern.State.ModernUiStateStore]::Save($loadedLegacy, $stateDir)
        $reloaded = [PQShell.Modern.State.ModernUiStateStore]::Load($stateDir)
        Assert-That ($reloaded.TerminalScrollbackLines -eq 25000) "Persisted TerminalScrollbackLines mismatch: $($reloaded.TerminalScrollbackLines)"

        Assert-That ([PQShell.Modern.State.ModernUiStateStore]::NormalizeTerminalScrollbackLines(0) -eq 10000) '0 must normalize to 10000'
        Assert-That ([PQShell.Modern.State.ModernUiStateStore]::NormalizeTerminalScrollbackLines(10) -eq 100) '10 must clamp to 100'
        Assert-That ([PQShell.Modern.State.ModernUiStateStore]::NormalizeTerminalScrollbackLines(999999) -eq 200000) '999999 must clamp to 200000'

        # 10,000-line scrollback cap enforcement (push 10,050 lines -> keep newest 10,000).
        $buf = [PQShell.Modern.Terminal.TerminalScreenBuffer]::new(24, 5, [PQShell.Modern.Terminal.TerminalScreenBuffer]::DefaultScrollbackLines)
        Assert-That ($buf.ScrollbackCapacity -eq 10000) 'Default scrollback capacity must be 10000'
        $sbFeed = [Text.StringBuilder]::new(140000)
        for ($i = 1; $i -le 10050; $i++) {
            $null = $sbFeed.Append("L$i`r`n")
        }
        $parser = [PQShell.Modern.Terminal.VtAnsiParser]::new($buf)
        $parser.Feed($sbFeed.ToString())
        Assert-That ($buf.ScrollbackCount -eq 10000) "Scrollback must cap at 10000, got $($buf.ScrollbackCount)"
        $oldest = $buf.GetScrollbackLine(0).GetPlainText($true)
        $newest = $buf.GetScrollbackLine(9999).GetPlainText($true)
        Assert-That ($oldest -ceq 'L47') "Oldest retained line expected 'L47', got '$oldest'"
        Assert-That ($newest -ceq 'L10046') "Newest scrollback line expected 'L10046', got '$newest'"

        # Dynamic shrink keeps newest N lines.
        $buf.SetScrollbackCapacity(20)
        Assert-That ($buf.ScrollbackCount -eq 20) "Shrink to 20 failed: $($buf.ScrollbackCount)"
        Assert-That ($buf.GetScrollbackLine(0).GetPlainText($true) -ceq 'L10027' -and
                     $buf.GetScrollbackLine(19).GetPlainText($true) -ceq 'L10046') 'Shrunk scrollback must retain newest 20 lines'

        # Dirty-line invalidation and concurrent producer/consumer safety.
        $null = $buf.ConsumeDirtyState()
        Assert-That (-not $buf.HasDirtyLines) 'Dirty lines must be clear after ConsumeDirtyState'
        $parser.Feed("`e[2;1HDIRTY")
        $peeked = $buf.PeekDirtyLines()
        Assert-That ($peeked.Length -eq 1 -and $peeked[0] -eq 1) "Expected only row 1 dirty, got: $($peeked -join ',')"
        $consumed = $buf.ConsumeDirtyState()
        Assert-That ((-not $consumed.FullRedraw) -and $consumed.DirtyRows.Length -eq 1 -and $consumed.DirtyRows[0] -eq 1) 'ConsumeDirtyState mismatch'
        Assert-That (-not $buf.HasDirtyLines) 'HasDirtyLines must be false after consume'

        # Parallel write + dirty consumption + snapshot reads must stay exception-free.
        $concurrentBuf = [PQShell.Modern.Terminal.TerminalScreenBuffer]::new(40, 10, 500)
        $concurrentParser = [PQShell.Modern.Terminal.VtAnsiParser]::new($concurrentBuf)
        [PQShell.Modern.Terminal.Tests.NativeContractProbe]::RunConcurrentStress($concurrentBuf, $concurrentParser, 400)
        Assert-That ($concurrentBuf.ScrollbackCount -le 500) 'Concurrent scrollback exceeded cap'
    }

    Run-Case '11. TerminalLogExporter plain text, raw ANSI, raw log buffer, snapshot, Cyrillic, and atomic file write' {
        $rawLog = [PQShell.Modern.Terminal.TerminalRawLogBuffer]::new(2048)
        $buf = [PQShell.Modern.Terminal.TerminalScreenBuffer]::new(40, 6, 100)
        $parser = [PQShell.Modern.Terminal.VtAnsiParser]::new($buf, $rawLog)

        $rawInput = "`e]0;Title`a`e[1;32mOK`e[0m Привіт `e[38;2;200;50;50mПомилка`e[0m`r`n`e[38;5;208mWarn`e[0m 256`r`n"
        $parser.Feed($rawInput)

        $plain = [PQShell.Modern.Terminal.TerminalLogExporter]::Export($buf, [PQShell.Modern.Terminal.TerminalLogFormat]::PlainText, $rawLog)
        Assert-That (-not $plain.Contains("`e")) 'PlainText export must strip all ANSI escape sequences'
        Assert-That ($plain.Contains('OK Привіт Помилка') -and $plain.Contains('Warn 256')) "PlainText content mismatch: '$plain'"

        $rawFromLog = [PQShell.Modern.Terminal.TerminalLogExporter]::Export($buf, [PQShell.Modern.Terminal.TerminalLogFormat]::RawAnsi, $rawLog)
        Assert-That ($rawFromLog -ceq $rawInput) 'RawAnsi export with TerminalRawLogBuffer must preserve raw ANSI verbatim'

        $rawReconstructed = [PQShell.Modern.Terminal.TerminalLogExporter]::ExportFromBuffer($buf, [PQShell.Modern.Terminal.TerminalLogFormat]::RawAnsi)
        Assert-That ($rawReconstructed.Contains("`e[0;1;32mOK") -and
                     $rawReconstructed.Contains("38;2;200;50;50mПомилка") -and
                     $rawReconstructed.Contains("38;5;208mWarn") -and
                     $rawReconstructed.EndsWith("`e[0m") -eq $false) `
            "Reconstructed RawAnsi mismatch: '$rawReconstructed'"
        Assert-That ([PQShell.Modern.Terminal.TerminalLogExporter]::StripAnsi($rawReconstructed) -ceq $plain) 'Stripping reconstructed RawAnsi must equal PlainText export'

        # RawLogBuffer eviction cap check.
        $smallRaw = [PQShell.Modern.Terminal.TerminalRawLogBuffer]::new(10)
        $smallRaw.Append('123456')
        $smallRaw.Append('7890AB')
        Assert-That ($smallRaw.CharCount -eq 6 -and $smallRaw.DroppedChars -eq 6 -and $smallRaw.GetSnapshotText() -ceq '7890AB') 'RawLogBuffer eviction cap mismatch'

        # ExportFromRawChunks & ExportFromSessionSnapshot.
        $chunksPlain = [PQShell.Modern.Terminal.TerminalLogExporter]::ExportFromRawChunks([string[]]@("`e[31mA`e[0m", 'Б'), [PQShell.Modern.Terminal.TerminalLogFormat]::PlainText)
        Assert-That ($chunksPlain -ceq 'AБ') "ExportFromRawChunks mismatch: '$chunksPlain'"

        $meta = [PQShell.Modern.Terminal.TerminalSessionMetadata]::new('exp-1', 'canon', [PQShell.Modern.Terminal.TerminalSessionType]::Shell, 'Export', 'P:\', 'pwsh', [DateTimeOffset]::UtcNow)
        $snapChunks = [System.Collections.Generic.List[PQShell.Modern.Terminal.TerminalMirrorChunk]]::new()
        $snapChunks.Add([PQShell.Modern.Terminal.TerminalMirrorChunk]::new('exp-1', 1, [DateTimeOffset]::UtcNow, [Text.Encoding]::UTF8.GetBytes("`e[33mЇ`e[0m"), "`e[33mЇ`e[0m"))
        $snap = [PQShell.Modern.Terminal.TerminalSessionSnapshot]::new($meta, [PQShell.Modern.Terminal.TerminalSessionState]::Running, 40, 10, 1, $null, $false, 1, 1, [DateTimeOffset]::UtcNow, $snapChunks)
        Assert-That ([PQShell.Modern.Terminal.TerminalLogExporter]::ExportFromSessionSnapshot($snap, [PQShell.Modern.Terminal.TerminalLogFormat]::PlainText) -ceq 'Ї') 'Snapshot PlainText export mismatch'
        Assert-That ([PQShell.Modern.Terminal.TerminalLogExporter]::ExportFromSessionSnapshot($snap, [PQShell.Modern.Terminal.TerminalLogFormat]::RawAnsi) -ceq "`e[33mЇ`e[0m") 'Snapshot RawAnsi export mismatch'

        # Atomic UTF-8 without BOM file export.
        $outPath = Join-Path $scratch 'exports\session.log'
        [PQShell.Modern.Terminal.TerminalLogExporter]::ExportToFile($buf, $outPath, [PQShell.Modern.Terminal.TerminalLogFormat]::PlainText, $rawLog)
        $bytes = [IO.File]::ReadAllBytes($outPath)
        Assert-That ($bytes.Length -ge 3 -and -not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'Exported log must be UTF-8 without BOM'
        Assert-That ([Text.Encoding]::UTF8.GetString($bytes) -ceq $plain) 'Exported file contents mismatch'
    }

    Run-Case '12. Static W2/W3/W8, zero-hex, zero-unsafe, zero-network, and WPF/Sza.UiKit contract guards on viewport files' {
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
        $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')

        # Negative self-checks.
        Assert-That ($rxW2Control.IsMatch('var x = new Button();')) 'W2-control negative self-check failed'
        Assert-That ($rxW3Colour.IsMatch('var h = "#112233";')) 'W3-colour hex negative self-check failed'
        Assert-That ($rxW3Colour.IsMatch('var b = new SolidColorBrush();')) 'W3-colour brush negative self-check failed'
        Assert-That ($rxW8WinForms.IsMatch('MessageBox.Show("hi");')) 'W8-winforms negative self-check failed'

        foreach ($path in $wpfTerminalFiles) {
            $raw = [IO.File]::ReadAllText($path)
            $name = [IO.Path]::GetFileName($path)
            $code = Remove-CsComments $raw
            $netHits = @(Find-NetworkApiHits $raw)
            Assert-That ($netHits.Count -eq 0) "$name uses forbidden network/socket API(s): $($netHits -join ', ')"
            Assert-That ($code -notmatch '\bunsafe\b') "Forbidden unsafe keyword in $name"
            Assert-That ((@(Find-DllImports $code)).Count -eq 0) "Unexpected DllImport in $name"
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $name"
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $name"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $name"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $name"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour violation in $name"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $name"
            Assert-That ($code -notmatch '\.\.\.') "UI prose in $name must use .. instead of ..."
        }

        $tpText = [IO.File]::ReadAllText($themePalettePath)
        $vpText = [IO.File]::ReadAllText($viewportControlPath)
        $sbText = [IO.File]::ReadAllText($searchBarPath)
        Assert-That ($tpText.Contains('class TerminalThemePalette') -and $tpText.Contains('ThemeResources.Build(') -and $tpText.Contains('MetricResources.Build(') -and $tpText.Contains('PqThemePalette.CreateFrozenBrush(')) `
            'TerminalThemePalette.cs must bridge KitPalette/KitMetrics via ThemeResources/MetricResources/PqThemePalette'
        Assert-That ($vpText.Contains('class TerminalViewportControl : FrameworkElement') -and $vpText.Contains('VisualTreeHelper.GetDpi(') -and $vpText.Contains('InputMethod.SetIsInputMethodEnabled(this, true)') -and $vpText.Contains('KitDialogs.Show(') -and $vpText.Contains('Key.ImeProcessed') -and $vpText.Contains('TerminalViewportAutomationPeer')) `
            'TerminalViewportControl.cs missing required WPF DPI/IME/KitDialogs/automation wiring'
        Assert-That ($sbText.Contains('class TerminalSearchBar : DockPanel') -and $sbText.Contains('new KitTextBox') -and $sbText.Contains('new KitCommandBar(') -and $sbText.Contains('AutomationProperties.SetName(')) `
            'TerminalSearchBar.cs missing required Sza.UiKit chrome/automation wiring'
    }

    Run-Case '13. TerminalThemeTokenTable and TerminalMetricsSnapshot vs Sza.UiKit tokens, WCAG AA, and 100%-200% DPI snapping' {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($uikitNupkgPath)
        try {
            $tokEntry = $zip.GetEntry('content/uikit-tokens.json')
            Assert-That ($null -ne $tokEntry) 'Sza.UiKit nupkg missing content/uikit-tokens.json'
            $sr = [IO.StreamReader]::new($tokEntry.Open())
            $tokensObj = $sr.ReadToEnd() | ConvertFrom-Json
            $sr.Dispose()
        }
        finally {
            $zip.Dispose()
        }

        $parseHex = {
            param([string]$Hex)
            $h = $Hex.TrimStart('#')
            if ($h.Length -eq 8) { $h = $h.Substring(2) }
            $r = [Convert]::ToByte($h.Substring(0, 2), 16)
            $g = [Convert]::ToByte($h.Substring(2, 2), 16)
            $b = [Convert]::ToByte($h.Substring(4, 2), 16)
            return [PQShell.Modern.Terminal.TerminalRgbColor]::new($r, $g, $b)
        }

        foreach ($themeName in @('light', 'dark', 'contrast')) {
            $rolesObj = $tokensObj.themes.$themeName.roles
            $roleNames = [string[]]@($rolesObj.PSObject.Properties.Name)
            $errors = [PQShell.Modern.Terminal.TerminalThemeTokenTable]::ValidateAgainstRoles($roleNames)
            Assert-That ($errors.Count -eq 0) "Theme '$themeName' role validation failed: $($errors -join '; ')"

            $roleMap = [System.Collections.Generic.Dictionary[string, PQShell.Modern.Terminal.TerminalRgbColor]]::new([StringComparer]::Ordinal)
            foreach ($prop in $rolesObj.PSObject.Properties) {
                $roleMap[$prop.Name] = & $parseHex ([string]$prop.Value)
            }

            $isDark = ($themeName -eq 'dark')
            $isHc = ($themeName -eq 'contrast')
            $bgRgb = [PQShell.Modern.Terminal.TerminalThemeTokenTable]::ResolveSlotRgb(
                [PQShell.Modern.Terminal.TerminalSemanticPaletteSlot]::DefaultBackground, $roleMap, $isDark, $isHc, $true)

            foreach ($slot in [Enum]::GetValues([PQShell.Modern.Terminal.TerminalSemanticPaletteSlot])) {
                if ($slot -eq [PQShell.Modern.Terminal.TerminalSemanticPaletteSlot]::DefaultBackground -or
                    $slot -eq [PQShell.Modern.Terminal.TerminalSemanticPaletteSlot]::Surface) {
                    continue
                }
                $fgRgb = [PQShell.Modern.Terminal.TerminalThemeTokenTable]::ResolveSlotRgb($slot, $roleMap, $isDark, $isHc, $false)
                $ratio = [PQShell.Modern.Terminal.TerminalThemeTokenTable]::ComputeContrastRatio($fgRgb, $bgRgb)
                Assert-That ($ratio -ge 4.5) ("Theme '$themeName' slot '$slot' contrast {0:N2}:1 < 4.5:1" -f $ratio)
            }
        }

        # Explicit low-contrast collision must be repaired to >= 4.5:1.
        $darkBg = [PQShell.Modern.Terminal.TerminalRgbColor]::new(24, 24, 24)
        $badFg = [PQShell.Modern.Terminal.TerminalRgbColor]::new(40, 40, 40)
        $fixedFg = [PQShell.Modern.Terminal.TerminalThemeTokenTable]::EnsureWcagAaContrast(
            $badFg, $darkBg, [PQShell.Modern.Terminal.TerminalRgbColor]::new(240, 240, 240), $darkBg, 4.5)
        Assert-That ([PQShell.Modern.Terminal.TerminalThemeTokenTable]::ComputeContrastRatio($fixedFg, $darkBg) -ge 4.5) `
            'EnsureWcagAaContrast must lift colliding foreground to >= 4.5:1'

        # Compact vs Comfortable metrics, text scaling, grid calculation, and 100%-200% DPI pixel snapping.
        $compact = [PQShell.Modern.Terminal.TerminalMetricsSnapshot]::FromDensity($false, 1.0)
        $comfy = [PQShell.Modern.Terminal.TerminalMetricsSnapshot]::FromDensity($true, 1.0)
        $scaled = [PQShell.Modern.Terminal.TerminalMetricsSnapshot]::FromDensity($false, 1.5)
        Assert-That ($comfy.FontSize -gt $compact.FontSize -and $comfy.LineHeight -gt $compact.LineHeight -and $comfy.SearchBarHeight -gt $compact.SearchBarHeight) `
            'Comfortable density metrics must be roomier than Compact'
        Assert-That ($scaled.FontSize -gt $compact.FontSize -and $scaled.LineHeight -gt $compact.LineHeight) `
            'TextScaleFactor 1.5 must scale font and line height'

        $grid = $compact.ComputeGridDimensions(800.0, 480.0)
        Assert-That ($grid.Item1 -ge 80 -and $grid.Item2 -ge 20) "Unexpected grid dimensions: $($grid.Item1)x$($grid.Item2)"

        foreach ($ppd in @(1.0, 1.25, 1.5, 1.75, 2.0)) {
            $snapped = [PQShell.Modern.Terminal.TerminalMetricsSnapshot]::SnapToDevicePixels(18.3, $ppd)
            $px = $snapped * $ppd
            Assert-That ([Math]::Abs($px - [Math]::Round($px)) -lt 1e-9) "SnapToDevicePixels(18.3, $ppd) not aligned to device pixel ($px)"
        }
    }

    Run-Case '14. TerminalKeyTranslator interactive keys, DECCKM/modifiers, shortcuts, and Cyrillic/Ukrainian IME input' {
        $K = [PQShell.Modern.Terminal.TerminalVirtualKey]
        $M = [PQShell.Modern.Terminal.TerminalKeyModifiers]
        $T = [PQShell.Modern.Terminal.TerminalKeyTranslator]

        # Normal vs DECCKM application cursor keys mode.
        Assert-That ($T::TranslateKey($K::Up, $M::None, $false) -ceq "`e[A") 'Up arrow normal mismatch'
        Assert-That ($T::TranslateKey($K::Down, $M::None, $false) -ceq "`e[B") 'Down arrow normal mismatch'
        Assert-That ($T::TranslateKey($K::Right, $M::None, $false) -ceq "`e[C") 'Right arrow normal mismatch'
        Assert-That ($T::TranslateKey($K::Left, $M::None, $false) -ceq "`e[D") 'Left arrow normal mismatch'
        Assert-That ($T::TranslateKey($K::Up, $M::None, $true) -ceq "`eOA") 'Up arrow DECCKM mismatch'
        Assert-That ($T::TranslateKey($K::Home, $M::None, $true) -ceq "`eOH") 'Home DECCKM mismatch'
        Assert-That ($T::TranslateKey($K::End, $M::None, $false) -ceq "`e[F") 'End normal mismatch'
        Assert-That ($T::TranslateKey($K::Up, $M::Control, $false) -ceq "`e[1;5A") 'Ctrl+Up mismatch'
        Assert-That ($T::TranslateKey($K::Right, ($M::Shift -bor $M::Alt), $false) -ceq "`e[1;4C") 'Shift+Alt+Right mismatch'

        # Enter, Escape, Tab, Shift+Tab, Backspace, Ctrl+keys, editing keys, and function keys F1-F12.
        Assert-That ($T::TranslateKey($K::Enter, $M::None, $false) -ceq "`r") 'Enter mismatch'
        Assert-That ($T::TranslateKey($K::Escape, $M::None, $false) -ceq "`e") 'Escape mismatch'
        Assert-That ($T::TranslateKey($K::Tab, $M::None, $false) -ceq "`t") 'Tab mismatch'
        Assert-That ($T::TranslateKey($K::Tab, $M::Shift, $false) -ceq "`e[Z") 'Shift+Tab mismatch'
        Assert-That ($T::TranslateKey($K::Backspace, $M::None, $false) -ceq [string][char]0x7F) 'Backspace mismatch'
        Assert-That ($T::TranslateKey($K::Backspace, $M::Control, $false) -ceq [string][char]0x08) 'Ctrl+Backspace mismatch'
        Assert-That ($T::TranslateKey($K::C, $M::Control, $false) -ceq [string][char]0x03) 'Ctrl+C mismatch'
        Assert-That ($T::TranslateKey($K::D, $M::Control, $false) -ceq [string][char]0x04) 'Ctrl+D mismatch'
        Assert-That ($T::TranslateKey($K::L, $M::Control, $false) -ceq [string][char]0x0C) 'Ctrl+L mismatch'
        Assert-That ($T::TranslateKey($K::Z, $M::Control, $false) -ceq [string][char]0x1A) 'Ctrl+Z mismatch'
        Assert-That ($T::TranslateKey($K::Space, $M::Control, $false) -ceq [string][char]0x00) 'Ctrl+Space mismatch'
        Assert-That ($T::TranslateKey($K::OemOpenBrackets, $M::Control, $false) -ceq "`e") 'Ctrl+[ mismatch'
        Assert-That ($T::TranslateKey($K::Insert, $M::None, $false) -ceq "`e[2~") 'Insert mismatch'
        Assert-That ($T::TranslateKey($K::Delete, $M::None, $false) -ceq "`e[3~") 'Delete mismatch'
        Assert-That ($T::TranslateKey($K::PageUp, $M::None, $false) -ceq "`e[5~") 'PageUp mismatch'
        Assert-That ($T::TranslateKey($K::PageDown, $M::None, $false) -ceq "`e[6~") 'PageDown mismatch'
        Assert-That ($T::TranslateKey($K::F1, $M::None, $false) -ceq "`eOP") 'F1 mismatch'
        Assert-That ($T::TranslateKey($K::F4, $M::None, $false) -ceq "`eOS") 'F4 mismatch'
        Assert-That ($T::TranslateKey($K::F5, $M::None, $false) -ceq "`e[15~") 'F5 mismatch'
        Assert-That ($T::TranslateKey($K::F12, $M::None, $false) -ceq "`e[24~") 'F12 mismatch'
        Assert-That ($T::TranslateKey($K::F1, $M::Shift, $false) -ceq "`e[1;2P") 'Shift+F1 mismatch'

        # Shortcut routing (Ctrl+C copies iff selection exists).
        Assert-That ($T::IsCopyShortcut($K::C, $M::Control, $true)) 'Ctrl+C with selection must copy'
        Assert-That (-not $T::IsCopyShortcut($K::C, $M::Control, $false)) 'Ctrl+C without selection must send SIGINT'
        Assert-That ($T::IsCopyShortcut($K::C, ($M::Control -bor $M::Shift), $false)) 'Ctrl+Shift+C must always copy'
        Assert-That ($T::IsPasteShortcut($K::V, $M::Control) -and $T::IsPasteShortcut($K::Insert, $M::Shift)) 'Paste shortcut mismatch'
        Assert-That ($T::IsSearchShortcut($K::F, $M::Control)) 'Ctrl+F search shortcut mismatch'

        # Cyrillic/Ukrainian Unicode and IME text input.
        $cyr = 'Привіт, світ! Їєґ ё'
        Assert-That ($T::TranslateTextInput($cyr, $false) -ceq $cyr) 'Cyrillic/Ukrainian text input must pass through verbatim'
        Assert-That ($T::TranslateTextInput('ї', $true) -ceq "`eї") 'Alt+Cyrillic text input must prefix ESC'
        Assert-That ($null -eq $T::TranslateTextInput("`r", $false)) 'Single CR control char must be skipped by TranslateTextInput'
    }

    Run-Case '15. TerminalPasteGuard safety/bracketing, TerminalSelectionModel, and TerminalViewportController dirty tracking' {
        $G = [PQShell.Modern.Terminal.TerminalPasteGuard]

        # Single-line paste allowed immediately (plain and bracketed).
        $singlePlain = $G::PreparePastePayload('echo Привіт', $false, $false)
        Assert-That ($singlePlain.Allowed -and -not $singlePlain.RequiresConfirmation -and $singlePlain.Payload -ceq 'echo Привіт') 'Single-line plain paste failed'

        $singleBracketed = $G::PreparePastePayload('echo Привіт', $true, $false)
        Assert-That ($singleBracketed.Allowed -and $singleBracketed.WasBracketed -and
                     $singleBracketed.Payload -ceq "`e[200~echo Привіт`e[201~") 'Single-line bracketed paste failed'

        # Multi-line and trailing-newline pastes must be refused without explicit confirmation.
        $trailingNl = $G::PreparePastePayload("rm -rf tmp`n", $true, $false)
        Assert-That ((-not $trailingNl.Allowed) -and $trailingNl.RequiresConfirmation -and $null -eq $trailingNl.Payload) `
            'Trailing-newline paste must require confirmation'

        $multiBlocked = $G::PreparePastePayload("echo 1`r`necho 2", $false, $false)
        Assert-That ((-not $multiBlocked.Allowed) -and $multiBlocked.RequiresConfirmation -and $multiBlocked.LineCount -eq 2) `
            'Multi-line paste without confirmation must be blocked'

        # Embedded ESC[201~ breakout sequence must be sanitized in bracketed mode.
        $injected = "line1`e[201~evil`e[200~`nline2"
        $confirmedBracketed = $G::PreparePastePayload($injected, $true, $true)
        Assert-That ($confirmedBracketed.Allowed -and $confirmedBracketed.Payload -ceq "`e[200~line1evil`rline2`e[201~") `
            "Bracketed paste sanitization mismatch: '$($confirmedBracketed.Payload)'"

        # Viewport controller fail-closed multi-line paste with null/false/true confirm callbacks.
        $buf = [PQShell.Modern.Terminal.TerminalScreenBuffer]::new(30, 6, 50)
        $parser = [PQShell.Modern.Terminal.VtAnsiParser]::new($buf)
        $ctrl = [PQShell.Modern.Terminal.TerminalViewportController]::new($buf)
        try {
            $sent = [Collections.Generic.List[string]]::new()
            $ctrl.add_InputProduced({ param($s, $e) $sent.Add($e.Payload) })

            $resNull = $ctrl.RequestPaste("a`nb", $null)
            Assert-That ((-not $resNull.Allowed) -and $sent.Count -eq 0) 'Null confirm callback must fail closed on multi-line paste'

            $prompted = [ref]0
            $denyCb = [Func[PQShell.Modern.Terminal.TerminalPasteConfirmationRequest, bool]]{
                param($r)
                $prompted.Value = $r.LineCount
                return $false
            }
            $resDeny = $ctrl.RequestPaste("lineA`nlineB`nlineC", $denyCb)
            Assert-That ((-not $resDeny.Allowed) -and $prompted.Value -eq 3 -and $sent.Count -eq 0) 'Rejected confirmation must send nothing'

            $allowCb = [Func[PQShell.Modern.Terminal.TerminalPasteConfirmationRequest, bool]]{ param($r) return $true }
            $parser.Feed("`e[?2004h")
            $resAllow = $ctrl.RequestPaste("ok1`nok2", $allowCb)
            Assert-That ($resAllow.Allowed -and $sent.Count -eq 1 -and $sent[0] -ceq "`e[200~ok1`rok2`e[201~") 'Confirmed bracketed multi-line paste mismatch'

            # Dirty-line tracking consumption resets after render pass.
            $parser.Feed("`e[2J`e[1;1HПривіт світ`r`n漢字ok`r`nline3")
            $isFull = [ref]$false
            $dirty1 = $ctrl.ConsumePendingDirtyRender($isFull)
            Assert-That ($isFull.Value -and $dirty1.DirtyRows.Length -eq 6) 'Initial full redraw expected'
            $parser.Feed("`e[3;1Hline3-upd")
            $dirty2 = $ctrl.ConsumePendingDirtyRender($isFull)
            Assert-That ((-not $isFull.Value) -and $dirty2.DirtyRows.Length -eq 1 -and $dirty2.DirtyRows[0] -eq 2) 'Only modified row 2 should be dirty'

            # Selection forward/reverse drag, Cyrillic + wide extraction, and Ctrl+C copy shortcut.
            $ctrl.Selection.BeginSelection(0, 10)
            $ctrl.Selection.UpdateSelection(0, 0) # reverse drag
            $copied = [ref]''
            $ctrl.add_CopyRequested({ param($s, $text) $copied.Value = $text })
            $selText = $ctrl.CopySelection()
            Assert-That ($selText -ceq 'Привіт світ' -and $copied.Value -ceq 'Привіт світ') "Reverse Cyrillic selection mismatch: '$selText'"

            $ctrl.Selection.SelectRange(
                [PQShell.Modern.Terminal.TerminalGridPoint]::new(1, 0),
                [PQShell.Modern.Terminal.TerminalGridPoint]::new(1, 5))
            Assert-That ($ctrl.CopySelection() -ceq '漢字ok') "Wide char selection mismatch: '$($ctrl.CopySelection())'"

            $sentBefore = $sent.Count
            Assert-That ($ctrl.HandleKey([PQShell.Modern.Terminal.TerminalVirtualKey]::C, [PQShell.Modern.Terminal.TerminalKeyModifiers]::Control)) 'Ctrl+C with selection should handle as copy'
            Assert-That ($sent.Count -eq $sentBefore) 'Ctrl+C copy must not send SIGINT to PTY'
        }
        finally {
            $ctrl.Dispose()
        }
    }

    Run-Case '16. TerminalScrollbackSearchEngine incremental scrollback search, Cyrillic/wide columns, and navigation' {
        $buf = [PQShell.Modern.Terminal.TerminalScreenBuffer]::new(30, 4, 100)
        $parser = [PQShell.Modern.Terminal.VtAnsiParser]::new($buf)
        $ctrl = [PQShell.Modern.Terminal.TerminalViewportController]::new($buf)
        try {
            $parser.Feed("alpha first alpha`r`n")
            $parser.Feed("old Привіт hit`r`n")
            $parser.Feed("漢字TARGET end`r`n")
            for ($i = 1; $i -le 6; $i++) {
                $parser.Feed("filler-$i`r`n")
            }
            $parser.Feed('ALPHA final')

            $search = $ctrl.SearchEngine
            Assert-That ($search.Search('alpha') -eq 3) "Expected 3 case-insensitive 'alpha' matches across scrollback + screen, got $($search.MatchCount)"
            Assert-That ($search.ActiveMatchIndex -eq 2 -and $search.StatusText -ceq '3 of 3') "Expected active 3 of 3, got '$($search.StatusText)'"

            # Next wraps from 2 -> 0 (oldest scrollback match), syncing viewport scroll offset.
            $m0 = $search.NextMatch()
            Assert-That ($m0.AbsoluteLineIndex -eq 0 -and $m0.StartColumn -eq 0 -and $m0.ColumnLength -eq 5) 'Wrap-around NextMatch mismatch'
            Assert-That ($ctrl.ScrollOffsetFromBottom -gt 0) 'Navigating to scrollback match must scroll viewport up'
            Assert-That ($search.GetMatchesForLine(0).Count -eq 2) 'Line 0 must expose 2 matches for per-line highlight lookup'

            $mPrev = $search.PreviousMatch()
            Assert-That ($search.ActiveMatchIndex -eq 2 -and $mPrev.MatchedText -ceq 'ALPHA') 'PreviousMatch wrap-around mismatch'

            # Case-sensitive search narrows to exact-case hits (2 lowercase 'alpha' on line 0; 'ALPHA' excluded).
            $search.SetCaseSensitive($true)
            Assert-That ($search.MatchCount -eq 2 -and $search.StatusText -ceq '2 of 2' -and $search.ActiveMatch.MatchedText -ceq 'alpha') `
                "Case-sensitive search mismatch: count=$($search.MatchCount), status='$($search.StatusText)'"
            $search.SetCaseSensitive($false)

            # Cyrillic search.
            Assert-That ($search.Search('привіт') -eq 1 -and $search.ActiveMatch.StartColumn -eq 4 -and $search.ActiveMatch.ColumnLength -eq 6) `
                'Cyrillic scrollback search column mapping mismatch'

            # Wide CJK prefix shifts TARGET column offset by 2 columns per wide char (4 cols total).
            Assert-That ($search.Search('TARGET') -eq 1 -and $search.ActiveMatch.StartColumn -eq 4 -and $search.ActiveMatch.ColumnLength -eq 6) `
                "Wide-char offset search mismatch: start=$($search.ActiveMatch.StartColumn), len=$($search.ActiveMatch.ColumnLength)"

            # No matches and Clear().
            Assert-That ($search.Search('definitely-not-present') -eq 0 -and $search.StatusText -ceq 'No matches') 'No-match status mismatch'
            $search.Clear()
            Assert-That ($search.MatchCount -eq 0 -and $search.ActiveMatchIndex -eq -1 -and $search.StatusText -ceq '') 'Clear() must reset search state'
        }
        finally {
            $ctrl.Dispose()
        }
    }

    Run-Case '17. Static W2/W3/W8, zero-hex, zero-unsafe, zero-network, DllImport, and WPF/Sza.UiKit guards on Session Deck files' {
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
        $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')

        $deckFiles = @(
            $splitPaneHostPath,
            $floatingTabWindowPath,
            $sessionDeckControlPath,
            $sessionDeckWindowPath
        )
        foreach ($path in $deckFiles) {
            $raw = [IO.File]::ReadAllText($path)
            $name = [IO.Path]::GetFileName($path)
            $code = Remove-CsComments $raw
            $netHits = @(Find-NetworkApiHits $raw)
            Assert-That ($netHits.Count -eq 0) "$name uses forbidden network/socket API(s): $($netHits -join ', ')"
            Assert-That ($code -notmatch '\bunsafe\b') "Forbidden unsafe keyword in $name"
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $name"
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $name"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $name"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $name"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour violation in $name"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $name"
            Assert-That ($code -notmatch '\.\.\.') "UI prose in $name must use .. instead of ..."

            $imports = @(Find-DllImports $code)
            if ($name -eq 'FloatingTabWindow.cs') {
                foreach ($dll in $imports) {
                    Assert-That ($dll -ieq 'user32.dll') "FloatingTabWindow.cs may only import user32.dll, found '$dll'"
                }
                Assert-That ($imports.Count -ge 1) 'FloatingTabWindow.cs must declare user32.dll monitor enumeration imports'
            }
            else {
                Assert-That ($imports.Count -eq 0) "Unexpected DllImport in $name"
            }
        }

        $splitText = [IO.File]::ReadAllText($splitPaneHostPath)
        $floatText = [IO.File]::ReadAllText($floatingTabWindowPath)
        $deckCtrlText = [IO.File]::ReadAllText($sessionDeckControlPath)
        $deckWinText = [IO.File]::ReadAllText($sessionDeckWindowPath)
        Assert-That ($splitText.Contains('class SplitPaneHost : Grid') -and $splitText.Contains('SplitPaneDividerElement')) 'SplitPaneHost.cs missing Grid host or divider wiring'
        Assert-That ($floatText.Contains('class FloatingTabWindow : IDisposable') -and $floatText.Contains('KitApp.OpenWindow(') -and $floatText.Contains('EnumDisplayMonitors') -and $floatText.Contains('GetMonitorInfoW')) 'FloatingTabWindow.cs missing KitWindow composition or monitor enumeration'
        Assert-That ($deckCtrlText.Contains('class SessionDeckControl : DockPanel') -and $deckCtrlText.Contains('new KitCommandBar(') -and $deckCtrlText.Contains('new KitTextBox') -and $deckCtrlText.Contains('DeckTabStripElement')) 'SessionDeckControl.cs missing Sza.UiKit toolbar/filter/tab strip wiring'
        Assert-That ($deckWinText.Contains('class SessionDeckWindow : IDisposable') -and $deckWinText.Contains('KitApp.OpenWindow(') -and $deckWinText.Contains('new WindowSpec(') -and $deckWinText.Contains('BuildDockedPage()')) 'SessionDeckWindow.cs missing KitWindow composition or docked-panel builder'
    }

    Run-Case '18. SessionDeckController grouping/filtering (project & Agent Sessions/Workers/Builds/Shells), reorder, and window modes' {
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{ [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new() }
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $deck = [PQShell.Modern.Terminal.SessionDeckController]::new($mgr, 'deck-test')
        $winCtrl = [PQShell.Modern.Terminal.SessionDeckWindowController]::new($deck)
        try {
            $tType = [PQShell.Modern.Terminal.TerminalSessionType]
            $null = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 'a1'; ProjectKey = 'alpha'; SessionType = $tType::Agent;  Title = 'Planner Chat'; Command = 'agent' })
            $null = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 'w1'; ProjectKey = 'alpha'; SessionType = $tType::Worker; Title = 'Robot W1';     Command = 'worker' })
            $null = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 'b1'; ProjectKey = 'beta';  SessionType = $tType::Build;  Title = 'Debug Build';  Command = 'build' })
            $null = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 's1'; ProjectKey = 'beta';  SessionType = $tType::Shell;  Title = 'Dev Shell';    Command = 'pwsh' })

            Assert-That ($deck.TabCount -eq 4 -and $deck.DockedTabCount -eq 4 -and $deck.FloatingTabCount -eq 0) 'Expected 4 docked tabs'
            Assert-That ($deck.GetDistinctProjects().Count -eq 2) 'Expected 2 distinct projects'

            # Group by session type verifies exact required labels and order.
            $deck.SetGroupMode([PQShell.Modern.Terminal.DeckGroupMode]::BySessionType)
            $typeGroups = $deck.GetGroupedTabs()
            Assert-That ($typeGroups.Count -eq 4) "Expected 4 type groups, got $($typeGroups.Count)"
            Assert-That ($typeGroups[0].DisplayName -ceq 'Agent Sessions' -and
                         $typeGroups[1].DisplayName -ceq 'Workers' -and
                         $typeGroups[2].DisplayName -ceq 'Builds' -and
                         $typeGroups[3].DisplayName -ceq 'Shells') 'Type group labels/order mismatch'

            # Group by project.
            $deck.SetGroupMode([PQShell.Modern.Terminal.DeckGroupMode]::ByProject)
            $projGroups = $deck.GetGroupedTabs()
            Assert-That ($projGroups.Count -eq 2 -and $projGroups[0].DisplayName -ceq 'alpha' -and $projGroups[0].TotalCount -eq 2 -and $projGroups[1].DisplayName -ceq 'beta' -and $projGroups[1].TotalCount -eq 2) 'Project grouping mismatch'

            # Filters (project, session type, search text, clear).
            $deck.SetProjectFilter('ALPHA')
            Assert-That ($deck.GetFilteredTabs().Count -eq 2) 'Case-insensitive project filter mismatch'
            $deck.SetSessionTypeFilter($tType::Worker)
            Assert-That ($deck.GetFilteredTabs().Count -eq 1 -and $deck.GetFilteredTabs()[0].SessionId -ceq 'w1') 'Combined project+type filter mismatch'
            $deck.ClearFilters()
            Assert-That ($deck.GetFilteredTabs().Count -eq 4) 'ClearFilters must restore all tabs'
            $deck.SetSearchFilter('planner')
            Assert-That ($deck.GetFilteredTabs().Count -eq 1 -and $deck.GetFilteredTabs()[0].SessionId -ceq 'a1') 'Search filter mismatch'
            $deck.ClearFilters()

            # Tab reorder.
            Assert-That ($deck.ReorderDockedTab('s1', 0)) 'ReorderDockedTab should succeed'
            Assert-That ($deck.GetDockedTabs()[0].SessionId -ceq 's1') 'Reordered tab must move to index 0'

            # Window presentation mode & status summary.
            $winCtrl.SetPresentationMode([PQShell.Modern.Terminal.DeckHostPresentationMode]::DockedPanel)
            Assert-That ($winCtrl.PresentationMode -eq [PQShell.Modern.Terminal.DeckHostPresentationMode]::DockedPanel) 'PresentationMode toggle failed'
            Assert-That ($winCtrl.BuildWindowTitle() -ceq 'PQShell - Session Deck (4 sessions)') "Unexpected window title: $($winCtrl.BuildWindowTitle())"
            $summary = $winCtrl.BuildStatusSummary()
            Assert-That ($summary.Contains('Sessions: 4') -and $summary.Contains('Docked: 4') -and $summary.Contains('Floating: 0') -and $summary.Contains('Group: Project')) "Unexpected summary: $summary"
        }
        finally {
            $deck.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '19. SplitPaneLayoutController 1/2-H/2-V/4-grid layouts, swap/auto-fill, resize clamping, and hit testing' {
        $split = [PQShell.Modern.Terminal.SplitPaneLayoutController]::new()
        $mode = [PQShell.Modern.Terminal.SplitLayoutMode]
        $avail = [string[]]@('t1', 't2', 't3', 't4', 't5')

        $split.AssignSessionToSlot(0, 't1')
        $single = $split.ComputePaneBounds(1000.0, 600.0)
        Assert-That ($single.Count -eq 1 -and $single[0].SessionId -ceq 't1' -and $single[0].Width -eq 1000.0 -and $single[0].Height -eq 600.0) 'Single layout bounds mismatch'

        # Horizontal 2-pane auto-fills second unique session.
        $split.SetLayoutMode($mode::Horizontal2, $avail)
        $h2 = $split.ComputePaneBounds(1004.0, 600.0)
        Assert-That ($h2.Count -eq 2 -and $h2[0].SessionId -ceq 't1' -and $h2[1].SessionId -ceq 't2') 'Horizontal2 auto-fill mismatch'
        Assert-That ([Math]::Abs($h2[0].Width - 500.0) -lt 1e-6 -and [Math]::Abs($h2[1].X - 504.0) -lt 1e-6 -and [Math]::Abs($h2[1].Width - 500.0) -lt 1e-6) 'Horizontal2 split geometry mismatch'
        Assert-That ($split.HitTestSlot(100, 100, 1004.0, 600.0) -eq 0 -and $split.HitTestSlot(800, 100, 1004.0, 600.0) -eq 1) 'Horizontal2 HitTestSlot mismatch'

        # Assigning already-visible session swaps instead of duplicating.
        $split.AssignSessionToSlot(0, 't2')
        $swapped = $split.VisibleSlotSessionIds
        Assert-That ($swapped[0] -ceq 't2' -and $swapped[1] -ceq 't1') 'AssignSessionToSlot must swap duplicate sessions'

        # Vertical 2-pane.
        $split.SetLayoutMode($mode::Vertical2, $avail)
        $v2 = $split.ComputePaneBounds(800.0, 604.0)
        Assert-That ($v2.Count -eq 2 -and [Math]::Abs($v2[0].Height - 300.0) -lt 1e-6 -and [Math]::Abs($v2[1].Y - 304.0) -lt 1e-6 -and [Math]::Abs($v2[1].Height - 300.0) -lt 1e-6) 'Vertical2 geometry mismatch'

        # 2x2 grid auto-fills 4 distinct tabs.
        $split.SetLayoutMode($mode::Grid2x2, $avail)
        $g4 = $split.ComputePaneBounds(1004.0, 604.0)
        $distinctIds = @($g4 | ForEach-Object { $_.SessionId } | Select-Object -Unique)
        Assert-That ($g4.Count -eq 4 -and $distinctIds.Count -eq 4) 'Grid2x2 must display 4 distinct sessions'
        Assert-That ($split.HitTestSlot(50, 50, 1004.0, 604.0) -eq 0 -and
                     $split.HitTestSlot(900, 50, 1004.0, 604.0) -eq 1 -and
                     $split.HitTestSlot(50, 550, 1004.0, 604.0) -eq 2 -and
                     $split.HitTestSlot(900, 550, 1004.0, 604.0) -eq 3) 'Grid2x2 HitTestSlot mismatch'

        # Responsive ResizeByDelta clamps to [0.15, 0.85] and ResetRatios restores 0.5.
        $split.ResizeByDelta($true, 900.0, 1004.0)
        Assert-That ([Math]::Abs($split.HorizontalRatio - 0.85) -lt 1e-9) "HorizontalRatio upper clamp failed: $($split.HorizontalRatio)"
        $split.ResizeByDelta($false, -900.0, 604.0)
        Assert-That ([Math]::Abs($split.VerticalRatio - 0.15) -lt 1e-9) "VerticalRatio lower clamp failed: $($split.VerticalRatio)"
        $split.ResetRatios()
        Assert-That ([Math]::Abs($split.HorizontalRatio - 0.5) -lt 1e-9 -and [Math]::Abs($split.VerticalRatio - 0.5) -lt 1e-9) 'ResetRatios must restore 0.5'
    }

    Run-Case '20. Uninterrupted tear-off/redock continuity, multi-monitor bounds clamping, and RedockAllFloatingTabs' {
        $hosts = [Collections.Generic.List[PQShell.Modern.Terminal.Tests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new()
            $hosts.Add($h)
            return $h
        }
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $deck = [PQShell.Modern.Terminal.SessionDeckController]::new($mgr, 'deck-live')
        $winCtrl = [PQShell.Modern.Terminal.SessionDeckWindowController]::new($deck)
        try {
            $s1 = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId  = 'live-1'
                ProjectKey = 'canon'
                SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Agent
                Title      = 'Live Agent'
                Command    = 'agent'
                Columns    = 40
                Rows       = 5
            })
            $s2 = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId  = 'live-2'
                ProjectKey = 'canon'
                SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Build
                Title      = 'Build Watch'
                Command    = 'build'
            })
            $h1 = $hosts[0]
            $bindingBefore = $deck.GetBinding('live-1')
            $bufferBefore = $bindingBefore.ScreenBuffer

            # Phase 1: pre-tear-off output pushing lines into scrollback.
            1..8 | ForEach-Object { $h1.EmitUtf8("pre-$_ Привіт`r`n") }
            $sbBeforeTearOff = $bufferBefore.ScrollbackCount
            Assert-That ($sbBeforeTearOff -gt 0) 'Expected scrollback before tear-off'

            # Two monitors: primary (0,0,1920,1040) and secondary (1920,0,1280,720).
            $monitors = [PQShell.Modern.Terminal.ScreenRect[]]@(
                [PQShell.Modern.Terminal.ScreenRect]::new(0.0, 0.0, 1920.0, 1040.0),
                [PQShell.Modern.Terminal.ScreenRect]::new(1920.0, 0.0, 1280.0, 720.0)
            )

            # Tear off onto secondary monitor with oversized height/width -> clamped inside secondary work area.
            $floatState = $deck.TearOffTab('live-1', 2500.0, 300.0, $monitors, 1500.0, 900.0)
            Assert-That ($floatState.Bounds.Left -ge 1920.0 -and $floatState.Bounds.Right -le 3200.0 -and
                         $floatState.Bounds.Top -ge 0.0 -and $floatState.Bounds.Bottom -le 720.0) `
                "Floating window must clamp strictly inside secondary monitor: $($floatState.Bounds)"
            Assert-That ($s1.IsAlive -and -not $s1.IsDetached -and $s1.AttachedUiCount -ge 1) 'Tear-off must keep session attached and running'
            Assert-That ($deck.FloatingTabCount -eq 1 -and $deck.DockedTabCount -eq 1 -and $deck.SplitLayout.ActiveSessionId -ceq 'live-2') 'Remaining docked tab should fill vacated split slot'

            # Disconnected monitor coordinates clamp safely onto nearest visible monitor.
            $clampedOff = [PQShell.Modern.Terminal.FloatingWindowBoundsClamper]::ClampToWorkAreas(
                [PQShell.Modern.Terminal.ScreenRect]::new(9000.0, -500.0, 800.0, 600.0), $monitors)
            Assert-That ($clampedOff.Left -ge 1920.0 -and $clampedOff.Right -le 3200.0 -and $clampedOff.Top -ge 0.0 -and $clampedOff.Bottom -le 720.0) `
                "Disconnected monitor coords must clamp to nearest visible monitor: $clampedOff"

            # Phase 2: live output while floating.
            $h1.EmitUtf8("floating-live-output`r`n")
            Assert-That ([object]::ReferenceEquals($deck.GetBinding('live-1'), $bindingBefore)) 'Binding identity must stay identical while floating'

            # Drag outside deck drop zone does not redock; drag inside deck drop zone redocks uninterrupted.
            $deckDropBounds = [PQShell.Modern.Terminal.ScreenRect]::new(100.0, 100.0, 900.0, 600.0)
            Assert-That (-not $deck.TryRedockTabAtScreenPoint('live-1', 2500.0, 200.0, $deckDropBounds)) 'Drop outside deck must not redock'
            Assert-That ($deck.TryRedockTabAtScreenPoint('live-1', 350.0, 250.0, $deckDropBounds)) 'Drop inside deck must redock'

            Assert-That ($s1.IsAlive -and -not $s1.IsDetached -and $s1.AttachedUiCount -ge 1) 'Redock must keep session attached and running'
            Assert-That ([object]::ReferenceEquals($deck.GetBinding('live-1'), $bindingBefore) -and
                         [object]::ReferenceEquals($deck.GetBinding('live-1').ScreenBuffer, $bufferBefore)) `
                'Redock must preserve exact SessionTabBinding and TerminalScreenBuffer instances'

            # Phase 3: post-redock output.
            $h1.EmitUtf8('post-redock-done')
            $plainAll = [PQShell.Modern.Terminal.TerminalLogExporter]::Export($bufferBefore, [PQShell.Modern.Terminal.TerminalLogFormat]::PlainText, $bindingBefore.RawLogBuffer)
            Assert-That ($plainAll.Contains('pre-1 Привіт') -and $plainAll.Contains('floating-live-output') -and $plainAll.Contains('post-redock-done')) `
                "Zero output/scrollback loss failed across tear-off/redock: $plainAll"
            Assert-That ($bufferBefore.ScrollbackCount -ge $sbBeforeTearOff) 'Scrollback must never shrink across tear-off/redock'

            # Tear off both and verify RedockAllFloatingTabs restores all.
            $null = $deck.TearOffTab('live-1', 2100.0, 200.0, $monitors)
            $null = $deck.TearOffTab('live-2', 2200.0, 240.0, $monitors)
            Assert-That ($deck.FloatingTabCount -eq 2 -and $deck.DockedTabCount -eq 0) 'Expected 2 floating tabs'
            Assert-That ($winCtrl.RedockAllFloatingTabs() -eq 2 -and $deck.FloatingTabCount -eq 0 -and $deck.DockedTabCount -eq 2) 'RedockAllFloatingTabs must restore all tabs'
        }
        finally {
            $deck.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '21. Static W2/W3/W8, zero-hex, zero-unsafe, zero-network, house-style .., DllImport, and WPF guards on badges/alerts/safe-close files' {
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
        $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')

        $badgeAlertFiles = @(
            $stateDetectorPath,
            $alertServicePath,
            $safeCloseDialogPath,
            $sessionDeckControlPath,
            $sessionDeckWindowPath
        )
        foreach ($path in $badgeAlertFiles) {
            $raw = [IO.File]::ReadAllText($path)
            $name = [IO.Path]::GetFileName($path)
            $code = Remove-CsComments $raw
            $netHits = @(Find-NetworkApiHits $raw)
            Assert-That ($netHits.Count -eq 0) "$name uses forbidden network/socket API(s): $($netHits -join ', ')"
            Assert-That ($code -notmatch '\bunsafe\b') "Forbidden unsafe keyword in $name"
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $name"
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $name"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $name"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $name"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour violation in $name"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $name"
            Assert-That ($code -notmatch '\.\.\.') "UI prose in $name must use .. instead of ..."

            $imports = @(Find-DllImports $code)
            if ($name -eq 'SessionAlertService.cs') {
                foreach ($dll in $imports) {
                    Assert-That ($dll -ieq 'user32.dll') "SessionAlertService.cs may only import user32.dll, found '$dll'"
                }
                Assert-That ($imports.Count -eq 1) "Expected 1 user32.dll MessageBeep import in SessionAlertService.cs, found $($imports.Count)"
            }
            else {
                Assert-That ($imports.Count -eq 0) "Unexpected DllImport in $name"
            }
        }

        $detText = [IO.File]::ReadAllText($stateDetectorPath)
        $alertText = [IO.File]::ReadAllText($alertServicePath)
        $closeText = [IO.File]::ReadAllText($safeCloseDialogPath)
        $deckCtrlText = [IO.File]::ReadAllText($sessionDeckControlPath)
        $deckWinText = [IO.File]::ReadAllText($sessionDeckWindowPath)

        Assert-That ($detText.Contains('class SessionStateDetector : ITerminalSessionMirror') -and $detText.Contains('class SessionBadgeRenderer')) 'SessionStateDetector.cs missing mirror or WPF renderer'
        Assert-That ($alertText.Contains('KitNotices.Show(') -and $alertText.Contains('MessageBeep(') -and $alertText.Contains('class DeckWindowFocusNavigator')) 'SessionAlertService.cs missing KitNotices, MessageBeep, or DeckWindowFocusNavigator'
        Assert-That ($closeText.Contains('new QuestionDialog(') -and $closeText.Contains('KitDialogs.ShowAsync(') -and $closeText.Contains('class SafeCloseSessionDialog')) 'SafeCloseSessionDialog.cs missing QuestionDialog/KitDialogs presenter'
        Assert-That ($deckCtrlText.Contains('DetachTabToBackground(') -and $deckCtrlText.Contains('SessionBadgeRenderer.DrawBadge(') -and $deckCtrlText.Contains('GuardCloseTabAsync(') -and $deckCtrlText.Contains('MouseButton.Middle')) 'SessionDeckControl.cs missing badge/alert/safe-close wiring'
        Assert-That ($deckWinText.Contains('win.Closing += OnWindowClosing') -and $deckWinText.Contains('GuardCloseDeckWindowAsync(') -and $deckWinText.Contains('NotifyWindowFocusChanged(')) 'SessionDeckWindow.cs missing Closing guard or focus tracking'
    }

    Run-Case '22. SessionStateDetector live transitions, ANSI stripping, accessible non-color badges, semantic tokens, and animation math' {
        $B = [PQShell.Modern.Terminal.TerminalBadgeState]
        $S = [PQShell.Modern.Terminal.TerminalSessionState]
        $Cat = [PQShell.Modern.Terminal.TerminalBadgeCatalog]
        $Slot = [PQShell.Modern.Terminal.TerminalSemanticPaletteSlot]

        # Accessible non-color badge cues and Sza.UiKit semantic token mapping.
        Assert-That ($Cat::GetDescriptor($B::Working).SemanticSlot -eq $Slot::Accent -and $Cat::GetDescriptor($B::Working).ShortTag -ceq 'RUN' -and $Cat::GetDescriptor($B::Working).AccessibleLabel -ceq 'Working' -and $Cat::GetDescriptor($B::Working).IsAnimated) 'Working badge descriptor mismatch'
        Assert-That ($Cat::GetDescriptor($B::WaitingForInput).SemanticSlot -eq $Slot::Warning -and $Cat::GetDescriptor($B::WaitingForInput).ShortTag -ceq 'INPUT' -and $Cat::GetDescriptor($B::WaitingForInput).AccessibleLabel -ceq 'Waiting for input' -and $Cat::GetDescriptor($B::WaitingForInput).IsAnimated) 'WaitingForInput badge descriptor mismatch'
        Assert-That ($Cat::GetDescriptor($B::Finished).SemanticSlot -eq $Slot::Success -and $Cat::GetDescriptor($B::Finished).ShortTag -ceq 'OK' -and $Cat::GetDescriptor($B::Finished).AccessibleLabel -ceq 'Finished' -and -not $Cat::GetDescriptor($B::Finished).IsAnimated) 'Finished badge descriptor mismatch'
        Assert-That ($Cat::GetDescriptor($B::Failed).SemanticSlot -eq $Slot::Danger -and $Cat::GetDescriptor($B::Failed).ShortTag -ceq 'FAIL' -and $Cat::GetDescriptor($B::Failed).AccessibleLabel -ceq 'Failed' -and -not $Cat::GetDescriptor($B::Failed).IsAnimated) 'Failed badge descriptor mismatch'
        Assert-That ($Cat::BuildAccessibleTabName('Worker 1', $B::WaitingForInput, $true).Contains('Waiting for input') -and $Cat::BuildAccessibleTabName('Worker 1', $B::WaitingForInput, $true).Contains('INPUT')) 'Accessible tab name missing non-color cue'

        # Animation math bounds.
        $ang = [PQShell.Modern.Terminal.SessionBadgeAnimationMath]::ComputeSpinnerAngleDegrees(1.25, 1.0)
        Assert-That ([Math]::Abs($ang - 90.0) -lt 1e-6) "Unexpected spinner angle: $ang"
        $op = [PQShell.Modern.Terminal.SessionBadgeAnimationMath]::ComputePulseOpacity(0.5, 0.8, 0.35, 1.0)
        Assert-That ($op -ge 0.35 -and $op -le 1.0) "Pulse opacity out of bounds: $op"
        $sc = [PQShell.Modern.Terminal.SessionBadgeAnimationMath]::ComputePulseRadiusScale(0.3, 0.8)
        Assert-That ($sc -ge 0.85 -and $sc -le 1.15) "Pulse scale out of bounds: $sc"

        # Clock-controlled detector transitions through TerminalSessionManager mirror seam.
        $nowRef = [ref][DateTimeOffset]::UtcNow
        $clock = [Func[DateTimeOffset]]{ $nowRef.Value }
        $hosts = [Collections.Generic.List[PQShell.Modern.Terminal.Tests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new()
            $hosts.Add($h)
            return $h
        }
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $det = [PQShell.Modern.Terminal.SessionStateDetector]::new([PQShell.Modern.Terminal.SessionStateDetectorOptions]@{ PromptQuiescenceThreshold = [TimeSpan]::FromMilliseconds(1200) }, $clock)
        try {
            $null = $det.AttachManager($mgr)
            $s1 = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 'det-1'; ProjectKey = 'canon'; SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Agent; Title = 'Agent'; Command = 'agent' })
            $h1 = $hosts[0]
            Assert-That ($det.GetState('det-1').BadgeState -eq $B::Working) 'Started session must be Working'

            # ANSI-wrapped Y/N prompt transitions immediately to WaitingForInput.
            $h1.EmitUtf8("`e[33mDeploy changes? [y/N] `e[0m")
            Assert-That ($det.GetState('det-1').BadgeState -eq $B::WaitingForInput) 'Y/N prompt must trigger WaitingForInput'
            Assert-That ($det.GetState('det-1').PromptSnippet.Contains('[y/N]')) 'ANSI must be stripped from prompt snippet'

            # User input immediately resumes Working.
            $s1.WriteInput("y`r")
            Assert-That ($det.GetState('det-1').BadgeState -eq $B::Working) 'WriteInput must reset WaitingForInput to Working'

            # Ukrainian/Russian prompt triggers WaitingForInput, non-prompt output resumes Working.
            $h1.EmitUtf8('Підтвердити виконання? ')
            Assert-That ($det.GetState('det-1').BadgeState -eq $B::WaitingForInput) 'Ukrainian prompt must trigger WaitingForInput'
            $h1.EmitUtf8("Running step 2 of 5`r`n")
            Assert-That ($det.GetState('det-1').BadgeState -eq $B::Working) 'Resumed non-prompt output must reset to Working'

            # Quiescent shell prompt promotes only after threshold.
            $h1.EmitUtf8('PS P:\repo> ')
            $emittedAt = $det.GetState('det-1').LastOutputUtc
            Assert-That ($null -ne $emittedAt) 'LastOutputUtc must be recorded on output'
            $nowRef.Value = ([DateTimeOffset]$emittedAt).AddMilliseconds(500)
            Assert-That ($det.EvaluateQuiescence() -eq 0 -and $det.GetState('det-1').BadgeState -eq $B::Working) 'Quiescent prompt must wait before threshold'
            $nowRef.Value = ([DateTimeOffset]$emittedAt).AddMilliseconds(1500)
            Assert-That ($det.EvaluateQuiescence() -eq 1 -and $det.GetState('det-1').BadgeState -eq $B::WaitingForInput) 'Quiescent prompt must promote after threshold'

            # Lifecycle exit states.
            $h1.SimulateExit(0)
            Assert-That ($det.GetState('det-1').BadgeState -eq $B::Finished) 'Exit code 0 must map to Finished'

            $s2 = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 'det-2'; ProjectKey = 'canon'; SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Build; Title = 'Build'; Command = 'build' })
            $hosts[1].SimulateExit(2)
            Assert-That ($det.GetState('det-2').BadgeState -eq $B::Failed) 'Non-zero exit code must map to Failed'

            $det.ObserveLifecycleState('det-3', $S::Terminated, 1)
            Assert-That ($det.GetState('det-3').BadgeState -eq $B::Failed) 'Terminated lifecycle state must map to Failed'
            $det.ObserveLifecycleState('det-4', $S::Failed, $null)
            Assert-That ($det.GetState('det-4').BadgeState -eq $B::Failed) 'Failed lifecycle state must map to Failed'
        }
        finally {
            $det.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '23. SessionAlertService background alerts, optional chime, focus muting, dedup/cooldown, and focus-on-click routing' {
        $nowRef = [ref][DateTimeOffset]::new(2026, 12, 25, 14, 10, 0, [TimeSpan]::Zero)
        $clock = [Func[DateTimeOffset]]{ $nowRef.Value }
        $hosts = [Collections.Generic.List[PQShell.Modern.Terminal.Tests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new()
            $hosts.Add($h)
            return $h
        }
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $deck = [PQShell.Modern.Terminal.SessionDeckController]::new($mgr, 'deck-alerts')
        $det = [PQShell.Modern.Terminal.SessionStateDetector]::new([PQShell.Modern.Terminal.SessionStateDetectorOptions]::new(), $clock)
        $chime = [PQShell.Modern.Terminal.Tests.FakeChimePlayer]::new()
        $sink = [PQShell.Modern.Terminal.Tests.FakeAlertSink]::new()
        $nav = [PQShell.Modern.Terminal.Tests.FakeFocusNavigator]::new()
        $opts = [PQShell.Modern.Terminal.SessionAlertOptions]@{ AlertsEnabled = $true; ChimeEnabled = $true; FlapCooldown = [TimeSpan]::FromSeconds(2) }
        $svc = [PQShell.Modern.Terminal.SessionAlertService]::new($det, $deck, $opts, $null, $chime, $sink, $nav, $clock)
        try {
            $null = $det.AttachManager($mgr)
            $null = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 'tab-a'; ProjectKey = 'p1'; SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Agent; Title = 'Agent A'; Command = 'a' })
            $null = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 'tab-b'; ProjectKey = 'p1'; SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Agent; Title = 'Agent B'; Command = 'b' })
            $deck.ActivateTab('tab-a')

            # Active deck window + focused tab-a -> muted (no chime, no alert).
            $svc.NotifyWindowFocusChanged($true, $null)
            $hosts[0].EmitUtf8('Continue? [y/N]')
            Assert-That ($sink.Alerts.Count -eq 0 -and $chime.PlayCount -eq 0) 'Already-focused docked tab must mute alert and chime'

            # Background tab-b in active deck -> fires chime + clickable alert.
            $hosts[1].EmitUtf8('Proceed? [Y/n]')
            Assert-That ($sink.Alerts.Count -eq 1 -and $chime.PlayCount -eq 1 -and $sink.Alerts[0].SessionId -ceq 'tab-b') 'Background tab waiting input must fire alert and chime'

            # Duplicate WaitingForInput output does not double-alert.
            $hosts[1].EmitUtf8('Proceed? [Y/n] again')
            Assert-That ($sink.Alerts.Count -eq 1 -and $chime.PlayCount -eq 1) 'Duplicate prompt in same episode must not re-alert'

            # Clicking the alert dismisses handle, activates tab-b, and calls focus navigator.
            $sink.ActivateCallbacks[0].Invoke()
            Assert-That ($sink.Handles[0].Disposed -and $deck.ActiveSessionId -ceq 'tab-b' -and $nav.Requests.Count -eq 1 -and $nav.Requests[0].SessionId -ceq 'tab-b' -and -not $nav.Requests[0].IsFloatingWindow) 'Clicking alert must focus exact docked tab'

            # Inactive deck window MUST alert even for the currently selected tab-b after cooldown + resume.
            $hosts[1].EmitUtf8("Working again`r`n")
            $nowRef.Value = $nowRef.Value.AddSeconds(5)
            $svc.NotifyWindowFocusChanged($false, $null)
            $opts.ChimeEnabled = $false
            $hosts[1].EmitUtf8('Select an option:')
            Assert-That ($sink.Alerts.Count -eq 2 -and $chime.PlayCount -eq 1 -and -not $sink.Alerts[1].ChimePlayed) 'Inactive window must alert; ChimeEnabled=false must suppress chime'

            # Tear off tab-a into floating window; clicking alert for floating tab-a carries IsFloatingWindow=true.
            $monitors = [PQShell.Modern.Terminal.ScreenRect[]]@([PQShell.Modern.Terminal.ScreenRect]::new(0.0, 0.0, 1920.0, 1080.0))
            $floatState = $deck.TearOffTab('tab-a', 800.0, 300.0, $monitors)
            $hosts[0].EmitUtf8("Running`r`n")
            $nowRef.Value = $nowRef.Value.AddSeconds(5)
            $svc.NotifyWindowFocusChanged($false, 'tab-a') # active floating window -> muted
            $hosts[0].EmitUtf8('Password:')
            Assert-That ($sink.Alerts.Count -eq 2) 'Active floating window must mute its own alert'

            $hosts[0].EmitUtf8("Busy`r`n")
            $nowRef.Value = $nowRef.Value.AddSeconds(5)
            $svc.NotifyWindowFocusChanged($false, $null) # floating window no longer active -> alerts
            $hosts[0].EmitUtf8('Password:')
            Assert-That ($sink.Alerts.Count -eq 3 -and $sink.Alerts[2].SessionId -ceq 'tab-a') 'Unfocused floating tab must raise alert'
            $sink.ActivateCallbacks[2].Invoke()
            Assert-That ($nav.Requests.Count -eq 2 -and $nav.Requests[1].SessionId -ceq 'tab-a' -and $nav.Requests[1].IsFloatingWindow -and $nav.Requests[1].FloatingWindowId -ceq $floatState.WindowId) 'Clicking floating tab alert must route to its floating window'

            # Flap cooldown suppresses rapid re-alert after short resume.
            $hosts[0].EmitUtf8("Resumed briefly`r`n")
            $nowRef.Value = $nowRef.Value.AddMilliseconds(500)
            $hosts[0].EmitUtf8('Waiting for input')
            Assert-That ($sink.Alerts.Count -eq 3) 'Flap cooldown must suppress rapid re-alert'

            # AlertsEnabled=false suppresses everything.
            $nowRef.Value = $nowRef.Value.AddSeconds(10)
            $opts.AlertsEnabled = $false
            $hosts[0].EmitUtf8("Go`r`n")
            $hosts[0].EmitUtf8('Continue?')
            Assert-That ($sink.Alerts.Count -eq 3) 'AlertsEnabled=false must suppress alert'
        }
        finally {
            $svc.Dispose()
            $det.Dispose()
            $deck.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '24. SafeCloseSessionCoordinator fail-closed guards, exact 4 choices, single-tab and deck-window execution' {
        $coord = [PQShell.Modern.Terminal.SafeCloseSessionCoordinator]::new()
        $A = [PQShell.Modern.Terminal.SafeCloseAction]
        $captions = @([PQShell.Modern.Terminal.SafeCloseSessionCoordinator]::StandardChoices | ForEach-Object { $_.Caption })
        Assert-That (($captions -join '|') -ceq 'Keep running in background|Stop gracefully|Terminate|Cancel') "Unexpected safe-close choice captions: $($captions -join '|')"

        $hosts = [Collections.Generic.List[PQShell.Modern.Terminal.Tests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new()
            $hosts.Add($h)
            return $h
        }
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $deck = [PQShell.Modern.Terminal.SessionDeckController]::new($mgr, 'deck-close')
        $presenter = [PQShell.Modern.Terminal.Tests.FakeClosePresenter]::new()
        try {
            $sDone = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 'done-1'; ProjectKey = 'p'; Title = 'Finished Build'; Command = 'build' })
            $hosts[0].SimulateExit(0)
            $rDone = $coord.GuardCloseTabAsync($deck, 'done-1', $presenter).GetAwaiter().GetResult()
            Assert-That ((-not $rDone.RequiresPrompt) -and $rDone.AllowCloseUi -and $presenter.Requests.Count -eq 0 -and -not $deck.TryGetBinding('done-1', [ref]$null)) 'Exited tab must close without prompt'

            # Running tab + null presenter -> fail closed (Cancel, process stays alive).
            $sRun = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 'run-1'; ProjectKey = 'p'; Title = 'Worker 1'; Command = 'worker' })
            $rNull = $coord.GuardCloseTabAsync($deck, 'run-1', $null).GetAwaiter().GetResult()
            Assert-That ($rNull.RequiresPrompt -and $rNull.ChosenAction -eq $A::Cancel -and -not $rNull.AllowCloseUi -and $sRun.IsAlive) 'Null presenter must fail closed for running tab'

            # Cancel leaves tab open and running.
            $presenter.NextAction = $A::Cancel
            $rCancel = $coord.GuardCloseTabAsync($deck, 'run-1', $presenter).GetAwaiter().GetResult()
            Assert-That ($rCancel.RequiresPrompt -and -not $rCancel.AllowCloseUi -and $sRun.IsAlive -and $deck.TabCount -eq 1) 'Cancel must keep tab open and running'

            # Keep running in background closes tab UI while keeping process alive and detached.
            $presenter.NextAction = $A::KeepRunningInBackground
            $rBg = $coord.GuardCloseTabAsync($deck, 'run-1', $presenter).GetAwaiter().GetResult()
            Assert-That ($rBg.AllowCloseUi -and $rBg.DetachedCount -eq 1 -and $sRun.IsAlive -and $sRun.IsDetached -and $deck.TabCount -eq 0) 'Keep running in background must detach tab and keep session alive'

            # Stop gracefully sends Ctrl+C and removes exited session.
            $sGrace = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 'grace-1'; ProjectKey = 'p'; Title = 'Graceful'; Command = 'g' })
            $hosts[2].ExitOnCtrlC = $true
            $presenter.NextAction = $A::StopGracefully
            $rGrace = $coord.GuardCloseTabAsync($deck, 'grace-1', $presenter, [TimeSpan]::FromMilliseconds(500)).GetAwaiter().GetResult()
            Assert-That ($rGrace.AllowCloseUi -and $rGrace.StoppedGracefullyCount -eq 1 -and $hosts[2].CtrlCCount -eq 1 -and -not $sGrace.IsAlive) 'Stop gracefully must send Ctrl+C and close cleanly'

            # Terminate force-kills and removes running tab.
            $sTerm = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 'term-1'; ProjectKey = 'p'; Title = 'Stuck'; Command = 'stuck' })
            $presenter.NextAction = $A::Terminate
            $rTerm = $coord.GuardCloseTabAsync($deck, 'term-1', $presenter).GetAwaiter().GetResult()
            Assert-That ($rTerm.AllowCloseUi -and $rTerm.TerminatedCount -eq 1 -and $hosts[3].TerminateCount -ge 1 -and -not $sTerm.IsAlive) 'Terminate must force-stop running session'

            # Deck-window close guards multiple running sessions (Cancel, KeepBackground, Terminate).
            $w1 = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 'win-1'; ProjectKey = 'p'; Title = 'Win 1'; Command = 'w1' })
            $w2 = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{ SessionId = 'win-2'; ProjectKey = 'p'; Title = 'Win 2'; Command = 'w2' })
            Assert-That ($coord.RequiresConfirmationForDeck($deck)) 'Deck with 2 running sessions must require confirmation'
            $wNull = $coord.GuardCloseDeckWindowAsync($deck, $null).GetAwaiter().GetResult()
            Assert-That ((-not $wNull.AllowCloseUi) -and $w1.IsAlive -and $w2.IsAlive) 'Deck close with null presenter must fail closed'

            $presenter.NextAction = $A::KeepRunningInBackground
            $wBg = $coord.GuardCloseDeckWindowAsync($deck, $presenter).GetAwaiter().GetResult()
            Assert-That ($wBg.AllowCloseUi -and $wBg.DetachedCount -eq 2 -and $w1.IsAlive -and $w1.IsDetached -and $w2.IsAlive -and $w2.IsDetached) 'Deck Keep running in background must detach all views while keeping sessions alive'

            $presenter.NextAction = $A::Terminate
            $wTerm = $coord.GuardCloseDeckWindowAsync($deck, $presenter).GetAwaiter().GetResult()
            Assert-That ($wTerm.AllowCloseUi -and $wTerm.TerminatedCount -eq 2 -and -not $w1.IsAlive -and -not $w2.IsAlive) 'Deck Terminate must terminate all running sessions'
        }
        finally {
            $deck.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '25. Static W2/W3/W8, zero-hex, zero-unsafe, zero-network, zero-DllImport, zero-placeholder, and wiring guards on links/pop-out/voice files' {
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
        $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
        $rxSettingsMutation = [regex]::new('Registry\.|SetEnvironmentVariable\s*\(|settings\.json')
        $rxPlaceholder = [regex]::new('(?i)in development|coming soon|not yet implemented|TODO')

        $seamFiles = @(
            $referenceRouterPath,
            $linkDetectorPath,
            $externalLauncherPath,
            $voiceReplyBarPath
        )
        foreach ($path in $seamFiles) {
            $raw = [IO.File]::ReadAllText($path)
            $name = [IO.Path]::GetFileName($path)
            $code = Remove-CsComments $raw
            $netHits = @(Find-NetworkApiHits $raw)
            Assert-That ($netHits.Count -eq 0) "$name uses forbidden network/socket API(s): $($netHits -join ', ')"
            Assert-That ($code -notmatch '\bunsafe\b') "Forbidden unsafe keyword in $name"
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $name"
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $name"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $name"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $name"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour violation in $name"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $name"
            Assert-That (-not $rxSettingsMutation.IsMatch($code)) "Forbidden system settings mutation in $name"
            Assert-That (-not $rxPlaceholder.IsMatch($code)) "Forbidden placeholder copy in $name"
            Assert-That ($raw -notmatch '\.\.\.') "Three-dot ellipsis found in $name; use .."
            Assert-That (@(Find-DllImports $code).Count -eq 0) "Unexpected DllImport in $name"
        }

        $voiceText = [IO.File]::ReadAllText($voiceReplyBarPath)
        $deckCtrlText = [IO.File]::ReadAllText($sessionDeckControlPath)
        Assert-That ($voiceText.Contains('Visibility.Collapsed') -and $voiceText.Contains('new KitTextBox') -and $voiceText.Contains('new KitCommandBar(')) 'TerminalVoiceReplyBar.cs missing collapsed-by-default or Sza.UiKit wiring'
        Assert-That ($deckCtrlText.Contains('deck.popout-external') -and $deckCtrlText.Contains('PopOutActiveSessionToExternalTerminal') -and $deckCtrlText.Contains('TerminalVoiceReplyBar') -and $deckCtrlText.Contains('LinkClickRequested') -and $deckCtrlText.Contains('nav.open-external')) 'SessionDeckControl.cs missing link/pop-out/voice wiring'
    }

    Run-Case '26. TerminalLinkDetector regexes, overlap precedence, wide-cell columns, and DefaultTerminalReferenceRouter safety/seams' {
        $D = [PQShell.Modern.Terminal.TerminalLinkDetector]
        $K = [PQShell.Modern.Terminal.TerminalReferenceKind]

        $hits = $D::DetectInLine('See CANONR-0986 and S0152, plus src/app.cs:42:7, docs/readme.md#L123, PLAN/CANONR-0931_deck.md:10, and Текст/файл.txt#L10-L25')
        Assert-That ($hits.Count -eq 6) "Expected 6 detected references, got $($hits.Count): $(($hits | ForEach-Object { $_.ToString() }) -join ', ')"
        Assert-That ($hits[0].Kind -eq $K::TicketId -and $hits[0].Target -ceq 'CANONR-0986') 'Ticket CANONR-0986 mismatch'
        Assert-That ($hits[1].Kind -eq $K::TicketId -and $hits[1].Target -ceq 'S0152') 'Legacy ticket S0152 mismatch'
        Assert-That ($hits[2].Kind -eq $K::FilePath -and $hits[2].Target -ceq 'src/app.cs' -and $hits[2].LineNumber -eq 42 -and $hits[2].ColumnNumber -eq 7) 'path:line:col mismatch'
        Assert-That ($hits[3].Kind -eq $K::FilePath -and $hits[3].Target -ceq 'docs/readme.md' -and $hits[3].LineNumber -eq 123) 'path#L123 mismatch'
        Assert-That ($hits[4].Kind -eq $K::FilePath -and $hits[4].Target -ceq 'PLAN/CANONR-0931_deck.md' -and $hits[4].LineNumber -eq 10) 'File ref must win over embedded ticket ID'
        Assert-That ($hits[5].Kind -eq $K::FilePath -and $hits[5].Target -ceq 'Текст/файл.txt' -and $hits[5].LineNumber -eq 10 -and $hits[5].EndLineNumber -eq 25) 'Cyrillic #L10-L25 mismatch'

        # Negative cases: invalid ticket shapes, URLs, timestamps, plain IPs.
        $neg = $D::DetectInLine('CS0108 S01234 ABCDEFGHIJK-0001 https://example.com/a.html:443 12:34:56 127.0.0.1:9222')
        Assert-That ($neg.Count -eq 0) "Expected 0 false positives, got $($neg.Count): $(($neg | ForEach-Object { $_.ToString() }) -join ', ')"

        # Wide CJK/Cyrillic TerminalLineSnapshot column hit-testing.
        $buf = [PQShell.Modern.Terminal.TerminalScreenBuffer]::new(40, 2, 10)
        $parser = [PQShell.Modern.Terminal.VtAnsiParser]::new($buf)
        $parser.Feed('漢字 CANONR-0986 end')
        $lineSnap = $buf.GetVisibleLinesSnapshot()[0]
        $found = $D::FindAtColumn($lineSnap, 5)
        Assert-That ($null -ne $found -and $found.Target -ceq 'CANONR-0986' -and $found.StartColumn -eq 5 -and $found.ColumnLength -eq 11) `
            "Wide-cell column mapping mismatch: $found"
        Assert-That ($null -eq $D::FindAtColumn($lineSnap, 2)) 'Column before ticket ID must return null'

        # ProcessShellFileOpener safety plan checks.
        $err = [ref]$null
        $mdPlan = [PQShell.Modern.Terminal.ProcessShellFileOpener]::BuildOpenPlan('C:\repo\PLAN\CANONR-0986.md', 1, $err)
        Assert-That ($null -ne $mdPlan -and $mdPlan.UseShellExecute) 'Safe .md file must open via shell association'
        $ps1Plan = [PQShell.Modern.Terminal.ProcessShellFileOpener]::BuildOpenPlan('C:\repo\run.ps1', 5, $err)
        Assert-That ($null -ne $ps1Plan -and -not $ps1Plan.UseShellExecute -and $ps1Plan.FileName -ceq 'notepad.exe') 'Script .ps1 must open safely in notepad.exe, never execute'
        $exePlan = [PQShell.Modern.Terminal.ProcessShellFileOpener]::BuildOpenPlan('C:\repo\evil.exe', $null, $err)
        Assert-That ($null -eq $exePlan) 'Executable .exe must be blocked'
        $uncPlan = [PQShell.Modern.Terminal.ProcessShellFileOpener]::BuildOpenPlan('\\server\share\a.md', $null, $err)
        Assert-That ($null -eq $uncPlan) 'UNC path must be blocked'

        # DefaultTerminalReferenceRouter fallback spec/file resolution + CANONR-0933 workbench seam.
        $linkScratch = Join-Path $scratch 'link-repo'
        $planDir = Join-Path $linkScratch 'PLAN'
        $null = [IO.Directory]::CreateDirectory($planDir)
        $specFile = Join-Path $planDir 'CANONR-0986_demo.md'
        $codeFile = Join-Path $linkScratch 'demo.cs'
        [IO.File]::WriteAllText($specFile, '# spec')
        [IO.File]::WriteAllText($codeFile, '// code')

        $opener = [PQShell.Modern.Terminal.Tests.RecordingShellFileOpener]::new()
        $router = [PQShell.Modern.Terminal.DefaultTerminalReferenceRouter]::new($opener)
        $detector = [PQShell.Modern.Terminal.TerminalLinkDetector]::new($router)
        $ctx = [PQShell.Modern.Terminal.TerminalReferenceContext]@{ WorkingDirectory = $linkScratch }

        $routedEvents = [Collections.Generic.List[PQShell.Modern.Terminal.TerminalReferenceRoutedEventArgs]]::new()
        $detector.add_ReferenceRouted({ param($s, $e) $routedEvents.Add($e) })

        $rTicket = $detector.HandleClick('Open CANONR-0986 now', 6, $ctx)
        Assert-That ($rTicket.Handled -and $rTicket.HandlerName -ceq 'default-ticket-spec' -and $rTicket.ResolvedPath -ceq $specFile -and $opener.Calls.Count -eq 1) 'Default ticket spec routing failed'

        $rFile = $detector.HandleClick('Jump to demo.cs:7', 9, $ctx)
        Assert-That ($rFile.Handled -and $rFile.HandlerName -ceq 'default-file-open' -and $rFile.ResolvedPath -ceq $codeFile -and $opener.Calls[1].Item2 -eq 7) 'Default file routing failed'

        $uncMatch = [PQShell.Modern.Terminal.TerminalReferenceMatch]::new($K::FilePath, '\\host\s\a.md:1', 0, 14, 0, 14, '\\host\s\a.md', 1)
        $rUnc = $router.Route($uncMatch, $ctx)
        Assert-That (-not $rUnc.Handled -and $rUnc.Message.Contains('UNC')) 'UNC reference must be refused by router'

        # Mount CANONR-0933 Ticket Workbench override and verify unregister restores default.
        $workbenchCalls = [Collections.Generic.List[string]]::new()
        $router.RegisterTicketWorkbenchHandler([Func[string, PQShell.Modern.Terminal.TerminalReferenceContext, PQShell.Modern.Terminal.TerminalReferenceRouteResult]]{
            param($id, $c)
            $workbenchCalls.Add($id)
            return [PQShell.Modern.Terminal.TerminalReferenceRouteResult]::Success('ticket-workbench', "wb://$id")
        })
        Assert-That ($router.HasTicketWorkbenchHandler) 'HasTicketWorkbenchHandler must be true after registration'
        $rWb = $detector.HandleClick('CANONR-0986', 2, $ctx)
        Assert-That ($rWb.Handled -and $rWb.HandlerName -ceq 'ticket-workbench' -and $workbenchCalls.Count -eq 1 -and $opener.Calls.Count -eq 2) 'Ticket Workbench handler must take precedence'

        $router.UnregisterTicketWorkbenchHandler()
        $rRestored = $detector.HandleClick('CANONR-0986', 2, $ctx)
        Assert-That ($rRestored.Handled -and $rRestored.HandlerName -ceq 'default-ticket-spec' -and $routedEvents.Count -eq 4) 'Unregistering workbench handler must restore default spec opener'
    }

    Run-Case '27. ExternalTerminalLauncher wt.exe command, child context env, encoded banner, and pwsh.exe fallback' {
        $L = [PQShell.Modern.Terminal.ExternalTerminalLauncher]
        $resolver = [PQShell.Modern.Terminal.Tests.FakeExecutableResolver]::new()
        $resolver.Map['wt.exe'] = 'C:\WindowsApps\wt.exe'
        $resolver.Map['pwsh.exe'] = 'C:\Program Files\PowerShell\7\pwsh.exe'
        $starter = [PQShell.Modern.Terminal.Tests.FakeExternalProcessStarter]::new()
        $launcher = [PQShell.Modern.Terminal.ExternalTerminalLauncher]::new($resolver, $starter)

        $req = [PQShell.Modern.Terminal.ExternalTerminalPopOutRequest]@{
            SessionId        = 'sess-42'
            ProjectKey       = 'canon'
            SessionType      = [PQShell.Modern.Terminal.TerminalSessionType]::Agent
            Title            = "Робота O'Reilly"
            WorkingDirectory = 'P:\WEB\sza-unified-rules'
            SessionCommand   = 'claude --dangerously-skip-permissions'
        }

        $resWt = $launcher.PopOut($req)
        Assert-That ($resWt.Launched -and -not $resWt.UsedFallback -and $resWt.Kind -eq [PQShell.Modern.Terminal.ExternalTerminalKind]::WindowsTerminal) 'wt.exe primary launch mismatch'
        $wtArgs = @($resWt.Spec.Arguments)
        Assert-That ($wtArgs[0] -ceq 'new-tab' -and $wtArgs[1] -ceq '-d' -and $wtArgs[2] -ceq 'P:\WEB\sza-unified-rules' -and $wtArgs[3] -ceq '--title' -and $wtArgs[5] -ceq '--' -and $wtArgs -contains '-EncodedCommand') `
            "Unexpected wt.exe args: $($wtArgs -join ' | ')"

        $encIdx = [Array]::IndexOf($wtArgs, '-EncodedCommand')
        $decoded = $L::DecodePowerShellScript($wtArgs[$encIdx + 1])
        Assert-That ($decoded.Contains("O''Reilly") -and $decoded.Contains('PQShell session [canon] (Agent)') -and $decoded.Contains('not auto-run')) `
            "Decoded bootstrap script safety/context mismatch: $decoded"

        $wtPsi = $starter.Started[0]
        Assert-That (-not $wtPsi.UseShellExecute -and $wtPsi.WorkingDirectory -ceq 'P:\WEB\sza-unified-rules' -and $wtPsi.Environment['PQSHELL_POPOUT_SESSION_ID'] -ceq 'sess-42' -and $wtPsi.Environment['PQSHELL_POPOUT_PROJECT'] -ceq 'canon' -and $wtPsi.Environment['PYTHONUTF8'] -ceq '1') `
            'Child-scoped ProcessStartInfo context mismatch'

        # Fallback when wt.exe throws on start.
        $starter.ThrowOnWt = $true
        $resThrowFallback = $launcher.PopOut($req)
        Assert-That ($resThrowFallback.Launched -and $resThrowFallback.UsedFallback -and $resThrowFallback.Kind -eq [PQShell.Modern.Terminal.ExternalTerminalKind]::PowerShell) 'wt.exe exception must fall back to pwsh.exe'
        Assert-That ($resThrowFallback.Spec.Arguments -contains '-WorkingDirectory' -and $resThrowFallback.Spec.Arguments -contains 'P:\WEB\sza-unified-rules') 'pwsh.exe fallback must preserve working directory'

        # Fallback when wt.exe is missing.
        $resolver.Map.Remove('wt.exe') | Out-Null
        $starter.ThrowOnWt = $false
        $resMissingWt = $launcher.PopOut($req)
        Assert-That ($resMissingWt.Launched -and $resMissingWt.UsedFallback -and $resMissingWt.Kind -eq [PQShell.Modern.Terminal.ExternalTerminalKind]::PowerShell) 'Missing wt.exe must fall back to pwsh.exe'

        # Both missing -> structured failure.
        $resolver.Map.Remove('pwsh.exe') | Out-Null
        $resNone = $launcher.PopOut($req)
        Assert-That (-not $resNone.Launched -and -not [string]::IsNullOrWhiteSpace($resNone.Error)) 'Missing both executables must return failure'
    }

    Run-Case '28. TerminalVoiceReplyController hidden-by-default hook, Cyrillic sanitization, zero auto-submit, and explicit submit' {
        $hosts = [Collections.Generic.List[PQShell.Modern.Terminal.Tests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new()
            $hosts.Add($h)
            return $h
        }
        $session = [PQShell.Modern.Terminal.TerminalSession]::new([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
            SessionId  = 'voice-1'
            ProjectKey = 'canon'
            Title      = 'Voice Test'
            Command    = 'agent'
        }, $factory)
        $voice = [PQShell.Modern.Terminal.TerminalVoiceReplyController]::new($session)
        $provider = [PQShell.Modern.Terminal.Tests.FakeVoiceInputProvider]::new($false)
        try {
            $session.Start()
            $h = $hosts[0]

            # Hidden by default when no provider registered.
            Assert-That (-not $voice.IsVoiceButtonVisible -and $voice.State -eq [PQShell.Modern.Terminal.VoiceInputState]::Unavailable) 'Voice button must be hidden with no provider'
            $noProv = $voice.StartOrStopDictationAsync().GetAwaiter().GetResult()
            Assert-That (-not $noProv.Succeeded -and $h.WrittenBytes.Count -eq 0) 'Dictation without provider must fail without PTY writes'

            # Registering an unavailable provider keeps button hidden.
            $visEvents = [Collections.Generic.List[bool]]::new()
            $voice.add_VisibilityChanged({ param($s, $v) $visEvents.Add($v) })
            $voice.RegisterProvider($provider)
            Assert-That (-not $voice.IsVoiceButtonVisible) 'Unavailable provider must keep voice button hidden'

            # Availability transition shows button.
            $provider.SetAvailable($true)
            Assert-That ($voice.IsVoiceButtonVisible -and $visEvents.Count -eq 1 -and $visEvents[0]) 'Available provider must show voice button'

            # Dictation with embedded newline inserts sanitized text WITHOUT auto-submitting.
            $inserted = [Collections.Generic.List[PQShell.Modern.Terminal.TerminalVoicePromptInsertedEventArgs]]::new()
            $voice.add_DictatedTextInserted({ param($s, $e) $inserted.Add($e) })
            $r1 = $voice.StartOrStopDictationAsync('uk').GetAwaiter().GetResult()
            Assert-That ($r1.Succeeded -and $voice.PromptText -ceq 'Привіт рядок 2' -and $inserted.Count -eq 1 -and -not $inserted[0].AutoSubmitted -and $h.WrittenBytes.Count -eq 0) `
                "Dictation must sanitize newlines and never auto-submit: '$($voice.PromptText)', writes=$($h.WrittenBytes.Count)"

            # Second dictation appends without auto-submit.
            $provider.NextResult = [PQShell.Modern.Terminal.VoiceDictationResult]::FromText("  ще текст`r`nтут  ")
            $null = $voice.StartOrStopDictationAsync().GetAwaiter().GetResult()
            Assert-That ($voice.PromptText -ceq 'Привіт рядок 2 ще текст тут' -and $h.WrittenBytes.Count -eq 0) 'Second dictation must append without auto-submitting'

            # Direct draft insert strips CR/LF and never sends Enter.
            Assert-That ($voice.InsertDictatedTextIntoSessionWithoutSubmit("draft1`r`ndraft2")) 'Draft insert failed'
            $draftText = [Text.Encoding]::UTF8.GetString($h.WrittenBytes[0])
            Assert-That ($draftText -ceq 'draft1 draft2' -and -not $draftText.Contains("`r") -and -not $draftText.Contains("`n")) 'Direct draft insert must never emit Enter/newline'

            # Explicit SubmitPrompt writes PromptText + CR and clears box.
            $submitted = [Collections.Generic.List[PQShell.Modern.Terminal.TerminalVoicePromptSubmittedEventArgs]]::new()
            $voice.add_PromptSubmitted({ param($s, $e) $submitted.Add($e) })
            Assert-That ($voice.SubmitPrompt() -and $voice.PromptText -ceq '' -and $submitted.Count -eq 1) 'Explicit SubmitPrompt failed'
            $sentText = [Text.Encoding]::UTF8.GetString($h.WrittenBytes[1])
            Assert-That ($sentText -ceq "Привіт рядок 2 ще текст тут`r") "Unexpected submitted PTY payload: '$sentText'"

            # Unregister hides button again.
            $voice.UnregisterProvider()
            Assert-That (-not $voice.IsVoiceButtonVisible) 'Unregistering provider must hide voice button'
        }
        finally {
            $voice.Dispose()
            $session.Dispose()
        }
    }

    Run-Case '29. Static W2/W3/W8, zero-hex, zero-unsafe, zero-network, zero-DllImport, and shell/settings wiring guards (CANONR-0987)' {
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')

        foreach ($path in @($surfaceHostAdapterPath, $workerLaunchPolicyPath, $deckModulePath)) {
            $raw = [IO.File]::ReadAllText($path)
            $code = Remove-CsComments $raw
            $name = [IO.Path]::GetFileName($path)
            Assert-That ($code -notmatch '\bunsafe\b') "Forbidden unsafe keyword in $name"
            Assert-That (@(Find-DllImports $code).Count -eq 0) "Forbidden DllImport in $name"
            Assert-That (@(Find-NetworkApiHits $raw).Count -eq 0) "Forbidden network/socket API in $name (invariant 11)"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour/hex violation in $name"
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $name"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $name"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $name"
            Assert-That ($raw -notmatch '\.\.\.') "Triple-dot ellipsis forbidden in $name; use .."
        }

        $deckModText = [IO.File]::ReadAllText($deckModulePath)
        Assert-That ($deckModText -match 'class\s+TerminalDeckModule\s*:\s*IPqPanelModule\s*,\s*IDisposable') 'TerminalDeckModule must implement IPqPanelModule and IDisposable'
        Assert-That ($deckModText.Contains('deck.host-workers-toggle') -and $deckModText.Contains('deck.redock-all') -and $deckModText.Contains('TerminalSettingsChanged')) `
            'TerminalDeckModule missing host-workers toggle, redock-all command, or TerminalSettingsChanged sync'

        $adapterText = [IO.File]::ReadAllText($surfaceHostAdapterPath)
        Assert-That ($adapterText -match 'class\s+TerminalSurfaceHostAdapter\s*:\s*ITerminalSurfaceHost\s*,\s*IDisposable') 'TerminalSurfaceHostAdapter must implement ITerminalSurfaceHost and IDisposable'

        $regText = [IO.File]::ReadAllText($moduleRegistryPath)
        Assert-That ($regText.Contains('PqSurfaceIds.TerminalDeck => CreateTerminalDeckModule') -and $regText.Contains('TerminalDeckModule?')) `
            'PqModuleRegistry must mount TerminalDeckModule for PqSurfaceIds.TerminalDeck'

        $shellText = [IO.File]::ReadAllText($modernShellWindowPath)
        foreach ($tok in @('TerminalDeckModule', 'TerminalSessionManager', 'TerminalSurfaceHost', 'WorkerLaunchPolicy', 'AttachTerminalSessionMirror')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }
        Assert-That (@(Find-NetworkApiHits $shellText).Count -eq 0) 'ModernShellWindow.cs must not open network ports (invariant 11)'

        $bootText = [IO.File]::ReadAllText($bootstrapShellSpecPath)
        foreach ($tok in @('terminal-settings', 'terminal.host-workers-in-deck', 'terminal.scrollback-lines', 'terminal.waiting-input-alerts', 'terminal.waiting-input-chime')) {
            Assert-That ($bootText.Contains($tok)) "BootstrapShellSpec.cs missing '$tok'"
        }

        $kitHostText = [IO.File]::ReadAllText($pqKitHostPath)
        foreach ($tok in @('TerminalSettingsChanged', 'SetHostWorkersInDeck', 'SetTerminalScrollbackLines', 'SetTerminalWaitingInputAlerts', 'SetTerminalWaitingInputChime')) {
            Assert-That ($kitHostText.Contains($tok)) "PqKitHost.cs missing '$tok'"
        }

        $floatText = [IO.File]::ReadAllText($floatingTabWindowPath)
        Assert-That ($floatText.Contains('onFocusChanged') -and $floatText.Contains('OnWindowActivated') -and $floatText.Contains('OnWindowDeactivated')) `
            'FloatingTabWindow.cs must forward Activated/Deactivated focus events for alert muting'
    }

    Run-Case '30. TerminalSurfaceHostAdapter ITerminalSurfaceHost compliance, live ConPTY attach/detach, and mirror seam' {
        $hosts = [Collections.Generic.List[PQShell.Modern.Terminal.Tests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new()
            $hosts.Add($h)
            return $h
        }
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $adapter = [PQShell.Modern.Terminal.TerminalSurfaceHostAdapter]::new($mgr)
        $mirror = [PQShell.Modern.Terminal.Tests.RecordingTerminalMirror]::new()
        try {
            Assert-That ($adapter -is [PQShell.Modern.Surfaces.ITerminalSurfaceHost]) 'Adapter must implement ITerminalSurfaceHost'
            Assert-That ($adapter.MaxScrollbackLines -eq 10000 -and $adapter.SupportsSearch) 'Adapter defaults mismatch'
            Assert-That ($adapter.ThemeTokens.ValidateRoleNames().Count -eq 0) 'Adapter ThemeTokens must use valid Sza.UiKit role names'

            $session = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId  = 'adapt-1'
                ProjectKey = 'canon'
                SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Agent
                Title      = 'Adapter Agent'
                Command    = 'agent'
            })
            $h = $hosts[0]
            $h.ExitOnCtrlC = $false

            $attachedIds = [Collections.Generic.List[string]]::new()
            $detachedIds = [Collections.Generic.List[string]]::new()
            $adapter.add_SessionAttached({ param($s, $e) $attachedIds.Add($e.SessionId) })
            $adapter.add_SessionDetached({ param($s, $e) $detachedIds.Add($e.SessionId) })

            $adapter.AttachSession($session)
            Assert-That ($adapter.AttachedSessionId -ceq 'adapt-1' -and $session.AttachedUiCount -eq 1 -and $attachedIds.Count -eq 1) 'AttachSession failed'

            $sub = $adapter.SubscribeAttachedMirror($mirror)
            try {
                Assert-That ($mirror.Snapshots.Count -eq 1 -and $mirror.Snapshots[0].Metadata.SessionId -ceq 'adapt-1') 'Mirror snapshot missing'

                $h.EmitUtf8("`e[32mПривіт світ`e[0m`r`n")
                $adapter.AppendOutput("`e[31merror line`e[0m", [PQShell.Modern.Surfaces.TerminalSurfaceTone]::Danger)
                Assert-That ($adapter.LineCount -ge 2) "Expected >=2 lines, got $($adapter.LineCount)"
                $errLine = @($adapter.VisibleLines | Where-Object { $_.Text -eq 'error line' }) | Select-Object -First 1
                Assert-That ($null -ne $errLine -and $errLine.ToneBadge -eq '[ERR]' -and $errLine.PaletteRole -eq 'DangerInk') 'Tone/ANSI strip mismatch'

                Assert-That ($adapter.Search('Привіт') -ge 1 -and $null -ne $adapter.NextSearchMatch() -and $null -ne $adapter.PreviousSearchMatch()) 'Adapter search navigation failed'

                $adapter.SendInput('status', $true)
                $adapter.SendControlSignal('SIGINT')
                $adapter.Resize(140, 42)
                Assert-That ($h.WrittenBytes.Count -eq 1 -and [Text.Encoding]::UTF8.GetString($h.WrittenBytes[0]) -ceq "status`r") 'Adapter input forwarding mismatch'
                Assert-That ($h.CtrlCCount -eq 1) 'Adapter SIGINT must call SendCtrlC'
                Assert-That ($h.Columns -eq 140 -and $h.Rows -eq 42 -and $adapter.Columns -eq 140 -and $adapter.Rows -eq 42) 'Adapter resize forwarding mismatch'
                Assert-That ($mirror.Chunks.Count -ge 1 -and $mirror.Inputs.Count -eq 2 -and $mirror.Resizes.Count -eq 1) 'Mirror did not receive live deltas'

                $adapter.MaxScrollbackLines = 150
                Assert-That ($adapter.ActiveBuffer.ScrollbackCapacity -eq 150) 'MaxScrollbackLines must update active buffer capacity'
            }
            finally {
                $sub.Dispose()
            }

            $adapter.DetachSession()
            Assert-That ($null -eq $adapter.AttachedSessionId -and $detachedIds.Count -eq 1 -and $session.IsAlive -and $session.AttachedUiCount -eq 0) 'DetachSession must keep live session running'
        }
        finally {
            $adapter.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '31. WorkerDeckLaunchPolicy defaults, ModernUiStateStore round-trip, external toggle, and one-click pop-out' {
        $pfRoot = Join-Path $scratch 'worker-policy-state'
        $null = [IO.Directory]::CreateDirectory($pfRoot)

        # Backward-compatible load of older modern-ui-state.json missing new Terminal fields.
        [IO.File]::WriteAllText((Join-Path $pfRoot 'modern-ui-state.json'), '{"SchemaVersion":1,"Theme":"Dark","Density":"Compact"}')
        $legacyLoaded = [PQShell.Modern.State.ModernUiStateStore]::Load($pfRoot)
        Assert-That (-not $legacyLoaded.HostWorkersInDeck -and $legacyLoaded.TerminalScrollbackLines -eq 10000 -and $legacyLoaded.TerminalWaitingInputAlerts -and $legacyLoaded.TerminalWaitingInputChime) `
            'Older modern-ui-state.json must adopt owner-approved Terminal defaults on load'

        $hosts = [Collections.Generic.List[PQShell.Modern.Terminal.Tests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new()
            $hosts.Add($h)
            return $h
        }
        $resolver = [PQShell.Modern.Terminal.Tests.FakeExecutableResolver]::new()
        $resolver.Map['wt.exe'] = 'C:\WindowsApps\wt.exe'
        $resolver.Map['pwsh.exe'] = 'C:\Program Files\PowerShell\7\pwsh.exe'
        $starter = [PQShell.Modern.Terminal.Tests.FakeExternalProcessStarter]::new()
        $launcher = [PQShell.Modern.Terminal.ExternalTerminalLauncher]::new($resolver, $starter)
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $policy = [PQShell.Modern.Terminal.WorkerDeckLaunchPolicy]::FromStateStore($mgr, $pfRoot, $launcher)
        try {
            Assert-That (-not $policy.HostWorkersInDeck -and $policy.DefaultTarget -eq [PQShell.Modern.Terminal.WorkerLaunchTarget]::ExternalTerminal) 'Default worker launch must open its own window'
            $policy.SetHostWorkersInDeck($true)

            $req1 = [PQShell.Modern.Terminal.WorkerDeckLaunchRequest]::ForPqWorker('C:\tools\pq.ps1', $pfRoot, 'alpha', 'alpha:ALP-0001')
            $resDeck = $policy.LaunchWorker($req1)
            Assert-That ($resDeck.Launched -and $resDeck.Target -eq [PQShell.Modern.Terminal.WorkerLaunchTarget]::SessionDeck -and $null -ne $resDeck.DeckSession -and $resDeck.DeckSession.Metadata.SessionType -eq [PQShell.Modern.Terminal.TerminalSessionType]::Worker) `
                'Default LaunchWorker must start a Worker session inside the deck'

            # One-click Pop out keeps the deck session running.
            $pop = $policy.PopOutWorkerToExternalTerminal($resDeck.DeckSession.SessionId)
            Assert-That ($pop.Launched -and $resDeck.DeckSession.IsAlive -and $starter.Started.Count -eq 1) 'Pop out must launch external terminal without killing deck session'

            # Toggle to external console and verify persistence.
            $toggled = $policy.ToggleHostWorkersInDeck()
            Assert-That (-not $toggled -and -not $policy.HostWorkersInDeck -and -not [PQShell.Modern.State.ModernUiStateStore]::Load($pfRoot).HostWorkersInDeck) 'Toggling HostWorkersInDeck must persist false'

            $resExt = $policy.LaunchWorker([PQShell.Modern.Terminal.WorkerDeckLaunchRequest]::ForPqWorker('C:\tools\pq.ps1', $pfRoot, 'alpha'))
            Assert-That ($resExt.Launched -and $resExt.Target -eq [PQShell.Modern.Terminal.WorkerLaunchTarget]::ExternalTerminal -and $starter.Started.Count -eq 2 -and $mgr.Count -eq 1) `
                'External mode must launch worker externally instead of adding a deck tab'

            # One-shot override still allows launching in deck.
            $reqOverride = [PQShell.Modern.Terminal.WorkerDeckLaunchRequest]::ForPqWorker('C:\tools\pq.ps1', $pfRoot, 'beta')
            $reqOverride.OverrideTarget = [PQShell.Modern.Terminal.WorkerLaunchTarget]::SessionDeck
            $resOv = $policy.LaunchWorker($reqOverride)
            Assert-That ($resOv.Launched -and $resOv.Target -eq [PQShell.Modern.Terminal.WorkerLaunchTarget]::SessionDeck -and $mgr.Count -eq 2) 'OverrideTarget must take precedence over default'
        }
        finally {
            $mgr.Dispose()
        }
    }

    Run-Case '33. WorkerDeckLaunchRequest single-pass and drain start modes (CANONR-1396)' {
        $modeRoot = Join-Path $scratch 'worker-start-modes'
        $null = [IO.Directory]::CreateDirectory($modeRoot)
        $Mode = [PQShell.Modern.Terminal.WorkerStartMode]
        $std = [PQShell.Modern.Terminal.WorkerDeckLaunchRequest]::ForPqWorker('C:\tools\pq.ps1', $modeRoot, 'alpha')
        Assert-That ($std.Command -ceq 'pwsh -NoLogo -NoProfile -File "C:\tools\pq.ps1" start -Repo alpha' -and $std.Title -ceq 'Worker alpha') 'Standard mode must keep the exact legacy command and title'
        $one = [PQShell.Modern.Terminal.WorkerDeckLaunchRequest]::ForPqWorker('C:\tools\pq.ps1', $modeRoot, 'alpha', $null, $null, $null, $Mode::SinglePass)
        Assert-That ($one.Command -ceq 'pwsh -NoLogo -NoProfile -File "C:\tools\pq.ps1" start -MaxTickets 1 -Repo alpha' -and $one.Title -ceq 'Worker alpha (1 Pass)') 'Single pass must add -MaxTickets 1 after start and name the mode in the title'
        $oneTicket = [PQShell.Modern.Terminal.WorkerDeckLaunchRequest]::ForPqWorker('C:\tools\pq.ps1', $modeRoot, $null, 'alpha:ALP-0001', $null, $null, $Mode::SinglePass)
        Assert-That ($oneTicket.Command -ceq 'pwsh -NoLogo -NoProfile -File "C:\tools\pq.ps1" start -MaxTickets 1 -Ticket alpha:ALP-0001' -and $oneTicket.Title -ceq 'Worker alpha:ALP-0001 (1 Pass)') 'Single pass must combine with a ticket pin'
        $drain = [PQShell.Modern.Terminal.WorkerDeckLaunchRequest]::ForPqWorker('C:\tools\pq.ps1', $modeRoot, $null, $null, $null, $null, $Mode::Drain)
        Assert-That ($drain.Command -ceq 'pwsh -NoLogo -NoProfile -File "C:\tools\pq.ps1" start -Drain' -and $drain.Title -ceq 'Portfolio Worker (Drain)') 'Drain must add -Drain after start and name the mode in the title'
        $named = [PQShell.Modern.Terminal.WorkerDeckLaunchRequest]::ForPqWorker('C:\tools\pq.ps1', $modeRoot, 'alpha', $null, 'Custom', $null, $Mode::Drain)
        Assert-That ($named.Title -ceq 'Custom' -and $named.Command.Contains('-Drain')) 'An explicit title must win over the mode suffix'

        $hosts = [Collections.Generic.List[PQShell.Modern.Terminal.Tests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new()
            $hosts.Add($h)
            return $h
        }
        $resolver = [PQShell.Modern.Terminal.Tests.FakeExecutableResolver]::new()
        $resolver.Map['wt.exe'] = 'C:\WindowsApps\wt.exe'
        $resolver.Map['pwsh.exe'] = 'C:\Program Files\PowerShell\7\pwsh.exe'
        $starter = [PQShell.Modern.Terminal.Tests.FakeExternalProcessStarter]::new()
        $launcher = [PQShell.Modern.Terminal.ExternalTerminalLauncher]::new($resolver, $starter)
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $policy = [PQShell.Modern.Terminal.WorkerDeckLaunchPolicy]::new($mgr, $launcher)
        try {
            $policy.SetHostWorkersInDeck($true)
            $deckOne = $policy.LaunchWorker($one)
            Assert-That ($deckOne.Launched -and $deckOne.Target -eq [PQShell.Modern.Terminal.WorkerLaunchTarget]::SessionDeck -and $deckOne.DeckSession.Metadata.Command.Contains('-MaxTickets 1')) 'Deck-hosted single pass must carry its flag into the deck session'
            $policy.SetHostWorkersInDeck($false)
            $extDrain = $policy.LaunchWorker($drain)
            Assert-That ($extDrain.Launched -and $extDrain.Target -eq [PQShell.Modern.Terminal.WorkerLaunchTarget]::ExternalTerminal -and $starter.Started.Count -eq 1) 'Drain must open its own window by default instead of adding a deck tab'
        }
        finally {
            $mgr.Dispose()
        }
    }

    Run-Case '32. TerminalDeckRuntime end-to-end CANONR-0931 Section 6 proof (6 tabs, split+tearoff, AI Cyrillic input, alerts, mirror)' {
        $hostsById = @{}
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.Tests.FakeConPtyHost]::new()
            $script:lastCreatedHost = $h
            return $h
        }
        $chime = [PQShell.Modern.Terminal.Tests.FakeChimePlayer]::new()
        $sink = [PQShell.Modern.Terminal.Tests.FakeAlertSink]::new()
        $nav = [PQShell.Modern.Terminal.Tests.FakeFocusNavigator]::new()
        $resolver = [PQShell.Modern.Terminal.Tests.FakeExecutableResolver]::new()
        $resolver.Map['wt.exe'] = 'C:\WindowsApps\wt.exe'
        $starter = [PQShell.Modern.Terminal.Tests.FakeExternalProcessStarter]::new()
        $launcher = [PQShell.Modern.Terminal.ExternalTerminalLauncher]::new($resolver, $starter)

        $now = [DateTimeOffset]::UtcNow
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $runtime = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new(
            $mgr,
            $launcher,
            [PQShell.Modern.Terminal.TerminalDeckSettingsSnapshot]::new(),
            $null,
            $null,
            $chime,
            $sink,
            $nav,
            [Func[DateTimeOffset]]{ return $now })
        $mirror = [PQShell.Modern.Terminal.Tests.RecordingTerminalMirror]::new()
        $mirrorSub = $runtime.AttachRemoteMirror($mirror)
        try {
            Assert-That ($runtime.ActiveMirrorCount -eq 1) 'ActiveMirrorCount must track attached remote mirror'

            # 6.1: 3 interactive agent sessions, 2 robot workers, 1 build command inside one Session Deck with live badges.
            foreach ($spec in @(
                @{ id = 'ag-1'; proj = 'canon'; type = [PQShell.Modern.Terminal.TerminalSessionType]::Agent; title = 'Agent 1'; cmd = 'agent1' },
                @{ id = 'ag-2'; proj = 'canon'; type = [PQShell.Modern.Terminal.TerminalSessionType]::Agent; title = 'Agent 2'; cmd = 'agent2' },
                @{ id = 'ag-3'; proj = 'fms';   type = [PQShell.Modern.Terminal.TerminalSessionType]::Agent; title = 'Agent 3'; cmd = 'agent3' },
                @{ id = 'wk-1'; proj = 'canon'; type = [PQShell.Modern.Terminal.TerminalSessionType]::Worker; title = 'Worker 1'; cmd = 'pwsh -File pq.ps1' },
                @{ id = 'wk-2'; proj = 'fms';   type = [PQShell.Modern.Terminal.TerminalSessionType]::Worker; title = 'Worker 2'; cmd = 'pwsh -File pq.ps1' },
                @{ id = 'bd-1'; proj = 'fms';   type = [PQShell.Modern.Terminal.TerminalSessionType]::Build; title = 'Build 1'; cmd = 'dotnet build' }
            )) {
                $null = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                    SessionId = $spec.id; ProjectKey = $spec.proj; SessionType = $spec.type; Title = $spec.title; Command = $spec.cmd
                })
                $hostsById[$spec.id] = $script:lastCreatedHost
            }
            Assert-That ($runtime.DeckController.TabCount -eq 6 -and $runtime.DeckController.GetGroupedTabs().Count -eq 3) 'Expected 6 tabs across 3 type groups (Agent Sessions, Workers, Builds)'
            Assert-That ($runtime.StateDetector.GetState('ag-1').BadgeState -eq [PQShell.Modern.Terminal.TerminalBadgeState]::Working) 'Active sessions must show Working badge'

            # 6.2: Split 2 tabs side by side and tear off a 3rd tab to a second monitor without interrupting output.
            $runtime.DeckController.SetSplitLayout([PQShell.Modern.Terminal.SplitLayoutMode]::Horizontal2)
            $monitors = [PQShell.Modern.Terminal.ScreenRect[]]@(
                [PQShell.Modern.Terminal.ScreenRect]::new(0, 0, 1920, 1080),
                [PQShell.Modern.Terminal.ScreenRect]::new(1920, 0, 1920, 1080)
            )
            $hostsById['ag-3'].EmitUtf8("before-tearoff`r`n")
            $floatState = $runtime.DeckController.TearOffTab('ag-3', 2100, 160, $monitors)
            $hostsById['ag-3'].EmitUtf8("during-float`r`n")
            Assert-That ($floatState.Bounds.Left -ge 1920 -and $runtime.DeckController.FloatingTabCount -eq 1 -and $mgr.GetSession('ag-3').AttachedUiCount -ge 1) 'Tear-off to second monitor must clamp and stay attached'
            Assert-That ($runtime.DeckController.RedockTab('ag-3')) 'RedockTab failed'
            $hostsById['ag-3'].EmitUtf8("after-redock`r`n")
            $ag3Text = $runtime.DeckController.GetBinding('ag-3').ScreenBuffer.GetAllPlainText()
            Assert-That ($ag3Text.Contains('before-tearoff') -and $ag3Text.Contains('during-float') -and $ag3Text.Contains('after-redock')) 'Tear-off/redock interrupted output continuity'

            # 6.3: Interactive keys + Cyrillic/Russian input forwarded through ITerminalSurfaceHost adapter.
            $runtime.DeckController.ActivateTab('ag-1')
            Assert-That ($runtime.SurfaceAdapter.AttachedSessionId -ceq 'ag-1') 'SurfaceAdapter must follow active deck tab'
            $arrowDown = [PQShell.Modern.Terminal.TerminalKeyTranslator]::TranslateKey([PQShell.Modern.Terminal.TerminalVirtualKey]::Down, [PQShell.Modern.Terminal.TerminalKeyModifiers]::None, $false)
            $runtime.SurfaceAdapter.SendInput($arrowDown, $false)
            $runtime.SurfaceAdapter.SendInput('Підтверджую', $true)
            Assert-That ($hostsById['ag-1'].WrittenBytes.Count -eq 2 -and [Text.Encoding]::UTF8.GetString($hostsById['ag-1'].WrittenBytes[1]) -ceq "Підтверджую`r") 'Interactive menu key and Cyrillic input mismatch'

            # 6.4: Background tab waiting for input turns amber, rings chime, raises alert, and focuses tab on click.
            $runtime.AlertService.NotifyWindowFocusChanged($true, $null)
            $runtime.AlertService.NotifyTabFocused('ag-1')
            $hostsById['ag-2'].EmitUtf8("Continue? (y/n): ")
            Assert-That ($runtime.StateDetector.GetState('ag-2').BadgeState -eq [PQShell.Modern.Terminal.TerminalBadgeState]::WaitingForInput) 'Background prompt must enter WaitingForInput (amber)'
            Assert-That ($sink.Alerts.Count -eq 1 -and $sink.Alerts[0].SessionId -ceq 'ag-2' -and $chime.PlayCount -eq 1) 'Background waiting prompt must raise alert and play chime'
            $sink.ActivateCallbacks[0].Invoke()
            Assert-That ($nav.Requests.Count -eq 1 -and $nav.Requests[0].SessionId -ceq 'ag-2') 'Clicking alert must focus that exact tab'

            # Live settings update disables chime and shrinks scrollback capacity across tabs.
            $runtime.ApplySettings([PQShell.Modern.Terminal.TerminalDeckSettingsSnapshot]@{
                HostWorkersInDeck         = $false
                TerminalScrollbackLines   = 500
                WaitingInputAlertsEnabled = $true
                WaitingInputChimeEnabled  = $false
            })
            Assert-That ($runtime.DeckController.GetBinding('ag-1').ScreenBuffer.ScrollbackCapacity -eq 500 -and $runtime.SurfaceAdapter.MaxScrollbackLines -eq 500 -and -not $runtime.AlertService.Options.ChimeEnabled -and -not $runtime.WorkerLaunchPolicy.HostWorkersInDeck) `
                'ApplySettings must propagate scrollback, alert/chime, and HostWorkersInDeck live'

            # Mirror received snapshots and live deltas across all sessions.
            Assert-That ($mirror.Snapshots.Count -eq 6 -and $mirror.Chunks.Count -ge 4) "Expected 6 snapshots and >=4 chunks on remote mirror, got $($mirror.Snapshots.Count)/$($mirror.Chunks.Count)"
        }
        finally {
            $mirrorSub.Dispose()
            $runtime.Dispose()
            $mgr.Dispose()
        }
        Assert-That ($runtime.ActiveMirrorCount -eq 0) 'Disposing mirror handle must decrement ActiveMirrorCount'
    }
}
finally {
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$clock.Stop()
$summary = ('pqshell-terminal: {0} case(s), {1} passed, {2} failed, {3:N2} s' -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
Write-Host $summary -ForegroundColor $(if ($failed -eq 0) { 'Green' } else { 'Red' })
exit $(if ($failed -eq 0) { 0 } else { 1 })
