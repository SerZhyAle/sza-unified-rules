#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using PQShell.Modern.Surfaces;

namespace PQShell.Modern.Workbench
{
    public enum TicketConflictResolution
    {
        ReloadFromDisk = 0,
        InspectDiff = 1,
        SaveBackupCopy = 2,
        OverwriteDeliberately = 3
    }

    public enum TicketSaveOutcome
    {
        Saved = 0,
        ConflictDetected = 1,
        BlockedReadOnly = 2,
        BlockedStatusEdit = 3,
        Failed = 4
    }

    public sealed class TicketSaveConflict
    {
        public string FilePath { get; init; } = string.Empty;
        public TicketFileFingerprint LoadedFingerprint { get; init; } = new TicketFileFingerprint();
        public TicketFileFingerprint? CurrentDiskFingerprint { get; init; }
        public bool FileDeletedOnDisk { get; init; }
        public string DiskText { get; init; } = string.Empty;
        public string ProposedText { get; init; } = string.Empty;
        public string Summary { get; init; } = string.Empty;
        public IReadOnlyList<TicketConflictResolution> AvailableResolutions { get; init; } = new[]
        {
            TicketConflictResolution.ReloadFromDisk,
            TicketConflictResolution.InspectDiff,
            TicketConflictResolution.SaveBackupCopy,
            TicketConflictResolution.OverwriteDeliberately
        };

        public CodeDiffSurfaceController BuildDiffController(string? surfaceId = null)
        {
            string id = string.IsNullOrWhiteSpace(surfaceId) ? "ticket-save-conflict-diff" : surfaceId;
            var controller = new CodeDiffSurfaceController(id, "Ticket conflict diff");
            controller.LoadTexts(DiskText, ProposedText, "disk (current)", "editor (unsaved)", "md");
            return controller;
        }
    }

    public sealed class TicketSaveResult
    {
        public TicketSaveOutcome Outcome { get; init; }
        public bool Success => Outcome == TicketSaveOutcome.Saved;
        public string Message { get; init; } = string.Empty;
        public TicketWorkbenchDocument? UpdatedDocument { get; init; }
        public TicketSaveConflict? Conflict { get; init; }
        public TicketStatusEditCheckResult? StatusEditCheck { get; init; }
    }

    public sealed class TicketConflictResolutionResult
    {
        public TicketConflictResolution Resolution { get; init; }
        public bool Success { get; init; }
        public string Message { get; init; } = string.Empty;
        public TicketWorkbenchDocument? ReloadedDocument { get; init; }
        public CodeDiffSurfaceController? DiffController { get; init; }
        public string? BackupFilePath { get; init; }
        public TicketSaveResult? SaveResult { get; init; }
    }

    /// <summary>
    /// Atomic ticket file persistence service that preserves original UTF-8 BOM and line-ending
    /// style byte-for-byte, enforces read-only and status-header guards, and refuses silent
    /// overwrites when a background worker modified the file on disk since load.
    /// </summary>
    public sealed class TicketFilePersistenceService
    {
        public static byte[] EncodePreservingFormat(
            string content,
            bool hasUtf8Bom,
            TicketLineEndingStyle lineEndingStyle)
        {
            string text = content ?? string.Empty;
            if (text.Length > 0 && text[0] == '\uFEFF')
            {
                text = text.Substring(1);
            }

            string formatted = lineEndingStyle switch
            {
                TicketLineEndingStyle.Lf => TicketWorkbenchDocumentReader.NormalizeToLf(text),
                TicketLineEndingStyle.CrLf => TicketWorkbenchDocumentReader.NormalizeToLf(text).Replace("\n", "\r\n", StringComparison.Ordinal),
                TicketLineEndingStyle.Mixed => text,
                _ => TicketWorkbenchDocumentReader.NormalizeToLf(text)
            };

            var encoding = new UTF8Encoding(encoderShouldEmitUTF8Identifier: hasUtf8Bom, throwOnInvalidBytes: false);
            byte[] preamble = hasUtf8Bom ? encoding.GetPreamble() : Array.Empty<byte>();
            byte[] body = encoding.GetBytes(formatted);

            if (preamble.Length == 0)
            {
                return body;
            }

            byte[] result = new byte[preamble.Length + body.Length];
            Buffer.BlockCopy(preamble, 0, result, 0, preamble.Length);
            Buffer.BlockCopy(body, 0, result, preamble.Length, body.Length);
            return result;
        }

