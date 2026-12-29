#requires -Version 7.0
<#
.SYNOPSIS
    Fast standalone checks for PQShell.Modern Lab Manager DTOs, passive readers, action service, coordinator, screenshot service, preview controller, theme adapter, and UI controllers (CANONR-1045, CANONR-1048, CANONR-1050, CANONR-1052).
.DESCRIPTION
    Compiles tools/harness/portfolio/gui/modern/Lab/*.cs with Add-Type (pure .NET via PQSHELL_LAB_CORE_ONLY,
    zero WPF, zero network, zero real subprocess launches) and exercises throwaway scratch portfolio directories.
    Cases:
      1  sources inventory, enum/DTO/interface reflection, and pure-.NET Add-Type compile
      2  stage.json parsing (single object, {stages:[...]} with defaults, bare array),
         cached probe merge, owner-hold override, duplicate/bad entry isolation, non-waking state
      3  device leases passive read: owner-hold, Mine vs Holder, ForeignLive, ForeignStale
         (45 min quiet, 120 min ceiling, 10 min dead-owner grace), Undetermined, StaleLeases,
         non-locking shared read, and zero auto-purge
      4  resource tokens: default caps, repos.json/registry.json caps, live vs stale PIDs,
         holders metadata, StaleCount, max(tokenFiles, liveLeases) for emulator/stage, zero delete
      5  Android devices, emulators, and browser profiles: android-device JSON, adb devices -l,
         USB vs Wi-Fi vs emulator, watch vs phone, merged deduplication, leased-only avd, browser:*
      6  delivered Android APKs: LATEST + *.apk + .sha256 sidecar + .sza-profile.json android block
         packageId/debugPackageId selection and path-traversal rejection
      7  warning isolation & zero unhandled exceptions (missing stage.json, adb missing, empty delivery,
         malformed JSON across stage, leases, tokens, registry, profile, and node map)
      8  static pure-.NET / read-only / zero-network / zero-process / zero-destructive / portability /
         house-style guards with negative self-checks
      9  Owner Hold write/default reason, ForeignLive refusal vs confirmed override, toggle OFF guard
     10  Sweep Stale delegation to device-lease.ps1 -Verb Sweep -Json, never auto-purged on refresh
     11  WakeStageAsync & SleepStageAsync (owner-hold/foreign refusal, Rest vs release, viewer reporting)
     12  CheckStageHealthAsync parsing into cached probe metadata & refusing owner-hold without CLI call
     13  RestAllIdleTargetsAsync rested vs skipped leased vs viewer-blocked summary & probe cache update
     14  InstallAndLaunchApkAsync validation, safety guards, install->start sequencing, stop on failure
     15  LabCoordinator stamp-gated refresh, single-flight guard, and idempotent Dispose
     16  LabScreenshotService Windows stage shot & Android picture CLI args, PNG metadata, ANSI strip, FLAG_SECURE
     17  LabScreenshotService non-waking refusals (Sleeping, Offline, Unreachable, BrowserProfiles, avd:*, OwnerHeld)
     18  LabScreenshotService single-flight concurrency guard per target
     19  LabPreviewController default-OFF 5s auto-preview timer lifecycle, non-overlap, and auto-pause triggers
     20  LabScreenshotService bounded temp-file pruning and Dispose cleanup
     21  SaveImageToFile atomic .png copy/validation and LabPreviewController Save/Copy helpers
     22  LabThemeAdapter token compliance (light/dark/contrast, KnownUiKitRoles, PqKitGlyphs), badges & formatters
     23  static W2/W3/W8 UI guard, zero hex, house style, zero destructive Android verbs & WPF wiring checks
     24  LabResourceStripController token chips, tooltips, stale counter, Sweep Stale, Refresh & Rest Idle
     25  LabTargetCardListController grouping, filter chips, warning banner, Owner Hold gating, Health & APK dropdown
     26  LabManagerViewController master-detail sync, collapsible preview width clamp, default-OFF 5 s auto-preview, Copy/Save & error states
     27  LabShellBadgeFormatter counts/tones, LabRemoteHookAdapter in-process RemoteBridge hooks & LabManagerPanelModule wiring (CANONR-1053)
     29  stage.json hosts / Computers card group, stage capacity exclusion, windows-host.ps1 check-only allowlist & guards (CANONR-1340)
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$srcDir = Join-Path $root 'tools\harness\portfolio\gui\modern\Lab'
$dataSrc = Join-Path $root 'tools\harness\portfolio\gui\modern\Data'
$surfacesDir = Join-Path $root 'tools\harness\portfolio\gui\modern\Surfaces'
$script:failed = 0
$script:cases = 0
$clock = [Diagnostics.Stopwatch]::StartNew()

function Assert-Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    $script:cases++
    if ($Ok) {
        "PASS $Name"
    }
    else {
        $suffix = if ($Detail) { " ($Detail)" } else { '' }
        "FAIL $Name$suffix"
        $script:failed++
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) "pqshell-lab-manager-$PID"
$null = New-Item -ItemType Directory -Force $scratch

function New-ScratchDir([string]$Name) {
    $p = Join-Path $scratch $Name
    $null = New-Item -ItemType Directory -Force $p
    return $p
}

function Write-Utf8([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not [IO.Directory]::Exists($dir)) {
        $null = [IO.Directory]::CreateDirectory($dir)
    }
    [IO.File]::WriteAllText($Path, $Content, [Text.UTF8Encoding]::new($false))
}

function Remove-CSharpComments([string]$Code) {
    $noBlock = [regex]::Replace($Code, '(?s)/\*.*?\*/', '')
    return [regex]::Replace($noBlock, '(?m)//.*$', '')
}

