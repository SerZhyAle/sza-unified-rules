Option Explicit On
Option Strict On

Imports System.Linq

' The drop-down menus of the toolbar and of the steer row. A listed command stays a Button object that is on no
' panel: its caption, tooltip, enabled state and Click handler are read from it when the menu opens, so a command is
' defined once and its handler does not know whether it was clicked on a bar or in a menu.
Partial Class MainForm
    Private ReadOnly _toolbarMenus As New List(Of ContextMenuStrip)()
    Private _workspacesMenu As ContextMenuStrip = Nothing
    Private _moreMenu As ContextMenuStrip = Nothing
    Private _miGlobalPaletteHotkey As ToolStripMenuItem = Nothing

    Private Sub InitToolbarMenus()
        BindCommandMenu(btnStartMore, (btnStartOne, ""), (btnStartDrain, ""))
        _moreMenu = BindCommandMenu(btnMore, (btnRegister, "Ctrl+R"), (btnVoiceSettings, ""), (btnDoctor, "Ctrl+D"), (btnGuide, "F1"), (btnAbout, ""))
        _moreMenu.Items.Add(New ToolStripSeparator())
        _miGlobalPaletteHotkey = New ToolStripMenuItem("Global Palette Hotkey (Off)") With {
            .Name = "miGlobalPaletteHotkey",
            .CheckOnClick = False,
            .ToolTipText = "Opt-in system-wide Windows hotkey to summon PQShell and open the Command Palette (off by default)"
        }
        AddHandler _miGlobalPaletteHotkey.Click, Sub() ToggleGlobalPaletteHotkey()
        _moreMenu.Items.Add(_miGlobalPaletteHotkey)
        AddHandler _moreMenu.Opening, Sub() UpdateGlobalHotkeyMenuItem()
        BindCommandMenu(btnQueueMenu, (btnArrange, ""), (btnDryRun, ""), (btnOpenQueue, ""))
        InitWorkspacesMenu()
        UpdateLauncherToolbarTooltip(SelectedRepoKey())
    End Sub

    Friend Sub UpdateLauncherToolbarTooltip(selectedRepoKey As String)
        If btnLauncher Is Nothing Then Return
        Dim cleanKey = If(selectedRepoKey, "").Trim()
        If cleanKey.Length > 0 Then
            SetToolTipIfChanged(btnLauncher, $"Opens the Build & Run Launcher window for '{cleanKey}' (Ctrl+Shift+B)")
        Else
            SetToolTipIfChanged(btnLauncher, "Opens the Build & Run Launcher window for project builds, checks, tests, and presets (Ctrl+Shift+B)")
        End If
    End Sub

    Friend Sub UpdateGlobalHotkeyMenuItem()
        If _miGlobalPaletteHotkey Is Nothing Then Return
        Dim spec = GlobalHotkeyService.NormalizeSpec(_globalPaletteHotkeySpec)
        If _globalPaletteHotkeyEnabled Then
            _miGlobalPaletteHotkey.Text = $"Global Palette Hotkey (On - {spec})"
            _miGlobalPaletteHotkey.Checked = True
            _miGlobalPaletteHotkey.ToolTipText = $"System-wide hotkey '{spec}' is active. Click to turn off and unregister."
        Else
            _miGlobalPaletteHotkey.Text = "Global Palette Hotkey (Off)"
            _miGlobalPaletteHotkey.Checked = False
            _miGlobalPaletteHotkey.ToolTipText = $"Off by default. Click to enable system-wide hotkey '{spec}' (in-app Ctrl+K always works)."
        End If
    End Sub

    Private Sub InitWorkspacesMenu()
        _workspacesMenu = New ContextMenuStrip() With {.ShowImageMargin = True}
        AddHandler _workspacesMenu.Opening, AddressOf PopulateWorkspacesMenu
        AddHandler _workspacesMenu.Closed, Sub() If Not IsDisposed Then BeginInvoke(Sub() FlushDeferredRefreshIfIdle())
        AddHandler btnWorkspaces.Click, Sub() _workspacesMenu.Show(btnWorkspaces, New Point(0, btnWorkspaces.Height))
        _toolbarMenus.Add(_workspacesMenu)
    End Sub

    Private Sub PopulateWorkspacesMenu(sender As Object, e As System.ComponentModel.CancelEventArgs)
        If _workspacesMenu Is Nothing Then Return
        _workspacesMenu.Items.Clear()

        Dim savedPresets = WorkspacePresetStore.GetSavedPresets()
        Dim starters = WorkspacePresetStore.GetStarterPresets()
        Dim lastActive = GetLastActiveWorkspacePreset()
        Dim savedNames As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

        For Each preset In savedPresets
            savedNames.Add(preset.Name)
            Dim presetName = preset.Name
            Dim label = EscapeMenuMnemonic(presetName)
            Dim item As New ToolStripMenuItem(label) With {
                .Checked = String.Equals(presetName, lastActive, StringComparison.OrdinalIgnoreCase),
                .ToolTipText = FormatWorkspaceMenuTip(preset, isStarter:=False)
            }
            AddHandler item.Click, Sub() RestoreWorkspacePreset(presetName)
            _workspacesMenu.Items.Add(item)
        Next

        If savedPresets.Count > 0 Then
            _workspacesMenu.Items.Add(New ToolStripSeparator())
        End If

        For Each starter In starters
            If savedNames.Contains(starter.Name) Then Continue For
            Dim starterName = starter.Name
            Dim label = EscapeMenuMnemonic(starterName)
            Dim item As New ToolStripMenuItem(label) With {
                .Checked = String.Equals(starterName, lastActive, StringComparison.OrdinalIgnoreCase),
                .ToolTipText = FormatWorkspaceMenuTip(starter, isStarter:=True)
            }
            AddHandler item.Click, Sub() RestoreWorkspacePreset(starterName)
            _workspacesMenu.Items.Add(item)
        Next

        _workspacesMenu.Items.Add(New ToolStripSeparator())

        Dim mSave As New ToolStripMenuItem("Save Current Workspace..") With {
            .ToolTipText = "Captures main window, open secondary windows, monitors, layouts, and link states"
        }
        AddHandler mSave.Click, Sub() PromptSaveCurrentWorkspace()

        Dim mRename As New ToolStripMenuItem("Rename Preset..") With {
            .Enabled = (savedPresets.Count > 0),
            .ToolTipText = "Renames a saved workspace preset"
        }
        AddHandler mRename.Click, Sub() PromptRenameWorkspacePreset()

        Dim mDelete As New ToolStripMenuItem("Delete Preset..") With {
            .Enabled = (savedPresets.Count > 0),
            .ToolTipText = "Deletes a saved workspace preset"
        }
        AddHandler mDelete.Click, Sub() PromptDeleteWorkspacePreset()

        _workspacesMenu.Items.AddRange({mSave, mRename, mDelete})
        ThemeService.ApplyMenuTheme(_workspacesMenu, ThemeService.Palette)
    End Sub

    Private Shared Function EscapeMenuMnemonic(text As String) As String
        Return If(text, "").Replace("&", "&&")
    End Function

    Private Shared Function FormatWorkspaceMenuTip(preset As WorkspacePreset, isStarter As Boolean) As String
        Dim count = If(preset.Windows IsNot Nothing, preset.Windows.Count, 0)
        Dim prefix = If(isStarter, "Starter preset - ", "")
        Dim desc = If(String.IsNullOrWhiteSpace(preset.Description), $"{count} secondary window(s)", preset.Description)
        Return $"{prefix}{desc}"
    End Function

    Private Sub PromptSaveCurrentWorkspace()
        Dim defaultName = GetLastActiveWorkspacePreset()
        Using dlg As New Form()
            dlg.SuspendLayout()
            dlg.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
            dlg.AutoScaleMode = AutoScaleMode.Font
            dlg.Text = "Save Current Workspace"
            dlg.Font = New Font("Segoe UI", 9.0F)
            dlg.ClientSize = New Size(420, 170)
            dlg.MinimumSize = New Size(340, 160)
            dlg.FormBorderStyle = FormBorderStyle.Sizable
            dlg.MaximizeBox = True
            dlg.MinimizeBox = True
            dlg.ShowInTaskbar = False
            dlg.StartPosition = FormStartPosition.CenterParent

            Dim tbl As New TableLayoutPanel With {
                .Dock = DockStyle.Fill,
                .Padding = New Padding(12),
                .ColumnCount = 1,
                .RowCount = 4
            }
            tbl.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))

            Dim lblPrompt As New Label With {
                .Text = "Preset name:",
                .AutoSize = True,
                .Margin = New Padding(0, 0, 0, 4)
            }
            Dim txtName As New TextBox With {
                .Dock = DockStyle.Fill,
                .Text = defaultName,
                .PlaceholderText = "e.g. Coding Dual Monitor",
                .AccessibleName = "Workspace preset name"
            }
            Dim lblHint As New Label With {
                .Text = "Saves the main window, all open secondary windows, monitors, layouts, filters, and link states.",
                .AutoSize = True,
                .Dock = DockStyle.Fill,
                .Margin = New Padding(0, 8, 0, 8)
            }

            Dim pnlButtons As New FlowLayoutPanel With {
                .Dock = DockStyle.Fill,
                .FlowDirection = FlowDirection.RightToLeft,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .Margin = Padding.Empty
            }
            Dim btnCancel As New Button With {
                .Text = "Cancel",
                .DialogResult = DialogResult.Cancel,
                .AutoSize = True,
                .MinimumSize = New Size(82, 30)
            }
            Dim btnOk As New Button With {
                .Name = "btnDraft",
                .Text = "Save",
                .AutoSize = True,
                .MinimumSize = New Size(82, 30)
            }
            AddHandler btnOk.Click, Sub()
                                        Dim cleanName = txtName.Text.Trim()
                                        If cleanName.Length = 0 Then
                                            MessageBox.Show(dlg, "Please enter a preset name.", "Save Current Workspace", MessageBoxButtons.OK, MessageBoxIcon.Information)
                                            txtName.Focus()
                                            Return
                                        End If
                                        Dim exists = WorkspacePresetStore.GetSavedPresets().Any(Function(p) String.Equals(p.Name, cleanName, StringComparison.OrdinalIgnoreCase))
                                        If exists Then
                                            Dim answer = MessageBox.Show(dlg, $"A saved preset named '{cleanName}' already exists. Overwrite it?", "Save Current Workspace", MessageBoxButtons.YesNo, MessageBoxIcon.Question)
                                            If answer <> DialogResult.Yes Then Return
                                        End If
                                        dlg.DialogResult = DialogResult.OK
                                        dlg.Close()
                                    End Sub

            pnlButtons.Controls.Add(btnCancel)
            pnlButtons.Controls.Add(btnOk)
            tbl.Controls.Add(lblPrompt, 0, 0)
            tbl.Controls.Add(txtName, 0, 1)
            tbl.Controls.Add(lblHint, 0, 2)
            tbl.Controls.Add(pnlButtons, 0, 3)

            dlg.Controls.Add(tbl)
            dlg.AcceptButton = btnOk
            dlg.CancelButton = btnCancel
            dlg.ResumeLayout(False)
            dlg.PerformLayout()
            UiState.ClampDialogToWorkingArea(dlg)
            ThemeService.ApplyTheme(dlg)

            If dlg.ShowDialog(Me) <> DialogResult.OK Then Return
            Dim targetName = txtName.Text.Trim()
            Dim preset = CaptureCurrentWorkspacePreset(targetName)
            If WorkspacePresetStore.SavePreset(preset) Then
                WorkspacePresetStore.SetLastActivePreset(preset.Name)
                LogConsole($"Saved workspace preset '{preset.Name}' ({preset.Windows.Count} secondary window(s)).")
            Else
                LogConsole($"Could not save workspace preset '{targetName}'.")
            End If
        End Using
    End Sub

    Private Sub PromptRenameWorkspacePreset()
        Dim saved = WorkspacePresetStore.GetSavedPresets()
        If saved.Count = 0 Then Return

        Using dlg As New Form()
            dlg.SuspendLayout()
            dlg.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
            dlg.AutoScaleMode = AutoScaleMode.Font
            dlg.Text = "Rename Workspace Preset"
            dlg.Font = New Font("Segoe UI", 9.0F)
            dlg.ClientSize = New Size(420, 200)
            dlg.MinimumSize = New Size(340, 185)
            dlg.FormBorderStyle = FormBorderStyle.Sizable
            dlg.MaximizeBox = True
            dlg.MinimizeBox = True
            dlg.ShowInTaskbar = False
            dlg.StartPosition = FormStartPosition.CenterParent

            Dim tbl As New TableLayoutPanel With {
                .Dock = DockStyle.Fill,
                .Padding = New Padding(12),
                .ColumnCount = 1,
                .RowCount = 5
            }
            tbl.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))

            Dim lblPick As New Label With {.Text = "Preset to rename:", .AutoSize = True, .Margin = New Padding(0, 0, 0, 4)}
            Dim cmbPreset As New ComboBox With {
                .Dock = DockStyle.Fill,
                .DropDownStyle = ComboBoxStyle.DropDownList,
                .AccessibleName = "Saved workspace preset"
            }
            For Each p In saved
                cmbPreset.Items.Add(p.Name)
            Next
            cmbPreset.SelectedIndex = 0

            Dim lblNew As New Label With {.Text = "New name:", .AutoSize = True, .Margin = New Padding(0, 8, 0, 4)}
            Dim txtNewName As New TextBox With {
                .Dock = DockStyle.Fill,
                .Text = CStr(cmbPreset.SelectedItem),
                .AccessibleName = "New preset name"
            }
            AddHandler cmbPreset.SelectedIndexChanged, Sub()
                                                           If cmbPreset.SelectedItem IsNot Nothing Then
                                                               txtNewName.Text = CStr(cmbPreset.SelectedItem)
                                                           End If
                                                       End Sub

            Dim pnlButtons As New FlowLayoutPanel With {
                .Dock = DockStyle.Fill,
                .FlowDirection = FlowDirection.RightToLeft,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .Margin = Padding.Empty
            }
            Dim btnCancel As New Button With {.Text = "Cancel", .DialogResult = DialogResult.Cancel, .AutoSize = True, .MinimumSize = New Size(82, 30)}
            Dim btnOk As New Button With {.Name = "btnDraft", .Text = "Rename", .AutoSize = True, .MinimumSize = New Size(82, 30)}
            AddHandler btnOk.Click, Sub()
                                        Dim oldName = If(cmbPreset.SelectedItem IsNot Nothing, CStr(cmbPreset.SelectedItem), "").Trim()
                                        Dim newName = txtNewName.Text.Trim()
                                        If oldName.Length = 0 OrElse newName.Length = 0 Then
                                            MessageBox.Show(dlg, "Please enter a new preset name.", "Rename Workspace Preset", MessageBoxButtons.OK, MessageBoxIcon.Information)
                                            txtNewName.Focus()
                                            Return
                                        End If
                                        Dim conflict = saved.Any(Function(p) Not String.Equals(p.Name, oldName, StringComparison.OrdinalIgnoreCase) AndAlso String.Equals(p.Name, newName, StringComparison.OrdinalIgnoreCase))
                                        If conflict Then
                                            MessageBox.Show(dlg, $"Another saved preset is already named '{newName}'.", "Rename Workspace Preset", MessageBoxButtons.OK, MessageBoxIcon.Warning)
                                            txtNewName.Focus()
                                            Return
                                        End If
                                        dlg.DialogResult = DialogResult.OK
                                        dlg.Close()
                                    End Sub

            pnlButtons.Controls.Add(btnCancel)
            pnlButtons.Controls.Add(btnOk)
            tbl.Controls.Add(lblPick, 0, 0)
            tbl.Controls.Add(cmbPreset, 0, 1)
            tbl.Controls.Add(lblNew, 0, 2)
            tbl.Controls.Add(txtNewName, 0, 3)
            tbl.Controls.Add(pnlButtons, 0, 4)

            dlg.Controls.Add(tbl)
            dlg.AcceptButton = btnOk
            dlg.CancelButton = btnCancel
            dlg.ResumeLayout(False)
            dlg.PerformLayout()
            UiState.ClampDialogToWorkingArea(dlg)
            ThemeService.ApplyTheme(dlg)

            If dlg.ShowDialog(Me) <> DialogResult.OK Then Return
            Dim srcName = CStr(cmbPreset.SelectedItem).Trim()
            Dim dstName = txtNewName.Text.Trim()
            If WorkspacePresetStore.RenamePreset(srcName, dstName) Then
                LogConsole($"Renamed workspace preset '{srcName}' to '{dstName}'.")
            Else
                LogConsole($"Could not rename workspace preset '{srcName}' to '{dstName}'.")
            End If
        End Using
    End Sub

    Private Sub PromptDeleteWorkspacePreset()
        Dim saved = WorkspacePresetStore.GetSavedPresets()
        If saved.Count = 0 Then Return

        Using dlg As New Form()
            dlg.SuspendLayout()
            dlg.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
            dlg.AutoScaleMode = AutoScaleMode.Font
            dlg.Text = "Delete Workspace Preset"
            dlg.Font = New Font("Segoe UI", 9.0F)
            dlg.ClientSize = New Size(400, 155)
            dlg.MinimumSize = New Size(320, 145)
            dlg.FormBorderStyle = FormBorderStyle.Sizable
            dlg.MaximizeBox = True
            dlg.MinimizeBox = True
            dlg.ShowInTaskbar = False
            dlg.StartPosition = FormStartPosition.CenterParent

            Dim tbl As New TableLayoutPanel With {
                .Dock = DockStyle.Fill,
                .Padding = New Padding(12),
                .ColumnCount = 1,
                .RowCount = 3
            }
            tbl.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))

            Dim lblPick As New Label With {.Text = "Preset to delete:", .AutoSize = True, .Margin = New Padding(0, 0, 0, 4)}
            Dim cmbPreset As New ComboBox With {
                .Dock = DockStyle.Fill,
                .DropDownStyle = ComboBoxStyle.DropDownList,
                .AccessibleName = "Saved workspace preset to delete"
            }
            For Each p In saved
                cmbPreset.Items.Add(p.Name)
            Next
            cmbPreset.SelectedIndex = 0

            Dim pnlButtons As New FlowLayoutPanel With {
                .Dock = DockStyle.Fill,
                .FlowDirection = FlowDirection.RightToLeft,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .Margin = Padding.Empty
            }
            Dim btnCancel As New Button With {.Text = "Cancel", .DialogResult = DialogResult.Cancel, .AutoSize = True, .MinimumSize = New Size(82, 30)}
            Dim btnDelete As New Button With {.Text = "Delete", .AutoSize = True, .MinimumSize = New Size(82, 30)}
            AddHandler btnDelete.Click, Sub()
                                            If cmbPreset.SelectedItem Is Nothing Then Return
                                            Dim targetName = CStr(cmbPreset.SelectedItem).Trim()
                                            Dim answer = MessageBox.Show(dlg, $"Delete workspace preset '{targetName}'?", "Delete Workspace Preset", MessageBoxButtons.YesNo, MessageBoxIcon.Warning)
                                            If answer <> DialogResult.Yes Then Return
                                            dlg.DialogResult = DialogResult.OK
                                            dlg.Close()
                                        End Sub

            pnlButtons.Controls.Add(btnCancel)
            pnlButtons.Controls.Add(btnDelete)
            tbl.Controls.Add(lblPick, 0, 0)
            tbl.Controls.Add(cmbPreset, 0, 1)
            tbl.Controls.Add(pnlButtons, 0, 2)

            dlg.Controls.Add(tbl)
            dlg.AcceptButton = btnDelete
            dlg.CancelButton = btnCancel
            dlg.ResumeLayout(False)
            dlg.PerformLayout()
            UiState.ClampDialogToWorkingArea(dlg)
            ThemeService.ApplyTheme(dlg)

            If dlg.ShowDialog(Me) <> DialogResult.OK Then Return
            Dim deletedName = CStr(cmbPreset.SelectedItem).Trim()
            If WorkspacePresetStore.DeletePreset(deletedName) Then
                LogConsole($"Deleted workspace preset '{deletedName}'.")
            Else
                LogConsole($"Could not delete workspace preset '{deletedName}'.")
            End If
        End Using
    End Sub

    Private Function BindCommandMenu(opener As Button, ParamArray commands As (Command As Button, Keys As String)()) As ContextMenuStrip
        Dim menu As New ContextMenuStrip() With {.ShowImageMargin = True}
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
                                         Dim cmdButton = TryCast(item.Tag, Button)
                                         If cmdButton IsNot Nothing Then
                                             item.Enabled = cmdButton.Enabled
                                         End If
                                     Next
                                 End Sub
        AddHandler menu.Closed, Sub() If Not IsDisposed Then BeginInvoke(Sub() FlushDeferredRefreshIfIdle())
        AddHandler opener.Click, Sub() menu.Show(opener, New Point(0, opener.Height))
        _toolbarMenus.Add(menu)
        Return menu
    End Function

    Private Sub ApplyToolbarMenuTheme()
        For Each menu In _toolbarMenus
            ThemeService.ApplyMenuTheme(menu, ThemeService.Palette)
        Next
    End Sub

    Private Sub DisposeToolbarMenus()
        For Each menu In _toolbarMenus
            menu?.Dispose()
        Next
        _toolbarMenus.Clear()
        _workspacesMenu = Nothing
        _moreMenu = Nothing
        _miGlobalPaletteHotkey = Nothing
    End Sub

    ' A text box keeps its own height: centre it on the buttons of its row.
    Private Sub AlignSteerInput()
        Dim top = btnPin.Margin.Top + Math.Max(0, (btnPin.Height - txtSteer.Height) \ 2)
        txtSteer.Margin = New Padding(txtSteer.Margin.Left, top, txtSteer.Margin.Right, txtSteer.Margin.Bottom)
    End Sub
End Class
