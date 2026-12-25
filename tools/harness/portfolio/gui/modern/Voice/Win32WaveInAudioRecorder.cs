#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32;

namespace PQShell.Modern.Voice
{
    /// <summary>
    /// Contract for explicit user-triggered desktop PCM audio recording and microphone diagnostics.
    /// </summary>
    public interface IModernVoiceAudioRecorder : IDisposable
    {
        ModernVoiceCaptureState State { get; }
        TimeSpan Elapsed { get; }
        string CurrentOutputPath { get; }
        double CurrentLevel { get; }
        double PeakLevel { get; }

        event EventHandler<ModernVoiceAudioLevelEventArgs>? LevelChanged;
        event EventHandler<ModernVoiceCaptureStateEventArgs>? StateChanged;

        ModernVoiceMicDiagnostic ProbeMicrophoneHealth(string? preferredDeviceId = null);
        void StartRecording(string? outputWavPath = null, string? preferredDeviceId = null);
        void Pause();
        void Resume();
        ModernVoiceRecordingResult Finish();
        void Cancel();
    }


    /// <summary>
    /// Win32 <c>winmm.dll</c> waveform audio recorder capturing 16 kHz / 16-bit / mono PCM WAV with
    /// real-time RMS level reporting, pause-excluded elapsed timer, and non-blocking microphone
    /// health diagnostics. Starts only on explicit <see cref="StartRecording"/> calls.
    /// </summary>
    public sealed class Win32WaveInAudioRecorder : IModernVoiceAudioRecorder
    {
        private const int BufferCount = 4;
        private const int BufferByteLength = 3200; // 100 ms at 16 kHz, 16-bit, mono

        private const uint MMSYSERR_NOERROR = 0U;
        private const ushort WAVE_FORMAT_PCM = 1;
        private const uint CALLBACK_FUNCTION = 0x30000U;
        private const uint WIM_DATA = 0x3C0U;

        private delegate void WaveInProc(
            IntPtr hWaveIn,
            uint uMsg,
            IntPtr dwInstance,
            IntPtr dwParam1,
            IntPtr dwParam2);

