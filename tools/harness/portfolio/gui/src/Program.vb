Option Explicit On
Option Strict On

Public NotInheritable Class DaemonCliArgs
    Public Property IsDaemonMode As Boolean = False
    Public Property PortfolioRoot As String = ""
    Public Property StayAlive As Boolean = False
    Public Property HandoffWait As Boolean = False
    Public Property InboxRoot As String = ""
    Public Property DisableInboxWatch As Boolean = False
    Public Property ParseError As String = ""
End Class

Public Module Program
    Public Function ParseCommandLine(args As String()) As DaemonCliArgs
        Dim parsed As New DaemonCliArgs()
        If args Is Nothing OrElse args.Length = 0 Then Return parsed

        Dim i = 0
        While i < args.Length
            Dim raw = If(args(i), "").Trim()
            If String.Equals(raw, "--daemon", StringComparison.OrdinalIgnoreCase) Then
                parsed.IsDaemonMode = True
            ElseIf String.Equals(raw, "--stay-alive", StringComparison.OrdinalIgnoreCase) Then
                parsed.StayAlive = True
            ElseIf String.Equals(raw, "--handoff-wait", StringComparison.OrdinalIgnoreCase) Then
                parsed.HandoffWait = True
            ElseIf String.Equals(raw, "--portfolio-root", StringComparison.OrdinalIgnoreCase) Then
                If i + 1 >= args.Length Then
                    parsed.ParseError = "Missing path value after --portfolio-root."
                    Return parsed
                End If
                Dim value = If(args(i + 1), "").Trim()
                If String.IsNullOrWhiteSpace(value) OrElse value.StartsWith("--", StringComparison.Ordinal) Then
                    parsed.ParseError = "Missing path value after --portfolio-root."
                    Return parsed
                End If
                parsed.PortfolioRoot = value
                i += 1
            ElseIf raw.StartsWith("--portfolio-root=", StringComparison.OrdinalIgnoreCase) Then
                Dim value = raw.Substring("--portfolio-root=".Length).Trim()
                If String.IsNullOrWhiteSpace(value) Then
                    parsed.ParseError = "Missing path value after --portfolio-root=."
                    Return parsed
                End If
                parsed.PortfolioRoot = value
            ElseIf String.Equals(raw, "--inbox-root", StringComparison.OrdinalIgnoreCase) Then
                If i + 1 >= args.Length Then
                    parsed.ParseError = "Missing path value after --inbox-root."
                    Return parsed
                End If
                Dim value = If(args(i + 1), "").Trim()
                If String.IsNullOrWhiteSpace(value) OrElse value.StartsWith("--", StringComparison.Ordinal) Then
                    parsed.ParseError = "Missing path value after --inbox-root."
                    Return parsed
                End If
                parsed.InboxRoot = value
                i += 1
            ElseIf raw.StartsWith("--inbox-root=", StringComparison.OrdinalIgnoreCase) Then
                Dim value = raw.Substring("--inbox-root=".Length).Trim()
                If String.IsNullOrWhiteSpace(value) Then
                    parsed.ParseError = "Missing path value after --inbox-root=."
                    Return parsed
                End If
                parsed.InboxRoot = value
            ElseIf String.Equals(raw, "--no-inbox-watch", StringComparison.OrdinalIgnoreCase) Then
                parsed.DisableInboxWatch = True
            End If
            i += 1
        End While

        Return parsed
    End Function

    <STAThread>
    Public Sub Main(args As String())
        Dim cli = ParseCommandLine(args)
        If cli.IsDaemonMode Then
            If Not String.IsNullOrWhiteSpace(cli.ParseError) Then
                Try
                    Console.Error.WriteLine(cli.ParseError)
                Catch
                End Try
                Environment.ExitCode = DaemonHost.ExitCodeInvalidArgs
                Return
            End If
            If String.IsNullOrWhiteSpace(cli.InboxRoot) AndAlso Not cli.DisableInboxWatch Then
                Environment.ExitCode = DaemonHost.RunHeadless(cli.PortfolioRoot, cli.StayAlive, cli.HandoffWait)
            Else
                Environment.ExitCode = DaemonHost.RunHeadless(cli.PortfolioRoot, cli.StayAlive, cli.HandoffWait, cli.InboxRoot, cli.DisableInboxWatch)
            End If
            Return
        End If

        ' PerMonitorV2 ensures crisp text scaling across different monitors per UI-SIZING & WINDOWS-UI.
        Application.SetHighDpiMode(HighDpiMode.PerMonitorV2)
        Application.EnableVisualStyles()
        Application.SetCompatibleTextRenderingDefault(False)
        ' An exception in an event handler (an Async Sub included) is shown, not allowed to close the panel.
        Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException)
        AddHandler Application.ThreadException,
            Sub(s, e) MessageBox.Show(e.Exception.ToString(), "PQ Control Panel - unexpected error", MessageBoxButtons.OK, MessageBoxIcon.Error)
        Application.Run(New MainForm())
    End Sub
End Module
