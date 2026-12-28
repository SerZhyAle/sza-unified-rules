#requires -Version 7.0
<#
.SYNOPSIS
    Portable isolated sandbox RemoteBridge host for PQ Control Android testing.
.DESCRIPTION
    Compiles the pure-.NET RemoteBridge server and portfolio seam sources in-process via Add-Type
    (zero WPF, zero PQShell.exe, zero mutations to the owner's real portfolio) against an isolated
    throwaway SZA_PORTFOLIO_ROOT populated with temporary copies of caller-supplied or sibling
    sandbox repositories (default: pq-sandbox and pq-sandbox2).

    Starts a real TLS 1.2/1.3 RemoteBridgeRuntime listener, publishes the sandbox portfolio snapshot,
    generates a live pqshell-pair://v1?... pairing URI, and emits JSON metadata.

    In -Smoke mode, performs a loopback TLS handshake verifying the server certificate SHA-256
    fingerprint, validates pairing URI round-trip parsing, verifies sandbox repo visibility, stops
    cleanly, deletes the throwaway sandbox (unless -KeepSandbox), and exits 0.

    In live mode (without -Smoke), stays running until -StopFile appears, -DurationSeconds elapses,
    or the process is interrupted. Polls <sandboxRoot>/control/ for optional control files:
      new-pairing.cmd  [ttlSeconds]
      revoke.cmd       <deviceId>
      mode.cmd         <Personal|Strict>
      refresh.cmd
.EXAMPLE
    pwsh -NoProfile -File tools/harness/portfolio/android/sandbox-bridge.ps1 -Smoke
.EXAMPLE
    pwsh -NoProfile -File tools/harness/portfolio/android/sandbox-bridge.ps1 -Port 47831 -StateFile C:\tmp\bridge.json -StopFile C:\tmp\bridge.stop
Exit codes:
  0  succeeded
  1  runtime or smoke check failure
  2  invalid arguments, missing source repos, or unsafe sandbox path
#>
[CmdletBinding()]
param(
    [string[]]$RepoPaths = @(),

    [string]$SandboxRoot = '',

    [int]$Port = 0,

    [string]$BindAddress = '127.0.0.1',

    [string]$PublicHost = '127.0.0.1',

    [string]$LanAddress = '127.0.0.1',

    [ValidateSet('Personal', 'Strict')]
    [string]$AccessMode = 'Personal',

    [int]$PairingTtlSeconds = 600,

    [string]$StateFile = '',

    [string]$StopFile = '',

    [int]$DurationSeconds = 0,

    [switch]$Smoke,

    [switch]$KeepSandbox,

    [switch]$ReuseSandbox
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($Port -ne 0 -and ($Port -lt 1024 -or $Port -gt 65535)) {
    Write-Error "Invalid -Port '$Port'. Use 0 for ephemeral loopback port or 1024..65535." -ErrorAction Continue
    exit 2
}

$harnessRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$repoRoot = [IO.Path]::GetFullPath((Join-Path $harnessRoot '..\..'))
$modernRoot = Join-Path $harnessRoot 'portfolio\gui\modern'
$rbDir = Join-Path $modernRoot 'RemoteBridge'
$fePackagePath = Join-Path $harnessRoot 'portfolio\gui\packages\fileenginekit\Sza.FileEngineKit.0.1.1.nupkg'
$atomicFilePackagePath = Join-Path $harnessRoot 'portfolio\gui\packages\atomicfile\Sza.AtomicFile.26.1227.1405.nupkg'
$exchangeKitPackagePath = Join-Path $harnessRoot 'portfolio\gui\packages\exchangekitcore\Sza.ExchangeKit.Core.26.1228.1204.nupkg'
$pqScriptPath = Join-Path $harnessRoot 'portfolio\pq.ps1'
$specDraftScriptPath = Join-Path $harnessRoot 'portfolio\spec-draft.ps1'
$updateScriptPath = Join-Path $harnessRoot 'spec_catalog\update.ps1'

function Test-PathUnder([string]$Candidate, [string]$Base) {
    $normC = [IO.Path]::GetFullPath($Candidate).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $normB = [IO.Path]::GetFullPath($Base).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    return $normC.StartsWith($normB, [StringComparison]::OrdinalIgnoreCase)
}

function Write-Utf8Atomic([string]$Path, [string]$Content) {
    $full = [IO.Path]::GetFullPath($Path)
    $dir = [IO.Path]::GetDirectoryName($full)
    if (-not [string]::IsNullOrEmpty($dir)) {
        $null = [IO.Directory]::CreateDirectory($dir)
    }
    $tmp = "$full.$PID.$([guid]::NewGuid().ToString('N').Substring(0, 8)).tmp"
    try {
        [IO.File]::WriteAllText($tmp, $Content, [Text.UTF8Encoding]::new($false))
        [IO.File]::Move($tmp, $full, $true)
    }
    catch {
        if ([IO.File]::Exists($tmp)) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function Get-JsonOptionalProperty($Obj, [string]$Name, $Default = $null) {
    if ($null -eq $Obj) { return $Default }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $Default }
    return $prop.Value
}

function Read-ControlFileText([string]$Path) {
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        try {
            return [IO.File]::ReadAllText($Path)
        }
        catch [IO.IOException] {
            if ($attempt -eq 2) { throw }
            Start-Sleep -Milliseconds 50
        }
    }
    return ''
}

function Write-ControlError([string]$ControlDir, [string]$CommandName, [string]$Message) {
    $line = "{0} [{1}] {2}" -f ([DateTimeOffset]::UtcNow.ToString('o')), $CommandName, $Message
    Write-Warning "sandbox-bridge control '$CommandName' failed: $Message"
    try {
        $errLog = Join-Path $ControlDir 'control-errors.log'
        [IO.File]::AppendAllText($errLog, $line + "`n", [Text.UTF8Encoding]::new($false))
    }
    catch {
        Write-Warning "sandbox-bridge failed to write control-errors.log: $($_.Exception.Message)"
    }
}

function Copy-DirectoryRecursive([string]$Source, [string]$Destination) {
    $null = [IO.Directory]::CreateDirectory($Destination)
    foreach ($dir in [IO.Directory]::EnumerateDirectories($Source, '*', [IO.SearchOption]::AllDirectories)) {
        $rel = $dir.Substring($Source.Length).TrimStart('\', '/')
        $null = [IO.Directory]::CreateDirectory((Join-Path $Destination $rel))
    }
    foreach ($file in [IO.Directory]::EnumerateFiles($Source, '*', [IO.SearchOption]::AllDirectories)) {
        $rel = $file.Substring($Source.Length).TrimStart('\', '/')
        $destFile = Join-Path $Destination $rel
        $destDir = [IO.Path]::GetDirectoryName($destFile)
        if (-not [string]::IsNullOrEmpty($destDir)) {
            $null = [IO.Directory]::CreateDirectory($destDir)
        }
        [IO.File]::Copy($file, $destFile, $true)
    }
}

function Resolve-SourceRepos([string[]]$ExplicitPaths, [string]$BaseRepoRoot) {
    $resolved = New-Object System.Collections.Generic.List[string]
    if ($ExplicitPaths.Count -gt 0) {
        foreach ($p in $ExplicitPaths) {
            if ([string]::IsNullOrWhiteSpace($p)) { continue }
            $full = [IO.Path]::GetFullPath($p)
            if (-not [IO.Directory]::Exists($full)) {
                throw "Source repository not found: $full"
            }
            $resolved.Add($full)
        }
    }
    else {
        $parent = [IO.Path]::GetDirectoryName($BaseRepoRoot)
        if (-not [string]::IsNullOrEmpty($parent)) {
            foreach ($name in @('pq-sandbox', 'pq-sandbox2')) {
                $candidate = Join-Path $parent $name
                if ([IO.Directory]::Exists($candidate)) {
                    $resolved.Add([IO.Path]::GetFullPath($candidate))
                }
            }
        }
    }
    if ($resolved.Count -eq 0) {
        throw "No sandbox source repositories found. Pass -RepoPaths explicitly."
    }
    return $resolved.ToArray()
}

function Get-RepoKey([string]$DirPath, [int]$Index) {
    $leaf = [IO.Path]::GetFileName($DirPath.TrimEnd('\', '/')).ToLowerInvariant()
    $clean = [regex]::Replace($leaf, '[^a-z0-9-]', '-')
    $clean = [regex]::Replace($clean, '-{2,}', '-').Trim('-')
    if ([string]::IsNullOrEmpty($clean) -or $clean -notmatch '^[a-z]') {
        return "sandbox-$Index"
    }
    if ($clean.Length -gt 1 -and [char]::IsDigit($clean[1])) {
        $clean = "repo-$clean"
    }
    return $clean
}

function Initialize-VendoredAssembly([string]$NupkgPath, [string]$AssemblyName, [string]$Framework) {
    if (-not [IO.File]::Exists($NupkgPath)) {
        throw "Vendored $AssemblyName package not found: $NupkgPath"
    }
    $refDir = Join-Path ([IO.Path]::GetTempPath()) "pqshell-$([IO.Path]::GetFileNameWithoutExtension($NupkgPath).ToLowerInvariant())-ref"
    $null = [IO.Directory]::CreateDirectory($refDir)
    $dllPath = Join-Path $refDir "$AssemblyName.dll"
    if (-not [IO.File]::Exists($dllPath)) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $tmpDll = "$dllPath.$PID.$([guid]::NewGuid().ToString('N').Substring(0, 8)).tmp"
        $zip = [IO.Compression.ZipFile]::OpenRead($NupkgPath)
        try {
            $entry = $zip.GetEntry("lib/$Framework/$AssemblyName.dll")
            if ($null -eq $entry) {
                throw "Missing lib/$Framework/$AssemblyName.dll inside $NupkgPath"
            }
            $srcStream = $entry.Open()
            try {
                $dstStream = [IO.File]::Create($tmpDll)
                try { $srcStream.CopyTo($dstStream) } finally { $dstStream.Dispose() }
            }
            finally { $srcStream.Dispose() }
        }
        finally { $zip.Dispose() }
        try {
            if (-not [IO.File]::Exists($dllPath)) {
                [IO.File]::Move($tmpDll, $dllPath)
            } else {
                [IO.File]::Delete($tmpDll)
            }
        }
        catch {
            if ([IO.File]::Exists($tmpDll)) { [IO.File]::Delete($tmpDll) }
            if (-not [IO.File]::Exists($dllPath)) { throw }
        }
    }
    $loaded = [AppDomain]::CurrentDomain.GetAssemblies() | Where-Object {
        $_.GetName().Name -eq $AssemblyName
    } | Select-Object -First 1
    if ($null -eq $loaded) {
        $null = [System.Reflection.Assembly]::LoadFrom($dllPath)
    }
    return $dllPath
}

function Initialize-RemoteBridgeTypes([string]$ModernRootPath, [string]$BridgeDirPath, [string[]]$PackageDllPaths) {
    $existing = ('PQShell.Modern.RemoteBridge.RemoteBridgeRuntime' -as [type])
    $helperExisting = ('PQShell.Modern.RemoteBridge.Sandbox.SandboxBridgeHostHelpers' -as [type])
    if ($null -ne $existing -and $null -ne $helperExisting) {
        return
    }

    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    $refs = @(
        'System.Text.Json',
        'System.Text.RegularExpressions',
        'System.Collections',
        'System.Collections.Concurrent',
        'System.Linq',
        'System.Runtime',
        'System.Memory',
        'System.Text.Encoding.Extensions',
        'System.Threading',
        'System.Threading.Thread',
        'System.Threading.Tasks',
        'System.Threading.Channels',
        'System.Runtime.Extensions',
        'System.IO.FileSystem',
        'System.IO.Compression',
        'System.Console',
        'System.ObjectModel',
        'System.Security.Cryptography',
        'Microsoft.Win32.Primitives',
        'System.Security.Cryptography.X509Certificates',
        'System.Security.Claims',
        'System.Security.Principal.Windows',
        'System.Diagnostics.Process',
        'System.Diagnostics.TraceSource',
        'System.ComponentModel.Primitives',
        'System.Runtime.InteropServices',
        'Microsoft.Win32.Registry',
        'System.Net.Primitives',
        'System.Net.NetworkInformation',
        'System.Net.Sockets',
        'System.Net.Security',
        'netstandard',
        [System.Security.Cryptography.ProtectedData].Assembly.Location
    ) + $PackageDllPaths

    $seamSources = @(
        (Join-Path $ModernRootPath 'Engine\PqFileEngineBridge.cs'),
        (Join-Path $ModernRootPath 'State\ModernUiState.cs'),
        (Join-Path $ModernRootPath 'Data\PortfolioModels.cs'),
        (Join-Path $ModernRootPath 'Data\PqCheckout.cs'),
        (Join-Path $ModernRootPath 'Data\IPortfolioDataService.cs'),
        (Join-Path $ModernRootPath 'Data\FilePortfolioDataService.cs'),
        (Join-Path $ModernRootPath 'Observatory\ObservatoryModels.cs'),
        (Join-Path $ModernRootPath 'Observatory\TranscriptFileLocator.cs'),
        (Join-Path $ModernRootPath 'Observatory\StructuredTranscriptParser.cs'),
        (Join-Path $ModernRootPath 'Observatory\WorkerStallDetector.cs'),
        (Join-Path $ModernRootPath 'Observatory\WorkerObservatoryCoordinator.cs'),
        (Join-Path $ModernRootPath 'Terminal\ConPtyNative.cs'),
        (Join-Path $ModernRootPath 'Terminal\ConPtyProcess.cs'),
        (Join-Path $ModernRootPath 'Terminal\TerminalSession.cs'),
        (Join-Path $ModernRootPath 'Terminal\TerminalSessionManager.cs'),
        (Join-Path $ModernRootPath 'InboxQuiz\InboxQuizModels.cs'),
        (Join-Path $ModernRootPath 'InboxQuiz\InboxQuizSpecParser.cs'),
        (Join-Path $ModernRootPath 'InboxQuiz\InboxQuizScanner.cs'),
        (Join-Path $ModernRootPath 'InboxQuiz\InboxQuizSpecWriter.cs'),
        (Join-Path $ModernRootPath 'InboxQuiz\InboxQuizDecisionService.cs'),
        (Join-Path $ModernRootPath 'Health\HealthHubModels.cs'),
        (Join-Path $ModernRootPath 'Health\NightlyStateReader.cs'),
        (Join-Path $ModernRootPath 'Health\DailyWatchFeedReader.cs'),
        (Join-Path $ModernRootPath 'Workbench\TicketWorkbenchDocument.cs'),
        (Join-Path $ModernRootPath 'Workbench\TicketAttachmentService.cs'),
        (Join-Path $ModernRootPath 'Workbench\TicketTimelineService.cs')
    )
    foreach ($s in $seamSources) {
        if (-not [IO.File]::Exists($s)) {
            throw "Required pure-.NET seam source missing: $s"
        }
    }
    $rbSources = @([IO.Directory]::GetFiles($BridgeDirPath, '*.cs'))
    if ($rbSources.Count -eq 0) {
        throw "No RemoteBridge source files found in $BridgeDirPath"
    }

    $helperCs = @'
#nullable enable
using System;
using System.Collections.Generic;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.RemoteBridge;

namespace PQShell.Modern.RemoteBridge.Sandbox
{
    public sealed class SandboxSessionLabHookBridge : IRemoteSessionLabHooks
    {
        private readonly SessionSkillRemoteHookAdapter _adapter;
        private readonly string _sandboxRoot;

        public SandboxSessionLabHookBridge(SessionSkillRemoteHookAdapter adapter, string sandboxRoot = "")
        {
            _adapter = adapter ?? throw new ArgumentNullException(nameof(adapter));
            _sandboxRoot = sandboxRoot ?? "";
        }

        public Task<RemoteHookExecutionResult> ListSessionsAsync(string projectKey, CancellationToken ct = default)
            => NullRemoteSessionLabHooks.Instance.ListSessionsAsync(projectKey, ct);

        public Task<RemoteHookExecutionResult> AttachSessionAsync(string sessionId, long sinceSequence, CancellationToken ct = default)
            => NullRemoteSessionLabHooks.Instance.AttachSessionAsync(sessionId, sinceSequence, ct);

        public Task<RemoteHookExecutionResult> SendSessionInputAsync(string sessionId, string text, string key, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => _adapter.SendSessionInputAsync(sessionId, text, key, args, ct);

        public Task<RemoteHookExecutionResult> StopSessionAsync(string sessionId, string mode, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => _adapter.StopSessionAsync(sessionId, mode, args, ct);

        public Task<RemoteHookExecutionResult> ListSkillsAsync(string projectKey, CancellationToken ct = default)
            => _adapter.ListSkillsAsync(projectKey, ct);

        public Task<RemoteHookExecutionResult> ListScriptsAsync(string projectKey, CancellationToken ct = default)
            => _adapter.ListScriptsAsync(projectKey, ct);

        public Task<RemoteHookExecutionResult> RunSkillAsync(string skillName, IReadOnlyDictionary<string, string> args, RemoteDoubleConfirmation? doubleConfirmation, CancellationToken ct = default)
            => _adapter.RunSkillAsync(skillName, args, doubleConfirmation, ct);

        public Task<RemoteHookExecutionResult> ListLabAsync(IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
        {
            _ = ct;
            if (!string.IsNullOrWhiteSpace(_sandboxRoot))
            {
                string customLabPath = System.IO.Path.Combine(_sandboxRoot, "control", "lab-snapshot.json");
                if (System.IO.File.Exists(customLabPath))
                {
                    try
                    {
                        string customJson = System.IO.File.ReadAllText(customLabPath, new System.Text.UTF8Encoding(false));
                        if (!string.IsNullOrWhiteSpace(customJson))
                        {
                            return Task.FromResult(RemoteHookExecutionResult.Ok(customJson, "ok"));
                        }
                    }
                    catch
                    {
                        // Fall through to passive synthetic snapshot.
                    }
                }
            }

            string filterRaw = "";
            if (args != null)
            {
                if (args.TryGetValue("group", out string? grpVal) && !string.IsNullOrWhiteSpace(grpVal))
                {
                    filterRaw = grpVal.Trim().ToLowerInvariant();
                }
                else if (args.TryGetValue("kind", out string? kindVal) && !string.IsNullOrWhiteSpace(kindVal))
                {
                    filterRaw = kindVal.Trim().ToLowerInvariant();
                }
            }

            var allTargets = new[]
            {
                new
                {
                    id = "stage:STAGE_SANDBOX_1",
                    key = "stage:STAGE_SANDBOX_1",
                    displayName = "STAGE_SANDBOX_1",
                    name = "STAGE_SANDBOX_1",
                    group = "windows-stages",
                    kind = "windows-stages",
                    state = "running",
                    ownerHold = true,
                    ownerHoldNote = "Passive sandbox fixture",
                    supportsWakeSleep = true,
                    supportsScreenshot = true,
                    isPersonalDevice = false,
                    resolution = "1920x1080",
                    displayScale = "100%",
                    freeDiskText = "80 GB free",
                    deviceModel = "",
                    osVersion = "Windows 11 Sandbox",
                    batteryPercent = (int?)null,
                    diagnostic = "",
                    lease = (object?)new
                    {
                        key = "stage:STAGE_SANDBOX_1",
                        sessionId = "sandbox-demo",
                        holder = "sandbox-pass",
                        project = "pq-sandbox",
                        reason = "Read-only fixture",
                        claimedAt = DateTimeOffset.UtcNow.AddMinutes(-12).ToString("O"),
                        ageMinutes = 12.0,
                        isStale = false,
                        isOwnerHold = true,
                    },
                },
                new
                {
                    id = "stage:STAGE_SANDBOX_2",
                    key = "stage:STAGE_SANDBOX_2",
                    displayName = "STAGE_SANDBOX_2",
                    name = "STAGE_SANDBOX_2",
                    group = "windows-stages",
                    kind = "windows-stages",
                    state = "sleeping",
                    ownerHold = false,
                    ownerHoldNote = "",
                    supportsWakeSleep = true,
                    supportsScreenshot = true,
                    isPersonalDevice = false,
                    resolution = "1920x1080",
                    displayScale = "125%",
                    freeDiskText = "64 GB free",
                    deviceModel = "",
                    osVersion = "Windows 11 Sandbox",
                    batteryPercent = (int?)null,
                    diagnostic = "",
                    lease = (object?)null,
                },
                new
                {
                    id = "device:SANDBOX_PHONE",
                    key = "device:SANDBOX_PHONE",
                    displayName = "SANDBOX_PHONE",
                    name = "SANDBOX_PHONE",
                    group = "android-devices",
                    kind = "android-devices",
                    state = "offline",
                    ownerHold = false,
                    ownerHoldNote = "",
                    supportsWakeSleep = false,
                    supportsScreenshot = true,
                    isPersonalDevice = true,
                    resolution = "",
                    displayScale = "",
                    freeDiskText = "",
                    deviceModel = "Sandbox Phone",
                    osVersion = "Android 15",
                    batteryPercent = (int?)84,
                    diagnostic = "Passive synthetic offline fixture.",
                    lease = (object?)null,
                },
                new
                {
                    id = "avd:SANDBOX_EMU",
                    key = "avd:SANDBOX_EMU",
                    displayName = "SANDBOX_EMU",
                    name = "SANDBOX_EMU",
                    group = "emulators",
                    kind = "emulators",
                    state = "running",
                    ownerHold = false,
                    ownerHoldNote = "",
                    supportsWakeSleep = false,
                    supportsScreenshot = true,
                    isPersonalDevice = false,
                    resolution = "1080x2400",
                    displayScale = "420dpi",
                    freeDiskText = "",
                    deviceModel = "Phone AVD",
                    osVersion = "Android 16",
                    batteryPercent = (int?)100,
                    diagnostic = "",
                    lease = (object?)null,
                },
            };

            var filtered = new List<object>();
            foreach (var item in allTargets)
            {
                if (filterRaw.Length == 0 || filterRaw == "all" || item.group.Contains(filterRaw, StringComparison.OrdinalIgnoreCase))
                {
                    filtered.Add(item);
                }
            }

            string json = System.Text.Json.JsonSerializer.Serialize(new
            {
                capturedAtUtc = DateTimeOffset.UtcNow.ToString("O"),
                activeLeaseCount = 1,
                ownerHoldCount = 1,
                staleLeaseCount = 0,
                targets = filtered,
                resourceTokens = new[]
                {
                    new { poolName = "build", name = "build", heldCount = 0, capacity = 2, staleCount = 0 },
                    new { poolName = "emulator", name = "emulator", heldCount = 1, capacity = 2, staleCount = 0 },
                    new { poolName = "stage", name = "stage", heldCount = 1, capacity = 2, staleCount = 0 },
                },
                warnings = Array.Empty<object>(),
            });
            return Task.FromResult(RemoteHookExecutionResult.Ok(json, "ok"));
        }

        public Task<RemoteHookExecutionResult> SetLabHoldAsync(string target, bool holdOn, string note, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => NullRemoteSessionLabHooks.Instance.SetLabHoldAsync(target, holdOn, note, args, ct);

        public bool RequiresDoubleConfirmation(string skillName, IReadOnlyDictionary<string, string> args)
            => _adapter.RequiresDoubleConfirmation(skillName, args);
    }

    public sealed class SandboxHighRiskHooks : IRemoteHighRiskHooks
    {
        private readonly SessionSkillRemoteHookAdapter _sessionAdapter;
        private readonly string _sandboxRoot;
        private readonly string _portfolioRoot;
        private readonly IPortfolioDataService? _dataService;
        private readonly RemoteBridgeRuntime? _runtime;

        public SandboxHighRiskHooks(
            SessionSkillRemoteHookAdapter sessionAdapter,
            string sandboxRoot,
            string portfolioRoot,
            IPortfolioDataService? dataService = null,
            RemoteBridgeRuntime? runtime = null)
        {
            _sessionAdapter = sessionAdapter ?? throw new ArgumentNullException(nameof(sessionAdapter));
            _sandboxRoot = sandboxRoot ?? "";
            _portfolioRoot = portfolioRoot ?? "";
            _dataService = dataService;
            _runtime = runtime;
        }

        public async Task<RemoteHookExecutionResult> ForceKillWorkerAsync(string workerId, RemoteDoubleConfirmation? doubleConfirmation, CancellationToken ct = default)
        {
            string cleanSlot = (workerId ?? "").Trim();
            if (cleanSlot.Length == 0)
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "missing-arg-worker");
            }
            string runDir = System.IO.Path.Combine(_portfolioRoot, "run");
            string workerFile = System.IO.Path.Combine(runDir, "worker-" + cleanSlot + ".json");
            bool existed = System.IO.File.Exists(workerFile);
            if (existed)
            {
                System.IO.File.Delete(workerFile);
            }
            string logPath = System.IO.Path.Combine(_sandboxRoot, "killed-workers.jsonl");
            string entry = System.Text.Json.JsonSerializer.Serialize(new
            {
                atUtc = DateTimeOffset.UtcNow.ToString("O"),
                worker = cleanSlot,
                existed,
                confirmFirst = doubleConfirmation?.FirstId,
                confirmSecond = doubleConfirmation?.SecondId,
                targetWorkerId = doubleConfirmation?.TargetWorkerId,
            });
            System.IO.File.AppendAllText(logPath, entry + "\n", new System.Text.UTF8Encoding(false));
            if (_runtime != null && _dataService != null)
            {
                try
                {
                    var curWorkers = await _dataService.GetWorkersAsync(ct).ConfigureAwait(false);
                    string deltaJson = System.Text.Json.JsonSerializer.Serialize(new
                    {
                        activeCount = curWorkers.Count,
                        changed = Array.Empty<object>(),
                        removedSlots = new[] { cleanSlot },
                    });
                    _runtime.StreamHub.Publish(RemoteStreamTopics.Workers, "workers.delta", deltaJson);
                    var refSnap = await _dataService.GetSnapshotAsync(30, ct).ConfigureAwait(false);
                    _runtime.PublishPortfolioSnapshot(refSnap);
                    _runtime.StreamAdapters.FlushAll();
                }
                catch
                {
                    // Best-effort live stream notification after sandbox kill.
                }
            }
            return RemoteHookExecutionResult.Ok(
                System.Text.Json.JsonSerializer.Serialize(new { worker = cleanSlot, killed = true, existed }),
                "killed");
        }

        public Task<RemoteHookExecutionResult> LaunchSessionAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
        {
            string preset = args != null && args.TryGetValue("preset", out string? pVal) ? (pVal ?? "").Trim() : "";
            if (string.Equals(preset, "run-now", StringComparison.OrdinalIgnoreCase))
            {
                string ticket = args != null && args.TryGetValue("ticket", out string? tVal) ? (tVal ?? "").Trim() : "";
                string runtime = args != null && args.TryGetValue("runtime", out string? rVal) ? (rVal ?? "").Trim() : "";
                string sessionId = "sandbox-run-now-" + Guid.NewGuid().ToString("N").Substring(0, 8);
                string logPath = System.IO.Path.Combine(_sandboxRoot, "run-now-launches.jsonl");
                string entry = System.Text.Json.JsonSerializer.Serialize(new
                {
                    atUtc = DateTimeOffset.UtcNow.ToString("O"),
                    sessionId,
                    project = projectKey,
                    ticket,
                    runtime,
                    preset,
                });
                System.IO.File.AppendAllText(logPath, entry + "\n", new System.Text.UTF8Encoding(false));
                return Task.FromResult(RemoteHookExecutionResult.Ok(
                    System.Text.Json.JsonSerializer.Serialize(new { sessionId, project = projectKey, ticket, preset }),
                    "ok"));
            }
            return _sessionAdapter.LaunchSessionAsync(projectKey, args ?? new Dictionary<string, string>(), ct);
        }

        public Task<RemoteHookExecutionResult> RunBuildAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
        {
            _ = ct;
            if (string.IsNullOrWhiteSpace(projectKey))
            {
                return Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "missing-arg-project"));
            }
            if (_runtime == null || string.IsNullOrWhiteSpace(_sandboxRoot))
            {
                return NullRemoteHighRiskHooks.Instance.RunBuildAsync(projectKey, args, ct);
            }

            string buildId = args != null && args.TryGetValue("build-id", out string? bVal) && !string.IsNullOrWhiteSpace(bVal)
                ? bVal.Trim()
                : _runtime.StreamAdapters.Builds.NewBuildId();

            string mode = "ok";
            string modePath = System.IO.Path.Combine(_sandboxRoot, "control", "build-mode.cmd");
            if (System.IO.File.Exists(modePath))
            {
                try { mode = (System.IO.File.ReadAllText(modePath) ?? "").Trim().ToLowerInvariant(); } catch { }
            }

            string version = DateTimeOffset.UtcNow.ToString("yyMMdd.HHmm");
            var tracker = _runtime.StreamAdapters.Builds;
            string buildsDir = System.IO.Path.Combine(_sandboxRoot, "builds", buildId);
            System.IO.Directory.CreateDirectory(buildsDir);
            string apkPath = System.IO.Path.Combine(buildsDir, "sandbox-app-debug.apk");
            // Synthetic APK payload (> 36 KB) so chunked Base64 transfer exercises multiple chunks end to end.
            byte[] payload = new byte[40 * 1024];
            payload[0] = 0x50; payload[1] = 0x4B; payload[2] = 0x03; payload[3] = 0x04;
            byte[] seed = System.Text.Encoding.UTF8.GetBytes("sandbox-debug-apk:" + projectKey + ":" + buildId + ":" + version + "\n");
            for (int i = 4; i < payload.Length; i++)
            {
                payload[i] = seed[(i - 4) % seed.Length];
            }
            System.IO.File.WriteAllBytes(apkPath, payload);
            string realSha = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(payload)).ToLowerInvariant();
            string sidecarHash = string.Equals(mode, "sidecar-mismatch", StringComparison.Ordinal)
                ? new string('0', 64)
                : realSha;
            System.IO.File.WriteAllText(apkPath + ".sha256", sidecarHash + "  sandbox-app-debug.apk\n", new System.Text.UTF8Encoding(false));

            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(350).ConfigureAwait(false);
                    tracker.Report(buildId, projectKey, RemoteBuildProgressTracker.StageWaitingToken, version);
                    await Task.Delay(350).ConfigureAwait(false);
                    tracker.Report(buildId, projectKey, RemoteBuildProgressTracker.StageBuilding, version);
                    await Task.Delay(350).ConfigureAwait(false);
                    if (string.Equals(mode, "fail", StringComparison.Ordinal))
                    {
                        tracker.Report(buildId, projectKey, RemoteBuildProgressTracker.StageFailed, "sandbox-simulated-build-failure");
                    }
                    else
                    {
                        tracker.Report(buildId, projectKey, RemoteBuildProgressTracker.StageDelivering, version, apkPath);
                        await Task.Delay(350).ConfigureAwait(false);
                        tracker.Report(buildId, projectKey, RemoteBuildProgressTracker.StageReady, version, apkPath);
                    }
                }
                catch
                {
                    // Best-effort sandbox build simulation.
                }
            });

            string json = System.Text.Json.JsonSerializer.Serialize(new
            {
                project = projectKey,
                buildId,
                version,
                stage = "queued",
                message = "Sandbox debug build queued (" + mode + ").",
            });
            return Task.FromResult(RemoteHookExecutionResult.Ok(json, "queued"));
        }

        public Task<RemoteHookExecutionResult> WakeStageAsync(string stageName, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.WakeStageAsync(stageName, ct);

        public Task<RemoteHookExecutionResult> SleepStageAsync(string stageName, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.SleepStageAsync(stageName, ct);

        public Task<RemoteHookExecutionResult> RunScriptPresetAsync(string presetName, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => _sessionAdapter.RunScriptPresetAsync(presetName, args, ct);

        public Task<RemoteHookExecutionResult> CaptureScreenshotAsync(string target, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.CaptureScreenshotAsync(target, ct);

        public Task<RemoteHookExecutionResult> SubmitVoiceTaskAsync(string text, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.SubmitVoiceTaskAsync(text, args, ct);

        public Task<RemoteHookExecutionResult> DecideApprovalAsync(string approvalId, string decision, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.DecideApprovalAsync(approvalId, decision, ct);

        public Task<RemoteHookExecutionResult> AnswerQuizAsync(string questionId, string answer, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.AnswerQuizAsync(questionId, answer, ct);

        public Task<RemoteHookExecutionResult> DecideOwnerActionAsync(string target, string decision, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.DecideOwnerActionAsync(target, decision, args, ct);

        public Task<RemoteHookExecutionResult> DecideDeviceTestAsync(string projectKey, string ticketId, string decision, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.DecideDeviceTestAsync(projectKey, ticketId, decision, args, ct);

        public Task<RemoteHookExecutionResult> ShowReportAsync(string reportName, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.ShowReportAsync(reportName, ct);

        public Task<RemoteHookExecutionResult> ShowPageAsync(string page, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.ShowPageAsync(page, ct);

        public Task<RemoteHookExecutionResult> RequestQuitAsync(CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.RequestQuitAsync(ct);
    }

    public static class SandboxBridgeHostHelpers
    {
        public static bool VerifyTlsFingerprint(string host, int port, string expectedCertSha256, int timeoutMs = 5000)
        {
            string normalizedExpected = (expectedCertSha256 ?? "").Replace(":", "").Trim().ToLowerInvariant();
            if (normalizedExpected.Length != 64) return false;

            string observed = "";
            using var cts = new CancellationTokenSource(timeoutMs);
            using var client = new TcpClient();
            client.ConnectAsync(host, port, cts.Token).AsTask().GetAwaiter().GetResult();
            using var ssl = new SslStream(client.GetStream(), false, (sender, cert, chain, errors) =>
            {
                if (cert == null) return false;
                byte[] hash = SHA256.HashData(cert.GetRawCertData());
                observed = Convert.ToHexString(hash).ToLowerInvariant();
                return CryptographicOperations.FixedTimeEquals(
                    System.Text.Encoding.ASCII.GetBytes(observed),
                    System.Text.Encoding.ASCII.GetBytes(normalizedExpected));
            });

            var authOptions = new SslClientAuthenticationOptions
            {
                TargetHost = host,
                EnabledSslProtocols = SslProtocols.Tls12 | SslProtocols.Tls13,
            };
            ssl.AuthenticateAsClientAsync(authOptions, cts.Token).GetAwaiter().GetResult();
            return string.Equals(observed, normalizedExpected, StringComparison.Ordinal);
        }
    }
}
'@

    $compileTemp = Join-Path ([IO.Path]::GetTempPath()) "pqshell-sandbox-bridge-helper-$PID-$([guid]::NewGuid().ToString('N').Substring(0, 6))"
    $null = [IO.Directory]::CreateDirectory($compileTemp)
    $helperPath = Join-Path $compileTemp 'SandboxBridgeHostHelpers.cs'
    try {
        [IO.File]::WriteAllText($helperPath, $helperCs, [Text.UTF8Encoding]::new($false))
        Add-Type -Path ($seamSources + $rbSources + @($helperPath)) -ReferencedAssemblies $refs -IgnoreWarnings -WarningAction SilentlyContinue
    }
    finally {
        if ([IO.Directory]::Exists($compileTemp)) {
            Remove-Item -LiteralPath $compileTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

try {
    $sourceRepos = @(Resolve-SourceRepos -ExplicitPaths $RepoPaths -BaseRepoRoot $repoRoot)
}
catch {
    Write-Error $_.Exception.Message -ErrorAction Continue
    exit 2
}

$realPortfolioRoot = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.sza\portfolio'
$createdSandbox = $false
if ([string]::IsNullOrWhiteSpace($SandboxRoot)) {
    $SandboxRoot = Join-Path ([IO.Path]::GetTempPath()) "pqshell-sandbox-bridge-$PID-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $createdSandbox = $true
}
$SandboxRoot = [IO.Path]::GetFullPath($SandboxRoot)

if ((Test-PathUnder $SandboxRoot $realPortfolioRoot) -or (Test-PathUnder $SandboxRoot $repoRoot)) {
    Write-Error "Refused unsafe -SandboxRoot '$SandboxRoot': must be outside the real portfolio and repository root." -ErrorAction Continue
    exit 2
}

$sandboxReposDir = Join-Path $SandboxRoot 'repos'
$sandboxPortfolioDir = Join-Path $SandboxRoot 'portfolio'
$sandboxInboxDir = Join-Path $sandboxPortfolioDir 'inbox'
$sandboxControlDir = Join-Path $SandboxRoot 'control'
$sandboxFileDoStateDir = Join-Path $SandboxRoot 'filedo-state'

$savedEnv = @{
    SZA_PORTFOLIO_ROOT     = $env:SZA_PORTFOLIO_ROOT
    SZA_HARNESS_ROOT       = $env:SZA_HARNESS_ROOT
    PQSHELL_FILEDO_DISABLE = $env:PQSHELL_FILEDO_DISABLE
    FILEDO_STATE_DIR       = $env:FILEDO_STATE_DIR
}

$runtime = $null
$terminalManager = $null
$sessionAdapter = $null
$exitCode = 0

try {
    $null = [IO.Directory]::CreateDirectory($sandboxReposDir)
    $null = [IO.Directory]::CreateDirectory($sandboxPortfolioDir)
    $null = [IO.Directory]::CreateDirectory($sandboxInboxDir)
    $null = [IO.Directory]::CreateDirectory($sandboxControlDir)
    $null = [IO.Directory]::CreateDirectory($sandboxFileDoStateDir)

    $reposJsonPath = Join-Path $sandboxPortfolioDir 'repos.json'
    $existingConfigPath = Join-Path $sandboxPortfolioDir 'remote-bridge-config.json'
    $reusingExisting = $ReuseSandbox -and [IO.File]::Exists($existingConfigPath) -and [IO.File]::Exists($reposJsonPath)

    $repoEntries = New-Object System.Collections.Generic.List[object]
    if ($reusingExisting) {
        $existingRegistry = (Get-Content -LiteralPath $reposJsonPath -Raw | ConvertFrom-Json)
        foreach ($entry in @($existingRegistry.repos)) {
            $repoEntries.Add([ordered]@{
                key            = [string]$entry.key
                path           = [string]$entry.path
                enabled        = [bool]$entry.enabled
                role           = [string]$entry.role
                permissionMode = [string]$entry.permissionMode
                maxWorkers     = [int]$entry.maxWorkers
                concurrent     = [bool]$entry.concurrent
                hold           = [bool]$entry.hold
                rank           = [int]$entry.rank
            })
        }
    }
    else {
        $queueLines = New-Object System.Collections.Generic.List[string]
        $queueLines.Add('# Portfolio Queue (sandbox)')
        $queueLines.Add('')
        $idx = 0
        foreach ($src in $sourceRepos) {
            $idx++
            $key = Get-RepoKey -DirPath $src -Index $idx
            $dst = Join-Path $sandboxReposDir $key
            if ([IO.Directory]::Exists($dst)) {
                Remove-Item -LiteralPath $dst -Recurse -Force
            }
            Copy-DirectoryRecursive -Source $src -Destination $dst
            $repoEntries.Add([ordered]@{
                key            = $key
                path           = $dst
                enabled        = $true
                role           = 'product'
                permissionMode = 'acceptEdits'
                maxWorkers     = 1
                concurrent     = $false
                hold           = $false
                rank           = ($idx * 10)
            })
            $queueLines.Add("$key`:*")
        }

        $registryObj = [ordered]@{
            schemaVersion = '1.0'
            repos         = $repoEntries.ToArray()
        }
        Write-Utf8Atomic -Path $reposJsonPath -Content (($registryObj | ConvertTo-Json -Depth 6) + "`n")
        Write-Utf8Atomic -Path (Join-Path $sandboxPortfolioDir 'PORTFOLIO_QUEUE.md') -Content (($queueLines -join "`n") + "`n")
    }

    $env:SZA_PORTFOLIO_ROOT = $sandboxPortfolioDir
    $env:SZA_HARNESS_ROOT = $harnessRoot
    $env:PQSHELL_FILEDO_DISABLE = '1'
    $env:FILEDO_STATE_DIR = $sandboxFileDoStateDir

    $packageDlls = @(
        Initialize-VendoredAssembly -NupkgPath $fePackagePath -AssemblyName 'Sza.FileEngineKit' -Framework 'net10.0-windows7.0'
        Initialize-VendoredAssembly -NupkgPath $atomicFilePackagePath -AssemblyName 'Sza.AtomicFile' -Framework 'net10.0'
        Initialize-VendoredAssembly -NupkgPath $exchangeKitPackagePath -AssemblyName 'Sza.ExchangeKit.Core' -Framework 'net10.0-windows7.0'
    )
    Initialize-RemoteBridgeTypes -ModernRootPath $modernRoot -BridgeDirPath $rbDir -PackageDllPaths $packageDlls

    $dataService = [PQShell.Modern.Data.FilePortfolioDataService]::new(
        $sandboxPortfolioDir,
        $pqScriptPath,
        $specDraftScriptPath,
        $null,
        $null,
        $updateScriptPath
    )
    $triageService = [PQShell.Modern.RemoteBridge.RemoteTriageAndReaderService]::CreateDefault(
        $sandboxPortfolioDir,
        $dataService,
        $harnessRoot
    )
    $terminalManager = [PQShell.Modern.Terminal.TerminalSessionManager]::new()

    $serverOpts = [PQShell.Modern.RemoteBridge.RemoteBridgeServerOptions]::new()
    if ($Port -eq 0) {
        $serverOpts.AllowEphemeralPortForTesting = $true
        $serverOpts.OverrideBindPort = 0
    }

    $dispatchOpts = [PQShell.Modern.RemoteBridge.RemoteDispatchOptions]::new()
    $dispatchOpts.PortfolioRoot = $sandboxPortfolioDir
    $dispatchOpts.TriageAndReader = $triageService

    $runtimeOpts = [PQShell.Modern.RemoteBridge.RemoteBridgeRuntimeOptions]::new()
    $runtimeOpts.PortfolioRoot = $sandboxPortfolioDir
    $runtimeOpts.InboxRoot = $sandboxInboxDir
    $runtimeOpts.ServerOptions = $serverOpts
    $runtimeOpts.DispatchOptions = $dispatchOpts

    $runtime = [PQShell.Modern.RemoteBridge.RemoteBridgeRuntime]::new($dataService, $null, $null, $runtimeOpts)

    $sessionOpts = [PQShell.Modern.RemoteBridge.SessionSkillRemoteHookOptions]::new()
    $sessionOpts.PortfolioRoot = $sandboxPortfolioDir
    $sessionOpts.PqScriptPath = $pqScriptPath
    $sessionAdapter = [PQShell.Modern.RemoteBridge.SessionSkillRemoteHookAdapter]::new(
        $terminalManager,
        $runtime.StreamAdapters.Terminal,
        $runtime.StreamHub,
        $dataService,
        $sessionOpts
    )
    # Same wiring as PQShell (ModernShellWindow): without it launched sessions are never
    # tracked, so 'sessions list' stays empty and 'session attach' answers target-missing.
    $null = $terminalManager.SubscribeAllMirrors($runtime.StreamAdapters.Terminal)
    $sessionBridge = [PQShell.Modern.RemoteBridge.Sandbox.SandboxSessionLabHookBridge]::new($sessionAdapter, $SandboxRoot)
    $runtime.SetSessionLabHooks($sessionBridge)
    $highRiskBridge = [PQShell.Modern.RemoteBridge.Sandbox.SandboxHighRiskHooks]::new(
        $sessionAdapter,
        $SandboxRoot,
        $sandboxPortfolioDir,
        $dataService,
        $runtime
    )
    $runtime.SetHighRiskHooks($highRiskBridge)

    $configPort = if ($Port -gt 0) { $Port } else { 47831 }
    if ($reusingExisting) {
        $cfg = $runtime.ConfigStore.Load().Config
    }
    else {
        $cfg = [PQShell.Modern.RemoteBridge.RemoteBridgeConfig]::CreateDefault()
    }
    $cfg.BindAddress = $BindAddress
    $cfg.PublicHost = $PublicHost
    $cfg.LanAddress = $LanAddress
    $cfg.ListenPort = $configPort
    $cfg.AccessMode = [Enum]::Parse([PQShell.Modern.RemoteBridge.RemoteAccessMode], $AccessMode)
    $cfg.Enabled = $false
    $runtime.ConfigStore.Save($cfg)

    $enableRes = $runtime.ConfigStore.TrySetEnabled($true, [PQShell.Modern.RemoteBridge.RemoteChangeOrigin]::LocalPerson)
    if (-not $enableRes.Applied) {
        throw "Failed to enable sandbox bridge: $($enableRes.Reason)"
    }

    $startResult = $runtime.StartAsync().GetAwaiter().GetResult()
    if (-not $startResult.Started) {
        throw "Failed to start sandbox RemoteBridgeServer: $($startResult.Reason)"
    }

    $snapshot = $dataService.GetSnapshotAsync(30).GetAwaiter().GetResult()
    $runtime.PublishPortfolioSnapshot($snapshot)
    $runtime.StreamAdapters.FlushAll()

    $activePairing = $runtime.PairingService.StartPairingSession(
        $PublicHost,
        $LanAddress,
        $startResult.BoundPort,
        $startResult.CertSha256Fingerprint,
        $startResult.SpkiSha256Fingerprint,
        $PairingTtlSeconds
    )

    function Get-EnrolledDevicesSummary($ConfigObj) {
        $items = @()
        foreach ($d in @($ConfigObj.Devices)) {
            $items += [ordered]@{
                deviceId       = [string]$d.DeviceId
                deviceName     = [string]$d.DeviceName
                revoked        = [bool]$d.Revoked
                personalLinked = [bool]$d.PersonalLinked
                readOnlyGrant  = [string]$d.ReadOnlyGrant.ToString()
            }
        }
        return ,$items
    }

    function Build-StatePayload([bool]$TlsOk, $PairingObj) {
        $currentCfg = $runtime.ConfigStore.Load().Config
        $repoKeys = @($snapshot.Repositories | ForEach-Object { $_.Key })
        $devices = Get-EnrolledDevicesSummary -ConfigObj $currentCfg
        return [ordered]@{
            listening             = [bool]$runtime.IsListening
            boundPort             = [int]$startResult.BoundPort
            bindAddress           = [string]$startResult.BindAddress
            publicHost            = [string]$PublicHost
            lanAddress            = [string]$LanAddress
            accessMode            = [string]$currentCfg.AccessMode.ToString()
            certSha256Fingerprint = [string]$startResult.CertSha256Fingerprint
            spkiSha256Fingerprint = [string]$startResult.SpkiSha256Fingerprint
            pairingUri            = [string]$PairingObj.PairingUri
            pairingToken          = [string]$PairingObj.Token
            pairingExpiresAtUtc   = [string]$PairingObj.ExpiresAtUtc.ToString('o')
            portfolioRoot         = [string]$sandboxPortfolioDir
            sandboxRoot           = [string]$SandboxRoot
            controlDir            = [string]$sandboxControlDir
            repos                 = $repoKeys
            streamCurrentSeq      = [long]$runtime.StreamHub.CurrentSeq
            activeStreams         = [int]$runtime.ActiveStreamCount
            enrolledDevices       = $devices
            tlsVerified           = $TlsOk
        }
    }

    $parsedUri = $null
    $uriOk = [PQShell.Modern.RemoteBridge.RemotePairingService]::TryParsePairingUri($activePairing.PairingUri, [ref]$parsedUri)
    if (-not $uriOk -or $null -eq $parsedUri) {
        throw "Generated pairing URI failed TryParsePairingUri validation."
    }
    if ($parsedUri.Port -ne $startResult.BoundPort -or $parsedUri.Token -ne $activePairing.Token) {
        throw "Parsed pairing URI fields do not match active pairing session."
    }
    if ($parsedUri.CertSha256Fingerprint -ne $startResult.CertSha256Fingerprint.ToLowerInvariant()) {
        throw "Parsed pairing URI cert fingerprint does not match active server certificate."
    }

    $tlsVerified = [PQShell.Modern.RemoteBridge.Sandbox.SandboxBridgeHostHelpers]::VerifyTlsFingerprint(
        $BindAddress,
        $startResult.BoundPort,
        $startResult.CertSha256Fingerprint,
        5000
    )
    if (-not $tlsVerified) {
        throw "Loopback TLS handshake fingerprint verification failed."
    }

    $expectedKeys = @($repoEntries | ForEach-Object { $_.key })
    $actualKeys = @($snapshot.Repositories | ForEach-Object { $_.Key })
    foreach ($ek in $expectedKeys) {
        if ($actualKeys -notcontains $ek) {
            throw "Sandbox portfolio snapshot missing expected repository '$ek'. Actual: $($actualKeys -join ', ')"
        }
    }

    $payload = Build-StatePayload -TlsOk $tlsVerified -PairingObj $activePairing
    $jsonOut = $payload | ConvertTo-Json -Depth 6
    if (-not [string]::IsNullOrWhiteSpace($StateFile)) {
        Write-Utf8Atomic -Path $StateFile -Content ($jsonOut + "`n")
    }
    Write-Output $jsonOut

    if (-not $Smoke) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $lastEnrolledJson = (Get-EnrolledDevicesSummary -ConfigObj $runtime.ConfigStore.Load().Config | ConvertTo-Json -Compress -Depth 4)
        $lastStreamSeq = [long]$runtime.StreamHub.CurrentSeq
        while ($true) {
            if (-not [string]::IsNullOrWhiteSpace($StopFile) -and [IO.File]::Exists($StopFile)) {
                break
            }
            if ($DurationSeconds -gt 0 -and $sw.Elapsed.TotalSeconds -ge $DurationSeconds) {
                break
            }

            $updated = $false
            $pairCmd = Join-Path $sandboxControlDir 'new-pairing.cmd'
            if ([IO.File]::Exists($pairCmd)) {
                $rawTtl = ([IO.File]::ReadAllText($pairCmd)).Trim()
                Remove-Item -LiteralPath $pairCmd -Force -ErrorAction SilentlyContinue
                $ttl = $PairingTtlSeconds
                [int]$parsedTtl = 0
                if ([int]::TryParse($rawTtl, [ref]$parsedTtl) -and $parsedTtl -ge 15 -and $parsedTtl -le 600) {
                    $ttl = $parsedTtl
                }
                $activePairing = $runtime.PairingService.StartPairingSession(
                    $PublicHost,
                    $LanAddress,
                    $startResult.BoundPort,
                    $startResult.CertSha256Fingerprint,
                    $startResult.SpkiSha256Fingerprint,
                    $ttl
                )
                $updated = $true
            }

            $revokeCmd = Join-Path $sandboxControlDir 'revoke.cmd'
            if ([IO.File]::Exists($revokeCmd)) {
                $deviceId = ([IO.File]::ReadAllText($revokeCmd)).Trim()
                Remove-Item -LiteralPath $revokeCmd -Force -ErrorAction SilentlyContinue
                if (-not [string]::IsNullOrEmpty($deviceId)) {
                    $null = $runtime.PairingService.RevokeDevice($deviceId)
                }
                $updated = $true
            }

            $modeCmd = Join-Path $sandboxControlDir 'mode.cmd'
            if ([IO.File]::Exists($modeCmd)) {
                $modeText = ([IO.File]::ReadAllText($modeCmd)).Trim()
                Remove-Item -LiteralPath $modeCmd -Force -ErrorAction SilentlyContinue
                if ($modeText -eq 'Personal' -or $modeText -eq 'Strict') {
                    $modeEnum = [Enum]::Parse([PQShell.Modern.RemoteBridge.RemoteAccessMode], $modeText)
                    $null = $runtime.ConfigStore.TrySetAccessMode($modeEnum, [PQShell.Modern.RemoteBridge.RemoteChangeOrigin]::LocalPerson)
                }
                $updated = $true
            }

            $grantCmd = Join-Path $sandboxControlDir 'grant-readonly.cmd'
            if ([IO.File]::Exists($grantCmd)) {
                $rawGrant = ([IO.File]::ReadAllText($grantCmd)).Trim()
                Remove-Item -LiteralPath $grantCmd -Force -ErrorAction SilentlyContinue
                $gParts = $rawGrant.Split('|', 2)
                if ($gParts.Length -eq 2) {
                    $gDevId = $gParts[0].Trim()
                    $gLevel = $gParts[1].Trim()
                    if ($gLevel -eq 'Always' -or $gLevel -eq 'None' -or $gLevel -eq 'Ask') {
                        $curCfg = $runtime.ConfigStore.Load().Config
                        $devRec = $curCfg.FindDevice($gDevId)
                        if ($null -ne $devRec) {
                            $devRec.ReadOnlyGrant = [Enum]::Parse([PQShell.Modern.RemoteBridge.RemoteGrantLevel], $gLevel)
                            $null = $runtime.ConfigStore.TryUpdateDevice([PQShell.Modern.RemoteBridge.RemoteChangeOrigin]::LocalPerson, $devRec)
                        }
                    }
                }
                $updated = $true
            }

            $pubCmd = Join-Path $sandboxControlDir 'publish-event.cmd'
            if ([IO.File]::Exists($pubCmd)) {
                $lines = [IO.File]::ReadAllLines($pubCmd)
                Remove-Item -LiteralPath $pubCmd -Force -ErrorAction SilentlyContinue
                foreach ($line in $lines) {
                    if ([string]::IsNullOrWhiteSpace($line)) { continue }
                    $eParts = $line.Split('|', 3)
                    if ($eParts.Length -eq 3) {
                        $null = $runtime.StreamHub.Publish($eParts[0].Trim(), $eParts[1].Trim(), $eParts[2])
                    }
                }
                $updated = $true
            }

            $seedWorkerCmd = Join-Path $sandboxControlDir 'seed-worker.cmd'
            if ([IO.File]::Exists($seedWorkerCmd)) {
                try {
                    $rawWorker = Read-ControlFileText -Path $seedWorkerCmd
                    Remove-Item -LiteralPath $seedWorkerCmd -Force -ErrorAction SilentlyContinue
                    $wSpec = $rawWorker | ConvertFrom-Json
                    $slotNum = [int](Get-JsonOptionalProperty $wSpec 'slot' 1)
                    $quietMins = [int](Get-JsonOptionalProperty $wSpec 'quietMinutes' 0)
                    $elapsedVal = Get-JsonOptionalProperty $wSpec 'elapsedMinutes' $null
                    $elapsedMins = if ($null -ne $elapsedVal) { [int]$elapsedVal } else { [Math]::Max(2, $quietMins + 1) }
                    $repoTxt = [string](Get-JsonOptionalProperty $wSpec 'repo' '')
                    $ticketTxt = [string](Get-JsonOptionalProperty $wSpec 'ticket' '')
                    $titleTxt = [string](Get-JsonOptionalProperty $wSpec 'title' '')
                    $agentTxt = [string](Get-JsonOptionalProperty $wSpec 'agent' '')
                    $modelTxt = [string](Get-JsonOptionalProperty $wSpec 'model' '')
                    $rawAlertLv = [string](Get-JsonOptionalProperty $wSpec 'alertLevel' '')
                    $rawAlertRsn = [string](Get-JsonOptionalProperty $wSpec 'alertReason' '')
                    $rawPhase = [string](Get-JsonOptionalProperty $wSpec 'phase' '')
                    $rawStep = [string](Get-JsonOptionalProperty $wSpec 'stepLine' '')
                    $alertLv = if (-not [string]::IsNullOrWhiteSpace($rawAlertLv)) { $rawAlertLv } elseif ($quietMins -ge 3) { 'warning' } else { 'normal' }
                    $alertRsn = if (-not [string]::IsNullOrWhiteSpace($rawAlertRsn)) { $rawAlertRsn } elseif ($quietMins -ge 3) { "Quiet for ${quietMins}m" } else { '' }
                    $phaseTxt = if (-not [string]::IsNullOrWhiteSpace($rawPhase)) { $rawPhase } else { 'Implement' }
                    $stepTxt = if (-not [string]::IsNullOrWhiteSpace($rawStep)) { $rawStep } else { "Working on $ticketTxt" }
                    $selfProc = [Diagnostics.Process]::GetCurrentProcess()
                    $startedAtIso = $selfProc.StartTime.ToUniversalTime().ToString('o')
                    $sinceIso = [DateTimeOffset]::UtcNow.AddMinutes(-$elapsedMins).ToString('o')
                    $seenIso = [DateTimeOffset]::UtcNow.AddMinutes(-$quietMins).ToString('o')
                    $runDir = Join-Path $sandboxPortfolioDir 'run'
                    $null = [IO.Directory]::CreateDirectory($runDir)
                    $workerObj = [ordered]@{
                        pid         = [int]$PID
                        startedAt   = $startedAtIso
                        repository  = $repoTxt
                        ticket      = $ticketTxt
                        title       = $titleTxt
                        agent       = $agentTxt
                        model       = $modelTxt
                        since       = $sinceIso
                        seen        = $seenIso
                        phase       = $phaseTxt
                        stepLine    = $stepTxt
                        alertLevel  = $alertLv
                        alertReason = $alertRsn
                    }
                    Write-Utf8Atomic -Path (Join-Path $runDir "worker-$slotNum.json") -Content (($workerObj | ConvertTo-Json -Depth 4) + "`n")
                    $snapshot = $dataService.GetSnapshotAsync(30).GetAwaiter().GetResult()
                    $runtime.PublishPortfolioSnapshot($snapshot)
                    $runtime.StreamAdapters.FlushAll()
                    $workerDelta = [ordered]@{
                        activeCount  = @($snapshot.Workers).Count
                        removedSlots = @()
                        changed      = @(
                            [ordered]@{
                                slot             = $slotNum
                                pid              = [int]$PID
                                repo             = $repoTxt
                                ticketId         = $ticketTxt
                                title            = $titleTxt
                                provider         = $agentTxt
                                model            = $modelTxt
                                phase            = $phaseTxt
                                stepLine         = $stepTxt
                                alertLevel       = $alertLv
                                alertReason      = $alertRsn
                                startedAtUtc     = $sinceIso
                                lastHeartbeatUtc = $seenIso
                                steps            = @($stepTxt)
                            }
                        )
                    }
                    $null = $runtime.StreamHub.Publish([PQShell.Modern.RemoteBridge.RemoteStreamTopics]::Workers, 'workers.delta', ($workerDelta | ConvertTo-Json -Compress -Depth 6))
                }
                catch {
                    if ([IO.File]::Exists($seedWorkerCmd)) {
                        Remove-Item -LiteralPath $seedWorkerCmd -Force -ErrorAction SilentlyContinue
                    }
                    Write-ControlError -ControlDir $sandboxControlDir -CommandName 'seed-worker.cmd' -Message $_.Exception.Message
                }
                $updated = $true
            }

            $removeWorkerCmd = Join-Path $sandboxControlDir 'remove-worker.cmd'
            if ([IO.File]::Exists($removeWorkerCmd)) {
                $slotRaw = ([IO.File]::ReadAllText($removeWorkerCmd)).Trim()
                Remove-Item -LiteralPath $removeWorkerCmd -Force -ErrorAction SilentlyContinue
                if (-not [string]::IsNullOrEmpty($slotRaw)) {
                    $wf = Join-Path $sandboxPortfolioDir "run\worker-$slotRaw.json"
                    if ([IO.File]::Exists($wf)) {
                        Remove-Item -LiteralPath $wf -Force -ErrorAction SilentlyContinue
                    }
                    $snapshot = $dataService.GetSnapshotAsync(30).GetAwaiter().GetResult()
                    $runtime.PublishPortfolioSnapshot($snapshot)
                    $runtime.StreamAdapters.FlushAll()
                    $remDelta = [ordered]@{
                        activeCount  = @($snapshot.Workers).Count
                        changed      = @()
                        removedSlots = @($slotRaw)
                    }
                    $null = $runtime.StreamHub.Publish([PQShell.Modern.RemoteBridge.RemoteStreamTopics]::Workers, 'workers.delta', ($remDelta | ConvertTo-Json -Compress -Depth 4))
                }
                $updated = $true
            }

            $seedLimitCmd = Join-Path $sandboxControlDir 'seed-limit.cmd'
            if ([IO.File]::Exists($seedLimitCmd)) {
                try {
                    $rawLim = Read-ControlFileText -Path $seedLimitCmd
                    Remove-Item -LiteralPath $seedLimitCmd -Force -ErrorAction SilentlyContinue
                    $lSpec = $rawLim | ConvertFrom-Json
                    $providersVal = Get-JsonOptionalProperty $lSpec 'providers' $null
                    if ($null -ne $providersVal) {
                        Write-Utf8Atomic -Path (Join-Path $sandboxPortfolioDir 'providers.json') -Content (($providersVal | ConvertTo-Json -Depth 8) + "`n")
                    }
                    $holdsVal = Get-JsonOptionalProperty $lSpec 'holds' $null
                    if ($null -ne $holdsVal) {
                        $holdsDir = Join-Path $sandboxPortfolioDir 'holds'
                        $null = [IO.Directory]::CreateDirectory($holdsDir)
                        foreach ($prop in $holdsVal.PSObject.Properties) {
                            $hPath = Join-Path $holdsDir "$($prop.Name).json"
                            if ($null -eq $prop.Value) {
                                if ([IO.File]::Exists($hPath)) { Remove-Item -LiteralPath $hPath -Force -ErrorAction SilentlyContinue }
                            } else {
                                Write-Utf8Atomic -Path $hPath -Content (($prop.Value | ConvertTo-Json -Depth 4) + "`n")
                            }
                        }
                    }
                    $snapshot = $dataService.GetSnapshotAsync(30).GetAwaiter().GetResult()
                    $runtime.PublishPortfolioSnapshot($snapshot)
                    $runtime.StreamAdapters.FlushAll()
                }
                catch {
                    if ([IO.File]::Exists($seedLimitCmd)) {
                        Remove-Item -LiteralPath $seedLimitCmd -Force -ErrorAction SilentlyContinue
                    }
                    Write-ControlError -ControlDir $sandboxControlDir -CommandName 'seed-limit.cmd' -Message $_.Exception.Message
                }
                $updated = $true
            }

            $refreshCmd = Join-Path $sandboxControlDir 'refresh.cmd'
            if ([IO.File]::Exists($refreshCmd)) {
                Remove-Item -LiteralPath $refreshCmd -Force -ErrorAction SilentlyContinue
                $snapshot = $dataService.GetSnapshotAsync(30).GetAwaiter().GetResult()
                $runtime.PublishPortfolioSnapshot($snapshot)
                $runtime.StreamAdapters.FlushAll()
                $updated = $true
            }

            $curEnrolledJson = (Get-EnrolledDevicesSummary -ConfigObj $runtime.ConfigStore.Load().Config | ConvertTo-Json -Compress -Depth 4)
            $curStreamSeq = [long]$runtime.StreamHub.CurrentSeq
            if ($curEnrolledJson -ne $lastEnrolledJson -or $curStreamSeq -ne $lastStreamSeq) {
                $lastEnrolledJson = $curEnrolledJson
                $lastStreamSeq = $curStreamSeq
                $updated = $true
            }

            if ($updated -and -not [string]::IsNullOrWhiteSpace($StateFile)) {
                $payload = Build-StatePayload -TlsOk $tlsVerified -PairingObj $activePairing
                Write-Utf8Atomic -Path $StateFile -Content (($payload | ConvertTo-Json -Depth 6) + "`n")
            }

            Start-Sleep -Milliseconds 150
        }
    }
}
catch {
    Write-Error "sandbox-bridge failed: $($_.Exception.Message)" -ErrorAction Continue
    $exitCode = 1
}
finally {
    if ($null -ne $runtime) {
        try { $null = $runtime.StopAsync().GetAwaiter().GetResult() } catch { }
        try { $runtime.Dispose() } catch { }
    }
    if ($null -ne $sessionAdapter) {
        try { $sessionAdapter.Dispose() } catch { }
    }
    if ($null -ne $terminalManager) {
        try { $terminalManager.Dispose() } catch { }
    }
    foreach ($k in $savedEnv.Keys) {
        $v = $savedEnv[$k]
        if ($null -eq $v) {
            Remove-Item "Env:$k" -ErrorAction SilentlyContinue
        } else {
            Set-Item "Env:$k" $v
        }
    }
    if ($Smoke -and -not $KeepSandbox -and $createdSandbox -and [IO.Directory]::Exists($SandboxRoot)) {
        Remove-Item -LiteralPath $SandboxRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

exit $exitCode
