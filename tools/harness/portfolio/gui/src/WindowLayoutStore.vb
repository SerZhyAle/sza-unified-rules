Option Explicit On
Option Strict On

Imports System.Globalization

''' <summary>
''' Persistent per-window layout record stored in window-layouts.json.
''' Supports singleton windows (empty InstanceKey) and per-instance keys such as project:&lt;key&gt;.
''' </summary>
Public Class WindowLayoutData
    Public Property WindowKind As String = ""
    Public Property InstanceKey As String = ""
    Public Property MonitorDeviceName As String = ""
    Public Property X As Integer?
    Public Property Y As Integer?
    Public Property Width As Integer?
    Public Property Height As Integer?
    Public Property Maximized As Boolean = False
    Public Property SavedDpi As Integer?
    Public Property SplitterDistances As New Dictionary(Of String, Integer)(StringComparer.Ordinal)
    Public Property GridColumnWidths As New Dictionary(Of String, Dictionary(Of String, Integer))(StringComparer.Ordinal)
    Public Property SortColumn As String = ""
    Public Property SortDirection As String = ""
    Public Property ActiveFilters As New Dictionary(Of String, String)(StringComparer.Ordinal)
    Public Property IsLinked As Boolean = False
    Public Property UpdatedAtUtc As String = ""
End Class

