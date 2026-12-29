#requires -Version 7.0
<#
.SYNOPSIS
    Isolated end-to-end fast suite verifying PQShell FileDO sessions (CANONR-1436 checks 1-4,
    full Session Deck feature parity, deck cleanup audit, and shared-state-dir isolation)
    without replacing or restarting the owner's live filedo.exe (CANONR-1460).
.DESCRIPTION
    Compiles pure-.NET Terminal core + minimal RemoteBridge files in memory via a single
    .NET 10 Add-Type call with -DPQSHELL_TERMINAL_CORE_ONLY and runs the REAL
    FileDoSessionHostClient over an in-memory stateful FakeFileDoHostServer
    (IFileDoSessionProcessRunner) and FakeFileDoEnvironment (IFileDoSessionEnvironment).
    Zero subprocesses, zero real filedo.exe calls, zero touches to FILEDO_STATE_DIR,
    zero listening network ports.
    Cases:
      1  Deck cleanup audit (static ownership map across modern/**/*.cs)
      2  CANONR-1436 Check 1: pq console pass -> Session Deck tab, live output stream,
         message from PQShell and RemoteBridge phone companion, plus interrupt
      3  CANONR-1436 Check 2: close PQShell (TerminalDeckRuntime.Dispose) and reopen
         reattaches still-running host session with prior, during-close, and new output intact
      4  CANONR-1436 Check 3: isolated stop ends only target host session while sibling host
         session and local ConPTY Shell/Build keep running; Detach leaves host running
      5  CANONR-1436 Check 4: PQSHELL_FILEDO_DISABLE=1, FILEDO_CLI_DISABLE=1 (with primary
         override=0), and host-off refusal fall back cleanly to local ConPTY
      6  Full Session Deck 9-feature parity on BOTH host-backed and local ConPTY sessions:
         scrollback search, plain/raw-ANSI log export, 2-pane split, tear-off/redock,
         dictate-to-draft voice reply bar, waiting-input badges/alerts/chime/focus,
         link detection/routing, external pop-out, and safe-close
      7  Zero-touch live host isolation and shared-state-dir default check
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modernRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern'
$terminalRoot = Join-Path $modernRoot 'Terminal'
$bridgeRoot = Join-Path $modernRoot 'RemoteBridge'
$uiRoot = Join-Path $modernRoot 'Ui'

$run = 0; $passed = 0; $failed = 0

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name .. "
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

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-filedo-sessions-e2e-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

$helperSource = @'
#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.RemoteBridge;
using PQShell.Modern.Terminal;

namespace PQShell.Modern.Terminal.E2eTests
{
    public sealed class FakeClock
    {
        private DateTimeOffset _now = new DateTimeOffset(2026, 12, 29, 10, 0, 0, TimeSpan.Zero);
        public DateTimeOffset Now => _now;
        public void Advance(TimeSpan delta) => _now = _now + delta;
    }

    public sealed class FakeFileDoEnvironment : IFileDoSessionEnvironment
    {
        public Dictionary<string, string?> EnvVars { get; } = new Dictionary<string, string?>(StringComparer.OrdinalIgnoreCase);
        public HashSet<string> ExistingFiles { get; } = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        public Dictionary<string, string> FileContents { get; } = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        public List<string> PathDirs { get; } = new List<string>();

        public string? GetEnvironmentVariable(string name)
        {
            return EnvVars.TryGetValue(name, out string? value) ? value : null;
        }

        public bool FileExists(string path)
        {
            if (string.IsNullOrWhiteSpace(path)) return false;
            return ExistingFiles.Contains(path) || FileContents.ContainsKey(path);
        }

        public string GetFullPath(string path) => Path.GetFullPath(path);

        public string ReadAllTextUtf8(string path)
        {
            if (FileContents.TryGetValue(path, out string? content)) return content;
            throw new FileNotFoundException("Fake file not found", path);
        }

        public IReadOnlyList<string> GetPathDirectories() => PathDirs;
    }

    public sealed class FakeHostMessage
    {
        public string Text { get; set; } = string.Empty;
        public string Sender { get; set; } = string.Empty;
        public string DeliveryMode { get; set; } = "stdin-turn";
        public string Timestamp { get; set; } = string.Empty;
    }

    public sealed class FakeHostSession
    {
        public string Id { get; set; } = string.Empty;
        public string State { get; set; } = "working";
        public string Profile { get; set; } = string.Empty;
        public string Model { get; set; } = string.Empty;
        public string Title { get; set; } = string.Empty;
        public string WorkingDirectory { get; set; } = string.Empty;
        public string StartedBy { get; set; } = string.Empty;
        public string LogPath { get; set; } = string.Empty;
        public int ProcessId { get; set; }
        public int? ExitCode { get; set; }
        public string StopReason { get; set; } = string.Empty;
        public byte[] OutputBytes { get; set; } = Array.Empty<byte>();
        public List<long> OutputOffsets { get; } = new List<long>();
        public List<FakeHostMessage> Messages { get; } = new List<FakeHostMessage>();
        public int InterruptCount { get; set; }
        public int StopCount { get; set; }
    }

    public sealed class FakeFileDoHostServer : IFileDoSessionProcessRunner
    {
        private readonly object _lock = new object();
        private int _nextSeq = 1;
        private int _nextPid = 71000;

        public bool HostDisabled { get; set; }
        public bool HostRunning { get; set; } = true;
        public int HostPid { get; set; } = 7701;
        public List<FileDoSessionProcessRequest> Calls { get; } = new List<FileDoSessionProcessRequest>();
        public List<string> StoppedIds { get; } = new List<string>();
        public Dictionary<string, FakeHostSession> Sessions { get; } = new Dictionary<string, FakeHostSession>(StringComparer.Ordinal);

        public FakeHostSession RegisterSession(
            string id,
            string state,
            string profile,
            string model,
            string title,
            string cwd,
            string startedBy,
            string initialOutput = "")
        {
            lock (_lock)
            {
                var session = new FakeHostSession
                {
                    Id = id,
                    State = state,
                    Profile = profile,
                    Model = model,
                    Title = title,
                    WorkingDirectory = cwd,
                    StartedBy = startedBy,
                    LogPath = @"C:\fake-host-logs\" + id + ".log",
                    ProcessId = _nextPid++,
                    OutputBytes = initialOutput.Length > 0 ? Encoding.UTF8.GetBytes(initialOutput) : Array.Empty<byte>()
                };
                Sessions[id] = session;
                return session;
            }
        }

        public void AppendOutput(string id, string text)
        {
            lock (_lock)
            {
                FakeHostSession s = Sessions[id];
                byte[] extra = Encoding.UTF8.GetBytes(text);
                byte[] merged = new byte[s.OutputBytes.Length + extra.Length];
                Buffer.BlockCopy(s.OutputBytes, 0, merged, 0, s.OutputBytes.Length);
                Buffer.BlockCopy(extra, 0, merged, s.OutputBytes.Length, extra.Length);
                s.OutputBytes = merged;
            }
        }

        public void SetState(string id, string state, int? exitCode = null, string stopReason = "")
        {
            lock (_lock)
            {
                FakeHostSession s = Sessions[id];
                s.State = state;
                s.ExitCode = exitCode;
                s.StopReason = stopReason;
            }
        }

        public int CountVerb(string verb)
        {
            lock (_lock)
            {
                return Calls.Count(c => c.Arguments.Count >= 2 && c.Arguments[0] == "session" && c.Arguments[1] == verb);
            }
        }

        public Task<FileDoSessionProcessResult> RunAsync(
            FileDoSessionProcessRequest request,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            lock (_lock)
            {
                Calls.Add(request);
                IReadOnlyList<string> args = request.Arguments;
                if (args.Count >= 2 && args[0] == "commands" && args[1] == "--compact")
                {
                    var payload = new
                    {
                        status = "done",
                        exitCode = 0,
                        families = new[]
                        {
                            new
                            {
                                name = "session",
                                operations = new[]
                                {
                                    new { name = "session list" },
                                    new { name = "session status" },
                                    new { name = "session start" },
                                    new { name = "session output" },
                                    new { name = "session message" },
                                    new { name = "session interrupt" },
                                    new { name = "session stop" }
                                }
                            }
                        }
                    };
                    return Task.FromResult(new FileDoSessionProcessResult(0, JsonSerializer.Serialize(payload)));
                }

                if (args.Count >= 2 && args[0] == "session")
                {
                    string verb = args[1];
                    switch (verb)
                    {
                        case "list": return Task.FromResult(HandleList(args));
                        case "status": return Task.FromResult(HandleStatus(args));
                        case "start": return Task.FromResult(HandleStart(args));
                        case "output": return Task.FromResult(HandleOutput(args));
                        case "message": return Task.FromResult(HandleMessage(args));
                        case "interrupt": return Task.FromResult(HandleInterrupt(args));
                        case "stop": return Task.FromResult(HandleStop(args));
                    }
                }

                var err = new { status = "error", exitCode = 10, reason = "unknown-command", message = string.Join(" ", args) };
                return Task.FromResult(new FileDoSessionProcessResult(10, JsonSerializer.Serialize(err)));
            }
        }

