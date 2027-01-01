#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// External terminal host chosen for one-click pop-out.
    /// </summary>
    public enum ExternalTerminalKind
    {
        WindowsTerminal = 0,
        PowerShell = 1
    }

    /// <summary>
    /// Session context passed to an external terminal window without changing any system-wide settings.
    /// </summary>
    public sealed class ExternalTerminalPopOutRequest
    {
        public string WorkingDirectory { get; set; } = string.Empty;
        public string Title { get; set; } = string.Empty;
        public string SessionId { get; set; } = string.Empty;
        public string ProjectKey { get; set; } = string.Empty;
        public TerminalSessionType SessionType { get; set; } = TerminalSessionType.Shell;
        public string SessionCommand { get; set; } = string.Empty;
        public bool ExecuteCommand { get; set; }
        public bool KeepOpenAfterCommand { get; set; } = true;
        public IReadOnlyDictionary<string, string>? EnvironmentVariables { get; set; }

        /// <summary>
        /// Opens a console window instead of a Windows Terminal tab. Only then is the returned process the session
        /// itself: <c>wt.exe</c> hands the tab over and ends at once.
        /// </summary>
        public bool OwnWindow { get; set; }

        public static ExternalTerminalPopOutRequest FromSession(TerminalSession session)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            TerminalSessionMetadata meta = session.Metadata;
            return new ExternalTerminalPopOutRequest
            {
                WorkingDirectory = meta.WorkingDirectory,
                Title = meta.Title,
                SessionId = meta.SessionId,
                ProjectKey = meta.ProjectKey,
                SessionType = meta.SessionType,
                SessionCommand = meta.Command,
                ExecuteCommand = false,
                KeepOpenAfterCommand = true
            };
        }

        public static ExternalTerminalPopOutRequest FromBinding(SessionTabBinding binding)
        {
            if (binding == null) throw new ArgumentNullException(nameof(binding));
            ExternalTerminalPopOutRequest req = FromSession(binding.Session);
            if (!string.IsNullOrWhiteSpace(binding.DisplayTitle))
            {
                req.Title = binding.DisplayTitle;
            }
            return req;
        }
    }

    /// <summary>
    /// Concrete command specification constructed by <see cref="ExternalTerminalLauncher"/>.
    /// </summary>
    public sealed class ExternalTerminalLaunchSpec
    {
        public ExternalTerminalLaunchSpec(
            ExternalTerminalKind kind,
            string executablePath,
            IReadOnlyList<string> arguments,
            string workingDirectory,
            string title,
            IReadOnlyDictionary<string, string> sessionContextEnvironment)
        {
            Kind = kind;
            ExecutablePath = executablePath ?? throw new ArgumentNullException(nameof(executablePath));
            Arguments = arguments ?? Array.Empty<string>();
            WorkingDirectory = workingDirectory ?? string.Empty;
            Title = title ?? string.Empty;
            SessionContextEnvironment = sessionContextEnvironment ?? new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        }

        public ExternalTerminalKind Kind { get; }
        public string ExecutablePath { get; }
        public IReadOnlyList<string> Arguments { get; }
        public string WorkingDirectory { get; }
        public string Title { get; }
        public IReadOnlyDictionary<string, string> SessionContextEnvironment { get; }

        public ProcessStartInfo ToProcessStartInfo()
        {
            var psi = new ProcessStartInfo(ExecutablePath)
            {
                UseShellExecute = false
            };

            for (int i = 0; i < Arguments.Count; i++)
            {
                psi.ArgumentList.Add(Arguments[i]);
            }

            if (!string.IsNullOrWhiteSpace(WorkingDirectory))
            {
                psi.WorkingDirectory = WorkingDirectory;
            }

            foreach (KeyValuePair<string, string> kv in SessionContextEnvironment)
            {
                psi.Environment[kv.Key] = kv.Value;
            }

            return psi;
        }
    }

    /// <summary>
    /// Outcome returned when popping a session out to an external terminal.
    /// </summary>
    public sealed class ExternalTerminalLaunchResult
    {
        private ExternalTerminalLaunchResult(
            bool launched,
            ExternalTerminalKind? kind,
            ExternalTerminalLaunchSpec? spec,
            int? processId,
            bool usedFallback,
            string? error)
        {
            Launched = launched;
            Kind = kind;
            Spec = spec;
            ProcessId = processId;
            UsedFallback = usedFallback;
            Error = error;
        }

        public bool Launched { get; }
        public ExternalTerminalKind? Kind { get; }
        public ExternalTerminalLaunchSpec? Spec { get; }
        public int? ProcessId { get; }
        public bool UsedFallback { get; }
        public string? Error { get; }

        public static ExternalTerminalLaunchResult Success(
            ExternalTerminalLaunchSpec spec,
            int? processId,
            bool usedFallback)
        {
            return new ExternalTerminalLaunchResult(true, spec.Kind, spec, processId, usedFallback, null);
        }

        public static ExternalTerminalLaunchResult Failure(string error, bool usedFallback = false, ExternalTerminalLaunchSpec? spec = null)
        {
            return new ExternalTerminalLaunchResult(false, spec?.Kind, spec, null, usedFallback, error);
        }
    }

    public interface IExternalExecutableResolver
    {
        string? ResolveExecutable(string executableName);
    }

    public interface IExternalProcessStarter
    {
        int Start(ProcessStartInfo startInfo);
    }

    /// <summary>
    /// Read-only executable resolver locating <c>wt.exe</c>, <c>pwsh.exe</c>, or <c>powershell.exe</c>
    /// without mutating PATH or any system settings.
    /// </summary>
    public sealed class DefaultExternalExecutableResolver : IExternalExecutableResolver
    {
        public string? ResolveExecutable(string executableName)
        {
            if (string.IsNullOrWhiteSpace(executableName))
            {
                return null;
            }

            string name = executableName.Trim();
            string pathEnv = Environment.GetEnvironmentVariable("PATH") ?? string.Empty;
            string[] dirs = pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries);
            for (int i = 0; i < dirs.Length; i++)
            {
                try
                {
                    string candidate = Path.Combine(dirs[i].Trim(), name);
                    if (File.Exists(candidate))
                    {
                        return candidate;
                    }
                }
                catch
                {
                    // Skip malformed PATH entries.
                }
            }

            if (string.Equals(name, "wt.exe", StringComparison.OrdinalIgnoreCase))
            {
                string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                if (!string.IsNullOrWhiteSpace(localAppData))
                {
                    string wtAlias = Path.Combine(localAppData, "Microsoft", "WindowsApps", "wt.exe");
                    if (File.Exists(wtAlias))
                    {
                        return wtAlias;
                    }
                }
            }
            else if (string.Equals(name, "pwsh.exe", StringComparison.OrdinalIgnoreCase))
            {
                string programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
                if (!string.IsNullOrWhiteSpace(programFiles))
                {
                    string pf7 = Path.Combine(programFiles, "PowerShell", "7", "pwsh.exe");
                    if (File.Exists(pf7))
                    {
                        return pf7;
                    }
                }
            }

            return null;
        }
    }

    public sealed class DefaultExternalProcessStarter : IExternalProcessStarter
    {
        public int Start(ProcessStartInfo startInfo)
        {
            if (startInfo == null) throw new ArgumentNullException(nameof(startInfo));
            using Process? proc = Process.Start(startInfo);
            return proc?.Id ?? 0;
        }
    }

    /// <summary>
    /// Launches an external Windows Terminal (<c>wt.exe</c>) tab with automatic <c>pwsh.exe</c>
    /// fallback, preserving working directory and session context through child-scoped environment
    /// variables and an encoded bootstrap banner while leaving system-wide terminal settings untouched.
    /// </summary>
    public sealed class ExternalTerminalLauncher
    {
        private readonly IExternalExecutableResolver _resolver;
        private readonly IExternalProcessStarter _starter;

        public ExternalTerminalLauncher(
            IExternalExecutableResolver? executableResolver = null,
            IExternalProcessStarter? processStarter = null)
        {
            _resolver = executableResolver ?? new DefaultExternalExecutableResolver();
            _starter = processStarter ?? new DefaultExternalProcessStarter();
        }

        public static string EncodePowerShellScript(string script)
        {
            return Convert.ToBase64String(Encoding.Unicode.GetBytes(script ?? string.Empty));
        }

        public static string DecodePowerShellScript(string encodedBase64)
        {
            if (string.IsNullOrWhiteSpace(encodedBase64))
            {
                return string.Empty;
            }
            return Encoding.Unicode.GetString(Convert.FromBase64String(encodedBase64));
        }

        public static string BuildSessionBootstrapScript(ExternalTerminalPopOutRequest request)
        {
            if (request == null) throw new ArgumentNullException(nameof(request));
            string title = ResolveSafeTitle(request);
            var sb = new StringBuilder();
            sb.Append("$Host.UI.RawUI.WindowTitle = ");
            sb.Append(QuotePowerShellSingle(title));
            sb.AppendLine(";");

            string summary = string.IsNullOrWhiteSpace(request.ProjectKey)
                ? $"PQShell session: {title}"
                : $"PQShell session [{request.ProjectKey}] ({request.SessionType}): {title}";
            sb.Append("Write-Host ");
            sb.Append(QuotePowerShellSingle(summary));
            sb.AppendLine(" -ForegroundColor Cyan;");

            if (!string.IsNullOrWhiteSpace(request.SessionCommand))
            {
                if (request.ExecuteCommand)
                {
                    sb.AppendLine(request.SessionCommand);
                }
                else
                {
                    sb.Append("Write-Host ");
                    sb.Append(QuotePowerShellSingle($"Session command (not auto-run): {request.SessionCommand}"));
                    sb.AppendLine(" -ForegroundColor DarkGray;");
                }
            }

            return sb.ToString().TrimEnd();
        }

        public ExternalTerminalLaunchSpec? BuildLaunchSpec(
            ExternalTerminalPopOutRequest request,
            bool preferWindowsTerminal = true)
        {
            if (request == null) throw new ArgumentNullException(nameof(request));

            string? shellPath = ResolveShellExecutable();
            if (string.IsNullOrWhiteSpace(shellPath))
            {
                return null;
            }

            string? wtPath = preferWindowsTerminal ? _resolver.ResolveExecutable("wt.exe") : null;
            string workingDir = SanitizeWorkingDirectory(request.WorkingDirectory);
            string title = ResolveSafeTitle(request);
            string encodedScript = EncodePowerShellScript(BuildSessionBootstrapScript(request));
            Dictionary<string, string> env = BuildChildContextEnvironment(request, title);

            if (!string.IsNullOrWhiteSpace(wtPath))
            {
                var args = new List<string> { "new-tab" };
                if (!string.IsNullOrWhiteSpace(workingDir))
                {
                    args.Add("-d");
                    args.Add(workingDir);
                }
                args.Add("--title");
                args.Add(title);
                args.Add("--");
                args.Add(shellPath);
                args.Add("-NoLogo");
                if (request.KeepOpenAfterCommand)
                {
                    args.Add("-NoExit");
                }
                args.Add("-EncodedCommand");
                args.Add(encodedScript);

                return new ExternalTerminalLaunchSpec(
                    ExternalTerminalKind.WindowsTerminal,
                    wtPath,
                    args,
                    workingDir,
                    title,
                    env);
            }

            var pwshArgs = new List<string> { "-NoLogo" };
            if (request.KeepOpenAfterCommand)
            {
                pwshArgs.Add("-NoExit");
            }
            if (!string.IsNullOrWhiteSpace(workingDir) && IsPowerShell7Executable(shellPath))
            {
                pwshArgs.Add("-WorkingDirectory");
                pwshArgs.Add(workingDir);
            }
            pwshArgs.Add("-EncodedCommand");
            pwshArgs.Add(encodedScript);

            return new ExternalTerminalLaunchSpec(
                ExternalTerminalKind.PowerShell,
                shellPath,
                pwshArgs,
                workingDir,
                title,
                env);
        }

        public ExternalTerminalLaunchResult PopOut(TerminalSession session)
        {
            return PopOut(ExternalTerminalPopOutRequest.FromSession(session));
        }

        public ExternalTerminalLaunchResult PopOut(ExternalTerminalPopOutRequest request)
        {
            if (request == null) throw new ArgumentNullException(nameof(request));

            // A worker gets its own console window, not a tab: the owner watches and closes them one by one.
            bool ownWindow = request.OwnWindow || request.SessionType == TerminalSessionType.Worker;
            ExternalTerminalLaunchSpec? wtSpec = BuildLaunchSpec(request, preferWindowsTerminal: !ownWindow);
            if (wtSpec == null)
            {
                return ExternalTerminalLaunchResult.Failure("Neither wt.exe nor pwsh.exe/powershell.exe could be located.");
            }

            bool triedWt = wtSpec.Kind == ExternalTerminalKind.WindowsTerminal;
            try
            {
                int pid = _starter.Start(wtSpec.ToProcessStartInfo());
                return ExternalTerminalLaunchResult.Success(wtSpec, pid, usedFallback: !triedWt && !ownWindow);
            }
            catch (Exception wtEx) when (triedWt)
            {
                ExternalTerminalLaunchSpec? fallbackSpec = BuildLaunchSpec(request, preferWindowsTerminal: false);
                if (fallbackSpec == null)
                {
                    return ExternalTerminalLaunchResult.Failure(
                        $"Windows Terminal failed ({wtEx.Message}) and no PowerShell fallback was found.",
                        usedFallback: true,
                        spec: wtSpec);
                }

                try
                {
                    int pid = _starter.Start(fallbackSpec.ToProcessStartInfo());
                    return ExternalTerminalLaunchResult.Success(fallbackSpec, pid, usedFallback: true);
                }
                catch (Exception pwshEx)
                {
                    return ExternalTerminalLaunchResult.Failure(
                        $"Windows Terminal failed ({wtEx.Message}); PowerShell fallback also failed ({pwshEx.Message}).",
                        usedFallback: true,
                        spec: fallbackSpec);
                }
            }
            catch (Exception ex)
            {
                return ExternalTerminalLaunchResult.Failure(
                    $"Failed to launch external terminal: {ex.Message}",
                    usedFallback: true,
                    spec: wtSpec);
            }
        }

        private string? ResolveShellExecutable()
        {
            string? pwsh = _resolver.ResolveExecutable("pwsh.exe");
            if (!string.IsNullOrWhiteSpace(pwsh))
            {
                return pwsh;
            }
            return _resolver.ResolveExecutable("powershell.exe");
        }

        private static bool IsPowerShell7Executable(string shellPath)
        {
            return string.Equals(Path.GetFileName(shellPath), "pwsh.exe", StringComparison.OrdinalIgnoreCase);
        }

        private static string ResolveSafeTitle(ExternalTerminalPopOutRequest request)
        {
            string candidate = !string.IsNullOrWhiteSpace(request.Title)
                ? request.Title
                : !string.IsNullOrWhiteSpace(request.ProjectKey)
                    ? $"{request.ProjectKey} ({request.SessionType})"
                    : "PQShell Session";
            return candidate.Replace("\r", " ", StringComparison.Ordinal)
                .Replace("\n", " ", StringComparison.Ordinal)
                .Trim();
        }

        private static string SanitizeWorkingDirectory(string? workingDirectory)
        {
            if (string.IsNullOrWhiteSpace(workingDirectory))
            {
                return string.Empty;
            }
            return workingDirectory.Trim();
        }

        private static Dictionary<string, string> BuildChildContextEnvironment(
            ExternalTerminalPopOutRequest request,
            string title)
        {
            var env = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (!string.IsNullOrWhiteSpace(request.SessionId))
            {
                env["PQSHELL_POPOUT_SESSION_ID"] = request.SessionId.Trim();
            }
            if (!string.IsNullOrWhiteSpace(request.ProjectKey))
            {
                env["PQSHELL_POPOUT_PROJECT"] = request.ProjectKey.Trim();
            }
            env["PQSHELL_POPOUT_TITLE"] = title;
            env["PQSHELL_POPOUT_TYPE"] = request.SessionType.ToString();
            if (!string.IsNullOrWhiteSpace(request.SessionCommand))
            {
                env["PQSHELL_POPOUT_COMMAND"] = request.SessionCommand;
            }
            env["PYTHONUTF8"] = "1";

            if (request.EnvironmentVariables != null)
            {
                foreach (KeyValuePair<string, string> kv in request.EnvironmentVariables)
                {
                    if (!string.IsNullOrWhiteSpace(kv.Key))
                    {
                        env[kv.Key] = kv.Value ?? string.Empty;
                    }
                }
            }

            return env;
        }

        private static string QuotePowerShellSingle(string value)
        {
            return "'" + (value ?? string.Empty).Replace("'", "''", StringComparison.Ordinal) + "'";
        }
    }
}
