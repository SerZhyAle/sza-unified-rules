Option Explicit On
Option Strict On

' The drop-down menus of the toolbar and of the steer row. A listed command stays a Button object that is on no
' panel: its caption, tooltip, enabled state and Click handler are read from it when the menu opens, so a command is
' defined once and its handler does not know whether it was clicked on a bar or in a menu.
Partial Class MainForm
    Private ReadOnly _toolbarMenus As New List(Of ContextMenuStrip)()

    Private Sub InitToolbarMenus()
        BindCommandMenu(btnStartMore, (btnStartOne, ""), (btnStartDrain, ""))
        BindCommandMenu(btnMore, (btnRegister, "Ctrl+R"), (btnDoctor, "Ctrl+D"), (btnGuide, "F1"), (btnAbout, ""))
        BindCommandMenu(btnQueueMenu, (btnArrange, ""), (btnDryRun, ""), (btnOpenQueue, ""))
    End Sub

    Private Sub BindCommandMenu(opener As Button, ParamArray commands As (Command As Button, Keys As String)())
        Dim menu As New ContextMenuStrip() With {.ShowImageMargin = False}
        For Each entry In commands
            Dim command = entry.Command
            Dim item As New ToolStripMenuItem(command.Text) With {
                .Tag = command,
                .ShortcutKeyDisplayString = entry.Keys,
                .ToolTipText = tipMain.GetToolTip(command),
                .AccessibleName = command.AccessibleName
            }
            AddHandler item.Click, Sub() InvokeOnClick(command, EventArgs.Empty)
            menu.Items.Add(item)
        Next
        AddHandler menu.Opening, Sub()
                                     For Each item In menu.Items.OfType(Of ToolStripMenuItem)()
                                         item.Enabled = DirectCast(item.Tag, Button).Enabled
                                     Next
                                 End Sub
        AddHandler opener.Click, Sub() menu.Show(opener, New Point(0, opener.Height))
        _toolbarMenus.Add(menu)
    End Sub

    Private Sub ApplyToolbarMenuTheme()
        For Each menu In _toolbarMenus
            ThemeService.ApplyMenuTheme(menu, ThemeService.Palette)
        Next
    End Sub

    ' A text box keeps its own height: centre it on the buttons of its row.
    Private Sub AlignSteerInput()
        Dim top = btnPin.Margin.Top + Math.Max(0, (btnPin.Height - txtSteer.Height) \ 2)
        txtSteer.Margin = New Padding(txtSteer.Margin.Left, top, txtSteer.Margin.Right, txtSteer.Margin.Bottom)
    End Sub
End Class
