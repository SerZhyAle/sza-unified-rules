Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Text.Json.Serialization
Imports System.Text.RegularExpressions

''' <summary>
''' Persistent catalog document for user-created custom launcher presets (launcher-presets.json).
''' </summary>
Public Class LauncherPresetCatalog
    Public Property SchemaVersion As Integer = LauncherPresetStore.CurrentSchemaVersion
    Public Property GlobalPresets As New List(Of LauncherPreset)()
    Public Property ProjectPresets As New Dictionary(Of String, List(Of LauncherPreset))(StringComparer.OrdinalIgnoreCase)
End Class

''' <summary>
''' Thread-safe CRUD persistence for user-created custom launcher presets stored outside project
''' repositories in %USERPROFILE%\.sza\portfolio\launcher-presets.json via FileDoCli.
''' Also adapts saved presets to ProjectScriptEntry items for ProjectWorkspaceHooks.CustomScriptPresetsProvider.
''' </summary>
Public NotInheritable Class LauncherPresetStore
    Public Const FileName As String = "launcher-presets.json"
    Public Const CurrentSchemaVersion As Integer = 1

    Private Shared ReadOnly StoreLock As New Object()
    Private Shared ReadOnly SlugCleanupRegex As New Regex("[^a-z0-9]+", RegexOptions.Compiled Or RegexOptions.CultureInvariant)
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
        Dim root = If(String.IsNullOrWhiteSpace(portfolioRoot), PortfolioState.PortfolioRoot, portfolioRoot)
        Return Path.Combine(root, FileName)
    End Function

    Public Shared Function LoadCatalog(Optional portfolioRoot As String = Nothing) As LauncherPresetCatalog
        SyncLock StoreLock
            Return LoadCatalogCore(GetStorePath(portfolioRoot))
        End SyncLock
    End Function

    Public Shared Sub SaveCatalog(catalog As LauncherPresetCatalog, Optional portfolioRoot As String = Nothing)
        If catalog Is Nothing Then Throw New ArgumentNullException(NameOf(catalog))
        SyncLock StoreLock
            SaveCatalogCore(GetStorePath(portfolioRoot), catalog)
        End SyncLock
    End Sub

    Public Shared Function GetPresets(Optional projectKey As String = "", Optional portfolioRoot As String = Nothing) As List(Of LauncherPreset)
        Dim result As New List(Of LauncherPreset)()
        Dim catalog = LoadCatalog(portfolioRoot)

        If catalog.GlobalPresets IsNot Nothing Then
            For Each p In catalog.GlobalPresets
                If p IsNot Nothing Then result.Add(p.Clone())
            Next
        End If

        Dim trimmedProject = If(projectKey, "").Trim()
        If trimmedProject.Length > 0 AndAlso catalog.ProjectPresets IsNot Nothing Then
            Dim projectList As List(Of LauncherPreset) = Nothing
            If catalog.ProjectPresets.TryGetValue(trimmedProject, projectList) AndAlso projectList IsNot Nothing Then
                For Each p In projectList
                    If p IsNot Nothing Then result.Add(p.Clone())
                Next
            End If
        End If

        Return result
    End Function

    Public Shared Function GetPresetById(presetId As String, Optional projectKey As String = "", Optional portfolioRoot As String = Nothing) As LauncherPreset
        If String.IsNullOrWhiteSpace(presetId) Then Return Nothing
        Dim targetId = presetId.Trim()
        Dim catalog = LoadCatalog(portfolioRoot)

        Dim trimmedProject = If(projectKey, "").Trim()
        If trimmedProject.Length > 0 AndAlso catalog.ProjectPresets IsNot Nothing Then
            Dim projectList As List(Of LauncherPreset) = Nothing
            If catalog.ProjectPresets.TryGetValue(trimmedProject, projectList) AndAlso projectList IsNot Nothing Then
                For Each p In projectList
                    If p IsNot Nothing AndAlso String.Equals(p.Id, targetId, StringComparison.OrdinalIgnoreCase) Then
                        Return p.Clone()
                    End If
                Next
            End If
        End If

        If catalog.GlobalPresets IsNot Nothing Then
            For Each p In catalog.GlobalPresets
                If p IsNot Nothing AndAlso String.Equals(p.Id, targetId, StringComparison.OrdinalIgnoreCase) Then
                    Return p.Clone()
                End If
            Next
        End If

        Return Nothing
    End Function

    Public Shared Function SavePreset(preset As LauncherPreset, Optional projectKey As String = "", Optional portfolioRoot As String = Nothing) As LauncherPreset
        If preset Is Nothing Then Throw New ArgumentNullException(NameOf(preset))
        Dim targetProject = If(String.IsNullOrWhiteSpace(projectKey), If(preset.ProjectKey, ""), projectKey).Trim()
        If preset.Scope = LauncherPresetScope.[Global] Then
            targetProject = ""
        ElseIf targetProject.Length = 0 Then
            targetProject = If(preset.ProjectKey, "").Trim()
        End If

        Dim normalized = NormalizePreset(preset, targetProject)
        AssertPresetHasNoCredentials(normalized)

        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim catalog = LoadCatalogCore(filePath)
            Dim targetList As List(Of LauncherPreset)
            If normalized.Scope = LauncherPresetScope.[Global] OrElse normalized.ProjectKey.Length = 0 Then
                normalized.Scope = LauncherPresetScope.[Global]
                normalized.ProjectKey = ""
                If catalog.GlobalPresets Is Nothing Then catalog.GlobalPresets = New List(Of LauncherPreset)()
                targetList = catalog.GlobalPresets
            Else
                normalized.Scope = LauncherPresetScope.Project
                If catalog.ProjectPresets Is Nothing Then
                    catalog.ProjectPresets = New Dictionary(Of String, List(Of LauncherPreset))(StringComparer.OrdinalIgnoreCase)
                End If
                If Not catalog.ProjectPresets.TryGetValue(normalized.ProjectKey, targetList) OrElse targetList Is Nothing Then
                    targetList = New List(Of LauncherPreset)()
                    catalog.ProjectPresets(normalized.ProjectKey) = targetList
                End If
            End If

            Dim existingIndex = -1
            For i = 0 To targetList.Count - 1
                If targetList(i) IsNot Nothing AndAlso String.Equals(targetList(i).Id, normalized.Id, StringComparison.OrdinalIgnoreCase) Then
                    existingIndex = i
                    Exit For
                End If
            Next

            If existingIndex >= 0 Then
                If String.IsNullOrWhiteSpace(normalized.CreatedAtUtc) Then
                    normalized.CreatedAtUtc = targetList(existingIndex).CreatedAtUtc
                End If
                targetList(existingIndex) = normalized
            Else
                If String.IsNullOrWhiteSpace(normalized.CreatedAtUtc) Then
                    normalized.CreatedAtUtc = normalized.UpdatedAtUtc
                End If
                targetList.Add(normalized)
            End If

            SaveCatalogCore(filePath, catalog)
        End SyncLock

        Return normalized.Clone()
    End Function

    Public Shared Function DuplicatePreset(
        presetId As String,
        Optional newName As String = "",
        Optional projectKey As String = "",
        Optional portfolioRoot As String = Nothing) As LauncherPreset

        Dim source = GetPresetById(presetId, projectKey, portfolioRoot)
        If source Is Nothing Then Return Nothing

        Dim copy = source.Clone()
        copy.Id = ""
        copy.Name = If(Not String.IsNullOrWhiteSpace(newName), newName.Trim(), $"{source.Name} (Copy)")
        copy.CreatedAtUtc = ""
        copy.UpdatedAtUtc = ""

        Dim targetProj = If(copy.Scope = LauncherPresetScope.[Global], "", If(String.IsNullOrWhiteSpace(projectKey), copy.ProjectKey, projectKey.Trim()))
        Return SavePreset(copy, targetProj, portfolioRoot)
    End Function

    Public Shared Function DeletePreset(presetId As String, Optional projectKey As String = "", Optional portfolioRoot As String = Nothing) As Boolean
        If String.IsNullOrWhiteSpace(presetId) Then Return False
        Dim targetId = presetId.Trim()
        Dim targetProject = If(projectKey, "").Trim()

        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim catalog = LoadCatalogCore(filePath)
            Dim removed = False

            If targetProject.Length = 0 Then
                If catalog.GlobalPresets IsNot Nothing Then
                    removed = catalog.GlobalPresets.RemoveAll(Function(p) p IsNot Nothing AndAlso String.Equals(p.Id, targetId, StringComparison.OrdinalIgnoreCase)) > 0
                End If
            ElseIf catalog.ProjectPresets IsNot Nothing Then
                Dim projectList As List(Of LauncherPreset) = Nothing
                If catalog.ProjectPresets.TryGetValue(targetProject, projectList) AndAlso projectList IsNot Nothing Then
                    removed = projectList.RemoveAll(Function(p) p IsNot Nothing AndAlso String.Equals(p.Id, targetId, StringComparison.OrdinalIgnoreCase)) > 0
                    If projectList.Count = 0 Then
                        catalog.ProjectPresets.Remove(targetProject)
                    End If
                End If
            End If

            If removed Then
                SaveCatalogCore(filePath, catalog)
            End If
            Return removed
        End SyncLock
    End Function

    Public Shared Function NormalizePreset(preset As LauncherPreset, Optional projectKey As String = "") As LauncherPreset
        If preset Is Nothing Then Throw New ArgumentNullException(NameOf(preset))
        Dim name = If(preset.Name, "").Trim()
        If name.Length = 0 Then
            Throw New ArgumentException("Preset name cannot be empty.", NameOf(preset))
        End If
        Dim cmd = If(preset.Command, "").Trim()
        If cmd.Length = 0 Then
            Throw New ArgumentException("Preset command cannot be empty.", NameOf(preset))
        End If

        Dim effectiveScope = preset.Scope
        Dim effectiveProject = If(effectiveScope = LauncherPresetScope.[Global], "", If(String.IsNullOrWhiteSpace(projectKey), If(preset.ProjectKey, ""), projectKey).Trim())
        If effectiveScope = LauncherPresetScope.Project AndAlso effectiveProject.Length = 0 Then
            effectiveScope = LauncherPresetScope.[Global]
        End If

        Dim id = If(preset.Id, "").Trim()
        If id.Length = 0 Then
            Dim slug = SlugCleanupRegex.Replace(name.ToLowerInvariant(), "-").Trim("-"c)
            If slug.Length = 0 Then slug = "preset"
            Dim prefix = If(effectiveScope = LauncherPresetScope.[Global], "launcher-global-", "launcher-" & SlugCleanupRegex.Replace(effectiveProject.ToLowerInvariant(), "-").Trim("-"c) & "-")
            id = prefix & slug
        End If

        Dim nowUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
        Return New LauncherPreset With {
            .Id = id,
            .Name = name,
            .Description = If(preset.Description, "").Trim(),
            .Scope = effectiveScope,
            .ProjectKey = effectiveProject,
            .Category = preset.Category,
            .Command = cmd,
            .Arguments = If(preset.Arguments, "").Trim(),
            .Flavor = If(preset.Flavor, "").Trim(),
            .TargetDevice = If(preset.TargetDevice, "").Trim(),
            .WorkingDirectory = If(preset.WorkingDirectory, "").Trim(),
            .ResourceNeed = preset.ResourceNeed,
            .RequireConfirmation = preset.RequireConfirmation,
            .ConfirmationWarning = If(preset.ConfirmationWarning, "").Trim(),
            .TimeoutSeconds = Math.Max(0, preset.TimeoutSeconds),
            .OutputDirHint = If(preset.OutputDirHint, "").Trim(),
            .RequiresElevation = preset.RequiresElevation,
            .CreatedAtUtc = If(String.IsNullOrWhiteSpace(preset.CreatedAtUtc), nowUtc, preset.CreatedAtUtc.Trim()),
            .UpdatedAtUtc = nowUtc
        }
    End Function

    ''' <summary>
    ''' Adapts saved global and per-project launcher presets into ProjectScriptEntry items
    ''' consumable by ProjectWorkspaceHooks.CustomScriptPresetsProvider.
    ''' </summary>
    Public Shared Function ToProjectScriptEntries(
        repoKey As String,
        repoPath As String,
        Optional portfolioRoot As String = Nothing) As List(Of ProjectScriptEntry)

        Dim entries As New List(Of ProjectScriptEntry)()
        Dim cleanRepo = If(repoKey, "").Trim()
        Dim cleanRoot = If(repoPath, "").Trim()
        Dim presets = GetPresets(cleanRepo, portfolioRoot)
        For Each preset In presets
            If preset Is Nothing Then Continue For
            Dim action = preset.ToLauncherAction(cleanRepo, cleanRoot)
            entries.Add(New ProjectScriptEntry With {
                .Id = action.Id,
                .Name = action.Name,
                .CommandLine = action.CommandLine,
                .WorkingDirectory = action.WorkingDirectory,
                .SourceKind = "custom-preset",
                .ScriptFilePath = "",
                .IsDestructive = action.RequireConfirmation,
                .DestructiveReason = action.ConfirmationReason,
                .IsCustomPreset = True
            })
        Next
        Return entries
    End Function

    ''' <summary>
    ''' Returns a delegate compatible with ProjectWorkspaceHooks.CustomScriptPresetsProvider.
    ''' </summary>
    Public Shared Function CreateWorkspacePresetsProvider(Optional portfolioRoot As String = Nothing) As Func(Of String, String, IEnumerable(Of ProjectScriptEntry))
        Dim capturedRoot = portfolioRoot
        Return Function(repoKey As String, repoPath As String) As IEnumerable(Of ProjectScriptEntry)
                   Return ToProjectScriptEntries(repoKey, repoPath, capturedRoot)
               End Function
    End Function

    Private Shared Sub AssertPresetHasNoCredentials(preset As LauncherPreset)
        LauncherCategoryMetadata.AssertNoCredentialTokens(preset.Command, "preset command")
        LauncherCategoryMetadata.AssertNoCredentialTokens(preset.Arguments, "preset arguments")
        LauncherCategoryMetadata.AssertNoCredentialTokens(preset.Flavor, "preset flavor")
        LauncherCategoryMetadata.AssertNoCredentialTokens(preset.TargetDevice, "preset target device")
        LauncherCategoryMetadata.AssertNoCredentialTokens(preset.WorkingDirectory, "preset working directory")
        LauncherCategoryMetadata.AssertNoCredentialTokens(preset.ConfirmationWarning, "preset confirmation warning")
        LauncherCategoryMetadata.AssertNoCredentialTokens(preset.OutputDirHint, "preset output folder hint")
    End Sub

    Private Shared Function LoadCatalogCore(filePath As String) As LauncherPresetCatalog
        Dim result As New LauncherPresetCatalog With {
            .SchemaVersion = CurrentSchemaVersion,
            .GlobalPresets = New List(Of LauncherPreset)(),
            .ProjectPresets = New Dictionary(Of String, List(Of LauncherPreset))(StringComparer.OrdinalIgnoreCase)
        }

        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then
            Return result
        End If

        Try
            Dim json = FileDoCli.ReadAllText(filePath)
            If String.IsNullOrWhiteSpace(json) Then Return result
            Dim parsed = JsonSerializer.Deserialize(Of LauncherPresetCatalog)(json, JsonOptions)
            If parsed Is Nothing Then Return result

            result.SchemaVersion = If(parsed.SchemaVersion > 0, parsed.SchemaVersion, CurrentSchemaVersion)
            If parsed.GlobalPresets IsNot Nothing Then
                For Each p In parsed.GlobalPresets
                    If p Is Nothing OrElse String.IsNullOrWhiteSpace(p.Id) OrElse String.IsNullOrWhiteSpace(p.Command) Then Continue For
                    Dim copy = p.Clone()
                    copy.Scope = LauncherPresetScope.[Global]
                    copy.ProjectKey = ""
                    result.GlobalPresets.Add(copy)
                Next
            End If

            If parsed.ProjectPresets IsNot Nothing Then
                For Each kv As KeyValuePair(Of String, List(Of LauncherPreset)) In parsed.ProjectPresets
                    If String.IsNullOrWhiteSpace(kv.Key) OrElse kv.Value Is Nothing Then Continue For
                    Dim cleanedKey = kv.Key.Trim()
                    Dim items As New List(Of LauncherPreset)()
                    For Each p In kv.Value
                        If p Is Nothing OrElse String.IsNullOrWhiteSpace(p.Id) OrElse String.IsNullOrWhiteSpace(p.Command) Then Continue For
                        Dim copy = p.Clone()
                        copy.Scope = LauncherPresetScope.Project
                        copy.ProjectKey = cleanedKey
                        items.Add(copy)
                    Next
                    If items.Count > 0 Then
                        result.ProjectPresets(cleanedKey) = items
                    End If
                Next
            End If
        Catch
            ' Corrupt or unreadable file falls back cleanly to an empty catalog.
        End Try

        Return result
    End Function

    Private Shared Sub SaveCatalogCore(filePath As String, catalog As LauncherPresetCatalog)
        If String.IsNullOrWhiteSpace(filePath) OrElse catalog Is Nothing Then Return

        Dim dir = Path.GetDirectoryName(filePath)
        If Not String.IsNullOrEmpty(dir) AndAlso Not Directory.Exists(dir) Then
            FileDoCli.CreateDirectory(dir, permanent:=True)
        End If

        Dim sanitized As New LauncherPresetCatalog With {
            .SchemaVersion = CurrentSchemaVersion,
            .GlobalPresets = New List(Of LauncherPreset)(),
            .ProjectPresets = New Dictionary(Of String, List(Of LauncherPreset))(StringComparer.OrdinalIgnoreCase)
        }

        If catalog.GlobalPresets IsNot Nothing Then
            For Each p In catalog.GlobalPresets
                If p Is Nothing OrElse String.IsNullOrWhiteSpace(p.Id) OrElse String.IsNullOrWhiteSpace(p.Command) Then Continue For
                Dim copy = p.Clone()
                copy.Scope = LauncherPresetScope.[Global]
                copy.ProjectKey = ""
                sanitized.GlobalPresets.Add(copy)
            Next
        End If

        If catalog.ProjectPresets IsNot Nothing Then
            For Each kv As KeyValuePair(Of String, List(Of LauncherPreset)) In catalog.ProjectPresets
                If String.IsNullOrWhiteSpace(kv.Key) OrElse kv.Value Is Nothing Then Continue For
                Dim cleanedKey = kv.Key.Trim()
                Dim items As New List(Of LauncherPreset)()
                For Each p In kv.Value
                    If p Is Nothing OrElse String.IsNullOrWhiteSpace(p.Id) OrElse String.IsNullOrWhiteSpace(p.Command) Then Continue For
                    Dim copy = p.Clone()
                    copy.Scope = LauncherPresetScope.Project
                    copy.ProjectKey = cleanedKey
                    items.Add(copy)
                Next
                If items.Count > 0 Then
                    sanitized.ProjectPresets(cleanedKey) = items
                End If
            Next
        End If

        Dim json = JsonSerializer.Serialize(sanitized, JsonOptions)
        FileDoCli.WriteAllText(filePath, json, replace:=True)
    End Sub
End Class