        private FileDoSessionProcessResult HandleList(IReadOnlyList<string> args)
        {
            if (HostDisabled)
            {
                var refused = new { status = "error", verdict = "Refused", exitCode = 10, reason = "disabled", message = "session host disabled" };
                return new FileDoSessionProcessResult(10, JsonSerializer.Serialize(refused));
            }

            bool includeAll = args.Any(a => string.Equals(a, "--all", StringComparison.Ordinal));
            var list = Sessions.Values
                .Where(s => includeAll || !IsTerminalState(s.State))
                .Select(ToDto)
                .ToList();
            var ok = new
            {
                status = "done",
                exitCode = 0,
                data = new
                {
                    enabled = true,
                    hostRunning = HostRunning,
                    hostPid = HostPid,
                    sessions = list
                }
            };
            return new FileDoSessionProcessResult(0, JsonSerializer.Serialize(ok));
        }

        private FileDoSessionProcessResult HandleStatus(IReadOnlyList<string> args)
        {
            string id = args.Count >= 3 ? args[2] : string.Empty;
            if (!Sessions.TryGetValue(id, out FakeHostSession? s))
            {
                var missing = new { status = "error", exitCode = 1, reason = "not-found", message = "session not found" };
                return new FileDoSessionProcessResult(1, JsonSerializer.Serialize(missing));
            }

            var ok = new
            {
                status = "done",
                exitCode = 0,
                data = new
                {
                    session = ToDto(s),
                    messages = s.Messages.Select(m => new
                    {
                        deliveryMode = m.DeliveryMode,
                        sender = m.Sender,
                        senderRole = m.Sender,
                        text = m.Text,
                        timestamp = m.Timestamp
                    }).ToList()
                }
            };
            return new FileDoSessionProcessResult(0, JsonSerializer.Serialize(ok));
        }

        private FileDoSessionProcessResult HandleStart(IReadOnlyList<string> args)
        {
            if (HostDisabled)
            {
                var refused = new { status = "error", verdict = "Refused", exitCode = 10, reason = "disabled", message = "session host disabled" };
                return new FileDoSessionProcessResult(10, JsonSerializer.Serialize(refused));
            }

            string profile = GetOptionValue(args, "--profile");
            string cwd = GetOptionValue(args, "--cwd");
            string title = GetOptionValue(args, "--title");
            string model = GetOptionValue(args, "--model");
            string sender = GetOptionValue(args, "--sender");
            string id = "fd-e2e-" + (_nextSeq++);
            string effectiveTitle = title.Length > 0 ? title : id;
            var session = new FakeHostSession
            {
                Id = id,
                State = "working",
                Profile = profile,
                Model = model,
                Title = effectiveTitle,
                WorkingDirectory = cwd,
                StartedBy = sender.Length > 0 ? sender : "pqshell",
                LogPath = @"C:\fake-host-logs\" + id + ".log",
                ProcessId = _nextPid++,
                OutputBytes = Encoding.UTF8.GetBytes("Started " + effectiveTitle + "\r\n")
            };
            Sessions[id] = session;

            var ok = new
            {
                status = "done",
                exitCode = 0,
                data = new
                {
                    status = "started",
                    session = ToDto(session)
                }
            };
            return new FileDoSessionProcessResult(0, JsonSerializer.Serialize(ok));
        }

        private FileDoSessionProcessResult HandleOutput(IReadOnlyList<string> args)
        {
            string id = args.Count >= 3 ? args[2] : string.Empty;
            if (!Sessions.TryGetValue(id, out FakeHostSession? s))
            {
                var missing = new { status = "error", exitCode = 1, reason = "not-found", message = "session not found" };
                return new FileDoSessionProcessResult(1, JsonSerializer.Serialize(missing));
            }

            long offset = 0;
            string offRaw = GetOptionValue(args, "--offset");
            if (offRaw.Length > 0) long.TryParse(offRaw, NumberStyles.Integer, CultureInfo.InvariantCulture, out offset);
            int maxBytes = 65536;
            string maxRaw = GetOptionValue(args, "--max-bytes");
            if (maxRaw.Length > 0) int.TryParse(maxRaw, NumberStyles.Integer, CultureInfo.InvariantCulture, out maxBytes);
            if (maxBytes <= 0) maxBytes = 65536;

            s.OutputOffsets.Add(offset);
            long clamped = Math.Clamp(offset, 0L, s.OutputBytes.LongLength);
            int count = (int)Math.Min(maxBytes, s.OutputBytes.LongLength - clamped);
            string text = count > 0 ? Encoding.UTF8.GetString(s.OutputBytes, (int)clamped, count) : string.Empty;
            long nextOffset = clamped + count;
            bool eof = nextOffset >= s.OutputBytes.LongLength;
            bool done = IsTerminalState(s.State);

            var ok = new
            {
                status = "done",
                exitCode = 0,
                data = new
                {
                    id = s.Id,
                    data = text,
                    offset = clamped,
                    nextOffset,
                    totalSize = s.OutputBytes.LongLength,
                    eof,
                    done,
                    state = s.State,
                    logPath = s.LogPath
                }
            };
            return new FileDoSessionProcessResult(0, JsonSerializer.Serialize(ok));
        }

        private FileDoSessionProcessResult HandleMessage(IReadOnlyList<string> args)
        {
            string id = args.Count >= 3 ? args[2] : string.Empty;
            if (!Sessions.TryGetValue(id, out FakeHostSession? s))
            {
                var missing = new { status = "error", exitCode = 1, reason = "not-found", message = "session not found" };
                return new FileDoSessionProcessResult(1, JsonSerializer.Serialize(missing));
            }

            string text = GetOptionValue(args, "--text");
            string sender = GetOptionValue(args, "--sender");
            string ts = DateTimeOffset.UtcNow.ToString("O", CultureInfo.InvariantCulture);
            s.Messages.Add(new FakeHostMessage
            {
                Text = text,
                Sender = sender,
                DeliveryMode = "stdin-turn",
                Timestamp = ts
            });

            var ok = new
            {
                status = "done",
                exitCode = 0,
                data = new
                {
                    id = s.Id,
                    state = s.State,
                    deliveryMode = "stdin-turn",
                    record = new
                    {
                        deliveryMode = "stdin-turn",
                        sender,
                        senderRole = sender,
                        text,
                        timestamp = ts
                    }
                }
            };
            return new FileDoSessionProcessResult(0, JsonSerializer.Serialize(ok));
        }

        private FileDoSessionProcessResult HandleInterrupt(IReadOnlyList<string> args)
        {
            string id = args.Count >= 3 ? args[2] : string.Empty;
            if (!Sessions.TryGetValue(id, out FakeHostSession? s))
            {
                var missing = new { status = "error", exitCode = 1, reason = "not-found", message = "session not found" };
                return new FileDoSessionProcessResult(1, JsonSerializer.Serialize(missing));
            }

            s.InterruptCount++;
            var ok = new
            {
                status = "done",
                exitCode = 0,
                data = new
                {
                    id = s.Id,
                    supported = true,
                    state = s.State
                }
            };
            return new FileDoSessionProcessResult(0, JsonSerializer.Serialize(ok));
        }

        private FileDoSessionProcessResult HandleStop(IReadOnlyList<string> args)
        {
            string id = args.Count >= 3 ? args[2] : string.Empty;
            if (!Sessions.TryGetValue(id, out FakeHostSession? s))
            {
                var missing = new { status = "error", exitCode = 1, reason = "not-found", message = "session not found" };
                return new FileDoSessionProcessResult(1, JsonSerializer.Serialize(missing));
            }

            s.StopCount++;
            StoppedIds.Add(id);
            s.State = "ended";
            s.ExitCode = 0;
            s.StopReason = "stopped";
            var ok = new
            {
                status = "done",
                exitCode = 0,
                data = new
                {
                    session = ToDto(s)
                }
            };
            return new FileDoSessionProcessResult(0, JsonSerializer.Serialize(ok));
        }

        private static bool IsTerminalState(string state)
        {
            return string.Equals(state, "ended", StringComparison.OrdinalIgnoreCase)
                || string.Equals(state, "failed", StringComparison.OrdinalIgnoreCase);
        }

        private static string GetOptionValue(IReadOnlyList<string> args, string flag)
        {
            for (int i = 0; i < args.Count - 1; i++)
            {
                if (string.Equals(args[i], flag, StringComparison.Ordinal))
                {
                    return args[i + 1] ?? string.Empty;
                }
            }
            return string.Empty;
        }

        private static object ToDto(FakeHostSession s)
        {
            return new
            {
                id = s.Id,
                state = s.State,
                profile = s.Profile,
                model = s.Model,
                title = s.Title,
                cwd = s.WorkingDirectory,
                startedBy = s.StartedBy,
                logPath = s.LogPath,
                pid = s.ProcessId,
                exitCode = s.ExitCode,
                stopReason = s.StopReason
            };
        }
    }

    public sealed class FakeLocalConPtyHost : IConPtyHost
    {
        private static int _nextPid = 81000;
        public int ProcessId { get; private set; }
        public bool IsRunning { get; private set; }
        public int? ExitCode { get; private set; }
        public int Columns { get; private set; } = 120;
        public int Rows { get; private set; } = 30;
        public int CtrlCCount { get; private set; }
        public int TerminateCount { get; private set; }
        public List<string> WrittenTexts { get; } = new List<string>();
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

        public void EmitUtf8(string text) => OutputReceived?.Invoke(this, Encoding.UTF8.GetBytes(text));

