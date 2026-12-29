#requires -Version 7.0
<#
.SYNOPSIS
    Fast contract and behavioral checks for PQShell.Modern voice provider, overlay strip,
    New Spec dictation, Session Deck voice reply wiring, workbench/remarks adapters, and hotkey
    (CANONR-1013).
.DESCRIPTION
    Compiles pure-.NET PQShell.Modern voice, dialog, terminal-core, and workbench files in memory
    via .NET 10 Add-Type (zero dotnet build subprocess). Cases:
      1  W2/W3/W8 UI standard, zero raw hex, Invariant 11 zero listening network ports, zero default
         cloud uploads, zero unsafe, zero product literals, house style .., and winmm.dll 10-function
         P/Invoke contract over modern/Voice/*.cs and touched wiring files (with negative fixtures)
      2  shared voice-settings.json parity with V1 (CANONR-1007): defaults, V1 JSON round-trip,
         SZA_PORTFOLIO_ROOT, corrupt JSON fallback, CloudFallbackEnabled=false enforcement, credential
         rejection, and pq_voice completed preservation vs cancelled-only cleanup
      3  PCM WAV 44-byte RIFF/WAVE header, RMS/peak levels, pause-excluded duration math, and
         microphone health/guidance diagnostics (ms-settings:privacy-microphone, non-blocking copy)
      4  DesktopVoiceInputProvider (IVoiceInputProvider) state transitions, cancel cleanup, verbatim
         transcript & preserved WAV path on success/failure, mic-unavailable error, and cloud gate
      5  VoiceOverlayStripController (level clamping, mm:ss timer, Auto/Russian/Ukrainian/English,
         Pause/Resume/Cancel/Finish, mic-settings fallback) + static VoiceOverlayStripControl checks
      6  TerminalDeckRuntime + TerminalVoiceReplyController Session Deck wiring: Cyrillic/English
         sanitization, zero auto-submit, zero PTY writes until explicit SubmitPrompt(), zero ticket
      7  NewSpecController & NewSpecDialog wiring: verbatim transcript merge, auto-attached WAV
         (IsVoiceAudio = true), survives CleanupPasteDir(), included in DraftSpecRequest.Attachments,
         plus static newspec.dictate EditorCommand/KitCommand checks
      8  ModernTicketVoiceNoteProvider (ITicketVoiceNoteProvider) & ModernRemarksVoiceService
         (IModernRemarksVoiceService): open ticket WAV import, archived read-only refusal,
         TicketActionStripController DictateVoiceNote visibility, CreatedSeparateTicket == false
      9  configurable in-app dictation hotkey in ModernUiStateStore, PqKitHost, BootstrapShellSpec,
         ModernShellWindow, PqModuleRegistry, and PqKitGlyphs action.mic
     10  assert-portable.ps1 clean on modern/Voice/ and provable-failable negative guard fixtures
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modernRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern'
$voiceRoot = Join-Path $modernRoot 'Voice'
$assertPortable = Join-Path $repoRoot 'tools\harness\assert-portable.ps1'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-modern-voice-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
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

function Remove-CsCommentsAndStrings([string]$Source) {
    $sb = [Text.StringBuilder]::new($Source.Length)
    $i = 0
    $len = $Source.Length
    while ($i -lt $len) {
        $c = $Source[$i]
        $next = if ($i + 1 -lt $len) { $Source[$i + 1] } else { [char]0 }
        if ($c -eq '/' -and $next -eq '/') {
            while ($i -lt $len -and $Source[$i] -ne "`n") { $i++ }
            continue
        }
        if ($c -eq '/' -and $next -eq '*') {
            $i += 2
            while ($i + 1 -lt $len -and -not ($Source[$i] -eq '*' -and $Source[$i + 1] -eq '/')) { $i++ }
            $i += 2
            continue
        }
        if ($c -eq '@' -and $next -eq '"') {
            $i += 2
            [void]$sb.Append('""')
            while ($i -lt $len) {
                if ($Source[$i] -eq '"') {
                    if ($i + 1 -lt $len -and $Source[$i + 1] -eq '"') { $i += 2; continue }
                    $i++; break
                }
                $i++
            }
            continue
        }
        if ($c -eq '"') {
            $i++
            [void]$sb.Append('""')
            while ($i -lt $len) {
                if ($Source[$i] -eq '\') { $i += 2; continue }
                if ($Source[$i] -eq '"') { $i++; break }
                $i++
            }
            continue
        }
        [void]$sb.Append($c)
        $i++
    }
    return $sb.ToString()
}

$rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
$rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
$rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
$rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
$rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
$rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
$rxNetwork = [regex]::new('\b(?:HttpListener|TcpListener|UdpClient|Socket|WebSocket|HttpClient|WebClient|WebRequest|Kestrel|WebApplication|System\.Net\.Http|System\.Net\.Sockets)\b')
$rxProductLiteral = [regex]::new('(?i)\b(?:FastMediaSorter|CyrFlip|PhotoSorter|SmartAlbum|SZA_MEDIA)\b')
$rxUnsafe = [regex]::new('\bunsafe\b')
$rxEllipsis = [regex]::new('\.\.\.')
$rxHexString = [regex]::new('"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')

$modelsPath = Join-Path $voiceRoot 'ModernVoiceModels.cs'
$recorderPath = Join-Path $voiceRoot 'Win32WaveInAudioRecorder.cs'
$providerPath = Join-Path $voiceRoot 'DesktopVoiceInputProvider.cs'
$adaptersPath = Join-Path $voiceRoot 'ModernVoiceAdapters.cs'
$overlayPath = Join-Path $voiceRoot 'VoiceOverlayStripControl.cs'

$oldPortfolioRoot = $env:SZA_PORTFOLIO_ROOT

try {
    Run-Case '1. W2/W3/W8, zero hex, zero network ports, zero unsafe, winmm.dll P/Invoke contract' {
        $voiceFiles = @(Get-ChildItem -LiteralPath $voiceRoot -Filter '*.cs' -File | Sort-Object Name)
        Assert-That ($voiceFiles.Count -eq 5) "Expected 5 files under modern/Voice/, got $($voiceFiles.Count)"
        foreach ($f in $voiceFiles) {
            $raw = [IO.File]::ReadAllText($f.FullName)
            $code = Remove-CsCommentsAndStrings $raw
            Assert-That ($raw.StartsWith('#nullable enable')) "$($f.Name) must start with #nullable enable"
            Assert-That ($raw.Split("`n").Count -le 1500) "$($f.Name) exceeds 1500 lines"
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $($f.Name)"
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $($f.Name)"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $($f.Name)"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $($f.Name)"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour violation in $($f.Name)"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $($f.Name)"
            Assert-That (-not $rxNetwork.IsMatch($code)) "Invariant 11 network violation in $($f.Name)"
            Assert-That (-not $rxUnsafe.IsMatch($code)) "unsafe keyword forbidden in $($f.Name)"
            Assert-That (-not $rxProductLiteral.IsMatch($raw)) "Product literal forbidden in $($f.Name)"
            Assert-That (-not $rxHexString.IsMatch($raw)) "Raw hex literal forbidden in $($f.Name)"
            Assert-That (-not $rxEllipsis.IsMatch($raw)) "House style violation ('...') in $($f.Name); use '..'"
        }

        $recText = [IO.File]::ReadAllText($recorderPath)
        foreach ($fn in @(
            'waveInGetNumDevs', 'waveInGetDevCapsW', 'waveInOpen', 'waveInPrepareHeader',
            'waveInAddBuffer', 'waveInStart', 'waveInStop', 'waveInReset',
            'waveInUnprepareHeader', 'waveInClose')) {
            Assert-That ($recText.Contains("[DllImport(`"winmm.dll`"") -and $recText.Contains("extern uint $fn(")) "Missing winmm.dll P/Invoke: $fn"
        }
        Assert-That ($recText.Contains('GCHandle.Alloc(data, GCHandleType.Pinned)')) 'Buffers must be pinned with GCHandle'
        Assert-That ($recText.Contains('ThreadPool.QueueUserWorkItem')) 'waveIn callback must offload PCM work off-callback'
    }

    # Compile pure-.NET voice + dialog + terminal-core + workbench subset once in memory (fast, no MSBuild).
    $compileDir = Join-Path $scratch 'cs'
    $null = [IO.Directory]::CreateDirectory($compileDir)
    $terminalCoreRels = @(
        'Terminal\ConPtyNative.cs',
        'Terminal\ConPtyProcess.cs',
        'Terminal\FileDoSessionHostClient.cs',
        'Terminal\FileDoSessionHost.cs',
        'Terminal\FileDoSessionSyncCoordinator.cs',
        'Terminal\TerminalCell.cs',
        'Terminal\TerminalScreenBuffer.cs',
        'Terminal\VtAnsiParser.cs',
        'Terminal\TerminalSession.cs',
        'Terminal\TerminalSessionManager.cs',
        'Terminal\TerminalLogExporter.cs',
        'Terminal\TerminalThemePalette.cs',
        'Terminal\TerminalViewportControl.cs',
        'Terminal\TerminalSearchBar.cs',
        'Terminal\SplitPaneHost.cs',
        'Terminal\FloatingTabWindow.cs',
        'Terminal\SessionDeckControl.cs',
        'Terminal\SessionDeckWindow.cs',
        'Terminal\SessionStateDetector.cs',
        'Terminal\SessionAlertService.cs',
        'Terminal\SafeCloseSessionDialog.cs',
        'Terminal\ITerminalReferenceRouter.cs',
        'Terminal\TerminalLinkDetector.cs',
        'Terminal\ExternalTerminalLauncher.cs',
        'Terminal\TerminalVoiceReplyBar.cs',
        'Terminal\TerminalSurfaceHostAdapter.cs',
        'Terminal\WorkerDeckLaunchPolicy.cs',
        'Terminal\TerminalDeckModule.cs'
    )
    $voiceCoreRels = @(
        'Voice\ModernVoiceModels.cs',
        'Voice\Win32WaveInAudioRecorder.cs',
        'Voice\DesktopVoiceInputProvider.cs',
        'Voice\ModernVoiceAdapters.cs',
        'Voice\VoiceOverlayStripControl.cs'
    )
    $plainRels = @(
        'State\ModernUiState.cs',
        'Data\PortfolioModels.cs',
        'Data\IPortfolioDataService.cs',
        'Surfaces\IRichSurfaceHost.cs',
        'Dialogs\NewSpecAndRegisterModel.cs',
        'Workbench\TicketWorkbenchDocument.cs',
        'Workbench\TicketAttachmentService.cs',
        'Workbench\TicketAttachmentIntakeService.cs',
        'Workbench\TicketActionStripController.cs'
    )

    $compilePaths = New-Object 'System.Collections.Generic.List[string]'
    foreach ($rel in $plainRels) {
        $src = Join-Path $modernRoot $rel
        $dst = Join-Path $compileDir ([IO.Path]::GetFileName($rel))
        [IO.File]::WriteAllText($dst, "#nullable enable`n" + [IO.File]::ReadAllText($src), $utf8)
        $compilePaths.Add($dst)
    }
    foreach ($rel in $terminalCoreRels) {
        $src = Join-Path $modernRoot $rel
        $dst = Join-Path $compileDir ([IO.Path]::GetFileName($rel))
        [IO.File]::WriteAllText($dst, "#define PQSHELL_TERMINAL_CORE_ONLY`n#nullable enable`n" + [IO.File]::ReadAllText($src), $utf8)
        $compilePaths.Add($dst)
    }
    foreach ($rel in $voiceCoreRels) {
        $src = Join-Path $modernRoot $rel
        $dst = Join-Path $compileDir ([IO.Path]::GetFileName($rel))
        [IO.File]::WriteAllText($dst, "#define PQSHELL_VOICE_CORE_ONLY`n#nullable enable`n" + [IO.File]::ReadAllText($src), $utf8)
        $compilePaths.Add($dst)
    }

    $helperPath = Join-Path $compileDir 'TestDoubles.cs'
    [IO.File]::WriteAllText($helperPath, @'
#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.Terminal;
using PQShell.Modern.Voice;
using PQShell.Modern.Workbench;

namespace PQShell.Modern.Voice.Tests
{
    public sealed class FakeConPtyHost : IConPtyHost
    {
        public readonly List<string> WrittenInputs = new List<string>();
        public int ProcessId => 4242;
        public bool IsRunning { get; private set; }
        public int? ExitCode { get; private set; }
        public int Columns { get; private set; } = 80;
        public int Rows { get; private set; } = 24;
        public event EventHandler<byte[]>? OutputReceived;
        public event EventHandler<int>? Exited;
        public void Start(ConPtyStartOptions options) { IsRunning = true; Columns = options.Columns; Rows = options.Rows; }
        public void WriteInput(byte[] data) { WrittenInputs.Add(Encoding.UTF8.GetString(data)); }
        public void WriteInput(string text) { WrittenInputs.Add(text); }
        public void Resize(int columns, int rows) { Columns = columns; Rows = rows; }
        public void SendCtrlC() { WrittenInputs.Add("\u0003"); }
        public Task<bool> WaitForExitAsync(TimeSpan timeout, CancellationToken cancellationToken = default) => Task.FromResult(!IsRunning);
        public Task<bool> StopGracefullyAsync(TimeSpan gracefulTimeout, bool forceOnTimeout = false, CancellationToken cancellationToken = default) { Terminate(0); return Task.FromResult(true); }
        public void Terminate(uint exitCode = 1) { if (!IsRunning) return; IsRunning = false; ExitCode = (int)exitCode; Exited?.Invoke(this, (int)exitCode); }
        public void EmitOutput(string text) { OutputReceived?.Invoke(this, Encoding.UTF8.GetBytes(text)); }
        public void Dispose() { IsRunning = false; }
    }

    public sealed class FakeAudioRecorder : IModernVoiceAudioRecorder
    {
        private ModernVoiceCaptureState _state = ModernVoiceCaptureState.Idle;
        public ModernVoiceMicDiagnostic Diagnostic { get; set; } = new ModernVoiceMicDiagnostic
        {
            Health = ModernVoiceMicHealth.Ready,
            GuidanceMessage = ModernVoiceMetadata.BuildMicGuidanceMessage(ModernVoiceMicHealth.Ready, "Fake Mic")
        };
        public bool WriteRealWav { get; set; } = true;
        public double Peak { get; set; } = 0.65;
        public TimeSpan RecordedDuration { get; set; } = TimeSpan.FromSeconds(3.2);
        public ModernVoiceCaptureState State => _state;
        public TimeSpan Elapsed => RecordedDuration;
        public string CurrentOutputPath { get; private set; } = string.Empty;
        public double CurrentLevel { get; private set; }
        public double PeakLevel => Peak;
        public bool CancelCalled { get; private set; }

        public event EventHandler<ModernVoiceAudioLevelEventArgs>? LevelChanged;
        public event EventHandler<ModernVoiceCaptureStateEventArgs>? StateChanged;

        public ModernVoiceMicDiagnostic ProbeMicrophoneHealth(string? preferredDeviceId = null) => Diagnostic.Clone();

        public void StartRecording(string? outputWavPath = null, string? preferredDeviceId = null)
        {
            if (!Diagnostic.IsReady)
            {
                _state = ModernVoiceCaptureState.Error;
                StateChanged?.Invoke(this, new ModernVoiceCaptureStateEventArgs(ModernVoiceCaptureState.Idle, _state, TimeSpan.Zero, Diagnostic.GuidanceMessage));
                throw new InvalidOperationException(Diagnostic.GuidanceMessage);
            }
            CurrentOutputPath = string.IsNullOrWhiteSpace(outputWavPath)
                ? ModernVoiceSettingsStore.CreateRecordingPath()
                : outputWavPath;
            string? dir = Path.GetDirectoryName(CurrentOutputPath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            if (WriteRealWav)
            {
                byte[] pcm = new byte[3200];
                byte[] hdr = ModernVoicePcmMath.BuildWavHeader(pcm.Length);
                using var fs = new FileStream(CurrentOutputPath, FileMode.Create, FileAccess.Write, FileShare.Read);
                fs.Write(hdr, 0, hdr.Length);
                fs.Write(pcm, 0, pcm.Length);
            }
            var prev = _state;
            _state = ModernVoiceCaptureState.Recording;
            CurrentLevel = 0.42;
            StateChanged?.Invoke(this, new ModernVoiceCaptureStateEventArgs(prev, _state, TimeSpan.Zero, "Recording started."));
            LevelChanged?.Invoke(this, new ModernVoiceAudioLevelEventArgs(0.42, Peak, TimeSpan.FromSeconds(1.0), _state));
        }

        public void Pause()
        {
            if (_state == ModernVoiceCaptureState.Recording)
            {
                _state = ModernVoiceCaptureState.Paused;
                CurrentLevel = 0.0;
                StateChanged?.Invoke(this, new ModernVoiceCaptureStateEventArgs(ModernVoiceCaptureState.Recording, _state, RecordedDuration, "Paused."));
            }
        }

        public void Resume()
        {
            if (_state == ModernVoiceCaptureState.Paused)
            {
                _state = ModernVoiceCaptureState.Recording;
                CurrentLevel = 0.35;
                StateChanged?.Invoke(this, new ModernVoiceCaptureStateEventArgs(ModernVoiceCaptureState.Paused, _state, RecordedDuration, "Resumed."));
            }
        }

        public ModernVoiceRecordingResult Finish()
        {
            var prev = _state;
            _state = ModernVoiceCaptureState.Completed;
            CurrentLevel = 0.0;
            long len = File.Exists(CurrentOutputPath) ? new FileInfo(CurrentOutputPath).Length : 0L;
            StateChanged?.Invoke(this, new ModernVoiceCaptureStateEventArgs(prev, _state, RecordedDuration, "Finished."));
            return new ModernVoiceRecordingResult
            {
                WavPath = CurrentOutputPath,
                DurationSeconds = RecordedDuration.TotalSeconds,
                ByteLength = len,
                PeakLevel = Peak,
                State = ModernVoiceCaptureState.Completed,
                Cancelled = false
            };
        }

        public void Cancel()
        {
            CancelCalled = true;
            var prev = _state;
            _state = ModernVoiceCaptureState.Cancelled;
            if (!string.IsNullOrWhiteSpace(CurrentOutputPath) && File.Exists(CurrentOutputPath))
            {
                if (!ModernVoiceSettingsStore.CleanupCancelledRecording(CurrentOutputPath))
                {
                    // Test override tempRoot is outside default Path.GetTempPath()\pq_voice.
                    try { File.Delete(CurrentOutputPath); } catch { }
                }
            }
            StateChanged?.Invoke(this, new ModernVoiceCaptureStateEventArgs(prev, _state, TimeSpan.Zero, "Cancelled."));
        }

        public void Dispose() { }
    }

    public sealed class FakeTranscriptionEngine : IModernVoiceTranscriptionEngine
    {
        public ModernVoiceTranscriptionResult NextResult { get; set; } = new ModernVoiceTranscriptionResult
        {
            Succeeded = true,
            VerbatimText = "Починить баг login form",
            DetectedLanguage = "ru",
            EngineKind = ModernVoiceEngineKind.LocalOffline,
            EngineDetail = "fake-whisper"
        };
        public ModernVoiceLanguageMode LastLanguage { get; private set; }
        public Task<ModernVoiceTranscriptionResult> TranscribeAsync(
            string wavPath,
            ModernVoiceLanguageMode languageMode,
            ModernVoiceSettingsData settings,
            CancellationToken cancellationToken = default)
        {
            LastLanguage = languageMode;
            ModernVoiceTranscriptionResult copy = NextResult.Clone();
            if (string.IsNullOrWhiteSpace(copy.PreservedAudioPath))
            {
                copy.PreservedAudioPath = wavPath;
            }
            return Task.FromResult(copy);
        }
    }

    public sealed class FakeVoiceProvider : IVoiceInputProvider
    {
        public string ProviderId => "fake.voice";
        public string DisplayName => "Fake Voice";
        public bool IsAvailable { get; set; } = true;
        public VoiceDictationResult NextResult { get; set; } = VoiceDictationResult.FromText("dictated text");
        public event EventHandler<bool>? AvailabilityChanged;
        public event EventHandler<VoiceDictationStatusEventArgs>? StatusChanged;
        public Task<VoiceDictationResult> CaptureOnceAsync(VoiceDictationRequest request, CancellationToken cancellationToken = default)
        {
            StatusChanged?.Invoke(this, new VoiceDictationStatusEventArgs(VoiceInputState.Listening));
            StatusChanged?.Invoke(this, new VoiceDictationStatusEventArgs(VoiceInputState.Idle));
            return Task.FromResult(NextResult);
        }
        public void CancelActiveCapture() { }
        public void SetAvail(bool v) { IsAvailable = v; AvailabilityChanged?.Invoke(this, v); }
    }

    public sealed class StubQueueActions : ITicketQueueActions
    {
        public Task<PortfolioCliResult> PinAsync(string repoKey, string ticketId, bool pin, CancellationToken ct) => Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "pinned" });
        public Task<PortfolioCliResult> HoldAsync(string target, bool hold, CancellationToken ct) => Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "held" });
        public Task<PortfolioCliResult> RunNowAsync(string target, CancellationToken ct) => Task.FromResult(new PortfolioCliResult { ExitCode = 0, Output = "ran" });
    }

    public sealed class StubShellServices : ITicketShellServices
    {
        public bool OpenFolder(string path) => true;
        public bool CopyText(string text) => true;
    }
}
'@, $utf8)
    $compilePaths.Add($helperPath)

    $savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
    $env:PQSHELL_FILEDO_DISABLE = '1'
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $repoRoot -ScratchDir $scratch
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $repoRoot
    $compilePaths.Add($feSupport.BridgeSourcePath)

    $refDlls = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')) + @($feSupport.AssemblyPath, $atomicSupport.AssemblyPath)
    $dllOut = Join-Path $compileDir ('pqmodern-voice-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.dll')
    Add-Type -Path $compilePaths.ToArray() -ReferencedAssemblies $refDlls -IgnoreWarnings -OutputAssembly $dllOut -ErrorAction Stop
    $null = [System.Reflection.Assembly]::LoadFrom($dllOut)

    Run-Case '2. Shared voice-settings.json parity with V1, corrupt fallback, cloud gate, and pq_voice lifecycle' {
        $pRoot = Join-Path $scratch 'portfolio'
        $tRoot = Join-Path $scratch 'temp-rec'
        $null = [IO.Directory]::CreateDirectory($pRoot)
        $null = [IO.Directory]::CreateDirectory($tRoot)

        $def = [PQShell.Modern.Voice.ModernVoiceSettingsStore]::Load($pRoot)
        Assert-That ($def.SchemaVersion -eq 1) 'SchemaVersion must be 1'
        Assert-That ($def.DefaultLanguage -eq [PQShell.Modern.Voice.ModernVoiceLanguageMode]::Auto) 'DefaultLanguage must be Auto'
        Assert-That ($def.EngineKind -eq [PQShell.Modern.Voice.ModernVoiceEngineKind]::LocalOffline) 'EngineKind must be LocalOffline'
        Assert-That (-not $def.CloudFallbackEnabled) 'CloudFallbackEnabled must default false'
        Assert-That ($def.AlwaysAttachAudio) 'AlwaysAttachAudio must default true'
        Assert-That (-not $def.HotkeyEnabled) 'HotkeyEnabled must default false'
        Assert-That ($def.HotkeySpec -eq 'Ctrl+Shift+V') 'HotkeySpec must default Ctrl+Shift+V'

        # V1 JSON compatibility (including CloudFallback rejected while CloudFallbackEnabled=false)
        $storePath = [PQShell.Modern.Voice.ModernVoiceSettingsStore]::GetStorePath($pRoot)
        $v1Json = '{"SchemaVersion":1,"DefaultLanguage":"Ukrainian","EngineKind":"CloudFallback","CloudFallbackEnabled":false,"AlwaysAttachAudio":true,"SelectedDeviceId":"winmm:0","HotkeyEnabled":true,"HotkeySpec":"Ctrl+Alt+V","LocalCliPath":"C:\\tools\\whisper-cli.exe","LocalModelPath":"C:\\models\\ggml.bin","UpdatedAtUtc":"2026-12-25T10:00:00Z"}'
        [IO.File]::WriteAllText($storePath, $v1Json, $utf8)
        $loaded = [PQShell.Modern.Voice.ModernVoiceSettingsStore]::Load($pRoot)
        Assert-That ($loaded.DefaultLanguage -eq [PQShell.Modern.Voice.ModernVoiceLanguageMode]::Ukrainian) 'V1 Ukrainian enum must deserialize'
        Assert-That ($loaded.EngineKind -eq [PQShell.Modern.Voice.ModernVoiceEngineKind]::LocalOffline) 'CloudFallback must be forced to LocalOffline when CloudFallbackEnabled=false'
        Assert-That ($loaded.HotkeyEnabled -and $loaded.HotkeySpec -eq 'Ctrl+Alt+V') 'V1 hotkey fields must round-trip'

        # SZA_PORTFOLIO_ROOT respected
        $env:SZA_PORTFOLIO_ROOT = $pRoot
        Assert-That ([PQShell.Modern.Voice.ModernVoiceSettingsStore]::GetStorePath() -eq $storePath) 'GetStorePath must honour SZA_PORTFOLIO_ROOT'

        # Corrupt JSON fallback
        [IO.File]::WriteAllText($storePath, '{not json', $utf8)
        $corruptFallback = [PQShell.Modern.Voice.ModernVoiceSettingsStore]::Load($pRoot)
        Assert-That ($corruptFallback.EngineKind -eq [PQShell.Modern.Voice.ModernVoiceEngineKind]::LocalOffline) 'Corrupt JSON must fall back to LocalOffline'

        # Credential rejection
        $bad = [PQShell.Modern.Voice.ModernVoiceSettingsData]::CreateDefault()
        $bad.LocalCliPath = 'sk-abcdefghijkl123456'
        $threw = $false
        try { [PQShell.Modern.Voice.ModernVoiceSettingsStore]::Save($bad, $pRoot) } catch [ArgumentException] { $threw = $true }
        Assert-That $threw 'Credential token in voice settings must throw ArgumentException'

        # pq_voice path containment and cancelled-only cleanup
        $recPath = [PQShell.Modern.Voice.ModernVoiceSettingsStore]::CreateRecordingPath($tRoot)
        Assert-That ([PQShell.Modern.Voice.ModernVoiceSettingsStore]::IsManagedRecordingPath($recPath, $tRoot)) 'Recording path must be inside pq_voice'
        [IO.File]::WriteAllText($recPath, 'wav', $utf8)
        Assert-That ([PQShell.Modern.Voice.ModernVoiceSettingsStore]::CleanupCancelledRecording($recPath, $tRoot)) 'Cancelled managed WAV must be deleted'
        Assert-That (-not [IO.File]::Exists($recPath)) 'Deleted cancelled WAV must not exist'

        $outside = Join-Path $scratch 'outside.wav'
        [IO.File]::WriteAllText($outside, 'keep', $utf8)
        Assert-That (-not [PQShell.Modern.Voice.ModernVoiceSettingsStore]::CleanupCancelledRecording($outside, $tRoot)) 'Outside WAV must never be deleted'
        Assert-That ([IO.File]::Exists($outside)) 'Outside WAV must remain intact'
    }

    Run-Case '3. PCM WAV 44-byte header, RMS/peak math, pause-excluded duration, and mic diagnostics copy' {
        $hdr = [PQShell.Modern.Voice.ModernVoicePcmMath]::BuildWavHeader(32000L)
        Assert-That ($hdr.Length -eq 44) 'WAV header must be 44 bytes'
        Assert-That ([Text.Encoding]::ASCII.GetString($hdr, 0, 4) -eq 'RIFF') 'Missing RIFF signature'
        Assert-That ([Text.Encoding]::ASCII.GetString($hdr, 8, 4) -eq 'WAVE') 'Missing WAVE signature'
        Assert-That ([BitConverter]::ToUInt32($hdr, 24) -eq 16000) 'Sample rate must be 16000 Hz'
        Assert-That ([BitConverter]::ToUInt16($hdr, 22) -eq 1) 'Channels must be 1 (mono)'
        Assert-That ([BitConverter]::ToUInt16($hdr, 34) -eq 16) 'Bits per sample must be 16'
        Assert-That ([BitConverter]::ToUInt32($hdr, 40) -eq 32000) 'Data size mismatch'

        $samples = [byte[]]::new(4)
        [BitConverter]::GetBytes([int16]16384).CopyTo($samples, 0)
        [BitConverter]::GetBytes([int16]-16384).CopyTo($samples, 2)
        $rms = [PQShell.Modern.Voice.ModernVoicePcmMath]::ComputeRmsLevel($samples, 4)
        $peak = [PQShell.Modern.Voice.ModernVoicePcmMath]::ComputePeakLevel($samples, 4)
        Assert-That ([Math]::Abs($rms - 0.5) -lt 0.001) "Expected RMS ~0.5, got $rms"
        Assert-That ([Math]::Abs($peak - 0.5) -lt 0.001) "Expected peak ~0.5, got $peak"

        $dur = [PQShell.Modern.Voice.ModernVoicePcmMath]::ComputeDurationSeconds(32000L)
        Assert-That ([Math]::Abs($dur - 1.0) -lt 0.001) "Expected 1.0 s, got $dur"

        $segs = [Collections.Generic.List[Collections.Generic.KeyValuePair[TimeSpan, TimeSpan]]]::new()
        $segs.Add([Collections.Generic.KeyValuePair[TimeSpan, TimeSpan]]::new([TimeSpan]::FromSeconds(0), [TimeSpan]::FromSeconds(2)))
        $segs.Add([Collections.Generic.KeyValuePair[TimeSpan, TimeSpan]]::new([TimeSpan]::FromSeconds(10), [TimeSpan]::FromSeconds(13)))
        $active = [PQShell.Modern.Voice.ModernVoicePcmMath]::ComputePauseExcludedDuration($segs)
        Assert-That ([Math]::Abs($active.TotalSeconds - 5.0) -lt 0.001) "Expected 5.0 s pause-excluded, got $($active.TotalSeconds)"

        $permMsg = [PQShell.Modern.Voice.ModernVoiceMetadata]::BuildMicGuidanceMessage([PQShell.Modern.Voice.ModernVoiceMicHealth]::PermissionDenied, 'Mic')
        $noMicMsg = [PQShell.Modern.Voice.ModernVoiceMetadata]::BuildMicGuidanceMessage([PQShell.Modern.Voice.ModernVoiceMicHealth]::NoMicrophone)
        Assert-That ($permMsg.Contains('ms-settings:privacy-microphone') -and $permMsg.Contains('without blocking')) 'PermissionDenied message must cite privacy URI and non-blocking note'
        Assert-That ($noMicMsg.Contains('without blocking')) 'NoMicrophone message must note typing keeps working'
        Assert-That (-not [PQShell.Modern.Voice.LocalOfflineTranscriptionService]::ShouldInvokeCloudFallback([PQShell.Modern.Voice.ModernVoiceSettingsData]::CreateDefault(), $true, $false)) 'Cloud fallback must stay off by default'
        $tsCleaned = [PQShell.Modern.Voice.LocalOfflineTranscriptionService]::NormalizeVerbatimTranscript('[00:00:01.000 --> 00:00:03.500]  Fix login  bug  ')
        Assert-That ($tsCleaned -eq 'Fix login  bug') "Verbatim normalizer must only strip timestamps, got '$tsCleaned'"
    }

    Run-Case '4. DesktopVoiceInputProvider state transitions, cancel cleanup, verbatim WAV preservation, and mic error' {
        $pRoot = Join-Path $scratch 'prov-p'
        $tRoot = Join-Path $scratch 'prov-t'
        $null = [IO.Directory]::CreateDirectory($pRoot)
        $null = [IO.Directory]::CreateDirectory($tRoot)

        $rec = [PQShell.Modern.Voice.Tests.FakeAudioRecorder]::new()
        $stt = [PQShell.Modern.Voice.Tests.FakeTranscriptionEngine]::new()
        $prov = [PQShell.Modern.Voice.DesktopVoiceInputProvider]::new($rec, $stt, $pRoot, $tRoot)
        $states = [Collections.Generic.List[PQShell.Modern.Voice.ModernVoiceCaptureState]]::new()
        # Capture state transitions directly on the test thread (avoid PS scriptblock delegates fired from ConfigureAwait(false) threads).
        $onStateChanged = $null

        Assert-That ($prov.IsAvailable) 'Provider should start available'
        $req = [PQShell.Modern.Terminal.VoiceDictationRequest]::new()
        $req.LanguageHint = 'ru'
        $task = $prov.CaptureOnceAsync($req)
        $states.Add($prov.CurrentCaptureState)
        Assert-That ($prov.CurrentCaptureState -eq [PQShell.Modern.Voice.ModernVoiceCaptureState]::Recording) 'Must enter Recording'
        $prov.PauseCapture()
        $states.Add($prov.CurrentCaptureState)
        Assert-That ($prov.CurrentCaptureState -eq [PQShell.Modern.Voice.ModernVoiceCaptureState]::Paused) 'Must enter Paused'
        $prov.ResumeCapture()
        $states.Add($prov.CurrentCaptureState)
        Assert-That ($prov.CurrentCaptureState -eq [PQShell.Modern.Voice.ModernVoiceCaptureState]::Recording) 'Must return to Recording'
        $null = $prov.FinishActiveCaptureAsync()
        $res = $task.GetAwaiter().GetResult()
        $states.Add($prov.CurrentCaptureState)
        Assert-That ($states.Count -eq 4 -and $states[3] -eq [PQShell.Modern.Voice.ModernVoiceCaptureState]::Completed) "Expected Completed after Recording->Paused->Recording, got: $($states -join ',')"
        Assert-That ($res.Succeeded -and $res.Text -eq 'Починить баг login form') 'Verbatim Russian/English text mismatch'
        Assert-That ($res.DetectedLanguage -eq 'ru' -and $stt.LastLanguage -eq [PQShell.Modern.Voice.ModernVoiceLanguageMode]::Russian) 'Language hint must propagate'
        Assert-That (-not [string]::IsNullOrWhiteSpace($res.AudioAttachmentPath) -and [IO.File]::Exists($res.AudioAttachmentPath)) 'Preserved WAV must exist after completion'

        # STT failure still preserves WAV
        $stt.NextResult = [PQShell.Modern.Voice.ModernVoiceTranscriptionResult]::new()
        $stt.NextResult.Succeeded = $false
        $stt.NextResult.ErrorMessage = 'No local model'
        $taskFail = $prov.CaptureOnceAsync([PQShell.Modern.Terminal.VoiceDictationRequest]::new())
        $null = $prov.FinishActiveCaptureAsync()
        $resFail = $taskFail.GetAwaiter().GetResult()
        Assert-That (-not $resFail.Succeeded) 'STT failure must return Succeeded=false'
        Assert-That ($prov.LastTranscriptionResult -ne $null -and [IO.File]::Exists($prov.LastTranscriptionResult.PreservedAudioPath)) 'WAV must remain preserved on STT failure'

        # Cancel deletes managed temp WAV
        $taskCancel = $prov.CaptureOnceAsync([PQShell.Modern.Terminal.VoiceDictationRequest]::new())
        $cancelWav = $rec.CurrentOutputPath
        $prov.CancelActiveCapture()
        $resCancel = $taskCancel.GetAwaiter().GetResult()
        Assert-That ($resCancel.Cancelled -and $rec.CancelCalled -and -not [IO.File]::Exists($cancelWav)) 'Cancel must delete cancelled capture WAV'

        # Mic permission denied path
        $rec.Diagnostic = [PQShell.Modern.Voice.ModernVoiceMicDiagnostic]::new()
        $rec.Diagnostic.Health = [PQShell.Modern.Voice.ModernVoiceMicHealth]::PermissionDenied
        $rec.Diagnostic.GuidanceMessage = [PQShell.Modern.Voice.ModernVoiceMetadata]::BuildMicGuidanceMessage([PQShell.Modern.Voice.ModernVoiceMicHealth]::PermissionDenied)
        $resDenied = $prov.CaptureOnceAsync([PQShell.Modern.Terminal.VoiceDictationRequest]::new()).GetAwaiter().GetResult()
        Assert-That (-not $resDenied.Succeeded -and $resDenied.ErrorMessage.Contains('ms-settings:privacy-microphone')) 'Denied mic must report privacy URI guidance'
        $prov.Dispose()
    }

    Run-Case '5. VoiceOverlayStripController + static VoiceOverlayStripControl Sza.UiKit checks' {
        $pRoot = Join-Path $scratch 'ov-p'
        $tRoot = Join-Path $scratch 'ov-t'
        $null = [IO.Directory]::CreateDirectory($pRoot)
        $null = [IO.Directory]::CreateDirectory($tRoot)
        $rec = [PQShell.Modern.Voice.Tests.FakeAudioRecorder]::new()
        $stt = [PQShell.Modern.Voice.Tests.FakeTranscriptionEngine]::new()
        $prov = [PQShell.Modern.Voice.DesktopVoiceInputProvider]::new($rec, $stt, $pRoot, $tRoot)
        $launched = [Collections.Generic.List[string]]::new()
        $ctrl = [PQShell.Modern.Voice.VoiceOverlayStripController]::new($prov, { param($u) $launched.Add($u) })

        Assert-That ($ctrl.CycleLanguage() -eq [PQShell.Modern.Voice.ModernVoiceLanguageMode]::Russian) 'Cycle 1 -> Russian'
        Assert-That ($ctrl.CycleLanguage() -eq [PQShell.Modern.Voice.ModernVoiceLanguageMode]::Ukrainian) 'Cycle 2 -> Ukrainian'
        Assert-That ($ctrl.CycleLanguage() -eq [PQShell.Modern.Voice.ModernVoiceLanguageMode]::English) 'Cycle 3 -> English'
        Assert-That ($ctrl.CycleLanguage() -eq [PQShell.Modern.Voice.ModernVoiceLanguageMode]::Auto) 'Cycle 4 -> Auto'

        Assert-That ($ctrl.StartCapture()) 'StartCapture must succeed'
        Assert-That ($ctrl.StateCueText -eq 'REC' -and $ctrl.CanPauseOrResume -and $ctrl.CanCancel -and $ctrl.CanFinish) 'Active strip cues mismatch'
        $ctrl.TogglePauseResume()
        Assert-That ($ctrl.StateCueText -eq 'PAUSED') 'Paused cue mismatch'
        $ctrl.TogglePauseResume()
        $done = $ctrl.FinishAsync().GetAwaiter().GetResult()
        Assert-That ($done.Succeeded -and $ctrl.State -eq [PQShell.Modern.Voice.ModernVoiceCaptureState]::Completed) 'FinishAsync must complete'

        $diag = [PQShell.Modern.Voice.ModernVoiceMicDiagnostic]::new()
        $diag.Health = [PQShell.Modern.Voice.ModernVoiceMicHealth]::PermissionDenied
        $diag.GuidanceMessage = 'Blocked'
        $ctrl.ApplyMicDiagnostic($diag)
        Assert-That ($ctrl.ShowMicFallback) 'ShowMicFallback must be true when mic blocked'
        $ctrl.OpenMicPrivacySettings()
        Assert-That ($launched.Count -eq 1 -and $launched[0] -eq 'ms-settings:privacy-microphone') 'Mic settings fallback must launch privacy URI'

        $ctrl.Dispose()
        $prov.Dispose()

        $overlayText = [IO.File]::ReadAllText($overlayPath)
        foreach ($tok in @('KitCommandBar', 'voice.strip.language', 'voice.strip.pause-resume', 'voice.strip.cancel', 'voice.strip.finish', 'voice.strip.mic-settings', 'AutomationProperties.SetName', 'RichSurfacePaletteResolver')) {
            Assert-That ($overlayText.Contains($tok)) "VoiceOverlayStripControl.cs missing '$tok'"
        }
    }

    Run-Case '6. TerminalDeckRuntime + TerminalVoiceReplyController zero auto-submit wiring' {
        $hosts = [Collections.Generic.List[PQShell.Modern.Voice.Tests.FakeConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Voice.Tests.FakeConPtyHost]::new()
            $hosts.Add($h)
            return $h
        }
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $fakeVoice = [PQShell.Modern.Voice.Tests.FakeVoiceProvider]::new()
        $fakeVoice.NextResult = [PQShell.Modern.Terminal.VoiceDictationResult]::FromText("Привет`nworld")

        $rt = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr, $null, $null, $null, $null, $null, $null, $null, $null, $fakeVoice)
        $session = $mgr.CreateAndStartSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
            SessionId  = 'deck-voice-1'
            ProjectKey = 'demo'
            Title      = 'Deck Test'
            Command    = 'pwsh.exe'
        })
        $rt.DeckController.ActivateTab($session.SessionId) | Out-Null
        Assert-That ($rt.VoiceReplyController.IsVoiceButtonVisible) 'Deck voice button must be visible with provider registered'

        $inserted = $null
        $rt.VoiceReplyController.add_DictatedTextInserted({ param($s, $e) $script:inserted = $e })
        $res = $rt.VoiceReplyController.StartOrStopDictationAsync().GetAwaiter().GetResult()
        Assert-That ($res.Succeeded -and $rt.VoiceReplyController.PromptText -eq 'Привет world') "Sanitized prompt text mismatch: '$($rt.VoiceReplyController.PromptText)'"
        Assert-That ($script:inserted -ne $null -and -not $script:inserted.AutoSubmitted) 'AutoSubmitted must be false'
        Assert-That ($hosts[0].WrittenInputs.Count -eq 0) 'Dictation must NOT write to PTY before explicit SubmitPrompt()'

        Assert-That ($rt.VoiceReplyController.SubmitPrompt()) 'Explicit SubmitPrompt must succeed'
        Assert-That ($hosts[0].WrittenInputs.Count -eq 1 -and $hosts[0].WrittenInputs[0] -eq "Привет world`r") 'Explicit submit must write text + CR'
        $rt.Dispose()
    }

    Run-Case '7. NewSpecController & NewSpecDialog verbatim transcript + preserved WAV attachment' {
        $wavFile = Join-Path $scratch 'newspec-voice.wav'
        [IO.File]::WriteAllBytes($wavFile, [PQShell.Modern.Voice.ModernVoicePcmMath]::BuildWavHeader(0L))
        $pasteDir = Join-Path $scratch 'paste-dir'
        $ctrl = [PQShell.Modern.Dialogs.NewSpecController]::new($pasteDir)
        $null = $ctrl.SavePastedPngBytes([byte[]]@(0x89, 0x50, 0x4E, 0x47))

        $outcome = $ctrl.ApplyDictatedTranscript('Initial line', 'додати тест', $wavFile)
        Assert-That ($outcome.DescriptionUpdated -and $outcome.DescriptionText -eq 'Initial line додати тест') 'Transcript merge mismatch'
        Assert-That ($outcome.AudioAttached -and $ctrl.Attachments.Count -eq 2) 'WAV must auto-attach alongside pasted image'
        $audioAtt = $ctrl.Attachments | Where-Object { $_.IsVoiceAudio } | Select-Object -First 1
        Assert-That ($audioAtt -ne $null -and $audioAtt.DisplayName.Contains('(voice audio)')) 'Audio attachment label must show (voice audio)'

        $ctrl.CleanupPasteDir()
        Assert-That ([IO.File]::Exists($wavFile)) 'CleanupPasteDir must never delete preserved voice WAV'

        $req = $null; $err = $null
        $ok = $ctrl.TryBuildDraftRequest('demo', 'voice-test', $outcome.DescriptionText, 'auto', 50, $false, $false, [ref]$req, [ref]$err)
        Assert-That ($ok -and $req -ne $null -and $req.Attachments -contains $wavFile) 'DraftSpecRequest must include preserved WAV path'

        $dlgText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\NewSpecAndRegisterDialogs.cs'))
        foreach ($tok in @('newspec.dictate', 'EditorCommand("newspec.dictate"', 'KitCommand("newspec.dictate"', 'action.mic', 'ApplyDictatedTranscript', 'session.Values.SetValue("newspec.description"')) {
            Assert-That ($dlgText.Contains($tok)) "NewSpecAndRegisterDialogs.cs missing '$tok'"
        }
    }

    Run-Case '8. ModernTicketVoiceNoteProvider & ModernRemarksVoiceService adapters' {
        $repoDir = Join-Path $scratch 'wb-repo'
        $planDir = Join-Path $repoDir 'PLAN'
        $doneDir = Join-Path $planDir 'DONE'
        $null = [IO.Directory]::CreateDirectory($doneDir)
        $openSpec = Join-Path $planDir 'DEMO-0001_open-task.md'
        $archSpec = Join-Path $doneDir 'DEMO-0002_closed-task.md'
        [IO.File]::WriteAllText($openSpec, "# DEMO-0001`n`n**Status:** Draft`n**Created:** 2026-12-25`n", $utf8)
        [IO.File]::WriteAllText($archSpec, "# DEMO-0002`n`n**Status:** Archived`n**Created:** 2026-12-25`n", $utf8)

        $wavFile = Join-Path $scratch 'ticket-note.wav'
        [IO.File]::WriteAllBytes($wavFile, [PQShell.Modern.Voice.ModernVoicePcmMath]::BuildWavHeader(0L))
        $fakeVoice = [PQShell.Modern.Voice.Tests.FakeVoiceProvider]::new()
        $fakeVoice.NextResult = [PQShell.Modern.Terminal.VoiceDictationResult]::FromText('Check edge case', $wavFile, 'en')

        $noteProv = [PQShell.Modern.Voice.ModernTicketVoiceNoteProvider]::new($fakeVoice)
        $strip = [PQShell.Modern.Workbench.TicketActionStripController]::new(
            [PQShell.Modern.Voice.Tests.StubQueueActions]::new(),
            [PQShell.Modern.Voice.Tests.StubShellServices]::new(),
            $null,
            $noteProv)

        $openDoc = [PQShell.Modern.Workbench.TicketWorkbenchDocumentReader]::Load($openSpec, 'demo', $repoDir, 'DEMO-0001')
        $strip.SetTicket($openDoc)
        $voiceItem = $strip.Find([PQShell.Modern.Workbench.TicketActionKind]::DictateVoiceNote)
        Assert-That ($voiceItem -ne $null -and $voiceItem.Enabled) 'Open ticket strip must enable DictateVoiceNote'
        $execRes = $strip.ExecuteAsync([PQShell.Modern.Workbench.TicketActionKind]::DictateVoiceNote).GetAwaiter().GetResult()
        Assert-That ($execRes.Success -and $execRes.Message.Contains('Attached voice note')) "Expected attached voice note, got: $($execRes.Message)"
        $attFolder = [PQShell.Modern.Workbench.TicketAttachmentService]::GetAttachmentsFolder($openSpec)
        Assert-That (@(Get-ChildItem -LiteralPath $attFolder -Filter '*ticket-note.wav' -File).Count -eq 1) 'WAV must be copied into ticket attachments/'

        $archReq = [PQShell.Modern.Workbench.TicketVoiceNoteRequest]::new()
        $archReq.RepoKey = 'demo'; $archReq.TicketId = 'DEMO-0002'; $archReq.SpecPath = $archSpec
        $archRes = $noteProv.RecordAsync($archReq, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        Assert-That (-not $archRes.Saved -and $archRes.Message.Contains('Archived')) 'Archived ticket must refuse voice note import'

        $remarks = [PQShell.Modern.Voice.ModernRemarksVoiceService]::new($fakeVoice)
        $remReq = [PQShell.Modern.Voice.ModernRemarksVoiceRequest]::new()
        $remReq.SurfaceId = 'quiz'; $remReq.TargetId = 'CANONR-0937'; $remReq.ExistingText = 'Owner note:'
        $remRes = $remarks.DictateRemarksAsync($remReq).GetAwaiter().GetResult()
        Assert-That ($remRes.Succeeded -and $remRes.MergedText -eq 'Owner note: Check edge case' -and -not $remRes.CreatedSeparateTicket) 'Remarks service must merge verbatim without creating ticket'
        $remarks.Dispose()
    }

    Run-Case '9. Configurable in-app dictation hotkey wiring across state, host, shell, registry, and glyphs' {
        $pRoot = Join-Path $scratch 'hk-root'
        $null = [IO.Directory]::CreateDirectory($pRoot)
        $st = [PQShell.Modern.State.ModernUiStateStore]::Load($pRoot)
        Assert-That (-not $st.VoiceHotkeyEnabled -and $st.VoiceHotkeySpec -eq 'Ctrl+Shift+V') 'Default hotkey state mismatch'
        $st.VoiceHotkeyEnabled = $true
        $st.VoiceHotkeySpec = 'ctrl+alt+d'
        [PQShell.Modern.State.ModernUiStateStore]::Save($st, $pRoot)
        $reloaded = [PQShell.Modern.State.ModernUiStateStore]::Load($pRoot)
        Assert-That ($reloaded.VoiceHotkeyEnabled -and $reloaded.VoiceHotkeySpec -eq 'Ctrl+Alt+D') 'Hotkey state must normalize and round-trip'

        Assert-That ([PQShell.Modern.Voice.ModernVoiceHotkeyParser]::Matches('Ctrl+Alt+D', $true, $true, $false, 'D')) 'Hotkey match failed'
        Assert-That (-not [PQShell.Modern.Voice.ModernVoiceHotkeyParser]::Matches('Ctrl+Alt+D', $true, $false, $false, 'D')) 'Hotkey false positive'
        Assert-That ([PQShell.Modern.State.ModernUiStateStore]::NormalizeVoiceHotkeySpec('not-a-hotkey') -eq 'Ctrl+Shift+V') 'Invalid hotkey must fall back to default'

        $glyphText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Host\PqKitGlyphs.cs'))
        Assert-That ($glyphText.Contains('["action.mic"]')) 'PqKitGlyphs missing action.mic'
        $hostText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Host\PqKitHost.cs'))
        Assert-That ($hostText.Contains('SetVoiceHotkeyEnabled') -and $hostText.Contains('SetVoiceHotkeySpec') -and $hostText.Contains('VoiceSettingsChanged')) 'PqKitHost missing voice hotkey members'
        $bootText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\BootstrapShellSpec.cs'))
        Assert-That ($bootText.Contains('voice.hotkey-enabled') -and $bootText.Contains('voice.hotkey-spec')) 'BootstrapShellSpec missing voice settings group'
        $shellText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\ModernShellWindow.cs'))
        Assert-That ($shellText.Contains('shell.voice.dictate') -and $shellText.Contains('TriggerDictationHotkeyAsync') -and $shellText.Contains('ModernVoiceHotkeyParser.Matches')) 'ModernShellWindow missing hotkey/menu wiring'
        $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        Assert-That ($regText.Contains('TicketVoiceNoteProvider') -and $regText.Contains('RemarksVoiceService') -and $regText.Contains('new DesktopVoiceInputProvider()')) 'PqModuleRegistry missing voice provider wiring'
    }

    Run-Case '10. assert-portable.ps1 clean on modern/Voice/ and negative guard self-checks' {
        $portOut = @(& $assertPortable -Root $voiceRoot *>&1 | ForEach-Object { "$_" })
        $portCode = $LASTEXITCODE
        Assert-That ($portCode -eq 0) "assert-portable.ps1 failed on modern/Voice/ (exit $portCode): $($portOut -join ' | ')"

        # Provable-failable negative self-checks
        Assert-That ($rxW2Control.IsMatch('var x = new ComboBox();')) 'Negative check failed: W2-control'
        Assert-That ($rxW3Colour.IsMatch('var c = Colors.Red;')) 'Negative check failed: W3-colour'
        Assert-That ($rxW3Colour.IsMatch('var h = "#112233";')) 'Negative check failed: W3-hex'
        Assert-That ($rxW8WinForms.IsMatch('MessageBox.Show("x");')) 'Negative check failed: W8-winforms'
        Assert-That ($rxNetwork.IsMatch('var c = new HttpClient();')) 'Negative check failed: Invariant 11 network'
        Assert-That ($rxProductLiteral.IsMatch('var p = "FastMediaSorter";')) 'Negative check failed: product literal'
        Assert-That ($rxEllipsis.IsMatch('string s = "Loading...";')) 'Negative check failed: house style ellipsis'
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $oldPortfolioRoot
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$clock.Stop()
Write-Host ("pqshell-modern-voice: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0) { exit 1 }
exit 0
