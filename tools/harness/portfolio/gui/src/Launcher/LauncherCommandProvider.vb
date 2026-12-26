Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq
Imports System.Threading

''' <summary>
''' Decoupled descriptor for a runnable Build &amp; Run Launcher command or custom preset.
''' Intentionally carries zero coupling to the Command Palette layer so any host can consume it.
''' </summary>
Public Class LauncherCommandDescriptor
    Public Property Id As String = ""
    Public Property ActionId As String = ""
    Public Property RepoKey As String = ""
    Public Property RepoPath As String = ""
    Public Property Title As String = ""
    Public Property Subtitle As String = ""
    Public Property Category As LauncherCategory = LauncherCategory.ProjectScripts
    Public Property CategoryName As String = ""
    Public Property CommandLine As String = ""
    Public Property ResourceNeed As LauncherResourceNeed = LauncherResourceNeed.None
    Public Property IsCustomPreset As Boolean = False
    Public Property PresetId As String = ""
    Public Property RequireConfirmation As Boolean = False
    Public Property ConfirmationReason As String = ""
    Public Property Keywords As New List(Of String)()
    Public Property Action As LauncherAction = Nothing

    Public Function Clone() As LauncherCommandDescriptor
        Dim copy As New LauncherCommandDescriptor With {
            .Id = If(Id, ""),
            .ActionId = If(ActionId, ""),
            .RepoKey = If(RepoKey, ""),
            .RepoPath = If(RepoPath, ""),
            .Title = If(Title, ""),
            .Subtitle = If(Subtitle, ""),
            .Category = Category,
            .CategoryName = If(CategoryName, ""),
            .CommandLine = If(CommandLine, ""),
            .ResourceNeed = ResourceNeed,
            .IsCustomPreset = IsCustomPreset,
            .PresetId = If(PresetId, ""),
            .RequireConfirmation = RequireConfirmation,
            .ConfirmationReason = If(ConfirmationReason, ""),
            .Keywords = New List(Of String)(),
            .Action = If(Action IsNot Nothing, Action.Clone(), Nothing)
        }
        If Keywords IsNot Nothing Then
            copy.Keywords.AddRange(Keywords)
        End If
        Return copy
    End Function
End Class

