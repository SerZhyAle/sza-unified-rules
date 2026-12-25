Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Threading

''' <summary>
''' High-level result kind returned by FormVoiceRecorderOverlay when it closes.
''' </summary>
Public Enum VoiceOverlayOutcome
    Completed = 0
    Cancelled = 1
    TypeInstead = 2
    Failed = 3
End Enum

''' <summary>
''' Combined recording and transcription output from a single overlay capture session.
''' Always keeps PreservedAudioPath intact on completion even when transcription yields no text.
''' </summary>
Public Class VoiceOverlayResult
    Public Property Outcome As VoiceOverlayOutcome = VoiceOverlayOutcome.Cancelled
    Public Property Recording As VoiceRecordingResult
    Public Property Transcription As VoiceTranscriptionResult
    Public Property SelectedLanguage As VoiceLanguageMode = VoiceLanguageMode.Auto
    Public Property MicDiagnostic As VoiceMicDiagnostic
    Public Property ErrorMessage As String = ""

    Public ReadOnly Property HasAudio As Boolean
        Get
            Return Not String.IsNullOrWhiteSpace(PreservedAudioPath)
        End Get
    End Property

    Public ReadOnly Property PreservedAudioPath As String
        Get
            If Transcription IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(Transcription.PreservedAudioPath) Then
                Return Transcription.PreservedAudioPath
            End If
            If Recording IsNot Nothing AndAlso Recording.HasAudioFile Then
                Return Recording.WavPath
            End If
            Return ""
        End Get
    End Property
End Class

''' <summary>
''' Compact owned/floating desktop recording strip with live RMS/peak meter, pause-excluded elapsed timer,
''' language selector (Auto, Russian, Ukrainian, English), Pause/Resume/Cancel/Finish controls, transcribing
''' progress bar, and graceful inline microphone guidance with Windows Privacy Settings and Type Instead.
''' </summary>
Public Class FormVoiceRecorderOverlay
    Inherits Form

    ' WCAG AA (>= 4.5:1) Light and Dark color token pairs for badges, banners, and the level meter.
    Public Shared ReadOnly RecBadgeLightFore As Color = Color.FromArgb(164, 15, 25)
    Public Shared ReadOnly RecBadgeLightBack As Color = Color.FromArgb(255, 235, 238)
    Public Shared ReadOnly RecBadgeDarkFore As Color = Color.FromArgb(255, 198, 200)
    Public Shared ReadOnly RecBadgeDarkBack As Color = Color.FromArgb(92, 22, 28)

    Public Shared ReadOnly WarnBannerLightFore As Color = Color.FromArgb(124, 68, 0)
    Public Shared ReadOnly WarnBannerLightBack As Color = Color.FromArgb(255, 244, 214)
    Public Shared ReadOnly WarnBannerDarkFore As Color = Color.FromArgb(255, 224, 150)
    Public Shared ReadOnly WarnBannerDarkBack As Color = Color.FromArgb(78, 52, 10)

    Public Shared ReadOnly InfoBannerLightFore As Color = Color.FromArgb(9, 80, 168)
    Public Shared ReadOnly InfoBannerLightBack As Color = Color.FromArgb(228, 241, 255)
    Public Shared ReadOnly InfoBannerDarkFore As Color = Color.FromArgb(182, 220, 255)
    Public Shared ReadOnly InfoBannerDarkBack As Color = Color.FromArgb(20, 54, 92)

    Public Shared ReadOnly MeterFillLight As Color = Color.FromArgb(31, 136, 61)
    Public Shared ReadOnly MeterFillDark As Color = Color.FromArgb(63, 185, 80)
    Public Shared ReadOnly MeterPeakLight As Color = Color.FromArgb(164, 15, 25)
    Public Shared ReadOnly MeterPeakDark As Color = Color.FromArgb(255, 123, 114)
    Public Shared ReadOnly MeterTrackLight As Color = Color.FromArgb(228, 232, 238)
    Public Shared ReadOnly MeterTrackDark As Color = Color.FromArgb(38, 44, 54)

    Private Const ShortcutHintText As String = "Space: Pause/Resume - Enter: Finish - Esc: Cancel"
    Private Const InlineShortcutHintText As String = "Inline dictation (no ticket created) - Space: Pause/Resume - Enter: Finish - Esc: Cancel"

    Private ReadOnly _recorder As IVoiceAudioRecorder
    Private ReadOnly _ownsRecorder As Boolean
    Private ReadOnly _transcriptionEngine As IVoiceTranscriptionEngine
    Private ReadOnly _settings As VoiceSettingsData
    Private ReadOnly _inlineMode As Boolean

    Private ReadOnly _meterLock As New Object()
    Private _liveRms As Double = 0.0
    Private _livePeak As Double = 0.0
    Private _heldPeak As Double = 0.0
    Private _lastState As VoiceCaptureState = VoiceCaptureState.Idle
    Private _activeRecording As VoiceRecordingResult = Nothing
    Private _transcribeCts As CancellationTokenSource = Nothing
    Private _isTranscribing As Boolean = False
    Private _finalized As Boolean = False
    Private _themeSubscribed As Boolean = False
    Private _recorderSubscribed As Boolean = False
    Private _uiTimer As System.Windows.Forms.Timer

    Private tblMain As TableLayoutPanel
    Private tblHeader As TableLayoutPanel
    Private lblStatusBadge As Label
    Private lblTimer As Label
    Private lblLanguage As Label
    Private cmbLanguage As ComboBox
    Private tblMeter As TableLayoutPanel
    Private pnlLevelMeter As Panel
    Private lblLevelCue As Label
    Private pnlMicBanner As TableLayoutPanel
    Private lblMicGuidance As Label
    Private pnlMicActions As FlowLayoutPanel
    Private btnOpenMicSettings As Button
    Private btnRetryMic As Button
    Private btnTypeInstead As Button
    Private pnlTranscribing As TableLayoutPanel
    Private prgTranscribing As ProgressBar
    Private lblTranscribingStatus As Label
    Private pnlBottom As TableLayoutPanel
    Private lblShortcutHint As Label
    Private pnlButtons As FlowLayoutPanel
    Private btnCancel As Button
    Private btnPauseResume As Button
    Private btnFinish As Button
    Private tipDialog As ToolTip

    Public Property Result As New VoiceOverlayResult()

    Public Sub New(
        Optional recorder As IVoiceAudioRecorder = Nothing,
        Optional transcriptionEngine As IVoiceTranscriptionEngine = Nothing,
        Optional settings As VoiceSettingsData = Nothing,
        Optional inlineMode As Boolean = False)

        If recorder IsNot Nothing Then
            _recorder = recorder
            _ownsRecorder = False
        Else
            _recorder = New WaveInAudioRecorder()
            _ownsRecorder = True
        End If

        _transcriptionEngine = If(transcriptionEngine, New LocalSpeechTranscriptionService())
        _settings = If(settings IsNot Nothing, settings.Clone(), VoiceSettingsStore.Load())
        _inlineMode = inlineMode

        Result.SelectedLanguage = _settings.DefaultLanguage
        InitializeComponent()
    End Sub

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.Text = If(_inlineMode, "Voice Dictation", "Voice Recording")
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(660, 240)
        Me.MinimumSize = New Size(520, 210)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = False
        Me.TopMost = False
        Me.StartPosition = FormStartPosition.CenterParent
        Me.Font = New Font("Segoe UI", 9.0F)
        Me.KeyPreview = True
        Me.tipDialog = New ToolTip()

        tblMain = New TableLayoutPanel With {
            .Name = "tblMain",
            .Dock = DockStyle.Fill,
            .ColumnCount = 1,
            .RowCount = 5,
            .Padding = New Padding(14, 10, 14, 10)
        }
        tblMain.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))

        ' --- Row 0: Status badge, elapsed timer, and language selector ---
        tblHeader = New TableLayoutPanel With {
            .Name = "tblHeader",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .ColumnCount = 4,
            .RowCount = 1,
            .Margin = New Padding(0, 0, 0, 8)
        }
        tblHeader.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblHeader.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblHeader.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblHeader.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblHeader.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblStatusBadge = New Label With {
            .Name = "lblStatusBadge",
            .Text = "READY",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 8.5F, FontStyle.Bold),
            .Padding = New Padding(8, 4, 8, 4),
            .Margin = New Padding(0, 2, 10, 2),
            .Anchor = AnchorStyles.Left,
            .AccessibleName = "Recording status"
        }

        lblTimer = New Label With {
            .Name = "lblTimer",
            .Text = "00:00",
            .AutoSize = True,
            .Font = New Font("Consolas", 13.0F, FontStyle.Bold),
            .Margin = New Padding(0, 0, 12, 0),
            .Anchor = AnchorStyles.Left,
            .AccessibleName = "Elapsed recording time"
        }

        lblLanguage = New Label With {
            .Name = "lblLanguage",
            .Text = "&Language:",
            .AutoSize = True,
            .Margin = New Padding(0, 6, 6, 2),
            .Anchor = AnchorStyles.Right
        }

        cmbLanguage = New ComboBox With {
            .Name = "cmbLanguage",
            .DropDownStyle = ComboBoxStyle.DropDownList,
            .Width = 118,
            .Margin = New Padding(0, 2, 0, 2),
            .Anchor = AnchorStyles.Right,
            .AccessibleName = "Transcription language"
        }
        cmbLanguage.Items.AddRange({"Auto", "Russian", "Ukrainian", "English"})
        cmbLanguage.SelectedItem = VoiceMetadata.GetLanguageDisplayName(_settings.DefaultLanguage)
        If cmbLanguage.SelectedIndex < 0 Then cmbLanguage.SelectedIndex = 0
        AddHandler cmbLanguage.SelectedIndexChanged, AddressOf CmbLanguage_SelectedIndexChanged

        tblHeader.Controls.Add(lblStatusBadge, 0, 0)
        tblHeader.Controls.Add(lblTimer, 1, 0)
        tblHeader.Controls.Add(lblLanguage, 2, 0)
        tblHeader.Controls.Add(cmbLanguage, 3, 0)

        ' --- Row 1: Live audio level meter + non-color cue ---
        tblMeter = New TableLayoutPanel With {
            .Name = "tblMeter",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .ColumnCount = 2,
            .RowCount = 1,
            .Margin = New Padding(0, 0, 0, 8)
        }
        tblMeter.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblMeter.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblMeter.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        pnlLevelMeter = New Panel With {
            .Name = "pnlLevelMeter",
            .Dock = DockStyle.Fill,
            .Height = 22,
            .MinimumSize = New Size(140, 22),
            .Margin = New Padding(0, 2, 10, 2),
            .AccessibleName = "Live microphone audio level meter"
        }
        ThemeService.EnableDoubleBuffering(pnlLevelMeter)
        AddHandler pnlLevelMeter.Paint, AddressOf PnlLevelMeter_Paint

        lblLevelCue = New Label With {
            .Name = "lblLevelCue",
            .Text = FormatLevelCue(0.0, 0.0, VoiceCaptureState.Idle),
            .AutoSize = True,
            .Font = New Font("Consolas", 8.5F),
            .Margin = New Padding(0, 4, 0, 2),
            .Anchor = AnchorStyles.Right,
            .AccessibleName = "Audio level text cue"
        }

        tblMeter.Controls.Add(pnlLevelMeter, 0, 0)
        tblMeter.Controls.Add(lblLevelCue, 1, 0)

        ' --- Row 2: Inline mic-unavailable / permission-denied guidance banner ---
        pnlMicBanner = New TableLayoutPanel With {
            .Name = "pnlMicBanner",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .ColumnCount = 1,
            .RowCount = 2,
            .Padding = New Padding(10, 8, 10, 8),
            .Margin = New Padding(0, 0, 0, 8),
            .Visible = False
        }
        pnlMicBanner.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlMicBanner.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        pnlMicBanner.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblMicGuidance = New Label With {
            .Name = "lblMicGuidance",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(0, 0, 0, 6),
            .AccessibleName = "Microphone troubleshooting guidance"
        }

        pnlMicActions = New FlowLayoutPanel With {
            .Name = "pnlMicActions",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .WrapContents = True,
            .FlowDirection = FlowDirection.LeftToRight,
            .Margin = Padding.Empty,
            .Padding = Padding.Empty
        }

        btnOpenMicSettings = New Button With {
            .Name = "btnOpenMicSettings",
            .Text = "Open Windows Microphone Settings",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 30),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 8, 2),
            .AccessibleName = "Open Windows Microphone Settings"
        }
        tipDialog.SetToolTip(btnOpenMicSettings, VoiceMicDiagnostic.WindowsMicrophonePrivacyUri)
        AddHandler btnOpenMicSettings.Click, AddressOf BtnOpenMicSettings_Click

        btnRetryMic = New Button With {
            .Name = "btnRetryMic",
            .Text = "&Retry Microphone",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 30),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 8, 2),
            .AccessibleName = "Retry microphone detection"
        }
        AddHandler btnRetryMic.Click, AddressOf BtnRetryMic_Click

        btnTypeInstead = New Button With {
            .Name = "btnTypeInstead",
            .Text = "&Type Instead",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 30),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 0, 2),
            .AccessibleName = "Close voice recorder and type instead"
        }
        AddHandler btnTypeInstead.Click, AddressOf BtnTypeInstead_Click

        pnlMicActions.Controls.AddRange({btnOpenMicSettings, btnRetryMic, btnTypeInstead})
        pnlMicBanner.Controls.Add(lblMicGuidance, 0, 0)
        pnlMicBanner.Controls.Add(pnlMicActions, 0, 1)

        ' --- Row 3: Transcribing progress strip ---
        pnlTranscribing = New TableLayoutPanel With {
            .Name = "pnlTranscribing",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .ColumnCount = 2,
            .RowCount = 1,
            .Padding = New Padding(8, 6, 8, 6),
            .Margin = New Padding(0, 0, 0, 8),
            .Visible = False
        }
        pnlTranscribing.ColumnStyles.Add(New ColumnStyle(SizeType.Absolute, 140.0F))
        pnlTranscribing.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlTranscribing.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        prgTranscribing = New ProgressBar With {
            .Name = "prgTranscribing",
            .Style = ProgressBarStyle.Marquee,
            .MarqueeAnimationSpeed = 25,
            .Height = 16,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(0, 2, 10, 2),
            .AccessibleName = "Transcribing audio progress"
        }

        lblTranscribingStatus = New Label With {
            .Name = "lblTranscribingStatus",
            .Text = "Transcribing locally.. Original audio will be preserved.",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(0, 2, 0, 2),
            .AccessibleName = "Transcription progress message"
        }

        pnlTranscribing.Controls.Add(prgTranscribing, 0, 0)
        pnlTranscribing.Controls.Add(lblTranscribingStatus, 1, 0)

        ' --- Row 4: Shortcut hint and buttons ---
        pnlBottom = New TableLayoutPanel With {
            .Name = "pnlBottom",
            .Dock = DockStyle.Bottom,
            .AutoSize = True,
            .ColumnCount = 2,
            .RowCount = 1,
            .Margin = Padding.Empty,
            .Padding = New Padding(0, 4, 0, 0)
        }
        pnlBottom.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlBottom.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        pnlBottom.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblShortcutHint = New Label With {
            .Name = "lblShortcutHint",
            .Text = If(_inlineMode, InlineShortcutHintText, ShortcutHintText),
            .AutoSize = True,
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 8, 12, 2),
            .AccessibleName = "Keyboard shortcuts"
        }

        pnlButtons = New FlowLayoutPanel With {
            .Name = "pnlButtons",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .FlowDirection = FlowDirection.RightToLeft,
            .WrapContents = False,
            .Anchor = AnchorStyles.Right,
            .Margin = Padding.Empty,
            .Padding = Padding.Empty
        }

        btnFinish = New Button With {
            .Name = "btnFinish",
            .Text = "&Finish",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 2, 0, 0),
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .AccessibleName = "Finish recording and transcribe"
        }
        AddHandler btnFinish.Click, AddressOf BtnFinish_Click

        btnPauseResume = New Button With {
            .Name = "btnPauseResume",
            .Text = "&Pause",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 2, 8, 0),
            .AccessibleName = "Pause or resume recording"
        }
        AddHandler btnPauseResume.Click, AddressOf BtnPauseResume_Click

        btnCancel = New Button With {
            .Name = "btnCancel",
            .Text = "Cancel",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 2, 8, 0),
            .AccessibleName = "Cancel recording"
        }
        AddHandler btnCancel.Click, AddressOf BtnCancel_Click

        ' RightToLeft fills from the right: Finish rightmost, then Pause/Resume, then Cancel leftmost.
        pnlButtons.Controls.AddRange({btnFinish, btnPauseResume, btnCancel})
        pnlBottom.Controls.Add(lblShortcutHint, 0, 0)
        pnlBottom.Controls.Add(pnlButtons, 1, 0)

        tblMain.Controls.Add(tblHeader, 0, 0)
        tblMain.Controls.Add(tblMeter, 0, 1)
        tblMain.Controls.Add(pnlMicBanner, 0, 2)
        tblMain.Controls.Add(pnlTranscribing, 0, 3)
        tblMain.Controls.Add(pnlBottom, 0, 4)

        Me.Controls.Add(tblMain)

        _uiTimer = New System.Windows.Forms.Timer() With {.Interval = 100}
        AddHandler _uiTimer.Tick, AddressOf UiTimer_Tick

        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        UiState.ClampDialogToWorkingArea(Me)
        If Not _themeSubscribed Then
            AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = True
        End If
        If Not _recorderSubscribed Then
            AddHandler _recorder.LevelChanged, AddressOf OnRecorderLevelChanged
            AddHandler _recorder.StateChanged, AddressOf OnRecorderStateChanged
            _recorderSubscribed = True
        End If
        ApplyOverlayTheme()
        ProbeAndStartRecording()
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        If InvokeRequired Then
            Try
                BeginInvoke(Sub() ApplyOverlayTheme())
            Catch
            End Try
            Return
        End If
        ApplyOverlayTheme()
    End Sub

    Private Sub ApplyOverlayTheme()
        If IsDisposed Then Return
        ThemeService.ApplyTheme(Me)
        Dim p = ThemeService.Palette
        Dim dark = ThemeService.IsDark

        pnlBottom.BackColor = p.WindowBackground
        lblShortcutHint.ForeColor = p.TextMuted
        lblTimer.ForeColor = p.TextPrimary
        lblLevelCue.ForeColor = p.TextMuted
        lblLanguage.ForeColor = p.TextPrimary

        pnlMicBanner.BackColor = If(dark, WarnBannerDarkBack, WarnBannerLightBack)
        lblMicGuidance.ForeColor = If(dark, WarnBannerDarkFore, WarnBannerLightFore)
        pnlMicActions.BackColor = Color.Transparent

        pnlTranscribing.BackColor = If(dark, InfoBannerDarkBack, InfoBannerLightBack)
        lblTranscribingStatus.ForeColor = If(dark, InfoBannerDarkFore, InfoBannerLightFore)

        ' Emphasize Finish as primary action alongside ThemeService button rank styling.
        btnFinish.BackColor = p.Accent
        btnFinish.ForeColor = p.AccentText
        btnFinish.FlatAppearance.BorderColor = p.Accent
        btnFinish.FlatAppearance.MouseOverBackColor = p.AccentHover

        UpdateStatusBadgeVisual()
        pnlLevelMeter?.Invalidate()
    End Sub

    Private Sub UpdateStatusBadgeVisual()
        If lblStatusBadge Is Nothing Then Return
        Dim dark = ThemeService.IsDark
        Dim p = ThemeService.Palette

        If _isTranscribing Then
            lblStatusBadge.Text = "TRANSCRIBING.."
            lblStatusBadge.ForeColor = If(dark, InfoBannerDarkFore, InfoBannerLightFore)
            lblStatusBadge.BackColor = If(dark, InfoBannerDarkBack, InfoBannerLightBack)
            Return
        End If

        If pnlMicBanner IsNot Nothing AndAlso pnlMicBanner.Visible Then
            Dim diag = Result.MicDiagnostic
            Dim health = If(diag IsNot Nothing, diag.Health, VoiceMicHealth.NoMicrophone)
            Select Case health
                Case VoiceMicHealth.PermissionDenied
                    lblStatusBadge.Text = "MIC BLOCKED"
                Case VoiceMicHealth.DeviceBusy
                    lblStatusBadge.Text = "MIC BUSY"
                Case Else
                    lblStatusBadge.Text = "NO MIC"
            End Select
            lblStatusBadge.ForeColor = If(dark, WarnBannerDarkFore, WarnBannerLightFore)
            lblStatusBadge.BackColor = If(dark, WarnBannerDarkBack, WarnBannerLightBack)
            Return
        End If

        Select Case _lastState
            Case VoiceCaptureState.Recording
                lblStatusBadge.Text = "REC"
                lblStatusBadge.ForeColor = If(dark, RecBadgeDarkFore, RecBadgeLightFore)
                lblStatusBadge.BackColor = If(dark, RecBadgeDarkBack, RecBadgeLightBack)
            Case VoiceCaptureState.Paused
                lblStatusBadge.Text = "PAUSED"
                lblStatusBadge.ForeColor = If(dark, WarnBannerDarkFore, WarnBannerLightFore)
                lblStatusBadge.BackColor = If(dark, WarnBannerDarkBack, WarnBannerLightBack)
            Case VoiceCaptureState.Transcribing
                lblStatusBadge.Text = "TRANSCRIBING.."
                lblStatusBadge.ForeColor = If(dark, InfoBannerDarkFore, InfoBannerLightFore)
                lblStatusBadge.BackColor = If(dark, InfoBannerDarkBack, InfoBannerLightBack)
            Case VoiceCaptureState.Completed
                lblStatusBadge.Text = "DONE"
                lblStatusBadge.ForeColor = p.StatusSuccess
                lblStatusBadge.BackColor = p.SurfaceSunken
            Case VoiceCaptureState.Cancelled
                lblStatusBadge.Text = "CANCELLED"
                lblStatusBadge.ForeColor = p.TextMuted
                lblStatusBadge.BackColor = p.SurfaceSunken
            Case VoiceCaptureState.[Error]
                lblStatusBadge.Text = "ERROR"
                lblStatusBadge.ForeColor = If(dark, RecBadgeDarkFore, RecBadgeLightFore)
                lblStatusBadge.BackColor = If(dark, RecBadgeDarkBack, RecBadgeLightBack)
            Case Else
                lblStatusBadge.Text = "READY"
                lblStatusBadge.ForeColor = p.TextPrimary
                lblStatusBadge.BackColor = p.SurfaceSunken
        End Select
    End Sub

    Private Sub ProbeAndStartRecording()
        Dim diag As VoiceMicDiagnostic = Nothing
        Try
            diag = _recorder.ProbeMicrophoneHealth(_settings.SelectedDeviceId)
        Catch ex As Exception
            diag = New VoiceMicDiagnostic With {
                .Health = VoiceMicHealth.NoMicrophone,
                .GuidanceMessage = $"Microphone check failed: {ex.Message} Typing and file attachments keep working without blocking."
            }
        End Try

        Result.MicDiagnostic = diag
        If diag Is Nothing OrElse Not diag.IsReady Then
            ShowMicGuidanceBanner(If(diag, New VoiceMicDiagnostic With {
                .Health = VoiceMicHealth.NoMicrophone,
                .GuidanceMessage = VoiceMetadata.BuildMicGuidanceMessage(VoiceMicHealth.NoMicrophone)
            }))
            Return
        End If

        HideMicGuidanceBanner()
        Try
            _recorder.StartRecording(Nothing, _settings.SelectedDeviceId)
            _lastState = _recorder.State
            SyncControlsForState()
            _uiTimer.Start()
        Catch ex As Exception
            Dim fallbackDiag As New VoiceMicDiagnostic With {
                .Health = VoiceMicHealth.DeviceBusy,
                .GuidanceMessage = $"Could not start recording: {ex.Message} Typing and file attachments keep working without blocking.",
                .PrivacySettingsUri = VoiceMicDiagnostic.WindowsMicrophonePrivacyUri
            }
            Result.MicDiagnostic = fallbackDiag
            ShowMicGuidanceBanner(fallbackDiag)
        End Try
    End Sub

    Private Sub ShowMicGuidanceBanner(diag As VoiceMicDiagnostic)
        _uiTimer?.Stop()
        pnlMicBanner.Visible = True
        lblMicGuidance.Text = If(String.IsNullOrWhiteSpace(diag.GuidanceMessage),
                                 VoiceMetadata.BuildMicGuidanceMessage(diag.Health),
                                 diag.GuidanceMessage)
        btnOpenMicSettings.Visible = (diag.Health = VoiceMicHealth.PermissionDenied OrElse diag.Health = VoiceMicHealth.NoMicrophone)
        btnPauseResume.Enabled = False
        btnFinish.Enabled = False
        btnCancel.Enabled = True
        lblLevelCue.Text = FormatLevelCue(0.0, 0.0, VoiceCaptureState.[Error])
        UpdateStatusBadgeVisual()
        btnTypeInstead.Focus()
    End Sub

    Private Sub HideMicGuidanceBanner()
        pnlMicBanner.Visible = False
        UpdateStatusBadgeVisual()
    End Sub

    Private Sub SyncControlsForState()
        If IsDisposed Then Return
        If _isTranscribing Then
            pnlTranscribing.Visible = True
            cmbLanguage.Enabled = False
            btnPauseResume.Enabled = False
            btnFinish.Enabled = False
            btnCancel.Enabled = True
            UpdateStatusBadgeVisual()
            Return
        End If

        pnlTranscribing.Visible = False
        If pnlMicBanner.Visible Then
            btnPauseResume.Enabled = False
            btnFinish.Enabled = False
            btnCancel.Enabled = True
            UpdateStatusBadgeVisual()
            Return
        End If

        cmbLanguage.Enabled = True
        Select Case _lastState
            Case VoiceCaptureState.Recording
                btnPauseResume.Text = "&Pause"
                btnPauseResume.Enabled = True
                btnFinish.Enabled = True
                btnCancel.Enabled = True
            Case VoiceCaptureState.Paused
                btnPauseResume.Text = "&Resume"
                btnPauseResume.Enabled = True
                btnFinish.Enabled = True
                btnCancel.Enabled = True
            Case Else
                btnPauseResume.Text = "&Pause"
                btnPauseResume.Enabled = False
                btnFinish.Enabled = False
                btnCancel.Enabled = True
        End Select

        lblTimer.Text = FormatElapsed(_recorder.Elapsed)
        UpdateStatusBadgeVisual()
    End Sub

    Private Sub OnRecorderLevelChanged(sender As Object, e As VoiceAudioLevelEventArgs)
        If e Is Nothing Then Return
        SyncLock _meterLock
            _liveRms = e.RmsLevel
            _livePeak = e.PeakLevel
            If e.PeakLevel > _heldPeak Then
                _heldPeak = e.PeakLevel
            End If
        End SyncLock
    End Sub

    Private Sub OnRecorderStateChanged(sender As Object, e As VoiceCaptureStateEventArgs)
        If e Is Nothing OrElse IsDisposed Then Return
        If InvokeRequired Then
            Try
                BeginInvoke(Sub() ApplyStateUpdate(e.CurrentState))
            Catch
            End Try
            Return
        End If
        ApplyStateUpdate(e.CurrentState)
    End Sub

    Private Sub ApplyStateUpdate(newState As VoiceCaptureState)
        If IsDisposed Then Return
        _lastState = newState
        If newState = VoiceCaptureState.Paused Then
            _uiTimer.Stop()
        ElseIf newState = VoiceCaptureState.Recording AndAlso Not _isTranscribing Then
            _uiTimer.Start()
        End If
        SyncControlsForState()
        pnlLevelMeter?.Invalidate()
    End Sub

    Private Sub UiTimer_Tick(sender As Object, e As EventArgs)
        If IsDisposed OrElse _isTranscribing Then Return

        Dim rms As Double
        Dim peak As Double
        Dim held As Double
        SyncLock _meterLock
            rms = _liveRms
            peak = _livePeak
            _heldPeak = Math.Max(peak, _heldPeak * 0.92)
            held = _heldPeak
        End SyncLock

        lblTimer.Text = FormatElapsed(_recorder.Elapsed)
        lblLevelCue.Text = FormatLevelCue(rms, held, _lastState)
        pnlLevelMeter.Invalidate()
    End Sub

    Private Sub PnlLevelMeter_Paint(sender As Object, e As PaintEventArgs)
        Dim rect = pnlLevelMeter.ClientRectangle
        If rect.Width <= 2 OrElse rect.Height <= 2 Then Return

        Dim dark = ThemeService.IsDark
        Dim p = ThemeService.Palette
        Dim trackColor = If(dark, MeterTrackDark, MeterTrackLight)
        Dim fillColor = If(dark, MeterFillDark, MeterFillLight)
        Dim peakColor = If(dark, MeterPeakDark, MeterPeakLight)

        Dim rms As Double
        Dim held As Double
        SyncLock _meterLock
            rms = If(_lastState = VoiceCaptureState.Recording, _liveRms, 0.0)
            held = If(_lastState = VoiceCaptureState.Recording OrElse _lastState = VoiceCaptureState.Paused, _heldPeak, 0.0)
        End SyncLock

        Using trackBrush As New SolidBrush(trackColor)
            e.Graphics.FillRectangle(trackBrush, rect)
        End Using

        Dim innerW = Math.Max(1, rect.Width - 2)
        Dim fillW = CInt(Math.Round(innerW * Math.Max(0.0, Math.Min(1.0, rms))))
        If fillW > 0 Then
            Using fillBrush As New SolidBrush(fillColor)
                e.Graphics.FillRectangle(fillBrush, 1, 1, fillW, rect.Height - 2)
            End Using
        End If

        If held > 0.02 Then
            Dim peakX = 1 + CInt(Math.Round((innerW - 2) * Math.Max(0.0, Math.Min(1.0, held))))
            Using peakPen As New Pen(peakColor, 2.0F)
                e.Graphics.DrawLine(peakPen, peakX, 1, peakX, rect.Height - 2)
            End Using
        End If

        Using borderPen As New Pen(p.Border)
            e.Graphics.DrawRectangle(borderPen, 0, 0, rect.Width - 1, rect.Height - 1)
        End Using
    End Sub

    Private Sub CmbLanguage_SelectedIndexChanged(sender As Object, e As EventArgs)
        Dim selectedText = If(cmbLanguage.SelectedItem?.ToString(), "Auto")
        Result.SelectedLanguage = VoiceMetadata.ParseLanguageMode(selectedText)
    End Sub

    Private Sub BtnOpenMicSettings_Click(sender As Object, e As EventArgs)
        Try
            Process.Start(New ProcessStartInfo(VoiceMicDiagnostic.WindowsMicrophonePrivacyUri) With {
                .UseShellExecute = True
            })
        Catch ex As Exception
            lblMicGuidance.Text = $"Could not open Windows Settings ({VoiceMicDiagnostic.WindowsMicrophonePrivacyUri}): {ex.Message}"
        End Try
    End Sub

    Private Sub BtnRetryMic_Click(sender As Object, e As EventArgs)
        If _isTranscribing Then Return
        ProbeAndStartRecording()
    End Sub

    Private Sub BtnTypeInstead_Click(sender As Object, e As EventArgs)
        If _isTranscribing Then Return
        CancelActiveCaptureAndCleanup()
        _finalized = True
        Result.Outcome = VoiceOverlayOutcome.TypeInstead
        Me.DialogResult = DialogResult.Ignore
        Me.Close()
    End Sub

    Private Sub BtnPauseResume_Click(sender As Object, e As EventArgs)
        TogglePauseResume()
    End Sub

    Private Sub TogglePauseResume()
        If _isTranscribing OrElse pnlMicBanner.Visible Then Return
        Try
            If _lastState = VoiceCaptureState.Recording Then
                _recorder.Pause()
                _lastState = VoiceCaptureState.Paused
                _uiTimer.Stop()
            ElseIf _lastState = VoiceCaptureState.Paused Then
                _recorder.[Resume]()
                _lastState = VoiceCaptureState.Recording
                _uiTimer.Start()
            End If
            SyncControlsForState()
            pnlLevelMeter.Invalidate()
        Catch ex As Exception
            lblLevelCue.Text = $"State error: {ex.Message}"
        End Try
    End Sub

    Private Async Sub BtnFinish_Click(sender As Object, e As EventArgs)
        Await FinishAndTranscribeAsync()
    End Sub

    Private Async Function FinishAndTranscribeAsync() As Task
        If _isTranscribing OrElse pnlMicBanner.Visible Then Return
        If _lastState <> VoiceCaptureState.Recording AndAlso _lastState <> VoiceCaptureState.Paused Then Return

        _uiTimer.Stop()
        Dim rec As VoiceRecordingResult = Nothing
        Try
            rec = _recorder.Finish()
        Catch ex As Exception
            _finalized = True
            Result.Outcome = VoiceOverlayOutcome.Failed
            Result.ErrorMessage = ex.Message
            Me.DialogResult = DialogResult.Abort
            Me.Close()
            Return
        End Try

        _activeRecording = rec
        Result.Recording = rec
        _lastState = VoiceCaptureState.Transcribing
        _isTranscribing = True
        SyncControlsForState()

        _transcribeCts = New CancellationTokenSource()
        Dim lang = Result.SelectedLanguage
        Dim tr As VoiceTranscriptionResult = Nothing
        Dim cancelledDuringTranscribe = False

        Try
            Dim wavPath = If(rec IsNot Nothing, rec.WavPath, "")
            tr = Await _transcriptionEngine.TranscribeAsync(wavPath, lang, _settings, _transcribeCts.Token)
            If IsDisposed Then Return
        Catch ex As OperationCanceledException
            cancelledDuringTranscribe = True
        Catch ex As Exception
            If IsDisposed Then Return
            tr = New VoiceTranscriptionResult With {
                .Succeeded = False,
                .EngineKind = VoiceEngineKind.LocalOffline,
                .ErrorMessage = $"Transcription failed: {ex.Message} Original audio recording is preserved.",
                .PreservedAudioPath = If(rec IsNot Nothing, rec.WavPath, "")
            }
        End Try

        If IsDisposed Then Return

        If cancelledDuringTranscribe Then
            CancelActiveCaptureAndCleanup()
            _finalized = True
            Result.Outcome = VoiceOverlayOutcome.Cancelled
            Me.DialogResult = DialogResult.Cancel
            Me.Close()
            Return
        End If

        ' Guarantee original audio path stays preserved even when transcription fails or returns empty text.
        Dim preservedWav = If(rec IsNot Nothing, rec.WavPath, "")
        If tr Is Nothing Then
            tr = New VoiceTranscriptionResult With {
                .Succeeded = False,
                .EngineKind = VoiceEngineKind.LocalOffline,
                .ErrorMessage = "No transcript was returned. Original audio recording is preserved.",
                .PreservedAudioPath = preservedWav
            }
        ElseIf String.IsNullOrWhiteSpace(tr.PreservedAudioPath) Then
            tr.PreservedAudioPath = preservedWav
        End If

        _isTranscribing = False
        _finalized = True
        Result.Transcription = tr
        Result.Outcome = VoiceOverlayOutcome.Completed
        Me.DialogResult = DialogResult.OK
        Me.Close()
    End Function

    Private Sub BtnCancel_Click(sender As Object, e As EventArgs)
        CancelAndClose()
    End Sub

    Private Sub CancelAndClose()
        If _isTranscribing Then
            Try
                _transcribeCts?.Cancel()
            Catch
            End Try
            Return
        End If
        CancelActiveCaptureAndCleanup()
        _finalized = True
        Result.Outcome = VoiceOverlayOutcome.Cancelled
        Me.DialogResult = DialogResult.Cancel
        Me.Close()
    End Sub

    Private Sub CancelActiveCaptureAndCleanup()
        _uiTimer?.Stop()
        Dim candidatePath = ""
        Try
            candidatePath = _recorder.CurrentOutputPath
        Catch
        End Try
        If String.IsNullOrWhiteSpace(candidatePath) AndAlso _activeRecording IsNot Nothing Then
            candidatePath = _activeRecording.WavPath
        End If

        Try
            _recorder.Cancel()
        Catch
        End Try

        If Not String.IsNullOrWhiteSpace(candidatePath) Then
            Try
                VoiceSettingsStore.CleanupCancelledRecording(candidatePath)
            Catch
            End Try
        End If
    End Sub

    Protected Overrides Sub OnKeyDown(e As KeyEventArgs)
        Dim action = ResolveShortcutAction(e.KeyCode, _lastState, cmbLanguage IsNot Nothing AndAlso cmbLanguage.DroppedDown)
        Select Case action
            Case "TogglePause"
                e.Handled = True
                e.SuppressKeyPress = True
                TogglePauseResume()
                Return
            Case "Finish"
                e.Handled = True
                e.SuppressKeyPress = True
                Dim ignoreTask = FinishAndTranscribeAsync()
                Return
            Case "Cancel"
                e.Handled = True
                e.SuppressKeyPress = True
                CancelAndClose()
                Return
        End Select
        MyBase.OnKeyDown(e)
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        _uiTimer?.Stop()
        If Not _finalized Then
            CancelActiveCaptureAndCleanup()
            Result.Outcome = VoiceOverlayOutcome.Cancelled
        End If

        If _themeSubscribed Then
            RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = False
        End If
        If _recorderSubscribed Then
            RemoveHandler _recorder.LevelChanged, AddressOf OnRecorderLevelChanged
            RemoveHandler _recorder.StateChanged, AddressOf OnRecorderStateChanged
            _recorderSubscribed = False
        End If

        _uiTimer?.Dispose()
        _uiTimer = Nothing
        _transcribeCts?.Dispose()
        _transcribeCts = Nothing
        tipDialog?.Dispose()
        tipDialog = Nothing

        If _ownsRecorder Then
            Try
                _recorder.Dispose()
            Catch
            End Try
        End If

        MyBase.OnFormClosed(e)
    End Sub

    ''' <summary>Formats elapsed time as mm:ss (clamping negative spans to 00:00).</summary>
    Public Shared Function FormatElapsed(elapsed As TimeSpan) As String
        If elapsed < TimeSpan.Zero Then elapsed = TimeSpan.Zero
        Dim totalMinutes = CLng(Math.Floor(elapsed.TotalMinutes))
        Return String.Format(CultureInfo.InvariantCulture, "{0:00}:{1:00}", totalMinutes, elapsed.Seconds)
    End Function

    ''' <summary>Non-color textual level cue accompanying the painted audio meter.</summary>
    Public Shared Function FormatLevelCue(rmsLevel As Double, peakLevel As Double, state As VoiceCaptureState) As String
        Dim pct = CInt(Math.Round(Math.Max(0.0, Math.Min(1.0, rmsLevel)) * 100.0))
        Select Case state
            Case VoiceCaptureState.Paused
                Return $"Paused - peak {CInt(Math.Round(Math.Max(0.0, Math.Min(1.0, peakLevel)) * 100.0))}%"
            Case VoiceCaptureState.Transcribing
                Return "Processing.."
            Case VoiceCaptureState.[Error]
                Return "Mic unavailable"
            Case VoiceCaptureState.Recording
                If peakLevel >= 0.9 Then
                    Return $"PEAK {pct}% (loud)"
                ElseIf rmsLevel < 0.03 Then
                    Return $"Level {pct}% (quiet)"
                Else
                    Return $"Level {pct}% (active)"
                End If
            Case Else
                Return "Level 0% (idle)"
        End Select
    End Function

    ''' <summary>Maps Space, Enter, and Esc to overlay actions while avoiding hijacking an open dropdown.</summary>
    Public Shared Function ResolveShortcutAction(keyCode As Keys, state As VoiceCaptureState, isDropdownOpen As Boolean) As String
        If keyCode = Keys.Escape Then Return "Cancel"
        If isDropdownOpen Then Return ""
        If state = VoiceCaptureState.Recording OrElse state = VoiceCaptureState.Paused Then
            If keyCode = Keys.Space Then Return "TogglePause"
            If keyCode = Keys.Enter Then Return "Finish"
        End If
        Return ""
    End Function
End Class
