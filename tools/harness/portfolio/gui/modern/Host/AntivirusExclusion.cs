#nullable enable
// CANONR-1419: PQShell puts its own program files into the Microsoft Defender exclusions (APP-COMMANDS section 22).
// The settings actions and the "antivirus" verbs share this file. No caller can name a path or a process.
// Pure .NET, no WPF: tools/tests/pqshell-antivirus.tests.ps1 compiles it with a fake Defender call.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using System.Threading.Tasks;

namespace PQShell.Modern.Host
{
    /// <summary>The program's own files: every binary is a path exclusion, every executable a process exclusion.</summary>
    public sealed class AntivirusTargets
    {
        // The delivery folder is shared with other programs and writable by the user, so files are named one by one
        // and the folder itself is never a target.
        private static readonly string[] OwnBinaries = { "PQShellModern.exe", "PQShellModern.dll", "PQShell.exe", "PQShell.dll" };

        public AntivirusTargets(IReadOnlyList<string> paths, IReadOnlyList<string> processes)
        {
            Paths = paths;
            Processes = processes;
        }

        public IReadOnlyList<string> Paths { get; }
        public IReadOnlyList<string> Processes { get; }

        public static AntivirusTargets InFolder(string? folder)
        {
            var paths = new List<string>();
            var processes = new List<string>();
            if (!string.IsNullOrEmpty(folder))
            {
                foreach (string name in OwnBinaries)
                {
                    string full = Path.GetFullPath(Path.Combine(folder, name));
                    if (!File.Exists(full)) continue;
                    paths.Add(full);
                    if (name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)) processes.Add(full);
                }
            }
            return new AntivirusTargets(paths, processes);
        }

