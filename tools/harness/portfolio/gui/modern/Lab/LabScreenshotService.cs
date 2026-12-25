#nullable enable
// CANONR-1050 (child 3/5 of CANONR-0940): non-waking screenshot capture service with
// single-flight per-target guards, bounded temp-file pruning, ImageMetadataReader parsing,
// and atomic SaveImageToFile / shared-read helpers.
// Pure .NET: zero WPF, zero network/sockets, zero direct Process.Start calls, zero product literals.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Surfaces;

namespace PQShell.Modern.Lab
{
    /// <summary>Configuration options for <see cref="LabScreenshotService"/>.</summary>
    public sealed class LabScreenshotServiceOptions
    {
        public string PortfolioRoot { get; init; } = string.Empty;
        public string DevicesScriptsDir { get; init; } = string.Empty;
        public string? StageConfigPath { get; init; }
        public string? CurrentSessionId { get; init; }
        public string? CurrentHolder { get; init; }
        public string? TempShotsRoot { get; init; }
        public Func<DateTimeOffset>? Clock { get; init; }
        public TimeSpan CaptureTimeout { get; init; } = TimeSpan.FromSeconds(45);
    }

    /// <summary>Structured result returned by <see cref="LabScreenshotService.CaptureAsync"/>.</summary>
    public sealed class LabScreenshotResult
    {
        public bool Ok { get; init; }
        public string TargetKey { get; init; } = string.Empty;
        public string ImagePath { get; init; } = string.Empty;
        public ImageMetadata? Metadata { get; init; }
        public DateTimeOffset CapturedAt { get; init; }
        public string ErrorMessage { get; init; } = string.Empty;
        public bool RetrySuggested { get; init; }
        public LabTargetState? ObservedTargetState { get; init; }
        public bool AlreadyInFlight { get; init; }
        public bool Cancelled { get; init; }
        public bool SecureWindow { get; init; }
        public string CommandPreview { get; init; } = string.Empty;
        public int ExitCode { get; init; }
    }

    /// <summary>Structured result returned by <see cref="LabScreenshotService.SaveImageToFile"/>.</summary>
    public sealed class LabImageSaveResult
    {
        public bool Ok { get; init; }
        public string SourcePath { get; init; } = string.Empty;
        public string DestinationPath { get; init; } = string.Empty;
        public long BytesCopied { get; init; }
        public string Message { get; init; } = string.Empty;
    }

    /// <summary>Structured result returned by <see cref="LabPreviewController.CopyLatestImage"/>.</summary>
    public sealed class LabImageCopyResult
    {
        public bool Ok { get; init; }
        public string ImagePath { get; init; } = string.Empty;
        public ImageMetadata? Metadata { get; init; }
        public string Message { get; init; } = string.Empty;
    }

    /// <summary>
    /// Strictly non-waking screenshot capture service delegating Windows stage shots to
    /// <c>windows-stage.ps1 shot</c> and Android captures to <c>android-device.ps1 picture</c>
    /// via an injectable <see cref="ILabCliRunner"/>.
    /// </summary>
    public sealed class LabScreenshotService : IDisposable
    {
        public const string DefaultTempFolderName = "pqshell-lab-shots";
        private const int MaxSafeKeyLength = 64;

