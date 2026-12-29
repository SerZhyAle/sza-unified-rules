#requires -Version 7.0
<#
.SYNOPSIS
    Fast zero-subprocess checks for PQShell FileDO session host client, IConPtyHost adapter, and TerminalSession/Manager host extensions (CANONR-1457).
.DESCRIPTION
    Compiles ConPtyNative.cs, ConPtyProcess.cs, FileDoSessionHostClient.cs, FileDoSessionHost.cs,
    TerminalSession.cs, and TerminalSessionManager.cs in memory via .NET 10 Add-Type with
    -DPQSHELL_TERMINAL_CORE_ONLY and fake runner/environment/local-host seams (zero subprocesses,
    zero real FileDO host, zero network).
    Cases:
      1  Static guards: zero WPF, zero network APIs (Invariant 11), zero unsafe, zero DllImport,
         zero hardcoded machine paths or product literals in FileDoSessionHostClient.cs and FileDoSessionHost.cs
      2  Executable resolution & disable flags (PQSHELL_FILEDO_DISABLE / FILEDO_CLI_DISABLE precedence,
         PQSHELL_FILEDO_EXE -> FILEDO_CLI_EXE -> PATH -> SZA_DELIVERY_ROOT/filedo.exe, explicit FileDoPath, exe-missing)
      3  Shared-state-dir default: null StateDirectoryOverride by default (never forces isolated PQShell\filedo-state);
         explicit override passes through to runner request
      4  ProbeReadinessAsync fallback reasons (exe-missing, disabled, compact exit-10 fallback to commands --json,
         probe-failed, too-old, host-disabled via settings/refusal/data.enabled, unknown-profile, host-refused, ready)
      5  Secret redaction: RedactSecrets and StartSessionAsync error/reason/memoryFloor scrub env secrets,
         Bearer, sk-, AIza, ghp_, and api_key= tokens
      6  All 7 session CLI verbs (List with/without includeAll, Status, Start incl. slot-full and both
         memory-floor below-floor & unknown, Output, Message with deliveryMode, Interrupt, Stop)
      7  FileDoSessionHost attach & start modes plus monotonic byte-offset replay (offset 0, incremental chunks,
         Cyrillic/Ukrainian UTF-8 fidelity, terminal state triggers Exited once)
      8  FileDoSessionHost input/control routing (WriteInput("\u0003") & SendCtrlC -> interrupt, text -> message
         with delivery feedback, empty newline ignored, StopGracefullyAsync/Terminate stop only target session)
      9  FileDoSessionHost.Dispose() detaches only (cancels local poller, zero stop or interrupt calls)
      10 TerminalSession & TerminalSessionManager coexistence (per-request HostFactory, host metadata preserved
         across WithTitle/GetSnapshot, TryGetSessionByHostId, GetHostBackedSessions, DetachSession refuses live
         local session & detaches host session, manager.Dispose terminates local host and only detaches FileDO host)
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$terminalRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern\Terminal'

$conPtyNativePath = Join-Path $terminalRoot 'ConPtyNative.cs'
$conPtyProcessPath = Join-Path $terminalRoot 'ConPtyProcess.cs'
$clientPath = Join-Path $terminalRoot 'FileDoSessionHostClient.cs'
$hostPath = Join-Path $terminalRoot 'FileDoSessionHost.cs'
$sessionPath = Join-Path $terminalRoot 'TerminalSession.cs'
$managerPath = Join-Path $terminalRoot 'TerminalSessionManager.cs'

$run = 0; $passed = 0; $failed = 0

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

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-filedo-session-host-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

$helperSource = @'
#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Terminal.HostTests
{
    public sealed class FakeFileDoEnvironment : IFileDoSessionEnvironment
    {
        public Dictionary<string, string?> EnvVars { get; } = new Dictionary<string, string?>(StringComparer.OrdinalIgnoreCase);
        public HashSet<string> ExistingFiles { get; } = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        public Dictionary<string, string> FileContents { get; } = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        public List<string> PathDirs { get; } = new List<string>();
        public bool ThrowOnRead { get; set; }

        public string? GetEnvironmentVariable(string name)
        {
            return EnvVars.TryGetValue(name, out string? value) ? value : null;
        }

        public bool FileExists(string path)
        {
            if (string.IsNullOrWhiteSpace(path)) return false;
            return ExistingFiles.Contains(path) || FileContents.ContainsKey(path);
        }

        public string GetFullPath(string path)
        {
            return Path.GetFullPath(path);
        }

        public string ReadAllTextUtf8(string path)
        {
            if (ThrowOnRead) throw new IOException("simulated read error");
            if (FileContents.TryGetValue(path, out string? content)) return content;
            throw new FileNotFoundException("fake file not found", path);
        }

        public IReadOnlyList<string> GetPathDirectories()
        {
            return PathDirs;
        }
    }

    public sealed class FakeFileDoProcessRunner : IFileDoSessionProcessRunner
    {
        private readonly object _lock = new object();
        public List<FileDoSessionProcessRequest> Calls { get; } = new List<FileDoSessionProcessRequest>();
        public Func<FileDoSessionProcessRequest, FileDoSessionProcessResult>? Handler { get; set; }

        public Task<FileDoSessionProcessResult> RunAsync(
            FileDoSessionProcessRequest request,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            lock (_lock)
            {
                Calls.Add(request);
            }

            if (Handler != null)
            {
                return Task.FromResult(Handler(request));
            }

            return Task.FromResult(new FileDoSessionProcessResult(1, "", "no fake handler configured"));
        }

        public int CountVerb(string verb)
        {
            lock (_lock)
            {
                return Calls.Count(c => c.Arguments.Count >= 2 && c.Arguments[0] == "session" && c.Arguments[1] == verb);
            }
        }

        public int CountVerbForSession(string verb, string sessionId)
        {
            lock (_lock)
            {
                return Calls.Count(c =>
                    c.Arguments.Count >= 3 &&
                    c.Arguments[0] == "session" &&
                    c.Arguments[1] == verb &&
                    c.Arguments[2] == sessionId);
            }
        }
    }

    public sealed class FakeLocalConPtyHost : IConPtyHost
    {
        private static int _nextPid = 51000;
        public int ProcessId { get; private set; }
        public bool IsRunning { get; private set; }
        public int? ExitCode { get; private set; }
        public int Columns { get; private set; }
        public int Rows { get; private set; }
        public int TerminateCount { get; private set; }
        public bool Disposed { get; private set; }

        public event EventHandler<byte[]>? OutputReceived;
        public event EventHandler<int>? Exited;

        public void Start(ConPtyStartOptions options)
        {
            ProcessId = Interlocked.Increment(ref _nextPid);
            Columns = options.Columns;
            Rows = options.Rows;
            IsRunning = true;
            ExitCode = null;
        }

        public void EmitUtf8(string text)
        {
            OutputReceived?.Invoke(this, Encoding.UTF8.GetBytes(text));
        }

        public void WriteInput(byte[] data) { }
        public void WriteInput(string text) { }
        public void Resize(int columns, int rows) { Columns = columns; Rows = rows; }
        public void SendCtrlC() { }

        public Task<bool> WaitForExitAsync(TimeSpan timeout, CancellationToken cancellationToken = default)
        {
            return Task.FromResult(!IsRunning);
        }

        public Task<bool> StopGracefullyAsync(TimeSpan gracefulTimeout, bool forceOnTimeout = false, CancellationToken cancellationToken = default)
        {
            IsRunning = false;
            ExitCode = 0;
            Exited?.Invoke(this, 0);
            return Task.FromResult(true);
        }

        public void Terminate(uint exitCode = 1)
        {
            TerminateCount++;
            if (IsRunning)
            {
                IsRunning = false;
                ExitCode = unchecked((int)exitCode);
                Exited?.Invoke(this, ExitCode.Value);
            }
        }

        public void Dispose()
        {
            Disposed = true;
            IsRunning = false;
        }
    }
}
'@

