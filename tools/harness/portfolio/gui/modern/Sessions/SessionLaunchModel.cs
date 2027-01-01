#nullable enable
using System;
using System.Collections.Generic;
using System.Linq;

namespace PQShell.Modern.Sessions
{
    /// <summary>What a session is started for: one ticket, or a whole project when the ticket is empty.</summary>
    public sealed class SessionLaunchTarget
    {
        public SessionScopeKind Scope { get; set; } = SessionScopeKind.Ticket;
        public string RepoKey { get; set; } = string.Empty;
        public string RepoPath { get; set; } = string.Empty;
        public string TicketId { get; set; } = string.Empty;
        public string SpecPath { get; set; } = string.Empty;

        public string DisplayName => Scope == SessionScopeKind.Ticket ? RepoKey.Trim() + ":" + TicketId.Trim() : RepoKey.Trim();
    }

    /// <summary>An approved launch, ready for the Session Deck or for an external window.</summary>
    public sealed class SessionLaunchPlan
    {
        public string SessionId { get; set; } = string.Empty;
        public string RuntimeSessionId { get; set; } = string.Empty;
        public string Title { get; set; } = string.Empty;
        public SessionLaunchTarget Target { get; set; } = new SessionLaunchTarget();
        public SessionRuntimeKind Runtime { get; set; }
        public SessionCommandLine Command { get; set; } = new SessionCommandLine();
        public bool HoldRobots { get; set; }
        public IReadOnlyDictionary<string, string> Environment { get; set; } = new Dictionary<string, string>();

        /// <summary>
        /// The run must use this exact command line: the session host takes only an agent, a model and a prompt, so an
        /// effort, a chosen session id, an empty first message or a robot pass would be lost there.
        /// </summary>
        public bool NeedsLocalTerminal { get; set; }
    }

    /// <summary>
    /// State of the launch dialog without any control: the choices, the prompt and command they give, and whether
    /// Start may run. A preflight report counts only for the choices it was made for.
    /// </summary>
    public sealed class SessionLaunchModel
    {
        public const string CheckingText = "Checking provider, CLI, and active work..";

        private readonly SessionPresetStore _store;
        private readonly string _pqScriptPath;
        private SessionPreset _preset = new SessionPreset();
        private SessionPreflightReport? _report;
        private int _reportRevision = -1;
        private string? _parallelAcceptedFor;
        private string? _confirmedFor;
        private string _model = string.Empty;
        private string _effort = string.Empty;
        private string _customPrompt = string.Empty;

        public SessionLaunchModel(SessionLaunchTarget target, SessionPresetStore store, bool holdDefault, string? pqScriptPath)
        {
            Target = target ?? throw new ArgumentNullException(nameof(target));
            _store = store ?? throw new ArgumentNullException(nameof(store));
            _pqScriptPath = pqScriptPath ?? string.Empty;
            HoldRobots = holdDefault;
            ReloadPresets();
            SelectPreset(Presets[0].Id);
        }

        public static IReadOnlyList<string> Efforts { get; } = new[] { string.Empty, "low", "medium", "high", "xhigh" };

        public SessionLaunchTarget Target { get; }
        public IReadOnlyList<SessionPreset> Presets { get; private set; } = Array.Empty<SessionPreset>();
        public SessionPreset Preset => _preset;
        public SessionRuntimeKind Runtime { get; private set; } = SessionRuntimeKind.Claude;
        public bool HoldRobots { get; set; }

        /// <summary>Grows with every choice that can change the preflight verdict.</summary>
        public int Revision { get; private set; }

        public string Model
        {
            get => _model;
            set => _model = (value ?? string.Empty).Trim();
        }

        public string Effort
        {
            get => _effort;
            set => _effort = (value ?? string.Empty).Trim();
        }

        public string CustomPrompt
        {
            get => _customPrompt;
            set
            {
                string text = value ?? string.Empty;
                if (!string.Equals(text, _customPrompt, StringComparison.Ordinal))
                {
                    _customPrompt = text;
                    Revision++;
                }
            }
        }

