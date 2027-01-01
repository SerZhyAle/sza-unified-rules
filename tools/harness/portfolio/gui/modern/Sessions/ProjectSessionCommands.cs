#nullable enable
using System.IO;

namespace PQShell.Modern.Sessions
{
    /// <summary>
    /// The two session commands of a project row: their ids, the target they start for and why they are off. The
    /// Projects page and the Dashboard show the same commands.
    /// </summary>
    public static class ProjectSessionCommands
    {
        public const string NewSessionId = "projects.new-session";
        public const string ClaudeTerminalId = "projects.claude-terminal";

        public static SessionLaunchTarget CreateTarget(string repoKey, string repoPath)
        {
            return new SessionLaunchTarget
            {
                Scope = SessionScopeKind.Project,
                RepoKey = (repoKey ?? string.Empty).Trim(),
                RepoPath = (repoPath ?? string.Empty).Trim()
            };
        }

        /// <summary>Why both commands are off for this project, or an empty string when they may run.</summary>
        public static string DisabledReason(string? repoKey, string? repoPath, bool canStartSessions)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return "Select a project first.";
            }
            if (!canStartSessions)
            {
                return "Sessions cannot be started from this window.";
            }
            if (string.IsNullOrWhiteSpace(repoPath))
            {
                return $"No folder is registered for '{repoKey.Trim()}'.";
            }
            return Directory.Exists(repoPath.Trim())
                ? string.Empty
                : $"The folder of '{repoKey.Trim()}' was not found: {repoPath.Trim()}";
        }
    }
}
