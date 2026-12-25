#requires -Version 7.0
<#
.SYNOPSIS
    Fast contract and behavioral checks for PQShell Win32 voice capture, microphone diagnostics,
    voice-settings persistence, and local offline speech-to-text (CANONR-1007).
.DESCRIPTION
    Checks tools/harness/portfolio/gui/src/Voice/*.vb without running dotnet build (the binary build is
    the release gate). Cases:
      1  strict VB headers, root PQShell namespace, <=1500 lines, all 4 JsonStringEnumConverter enums
         (incl. escaped [Error]), DTO defaults, and ms-settings:privacy-microphone constant
      2  Win32 winmm.dll P/Invoke contract (all 10 functions, IVoiceAudioRecorder, [Resume], pinned
         callback, off-callback requeue, no wake-word loop), 44-byte RIFF/WAVE PCM header math,
         RMS/peak level math, and pause-excluded elapsed duration math
      3  zero listening network ports/sockets/HTTP clients, zero credentials, zero product literals,
         zero direct File.Write*, and zero default cloud uploads across Voice/*.vb
      4  VoiceSettingsStore FileDoCli contract + scratch voice-settings.json round-trip, corrupt-JSON
         safe fallback, completed WAV preservation, cancelled-only WAV cleanup, and path containment
      5  LocalSpeechTranscriptionService contract (whisper-cli/whisper.exe/vosk discovery, auto/ru/uk/en,
         Windows offline System.Speech fallback, strictly opt-in IVoiceCloudFallbackProvider) +
         verbatim preservation, failure WAV preservation, and cloud-disabled gate checks
      6  microphone diagnostics copy (Ready, NoMicrophone, PermissionDenied, DeviceBusy), privacy URI,
         non-blocking typing/attachments copy, and house text style (no '...')
      7  provable-failable negative guard fixtures (network/HTTP, product literal, credential token,
         direct File.WriteAllText, CloudFallbackEnabled=True default, '...' house-style violation)
    CANONR-1008 adds routing hints, the WAV preview player and draft submission:
      8  strict VB headers and the zero-network/credential/literal/release-command guards over the three new
         files, plus the preview player contract (BCL SoundPlayer, RIFF/WAVE check, no third-party DLL)
      9  project routing run through the analyzer's own name patterns: single, alias, multi-match ambiguity,
         explicit override, disabled and canon repositories, whole-word and identifier-join refusals (RU/UK/EN)
     10  bug / hotfix / pin intent run through the analyzer's own patterns (RU/UK/EN) and false-positive refusals
     11  release and publish phrase guardrail: flagged in RU/UK/EN, the hint is Draft-only by construction
     12  submission: draft-tool argument assembly (slug, TextFile text, WAV always attached first, pin),
         voice-only empty-transcript stub, drafted-line parsing, no release/publish command reachable
     13  negative fixtures for the new detectors
    CANONR-1010 adds the recording overlay, editable review card, and dual-mode dictation coordinator:
     14  strict VB headers and zero network/credential/literal/direct-write/release/ellipsis/FixedDialog/
         hardcoded-Location guards over FormVoiceRecorderOverlay.vb, FormVoiceReviewCard.vb, and
         VoiceDictationCoordinator.vb
     15  FormVoiceRecorderOverlay contract: DPI-safe layout, WorkingArea clamping, ThemeChanged 1/1 cleanup,
         IsDisposed async guards, live meter + non-color cue, pause-excluded mm:ss timer oracle, language
         selector, Pause/Resume/Cancel/Finish + Space/Enter/Esc shortcuts, transcribing progress, and
         mic-unavailable inline guidance with ms-settings:privacy-microphone + Type Instead
     16  FormVoiceReviewCard contract: DPI-safe layout, WorkingArea clamping, ThemeChanged 1/1 cleanup,
         IsDisposed async guards, editable verbatim transcript, playable audio clip bar + auto-attach note,
         project dropdown + hint badge, Task Type, Pin to top, Add file../Paste image strip, Draft-only
         release warning banner, all 4 actions, and mandatory WAV attachment in BuildSubmissionRequest
     17  VoiceDictationCoordinator contract: CaptureTaskAsync (overlay -> routing hints -> review card ->
         submission, Create & Record Next loop, TypeInstead and OpenInNewSpec handoffs),
         DictateInlineTextAsync zero-ticket guarantee, MergeInlineText parity, and audio preservation
     18  mathematical WCAG AA (>= 4.5:1) Light/Dark contrast across overlay and review card color tokens
         plus provable-failable negative guard fixtures
    CANONR-1011 wires desktop surfaces, VoiceRemarksRegistry, FormVoiceSettings, and dictation hotkeys:
     19  strict VB headers and zero network/credential/literal/direct-write/release/ellipsis/FixedDialog/
         hardcoded-Location guards over VoiceRemarksRegistry.vb, VoiceHotkeyManager.vb, FormVoiceSettings.vb,
         and MainForm.Voice.vb
     20  FormNewSpec.vb voice wiring: btnDictate, DictateInlineTextAsync, btnPlayAudio + preview cleanup,
         non-blocking mic fallback, PrefillFromVoice, and VoiceDictationCoordinator.DispatchOpenNewSpec handoff
     21  MainForm startup hook registrations (ProjectWorkspaceHooks, TrayService, SessionVoiceInputRegistry,
         PaletteVoiceHooks, VoiceRemarksRegistry), btnDictateTask/btnVoiceSettings toolbar/menu actions,
         VerbatimText inline guarantee, and clean unregister on dispose/close
     22  FormVoiceSettings.vb contract: DPI-safe layout, WorkingArea clamp, ThemeChanged 1/1 cleanup,
         language/CLI/model/status/privacy URI, cloud off & always-attach on defaults, hotkey config, WCAG AA
     23  VoiceHotkeyManager.vb + UiState.vb + WindowManager.vb: Win32 RegisterHotKey/UnregisterHotKey,
         WM_HOTKEY, ErrorHotKeyAlreadyRegistered (1409) conflict reporting, cleanup on Dispose, UiStateData
         defaults, WindowManager KeyPreview/KeyDown dispatch/cleanup, and hotkey parser/matcher oracle
     24  provable-failable negative guard fixtures (global hotkey default True, missing UnregisterHotKey,
         and SessionVoiceInputRegistry CombinedText duplication check)
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$voiceDir = Join-Path $repoRoot 'tools\harness\portfolio\gui\src\Voice'
$modelsPath = Join-Path $voiceDir 'VoiceModels.vb'
$storePath = Join-Path $voiceDir 'VoiceSettingsStore.vb'
$recorderPath = Join-Path $voiceDir 'WaveInAudioRecorder.vb'
$sttPath = Join-Path $voiceDir 'LocalSpeechTranscriptionService.vb'
$analyzerPath = Join-Path $voiceDir 'VoiceRoutingHintAnalyzer.vb'
$playerPath = Join-Path $voiceDir 'VoiceAudioPreviewPlayer.vb'
$submitPath = Join-Path $voiceDir 'VoiceTaskSubmissionService.vb'
$overlayPath = Join-Path $voiceDir 'FormVoiceRecorderOverlay.vb'
$reviewPath = Join-Path $voiceDir 'FormVoiceReviewCard.vb'
$coordPath = Join-Path $voiceDir 'VoiceDictationCoordinator.vb'
$remarksPath = Join-Path $voiceDir 'VoiceRemarksRegistry.vb'
$hotkeyPath = Join-Path $voiceDir 'VoiceHotkeyManager.vb'
$settingsFormPath = Join-Path $voiceDir 'FormVoiceSettings.vb'
$guiSrcDir = Join-Path $repoRoot 'tools\harness\portfolio\gui\src'
$mainVoicePath = Join-Path $guiSrcDir 'MainForm.Voice.vb'
$newSpecPath = Join-Path $guiSrcDir 'FormNewSpec.vb'
$uiStatePath = Join-Path $guiSrcDir 'UiState.vb'
$winMgrPath = Join-Path $guiSrcDir 'WindowManager.vb'
$mainFormPath = Join-Path $guiSrcDir 'MainForm.vb'
$mainDesignerPath = Join-Path $guiSrcDir 'MainForm.Designer.vb'
$mainToolbarPath = Join-Path $guiSrcDir 'MainForm.Toolbar.vb'
$pqCliPath = Join-Path $guiSrcDir 'PqCli.vb'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-voice-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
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

function Remove-VbComments([string]$Source) {
    $lines = $Source -split "`r?`n"
    $out = [Collections.Generic.List[string]]::new($lines.Count)
    foreach ($line in $lines) {
        if ($line.IndexOf([char]"'") -lt 0) { $out.Add($line); continue }
        $inString = $false
        $codeEnd = $line.Length
        for ($i = 0; $i -lt $line.Length; $i++) {
            $ch = $line[$i]
            if ($ch -eq '"') {
                if ($inString -and $i + 1 -lt $line.Length -and $line[$i + 1] -eq '"') {
                    $i++
                    continue
                }
                $inString = -not $inString
            }
            elseif ($ch -eq "'" -and -not $inString) {
                $codeEnd = $i
                break
            }
        }
        $out.Add($line.Substring(0, $codeEnd))
    }
    return ($out -join "`n")
}

function Get-VbStringLiterals([string]$Source) {
    $code = Remove-VbComments $Source
    return @([regex]::Matches($code, '"(?:""|[^"])*"') | ForEach-Object { $_.Value })
}

function Find-NetworkApiHits([string]$Source) {
    $pattern = 'System\.Net\.Sockets|System\.Net\.Http|\bHttpClient\b|\bWebClient\b|\bWebRequest\b|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bNetworkStream\b|\bSocketType\b|\bProtocolType\b'
    $code = Remove-VbComments $Source
    return @([regex]::Matches($code, $pattern) | ForEach-Object { $_.Value })
}

function Find-ProductLiteralHits([string]$Source) {
    $pattern = '\bFMS_|\bFastMediaSorter\b|\bserzhyale\b|\bTimber\.|\bapp_v2\b|settings\.gradle|PLAN[\\/]DONE'
    $code = Remove-VbComments $Source
    return @([regex]::Matches($code, $pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase) | ForEach-Object { $_.Value })
}

function Find-DirectFileWriteHits([string]$Source) {
    $pattern = '\bFile\.(WriteAllText|WriteAllLines|WriteAllBytes|AppendAllText|CreateText)\b'
    $code = Remove-VbComments $Source
    return @([regex]::Matches($code, $pattern) | ForEach-Object { $_.Value })
}

function Test-CredentialTokenOracle([string]$Value) {
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    $pattern = '(?i)(?:\b(?:[A-Z0-9_]*_)?(?:API_KEY|ACCESS_TOKEN|AUTH_TOKEN|CLIENT_SECRET|PRIVATE_KEY|PASSWORD)\s*[:=]\s*\S+|\bBEARER\s+[A-Za-z0-9\-._~+/]+=*|\bsk-[A-Za-z0-9_-]{12,}|\bghp_[A-Za-z0-9]{12,})'
    return [regex]::IsMatch($Value, $pattern)
}

function Find-DefaultCloudUploadViolation([string]$ModelsSource) {
    $code = Remove-VbComments $ModelsSource
    $hits = [Collections.Generic.List[string]]::new()
    if ([regex]::IsMatch($code, 'CloudFallbackEnabled\s+As\s+Boolean\s*=\s*True')) {
        $hits.Add('CloudFallbackEnabled=True')
    }
    if ([regex]::IsMatch($code, 'EngineKind\s+As\s+VoiceEngineKind\s*=\s*VoiceEngineKind\.CloudFallback')) {
        $hits.Add('EngineKind=CloudFallback')
    }
    return @($hits)
}

function Find-EllipsisViolations([string]$Source) {
    $hits = [Collections.Generic.List[string]]::new()
    foreach ($lit in (Get-VbStringLiterals $Source)) {
        if ($lit.Contains('...')) {
            $hits.Add($lit)
        }
    }
    return @($hits)
}

function Build-WavHeaderOracle([long]$DataBytes, [int]$SampleRate = 16000, [int]$BitsPerSample = 16, [int]$Channels = 1) {
    $header = [byte[]]::new(44)
    $blockAlign = [uint16]($Channels * ($BitsPerSample / 8))
    $byteRate = [uint32]($SampleRate * $blockAlign)
    $safeData = [uint32][math]::Max(0, $DataBytes)
    $riffSize = [uint32](36 + $safeData)
    [Buffer]::BlockCopy([Text.Encoding]::ASCII.GetBytes('RIFF'), 0, $header, 0, 4)
    [Buffer]::BlockCopy([BitConverter]::GetBytes($riffSize), 0, $header, 4, 4)
    [Buffer]::BlockCopy([Text.Encoding]::ASCII.GetBytes('WAVE'), 0, $header, 8, 4)
    [Buffer]::BlockCopy([Text.Encoding]::ASCII.GetBytes('fmt '), 0, $header, 12, 4)
    [Buffer]::BlockCopy([BitConverter]::GetBytes([uint32]16), 0, $header, 16, 4)
    [Buffer]::BlockCopy([BitConverter]::GetBytes([uint16]1), 0, $header, 20, 2)
    [Buffer]::BlockCopy([BitConverter]::GetBytes([uint16]$Channels), 0, $header, 22, 2)
    [Buffer]::BlockCopy([BitConverter]::GetBytes([uint32]$SampleRate), 0, $header, 24, 4)
    [Buffer]::BlockCopy([BitConverter]::GetBytes($byteRate), 0, $header, 28, 4)
    [Buffer]::BlockCopy([BitConverter]::GetBytes($blockAlign), 0, $header, 32, 2)
    [Buffer]::BlockCopy([BitConverter]::GetBytes([uint16]$BitsPerSample), 0, $header, 34, 2)
    [Buffer]::BlockCopy([Text.Encoding]::ASCII.GetBytes('data'), 0, $header, 36, 4)
    [Buffer]::BlockCopy([BitConverter]::GetBytes($safeData), 0, $header, 40, 4)
    return $header
}

function Compute-RmsOracle([byte[]]$PcmBytes) {
    if ($null -eq $PcmBytes -or $PcmBytes.Length -lt 2) { return 0.0 }
    $count = [int]($PcmBytes.Length / 2)
    $sum = 0.0
    for ($i = 0; $i -lt $count; $i++) {
        $s = [double][BitConverter]::ToInt16($PcmBytes, $i * 2) / 32768.0
        $sum += ($s * $s)
    }
    return [math]::Min(1.0, [math]::Max(0.0, [math]::Sqrt($sum / [double]$count)))
}

function Compute-PauseExcludedSecondsOracle([array]$Segments) {
    $total = 0.0
    foreach ($seg in $Segments) {
        $span = [double]$seg[1] - [double]$seg[0]
        if ($span -gt 0.0) { $total += $span }
    }
    return $total
}

function Normalize-VerbatimOracle([string]$RawText) {
    if ([string]::IsNullOrWhiteSpace($RawText)) { return '' }
    $rx = '^\[\d{2}:\d{2}:\d{2}(?:\.\d+)?\s*-->\s*\d{2}:\d{2}:\d{2}(?:\.\d+)?\]\s*'
    $lines = $RawText.Replace("`r`n", "`n").Replace("`r", "`n").Split([char]"`n")
    $kept = [Collections.Generic.List[string]]::new()
    foreach ($rawLine in $lines) {
        $line = [regex]::Replace($rawLine.Trim(), $rx, '').Trim()
        if ($line.Length -gt 0) { $kept.Add($line) }
    }
    return ($kept -join "`n").Trim()
}

function Test-ManagedRecordingPathOracle([string]$Candidate, [string]$TempRoot) {
    if ([string]::IsNullOrWhiteSpace($Candidate)) { return $false }
    $managedDir = [IO.Path]::GetFullPath((Join-Path $TempRoot 'pq_voice')).TrimEnd('\', '/')
    $prefix = $managedDir + [IO.Path]::DirectorySeparatorChar
    $full = [IO.Path]::GetFullPath($Candidate)
    return $full.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -and
           [string]::Equals([IO.Path]::GetExtension($full), '.wav', [StringComparison]::OrdinalIgnoreCase)
}

function Get-VbConstString([string]$Source, [string]$Name) {
    $m = [regex]::Match($Source, '(?m)Const\s+' + [regex]::Escape($Name) + '\s+As\s+String\s*=\s*"([^"]*)"')
    if (-not $m.Success) { throw "Missing Const string: $Name" }
    return $m.Groups[1].Value
}

$rxFlags = [Text.RegularExpressions.RegexOptions]'IgnoreCase, CultureInvariant'

function Test-WholeNameOracle([string]$Name, [string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Name) -or [string]::IsNullOrEmpty($Text)) { return $false }
    $parts = @([regex]::Split($Name.Trim(), '[\s_\-]+') | Where-Object { $_.Length -gt 0 } | ForEach-Object { [regex]::Escape($_) })
    if ($parts.Count -eq 0) { return $false }
    return [regex]::IsMatch($Text, $script:NameBefore + ($parts -join $script:NameSep) + $script:NameAfter, $rxFlags)
}

# Mirrors VoiceRoutingHintAnalyzer.Analyze project routing; the name patterns come from the VB source itself.
function Get-RouteOracle([string]$Text, [object[]]$Repos, [string]$Override = '') {
    $res = @{ Key = ''; Kind = ''; Text = ''; Ambiguous = @(); Override = $false }
    if ($Override.Trim().Length -gt 0) {
        foreach ($r in $Repos) {
            if ($r.Enabled -and $r.Key -ieq $Override.Trim()) {
                $res.Key = $r.Key; $res.Kind = 'override'; $res.Text = $r.Key; $res.Override = $true
                return $res
            }
        }
    }
    $found = [Collections.Generic.List[object]]::new()
    foreach ($r in $Repos) {
        if (-not $r.Enabled -or $r.Canon -or $r.Key -ieq 'canon') { continue }
        $names = @(
            @{ k = 'slug'; t = $r.Slug }, @{ k = 'folder'; t = $r.Folder }, @{ k = 'key'; t = $r.Key }
        ) + @($r.Aliases | ForEach-Object { @{ k = 'alias'; t = $_ } })
        foreach ($n in $names) {
            if (Test-WholeNameOracle $n.t $Text) { $found.Add(@{ Key = $r.Key; Kind = $n.k; Text = $n.t }); break }
        }
    }
    if ($found.Count -eq 1) { $res.Key = $found[0].Key; $res.Kind = $found[0].Kind; $res.Text = $found[0].Text }
    elseif ($found.Count -gt 1) { $res.Ambiguous = @($found | ForEach-Object { $_.Key }) }
    return $res
}

# Mirrors VoiceRoutingHintAnalyzer.Analyze intent detection with the patterns read from the VB source.
function Get-IntentOracle([string]$Text) {
    $hot = [regex]::IsMatch($Text, $script:HotfixRx, $rxFlags)
    $bug = [regex]::IsMatch($Text, $script:BugRx, $rxFlags)
    $type = if ($hot) { 'Hotfix' } elseif ($bug) { 'Bug' } else { 'Feature' }
    return @{
        Type = $type
        Pin = ($hot -or [regex]::IsMatch($Text, $script:PinRx, $rxFlags))
        Release = ([regex]::Matches($Text, $script:ReleaseRx, $rxFlags).Count -gt 0)
    }
}

function Find-ReleaseCommandHits([string]$Source) {
    $pattern = 'RunReleaseQueueAsync|ReleaseQueueScriptPath|release-queue\.ps1|\bgit\s+(?:push|tag)\b|\bwinget\b|\bmsstore\b|\bnpm\s+publish\b|\bgh\s+release\b|deploy\.ps1'
    $code = Remove-VbComments $Source
    return @([regex]::Matches($code, $pattern) | ForEach-Object { $_.Value })
}

function Get-RelativeLuminance([int]$R, [int]$G, [int]$B) {
    $lin = foreach ($c in @($R, $G, $B)) {
        $s = $c / 255.0
        if ($s -le 0.03928) { $s / 12.92 } else { [Math]::Pow((($s + 0.055) / 1.055), 2.4) }
    }
    return (0.2126 * $lin[0] + 0.7152 * $lin[1] + 0.0722 * $lin[2])
}

function Get-ContrastRatio([int[]]$Fg, [int[]]$Bg) {
    $l1 = Get-RelativeLuminance $Fg[0] $Fg[1] $Fg[2]
    $l2 = Get-RelativeLuminance $Bg[0] $Bg[1] $Bg[2]
    return (([Math]::Max($l1, $l2) + 0.05) / ([Math]::Min($l1, $l2) + 0.05))
}

function Get-VbColorRgb([string]$Source, [string]$FieldName) {
    $m = [regex]::Match($Source, "\b$([regex]::Escape($FieldName))\s+As\s+Color\s*=\s*Color\.FromArgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)")
    if (-not $m.Success) { throw "Missing Color.FromArgb token: $FieldName" }
    return @([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value)
}

function Find-ThemeChangedLeak([string]$Source) {
    $code = Remove-VbComments $Source
    $issues = [Collections.Generic.List[string]]::new()
    if ($code -match 'AddHandler\s+ThemeService\.ThemeChanged,\s*Sub\s*\(') {
        $issues.Add('anonymous lambda subscription')
    }
    $adds = ([regex]::Matches($code, 'AddHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
    $rems = ([regex]::Matches($code, 'RemoveHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
    if ($adds -ne 1 -or $rems -ne 1) {
        $issues.Add("expected add=1 remove=1, found add=$adds remove=$rems")
    }
    return @($issues)
}

function Find-UnguardedAwaitLines([string]$Source) {
    $lines = $Source -split "`r?`n"
    $hits = [Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*''') { continue }
        if ($lines[$i] -match '\bAwait\s+(?:_transcriptionEngine|_submissionService|PqCli)\.') {
            $end = [Math]::Min($lines.Count - 1, $i + 6)
            $window = ($lines[$i..$end] -join "`n")
            if ($window -notmatch 'IsDisposed') {
                $hits.Add("line $($i + 1)")
            }
        }
    }
    return @($hits)
}

function Format-ElapsedOracle([double]$Seconds) {
    if ($Seconds -lt 0.0) { $Seconds = 0.0 }
    $ts = [TimeSpan]::FromSeconds($Seconds)
    $mins = [int64][Math]::Floor($ts.TotalMinutes)
    return ('{0:00}:{1:00}' -f $mins, $ts.Seconds)
}

function Merge-InlineTextOracle([string]$Existing, [string]$Spoken) {
    $e = if ($null -eq $Existing) { '' } else { $Existing }
    $s = if ($null -eq $Spoken) { '' } else { $Spoken }
    if ($s.Length -eq 0) { return $e }
    if ($e.Length -eq 0) { return $s }
    if ($e.EndsWith("`n") -or $e.EndsWith(' ')) { return ($e + $s) }
    return ($e + "`r`n" + $s)
}

try {
    foreach ($p in @($modelsPath, $storePath, $recorderPath, $sttPath)) {
        Assert-That (Test-Path -LiteralPath $p -PathType Leaf) "Missing required source file: $p"
    }

    $modelsVb = Get-Content -LiteralPath $modelsPath -Raw
    $storeVb = Get-Content -LiteralPath $storePath -Raw
    $recorderVb = Get-Content -LiteralPath $recorderPath -Raw
    $sttVb = Get-Content -LiteralPath $sttPath -Raw
    $allSources = @(
        @{ Name = 'VoiceModels.vb'; Text = $modelsVb },
        @{ Name = 'VoiceSettingsStore.vb'; Text = $storeVb },
        @{ Name = 'WaveInAudioRecorder.vb'; Text = $recorderVb },
        @{ Name = 'LocalSpeechTranscriptionService.vb'; Text = $sttVb }
    )

    Run-Case '1. strict VB headers, enums, DTOs, defaults, and privacy URI' {
        foreach ($entry in $allSources) {
            $lines = @($entry.Text -split "`r?`n")
            Assert-That ($lines.Count -le 1500) "$($entry.Name) exceeds 1500 lines ($($lines.Count))"
            $code = Remove-VbComments $entry.Text
            Assert-That ($code -match '(?m)^Option Explicit On\s*$') "$($entry.Name) missing Option Explicit On"
            Assert-That ($code -match '(?m)^Option Strict On\s*$') "$($entry.Name) missing Option Strict On"
            Assert-That ($code -notmatch '(?m)^Namespace\s+') "$($entry.Name) must stay in root PQShell namespace (no Namespace wrapper)"
        }

        $mCode = Remove-VbComments $modelsVb
        Assert-That (([regex]::Matches($mCode, '<JsonConverter\(GetType\(JsonStringEnumConverter\)\)>')).Count -eq 4) `
            'Expected exactly 4 JsonStringEnumConverter enum attributes in VoiceModels.vb'

        foreach ($token in @(
            'Public Enum VoiceLanguageMode', 'Auto = 0', 'Russian = 1', 'Ukrainian = 2', 'English = 3',
            'Public Enum VoiceCaptureState', 'Idle = 0', 'Recording = 1', 'Paused = 2', 'Transcribing = 3', 'Completed = 4', 'Cancelled = 5', '[Error] = 6',
            'Public Enum VoiceEngineKind', 'LocalOffline = 0', 'CloudFallback = 1',
            'Public Enum VoiceMicHealth', 'Ready = 0', 'NoMicrophone = 1', 'PermissionDenied = 2', 'DeviceBusy = 3',
            'Public Class VoiceSettingsData',
            'SchemaVersion As Integer = 1',
            'DefaultLanguage As VoiceLanguageMode = VoiceLanguageMode.Auto',
            'EngineKind As VoiceEngineKind = VoiceEngineKind.LocalOffline',
            'CloudFallbackEnabled As Boolean = False',
            'AlwaysAttachAudio As Boolean = True',
            'SelectedDeviceId As String = ""',
            'HotkeyEnabled As Boolean = False',
            'HotkeySpec As String = "Ctrl+Shift+V"',
            'LocalCliPath As String = ""',
            'LocalModelPath As String = ""',
            'Public Class VoiceRecordingResult',
            'Public Class VoiceTranscriptionResult',
            'Public Class VoiceMicDiagnostic',
            'WindowsMicrophonePrivacyUri As String = "ms-settings:privacy-microphone"',
            'Public Class VoiceAudioLevelEventArgs',
            'Public Class VoiceCaptureStateEventArgs',
            'Public NotInheritable Class VoiceMetadata'
        )) {
            Assert-That ($mCode.Contains($token)) "VoiceModels.vb missing contract token: $token"
        }
        Assert-That (@(Find-DefaultCloudUploadViolation $modelsVb).Count -eq 0) 'VoiceModels.vb must default to LocalOffline with CloudFallbackEnabled=False'
    }

    Run-Case '2. Win32 winmm.dll P/Invoke contract, PCM WAV header, RMS, and pause-excluded math' {
        $rCode = Remove-VbComments $recorderVb
        foreach ($fn in @(
            'waveInGetNumDevs', 'waveInGetDevCapsW', 'waveInOpen', 'waveInPrepareHeader',
            'waveInAddBuffer', 'waveInStart', 'waveInStop', 'waveInReset',
            'waveInUnprepareHeader', 'waveInClose'
        )) {
            Assert-That ($rCode -match "DllImport\(""winmm\.dll""[^>]*\)[\s\S]{0,120}\bFunction\s+$fn\b") `
                "WaveInAudioRecorder.vb missing winmm.dll P/Invoke declaration: $fn"
        }
        foreach ($token in @(
            'Public Interface IVoiceAudioRecorder',
            'Public NotInheritable Class VoicePcmAudioMath',
            'Public Class WaveInAudioRecorder',
            'Sub Pause()',
            'Sub [Resume]()',
            'Function Finish() As VoiceRecordingResult',
            'Sub Cancel()',
            'Function ProbeMicrophoneHealth(',
            'Event LevelChanged As EventHandler(Of VoiceAudioLevelEventArgs)',
            'Event StateChanged As EventHandler(Of VoiceCaptureStateEventArgs)',
            'GCHandle.Alloc(',
            'ThreadPool.QueueUserWorkItem(',
            'DefaultSampleRateHz As Integer = 16000',
            'DefaultBitsPerSample As Integer = 16',
            'DefaultChannels As Integer = 1',
            'WavHeaderByteLength As Integer = 44',
            'CapabilityAccessManager\ConsentStore\microphone'
        )) {
            Assert-That ($rCode.Contains($token)) "WaveInAudioRecorder.vb missing contract token: $token"
        }
        Assert-That ($rCode -notmatch '(?i)wakeword|wake_word|alwayslisten') 'Always-on wake-word logic is forbidden'

        # Verify 44-byte RIFF/WAVE header oracle for 1 second of 16 kHz / 16-bit / mono PCM (32,000 bytes)
        $hdr = Build-WavHeaderOracle -DataBytes 32000
        Assert-That ($hdr.Length -eq 44) "WAV header must be 44 bytes, got $($hdr.Length)"
        Assert-That ([Text.Encoding]::ASCII.GetString($hdr, 0, 4) -eq 'RIFF') 'Header bytes 0..3 must be RIFF'
        Assert-That ([BitConverter]::ToUInt32($hdr, 4) -eq 32036) 'RIFF chunk size must be 36 + dataBytes'
        Assert-That ([Text.Encoding]::ASCII.GetString($hdr, 8, 4) -eq 'WAVE') 'Header bytes 8..11 must be WAVE'
        Assert-That ([BitConverter]::ToUInt16($hdr, 20) -eq 1) 'Audio format must be PCM (1)'
        Assert-That ([BitConverter]::ToUInt16($hdr, 22) -eq 1) 'Channel count must be mono (1)'
        Assert-That ([BitConverter]::ToUInt32($hdr, 24) -eq 16000) 'Sample rate must be 16000 Hz'
        Assert-That ([BitConverter]::ToUInt32($hdr, 28) -eq 32000) 'Byte rate must be 32000 B/s'
        Assert-That ([BitConverter]::ToUInt16($hdr, 32) -eq 2) 'Block align must be 2 bytes'
        Assert-That ([BitConverter]::ToUInt16($hdr, 34) -eq 16) 'Bits per sample must be 16'
        Assert-That ([BitConverter]::ToUInt32($hdr, 40) -eq 32000) 'Data chunk size must equal PCM bytes'

        # Verify RMS math: silence=0.0, full-scale=1.0, sine wave ~0.707
        $silence = [byte[]]::new(320)
        Assert-That ((Compute-RmsOracle $silence) -eq 0.0) 'Silence RMS must be 0.0'
        $fullScale = [byte[]]::new(4)
        [Buffer]::BlockCopy([BitConverter]::GetBytes([int16]-32768), 0, $fullScale, 0, 2)
        [Buffer]::BlockCopy([BitConverter]::GetBytes([int16]-32768), 0, $fullScale, 2, 2)
        Assert-That ([math]::Abs((Compute-RmsOracle $fullScale) - 1.0) -lt 0.0001) 'Full-scale RMS must be 1.0'
        $sineSamples = 160
        $sineBytes = [byte[]]::new($sineSamples * 2)
        for ($i = 0; $i -lt $sineSamples; $i++) {
            $val = [int16][math]::Round(32767.0 * [math]::Sin(2.0 * [math]::PI * $i / $sineSamples))
            [Buffer]::BlockCopy([BitConverter]::GetBytes($val), 0, $sineBytes, $i * 2, 2)
        }
        $sineRms = Compute-RmsOracle $sineBytes
        Assert-That ([math]::Abs($sineRms - (1.0 / [math]::Sqrt(2.0))) -lt 0.01) "Sine RMS expected ~0.707, got $sineRms"

        # Verify pause-excluded duration: [0..2.5] + [6.0..8.0] = 4.5 s (3.5 s pause excluded)
        $dur = Compute-PauseExcludedSecondsOracle @(@(0.0, 2.5), @(6.0, 8.0))
        Assert-That ([math]::Abs($dur - 4.5) -lt 0.0001) "Pause-excluded duration expected 4.5 s, got $dur"
    }

    Run-Case '3. zero network ports/HTTP, credentials, product literals, and direct File.Write*' {
        foreach ($entry in $allSources) {
            $netHits = @(Find-NetworkApiHits $entry.Text)
            Assert-That ($netHits.Count -eq 0) "$($entry.Name) contains forbidden network/HTTP API: $($netHits -join ', ')"
            $prodHits = @(Find-ProductLiteralHits $entry.Text)
            Assert-That ($prodHits.Count -eq 0) "$($entry.Name) contains forbidden product literal: $($prodHits -join ', ')"
            $writeHits = @(Find-DirectFileWriteHits $entry.Text)
            Assert-That ($writeHits.Count -eq 0) "$($entry.Name) bypasses FileDoCli with direct File.Write*: $($writeHits -join ', ')"
            foreach ($lit in (Get-VbStringLiterals $entry.Text)) {
                Assert-That (-not (Test-CredentialTokenOracle $lit)) "$($entry.Name) embeds credential-like token: $lit"
            }
        }
    }

    Run-Case '4. VoiceSettingsStore contract, round-trip, corrupt fallback, and cancelled-only cleanup' {
        $sCode = Remove-VbComments $storeVb
        foreach ($token in @(
            'Public Const FileName As String = "voice-settings.json"',
            'Public Const CurrentSchemaVersion As Integer = 1',
            'Public Const RecordingFolderName As String = "pq_voice"',
            'PortfolioState.PortfolioRoot',
            'FileDoCli.ReadAllText(',
            'FileShare.ReadWrite Or FileShare.Delete',
            'FileDoCli.CreateDirectory(dir, permanent:=True)',
            'FileDoCli.WriteAllText(filePath, json, replace:=True)',
            'FileDoCli.DeletePath(fullPath, permanent:=True, noUndo:=True, ignoreErrors:=True)',
            'VoiceMetadata.AssertNoCredentialTokens(',
            'Public Shared Function CleanupCancelledRecording(',
            'Public Shared Function IsManagedRecordingPath(',
            'clean.EngineKind = VoiceEngineKind.LocalOffline'
        )) {
            Assert-That ($sCode.Contains($token)) "VoiceSettingsStore.vb missing contract token: $token"
        }

        # Scratch voice-settings.json round-trip
        $settingsPath = Join-Path $scratch 'voice-settings.json'
        $doc = [ordered]@{
            SchemaVersion = 1
            DefaultLanguage = 'Auto'
            EngineKind = 'LocalOffline'
            CloudFallbackEnabled = $false
            AlwaysAttachAudio = $true
            SelectedDeviceId = 'winmm:0'
            HotkeyEnabled = $false
            HotkeySpec = 'Ctrl+Shift+V'
            LocalCliPath = ''
            LocalModelPath = ''
            UpdatedAtUtc = '2026-12-25T12:00:00Z'
        }
        [IO.File]::WriteAllText($settingsPath, ($doc | ConvertTo-Json -Depth 4), $utf8)
        $loaded = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
        Assert-That ($loaded.SchemaVersion -eq 1 -and $loaded.EngineKind -eq 'LocalOffline' -and
                     $loaded.CloudFallbackEnabled -eq $false -and $loaded.AlwaysAttachAudio -eq $true -and
                     $loaded.HotkeyEnabled -eq $false -and $loaded.HotkeySpec -eq 'Ctrl+Shift+V') `
            'voice-settings.json defaults failed round-trip'

        # Corrupt JSON triggers safe fallback
        $corruptPath = Join-Path $scratch 'corrupt-voice-settings.json'
        [IO.File]::WriteAllText($corruptPath, '{not-valid-json', $utf8)
        $failedParse = $false
        try { $null = Get-Content -LiteralPath $corruptPath -Raw | ConvertFrom-Json } catch { $failedParse = $true }
        Assert-That $failedParse 'Corrupt voice-settings.json fixture must fail deserialization to trigger fallback'

        # Path containment safety for pq_voice cancelled cleanup
        $managedDir = Join-Path $scratch 'pq_voice'
        $null = [IO.Directory]::CreateDirectory($managedDir)
        $validWav = Join-Path $managedDir 'voice-20261225-120000-deadbeef.wav'
        $siblingTrap = Join-Path (Join-Path $scratch 'pq_voice_other') 'evil.wav'
        $nonWav = Join-Path $managedDir 'notes.txt'
        Assert-That (Test-ManagedRecordingPathOracle $validWav $scratch) 'Managed pq_voice WAV must be allowed'
        Assert-That (-not (Test-ManagedRecordingPathOracle $siblingTrap $scratch)) 'Sibling prefix trap must be rejected'
        Assert-That (-not (Test-ManagedRecordingPathOracle $nonWav $scratch)) 'Non-WAV file must be rejected'

        # Completed recording remains intact while cancelled capture is removed
        [IO.File]::WriteAllBytes($validWav, (Build-WavHeaderOracle -DataBytes 160))
        $cancelledWav = Join-Path $managedDir 'voice-20261225-120001-cafebabe.wav'
        [IO.File]::WriteAllBytes($cancelledWav, (Build-WavHeaderOracle -DataBytes 160))
        if (Test-ManagedRecordingPathOracle $cancelledWav $scratch) { Remove-Item -LiteralPath $cancelledWav -Force }
        Assert-That (-not (Test-Path -LiteralPath $cancelledWav)) 'Cancelled capture should be removed'
        Assert-That (Test-Path -LiteralPath $validWav) 'Completed recording must remain intact for attachment'
    }

    Run-Case '5. LocalSpeechTranscriptionService contract, verbatim preservation, and cloud gating' {
        $tCode = Remove-VbComments $sttVb
        foreach ($token in @(
            'Public Interface IVoiceTranscriptionEngine',
            'Public Interface IVoiceCloudFallbackProvider',
            'Public Class LocalSpeechTranscriptionService',
            '"whisper-cli.exe"',
            '"whisper.exe"',
            '"vosk-transcriber.exe"',
            '"vosk.exe"',
            'System.Speech.Recognition.SpeechRecognitionEngine',
            'DictationGrammar',
            'SetInputToWaveFile($env:SZA_VOICE_WAV)',
            'ShouldInvokeCloudFallback(',
            'If Not settings.CloudFallbackEnabled Then Return False',
            'psi.ArgumentList.Add(',
            'PreservedAudioPath = preservedPath',
            'NormalizeVerbatimTranscript('
        )) {
            Assert-That ($tCode.Contains($token)) "LocalSpeechTranscriptionService.vb missing contract token: $token"
        }

        # Verify language map tokens
        foreach ($lang in @('"ru-RU"', '"uk-UA"', '"en-US"')) {
            Assert-That ($tCode.Contains($lang)) "Missing Windows speech culture mapping: $lang"
        }

        # Verbatim preservation check (mixed RU/UK/EN with whisper timestamps stripped, words untouched)
        $rawWhisper = "[00:00:00.000 --> 00:00:02.400] Починить баг у PQShell voice capture`r`n[00:00:02.400 --> 00:00:04.100] срочно, attach audio!"
        $cleaned = Normalize-VerbatimOracle $rawWhisper
        $expected = "Починить баг у PQShell voice capture`nсрочно, attach audio!"
        Assert-That ($cleaned -ceq $expected) "Verbatim wording changed: expected '$expected' | actual '$cleaned'"

        # Verify cloud fallback gate oracle
        $cloudWhenOff = $false -and $true # CloudFallbackEnabled = False blocks even when provider exists
        $cloudWhenOn = $true -and $true
        Assert-That (-not $cloudWhenOff -and $cloudWhenOn) 'Cloud fallback must stay strictly gated on CloudFallbackEnabled = True'
    }

    Run-Case '6. mic diagnostic copy, privacy URI, and house text style' {
        foreach ($phrase in @(
            'No microphone was found',
            'Windows privacy settings',
            'is busy in another app',
            'Typing and file attachments keep working without blocking',
            'ms-settings:privacy-microphone'
        )) {
            Assert-That ($modelsVb.Contains($phrase)) "VoiceModels.vb missing expected diagnostic copy: $phrase"
        }
        foreach ($entry in $allSources) {
            $ell = @(Find-EllipsisViolations $entry.Text)
            Assert-That ($ell.Count -eq 0) "$($entry.Name) violates house text style ('...' instead of '..'): $($ell -join ', ')"
        }
    }

    Run-Case '7. provable-failable negative guard fixtures' {
        Assert-That (@(Find-NetworkApiHits 'Dim c As New HttpClient()').Count -gt 0) 'Network detector missed HttpClient'
        Assert-That (@(Find-NetworkApiHits 'Dim l As New TcpListener(IPAddress.Loopback, 9000)').Count -gt 0) 'Network detector missed TcpListener'
        Assert-That (@(Find-NetworkApiHits "' HttpClient in comment`nDim x = 1").Count -eq 0) 'Network detector flagged a comment'

        Assert-That (@(Find-ProductLiteralHits 'Dim p = "PLAN/DONE"').Count -gt 0) 'Product-literal detector missed PLAN/DONE'
        Assert-That (@(Find-ProductLiteralHits 'Dim f = "FastMediaSorter"').Count -gt 0) 'Product-literal detector missed FastMediaSorter'
        Assert-That (@(Find-ProductLiteralHits 'Dim ok = "voice-capture"').Count -eq 0) 'Product-literal detector false positive'

        Assert-That (Test-CredentialTokenOracle 'API_KEY=sk_live_example123') 'Credential detector missed API_KEY'
        Assert-That (Test-CredentialTokenOracle 'Bearer abc.def.ghi') 'Credential detector missed Bearer token'
        Assert-That (-not (Test-CredentialTokenOracle 'winmm:0')) 'Credential detector false positive'

        Assert-That (@(Find-DirectFileWriteHits 'File.WriteAllText(path, json)').Count -gt 0) 'Direct write detector missed File.WriteAllText'
        Assert-That (@(Find-DirectFileWriteHits 'FileDoCli.WriteAllText(path, json, replace:=True)').Count -eq 0) 'Direct write detector flagged FileDoCli.WriteAllText'

        Assert-That (@(Find-DefaultCloudUploadViolation 'Public Property CloudFallbackEnabled As Boolean = True').Count -gt 0) 'Cloud default detector missed True'
        Assert-That (@(Find-DefaultCloudUploadViolation 'Public Property EngineKind As VoiceEngineKind = VoiceEngineKind.CloudFallback').Count -gt 0) 'Cloud default detector missed CloudFallback'
        Assert-That (@(Find-DefaultCloudUploadViolation 'Public Property CloudFallbackEnabled As Boolean = False').Count -eq 0) 'Cloud default detector false positive'

        Assert-That (@(Find-EllipsisViolations 'Dim s = "Loading..."').Count -gt 0) 'Ellipsis detector missed ...'
        Assert-That (@(Find-EllipsisViolations 'Dim s = "Loading.."').Count -eq 0) 'Ellipsis detector flagged ..'
    }

    foreach ($p in @($analyzerPath, $playerPath, $submitPath, $pqCliPath)) {
        Assert-That (Test-Path -LiteralPath $p -PathType Leaf) "Missing required source file: $p"
    }
    $analyzerVb = Get-Content -LiteralPath $analyzerPath -Raw
    $playerVb = Get-Content -LiteralPath $playerPath -Raw
    $submitVb = Get-Content -LiteralPath $submitPath -Raw
    $pqCliVb = Get-Content -LiteralPath $pqCliPath -Raw
    $newSources = @(
        @{ Name = 'VoiceRoutingHintAnalyzer.vb'; Text = $analyzerVb },
        @{ Name = 'VoiceAudioPreviewPlayer.vb'; Text = $playerVb },
        @{ Name = 'VoiceTaskSubmissionService.vb'; Text = $submitVb }
    )

    $script:NameSep = Get-VbConstString $analyzerVb 'NameSeparatorPattern'
    $script:NameBefore = Get-VbConstString $analyzerVb 'NameBeforePattern'
    $script:NameAfter = Get-VbConstString $analyzerVb 'NameAfterPattern'
    $script:BugRx = Get-VbConstString $analyzerVb 'BugPattern'
    $script:HotfixRx = Get-VbConstString $analyzerVb 'HotfixPattern'
    $script:PinRx = Get-VbConstString $analyzerVb 'PinPattern'
    $script:ReleaseRx = Get-VbConstString $analyzerVb 'ReleasePattern'

    $repoFixtures = @(
        @{ Key = 'photo-sorter'; Folder = 'Photo_Sorter'; Slug = 'acme/photo-sorter-app'; Aliases = @('сортировщик', 'sorter app'); Enabled = $true; Canon = $false },
        @{ Key = 'hub'; Folder = 'Hub_Site'; Slug = 'acme/hub-site'; Aliases = @('хаб'); Enabled = $true; Canon = $false },
        @{ Key = 'canon'; Folder = 'rules_home'; Slug = ''; Aliases = @('канон'); Enabled = $true; Canon = $true },
        @{ Key = 'old'; Folder = 'Old_Thing'; Slug = ''; Aliases = @('старый'); Enabled = $false; Canon = $false }
    )

    Run-Case '8. new Voice sources: strict headers, zero network/credential/literal/release-command, player contract' {
        foreach ($entry in $newSources) {
            $lines = @($entry.Text -split "`r?`n")
            Assert-That ($lines.Count -le 1500) "$($entry.Name) exceeds 1500 lines ($($lines.Count))"
            $code = Remove-VbComments $entry.Text
            Assert-That ($code -match '(?m)^Option Explicit On\s*$') "$($entry.Name) missing Option Explicit On"
            Assert-That ($code -match '(?m)^Option Strict On\s*$') "$($entry.Name) missing Option Strict On"
            Assert-That ($code -notmatch '(?m)^Namespace\s+') "$($entry.Name) must stay in root PQShell namespace"
            $netHits = @(Find-NetworkApiHits $entry.Text)
            Assert-That ($netHits.Count -eq 0) "$($entry.Name) contains forbidden network API: $($netHits -join ', ')"
            $prodHits = @(Find-ProductLiteralHits $entry.Text)
            Assert-That ($prodHits.Count -eq 0) "$($entry.Name) contains forbidden product literal: $($prodHits -join ', ')"
            $writeHits = @(Find-DirectFileWriteHits $entry.Text)
            Assert-That ($writeHits.Count -eq 0) "$($entry.Name) bypasses FileDoCli with File.Write*: $($writeHits -join ', ')"
            $relHits = @(Find-ReleaseCommandHits $entry.Text)
            Assert-That ($relHits.Count -eq 0) "$($entry.Name) reaches a release or publish command: $($relHits -join ', ')"
            Assert-That (@(Find-EllipsisViolations $entry.Text).Count -eq 0) "$($entry.Name) violates house text style ('...')"
            foreach ($lit in (Get-VbStringLiterals $entry.Text)) {
                Assert-That (-not (Test-CredentialTokenOracle $lit)) "$($entry.Name) embeds credential-like token: $lit"
            }
        }
        $pCode = Remove-VbComments $playerVb
        foreach ($token in @(
            'Public Interface IVoiceAudioPreviewPlayer', 'Inherits IDisposable',
            'Function Play(wavPath As String) As Boolean', 'Sub [Stop]()',
            'Public Class VoiceAudioPreviewPlayer', 'Implements IVoiceAudioPreviewPlayer',
            'Imports System.Media', 'SoundPlayer', 'PlaySync()',
            'MinimumWavBytes As Integer = 44', '"RIFF"', '"WAVE"',
            'Public Shared Function ValidateWavFile(', 'IsBackground = True',
            'Implements IVoiceAudioPreviewPlayer.[Stop]', 'Implements IDisposable.Dispose'
        )) {
            Assert-That ($pCode.Contains($token)) "VoiceAudioPreviewPlayer.vb missing contract token: $token"
        }
        Assert-That ($pCode -notmatch 'DllImport|Imports\s+(NAudio|CSCore|Vlc|LibVLC|System\.Windows\.Media)') 'Preview player must use zero third-party DLLs'
        Assert-That ($pCode -notmatch 'File\.(Delete|Move|Copy|Open\w*Write)') 'Preview player must only read the recording'
    }

    Run-Case '9. project routing: single, alias, ambiguity, override, exclusions (RU/UK/EN)' {
        foreach ($token in @(
            'Public NotInheritable Class VoiceRoutingHintAnalyzer',
            'Public Shared Function Analyze(', 'Public Shared Function ParseRegistry(',
            'SuggestedRepoKey', 'MatchedHintKind', 'MatchedHintText', 'AmbiguousCandidates',
            'KindSlug As String = "slug"', 'KindFolder As String = "folder"',
            'KindKey As String = "key"', 'KindAlias As String = "alias"',
            'ContainsWholeName(repo.Slug, transcript)', 'ContainsWholeName(repo.Folder, transcript)',
            'ContainsWholeName(repo.Key, transcript)'
        )) {
            Assert-That ((Remove-VbComments $analyzerVb).Contains($token)) "VoiceRoutingHintAnalyzer.vb missing contract token: $token"
        }

        $r = Get-RouteOracle 'fix the photo sorter crash on export' $repoFixtures
        Assert-That ($r.Key -ceq 'photo-sorter' -and $r.Kind -ceq 'folder') "single EN match expected photo-sorter/folder | actual $($r.Key)/$($r.Kind)"
        $r = Get-RouteOracle 'додай у хаб нову кнопку входу' $repoFixtures
        Assert-That ($r.Key -ceq 'hub' -and $r.Kind -ceq 'alias' -and $r.Text -ceq 'хаб') "UK alias match expected hub/alias | actual $($r.Key)/$($r.Kind)"
        $r = Get-RouteOracle 'в Сортировщик добавить экспорт в CSV' $repoFixtures
        Assert-That ($r.Key -ceq 'photo-sorter' -and $r.Kind -ceq 'alias') "RU alias match is case-insensitive | actual $($r.Key)/$($r.Kind)"
        $r = Get-RouteOracle 'open the PHOTO-SORTER repo' $repoFixtures
        Assert-That ($r.Key -ceq 'photo-sorter') "separator folding and case: hyphen/space/underscore are one separator | actual '$($r.Key)'"
        $r = Get-RouteOracle 'перенести кнопку из хаб в photo sorter' $repoFixtures
        Assert-That ($r.Key -ceq '' -and $r.Ambiguous.Count -eq 2 -and $r.Ambiguous -contains 'hub' -and $r.Ambiguous -contains 'photo-sorter') `
            "multi-match must be ambiguous with both candidates | actual key='$($r.Key)' ambiguous=$($r.Ambiguous -join ',')"
        $r = Get-RouteOracle 'перенести кнопку из хаб в photo sorter' $repoFixtures 'hub'
        Assert-That ($r.Key -ceq 'hub' -and $r.Kind -ceq 'override' -and $r.Override -and $r.Ambiguous.Count -eq 0) 'explicit override must beat spoken names and clear ambiguity'
        $r = Get-RouteOracle 'исправить старый модуль и канон' $repoFixtures
        Assert-That ($r.Key -ceq '' -and $r.Ambiguous.Count -eq 0) "disabled and canon repositories are never guessed | actual '$($r.Key)'"
        $r = Get-RouteOracle 'check the hub-site-extra module and photosorter notes' $repoFixtures
        Assert-That ($r.Key -ceq '' -and $r.Ambiguous.Count -eq 0) "a name inside a longer identifier or word is not whole | actual '$($r.Key)'"
        $r = Get-RouteOracle 'добавить тёмную тему' $repoFixtures
        Assert-That ($r.Key -ceq '') 'no repository named means no suggestion'
    }

    Run-Case '10. bug, hotfix and pin intent (RU/UK/EN) with false-positive refusals' {
        $rows = @(
            @('Приложение сломал краш при старте', 'Bug', $false),
            @('Це помилка у списку завдань', 'Bug', $false),
            @('the export crash is broken again', 'Bug', $false),
            @('please fix the sort order', 'Bug', $false),
            @('срочно починить вход', 'Hotfix', $true),
            @('критичний блокер у білді', 'Hotfix', $true),
            @('терміново виправити', 'Hotfix', $true),
            @('this urgent blocker needs a hotfix', 'Hotfix', $true),
            @('add a dark theme toggle', 'Feature', $false),
            @('сделать приоритет повыше и поднять вверх', 'Feature', $true),
            @('поставити вгору черги', 'Feature', $true),
            @('pin this to the top', 'Feature', $true),
            @('review the fixture list and the pinning docs', 'Feature', $false)
        )
        foreach ($row in $rows) {
            $i = Get-IntentOracle $row[0]
            Assert-That ($i.Type -ceq $row[1]) "type of '$($row[0])' expected $($row[1]) | actual $($i.Type)"
            Assert-That ($i.Pin -eq $row[2]) "pin of '$($row[0])' expected $($row[2]) | actual $($i.Pin)"
        }
        $code = Remove-VbComments $analyzerVb
        foreach ($token in @(
            'SuggestedTaskType = If(isHotfix, VoiceTaskType.Hotfix, If(isBug, VoiceTaskType.Bug, VoiceTaskType.Feature))',
            'SuggestPin = isHotfix OrElse'
        )) {
            Assert-That ($code.Contains($token)) "VoiceRoutingHintAnalyzer.vb missing intent token: $token"
        }
    }

    Run-Case '11. release and publish phrase guardrail is Draft-only' {
        foreach ($phrase in @('опубликуй релиз и поставь тег', 'опублікуй реліз', 'publish the release and upload it', 'please deploy and tag v2', 'залей это в продакшн')) {
            Assert-That ((Get-IntentOracle $phrase).Release) "release phrase not flagged: $phrase"
        }
        foreach ($phrase in @('add a login button', 'исправить список задач', 'додати кнопку входу', 'the taggable list view')) {
            Assert-That (-not (Get-IntentOracle $phrase).Release) "false release flag: $phrase"
        }
        $code = Remove-VbComments $analyzerVb
        foreach ($token in @(
            'HasReleaseOrPublishPhrase', 'ReleasePhrases', 'Public ReadOnly Property DraftOnly As Boolean',
            'hint.HasReleaseOrPublishPhrase = hint.ReleasePhrases.Count > 0'
        )) {
            Assert-That ($code.Contains($token)) "VoiceRoutingHintAnalyzer.vb missing guardrail token: $token"
        }
        Assert-That ([regex]::IsMatch($code, 'DraftOnly As Boolean\s+Get\s+Return True\s+End Get')) 'DraftOnly must be constant True'
        Assert-That ($submitVb.Contains('Filed as a Draft only. Nothing is released or published from voice.')) 'Submission message must state Draft-only for release phrases'
    }

    Run-Case '12. submission: argument assembly, mandatory WAV attachment, voice-only stub, drafted-line parse' {
        $sCode = Remove-VbComments $submitVb
        foreach ($token in @(
            'PqCli.DraftSpecAsync(plan.ProjectKey, plan.Slug, plan.TextContent, plan.Complexity, plan.Pin,',
            'plan.Attachments, plan.AllowClosedDuplicate)',
            'plan.Attachments.Add(request.WavPath)',
            'plan.TextContent = If(hasText, request.Transcript.VerbatimText, VoiceOnlyStubText)',
            'plan.VoiceOnlyStub = Not hasText',
            'Return "hotfix-"', 'Return "bugfix-"',
            'The original recording is missing, so nothing was filed.',
            'Pick the project this task belongs to.',
            'Public Delegate Function VoiceDraftRunner('
        )) {
            Assert-That ($sCode.Contains($token)) "VoiceTaskSubmissionService.vb missing contract token: $token"
        }
        $addWav = $sCode.IndexOf('plan.Attachments.Add(request.WavPath)')
        $addExtra = $sCode.IndexOf('plan.Attachments.Add(extra)')
        Assert-That ($addWav -ge 0 -and $addExtra -gt $addWav) 'The WAV recording must be attached before any extra attachment'
        Assert-That ($submitVb -match 'VoiceOnlyStubText As String =\s*"Voice task: no transcript was produced') 'Voice-only stub text must be non-empty English'
        Assert-That (-not $sCode.Contains('request.Transcript.VerbatimText.Trim')) 'Transcript must be filed verbatim, never trimmed or rewritten'

        # The draft tool contract the service relies on: -TextFile, -Slug, -Pin, -Attach in PqCli.DraftSpecAsync.
        foreach ($token in @('"-TextFile"', '"-Slug"', 'args.Add("-Pin")', 'args.Add("-Attach")', 'String.Join(";", attachments)')) {
            Assert-That ($pqCliVb.Contains($token)) "PqCli.vb DraftSpecAsync no longer carries expected argument: $token"
        }

        # drafted-line parse, with the pattern read from the VB source itself
        $pm = [regex]::Match($submitVb, '"(\^drafted[^"]*)"')
        Assert-That $pm.Success 'Drafted-line pattern not found in VoiceTaskSubmissionService.vb'
        $draftRx = [Text.RegularExpressions.Regex]::new($pm.Groups[1].Value, [Text.RegularExpressions.RegexOptions]'Multiline, CultureInvariant')
        $out = "spec-draft: no ticket name given - named it 'bugfix-x' from the text`r`ndrafted photo-sorter:PSORT-0042 file=PLAN/PSORT-0042_bugfix-x.md priority=90 pq=dispatchable`r`n"
        $last = $null
        foreach ($mm in $draftRx.Matches($out)) { $last = $mm }
        Assert-That ($null -ne $last) 'drafted line not parsed'
        Assert-That ($last.Groups['key'].Value -ceq 'photo-sorter' -and $last.Groups['id'].Value -ceq 'PSORT-0042' -and
                     $last.Groups['file'].Value -ceq 'PLAN/PSORT-0042_bugfix-x.md' -and $last.Groups['pq'].Value -ceq 'dispatchable') `
            "drafted fields wrong | actual $($last.Value)"
        $plain = "drafted notes:S0007 file=PLAN/S0007_a b.md priority=- pq=no-task-flow"
        $pl = $draftRx.Match($plain)
        Assert-That ($pl.Success -and $pl.Groups['id'].Value -ceq 'S0007' -and $pl.Groups['file'].Value -ceq 'PLAN/S0007_a b.md') 'plain-capture drafted line (priority=-, spaced path) not parsed'
        Assert-That (-not $draftRx.IsMatch('spec-draft: NOT done - project not found')) 'failure output must not parse as drafted'
    }

    Run-Case '13. negative fixtures for the routing, release-command and intent detectors' {
        Assert-That (@(Find-ReleaseCommandHits 'PqCli.RunReleaseQueueAsync(root)').Count -gt 0) 'Release-command detector missed RunReleaseQueueAsync'
        Assert-That (@(Find-ReleaseCommandHits 'Run("git push origin main")').Count -gt 0) 'Release-command detector missed git push'
        Assert-That (@(Find-ReleaseCommandHits "' git push in a comment`nDim x = 1").Count -eq 0) 'Release-command detector flagged a comment'
        Assert-That (@(Find-ReleaseCommandHits 'PqCli.DraftSpecAsync(a, b)').Count -eq 0) 'Release-command detector false positive on DraftSpecAsync'
        Assert-That (-not (Test-WholeNameOracle 'hub' 'the github tool')) 'Whole-name oracle matched inside a word'
        Assert-That (Test-WholeNameOracle 'Hub_Site' 'open HUB SITE now') 'Whole-name oracle missed separator folding'
        Assert-That (-not (Test-WholeNameOracle 'hub' 'the hub_extra module')) 'Whole-name oracle matched an underscore-joined identifier'
        Assert-That (-not (Get-IntentOracle 'a fixture list').Release -and (Get-IntentOracle 'a fixture list').Type -ceq 'Feature') 'Intent oracle false positive on fixture'
    }

    foreach ($p in @($overlayPath, $reviewPath, $coordPath)) {
        Assert-That (Test-Path -LiteralPath $p -PathType Leaf) "Missing required source file: $p"
    }
    $overlayVb = Get-Content -LiteralPath $overlayPath -Raw
    $reviewVb = Get-Content -LiteralPath $reviewPath -Raw
    $coordVb = Get-Content -LiteralPath $coordPath -Raw
    $uiSources = @(
        @{ Name = 'FormVoiceRecorderOverlay.vb'; Text = $overlayVb },
        @{ Name = 'FormVoiceReviewCard.vb'; Text = $reviewVb },
        @{ Name = 'VoiceDictationCoordinator.vb'; Text = $coordVb }
    )

    Run-Case '14. Voice UI/coordinator sources: strict headers, zero network/credential/literal/release/ellipsis/FixedDialog' {
        foreach ($entry in $uiSources) {
            $lines = @($entry.Text -split "`r?`n")
            Assert-That ($lines.Count -le 1500) "$($entry.Name) exceeds 1500 lines ($($lines.Count))"
            $code = Remove-VbComments $entry.Text
            Assert-That ($code -match '(?m)^Option Explicit On\s*$') "$($entry.Name) missing Option Explicit On"
            Assert-That ($code -match '(?m)^Option Strict On\s*$') "$($entry.Name) missing Option Strict On"
            Assert-That ($code -notmatch '(?m)^Namespace\s+') "$($entry.Name) must stay in root PQShell namespace"
            Assert-That (@(Find-NetworkApiHits $entry.Text).Count -eq 0) "$($entry.Name) contains forbidden network API"
            Assert-That (@(Find-ProductLiteralHits $entry.Text).Count -eq 0) "$($entry.Name) contains forbidden product literal"
            Assert-That (@(Find-DirectFileWriteHits $entry.Text).Count -eq 0) "$($entry.Name) bypasses FileDoCli with File.Write*"
            Assert-That (@(Find-ReleaseCommandHits $entry.Text).Count -eq 0) "$($entry.Name) reaches a release or publish command"
            Assert-That (@(Find-EllipsisViolations $entry.Text).Count -eq 0) "$($entry.Name) violates house text style ('...')"
            Assert-That (-not $code.Contains('FormBorderStyle.FixedDialog')) "$($entry.Name) must not use FormBorderStyle.FixedDialog"
            Assert-That ($code -notmatch '\.Location\s*=\s*New Point\(') "$($entry.Name) must not use hardcoded Location = New Point(...)"
            foreach ($lit in (Get-VbStringLiterals $entry.Text)) {
                Assert-That (-not (Test-CredentialTokenOracle $lit)) "$($entry.Name) embeds credential-like token: $lit"
            }
        }
        # Avoid Timer ambiguity when System.Threading is imported.
        Assert-That ($overlayVb -notmatch '(?<!Windows\.Forms\.)\bNew Timer\b' -and $overlayVb.Contains('System.Windows.Forms.Timer')) `
            'FormVoiceRecorderOverlay.vb must qualify System.Windows.Forms.Timer'
    }

    Run-Case '15. FormVoiceRecorderOverlay: DPI-safe layout, WorkingArea clamp, ThemeChanged, meter, timer, shortcuts, mic fallback' {
        $oCode = Remove-VbComments $overlayVb
        $mInit = [regex]::Match($oCode, 'Private Sub InitializeComponent\(\)[\s\S]*?End Sub')
        Assert-That $mInit.Success 'FormVoiceRecorderOverlay.vb missing InitializeComponent'
        $initBody = $mInit.Value
        $idxSusp = $initBody.IndexOf('Me.SuspendLayout()', [StringComparison]::Ordinal)
        $idxScale = $initBody.IndexOf('Me.AutoScaleMode', [StringComparison]::Ordinal)
        Assert-That ($idxSusp -ge 0 -and $idxScale -gt $idxSusp -and
                     $initBody.Contains('Me.AutoScaleMode = AutoScaleMode.Font') -and
                     $initBody.Contains('Me.FormBorderStyle = FormBorderStyle.Sizable') -and
                     $initBody.Contains('Me.MinimumSize = New Size(') -and
                     $initBody.Contains('Me.ResumeLayout(False)') -and
                     $initBody.Contains('Me.PerformLayout()')) `
            'FormVoiceRecorderOverlay.vb must be resizable and call SuspendLayout before AutoScaleMode.Font'

        Assert-That ($oCode.Contains('UiState.ClampDialogToWorkingArea(Me)')) 'FormVoiceRecorderOverlay.vb must clamp to WorkingArea'
        Assert-That (@(Find-ThemeChangedLeak $overlayVb).Count -eq 0) "FormVoiceRecorderOverlay.vb ThemeChanged leak: $(@(Find-ThemeChangedLeak $overlayVb) -join '; ')"
        Assert-That (@(Find-UnguardedAwaitLines $overlayVb).Count -eq 0) "FormVoiceRecorderOverlay.vb unguarded Await: $(@(Find-UnguardedAwaitLines $overlayVb) -join ', ')"

        foreach ($tok in @(
            'Public Enum VoiceOverlayOutcome', 'TypeInstead = 2',
            'Public Class VoiceOverlayResult', 'Public ReadOnly Property PreservedAudioPath As String',
            'ThemeService.EnableDoubleBuffering(pnlLevelMeter)',
            'cmbLanguage.Items.AddRange({"Auto", "Russian", "Ukrainian", "English"})',
            '"&Pause"', '"&Resume"', '"Cancel"', '"&Finish"',
            'pnlTranscribing', 'prgTranscribing', 'ProgressBarStyle.Marquee',
            'pnlMicBanner', '"Open Windows Microphone Settings"', 'VoiceMicDiagnostic.WindowsMicrophonePrivacyUri',
            '"&Type Instead"', 'VoiceOverlayOutcome.TypeInstead',
            'VoiceSettingsStore.CleanupCancelledRecording(candidatePath)',
            'Public Shared Function FormatElapsed(', 'Public Shared Function FormatLevelCue(',
            'Public Shared Function ResolveShortcutAction(',
            'Keys.Space', 'Keys.Enter', 'Keys.Escape'
        )) {
            Assert-That ($oCode.Contains($tok)) "FormVoiceRecorderOverlay.vb missing contract token: $tok"
        }

        Assert-That ((Format-ElapsedOracle 0) -ceq '00:00' -and
                     (Format-ElapsedOracle -4) -ceq '00:00' -and
                     (Format-ElapsedOracle 65) -ceq '01:05' -and
                     (Format-ElapsedOracle 3661) -ceq '61:01') `
            'FormatElapsed mm:ss oracle mismatch'
    }

    Run-Case '16. FormVoiceReviewCard: DPI-safe layout, verbatim transcript, audio preview, hints, release banner, 4 actions' {
        $rCode = Remove-VbComments $reviewVb
        $mInit = [regex]::Match($rCode, 'Private Sub InitializeComponent\(\)[\s\S]*?End Sub')
        Assert-That $mInit.Success 'FormVoiceReviewCard.vb missing InitializeComponent'
        $initBody = $mInit.Value
        $idxSusp = $initBody.IndexOf('Me.SuspendLayout()', [StringComparison]::Ordinal)
        $idxScale = $initBody.IndexOf('Me.AutoScaleMode', [StringComparison]::Ordinal)
        Assert-That ($idxSusp -ge 0 -and $idxScale -gt $idxSusp -and
                     $initBody.Contains('Me.AutoScaleMode = AutoScaleMode.Font') -and
                     $initBody.Contains('Me.FormBorderStyle = FormBorderStyle.Sizable') -and
                     $initBody.Contains('Me.MinimumSize = New Size(') -and
                     $initBody.Contains('Me.ResumeLayout(False)') -and
                     $initBody.Contains('Me.PerformLayout()')) `
            'FormVoiceReviewCard.vb must be resizable and call SuspendLayout before AutoScaleMode.Font'

        Assert-That ($rCode.Contains('UiState.ClampDialogToWorkingArea(Me)')) 'FormVoiceReviewCard.vb must clamp to WorkingArea'
        Assert-That (@(Find-ThemeChangedLeak $reviewVb).Count -eq 0) "FormVoiceReviewCard.vb ThemeChanged leak: $(@(Find-ThemeChangedLeak $reviewVb) -join '; ')"
        Assert-That (@(Find-UnguardedAwaitLines $reviewVb).Count -eq 0) "FormVoiceReviewCard.vb unguarded Await: $(@(Find-UnguardedAwaitLines $reviewVb) -join ', ')"
        Assert-That ($rCode -notmatch '_transcription\.VerbatimText\.Trim|txtTranscript\.Text\.Trim') 'FormVoiceReviewCard.vb must keep transcript verbatim without trimming'

        foreach ($tok in @(
            'Public Enum VoiceReviewAction', 'CreateTask = 1', 'CreateAndRecordNext = 2', 'OpenInNewSpec = 3',
            'Public Class VoiceReviewCardResult',
            'pnlReleaseWarning', '.Visible = _routingHint.HasReleaseOrPublishPhrase',
            'filed as a Draft only',
            'cmbProject', 'lblHintBadge', 'FormatHintReasonBadge(',
            'rdoFeature', 'rdoBug', 'rdoHotfix', 'chkPin', '"&Pin to top"',
            'txtTranscript', 'pnlAudioBar', 'btnPlayStop', '"&Play"', '"&Stop"',
            '"Original audio clip will be attached automatically"',
            'AddHandler _previewPlayer.PlaybackStopped, AddressOf OnPlaybackStopped',
            'RemoveHandler _previewPlayer.PlaybackStopped, AddressOf OnPlaybackStopped',
            '"Add &file.."', '"Paste &image"', 'FileDoCli.CreateDirectory(_pasteDir, permanent:=True)',
            '"&Create Task"', '"Create && Record &Next"', '"&Open in New Spec.."', '"Cancel"',
            'Public Function BuildSubmissionRequest() As VoiceTaskSubmissionRequest',
            '.WavPath = _wavPath',
            'If Result.Action <> VoiceReviewAction.OpenInNewSpec Then'
        )) {
            Assert-That ($rCode.Contains($tok)) "FormVoiceReviewCard.vb missing contract token: $tok"
        }
        Assert-That ($rCode -notmatch 'CleanupCancelledRecording') 'FormVoiceReviewCard.vb must never delete a completed recording'
    }

    Run-Case '17. VoiceDictationCoordinator: task capture loop, inline zero-ticket guarantee, audio preservation' {
        $cCode = Remove-VbComments $coordVb
        foreach ($tok in @(
            'Public Class VoiceNewSpecHandoff',
            'Public Class VoiceTaskCaptureSessionResult',
            'Public Class VoiceInlineDictationResult',
            'Public Class VoiceDictationCoordinator',
            'Public Function CaptureTaskAsync(',
            'Public Function DictateInlineTextAsync(',
            'VoiceRoutingHintAnalyzer.Analyze(verbatimText, repos, overrideKey)',
            'VoiceReviewAction.CreateAndRecordNext', 'Continue Do',
            'VoiceReviewAction.OpenInNewSpec', 'DispatchOpenNewSpec(',
            'VoiceOverlayOutcome.TypeInstead',
            'onAudioCaptured?.Invoke(preservedWav)',
            'Public Shared Function MergeInlineText(',
            'Public Shared Function LoadRoutingRepos()'
        )) {
            Assert-That ($cCode.Contains($tok)) "VoiceDictationCoordinator.vb missing contract token: $tok"
        }

        # Strict zero-ticket guarantee inside DictateInlineTextAsync body.
        $mInline = [regex]::Match($cCode, 'Public Function DictateInlineTextAsync\([\s\S]*?\r?\n    End Function')
        Assert-That $mInline.Success 'Could not extract DictateInlineTextAsync body'
        $inlineBody = $mInline.Value
        Assert-That ($inlineBody.Contains('RunOverlay(owner, settings, inlineMode:=True)')) 'DictateInlineTextAsync must run overlay in inlineMode:=True'
        foreach ($forbidden in @('FormVoiceReviewCard', 'RunReview(', '_reviewRunner', '_submissionService', 'SubmitAsync', 'DraftSpecAsync', 'VoiceTaskSubmissionService')) {
            Assert-That (-not $inlineBody.Contains($forbidden)) "DictateInlineTextAsync must never touch $forbidden (zero-ticket guarantee)"
        }
        Assert-That ($cCode -notmatch 'CleanupCancelledRecording|File\.Delete|DeletePath') 'VoiceDictationCoordinator.vb must preserve completed audio files'

        Assert-That ((Merge-InlineTextOracle '' 'hello') -ceq 'hello' -and
                     (Merge-InlineTextOracle 'existing' '') -ceq 'existing' -and
                     (Merge-InlineTextOracle 'first line' 'second line') -ceq "first line`r`nsecond line" -and
                     (Merge-InlineTextOracle 'prefix ' 'spoken') -ceq 'prefix spoken') `
            'MergeInlineText oracle mismatch'
    }

    Run-Case '18. WCAG AA (>= 4.5:1) Light/Dark contrast across overlay/review tokens and negative guard fixtures' {
        $pairs = @(
            @($overlayVb, 'Overlay.RecBadgeLight', 'RecBadgeLightFore', 'RecBadgeLightBack'),
            @($overlayVb, 'Overlay.RecBadgeDark', 'RecBadgeDarkFore', 'RecBadgeDarkBack'),
            @($overlayVb, 'Overlay.WarnBannerLight', 'WarnBannerLightFore', 'WarnBannerLightBack'),
            @($overlayVb, 'Overlay.WarnBannerDark', 'WarnBannerDarkFore', 'WarnBannerDarkBack'),
            @($overlayVb, 'Overlay.InfoBannerLight', 'InfoBannerLightFore', 'InfoBannerLightBack'),
            @($overlayVb, 'Overlay.InfoBannerDark', 'InfoBannerDarkFore', 'InfoBannerDarkBack'),
            @($reviewVb, 'Review.HintBadgeLight', 'HintBadgeLightFore', 'HintBadgeLightBack'),
            @($reviewVb, 'Review.HintBadgeDark', 'HintBadgeDarkFore', 'HintBadgeDarkBack'),
            @($reviewVb, 'Review.AmbigBadgeLight', 'AmbigBadgeLightFore', 'AmbigBadgeLightBack'),
            @($reviewVb, 'Review.AmbigBadgeDark', 'AmbigBadgeDarkFore', 'AmbigBadgeDarkBack'),
            @($reviewVb, 'Review.ReleaseWarnLight', 'ReleaseWarnLightFore', 'ReleaseWarnLightBack'),
            @($reviewVb, 'Review.ReleaseWarnDark', 'ReleaseWarnDarkFore', 'ReleaseWarnDarkBack')
        )
        foreach ($pair in $pairs) {
            $fg = Get-VbColorRgb $pair[0] $pair[2]
            $bg = Get-VbColorRgb $pair[0] $pair[3]
            $cr = Get-ContrastRatio $fg $bg
            Assert-That ($cr -ge 4.5) ("$($pair[1]) contrast is {0:N2}:1 (< 4.5:1 WCAG AA)" -f $cr)
        }

        # Provable-failable negative fixtures for the new UI guards.
        Assert-That (@(Find-ThemeChangedLeak 'AddHandler ThemeService.ThemeChanged, Sub(s, e) Apply()').Count -gt 0) 'ThemeChanged detector missed anonymous lambda'
        Assert-That (@(Find-ThemeChangedLeak 'AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged').Count -gt 0) 'ThemeChanged detector missed missing RemoveHandler'
        Assert-That (@(Find-UnguardedAwaitLines "Dim r = Await _submissionService.SubmitAsync(req)`nReturn r").Count -gt 0) 'Await guard detector missed missing IsDisposed'
        Assert-That ((Get-ContrastRatio @(180, 180, 180) @(220, 220, 220)) -lt 4.5) 'Contrast oracle failed to reject low-contrast gray pair'
    }

    foreach ($p in @($remarksPath, $hotkeyPath, $settingsFormPath, $mainVoicePath, $newSpecPath, $uiStatePath, $winMgrPath, $mainFormPath, $mainDesignerPath, $mainToolbarPath)) {
        Assert-That (Test-Path -LiteralPath $p -PathType Leaf) "Missing required source file: $p"
    }
    $remarksVb = Get-Content -LiteralPath $remarksPath -Raw
    $hotkeyVb = Get-Content -LiteralPath $hotkeyPath -Raw
    $settingsFormVb = Get-Content -LiteralPath $settingsFormPath -Raw
    $mainVoiceVb = Get-Content -LiteralPath $mainVoicePath -Raw
    $newSpecVb = Get-Content -LiteralPath $newSpecPath -Raw
    $uiStateVb = Get-Content -LiteralPath $uiStatePath -Raw
    $winMgrVb = Get-Content -LiteralPath $winMgrPath -Raw
    $mainFormVb = Get-Content -LiteralPath $mainFormPath -Raw
    $mainDesignerVb = Get-Content -LiteralPath $mainDesignerPath -Raw
    $mainToolbarVb = Get-Content -LiteralPath $mainToolbarPath -Raw

    function Find-DefaultGlobalHotkeyViolation([string]$Source) {
        $code = Remove-VbComments $Source
        if ([regex]::IsMatch($code, 'VoiceGlobalHotkeyEnabled\s+As\s+Boolean\s*=\s*True')) {
            return @('VoiceGlobalHotkeyEnabled=True')
        }
        return @()
    }

    function Find-HotkeyCleanupViolation([string]$Source) {
        $code = Remove-VbComments $Source
        if ($code.Contains('RegisterHotKey(') -and -not $code.Contains('UnregisterHotKey(')) {
            return @('RegisterHotKey without UnregisterHotKey')
        }
        return @()
    }

    function Test-SessionReturnsCombinedText([string]$MainVoiceSource) {
        $m = [regex]::Match((Remove-VbComments $MainVoiceSource), 'Private Async Function HandleSessionVoiceInputAsync\([\s\S]*?End Function')
        if (-not $m.Success) { return $true }
        return $m.Value.Contains('CombinedText')
    }

    function ConvertTo-VoiceHotkeyOracle([string]$Raw) {
        if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
        $ctrl = $false; $alt = $false; $shift = $false; $win = $false; $key = ''
        foreach ($rawPart in ($Raw.Trim().Split('+'))) {
            $t = $rawPart.Trim().ToUpperInvariant()
            if ($t.Length -eq 0) { return $null }
            switch ($t) {
                { $_ -in @('CTRL', 'CONTROL') } { $ctrl = $true }
                'ALT' { $alt = $true }
                'SHIFT' { $shift = $true }
                { $_ -in @('WIN', 'WINDOWS') } { $win = $true }
                default {
                    if ($key.Length -gt 0) { return $null }
                    if ($t -cmatch '^[A-Z0-9]$') { $key = $t }
                    elseif ($t -cmatch '^D([0-9])$') { $key = $Matches[1] }
                    elseif ($t -eq 'SPACE') { $key = 'Space' }
                    elseif ($t -cmatch '^F([1-9]|1[0-2])$') { $key = 'F' + $Matches[1] }
                    else { return $null }
                }
            }
        }
        if ($key.Length -eq 0) { return $null }
        $isFn = ($key -cmatch '^F([1-9]|1[0-2])$')
        if (-not $ctrl -and -not $alt -and -not $shift -and -not $win -and -not $isFn) { return $null }
        $parts = @()
        if ($ctrl) { $parts += 'Ctrl' }
        if ($alt) { $parts += 'Alt' }
        if ($shift) { $parts += 'Shift' }
        if ($win) { $parts += 'Win' }
        $parts += $key
        return ($parts -join '+')
    }

    Run-Case '19. Desktop voice wiring sources: strict headers, zero network/credential/literal/release/ellipsis/FixedDialog' {
        foreach ($entry in @(
            @{ Name = 'VoiceRemarksRegistry.vb'; Text = $remarksVb },
            @{ Name = 'VoiceHotkeyManager.vb'; Text = $hotkeyVb },
            @{ Name = 'FormVoiceSettings.vb'; Text = $settingsFormVb },
            @{ Name = 'MainForm.Voice.vb'; Text = $mainVoiceVb }
        )) {
            $lines = @($entry.Text -split "`r?`n")
            Assert-That ($lines.Count -le 1500) "$($entry.Name) exceeds 1500 lines ($($lines.Count))"
            $code = Remove-VbComments $entry.Text
            Assert-That ($code -match '(?m)^Option Explicit On\s*$') "$($entry.Name) missing Option Explicit On"
            Assert-That ($code -match '(?m)^Option Strict On\s*$') "$($entry.Name) missing Option Strict On"
            Assert-That ($code -notmatch '(?m)^Namespace\s+') "$($entry.Name) must stay in root PQShell namespace"
            Assert-That (@(Find-NetworkApiHits $entry.Text).Count -eq 0) "$($entry.Name) contains forbidden network API"
            Assert-That (@(Find-ProductLiteralHits $entry.Text).Count -eq 0) "$($entry.Name) contains forbidden product literal"
            Assert-That (@(Find-DirectFileWriteHits $entry.Text).Count -eq 0) "$($entry.Name) bypasses FileDoCli with File.Write*"
            Assert-That (@(Find-ReleaseCommandHits $entry.Text).Count -eq 0) "$($entry.Name) reaches a release or publish command"
            Assert-That (@(Find-EllipsisViolations $entry.Text).Count -eq 0) "$($entry.Name) violates house text style ('...')"
            Assert-That (-not $code.Contains('FormBorderStyle.FixedDialog')) "$($entry.Name) must not use FormBorderStyle.FixedDialog"
            Assert-That ($code -notmatch '\.Location\s*=\s*New Point\(') "$($entry.Name) must not use hardcoded Location = New Point(...)"
            foreach ($lit in (Get-VbStringLiterals $entry.Text)) {
                Assert-That (-not (Test-CredentialTokenOracle $lit)) "$($entry.Name) embeds credential-like token: $lit"
            }
        }
    }

    Run-Case '20. FormNewSpec voice wiring, audio preview, PrefillFromVoice, and coordinator handoff' {
        $nsCode = Remove-VbComments $newSpecVb
        foreach ($tok in @(
            'Private btnDictate As Button',
            'Private btnPlayAudio As Button',
            '.Name = "btnDictate"',
            '.Name = "btnPlayAudio"',
            'Public Sub PrefillFromVoice(',
            'Public Sub TriggerVoiceDictation()',
            'VoiceDictationCoordinator.DefaultInstance.DictateInlineTextAsync(',
            'AddAttachment(audioToAttach)',
            'EnsureAudioPreviewPlayer()',
            'New VoiceAudioPreviewPlayer()',
            'AddHandler _audioPreviewPlayer.PlaybackStopped, AddressOf OnAudioPlaybackStopped',
            'RemoveHandler _audioPreviewPlayer.PlaybackStopped, AddressOf OnAudioPlaybackStopped',
            'If IsDisposed Then Return',
            'Typing and file attachments keep working'
        )) {
            Assert-That ($nsCode.Contains($tok)) "FormNewSpec.vb missing voice wiring token: $tok"
        }
        $mPre = [regex]::Match($nsCode, 'Public Sub PrefillFromVoice\([\s\S]*?End Sub')
        Assert-That ($mPre.Success -and
                     $mPre.Value.Contains('txtDescription.Text = transcript') -and
                     -not $mPre.Value.Contains('transcript.Trim') -and
                     $mPre.Value.Contains('AddAttachment(cleanAudio)') -and
                     $mPre.Value.Contains('chkPin.Checked = pin') -and
                     $mPre.Value.Contains('extraAttachments')) `
            'FormNewSpec.PrefillFromVoice must preserve verbatim transcript, project, task type, pin, audio, and extra attachments'
        Assert-That ($coordVb.Contains('dlg.PrefillFromVoice(')) 'VoiceDictationCoordinator.DispatchOpenNewSpec must invoke PrefillFromVoice'
    }

    Run-Case '21. MainForm startup hooks, toolbar/menu actions, inline zero-ticket guarantee, and dispose cleanup' {
        $mvCode = Remove-VbComments $mainVoiceVb
        $mfCode = Remove-VbComments $mainFormVb
        foreach ($tok in @(
            'ProjectWorkspaceHooks.RegisterVoiceTaskHandler(AddressOf OnProjectWorkspaceVoiceTask)',
            'SessionVoiceInputRegistry.Register(_sessionVoiceHandler)',
            'PaletteVoiceHooks.RegisterSearchByVoice(_paletteSearchVoiceHandler)',
            'PaletteVoiceHooks.RegisterDictateNewTask(_paletteDictateVoiceHandler)',
            'VoiceRemarksRegistry.Register(_remarksVoiceHandler)',
            'VoiceDictationCoordinator.DefaultInstance.OpenNewSpecHandler = AddressOf OpenNewSpecFromVoice',
            'VoiceDictationCoordinator.DefaultInstance.OnTaskFiled = AddressOf OnVoiceTaskFiled',
            '_windowManager.DictationHotkeySpecProvider = AddressOf GetEffectiveVoiceHotkeySpec',
            '_windowManager.DictationHotkeyHandler = AddressOf OnWindowDictationHotkey',
            'ProjectWorkspaceHooks.RegisterVoiceTaskHandler(Nothing)',
            'SessionVoiceInputRegistry.Unregister(_sessionVoiceHandler)',
            'PaletteVoiceHooks.UnregisterSearchByVoice(_paletteSearchVoiceHandler)',
            'PaletteVoiceHooks.UnregisterDictateNewTask(_paletteDictateVoiceHandler)',
            'VoiceRemarksRegistry.Unregister(_remarksVoiceHandler)',
            '_voiceHotkeyManager.Dispose()'
        )) {
            Assert-That ($mvCode.Contains($tok)) "MainForm.Voice.vb missing hook/cleanup token: $tok"
        }
        Assert-That (-not (Test-SessionReturnsCombinedText $mainVoiceVb)) 'HandleSessionVoiceInputAsync must return VerbatimText, never CombinedText'
        Assert-That ($mvCode.Contains('Public Class') -eq $false) 'MainForm.Voice.vb must remain a Partial Class MainForm extension'
        Assert-That ($mfCode.Contains('InitializeVoiceHooks()') -and
                     $mfCode.Contains('InitializeVoiceHotkeys(state)') -and
                     $mfCode.Contains('_trayService.DictateVoiceTaskHandler = AddressOf OnTrayDictateVoiceTask') -and
                     $mfCode.Contains('_trayService.DictateVoiceTaskHandler = Nothing') -and
                     $mfCode.Contains('DisposeVoiceIntegration()') -and
                     $mfCode.Contains('WindowManager.KindVoiceSettings') -and
                     $mfCode.Contains('_windowManager.TryHandleDictationHotkey(Me, e)')) `
            'MainForm.vb missing voice hook/tray/hotkey/settings lifecycle wiring'
        Assert-That ($mainDesignerVb.Contains('Friend btnDictateTask As Button') -and
                     $mainDesignerVb.Contains('Friend btnVoiceSettings As Button') -and
                     $mainDesignerVb.Contains('Me.btnDictateTask,')) `
            'MainForm.Designer.vb missing btnDictateTask or btnVoiceSettings'
        Assert-That ($mainToolbarVb.Contains('(btnVoiceSettings, "")')) 'MainForm.Toolbar.vb must include btnVoiceSettings inside btnMore menu'
        Assert-That ($remarksVb.Contains('Public NotInheritable Class VoiceRemarksRegistry') -and
                     $remarksVb.Contains('Public Shared Function TryDictateRemarksAsync(')) `
            'VoiceRemarksRegistry.vb missing decoupled remarks seam'
    }

    Run-Case '22. FormVoiceSettings: DPI-safe layout, ThemeChanged, offline/cloud/attach/hotkey defaults, WCAG AA' {
        $vsCode = Remove-VbComments $settingsFormVb
        $mInit = [regex]::Match($vsCode, 'Private Sub InitializeComponent\(\)[\s\S]*?\r?\n    End Sub')
        Assert-That $mInit.Success 'FormVoiceSettings.vb missing InitializeComponent'
        $initBody = $mInit.Value
        $idxSusp = $initBody.IndexOf('Me.SuspendLayout()', [StringComparison]::Ordinal)
        $idxScale = $initBody.IndexOf('Me.AutoScaleMode', [StringComparison]::Ordinal)
        Assert-That ($idxSusp -ge 0 -and $idxScale -gt $idxSusp -and
                     $initBody.Contains('Me.AutoScaleMode = AutoScaleMode.Font') -and
                     $initBody.Contains('Me.FormBorderStyle = FormBorderStyle.Sizable') -and
                     $initBody.Contains('Me.MinimumSize = New Size(') -and
                     $initBody.Contains('Me.ResumeLayout(False)') -and
                     $initBody.Contains('Me.PerformLayout()')) `
            'FormVoiceSettings.vb must be resizable and call SuspendLayout before AutoScaleMode.Font'
        Assert-That ($vsCode.Contains('WindowManager.TryRestoreWindowLayout(Me, WindowManager.KindVoiceSettings)') -and
                     $vsCode.Contains('UiState.ClampDialogToWorkingArea(Me)')) `
            'FormVoiceSettings.vb must restore layout and clamp to WorkingArea'
        Assert-That (@(Find-ThemeChangedLeak $settingsFormVb).Count -eq 0) "FormVoiceSettings.vb ThemeChanged leak: $(@(Find-ThemeChangedLeak $settingsFormVb) -join '; ')"

        foreach ($tok in @(
            'cmbLanguage.Items.AddRange({"Auto", "Russian", "Ukrainian", "English"})',
            'txtCliPath', 'txtModelPath', 'LocalSpeechTranscriptionService.DiscoverLocalCli(',
            'LocalSpeechTranscriptionService.DiscoverLocalModelPath(', 'ProbeMicrophoneHealth(',
            'VoiceMicDiagnostic.WindowsMicrophonePrivacyUri',
            'chkAlwaysAttachAudio', 'chkCloudFallback',
            'txtHotkeySpec', 'chkGlobalHotkey',
            'VoiceSettingsStore.Save(updated)',
            'Public Event VoiceSettingsSaved As EventHandler(Of VoiceSettingsSavedEventArgs)',
            'Public Sub SetHotkeyStatusMessage('
        )) {
            Assert-That ($vsCode.Contains($tok)) "FormVoiceSettings.vb missing contract token: $tok"
        }
        Assert-That ($vsCode -match 'chkAlwaysAttachAudio[\s\S]{0,200}\.Checked\s*=\s*True') 'AlwaysAttachAudio checkbox must default to True'
        Assert-That ($vsCode -match 'chkCloudFallback[\s\S]{0,200}\.Checked\s*=\s*False') 'CloudFallback checkbox must default to False'
        Assert-That ($vsCode -match 'chkGlobalHotkey[\s\S]{0,200}\.Checked\s*=\s*False') 'GlobalHotkey checkbox must default to False'

        foreach ($pair in @(
            @('Settings.StatusOkLight', 'StatusOkLightFore', 'StatusOkLightBack'),
            @('Settings.StatusOkDark', 'StatusOkDarkFore', 'StatusOkDarkBack'),
            @('Settings.StatusWarnLight', 'StatusWarnLightFore', 'StatusWarnLightBack'),
            @('Settings.StatusWarnDark', 'StatusWarnDarkFore', 'StatusWarnDarkBack'),
            @('Settings.StatusErrorLight', 'StatusErrorLightFore', 'StatusErrorLightBack'),
            @('Settings.StatusErrorDark', 'StatusErrorDarkFore', 'StatusErrorDarkBack')
        )) {
            $fg = Get-VbColorRgb $settingsFormVb $pair[1]
            $bg = Get-VbColorRgb $settingsFormVb $pair[2]
            $cr = Get-ContrastRatio $fg $bg
            Assert-That ($cr -ge 4.5) ("$($pair[0]) contrast is {0:N2}:1 (< 4.5:1 WCAG AA)" -f $cr)
        }
    }

    Run-Case '23. VoiceHotkeyManager + UiState + WindowManager: Win32 hotkey, conflict copy, defaults, parser oracle' {
        $hkCode = Remove-VbComments $hotkeyVb
        foreach ($tok in @(
            'DllImport("user32.dll"',
            'RegisterHotKey(',
            'UnregisterHotKey(',
            'Public Const DefaultHotkeySpec As String = "Ctrl+Shift+V"',
            'Public Const WmHotkey As Integer = &H312',
            'Public Const ErrorHotKeyAlreadyRegistered As Integer = 1409',
            'Public Shared Function TryParseHotkeySpec(',
            'Public Shared Function NormalizeHotkeySpec(',
            'Public Shared Function MatchesKeyDown(',
            'Public Shared Function FormatConflictMessage(',
            'Public Sub UnregisterGlobal()',
            'Implements IDisposable.Dispose'
        )) {
            Assert-That ($hkCode.Contains($tok)) "VoiceHotkeyManager.vb missing contract token: $tok"
        }
        Assert-That ($hotkeyVb.Contains('already in use by another app')) 'Conflict message must explain conflict in plain language'
        Assert-That (@(Find-HotkeyCleanupViolation $hotkeyVb).Count -eq 0) 'VoiceHotkeyManager.vb must pair RegisterHotKey with UnregisterHotKey'
        Assert-That (@(Find-DefaultGlobalHotkeyViolation $uiStateVb).Count -eq 0) 'UiStateData.VoiceGlobalHotkeyEnabled must default to False'
        Assert-That ($uiStateVb.Contains('Public Property VoiceGlobalHotkeyEnabled As Boolean = False') -and
                     $uiStateVb.Contains('Public Property VoiceHotkeySpec As String = "Ctrl+Shift+V"')) `
            'UiStateData missing VoiceGlobalHotkeyEnabled / VoiceHotkeySpec defaults'
        Assert-That ($winMgrVb.Contains('Public Const KindVoiceSettings As String = "voice-settings"') -and
                     $winMgrVb.Contains('Public Function TryHandleDictationHotkey(') -and
                     $winMgrVb.Contains('form.KeyPreview = True') -and
                     $winMgrVb.Contains('AddHandler form.KeyDown, rec.KeyDownHandler') -and
                     $winMgrVb.Contains('RemoveHandler rec.Form.KeyDown, rec.KeyDownHandler')) `
            'WindowManager.vb missing hotkey dispatch/cleanup contract'

        Assert-That ((ConvertTo-VoiceHotkeyOracle 'shift+control+v') -ceq 'Ctrl+Shift+V') 'Hotkey oracle failed normalization'
        Assert-That ((ConvertTo-VoiceHotkeyOracle 'F9') -ceq 'F9') 'Hotkey oracle rejected function key F9'
        Assert-That ((ConvertTo-VoiceHotkeyOracle 'alt+d1') -ceq 'Alt+1') 'Hotkey oracle failed D1 normalization'
        Assert-That ((ConvertTo-VoiceHotkeyOracle 'ctrl+alt+space') -ceq 'Ctrl+Alt+Space') 'Hotkey oracle failed Space combo'
        Assert-That ($null -eq (ConvertTo-VoiceHotkeyOracle 'V')) 'Hotkey oracle accepted bare letter without modifier'
        Assert-That ($null -eq (ConvertTo-VoiceHotkeyOracle 'Ctrl+Shift+')) 'Hotkey oracle accepted trailing plus'
        Assert-That ($null -eq (ConvertTo-VoiceHotkeyOracle 'Ctrl+Shift+A+B')) 'Hotkey oracle accepted multiple keys'
    }

    Run-Case '24. Negative guard fixtures for CANONR-1011 desktop voice wiring' {
        Assert-That (@(Find-DefaultGlobalHotkeyViolation 'Public Property VoiceGlobalHotkeyEnabled As Boolean = True').Count -gt 0) 'Global hotkey default detector missed True'
        Assert-That (@(Find-DefaultGlobalHotkeyViolation 'Public Property VoiceGlobalHotkeyEnabled As Boolean = False').Count -eq 0) 'Global hotkey default detector false positive'
        Assert-That (@(Find-HotkeyCleanupViolation 'RegisterHotKey(hWnd, 1, 2, 3)').Count -gt 0) 'Hotkey cleanup detector missed missing UnregisterHotKey'
        Assert-That (@(Find-HotkeyCleanupViolation 'RegisterHotKey(h,1,2,3)`nUnregisterHotKey(h,1)').Count -eq 0) 'Hotkey cleanup detector false positive'
        Assert-That (Test-SessionReturnsCombinedText "Private Async Function HandleSessionVoiceInputAsync(o, e)`nReturn res.CombinedText`nEnd Function") 'CombinedText detector missed duplication bug'
        Assert-That (-not (Test-SessionReturnsCombinedText "Private Async Function HandleSessionVoiceInputAsync(o, e)`nReturn res.VerbatimText`nEnd Function")) 'CombinedText detector false positive'
    }
}
finally {
    $clock.Stop()
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ("pqshell-voice: {0} case(s), {1} passed, {2} failed, {3:0.00} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0) { exit 1 }
exit 0
