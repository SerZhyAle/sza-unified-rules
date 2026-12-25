#nullable enable
// CANONR-1036 (child 6/6 of CANONR-0937): pure-.NET shell wiring adapters for the PQShell Modern
// Inbox, Approvals, and Interactive Quiz Workbench. Provides AI Quiz escalation launch planning
// with Session Deck primary + external terminal fallback, Ticket Workbench opener adapter with
// spec-file fallback, read-only build/folder launcher, and immutable InboxSummarySnapshot for
// future CANONR-0943/CANONR-0945 remote bridge consumers (zero listening network ports).
using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Workbench;

namespace PQShell.Modern.InboxQuiz
{
    /// <summary>
    /// Immutable launch specification prepared for opening a focused interactive AI Quiz session
    /// (<c>/sq &lt;repo&gt;:&lt;id&gt;</c>) in Session Deck or an external terminal fallback.
    /// </summary>
    public sealed class InboxAiQuizLaunchPlan
    {
        public InboxAiQuizLaunchPlan(
            string target,
            string slashCommand,
            string projectKey,
            string title,
            string workingDirectory,
            string shellCommand,
            string specPath,
            string contextSummary,
            InboxTabKind sourceTab,
            IReadOnlyDictionary<string, string> environmentVariables)
        {
            Target = target ?? string.Empty;
            SlashCommand = slashCommand ?? string.Empty;
            ProjectKey = projectKey ?? string.Empty;
            Title = title ?? string.Empty;
            WorkingDirectory = workingDirectory ?? string.Empty;
            ShellCommand = shellCommand ?? string.Empty;
            SpecPath = specPath ?? string.Empty;
            ContextSummary = contextSummary ?? string.Empty;
            SourceTab = sourceTab;
            EnvironmentVariables = environmentVariables
                ?? new ReadOnlyDictionary<string, string>(new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase));
        }