        public static AntivirusTargets OfThisInstallation() => InFolder(Path.GetDirectoryName(Environment.ProcessPath));
    }

    /// <summary>What one Defender call reported: the exclusion lists are read after the change, never assumed.</summary>
    public sealed class DefenderReading
    {
        public bool Active { get; set; }
        /// <summary>Windows hid the lists (a caller that is no administrator, or a policy).</summary>
        public bool Hidden { get; set; }
        public string[] Paths { get; set; } = Array.Empty<string>();
        public string[] Processes { get; set; } = Array.Empty<string>();
        public string Error { get; set; } = "";
    }

    public sealed class AntivirusAnswer
    {
        public AntivirusAnswer(string status, int exitCode, string? reason, string message, string state, AntivirusTargets targets)
        {
            Status = status;
            ExitCode = exitCode;
            Reason = reason;
            Message = message;
            State = state;
            Targets = targets;
        }

        /// <summary>done, failed or refused.</summary>
        public string Status { get; }
        public int ExitCode { get; }
        public string? Reason { get; }
        public string Message { get; }
        /// <summary>excluded, partial, not-excluded or unknown.</summary>
        public string State { get; }
        public AntivirusTargets Targets { get; }

        public string DataJson => JsonSerializer.Serialize(new { state = State, paths = Targets.Paths, processes = Targets.Processes });
    }

    public sealed class AntivirusExclusion
    {
        public const string StatusAction = "status";
        public const string AddAction = "add";
        public const string RemoveAction = "remove";

        private const int CallTimeoutMs = 45000;
        private const int CancelledByPerson = 1223;

        // Lists arrive through the environment, so no path is ever parsed as script text. The answer is ASCII JSON.
        private const string DefenderScript = @"
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$paths = @($env:PQSHELL_AV_PATHS -split '\|' | Where-Object { $_ })
$processes = @($env:PQSHELL_AV_PROCESSES -split '\|' | Where-Object { $_ })
$r = [ordered]@{ Active = $false; Hidden = $false; Paths = @(); Processes = @(); Error = '' }
try {
    $s = Get-MpComputerStatus
    $r.Active = [bool]($s.AntivirusEnabled -and (-not $s.AMRunningMode -or $s.AMRunningMode -eq 'Normal'))
} catch { $r.Error = $_.Exception.Message }
if ($r.Active) {
    try {
        if ($env:PQSHELL_AV_ACTION -eq 'add') { Add-MpPreference -ExclusionPath $paths -ExclusionProcess $processes }
        if ($env:PQSHELL_AV_ACTION -eq 'remove') { Remove-MpPreference -ExclusionPath $paths -ExclusionProcess $processes }
    } catch { $r.Error = $_.Exception.Message }
    try {
        $p = Get-MpPreference
        $r.Paths = @($p.ExclusionPath | Where-Object { $_ })
        $r.Processes = @($p.ExclusionProcess | Where-Object { $_ })
        $r.Hidden = @(@($r.Paths + $r.Processes) -like 'N/A:*').Count -gt 0
    } catch { $r.Hidden = $true; if (-not $r.Error) { $r.Error = $_.Exception.Message } }
}
$json = ConvertTo-Json -InputObject $r -Compress
[Console]::Out.Write([regex]::Replace($json, '[^\x20-\x7E]', { param($m) '\u{0:x4}' -f [int][char]$m.Value }))
";

        private readonly AntivirusTargets targets;
        private readonly Func<bool> isElevated;
        private readonly Func<string, AntivirusTargets, DefenderReading> callDefender;

        public AntivirusExclusion(
            AntivirusTargets? targets = null,
            Func<bool>? isElevated = null,
            Func<string, AntivirusTargets, DefenderReading>? callDefender = null)
        {
            this.targets = targets ?? AntivirusTargets.OfThisInstallation();
            this.isElevated = isElevated ?? IsElevated;
            this.callDefender = callDefender ?? CallDefender;
        }

        public AntivirusTargets Targets => targets;

        /// <summary>Does the work in this process. Never raises an elevation prompt.</summary>
        public AntivirusAnswer Run(string action)
        {
            bool changes = action == AddAction || action == RemoveAction;
            if (!changes && action != StatusAction) throw new ArgumentException("Unknown antivirus action.", nameof(action));
            if (targets.Paths.Count == 0)
            {
                return Answer("failed", 11, "target-missing", "No PQShell program file was found next to this program.", "unknown");
            }

            bool elevated = isElevated();
            // Without administrator rights only the state of Defender is read, so a refused change never starts one.
            DefenderReading reading = callDefender(changes && elevated ? action : StatusAction, targets);
            if (!reading.Active)
            {
                return Answer("failed", 11, "target-missing", "Microsoft Defender Antivirus is not the active antivirus on this computer.", "unknown");
            }

            string state = elevated && !reading.Hidden ? StateOf(reading) : "unknown";
            if (!changes)
            {
                return Answer("done", 0, null, elevated && reading.Error.Length > 0 ? "The exclusions could not be read. " + reading.Error.Trim() : StatusMessage(state), state);
            }
            if (!elevated)
            {
                return Answer("refused", 12, "needs-person", "Changing the Microsoft Defender exclusions needs administrator rights. Run this command as administrator.", state);
            }
            if (state == (action == AddAction ? "excluded" : "not-excluded"))
            {
                return Answer("done", 0, null, StatusMessage(state), state);
            }
            string detail = reading.Error.Length > 0 ? " " + reading.Error.Trim() : " Tamper protection or a policy may have ignored it.";
            return Answer("failed", 1, "error", "Microsoft Defender did not apply the change." + detail, state);
        }

        /// <summary>The settings way: the person confirmed the targets, now Windows asks for elevation. Null when they refused it.</summary>
        public int? RunElevatedFromSettings(string action)
        {
            if (action != AddAction && action != RemoveAction) throw new ArgumentException("Unknown antivirus action.", nameof(action));
            var start = new ProcessStartInfo
            {
                FileName = Environment.ProcessPath ?? "",
                Arguments = action == AddAction ? "antivirus add --yes" : "antivirus remove",
                UseShellExecute = true,
                Verb = "runas",
                WindowStyle = ProcessWindowStyle.Hidden,
            };
            try
            {
                using Process? process = Process.Start(start);
                if (process == null) return 1;
                process.WaitForExit();
                return process.ExitCode;
            }
            catch (Win32Exception ex) when (ex.NativeErrorCode == CancelledByPerson)
            {
                return null;
            }
            catch (Exception ex) when (ex is Win32Exception || ex is InvalidOperationException)
            {
                return 1;
            }
        }

        private AntivirusAnswer Answer(string status, int exitCode, string? reason, string message, string state) =>
            new AntivirusAnswer(status, exitCode, reason, message, state, targets);

        private string StateOf(DefenderReading reading)
        {
            var paths = new HashSet<string>(reading.Paths, StringComparer.OrdinalIgnoreCase);
            var processes = new HashSet<string>(reading.Processes, StringComparer.OrdinalIgnoreCase);
            int found = 0;
            foreach (string path in targets.Paths) if (paths.Contains(path)) found++;
            foreach (string process in targets.Processes) if (processes.Contains(process)) found++;
            if (found == 0) return "not-excluded";
            return found == targets.Paths.Count + targets.Processes.Count ? "excluded" : "partial";
        }

        private static string StatusMessage(string state)
        {
            switch (state)
            {
                case "excluded": return "PQShell is in the Microsoft Defender exclusions.";
                case "partial": return "Only some PQShell files are in the Microsoft Defender exclusions.";
                case "not-excluded": return "PQShell is not in the Microsoft Defender exclusions.";
                default: return "Windows shows the Microsoft Defender exclusions to administrators only.";
            }
        }

        private static bool IsElevated()
        {
            using WindowsIdentity identity = WindowsIdentity.GetCurrent();
            return new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
        }

        private static DefenderReading CallDefender(string action, AntivirusTargets targets)
        {
            var start = new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                StandardOutputEncoding = Encoding.ASCII,
            };
            foreach (string arg in new[] { "-NoProfile", "-NonInteractive", "-Command", DefenderScript }) start.ArgumentList.Add(arg);
            // A PowerShell 7 parent leaves module folders here that Windows PowerShell cannot load.
            start.Environment.Remove("PSModulePath");
            start.Environment["PQSHELL_AV_ACTION"] = action;
            start.Environment["PQSHELL_AV_PATHS"] = string.Join("|", targets.Paths);
            start.Environment["PQSHELL_AV_PROCESSES"] = string.Join("|", targets.Processes);
            try
            {
                using Process process = Process.Start(start) ?? throw new InvalidOperationException("Windows PowerShell did not start.");
                process.StandardInput.Close();
                Task<string> output = process.StandardOutput.ReadToEndAsync();
                if (!process.WaitForExit(CallTimeoutMs))
                {
                    process.Kill(entireProcessTree: true);
                    return Unreadable("Microsoft Defender did not answer in time.");
                }
                return JsonSerializer.Deserialize<DefenderReading>(output.GetAwaiter().GetResult()) ?? Unreadable("Microsoft Defender gave no answer.");
            }
            catch (Exception ex) when (ex is Win32Exception || ex is InvalidOperationException || ex is JsonException || ex is IOException)
            {
                return Unreadable(ex.Message);
            }
        }

        // Not "Defender is absent": the question itself failed, so a change is reported failed and a status unknown.
        private static DefenderReading Unreadable(string error) => new DefenderReading { Active = true, Hidden = true, Error = error };
    }
}