        private static readonly Regex UnsafePathCharRegex = new Regex(
            @"[^A-Za-z0-9_.-]+",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private readonly object gate = new object();
        private readonly LabScreenshotServiceOptions options;
        private readonly ILabCliRunner cliRunner;
        private readonly Func<DateTimeOffset> clock;
        private readonly string tempShotsRoot;
        private readonly string tempShotsRootPrefix;
        private readonly HashSet<string> inFlightTargets = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, string> latestFileByTarget = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

        private long captureSequence;
        private int disposed;

        public LabScreenshotService(
            LabScreenshotServiceOptions? options = null,
            ILabCliRunner? cliRunner = null)
        {
            this.options = options ?? new LabScreenshotServiceOptions();
            this.cliRunner = cliRunner ?? new ProcessLabCliRunner();
            clock = this.options.Clock ?? (() => DateTimeOffset.Now);

            string rawRoot = string.IsNullOrWhiteSpace(this.options.TempShotsRoot)
                ? Path.Combine(Path.GetTempPath(), DefaultTempFolderName)
                : this.options.TempShotsRoot.Trim();

            tempShotsRoot = Path.GetFullPath(rawRoot);
            tempShotsRootPrefix = tempShotsRoot.EndsWith(Path.DirectorySeparatorChar)
                ? tempShotsRoot
                : tempShotsRoot + Path.DirectorySeparatorChar;
        }

        public string TempShotsRoot => tempShotsRoot;

        public Task<LabScreenshotResult> CaptureAsync(
            LabTargetCard target,
            CancellationToken ct = default)
        {
            return CaptureAsync(target, isManualOwnerCapture: false, ct);
        }

        public async Task<LabScreenshotResult> CaptureAsync(
            LabTargetCard target,
            bool isManualOwnerCapture,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            DateTimeOffset now = clock();

            if (target == null || string.IsNullOrWhiteSpace(target.Key))
            {
                return FailResult(string.Empty, "No target was selected for screenshot capture.", now, retrySuggested: false);
            }

            string key = target.Key.Trim();

            if (ct.IsCancellationRequested)
            {
                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = now,
                    Cancelled = true,
                    ErrorMessage = "Screenshot capture was cancelled.",
                    RetrySuggested = false,
                };
            }

            if (!target.SupportsScreenshot || target.Group == LabTargetGroup.BrowserProfiles)
            {
                return FailResult(
                    key,
                    $"Target '{DisplayTargetName(target)}' does not support live screenshot capture.",
                    now,
                    retrySuggested: false);
            }

            if (target.State == LabTargetState.Sleeping)
            {
                return FailResult(
                    key,
                    $"Target '{DisplayTargetName(target)}' is sleeping. Screenshot capture never wakes sleeping VMs automatically; wake it first to capture a screen.",
                    now,
                    retrySuggested: false,
                    observedState: LabTargetState.Sleeping);
            }

            if (target.State == LabTargetState.Offline)
            {
                return FailResult(
                    key,
                    $"Target '{DisplayTargetName(target)}' is offline. Check the cable or connection and try again.",
                    now,
                    retrySuggested: true,
                    observedState: LabTargetState.Offline);
            }

            if (target.State == LabTargetState.Unreachable)
            {
                return FailResult(
                    key,
                    $"Target '{DisplayTargetName(target)}' is unreachable. Confirm it is running and connected, then retry.",
                    now,
                    retrySuggested: true,
                    observedState: LabTargetState.Unreachable);
            }

            if (key.StartsWith("avd:", StringComparison.OrdinalIgnoreCase))
            {
                return FailResult(
                    key,
                    $"Emulator '{DisplayTargetName(target)}' is not running. Start it before capturing a screenshot.",
                    now,
                    retrySuggested: false,
                    observedState: LabTargetState.Offline);
            }

            bool isOwnerHeld = target.State == LabTargetState.OwnerHeld ||
                               (target.Lease != null && target.Lease.IsOwnerHold);
            if (isOwnerHeld && !isManualOwnerCapture)
            {
                string holdReason = target.Lease != null && !string.IsNullOrWhiteSpace(target.Lease.Reason)
                    ? target.Lease.Reason
                    : LabControlService.DefaultOwnerHoldReason;
                return FailResult(
                    key,
                    $"Target '{DisplayTargetName(target)}' is under Owner Hold ({holdReason}). Automated screenshot capture is skipped.",
                    now,
                    retrySuggested: false,
                    observedState: LabTargetState.OwnerHeld);
            }

            if (!TryAcquireInFlight(key))
            {
                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = now,
                    AlreadyInFlight = true,
                    ErrorMessage = $"A screenshot capture for '{DisplayTargetName(target)}' is already running.",
                    RetrySuggested = false,
                };
            }

