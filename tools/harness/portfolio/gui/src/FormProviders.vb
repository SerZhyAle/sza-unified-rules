Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq

''' <summary>
''' Provider order dialog: which model providers spend tokens and in what order. The first checked provider works
''' until its usage limit is spent; the next one takes over only then. 'pq agents' reads and writes the choice
''' (agentOrder in repos.json); a running worker applies it to the next ticket it takes.
''' </summary>
Public Class FormProviders
    Inherits Form

    ' One list entry: what 'pq agents -Json' said about a provider.
    Private Class ProviderRow
        Public Property Id As String = ""
        Public Property Label As String = ""
        Public Property CliFound As Boolean
        Public Property CliNote As String = ""
        Public Property Position As Integer
        Public Property Held As Boolean
        Public Property HoldKind As String = ""
        Public Property HoldUntil As String = ""
        ' TASK-FLOW 0.70: the weekly reserve kept for the owner stops the robots on this provider until the week resets.
        Public Property ReserveBlocked As Boolean
        Public Property ReservePercent As Integer
        Public Property ReserveUntil As String = ""

        Public Overrides Function ToString() As String
            Dim state As String = ""
            If Not CliFound Then
                state = "not installed (select to view install command)"
            ElseIf Held Then
                Dim parsed As DateTimeOffset
                Dim whenText As String = HoldUntil
                If DateTimeOffset.TryParse(HoldUntil, CultureInfo.InvariantCulture, DateTimeStyles.None, parsed) Then
                    whenText = parsed.LocalDateTime.ToString("yyyy-MM-dd HH:mm")
                End If
                state = If(HoldKind = "resets", $"usage limit spent, back at {whenText}", $"usage limit spent, probed again at {whenText}")
            ElseIf ReserveBlocked Then
                Dim parsedReserve As DateTimeOffset
                Dim reserveWhen As String = ReserveUntil
                If DateTimeOffset.TryParse(ReserveUntil, CultureInfo.InvariantCulture, DateTimeStyles.None, parsedReserve) Then
                    reserveWhen = parsedReserve.LocalDateTime.ToString("yyyy-MM-dd HH:mm")
                End If
                state = $"weekly reserve {ReservePercent}% kept for you, robots stopped until {reserveWhen}"
            End If
            Return If(state = "", Label, $"{Label}  -  {state}")
        End Function
    End Class

    Private lstProviders As CheckedListBox
    Private btnUp As Button
    Private btnDown As Button
    Private btnClearLimit As Button
    Private lblInstallHint As Label
    Private txtInstallHint As TextBox
    Private btnCopyInstall As Button
    Private btnRoutes As Button
    Private btnApply As Button
    Private btnClose As Button
    Private lblMsg As Label
    Private _loading As Boolean = False

    Public Event ProvidersSaved As EventHandler(Of String)

    ' What pq printed, for the main window's console.
    Public Property ResultText As String = ""

    Public Sub New()
        InitializeComponent()
    End Sub

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.Text = "Model Providers"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(720, 520)
        Me.MinimumSize = New Size(560, 440)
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
            .RowCount = 5
        }
        tblMain.SuspendLayout()
        tblMain.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        Dim lblInfo As New Label With {
            .Text = "Check the providers that may spend tokens and put them in order. A ticket goes to the first one that is not at its usage limit and takes the ticket's grade (Grade routes..); the next one takes over when it is spent or below the grade.",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(0, 0, 0, 10)
        }

        Dim tblListArea As New TableLayoutPanel With {
            .Name = "tblListArea",
            .Dock = DockStyle.Fill,
            .ColumnCount = 2,
            .RowCount = 1,
            .Margin = New Padding(0, 0, 0, 8)
        }
        tblListArea.SuspendLayout()
        tblListArea.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblListArea.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblListArea.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))

        lstProviders = New CheckedListBox With {
            .Dock = DockStyle.Fill,
            .CheckOnClick = True,
            .IntegralHeight = False,
            .HorizontalScrollbar = True,
            .MinimumSize = New Size(240, 140),
            .Margin = New Padding(0, 0, 12, 0),
            .AccessibleName = "Providers list"
        }
        AddHandler lstProviders.ItemCheck, AddressOf LstProviders_ItemCheck
        AddHandler lstProviders.SelectedIndexChanged, Sub() UpdateInstallHint()

        Dim tblSideButtons As New TableLayoutPanel With {
            .Name = "tblSideButtons",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .ColumnCount = 1,
            .RowCount = 4,
            .Margin = Padding.Empty
        }
        tblSideButtons.SuspendLayout()
        tblSideButtons.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblSideButtons.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblSideButtons.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblSideButtons.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblSideButtons.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))

        btnUp = New Button With {
            .Name = "btnProviderUp",
            .Text = "▲ Up",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Dock = DockStyle.Fill,
            .MinimumSize = New Size(125, 32),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 0, 6),
            .AccessibleName = "Move provider up",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnUp.Click, Sub() MoveSelected(-1)

        btnDown = New Button With {
            .Name = "btnProviderDown",
            .Text = "▼ Down",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Dock = DockStyle.Fill,
            .MinimumSize = New Size(125, 32),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 0, 14),
            .AccessibleName = "Move provider down",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnDown.Click, Sub() MoveSelected(1)

        btnClearLimit = New Button With {
            .Name = "btnProviderClearLimit",
            .Text = "Clear &limit",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Dock = DockStyle.Fill,
            .MinimumSize = New Size(125, 32),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 0, 8),
            .AccessibleName = "Clear the usage limit of the selected provider",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnClearLimit.Click, AddressOf BtnClearLimit_Click

        Dim lblHint As New Label With {
            .Text = "Clear limit: try the selected provider again now, e.g. after topping up.",
            .AutoSize = True,
            .Dock = DockStyle.Top,
            .MaximumSize = New Size(145, 0),
            .Margin = Padding.Empty
        }

        tblSideButtons.Controls.Add(btnUp, 0, 0)
        tblSideButtons.Controls.Add(btnDown, 0, 1)
        tblSideButtons.Controls.Add(btnClearLimit, 0, 2)
        tblSideButtons.Controls.Add(lblHint, 0, 3)

        tblListArea.Controls.Add(lstProviders, 0, 0)
        tblListArea.Controls.Add(tblSideButtons, 1, 0)

        lblInstallHint = New Label With {
            .Name = "lblProviderInstallHint",
            .Text = "Install instructions:",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(0, 4, 0, 4)
        }

        Dim tblInstall As New TableLayoutPanel With {
            .Name = "tblInstall",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .ColumnCount = 2,
            .RowCount = 1,
            .Margin = New Padding(0, 0, 0, 6)
        }
        tblInstall.SuspendLayout()
        tblInstall.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblInstall.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblInstall.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        txtInstallHint = New TextBox With {
            .Name = "txtProviderInstallHint",
            .Dock = DockStyle.Fill,
            .Height = 56,
            .MinimumSize = New Size(200, 52),
            .Multiline = True,
            .ReadOnly = True,
            .WordWrap = True,
            .ScrollBars = ScrollBars.Vertical,
            .BorderStyle = BorderStyle.FixedSingle,
            .Margin = New Padding(0, 0, 10, 0),
            .AccessibleName = "Install command for selected provider"
        }

        btnCopyInstall = New Button With {
            .Name = "btnProviderCopyInstall",
            .Text = "&Copy",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Anchor = AnchorStyles.Top Or AnchorStyles.Left,
            .MinimumSize = New Size(90, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Enabled = False,
            .Margin = Padding.Empty,
            .AccessibleName = "Copy install command",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnCopyInstall.Click, AddressOf BtnCopyInstall_Click

        tblInstall.Controls.Add(txtInstallHint, 0, 0)
        tblInstall.Controls.Add(btnCopyInstall, 1, 0)

        lblMsg = New Label With {
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .MinimumSize = New Size(0, 24),
            .Margin = New Padding(0, 2, 0, 2)
        }

        tblMain.Controls.Add(lblInfo, 0, 0)
        tblMain.Controls.Add(tblListArea, 0, 1)
        tblMain.Controls.Add(lblInstallHint, 0, 2)
        tblMain.Controls.Add(tblInstall, 0, 3)
        tblMain.Controls.Add(lblMsg, 0, 4)

        Dim pnlBottom As New TableLayoutPanel With {
            .Name = "pnlBottom",
            .Dock = DockStyle.Bottom,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Padding = New Padding(20, 8, 20, 12),
            .ColumnCount = 3,
            .RowCount = 1
        }
        pnlBottom.SuspendLayout()
        pnlBottom.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        pnlBottom.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlBottom.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        pnlBottom.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        ' S0141: the grade routes, raters and escalateBy of TASK-FLOW 0.32/0.33, in their own dialog.
        btnRoutes = New Button With {
            .Name = "btnProviderRoutes",
            .Text = "Grade &routes..",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(130, 34),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = Padding.Empty,
            .AccessibleName = "Edit the grade routes, raters and escalate by",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnRoutes.Click, AddressOf BtnRoutes_Click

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

        btnApply = New Button With {
            .Name = "btnProviderApply",
            .Text = "&Apply",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(100, 34),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 0, 8, 0),
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .AccessibleName = "Apply provider order",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnApply.Click, AddressOf BtnApply_Click

        btnClose = New Button With {
            .Name = "btnProviderClose",
            .Text = "Close",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(90, 34),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = Padding.Empty,
            .AccessibleName = "Close",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnClose.Click, AddressOf BtnClose_Click

        pnlButtons.Controls.AddRange({btnApply, btnClose})
        pnlBottom.Controls.Add(btnRoutes, 0, 0)
        pnlBottom.Controls.Add(pnlButtons, 2, 0)

        Me.Controls.Add(tblMain)
        Me.Controls.Add(pnlBottom)

        Me.AcceptButton = btnApply
        Me.CancelButton = btnClose

        tblMain.TabIndex = 0
        tblListArea.TabIndex = 0
        lstProviders.TabIndex = 0
        tblSideButtons.TabIndex = 1
        btnUp.TabIndex = 0
        btnDown.TabIndex = 1
        btnClearLimit.TabIndex = 2
        tblInstall.TabIndex = 1
        txtInstallHint.TabIndex = 0
        btnCopyInstall.TabIndex = 1
        pnlBottom.TabIndex = 1
        btnRoutes.TabIndex = 0
        pnlButtons.TabIndex = 1
        btnApply.TabIndex = 0
        btnClose.TabIndex = 1

        pnlButtons.ResumeLayout(False)
        pnlButtons.PerformLayout()
        pnlBottom.ResumeLayout(False)
        pnlBottom.PerformLayout()
        tblInstall.ResumeLayout(False)
        tblInstall.PerformLayout()
        tblSideButtons.ResumeLayout(False)
        tblSideButtons.PerformLayout()
        tblListArea.ResumeLayout(False)
        tblListArea.PerformLayout()
        tblMain.ResumeLayout(False)
        tblMain.PerformLayout()
        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Private Sub BtnClose_Click(sender As Object, e As EventArgs)
        If Me.Modal Then
            Me.DialogResult = DialogResult.Cancel
        Else
            Me.Close()
        End If
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        If Not WindowManager.TryRestoreWindowLayout(Me, WindowManager.KindProviders) Then
            UiState.ClampDialogToWorkingArea(Me)
        End If
    End Sub

    ' The routes are written by their own dialog at once; the order here is applied only by Apply.
    Private Sub BtnRoutes_Click(sender As Object, e As EventArgs)
        Using dlg As New FormProviderRoutes()
            If dlg.ShowDialog(Me) = DialogResult.OK Then
                lblMsg.ForeColor = ThemeService.Palette.Accent
                lblMsg.Text = dlg.ResultText
                ResultText = dlg.ResultText
                RaiseEvent ProvidersSaved(Me, dlg.ResultText)
            End If
        End Using
    End Sub

    Protected Overrides Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        ThemeService.ApplyTheme(Me)
        AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        LoadProviders()
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        MyBase.OnFormClosed(e)
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If Not IsDisposed Then ThemeService.ApplyTheme(Me)
    End Sub

    Private Shared Function GetStr(e As JsonElement, name As String) As String
        Dim v As JsonElement
        If e.TryGetProperty(name, v) AndAlso v.ValueKind = JsonValueKind.String Then Return If(v.GetString(), "")
        Return ""
    End Function

    Private Shared Function GetBool(e As JsonElement, name As String) As Boolean
        Dim v As JsonElement
        Return e.TryGetProperty(name, v) AndAlso v.ValueKind = JsonValueKind.True
    End Function

    Private Shared Function GetInt(e As JsonElement, name As String) As Integer
        Dim v As JsonElement
        If e.TryGetProperty(name, v) AndAlso v.ValueKind = JsonValueKind.Number Then Return v.GetInt32()
        Return 0
    End Function

    ' Providers in the order pq reports them: the chosen ones first, in their order, then the rest.
    Private Async Sub LoadProviders()
        lblMsg.ForeColor = ThemeService.Palette.Accent
        lblMsg.Text = "Reading the providers.."
        btnApply.Enabled = False
        Dim res = Await PqCli.RunSilentAsync("agents", "-Json")
        If IsDisposed Then Return
        If Not res.Success Then
            lblMsg.ForeColor = ThemeService.Palette.StatusDanger
            lblMsg.Text = res.Message
            Return
        End If

        Dim rows As New List(Of ProviderRow)
        Try
            Using doc = JsonDocument.Parse(res.Output.Trim())
                For Each item In doc.RootElement.EnumerateArray()
                    ' The reserve object is null for every provider but the subscription's own.
                    Dim reserveEl As JsonElement
                    Dim hasReserve = item.TryGetProperty("reserve", reserveEl) AndAlso reserveEl.ValueKind = JsonValueKind.Object
                    rows.Add(New ProviderRow With {
                        .Id = GetStr(item, "id"),
                        .Label = GetStr(item, "label"),
                        .CliFound = GetBool(item, "cliFound"),
                        .CliNote = GetStr(item, "cliNote"),
                        .Position = GetInt(item, "position"),
                        .Held = GetBool(item, "held"),
                        .HoldKind = GetStr(item, "holdKind"),
                        .HoldUntil = GetStr(item, "holdUntil"),
                        .ReserveBlocked = hasReserve AndAlso GetBool(reserveEl, "blocked"),
                        .ReservePercent = If(hasReserve, GetInt(reserveEl, "percent"), 0),
                        .ReserveUntil = If(hasReserve, GetStr(reserveEl, "until"), "")
                    })
                Next
            End Using
        Catch ex As Exception
            lblMsg.ForeColor = ThemeService.Palette.StatusDanger
            lblMsg.Text = $"Cannot read what pq reported: {ex.Message}"
            Return
        End Try

        Dim ordered = rows.Where(Function(r) r.Position > 0).OrderBy(Function(r) r.Position).Concat(rows.Where(Function(r) r.Position = 0)).ToList()
        _loading = True
        lstProviders.Items.Clear()
        For Each r In ordered
            lstProviders.Items.Add(r, r.Position > 0)
        Next
        If lstProviders.Items.Count > 0 Then lstProviders.SelectedIndex = 0
        _loading = False
        UpdateInstallHint()
        lblMsg.Text = ""
        btnApply.Enabled = True
    End Sub

    Public Shared Function ExtractInstallHint(cliNote As String) As String
        Dim text = If(cliNote, "").Trim()
        If text = "" Then Return ""
        Dim openIdx = text.IndexOf("("c)
        Dim closeIdx = text.LastIndexOf(")"c)
        If openIdx >= 0 AndAlso closeIdx > openIdx + 1 Then
            Dim inner = text.Substring(openIdx + 1, closeIdx - openIdx - 1).Trim()
            If inner <> "" Then Return inner
        End If
        Return text
    End Function

    Private Sub UpdateInstallHint(Optional explicitRow As ProviderRow = Nothing)
        Dim row = If(explicitRow, TryCast(lstProviders.SelectedItem, ProviderRow))
        If row IsNot Nothing AndAlso Not row.CliFound AndAlso row.CliNote <> "" Then
            lblInstallHint.Text = $"Install {row.Label}:"
            txtInstallHint.Text = ExtractInstallHint(row.CliNote)
            btnCopyInstall.Enabled = True
        ElseIf row IsNot Nothing Then
            lblInstallHint.Text = "Install instructions:"
            txtInstallHint.Text = $"{row.Label} is installed and ready."
            btnCopyInstall.Enabled = False
        Else
            lblInstallHint.Text = "Install instructions:"
            txtInstallHint.Text = ""
            btnCopyInstall.Enabled = False
        End If
    End Sub

    Private Sub BtnCopyInstall_Click(sender As Object, e As EventArgs)
        Dim text = txtInstallHint.Text.Trim()
        If text = "" Then Return
        Try
            Clipboard.SetText(text)
            lblMsg.ForeColor = ThemeService.Palette.Accent
            lblMsg.Text = "Copied install command to clipboard."
        Catch ex As Exception
            lblMsg.ForeColor = ThemeService.Palette.StatusDanger
            lblMsg.Text = $"Could not copy to clipboard: {ex.Message}"
        End Try
    End Sub

    ' A provider whose CLI is missing cannot be chosen: pq would refuse it, and the note says what to install.
    Private Sub LstProviders_ItemCheck(sender As Object, e As ItemCheckEventArgs)
        If _loading Then Return
        Dim row = TryCast(lstProviders.Items(e.Index), ProviderRow)
        If row IsNot Nothing AndAlso e.NewValue = CheckState.Checked AndAlso Not row.CliFound Then
            e.NewValue = CheckState.Unchecked
            lblMsg.ForeColor = ThemeService.Palette.StatusWarning
            lblMsg.Text = $"{row.Label} is not installed. Copy the install command below, then reopen this dialog."
            UpdateInstallHint(row)
        ElseIf row IsNot Nothing AndAlso e.NewValue = CheckState.Checked Then
            lblMsg.Text = ""
        End If
    End Sub

    Private Sub MoveSelected(delta As Integer)
        Dim i = lstProviders.SelectedIndex
        Dim j = i + delta
        If i < 0 OrElse j < 0 OrElse j >= lstProviders.Items.Count Then Return
        Dim item = lstProviders.Items(i)
        Dim isChecked = lstProviders.GetItemChecked(i)
        _loading = True
        lstProviders.Items.RemoveAt(i)
        lstProviders.Items.Insert(j, item)
        lstProviders.SetItemChecked(j, isChecked)
        lstProviders.SelectedIndex = j
        _loading = False
        lblMsg.Text = ""
    End Sub

    Private Async Sub BtnApply_Click(sender As Object, e As EventArgs)
        Dim ids As New List(Of String)
        For i = 0 To lstProviders.Items.Count - 1
            Dim row = TryCast(lstProviders.Items(i), ProviderRow)
            If row IsNot Nothing AndAlso lstProviders.GetItemChecked(i) Then ids.Add(row.Id)
        Next
        If ids.Count = 0 Then
            lblMsg.ForeColor = ThemeService.Palette.StatusDanger
            lblMsg.Text = "Check at least one provider."
            Return
        End If

        lblMsg.ForeColor = ThemeService.Palette.Accent
        lblMsg.Text = "Writing the order.."
        btnApply.Enabled = False
        Dim res = Await PqCli.RunSilentAsync("agents", "-Order", String.Join(",", ids))
        If IsDisposed Then Return
        If res.Success Then
            ResultText = $"Provider order: {String.Join(" > ", ids)}. A running worker uses it from its next ticket."
            RaiseEvent ProvidersSaved(Me, ResultText)
            If Me.Modal Then
                Me.DialogResult = DialogResult.OK
            Else
                Me.Close()
            End If
        Else
            lblMsg.ForeColor = ThemeService.Palette.StatusDanger
            lblMsg.Text = res.Message
            btnApply.Enabled = True
        End If
    End Sub

    Private Async Sub BtnClearLimit_Click(sender As Object, e As EventArgs)
        Dim row = TryCast(lstProviders.SelectedItem, ProviderRow)
        If row Is Nothing Then Return
        btnClearLimit.Enabled = False
        Dim res = Await PqCli.RunSilentAsync("agents", "-Release", row.Id)
        If IsDisposed Then Return
        btnClearLimit.Enabled = True
        If res.Success Then
            ResultText = $"Cleared usage limit hold for {row.Label}."
            RaiseEvent ProvidersSaved(Me, ResultText)
            LoadProviders()
        Else
            lblMsg.ForeColor = ThemeService.Palette.StatusDanger
            lblMsg.Text = res.Message
        End If
    End Sub
End Class