''' <summary>
''' Root JSON document for window-layouts.json.
''' </summary>
Public Class WindowLayoutCatalog
    Public Property SchemaVersion As Integer = 1
    Public Property Windows As New Dictionary(Of String, WindowLayoutData)(StringComparer.OrdinalIgnoreCase)
End Class

''' <summary>
''' Thread-safe JSON store for persistent per-window PQShell layouts under PortfolioRoot.
''' </summary>
Public Class WindowLayoutStore
    Public Const FileName As String = "window-layouts.json"
    Public Const CurrentSchemaVersion As Integer = 1
    Private Shared ReadOnly StoreLock As New Object()

    Public Shared Function BuildKey(windowKind As String, Optional instanceKey As String = "") As String
        Dim kind = If(windowKind, "").Trim()
        If kind.Length = 0 Then Return ""
        Dim inst = If(instanceKey, "").Trim()
        If inst.Length = 0 Then Return kind
        Return kind & "|" & inst
    End Function

    Public Shared Function GetStorePath(Optional portfolioRoot As String = Nothing) As String
        Dim root = If(String.IsNullOrWhiteSpace(portfolioRoot), PortfolioState.PortfolioRoot, portfolioRoot)
        Return Path.Combine(root, FileName)
    End Function

    Public Shared Function NormalizeLayout(layout As WindowLayoutData, Optional windowKind As String = Nothing, Optional instanceKey As String = Nothing) As WindowLayoutData
        Dim source = If(layout, New WindowLayoutData())
        Dim normalized As New WindowLayoutData With {
            .WindowKind = If(windowKind IsNot Nothing, windowKind, If(source.WindowKind, "")).Trim(),
            .InstanceKey = If(instanceKey IsNot Nothing, instanceKey, If(source.InstanceKey, "")).Trim(),
            .MonitorDeviceName = If(source.MonitorDeviceName, "").Trim(),
            .X = source.X,
            .Y = source.Y,
            .Width = source.Width,
            .Height = source.Height,
            .Maximized = source.Maximized,
            .SavedDpi = source.SavedDpi,
            .SortColumn = If(source.SortColumn, "").Trim(),
            .SortDirection = NormalizeSortDirection(source.SortDirection),
            .IsLinked = source.IsLinked,
            .UpdatedAtUtc = If(source.UpdatedAtUtc, "").Trim(),
            .SplitterDistances = New Dictionary(Of String, Integer)(StringComparer.Ordinal),
            .GridColumnWidths = New Dictionary(Of String, Dictionary(Of String, Integer))(StringComparer.Ordinal),
            .ActiveFilters = New Dictionary(Of String, String)(StringComparer.Ordinal)
        }

        If source.SplitterDistances IsNot Nothing Then
            For Each kv As KeyValuePair(Of String, Integer) In source.SplitterDistances
                If Not String.IsNullOrWhiteSpace(kv.Key) AndAlso kv.Value > 0 Then
                    normalized.SplitterDistances(kv.Key.Trim()) = kv.Value
                End If
            Next
        End If

        If source.GridColumnWidths IsNot Nothing Then
            For Each kv As KeyValuePair(Of String, Dictionary(Of String, Integer)) In source.GridColumnWidths
                If String.IsNullOrWhiteSpace(kv.Key) OrElse kv.Value Is Nothing Then Continue For
                Dim cols As New Dictionary(Of String, Integer)(StringComparer.Ordinal)
                For Each colKv As KeyValuePair(Of String, Integer) In kv.Value
                    If Not String.IsNullOrWhiteSpace(colKv.Key) AndAlso colKv.Value > 0 Then
                        cols(colKv.Key.Trim()) = colKv.Value
                    End If
                Next
                If cols.Count > 0 Then
                    normalized.GridColumnWidths(kv.Key.Trim()) = cols
                End If
            Next
        End If

        If source.ActiveFilters IsNot Nothing Then
            For Each kv As KeyValuePair(Of String, String) In source.ActiveFilters
                If Not String.IsNullOrWhiteSpace(kv.Key) Then
                    normalized.ActiveFilters(kv.Key.Trim()) = If(kv.Value, "")
                End If
            Next
        End If

        Return normalized
    End Function

    Public Shared Function CloneLayout(source As WindowLayoutData) As WindowLayoutData
        Return NormalizeLayout(source)
    End Function

    Public Shared Function LoadCatalog(Optional portfolioRoot As String = Nothing) As WindowLayoutCatalog
        SyncLock StoreLock
            Return LoadCatalogCore(GetStorePath(portfolioRoot))
        End SyncLock
    End Function

    Public Shared Sub SaveCatalog(catalog As WindowLayoutCatalog, Optional portfolioRoot As String = Nothing)
        SyncLock StoreLock
            SaveCatalogCore(GetStorePath(portfolioRoot), catalog)
        End SyncLock
    End Sub

    Public Shared Function LoadLayout(windowKind As String, Optional instanceKey As String = "", Optional portfolioRoot As String = Nothing) As WindowLayoutData
        Dim key = BuildKey(windowKind, instanceKey)
        If key.Length = 0 Then Return Nothing

        SyncLock StoreLock
            Dim catalog = LoadCatalogCore(GetStorePath(portfolioRoot))
            Dim existing As WindowLayoutData = Nothing
            If catalog.Windows.TryGetValue(key, existing) AndAlso existing IsNot Nothing Then
                Return CloneLayout(existing)
            End If
        End SyncLock

        Return Nothing
    End Function

    Public Shared Function LoadOrDefault(windowKind As String, Optional instanceKey As String = "", Optional portfolioRoot As String = Nothing) As WindowLayoutData
        Dim existing = LoadLayout(windowKind, instanceKey, portfolioRoot)
        If existing IsNot Nothing Then Return existing
        Return NormalizeLayout(Nothing, windowKind, instanceKey)
    End Function

    Public Shared Sub SaveLayout(windowKind As String, layout As WindowLayoutData, Optional instanceKey As String = "", Optional portfolioRoot As String = Nothing)
        Dim key = BuildKey(windowKind, instanceKey)
        If key.Length = 0 OrElse layout Is Nothing Then Return

        Dim normalized = NormalizeLayout(layout, windowKind, instanceKey)
        normalized.UpdatedAtUtc = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture)

        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim catalog = LoadCatalogCore(filePath)
            catalog.Windows(key) = normalized
            SaveCatalogCore(filePath, catalog)
        End SyncLock
    End Sub

    Public Shared Function RemoveLayout(windowKind As String, Optional instanceKey As String = "", Optional portfolioRoot As String = Nothing) As Boolean
        Dim key = BuildKey(windowKind, instanceKey)
        If key.Length = 0 Then Return False

        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim catalog = LoadCatalogCore(filePath)
            If Not catalog.Windows.Remove(key) Then Return False
            SaveCatalogCore(filePath, catalog)
            Return True
        End SyncLock
    End Function

    Public Shared Function CaptureFromForm(targetForm As Form, windowKind As String, Optional instanceKey As String = "", Optional existing As WindowLayoutData = Nothing) As WindowLayoutData
        Dim captured = If(existing IsNot Nothing, CloneLayout(existing), New WindowLayoutData())
        captured.WindowKind = If(windowKind, "").Trim()
        captured.InstanceKey = If(instanceKey, "").Trim()

        If targetForm Is Nothing Then Return captured

        Dim normalBounds As Rectangle = If(targetForm.WindowState = FormWindowState.Normal, targetForm.Bounds, targetForm.RestoreBounds)
        If normalBounds.Width <= 0 OrElse normalBounds.Height <= 0 Then
            normalBounds = targetForm.Bounds
        End If

        captured.X = normalBounds.X
        captured.Y = normalBounds.Y
        captured.Width = normalBounds.Width
        captured.Height = normalBounds.Height
        captured.Maximized = (targetForm.WindowState = FormWindowState.Maximized)
        captured.SavedDpi = targetForm.DeviceDpi

        Dim scr As Screen = Screen.FromRectangle(normalBounds)
        If scr Is Nothing Then scr = Screen.FromControl(targetForm)
        captured.MonitorDeviceName = If(scr IsNot Nothing AndAlso scr.DeviceName IsNot Nothing, scr.DeviceName, "")

        Return captured
    End Function

    Public Shared Sub CaptureGridColumns(layout As WindowLayoutData, grid As DataGridView, Optional gridKey As String = Nothing)
        If layout Is Nothing OrElse grid Is Nothing Then Return
        Dim key = ResolveControlKey(gridKey, grid.Name, "default")
        If layout.GridColumnWidths Is Nothing Then
            layout.GridColumnWidths = New Dictionary(Of String, Dictionary(Of String, Integer))(StringComparer.Ordinal)
        End If

        Dim cols As New Dictionary(Of String, Integer)(StringComparer.Ordinal)
        For Each col As DataGridViewColumn In grid.Columns
            If col Is Nothing OrElse String.IsNullOrWhiteSpace(col.Name) OrElse col.Width <= 0 Then Continue For
            cols(col.Name.Trim()) = col.Width
        Next

        If cols.Count > 0 Then
            layout.GridColumnWidths(key) = cols
        Else
            layout.GridColumnWidths.Remove(key)
        End If
    End Sub

    Public Shared Sub ApplyGridColumns(layout As WindowLayoutData, grid As DataGridView, Optional gridKey As String = Nothing, Optional minColumnWidth As Integer = 28)
        If layout Is Nothing OrElse grid Is Nothing OrElse layout.GridColumnWidths Is Nothing Then Return
        Dim key = ResolveControlKey(gridKey, grid.Name, "default")
        Dim cols As Dictionary(Of String, Integer) = Nothing
        If Not layout.GridColumnWidths.TryGetValue(key, cols) OrElse cols Is Nothing Then Return

        Dim safeMin = Math.Max(16, minColumnWidth)
        For Each kv As KeyValuePair(Of String, Integer) In cols
            If grid.Columns.Contains(kv.Key) AndAlso kv.Value >= safeMin Then
                grid.Columns(kv.Key).Width = kv.Value
            End If
        Next
    End Sub

    Public Shared Sub CaptureSortState(layout As WindowLayoutData, grid As DataGridView)
        If layout Is Nothing OrElse grid Is Nothing Then Return
        Dim sortedCol = grid.SortedColumn
        If sortedCol IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(sortedCol.Name) AndAlso grid.SortOrder <> SortOrder.None Then
            layout.SortColumn = sortedCol.Name.Trim()
            layout.SortDirection = If(grid.SortOrder = SortOrder.Descending, "Descending", "Ascending")
        Else
            layout.SortColumn = ""
            layout.SortDirection = ""
        End If
    End Sub

    Public Shared Function GetSortOrder(layout As WindowLayoutData) As SortOrder
        If layout Is Nothing Then Return SortOrder.None
        Select Case NormalizeSortDirection(layout.SortDirection)
            Case "Ascending"
                Return SortOrder.Ascending
            Case "Descending"
                Return SortOrder.Descending
            Case Else
                Return SortOrder.None
        End Select
    End Function

    Public Shared Sub CaptureSplitter(layout As WindowLayoutData, splitter As SplitContainer, Optional splitterKey As String = Nothing)
        If layout Is Nothing OrElse splitter Is Nothing Then Return
        If splitter.SplitterDistance <= 0 Then Return
        Dim key = ResolveControlKey(splitterKey, splitter.Name, "main")
        If layout.SplitterDistances Is Nothing Then
            layout.SplitterDistances = New Dictionary(Of String, Integer)(StringComparer.Ordinal)
        End If
        layout.SplitterDistances(key) = splitter.SplitterDistance
    End Sub

    Public Shared Sub ApplySplitter(layout As WindowLayoutData, splitter As SplitContainer, Optional splitterKey As String = Nothing)
        If layout Is Nothing OrElse splitter Is Nothing OrElse layout.SplitterDistances Is Nothing Then Return
        Dim key = ResolveControlKey(splitterKey, splitter.Name, "main")
        Dim savedDistance As Integer = 0
        If Not layout.SplitterDistances.TryGetValue(key, savedDistance) OrElse savedDistance <= 0 Then Return

        Try
            Dim totalExtent As Integer = If(splitter.Orientation = Orientation.Vertical, splitter.Width, splitter.Height)
            Dim minDist = Math.Max(0, splitter.Panel1MinSize)
            Dim maxDist = totalExtent - splitter.SplitterWidth - Math.Max(0, splitter.Panel2MinSize)
            If totalExtent > 0 AndAlso maxDist >= minDist Then
                splitter.SplitterDistance = Math.Max(minDist, Math.Min(maxDist, savedDistance))
            End If
        Catch
        End Try
    End Sub

    Private Shared Function LoadCatalogCore(filePath As String) As WindowLayoutCatalog
        Dim result As New WindowLayoutCatalog With {
            .SchemaVersion = CurrentSchemaVersion,
            .Windows = New Dictionary(Of String, WindowLayoutData)(StringComparer.OrdinalIgnoreCase)
        }

        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then
            Return result
        End If

        Try
            Dim json = FileDoCli.ReadAllText(filePath)
            Dim parsed = JsonSerializer.Deserialize(Of WindowLayoutCatalog)(json)
            If parsed IsNot Nothing Then
                result.SchemaVersion = If(parsed.SchemaVersion > 0, parsed.SchemaVersion, CurrentSchemaVersion)
                If parsed.Windows IsNot Nothing Then
                    For Each kv As KeyValuePair(Of String, WindowLayoutData) In parsed.Windows
                        If String.IsNullOrWhiteSpace(kv.Key) OrElse kv.Value Is Nothing Then Continue For
                        result.Windows(kv.Key.Trim()) = NormalizeLayout(kv.Value)
                    Next
                End If
            End If
        Catch
        End Try

        Return result
    End Function

    Private Shared Sub SaveCatalogCore(filePath As String, catalog As WindowLayoutCatalog)
        If String.IsNullOrWhiteSpace(filePath) OrElse catalog Is Nothing Then Return

        Try
            Dim dir = Path.GetDirectoryName(filePath)
            If Not String.IsNullOrEmpty(dir) AndAlso Not Directory.Exists(dir) Then
                FileDoCli.CreateDirectory(dir, permanent:=True)
            End If

            Dim toWrite As New WindowLayoutCatalog With {
                .SchemaVersion = CurrentSchemaVersion,
                .Windows = New Dictionary(Of String, WindowLayoutData)(StringComparer.OrdinalIgnoreCase)
            }
            If catalog.Windows IsNot Nothing Then
                For Each kv As KeyValuePair(Of String, WindowLayoutData) In catalog.Windows
                    If String.IsNullOrWhiteSpace(kv.Key) OrElse kv.Value Is Nothing Then Continue For
                    toWrite.Windows(kv.Key.Trim()) = NormalizeLayout(kv.Value)
                Next
            End If

            Dim options As New JsonSerializerOptions With {.WriteIndented = True}
            Dim json = JsonSerializer.Serialize(toWrite, options)
            FileDoCli.WriteAllText(filePath, json, replace:=True)
        Catch ex As Exception
            Diagnostics.Trace.TraceWarning("WindowLayoutStore.SaveCatalog failed: " & ex.Message)
        End Try
    End Sub

    Private Shared Function NormalizeSortDirection(direction As String) As String
        Select Case If(direction, "").Trim().ToLowerInvariant()
            Case "ascending"
                Return "Ascending"
            Case "descending"
                Return "Descending"
            Case Else
                Return ""
        End Select
    End Function

    Private Shared Function ResolveControlKey(explicitKey As String, controlName As String, fallback As String) As String
        If Not String.IsNullOrWhiteSpace(explicitKey) Then Return explicitKey.Trim()
        If Not String.IsNullOrWhiteSpace(controlName) Then Return controlName.Trim()
        Return fallback
    End Function
End Class
