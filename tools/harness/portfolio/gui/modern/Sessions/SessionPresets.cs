#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Sza.AtomicFile;

namespace PQShell.Modern.Sessions
{
    /// <summary>Agent program a session runs. The names are written into preset files and hold markers.</summary>
    public enum SessionRuntimeKind
    {
        Claude = 0,
        Codex = 1,
        Gemini = 2,
        Antigravity = 3,
        RobotPass = 4
    }

    public enum SessionScopeKind
    {
        Ticket = 0,
        Project = 1
    }

    public enum SessionSafetyKind
    {
        Routine = 0,
        ConfirmRequired = 1
    }

    /// <summary>Fixed facts of each <see cref="SessionRuntimeKind"/>: caption, program name and provider pool.</summary>
    public static class SessionRuntimes
    {
        public static readonly IReadOnlyList<SessionRuntimeKind> All = new[]
        {
            SessionRuntimeKind.Claude,
            SessionRuntimeKind.Codex,
            SessionRuntimeKind.Antigravity,
            SessionRuntimeKind.Gemini,
            SessionRuntimeKind.RobotPass
        };

        public static string DisplayName(SessionRuntimeKind runtime)
        {
            return runtime == SessionRuntimeKind.RobotPass ? "Robot pass (pq)" : runtime.ToString();
        }

        public static string ProgramName(SessionRuntimeKind runtime)
        {
            return runtime switch
            {
                SessionRuntimeKind.Claude => "claude",
                SessionRuntimeKind.Codex => "codex",
                SessionRuntimeKind.Gemini => "gemini",
                SessionRuntimeKind.Antigravity => "agy",
                _ => "pwsh"
            };
        }

        public static string ProviderKey(SessionRuntimeKind runtime)
        {
            return runtime switch
            {
                SessionRuntimeKind.Claude => "claude",
                SessionRuntimeKind.Codex => "codex",
                SessionRuntimeKind.Gemini => "gemini-plan",
                SessionRuntimeKind.Antigravity => "gemini",
                _ => string.Empty
            };
        }

        public static bool TryMapProvider(string? provider, out SessionRuntimeKind runtime)
        {
            switch ((provider ?? string.Empty).Trim().ToLowerInvariant())
            {
                case "claude":
                case "claude-api":
                    runtime = SessionRuntimeKind.Claude;
                    return true;
                case "codex":
                    runtime = SessionRuntimeKind.Codex;
                    return true;
                case "gemini-plan":
                    runtime = SessionRuntimeKind.Gemini;
                    return true;
                case "gemini":
                case "gemini-claude":
                case "agy":
                case "antigravity":
                    runtime = SessionRuntimeKind.Antigravity;
                    return true;
                default:
                    runtime = SessionRuntimeKind.Claude;
                    return false;
            }
        }
    }

    /// <summary>One launch preset. The property names are the file format shared with the classic panel.</summary>
    public sealed class SessionPreset
    {
        public string Id { get; set; } = string.Empty;
        public string Name { get; set; } = string.Empty;
        public string Description { get; set; } = string.Empty;
        public SessionScopeKind Scope { get; set; } = SessionScopeKind.Ticket;
        public SessionSafetyKind Safety { get; set; } = SessionSafetyKind.Routine;
        public bool IsBuiltIn { get; set; }
        public string ProjectKey { get; set; } = string.Empty;
        public string PromptTemplate { get; set; } = string.Empty;
        public string SlashCommand { get; set; } = string.Empty;
        public SessionRuntimeKind? DefaultRuntime { get; set; }
        public string DefaultModel { get; set; } = string.Empty;
        public string DefaultEffort { get; set; } = string.Empty;
        public bool RequiresCustomPrompt { get; set; }
        public string UpdatedAtUtc { get; set; } = string.Empty;
    }

    public sealed class SessionPresetCatalog
    {
        public int SchemaVersion { get; set; } = SessionPresetStore.CurrentSchemaVersion;
        public List<SessionPreset> GlobalPresets { get; set; } = new List<SessionPreset>();
        public Dictionary<string, List<SessionPreset>> ProjectPresets { get; set; } =
            new Dictionary<string, List<SessionPreset>>(StringComparer.OrdinalIgnoreCase);
    }

