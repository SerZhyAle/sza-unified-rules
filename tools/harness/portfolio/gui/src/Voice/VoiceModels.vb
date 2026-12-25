Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Text.Json.Serialization
Imports System.Text.RegularExpressions

''' <summary>
''' Language hint selected for local offline or opt-in fallback voice transcription.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum VoiceLanguageMode
    Auto = 0
    Russian = 1
    Ukrainian = 2
    English = 3
End Enum

''' <summary>
''' Lifecycle states for an explicit user-triggered desktop voice capture session.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum VoiceCaptureState
    Idle = 0
    Recording = 1
    Paused = 2
    Transcribing = 3
    Completed = 4
    Cancelled = 5
    [Error] = 6
End Enum

''' <summary>
''' Speech-to-text engine category. Defaults strictly to LocalOffline.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum VoiceEngineKind
    LocalOffline = 0
    CloudFallback = 1
End Enum

''' <summary>
''' Diagnostic microphone readiness status returned before or during capture.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum VoiceMicHealth
    Ready = 0
    NoMicrophone = 1
    PermissionDenied = 2
    DeviceBusy = 3
End Enum

''' <summary>
''' Persisted voice capture and local STT settings stored outside repositories in voice-settings.json.
''' Carries zero credentials and defaults strictly to offline processing with audio preserved.
''' </summary>
Public Class VoiceSettingsData
    Public Property SchemaVersion As Integer = 1
    Public Property DefaultLanguage As VoiceLanguageMode = VoiceLanguageMode.Auto
    Public Property EngineKind As VoiceEngineKind = VoiceEngineKind.LocalOffline
    Public Property CloudFallbackEnabled As Boolean = False
    Public Property AlwaysAttachAudio As Boolean = True
    Public Property SelectedDeviceId As String = ""
    Public Property HotkeyEnabled As Boolean = False
    Public Property HotkeySpec As String = "Ctrl+Shift+V"
    Public Property LocalCliPath As String = ""
    Public Property LocalModelPath As String = ""
    Public Property UpdatedAtUtc As String = ""

    Public Shared Function CreateDefault() As VoiceSettingsData
        Return New VoiceSettingsData()
    End Function

    Public Function Clone() As VoiceSettingsData
        Return New VoiceSettingsData With {
            .SchemaVersion = SchemaVersion,
            .DefaultLanguage = DefaultLanguage,
            .EngineKind = EngineKind,
            .CloudFallbackEnabled = CloudFallbackEnabled,
            .AlwaysAttachAudio = AlwaysAttachAudio,
            .SelectedDeviceId = If(SelectedDeviceId, ""),
            .HotkeyEnabled = HotkeyEnabled,
            .HotkeySpec = If(String.IsNullOrWhiteSpace(HotkeySpec), "Ctrl+Shift+V", HotkeySpec.Trim()),
            .LocalCliPath = If(LocalCliPath, ""),
            .LocalModelPath = If(LocalModelPath, ""),
            .UpdatedAtUtc = If(UpdatedAtUtc, "")
        }
    End Function
End Class

''' <summary>
''' Outcome of a completed or cancelled PCM WAV recording session.
''' </summary>
Public Class VoiceRecordingResult
    Public Property WavPath As String = ""
    Public Property DurationSeconds As Double = 0.0
    Public Property SampleRateHz As Integer = 16000
    Public Property BitsPerSample As Integer = 16
    Public Property Channels As Integer = 1
    Public Property ByteLength As Long = 0
    Public Property PeakLevel As Double = 0.0
    Public Property State As VoiceCaptureState = VoiceCaptureState.Idle
    Public Property Cancelled As Boolean = False
    Public Property ErrorMessage As String = ""

    Public ReadOnly Property Duration As TimeSpan
        Get
            If DurationSeconds <= 0.0 OrElse Double.IsNaN(DurationSeconds) OrElse Double.IsInfinity(DurationSeconds) Then
                Return TimeSpan.Zero
            End If
            Return TimeSpan.FromSeconds(DurationSeconds)
        End Get
    End Property

    Public ReadOnly Property HasAudioFile As Boolean
        Get
            Return Not Cancelled AndAlso Not String.IsNullOrWhiteSpace(WavPath) AndAlso ByteLength > 44L
        End Get
    End Property

    Public Function Clone() As VoiceRecordingResult
        Return New VoiceRecordingResult With {
            .WavPath = If(WavPath, ""),
            .DurationSeconds = DurationSeconds,
            .SampleRateHz = SampleRateHz,
            .BitsPerSample = BitsPerSample,
            .Channels = Channels,
            .ByteLength = ByteLength,
            .PeakLevel = PeakLevel,
            .State = State,
            .Cancelled = Cancelled,
            .ErrorMessage = If(ErrorMessage, "")
        }
    End Function
End Class

''' <summary>
''' Outcome of speech-to-text transcription. Always preserves the original audio path so audio is never lost.
''' </summary>
Public Class VoiceTranscriptionResult
    Public Property VerbatimText As String = ""
    Public Property DetectedLanguage As String = ""
    Public Property EngineKind As VoiceEngineKind = VoiceEngineKind.LocalOffline
    Public Property EngineDetail As String = ""
    Public Property Succeeded As Boolean = False
    Public Property WarningMessage As String = ""
    Public Property ErrorMessage As String = ""
    Public Property PreservedAudioPath As String = ""

    Public ReadOnly Property HasText As Boolean
        Get
            Return Not String.IsNullOrWhiteSpace(VerbatimText)
        End Get
    End Property

    Public Function Clone() As VoiceTranscriptionResult
        Return New VoiceTranscriptionResult With {
            .VerbatimText = If(VerbatimText, ""),
            .DetectedLanguage = If(DetectedLanguage, ""),
            .EngineKind = EngineKind,
            .EngineDetail = If(EngineDetail, ""),
            .Succeeded = Succeeded,
            .WarningMessage = If(WarningMessage, ""),
            .ErrorMessage = If(ErrorMessage, ""),
            .PreservedAudioPath = If(PreservedAudioPath, "")
        }
    End Function
