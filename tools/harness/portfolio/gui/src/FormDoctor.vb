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

    Private txtOutput As RichTextBox
    Private btnRerun As Button
    Private btnCopy As Button
    Private btnClose As Button
    Private pnlBottom As Panel
    Private pnlHeader As Panel
    Private lblTitle As Label
    Private lblStatusBadge As Label

    Private _rawReportText As String = ""

    Public Sub New()
        InitializeComponent()
    End Sub

    Private Sub InitializeComponent()
        Me.Text = "PQ Doctor - Repository Health & Diagnostics"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(780, 560)
        Me.MinimumSize = New Size(650, 450)
        Me.StartPosition = FormStartPosition.CenterParent
        Me.Font = New Font("Segoe UI", 9.0F)

        ' Header panel with title and outcome badge
        pnlHeader = New Panel With {
            .Dock = DockStyle.Top,
            .Height = 44,
            .Padding = New Padding(12, 6, 12, 6)
        }

        lblTitle = New Label With {
            .Dock = DockStyle.Left,
            .Width = 360,
            .Text = "PQ Doctor Report (pq doctor -All)",
            .Font = New Font("Segoe UI", 11.0F, FontStyle.Bold),
            .TextAlign = ContentAlignment.MiddleLeft
        }

        lblStatusBadge = New Label With {
            .Dock = DockStyle.Right,
            .Width = 260,
            .Text = "● Ready",
            .Font = New Font("Segoe UI", 9.5F, FontStyle.Bold),
            .TextAlign = ContentAlignment.MiddleRight
        }

        pnlHeader.Controls.AddRange({lblTitle, lblStatusBadge})

        ' Output RichTextBox
        txtOutput = New RichTextBox With {
            .Dock = DockStyle.Fill,
            .Font = New Font("Consolas", 10.0F),
            .ReadOnly = True,
            .BorderStyle = BorderStyle.None
        }

        ' Bottom button bar
        pnlBottom = New Panel With {
            .Dock = DockStyle.Bottom,
            .Height = 48,
            .Padding = New Padding(12, 8, 12, 8)
        }

        btnRerun = New Button With {
            .Text = "↻ &Re-run Doctor",
            .Size = New Size(140, 32),
            .Location = New Point(12, 8),
            .AccessibleName = "Re-run Doctor diagnostic checks",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnRerun.Click, AddressOf BtnRerun_Click

        btnCopy = New Button With {
            .Text = "📋 &Copy Report",
            .Size = New Size(130, 32),
            .Location = New Point(160, 8),
            .AccessibleName = "Copy report text to clipboard",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnCopy.Click, AddressOf BtnCopy_Click

        btnClose = New Button With {
            .Text = "Close",
            .Size = New Size(100, 32),
            .Anchor = AnchorStyles.Right Or AnchorStyles.Top,
            .Location = New Point(Me.ClientSize.Width - 112, 8),
            .AccessibleName = "Close dialog",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnClose.Click, Sub() Me.Close()

        pnlBottom.Controls.AddRange({btnRerun, btnCopy, btnClose})

        Me.Controls.Add(txtOutput)
        Me.Controls.Add(pnlBottom)
        Me.Controls.Add(pnlHeader)

        ' APP-BEHAVIOUR Rule 1: Escape = Cancel = Close box
        Me.CancelButton = btnClose
        Me.AcceptButton = btnClose

        ' Tab Order
        btnRerun.TabIndex = 0
        btnCopy.TabIndex = 1
        btnClose.TabIndex = 2
        txtOutput.TabIndex = 3
    End Sub

    Protected Overrides Async Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        ThemeService.ApplyTheme(Me)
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
        If Not String.IsNullOrEmpty(_rawReportText) Then
            FormatAndAppendReport(_rawReportText)
        End If
    End Sub

    Private Async Sub BtnRerun_Click(sender As Object, e As EventArgs)
        Await RunDoctorAsync()
    End Sub

    Private Sub BtnCopy_Click(sender As Object, e As EventArgs)
        If Not String.IsNullOrEmpty(_rawReportText) Then
            Clipboard.SetText(_rawReportText)
            lblStatusBadge.Text = "✓ Report copied to clipboard"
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

    Private Async Function RunDoctorAsync() As Task
        btnRerun.Enabled = False
        btnCopy.Enabled = False
        lblStatusBadge.Text = "⏳ Running diagnostics..."
        lblStatusBadge.ForeColor = ThemeService.Palette.TextMuted

        txtOutput.Clear()
        txtOutput.SelectionColor = ThemeService.Palette.StatusInfo
        txtOutput.AppendText("Running 'pq doctor -All' in background... Please wait." & vbCrLf & vbCrLf)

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
            lblStatusBadge.Text = "● FAIL: Issues detected"
            lblStatusBadge.ForeColor = ThemeService.Palette.StatusDanger
        ElseIf hasWarn Then
            lblStatusBadge.Text = "● WARN: Warnings reported"
            lblStatusBadge.ForeColor = ThemeService.Palette.StatusWarning
        Else
            lblStatusBadge.Text = "● PASS: All checks clean"
            lblStatusBadge.ForeColor = ThemeService.Palette.StatusSuccess
        End If

        btnRerun.Enabled = True
        btnCopy.Enabled = True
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
                Select Case ClassifyDoctorLine(line)
                    Case "fail" : txtOutput.SelectionColor = p.StatusDanger
                    Case "warn" : txtOutput.SelectionColor = p.StatusWarning
                    Case "pass" : txtOutput.SelectionColor = p.StatusSuccess
                    Case "info" : txtOutput.SelectionColor = p.StatusInfo
                    Case Else : txtOutput.SelectionColor = p.ConsoleText
                End Select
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