try {
    foreach ($p in @($conPtyNativePath, $conPtyProcessPath, $clientPath, $hostPath, $sessionPath, $managerPath)) {
        Assert-That (Test-Path -LiteralPath $p -PathType Leaf) "Missing source file: $p"
    }

    $helperPath = Join-Path $scratch 'HostTestHelpers.cs'
    [IO.File]::WriteAllText($helperPath, $helperSource, [Text.UTF8Encoding]::new($false))

    $refDlls = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll'))
    $null = Add-Type -Path @(
        $conPtyNativePath,
        $conPtyProcessPath,
        $clientPath,
        $hostPath,
        $sessionPath,
        $managerPath,
        $helperPath
    ) -ReferencedAssemblies $refDlls -CompilerOptions @(
        '/define:PQSHELL_TERMINAL_CORE_ONLY',
        '/nullable:enable',
        '/warnaserror:CS0108,CS0162,CS0164,CS0168,CS0219,CS0414,CS0649,CS1998'
    )

    Run-Case '1. Static guards: zero WPF, zero network APIs, zero unsafe/DllImport, zero hardcoded paths' {
        $netPattern = 'System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bNetworkStream\b|\bSocketType\b|\bProtocolType\b'
        $wpfPattern = 'System\.Windows|PresentationFramework|PresentationCore|WindowsBase'
        $hardcodedPattern = 'C:\\Users\\|P:\\WEB\\|PQShell\\filedo-state|FastMediaSorter|serzhyale|FMS_'
        foreach ($p in @($clientPath, $hostPath)) {
            $name = [IO.Path]::GetFileName($p)
            $code = Remove-CsComments ([IO.File]::ReadAllText($p))
            Assert-That ($code -notmatch $wpfPattern) "Forbidden WPF reference in $name"
            Assert-That ($code -notmatch $netPattern) "Forbidden network API in $name (Invariant 11)"
            Assert-That ($code -notmatch '\bunsafe\b') "Forbidden unsafe keyword in $name"
            Assert-That ($code -notmatch '\[\s*DllImport\s*\(') "Forbidden DllImport in $name"
            Assert-That ($code -notmatch $hardcodedPattern) "Forbidden hardcoded path or product literal in $name"
        }
    }

    Run-Case '2. Executable resolution and disable flags precedence' {
        $envFake = [PQShell.Modern.Terminal.HostTests.FakeFileDoEnvironment]::new()
        $runner = [PQShell.Modern.Terminal.HostTests.FakeFileDoProcessRunner]::new()
        $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $runner, $envFake)

        $missing = $client.ResolveExecutable()
        Assert-That (-not $missing.Ok -and $missing.Reason -ceq 'exe-missing') "expected exe-missing, got $($missing.Reason)"

        $primaryExe = 'C:\bin-primary\filedo.exe'
        $legacyExe = 'C:\bin-legacy\filedo.exe'
        $pathDir = 'C:\bin-path'
        $pathExe = [IO.Path]::Combine($pathDir, 'filedo.exe')
        $deliveryRoot = 'C:\delivery'
        $deliveryExe = [IO.Path]::Combine($deliveryRoot, 'filedo.exe')
        $explicitExe = 'C:\explicit\filedo.exe'

        $envFake.ExistingFiles.Add($deliveryExe) | Out-Null
        $envFake.EnvVars['SZA_DELIVERY_ROOT'] = $deliveryRoot
        $rDelivery = $client.ResolveExecutable()
        Assert-That ($rDelivery.Ok -and $rDelivery.ExePath -ieq $deliveryExe) 'expected SZA_DELIVERY_ROOT/filedo.exe'

        $envFake.ExistingFiles.Add($pathExe) | Out-Null
        $envFake.PathDirs.Add($pathDir)
        $rPath = $client.ResolveExecutable()
        Assert-That ($rPath.Ok -and $rPath.ExePath -ieq $pathExe) 'PATH must beat SZA_DELIVERY_ROOT'

        $envFake.ExistingFiles.Add($legacyExe) | Out-Null
        $envFake.EnvVars['FILEDO_CLI_EXE'] = $legacyExe
        $rLegacy = $client.ResolveExecutable()
        Assert-That ($rLegacy.Ok -and $rLegacy.ExePath -ieq $legacyExe) 'FILEDO_CLI_EXE must beat PATH'

        $envFake.ExistingFiles.Add($primaryExe) | Out-Null
        $envFake.EnvVars['PQSHELL_FILEDO_EXE'] = $primaryExe
        $rPrimary = $client.ResolveExecutable()
        Assert-That ($rPrimary.Ok -and $rPrimary.ExePath -ieq $primaryExe) 'PQSHELL_FILEDO_EXE must beat FILEDO_CLI_EXE'

        $envFake.EnvVars['FILEDO_CLI_DISABLE'] = '1'
        $rLegacyOff = $client.ResolveExecutable()
        Assert-That (-not $rLegacyOff.Ok -and $rLegacyOff.Reason -ceq 'disabled') 'legacy disable must disable client'

        $envFake.EnvVars['PQSHELL_FILEDO_DISABLE'] = '0'
        $rOverrideOn = $client.ResolveExecutable()
        Assert-That ($rOverrideOn.Ok -and $rOverrideOn.ExePath -ieq $primaryExe) 'PQSHELL_FILEDO_DISABLE=0 must override legacy disable'

        $envFake.EnvVars['PQSHELL_FILEDO_DISABLE'] = '1'
        $rPrimaryOff = $client.ResolveExecutable()
        Assert-That (-not $rPrimaryOff.Ok -and $rPrimaryOff.Reason -ceq 'disabled') 'PQSHELL_FILEDO_DISABLE=1 must disable client'

        $explicitOpts = [PQShell.Modern.Terminal.FileDoSessionHostClientOptions]::new()
        $explicitOpts.FileDoPath = $explicitExe
        $explicitClient = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($explicitOpts, $runner, $envFake)
        $rExplicitMissing = $explicitClient.ResolveExecutable()
        Assert-That (-not $rExplicitMissing.Ok -and $rExplicitMissing.Reason -ceq 'exe-missing') 'missing explicit FileDoPath must return exe-missing'

        $envFake.ExistingFiles.Add($explicitExe) | Out-Null
        $rExplicit = $explicitClient.ResolveExecutable()
        Assert-That ($rExplicit.Ok -and $rExplicit.ExePath -ieq $explicitExe) 'existing explicit FileDoPath must resolve even when disable env is set'
    }

    Run-Case '3. Shared-state-dir default never forces isolated PQShell state directory' {
        $envFake = [PQShell.Modern.Terminal.HostTests.FakeFileDoEnvironment]::new()
        $exe = 'C:\tools\filedo.exe'
        $envFake.ExistingFiles.Add($exe) | Out-Null
        $envFake.EnvVars['PQSHELL_FILEDO_EXE'] = $exe

        $runner = [PQShell.Modern.Terminal.HostTests.FakeFileDoProcessRunner]::new()
        $runner.Handler = {
            param($req)
            [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"hostRunning":true,"sessions":[]}}')
        }

        $sharedClient = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $runner, $envFake)
        Assert-That ($null -eq $sharedClient.StateDirectoryOverride) 'default client must leave StateDirectoryOverride null'
        $resShared = $sharedClient.ListSessionsAsync($false).GetAwaiter().GetResult()
        Assert-That $resShared.Ok 'shared list failed'
        Assert-That ($runner.Calls.Count -eq 1 -and $null -eq $runner.Calls[0].StateDirectoryOverride) 'default runner request must inherit ambient FILEDO_STATE_DIR'

        $runnerSrc = [IO.File]::ReadAllText($clientPath)
        Assert-That ($runnerSrc.Contains('if (!string.IsNullOrWhiteSpace(request.StateDirectoryOverride))')) 'DefaultFileDoSessionProcessRunner must set FILEDO_STATE_DIR only on explicit override'

        $overrideOpts = [PQShell.Modern.Terminal.FileDoSessionHostClientOptions]::new()
        $overrideOpts.StateDirectoryOverride = 'C:\test-state'
        $overrideClient = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($overrideOpts, $runner, $envFake)
        Assert-That ($overrideClient.StateDirectoryOverride -ceq 'C:\test-state') 'explicit override not exposed'
        $null = $overrideClient.ListSessionsAsync($true).GetAwaiter().GetResult()
        Assert-That ($runner.Calls[1].StateDirectoryOverride -ceq 'C:\test-state') 'explicit override must pass through to runner request'
    }

    Run-Case '4. ProbeReadinessAsync fallback reasons and compact-to-legacy commands fallback' {
        $envFake = [PQShell.Modern.Terminal.HostTests.FakeFileDoEnvironment]::new()
        $runner = [PQShell.Modern.Terminal.HostTests.FakeFileDoProcessRunner]::new()
        $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $runner, $envFake)

        $rMissing = $client.ProbeReadinessAsync().GetAwaiter().GetResult()
        Assert-That (-not $rMissing.Ok -and $rMissing.Reason -ceq 'exe-missing') 'expected exe-missing'

        $exe = 'C:\tools\filedo.exe'
        $envFake.ExistingFiles.Add($exe) | Out-Null
        $envFake.EnvVars['PQSHELL_FILEDO_EXE'] = $exe
        $envFake.EnvVars['PQSHELL_FILEDO_DISABLE'] = '1'
        $rDisabled = $client.ProbeReadinessAsync().GetAwaiter().GetResult()
        Assert-That (-not $rDisabled.Ok -and $rDisabled.Reason -ceq 'disabled') 'expected disabled'
        $envFake.EnvVars['PQSHELL_FILEDO_DISABLE'] = '0'

        $script:probeMode = 'probe-fail'
        $runner.Handler = {
            param($req)
            $argsLine = $req.Arguments -join ' '
            if ($argsLine -ceq 'commands --compact --json') {
                if ($script:probeMode -ceq 'compact-fallback') {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(10, '{"status":"error","exitCode":10,"error":"unknown flag --compact"}')
                }
                if ($script:probeMode -ceq 'probe-fail') {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(2, '{"status":"error","exitCode":2,"error":"boom"}')
                }
                if ($script:probeMode -ceq 'too-old') {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"families":[{"name":"core","operations":[{"name":"list"}]}]}')
                }
                return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"families":[{"name":"session","operations":[{"name":"session start"},{"name":"session list"}]}]}')
            }
            if ($argsLine -ceq 'commands --json') {
                return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"commands":[{"name":"session"}]}')
            }
            if ($argsLine -ceq 'session list --json') {
                if ($script:probeMode -ceq 'host-disabled') {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(10, '{"status":"error","verdict":"Refused","exitCode":10,"reason":"disabled","message":"session host disabled"}')
                }
                if ($script:probeMode -ceq 'list-disabled-data') {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"enabled":false,"hostRunning":false,"sessions":[]}}')
                }
                if ($script:probeMode -ceq 'host-refused') {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(12, '{"status":"error","verdict":"Refused","exitCode":12,"reason":"permission","message":"pipe denied"}')
                }
                return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"hostRunning":true,"sessions":[]}}')
            }
            return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(10, '{"status":"error","message":"unexpected"}')
        }

        $rFail = $client.ProbeReadinessAsync().GetAwaiter().GetResult()
        Assert-That (-not $rFail.Ok -and $rFail.Reason -ceq 'probe-failed') 'expected probe-failed'

        $script:probeMode = 'too-old'
        $rOld = $client.ProbeReadinessAsync().GetAwaiter().GetResult()
        Assert-That (-not $rOld.Ok -and $rOld.Reason -ceq 'too-old') 'expected too-old'

        $script:probeMode = 'ready'
        $cfgPath = 'C:\state\cli-settings.json'
        $envFake.FileContents[$cfgPath] = '{"sessions":{"enabled":false,"profiles":{"codex-pq":{}}}}'
        $rCfgOff = $client.ProbeReadinessAsync('codex-pq', $cfgPath).GetAwaiter().GetResult()
        Assert-That (-not $rCfgOff.Ok -and $rCfgOff.Reason -ceq 'host-disabled') 'expected host-disabled from settings'

        $envFake.FileContents[$cfgPath] = '{"sessions":{"enabled":true,"profiles":{"other":{}}}}'
        $rUnknownProf = $client.ProbeReadinessAsync('codex-pq', $cfgPath).GetAwaiter().GetResult()
        Assert-That (-not $rUnknownProf.Ok -and $rUnknownProf.Reason -ceq 'unknown-profile') 'expected unknown-profile'

        $envFake.ThrowOnRead = $true
        $rBadCfg = $client.ProbeReadinessAsync('codex-pq', $cfgPath).GetAwaiter().GetResult()
        Assert-That (-not $rBadCfg.Ok -and $rBadCfg.Reason -ceq 'host-refused') 'expected host-refused on unreadable settings'
        $envFake.ThrowOnRead = $false

        $envFake.FileContents[$cfgPath] = '{"sessions":{"enabled":true,"profiles":{"codex-pq":{}}}}'
        $script:probeMode = 'host-disabled'
        $rStubOff = $client.ProbeReadinessAsync('codex-pq', $cfgPath).GetAwaiter().GetResult()
        Assert-That (-not $rStubOff.Ok -and $rStubOff.Reason -ceq 'host-disabled') 'expected host-disabled from refusal'

        $script:probeMode = 'list-disabled-data'
        $rDataOff = $client.ProbeReadinessAsync('codex-pq', $cfgPath).GetAwaiter().GetResult()
        Assert-That (-not $rDataOff.Ok -and $rDataOff.Reason -ceq 'host-disabled') 'expected host-disabled from data.enabled=false'

        $script:probeMode = 'host-refused'
        $rRefused = $client.ProbeReadinessAsync('codex-pq', $cfgPath).GetAwaiter().GetResult()
        Assert-That (-not $rRefused.Ok -and $rRefused.Reason -ceq 'permission') 'expected permission reason'

        $script:probeMode = 'compact-fallback'
        $rFallbackOk = $client.ProbeReadinessAsync('codex-pq', $cfgPath).GetAwaiter().GetResult()
        Assert-That ($rFallbackOk.Ok -and $rFallbackOk.HostRunning -and $rFallbackOk.Reason -ceq '') 'expected ready after compact->commands fallback'
        Assert-That (@($runner.Calls | Where-Object { ($_.Arguments -join ' ') -ceq 'commands --json' }).Count -eq 1) 'must fall back to commands --json on exit 10'
    }

    Run-Case '5. Secret redaction scrubs env secrets, Bearer, sk-, AIza, ghp_, and api_key=' {
        $raw = 'Bearer tok_live_123 sk-abcdef123456 AIzaSyABCDEFGHIJKL ghp_1234567890abcd api_key=my_kv_secret custom=my-custom-secret-999'
        $redacted = [PQShell.Modern.Terminal.FileDoSessionHostClient]::RedactSecrets($raw, [string[]]@('my-custom-secret-999'))
        foreach ($leak in @('tok_live_123', 'sk-abcdef123456', 'AIzaSyABCDEFGHIJKL', 'ghp_1234567890abcd', 'my_kv_secret', 'my-custom-secret-999')) {
            Assert-That (-not $redacted.Contains($leak)) "Secret leaked after RedactSecrets: $leak in $redacted"
        }

        $envFake = [PQShell.Modern.Terminal.HostTests.FakeFileDoEnvironment]::new()
        $exe = 'C:\tools\filedo.exe'
        $envFake.ExistingFiles.Add($exe) | Out-Null
        $envFake.EnvVars['PQSHELL_FILEDO_EXE'] = $exe
        $secretVal = 'top-secret-env-value-42'
        $runner = [PQShell.Modern.Terminal.HostTests.FakeFileDoProcessRunner]::new()
        $runner.Handler = {
            param($req)
            return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(
                10,
                '{"status":"refused","verdict":"Refused","exitCode":10,"reason":"memory-floor","message":"low mem top-secret-env-value-42 sk-xyz1234567890","data":{"memoryFloor":{"status":"below-floor","availableMB":512,"totalMB":16384,"minFreeMemoryMB":4096,"reason":"floor hit top-secret-env-value-42 api_key=kv999"}}}'
            )
        }
        $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $runner, $envFake)
        $startReq = [PQShell.Modern.Terminal.FileDoSessionStartRequest]::new()
        $startReq.Profile = 'codex-pq'
        $secEnv = [Collections.Generic.Dictionary[string, string]]::new()
        $secEnv['API_KEY'] = $secretVal
        $startReq.EnvironmentVariables = $secEnv
        $res = $client.StartSessionAsync($startReq).GetAwaiter().GetResult()
        Assert-That (-not $res.Ok -and $res.Status -ceq 'memory-floor') 'expected memory-floor failure'
        Assert-That (-not $res.Error.Contains($secretVal) -and -not $res.Error.Contains('kv999')) "secret leaked in start error: $($res.Error)"
        Assert-That (-not $res.MemoryFloor.Reason.Contains($secretVal) -and -not $res.MemoryFloor.Reason.Contains('kv999')) "secret leaked in memoryFloor.Reason: $($res.MemoryFloor.Reason)"
        Assert-That ($res.MemoryFloor.AvailableMb -eq 512 -and $res.MemoryFloor.TotalMb -eq 16384 -and $res.MemoryFloor.MinFreeMemoryMb -eq 4096) 'memoryFloor numbers mismatch'
    }

    Run-Case '6. All 7 session CLI verbs incl. slot-full and memory-floor unknown' {
        $envFake = [PQShell.Modern.Terminal.HostTests.FakeFileDoEnvironment]::new()
        $exe = 'C:\tools\filedo.exe'
        $envFake.ExistingFiles.Add($exe) | Out-Null
        $envFake.EnvVars['PQSHELL_FILEDO_EXE'] = $exe

        $script:startMode = 'ok'
        $runner = [PQShell.Modern.Terminal.HostTests.FakeFileDoProcessRunner]::new()
        $runner.Handler = {
            param($req)
            $sub = $req.Arguments[1]
            switch ($sub) {
                'list' {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"hostRunning":true,"hostPid":4242,"sessions":[{"id":"sess-1","state":"working","profile":"codex-pq","model":"gpt-6.2-sol","title":"Task 1","cwd":"C:\\repo","logPath":"C:\\logs\\s1.log","startedBy":"pq","pid":777}]}}')
                }
                'status' {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"session":{"id":"sess-9","state":"waiting_input","profile":"codex-pq","exitCode":0},"providerSessionId":"thr-77","messages":[{"deliveryMode":"steer","sender":"owner","senderRole":"owner","text":"hi"}]}}')
                }
                'start' {
                    if ($script:startMode -ceq 'slot-full') {
                        return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"summary":"slot codex is full","data":{"status":"slot-full","slotFull":{"fullSlots":[{"name":"codex","limit":2,"used":2}]}}}')
                    }
                    if ($script:startMode -ceq 'mem-unknown') {
                        return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(10, '{"status":"refused","verdict":"Refused","exitCode":10,"reason":"memory-floor","data":{"memoryFloor":{"status":"unknown","minFreeMemoryMB":4096}}}')
                    }
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"status":"started","session":{"id":"sess-9","state":"working","profile":"codex-pq","model":"gpt-6.2-sol","logPath":"C:\\logs\\s9.log","startedBy":"pq-w1"}}}')
                }
                'output' {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"id":"sess-9","data":"chunk\n","offset":12,"nextOffset":18,"totalSize":18,"eof":true,"done":false,"state":"working","logPath":"C:\\logs\\s9.log"}}')
                }
                'message' {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"id":"sess-9","state":"working","record":{"deliveryMode":"steer","sender":"owner","senderRole":"owner"}}}')
                }
                'interrupt' {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"id":"sess-9","supported":true,"state":"waiting_input"}}')
                }
                'stop' {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"session":{"id":"sess-9","state":"ended","exitCode":0,"stopReason":"graceful"}}}')
                }
                default {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(10, '{"status":"error","message":"unexpected"}')
                }
            }
        }

        $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $runner, $envFake)

        $startReq = [PQShell.Modern.Terminal.FileDoSessionStartRequest]::new()
        $startReq.Profile = 'codex-pq'
        $startReq.WorkingDirectory = 'C:\repo'
        $startReq.Prompt = 'do work'
        $startReq.Title = 'CANONR-1457'
        $startReq.Model = 'gpt-6.2-sol'
        $reqEnv = [Collections.Generic.Dictionary[string, string]]::new()
        $reqEnv['MY_KEY'] = 'val1'
        $startReq.EnvironmentVariables = $reqEnv
        $startReq.Slots = [string[]]@('codex')
        $startReq.Wait = '5s'
        $startReq.Sender = 'pq-w1'
        $rStart = $client.StartSessionAsync($startReq).GetAwaiter().GetResult()
        Assert-That ($rStart.Ok -and $rStart.Status -ceq 'started' -and $rStart.Session.Id -ceq 'sess-9' -and $rStart.Session.LogPath -ceq 'C:\logs\s9.log') 'Start failed'

        $rList = $client.ListSessionsAsync($false).GetAwaiter().GetResult()
        Assert-That ($rList.Ok -and $rList.HostRunning -and $rList.HostPid -eq 4242 -and $rList.Sessions.Count -eq 1 -and $rList.Sessions[0].StartedBy -ceq 'pq' -and $rList.Sessions[0].ProcessId -eq 777) 'List failed'
        $rListAll = $client.ListSessionsAsync($true).GetAwaiter().GetResult()
        Assert-That $rListAll.Ok 'List --all failed'

        $rStatus = $client.GetStatusAsync('sess-9').GetAwaiter().GetResult()
        Assert-That ($rStatus.Ok -and $rStatus.ProviderSessionId -ceq 'thr-77' -and $rStatus.Messages.Count -eq 1 -and $rStatus.Messages[0].DeliveryMode -ceq 'steer') 'Status failed'

        $rOut = $client.ReadOutputAsync('sess-9', 12, 4096, '2s').GetAwaiter().GetResult()
        Assert-That ($rOut.Ok -and $rOut.Text -ceq "chunk`n" -and $rOut.Offset -eq 12 -and $rOut.NextOffset -eq 18 -and $rOut.Eof) 'Output failed'

        $rMsg = $client.SendMessageAsync('sess-9', 'wrap up', 'owner').GetAwaiter().GetResult()
        Assert-That ($rMsg.Ok -and $rMsg.DeliveryMode -ceq 'steer' -and $rMsg.State -ceq 'working') 'Message failed'

        $rInt = $client.InterruptAsync('sess-9').GetAwaiter().GetResult()
        Assert-That ($rInt.Ok -and $rInt.Supported -and $rInt.State -ceq 'waiting_input') 'Interrupt failed'

        $rStop = $client.StopSessionAsync('sess-9', '5s').GetAwaiter().GetResult()
        Assert-That ($rStop.Ok -and $rStop.Session.State -ceq 'ended' -and $rStop.Session.ExitCode -eq 0 -and $rStop.Session.StopReason -ceq 'graceful') 'Stop failed'

        $script:startMode = 'slot-full'
        $rFull = $client.StartSessionAsync($startReq).GetAwaiter().GetResult()
        Assert-That (-not $rFull.Ok -and $rFull.Status -ceq 'slot-full' -and $rFull.SlotFull.FullSlots.Count -eq 1 -and $rFull.SlotFull.FullSlots[0].Name -ceq 'codex') 'slot-full failed'

        $script:startMode = 'mem-unknown'
        $rMemUnk = $client.StartSessionAsync($startReq).GetAwaiter().GetResult()
        Assert-That (-not $rMemUnk.Ok -and $rMemUnk.Status -ceq 'memory-floor' -and $rMemUnk.MemoryFloor.Status -ceq 'unknown' -and $null -eq $rMemUnk.MemoryFloor.AvailableMb -and $rMemUnk.MemoryFloor.MinFreeMemoryMb -eq 4096) 'memory-floor unknown failed'

        Assert-That (($runner.Calls[0].Arguments -join '|') -ceq 'session|start|--profile|codex-pq|--cwd|C:\repo|--prompt|do work|--title|CANONR-1457|--model|gpt-6.2-sol|--env|MY_KEY=val1|--slot|codex|--wait|5s|--sender|pq-w1|--json') "unexpected start args: $($runner.Calls[0].Arguments -join '|')"
        Assert-That (($runner.Calls[1].Arguments -join '|') -ceq 'session|list|--json') 'unexpected list args'
        Assert-That (($runner.Calls[2].Arguments -join '|') -ceq 'session|list|--all|--json') 'unexpected list --all args'
        Assert-That (($runner.Calls[3].Arguments -join '|') -ceq 'session|status|sess-9|--json') 'unexpected status args'
        Assert-That (($runner.Calls[4].Arguments -join '|') -ceq 'session|output|sess-9|--offset|12|--max-bytes|4096|--follow|2s|--json') 'unexpected output args'
        Assert-That (($runner.Calls[5].Arguments -join '|') -ceq 'session|message|sess-9|--text|wrap up|--sender|owner|--json') 'unexpected message args'
        Assert-That (($runner.Calls[6].Arguments -join '|') -ceq 'session|interrupt|sess-9|--json') 'unexpected interrupt args'
        Assert-That (($runner.Calls[7].Arguments -join '|') -ceq 'session|stop|sess-9|--grace|5s|--json') 'unexpected stop args'
    }

    Run-Case '7. FileDoSessionHost attach, start, monotonic offset replay, Cyrillic UTF-8, single Exited event' {
        $envFake = [PQShell.Modern.Terminal.HostTests.FakeFileDoEnvironment]::new()
        $exe = 'C:\tools\filedo.exe'
        $envFake.ExistingFiles.Add($exe) | Out-Null
        $envFake.EnvVars['PQSHELL_FILEDO_EXE'] = $exe

        $script:pollStep = 0
        $runner = [PQShell.Modern.Terminal.HostTests.FakeFileDoProcessRunner]::new()
        $runner.Handler = {
            param($req)
            $sub = $req.Arguments[1]
            if ($sub -ceq 'start') {
                return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"status":"started","session":{"id":"new-1","state":"working","profile":"gemini-pq","model":"gemini-4","logPath":"C:\\logs\\new-1.log","startedBy":"owner","pid":333}}}')
            }
            if ($sub -ceq 'output') {
                $script:pollStep++
                if ($script:pollStep -eq 1) {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"id":"att-1","data":"Привіт ","offset":0,"nextOffset":13,"totalSize":13,"eof":false,"done":false,"state":"working","logPath":"C:\\logs\\att-1.log"}}')
                }
                if ($script:pollStep -eq 2) {
                    return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"id":"att-1","data":"світе!","offset":13,"nextOffset":24,"totalSize":24,"eof":true,"done":true,"state":"ended","logPath":"C:\\logs\\att-1.log"}}')
                }
                return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"id":"att-1","data":"","offset":24,"nextOffset":24,"totalSize":24,"eof":true,"done":true,"state":"ended","logPath":"C:\\logs\\att-1.log"}}')
            }
            if ($sub -ceq 'status') {
                return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"session":{"id":"att-1","state":"ended","exitCode":7,"stopReason":"done","logPath":"C:\\logs\\att-1.log"}}}')
            }
            return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(10, '{"status":"error","message":"unexpected"}')
        }
        $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $runner, $envFake)

        # Attach mode (must NOT call session start)
        $rec = [PQShell.Modern.Terminal.FileDoSessionRecord]::new()
        $rec.Id = 'att-1'
        $rec.Profile = 'codex-pq'
        $rec.Model = 'gpt-6.2-sol'
        $rec.StartedBy = 'pq'
        $rec.State = 'working'
        $attachOpts = [PQShell.Modern.Terminal.FileDoSessionHostOptions]::new()
        $attachOpts.ExistingSession = $rec
        $attachOpts.EnableBackgroundPolling = $false
        $attachHost = [PQShell.Modern.Terminal.FileDoSessionHost]::new($client, $attachOpts)

        $chunks = [Collections.Generic.List[string]]::new()
        $exitCodes = [Collections.Generic.List[int]]::new()
        $attachHost.add_OutputReceived({ param($s, $b) $chunks.Add([Text.Encoding]::UTF8.GetString($b)) })
        $attachHost.add_Exited({ param($s, $c) $exitCodes.Add($c) })

        $conOpts = [PQShell.Modern.Terminal.ConPtyStartOptions]::new()
        $conOpts.CommandLine = 'filedo session (codex-pq)'
        $attachHost.Start($conOpts)
        Assert-That ($runner.CountVerb('start') -eq 0) 'attach mode must not call session start'
        Assert-That ($attachHost.OutputOffset -eq 0) 'attach mode must start at offset 0'

        $b1 = $attachHost.PollOutputOnceAsync().GetAwaiter().GetResult()
        Assert-That ($b1 -gt 0 -and $attachHost.OutputOffset -eq 13) "expected offset 13 after first poll, got $($attachHost.OutputOffset)"
        $b2 = $attachHost.PollOutputOnceAsync().GetAwaiter().GetResult()
        Assert-That ($b2 -gt 0 -and $attachHost.OutputOffset -eq 24) "expected offset 24 after second poll, got $($attachHost.OutputOffset)"
        $null = $attachHost.PollOutputOnceAsync().GetAwaiter().GetResult()

        $combined = [string]::Join('', $chunks)
        Assert-That ($combined -ceq 'Привіт світе!') "Cyrillic replay mismatch: $combined"
        Assert-That ($exitCodes.Count -eq 1 -and $exitCodes[0] -eq 7 -and $attachHost.StopReason -ceq 'done') "expected single Exited(7), got count=$($exitCodes.Count)"
        $attachHost.Dispose()

        # Start mode
        $startOpts = [PQShell.Modern.Terminal.FileDoSessionHostOptions]::new()
        $startOpts.StartRequest = [PQShell.Modern.Terminal.FileDoSessionStartRequest]::new()
        $startOpts.StartRequest.Profile = 'gemini-pq'
        $startOpts.EnableBackgroundPolling = $false
        $startHost = [PQShell.Modern.Terminal.FileDoSessionHost]::new($client, $startOpts)
        $startHost.Start($conOpts)
        Assert-That ($runner.CountVerb('start') -eq 1 -and $startHost.HostSessionId -ceq 'new-1' -and $startHost.ProcessId -eq 333 -and $startHost.Model -ceq 'gemini-4') 'start mode did not populate metadata'
        $startHost.Dispose()
    }

    Run-Case '8. FileDoSessionHost input routing, interrupt, delivery feedback, isolated stop' {
        $envFake = [PQShell.Modern.Terminal.HostTests.FakeFileDoEnvironment]::new()
        $exe = 'C:\tools\filedo.exe'
        $envFake.ExistingFiles.Add($exe) | Out-Null
        $envFake.EnvVars['PQSHELL_FILEDO_EXE'] = $exe

        $runner = [PQShell.Modern.Terminal.HostTests.FakeFileDoProcessRunner]::new()
        $runner.Handler = {
            param($req)
            $sub = $req.Arguments[1]
            $sid = $req.Arguments[2]
            if ($sub -ceq 'interrupt') {
                return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, "{`"status`":`"done`",`"exitCode`":0,`"data`":{`"id`":`"$sid`",`"supported`":true,`"state`":`"waiting_input`"}}")
            }
            if ($sub -ceq 'message') {
                return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, "{`"status`":`"done`",`"exitCode`":0,`"data`":{`"id`":`"$sid`",`"state`":`"working`",`"record`":{`"deliveryMode`":`"queued`",`"sender`":`"owner`"}}}")
            }
            if ($sub -ceq 'stop') {
                return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, "{`"status`":`"done`",`"exitCode`":0,`"data`":{`"session`":{`"id`":`"$sid`",`"state`":`"ended`",`"exitCode`":0,`"stopReason`":`"stopped`"}}}")
            }
            return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(10, '{"status":"error","message":"unexpected"}')
        }
        $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $runner, $envFake)

        $optsA = [PQShell.Modern.Terminal.FileDoSessionHostOptions]::new()
        $optsA.ExistingSessionId = 'sess-A'
        $optsA.EnableBackgroundPolling = $false
        $optsB = [PQShell.Modern.Terminal.FileDoSessionHostOptions]::new()
        $optsB.ExistingSessionId = 'sess-B'
        $optsB.EnableBackgroundPolling = $false
        $hostA = [PQShell.Modern.Terminal.FileDoSessionHost]::new($client, $optsA)
        $hostB = [PQShell.Modern.Terminal.FileDoSessionHost]::new($client, $optsB)

        $deliveries = [Collections.Generic.List[PQShell.Modern.Terminal.FileDoMessageDeliveryFeedback]]::new()
        $hostA.add_MessageDelivered({ param($s, $fb) $deliveries.Add($fb) })

        $conOpts = [PQShell.Modern.Terminal.ConPtyStartOptions]::new()
        $conOpts.CommandLine = 'filedo session (codex-pq)'
        $hostA.Start($conOpts)
        $hostB.Start($conOpts)

        $hostA.WriteInput("`u{0003}")
        $hostA.SendCtrlC()
        Assert-That ($runner.CountVerbForSession('interrupt', 'sess-A') -eq 2) 'expected 2 interrupts for sess-A'
        Assert-That ($runner.CountVerbForSession('interrupt', 'sess-B') -eq 0) 'sess-B must not be interrupted'

        $hostA.WriteInput("`r`n")
        Assert-That ($runner.CountVerb('message') -eq 0) 'empty newline must not send a message'

        $hostA.WriteInput("continue`r`n")
        Assert-That ($runner.CountVerbForSession('message', 'sess-A') -eq 1) 'expected 1 message for sess-A'
        Assert-That ($deliveries.Count -eq 1 -and $deliveries[0].Ok -and $deliveries[0].DeliveryMode -ceq 'queued' -and $deliveries[0].Text -ceq 'continue') 'delivery feedback mismatch'

        $stopped = $hostA.StopGracefullyAsync([TimeSpan]::FromSeconds(3)).GetAwaiter().GetResult()
        Assert-That ($stopped -and -not $hostA.IsRunning -and $hostB.IsRunning) 'StopGracefullyAsync must end only sess-A'
        Assert-That ($runner.CountVerbForSession('stop', 'sess-A') -eq 1 -and $runner.CountVerbForSession('stop', 'sess-B') -eq 0) 'stop must target only sess-A'

        $hostA.Dispose()
        $hostB.Dispose()
    }

    Run-Case '9. FileDoSessionHost.Dispose detaches only without calling stop or interrupt' {
        $envFake = [PQShell.Modern.Terminal.HostTests.FakeFileDoEnvironment]::new()
        $exe = 'C:\tools\filedo.exe'
        $envFake.ExistingFiles.Add($exe) | Out-Null
        $envFake.EnvVars['PQSHELL_FILEDO_EXE'] = $exe

        $runner = [PQShell.Modern.Terminal.HostTests.FakeFileDoProcessRunner]::new()
        $runner.Handler = {
            param($req)
            return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"id":"keep-alive","data":"","offset":0,"nextOffset":0,"totalSize":0,"eof":true,"done":false,"state":"working"}}')
        }
        $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $runner, $envFake)
        $opts = [PQShell.Modern.Terminal.FileDoSessionHostOptions]::new()
        $opts.ExistingSessionId = 'keep-alive'
        $opts.EnableBackgroundPolling = $true
        $opts.PollInterval = [TimeSpan]::FromMilliseconds(40)
        $h = [PQShell.Modern.Terminal.FileDoSessionHost]::new($client, $opts)

        $conOpts = [PQShell.Modern.Terminal.ConPtyStartOptions]::new()
        $conOpts.CommandLine = 'filedo session (codex-pq)'
        $h.Start($conOpts)
        Assert-That ($h.DetachOnDispose -and $h.IsHostBacked) 'DetachOnDispose must be true'
        $h.Dispose()

        Assert-That ($runner.CountVerb('stop') -eq 0) 'Dispose must never call session stop'
        Assert-That ($runner.CountVerb('interrupt') -eq 0) 'Dispose must never call session interrupt'
    }

    Run-Case '10. TerminalSession & TerminalSessionManager coexistence and detach-on-dispose' {
        $envFake = [PQShell.Modern.Terminal.HostTests.FakeFileDoEnvironment]::new()
        $exe = 'C:\tools\filedo.exe'
        $envFake.ExistingFiles.Add($exe) | Out-Null
        $envFake.EnvVars['PQSHELL_FILEDO_EXE'] = $exe

        $runner = [PQShell.Modern.Terminal.HostTests.FakeFileDoProcessRunner]::new()
        $runner.Handler = {
            param($req)
            $sub = $req.Arguments[1]
            if ($sub -ceq 'output') {
                return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(0, '{"status":"done","exitCode":0,"data":{"id":"host-1","data":"ok","offset":0,"nextOffset":2,"totalSize":2,"eof":true,"done":false,"state":"working"}}')
            }
            return [PQShell.Modern.Terminal.FileDoSessionProcessResult]::new(10, '{"status":"error","message":"unexpected"}')
        }
        $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $runner, $envFake)

        $localHosts = [Collections.Generic.List[PQShell.Modern.Terminal.HostTests.FakeLocalConPtyHost]]::new()
        $localFactory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $lh = [PQShell.Modern.Terminal.HostTests.FakeLocalConPtyHost]::new()
            $localHosts.Add($lh)
            return $lh
        }
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($localFactory)

        $localReq = [PQShell.Modern.Terminal.TerminalSessionStartRequest]::new()
        $localReq.SessionId = 'tab-local'
        $localReq.ProjectKey = 'canon'
        $localReq.SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Shell
        $localReq.Title = 'Local Shell'
        $localReq.Command = 'pwsh.exe'
        $localSession = $mgr.CreateAndStartSession($localReq)

        $hostRec = [PQShell.Modern.Terminal.FileDoSessionRecord]::new()
        $hostRec.Id = 'host-1'
        $hostRec.Profile = 'codex-pq'
        $hostRec.Model = 'gpt-6.2-sol'
        $hostRec.LogPath = 'C:\logs\host-1.log'
        $hostRec.StartedBy = 'pq'
        $hostRec.State = 'working'

        $hostReq = [PQShell.Modern.Terminal.TerminalSessionStartRequest]::new()
        $hostReq.SessionId = 'tab-host'
        $hostReq.ProjectKey = 'canon'
        $hostReq.SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Worker
        $hostReq.Title = 'Host Worker'
        $hostReq.IsHostBacked = $true
        $hostReq.Profile = 'codex-pq'
        $hostReq.HostFactory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $o = [PQShell.Modern.Terminal.FileDoSessionHostOptions]::new()
            $o.ExistingSession = $hostRec
            $o.EnableBackgroundPolling = $false
            return [PQShell.Modern.Terminal.FileDoSessionHost]::new($client, $o)
        }
        $hostSession = $mgr.CreateAndStartSession($hostReq)

        Assert-That (-not $localSession.IsHostBacked -and $hostSession.IsHostBacked) 'IsHostBacked mismatch'
        Assert-That ($null -ne $hostSession.ManagedHost -and $hostSession.ManagedHost.HostSessionId -ceq 'host-1') 'ManagedHost mismatch'

        $hostSession.UpdateTitle('Renamed Worker')
        $meta = $hostSession.GetSnapshot().Metadata
        Assert-That ($meta.Title -ceq 'Renamed Worker' -and $meta.IsHostBacked -and $meta.HostSessionId -ceq 'host-1' -and $meta.Profile -ceq 'codex-pq' -and $meta.Model -ceq 'gpt-6.2-sol' -and $meta.LogPath -ceq 'C:\logs\host-1.log' -and $meta.StartedBy -ceq 'pq') 'WithTitle dropped host metadata'

        $found = $null
        Assert-That ($mgr.TryGetSessionByHostId('host-1', [ref]$found) -and $found.SessionId -ceq 'tab-host') 'TryGetSessionByHostId failed'
        Assert-That ($mgr.GetHostBackedSessions().Count -eq 1) 'GetHostBackedSessions count mismatch'

        $refusedLocal = $false
        try { $null = $mgr.DetachSession('tab-local') } catch [InvalidOperationException] { $refusedLocal = $true }
        Assert-That $refusedLocal 'DetachSession must refuse a live local session'

        Assert-That ($mgr.DetachSession('tab-host')) 'DetachSession must detach host-backed session'
        Assert-That ($mgr.Count -eq 1 -and $runner.CountVerb('stop') -eq 0) 'DetachSession must not call session stop'

        # Re-add second host-backed session and verify manager.Dispose() terminates local only
        $hostRec2 = [PQShell.Modern.Terminal.FileDoSessionRecord]::new()
        $hostRec2.Id = 'host-2'
        $hostRec2.Profile = 'gemini-pq'
        $hostRec2.State = 'working'
        $hostReq2 = [PQShell.Modern.Terminal.TerminalSessionStartRequest]::new()
        $hostReq2.SessionId = 'tab-host-2'
        $hostReq2.IsHostBacked = $true
        $hostReq2.HostFactory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $o = [PQShell.Modern.Terminal.FileDoSessionHostOptions]::new()
            $o.ExistingSession = $hostRec2
            $o.EnableBackgroundPolling = $false
            return [PQShell.Modern.Terminal.FileDoSessionHost]::new($client, $o)
        }
        $null = $mgr.CreateAndStartSession($hostReq2)

        $mgr.Dispose()
        Assert-That ($localHosts.Count -eq 1 -and $localHosts[0].TerminateCount -eq 1) 'manager.Dispose must terminate local ConPTY host'
        Assert-That ($runner.CountVerb('stop') -eq 0) 'manager.Dispose must NOT call session stop on FileDO host-backed sessions'
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host ("pqshell-filedo-session-host: {0} case(s), {1} passed, {2} failed" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