            try
            {
                if (target.Group == LabTargetGroup.WindowsStages)
                {
                    return await CaptureWindowsStageAsync(target, key, now, ct).ConfigureAwait(false);
                }

                if (target.Group == LabTargetGroup.AndroidDevices || target.Group == LabTargetGroup.Emulators)
                {
                    return await CaptureAndroidTargetAsync(target, key, now, ct).ConfigureAwait(false);
                }

                return FailResult(
                    key,
                    $"Unsupported target group '{target.Group}' for screenshot capture.",
                    now,
                    retrySuggested: false);
            }
            catch (OperationCanceledException)
            {
                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = clock(),
                    Cancelled = true,
                    ErrorMessage = "Screenshot capture was cancelled.",
                    RetrySuggested = false,
                };
            }
            finally
            {
                ReleaseInFlight(key);
            }
        }

        private async Task<LabScreenshotResult> CaptureWindowsStageAsync(
            LabTargetCard target,
            string key,
            DateTimeOffset now,
            CancellationToken ct)
        {
            string stageArg = ResolveStageName(target, key);
            string targetDir = ResolveTargetTempDir(key);
            EnsureDirectory(targetDir);

            long seq = Interlocked.Increment(ref captureSequence);
            string stamp = now.ToString("yyyyMMdd-HHmmss-fff", CultureInfo.InvariantCulture);
            string tempPngPath = Path.Combine(targetDir, $"shot_{stamp}_{seq}.png");
            string scriptPath = ResolveScriptPath(LabControlService.WindowsStageScript);

            var args = new List<string>
            {
                "shot",
                "-Stage",
                stageArg,
                "-Out",
                tempPngPath,
            };
            if (!string.IsNullOrWhiteSpace(options.StageConfigPath))
            {
                args.Add("-Config");
                args.Add(options.StageConfigPath.Trim());
            }

            string preview = LabControlService.BuildCommandPreview(scriptPath, args);
            LabCliResponse resp = await cliRunner.RunAsync(BuildRequest(scriptPath, LabControlService.WindowsStageScript, args), ct).ConfigureAwait(false);
            string commandPreview = string.IsNullOrWhiteSpace(resp.CommandPreview) ? preview : resp.CommandPreview;
            string combined = CombineOutput(resp);

            if (resp.Cancelled)
            {
                TryDeleteOwnedFile(tempPngPath);
                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = clock(),
                    Cancelled = true,
                    ExitCode = resp.ExitCode,
                    CommandPreview = commandPreview,
                    ErrorMessage = "Screenshot capture was cancelled.",
                    RetrySuggested = false,
                };
            }

            if (resp.TimedOut)
            {
                TryDeleteOwnedFile(tempPngPath);
                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = clock(),
                    ExitCode = resp.ExitCode,
                    CommandPreview = commandPreview,
                    ObservedTargetState = LabTargetState.Unreachable,
                    ErrorMessage = $"Screenshot capture for stage '{stageArg}' timed out.",
                    RetrySuggested = true,
                };
            }

            if (!resp.Success)
            {
                TryDeleteOwnedFile(tempPngPath);
                return MapStageFailure(key, stageArg, resp.ExitCode, combined, commandPreview, clock());
            }

            if (!IsNonEmptyFile(tempPngPath))
            {
                TryDeleteOwnedFile(tempPngPath);
                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = clock(),
                    ExitCode = resp.ExitCode,
                    CommandPreview = commandPreview,
                    ErrorMessage = string.IsNullOrWhiteSpace(combined)
                        ? $"Stage '{stageArg}' completed without producing a screenshot PNG."
                        : FirstLine(combined),
                    RetrySuggested = true,
                };
            }

            return FinalizeCapture(key, tempPngPath, targetDir, resp.ExitCode, commandPreview, secureWindow: false);
        }

        private async Task<LabScreenshotResult> CaptureAndroidTargetAsync(
            LabTargetCard target,
            string key,
            DateTimeOffset now,
            CancellationToken ct)
        {
            string targetDir = ResolveTargetTempDir(key);
            EnsureDirectory(targetDir);
            string scriptPath = ResolveScriptPath(LabControlService.AndroidDeviceScript);

            var args = new List<string>
            {
                "picture",
                "-DeviceId",
                key,
                "-OutDir",
                targetDir,
                "-Json",
            };

            string preview = LabControlService.BuildCommandPreview(scriptPath, args);
            LabCliResponse resp = await cliRunner.RunAsync(BuildRequest(scriptPath, LabControlService.AndroidDeviceScript, args), ct).ConfigureAwait(false);
            string commandPreview = string.IsNullOrWhiteSpace(resp.CommandPreview) ? preview : resp.CommandPreview;
            string stdout = LabControlService.StripAnsi(resp.StandardOutput ?? string.Empty).Trim();
            string stderr = LabControlService.StripAnsi(resp.StandardError ?? string.Empty).Trim();

            if (resp.Cancelled)
            {
                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = clock(),
                    Cancelled = true,
                    ExitCode = resp.ExitCode,
                    CommandPreview = commandPreview,
                    ErrorMessage = "Screenshot capture was cancelled.",
                    RetrySuggested = false,
                };
            }

            if (resp.TimedOut)
            {
                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = clock(),
                    ExitCode = resp.ExitCode,
                    CommandPreview = commandPreview,
                    ObservedTargetState = LabTargetState.Unreachable,
                    ErrorMessage = $"Screenshot capture for '{DisplayTargetName(target)}' timed out.",
                    RetrySuggested = true,
                };
            }

            string parsedFile = string.Empty;
            string parsedReason = string.Empty;
            bool parsedOk = resp.Success;
            bool secureWindow = false;
            bool jsonParsed = TryParseAndroidPictureJson(stdout, out parsedOk, out parsedFile, out parsedReason, out secureWindow);

            if (!resp.Success || (jsonParsed && !parsedOk))
            {
                string message = !string.IsNullOrWhiteSpace(parsedReason)
                    ? parsedReason
                    : (!string.IsNullOrWhiteSpace(stderr) ? FirstLine(stderr) : FirstLine(stdout));
                if (string.IsNullOrWhiteSpace(message))
                {
                    message = $"Screenshot capture failed on '{DisplayTargetName(target)}' (exit {resp.ExitCode}).";
                }

                LabTargetState? observed = null;
                bool retrySuggested = true;

                if (resp.ExitCode == 2 ||
                    message.IndexOf("offline", StringComparison.OrdinalIgnoreCase) >= 0 ||
                    message.IndexOf("no online device", StringComparison.OrdinalIgnoreCase) >= 0 ||
                    message.IndexOf("not found", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    observed = LabTargetState.Offline;
                }
                else if (resp.ExitCode == 3)
                {
                    retrySuggested = true;
                }

                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = clock(),
                    ExitCode = resp.ExitCode,
                    CommandPreview = commandPreview,
                    ObservedTargetState = observed,
                    SecureWindow = secureWindow,
                    ErrorMessage = message,
                    RetrySuggested = retrySuggested,
                };
            }

            if (secureWindow && (string.IsNullOrWhiteSpace(parsedFile) || !IsNonEmptyFile(parsedFile)))
            {
                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = clock(),
                    ExitCode = resp.ExitCode,
                    CommandPreview = commandPreview,
                    SecureWindow = true,
                    ErrorMessage = $"The active screen on '{DisplayTargetName(target)}' is protected (FLAG_SECURE) and cannot be captured.",
                    RetrySuggested = false,
                };
            }

            if (string.IsNullOrWhiteSpace(parsedFile) || !IsNonEmptyFile(parsedFile))
            {
                if (!string.IsNullOrWhiteSpace(parsedFile))
                {
                    TryDeleteOwnedFile(parsedFile);
                }

                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = clock(),
                    ExitCode = resp.ExitCode,
                    CommandPreview = commandPreview,
                    ErrorMessage = $"Device '{DisplayTargetName(target)}' did not return a valid screenshot PNG.",
                    RetrySuggested = true,
                };
            }

            return FinalizeCapture(key, parsedFile, targetDir, resp.ExitCode, commandPreview, secureWindow);
        }

        private LabScreenshotResult FinalizeCapture(
            string key,
            string imagePath,
            string targetDir,
            int exitCode,
            string commandPreview,
            bool secureWindow)
        {
            string fullPath = Path.GetFullPath(imagePath);
            ImageMetadata metadata;
            try
            {
                metadata = ImageMetadataReader.ReadFromFile(fullPath);
            }
            catch (Exception ex)
            {
                TryDeleteOwnedFile(fullPath);
                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = clock(),
                    ExitCode = exitCode,
                    CommandPreview = commandPreview,
                    ErrorMessage = $"Captured screenshot could not be read: {ex.Message}",
                    RetrySuggested = true,
                };
            }

            DateTimeOffset capturedAt = clock();
            if (IsPathInsideTempRoot(fullPath))
            {
                lock (gate)
                {
                    latestFileByTarget[key] = fullPath;
                }

                PruneDirectoryExcept(targetDir, fullPath);
            }

            return new LabScreenshotResult
            {
                Ok = true,
                TargetKey = key,
                ImagePath = fullPath,
                Metadata = metadata,
                CapturedAt = capturedAt,
                ExitCode = exitCode,
                CommandPreview = commandPreview,
                SecureWindow = secureWindow,
                ErrorMessage = string.Empty,
                RetrySuggested = false,
            };
        }

        /// <summary>
        /// Deletes old screenshot files under <see cref="TempShotsRoot"/>. By default retains the latest
        /// capture per target; pass <paramref name="removeLatest"/> = true to clear all managed temp files.
        /// </summary>
        public int PruneTempFiles(bool removeLatest = false)
        {
            if (!Directory.Exists(tempShotsRoot))
            {
                if (removeLatest)
                {
                    lock (gate)
                    {
                        latestFileByTarget.Clear();
                    }
                }

                return 0;
            }

            HashSet<string> keep;
            lock (gate)
            {
                if (removeLatest)
                {
                    latestFileByTarget.Clear();
                    keep = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                }
                else
                {
                    keep = new HashSet<string>(latestFileByTarget.Values, StringComparer.OrdinalIgnoreCase);
                }
            }

            int deleted = 0;
            try
            {
                foreach (string file in Directory.EnumerateFiles(tempShotsRoot, "*", SearchOption.AllDirectories))
                {
                    string full = Path.GetFullPath(file);
                    if (!IsPathInsideTempRoot(full) || keep.Contains(full))
                    {
                        continue;
                    }

                    if (TryDeleteOwnedFile(full))
                    {
                        deleted++;
                    }
                }

                if (removeLatest)
                {
                    foreach (string dir in Directory.EnumerateDirectories(tempShotsRoot, "*", SearchOption.AllDirectories))
                    {
                        TryDeleteEmptyDirectory(dir);
                    }
                }
            }
            catch (Exception)
            {
                // Best-effort bounded temp cleanup.
            }

            return deleted;
        }

        /// <summary>
        /// Atomically copies a captured PNG to a user-selected destination path ending with <c>.png</c>.
        /// </summary>
        public static LabImageSaveResult SaveImageToFile(string sourcePath, string destinationPath)
        {
            if (string.IsNullOrWhiteSpace(sourcePath))
            {
                return new LabImageSaveResult
                {
                    Ok = false,
                    SourcePath = sourcePath ?? string.Empty,
                    DestinationPath = destinationPath ?? string.Empty,
                    Message = "No screenshot file is available to save.",
                };
            }

            if (string.IsNullOrWhiteSpace(destinationPath))
            {
                return new LabImageSaveResult
                {
                    Ok = false,
                    SourcePath = sourcePath,
                    DestinationPath = destinationPath ?? string.Empty,
                    Message = "Choose a destination path ending in .png.",
                };
            }

            string sourceFull;
            string destFull;
            try
            {
                sourceFull = Path.GetFullPath(sourcePath.Trim());
                destFull = Path.GetFullPath(destinationPath.Trim());
            }
            catch (Exception ex)
            {
                return new LabImageSaveResult
                {
                    Ok = false,
                    SourcePath = sourcePath,
                    DestinationPath = destinationPath,
                    Message = $"The file path is invalid: {ex.Message}",
                };
            }

            if (!string.Equals(Path.GetExtension(destFull), ".png", StringComparison.OrdinalIgnoreCase))
            {
                return new LabImageSaveResult
                {
                    Ok = false,
                    SourcePath = sourceFull,
                    DestinationPath = destFull,
                    Message = "Screenshot files must be saved with a .png extension.",
                };
            }

            if (!File.Exists(sourceFull))
            {
                return new LabImageSaveResult
                {
                    Ok = false,
                    SourcePath = sourceFull,
                    DestinationPath = destFull,
                    Message = "The captured screenshot file is no longer available. Capture a new screenshot first.",
                };
            }

            string? destDir = Path.GetDirectoryName(destFull);
            string tmpPath = destFull + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                if (!string.IsNullOrWhiteSpace(destDir) && !Directory.Exists(destDir))
                {
                    Directory.CreateDirectory(destDir);
                }

                long copied;
                using (var src = new FileStream(sourceFull, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (var dst = new FileStream(tmpPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    src.CopyTo(dst);
                    dst.Flush(flushToDisk: true);
                    copied = dst.Length;
                }

                File.Move(tmpPath, destFull, overwrite: true);
                return new LabImageSaveResult
                {
                    Ok = true,
                    SourcePath = sourceFull,
                    DestinationPath = destFull,
                    BytesCopied = copied,
                    Message = $"Saved screenshot to {destFull}.",
                };
            }
            catch (Exception ex)
            {
                TryDeleteFileUnchecked(tmpPath);
                return new LabImageSaveResult
                {
                    Ok = false,
                    SourcePath = sourceFull,
                    DestinationPath = destFull,
                    Message = $"Could not save screenshot: {ex.Message}",
                };
            }
        }

        /// <summary>Reads screenshot bytes using non-locking shared access for clipboard or UI consumers.</summary>
        public static bool TryReadImageBytes(string sourcePath, out byte[] bytes, out string errorMessage)
        {
            bytes = Array.Empty<byte>();
            errorMessage = string.Empty;
            if (string.IsNullOrWhiteSpace(sourcePath))
            {
                errorMessage = "No screenshot file is available.";
                return false;
            }

            try
            {
                string full = Path.GetFullPath(sourcePath.Trim());
                if (!File.Exists(full))
                {
                    errorMessage = "The captured screenshot file is no longer available.";
                    return false;
                }

                using (var src = new FileStream(full, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (var ms = new MemoryStream())
                {
                    src.CopyTo(ms);
                    bytes = ms.ToArray();
                    return true;
                }
            }
            catch (Exception ex)
            {
                errorMessage = $"Could not read screenshot bytes: {ex.Message}";
                return false;
            }
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0)
            {
                return;
            }

            PruneTempFiles(removeLatest: true);
        }

        private LabCliRequest BuildRequest(string scriptPath, string scriptName, IReadOnlyList<string> args)
        {
            string workDir = !string.IsNullOrWhiteSpace(options.PortfolioRoot) && Directory.Exists(options.PortfolioRoot)
                ? options.PortfolioRoot
                : tempShotsRoot;

            return new LabCliRequest
            {
                ScriptPath = scriptPath,
                ScriptName = scriptName,
                WorkingDirectory = workDir,
                PortfolioRoot = options.PortfolioRoot ?? string.Empty,
                StageConfigPath = options.StageConfigPath ?? string.Empty,
                CallerSessionId = options.CurrentSessionId ?? string.Empty,
                CallerHolder = options.CurrentHolder ?? string.Empty,
                Arguments = args,
                Timeout = options.CaptureTimeout > TimeSpan.Zero ? options.CaptureTimeout : TimeSpan.FromSeconds(45),
            };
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

        private string ResolveTargetTempDir(string key)
        {
            string safe = UnsafePathCharRegex.Replace(key.Trim(), "_").Trim('_', '.');
            if (string.IsNullOrWhiteSpace(safe))
            {
                safe = "target";
            }

            if (safe.Length > MaxSafeKeyLength)
            {
                safe = safe.Substring(0, MaxSafeKeyLength);
            }

            string candidate = Path.GetFullPath(Path.Combine(tempShotsRoot, safe));
            if (!IsPathInsideTempRoot(candidate))
            {
                return Path.Combine(tempShotsRoot, "target");
            }

            return candidate;
        }

        private bool IsPathInsideTempRoot(string path)
        {
            try
            {
                string full = Path.GetFullPath(path);
                return full.StartsWith(tempShotsRootPrefix, StringComparison.OrdinalIgnoreCase);
            }
            catch (Exception)
            {
                return false;
            }
        }

        private void PruneDirectoryExcept(string targetDir, string keepFullPath)
        {
            if (!Directory.Exists(targetDir) || !IsPathInsideTempRoot(targetDir))
            {
                return;
            }

            try
            {
                foreach (string file in Directory.EnumerateFiles(targetDir, "*", SearchOption.TopDirectoryOnly))
                {
                    string full = Path.GetFullPath(file);
                    if (string.Equals(full, keepFullPath, StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }

                    TryDeleteOwnedFile(full);
                }
            }
            catch (Exception)
            {
                // Best-effort bounded cleanup for older captures.
            }
        }

        private bool TryDeleteOwnedFile(string path)
        {
            if (!IsPathInsideTempRoot(path))
            {
                return false;
            }

            return TryDeleteFileUnchecked(path);
        }

        private void TryDeleteEmptyDirectory(string path)
        {
            if (!IsPathInsideTempRoot(path))
            {
                return;
            }

            try
            {
                if (Directory.Exists(path) && Directory.GetFileSystemEntries(path).Length == 0)
                {
                    Directory.Delete(path);
                }
            }
            catch (Exception)
            {
                // Ignore directory cleanup failures.
            }
        }

        private static bool TryDeleteFileUnchecked(string path)
        {
            try
            {
                if (File.Exists(path))
                {
                    File.Delete(path);
                    return true;
                }
            }
            catch (Exception)
            {
                // Best-effort temp cleanup.
            }

            return false;
        }

        private bool TryAcquireInFlight(string key)
        {
            lock (gate)
            {
                return inFlightTargets.Add(key);
            }
        }

        private void ReleaseInFlight(string key)
        {
            lock (gate)
            {
                inFlightTargets.Remove(key);
            }
        }

        private void ThrowIfDisposed()
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                throw new ObjectDisposedException(nameof(LabScreenshotService));
            }
        }

        private static LabScreenshotResult MapStageFailure(
            string key,
            string stageArg,
            int exitCode,
            string combinedOutput,
            string commandPreview,
            DateTimeOffset now)
        {
            string message = string.IsNullOrWhiteSpace(combinedOutput)
                ? $"Screenshot capture failed on stage '{stageArg}' (exit {exitCode})."
                : FirstLine(combinedOutput);

            if (exitCode == 3 || combinedOutput.IndexOf("owner hold", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = now,
                    ExitCode = exitCode,
                    CommandPreview = commandPreview,
                    ObservedTargetState = LabTargetState.OwnerHeld,
                    ErrorMessage = message,
                    RetrySuggested = false,
                };
            }

            if (combinedOutput.IndexOf("sleeping", StringComparison.OrdinalIgnoreCase) >= 0 ||
                combinedOutput.IndexOf("is saved", StringComparison.OrdinalIgnoreCase) >= 0 ||
                combinedOutput.IndexOf("vm saved", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                return new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = key,
                    CapturedAt = now,
                    ExitCode = exitCode,
                    CommandPreview = commandPreview,
                    ObservedTargetState = LabTargetState.Sleeping,
                    ErrorMessage = message,
                    RetrySuggested = false,
                };
            }

            LabTargetState? observed = null;
            if (combinedOutput.IndexOf("unreachable", StringComparison.OrdinalIgnoreCase) >= 0 ||
                combinedOutput.IndexOf("no-session", StringComparison.OrdinalIgnoreCase) >= 0 ||
                combinedOutput.IndexOf("nobody is signed in", StringComparison.OrdinalIgnoreCase) >= 0 ||
                combinedOutput.IndexOf("session-locked", StringComparison.OrdinalIgnoreCase) >= 0 ||
                combinedOutput.IndexOf("session-disconnected", StringComparison.OrdinalIgnoreCase) >= 0 ||
                combinedOutput.IndexOf("viewer", StringComparison.OrdinalIgnoreCase) >= 0 ||
                combinedOutput.IndexOf("could not connect", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                observed = LabTargetState.Unreachable;
            }

            return new LabScreenshotResult
            {
                Ok = false,
                TargetKey = key,
                CapturedAt = now,
                ExitCode = exitCode,
                CommandPreview = commandPreview,
                ObservedTargetState = observed,
                ErrorMessage = message,
                RetrySuggested = true,
            };
        }

        private static bool TryParseAndroidPictureJson(
            string stdout,
            out bool ok,
            out string filePath,
            out string reason,
            out bool secureWindow)
        {
            ok = false;
            filePath = string.Empty;
            reason = string.Empty;
            secureWindow = false;

            if (string.IsNullOrWhiteSpace(stdout))
            {
                return false;
            }

            string candidate = stdout.Trim();
            int brace = candidate.IndexOf('{');
            if (brace > 0)
            {
                candidate = candidate.Substring(brace);
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(candidate);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    return false;
                }

                ok = LabFileIo.GetBool(root, "ok", defaultValue: true);
                reason = LabControlService.StripAnsi(LabFileIo.GetString(root, "reason")).Trim();

                if (LabFileIo.TryGetProperty(root, "data", out JsonElement dataEl) &&
                    dataEl.ValueKind == JsonValueKind.Object)
                {
                    filePath = LabFileIo.GetString(dataEl, "file").Trim();
                    secureWindow = LabFileIo.GetBool(dataEl, "secureWindow", defaultValue: false);
                }
                else
                {
                    filePath = LabFileIo.GetString(root, "file").Trim();
                    secureWindow = LabFileIo.GetBool(root, "secureWindow", defaultValue: false);
                }

                return true;
            }
            catch (JsonException)
            {
                return false;
            }
        }

        private static LabScreenshotResult FailResult(
            string key,
            string message,
            DateTimeOffset now,
            bool retrySuggested,
            LabTargetState? observedState = null)
        {
            return new LabScreenshotResult
            {
                Ok = false,
                TargetKey = key,
                CapturedAt = now,
                ErrorMessage = message,
                RetrySuggested = retrySuggested,
                ObservedTargetState = observedState,
            };
        }

        private static string ResolveStageName(LabTargetCard target, string key)
        {
            if (!string.IsNullOrWhiteSpace(target.DisplayName))
            {
                return target.DisplayName.Trim();
            }

            if (!string.IsNullOrWhiteSpace(target.SshAlias))
            {
                return target.SshAlias.Trim();
            }

            return key;
        }

        private static string DisplayTargetName(LabTargetCard target)
        {
            return !string.IsNullOrWhiteSpace(target.DisplayName) ? target.DisplayName.Trim() : target.Key.Trim();
        }

        private static void EnsureDirectory(string path)
        {
            if (!Directory.Exists(path))
            {
                Directory.CreateDirectory(path);
            }
        }

        private static bool IsNonEmptyFile(string path)
        {
            try
            {
                var info = new FileInfo(path);
                return info.Exists && info.Length > 0;
            }
            catch (Exception)
            {
                return false;
            }
        }

        private static string CombineOutput(LabCliResponse resp)
        {
            string stdout = LabControlService.StripAnsi(resp.StandardOutput ?? string.Empty).Trim();
            string stderr = LabControlService.StripAnsi(resp.StandardError ?? string.Empty).Trim();
            if (stdout.Length == 0)
            {
                return stderr;
            }

            if (stderr.Length == 0)
            {
                return stdout;
            }

            return stdout + "\n" + stderr;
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
    }
}
