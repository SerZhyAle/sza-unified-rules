Option Explicit On
Option Strict On

Imports System.Diagnostics

''' <summary>
''' Payload emitted when the owner saves settings in FormVoiceSettings.
''' </summary>
Public Class VoiceSettingsSavedEventArgs
    Inherits EventArgs

    Public Property Settings As VoiceSettingsData
    Public Property GlobalHotkeyEnabled As Boolean = False
    Public Property HotkeySpec As String = VoiceHotkeyManager.DefaultHotkeySpec
End Class

''' <summary>
''' Compact settings dialog for PQShell voice dictation: default language, local offline CLI/model
''' paths with status check, always-attach original audio toggle, strictly opt-in cloud fallback
''' (off by default), and configurable in-app / optional global Windows dictation hotkey.
''' </summary>
Public Class FormVoiceSettings
    Inherits Form

    ' WCAG AA (>= 4.5:1) Light and Dark color token pairs for local status and hotkey conflict banners.
    Public Shared ReadOnly StatusOkLightFore As Color = Color.FromArgb(14, 92, 46)
    Public Shared ReadOnly StatusOkLightBack As Color = Color.FromArgb(228, 247, 235)
    Public Shared ReadOnly StatusOkDarkFore As Color = Color.FromArgb(174, 240, 196)
    Public Shared ReadOnly StatusOkDarkBack As Color = Color.FromArgb(22, 68, 40)

    Public Shared ReadOnly StatusWarnLightFore As Color = Color.FromArgb(124, 68, 0)
    Public Shared ReadOnly StatusWarnLightBack As Color = Color.FromArgb(255, 244, 214)
    Public Shared ReadOnly StatusWarnDarkFore As Color = Color.FromArgb(255, 224, 150)
    Public Shared ReadOnly StatusWarnDarkBack As Color = Color.FromArgb(78, 52, 10)

    Public Shared ReadOnly StatusErrorLightFore As Color = Color.FromArgb(156, 20, 32)
    Public Shared ReadOnly StatusErrorLightBack As Color = Color.FromArgb(255, 236, 238)
    Public Shared ReadOnly StatusErrorDarkFore As Color = Color.FromArgb(255, 198, 202)
    Public Shared ReadOnly StatusErrorDarkBack As Color = Color.FromArgb(92, 22, 30)

    Private ReadOnly _initialGlobalHotkeyEnabled As Boolean
    Private ReadOnly _initialHotkeySpec As String
    Private _loadedSettings As VoiceSettingsData = Nothing
    Private _localStatusIsWarning As Boolean = False
    Private _hotkeyStatusState As Integer = 0 ' 0 = neutral, 1 = ok, 2 = error/conflict
    Private _themeSubscribed As Boolean = False
    Private _tip As ToolTip = Nothing

    Private cmbLanguage As ComboBox
    Private txtCliPath As TextBox
    Private btnBrowseCli As Button
    Private txtModelPath As TextBox
    Private btnBrowseModel As Button
    Private btnCheckStatus As Button
    Private btnOpenMicPrivacy As Button
    Private lblLocalStatus As Label
    Private chkAlwaysAttachAudio As CheckBox
    Private chkCloudFallback As CheckBox
    Private lblCloudNote As Label
    Private txtHotkeySpec As TextBox
    Private btnResetHotkey As Button
    Private chkGlobalHotkey As CheckBox
    Private lblHotkeyStatus As Label
    Private btnCancel As Button
    Private btnSave As Button

    Public Event VoiceSettingsSaved As EventHandler(Of VoiceSettingsSavedEventArgs)

    Public Sub New(
        Optional globalHotkeyEnabled As Boolean = False,
        Optional hotkeySpec As String = VoiceHotkeyManager.DefaultHotkeySpec)

        _initialGlobalHotkeyEnabled = globalHotkeyEnabled
        _initialHotkeySpec = VoiceHotkeyManager.NormalizeHotkeySpec(hotkeySpec)
        InitializeComponent()
    End Sub

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.Text = "Voice Dictation Settings"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(640, 540)
        Me.MinimumSize = New Size(540, 460)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = True
        Me.StartPosition = FormStartPosition.CenterParent
        Me.Font = New Font("Segoe UI", 9.0F)
        Me.KeyPreview = True
        _tip = New ToolTip()

        Dim tblMain As New TableLayoutPanel With {
            .Name = "tblMain",
            .Dock = DockStyle.Fill,
            .Padding = New Padding(18, 14, 18, 10),
            .ColumnCount = 3,
            .RowCount = 11,
            .AutoScroll = True
        }
        tblMain.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblMain.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblMain.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        For i = 0 To 9
            tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        Next
        tblMain.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))

        ' Row 0: Default language
        Dim lblLanguage As New Label With {
            .Name = "lblLanguage",
            .Text = "Default &Language:",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 4, 14, 10)
        }
        cmbLanguage = New ComboBox With {
            .Name = "cmbLanguage",
            .DropDownStyle = ComboBoxStyle.DropDownList,
            .Anchor = AnchorStyles.Left Or AnchorStyles.Right,
            .Margin = New Padding(0, 0, 0, 10),
            .AccessibleName = "Default Dictation Language"
        }
        cmbLanguage.Items.AddRange({"Auto", "Russian", "Ukrainian", "English"})
        cmbLanguage.SelectedIndex = 0
        tblMain.Controls.Add(lblLanguage, 0, 0)
        tblMain.Controls.Add(cmbLanguage, 1, 0)
        tblMain.SetColumnSpan(cmbLanguage, 2)

        ' Row 1: Local offline CLI path
        Dim lblCliPath As New Label With {
            .Name = "lblCliPath",
            .Text = "Local &CLI Path:",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 4, 14, 8)
        }
        txtCliPath = New TextBox With {
            .Name = "txtCliPath",
            .Anchor = AnchorStyles.Left Or AnchorStyles.Right,
            .PlaceholderText = "Leave blank to auto-detect whisper-cli or vosk",
            .Margin = New Padding(0, 0, 8, 8),
            .AccessibleName = "Local Offline Speech CLI Path"
        }
        btnBrowseCli = New Button With {
            .Name = "btnBrowseCli",
            .Text = "Browse..",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 30),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 0, 8),
            .AccessibleName = "Browse Local Speech CLI"
        }
        AddHandler btnBrowseCli.Click, AddressOf BtnBrowseCli_Click
        tblMain.Controls.Add(lblCliPath, 0, 1)
        tblMain.Controls.Add(txtCliPath, 1, 1)
        tblMain.Controls.Add(btnBrowseCli, 2, 1)

        ' Row 2: Local offline model path
        Dim lblModelPath As New Label With {
            .Name = "lblModelPath",
            .Text = "Local &Model Path:",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 4, 14, 8)
        }
        txtModelPath = New TextBox With {
            .Name = "txtModelPath",
            .Anchor = AnchorStyles.Left Or AnchorStyles.Right,
            .PlaceholderText = "Leave blank to auto-detect offline model (.bin)",
            .Margin = New Padding(0, 0, 8, 8),
            .AccessibleName = "Local Offline Speech Model Path"
        }
        btnBrowseModel = New Button With {
            .Name = "btnBrowseModel",
            .Text = "Browse..",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 30),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 0, 8),
            .AccessibleName = "Browse Local Speech Model"
        }
        AddHandler btnBrowseModel.Click, AddressOf BtnBrowseModel_Click
        tblMain.Controls.Add(lblModelPath, 0, 2)
        tblMain.Controls.Add(txtModelPath, 1, 2)
        tblMain.Controls.Add(btnBrowseModel, 2, 2)

        ' Row 3: Status check actions
        Dim pnlStatusActions As New FlowLayoutPanel With {
            .Name = "pnlStatusActions",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .FlowDirection = FlowDirection.LeftToRight,
            .Margin = New Padding(0, 2, 0, 6)
        }
        btnCheckStatus = New Button With {
            .Name = "btnCheckStatus",
            .Text = "Check Local &Status",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 30),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 8, 4),
            .AccessibleName = "Check Local Speech and Microphone Status"
        }
        AddHandler btnCheckStatus.Click, Sub() RefreshLocalStatus()
        btnOpenMicPrivacy = New Button With {
            .Name = "btnOpenMicPrivacy",
            .Text = "Open Windows Microphone Settings",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 30),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 0, 4),
            .Visible = False,
            .AccessibleName = "Open Windows Microphone Settings"
        }
        _tip.SetToolTip(btnOpenMicPrivacy, VoiceMicDiagnostic.WindowsMicrophonePrivacyUri)
        AddHandler btnOpenMicPrivacy.Click, AddressOf BtnOpenMicPrivacy_Click
        pnlStatusActions.Controls.AddRange({btnCheckStatus, btnOpenMicPrivacy})
        tblMain.Controls.Add(pnlStatusActions, 1, 3)
        tblMain.SetColumnSpan(pnlStatusActions, 2)

        ' Row 4: Local status readout
        lblLocalStatus = New Label With {
            .Name = "lblLocalStatus",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .Padding = New Padding(10, 8, 10, 8),
            .Margin = New Padding(0, 0, 0, 12),
            .Text = "Checking local offline speech and microphone status..",
            .AccessibleName = "Local Offline Speech Status"
        }
        tblMain.Controls.Add(lblLocalStatus, 0, 4)
        tblMain.SetColumnSpan(lblLocalStatus, 3)

        ' Row 5: Always attach original audio toggle
        chkAlwaysAttachAudio = New CheckBox With {
            .Name = "chkAlwaysAttachAudio",
            .Text = "Always &attach original audio recording to voice tasks",
            .AutoSize = True,
            .Checked = True,
            .Margin = New Padding(0, 4, 0, 8),
            .AccessibleName = "Always attach original audio recording"
        }
        tblMain.Controls.Add(chkAlwaysAttachAudio, 0, 5)
        tblMain.SetColumnSpan(chkAlwaysAttachAudio, 3)

        ' Row 6: Opt-in cloud fallback (strictly off by default)
        chkCloudFallback = New CheckBox With {
            .Name = "chkCloudFallback",
            .Text = "Enable opt-in &cloud fallback if local transcription fails (off by default)",
            .AutoSize = True,
            .Checked = False,
            .Margin = New Padding(0, 2, 0, 2),
            .AccessibleName = "Enable opt-in cloud fallback"
        }
        tblMain.Controls.Add(chkCloudFallback, 0, 6)
        tblMain.SetColumnSpan(chkCloudFallback, 3)

        ' Row 7: Cloud privacy note
        lblCloudNote = New Label With {
            .Name = "lblCloudNote",
            .Text = "Audio stays local offline unless you turn this on. Original WAV clips remain attached either way.",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(20, 0, 0, 12)
        }
        tblMain.Controls.Add(lblCloudNote, 0, 7)
        tblMain.SetColumnSpan(lblCloudNote, 3)

        ' Row 8: Dictation hotkey config
        Dim lblHotkey As New Label With {
            .Name = "lblHotkey",
            .Text = "Dictation &Hotkey:",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 4, 14, 8)
        }
        txtHotkeySpec = New TextBox With {
            .Name = "txtHotkeySpec",
            .Anchor = AnchorStyles.Left Or AnchorStyles.Right,
            .Text = VoiceHotkeyManager.DefaultHotkeySpec,
            .PlaceholderText = VoiceHotkeyManager.DefaultHotkeySpec,
            .Margin = New Padding(0, 0, 8, 8),
            .AccessibleName = "Dictation Hotkey Combination"
        }
        btnResetHotkey = New Button With {
            .Name = "btnResetHotkey",
            .Text = "Reset default",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 30),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 0, 8),
            .AccessibleName = "Reset dictation hotkey to Ctrl+Shift+V"
        }
        AddHandler btnResetHotkey.Click, Sub()
                                             txtHotkeySpec.Text = VoiceHotkeyManager.DefaultHotkeySpec
                                             UpdateHotkeyHint()
                                         End Sub
        AddHandler txtHotkeySpec.TextChanged, Sub() UpdateHotkeyHint()
        tblMain.Controls.Add(lblHotkey, 0, 8)
        tblMain.Controls.Add(txtHotkeySpec, 1, 8)
        tblMain.Controls.Add(btnResetHotkey, 2, 8)

        ' Row 9: Global hotkey toggle (off by default)
        chkGlobalHotkey = New CheckBox With {
            .Name = "chkGlobalHotkey",
            .Text = "Enable &global Windows dictation hotkey (works outside PQShell; off by default)",
            .AutoSize = True,
            .Checked = False,
            .Margin = New Padding(0, 2, 0, 6),
            .AccessibleName = "Enable global Windows dictation hotkey"
        }
        AddHandler chkGlobalHotkey.CheckedChanged, Sub() UpdateHotkeyHint()
        tblMain.Controls.Add(chkGlobalHotkey, 0, 9)
        tblMain.SetColumnSpan(chkGlobalHotkey, 3)

        ' Row 10: Hotkey status / conflict reporting
        lblHotkeyStatus = New Label With {
            .Name = "lblHotkeyStatus",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .Padding = New Padding(10, 8, 10, 8),
            .Margin = New Padding(0, 0, 0, 6),
            .Text = "In-app hotkey works inside PQShell and its secondary windows. Global hotkey is off.",
            .AccessibleName = "Dictation Hotkey Status"
        }
        tblMain.Controls.Add(lblHotkeyStatus, 0, 10)
        tblMain.SetColumnSpan(lblHotkeyStatus, 3)

        ' Bottom action strip (Cancel left, Save rightmost per BUTTONS rule 4)
        Dim pnlBottom As New FlowLayoutPanel With {
            .Name = "pnlBottom",
            .Dock = DockStyle.Bottom,
            .Height = 52,
            .FlowDirection = FlowDirection.RightToLeft,
            .WrapContents = False,
            .Padding = New Padding(18, 8, 18, 10)
        }
        btnSave = New Button With {
            .Name = "btnSave",
            .Text = "&Save",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(14, 0, 14, 0),
            .Margin = New Padding(0, 0, 0, 0),
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .AccessibleName = "Save Voice Settings"
        }
        AddHandler btnSave.Click, AddressOf BtnSave_Click
        btnCancel = New Button With {
            .Name = "btnCancel",
            .Text = "Cancel",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 0, 8, 0),
            .AccessibleName = "Cancel Voice Settings"
        }
        AddHandler btnCancel.Click, AddressOf BtnCancel_Click
        pnlBottom.Controls.AddRange({btnSave, btnCancel})

        Me.Controls.Add(tblMain)
        Me.Controls.Add(pnlBottom)
        Me.AcceptButton = btnSave
        Me.CancelButton = btnCancel

        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        If Not WindowManager.TryRestoreWindowLayout(Me, WindowManager.KindVoiceSettings) Then
            UiState.ClampDialogToWorkingArea(Me)
        End If

        _loadedSettings = VoiceSettingsStore.Load()
        LoadFieldsFromSettings(_loadedSettings)

        If Not _themeSubscribed Then
            AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = True
        End If

        ApplyDialogTheme()
        RefreshLocalStatus()
        UpdateHotkeyHint()
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        If _themeSubscribed Then
            RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = False
        End If
        _tip?.Dispose()
        MyBase.OnFormClosed(e)
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If Not IsDisposed Then ApplyDialogTheme()
    End Sub

    Private Sub ApplyDialogTheme()
        ThemeService.ApplyTheme(Me)
        ApplyStatusColors()
    End Sub

    Private Sub ApplyStatusColors()
        Dim isDark = ThemeService.IsDark
        If lblLocalStatus IsNot Nothing Then
            If _localStatusIsWarning Then
                lblLocalStatus.ForeColor = If(isDark, StatusWarnDarkFore, StatusWarnLightFore)
                lblLocalStatus.BackColor = If(isDark, StatusWarnDarkBack, StatusWarnLightBack)
            Else
                lblLocalStatus.ForeColor = If(isDark, StatusOkDarkFore, StatusOkLightFore)
                lblLocalStatus.BackColor = If(isDark, StatusOkDarkBack, StatusOkLightBack)
            End If
        End If

        If lblHotkeyStatus IsNot Nothing Then
            Select Case _hotkeyStatusState
                Case 1
                    lblHotkeyStatus.ForeColor = If(isDark, StatusOkDarkFore, StatusOkLightFore)
                    lblHotkeyStatus.BackColor = If(isDark, StatusOkDarkBack, StatusOkLightBack)
                Case 2
                    lblHotkeyStatus.ForeColor = If(isDark, StatusErrorDarkFore, StatusErrorLightFore)
                    lblHotkeyStatus.BackColor = If(isDark, StatusErrorDarkBack, StatusErrorLightBack)
                Case Else
                    lblHotkeyStatus.ForeColor = ThemeService.Palette.TextSecondary
                    lblHotkeyStatus.BackColor = ThemeService.Palette.SurfaceSunken
            End Select
        End If

        If lblCloudNote IsNot Nothing Then
            lblCloudNote.ForeColor = ThemeService.Palette.TextSecondary
        End If
    End Sub

    Private Sub LoadFieldsFromSettings(data As VoiceSettingsData)
        Dim effective = If(data, VoiceSettingsData.CreateDefault())
        Dim langName = VoiceMetadata.GetLanguageDisplayName(effective.DefaultLanguage)
        Dim langIdx = cmbLanguage.Items.IndexOf(langName)
        cmbLanguage.SelectedIndex = If(langIdx >= 0, langIdx, 0)

        txtCliPath.Text = If(effective.LocalCliPath, "")
        txtModelPath.Text = If(effective.LocalModelPath, "")
        chkAlwaysAttachAudio.Checked = effective.AlwaysAttachAudio
        chkCloudFallback.Checked = effective.CloudFallbackEnabled

        Dim spec = If(Not String.IsNullOrWhiteSpace(_initialHotkeySpec), _initialHotkeySpec, effective.HotkeySpec)
        txtHotkeySpec.Text = VoiceHotkeyManager.NormalizeHotkeySpec(spec)
        chkGlobalHotkey.Checked = _initialGlobalHotkeyEnabled OrElse effective.HotkeyEnabled
    End Sub

    Public Sub SetHotkeyStatusMessage(message As String, isConflict As Boolean)
        If IsDisposed OrElse lblHotkeyStatus Is Nothing Then Return
        lblHotkeyStatus.Text = If(message, "").Trim()
        _hotkeyStatusState = If(isConflict, 2, 1)
        ApplyStatusColors()
    End Sub

    Private Sub UpdateHotkeyHint()
        If lblHotkeyStatus Is Nothing OrElse txtHotkeySpec Is Nothing Then Return
        Dim parsed As ParsedVoiceHotkey = Nothing
        If VoiceHotkeyManager.TryParseHotkeySpec(txtHotkeySpec.Text, parsed) Then
            lblHotkeyStatus.Text = If(chkGlobalHotkey IsNot Nothing AndAlso chkGlobalHotkey.Checked,
                                      $"Hotkey '{parsed.CanonicalSpec}' will be used in-app and registered globally on save.",
                                      $"In-app hotkey '{parsed.CanonicalSpec}' will work inside PQShell windows. Global hotkey is off.")
            _hotkeyStatusState = 0
        Else
            lblHotkeyStatus.Text = "Enter a valid hotkey with Ctrl, Alt, or Shift plus a key (for example Ctrl+Shift+V), or a function key (F1..F12)."
            _hotkeyStatusState = 2
        End If
        ApplyStatusColors()
    End Sub

    Private Sub RefreshLocalStatus()
        Dim probeSettings As New VoiceSettingsData With {
            .LocalCliPath = txtCliPath.Text.Trim(),
            .LocalModelPath = txtModelPath.Text.Trim(),
            .SelectedDeviceId = If(_loadedSettings IsNot Nothing, _loadedSettings.SelectedDeviceId, "")
        }

        Dim cliPath = LocalSpeechTranscriptionService.DiscoverLocalCli(probeSettings)
        Dim modelPath = If(cliPath.Length > 0, LocalSpeechTranscriptionService.DiscoverLocalModelPath(probeSettings, cliPath), "")

        Dim micDiag As VoiceMicDiagnostic = Nothing
        Try
            Using recorder As New WaveInAudioRecorder()
                micDiag = recorder.ProbeMicrophoneHealth(probeSettings.SelectedDeviceId)
            End Using
        Catch ex As Exception
            micDiag = New VoiceMicDiagnostic With {
                .Health = VoiceMicHealth.DeviceBusy,
                .GuidanceMessage = $"Could not probe microphone: {ex.Message}"
            }
        End Try

        Dim parts As New List(Of String)()
        If cliPath.Length > 0 Then
            parts.Add($"Offline CLI: {Path.GetFileName(cliPath)}")
            If modelPath.Length > 0 Then
                parts.Add($"Model: {Path.GetFileName(modelPath)}")
            Else
                parts.Add("Model: not found (Windows offline speech fallback available)")
            End If
        Else
            parts.Add("Offline CLI: not found (Windows offline speech fallback will be used)")
        End If

        If micDiag IsNot Nothing Then
            parts.Add($"Microphone: {micDiag.GuidanceMessage}")
            btnOpenMicPrivacy.Visible = (micDiag.Health = VoiceMicHealth.PermissionDenied OrElse micDiag.Health = VoiceMicHealth.NoMicrophone)
        End If

        _localStatusIsWarning = (micDiag Is Nothing OrElse Not micDiag.IsReady OrElse (cliPath.Length > 0 AndAlso modelPath.Length = 0))
        lblLocalStatus.Text = String.Join(Environment.NewLine, parts)
        ApplyStatusColors()
    End Sub

    Private Sub BtnBrowseCli_Click(sender As Object, e As EventArgs)
        Using dlg As New OpenFileDialog With {
            .Title = "Select local offline speech CLI executable",
            .Filter = "Executable files (*.exe)|*.exe|All files (*.*)|*.*",
            .CheckFileExists = True
        }
            If dlg.ShowDialog(Me) = DialogResult.OK Then
                txtCliPath.Text = dlg.FileName
                RefreshLocalStatus()
            End If
        End Using
    End Sub

    Private Sub BtnBrowseModel_Click(sender As Object, e As EventArgs)
        Using dlg As New OpenFileDialog With {
            .Title = "Select local offline speech model file",
            .Filter = "Model files (*.bin)|*.bin|All files (*.*)|*.*",
            .CheckFileExists = True
        }
            If dlg.ShowDialog(Me) = DialogResult.OK Then
                txtModelPath.Text = dlg.FileName
                RefreshLocalStatus()
            End If
        End Using
    End Sub

    Private Sub BtnOpenMicPrivacy_Click(sender As Object, e As EventArgs)
        Try
            Process.Start(New ProcessStartInfo(VoiceMicDiagnostic.WindowsMicrophonePrivacyUri) With {
                .UseShellExecute = True
            })
        Catch ex As Exception
            _localStatusIsWarning = True
            lblLocalStatus.Text = $"Could not open Windows Settings ({VoiceMicDiagnostic.WindowsMicrophonePrivacyUri}): {ex.Message}"
            ApplyStatusColors()
        End Try
    End Sub

    Private Sub BtnCancel_Click(sender As Object, e As EventArgs)
        If Me.Modal Then
            Me.DialogResult = DialogResult.Cancel
        Else
            Me.Close()
        End If
    End Sub

    Private Sub BtnSave_Click(sender As Object, e As EventArgs)
        Dim parsed As ParsedVoiceHotkey = Nothing
        If Not VoiceHotkeyManager.TryParseHotkeySpec(txtHotkeySpec.Text, parsed) Then
            _hotkeyStatusState = 2
            lblHotkeyStatus.Text = "Invalid dictation hotkey. Use modifiers like Ctrl+Shift+V or a function key (F1..F12)."
            ApplyStatusColors()
            txtHotkeySpec.Focus()
            Return
        End If

        Dim langMode = VoiceMetadata.ParseLanguageMode(If(cmbLanguage.SelectedItem?.ToString(), "Auto"))
        Dim updated As VoiceSettingsData = If(_loadedSettings IsNot Nothing, _loadedSettings.Clone(), VoiceSettingsData.CreateDefault())
        updated.DefaultLanguage = langMode
        updated.LocalCliPath = txtCliPath.Text.Trim()
        updated.LocalModelPath = txtModelPath.Text.Trim()
        updated.AlwaysAttachAudio = chkAlwaysAttachAudio.Checked
        updated.CloudFallbackEnabled = chkCloudFallback.Checked
        updated.EngineKind = VoiceEngineKind.LocalOffline
        updated.HotkeyEnabled = chkGlobalHotkey.Checked
        updated.HotkeySpec = parsed.CanonicalSpec

        Try
            VoiceSettingsStore.Save(updated)
            _loadedSettings = updated
        Catch ex As Exception
            _localStatusIsWarning = True
            lblLocalStatus.Text = $"Could not save voice settings: {ex.Message}"
            ApplyStatusColors()
            Return
        End Try

        RaiseEvent VoiceSettingsSaved(Me, New VoiceSettingsSavedEventArgs With {
            .Settings = updated,
            .GlobalHotkeyEnabled = chkGlobalHotkey.Checked,
            .HotkeySpec = parsed.CanonicalSpec
        })

        If Me.Modal Then
            Me.DialogResult = DialogResult.OK
        Else
            Me.Close()
        End If
    End Sub
End Class