        /// <summary>The report of the current choices, or null while it is still being made.</summary>
        public SessionPreflightReport? Report => _reportRevision == Revision ? _report : null;

        /// <summary>Consent to work beside the conflicts named now. New conflicts ask again.</summary>
        public bool ParallelAccepted
        {
            get => Report != null && string.Equals(_parallelAcceptedFor, Report.ConflictSignature, StringComparison.Ordinal);
            set => _parallelAcceptedFor = value ? Report?.ConflictSignature : null;
        }

        /// <summary>Consent to a one-way step, bound to the prompt it was given for.</summary>
        public bool Confirmed
        {
            get => string.Equals(_confirmedFor, ConfirmationKey(), StringComparison.Ordinal);
            set => _confirmedFor = value ? ConfirmationKey() : null;
        }

        public void ReloadPresets()
        {
            Presets = _store.GetPresets(Target.Scope, Target.RepoKey);
        }

        public void SelectPreset(string id)
        {
            SessionPreset? found = Presets.FirstOrDefault(p => string.Equals(p.Id, id, StringComparison.OrdinalIgnoreCase));
            if (found == null)
            {
                return;
            }
            _preset = found;
            if (found.DefaultRuntime != null)
            {
                Runtime = found.DefaultRuntime.Value;
            }
            _model = found.DefaultModel;
            _effort = found.DefaultEffort;
            Revision++;
        }

        public void SelectRuntime(SessionRuntimeKind runtime)
        {
            if (runtime == Runtime)
            {
                return;
            }
            Runtime = runtime;
            _model = string.Empty; // A model name of one agent means nothing to another.
            _effort = string.Empty;
            Revision++;
        }

        public SessionLaunchRequest CreateRequest()
        {
            return new SessionLaunchRequest
            {
                Scope = Target.Scope,
                Runtime = Runtime,
                RepoKey = Target.RepoKey,
                RepoPath = Target.RepoPath,
                TicketId = Target.TicketId,
                Preset = _preset,
                Model = _model,
                Effort = _effort,
                CustomPrompt = _customPrompt,
                PqScriptPath = _pqScriptPath,
                Environment = CreateEnvironment()
            };
        }

        public void AcceptReport(int revision, SessionPreflightReport report)
        {
            if (revision == Revision)
            {
                _report = report ?? throw new ArgumentNullException(nameof(report));
                _reportRevision = revision;
            }
        }

        public string PromptText()
        {
            string prompt = SessionCommandBuilder.RenderPrompt(CreateRequest());
            return prompt.Length > 0 ? prompt
                : Runtime == SessionRuntimeKind.RobotPass ? "The robot takes its instructions from the queue."
                : "No first message: the agent waits for you.";
        }

        /// <summary>The command as it will run, or why it cannot be built.</summary>
        public string CommandText(out bool valid)
        {
            try
            {
                SessionCommandLine line = Build(CreateRequest());
                valid = true;
                return line.Warnings.Count == 0 ? line.DisplayText : line.DisplayText + "\n" + string.Join("\n", line.Warnings);
            }
            catch (Exception ex) when (ex is ArgumentException || ex is InvalidOperationException)
            {
                valid = false;
                return ex.Message;
            }
        }

        /// <summary>Why Start is off, or an empty string when it may run.</summary>
        public string StartBlockedReason()
        {
            if (_preset.RequiresCustomPrompt && Runtime != SessionRuntimeKind.RobotPass && _customPrompt.Trim().Length == 0)
            {
                return "This preset needs your instructions. Write them first.";
            }
            if (_customPrompt.Length > SessionCommandBuilder.MaxCustomPromptLength)
            {
                return $"Your instructions are longer than {SessionCommandBuilder.MaxCustomPromptLength} characters. Shorten them or put them into the ticket.";
            }
            string command = CommandText(out bool valid);
            if (!valid)
            {
                return command;
            }
            return Report == null ? CheckingText : Report.BlockReason(ParallelAccepted, Confirmed);
        }

