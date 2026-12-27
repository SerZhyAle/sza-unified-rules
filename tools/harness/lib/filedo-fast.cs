// Compiled hot path of filedo-cli.ps1 (CANONR-0915): probe-cache lookup, statistics row, one FileDO call and
// the clean answers of read-text, write-text, move and exists. PowerShell pays 1-5 ms for every cold call site, which
// is most of the wrapper's cost in a short script. filedo-fast-build.ps1 compiles this file once per user with
// the .NET Framework compiler, so it stays C# 5 and works on PowerShell 7 and Windows PowerShell 5.1.
// Whatever is not a clean success goes back to the script, which owns errors, friction records and fallbacks.
using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading.Tasks;

namespace SzaFileDo
{
    public sealed class FastRun
    {
        public int ExitCode;
        public string Raw = "";
        public string Text;
        // One entry per asked path of an `exists` call: true, false, or null where only Test-Path can answer.
        public object[] Answers;
        public bool Ok;
    }

    public static class Fast
    {
        static readonly UTF8Encoding Utf8 = new UTF8Encoding(false);

        [DllImport("kernel32.dll")]
        static extern uint GetConsoleProcessList(uint[] processList, uint processCount);

        // True when attached to a console (visible or CREATE_NO_WINDOW). GetConsoleWindow()
        // returns 0 under CREATE_NO_WINDOW even though a child inherits it without a new conhost.exe.
        public static bool HasConsole()
        {
            try { return GetConsoleProcessList(new uint[1], 1) > 0; }
            catch (Exception) { return false; }
        }

        static string Env(string name)
        {
            string v = Environment.GetEnvironmentVariable(name);
            return string.IsNullOrWhiteSpace(v) ? null : v.Trim();
        }

        static bool IsOff(string v)
        {
            v = v.ToLowerInvariant();
            return v == "0" || v == "off" || v == "none" || v == "false";
        }

        // Same rules as Resolve-SzaFileDoMcpThreshold; the default comes from there as the argument.
        public static int McpThreshold(int byDefault)
        {
            string mode = Env("FILEDO_CLI_MCP");
            if (mode != null && IsOff(mode)) return 0;
            string after = Env("FILEDO_CLI_MCP_AFTER");
            if (after == null) return byDefault;
            if (IsOff(after)) return 0;
            int n;
            if (int.TryParse(after, out n)) return n <= 0 ? 0 : n;
            return byDefault;
        }

        // ---- input stamp ----

        static void AddStamp(List<string> lines, FileInfo file, ref long newest)
        {
            long ticks = file.LastWriteTimeUtc.Ticks;
            if (ticks > newest) newest = ticks;
            lines.Add(file.FullName + "|" + file.Length.ToString(CultureInfo.InvariantCulture) + "|" + ticks.ToString(CultureInfo.InvariantCulture));
        }

        // The state of the files a rank projection reads (CANONR-1299): every file under each folder, then each named
        // file, as "<sha256>:<newest write time, ticks>". A folder that cannot be listed throws.
        public static string InputStamp(string[] trees, string[] files)
        {
            List<string> lines = new List<string>();
            long newest = 0;
            foreach (string tree in trees)
            {
                DirectoryInfo dir = new DirectoryInfo(tree);
                if (!dir.Exists) { lines.Add(tree + "|-"); continue; }
                foreach (FileInfo file in dir.EnumerateFiles("*", SearchOption.AllDirectories)) AddStamp(lines, file, ref newest);
            }
            foreach (string name in files)
            {
                FileInfo file = new FileInfo(name);
                if (!file.Exists) lines.Add(name + "|-");
                else AddStamp(lines, file, ref newest);
            }
            lines.Sort(StringComparer.Ordinal);
            using (SHA256 sha = SHA256.Create())
            {
                byte[] hash = sha.ComputeHash(Utf8.GetBytes(string.Join("\n", lines.ToArray())));
                return BitConverter.ToString(hash).Replace("-", "") + ":" + newest.ToString(CultureInfo.InvariantCulture);
            }
        }

        // ---- listed entries ----

        static bool HiddenUnderRoot(string path, int rootLength, Dictionary<string, bool> cache)
        {
            if (string.IsNullOrEmpty(path) || path.TrimEnd('\\', '/').Length <= rootLength) return false;
            bool hidden;
            if (cache.TryGetValue(path, out hidden)) return hidden;
            // An entry gone since it was listed is skipped as well.
            try { hidden = (File.GetAttributes(path) & FileAttributes.Hidden) != 0; } catch { hidden = true; }
            hidden = hidden || HiddenUnderRoot(Path.GetDirectoryName(path), rootLength, cache);
            cache[path] = hidden;
            return hidden;
        }

