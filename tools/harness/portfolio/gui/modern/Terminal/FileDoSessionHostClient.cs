#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Subprocess request passed to <see cref="IFileDoSessionProcessRunner"/>.
    /// When <see cref="StateDirectoryOverride"/> is null or empty, the child inherits
    /// the owner's ambient <c>FILEDO_STATE_DIR</c> (shared FileDO session host).
    /// </summary>
    public sealed class FileDoSessionProcessRequest
    {
        public FileDoSessionProcessRequest(
            string exePath,
            IReadOnlyList<string> arguments,
            string? stateDirectoryOverride = null,
            TimeSpan? timeout = null)
        {
            ExePath = exePath ?? throw new ArgumentNullException(nameof(exePath));
            Arguments = arguments ?? throw new ArgumentNullException(nameof(arguments));
            StateDirectoryOverride = string.IsNullOrWhiteSpace(stateDirectoryOverride)
                ? null
                : stateDirectoryOverride.Trim();
            Timeout = timeout.HasValue && timeout.Value > TimeSpan.Zero
                ? timeout.Value
                : TimeSpan.FromSeconds(15);
        }

        public string ExePath { get; }
        public IReadOnlyList<string> Arguments { get; }
        public string? StateDirectoryOverride { get; }
        public TimeSpan Timeout { get; }
    }

    /// <summary>
    /// Raw subprocess output returned by <see cref="IFileDoSessionProcessRunner"/>.
    /// </summary>
    public sealed class FileDoSessionProcessResult
    {
        public FileDoSessionProcessResult(
            int exitCode,
            string? stdOut,
            string? stdErr = null,
            bool timedOut = false,
            string? launchError = null)
        {
            ExitCode = exitCode;
            StdOut = stdOut ?? string.Empty;
            StdErr = stdErr ?? string.Empty;
            TimedOut = timedOut;
            LaunchError = string.IsNullOrWhiteSpace(launchError) ? null : launchError;
        }

        public int ExitCode { get; }
        public string StdOut { get; }
        public string StdErr { get; }
        public bool TimedOut { get; }
        public string? LaunchError { get; }
    }

    /// <summary>
    /// Testability seam for executing <c>filedo.exe</c> commands without spawning real subprocesses.
    /// </summary>
    public interface IFileDoSessionProcessRunner
    {
        Task<FileDoSessionProcessResult> RunAsync(
            FileDoSessionProcessRequest request,
            CancellationToken cancellationToken = default);
    }

    /// <summary>
    /// Default subprocess runner invoking <c>filedo.exe</c> directly with no shell and no listening ports.
    /// Inherits the ambient <c>FILEDO_STATE_DIR</c> unless an explicit override is provided.
    /// </summary>
    public sealed class DefaultFileDoSessionProcessRunner : IFileDoSessionProcessRunner
    {
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);

        public async Task<FileDoSessionProcessResult> RunAsync(
            FileDoSessionProcessRequest request,
            CancellationToken cancellationToken = default)
        {
            if (request == null)
            {
                throw new ArgumentNullException(nameof(request));
            }

            var psi = new ProcessStartInfo
            {
                FileName = request.ExePath,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Utf8NoBom,
                StandardErrorEncoding = Utf8NoBom
            };

            foreach (string arg in request.Arguments)
            {
                psi.ArgumentList.Add(arg);
            }

            if (!string.IsNullOrWhiteSpace(request.StateDirectoryOverride))
            {
                psi.Environment[FileDoSessionHostClient.StateDirEnvVar] = request.StateDirectoryOverride;
            }

            Process process;
            try
            {
                process = Process.Start(psi) ?? throw new InvalidOperationException("Process.Start returned null.");
            }
            catch (Exception ex)
            {
                return new FileDoSessionProcessResult(-1, string.Empty, string.Empty, timedOut: false, launchError: ex.Message);
            }

            using (process)
            {
                Task<string> stdOutTask = process.StandardOutput.ReadToEndAsync();
                Task<string> stdErrTask = process.StandardError.ReadToEndAsync();

                using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
                timeoutCts.CancelAfter(request.Timeout);

                bool timedOut = false;
                try
                {
                    await process.WaitForExitAsync(timeoutCts.Token).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    timedOut = !cancellationToken.IsCancellationRequested;
                    TryKillProcessTree(process);
                    if (cancellationToken.IsCancellationRequested)
                    {
                        cancellationToken.ThrowIfCancellationRequested();
                    }
                }

                string stdOut = await ReadSafeAsync(stdOutTask).ConfigureAwait(false);
                string stdErr = await ReadSafeAsync(stdErrTask).ConfigureAwait(false);
                int exitCode = timedOut ? -1 : SafeGetExitCode(process);
                return new FileDoSessionProcessResult(exitCode, stdOut, stdErr, timedOut, timedOut ? $"command timed out after {request.Timeout.TotalSeconds:0.#} s" : null);
            }
        }

        private static async Task<string> ReadSafeAsync(Task<string> readTask)
        {
            try
            {
                return await readTask.ConfigureAwait(false);
            }
            catch
            {
                return string.Empty;
            }
        }

        private static int SafeGetExitCode(Process process)
        {
            try
            {
                return process.HasExited ? process.ExitCode : -1;
            }
            catch
            {
                return -1;
            }
        }

        private static void TryKillProcessTree(Process process)
        {
            try
            {
                if (!process.HasExited)
                {
                    process.Kill(entireProcessTree: true);
                }
            }
            catch
            {
                // Best-effort cleanup after timeout or cancellation.
            }
        }
    }

    /// <summary>
    /// Environment and filesystem seam for executable discovery and settings checks.
    /// </summary>
    public interface IFileDoSessionEnvironment
    {
        string? GetEnvironmentVariable(string name);
        bool FileExists(string path);
        string GetFullPath(string path);
        string ReadAllTextUtf8(string path);
        IReadOnlyList<string> GetPathDirectories();
    }

    /// <summary>
    /// Default process-environment and filesystem implementation.
    /// </summary>
    public sealed class DefaultFileDoSessionEnvironment : IFileDoSessionEnvironment
    {
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);

        public string? GetEnvironmentVariable(string name) => Environment.GetEnvironmentVariable(name);

        public bool FileExists(string path) => !string.IsNullOrWhiteSpace(path) && File.Exists(path);

        public string GetFullPath(string path) => Path.GetFullPath(path);

        public string ReadAllTextUtf8(string path) => File.ReadAllText(path, Utf8NoBom);

        public IReadOnlyList<string> GetPathDirectories()
        {
            string? pathEnv = Environment.GetEnvironmentVariable("PATH");
            if (string.IsNullOrWhiteSpace(pathEnv))
            {
                return Array.Empty<string>();
            }

            return pathEnv
                .Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
                .Select(static d => d.Trim().Trim('"'))
                .Where(static d => d.Length > 0)
                .ToArray();
        }
    }

    /// <summary>
    /// Configuration options for <see cref="FileDoSessionHostClient"/>.
    /// Leave <see cref="StateDirectoryOverride"/> null to connect to the owner's shared session host.
    /// </summary>
    public sealed class FileDoSessionHostClientOptions
    {
        public string? FileDoPath { get; set; }
        public string? StateDirectoryOverride { get; set; }
        public TimeSpan CommandTimeout { get; set; } = TimeSpan.FromSeconds(15);
    }

    public sealed class FileDoExeResolutionResult
    {
        public FileDoExeResolutionResult(bool ok, string exePath, string reason, string error)
        {
            Ok = ok;
            ExePath = exePath ?? string.Empty;
            Reason = reason ?? string.Empty;
            Error = error ?? string.Empty;
        }

        public bool Ok { get; }
        public string ExePath { get; }
        public string Reason { get; }
        public string Error { get; }
    }

    public sealed class FileDoSessionReadinessResult
    {
        public FileDoSessionReadinessResult(bool ok, string exePath, bool hostRunning, string reason, string error)
        {
            Ok = ok;
            ExePath = exePath ?? string.Empty;
            HostRunning = hostRunning;
            Reason = reason ?? string.Empty;
            Error = error ?? string.Empty;
        }

        public bool Ok { get; }
        public string ExePath { get; }
        public bool HostRunning { get; }
        public string Reason { get; }
        public string Error { get; }
    }

    public sealed class FileDoSessionRecord
    {
        public string Id { get; set; } = string.Empty;
        public string State { get; set; } = string.Empty;
        public string Profile { get; set; } = string.Empty;
        public string Model { get; set; } = string.Empty;
        public string Title { get; set; } = string.Empty;
        public string WorkingDirectory { get; set; } = string.Empty;
        public string LogPath { get; set; } = string.Empty;
        public string StartedBy { get; set; } = string.Empty;
        public int? ProcessId { get; set; }
        public int? ExitCode { get; set; }
        public string StopReason { get; set; } = string.Empty;
        public string ProviderSessionId { get; set; } = string.Empty;
        public DateTimeOffset? CreatedAtUtc { get; set; }
        public DateTimeOffset? UpdatedAtUtc { get; set; }
    }

    public sealed class FileDoSlotUsage
    {
        public string Name { get; set; } = string.Empty;
        public int Limit { get; set; }
        public int Used { get; set; }
    }

    public sealed class FileDoSlotFullDetail
    {
        public IReadOnlyList<FileDoSlotUsage> FullSlots { get; set; } = Array.Empty<FileDoSlotUsage>();
        public string Summary { get; set; } = string.Empty;
    }

    public sealed class FileDoMemoryFloorDetail
    {
        public string Status { get; set; } = "unknown";
        public long? AvailableMb { get; set; }
        public long? TotalMb { get; set; }
        public long MinFreeMemoryMb { get; set; }
        public string Reason { get; set; } = string.Empty;
    }

    public sealed class FileDoSessionStartRequest
    {
        public string Profile { get; set; } = string.Empty;
        public string? WorkingDirectory { get; set; }
        public string? Prompt { get; set; }
        public string? Title { get; set; }
        public string? Model { get; set; }
        public IReadOnlyDictionary<string, string>? EnvironmentVariables { get; set; }
        public IReadOnlyList<string>? Slots { get; set; }
        public string? Wait { get; set; }
        public string? Sender { get; set; }
        public IReadOnlyList<string>? AdditionalSecrets { get; set; }
    }

    public sealed class FileDoSessionStartResult
    {
        public bool Ok { get; set; }
        public string ExePath { get; set; } = string.Empty;
        public int ExitCode { get; set; }
        public string Status { get; set; } = string.Empty;
        public FileDoSessionRecord? Session { get; set; }
        public FileDoSlotFullDetail? SlotFull { get; set; }
        public FileDoMemoryFloorDetail? MemoryFloor { get; set; }
        public string Reason { get; set; } = string.Empty;
        public string Error { get; set; } = string.Empty;
    }

    public sealed class FileDoSessionListResult
    {
        public bool Ok { get; set; }
        public string ExePath { get; set; } = string.Empty;
        public int ExitCode { get; set; }
        public bool HostRunning { get; set; }
        public int? HostPid { get; set; }
        public IReadOnlyList<FileDoSessionRecord> Sessions { get; set; } = Array.Empty<FileDoSessionRecord>();
        public string Reason { get; set; } = string.Empty;
        public string Error { get; set; } = string.Empty;
    }

    public sealed class FileDoSessionMessageRecord
    {
        public string DeliveryMode { get; set; } = string.Empty;
        public string Sender { get; set; } = string.Empty;
        public string SenderRole { get; set; } = string.Empty;
        public string Text { get; set; } = string.Empty;
        public string Timestamp { get; set; } = string.Empty;
    }

    public sealed class FileDoSessionStatusResult
    {
        public bool Ok { get; set; }
        public string ExePath { get; set; } = string.Empty;
        public int ExitCode { get; set; }
        public FileDoSessionRecord? Session { get; set; }
        public string ProviderSessionId { get; set; } = string.Empty;
        public IReadOnlyList<FileDoSessionMessageRecord> Messages { get; set; } = Array.Empty<FileDoSessionMessageRecord>();
        public string Reason { get; set; } = string.Empty;
        public string Error { get; set; } = string.Empty;
    }

    public sealed class FileDoSessionOutputResult
    {
        public bool Ok { get; set; }
        public string ExePath { get; set; } = string.Empty;
        public int ExitCode { get; set; }
        public string Id { get; set; } = string.Empty;
        public string Text { get; set; } = string.Empty;
        public long Offset { get; set; }
        public long NextOffset { get; set; }
        public long TotalSize { get; set; }
        public bool Eof { get; set; }
        public bool Done { get; set; }
        public string State { get; set; } = string.Empty;
        public string LogPath { get; set; } = string.Empty;
        public string Reason { get; set; } = string.Empty;
        public string Error { get; set; } = string.Empty;
    }

    public sealed class FileDoSessionMessageResult
    {
        public bool Ok { get; set; }
        public string ExePath { get; set; } = string.Empty;
        public int ExitCode { get; set; }
        public string Id { get; set; } = string.Empty;
        public string State { get; set; } = string.Empty;
        public string DeliveryMode { get; set; } = string.Empty;
        public FileDoSessionMessageRecord? Record { get; set; }
        public string Reason { get; set; } = string.Empty;
        public string Error { get; set; } = string.Empty;
    }

    public sealed class FileDoSessionInterruptResult
    {
        public bool Ok { get; set; }
        public string ExePath { get; set; } = string.Empty;
        public int ExitCode { get; set; }
        public string Id { get; set; } = string.Empty;
        public bool Supported { get; set; }
        public string State { get; set; } = string.Empty;
        public string Reason { get; set; } = string.Empty;
        public string Error { get; set; } = string.Empty;
    }

    public sealed class FileDoSessionStopResult
    {
        public bool Ok { get; set; }
        public string ExePath { get; set; } = string.Empty;
        public int ExitCode { get; set; }
        public FileDoSessionRecord? Session { get; set; }
        public string Reason { get; set; } = string.Empty;
        public string Error { get; set; } = string.Empty;
    }

    /// <summary>
    /// Client contract over the <c>filedo session</c> JSON CLI verbs (filedo:FILEDO-1916).
    /// Opens zero listening ports (Invariant 11).
    /// </summary>
    public interface IFileDoSessionHostClient
    {
        string? StateDirectoryOverride { get; }

        FileDoExeResolutionResult ResolveExecutable();

        Task<FileDoSessionReadinessResult> ProbeReadinessAsync(
            string? profile = null,
            string? settingsPath = null,
            CancellationToken cancellationToken = default);

        Task<FileDoSessionListResult> ListSessionsAsync(
            bool includeAll = false,
            CancellationToken cancellationToken = default);

        Task<FileDoSessionStatusResult> GetStatusAsync(
            string sessionId,
            CancellationToken cancellationToken = default);

        Task<FileDoSessionStartResult> StartSessionAsync(
            FileDoSessionStartRequest request,
            CancellationToken cancellationToken = default);

        Task<FileDoSessionOutputResult> ReadOutputAsync(
            string sessionId,
            long offset = 0,
            int maxBytes = 65536,
            string? follow = null,
            CancellationToken cancellationToken = default);

        Task<FileDoSessionMessageResult> SendMessageAsync(
            string sessionId,
            string text,
            string? sender = null,
            CancellationToken cancellationToken = default);

        Task<FileDoSessionInterruptResult> InterruptAsync(
            string sessionId,
            CancellationToken cancellationToken = default);

        Task<FileDoSessionStopResult> StopSessionAsync(
            string sessionId,
            string? grace = null,
            CancellationToken cancellationToken = default);
    }

    /// <summary>
    /// Pure-.NET client for the shared FileDO session host CLI (<c>filedo session ... --json</c>).
    /// Zero WPF dependencies, zero listening ports, zero hardcoded machine paths.
    /// </summary>
    public sealed class FileDoSessionHostClient : IFileDoSessionHostClient
    {
        public const string PrimaryDisableEnvVar = "PQSHELL_FILEDO_DISABLE";
        public const string LegacyDisableEnvVar = "FILEDO_CLI_DISABLE";
        public const string PrimaryExeEnvVar = "PQSHELL_FILEDO_EXE";
        public const string LegacyExeEnvVar = "FILEDO_CLI_EXE";
        public const string DeliveryRootEnvVar = "SZA_DELIVERY_ROOT";
        public const string StateDirEnvVar = "FILEDO_STATE_DIR";

        private static readonly Regex BearerRegex = new Regex(@"\b(Bearer\s+)\S+", RegexOptions.IgnoreCase | RegexOptions.Compiled);
        private static readonly Regex SkTokenRegex = new Regex(@"\bsk-[A-Za-z0-9_-]{8,}", RegexOptions.Compiled);
        private static readonly Regex AizaTokenRegex = new Regex(@"\bAIza[A-Za-z0-9_-]{12,}", RegexOptions.Compiled);
        private static readonly Regex GhTokenRegex = new Regex(@"\bgh[pousr]_[A-Za-z0-9_]{12,}", RegexOptions.Compiled);
        private static readonly Regex KeyValueSecretRegex = new Regex(
            @"\b([A-Za-z0-9_]*(?:token|secret|password|passwd|apikey|api_key|privatekey|private_key|authorization|credential|cookie|bearer)[A-Za-z0-9_]*)=([^\s""'`]+)",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);
        private static readonly Regex NonSecretEnvPrefixRegex = new Regex(
            @"^(?:SZA_|TEMP$|TMP$|HOME$|USERPROFILE$|TERM$|LANG$)",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);

        private readonly IFileDoSessionProcessRunner _runner;
        private readonly IFileDoSessionEnvironment _environment;
        private readonly FileDoSessionHostClientOptions _options;

        public FileDoSessionHostClient(
            FileDoSessionHostClientOptions? options = null,
            IFileDoSessionProcessRunner? runner = null,
            IFileDoSessionEnvironment? environment = null)
        {
            _options = options ?? new FileDoSessionHostClientOptions();
            _runner = runner ?? new DefaultFileDoSessionProcessRunner();
            _environment = environment ?? new DefaultFileDoSessionEnvironment();
        }

        public string? StateDirectoryOverride => string.IsNullOrWhiteSpace(_options.StateDirectoryOverride)
            ? null
            : _options.StateDirectoryOverride.Trim();

        public static string RedactSecrets(string? text, IEnumerable<string>? secrets = null)
        {
            if (string.IsNullOrEmpty(text))
            {
                return string.Empty;
            }

            string output = text;
            if (secrets != null)
            {
                var ordered = secrets
                    .Where(static s => !string.IsNullOrEmpty(s))
                    .Distinct(StringComparer.Ordinal)
                    .OrderByDescending(static s => s.Length);
                foreach (string secret in ordered)
                {
                    output = output.Replace(secret, "***", StringComparison.Ordinal);
                }
            }

            output = BearerRegex.Replace(output, "$1***");
            output = SkTokenRegex.Replace(output, "***");
            output = AizaTokenRegex.Replace(output, "***");
            output = GhTokenRegex.Replace(output, "***");
            output = KeyValueSecretRegex.Replace(output, "$1=***");
            return output;
        }

        public FileDoExeResolutionResult ResolveExecutable()
        {
            if (!string.IsNullOrWhiteSpace(_options.FileDoPath))
            {
                string explicitPath = _options.FileDoPath.Trim();
                if (_environment.FileExists(explicitPath))
                {
                    return new FileDoExeResolutionResult(true, _environment.GetFullPath(explicitPath), string.Empty, string.Empty);
                }

                return new FileDoExeResolutionResult(
                    false,
                    explicitPath,
                    "exe-missing",
                    RedactSecrets($"filedo executable not found: {explicitPath}"));
            }

            string disableValue = ResolveEnvWithFallback(PrimaryDisableEnvVar, LegacyDisableEnvVar);
            if (string.Equals(disableValue, "1", StringComparison.Ordinal) ||
                string.Equals(disableValue, "true", StringComparison.OrdinalIgnoreCase))
            {
                string disabledVar = !string.IsNullOrWhiteSpace(_environment.GetEnvironmentVariable(PrimaryDisableEnvVar))
                    ? PrimaryDisableEnvVar
                    : LegacyDisableEnvVar;
                return new FileDoExeResolutionResult(false, string.Empty, "disabled", $"{disabledVar} is set");
            }

            var candidates = new List<string>();
            string primaryExe = _environment.GetEnvironmentVariable(PrimaryExeEnvVar)?.Trim() ?? string.Empty;
            if (primaryExe.Length > 0)
            {
                candidates.Add(primaryExe);
            }

            string legacyExe = _environment.GetEnvironmentVariable(LegacyExeEnvVar)?.Trim() ?? string.Empty;
            if (legacyExe.Length > 0)
            {
                candidates.Add(legacyExe);
            }

            foreach (string dir in _environment.GetPathDirectories())
            {
                candidates.Add(Path.Combine(dir, "filedo.exe"));
            }

            string deliveryRoot = _environment.GetEnvironmentVariable(DeliveryRootEnvVar)?.Trim() ?? string.Empty;
            if (deliveryRoot.Length > 0)
            {
                candidates.Add(Path.Combine(deliveryRoot, "filedo.exe"));
            }

            foreach (string candidate in candidates)
            {
                if (!string.IsNullOrWhiteSpace(candidate) && _environment.FileExists(candidate))
                {
                    return new FileDoExeResolutionResult(true, _environment.GetFullPath(candidate), string.Empty, string.Empty);
                }
            }

            return new FileDoExeResolutionResult(false, string.Empty, "exe-missing", "filedo executable not found");
        }

        public async Task<FileDoSessionReadinessResult> ProbeReadinessAsync(
            string? profile = null,
            string? settingsPath = null,
            CancellationToken cancellationToken = default)
        {
            FileDoExeResolutionResult resolved = ResolveExecutable();
            if (!resolved.Ok)
            {
                return new FileDoSessionReadinessResult(false, resolved.ExePath, false, resolved.Reason, resolved.Error);
            }

            string exe = resolved.ExePath;
            RawCommandResult probe = await InvokeRawAsync(exe, new[] { "commands", "--compact", "--json" }, null, cancellationToken)
                .ConfigureAwait(false);
            if (!probe.Ok && probe.ExitCode == 10)
            {
                probe = await InvokeRawAsync(exe, new[] { "commands", "--json" }, null, cancellationToken)
                    .ConfigureAwait(false);
            }

            if (!probe.Ok)
            {
                return new FileDoSessionReadinessResult(false, exe, false, "probe-failed", probe.Error);
            }

            HashSet<string> ops = ExtractManifestOperations(probe.Root);
            if (!ops.Contains("session start") && !ops.Contains("session"))
            {
                return new FileDoSessionReadinessResult(
                    false,
                    exe,
                    false,
                    "too-old",
                    "filedo build does not support session subcommands");
            }

            string cfgPath = ResolveSettingsPath(settingsPath);
            if (cfgPath.Length > 0 && _environment.FileExists(cfgPath))
            {
                FileDoSessionReadinessResult? settingsFailure = CheckSettingsFile(exe, cfgPath, profile);
                if (settingsFailure != null)
                {
                    return settingsFailure;
                }
            }

            RawCommandResult listResult = await InvokeRawAsync(exe, new[] { "session", "list", "--json" }, null, cancellationToken)
                .ConfigureAwait(false);
            if (!listResult.Ok)
            {
                string reason = string.Equals(listResult.Reason, "disabled", StringComparison.Ordinal)
                    ? "host-disabled"
                    : listResult.Reason.Length > 0 ? listResult.Reason : "host-refused";
                return new FileDoSessionReadinessResult(false, exe, false, reason, listResult.Error);
            }

            if (TryGetBool(listResult.Data, "enabled", out bool enabled) && !enabled)
            {
                return new FileDoSessionReadinessResult(false, exe, false, "host-disabled", "session host reported disabled");
            }

            bool hostRunning = TryGetBool(listResult.Data, "hostRunning", out bool running) && running;
            return new FileDoSessionReadinessResult(true, exe, hostRunning, string.Empty, string.Empty);
        }

        public async Task<FileDoSessionListResult> ListSessionsAsync(
            bool includeAll = false,
            CancellationToken cancellationToken = default)
        {
            FileDoExeResolutionResult resolved = ResolveExecutable();
            if (!resolved.Ok)
            {
                return new FileDoSessionListResult
                {
                    Ok = false,
                    ExePath = resolved.ExePath,
                    ExitCode = -1,
                    Reason = resolved.Reason,
                    Error = resolved.Error
                };
            }

            var args = new List<string> { "session", "list" };
            if (includeAll)
            {
                args.Add("--all");
            }
            args.Add("--json");

            RawCommandResult res = await InvokeRawAsync(resolved.ExePath, args, null, cancellationToken)
                .ConfigureAwait(false);
            var sessions = ParseSessionArray(res.Data, "sessions");
            return new FileDoSessionListResult
            {
                Ok = res.Ok,
                ExePath = res.ExePath,
                ExitCode = res.ExitCode,
                HostRunning = TryGetBool(res.Data, "hostRunning", out bool running) && running,
                HostPid = TryGetOptionalInt(res.Data, "hostPid"),
                Sessions = sessions,
                Reason = res.Reason,
                Error = res.Error
            };
        }

        public async Task<FileDoSessionStatusResult> GetStatusAsync(
            string sessionId,
            CancellationToken cancellationToken = default)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                throw new ArgumentException("Session ID must not be empty.", nameof(sessionId));
            }

            FileDoExeResolutionResult resolved = ResolveExecutable();
            if (!resolved.Ok)
            {
                return new FileDoSessionStatusResult
                {
                    Ok = false,
                    ExePath = resolved.ExePath,
                    ExitCode = -1,
                    Reason = resolved.Reason,
                    Error = resolved.Error
                };
            }

            RawCommandResult res = await InvokeRawAsync(
                resolved.ExePath,
                new[] { "session", "status", sessionId.Trim(), "--json" },
                null,
                cancellationToken).ConfigureAwait(false);

            return new FileDoSessionStatusResult
            {
                Ok = res.Ok,
                ExePath = res.ExePath,
                ExitCode = res.ExitCode,
                Session = ParseSessionObject(GetProperty(res.Data, "session")),
                ProviderSessionId = GetString(res.Data, "providerSessionId"),
                Messages = ParseMessagesArray(res.Data, "messages"),
                Reason = res.Reason,
                Error = res.Error
            };
        }

        public async Task<FileDoSessionStartResult> StartSessionAsync(
            FileDoSessionStartRequest request,
            CancellationToken cancellationToken = default)
        {
            if (request == null)
            {
                throw new ArgumentNullException(nameof(request));
            }

            if (string.IsNullOrWhiteSpace(request.Profile))
            {
                throw new ArgumentException("Session profile must not be empty.", nameof(request));
            }

            FileDoExeResolutionResult resolved = ResolveExecutable();
            if (!resolved.Ok)
            {
                return new FileDoSessionStartResult
                {
                    Ok = false,
                    ExePath = resolved.ExePath,
                    ExitCode = -1,
                    Status = "error",
                    Reason = resolved.Reason,
                    Error = resolved.Error
                };
            }

            var args = new List<string> { "session", "start", "--profile", request.Profile.Trim() };
            if (!string.IsNullOrWhiteSpace(request.WorkingDirectory))
            {
                args.Add("--cwd");
                args.Add(request.WorkingDirectory);
            }
            if (!string.IsNullOrEmpty(request.Prompt))
            {
                args.Add("--prompt");
                args.Add(request.Prompt);
            }
            if (!string.IsNullOrEmpty(request.Title))
            {
                args.Add("--title");
                args.Add(request.Title);
            }
            if (!string.IsNullOrWhiteSpace(request.Model))
            {
                args.Add("--model");
                args.Add(request.Model.Trim());
            }

            var secrets = new List<string>();
            if (request.AdditionalSecrets != null)
            {
                foreach (string secret in request.AdditionalSecrets)
                {
                    if (!string.IsNullOrEmpty(secret) && secret.Length >= 4)
                    {
                        secrets.Add(secret);
                    }
                }
            }

            if (request.EnvironmentVariables != null)
            {
                foreach (KeyValuePair<string, string> pair in request.EnvironmentVariables)
                {
                    string key = pair.Key ?? string.Empty;
                    string value = pair.Value ?? string.Empty;
                    if (value.Length >= 4 && !NonSecretEnvPrefixRegex.IsMatch(key))
                    {
                        secrets.Add(value);
                    }
                    args.Add("--env");
                    args.Add($"{key}={value}");
                }
            }

            if (request.Slots != null)
            {
                foreach (string slot in request.Slots)
                {
                    if (!string.IsNullOrWhiteSpace(slot))
                    {
                        args.Add("--slot");
                        args.Add(slot.Trim());
                    }
                }
            }

            if (!string.IsNullOrWhiteSpace(request.Wait))
            {
                args.Add("--wait");
                args.Add(request.Wait.Trim());
            }
            if (!string.IsNullOrWhiteSpace(request.Sender))
            {
                args.Add("--sender");
                args.Add(request.Sender.Trim());
            }
            args.Add("--json");

            RawCommandResult res = await InvokeRawAsync(resolved.ExePath, args, secrets, cancellationToken)
                .ConfigureAwait(false);

            if (!res.Ok)
            {
                JsonElement? mfElem = GetProperty(res.Data, "memoryFloor");
                if (string.Equals(res.Reason, "memory-floor", StringComparison.Ordinal) || mfElem.HasValue)
                {
                    FileDoMemoryFloorDetail mf = ParseMemoryFloorDetail(mfElem, res.Error, secrets);
                    return new FileDoSessionStartResult
                    {
                        Ok = false,
                        ExePath = res.ExePath,
                        ExitCode = res.ExitCode,
                        Status = "memory-floor",
                        MemoryFloor = mf,
                        Reason = "memory-floor",
                        Error = mf.Reason
                    };
                }

                return new FileDoSessionStartResult
                {
                    Ok = false,
                    ExePath = res.ExePath,
                    ExitCode = res.ExitCode,
                    Status = "error",
                    Reason = res.Reason,
                    Error = res.Error
                };
            }

            string startStatus = GetString(res.Data, "status");
            if (string.IsNullOrEmpty(startStatus))
            {
                startStatus = "started";
            }

            if (string.Equals(startStatus, "slot-full", StringComparison.Ordinal))
            {
                string summary = GetString(res.Root, "summary");
                if (string.IsNullOrEmpty(summary))
                {
                    summary = "slot full";
                }
                string safeSummary = RedactSecrets(summary, secrets);
                FileDoSlotFullDetail slotFull = ParseSlotFullDetail(GetProperty(res.Data, "slotFull"), safeSummary);
                return new FileDoSessionStartResult
                {
                    Ok = false,
                    ExePath = res.ExePath,
                    ExitCode = res.ExitCode,
                    Status = "slot-full",
                    SlotFull = slotFull,
                    Reason = "slot-full",
                    Error = safeSummary
                };
            }

            return new FileDoSessionStartResult
            {
                Ok = true,
                ExePath = res.ExePath,
                ExitCode = res.ExitCode,
                Status = startStatus,
                Session = ParseSessionObject(GetProperty(res.Data, "session")),
                Reason = string.Empty,
                Error = string.Empty
            };
        }

        public async Task<FileDoSessionOutputResult> ReadOutputAsync(
            string sessionId,
            long offset = 0,
            int maxBytes = 65536,
            string? follow = null,
            CancellationToken cancellationToken = default)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                throw new ArgumentException("Session ID must not be empty.", nameof(sessionId));
            }

            long safeOffset = offset < 0 ? 0 : offset;
            FileDoExeResolutionResult resolved = ResolveExecutable();
            if (!resolved.Ok)
            {
                return new FileDoSessionOutputResult
                {
                    Ok = false,
                    ExePath = resolved.ExePath,
                    ExitCode = -1,
                    Id = sessionId.Trim(),
                    Offset = safeOffset,
                    NextOffset = safeOffset,
                    Reason = resolved.Reason,
                    Error = resolved.Error
                };
            }

            var args = new List<string>
            {
                "session",
                "output",
                sessionId.Trim(),
                "--offset",
                safeOffset.ToString(CultureInfo.InvariantCulture)
            };
            if (maxBytes > 0)
            {
                args.Add("--max-bytes");
                args.Add(maxBytes.ToString(CultureInfo.InvariantCulture));
            }
            if (!string.IsNullOrWhiteSpace(follow))
            {
                args.Add("--follow");
                args.Add(follow.Trim());
            }
            args.Add("--json");

            RawCommandResult res = await InvokeRawAsync(resolved.ExePath, args, null, cancellationToken)
                .ConfigureAwait(false);

            string id = GetString(res.Data, "id");
            if (string.IsNullOrEmpty(id))
            {
                id = sessionId.Trim();
            }

            return new FileDoSessionOutputResult
            {
                Ok = res.Ok,
                ExePath = res.ExePath,
                ExitCode = res.ExitCode,
                Id = id,
                Text = GetString(res.Data, "data"),
                Offset = TryGetOptionalLong(res.Data, "offset") ?? safeOffset,
                NextOffset = TryGetOptionalLong(res.Data, "nextOffset") ?? safeOffset,
                TotalSize = TryGetOptionalLong(res.Data, "totalSize") ?? 0L,
                Eof = TryGetBool(res.Data, "eof", out bool eof) && eof,
                Done = TryGetBool(res.Data, "done", out bool done) && done,
                State = GetString(res.Data, "state"),
                LogPath = GetString(res.Data, "logPath"),
                Reason = res.Reason,
                Error = res.Error
            };
        }

        public async Task<FileDoSessionMessageResult> SendMessageAsync(
            string sessionId,
            string text,
            string? sender = null,
            CancellationToken cancellationToken = default)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                throw new ArgumentException("Session ID must not be empty.", nameof(sessionId));
            }

            if (text == null)
            {
                throw new ArgumentNullException(nameof(text));
            }

            FileDoExeResolutionResult resolved = ResolveExecutable();
            if (!resolved.Ok)
            {
                return new FileDoSessionMessageResult
                {
                    Ok = false,
                    ExePath = resolved.ExePath,
                    ExitCode = -1,
                    Id = sessionId.Trim(),
                    Reason = resolved.Reason,
                    Error = resolved.Error
                };
            }

            var args = new List<string>
            {
                "session",
                "message",
                sessionId.Trim(),
                "--text",
                text
            };
            if (!string.IsNullOrWhiteSpace(sender))
            {
                args.Add("--sender");
                args.Add(sender.Trim());
            }
            args.Add("--json");

            RawCommandResult res = await InvokeRawAsync(resolved.ExePath, args, null, cancellationToken)
                .ConfigureAwait(false);

            FileDoSessionMessageRecord? record = ParseMessageRecord(GetProperty(res.Data, "record"));
            string deliveryMode = record?.DeliveryMode ?? GetString(res.Data, "deliveryMode");
            string id = GetString(res.Data, "id");
            if (string.IsNullOrEmpty(id))
            {
                id = sessionId.Trim();
            }

            return new FileDoSessionMessageResult
            {
                Ok = res.Ok,
                ExePath = res.ExePath,
                ExitCode = res.ExitCode,
                Id = id,
                State = GetString(res.Data, "state"),
                DeliveryMode = deliveryMode,
                Record = record,
                Reason = res.Reason,
                Error = res.Error
            };
        }

        public async Task<FileDoSessionInterruptResult> InterruptAsync(
            string sessionId,
            CancellationToken cancellationToken = default)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                throw new ArgumentException("Session ID must not be empty.", nameof(sessionId));
            }

            FileDoExeResolutionResult resolved = ResolveExecutable();
            if (!resolved.Ok)
            {
                return new FileDoSessionInterruptResult
                {
                    Ok = false,
                    ExePath = resolved.ExePath,
                    ExitCode = -1,
                    Id = sessionId.Trim(),
                    Reason = resolved.Reason,
                    Error = resolved.Error
                };
            }

            RawCommandResult res = await InvokeRawAsync(
                resolved.ExePath,
                new[] { "session", "interrupt", sessionId.Trim(), "--json" },
                null,
                cancellationToken).ConfigureAwait(false);

            string id = GetString(res.Data, "id");
            if (string.IsNullOrEmpty(id))
            {
                id = sessionId.Trim();
            }

            return new FileDoSessionInterruptResult
            {
                Ok = res.Ok,
                ExePath = res.ExePath,
                ExitCode = res.ExitCode,
                Id = id,
                Supported = TryGetBool(res.Data, "supported", out bool supported) && supported,
                State = GetString(res.Data, "state"),
                Reason = res.Reason,
                Error = res.Error
            };
        }

        public async Task<FileDoSessionStopResult> StopSessionAsync(
            string sessionId,
            string? grace = null,
            CancellationToken cancellationToken = default)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                throw new ArgumentException("Session ID must not be empty.", nameof(sessionId));
            }

            FileDoExeResolutionResult resolved = ResolveExecutable();
            if (!resolved.Ok)
            {
                return new FileDoSessionStopResult
                {
                    Ok = false,
                    ExePath = resolved.ExePath,
                    ExitCode = -1,
                    Reason = resolved.Reason,
                    Error = resolved.Error
                };
            }

            var args = new List<string> { "session", "stop", sessionId.Trim() };
            if (!string.IsNullOrWhiteSpace(grace))
            {
                args.Add("--grace");
                args.Add(grace.Trim());
            }
            args.Add("--json");

            RawCommandResult res = await InvokeRawAsync(resolved.ExePath, args, null, cancellationToken)
                .ConfigureAwait(false);

            return new FileDoSessionStopResult
            {
                Ok = res.Ok,
                ExePath = res.ExePath,
                ExitCode = res.ExitCode,
                Session = ParseSessionObject(GetProperty(res.Data, "session")),
                Reason = res.Reason,
                Error = res.Error
            };
        }

        private string ResolveEnvWithFallback(string primaryName, string legacyName)
        {
            string? primary = _environment.GetEnvironmentVariable(primaryName);
            if (!string.IsNullOrWhiteSpace(primary))
            {
                return primary.Trim();
            }

            string? legacy = _environment.GetEnvironmentVariable(legacyName);
            if (!string.IsNullOrWhiteSpace(legacy))
            {
                return legacy.Trim();
            }

            return string.Empty;
        }

        private string ResolveSettingsPath(string? explicitSettingsPath)
        {
            if (!string.IsNullOrWhiteSpace(explicitSettingsPath))
            {
                return explicitSettingsPath.Trim();
            }

            string? stateDir = StateDirectoryOverride;
            if (string.IsNullOrWhiteSpace(stateDir))
            {
                stateDir = _environment.GetEnvironmentVariable(StateDirEnvVar)?.Trim();
            }

            if (string.IsNullOrWhiteSpace(stateDir))
            {
                return string.Empty;
            }

            return Path.Combine(stateDir, "cli-settings.json");
        }

        private FileDoSessionReadinessResult? CheckSettingsFile(string exe, string cfgPath, string? profile)
        {
            try
            {
                string raw = _environment.ReadAllTextUtf8(cfgPath);
                using JsonDocument doc = JsonDocument.Parse(raw);
                JsonElement? sessionsElem = GetProperty(doc.RootElement, "sessions");
                bool enabled = TryGetBool(sessionsElem, "enabled", out bool en) && en;
                if (!sessionsElem.HasValue || !enabled)
                {
                    return new FileDoSessionReadinessResult(
                        false,
                        exe,
                        false,
                        "host-disabled",
                        "session host is disabled in cli-settings.json");
                }

                if (!string.IsNullOrWhiteSpace(profile))
                {
                    JsonElement? profilesElem = GetProperty(sessionsElem, "profiles");
                    if (profilesElem.HasValue && profilesElem.Value.ValueKind == JsonValueKind.Object)
                    {
                        if (!HasProperty(profilesElem.Value, profile.Trim()))
                        {
                            return new FileDoSessionReadinessResult(
                                false,
                                exe,
                                false,
                                "unknown-profile",
                                $"session profile '{profile.Trim()}' is not configured in cli-settings.json");
                        }
                    }
                }

                return null;
            }
            catch (Exception ex)
            {
                return new FileDoSessionReadinessResult(
                    false,
                    exe,
                    false,
                    "host-refused",
                    RedactSecrets($"cannot read cli-settings.json: {ex.Message}"));
            }
        }

        private async Task<RawCommandResult> InvokeRawAsync(
            string exePath,
            IReadOnlyList<string> args,
            IReadOnlyList<string>? secrets,
            CancellationToken cancellationToken)
        {
            FileDoSessionProcessResult proc;
            try
            {
                var req = new FileDoSessionProcessRequest(exePath, args, StateDirectoryOverride, _options.CommandTimeout);
                proc = await _runner.RunAsync(req, cancellationToken).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception ex)
            {
                return new RawCommandResult(
                    ok: false,
                    exePath: exePath,
                    exitCode: -1,
                    root: null,
                    data: null,
                    reason: "invoke-failed",
                    error: RedactSecrets(ex.Message, secrets));
            }

            if (!string.IsNullOrWhiteSpace(proc.LaunchError) && string.IsNullOrWhiteSpace(proc.StdOut))
            {
                return new RawCommandResult(
                    ok: false,
                    exePath: exePath,
                    exitCode: proc.ExitCode,
                    root: null,
                    data: null,
                    reason: proc.TimedOut ? "timeout" : "invoke-failed",
                    error: RedactSecrets(proc.LaunchError, secrets));
            }

            string lastLine = ExtractLastNonEmptyLine(proc.StdOut);
            JsonDocument? doc = null;
            string parseErr = string.Empty;
            if (lastLine.StartsWith("{", StringComparison.Ordinal))
            {
                try
                {
                    doc = JsonDocument.Parse(lastLine);
                }
                catch (Exception ex)
                {
                    parseErr = ex.Message;
                }
            }
            else if (lastLine.Length > 0)
            {
                parseErr = $"non-JSON output: {lastLine}";
            }
            else if (!string.IsNullOrWhiteSpace(proc.StdErr))
            {
                parseErr = ExtractLastNonEmptyLine(proc.StdErr);
            }
            else
            {
                parseErr = "empty output";
            }

            using (doc)
            {
                JsonElement? root = doc?.RootElement.Clone();
                JsonElement? data = GetProperty(root, "data");
                string status = GetString(root, "status");
                string verdict = GetString(root, "verdict");
                string reason = GetString(root, "reason");
                if (reason.Length == 0)
                {
                    reason = GetString(data, "reason");
                }
                if (reason.Length == 0)
                {
                    reason = GetString(root, "errorCode");
                }

                string errorText = GetString(root, "error");
                if (errorText.Length == 0)
                {
                    errorText = GetString(root, "message");
                }
                if (errorText.Length == 0 && parseErr.Length > 0)
                {
                    errorText = parseErr;
                }

                bool ok = proc.ExitCode == 0
                    && root.HasValue
                    && !string.Equals(status, "error", StringComparison.Ordinal)
                    && !string.Equals(status, "refused", StringComparison.Ordinal)
                    && !string.Equals(verdict, "Refused", StringComparison.Ordinal);

                if (!ok)
                {
                    if (reason.Length == 0)
                    {
                        if (errorText.Contains("unknown profile", StringComparison.OrdinalIgnoreCase))
                        {
                            reason = "unknown-profile";
                        }
                        else if (errorText.Contains("disabled", StringComparison.OrdinalIgnoreCase))
                        {
                            reason = "host-disabled";
                        }
                        else if (proc.ExitCode != 0)
                        {
                            reason = $"exit-{proc.ExitCode}";
                        }
                        else
                        {
                            reason = "invalid-response";
                        }
                    }

                    if (errorText.Length == 0)
                    {
                        errorText = $"filedo command failed (exit {proc.ExitCode})";
                    }
                }
                else
                {
                    errorText = string.Empty;
                }

                return new RawCommandResult(
                    ok,
                    exePath,
                    proc.ExitCode,
                    root,
                    data,
                    RedactSecrets(reason, secrets),
                    RedactSecrets(errorText, secrets));
            }
        }

        private static string ExtractLastNonEmptyLine(string text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return string.Empty;
            }

            string[] lines = text.Split(new[] { "\r\n", "\n" }, StringSplitOptions.None);
            for (int i = lines.Length - 1; i >= 0; i--)
            {
                string trimmed = lines[i].Trim();
                if (trimmed.Length > 0)
                {
                    return trimmed;
                }
            }

            return string.Empty;
        }

        private static HashSet<string> ExtractManifestOperations(JsonElement? manifest)
        {
            var ops = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (!manifest.HasValue || manifest.Value.ValueKind != JsonValueKind.Object)
            {
                return ops;
            }

            JsonElement? families = GetProperty(manifest, "families");
            if (families.HasValue && families.Value.ValueKind == JsonValueKind.Array)
            {
                foreach (JsonElement family in families.Value.EnumerateArray())
                {
                    JsonElement? operations = GetProperty(family, "operations");
                    if (!operations.HasValue || operations.Value.ValueKind != JsonValueKind.Array)
                    {
                        continue;
                    }
                    foreach (JsonElement op in operations.Value.EnumerateArray())
                    {
                        string name = GetString(op, "name");
                        if (name.Length > 0)
                        {
                            ops.Add(name);
                        }
                    }
                }
            }

            JsonElement? commands = GetProperty(manifest, "commands");
            if (commands.HasValue && commands.Value.ValueKind == JsonValueKind.Array)
            {
                foreach (JsonElement cmd in commands.Value.EnumerateArray())
                {
                    string name = GetString(cmd, "name");
                    if (name.Length > 0)
                    {
                        ops.Add(name);
                    }
                }
            }

            return ops;
        }

        private static FileDoMemoryFloorDetail ParseMemoryFloorDetail(
            JsonElement? detail,
            string fallbackError,
            IReadOnlyList<string>? secrets)
        {
            string rawStatus = GetString(detail, "status").Trim();
            long? avail = TryGetOptionalLongAny(detail, "availableMb", "availableMB");
            long? total = TryGetOptionalLongAny(detail, "totalMb", "totalMB");
            long? floorRaw = TryGetOptionalLongAny(detail, "minFreeMemoryMb", "minFreeMemoryMB");
            long floor = floorRaw.HasValue && floorRaw.Value >= 0 ? floorRaw.Value : 0L;
            string rawReason = GetString(detail, "reason").Trim();
            if (rawReason.Length == 0)
            {
                rawReason = (fallbackError ?? string.Empty).Trim();
            }

            bool validNumbers = avail.HasValue && total.HasValue && avail.Value >= 0 && total.Value > 0 && avail.Value <= total.Value;
            string status;
            if (string.Equals(rawStatus, "unknown", StringComparison.Ordinal) || !validNumbers)
            {
                status = "unknown";
                avail = null;
                total = null;
                if (rawReason.Length == 0)
                {
                    rawReason = $"cannot verify free memory floor ({floor} MB): memory is unknown";
                }
            }
            else
            {
                status = rawStatus.Length > 0 ? rawStatus : "below-floor";
                if (rawReason.Length == 0)
                {
                    rawReason = $"available physical memory {avail!.Value} MB of {total!.Value} MB is below floor {floor} MB";
                }
            }

            return new FileDoMemoryFloorDetail
            {
                Status = status,
                AvailableMb = avail,
                TotalMb = total,
                MinFreeMemoryMb = floor,
                Reason = RedactSecrets(rawReason, secrets)
            };
        }

        private static FileDoSlotFullDetail ParseSlotFullDetail(JsonElement? detail, string summary)
        {
            var slots = new List<FileDoSlotUsage>();
            JsonElement? fullSlots = GetProperty(detail, "fullSlots");
            if (fullSlots.HasValue && fullSlots.Value.ValueKind == JsonValueKind.Array)
            {
                foreach (JsonElement item in fullSlots.Value.EnumerateArray())
                {
                    slots.Add(new FileDoSlotUsage
                    {
                        Name = GetString(item, "name"),
                        Limit = TryGetOptionalInt(item, "limit") ?? 0,
                        Used = TryGetOptionalInt(item, "used") ?? 0
                    });
                }
            }

            return new FileDoSlotFullDetail
            {
                FullSlots = slots,
                Summary = summary
            };
        }

        private static IReadOnlyList<FileDoSessionRecord> ParseSessionArray(JsonElement? parent, string propertyName)
        {
            JsonElement? arr = GetProperty(parent, propertyName);
            if (!arr.HasValue || arr.Value.ValueKind != JsonValueKind.Array)
            {
                return Array.Empty<FileDoSessionRecord>();
            }

            var list = new List<FileDoSessionRecord>();
            foreach (JsonElement item in arr.Value.EnumerateArray())
            {
                FileDoSessionRecord? rec = ParseSessionObject(item);
                if (rec != null)
                {
                    list.Add(rec);
                }
            }
            return list;
        }

        private static FileDoSessionRecord? ParseSessionObject(JsonElement? elem)
        {
            if (!elem.HasValue || elem.Value.ValueKind != JsonValueKind.Object)
            {
                return null;
            }

            return new FileDoSessionRecord
            {
                Id = GetString(elem, "id"),
                State = GetString(elem, "state"),
                Profile = GetString(elem, "profile"),
                Model = GetString(elem, "model"),
                Title = GetString(elem, "title"),
                WorkingDirectory = GetStringAny(elem, "cwd", "workingDirectory"),
                LogPath = GetString(elem, "logPath"),
                StartedBy = GetStringAny(elem, "startedBy", "sender", "createdBy"),
                ProcessId = TryGetOptionalIntAny(elem, "pid", "processId"),
                ExitCode = TryGetOptionalInt(elem, "exitCode"),
                StopReason = GetString(elem, "stopReason"),
                ProviderSessionId = GetString(elem, "providerSessionId"),
                CreatedAtUtc = TryGetOptionalTimestampAny(elem, "createdAt", "startedAt"),
                UpdatedAtUtc = TryGetOptionalTimestampAny(elem, "updatedAt", "endedAt")
            };
        }

        private static IReadOnlyList<FileDoSessionMessageRecord> ParseMessagesArray(JsonElement? parent, string propertyName)
        {
            JsonElement? arr = GetProperty(parent, propertyName);
            if (!arr.HasValue || arr.Value.ValueKind != JsonValueKind.Array)
            {
                return Array.Empty<FileDoSessionMessageRecord>();
            }

            var list = new List<FileDoSessionMessageRecord>();
            foreach (JsonElement item in arr.Value.EnumerateArray())
            {
                FileDoSessionMessageRecord? rec = ParseMessageRecord(item);
                if (rec != null)
                {
                    list.Add(rec);
                }
            }
            return list;
        }

        private static FileDoSessionMessageRecord? ParseMessageRecord(JsonElement? elem)
        {
            if (!elem.HasValue || elem.Value.ValueKind != JsonValueKind.Object)
            {
                return null;
            }

            return new FileDoSessionMessageRecord
            {
                DeliveryMode = GetString(elem, "deliveryMode"),
                Sender = GetString(elem, "sender"),
                SenderRole = GetString(elem, "senderRole"),
                Text = GetString(elem, "text"),
                Timestamp = GetStringAny(elem, "timestamp", "createdAt")
            };
        }

        private static bool HasProperty(JsonElement element, string name)
        {
            if (element.ValueKind != JsonValueKind.Object)
            {
                return false;
            }

            return element.TryGetProperty(name, out _);
        }

        private static JsonElement? GetProperty(JsonElement? element, string name)
        {
            if (!element.HasValue || element.Value.ValueKind != JsonValueKind.Object)
            {
                return null;
            }

            return element.Value.TryGetProperty(name, out JsonElement value) ? value : (JsonElement?)null;
        }

        private static string GetString(JsonElement? element, string name)
        {
            JsonElement? prop = GetProperty(element, name);
            if (!prop.HasValue)
            {
                return string.Empty;
            }

            return prop.Value.ValueKind switch
            {
                JsonValueKind.String => prop.Value.GetString() ?? string.Empty,
                JsonValueKind.Number => prop.Value.GetRawText(),
                JsonValueKind.True => "true",
                JsonValueKind.False => "false",
                _ => string.Empty
            };
        }

        private static string GetStringAny(JsonElement? element, params string[] names)
        {
            foreach (string name in names)
            {
                string value = GetString(element, name);
                if (value.Length > 0)
                {
                    return value;
                }
            }

            return string.Empty;
        }

        private static bool TryGetBool(JsonElement? element, string name, out bool value)
        {
            value = false;
            JsonElement? prop = GetProperty(element, name);
            if (!prop.HasValue)
            {
                return false;
            }

            if (prop.Value.ValueKind == JsonValueKind.True)
            {
                value = true;
                return true;
            }
            if (prop.Value.ValueKind == JsonValueKind.False)
            {
                value = false;
                return true;
            }

            return false;
        }

        private static long? TryGetOptionalLong(JsonElement? element, string name)
        {
            JsonElement? prop = GetProperty(element, name);
            if (!prop.HasValue)
            {
                return null;
            }

            if (prop.Value.ValueKind == JsonValueKind.Number)
            {
                if (prop.Value.TryGetInt64(out long longValue))
                {
                    return longValue;
                }
                if (prop.Value.TryGetDouble(out double d) && double.IsFinite(d) && Math.Floor(d) == d && d >= long.MinValue && d <= long.MaxValue)
                {
                    return (long)d;
                }
                return null;
            }

            if (prop.Value.ValueKind == JsonValueKind.String &&
                long.TryParse(prop.Value.GetString()?.Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out long parsed))
            {
                return parsed;
            }

            return null;
        }

        private static long? TryGetOptionalLongAny(JsonElement? element, params string[] names)
        {
            foreach (string name in names)
            {
                long? value = TryGetOptionalLong(element, name);
                if (value.HasValue)
                {
                    return value;
                }
            }

            return null;
        }

        private static int? TryGetOptionalInt(JsonElement? element, string name)
        {
            long? value = TryGetOptionalLong(element, name);
            if (!value.HasValue || value.Value < int.MinValue || value.Value > int.MaxValue)
            {
                return null;
            }

            return (int)value.Value;
        }

        private static int? TryGetOptionalIntAny(JsonElement? element, params string[] names)
        {
            foreach (string name in names)
            {
                int? value = TryGetOptionalInt(element, name);
                if (value.HasValue)
                {
                    return value;
                }
            }

            return null;
        }

        private static DateTimeOffset? TryGetOptionalTimestampAny(JsonElement? element, params string[] names)
        {
            foreach (string name in names)
            {
                string raw = GetString(element, name);
                if (raw.Length > 0 && DateTimeOffset.TryParse(
                        raw,
                        CultureInfo.InvariantCulture,
                        DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,
                        out DateTimeOffset parsed))
                {
                    return parsed;
                }
            }

            return null;
        }

        private sealed class RawCommandResult
        {
            public RawCommandResult(
                bool ok,
                string exePath,
                int exitCode,
                JsonElement? root,
                JsonElement? data,
                string reason,
                string error)
            {
                Ok = ok;
                ExePath = exePath;
                ExitCode = exitCode;
                Root = root;
                Data = data;
                Reason = reason;
                Error = error;
            }

            public bool Ok { get; }
            public string ExePath { get; }
            public int ExitCode { get; }
            public JsonElement? Root { get; }
            public JsonElement? Data { get; }
            public string Reason { get; }
            public string Error { get; }
        }
    }
}
