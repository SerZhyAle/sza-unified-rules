#nullable enable
using System;
using System.Collections;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Managed Win32 <c>kernel32.dll</c> P/Invoke bindings and helpers for Windows ConPTY
    /// pseudo-console hosting. Zero third-party native dependencies and zero <c>unsafe</c> code.
    /// </summary>
    internal static class ConPtyNative
    {
        internal const uint PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE = 0x00020016;
        internal const uint EXTENDED_STARTUPINFO_PRESENT = 0x00080000;
        internal const uint CREATE_UNICODE_ENVIRONMENT = 0x00000400;
        internal const uint PSEUDOCONSOLE_INHERIT_CURSOR = 0x00000001;
        internal const int STARTF_USESTDHANDLES = 0x00000100;
        internal const uint STILL_ACTIVE = 259;
        internal const uint WAIT_OBJECT_0 = 0x00000000;
        internal const uint WAIT_TIMEOUT = 0x00000102;
        internal const uint INFINITE = 0xFFFFFFFF;
        internal const int S_OK = 0;
        internal const byte CtrlCByte = 0x03;

        [StructLayout(LayoutKind.Sequential)]
        internal struct COORD
        {
            public short X;
            public short Y;

            public COORD(short x, short y)
            {
                X = x;
                Y = y;
            }
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        internal struct STARTUPINFO
        {
            public int cb;
            public string? lpReserved;
            public string? lpDesktop;
            public string? lpTitle;
            public int dwX;
            public int dwY;
            public int dwXSize;
            public int dwYSize;
            public int dwXCountChars;
            public int dwYCountChars;
            public int dwFillAttribute;
            public int dwFlags;
            public short wShowWindow;
            public short cbReserved2;
            public IntPtr lpReserved2;
            public IntPtr hStdInput;
            public IntPtr hStdOutput;
            public IntPtr hStdError;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        internal struct STARTUPINFOEX
        {
            public STARTUPINFO StartupInfo;
            public IntPtr lpAttributeList;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct PROCESS_INFORMATION
        {
            public IntPtr hProcess;
            public IntPtr hThread;
            public int dwProcessId;
            public int dwThreadId;
        }

        internal sealed class SafePseudoConsoleHandle : SafeHandleZeroOrMinusOneIsInvalid
        {
            public SafePseudoConsoleHandle()
                : base(ownsHandle: true)
            {
            }

            public SafePseudoConsoleHandle(IntPtr preexistingHandle, bool ownsHandle)
                : base(ownsHandle)
            {
                SetHandle(preexistingHandle);
            }

            protected override bool ReleaseHandle()
            {
                ClosePseudoConsole(handle);
                return true;
            }
        }

        internal sealed class SafeNativeHandle : SafeHandleZeroOrMinusOneIsInvalid
        {
            public SafeNativeHandle()
                : base(ownsHandle: true)
            {
            }

            public SafeNativeHandle(IntPtr preexistingHandle, bool ownsHandle)
                : base(ownsHandle)
            {
                SetHandle(preexistingHandle);
            }

            protected override bool ReleaseHandle()
            {
                return CloseHandle(handle);
            }
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern int CreatePseudoConsole(
            COORD size,
            SafeFileHandle hInput,
            SafeFileHandle hOutput,
            uint dwFlags,
            out IntPtr phPC);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern int ResizePseudoConsole(IntPtr hPC, COORD size);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern void ClosePseudoConsole(IntPtr hPC);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool CreatePipe(
            out SafeFileHandle hReadPipe,
            out SafeFileHandle hWritePipe,
            IntPtr lpPipeAttributes,
            int nSize);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool InitializeProcThreadAttributeList(
            IntPtr lpAttributeList,
            int dwAttributeCount,
            int dwFlags,
            ref IntPtr lpSize);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool UpdateProcThreadAttribute(
            IntPtr lpAttributeList,
            uint dwFlags,
            IntPtr attribute,
            IntPtr lpValue,
            IntPtr cbSize,
            IntPtr lpPreviousValue,
            IntPtr lpReturnSize);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern void DeleteProcThreadAttributeList(IntPtr lpAttributeList);

        [DllImport("kernel32.dll", EntryPoint = "CreateProcessW", CharSet = CharSet.Unicode, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool CreateProcessW(
            string? lpApplicationName,
            StringBuilder lpCommandLine,
            IntPtr lpProcessAttributes,
            IntPtr lpThreadAttributes,
            [MarshalAs(UnmanagedType.Bool)] bool bInheritHandles,
            uint dwCreationFlags,
            IntPtr lpEnvironment,
            string? lpCurrentDirectory,
            ref STARTUPINFOEX lpStartupInfo,
            out PROCESS_INFORMATION lpProcessInformation);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern uint WaitForSingleObject(IntPtr hHandle, uint dwMilliseconds);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool GetExitCodeProcess(IntPtr hProcess, out uint lpExitCode);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool TerminateProcess(IntPtr hProcess, uint uExitCode);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool CloseHandle(IntPtr hObject);

        /// <summary>
        /// Validates pseudo-console dimensions and converts them to a Win32 <see cref="COORD"/>.
        /// </summary>
        internal static COORD ValidateDimensions(int columns, int rows)
        {
            if (columns < 1 || columns > short.MaxValue)
            {
                throw new ArgumentOutOfRangeException(
                    nameof(columns),
                    columns,
                    $"Columns must be between 1 and {short.MaxValue}.");
            }

            if (rows < 1 || rows > short.MaxValue)
            {
                throw new ArgumentOutOfRangeException(
                    nameof(rows),
                    rows,
                    $"Rows must be between 1 and {short.MaxValue}.");
            }

            return new COORD((short)columns, (short)rows);
        }

        /// <summary>
        /// Builds a case-insensitively sorted, double-NUL-terminated UTF-16LE environment block
        /// suitable for <see cref="CreateProcessW"/> with <see cref="CREATE_UNICODE_ENVIRONMENT"/>.
        /// </summary>
        internal static byte[] BuildUnicodeEnvironmentBlock(
            IReadOnlyDictionary<string, string>? overrides,
            bool ensureUtf8Defaults)
        {
            var merged = new SortedDictionary<string, string>(StringComparer.OrdinalIgnoreCase);

            IDictionary current = Environment.GetEnvironmentVariables();
            foreach (DictionaryEntry entry in current)
            {
                if (entry.Key is string key && !string.IsNullOrEmpty(key) && entry.Value is string value)
                {
                    merged[key] = value;
                }
            }

            if (ensureUtf8Defaults)
            {
                if (!merged.ContainsKey("PYTHONUTF8"))
                {
                    merged["PYTHONUTF8"] = "1";
                }

                if (!merged.ContainsKey("TERM"))
                {
                    merged["TERM"] = "xterm-256color";
                }
            }

            if (overrides != null)
            {
                foreach (KeyValuePair<string, string> pair in overrides)
                {
                    if (string.IsNullOrEmpty(pair.Key))
                    {
                        continue;
                    }

                    if (pair.Value == null)
                    {
                        merged.Remove(pair.Key);
                    }
                    else
                    {
                        merged[pair.Key] = pair.Value;
                    }
                }
            }

            var builder = new StringBuilder();
            foreach (KeyValuePair<string, string> pair in merged)
            {
                builder.Append(pair.Key);
                builder.Append('=');
                builder.Append(pair.Value);
                builder.Append('\0');
            }

            if (builder.Length == 0)
            {
                builder.Append('\0');
            }

            builder.Append('\0');
            return Encoding.Unicode.GetBytes(builder.ToString());
        }
    }
}
