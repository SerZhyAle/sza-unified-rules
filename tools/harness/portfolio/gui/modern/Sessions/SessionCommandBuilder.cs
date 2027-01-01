#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Sessions
{
    /// <summary>
    /// Refuses credentials on a command line or in the environment of a session: both are readable by other
    /// programs, and an API key there silently moves an agent from the subscription to paid tokens.
    /// </summary>
    public static class SessionCredentialGuard
    {
        private static readonly Regex CredentialFlag = new Regex(
            @"(?i)(?:^|\s)(?:--?(?:api[-_]?key|access[-_]?token|auth[-_]?token|bearer|client[-_]?secret|password|secret|token)(?:=|\s|$))",
            RegexOptions.Compiled | RegexOptions.CultureInvariant);

        private static readonly HashSet<string> ForbiddenNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "ANTHROPIC_API_KEY", "ANTHROPIC_CREDITS_API_KEY", "ANTHROPIC_AUTH_TOKEN", "OPENAI_API_KEY", "OPENAI_ADMIN_KEY",
            "GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_APPLICATION_CREDENTIALS", "MISTRAL_API_KEY", "META_API_KEY",
            "GITHUB_TOKEN", "GH_TOKEN"
        };

        private static readonly string[] ForbiddenSuffixes = { "_API_KEY", "_ACCESS_TOKEN", "_AUTH_TOKEN", "_SECRET", "_PASSWORD" };

        public static bool HasCredentialFlag(string? text)
        {
            return !string.IsNullOrEmpty(text) && CredentialFlag.IsMatch(text);
        }

        public static bool IsForbiddenName(string? name)
        {
            string candidate = (name ?? string.Empty).Trim();
            return candidate.Length > 0
                && (ForbiddenNames.Contains(candidate)
                    || ForbiddenSuffixes.Any(s => candidate.EndsWith(s, StringComparison.OrdinalIgnoreCase)));
        }

        public static void AssertText(string? text, string field)
        {
            if (HasCredentialFlag(text))
            {
                throw new InvalidOperationException($"Credential flags are not allowed in {field}.");
            }
        }

        public static void AssertArguments(IEnumerable<string> arguments)
        {
            foreach (string argument in arguments)
            {
                if (HasCredentialFlag(argument))
                {
                    // The value behind the flag never reaches the message.
                    string flag = CredentialFlag.Match(argument).Value.Trim().TrimEnd('=');
                    throw new InvalidOperationException($"Refusing command containing credential flag in argument '{flag}'.");
                }
            }
        }

        public static void AssertEnvironment(IEnumerable<KeyValuePair<string, string>>? environment)
        {
            foreach (KeyValuePair<string, string> pair in environment ?? Array.Empty<KeyValuePair<string, string>>())
            {
                if (IsForbiddenName(pair.Key))
                {
                    throw new InvalidOperationException($"Refusing command containing credential environment variable '{pair.Key}'.");
                }
            }
        }
    }

    /// <summary>Everything the launch dialog chose, before it becomes a command line.</summary>
    public sealed class SessionLaunchRequest
    {
        public SessionScopeKind Scope { get; set; } = SessionScopeKind.Ticket;
        public SessionRuntimeKind Runtime { get; set; } = SessionRuntimeKind.Claude;
        public string RepoKey { get; set; } = string.Empty;
        public string RepoPath { get; set; } = string.Empty;
        public string TicketId { get; set; } = string.Empty;
        public SessionPreset Preset { get; set; } = new SessionPreset();
        public string Model { get; set; } = string.Empty;
        public string Effort { get; set; } = string.Empty;
        public string CustomPrompt { get; set; } = string.Empty;
        public string PqScriptPath { get; set; } = string.Empty;
        public IReadOnlyDictionary<string, string>? Environment { get; set; }

        /// <summary>Session id handed to an agent that accepts one (Claude), so its transcript is known in advance.</summary>
        public string RuntimeSessionId { get; set; } = string.Empty;
    }

    /// <summary>A built launch: the agent's own arguments and the two forms that start it.</summary>
    public sealed class SessionCommandLine
    {
        public string Program { get; set; } = string.Empty;
        public IReadOnlyList<string> Arguments { get; set; } = Array.Empty<string>();
        public string Prompt { get; set; } = string.Empty;
        public string Model { get; set; } = string.Empty;
        public string Effort { get; set; } = string.Empty;
        public IReadOnlyList<string> Warnings { get; set; } = Array.Empty<string>();

        /// <summary>What the dialog shows: the agent call as PowerShell would take it.</summary>
        public string DisplayText { get; set; } = string.Empty;

        /// <summary>Full process command line of the deck session. It ends when the agent ends.</summary>
        public string DeckCommandLine { get; set; } = string.Empty;

        /// <summary>Script body for the external terminal; it waits for Enter only after an error.</summary>
        public string ExternalScript { get; set; } = string.Empty;
    }

    /// <summary>
    /// Turns a <see cref="SessionLaunchRequest"/> into a command line. The agent is called inside one PowerShell 7
    /// process through an encoded script, so a prompt with quotes, line breaks or <c>$</c> arrives unchanged.
    /// </summary>
    public static class SessionCommandBuilder
    {
        /// <summary>Limit of a Windows process command line, less a margin for the host's own additions.</summary>
        public const int MaxCommandLineLength = 31000;
        public const int MaxCustomPromptLength = 8000;

        private static readonly Regex Placeholder = new Regex(
            @"\{(ticketId|repoKey|repoPath|customPrompt)\}",
            RegexOptions.Compiled | RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);

        private static readonly char[] CmdUnsafe = { '\r', '\n', '"', '%', '&', '|', '<', '>', '^', '!' };

        public static string QuotePowerShellArgument(string? value)
        {
            return "'" + (value ?? string.Empty).Replace("'", "''", StringComparison.Ordinal) + "'";
        }

        public static string QuoteWindowsArgument(string? value)
        {
            string text = value ?? string.Empty;
            if (text.Length > 0 && !text.Any(c => char.IsWhiteSpace(c) || c == '"'))
            {
                return text;
            }

            var sb = new StringBuilder("\"");
            int slashes = 0;
            foreach (char c in text)
            {
                if (c == '\\')
                {
                    slashes++;
                    continue;
                }
                sb.Append('\\', c == '"' ? slashes * 2 + 1 : slashes);
                slashes = 0;
                sb.Append(c);
            }
            return sb.Append('\\', slashes * 2).Append('"').ToString();
        }

        public static string FormatPowerShellCommand(string program, IEnumerable<string> arguments)
        {
            string head = program.IndexOfAny(new[] { ' ', '\\', '/', '\'' }) >= 0
                ? "& " + QuotePowerShellArgument(program)
                : program;
            return string.Join(" ", new[] { head }.Concat(arguments.Select(QuotePowerShellArgument)));
        }

        /// <summary>Text the agent receives as its first message; empty for a robot pass and for a plain chat.</summary>
        public static string RenderPrompt(SessionLaunchRequest request)
        {
            if (request == null) throw new ArgumentNullException(nameof(request));
            if (request.Runtime == SessionRuntimeKind.RobotPass)
            {
                return string.Empty;
            }

            SessionPreset preset = request.Preset;
            string custom = (request.CustomPrompt ?? string.Empty).Trim();
            string slash = (preset.SlashCommand ?? string.Empty).Trim();
            string template = (preset.PromptTemplate ?? string.Empty).Trim();
            string raw = request.Runtime == SessionRuntimeKind.Claude && slash.Length > 0 ? slash
                : template.Length > 0 ? template
                : slash;

            bool takesCustom = raw.Contains("{customPrompt}", StringComparison.OrdinalIgnoreCase);
            // One pass over the template: braces inside the owner's own text stay as typed.
            string text = Placeholder.Replace(raw, m => m.Groups[1].Value.ToLowerInvariant() switch
            {
                "ticketid" => (request.TicketId ?? string.Empty).Trim(),
                "repokey" => (request.RepoKey ?? string.Empty).Trim(),
                "repopath" => (request.RepoPath ?? string.Empty).Trim(),
                _ => custom
            }).Trim();

            if (custom.Length > 0 && !takesCustom)
            {
                text = text.Length == 0 ? custom : text + "\n\n" + custom;
            }
            return text.Replace("\r\n", "\n", StringComparison.Ordinal);
        }

        /// <param name="request">The chosen launch.</param>
        /// <param name="programPath">Found path of the agent program; its bare name builds the preview.</param>
        /// <param name="shellPath">Found path of PowerShell 7, or its bare name.</param>
        public static SessionCommandLine Build(SessionLaunchRequest request, string programPath, string shellPath)
        {
            if (request == null) throw new ArgumentNullException(nameof(request));
            if (string.IsNullOrWhiteSpace(programPath)) throw new ArgumentException("Agent program must not be empty.", nameof(programPath));
            if (string.IsNullOrWhiteSpace(shellPath)) throw new ArgumentException("PowerShell 7 must not be empty.", nameof(shellPath));

            SessionCredentialGuard.AssertEnvironment(request.Environment);
            var warnings = new List<string>();
            bool presetFitsRuntime = request.Preset.DefaultRuntime == null || request.Preset.DefaultRuntime == request.Runtime;
            string model = ResolveOption(request.Model, presetFitsRuntime ? request.Preset.DefaultModel : string.Empty, "Model");
            string effort = ResolveOption(request.Effort, presetFitsRuntime ? request.Preset.DefaultEffort : string.Empty, "Effort");

            if (request.Runtime == SessionRuntimeKind.RobotPass)
            {
                return BuildRobotPass(request, shellPath, model, effort, warnings);
            }

            string prompt = RenderPrompt(request);
            SessionCredentialGuard.AssertText(prompt, "the prompt");
            if (prompt.StartsWith('-'))
            {
                prompt = " " + prompt; // A leading dash would be read as an option of the agent program.
            }

            var args = new List<string>();
            if (model.Length > 0)
            {
                args.Add("--model");
                args.Add(model);
            }
            switch (request.Runtime)
            {
                case SessionRuntimeKind.Claude:
                    AddPair(args, "--effort", effort);
                    AddPair(args, "--session-id", (request.RuntimeSessionId ?? string.Empty).Trim());
                    AddPrompt(args, null, prompt);
                    break;
                case SessionRuntimeKind.Codex:
                    AddPair(args, "--config", effort.Length == 0 ? string.Empty : "model_reasoning_effort=\"" + effort + "\"");
                    AddPrompt(args, null, prompt);
                    break;
                case SessionRuntimeKind.Gemini:
                    if (effort.Length > 0)
                    {
                        warnings.Add($"Gemini CLI does not accept a separate effort flag; ignoring effort override '{effort}'.");
                        effort = string.Empty;
                    }
                    AddPrompt(args, "--prompt-interactive", prompt);
                    break;
                default:
                    AddPair(args, "--effort", effort);
                    AddPrompt(args, "--prompt-interactive", prompt);
                    break;
            }

            SessionCredentialGuard.AssertArguments(args);
            string extension = Path.GetExtension(programPath);
            if ((extension.Equals(".cmd", StringComparison.OrdinalIgnoreCase) || extension.Equals(".bat", StringComparison.OrdinalIgnoreCase))
                && args.Any(a => a.IndexOfAny(CmdUnsafe) >= 0))
            {
                throw new InvalidOperationException(
                    $"'{Path.GetFileName(programPath)}' runs through cmd, which cannot carry line breaks, quotes or the characters % & | < > ^ ! in the prompt. Remove them from your instructions.");
            }

            string call = FormatPowerShellCommand(programPath, args);
            string body = "$code = 1; try { " + call + "; $code = $LASTEXITCODE } catch { Write-Host \"$_\" -ForegroundColor Red }";
            string deck = QuoteWindowsArgument(shellPath) + " -NoLogo -NoProfile -EncodedCommand " + Encode(body + "; exit $code");
            return Finish(new SessionCommandLine
            {
                Program = programPath,
                Arguments = args,
                Prompt = prompt,
                Model = model,
                Effort = effort,
                Warnings = warnings,
                DisplayText = FormatPowerShellCommand(SessionRuntimes.ProgramName(request.Runtime), args),
                DeckCommandLine = deck,
                ExternalScript = body + "; if ($code) { $null = Read-Host 'The agent ended with an error. Press Enter to close' }; exit $code"
            });
        }

        private static SessionCommandLine BuildRobotPass(
            SessionLaunchRequest request,
            string shellPath,
            string model,
            string effort,
            List<string> warnings)
        {
            string script = (request.PqScriptPath ?? string.Empty).Trim();
            if (script.Length == 0)
            {
                throw new InvalidOperationException("The pq script was not found, so a robot pass cannot start.");
            }
            if (model.Length > 0 || effort.Length > 0)
            {
                warnings.Add("Robot pass picks its model and effort from agent routing; your choice is ignored.");
            }

            string repo = (request.RepoKey ?? string.Empty).Trim();
            var args = new List<string> { "-NoProfile", "-File", script, "start" };
            if (request.Scope == SessionScopeKind.Ticket)
            {
                args.Add("-Ticket");
                args.Add(repo + ":" + (request.TicketId ?? string.Empty).Trim());
            }
            else
            {
                args.Add("-Repo");
                args.Add(repo);
            }
            SessionCredentialGuard.AssertArguments(args);
            string call = FormatPowerShellCommand(shellPath, args);
            return Finish(new SessionCommandLine
            {
                Program = shellPath,
                Arguments = args,
                Warnings = warnings,
                DisplayText = FormatPowerShellCommand("pwsh", args),
                DeckCommandLine = string.Join(" ", new[] { shellPath }.Concat(args).Select(QuoteWindowsArgument)),
                ExternalScript = call + "; exit $LASTEXITCODE"
            });
        }

        private static SessionCommandLine Finish(SessionCommandLine line)
        {
            int external = Encode(line.ExternalScript).Length;
            if (Math.Max(line.DeckCommandLine.Length, external) > MaxCommandLineLength)
            {
                throw new InvalidOperationException("The prompt is too long for a command line. Shorten your instructions or put them into the ticket.");
            }
            return line;
        }

        private static string ResolveOption(string? chosen, string? presetDefault, string field)
        {
            string value = !string.IsNullOrWhiteSpace(chosen) ? chosen : presetDefault ?? string.Empty;
            if (string.IsNullOrWhiteSpace(value))
            {
                return string.Empty;
            }
            if (value.IndexOfAny(new[] { '\r', '\n', '\0' }) >= 0)
            {
                throw new ArgumentException($"{field} must not contain control line breaks or NUL.");
            }
            value = value.Trim();
            SessionCredentialGuard.AssertText(value, field.ToLowerInvariant());
            if (value.Any(char.IsWhiteSpace))
            {
                throw new ArgumentException($"{field} must not contain whitespace.");
            }
            if (value.StartsWith('-'))
            {
                throw new ArgumentException($"{field} must not start with '-'.");
            }
            if (value.Contains('"', StringComparison.Ordinal))
            {
                throw new ArgumentException($"{field} must not contain quotes.");
            }
            return value;
        }

        private static void AddPair(List<string> args, string flag, string value)
        {
            if (value.Length > 0)
            {
                args.Add(flag);
                args.Add(value);
            }
        }

        private static void AddPrompt(List<string> args, string? flag, string prompt)
        {
            if (prompt.Length == 0)
            {
                return;
            }
            if (flag != null)
            {
                args.Add(flag);
            }
            args.Add(prompt);
        }

        private static string Encode(string script)
        {
            return Convert.ToBase64String(Encoding.Unicode.GetBytes(script));
        }
    }
}
