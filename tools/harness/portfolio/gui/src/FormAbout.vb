Option Explicit On
Option Strict On

''' <summary>
''' About PQ Control Panel per ABOUT-PAGE rules 1 to 5: the description, the version of this build, the author block,
''' the program page, the operator guide and the documentation. Opening it contacts nothing: an address opens only on
''' a click.
''' </summary>
Public Class FormAbout
    Inherits Form

    Private Const AuthorSiteUrl As String = "https://sza.od.ua"
    Private Const ProgramPageUrl As String = "https://github.com/SerZhyAle/sza-unified-rules"
    Private Const DocumentationUrl As String = "https://github.com/SerZhyAle/sza-unified-rules/blob/main/tools/harness/portfolio/README.md"

    Private ReadOnly _links As New List(Of LinkLabel)()
    Private tblAbout As TableLayoutPanel
    Private btnClose As Button

    Public Sub New()
        InitializeComponent()
    End Sub

    Private Sub InitializeComponent()
        SuspendLayout()
        Text = "About PQ Control Panel"
        AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        AutoScaleMode = AutoScaleMode.Font
        Font = New Font("Segoe UI", 9.0F)
        ClientSize = New Size(480, 290)
        MinimumSize = New Size(380, 250)
        FormBorderStyle = FormBorderStyle.Sizable
        MaximizeBox = True
        MinimizeBox = True
        ShowInTaskbar = False
        StartPosition = FormStartPosition.CenterParent

        tblAbout = New TableLayoutPanel With {
            .Name = "tblAbout",
            .Dock = DockStyle.Fill,
            .AutoScroll = True,
            .AutoSize = False,
            .ColumnCount = 1,
            .Padding = New Padding(16, 12, 16, 12)
        }
        tblAbout.SuspendLayout()
        tblAbout.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))

        Dim lblTitle = AddText("lblTitle", "PQ Control Panel")
        lblTitle.Font = New Font("Segoe UI", 12.0F, FontStyle.Bold)
        AddText("lblDescription", "One window over pq, the portfolio queue: its robots, tickets and releases across every registered project.")
        AddText("lblVersion", $"Version {Application.ProductVersion}")

        ' The author block (rule 3): on the surface itself, above the other links.
        Dim lblAuthor = AddText("lblAuthor", "Author: Serhii Zhyhunenko")
        lblAuthor.Margin = New Padding(0, 10, 0, 0)
        AddLink("lnkAuthorSite", AuthorSiteUrl, Function() PqCli.OpenUrl(AuthorSiteUrl))

        Dim lnkPage = AddLink("lnkProgramPage", "Program page", Function() PqCli.OpenUrl(ProgramPageUrl))
        lnkPage.Margin = New Padding(0, 10, 0, 3)
        ' No row that leads nowhere (rule 2): the local guide is offered only where the file is.
        Dim guide = PqCli.GetGuidePath()
        If File.Exists(guide) Then AddLink("lnkGuide", "Help: operator guide", Function() PqCli.OpenGuide(guide))
        AddLink("lnkDocumentation", "Documentation", Function() PqCli.OpenUrl(DocumentationUrl))

        Dim pnlBottom As New TableLayoutPanel With {
            .Name = "pnlBottom",
            .Dock = DockStyle.Bottom,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Padding = New Padding(16, 8, 16, 12),
            .ColumnCount = 2,
            .RowCount = 1
        }
        pnlBottom.SuspendLayout()
        pnlBottom.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlBottom.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        pnlBottom.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        btnClose = New Button With {
            .Name = "btnClose",
            .Text = "Close",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(100, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = Padding.Empty,
            .AccessibleName = "Close dialog",
            .AccessibleRole = AccessibleRole.PushButton,
            .DialogResult = DialogResult.Cancel
        }
        pnlBottom.Controls.Add(btnClose, 1, 0)

        Controls.Add(tblAbout)
        Controls.Add(pnlBottom)

        ' APP-BEHAVIOUR Rule 1: Escape = Cancel = Close box
        CancelButton = btnClose
        AcceptButton = btnClose
        ActiveControl = btnClose

        pnlBottom.ResumeLayout(False)
        pnlBottom.PerformLayout()
        tblAbout.ResumeLayout(False)
        tblAbout.PerformLayout()
        ResumeLayout(False)
        PerformLayout()
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        UiState.ClampDialogToWorkingArea(Me)
    End Sub

    Private Function AddText(name As String, text As String) As Label
        Dim lbl As New Label With {
            .Name = name,
            .Text = text,
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .UseMnemonic = False
        }
        tblAbout.Controls.Add(lbl)
        Return lbl
    End Function

    Private Function AddLink(name As String, text As String, open As Func(Of String)) As LinkLabel
        Dim link As New LinkLabel With {
            .Name = name,
            .Text = text,
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .UseMnemonic = False
        }
        AddHandler link.LinkClicked,
            Sub(s, e)
                Dim err = open()
                If err IsNot Nothing Then MessageBox.Show(Me, err, Me.Text, MessageBoxButtons.OK, MessageBoxIcon.Warning)
            End Sub
        tblAbout.Controls.Add(link)
        _links.Add(link)
        Return link
    End Function

    Protected Overrides Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        ApplyAboutTheme()
        AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        MyBase.OnFormClosed(e)
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        ApplyAboutTheme()
    End Sub

    ' ThemeService colours a LinkLabel as a label; its link colours are separate properties.
    Private Sub ApplyAboutTheme()
        ThemeService.ApplyTheme(Me)
        Dim p = ThemeService.Palette
        Dim linkColor = If(ThemeService.IsDark, p.StatusInfo, p.Accent)
        For Each link In _links
            link.LinkColor = linkColor
            link.VisitedLinkColor = linkColor
            link.ActiveLinkColor = p.AccentHover
        Next
    End Sub
End Class
