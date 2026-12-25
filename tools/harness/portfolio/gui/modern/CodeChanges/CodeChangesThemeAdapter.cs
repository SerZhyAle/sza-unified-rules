#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using PQShell.Modern.Surfaces;

namespace PQShell.Modern.CodeChanges
{
    public enum SafetyNetFreshnessLevel
    {
        Fresh = 0,
        Amber = 1,
        Red = 2,
        Unreadable = 3,
        NotConfigured = 4
    }

    /// <summary>
    /// Semantic <c>Sza.UiKit 0.19.1</c> palette role mapping with non-color badge and accessible
    /// label so Light, Dark, and High Contrast themes switch cleanly and color is never the sole cue.
    /// </summary>
    public sealed class CodeChangesTone
    {
        public CodeChangesTone(
            string fillRole,
            string inkRole,
            string borderRole,
            string badge,
            string accessibleLabel)
        {
            FillRole = fillRole ?? string.Empty;
            InkRole = inkRole ?? string.Empty;
            BorderRole = borderRole ?? string.Empty;
            Badge = badge ?? string.Empty;
            AccessibleLabel = accessibleLabel ?? string.Empty;
        }

        public string FillRole { get; }
        public string InkRole { get; }
        public string BorderRole { get; }
        public string Badge { get; }
        public string AccessibleLabel { get; }
    }

    /// <summary>
    /// Maps Code Changes file states, repository states, Safety-Net freshness levels, and banner
    /// states exclusively to <c>Sza.UiKit 0.19.1</c> semantic theme role names (zero hex colors).
    /// </summary>
    public static class CodeChangesThemeAdapter
    {
        public static CodeChangesTone ForFileChange(FileChangeKind kind)
        {
            return kind switch
            {
                FileChangeKind.Modified => new CodeChangesTone("WarningTint", "WarningInk", "Warning", "M", "Modified"),
                FileChangeKind.Added => new CodeChangesTone("SuccessTint", "SuccessInk", "Success", "A", "Added"),
                FileChangeKind.Deleted => new CodeChangesTone("DangerTint", "DangerInk", "DangerFrame", "D", "Deleted"),
                FileChangeKind.Renamed => new CodeChangesTone("InfoTint", "InfoInk", "Info", "R", "Renamed"),
                FileChangeKind.Untracked => new CodeChangesTone("Band", "InfoInk", "Border", "?", "Untracked"),
                _ => new CodeChangesTone("Band", "InfoInk", "Border", "?", "Untracked")
            };
        }

        public static CodeChangesTone ForRepoState(RepoWorkingTreeState state)
        {
            return state switch
            {
                RepoWorkingTreeState.Clean => new CodeChangesTone("SuccessTint", "SuccessInk", "Hairline", "Clean", "Clean working tree"),
                RepoWorkingTreeState.Dirty => new CodeChangesTone("InfoTint", "InfoInk", "Border", "Changed", "Uncommitted changes"),
                RepoWorkingTreeState.NotGit => new CodeChangesTone("Band", "TextMuted", "Hairline", "Not git", "Not a git repository"),
                RepoWorkingTreeState.Unreadable => new CodeChangesTone("DangerTint", "DangerInk", "DangerFrame", "Unreadable", "Unreadable folder"),
                _ => new CodeChangesTone("DangerTint", "DangerInk", "DangerFrame", "Unreadable", "Unreadable folder")
            };
        }

        public static CodeChangesTone ForSafetyNetFreshness(SafetyNetFreshnessLevel level)
        {
            return level switch
            {
                SafetyNetFreshnessLevel.Fresh => new CodeChangesTone("SuccessTint", "SuccessInk", "Success", "[OK] Fresh", "Backup fresh"),
                SafetyNetFreshnessLevel.Amber => new CodeChangesTone("WarningTint", "WarningInk", "Warning", "[WARN] Due soon", "Backup aging"),
                SafetyNetFreshnessLevel.Red => new CodeChangesTone("DangerTint", "DangerInk", "DangerFrame", "[OVERDUE] Stale", "Backup overdue"),
                SafetyNetFreshnessLevel.Unreadable => new CodeChangesTone("DangerTint", "DangerInk", "DangerFrame", "[ERR] Unreadable", "Backup unreadable"),
                SafetyNetFreshnessLevel.NotConfigured => new CodeChangesTone("Band", "TextMuted", "Hairline", "[--] Not configured", "Safety-Net not configured"),
                _ => new CodeChangesTone("Band", "TextMuted", "Hairline", "[--] Not configured", "Safety-Net not configured")
            };
        }

        public static CodeChangesTone ForSafetyNetFreshness(string? levelName)
        {
            if (string.IsNullOrWhiteSpace(levelName))
            {
                return ForSafetyNetFreshness(SafetyNetFreshnessLevel.NotConfigured);
            }

            string key = levelName.Trim().ToLowerInvariant();
            SafetyNetFreshnessLevel parsed = key switch
            {
                "fresh" or "green" or "ok" => SafetyNetFreshnessLevel.Fresh,
                "amber" or "warning" or "warn" or "duesoon" or "due soon" => SafetyNetFreshnessLevel.Amber,
                "red" or "overdue" or "stale" or "danger" => SafetyNetFreshnessLevel.Red,
                "unreadable" or "error" or "err" => SafetyNetFreshnessLevel.Unreadable,
                "notconfigured" or "not configured" or "none" or "disabled" => SafetyNetFreshnessLevel.NotConfigured,
                _ => SafetyNetFreshnessLevel.NotConfigured
            };
            return ForSafetyNetFreshness(parsed);
        }

