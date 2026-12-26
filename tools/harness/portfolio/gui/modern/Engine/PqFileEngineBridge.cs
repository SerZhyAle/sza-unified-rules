#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using Sza.FileEngineKit;

namespace PQShell.Modern.Engine
{
    /// <summary>
    /// Thin PQShell.Modern adapter over Sza.FileEngineKit (WINDOWS-FILE-ENGINE v0.1).
    /// Isolates FILEDO_STATE_DIR under %LOCALAPPDATA%\PQShell\filedo-state, honors
    /// PQSHELL_FILEDO_DISABLE / PQSHELL_FILEDO_EXE (with legacy FILEDO_CLI_* aliases),
    /// relies on Sza.FileEngineKit Job Object lifetime, maps outcomes to plain-language
    /// messages with zero raw FileDO English prose, and provides in-process .NET fallbacks.
    /// </summary>
    public static class PqFileEngineBridge
    {
        public const string DisableEnvVar = "PQSHELL_FILEDO_DISABLE";
        public const string ExeEnvVar = "PQSHELL_FILEDO_EXE";
        public const string LegacyDisableEnvVar = "FILEDO_CLI_DISABLE";
        public const string LegacyExeEnvVar = "FILEDO_CLI_EXE";

        private const string AppPrefix = "PQSHELL";
        private const string ProductName = "PQShell";
        private const string MinCliVersion = "1.0";
        private const int ProbeTimeoutMs = 5000;

        private sealed class PqShellModernDiscoveryEnvironment : IFileEngineDiscoveryEnvironment
        {
            private readonly DefaultFileEngineDiscoveryEnvironment _inner = new();

            public string GetEnvironmentVariable(string name)
            {
                if (string.Equals(name, DisableEnvVar, StringComparison.OrdinalIgnoreCase))
                {
                    return ResolveEnvWithLegacyAlias(DisableEnvVar, LegacyDisableEnvVar);
                }

                if (string.Equals(name, ExeEnvVar, StringComparison.OrdinalIgnoreCase))
                {
                    return ResolveEnvWithLegacyAlias(ExeEnvVar, LegacyExeEnvVar);
                }

                return _inner.GetEnvironmentVariable(name);
            }

            public bool FileExists(string path) => _inner.FileExists(path);
            public DateTime GetLastWriteTimeUtc(string path) => _inner.GetLastWriteTimeUtc(path);
            public string ResolveFinalPath(string path) => _inner.ResolveFinalPath(path);
            public IReadOnlyList<FileEngineInstallRecord> ReadInstallRecords() => _inner.ReadInstallRecords();
            public string ReadRegisteredApplicationCommand(string exeName) => _inner.ReadRegisteredApplicationCommand(exeName);
            public IReadOnlyList<string> GetPathDirectories() => _inner.GetPathDirectories();
            public string GetRealApplicationDirectory() => _inner.GetRealApplicationDirectory();
            public FileEngineProbeOutput ProbeManifest(string exePath, int timeoutMs) => _inner.ProbeManifest(exePath, timeoutMs);
        }

        private static readonly object ClientLock = new();
        private static FileEngineClient? _client;
        private static FileEngineManifestCache? _manifestCache;

        static PqFileEngineBridge()
        {
            AppDomain.CurrentDomain.ProcessExit += (_, _) => Shutdown();
        }

        public static string ResolveEnvWithLegacyAlias(string primaryName, string legacyName)
        {
            string? primary = Environment.GetEnvironmentVariable(primaryName);
            if (!string.IsNullOrWhiteSpace(primary))
            {
                return primary.Trim();
            }

            string? legacy = Environment.GetEnvironmentVariable(legacyName);
            if (!string.IsNullOrWhiteSpace(legacy))
            {
                return legacy.Trim();
            }

            return string.Empty;
        }

        public static bool IsDisabled()
        {
            string val = ResolveEnvWithLegacyAlias(DisableEnvVar, LegacyDisableEnvVar);
            return string.Equals(val, "1", StringComparison.Ordinal) ||
                   string.Equals(val, "true", StringComparison.OrdinalIgnoreCase);
        }