        public string Target { get; }
        public string SlashCommand { get; }
        public string ProjectKey { get; }
        public string Title { get; }
        public string WorkingDirectory { get; }
        public string ShellCommand { get; }
        public string SpecPath { get; }
        public string ContextSummary { get; }
        public InboxTabKind SourceTab { get; }
        public IReadOnlyDictionary<string, string> EnvironmentVariables { get; }
    }

    /// <summary>
    /// Routes "Discuss in AI Quiz session" requests (<c>/sq &lt;repo&gt;:&lt;id&gt;</c>) to the
    /// embedded Session Deck first and falls back to an external terminal when the deck is absent
    /// or cannot start the session.
    /// </summary>
    public sealed class InboxAiQuizEscalator : IInboxAiQuizEscalator
    {
        private readonly Func<InboxAiQuizLaunchPlan, InboxAiQuizEscalationResult>? _deckLauncher;
        private readonly Func<InboxAiQuizLaunchPlan, InboxAiQuizEscalationResult>? _externalFallbackLauncher;
        private readonly Func<string, string?>? _repoPathResolver;
        private readonly string? _fallbackWorkingDirectory;

        public InboxAiQuizEscalator(
            Func<InboxAiQuizLaunchPlan, InboxAiQuizEscalationResult>? deckLauncher,
            Func<InboxAiQuizLaunchPlan, InboxAiQuizEscalationResult>? externalFallbackLauncher = null,
            Func<string, string?>? repoPathResolver = null,
            string? fallbackWorkingDirectory = null)
        {
            _deckLauncher = deckLauncher;
            _externalFallbackLauncher = externalFallbackLauncher;
            _repoPathResolver = repoPathResolver;
            _fallbackWorkingDirectory = fallbackWorkingDirectory;
        }

        public static InboxAiQuizLaunchPlan BuildLaunchPlan(
            InboxAiQuizEscalationRequest request,
            Func<string, string?>? repoPathResolver = null,
            string? fallbackWorkingDirectory = null)
        {
            if (request == null)
            {
                throw new ArgumentNullException(nameof(request));
            }

            string target = request.Target;
            string projectKey = (request.Repo ?? string.Empty).Trim();
            if (projectKey.Length == 0)
            {
                int colon = target.IndexOf(':');
                projectKey = colon > 0 ? target.Substring(0, colon).Trim() : "portfolio";
            }

            string slashCommand = request.SlashCommand;
            string title = target.Length > 0 ? "AI Quiz - " + target : "AI Quiz";
            string specPath = (request.SpecPath ?? string.Empty).Trim();
            string contextSummary = (request.ContextSummary ?? string.Empty).Trim();

            string workingDirectory = string.Empty;
            if (!string.IsNullOrWhiteSpace(request.Repo) && repoPathResolver != null)
            {
                try
                {
                    workingDirectory = (repoPathResolver(request.Repo.Trim()) ?? string.Empty).Trim();
                }
                catch
                {
                    workingDirectory = string.Empty;
                }
            }
            if (workingDirectory.Length == 0)
            {
                workingDirectory = InboxBuildLauncher.InferRepoRootFromSpecPath(specPath) ?? string.Empty;
            }
            if (workingDirectory.Length == 0 && !string.IsNullOrWhiteSpace(fallbackWorkingDirectory))
            {
                workingDirectory = fallbackWorkingDirectory.Trim();
            }

            const string shellCommand =
                "pwsh -NoLogo -NoProfile -NoExit -Command \"Write-Host ('AI Quiz session for ' + $env:SZA_QUIZ_TARGET + ': run ' + $env:SZA_QUIZ_COMMAND) -ForegroundColor Cyan; if ($env:SZA_QUIZ_CONTEXT) { Write-Host $env:SZA_QUIZ_CONTEXT -ForegroundColor DarkGray }\"";

            var env = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            {
                ["SZA_QUIZ_TARGET"] = target,
                ["SZA_QUIZ_COMMAND"] = slashCommand,
                ["SZA_QUIZ_SPEC"] = specPath,
                ["SZA_QUIZ_CONTEXT"] = contextSummary,
                ["SZA_QUIZ_SOURCE_TAB"] = request.SourceTab.ToString(),
            };

            return new InboxAiQuizLaunchPlan(
                target,
                slashCommand,
                projectKey,
                title,
                workingDirectory,
                shellCommand,
                specPath,
                contextSummary,
                request.SourceTab,
                new ReadOnlyDictionary<string, string>(env));
        }

        public Task<InboxAiQuizEscalationResult> EscalateAsync(
            InboxAiQuizEscalationRequest request,
            CancellationToken ct = default)
        {
            if (ct.IsCancellationRequested)
            {
                return Task.FromResult(InboxAiQuizEscalationResult.Failed("Cancelled."));
            }
            if (request == null || request.Target.Length == 0)
            {
                return Task.FromResult(InboxAiQuizEscalationResult.Failed("Ticket reference is empty."));
            }

            InboxAiQuizLaunchPlan plan = BuildLaunchPlan(request, _repoPathResolver, _fallbackWorkingDirectory);
            string deckFailure = string.Empty;

            if (_deckLauncher != null)
            {
                try
                {
                    InboxAiQuizEscalationResult? deckResult = _deckLauncher(plan);
                    if (deckResult != null && deckResult.Launched)
                    {
                        return Task.FromResult(InboxAiQuizEscalationResult.Succeeded(
                            deckResult.Message,
                            deckResult.SessionId,
                            usedFallback: false));
                    }
                    deckFailure = deckResult?.Message ?? "Session Deck could not start the AI Quiz session.";
                }
                catch (Exception ex)
                {
                    deckFailure = ex.Message;
                }
            }
            else
            {
                deckFailure = "Session Deck is not available.";
            }

            if (_externalFallbackLauncher != null)
            {
                try
                {
                    InboxAiQuizEscalationResult? fallbackResult = _externalFallbackLauncher(plan);
                    if (fallbackResult != null && fallbackResult.Launched)
                    {
                        return Task.FromResult(InboxAiQuizEscalationResult.Succeeded(
                            fallbackResult.Message,
                            fallbackResult.SessionId,
                            usedFallback: true));
                    }
                    string fbError = fallbackResult?.Message ?? "External terminal fallback returned no result.";
                    return Task.FromResult(InboxAiQuizEscalationResult.Failed(
                        string.IsNullOrWhiteSpace(deckFailure)
                            ? fbError
                            : $"{deckFailure} Fallback failed: {fbError}"));
                }
                catch (Exception ex)
                {
                    return Task.FromResult(InboxAiQuizEscalationResult.Failed(
                        string.IsNullOrWhiteSpace(deckFailure)
                            ? ex.Message
                            : $"{deckFailure} Fallback failed: {ex.Message}"));
                }
            }

            return Task.FromResult(InboxAiQuizEscalationResult.Failed(
                string.IsNullOrWhiteSpace(deckFailure)
                    ? "No AI Quiz session launcher is configured."
                    : deckFailure));
        }
    }

    /// <summary>
    /// Routes ticket open requests to the registered Ticket Workbench when available, falling back
    /// to opening the resolved specification file directly.
    /// </summary>
    public sealed class InboxTicketWorkbenchOpenerAdapter : ITicketWorkbenchOpener
    {
        private readonly Func<string, string, string?, bool>? _primaryOpener;
        private readonly Func<string, string, string?>? _specPathResolver;
        private readonly Func<string, bool>? _fallbackOpenFile;

        public InboxTicketWorkbenchOpenerAdapter(
            Func<string, string, string?, bool>? primaryOpener,
            Func<string, string, string?>? specPathResolver = null,
            Func<string, bool>? fallbackOpenFile = null)
        {
            _primaryOpener = primaryOpener;
            _specPathResolver = specPathResolver;
            _fallbackOpenFile = fallbackOpenFile;
        }

        public bool OpenTicket(string repoKey, string ticketId, string? specPath = null)
        {
            string repo = (repoKey ?? string.Empty).Trim();
            string id = (ticketId ?? string.Empty).Trim();
            string? explicitSpec = string.IsNullOrWhiteSpace(specPath) ? null : specPath.Trim();

            if (id.Length == 0 && explicitSpec == null)
            {
                return false;
            }

            if (_primaryOpener != null && _primaryOpener(repo, id, explicitSpec))
            {
                return true;
            }

            if (_fallbackOpenFile == null)
            {
                return false;
            }

            string? resolvedPath = explicitSpec;
            if (string.IsNullOrWhiteSpace(resolvedPath) && _specPathResolver != null && id.Length > 0)
            {
                resolvedPath = _specPathResolver(repo, id);
            }
            if (string.IsNullOrWhiteSpace(resolvedPath))
            {
                return false;
            }

            return _fallbackOpenFile(resolvedPath.Trim());
        }
    }

    /// <summary>
    /// Read-only launcher opening a manual test build artifact or containing folder without ever
    /// triggering a build, publish, or release command.
    /// </summary>
    public sealed class InboxBuildLauncher : IInboxBuildLauncher
    {
        private readonly Func<string, string?>? _repoPathResolver;
        private readonly Func<string, bool>? _openFile;
        private readonly Func<string, bool>? _openFolder;
        private readonly Func<string, bool> _fileExists;
        private readonly Func<string, bool> _directoryExists;

        public InboxBuildLauncher(
            Func<string, string?>? repoPathResolver,
            Func<string, bool>? openFile,
            Func<string, bool>? openFolder,
            Func<string, bool>? fileExists = null,
            Func<string, bool>? directoryExists = null)
        {
            _repoPathResolver = repoPathResolver;
            _openFile = openFile;
            _openFolder = openFolder;
            _fileExists = fileExists ?? File.Exists;
            _directoryExists = directoryExists ?? Directory.Exists;
        }

        public static string? InferRepoRootFromSpecPath(string? specPath)
        {
            if (string.IsNullOrWhiteSpace(specPath))
            {
                return null;
            }

            try
            {
                string full = Path.GetFullPath(specPath.Trim());
                string? dir = Path.GetDirectoryName(full);
                while (!string.IsNullOrWhiteSpace(dir))
                {
                    string name = Path.GetFileName(dir.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
                    if (string.Equals(name, "DONE", StringComparison.OrdinalIgnoreCase)
                        || string.Equals(name, "PLAN", StringComparison.OrdinalIgnoreCase))
                    {
                        dir = Path.GetDirectoryName(dir);
                        continue;
                    }
                    return dir;
                }
            }
            catch
            {
                return null;
            }

            return null;
        }

        public Task<InboxBuildLaunchResult> OpenBuildOrFolderAsync(
            InboxBuildLaunchRequest request,
            CancellationToken ct = default)
        {
            if (ct.IsCancellationRequested)
            {
                return Task.FromResult(InboxBuildLaunchResult.Failed("Cancelled."));
            }
            if (request == null)
            {
                return Task.FromResult(InboxBuildLaunchResult.Failed("Build launch request is empty."));
            }

            string? repoRoot = ResolveRepoRoot(request);
            string hint = (request.BuildHintPath ?? string.Empty).Trim();

            if (hint.Length > 0)
            {
                string? candidate = ResolveCandidatePath(hint, repoRoot);
                if (!string.IsNullOrWhiteSpace(candidate))
                {
                    if (_fileExists(candidate))
                    {
                        return Task.FromResult(TryOpenFile(candidate));
                    }
                    if (_directoryExists(candidate))
                    {
                        return Task.FromResult(TryOpenFolder(candidate));
                    }
                    string? parent = SafeGetDirectoryName(candidate);
                    if (!string.IsNullOrWhiteSpace(parent) && _directoryExists(parent))
                    {
                        return Task.FromResult(TryOpenFolder(parent));
                    }
                }
            }

            if (!string.IsNullOrWhiteSpace(repoRoot) && _directoryExists(repoRoot))
            {
                return Task.FromResult(TryOpenFolder(repoRoot));
            }

            string? specDir = SafeGetDirectoryName(request.SpecPath);
            if (!string.IsNullOrWhiteSpace(specDir) && _directoryExists(specDir))
            {
                return Task.FromResult(TryOpenFolder(specDir));
            }

            return Task.FromResult(InboxBuildLaunchResult.Failed("No build artifact or project folder could be located."));
        }

        private string? ResolveRepoRoot(InboxBuildLaunchRequest request)
        {
            if (!string.IsNullOrWhiteSpace(request.Repo) && _repoPathResolver != null)
            {
                try
                {
                    string? resolved = _repoPathResolver(request.Repo.Trim());
                    if (!string.IsNullOrWhiteSpace(resolved))
                    {
                        return resolved.Trim();
                    }
                }
                catch
                {
                    // Fall back to spec-path inference when resolver fails.
                }
            }

            return InferRepoRootFromSpecPath(request.SpecPath);
        }

        private static string? ResolveCandidatePath(string hint, string? repoRoot)
        {
            try
            {
                string normalized = hint.Replace('/', Path.DirectorySeparatorChar);
                if (Path.IsPathRooted(normalized))
                {
                    return Path.GetFullPath(normalized);
                }
                if (!string.IsNullOrWhiteSpace(repoRoot))
                {
                    return Path.GetFullPath(Path.Combine(repoRoot, normalized));
                }
                return null;
            }
            catch
            {
                return null;
            }
        }

        private static string? SafeGetDirectoryName(string? path)
        {
            if (string.IsNullOrWhiteSpace(path))
            {
                return null;
            }
            try
            {
                return Path.GetDirectoryName(path.Trim());
            }
            catch
            {
                return null;
            }
        }

        private InboxBuildLaunchResult TryOpenFile(string path)
        {
            if (_openFile == null)
            {
                return InboxBuildLaunchResult.Failed("File opener is not configured.");
            }
            return _openFile(path)
                ? InboxBuildLaunchResult.Succeeded(path, "Opened build file: " + path)
                : InboxBuildLaunchResult.Failed("Could not open build file: " + path);
        }

        private InboxBuildLaunchResult TryOpenFolder(string path)
        {
            if (_openFolder == null)
            {
                return InboxBuildLaunchResult.Failed("Folder opener is not configured.");
            }
            return _openFolder(path)
                ? InboxBuildLaunchResult.Succeeded(path, "Opened folder: " + path)
                : InboxBuildLaunchResult.Failed("Could not open folder: " + path);
        }
    }

    /// <summary>
    /// Immutable read-only summary projection of the Inbox &amp; Quiz Workbench for future
    /// CANONR-0943 / CANONR-0945 remote bridge consumers (zero listening network ports).
    /// </summary>
    public sealed class InboxSummarySnapshot
    {
        public static InboxSummarySnapshot Empty { get; } = new InboxSummarySnapshot();

        public DateTimeOffset CapturedAtUtc { get; init; } = DateTimeOffset.MinValue;
        public int SpecApprovalsCount { get; init; }
        public int QuestionsCount { get; init; }
        public int QuestionTicketsCount { get; init; }
        public int OwnerActionsCount { get; init; }
        public int DeferredOwnerActionsCount { get; init; }
        public int ManualTestsCount { get; init; }
        public int ExternalWaitsCount { get; init; }
        public int StalledTicketsCount { get; init; }
        public int ExternalAndStalledCount { get; init; }
        public int TotalWaitingCount { get; init; }
        public string ActiveViewMode { get; init; } = "workbench";
        public InboxTabKind ActiveTab { get; init; } = InboxTabKind.SpecApprovals;
        public IReadOnlyList<string> AvailableProjects { get; init; } = Array.Empty<string>();

        public static InboxSummarySnapshot FromSnapshot(
            InboxWorkbenchSnapshot? snapshot,
            string? activeViewMode = null,
            InboxTabKind activeTab = InboxTabKind.SpecApprovals)
        {
            string viewMode = string.IsNullOrWhiteSpace(activeViewMode) ? "workbench" : activeViewMode.Trim();
            if (snapshot == null)
            {
                return new InboxSummarySnapshot
                {
                    ActiveViewMode = viewMode,
                    ActiveTab = activeTab,
                };
            }

            InboxTabCounts counts = snapshot.Counts ?? new InboxTabCounts();
            IReadOnlyList<string> projects = snapshot.AvailableProjects != null && snapshot.AvailableProjects.Count > 0
                ? snapshot.AvailableProjects.ToArray()
                : Array.Empty<string>();

            return new InboxSummarySnapshot
            {
                CapturedAtUtc = snapshot.CapturedAtUtc,
                SpecApprovalsCount = counts.SpecApprovals,
                QuestionsCount = counts.Questions,
                QuestionTicketsCount = counts.QuestionTickets,
                OwnerActionsCount = counts.OwnerActions,
                DeferredOwnerActionsCount = counts.DeferredOwnerActions,
                ManualTestsCount = counts.ManualTests,
                ExternalWaitsCount = counts.ExternalWaits,
                StalledTicketsCount = counts.StalledTickets,
                ExternalAndStalledCount = counts.ExternalAndStalled,
                TotalWaitingCount = counts.TotalWaiting,
                ActiveViewMode = viewMode,
                ActiveTab = activeTab,
                AvailableProjects = projects,
            };
        }
    }
}
