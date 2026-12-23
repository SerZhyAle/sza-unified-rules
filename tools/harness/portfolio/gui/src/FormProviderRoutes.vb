Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq
Imports System.Text.RegularExpressions

''' <summary>
''' Grade routes dialog (TASK-FLOW 0.32/0.33, canon ticket S0141): which grades each agent record takes and with which
''' model, effort and parallel axis, the raters that grade an ungraded ticket, and escalateBy. It reads
''' 'pq agents -Settings -Json' and writes through 'pq agents -Apply &lt;file&gt;', so the registry check, the merge that keeps
''' every other key of a record and the registry.changed event are pq's, never this dialog's.
''' Grades are 0-100 (TASK-FLOW 0.71): pq shows a registry without gradeScale converted, and Apply writes gradeScale 100
''' with the values shown (canon ticket CANONR-0568).
''' </summary>
Public Class FormProviderRoutes
    Inherits Form

    Private dgvRoutes As DataGridView
    Private dgvRaters As DataGridView
    Private numEscalate As NumericUpDown
    Private numReserve As NumericUpDown
    Private chkNoOpus As CheckBox
    Private lblWeekly As Label
    Private btnApply As Button
    Private btnClose As Button
    Private lblMsg As Label
    Private _agents As New List(Of String)
    Private _escalateWasSet As Boolean
    Private _escalateLoaded As Integer = 20
    ' TASK-FLOW 0.70: the weekly reserve and noOpus of the record 'claude'; written only when the owner changed them.
    Private _hasClaude As Boolean
    Private _reserveLoaded As Integer
    Private _noOpusLoaded As Boolean
    Private _weeklyTone As String = "muted"

    Private Const ParallelDisplayOn As String = "On"
    Private Const ParallelWireValue As String = "ultracode"
    Private Shared ReadOnly RaterNamePattern As New Regex("^[a-z][a-z0-9-]*$", RegexOptions.CultureInvariant)

    ' What pq printed, for the main window's console.
    Public Property ResultText As String = ""

    Public Sub New()
        InitializeComponent()
    End Sub

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.Text = "Grade Routes"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(820, 700)
        Me.MinimumSize = New Size(640, 540)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.StartPosition = FormStartPosition.CenterParent
        Me.Font = New Font("Segoe UI", 9.0F)

        Dim tblMain As New TableLayoutPanel With {
            .Name = "tblMain",
            .Dock = DockStyle.Fill,
            .Padding = New Padding(20, 12, 20, 8),
            .ColumnCount = 1,
            .RowCount = 6
        }
        tblMain.SuspendLayout()
        tblMain.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.Percent, 65.0F))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.Percent, 35.0F))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblMain.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        Dim lblRoutes As New Label With {
            .Text = "Routes: a ticket's grade (0-100) goes to the first row of an agent whose Max grade is at or above it, using that row's model and effort. The agent's last Max grade is its ceiling; harder tickets go to the next provider, and an agent with no rows takes every grade. Parallel lets Claude run independent phases at once when a ticket allows it.",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(0, 0, 0, 6)
        }

        dgvRoutes = New DataGridView With {
            .Name = "dgvRoutes",
            .Dock = DockStyle.Fill,
            .MinimumSize = New Size(0, 120),
            .AllowUserToAddRows = True,
            .AllowUserToDeleteRows = True,
            .AllowUserToResizeColumns = True,
            .RowHeadersVisible = True,
            .SelectionMode = DataGridViewSelectionMode.CellSelect,
            .AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.Fill,
            .Margin = New Padding(0, 0, 0, 10),
            .AccessibleName = "Grade routes"
        }
        dgvRoutes.Columns.Add(New DataGridViewComboBoxColumn With {.Name = "colAgent", .HeaderText = "Agent", .FillWeight = 30, .FlatStyle = FlatStyle.Flat})
        dgvRoutes.Columns.Add(New DataGridViewTextBoxColumn With {.Name = "colMax", .HeaderText = "Max grade", .FillWeight = 14})
        dgvRoutes.Columns.Add(New DataGridViewTextBoxColumn With {.Name = "colModel", .HeaderText = "Model (empty = the record's)", .FillWeight = 28})
        dgvRoutes.Columns.Add(New DataGridViewTextBoxColumn With {.Name = "colEffort", .HeaderText = "Effort", .FillWeight = 14})
        Dim colParallel As New DataGridViewComboBoxColumn With {.Name = "colParallel", .HeaderText = "Parallel", .FillWeight = 14, .FlatStyle = FlatStyle.Flat}
        colParallel.Items.AddRange("", ParallelDisplayOn)
        dgvRoutes.Columns.Add(colParallel)
        AddHandler dgvRoutes.DataError, Sub(s, ev) ev.ThrowException = False

        Dim lblRaters As New Label With {
            .Text = "Raters: before a pass, an ungraded ticket is graded once by the first rater that answers (empty = no auto-rating). Extra command and environment settings are kept.",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(0, 0, 0, 6)
        }

        dgvRaters = New DataGridView With {
            .Name = "dgvRaters",
            .Dock = DockStyle.Fill,
            .MinimumSize = New Size(0, 90),
            .AllowUserToAddRows = True,
            .AllowUserToDeleteRows = True,
            .AllowUserToResizeColumns = True,
            .RowHeadersVisible = True,
            .SelectionMode = DataGridViewSelectionMode.CellSelect,
            .AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.Fill,
            .Margin = New Padding(0, 0, 0, 10),
            .AccessibleName = "Raters"
        }
        dgvRaters.Columns.Add(New DataGridViewTextBoxColumn With {.Name = "colRName", .HeaderText = "Name", .FillWeight = 20})
        dgvRaters.Columns.Add(New DataGridViewTextBoxColumn With {.Name = "colRCommand", .HeaderText = "Command", .FillWeight = 20})
        dgvRaters.Columns.Add(New DataGridViewTextBoxColumn With {.Name = "colRModel", .HeaderText = "Model", .FillWeight = 40})
        dgvRaters.Columns.Add(New DataGridViewTextBoxColumn With {.Name = "colRTimeout", .HeaderText = "Timeout, s", .FillWeight = 20})

        Dim tblSettings As New TableLayoutPanel With {
            .Name = "tblSettings",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .ColumnCount = 2,
            .RowCount = 4,
            .Margin = New Padding(0, 0, 0, 4)
        }
        tblSettings.SuspendLayout()
        tblSettings.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblSettings.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        For i = 0 To 3
            tblSettings.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        Next

        Dim lblEscalate As New Label With {
            .Text = "Escalate by (a failed pass raises the ticket's grade by this much; 0 = off):",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .TextAlign = ContentAlignment.MiddleLeft,
            .Margin = New Padding(0, 0, 12, 6)
        }
        numEscalate = New NumericUpDown With {
            .Name = "numEscalate",
            .Width = 76,
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 0, 0, 6),
            .Minimum = 0,
            .Maximum = 100,
            .Value = 20,
            .AccessibleName = "Escalate by"
        }

        Dim lblReserve As New Label With {
            .Text = "Keep for me, % of the weekly Claude limit (0 = off):",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .TextAlign = ContentAlignment.MiddleLeft,
            .Margin = New Padding(0, 0, 12, 6)
        }
        numReserve = New NumericUpDown With {
            .Name = "numReserve",
            .Width = 76,
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 0, 0, 6),
            .Minimum = 0,
            .Maximum = 95,
            .Value = 0,
            .AccessibleName = "Keep for me, percent of the weekly Claude limit"
        }
        chkNoOpus = New CheckBox With {
            .Name = "chkNoOpus",
            .Text = "No opus for robots on the subscription (hard tickets go to the other providers)",
            .AutoSize = True,
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 0, 0, 6),
            .AccessibleName = "No opus for robots on the subscription"
        }
        lblWeekly = New Label With {
            .Name = "lblWeekly",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(0, 0, 0, 4)
        }

        tblSettings.Controls.Add(lblEscalate, 0, 0)
        tblSettings.Controls.Add(numEscalate, 1, 0)
        tblSettings.Controls.Add(lblReserve, 0, 1)
        tblSettings.Controls.Add(numReserve, 1, 1)
        tblSettings.Controls.Add(chkNoOpus, 0, 2)
        tblSettings.SetColumnSpan(chkNoOpus, 2)
        tblSettings.Controls.Add(lblWeekly, 0, 3)
        tblSettings.SetColumnSpan(lblWeekly, 2)

        lblMsg = New Label With {
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .MinimumSize = New Size(0, 24),
            .Margin = New Padding(0, 2, 0, 2)
        }

        tblMain.Controls.Add(lblRoutes, 0, 0)
        tblMain.Controls.Add(dgvRoutes, 0, 1)
        tblMain.Controls.Add(lblRaters, 0, 2)
        tblMain.Controls.Add(dgvRaters, 0, 3)
        tblMain.Controls.Add(tblSettings, 0, 4)
        tblMain.Controls.Add(lblMsg, 0, 5)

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

        btnApply = New Button With {
            .Name = "btnRoutesApply",
            .Text = "&Apply",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(100, 34),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 0, 8, 0),
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .AccessibleName = "Apply routes, raters and escalate by",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnApply.Click, AddressOf BtnApply_Click

        btnClose = New Button With {
            .Name = "btnRoutesClose",
            .Text = "Close",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(90, 34),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = Padding.Empty,
            .AccessibleName = "Close",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnClose.Click, Sub() Me.DialogResult = DialogResult.Cancel

        pnlButtons.Controls.AddRange({btnApply, btnClose})
        pnlBottom.Controls.Add(pnlButtons, 1, 0)

        Me.Controls.Add(tblMain)
        Me.Controls.Add(pnlBottom)
        Me.CancelButton = btnClose
        ThemeService.EnableDoubleBuffering(dgvRoutes)
        ThemeService.EnableDoubleBuffering(dgvRaters)

        tblMain.TabIndex = 0
        dgvRoutes.TabIndex = 0
        dgvRaters.TabIndex = 1
        tblSettings.TabIndex = 2
        numEscalate.TabIndex = 0
        numReserve.TabIndex = 1
        chkNoOpus.TabIndex = 2
        pnlBottom.TabIndex = 1
        pnlButtons.TabIndex = 0
        btnApply.TabIndex = 0
        btnClose.TabIndex = 1

        pnlButtons.ResumeLayout(False)
        pnlButtons.PerformLayout()
        pnlBottom.ResumeLayout(False)
        pnlBottom.PerformLayout()
        tblSettings.ResumeLayout(False)
        tblSettings.PerformLayout()
        tblMain.ResumeLayout(False)
        tblMain.PerformLayout()
        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        UiState.ClampDialogToWorkingArea(Me)
    End Sub

    Protected Overrides Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        ThemeService.ApplyTheme(Me)
        ApplyWeeklyColor()
        AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        LoadSettings()
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        MyBase.OnFormClosed(e)
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If Not IsDisposed Then
            ThemeService.ApplyTheme(Me)
            ApplyWeeklyColor()
        End If
    End Sub

    Private Sub ApplyWeeklyColor()
        Select Case _weeklyTone
            Case "warning"
                lblWeekly.ForeColor = ThemeService.Palette.StatusWarning
            Case "primary"
                lblWeekly.ForeColor = ThemeService.Palette.TextPrimary
            Case Else
                lblWeekly.ForeColor = ThemeService.Palette.TextMuted
        End Select
    End Sub

    Public Shared Function FormatWeeklyUnreadReason(why As String) As String
        Select Case If(why, "").Trim()
            Case "noEvent"
                Return "no recent Claude usage recorded yet"
            Case "noWeeklyWindow"
                Return "no weekly limit window reported by Claude"
            Case "unreadable"
                Return "could not read Claude's weekly usage response"
            Case "noCli"
                Return "Claude CLI is not installed"
            Case "timeout"
                Return "Claude took too long to respond"
            Case "launchFailed"
                Return "could not start the Claude CLI"
            Case "probing"
                Return "another usage check is already running"
            Case Else
                Return "weekly usage could not be read right now"
        End Select
    End Function

    Private Shared Function GetStr(e As JsonElement, name As String) As String
        Dim v As JsonElement
        If e.TryGetProperty(name, v) Then
            If v.ValueKind = JsonValueKind.String Then Return If(v.GetString(), "")
            If v.ValueKind = JsonValueKind.Number Then Return v.GetRawText()
        End If
        Return ""
    End Function

    Private Shared Function GetInt(e As JsonElement, name As String, fallback As Integer) As Integer
        Dim v As JsonElement
        If e.TryGetProperty(name, v) AndAlso v.ValueKind = JsonValueKind.Number Then Return v.GetInt32()
        Return fallback
    End Function

    ' Agents in the provider order, then the ones outside it; each agent's rows by Max.
    Private Async Sub LoadSettings()
        lblMsg.ForeColor = ThemeService.Palette.Accent
        lblMsg.Text = "Reading the routes.."
        btnApply.Enabled = False
        Dim res = Await PqCli.RunSilentAsync("agents", "-Settings", "-Json")
        If IsDisposed Then Return
        If Not res.Success Then
            lblMsg.ForeColor = ThemeService.Palette.StatusDanger
            lblMsg.Text = res.Message
            Return
        End If
        Try
            Using doc = JsonDocument.Parse(res.Output.Trim())
                Dim root = doc.RootElement
                Dim agents = root.GetProperty("agents").EnumerateArray().ToList()
                Dim ordered = agents.Where(Function(a) GetInt(a, "position", 0) > 0).OrderBy(Function(a) GetInt(a, "position", 0)) _
                    .Concat(agents.Where(Function(a) GetInt(a, "position", 0) = 0)).ToList()
                _agents = ordered.Select(Function(a) GetStr(a, "name")).Where(Function(n) n <> "").ToList()
                Dim colAgent = DirectCast(dgvRoutes.Columns("colAgent"), DataGridViewComboBoxColumn)
                colAgent.Items.Clear()
                For Each n In _agents
                    colAgent.Items.Add(n)
                Next
                dgvRoutes.Rows.Clear()
                Dim colParallel = DirectCast(dgvRoutes.Columns("colParallel"), DataGridViewComboBoxColumn)
                For Each a In ordered
                    Dim name = GetStr(a, "name")
                    Dim routes As JsonElement
                    If Not a.TryGetProperty("routes", routes) OrElse routes.ValueKind <> JsonValueKind.Array Then Continue For
                    For Each r In routes.EnumerateArray()
                        Dim parallelWire = GetStr(r, "parallel")
                        Dim parallelDisplay = If(String.Equals(parallelWire, ParallelWireValue, StringComparison.Ordinal), ParallelDisplayOn, parallelWire)
                        If parallelDisplay <> "" AndAlso Not colParallel.Items.Contains(parallelDisplay) Then
                            colParallel.Items.Add(parallelDisplay)
                        End If
                        dgvRoutes.Rows.Add(name, GetStr(r, "max"), GetStr(r, "model"), GetStr(r, "effort"), parallelDisplay)
                    Next
                Next
                dgvRaters.Rows.Clear()
                Dim raters As JsonElement
                If root.TryGetProperty("raters", raters) AndAlso raters.ValueKind = JsonValueKind.Array Then
                    For Each r In raters.EnumerateArray()
                        dgvRaters.Rows.Add(GetStr(r, "name"), GetStr(r, "command"), GetStr(r, "model"), GetStr(r, "timeoutSeconds"))
                    Next
                End If
                _escalateLoaded = GetInt(root, "escalateBy", 20)
                Dim setV As JsonElement
                _escalateWasSet = root.TryGetProperty("escalateBySet", setV) AndAlso setV.ValueKind = JsonValueKind.True
                numEscalate.Value = Math.Max(0, Math.Min(100, _escalateLoaded))
                ' The weekly reserve and noOpus belong to the record 'claude'; without one there is no subscription to keep a share of.
                Dim claude = agents.FirstOrDefault(Function(a) GetStr(a, "name") = "claude")
                _hasClaude = claude.ValueKind = JsonValueKind.Object
                _reserveLoaded = If(_hasClaude, Math.Max(0, Math.Min(95, GetInt(claude, "reservePercent", 0))), 0)
                Dim noOpusEl As JsonElement
                _noOpusLoaded = _hasClaude AndAlso claude.TryGetProperty("noOpus", noOpusEl) AndAlso noOpusEl.ValueKind = JsonValueKind.True
                numReserve.Value = _reserveLoaded
                chkNoOpus.Checked = _noOpusLoaded
                numReserve.Enabled = _hasClaude
                chkNoOpus.Enabled = _hasClaude
            End Using
        Catch ex As Exception
            lblMsg.ForeColor = ThemeService.Palette.StatusDanger
            lblMsg.Text = $"Cannot read what pq reported: {ex.Message}"
            Return
        End Try
        lblMsg.Text = ""
        btnApply.Enabled = True
        If _hasClaude Then LoadWeekly()
    End Sub

    ' The weekly figure Claude Code reports (pq reserve -Json reads it, at most one probe in five minutes); shown beside the
    ' setting so the owner sees what the mark is set against. Never blocks Apply and never reports an error as a figure.
    Private Async Sub LoadWeekly()
        _weeklyTone = "muted"
        ApplyWeeklyColor()
        lblWeekly.Text = "Reading this week's Claude usage.."
        Dim res = Await PqCli.RunSilentAsync("reserve", "-Json")
        If IsDisposed Then Return
        If Not res.Success Then
            lblWeekly.Text = ""
            Return
        End If
        Try
            Using doc = JsonDocument.Parse(res.Output.Trim())
                Dim root = doc.RootElement
                Dim unreadEl As JsonElement
                If root.TryGetProperty("unread", unreadEl) AndAlso unreadEl.ValueKind = JsonValueKind.True Then
                    _weeklyTone = "muted"
                    ApplyWeeklyColor()
                    lblWeekly.Text = $"This week: {FormatWeeklyUnreadReason(GetStr(root, "why"))}; the robots are not stopped."
                    Return
                End If
                Dim used = GetStr(root, "used")
                Dim untilText = GetStr(root, "until")
                Dim resets As DateTimeOffset
                Dim resetsText = If(DateTimeOffset.TryParse(untilText, CultureInfo.InvariantCulture, DateTimeStyles.None, resets),
                    resets.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture), untilText)
                Dim blockedEl As JsonElement
                Dim blocked = root.TryGetProperty("blocked", blockedEl) AndAlso blockedEl.ValueKind = JsonValueKind.True
                _weeklyTone = If(blocked, "warning", "primary")
                ApplyWeeklyColor()
                lblWeekly.Text = $"This week: {used}% used, resets {resetsText}." & If(blocked, " The robots are stopped on the subscription until then.", "")
            End Using
        Catch
            lblWeekly.Text = ""
        End Try
    End Sub

    Private Shared Function CellText(row As DataGridViewRow, column As String) As String
        Dim v = row.Cells(column).Value
        Return If(v Is Nothing, "", Convert.ToString(v, CultureInfo.InvariantCulture)).Trim()
    End Function

    ' A whole number goes as a number, anything else as the text typed, so pq's check names the bad cell.
    Private Shared Sub WriteNumberOrText(w As Utf8JsonWriter, name As String, text As String)
        Dim n As Integer
        If Integer.TryParse(text, NumberStyles.Integer, CultureInfo.InvariantCulture, n) Then
            w.WriteNumber(name, n)
        Else
            w.WriteString(name, text)
        End If
    End Sub

    ' Every agent is written: one with no rows gets [] and so loses its routes (it takes every grade again).
    Private Function BuildSettingsJson() As String
        Using ms As New MemoryStream()
            Using w As New Utf8JsonWriter(ms, New JsonWriterOptions With {.Indented = True})
                w.WriteStartObject()
                ' Every number in this dialog is on the 0-100 scale, so the registry it writes says so.
                w.WriteNumber("gradeScale", 100)
                w.WriteStartObject("routes")
                For Each agentName In _agents
                    w.WriteStartArray(agentName)
                    For Each row As DataGridViewRow In dgvRoutes.Rows
                        If row.IsNewRow Then Continue For
                        If CellText(row, "colAgent") <> agentName Then Continue For
                        w.WriteStartObject()
                        WriteNumberOrText(w, "max", CellText(row, "colMax"))
                        For Each pair In {("model", "colModel"), ("effort", "colEffort")}
                            Dim t = CellText(row, pair.Item2)
                            If t <> "" Then w.WriteString(pair.Item1, t)
                        Next
                        Dim parallelText = CellText(row, "colParallel")
                        If parallelText <> "" Then
                            Dim wireParallel = If(String.Equals(parallelText, ParallelDisplayOn, StringComparison.Ordinal), ParallelWireValue, parallelText)
                            w.WriteString("parallel", wireParallel)
                        End If
                        w.WriteEndObject()
                    Next
                    w.WriteEndArray()
                Next
                w.WriteEndObject()
                w.WriteStartArray("raters")
                For Each row As DataGridViewRow In dgvRaters.Rows
                    If row.IsNewRow Then Continue For
                    If CellText(row, "colRName") = "" AndAlso CellText(row, "colRCommand") = "" AndAlso CellText(row, "colRModel") = "" Then Continue For
                    w.WriteStartObject()
                    w.WriteString("name", CellText(row, "colRName"))
                    w.WriteString("command", CellText(row, "colRCommand"))
                    w.WriteString("model", CellText(row, "colRModel"))
                    Dim t = CellText(row, "colRTimeout")
                    If t <> "" Then WriteNumberOrText(w, "timeoutSeconds", t)
                    w.WriteEndObject()
                Next
                w.WriteEndArray()
                ' An unset escalateBy left at its default stays unset.
                Dim esc = CInt(numEscalate.Value)
                If _escalateWasSet OrElse esc <> _escalateLoaded Then w.WriteNumber("escalateBy", esc)
                ' TASK-FLOW 0.70: only a change of the reserve or of noOpus is written, so a registry with no record 'claude'
                ' (the dialog disables both) is never refused for them.
                If _hasClaude AndAlso (CInt(numReserve.Value) <> _reserveLoaded OrElse chkNoOpus.Checked <> _noOpusLoaded) Then
                    w.WriteStartObject("reserve")
                    w.WriteStartObject("claude")
                    w.WriteNumber("percent", CInt(numReserve.Value))
                    w.WriteBoolean("noOpus", chkNoOpus.Checked)
                    w.WriteEndObject()
                    w.WriteEndObject()
                End If
                w.WriteEndObject()
            End Using
            Return Encoding.UTF8.GetString(ms.ToArray())
        End Using
    End Function

    Private Function ValidateTables() As String
        Dim prevMaxByAgent As New Dictionary(Of String, Integer)(StringComparer.Ordinal)
        For Each row As DataGridViewRow In dgvRoutes.Rows
            If row.IsNewRow Then Continue For
            Dim rowNum = row.Index + 1
            Dim agent = CellText(row, "colAgent")
            If agent = "" OrElse Not _agents.Contains(agent) Then
                Return $"Row {rowNum}, Agent: choose a provider."
            End If
            Dim maxText = CellText(row, "colMax")
            Dim maxVal As Integer
            If Not Integer.TryParse(maxText, NumberStyles.Integer, CultureInfo.InvariantCulture, maxVal) OrElse maxVal < 0 OrElse maxVal > 100 Then
                Return $"Row {rowNum} ({agent}), Max grade: enter a whole number from 0 to 100."
            End If
            If prevMaxByAgent.ContainsKey(agent) AndAlso maxVal <= prevMaxByAgent(agent) Then
                Return $"Row {rowNum} ({agent}), Max grade: enter a number higher than the previous row for {agent} ({prevMaxByAgent(agent)})."
            End If
            prevMaxByAgent(agent) = maxVal
            Dim parallelText = CellText(row, "colParallel")
            If parallelText <> "" Then
                If Not String.Equals(parallelText, ParallelDisplayOn, StringComparison.Ordinal) AndAlso Not String.Equals(parallelText, ParallelWireValue, StringComparison.Ordinal) Then
                    Return $"Row {rowNum} ({agent}), Parallel: leave empty or choose {ParallelDisplayOn}."
                End If
                If Not String.Equals(agent, "claude", StringComparison.Ordinal) Then
                    Return $"Row {rowNum} ({agent}), Parallel: parallel mode is available for claude only."
                End If
            End If
        Next

        Dim seenRaterNames As New HashSet(Of String)(StringComparer.Ordinal)
        For Each row As DataGridViewRow In dgvRaters.Rows
            If row.IsNewRow Then Continue For
            Dim rName = CellText(row, "colRName")
            Dim rCmd = CellText(row, "colRCommand")
            Dim rModel = CellText(row, "colRModel")
            Dim rTimeout = CellText(row, "colRTimeout")
            If rName = "" AndAlso rCmd = "" AndAlso rModel = "" AndAlso rTimeout = "" Then Continue For
            Dim rowNum = row.Index + 1
            If rName = "" Then
                Return $"Raters row {rowNum}, Name: enter a name."
            End If
            If Not RaterNamePattern.IsMatch(rName) OrElse (rName.Length > 1 AndAlso Char.IsDigit(rName(1))) Then
                Return $"Raters row {rowNum} ({rName}), Name: use lowercase letters, digits, or hyphens (start with a letter; second character cannot be a digit)."
            End If
            If Not seenRaterNames.Add(rName) Then
                Return $"Raters row {rowNum} ({rName}), Name: already used in another row."
            End If
            If rCmd = "" Then
                Return $"Raters row {rowNum} ({rName}), Command: enter a command."
            End If
            If rModel = "" Then
                Return $"Raters row {rowNum} ({rName}), Model: enter a model name."
            End If
            If rTimeout <> "" Then
                Dim tVal As Integer
                If Not Integer.TryParse(rTimeout, NumberStyles.Integer, CultureInfo.InvariantCulture, tVal) OrElse tVal < 10 OrElse tVal > 600 Then
                    Return $"Raters row {rowNum} ({rName}), Timeout, s: enter a whole number from 10 to 600."
                End If
            End If
        Next
        Return ""
    End Function

    Private Async Sub BtnApply_Click(sender As Object, e As EventArgs)
        dgvRoutes.EndEdit()
        dgvRaters.EndEdit()
        Dim validationError = ValidateTables()
        If validationError <> "" Then
            lblMsg.ForeColor = ThemeService.Palette.StatusDanger
            lblMsg.Text = validationError
            Return
        End If
        Dim file = Path.Combine(Path.GetTempPath(), $"pq-agent-settings-{Guid.NewGuid():N}.json")
        lblMsg.ForeColor = ThemeService.Palette.Accent
        lblMsg.Text = "Writing the routes.."
        btnApply.Enabled = False
        Try
            FileDoCli.WriteAllText(file, BuildSettingsJson(), replace:=True)
            Dim res = Await PqCli.RunSilentAsync("agents", "-Apply", file)
            If IsDisposed Then Return
            If res.Success Then
                ResultText = "Grade routes, raters and escalate by written. A running worker uses them from its next ticket."
                Me.DialogResult = DialogResult.OK
            Else
                lblMsg.ForeColor = ThemeService.Palette.StatusDanger
                lblMsg.Text = res.Message
                btnApply.Enabled = True
            End If
        Catch ex As Exception
            lblMsg.ForeColor = ThemeService.Palette.StatusDanger
            lblMsg.Text = ex.Message
            btnApply.Enabled = True
        Finally
            Try
                If System.IO.File.Exists(file) Then FileDoCli.DeletePath(file, permanent:=True, noUndo:=True, ignoreErrors:=True)
            Catch
            End Try
        End Try
    End Sub
End Class