    /// <summary>
    /// Built-in launch presets plus the owner's own ones in <c>session-presets.json</c> of the portfolio root,
    /// the same file and shape the classic panel reads and writes.
    /// </summary>
    public sealed class SessionPresetStore
    {
        public const int CurrentSchemaVersion = 1;
        public const string FileName = "session-presets.json";

        private static readonly Regex SlugPattern = new Regex("[^a-z0-9]+", RegexOptions.Compiled | RegexOptions.CultureInvariant);

        private static readonly JsonSerializerOptions JsonOptions = CreateJsonOptions();

        private static readonly SessionPreset[] BuiltIn =
        {
            Ticket("ticket-lifecycle", "Full ticket lifecycle",
                "Run specification, planning, implementation, verification, and audit for this ticket.",
                "/sza:spec-all {ticketId}",
                "Work ticket {ticketId} in {repoKey} through the full lifecycle to audit."),
            Ticket("ticket-quiz", "Interactive Quiz",
                "Clear blocking questions and owner decisions for this ticket.",
                "/sza:spec-quiz {ticketId}",
                "Run an interactive quiz to clear open questions on ticket {ticketId} in {repoKey}."),
            Ticket("ticket-spec-plan", "Spec and Plan only",
                "Draft or refine the specification and tactical plan without editing source code.",
                string.Empty,
                "Refine the specification and tactical plan for ticket {ticketId} in {repoKey}. Do not implement code changes yet."),
            Ticket("ticket-audit", "Audit only",
                "Perform an adversarial static audit against the ticket's acceptance criteria.",
                string.Empty,
                "Perform a static adversarial audit of ticket {ticketId} in {repoKey} against its acceptance criteria. Do not edit source code unless asked."),
            Ticket("ticket-scen", "Live UX Scenario",
                "Walk a live scenario and inspect every screen as a novice user.",
                "/sza:scen {ticketId}",
                "Run the live UX scenario for ticket {ticketId} in {repoKey} and inspect each screen from a novice user perspective."),
            Ticket("ticket-custom", "Custom prompt",
                "Start a ticket session using your own custom instructions.",
                string.Empty,
                "Ticket {ticketId} ({repoKey}): {customPrompt}",
                requiresCustomPrompt: true),
            Project("project-chat", "General chat",
                "Open an interactive session scoped to this project folder and its rules.",
                string.Empty,
                string.Empty),
            Project("project-questions", "Answer project questions",
                "Review and clear open owner questions queued in this project.",
                "/sza:spec-quiz",
                "Review and clear open questions waiting for the owner in project {repoKey}."),
            Project("project-release-walk", "Release preparation walk",
                "Run release preflight, notes, and packaging preparation checks (requires confirmation).",
                "/sza:release",
                "Run the release preparation walk for project {repoKey}: preflight checks, notes, and packaging readiness.",
                SessionSafetyKind.ConfirmRequired),
            Project("project-contract-sync", "Contract sync",
                "Check and sync shared contracts, pointers, and compatibility records for this project.",
                "/sza:contract-sync",
                "Sync shared contracts, pointers, and compatibility records for project {repoKey}."),
            Project("project-worker", "Continuous single-project worker",
                "Start a continuous unattended worker loop scoped to this project (requires confirmation).",
                string.Empty,
                string.Empty,
                SessionSafetyKind.ConfirmRequired,
                SessionRuntimeKind.RobotPass),
            Project("project-helper", "Parallel helper session",
                "Launch a focused helper session inside this project alongside ongoing work.",
                string.Empty,
                "Act as a focused helper session in project {repoKey} ({repoPath}). {customPrompt}")
        };

        private readonly Func<DateTimeOffset> _clock;

        public SessionPresetStore(string portfolioRoot, Func<DateTimeOffset>? clock = null)
        {
            if (string.IsNullOrWhiteSpace(portfolioRoot))
            {
                throw new ArgumentException("Portfolio root must not be empty.", nameof(portfolioRoot));
            }
            StorePath = Path.Combine(portfolioRoot, FileName);
            _clock = clock ?? (static () => DateTimeOffset.UtcNow);
        }