        public void WriteInput(byte[] data)
        {
            if (data != null && data.Length > 0)
            {
                WrittenTexts.Add(Encoding.UTF8.GetString(data));
            }
        }

        public void WriteInput(string text)
        {
            if (!string.IsNullOrEmpty(text))
            {
                WrittenTexts.Add(text);
            }
        }

        public void Resize(int columns, int rows)
        {
            Columns = columns;
            Rows = rows;
        }

        public void SendCtrlC()
        {
            CtrlCCount++;
            if (IsRunning)
            {
                SimulateExit(0);
            }
        }

        public Task<bool> WaitForExitAsync(TimeSpan timeout, CancellationToken cancellationToken = default)
            => Task.FromResult(!IsRunning);

        public Task<bool> StopGracefullyAsync(TimeSpan gracefulTimeout, bool forceOnTimeout = false, CancellationToken cancellationToken = default)
        {
            SendCtrlC();
            return Task.FromResult(!IsRunning);
        }

        public void Terminate(uint exitCode = 1)
        {
            TerminateCount++;
            if (IsRunning)
            {
                SimulateExit(unchecked((int)exitCode));
            }
        }

        public void SimulateExit(int exitCode)
        {
            IsRunning = false;
            ExitCode = exitCode;
            Exited?.Invoke(this, exitCode);
        }

