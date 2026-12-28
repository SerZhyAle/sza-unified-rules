Option Explicit On
Option Strict On

Imports System.Globalization

''' <summary>
''' Snapshot of the main PQShell window geometry, monitor, splitters, console pane, and active left tab.
''' </summary>
Public Class WorkspaceMainWindowState
    Public Property MonitorDeviceName As String = ""
    Public Property X As Integer?
    Public Property Y As Integer?
    Public Property Width As Integer?
    Public Property Height As Integer?
    Public Property Maximized As Boolean = False
    Public Property SavedDpi As Integer?
    Public Property MainSplitterDistance As Integer?
    Public Property MonitorSplitterDistance As Integer?
    Public Property ConsoleHeight As Integer?
    Public Property ConsoleCollapsed As Boolean?
    Public Property ActiveLeftTab As String = ""
End Class

''' <summary>
''' Snapshot of one secondary managed PQShell window within a saved workspace preset.
''' </summary>
Public Class WorkspaceWindowEntry
    Public Property WindowKind As String = ""
    Public Property InstanceKey As String = ""
    Public Property MonitorDeviceName As String = ""
    Public Property X As Integer?
    Public Property Y As Integer?
    Public Property Width As Integer?
    Public Property Height As Integer?
    Public Property Maximized As Boolean = False
    Public Property SavedDpi As Integer?
    Public Property IsLinked As Boolean = False
    Public Property LayoutSnapshot As WindowLayoutData = Nothing

    Public Function ToWindowLayoutData() As WindowLayoutData
        Dim baseLayout As WindowLayoutData = If(LayoutSnapshot IsNot Nothing, WindowLayoutStore.CloneLayout(LayoutSnapshot), New WindowLayoutData())
        Dim merged = WindowLayoutStore.NormalizeLayout(baseLayout, WindowKind, InstanceKey)
        If Not String.IsNullOrWhiteSpace(MonitorDeviceName) Then merged.MonitorDeviceName = MonitorDeviceName.Trim()
        If X.HasValue Then merged.X = X
        If Y.HasValue Then merged.Y = Y
        If Width.HasValue Then merged.Width = Width
        If Height.HasValue Then merged.Height = Height
        merged.Maximized = Maximized
        If SavedDpi.HasValue Then merged.SavedDpi = SavedDpi
        merged.IsLinked = IsLinked
        Return merged
    End Function

    Public Shared Function FromWindowLayoutData(layout As WindowLayoutData) As WorkspaceWindowEntry
        If layout Is Nothing Then Return Nothing
        Dim normalized = WindowLayoutStore.NormalizeLayout(layout)
        Return New WorkspaceWindowEntry With {
            .WindowKind = normalized.WindowKind,
            .InstanceKey = normalized.InstanceKey,
            .MonitorDeviceName = normalized.MonitorDeviceName,
            .X = normalized.X,
            .Y = normalized.Y,
            .Width = normalized.Width,
            .Height = normalized.Height,
            .Maximized = normalized.Maximized,
            .SavedDpi = normalized.SavedDpi,
            .IsLinked = normalized.IsLinked,
            .LayoutSnapshot = normalized
        }
    End Function
End Class

''' <summary>
''' Named multi-monitor workspace preset storing main and secondary PQShell window state.
''' </summary>
Public Class WorkspacePreset
    Public Property Name As String = ""
    Public Property Description As String = ""
    Public Property IsBuiltIn As Boolean = False
    Public Property UpdatedAtUtc As String = ""
    Public Property MainWindow As WorkspaceMainWindowState = Nothing
    Public Property Windows As New List(Of WorkspaceWindowEntry)()
End Class

''' <summary>
''' Root JSON document for workspaces.json stored under PortfolioRoot.
''' </summary>
Public Class WorkspacePresetCatalog
    Public Property SchemaVersion As Integer = 1
    Public Property LastActivePreset As String = ""
    Public Property Presets As New List(Of WorkspacePreset)()
End Class