        public static void WriteBytesAtomically(string targetPath, byte[] bytes)
        {
            if (string.IsNullOrWhiteSpace(targetPath))
            {
                throw new ArgumentException("Target path is required.", nameof(targetPath));
            }
            if (bytes == null)
            {
                throw new ArgumentNullException(nameof(bytes));
            }

            string fullPath = Path.GetFullPath(targetPath);
            string? dir = Path.GetDirectoryName(fullPath);
            if (string.IsNullOrEmpty(dir))
            {
                throw new InvalidOperationException($"Cannot resolve directory for '{fullPath}'.");
            }

            Directory.CreateDirectory(dir);
            string tempName = $".{Path.GetFileName(fullPath)}.{Guid.NewGuid():N}.tmp";
            string tempPath = Path.Combine(dir, tempName);

            try
            {
                using (FileStream fs = new FileStream(tempPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    fs.Write(bytes, 0, bytes.Length);
                    fs.Flush(flushToDisk: true);
                }

                if (File.Exists(fullPath))
                {
                    try
                    {
                        File.Replace(tempPath, fullPath, destinationBackupFileName: null, ignoreMetadataErrors: true);
                    }
                    catch (PlatformNotSupportedException)
                    {
                        File.Move(tempPath, fullPath, overwrite: true);
                    }
                    catch (IOException)
                    {
                        File.Move(tempPath, fullPath, overwrite: true);
                    }
                }
                else
                {
                    File.Move(tempPath, fullPath, overwrite: false);
                }
            }
            catch
            {
                try
                {
                    if (File.Exists(tempPath))
                    {
                        File.Delete(tempPath);
                    }
                }
                catch
                {
                    // Best-effort temp cleanup.
                }
                throw;
            }
        }

        public TicketSaveResult Save(
            TicketWorkbenchDocument loadedDocument,
            string newContent,
            bool allowOverwriteOnConflict = false,
            bool allowStatusHeaderEdit = false,
            DateOnly? referenceDate = null)
        {
            if (loadedDocument == null)
            {
                return new TicketSaveResult
                {
                    Outcome = TicketSaveOutcome.Failed,
                    Message = "Loaded ticket document is required."
                };
            }

            if (loadedDocument.Metadata.IsReadOnly)
            {
                string reason = string.IsNullOrWhiteSpace(loadedDocument.Metadata.ReadOnlyReason)
                    ? "Archived ticket is read-only."
                    : loadedDocument.Metadata.ReadOnlyReason;
                return new TicketSaveResult
                {
                    Outcome = TicketSaveOutcome.BlockedReadOnly,
                    Message = reason
                };
            }

            string proposed = newContent ?? string.Empty;
            if (!allowStatusHeaderEdit)
            {
                TicketStatusEditCheckResult statusCheck = TicketStatusEditGuard.Inspect(loadedDocument.RawText, proposed);
                if (statusCheck.StatusWasEdited)
                {
                    return new TicketSaveResult
                    {
                        Outcome = TicketSaveOutcome.BlockedStatusEdit,
                        Message = statusCheck.Message,
                        StatusEditCheck = statusCheck
                    };
                }
            }

            string fullPath = Path.GetFullPath(loadedDocument.FilePath);
            TicketFileFingerprint? diskFingerprint = null;
            string diskText = string.Empty;
            bool fileDeletedOnDisk = false;

            if (!File.Exists(fullPath))
            {
                fileDeletedOnDisk = true;
            }
            else
            {
                try
                {
                    (diskText, diskFingerprint) = TicketWorkbenchDocumentReader.ReadTextAndFingerprint(fullPath);
                }
                catch (Exception ex)
                {
                    return new TicketSaveResult
                    {
                        Outcome = TicketSaveOutcome.Failed,
                        Message = $"Could not re-read ticket file before save: {ex.Message}"
                    };
                }
            }

            bool contentMatches = !fileDeletedOnDisk && loadedDocument.Fingerprint.MatchesContent(diskFingerprint);
            if (!contentMatches && !allowOverwriteOnConflict)
            {
                string summary = fileDeletedOnDisk
                    ? "The ticket file was removed or moved on disk after it was opened."
                    : "The ticket file changed on disk since it was opened (likely updated by a background worker or external editor).";

                var conflict = new TicketSaveConflict
                {
                    FilePath = fullPath,
                    LoadedFingerprint = loadedDocument.Fingerprint,
                    CurrentDiskFingerprint = diskFingerprint,
                    FileDeletedOnDisk = fileDeletedOnDisk,
                    DiskText = diskText,
                    ProposedText = proposed,
                    Summary = summary
                };

                return new TicketSaveResult
                {
                    Outcome = TicketSaveOutcome.ConflictDetected,
                    Message = summary,
                    Conflict = conflict
                };
            }

            try
            {
                byte[] encoded = EncodePreservingFormat(
                    proposed,
                    loadedDocument.Fingerprint.HasUtf8Bom,
                    loadedDocument.Fingerprint.LineEndingStyle);
                WriteBytesAtomically(fullPath, encoded);

                TicketWorkbenchDocument reloaded = TicketWorkbenchDocumentReader.Load(
                    fullPath,
                    loadedDocument.Metadata.RepoKey,
                    loadedDocument.RepoRoot,
                    loadedDocument.Metadata.TicketId,
                    referenceDate);

                return new TicketSaveResult
                {
                    Outcome = TicketSaveOutcome.Saved,
                    Message = "Ticket saved.",
                    UpdatedDocument = reloaded
                };
            }
            catch (Exception ex)
            {
                return new TicketSaveResult
                {
                    Outcome = TicketSaveOutcome.Failed,
                    Message = $"Failed to save ticket file: {ex.Message}"
                };
            }
        }

        public TicketConflictResolutionResult ResolveConflict(
            TicketWorkbenchDocument loadedDocument,
            TicketSaveConflict conflict,
            TicketConflictResolution resolution,
            DateTimeOffset? timestampUtc = null,
            DateOnly? referenceDate = null)
        {
            if (loadedDocument == null)
            {
                return new TicketConflictResolutionResult
                {
                    Resolution = resolution,
                    Success = false,
                    Message = "Loaded ticket document is required."
                };
            }
            if (conflict == null)
            {
                return new TicketConflictResolutionResult
                {
                    Resolution = resolution,
                    Success = false,
                    Message = "Conflict payload is required."
                };
            }

            switch (resolution)
            {
                case TicketConflictResolution.ReloadFromDisk:
                {
                    if (!File.Exists(conflict.FilePath))
                    {
                        return new TicketConflictResolutionResult
                        {
                            Resolution = resolution,
                            Success = false,
                            Message = "Cannot reload: the ticket file no longer exists on disk."
                        };
                    }

                    try
                    {
                        TicketWorkbenchDocument reloaded = TicketWorkbenchDocumentReader.Load(
                            conflict.FilePath,
                            loadedDocument.Metadata.RepoKey,
                            loadedDocument.RepoRoot,
                            loadedDocument.Metadata.TicketId,
                            referenceDate);

                        return new TicketConflictResolutionResult
                        {
                            Resolution = resolution,
                            Success = true,
                            Message = "Reloaded latest version from disk.",
                            ReloadedDocument = reloaded
                        };
                    }
                    catch (Exception ex)
                    {
                        return new TicketConflictResolutionResult
                        {
                            Resolution = resolution,
                            Success = false,
                            Message = $"Failed to reload from disk: {ex.Message}"
                        };
                    }
                }

                case TicketConflictResolution.InspectDiff:
                {
                    CodeDiffSurfaceController diff = conflict.BuildDiffController();
                    return new TicketConflictResolutionResult
                    {
                        Resolution = resolution,
                        Success = true,
                        Message = "Prepared diff between current disk content and editor draft.",
                        DiffController = diff
                    };
                }

                case TicketConflictResolution.SaveBackupCopy:
                {
                    try
                    {
                        string backupPath = BuildUniqueConflictBackupPath(
                            conflict.FilePath,
                            timestampUtc ?? DateTimeOffset.UtcNow);
                        byte[] encoded = EncodePreservingFormat(
                            conflict.ProposedText,
                            loadedDocument.Fingerprint.HasUtf8Bom,
                            loadedDocument.Fingerprint.LineEndingStyle);
                        WriteBytesAtomically(backupPath, encoded);

                        return new TicketConflictResolutionResult
                        {
                            Resolution = resolution,
                            Success = true,
                            Message = $"Saved backup copy to '{Path.GetFileName(backupPath)}'.",
                            BackupFilePath = backupPath
                        };
                    }
                    catch (Exception ex)
                    {
                        return new TicketConflictResolutionResult
                        {
                            Resolution = resolution,
                            Success = false,
                            Message = $"Failed to save backup copy: {ex.Message}"
                        };
                    }
                }

                case TicketConflictResolution.OverwriteDeliberately:
                {
                    // Invariant 9: skipping conflict refusal never skips read-only or status-header safety guards.
                    TicketSaveResult saveResult = Save(
                        loadedDocument,
                        conflict.ProposedText,
                        allowOverwriteOnConflict: true,
                        allowStatusHeaderEdit: false,
                        referenceDate: referenceDate);

                    return new TicketConflictResolutionResult
                    {
                        Resolution = resolution,
                        Success = saveResult.Success,
                        Message = saveResult.Message,
                        ReloadedDocument = saveResult.UpdatedDocument,
                        SaveResult = saveResult
                    };
                }

                default:
                    return new TicketConflictResolutionResult
                    {
                        Resolution = resolution,
                        Success = false,
                        Message = $"Unsupported conflict resolution: {resolution}."
                    };
            }
        }

        private static string BuildUniqueConflictBackupPath(string originalFilePath, DateTimeOffset timestampUtc)
        {
            string fullPath = Path.GetFullPath(originalFilePath);
            string dir = Path.GetDirectoryName(fullPath) ?? string.Empty;
            string stem = Path.GetFileNameWithoutExtension(fullPath);
            string stamp = timestampUtc.ToUniversalTime().ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture);

            string candidate = Path.Combine(dir, $"{stem}.conflict-{stamp}.md");
            if (!File.Exists(candidate))
            {
                return candidate;
            }

            for (int i = 2; i < 10000; i++)
            {
                string numbered = Path.Combine(dir, $"{stem}.conflict-{stamp}-{i}.md");
                if (!File.Exists(numbered))
                {
                    return numbered;
                }
            }

            return Path.Combine(dir, $"{stem}.conflict-{stamp}-{Guid.NewGuid():N}.md");
        }
    }
}
