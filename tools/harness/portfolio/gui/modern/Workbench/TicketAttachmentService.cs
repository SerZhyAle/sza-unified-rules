#nullable enable
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Workbench
{
    /// <summary>Classification of a ticket attachment by what is on disk (or <see cref="Missing"/> when nothing is).</summary>
    public enum TicketAttachmentKind
    {
        Image = 0,
        Audio = 1,
        LogText = 2,
        Other = 3,
        Missing = 4
    }

    /// <summary>Where an attachment was discovered; both flags are set when the folder file is also linked in the spec.</summary>
    [Flags]
    public enum TicketAttachmentSource
    {
        None = 0,
        Folder = 1,
        MarkdownLink = 2
    }

    /// <summary>One discovered attachment with its resolved path, size and timestamp.</summary>
    public sealed class TicketAttachmentItem
    {
        public string DisplayName { get; init; } = string.Empty;
        public string ResolvedPath { get; init; } = string.Empty;
        public TicketAttachmentKind Kind { get; init; }
        /// <summary>Kind judged by the file extension alone; differs from <see cref="Kind"/> only for a missing target.</summary>
        public TicketAttachmentKind ExpectedKind { get; init; }
        public long SizeBytes { get; init; }
        public DateTime? LastWriteTimeUtc { get; init; }
        public TicketAttachmentSource Source { get; set; }
        /// <summary>The link target text as written in the spec, empty for a folder-only item.</summary>
        public string LinkTarget { get; init; } = string.Empty;

        public bool Exists => Kind != TicketAttachmentKind.Missing;

        public string SizeDisplay => Exists ? TicketAttachmentService.FormatSize(SizeBytes) : string.Empty;
    }

    /// <summary>
    /// Discovers ticket attachments from the <c>&lt;ticket&gt;/attachments/</c> folder beside the spec file
    /// (the layout the draft capture writes) and from relative Markdown image/file links in the spec text.
    /// A link whose target does not exist yields an honest <see cref="TicketAttachmentKind.Missing"/> item;
    /// nothing here throws for a bad path or an unreadable folder.
    /// </summary>
    public static class TicketAttachmentService
    {
        public const string AttachmentsFolderName = "attachments";

        private static readonly HashSet<string> ImageExtensions = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".tif", ".tiff", ".ico"
        };

        private static readonly HashSet<string> AudioExtensions = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            ".wav", ".mp3", ".m4a", ".wma", ".ogg", ".opus", ".aac", ".flac"
        };

        private static readonly HashSet<string> LogTextExtensions = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            ".log", ".txt", ".json", ".jsonl", ".csv", ".out", ".err", ".trace"
        };

        private static readonly Regex LinkPattern = new Regex(
            @"(?<bang>!?)\[(?:[^\[\]\\]|\\.)*\]\(\s*(?<target><[^>]+>|[^)\s]+)(?:\s+""[^""]*"")?\s*\)",
            RegexOptions.CultureInvariant);

        private static readonly Regex SchemePattern = new Regex(@"^[A-Za-z][A-Za-z0-9+.\-]*:", RegexOptions.CultureInvariant);

        /// <summary>The attachments folder of a spec: <c>&lt;specDir&gt;/&lt;specName&gt;/attachments</c>.</summary>
        public static string GetAttachmentsFolder(string specFilePath)
        {
            string dir = Path.GetDirectoryName(Path.GetFullPath(specFilePath)) ?? string.Empty;
            return Path.Combine(dir, Path.GetFileNameWithoutExtension(specFilePath), AttachmentsFolderName);
        }

        public static TicketAttachmentKind ClassifyExtension(string? pathOrName)
        {
            string ext = Path.GetExtension(pathOrName ?? string.Empty);
            if (ImageExtensions.Contains(ext)) return TicketAttachmentKind.Image;
            if (AudioExtensions.Contains(ext)) return TicketAttachmentKind.Audio;
            if (LogTextExtensions.Contains(ext)) return TicketAttachmentKind.LogText;
            return TicketAttachmentKind.Other;
        }

        public static string FormatSize(long bytes)
        {
            if (bytes < 1024) return bytes.ToString(CultureInfo.InvariantCulture) + " B";
            if (bytes < 1024L * 1024) return (bytes / 1024.0).ToString("0.#", CultureInfo.InvariantCulture) + " KB";
            return (bytes / (1024.0 * 1024)).ToString("0.#", CultureInfo.InvariantCulture) + " MB";
        }

        public static IReadOnlyList<TicketAttachmentItem> Discover(TicketWorkbenchDocument document)
        {
            if (document == null) throw new ArgumentNullException(nameof(document));
            return Discover(document.FilePath, document.NormalizedText);
        }

        public static IReadOnlyList<TicketAttachmentItem> Discover(string specFilePath, string? specText)
        {
            var result = new List<TicketAttachmentItem>();
            if (string.IsNullOrWhiteSpace(specFilePath)) return result;

            var byPath = new Dictionary<string, TicketAttachmentItem>(StringComparer.OrdinalIgnoreCase);
            string specDir = Path.GetDirectoryName(Path.GetFullPath(specFilePath)) ?? string.Empty;
            string folder = GetAttachmentsFolder(specFilePath);

            foreach (string file in EnumerateFolderFiles(folder))
            {
                TicketAttachmentItem item = BuildItem(file, TicketAttachmentSource.Folder, string.Empty);
                byPath[item.ResolvedPath] = item;
                result.Add(item);
            }

            foreach (LinkHit hit in EnumerateLinks(specText ?? string.Empty))
            {
                if (!TryResolveLocalTarget(specDir, hit.Target, out string full)) continue;
                TicketAttachmentKind byExt = ClassifyExtension(full);
                bool insideFolder = IsUnder(folder, full);
                if (!hit.IsImage && !insideFolder && byExt == TicketAttachmentKind.Other) continue;

                if (byPath.TryGetValue(full, out TicketAttachmentItem? existing))
                {
                    existing.Source |= TicketAttachmentSource.MarkdownLink;
                    continue;
                }
                TicketAttachmentItem item = BuildItem(full, TicketAttachmentSource.MarkdownLink, hit.Target);
                byPath[item.ResolvedPath] = item;
                result.Add(item);
            }
            return result;
        }

        private static TicketAttachmentItem BuildItem(string fullPath, TicketAttachmentSource source, string linkTarget)
        {
            TicketAttachmentKind expected = ClassifyExtension(fullPath);
            long size = 0;
            DateTime? stamp = null;
            bool exists = false;
            try
            {
                var info = new FileInfo(fullPath);
                if (info.Exists)
                {
                    exists = true;
                    size = info.Length;
                    stamp = info.LastWriteTimeUtc;
                }
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is NotSupportedException)
            {
                exists = false;
            }
            return new TicketAttachmentItem
            {
                DisplayName = Path.GetFileName(fullPath),
                ResolvedPath = fullPath,
                Kind = exists ? expected : TicketAttachmentKind.Missing,
                ExpectedKind = expected,
                SizeBytes = size,
                LastWriteTimeUtc = stamp,
                Source = source,
                LinkTarget = linkTarget
            };
        }

        private static IEnumerable<string> EnumerateFolderFiles(string folder)
        {
            var files = new List<string>();
            try
            {
                if (Directory.Exists(folder))
                {
                    files.AddRange(PqFileEngineBridge.ListFiles(folder));
                }
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                files.Clear();
            }
            files.Sort(StringComparer.OrdinalIgnoreCase);
            return files;
        }

        private readonly struct LinkHit
        {
            public LinkHit(string target, bool isImage)
            {
                Target = target;
                IsImage = isImage;
            }

            public string Target { get; }
            public bool IsImage { get; }
        }

        private static IEnumerable<LinkHit> EnumerateLinks(string text)
        {
            bool inFence = false;
            foreach (string line in text.Replace("\r\n", "\n").Split('\n'))
            {
                string trimmed = line.TrimStart();
                if (trimmed.StartsWith("```", StringComparison.Ordinal) || trimmed.StartsWith("~~~", StringComparison.Ordinal))
                {
                    inFence = !inFence;
                    continue;
                }
                if (inFence) continue;
                foreach (Match m in LinkPattern.Matches(line))
                {
                    string target = m.Groups["target"].Value;
                    if (target.Length > 1 && target[0] == '<' && target[target.Length - 1] == '>')
                    {
                        target = target.Substring(1, target.Length - 2);
                    }
                    yield return new LinkHit(target, m.Groups["bang"].Value.Length > 0);
                }
            }
        }

        private static bool TryResolveLocalTarget(string specDir, string rawTarget, out string fullPath)
        {
            fullPath = string.Empty;
            string target = (rawTarget ?? string.Empty).Trim();
            int cut = target.IndexOfAny(new[] { '#', '?' });
            if (cut >= 0) target = target.Substring(0, cut);
            if (target.Length == 0) return false;
            if (SchemePattern.IsMatch(target)) return false;
            if (target.StartsWith("/", StringComparison.Ordinal) || target.StartsWith("\\", StringComparison.Ordinal)) return false;
            try
            {
                string decoded = Uri.UnescapeDataString(target).Replace('/', Path.DirectorySeparatorChar);
                if (Path.IsPathRooted(decoded)) return false;
                fullPath = Path.GetFullPath(Path.Combine(specDir, decoded));
                return true;
            }
            catch (Exception ex) when (ex is ArgumentException || ex is NotSupportedException || ex is PathTooLongException || ex is UriFormatException)
            {
                return false;
            }
        }

        private static bool IsUnder(string folder, string fullPath)
        {
            string prefix = folder.TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
            return fullPath.StartsWith(prefix, StringComparison.OrdinalIgnoreCase);
        }
    }
}