        [StructLayout(LayoutKind.Sequential, Pack = 1)]
        private struct WaveFormatEx
        {
            public ushort wFormatTag;
            public ushort nChannels;
            public uint nSamplesPerSec;
            public uint nAvgBytesPerSec;
            public ushort nBlockAlign;
            public ushort wBitsPerSample;
            public ushort cbSize;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct WaveHdr
        {
            public IntPtr lpData;
            public uint dwBufferLength;
            public uint dwBytesRecorded;
            public IntPtr dwUser;
            public uint dwFlags;
            public uint dwLoops;
            public IntPtr lpNext;
            public IntPtr reserved;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct WaveInCapsW
        {
            public ushort wMid;
            public ushort wPid;
            public uint vDriverVersion;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
            public string szPname;
            public uint dwFormats;
            public ushort wChannels;
            public ushort wReserved1;
        }

        [DllImport("winmm.dll")]
        private static extern uint waveInGetNumDevs();

        [DllImport("winmm.dll", CharSet = CharSet.Unicode)]
        private static extern uint waveInGetDevCapsW(UIntPtr deviceId, ref WaveInCapsW caps, uint sizeOfCaps);

        [DllImport("winmm.dll")]
        private static extern uint waveInOpen(
            ref IntPtr hWaveIn,
            int deviceId,
            ref WaveFormatEx format,
            WaveInProc? callback,
            IntPtr instance,
            uint flags);

        [DllImport("winmm.dll")]
        private static extern uint waveInPrepareHeader(IntPtr hWaveIn, IntPtr waveHdr, uint sizeOfHeader);

        [DllImport("winmm.dll")]
        private static extern uint waveInAddBuffer(IntPtr hWaveIn, IntPtr waveHdr, uint sizeOfHeader);

        [DllImport("winmm.dll")]
        private static extern uint waveInStart(IntPtr hWaveIn);

        [DllImport("winmm.dll")]
        private static extern uint waveInStop(IntPtr hWaveIn);

        [DllImport("winmm.dll")]
        private static extern uint waveInReset(IntPtr hWaveIn);

        [DllImport("winmm.dll")]
        private static extern uint waveInUnprepareHeader(IntPtr hWaveIn, IntPtr waveHdr, uint sizeOfHeader);

        [DllImport("winmm.dll")]
        private static extern uint waveInClose(IntPtr hWaveIn);

        private readonly object _syncLock = new object();
        private readonly Stopwatch _activeTimer = new Stopwatch();
        private readonly WaveInProc _waveInCallback;
        private readonly uint _headerSize = (uint)Marshal.SizeOf<WaveHdr>();
        private readonly string? _tempRootOverride;

        private ModernVoiceCaptureState _state = ModernVoiceCaptureState.Idle;
        private bool _disposed;
        private bool _stopping;
        private IntPtr _hWaveIn = IntPtr.Zero;
        private FileStream? _outputStream;
        private string _currentOutputPath = string.Empty;
        private long _pcmBytesWritten;
        private double _currentLevel;
        private double _peakLevel;

        private byte[][]? _buffers;
        private GCHandle[]? _bufferHandles;
        private IntPtr[]? _headerPointers;

        public event EventHandler<ModernVoiceAudioLevelEventArgs>? LevelChanged;
        public event EventHandler<ModernVoiceCaptureStateEventArgs>? StateChanged;

        public Win32WaveInAudioRecorder(string? tempRootOverride = null)
        {
            _tempRootOverride = tempRootOverride;
            // Hold a rooted delegate reference so GC never collects the Win32 callback while open.
            _waveInCallback = OnWaveInCallback;
        }

        public ModernVoiceCaptureState State
        {
            get { lock (_syncLock) { return _state; } }
        }

        public TimeSpan Elapsed
        {
            get { lock (_syncLock) { return _activeTimer.Elapsed; } }
        }

        public string CurrentOutputPath
        {
            get { lock (_syncLock) { return _currentOutputPath; } }
        }

        public double CurrentLevel
        {
            get { lock (_syncLock) { return _currentLevel; } }
        }

        public double PeakLevel
        {
            get { lock (_syncLock) { return _peakLevel; } }
        }

        public ModernVoiceMicDiagnostic ProbeMicrophoneHealth(string? preferredDeviceId = null)
        {
            var diagnostic = new ModernVoiceMicDiagnostic();
            bool privacyDenied = IsMicrophonePermissionDeniedInRegistry();
            List<ModernVoiceInputDeviceInfo> devices = EnumerateInputDevices();
            diagnostic.AvailableDevices.AddRange(devices);

            int targetIndex = ResolveDeviceIndex(devices, preferredDeviceId);
            if (devices.Count > 0 && targetIndex >= 0 && targetIndex < devices.Count)
            {
                diagnostic.SelectedDeviceId = devices[targetIndex].DeviceId;
            }

            string selectedName = devices.Count > 0 && targetIndex >= 0 && targetIndex < devices.Count
                ? devices[targetIndex].Name
                : string.Empty;

            if (privacyDenied)
            {
                diagnostic.Health = ModernVoiceMicHealth.PermissionDenied;
                diagnostic.GuidanceMessage = ModernVoiceMetadata.BuildMicGuidanceMessage(ModernVoiceMicHealth.PermissionDenied, selectedName);
                return diagnostic;
            }

            if (devices.Count == 0)
            {
                diagnostic.Health = ModernVoiceMicHealth.NoMicrophone;
                diagnostic.GuidanceMessage = ModernVoiceMetadata.BuildMicGuidanceMessage(ModernVoiceMicHealth.NoMicrophone);
                return diagnostic;
            }

            IntPtr probeHandle = IntPtr.Zero;
            WaveFormatEx format = BuildDefaultWaveFormat();
            uint mmResult = 0U;
            try
            {
                mmResult = waveInOpen(ref probeHandle, targetIndex, ref format, null, IntPtr.Zero, 0U);
                diagnostic.RawErrorCode = (int)mmResult;
                if (mmResult == MMSYSERR_NOERROR && probeHandle != IntPtr.Zero)
                {
                    waveInClose(probeHandle);
                    probeHandle = IntPtr.Zero;
                }
            }
            catch
            {
                diagnostic.RawErrorCode = -1;
                diagnostic.Health = ModernVoiceMicHealth.DeviceBusy;
                diagnostic.GuidanceMessage = ModernVoiceMetadata.BuildMicGuidanceMessage(ModernVoiceMicHealth.DeviceBusy, selectedName);
                return diagnostic;
            }
            finally
            {
                if (probeHandle != IntPtr.Zero)
                {
                    try { waveInClose(probeHandle); } catch { }
                }
            }

            diagnostic.Health = ModernVoicePcmMath.MapWaveInErrorToMicHealth(mmResult, devices.Count, privacyDenied);
            diagnostic.GuidanceMessage = ModernVoiceMetadata.BuildMicGuidanceMessage(diagnostic.Health, selectedName);
            return diagnostic;
        }

        public void StartRecording(string? outputWavPath = null, string? preferredDeviceId = null)
        {
            ModernVoiceCaptureState previousState;
            lock (_syncLock)
            {
                ThrowIfDisposed();
                if (_state == ModernVoiceCaptureState.Recording || _state == ModernVoiceCaptureState.Paused)
                {
                    throw new InvalidOperationException("A voice recording is already active.");
                }
                previousState = _state;
            }

            ModernVoiceMicDiagnostic diagnostic = ProbeMicrophoneHealth(preferredDeviceId);
            if (!diagnostic.IsReady)
            {
                TransitionState(ModernVoiceCaptureState.Error, diagnostic.GuidanceMessage);
                throw new InvalidOperationException(diagnostic.GuidanceMessage);
            }

            string targetPath = string.IsNullOrWhiteSpace(outputWavPath)
                ? ModernVoiceSettingsStore.CreateRecordingPath(_tempRootOverride)
                : Path.GetFullPath(outputWavPath.Trim());
            string? parentDir = Path.GetDirectoryName(targetPath);
            if (!string.IsNullOrEmpty(parentDir) && !Directory.Exists(parentDir))
            {
                Directory.CreateDirectory(parentDir);
            }

            int deviceIndex = ResolveDeviceIndex(diagnostic.AvailableDevices, preferredDeviceId);
            WaveFormatEx format = BuildDefaultWaveFormat();

            lock (_syncLock)
            {
                ThrowIfDisposed();
                _stopping = false;
                _pcmBytesWritten = 0L;
                _currentLevel = 0.0;
                _peakLevel = 0.0;
                _currentOutputPath = targetPath;
                _activeTimer.Reset();

                try
                {
                    _outputStream = new FileStream(targetPath, FileMode.Create, FileAccess.Write, FileShare.Read);
                    byte[] placeholderHeader = ModernVoicePcmMath.BuildWavHeader(0L);
                    _outputStream.Write(placeholderHeader, 0, placeholderHeader.Length);

                    uint openResult = waveInOpen(ref _hWaveIn, deviceIndex, ref format, _waveInCallback, IntPtr.Zero, CALLBACK_FUNCTION);
                    if (openResult != MMSYSERR_NOERROR || _hWaveIn == IntPtr.Zero)
                    {
                        throw new InvalidOperationException(ModernVoiceMetadata.BuildMicGuidanceMessage(
                            ModernVoicePcmMath.MapWaveInErrorToMicHealth(openResult, diagnostic.AvailableDevices.Count, false)));
                    }

                    AllocateAndQueueBuffersLocked();

                    uint startResult = waveInStart(_hWaveIn);
                    if (startResult != MMSYSERR_NOERROR)
                    {
                        throw new InvalidOperationException($"Unable to start microphone capture (winmm error {startResult}).");
                    }

                    _activeTimer.Start();
                    _state = ModernVoiceCaptureState.Recording;
                }
                catch (Exception ex)
                {
                    CleanupNativeAndStreamLocked(finalizeWav: false);
                    _state = ModernVoiceCaptureState.Error;
                    RaiseStateChangedSafe(previousState, ModernVoiceCaptureState.Error, TimeSpan.Zero, ex.Message);
                    throw;
                }
            }

            RaiseStateChangedSafe(previousState, ModernVoiceCaptureState.Recording, TimeSpan.Zero, "Recording started.");
        }

        public void Pause()
        {
            bool changed = false;
            TimeSpan elapsedSnapshot = TimeSpan.Zero;
            lock (_syncLock)
            {
                if (_state == ModernVoiceCaptureState.Recording)
                {
                    _activeTimer.Stop();
                    _state = ModernVoiceCaptureState.Paused;
                    _currentLevel = 0.0;
                    elapsedSnapshot = _activeTimer.Elapsed;
                    changed = true;
                }
            }
            if (changed)
            {
                RaiseStateChangedSafe(ModernVoiceCaptureState.Recording, ModernVoiceCaptureState.Paused, elapsedSnapshot, "Recording paused.");
            }
        }

        public void Resume()
        {
            bool changed = false;
            TimeSpan elapsedSnapshot = TimeSpan.Zero;
            lock (_syncLock)
            {
                if (_state == ModernVoiceCaptureState.Paused)
                {
                    _activeTimer.Start();
                    _state = ModernVoiceCaptureState.Recording;
                    elapsedSnapshot = _activeTimer.Elapsed;
                    changed = true;
                }
            }
            if (changed)
            {
                RaiseStateChangedSafe(ModernVoiceCaptureState.Paused, ModernVoiceCaptureState.Recording, elapsedSnapshot, "Recording resumed.");
            }
        }

        public ModernVoiceRecordingResult Finish()
        {
            ModernVoiceRecordingResult result;
            ModernVoiceCaptureState previousState;

            lock (_syncLock)
            {
                previousState = _state;
                if (_state != ModernVoiceCaptureState.Recording && _state != ModernVoiceCaptureState.Paused)
                {
                    return new ModernVoiceRecordingResult
                    {
                        WavPath = _currentOutputPath,
                        State = _state,
                        Cancelled = _state == ModernVoiceCaptureState.Cancelled,
                        DurationSeconds = ModernVoicePcmMath.ComputeDurationSeconds(_pcmBytesWritten),
                        ByteLength = _pcmBytesWritten > 0L ? ModernVoicePcmMath.WavHeaderByteLength + _pcmBytesWritten : 0L,
                        PeakLevel = _peakLevel
                    };
                }

                _stopping = true;
                _activeTimer.Stop();
                double elapsedSeconds = _activeTimer.Elapsed.TotalSeconds;
                long writtenBytes = _pcmBytesWritten;
                string capturedPath = _currentOutputPath;
                double peak = _peakLevel;

                CleanupNativeAndStreamLocked(finalizeWav: true);

                _currentLevel = 0.0;
                _state = ModernVoiceCaptureState.Completed;

                double durationByBytes = ModernVoicePcmMath.ComputeDurationSeconds(writtenBytes);
                result = new ModernVoiceRecordingResult
                {
                    WavPath = capturedPath,
                    DurationSeconds = elapsedSeconds > 0.0 ? elapsedSeconds : durationByBytes,
                    SampleRateHz = ModernVoicePcmMath.DefaultSampleRateHz,
                    BitsPerSample = ModernVoicePcmMath.DefaultBitsPerSample,
                    Channels = ModernVoicePcmMath.DefaultChannels,
                    ByteLength = ModernVoicePcmMath.WavHeaderByteLength + writtenBytes,
                    PeakLevel = peak,
                    State = ModernVoiceCaptureState.Completed,
                    Cancelled = false
                };
            }

            RaiseStateChangedSafe(previousState, ModernVoiceCaptureState.Completed, result.Duration, "Recording finished.");
            return result;
        }

        public void Cancel()
        {
            ModernVoiceCaptureState previousState;
            string pathToCleanup;

            lock (_syncLock)
            {
                previousState = _state;
                if (_state != ModernVoiceCaptureState.Recording
                    && _state != ModernVoiceCaptureState.Paused
                    && _state != ModernVoiceCaptureState.Error)
                {
                    return;
                }

                _stopping = true;
                _activeTimer.Stop();
                pathToCleanup = _currentOutputPath;

                CleanupNativeAndStreamLocked(finalizeWav: false);

                _currentLevel = 0.0;
                _peakLevel = 0.0;
                _pcmBytesWritten = 0L;
                _currentOutputPath = string.Empty;
                _state = ModernVoiceCaptureState.Cancelled;
            }

            if (!string.IsNullOrWhiteSpace(pathToCleanup))
            {
                ModernVoiceSettingsStore.CleanupCancelledRecording(pathToCleanup, _tempRootOverride);
            }

            RaiseStateChangedSafe(previousState, ModernVoiceCaptureState.Cancelled, TimeSpan.Zero, "Recording cancelled.");
        }

        public void Dispose()
        {
            lock (_syncLock)
            {
                if (_disposed)
                {
                    return;
                }
                _disposed = true;
                _stopping = true;
                _activeTimer.Stop();
                CleanupNativeAndStreamLocked(finalizeWav: false);
            }
        }

        private void OnWaveInCallback(IntPtr hWaveIn, uint uMsg, IntPtr dwInstance, IntPtr dwParam1, IntPtr dwParam2)
        {
            if (uMsg != WIM_DATA || dwParam1 == IntPtr.Zero) return;

            WaveHdr header = Marshal.PtrToStructure<WaveHdr>(dwParam1);
            int bufferIndex = header.dwUser.ToInt32();
            int bytesRecorded = (int)header.dwBytesRecorded;
            byte[]? chunkCopy = null;

            if (bytesRecorded > 0 && header.lpData != IntPtr.Zero)
            {
                chunkCopy = new byte[bytesRecorded];
                Marshal.Copy(header.lpData, chunkCopy, 0, bytesRecorded);
            }

            // Process PCM data and re-queue strictly off the Win32 waveInProc callback thread.
            ThreadPool.QueueUserWorkItem(_ => ProcessCompletedBuffer(bufferIndex, chunkCopy));
        }

        private void ProcessCompletedBuffer(int bufferIndex, byte[]? chunk)
        {
            ModernVoiceAudioLevelEventArgs? levelEvent = null;

            lock (_syncLock)
            {
                if (_disposed || _stopping || _hWaveIn == IntPtr.Zero) return;

                if (_state == ModernVoiceCaptureState.Recording && chunk != null && chunk.Length > 0)
                {
                    if (_outputStream != null && _outputStream.CanWrite)
                    {
                        _outputStream.Write(chunk, 0, chunk.Length);
                        _pcmBytesWritten += chunk.Length;
                    }

                    double rms = ModernVoicePcmMath.ComputeRmsLevel(chunk, chunk.Length);
                    double peak = ModernVoicePcmMath.ComputePeakLevel(chunk, chunk.Length);
                    _currentLevel = rms;
                    if (peak > _peakLevel) _peakLevel = peak;
                    levelEvent = new ModernVoiceAudioLevelEventArgs(rms, peak, _activeTimer.Elapsed, _state);
                }

                if (!_stopping && _headerPointers != null && bufferIndex >= 0 && bufferIndex < _headerPointers.Length)
                {
                    IntPtr hdrPtr = _headerPointers[bufferIndex];
                    if (hdrPtr != IntPtr.Zero)
                    {
                        WaveHdr hdr = Marshal.PtrToStructure<WaveHdr>(hdrPtr);
                        hdr.dwBytesRecorded = 0U;
                        hdr.dwFlags &= ~1U;
                        Marshal.StructureToPtr(hdr, hdrPtr, fDeleteOld: false);
                        waveInAddBuffer(_hWaveIn, hdrPtr, _headerSize);
                    }
                }
            }

            if (levelEvent != null)
            {
                LevelChanged?.Invoke(this, levelEvent);
            }
        }

        private void AllocateAndQueueBuffersLocked()
        {
            _buffers = new byte[BufferCount][];
            _bufferHandles = new GCHandle[BufferCount];
            _headerPointers = new IntPtr[BufferCount];

            for (int i = 0; i < BufferCount; i++)
            {
                var data = new byte[BufferByteLength];
                _buffers[i] = data;
                _bufferHandles[i] = GCHandle.Alloc(data, GCHandleType.Pinned);

                var hdr = new WaveHdr
                {
                    lpData = _bufferHandles[i].AddrOfPinnedObject(),
                    dwBufferLength = BufferByteLength,
                    dwBytesRecorded = 0U,
                    dwUser = new IntPtr(i),
                    dwFlags = 0U,
                    dwLoops = 0U,
                    lpNext = IntPtr.Zero,
                    reserved = IntPtr.Zero
                };

                IntPtr hdrPtr = Marshal.AllocHGlobal((int)_headerSize);
                Marshal.StructureToPtr(hdr, hdrPtr, fDeleteOld: false);
                _headerPointers[i] = hdrPtr;

                uint prep = waveInPrepareHeader(_hWaveIn, hdrPtr, _headerSize);
                if (prep != MMSYSERR_NOERROR)
                {
                    throw new InvalidOperationException($"Unable to prepare microphone buffer (winmm error {prep}).");
                }
                uint add = waveInAddBuffer(_hWaveIn, hdrPtr, _headerSize);
                if (add != MMSYSERR_NOERROR)
                {
                    throw new InvalidOperationException($"Unable to queue microphone buffer (winmm error {add}).");
                }
            }
        }

        private void CleanupNativeAndStreamLocked(bool finalizeWav)
        {
            if (_hWaveIn != IntPtr.Zero)
            {
                try { waveInStop(_hWaveIn); } catch { }
                try { waveInReset(_hWaveIn); } catch { }

                if (_headerPointers != null)
                {
                    for (int i = 0; i < _headerPointers.Length; i++)
                    {
                        IntPtr hdrPtr = _headerPointers[i];
                        if (hdrPtr != IntPtr.Zero)
                        {
                            try { waveInUnprepareHeader(_hWaveIn, hdrPtr, _headerSize); } catch { }
                            Marshal.FreeHGlobal(hdrPtr);
                            _headerPointers[i] = IntPtr.Zero;
                        }
                    }
                }

                try { waveInClose(_hWaveIn); } catch { }
                _hWaveIn = IntPtr.Zero;
            }
            else if (_headerPointers != null)
            {
                for (int i = 0; i < _headerPointers.Length; i++)
                {
                    if (_headerPointers[i] != IntPtr.Zero)
                    {
                        Marshal.FreeHGlobal(_headerPointers[i]);
                        _headerPointers[i] = IntPtr.Zero;
                    }
                }
            }

            if (_bufferHandles != null)
            {
                for (int i = 0; i < _bufferHandles.Length; i++)
                {
                    if (_bufferHandles[i].IsAllocated)
                    {
                        _bufferHandles[i].Free();
                    }
                }
            }

            _buffers = null;
            _bufferHandles = null;
            _headerPointers = null;

            if (_outputStream != null)
            {
                try
                {
                    if (finalizeWav && _outputStream.CanSeek && _outputStream.CanWrite)
                    {
                        _outputStream.Seek(0L, SeekOrigin.Begin);
                        byte[] header = ModernVoicePcmMath.BuildWavHeader(_pcmBytesWritten);
                        _outputStream.Write(header, 0, header.Length);
                        _outputStream.Flush();
                    }
                }
                finally
                {
                    try { _outputStream.Dispose(); } catch { }
                    _outputStream = null;
                }
            }
        }

        private static List<ModernVoiceInputDeviceInfo> EnumerateInputDevices()
        {
            var result = new List<ModernVoiceInputDeviceInfo>();
            uint count;
            try
            {
                count = waveInGetNumDevs();
            }
            catch
            {
                return result;
            }

            uint capsSize = (uint)Marshal.SizeOf<WaveInCapsW>();
            for (uint i = 0U; i < count; i++)
            {
                var caps = new WaveInCapsW { szPname = string.Empty };
                string name = $"Microphone {i + 1}";
                int channels = 1;
                try
                {
                    if (waveInGetDevCapsW(new UIntPtr(i), ref caps, capsSize) == MMSYSERR_NOERROR)
                    {
                        if (!string.IsNullOrWhiteSpace(caps.szPname))
                        {
                            name = caps.szPname.Trim();
                        }
                        if (caps.wChannels > 0)
                        {
                            channels = caps.wChannels;
                        }
                    }
                }
                catch
                {
                    // Keep fallback label.
                }

                result.Add(new ModernVoiceInputDeviceInfo
                {
                    DeviceId = $"winmm:{i}",
                    DeviceIndex = (int)i,
                    Name = name,
                    Channels = channels,
                    IsDefault = i == 0U
                });
            }

            return result;
        }

        private static int ResolveDeviceIndex(List<ModernVoiceInputDeviceInfo> devices, string? preferredDeviceId)
        {
            if (devices.Count == 0) return -1;
            if (!string.IsNullOrWhiteSpace(preferredDeviceId))
            {
                string want = preferredDeviceId.Trim();
                foreach (ModernVoiceInputDeviceInfo dev in devices)
                {
                    if (string.Equals(dev.DeviceId, want, StringComparison.OrdinalIgnoreCase)
                        || string.Equals(dev.Name, want, StringComparison.OrdinalIgnoreCase))
                    {
                        return dev.DeviceIndex;
                    }
                }
            }
            return devices[0].DeviceIndex;
        }

        private static bool IsMicrophonePermissionDeniedInRegistry()
        {
            try
            {
                const string basePath = @"SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone";
                using (RegistryKey? micKey = Registry.CurrentUser.OpenSubKey(basePath))
                {
                    string? rootVal = micKey?.GetValue("Value") as string;
                    if (string.Equals(rootVal, "Deny", StringComparison.OrdinalIgnoreCase))
                    {
                        return true;
                    }
                }

                using (RegistryKey? nonPkgKey = Registry.CurrentUser.OpenSubKey(basePath + @"\NonPackaged"))
                {
                    string? nonPkgVal = nonPkgKey?.GetValue("Value") as string;
                    if (string.Equals(nonPkgVal, "Deny", StringComparison.OrdinalIgnoreCase))
                    {
                        return true;
                    }
                }
            }
            catch
            {
                // Registry privacy check is best-effort.
            }
            return false;
        }

        private static WaveFormatEx BuildDefaultWaveFormat()
        {
            ushort blockAlign = (ushort)(ModernVoicePcmMath.DefaultChannels * (ModernVoicePcmMath.DefaultBitsPerSample / 8));
            return new WaveFormatEx
            {
                wFormatTag = WAVE_FORMAT_PCM,
                nChannels = (ushort)ModernVoicePcmMath.DefaultChannels,
                nSamplesPerSec = (uint)ModernVoicePcmMath.DefaultSampleRateHz,
                nAvgBytesPerSec = (uint)(ModernVoicePcmMath.DefaultSampleRateHz * blockAlign),
                nBlockAlign = blockAlign,
                wBitsPerSample = (ushort)ModernVoicePcmMath.DefaultBitsPerSample,
                cbSize = 0
            };
        }

        private void TransitionState(ModernVoiceCaptureState nextState, string message)
        {
            ModernVoiceCaptureState prev;
            TimeSpan elapsed;
            lock (_syncLock)
            {
                prev = _state;
                _state = nextState;
                elapsed = _activeTimer.Elapsed;
            }
            RaiseStateChangedSafe(prev, nextState, elapsed, message);
        }

        private void RaiseStateChangedSafe(
            ModernVoiceCaptureState prev,
            ModernVoiceCaptureState next,
            TimeSpan elapsed,
            string message)
        {
            StateChanged?.Invoke(this, new ModernVoiceCaptureStateEventArgs(prev, next, elapsed, message));
        }

        private void ThrowIfDisposed()
        {
            if (_disposed)
            {
                throw new ObjectDisposedException(nameof(Win32WaveInAudioRecorder));
            }
        }
    }

    /// <summary>
}