End Class

''' <summary>
''' Metadata describing a discovered Win32 waveform input device.
''' </summary>
Public Class VoiceInputDeviceInfo
    Public Property DeviceId As String = ""
    Public Property DeviceIndex As Integer = 0
    Public Property Name As String = ""
    Public Property Channels As Integer = 1
    Public Property IsDefault As Boolean = False

    Public Function Clone() As VoiceInputDeviceInfo
        Return New VoiceInputDeviceInfo With {
            .DeviceId = If(DeviceId, ""),
            .DeviceIndex = DeviceIndex,
            .Name = If(Name, ""),
            .Channels = Channels,
            .IsDefault = IsDefault
        }
    End Function

    Public Overrides Function ToString() As String
        Dim label = If(String.IsNullOrWhiteSpace(Name), $"Microphone {DeviceIndex + 1}", Name.Trim())
        If IsDefault Then Return $"{label} (default)"
        Return label
    End Function
End Class

''' <summary>
''' Microphone health report with plain-language novice guidance and Windows privacy settings URI.
''' </summary>
Public Class VoiceMicDiagnostic
    Public Const WindowsMicrophonePrivacyUri As String = "ms-settings:privacy-microphone"

    Public Property Health As VoiceMicHealth = VoiceMicHealth.NoMicrophone
    Public Property GuidanceMessage As String = ""
    Public Property PrivacySettingsUri As String = WindowsMicrophonePrivacyUri
    Public Property AvailableDevices As New List(Of VoiceInputDeviceInfo)()
    Public Property SelectedDeviceId As String = ""
    Public Property RawErrorCode As Integer = 0

    Public ReadOnly Property IsReady As Boolean
        Get
            Return Health = VoiceMicHealth.Ready
        End Get
    End Property

    Public Function Clone() As VoiceMicDiagnostic
        Dim copy As New VoiceMicDiagnostic With {
            .Health = Health,
            .GuidanceMessage = If(GuidanceMessage, ""),
            .PrivacySettingsUri = If(String.IsNullOrWhiteSpace(PrivacySettingsUri), WindowsMicrophonePrivacyUri, PrivacySettingsUri.Trim()),
            .AvailableDevices = New List(Of VoiceInputDeviceInfo)(),
            .SelectedDeviceId = If(SelectedDeviceId, ""),
            .RawErrorCode = RawErrorCode
        }
        If AvailableDevices IsNot Nothing Then
            For Each dev In AvailableDevices
                If dev IsNot Nothing Then copy.AvailableDevices.Add(dev.Clone())
            Next
        End If
        Return copy
    End Function
End Class

''' <summary>
''' Real-time RMS and peak audio level event payload normalized to 0.0..1.0.
''' </summary>
Public Class VoiceAudioLevelEventArgs
    Inherits EventArgs

    Public Sub New(rmsLevel As Double, peakLevel As Double, elapsed As TimeSpan, state As VoiceCaptureState)
        Me.RmsLevel = ClampLevel(rmsLevel)
        Me.PeakLevel = ClampLevel(peakLevel)
        Me.Elapsed = If(elapsed < TimeSpan.Zero, TimeSpan.Zero, elapsed)
        Me.State = state
    End Sub

    Public ReadOnly Property RmsLevel As Double
    Public ReadOnly Property PeakLevel As Double
    Public ReadOnly Property Elapsed As TimeSpan
    Public ReadOnly Property State As VoiceCaptureState

    Private Shared Function ClampLevel(value As Double) As Double
        If Double.IsNaN(value) OrElse Double.IsInfinity(value) Then Return 0.0
        If value < 0.0 Then Return 0.0
        If value > 1.0 Then Return 1.0
        Return value
    End Function
End Class

''' <summary>
''' Event payload emitted whenever VoiceCaptureState transitions.
''' </summary>
Public Class VoiceCaptureStateEventArgs
    Inherits EventArgs

    Public Sub New(previousState As VoiceCaptureState, currentState As VoiceCaptureState, elapsed As TimeSpan, Optional message As String = "")
        Me.PreviousState = previousState
        Me.CurrentState = currentState
        Me.Elapsed = If(elapsed < TimeSpan.Zero, TimeSpan.Zero, elapsed)
        Me.Message = If(message, "")
    End Sub

    Public ReadOnly Property PreviousState As VoiceCaptureState
    Public ReadOnly Property CurrentState As VoiceCaptureState
    Public ReadOnly Property Elapsed As TimeSpan
    Public ReadOnly Property Message As String
