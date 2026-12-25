#nullable enable
// CANONR-1065 (child 1/6 of CANONR-0946): backward-compatible companion hook interface and pure safety policy
// for Remote Bridge desktop sessions, skills, script presets, and test lab control verbs.
// Pure .NET: zero sockets, zero listeners, zero process starts, zero WPF.
using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.RemoteBridge
{
    public interface IRemoteSessionLabHooks
    {
        Task<RemoteHookExecutionResult> ListSessionsAsync(string projectKey, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> AttachSessionAsync(string sessionId, long sinceSequence, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> SendSessionInputAsync(string sessionId, string text, string key, IReadOnlyDictionary<string, string> args, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> StopSessionAsync(string sessionId, string mode, IReadOnlyDictionary<string, string> args, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> ListSkillsAsync(string projectKey, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> ListScriptsAsync(string projectKey, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> RunSkillAsync(string skillName, IReadOnlyDictionary<string, string> args, RemoteDoubleConfirmation? doubleConfirmation, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> ListLabAsync(IReadOnlyDictionary<string, string> args, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> SetLabHoldAsync(string target, bool holdOn, string note, IReadOnlyDictionary<string, string> args, CancellationToken ct = default);
        bool RequiresDoubleConfirmation(string skillName, IReadOnlyDictionary<string, string> args);
    }

    public sealed class NullRemoteSessionLabHooks : IRemoteSessionLabHooks
    {
        public static readonly NullRemoteSessionLabHooks Instance = new NullRemoteSessionLabHooks();

        public Task<RemoteHookExecutionResult> ListSessionsAsync(string projectKey, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> AttachSessionAsync(string sessionId, long sinceSequence, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> SendSessionInputAsync(string sessionId, string text, string key, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> StopSessionAsync(string sessionId, string mode, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> ListSkillsAsync(string projectKey, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> ListScriptsAsync(string projectKey, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> RunSkillAsync(string skillName, IReadOnlyDictionary<string, string> args, RemoteDoubleConfirmation? doubleConfirmation, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> ListLabAsync(IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> SetLabHoldAsync(string target, bool holdOn, string note, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public bool RequiresDoubleConfirmation(string skillName, IReadOnlyDictionary<string, string> args)
            => false;
    }

    public static class RemoteSessionLabPolicy
    {
        public const int MaxLabTargetLength = 128;

        private static readonly HashSet<string> ValidSessionKeysSet = new HashSet<string>(
            new[] { "tab", "ctrl-c", "esc", "up", "down", "left", "right", "enter" },
            StringComparer.OrdinalIgnoreCase);

        private static readonly HashSet<string> RawShellArgKeys = new HashSet<string>(
            new[] { "command", "cmd", "shell", "raw", "raw-shell", "exec", "script-text", "powershell", "pwsh", "bash", "sh" },
            StringComparer.OrdinalIgnoreCase);

        private static readonly HashSet<string> ShellInterpreterNames = new HashSet<string>(
            new[]
            {
                "pwsh", "pwsh.exe", "powershell", "powershell.exe",
                "cmd", "cmd.exe", "bash", "sh", "zsh", "wsl", "wsl.exe",
                "shell", "raw-shell", "exec", "eval", "run-shell",
            },
            StringComparer.OrdinalIgnoreCase);

        private static readonly Regex SafeSkillNamePattern = new Regex(
            @"^[a-zA-Z0-9][a-zA-Z0-9:/._-]{0,63}$",
            RegexOptions.CultureInvariant);

        private static readonly Regex HighImpactSkillPattern = new Regex(
            @"(^|[:/._-])(consolidate|reset|clean|wipe|delete|purge|prune|drop|archive|force|migrate|rollback|kill|destroy|uninstall)($|[:/._-])",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

        public static IReadOnlyCollection<string> ValidSessionKeys { get { return ValidSessionKeysSet; } }

        public static bool TryNormalizeSessionKey(string? raw, out string normalized)
        {
            normalized = "";
            if (string.IsNullOrWhiteSpace(raw)) return false;
            string candidate = raw!.Trim().ToLowerInvariant();
            if (!ValidSessionKeysSet.Contains(candidate)) return false;
            normalized = candidate;
            return true;
        }

        public static bool TryTranslateSessionKeyToVt(string? key, out string vtSequence)
        {
            vtSequence = "";
            if (!TryNormalizeSessionKey(key, out string normalized)) return false;
            switch (normalized)
            {
                case "tab":
                    vtSequence = "\t";
                    return true;
                case "ctrl-c":
                    vtSequence = "\u0003";
                    return true;
                case "esc":
                    vtSequence = "\u001b";
                    return true;
                case "up":
                    vtSequence = "\u001b[A";
                    return true;
                case "down":
                    vtSequence = "\u001b[B";
                    return true;
                case "right":
                    vtSequence = "\u001b[C";
                    return true;
                case "left":
                    vtSequence = "\u001b[D";
                    return true;
                case "enter":
                    vtSequence = "\r";
                    return true;
                default:
                    return false;
            }
        }

        public static bool TryNormalizeStopMode(string? raw, out string normalized)
        {
            if (string.IsNullOrWhiteSpace(raw))
            {
                normalized = "interrupt";
                return true;
            }
            string candidate = raw!.Trim().ToLowerInvariant();
            if (string.Equals(candidate, "interrupt", StringComparison.Ordinal) ||
                string.Equals(candidate, "graceful", StringComparison.Ordinal))
            {
                normalized = candidate;
                return true;
            }
            normalized = "";
            return false;
        }

        public static bool IsRawShellSkillRequest(IReadOnlyDictionary<string, string> args, out string reason)
        {
            reason = "";
            if (args == null) return false;

            string skillValue = "";
            foreach (KeyValuePair<string, string> pair in args)
            {
                string key = (pair.Key ?? "").Trim();
                if (RawShellArgKeys.Contains(key))
                {
                    reason = "raw-shell-forbidden";
                    return true;
                }
                if (string.Equals(key, "skill", StringComparison.OrdinalIgnoreCase))
                {
                    skillValue = (pair.Value ?? "").Trim();
                }
            }

            if (skillValue.Length > 0)
            {
                if (!SafeSkillNamePattern.IsMatch(skillValue))
                {
                    reason = "raw-shell-forbidden";
                    return true;
                }
                if (ShellInterpreterNames.Contains(skillValue))
                {
                    reason = "raw-shell-forbidden";
                    return true;
                }
                int colonIndex = skillValue.IndexOf(':');
                if (colonIndex > 0)
                {
                    string prefix = skillValue.Substring(0, colonIndex);
                    if (ShellInterpreterNames.Contains(prefix))
                    {
                        reason = "raw-shell-forbidden";
                        return true;
                    }
                }
            }

            foreach (KeyValuePair<string, string> pair in args)
            {
                string key = (pair.Key ?? "").Trim();
                if (string.Equals(key, "confirm-first", StringComparison.OrdinalIgnoreCase) ||
                    string.Equals(key, "confirm-second", StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                string value = pair.Value ?? "";
                if (ContainsShellMetacharacter(value))
                {
                    reason = "raw-shell-forbidden";
                    return true;
                }
            }

            return false;
        }

        public static bool IsHighImpactSkillName(string? skillName, IReadOnlyDictionary<string, string>? args)
        {
            if (args != null)
            {
                foreach (KeyValuePair<string, string> pair in args)
                {
                    string key = (pair.Key ?? "").Trim();
                    string val = (pair.Value ?? "").Trim();
                    if ((string.Equals(key, "high-impact", StringComparison.OrdinalIgnoreCase) ||
                         string.Equals(key, "requires-double-confirm", StringComparison.OrdinalIgnoreCase)) &&
                        string.Equals(val, "true", StringComparison.OrdinalIgnoreCase))
                    {
                        return true;
                    }
                }
            }

            if (string.IsNullOrWhiteSpace(skillName)) return false;
            return HighImpactSkillPattern.IsMatch(skillName!.Trim());
        }

        public static bool IsValidLabTarget(string? target)
        {
            if (string.IsNullOrWhiteSpace(target)) return false;
            string trimmed = target!.Trim();
            if (trimmed.Length == 0 || trimmed.Length > MaxLabTargetLength) return false;
            if (string.Equals(trimmed, "*", StringComparison.Ordinal) ||
                string.Equals(trimmed, "all", StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }
            if (trimmed.Contains("..", StringComparison.Ordinal) ||
                trimmed.Contains('/', StringComparison.Ordinal) ||
                trimmed.Contains('\\', StringComparison.Ordinal))
            {
                return false;
            }
            foreach (char c in trimmed)
            {
                if (char.IsControl(c)) return false;
            }
            return true;
        }

        private static bool ContainsShellMetacharacter(string value)
        {
            if (string.IsNullOrEmpty(value)) return false;
            if (value.Contains("$(", StringComparison.Ordinal)) return true;
            foreach (char c in value)
            {
                if (c == ';' || c == '|' || c == '&' || c == '`' || c == '\r' || c == '\n' || c == '>' || c == '<')
                {
                    return true;
                }
            }
            return false;
        }
    }
}