        // ConvertTo-SzaFileDoInfos (CANONR-0916): one stat per file, none of it interpreted. A folder is
        // answered only when the listing asked for folders too.
        public static FileSystemInfo[] Infos(string root, string[] paths, bool folders, bool skipHidden)
        {
            List<FileSystemInfo> found = new List<FileSystemInfo>(paths.Length);
            Dictionary<string, bool> cache = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
            int rootLength = root.TrimEnd('\\', '/').Length;
            foreach (string path in paths)
            {
                try
                {
                    string full = Path.GetFullPath(Path.Combine(root, path));
                    FileSystemInfo info = new FileInfo(full);
                    FileAttributes attributes = info.Attributes;
                    if ((int)attributes == -1) continue;
                    if (skipHidden && ((attributes & FileAttributes.Hidden) != 0 ||
                        HiddenUnderRoot(Path.GetDirectoryName(full), rootLength, cache))) continue;
                    if ((attributes & FileAttributes.Directory) != 0)
                    {
                        if (!folders) continue;
                        info = new DirectoryInfo(full);
                    }
                    found.Add(info);
                }
                catch { }
            }
            return found.ToArray();
        }

        // ---- probe cache ----

        static string FindExe()
        {
            string set = Environment.GetEnvironmentVariable("FILEDO_CLI_EXE");
            if (!string.IsNullOrWhiteSpace(set) && File.Exists(set)) return set;
            foreach (string part in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
            {
                string d = part.Trim().Trim('"');
                if (d.Length == 0) continue;
                string prefix = d.TrimEnd('\\', '/') + "\\filedo";
                if (File.Exists(prefix + ".exe")) return prefix + ".exe";
                if (File.Exists(prefix + ".com")) return prefix + ".com";
                if (File.Exists(prefix + ".cmd")) return prefix + ".cmd";
                if (File.Exists(prefix + ".bat")) return prefix + ".bat";
            }
            string root = Environment.GetEnvironmentVariable("SZA_DELIVERY_ROOT");
            if (!string.IsNullOrWhiteSpace(root))
            {
                string c = Path.Combine(root, "filedo.exe");
                if (File.Exists(c)) return c;
            }
            return null;
        }

        static string ProbeCachePath(string exe)
        {
            string set = Env("FILEDO_CLI_PROBE_CACHE");
            if (set != null) return IsOff(set) ? null : set;
            string local = Environment.GetEnvironmentVariable("LOCALAPPDATA");
            string dir = string.IsNullOrWhiteSpace(local)
                ? Path.Combine(Path.GetTempPath(), "sza-filedo-cli-probe-cache")
                : Path.Combine(local, "sza", "filedo-cli-probe-cache");
            string safe = string.Join("_", exe.ToLowerInvariant().Split(Path.GetInvalidFileNameChars())).Replace(' ', '_');
            if (safe.Length > 120) safe = safe.Substring(0, 40) + "__" + safe.Substring(safe.Length - 78);
            return Path.Combine(dir, "probe-" + safe + ".tsv");
        }

        // The operation table from a current probe cache, or null: the script then finds and probes the program.
        public static Hashtable Resolve()
        {
            Stopwatch sw = Stopwatch.StartNew();
            try
            {
                string exe = FindExe();
                if (exe == null) return null;
                exe = Path.GetFullPath(exe);
                string cache = ProbeCachePath(exe);
                if (cache == null || !File.Exists(cache)) return null;
                FileInfo fi = new FileInfo(exe);
                string[] lines = File.ReadAllLines(cache, Encoding.UTF8);
                CultureInfo inv = CultureInfo.InvariantCulture;
                if (lines.Length < 6 || lines[0] != "sza-filedo-probe-v2" ||
                    !string.Equals(lines[1], exe, StringComparison.OrdinalIgnoreCase) ||
                    lines[2] != fi.Length.ToString(inv) || lines[3] != fi.LastWriteTimeUtc.Ticks.ToString(inv)) return null;
                char[] tab = new char[] { '\t' };
                string[] ops = lines[4].Split(tab, StringSplitOptions.RemoveEmptyEntries);
                if (ops.Length == 0) return null;
                Hashtable options = new Hashtable(StringComparer.OrdinalIgnoreCase);
                for (int i = 6; i < lines.Length; i++)
                {
                    string[] parts = lines[i].Split(tab);
                    if (parts[0].Length == 0) continue;
                    string[] names = new string[parts.Length - 1];
                    Array.Copy(parts, 1, names, 0, names.Length);
                    options[parts[0]] = names;
                }
                Hashtable cli = new Hashtable(StringComparer.OrdinalIgnoreCase);
                cli["Exe"] = exe;
                cli["Ops"] = new HashSet<string>(ops, StringComparer.OrdinalIgnoreCase);
                cli["NoHistOps"] = new HashSet<string>(lines[5].Split(tab, StringSplitOptions.RemoveEmptyEntries), StringComparer.OrdinalIgnoreCase);
                cli["Options"] = options;
                WriteStat("probe", "commands", "filedo", sw.Elapsed.TotalMilliseconds, 0, "cache", null);
                return cli;
            }
            catch (Exception) { return null; }
        }

        static bool Has(Hashtable cli, string op, string option)
        {
            string[] names = ((Hashtable)cli["Options"])[op] as string[];
            if (names == null) return false;
            foreach (string n in names) if (string.Equals(n, option, StringComparison.OrdinalIgnoreCase)) return true;
            return false;
        }

        // A script file (.cmd, .bat) as FileDO takes its arguments by other rules, so it stays with the script.
        static bool CanRun(Hashtable cli, string op)
        {
            return ((HashSet<string>)cli["Ops"]).Contains(op) &&
                ((string)cli["Exe"]).EndsWith(".exe", StringComparison.OrdinalIgnoreCase) && cli["Options"] is Hashtable;
        }

        // ---- statistics ----

        // False when the script has to write the row: the log is full and wants a rotation, or the write failed.
        public static bool WriteStat(string step, string operation, string way, double ms, int exitCode, string reason, string repo)
        {
            try
            {
                string log = Env("FILEDO_CLI_STATS_LOG");
                if (log != null)
                {
                    if (IsOff(log)) return true;
                    string dir = Path.GetDirectoryName(log);
                    if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
                }
                else
                {
                    string root = Environment.GetEnvironmentVariable("SZA_PORTFOLIO_ROOT");
                    if (string.IsNullOrWhiteSpace(root))
                    {
                        string home = Environment.GetEnvironmentVariable("USERPROFILE");
                        if (string.IsNullOrWhiteSpace(home)) return false;
                        root = Path.Combine(home, ".sza", "portfolio");
                    }
                    if (!Directory.Exists(root)) return true;
                    log = Path.Combine(root, "filedo-stats.jsonl");
                }
                long cap;
                if (!long.TryParse(Environment.GetEnvironmentVariable("FILEDO_CLI_STATS_MAX_BYTES"), out cap) || cap <= 0) cap = 4L << 20;
                FileInfo fi = new FileInfo(log);
                if (fi.Exists && fi.Length >= cap) return false;
                if (string.IsNullOrWhiteSpace(repo))
                {
                    string project = Environment.GetEnvironmentVariable("SZA_PROJECT_ROOT");
                    repo = string.IsNullOrWhiteSpace(project) ? "" : Path.GetFileName(project.TrimEnd('\\', '/'));
                }
                CultureInfo inv = CultureInfo.InvariantCulture;
                StringBuilder sb = new StringBuilder(256);
                sb.Append("{\"timestampUtc\":\"").Append(DateTime.UtcNow.ToString("o", inv)).Append('"');
                Field(sb, "step", step);
                Field(sb, "operation", operation);
                Field(sb, "way", way);
                sb.Append(",\"ms\":").Append(double.IsNaN(ms) ? "null" : Math.Round(Math.Max(0.0, ms), 2).ToString(inv));
                sb.Append(",\"exitCode\":").Append(exitCode.ToString(inv));
                Field(sb, "reason", reason);
                Field(sb, "repo", repo);
                sb.Append(",\"pid\":").Append(Process.GetCurrentProcess().Id.ToString(inv)).Append('}').Append(Environment.NewLine);
                File.AppendAllText(log, sb.ToString(), Utf8);
                return true;
            }
            catch (Exception) { return false; }
        }

        static void Field(StringBuilder sb, string name, string value)
        {
            sb.Append(",\"").Append(name).Append("\":\"");
            foreach (char c in value ?? "")
            {
                if (c == '"' || c == '\\') sb.Append('\\').Append(c);
                else if (c < 0x20) sb.Append("\\u").Append(((int)c).ToString("x4", CultureInfo.InvariantCulture));
                else sb.Append(c);
            }
            sb.Append('"');
        }

        // ---- one call ----

        static void Quote(StringBuilder sb, string arg)
        {
            if (sb.Length > 0) sb.Append(' ');
            if (arg.Length > 0 && arg.IndexOfAny(new char[] { ' ', '\t', '\r', '\n', '\v', '"' }) < 0) { sb.Append(arg); return; }
            sb.Append('"');
            int slashes = 0;
            foreach (char c in arg)
            {
                if (c == '\\') { slashes++; continue; }
                sb.Append('\\', c == '"' ? slashes * 2 + 1 : slashes);
                slashes = 0;
                sb.Append(c);
            }
            sb.Append('\\', slashes * 2).Append('"');
        }

        // One FileDO call. A null input leaves standard input with the caller's.
        public static FastRun Run(string exe, string[] arguments, string input)
        {
            StringBuilder line = new StringBuilder();
            foreach (string a in arguments) Quote(line, a);
            ProcessStartInfo psi = new ProcessStartInfo(exe, line.ToString());
            psi.UseShellExecute = false;
            psi.RedirectStandardInput = input != null;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = true;
            psi.StandardOutputEncoding = Utf8;
            psi.StandardErrorEncoding = Utf8;
            using (Process p = Process.Start(psi))
            {
                Task<string> err = p.StandardError.ReadToEndAsync();
                if (input != null)
                {
                    byte[] bytes = Utf8.GetBytes(input);
                    Stream stdin = p.StandardInput.BaseStream;
                    if (bytes.Length > 0) { stdin.Write(bytes, 0, bytes.Length); stdin.Flush(); }
                    p.StandardInput.Close();
                }
                string text = p.StandardOutput.ReadToEnd();
                p.WaitForExit();
                FastRun run = new FastRun();
                run.ExitCode = p.ExitCode;
                run.Raw = text + err.Result;
                return run;
            }
        }

        // The answer object of a run that exited 0 and says so itself, or null.
        static Dictionary<string, object> CleanAnswer(FastRun run)
        {
            return run.ExitCode == 0 ? Answer(run) : null;
        }

        // The answer object of a run whose own exit code it repeats, or null.
        static Dictionary<string, object> Answer(FastRun run)
        {
            string text = run.Raw.TrimEnd();
            string last = text.Substring(text.LastIndexOf('\n') + 1).Trim();
            if (!last.StartsWith("{", StringComparison.Ordinal)) return null;
            Dictionary<string, object> answer;
            try { answer = new Json(last).Read() as Dictionary<string, object>; }
            catch (FormatException) { return null; }
            if (answer == null) return null;
            object code;
            if (answer.TryGetValue("exitCode", out code) && !(code is double && (double)code == run.ExitCode)) return null;
            return answer;
        }

        static string Full(string cwd, string path)
        {
            return Path.GetFullPath(Path.IsPathRooted(path) ? path : Path.Combine(cwd, path));
        }

        static void Finish(List<string> args, Hashtable cli, string op)
        {
            if (((HashSet<string>)cli["NoHistOps"]).Contains(op)) args.Add("nohist");
            args.Add("--json");
        }

        static bool IsControlCharsOnly(Dictionary<string, object> data, string encName)
        {
            if (string.IsNullOrEmpty(encName)) return false;
            if (!string.Equals(encName, "utf-8", StringComparison.OrdinalIgnoreCase) &&
                !string.Equals(encName, "ascii", StringComparison.OrdinalIgnoreCase)) return false;
            Dictionary<string, object> broken = Get(data, "broken") as Dictionary<string, object>;
            if (broken == null || broken.Count == 0) return false;
            bool hasCtrl = false;
            double ctrlCount = 0;
            foreach (KeyValuePair<string, object> kv in broken)
            {
                string key = kv.Key;
                object val = kv.Value;
                if (key == "controlCharCount")
                {
                    if (!(val is double)) return false;
                    ctrlCount = (double)val;
                    hasCtrl = true;
                }
                else if (key == "controlCharLines")
                {
                    if (val != null && !(val is IList)) return false;
                }
                else if (key == "invalidUtf8Count" || key == "replacementCount" || key == "strayBomCount" ||
                    key == "loneSurrogateCount" || key == "c1Count" || key == "nulCount")
                {
                    if (val != null && (!(val is double) || (double)val != 0)) return false;
                }
                else if (key == "invalidUtf8Lines" || key == "replacementLines" || key == "strayBomLines" ||
                    key == "loneSurrogateLines" || key == "c1Lines" || key == "nulLines")
                {
                    if (val != null && (!(val is IList) || ((IList)val).Count != 0)) return false;
                }
                else if (key == "oddUtf16Bytes")
                {
                    if (val != null && (!(val is bool) || (bool)val)) return false;
                }
                else
                {
                    return false;
                }
            }
            return hasCtrl && ctrlCount > 0;
        }

        // Each call below returns null when it did not call FileDO, and Ok = false when the answer needs the script.

        public static FastRun ReadText(Hashtable cli, string cwd, string path, bool preserveEol, bool normalizeEol, bool strict)
        {
            const string op = "read-text";
            Stopwatch sw = Stopwatch.StartNew();
            if (!CanRun(cli, op) || !Has(cli, op, "--only")) return null;
            if ((preserveEol && !Has(cli, op, "--keep-eol")) || (strict && !Has(cli, op, "--encoding"))) return null;
            string full;
            long length;
            try
            {
                full = Full(cwd, path);
                FileInfo fi = new FileInfo(full);
                if (!fi.Exists) return null;
                length = fi.Length;
            }
            catch (Exception) { return null; }
            List<string> args = new List<string>(new string[] { op, full, "--only", "text" });
            if (preserveEol) args.Add("--keep-eol");
            if (strict) { args.Add("--encoding"); args.Add("utf-8"); }
            if (length > 1048576) { args.Add("--max-bytes"); args.Add((length + 4096).ToString(CultureInfo.InvariantCulture)); }
            Finish(args, cli, op);
            FastRun run = Run((string)cli["Exe"], args.ToArray(), null);

            Dictionary<string, object> answer = CleanAnswer(run);
            if (answer == null) return run;
            Dictionary<string, object> data = Get(answer, "data") as Dictionary<string, object>;
            string text = data == null ? null : Get(data, "text") as string;
            if (text == null) return run;
            if (preserveEol)
            {
                Dictionary<string, object> enc = Get(data, "encoding") as Dictionary<string, object>;
                string name = enc == null ? null : Get(enc, "name") as string;
                if (Equals(Get(data, "hasBroken"), true) && !IsControlCharsOnly(data, name)) return run;
                if (!string.IsNullOrEmpty(name) && !string.Equals(name, "utf-8", StringComparison.OrdinalIgnoreCase) &&
                    !string.Equals(name, "ascii", StringComparison.OrdinalIgnoreCase)) return run;
            }
            else if (normalizeEol)
            {
                string trail = Get(data, "trailingNewline") as string;
                if (!string.IsNullOrEmpty(trail) && !string.Equals(trail, "none", StringComparison.OrdinalIgnoreCase)) text += "\n";
            }
            run.Text = text;
            run.Ok = true;
            WriteStat(preserveEol ? "read-text-exact" : "read-text-raw", op, "filedo", sw.Elapsed.TotalMilliseconds, 0, "", null);
            return run;
        }

        // Several small files in one call (CANONR-1293): Answers holds the text of each, or false for a file that is
        // not there. Any other failed part - a folder, a locked or a binary file - leaves Ok false.
        public static FastRun ReadTexts(Hashtable cli, string[] paths)
        {
            const string op = "read-text";
            const int notFound = 11;
            Stopwatch sw = Stopwatch.StartNew();
            if (paths.Length < 2 || !CanRun(cli, op) || !Has(cli, op, "--only")) return null;
            try
            {
                long total = 0;
                foreach (string path in paths)
                {
                    if (!Exact(path)) return null;
                    FileInfo fi = new FileInfo(path);
                    if (fi.Exists) total += fi.Length;
                }
                if (total > 1048576) return null;
            }
            catch (Exception) { return null; }
            List<string> args = new List<string>(paths.Length + 5);
            args.Add(op);
            args.AddRange(paths);
            args.Add("--only");
            args.Add("text");
            Finish(args, cli, op);
            FastRun run = Run((string)cli["Exe"], args.ToArray(), null);

            Dictionary<string, object> answer = run.ExitCode == 0 || run.ExitCode == notFound ? Answer(run) : null;
            Dictionary<string, object> data = answer == null ? null : Get(answer, "data") as Dictionary<string, object>;
            List<object> parts = data == null ? null : Get(data, "parts") as List<object>;
            if (parts == null || parts.Count != paths.Length) return run;
            object[] answers = new object[paths.Length];
            for (int i = 0; i < answers.Length; i++)
            {
                Dictionary<string, object> part = parts[i] as Dictionary<string, object>;
                if (part == null) return run;
                string text = Get(part, "text") as string;
                if (text != null && Get(part, "error") == null) { answers[i] = text; continue; }
                object code = Get(part, "exitCode");
                if (!(code is double) || (double)code != notFound || File.Exists(paths[i]) || Directory.Exists(paths[i])) return run;
                answers[i] = false;
            }
            run.Answers = answers;
            run.Ok = true;
            WriteStat("read-text-set", op, "filedo", sw.Elapsed.TotalMilliseconds, 0, "", null);
            return run;
        }

        // Whether full paths exist, by the rules of ConvertFrom-SzaFileDoExistsEntry (CANONR-1195). A step name
        // writes the statistics row; the caller of a set writes its own.
        public static FastRun Exists(Hashtable cli, string[] paths, string pathType, bool resolve, string step)
        {
            const string op = "exists";
            Stopwatch sw = Stopwatch.StartNew();
            if (!CanRun(cli, op) || (resolve && !Has(cli, op, "--resolve"))) return null;
            List<string> args = new List<string>(paths.Length + 4);
            args.Add(op);
            args.AddRange(paths);
            if (resolve) args.Add("--resolve");
            Finish(args, cli, op);
            FastRun run = Run((string)cli["Exe"], args.ToArray(), null);

            Dictionary<string, object> answer = CleanAnswer(run);
            if (answer == null) return run;
            Dictionary<string, object> data = Get(answer, "data") as Dictionary<string, object>;
            List<object> entries = data == null ? null : Get(data, "paths") as List<object>;
            // Entries are matched by position, so an answer of another length is not used at all.
            if (entries == null || entries.Count != paths.Length) return run;
            object[] answers = new object[paths.Length];
            bool known = true;
            for (int i = 0; i < answers.Length; i++)
            {
                answers[i] = ExistsAnswer(entries[i] as Dictionary<string, object>, pathType);
                if (answers[i] == null) known = false;
            }
            run.Answers = answers;
            run.Ok = known;
            if (known && step != null) WriteStat(step, op, "filedo", sw.Elapsed.TotalMilliseconds, 0, "", null);
            return run;
        }

        // Test-SzaFileDoPath from the caller's own value to its answer: Resolve-SzaFileDoExistsTarget or
        // Resolve-SzaFileDoDotNetTarget, the resident-server count, the call and its row. pathIntrinsics is
        // SessionState.Path, reached by reflection because this file is built without PowerShell's assembly.
        public static FastRun TestPath(Hashtable cli, object pathIntrinsics, object path, string pathType, bool resolve, bool dotNet, int count, int mcpAfter)
        {
            int after = McpThreshold(mcpAfter);
            if (after > 0 && count >= after) return null;
            string text = path as string;
            if (string.IsNullOrWhiteSpace(text)) return null;
            string full;
            try
            {
                if (dotNet)
                {
                    char end = text[text.Length - 1];
                    if ((end == '\\' || end == '/') && string.Equals(pathType, "Leaf", StringComparison.OrdinalIgnoreCase)) return null;
                    full = Path.GetFullPath(text);
                }
                else
                {
                    object[] args = new object[] { text, null, null };
                    foreach (MethodInfo m in pathIntrinsics.GetType().GetMethods())
                    {
                        if (m.Name != "GetUnresolvedProviderPathFromPSPath" || m.GetParameters().Length != 3) continue;
                        full = m.Invoke(pathIntrinsics, args) as string;
                        if (args[1] == null || (string)args[1].GetType().GetProperty("Name").GetValue(args[1], null) != "FileSystem") return null;
                        return Exact(full) ? Exists(cli, new string[] { full }, pathType, resolve, "exists") : null;
                    }
                    return null;
                }
            }
            catch (Exception) { return null; }
            return Exact(full) ? Exists(cli, new string[] { full }, pathType, resolve, "exists") : null;
        }

        // Whether a command line hands the path over unchanged; the script leaves the others to Test-Path.
        static bool Exact(string full)
        {
            return !string.IsNullOrWhiteSpace(full) && full == full.Trim() && full.IndexOfAny(new char[] { '\r', '\n', '"' }) < 0 &&
                !(full[full.Length - 1] == '\\' && full.IndexOf(' ') >= 0);
        }

        static object ExistsAnswer(Dictionary<string, object> entry, string pathType)
        {
            object exists = entry == null ? null : Get(entry, "exists");
            if (!(exists is bool)) return null;
            if (!(bool)exists) return false;
            if (string.Equals(pathType, "Any", StringComparison.OrdinalIgnoreCase)) return true;
            string kind = (Get(entry, "kind") as string ?? "").ToLowerInvariant();
            bool leaf = string.Equals(pathType, "Leaf", StringComparison.OrdinalIgnoreCase);
            if (kind == "file") return leaf;
            if (kind == "folder" || kind == "dir" || kind == "directory") return !leaf;
            return null;
        }

        // UTF-8 without a mark only.
        public static FastRun WriteText(Hashtable cli, string cwd, string path, string content, bool replace, bool append)
        {
            const string op = "write-text";
            Stopwatch sw = Stopwatch.StartNew();
            if (!CanRun(cli, op)) return null;
            string full;
            try { full = Full(cwd, path); }
            catch (Exception) { return null; }
            List<string> args = new List<string>(new string[] { op, full, "--stdin" });
            if (replace) args.Add("--replace");
            if (append) args.Add("--append");
            Finish(args, cli, op);
            FastRun run = Run((string)cli["Exe"], args.ToArray(), content);
            if (CleanAnswer(run) == null) return run;
            run.Ok = true;
            WriteStat(op, op, "filedo", sw.Elapsed.TotalMilliseconds, 0, "", null);
            return run;
        }

        public static FastRun MoveReplace(Hashtable cli, string cwd, string source, string destination)
        {
            const string op = "move";
            Stopwatch sw = Stopwatch.StartNew();
            if (!CanRun(cli, op) || !Has(cli, op, "--permanent")) return null;
            string src, dst;
            try
            {
                src = Full(cwd, source);
                dst = Full(cwd, destination);
                string parent = Path.GetDirectoryName(dst);
                if (Directory.Exists(dst) || !File.Exists(src) || (!string.IsNullOrEmpty(parent) && !Directory.Exists(parent))) return null;
            }
            catch (Exception) { return null; }
            List<string> args = new List<string>(new string[] { op, src, dst, "--replace", "--permanent", "--yes" });
            if (Has(cli, op, "--no-undo")) args.Add("--no-undo");
            Finish(args, cli, op);
            FastRun run = Run((string)cli["Exe"], args.ToArray(), null);
            if (CleanAnswer(run) == null || File.Exists(src)) return run;
            run.Ok = true;
            WriteStat("move-replace", op, "filedo", sw.Elapsed.TotalMilliseconds, 0, "", null);
            return run;
        }

        // Read-SzaFileDoTailText's clean answer (CANONR-1304): the text from start bytes to the end of the file.
        public static FastRun ReadTail(Hashtable cli, string full, long start, long length)
        {
            const string op = "read-text";
            Stopwatch sw = Stopwatch.StartNew();
            if (!CanRun(cli, op) || !Has(cli, op, "--offset") || !Exact(full)) return null;
            long cap = Math.Max(0L, length - start) + (4L << 20);
            List<string> args = new List<string>(new string[] { op, full, "--offset", start.ToString(CultureInfo.InvariantCulture),
                "--max-bytes", cap.ToString(CultureInfo.InvariantCulture) });
            Finish(args, cli, op);
            FastRun run = Run((string)cli["Exe"], args.ToArray(), null);

            Dictionary<string, object> answer = CleanAnswer(run);
            Dictionary<string, object> data = answer == null ? null : Get(answer, "data") as Dictionary<string, object>;
            string text = data == null ? null : Get(data, "text") as string;
            if (text == null || Equals(Get(data, "truncated"), true)) return run;
            Dictionary<string, object> enc = Get(data, "encoding") as Dictionary<string, object>;
            string name = enc == null ? null : Get(enc, "name") as string;
            if (Equals(Get(data, "hasBroken"), true) && !IsControlCharsOnly(data, name)) return run;
            if (!string.IsNullOrEmpty(name) && !string.Equals(name, "utf-8", StringComparison.OrdinalIgnoreCase) &&
                !string.Equals(name, "ascii", StringComparison.OrdinalIgnoreCase)) return run;
            run.Text = text;
            run.Ok = true;
            WriteStat("read-text-offset", op, "filedo", sw.Elapsed.TotalMilliseconds, 0, "", null);
            return run;
        }

        // Get-SzaFileDoChildDirectories' clean answer (CANONR-1304): Answers holds the full paths. Only a build that
        // walks without the service (--exclude-hidden and --links) is asked here.
        public static FastRun ChildDirectories(Hashtable cli, string full, bool includeHidden)
        {
            const string op = "list";
            Stopwatch sw = Stopwatch.StartNew();
            if (Env("FILEDO_CLI_NO_SERVICE") == "1" || !CanRun(cli, op) || !Has(cli, op, "--exclude-hidden") ||
                !Has(cli, op, "--links") || !Exact(full) || !Directory.Exists(full)) return null;
            List<string> args = new List<string>(new string[] { op, full, "--depth", "1", "--type", "dir", "--links" });
            if (!includeHidden) args.Add("--exclude-hidden");
            Finish(args, cli, op);
            FastRun run = Run((string)cli["Exe"], args.ToArray(), null);

            Dictionary<string, object> answer = CleanAnswer(run);
            Dictionary<string, object> data = answer == null ? null : Get(answer, "data") as Dictionary<string, object>;
            Dictionary<string, object> numbers = answer == null ? null : Get(answer, "numbers") as Dictionary<string, object>;
            List<object> entries = data == null ? null : Get(data, "entries") as List<object>;
            if (entries == null || numbers == null || Equals(Get(data, "truncated"), true) || Equals(Get(data, "incomplete"), true)) return run;
            object unreadable = Get(numbers, "unreadableEntries");
            if (unreadable is double && (double)unreadable != 0) return run;
            List<object> found = new List<object>(entries.Count);
            foreach (object item in entries)
            {
                Dictionary<string, object> entry = item as Dictionary<string, object>;
                string path = entry == null ? null : Get(entry, "path") as string;
                if (!string.IsNullOrEmpty(path)) found.Add(Path.GetFullPath(Path.Combine(full, path)));
            }
            run.Answers = found.ToArray();
            run.Ok = true;
            WriteStat("list-dirs", op, "filedo", sw.Elapsed.TotalMilliseconds, 0, "", null);
            return run;
        }

        static object Get(Dictionary<string, object> map, string name)
        {
            object v;
            return map.TryGetValue(name, out v) ? v : null;
        }
    }