        public static string ResolveDefaultStateDirectory()
        {
            return FileEngineIsolation.ResolveDefaultStateDirectory(ProductName);
        }

        public static void ResetCache()
        {
            Shutdown();
        }

        public static void Shutdown()
        {
            FileEngineClient? existing;
            lock (ClientLock)
            {
                existing = _client;
                _client = null;
                _manifestCache = null;
            }

            if (existing != null)
            {
                try
                {
                    existing.Dispose();
                }
                catch
                {
                    // Best-effort shutdown of resident session / Job Object.
                }
            }
        }

        private static FileEngineClient GetClient()
        {
            lock (ClientLock)
            {
                if (_client != null)
                {
                    return _client;
                }

                string stateDir = ResolveDefaultStateDirectory();
                var isolation = new FileEngineIsolationOptions
                {
                    ProductName = ProductName,
                    StateDirectory = stateDir,
                    SuppressHistory = true,
                };
                var discoveryOpts = new FileEngineDiscoveryOptions
                {
                    AppEnvPrefix = AppPrefix,
                    MinCliVersion = MinCliVersion,
                    ProbeTimeoutMs = ProbeTimeoutMs,
                };
                var clientOpts = new FileEngineClientOptions
                {
                    DiscoveryOptions = discoveryOpts,
                    Isolation = isolation,
                    PreferTierB = true,
                };
                _manifestCache = new FileEngineManifestCache();
                var discovery = new FileEngineDiscovery(new PqShellModernDiscoveryEnvironment(), _manifestCache);
                _client = new FileEngineClient(clientOpts, discovery);
                return _client;
            }
        }

        private static FileEngineDiscoveryResult ResolveManifest(string operation, IReadOnlyList<string>? requiredOptions = null)
        {
            FileEngineClient client = GetClient();
            var opts = new FileEngineDiscoveryOptions
            {
                AppEnvPrefix = AppPrefix,
                MinCliVersion = MinCliVersion,
                ProbeTimeoutMs = ProbeTimeoutMs,
                RequiredOperation = operation,
                RequiredOptions = requiredOptions,
            };
            return client.Discovery.Resolve(opts);
        }

        private static FileEngineExecutionResult ExecuteEngine(
            string operation,
            IReadOnlyList<string> arguments,
            bool isMutating,
            CancellationToken cancellationToken)
        {
            FileEngineClient client = GetClient();
            var opts = new FileEngineRunOptions
            {
                OperationName = operation,
                Arguments = arguments,
                EnsureJsonFlag = true,
            };
            FileEngineClientCallResult? callRes = client.Execute(
                opts,
                cancellationToken: cancellationToken,
                isMutatingOperation: isMutating);
            if (callRes == null || callRes.Result == null)
            {
                return FileEngineFallbackPolicy.CreateFallbackResult(
                    FileEngineFallbackKind.StartFailed,
                    "null-result",
                    operation,
                    cancellationToken.IsCancellationRequested);
            }

            if (!callRes.Result.Succeeded)
            {
                Debug.WriteLine("[filedo-engine] " + callRes.Result.FormatSafeDiagnosticLog());
            }

            return callRes.Result;
        }

        /// <summary>
        /// Maps structured engine outcomes to plain-language text without leaking raw FileDO English prose.
        /// </summary>
        public static string FormatOutcomeMessage(string operation, FileEngineExecutionResult? result)
        {
            _ = operation;
            FileEngineOutcomeKind kind = result != null ? result.OutcomeKind : FileEngineOutcomeKind.OperationalFailure;
            return FormatOutcomeMessage(kind);
        }

