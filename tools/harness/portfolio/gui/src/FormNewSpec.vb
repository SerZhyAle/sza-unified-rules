Option Explicit On
Option Strict On

Imports System.Globalization

''' <summary>
''' Specification draft capture dialog per APP-BEHAVIOUR, BUTTONS, and APP-STYLE.
''' </summary>
Public Class FormNewSpec
    Inherits Form

    Private Class AttachmentItem
        Public ReadOnly Property FilePath As String
        Public ReadOnly Property IsPasted As Boolean
        Public ReadOnly Property DisplayName As String

        Public Sub New(filePath As String, isPasted As Boolean)
            Me.FilePath = filePath
            Me.IsPasted = isPasted
            Me.DisplayName = FormatAttachmentLabel(filePath, isPasted)
        End Sub

        Public Overrides Function ToString() As String
            Return DisplayName
        End Function
    End Class

    Private cmbProject As ComboBox
    Private rdoFeature As RadioButton
    Private rdoBug As RadioButton
    Private rdoHotfix As RadioButton
    Private txtSlug As TextBox
    Private cmbComplexity As ComboBox
    Private lblGrade As Label
    Private numGrade As NumericUpDown
    Private chkPin As CheckBox
    Private chkAllowClosedDup As CheckBox
    Private txtDescription As TextBox
    Private btnDraft As Button
    Private btnCancel As Button
    Private lblStatus As Label
    Private pnlErrorActions As FlowLayoutPanel
    Private btnViewError As Button
    Private btnCopyError As Button
    Private lstAttachments As ListBox
    Private btnDictate As Button
    Private btnPlayAudio As Button
    Private btnAddFile As Button
    Private btnPasteImage As Button
    Private btnRemoveAttachment As Button
    Private tipDialog As ToolTip

    Private Const EmptyDescriptionMessage As String = "Please provide a description of the task or defect."
    Private _defaultProjectKey As String = ""
    Private ReadOnly _layoutInstanceKey As String = ""
    Private _defaultProjectMatched As Boolean = False
    Private _pinTickedByType As Boolean = False
    Private _capturing As Boolean = False
    Private _dictating As Boolean = False
    Private _lastVoiceAudioPath As String = ""
    Private _audioPreviewPlayer As IVoiceAudioPreviewPlayer = Nothing
    Private _audioPlayerSubscribed As Boolean = False
    Private _hoveredAttachmentIndex As Integer = -1
    Private _lastErrorFullText As String = ""
    ' Pasted images live here until the dialog closes; spec-draft copies them into the ticket before it returns.
    Private ReadOnly _pasteDir As String = Path.Combine(Path.GetTempPath(), $"pq_attach_{Guid.NewGuid():N}")

    Public Event SpecDrafted As EventHandler(Of String)

    ' What spec-draft printed, for the main window's console.
    Public Property ResultText As String = ""

    Public Sub New(Optional defaultProjectKey As String = "")
        _defaultProjectKey = If(defaultProjectKey, "").Trim()
        _layoutInstanceKey = If(_defaultProjectKey.Length > 0, "project:" & _defaultProjectKey, "")
        InitializeComponent()
    End Sub

    ''' <summary>
    ''' Additive pre-fill for failure triage (launcher post-run actions): selects Bug when asked, sets the short name,
    ''' the description and the attached files. Never changes the constructors; a blank argument leaves its field alone.
    ''' </summary>
    Public Sub ApplyFailurePrefill(isBug As Boolean, slugHint As String, description As String, attachmentPaths As IEnumerable(Of String))
        If isBug Then rdoBug.Checked = True

        Dim slug = BuildPrefillSlug(isBug, slugHint)
        If slug.Length > 0 Then txtSlug.Text = slug

        If Not String.IsNullOrWhiteSpace(description) Then
            txtDescription.Text = description.Trim()
            txtDescription.SelectionStart = 0
        End If

        If attachmentPaths IsNot Nothing Then
            For Each filePath In attachmentPaths
                If Not String.IsNullOrWhiteSpace(filePath) Then AddAttachment(filePath.Trim())
            Next
        End If
    End Sub

    ''' <summary>
    ''' Additive pre-fill for FormVoiceReviewCard's Open in New Spec.. handoff.
    ''' Preserves verbatim transcript wording and automatically attaches the recorded WAV clip.
    ''' </summary>
    Public Sub PrefillFromVoice(
        repoKey As String,
        taskType As VoiceTaskType,
        pin As Boolean,
        transcript As String,
        audioPath As String,
        Optional extraAttachments As IEnumerable(Of String) = Nothing)

        If Not String.IsNullOrWhiteSpace(repoKey) Then
            Dim cleanKey = repoKey.Trim()
            _defaultProjectKey = cleanKey
            If cmbProject IsNot Nothing AndAlso cmbProject.Items.Count > 0 Then
                For i = 0 To cmbProject.Items.Count - 1
                    If String.Equals(cmbProject.Items(i)?.ToString(), cleanKey, StringComparison.OrdinalIgnoreCase) Then
                        cmbProject.SelectedIndex = i
                        _defaultProjectMatched = True
                        Exit For
                    End If
                Next
            End If
        End If

        Select Case taskType
            Case VoiceTaskType.Hotfix
                rdoHotfix.Checked = True
            Case VoiceTaskType.Bug
                rdoBug.Checked = True
            Case Else
                rdoFeature.Checked = True
        End Select

        chkPin.Checked = pin
        _pinTickedByType = False

        If Not String.IsNullOrEmpty(transcript) Then
            txtDescription.Text = transcript
            txtDescription.SelectionStart = txtDescription.TextLength
        End If

        If Not String.IsNullOrWhiteSpace(audioPath) Then
            Dim cleanAudio = audioPath.Trim()
            AddAttachment(cleanAudio)
            _lastVoiceAudioPath = cleanAudio
        End If

        If extraAttachments IsNot Nothing Then
            For Each extra In extraAttachments
                If Not String.IsNullOrWhiteSpace(extra) Then AddAttachment(extra.Trim())
            Next
        End If

        UpdateAudioPreviewButton()
    End Sub

    ''' <summary>
    ''' Starts inline voice dictation into the description box when idle.
    ''' Invoked by the Dictate button and by the configurable in-app dictation hotkey.
    ''' </summary>
    Public Sub TriggerVoiceDictation()
        If IsDisposed OrElse _dictating OrElse _capturing Then Return
        If btnDictate Is Nothing OrElse Not btnDictate.Enabled Then Return
        BtnDictate_Click(Me, EventArgs.Empty)
    End Sub

    ''' <summary>
    ''' Short name for a pre-filled ticket: lowercase letters, digits and hyphens only, at most 40 characters,
    ''' with the type prefix (bugfix-) in front when the ticket is a bug. Empty when the hint has no usable character.
    ''' </summary>
    Public Shared Function BuildPrefillSlug(isBug As Boolean, slugHint As String) As String
        Dim sb As New System.Text.StringBuilder()
        Dim lastHyphen = True
        For Each ch In If(slugHint, "").Trim().ToLowerInvariant()
            If (ch >= "a"c AndAlso ch <= "z"c) OrElse (ch >= "0"c AndAlso ch <= "9"c) Then
                sb.Append(ch)
                lastHyphen = False
            ElseIf Not lastHyphen Then
                sb.Append("-"c)
                lastHyphen = True
            End If
        Next
        Dim core = sb.ToString().Trim("-"c)
        For Each prefix In {"bugfix-", "hotfix-"}
            If core.StartsWith(prefix, StringComparison.Ordinal) Then core = core.Substring(prefix.Length)
        Next
        If core.Length > 40 Then core = core.Substring(0, 40).Trim("-"c)
        If core.Length = 0 Then Return ""
        Return If(isBug, "bugfix-", "") & core
    End Function

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        ' The caption is short on purpose: a long one is cut by the window buttons (APP-BEHAVIOUR rule 2).
        Me.Text = "New Specification"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(800, 720)
        Me.MinimumSize = New Size(620, 560)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = True
        Me.StartPosition = FormStartPosition.CenterParent
        Me.Font = New Font("Segoe UI", 9.0F)
        Me.KeyPreview = True
        Me.tipDialog = New ToolTip()

        ' --- Bottom Panel (Status & Buttons, docked bottom) ---
        Dim pnlBottom As New Panel With {
            .Name = "pnlBottom",
            .Dock = DockStyle.Bottom,
            .Height = 108,
            .Padding = New Padding(20, 4, 20, 10)
        }

        Dim pnlStatus As New Panel With {
            .Name = "pnlStatus",
            .Dock = DockStyle.Top,
            .Height = 46,
            .Margin = Padding.Empty,
            .Padding = Padding.Empty
        }

        pnlErrorActions = New FlowLayoutPanel With {
            .Name = "pnlButtons",
            .Dock = DockStyle.Right,
            .FlowDirection = FlowDirection.LeftToRight,
            .WrapContents = False,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Visible = False,
            .Margin = Padding.Empty,
            .Padding = New Padding(8, 0, 0, 0)
        }

        btnViewError = New Button With {
            .Name = "btnViewError",
            .Text = "View &details..",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 28),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(0, 0, 6, 0),
            .AccessibleName = "View full error details",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnViewError.Click, AddressOf BtnViewError_Click

        btnCopyError = New Button With {
            .Name = "btnCopyError",
            .Text = "Copy error",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 28),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = Padding.Empty,
            .AccessibleName = "Copy full error message",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnCopyError.Click, AddressOf BtnCopyError_Click
        pnlErrorActions.Controls.AddRange({btnViewError, btnCopyError})

        lblStatus = New Label With {
            .Name = "lblStatus",
            .Dock = DockStyle.Fill,
            .AutoEllipsis = True,
            .TextAlign = ContentAlignment.TopLeft,
            .Font = New Font("Segoe UI", 9.0F)
        }
        pnlStatus.Controls.AddRange({lblStatus, pnlErrorActions})

        Dim pnlButtons As New FlowLayoutPanel With {
            .Name = "pnlButtons",
            .Dock = DockStyle.Bottom,
            .Height = 42,
            .FlowDirection = FlowDirection.RightToLeft,
            .WrapContents = False,
            .Margin = Padding.Empty,
            .Padding = Padding.Empty
        }

        ' BUTTONS section 3: width is the caption plus padding (never a fixed or equal width), height 32.
        btnCancel = New Button With {
            .Name = "btnCancel",
            .Text = "Cancel",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 2, 8, 0),
            .AccessibleName = "Cancel Button",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnCancel.Click, AddressOf BtnCancel_Click

        btnDraft = New Button With {
            .Name = "btnDraft",
            .Text = "📝 &Create Specification",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 2, 0, 0),
            .Font = New Font("Segoe UI", 9.5F, FontStyle.Bold),
            .AccessibleName = "Create Specification Button",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnDraft.Click, AddressOf BtnDraft_Click

        chkAllowClosedDup = New CheckBox With {
            .Name = "chkAllowClosedDup",
            .Text = "Create anyway (allow closed duplicate)",
            .AutoSize = True,
            .Visible = False,
            .Margin = New Padding(0, 8, 16, 0),
            .AccessibleName = "Allow closed duplicate checkbox"
        }

        ' The strip fills from the right, so the first control sits rightmost: Create first, then Cancel to its
        ' left - reading order Cancel, then the affirmative action (BUTTONS section 4 rule 4).
        pnlButtons.Controls.AddRange({btnDraft, btnCancel, chkAllowClosedDup})
        pnlBottom.Controls.AddRange({pnlButtons, pnlStatus})

        ' --- Top Controls: a caption column and one shared editor column (WINDOWS-UI section 4). No editor is sized as a
        '     percentage of a spanned row, so nothing is cut or wrapped away at any DPI (APP-BEHAVIOUR rule 2) ---
        Dim tblTop As New TableLayoutPanel With {
            .Name = "tblTop",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Padding = New Padding(20, 16, 20, 6),
            .ColumnCount = 2,
            .RowCount = 7
        }
        tblTop.SuspendLayout()

        tblTop.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblTop.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))

        For i = 0 To 6
            tblTop.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        Next

        ' Row 0: Target Project
        Dim lblProj As New Label With {
            .Name = "lblProj",
            .Text = "Target &Project:",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 0, 16, 8)
        }
        cmbProject = New ComboBox With {
            .Name = "cmbProject",
            .DropDownStyle = ComboBoxStyle.DropDownList,
            .Anchor = AnchorStyles.Left Or AnchorStyles.Right,
            .Margin = New Padding(0, 0, 0, 8),
            .AccessibleName = "Target Project Dropdown"
        }

        ' Row 1: Complexity
        Dim lblComp As New Label With {
            .Name = "lblComp",
            .Text = "&Complexity:",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 0, 16, 8)
        }
        cmbComplexity = New ComboBox With {
            .Name = "cmbComplexity",
            .DropDownStyle = ComboBoxStyle.DropDownList,
            .Anchor = AnchorStyles.Left Or AnchorStyles.Right,
            .Margin = New Padding(0, 0, 0, 8),
            .AccessibleName = "Complexity Dropdown"
        }
        cmbComplexity.Items.AddRange({
            "Auto (estimated automatically)",
            "light - simple fix or small chore",
            "medium - level picked by the owner at capture",
            "hard - complex task or deep defect",
            "exact grade - 0-39 light, 40-69 medium, 70-100 hard"
        })
        cmbComplexity.SelectedIndex = 0
        AddHandler cmbComplexity.SelectedIndexChanged, AddressOf CmbComplexity_SelectedIndexChanged

        ' Row 2: the owner's own grade, live only while the exact-grade item is selected.
        lblGrade = New Label With {
            .Name = "lblGrade",
            .Text = "Gra&de:",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 0, 16, 8)
        }
        numGrade = New NumericUpDown With {
            .Name = "numGrade",
            .Minimum = 0,
            .Maximum = 100,
            .Value = 50,
            .Width = 70,
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 0, 0, 8),
            .Enabled = False,
            .AccessibleName = "Grade from 0 to 100"
        }

        tblTop.Controls.Add(lblProj, 0, 0)
        tblTop.Controls.Add(cmbProject, 1, 0)
        tblTop.Controls.Add(lblComp, 0, 1)
        tblTop.Controls.Add(cmbComplexity, 1, 1)
        tblTop.Controls.Add(lblGrade, 0, 2)
        tblTop.Controls.Add(numGrade, 1, 2)

        ' Row 3: Type / prefix. Radio buttons sit on one line when space allows and wrap cleanly when narrowed.
        Dim lblType As New Label With {
            .Name = "lblType",
            .Text = "Type:",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 0, 16, 8)
        }
        Dim pnlType As New FlowLayoutPanel With {
            .Name = "pnlType",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .FlowDirection = FlowDirection.LeftToRight,
            .Margin = New Padding(0, 0, 0, 8)
        }
        rdoFeature = New RadioButton With {
            .Name = "rdoFeature",
            .Text = "&Feature / Task",
            .AutoSize = True,
            .Checked = True,
            .Margin = New Padding(0, 0, 20, 0)
        }
        AddHandler rdoFeature.CheckedChanged, AddressOf RdoType_CheckedChanged

        rdoBug = New RadioButton With {
            .Name = "rdoBug",
            .Text = "&Bug / Defect (bugfix-)",
            .AutoSize = True,
            .Margin = New Padding(0, 0, 20, 0)
        }
        AddHandler rdoBug.CheckedChanged, AddressOf RdoType_CheckedChanged

        rdoHotfix = New RadioButton With {
            .Name = "rdoHotfix",
            .Text = "&Urgent Blocker (hotfix-)",
            .AutoSize = True,
            .Margin = New Padding(0, 0, 0, 0)
        }
        AddHandler rdoHotfix.CheckedChanged, AddressOf RdoType_CheckedChanged

        pnlType.Controls.AddRange({rdoFeature, rdoBug, rdoHotfix})
        tblTop.Controls.Add(lblType, 0, 3)
        tblTop.Controls.Add(pnlType, 1, 3)

        ' Row 4: Short Name (optional ticket slug)
        Dim lblSlug As New Label With {
            .Name = "lblSlug",
            .Text = "Short &Name (optional):",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 0, 16, 8)
        }
        txtSlug = New TextBox With {
            .Name = "txtSlug",
            .Anchor = AnchorStyles.Left Or AnchorStyles.Right,
            .Font = New Font("Consolas", 9.5F),
            .PlaceholderText = "Leave blank to name automatically",
            .Margin = New Padding(0, 0, 0, 8),
            .AccessibleName = "Short Name Input"
        }
        tipDialog.SetToolTip(txtSlug, "Optional short identifier (lowercase letters and hyphens). Leave blank to name automatically.")
        tblTop.Controls.Add(lblSlug, 0, 4)
        tblTop.Controls.Add(txtSlug, 1, 4)

        ' Row 5: Pin, under the short name it belongs to
        chkPin = New CheckBox With {
            .Name = "chkPin",
            .Text = "Pin to &top of queue",
            .AutoSize = True,
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 0, 0, 8),
            .AccessibleName = "Pin to top checkbox"
        }
        tblTop.Controls.Add(chkPin, 1, 5)

        ' Row 6: Description header
        Dim lblDesc As New Label With {
            .Name = "lblDesc",
            .Text = "&Task or Problem Description (describe the goal or problem in your own words):",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Margin = New Padding(0, 4, 0, 4)
        }
        tblTop.Controls.Add(lblDesc, 0, 6)
        tblTop.SetColumnSpan(lblDesc, 2)

        tblTop.ResumeLayout(False)
        tblTop.PerformLayout()

        ' --- Center Content: Task Description Multiline Editor ---
        Dim pnlContent As New Panel With {
            .Name = "pnlContent",
            .Dock = DockStyle.Fill,
            .Padding = New Padding(20, 0, 20, 0)
        }
        txtDescription = New TextBox With {
            .Name = "txtDescription",
            .Dock = DockStyle.Fill,
            .Multiline = True,
            .AcceptsReturn = True,
            .ScrollBars = ScrollBars.Vertical,
            .Font = New Font("Segoe UI", 9.5F),
            .AccessibleName = "Task Description Text"
        }
        AddHandler txtDescription.TextChanged, AddressOf TxtDescription_TextChanged
        pnlContent.Controls.Add(txtDescription)

        ' --- Attachments: files and pasted screenshots, copied into the ticket folder by spec-draft ---
        ' The panel is tall enough for its caption, a list of several rows and one row of command buttons; the buttons
        ' flow horizontally at their content width and wrap whole when the window is narrow (BUTTONS section 4).
        Dim pnlAttach As New Panel With {
            .Name = "pnlAttach",
            .Dock = DockStyle.Bottom,
            .Height = 168,
            .Padding = New Padding(20, 8, 20, 4)
        }
        Dim lblAttach As New Label With {
            .Name = "lblAttach",
            .Text = "&Attachments (screenshots, logs):",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .Padding = New Padding(0, 0, 0, 4),
            .TextAlign = ContentAlignment.MiddleLeft,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold)
        }
        Dim pnlAttachButtons As New FlowLayoutPanel With {
            .Name = "pnlAttachButtons",
            .Dock = DockStyle.Bottom,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .FlowDirection = FlowDirection.LeftToRight,
            .WrapContents = True,
            .Padding = Padding.Empty
        }
        btnDictate = New Button With {
            .Name = "btnDictate",
            .Text = "🎤 &Dictate",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 8, 8, 0),
            .AccessibleName = "Dictate Task Description Button",
            .AccessibleRole = AccessibleRole.PushButton
        }
        tipDialog.SetToolTip(btnDictate, "Dictate into the description by voice and automatically attach the recorded WAV clip")
        AddHandler btnDictate.Click, AddressOf BtnDictate_Click
        btnAddFile = New Button With {
            .Name = "btnAddFile",
            .Text = "Add &File..",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 8, 8, 0),
            .AccessibleName = "Add File Button",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnAddFile.Click, AddressOf BtnAddFile_Click
        btnPasteImage = New Button With {
            .Name = "btnPasteImage",
            .Text = "Paste &Image (Ctrl+V)",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 8, 8, 0),
            .AccessibleName = "Paste Image Button",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnPasteImage.Click, AddressOf BtnPasteImage_Click
        btnPlayAudio = New Button With {
            .Name = "btnPlayAudio",
            .Text = "▶ Play A&udio",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 8, 8, 0),
            .Enabled = False,
            .AccessibleName = "Play Attached Audio Button",
            .AccessibleRole = AccessibleRole.PushButton
        }
        tipDialog.SetToolTip(btnPlayAudio, "Play or stop preview of the attached WAV voice clip")
        AddHandler btnPlayAudio.Click, AddressOf BtnPlayAudio_Click
        btnRemoveAttachment = New Button With {
            .Name = "btnRemoveAttachment",
            .Text = "&Remove",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 8, 0, 0),
            .Enabled = False,
            .AccessibleName = "Remove Attachment Button",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnRemoveAttachment.Click, AddressOf BtnRemoveAttachment_Click
        pnlAttachButtons.Controls.AddRange({btnDictate, btnAddFile, btnPasteImage, btnPlayAudio, btnRemoveAttachment})
        lstAttachments = New ListBox With {
            .Name = "lstAttachments",
            .Dock = DockStyle.Fill,
            .BorderStyle = BorderStyle.FixedSingle,
            .SelectionMode = SelectionMode.MultiExtended,
            .HorizontalScrollbar = True,
            .IntegralHeight = False,
            .AccessibleName = "Attachments List"
        }
        AddHandler lstAttachments.SelectedIndexChanged, AddressOf LstAttachments_SelectedIndexChanged
        AddHandler lstAttachments.MouseMove, AddressOf LstAttachments_MouseMove
        AddHandler lstAttachments.MouseLeave, AddressOf LstAttachments_MouseLeave
        ' Docking runs from the last control added to the first: caption (top), buttons (bottom), then the list fills.
        pnlAttach.Controls.Add(lstAttachments)
        pnlAttach.Controls.Add(pnlAttachButtons)
        pnlAttach.Controls.Add(lblAttach)

        ' Container assembly in correct docking z-order
        Me.Controls.Add(pnlContent)
        Me.Controls.Add(pnlAttach)
        Me.Controls.Add(tblTop)
        Me.Controls.Add(pnlBottom)
        pnlContent.BringToFront()

        ' APP-BEHAVIOUR Rule 1
        Me.AcceptButton = btnDraft
        Me.CancelButton = btnCancel

        ' Tab order follows reading order, and each caption sits right before its editor so that its mnemonic
        ' (Alt+letter) lands there; Cancel comes before Create, as they read.
        tblTop.TabIndex = 0
        lblProj.TabIndex = 0
        cmbProject.TabIndex = 1
        lblComp.TabIndex = 2
        cmbComplexity.TabIndex = 3
        lblGrade.TabIndex = 4
        numGrade.TabIndex = 5
        lblType.TabIndex = 6
        pnlType.TabIndex = 7
        rdoFeature.TabIndex = 0
        rdoBug.TabIndex = 1
        rdoHotfix.TabIndex = 2
        lblSlug.TabIndex = 8
        txtSlug.TabIndex = 9
        chkPin.TabIndex = 10
        lblDesc.TabIndex = 11
        pnlContent.TabIndex = 1
        txtDescription.TabIndex = 0
        pnlAttach.TabIndex = 2
        lblAttach.TabIndex = 0
        lstAttachments.TabIndex = 1
        pnlAttachButtons.TabIndex = 2
        btnDictate.TabIndex = 0
        btnAddFile.TabIndex = 1
        btnPasteImage.TabIndex = 2
        btnPlayAudio.TabIndex = 3
        btnRemoveAttachment.TabIndex = 4
        pnlBottom.TabIndex = 3
        lblStatus.TabIndex = 0
        pnlButtons.TabIndex = 1
        btnCancel.TabIndex = 0
        btnDraft.TabIndex = 1

        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Private Sub BtnCancel_Click(sender As Object, e As EventArgs)
        If Me.Modal Then
            Me.DialogResult = DialogResult.Cancel
        Else
            Me.Close()
        End If
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        If Not WindowManager.TryRestoreWindowLayout(Me, WindowManager.KindNewSpec, _layoutInstanceKey) Then
            UiState.ClampDialogToWorkingArea(Me)
        End If
        LoadProjects()
        ApplyDialogTheme()
        UpdateRemoveAttachmentButton()
        UpdateAudioPreviewButton()
        AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged

        ' When a valid project is already pre-selected (the dialog opens on the selected repository or only one
        ' project is registered), the cursor starts where typing starts, in the description; otherwise it starts
        ' at the project dropdown.
        If cmbProject.SelectedIndex >= 0 AndAlso (_defaultProjectMatched OrElse cmbProject.Items.Count = 1) Then
            Me.ActiveControl = txtDescription
        End If
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If Not IsDisposed Then ApplyDialogTheme()
    End Sub

    Protected Overrides Sub OnKeyDown(e As KeyEventArgs)
        MyBase.OnKeyDown(e)
        If e.Control AndAlso Not e.Alt AndAlso Not e.Shift AndAlso e.KeyCode = Keys.V Then
            Dim canPasteAttach = False
            Try
                canPasteAttach = (Me.ActiveControl Is lstAttachments) OrElse
                    (Not Clipboard.ContainsText() AndAlso (Clipboard.ContainsImage() OrElse Clipboard.ContainsFileDropList()))
            Catch
            End Try
            If canPasteAttach Then
                BtnPasteImage_Click(Me, EventArgs.Empty)
                e.Handled = True
                e.SuppressKeyPress = True
            End If
        End If
    End Sub

    Private Sub CmbComplexity_SelectedIndexChanged(sender As Object, e As EventArgs)
        Dim exact = If(cmbComplexity.SelectedItem?.ToString(), "").StartsWith("exact grade", StringComparison.OrdinalIgnoreCase)
        numGrade.Enabled = exact
        If lblGrade IsNot Nothing Then
            Dim p = ThemeService.Palette
            lblGrade.ForeColor = If(exact, p.TextPrimary, p.TextDisabled)
        End If
    End Sub

    ' Maps the dropdown selection to spec-draft.ps1's -Complexity parameter: Auto returns "" so capture-draft writes
    ' 'medium - not assessed at capture' (eligible for pq's rater); an exact grade 0-100 returns '<nn> pinned' with two
    ' digits at least, because a single digit d is read as d*10+5 (TASK-FLOW 0.71 section 47).
    Public Shared Function MapComplexitySelection(selected As String, grade As Integer) As String
        If String.IsNullOrWhiteSpace(selected) Then Return ""
        Dim trimmed = selected.Trim()
        If trimmed.StartsWith("Auto", StringComparison.OrdinalIgnoreCase) OrElse
           trimmed.IndexOf("not assessed at capture", StringComparison.OrdinalIgnoreCase) >= 0 Then
            Return ""
        End If
        If trimmed.StartsWith("exact grade", StringComparison.OrdinalIgnoreCase) Then
            Return Math.Max(0, Math.Min(100, grade)).ToString("00", CultureInfo.InvariantCulture) & " pinned"
        End If
        If trimmed.StartsWith("light", StringComparison.OrdinalIgnoreCase) Then Return "light"
        If trimmed.StartsWith("hard", StringComparison.OrdinalIgnoreCase) Then Return "hard"
        If trimmed.StartsWith("medium", StringComparison.OrdinalIgnoreCase) Then Return "medium - level picked by the owner at capture"
        Return ""
    End Function

    ' ThemeService has no list-box branch (a CheckedListBox on another form would change with it), so the attachments
    ' list takes the same field colours the text boxes get; left alone it stays white on the dark theme.
    Private Sub ApplyDialogTheme()
        ThemeService.ApplyTheme(Me)
        Dim p = ThemeService.Palette
        lstAttachments.BackColor = If(ThemeService.IsDark, p.SurfaceSunken, p.WindowBackground)
        lstAttachments.ForeColor = p.TextPrimary
        If lblGrade IsNot Nothing Then
            lblGrade.ForeColor = If(numGrade.Enabled, p.TextPrimary, p.TextDisabled)
        End If
    End Sub

    Private Sub LoadProjects()
        cmbProject.Items.Clear()
        _defaultProjectMatched = False
        Dim repos = PortfolioState.GetRepos()
        Dim selIdx = -1

        For i = 0 To repos.Count - 1
            Dim r = repos(i)
            cmbProject.Items.Add(r.Key)
            If Not String.IsNullOrWhiteSpace(_defaultProjectKey) AndAlso r.Key.Equals(_defaultProjectKey, StringComparison.OrdinalIgnoreCase) Then
                selIdx = i
            End If
        Next

        If selIdx >= 0 Then
            _defaultProjectMatched = True
            cmbProject.SelectedIndex = selIdx
        ElseIf cmbProject.Items.Count > 0 Then
            cmbProject.SelectedIndex = 0
        End If
    End Sub

    Private Sub RdoType_CheckedChanged(sender As Object, e As EventArgs)
        Dim current = txtSlug.Text.Trim()
        Dim baseSlug = current
        For Each prefix In {"bugfix-", "hotfix-"}
            If baseSlug.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) Then
                baseSlug = baseSlug.Substring(prefix.Length)
            End If
        Next

        If rdoBug.Checked Then
            txtSlug.Text = "bugfix-" & baseSlug
        ElseIf rdoHotfix.Checked Then
            txtSlug.Text = "hotfix-" & baseSlug
        Else
            txtSlug.Text = baseSlug
        End If

        ' An urgent blocker goes first in the queue: the type ticks the pin box, and leaving the type takes back only
        ' a tick the type made.
        If rdoHotfix.Checked AndAlso Not chkPin.Checked Then
            chkPin.Checked = True
            _pinTickedByType = True
        ElseIf Not rdoHotfix.Checked AndAlso _pinTickedByType Then
            chkPin.Checked = False
            _pinTickedByType = False
        End If
    End Sub

    Private Async Sub BtnDraft_Click(sender As Object, e As EventArgs)
        Dim projKey = cmbProject.SelectedItem?.ToString()
        Dim slug = txtSlug.Text.Trim()
        Dim desc = txtDescription.Text.Trim()
        Dim comp = If(cmbComplexity.SelectedItem?.ToString(), "")
        Dim pin = chkPin.Checked
        Dim allowClosedDup = chkAllowClosedDup.Visible AndAlso chkAllowClosedDup.Checked

        If String.IsNullOrWhiteSpace(projKey) Then
            SetStatus("Please select a target repository project.", isError:=True)
            Return
        End If

        ' An empty slug or the bare type prefix is fine: spec-draft names the ticket from the description.
        If String.IsNullOrWhiteSpace(desc) Then
            SetStatus(EmptyDescriptionMessage, isError:=True)
            txtDescription.Focus()
            Return
        End If

        Dim compToken = MapComplexitySelection(comp, CInt(numGrade.Value))

        btnDraft.Enabled = False
        btnCancel.Enabled = False
        SetStatus("Creating specification..", isError:=False)

        Dim attachments As New List(Of String)
        For Each item In lstAttachments.Items
            Dim att = TryCast(item, AttachmentItem)
            attachments.Add(If(att IsNot Nothing, att.FilePath, item.ToString()))
        Next

        _capturing = True
        Dim res As CliResult = Nothing
        Try
            res = Await PqCli.DraftSpecAsync(projKey, slug, desc, compToken, pin, attachments, allowClosedDup)
        Finally
            _capturing = False
        End Try
        If IsDisposed Then Return
        If res.Success Then
            ResultText = res.Output.Trim()
            RaiseEvent SpecDrafted(Me, ResultText)
            If Me.Modal Then
                Me.DialogResult = DialogResult.OK
            Else
                Me.Close()
            End If
        Else
            If res.ExitCode = 3 Then
                chkAllowClosedDup.Visible = True
                chkAllowClosedDup.Checked = True
                SetStatus(res.Message & " Tick 'Create anyway' and click Create Specification to capture a regression.", isError:=True)
            Else
                SetStatus(res.Message, isError:=True)
            End If
            btnDraft.Enabled = True
            btnCancel.Enabled = True
        End If
    End Sub

    Private Async Sub BtnDictate_Click(sender As Object, e As EventArgs)
        If _dictating OrElse _capturing OrElse IsDisposed Then Return
        _dictating = True
        If btnDictate IsNot Nothing Then btnDictate.Enabled = False
        SetStatus("Starting voice dictation..", isError:=False)
        Dim capturedAudioPath = ""
        Try
            Dim res = Await VoiceDictationCoordinator.DefaultInstance.DictateInlineTextAsync(
                Me,
                txtDescription.Text,
                Sub(wavPath As String)
                    capturedAudioPath = If(wavPath, "").Trim()
                End Sub)
            If IsDisposed Then Return

            If res Is Nothing OrElse res.Cancelled Then
                SetStatus("", isError:=False)
                Return
            End If

            If res.FellBackToTyping Then
                Dim guidance = If(res.MicDiagnostic IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(res.MicDiagnostic.GuidanceMessage),
                                  res.MicDiagnostic.GuidanceMessage,
                                  "Microphone is unavailable. Typing and file attachments keep working without blocking.")
                SetStatus(guidance, isError:=False)
                txtDescription.Focus()
                Return
            End If

            If res.Succeeded Then
                Dim audioToAttach = If(res.HasAudio, res.PreservedAudioPath.Trim(), capturedAudioPath)
                If res.HasText Then
                    txtDescription.Text = res.CombinedText
                    txtDescription.SelectionStart = txtDescription.TextLength
                    txtDescription.Focus()
                End If
                If audioToAttach.Length > 0 Then
                    AddAttachment(audioToAttach)
                    _lastVoiceAudioPath = audioToAttach
                End If
                UpdateAudioPreviewButton()
                If res.HasText AndAlso audioToAttach.Length > 0 Then
                    SetStatus("Voice transcript inserted and original audio clip attached.", isError:=False)
                ElseIf audioToAttach.Length > 0 Then
                    SetStatus("Original audio clip attached. You can type a description or play the recording.", isError:=False)
                ElseIf Not String.IsNullOrWhiteSpace(res.WarningMessage) Then
                    SetStatus(res.WarningMessage, isError:=False)
                Else
                    SetStatus("Voice dictation finished.", isError:=False)
                End If
            Else
                Dim errMsg = If(Not String.IsNullOrWhiteSpace(res.ErrorMessage),
                                res.ErrorMessage,
                                "Voice dictation could not complete. Typing and file attachments keep working.")
                SetStatus(errMsg, isError:=True)
            End If
        Catch ex As Exception
            If IsDisposed Then Return
            SetStatus($"Voice dictation failed: {ex.Message}. Typing and file attachments keep working.", isError:=True)
        Finally
            _dictating = False
            If Not IsDisposed AndAlso btnDictate IsNot Nothing Then
                btnDictate.Enabled = True
            End If
        End Try
    End Sub

    Private Function EnsureAudioPreviewPlayer() As IVoiceAudioPreviewPlayer
        If _audioPreviewPlayer Is Nothing Then
            _audioPreviewPlayer = New VoiceAudioPreviewPlayer()
        End If
        If Not _audioPlayerSubscribed Then
            AddHandler _audioPreviewPlayer.PlaybackStopped, AddressOf OnAudioPlaybackStopped
            _audioPlayerSubscribed = True
        End If
        Return _audioPreviewPlayer
    End Function

    Private Function ResolveAudioPreviewPath() As String
        If lstAttachments Is Nothing Then Return ""
        For Each item In lstAttachments.SelectedItems
            Dim att = TryCast(item, AttachmentItem)
            Dim p = If(att IsNot Nothing, att.FilePath, item.ToString())
            If Not String.IsNullOrWhiteSpace(p) AndAlso String.Equals(Path.GetExtension(p), ".wav", StringComparison.OrdinalIgnoreCase) Then
                Return p
            End If
        Next
        If Not String.IsNullOrWhiteSpace(_lastVoiceAudioPath) Then
            For Each item In lstAttachments.Items
                Dim att = TryCast(item, AttachmentItem)
                Dim p = If(att IsNot Nothing, att.FilePath, item.ToString())
                If String.Equals(p, _lastVoiceAudioPath, StringComparison.OrdinalIgnoreCase) Then
                    Return p
                End If
            Next
        End If
        For Each item In lstAttachments.Items
            Dim att = TryCast(item, AttachmentItem)
            Dim p = If(att IsNot Nothing, att.FilePath, item.ToString())
            If Not String.IsNullOrWhiteSpace(p) AndAlso String.Equals(Path.GetExtension(p), ".wav", StringComparison.OrdinalIgnoreCase) Then
                Return p
            End If
        Next
        Return ""
    End Function

    Private Sub UpdateAudioPreviewButton()
        If btnPlayAudio Is Nothing Then Return
        Dim isPlaying = (_audioPreviewPlayer IsNot Nothing AndAlso _audioPreviewPlayer.IsPlaying)
        If isPlaying Then
            btnPlayAudio.Text = "⏹ &Stop Audio"
            btnPlayAudio.Enabled = True
        Else
            btnPlayAudio.Text = "▶ Play A&udio"
            btnPlayAudio.Enabled = (ResolveAudioPreviewPath().Length > 0)
        End If
    End Sub

    Private Sub BtnPlayAudio_Click(sender As Object, e As EventArgs)
        Dim player = EnsureAudioPreviewPlayer()
        If player.IsPlaying Then
            player.[Stop]()
            UpdateAudioPreviewButton()
            Return
        End If

        Dim target = ResolveAudioPreviewPath()
        If target.Length = 0 Then
            SetStatus("Attach or record a WAV audio clip to play a preview.", isError:=True)
            UpdateAudioPreviewButton()
            Return
        End If

        If Not player.Play(target) Then
            SetStatus(If(String.IsNullOrWhiteSpace(player.LastError), "Could not play audio clip.", player.LastError), isError:=True)
        End If
        UpdateAudioPreviewButton()
    End Sub

    Private Sub OnAudioPlaybackStopped(sender As Object, e As VoicePlaybackStoppedEventArgs)
        Dim apply = Sub()
                        If IsDisposed Then Return
                        UpdateAudioPreviewButton()
                        If e IsNot Nothing AndAlso e.Reason = VoicePlaybackEndReason.Failed AndAlso Not String.IsNullOrWhiteSpace(e.Message) Then
                            SetStatus($"Audio preview failed: {e.Message}", isError:=True)
                        End If
                    End Sub
        If IsDisposed Then Return
        If IsHandleCreated AndAlso InvokeRequired Then
            Try
                BeginInvoke(apply)
            Catch
            End Try
        Else
            apply()
        End If
    End Sub

    Private Sub BtnAddFile_Click(sender As Object, e As EventArgs)
        Using dlg As New OpenFileDialog With {
            .Title = "Attach files to the specification",
            .Multiselect = True,
            .CheckFileExists = True
        }
            If dlg.ShowDialog(Me) <> DialogResult.OK Then Return
            For Each f In dlg.FileNames
                AddAttachment(f)
            Next
        End Using
    End Sub

    ' The clipboard holds either a picture (a screenshot) or files copied in Explorer; both become attachments.
    Private Sub BtnPasteImage_Click(sender As Object, e As EventArgs)
        Try
            If Clipboard.ContainsImage() Then
                Using img = Clipboard.GetImage()
                    If img Is Nothing Then
                        SetStatus("The clipboard image could not be read. Copy the screenshot again.", isError:=True)
                        Return
                    End If
                    FileDoCli.CreateDirectory(_pasteDir, permanent:=True)
                    Dim baseName = $"screenshot-{Date.Now:yyyyMMdd-HHmmss}"
                    Dim target = Path.Combine(_pasteDir, baseName & ".png")
                    Dim n = 2
                    While File.Exists(target)
                        target = Path.Combine(_pasteDir, $"{baseName}-{n}.png")
                        n += 1
                    End While
                    img.Save(target, Imaging.ImageFormat.Png)
                    AddAttachment(target, isPasted:=True)
                    SetStatus($"Attached pasted screenshot: {Path.GetFileName(target)}", isError:=False)
                End Using
            ElseIf Clipboard.ContainsFileDropList() Then
                For Each f In Clipboard.GetFileDropList()
                    If f IsNot Nothing Then AddAttachment(f)
                Next
            Else
                SetStatus("The clipboard has no image or file. Take a screenshot (Win+Shift+S) and press Paste Image or Ctrl+V.", isError:=True)
            End If
        Catch ex As Exception
            SetStatus($"The clipboard could not be read: {ex.Message}", isError:=True)
        End Try
    End Sub

    Private Sub TxtDescription_TextChanged(sender As Object, e As EventArgs)
        If Not String.IsNullOrWhiteSpace(txtDescription.Text) AndAlso
           String.Equals(lblStatus.Text, EmptyDescriptionMessage, StringComparison.Ordinal) Then
            SetStatus("", isError:=False)
        End If
    End Sub

    Private Sub UpdateRemoveAttachmentButton()
        If btnRemoveAttachment Is Nothing OrElse lstAttachments Is Nothing Then Return
        btnRemoveAttachment.Enabled = (lstAttachments.SelectedItems.Count > 0)
    End Sub

    Private Sub LstAttachments_SelectedIndexChanged(sender As Object, e As EventArgs)
        UpdateRemoveAttachmentButton()
        UpdateAudioPreviewButton()
    End Sub

    Private Sub BtnRemoveAttachment_Click(sender As Object, e As EventArgs)
        Dim selected As New List(Of Object)
        For Each item In lstAttachments.SelectedItems
            selected.Add(item)
        Next
        If selected.Count = 0 Then
            UpdateRemoveAttachmentButton()
            Return
        End If
        Dim removedLastAudio = False
        For Each item In selected
            Dim att = TryCast(item, AttachmentItem)
            Dim pathStr = If(att IsNot Nothing, att.FilePath, item.ToString())
            If Not String.IsNullOrWhiteSpace(_lastVoiceAudioPath) AndAlso
               String.Equals(pathStr, _lastVoiceAudioPath, StringComparison.OrdinalIgnoreCase) Then
                removedLastAudio = True
            End If
            lstAttachments.Items.Remove(item)
        Next
        If removedLastAudio Then
            _lastVoiceAudioPath = ""
            If _audioPreviewPlayer IsNot Nothing AndAlso _audioPreviewPlayer.IsPlaying Then
                _audioPreviewPlayer.[Stop]()
            End If
        End If
        UpdateRemoveAttachmentButton()
        UpdateAudioPreviewButton()
        If selected.Count = 1 Then
            Dim att = TryCast(selected(0), AttachmentItem)
            Dim name = If(att IsNot Nothing, Path.GetFileName(att.FilePath), Path.GetFileName(selected(0).ToString()))
            SetStatus($"Removed attachment: {name}", isError:=False)
        Else
            SetStatus($"Removed {selected.Count} attachments.", isError:=False)
        End If
    End Sub

    Public Shared Function FormatAttachmentLabel(filePath As String, isPasted As Boolean) As String
        Dim name = Path.GetFileName(filePath)
        If String.IsNullOrEmpty(name) Then name = filePath
        Return If(isPasted, $"{name} (pasted)", name)
    End Function

    Public Shared Function ShouldOfferErrorDetails(msg As String) As Boolean
        Return Not String.IsNullOrEmpty(msg) AndAlso
            (msg.Length > 100 OrElse msg.IndexOf(vbLf, StringComparison.Ordinal) >= 0 OrElse msg.IndexOf(vbCr, StringComparison.Ordinal) >= 0)
    End Function

    Private Sub LstAttachments_MouseMove(sender As Object, e As MouseEventArgs)
        Dim idx = lstAttachments.IndexFromPoint(e.Location)
        If idx = _hoveredAttachmentIndex Then Return
        _hoveredAttachmentIndex = idx
        If idx >= 0 AndAlso idx < lstAttachments.Items.Count Then
            Dim att = TryCast(lstAttachments.Items(idx), AttachmentItem)
            tipDialog?.SetToolTip(lstAttachments, If(att IsNot Nothing, att.FilePath, lstAttachments.Items(idx).ToString()))
        Else
            tipDialog?.SetToolTip(lstAttachments, "")
        End If
    End Sub

    Private Sub LstAttachments_MouseLeave(sender As Object, e As EventArgs)
        _hoveredAttachmentIndex = -1
        tipDialog?.SetToolTip(lstAttachments, "")
    End Sub

    Private Sub AddAttachment(filePath As String, Optional isPasted As Boolean = False)
        If filePath.Contains(";"c) Then
            SetStatus($"A file name with ';' cannot be attached: {Path.GetFileName(filePath)}. Rename it and add it again.", isError:=True)
            Return
        End If
        If Not File.Exists(filePath) Then
            SetStatus($"Only files can be attached: {filePath}", isError:=True)
            Return
        End If
        For Each item In lstAttachments.Items
            Dim existing = TryCast(item, AttachmentItem)
            Dim existingPath = If(existing IsNot Nothing, existing.FilePath, item.ToString())
            If String.Equals(existingPath, filePath, StringComparison.OrdinalIgnoreCase) Then Return
        Next
        lstAttachments.Items.Add(New AttachmentItem(filePath, isPasted))
        UpdateRemoveAttachmentButton()
        UpdateAudioPreviewButton()
    End Sub

    ' The pasted images must outlive the capture that copies them, so the window stays open while it runs.
    Protected Overrides Sub OnFormClosing(e As FormClosingEventArgs)
        If _capturing Then
            e.Cancel = True
            SetStatus("The specification is being created. Wait for it to finish.", isError:=False)
        End If
        MyBase.OnFormClosing(e)
    End Sub

    ' Completion and cancellation both close the dialog; the pasted images and theme subscription go with it.
    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        If _audioPreviewPlayer IsNot Nothing Then
            If _audioPlayerSubscribed Then
                RemoveHandler _audioPreviewPlayer.PlaybackStopped, AddressOf OnAudioPlaybackStopped
                _audioPlayerSubscribed = False
            End If
            Try
                _audioPreviewPlayer.[Stop]()
            Catch
            End Try
            Try
                _audioPreviewPlayer.Dispose()
            Catch
            End Try
            _audioPreviewPlayer = Nothing
        End If
        tipDialog?.Dispose()
        MyBase.OnFormClosed(e)
        Try
            If Directory.Exists(_pasteDir) Then FileDoCli.DeletePath(_pasteDir, permanent:=True, noUndo:=True)
        Catch ex As IOException
            Diagnostics.Debug.WriteLine($"FormNewSpec: could not remove {_pasteDir}: {ex.Message}")
        Catch ex As UnauthorizedAccessException
            Diagnostics.Debug.WriteLine($"FormNewSpec: could not remove {_pasteDir}: {ex.Message}")
        End Try
    End Sub

    Private Sub BtnCopyError_Click(sender As Object, e As EventArgs)
        If String.IsNullOrEmpty(_lastErrorFullText) Then Return
        Try
            Clipboard.SetText(_lastErrorFullText)
            btnCopyError.Text = "Copied"
        Catch ex As Exception
            tipDialog?.SetToolTip(btnCopyError, $"Could not copy: {ex.Message}")
        End Try
    End Sub

    Private Sub BtnViewError_Click(sender As Object, e As EventArgs)
        If String.IsNullOrEmpty(_lastErrorFullText) Then Return
        Using dlg As New Form()
            dlg.SuspendLayout()
            dlg.Text = "Error Details"
            dlg.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
            dlg.AutoScaleMode = AutoScaleMode.Font
            dlg.ClientSize = New Size(680, 420)
            dlg.MinimumSize = New Size(480, 300)
            dlg.FormBorderStyle = FormBorderStyle.Sizable
            dlg.MaximizeBox = True
            dlg.MinimizeBox = True
            dlg.StartPosition = FormStartPosition.CenterParent
            dlg.Font = New Font("Segoe UI", 9.0F)

            Dim txtFull As New TextBox With {
                .Name = "txtFullError",
                .Dock = DockStyle.Fill,
                .Multiline = True,
                .ReadOnly = True,
                .WordWrap = True,
                .ScrollBars = ScrollBars.Vertical,
                .Font = New Font("Consolas", 9.5F),
                .BorderStyle = BorderStyle.None,
                .Text = _lastErrorFullText,
                .AccessibleName = "Full error message"
            }
            Dim pnlDlgBottom As New Panel With {
                .Name = "pnlBottom",
                .Dock = DockStyle.Bottom,
                .Size = New Size(dlg.ClientSize.Width, 48),
                .Padding = New Padding(12, 8, 12, 8)
            }
            pnlDlgBottom.SuspendLayout()
            Dim btnDlgCopy As New Button With {
                .Name = "btnDlgCopy",
                .Text = "&Copy",
                .Dock = DockStyle.Left,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .MinimumSize = New Size(88, 32),
                .Padding = New Padding(10, 0, 10, 0)
            }
            AddHandler btnDlgCopy.Click, Sub()
                                             Try
                                                 Clipboard.SetText(_lastErrorFullText)
                                                 btnDlgCopy.Text = "Copied"
                                             Catch
                                             End Try
                                         End Sub
            Dim btnDlgClose As New Button With {
                .Name = "btnDlgClose",
                .Text = "Close",
                .Dock = DockStyle.Right,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .MinimumSize = New Size(88, 32),
                .Padding = New Padding(10, 0, 10, 0)
            }
            AddHandler btnDlgClose.Click, Sub() dlg.Close()
            pnlDlgBottom.Controls.AddRange({btnDlgCopy, btnDlgClose})
            dlg.Controls.Add(txtFull)
            dlg.Controls.Add(pnlDlgBottom)
            dlg.AcceptButton = btnDlgClose
            dlg.CancelButton = btnDlgClose
            pnlDlgBottom.ResumeLayout(False)
            pnlDlgBottom.PerformLayout()
            dlg.ResumeLayout(False)
            dlg.PerformLayout()
            UiState.ClampDialogToWorkingArea(dlg)
            ThemeService.ApplyTheme(dlg)
            dlg.ShowDialog(Me)
        End Using
    End Sub

    Private Sub SetStatus(msg As String, isError As Boolean)
        Dim fullText = If(msg, "")
        Dim clean = fullText.Replace(vbCrLf, " ").Replace(vbLf, " ").Trim()
        lblStatus.Text = clean
        lblStatus.ForeColor = If(isError, ThemeService.Palette.StatusDanger, ThemeService.Palette.Accent)
        tipDialog?.SetToolTip(lblStatus, fullText)
        _lastErrorFullText = If(isError, fullText, "")
        If btnCopyError IsNot Nothing Then btnCopyError.Text = "Copy error"
        If pnlErrorActions IsNot Nothing Then
            pnlErrorActions.Visible = isError AndAlso ShouldOfferErrorDetails(_lastErrorFullText)
        End If
    End Sub
End Class
