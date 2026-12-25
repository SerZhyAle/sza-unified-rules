Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Text.Json.Serialization

''' <summary>
''' Thread-safe local persistence for pinned favorite palette items and bounded last-15 recent launches.
''' Stored outside project repositories under PortfolioState.PortfolioRoot\palette-state.json via
''' FileDoCli atomic writes with non-locking shared-read fallback and corrupt-JSON safe fallback.
''' </summary>
Public NotInheritable Class PaletteStateStore
    Public Const FileName As String = "palette-state.json"
    Public Const CurrentSchemaVersion As Integer = 1
    Public Const MaxRecentCount As Integer = 15

    Private Shared ReadOnly StoreLock As New Object()
    Private Shared ReadOnly JsonOptions As JsonSerializerOptions = CreateJsonOptions()

    Private Sub New()
    End Sub

    Private Shared Function CreateJsonOptions() As JsonSerializerOptions
        Dim opts As New JsonSerializerOptions With {
            .WriteIndented = True,
            .PropertyNameCaseInsensitive = True
        }
        opts.Converters.Add(New JsonStringEnumConverter())
        Return opts
    End Function

    Public Shared Function GetStorePath(Optional portfolioRoot As String = Nothing) As String
        Dim root = If(String.IsNullOrWhiteSpace(portfolioRoot), PortfolioState.PortfolioRoot, portfolioRoot.Trim())
        Return Path.Combine(root, FileName)
    End Function

    Public Shared Function Load(Optional portfolioRoot As String = Nothing) As PaletteStateData
        SyncLock StoreLock
            Return LoadCore(GetStorePath(portfolioRoot))
        End SyncLock
    End Function

    Public Shared Sub Save(state As PaletteStateData, Optional portfolioRoot As String = Nothing)
        If state Is Nothing Then Throw New ArgumentNullException(NameOf(state))
        Dim sanitized = SanitizeState(state)
        AssertStateHasNoCredentials(sanitized)
        sanitized.UpdatedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)

        SyncLock StoreLock
            SaveCore(GetStorePath(portfolioRoot), sanitized)
        End SyncLock
    End Sub

    Public Shared Function IsPinned(itemId As String, Optional portfolioRoot As String = Nothing) As Boolean
        If String.IsNullOrWhiteSpace(itemId) Then Return False
        Dim state = Load(portfolioRoot)
        Return IsPinned(state, itemId)
    End Function

    Public Shared Function IsPinned(state As PaletteStateData, itemId As String) As Boolean
        If state Is Nothing OrElse state.PinnedIds Is Nothing OrElse String.IsNullOrWhiteSpace(itemId) Then
            Return False
        End If
        Dim target = itemId.Trim()
        For Each pinned In state.PinnedIds
            If String.Equals(If(pinned, "").Trim(), target, StringComparison.OrdinalIgnoreCase) Then
                Return True
            End If
        Next
        Return False
    End Function

    Public Shared Function TogglePin(itemId As String, Optional portfolioRoot As String = Nothing) As Boolean
        If String.IsNullOrWhiteSpace(itemId) Then
            Throw New ArgumentException("Palette item id cannot be empty.", NameOf(itemId))
        End If
        Dim cleanId = itemId.Trim()
        PaletteCategoryMetadata.AssertNoCredentialTokens(cleanId, "palette pinned item id")

        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim state = LoadCore(filePath)
            Dim existingIndex = -1
            For i = 0 To state.PinnedIds.Count - 1
                If String.Equals(state.PinnedIds(i), cleanId, StringComparison.OrdinalIgnoreCase) Then
                    existingIndex = i
                    Exit For
                End If
            Next

            Dim nowPinned As Boolean
            If existingIndex >= 0 Then
                state.PinnedIds.RemoveAt(existingIndex)
                nowPinned = False
            Else
                state.PinnedIds.Add(cleanId)
                nowPinned = True
            End If

            state.UpdatedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
            SaveCore(filePath, state)
            Return nowPinned
        End SyncLock
    End Function

    Public Shared Function RecordLaunch(
        item As PaletteItem,
        Optional timestampUtc As DateTime? = Nothing,
        Optional portfolioRoot As String = Nothing) As PaletteStateData

        If item Is Nothing Then Throw New ArgumentNullException(NameOf(item))
        Dim cleanId = If(item.Id, "").Trim()
        If cleanId.Length = 0 Then
            Throw New ArgumentException("Palette item id cannot be empty.", NameOf(item))
        End If

        PaletteCategoryMetadata.AssertNoCredentialTokens(cleanId, "palette recent item id")
        PaletteCategoryMetadata.AssertNoCredentialTokens(item.Title, "palette recent item title")
        PaletteCategoryMetadata.AssertNoCredentialTokens(item.Subtitle, "palette recent item subtitle")
        PaletteCategoryMetadata.AssertNoCredentialTokens(item.RepoKey, "palette recent repo key")
        PaletteCategoryMetadata.AssertNoCredentialTokens(item.TicketId, "palette recent ticket id")

        Dim stampUtc = If(timestampUtc.HasValue, timestampUtc.Value.ToUniversalTime(), DateTime.UtcNow)
        Dim stampIso = stampUtc.ToString("O", CultureInfo.InvariantCulture)

        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim state = LoadCore(filePath)

            Dim existingCount = 0
            Dim existingIndex = -1
            For i = 0 To state.Recent.Count - 1
                Dim curr = state.Recent(i)
                If curr IsNot Nothing AndAlso String.Equals(curr.ItemId, cleanId, StringComparison.OrdinalIgnoreCase) Then
                    existingIndex = i
                    existingCount = Math.Max(1, curr.LaunchCount)
                    Exit For
                End If
            Next

            If existingIndex >= 0 Then
                state.Recent.RemoveAt(existingIndex)
            End If

            Dim entry As New PaletteRecentEntry With {
                .ItemId = cleanId,
                .Title = If(item.Title, "").Trim(),
                .Subtitle = If(item.Subtitle, "").Trim(),
                .Category = item.Category,
                .Kind = item.Kind,
                .RepoKey = If(item.RepoKey, "").Trim(),
                .TicketId = If(item.TicketId, "").Trim(),
                .LaunchedAtUtc = stampIso,
                .LaunchCount = existingCount + 1
            }

            state.Recent.Insert(0, entry)
            If state.Recent.Count > MaxRecentCount Then
                state.Recent.RemoveRange(MaxRecentCount, state.Recent.Count - MaxRecentCount)
            End If

            state.UpdatedAtUtc = stampIso
            SaveCore(filePath, state)
            Return state.Clone()
        End SyncLock
    End Function

    Public Shared Sub ClearRecent(Optional portfolioRoot As String = Nothing)
        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim state = LoadCore(filePath)
            state.Recent.Clear()
            state.UpdatedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
            SaveCore(filePath, state)
        End SyncLock
    End Sub

    Private Shared Function LoadCore(filePath As String) As PaletteStateData
        Dim fallback As New PaletteStateData With {
            .SchemaVersion = CurrentSchemaVersion,
            .PinnedIds = New List(Of String)(),
            .Recent = New List(Of PaletteRecentEntry)(),
            .UpdatedAtUtc = ""
        }

        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then
            Return fallback
        End If

        Try
            Dim json = ReadStateText(filePath)
            If String.IsNullOrWhiteSpace(json) Then Return fallback
            Dim parsed = JsonSerializer.Deserialize(Of PaletteStateData)(json, JsonOptions)
            If parsed Is Nothing Then Return fallback
            Return SanitizeState(parsed)
        Catch
            ' Corrupt or unreadable state falls back cleanly to an empty palette state.
            Return fallback
        End Try
    End Function

    Private Shared Function ReadStateText(filePath As String) As String
        Try
            Return FileDoCli.ReadAllText(filePath)
        Catch ex As IOException
            ' Non-locking shared read fallback when another window briefly holds the file.
            Using fs As New FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite Or FileShare.Delete)
                Using sr As New StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks:=True)
                    Return sr.ReadToEnd()
                End Using
            End Using
        End Try
    End Function

    Private Shared Sub SaveCore(filePath As String, state As PaletteStateData)
        If String.IsNullOrWhiteSpace(filePath) OrElse state Is Nothing Then Return

        Dim dir = Path.GetDirectoryName(filePath)
        If Not String.IsNullOrEmpty(dir) AndAlso Not Directory.Exists(dir) Then
            FileDoCli.CreateDirectory(dir, permanent:=True)
        End If

        Dim sanitized = SanitizeState(state)
        Dim json = JsonSerializer.Serialize(sanitized, JsonOptions)
        FileDoCli.WriteAllText(filePath, json, replace:=True)
    End Sub

    Private Shared Function SanitizeState(raw As PaletteStateData) As PaletteStateData
        Dim result As New PaletteStateData With {
            .SchemaVersion = CurrentSchemaVersion,
            .PinnedIds = New List(Of String)(),
            .Recent = New List(Of PaletteRecentEntry)(),
            .UpdatedAtUtc = If(raw IsNot Nothing AndAlso raw.UpdatedAtUtc IsNot Nothing, raw.UpdatedAtUtc.Trim(), "")
        }

        If raw Is Nothing Then Return result

        Dim seenPins As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        If raw.PinnedIds IsNot Nothing Then
            For Each rawId In raw.PinnedIds
                If String.IsNullOrWhiteSpace(rawId) Then Continue For
                Dim cleanId = rawId.Trim()
                If seenPins.Add(cleanId) Then
                    result.PinnedIds.Add(cleanId)
                End If
            Next
        End If

        Dim seenRecent As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim validRecent As New List(Of PaletteRecentEntry)()
        If raw.Recent IsNot Nothing Then
            For Each entry In raw.Recent
                If entry Is Nothing OrElse String.IsNullOrWhiteSpace(entry.ItemId) Then Continue For
                Dim cleanId = entry.ItemId.Trim()
                If Not seenRecent.Add(cleanId) Then Continue For
                Dim copy = entry.Clone()
                copy.ItemId = cleanId
                validRecent.Add(copy)
            Next
        End If

        validRecent.Sort(AddressOf CompareRecentDescending)
        If validRecent.Count > MaxRecentCount Then
            validRecent.RemoveRange(MaxRecentCount, validRecent.Count - MaxRecentCount)
        End If
        result.Recent.AddRange(validRecent)

        Return result
    End Function

    Private Shared Function CompareRecentDescending(a As PaletteRecentEntry, b As PaletteRecentEntry) As Integer
        Dim ta = ParseUtcTimestamp(If(a IsNot Nothing, a.LaunchedAtUtc, ""))
        Dim tb = ParseUtcTimestamp(If(b IsNot Nothing, b.LaunchedAtUtc, ""))
        Return tb.CompareTo(ta)
    End Function

    Private Shared Function ParseUtcTimestamp(raw As String) As DateTime
        If String.IsNullOrWhiteSpace(raw) Then Return DateTime.MinValue
        Dim parsed As DateTimeOffset
        If DateTimeOffset.TryParse(raw, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal Or DateTimeStyles.AdjustToUniversal, parsed) Then
            Return parsed.UtcDateTime
        End If
        Return DateTime.MinValue
    End Function

    Private Shared Sub AssertStateHasNoCredentials(state As PaletteStateData)
        If state Is Nothing Then Return
        If state.PinnedIds IsNot Nothing Then
            For Each id In state.PinnedIds
                PaletteCategoryMetadata.AssertNoCredentialTokens(id, "palette pinned item id")
            Next
        End If
        If state.Recent IsNot Nothing Then
            For Each entry In state.Recent
                If entry Is Nothing Then Continue For
                PaletteCategoryMetadata.AssertNoCredentialTokens(entry.ItemId, "palette recent item id")
                PaletteCategoryMetadata.AssertNoCredentialTokens(entry.Title, "palette recent item title")
                PaletteCategoryMetadata.AssertNoCredentialTokens(entry.Subtitle, "palette recent item subtitle")
                PaletteCategoryMetadata.AssertNoCredentialTokens(entry.RepoKey, "palette recent repo key")
                PaletteCategoryMetadata.AssertNoCredentialTokens(entry.TicketId, "palette recent ticket id")
            Next
        End If
    End Sub
End Class