End Class

''' <summary>
''' Shared language codes, credential guards, and plain-language microphone diagnostic copy for Voice/.
''' </summary>
Public NotInheritable Class VoiceMetadata
    Private Shared ReadOnly SecretTokenRegex As New Regex(
        "(?i)(?:\b(?:[A-Z0-9_]*_)?(?:API_KEY|ACCESS_TOKEN|AUTH_TOKEN|CLIENT_SECRET|PRIVATE_KEY|PASSWORD)\s*[:=]\s*\S+|\bBEARER\s+[A-Za-z0-9\-._~+/]+=*|\bsk-[A-Za-z0-9_-]{12,}|\bghp_[A-Za-z0-9]{12,})",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Sub New()
    End Sub

    Public Shared Function ToLanguageCode(mode As VoiceLanguageMode) As String
        Select Case mode
            Case VoiceLanguageMode.Russian
                Return "ru"
            Case VoiceLanguageMode.Ukrainian
                Return "uk"
            Case VoiceLanguageMode.English
                Return "en"
            Case Else
                Return "auto"
        End Select
    End Function

    Public Shared Function ParseLanguageMode(raw As String) As VoiceLanguageMode
        If String.IsNullOrWhiteSpace(raw) Then Return VoiceLanguageMode.Auto
        Dim norm = raw.Trim().ToLowerInvariant()
        Select Case norm
            Case "ru", "ru-ru", "rus", "russian"
                Return VoiceLanguageMode.Russian
            Case "uk", "uk-ua", "ua", "ukr", "ukrainian"
                Return VoiceLanguageMode.Ukrainian
            Case "en", "en-us", "en-gb", "eng", "english"
                Return VoiceLanguageMode.English
            Case Else
                Return VoiceLanguageMode.Auto
        End Select
    End Function

    Public Shared Function GetLanguageDisplayName(mode As VoiceLanguageMode) As String
        Select Case mode
            Case VoiceLanguageMode.Russian
                Return "Russian"
            Case VoiceLanguageMode.Ukrainian
                Return "Ukrainian"
            Case VoiceLanguageMode.English
                Return "English"
            Case Else
                Return "Auto"
        End Select
    End Function

    Public Shared Function ContainsCredentialToken(value As String) As Boolean
        If String.IsNullOrWhiteSpace(value) Then Return False
        Return SecretTokenRegex.IsMatch(value)
    End Function

    Public Shared Sub AssertNoCredentialTokens(value As String, fieldName As String)
        If String.IsNullOrWhiteSpace(value) Then Return
        If ContainsCredentialToken(value) Then
            Dim label = If(String.IsNullOrWhiteSpace(fieldName), "voice setting", fieldName.Trim())
            Throw New ArgumentException($"Credentials or secret tokens are not allowed in {label}.", label)
        End If
    End Sub

    Public Shared Function BuildMicGuidanceMessage(health As VoiceMicHealth, Optional deviceName As String = "") As String
        Dim devLabel = If(String.IsNullOrWhiteSpace(deviceName), "your microphone", deviceName.Trim())
        Select Case health
            Case VoiceMicHealth.Ready
                Return $"Microphone ready: {devLabel}. Tap Record only when you want to dictate."
            Case VoiceMicHealth.NoMicrophone
                Return "No microphone was found. Connect a microphone or headset and try again. Typing and file attachments keep working without blocking."
            Case VoiceMicHealth.PermissionDenied
                Return $"Microphone access is blocked by Windows privacy settings. Open {VoiceMicDiagnostic.WindowsMicrophonePrivacyUri} to allow desktop apps to access the microphone. Typing and file attachments keep working without blocking."
            Case VoiceMicHealth.DeviceBusy
                Return $"Microphone ({devLabel}) is busy in another app or temporarily unavailable. Close the other audio app and try again. Typing and file attachments keep working without blocking."
            Case Else
                Return "Microphone status could not be verified. Typing and file attachments keep working without blocking."
        End Select
    End Function
End Class
