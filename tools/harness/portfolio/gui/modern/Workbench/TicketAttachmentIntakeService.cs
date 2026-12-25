#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;

namespace PQShell.Modern.Workbench
{
    public enum TicketAttachmentIntakeOutcome
    {
        Imported = 0,
        PartiallyImported = 1,
        NothingToImport = 2,
        BlockedReadOnly = 3,
        Failed = 4
    }

    public sealed class TicketAttachmentIntakeItemResult
    {
        public string SourcePath { get; init; } = string.Empty;
        public string DestinationPath { get; init; } = string.Empty;
        public bool Success { get; init; }
        public string Message { get; init; } = string.Empty;
        public string MarkdownLink { get; init; } = string.Empty;
    }

    public sealed class TicketAttachmentIntakeResult
    {
        public TicketAttachmentIntakeOutcome Outcome { get; init; }
        public string Message { get; init; } = string.Empty;
        public IReadOnlyList<TicketAttachmentIntakeItemResult> Items { get; init; } = Array.Empty<TicketAttachmentIntakeItemResult>();

        public bool Success => Outcome == TicketAttachmentIntakeOutcome.Imported || Outcome == TicketAttachmentIntakeOutcome.PartiallyImported;

        /// <summary>Relative Markdown links of the files that were copied, ready for <see cref="TicketAttachmentIntakeService.AppendAttachmentLinks"/>.</summary>
        public IReadOnlyList<string> MarkdownLinks => Items.Where(i => i.Success).Select(i => i.MarkdownLink).ToList();
    }

    /// <summary>
    /// Non-destructive attachment intake: copies files (or a clipboard PNG) byte for byte into the ticket's
    /// <c>attachments/</c> folder under a collision-safe <c>NN__name</c> filename. It never overwrites, never
    /// deletes an existing attachment, and refuses an archived/read-only ticket before touching the disk.
    /// </summary>
    public sealed class TicketAttachmentIntakeService
    {
        private static readonly byte[] PngSignature = { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
        private const int MaxUniqueAttempts = 9999;

        private readonly Func<DateTimeOffset> _clock;

        public TicketAttachmentIntakeService(Func<DateTimeOffset>? clock = null)
        {
            _clock = clock ?? (() => DateTimeOffset.Now);
        }

        public TicketAttachmentIntakeResult ImportFiles(TicketWorkbenchDocument document, IEnumerable<string>? sourcePaths)
        {
            TicketAttachmentIntakeResult? blocked = GuardReadOnly(document);
            if (blocked != null) return blocked;

            List<string> paths = (sourcePaths ?? Array.Empty<string>()).Where(p => !string.IsNullOrWhiteSpace(p)).ToList();
            if (paths.Count == 0) return Nothing("No files to import.");

            string folder = TicketAttachmentService.GetAttachmentsFolder(document.FilePath);
            var items = new List<TicketAttachmentIntakeItemResult>();
            foreach (string source in paths)
            {
                items.Add(CopyOne(document, folder, source));
            }
            return Summarize(items);
        }

        public TicketAttachmentIntakeResult ImportPng(TicketWorkbenchDocument document, byte[]? pngBytes)
        {
            TicketAttachmentIntakeResult? blocked = GuardReadOnly(document);
            if (blocked != null) return blocked;
            if (pngBytes == null || pngBytes.Length == 0) return Nothing("The clipboard holds no image.");
            if (!HasPngSignature(pngBytes))
            {
                return new TicketAttachmentIntakeResult
                {
                    Outcome = TicketAttachmentIntakeOutcome.Failed,
                    Message = "Clipboard image data is not a PNG stream; nothing was written."
                };
            }

            string folder = TicketAttachmentService.GetAttachmentsFolder(document.FilePath);
            string name = "clipboard-" + _clock().ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture) + ".png";
            try
            {
                Directory.CreateDirectory(folder);
                string dest = WriteUnique(folder, name, stream => stream.Write(pngBytes, 0, pngBytes.Length));
                return Summarize(new[]
                {
                    new TicketAttachmentIntakeItemResult
                    {
                        SourcePath = "(clipboard image)",
                        DestinationPath = dest,
                        Success = true,
                        Message = "Saved clipboard image.",
                        MarkdownLink = BuildMarkdownLink(document.FilePath, dest)
                    }
                });
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return new TicketAttachmentIntakeResult
                {
                    Outcome = TicketAttachmentIntakeOutcome.Failed,
                    Message = "Could not save the clipboard image: " + ex.Message
                };
            }
        }

        /// <summary>
        /// Clipboard rule: a file-drop list wins (an Explorer copy also carries a preview bitmap that must
        /// not be saved a second time); a bare image is saved as a timestamped PNG.
        /// </summary>
        public TicketAttachmentIntakeResult ImportClipboard(TicketWorkbenchDocument document, byte[]? pngBytes, IEnumerable<string>? fileDropList)
        {
            List<string> files = (fileDropList ?? Array.Empty<string>()).Where(p => !string.IsNullOrWhiteSpace(p)).ToList();
            if (files.Count > 0) return ImportFiles(document, files);
            return ImportPng(document, pngBytes);
        }

        /// <summary>Relative link in the form the draft capture writes: <c>&lt;ticket&gt;/attachments/&lt;file&gt;</c>.</summary>
        public static string BuildMarkdownLink(string specFilePath, string attachmentPath)
        {
            string ticketFolder = Path.GetFileNameWithoutExtension(specFilePath);
            string name = Path.GetFileName(attachmentPath);
            string shown = System.Text.RegularExpressions.Regex.Replace(name, @"^\d{2,}__", string.Empty);
            string label = shown.Replace("\\", "\\\\").Replace("[", "\\[").Replace("]", "\\]");
            string url = Uri.EscapeDataString(ticketFolder) + "/" + TicketAttachmentService.AttachmentsFolderName + "/" + Uri.EscapeDataString(name);
            string prefix = TicketAttachmentService.ClassifyExtension(name) == TicketAttachmentKind.Image ? "!" : string.Empty;
            return prefix + "[" + label + "](" + url + ")";
        }

