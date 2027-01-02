#nullable enable
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using PQShell.Modern.Data;

namespace PQShell.Modern.Dialogs
{
    public enum NewSpecTicketType
    {
        Feature = 0,
        Bug = 1,
        Hotfix = 2
    }

    public sealed class NewSpecAttachment
    {
        public string FilePath { get; }
        public bool IsPasted { get; }
        public bool IsVoiceAudio { get; }
        public string DisplayName { get; }

        public NewSpecAttachment(string filePath, bool isPasted, bool isVoiceAudio = false)
        {
            FilePath = filePath;
            IsPasted = isPasted;
            IsVoiceAudio = isVoiceAudio;
            DisplayName = NewSpecController.FormatAttachmentLabel(filePath, isPasted, isVoiceAudio);
        }

        public override string ToString() => DisplayName;
    }

    public sealed class NewSpecVoiceAttachmentOutcome
    {
        public bool DescriptionUpdated { get; set; }
        public string DescriptionText { get; set; } = string.Empty;
        public bool AudioAttached { get; set; }
        public string? AudioPath { get; set; }
        public string? WarningMessage { get; set; }
    }

    public sealed class NewSpecSubmitOutcome
    {
        public bool Success { get; set; }
        public string Message { get; set; } = string.Empty;
        public string FullErrorText { get; set; } = string.Empty;
        public bool OfferAllowClosedDuplicate { get; set; }
        public bool OfferErrorDetails { get; set; }
    }

    /// <summary>
    /// Pure-.NET controller for New Specification capture preserving <c>0-100</c> / Auto complexity
    /// mapping, ticket type prefix/pin coupling, attachments, clipboard paste temp files, and
    /// <c>-AllowClosedDuplicate</c> retry on exit code 3.
    /// </summary>
    public sealed class NewSpecController
    {
        public const string EmptyDescriptionMessage = "Please provide a description of the task or defect.";
        public const string CreateSpecificationCaption = "Create specification";
        public const string CreateSpecificationPrimaryCaption = "Create specification (Ctrl+Enter)";
        public const string CreatingSpecificationCaption = "Creating..";
        public const string SubmitShortcutText = "Ctrl+Enter";
        public const string CancelCaption = "Cancel";
        public const string CancelShortcutText = "Esc";

        public static bool IsSubmitShortcut(bool isEnterKey, bool isControlDown, bool isAltDown, bool isShiftDown)
        {
            return isEnterKey && isControlDown && !isAltDown && !isShiftDown;
        }

        public static readonly IReadOnlyList<(string Id, string Caption)> ComplexityPresets = new[]
        {
            ("auto", "Auto (estimated automatically)"),
            ("light", "light - simple fix or small chore"),
            ("medium", "medium - level picked by the owner at capture"),
            ("hard", "hard - complex task or deep defect"),
            ("exact", "exact grade - 0-39 light, 40-69 medium, 70-100 hard")
        };

        private readonly List<NewSpecAttachment> _attachments = new List<NewSpecAttachment>();

        public IReadOnlyList<NewSpecAttachment> Attachments => _attachments;

        public string PasteDirectory { get; }

        public NewSpecController(string? pasteDirOverride = null)
        {
            PasteDirectory = string.IsNullOrWhiteSpace(pasteDirOverride)
                ? Path.Combine(Path.GetTempPath(), $"pq_attach_{Guid.NewGuid():N}")
                : Path.GetFullPath(pasteDirOverride);
        }