        /// <summary>
        /// Maps an outcome kind to a plain-language message with a concrete next step.
        /// </summary>
        public static string FormatOutcomeMessage(FileEngineOutcomeKind kind)
        {
            return kind switch
            {
                FileEngineOutcomeKind.TargetMissing =>
                    "The requested file or folder could not be found. Check that the path still exists and try again.",
                FileEngineOutcomeKind.FileInUse or FileEngineOutcomeKind.ContainerBusy =>
                    "The file is currently open in another program. Close the program using it and try again.",
                FileEngineOutcomeKind.AccessDenied =>
                    "Access to the file or folder was denied. Check your permissions and try again.",
                FileEngineOutcomeKind.VolumeFull =>
                    "There is not enough free disk space to save the file. Free some space and try again.",
                FileEngineOutcomeKind.AlreadyExists =>
                    "A file with that name already exists and could not be overwritten.",
                FileEngineOutcomeKind.Stopped =>
                    "The file operation was cancelled before completion.",
                FileEngineOutcomeKind.BadArgument =>
                    "The file path or options were not valid. Check the path and try again.",
                FileEngineOutcomeKind.IoOrNetworkError =>
                    "A storage or network error interrupted the file operation. Check the drive or connection and try again.",
                FileEngineOutcomeKind.PartialFailure =>
                    "Some items could not be processed. Review the target folder and try again.",
                _ =>
                    "The file operation could not be completed. Try again or check the target folder.",
            };
        }

        public static Exception CreateOutcomeException(
            string operation,
            string targetPath,
            FileEngineExecutionResult? result,
            bool missingIsDirectory = false)
        {
            string msg = FormatOutcomeMessage(operation, result);
            FileEngineOutcomeKind kind = result != null ? result.OutcomeKind : FileEngineOutcomeKind.OperationalFailure;
            return kind switch
            {
                FileEngineOutcomeKind.TargetMissing when missingIsDirectory => new DirectoryNotFoundException(msg),
                FileEngineOutcomeKind.TargetMissing => new FileNotFoundException(msg, targetPath),
                FileEngineOutcomeKind.AccessDenied => new UnauthorizedAccessException(msg),
                FileEngineOutcomeKind.Stopped => new OperationCanceledException(msg),
                _ => new IOException(msg),
            };
        }

        public static string[] ListFiles(
            string dirPath,
            string searchPattern = "*",
            SearchOption searchOption = SearchOption.TopDirectoryOnly,
            bool ignoreInaccessible = false,
            CancellationToken cancellationToken = default)
        {
            string full = Path.GetFullPath(dirPath);
            if (!Directory.Exists(full))
            {
                return Array.Empty<string>();
            }

            string pattern = string.IsNullOrEmpty(searchPattern) ? "*" : searchPattern;
            if (!IsDisabled())
            {
                FileEngineDiscoveryResult resolved = ResolveManifest("list");
                if (resolved.Resolved && resolved.Manifest != null)
                {
                    var args = new List<string> { "list", full };
                    if (searchOption == SearchOption.TopDirectoryOnly)
                    {
                        args.Add("--depth");
                        args.Add("1");
                    }

                    if (!string.Equals(pattern, "*", StringComparison.Ordinal))
                    {
                        args.Add("--name");
                        args.Add(pattern);
                    }

                    args.Add("--type");
                    args.Add("file");

                    FileEngineExecutionResult res = ExecuteEngine("list", args, isMutating: false, cancellationToken);
                    if (!res.ShouldFallback)
                    {
                        if (res.OutcomeKind == FileEngineOutcomeKind.TargetMissing || res.ProcessExitCode == 11)
                        {
                            return Array.Empty<string>();
                        }

                        if (!res.Succeeded)
                        {
                            throw CreateOutcomeException("list", full, res, missingIsDirectory: true);
                        }

                        if (IsCompleteData(res))
                        {
                            string[]? parsed = ExtractPaths(res.Data, full, primaryKey: "files", fallbackKey: "entries");
                            if (parsed != null)
                            {
                                return parsed;
                            }
                        }
                    }
                }
            }

            if (ignoreInaccessible)
            {
                var enumOpts = new EnumerationOptions
                {
                    RecurseSubdirectories = searchOption == SearchOption.AllDirectories,
                    IgnoreInaccessible = true,
                    AttributesToSkip = FileAttributes.ReparsePoint,
                };
                return Directory.EnumerateFiles(full, pattern, enumOpts).ToArray();
            }

            return Directory.GetFiles(full, pattern, searchOption);
        }

