#nullable enable
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32.SafeHandles;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Options for launching a process inside a Windows ConPTY pseudo-console.
    /// </summary>
    public sealed class ConPtyStartOptions
    {
        public string CommandLine { get; set; } = string.Empty;
        public string? WorkingDirectory { get; set; }
        public int Columns { get; set; } = 120;
        public int Rows { get; set; } = 30;
        public IReadOnlyDictionary<string, string>? EnvironmentVariables { get; set; }
        public bool EnableUtf8Environment { get; set; } = true;
    }

    /// <summary>
    /// Decoupled host contract over a pseudo-console child process.
    /// Implemented natively by <see cref="ConPtyProcess"/> and substitutable in fast unit tests.
    /// </summary>
    public interface IConPtyHost : IDisposable
    {
        int ProcessId { get; }
        bool IsRunning { get; }
        int? ExitCode { get; }
        int Columns { get; }
        int Rows { get; }

        event EventHandler<byte[]>? OutputReceived;
        event EventHandler<int>? Exited;

        void Start(ConPtyStartOptions options);
        void WriteInput(byte[] data);
        void WriteInput(string text);
        void Resize(int columns, int rows);
        void SendCtrlC();
        Task<bool> WaitForExitAsync(TimeSpan timeout, CancellationToken cancellationToken = default);
        Task<bool> StopGracefullyAsync(TimeSpan gracefulTimeout, bool forceOnTimeout = false, CancellationToken cancellationToken = default);
        void Terminate(uint exitCode = 1);
    }

    /// <summary>
    /// Native Windows ConPTY pseudo-console host using <c>kernel32.dll</c> P/Invoke and UTF-8 pipes.
    /// </summary>
    public sealed class ConPtyProcess : IConPtyHost
    {
        private const int ReadBufferSize = 4096;
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);
        private static readonly TimeSpan ForcedTerminateDrainTimeout = TimeSpan.FromSeconds(2);

        private readonly object _stateLock = new object();
        private readonly object _writeLock = new object();
        private readonly TaskCompletionSource<int> _exitTcs = new TaskCompletionSource<int>(TaskCreationOptions.RunContinuationsAsynchronously);
        private readonly ManualResetEvent _disposeSignal = new ManualResetEvent(initialState: false);

        private ConPtyNative.SafePseudoConsoleHandle? _pseudoConsole;
        private ConPtyNative.SafeNativeHandle? _processHandle;
        private FileStream? _inputStream;
        private FileStream? _outputStream;
        private Task? _readerTask;
        private Task? _exitMonitorTask;

        private int _processId;
        private int _columns;
        private int _rows;
        private int? _exitCode;
        private bool _started;
        private bool _disposed;
        private int _exitEventRaised;

        public int ProcessId
        {
            get { lock (_stateLock) { return _processId; } }
        }

        public bool IsRunning
        {
            get { lock (_stateLock) { return _started && !_exitCode.HasValue && !_disposed; } }
        }

        public int? ExitCode
        {
            get { lock (_stateLock) { return _exitCode; } }
        }

        public int Columns
        {
            get { lock (_stateLock) { return _columns; } }
        }

        public int Rows
        {
            get { lock (_stateLock) { return _rows; } }
        }

        public event EventHandler<byte[]>? OutputReceived;
        public event EventHandler<int>? Exited;

        public void Start(ConPtyStartOptions options)
        {
            if (options == null)
            {
                throw new ArgumentNullException(nameof(options));
            }

            if (string.IsNullOrWhiteSpace(options.CommandLine))
            {
                throw new ArgumentException("Command line must not be empty.", nameof(options));
            }

            ConPtyNative.COORD size = ConPtyNative.ValidateDimensions(options.Columns, options.Rows);

            SafeFileHandle? inRead = null;
            SafeFileHandle? inWrite = null;
            SafeFileHandle? outRead = null;
            SafeFileHandle? outWrite = null;
            ConPtyNative.SafePseudoConsoleHandle? pseudoConsole = null;
            ConPtyNative.SafeNativeHandle? processHandle = null;
            IntPtr attributeList = IntPtr.Zero;
            bool attributeListInitialized = false;
            IntPtr envBlockPtr = IntPtr.Zero;

            lock (_stateLock)
            {
                ThrowIfDisposed();
                if (_started)
                {
                    throw new InvalidOperationException("ConPTY process has already been started.");
                }
            }

            try
            {
                if (!ConPtyNative.CreatePipe(out inRead, out inWrite, IntPtr.Zero, 0))
                {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "CreatePipe failed for ConPTY input.");
                }

                if (!ConPtyNative.CreatePipe(out outRead, out outWrite, IntPtr.Zero, 0))
                {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "CreatePipe failed for ConPTY output.");
                }

                int hr = ConPtyNative.CreatePseudoConsole(size, inRead, outWrite, 0, out IntPtr rawPseudoConsole);
                if (hr != ConPtyNative.S_OK)
                {
                    Marshal.ThrowExceptionForHR(hr);
                }

                pseudoConsole = new ConPtyNative.SafePseudoConsoleHandle(rawPseudoConsole, ownsHandle: true);

                // Close the ConPTY-owned ends immediately so the parent output reader observes EOF on close.
                inRead.Dispose();
                inRead = null;
                outWrite.Dispose();
                outWrite = null;

                IntPtr attrSize = IntPtr.Zero;
                ConPtyNative.InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref attrSize);
                if (attrSize == IntPtr.Zero)
                {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "InitializeProcThreadAttributeList returned zero size.");
                }

                attributeList = Marshal.AllocHGlobal(attrSize);
                if (!ConPtyNative.InitializeProcThreadAttributeList(attributeList, 1, 0, ref attrSize))
                {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "InitializeProcThreadAttributeList failed.");
                }
                attributeListInitialized = true;

                bool pcRefAdded = false;
                try
                {
                    pseudoConsole.DangerousAddRef(ref pcRefAdded);
                    IntPtr hPc = pseudoConsole.DangerousGetHandle();

                    // Win32 requires hPC directly as lpValue (not a pointer to hPC) with size IntPtr.Size.
                    if (!ConPtyNative.UpdateProcThreadAttribute(
                            attributeList,
                            0,
                            (IntPtr)ConPtyNative.PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
                            hPc,
                            (IntPtr)IntPtr.Size,
                            IntPtr.Zero,
                            IntPtr.Zero))
                    {
                        throw new Win32Exception(Marshal.GetLastWin32Error(), "UpdateProcThreadAttribute failed for PSEUDOCONSOLE.");
                    }
                }
                finally
                {
                    if (pcRefAdded)
                    {
                        pseudoConsole.DangerousRelease();
                    }
                }

                byte[] envBytes = ConPtyNative.BuildUnicodeEnvironmentBlock(
                    options.EnvironmentVariables,
                    options.EnableUtf8Environment);
                envBlockPtr = Marshal.AllocHGlobal(envBytes.Length);
                Marshal.Copy(envBytes, 0, envBlockPtr, envBytes.Length);

                var startupInfoEx = new ConPtyNative.STARTUPINFOEX
                {
                    StartupInfo = new ConPtyNative.STARTUPINFO
                    {
                        cb = Marshal.SizeOf<ConPtyNative.STARTUPINFOEX>(),
                        // Force null std handles so CreateProcessW binds the child to the pseudo-console
                        // instead of copying redirected parent stdout/stderr pipes.
                        dwFlags = ConPtyNative.STARTF_USESTDHANDLES,
                        hStdInput = IntPtr.Zero,
                        hStdOutput = IntPtr.Zero,
                        hStdError = IntPtr.Zero
                    },
                    lpAttributeList = attributeList
                };

                var commandLine = new StringBuilder(options.CommandLine);
                string? workingDirectory = string.IsNullOrWhiteSpace(options.WorkingDirectory)
                    ? null
                    : options.WorkingDirectory;

                uint creationFlags = ConPtyNative.EXTENDED_STARTUPINFO_PRESENT | ConPtyNative.CREATE_UNICODE_ENVIRONMENT;

                if (!ConPtyNative.CreateProcessW(
                        lpApplicationName: null,
                        lpCommandLine: commandLine,
                        lpProcessAttributes: IntPtr.Zero,
                        lpThreadAttributes: IntPtr.Zero,
                        bInheritHandles: false,
                        dwCreationFlags: creationFlags,
                        lpEnvironment: envBlockPtr,
                        lpCurrentDirectory: workingDirectory,
                        lpStartupInfo: ref startupInfoEx,
                        lpProcessInformation: out ConPtyNative.PROCESS_INFORMATION processInfo))
                {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateProcessW failed for ConPTY child process.");
                }

                if (processInfo.hThread != IntPtr.Zero)
                {
                    ConPtyNative.CloseHandle(processInfo.hThread);
                }

                processHandle = new ConPtyNative.SafeNativeHandle(processInfo.hProcess, ownsHandle: true);

                var inputStream = new FileStream(inWrite, FileAccess.Write, bufferSize: 4096, isAsync: false);
                inWrite = null;
                var outputStream = new FileStream(outRead, FileAccess.Read, bufferSize: ReadBufferSize, isAsync: false);
                outRead = null;

                lock (_stateLock)
                {
                    ThrowIfDisposed();
                    _pseudoConsole = pseudoConsole;
                    pseudoConsole = null;
                    _processHandle = processHandle;
                    processHandle = null;
                    _inputStream = inputStream;
                    _outputStream = outputStream;
                    _processId = processInfo.dwProcessId;
                    _columns = options.Columns;
                    _rows = options.Rows;
                    _started = true;
                }

                _readerTask = Task.Run(() => ReadOutputLoop(outputStream));
                _exitMonitorTask = Task.Factory.StartNew(
                    MonitorProcessExit,
                    CancellationToken.None,
                    TaskCreationOptions.LongRunning,
                    TaskScheduler.Default);
            }
            finally
            {
                if (attributeListInitialized)
                {
                    ConPtyNative.DeleteProcThreadAttributeList(attributeList);
                }

                if (attributeList != IntPtr.Zero)
                {
                    Marshal.FreeHGlobal(attributeList);
                }

                if (envBlockPtr != IntPtr.Zero)
                {
                    Marshal.FreeHGlobal(envBlockPtr);
                }

                inRead?.Dispose();
                inWrite?.Dispose();
                outRead?.Dispose();
                outWrite?.Dispose();
                pseudoConsole?.Dispose();
                processHandle?.Dispose();
            }
        }

        public void WriteInput(byte[] data)
        {
            if (data == null)
            {
                throw new ArgumentNullException(nameof(data));
            }

            if (data.Length == 0)
            {
                return;
            }

            lock (_writeLock)
            {
                FileStream? stream;
                lock (_stateLock)
                {
                    if (_disposed || !_started || _exitCode.HasValue)
                    {
                        return;
                    }
                    stream = _inputStream;
                }

                if (stream == null)
                {
                    return;
                }

                try
                {
                    stream.Write(data, 0, data.Length);
                    stream.Flush();
                }
                catch (IOException)
                {
                    // Child process or pseudo-console closed concurrently.
                }
                catch (ObjectDisposedException)
                {
                    // Disposed concurrently.
                }
            }
        }

        public void WriteInput(string text)
        {
            if (text == null)
            {
                throw new ArgumentNullException(nameof(text));
            }

            if (text.Length == 0)
            {
                return;
            }

            WriteInput(Utf8NoBom.GetBytes(text));
        }

        public void Resize(int columns, int rows)
        {
            ConPtyNative.COORD size = ConPtyNative.ValidateDimensions(columns, rows);

            lock (_stateLock)
            {
                ThrowIfDisposed();
                if (!_started || _pseudoConsole == null || _pseudoConsole.IsClosed || _pseudoConsole.IsInvalid)
                {
                    throw new InvalidOperationException("ConPTY process is not running.");
                }

                if (_exitCode.HasValue)
                {
                    return;
                }

                bool refAdded = false;
                try
                {
                    _pseudoConsole.DangerousAddRef(ref refAdded);
                    int hr = ConPtyNative.ResizePseudoConsole(_pseudoConsole.DangerousGetHandle(), size);
                    if (hr != ConPtyNative.S_OK)
                    {
                        Marshal.ThrowExceptionForHR(hr);
                    }
                    _columns = columns;
                    _rows = rows;
                }
                finally
                {
                    if (refAdded)
                    {
                        _pseudoConsole.DangerousRelease();
                    }
                }
            }
        }

        public void SendCtrlC()
        {
            WriteInput(new[] { ConPtyNative.CtrlCByte });
        }

        public async Task<bool> WaitForExitAsync(TimeSpan timeout, CancellationToken cancellationToken = default)
        {
            if (_exitTcs.Task.IsCompleted)
            {
                return true;
            }

            if (timeout <= TimeSpan.Zero)
            {
                return _exitTcs.Task.IsCompleted;
            }

            using var delayCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            Task delayTask = Task.Delay(timeout, delayCts.Token);
            Task completed = await Task.WhenAny(_exitTcs.Task, delayTask).ConfigureAwait(false);
            if (completed == _exitTcs.Task)
            {
                delayCts.Cancel();
                return true;
            }

            cancellationToken.ThrowIfCancellationRequested();
            return false;
        }

        public async Task<bool> StopGracefullyAsync(
            TimeSpan gracefulTimeout,
            bool forceOnTimeout = false,
            CancellationToken cancellationToken = default)
        {
            if (!IsRunning)
            {
                return true;
            }

            SendCtrlC();
            bool exitedGracefully = await WaitForExitAsync(gracefulTimeout, cancellationToken).ConfigureAwait(false);
            if (exitedGracefully)
            {
                return true;
            }

            if (forceOnTimeout)
            {
                Terminate(1);
                await WaitForExitAsync(ForcedTerminateDrainTimeout, CancellationToken.None).ConfigureAwait(false);
            }

            return false;
        }

        public void Terminate(uint exitCode = 1)
        {
            ConPtyNative.SafeNativeHandle? processHandle;
            ConPtyNative.SafePseudoConsoleHandle? pseudoConsole;
            FileStream? inputStream;

            lock (_stateLock)
            {
                if (_disposed || !_started || _exitCode.HasValue)
                {
                    return;
                }

                processHandle = _processHandle;
                pseudoConsole = _pseudoConsole;
                inputStream = _inputStream;
                _inputStream = null;
                _pseudoConsole = null;
            }

            if (processHandle != null && !processHandle.IsClosed && !processHandle.IsInvalid)
            {
                bool refAdded = false;
                try
                {
                    processHandle.DangerousAddRef(ref refAdded);
                    ConPtyNative.TerminateProcess(processHandle.DangerousGetHandle(), exitCode);
                }
                finally
                {
                    if (refAdded)
                    {
                        processHandle.DangerousRelease();
                    }
                }
            }

            SafeDispose(inputStream);
            SafeDispose(pseudoConsole);
        }

        public void Dispose()
        {
            ConPtyNative.SafePseudoConsoleHandle? pseudoConsole;
            ConPtyNative.SafeNativeHandle? processHandle;
            FileStream? inputStream;
            FileStream? outputStream;
            Task? exitMonitorTask;

            lock (_stateLock)
            {
                if (_disposed)
                {
                    return;
                }

                _disposed = true;
                pseudoConsole = _pseudoConsole;
                _pseudoConsole = null;
                processHandle = _processHandle;
                _processHandle = null;
                inputStream = _inputStream;
                _inputStream = null;
                outputStream = _outputStream;
                _outputStream = null;
                exitMonitorTask = _exitMonitorTask;
            }

            _disposeSignal.Set();

            SafeDispose(inputStream);
            SafeDispose(pseudoConsole);
            SafeDispose(outputStream);

            if (exitMonitorTask != null && Task.CurrentId != exitMonitorTask.Id)
            {
                try
                {
                    exitMonitorTask.Wait(TimeSpan.FromSeconds(1));
                }
                catch
                {
                    // Never throw from Dispose.
                }
            }

            SafeDispose(processHandle);
            _exitTcs.TrySetResult(_exitCode ?? -1);
            _disposeSignal.Dispose();
        }

        private void ReadOutputLoop(FileStream outputStream)
        {
            var buffer = new byte[ReadBufferSize];
            try
            {
                while (true)
                {
                    int bytesRead = outputStream.Read(buffer, 0, buffer.Length);
                    if (bytesRead <= 0)
                    {
                        break;
                    }

                    var chunk = new byte[bytesRead];
                    Buffer.BlockCopy(buffer, 0, chunk, 0, bytesRead);
                    OutputReceived?.Invoke(this, chunk);
                }
            }
            catch (IOException)
            {
                // Pipe closed when pseudo-console shut down.
            }
            catch (ObjectDisposedException)
            {
                // Disposed while reading.
            }
        }

        private void MonitorProcessExit()
        {
            ConPtyNative.SafeNativeHandle? processHandle;
            lock (_stateLock)
            {
                processHandle = _processHandle;
            }

            if (processHandle == null || processHandle.IsClosed || processHandle.IsInvalid)
            {
                CompleteExit(-1);
                return;
            }

            int finalExitCode = -1;
            bool refAdded = false;
            try
            {
                processHandle.DangerousAddRef(ref refAdded);
                using var waitHandle = new ProcessWaitHandle(processHandle.DangerousGetHandle());
                WaitHandle.WaitAny(new WaitHandle[] { waitHandle, _disposeSignal });

                if (ConPtyNative.GetExitCodeProcess(processHandle.DangerousGetHandle(), out uint rawCode)
                    && rawCode != ConPtyNative.STILL_ACTIVE)
                {
                    finalExitCode = unchecked((int)rawCode);
                }
            }
            catch
            {
                finalExitCode = -1;
            }
            finally
            {
                if (refAdded)
                {
                    processHandle.DangerousRelease();
                }
            }

            // Close the pseudo-console so the output pipe hits EOF and drains cleanly.
            ConPtyNative.SafePseudoConsoleHandle? pseudoConsole;
            Task? readerTask;
            lock (_stateLock)
            {
                pseudoConsole = _pseudoConsole;
                _pseudoConsole = null;
                readerTask = _readerTask;
            }
            SafeDispose(pseudoConsole);

            if (readerTask != null && Task.CurrentId != readerTask.Id)
            {
                try
                {
                    readerTask.Wait(TimeSpan.FromMilliseconds(500));
                }
                catch
                {
                    // Ignore reader teardown faults.
                }
            }

            CompleteExit(finalExitCode);
        }

        private void CompleteExit(int exitCode)
        {
            lock (_stateLock)
            {
                if (!_exitCode.HasValue)
                {
                    _exitCode = exitCode;
                }
                else
                {
                    exitCode = _exitCode.Value;
                }
            }

            _exitTcs.TrySetResult(exitCode);

            if (Interlocked.Exchange(ref _exitEventRaised, 1) == 0)
            {
                Exited?.Invoke(this, exitCode);
            }
        }

        private void ThrowIfDisposed()
        {
            if (_disposed)
            {
                throw new ObjectDisposedException(nameof(ConPtyProcess));
            }
        }

        private static void SafeDispose(IDisposable? disposable)
        {
            try
            {
                disposable?.Dispose();
            }
            catch
            {
                // Ignore shutdown disposal errors.
            }
        }

        private sealed class ProcessWaitHandle : WaitHandle
        {
            public ProcessWaitHandle(IntPtr rawProcessHandle)
            {
                SafeWaitHandle = new SafeWaitHandle(rawProcessHandle, ownsHandle: false);
            }
        }
    }
}
