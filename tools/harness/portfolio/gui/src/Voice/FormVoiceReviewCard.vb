Option Explicit On
Option Strict On

Imports System.Globalization

''' <summary>
''' Action selected by the owner on the quick editable voice review card.
''' </summary>
Public Enum VoiceReviewAction
    Cancel = 0
    CreateTask = 1
    CreateAndRecordNext = 2
    OpenInNewSpec = 3
End Enum

''' <summary>
''' Structured output returned when FormVoiceReviewCard closes.
''' </summary>
Public Class VoiceReviewCardResult
    Public Property Action As VoiceReviewAction = VoiceReviewAction.Cancel
    Public Property SubmissionRequest As VoiceTaskSubmissionRequest
    Public Property SubmissionResult As VoiceTaskSubmissionResult
    Public Property EditedTranscript As String = ""
    Public Property SelectedProjectKey As String = ""
    Public Property SelectedTaskType As VoiceTaskType = VoiceTaskType.Feature
    Public Property PinToTop As Boolean = False
    Public Property WavPath As String = ""
    Public Property ExtraAttachments As New List(Of String)()
End Class

''' <summary>
''' Quick 1-second editable review card shown after PC voice recording completes.
''' Displays verbatim editable transcript, playable original audio clip bar, pre-selected Target Project
''' with routing hint badge, Task Type, Pin to top, compact Add file../Paste image strip, Draft-only
''' release-phrase warning banner, and Create Task / Create &amp; Record Next / Open in New Spec.. / Cancel.
''' </summary>
Public Class FormVoiceReviewCard
    Inherits Form

    Private Class ExtraAttachmentItem
        Public ReadOnly Property FilePath As String
        Public ReadOnly Property IsPasted As Boolean
        Public ReadOnly Property DisplayName As String

        Public Sub New(filePath As String, isPasted As Boolean)
            Me.FilePath = filePath
            Me.IsPasted = isPasted
            Dim fileName = Path.GetFileName(filePath)
            If String.IsNullOrEmpty(fileName) Then fileName = filePath
            Me.DisplayName = If(isPasted, $"{fileName} (pasted)", fileName)
        End Sub

        Public Overrides Function ToString() As String
            Return DisplayName
        End Function
    End Class

    ' WCAG AA (>= 4.5:1) Light and Dark color token pairs for hint badges and the Draft-only warning banner.
    Public Shared ReadOnly HintBadgeLightFore As Color = Color.FromArgb(14, 92, 46)
    Public Shared ReadOnly HintBadgeLightBack As Color = Color.FromArgb(228, 247, 235)
    Public Shared ReadOnly HintBadgeDarkFore As Color = Color.FromArgb(174, 240, 196)
    Public Shared ReadOnly HintBadgeDarkBack As Color = Color.FromArgb(22, 68, 40)

    Public Shared ReadOnly AmbigBadgeLightFore As Color = Color.FromArgb(124, 68, 0)
    Public Shared ReadOnly AmbigBadgeLightBack As Color = Color.FromArgb(255, 244, 214)
    Public Shared ReadOnly AmbigBadgeDarkFore As Color = Color.FromArgb(255, 224, 150)
    Public Shared ReadOnly AmbigBadgeDarkBack As Color = Color.FromArgb(78, 52, 10)

    Public Shared ReadOnly ReleaseWarnLightFore As Color = Color.FromArgb(156, 20, 32)
    Public Shared ReadOnly ReleaseWarnLightBack As Color = Color.FromArgb(255, 236, 238)
    Public Shared ReadOnly ReleaseWarnDarkFore As Color = Color.FromArgb(255, 198, 202)
    Public Shared ReadOnly ReleaseWarnDarkBack As Color = Color.FromArgb(92, 22, 30)

    Private Const AutoAttachAudioNote As String = "Original audio clip will be attached automatically"
    Private Const ReleaseWarningText As String =
        "Release or publish phrasing detected. This will be filed as a Draft only - nothing will be released, tagged, or published from voice."

    Private ReadOnly _recording As VoiceRecordingResult
    Private ReadOnly _transcription As VoiceTranscriptionResult
    Private ReadOnly _routingHint As VoiceRoutingHint
    Private ReadOnly _repos As IReadOnlyList(Of VoiceRepoHintSource)
    Private ReadOnly _submissionService As VoiceTaskSubmissionService
    Private ReadOnly _previewPlayer As IVoiceAudioPreviewPlayer
    Private ReadOnly _ownsPreviewPlayer As Boolean
    Private ReadOnly _defaultProjectKey As String
    Private ReadOnly _wavPath As String
    Private ReadOnly _pasteDir As String = Path.Combine(Path.GetTempPath(), $"pq_voice_attach_{Guid.NewGuid():N}")

    Private _themeSubscribed As Boolean = False
    Private _playerSubscribed As Boolean = False
    Private _submitting As Boolean = False
    Private _pinTickedByHotfix As Boolean = False

    Private tblMain As TableLayoutPanel
    Private pnlReleaseWarning As Panel
    Private lblReleaseWarning As Label
    Private tblProject As TableLayoutPanel
    Private lblProject As Label
    Private cmbProject As ComboBox
    Private lblHintBadge As Label
    Private pnlType As FlowLayoutPanel
    Private rdoFeature As RadioButton
    Private rdoBug As RadioButton
    Private rdoHotfix As RadioButton
    Private chkPin As CheckBox
    Private lblTranscript As Label
    Private lblTranscriptNote As Label
    Private txtTranscript As TextBox
    Private pnlAudioBar As TableLayoutPanel
    Private btnPlayStop As Button
    Private lblAudioDuration As Label
    Private lblAudioNote As Label
    Private pnlAttachments As TableLayoutPanel
    Private pnlAttachButtons As FlowLayoutPanel
    Private btnAddFile As Button
    Private btnPasteImage As Button
    Private btnRemoveExtra As Button
    Private lstExtraAttachments As ListBox
    Private pnlStatus As Panel
    Private lblStatus As Label
    Private chkAllowClosedDup As CheckBox
    Private pnlButtons As FlowLayoutPanel
    Private btnCreateTask As Button
    Private btnCreateNext As Button
    Private btnOpenNewSpec As Button
    Private btnCancel As Button
    Private tipDialog As ToolTip

    Public Property Result As New VoiceReviewCardResult()

    Public Sub New(
        recording As VoiceRecordingResult,
        transcription As VoiceTranscriptionResult,
        routingHint As VoiceRoutingHint,
        repos As IReadOnlyList(Of VoiceRepoHintSource),
        Optional submissionService As VoiceTaskSubmissionService = Nothing,
        Optional previewPlayer As IVoiceAudioPreviewPlayer = Nothing,
        Optional defaultProjectKey As String = "")

        _recording = recording
        _transcription = transcription
        _routingHint = If(routingHint, New VoiceRoutingHint())
        _repos = If(repos, New List(Of VoiceRepoHintSource)())
        _submissionService = If(submissionService, New VoiceTaskSubmissionService())

        If previewPlayer IsNot Nothing Then
            _previewPlayer = previewPlayer
            _ownsPreviewPlayer = False
        Else
            _previewPlayer = New VoiceAudioPreviewPlayer()
            _ownsPreviewPlayer = True
        End If

        _defaultProjectKey = If(defaultProjectKey, "").Trim()
        If transcription IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(transcription.PreservedAudioPath) Then
            _wavPath = transcription.PreservedAudioPath.Trim()
        ElseIf recording IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(recording.WavPath) Then
            _wavPath = recording.WavPath.Trim()
        Else
            _wavPath = ""
        End If

        Result.WavPath = _wavPath
        InitializeComponent()
        PopulateInitialState()
    End Sub

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.Text = "Review Voice Task"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(700, 560)
        Me.MinimumSize = New Size(580, 480)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = True
        Me.StartPosition = FormStartPosition.CenterParent
        Me.Font = New Font("Segoe UI", 9.0F)
        Me.KeyPreview = True
        Me.tipDialog = New ToolTip()

        tblMain = New TableLayoutPanel With {
            .Name = "tblMain",
            .Dock = DockStyle.Fill,
            .ColumnCount = 1,
            .RowCount = 8,
            .Padding = New Padding(16, 12, 16, 12)
        }
        tblMain.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        ' --- Row 0: Release / publish Draft-only warning banner ---
        pnlReleaseWarning = New Panel With {
            .Name = "pnlReleaseWarning",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .Padding = New Padding(10, 8, 10, 8),
            .Margin = New Padding(0, 0, 0, 10),
            .Visible = _routingHint.HasReleaseOrPublishPhrase
        }
        lblReleaseWarning = New Label With {
            .Name = "lblReleaseWarning",
            .Text = ReleaseWarningText,
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .AccessibleName = "Draft-only release guardrail warning"
        }
        pnlReleaseWarning.Controls.Add(lblReleaseWarning)

        ' --- Row 1: Target Project + routing hint reason badge ---
        tblProject = New TableLayoutPanel With {
            .Name = "tblProject",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .ColumnCount = 3,
            .RowCount = 1,
            .Margin = New Padding(0, 0, 0, 8)
        }
        tblProject.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblProject.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblProject.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblProject.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblProject = New Label With {
            .Name = "lblProject",
            .Text = "&Target Project:",
            .AutoSize = True,
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 6, 8, 2)
        }

        cmbProject = New ComboBox With {
            .Name = "cmbProject",
            .DropDownStyle = ComboBoxStyle.DropDownList,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(0, 2, 10, 2),
            .AccessibleName = "Target project"
        }

        lblHintBadge = New Label With {
            .Name = "lblHintBadge",
            .AutoSize = True,
            .Anchor = AnchorStyles.Right,
            .Font = New Font("Segoe UI", 8.5F, FontStyle.Bold),
            .Padding = New Padding(8, 4, 8, 4),
            .Margin = New Padding(0, 2, 0, 2),
            .AccessibleName = "Project routing hint reason"
        }

        tblProject.Controls.Add(lblProject, 0, 0)
        tblProject.Controls.Add(cmbProject, 1, 0)
        tblProject.Controls.Add(lblHintBadge, 2, 0)

        ' --- Row 2: Task Type + Pin to top ---
        pnlType = New FlowLayoutPanel With {
            .Name = "pnlType",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .WrapContents = True,
            .FlowDirection = FlowDirection.LeftToRight,
            .Margin = New Padding(0, 0, 0, 8),
            .Padding = Padding.Empty
        }

        rdoFeature = New RadioButton With {
            .Name = "rdoFeature",
            .Text = "Feature",
            .AutoSize = True,
            .Margin = New Padding(0, 4, 14, 2)
        }
        rdoBug = New RadioButton With {
            .Name = "rdoBug",
            .Text = "Bug",
            .AutoSize = True,
            .Margin = New Padding(0, 4, 14, 2)
        }
        rdoHotfix = New RadioButton With {
            .Name = "rdoHotfix",
            .Text = "Hotfix",
            .AutoSize = True,
            .Margin = New Padding(0, 4, 20, 2)
        }
        AddHandler rdoFeature.CheckedChanged, AddressOf RdoTaskType_CheckedChanged
        AddHandler rdoBug.CheckedChanged, AddressOf RdoTaskType_CheckedChanged
        AddHandler rdoHotfix.CheckedChanged, AddressOf RdoTaskType_CheckedChanged

        chkPin = New CheckBox With {
            .Name = "chkPin",
            .Text = "&Pin to top",
            .AutoSize = True,
            .Margin = New Padding(0, 4, 0, 2),
            .AccessibleName = "Pin task to top of queue"
        }
        pnlType.Controls.AddRange({rdoFeature, rdoBug, rdoHotfix, chkPin})

        ' --- Row 3: Transcript header + optional voice-only/warning note ---
        Dim tblTranscriptHdr As New TableLayoutPanel With {
            .Name = "tblTranscriptHdr",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .ColumnCount = 2,
            .RowCount = 1,
            .Margin = New Padding(0, 0, 0, 4)
        }
        tblTranscriptHdr.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblTranscriptHdr.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblTranscriptHdr.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblTranscript = New Label With {
            .Name = "lblTranscript",
            .Text = "&Transcript (verbatim, editable):",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Margin = New Padding(0, 0, 10, 0)
        }
        lblTranscriptNote = New Label With {
            .Name = "lblTranscriptNote",
            .AutoSize = True,
            .Anchor = AnchorStyles.Right,
            .Margin = Padding.Empty
        }
        tblTranscriptHdr.Controls.Add(lblTranscript, 0, 0)
        tblTranscriptHdr.Controls.Add(lblTranscriptNote, 1, 0)

        ' --- Row 4: Editable verbatim transcript box ---
        txtTranscript = New TextBox With {
            .Name = "txtTranscript",
            .Dock = DockStyle.Fill,
            .Multiline = True,
            .AcceptsReturn = True,
            .WordWrap = True,
            .ScrollBars = ScrollBars.Vertical,
            .MinimumSize = New Size(0, 120),
            .Margin = New Padding(0, 0, 0, 10),
            .AccessibleName = "Editable verbatim transcript"
        }

        ' --- Row 5: Playable original audio clip bar ---
        pnlAudioBar = New TableLayoutPanel With {
            .Name = "pnlAudioBar",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .ColumnCount = 3,
            .RowCount = 1,
            .Padding = New Padding(10, 6, 10, 6),
            .Margin = New Padding(0, 0, 0, 10)
        }
        pnlAudioBar.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        pnlAudioBar.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        pnlAudioBar.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlAudioBar.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        btnPlayStop = New Button With {
            .Name = "btnPlayStop",
            .Text = "&Play",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 30),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 0, 10, 0),
            .AccessibleName = "Play or stop original audio recording"
        }
        AddHandler btnPlayStop.Click, AddressOf BtnPlayStop_Click

        lblAudioDuration = New Label With {
            .Name = "lblAudioDuration",
            .Text = "00:00",
            .AutoSize = True,
            .Font = New Font("Consolas", 9.5F, FontStyle.Bold),
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 2, 12, 0),
            .AccessibleName = "Audio recording duration"
        }

        lblAudioNote = New Label With {
            .Name = "lblAudioNote",
            .Text = AutoAttachAudioNote,
            .AutoSize = True,
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 2, 0, 0),
            .AccessibleName = "Original audio clip attachment notice"
        }

        pnlAudioBar.Controls.Add(btnPlayStop, 0, 0)
        pnlAudioBar.Controls.Add(lblAudioDuration, 1, 0)
        pnlAudioBar.Controls.Add(lblAudioNote, 2, 0)

        ' --- Row 6: Compact extra attachments strip (Add file.. / Paste image) ---
        pnlAttachments = New TableLayoutPanel With {
            .Name = "pnlAttachments",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .ColumnCount = 1,
            .RowCount = 2,
            .Margin = New Padding(0, 0, 0, 8)
        }
        pnlAttachments.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlAttachments.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        pnlAttachments.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        pnlAttachButtons = New FlowLayoutPanel With {
            .Name = "pnlAttachButtons",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .WrapContents = True,
            .FlowDirection = FlowDirection.LeftToRight,
            .Margin = New Padding(0, 0, 0, 4),
            .Padding = Padding.Empty
        }

        btnAddFile = New Button With {
            .Name = "btnAddFile",
            .Text = "Add &file..",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 28),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 8, 2),
            .AccessibleName = "Add extra attachment file"
        }
        AddHandler btnAddFile.Click, AddressOf BtnAddFile_Click

        btnPasteImage = New Button With {
            .Name = "btnPasteImage",
            .Text = "Paste &image",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 28),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 8, 2),
            .AccessibleName = "Paste image from clipboard"
        }
        AddHandler btnPasteImage.Click, AddressOf BtnPasteImage_Click

        btnRemoveExtra = New Button With {
            .Name = "btnRemoveExtra",
            .Text = "Remove",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 28),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 0, 2),
            .Enabled = False,
            .AccessibleName = "Remove selected extra attachment"
        }
        AddHandler btnRemoveExtra.Click, AddressOf BtnRemoveExtra_Click

        pnlAttachButtons.Controls.AddRange({btnAddFile, btnPasteImage, btnRemoveExtra})

        lstExtraAttachments = New ListBox With {
            .Name = "lstExtraAttachments",
            .Dock = DockStyle.Fill,
            .Height = 56,
            .SelectionMode = SelectionMode.MultiExtended,
            .AccessibleName = "Extra file and image attachments"
        }
        AddHandler lstExtraAttachments.SelectedIndexChanged, AddressOf LstExtraAttachments_SelectedIndexChanged

        pnlAttachments.Controls.Add(pnlAttachButtons, 0, 0)
        pnlAttachments.Controls.Add(lstExtraAttachments, 0, 1)

        ' --- Row 7: Status line + action buttons ---
        Dim tblFooter As New TableLayoutPanel With {
            .Name = "tblFooter",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .ColumnCount = 1,
            .RowCount = 2,
            .Margin = Padding.Empty
        }
        tblFooter.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblFooter.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblFooter.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        pnlStatus = New Panel With {
            .Name = "pnlStatus",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .Margin = New Padding(0, 0, 0, 6)
        }
        lblStatus = New Label With {
            .Name = "lblStatus",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .AccessibleName = "Review card status message"
        }
        chkAllowClosedDup = New CheckBox With {
            .Name = "chkAllowClosedDup",
            .Text = "Create anyway (allow closed duplicate)",
            .AutoSize = True,
            .Dock = DockStyle.Bottom,
            .Visible = False,
            .Margin = New Padding(0, 4, 0, 0),
            .AccessibleName = "Allow closed duplicate checkbox"
        }
        pnlStatus.Controls.Add(lblStatus)
        pnlStatus.Controls.Add(chkAllowClosedDup)

        pnlButtons = New FlowLayoutPanel With {
            .Name = "pnlButtons",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .FlowDirection = FlowDirection.RightToLeft,
            .WrapContents = True,
            .Margin = Padding.Empty,
            .Padding = Padding.Empty
        }

        btnCreateTask = New Button With {
            .Name = "btnCreateTask",
            .Text = "&Create Task",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 2, 0, 0),
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .AccessibleName = "Create Task"
        }
        AddHandler btnCreateTask.Click, AddressOf BtnCreateTask_Click

        btnCreateNext = New Button With {
            .Name = "btnCreateNext",
            .Text = "Create && Record &Next",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 2, 8, 0),
            .AccessibleName = "Create Task and Record Next"
        }
        AddHandler btnCreateNext.Click, AddressOf BtnCreateNext_Click

        btnOpenNewSpec = New Button With {
            .Name = "btnOpenNewSpec",
            .Text = "&Open in New Spec..",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 2, 8, 0),
            .AccessibleName = "Open in New Specification dialog"
        }
        AddHandler btnOpenNewSpec.Click, AddressOf BtnOpenNewSpec_Click

        btnCancel = New Button With {
            .Name = "btnCancel",
            .Text = "Cancel",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 2, 8, 0),
            .AccessibleName = "Cancel review"
        }
        AddHandler btnCancel.Click, AddressOf BtnCancel_Click

        pnlButtons.Controls.AddRange({btnCreateTask, btnCreateNext, btnOpenNewSpec, btnCancel})
        tblFooter.Controls.Add(pnlStatus, 0, 0)
        tblFooter.Controls.Add(pnlButtons, 0, 1)

        tblMain.Controls.Add(pnlReleaseWarning, 0, 0)
        tblMain.Controls.Add(tblProject, 0, 1)
        tblMain.Controls.Add(pnlType, 0, 2)
        tblMain.Controls.Add(tblTranscriptHdr, 0, 3)
        tblMain.Controls.Add(txtTranscript, 0, 4)
        tblMain.Controls.Add(pnlAudioBar, 0, 5)
        tblMain.Controls.Add(pnlAttachments, 0, 6)
        tblMain.Controls.Add(tblFooter, 0, 7)

        Me.Controls.Add(tblMain)
        Me.CancelButton = btnCancel

        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Private Sub PopulateInitialState()
        cmbProject.Items.Clear()
        For Each repo In _repos
            If repo IsNot Nothing AndAlso repo.Enabled AndAlso Not String.IsNullOrWhiteSpace(repo.Key) Then
                cmbProject.Items.Add(repo.Key.Trim())
            End If
        Next

        Dim preferred = ""
        If _routingHint.HasRepoSuggestion Then
            preferred = _routingHint.SuggestedRepoKey
        ElseIf Not _routingHint.IsAmbiguous AndAlso _defaultProjectKey.Length > 0 Then
            preferred = _defaultProjectKey
        End If

        Dim selIdx = -1
        If preferred.Length > 0 Then
            For i = 0 To cmbProject.Items.Count - 1
                If String.Equals(cmbProject.Items(i).ToString(), preferred, StringComparison.OrdinalIgnoreCase) Then
                    selIdx = i
                    Exit For
                End If
            Next
            If selIdx < 0 Then
                cmbProject.Items.Add(preferred)
                selIdx = cmbProject.Items.Count - 1
            End If
        End If

        If selIdx >= 0 Then
            cmbProject.SelectedIndex = selIdx
        ElseIf cmbProject.Items.Count > 0 AndAlso Not _routingHint.IsAmbiguous Then
            cmbProject.SelectedIndex = 0
        End If

        lblHintBadge.Text = FormatHintReasonBadge(_routingHint, _defaultProjectKey)

        Select Case _routingHint.SuggestedTaskType
            Case VoiceTaskType.Hotfix
                rdoHotfix.Checked = True
            Case VoiceTaskType.Bug
                rdoBug.Checked = True
            Case Else
                rdoFeature.Checked = True
        End Select
        chkPin.Checked = _routingHint.SuggestPin

        ' Preserve spoken wording verbatim (never trim or rewrite).
        If _transcription IsNot Nothing AndAlso _transcription.VerbatimText IsNot Nothing Then
            txtTranscript.Text = _transcription.VerbatimText
        End If

        If _transcription Is Nothing OrElse Not _transcription.HasText Then
            lblTranscriptNote.Text = "No transcript - audio clip will be attached as voice-only task"
        ElseIf Not String.IsNullOrWhiteSpace(_transcription.WarningMessage) Then
            lblTranscriptNote.Text = _transcription.WarningMessage
        ElseIf Not String.IsNullOrWhiteSpace(_transcription.DetectedLanguage) Then
            lblTranscriptNote.Text = $"Language: {_transcription.DetectedLanguage}"
        Else
            lblTranscriptNote.Text = ""
        End If

        Dim dur = If(_recording IsNot Nothing, _recording.Duration, TimeSpan.Zero)
        lblAudioDuration.Text = FormVoiceRecorderOverlay.FormatElapsed(dur)
        btnPlayStop.Enabled = (_wavPath.Length > 0)
        If _wavPath.Length > 0 Then
            tipDialog.SetToolTip(pnlAudioBar, _wavPath)
            tipDialog.SetToolTip(lblAudioNote, _wavPath)
        Else
            lblAudioNote.Text = "Original audio clip is missing."
        End If
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        UiState.ClampDialogToWorkingArea(Me)
        If Not _themeSubscribed Then
            AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = True
        End If
        If Not _playerSubscribed Then
            AddHandler _previewPlayer.PlaybackStopped, AddressOf OnPlaybackStopped
            _playerSubscribed = True
        End If
        ApplyReviewTheme()
        txtTranscript.Focus()
        txtTranscript.SelectionStart = txtTranscript.TextLength
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        If InvokeRequired Then
            Try
                BeginInvoke(Sub() ApplyReviewTheme())
            Catch
            End Try
            Return
        End If
        ApplyReviewTheme()
    End Sub

    Private Sub ApplyReviewTheme()
        If IsDisposed Then Return
        ThemeService.ApplyTheme(Me)
        Dim p = ThemeService.Palette
        Dim dark = ThemeService.IsDark

        pnlReleaseWarning.BackColor = If(dark, ReleaseWarnDarkBack, ReleaseWarnLightBack)
        lblReleaseWarning.ForeColor = If(dark, ReleaseWarnDarkFore, ReleaseWarnLightFore)

        If _routingHint.IsAmbiguous Then
            lblHintBadge.ForeColor = If(dark, AmbigBadgeDarkFore, AmbigBadgeLightFore)
            lblHintBadge.BackColor = If(dark, AmbigBadgeDarkBack, AmbigBadgeLightBack)
        ElseIf _routingHint.HasRepoSuggestion Then
            lblHintBadge.ForeColor = If(dark, HintBadgeDarkFore, HintBadgeLightFore)
            lblHintBadge.BackColor = If(dark, HintBadgeDarkBack, HintBadgeLightBack)
        Else
            lblHintBadge.ForeColor = p.TextMuted
            lblHintBadge.BackColor = p.SurfaceSunken
        End If

        lblTranscriptNote.ForeColor = p.TextMuted
        pnlAudioBar.BackColor = p.SurfaceSunken
        lblAudioDuration.ForeColor = p.TextPrimary
        lblAudioNote.ForeColor = p.TextPrimary
        pnlStatus.BackColor = p.WindowBackground

        lstExtraAttachments.BackColor = If(dark, p.SurfaceSunken, p.WindowBackground)
        lstExtraAttachments.ForeColor = p.TextPrimary

        btnCreateTask.BackColor = p.Accent
        btnCreateTask.ForeColor = p.AccentText
        btnCreateTask.FlatAppearance.BorderColor = p.Accent
        btnCreateTask.FlatAppearance.MouseOverBackColor = p.AccentHover
    End Sub

    Private Sub RdoTaskType_CheckedChanged(sender As Object, e As EventArgs)
        If rdoHotfix.Checked AndAlso Not chkPin.Checked Then
            chkPin.Checked = True
            _pinTickedByHotfix = True
        ElseIf Not rdoHotfix.Checked AndAlso _pinTickedByHotfix Then
            chkPin.Checked = False
            _pinTickedByHotfix = False
        End If
    End Sub

    Private Sub BtnPlayStop_Click(sender As Object, e As EventArgs)
        If _previewPlayer.IsPlaying Then
            _previewPlayer.[Stop]()
            btnPlayStop.Text = "&Play"
            Return
        End If
        If _wavPath.Length = 0 Then
            SetStatus("Original audio clip is missing.", isError:=True)
            Return
        End If
        If _previewPlayer.Play(_wavPath) Then
            btnPlayStop.Text = "&Stop"
            SetStatus("", isError:=False)
        Else
            btnPlayStop.Text = "&Play"
            SetStatus(If(_previewPlayer.LastError.Length > 0, _previewPlayer.LastError, "Could not play audio clip."), isError:=True)
        End If
    End Sub

    Private Sub OnPlaybackStopped(sender As Object, e As VoicePlaybackStoppedEventArgs)
        If IsDisposed Then Return
        If InvokeRequired Then
            Try
                BeginInvoke(Sub() ApplyPlaybackStopped(e))
            Catch
            End Try
            Return
        End If
        ApplyPlaybackStopped(e)
    End Sub

    Private Sub ApplyPlaybackStopped(e As VoicePlaybackStoppedEventArgs)
        If IsDisposed Then Return
        btnPlayStop.Text = "&Play"
        If e IsNot Nothing AndAlso e.Reason = VoicePlaybackEndReason.Failed AndAlso e.Message.Length > 0 Then
            SetStatus($"Audio preview stopped: {e.Message}", isError:=True)
        End If
    End Sub

    Private Sub BtnAddFile_Click(sender As Object, e As EventArgs)
        Using dlg As New OpenFileDialog With {
            .Title = "Attach extra files to the voice task",
            .Multiselect = True,
            .CheckFileExists = True
        }
            If dlg.ShowDialog(Me) <> DialogResult.OK Then Return
            For Each filePath In dlg.FileNames
                AddExtraAttachment(filePath, isPasted:=False)
            Next
        End Using
    End Sub

    Private Sub BtnPasteImage_Click(sender As Object, e As EventArgs)
        Try
            If Clipboard.ContainsImage() Then
                Using img = Clipboard.GetImage()
                    If img Is Nothing Then
                        SetStatus("The clipboard image could not be read. Copy the screenshot again.", isError:=True)
                        Return
                    End If
                    FileDoCli.CreateDirectory(_pasteDir, permanent:=True)
                    Dim baseName = $"voice-screenshot-{Date.Now:yyyyMMdd-HHmmss}"
                    Dim target = Path.Combine(_pasteDir, baseName & ".png")
                    Dim n = 2
                    While File.Exists(target)
                        target = Path.Combine(_pasteDir, $"{baseName}-{n}.png")
                        n += 1
                    End While
                    img.Save(target, Imaging.ImageFormat.Png)
                    AddExtraAttachment(target, isPasted:=True)
                    SetStatus($"Attached pasted screenshot: {Path.GetFileName(target)}", isError:=False)
                End Using
            ElseIf Clipboard.ContainsFileDropList() Then
                For Each f In Clipboard.GetFileDropList()
                    If f IsNot Nothing Then AddExtraAttachment(f, isPasted:=False)
                Next
            Else
                SetStatus("The clipboard has no image or file. Take a screenshot (Win+Shift+S) and press Paste image or Ctrl+V.", isError:=True)
            End If
        Catch ex As Exception
            SetStatus($"The clipboard could not be read: {ex.Message}", isError:=True)
        End Try
    End Sub

    Private Sub BtnRemoveExtra_Click(sender As Object, e As EventArgs)
        Dim toRemove As New List(Of Object)()
        For Each item In lstExtraAttachments.SelectedItems
            toRemove.Add(item)
        Next
        For Each item In toRemove
            lstExtraAttachments.Items.Remove(item)
        Next
        btnRemoveExtra.Enabled = (lstExtraAttachments.SelectedItems.Count > 0)
    End Sub

    Private Sub LstExtraAttachments_SelectedIndexChanged(sender As Object, e As EventArgs)
        btnRemoveExtra.Enabled = (lstExtraAttachments.SelectedItems.Count > 0)
    End Sub

    Private Sub AddExtraAttachment(filePath As String, isPasted As Boolean)
        If String.IsNullOrWhiteSpace(filePath) Then Return
        If filePath.Contains(";"c) Then
            SetStatus($"A file name with ';' cannot be attached: {Path.GetFileName(filePath)}.", isError:=True)
            Return
        End If
        If Not File.Exists(filePath) Then
            SetStatus($"File not found: {filePath}", isError:=True)
            Return
        End If
        If String.Equals(filePath, _wavPath, StringComparison.OrdinalIgnoreCase) Then Return
        For Each item In lstExtraAttachments.Items
            Dim existing = TryCast(item, ExtraAttachmentItem)
            If existing IsNot Nothing AndAlso String.Equals(existing.FilePath, filePath, StringComparison.OrdinalIgnoreCase) Then
                Return
            End If
        Next
        lstExtraAttachments.Items.Add(New ExtraAttachmentItem(filePath, isPasted))
        btnRemoveExtra.Enabled = (lstExtraAttachments.SelectedItems.Count > 0)
    End Sub

    Private Function GetSelectedTaskType() As VoiceTaskType
        If rdoHotfix.Checked Then Return VoiceTaskType.Hotfix
        If rdoBug.Checked Then Return VoiceTaskType.Bug
        Return VoiceTaskType.Feature
    End Function

    Private Function GetExtraAttachmentPaths() As List(Of String)
        Dim list As New List(Of String)()
        For Each item In lstExtraAttachments.Items
            Dim att = TryCast(item, ExtraAttachmentItem)
            If att IsNot Nothing Then list.Add(att.FilePath)
        Next
        Return list
    End Function

    ''' <summary>
    ''' Builds the Draft submission request keeping edited transcript verbatim and ALWAYS attaching _wavPath.
    ''' </summary>
    Public Function BuildSubmissionRequest() As VoiceTaskSubmissionRequest
        Dim projKey = If(cmbProject.SelectedItem?.ToString(), "").Trim()
        Dim editedTranscript As New VoiceTranscriptionResult With {
            .VerbatimText = If(txtTranscript.Text, ""),
            .DetectedLanguage = If(_transcription IsNot Nothing, _transcription.DetectedLanguage, ""),
            .EngineKind = If(_transcription IsNot Nothing, _transcription.EngineKind, VoiceEngineKind.LocalOffline),
            .EngineDetail = If(_transcription IsNot Nothing, _transcription.EngineDetail, ""),
            .Succeeded = Not String.IsNullOrWhiteSpace(txtTranscript.Text),
            .PreservedAudioPath = _wavPath
        }
        Return New VoiceTaskSubmissionRequest With {
            .ProjectKey = projKey,
            .Transcript = editedTranscript,
            .WavPath = _wavPath,
            .ExtraAttachments = GetExtraAttachmentPaths(),
            .TaskType = GetSelectedTaskType(),
            .Pin = chkPin.Checked,
            .AllowClosedDuplicate = chkAllowClosedDup.Visible AndAlso chkAllowClosedDup.Checked,
            .HasReleaseOrPublishPhrase = _routingHint.HasReleaseOrPublishPhrase
        }
    End Function

    Private Async Sub BtnCreateTask_Click(sender As Object, e As EventArgs)
        Await SubmitAndCloseAsync(VoiceReviewAction.CreateTask)
    End Sub

    Private Async Sub BtnCreateNext_Click(sender As Object, e As EventArgs)
        Await SubmitAndCloseAsync(VoiceReviewAction.CreateAndRecordNext)
    End Sub

    Private Async Function SubmitAndCloseAsync(nextAction As VoiceReviewAction) As Task
        If _submitting Then Return
        Dim req = BuildSubmissionRequest()
        If String.IsNullOrWhiteSpace(req.ProjectKey) Then
            SetStatus("Pick the target project before creating the task.", isError:=True)
            cmbProject.Focus()
            Return
        End If
        If String.IsNullOrWhiteSpace(req.WavPath) Then
            SetStatus("The original audio clip is missing, so nothing was filed.", isError:=True)
            Return
        End If

        StopPreviewSafely()
        _submitting = True
        SetActionButtonsEnabled(False)
        SetStatus("Filing Draft task..", isError:=False)

        Dim res As VoiceTaskSubmissionResult = Nothing
        Try
            res = Await _submissionService.SubmitAsync(req)
        Finally
            _submitting = False
        End Try
        If IsDisposed Then Return

        If res IsNot Nothing AndAlso res.Succeeded Then
            Result = New VoiceReviewCardResult With {
                .Action = nextAction,
                .SubmissionRequest = req,
                .SubmissionResult = res,
                .EditedTranscript = If(txtTranscript.Text, ""),
                .SelectedProjectKey = req.ProjectKey,
                .SelectedTaskType = req.TaskType,
                .PinToTop = req.Pin,
                .WavPath = _wavPath,
                .ExtraAttachments = req.ExtraAttachments
            }
            Me.DialogResult = DialogResult.OK
            Me.Close()
            Return
        End If

        If res IsNot Nothing AndAlso res.ExitCode = 3 Then
            chkAllowClosedDup.Visible = True
            chkAllowClosedDup.Checked = True
            SetStatus(res.Message & " Tick 'Create anyway' to file a regression.", isError:=True)
        Else
            SetStatus(If(res IsNot Nothing, res.Message, "Could not file the voice task."), isError:=True)
        End If
        SetActionButtonsEnabled(True)
    End Function

    Private Sub BtnOpenNewSpec_Click(sender As Object, e As EventArgs)
        If _submitting Then Return
        StopPreviewSafely()
        Dim req = BuildSubmissionRequest()
        Result = New VoiceReviewCardResult With {
            .Action = VoiceReviewAction.OpenInNewSpec,
            .SubmissionRequest = req,
            .EditedTranscript = If(txtTranscript.Text, ""),
            .SelectedProjectKey = req.ProjectKey,
            .SelectedTaskType = req.TaskType,
            .PinToTop = req.Pin,
            .WavPath = _wavPath,
            .ExtraAttachments = req.ExtraAttachments
        }
        Me.DialogResult = DialogResult.Retry
        Me.Close()
    End Sub

    Private Sub BtnCancel_Click(sender As Object, e As EventArgs)
        If _submitting Then Return
        StopPreviewSafely()
        Result.Action = VoiceReviewAction.Cancel
        Me.DialogResult = DialogResult.Cancel
        Me.Close()
    End Sub

    Private Sub SetActionButtonsEnabled(enabled As Boolean)
        btnCreateTask.Enabled = enabled
        btnCreateNext.Enabled = enabled
        btnOpenNewSpec.Enabled = enabled
        btnCancel.Enabled = enabled
    End Sub

    Private Sub StopPreviewSafely()
        Try
            If _previewPlayer.IsPlaying Then _previewPlayer.[Stop]()
        Catch
        End Try
    End Sub

    Private Sub SetStatus(msg As String, isError As Boolean)
        lblStatus.Text = If(msg, "")
        lblStatus.ForeColor = If(isError, ThemeService.Palette.StatusDanger, ThemeService.Palette.Accent)
    End Sub

    Protected Overrides Sub OnKeyDown(e As KeyEventArgs)
        If e.Control AndAlso e.KeyCode = Keys.V AndAlso Not txtTranscript.Focused Then
            e.Handled = True
            e.SuppressKeyPress = True
            BtnPasteImage_Click(Me, EventArgs.Empty)
            Return
        End If
        MyBase.OnKeyDown(e)
    End Sub

    Protected Overrides Sub OnFormClosing(e As FormClosingEventArgs)
        If _submitting Then
            e.Cancel = True
            SetStatus("Filing task.. Wait for it to finish.", isError:=False)
        End If
        MyBase.OnFormClosing(e)
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        StopPreviewSafely()
        If _themeSubscribed Then
            RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = False
        End If
        If _playerSubscribed Then
            RemoveHandler _previewPlayer.PlaybackStopped, AddressOf OnPlaybackStopped
            _playerSubscribed = False
        End If
        If _ownsPreviewPlayer Then
            Try
                _previewPlayer.Dispose()
            Catch
            End Try
        End If
        tipDialog?.Dispose()
        tipDialog = Nothing

        ' Keep pasted screenshots alive when handing off to FormNewSpec so it can copy them into the ticket.
        If Result.Action <> VoiceReviewAction.OpenInNewSpec Then
            Try
                If Directory.Exists(_pasteDir) Then
                    FileDoCli.DeletePath(_pasteDir, permanent:=True, noUndo:=True, ignoreErrors:=True)
                End If
            Catch
            End Try
        End If
        MyBase.OnFormClosed(e)
    End Sub

    ''' <summary>Formats a concise reason badge explaining why the target project was pre-selected.</summary>
    Public Shared Function FormatHintReasonBadge(hint As VoiceRoutingHint, Optional defaultProjectKey As String = "") As String
        If hint IsNot Nothing Then
            If hint.IsAmbiguous Then
                Return "Ambiguous: " & String.Join(", ", hint.AmbiguousCandidates)
            End If
            If hint.HasRepoSuggestion Then
                Select Case hint.MatchedHintKind
                    Case VoiceRoutingHintAnalyzer.KindOverride
                        Return "Locked: " & hint.SuggestedRepoKey
                    Case VoiceRoutingHintAnalyzer.KindAlias
                        Return $"Matched alias: {hint.MatchedHintText}"
                    Case VoiceRoutingHintAnalyzer.KindFolder
                        Return $"Matched folder: {hint.MatchedHintText}"
                    Case VoiceRoutingHintAnalyzer.KindSlug
                        Return $"Matched slug: {hint.MatchedHintText}"
                    Case VoiceRoutingHintAnalyzer.KindKey
                        Return $"Matched key: {hint.MatchedHintText}"
                    Case Else
                        Return "Suggested: " & hint.SuggestedRepoKey
                End Select
            End If
        End If
        If Not String.IsNullOrWhiteSpace(defaultProjectKey) Then
            Return "Default project"
        End If
        Return "Pick project"
    End Function
End Class