        public string StorePath { get; }

        public static IReadOnlyList<SessionPreset> BuiltInPresets(SessionScopeKind scope)
        {
            return BuiltIn.Where(p => p.Scope == scope).Select(Clone).ToArray();
        }

        public static bool IsBuiltInId(string? id)
        {
            string wanted = (id ?? string.Empty).Trim();
            return BuiltIn.Any(p => string.Equals(p.Id, wanted, StringComparison.OrdinalIgnoreCase));
        }

        /// <summary>Built-in presets of the scope, then the owner's global ones, then those of the project.</summary>
        public IReadOnlyList<SessionPreset> GetPresets(SessionScopeKind scope, string? projectKey)
        {
            SessionPresetCatalog catalog = Load(out _);
            var result = new List<SessionPreset>(BuiltInPresets(scope));
            result.AddRange(catalog.GlobalPresets.Where(p => p.Scope == scope));
            string key = (projectKey ?? string.Empty).Trim();
            if (key.Length > 0 && catalog.ProjectPresets.TryGetValue(key, out List<SessionPreset>? own))
            {
                result.AddRange(own.Where(p => p.Scope == scope));
            }
            return result;
        }

        /// <summary>Reads the custom presets. An unreadable file gives an empty catalog and the reason.</summary>
        public SessionPresetCatalog Load(out string problem)
        {
            problem = string.Empty;
            if (!File.Exists(StorePath))
            {
                return new SessionPresetCatalog();
            }

            SessionPresetCatalog? raw;
            try
            {
                raw = JsonSerializer.Deserialize<SessionPresetCatalog>(SessionFiles.ReadShared(StorePath), JsonOptions);
            }
            catch (Exception ex) when (ex is JsonException || ex is IOException || ex is UnauthorizedAccessException || ex is NotSupportedException)
            {
                problem = ex.Message;
                return new SessionPresetCatalog();
            }

            var clean = new SessionPresetCatalog();
            if (raw == null)
            {
                return clean;
            }
            clean.SchemaVersion = raw.SchemaVersion;
            if (raw.SchemaVersion > CurrentSchemaVersion)
            {
                problem = $"the file has version {raw.SchemaVersion}, this panel knows {CurrentSchemaVersion}";
            }
            clean.GlobalPresets = CleanList(raw.GlobalPresets, string.Empty);
            if (raw.ProjectPresets != null)
            {
                foreach (KeyValuePair<string, List<SessionPreset>> pair in raw.ProjectPresets)
                {
                    string key = (pair.Key ?? string.Empty).Trim();
                    List<SessionPreset> own = CleanList(pair.Value, key);
                    if (key.Length > 0 && own.Count > 0)
                    {
                        clean.ProjectPresets[key] = own;
                    }
                }
            }
            return clean;
        }