        /// <summary>
        /// Adds links to the spec's <c>**Attachments:**</c> list (creating it at the end when absent). Works on
        /// LF-normalized text and returns new text; it never removes a line.
        /// </summary>
        public static string AppendAttachmentLinks(string text, IEnumerable<string>? links)
        {
            List<string> entries = (links ?? Array.Empty<string>()).Where(l => !string.IsNullOrWhiteSpace(l)).Select(l => "- " + l).ToList();
            string source = text ?? string.Empty;
            if (entries.Count == 0) return source;

            List<string> lines = source.Split('\n').ToList();
            int header = lines.FindIndex(l => l.Trim() == "**Attachments:**");
            if (header >= 0)
            {
                int end = header + 1;
                while (end < lines.Count && lines[end].TrimStart().StartsWith("- ", StringComparison.Ordinal)) end++;
                lines.InsertRange(end, entries);
                return string.Join("\n", lines);
            }
            var sb = new StringBuilder(source.TrimEnd('\n'));
            sb.Append("\n\n**Attachments:**\n").Append(string.Join("\n", entries)).Append('\n');
            return sb.ToString();
        }

        private static TicketAttachmentIntakeResult? GuardReadOnly(TicketWorkbenchDocument document)
        {
            if (document == null) throw new ArgumentNullException(nameof(document));
            if (!document.Metadata.IsReadOnly) return null;
            string reason = string.IsNullOrWhiteSpace(document.Metadata.ReadOnlyReason) ? "the ticket is read-only" : document.Metadata.ReadOnlyReason;
            return new TicketAttachmentIntakeResult
            {
                Outcome = TicketAttachmentIntakeOutcome.BlockedReadOnly,
                Message = "Attachments cannot be added: " + reason
            };
        }

        private static TicketAttachmentIntakeResult Nothing(string message)
        {
            return new TicketAttachmentIntakeResult { Outcome = TicketAttachmentIntakeOutcome.NothingToImport, Message = message };
        }

        private static TicketAttachmentIntakeResult Summarize(IReadOnlyList<TicketAttachmentIntakeItemResult> items)
        {
            int ok = items.Count(i => i.Success);
            TicketAttachmentIntakeOutcome outcome = ok == items.Count
                ? TicketAttachmentIntakeOutcome.Imported
                : ok == 0 ? TicketAttachmentIntakeOutcome.Failed : TicketAttachmentIntakeOutcome.PartiallyImported;
            return new TicketAttachmentIntakeResult
            {
                Outcome = outcome,
                Items = items,
                Message = ok.ToString(CultureInfo.InvariantCulture) + " of " + items.Count.ToString(CultureInfo.InvariantCulture) + " file(s) added to attachments."
            };
        }

        private static TicketAttachmentIntakeItemResult CopyOne(TicketWorkbenchDocument document, string folder, string source)
        {
            try
            {
                if (!File.Exists(source))
                {
                    return new TicketAttachmentIntakeItemResult { SourcePath = source, Success = false, Message = "Source file not found." };
                }
                Directory.CreateDirectory(folder);
                string baseName = SanitizeFileName(Path.GetFileName(source));
                string dest = WriteUnique(folder, baseName, output =>
                {
                    using var input = new FileStream(source, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                    input.CopyTo(output);
                });
                return new TicketAttachmentIntakeItemResult
                {
                    SourcePath = source,
                    DestinationPath = dest,
                    Success = true,
                    Message = "Copied.",
                    MarkdownLink = BuildMarkdownLink(document.FilePath, dest)
                };
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException || ex is NotSupportedException)
            {
                return new TicketAttachmentIntakeItemResult { SourcePath = source, Success = false, Message = ex.Message };
            }
        }

        /// <summary>Creates <c>NN__name</c> with CreateNew so an existing file is never opened for writing.</summary>
        private static string WriteUnique(string folder, string baseName, Action<Stream> writer)
        {
            for (int n = 1; n <= MaxUniqueAttempts; n++)
            {
                string dest = Path.Combine(folder, n.ToString("D2", CultureInfo.InvariantCulture) + "__" + baseName);
                if (File.Exists(dest)) continue;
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
                    {
                        writer(stream);
                    }
                    completed = true;
                    return dest;
                }
                finally
                {
                    if (!completed)
                    {
                        TryDeletePartial(dest);
                    }
                }
            }
            throw new IOException("No free attachment filename for '" + baseName + "'.");
        }

        private static void TryDeletePartial(string path)
        {
            try { File.Delete(path); }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException) { }
        }

        private static string SanitizeFileName(string name)
        {
            char[] invalid = Path.GetInvalidFileNameChars();
            var sb = new StringBuilder(name.Length);
            foreach (char c in name) sb.Append(Array.IndexOf(invalid, c) >= 0 ? '_' : c);
            string cleaned = sb.ToString().Trim();
            return cleaned.Length == 0 ? "attachment" : cleaned;
        }

        private static bool HasPngSignature(byte[] bytes)
        {
            if (bytes.Length < PngSignature.Length) return false;
            for (int i = 0; i < PngSignature.Length; i++)
            {
                if (bytes[i] != PngSignature[i]) return false;
            }
            return true;
        }
    }
}
