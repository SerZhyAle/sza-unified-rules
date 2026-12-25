Option Explicit On
Option Strict On

Imports System.Media
Imports System.Threading

''' <summary>
''' Why a preview stopped.
''' </summary>
Public Enum VoicePlaybackEndReason
    Completed = 0
    Stopped = 1
    Failed = 2
End Enum

Public Class VoicePlaybackStoppedEventArgs
    Inherits EventArgs

    Public Sub New(reason As VoicePlaybackEndReason, message As String)
        Me.Reason = reason
        Me.Message = If(message, "")
    End Sub

    Public ReadOnly Property Reason As VoicePlaybackEndReason
    Public ReadOnly Property Message As String
End Class

''' <summary>
''' Plays a recorded WAV clip inside the review and New Spec dialogs so the owner can hear what will be attached.
''' </summary>
Public Interface IVoiceAudioPreviewPlayer
    Inherits IDisposable

    ReadOnly Property IsPlaying As Boolean
    ReadOnly Property LastError As String
    Event PlaybackStopped As EventHandler(Of VoicePlaybackStoppedEventArgs)

    ''' <summary>Starts playing wavPath from the beginning (a clip already playing is stopped first).</summary>
    Function Play(wavPath As String) As Boolean
    Sub [Stop]()
End Interface

''' <summary>
''' BCL-only WAV preview (System.Media.SoundPlayer, no third-party DLL, no network). The clip is played on its own
''' background thread so the dialog never blocks, and Stop returns at once. The file is only read, never changed.
''' </summary>
Public Class VoiceAudioPreviewPlayer
    Implements IVoiceAudioPreviewPlayer

    Public Const MinimumWavBytes As Integer = 44

    Private ReadOnly _gate As New Object()
    Private _active As SoundPlayer
    Private _generation As Integer
    Private _playing As Boolean
    Private _disposed As Boolean
    Private _lastError As String = ""

    Public Event PlaybackStopped As EventHandler(Of VoicePlaybackStoppedEventArgs) Implements IVoiceAudioPreviewPlayer.PlaybackStopped

    Public ReadOnly Property IsPlaying As Boolean Implements IVoiceAudioPreviewPlayer.IsPlaying
        Get
            SyncLock _gate
                Return _playing
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property LastError As String Implements IVoiceAudioPreviewPlayer.LastError
        Get
            SyncLock _gate
                Return _lastError
            End SyncLock
        End Get
    End Property

    ''' <summary>Empty when wavPath is a readable RIFF/WAVE file, else the reason in plain language.</summary>
    Public Shared Function ValidateWavFile(wavPath As String) As String
        If String.IsNullOrWhiteSpace(wavPath) Then Return "No recording to play."
        If Not String.Equals(Path.GetExtension(wavPath), ".wav", StringComparison.OrdinalIgnoreCase) Then
            Return "Only WAV recordings can be played here."
        End If
        If Not File.Exists(wavPath) Then Return "The recording file was not found."
        Try
            Using fs As New FileStream(wavPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite Or FileShare.Delete)
                If fs.Length < MinimumWavBytes Then Return "The recording is empty."
                Dim head(11) As Byte
                Dim read = fs.Read(head, 0, head.Length)
                If read < head.Length Then Return "The recording is not a valid WAV file."
                Dim riff = Encoding.ASCII.GetString(head, 0, 4)
                Dim wave = Encoding.ASCII.GetString(head, 8, 4)
                If riff <> "RIFF" OrElse wave <> "WAVE" Then Return "The recording is not a valid WAV file."
            End Using
        Catch ex As Exception
            Return "The recording cannot be read: " & ex.Message
        End Try
        Return ""
    End Function

    Public Function Play(wavPath As String) As Boolean Implements IVoiceAudioPreviewPlayer.Play
        Dim problem = ValidateWavFile(wavPath)
        Dim player As SoundPlayer = Nothing
        Dim gen As Integer
        Dim stoppedBefore As SoundPlayer = Nothing
        SyncLock _gate
            If _disposed Then
                _lastError = "The player is closed."
                Return False
            End If
            If problem.Length > 0 Then
                _lastError = problem
                Return False
            End If
            stoppedBefore = _active
            _active = Nothing
            _generation += 1
            gen = _generation
            Try
                player = New SoundPlayer(wavPath)
            Catch ex As Exception
                _playing = False
                _lastError = "The recording cannot be opened: " & ex.Message
                Return False
            End Try
            _active = player
            _playing = True
            _lastError = ""
        End SyncLock

        SafeStop(stoppedBefore)
        Dim worker As New Thread(Sub() RunPlayback(player, gen)) With {
            .IsBackground = True,
            .Name = "PQShellVoicePreview"
        }
        worker.Start()
        Return True
    End Function

    Private Sub RunPlayback(player As SoundPlayer, gen As Integer)
        Dim failure As String = ""
        Try
            player.PlaySync()
        Catch ex As Exception
            failure = ex.Message
        End Try

        Dim owner As Boolean
        SyncLock _gate
            owner = (gen = _generation)
            If owner Then
                _playing = False
                _active = Nothing
                If failure.Length > 0 Then _lastError = failure
            End If
        End SyncLock
        Try
            player.Dispose()
        Catch
        End Try
        If owner Then
            If failure.Length > 0 Then
                RaiseEvent PlaybackStopped(Me, New VoicePlaybackStoppedEventArgs(VoicePlaybackEndReason.Failed, failure))
            Else
                RaiseEvent PlaybackStopped(Me, New VoicePlaybackStoppedEventArgs(VoicePlaybackEndReason.Completed, ""))
            End If
        End If
    End Sub

    Public Sub [Stop]() Implements IVoiceAudioPreviewPlayer.[Stop]
        Dim player As SoundPlayer = Nothing
        Dim wasPlaying As Boolean
        SyncLock _gate
            player = _active
            wasPlaying = _playing
            _active = Nothing
            _playing = False
            _generation += 1
        End SyncLock
        SafeStop(player)
        If wasPlaying Then
            RaiseEvent PlaybackStopped(Me, New VoicePlaybackStoppedEventArgs(VoicePlaybackEndReason.Stopped, ""))
        End If
    End Sub

    Private Shared Sub SafeStop(player As SoundPlayer)
        If player Is Nothing Then Return
        Try
            player.Stop()
        Catch
        End Try
    End Sub

    Public Sub Dispose() Implements IDisposable.Dispose
        Dim player As SoundPlayer = Nothing
        SyncLock _gate
            If _disposed Then Return
            _disposed = True
            player = _active
            _active = Nothing
            _playing = False
            _generation += 1
        End SyncLock
        SafeStop(player)
    End Sub
End Class