        public static string[] ListDirectories(
            string dirPath,
            string searchPattern = "*",
            SearchOption searchOption = SearchOption.TopDirectoryOnly,
            CancellationToken cancellationToken = default)
        {
            string full = Path.GetFullPath(dirPath);
            if (!Directory.Exists(full))
            {
                return Array.Empty<string>();
            }

            string pattern = string.IsNullOrEmpty(searchPattern) ? "*" : searchPattern;
            if (!IsDisabled())
            {
                FileEngineDiscoveryResult resolved = ResolveManifest("list");
                if (resolved.Resolved && resolved.Manifest != null)
                {
                    var args = new List<string> { "list", full };
                    if (searchOption == SearchOption.TopDirectoryOnly)
                    {
                        args.Add("--depth");
                        args.Add("1");
                    }

                    if (!string.Equals(pattern, "*", StringComparison.Ordinal))
                    {
                        args.Add("--name");
                        args.Add(pattern);
                    }

                    args.Add("--type");
                    args.Add("dir");

                    FileEngineExecutionResult res = ExecuteEngine("list", args, isMutating: false, cancellationToken);
                    if (!res.ShouldFallback)
                    {
                        if (res.OutcomeKind == FileEngineOutcomeKind.TargetMissing || res.ProcessExitCode == 11)
                        {
                            return Array.Empty<string>();
                        }

                        if (!res.Succeeded)
                        {
                            throw CreateOutcomeException("list", full, res, missingIsDirectory: true);
                        }

                        if (IsCompleteData(res))
                        {
                            string[]? parsed = ExtractPaths(res.Data, full, primaryKey: "entries", fallbackKey: "files");
                            if (parsed != null)
                            {
                                return parsed;
                            }
                        }
                    }
                }
            }

            return Directory.GetDirectories(full, pattern, searchOption);
        }

        public static bool IsDirectoryEmpty(string dirPath, CancellationToken cancellationToken = default)
        {
            string full = Path.GetFullPath(dirPath);
            if (!Directory.Exists(full))
            {
                return true;
            }

            if (!IsDisabled())
            {
                FileEngineDiscoveryResult resolved = ResolveManifest("list");
                if (resolved.Resolved && resolved.Manifest != null)
                {
                    var args = new List<string> { "list", full, "--depth", "1", "--limit", "1", "--type", "all" };
                    FileEngineExecutionResult res = ExecuteEngine("list", args, isMutating: false, cancellationToken);
                    if (!res.ShouldFallback)
                    {
                        if (res.OutcomeKind == FileEngineOutcomeKind.TargetMissing || res.ProcessExitCode == 11)
                        {
                            return true;
                        }

                        if (!res.Succeeded)
                        {
                            throw CreateOutcomeException("list", full, res, missingIsDirectory: true);
                        }

                        if (IsCompleteData(res) && res.Data != null)
                        {
                            object[] entries = GetDataArray(res.Data, "entries");
                            object[] files = GetDataArray(res.Data, "files");
                            return entries.Length == 0 && files.Length == 0;
                        }
                    }
                }
            }

            return Directory.GetFileSystemEntries(full).Length == 0;
        }

