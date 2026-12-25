Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Text.Json.Serialization
Imports System.Text.RegularExpressions

''' <summary>
''' Persistent catalog document for user-saved global and per-project session presets (session-presets.json).
''' </summary>
Public Class SessionPresetCatalog
    Public Property SchemaVersion As Integer = SessionPresetStore.CurrentSchemaVersion
    Public Property GlobalPresets As New List(Of SessionPreset)()
    Public Property ProjectPresets As New Dictionary(Of String, List(Of SessionPreset))(StringComparer.OrdinalIgnoreCase)
End Class

''' <summary>
''' Provides the 6 built-in Ticket presets, 6 built-in Project presets, and thread-safe persistence
''' for user-saved global and per-project custom presets via FileDoCli in session-presets.json.
''' </summary>
Public NotInheritable Class SessionPresetStore
    Public Const FileName As String = "session-presets.json"
    Public Const CurrentSchemaVersion As Integer = 1

    Public Const TicketLifecycleId As String = "ticket-lifecycle"
    Public Const TicketQuizId As String = "ticket-quiz"
    Public Const TicketSpecPlanId As String = "ticket-spec-plan"
    Public Const TicketAuditId As String = "ticket-audit"
    Public Const TicketScenarioId As String = "ticket-scen"
    Public Const TicketCustomId As String = "ticket-custom"

    Public Const ProjectChatId As String = "project-chat"
    Public Const ProjectQuestionsId As String = "project-questions"
    Public Const ProjectReleaseWalkId As String = "project-release-walk"
    Public Const ProjectContractSyncId As String = "project-contract-sync"
    Public Const ProjectWorkerId As String = "project-worker"
    Public Const ProjectHelperId As String = "project-helper"

    Private Shared ReadOnly StoreLock As New Object()
    Private Shared ReadOnly SlugCleanupRegex As New Regex("[^a-z0-9]+", RegexOptions.Compiled Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly BuiltInIds As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase) From {
        TicketLifecycleId,
        TicketQuizId,
        TicketSpecPlanId,
        TicketAuditId,
        TicketScenarioId,
        TicketCustomId,
        ProjectChatId,
        ProjectQuestionsId,
        ProjectReleaseWalkId,
        ProjectContractSyncId,
        ProjectWorkerId,
        ProjectHelperId
    }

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

    Public Shared Function IsBuiltInId(presetId As String) As Boolean
        If String.IsNullOrWhiteSpace(presetId) Then Return False
        Return BuiltInIds.Contains(presetId.Trim())
    End Function

    Public Shared Function GetBuiltInPresets(Optional scope As SessionScopeKind? = Nothing) As List(Of SessionPreset)
        Dim all As New List(Of SessionPreset) From {
            New SessionPreset With {
                .Id = TicketLifecycleId,
                .Name = "Full ticket lifecycle",
                .Description = "Run specification, planning, implementation, verification, and audit for this ticket.",
                .Scope = SessionScopeKind.Ticket,
                .Safety = SessionSafetyKind.Routine,
                .IsBuiltIn = True,
                .SlashCommand = "/sza:spec-all {ticketId}",
                .PromptTemplate = "Work ticket {ticketId} in {repoKey} through the full lifecycle to audit."
            },
            New SessionPreset With {
                .Id = TicketQuizId,
                .Name = "Interactive Quiz",
                .Description = "Clear blocking questions and owner decisions for this ticket.",
                .Scope = SessionScopeKind.Ticket,
                .Safety = SessionSafetyKind.Routine,
                .IsBuiltIn = True,
                .SlashCommand = "/sza:spec-quiz {ticketId}",
                .PromptTemplate = "Run an interactive quiz to clear open questions on ticket {ticketId} in {repoKey}."
            },
            New SessionPreset With {
                .Id = TicketSpecPlanId,
                .Name = "Spec and Plan only",
                .Description = "Draft or refine the specification and tactical plan without editing source code.",
                .Scope = SessionScopeKind.Ticket,
                .Safety = SessionSafetyKind.Routine,
                .IsBuiltIn = True,
                .PromptTemplate = "Refine the specification and tactical plan for ticket {ticketId} in {repoKey}. Do not implement code changes yet."
            },
            New SessionPreset With {
                .Id = TicketAuditId,
                .Name = "Audit only",
                .Description = "Perform an adversarial static audit against the ticket's acceptance criteria.",
                .Scope = SessionScopeKind.Ticket,
                .Safety = SessionSafetyKind.Routine,
                .IsBuiltIn = True,
                .PromptTemplate = "Perform a static adversarial audit of ticket {ticketId} in {repoKey} against its acceptance criteria. Do not edit source code unless asked."
            },
            New SessionPreset With {
                .Id = TicketScenarioId,
                .Name = "Live UX Scenario",
                .Description = "Walk a live scenario and inspect every screen as a novice user.",
                .Scope = SessionScopeKind.Ticket,
                .Safety = SessionSafetyKind.Routine,
                .IsBuiltIn = True,
                .SlashCommand = "/sza:scen {ticketId}",
                .PromptTemplate = "Run the live UX scenario for ticket {ticketId} in {repoKey} and inspect each screen from a novice user perspective."
            },
            New SessionPreset With {
                .Id = TicketCustomId,
                .Name = "Custom prompt",
                .Description = "Start a ticket session using your own custom instructions.",
                .Scope = SessionScopeKind.Ticket,
                .Safety = SessionSafetyKind.Routine,
                .IsBuiltIn = True,
                .RequiresCustomPrompt = True,
                .PromptTemplate = "Ticket {ticketId} ({repoKey}): {customPrompt}"
            },
            New SessionPreset With {
                .Id = ProjectChatId,
                .Name = "General chat",
                .Description = "Open an interactive session scoped to this project folder and its rules.",
                .Scope = SessionScopeKind.Project,
                .Safety = SessionSafetyKind.Routine,
                .IsBuiltIn = True,
                .PromptTemplate = ""
            },
            New SessionPreset With {
                .Id = ProjectQuestionsId,
                .Name = "Answer project questions",
                .Description = "Review and clear open owner questions queued in this project.",
                .Scope = SessionScopeKind.Project,
                .Safety = SessionSafetyKind.Routine,
                .IsBuiltIn = True,
                .SlashCommand = "/sza:spec-quiz",
                .PromptTemplate = "Review and clear open questions waiting for the owner in project {repoKey}."
            },
            New SessionPreset With {
                .Id = ProjectReleaseWalkId,
                .Name = "Release preparation walk",
                .Description = "Run release preflight, notes, and packaging preparation checks (requires confirmation).",
                .Scope = SessionScopeKind.Project,
                .Safety = SessionSafetyKind.ConfirmRequired,
                .IsBuiltIn = True,
                .SlashCommand = "/sza:release",
                .PromptTemplate = "Run the release preparation walk for project {repoKey}: preflight checks, notes, and packaging readiness."
            },
            New SessionPreset With {
                .Id = ProjectContractSyncId,
                .Name = "Contract sync",
                .Description = "Check and sync shared contracts, pointers, and compatibility records for this project.",
                .Scope = SessionScopeKind.Project,
                .Safety = SessionSafetyKind.Routine,
                .IsBuiltIn = True,
                .SlashCommand = "/sza:contract-sync",
                .PromptTemplate = "Sync shared contracts, pointers, and compatibility records for project {repoKey}."
            },
            New SessionPreset With {
                .Id = ProjectWorkerId,
                .Name = "Continuous single-project worker",
                .Description = "Start a continuous unattended worker loop scoped to this project (requires confirmation).",
                .Scope = SessionScopeKind.Project,
                .Safety = SessionSafetyKind.ConfirmRequired,
                .IsBuiltIn = True,
                .DefaultRuntime = SessionRuntimeKind.RobotPass,
                .PromptTemplate = ""
            },
            New SessionPreset With {
                .Id = ProjectHelperId,
                .Name = "Parallel helper session",
                .Description = "Launch a focused helper session inside this project alongside ongoing work.",
                .Scope = SessionScopeKind.Project,
                .Safety = SessionSafetyKind.Routine,
                .IsBuiltIn = True,
                .PromptTemplate = "Act as a focused helper session in project {repoKey} ({repoPath}). {customPrompt}"
            }
        }

        If Not scope.HasValue Then
            Return all
        End If

        Dim filtered As New List(Of SessionPreset)()
        For Each p In all
            If p.Scope = scope.Value Then filtered.Add(p)
        Next
        Return filtered
    End Function

    Public Shared Function GetPresets(scope As SessionScopeKind, Optional projectKey As String = "", Optional portfolioRoot As String = Nothing) As List(Of SessionPreset)
        Dim result As New List(Of SessionPreset)()
        result.AddRange(GetBuiltInPresets(scope))

        Dim catalog = LoadCustomCatalog(portfolioRoot)
        If catalog.GlobalPresets IsNot Nothing Then
            For Each p In catalog.GlobalPresets
                If p IsNot Nothing AndAlso p.Scope = scope Then
                    result.Add(p.Clone())
                End If
            Next
        End If

        Dim trimmedProject = If(projectKey, "").Trim()
        If trimmedProject.Length > 0 AndAlso catalog.ProjectPresets IsNot Nothing Then
            Dim projectList As List(Of SessionPreset) = Nothing
            If catalog.ProjectPresets.TryGetValue(trimmedProject, projectList) AndAlso projectList IsNot Nothing Then
                For Each p In projectList
                    If p IsNot Nothing AndAlso p.Scope = scope Then
                        result.Add(p.Clone())
                    End If
                Next
            End If
        End If

        Return result
    End Function

    Public Shared Function GetPresetById(presetId As String, Optional projectKey As String = "", Optional portfolioRoot As String = Nothing) As SessionPreset
        If String.IsNullOrWhiteSpace(presetId) Then Return Nothing
        Dim targetId = presetId.Trim()

        For Each builtIn In GetBuiltInPresets()
            If String.Equals(builtIn.Id, targetId, StringComparison.OrdinalIgnoreCase) Then
                Return builtIn
            End If
        Next

        Dim catalog = LoadCustomCatalog(portfolioRoot)
        Dim trimmedProject = If(projectKey, "").Trim()
        If trimmedProject.Length > 0 AndAlso catalog.ProjectPresets IsNot Nothing Then
            Dim projectList As List(Of SessionPreset) = Nothing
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

    Public Shared Function LoadCustomCatalog(Optional portfolioRoot As String = Nothing) As SessionPresetCatalog
        SyncLock StoreLock
            Return LoadCustomCatalogCore(GetStorePath(portfolioRoot))
        End SyncLock
    End Function

    Public Shared Sub SaveCustomCatalog(catalog As SessionPresetCatalog, Optional portfolioRoot As String = Nothing)
        If catalog Is Nothing Then Throw New ArgumentNullException(NameOf(catalog))
        SyncLock StoreLock
            SaveCustomCatalogCore(GetStorePath(portfolioRoot), catalog)
        End SyncLock
    End Sub

    Public Shared Function SaveCustomPreset(preset As SessionPreset, Optional projectKey As String = "", Optional portfolioRoot As String = Nothing) As SessionPreset
        If preset Is Nothing Then Throw New ArgumentNullException(NameOf(preset))
        Dim targetProject = If(String.IsNullOrWhiteSpace(projectKey), If(preset.ProjectKey, ""), projectKey).Trim()
        Dim normalized = NormalizeCustomPreset(preset, targetProject)
        If IsBuiltInId(normalized.Id) Then
            Throw New InvalidOperationException($"Cannot overwrite built-in preset '{normalized.Id}'.")
        End If

        SessionCommandBuilder.AssertNoCredentialTokens(normalized.PromptTemplate, "prompt template")
        SessionCommandBuilder.AssertNoCredentialTokens(normalized.SlashCommand, "slash command")
        SessionCommandBuilder.AssertNoCredentialTokens(normalized.DefaultModel, "default model")
        SessionCommandBuilder.AssertNoCredentialTokens(normalized.DefaultEffort, "default effort")

        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim catalog = LoadCustomCatalogCore(filePath)
            Dim targetList As List(Of SessionPreset)
            If targetProject.Length = 0 Then
                If catalog.GlobalPresets Is Nothing Then catalog.GlobalPresets = New List(Of SessionPreset)()
                targetList = catalog.GlobalPresets
            Else
                If catalog.ProjectPresets Is Nothing Then
                    catalog.ProjectPresets = New Dictionary(Of String, List(Of SessionPreset))(StringComparer.OrdinalIgnoreCase)
                End If
                If Not catalog.ProjectPresets.TryGetValue(targetProject, targetList) OrElse targetList Is Nothing Then
                    targetList = New List(Of SessionPreset)()
                    catalog.ProjectPresets(targetProject) = targetList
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
                targetList(existingIndex) = normalized
            Else
                targetList.Add(normalized)
            End If

            SaveCustomCatalogCore(filePath, catalog)
        End SyncLock

        Return normalized.Clone()
    End Function

    Public Shared Function DeleteCustomPreset(presetId As String, Optional projectKey As String = "", Optional portfolioRoot As String = Nothing) As Boolean
        If String.IsNullOrWhiteSpace(presetId) Then Return False
        Dim targetId = presetId.Trim()
        If IsBuiltInId(targetId) Then
            Throw New InvalidOperationException($"Cannot delete built-in preset '{targetId}'.")
        End If

        Dim targetProject = If(projectKey, "").Trim()
        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim catalog = LoadCustomCatalogCore(filePath)
            Dim removed = False

            If targetProject.Length = 0 Then
                If catalog.GlobalPresets IsNot Nothing Then
                    removed = catalog.GlobalPresets.RemoveAll(Function(p) p IsNot Nothing AndAlso String.Equals(p.Id, targetId, StringComparison.OrdinalIgnoreCase)) > 0
                End If
            ElseIf catalog.ProjectPresets IsNot Nothing Then
                Dim projectList As List(Of SessionPreset) = Nothing
                If catalog.ProjectPresets.TryGetValue(targetProject, projectList) AndAlso projectList IsNot Nothing Then
                    removed = projectList.RemoveAll(Function(p) p IsNot Nothing AndAlso String.Equals(p.Id, targetId, StringComparison.OrdinalIgnoreCase)) > 0
                    If projectList.Count = 0 Then
                        catalog.ProjectPresets.Remove(targetProject)
                    End If
                End If
            End If

            If removed Then
                SaveCustomCatalogCore(filePath, catalog)
            End If
            Return removed
        End SyncLock
    End Function

    Public Shared Function NormalizeCustomPreset(preset As SessionPreset, Optional projectKey As String = "") As SessionPreset
        If preset Is Nothing Then Throw New ArgumentNullException(NameOf(preset))
        Dim name = If(preset.Name, "").Trim()
        If name.Length = 0 Then
            Throw New ArgumentException("Preset name cannot be empty.", NameOf(preset))
        End If

        Dim effectiveProject = If(String.IsNullOrWhiteSpace(projectKey), If(preset.ProjectKey, ""), projectKey).Trim()
        Dim id = If(preset.Id, "").Trim()
        If id.Length = 0 Then
            Dim slug = SlugCleanupRegex.Replace(name.ToLowerInvariant(), "-").Trim("-"c)
            If slug.Length = 0 Then slug = "preset"
            Dim prefix = If(effectiveProject.Length = 0, "custom-global-", "custom-" & SlugCleanupRegex.Replace(effectiveProject.ToLowerInvariant(), "-").Trim("-"c) & "-")
            id = prefix & slug
        End If

        Return New SessionPreset With {
            .Id = id,
            .Name = name,
            .Description = If(preset.Description, "").Trim(),
            .Scope = preset.Scope,
            .Safety = preset.Safety,
            .IsBuiltIn = False,
            .ProjectKey = effectiveProject,
            .PromptTemplate = If(preset.PromptTemplate, "").Trim(),
            .SlashCommand = If(preset.SlashCommand, "").Trim(),
            .DefaultRuntime = preset.DefaultRuntime,
            .DefaultModel = If(preset.DefaultModel, "").Trim(),
            .DefaultEffort = If(preset.DefaultEffort, "").Trim(),
            .RequiresCustomPrompt = preset.RequiresCustomPrompt,
            .UpdatedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
        }
    End Function

    Private Shared Function LoadCustomCatalogCore(filePath As String) As SessionPresetCatalog
        Dim result As New SessionPresetCatalog With {
            .SchemaVersion = CurrentSchemaVersion,
            .GlobalPresets = New List(Of SessionPreset)(),
            .ProjectPresets = New Dictionary(Of String, List(Of SessionPreset))(StringComparer.OrdinalIgnoreCase)
        }

        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then
            Return result
        End If

        Try
            Dim json = FileDoCli.ReadAllText(filePath)
            If String.IsNullOrWhiteSpace(json) Then Return result
            Dim parsed = JsonSerializer.Deserialize(Of SessionPresetCatalog)(json, JsonOptions)
            If parsed Is Nothing Then Return result

            result.SchemaVersion = If(parsed.SchemaVersion > 0, parsed.SchemaVersion, CurrentSchemaVersion)
            If parsed.GlobalPresets IsNot Nothing Then
                For Each p In parsed.GlobalPresets
                    If p Is Nothing OrElse String.IsNullOrWhiteSpace(p.Id) OrElse IsBuiltInId(p.Id) Then Continue For
                    Dim copy = p.Clone()
                    copy.IsBuiltIn = False
                    copy.ProjectKey = ""
                    result.GlobalPresets.Add(copy)
                Next
            End If

            If parsed.ProjectPresets IsNot Nothing Then
                For Each kv As KeyValuePair(Of String, List(Of SessionPreset)) In parsed.ProjectPresets
                    If String.IsNullOrWhiteSpace(kv.Key) OrElse kv.Value Is Nothing Then Continue For
                    Dim cleanedKey = kv.Key.Trim()
                    Dim items As New List(Of SessionPreset)()
                    For Each p In kv.Value
                        If p Is Nothing OrElse String.IsNullOrWhiteSpace(p.Id) OrElse IsBuiltInId(p.Id) Then Continue For
                        Dim copy = p.Clone()
                        copy.IsBuiltIn = False
                        copy.ProjectKey = cleanedKey
                        items.Add(copy)
                    Next
                    If items.Count > 0 Then
                        result.ProjectPresets(cleanedKey) = items
                    End If
                Next
            End If
        Catch
            ' Corrupt or unreadable file falls back cleanly to empty custom catalog; built-ins stay available.
        End Try

        Return result
    End Function

    Private Shared Sub SaveCustomCatalogCore(filePath As String, catalog As SessionPresetCatalog)
        If String.IsNullOrWhiteSpace(filePath) OrElse catalog Is Nothing Then Return

        Dim dir = Path.GetDirectoryName(filePath)
        If Not String.IsNullOrEmpty(dir) AndAlso Not Directory.Exists(dir) Then
            FileDoCli.CreateDirectory(dir, permanent:=True)
        End If

        Dim sanitized As New SessionPresetCatalog With {
            .SchemaVersion = CurrentSchemaVersion,
            .GlobalPresets = New List(Of SessionPreset)(),
            .ProjectPresets = New Dictionary(Of String, List(Of SessionPreset))(StringComparer.OrdinalIgnoreCase)
        }

        If catalog.GlobalPresets IsNot Nothing Then
            For Each p In catalog.GlobalPresets
                If p Is Nothing OrElse String.IsNullOrWhiteSpace(p.Id) OrElse IsBuiltInId(p.Id) Then Continue For
                Dim copy = p.Clone()
                copy.IsBuiltIn = False
                copy.ProjectKey = ""
                sanitized.GlobalPresets.Add(copy)
            Next
        End If

        If catalog.ProjectPresets IsNot Nothing Then
            For Each kv As KeyValuePair(Of String, List(Of SessionPreset)) In catalog.ProjectPresets
                If String.IsNullOrWhiteSpace(kv.Key) OrElse kv.Value Is Nothing Then Continue For
                Dim cleanedKey = kv.Key.Trim()
                Dim items As New List(Of SessionPreset)()
                For Each p In kv.Value
                    If p Is Nothing OrElse String.IsNullOrWhiteSpace(p.Id) OrElse IsBuiltInId(p.Id) Then Continue For
                    Dim copy = p.Clone()
                    copy.IsBuiltIn = False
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