        public static CodeChangesTone ForActiveLiveBadge()
        {
            return new CodeChangesTone("InfoTint", "InfoInk", "Info", "[LIVE]", "Live watched repository");
        }

        public static CodeChangesTone ForPassBanner()
        {
            return new CodeChangesTone("InfoTint", "InfoInk", "Border", "[PASS]", "Pass-scoped context");
        }

        public static CodeChangesTone ForGuardBanner(bool isBinary, bool isError)
        {
            if (isError)
            {
                return new CodeChangesTone("DangerTint", "DangerInk", "DangerFrame", "[ERR]", "Diff load error");
            }

            if (isBinary)
            {
                return new CodeChangesTone("Band", "TextMuted", "Border", "[BIN]", "Binary file");
            }

            return new CodeChangesTone("WarningTint", "WarningInk", "Warning", "[CAP]", "Diff truncated");
        }

        public static IReadOnlyCollection<string> AllRolesUsed()
        {
            var roles = new HashSet<string>(StringComparer.Ordinal);
            foreach (FileChangeKind kind in Enum.GetValues(typeof(FileChangeKind)))
            {
                AddToneRoles(roles, ForFileChange(kind));
            }

            foreach (RepoWorkingTreeState state in Enum.GetValues(typeof(RepoWorkingTreeState)))
            {
                AddToneRoles(roles, ForRepoState(state));
            }

            foreach (SafetyNetFreshnessLevel level in Enum.GetValues(typeof(SafetyNetFreshnessLevel)))
            {
                AddToneRoles(roles, ForSafetyNetFreshness(level));
            }

            AddToneRoles(roles, ForActiveLiveBadge());
            AddToneRoles(roles, ForPassBanner());
            AddToneRoles(roles, ForGuardBanner(isBinary: true, isError: false));
            AddToneRoles(roles, ForGuardBanner(isBinary: false, isError: true));
            AddToneRoles(roles, ForGuardBanner(isBinary: false, isError: false));
            return roles;
        }

        public static string FormatByteSize(long bytes)
        {
            long safe = Math.Max(0, bytes);
            if (safe < 1024)
            {
                return string.Format(CultureInfo.InvariantCulture, "{0} B", safe);
            }

            if (safe < 1024L * 1024L)
            {
                double kb = safe / 1024.0;
                return string.Format(CultureInfo.InvariantCulture, "{0:0.0} KB", kb);
            }

            double mb = safe / (1024.0 * 1024.0);
            return string.Format(CultureInfo.InvariantCulture, "{0:0.0} MB", mb);
        }

        private static void AddToneRoles(HashSet<string> roles, CodeChangesTone tone)
        {
            roles.Add(tone.FillRole);
            roles.Add(tone.InkRole);
            roles.Add(tone.BorderRole);
        }
    }

    /// <summary>
    /// Pure-.NET helper for soft-wrapping tokenized diff lines while preserving syntax roles.
    /// </summary>
    public static class CodeDiffWrapHelper
    {
        public static IReadOnlyList<IReadOnlyList<CodeSyntaxToken>> WrapTokens(
            IReadOnlyList<CodeSyntaxToken>? tokens,
            int maxCharsPerLine)
        {
            int limit = Math.Max(8, maxCharsPerLine);
            var rows = new List<IReadOnlyList<CodeSyntaxToken>>();

            if (tokens == null || tokens.Count == 0)
            {
                rows.Add(Array.Empty<CodeSyntaxToken>());
                return rows;
            }

            var current = new List<CodeSyntaxToken>();
            int col = 0;

            for (int i = 0; i < tokens.Count; i++)
            {
                CodeSyntaxToken token = tokens[i];
                string text = token.Text ?? string.Empty;
                if (text.Length == 0)
                {
                    continue;
                }

                int offset = 0;
                while (offset < text.Length)
                {
                    int remaining = limit - col;
                    if (remaining <= 0)
                    {
                        rows.Add(current);
                        current = new List<CodeSyntaxToken>();
                        col = 0;
                        remaining = limit;
                    }

                    int take = Math.Min(remaining, text.Length - offset);
                    string slice = text.Substring(offset, take);
                    current.Add(new CodeSyntaxToken(slice, token.Kind));
                    col += take;
                    offset += take;
                }
            }

            if (current.Count > 0 || rows.Count == 0)
            {
                rows.Add(current);
            }

            return rows;
        }

        public static int ComputeSideBySideVisualRowCount(SideBySideDiffRow? row, int maxCharsPerPane)
        {
            if (row == null)
            {
                return 1;
            }

            int leftCount = row.Left != null ? WrapTokens(row.Left.Tokens, maxCharsPerPane).Count : 1;
            int rightCount = row.Right != null ? WrapTokens(row.Right.Tokens, maxCharsPerPane).Count : 1;
            return Math.Max(1, Math.Max(leftCount, rightCount));
        }
    }
}