''' <summary>
''' Summary returned after restoring a workspace preset across managed PQShell windows.
''' </summary>
Public Class WorkspaceRestoreResult
    Public Property PresetName As String = ""
    Public Property Found As Boolean = False
    Public Property OpenedCount As Integer = 0
    Public Property FocusedCount As Integer = 0
    Public Property ClosedCount As Integer = 0
    Public Property SkippedWindows As New List(Of String)()
    Public Property FailedWindows As New List(Of String)()
End Class

''' <summary>
''' Thread-safe JSON store for named multi-monitor PQShell workspace presets (workspaces.json).
''' Includes built-in starter presets that safely skip window kinds not yet registered.
''' </summary>
Public Class WorkspacePresetStore
    Public Const FileName As String = "workspaces.json"
    Public Const CurrentSchemaVersion As Integer = 1
    Public Const StarterMorningTriage As String = "Morning Triage"
    Public Const StarterActiveCoding As String = "Active Coding"
    Public Const StarterNightWatch As String = "Night Watch"

    Private Shared ReadOnly StoreLock As New Object()

    Public Shared Function GetStorePath(Optional portfolioRoot As String = Nothing) As String
        Dim root = If(String.IsNullOrWhiteSpace(portfolioRoot), PortfolioState.PortfolioRoot, portfolioRoot)
        Return Path.Combine(root, FileName)
    End Function

    Public Shared Function GetStarterPresets() As List(Of WorkspacePreset)
        Dim list As New List(Of WorkspacePreset) From {
            New WorkspacePreset With {
                .Name = StarterMorningTriage,
                .Description = "Open problems, Doctor diagnostics, Releases, and Inbox & Approvals (when registered).",
                .IsBuiltIn = True,
                .Windows = New List(Of WorkspaceWindowEntry) From {
                    New WorkspaceWindowEntry With {.WindowKind = WindowManager.KindOpenProblems, .IsLinked = False},
                    New WorkspaceWindowEntry With {.WindowKind = WindowManager.KindDoctor, .IsLinked = False},
                    New WorkspaceWindowEntry With {.WindowKind = WindowManager.KindPanelReleases, .IsLinked = False},
                    New WorkspaceWindowEntry With {.WindowKind = "inbox-approvals", .IsLinked = False}
                }
            },
            New WorkspacePreset With {
                .Name = StarterActiveCoding,
                .Description = "Linked Queue and Recent Passes panels plus Session Deck (when registered).",
                .IsBuiltIn = True,
                .Windows = New List(Of WorkspaceWindowEntry) From {
                    New WorkspaceWindowEntry With {.WindowKind = WindowManager.KindPanelQueue, .IsLinked = True},
                    New WorkspaceWindowEntry With {.WindowKind = WindowManager.KindPanelPasses, .IsLinked = True},
                    New WorkspaceWindowEntry With {.WindowKind = "session-deck", .IsLinked = False}
                }
            },
            New WorkspacePreset With {
                .Name = StarterNightWatch,
                .Description = "Active Workers, Recent Passes, Provider Limits, and Telemetry (when registered).",
                .IsBuiltIn = True,
                .Windows = New List(Of WorkspaceWindowEntry) From {
                    New WorkspaceWindowEntry With {.WindowKind = WindowManager.KindPanelWorkers, .IsLinked = False},
                    New WorkspaceWindowEntry With {.WindowKind = WindowManager.KindPanelPasses, .IsLinked = False},
                    New WorkspaceWindowEntry With {.WindowKind = WindowManager.KindProviderLimits, .IsLinked = False},
                    New WorkspaceWindowEntry With {.WindowKind = "telemetry", .IsLinked = False}
                }
            }
        }

        Dim cloned As New List(Of WorkspacePreset)(list.Count)
        For Each p In list
            cloned.Add(ClonePreset(p))
        Next
        Return cloned
    End Function

    Public Shared Function NormalizeMainWindowState(source As WorkspaceMainWindowState) As WorkspaceMainWindowState
        If source Is Nothing Then Return Nothing
        Return New WorkspaceMainWindowState With {
            .MonitorDeviceName = If(source.MonitorDeviceName, "").Trim(),
            .X = source.X,
            .Y = source.Y,
            .Width = source.Width,
            .Height = source.Height,
            .Maximized = source.Maximized,
            .SavedDpi = source.SavedDpi,
            .MainSplitterDistance = source.MainSplitterDistance,
            .MonitorSplitterDistance = source.MonitorSplitterDistance,
            .ConsoleHeight = source.ConsoleHeight,
            .ConsoleCollapsed = source.ConsoleCollapsed,
            .ActiveLeftTab = If(source.ActiveLeftTab, "").Trim()
        }
    End Function

    Public Shared Function NormalizeWindowEntry(source As WorkspaceWindowEntry) As WorkspaceWindowEntry
        If source Is Nothing Then Return Nothing
        Dim kind = If(source.WindowKind, "").Trim()
        If kind.Length = 0 Then Return Nothing
        Dim inst = If(source.InstanceKey, "").Trim()

        Dim snapshot As WindowLayoutData = Nothing
        If source.LayoutSnapshot IsNot Nothing Then
            snapshot = WindowLayoutStore.NormalizeLayout(source.LayoutSnapshot, kind, inst)
        End If

        Return New WorkspaceWindowEntry With {
            .WindowKind = kind,
            .InstanceKey = inst,
            .MonitorDeviceName = If(source.MonitorDeviceName, "").Trim(),
            .X = source.X,
            .Y = source.Y,
            .Width = source.Width,
            .Height = source.Height,
            .Maximized = source.Maximized,
            .SavedDpi = source.SavedDpi,
            .IsLinked = source.IsLinked,
            .LayoutSnapshot = snapshot
        }
    End Function

    Public Shared Function NormalizePreset(source As WorkspacePreset) As WorkspacePreset
        If source Is Nothing Then Return Nothing
        Dim name = If(source.Name, "").Trim()
        If name.Length = 0 Then Return Nothing

        Dim deduped As New List(Of WorkspaceWindowEntry)()
        Dim indexByKey As New Dictionary(Of String, Integer)(StringComparer.OrdinalIgnoreCase)

        If source.Windows IsNot Nothing Then
            For Each rawEntry In source.Windows
                Dim normalized = NormalizeWindowEntry(rawEntry)
                If normalized Is Nothing Then Continue For
                Dim key = WindowManager.BuildKey(normalized.WindowKind, normalized.InstanceKey)
                If key.Length = 0 Then Continue For
                Dim existingIdx As Integer = -1
                If indexByKey.TryGetValue(key, existingIdx) Then
                    deduped(existingIdx) = normalized
                Else
                    indexByKey(key) = deduped.Count
                    deduped.Add(normalized)
                End If
            Next
        End If

        Return New WorkspacePreset With {
            .Name = name,
            .Description = If(source.Description, "").Trim(),
            .IsBuiltIn = source.IsBuiltIn,
            .UpdatedAtUtc = If(source.UpdatedAtUtc, "").Trim(),
            .MainWindow = NormalizeMainWindowState(source.MainWindow),
            .Windows = deduped
        }
    End Function

    Public Shared Function ClonePreset(source As WorkspacePreset) As WorkspacePreset
        Return NormalizePreset(source)
    End Function

    Public Shared Function LoadCatalog(Optional portfolioRoot As String = Nothing) As WorkspacePresetCatalog
        SyncLock StoreLock
            Return LoadCatalogCore(GetStorePath(portfolioRoot))
        End SyncLock
    End Function

    Public Shared Sub SaveCatalog(catalog As WorkspacePresetCatalog, Optional portfolioRoot As String = Nothing)
        SyncLock StoreLock
            SaveCatalogCore(GetStorePath(portfolioRoot), catalog)
        End SyncLock
    End Sub

    Public Shared Function GetSavedPresets(Optional portfolioRoot As String = Nothing) As List(Of WorkspacePreset)
        Dim catalog = LoadCatalog(portfolioRoot)
        Dim result As New List(Of WorkspacePreset)(catalog.Presets.Count)
        For Each p In catalog.Presets
            Dim cloned = ClonePreset(p)
            If cloned IsNot Nothing Then result.Add(cloned)
        Next
        Return result
    End Function

    Public Shared Function GetAllPresets(Optional portfolioRoot As String = Nothing) As List(Of WorkspacePreset)
        Dim saved = GetSavedPresets(portfolioRoot)
        Dim seen As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim result As New List(Of WorkspacePreset)(saved.Count + 3)

        For Each p In saved
            If seen.Add(p.Name) Then result.Add(p)
        Next

        For Each starter In GetStarterPresets()
            If seen.Add(starter.Name) Then result.Add(starter)
        Next

        Return result
    End Function

    Public Shared Function GetPreset(name As String, Optional portfolioRoot As String = Nothing) As WorkspacePreset
        Dim target = If(name, "").Trim()
        If target.Length = 0 Then Return Nothing

        For Each saved In GetSavedPresets(portfolioRoot)
            If String.Equals(saved.Name, target, StringComparison.OrdinalIgnoreCase) Then
                Return saved
            End If
        Next

        For Each starter In GetStarterPresets()
            If String.Equals(starter.Name, target, StringComparison.OrdinalIgnoreCase) Then
                Return starter
            End If
        Next

        Return Nothing
    End Function

    Public Shared Function SavePreset(preset As WorkspacePreset, Optional portfolioRoot As String = Nothing) As Boolean
        Dim normalized = NormalizePreset(preset)
        If normalized Is Nothing Then Return False
        normalized.IsBuiltIn = False
        normalized.UpdatedAtUtc = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture)

        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim catalog = LoadCatalogCore(filePath)
            Dim existingIdx = catalog.Presets.FindIndex(Function(p) String.Equals(p.Name, normalized.Name, StringComparison.OrdinalIgnoreCase))
            If existingIdx >= 0 Then
                catalog.Presets(existingIdx) = normalized
            Else
                catalog.Presets.Add(normalized)
            End If
            SaveCatalogCore(filePath, catalog)
            Return True
        End SyncLock
    End Function

    Public Shared Function RenamePreset(oldName As String, newName As String, Optional portfolioRoot As String = Nothing) As Boolean
        Dim oldKey = If(oldName, "").Trim()
        Dim newKey = If(newName, "").Trim()
        If oldKey.Length = 0 OrElse newKey.Length = 0 Then Return False

        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim catalog = LoadCatalogCore(filePath)
            Dim idx = catalog.Presets.FindIndex(Function(p) String.Equals(p.Name, oldKey, StringComparison.OrdinalIgnoreCase))
            If idx < 0 Then Return False

            Dim conflictIdx = catalog.Presets.FindIndex(Function(p) String.Equals(p.Name, newKey, StringComparison.OrdinalIgnoreCase))
            If conflictIdx >= 0 AndAlso conflictIdx <> idx Then Return False

            Dim target = catalog.Presets(idx)
            target.Name = newKey
            target.IsBuiltIn = False
            target.UpdatedAtUtc = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture)

            If String.Equals(catalog.LastActivePreset, oldKey, StringComparison.OrdinalIgnoreCase) Then
                catalog.LastActivePreset = newKey
            End If

            SaveCatalogCore(filePath, catalog)
            Return True
        End SyncLock
    End Function

    Public Shared Function DeletePreset(name As String, Optional portfolioRoot As String = Nothing) As Boolean
        Dim target = If(name, "").Trim()
        If target.Length = 0 Then Return False

        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim catalog = LoadCatalogCore(filePath)
            Dim removed = catalog.Presets.RemoveAll(Function(p) String.Equals(p.Name, target, StringComparison.OrdinalIgnoreCase))
            If removed <= 0 Then Return False

            If String.Equals(catalog.LastActivePreset, target, StringComparison.OrdinalIgnoreCase) Then
                catalog.LastActivePreset = ""
            End If

            SaveCatalogCore(filePath, catalog)
            Return True
        End SyncLock
    End Function

    Public Shared Sub SetLastActivePreset(name As String, Optional portfolioRoot As String = Nothing)
        Dim clean = If(name, "").Trim()
        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim catalog = LoadCatalogCore(filePath)
            catalog.LastActivePreset = clean
            SaveCatalogCore(filePath, catalog)
        End SyncLock
    End Sub

    Public Shared Function CaptureMainWindowState(
        mainForm As Form,
        mainSplitterDistance As Integer?,
        monitorSplitterDistance As Integer?,
        consoleHeight As Integer?,
        consoleCollapsed As Boolean?,
        activeLeftTab As String
    ) As WorkspaceMainWindowState
        Dim state As New WorkspaceMainWindowState With {
            .MainSplitterDistance = mainSplitterDistance,
            .MonitorSplitterDistance = monitorSplitterDistance,
            .ConsoleHeight = consoleHeight,
            .ConsoleCollapsed = consoleCollapsed,
            .ActiveLeftTab = If(activeLeftTab, "").Trim()
        }

        If mainForm IsNot Nothing AndAlso Not mainForm.IsDisposed Then
            Dim normalBounds As Rectangle = If(mainForm.WindowState = FormWindowState.Normal, mainForm.Bounds, mainForm.RestoreBounds)
            If normalBounds.Width <= 0 OrElse normalBounds.Height <= 0 Then
                normalBounds = mainForm.Bounds
            End If

            state.X = normalBounds.X
            state.Y = normalBounds.Y
            state.Width = normalBounds.Width
            state.Height = normalBounds.Height
            state.Maximized = (mainForm.WindowState = FormWindowState.Maximized)
            state.SavedDpi = mainForm.DeviceDpi

            Dim scr As Screen = Screen.FromRectangle(normalBounds)
            If scr Is Nothing Then scr = Screen.FromControl(mainForm)
            state.MonitorDeviceName = If(scr IsNot Nothing AndAlso scr.DeviceName IsNot Nothing, scr.DeviceName, "")
        End If

        Return state
    End Function

    Public Shared Function CaptureSecondaryWindowEntry(info As ManagedWindowInfo) As WorkspaceWindowEntry
        If info Is Nothing OrElse info.Form Is Nothing OrElse info.Form.IsDisposed Then Return Nothing
        Dim layout = WindowManager.CaptureWindowLayoutSnapshot(info.Form, info.WindowKind, info.InstanceKey)
        If layout Is Nothing Then Return Nothing
        Return WorkspaceWindowEntry.FromWindowLayoutData(layout)
    End Function

    Public Shared Function CaptureCurrentWorkspace(
        name As String,
        mainState As WorkspaceMainWindowState,
        openWindows As IEnumerable(Of ManagedWindowInfo),
        Optional description As String = ""
    ) As WorkspacePreset
        Dim cleanName = If(name, "").Trim()
        Dim preset As New WorkspacePreset With {
            .Name = cleanName,
            .Description = If(description, "").Trim(),
            .IsBuiltIn = False,
            .UpdatedAtUtc = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture),
            .MainWindow = NormalizeMainWindowState(mainState),
            .Windows = New List(Of WorkspaceWindowEntry)()
        }

        If openWindows IsNot Nothing Then
            For Each info In openWindows
                Dim entry = CaptureSecondaryWindowEntry(info)
                If entry IsNot Nothing Then preset.Windows.Add(entry)
            Next
        End If

        Return NormalizePreset(preset)
    End Function

    Private Shared Function LoadCatalogCore(filePath As String) As WorkspacePresetCatalog
        Dim result As New WorkspacePresetCatalog With {
            .SchemaVersion = CurrentSchemaVersion,
            .LastActivePreset = "",
            .Presets = New List(Of WorkspacePreset)()
        }

        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then
            Return result
        End If

        Try
            Dim json = FileDoCli.ReadAllText(filePath)
            Dim parsed = JsonSerializer.Deserialize(Of WorkspacePresetCatalog)(json)
            If parsed IsNot Nothing Then
                result.SchemaVersion = If(parsed.SchemaVersion > 0, parsed.SchemaVersion, CurrentSchemaVersion)
                result.LastActivePreset = If(parsed.LastActivePreset, "").Trim()
                If parsed.Presets IsNot Nothing Then
                    Dim seen As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
                    For Each p In parsed.Presets
                        Dim normalized = NormalizePreset(p)
                        If normalized Is Nothing Then Continue For
                        If seen.Add(normalized.Name) Then
                            result.Presets.Add(normalized)
                        End If
                    Next
                End If
            End If
        Catch
        End Try

        Return result
    End Function

    Private Shared Sub SaveCatalogCore(filePath As String, catalog As WorkspacePresetCatalog)
        If String.IsNullOrWhiteSpace(filePath) OrElse catalog Is Nothing Then Return

        Try
            Dim dir = Path.GetDirectoryName(filePath)
            If Not String.IsNullOrEmpty(dir) AndAlso Not Directory.Exists(dir) Then
                FileDoCli.CreateDirectory(dir, permanent:=True)
            End If

            Dim toWrite As New WorkspacePresetCatalog With {
                .SchemaVersion = CurrentSchemaVersion,
                .LastActivePreset = If(catalog.LastActivePreset, "").Trim(),
                .Presets = New List(Of WorkspacePreset)()
            }

            If catalog.Presets IsNot Nothing Then
                Dim seen As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
                For Each p In catalog.Presets
                    Dim normalized = NormalizePreset(p)
                    If normalized Is Nothing Then Continue For
                    If seen.Add(normalized.Name) Then
                        toWrite.Presets.Add(normalized)
                    End If
                Next
            End If

            Dim options As New JsonSerializerOptions With {.WriteIndented = True}
            Dim json = JsonSerializer.Serialize(toWrite, options)
            FileDoCli.WriteAllText(filePath, json, replace:=True)
        Catch ex As Exception
            Diagnostics.Trace.TraceWarning("WorkspacePresetStore.SaveCatalog failed: " & ex.Message)
        End Try
    End Sub
End Class