        /// <summary>Adds or replaces one custom preset; a blank <see cref="SessionPreset.ProjectKey"/> makes it global.</summary>
        public SessionPreset SaveCustomPreset(SessionPreset preset)
        {
            if (preset == null) throw new ArgumentNullException(nameof(preset));

            SessionPreset copy = Clone(preset);
            copy.Name = copy.Name.Trim();
            copy.Description = copy.Description.Trim();
            copy.ProjectKey = copy.ProjectKey.Trim();
            copy.SlashCommand = copy.SlashCommand.Trim();
            copy.DefaultModel = copy.DefaultModel.Trim();
            copy.DefaultEffort = copy.DefaultEffort.Trim();
            copy.IsBuiltIn = false;
            if (copy.Name.Length == 0)
            {
                throw new ArgumentException("Preset name cannot be empty.");
            }

            copy.Id = copy.Id.Trim();
            if (copy.Id.Length == 0)
            {
                copy.Id = copy.ProjectKey.Length == 0
                    ? "custom-global-" + Slug(copy.Name)
                    : "custom-" + Slug(copy.ProjectKey) + "-" + Slug(copy.Name);
            }
            if (IsBuiltInId(copy.Id))
            {
                throw new InvalidOperationException($"Cannot overwrite built-in preset '{copy.Id}'.");
            }

            SessionCredentialGuard.AssertText(copy.PromptTemplate, "preset prompt");
            SessionCredentialGuard.AssertText(copy.SlashCommand, "preset slash command");
            SessionCredentialGuard.AssertText(copy.DefaultModel, "preset model");
            SessionCredentialGuard.AssertText(copy.DefaultEffort, "preset effort");
            copy.UpdatedAtUtc = _clock().UtcDateTime.ToString("O", CultureInfo.InvariantCulture);

            SessionPresetCatalog catalog = LoadForWrite();
            List<SessionPreset> target;
            if (copy.ProjectKey.Length == 0)
            {
                target = catalog.GlobalPresets;
            }
            else if (!catalog.ProjectPresets.TryGetValue(copy.ProjectKey, out List<SessionPreset>? own))
            {
                target = new List<SessionPreset>();
                catalog.ProjectPresets[copy.ProjectKey] = target;
            }
            else
            {
                target = own;
            }

            int index = target.FindIndex(p => string.Equals(p.Id, copy.Id, StringComparison.OrdinalIgnoreCase));
            if (index >= 0)
            {
                target[index] = copy;
            }
            else
            {
                target.Add(copy);
            }
            Write(catalog);
            return Clone(copy);
        }

        public bool DeleteCustomPreset(string id, string? projectKey)
        {
            string wanted = (id ?? string.Empty).Trim();
            if (IsBuiltInId(wanted))
            {
                throw new InvalidOperationException($"Cannot delete built-in preset '{wanted}'.");
            }

            SessionPresetCatalog catalog = LoadForWrite();
            string key = (projectKey ?? string.Empty).Trim();
            int removed;
            if (key.Length == 0)
            {
                removed = catalog.GlobalPresets.RemoveAll(p => string.Equals(p.Id, wanted, StringComparison.OrdinalIgnoreCase));
            }
            else if (catalog.ProjectPresets.TryGetValue(key, out List<SessionPreset>? own))
            {
                removed = own.RemoveAll(p => string.Equals(p.Id, wanted, StringComparison.OrdinalIgnoreCase));
                if (own.Count == 0)
                {
                    catalog.ProjectPresets.Remove(key);
                }
            }
            else
            {
                removed = 0;
            }

            if (removed == 0)
            {
                return false;
            }
            Write(catalog);
            return true;
        }

        public static SessionPreset Clone(SessionPreset source)
        {
            if (source == null) throw new ArgumentNullException(nameof(source));
            return new SessionPreset
            {
                Id = source.Id ?? string.Empty,
                Name = source.Name ?? string.Empty,
                Description = source.Description ?? string.Empty,
                Scope = source.Scope,
                Safety = source.Safety,
                IsBuiltIn = source.IsBuiltIn,
                ProjectKey = source.ProjectKey ?? string.Empty,
                PromptTemplate = source.PromptTemplate ?? string.Empty,
                SlashCommand = source.SlashCommand ?? string.Empty,
                DefaultRuntime = source.DefaultRuntime,
                DefaultModel = source.DefaultModel ?? string.Empty,
                DefaultEffort = source.DefaultEffort ?? string.Empty,
                RequiresCustomPrompt = source.RequiresCustomPrompt,
                UpdatedAtUtc = source.UpdatedAtUtc ?? string.Empty
            };
        }

        // A file this panel cannot read holds presets it cannot see, so it is never replaced by an emptier one.
        private SessionPresetCatalog LoadForWrite()
        {
            SessionPresetCatalog catalog = Load(out string problem);
            if (problem.Length > 0)
            {
                throw new InvalidOperationException($"The preset file cannot be read, so nothing was changed ({problem}): {StorePath}");
            }
            return catalog;
        }

        private void Write(SessionPresetCatalog catalog)
        {
            catalog.SchemaVersion = CurrentSchemaVersion;
            SessionFiles.WriteText(StorePath, JsonSerializer.Serialize(catalog, JsonOptions));
        }

