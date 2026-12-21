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
        Me.Text = "Register Repository into Portfolio"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(600, 472)
        Me.FormBorderStyle = FormBorderStyle.FixedDialog
        Me.MaximizeBox = False
        Me.MinimizeBox = False
        Me.StartPosition = FormStartPosition.CenterParent
        Me.Font = New Font("Segoe UI", 9.0F)

        lblSubIntro = New Label With {
            .Name = "lblSubIntro",
            .Text = "Add an initialized project folder to your portfolio so you can monitor and run its tickets.",
            .Location = New Point(20, 14),
            .Size = New Size(560, 28),
            .UseCompatibleTextRendering = True,
            .AccessibleName = "Register Repository Description"
        }

        Dim lblPath As New Label With {
            .Text = "Repository &Path:",
            .Location = New Point(20, 48),
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold)
        }
        txtPath = New TextBox With {
            .Location = New Point(20, 70),
            .Size = New Size(450, 26),
            .AccessibleName = "Repository Path Text"
        }

        btnBrowse = New Button With {
            .Name = "btnBrowse",
            .Text = "&Browse..",
            .Location = New Point(480, 68),
            .Size = New Size(100, 30),
            .AccessibleName = "Browse Folder Button",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnBrowse.Click, AddressOf BtnBrowse_Click

        ' Left empty, the registry derives the key from the folder name with its own rule (^[a-z][a-z0-9-]*$).
        Dim lblKey As New Label With {
            .Text = "Repository &Key (optional):",
            .Location = New Point(20, 108),
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold)
        }
        txtKey = New TextBox With {
            .Location = New Point(20, 130),
            .Size = New Size(560, 26),
            .PlaceholderText = "optional short name; auto-generated from folder name",
            .AccessibleName = "Repository Key Input"
        }

        Dim lblPerm As New Label With {
            .Text = "Permission &Mode:",
            .Location = New Point(20, 168),
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold)
        }
        cmbPermission = New ComboBox With {
            .Location = New Point(20, 190),
            .Size = New Size(560, 26),
            .DropDownStyle = ComboBoxStyle.DropDownList,
            .AccessibleName = "Permission Mode Dropdown"
        }
        cmbPermission.Items.AddRange(GetPermissionModeOptions())
        cmbPermission.SelectedIndex = 0

        lblPermHint = New Label With {
            .Name = "lblPermHint",
            .Location = New Point(20, 220),
            .Size = New Size(560, 36),
            .UseCompatibleTextRendering = True,
            .AccessibleName = "Selected Permission Mode Description"
        }

        ' Default unchecked so health checks can inspect the project before automatic runs begin.
        chkEnable = New CheckBox With {
            .Text = "&Start automatic ticket runs immediately after registering",
            .Location = New Point(20, 266),
            .AutoSize = True,
            .Checked = False,
            .AccessibleName = "Enable automatic runs immediately checkbox"
        }

        lblSubEnableNote = New Label With {
            .Name = "lblSubEnableNote",
            .Text = "Left unchecked by default so health checks can inspect the project before automatic runs begin.",
            .Location = New Point(38, 288),
            .Size = New Size(542, 34),
            .UseCompatibleTextRendering = True,
            .AccessibleName = "Automatic runs default note"
        }

        lblMsg = New Label With {
            .Name = "lblMsg",
            .Location = New Point(20, 328),
            .Size = New Size(560, 88),
            .UseCompatibleTextRendering = True,
            .AccessibleName = "Registration status message"
        }

        btnRegister = New Button With {
            .Name = "btnRegister",
            .Text = "➕ &Register",
            .Location = New Point(365, 426),
            .Size = New Size(110, 34),
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .AccessibleName = "Register Repository Button",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnRegister.Click, AddressOf BtnRegister_Click

        btnCancel = New Button With {
            .Name = "btnCancel",
            .Text = "Cancel",
            .Location = New Point(485, 426),
            .Size = New Size(95, 34),
            .AccessibleName = "Cancel Button",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnCancel.Click, Sub() Me.DialogResult = DialogResult.Cancel

        UpdatePermissionHint(Nothing, EventArgs.Empty)

        AddHandler txtPath.TextChanged, AddressOf ClearStaleMessage
        AddHandler txtKey.TextChanged, AddressOf ClearStaleMessage
        AddHandler cmbPermission.SelectedIndexChanged, AddressOf ClearStaleMessage
        AddHandler chkEnable.CheckedChanged, AddressOf ClearStaleMessage
        AddHandler cmbPermission.SelectedIndexChanged, AddressOf UpdatePermissionHint

        Me.Controls.AddRange({lblSubIntro, lblPath, txtPath, btnBrowse, lblKey, txtKey, lblPerm, cmbPermission, lblPermHint, chkEnable, lblSubEnableNote, lblMsg, btnRegister, btnCancel})

        ' APP-BEHAVIOUR Rule 1
        Me.AcceptButton = btnRegister
        Me.CancelButton = btnCancel

        ' Tab Order
        txtPath.TabIndex = 0
        btnBrowse.TabIndex = 1
        txtKey.TabIndex = 2
        cmbPermission.TabIndex = 3
        chkEnable.TabIndex = 4
        btnRegister.TabIndex = 5
        btnCancel.TabIndex = 6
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
                Me.DialogResult = DialogResult.OK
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