        public SessionLaunchPlan CreatePlan()
        {
            string reason = StartBlockedReason();
            if (reason.Length > 0)
            {
                throw new InvalidOperationException(reason);
            }

            SessionLaunchRequest request = CreateRequest();
            bool robot = Runtime == SessionRuntimeKind.RobotPass;
            // Without a hold the robots must be told which transcript to overlook, so its id is chosen here.
            bool ownId = Runtime == SessionRuntimeKind.Claude && !HoldRobots;
            request.RuntimeSessionId = ownId ? Guid.NewGuid().ToString("D") : string.Empty;
            SessionCommandLine command = Build(request);
            return new SessionLaunchPlan
            {
                SessionId = Guid.NewGuid().ToString("N"),
                RuntimeSessionId = request.RuntimeSessionId,
                Title = (robot ? "Robot pass" : SessionRuntimes.DisplayName(Runtime)) + " - " + Target.DisplayName,
                Target = Target,
                Runtime = Runtime,
                Command = command,
                HoldRobots = HoldRobots && !robot,
                Environment = request.Environment ?? new Dictionary<string, string>(),
                NeedsLocalTerminal = robot || ownId || command.Effort.Length > 0 || command.Prompt.Length == 0
            };
        }

        /// <summary>Keeps the current choices, the owner's instructions included, as a custom preset.</summary>
        public SessionPreset SavePreset(string name, bool thisProjectOnly)
        {
            string custom = _customPrompt.Trim();
            SessionPreset saved = _store.SaveCustomPreset(new SessionPreset
            {
                Name = name ?? string.Empty,
                Description = _preset.Description,
                Scope = Target.Scope,
                Safety = _preset.Safety,
                ProjectKey = thisProjectOnly ? Target.RepoKey : string.Empty,
                SlashCommand = _preset.SlashCommand.Length == 0 ? string.Empty : WithInstructions(_preset.SlashCommand, custom),
                PromptTemplate = WithInstructions(_preset.PromptTemplate, custom),
                DefaultRuntime = Runtime,
                DefaultModel = _model,
                DefaultEffort = _effort,
                RequiresCustomPrompt = _preset.RequiresCustomPrompt && custom.Length == 0
            });
            ReloadPresets();
            _customPrompt = string.Empty;
            SelectPreset(saved.Id);
            return saved;
        }

        public void DeletePreset()
        {
            _store.DeleteCustomPreset(_preset.Id, _preset.ProjectKey);
            ReloadPresets();
            SelectPreset(Presets[0].Id);
        }

        private SessionCommandLine Build(SessionLaunchRequest request)
        {
            string program = Report?.AgentProgram ?? string.Empty;
            string shell = Report?.ShellProgram ?? string.Empty;
            return SessionCommandBuilder.Build(
                request,
                program.Length > 0 ? program : SessionRuntimes.ProgramName(Runtime),
                shell.Length > 0 ? shell : "pwsh");
        }

        private Dictionary<string, string> CreateEnvironment()
        {
            var environment = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (Target.Scope == SessionScopeKind.Ticket)
            {
                environment["SZA_TICKET_TARGET"] = Target.DisplayName;
                environment["SZA_TICKET_SPEC"] = Target.SpecPath;
            }
            return environment;
        }

        private string ConfirmationKey()
        {
            return _preset.Id + "\n" + Runtime + "\n" + SessionCommandBuilder.RenderPrompt(CreateRequest());
        }

        private static string WithInstructions(string template, string custom)
        {
            if (custom.Length == 0 || template.Length == 0)
            {
                return template + custom;
            }
            return template.Contains("{customPrompt}", StringComparison.OrdinalIgnoreCase)
                ? template.Replace("{customPrompt}", custom, StringComparison.OrdinalIgnoreCase)
                : template + "\n\n" + custom;
        }
    }
}