''' <summary>
''' Optional overrides and gating flags supplied when executing a launcher command through the facade.
''' </summary>
Public Class LauncherCommandRunOptions
    Public Property RepoPath As String = ""
    Public Property PortfolioRoot As String = Nothing
    Public Property ExtraFlags As String = ""
    Public Property TargetDeviceOverride As String = ""
    Public Property FlavorOverride As String = ""
    Public Property Resolution As LauncherConflictResolution = LauncherConflictResolution.None
    Public Property ConfirmedDestructive As Boolean = False
    Public Property PreferDeckHost As Boolean = False
    Public Property SaveHistory As Boolean = True
End Class

''' <summary>
''' Result of asking LauncherCommandProvider to execute a command.
''' Reports safety-confirmation requirements and resource conflicts without forcing bypasses.
''' </summary>
Public Class LauncherCommandRunOutcome
    Public Property CommandId As String = ""
    Public Property Started As Boolean = False
    Public Property RequiresConfirmation As Boolean = False
    Public Property ConfirmationReason As String = ""
    Public Property HasResourceConflict As Boolean = False
    Public Property Conflict As LauncherConflictInfo = Nothing
    Public Property Result As LauncherRunResult = Nothing
    Public Property Message As String = ""
End Class

''' <summary>
''' Clean read/run facade over LauncherDiscoveryService, LauncherPresetStore, LauncherSafetyClassifier,
''' LauncherResourceCoordinator, and LauncherExecutionService. Designed for host consumers (such as
''' the Command Palette integration) without coupling the launcher subsystem to any palette types.
''' </summary>
Public NotInheritable Class LauncherCommandProvider
    Private Shared ReadOnly DefaultLock As New Object()
    Private Shared _defaultInstance As LauncherCommandProvider = Nothing

    Private ReadOnly _executionService As LauncherExecutionService
    Private ReadOnly _coordinator As LauncherResourceCoordinator
    Private ReadOnly _portfolioRoot As String
    Private ReadOnly _harnessRoot As String

    Public Shared ReadOnly Property DefaultInstance As LauncherCommandProvider
        Get
            SyncLock DefaultLock
                If _defaultInstance Is Nothing Then
                    _defaultInstance = New LauncherCommandProvider()
                End If
                Return _defaultInstance
            End SyncLock
        End Get
    End Property

    Public Sub New(
        Optional executionService As LauncherExecutionService = Nothing,
        Optional coordinator As LauncherResourceCoordinator = Nothing,
        Optional portfolioRoot As String = Nothing,
        Optional harnessRoot As String = Nothing)

        _coordinator = If(coordinator, LauncherResourceCoordinator.DefaultInstance)
        _executionService = If(executionService, New LauncherExecutionService(_coordinator))
        _portfolioRoot = If(String.IsNullOrWhiteSpace(portfolioRoot), Nothing, portfolioRoot.Trim())
        _harnessRoot = If(String.IsNullOrWhiteSpace(harnessRoot), Nothing, harnessRoot.Trim())
    End Sub

    Public Function GetCommandsForProject(
        repoKey As String,
        repoPath As String,
        Optional includePresets As Boolean = True) As List(Of LauncherCommandDescriptor)

        Dim results As New List(Of LauncherCommandDescriptor)()
        Dim cleanRepo = If(repoKey, "").Trim()
        Dim cleanPath = If(repoPath, "").Trim()
        If cleanRepo.Length = 0 OrElse cleanPath.Length = 0 Then Return results

        Dim seenActionIds As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

        Dim grouped = LauncherDiscoveryService.DiscoverGrouped(cleanRepo, cleanPath, _harnessRoot, includeCustomPresets:=False)
        If grouped IsNot Nothing Then
            For Each cat In LauncherCategoryMetadata.GetOrderedCategories()
                Dim bucket As List(Of LauncherAction) = Nothing
                If Not grouped.TryGetValue(cat, bucket) OrElse bucket Is Nothing Then Continue For
                For Each action In bucket
                    AddDescriptorIfSafe(results, seenActionIds, cleanRepo, cleanPath, action)
                Next
            Next
        End If

        If includePresets Then
            Dim presets = LauncherPresetStore.GetPresets(cleanRepo, _portfolioRoot)
            If presets IsNot Nothing Then
                For Each preset In presets
                    If preset Is Nothing Then Continue For
                    Dim action = preset.ToLauncherAction(cleanRepo, cleanPath)
                    AddDescriptorIfSafe(results, seenActionIds, cleanRepo, cleanPath, action)
                Next
            End If
        End If

        Return results
    End Function

    Public Function FindCommand(
        repoKey As String,
        repoPath As String,
        commandOrActionId As String,
        Optional includePresets As Boolean = True) As LauncherCommandDescriptor

        Dim target = If(commandOrActionId, "").Trim()
        If target.Length = 0 Then Return Nothing

        For Each cmd In GetCommandsForProject(repoKey, repoPath, includePresets)
            If String.Equals(cmd.Id, target, StringComparison.OrdinalIgnoreCase) OrElse
               String.Equals(cmd.ActionId, target, StringComparison.OrdinalIgnoreCase) Then
                Return cmd
            End If
        Next
        Return Nothing
    End Function

    Public Async Function RunCommand(
        command As LauncherCommandDescriptor,
        Optional options As LauncherCommandRunOptions = Nothing,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of LauncherCommandRunOutcome)

        Dim opts = If(options, New LauncherCommandRunOptions())
        Dim outcome As New LauncherCommandRunOutcome With {
            .CommandId = If(command IsNot Nothing, If(command.Id, ""), "")
        }

        If command Is Nothing OrElse command.Action Is Nothing Then
            outcome.Message = "Launcher command is missing."
            Return outcome
        End If

        Dim effective As LauncherAction
        Try
            effective = FormBuildLauncher.BuildEffectiveAction(
                command.Action,
                opts.ExtraFlags,
                opts.TargetDeviceOverride,
                opts.FlavorOverride)
        Catch ex As Exception
            outcome.Message = ex.Message
            Return outcome
        End Try

        If effective Is Nothing Then
            outcome.Message = "Launcher action could not be prepared."
            Return outcome
        End If

        Dim assessment = LauncherSafetyClassifier.ClassifyAction(effective)
        If assessment.RequiresConfirmation AndAlso Not opts.ConfirmedDestructive Then
            outcome.RequiresConfirmation = True
            outcome.ConfirmationReason = If(assessment.Reason, "")
            outcome.Message = "Confirmation is required before running this command."
            Return outcome
        End If

        If effective.ResourceNeed <> LauncherResourceNeed.None AndAlso opts.Resolution = LauncherConflictResolution.None Then
            Dim conflict = _coordinator.InspectConflict(effective)
            If conflict IsNot Nothing AndAlso conflict.HasConflict Then
                outcome.HasResourceConflict = True
                outcome.Conflict = conflict
                outcome.Message = If(conflict.Message, "Required resource slot is busy.")
                Return outcome
            End If
        End If

        Dim resolvedRepoPath = If(Not String.IsNullOrWhiteSpace(opts.RepoPath), opts.RepoPath.Trim(), If(command.RepoPath, "").Trim())
        Dim resolvedPortfolioRoot = If(Not String.IsNullOrWhiteSpace(opts.PortfolioRoot), opts.PortfolioRoot.Trim(), _portfolioRoot)

        Dim request As New LauncherRunRequest With {
            .Action = effective,
            .RepoPath = resolvedRepoPath,
            .PortfolioRoot = resolvedPortfolioRoot,
            .Resolution = opts.Resolution,
            .PreferDeckHost = opts.PreferDeckHost,
            .SaveHistory = opts.SaveHistory
        }

        Dim result = Await _executionService.RunAsync(request, cancellationToken).ConfigureAwait(False)
        outcome.Started = True
        outcome.Result = result
        outcome.Message = If(result IsNot Nothing, If(result.Message, ""), "")
        Return outcome
    End Function

    Public Async Function RunCommand(
        repoKey As String,
        repoPath As String,
        commandOrActionId As String,
        Optional options As LauncherCommandRunOptions = Nothing,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of LauncherCommandRunOutcome)

        Dim descriptor = FindCommand(repoKey, repoPath, commandOrActionId, includePresets:=True)
        If descriptor Is Nothing Then
            Return New LauncherCommandRunOutcome With {
                .CommandId = If(commandOrActionId, "").Trim(),
                .Started = False,
                .Message = $"Launcher command '{commandOrActionId}' was not found for project '{repoKey}'."
            }
        End If
        Return Await RunCommand(descriptor, options, cancellationToken).ConfigureAwait(False)
    End Function

    Public Shared Function BuildDrawerRunRecord(
        repoKey As String,
        repoPath As String,
        entry As ProjectScriptEntry,
        action As LauncherAction,
        runId As String,
        verdict As LauncherRunVerdict,
        exitCode As Integer?,
        startedUtc As DateTimeOffset,
        endedUtc As DateTimeOffset) As LauncherRunRecord

        Dim duration = Math.Max(0.0, (endedUtc - startedUtc).TotalSeconds)
        Dim effectiveActionId = If(action IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(action.Id), action.Id, If(entry IsNot Nothing, entry.Id, ""))
        Dim effectiveName = If(action IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(action.Name), action.Name, If(entry IsNot Nothing, entry.Name, ""))
        Dim effectiveCmd = If(entry IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(entry.CommandLine), entry.CommandLine, If(action IsNot Nothing, action.CommandLine, ""))
        Dim effectiveWorkDir = If(entry IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(entry.WorkingDirectory), entry.WorkingDirectory, If(action IsNot Nothing, action.WorkingDirectory, repoPath))
        Dim cleanRepoPath = If(repoPath, "").Trim()

        Return New LauncherRunRecord With {
            .RunId = If(runId, "").Trim(),
            .RepoKey = If(repoKey, "").Trim(),
            .RepoPath = cleanRepoPath,
            .ActionId = If(effectiveActionId, "").Trim(),
            .PresetId = If(action IsNot Nothing, If(action.PresetId, ""), ""),
            .ActionName = If(effectiveName, "").Trim(),
            .Category = If(action IsNot Nothing, action.Category, LauncherCategory.ProjectScripts),
            .CommandLine = If(effectiveCmd, "").Trim(),
            .WorkingDirectory = If(effectiveWorkDir, "").Trim(),
            .ResourceNeed = If(action IsNot Nothing, action.ResourceNeed, LauncherResourceNeed.None),
            .TargetDevice = If(action IsNot Nothing, If(action.TargetDevice, ""), ""),
            .Flavor = If(action IsNot Nothing, If(action.Flavor, ""), ""),
            .Verdict = verdict,
            .ExitCode = exitCode,
            .StartedAtUtc = startedUtc.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture),
            .EndedAtUtc = endedUtc.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture),
            .DurationSeconds = duration,
            .OutputDirHint = If(action IsNot Nothing, If(action.OutputDirHint, ""), "")
        }
    End Function

    Private Shared Sub AddDescriptorIfSafe(
        results As List(Of LauncherCommandDescriptor),
        seenActionIds As HashSet(Of String),
        repoKey As String,
        repoPath As String,
        action As LauncherAction)

        If action Is Nothing Then Return
        Dim copy = action.Clone()
        copy.RepoKey = repoKey
        LauncherSafetyClassifier.ApplyToAction(copy)

        Dim actionId = If(Not String.IsNullOrWhiteSpace(copy.Id), copy.Id.Trim(), If(copy.Name, "").Trim())
        If actionId.Length = 0 OrElse Not seenActionIds.Add(actionId) Then Return

        Dim categoryName = If(copy.IsCustomPreset, "Custom Presets", LauncherCategoryMetadata.GetDisplayName(copy.Category))
        Dim title = If(Not String.IsNullOrWhiteSpace(copy.Name), copy.Name.Trim(), actionId)
        Dim descText = If(copy.Description, "").Trim()
        Dim subtitle = If(descText.Length > 0, $"{repoKey} - {categoryName} - {descText}", $"{repoKey} - {categoryName}")
        Dim commandLine = LauncherExecutionService.ResolveCommandLine(copy)

        If LauncherCategoryMetadata.ContainsCredentialToken(title) OrElse
           LauncherCategoryMetadata.ContainsCredentialToken(subtitle) OrElse
           LauncherCategoryMetadata.ContainsCredentialToken(commandLine) Then
            Return
        End If

        Dim descriptor As New LauncherCommandDescriptor With {
            .Id = $"launcher:{repoKey}:{actionId}",
            .ActionId = actionId,
            .RepoKey = repoKey,
            .RepoPath = repoPath,
            .Title = title,
            .Subtitle = subtitle,
            .Category = copy.Category,
            .CategoryName = categoryName,
            .CommandLine = commandLine,
            .ResourceNeed = copy.ResourceNeed,
            .IsCustomPreset = copy.IsCustomPreset,
            .PresetId = If(copy.PresetId, "").Trim(),
            .RequireConfirmation = copy.RequireConfirmation,
            .ConfirmationReason = If(copy.ConfirmationReason, "").Trim(),
            .Action = copy
        }
        descriptor.Keywords.Add(repoKey)
        descriptor.Keywords.Add(copy.Category.ToString())
        descriptor.Keywords.Add(categoryName)
        If Not String.IsNullOrWhiteSpace(copy.SourceKind) Then descriptor.Keywords.Add(copy.SourceKind.Trim())
        If copy.IsCustomPreset Then descriptor.Keywords.Add("preset")
        results.Add(descriptor)
    End Sub
End Class