    // A small JSON reader: neither runtime has one that both PowerShell editions can load without a package.
    // Objects are dictionaries, arrays lists, numbers doubles. Anything malformed is a FormatException.
    sealed class Json
    {
        readonly string s;
        int i;

        public Json(string text) { s = text; }

        public object Read()
        {
            object v = Value(0);
            Skip();
            if (i != s.Length) throw new FormatException();
            return v;
        }

        void Skip() { while (i < s.Length && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n')) i++; }

        char Next()
        {
            Skip();
            if (i >= s.Length) throw new FormatException();
            return s[i];
        }

        void Expect(char c) { if (Next() != c) throw new FormatException(); i++; }

        object Word(string word, object value)
        {
            if (string.CompareOrdinal(s, i, word, 0, word.Length) != 0) throw new FormatException();
            i += word.Length;
            return value;
        }

        object Value(int depth)
        {
            if (depth > 100) throw new FormatException();
            char c = Next();
            if (c == '"') return Text();
            if (c == 't') return Word("true", true);
            if (c == 'f') return Word("false", false);
            if (c == 'n') return Word("null", null);
            if (c == '{')
            {
                Dictionary<string, object> map = new Dictionary<string, object>(StringComparer.OrdinalIgnoreCase);
                i++;
                if (Next() == '}') { i++; return map; }
                while (true)
                {
                    if (Next() != '"') throw new FormatException();
                    string name = Text();
                    Expect(':');
                    map[name] = Value(depth + 1);
                    if (Next() == ',') { i++; continue; }
                    Expect('}');
                    return map;
                }
            }
            if (c == '[')
            {
                List<object> list = new List<object>();
                i++;
                if (Next() == ']') { i++; return list; }
                while (true)
                {
                    list.Add(Value(depth + 1));
                    if (Next() == ',') { i++; continue; }
                    Expect(']');
                    return list;
                }
            }
            int start = i;
            while (i < s.Length && "+-.0123456789eE".IndexOf(s[i]) >= 0) i++;
            double n;
            if (!double.TryParse(s.Substring(start, i - start), NumberStyles.Float, CultureInfo.InvariantCulture, out n)) throw new FormatException();
            return n;
        }

        string Text()
        {
            i++;
            StringBuilder sb = null;
            int start = i;
            while (true)
            {
                int stop = s.IndexOfAny(Stops, i);
                if (stop < 0) throw new FormatException();
                if (s[stop] == '"')
                {
                    i = stop + 1;
                    if (sb == null) return s.Substring(start, stop - start);
                    return sb.Append(s, start, stop - start).ToString();
                }
                if (sb == null) sb = new StringBuilder(s.Length - start);
                sb.Append(s, start, stop - start);
                if (stop + 1 >= s.Length) throw new FormatException();
                char c = s[stop + 1];
                i = stop + 2;
                switch (c)
                {
                    case '"': case '\\': case '/': sb.Append(c); break;
                    case 'b': sb.Append('\b'); break;
                    case 'f': sb.Append('\f'); break;
                    case 'n': sb.Append('\n'); break;
                    case 'r': sb.Append('\r'); break;
                    case 't': sb.Append('\t'); break;
                    case 'u':
                        ushort u;
                        if (i + 4 > s.Length || !ushort.TryParse(s.Substring(i, 4), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out u)) throw new FormatException();
                        sb.Append((char)u);
                        i += 4;
                        break;
                    default: throw new FormatException();
                }
                start = i;
            }
        }

        static readonly char[] Stops = new char[] { '"', '\\' };
    }
}