try {
    # ---- 1: sources inventory and pure-.NET compile ----
    $sources = @([IO.Directory]::GetFiles($srcDir, '*.cs') | Sort-Object)
    $expected = 'ILabManagerFeed.cs,LabControlService.cs,LabCoordinator.cs,LabInventoryReader.cs,LabManagerPanelModule.cs,LabManagerView.cs,LabModels.cs,LabPreviewController.cs,LabResourceStripControl.cs,LabScreenshotService.cs,LabTargetCardListControl.cs,LabThemeAdapter.cs'
    $actual = ($sources | ForEach-Object { [IO.Path]::GetFileName($_) } | Sort-Object) -join ','
    Assert-Check '1.1 sources inventory' ($actual -ceq $expected) "expected=$expected actual=$actual"

    $surfaceSources = @(
        (Join-Path $dataSrc 'PqCheckout.cs'),
        (Join-Path $surfacesDir 'IRichSurfaceHost.cs'),
        (Join-Path $surfacesDir 'ImagePreviewModel.cs')
    )
    $compileDir = Join-Path $scratch 'cs'
    $null = [IO.Directory]::CreateDirectory($compileDir)
    $stagedSources = [Collections.Generic.List[string]]::new()
    foreach ($sp in ($surfaceSources + $sources)) {
        $dest = Join-Path $compileDir ([IO.Path]::GetFileName($sp))
        Write-Utf8 $dest ("#define PQSHELL_LAB_CORE_ONLY`n" + [IO.File]::ReadAllText($sp))
        $stagedSources.Add($dest)
    }
    $savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
    $env:PQSHELL_FILEDO_DISABLE = '1'
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $root -ScratchDir $scratch
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $root
    $stagedSources.Add($feSupport.BridgeSourcePath)
    $refs = @(
        'System.Text.Json',
        'System.Text.RegularExpressions',
        'System.Collections',
        'System.Linq',
        'System.Runtime',
        'System.Memory',
        'System.Text.Encoding.Extensions',
        'System.Runtime.Extensions',
        'System.IO.FileSystem',
        'System.ObjectModel',
        'System.Diagnostics.Process',
        'System.ComponentModel.Primitives',
        'Microsoft.Win32.Primitives',
        'System.Threading',
        'System.Threading.Tasks',
        'netstandard'
    ) + $feSupport.ExtraRefs + $atomicSupport.ExtraRefs
    $timerStubPath = Join-Path $compileDir 'LabTestStubTimerFactory.cs'
    Write-Utf8 $timerStubPath @'
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Lab;
public sealed class LabTestStubTimerFactory : ILabPreviewTimerFactory
{
    public sealed class Entry : IDisposable
    {
        public TimeSpan Delay;
        public Action Callback;
        public bool Disposed;
        public void Dispose() { Disposed = true; }
        public void Fire() { if (!Disposed) { Disposed = true; Callback(); } }
    }
    public readonly List<Entry> Entries = new List<Entry>();
    public IDisposable ScheduleOnce(TimeSpan delay, Action callback)
    {
        var e = new Entry { Delay = delay, Callback = callback };
        Entries.Add(e);
        return e;
    }
}
public sealed class LabTestStubConfirmer : ILabForeignOverrideConfirmer
{
    public bool Answer;
    public int CallCount;
    public LabForeignOverridePrompt LastPrompt;
    public Task<bool> ConfirmForeignOverrideAsync(LabForeignOverridePrompt prompt, CancellationToken ct = default)
    {
        CallCount++;
        LastPrompt = prompt;
        return Task.FromResult(Answer);
    }
}
'@
    $stagedSources.Add($timerStubPath)
    Add-Type -Path @($stagedSources) -ReferencedAssemblies $refs -IgnoreWarnings

    $ReaderType = [PQShell.Modern.Lab.LabInventoryReader]
    $OptionsType = [PQShell.Modern.Lab.LabInventoryReadOptions]
    $ProbeType = [PQShell.Modern.Lab.LabStageProbeMetadata]
    $GroupEnum = [PQShell.Modern.Lab.LabTargetGroup]
    $StateEnum = [PQShell.Modern.Lab.LabTargetState]
    $LivenessEnum = [PQShell.Modern.Lab.LabLeaseLiveness]
    $SnapshotType = [PQShell.Modern.Lab.LabInventorySnapshot]
    $FeedType = [PQShell.Modern.Lab.ILabManagerFeed]
    $ControlType = [PQShell.Modern.Lab.LabControlService]
    $CoordinatorType = [PQShell.Modern.Lab.LabCoordinator]
    $OutcomeEnum = [PQShell.Modern.Lab.LabActionOutcome]
    $ScreenshotServiceType = [PQShell.Modern.Lab.LabScreenshotService]
    $PreviewControllerType = [PQShell.Modern.Lab.LabPreviewController]
    $ScreenshotResultType = [PQShell.Modern.Lab.LabScreenshotResult]
    $ImageSaveResultType = [PQShell.Modern.Lab.LabImageSaveResult]
    $ImageCopyResultType = [PQShell.Modern.Lab.LabImageCopyResult]

    $groupNames = ([Enum]::GetNames($GroupEnum) | Sort-Object) -join ','
    $stateNames = ([Enum]::GetNames($StateEnum) | Sort-Object) -join ','
    $livenessNames = ([Enum]::GetNames($LivenessEnum) | Sort-Object) -join ','

    $reader = $ReaderType::new()
    Assert-Check '1.2 pure-.NET Add-Type compile & enums & feed seam' (
        $null -ne $reader -and
        $groupNames -ceq 'AndroidDevices,BrowserProfiles,Computers,Emulators,WindowsStages' -and
        $stateNames -ceq 'Offline,Online,OwnerHeld,Running,Sleeping,Unknown,Unreachable' -and
        $livenessNames -ceq 'ForeignLive,ForeignStale,Free,Mine,OwnerHold,Undetermined' -and
        $null -ne $SnapshotType.GetProperty('StaleLeaseCount') -and
        $FeedType.IsAssignableFrom($CoordinatorType) -and
        $null -ne $ControlType.GetMethod('SetOwnerHoldAsync', [type[]]@([PQShell.Modern.Lab.LabOwnerHoldRequest], [Threading.CancellationToken])) -and
        $null -ne $OutcomeEnum -and
        $null -ne $ScreenshotServiceType.GetMethod('CaptureAsync', [type[]]@([PQShell.Modern.Lab.LabTargetCard], [Threading.CancellationToken])) -and
        $null -ne $ScreenshotServiceType.GetMethod('SaveImageToFile', [type[]]@([string], [string])) -and
        $null -ne $PreviewControllerType.GetProperty('AutoPreviewEnabled') -and
        $null -ne $ScreenshotResultType -and
        $null -ne $ImageSaveResultType -and
        $null -ne $ImageCopyResultType
    ) "groups=$groupNames states=$stateNames liveness=$livenessNames"

    $now = [DateTimeOffset]::Parse('2026-12-25T15:00:00+01:00', [Globalization.CultureInfo]::InvariantCulture)

    # ---- 2: stage.json parsing (all 3 shapes), cached probe merge, owner-hold override ----
    $c2Single = New-ScratchDir 'case2-single'
    Write-Utf8 (Join-Path $c2Single 'stage.json') '{"ssh":"stage-box","leaseKey":"node:stage1","root":"C:/SzaStage","width":1600,"height":900,"vm":"STAGING1"}'
    $snapSingle = $reader.Read($c2Single, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        DeliveryRoot = (Join-Path $c2Single 'no-delivery')
    })
    $st1 = @($snapSingle.Targets | Where-Object { $_.Group -eq $GroupEnum::WindowsStages })
    Assert-Check '2.1 stage.json single object' (
        $st1.Count -eq 1 -and
        $st1[0].Key -ceq 'node:stage1' -and
        $st1[0].DisplayName -ceq 'stage-box' -and
        $st1[0].VmName -ceq 'STAGING1' -and
        $st1[0].SshAlias -ceq 'stage-box' -and
        $st1[0].Resolution -ceq '1600x900' -and
        $st1[0].SupportsWakeSleep -eq $true -and
        $st1[0].SupportsScreenshot -eq $true -and
        $st1[0].SupportsApkInstall -eq $false -and
        $st1[0].State -eq $StateEnum::Unknown -and
        $st1[0].Diagnostic -match 'never wakes'
    ) "count=$($st1.Count) state=$(if ($st1.Count) { $st1[0].State })"

    $c2Pool = New-ScratchDir 'case2-pool'
    Write-Utf8 (Join-Path $c2Pool 'stage.json') @'
{
  "root": "C:/SzaStage",
  "width": 1920,
  "height": 1080,
  "stages": [
    { "name": "stage-a", "ssh": "win-a", "leaseKey": "node:A", "vm": "VM_A" },
    { "name": "stage-b", "ssh": "win-b", "leaseKey": "node:B", "width": 1280, "height": 720 },
    { "name": "stage-a", "ssh": "win-dup", "leaseKey": "node:DUP" },
    { "name": "bad-entry", "ssh": "win-bad" }
  ]
}
'@
    Write-Utf8 (Join-Path $c2Pool 'devices\node_B.json') (@{
        id = 'node:B'
        sessionId = 'owner-hold'
        reason = 'Manual testing'
        claimedAt = $now.AddHours(-5).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    $probes = [System.Collections.Generic.Dictionary[string, PQShell.Modern.Lab.LabStageProbeMetadata]]::new()
    $probes['node:A'] = [PQShell.Modern.Lab.LabStageProbeMetadata]@{
        StageKey = 'node:A'
        ObservedState = $StateEnum::Sleeping
        Resolution = '1920x1080'
        DisplayScale = '125%'
        FreeDiskText = '42.5 GB'
        Diagnostic = 'VM saved cleanly.'
        ProbedAt = $now.AddMinutes(-15)
    }
    $probes['node:B'] = [PQShell.Modern.Lab.LabStageProbeMetadata]@{
        StageKey = 'node:B'
        ObservedState = $StateEnum::Running
        Resolution = '1280x720'
        DisplayScale = '100%'
        FreeDiskText = '18.0 GB'
    }
    $snapPool = $reader.Read($c2Pool, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        DeliveryRoot = (Join-Path $c2Pool 'no-delivery')
        CachedStageProbes = $probes
    })
    $poolStages = @($snapPool.Targets | Where-Object { $_.Group -eq $GroupEnum::WindowsStages } | Sort-Object DisplayName)
    $dupWarn = @($snapPool.Warnings | Where-Object { $_.Code -ceq 'duplicate-stage' }).Count
    $badEntryWarn = @($snapPool.Warnings | Where-Object { $_.Code -ceq 'malformed-entry' }).Count
    Assert-Check '2.2 stage.json pool object + cached probe + owner-hold + isolation' (
        $poolStages.Count -eq 2 -and
        $poolStages[0].DisplayName -ceq 'stage-a' -and
        $poolStages[0].State -eq $StateEnum::Sleeping -and
        $poolStages[0].DisplayScale -ceq '125%' -and
        $poolStages[0].FreeDiskText -ceq '42.5 GB' -and
        $poolStages[0].SupportsWakeSleep -eq $true -and
        $poolStages[1].DisplayName -ceq 'stage-b' -and
        $poolStages[1].State -eq $StateEnum::OwnerHeld -and
        $poolStages[1].Resolution -ceq '1280x720' -and
        $poolStages[1].SupportsWakeSleep -eq $false -and
        $poolStages[1].Diagnostic -match 'Manual testing' -and
        $dupWarn -eq 1 -and
        $badEntryWarn -eq 1
    ) "count=$($poolStages.Count) dupWarn=$dupWarn badWarn=$badEntryWarn"

    $c2Arr = New-ScratchDir 'case2-array'
    Write-Utf8 (Join-Path $c2Arr 'stage.json') '[{"name":"arr-1","ssh":"s1","leaseKey":"node:arr1","root":"C:/S","vm":"V1"},{"name":"arr-2","ssh":"s2","leaseKey":"node:arr2","root":"C:/S"}]'
    $snapArr = $reader.Read($c2Arr, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        DeliveryRoot = (Join-Path $c2Arr 'no-delivery')
    })
    $arrStages = @($snapArr.Targets | Where-Object { $_.Group -eq $GroupEnum::WindowsStages })
    Assert-Check '2.3 stage.json bare array' ($arrStages.Count -eq 2) "count=$($arrStages.Count)"

    # ---- 3: device leases passive classification + non-locking + zero auto-purge ----
    $c3 = New-ScratchDir 'case3-leases'
    Write-Utf8 (Join-Path $c3 'stage.json') '[{"name":"s1","ssh":"s1","leaseKey":"node:owner","root":"C:/S"}]'
    $devDir = Join-Path $c3 'devices'

    # owner-hold (old timestamp, must NEVER be stale)
    Write-Utf8 (Join-Path $devDir 'node_owner.json') (@{
        id = 'node:owner'; sessionId = 'owner-hold'; project = 'owner'; reason = 'Do not touch'
        claimedAt = $now.AddHours(-10).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddHours(-10).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    # mine (matching session + holder)
    Write-Utf8 (Join-Path $devDir 'ser_mine.json') (@{
        id = 'ser-mine'; sessionId = 'sess-me'; holder = 'tab1'; project = 'projA'; pid = 1001; reason = 'UI run'
        claimedAt = $now.AddMinutes(-5).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    # same session, different holder -> ForeignLive
    Write-Utf8 (Join-Path $devDir 'ser_other_holder.json') (@{
        id = 'ser-other-holder'; sessionId = 'sess-me'; holder = 'tab2'; project = 'projA'; pid = 1002; reason = 'Sibling tab'
        claimedAt = $now.AddMinutes(-5).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-2).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    # foreign stale via 45 min quiet
    Write-Utf8 (Join-Path $devDir 'ser_quiet_stale.json') (@{
        id = 'ser-quiet-stale'; sessionId = 'sess-q'; pid = 1003; reason = 'Quiet'
        claimedAt = $now.AddMinutes(-60).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-46).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    # foreign stale via 120 min ceiling (even with fresh heartbeat)
    Write-Utf8 (Join-Path $devDir 'ser_ceiling_stale.json') (@{
        id = 'ser-ceiling-stale'; sessionId = 'sess-c'; pid = 1004; reason = 'Too old'
        claimedAt = $now.AddMinutes(-121).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    # dead owner within 10 min grace -> ForeignLive
    Write-Utf8 (Join-Path $devDir 'ser_dead_grace.json') (@{
        id = 'ser-dead-grace'; sessionId = 'sess-dg'; pid = 2001; reason = 'Dead fresh'
        claimedAt = $now.AddMinutes(-8).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-8).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    # dead owner past 10 min grace -> ForeignStale
    Write-Utf8 (Join-Path $devDir 'ser_dead_stale.json') (@{
        id = 'ser-dead-stale'; sessionId = 'sess-ds'; pid = 2002; reason = 'Dead old'
        claimedAt = $now.AddMinutes(-15).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-11).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    # foreign without timestamps -> Undetermined
    Write-Utf8 (Join-Path $devDir 'ser_notime.json') (@{
        id = 'ser-notime'; sessionId = 'sess-nt'; reason = 'No stamps'
    } | ConvertTo-Json)

    $aliveCheck = [Func[int, Nullable[DateTimeOffset], bool]] {
        param([int]$p, [Nullable[DateTimeOffset]]$ref)
        return ($p -lt 2000)
    }

    # Open one lease file with ReadWrite share while reader runs to verify non-locking shared read.
    $lockedPath = Join-Path $devDir 'ser_mine.json'
    $holderStream = [IO.FileStream]::new($lockedPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite)
    try {
        $snapLeases = $reader.Read($c3, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
            Now = $now
            CurrentSessionId = 'sess-me'
            CurrentHolder = 'tab1'
            IsProcessAlive = $aliveCheck
            DeliveryRoot = (Join-Path $c3 'no-delivery')
        })
    }
    finally {
        $holderStream.Dispose()
    }

    $byKey = @{}
    foreach ($l in $snapLeases.AllLeases) { $byKey[$l.Key] = $l }
    $staleFilesAfter = @([IO.Directory]::GetFiles($devDir, '*.json')).Count
    Assert-Check '3.1 lease classifications & non-locking read & no auto-purge' (
        $byKey['node:owner'].Liveness -eq $LivenessEnum::OwnerHold -and
        $byKey['node:owner'].IsOwnerHold -eq $true -and
        $byKey['node:owner'].IsStale -eq $false -and
        $byKey['ser-mine'].Liveness -eq $LivenessEnum::Mine -and
        $byKey['ser-other-holder'].Liveness -eq $LivenessEnum::ForeignLive -and
        $byKey['ser-quiet-stale'].Liveness -eq $LivenessEnum::ForeignStale -and
        $byKey['ser-ceiling-stale'].Liveness -eq $LivenessEnum::ForeignStale -and
        $byKey['ser-dead-grace'].Liveness -eq $LivenessEnum::ForeignLive -and
        $byKey['ser-dead-stale'].Liveness -eq $LivenessEnum::ForeignStale -and
        $byKey['ser-notime'].Liveness -eq $LivenessEnum::Undetermined -and
        $byKey['ser-notime'].IsStale -eq $false -and
        $snapLeases.StaleLeaseCount -eq 3 -and
        $staleFilesAfter -eq 8
    ) "staleCount=$($snapLeases.StaleLeaseCount) filesAfter=$staleFilesAfter"

    # Explicit empty caller session -> non-owner-hold leases become Undetermined
    $snapUndet = $reader.Read($c3, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        CurrentSessionId = ''
        IsProcessAlive = $aliveCheck
        DeliveryRoot = (Join-Path $c3 'no-delivery')
    })
    $undetByKey = @{}
    foreach ($l in $snapUndet.AllLeases) { $undetByKey[$l.Key] = $l }
    Assert-Check '3.2 explicit empty session marks non-owner-hold Undetermined' (
        $undetByKey['node:owner'].Liveness -eq $LivenessEnum::OwnerHold -and
        $undetByKey['ser-mine'].Liveness -eq $LivenessEnum::Undetermined -and
        $undetByKey['ser-quiet-stale'].Liveness -eq $LivenessEnum::Undetermined -and
        $snapUndet.StaleLeaseCount -eq 0
    ) "stale=$($snapUndet.StaleLeaseCount)"

    # ---- 4: resource tokens caps, live vs stale PIDs, max(tokens, leases) ----
    $c4 = New-ScratchDir 'case4-tokens'
    Write-Utf8 (Join-Path $c4 'stage.json') '[{"name":"s1","ssh":"s1","leaseKey":"node:s1","root":"C:/S"},{"name":"s2","ssh":"s2","leaseKey":"node:s2","root":"C:/S"}]'
    Write-Utf8 (Join-Path $c4 'registry.json') '{"resources":{"build":5,"emulator":2}}'
    Write-Utf8 (Join-Path $c4 'resources\build\repoA__T1.json') (@{ token = 'build'; repo = 'repoA'; id = 'T1'; pid = 101; pass = 'p1'; at = $now.AddMinutes(-3).ToString('o') } | ConvertTo-Json)
    Write-Utf8 (Join-Path $c4 'resources\build\repoB__T2.json') (@{ token = 'build'; repo = 'repoB'; id = 'T2'; pid = 909; pass = 'p2'; at = $now.AddMinutes(-20).ToString('o') } | ConvertTo-Json)
    Write-Utf8 (Join-Path $c4 'resources\emulator\repoA__E1.json') (@{ token = 'emulator'; repo = 'repoA'; id = 'E1'; pid = 102; pass = 'p3'; at = $now.AddMinutes(-2).ToString('o') } | ConvertTo-Json)
    # Two live emulator leases should win via max(1 token, 2 leases) = 2
    Write-Utf8 (Join-Path $c4 'devices\avd_P9.json') (@{ id = 'avd:P9'; sessionId = 's-emu'; pid = 103; claimedAt = $now.AddMinutes(-2).ToUnixTimeMilliseconds(); lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds() } | ConvertTo-Json)
    Write-Utf8 (Join-Path $c4 'devices\emulator-5556.json') (@{ id = 'emulator-5556'; sessionId = 's-emu2'; pid = 104; claimedAt = $now.AddMinutes(-2).ToUnixTimeMilliseconds(); lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds() } | ConvertTo-Json)
    # One live stage lease and zero stage token files -> HeldCount = 1, Capacity = 2
    Write-Utf8 (Join-Path $c4 'devices\node_s1.json') (@{ id = 'node:s1'; sessionId = 's-stg'; pid = 105; claimedAt = $now.AddMinutes(-2).ToUnixTimeMilliseconds(); lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds() } | ConvertTo-Json)

    $tokAlive = [Func[int, Nullable[DateTimeOffset], bool]] {
        param([int]$p, [Nullable[DateTimeOffset]]$ref)
        return ($p -lt 500)
    }
    $snapTok = $reader.Read($c4, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        CurrentSessionId = 'me'
        IsProcessAlive = $tokAlive
        DeliveryRoot = (Join-Path $c4 'no-delivery')
    })
    $tokMap = @{}
    foreach ($t in $snapTok.Tokens) { $tokMap[$t.Token] = $t }
    $staleTokenStillOnDisk = [IO.File]::Exists((Join-Path $c4 'resources\build\repoB__T2.json'))
    Assert-Check '4.1 resource tokens registry.json fallback + stale count + max(tokens, leases)' (
        $tokMap['build'].Capacity -eq 5 -and
        $tokMap['build'].HeldCount -eq 1 -and
        $tokMap['build'].StaleCount -eq 1 -and
        $tokMap['build'].Holders.Count -eq 2 -and
        $tokMap['emulator'].Capacity -eq 2 -and
        $tokMap['emulator'].LiveTokenFileCount -eq 1 -and
        $tokMap['emulator'].LiveLeaseCount -eq 2 -and
        $tokMap['emulator'].HeldCount -eq 2 -and
        $tokMap['stage'].Capacity -eq 2 -and
        $tokMap['stage'].HeldCount -eq 1 -and
        $staleTokenStillOnDisk
    ) "build=$($tokMap['build'].HeldCount)/$($tokMap['build'].Capacity) stale=$($tokMap['build'].StaleCount) emu=$($tokMap['emulator'].HeldCount)/$($tokMap['emulator'].Capacity) stage=$($tokMap['stage'].HeldCount)/$($tokMap['stage'].Capacity)"

    # Default caps when no registry file exists
    $c4Def = New-ScratchDir 'case4-defaults'
    $snapDef = $reader.Read($c4Def, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        DeliveryRoot = (Join-Path $c4Def 'no-delivery')
    })
    $defMap = @{}
    foreach ($t in $snapDef.Tokens) { $defMap[$t.Token] = $t }
    Assert-Check '4.2 resource tokens default caps (3/1/0)' (
        $defMap['build'].Capacity -eq 3 -and
        $defMap['emulator'].Capacity -eq 1 -and
        $defMap['stage'].Capacity -eq 0
    )

    # ---- 5: Android devices, emulators, and browser profiles ----
    $c5 = New-ScratchDir 'case5-android'
    Write-Utf8 (Join-Path $c5 'devices\avd_Pixel_9.json') (@{ id = 'avd:Pixel_9'; sessionId = 's-a'; pid = 100; claimedAt = $now.AddMinutes(-2).ToUnixTimeMilliseconds(); lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds() } | ConvertTo-Json)
    Write-Utf8 (Join-Path $c5 'devices\avd_OfflineWatch.json') (@{ id = 'avd:OfflineWatch'; sessionId = 's-b'; pid = 101; claimedAt = $now.AddMinutes(-2).ToUnixTimeMilliseconds(); lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds() } | ConvertTo-Json)
    Write-Utf8 (Join-Path $c5 'devices\browser_leased.json') (@{ id = 'browser:leased'; sessionId = 's-c'; pid = 102; claimedAt = $now.AddMinutes(-2).ToUnixTimeMilliseconds(); lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds() } | ConvertTo-Json)
    Write-Utf8 (Join-Path $c5 'nodes.json') '{"nodes":[{"id":"web-lab","kind":"browser"},{"id":"edge-1","leaseKey":"browser:edge-lab"},{"id":"win-1","kind":"host"}]}'

    $androidJson = @'
{
  "ok": true,
  "data": [
    { "id": "R58T100", "state": "ok", "physical": true, "formFactor": "phone", "model": "Galaxy S24", "android": "15", "sdk": "35", "batteryPercent": 88, "screenState": "on" },
    { "id": "192.168.1.25:5555", "state": "ok", "physical": true, "formFactor": "watch", "model": "Pixel Watch 3", "android": "15", "sdk": "35" },
    { "id": "emulator-5554", "state": "ok", "physical": false, "formFactor": "emulator", "avdName": "Pixel_9", "model": "sdk_gphone64", "android": "16", "sdk": "36" }
  ]
}
'@
    $adbLong = @'
List of devices attached
* daemon started successfully
R58T100                device product:s24 model:ShouldNotOverwrite device:s24
SER_OFFLINE            offline model:Tablet_X product:tab
SER_UNAUTH             unauthorized model:Phone_Y
emulator-5558          device product:wear_emu model:Wear_OS_Watch avd:Wear_AVD
'@
    $snapAnd = $reader.Read($c5, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        CurrentSessionId = 'me'
        IsProcessAlive = ([Func[int, Nullable[DateTimeOffset], bool]] { param($p, $r) return $true })
        AndroidDevicesJson = $androidJson
        AdbDevicesLongOutput = $adbLong
        ConfiguredBrowserProfiles = [string[]]@('qa-profile', 'browser:leased')
        NodeMapPath = (Join-Path $c5 'nodes.json')
        DeliveryRoot = (Join-Path $c5 'no-delivery')
    })
    $tMap = @{}
    foreach ($t in $snapAnd.Targets) { $tMap[$t.Key] = $t }
    Assert-Check '5.1 Android JSON + adb -l merge + transport + form factor + browser discovery' (
        $tMap['R58T100'].Group -eq $GroupEnum::AndroidDevices -and
        $tMap['R58T100'].Transport -ceq 'USB' -and
        $tMap['R58T100'].DeviceModel -ceq 'Galaxy S24' -and
        $tMap['R58T100'].BatteryPercent -eq 88 -and
        $tMap['R58T100'].ScreenState -ceq 'on' -and
        $tMap['R58T100'].SupportsApkInstall -eq $true -and
        $tMap['192.168.1.25:5555'].Transport -ceq 'Wi-Fi' -and
        $tMap['192.168.1.25:5555'].FormFactor -ceq 'watch' -and
        $tMap['emulator-5554'].Group -eq $GroupEnum::Emulators -and
        $tMap['emulator-5554'].DisplayName -ceq 'Pixel_9' -and
        $null -ne $tMap['emulator-5554'].Lease -and
        $tMap['emulator-5554'].Lease.Key -ceq 'avd:Pixel_9' -and
        $tMap['SER_OFFLINE'].State -eq $StateEnum::Offline -and
        $tMap['SER_UNAUTH'].Diagnostic -match 'authorization' -and
        $tMap['emulator-5558'].Group -eq $GroupEnum::Emulators -and
        $tMap['emulator-5558'].FormFactor -ceq 'watch' -and
        $tMap.ContainsKey('avd:OfflineWatch') -and
        $tMap['avd:OfflineWatch'].Group -eq $GroupEnum::Emulators -and
        $tMap.ContainsKey('browser:leased') -and
        $tMap.ContainsKey('browser:qa-profile') -and
        $tMap.ContainsKey('browser:web-lab') -and
        $tMap.ContainsKey('browser:edge-lab') -and
        -not $tMap.ContainsKey('browser:win-1')
    ) "keys=$(($tMap.Keys | Sort-Object) -join ',')"

    # ---- 6: delivered Android APKs ----
    $c6 = New-ScratchDir 'case6-delivery'
    $delRoot = Join-Path $c6 'delivery'
    $repoAlpha = Join-Path $c6 'repo-alpha'
    Write-Utf8 (Join-Path $repoAlpha '.sza-profile.json') '{"android":{"packageId":"org.example.alpha","debugPackageId":"org.example.alpha.dbg"}}'
    Write-Utf8 (Join-Path $c6 'repos.json') (@{ repos = @(@{ key = 'alpha'; path = $repoAlpha }) } | ConvertTo-Json -Depth 4)
    Write-Utf8 (Join-Path $delRoot 'alpha\LATEST') "2026.12.25`n"
    Write-Utf8 (Join-Path $delRoot 'alpha\2026.12.25\alpha-release.apk') 'fake-apk'
    Write-Utf8 (Join-Path $delRoot 'alpha\2026.12.25\alpha-release.apk.sha256') "ABCDEF123456  alpha-release.apk`n"
    Write-Utf8 (Join-Path $delRoot 'alpha\2026.12.25\alpha-debug.apk') 'fake-dbg-apk'
    Write-Utf8 (Join-Path $delRoot 'alpha\2026.12.25\alpha-debug.apk.sha256') "999888777666  alpha-debug.apk`n"
    Write-Utf8 (Join-Path $delRoot 'bad\LATEST') '../escape'

    $snapApk = $reader.Read($c6, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        DeliveryRoot = $delRoot
    })
    $apkByName = @{}
    foreach ($a in $snapApk.DeliveredApks) { $apkByName[$a.ApkFileName] = $a }
    $traversalWarn = @($snapApk.Warnings | Where-Object { $_.Code -ceq 'invalid-version' }).Count
    Assert-Check '6.1 delivered APK LATEST + sidecar + packageId + traversal guard' (
        $snapApk.DeliveredApks.Count -eq 2 -and
        $apkByName['alpha-release.apk'].PackageId -ceq 'org.example.alpha' -and
        $apkByName['alpha-release.apk'].Sha256 -ceq 'abcdef123456' -and
        $apkByName['alpha-release.apk'].Version -ceq '2026.12.25' -and
        $apkByName['alpha-debug.apk'].PackageId -ceq 'org.example.alpha.dbg' -and
        $apkByName['alpha-debug.apk'].Sha256 -ceq '999888777666' -and
        $traversalWarn -eq 1
    ) "count=$($snapApk.DeliveredApks.Count) traversalWarn=$traversalWarn"

    # ---- 7: warning isolation & zero unhandled exceptions ----
    $c7 = New-ScratchDir 'case7-warnings'
    $snapMissing = $reader.Read($c7, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        AdbMissing = $true
        DeliveryRoot = (Join-Path $c7 'empty-delivery')
    })
    $missCodes = @($snapMissing.Warnings | ForEach-Object { $_.Code } | Sort-Object) -join ','
    Assert-Check '7.1 missing stage.json, adb missing, empty delivery emit structured warnings' (
        $missCodes -ceq 'adb-missing,empty-delivery,missing-config'
    ) "codes=$missCodes"

    $c7Bad = New-ScratchDir 'case7-malformed'
    $badRepo = Join-Path $c7Bad 'bad-repo'
    Write-Utf8 (Join-Path $c7Bad 'stage.json') '{not json'
    Write-Utf8 (Join-Path $c7Bad 'devices\bad.json') '{broken'
    Write-Utf8 (Join-Path $c7Bad 'resources\build\bad.json') '[]'
    Write-Utf8 (Join-Path $c7Bad 'repos.json') '{oops'
    Write-Utf8 (Join-Path $c7Bad 'nodes.json') '{nope'
    Write-Utf8 (Join-Path $badRepo '.sza-profile.json') '{bad'
    $snapBad = $reader.Read($c7Bad, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        AndroidDevicesJson = '{"ok":false,"reason":"adb crashed"}'
        NodeMapPath = (Join-Path $c7Bad 'nodes.json')
        DeliveryRoot = (Join-Path $c7Bad 'empty-delivery')
    })
    $badSources = @($snapBad.Warnings | ForEach-Object { $_.Source } | Sort-Object -Unique) -join ','
    Assert-Check '7.2 malformed JSON across all sources isolated without throwing' (
        $badSources -match 'android-device' -and
        $badSources -match 'delivery' -and
        $badSources -match 'devices' -and
        $badSources -match 'nodeMap' -and
        $badSources -match 'registry' -and
        $badSources -match 'resources' -and
        $badSources -match 'stage\.json'
    ) "sources=$badSources"

    $c7Prof = New-ScratchDir 'case7-bad-profile'
    $badProfRepo = Join-Path $c7Prof 'repo-bad'
    Write-Utf8 (Join-Path $badProfRepo '.sza-profile.json') '{bad-profile'
    Write-Utf8 (Join-Path $c7Prof 'repos.json') (@{ repos = @(@{ key = 'badp'; path = $badProfRepo }) } | ConvertTo-Json -Depth 4)
    $badProfDel = Join-Path $c7Prof 'delivery'
    $null = New-Item -ItemType Directory -Force $badProfDel
    $snapProf = $reader.Read($c7Prof, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        DeliveryRoot = $badProfDel
    })
    $profWarn = @($snapProf.Warnings | Where-Object { $_.Source -ceq 'profile' -and $_.Code -ceq 'malformed-json' }).Count
    Assert-Check '7.3 malformed .sza-profile.json emits isolated profile warning' ($profWarn -eq 1) "profWarn=$profWarn"

    # ---- 8: static pure-.NET / read-only / portability / house-style guards ----
    $wpfRx = 'System\.Windows|PresentationFramework|PresentationCore|WindowsBase|Sza\.UiKit'
    $netRx = 'System\.Net|HttpClient|TcpClient|UdpClient|HttpListener|\bSocket\b'
    $writeRx = 'File\.Write|File\.Delete|File\.Move|File\.Copy|File\.Append|FileMode\.Create|FileAccess\.Write|Directory\.CreateDirectory|Directory\.Delete|Directory\.Move'
    $procRx = 'Process\.Start|ProcessStartInfo'
    $rawShellRx = 'FileName\s*=\s*"(?:ssh|scp|adb)(?:\.exe)?"|Process\.Start\(\s*"(?:ssh|scp|adb)(?:\.exe)?"'
    $destrRx = 'wipe-data|uninstall|factory-reset|pm\s+clear|sign-out'
    $prodRx = 'serzhyale|FastMediaSorter|FMS_|app_v2|settings\.gradle'
    $ellipsisRx = '"[^"]*\.\.\.[^"]*"'

    $readOnlyFiles = @('LabModels.cs', 'LabInventoryReader.cs', 'ILabManagerFeed.cs', 'LabCoordinator.cs', 'LabPreviewController.cs', 'LabThemeAdapter.cs', 'LabManagerPanelModule.cs')
    $noProcessFiles = @('LabScreenshotService.cs', 'LabResourceStripControl.cs', 'LabTargetCardListControl.cs', 'LabManagerView.cs')
    $splitUiFiles = @('LabResourceStripControl.cs', 'LabTargetCardListControl.cs', 'LabManagerView.cs', 'LabManagerPanelModule.cs')
    $badHits = [Collections.Generic.List[string]]::new()
    foreach ($file in $sources) {
        $text = [IO.File]::ReadAllText($file)
        $codeOnly = Remove-CSharpComments $text
        $leaf = [IO.Path]::GetFileName($file)
        $checks = @(
            @('network', $netRx),
            @('raw-shell', $rawShellRx),
            @('destructive', $destrRx),
            @('product-literal', $prodRx),
            @('ellipsis', $ellipsisRx)
        )
        if ($splitUiFiles -notcontains $leaf) {
            $checks += , @('wpf', $wpfRx)
        }
        if ($readOnlyFiles -contains $leaf) {
            $checks += , @('write', $writeRx)
            $checks += , @('process-start', $procRx)
        }
        elseif ($noProcessFiles -contains $leaf) {
            $checks += , @('process-start', $procRx)
        }
        foreach ($pair in $checks) {
            if ([regex]::IsMatch($codeOnly, $pair[1])) {
                $badHits.Add("${leaf}:$($pair[0])")
            }
        }
    }
    Assert-Check '8.1 static pure-.NET, zero-destructive & read-only guards clean' ($badHits.Count -eq 0) ($badHits -join ',')

    # Negative self-check proving guard regexes actually catch forbidden patterns
    Assert-Check '8.2 static guard negative self-checks' (
        [regex]::IsMatch('using System.Windows;', $wpfRx) -and
        [regex]::IsMatch('new HttpClient()', $netRx) -and
        [regex]::IsMatch('File.Delete(path)', $writeRx) -and
        [regex]::IsMatch('Process.Start("adb")', $procRx) -and
        [regex]::IsMatch('Process.Start("ssh")', $rawShellRx) -and
        [regex]::IsMatch('FileName = "adb.exe"', $rawShellRx) -and
        [regex]::IsMatch('var cmd = "wipe-data";', $destrRx) -and
        [regex]::IsMatch('var cmd = "uninstall";', $destrRx) -and
        [regex]::IsMatch('var cmd = "pm clear pkg";', $destrRx) -and
        [regex]::IsMatch('var cmd = "sign-out";', $destrRx) -and
        [regex]::IsMatch('var p = "FMS_TOKEN";', $prodRx) -and
        [regex]::IsMatch('var msg = "Loading...";', $ellipsisRx)
    )

    # ---- 9: Owner Hold toggle write, foreign-live refusal/override, and safe clear ----
    $c9 = New-ScratchDir 'case9-owner-hold'
    $c9Alive = [Func[int, Nullable[DateTimeOffset], bool]] { param($p, $r) return $true }
    $c9Calls = [Collections.Generic.List[string]]::new()
    $c9Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        $c9Calls.Add("$($req.ScriptName):$($req.Arguments -join ' ')")
        return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0 }
    })
    $c9Svc = [PQShell.Modern.Lab.LabControlService]::new([PQShell.Modern.Lab.LabControlServiceOptions]@{
        PortfolioRoot = $c9
        CurrentSessionId = 'me-sess'
        Clock = ([Func[DateTimeOffset]] { return $now })
        IsProcessAlive = $c9Alive
    }, $c9Runner, $reader)

    $holdOn = $c9Svc.SetOwnerHoldAsync('node:STG1', $true, $null, $false).GetAwaiter().GetResult()
    $holdPath = Join-Path $c9 'devices\node_STG1.json'
    $holdJson = [IO.File]::ReadAllText($holdPath) | ConvertFrom-Json
    $foreignPath = Join-Path $c9 'devices\node_FOREIGN.json'
    Write-Utf8 $foreignPath (@{
        id = 'node:FOREIGN'; sessionId = 'other-live'; project = 'projX'; pid = 444; reason = 'Live run'
        claimedAt = $now.AddMinutes(-2).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    $refuseForeign = $c9Svc.SetOwnerHoldAsync('node:FOREIGN', $true, 'Taking over', $false).GetAwaiter().GetResult()
    $foreignStillThere = (([IO.File]::ReadAllText($foreignPath) | ConvertFrom-Json).sessionId -ceq 'other-live')
    $refuseClearForeign = $c9Svc.SetOwnerHoldAsync('node:FOREIGN', $false, $null, $false).GetAwaiter().GetResult()
    $foreignStillAfterClear = [IO.File]::Exists($foreignPath)
    $overrideForeign = $c9Svc.SetOwnerHoldAsync('node:FOREIGN', $true, 'Owner urgent', $true).GetAwaiter().GetResult()
    $overriddenJson = [IO.File]::ReadAllText($foreignPath) | ConvertFrom-Json
    $clearOwnHold = $c9Svc.SetOwnerHoldAsync('node:STG1', $false, $null, $false).GetAwaiter().GetResult()
    $clearAgain = $c9Svc.SetOwnerHoldAsync('node:STG1', $false, $null, $false).GetAwaiter().GetResult()

    Assert-Check '9.1 Owner Hold atomic write, foreign-live refusal/override, and safe clear' (
        $holdOn.Ok -and $holdOn.IsOwnerHoldActive -and
        $holdJson.sessionId -ceq 'owner-hold' -and $holdJson.schema -eq 1 -and
        $holdJson.reason -ceq 'Owner Hold' -and
        $holdJson.project -ceq 'pqshell' -and
        (-not $refuseForeign.Ok) -and $refuseForeign.RequiresForeignOverrideConfirmation -and $foreignStillThere -and
        (-not $refuseClearForeign.Ok) -and $refuseClearForeign.Outcome -eq $OutcomeEnum::Refused -and $foreignStillAfterClear -and
        $overrideForeign.Ok -and $overrideForeign.OverrodeForeignLease -and $overriddenJson.sessionId -ceq 'owner-hold' -and
        $clearOwnHold.Ok -and (-not [IO.File]::Exists($holdPath)) -and
        $clearAgain.Ok -and $clearAgain.Outcome -eq $OutcomeEnum::Skipped -and
        $c9Calls.Count -eq 0
    ) "calls=$($c9Calls.Count) refuse=$($refuseForeign.Outcome) clearRefuse=$($refuseClearForeign.Outcome)"

    # ---- 10: Sweep Stale delegation (never auto-purged on passive refresh) ----
    $c10 = New-ScratchDir 'case10-sweep'
    Write-Utf8 (Join-Path $c10 'devices\ser_stale.json') (@{
        id = 'ser-stale'; sessionId = 'dead-sess'; pid = 9999; reason = 'Old run'
        claimedAt = $now.AddMinutes(-90).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-90).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    $c10Calls = [Collections.Generic.List[string]]::new()
    $c10Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        $c10Calls.Add("$($req.ScriptName) $($req.Arguments -join ' ')")
        return [PQShell.Modern.Lab.LabCliResponse]@{
            ExitCode = 0
            StandardOutput = '{"outcome":"swept","removed":["ser-stale","node:old"]}'
        }
    })
    $c10Svc = [PQShell.Modern.Lab.LabControlService]::new([PQShell.Modern.Lab.LabControlServiceOptions]@{
        PortfolioRoot = $c10
        CurrentSessionId = 'me-sess'
        Clock = ([Func[DateTimeOffset]] { return $now })
        IsProcessAlive = ([Func[int, Nullable[DateTimeOffset], bool]] { param($p, $r) return $false })
    }, $c10Runner, $reader)
    $c10Coord = [PQShell.Modern.Lab.LabCoordinator]::new([PQShell.Modern.Lab.LabCoordinatorOptions]@{
        PortfolioRoot = $c10
        CurrentSessionId = 'me-sess'
        Clock = ([Func[DateTimeOffset]] { return $now })
        IsProcessAlive = ([Func[int, Nullable[DateTimeOffset], bool]] { param($p, $r) return $false })
    }, $c10Svc, $reader)

    $null = $c10Coord.RefreshNow($now)
    $callsAfterPassive = $c10Calls.Count
    $staleStillPresent = [IO.File]::Exists((Join-Path $c10 'devices\ser_stale.json'))
    $sweepRes = $c10Coord.SweepStaleLeasesAsync().GetAwaiter().GetResult()
    $c10Coord.Dispose()

    Assert-Check '10.1 Sweep Stale delegates to device-lease.ps1 and never runs passively' (
        $callsAfterPassive -eq 0 -and
        $staleStillPresent -and
        $sweepRes.Ok -and
        $sweepRes.SweptCount -eq 2 -and
        (($sweepRes.SweptKeys -join ',') -ceq 'ser-stale,node:old') -and
        $c10Calls.Count -eq 1 -and
        $c10Calls[0] -ceq 'device-lease.ps1 -Verb Sweep -Json'
    ) "passiveCalls=$callsAfterPassive calls=$($c10Calls -join ';')"

    # ---- 11: WakeStageAsync & SleepStageAsync guards, Rest vs release, viewer reporting ----
    $c11 = New-ScratchDir 'case11-wake-sleep'
    Write-Utf8 (Join-Path $c11 'stage.json') @'
{
  "stages": [
    { "name": "stg-free", "ssh": "s-free", "leaseKey": "node:free", "vm": "VM_FREE" },
    { "name": "stg-mine", "ssh": "s-mine", "leaseKey": "node:mine", "vm": "VM_MINE" },
    { "name": "stg-hold", "ssh": "s-hold", "leaseKey": "node:hold", "vm": "VM_HOLD" },
    { "name": "stg-foreign", "ssh": "s-for", "leaseKey": "node:foreign", "vm": "VM_FOR" }
  ]
}
'@
    Write-Utf8 (Join-Path $c11 'devices\node_mine.json') (@{
        id = 'node:mine'; sessionId = 'me-sess'; project = 'pq'; pid = 100; reason = 'Mine'
        claimedAt = $now.AddMinutes(-2).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    Write-Utf8 (Join-Path $c11 'devices\node_hold.json') (@{
        id = 'node:hold'; sessionId = 'owner-hold'; project = 'pqshell'; reason = 'Manual'
        claimedAt = $now.AddMinutes(-5).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    Write-Utf8 (Join-Path $c11 'devices\node_foreign.json') (@{
        id = 'node:foreign'; sessionId = 'other-sess'; project = 'projB'; pid = 200; reason = 'Busy'
        claimedAt = $now.AddMinutes(-2).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)

    $c11Calls = [Collections.Generic.List[string]]::new()
    $c11Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        $sig = "$($req.ScriptName) $($req.Arguments -join ' ')"
        $c11Calls.Add($sig)
        if ($sig -match 'Rest -Id node:free') {
            return [PQShell.Modern.Lab.LabCliResponse]@{
                ExitCode = 0
                StandardOutput = '{"outcome":"rest","ids":["node:free"],"rested":["device-rest: node:free left running: a Hyper-V window shows VM VM_FREE."]}'
            }
        }
        return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0; StandardOutput = 'ok' }
    })
    $c11Svc = [PQShell.Modern.Lab.LabControlService]::new([PQShell.Modern.Lab.LabControlServiceOptions]@{
        PortfolioRoot = $c11
        CurrentSessionId = 'me-sess'
        Clock = ([Func[DateTimeOffset]] { return $now })
        IsProcessAlive = ([Func[int, Nullable[DateTimeOffset], bool]] { param($p, $r) return $true })
    }, $c11Runner, $reader)

    $wakeHold = $c11Svc.WakeStageAsync('stg-hold', $false, $null).GetAwaiter().GetResult()
    $wakeForRef = $c11Svc.WakeStageAsync('stg-foreign', $false, $null).GetAwaiter().GetResult()
    $wakeFree = $c11Svc.WakeStageAsync('stg-free', $false, $null).GetAwaiter().GetResult()
    $sleepHold = $c11Svc.SleepStageAsync('stg-hold', $null).GetAwaiter().GetResult()
    $sleepFor = $c11Svc.SleepStageAsync('stg-foreign', $null).GetAwaiter().GetResult()
    $sleepMine = $c11Svc.SleepStageAsync('stg-mine', $null).GetAwaiter().GetResult()
    $sleepViewer = $c11Svc.SleepStageAsync('stg-free', $null).GetAwaiter().GetResult()

    Assert-Check '11.1 Wake/Sleep delegation, owner-hold/foreign guards, and viewer reporting' (
        (-not $wakeHold.Ok) -and $wakeHold.SkippedOwnerHold -and
        (-not $wakeForRef.Ok) -and $wakeForRef.RequiresForeignOverrideConfirmation -and
        $wakeFree.Ok -and
        (-not $sleepHold.Ok) -and $sleepHold.SkippedOwnerHold -and
        (-not $sleepFor.Ok) -and $sleepFor.Outcome -eq $OutcomeEnum::Skipped -and
        $sleepMine.Ok -and
        (-not $sleepViewer.Ok) -and $sleepViewer.ViewerAttached -and $sleepViewer.Outcome -eq $OutcomeEnum::Skipped -and
        $sleepViewer.Message -match 'vmconnect' -and
        $c11Calls.Count -eq 3 -and
        $c11Calls[0] -ceq 'windows-stage.ps1 up -Stage stg-free' -and
        $c11Calls[1] -ceq 'windows-stage.ps1 release -Stage stg-mine' -and
        $c11Calls[2] -ceq 'device-lease.ps1 -Verb Rest -Id node:free -Json'
    ) "calls=$($c11Calls -join ' | ')"

    # ---- 12: CheckStageHealthAsync probe parsing & owner-hold refusal ----
    $c12 = New-ScratchDir 'case12-health'
    Write-Utf8 (Join-Path $c12 'stage.json') '{"stages":[{"name":"win-a","ssh":"win-a","leaseKey":"node:winA","vm":"VMA"},{"name":"win-hold","ssh":"win-h","leaseKey":"node:winH","vm":"VMH"}]}'
    Write-Utf8 (Join-Path $c12 'devices\node_winH.json') (@{ id = 'node:winH'; sessionId = 'owner-hold'; reason = 'Do not probe' } | ConvertTo-Json)
    $c12Calls = [Collections.Generic.List[string]]::new()
    $c12Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        $c12Calls.Add("$($req.ScriptName) $($req.Arguments -join ' ')")
        return [PQShell.Modern.Lab.LabCliResponse]@{
            ExitCode = 0
            StandardOutput = "windows-stage: [win-a] STAGEBOX screen 1920x1080 at 125%, session 2, free 47.3 GB`ndevice-lease: no target is leased.`nwindows-stage: ready"
        }
    })
    $c12Svc = [PQShell.Modern.Lab.LabControlService]::new([PQShell.Modern.Lab.LabControlServiceOptions]@{
        PortfolioRoot = $c12
        CurrentSessionId = 'me-sess'
        Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c12Runner, $reader)
    $c12Coord = [PQShell.Modern.Lab.LabCoordinator]::new([PQShell.Modern.Lab.LabCoordinatorOptions]@{
        PortfolioRoot = $c12
        CurrentSessionId = 'me-sess'
        Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c12Svc, $reader)

    $null = $c12Coord.RefreshNow($now)
    $healthHold = $c12Coord.CheckStageHealthAsync('win-hold').GetAwaiter().GetResult()
    $callsAfterHold = $c12Calls.Count
    $healthOk = $c12Coord.CheckStageHealthAsync('win-a').GetAwaiter().GetResult()
    $cached = $c12Coord.GetCachedStageProbes()
    $winACard = @($c12Coord.LatestSnapshot.Targets | Where-Object { $_.Key -ceq 'node:winA' })[0]
    $c12Coord.Dispose()

    Assert-Check '12.1 CheckStageHealthAsync skips owner-hold and caches parsed probe metadata' (
        (-not $healthHold.Ok) -and $healthHold.SkippedOwnerHold -and $callsAfterHold -eq 0 -and
        $healthOk.Ok -and $healthOk.IsReady -and
        $cached.ContainsKey('node:winA') -and
        $cached['node:winA'].Resolution -ceq '1920x1080' -and
        $cached['node:winA'].DisplayScale -ceq '125%' -and
        $cached['node:winA'].FreeDiskText -ceq '47.3 GB' -and
        $winACard.State -eq $StateEnum::Running -and
        $winACard.DisplayScale -ceq '125%' -and
        $winACard.FreeDiskText -ceq '47.3 GB' -and
        $c12Calls.Count -eq 1 -and
        $c12Calls[0] -ceq 'windows-stage.ps1 check -Stage win-a'
    ) "res=$($cached['node:winA'].Resolution) scale=$($cached['node:winA'].DisplayScale) disk=$($cached['node:winA'].FreeDiskText)"

    # ---- 13: RestAllIdleTargetsAsync summary & cached Sleeping state ----
    $c13 = New-ScratchDir 'case13-rest-all'
    Write-Utf8 (Join-Path $c13 'stage.json') '{"stages":[{"name":"st1","ssh":"s1","leaseKey":"node:s1","vm":"V1"},{"name":"st2","ssh":"s2","leaseKey":"node:s2","vm":"V2"},{"name":"st3","ssh":"s3","leaseKey":"node:s3","vm":"V3"}]}'
    $c13Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        return [PQShell.Modern.Lab.LabCliResponse]@{
            ExitCode = 0
            StandardOutput = '{"outcome":"rest","ids":["node:s1","node:s2","node:s3"],"rested":["device-rest: node:s1 asleep (VM V1 saved).","device-rest: node:s2 is in use, left alone.","device-rest: node:s3 left running: a Hyper-V window shows VM V3."]}'
        }
    })
    $c13Svc = [PQShell.Modern.Lab.LabControlService]::new([PQShell.Modern.Lab.LabControlServiceOptions]@{
        PortfolioRoot = $c13
        CurrentSessionId = 'me-sess'
        Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c13Runner, $reader)
    $c13Coord = [PQShell.Modern.Lab.LabCoordinator]::new([PQShell.Modern.Lab.LabCoordinatorOptions]@{
        PortfolioRoot = $c13
        CurrentSessionId = 'me-sess'
        Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c13Svc, $reader)

    $null = $c13Coord.RefreshNow($now)
    $restAll = $c13Coord.RestAllIdleTargetsAsync().GetAwaiter().GetResult()
    $s1Card = @($c13Coord.LatestSnapshot.Targets | Where-Object { $_.Key -ceq 'node:s1' })[0]
    $c13Coord.Dispose()

    Assert-Check '13.1 RestAllIdleTargetsAsync summarizes rested/skipped/viewer and marks rested stage Sleeping' (
        $restAll.Ok -and
        (($restAll.RestedKeys -join ',') -ceq 'node:s1') -and
        (($restAll.SkippedKeys -join ',') -ceq 'node:s2') -and
        (($restAll.ViewerBlockedKeys -join ',') -ceq 'node:s3') -and
        $restAll.Items.Count -eq 3 -and
        $s1Card.State -eq $StateEnum::Sleeping -and
        $restAll.Message -match 'Rested 1' -and
        $restAll.Message -match 'skipped 1 leased' -and
        $restAll.Message -match 'viewer open on 1'
    ) "msg=$($restAll.Message)"

    # ---- 14: InstallAndLaunchApkAsync validation, safety guards, install->start sequencing ----
    $c14 = New-ScratchDir 'case14-apk'
    $fakeApk = Join-Path $c14 'sample-release.apk'
    Write-Utf8 $fakeApk 'fake-apk-bytes'
    Write-Utf8 (Join-Path $c14 'stage.json') '{"ssh":"win-s","leaseKey":"node:winS","vm":"VMS"}'
    Write-Utf8 (Join-Path $c14 'devices\SER_HOLD.json') (@{ id = 'SER_HOLD'; sessionId = 'owner-hold'; reason = 'My phone' } | ConvertTo-Json)
    Write-Utf8 (Join-Path $c14 'devices\SER_FOR.json') (@{
        id = 'SER_FOR'; sessionId = 'other-live'; pid = 300; reason = 'CI'
        claimedAt = $now.AddMinutes(-2).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)

    $c14AndroidJson = '{"ok":true,"data":[{"id":"SER_OK","state":"ok","physical":true,"formFactor":"phone","model":"Phone A"},{"id":"SER_HOLD","state":"ok","physical":true,"formFactor":"phone","model":"Phone H"},{"id":"SER_FOR","state":"ok","physical":true,"formFactor":"phone","model":"Phone F"},{"id":"SER_OFF","state":"offline","physical":true,"formFactor":"phone","model":"Phone O"}]}'
    $c14Calls = [Collections.Generic.List[string]]::new()
    $script:failInstall = $false
    $c14Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        $c14Calls.Add("$($req.ScriptName) $($req.Arguments -join ' ')")
        if ($script:failInstall -and $req.Arguments[0] -ceq 'install') {
            return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 1; StandardError = 'INSTALL_FAILED' }
        }
        return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0; StandardOutput = '{"ok":true}' }
    })
    $c14Svc = [PQShell.Modern.Lab.LabControlService]::new([PQShell.Modern.Lab.LabControlServiceOptions]@{
        PortfolioRoot = $c14
        CurrentSessionId = 'me-sess'
        Clock = ([Func[DateTimeOffset]] { return $now })
        IsProcessAlive = ([Func[int, Nullable[DateTimeOffset], bool]] { param($p, $r) return $true })
    }, $c14Runner, $reader)
    $c14Snap = $reader.Read($c14, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        CurrentSessionId = 'me-sess'
        IsProcessAlive = ([Func[int, Nullable[DateTimeOffset], bool]] { param($p, $r) return $true })
        AndroidDevicesJson = $c14AndroidJson
        DeliveryRoot = (Join-Path $c14 'no-del')
    })

    $badApk = $c14Svc.InstallAndLaunchApkAsync('SER_OK', (Join-Path $c14 'missing.apk'), 'org.example.app', $false, $c14Snap).GetAwaiter().GetResult()
    $onStage = $c14Svc.InstallAndLaunchApkAsync('node:winS', $fakeApk, 'org.example.app', $false, $c14Snap).GetAwaiter().GetResult()
    $onOff = $c14Svc.InstallAndLaunchApkAsync('SER_OFF', $fakeApk, 'org.example.app', $false, $c14Snap).GetAwaiter().GetResult()
    $onFor = $c14Svc.InstallAndLaunchApkAsync('SER_FOR', $fakeApk, 'org.example.app', $false, $c14Snap).GetAwaiter().GetResult()
    $onHoldDenied = $c14Svc.InstallAndLaunchApkAsync('SER_HOLD', $fakeApk, 'org.example.app', $false, $c14Snap).GetAwaiter().GetResult()
    $callsAfterRefusals = $c14Calls.Count

    $okWithPkg = $c14Svc.InstallAndLaunchApkAsync('SER_OK', $fakeApk, 'org.example.app', $false, $c14Snap).GetAwaiter().GetResult()
    $okHoldAllowed = $c14Svc.InstallAndLaunchApkAsync('SER_HOLD', $fakeApk, $null, $true, $c14Snap).GetAwaiter().GetResult()

    $script:failInstall = $true
    $c14Calls.Clear()
    $instFail = $c14Svc.InstallAndLaunchApkAsync('SER_OK', $fakeApk, 'org.example.app', $false, $c14Snap).GetAwaiter().GetResult()

    Assert-Check '14.1 APK install+launch guards, sequencing, and stop on install failure' (
        (-not $badApk.Ok) -and (-not $onStage.Ok) -and (-not $onOff.Ok) -and
        (-not $onFor.Ok) -and (-not $onHoldDenied.Ok) -and $callsAfterRefusals -eq 0 -and
        $okWithPkg.Ok -and $okWithPkg.Installed -and $okWithPkg.Launched -and
        $okHoldAllowed.Ok -and $okHoldAllowed.Installed -and $okHoldAllowed.Launched -and
        (-not $instFail.Ok) -and (-not $instFail.Installed) -and (-not $instFail.Launched) -and
        $c14Calls.Count -eq 1 -and
        $c14Calls[0] -match '^android-device\.ps1 install -DeviceId SER_OK -Apk '
    ) "callsAfterRefusals=$callsAfterRefusals failCalls=$($c14Calls.Count)"

    # ---- 15: LabCoordinator stamp-gated refresh, single-flight guard, and Dispose ----
    $c15 = New-ScratchDir 'case15-coordinator'
    Write-Utf8 (Join-Path $c15 'stage.json') '{"stages":[{"name":"sA","ssh":"sA","leaseKey":"node:sA","vm":"VA"},{"name":"sB","ssh":"sB","leaseKey":"node:sB","vm":"VB"}]}'
    Write-Utf8 (Join-Path $c15 'registry.json') '{"resources":{"build":3,"emulator":1}}'
    $tcs = [Threading.Tasks.TaskCompletionSource[PQShell.Modern.Lab.LabCliResponse]]::new()
    $c15Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, Threading.CancellationToken, Threading.Tasks.Task[PQShell.Modern.Lab.LabCliResponse]]] {
        param($req, $ct)
        if ($req.Arguments -contains 'sA') {
            return $tcs.Task
        }
        return [Threading.Tasks.Task]::FromResult([PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0; StandardOutput = 'ok' })
    })
    $c15Svc = [PQShell.Modern.Lab.LabControlService]::new([PQShell.Modern.Lab.LabControlServiceOptions]@{
        PortfolioRoot = $c15
        CurrentSessionId = 'me-sess'
        Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c15Runner, $reader)
    $c15Coord = [PQShell.Modern.Lab.LabCoordinator]::new([PQShell.Modern.Lab.LabCoordinatorOptions]@{
        PortfolioRoot = $c15
        CurrentSessionId = 'me-sess'
        Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c15Svc, $reader)

    $script:evCount = 0
    $c15Coord.add_SnapshotUpdated([EventHandler[PQShell.Modern.Lab.LabSnapshotUpdatedEventArgs]] { param($s, $e) $script:evCount++ })
    $r1 = $c15Coord.RefreshIfChanged($now)
    $r2 = $c15Coord.RefreshIfChanged($now)
    Write-Utf8 (Join-Path $c15 'devices\node_sA.json') (@{ id = 'node:sA'; sessionId = 'owner-hold'; reason = 'Changed' } | ConvertTo-Json)
    $r3 = $c15Coord.RefreshIfChanged($now)
    Write-Utf8 (Join-Path $c15 'resources\build\repo__1.json') '{"token":"build","pid":1}'
    $r4 = $c15Coord.RefreshIfChanged($now)
    Write-Utf8 (Join-Path $c15 'registry.json') '{"resources":{"build":4,"emulator":1}}'
    $r5 = $c15Coord.RefreshIfChanged($now)
    # Remove owner-hold on sA so WakeStageAsync enters the CLI runner and holds single-flight guard
    [IO.File]::Delete((Join-Path $c15 'devices\node_sA.json'))
    $null = $c15Coord.RefreshNow($now)

    $taskA1 = $c15Coord.WakeStageAsync('sA', $false)
    $taskA2 = $c15Coord.WakeStageAsync('sA', $false)
    $taskB = $c15Coord.WakeStageAsync('sB', $false)
    $resA2 = $taskA2.GetAwaiter().GetResult()
    $resB = $taskB.GetAwaiter().GetResult()
    $tcs.SetResult([PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0; StandardOutput = 'ok' })
    $resA1 = $taskA1.GetAwaiter().GetResult()

    $c15Coord.Dispose()
    $c15Coord.Dispose()
    $disposedThrew = $false
    try { $null = $c15Coord.RefreshNow($now) } catch [ObjectDisposedException] { $disposedThrew = $true }

    Assert-Check '15.1 LabCoordinator stamp gating, single-flight guard, and idempotent Dispose' (
        $r1 -and (-not $r2) -and $r3 -and $r4 -and $r5 -and
        $script:evCount -ge 5 -and
        $c15Coord.StampCheckCount -eq 5 -and
        $resA2.AlreadyInFlight -and $resA2.Outcome -eq $OutcomeEnum::Refused -and
        $resB.Ok -and (-not $resB.AlreadyInFlight) -and
        $resA1.Ok -and
        $disposedThrew
    ) "r=$r1,$r2,$r3,$r4,$r5 ev=$script:evCount a2=$($resA2.AlreadyInFlight) b=$($resB.Ok) disposed=$disposedThrew"

    # Helper to emit a valid minimal PNG with IHDR + pHYs chunks so ImageMetadataReader parses real dimensions/DPI
    function Write-SamplePng([string]$Path, [int]$Width, [int]$Height, [int]$Dpi = 96) {
        $dir = Split-Path -Parent $Path
        if ($dir -and -not [IO.Directory]::Exists($dir)) {
            $null = [IO.Directory]::CreateDirectory($dir)
        }
        $ms = [IO.MemoryStream]::new()
        $sig = [byte[]](0x89,0x50,0x4E,0x47,0x0D,0x0A,0x1A,0x0A)
        $ms.Write($sig, 0, $sig.Length)
        function Write-BeInt32([IO.MemoryStream]$S, [int]$Val) {
            $S.WriteByte([byte](($Val -shr 24) -band 0xFF))
            $S.WriteByte([byte](($Val -shr 16) -band 0xFF))
            $S.WriteByte([byte](($Val -shr 8) -band 0xFF))
            $S.WriteByte([byte]($Val -band 0xFF))
        }
        function Write-Chunk([IO.MemoryStream]$S, [string]$Type, [byte[]]$Data) {
            Write-BeInt32 $S $Data.Length
            $tb = [Text.Encoding]::ASCII.GetBytes($Type)
            $S.Write($tb, 0, 4)
            if ($Data.Length -gt 0) { $S.Write($Data, 0, $Data.Length) }
            Write-BeInt32 $S 0
        }
        $ihdr = [byte[]]@(
            (($Width -shr 24) -band 0xFF), (($Width -shr 16) -band 0xFF), (($Width -shr 8) -band 0xFF), ($Width -band 0xFF),
            (($Height -shr 24) -band 0xFF), (($Height -shr 16) -band 0xFF), (($Height -shr 8) -band 0xFF), ($Height -band 0xFF),
            8, 6, 0, 0, 0
        )
        Write-Chunk $ms 'IHDR' $ihdr
        $ppu = [int][Math]::Round($Dpi / 0.0254)
        $phys = [byte[]]@(
            (($ppu -shr 24) -band 0xFF), (($ppu -shr 16) -band 0xFF), (($ppu -shr 8) -band 0xFF), ($ppu -band 0xFF),
            (($ppu -shr 24) -band 0xFF), (($ppu -shr 16) -band 0xFF), (($ppu -shr 8) -band 0xFF), ($ppu -band 0xFF),
            1
        )
        Write-Chunk $ms 'pHYs' $phys
        Write-Chunk $ms 'IEND' ([byte[]]@())
        [IO.File]::WriteAllBytes($Path, $ms.ToArray())
        $ms.Dispose()
    }

    # ---- 16: LabScreenshotService stage shot & Android picture CLI args, metadata, ANSI strip, FLAG_SECURE ----
    $c16 = New-ScratchDir 'case16-shots'
    $c16Shots = Join-Path $c16 'shots'
    $c16Calls = [Collections.Generic.List[string]]::new()
    $c16Mode = 'ok'
    $c16Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        $c16Calls.Add("$($req.ScriptName) $($req.Arguments -join ' ')")
        if ($req.ScriptName -ceq 'windows-stage.ps1') {
            if ($c16Mode -ceq 'ansi-err') {
                return [PQShell.Modern.Lab.LabCliResponse]@{
                    ExitCode = 2
                    StandardError = "$([char]27)[31mwindows-stage: [win-1] unreachable$([char]27)[0m"
                }
            }
            $outIdx = [Array]::IndexOf([string[]]$req.Arguments, '-Out')
            $outPath = [string]$req.Arguments[$outIdx + 1]
            Write-SamplePng $outPath 1920 1080 120
            return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0; StandardOutput = "windows-stage: [win-1] shot $outPath" }
        }
        if ($req.ScriptName -ceq 'android-device.ps1') {
            if ($c16Mode -ceq 'secure') {
                return [PQShell.Modern.Lab.LabCliResponse]@{
                    ExitCode = 0
                    StandardOutput = '{"ok":true,"data":{"file":"","secureWindow":true}}'
                }
            }
            $dirIdx = [Array]::IndexOf([string[]]$req.Arguments, '-OutDir')
            $outDir = [string]$req.Arguments[$dirIdx + 1]
            $png = Join-Path $outDir 'phone_shot.png'
            Write-SamplePng $png 1080 2400 96
            $json = (@{ ok = $true; data = @{ file = $png; secureWindow = $false } } | ConvertTo-Json -Compress)
            return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0; StandardOutput = $json }
        }
        return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 1; StandardError = 'unexpected' }
    })
    $c16Svc = [PQShell.Modern.Lab.LabScreenshotService]::new([PQShell.Modern.Lab.LabScreenshotServiceOptions]@{
        PortfolioRoot = $c16
        TempShotsRoot = $c16Shots
        Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c16Runner)
    $stageTarget = [PQShell.Modern.Lab.LabTargetCard]@{
        Key = 'node:win1'; DisplayName = 'win-1'; SshAlias = 'win-ssh'; Group = $GroupEnum::WindowsStages; State = $StateEnum::Running; SupportsScreenshot = $true
    }
    $phoneTarget = [PQShell.Modern.Lab.LabTargetCard]@{
        Key = 'R58T900'; DisplayName = 'Phone 900'; Group = $GroupEnum::AndroidDevices; State = $StateEnum::Online; SupportsScreenshot = $true
    }
    $shotStage = $c16Svc.CaptureAsync($stageTarget).GetAwaiter().GetResult()
    $shotPhone = $c16Svc.CaptureAsync($phoneTarget).GetAwaiter().GetResult()
    $c16Mode = 'ansi-err'
    $shotAnsiErr = $c16Svc.CaptureAsync($stageTarget).GetAwaiter().GetResult()
    $c16Mode = 'secure'
    $shotSecure = $c16Svc.CaptureAsync($phoneTarget).GetAwaiter().GetResult()
    $c16Svc.Dispose()

    Assert-Check '16.1 stage shot & Android picture args, PNG metadata, ANSI strip, FLAG_SECURE' (
        $shotStage.Ok -and $shotStage.Metadata.Format -ceq 'PNG' -and
        $shotStage.Metadata.PixelWidth -eq 1920 -and $shotStage.Metadata.PixelHeight -eq 1080 -and
        $shotPhone.Ok -and $shotPhone.Metadata.Format -ceq 'PNG' -and
        $shotPhone.Metadata.PixelWidth -eq 1080 -and $shotPhone.Metadata.PixelHeight -eq 2400 -and
        $c16Calls[0] -match '^windows-stage\.ps1 shot -Stage win-1 -Out ' -and
        $c16Calls[1] -match '^android-device\.ps1 picture -DeviceId R58T900 -OutDir .+ -Json$' -and
        (-not $shotAnsiErr.Ok) -and (-not $shotAnsiErr.ErrorMessage.Contains([char]27)) -and
        $shotAnsiErr.ObservedTargetState -eq $StateEnum::Unreachable -and $shotAnsiErr.RetrySuggested -and
        (-not $shotSecure.Ok) -and $shotSecure.SecureWindow -and (-not $shotSecure.RetrySuggested) -and
        $shotSecure.ErrorMessage -match 'FLAG_SECURE'
    ) "stage=$($shotStage.Ok) phone=$($shotPhone.Ok) ansi=$($shotAnsiErr.ErrorMessage) secure=$($shotSecure.SecureWindow)"

    # ---- 17: LabScreenshotService strictly non-waking refusals ----
    $c17 = New-ScratchDir 'case17-refusals'
    $c17Calls = [Collections.Generic.List[string]]::new()
    $c17Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        $c17Calls.Add("$($req.ScriptName) $($req.Arguments -join ' ')")
        $outIdx = [Array]::IndexOf([string[]]$req.Arguments, '-Out')
        if ($outIdx -ge 0) {
            $outPath = [string]$req.Arguments[$outIdx + 1]
            Write-SamplePng $outPath 1280 720
        }
        if ($req.Arguments -contains 'hold-cli') {
            return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 3; StandardOutput = 'windows-stage: [hold-cli] skipped, not contacted: owner hold (Manual)' }
        }
        return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0; StandardOutput = 'ok' }
    })
    $c17Svc = [PQShell.Modern.Lab.LabScreenshotService]::new([PQShell.Modern.Lab.LabScreenshotServiceOptions]@{
        PortfolioRoot = $c17
        TempShotsRoot = (Join-Path $c17 'shots')
        Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c17Runner)

    $refSleep = $c17Svc.CaptureAsync([PQShell.Modern.Lab.LabTargetCard]@{ Key = 'node:s'; DisplayName = 'stg-s'; Group = $GroupEnum::WindowsStages; State = $StateEnum::Sleeping; SupportsScreenshot = $true }).GetAwaiter().GetResult()
    $refOff = $c17Svc.CaptureAsync([PQShell.Modern.Lab.LabTargetCard]@{ Key = 'SER_OFF'; DisplayName = 'off'; Group = $GroupEnum::AndroidDevices; State = $StateEnum::Offline; SupportsScreenshot = $true }).GetAwaiter().GetResult()
    $refUnr = $c17Svc.CaptureAsync([PQShell.Modern.Lab.LabTargetCard]@{ Key = 'node:u'; DisplayName = 'unr'; Group = $GroupEnum::WindowsStages; State = $StateEnum::Unreachable; SupportsScreenshot = $true }).GetAwaiter().GetResult()
    $refBro = $c17Svc.CaptureAsync([PQShell.Modern.Lab.LabTargetCard]@{ Key = 'browser:qa'; DisplayName = 'qa'; Group = $GroupEnum::BrowserProfiles; State = $StateEnum::Online; SupportsScreenshot = $false }).GetAwaiter().GetResult()
    $refAvd = $c17Svc.CaptureAsync([PQShell.Modern.Lab.LabTargetCard]@{ Key = 'avd:P9'; DisplayName = 'P9'; Group = $GroupEnum::Emulators; State = $StateEnum::Unknown; SupportsScreenshot = $true }).GetAwaiter().GetResult()
    $holdCard = [PQShell.Modern.Lab.LabTargetCard]@{
        Key = 'node:h'; DisplayName = 'stg-h'; Group = $GroupEnum::WindowsStages; State = $StateEnum::OwnerHeld; SupportsScreenshot = $true
        Lease = [PQShell.Modern.Lab.LabLeaseInfo]@{ Key = 'node:h'; IsOwnerHold = $true; Reason = 'Manual review' }
    }
    $refHoldAuto = $c17Svc.CaptureAsync($holdCard, $false).GetAwaiter().GetResult()
    $callsAfterRefusals = $c17Calls.Count
    $okHoldManual = $c17Svc.CaptureAsync($holdCard, $true).GetAwaiter().GetResult()
    $cliHoldExit3 = $c17Svc.CaptureAsync([PQShell.Modern.Lab.LabTargetCard]@{ Key = 'node:hc'; DisplayName = 'hold-cli'; Group = $GroupEnum::WindowsStages; State = $StateEnum::Running; SupportsScreenshot = $true }).GetAwaiter().GetResult()
    $c17Svc.Dispose()

    Assert-Check '17.1 non-waking refusals (0 CLI calls) & manual owner capture & CLI exit-3 hold' (
        (-not $refSleep.Ok) -and $refSleep.ObservedTargetState -eq $StateEnum::Sleeping -and (-not $refSleep.RetrySuggested) -and
        (-not $refOff.Ok) -and $refOff.ObservedTargetState -eq $StateEnum::Offline -and $refOff.RetrySuggested -and
        (-not $refUnr.Ok) -and $refUnr.ObservedTargetState -eq $StateEnum::Unreachable -and
        (-not $refBro.Ok) -and (-not $refAvd.Ok) -and
        (-not $refHoldAuto.Ok) -and $refHoldAuto.ObservedTargetState -eq $StateEnum::OwnerHeld -and $refHoldAuto.ErrorMessage -match 'Manual review' -and
        $callsAfterRefusals -eq 0 -and
        $okHoldManual.Ok -and
        (-not $cliHoldExit3.Ok) -and $cliHoldExit3.ObservedTargetState -eq $StateEnum::OwnerHeld -and (-not $cliHoldExit3.RetrySuggested)
    ) "callsAfterRefusals=$callsAfterRefusals manualOk=$($okHoldManual.Ok) cliHold=$($cliHoldExit3.ObservedTargetState)"

    # ---- 18: LabScreenshotService single-flight concurrency guard per target ----
    $c18 = New-ScratchDir 'case18-singleflight'
    $c18Tcs = [Threading.Tasks.TaskCompletionSource[PQShell.Modern.Lab.LabCliResponse]]::new()
    $c18CallsA = 0
    $c18Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, Threading.CancellationToken, Threading.Tasks.Task[PQShell.Modern.Lab.LabCliResponse]]] {
        param($req, $ct)
        $outIdx = [Array]::IndexOf([string[]]$req.Arguments, '-Out')
        $outPath = [string]$req.Arguments[$outIdx + 1]
        if ($req.Arguments -contains 'stg-a') {
            $script:c18CallsA++
            Write-SamplePng $outPath 800 600
            return $c18Tcs.Task
        }
        Write-SamplePng $outPath 640 480
        return [Threading.Tasks.Task]::FromResult([PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0 })
    })
    $script:c18CallsA = 0
    $c18Svc = [PQShell.Modern.Lab.LabScreenshotService]::new([PQShell.Modern.Lab.LabScreenshotServiceOptions]@{
        PortfolioRoot = $c18
        TempShotsRoot = (Join-Path $c18 'shots')
        Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c18Runner)
    $cardA = [PQShell.Modern.Lab.LabTargetCard]@{ Key = 'node:a'; DisplayName = 'stg-a'; Group = $GroupEnum::WindowsStages; State = $StateEnum::Running; SupportsScreenshot = $true }
    $cardB = [PQShell.Modern.Lab.LabTargetCard]@{ Key = 'node:b'; DisplayName = 'stg-b'; Group = $GroupEnum::WindowsStages; State = $StateEnum::Running; SupportsScreenshot = $true }
    $tA1 = $c18Svc.CaptureAsync($cardA)
    $tA2 = $c18Svc.CaptureAsync($cardA)
    $tB = $c18Svc.CaptureAsync($cardB)
    $rA2 = $tA2.GetAwaiter().GetResult()
    $rB = $tB.GetAwaiter().GetResult()
    $c18Tcs.SetResult([PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0 })
    $rA1 = $tA1.GetAwaiter().GetResult()
    $c18Svc.Dispose()

    Assert-Check '18.1 single-flight guard per target allows parallel capture on distinct target' (
        $rA2.AlreadyInFlight -and (-not $rA2.Ok) -and $script:c18CallsA -eq 1 -and
        $rB.Ok -and (-not $rB.AlreadyInFlight) -and
        $rA1.Ok
    ) "callsA=$script:c18CallsA a2=$($rA2.AlreadyInFlight) b=$($rB.Ok) a1=$($rA1.Ok)"

    # ---- 19: LabPreviewController default-OFF 5s auto-preview timer lifecycle ----
    $c19 = New-ScratchDir 'case19-preview'
    $c19Timer = [LabTestStubTimerFactory]::new()
    $script:c19FailSleep = $false
    $script:c19Pending = $null
    $c19Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, Threading.CancellationToken, Threading.Tasks.Task[PQShell.Modern.Lab.LabCliResponse]]] {
        param($req, $ct)
        if ($script:c19FailSleep) {
            return [Threading.Tasks.Task]::FromResult([PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 2; StandardError = 'stage is sleeping' })
        }
        $outIdx = [Array]::IndexOf([string[]]$req.Arguments, '-Out')
        $outPath = [string]$req.Arguments[$outIdx + 1]
        Write-SamplePng $outPath 1600 900
        if ($null -ne $script:c19Pending) {
            return $script:c19Pending.Task
        }
        return [Threading.Tasks.Task]::FromResult([PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0 })
    })
    $c19Svc = [PQShell.Modern.Lab.LabScreenshotService]::new([PQShell.Modern.Lab.LabScreenshotServiceOptions]@{
        PortfolioRoot = $c19
        TempShotsRoot = (Join-Path $c19 'shots')
        Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c19Runner)
    $c19Ctrl = [PQShell.Modern.Lab.LabPreviewController]::new($c19Svc, [PQShell.Modern.Lab.LabPreviewControllerOptions]@{
        TimerFactory = $c19Timer
        OwnsScreenshotService = $true
    })
    $defaultOff = (-not $c19Ctrl.AutoPreviewEnabled) -and ($c19Ctrl.AutoPreviewInterval.TotalMilliseconds -eq 5000)

    $stg1 = [PQShell.Modern.Lab.LabTargetCard]@{ Key = 'node:p1'; DisplayName = 'p1'; Group = $GroupEnum::WindowsStages; State = $StateEnum::Running; SupportsScreenshot = $true }
    $stg2 = [PQShell.Modern.Lab.LabTargetCard]@{ Key = 'node:p2'; DisplayName = 'p2'; Group = $GroupEnum::WindowsStages; State = $StateEnum::Running; SupportsScreenshot = $true }
    $stgSleep = [PQShell.Modern.Lab.LabTargetCard]@{ Key = 'node:ps'; DisplayName = 'ps'; Group = $GroupEnum::WindowsStages; State = $StateEnum::Sleeping; SupportsScreenshot = $true }

    # Refuse enabling auto-preview on sleeping target
    $c19Ctrl.SelectTarget($stgSleep)
    $c19Ctrl.SetAutoPreviewEnabled($true)
    $refusedSleepAuto = (-not $c19Ctrl.AutoPreviewEnabled) -and ($c19Timer.Entries.Count -eq 0)

    # Enable on running stage -> single-shot 5000 ms scheduled
    $c19Ctrl.SelectTarget($stg1)
    $c19Ctrl.SetAutoPreviewEnabled($true)
    $armedCount1 = $c19Timer.Entries.Count
    $armedDelayOk = ($armedCount1 -eq 1 -and $c19Timer.Entries[0].Delay.TotalMilliseconds -eq 5000)

    # Fire tick while capture blocks -> no overlapping timer armed until completion
    $script:c19Pending = [Threading.Tasks.TaskCompletionSource[PQShell.Modern.Lab.LabCliResponse]]::new()
    $c19Timer.Entries[0].Fire()
    $countDuringCapture = $c19Timer.Entries.Count
    $script:c19Pending.SetResult([PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0 })
    $null = $c19Ctrl.ActiveCaptureTask.GetAwaiter().GetResult()
    $script:c19Pending = $null
    $metaUpdated = ($c19Ctrl.SurfaceController.Metadata.PixelWidth -eq 1600 -and $c19Ctrl.SurfaceController.Metadata.PixelHeight -eq 900)
    $rearmedAfterDone = ($c19Timer.Entries.Count -eq 2)

    # Auto-pause on target switch & metadata cleared
    $c19Ctrl.SelectTarget($stg2)
    $pausedOnSwitch = (-not $c19Ctrl.AutoPreviewEnabled) -and $c19Timer.Entries[1].Disposed -and ($c19Ctrl.SurfaceController.Metadata.PixelWidth -eq 0)

    # Auto-pause on pane close
    $c19Ctrl.SetAutoPreviewEnabled($true)
    $c19Ctrl.NotifyPaneClosed()
    $pausedOnClose = (-not $c19Ctrl.AutoPreviewEnabled) -and $c19Timer.Entries[2].Disposed

    # Auto-pause on window deactivate
    $c19Ctrl.SetPaneVisible($true)
    $c19Ctrl.SetAutoPreviewEnabled($true)
    $c19Ctrl.SetWindowActive($false)
    $pausedOnDeactivate = (-not $c19Ctrl.AutoPreviewEnabled) -and $c19Timer.Entries[3].Disposed

    # Auto-pause when capture reports Sleeping
    $c19Ctrl.SetWindowActive($true)
    $c19Ctrl.SetAutoPreviewEnabled($true)
    $script:c19FailSleep = $true
    $c19Timer.Entries[4].Fire()
    $null = $c19Ctrl.ActiveCaptureTask.GetAwaiter().GetResult()
    $pausedOnSleepErr = (-not $c19Ctrl.AutoPreviewEnabled) -and ($c19Ctrl.AutoPreviewPauseReason -match 'sleeping')

    $c19Ctrl.Dispose()
    $c19Ctrl.Dispose()

    Assert-Check '19.1 LabPreviewController default-OFF 5s timer lifecycle & auto-pause triggers' (
        $defaultOff -and $refusedSleepAuto -and $armedDelayOk -and
        $countDuringCapture -eq 1 -and $metaUpdated -and $rearmedAfterDone -and
        $pausedOnSwitch -and $pausedOnClose -and $pausedOnDeactivate -and $pausedOnSleepErr
    ) "defOff=$defaultOff sleepRef=$refusedSleepAuto armed=$armedDelayOk during=$countDuringCapture rearm=$rearmedAfterDone switch=$pausedOnSwitch close=$pausedOnClose deact=$pausedOnDeactivate sleepErr=$pausedOnSleepErr"

    # ---- 20: Bounded temp-file pruning and Dispose cleanup ----
    $c20 = New-ScratchDir 'case20-prune'
    $c20Outside = Join-Path $c20 'outside-keep.png'
    Write-SamplePng $c20Outside 100 100
    $c20Root = Join-Path $c20 'shots'
    $c20Seq = 0
    $c20Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        $script:c20Seq++
        $outIdx = [Array]::IndexOf([string[]]$req.Arguments, '-Out')
        Write-SamplePng ([string]$req.Arguments[$outIdx + 1]) (100 + $script:c20Seq) 100
        return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0 }
    })
    $script:c20Seq = 0
    $c20DefaultSvc = [PQShell.Modern.Lab.LabScreenshotService]::new()
    $defaultTempOk = $c20DefaultSvc.TempShotsRoot.EndsWith('\pqshell-lab-shots', [StringComparison]::OrdinalIgnoreCase)
    $c20DefaultSvc.Dispose()

    $c20Svc = [PQShell.Modern.Lab.LabScreenshotService]::new([PQShell.Modern.Lab.LabScreenshotServiceOptions]@{
        PortfolioRoot = $c20
        TempShotsRoot = $c20Root
        Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c20Runner)
    $tA = [PQShell.Modern.Lab.LabTargetCard]@{ Key = 'node:pruneA'; DisplayName = 'pA'; Group = $GroupEnum::WindowsStages; State = $StateEnum::Running; SupportsScreenshot = $true }
    $tB = [PQShell.Modern.Lab.LabTargetCard]@{ Key = 'node:pruneB'; DisplayName = 'pB'; Group = $GroupEnum::WindowsStages; State = $StateEnum::Running; SupportsScreenshot = $true }
    $null = $c20Svc.CaptureAsync($tA).GetAwaiter().GetResult()
    $null = $c20Svc.CaptureAsync($tA).GetAwaiter().GetResult()
    $lastA = $c20Svc.CaptureAsync($tA).GetAwaiter().GetResult()
    $lastB = $c20Svc.CaptureAsync($tB).GetAwaiter().GetResult()
    $filesInA = @([IO.Directory]::GetFiles((Split-Path -Parent $lastA.ImagePath)))
    $filesInB = @([IO.Directory]::GetFiles((Split-Path -Parent $lastB.ImagePath)))
    $c20Svc.Dispose()
    $filesAfterDispose = if ([IO.Directory]::Exists($c20Root)) { @([IO.Directory]::GetFiles($c20Root, '*', [IO.SearchOption]::AllDirectories)).Count } else { 0 }
    $outsideSurvived = [IO.File]::Exists($c20Outside)

    Assert-Check '20.1 bounded temp-file pruning retains latest per target and Dispose leaves outside files' (
        $defaultTempOk -and $filesInA.Count -eq 1 -and $filesInA[0] -ceq $lastA.ImagePath -and
        $filesInB.Count -eq 1 -and $filesInB[0] -ceq $lastB.ImagePath -and
        $filesAfterDispose -eq 0 -and $outsideSurvived
    ) "defaultTemp=$defaultTempOk countA=$($filesInA.Count) countB=$($filesInB.Count) afterDispose=$filesAfterDispose outside=$outsideSurvived"

    # ---- 21: SaveImageToFile atomic .png copy/validation and CopyLatestImage / SaveLatestImage helpers ----
    $c21 = New-ScratchDir 'case21-save'
    $c21Src = Join-Path $c21 'source.png'
    Write-SamplePng $c21Src 320 240
    $srcBytes = [IO.File]::ReadAllBytes($c21Src)
    $badExt = [PQShell.Modern.Lab.LabScreenshotService]::SaveImageToFile($c21Src, (Join-Path $c21 'out.jpg'))
    $missingSrc = [PQShell.Modern.Lab.LabScreenshotService]::SaveImageToFile((Join-Path $c21 'nope.png'), (Join-Path $c21 'out.png'))
    $destPng = Join-Path $c21 'nested\saved.png'
    $okSave1 = [PQShell.Modern.Lab.LabScreenshotService]::SaveImageToFile($c21Src, $destPng)
    $okSave2 = [PQShell.Modern.Lab.LabScreenshotService]::SaveImageToFile($c21Src, $destPng)
    $destBytes = [IO.File]::ReadAllBytes($destPng)
    $leftoverTmps = @([IO.Directory]::GetFiles((Split-Path -Parent $destPng), '*.tmp')).Count

    $c21Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        $outIdx = [Array]::IndexOf([string[]]$req.Arguments, '-Out')
        Write-SamplePng ([string]$req.Arguments[$outIdx + 1]) 500 300
        return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0 }
    })
    $c21Svc = [PQShell.Modern.Lab.LabScreenshotService]::new([PQShell.Modern.Lab.LabScreenshotServiceOptions]@{
        PortfolioRoot = $c21
        TempShotsRoot = (Join-Path $c21 'shots')
    }, $c21Runner)
    $script:copiedPath = ''
    $c21Ctrl = [PQShell.Modern.Lab.LabPreviewController]::new($c21Svc, [PQShell.Modern.Lab.LabPreviewControllerOptions]@{
        CopyImageToClipboard = ([Func[string, PQShell.Modern.Surfaces.ImageMetadata, bool]] {
            param([string]$p, [PQShell.Modern.Surfaces.ImageMetadata]$m)
            $script:copiedPath = $p
            return $true
        })
        OwnsScreenshotService = $true
    })
    $emptySave = $c21Ctrl.SaveLatestImage((Join-Path $c21 'empty.png'))
    $emptyCopy = $c21Ctrl.CopyLatestImage()
    $c21Ctrl.SelectTarget([PQShell.Modern.Lab.LabTargetCard]@{ Key = 'node:c21'; DisplayName = 'c21'; Group = $GroupEnum::WindowsStages; State = $StateEnum::Running; SupportsScreenshot = $true })
    $cap21 = $c21Ctrl.CaptureNowAsync($true).GetAwaiter().GetResult()
    $ctrlCopy = $c21Ctrl.CopyLatestImage()
    $ctrlSave = $c21Ctrl.SaveLatestImage((Join-Path $c21 'from-ctrl.png'))
    $c21Ctrl.Dispose()

    $bytesMatch = ($destBytes.Length -eq $srcBytes.Length) -and (([Convert]::ToBase64String($destBytes)) -ceq ([Convert]::ToBase64String($srcBytes)))
    Assert-Check '21.1 SaveImageToFile atomic .png copy & LabPreviewController Copy/Save helpers' (
        (-not $badExt.Ok) -and ($badExt.Message -match '\.png') -and
        (-not $missingSrc.Ok) -and
        $okSave1.Ok -and $okSave2.Ok -and $bytesMatch -and $leftoverTmps -eq 0 -and
        (-not $emptySave.Ok) -and (-not $emptyCopy.Ok) -and
        $cap21.Ok -and $ctrlCopy.Ok -and ($script:copiedPath -ceq $cap21.ImagePath) -and
        $ctrlSave.Ok -and [IO.File]::Exists((Join-Path $c21 'from-ctrl.png'))
    ) "badExt=$($badExt.Ok) save=$($okSave1.Ok)/$($okSave2.Ok) match=$bytesMatch tmps=$leftoverTmps copy=$($ctrlCopy.Ok) ctrlSave=$($ctrlSave.Ok)"

    # ---- 22: LabThemeAdapter token compliance, glyphs, badges & formatters (CANONR-1052) ----
    . (Join-Path $PSScriptRoot '_pqshell-uikit-ref.ps1')
    $uikitSupport = Get-PqUiKitTestSupport -RepoRoot $root
    $tokensObj = $uikitSupport.Tokens

    $LabTheme = [PQShell.Modern.Lab.LabThemeAdapter]
    $PressureEnum = [PQShell.Modern.Lab.LabResourcePressureLevel]
    $FilterEnum = [PQShell.Modern.Lab.LabTargetFilter]
    $usedRoles = @($LabTheme::AllRolesUsed())
    $roleIssues = [Collections.Generic.List[string]]::new()
    foreach ($themeName in @('light', 'dark', 'contrast')) {
        $themeRoles = $tokensObj.themes.$themeName.roles.PSObject.Properties.Name
        foreach ($r in $usedRoles) {
            if ($r -match '#[0-9A-Fa-f]{3,8}') { $roleIssues.Add("$themeName`: hex $r") }
            if (-not [PQShell.Modern.Surfaces.RichSurfaceThemeTokenMap]::KnownUiKitRoles.Contains($r)) { $roleIssues.Add("unknown KnownUiKitRole $r") }
            if ($themeRoles -notcontains $r) { $roleIssues.Add("$themeName`: missing role $r") }
        }
    }
    Assert-Check '22.1 LabThemeAdapter roles valid across light/dark/contrast and KnownUiKitRoles' (
        $usedRoles.Count -gt 0 -and $roleIssues.Count -eq 0
    ) ($roleIssues -join '; ')

    $glyphsText = [IO.File]::ReadAllText((Join-Path $root 'tools\harness\portfolio\gui\modern\Host\PqKitGlyphs.cs'))
    $missingGlyphs = @($LabTheme::AllGlyphsUsed() | Where-Object { -not (Test-PqGlyphAvailable -GlyphId $_ -PqKitGlyphsText $glyphsText -UiKitSupport $uikitSupport) })
    Assert-Check '22.2 LabThemeAdapter glyph IDs exist in PqKitGlyphs.cs or KitGlyphPack.Default' ($missingGlyphs.Count -eq 0) ($missingGlyphs -join ',')

    $stateBadges = @([Enum]::GetValues($StateEnum) | ForEach-Object { $LabTheme::ForTargetState($_).Badge })
    $livenessBadges = @([Enum]::GetValues($LivenessEnum) | ForEach-Object { $LabTheme::ForLeaseLiveness($_).Badge })
    $requiredBadges = @('[ONLINE]', '[RUNNING]', '[SLEEPING]', '[OWNER HOLD]', '[LEASED]', '[STALE]', '[OFFLINE]')
    $allBadges = @($stateBadges + $livenessBadges)
    $missingBadges = @($requiredBadges | Where-Object { $allBadges -notcontains $_ })
    $groupTitles = @([Enum]::GetValues($GroupEnum) | ForEach-Object { $LabTheme::GroupTitle($_) }) -join '|'
    $sampleLease = [PQShell.Modern.Lab.LabLeaseInfo]@{
        Key = 'node:s1'; SessionId = 'sess-9'; Holder = 'tab2'; Project = 'projA'; Reason = 'Smoke run'
        ClaimedAt = $now.AddMinutes(-85); AgeMinutes = 85; Liveness = $LivenessEnum::ForeignStale; IsStale = $true
    }
    $leaseText = $LabTheme::FormatLeaseSummary($sampleLease)
    $stageSpecs = $LabTheme::FormatTargetSpecs([PQShell.Modern.Lab.LabTargetCard]@{
        Group = $GroupEnum::WindowsStages; VmName = 'STGVM'; Resolution = '1920x1080'; DisplayScale = '125%'; FreeDiskText = '40 GB'
    })
    $phoneSpecs = $LabTheme::FormatTargetSpecs([PQShell.Modern.Lab.LabTargetCard]@{
        Group = $GroupEnum::AndroidDevices; Transport = 'USB'; DeviceModel = 'Pixel 9'; OsVersion = '16'; SdkVersion = '36'; BatteryPercent = 82; ScreenState = 'on'
    })
    Assert-Check '22.3 LabThemeAdapter non-color badges, pressure levels, group titles & formatters' (
        $missingBadges.Count -eq 0 -and
        $LabTheme::ComputeResourcePressure(0, 0, 0) -eq $PressureEnum::Unconfigured -and
        $LabTheme::ComputeResourcePressure(0, 4, 0) -eq $PressureEnum::Idle -and
        $LabTheme::ComputeResourcePressure(1, 4, 0) -eq $PressureEnum::Normal -and
        $LabTheme::ComputeResourcePressure(3, 4, 0) -eq $PressureEnum::High -and
        $LabTheme::ComputeResourcePressure(1, 4, 1) -eq $PressureEnum::High -and
        $LabTheme::ComputeResourcePressure(4, 4, 0) -eq $PressureEnum::AtCapacity -and
        $groupTitles -ceq 'Android Phones & Watches|Emulators|Windows Stages|Computers|Browser Profiles' -and
        $LabTheme::FormatHeldDuration(0.4) -ceq '<1m' -and
        $LabTheme::FormatHeldDuration(12) -ceq '12m' -and
        $LabTheme::FormatHeldDuration(85) -ceq '1h 25m' -and
        $LabTheme::FormatHeldDuration(2880 + 180) -ceq '2d 3h' -and
        $leaseText.Contains('[STALE]') -and $leaseText.Contains('projA') -and $leaseText.Contains('Smoke run') -and $leaseText.Contains('1h 25m') -and
        $stageSpecs -ceq 'VM STGVM | 1920x1080 | 125% | Free 40 GB' -and
        $phoneSpecs -ceq 'USB | Pixel 9 | Android 16 (API 36) | Battery 82% | Screen on'
    ) "missing=$($missingBadges -join ',') lease=$leaseText"

    # ---- 23: Static W2/W3/W8 UI guard, house style & WPF wiring over modern/Lab/ (CANONR-1052) ----
    $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
    $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
    $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
    $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
    $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
    $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
    $rxDash = [regex]::new('[\u2013\u2014]')
    $xamlInLab = @([IO.Directory]::GetFiles($srcDir, '*.xaml', [IO.SearchOption]::AllDirectories))
    $uiViolations = [Collections.Generic.List[string]]::new()
    if ($xamlInLab.Count -gt 0) { $uiViolations.Add('W2-xaml') }
    foreach ($f in $sources) {
        $leaf = [IO.Path]::GetFileName($f)
        $raw = [IO.File]::ReadAllText($f)
        $code = [regex]::Replace([regex]::Replace($raw, '(?s)/\*.*?\*/', { param($m) $m.Value -replace '[^\r\n]', ' ' }), '(?m)//[^\r\n]*$', '')
        if ($rxW2Control.IsMatch($code)) { $uiViolations.Add("$leaf`: W2-control") }
        if ($rxW2Template.IsMatch($code)) { $uiViolations.Add("$leaf`: W2-template") }
        if ($rxW2KitStyle.IsMatch($code)) { $uiViolations.Add("$leaf`: W2-kit-style") }
        if ($rxW2WinSub.IsMatch($code)) { $uiViolations.Add("$leaf`: W2-window-subclass") }
        if ($rxW3Colour.IsMatch($code)) { $uiViolations.Add("$leaf`: W3-colour") }
        if ($rxW8WinForms.IsMatch($code)) { $uiViolations.Add("$leaf`: W8-winforms") }
        if ($raw.Contains('...')) { $uiViolations.Add("$leaf`: triple-dot") }
        if ($rxDash.IsMatch($raw)) { $uiViolations.Add("$leaf`: em/en dash") }
        if ([regex]::IsMatch($raw, $destrRx)) { $uiViolations.Add("$leaf`: destructive-android-verb") }
    }
    $viewRaw = [IO.File]::ReadAllText((Join-Path $srcDir 'LabManagerView.cs'))
    $cardsRaw = [IO.File]::ReadAllText((Join-Path $srcDir 'LabTargetCardListControl.cs'))
    Assert-Check '23.1 UI guard negative self-checks catch all violation classes' (
        $rxW2Control.IsMatch('var b = new Button();') -and
        $rxW2Template.IsMatch('var t = new DataTemplate();') -and
        $rxW2KitStyle.IsMatch('var s = "Kit.Primary";') -and
        $rxW2WinSub.IsMatch('class Bad : KitWindow') -and
        $rxW3Colour.IsMatch('var h = "#AABBCC";') -and
        $rxW8WinForms.IsMatch('MessageBox.Show("x");') -and
        $rxDash.IsMatch("a $([char]0x2014) b")
    )
    Assert-Check '23.2 W2/W3/W8, zero-hex, house-style, destructive-verb & WPF wiring clean on modern/Lab/' (
        $uiViolations.Count -eq 0 -and
        $viewRaw.Contains('ImagePreviewHost') -and
        $viewRaw.Contains('SaveFileDialog') -and
        $viewRaw.Contains('Clipboard.SetImage') -and
        $viewRaw.Contains('Save Image..') -and
        $cardsRaw.Contains('QuestionDialog') -and
        $cardsRaw.Contains('KitDialogs.Show')
    ) ($uiViolations -join '; ')

    # ---- 24: LabResourceStripController chips, tooltips, Sweep Stale, Refresh & Rest Idle ----
    $c24 = New-ScratchDir 'case24-strip'
    Write-Utf8 (Join-Path $c24 'stage.json') '{"stages":[{"name":"stg-idle","ssh":"si","leaseKey":"node:idle","vm":"VM_IDLE"},{"name":"stg-busy","ssh":"sb","leaseKey":"node:busy","vm":"VM_BUSY"}]}'
    Write-Utf8 (Join-Path $c24 'registry.json') '{"resources":{"build":3,"emulator":2}}'
    Write-Utf8 (Join-Path $c24 'resources\build\alpha__T1.json') (@{ token = 'build'; repo = 'alpha'; id = 'T1'; pid = 101; pass = 'p1'; at = $now.AddMinutes(-3).ToString('o') } | ConvertTo-Json)
    Write-Utf8 (Join-Path $c24 'devices\node_busy.json') (@{
        id = 'node:busy'; sessionId = 'other-live'; project = 'beta'; pid = 102; reason = 'CI run'
        claimedAt = $now.AddMinutes(-5).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    Write-Utf8 (Join-Path $c24 'devices\ser_stale.json') (@{
        id = 'ser-stale'; sessionId = 'dead-s'; project = 'gamma'; pid = 9999; reason = 'Old run'
        claimedAt = $now.AddMinutes(-90).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-90).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    $c24Calls = [Collections.Generic.List[string]]::new()
    $c24Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        $sig = "$($req.ScriptName) $($req.Arguments -join ' ')"
        $c24Calls.Add($sig)
        if ($sig -match 'Sweep') {
            return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0; StandardOutput = '{"outcome":"swept","removed":["ser-stale"]}' }
        }
        return [PQShell.Modern.Lab.LabCliResponse]@{
            ExitCode = 0
            StandardOutput = '{"outcome":"rest","ids":["node:idle","node:busy"],"rested":["device-rest: node:idle asleep (VM VM_IDLE saved).","device-rest: node:busy is in use, left alone."]}'
        }
    })
    $c24Alive = [Func[int, Nullable[DateTimeOffset], bool]] { param($p, $r) return ($p -lt 500) }
    $c24Svc = [PQShell.Modern.Lab.LabControlService]::new([PQShell.Modern.Lab.LabControlServiceOptions]@{
        PortfolioRoot = $c24; CurrentSessionId = 'me-sess'; Clock = ([Func[DateTimeOffset]] { return $now }); IsProcessAlive = $c24Alive
    }, $c24Runner, $reader)
    $c24Coord = [PQShell.Modern.Lab.LabCoordinator]::new([PQShell.Modern.Lab.LabCoordinatorOptions]@{
        PortfolioRoot = $c24; CurrentSessionId = 'me-sess'; Clock = ([Func[DateTimeOffset]] { return $now }); IsProcessAlive = $c24Alive
    }, $c24Svc, $reader)
    $null = $c24Coord.RefreshNow($now)
    $stripCtrl = [PQShell.Modern.Lab.LabResourceStripController]::new($c24Coord)
    $buildChip = @($stripCtrl.State.TokenChips | Where-Object { $_.Token -ceq 'build' })[0]
    $emuChip = @($stripCtrl.State.TokenChips | Where-Object { $_.Token -ceq 'emulator' })[0]
    $stageChip = @($stripCtrl.State.TokenChips | Where-Object { $_.Token -ceq 'stage' })[0]
    $null = $stripCtrl.RefreshPassive()
    $passiveCliCalls = $c24Calls.Count
    $sweepOut = $stripCtrl.SweepStaleAsync().GetAwaiter().GetResult()
    $restOut = $stripCtrl.RestAllIdleTargetsAsync().GetAwaiter().GetResult()
    $stripCtrl.Dispose()
    $c24Coord.Dispose()
    Assert-Check '24.1 LabResourceStripController chips, tooltips, passive refresh, Sweep Stale & Rest Idle' (
        $buildChip.DisplayLabel.Contains('Build 1/3') -and $buildChip.TooltipText.Contains('alpha:T1') -and
        $emuChip.DisplayLabel.Contains('Emulator 0/2') -and
        $stageChip.DisplayLabel.Contains('Stage 1/2') -and
        $stripCtrl.State.StaleLeaseCount -eq 1 -and
        $stripCtrl.State.SweepButtonCaption -ceq 'Sweep Stale (1)' -and
        $passiveCliCalls -eq 0 -and
        $sweepOut.Ok -and $sweepOut.SweptCount -eq 1 -and
        $restOut.Ok -and (($restOut.RestedKeys -join ',') -ceq 'node:idle') -and (($restOut.SkippedKeys -join ',') -ceq 'node:busy')
    ) "build=$($buildChip.DisplayLabel) stale=$($stripCtrl.State.StaleLeaseCount) passiveCalls=$passiveCliCalls"

    # ---- 25: LabTargetCardListController grouping, filters, Owner Hold gating, Health & APK ----
    $c25 = New-ScratchDir 'case25-cards'
    $c25Del = Join-Path $c25 'delivery'
    $c25Repo = Join-Path $c25 'app-repo'
    Write-Utf8 (Join-Path $c25Repo '.sza-profile.json') '{"android":{"packageId":"org.example.demo"}}'
    Write-Utf8 (Join-Path $c25 'repos.json') (@{ repos = @(@{ key = 'demo'; path = $c25Repo }) } | ConvertTo-Json -Depth 4)
    Write-Utf8 (Join-Path $c25Del 'demo\LATEST') "2026.12.25`n"
    Write-Utf8 (Join-Path $c25Del 'demo\2026.12.25\demo-release.apk') 'apk-bytes'
    Write-Utf8 (Join-Path $c25 'stage.json') '{"stages":[{"name":"stg-free","ssh":"sf","leaseKey":"node:free","vm":"VF"},{"name":"stg-for","ssh":"sfor","leaseKey":"node:for","vm":"VFOR"},{"name":"stg-hold","ssh":"sh","leaseKey":"node:hold","vm":"VH"}]}'
    Write-Utf8 (Join-Path $c25 'devices\node_for.json') (@{
        id = 'node:for'; sessionId = 'foreign-sess'; project = 'other'; pid = 105; reason = 'Busy run'
        claimedAt = $now.AddMinutes(-3).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    Write-Utf8 (Join-Path $c25 'devices\node_hold.json') (@{
        id = 'node:hold'; sessionId = 'owner-hold'; project = 'pqshell'; reason = 'Testing manually'
        claimedAt = $now.AddMinutes(-10).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    $c25Calls = [Collections.Generic.List[string]]::new()
    $c25Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        $c25Calls.Add("$($req.ScriptName) $($req.Arguments -join ' ')")
        return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0; StandardOutput = '{"ok":true}' }
    })
    $c25Alive = [Func[int, Nullable[DateTimeOffset], bool]] { param($p, $r) return $true }
    $c25And = [Func[PQShell.Modern.Lab.LabAndroidPassiveInput]] {
        return [PQShell.Modern.Lab.LabAndroidPassiveInput]@{
            AndroidDevicesJson = '{"ok":true,"data":[{"id":"SER_P1","state":"ok","physical":true,"formFactor":"phone","model":"Pixel 9","android":"16","sdk":"36"},{"id":"emulator-5554","state":"ok","physical":false,"formFactor":"emulator","avdName":"P9_AVD"}]}'
            AdbDevicesLongOutput = "List of devices attached`nSER_OFF offline model:OldPhone`n"
        }
    }
    $c25Svc = [PQShell.Modern.Lab.LabControlService]::new([PQShell.Modern.Lab.LabControlServiceOptions]@{
        PortfolioRoot = $c25; CurrentSessionId = 'me-sess'; Clock = ([Func[DateTimeOffset]] { return $now }); IsProcessAlive = $c25Alive
    }, $c25Runner, $reader)
    $c25Coord = [PQShell.Modern.Lab.LabCoordinator]::new([PQShell.Modern.Lab.LabCoordinatorOptions]@{
        PortfolioRoot = $c25; DeliveryRoot = $c25Del; ConfiguredBrowserProfiles = [string[]]@('qa-web')
        CurrentSessionId = 'me-sess'; Clock = ([Func[DateTimeOffset]] { return $now }); IsProcessAlive = $c25Alive
        ReadAndroidPassiveInput = $c25And
    }, $c25Svc, $reader)
    $null = $c25Coord.RefreshNow($now)

    # Null confirmer MUST fail closed on foreign-live target
    $cardsFailClosed = [PQShell.Modern.Lab.LabTargetCardListController]::new($c25Coord, $null, $FilterEnum::All)
    $fcSections = ($cardsFailClosed.Sections | ForEach-Object { $_.Title }) -join '|'
    $hasBanner = $cardsFailClosed.WarningBanner.IsVisible -and $cardsFailClosed.WarningBanner.RetrySuggested
    $holdCardVm = @($cardsFailClosed.VisibleCards | Where-Object { $_.Key -ceq 'node:hold' })[0]
    $nullConfirmRes = $cardsFailClosed.ToggleOwnerHoldAsync('node:for', 'Override attempt').GetAwaiter().GetResult()
    $healthOnHold = $cardsFailClosed.CheckHealthAsync('node:hold').GetAwaiter().GetResult()
    $cardsFailClosed.SetFilter($FilterEnum::WindowsStages)
    $stagesOnlyOk = ($cardsFailClosed.VisibleCards.Count -eq 3) -and (@($cardsFailClosed.VisibleCards | Where-Object { $_.Group -ne $GroupEnum::WindowsStages }).Count -eq 0)
    $cardsFailClosed.Dispose()

    $confirmer = [LabTestStubConfirmer]::new()
    $cardsCtrl = [PQShell.Modern.Lab.LabTargetCardListController]::new($c25Coord, $confirmer, $FilterEnum::All)
    $confirmer.Answer = $false
    $declinedRes = $cardsCtrl.ToggleOwnerHoldAsync('node:for', 'Wait').GetAwaiter().GetResult()
    $confirmer.Answer = $true
    $cardsCtrl.SetOwnerHoldNote('Testing manually')
    $confirmedRes = $cardsCtrl.ToggleOwnerHoldAsync('node:for').GetAwaiter().GetResult()
    $forAfterHold = @($cardsCtrl.VisibleCards | Where-Object { $_.Key -ceq 'node:for' })[0]
    $apkOpt = $cardsCtrl.DeliveredApks[0]
    $apkRes = $cardsCtrl.InstallAndLaunchApkAsync($apkOpt, 'SER_P1').GetAwaiter().GetResult()
    $cardsCtrl.Dispose()
    $c25Coord.Dispose()
    Assert-Check '25.1 LabTargetCardListController groups, filters, Owner Hold gating, Health refusal & APK install' (
        $fcSections -ceq 'Android Phones & Watches|Emulators|Windows Stages|Browser Profiles' -and
        $hasBanner -and
        (-not $holdCardVm.CanCheckHealth) -and $holdCardVm.CheckHealthDisabledReason.Contains('Owner Hold') -and
        (-not $healthOnHold.Ok) -and $healthOnHold.SkippedOwnerHold -and
        (-not $nullConfirmRes.Ok) -and $nullConfirmRes.RequiresForeignOverrideConfirmation -and
        $stagesOnlyOk -and
        (-not $declinedRes.Ok) -and $confirmer.CallCount -eq 2 -and
        $confirmedRes.Ok -and $forAfterHold.IsOwnerHoldActive -and $forAfterHold.LeaseOwnerLine.Contains('Testing manually') -and
        $apkRes.Ok -and $apkRes.Installed -and $apkRes.Launched
    ) "sections=$fcSections confirmCalls=$($confirmer.CallCount) holdLine=$($forAfterHold.LeaseOwnerLine)"

    # ---- 26: LabManagerViewController master-detail sync, preview pane, auto-preview & Copy/Save ----
    $c26 = New-ScratchDir 'case26-view'
    Write-Utf8 (Join-Path $c26 'stage.json') '{"stages":[{"name":"pv-run","ssh":"pr","leaseKey":"node:pvRun","vm":"VPR"},{"name":"pv-sleep","ssh":"ps","leaseKey":"node:pvSleep","vm":"VPS"}]}'
    $c26Probes = [Collections.Generic.Dictionary[string, PQShell.Modern.Lab.LabStageProbeMetadata]]::new()
    $c26Probes['node:pvRun'] = [PQShell.Modern.Lab.LabStageProbeMetadata]@{ StageKey = 'node:pvRun'; ObservedState = $StateEnum::Running }
    $c26Probes['node:pvSleep'] = [PQShell.Modern.Lab.LabStageProbeMetadata]@{ StageKey = 'node:pvSleep'; ObservedState = $StateEnum::Sleeping }
    $c26Mode = 'ok'
    $c26Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        if ($c26Mode -ceq 'err') {
            return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 2; StandardError = 'host unreachable' }
        }
        $outIdx = [Array]::IndexOf([string[]]$req.Arguments, '-Out')
        if ($outIdx -ge 0) { Write-SamplePng ([string]$req.Arguments[$outIdx + 1]) 1280 720 96 }
        return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0; StandardOutput = 'ok' }
    })
    $c26Svc = [PQShell.Modern.Lab.LabControlService]::new([PQShell.Modern.Lab.LabControlServiceOptions]@{
        PortfolioRoot = $c26; CurrentSessionId = 'me-sess'; Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c26Runner, $reader)
    $c26Coord = [PQShell.Modern.Lab.LabCoordinator]::new([PQShell.Modern.Lab.LabCoordinatorOptions]@{
        PortfolioRoot = $c26; CurrentSessionId = 'me-sess'; Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c26Svc, $reader)
    $c26Coord.UpdateCachedStageProbe($c26Probes['node:pvRun'])
    $c26Coord.UpdateCachedStageProbe($c26Probes['node:pvSleep'])
    $null = $c26Coord.RefreshNow($now)

    $c26ShotSvc = [PQShell.Modern.Lab.LabScreenshotService]::new([PQShell.Modern.Lab.LabScreenshotServiceOptions]@{
        PortfolioRoot = $c26; TempShotsRoot = (Join-Path $c26 'shots'); Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c26Runner)
    $c26Timer = [LabTestStubTimerFactory]::new()
    $c26Preview = [PQShell.Modern.Lab.LabPreviewController]::new($c26ShotSvc, [PQShell.Modern.Lab.LabPreviewControllerOptions]@{
        TimerFactory = $c26Timer; OwnsScreenshotService = $true
    })
    $viewCtrl = [PQShell.Modern.Lab.LabManagerViewController]::new(
        $c26Coord, $c26Preview, $null, $FilterEnum::All, $true, 1500, 'node:pvRun', $true)
    $clampedHigh = ($viewCtrl.PreviewPaneWidth -eq 900)
    $viewCtrl.SetPreviewPaneWidth(100)
    $clampedLow = ($viewCtrl.PreviewPaneWidth -eq 260)
    $defaultAutoOff = (-not $viewCtrl.PreviewState.AutoPreviewEnabled)

    $capOk = $viewCtrl.CaptureSelectedScreenshotAsync().GetAwaiter().GetResult()
    $hasImgAfterCap = $viewCtrl.PreviewState.HasImage -and $viewCtrl.PreviewState.CanCopyOrSave
    $script:viewCopied = ''
    $copyOut = $viewCtrl.CopyLatestImage([Func[string, PQShell.Modern.Surfaces.ImageMetadata, bool]] {
        param($p, $m) $script:viewCopied = $p; return $true
    })
    $savedDest = Join-Path $c26 'exported.png'
    $saveOut = $viewCtrl.SaveLatestImage($savedDest)

    # Enabling auto-preview and collapsing preview pane MUST pause auto-preview immediately
    $viewCtrl.SetAutoPreviewEnabled($true)
    $autoOn = $viewCtrl.PreviewState.AutoPreviewEnabled
    $viewCtrl.SetPreviewPaneVisible($false)
    $pausedOnHide = (-not $viewCtrl.IsPreviewPaneVisible) -and (-not $viewCtrl.PreviewState.AutoPreviewEnabled)

    # Switching to sleeping target updates preview state cleanly without waking
    $null = $viewCtrl.CardList.SelectTarget('node:pvSleep')
    $sleepPreviewOk = $viewCtrl.PreviewState.IsSleeping -and (-not $viewCtrl.PreviewState.CanCapture) -and $viewCtrl.PreviewState.Headline.Contains('sleeping')

    # Error + retry state on running target
    $null = $viewCtrl.CardList.SelectTarget('node:pvRun')
    $c26Mode = 'err'
    $capErr = $viewCtrl.CaptureSelectedScreenshotAsync().GetAwaiter().GetResult()
    $errStateOk = (-not $capErr.Ok) -and $viewCtrl.PreviewState.IsError -and $viewCtrl.PreviewState.CanRetry
    $viewCtrl.Dispose()
    $c26Coord.Dispose()

    Assert-Check '26.1 LabManagerViewController width clamp, default-OFF 5 s auto-preview, Copy/Save, sleep & error/retry states' (
        $clampedHigh -and $clampedLow -and $defaultAutoOff -and
        $capOk.Ok -and $hasImgAfterCap -and
        $copyOut.Ok -and ($script:viewCopied -ceq $capOk.ImagePath) -and
        $saveOut.Ok -and [IO.File]::Exists($savedDest) -and
        $autoOn -and $pausedOnHide -and $sleepPreviewOk -and $errStateOk
    ) "clamp=$clampedLow/$clampedHigh auto=$autoOn/$pausedOnHide sleep=$sleepPreviewOk err=$errStateOk"

    # ---- 27: LabShellBadgeFormatter, LabRemoteHookAdapter & LabManagerPanelModule wiring (CANONR-1053) ----
    $BadgeFmt = [PQShell.Modern.Lab.LabShellBadgeFormatter]
    $BadgeTone = [PQShell.Modern.Lab.LabBadgeVisualTone]
    $OutcomeKind = [PQShell.Modern.Lab.LabRemoteOutcomeKind]

    $idleBadge = $BadgeFmt::Format([PQShell.Modern.Lab.LabInventorySnapshot]::new())
    $liveSnap = [PQShell.Modern.Lab.LabInventorySnapshot]@{
        AllLeases = [PQShell.Modern.Lab.LabLeaseInfo[]]@(
            [PQShell.Modern.Lab.LabLeaseInfo]@{ Key = 'node:a'; Liveness = $LivenessEnum::ForeignLive },
            [PQShell.Modern.Lab.LabLeaseInfo]@{ Key = 'node:b'; Liveness = $LivenessEnum::Mine }
        )
    }
    $liveBadge = $BadgeFmt::Format($liveSnap)
    $holdSnap = [PQShell.Modern.Lab.LabInventorySnapshot]@{
        AllLeases = [PQShell.Modern.Lab.LabLeaseInfo[]]@(
            [PQShell.Modern.Lab.LabLeaseInfo]@{ Key = 'node:a'; Liveness = $LivenessEnum::ForeignLive },
            [PQShell.Modern.Lab.LabLeaseInfo]@{ Key = 'node:h'; Liveness = $LivenessEnum::OwnerHold; IsOwnerHold = $true }
        )
        StaleLeases = [PQShell.Modern.Lab.LabLeaseInfo[]]@(
            [PQShell.Modern.Lab.LabLeaseInfo]@{ Key = 'node:s'; Liveness = $LivenessEnum::ForeignStale; IsStale = $true }
        )
    }
    $holdBadge = $BadgeFmt::Format($holdSnap)
    $staleOnlySnap = [PQShell.Modern.Lab.LabInventorySnapshot]@{
        StaleLeases = [PQShell.Modern.Lab.LabLeaseInfo[]]@(
            [PQShell.Modern.Lab.LabLeaseInfo]@{ Key = 'node:s'; Liveness = $LivenessEnum::ForeignStale; IsStale = $true }
        )
    }
    $staleOnlyBadge = $BadgeFmt::Format($staleOnlySnap)
    Assert-Check '27.1 LabShellBadgeFormatter idle, leased, owner-hold & stale badges' (
        $idleBadge.NavBadgeText -ceq '' -and $idleBadge.StatusSegmentText -ceq 'Lab: Idle' -and $idleBadge.VisualTone -eq $BadgeTone::Neutral -and
        $liveBadge.ActiveLeaseCount -eq 2 -and $liveBadge.NavBadgeText -ceq '2' -and $liveBadge.StatusSegmentText -ceq 'Lab: 2 leased' -and $liveBadge.VisualTone -eq $BadgeTone::Info -and
        $holdBadge.ActiveLeaseCount -eq 1 -and $holdBadge.OwnerHoldCount -eq 1 -and $holdBadge.StaleLeaseCount -eq 1 -and $holdBadge.NavBadgeText -ceq '2 (1H)' -and $holdBadge.StatusSegmentText -ceq 'Lab: 1 leased, 1 hold, 1 stale' -and $holdBadge.VisualTone -eq $BadgeTone::Warning -and
        $staleOnlyBadge.NavBadgeText -ceq '!' -and $staleOnlyBadge.VisualTone -eq $BadgeTone::Warning
    ) "live=$($liveBadge.StatusSegmentText) hold=$($holdBadge.NavBadgeText)/$($holdBadge.StatusSegmentText)"

    $c27 = New-ScratchDir 'case27-remote'
    Write-Utf8 (Join-Path $c27 'stage.json') '{"stages":[{"name":"rm-run","ssh":"rr","leaseKey":"node:rmRun","vm":"VRR"},{"name":"rm-sleep","ssh":"rs","leaseKey":"node:rmSleep","vm":"VRS"},{"name":"rm-for","ssh":"rf","leaseKey":"node:rmFor","vm":"VRF"}]}'
    Write-Utf8 (Join-Path $c27 'devices\node_rmFor.json') (@{
        id = 'node:rmFor'; sessionId = 'other-live'; project = 'other'; pid = 109; reason = 'Active run'
        claimedAt = $now.AddMinutes(-2).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    $c27Calls = [Collections.Generic.List[string]]::new()
    $c27Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        $sig = "$($req.ScriptName) $($req.Arguments -join ' ')"
        $c27Calls.Add($sig)
        $outIdx = [Array]::IndexOf([string[]]$req.Arguments, '-Out')
        if ($outIdx -ge 0) { Write-SamplePng ([string]$req.Arguments[$outIdx + 1]) 640 360 96 }
        return [PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 0; StandardOutput = 'ok' }
    })
    $c27Alive = [Func[int, Nullable[DateTimeOffset], bool]] { param($p, $r) return $true }
    $c27Svc = [PQShell.Modern.Lab.LabControlService]::new([PQShell.Modern.Lab.LabControlServiceOptions]@{
        PortfolioRoot = $c27; CurrentSessionId = 'me-sess'; Clock = ([Func[DateTimeOffset]] { return $now }); IsProcessAlive = $c27Alive
    }, $c27Runner, $reader)
    $c27Coord = [PQShell.Modern.Lab.LabCoordinator]::new([PQShell.Modern.Lab.LabCoordinatorOptions]@{
        PortfolioRoot = $c27; CurrentSessionId = 'me-sess'; Clock = ([Func[DateTimeOffset]] { return $now }); IsProcessAlive = $c27Alive
    }, $c27Svc, $reader)
    $c27Coord.UpdateCachedStageProbe([PQShell.Modern.Lab.LabStageProbeMetadata]@{ StageKey = 'node:rmRun'; ObservedState = $StateEnum::Running })
    $c27Coord.UpdateCachedStageProbe([PQShell.Modern.Lab.LabStageProbeMetadata]@{ StageKey = 'node:rmSleep'; ObservedState = $StateEnum::Sleeping })
    $c27Shot = [PQShell.Modern.Lab.LabScreenshotService]::new([PQShell.Modern.Lab.LabScreenshotServiceOptions]@{
        PortfolioRoot = $c27; TempShotsRoot = (Join-Path $c27 'shots'); Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c27Runner)
    $hookAdapter = [PQShell.Modern.Lab.LabRemoteHookAdapter]::new($c27Coord, $c27Shot)

    $listAll = $hookAdapter.ListLabAsync($null).GetAwaiter().GetResult()
    $listJson = $listAll.DataJson | ConvertFrom-Json
    $listPassive = ($c27Calls.Count -eq 0)
    $grpDict = [Collections.Generic.Dictionary[string, string]]::new()
    $grpDict['group'] = 'windows-stages'
    $listStages = ($hookAdapter.ListLabAsync($grpDict).GetAwaiter().GetResult().DataJson | ConvertFrom-Json)
    $kindDict = [Collections.Generic.Dictionary[string, string]]::new()
    $kindDict['kind'] = 'windows-stages'
    $listKindStages = ($hookAdapter.ListLabAsync($kindDict).GetAwaiter().GetResult().DataJson | ConvertFrom-Json)

    $shotOk = $hookAdapter.CaptureScreenshotAsync('node:rmRun').GetAwaiter().GetResult()
    $shotObj = $shotOk.DataJson | ConvertFrom-Json
    $shotSleep = $hookAdapter.CaptureScreenshotAsync('node:rmSleep').GetAwaiter().GetResult()
    $shotMiss = $hookAdapter.CaptureScreenshotAsync('node:doesNotExist').GetAwaiter().GetResult()

    $wakeEmpty = $hookAdapter.WakeStageAsync('').GetAwaiter().GetResult()
    $wakeOk = $hookAdapter.WakeStageAsync('rm-sleep').GetAwaiter().GetResult()
    $sleepOk = $hookAdapter.SleepStageAsync('rm-run').GetAwaiter().GetResult()
    $holdForeign = $hookAdapter.SetLabHoldAsync('node:rmFor', $true, 'Try override').GetAwaiter().GetResult()
    $holdOn = $hookAdapter.SetLabHoldAsync('node:rmRun', $true, 'Manual QA').GetAwaiter().GetResult()
    $holdOff = $hookAdapter.SetLabHoldAsync('node:rmRun', $false, '').GetAwaiter().GetResult()

    $c27Shot.Dispose()
    $c27Coord.Dispose()
    Assert-Check '27.2 LabRemoteHookAdapter ListLab, Wake, Sleep, Screenshot (base64/sleep/missing) & Hold guards' (
        $listAll.Ok -and $listPassive -and $listJson.targets.Count -eq 3 -and $listStages.targets.Count -eq 3 -and $listKindStages.targets.Count -eq 3 -and
        $shotOk.Ok -and $shotObj.mimeType -ceq 'image/png' -and (-not [string]::IsNullOrWhiteSpace($shotObj.imageBase64)) -and $shotObj.width -eq 640 -and $shotObj.height -eq 360 -and
        (-not $shotSleep.Ok) -and $shotSleep.Reason -ceq 'target-sleeping' -and
        (-not $shotMiss.Ok) -and $shotMiss.Outcome -eq $OutcomeKind::Busy -and $shotMiss.Reason -ceq 'target-missing' -and
        (-not $wakeEmpty.Ok) -and $wakeEmpty.Outcome -eq $OutcomeKind::BadArgument -and
        $wakeOk.Ok -and $sleepOk.Ok -and
        (-not $holdForeign.Ok) -and $holdForeign.Reason -ceq 'foreign-lease-active' -and
        $holdOn.Ok -and $holdOff.Ok
    ) "listPassive=$listPassive shotOk=$($shotOk.Ok)/$($shotOk.Reason) shotSleep=$($shotSleep.Reason) holdForeign=$($holdForeign.Reason)"

    $panelRaw = [IO.File]::ReadAllText((Join-Path $srcDir 'LabManagerPanelModule.cs'))
    Assert-Check '27.3 LabManagerPanelModule docked Tab + TearOffWindow, clean Stop/Dispose & zero AutoPreview persistence' (
        $panelRaw.Contains('class LabManagerPanelModule : IPqPanelModule, IDisposable') -and
        $panelRaw.Contains('PqModuleHostMode.TearOffWindow') -and
        $panelRaw.Contains('WindowKind.SinglePage') -and
        $panelRaw.Contains('Modal = false') -and
        $panelRaw.Contains('HelpSurface = HelpTopicKey') -and
        $panelRaw.Contains('NotifyClosed()') -and
        $panelRaw.Contains('_coordinator.Stop()') -and
        $panelRaw.Contains('_screenshotService.Dispose()') -and
        $panelRaw.Contains('_coordinator.Dispose()') -and
        (-not $panelRaw.Contains('SetAutoPreviewEnabled('))
    )

    # ---- 28: Non-blocking Android device discovery via LabControlService/LabCoordinator (CANONR-0940) ----
    $c28 = New-ScratchDir 'case28-android-probe'
    $c28Calls = [Collections.Generic.List[string]]::new()
    $script:c28Mode = 'ok'
    $c28Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, PQShell.Modern.Lab.LabCliResponse]] {
        param($req)
        $c28Calls.Add("$($req.ScriptName) $($req.Arguments -join ' ')")
        if ($script:c28Mode -ceq 'ok') {
            return [PQShell.Modern.Lab.LabCliResponse]@{
                ExitCode = 0
                StandardOutput = '{"ok":true,"data":[{"id":"SER_LIVE","state":"ok","physical":true,"formFactor":"phone","model":"Pixel 9"},{"id":"emulator-5554","state":"ok","physical":false,"formFactor":"emulator","avdName":"P9_API36"}]}'
            }
        }
        if ($script:c28Mode -ceq 'adb-missing') {
            return [PQShell.Modern.Lab.LabCliResponse]@{
                ExitCode = 1
                StandardError = 'adb is not recognized as the name of a cmdlet'
            }
        }
        return [PQShell.Modern.Lab.LabCliResponse]@{
            ExitCode = 1
            StandardError = 'device bridge failed'
        }
    })
    $c28Svc = [PQShell.Modern.Lab.LabControlService]::new([PQShell.Modern.Lab.LabControlServiceOptions]@{
        PortfolioRoot = $c28; CurrentSessionId = 'me-sess'; Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c28Runner, $reader)
    $c28Coord = [PQShell.Modern.Lab.LabCoordinator]::new([PQShell.Modern.Lab.LabCoordinatorOptions]@{
        PortfolioRoot = $c28; CurrentSessionId = 'me-sess'; Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c28Svc, $reader)
    $script:c28Events = 0
    $c28Handler = [EventHandler[PQShell.Modern.Lab.LabSnapshotUpdatedEventArgs]] { param($s, $e) $script:c28Events++ }
    $c28Coord.add_SnapshotUpdated($c28Handler)

    $null = $c28Coord.RefreshNow($now)
    $passiveCalls = $c28Calls.Count
    $snapOk = $c28Coord.RefreshAndroidDevicesAsync().GetAwaiter().GetResult()
    $livePhone = @($snapOk.Targets | Where-Object { $_.Key -ceq 'SER_LIVE' })
    $liveEmu = @($snapOk.Targets | Where-Object { $_.Key -ceq 'emulator-5554' })
    $eventsAfterOk = $script:c28Events

    $script:c28Mode = 'adb-missing'
    $snapMissing = $c28Coord.RefreshAndroidDevicesAsync().GetAwaiter().GetResult()
    $adbMissingCount = @($snapMissing.Warnings | Where-Object { $_.Source -ceq 'adb' -and $_.Code -ceq 'adb-missing' }).Count

    $script:c28Mode = 'err'
    $snapErr = $c28Coord.RefreshAndroidDevicesAsync().GetAwaiter().GetResult()
    $errWarnCount = @($snapErr.Warnings | Where-Object { $_.Source -ceq 'android-device' -and $_.Message.Contains('device bridge failed') }).Count
    $c28Coord.remove_SnapshotUpdated($c28Handler)
    $c28Coord.Dispose()

    $stripRaw = [IO.File]::ReadAllText((Join-Path $srcDir 'LabResourceStripControl.cs'))
    $wiringOk = $panelRaw.Contains('TriggerAndroidRefreshBackground()') -and
        $stripRaw.Contains('TriggerAndroidRefreshBackground()') -and
        $cardsRaw.Contains('TriggerAndroidRefreshBackground()')

    Assert-Check '28.1 ProbeAndroidDevicesAsync & RefreshAndroidDevicesAsync non-blocking discovery and wiring' (
        $passiveCalls -eq 0 -and
        $c28Calls.Count -eq 3 -and
        $c28Calls[0] -ceq 'android-device.ps1 devices -Json' -and
        $livePhone.Count -eq 1 -and $liveEmu.Count -eq 1 -and
        $eventsAfterOk -ge 2 -and
        $adbMissingCount -eq 1 -and
        $errWarnCount -eq 1 -and
        $wiringOk
    ) "passiveCalls=$passiveCalls calls=$($c28Calls.Count) phone=$($livePhone.Count) emu=$($liveEmu.Count) adbMiss=$adbMissingCount errWarn=$errWarnCount wiring=$wiringOk"

    # ---- 29: stage.json hosts / Computers card group, stage capacity exclusion & windows-host.ps1 check (CANONR-1340) ----
    $c29 = New-ScratchDir 'case29-hosts'
    Write-Utf8 (Join-Path $c29 'stage.json') @'
{
  "root": "C:/SzaStage",
  "stages": [
    { "name": "stg-one", "ssh": "stg-ssh", "leaseKey": "node:stg1", "vm": "VM_ONE" }
  ],
  "hosts": [
    { "name": "box-a", "ssh": "box-a-ssh", "leaseKey": "node:boxA", "role": "Build workstation", "restart": false, "readOnly": ["D:/Media", "E:\\Photos\\"], "note": "Primary desktop" },
    { "name": "box-b", "ssh": "box-b-ssh", "leaseKey": "node:boxB", "role": "Media PC", "note": "Owner machine" },
    { "name": "box-c", "ssh": "box-c-ssh", "leaseKey": "node:boxC", "role": "Lab host", "restart": true },
    { "name": "stg-one", "ssh": "dup-ssh", "leaseKey": "node:dupHost" },
    { "name": "bad-host", "ssh": "bad-ssh" }
  ]
}
'@
    Write-Utf8 (Join-Path $c29 'devices\node_boxA.json') (@{
        id = 'node:boxA'; sessionId = 'other-live'; holder = 'run1'; project = 'alpha'; pid = 109; reason = 'SSH build'
        claimedAt = $now.AddMinutes(-4).ToUnixTimeMilliseconds()
        lastSeenAt = $now.AddMinutes(-1).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    Write-Utf8 (Join-Path $c29 'devices\node_boxB.json') (@{
        id = 'node:boxB'; sessionId = 'owner-hold'; project = 'pqshell'; reason = 'Busy with owner'
        claimedAt = $now.AddMinutes(-12).ToUnixTimeMilliseconds()
    } | ConvertTo-Json)
    $c29Alive = [Func[int, Nullable[DateTimeOffset], bool]] { param($p, $r) return $true }
    $snapHosts = $reader.Read($c29, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        CurrentSessionId = 'me-sess'
        IsProcessAlive = $c29Alive
        ConfiguredBrowserProfiles = [string[]]@('web-qa')
        DeliveryRoot = (Join-Path $c29 'no-delivery')
    })
    $hostCards = @($snapHosts.Targets | Where-Object { $_.Group -eq $GroupEnum::Computers } | Sort-Object DisplayName)
    $stageToken = @($snapHosts.Tokens | Where-Object { $_.Token -ceq 'stage' })[0]
    $groupOrder = ($snapHosts.Targets | ForEach-Object { $_.Group.ToString() } | Select-Object -Unique) -join '|'
    $dupHostWarn = @($snapHosts.Warnings | Where-Object { $_.Code -ceq 'duplicate-host' }).Count
    $badHostWarn = @($snapHosts.Warnings | Where-Object { $_.Code -ceq 'malformed-entry' }).Count
    $boxA = @($hostCards | Where-Object { $_.DisplayName -ceq 'box-a' })[0]
    $boxB = @($hostCards | Where-Object { $_.DisplayName -ceq 'box-b' })[0]
    $boxC = @($hostCards | Where-Object { $_.DisplayName -ceq 'box-c' })[0]
    $boxASpecs = $LabTheme::FormatTargetSpecs($boxA)

    $c29Only = New-ScratchDir 'case29-hosts-only'
    Write-Utf8 (Join-Path $c29Only 'stage.json') '{"hosts":[{"name":"solo","ssh":"solo-ssh","leaseKey":"node:solo","role":"Solo PC","note":"No stages key"}]}'
    $snapOnly = $reader.Read($c29Only, [PQShell.Modern.Lab.LabInventoryReadOptions]@{
        Now = $now
        DeliveryRoot = (Join-Path $c29Only 'no-delivery')
    })
    $onlyHosts = @($snapOnly.Targets | Where-Object { $_.Group -eq $GroupEnum::Computers })
    $onlyStageWarns = @($snapOnly.Warnings | Where-Object { $_.Source -ceq 'stage.json' }).Count
    $onlyStageCap = (@($snapOnly.Tokens | Where-Object { $_.Token -ceq 'stage' })[0]).Capacity

    Assert-Check '29.1 stage.json hosts parsing, limits, ordering, hosts-only file & stage capacity exclusion' (
        $hostCards.Count -eq 3 -and
        $groupOrder -ceq 'WindowsStages|Computers|BrowserProfiles' -and
        $stageToken.Capacity -eq 1 -and $stageToken.LiveLeaseCount -eq 0 -and $stageToken.HeldCount -eq 0 -and
        $dupHostWarn -eq 1 -and $badHostWarn -eq 1 -and
        $boxA.State -eq $StateEnum::Unknown -and $boxA.Role -ceq 'Build workstation' -and $boxA.Note -ceq 'Primary desktop' -and
        (-not $boxA.AllowRestart) -and (($boxA.ReadOnlyFolders -join ',') -ceq 'D:/Media,E:/Photos') -and
        (-not $boxA.SupportsWakeSleep) -and (-not $boxA.SupportsScreenshot) -and (-not $boxA.SupportsApkInstall) -and
        $null -ne $boxA.Lease -and $boxA.Lease.Project -ceq 'alpha' -and
        $boxA.Diagnostic.Contains('Primary desktop') -and
        $boxASpecs.Contains('Build workstation') -and $boxASpecs.Contains('no restart') -and $boxASpecs.Contains('read-only: D:/Media, E:/Photos') -and
        $boxB.State -eq $StateEnum::OwnerHeld -and (-not $boxB.AllowRestart) -and
        $boxC.AllowRestart -eq $true -and
        $onlyHosts.Count -eq 1 -and $onlyHosts[0].DisplayName -ceq 'solo' -and $onlyStageWarns -eq 0 -and $onlyStageCap -eq 0
    ) "hosts=$($hostCards.Count) order=$groupOrder stageCap=$($stageToken.Capacity)/$($stageToken.LiveLeaseCount) specs=$boxASpecs only=$onlyStageWarns/$onlyStageCap"

    $c29Calls = [Collections.Generic.List[string]]::new()
    $script:c29HostMode = 'ready'
    $c29Tcs = [Threading.Tasks.TaskCompletionSource[PQShell.Modern.Lab.LabCliResponse]]::new()
    $c29Runner = [PQShell.Modern.Lab.DelegateLabCliRunner]::new([Func[PQShell.Modern.Lab.LabCliRequest, Threading.CancellationToken, Threading.Tasks.Task[PQShell.Modern.Lab.LabCliResponse]]] {
        param($req, $ct)
        $c29Calls.Add("$($req.ScriptName) $($req.Arguments -join ' ')")
        if ($script:c29HostMode -ceq 'block') { return $c29Tcs.Task }
        if ($script:c29HostMode -ceq 'held') {
            return [Threading.Tasks.Task]::FromResult([PQShell.Modern.Lab.LabCliResponse]@{
                ExitCode = 3
                StandardOutput = '{"name":"box-a","kind":"host","state":"held","detail":"held by another session: alpha"}'
            })
        }
        if ($script:c29HostMode -ceq 'unreachable') {
            return [Threading.Tasks.Task]::FromResult([PQShell.Modern.Lab.LabCliResponse]@{
                ExitCode = 2
                StandardOutput = '{"name":"box-c","kind":"host","state":"unreachable","detail":"no SSH answer: timeout"}'
            })
        }
        return [Threading.Tasks.Task]::FromResult([PQShell.Modern.Lab.LabCliResponse]@{
            ExitCode = 0
            StandardOutput = '{"name":"box-c","kind":"host","state":"ready","computer":"BOX-C-PC","user":"ops","admin":true,"windows":"Windows 11 Pro 26100","uptimeHours":14.5,"freeGB":{"C:":120.4,"D:":450},"tools":["pwsh","git"]}'
        })
    })
    $c29Svc = [PQShell.Modern.Lab.LabControlService]::new([PQShell.Modern.Lab.LabControlServiceOptions]@{
        PortfolioRoot = $c29; CurrentSessionId = 'me-sess'; Clock = ([Func[DateTimeOffset]] { return $now }); IsProcessAlive = $c29Alive
    }, $c29Runner, $reader)
    $c29Coord = [PQShell.Modern.Lab.LabCoordinator]::new([PQShell.Modern.Lab.LabCoordinatorOptions]@{
        PortfolioRoot = $c29; CurrentSessionId = 'me-sess'; Clock = ([Func[DateTimeOffset]] { return $now }); IsProcessAlive = $c29Alive
    }, $c29Svc, $reader)
    $c29Shot = [PQShell.Modern.Lab.LabScreenshotService]::new([PQShell.Modern.Lab.LabScreenshotServiceOptions]@{
        PortfolioRoot = $c29; TempShotsRoot = (Join-Path $c29 'shots'); Clock = ([Func[DateTimeOffset]] { return $now })
    }, $c29Runner)
    $c29CardsCtrl = [PQShell.Modern.Lab.LabTargetCardListController]::new($c29Coord, $null, $FilterEnum::All)
    $c29Hook = [PQShell.Modern.Lab.LabRemoteHookAdapter]::new($c29Coord, $c29Shot)

    $null = $c29Coord.RefreshNow($now)
    $null = $c29Coord.RefreshIfChanged($now)
    $passiveHostCalls = $c29Calls.Count

    $wakeHost = $c29Coord.WakeStageAsync('box-c').GetAwaiter().GetResult()
    $sleepHost = $c29Coord.SleepStageAsync('box-c').GetAwaiter().GetResult()
    $stageHealthOnHost = $c29Coord.CheckStageHealthAsync('box-c').GetAwaiter().GetResult()
    $shotOnHost = $c29Shot.CaptureAsync($boxC).GetAwaiter().GetResult()
    $healthOnHoldHost = $c29CardsCtrl.CheckHealthAsync('node:boxB').GetAwaiter().GetResult()
    $refusalCalls = $c29Calls.Count

    $c29CardsCtrl.SetFilter($FilterEnum::Computers)
    $compOnlyVms = @($c29CardsCtrl.VisibleCards)
    $boxCVm = @($compOnlyVms | Where-Object { $_.Key -ceq 'node:boxC' })[0]
    $boxBVm = @($compOnlyVms | Where-Object { $_.Key -ceq 'node:boxB' })[0]

    $readyRes = $c29CardsCtrl.CheckHealthAsync('node:boxC').GetAwaiter().GetResult()
    $boxCAfter = @($c29Coord.LatestSnapshot.Targets | Where-Object { $_.Key -ceq 'node:boxC' })[0]
    $stageProbesCount = $c29Coord.GetCachedStageProbes().Count
    $hostProbesCount = $c29Coord.GetCachedHostProbes().Count

    $script:c29HostMode = 'held'
    $heldRes = $c29Coord.CheckHostAsync('box-a').GetAwaiter().GetResult()
    $boxAAfter = @($c29Coord.LatestSnapshot.Targets | Where-Object { $_.Key -ceq 'node:boxA' })[0]

    $script:c29HostMode = 'unreachable'
    $unreachRes = $c29Coord.CheckHostAsync('box-c').GetAwaiter().GetResult()
    $boxCUnreach = @($c29Coord.LatestSnapshot.Targets | Where-Object { $_.Key -ceq 'node:boxC' })[0]

    $script:c29HostMode = 'block'
    $t1 = $c29Coord.CheckHostAsync('box-c')
    $t2 = $c29Coord.CheckHostAsync('box-c').GetAwaiter().GetResult()
    $c29Tcs.SetResult([PQShell.Modern.Lab.LabCliResponse]@{ ExitCode = 2; StandardOutput = '{"name":"box-c","kind":"host","state":"unreachable","detail":"cancelled test"}' })
    $null = $t1.GetAwaiter().GetResult()

    $compDict = [Collections.Generic.Dictionary[string, string]]::new()
    $compDict['group'] = 'computers'
    $listCompObj = ($c29Hook.ListLabAsync($compDict).GetAwaiter().GetResult().DataJson | ConvertFrom-Json)
    $listCompA = @($listCompObj.targets | Where-Object { $_.name -ceq 'box-a' })[0]
    $hookWakeHost = $c29Hook.WakeStageAsync('box-c').GetAwaiter().GetResult()
    $hookShotHost = $c29Hook.CaptureScreenshotAsync('node:boxC').GetAwaiter().GetResult()

    $c29CardsCtrl.Dispose()
    $c29Shot.Dispose()
    $c29Coord.Dispose()

    Assert-Check '29.2 CheckHostAsync, single-flight, passive zero-poll, stage/shot refusals & RemoteBridge wire' (
        $passiveHostCalls -eq 0 -and
        $refusalCalls -eq 0 -and
        (-not $wakeHost.Ok) -and (-not $sleepHost.Ok) -and (-not $stageHealthOnHost.Ok) -and (-not $shotOnHost.Ok) -and
        (-not $healthOnHoldHost.Ok) -and $healthOnHoldHost.SkippedOwnerHold -and
        $compOnlyVms.Count -eq 3 -and
        (-not $boxCVm.CanWake) -and (-not $boxCVm.CanSleep) -and (-not $boxCVm.CanCaptureScreenshot) -and (-not $boxCVm.SupportsApkDropdown) -and $boxCVm.CanCheckHealth -and
        (-not $boxBVm.CanCheckHealth) -and
        $readyRes.Ok -and $readyRes.IsReady -and
        $c29Calls[0] -ceq 'windows-host.ps1 check -Name box-c -Json' -and
        $stageProbesCount -eq 0 -and $hostProbesCount -eq 1 -and
        $boxCAfter.State -eq $StateEnum::Online -and $boxCAfter.OsVersion -ceq 'Windows 11 Pro 26100' -and $boxCAfter.FreeDiskText -ceq 'C: 120.4 GB, D: 450 GB' -and $boxCAfter.Diagnostic.Contains('ops (administrator)') -and
        (-not $heldRes.Ok) -and (-not $heldRes.SkippedOwnerHold) -and $boxAAfter.State -eq $StateEnum::Unknown -and $boxAAfter.Diagnostic.Contains('Primary desktop') -and $boxAAfter.Diagnostic.Contains('alpha') -and
        (-not $unreachRes.Ok) -and $boxCUnreach.State -eq $StateEnum::Unreachable -and
        $t2.AlreadyInFlight -and
        $listCompObj.targets.Count -eq 3 -and $listCompA.group -ceq 'computer' -and $listCompA.role -ceq 'Build workstation' -and $listCompA.note -ceq 'Primary desktop' -and (-not $listCompA.allowRestart) -and
        (-not $hookWakeHost.Ok) -and (-not $hookShotHost.Ok)
    ) "passive=$passiveHostCalls refusals=$refusalCalls call0=$(if ($c29Calls.Count) { $c29Calls[0] }) probes=$stageProbesCount/$hostProbesCount ready=$($readyRes.Ok) held=$($heldRes.Ok)/$($boxAAfter.State) inFlight=$($t2.AlreadyInFlight)"

    $svcRaw = [IO.File]::ReadAllText((Join-Path $srcDir 'LabControlService.cs'))
    $resPsRaw = [IO.File]::ReadAllText((Join-Path $root 'tools\harness\portfolio\lib\resources.ps1'))
    $vbCoordRaw = [IO.File]::ReadAllText((Join-Path $root 'tools\harness\portfolio\gui\src\Launcher\LauncherResourceCoordinator.vb'))
    $hostAllowlistOk = $svcRaw -match '\[WindowsHostScript\]\s*=\s*new HashSet<string>\(new\[\]\s*\{\s*"check"\s*\}'
    $stageOnlyConsumersOk = ($resPsRaw -notmatch "'hosts'|""hosts""") -and ($vbCoordRaw -notmatch '"hosts"')
    Assert-Check '29.3 windows-host.ps1 check-only allowlist & resources/Launcher stage-only guards' (
        $hostAllowlistOk -and $stageOnlyConsumersOk
    ) "allowlist=$hostAllowlistOk stageOnly=$stageOnlyConsumersOk"
}
finally {
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$clock.Stop()
$elapsed = [math]::Round($clock.Elapsed.TotalSeconds, 2)
"pqshell-lab-manager: $script:cases case(s), $($script:cases - $script:failed) passed, $script:failed failed, $elapsed s"
if ($script:failed -gt 0) { exit 1 }
exit 0