        /// <summary>
        /// Maps complexity preset selection and exact grade (<c>0-100</c>) to <c>spec-draft.ps1</c>'s
        /// <c>-Complexity</c> token. Exact grades are zero-padded to at least 2 digits because a
        /// single digit <c>d</c> is read as <c>d*10+5</c> (TASK-FLOW 0.71 section 47).
        /// </summary>
        public static string MapComplexitySelection(string? selected, int grade)
        {
            if (string.IsNullOrWhiteSpace(selected))
            {
                return string.Empty;
            }
            string trimmed = selected.Trim();
            if (string.Equals(trimmed, "auto", StringComparison.OrdinalIgnoreCase)
                || trimmed.StartsWith("Auto", StringComparison.OrdinalIgnoreCase)
                || trimmed.IndexOf("not assessed at capture", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                return string.Empty;
            }
            if (string.Equals(trimmed, "exact", StringComparison.OrdinalIgnoreCase)
                || trimmed.StartsWith("exact grade", StringComparison.OrdinalIgnoreCase))
            {
                return Math.Clamp(grade, 0, 100).ToString("00", CultureInfo.InvariantCulture) + " pinned";
            }
            if (string.Equals(trimmed, "light", StringComparison.OrdinalIgnoreCase)
                || trimmed.StartsWith("light", StringComparison.OrdinalIgnoreCase))
            {
                return "light";
            }
            if (string.Equals(trimmed, "hard", StringComparison.OrdinalIgnoreCase)
                || trimmed.StartsWith("hard", StringComparison.OrdinalIgnoreCase))
            {
                return "hard";
            }
            if (string.Equals(trimmed, "medium", StringComparison.OrdinalIgnoreCase)
                || trimmed.StartsWith("medium", StringComparison.OrdinalIgnoreCase))
            {
                return "medium - level picked by the owner at capture";
            }
            return string.Empty;
        }

        public static (string Slug, bool Pin) ApplyTicketTypeChange(
            NewSpecTicketType type,
            string? currentSlug,
            bool currentPin,
            ref bool pinTickedByType)
        {
            string baseSlug = (currentSlug ?? string.Empty).Trim();
            foreach (string prefix in new[] { "bugfix-", "hotfix-" })
            {
                if (baseSlug.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
                {
                    baseSlug = baseSlug.Substring(prefix.Length);
                }
            }

            string updatedSlug = type switch
            {
                NewSpecTicketType.Bug => "bugfix-" + baseSlug,
                NewSpecTicketType.Hotfix => "hotfix-" + baseSlug,
                _ => baseSlug
            };

            bool updatedPin = currentPin;
            if (type == NewSpecTicketType.Hotfix && !updatedPin)
            {
                updatedPin = true;
                pinTickedByType = true;
            }
            else if (type != NewSpecTicketType.Hotfix && pinTickedByType)
            {
                updatedPin = false;
                pinTickedByType = false;
            }
            return (updatedSlug, updatedPin);
        }

        public static string FormatAttachmentLabel(string filePath, bool isPasted, bool isVoiceAudio = false)
        {
            string name = Path.GetFileName(filePath);
            if (string.IsNullOrEmpty(name)) name = filePath;
            if (isVoiceAudio) return $"{name} (voice audio)";
            return isPasted ? $"{name} (pasted)" : name;
        }

        public static bool ShouldOfferErrorDetails(string? msg)
        {
            if (string.IsNullOrEmpty(msg)) return false;
            return msg.Length > 100
                || msg.IndexOf('\n') >= 0
                || msg.IndexOf('\r') >= 0;
        }

        public bool TryAddAttachment(string? filePath, bool isPasted, out string? error)
        {
            return TryAddAttachment(filePath, isPasted, isVoiceAudio: false, out error);
        }

        public bool TryAddVoiceAudioAttachment(string? wavPath, out string? error)
        {
            return TryAddAttachment(wavPath, isPasted: false, isVoiceAudio: true, out error);
        }

        private bool TryAddAttachment(string? filePath, bool isPasted, bool isVoiceAudio, out string? error)
        {
            error = null;
            if (string.IsNullOrWhiteSpace(filePath))
            {
                error = "Attachment path is empty.";
                return false;
            }
            string path = filePath.Trim();
            if (path.Contains(';'))
            {
                error = $"A file name with ';' cannot be attached: {Path.GetFileName(path)}. Rename it and add it again.";
                return false;
            }
            if (!File.Exists(path))
            {
                error = $"Only files can be attached: {path}";
                return false;
            }
            if (_attachments.Any(a => string.Equals(a.FilePath, path, StringComparison.OrdinalIgnoreCase)))
            {
                return true;
            }
            _attachments.Add(new NewSpecAttachment(path, isPasted, isVoiceAudio));
            return true;
        }

        /// <summary>
        /// Appends verbatim dictated text to the editable description without rewriting spoken
        /// wording and automatically attaches the preserved audio clip outside PasteDirectory.
        /// </summary>
        public NewSpecVoiceAttachmentOutcome ApplyDictatedTranscript(
            string? existingDescription,
            string? dictatedText,
            string? audioAttachmentPath)
        {
            string existing = existingDescription ?? string.Empty;
            string spoken = (dictatedText ?? string.Empty).Trim();
            string merged = existing;
            bool updated = false;

            if (spoken.Length > 0)
            {
                if (string.IsNullOrWhiteSpace(existing))
                {
                    merged = spoken;
                }
                else
                {
                    string trimmed = existing.TrimEnd();
                    char last = trimmed[trimmed.Length - 1];
                    merged = (last == '\n' || last == '\r') ? existing + spoken : trimmed + " " + spoken;
                }
                updated = true;
            }

            bool attached = false;
            string? warning = null;
            if (!string.IsNullOrWhiteSpace(audioAttachmentPath))
            {
                if (TryAddVoiceAudioAttachment(audioAttachmentPath, out string? attachErr))
                {
                    attached = true;
                }
                else
                {
                    warning = attachErr;
                }
            }

            return new NewSpecVoiceAttachmentOutcome
            {
                DescriptionUpdated = updated,
                DescriptionText = merged,
                AudioAttached = attached,
                AudioPath = attached ? audioAttachmentPath?.Trim() : null,
                WarningMessage = warning
            };
        }

        public int RemoveAttachments(IEnumerable<string>? paths)
        {
            if (paths == null) return 0;
            var removeSet = new HashSet<string>(paths, StringComparer.OrdinalIgnoreCase);
            return _attachments.RemoveAll(a => removeSet.Contains(a.FilePath));
        }

        public void ClearAttachments()
        {
            _attachments.Clear();
        }

        public string SavePastedPngBytes(byte[] pngBytes, DateTime? now = null)
        {
            if (pngBytes == null || pngBytes.Length == 0)
            {
                throw new ArgumentException("Clipboard image bytes are empty.", nameof(pngBytes));
            }
            if (!Directory.Exists(PasteDirectory))
            {
                Directory.CreateDirectory(PasteDirectory);
            }
            DateTime stamp = now ?? DateTime.Now;
            string baseName = $"screenshot-{stamp:yyyyMMdd-HHmmss}";
            string target = Path.Combine(PasteDirectory, baseName + ".png");
            int n = 2;
            while (File.Exists(target))
            {
                target = Path.Combine(PasteDirectory, $"{baseName}-{n}.png");
                n++;
            }
            File.WriteAllBytes(target, pngBytes);
            TryAddAttachment(target, isPasted: true, out _);
            return target;
        }

        public void CleanupPasteDir()
        {
            CleanupPasteDir(PasteDirectory);
        }

        public static void CleanupPasteDir(string? pasteDir)
        {
            if (string.IsNullOrWhiteSpace(pasteDir) || !Directory.Exists(pasteDir))
            {
                return;
            }
            try
            {
                PqFileEngineBridge.DeleteDirectoryRecursive(pasteDir, permanent: true, noUndo: true);
            }
            catch
            {
                // Best-effort cleanup of temp pasted screenshot directory.
            }
        }

        public bool TryBuildDraftRequest(
            string? projectKey,
            string? slug,
            string? description,
            string? complexitySelection,
            int exactGrade,
            bool pin,
            bool allowClosedDuplicate,
            out DraftSpecRequest? request,
            out string? error)
        {
            request = null;
            if (string.IsNullOrWhiteSpace(projectKey))
            {
                error = "Please select a target repository project.";
                return false;
            }
            string cleanDesc = (description ?? string.Empty).Trim();
            if (cleanDesc.Length == 0)
            {
                error = EmptyDescriptionMessage;
                return false;
            }

            string cleanSlug = Regex.Replace((slug ?? string.Empty).Trim().ToLowerInvariant(), @"\s+", "-");
            // A type prefix alone asks spec-draft to generate the rest from the description.
            if (cleanSlug.Length > 0 && cleanSlug != "bugfix-" && cleanSlug != "hotfix-"
                && (!Regex.IsMatch(cleanSlug, @"^[a-z0-9][a-z0-9_-]*[a-z0-9]$|^[a-z0-9]$")
                    || cleanSlug.StartsWith("spec_", StringComparison.Ordinal)))
            {
                error = "Short name: use letters a-z, digits, spaces, - or _. Start and end with a letter or digit and avoid the spec_ prefix.";
                return false;
            }

            request = new DraftSpecRequest
            {
                ProjectKey = projectKey.Trim(),
                Slug = cleanSlug,
                TextContent = cleanDesc,
                Complexity = MapComplexitySelection(complexitySelection, exactGrade),
                Pin = pin,
                AllowClosedDuplicate = allowClosedDuplicate,
                Attachments = _attachments.Select(a => a.FilePath).ToArray()
            };
            error = null;
            return true;
        }

        public static NewSpecSubmitOutcome EvaluateSubmitResult(PortfolioCliResult result)
        {
            if (result == null)
            {
                return new NewSpecSubmitOutcome { Success = false, Message = "No result returned." };
            }
            if (result.Success)
            {
                return new NewSpecSubmitOutcome
                {
                    Success = true,
                    Message = (result.Output ?? string.Empty).Trim()
                };
            }

            string full = result.Message;
            bool isClosedDup = result.ExitCode == 3;
            string message = isClosedDup
                ? full + " Tick 'Create anyway (allow closed duplicate)' and click Create specification to capture a regression."
                : full;
            return new NewSpecSubmitOutcome
            {
                Success = false,
                Message = message,
                FullErrorText = full,
                OfferAllowClosedDuplicate = isClosedDup,
                OfferErrorDetails = ShouldOfferErrorDetails(full)
            };
        }

        public static string FormatSuccessNotice(string? rawOutput)
        {
            string firstLine = ExtractFirstNonEmptyLine(rawOutput);
            if (firstLine.Length == 0)
            {
                return "Specification drafted.";
            }
            if (firstLine.StartsWith("Specification drafted", StringComparison.OrdinalIgnoreCase))
            {
                return firstLine;
            }
            return $"Specification drafted: {firstLine}";
        }

        public static (string StatusLine, string FullDetails) FormatUnexpectedError(Exception ex, string? logRelativePath = null)
        {
            string typeName = ex.GetType().FullName ?? ex.GetType().Name;
            string logHint = string.IsNullOrWhiteSpace(logRelativePath)
                ? "the portfolio log folder"
                : logRelativePath.Trim();
            string statusLine = $"Could not create specification: {ex.Message} Use 'View error details..' or see {logHint}.";
            string details = $"Exception: {typeName}{Environment.NewLine}Message: {ex.Message}{Environment.NewLine}Log: {logHint}";
            if (!string.IsNullOrWhiteSpace(ex.StackTrace))
            {
                details += $"{Environment.NewLine}{Environment.NewLine}{ex.StackTrace.TrimEnd()}";
            }
            return (statusLine, details);
        }

        internal static string ExtractFirstNonEmptyLine(string? text)
        {
            if (string.IsNullOrWhiteSpace(text))
            {
                return string.Empty;
            }
            foreach (string raw in text.Split(new[] { "\r\n", "\n" }, StringSplitOptions.RemoveEmptyEntries))
            {
                string trimmed = raw.Trim();
                if (trimmed.Length > 0)
                {
                    return trimmed;
                }
            }
            return string.Empty;
        }
    }

    public sealed class PermissionModeOption
    {
        public string WireValue { get; }
        public string DisplayText { get; }
        public string Description { get; }
        public bool IsMostPermissive { get; }

        public PermissionModeOption(string wireValue, string displayText, string description, bool isMostPermissive = false)
        {
            WireValue = wireValue;
            DisplayText = displayText;
            Description = description;
            IsMostPermissive = isMostPermissive;
        }

        public override string ToString() => DisplayText;
    }

    /// <summary>
    /// Pure-.NET controller for Register Project dialog copy, permission mode options, error
    /// formatting, and <c>pq register</c> argument construction.
    /// </summary>
    public static class RegisterProjectController
    {
        public const bool DefaultEnableImmediately = false;

        public static IReadOnlyList<PermissionModeOption> GetPermissionModeOptions()
        {
            return new[]
            {
                new PermissionModeOption(
                    "bypassPermissions",
                    "Full automatic access - run tools without prompts (most permissive)",
                    "Most permissive (default): automated runs can edit files and run commands without confirmation prompts.",
                    isMostPermissive: true),
                new PermissionModeOption(
                    "acceptEdits",
                    "Auto-accept file edits - ask before running commands",
                    "Automated runs apply file edits directly but still require permission for other tools or commands."),
                new PermissionModeOption(
                    "auto",
                    "Automatic (provider default) - let the agent choose",
                    "Uses the AI agent's own automatic permission policy for unattended work."),
                new PermissionModeOption(
                    "manual",
                    "Manual approval - require approval for each action",
                    "Asks for approval before edits and commands; best for supervised sessions rather than unattended runs."),
                new PermissionModeOption(
                    "dontAsk",
                    "Pre-approved only - block actions not already allowed",
                    "Never prompts; runs only actions already allowed in the project settings and denies everything else."),
                new PermissionModeOption(
                    "plan",
                    "Plan only (read-only) - inspect and propose changes",
                    "Read-only planning mode; automated runs analyze and plan work without editing files or running tools.")
            };
        }

        public static string FormatRegistrationError(string? rawMessage)
        {
            string trimmed = (rawMessage ?? string.Empty).Trim();
            if (trimmed.Length == 0)
            {
                return "Registration could not be completed. Check the folder path and try again.";
            }

            Match m = Regex.Match(trimmed, @"^(?:pq:\s*)?([A-Za-z][A-Za-z0-9]*)\s*-\s*(.+)$", RegexOptions.Singleline);
            if (!m.Success)
            {
                return trimmed;
            }

            string code = m.Groups[1].Value;
            string detail = m.Groups[2].Value.Trim();
            switch (code)
            {
                case "StampMissing":
                    return "This folder is not set up for the portfolio yet. Initialize the project or adopt the SZA Unified Rules in that folder first (run /adopt-canon in an assistant session there), then register it again.";
                case "RepoKeyInvalid":
                    return "The repository key is not valid. Enter a short lowercase name starting with a letter and a non-digit second character, using only letters, digits, and hyphens (for example, my-app).";
                case "RepoKeyTaken":
                    Match km = Regex.Match(detail, @"^key '([^']+)' is registered for (.+)$");
                    if (km.Success)
                    {
                        return $"The repository key '{km.Groups[1].Value}' is already used by another project ({km.Groups[2].Value.Trim()}). Enter a different Repository Key and try again.";
                    }
                    return "That repository key is already used by another registered project. Enter a different Repository Key and try again.";
                case "RepoPathNotAbsolute":
                    return @"Please enter a full folder path (for example, C:\Projects\my-app) or choose the folder with Browse..";
                default:
                    return trimmed;
            }
        }

        public static bool TryBuildRegisterArgs(
            string? repoPath,
            string? repoKey,
            string? permissionMode,
            bool enableImmediately,
            out string[] args,
            out string? error)
        {
            string rawPath = (repoPath ?? string.Empty).Trim();
            if (rawPath.Length == 0 || !Directory.Exists(rawPath))
            {
                args = Array.Empty<string>();
                error = "Please select a valid existing directory path.";
                return false;
            }

            string fullPath;
            try
            {
                fullPath = Path.GetFullPath(rawPath);
            }
            catch (Exception ex)
            {
                args = Array.Empty<string>();
                error = $"Invalid directory path: {ex.Message}";
                return false;
            }

            var list = new List<string> { "register", "-Path", fullPath };
            string key = (repoKey ?? string.Empty).Trim();
            if (key.Length > 0)
            {
                list.Add("-Key");
                list.Add(key);
            }
            string mode = (permissionMode ?? string.Empty).Trim();
            if (mode.Length > 0)
            {
                list.Add("-PermissionMode");
                list.Add(mode);
            }
            if (enableImmediately)
            {
                list.Add("-Enable");
            }

            args = list.ToArray();
            error = null;
            return true;
        }

        public static string FormatSuccessNotice(string? rawOutput)
        {
            string firstLine = NewSpecController.ExtractFirstNonEmptyLine(rawOutput);
            if (firstLine.Length == 0)
            {
                return "Project registered.";
            }
            if (firstLine.StartsWith("Project registered", StringComparison.OrdinalIgnoreCase))
            {
                return firstLine;
            }
            return $"Project registered: {firstLine}";
        }

        public static (string StatusLine, string FullDetails) FormatUnexpectedError(Exception ex, string? logRelativePath = null)
        {
            string typeName = ex.GetType().FullName ?? ex.GetType().Name;
            string logHint = string.IsNullOrWhiteSpace(logRelativePath)
                ? "the portfolio log folder"
                : logRelativePath.Trim();
            string statusLine = $"Could not register project: {ex.Message} Use 'View error details..' or see {logHint}.";
            string details = $"Exception: {typeName}{Environment.NewLine}Message: {ex.Message}{Environment.NewLine}Log: {logHint}";
            if (!string.IsNullOrWhiteSpace(ex.StackTrace))
            {
                details += $"{Environment.NewLine}{Environment.NewLine}{ex.StackTrace.TrimEnd()}";
            }
            return (statusLine, details);
        }
    }
}