        private static List<SessionPreset> CleanList(List<SessionPreset>? source, string projectKey)
        {
            var result = new List<SessionPreset>();
            foreach (SessionPreset? item in source ?? new List<SessionPreset>())
            {
                if (item == null || string.IsNullOrWhiteSpace(item.Id) || IsBuiltInId(item.Id))
                {
                    continue;
                }
                SessionPreset copy = Clone(item);
                copy.IsBuiltIn = false;
                copy.ProjectKey = projectKey;
                result.Add(copy);
            }
            return result;
        }

        private static string Slug(string text)
        {
            string slug = SlugPattern.Replace(text.Trim().ToLowerInvariant(), "-").Trim('-');
            if (slug.Length > 0)
            {
                return slug;
            }
            // A name with no Latin letter or digit still needs its own id, the same one every time.
            byte[] hash = System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes(text.Trim()));
            return "preset-" + Convert.ToHexString(hash, 0, 4).ToLowerInvariant();
        }

        private static JsonSerializerOptions CreateJsonOptions()
        {
            var options = new JsonSerializerOptions
            {
                WriteIndented = true,
                PropertyNameCaseInsensitive = true
            };
            options.Converters.Add(new JsonStringEnumConverter());
            return options;
        }

        private static SessionPreset Ticket(string id, string name, string description, string slash, string template, bool requiresCustomPrompt = false)
        {
            return new SessionPreset
            {
                Id = id,
                Name = name,
                Description = description,
                Scope = SessionScopeKind.Ticket,
                IsBuiltIn = true,
                SlashCommand = slash,
                PromptTemplate = template,
                RequiresCustomPrompt = requiresCustomPrompt
            };
        }

        private static SessionPreset Project(
            string id,
            string name,
            string description,
            string slash,
            string template,
            SessionSafetyKind safety = SessionSafetyKind.Routine,
            SessionRuntimeKind? runtime = null)
        {
            return new SessionPreset
            {
                Id = id,
                Name = name,
                Description = description,
                Scope = SessionScopeKind.Project,
                Safety = safety,
                IsBuiltIn = true,
                SlashCommand = slash,
                PromptTemplate = template,
                DefaultRuntime = runtime
            };
        }
    }

    /// <summary>Shared file access of the session core: reads never lock a writer, writes are atomic UTF-8 without BOM.</summary>
    internal static class SessionFiles
    {
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);

        public static string ReadShared(string path)
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            return reader.ReadToEnd();
        }

        public static JsonDocument? TryReadJson(string path)
        {
            try
            {
                return File.Exists(path) ? JsonDocument.Parse(ReadShared(path)) : null;
            }
            catch (Exception ex) when (ex is JsonException || ex is IOException || ex is UnauthorizedAccessException)
            {
                return null;
            }
        }

        public static IReadOnlyList<string> List(string folder, string pattern)
        {
            try
            {
                return Directory.Exists(folder) ? Directory.GetFiles(folder, pattern) : Array.Empty<string>();
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return Array.Empty<string>();
            }
        }

        public static void WriteText(string path, string text)
        {
            string? folder = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(folder))
            {
                Directory.CreateDirectory(folder);
            }
            AtomicFile.WriteAllBytes(path, Utf8NoBom.GetBytes(text));
        }

        public static string Str(JsonElement owner, string name)
        {
            return owner.ValueKind == JsonValueKind.Object && owner.TryGetProperty(name, out JsonElement value)
                ? value.ValueKind == JsonValueKind.String ? value.GetString() ?? string.Empty
                    : value.ValueKind == JsonValueKind.Number ? value.GetRawText() : string.Empty
                : string.Empty;
        }

        public static long Long(JsonElement owner, string name)
        {
            string raw = Str(owner, name);
            return long.TryParse(raw, NumberStyles.Integer, CultureInfo.InvariantCulture, out long number) ? number
                : double.TryParse(raw, NumberStyles.Float, CultureInfo.InvariantCulture, out double real) ? (long)real
                : 0;
        }
    }
}
