Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Runtime.InteropServices
Imports System.Threading
Imports Microsoft.Win32

''' <summary>
''' Contract for explicit user-triggered desktop PCM audio recording and microphone diagnostics.
''' </summary>
Public Interface IVoiceAudioRecorder
    Inherits IDisposable

    ReadOnly Property State As VoiceCaptureState
    ReadOnly Property Elapsed As TimeSpan
    ReadOnly Property CurrentOutputPath As String
    ReadOnly Property CurrentLevel As Double
    ReadOnly Property PeakLevel As Double

    Event LevelChanged As EventHandler(Of VoiceAudioLevelEventArgs)
    Event StateChanged As EventHandler(Of VoiceCaptureStateEventArgs)

    Function ProbeMicrophoneHealth(Optional preferredDeviceId As String = Nothing) As VoiceMicDiagnostic
    Sub StartRecording(Optional outputWavPath As String = Nothing, Optional preferredDeviceId As String = Nothing)
    Sub Pause()
    Sub [Resume]()
    Function Finish() As VoiceRecordingResult
    Sub Cancel()
End Interface

''' <summary>
''' Pure, testable math helpers for 16 kHz / 16-bit / mono PCM WAV encoding, RMS/peak levels,
''' pause-excluded elapsed duration, and Win32 MMRESULT microphone health mapping.
''' </summary>
Public NotInheritable Class VoicePcmAudioMath
    Public Const DefaultSampleRateHz As Integer = 16000
    Public Const DefaultBitsPerSample As Integer = 16
    Public Const DefaultChannels As Integer = 1
    Public Const WavHeaderByteLength As Integer = 44

    Private Sub New()
    End Sub

    Public Shared Function ComputeRmsLevel(pcmBytes As Byte(), byteCount As Integer) As Double
        If pcmBytes Is Nothing OrElse byteCount < 2 Then Return 0.0
        Dim usableBytes = Math.Min(byteCount, pcmBytes.Length)
        Dim sampleCount = usableBytes \ 2
        If sampleCount <= 0 Then Return 0.0

        Dim sumSquares As Double = 0.0
        For i = 0 To sampleCount - 1
            Dim sample As Short = BitConverter.ToInt16(pcmBytes, i * 2)
            Dim normalized As Double = CDbl(sample) / 32768.0
            sumSquares += normalized * normalized
        Next

        Dim rms = Math.Sqrt(sumSquares / CDbl(sampleCount))
        If Double.IsNaN(rms) OrElse Double.IsInfinity(rms) Then Return 0.0
        If rms < 0.0 Then Return 0.0
        If rms > 1.0 Then Return 1.0
        Return rms
    End Function

    Public Shared Function ComputePeakLevel(pcmBytes As Byte(), byteCount As Integer) As Double
        If pcmBytes Is Nothing OrElse byteCount < 2 Then Return 0.0
        Dim usableBytes = Math.Min(byteCount, pcmBytes.Length)
        Dim sampleCount = usableBytes \ 2
        If sampleCount <= 0 Then Return 0.0

        Dim maxAbs As Double = 0.0
        For i = 0 To sampleCount - 1
            Dim sample As Short = BitConverter.ToInt16(pcmBytes, i * 2)
            Dim magnitude As Double = Math.Abs(CDbl(sample)) / 32768.0
            If magnitude > maxAbs Then maxAbs = magnitude
        Next

        If maxAbs > 1.0 Then Return 1.0
        Return maxAbs
    End Function

    Public Shared Function BuildWavHeader(
        dataByteLength As Long,
        Optional sampleRateHz As Integer = DefaultSampleRateHz,
        Optional bitsPerSample As Integer = DefaultBitsPerSample,
        Optional channels As Integer = DefaultChannels) As Byte()

        If dataByteLength < 0L Then dataByteLength = 0L
        If sampleRateHz <= 0 Then sampleRateHz = DefaultSampleRateHz
        If bitsPerSample <= 0 Then bitsPerSample = DefaultBitsPerSample
        If channels <= 0 Then channels = DefaultChannels

        Dim safeDataLength As UInteger
        If dataByteLength > CLng(UInteger.MaxValue - 36UI) Then
            safeDataLength = UInteger.MaxValue - 36UI
        Else
            safeDataLength = CUInt(dataByteLength)
        End If

        Dim blockAlign As UShort = CUShort(channels * (bitsPerSample \ 8))
        Dim byteRate As UInteger = CUInt(sampleRateHz) * CUInt(blockAlign)
        Dim riffSize As UInteger = 36UI + safeDataLength

        Dim header(WavHeaderByteLength - 1) As Byte
        WriteAscii(header, 0, "RIFF")
        WriteUInt32LE(header, 4, riffSize)
        WriteAscii(header, 8, "WAVE")
        WriteAscii(header, 12, "fmt ")
        WriteUInt32LE(header, 16, 16UI)
        WriteUInt16LE(header, 20, 1US)
        WriteUInt16LE(header, 22, CUShort(channels))
        WriteUInt32LE(header, 24, CUInt(sampleRateHz))
        WriteUInt32LE(header, 28, byteRate)
        WriteUInt16LE(header, 32, blockAlign)
        WriteUInt16LE(header, 34, CUShort(bitsPerSample))
        WriteAscii(header, 36, "data")
        WriteUInt32LE(header, 40, safeDataLength)
        Return header
    End Function

    Public Shared Function ComputeDurationSeconds(
        dataByteLength As Long,
        Optional sampleRateHz As Integer = DefaultSampleRateHz,
        Optional bitsPerSample As Integer = DefaultBitsPerSample,
        Optional channels As Integer = DefaultChannels) As Double

        If dataByteLength <= 0L OrElse sampleRateHz <= 0 OrElse bitsPerSample <= 0 OrElse channels <= 0 Then
            Return 0.0
        End If
        Dim bytesPerSecond = CDbl(sampleRateHz) * CDbl(channels) * (CDbl(bitsPerSample) / 8.0)
        If bytesPerSecond <= 0.0 Then Return 0.0
        Return CDbl(dataByteLength) / bytesPerSecond
    End Function

    Public Shared Function ComputePauseExcludedDuration(segments As IEnumerable(Of KeyValuePair(Of TimeSpan, TimeSpan))) As TimeSpan
        If segments Is Nothing Then Return TimeSpan.Zero
        Dim totalTicks As Long = 0L
        For Each segment In segments
            Dim span = segment.Value - segment.Key
            If span > TimeSpan.Zero Then
                totalTicks += span.Ticks
            End If
        Next
        Return TimeSpan.FromTicks(totalTicks)
    End Function

    Public Shared Function MapWaveInErrorToMicHealth(mmResult As UInteger, deviceCount As Integer, privacyDenied As Boolean) As VoiceMicHealth
        If privacyDenied Then Return VoiceMicHealth.PermissionDenied
        If deviceCount <= 0 Then Return VoiceMicHealth.NoMicrophone
        If mmResult = 0UI Then Return VoiceMicHealth.Ready
        ' MMSYSERR_NODRIVER (6), MMSYSERR_BADDEVICEID (2) -> NoMicrophone
        If mmResult = 2UI OrElse mmResult = 6UI Then Return VoiceMicHealth.NoMicrophone
        ' MMSYSERR_ALLOCATED (4) -> DeviceBusy
        If mmResult = 4UI Then Return VoiceMicHealth.DeviceBusy
        Return VoiceMicHealth.DeviceBusy
    End Function

    Private Shared Sub WriteAscii(target As Byte(), offset As Integer, text As String)
        Dim raw = Encoding.ASCII.GetBytes(text)
        Buffer.BlockCopy(raw, 0, target, offset, raw.Length)
    End Sub

    Private Shared Sub WriteUInt16LE(target As Byte(), offset As Integer, value As UShort)
        Dim raw = BitConverter.GetBytes(value)
        Buffer.BlockCopy(raw, 0, target, offset, 2)
    End Sub

    Private Shared Sub WriteUInt32LE(target As Byte(), offset As Integer, value As UInteger)
        Dim raw = BitConverter.GetBytes(value)
        Buffer.BlockCopy(raw, 0, target, offset, 4)
    End Sub
End Class

''' <summary>
''' Win32 winmm.dll waveform audio recorder capturing 16 kHz / 16-bit / mono PCM WAV with real-time
''' RMS level reporting, pause-excluded elapsed timer, and non-blocking microphone health diagnostics.
''' Recording starts only on explicit StartRecording() calls (zero wake-word or background listening).
''' </summary>
Public Class WaveInAudioRecorder
    Implements IVoiceAudioRecorder

    Private Const BufferCount As Integer = 4
    Private Const BufferByteLength As Integer = 3200 ' 100 ms at 16 kHz, 16-bit, mono

    Private Const MMSYSERR_NOERROR As UInteger = 0UI
    Private Const WAVE_FORMAT_PCM As UShort = 1US
    Private Const WAVE_MAPPER As Integer = -1
    Private Const CALLBACK_FUNCTION As UInteger = &H30000UI
    Private Const WIM_DATA As UInteger = &H3C0UI

    Private Delegate Sub WaveInProc(
        hWaveIn As IntPtr,
        uMsg As UInteger,
        dwInstance As IntPtr,
        dwParam1 As IntPtr,
        dwParam2 As IntPtr)

    <StructLayout(LayoutKind.Sequential, Pack:=1)>
    Private Structure WaveFormatEx
        Public wFormatTag As UShort
        Public nChannels As UShort
        Public nSamplesPerSec As UInteger
        Public nAvgBytesPerSec As UInteger
        Public nBlockAlign As UShort
        Public wBitsPerSample As UShort
        Public cbSize As UShort
    End Structure

    <StructLayout(LayoutKind.Sequential)>
    Private Structure WaveHdr
        Public lpData As IntPtr
        Public dwBufferLength As UInteger
        Public dwBytesRecorded As UInteger
        Public dwUser As IntPtr
        Public dwFlags As UInteger
        Public dwLoops As UInteger
        Public lpNext As IntPtr
        Public reserved As IntPtr
    End Structure

    <StructLayout(LayoutKind.Sequential, CharSet:=CharSet.Unicode)>
    Private Structure WaveInCapsW
        Public wMid As UShort
        Public wPid As UShort
        Public vDriverVersion As UInteger
        <MarshalAs(UnmanagedType.ByValTStr, SizeConst:=32)>
        Public szPname As String
        Public dwFormats As UInteger
        Public wChannels As UShort
        Public wReserved1 As UShort
    End Structure

    <DllImport("winmm.dll")>
    Private Shared Function waveInGetNumDevs() As UInteger
    End Function

    <DllImport("winmm.dll", CharSet:=CharSet.Unicode)>
    Private Shared Function waveInGetDevCapsW(deviceId As UIntPtr, ByRef caps As WaveInCapsW, sizeOfCaps As UInteger) As UInteger
    End Function

    <DllImport("winmm.dll")>
    Private Shared Function waveInOpen(
        ByRef hWaveIn As IntPtr,
        deviceId As Integer,
        ByRef format As WaveFormatEx,
        callback As WaveInProc,
        instance As IntPtr,
        flags As UInteger) As UInteger
    End Function

    <DllImport("winmm.dll")>
    Private Shared Function waveInPrepareHeader(hWaveIn As IntPtr, waveHdr As IntPtr, sizeOfHeader As UInteger) As UInteger
    End Function

    <DllImport("winmm.dll")>
    Private Shared Function waveInAddBuffer(hWaveIn As IntPtr, waveHdr As IntPtr, sizeOfHeader As UInteger) As UInteger
    End Function

    <DllImport("winmm.dll")>
    Private Shared Function waveInStart(hWaveIn As IntPtr) As UInteger
    End Function

    <DllImport("winmm.dll")>
    Private Shared Function waveInStop(hWaveIn As IntPtr) As UInteger
    End Function

    <DllImport("winmm.dll")>
    Private Shared Function waveInReset(hWaveIn As IntPtr) As UInteger
    End Function

    <DllImport("winmm.dll")>
    Private Shared Function waveInUnprepareHeader(hWaveIn As IntPtr, waveHdr As IntPtr, sizeOfHeader As UInteger) As UInteger
    End Function

    <DllImport("winmm.dll")>
    Private Shared Function waveInClose(hWaveIn As IntPtr) As UInteger
    End Function

    Private ReadOnly _syncLock As New Object()
    Private ReadOnly _activeTimer As New Stopwatch()
    Private ReadOnly _waveInCallback As WaveInProc

    Private _state As VoiceCaptureState = VoiceCaptureState.Idle
    Private _disposed As Boolean = False
    Private _stopping As Boolean = False
    Private _hWaveIn As IntPtr = IntPtr.Zero
    Private _outputStream As FileStream = Nothing
    Private _currentOutputPath As String = ""
    Private _pcmBytesWritten As Long = 0L
    Private _currentLevel As Double = 0.0
    Private _peakLevel As Double = 0.0

    Private _buffers As Byte()() = Nothing
    Private _bufferHandles As GCHandle() = Nothing
    Private _headerPointers As IntPtr() = Nothing
    Private _headerSize As UInteger = CUInt(Marshal.SizeOf(GetType(WaveHdr)))

    Public Event LevelChanged As EventHandler(Of VoiceAudioLevelEventArgs) Implements IVoiceAudioRecorder.LevelChanged
    Public Event StateChanged As EventHandler(Of VoiceCaptureStateEventArgs) Implements IVoiceAudioRecorder.StateChanged

    Public Sub New()
        ' Hold a rooted delegate reference so GC never collects the Win32 callback while open.
        _waveInCallback = AddressOf OnWaveInCallback
    End Sub

    Public ReadOnly Property State As VoiceCaptureState Implements IVoiceAudioRecorder.State
        Get
            SyncLock _syncLock
                Return _state
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property Elapsed As TimeSpan Implements IVoiceAudioRecorder.Elapsed
        Get
            SyncLock _syncLock
                Return _activeTimer.Elapsed
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property CurrentOutputPath As String Implements IVoiceAudioRecorder.CurrentOutputPath
        Get
            SyncLock _syncLock
                Return _currentOutputPath
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property CurrentLevel As Double Implements IVoiceAudioRecorder.CurrentLevel
        Get
            SyncLock _syncLock
                Return _currentLevel
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property PeakLevel As Double Implements IVoiceAudioRecorder.PeakLevel
        Get
            SyncLock _syncLock
                Return _peakLevel
            End SyncLock
        End Get
    End Property

    Public Function ProbeMicrophoneHealth(Optional preferredDeviceId As String = Nothing) As VoiceMicDiagnostic Implements IVoiceAudioRecorder.ProbeMicrophoneHealth
        Dim diagnostic As New VoiceMicDiagnostic()
        Dim privacyDenied = IsMicrophonePermissionDeniedInRegistry()
        Dim devices = EnumerateInputDevices()
        diagnostic.AvailableDevices.AddRange(devices)

        Dim targetIndex = ResolveDeviceIndex(devices, preferredDeviceId)
        If devices.Count > 0 AndAlso targetIndex >= 0 AndAlso targetIndex < devices.Count Then
            diagnostic.SelectedDeviceId = devices(targetIndex).DeviceId
        End If

        Dim selectedName = If(
            devices.Count > 0 AndAlso targetIndex >= 0 AndAlso targetIndex < devices.Count,
            devices(targetIndex).Name,
            "")

        If privacyDenied Then
            diagnostic.Health = VoiceMicHealth.PermissionDenied
            diagnostic.GuidanceMessage = VoiceMetadata.BuildMicGuidanceMessage(VoiceMicHealth.PermissionDenied, selectedName)
            Return diagnostic
        End If

        If devices.Count = 0 Then
            diagnostic.Health = VoiceMicHealth.NoMicrophone
            diagnostic.GuidanceMessage = VoiceMetadata.BuildMicGuidanceMessage(VoiceMicHealth.NoMicrophone)
            Return diagnostic
        End If

        Dim probeHandle As IntPtr = IntPtr.Zero
        Dim format = BuildDefaultWaveFormat()
        Dim mmResult As UInteger = 0UI
        Try
            mmResult = waveInOpen(probeHandle, targetIndex, format, Nothing, IntPtr.Zero, 0UI)
            diagnostic.RawErrorCode = CInt(mmResult)
            If mmResult = MMSYSERR_NOERROR AndAlso probeHandle <> IntPtr.Zero Then
                waveInClose(probeHandle)
                probeHandle = IntPtr.Zero
            End If
        Catch ex As Exception
            diagnostic.RawErrorCode = -1
            diagnostic.Health = VoiceMicHealth.DeviceBusy
            diagnostic.GuidanceMessage = VoiceMetadata.BuildMicGuidanceMessage(VoiceMicHealth.DeviceBusy, selectedName)
            Return diagnostic
        Finally
            If probeHandle <> IntPtr.Zero Then
                Try
                    waveInClose(probeHandle)
                Catch
                End Try
            End If
        End Try

        diagnostic.Health = VoicePcmAudioMath.MapWaveInErrorToMicHealth(mmResult, devices.Count, privacyDenied)
        diagnostic.GuidanceMessage = VoiceMetadata.BuildMicGuidanceMessage(diagnostic.Health, selectedName)
        Return diagnostic
    End Function

    Public Sub StartRecording(Optional outputWavPath As String = Nothing, Optional preferredDeviceId As String = Nothing) Implements IVoiceAudioRecorder.StartRecording
        Dim previousState As VoiceCaptureState
        Dim diagnostic As VoiceMicDiagnostic = Nothing

        SyncLock _syncLock
            ThrowIfDisposed()
            If _state = VoiceCaptureState.Recording OrElse _state = VoiceCaptureState.Paused Then
                Throw New InvalidOperationException("A voice recording is already active.")
            End If
            previousState = _state
        End SyncLock

        diagnostic = ProbeMicrophoneHealth(preferredDeviceId)
        If Not diagnostic.IsReady Then
            TransitionState(VoiceCaptureState.[Error], diagnostic.GuidanceMessage)
            Throw New InvalidOperationException(diagnostic.GuidanceMessage)
        End If

        Dim targetPath = If(String.IsNullOrWhiteSpace(outputWavPath), VoiceSettingsStore.CreateRecordingPath(), Path.GetFullPath(outputWavPath.Trim()))
        Dim parentDir = Path.GetDirectoryName(targetPath)
        If Not String.IsNullOrEmpty(parentDir) AndAlso Not Directory.Exists(parentDir) Then
            FileDoCli.CreateDirectory(parentDir, permanent:=True)
        End If

        Dim devices = diagnostic.AvailableDevices
        Dim deviceIndex = ResolveDeviceIndex(devices, preferredDeviceId)
        Dim format = BuildDefaultWaveFormat()

        SyncLock _syncLock
            ThrowIfDisposed()
            _stopping = False
            _pcmBytesWritten = 0L
            _currentLevel = 0.0
            _peakLevel = 0.0
            _currentOutputPath = targetPath
            _activeTimer.Reset()

            Try
                _outputStream = New FileStream(targetPath, FileMode.Create, FileAccess.Write, FileShare.Read)
                Dim placeholderHeader = VoicePcmAudioMath.BuildWavHeader(0L)
                _outputStream.Write(placeholderHeader, 0, placeholderHeader.Length)

                Dim openResult = waveInOpen(_hWaveIn, deviceIndex, format, _waveInCallback, IntPtr.Zero, CALLBACK_FUNCTION)
                If openResult <> MMSYSERR_NOERROR OrElse _hWaveIn = IntPtr.Zero Then
                    Throw New InvalidOperationException(VoiceMetadata.BuildMicGuidanceMessage(
                        VoicePcmAudioMath.MapWaveInErrorToMicHealth(openResult, devices.Count, False)))
                End If

                AllocateAndQueueBuffersLocked()

                Dim startResult = waveInStart(_hWaveIn)
                If startResult <> MMSYSERR_NOERROR Then
                    Throw New InvalidOperationException($"Unable to start microphone capture (winmm error {startResult}).")
                End If

                _activeTimer.Start()
                _state = VoiceCaptureState.Recording
            Catch ex As Exception
                CleanupNativeAndStreamLocked(finalizeWav:=False)
                _state = VoiceCaptureState.[Error]
                RaiseStateChangedSafe(previousState, VoiceCaptureState.[Error], TimeSpan.Zero, ex.Message)
                Throw
            End Try
        End SyncLock

        RaiseStateChangedSafe(previousState, VoiceCaptureState.Recording, TimeSpan.Zero, "Recording started.")
    End Sub

    Public Sub Pause() Implements IVoiceAudioRecorder.Pause
        Dim changed = False
        Dim elapsedSnapshot As TimeSpan
        SyncLock _syncLock
            If _state = VoiceCaptureState.Recording Then
                _activeTimer.Stop()
                _state = VoiceCaptureState.Paused
                _currentLevel = 0.0
                elapsedSnapshot = _activeTimer.Elapsed
                changed = True
            End If
        End SyncLock
        If changed Then
            RaiseStateChangedSafe(VoiceCaptureState.Recording, VoiceCaptureState.Paused, elapsedSnapshot, "Recording paused.")
        End If
    End Sub

    Public Sub [Resume]() Implements IVoiceAudioRecorder.[Resume]
        Dim changed = False
        Dim elapsedSnapshot As TimeSpan
        SyncLock _syncLock
            If _state = VoiceCaptureState.Paused Then
                _activeTimer.Start()
                _state = VoiceCaptureState.Recording
                elapsedSnapshot = _activeTimer.Elapsed
                changed = True
            End If
        End SyncLock
        If changed Then
            RaiseStateChangedSafe(VoiceCaptureState.Paused, VoiceCaptureState.Recording, elapsedSnapshot, "Recording resumed.")
        End If
    End Sub

    Public Function Finish() As VoiceRecordingResult Implements IVoiceAudioRecorder.Finish
        Dim result As New VoiceRecordingResult()
        Dim previousState As VoiceCaptureState

        SyncLock _syncLock
            previousState = _state
            If _state <> VoiceCaptureState.Recording AndAlso _state <> VoiceCaptureState.Paused Then
                Return New VoiceRecordingResult With {
                    .WavPath = _currentOutputPath,
                    .State = _state,
                    .Cancelled = (_state = VoiceCaptureState.Cancelled),
                    .DurationSeconds = VoicePcmAudioMath.ComputeDurationSeconds(_pcmBytesWritten),
                    .ByteLength = If(_pcmBytesWritten > 0L, CLng(VoicePcmAudioMath.WavHeaderByteLength) + _pcmBytesWritten, 0L),
                    .PeakLevel = _peakLevel
                }
            End If

            _stopping = True
            _activeTimer.Stop()
            Dim elapsedSeconds = _activeTimer.Elapsed.TotalSeconds
            Dim writtenBytes = _pcmBytesWritten
            Dim capturedPath = _currentOutputPath
            Dim peak = _peakLevel

            CleanupNativeAndStreamLocked(finalizeWav:=True)

            _currentLevel = 0.0
            _state = VoiceCaptureState.Completed

            Dim durationByBytes = VoicePcmAudioMath.ComputeDurationSeconds(writtenBytes)
            result = New VoiceRecordingResult With {
                .WavPath = capturedPath,
                .DurationSeconds = If(elapsedSeconds > 0.0, elapsedSeconds, durationByBytes),
                .SampleRateHz = VoicePcmAudioMath.DefaultSampleRateHz,
                .BitsPerSample = VoicePcmAudioMath.DefaultBitsPerSample,
                .Channels = VoicePcmAudioMath.DefaultChannels,
                .ByteLength = CLng(VoicePcmAudioMath.WavHeaderByteLength) + writtenBytes,
                .PeakLevel = peak,
                .State = VoiceCaptureState.Completed,
                .Cancelled = False
            }
        End SyncLock

        RaiseStateChangedSafe(previousState, VoiceCaptureState.Completed, result.Duration, "Recording finished.")
        Return result
    End Function

    Public Sub Cancel() Implements IVoiceAudioRecorder.Cancel
        Dim previousState As VoiceCaptureState
        Dim pathToCleanup = ""

        SyncLock _syncLock
            previousState = _state
            If _state <> VoiceCaptureState.Recording AndAlso _state <> VoiceCaptureState.Paused AndAlso _state <> VoiceCaptureState.[Error] Then
                Return
            End If

            _stopping = True
            _activeTimer.Stop()
            pathToCleanup = _currentOutputPath

            CleanupNativeAndStreamLocked(finalizeWav:=False)

            _currentLevel = 0.0
            _peakLevel = 0.0
            _pcmBytesWritten = 0L
            _currentOutputPath = ""
            _state = VoiceCaptureState.Cancelled
        End SyncLock

        If Not String.IsNullOrWhiteSpace(pathToCleanup) Then
            VoiceSettingsStore.CleanupCancelledRecording(pathToCleanup)
        End If

        RaiseStateChangedSafe(previousState, VoiceCaptureState.Cancelled, TimeSpan.Zero, "Recording cancelled.")
    End Sub

    Private Sub OnWaveInCallback(hWaveIn As IntPtr, uMsg As UInteger, dwInstance As IntPtr, dwParam1 As IntPtr, dwParam2 As IntPtr)
        If uMsg <> WIM_DATA OrElse dwParam1 = IntPtr.Zero Then Return

        Dim header = Marshal.PtrToStructure(Of WaveHdr)(dwParam1)
        Dim bufferIndex = header.dwUser.ToInt32()
        Dim bytesRecorded = CInt(header.dwBytesRecorded)
        Dim chunkCopy As Byte() = Nothing

        If bytesRecorded > 0 AndAlso header.lpData <> IntPtr.Zero Then
            ReDim chunkCopy(bytesRecorded - 1)
            Marshal.Copy(header.lpData, chunkCopy, 0, bytesRecorded)
        End If

        ' Process PCM data and re-queue the buffer strictly off the Win32 waveInProc callback thread.
        ThreadPool.QueueUserWorkItem(
            Sub(stateObj As Object)
                ProcessCompletedBuffer(bufferIndex, chunkCopy)
            End Sub)
    End Sub

    Private Sub ProcessCompletedBuffer(bufferIndex As Integer, chunk As Byte())
        Dim levelEvent As VoiceAudioLevelEventArgs = Nothing

        SyncLock _syncLock
            If _disposed OrElse _stopping OrElse _hWaveIn = IntPtr.Zero Then Return

            If _state = VoiceCaptureState.Recording AndAlso chunk IsNot Nothing AndAlso chunk.Length > 0 Then
                If _outputStream IsNot Nothing AndAlso _outputStream.CanWrite Then
                    _outputStream.Write(chunk, 0, chunk.Length)
                    _pcmBytesWritten += CLng(chunk.Length)
                End If

                Dim rms = VoicePcmAudioMath.ComputeRmsLevel(chunk, chunk.Length)
                Dim peak = VoicePcmAudioMath.ComputePeakLevel(chunk, chunk.Length)
                _currentLevel = rms
                If peak > _peakLevel Then _peakLevel = peak
                levelEvent = New VoiceAudioLevelEventArgs(rms, peak, _activeTimer.Elapsed, _state)
            End If

            If Not _stopping AndAlso _headerPointers IsNot Nothing AndAlso bufferIndex >= 0 AndAlso bufferIndex < _headerPointers.Length Then
                Dim hdrPtr = _headerPointers(bufferIndex)
                If hdrPtr <> IntPtr.Zero Then
                    Dim hdr = Marshal.PtrToStructure(Of WaveHdr)(hdrPtr)
                    hdr.dwBytesRecorded = 0UI
                    hdr.dwFlags = hdr.dwFlags And Not 1UI
                    Marshal.StructureToPtr(hdr, hdrPtr, False)
                    waveInAddBuffer(_hWaveIn, hdrPtr, _headerSize)
                End If
            End If
        End SyncLock

        If levelEvent IsNot Nothing Then
            RaiseEvent LevelChanged(Me, levelEvent)
        End If
    End Sub

    Private Sub AllocateAndQueueBuffersLocked()
        ReDim _buffers(BufferCount - 1)
        ReDim _bufferHandles(BufferCount - 1)
        ReDim _headerPointers(BufferCount - 1)

        For i = 0 To BufferCount - 1
            Dim data(BufferByteLength - 1) As Byte
            _buffers(i) = data
            _bufferHandles(i) = GCHandle.Alloc(data, GCHandleType.Pinned)

            Dim hdr As New WaveHdr With {
                .lpData = _bufferHandles(i).AddrOfPinnedObject(),
                .dwBufferLength = CUInt(BufferByteLength),
                .dwBytesRecorded = 0UI,
                .dwUser = New IntPtr(i),
                .dwFlags = 0UI,
                .dwLoops = 0UI,
                .lpNext = IntPtr.Zero,
                .reserved = IntPtr.Zero
            }

            Dim hdrPtr = Marshal.AllocHGlobal(CInt(_headerSize))
            Marshal.StructureToPtr(hdr, hdrPtr, False)
            _headerPointers(i) = hdrPtr

            Dim prepResult = waveInPrepareHeader(_hWaveIn, hdrPtr, _headerSize)
            If prepResult <> MMSYSERR_NOERROR Then
                Throw New InvalidOperationException($"waveInPrepareHeader failed (winmm error {prepResult}).")
            End If

            Dim addResult = waveInAddBuffer(_hWaveIn, hdrPtr, _headerSize)
            If addResult <> MMSYSERR_NOERROR Then
                Throw New InvalidOperationException($"waveInAddBuffer failed (winmm error {addResult}).")
            End If
        Next
    End Sub

    Private Sub CleanupNativeAndStreamLocked(finalizeWav As Boolean)
        If _hWaveIn <> IntPtr.Zero Then
            Try
                waveInStop(_hWaveIn)
            Catch
            End Try
            Try
                waveInReset(_hWaveIn)
            Catch
            End Try
        End If

        If _headerPointers IsNot Nothing Then
            For i = 0 To _headerPointers.Length - 1
                Dim hdrPtr = _headerPointers(i)
                If hdrPtr <> IntPtr.Zero Then
                    If _hWaveIn <> IntPtr.Zero Then
                        Try
                            waveInUnprepareHeader(_hWaveIn, hdrPtr, _headerSize)
                        Catch
                        End Try
                    End If
                    Marshal.FreeHGlobal(hdrPtr)
                    _headerPointers(i) = IntPtr.Zero
                End If
            Next
        End If

        If _bufferHandles IsNot Nothing Then
            For i = 0 To _bufferHandles.Length - 1
                If _bufferHandles(i).IsAllocated Then
                    _bufferHandles(i).Free()
                End If
            Next
        End If

        If _hWaveIn <> IntPtr.Zero Then
            Try
                waveInClose(_hWaveIn)
            Catch
            End Try
            _hWaveIn = IntPtr.Zero
        End If

        If _outputStream IsNot Nothing Then
            Try
                If finalizeWav AndAlso _outputStream.CanSeek AndAlso _outputStream.CanWrite Then
                    Dim finalHeader = VoicePcmAudioMath.BuildWavHeader(_pcmBytesWritten)
                    _outputStream.Seek(0L, SeekOrigin.Begin)
                    _outputStream.Write(finalHeader, 0, finalHeader.Length)
                    _outputStream.Flush()
                End If
            Catch
            Finally
                Try
                    _outputStream.Dispose()
                Catch
                End Try
                _outputStream = Nothing
            End Try
        End If

        _buffers = Nothing
        _bufferHandles = Nothing
        _headerPointers = Nothing
    End Sub

    Private Shared Function BuildDefaultWaveFormat() As WaveFormatEx
        Dim blockAlign As UShort = CUShort(VoicePcmAudioMath.DefaultChannels * (VoicePcmAudioMath.DefaultBitsPerSample \ 8))
        Return New WaveFormatEx With {
            .wFormatTag = WAVE_FORMAT_PCM,
            .nChannels = CUShort(VoicePcmAudioMath.DefaultChannels),
            .nSamplesPerSec = CUInt(VoicePcmAudioMath.DefaultSampleRateHz),
            .nAvgBytesPerSec = CUInt(VoicePcmAudioMath.DefaultSampleRateHz) * CUInt(blockAlign),
            .nBlockAlign = blockAlign,
            .wBitsPerSample = CUShort(VoicePcmAudioMath.DefaultBitsPerSample),
            .cbSize = 0US
        }
    End Function

    Private Shared Function EnumerateInputDevices() As List(Of VoiceInputDeviceInfo)
        Dim list As New List(Of VoiceInputDeviceInfo)()
        Dim count As UInteger = 0UI
        Try
            count = waveInGetNumDevs()
        Catch
            Return list
        End Try

        For i As UInteger = 0UI To count - 1UI
            Dim caps As New WaveInCapsW()
            Dim capsSize = CUInt(Marshal.SizeOf(GetType(WaveInCapsW)))
            Dim rc = waveInGetDevCapsW(New UIntPtr(i), caps, capsSize)
            If rc <> MMSYSERR_NOERROR Then Continue For
            Dim name = If(caps.szPname, "").Trim()
            If name.Length = 0 Then name = $"Microphone {i + 1UI}"
            list.Add(New VoiceInputDeviceInfo With {
                .DeviceId = $"winmm:{i}",
                .DeviceIndex = CInt(i),
                .Name = name,
                .Channels = Math.Max(1, CInt(caps.wChannels)),
                .IsDefault = (i = 0UI)
            })
        Next
        Return list
    End Function

    Private Shared Function ResolveDeviceIndex(devices As List(Of VoiceInputDeviceInfo), preferredDeviceId As String) As Integer
        If devices Is Nothing OrElse devices.Count = 0 Then Return WAVE_MAPPER
        If String.IsNullOrWhiteSpace(preferredDeviceId) Then Return WAVE_MAPPER

        Dim target = preferredDeviceId.Trim()
        For Each dev In devices
            If String.Equals(dev.DeviceId, target, StringComparison.OrdinalIgnoreCase) OrElse
               String.Equals(dev.Name, target, StringComparison.OrdinalIgnoreCase) OrElse
               String.Equals(dev.DeviceIndex.ToString(CultureInfo.InvariantCulture), target, StringComparison.Ordinal) Then
                Return dev.DeviceIndex
            End If
        Next
        Return WAVE_MAPPER
    End Function

    Private Shared Function IsMicrophonePermissionDeniedInRegistry() As Boolean
        Const basePath As String = "SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone"
        Try
            Using key = Registry.CurrentUser.OpenSubKey(basePath)
                If key IsNot Nothing Then
                    Dim rootVal = Convert.ToString(key.GetValue("Value"), CultureInfo.InvariantCulture)
                    If String.Equals(rootVal, "Deny", StringComparison.OrdinalIgnoreCase) Then Return True
                End If
            End Using

            Using nonPackaged = Registry.CurrentUser.OpenSubKey(basePath & "\NonPackaged")
                If nonPackaged IsNot Nothing Then
                    Dim npVal = Convert.ToString(nonPackaged.GetValue("Value"), CultureInfo.InvariantCulture)
                    If String.Equals(npVal, "Deny", StringComparison.OrdinalIgnoreCase) Then Return True
                End If
            End Using
        Catch
            Return False
        End Try
        Return False
    End Function

    Private Sub TransitionState(newState As VoiceCaptureState, message As String)
        Dim previousState As VoiceCaptureState
        Dim elapsedSnapshot As TimeSpan
        SyncLock _syncLock
            previousState = _state
            _state = newState
            elapsedSnapshot = _activeTimer.Elapsed
        End SyncLock
        RaiseStateChangedSafe(previousState, newState, elapsedSnapshot, message)
    End Sub

    Private Sub RaiseStateChangedSafe(previousState As VoiceCaptureState, currentState As VoiceCaptureState, elapsed As TimeSpan, message As String)
        RaiseEvent StateChanged(Me, New VoiceCaptureStateEventArgs(previousState, currentState, elapsed, message))
    End Sub

    Private Sub ThrowIfDisposed()
        If _disposed Then Throw New ObjectDisposedException(NameOf(WaveInAudioRecorder))
    End Sub

    Protected Overridable Sub Dispose(disposing As Boolean)
        SyncLock _syncLock
            If _disposed Then Return
            _disposed = True
            _stopping = True
            _activeTimer.Stop()
            ' Preserve any Completed WAV file; only finalize if recording was still active.
            Dim finalizeActive = (_state = VoiceCaptureState.Recording OrElse _state = VoiceCaptureState.Paused)
            CleanupNativeAndStreamLocked(finalizeWav:=finalizeActive)
        End SyncLock
    End Sub

    Protected Overrides Sub Finalize()
        Dispose(False)
    End Sub

    Public Sub Dispose() Implements IDisposable.Dispose
        Dispose(True)
        GC.SuppressFinalize(Me)
    End Sub
End Class
