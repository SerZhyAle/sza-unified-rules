#nullable enable
using System;
using System.Collections.Generic;
using System.IO;

namespace PQShell.Modern.Sessions
{
    /// <summary>
    /// Finds an agent program without running it: PATH first, then the folders the installers use. In one folder
    /// <c>.exe</c> beats <c>.ps1</c> beats <c>.cmd</c>, because <c>cmd</c> cannot carry every prompt.
    /// </summary>
    public static class SessionCliProbe
    {
        private static readonly string[] Extensions = { ".exe", ".ps1", ".cmd", ".bat" };

        public static string? Find(string program)
        {
            return Find(program, SearchFolders());
        }

        public static string? Find(string program, IEnumerable<string> folders)
        {
            string name = (program ?? string.Empty).Trim();
            if (name.Length == 0)
            {
                return null;
            }
            bool hasExtension = Path.HasExtension(name);
            foreach (string raw in folders)
            {
                string folder = (raw ?? string.Empty).Trim().Trim('"');
                if (folder.Length == 0 || !Path.IsPathFullyQualified(folder))
                {
                    continue;
                }
                try
                {
                    foreach (string extension in hasExtension ? new[] { string.Empty } : Extensions)
                    {
                        string candidate = Path.Combine(folder, name + extension);
                        if (File.Exists(candidate))
                        {
                            return candidate;
                        }
                    }
                }
                catch (ArgumentException)
                {
                    // A malformed PATH entry is skipped.
                }
            }
            return null;
        }

        private static IEnumerable<string> SearchFolders()
        {
            foreach (string entry in (Environment.GetEnvironmentVariable("PATH") ?? string.Empty)
                .Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
            {
                yield return entry;
            }

            string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string roaming = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            string programs = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            yield return Path.Combine(local, "Programs");
            yield return Path.Combine(local, "Programs", "claude");
            yield return Path.Combine(local, "Programs", "Antigravity");
            yield return Path.Combine(local, "agy", "bin");
            yield return Path.Combine(home, ".local", "bin");
            yield return Path.Combine(home, ".claude", "local");
            yield return Path.Combine(roaming, "npm");
            yield return Path.Combine(programs, "PowerShell", "7");
        }
    }
}
