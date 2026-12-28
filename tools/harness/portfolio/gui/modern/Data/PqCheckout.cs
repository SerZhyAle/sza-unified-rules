#nullable enable
using System;
using System.IO;
using System.Linq;

namespace PQShell.Modern.Data
{
    /// <summary>
    /// Where the harness scripts are when the program does not sit inside a checkout: the installed exe has no
    /// scripts above it, so every script lookup ends here.
    /// </summary>
    public static class PqCheckout
    {
        private const string DefaultHarnessRoot = @"P:\WEB\sza-unified-rules\tools\harness";

        public static string? HarnessRoot()
        {
            string? env = Environment.GetEnvironmentVariable("SZA_HARNESS_ROOT");
            string? pq = Environment.GetEnvironmentVariable("SZA_PQ_SCRIPT");
            string?[] candidates =
            {
                env,
                string.IsNullOrWhiteSpace(pq) ? null : Path.GetDirectoryName(Path.GetDirectoryName(pq)),
                DefaultHarnessRoot
            };
            return candidates.FirstOrDefault(c => !string.IsNullOrWhiteSpace(c) && Directory.Exists(c));
        }

        /// <summary>The full path of an existing file under the harness root, or null.</summary>
        public static string? Find(params string[] parts)
        {
            string? root = HarnessRoot();
            if (root == null)
            {
                return null;
            }
            string path = Path.GetFullPath(Path.Combine(parts.Prepend(root).ToArray()));
            return File.Exists(path) ? path : null;
        }
    }
}
