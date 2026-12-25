using System;
using System.Diagnostics;
using System.IO;
using PQShell.Modern.Dashboard;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Safe shell launcher helper for opening folders, specification/release documents, and VS Code
    /// workspaces from modern PQShell panels, logging failures into the command log console.
    /// </summary>
    public static class PqShellLauncher
    {
        public static Func<string, string, string?>? LaunchOverride { get; set; }

        public static bool OpenFolder(string? folderPath, CommandLogConsoleController? console = null)
        {
            if (string.IsNullOrWhiteSpace(folderPath) || !Directory.Exists(folderPath))
            {
                console?.Append($"Folder not found: {folderPath}", CommandLogTone.Warning);
                return false;
            }
            console?.Append($"Opening folder: {folderPath}", CommandLogTone.Command);
            return ExecuteShell(folderPath, string.Empty, console);
        }

        public static bool OpenFile(string? filePath, CommandLogConsoleController? console = null)
        {
            if (string.IsNullOrWhiteSpace(filePath) || !File.Exists(filePath))
            {
                console?.Append($"File not found: {filePath}", CommandLogTone.Warning);
                return false;
            }
            console?.Append($"Opening file: {filePath}", CommandLogTone.Command);
            return ExecuteShell(filePath, string.Empty, console);
        }

        public static bool OpenInVsCode(string? folderPath, CommandLogConsoleController? console = null)
        {
            if (string.IsNullOrWhiteSpace(folderPath) || !Directory.Exists(folderPath))
            {
                console?.Append($"Project folder not found: {folderPath}", CommandLogTone.Warning);
                return false;
            }
            console?.Append($"Opening in VS Code: {folderPath}", CommandLogTone.Command);
            return ExecuteShell("code", $"\"{folderPath}\"", console);
        }

        private static bool ExecuteShell(string fileName, string arguments, CommandLogConsoleController? console)
        {
            if (LaunchOverride != null)
            {
                string? overrideError = LaunchOverride(fileName, arguments);
                if (!string.IsNullOrEmpty(overrideError))
                {
                    console?.Append($"Cannot open '{fileName}': {overrideError}", CommandLogTone.Error);
                    return false;
                }
                return true;
            }

            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = fileName,
                    Arguments = arguments,
                    UseShellExecute = true
                };
                Process.Start(psi);
                return true;
            }
            catch (Exception ex)
            {
                console?.Append($"Cannot open '{fileName}': {ex.Message}", CommandLogTone.Error);
                return false;
            }
        }
    }
}
