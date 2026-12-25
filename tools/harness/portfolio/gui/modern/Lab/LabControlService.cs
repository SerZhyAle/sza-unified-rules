#nullable enable
// CANONR-1048 (child 2/5 of CANONR-0940): deterministic, safety-guarded lab action service
// delegating to canonical harness scripts (device-lease.ps1, windows-stage.ps1, android-device.ps1)
// through an injectable ILabCliRunner seam.
// Pure .NET: zero WPF, zero network/sockets, zero product literals, zero destructive device verbs.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Lab
{
    /// <summary>Subprocess invocation request executed by an <see cref="ILabCliRunner"/>.</summary>
    public sealed class LabCliRequest
    {
        public string ScriptPath { get; init; } = string.Empty;
        public string ScriptName { get; init; } = string.Empty;
        public string WorkingDirectory { get; init; } = string.Empty;
        public string PortfolioRoot { get; init; } = string.Empty;
        public string StageConfigPath { get; init; } = string.Empty;
        public string CallerSessionId { get; init; } = string.Empty;
        public string CallerHolder { get; init; } = string.Empty;
        public IReadOnlyList<string> Arguments { get; init; } = Array.Empty<string>();
        public TimeSpan Timeout { get; init; } = TimeSpan.FromMinutes(3);
    }

    /// <summary>Normalized outcome returned by an <see cref="ILabCliRunner"/>.</summary>
    public sealed class LabCliResponse
    {
        public int ExitCode { get; init; }
        public string StandardOutput { get; init; } = string.Empty;
        public string StandardError { get; init; } = string.Empty;
        public string CommandPreview { get; init; } = string.Empty;
        public bool Cancelled { get; init; }
        public bool TimedOut { get; init; }
        public bool Success => !Cancelled && !TimedOut && ExitCode == 0;
    }

    /// <summary>Injectable CLI runner seam for canonical lab harness scripts.</summary>
    public interface ILabCliRunner
    {
        Task<LabCliResponse> RunAsync(LabCliRequest request, CancellationToken ct = default);
    }

    /// <summary>Delegate-backed runner for deterministic unit and integration testing.</summary>
    public sealed class DelegateLabCliRunner : ILabCliRunner
    {
        private readonly Func<LabCliRequest, CancellationToken, Task<LabCliResponse>> handler;

        public DelegateLabCliRunner(Func<LabCliRequest, CancellationToken, Task<LabCliResponse>> handler)
        {
            this.handler = handler ?? throw new ArgumentNullException(nameof(handler));
        }

        public DelegateLabCliRunner(Func<LabCliRequest, LabCliResponse> handler)
        {
            if (handler == null)
            {
                throw new ArgumentNullException(nameof(handler));
            }

            this.handler = (req, _) => Task.FromResult(handler(req));
        }

        public Task<LabCliResponse> RunAsync(LabCliRequest request, CancellationToken ct = default)
        {
            return handler(request, ct);
        }
    }

    /// <summary>
    /// Default subprocess runner invoking allowlisted canonical harness PowerShell scripts via pwsh.exe
    /// with no window and ANSI stripping. Never launches arbitrary binaries or direct remote shells.
    /// </summary>
    public sealed class ProcessLabCliRunner : ILabCliRunner
    {
        private static readonly HashSet<string> AllowedScriptNames = new HashSet<string>(
            new[] { "device-lease.ps1", "windows-stage.ps1", "android-device.ps1" },
            StringComparer.OrdinalIgnoreCase);

        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);
        private readonly string? pwshExeOverride;

        public ProcessLabCliRunner(string? pwshExePath = null)
        {
            pwshExeOverride = string.IsNullOrWhiteSpace(pwshExePath) ? null : pwshExePath.Trim();
        }

        public async Task<LabCliResponse> RunAsync(LabCliRequest request, CancellationToken ct = default)
        {
            if (request == null || string.IsNullOrWhiteSpace(request.ScriptPath))
            {
                return new LabCliResponse
                {
                    ExitCode = 2,
                    StandardError = "Lab script path is empty.",
                };
            }

            string fileName = Path.GetFileName(request.ScriptPath);
            if (!AllowedScriptNames.Contains(fileName))
            {
                return new LabCliResponse
                {
                    ExitCode = 2,
                    StandardError = "Refused non-allowlisted lab script: " + fileName,
                };
            }

            string preview = LabControlService.BuildCommandPreview(request.ScriptPath, request.Arguments);
            if (!File.Exists(request.ScriptPath))
            {
                return new LabCliResponse
                {
                    ExitCode = -1,
                    StandardError = "Lab script not found: " + request.ScriptPath,
                    CommandPreview = preview,
                };
            }

            var startInfo = new ProcessStartInfo
            {
                FileName = ResolvePwshExe(),
                WorkingDirectory = ResolveWorkingDirectory(request),
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true,
                StandardOutputEncoding = Utf8NoBom,
                StandardErrorEncoding = Utf8NoBom,
            };

            startInfo.Environment["NO_COLOR"] = "1";
            if (!string.IsNullOrWhiteSpace(request.PortfolioRoot))
            {
                startInfo.Environment["SZA_PORTFOLIO_ROOT"] = request.PortfolioRoot;
            }

            if (!string.IsNullOrWhiteSpace(request.StageConfigPath))
            {
                startInfo.Environment["SZA_STAGE_CONFIG"] = request.StageConfigPath;
            }

            if (!string.IsNullOrWhiteSpace(request.CallerSessionId))
            {
                startInfo.Environment["SZA_AGENT_ID"] = request.CallerSessionId;
            }

            if (!string.IsNullOrWhiteSpace(request.CallerHolder))
            {
                startInfo.Environment["SZA_DEVICE_HOLDER"] = request.CallerHolder;
            }

            startInfo.ArgumentList.Add("-NoProfile");
            startInfo.ArgumentList.Add("-File");
            startInfo.ArgumentList.Add(request.ScriptPath);
            if (request.Arguments != null)
            {
                for (int i = 0; i < request.Arguments.Count; i++)
                {
                    startInfo.ArgumentList.Add(request.Arguments[i] ?? string.Empty);
                }
            }

            using var timeoutCts = request.Timeout > TimeSpan.Zero
                ? new CancellationTokenSource(request.Timeout)
                : new CancellationTokenSource();
            using var linkedCts = CancellationTokenSource.CreateLinkedTokenSource(ct, timeoutCts.Token);

            var stdout = new StringBuilder();
            var stderr = new StringBuilder();
            Process? process = null;

            try
            {
                process = Process.Start(startInfo);
                if (process == null)
                {
                    return new LabCliResponse
                    {
                        ExitCode = -1,
                        StandardError = "Failed to start PowerShell for lab action.",
                        CommandPreview = preview,
                    };
                }

                process.StandardInput.Close();

                Task readOut = ReadStreamAsync(process.StandardOutput, stdout, linkedCts.Token);
                Task readErr = ReadStreamAsync(process.StandardError, stderr, linkedCts.Token);

                await process.WaitForExitAsync(linkedCts.Token).ConfigureAwait(false);
                await Task.WhenAll(readOut, readErr).ConfigureAwait(false);

                return new LabCliResponse
                {
                    ExitCode = process.ExitCode,
                    StandardOutput = LabControlService.StripAnsi(stdout.ToString()).TrimEnd(),
                    StandardError = LabControlService.StripAnsi(stderr.ToString()).TrimEnd(),
                    CommandPreview = preview,
                };
            }
            catch (OperationCanceledException)
            {
                TryKillProcessTree(process);
                bool timedOut = timeoutCts.IsCancellationRequested && !ct.IsCancellationRequested;
                return new LabCliResponse
                {
                    ExitCode = -1,
                    StandardOutput = LabControlService.StripAnsi(stdout.ToString()).TrimEnd(),
                    StandardError = timedOut ? "Lab command timed out." : "Lab command was cancelled.",
                    CommandPreview = preview,
                    Cancelled = !timedOut,
                    TimedOut = timedOut,
                };
            }
            catch (Win32Exception ex)
            {
                return new LabCliResponse
                {
                    ExitCode = -1,
                    StandardOutput = LabControlService.StripAnsi(stdout.ToString()).TrimEnd(),
                    StandardError = "Failed to launch PowerShell: " + ex.Message,
                    CommandPreview = preview,
                };
            }
            catch (InvalidOperationException ex)
            {
                return new LabCliResponse
                {
                    ExitCode = -1,
                    StandardOutput = LabControlService.StripAnsi(stdout.ToString()).TrimEnd(),
                    StandardError = "Failed to run lab command: " + ex.Message,
                    CommandPreview = preview,
                };
            }
            finally
            {
                process?.Dispose();
            }
        }

        private static async Task ReadStreamAsync(StreamReader reader, StringBuilder buffer, CancellationToken ct)
        {
            while (true)
            {
                string? line = await reader.ReadLineAsync(ct).ConfigureAwait(false);
                if (line == null)
                {
                    break;
                }

                if (buffer.Length > 0)
                {
                    buffer.AppendLine();
                }

                buffer.Append(line);
            }
        }

        private string ResolvePwshExe()
        {
            if (pwshExeOverride != null)
            {
                return pwshExeOverride;
            }

            string programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            string[] candidates =
            {
                Path.Combine(programFiles, "PowerShell", "7", "pwsh.exe"),
                Path.Combine(programFiles, "PowerShell", "7-preview", "pwsh.exe"),
            };
            foreach (string candidate in candidates)
            {
                if (File.Exists(candidate))
                {
                    return candidate;
                }
            }

            return "pwsh.exe";
        }

        private static string ResolveWorkingDirectory(LabCliRequest request)
        {
            if (!string.IsNullOrWhiteSpace(request.WorkingDirectory) && Directory.Exists(request.WorkingDirectory))
            {
                return request.WorkingDirectory;
            }

            if (!string.IsNullOrWhiteSpace(request.PortfolioRoot) && Directory.Exists(request.PortfolioRoot))
            {
                return request.PortfolioRoot;
            }

            string? dir = Path.GetDirectoryName(request.ScriptPath);
            return !string.IsNullOrWhiteSpace(dir) && Directory.Exists(dir)
                ? dir
                : Environment.CurrentDirectory;
        }

        private static void TryKillProcessTree(Process? process)
        {
            if (process == null)
            {
                return;
            }

            try
            {
                if (!process.HasExited)
                {
                    process.Kill(entireProcessTree: true);
                }
            }
            catch (Exception)
            {
                // Best-effort cleanup after cancellation or timeout.
            }
        }
    }

    /// <summary>Configuration options for <see cref="LabControlService"/>.</summary>
    public sealed class LabControlServiceOptions
    {
        public string PortfolioRoot { get; init; } = string.Empty;
        public string DevicesScriptsDir { get; init; } = string.Empty;
        public string? StageConfigPath { get; init; }
        public string? CurrentSessionId { get; init; }
        public string? CurrentHolder { get; init; }
        public Func<DateTimeOffset>? Clock { get; init; }
        public Func<int, DateTimeOffset?, bool>? IsProcessAlive { get; init; }
        public Func<string, DateTimeOffset?>? GetTranscriptLastWrite { get; init; }
        public TimeSpan DefaultCommandTimeout { get; init; } = TimeSpan.FromMinutes(3);
    }

    /// <summary>
    /// Safe action service performing Owner Hold writes/clears and delegating Wake, Sleep,
    /// Check Health, Sweep Stale, Rest All Idle Targets, and APK Install+Launch to canonical
    /// harness scripts through an allowlisted <see cref="ILabCliRunner"/>.
    /// </summary>
    public sealed class LabControlService
    {
        public const string DeviceLeaseScript = "device-lease.ps1";
        public const string WindowsStageScript = "windows-stage.ps1";
        public const string AndroidDeviceScript = "android-device.ps1";
        public const string DefaultOwnerHoldReason = "Owner Hold";
        public const string OwnerHoldProject = "pqshell";

        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);
        private static readonly Regex AnsiEscapeRegex = new Regex(
            @"\x1B\[[0-?]*[ -/]*[@-~]",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex LeaseKeyRegex = new Regex(
            @"^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex AndroidPackageRegex = new Regex(
            @"^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex StageLineRegex = new Regex(
            @"windows-stage:\s*\[(?<name>[^\]]+)\]\s*(?<computer>\S+)\s+screen\s+(?<w>\d+)x(?<h>\d+)\s+at\s+(?<scale>\d+)%,\s*session\s+(?<session>-?\d+)(?:,\s*session\s+(?<sstate>[A-Za-z]+))?(?<rest>.*?)free\s+(?<free>[0-9.,]+)\s*GB",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex RestKeyRegex = new Regex(
            @"^device-rest:\s*(?<key>[A-Za-z0-9][A-Za-z0-9._:-]{0,95})\s+(?<detail>.*)$",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Dictionary<string, HashSet<string>> AllowedScriptVerbs =
            new Dictionary<string, HashSet<string>>(StringComparer.OrdinalIgnoreCase)
            {
                [DeviceLeaseScript] = new HashSet<string>(new[] { "Sweep", "Rest" }, StringComparer.OrdinalIgnoreCase),
                [WindowsStageScript] = new HashSet<string>(new[] { "up", "check", "release" }, StringComparer.OrdinalIgnoreCase),
                [AndroidDeviceScript] = new HashSet<string>(new[] { "devices", "install", "start" }, StringComparer.OrdinalIgnoreCase),
            };

        private readonly LabControlServiceOptions options;
        private readonly ILabCliRunner cliRunner;
        private readonly LabInventoryReader reader;
        private readonly Func<DateTimeOffset> clock;
        private readonly string portfolioRoot;

        public LabControlService(
            LabControlServiceOptions options,
            ILabCliRunner? cliRunner = null,
            LabInventoryReader? reader = null)
        {
            this.options = options ?? throw new ArgumentNullException(nameof(options));
            if (string.IsNullOrWhiteSpace(options.PortfolioRoot))
            {
                throw new ArgumentException("PortfolioRoot is required.", nameof(options));
            }

            portfolioRoot = Path.GetFullPath(options.PortfolioRoot);
            this.cliRunner = cliRunner ?? new ProcessLabCliRunner();
            this.reader = reader ?? new LabInventoryReader();
            clock = options.Clock ?? (() => DateTimeOffset.Now);
        }

        public string PortfolioRoot => portfolioRoot;

        public Task<LabOwnerHoldResult> SetOwnerHoldAsync(
            string targetKey,
            bool enabled,
            string? reason = null,
            bool confirmForeignOverride = false,
            CancellationToken ct = default)
        {
            return SetOwnerHoldAsync(new LabOwnerHoldRequest
            {
                TargetKey = targetKey ?? string.Empty,
                Enabled = enabled,
                Reason = reason,
                ConfirmForeignOverride = confirmForeignOverride,
            }, ct);
        }

        public Task<LabOwnerHoldResult> SetOwnerHoldAsync(
            LabOwnerHoldRequest request,
            CancellationToken ct = default)
        {
            DateTimeOffset now = clock();
            string key = (request?.TargetKey ?? string.Empty).Trim();
            if (request == null || !LeaseKeyRegex.IsMatch(key))
            {
                return Task.FromResult(new LabOwnerHoldResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    TargetKey = request?.TargetKey ?? string.Empty,
                    Message = "Target key is invalid. Use letters, digits, '.', '_', ':', or '-'.",
                    ExecutedAt = now,
                });
            }

            if (ct.IsCancellationRequested)
            {
                return Task.FromResult(new LabOwnerHoldResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Cancelled,
                    TargetKey = key,
                    Message = "Owner Hold update was cancelled.",
                    ExecutedAt = now,
                });
            }

            string devicesDir = Path.Combine(portfolioRoot, "devices");
            string leasePath = ResolveLeaseFilePath(devicesDir, key);
            if (leasePath.Length == 0)
            {
                return Task.FromResult(new LabOwnerHoldResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    TargetKey = key,
                    Message = "Refused lease path outside portfolio devices directory.",
                    ExecutedAt = now,
                });
            }

            if (request.Enabled)
            {
                LabLeaseInfo? existing = FindLeaseForKey(key, now);
                bool overrodeForeign = false;

                if (existing != null && existing.Liveness == LabLeaseLiveness.ForeignLive)
                {
                    if (!request.ConfirmForeignOverride)
                    {
                        string holderDesc = FormatLeaseOwner(existing);
                        return Task.FromResult(new LabOwnerHoldResult
                        {
                            Ok = false,
                            Outcome = LabActionOutcome.Refused,
                            TargetKey = key,
                            LeaseFilePath = leasePath,
                            RequiresForeignOverrideConfirmation = true,
                            Message = $"Target '{key}' is held by {holderDesc}. Confirm override before placing Owner Hold.",
                            ExecutedAt = now,
                        });
                    }

                    overrodeForeign = true;
                }

                string effectiveReason = string.IsNullOrWhiteSpace(request.Reason)
                    ? DefaultOwnerHoldReason
                    : request.Reason.Trim();

                try
                {
                    Directory.CreateDirectory(devicesDir);
                    long unixMs = now.ToUnixTimeMilliseconds();
                    var payload = new Dictionary<string, object?>
                    {
                        ["id"] = key,
                        ["sessionId"] = LabInventoryReader.OwnerHoldSessionId,
                        ["reason"] = effectiveReason,
                        ["claimedAt"] = unixMs,
                        ["lastSeenAt"] = unixMs,
                        ["project"] = OwnerHoldProject,
                        ["host"] = Environment.MachineName,
                    };
                    string json = JsonSerializer.Serialize(payload, new JsonSerializerOptions { WriteIndented = true });
                    string tempPath = leasePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
                    try
                    {
                        File.WriteAllText(tempPath, json, Utf8NoBom);
                        File.Move(tempPath, leasePath, overwrite: true);
                    }
                    catch
                    {
                        TryDeleteFile(tempPath);
                        throw;
                    }

                    return Task.FromResult(new LabOwnerHoldResult
                    {
                        Ok = true,
                        Outcome = LabActionOutcome.Succeeded,
                        TargetKey = key,
                        IsOwnerHoldActive = true,
                        LeaseFilePath = leasePath,
                        Reason = effectiveReason,
                        OverrodeForeignLease = overrodeForeign,
                        Message = overrodeForeign
                            ? $"Owner Hold enabled on '{key}' ({effectiveReason}); overrode previous live lease."
                            : $"Owner Hold enabled on '{key}' ({effectiveReason}).",
                        ExecutedAt = now,
                    });
                }
                catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
                {
                    return Task.FromResult(new LabOwnerHoldResult
                    {
                        Ok = false,
                        Outcome = LabActionOutcome.Failed,
                        TargetKey = key,
                        LeaseFilePath = leasePath,
                        Message = "Could not write Owner Hold file: " + ex.Message,
                        ExecutedAt = now,
                    });
                }
            }

            if (!File.Exists(leasePath))
            {
                return Task.FromResult(new LabOwnerHoldResult
                {
                    Ok = true,
                    Outcome = LabActionOutcome.Skipped,
                    TargetKey = key,
                    IsOwnerHoldActive = false,
                    LeaseFilePath = leasePath,
                    Message = $"Owner Hold is already off for '{key}'.",
                    ExecutedAt = now,
                });
            }

            string existingSessionId;
            try
            {
                string raw = LabFileIo.ReadAllTextShared(leasePath);
                using JsonDocument doc = JsonDocument.Parse(raw);
                if (doc.RootElement.ValueKind != JsonValueKind.Object)
                {
                    return Task.FromResult(new LabOwnerHoldResult
                    {
                        Ok = false,
                        Outcome = LabActionOutcome.Refused,
                        TargetKey = key,
                        LeaseFilePath = leasePath,
                        Message = $"Refused to remove '{key}' lease file because its JSON structure is invalid.",
                        ExecutedAt = now,
                    });
                }

                existingSessionId = LabFileIo.GetString(doc.RootElement, "sessionId").Trim();
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is JsonException)
            {
                return Task.FromResult(new LabOwnerHoldResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    TargetKey = key,
                    LeaseFilePath = leasePath,
                    Message = $"Refused to remove '{key}' lease file because it could not be verified as Owner Hold: {ex.Message}",
                    ExecutedAt = now,
                });
            }

            if (!string.Equals(existingSessionId, LabInventoryReader.OwnerHoldSessionId, StringComparison.OrdinalIgnoreCase))
            {
                return Task.FromResult(new LabOwnerHoldResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    TargetKey = key,
                    LeaseFilePath = leasePath,
                    IsOwnerHoldActive = false,
                    Message = $"Refused to remove '{key}' lease file because it belongs to session '{existingSessionId}', not Owner Hold.",
                    ExecutedAt = now,
                });
            }

            try
            {
                File.Delete(leasePath);
                return Task.FromResult(new LabOwnerHoldResult
                {
                    Ok = true,
                    Outcome = LabActionOutcome.Succeeded,
                    TargetKey = key,
                    IsOwnerHoldActive = false,
                    LeaseFilePath = leasePath,
                    Message = $"Owner Hold removed from '{key}'.",
                    ExecutedAt = now,
                });
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return Task.FromResult(new LabOwnerHoldResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Failed,
                    TargetKey = key,
                    LeaseFilePath = leasePath,
                    IsOwnerHoldActive = true,
                    Message = "Could not remove Owner Hold file: " + ex.Message,
                    ExecutedAt = now,
                });
            }
        }

        public async Task<LabSweepStaleResult> SweepStaleLeasesAsync(CancellationToken ct = default)
        {
            DateTimeOffset now = clock();
            var args = new[] { "-Verb", "Sweep", "-Json" };
            LabCliResponse response = await InvokeCanonicalAsync(DeviceLeaseScript, "Sweep", args, ct).ConfigureAwait(false);
            string raw = CombineOutput(response);

            if (response.Cancelled)
            {
                return new LabSweepStaleResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Cancelled,
                    ExitCode = response.ExitCode,
                    Message = "Stale-lease sweep was cancelled.",
                    RawOutput = raw,
                    CommandPreview = response.CommandPreview,
                    ExecutedAt = now,
                };
            }

            if (!response.Success)
            {
                return new LabSweepStaleResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Failed,
                    ExitCode = response.ExitCode,
                    Message = string.IsNullOrWhiteSpace(raw) ? "Stale-lease sweep failed." : FirstLine(raw),
                    RawOutput = raw,
                    CommandPreview = response.CommandPreview,
                    ExecutedAt = now,
                };
            }

            List<string> swept = ParseSweptKeys(response.StandardOutput);
            string msg = swept.Count == 0
                ? "No stale leases needed sweeping."
                : $"Swept {swept.Count} stale lease(s): {string.Join(", ", swept)}.";

            return new LabSweepStaleResult
            {
                Ok = true,
                Outcome = LabActionOutcome.Succeeded,
                SweptKeys = swept.ToArray(),
                ExitCode = response.ExitCode,
                Message = msg,
                RawOutput = raw,
                CommandPreview = response.CommandPreview,
                ExecutedAt = now,
            };
        }

        public async Task<LabActionResult> WakeStageAsync(
            string stageNameOrKey,
            bool confirmForeignOverride = false,
            LabInventorySnapshot? snapshot = null,
            CancellationToken ct = default)
        {
            DateTimeOffset now = clock();
            LabInventorySnapshot snap = snapshot ?? ReadPassiveSnapshot(now);
            LabTargetCard? stage = FindStageCard(snap, stageNameOrKey);
            if (stage == null)
            {
                return new LabActionResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    TargetKey = stageNameOrKey ?? string.Empty,
                    Message = $"Windows stage '{stageNameOrKey}' was not found in stage.json.",
                    ExecutedAt = now,
                };
            }

            if (stage.Lease != null && stage.Lease.IsOwnerHold)
            {
                return new LabActionResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    TargetKey = stage.Key,
                    SkippedOwnerHold = true,
                    Message = $"Stage '{stage.DisplayName}' is under Owner Hold; turn off Owner Hold before waking it.",
                    ExecutedAt = now,
                };
            }

            if (stage.Lease != null && stage.Lease.Liveness == LabLeaseLiveness.ForeignLive && !confirmForeignOverride)
            {
                return new LabActionResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    TargetKey = stage.Key,
                    RequiresForeignOverrideConfirmation = true,
                    Message = $"Stage '{stage.DisplayName}' is held by {FormatLeaseOwner(stage.Lease)}. Confirm override before waking it.",
                    ExecutedAt = now,
                };
            }

            var args = new List<string> { "up", "-Stage", stage.DisplayName };
            AppendStageConfigArg(args);

            LabCliResponse response = await InvokeCanonicalAsync(WindowsStageScript, "up", args, ct).ConfigureAwait(false);
            string raw = CombineOutput(response);

            if (response.Cancelled)
            {
                return new LabActionResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Cancelled,
                    TargetKey = stage.Key,
                    ExitCode = response.ExitCode,
                    Message = $"Wake cancelled for stage '{stage.DisplayName}'.",
                    RawOutput = raw,
                    ErrorOutput = response.StandardError,
                    CommandPreview = response.CommandPreview,
                    ExecutedAt = now,
                };
            }

            if (response.Success)
            {
                return new LabActionResult
                {
                    Ok = true,
                    Outcome = LabActionOutcome.Succeeded,
                    TargetKey = stage.Key,
                    ExitCode = 0,
                    Message = $"Stage '{stage.DisplayName}' is awake and ready.",
                    RawOutput = raw,
                    ErrorOutput = response.StandardError,
                    CommandPreview = response.CommandPreview,
                    ExecutedAt = now,
                };
            }

            LabActionOutcome outcome = response.ExitCode == 3 ? LabActionOutcome.Refused : LabActionOutcome.Failed;
            bool ownerHoldInOutput = raw.IndexOf("owner hold", StringComparison.OrdinalIgnoreCase) >= 0;
            return new LabActionResult
            {
                Ok = false,
                Outcome = outcome,
                TargetKey = stage.Key,
                ExitCode = response.ExitCode,
                SkippedOwnerHold = ownerHoldInOutput,
                RetrySuggested = outcome == LabActionOutcome.Failed,
                Message = string.IsNullOrWhiteSpace(raw)
                    ? $"Could not wake stage '{stage.DisplayName}' (exit {response.ExitCode})."
                    : FirstLine(raw),
                RawOutput = raw,
                ErrorOutput = response.StandardError,
                CommandPreview = response.CommandPreview,
                ExecutedAt = now,
            };
        }

        public async Task<LabActionResult> SleepStageAsync(
            string stageNameOrKey,
            LabInventorySnapshot? snapshot = null,
            CancellationToken ct = default)
        {
            DateTimeOffset now = clock();
            LabInventorySnapshot snap = snapshot ?? ReadPassiveSnapshot(now);
            LabTargetCard? stage = FindStageCard(snap, stageNameOrKey);
            if (stage == null)
            {
                return new LabActionResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    TargetKey = stageNameOrKey ?? string.Empty,
                    Message = $"Windows stage '{stageNameOrKey}' was not found in stage.json.",
                    ExecutedAt = now,
                };
            }

            if (stage.Lease != null && stage.Lease.IsOwnerHold)
            {
                return new LabActionResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    TargetKey = stage.Key,
                    SkippedOwnerHold = true,
                    Message = $"Stage '{stage.DisplayName}' is under Owner Hold; leaving it untouched.",
                    ExecutedAt = now,
                };
            }

            if (stage.Lease != null && stage.Lease.Liveness == LabLeaseLiveness.ForeignLive)
            {
                return new LabActionResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Skipped,
                    TargetKey = stage.Key,
                    Message = $"Stage '{stage.DisplayName}' is in use by {FormatLeaseOwner(stage.Lease)}; skipped sleeping.",
                    ExecutedAt = now,
                };
            }

            if (stage.Lease != null && stage.Lease.Liveness == LabLeaseLiveness.Undetermined)
            {
                return new LabActionResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Skipped,
                    TargetKey = stage.Key,
                    Message = $"Stage '{stage.DisplayName}' has a lease with undetermined owner; skipped sleeping to protect active work.",
                    ExecutedAt = now,
                };
            }

            bool useRelease = stage.Lease != null && stage.Lease.Liveness == LabLeaseLiveness.Mine;
            string scriptName;
            string verb;
            var args = new List<string>();
            if (useRelease)
            {
                scriptName = WindowsStageScript;
                verb = "release";
                args.Add("release");
                args.Add("-Stage");
                args.Add(stage.DisplayName);
                AppendStageConfigArg(args);
            }
            else
            {
                scriptName = DeviceLeaseScript;
                verb = "Rest";
                args.Add("-Verb");
                args.Add("Rest");
                args.Add("-Id");
                args.Add(stage.Key);
                args.Add("-Json");
            }

            LabCliResponse response = await InvokeCanonicalAsync(scriptName, verb, args, ct).ConfigureAwait(false);
            string raw = CombineOutput(response);

            if (response.Cancelled)
            {
                return new LabActionResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Cancelled,
                    TargetKey = stage.Key,
                    ExitCode = response.ExitCode,
                    Message = $"Sleep cancelled for stage '{stage.DisplayName}'.",
                    RawOutput = raw,
                    ErrorOutput = response.StandardError,
                    CommandPreview = response.CommandPreview,
                    ExecutedAt = now,
                };
            }

            bool viewerAttached = ContainsViewerNotice(raw);
            if (viewerAttached)
            {
                return new LabActionResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Skipped,
                    TargetKey = stage.Key,
                    ExitCode = response.ExitCode,
                    ViewerAttached = true,
                    Message = $"Stage '{stage.DisplayName}' was left running because a Hyper-V viewer window (vmconnect) is open. Close the viewer window and try again.",
                    RawOutput = raw,
                    ErrorOutput = response.StandardError,
                    CommandPreview = response.CommandPreview,
                    ExecutedAt = now,
                };
            }

            if (raw.IndexOf("is in use, left alone", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                return new LabActionResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Skipped,
                    TargetKey = stage.Key,
                    ExitCode = response.ExitCode,
                    Message = $"Stage '{stage.DisplayName}' is currently leased by another session and was left alone.",
                    RawOutput = raw,
                    ErrorOutput = response.StandardError,
                    CommandPreview = response.CommandPreview,
                    ExecutedAt = now,
                };
            }

            if (response.Success)
            {
                return new LabActionResult
                {
                    Ok = true,
                    Outcome = LabActionOutcome.Succeeded,
                    TargetKey = stage.Key,
                    ExitCode = 0,
                    Message = $"Stage '{stage.DisplayName}' saved to sleep.",
                    RawOutput = raw,
                    ErrorOutput = response.StandardError,
                    CommandPreview = response.CommandPreview,
                    ExecutedAt = now,
                };
            }

            return new LabActionResult
            {
                Ok = false,
                Outcome = response.ExitCode == 3 || response.ExitCode == 4 ? LabActionOutcome.Refused : LabActionOutcome.Failed,
                TargetKey = stage.Key,
                ExitCode = response.ExitCode,
                RetrySuggested = response.ExitCode != 3 && response.ExitCode != 4,
                Message = string.IsNullOrWhiteSpace(raw)
                    ? $"Could not save stage '{stage.DisplayName}' (exit {response.ExitCode})."
                    : FirstLine(raw),
                RawOutput = raw,
                ErrorOutput = response.StandardError,
                CommandPreview = response.CommandPreview,
                ExecutedAt = now,
            };
        }

        public async Task<LabStageHealthResult> CheckStageHealthAsync(
            string stageNameOrKey,
            LabInventorySnapshot? snapshot = null,
            CancellationToken ct = default)
        {
            DateTimeOffset now = clock();
            LabInventorySnapshot snap = snapshot ?? ReadPassiveSnapshot(now);
            LabTargetCard? stage = FindStageCard(snap, stageNameOrKey);
            if (stage == null)
            {
                return new LabStageHealthResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    StageKey = stageNameOrKey ?? string.Empty,
                    StageName = stageNameOrKey ?? string.Empty,
                    Message = $"Windows stage '{stageNameOrKey}' was not found in stage.json.",
                    ExecutedAt = now,
                };
            }

            if (stage.Lease != null && stage.Lease.IsOwnerHold)
            {
                string reasonSuffix = string.IsNullOrWhiteSpace(stage.Lease.Reason)
                    ? string.Empty
                    : $" ({stage.Lease.Reason})";
                return new LabStageHealthResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    StageKey = stage.Key,
                    StageName = stage.DisplayName,
                    SkippedOwnerHold = true,
                    Message = $"Skipped health check for '{stage.DisplayName}': protected by Owner Hold{reasonSuffix}.",
                    ExecutedAt = now,
                };
            }

            var args = new List<string> { "check", "-Stage", stage.DisplayName };
            AppendStageConfigArg(args);

            LabCliResponse response = await InvokeCanonicalAsync(WindowsStageScript, "check", args, ct).ConfigureAwait(false);
            string raw = CombineOutput(response);

            if (response.Cancelled)
            {
                return new LabStageHealthResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Cancelled,
                    StageKey = stage.Key,
                    StageName = stage.DisplayName,
                    ExitCode = response.ExitCode,
                    Message = $"Health check cancelled for stage '{stage.DisplayName}'.",
                    RawOutput = raw,
                    CommandPreview = response.CommandPreview,
                    ExecutedAt = now,
                };
            }

            if (response.ExitCode == 3 || raw.IndexOf("owner hold", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                return new LabStageHealthResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    StageKey = stage.Key,
                    StageName = stage.DisplayName,
                    SkippedOwnerHold = true,
                    ExitCode = response.ExitCode,
                    Message = $"Skipped health check for '{stage.DisplayName}': protected by Owner Hold.",
                    RawOutput = raw,
                    CommandPreview = response.CommandPreview,
                    ExecutedAt = now,
                };
            }

            LabStageProbeMetadata probe = ParseStageHealthOutput(stage.Key, stage.DisplayName, response.ExitCode, raw, now, out bool viewerAttached);
            if (response.ExitCode == 0)
            {
                return new LabStageHealthResult
                {
                    Ok = true,
                    Outcome = LabActionOutcome.Succeeded,
                    StageKey = stage.Key,
                    StageName = stage.DisplayName,
                    IsReady = true,
                    ViewerAttached = viewerAttached,
                    Probe = probe,
                    ExitCode = 0,
                    Message = FormatStageProbeSummary(stage.DisplayName, probe, ready: true),
                    RawOutput = raw,
                    CommandPreview = response.CommandPreview,
                    ExecutedAt = now,
                };
            }

            if (response.ExitCode == 1)
            {
                return new LabStageHealthResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Succeeded,
                    StageKey = stage.Key,
                    StageName = stage.DisplayName,
                    IsReady = false,
                    ViewerAttached = viewerAttached,
                    Probe = probe,
                    ExitCode = 1,
                    Message = FormatStageProbeSummary(stage.DisplayName, probe, ready: false),
                    RawOutput = raw,
                    CommandPreview = response.CommandPreview,
                    ExecutedAt = now,
                };
            }

            return new LabStageHealthResult
            {
                Ok = false,
                Outcome = LabActionOutcome.Failed,
                StageKey = stage.Key,
                StageName = stage.DisplayName,
                IsReady = false,
                ViewerAttached = viewerAttached,
                Probe = probe,
                ExitCode = response.ExitCode,
                Message = string.IsNullOrWhiteSpace(probe.Diagnostic)
                    ? $"Stage '{stage.DisplayName}' is unreachable."
                    : probe.Diagnostic,
                RawOutput = raw,
                CommandPreview = response.CommandPreview,
                ExecutedAt = now,
            };
        }

        public async Task<LabRestAllResult> RestAllIdleTargetsAsync(CancellationToken ct = default)
        {
            DateTimeOffset now = clock();
            var args = new[] { "-Verb", "Rest", "-Json" };
            LabCliResponse response = await InvokeCanonicalAsync(DeviceLeaseScript, "Rest", args, ct).ConfigureAwait(false);
            string raw = CombineOutput(response);

            if (response.Cancelled)
            {
                return new LabRestAllResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Cancelled,
                    ExitCode = response.ExitCode,
                    Message = "Rest All Idle Targets was cancelled.",
                    RawOutput = raw,
                    CommandPreview = response.CommandPreview,
                    ExecutedAt = now,
                };
            }

            ParsedRestOutcome parsed = ParseRestOutput(response.StandardOutput, response.Success);
            var messageParts = new List<string>();
            if (parsed.RestedKeys.Count > 0)
            {
                messageParts.Add($"Rested {parsed.RestedKeys.Count}: {string.Join(", ", parsed.RestedKeys)}");
            }

            if (parsed.SkippedKeys.Count > 0)
            {
                messageParts.Add($"skipped {parsed.SkippedKeys.Count} leased: {string.Join(", ", parsed.SkippedKeys)}");
            }

            if (parsed.ViewerBlockedKeys.Count > 0)
            {
                messageParts.Add($"viewer open on {parsed.ViewerBlockedKeys.Count}: {string.Join(", ", parsed.ViewerBlockedKeys)}");
            }

            if (parsed.FailedKeys.Count > 0)
            {
                messageParts.Add($"failed {parsed.FailedKeys.Count}: {string.Join(", ", parsed.FailedKeys)}");
            }

            string summary = messageParts.Count > 0
                ? string.Join("; ", messageParts) + "."
                : (response.Success ? "No idle virtual stages were available to rest." : FirstLine(raw));

            LabActionOutcome outcome = response.Success && parsed.FailedKeys.Count == 0
                ? LabActionOutcome.Succeeded
                : LabActionOutcome.Failed;

            return new LabRestAllResult
            {
                Ok = response.Success && parsed.FailedKeys.Count == 0,
                Outcome = outcome,
                RestedKeys = parsed.RestedKeys.ToArray(),
                SkippedKeys = parsed.SkippedKeys.ToArray(),
                ViewerBlockedKeys = parsed.ViewerBlockedKeys.ToArray(),
                FailedKeys = parsed.FailedKeys.ToArray(),
                Items = parsed.Items.ToArray(),
                ExitCode = response.ExitCode,
                Message = summary,
                RawOutput = raw,
                CommandPreview = response.CommandPreview,
                ExecutedAt = now,
            };
        }

        public Task<LabApkInstallResult> InstallAndLaunchApkAsync(
            string deviceSerial,
            string apkPath,
            string? packageId = null,
            bool allowOwnerHoldTarget = false,
            LabInventorySnapshot? snapshot = null,
            CancellationToken ct = default)
        {
            return InstallAndLaunchApkAsync(new LabApkInstallRequest
            {
                DeviceSerial = deviceSerial ?? string.Empty,
                ApkPath = apkPath ?? string.Empty,
                PackageId = packageId,
                AllowOwnerHoldTarget = allowOwnerHoldTarget,
            }, snapshot, ct);
        }

        public async Task<LabApkInstallResult> InstallAndLaunchApkAsync(
            LabApkInstallRequest request,
            LabInventorySnapshot? snapshot = null,
            CancellationToken ct = default)
        {
            DateTimeOffset now = clock();
            string serial = (request?.DeviceSerial ?? string.Empty).Trim();
            string apkPath = (request?.ApkPath ?? string.Empty).Trim();
            string packageId = (request?.PackageId ?? string.Empty).Trim();

            if (!LeaseKeyRegex.IsMatch(serial))
            {
                return RefuseApk(serial, apkPath, packageId, "Invalid Android device serial.", now);
            }

            if (string.IsNullOrWhiteSpace(apkPath))
            {
                return RefuseApk(serial, apkPath, packageId, "Select an APK file before installing.", now);
            }

            if (!string.Equals(Path.GetExtension(apkPath), ".apk", StringComparison.OrdinalIgnoreCase))
            {
                return RefuseApk(serial, apkPath, packageId, "Selected file must have an .apk extension.", now);
            }

            string fullApkPath;
            try
            {
                fullApkPath = Path.GetFullPath(apkPath);
            }
            catch (Exception ex) when (ex is ArgumentException || ex is PathTooLongException || ex is NotSupportedException)
            {
                return RefuseApk(serial, apkPath, packageId, "APK path is invalid: " + ex.Message, now);
            }

            if (!File.Exists(fullApkPath))
            {
                return RefuseApk(serial, fullApkPath, packageId, "Selected APK file does not exist: " + fullApkPath, now);
            }

            if (!string.IsNullOrWhiteSpace(packageId) && !AndroidPackageRegex.IsMatch(packageId))
            {
                return RefuseApk(serial, fullApkPath, packageId, $"Android package id '{packageId}' is invalid.", now);
            }

            LabInventorySnapshot snap = snapshot ?? ReadPassiveSnapshot(now);
            LabTargetCard? target = snap.Targets.FirstOrDefault(t =>
                string.Equals(t.Key, serial, StringComparison.OrdinalIgnoreCase));

            if (target == null)
            {
                return RefuseApk(serial, fullApkPath, packageId, $"Android target '{serial}' is not currently listed in lab inventory.", now);
            }

            if (target.Group != LabTargetGroup.AndroidDevices && target.Group != LabTargetGroup.Emulators)
            {
                return RefuseApk(serial, fullApkPath, packageId, $"Target '{serial}' is not an Android device or emulator.", now);
            }

            if (serial.StartsWith("avd:", StringComparison.OrdinalIgnoreCase))
            {
                return RefuseApk(serial, fullApkPath, packageId, $"Emulator '{target.DisplayName}' is not running. Start it before installing an APK.", now);
            }

            if (target.Lease != null && target.Lease.Liveness == LabLeaseLiveness.ForeignLive)
            {
                return RefuseApk(serial, fullApkPath, packageId, $"Target '{serial}' is held by {FormatLeaseOwner(target.Lease)}. Refused APK install.", now);
            }

            if (target.Lease != null && target.Lease.Liveness == LabLeaseLiveness.Undetermined)
            {
                return RefuseApk(serial, fullApkPath, packageId, $"Target '{serial}' has a lease with undetermined owner. Refused APK install.", now);
            }

            bool isOwnerHold = target.Lease != null && target.Lease.IsOwnerHold;
            if (isOwnerHold && !(request?.AllowOwnerHoldTarget ?? false))
            {
                return RefuseApk(serial, fullApkPath, packageId, $"Target '{serial}' is under Owner Hold. Confirm owner install from Lab Manager to proceed.", now);
            }

            if (!isOwnerHold && target.State != LabTargetState.Online)
            {
                return RefuseApk(serial, fullApkPath, packageId, $"Target '{serial}' is {target.State.ToString().ToLowerInvariant()}, not online.", now);
            }

            var installArgs = new List<string>
            {
                "install",
                "-DeviceId",
                serial,
                "-Apk",
                fullApkPath,
                "-Json",
            };

            LabCliResponse installResp = await InvokeCanonicalAsync(AndroidDeviceScript, "install", installArgs, ct).ConfigureAwait(false);
            string installOut = CombineOutput(installResp);

            if (installResp.Cancelled)
            {
                return new LabApkInstallResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Cancelled,
                    DeviceSerial = serial,
                    ApkPath = fullApkPath,
                    PackageId = packageId,
                    InstallExitCode = installResp.ExitCode,
                    Message = "APK install was cancelled.",
                    InstallOutput = installOut,
                    ExecutedAt = now,
                };
            }

            if (!installResp.Success)
            {
                return new LabApkInstallResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Failed,
                    DeviceSerial = serial,
                    ApkPath = fullApkPath,
                    PackageId = packageId,
                    Installed = false,
                    Launched = false,
                    InstallExitCode = installResp.ExitCode,
                    Message = string.IsNullOrWhiteSpace(installOut)
                        ? $"APK install failed on '{serial}' (exit {installResp.ExitCode})."
                        : FirstLine(installOut),
                    InstallOutput = installOut,
                    ExecutedAt = now,
                };
            }

            var startArgs = new List<string>
            {
                "start",
                "-DeviceId",
                serial,
            };
            if (!string.IsNullOrWhiteSpace(packageId))
            {
                startArgs.Add("-Package");
                startArgs.Add(packageId);
            }

            startArgs.Add("-Json");

            LabCliResponse startResp = await InvokeCanonicalAsync(AndroidDeviceScript, "start", startArgs, ct).ConfigureAwait(false);
            string startOut = CombineOutput(startResp);

            if (startResp.Cancelled)
            {
                return new LabApkInstallResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Cancelled,
                    DeviceSerial = serial,
                    ApkPath = fullApkPath,
                    PackageId = packageId,
                    Installed = true,
                    Launched = false,
                    InstallExitCode = installResp.ExitCode,
                    LaunchExitCode = startResp.ExitCode,
                    Message = $"Installed APK on '{serial}', but launch was cancelled.",
                    InstallOutput = installOut,
                    LaunchOutput = startOut,
                    ExecutedAt = now,
                };
            }

            if (!startResp.Success)
            {
                return new LabApkInstallResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Failed,
                    DeviceSerial = serial,
                    ApkPath = fullApkPath,
                    PackageId = packageId,
                    Installed = true,
                    Launched = false,
                    InstallExitCode = installResp.ExitCode,
                    LaunchExitCode = startResp.ExitCode,
                    Message = string.IsNullOrWhiteSpace(startOut)
                        ? $"Installed APK on '{serial}', but launch failed (exit {startResp.ExitCode})."
                        : $"Installed APK, launch failed: {FirstLine(startOut)}",
                    InstallOutput = installOut,
                    LaunchOutput = startOut,
                    ExecutedAt = now,
                };
            }

            return new LabApkInstallResult
            {
                Ok = true,
                Outcome = LabActionOutcome.Succeeded,
                DeviceSerial = serial,
                ApkPath = fullApkPath,
                PackageId = packageId,
                Installed = true,
                Launched = true,
                InstallExitCode = 0,
                LaunchExitCode = 0,
                Message = string.IsNullOrWhiteSpace(packageId)
                    ? $"Installed and launched {Path.GetFileName(fullApkPath)} on '{serial}'."
                    : $"Installed and launched {packageId} on '{serial}'.",
                InstallOutput = installOut,
                LaunchOutput = startOut,
                ExecutedAt = now,
            };
        }

        public async Task<LabAndroidPassiveInput> ProbeAndroidDevicesAsync(CancellationToken ct = default)
        {
            TimeSpan maxTimeout = TimeSpan.FromSeconds(8);
            TimeSpan timeout = options.DefaultCommandTimeout > TimeSpan.Zero && options.DefaultCommandTimeout < maxTimeout
                ? options.DefaultCommandTimeout
                : maxTimeout;

            using var linkedCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            linkedCts.CancelAfter(timeout);

            LabCliResponse resp;
            try
            {
                resp = await InvokeCanonicalAsync(
                    AndroidDeviceScript,
                    "devices",
                    new[] { "devices", "-Json" },
                    linkedCts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
            catch (OperationCanceledException)
            {
                return new LabAndroidPassiveInput
                {
                    AndroidDevicesJson = JsonSerializer.Serialize(new
                    {
                        ok = false,
                        reason = "Timed out listing connected Android devices.",
                    }),
                };
            }
            catch (Exception ex)
            {
                return new LabAndroidPassiveInput
                {
                    AndroidDevicesJson = JsonSerializer.Serialize(new
                    {
                        ok = false,
                        reason = "Could not list connected Android devices: " + ex.Message,
                    }),
                };
            }

            string rawOut = resp.StandardOutput ?? string.Empty;
            string trimmedOut = rawOut.Trim();
            if (resp.ExitCode == 0 && trimmedOut.Length > 0)
            {
                return new LabAndroidPassiveInput
                {
                    AndroidDevicesJson = trimmedOut,
                };
            }

            if (trimmedOut.StartsWith("{", StringComparison.Ordinal))
            {
                return new LabAndroidPassiveInput
                {
                    AndroidDevicesJson = trimmedOut,
                };
            }

            string cleanErr = StripAnsi(resp.StandardError ?? string.Empty).Trim();
            string cleanOut = StripAnsi(rawOut).Trim();
            string combined = string.IsNullOrWhiteSpace(cleanErr)
                ? cleanOut
                : (string.IsNullOrWhiteSpace(cleanOut) ? cleanErr : cleanErr + " " + cleanOut);

            if (combined.IndexOf("adb", StringComparison.OrdinalIgnoreCase) >= 0 &&
                (combined.IndexOf("not found", StringComparison.OrdinalIgnoreCase) >= 0 ||
                 combined.IndexOf("missing", StringComparison.OrdinalIgnoreCase) >= 0 ||
                 combined.IndexOf("not recognized", StringComparison.OrdinalIgnoreCase) >= 0 ||
                 combined.IndexOf("cannot find", StringComparison.OrdinalIgnoreCase) >= 0))
            {
                return new LabAndroidPassiveInput
                {
                    AdbMissing = true,
                };
            }

            string detail = FirstLine(combined);
            if (!string.IsNullOrWhiteSpace(detail))
            {
                return new LabAndroidPassiveInput
                {
                    AndroidDevicesJson = JsonSerializer.Serialize(new
                    {
                        ok = false,
                        reason = detail,
                    }),
                };
            }

            return new LabAndroidPassiveInput();
        }

        private Task<LabCliResponse> InvokeCanonicalAsync(
            string scriptName,
            string verb,
            IReadOnlyList<string> args,
            CancellationToken ct)
        {
            if (!AllowedScriptVerbs.TryGetValue(scriptName, out HashSet<string>? allowedVerbs) ||
                !allowedVerbs.Contains(verb))
            {
                return Task.FromResult(new LabCliResponse
                {
                    ExitCode = 2,
                    StandardError = $"Refused disallowed lab command '{scriptName} {verb}'.",
                });
            }

            string scriptPath = ResolveScriptPath(scriptName);
            var req = new LabCliRequest
            {
                ScriptPath = scriptPath,
                ScriptName = scriptName,
                WorkingDirectory = portfolioRoot,
                PortfolioRoot = portfolioRoot,
                StageConfigPath = options.StageConfigPath ?? string.Empty,
                CallerSessionId = options.CurrentSessionId ?? string.Empty,
                CallerHolder = options.CurrentHolder ?? string.Empty,
                Arguments = args,
                Timeout = options.DefaultCommandTimeout,
            };

            return cliRunner.RunAsync(req, ct);
        }

        private string ResolveScriptPath(string scriptName)
        {
            if (!string.IsNullOrWhiteSpace(options.DevicesScriptsDir))
            {
                return Path.Combine(options.DevicesScriptsDir, scriptName);
            }

            string baseDir = AppContext.BaseDirectory;
            string[] candidates =
            {
                Path.GetFullPath(Path.Combine(baseDir, "..", "..", "..", "..", "..", "devices", scriptName)),
                Path.GetFullPath(Path.Combine(Environment.CurrentDirectory, "tools", "harness", "devices", scriptName)),
            };
            foreach (string candidate in candidates)
            {
                if (File.Exists(candidate))
                {
                    return candidate;
                }
            }

            return Path.Combine(Environment.CurrentDirectory, "tools", "harness", "devices", scriptName);
        }

        private LabInventorySnapshot ReadPassiveSnapshot(DateTimeOffset now)
        {
            return reader.Read(portfolioRoot, new LabInventoryReadOptions
            {
                StageConfigPath = options.StageConfigPath,
                CurrentSessionId = options.CurrentSessionId,
                CurrentHolder = options.CurrentHolder,
                Now = now,
                IsProcessAlive = options.IsProcessAlive,
                GetTranscriptLastWrite = options.GetTranscriptLastWrite,
            });
        }

        private LabLeaseInfo? FindLeaseForKey(string key, DateTimeOffset now)
        {
            LabInventorySnapshot snap = ReadPassiveSnapshot(now);
            return snap.AllLeases.FirstOrDefault(l =>
                string.Equals(l.Key, key, StringComparison.OrdinalIgnoreCase));
        }

        private static LabTargetCard? FindStageCard(LabInventorySnapshot snap, string? stageNameOrKey)
        {
            if (string.IsNullOrWhiteSpace(stageNameOrKey))
            {
                return null;
            }

            string needle = stageNameOrKey.Trim();
            return snap.Targets.FirstOrDefault(t =>
                t.Group == LabTargetGroup.WindowsStages &&
                (string.Equals(t.Key, needle, StringComparison.OrdinalIgnoreCase) ||
                 string.Equals(t.DisplayName, needle, StringComparison.OrdinalIgnoreCase) ||
                 string.Equals(t.SshAlias, needle, StringComparison.OrdinalIgnoreCase) ||
                 string.Equals(t.VmName, needle, StringComparison.OrdinalIgnoreCase)));
        }

        private void AppendStageConfigArg(List<string> args)
        {
            if (!string.IsNullOrWhiteSpace(options.StageConfigPath))
            {
                args.Add("-Config");
                args.Add(options.StageConfigPath.Trim());
            }
        }

        private static string ResolveLeaseFilePath(string devicesDir, string key)
        {
            string fileName = key.Replace(':', '_') + ".json";
            string fullDir = Path.GetFullPath(devicesDir);
            string fullPath = Path.GetFullPath(Path.Combine(fullDir, fileName));
            string prefix = fullDir.EndsWith(Path.DirectorySeparatorChar)
                ? fullDir
                : fullDir + Path.DirectorySeparatorChar;
            return fullPath.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)
                ? fullPath
                : string.Empty;
        }

        private static LabApkInstallResult RefuseApk(
            string serial,
            string apkPath,
            string packageId,
            string message,
            DateTimeOffset now)
        {
            return new LabApkInstallResult
            {
                Ok = false,
                Outcome = LabActionOutcome.Refused,
                DeviceSerial = serial,
                ApkPath = apkPath,
                PackageId = packageId,
                Message = message,
                ExecutedAt = now,
            };
        }

        private static string FormatLeaseOwner(LabLeaseInfo lease)
        {
            string session = string.IsNullOrWhiteSpace(lease.SessionId)
                ? "unknown session"
                : (lease.SessionId.Length > 8 ? lease.SessionId.Substring(0, 8) : lease.SessionId);
            string project = string.IsNullOrWhiteSpace(lease.Project) ? string.Empty : $" ({lease.Project})";
            string reason = string.IsNullOrWhiteSpace(lease.Reason) ? string.Empty : $" - '{lease.Reason}'";
            return $"session {session}{project}{reason}";
        }

        private static List<string> ParseSweptKeys(string stdout)
        {
            var keys = new List<string>();
            if (string.IsNullOrWhiteSpace(stdout))
            {
                return keys;
            }

            string trimmed = stdout.Trim();
            try
            {
                using JsonDocument doc = JsonDocument.Parse(trimmed);
                if (doc.RootElement.ValueKind == JsonValueKind.Object &&
                    LabFileIo.TryGetProperty(doc.RootElement, "removed", out JsonElement removedEl))
                {
                    AddStringOrArray(keys, removedEl);
                    return keys;
                }
            }
            catch (JsonException)
            {
                // Fall back to line parsing below.
            }

            Match match = Regex.Match(trimmed, @"swept\s+\d+\s+stale\s+lease\(s\):\s*(.+)$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
            if (match.Success)
            {
                foreach (string part in match.Groups[1].Value.Split(',', StringSplitOptions.RemoveEmptyEntries))
                {
                    string key = part.Trim().TrimEnd('.');
                    if (key.Length > 0)
                    {
                        keys.Add(key);
                    }
                }
            }

            return keys;
        }

        private sealed class ParsedRestOutcome
        {
            public List<string> RestedKeys { get; } = new List<string>();
            public List<string> SkippedKeys { get; } = new List<string>();
            public List<string> ViewerBlockedKeys { get; } = new List<string>();
            public List<string> FailedKeys { get; } = new List<string>();
            public List<LabRestTargetItem> Items { get; } = new List<LabRestTargetItem>();
        }

        private static ParsedRestOutcome ParseRestOutput(string stdout, bool exitOk)
        {
            var parsed = new ParsedRestOutcome();
            var rawLines = new List<string>();

            if (!string.IsNullOrWhiteSpace(stdout))
            {
                string trimmed = stdout.Trim();
                bool parsedJson = false;
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(trimmed);
                    if (doc.RootElement.ValueKind == JsonValueKind.Object &&
                        LabFileIo.TryGetProperty(doc.RootElement, "rested", out JsonElement restedEl))
                    {
                        AddStringOrArray(rawLines, restedEl);
                        parsedJson = true;
                    }
                }
                catch (JsonException)
                {
                    // Fall back to plain-text lines.
                }

                if (!parsedJson)
                {
                    foreach (string line in trimmed.Split(new[] { "\r\n", "\n" }, StringSplitOptions.RemoveEmptyEntries))
                    {
                        rawLines.Add(line.Trim());
                    }
                }
            }

            foreach (string line in rawLines)
            {
                if (string.IsNullOrWhiteSpace(line))
                {
                    continue;
                }

                Match match = RestKeyRegex.Match(line);
                if (!match.Success)
                {
                    continue;
                }

                string key = match.Groups["key"].Value;
                string detail = match.Groups["detail"].Value.Trim();

                if (detail.IndexOf("in use, left alone", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    parsed.SkippedKeys.Add(key);
                    parsed.Items.Add(new LabRestTargetItem
                    {
                        TargetKey = key,
                        SkippedLeased = true,
                        Detail = detail,
                    });
                }
                else if (ContainsViewerNotice(detail))
                {
                    parsed.ViewerBlockedKeys.Add(key);
                    parsed.Items.Add(new LabRestTargetItem
                    {
                        TargetKey = key,
                        ViewerAttached = true,
                        Detail = detail,
                    });
                }
                else if (detail.IndexOf("asleep", StringComparison.OrdinalIgnoreCase) >= 0 ||
                         detail.IndexOf("shut down", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    parsed.RestedKeys.Add(key);
                    parsed.Items.Add(new LabRestTargetItem
                    {
                        TargetKey = key,
                        Rested = true,
                        Detail = detail,
                    });
                }
                else if (detail.IndexOf("left running", StringComparison.OrdinalIgnoreCase) >= 0 ||
                         !exitOk)
                {
                    parsed.FailedKeys.Add(key);
                    parsed.Items.Add(new LabRestTargetItem
                    {
                        TargetKey = key,
                        Detail = detail,
                    });
                }
                else
                {
                    parsed.RestedKeys.Add(key);
                    parsed.Items.Add(new LabRestTargetItem
                    {
                        TargetKey = key,
                        Rested = true,
                        Detail = detail,
                    });
                }
            }

            return parsed;
        }

        private static LabStageProbeMetadata ParseStageHealthOutput(
            string stageKey,
            string stageName,
            int exitCode,
            string raw,
            DateTimeOffset now,
            out bool viewerAttached)
        {
            viewerAttached = false;
            string resolution = string.Empty;
            string displayScale = string.Empty;
            string freeDisk = string.Empty;
            string diagnostic = string.Empty;
            LabTargetState observedState;

            string[] lines = string.IsNullOrWhiteSpace(raw)
                ? Array.Empty<string>()
                : raw.Split(new[] { "\r\n", "\n" }, StringSplitOptions.RemoveEmptyEntries);

            foreach (string line in lines)
            {
                Match m = StageLineRegex.Match(line);
                if (m.Success)
                {
                    resolution = m.Groups["w"].Value + "x" + m.Groups["h"].Value;
                    displayScale = m.Groups["scale"].Value + "%";
                    freeDisk = m.Groups["free"].Value.Replace(',', '.') + " GB";
                    if (m.Groups["rest"].Value.IndexOf("viewer attached", StringComparison.OrdinalIgnoreCase) >= 0)
                    {
                        viewerAttached = true;
                    }
                }
                else if (line.IndexOf("not ready:", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    diagnostic = line.Trim();
                }
                else if (line.IndexOf("unreachable", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    diagnostic = line.Trim();
                }
                else if (ContainsViewerNotice(line))
                {
                    viewerAttached = true;
                }
            }

            if (exitCode == 0)
            {
                observedState = LabTargetState.Running;
                if (string.IsNullOrWhiteSpace(diagnostic))
                {
                    diagnostic = "Ready.";
                }
            }
            else if (exitCode == 1)
            {
                observedState = LabTargetState.Running;
                if (string.IsNullOrWhiteSpace(diagnostic))
                {
                    diagnostic = $"Stage '{stageName}' responded, but is not ready.";
                }
            }
            else
            {
                observedState = LabTargetState.Unreachable;
                if (string.IsNullOrWhiteSpace(diagnostic))
                {
                    diagnostic = string.IsNullOrWhiteSpace(raw)
                        ? $"Stage '{stageName}' is unreachable."
                        : FirstLine(raw);
                }
            }

            return new LabStageProbeMetadata
            {
                StageKey = stageKey,
                ObservedState = observedState,
                Resolution = resolution,
                DisplayScale = displayScale,
                FreeDiskText = freeDisk,
                Diagnostic = diagnostic,
                ProbedAt = now,
            };
        }

        private static string FormatStageProbeSummary(string stageName, LabStageProbeMetadata probe, bool ready)
        {
            var details = new List<string>();
            if (!string.IsNullOrWhiteSpace(probe.Resolution))
            {
                details.Add(probe.Resolution);
            }

            if (!string.IsNullOrWhiteSpace(probe.DisplayScale))
            {
                details.Add(probe.DisplayScale);
            }

            if (!string.IsNullOrWhiteSpace(probe.FreeDiskText))
            {
                details.Add(probe.FreeDiskText + " free");
            }

            string spec = details.Count > 0 ? " (" + string.Join(", ", details) + ")" : string.Empty;
            return ready
                ? $"Stage '{stageName}' is ready{spec}."
                : $"Stage '{stageName}' is reachable but not ready{spec}: {probe.Diagnostic}";
        }

        private static bool ContainsViewerNotice(string text)
        {
            if (string.IsNullOrWhiteSpace(text))
            {
                return false;
            }

            return text.IndexOf("Hyper-V window shows", StringComparison.OrdinalIgnoreCase) >= 0 ||
                   text.IndexOf("viewer", StringComparison.OrdinalIgnoreCase) >= 0;
        }

        private static void AddStringOrArray(List<string> target, JsonElement element)
        {
            if (element.ValueKind == JsonValueKind.String)
            {
                string val = element.GetString() ?? string.Empty;
                if (!string.IsNullOrWhiteSpace(val))
                {
                    target.Add(val.Trim());
                }
            }
            else if (element.ValueKind == JsonValueKind.Array)
            {
                foreach (JsonElement item in element.EnumerateArray())
                {
                    if (item.ValueKind == JsonValueKind.String)
                    {
                        string val = item.GetString() ?? string.Empty;
                        if (!string.IsNullOrWhiteSpace(val))
                        {
                            target.Add(val.Trim());
                        }
                    }
                }
            }
        }

        private static string CombineOutput(LabCliResponse response)
        {
            if (string.IsNullOrWhiteSpace(response.StandardOutput))
            {
                return StripAnsi(response.StandardError ?? string.Empty).Trim();
            }

            if (string.IsNullOrWhiteSpace(response.StandardError))
            {
                return StripAnsi(response.StandardOutput).Trim();
            }

            return StripAnsi(response.StandardOutput).Trim() + "\n" + StripAnsi(response.StandardError).Trim();
        }

        private static string FirstLine(string text)
        {
            if (string.IsNullOrWhiteSpace(text))
            {
                return string.Empty;
            }

            int idx = text.IndexOfAny(new[] { '\r', '\n' });
            return (idx >= 0 ? text.Substring(0, idx) : text).Trim();
        }

        private static void TryDeleteFile(string path)
        {
            try
            {
                if (File.Exists(path))
                {
                    File.Delete(path);
                }
            }
            catch (Exception)
            {
                // Best-effort temp cleanup.
            }
        }

        internal static string StripAnsi(string text)
        {
            if (string.IsNullOrEmpty(text) || text.IndexOf('\x1B') < 0)
            {
                return text ?? string.Empty;
            }

            return AnsiEscapeRegex.Replace(text, string.Empty);
        }

        internal static string BuildCommandPreview(string scriptPath, IReadOnlyList<string>? arguments)
        {
            var sb = new StringBuilder();
            sb.Append("pwsh -NoProfile -File ");
            sb.Append(scriptPath);
            if (arguments != null)
            {
                for (int i = 0; i < arguments.Count; i++)
                {
                    string arg = arguments[i] ?? string.Empty;
                    if (arg.Length == 0)
                    {
                        continue;
                    }

                    sb.Append(' ');
                    sb.Append(arg.IndexOf(' ') >= 0 ? string.Concat("\"", arg, "\"") : arg);
                }
            }

            return sb.ToString();
        }
    }
}