        public void Dispose()
        {
            Disposed = true;
            IsRunning = false;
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

    public sealed class FakeChimePlayer : ISessionAlertChimePlayer
    {
        public int PlayCount { get; private set; }
        public void PlayWaitingInputChime() => PlayCount++;
    }

    public sealed class FakeAlertSink : ISessionAlertNotificationSink
    {
        public List<SessionAttentionAlert> Alerts { get; } = new List<SessionAttentionAlert>();
        public List<Action> ActivateCallbacks { get; } = new List<Action>();

        public IDisposable? ShowWaitingInputAlert(SessionAttentionAlert alert, Action onActivate)
        {
            Alerts.Add(alert);
            ActivateCallbacks.Add(onActivate);
            return null;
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

    public sealed class FakeVoiceProvider : IVoiceInputProvider
    {
        public string ProviderId => "fake-e2e-voice";
        public string DisplayName => "Fake E2E Voice";
        public bool IsAvailable { get; set; }
        public string NextText { get; set; } = "voice draft\nline";

        public event EventHandler<bool>? AvailabilityChanged;
        public event EventHandler<VoiceDictationStatusEventArgs>? StatusChanged;

        public Task<VoiceDictationResult> CaptureOnceAsync(VoiceDictationRequest request, CancellationToken cancellationToken = default)
        {
            _ = request;
            StatusChanged?.Invoke(this, new VoiceDictationStatusEventArgs(VoiceInputState.Listening));
            return Task.FromResult(VoiceDictationResult.FromText(NextText));
        }

        public void CancelActiveCapture() { }

        public void SetAvailable(bool available)
        {
            IsAvailable = available;
            AvailabilityChanged?.Invoke(this, available);
        }
    }

    public sealed class FakeExternalResolver : IExternalExecutableResolver
    {
        public Dictionary<string, string> Map { get; } = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        public string? ResolveExecutable(string executableName) => Map.TryGetValue(executableName, out string? path) ? path : null;
    }

    public sealed class FakeExternalStarter : IExternalProcessStarter
    {
        public List<ProcessStartInfo> Started { get; } = new List<ProcessStartInfo>();
        public int Start(ProcessStartInfo startInfo)
        {
            Started.Add(startInfo);
            return 90000 + Started.Count;
        }
    }

    public sealed class FakeReferenceRouter : ITerminalReferenceRouter
    {
        public List<TerminalReferenceMatch> Routed { get; } = new List<TerminalReferenceMatch>();
        public TerminalReferenceRouteResult Route(TerminalReferenceMatch reference, TerminalReferenceContext? context = null)
        {
            Routed.Add(reference);
            return TerminalReferenceRouteResult.Success("fake-e2e-router", reference.Target, "routed-e2e");
        }
    }

    public sealed class E2eBridgeHooks : IRemoteHighRiskHooks, IRemoteSessionLabHooks
    {
        private readonly SessionSkillRemoteHookAdapter _adapter;

        public E2eBridgeHooks(SessionSkillRemoteHookAdapter adapter)
        {
            _adapter = adapter ?? throw new ArgumentNullException(nameof(adapter));
        }

        public Task<RemoteHookExecutionResult> ForceKillWorkerAsync(string workerId, RemoteDoubleConfirmation? doubleConfirmation, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.ForceKillWorkerAsync(workerId, doubleConfirmation, ct);

        public Task<RemoteHookExecutionResult> LaunchSessionAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => _adapter.LaunchSessionAsync(projectKey, args, ct);

        public Task<RemoteHookExecutionResult> RunBuildAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.RunBuildAsync(projectKey, args, ct);

        public Task<RemoteHookExecutionResult> WakeStageAsync(string stageName, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.WakeStageAsync(stageName, ct);

        public Task<RemoteHookExecutionResult> SleepStageAsync(string stageName, CancellationToken ct = default)
            => NullRemoteHighRiskHooks.Instance.SleepStageAsync(stageName, ct);

        public Task<RemoteHookExecutionResult> RunScriptPresetAsync(string presetName, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => _adapter.RunScriptPresetAsync(presetName, args, ct);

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
            => NullRemoteSessionLabHooks.Instance.ListLabAsync(args, ct);

        public Task<RemoteHookExecutionResult> SetLabHoldAsync(string target, bool holdOn, string note, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => NullRemoteSessionLabHooks.Instance.SetLabHoldAsync(target, holdOn, note, args, ct);

        public bool RequiresDoubleConfirmation(string skillName, IReadOnlyDictionary<string, string> args)
            => _adapter.RequiresDoubleConfirmation(skillName, args);

        public static Func<TerminalSessionStartRequest, CancellationToken, Task<TerminalSession>> CreateSessionLauncherDelegate(TerminalDeckRuntime runtime)
        {
            return async (req, ct) =>
            {
                TerminalSessionLaunchResult res = await runtime.LaunchSessionAsync(req, ct).ConfigureAwait(false);
                return res.Session;
            };
        }
    }
}
'@

function New-E2eEnv([string]$ExePath = 'C:\fake-bin\filedo.exe') {
    $envFake = [PQShell.Modern.Terminal.E2eTests.FakeFileDoEnvironment]::new()
    $envFake.ExistingFiles.Add($ExePath) | Out-Null
    $envFake.EnvVars['PQSHELL_FILEDO_EXE'] = $ExePath
    return $envFake
}

function Invoke-LocalDispatch($Bridge, [string]$Verb, [hashtable]$ArgsMap = @{}) {
    $dict = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($k in $ArgsMap.Keys) { $dict[$k] = [string]$ArgsMap[$k] }
    return $Bridge.Dispatcher.DispatchLocalAsync($Verb, $dict, [Environment]::ProcessId, $null, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
}

function New-E2eDispatcher($Runtime, $Hub, $Mirror, [string]$PortfolioRoot) {
    $cfgStore = [PQShell.Modern.RemoteBridge.RemoteBridgeConfigStore]::new($PortfolioRoot)
    $replay = [PQShell.Modern.RemoteBridge.RemoteReplayRingStore]::new($PortfolioRoot)
    $audit = [PQShell.Modern.RemoteBridge.RemoteAuditLogStore]::new($PortfolioRoot)
    $consent = [PQShell.Modern.RemoteBridge.RemoteConsentQueue]::new()
    $hookOpts = [PQShell.Modern.RemoteBridge.SessionSkillRemoteHookOptions]::new()
    $hookOpts.PortfolioRoot = $PortfolioRoot
    $hookOpts.SessionLauncherAsync = [PQShell.Modern.Terminal.E2eTests.E2eBridgeHooks]::CreateSessionLauncherDelegate($Runtime)
    $adapter = [PQShell.Modern.RemoteBridge.SessionSkillRemoteHookAdapter]::new($Runtime.SessionManager, $Mirror, $Hub, $null, $hookOpts)
    $hooks = [PQShell.Modern.Terminal.E2eTests.E2eBridgeHooks]::new($adapter)
    $dispatcher = [PQShell.Modern.RemoteBridge.RemoteCommandDispatcher]::new($cfgStore, $replay, $audit, $consent, $null, $null, $Mirror, $hooks, $null, $hooks)
    return [pscustomobject]@{
        Adapter    = $adapter
        Dispatcher = $dispatcher
        Consent    = $consent
    }
}

$savedDisable = $env:PQSHELL_FILEDO_DISABLE
$env:PQSHELL_FILEDO_DISABLE = '1'
$suiteTimer = [Diagnostics.Stopwatch]::StartNew()

try {
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $repoRoot -ScratchDir $scratch
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $repoRoot
    . (Join-Path $PSScriptRoot '_pqshell-exchangekitcore-ref.ps1')
    $ekcSupport = Get-PqExchangeKitCoreTestSupport -RepoRoot $repoRoot

    $coreFiles = @(
        'ConPtyNative.cs',
        'ConPtyProcess.cs',
        'FileDoSessionHostClient.cs',
        'FileDoSessionHost.cs',
        'FileDoSessionSyncCoordinator.cs',
        'TerminalSession.cs',
        'TerminalSessionManager.cs',
        'TerminalCell.cs',
        'TerminalScreenBuffer.cs',
        'VtAnsiParser.cs',
        'TerminalLogExporter.cs',
        'TerminalThemePalette.cs',
        'TerminalViewportControl.cs',
        'TerminalSearchBar.cs',
        'SplitPaneHost.cs',
        'FloatingTabWindow.cs',
        'SessionDeckControl.cs',
        'SessionDeckWindow.cs',
        'SessionStateDetector.cs',
        'SessionAlertService.cs',
        'SafeCloseSessionDialog.cs',
        'ITerminalReferenceRouter.cs',
        'TerminalLinkDetector.cs',
        'ExternalTerminalLauncher.cs',
        'TerminalVoiceReplyBar.cs',
        'TerminalSurfaceHostAdapter.cs',
        'WorkerDeckLaunchPolicy.cs',
        'TerminalDeckModule.cs'
    )

    $compileDir = Join-Path $scratch 'cs'
    $null = [IO.Directory]::CreateDirectory($compileDir)
    $utf8 = [Text.UTF8Encoding]::new($false)
    $compilePaths = [Collections.Generic.List[string]]::new()
    $compilePaths.Add($feSupport.BridgeSourcePath)

    foreach ($name in $coreFiles) {
        $src = Join-Path $terminalRoot $name
        Assert-That (Test-Path -LiteralPath $src -PathType Leaf) "Missing Terminal file: $name"
        $dst = Join-Path $compileDir $name
        [IO.File]::WriteAllText($dst, "#define PQSHELL_TERMINAL_CORE_ONLY`n#nullable enable`n" + [IO.File]::ReadAllText($src), $utf8)
        $compilePaths.Add($dst)
    }

    $extraRels = @(
        'State\ModernUiState.cs',
        'Surfaces\IRichSurfaceHost.cs',
        'Data\PortfolioModels.cs',
        'Data\PqCheckout.cs',
        'Data\IPortfolioDataService.cs',
        'Observatory\ObservatoryModels.cs',
        'Observatory\TranscriptFileLocator.cs',
        'Observatory\StructuredTranscriptParser.cs',
        'Observatory\WorkerStallDetector.cs',
        'Observatory\WorkerObservatoryCoordinator.cs',
        'InboxQuiz\InboxQuizModels.cs',
        'InboxQuiz\InboxQuizSpecParser.cs',
        'InboxQuiz\InboxQuizScanner.cs',
        'InboxQuiz\InboxQuizSpecWriter.cs',
        'InboxQuiz\InboxQuizDecisionService.cs',
        'Health\HealthHubModels.cs',
        'Health\NightlyStateReader.cs',
        'Health\DailyWatchFeedReader.cs',
        'Workbench\TicketWorkbenchDocument.cs',
        'Workbench\TicketAttachmentService.cs',
        'Workbench\TicketTimelineService.cs',
        'RemoteBridge\RemoteBridgeModels.cs',
        'RemoteBridge\RemoteCommandCatalog.cs',
        'RemoteBridge\RemotePermissionEvaluator.cs',
        'RemoteBridge\RemoteReplayRingStore.cs',
        'RemoteBridge\RemoteAuditLogStore.cs',
        'RemoteBridge\RemoteTlsCertificateManager.cs',
        'RemoteBridge\RemotePairingService.cs',
        'RemoteBridge\RemoteRequestAuthenticator.cs',
        'RemoteBridge\RemoteConsentQueue.cs',
        'RemoteBridge\RemoteDriveFallbackAdapter.cs',
        'RemoteBridge\RemoteTriageAndReaderService.cs',
        'RemoteBridge\RemoteStreamHub.cs',
        'RemoteBridge\RemoteStreamAdapters.cs',
        'RemoteBridge\RemoteSessionLabHooks.cs',
        'RemoteBridge\RemoteBridgeServer.cs',
        'RemoteBridge\RemoteCommandDispatcher.cs',
        'RemoteBridge\SessionSkillRemoteHookAdapter.cs'
    )
    foreach ($rel in $extraRels) {
        $src = Join-Path $modernRoot $rel
        Assert-That (Test-Path -LiteralPath $src -PathType Leaf) "Missing source file: $rel"
        $dst = Join-Path $compileDir ([IO.Path]::GetFileName($rel))
        [IO.File]::WriteAllText($dst, "#nullable enable`n" + [IO.File]::ReadAllText($src), $utf8)
        $compilePaths.Add($dst)
    }

    $helperPath = Join-Path $scratch 'E2eTestHelpers.cs'
    [IO.File]::WriteAllText($helperPath, $helperSource, $utf8)
    $compilePaths.Add($helperPath)

    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    $refDlls = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')) + @($feSupport.AssemblyPath, $atomicSupport.AssemblyPath, [System.Security.Cryptography.ProtectedData].Assembly.Location) + $ekcSupport.ExtraRefs
    $null = Add-Type -Path $compilePaths.ToArray() -ReferencedAssemblies $refDlls -CompilerOptions @(
        '/define:PQSHELL_TERMINAL_CORE_ONLY',
        '/nullable:enable',
        '/warnaserror:CS0108,CS0162,CS0164,CS0168,CS0219,CS0414,CS0649,CS1998'
    )

    Run-Case '1. Deck cleanup audit: single session owner, ConPTY fallback-only, clean host wiring' {
        $csFiles = @(Get-ChildItem -LiteralPath $modernRoot -Filter '*.cs' -Recurse -File)
        $newSessionHits = [Collections.Generic.List[string]]::new()
        $conPtyNewHits = [Collections.Generic.List[string]]::new()
        $redundantHits = [Collections.Generic.List[string]]::new()
        $uiCreateHits = [Collections.Generic.List[string]]::new()

        foreach ($file in $csFiles) {
            $rel = [IO.Path]::GetRelativePath($modernRoot, $file.FullName).Replace('\', '/')
            $code = Remove-CsComments ([IO.File]::ReadAllText($file.FullName))
            if ($code.Contains('new TerminalSession(')) { $newSessionHits.Add($rel) }
            if ($code.Contains('new ConPtyProcess(')) { $conPtyNewHits.Add($rel) }
            if ($code -match '\bISessionHostAdapter\b|\bSessionRegistry\b') { $redundantHits.Add($rel) }
            if ($rel.StartsWith('Ui/') -and $code.Contains('CreateAndStartSession(')) { $uiCreateHits.Add($rel) }
        }

        Assert-That (($newSessionHits.Count -eq 1) -and ($newSessionHits[0] -ceq 'Terminal/TerminalSessionManager.cs')) "Expected sole new TerminalSession( site in TerminalSessionManager.cs, got: $($newSessionHits -join ', ')"
        $sortedConPty = @($conPtyNewHits | Sort-Object)
        Assert-That (($sortedConPty -join '|') -ceq 'Terminal/TerminalSession.cs|Terminal/TerminalSessionManager.cs') "Expected ConPtyProcess construction only in TerminalSession.cs & TerminalSessionManager.cs, got: $($sortedConPty -join ', ')"
        Assert-That ($redundantHits.Count -eq 0) "Redundant ISessionHostAdapter/SessionRegistry found in modern/: $($redundantHits -join ', ')"
        Assert-That ($uiCreateHits.Count -eq 0) "Direct CreateAndStartSession found in Ui/: $($uiCreateHits -join ', ')"

        $shellText = [IO.File]::ReadAllText((Join-Path $uiRoot 'ModernShellWindow.cs'))
        Assert-That (([regex]::Matches($shellText, 'LaunchDeckSession\(startReq\)')).Count -eq 4) 'ModernShellWindow must route all 4 desktop Agent entry points through LaunchDeckSession'
        Assert-That ($shellText.Contains('OnMainWindowClosing') -and $shellText.Contains('DetachHostSessionsForWindowClose(') -and $shellText.Contains('SessionLauncherAsync')) 'ModernShellWindow missing close-detach or SessionLauncherAsync wiring'

        $hookText = [IO.File]::ReadAllText((Join-Path $bridgeRoot 'SessionSkillRemoteHookAdapter.cs'))
        Assert-That ($hookText.Contains('SessionLauncherAsync') -and $hookText.Contains('TerminalSessionType.Shell') -and $hookText.Contains('TerminalSessionType.Build')) 'SessionSkillRemoteHookAdapter must delegate Agent/Worker while keeping Shell/Build local'

        $rxNet = [regex]::new('System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bSocket\b|\bNetworkStream\b')
        $rxWpf = [regex]::new('System\.Windows|PresentationFramework|PresentationCore|WindowsBase')
        $rxBadPath = [regex]::new('C:\\Users\\|P:\\WEB\\|PQShell\\filedo-state')
        foreach ($hostFile in @('FileDoSessionHostClient.cs', 'FileDoSessionHost.cs', 'FileDoSessionSyncCoordinator.cs')) {
            $code = Remove-CsComments ([IO.File]::ReadAllText((Join-Path $terminalRoot $hostFile)))
            Assert-That (-not $rxNet.IsMatch($code)) "Forbidden network API in $hostFile"
            Assert-That (-not $rxWpf.IsMatch($code)) "Forbidden WPF reference in $hostFile"
            Assert-That ($code -notmatch '\bunsafe\b' -and $code -notmatch '\[\s*DllImport\s*\(') "Forbidden unsafe/DllImport in $hostFile"
            Assert-That (-not $rxBadPath.IsMatch($code)) "Forbidden hardcoded path in $hostFile"
        }
    }

    Run-Case '2. CANONR-1436 Check 1: pq pass appears in Deck, streams live output, takes PQShell & RemoteBridge messages and interrupt' {
        $pfRoot = Join-Path $scratch 'case2'
        $null = [IO.Directory]::CreateDirectory($pfRoot)
        $clock = [PQShell.Modern.Terminal.E2eTests.FakeClock]::new()
        $envFake = New-E2eEnv
        $server = [PQShell.Modern.Terminal.E2eTests.FakeFileDoHostServer]::new()
        $pass = $server.RegisterSession('pq-pass-101', 'working', 'codex-pq', 'gpt-test', 'PQ Pass CANONR-1460', 'C:\work\repo-alpha', 'pq-r1', "Booting pq pass`r`n")

        $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $server, $envFake)
        $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
        $syncOpts.EnableHostBackgroundPolling = $false
        $syncOpts.ProjectKeyResolver = [Func[string, string]]{ param($cwd) if ($cwd -like '*\repo-alpha') { return 'alpha' } return $null }
        $launchOpts = [PQShell.Modern.Terminal.FileDoHostLaunchOptions]::new()
        $launchOpts.EnableHostBackgroundPolling = $false

        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new()
        $rt = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr, $null, $null, $null, $null, $null, $null, $null, [Func[DateTimeOffset]]{ $clock.Now }, $null, $client, $syncOpts, $false, $launchOpts)
        $hub = [PQShell.Modern.RemoteBridge.RemoteStreamHub]::new(128, [Func[DateTimeOffset]]{ $clock.Now })
        $mirror = [PQShell.Modern.RemoteBridge.TerminalMirrorStreamAdapter]::new($hub, [TimeSpan]::Zero)
        $mirrorSub = $rt.AttachRemoteMirror($mirror)
        $streamSub = $hub.Subscribe('phone-e2e', [string[]]@('terminal'))
        $bridge = New-E2eDispatcher $rt $hub $mirror $pfRoot
        try {
            $syncRes = $rt.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($syncRes.Ok -and $syncRes.AttachedCount -eq 1 -and $rt.DeckController.TabCount -eq 1) 'Expected pq pass synced into Session Deck'

            $binding = $rt.DeckController.GetBinding('pq-pass-101')
            Assert-That ($binding.IsHostBacked -and $binding.HostBadgeCue -ceq 'HOST:codex-pq') "Unexpected host badge cue: $($binding.HostBadgeCue)"
            Assert-That ($binding.Session.Metadata.SessionType -eq [PQShell.Modern.Terminal.TerminalSessionType]::Worker) 'pq pass must classify as Worker'
            Assert-That ($binding.Session.Metadata.ProjectKey -ceq 'alpha') "Expected projectKey alpha, got $($binding.Session.Metadata.ProjectKey)"

            $listRes = Invoke-LocalDispatch $bridge 'sessions list' @{}
            Assert-That ($listRes.Outcome -eq [PQShell.Modern.RemoteBridge.RemoteOutcome]::Done) "sessions list failed: $($listRes.Reason)"
            $listJson = $listRes.Data | ConvertFrom-Json
            Assert-That ($listJson.count -eq 1 -and $listJson.sessions[0].id -ceq 'pq-pass-101' -and $listJson.sessions[0].hostBacked -eq $true -and $listJson.sessions[0].profile -ceq 'codex-pq') 'RemoteBridge sessions list missing host-backed pq pass'

            $server.AppendOutput('pq-pass-101', "Live stream Привіт`r`n")
            $hostObj = [PQShell.Modern.Terminal.IFileDoManagedHost]$binding.Session.ManagedHost
            $null = $hostObj.PollOutputOnceAsync().GetAwaiter().GetResult()
            Assert-That ($binding.ScreenBuffer.GetAllPlainText().Contains('Live stream Привіт')) 'Live output missing in Deck ScreenBuffer'

            $sawDelta = $false
            $frame = $null
            while ($streamSub.Reader.TryRead([ref]$frame)) {
                if ($frame.Type -ceq 'event' -and $frame.Event.EventType -ceq 'terminal.output' -and $frame.Event.DataJson.Contains('Live stream')) {
                    $sawDelta = $true
                }
            }
            Assert-That $sawDelta 'Live output did not reach RemoteStreamHub'

            $attachRes = Invoke-LocalDispatch $bridge 'session attach' @{ session = 'pq-pass-101' }
            Assert-That ($attachRes.Outcome -eq [PQShell.Modern.RemoteBridge.RemoteOutcome]::Done -and $attachRes.Data.Contains('Live stream')) 'RemoteBridge session attach missing live output'

            # Message from PQShell via VoiceReplyController -> real FileDoSessionHostClient -> FakeFileDoHostServer
            $rt.DeckController.ActivateTab('pq-pass-101')
            $rt.VoiceReplyController.PromptText = 'message from pqshell'
            Assert-That ($rt.VoiceReplyController.SubmitPrompt()) 'VoiceReplyController.SubmitPrompt failed'
            Assert-That ($pass.Messages.Count -eq 1 -and $pass.Messages[0].Text -ceq 'message from pqshell' -and $pass.Messages[0].Sender -ceq 'owner') 'PQShell message did not reach FileDO host with sender=owner'
            Assert-That ($rt.VoiceReplyController.DeliveryFeedbackText -ceq 'Delivered (stdin-turn)') "Unexpected delivery feedback: $($rt.VoiceReplyController.DeliveryFeedbackText)"

            # Message from phone companion via RemoteCommandDispatcher
            $inRes = Invoke-LocalDispatch $bridge 'session input' @{ session = 'pq-pass-101'; text = 'reply from phone' }
            $inJson = $inRes.Data | ConvertFrom-Json
            Assert-That ($inRes.Outcome -eq [PQShell.Modern.RemoteBridge.RemoteOutcome]::Done -and $inJson.hostBacked -eq $true -and $inJson.deliveryMode -ceq 'stdin-turn') "RemoteBridge session input failed: $($inRes.Reason)"
            Assert-That ($pass.Messages.Count -eq 2 -and $pass.Messages[1].Text -ceq 'reply from phone' -and $pass.Messages[1].Sender -ceq 'remote') 'Phone message did not reach FileDO host with sender=remote'

            # Interrupt from phone companion
            $intRes = Invoke-LocalDispatch $bridge 'session stop' @{ session = 'pq-pass-101'; mode = 'interrupt' }
            Assert-That ($intRes.Outcome -eq [PQShell.Modern.RemoteBridge.RemoteOutcome]::Done -and $pass.InterruptCount -eq 1 -and $pass.StopCount -eq 0) 'Interrupt must call session interrupt without stopping'
        }
        finally {
            $bridge.Adapter.Dispose()
            $bridge.Consent.Dispose()
            $mirrorSub.Dispose()
            $mirror.Dispose()
            $rt.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '3. CANONR-1436 Check 2: close and reopen PQShell reattaches running host sessions with prior, closed, and new output' {
        $clock = [PQShell.Modern.Terminal.E2eTests.FakeClock]::new()
        $envFake = New-E2eEnv
        $server = [PQShell.Modern.Terminal.E2eTests.FakeFileDoHostServer]::new()
        $esc = [string][char]0x1B
        $pqPass = $server.RegisterSession('pq-pass-101', 'working', 'codex-pq', 'gpt-test', 'PQ Pass', 'C:\work\repo-alpha', 'pq-r1', "$esc[32mBefore close Привіт$esc[0m`r`n")
        $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $server, $envFake)
        $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
        $syncOpts.EnableHostBackgroundPolling = $false
        $launchOpts = [PQShell.Modern.Terminal.FileDoHostLaunchOptions]::new()
        $launchOpts.EnableHostBackgroundPolling = $false
        $coord = [PQShell.Modern.Terminal.SafeCloseSessionCoordinator]::new()
        $presenter = [PQShell.Modern.Terminal.E2eTests.FakeClosePresenter]::new()

        $launchedAgentId = ''
        $mgr1 = [PQShell.Modern.Terminal.TerminalSessionManager]::new()
        $rt1 = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr1, $null, $null, $null, $null, $null, $null, $null, [Func[DateTimeOffset]]{ $clock.Now }, $null, $client, $syncOpts, $false, $launchOpts)
        try {
            $null = $rt1.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            $agentReq = [PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                ProjectKey = 'alpha'; SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Agent; Title = 'E2E Agent'; Command = 'agent'
            }
            $agentLaunch = $rt1.LaunchSession($agentReq)
            Assert-That ($agentLaunch.UsedFileDoHost -and $agentLaunch.Session.IsHostBacked) 'Agent launch must run in FileDO host'
            $launchedAgentId = $agentLaunch.HostSessionId
            Assert-That ($rt1.DeckController.TabCount -eq 2) 'Expected 2 host tabs before close'

            $winClose = $coord.GuardCloseDeckWindowAsync($rt1.DeckController, $presenter).GetAwaiter().GetResult()
            Assert-That ((-not $winClose.RequiresPrompt) -and $winClose.AllowCloseUi -and $winClose.DetachedCount -eq 2 -and $presenter.Requests.Count -eq 0) 'Host-only deck close must detach silently with zero prompts'
        }
        finally {
            $rt1.Dispose()
            $mgr1.Dispose()
        }

        Assert-That ($server.CountVerb('stop') -eq 0 -and $server.StoppedIds.Count -eq 0) 'Closing PQShell must never call filedo session stop'
        $server.AppendOutput('pq-pass-101', "While closed marker-42`r`n")
        $server.AppendOutput($launchedAgentId, "Agent closed marker-77`r`n")

        $mgr2 = [PQShell.Modern.Terminal.TerminalSessionManager]::new()
        $rt2 = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr2, $null, $null, $null, $null, $null, $null, $null, [Func[DateTimeOffset]]{ $clock.Now }, $null, $client, $syncOpts, $false, $launchOpts)
        try {
            $re1 = $rt2.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            $re2 = $rt2.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($re1.Ok -and $re1.AttachedCount -eq 2 -and $re2.AttachedCount -eq 0 -and $rt2.DeckController.TabCount -eq 2) 'Reopen must reattach both sessions once without duplicates'
            Assert-That ($pqPass.OutputOffsets[0] -eq 0) 'Reattach must replay from byte offset 0'

            $bPass = $rt2.DeckController.GetBinding('pq-pass-101')
            $text1 = $bPass.ScreenBuffer.GetAllPlainText()
            Assert-That ($text1.Contains('Before close Привіт') -and $text1.Contains('While closed marker-42')) 'Reattached buffer missing prior or during-close output'

            $bAgent = $rt2.DeckController.GetBinding($launchedAgentId)
            Assert-That ($bAgent.ScreenBuffer.GetAllPlainText().Contains('Agent closed marker-77')) 'Reattached launched agent missing output'

            $server.AppendOutput('pq-pass-101', "After reopen marker-99`r`n")
            $null = ([PQShell.Modern.Terminal.IFileDoManagedHost]$bPass.Session.ManagedHost).PollOutputOnceAsync().GetAwaiter().GetResult()
            Assert-That ($bPass.ScreenBuffer.GetAllPlainText().Contains('After reopen marker-99')) 'Reattached session did not continue streaming new output'
        }
        finally {
            $rt2.Dispose()
            $mgr2.Dispose()
        }
    }

    Run-Case '4. CANONR-1436 Check 3: isolated Stop ends only target host session; sibling host & local ConPTY continue' {
        $localHosts = [Collections.Generic.List[PQShell.Modern.Terminal.E2eTests.FakeLocalConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.E2eTests.FakeLocalConPtyHost]::new()
            $localHosts.Add($h)
            return $h
        }
        $envFake = New-E2eEnv
        $server = [PQShell.Modern.Terminal.E2eTests.FakeFileDoHostServer]::new()
        $null = $server.RegisterSession('pq-pass-101', 'working', 'codex-pq', 'gpt-test', 'PQ Pass', 'C:\work\alpha', 'pq-r1', "pass output`r`n")
        $sibling = $server.RegisterSession('agent-202', 'working', 'claude', 'sonnet', 'Sibling Agent', 'C:\work\alpha', 'owner', "sibling output`r`n")

        $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $server, $envFake)
        $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
        $syncOpts.EnableHostBackgroundPolling = $false
        $launchOpts = [PQShell.Modern.Terminal.FileDoHostLaunchOptions]::new()
        $launchOpts.EnableHostBackgroundPolling = $false
        $coord = [PQShell.Modern.Terminal.SafeCloseSessionCoordinator]::new()
        $presenter = [PQShell.Modern.Terminal.E2eTests.FakeClosePresenter]::new()

        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $rt = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr, $null, $null, $null, $null, $null, $null, $null, $null, $null, $client, $syncOpts, $false, $launchOpts)
        try {
            $null = $rt.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            $sh = $rt.LaunchSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId = 'local-sh'; ProjectKey = 'alpha'; SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Shell; Title = 'Local Shell'; Command = 'pwsh'
            }).Session
            $bld = $rt.LaunchSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId = 'local-bld'; ProjectKey = 'alpha'; SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Build; Title = 'Local Build'; Command = 'dotnet build'
            }).Session

            $presenter.NextAction = [PQShell.Modern.Terminal.SafeCloseAction]::StopHostSession
            $stopRes = $coord.GuardCloseTabAsync($rt.DeckController, 'pq-pass-101', $presenter).GetAwaiter().GetResult()
            Assert-That ($stopRes.AllowCloseUi -and $stopRes.StoppedGracefullyCount -eq 1) 'StopHostSession must succeed for target session'
            Assert-That (($server.StoppedIds -join ',') -ceq 'pq-pass-101') "Expected only pq-pass-101 stopped, got: $($server.StoppedIds -join ',')"
            Assert-That ($sibling.StopCount -eq 0 -and $sibling.State -ceq 'working' -and $mgr.GetSession('agent-202').IsAlive) 'Sibling host session must continue running'
            Assert-That ($sh.IsAlive -and $bld.IsAlive -and $localHosts[0].TerminateCount -eq 0 -and $localHosts[1].TerminateCount -eq 0 -and $localHosts[0].CtrlCCount -eq 0 -and $localHosts[1].CtrlCCount -eq 0) 'Local ConPTY Shell/Build must continue running'

            $presenter.NextAction = [PQShell.Modern.Terminal.SafeCloseAction]::DetachFromHost
            $detachRes = $coord.GuardCloseTabAsync($rt.DeckController, 'agent-202', $presenter).GetAwaiter().GetResult()
            Assert-That ($detachRes.AllowCloseUi -and $detachRes.DetachedCount -eq 1 -and $sibling.StopCount -eq 0 -and $sibling.State -ceq 'working') 'Detach must close tab UI without stopping host session'
        }
        finally {
            $rt.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '5. CANONR-1436 Check 4: PQSHELL_FILEDO_DISABLE, FILEDO_CLI_DISABLE, and host-off fall back to local ConPTY' {
        $scenarios = @(
            @{ Name = 'primary-disable'; Primary = '1'; Legacy = ''; HostDisabled = $false; ExpectedReason = 'disabled'; ExpectZeroCalls = $true },
            @{ Name = 'legacy-disable'; Primary = ''; Legacy = '1'; HostDisabled = $false; ExpectedReason = 'disabled'; ExpectZeroCalls = $true },
            @{ Name = 'host-off'; Primary = '0'; Legacy = '1'; HostDisabled = $true; ExpectedReason = 'host-disabled'; ExpectZeroCalls = $false }
        )

        foreach ($sc in $scenarios) {
            $pfRoot = Join-Path $scratch ('case5-' + $sc.Name)
            $null = [IO.Directory]::CreateDirectory($pfRoot)
            $localHosts = [Collections.Generic.List[PQShell.Modern.Terminal.E2eTests.FakeLocalConPtyHost]]::new()
            $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
                $h = [PQShell.Modern.Terminal.E2eTests.FakeLocalConPtyHost]::new()
                $localHosts.Add($h)
                return $h
            }
            $envFake = New-E2eEnv
            if ($sc.Primary.Length -gt 0) { $envFake.EnvVars['PQSHELL_FILEDO_DISABLE'] = $sc.Primary }
            if ($sc.Legacy.Length -gt 0) { $envFake.EnvVars['FILEDO_CLI_DISABLE'] = $sc.Legacy }

            $server = [PQShell.Modern.Terminal.E2eTests.FakeFileDoHostServer]::new()
            $server.HostDisabled = $sc.HostDisabled
            $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $server, $envFake)
            $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new()
            $syncOpts.EnableHostBackgroundPolling = $false
            $launchOpts = [PQShell.Modern.Terminal.FileDoHostLaunchOptions]::new()
            $launchOpts.EnableHostBackgroundPolling = $false

            $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
            $rt = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr, $null, $null, $null, $null, $null, $null, $null, $null, $null, $client, $syncOpts, $false, $launchOpts)
            $hub = [PQShell.Modern.RemoteBridge.RemoteStreamHub]::new()
            $mirror = [PQShell.Modern.RemoteBridge.TerminalMirrorStreamAdapter]::new($hub)
            $bridge = New-E2eDispatcher $rt $hub $mirror $pfRoot
            try {
                if ($sc.ExpectZeroCalls) {
                    Assert-That ($client.ResolveExecutable().Reason -ceq 'disabled') "$($sc.Name): expected ResolveExecutable disabled"
                }

                $agentRes = $rt.LaunchSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                    ProjectKey = 'alpha'; SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Agent; Title = 'Fallback Agent'; Command = 'agent'
                })
                Assert-That ($agentRes.UsedFallback -and -not $agentRes.UsedFileDoHost -and $agentRes.FallbackReason -ceq $sc.ExpectedReason) "$($sc.Name): Agent expected fallback '$($sc.ExpectedReason)', got '$($agentRes.FallbackReason)'"