        public static long CopyFileAtomic(
            string sourcePath,
            string destinationPath,
            bool overwrite = true,
            CancellationToken cancellationToken = default)
        {
            string sourceFull = Path.GetFullPath(sourcePath);
            string destFull = Path.GetFullPath(destinationPath);
            if (!File.Exists(sourceFull))
            {
                throw new FileNotFoundException(FormatOutcomeMessage(FileEngineOutcomeKind.TargetMissing), sourceFull);
            }

            string? destDir = Path.GetDirectoryName(destFull);
            if (!string.IsNullOrWhiteSpace(destDir) && !Directory.Exists(destDir))
            {
                Directory.CreateDirectory(destDir);
            }

            if (!IsDisabled() && !string.IsNullOrWhiteSpace(destDir))
            {
                FileEngineDiscoveryResult resolved = ResolveManifest("copy");
                if (resolved.Resolved && resolved.Manifest != null)
                {
                    string stageDir = Path.Combine(destDir, ".pqcopy-" + Guid.NewGuid().ToString("N"));
                    try
                    {
                        Directory.CreateDirectory(stageDir);
                        var args = new List<string> { "copy", sourceFull, stageDir };
                        FileEngineExecutionResult res = ExecuteEngine("copy", args, isMutating: true, cancellationToken);
                        if (!res.ShouldFallback)
                        {
                            if (!res.Succeeded)
                            {
                                throw CreateOutcomeException("copy", destFull, res);
                            }

                            string stagedFile = Path.Combine(stageDir, Path.GetFileName(sourceFull));
                            if (File.Exists(stagedFile))
                            {
                                long copiedBytes = new FileInfo(stagedFile).Length;
                                File.Move(stagedFile, destFull, overwrite: overwrite);
                                return copiedBytes;
                            }
                        }
                    }
                    finally
                    {
                        TryCleanupStagingDirectory(stageDir);
                    }
                }
            }

            string tmpPath = destFull + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                long copied;
                using (var src = new FileStream(sourceFull, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (var dst = new FileStream(tmpPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    src.CopyTo(dst);
                    dst.Flush(flushToDisk: true);
                    copied = dst.Length;
                }

                File.Move(tmpPath, destFull, overwrite: overwrite);
                return copied;
            }
            catch
            {
                TryDeleteNativeFile(tmpPath);
                throw;
            }
        }

        public static string CopyFileUnique(
            string sourcePath,
            string folder,
            string sanitizedBaseName,
            int maxAttempts = 999,
            CancellationToken cancellationToken = default)
        {
            string sourceFull = Path.GetFullPath(sourcePath);
            string folderFull = Path.GetFullPath(folder);
            if (!File.Exists(sourceFull))
            {
                throw new FileNotFoundException(FormatOutcomeMessage(FileEngineOutcomeKind.TargetMissing), sourceFull);
            }

            Directory.CreateDirectory(folderFull);

            if (!IsDisabled())
            {
                FileEngineDiscoveryResult resolved = ResolveManifest("copy");
                if (resolved.Resolved && resolved.Manifest != null)
                {
                    string stageDir = Path.Combine(folderFull, ".pqcopy-" + Guid.NewGuid().ToString("N"));
                    try
                    {
                        Directory.CreateDirectory(stageDir);
                        var args = new List<string> { "copy", sourceFull, stageDir };
                        FileEngineExecutionResult res = ExecuteEngine("copy", args, isMutating: true, cancellationToken);
                        if (!res.ShouldFallback)
                        {
                            if (!res.Succeeded)
                            {
                                throw CreateOutcomeException("copy", sourceFull, res);
                            }

                            string stagedFile = Path.Combine(stageDir, Path.GetFileName(sourceFull));
                            if (File.Exists(stagedFile))
                            {
                                for (int n = 1; n <= maxAttempts; n++)
                                {
                                    string dest = Path.Combine(folderFull, n.ToString("D2", CultureInfo.InvariantCulture) + "__" + sanitizedBaseName);
                                    if (File.Exists(dest))
                                    {
                                        continue;
                                    }

                                    try
                                    {
                                        File.Move(stagedFile, dest, overwrite: false);
                                        return dest;
                                    }
                                    catch (IOException) when (File.Exists(dest))
                                    {
                                        continue;
                                    }
                                }

                                throw new IOException($"No free attachment filename for '{sanitizedBaseName}'.");
                            }
                        }
                    }
                    finally
                    {
                        TryCleanupStagingDirectory(stageDir);
                    }
                }
            }

            for (int n = 1; n <= maxAttempts; n++)
            {
                string dest = Path.Combine(folderFull, n.ToString("D2", CultureInfo.InvariantCulture) + "__" + sanitizedBaseName);
                if (File.Exists(dest))
                {
                    continue;
                }

                FileStream stream;
                try
                {
                    stream = new FileStream(dest, FileMode.CreateNew, FileAccess.Write, FileShare.None);
                }
                catch (IOException) when (File.Exists(dest))
                {
                    continue;
                }

                bool completed = false;
                try
                {
                    using (stream)
                    using (var input = new FileStream(sourceFull, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                    {
                        input.CopyTo(stream);
                    }

                    completed = true;
                    return dest;
                }
                finally
                {
                    if (!completed)
                    {
                        DeleteFile(dest, permanent: true, noUndo: true, ignoreErrors: true, cancellationToken: cancellationToken);
                    }
                }
            }

            throw new IOException($"No free attachment filename for '{sanitizedBaseName}'.");
        }

        public static bool DeleteFile(
            string filePath,
            bool permanent = true,
            bool noUndo = true,
            bool ignoreErrors = false,
            CancellationToken cancellationToken = default)
        {
            string full = Path.GetFullPath(filePath);
            if (!File.Exists(full))
            {
                return false;
            }

            if (!IsDisabled())
            {
                FileEngineDiscoveryResult resolved = ResolveManifest("delete");
                if (resolved.Resolved && resolved.Manifest != null)
                {
                    var args = new List<string> { "delete", full, "--yes" };
                    if (permanent && resolved.Manifest.HasOption("delete", "--permanent"))
                    {
                        args.Add("--permanent");
                    }

                    if (noUndo && resolved.Manifest.HasOption("delete", "--no-undo"))
                    {
                        args.Add("--no-undo");
                    }

                    FileEngineExecutionResult res = ExecuteEngine("delete", args, isMutating: true, cancellationToken);
                    if (!res.ShouldFallback)
                    {
                        if (res.OutcomeKind == FileEngineOutcomeKind.TargetMissing || res.ProcessExitCode == 11)
                        {
                            return false;
                        }

                        if (!res.Succeeded)
                        {
                            if (ignoreErrors)
                            {
                                return false;
                            }

                            throw CreateOutcomeException("delete", full, res);
                        }

                        return true;
                    }
                }
            }

            try
            {
                File.Delete(full);
                return true;
            }
            catch
            {
                if (!ignoreErrors)
                {
                    throw;
                }

                return false;
            }
        }

        public static void DeleteEmptyDirectory(
            string dirPath,
            bool permanent = true,
            bool noUndo = true,
            bool ignoreErrors = false,
            CancellationToken cancellationToken = default)
        {
            string full = Path.GetFullPath(dirPath);
            if (!Directory.Exists(full))
            {
                return;
            }

            if (!IsDisabled())
            {
                FileEngineDiscoveryResult resolved = ResolveManifest("delete");
                if (resolved.Resolved && resolved.Manifest != null && resolved.Manifest.HasOption("delete", "--empty-only"))
                {
                    var args = new List<string> { "delete", full, "--yes", "--empty-only" };
                    if (permanent && resolved.Manifest.HasOption("delete", "--permanent"))
                    {
                        args.Add("--permanent");
                    }

                    if (noUndo && resolved.Manifest.HasOption("delete", "--no-undo"))
                    {
                        args.Add("--no-undo");
                    }

                    FileEngineExecutionResult res = ExecuteEngine("delete", args, isMutating: true, cancellationToken);
                    if (!res.ShouldFallback)
                    {
                        if (res.OutcomeKind == FileEngineOutcomeKind.TargetMissing || res.ProcessExitCode == 11)
                        {
                            return;
                        }

                        if (!res.Succeeded)
                        {
                            if (ignoreErrors)
                            {
                                return;
                            }

                            throw CreateOutcomeException("delete", full, res, missingIsDirectory: true);
                        }

                        return;
                    }
                }
            }

            try
            {
                Directory.Delete(full, recursive: false);
            }
            catch
            {
                if (!ignoreErrors)
                {
                    throw;
                }
            }
        }

        public static void DeleteDirectoryRecursive(
            string dirPath,
            bool permanent = true,
            bool noUndo = true,
            bool ignoreErrors = false,
            CancellationToken cancellationToken = default)
        {
            string full = Path.GetFullPath(dirPath);
            if (!Directory.Exists(full))
            {
                return;
            }

            if (!IsDisabled())
            {
                FileEngineDiscoveryResult resolved = ResolveManifest("delete");
                if (resolved.Resolved && resolved.Manifest != null)
                {
                    var args = new List<string> { "delete", full, "--yes" };
                    if (permanent && resolved.Manifest.HasOption("delete", "--permanent"))
                    {
                        args.Add("--permanent");
                    }

                    if (noUndo && resolved.Manifest.HasOption("delete", "--no-undo"))
                    {
                        args.Add("--no-undo");
                    }

                    FileEngineExecutionResult res = ExecuteEngine("delete", args, isMutating: true, cancellationToken);
                    if (!res.ShouldFallback)
                    {
                        if (res.OutcomeKind == FileEngineOutcomeKind.TargetMissing || res.ProcessExitCode == 11)
                        {
                            return;
                        }

                        if (!res.Succeeded)
                        {
                            if (ignoreErrors)
                            {
                                return;
                            }

                            throw CreateOutcomeException("delete", full, res, missingIsDirectory: true);
                        }

                        return;
                    }
                }
            }

            try
            {
                Directory.Delete(full, recursive: true);
            }
            catch
            {
                if (!ignoreErrors)
                {
                    throw;
                }
            }
        }

        private static bool IsCompleteData(FileEngineExecutionResult res)
        {
            if (res.Data == null)
            {
                return false;
            }

            if (GetDataBool(res.Data, "truncated") || GetDataBool(res.Data, "incomplete"))
            {
                return false;
            }

            if (res.Counts?.AllNumbers != null &&
                res.Counts.AllNumbers.TryGetValue("unreadableEntries", out long unreadable) &&
                unreadable > 0L)
            {
                return false;
            }

            return true;
        }

        private static string[]? ExtractPaths(
            IReadOnlyDictionary<string, object>? data,
            string baseDir,
            string primaryKey,
            string fallbackKey)
        {
            if (data == null)
            {
                return null;
            }

            object[] entries = GetDataArray(data, primaryKey);
            if (entries.Length == 0 && !string.IsNullOrEmpty(fallbackKey))
            {
                entries = GetDataArray(data, fallbackKey);
            }

            var found = new List<string>(entries.Length);
            foreach (object entryObj in entries)
            {
                if (entryObj is not IDictionary<string, object> dict)
                {
                    continue;
                }

                string rel = GetDataString(dict, "path");
                if (rel.Length == 0)
                {
                    continue;
                }

                found.Add(Path.GetFullPath(Path.Combine(baseDir, rel)));
            }

            return found.ToArray();
        }

        private static bool TryGetMember(IReadOnlyDictionary<string, object> dict, string key, out object? value)
        {
            if (dict.TryGetValue(key, out value))
            {
                return true;
            }

            foreach (KeyValuePair<string, object> kv in dict)
            {
                if (string.Equals(kv.Key, key, StringComparison.OrdinalIgnoreCase))
                {
                    value = kv.Value;
                    return true;
                }
            }

            value = null;
            return false;
        }

        private static bool TryGetMapMember(IDictionary<string, object> dict, string key, out object? value)
        {
            if (dict.TryGetValue(key, out value))
            {
                return true;
            }

            foreach (KeyValuePair<string, object> kv in dict)
            {
                if (string.Equals(kv.Key, key, StringComparison.OrdinalIgnoreCase))
                {
                    value = kv.Value;
                    return true;
                }
            }

            value = null;
            return false;
        }

        private static bool GetDataBool(IReadOnlyDictionary<string, object> dict, string key)
        {
            return TryGetMember(dict, key, out object? raw) && raw is bool b && b;
        }

        private static string GetDataString(IDictionary<string, object> dict, string key)
        {
            return TryGetMapMember(dict, key, out object? raw) && raw is string s ? s : string.Empty;
        }

        private static object[] GetDataArray(IReadOnlyDictionary<string, object> dict, string key)
        {
            if (!TryGetMember(dict, key, out object? raw) || raw == null)
            {
                return Array.Empty<object>();
            }

            if (raw is object[] arr)
            {
                return arr;
            }

            if (raw is IList<object> list)
            {
                var copy = new object[list.Count];
                list.CopyTo(copy, 0);
                return copy;
            }

            return Array.Empty<object>();
        }

        private static void TryCleanupStagingDirectory(string stageDir)
        {
            try
            {
                if (Directory.Exists(stageDir))
                {
                    Directory.Delete(stageDir, recursive: true);
                }
            }
            catch
            {
                // Best-effort cleanup of internal staging directory.
            }
        }

        private static void TryDeleteNativeFile(string path)
        {
            try
            {
                if (File.Exists(path))
                {
                    File.Delete(path);
                }
            }
            catch
            {
                // Best-effort cleanup of failed temp file.
            }
        }
    }
}
