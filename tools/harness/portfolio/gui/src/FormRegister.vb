Option Explicit On
Option Strict On

Imports System.Text.RegularExpressions

''' <summary>
''' Display wrapper pairing a pq permissionMode wire value with plain-language copy.
''' </summary>
Public Class PermissionModeOption
    Public ReadOnly Property WireValue As String
    Public ReadOnly Property DisplayText As String
    Public ReadOnly Property Description As String
    Public ReadOnly Property IsMostPermissive As Boolean

    Public Sub New(wireValue As String, displayText As String, description As String, Optional isMostPermissive As Boolean = False)
        Me.WireValue = wireValue
        Me.DisplayText = displayText
        Me.Description = description
        Me.IsMostPermissive = isMostPermissive
    End Sub

    Public Overrides Function ToString() As String
        Return DisplayText
    End Function
End Class

''' <summary>
''' Repository registration dialog per APP-BEHAVIOUR, BUTTONS, and APP-STYLE.
''' </summary>
Public Class FormRegister
    Inherits Form

    Private lblSubIntro As Label
    Private txtPath As TextBox
    Private btnBrowse As Button
    Private txtKey As TextBox
    Private cmbPermission As ComboBox
    Private lblPermHint As Label
    Private chkEnable As CheckBox
    Private lblSubEnableNote As Label
    Private btnRegister As Button
    Private btnCancel As Button
    Private lblMsg As Label
    Private _submitting As Boolean = False
    Private _msgTone As String = "none"

    Public Event RepositoryRegistered As EventHandler(Of String)

    ' What pq printed, for the main window's console.
    Public Property ResultText As String = ""

    Public Shared Function GetPermissionModeOptions() As PermissionModeOption()
        Return {
            New PermissionModeOption(
                "bypassPermissions",
                "Full automatic access - run tools without prompts (most permissive)",
                "Most permissive (default): automated runs can edit files and run commands without confirmation prompts.",
                isMostPermissive:=True),
            New PermissionModeOption(
                "acceptEdits",
                "Auto-accept file edits - ask before running commands",
                "Automated runs apply file edits directly but still require permission for other tools or commands."),
            New PermissionModeOption(
                "auto",
                "Automatic (provider default) - let the agent choose",
                "Uses the AI agent's own automatic permission policy for unattended work."),
            New PermissionModeOption(
                "manual",
                "Manual approval - require approval for each action",
                "Asks for approval before edits and commands; best for supervised sessions rather than unattended runs."),
            New PermissionModeOption(
                "dontAsk",
                "Pre-approved only - block actions not already allowed",
                "Never prompts; runs only actions already allowed in the project settings and denies everything else."),
            New PermissionModeOption(
                "plan",
                "Plan only (read-only) - inspect and propose changes",
                "Read-only planning mode; automated runs analyze and plan work without editing files or running tools.")
        }
    End Function

    Public Shared Function FormatRegistrationError(rawMessage As String) As String
        Dim trimmed = If(rawMessage, "").Trim()
        If trimmed = "" Then
            Return "Registration could not be completed. Check the folder path and try again."
        End If

        Dim m = Regex.Match(trimmed, "^(?:pq:\s*)?([A-Za-z][A-Za-z0-9]*)\s*-\s*(.+)$", RegexOptions.Singleline)
        If Not m.Success Then
            Return trimmed
        End If

        Dim code = m.Groups(1).Value
        Dim detail = m.Groups(2).Value.Trim()

        Select Case code
            Case "StampMissing"
                Return "This folder is not set up for the portfolio yet. Initialize the project or adopt the SZA Unified Rules in that folder first (run /adopt-canon in an assistant session there), then register it again."
            Case "RepoKeyInvalid"
                Return "The repository key is not valid. Enter a short lowercase name starting with a letter and a non-digit second character, using only letters, digits, and hyphens (for example, my-app)."
            Case "RepoKeyTaken"
                Dim km = Regex.Match(detail, "^key '([^']+)' is registered for (.+)$")
                If km.Success Then
                    Return $"The repository key '{km.Groups(1).Value}' is already used by another project ({km.Groups(2).Value.Trim()}). Enter a different Repository Key and try again."
                End If
                Return "That repository key is already used by another registered project. Enter a different Repository Key and try again."
            Case "RepoPathNotAbsolute"
                Return "Please enter a full folder path (for example, C:\Projects\my-app) or choose the folder with Browse.."
            Case Else
                Return trimmed
        End Select
    End Function

    Public Sub New()
        InitializeComponent()
    End Sub

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.Text = "Register Repository into Portfolio"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(640, 490)
        Me.MinimumSize = New Size(500, 430)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = True
        Me.StartPosition = FormStartPosition.CenterParent
        Me.Font = New Font("Segoe UI", 9.0F)

        Dim tblMain As New TableLayoutPanel With {
            .Name = "tblMain",
            .Dock = DockStyle.Fill,
            .Padding = New Padding(20, 14, 20, 8),
            .ColumnCount = 1,
            .RowCount = 11
        }
        tblMain.SuspendLayout()
        tblMain.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        For i = 0 To 9
            tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        Next
        tblMain.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))

        lblSubIntro = New Label With {
            .Name = "lblSubIntro",
            .Text = "Add an initialized project folder to your portfolio so you can monitor and run its tickets.",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .UseCompatibleTextRendering = True,
            .Margin = New Padding(0, 0, 0, 10),
            .AccessibleName = "Register Repository Description"
        }

        Dim lblPath As New Label With {
            .Text = "Repository &Path:",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Margin = New Padding(0, 0, 0, 4)
        }

        Dim tblPath As New TableLayoutPanel With {
            .Name = "tblPath",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .ColumnCount = 2,
            .RowCount = 1,
            .Margin = New Padding(0, 0, 0, 10)
        }
        tblPath.SuspendLayout()
        tblPath.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblPath.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblPath.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        txtPath = New TextBox With {
            .Anchor = AnchorStyles.Left Or AnchorStyles.Right,
            .Margin = New Padding(0, 2, 10, 0),
            .AccessibleName = "Repository Path Text"
        }

        btnBrowse = New Button With {
            .Name = "btnBrowse",
            .Text = "&Browse..",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(96, 30),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = Padding.Empty,
            .AccessibleName = "Browse Folder Button",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnBrowse.Click, AddressOf BtnBrowse_Click

        tblPath.Controls.Add(txtPath, 0, 0)
        tblPath.Controls.Add(btnBrowse, 1, 0)

        ' Left empty, the registry derives the key from the folder name with its own rule (^[a-z][a-z0-9-]*$).
        Dim lblKey As New Label With {
            .Text = "Repository &Key (optional):",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Margin = New Padding(0, 0, 0, 4)
        }
        txtKey = New TextBox With {
            .Dock = DockStyle.Fill,
            .PlaceholderText = "optional short name; auto-generated from folder name",
            .Margin = New Padding(0, 0, 0, 10),
            .AccessibleName = "Repository Key Input"
        }

        Dim lblPerm As New Label With {
            .Text = "Permission &Mode:",
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .Margin = New Padding(0, 0, 0, 4)
        }
        cmbPermission = New ComboBox With {
            .Dock = DockStyle.Fill,
            .DropDownStyle = ComboBoxStyle.DropDownList,
            .Margin = New Padding(0, 0, 0, 4),
            .AccessibleName = "Permission Mode Dropdown"
        }
        cmbPermission.Items.AddRange(GetPermissionModeOptions())
        cmbPermission.SelectedIndex = 0

        lblPermHint = New Label With {
            .Name = "lblPermHint",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .UseCompatibleTextRendering = True,
            .Margin = New Padding(0, 0, 0, 10),
            .AccessibleName = "Selected Permission Mode Description"
        }

        ' Default unchecked so health checks can inspect the project before automatic runs begin.
        chkEnable = New CheckBox With {
            .Text = "&Start automatic ticket runs immediately after registering",
            .AutoSize = True,
            .Checked = False,
            .Margin = New Padding(0, 0, 0, 2),
            .AccessibleName = "Enable automatic runs immediately checkbox"
        }

        lblSubEnableNote = New Label With {
            .Name = "lblSubEnableNote",
            .Text = "Left unchecked by default so health checks can inspect the project before automatic runs begin.",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .UseCompatibleTextRendering = True,
            .Margin = New Padding(18, 0, 0, 10),
            .AccessibleName = "Automatic runs default note"
        }

        lblMsg = New Label With {
            .Name = "lblMsg",
            .Dock = DockStyle.Fill,
            .AutoSize = False,
            .MinimumSize = New Size(0, 64),
            .UseCompatibleTextRendering = True,
            .Margin = New Padding(0, 0, 0, 4),
            .AccessibleName = "Registration status message"
        }

        tblMain.Controls.Add(lblSubIntro, 0, 0)
        tblMain.Controls.Add(lblPath, 0, 1)
        tblMain.Controls.Add(tblPath, 0, 2)
        tblMain.Controls.Add(lblKey, 0, 3)
        tblMain.Controls.Add(txtKey, 0, 4)
        tblMain.Controls.Add(lblPerm, 0, 5)
        tblMain.Controls.Add(cmbPermission, 0, 6)
        tblMain.Controls.Add(lblPermHint, 0, 7)
        tblMain.Controls.Add(chkEnable, 0, 8)
        tblMain.Controls.Add(lblSubEnableNote, 0, 9)
        tblMain.Controls.Add(lblMsg, 0, 10)

        Dim pnlBottom As New TableLayoutPanel With {
            .Name = "pnlBottom",
            .Dock = DockStyle.Bottom,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Padding = New Padding(20, 8, 20, 12),
            .ColumnCount = 2,
            .RowCount = 1
        }
        pnlBottom.SuspendLayout()
        pnlBottom.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlBottom.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        pnlBottom.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        Dim pnlButtons As New FlowLayoutPanel With {
            .Name = "pnlButtons",
            .FlowDirection = FlowDirection.LeftToRight,
            .WrapContents = False,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Margin = Padding.Empty,
            .Padding = Padding.Empty
        }
        pnlButtons.SuspendLayout()

        btnRegister = New Button With {
            .Name = "btnRegister",
            .Text = "➕ &Register",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(110, 34),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 0, 8, 0),
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .AccessibleName = "Register Repository Button",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnRegister.Click, AddressOf BtnRegister_Click

        btnCancel = New Button With {
            .Name = "btnCancel",
            .Text = "Cancel",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(95, 34),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = Padding.Empty,
            .AccessibleName = "Cancel Button",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnCancel.Click, AddressOf BtnCancel_Click

        pnlButtons.Controls.AddRange({btnRegister, btnCancel})
        pnlBottom.Controls.Add(pnlButtons, 1, 0)

        UpdatePermissionHint(Nothing, EventArgs.Empty)

        AddHandler txtPath.TextChanged, AddressOf ClearStaleMessage
        AddHandler txtKey.TextChanged, AddressOf ClearStaleMessage
        AddHandler cmbPermission.SelectedIndexChanged, AddressOf ClearStaleMessage
        AddHandler chkEnable.CheckedChanged, AddressOf ClearStaleMessage
        AddHandler cmbPermission.SelectedIndexChanged, AddressOf UpdatePermissionHint

        Me.Controls.Add(tblMain)
        Me.Controls.Add(pnlBottom)

        ' APP-BEHAVIOUR Rule 1
        Me.AcceptButton = btnRegister
        Me.CancelButton = btnCancel

        ' Tab Order
        tblMain.TabIndex = 0
        tblPath.TabIndex = 0
        txtPath.TabIndex = 0
        btnBrowse.TabIndex = 1
        txtKey.TabIndex = 1
        cmbPermission.TabIndex = 2
        chkEnable.TabIndex = 3
        pnlBottom.TabIndex = 1
        pnlButtons.TabIndex = 0
        btnRegister.TabIndex = 0
        btnCancel.TabIndex = 1

        pnlButtons.ResumeLayout(False)
        pnlButtons.PerformLayout()
        pnlBottom.ResumeLayout(False)
        pnlBottom.PerformLayout()
        tblPath.ResumeLayout(False)
        tblPath.PerformLayout()
        tblMain.ResumeLayout(False)
        tblMain.PerformLayout()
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
        If Not WindowManager.TryRestoreWindowLayout(Me, WindowManager.KindRegister) Then
            UiState.ClampDialogToWorkingArea(Me)
        End If
    End Sub

    Protected Overrides Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        ThemeService.ApplyTheme(Me)
        ApplyPermissionHintColor()
        ApplyMessageColor()
        AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        MyBase.OnFormClosed(e)
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If Not IsDisposed Then
            ThemeService.ApplyTheme(Me)
            ApplyPermissionHintColor()
            ApplyMessageColor()
        End If
    End Sub

    Public Function SelectedPermissionModeWireValue() As String
        Dim opt = TryCast(cmbPermission.SelectedItem, PermissionModeOption)
        If opt IsNot Nothing Then Return opt.WireValue
        Return If(cmbPermission.SelectedItem?.ToString(), "")
    End Function

    Private Sub UpdatePermissionHint(sender As Object, e As EventArgs)
        Dim opt = TryCast(cmbPermission.SelectedItem, PermissionModeOption)
        lblPermHint.Text = If(opt IsNot Nothing, opt.Description, "")
        ApplyPermissionHintColor()
    End Sub

    Private Sub ApplyPermissionHintColor()
        Dim p = ThemeService.Palette
        Dim opt = TryCast(cmbPermission.SelectedItem, PermissionModeOption)
        lblPermHint.ForeColor = If(opt IsNot Nothing AndAlso opt.IsMostPermissive, p.StatusWarning, p.TextMuted)
    End Sub

    Private Sub SetMessage(text As String, isError As Boolean)
        Dim clean = If(text, "")
        _msgTone = If(clean = "", "none", If(isError, "error", "info"))
        lblMsg.Text = clean
        ApplyMessageColor()
    End Sub

    Private Sub ApplyMessageColor()
        Dim p = ThemeService.Palette
        If _msgTone = "error" Then
            lblMsg.ForeColor = p.StatusDanger
        ElseIf _msgTone = "info" Then
            lblMsg.ForeColor = p.Accent
        Else
            lblMsg.ForeColor = p.TextPrimary
        End If
    End Sub

    Private Sub ClearStaleMessage(sender As Object, e As EventArgs)
        If _submitting OrElse btnRegister Is Nothing OrElse Not btnRegister.Enabled Then Return
        If lblMsg.Text <> "" Then
            SetMessage("", isError:=False)
        End If
    End Sub

    Private Sub BtnBrowse_Click(sender As Object, e As EventArgs)
        Using dlg As New FolderBrowserDialog()
            dlg.Description = "Select the root folder of an initialized project repository"
            If dlg.ShowDialog(Me) = DialogResult.OK Then
                txtPath.Text = dlg.SelectedPath
            End If
        End Using
    End Sub

    Private Async Sub BtnRegister_Click(sender As Object, e As EventArgs)
        Dim repoPath = txtPath.Text.Trim()
        Dim repoKey = txtKey.Text.Trim()
        Dim permMode = SelectedPermissionModeWireValue()
        Dim enable = chkEnable.Checked

        If String.IsNullOrWhiteSpace(repoPath) OrElse Not Directory.Exists(repoPath) Then
            SetMessage("Please select a valid existing directory path.", isError:=True)
            Return
        End If

        Dim fullPath As String
        Try
            fullPath = Path.GetFullPath(repoPath)
        Catch ex As Exception
            SetMessage($"Invalid directory path: {ex.Message}", isError:=True)
            Return
        End Try

        _submitting = True
        btnRegister.Enabled = False
        SetMessage("Registering repository in portfolio registry..", isError:=False)

        Dim args As New List(Of String) From {"register", "-Path", fullPath}
        If Not String.IsNullOrWhiteSpace(repoKey) Then args.AddRange({"-Key", repoKey})
        If Not String.IsNullOrWhiteSpace(permMode) Then args.AddRange({"-PermissionMode", permMode})
        If enable Then args.Add("-Enable")

        Dim succeeded = False
        Try
            Dim res = Await PqCli.RunSilentAsync(args.ToArray())
            If IsDisposed Then Return
            If res.Success Then
                succeeded = True
                ResultText = res.Output.Trim()
                RaiseEvent RepositoryRegistered(Me, ResultText)
                If Me.Modal Then
                    Me.DialogResult = DialogResult.OK
                Else
                    Me.Close()
                End If
            Else
                SetMessage(FormatRegistrationError(res.Message), isError:=True)
            End If
        Catch ex As Exception
            If Not IsDisposed Then SetMessage($"Registration failed: {ex.Message}", isError:=True)
        Finally
            _submitting = False
            If Not IsDisposed AndAlso Not succeeded Then btnRegister.Enabled = True
        End Try
    End Sub
End Class