                $rt.WorkerLaunchPolicy.SetHostWorkersInDeck($true)
                $wkRes = $rt.LaunchWorker([PQShell.Modern.Terminal.WorkerDeckLaunchRequest]::ForPqWorker('C:\tools\pq.ps1', $pfRoot, 'alpha', 'alpha:ALP-0001'))
                Assert-That ($wkRes.Launched -and -not $wkRes.UsedFileDoHost -and -not $wkRes.DeckSession.IsHostBacked) "$($sc.Name): Worker must fall back to local ConPTY"

                $rbRes = Invoke-LocalDispatch $bridge 'session launch' @{ project = 'alpha'; runtime = 'claude'; prompt = 'hi' }
                Assert-That ($rbRes.Outcome -eq [PQShell.Modern.RemoteBridge.RemoteOutcome]::Done -and $null -ne $rbRes.Data) "$($sc.Name): RemoteBridge session launch failed ($($rbRes.Outcome): $($rbRes.Reason))"
                $rbJson = $rbRes.Data | ConvertFrom-Json
                Assert-That ($rbJson.hostBacked -eq $false) "$($sc.Name): RemoteBridge session launch must fall back to local ConPTY"

                if ($sc.ExpectZeroCalls) {
                    Assert-That ($server.Calls.Count -eq 0) "$($sc.Name): disabled client must make zero runner calls"
                }

