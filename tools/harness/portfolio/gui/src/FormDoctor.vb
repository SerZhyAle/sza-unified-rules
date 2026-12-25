Option Explicit On
Option Strict On

Imports System.Linq
Imports System.Runtime.InteropServices
Imports System.Text.RegularExpressions

''' <summary>
''' Diagnostic report inspection dialog per DIAGNOSTIC-REPORT and APP-BEHAVIOUR Rule 1.
''' </summary>
Public Class FormDoctor
    Inherits Form

    Private Const WM_SETREDRAW As Integer = &HB

    <DllImport("user32.dll", CharSet:=CharSet.Auto)>
    Private Shared Function SendMessage(hWnd As IntPtr, msg As Integer, wParam As IntPtr, lParam As IntPtr) As IntPtr
    End Function

    ' Console-calibrated foreground colors for the dark RichTextBox output pane (WCAG AA >= 4.5:1 on Light #1E1E1E and Dark #0D1117).
    Private Shared ReadOnly ConsoleFailColor As Color = Color.FromArgb(255, 123, 114)
    Private Shared ReadOnly ConsoleWarnColor As Color = Color.FromArgb(227, 179, 65)
    Private Shared ReadOnly ConsolePassColor As Color = Color.FromArgb(86, 211, 100)
    Private Shared ReadOnly ConsoleInfoColor As Color = Color.FromArgb(121, 192, 255)

    Private txtOutput As RichTextBox
    Private btnRerun As Button
    Private btnCopy As Button
    Private btnClose As Button
    Private pnlLeftButtons As FlowLayoutPanel
    Private pnlBottom As Panel
    Private pnlHeader As Panel
    Private pnlSummary As Panel
    Private lblTitle As Label
    Private lblStatusBadge As Label
    Private lblSummary As Label
    Private lblNextStep As Label
    Private lblCopyStatus As Label

    Private _rawReportText As String = ""
    Private _outcomeKind As String = "ready"
    Private _isRunning As Boolean = False

    Public Sub New()
        InitializeComponent()
    End Sub

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.Text = "PQ Doctor - Repository Health & Diagnostics"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(780, 560)
        Me.MinimumSize = New Size(650, 450)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = True
        Me.KeyPreview = True
        Me.StartPosition = FormStartPosition.CenterParent
        Me.Font = New Font("Segoe UI", 9.0F)

        ' Header panel with title and outcome badge
        pnlHeader = New Panel With {
            .Dock = DockStyle.Top,
            .Height = 44,
            .Padding = New Padding(12, 6, 12, 6)
        }

        lblTitle = New Label With {
            .Dock = DockStyle.Fill,
            .AutoEllipsis = True,
            .Text = "Repository Health Check",
            .Font = New Font("Segoe UI", 11.0F, FontStyle.Bold),
            .TextAlign = ContentAlignment.MiddleLeft
        }

        lblStatusBadge = New Label With {
            .Dock = DockStyle.Right,
            .AutoSize = True,
            .Text = "● Ready",
            .Font = New Font("Segoe UI", 9.5F, FontStyle.Bold),
            .TextAlign = ContentAlignment.MiddleRight
        }

        pnlHeader.Controls.AddRange({lblTitle, lblStatusBadge})

        ' Summary panel with plain-language status and next-step guidance
        pnlSummary = New Panel With {
            .Name = "pnlSummary",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Padding = New Padding(12, 0, 12, 8)
        }
        pnlSummary.SuspendLayout()

        lblSummary = New Label With {
            .Name = "lblSummary",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F),
            .UseMnemonic = False,
            .MaximumSize = New Size(Me.ClientSize.Width - 24, 0),
            .Text = "Checking registered projects.."
        }

        lblNextStep = New Label With {
            .Name = "lblSubNextStep",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .Font = New Font("Segoe UI", 9.0F),
            .Padding = New Padding(0, 2, 0, 0),
            .UseMnemonic = False,
            .MaximumSize = New Size(Me.ClientSize.Width - 24, 0),
            .Visible = False
        }

        ' WinForms docks from the back of Controls forward: lblSummary (Top, topmost), lblNextStep (Top, below summary).
        pnlSummary.Controls.AddRange({lblNextStep, lblSummary})
        pnlSummary.ResumeLayout(False)
        pnlSummary.PerformLayout()

        ' Output RichTextBox
        txtOutput = New RichTextBox With {
            .Dock = DockStyle.Fill,
            .Font = New Font("Consolas", 10.0F),
            .ReadOnly = True,
            .BorderStyle = BorderStyle.None
        }

        ' Bottom button bar: pre-size before adding children and dock buttons so Close stays visible at all widths and DPIs.
        pnlBottom = New Panel With {
            .Name = "pnlBottom",
            .Dock = DockStyle.Bottom,
            .Size = New Size(Me.ClientSize.Width, 48),
            .Padding = New Padding(12, 8, 12, 8)
        }
        pnlBottom.SuspendLayout()

        pnlLeftButtons = New FlowLayoutPanel With {
            .Name = "pnlButtons",
            .Dock = DockStyle.Left,
            .FlowDirection = FlowDirection.LeftToRight,
            .WrapContents = False,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Margin = Padding.Empty,
            .Padding = Padding.Empty
        }
        pnlLeftButtons.SuspendLayout()

        btnRerun = New Button With {
            .Name = "btnRerun",
            .Text = "↻ &Re-run Doctor",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(136, 32),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 8, 0),
            .AccessibleName = "Re-run Doctor diagnostic checks",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnRerun.Click, AddressOf BtnRerun_Click

        btnCopy = New Button With {
            .Name = "btnCopy",
            .Text = "📋 &Copy Report",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(126, 32),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = Padding.Empty,
            .AccessibleName = "Copy report text to clipboard",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnCopy.Click, AddressOf BtnCopy_Click

        pnlLeftButtons.Controls.AddRange({btnRerun, btnCopy})

        lblCopyStatus = New Label With {
            .Name = "lblCopyStatus",
            .Dock = DockStyle.Fill,
            .Text = "",
            .AutoSize = False,
            .AutoEllipsis = True,
            .UseMnemonic = False,
            .TabStop = False,
            .Padding = New Padding(12, 0, 12, 0),
            .TextAlign = ContentAlignment.MiddleLeft,
            .AccessibleName = "Clipboard status"
        }

        btnClose = New Button With {
            .Name = "btnClose",
            .Text = "Close",
            .Dock = DockStyle.Right,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(100, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = Padding.Empty,
            .AccessibleName = "Close dialog",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnClose.Click, Sub() Me.Close()

        ' WinForms docks from the back of Controls forward: btnClose (Right), pnlLeftButtons (Left), lblCopyStatus (Fill).
        pnlBottom.Controls.AddRange({lblCopyStatus, pnlLeftButtons, btnClose})

        Me.Controls.Add(txtOutput)
        Me.Controls.Add(pnlBottom)
        Me.Controls.Add(pnlSummary)
        Me.Controls.Add(pnlHeader)

        ' APP-BEHAVIOUR Rule 1: Escape = Cancel = Close box
        Me.CancelButton = btnClose
        Me.AcceptButton = btnClose

        ' Tab Order
        pnlBottom.TabIndex = 0
        pnlLeftButtons.TabIndex = 0
        btnRerun.TabIndex = 0
        btnCopy.TabIndex = 1
        btnClose.TabIndex = 1
        lblCopyStatus.TabIndex = 2
        txtOutput.TabIndex = 1

        pnlLeftButtons.ResumeLayout(False)
        pnlLeftButtons.PerformLayout()
        pnlBottom.ResumeLayout(False)
        pnlBottom.PerformLayout()
        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        If Not WindowManager.TryRestoreWindowLayout(Me, WindowManager.KindDoctor) Then
            UiState.ClampDialogToWorkingArea(Me)
        End If
    End Sub

    Protected Overrides Sub OnKeyDown(e As KeyEventArgs)
        MyBase.OnKeyDown(e)
        If e.KeyCode = Keys.F5 Then
            RequestRefresh()
            e.Handled = True
        End If
    End Sub

    Public Async Sub RequestRefresh()
        Await RunDoctorAsync()
    End Sub

    Protected Overrides Async Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        ThemeService.ApplyTheme(Me)
        ApplyStatusColors()
        AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        Await RunDoctorAsync()
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        MyBase.OnFormClosed(e)
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        ThemeService.ApplyTheme(Me)
        ApplyStatusColors()
        If Not String.IsNullOrEmpty(_rawReportText) Then
            FormatAndAppendReport(_rawReportText)
        End If
    End Sub

    Protected Overrides Sub OnResize(e As EventArgs)
        MyBase.OnResize(e)
        If lblSummary IsNot Nothing AndAlso lblNextStep IsNot Nothing Then
            Dim maxW = Math.Max(200, Me.ClientSize.Width - 24)
            lblSummary.MaximumSize = New Size(maxW, 0)
            lblNextStep.MaximumSize = New Size(maxW, 0)
        End If
    End Sub

    Private Sub ApplyStatusColors()
        Dim p = ThemeService.Palette
        Select Case _outcomeKind
            Case "fail" : lblStatusBadge.ForeColor = p.StatusDanger
            Case "warn" : lblStatusBadge.ForeColor = p.StatusWarning
            Case "pass" : lblStatusBadge.ForeColor = p.StatusSuccess
            Case Else : lblStatusBadge.ForeColor = p.TextMuted
        End Select
        lblSummary.ForeColor = p.TextPrimary
        lblNextStep.ForeColor = p.TextMuted
        lblCopyStatus.ForeColor = p.TextMuted
    End Sub

    Private Async Sub BtnRerun_Click(sender As Object, e As EventArgs)
        Await RunDoctorAsync()
    End Sub

    Private Sub BtnCopy_Click(sender As Object, e As EventArgs)
        If Not String.IsNullOrEmpty(_rawReportText) Then
            Clipboard.SetText(_rawReportText)
            lblCopyStatus.Text = "✓ Report copied to clipboard"
            lblCopyStatus.ForeColor = ThemeService.Palette.TextMuted
        End If
    End Sub

    Public Shared Function ClassifyDoctorLine(line As String) As String
        If String.IsNullOrWhiteSpace(line) Then Return "normal"
        Dim trimmed = line.TrimStart()
        If Regex.IsMatch(trimmed, "^(FAIL\b|pq:\s+\S+\s+-|Error:|\[stderr\])", RegexOptions.CultureInvariant) Then Return "fail"
        If Regex.IsMatch(trimmed, "^WARN\b", RegexOptions.CultureInvariant) Then Return "warn"
        If Regex.IsMatch(trimmed, "^PASS\b", RegexOptions.CultureInvariant) Then Return "pass"
        If Regex.IsMatch(trimmed, "^(NOTE\b|#|===|pq doctor:)", RegexOptions.CultureInvariant) Then Return "info"
        Return "normal"
    End Function

    Public Shared Function GetConsoleLineColor(kind As String, p As ThemePalette) As Color
        Select Case kind
            Case "fail" : Return ConsoleFailColor
            Case "warn" : Return ConsoleWarnColor
            Case "pass" : Return ConsolePassColor
            Case "info" : Return ConsoleInfoColor
            Case Else : Return p.ConsoleText
        End Select
    End Function

    Public Shared Function BuildDoctorSummary(report As String, exitCode As Integer) As (Summary As String, NextStep As String)
        Dim lines = If(report, "").Split({vbCrLf, vbLf, vbCr}, StringSplitOptions.None)
        Dim passCount = 0
        Dim warnCount = 0
        Dim failCount = 0
        Dim issues As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

        For Each line In lines
            Dim kind = ClassifyDoctorLine(line)
            Select Case kind
                Case "pass"
                    passCount += 1
                Case "warn"
                    warnCount += 1
                    Dim mw = Regex.Match(line.TrimStart(), "^WARN\s+\S+\s+([a-z0-9-]+)\b", RegexOptions.CultureInvariant Or RegexOptions.IgnoreCase)
                    If mw.Success Then issues.Add(mw.Groups(1).Value)
                Case "fail"
                    failCount += 1
                    Dim mf = Regex.Match(line.TrimStart(), "^FAIL\s+\S+\s+([a-z0-9-]+)\b", RegexOptions.CultureInvariant Or RegexOptions.IgnoreCase)
                    If mf.Success Then issues.Add(mf.Groups(1).Value)
            End Select
        Next

        Dim summary As String
        If exitCode <> 0 AndAlso failCount = 0 Then
            summary = $"Health check failed (exit {exitCode}). Review the details below."
        ElseIf failCount > 0 AndAlso warnCount > 0 Then
            summary = $"{failCount} failure(s), {warnCount} warning(s), and {passCount} passed check(s) found."
        ElseIf failCount > 0 Then
            summary = $"{failCount} failure(s) and {passCount} passed check(s) found. Fix the failures before starting automated runs."
        ElseIf warnCount > 0 Then
            summary = $"{warnCount} warning(s) and {passCount} passed check(s) found. Projects can run, but review the notes below."
        Else
            summary = $"All {passCount} check(s) passed. Every registered project looks healthy."
        End If

        If failCount = 0 AndAlso warnCount = 0 AndAlso exitCode = 0 Then
            Return (summary, "")
        End If

        Dim hints As New List(Of String)()
        If issues.Contains("stamp") Then
            hints.Add("Outdated or missing rules stamp: open the affected project and run /adopt-canon to refresh its rules.")
        End If
        If issues.Contains("path") Then
            hints.Add("Missing project folder: verify the folder exists or update its registration.")
        End If
        If issues.Contains("profile") Then
            hints.Add("Missing or invalid profile file: check .sza-profile.json in the affected project.")
        End If
        If issues.Contains("ledger") Then
            hints.Add("Catalog validation failed: run spec_catalog/validate.ps1 in the affected project and fix reported errors.")
        End If
        If issues.Contains("spec-homes") Then
            hints.Add("Misplaced closed ticket files: run spec_catalog/reconcile-spec-homes.ps1 -Apply in the affected project.")
        End If
        If issues.Contains("trust") Then
            hints.Add("Workspace not yet trusted: open the project folder in Claude Code once and accept the trust dialog.")
        End If
        If issues.Contains("launcher") Then
            hints.Add("Missing queue launcher: run task-flow-init in the affected project.")
        End If
        If issues.Contains("complexity") Then
            hints.Add("Missing ticket difficulty grade: review the listed tickets and add a Complexity line.")
        End If
        If issues.Contains("block-external") Then
            hints.Add("Owner action parked as external: move the listed tickets to BlockQuestions with a DO: action.")
        End If
        If issues.Contains("agent-model") Then
            hints.Add("Unpinned subagent model: specify an explicit model tier in the listed .claude/agents files.")
        End If
        If hints.Count = 0 Then
            hints.Add("Review the highlighted WARN or FAIL lines below for project-specific details.")
        End If

        Dim nextStep = String.Join(" ", hints.Take(2))
        If hints.Count > 2 Then
            nextStep &= $" (+{hints.Count - 2} more hint(s) in the report below.)"
        End If
        Return (summary, nextStep)
    End Function

    Private Async Function RunDoctorAsync() As Task
        If _isRunning OrElse IsDisposed Then Return
        _isRunning = True
        btnRerun.Enabled = False
        btnCopy.Enabled = False
        Try
            _outcomeKind = "running"
            lblStatusBadge.Text = "⏳ Running health checks.."
            lblSummary.Text = "Checking all registered projects for missing files, outdated rules, and catalog errors.."
            lblNextStep.Text = ""
            lblNextStep.Visible = False
            lblCopyStatus.Text = ""
            ApplyStatusColors()

            txtOutput.Clear()
            txtOutput.SelectionColor = GetConsoleLineColor("info", ThemeService.Palette)
            txtOutput.AppendText("Running repository health checks in the background.. Please wait." & vbCrLf & vbCrLf)

            Dim res = Await PqCli.RunSilentAsync("doctor", "-All")
            If IsDisposed Then Return
            _rawReportText = res.Output
            If Not String.IsNullOrWhiteSpace(res.ErrorOutput) Then
                _rawReportText &= vbCrLf & "[stderr]" & vbCrLf & res.ErrorOutput
            End If

            FormatAndAppendReport(_rawReportText)

            Dim reportLines = _rawReportText.Split({vbCrLf, vbLf, vbCr}, StringSplitOptions.None)
            Dim hasFail = res.ExitCode <> 0 OrElse reportLines.Any(Function(l) ClassifyDoctorLine(l) = "fail")
            Dim hasWarn = reportLines.Any(Function(l) ClassifyDoctorLine(l) = "warn")

            If hasFail Then
                _outcomeKind = "fail"
                lblStatusBadge.Text = "● FAIL: Issues detected"
            ElseIf hasWarn Then
                _outcomeKind = "warn"
                lblStatusBadge.Text = "● WARN: Warnings reported"
            Else
                _outcomeKind = "pass"
                lblStatusBadge.Text = "● PASS: All checks clean"
            End If

            Dim summaryInfo = BuildDoctorSummary(_rawReportText, res.ExitCode)
            lblSummary.Text = summaryInfo.Summary
            lblNextStep.Text = summaryInfo.NextStep
            lblNextStep.Visible = Not String.IsNullOrEmpty(summaryInfo.NextStep)
            ApplyStatusColors()
        Finally
            _isRunning = False
            If Not IsDisposed Then
                btnRerun.Enabled = True
                btnCopy.Enabled = True
            End If
        End Try
    End Function

    Private Sub FormatAndAppendReport(report As String)
        If IsDisposed Then Return
        Dim lines = report.Split({vbCrLf, vbLf, vbCr}, StringSplitOptions.None)
        Dim p = ThemeService.Palette

        If txtOutput.IsHandleCreated Then
            SendMessage(txtOutput.Handle, WM_SETREDRAW, IntPtr.Zero, IntPtr.Zero)
        End If
        txtOutput.SuspendLayout()
        Try
            txtOutput.Clear()
            For Each line In lines
                txtOutput.SelectionColor = GetConsoleLineColor(ClassifyDoctorLine(line), p)
                txtOutput.AppendText(line & vbCrLf)
            Next
            txtOutput.SelectionStart = 0
            txtOutput.ScrollToCaret()
        Finally
            txtOutput.ResumeLayout()
            If txtOutput.IsHandleCreated Then
                SendMessage(txtOutput.Handle, WM_SETREDRAW, New IntPtr(1), IntPtr.Zero)
                txtOutput.Invalidate()
            End If
        End Try
    End Sub
End Class
