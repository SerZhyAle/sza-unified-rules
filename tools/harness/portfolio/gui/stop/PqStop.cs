// PQ Stop: the emergency window over the pq workers.
//
// It exists for the moment the machine is out of memory and PQShell no longer answers, so it depends on nothing
// that needs memory at that moment: .NET Framework WinForms (in Windows), no pwsh, no filedo, no child process.
// It writes the same STOP and PAUSE files `pq stop` writes (TASK-FLOW rule 47) and terminates processes itself.
// C# 5 only: built by the csc.exe that ships with Windows (build.ps1).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace PqStop
{
    static class Native
    {
        public const uint QueryLimited = 0x1000;
        public const uint Terminate = 0x0001;

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        public struct ProcessEntry32
        {
            public uint dwSize;
            public uint cntUsage;
            public uint th32ProcessID;
            public IntPtr th32DefaultHeapID;
            public uint th32ModuleID;
            public uint cntThreads;
            public uint th32ParentProcessID;
            public int pcPriClassBase;
            public uint dwFlags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
            public string szExeFile;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct MemoryCounters
        {
            public uint cb;
            public uint PageFaultCount;
            public UIntPtr PeakWorkingSetSize;
            public UIntPtr WorkingSetSize;
            public UIntPtr QuotaPeakPagedPoolUsage;
            public UIntPtr QuotaPagedPoolUsage;
            public UIntPtr QuotaPeakNonPagedPoolUsage;
            public UIntPtr QuotaNonPagedPoolUsage;
            public UIntPtr PagefileUsage;
            public UIntPtr PeakPagefileUsage;
            public UIntPtr PrivateUsage;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct MemoryStatus
        {
            public uint dwLength;
            public uint dwMemoryLoad;
            public ulong ullTotalPhys;
            public ulong ullAvailPhys;
            public ulong ullTotalPageFile;
            public ulong ullAvailPageFile;
            public ulong ullTotalVirtual;
            public ulong ullAvailVirtual;
            public ulong ullAvailExtendedVirtual;
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint processId);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32FirstW")]
        public static extern bool Process32First(IntPtr snapshot, ref ProcessEntry32 entry);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32NextW")]
        public static extern bool Process32Next(IntPtr snapshot, ref ProcessEntry32 entry);
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr OpenProcess(uint access, bool inherit, uint processId);
        [DllImport("kernel32.dll")]
        public static extern bool CloseHandle(IntPtr handle);
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool TerminateProcess(IntPtr process, uint exitCode);
        [DllImport("kernel32.dll")]
        public static extern bool GetProcessTimes(IntPtr process, out long creation, out long exit, out long kernel, out long user);
        [DllImport("psapi.dll")]
        public static extern bool GetProcessMemoryInfo(IntPtr process, ref MemoryCounters counters, uint size);
        [DllImport("kernel32.dll")]
        public static extern bool GlobalMemoryStatusEx(ref MemoryStatus status);
        [DllImport("kernel32.dll")]
        public static extern IntPtr GetCurrentProcess();
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool SetProcessWorkingSetSizeEx(IntPtr process, IntPtr min, IntPtr max, uint flags);
        [DllImport("user32.dll")]
        public static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);
        [DllImport("user32.dll")]
        public static extern bool SetForegroundWindow(IntPtr window);
        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();
    }

    sealed class Proc
    {
        public int Pid;
        public int ParentPid;
        public string Name;
        public long Created;     // FILETIME UTC; 0 when the process cannot be opened
        public long PrivateBytes;
    }

    static class Processes
    {
        public static Dictionary<int, Proc> Snapshot()
        {
            var map = new Dictionary<int, Proc>();
            IntPtr snap = Native.CreateToolhelp32Snapshot(0x2, 0);
            if (snap == new IntPtr(-1)) return map;
            try
            {
                var entry = new Native.ProcessEntry32();
                entry.dwSize = (uint)Marshal.SizeOf(typeof(Native.ProcessEntry32));
                bool more = Native.Process32First(snap, ref entry);
                while (more)
                {
                    var p = new Proc();
                    p.Pid = (int)entry.th32ProcessID;
                    p.ParentPid = (int)entry.th32ParentProcessID;
                    p.Name = entry.szExeFile;
                    Fill(p);
                    map[p.Pid] = p;
                    more = Native.Process32Next(snap, ref entry);
                }
            }
            finally { Native.CloseHandle(snap); }
            return map;
        }

        static void Fill(Proc p)
        {
            IntPtr h = Native.OpenProcess(Native.QueryLimited, false, (uint)p.Pid);
            if (h == IntPtr.Zero) return;
            try
            {
                long created, exit, kernel, user;
                if (Native.GetProcessTimes(h, out created, out exit, out kernel, out user)) p.Created = created;
                var c = new Native.MemoryCounters();
                c.cb = (uint)Marshal.SizeOf(typeof(Native.MemoryCounters));
                if (Native.GetProcessMemoryInfo(h, ref c, c.cb)) p.PrivateBytes = (long)c.PrivateUsage.ToUInt64();
            }
            finally { Native.CloseHandle(h); }
        }

        // The descendants of a process. A child older than its parent only inherited a reused pid.
        public static List<Proc> Descendants(Dictionary<int, Proc> map, Proc root)
        {
            var found = new List<Proc>();
            var seen = new HashSet<int>();
            seen.Add(root.Pid);
            var queue = new Queue<Proc>();
            queue.Enqueue(root);
            while (queue.Count > 0)
            {
                Proc parent = queue.Dequeue();
                foreach (Proc p in map.Values)
                {
                    if (p.ParentPid != parent.Pid || p.Created == 0 || p.Created < parent.Created) continue;
                    if (!seen.Add(p.Pid)) continue;
                    found.Add(p);
                    queue.Enqueue(p);
                }
            }
            return found;
        }

        // Terminates the process only while it is still the one the snapshot saw.
        public static bool Kill(Proc p)
        {
            if (p.Pid <= 4 || p.Pid == Process.GetCurrentProcess().Id || p.Created == 0) return false;
            IntPtr h = Native.OpenProcess(Native.Terminate | Native.QueryLimited, false, (uint)p.Pid);
            if (h == IntPtr.Zero) return false;
            try
            {
                long created, exit, kernel, user;
                if (!Native.GetProcessTimes(h, out created, out exit, out kernel, out user) || created != p.Created) return false;
                return Native.TerminateProcess(h, 1);
            }
            finally { Native.CloseHandle(h); }
        }
    }

    sealed class Worker
    {
        public int Slot;
        public Proc Process;
        public string Repository;
        public string Ticket;
        public string Agent;
        public string Model;
        public string Since;
        public List<Proc> Children;

        public long TreeBytes
        {
            get
            {
                long sum = Process.PrivateBytes;
                foreach (Proc p in Children) sum += p.PrivateBytes;
                return sum;
            }
        }
    }

    static class Portfolio
    {
        static readonly Regex WorkerFile = new Regex(@"^worker-(\d+)\.json$", RegexOptions.IgnoreCase);

        public static string Root
        {
            get
            {
                string env = Environment.GetEnvironmentVariable("SZA_PORTFOLIO_ROOT");
                if (!string.IsNullOrEmpty(env)) return env;
                return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".sza", "portfolio");
            }
        }

        public static bool Paused { get { return File.Exists(Path.Combine(Root, "PAUSE")); } }

        public static List<Worker> Workers(Dictionary<int, Proc> map)
        {
            var list = new List<Worker>();
            string run = Path.Combine(Root, "run");
            if (!Directory.Exists(run)) return list;
            var json = new JavaScriptSerializer();
            foreach (string file in Directory.GetFiles(run, "worker-*.json"))
            {
                Match m = WorkerFile.Match(Path.GetFileName(file));
                if (!m.Success) continue;
                try
                {
                    var state = json.Deserialize<Dictionary<string, object>>(ReadShared(file));
                    int pid = Convert.ToInt32(state["pid"], CultureInfo.InvariantCulture);
                    Proc proc;
                    if (!map.TryGetValue(pid, out proc) || !SameStart(proc, Text(state, "startedAt"))) continue;
                    var w = new Worker();
                    w.Slot = int.Parse(m.Groups[1].Value, CultureInfo.InvariantCulture);
                    w.Process = proc;
                    w.Repository = Text(state, "repository");
                    w.Ticket = Text(state, "ticket");
                    w.Agent = Text(state, "agent");
                    w.Model = Text(state, "model");
                    w.Since = Text(state, "since");
                    w.Children = Processes.Descendants(map, proc);
                    list.Add(w);
                }
                catch (Exception ex) { Log("unreadable " + file + ": " + ex.Message); }
            }
            list.Sort(delegate(Worker a, Worker b) { return a.Slot.CompareTo(b.Slot); });
            return list;
        }

        static bool SameStart(Proc p, string startedAt)
        {
            DateTimeOffset at;
            if (p.Created == 0 || !DateTimeOffset.TryParse(startedAt, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out at)) return false;
            return Math.Abs((DateTime.FromFileTimeUtc(p.Created) - at.UtcDateTime).TotalSeconds) < 2;
        }

        static string Text(Dictionary<string, object> map, string key)
        {
            object value;
            return map.TryGetValue(key, out value) && value != null ? Convert.ToString(value, CultureInfo.InvariantCulture) : "";
        }

        static string ReadShared(string path)
        {
            using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (var reader = new StreamReader(stream, Encoding.UTF8))
                return reader.ReadToEnd();
        }

        static string Now() { return DateTime.UtcNow.ToString("yyyy-MM-ddTHH:mm:ss.fff'Z'", CultureInfo.InvariantCulture); }

        static void WriteAtomic(string path, string text, bool bom)
        {
            string tmp = path + "." + Process.GetCurrentProcess().Id + ".tmp";
            File.WriteAllText(tmp, text, new UTF8Encoding(bom));
            if (File.Exists(path)) File.Replace(tmp, path, null);
            else File.Move(tmp, path);
        }

        static void WriteStop(string fileName)
        {
            Directory.CreateDirectory(Root);
            WriteAtomic(Path.Combine(Root, fileName),
                "{\"level\":\"kill\",\"by\":\"cli\",\"at\":\"" + Now() + "\",\"reason\":\"owner\"}", true);
        }

        public static void SetPaused(bool paused)
        {
            string path = Path.Combine(Root, "PAUSE");
            if (paused)
            {
                Directory.CreateDirectory(Root);
                WriteAtomic(path, "{\"by\":\"cli\",\"at\":\"" + Now() + "\"}", false);
            }
            else if (File.Exists(path)) File.Delete(path);
            Log(paused ? "pause" : "resume");
        }

        // Stop: the work in flight dies now, the worker itself stays to release its lease and locks and then leaves.
        // Force: the worker process dies too; what it held is cleared by the next pq start.
        public static string StopWorker(int slot, bool force)
        {
            Dictionary<int, Proc> map = Processes.Snapshot();
            Worker w = Workers(map).Find(delegate(Worker x) { return x.Slot == slot; });
            if (w == null) return "worker " + slot + " is not running";

            string file = "STOP-worker__" + slot.ToString(CultureInfo.InvariantCulture);
            string warning = "";
            // A full disk must not keep the processes alive.
            try { WriteStop(file); }
            catch (Exception ex) { warning = "; stop file not written: " + ex.Message; }

            int killed = 0, failed = 0;
            if (force) Count(Processes.Kill(w.Process), ref killed, ref failed);
            foreach (Proc p in w.Children) Count(Processes.Kill(p), ref killed, ref failed);
            // A second look catches what was started between the snapshot and the kill.
            Dictionary<int, Proc> after = Processes.Snapshot();
            var dead = new List<Proc>(w.Children);
            if (force) dead.Add(w.Process);
            foreach (Proc parent in dead)
                foreach (Proc p in Processes.Descendants(after, parent))
                    if (!w.Children.Exists(delegate(Proc c) { return c.Pid == p.Pid; })) Count(Processes.Kill(p), ref killed, ref failed);

            string result = string.Format(CultureInfo.InvariantCulture, "worker {0}: {1} processes ended, {2} refused{3}",
                slot, killed, failed, warning);
            Log((force ? "force kill, " : "stop, ") + result);
            return result;
        }

        static void Count(bool ok, ref int killed, ref int failed) { if (ok) killed++; else failed++; }

        public static void Log(string line)
        {
            try { File.AppendAllText(Path.Combine(Root, "pqstop.log"), Now() + " " + line + Environment.NewLine); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    sealed class Group
    {
        public string Name;
        public long Bytes;
        public List<Proc> Members = new List<Proc>();
    }

    static class Heavy
    {
        static readonly HashSet<string> Protected = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "system", "registry", "smss.exe", "csrss.exe", "wininit.exe", "winlogon.exe", "services.exe", "lsass.exe",
            "svchost.exe", "dwm.exe", "explorer.exe", "fontdrvhost.exe", "msmpeng.exe", "memory compression", "pqstop.exe"
        };

        public static List<Group> Top(Dictionary<int, Proc> map, int count)
        {
            var groups = new Dictionary<string, Group>(StringComparer.OrdinalIgnoreCase);
            foreach (Proc p in map.Values)
            {
                if (p.PrivateBytes == 0 || Protected.Contains(p.Name)) continue;
                Group g;
                if (!groups.TryGetValue(p.Name, out g)) { g = new Group(); g.Name = p.Name; groups.Add(p.Name, g); }
                g.Bytes += p.PrivateBytes;
                g.Members.Add(p);
            }
            var list = new List<Group>(groups.Values);
            list.Sort(delegate(Group a, Group b) { return b.Bytes.CompareTo(a.Bytes); });
            if (list.Count > count) list.RemoveRange(count, list.Count - count);
            return list;
        }
    }

    // A destructive button that asks by itself: the second click within four seconds, on the same target, acts.
    // No dialog opens, because a new window is the last thing a starved machine draws quickly.
    sealed class TwiceButton : Button
    {
        readonly string _caption;
        readonly System.Windows.Forms.Timer _disarm = new System.Windows.Forms.Timer();
        string _armed;

        public Func<string> Target;
        public Action<string> Act;

        public TwiceButton(string caption)
        {
            _caption = caption;
            Text = caption;
            AutoSize = true;
            Padding = new Padding(10, 4, 10, 4);
            _disarm.Interval = 4000;
            _disarm.Tick += delegate { Disarm(); };
        }

        void Disarm()
        {
            _disarm.Stop();
            _armed = null;
            Text = _caption;
            ForeColor = SystemColors.ControlText;
        }

        protected override void OnClick(EventArgs e)
        {
            base.OnClick(e);
            string target = Target();
            if (target == null) return;
            if (_armed == target)
            {
                Disarm();
                Act(target);
                return;
            }
            _armed = target;
            Text = "Click again: " + _caption;
            ForeColor = Color.Firebrick;
            _disarm.Stop();
            _disarm.Start();
        }
    }

    sealed class StopForm : Form
    {
        const int WmHotkey = 0x0312;

        readonly Label _memory = new Label();
        readonly Label _status = new Label();
        readonly ListView _workers;
        readonly ListView _programs;
        readonly Button _pause = new Button();
        readonly System.Windows.Forms.Timer _refresh = new System.Windows.Forms.Timer();
        readonly NotifyIcon _tray = new NotifyIcon();
        List<Group> _groups = new List<Group>();
        bool _exit;
        bool _startHidden;

        public StopForm(bool startHidden)
        {
            _startHidden = startHidden;
            Text = "PQ Stop";
            Icon = SystemIcons.Shield;
            Font = SystemFonts.MessageBoxFont;
            AutoScaleDimensions = new SizeF(96F, 96F);
            AutoScaleMode = AutoScaleMode.Dpi;
            ClientSize = new Size(820, 520);
            MinimumSize = new Size(640, 420);
            StartPosition = FormStartPosition.CenterScreen;
            TopMost = true;

            _workers = NewList(new string[] { "Worker", "Project", "Ticket", "Agent", "Running", "Memory", "Processes" },
                new int[] { 60, 120, 130, 130, 70, 90, 80 });
            _programs = NewList(new string[] { "Program", "Copies", "Memory" }, new int[] { 320, 80, 110 });

            var stop = new TwiceButton("Stop worker");
            stop.Target = delegate { return Selected(_workers); };
            stop.Act = delegate(string slot) { Report(Portfolio.StopWorker(int.Parse(slot, CultureInfo.InvariantCulture), false)); };
            var force = new TwiceButton("Force kill worker");
            force.Target = stop.Target;
            force.Act = delegate(string slot) { Report(Portfolio.StopWorker(int.Parse(slot, CultureInfo.InvariantCulture), true)); };
            var stopAll = new TwiceButton("Stop all workers");
            stopAll.Target = delegate { return "all"; };
            stopAll.Act = delegate
            {
                Portfolio.SetPaused(true);
                var results = new List<string>();
                foreach (Worker w in Portfolio.Workers(Processes.Snapshot())) results.Add(Portfolio.StopWorker(w.Slot, false));
                Report(results.Count == 0 ? "no worker is running; new passes are paused" : string.Join("; ", results.ToArray()));
            };
            _pause.AutoSize = true;
            _pause.Padding = new Padding(10, 4, 10, 4);
            _pause.Click += delegate
            {
                bool to = !Portfolio.Paused;
                Portfolio.SetPaused(to);
                Report(to ? "paused: no worker starts a new pass" : "resumed");
            };

            var kill = new TwiceButton("Kill program");
            kill.Target = delegate { return Selected(_programs); };
            kill.Act = delegate(string name)
            {
                Group g = _groups.Find(delegate(Group x) { return x.Name == name; });
                if (g == null) return;
                int done = 0;
                foreach (Proc p in g.Members) if (Processes.Kill(p)) done++;
                string result = string.Format("{0}: {1} of {2} ended", name, done, g.Members.Count);
                Portfolio.Log(result);
                Report(result);
            };

            _memory.AutoSize = true;
            _memory.Font = new Font(Font.FontFamily, Font.Size * 1.3f, FontStyle.Bold);
            _status.AutoSize = true;

            var root = new TableLayoutPanel();
            root.Dock = DockStyle.Fill;
            root.Padding = new Padding(8);
            root.ColumnCount = 1;
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.Controls.Add(_memory, 0, 0);
            root.Controls.Add(_workers, 0, 1);
            root.Controls.Add(Row(stop, force, stopAll, _pause), 0, 2);
            root.Controls.Add(_programs, 0, 3);
            root.Controls.Add(Row(kill), 0, 4);
            root.Controls.Add(_status, 0, 5);
            Controls.Add(root);

            var menu = new ContextMenuStrip();
            menu.Items.Add("Open", null, delegate { Reveal(); });
            menu.Items.Add("Exit", null, delegate { _exit = true; Close(); });
            _tray.Icon = Icon;
            _tray.Text = "PQ Stop (Ctrl+Alt+K)";
            _tray.ContextMenuStrip = menu;
            _tray.MouseClick += delegate(object s, MouseEventArgs e) { if (e.Button == MouseButtons.Left) Reveal(); };
            _tray.Visible = true;

            _refresh.Interval = 2000;
            _refresh.Tick += delegate { Reload(); };
            VisibleChanged += delegate
            {
                if (Visible) { Reload(); _refresh.Start(); }
                else _refresh.Stop();
            };

            IntPtr handle = Handle;
            if (!Native.RegisterHotKey(handle, 1, 0x1 | 0x2, (uint)Keys.K))
            {
                _status.Text = "Ctrl+Alt+K is taken by another program; open PQ Stop from the tray.";
                Portfolio.Log("hotkey Ctrl+Alt+K refused");
            }
        }

        protected override void SetVisibleCore(bool value)
        {
            if (_startHidden) { _startHidden = false; value = false; }
            base.SetVisibleCore(value);
        }

        public void Reveal()
        {
            Show();
            WindowState = FormWindowState.Normal;
            Activate();
            Native.SetForegroundWindow(Handle);
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == WmHotkey) Reveal();
            base.WndProc(ref m);
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            // Closing hides: the process stays in memory so the window opens at once next time.
            if (!_exit && e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; Hide(); }
            else _tray.Visible = false;
            base.OnFormClosing(e);
        }

        static ListView NewList(string[] columns, int[] widths)
        {
            var list = new ListView();
            list.Dock = DockStyle.Fill;
            list.View = View.Details;
            list.FullRowSelect = true;
            list.MultiSelect = false;
            list.HideSelection = false;
            for (int i = 0; i < columns.Length; i++) list.Columns.Add(columns[i], widths[i]);
            return list;
        }

        protected override void ScaleControl(SizeF factor, BoundsSpecified specified)
        {
            base.ScaleControl(factor, specified);
            if (factor.Width == 1F) return;
            foreach (ListView list in new ListView[] { _workers, _programs })
                if (list != null)
                    foreach (ColumnHeader c in list.Columns) c.Width = (int)(c.Width * factor.Width);
        }

        static FlowLayoutPanel Row(params Control[] controls)
        {
            var row = new FlowLayoutPanel();
            row.AutoSize = true;
            row.Dock = DockStyle.Fill;
            row.Controls.AddRange(controls);
            return row;
        }

        static string Selected(ListView list)
        {
            return list.SelectedItems.Count > 0 ? list.SelectedItems[0].Name : null;
        }

        static void Fill(ListView list, List<string[]> rows)
        {
            string selected = Selected(list);
            list.BeginUpdate();
            list.Items.Clear();
            foreach (string[] row in rows)
            {
                var item = new ListViewItem(row);
                item.Name = row[0];
                list.Items.Add(item);
                if (row[0] == selected) item.Selected = true;
            }
            list.EndUpdate();
        }

        static string Gigabytes(long bytes)
        {
            if (bytes < 1073741824L) return (bytes / 1048576).ToString(CultureInfo.InvariantCulture) + " MB";
            return (bytes / 1073741824.0).ToString("0.0", CultureInfo.InvariantCulture) + " GB";
        }

        static string Elapsed(string since)
        {
            DateTimeOffset at;
            if (!DateTimeOffset.TryParse(since, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out at)) return "";
            return ((int)(DateTimeOffset.UtcNow - at).TotalMinutes) + " min";
        }

        void Report(string text)
        {
            _status.Text = text;
            Reload();
        }

        void Reload()
        {
            try
            {
                var status = new Native.MemoryStatus();
                status.dwLength = (uint)Marshal.SizeOf(typeof(Native.MemoryStatus));
                Native.GlobalMemoryStatusEx(ref status);
                _memory.Text = string.Format("Free memory {0} of {1}, can still be allocated {2}",
                    Gigabytes((long)status.ullAvailPhys), Gigabytes((long)status.ullTotalPhys), Gigabytes((long)status.ullAvailPageFile));

                Dictionary<int, Proc> map = Processes.Snapshot();
                var rows = new List<string[]>();
                foreach (Worker w in Portfolio.Workers(map))
                    rows.Add(new string[] {
                        w.Slot.ToString(CultureInfo.InvariantCulture), w.Repository, w.Ticket.Length == 0 ? "idle" : w.Ticket,
                        (w.Agent + " " + w.Model).Trim(), Elapsed(w.Since), Gigabytes(w.TreeBytes),
                        (w.Children.Count + 1).ToString(CultureInfo.InvariantCulture) });
                Fill(_workers, rows);

                _groups = Heavy.Top(map, 12);
                rows = new List<string[]>();
                foreach (Group g in _groups)
                    rows.Add(new string[] { g.Name, g.Members.Count.ToString(CultureInfo.InvariantCulture), Gigabytes(g.Bytes) });
                Fill(_programs, rows);
                _pause.Text = Portfolio.Paused ? "Resume" : "Pause new passes";
            }
            catch (Exception ex) { _status.Text = ex.Message; }
        }
    }

    static class Program
    {
        [STAThread]
        static int Main(string[] args)
        {
            string verb = args.Length > 0 ? args[0] : "";
            int slot = 0;
            if (args.Length > 1) int.TryParse(args[1], out slot);
            switch (verb)
            {
                case "--list":
                    foreach (Worker w in Portfolio.Workers(Processes.Snapshot()))
                        Console.WriteLine("worker {0} pid {1} {2}:{3} processes {4} memory {5} MB",
                            w.Slot, w.Process.Pid, w.Repository, w.Ticket, w.Children.Count + 1, w.TreeBytes / 1048576);
                    return 0;
                case "--stop":
                case "--kill":
                    Console.WriteLine(Portfolio.StopWorker(slot, verb == "--kill"));
                    return 0;
                case "":
                case "--tray":
                    break;
                default:
                    Console.WriteLine("PqStop [--tray | --list | --stop <slot> | --kill <slot>]");
                    return 2;
            }

            bool first;
            using (var mutex = new Mutex(true, @"Local\SzaPqStop", out first))
            using (var show = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\SzaPqStopShow"))
            {
                if (!first) { show.Set(); return 0; }
                Protect();
                Native.SetProcessDPIAware();
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.ThreadException += delegate(object s, ThreadExceptionEventArgs e) { Portfolio.Log("error: " + e.Exception); };
                var form = new StopForm(verb == "--tray");
                ThreadPool.RegisterWaitForSingleObject(show,
                    delegate { form.BeginInvoke(new Action(form.Reveal)); }, null, Timeout.Infinite, false);
                Application.Run(form);
                GC.KeepAlive(mutex);
            }
            return 0;
        }

        // Ahead of the builds for the processor, and a floor under the working set so Windows does not page
        // the window out while the builds take the memory.
        static void Protect()
        {
            try { Process.GetCurrentProcess().PriorityClass = ProcessPriorityClass.High; }
            catch (System.ComponentModel.Win32Exception ex) { Portfolio.Log("priority: " + ex.Message); }
            const uint HardMin = 0x1, NoHardMax = 0x8;
            if (!Native.SetProcessWorkingSetSizeEx(Native.GetCurrentProcess(), new IntPtr(48L << 20), new IntPtr(256L << 20), HardMin | NoHardMax))
                Portfolio.Log("working set floor refused: " + Marshal.GetLastWin32Error());
        }
    }
}