                # Local fallback streams output, accepts input, and stops cleanly.
                Assert-That ($localHosts.Count -eq 3) "$($sc.Name): expected 3 local ConPTY hosts"
                $localHosts[0].EmitUtf8("fallback-alive`r`n")
                $agentRes.Session.WriteInput("hello`r")
                Assert-That ($localHosts[0].WrittenTexts -contains "hello`r") "$($sc.Name): fallback input failed"
                $stopped = $agentRes.Session.StopGracefullyAsync([TimeSpan]::FromMilliseconds(200), $false).GetAwaiter().GetResult()
                Assert-That ($stopped -and -not $agentRes.Session.IsAlive) "$($sc.Name): fallback stop failed"
            }
            finally {
                $bridge.Adapter.Dispose()
                $bridge.Consent.Dispose()
                $mirror.Dispose()
                $rt.Dispose()
                $mgr.Dispose()
            }
        }

        # Confirm PQSHELL_FILEDO_DISABLE=0 overrides legacy FILEDO_CLI_DISABLE=1 and re-enables host.
        $envOverride = New-E2eEnv
        $envOverride.EnvVars['FILEDO_CLI_DISABLE'] = '1'
        $envOverride.EnvVars['PQSHELL_FILEDO_DISABLE'] = '0'
        $srvOn = [PQShell.Modern.Terminal.E2eTests.FakeFileDoHostServer]::new()
        $cliOn = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $srvOn, $envOverride)
        $mgrOn = [PQShell.Modern.Terminal.TerminalSessionManager]::new()
        $sOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new(); $sOpts.EnableHostBackgroundPolling = $false
        $lOpts = [PQShell.Modern.Terminal.FileDoHostLaunchOptions]::new(); $lOpts.EnableHostBackgroundPolling = $false
        $rtOn = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgrOn, $null, $null, $null, $null, $null, $null, $null, $null, $null, $cliOn, $sOpts, $false, $lOpts)
        try {
            $okRes = $rtOn.LaunchSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                ProjectKey = 'alpha'; SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Agent; Title = 'Override On'; Command = 'agent'
            })
            Assert-That ($okRes.UsedFileDoHost -and $okRes.Session.IsHostBacked) 'PQSHELL_FILEDO_DISABLE=0 must override legacy disable and use host'
        }
        finally {
            $rtOn.Dispose()
            $mgrOn.Dispose()
        }
    }

    Run-Case '6. Session Deck 9-feature parity on BOTH host-backed and local ConPTY sessions' {
        $clock = [PQShell.Modern.Terminal.E2eTests.FakeClock]::new()
        $localHosts = [Collections.Generic.List[PQShell.Modern.Terminal.E2eTests.FakeLocalConPtyHost]]::new()
        $factory = [Func[PQShell.Modern.Terminal.IConPtyHost]]{
            $h = [PQShell.Modern.Terminal.E2eTests.FakeLocalConPtyHost]::new()
            $localHosts.Add($h)
            return $h
        }
        $envFake = New-E2eEnv
        $server = [PQShell.Modern.Terminal.E2eTests.FakeFileDoHostServer]::new()
        $esc = [string][char]0x1B
        $sampleLine = "$esc[33mParity Привіт See CANONR-1460 at tools/tests/pqshell-filedo-sessions-e2e.tests.ps1:42$esc[0m`r`n"
        $hostEntry = $server.RegisterSession('parity-host', 'working', 'claude', 'sonnet', 'Host Parity', 'C:\work\alpha', 'owner', $sampleLine)

        $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $server, $envFake)
        $chime = [PQShell.Modern.Terminal.E2eTests.FakeChimePlayer]::new()
        $sink = [PQShell.Modern.Terminal.E2eTests.FakeAlertSink]::new()
        $nav = [PQShell.Modern.Terminal.E2eTests.FakeFocusNavigator]::new()
        $voice = [PQShell.Modern.Terminal.E2eTests.FakeVoiceProvider]::new()
        $voice.SetAvailable($true)
        $extRes = [PQShell.Modern.Terminal.E2eTests.FakeExternalResolver]::new()
        $extRes.Map['wt.exe'] = 'C:\fake\wt.exe'
        $extRes.Map['pwsh.exe'] = 'C:\fake\pwsh.exe'
        $extStart = [PQShell.Modern.Terminal.E2eTests.FakeExternalStarter]::new()
        $extLauncher = [PQShell.Modern.Terminal.ExternalTerminalLauncher]::new($extRes, $extStart)
        $router = [PQShell.Modern.Terminal.E2eTests.FakeReferenceRouter]::new()
        $detector = [PQShell.Modern.Terminal.TerminalLinkDetector]::new($router)
        $coord = [PQShell.Modern.Terminal.SafeCloseSessionCoordinator]::new()
        $presenter = [PQShell.Modern.Terminal.E2eTests.FakeClosePresenter]::new()

        $syncOpts = [PQShell.Modern.Terminal.FileDoSessionSyncOptions]::new(); $syncOpts.EnableHostBackgroundPolling = $false
        $launchOpts = [PQShell.Modern.Terminal.FileDoHostLaunchOptions]::new(); $launchOpts.EnableHostBackgroundPolling = $false
        $mgr = [PQShell.Modern.Terminal.TerminalSessionManager]::new($factory)
        $rt = [PQShell.Modern.Terminal.TerminalDeckRuntime]::new($mgr, $extLauncher, $null, $null, $null, $chime, $sink, $nav, [Func[DateTimeOffset]]{ $clock.Now }, $voice, $client, $syncOpts, $false, $launchOpts)
        try {
            $null = $rt.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            $localSess = $rt.LaunchSession([PQShell.Modern.Terminal.TerminalSessionStartRequest]@{
                SessionId = 'parity-local'; ProjectKey = 'alpha'; SessionType = [PQShell.Modern.Terminal.TerminalSessionType]::Shell; Title = 'Local Parity'; Command = 'pwsh'
            }).Session
            $localHosts[0].EmitUtf8($sampleLine)

            $bHost = $rt.DeckController.GetBinding('parity-host')
            $bLocal = $rt.DeckController.GetBinding('parity-local')
            $exportDir = Join-Path $scratch 'exports'
            $monitors = [PQShell.Modern.Terminal.ScreenRect[]]@(
                [PQShell.Modern.Terminal.ScreenRect]::new(0, 0, 1920, 1080),
                [PQShell.Modern.Terminal.ScreenRect]::new(1920, 0, 1920, 1080)
            )

            foreach ($pair in @(
                @{ Id = 'parity-host'; Binding = $bHost; IsHost = $true },
                @{ Id = 'parity-local'; Binding = $bLocal; IsHost = $false }
            )) {
                $id = $pair.Id; $b = $pair.Binding; $isHost = $pair.IsHost

                # 1. Scrollback search
                $search = [PQShell.Modern.Terminal.TerminalScrollbackSearchEngine]::new($b.ScreenBuffer)
                Assert-That ($search.Search('Привіт') -ge 1 -and $search.Search('CANONR-1460') -ge 1) "${id}: scrollback search failed"

                # 2. Plain-text and raw-ANSI log export (memory + atomic file write)
                $plain = [PQShell.Modern.Terminal.TerminalLogExporter]::Export($b.ScreenBuffer, [PQShell.Modern.Terminal.TerminalLogFormat]::PlainText, $b.RawLogBuffer)
                $raw = [PQShell.Modern.Terminal.TerminalLogExporter]::Export($b.ScreenBuffer, [PQShell.Modern.Terminal.TerminalLogFormat]::RawAnsi, $b.RawLogBuffer)
                Assert-That ($plain.Contains('Parity Привіт') -and -not $plain.Contains([char]0x1B)) "${id}: plain export failed"
                Assert-That ($raw.Contains("$esc[33m")) "${id}: raw-ANSI export missing SGR"
                $plainFile = Join-Path $exportDir "$id.txt"
                $rawFile = Join-Path $exportDir "$id.ansi"
                [PQShell.Modern.Terminal.TerminalLogExporter]::ExportToFile($b.ScreenBuffer, $plainFile, [PQShell.Modern.Terminal.TerminalLogFormat]::PlainText, $b.RawLogBuffer)
                [PQShell.Modern.Terminal.TerminalLogExporter]::ExportToFile($b.ScreenBuffer, $rawFile, [PQShell.Modern.Terminal.TerminalLogFormat]::RawAnsi, $b.RawLogBuffer)
                Assert-That ([IO.File]::ReadAllText($plainFile).Contains('Parity Привіт') -and [IO.File]::ReadAllText($rawFile).Contains("$esc[33m")) "${id}: atomic log file export failed"

                # 3. Link detection and routing (ticket + file:line)
                $lineMatches = [PQShell.Modern.Terminal.TerminalLinkDetector]::DetectInLine($b.ScreenBuffer.GetAllPlainText())
                $fileMatch = @($lineMatches | Where-Object { $_.Kind -eq [PQShell.Modern.Terminal.TerminalReferenceKind]::FilePath -and $_.LineNumber -eq 42 })
                Assert-That ($fileMatch.Count -ge 1) "${id}: file:line link not detected"
                $null = $detector.HandleClick('Ticket CANONR-1460 ref', 8)
                Assert-That ($router.Routed.Count -ge 1 -and $router.Routed[$router.Routed.Count - 1].Kind -eq [PQShell.Modern.Terminal.TerminalReferenceKind]::TicketId) "${id}: ticket link routing failed"

                # 4. External pop-out without stopping either session
                $pop = $rt.WorkerLaunchPolicy.PopOutWorkerToExternalTerminal($id, $false)
                Assert-That ($pop.Launched -and $b.Session.IsAlive) "${id}: external pop-out failed or stopped session"
            }

            # 5. Split panes (2-pane Horizontal2)
            $rt.DeckController.SetSplitLayout([PQShell.Modern.Terminal.SplitLayoutMode]::Horizontal2)
            Assert-That ($rt.DeckController.SplitLayout.LayoutMode -eq [PQShell.Modern.Terminal.SplitLayoutMode]::Horizontal2) '2-pane split layout failed'

            # 6. Tear-off to second monitor + output while floating + redock continuity (both sessions)
            $null = $rt.DeckController.TearOffTab('parity-host', 2100, 140, $monitors)
            $server.AppendOutput('parity-host', "host-float-marker`r`n")
            $null = ([PQShell.Modern.Terminal.IFileDoManagedHost]$bHost.Session.ManagedHost).PollOutputOnceAsync().GetAwaiter().GetResult()
            Assert-That ($bHost.IsFloating -and $rt.DeckController.RedockTab('parity-host', 0) -and -not $bHost.IsFloating) 'Host tear-off/redock failed'
            Assert-That ($bHost.ScreenBuffer.GetAllPlainText().Contains('host-float-marker')) 'Host output lost during tear-off'

            $null = $rt.DeckController.TearOffTab('parity-local', 2100, 160, $monitors)
            $localHosts[0].EmitUtf8("local-float-marker`r`n")
            Assert-That ($bLocal.IsFloating -and $rt.DeckController.RedockTab('parity-local', 1) -and -not $bLocal.IsFloating) 'Local tear-off/redock failed'
            Assert-That ($bLocal.ScreenBuffer.GetAllPlainText().Contains('local-float-marker')) 'Local output lost during tear-off'

            # 7. Dictate-to-draft voice reply bar (no auto-submit; explicit submit routes properly)
            $rt.DeckController.ActivateTab('parity-host')
            $voice.NextText = "host reply`nnow"
            $dHost = $rt.VoiceReplyController.StartOrStopDictationAsync().GetAwaiter().GetResult()
            Assert-That ($dHost.Succeeded -and $rt.VoiceReplyController.PromptText -ceq 'host reply now' -and $hostEntry.Messages.Count -eq 0) 'Host dictate-to-draft must not auto-submit'
            Assert-That ($rt.VoiceReplyController.SubmitPrompt() -and $hostEntry.Messages.Count -eq 1 -and $hostEntry.Messages[0].Text -ceq 'host reply now' -and $rt.VoiceReplyController.DeliveryFeedbackText -ceq 'Delivered (stdin-turn)') 'Host explicit voice submit failed'

            $rt.DeckController.ActivateTab('parity-local')
            $voice.NextText = "local reply`nnow"
            $dLocal = $rt.VoiceReplyController.StartOrStopDictationAsync().GetAwaiter().GetResult()
            Assert-That ($dLocal.Succeeded -and $rt.VoiceReplyController.PromptText -ceq 'local reply now' -and $localHosts[0].WrittenTexts.Count -eq 0) 'Local dictate-to-draft must not auto-submit'
            Assert-That ($rt.VoiceReplyController.SubmitPrompt() -and $localHosts[0].WrittenTexts -contains "local reply now`r") 'Local explicit voice submit failed'

            # 8. Waiting-input badges, alerts, chime, and click-to-focus (authoritative host + heuristic local)
            $rt.AlertService.NotifyWindowFocusChanged($true, $null)
            $rt.AlertService.NotifyTabFocused('parity-local')
            $server.SetState('parity-host', 'waiting_input')
            $null = $rt.SyncHostSessionsOnceAsync($true).GetAwaiter().GetResult()
            Assert-That ($rt.StateDetector.GetState('parity-host').IsAuthoritative -and $rt.StateDetector.GetState('parity-host').BadgeState -eq [PQShell.Modern.Terminal.TerminalBadgeState]::WaitingForInput) 'Host authoritative waiting_input badge missing'
            Assert-That ($sink.Alerts.Count -eq 1 -and $sink.Alerts[0].SessionId -ceq 'parity-host' -and $chime.PlayCount -eq 1) 'Host waiting_input alert/chime missing'
            $sink.ActivateCallbacks[0].Invoke()

            $rt.AlertService.NotifyTabFocused('parity-host')
            $localHosts[0].EmitUtf8('Continue? [y/n] ')
            Assert-That ((-not $rt.StateDetector.GetState('parity-local').IsAuthoritative) -and $rt.StateDetector.GetState('parity-local').BadgeState -eq [PQShell.Modern.Terminal.TerminalBadgeState]::WaitingForInput) 'Local heuristic waiting_input badge missing'
            Assert-That ($sink.Alerts.Count -eq 2 -and $sink.Alerts[1].SessionId -ceq 'parity-local' -and $chime.PlayCount -eq 2) 'Local waiting_input alert/chime missing'
            $sink.ActivateCallbacks[1].Invoke()
            Assert-That ($nav.Requests.Count -eq 2 -and $nav.Requests[0].SessionId -ceq 'parity-host' -and $nav.Requests[1].SessionId -ceq 'parity-local') 'Alert click-to-focus routing mismatch'

            # 9. Safe-close: 3 host choices, 4 local choices, mixed window close detaches host and guards local
            $presenter.NextAction = [PQShell.Modern.Terminal.SafeCloseAction]::Cancel
            $null = $coord.GuardCloseTabAsync($rt.DeckController, 'parity-host', $presenter).GetAwaiter().GetResult()
            $null = $coord.GuardCloseTabAsync($rt.DeckController, 'parity-local', $presenter).GetAwaiter().GetResult()
            Assert-That (($presenter.Requests[0].Choices.Count -eq 3) -and ($presenter.Requests[1].Choices.Count -eq 4)) 'Expected 3 host choices and 4 local choices'

            $presenter.NextAction = [PQShell.Modern.Terminal.SafeCloseAction]::StopGracefully
            $mixedClose = $coord.GuardCloseDeckWindowAsync($rt.DeckController, $presenter, [TimeSpan]::FromMilliseconds(300)).GetAwaiter().GetResult()
            Assert-That ($mixedClose.AllowCloseUi -and $mixedClose.DetachedCount -eq 1 -and $mixedClose.StoppedGracefullyCount -eq 1 -and $hostEntry.StopCount -eq 0 -and -not $localSess.IsAlive) 'Mixed window close must detach host and stop local only'
        }
        finally {
            $rt.Dispose()
            $mgr.Dispose()
        }
    }

    Run-Case '7. Zero-touch live host isolation and shared-state-dir default check' {
        $envFake = New-E2eEnv
        $server = [PQShell.Modern.Terminal.E2eTests.FakeFileDoHostServer]::new()
        $client = [PQShell.Modern.Terminal.FileDoSessionHostClient]::new($null, $server, $envFake)
        Assert-That ($null -eq $client.StateDirectoryOverride) 'Default FileDoSessionHostClient must inherit shared FILEDO_STATE_DIR'
        $listRes = $client.ListSessionsAsync($true).GetAwaiter().GetResult()
        Assert-That ($listRes.Ok -and $server.Calls.Count -eq 1 -and $null -eq $server.Calls[0].StateDirectoryOverride) 'List request must inherit ambient FILEDO_STATE_DIR via fake runner'

        $selfText = [IO.File]::ReadAllText($PSCommandPath)
        Assert-That ($selfText -notmatch '\.\.\.') 'Triple-dot ellipsis forbidden in suite'
    }
}
finally {
    $suiteTimer.Stop()
    if ($null -eq $savedDisable) { Remove-Item Env:\PQSHELL_FILEDO_DISABLE -ErrorAction SilentlyContinue }
    else { $env:PQSHELL_FILEDO_DISABLE = $savedDisable }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ('pqshell-filedo-sessions-e2e: {0} case(s), {1} passed, {2} failed, {3:N2} s' -f $run, $passed, $failed, $suiteTimer.Elapsed.TotalSeconds)
if ($failed -ne 0) { exit 1 }
exit 0
