Option Explicit On
Option Strict On

Imports System.Linq
Imports System.Runtime.InteropServices
Imports System.Text.RegularExpressions

Public Enum ReportViewKind
    DailyReport = 0
    OpenProblems = 1
    DryRunPreview = 2
End Enum

''' <summary>
''' Dedicated readable dialog for the daily activity report, open problems, and execution plan preview with severity colors and plain-language next steps.
''' </summary>
Public Class FormReportView
    Inherits Form

    Private Const WM_SETREDRAW As Integer = &HB

    <DllImport("user32.dll", CharSet:=CharSet.Auto)>
    Private Shared Function SendMessage(hWnd As IntPtr, msg As Integer, wParam As IntPtr, lParam As IntPtr) As IntPtr
    End Function

    ' Console-calibrated foreground colors for the dark RichTextBox output pane (WCAG AA >= 4.5:1 on Light #1E1E1E and Dark #0D1117).
    Private Shared ReadOnly ConsoleHighColor As Color = Color.FromArgb(255, 123, 114)
    Private Shared ReadOnly ConsoleWarnColor As Color = Color.FromArgb(227, 179, 65)
    Private Shared ReadOnly ConsolePassColor As Color = Color.FromArgb(86, 211, 100)
    Private Shared ReadOnly ConsoleSectionColor As Color = Color.FromArgb(121, 192, 255)
    Private Shared ReadOnly ConsoleHintColor As Color = Color.FromArgb(173, 214, 255)
    Private Shared ReadOnly ConsoleMutedColor As Color = Color.FromArgb(165, 175, 188)

    Public Class ParsedFinding
        Public Property Fid As String = ""
        Public Property Severity As String = ""
        Public Property Target As String = ""
        Public Property Details As String = ""
        Public Property Value As String = ""
        Public Property Threshold As String = ""
        Public Property Evidence As String = ""
    End Class

    Private ReadOnly _kind As ReportViewKind
    Private _consoleBoldFont As Font
    Private txtOutput As RichTextBox
    Private btnRefresh As Button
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

    Private _rawText As String = ""
    Private _lastExitCode As Integer = 0
    Private _outcomeKind As String = "ready"
    Private _isLoading As Boolean = False

    Public ReadOnly Property Kind As ReportViewKind
        Get
            Return _kind
        End Get
    End Property

    Public Shared Function GetWindowKind(kind As ReportViewKind) As String
        Select Case kind
            Case ReportViewKind.DailyReport : Return WindowManager.KindDailyReport
            Case ReportViewKind.OpenProblems : Return WindowManager.KindOpenProblems
            Case Else : Return WindowManager.KindDryRunPreview
        End Select
    End Function

    Public Sub New(kind As ReportViewKind)
        _kind = kind
        InitializeComponent()
    End Sub

    Private Function GetViewTitle() As String
        Select Case _kind
            Case ReportViewKind.DailyReport : Return "Daily Activity Report (Last 24 Hours)"
            Case ReportViewKind.OpenProblems : Return "Open Problems (Last 7 Days)"
            Case Else : Return "Execution Plan Preview"
        End Select
    End Function

    Private Function GetInitialSummary() As String
        Select Case _kind
            Case ReportViewKind.DailyReport : Return "Loading activity summary.."
            Case ReportViewKind.OpenProblems : Return "Loading open problems.."
            Case Else : Return "Loading execution plan preview.."
        End Select
    End Function

    Private Function GetLoadingSummary() As String
        Select Case _kind
            Case ReportViewKind.DailyReport : Return "Gathering passes, outcomes, costs, and findings from the last 24 hours.."
            Case ReportViewKind.OpenProblems : Return "Checking open findings from the last 7 days.."
            Case Else : Return "Ranking every enabled repository to preview the next slots.."
        End Select
    End Function

    Private Function GetLoadingConsoleText() As String
        Select Case _kind
            Case ReportViewKind.DailyReport : Return "Loading daily activity report.. Please wait."
            Case ReportViewKind.OpenProblems : Return "Loading open problems.. Please wait."
            Case Else : Return "Ranking enabled repositories.. Please wait (this can take up to a minute)."
        End Select
    End Function

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Dim viewTitle = GetViewTitle()
        Me.Text = viewTitle
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(860, 620)
        Me.MinimumSize = New Size(680, 460)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = True
        Me.KeyPreview = True
        Me.StartPosition = FormStartPosition.CenterParent
        Me.Font = New Font("Segoe UI", 9.0F)
        _consoleBoldFont = New Font("Consolas", 10.0F, FontStyle.Bold)

        ' Header panel with plain title and outcome badge
        pnlHeader = New Panel With {
            .Dock = DockStyle.Top,
            .Height = 44,
            .Padding = New Padding(12, 6, 12, 6)
        }

        lblTitle = New Label With {
            .Dock = DockStyle.Fill,
            .AutoEllipsis = True,
            .Text = viewTitle,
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

        ' Summary panel with plain-language overview and suggested next step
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
            .Text = GetInitialSummary()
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

        ' Pre-sized docked bottom bar matching FormDoctor so Close stays visible at all widths and DPIs.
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

        btnRefresh = New Button With {
            .Name = "btnRefresh",
            .Text = "↻ &Refresh",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(110, 32),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 8, 0),
            .AccessibleName = "Refresh view",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnRefresh.Click, AddressOf BtnRefresh_Click

        btnCopy = New Button With {
            .Name = "btnCopy",
            .Text = "📋 &Copy",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(100, 32),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = Padding.Empty,
            .AccessibleName = "Copy report text to clipboard",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnCopy.Click, AddressOf BtnCopy_Click

        pnlLeftButtons.Controls.AddRange({btnRefresh, btnCopy})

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

        Me.CancelButton = btnClose
        Me.AcceptButton = btnClose

        pnlBottom.TabIndex = 0
        pnlLeftButtons.TabIndex = 0
        btnRefresh.TabIndex = 0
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
        If Not WindowManager.TryRestoreWindowLayout(Me, GetWindowKind(_kind)) Then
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
        Await LoadDataAsync()
    End Sub

    Protected Overrides Async Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        ThemeService.ApplyTheme(Me)
        ApplyStatusColors()
        AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        Await LoadDataAsync()
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        If _consoleBoldFont IsNot Nothing Then
            _consoleBoldFont.Dispose()
            _consoleBoldFont = Nothing
        End If
        MyBase.OnFormClosed(e)
    End Sub

    Protected Overrides Sub OnResize(e As EventArgs)
        MyBase.OnResize(e)
        If lblSummary IsNot Nothing AndAlso lblNextStep IsNot Nothing Then
            Dim maxW = Math.Max(200, Me.ClientSize.Width - 24)
            lblSummary.MaximumSize = New Size(maxW, 0)
            lblNextStep.MaximumSize = New Size(maxW, 0)
        End If
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        ThemeService.ApplyTheme(Me)
        ApplyStatusColors()
        If Not String.IsNullOrEmpty(_rawText) Then
            RenderContent(_rawText, _lastExitCode)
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

    Private Async Sub BtnRefresh_Click(sender As Object, e As EventArgs)
        Await LoadDataAsync()
    End Sub

    Private Sub BtnCopy_Click(sender As Object, e As EventArgs)
        If txtOutput.TextLength > 0 Then
            Clipboard.SetText(txtOutput.Text)
            lblCopyStatus.Text = "✓ Copied to clipboard"
            lblCopyStatus.ForeColor = ThemeService.Palette.TextMuted
        End If
    End Sub

    Public Shared Function DescribeFinding(findingId As String) As (Title As String, Explanation As String, NextStep As String)
        Dim key = If(findingId, "").Trim().ToUpperInvariant()
        Select Case key
            Case "PQ-DATA01"
                Return (
                    "Event log or runner error",
                    "The runner recorded an error, a gap, or an unreadable line in its activity log.",
                    "Open the matching worker log or Doctor report to see what failed, then check disk access and CLI setup."
                )
            Case "PQ-RACE01"
                Return (
                    "Two workers claimed the same ticket",
                    "A worker lost its lock because another session or worker picked up the same ticket.",
                    "Check Active Workers for duplicate processes and verify each worker runs with its own session lease."
                )
            Case "PQ-THRASH01"
                Return (
                    "Ticket repeated without progress",
                    "A ticket was tried repeatedly without moving forward and may have been held back by the runner.",
                    "Open the ticket spec to clarify missing instructions or split it into smaller steps, then run it again."
                )
            Case "PQ-LIMIT01"
                Return (
                    "Provider pause ran longer than expected",
                    "An estimated rate-limit hold stayed active past the safety cap.",
                    "Open Providers to check the provider quota and clear any stale hold if the limit has reset."
                )
            Case "PQ-RES03"
                Return (
                    "Long wait for build or emulator slot",
                    "A ticket waited 30 minutes or more for a shared build or emulator resource.",
                    "Check whether another worker or app is holding a build or emulator lease, or lower concurrent workers."
                )
            Case "PQ-XREPO01"
                Return (
                    "Circular blocker across projects",
                    "Two or more tickets in different projects are waiting on each other in a loop.",
                    "Open the affected ticket specs and remove the circular blocker link so one ticket can proceed."
                )
            Case "PQ-COST02"
                Return (
                    "Light tickets taking too many passes",
                    "A high share of tickets marked light required three or more passes to finish.",
                    "Review recent light tickets in the report and raise their complexity grade or adjust provider routes."
                )
            Case "PQ-ADOPT01"
                Return (
                    "Project success rate trails portfolio",
                    "One project finishes cleanly noticeably less often than the rest of the portfolio.",
                    "Run Doctor for that project and review its recent failed passes to spot recurring setup or rule issues."
                )
            Case "PQ-SAFE02"
                Return (
                    "Daily limit of robot-filed tickets hit",
                    "Automatic ticket creation reached its configured daily safety cap.",
                    "Review newly filed Draft tickets to make sure there is no loop, then adjust the cap only if needed."
                )
            Case "STALE HOLD"
                Return (
                    "Outdated project hold",
                    "A project is held for missing a ticket queue, but that queue now exists.",
                    "Select the project and click Release if no other reason keeps it on hold."
                )
            Case "PHONE INBOX"
                Return (
                    "Phone inbox packet needs attention",
                    "A packet in the phone inbox is waiting too long, unreadable, or names an unknown project.",
                    "Check the packet in the inbox folder, register any missing project, or inspect the inbox watcher."
                )
            Case Else
                Return (
                    "Reported finding",
                    "The portfolio analyzer flagged an item that may need operator review.",
                    "Review the details below and check Doctor or the affected project log."
                )
        End Select
    End Function

    Public Shared Function ParseFindingLine(line As String) As ParsedFinding
        If String.IsNullOrWhiteSpace(line) Then Return Nothing
        Dim m = Regex.Match(line.Trim(), "^(PQ-[A-Z0-9]+)\s+\[(high|medium|low)\]\s*->\s*([^:]+):\s*(.+)$", RegexOptions.CultureInvariant Or RegexOptions.IgnoreCase)
        If Not m.Success Then Return Nothing

        Dim pf As New ParsedFinding With {
            .Fid = m.Groups(1).Value.ToUpperInvariant(),
            .Severity = m.Groups(2).Value.ToLowerInvariant(),
            .Target = m.Groups(3).Value.Trim(),
            .Details = m.Groups(4).Value.Trim()
        }

        Dim evIdx = pf.Details.IndexOf("  evidence:", StringComparison.OrdinalIgnoreCase)
        If evIdx >= 0 Then
            pf.Evidence = pf.Details.Substring(evIdx + "  evidence:".Length).Trim()
            pf.Details = pf.Details.Substring(0, evIdx).Trim()
        End If

        Dim mv = Regex.Match(pf.Details, "\s*\(value\s+([^,]+),\s*threshold\s+([^)]+)\)\s*$", RegexOptions.CultureInvariant Or RegexOptions.IgnoreCase)
        If mv.Success Then
            pf.Value = mv.Groups(1).Value.Trim()
            pf.Threshold = mv.Groups(2).Value.Trim()
            pf.Details = pf.Details.Substring(0, mv.Index).Trim()
        End If

        Return pf
    End Function

    Private Async Function LoadDataAsync() As Task
        If _isLoading OrElse IsDisposed Then Return
        _isLoading = True
        btnRefresh.Enabled = False
        btnCopy.Enabled = False
        Try
            _outcomeKind = "running"
            lblStatusBadge.Text = "⏳ Loading.."
            lblSummary.Text = GetLoadingSummary()
            lblNextStep.Text = ""
            lblNextStep.Visible = False
            lblCopyStatus.Text = ""
            ApplyStatusColors()

            txtOutput.Clear()
            txtOutput.SelectionColor = ConsoleSectionColor
            txtOutput.AppendText(GetLoadingConsoleText() & vbCrLf)

            Dim cliArgs As String()
            Select Case _kind
                Case ReportViewKind.DailyReport
                    cliArgs = New String() {"report", "-Days", "1"}
                Case ReportViewKind.OpenProblems
                    cliArgs = New String() {"problems"}
                Case Else
                    cliArgs = New String() {"dry-run"}
            End Select
            Dim res = Await PqCli.RunSilentAsync(cliArgs)
            If IsDisposed Then Return

            _lastExitCode = res.ExitCode
            _rawText = If(res.Output, "")
            If Not String.IsNullOrWhiteSpace(res.ErrorOutput) Then
                _rawText &= If(_rawText.Length > 0, vbCrLf, "") & "[stderr]" & vbCrLf & res.ErrorOutput
            End If

            UpdateHeaderAndSummary(_rawText, res.ExitCode)
            RenderContent(_rawText, res.ExitCode)
            ApplyStatusColors()
        Finally
            _isLoading = False
            If Not IsDisposed Then
                btnRefresh.Enabled = True
                btnCopy.Enabled = True
            End If
        End Try
    End Function

    Private Sub UpdateHeaderAndSummary(raw As String, exitCode As Integer)
        Dim lines = If(raw, "").Split({vbCrLf, vbLf, vbCr}, StringSplitOptions.None)
        If _kind = ReportViewKind.DryRunPreview Then
            UpdateDryRunHeaderAndSummary(lines, exitCode)
            Return
        End If
        Dim highCount = 0
        Dim warnCount = 0
        Dim extraCount = 0
        Dim passHeadline = ""

        For Each line In lines
            Dim trimmed = line.Trim()
            If _kind = ReportViewKind.DailyReport AndAlso passHeadline = "" AndAlso
                (trimmed.StartsWith("passes ", StringComparison.OrdinalIgnoreCase) OrElse trimmed.StartsWith("no passes ", StringComparison.OrdinalIgnoreCase)) Then
                passHeadline = trimmed
            End If
            Dim pf = ParseFindingLine(line)
            If pf IsNot Nothing Then
                If pf.Severity = "high" Then
                    highCount += 1
                Else
                    warnCount += 1
                End If
            ElseIf trimmed.StartsWith("stale hold:", StringComparison.OrdinalIgnoreCase) OrElse
                   trimmed.StartsWith("phone inbox:", StringComparison.OrdinalIgnoreCase) Then
                extraCount += 1
            End If
        Next

        Dim totalIssues = highCount + warnCount + extraCount
        If exitCode <> 0 Then
            _outcomeKind = "fail"
            lblStatusBadge.Text = $"● ERROR: Exit {exitCode}"
            lblSummary.Text = "Could not load the view cleanly. Review the output below."
            lblNextStep.Text = "Next step: click Refresh, or run Doctor to check the portfolio setup."
            lblNextStep.Visible = True
        ElseIf highCount > 0 Then
            _outcomeKind = "fail"
            lblStatusBadge.Text = $"● {highCount} high, {warnCount + extraCount} other"
            lblSummary.Text = If(passHeadline <> "", $"{passHeadline}. {totalIssues} finding(s) need attention ({highCount} high severity).", $"{totalIssues} open problem(s) found ({highCount} high severity).")
            lblNextStep.Text = "Next step: address high-severity items first using the plain-language hints below."
            lblNextStep.Visible = True
        ElseIf totalIssues > 0 Then
            _outcomeKind = "warn"
            lblStatusBadge.Text = $"● {totalIssues} warning(s)"
            lblSummary.Text = If(passHeadline <> "", $"{passHeadline}. {totalIssues} warning(s) reported.", $"{totalIssues} open warning(s) found in the last 7 days.")
            lblNextStep.Text = "Next step: review each suggested action below; no high-severity errors were reported."
            lblNextStep.Visible = True
        Else
            _outcomeKind = "pass"
            lblStatusBadge.Text = "● Clean: No open findings"
            lblSummary.Text = If(passHeadline <> "", $"{passHeadline}. No open findings were reported.", "No open problems were found in the last 7 days.")
            lblNextStep.Text = ""
            lblNextStep.Visible = False
        End If
    End Sub

    Private Sub UpdateDryRunHeaderAndSummary(lines As String(), exitCode As Integer)
        Dim headerLine = ""
        Dim plannedSlots As New List(Of String)()
        Dim candidateCount = 0
        Dim skippedCount = 0

        For Each line In lines
            Dim trimmed = line.Trim()
            If trimmed = "" Then Continue For
            If headerLine = "" AndAlso trimmed.StartsWith("pq dry-run:", StringComparison.OrdinalIgnoreCase) Then
                headerLine = trimmed.Substring("pq dry-run:".Length).Trim()
            ElseIf Regex.IsMatch(trimmed, "^slot\s+\d+:", RegexOptions.CultureInvariant Or RegexOptions.IgnoreCase) Then
                plannedSlots.Add(trimmed)
            ElseIf Regex.IsMatch(trimmed, "^\d+\.\s+", RegexOptions.CultureInvariant) Then
                candidateCount += 1
            ElseIf trimmed.StartsWith("skip ", StringComparison.OrdinalIgnoreCase) OrElse
                   trimmed.StartsWith("held ", StringComparison.OrdinalIgnoreCase) Then
                skippedCount += 1
            End If
        Next

        If exitCode <> 0 Then
            _outcomeKind = "fail"
            lblStatusBadge.Text = $"● ERROR: Exit {exitCode}"
            lblSummary.Text = "Could not build the execution plan preview. Review the output below."
            lblNextStep.Text = "Next step: click Refresh, or run Doctor to check the portfolio setup."
            lblNextStep.Visible = True
        ElseIf plannedSlots.Count > 0 Then
            _outcomeKind = "pass"
            lblStatusBadge.Text = $"● {plannedSlots.Count} slot(s) planned"
            Dim topSlots = String.Join(", ", plannedSlots.Take(3))
            lblSummary.Text = If(headerLine <> "",
                $"{headerLine}. Top slots: {topSlots}.",
                $"Planned {plannedSlots.Count} slot(s) across {candidateCount} candidate(s). Top slots: {topSlots}.")
            lblNextStep.Text = If(skippedCount > 0,
                $"Next step: review the ranked order from #1 below ({skippedCount} skipped or held item(s) listed at the bottom).",
                "Next step: review the ranked order from #1 below, or click Start Workers in the main window to begin.")
            lblNextStep.Visible = True
        Else
            _outcomeKind = "warn"
            lblStatusBadge.Text = "● Nothing ready to run"
            lblSummary.Text = If(headerLine <> "",
                $"{headerLine}. No tickets are currently ready for a worker slot.",
                "No enabled tickets are currently ready for a worker slot.")
            lblNextStep.Text = "Next step: check skipped or held projects below, or add work via New Spec.. / Register.."
            lblNextStep.Visible = True
        End If
    End Sub

    Private Sub AppendStyledLine(text As String, color As Color, Optional bold As Boolean = False)
        txtOutput.SelectionStart = txtOutput.TextLength
        txtOutput.SelectionLength = 0
        txtOutput.SelectionColor = color
        txtOutput.SelectionFont = If(bold AndAlso _consoleBoldFont IsNot Nothing, _consoleBoldFont, txtOutput.Font)
        txtOutput.AppendText(text & vbCrLf)
    End Sub

    Private Sub AppendFindingBlock(pf As ParsedFinding, baseIndent As String, p As ThemePalette)
        Dim desc = DescribeFinding(pf.Fid)
        Dim isHigh = (pf.Severity = "high")
        Dim sevColor = If(isHigh, ConsoleHighColor, ConsoleWarnColor)
        Dim sevLabel = pf.Severity.ToUpperInvariant()

        AppendStyledLine($"{baseIndent}[{sevLabel}] {desc.Title} ({pf.Fid})", sevColor, bold:=True)
        AppendStyledLine($"{baseIndent}  What happened: {desc.Explanation}", p.ConsoleText)
        If pf.Details <> "" Then
            AppendStyledLine($"{baseIndent}  Details: {pf.Details}", p.ConsoleText)
        End If
        AppendStyledLine($"{baseIndent}  Next step: {desc.NextStep}", ConsoleHintColor)

        Dim techParts As New List(Of String)()
        If pf.Target <> "" Then techParts.Add($"owner: {pf.Target}")
        If pf.Value <> "" AndAlso pf.Threshold <> "" Then techParts.Add($"value {pf.Value}, threshold {pf.Threshold}")
        If pf.Evidence <> "" Then techParts.Add($"ref: {pf.Evidence}")
        If techParts.Count > 0 Then
            AppendStyledLine($"{baseIndent}  Technical ref: {String.Join(" | ", techParts)}", ConsoleMutedColor)
        End If
        AppendStyledLine("", p.ConsoleText)
    End Sub

    Private Sub AppendSpecialNoticeBlock(kindKey As String, rawLine As String, p As ThemePalette)
        Dim desc = DescribeFinding(kindKey)
        AppendStyledLine($"[WARNING] {desc.Title}", ConsoleWarnColor, bold:=True)
        AppendStyledLine($"  What happened: {desc.Explanation}", p.ConsoleText)
        AppendStyledLine($"  Details: {rawLine.Trim()}", p.ConsoleText)
        AppendStyledLine($"  Next step: {desc.NextStep}", ConsoleHintColor)
        AppendStyledLine("", p.ConsoleText)
    End Sub

    Private Sub RenderContent(raw As String, exitCode As Integer)
        If IsDisposed Then Return
        Dim lines = If(raw, "").Split({vbCrLf, vbLf, vbCr}, StringSplitOptions.None)
        Dim p = ThemeService.Palette

        If txtOutput.IsHandleCreated Then
            SendMessage(txtOutput.Handle, WM_SETREDRAW, IntPtr.Zero, IntPtr.Zero)
        End If
        txtOutput.SuspendLayout()
        Try
            txtOutput.Clear()
            If exitCode <> 0 AndAlso String.IsNullOrWhiteSpace(raw) Then
                AppendStyledLine($"Command exited with code {exitCode}.", ConsoleHighColor, bold:=True)
            End If

            Dim inStderr = False
            For Each line In lines
                Dim trimmed = line.Trim()
                If trimmed = "[stderr]" Then
                    inStderr = True
                    AppendStyledLine("Errors:", ConsoleHighColor, bold:=True)
                    Continue For
                End If

                If inStderr Then
                    If trimmed <> "" Then AppendStyledLine(line, ConsoleHighColor)
                    Continue For
                End If

                If _kind = ReportViewKind.DryRunPreview Then
                    If trimmed = "" Then
                        AppendStyledLine("", p.ConsoleText)
                    ElseIf trimmed.StartsWith("pq dry-run:", StringComparison.OrdinalIgnoreCase) Then
                        AppendStyledLine(trimmed, ConsoleSectionColor, bold:=True)
                    ElseIf Regex.IsMatch(trimmed, "^slot\s+\d+:", RegexOptions.CultureInvariant Or RegexOptions.IgnoreCase) Then
                        AppendStyledLine(line, ConsolePassColor, bold:=True)
                    ElseIf Regex.IsMatch(trimmed, "^\d+\.\s+", RegexOptions.CultureInvariant) Then
                        AppendStyledLine(line, p.ConsoleText, bold:=True)
                    ElseIf trimmed.StartsWith("next up:", StringComparison.OrdinalIgnoreCase) OrElse
                           trimmed.StartsWith("root of the chain", StringComparison.OrdinalIgnoreCase) OrElse
                           trimmed.StartsWith("lift ", StringComparison.OrdinalIgnoreCase) Then
                        AppendStyledLine(line, ConsoleHintColor)
                    ElseIf trimmed.StartsWith("skip ", StringComparison.OrdinalIgnoreCase) OrElse
                           trimmed.StartsWith("held ", StringComparison.OrdinalIgnoreCase) OrElse
                           trimmed.StartsWith("queue row ", StringComparison.OrdinalIgnoreCase) OrElse
                           trimmed.StartsWith("no enabled repositories", StringComparison.OrdinalIgnoreCase) Then
                        AppendStyledLine(line, ConsoleWarnColor)
                    Else
                        AppendStyledLine(line, p.ConsoleText)
                    End If
                    Continue For
                End If

                Dim pf = ParseFindingLine(line)
                If pf IsNot Nothing Then
                    Dim indent = If(line.StartsWith("  ", StringComparison.Ordinal), "  ", "")
                    AppendFindingBlock(pf, indent, p)
                    Continue For
                End If

                If trimmed.StartsWith("stale hold:", StringComparison.OrdinalIgnoreCase) Then
                    AppendSpecialNoticeBlock("STALE HOLD", line, p)
                    Continue For
                End If

                If trimmed.StartsWith("phone inbox:", StringComparison.OrdinalIgnoreCase) Then
                    AppendSpecialNoticeBlock("PHONE INBOX", line, p)
                    Continue For
                End If

                If trimmed = "" Then
                    AppendStyledLine("", p.ConsoleText)
                ElseIf trimmed.StartsWith("pq report -", StringComparison.OrdinalIgnoreCase) Then
                    AppendStyledLine(trimmed, ConsoleSectionColor, bold:=True)
                ElseIf trimmed = "findings: none" OrElse trimmed.StartsWith("no open findings", StringComparison.OrdinalIgnoreCase) Then
                    AppendStyledLine(trimmed, ConsolePassColor, bold:=True)
                ElseIf trimmed.EndsWith(":", StringComparison.Ordinal) AndAlso Not line.StartsWith("    ", StringComparison.Ordinal) Then
                    AppendStyledLine(line, ConsoleSectionColor, bold:=True)
                Else
                    AppendStyledLine(line, p.ConsoleText)
                End If
            Next

            txtOutput.SelectionStart = 0
            txtOutput.SelectionLength = 0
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
