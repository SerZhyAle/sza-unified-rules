Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Threading

''' <summary>
''' Parameterized input payload supplied by the Guided Skill Launch Card or caller to SkillLaunchService.
''' Carries zero credentials.
''' </summary>
Public Class SkillLaunchRequest
    Public Property SkillId As String = ""
    Public Property FieldValues As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
    Public Property RepoKey As String = ""
    Public Property RepoPath As String = ""
    Public Property TicketId As String = ""
    Public Property TicketTitle As String = ""
    Public Property Remarks As String = ""
    Public Property Runtime As SessionRuntimeKind = SessionRuntimeKind.Claude
    Public Property ModelOverride As String = ""
    Public Property EffortOverride As String = ""
    Public Property PreferExternalTerminal As Boolean = False
    Public Property ExplicitConfirmed As Boolean = False
    Public Property HoldRobots As Boolean? = Nothing

    Public Function GetFieldValue(key As String) As String
        If String.IsNullOrWhiteSpace(key) Then Return ""
        Dim k = key.Trim()
        If FieldValues IsNot Nothing Then
            Dim val As String = Nothing
            If FieldValues.TryGetValue(k, val) AndAlso Not String.IsNullOrWhiteSpace(val) Then
                Return val.Trim()
            End If
            For Each kv As KeyValuePair(Of String, String) In FieldValues
                If String.Equals(kv.Key, k, StringComparison.OrdinalIgnoreCase) AndAlso Not String.IsNullOrWhiteSpace(kv.Value) Then
                    Return kv.Value.Trim()
                End If
            Next
        End If

        Select Case k.ToLowerInvariant()
            Case "project", "repokey"
                Return If(RepoKey, "").Trim()
            Case "ticket", "ticketid"
                Return If(TicketId, "").Trim()
            Case "remarks", "prompt"
                Return If(Remarks, "").Trim()
            Case "runtime"
                Return Runtime.ToString()
            Case Else
                Return ""
        End Select
    End Function

    Public Function Clone() As SkillLaunchRequest
        Dim copy As New SkillLaunchRequest With {
            .SkillId = If(SkillId, ""),
            .FieldValues = New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase),
            .RepoKey = If(RepoKey, ""),
            .RepoPath = If(RepoPath, ""),
            .TicketId = If(TicketId, ""),
            .TicketTitle = If(TicketTitle, ""),
            .Remarks = If(Remarks, ""),
            .Runtime = Runtime,
            .ModelOverride = If(ModelOverride, ""),
            .EffortOverride = If(EffortOverride, ""),
            .PreferExternalTerminal = PreferExternalTerminal,
            .ExplicitConfirmed = ExplicitConfirmed,
            .HoldRobots = HoldRobots
        }
        If FieldValues IsNot Nothing Then
            For Each kv As KeyValuePair(Of String, String) In FieldValues
                copy.FieldValues(kv.Key) = If(kv.Value, "")
            Next
        End If
        Return copy
    End Function
End Class

''' <summary>
''' Honest availability evaluation for a workflow skill, keeping unavailable rows visible with muted explanations.
''' </summary>
Public Class SkillAvailabilityResult
    Public Property IsAvailable As Boolean = True
    Public Property MutedReason As String = ""
    Public Property DiagnosticDetails As New List(Of String)()
    Public Property SuggestedRuntime As SessionRuntimeKind? = Nothing
    Public Property SuggestedProviderLabel As String = ""
    Public Property ActiveWorkerCount As Integer = 0
    Public Property PreflightReport As SessionPreflightReport = Nothing

    Public Function Clone() As SkillAvailabilityResult
        Dim copy As New SkillAvailabilityResult With {
            .IsAvailable = IsAvailable,
            .MutedReason = If(MutedReason, ""),
            .DiagnosticDetails = New List(Of String)(),
            .SuggestedRuntime = SuggestedRuntime,
            .SuggestedProviderLabel = If(SuggestedProviderLabel, ""),
            .ActiveWorkerCount = ActiveWorkerCount,
            .PreflightReport = If(PreflightReport IsNot Nothing, PreflightReport.Clone(), Nothing)
        }
        If DiagnosticDetails IsNot Nothing Then
            copy.DiagnosticDetails.AddRange(DiagnosticDetails)
        End If
        Return copy
    End Function
End Class

''' <summary>
''' Plain-language pre-launch preview shown inside the Guided Skill Launch Card before execution.
''' </summary>
Public Class SkillLaunchPreview
    Public Property SkillId As String = ""
    Public Property SkillTitle As String = ""
    Public Property TargetSummary As String = ""
    Public Property RuntimeSummary As String = ""
    Public Property DestinationHostId As String = ""
    Public Property DestinationLabel As String = ""
    Public Property IsEmbeddedDestination As Boolean = False
    Public Property EffectSummary As String = ""
    Public Property FullPreviewText As String = ""
    Public Property CommandLinePreview As String = ""
    Public Property SafetyKind As PaletteSafetyKind = PaletteSafetyKind.Routine
    Public Property RequiresExplicitConfirmation As Boolean = False
    Public Property SafetyWarningBanner As String = ""
    Public Property MissingRequiredFields As New List(Of String)()
    Public Property Availability As SkillAvailabilityResult = New SkillAvailabilityResult()
    Public Property CanLaunchNow As Boolean = False

    Public Function Clone() As SkillLaunchPreview
        Dim copy As New SkillLaunchPreview With {
            .SkillId = If(SkillId, ""),
            .SkillTitle = If(SkillTitle, ""),
            .TargetSummary = If(TargetSummary, ""),
            .RuntimeSummary = If(RuntimeSummary, ""),
            .DestinationHostId = If(DestinationHostId, ""),
            .DestinationLabel = If(DestinationLabel, ""),
            .IsEmbeddedDestination = IsEmbeddedDestination,
            .EffectSummary = If(EffectSummary, ""),
            .FullPreviewText = If(FullPreviewText, ""),
            .CommandLinePreview = If(CommandLinePreview, ""),
            .SafetyKind = SafetyKind,
            .RequiresExplicitConfirmation = RequiresExplicitConfirmation,
            .SafetyWarningBanner = If(SafetyWarningBanner, ""),
            .MissingRequiredFields = New List(Of String)(),
            .Availability = If(Availability IsNot Nothing, Availability.Clone(), New SkillAvailabilityResult()),
            .CanLaunchNow = CanLaunchNow
        }
        If MissingRequiredFields IsNot Nothing Then
            copy.MissingRequiredFields.AddRange(MissingRequiredFields)
        End If
        Return copy
    End Function
End Class

''' <summary>
''' Result of attempting to launch a guided workflow skill via SkillLaunchService.
''' </summary>
Public Class SkillLaunchOutcome
    Public Property Launched As Boolean = False
    Public Property RefusedBySafetyGuard As Boolean = False
    Public Property RefusedAsUnavailable As Boolean = False
    Public Property RefusedByValidation As Boolean = False
    Public Property ErrorMessage As String = ""
    Public Property HostId As String = ""
    Public Property HostDisplayName As String = ""
    Public Property UsedEmbeddedHost As Boolean = False
    Public Property RecordedInRecent As Boolean = False
    Public Property Preview As SkillLaunchPreview = Nothing
    Public Property SessionResult As SessionLauncherResult = Nothing
    Public Property VoiceTranscript As String = ""

    Public Function Clone() As SkillLaunchOutcome
        Return New SkillLaunchOutcome With {
            .Launched = Launched,
            .RefusedBySafetyGuard = RefusedBySafetyGuard,
            .RefusedAsUnavailable = RefusedAsUnavailable,
            .RefusedByValidation = RefusedByValidation,
            .ErrorMessage = If(ErrorMessage, ""),
            .HostId = If(HostId, ""),
            .HostDisplayName = If(HostDisplayName, ""),
            .UsedEmbeddedHost = UsedEmbeddedHost,
            .RecordedInRecent = RecordedInRecent,
            .Preview = If(Preview IsNot Nothing, Preview.Clone(), Nothing),
            .SessionResult = SessionResult,
            .VoiceTranscript = If(VoiceTranscript, "")
        }
    End Function
End Class

''' <summary>
''' Injectable dependencies for SkillLaunchService. Every member carries a live default so tests can
''' substitute hosts, preflight evaluators, voice hooks, and recent-15 recorders without side effects.
''' </summary>
Public Class SkillLaunchContext
    Public Property Catalog As SkillCatalogService = SkillCatalogService.DefaultInstance
    Public Property ReposProvider As Func(Of List(Of RepoInfo)) = Function() PortfolioState.GetRepos()
    Public Property WorkersProvider As Func(Of List(Of WorkerInfo)) = Function() PortfolioState.GetActiveWorkers()
    Public Property PreflightOptions As SessionPreflightOptions = Nothing
    Public Property PreflightEvaluator As Func(Of SessionLaunchRequest, SessionPreset, SessionPreflightOptions, CancellationToken, Task(Of SessionPreflightReport)) =
        Function(req, preset, opts, ct) SessionPreflightService.EvaluateAsync(req, preset, opts, ct)
    Public Property HostResolver As Func(Of Boolean, ISessionHostAdapter) =
        Function(preferExternal) SessionHostRegistry.GetDefaultHost(preferExternal:=preferExternal)
    Public Property SessionRegistry As SessionRegistry = SessionRegistry.DefaultInstance
    Public Property SessionExecutor As Func(Of SessionLaunchRequest, SessionPreset, Boolean?, Boolean, SessionRegistry, ISessionHostAdapter, SessionLauncherResult) =
        Function(req, preset, holdRobots, explicitYield, reg, host)
            Return SessionLauncher.ExecuteLaunch(req, preset, holdRobots, explicitYield, reg, Nothing, Nothing, Nothing, host)
        End Function
    Public Property VoiceAvailableProvider As Func(Of Boolean) = Function() PaletteVoiceHooks.IsVoiceAvailable
    Public Property VoiceDictateInvoker As Func(Of IWin32Window, String, String, Task(Of Boolean)) =
        Function(owner, repoKey, ticketId) PaletteVoiceHooks.TryDictateNewTaskAsync(owner, repoKey, ticketId)
    Public Property VoiceSearchInvoker As Func(Of IWin32Window, String, Task(Of String)) =
        Function(owner, existingQuery) PaletteVoiceHooks.TrySearchByVoiceAsync(owner, existingQuery)
    Public Property RecentRecorder As Action(Of PaletteItem, String) =
        Sub(item, portfolioRoot) PaletteStateStore.RecordLaunch(item, Nothing, portfolioRoot)
    Public Property PortfolioRoot As String = Nothing
    Public Property PqScriptPath As String = Nothing
    Public Property PwshExePath As String = Nothing
End Class

''' <summary>
''' Builds plain-language launch previews, evaluates honest availability diagnostics, enforces
''' explicit one-way confirmation guardrails, routes interactive skills to Embedded Session Deck
''' by default (falling back cleanly to ExternalTerminalSessionHost), and records recent-15 launches.
''' </summary>
Public NotInheritable Class SkillLaunchService
    Private ReadOnly _context As SkillLaunchContext

    Public Sub New(Optional context As SkillLaunchContext = Nothing)
        _context = If(context, New SkillLaunchContext())
    End Sub

    Public Async Function EvaluateAvailabilityAsync(
        skill As SkillDescriptor,
        Optional request As SkillLaunchRequest = Nothing,
        Optional cancellationToken As CancellationToken = Nothing
    ) As Task(Of SkillAvailabilityResult)
        Dim result As New SkillAvailabilityResult()
        If skill Is Nothing Then
            result.IsAvailable = False
            result.MutedReason = "Workflow skill definition was not found."
            Return result
        End If

        Dim req = If(request, New SkillLaunchRequest With {.SkillId = skill.Id, .Runtime = skill.DefaultRuntime})
        AssertRequestHasNoCredentials(req)

        Dim workers = SafeGetWorkers()
        result.ActiveWorkerCount = workers.Count

        If skill.RequiresVoiceHook Then
            Dim voiceReady = False
            Try
                voiceReady = _context.VoiceAvailableProvider.Invoke()
            Catch
                voiceReady = False
            End Try
            If Not voiceReady Then
                result.IsAvailable = False
                result.MutedReason = SkillCatalogService.VoiceNotConfiguredReason
                result.DiagnosticDetails.Add("Neither PaletteVoiceHooks nor SessionVoiceInputRegistry has a registered voice handler.")
            End If
            Return result
        End If

        Dim repos = SafeGetRepos()
        If Not String.IsNullOrWhiteSpace(skill.CanonicalRepoRoleRequired) Then
            Dim roleRepo = FindRepoByRole(repos, skill.CanonicalRepoRoleRequired)
            If roleRepo Is Nothing Then
                result.IsAvailable = False
                result.MutedReason = $"No registered project with role '{skill.CanonicalRepoRoleRequired}' was found for this workflow."
                result.DiagnosticDetails.Add("Register the canon repository before running consolidation.")
                Return result
            End If
        End If

        Dim effectiveRepo = ResolveRepo(skill, req, repos)
        If effectiveRepo Is Nothing AndAlso IsProjectRequired(skill) Then
            result.DiagnosticDetails.Add("Select a target project to check CLI and provider readiness.")
            Return result
        End If

        Dim runtime = ResolveEffectiveRuntime(skill, req)
        Dim sessionReq = BuildSessionRequest(skill, req, effectiveRepo, runtime)
        Dim preset = BuildSessionPreset(skill, req, runtime)

        Dim report As SessionPreflightReport = Nothing
        Try
            If _context.PreflightEvaluator IsNot Nothing Then
                report = Await _context.PreflightEvaluator(sessionReq, preset, _context.PreflightOptions, cancellationToken).ConfigureAwait(False)
            End If
        Catch ex As Exception
            result.DiagnosticDetails.Add($"Preflight check could not complete: {ex.Message}")
        End Try

        result.PreflightReport = report
        If report Is Nothing Then Return result

        If report.SuggestedRuntime.HasValue Then
            result.SuggestedRuntime = report.SuggestedRuntime
            result.SuggestedProviderLabel = If(Not String.IsNullOrWhiteSpace(report.SuggestedProviderLabel),
                                               report.SuggestedProviderLabel,
                                               SessionRuntimeMetadata.GetDisplayName(report.SuggestedRuntime.Value))
        End If

        If report.Findings IsNot Nothing Then
            For Each finding In report.Findings
                If finding Is Nothing Then Continue For
                If finding.Kind = SessionPreflightIssueKind.CliUnavailable Then
                    result.IsAvailable = False
                    result.MutedReason = FormatUnavailableReason(finding.Title, finding.Detail, result.SuggestedProviderLabel)
                    result.DiagnosticDetails.Add(finding.Detail)
                ElseIf finding.Kind = SessionPreflightIssueKind.ProviderRateLimit OrElse
                       finding.Kind = SessionPreflightIssueKind.ProviderWeeklyReserve OrElse
                       finding.Kind = SessionPreflightIssueKind.ProviderStopped Then
                    If finding.Severity <> SessionPreflightSeverity.Info Then
                        result.IsAvailable = False
                        If String.IsNullOrWhiteSpace(result.MutedReason) Then
                            result.MutedReason = FormatUnavailableReason(finding.Title, finding.Detail, result.SuggestedProviderLabel)
                        End If
                    End If
                    result.DiagnosticDetails.Add(finding.Detail)
                ElseIf finding.Kind = SessionPreflightIssueKind.WorkerConflict OrElse
                       finding.Kind = SessionPreflightIssueKind.TicketLeaseConflict OrElse
                       finding.Kind = SessionPreflightIssueKind.ActiveSessionConflict Then
                    result.DiagnosticDetails.Add(finding.Detail)
                End If
            Next
        End If

        Return result
    End Function

    Public Async Function BuildPreviewAsync(
        request As SkillLaunchRequest,
        Optional cancellationToken As CancellationToken = Nothing
    ) As Task(Of SkillLaunchPreview)
        If request Is Nothing Then Throw New ArgumentNullException(NameOf(request))
        AssertRequestHasNoCredentials(request)

        Dim skill = ResolveSkill(request.SkillId)
        If skill Is Nothing Then
            Return New SkillLaunchPreview With {
                .SkillId = If(request.SkillId, ""),
                .SkillTitle = "Unknown Skill",
                .CanLaunchNow = False,
                .Availability = New SkillAvailabilityResult With {
                    .IsAvailable = False,
                    .MutedReason = $"Workflow skill '{request.SkillId}' was not found in the catalog."
                }
            }
        End If

        Dim availability = Await EvaluateAvailabilityAsync(skill, request, cancellationToken).ConfigureAwait(False)
        Return BuildPreview(skill, request, availability)
    End Function

    Public Function BuildPreview(
        skill As SkillDescriptor,
        request As SkillLaunchRequest,
        Optional availability As SkillAvailabilityResult = Nothing
    ) As SkillLaunchPreview
        If skill Is Nothing Then Throw New ArgumentNullException(NameOf(skill))
        If request Is Nothing Then Throw New ArgumentNullException(NameOf(request))
        AssertRequestHasNoCredentials(request)

        Dim effectiveValues = BuildEffectiveFieldMap(skill, request)
        Dim repos = SafeGetRepos()
        Dim repo = ResolveRepo(skill, request, repos)
        Dim runtime = ResolveEffectiveRuntime(skill, request)
        Dim sessionReq = BuildSessionRequest(skill, request, repo, runtime)
        Dim preset = BuildSessionPreset(skill, request, runtime)

        Dim effectiveSafety = skill.ResolveEffectiveSafetyKind(effectiveValues)
        Dim requiresConfirm = (effectiveSafety = PaletteSafetyKind.ConfirmRequired) OrElse
                              (effectiveSafety = PaletteSafetyKind.DestructiveOneWay) OrElse
                              SessionPreflightService.RequiresOneWayConfirmation(sessionReq, preset)
        If requiresConfirm AndAlso effectiveSafety = PaletteSafetyKind.Routine Then
            effectiveSafety = PaletteSafetyKind.ConfirmRequired
        End If

        Dim warningBanner = skill.ResolveEffectiveSafetyWarning(effectiveValues)
        If requiresConfirm AndAlso String.IsNullOrWhiteSpace(warningBanner) Then
            warningBanner = "This action requires explicit owner confirmation before starting."
        End If

        Dim missing = CollectMissingRequiredFields(skill, effectiveValues, repo, request)

        Dim host = ResolveDestinationHost(request.PreferExternalTerminal)
        Dim isEmbedded = (host IsNot Nothing AndAlso host.IsEmbedded)
        Dim destHostId = If(host IsNot Nothing, host.HostId, ExternalTerminalSessionHost.DefaultHostId)
        Dim destLabel = FormatDestinationLabel(isEmbedded, request.PreferExternalTerminal)

        Dim cmdPreview = ""
        If skill.ExecutionMode <> SkillExecutionMode.VoiceCapture Then
            Try
                Dim spec = SessionCommandBuilder.Build(sessionReq, preset, _context.PqScriptPath, _context.PwshExePath)
                SessionCommandBuilder.ValidateNoCredentials(spec)
                cmdPreview = spec.DisplayCommandLine
            Catch ex As Exception
                cmdPreview = ""
            End Try
        End If

        Dim targetSummary = BuildTargetSummary(skill, repo, request, effectiveValues)
        Dim runtimeSummary = If(skill.ExecutionMode = SkillExecutionMode.VoiceCapture,
                                "Configured voice input hook",
                                SessionRuntimeMetadata.GetDisplayName(runtime))
        Dim effectSummary = BuildEffectSummary(skill, effectiveValues, effectiveSafety)
        Dim avail = If(availability, New SkillAvailabilityResult())

        Dim previewLines As New List(Of String) From {
            $"Skill: {skill.Title}",
            $"Target: {targetSummary}",
            $"Provider: {runtimeSummary}",
            $"Destination: {destLabel}",
            $"Effect: {effectSummary}"
        }
        If avail.ActiveWorkerCount > 0 Then
            previewLines.Add($"Active workers: {avail.ActiveWorkerCount.ToString(CultureInfo.InvariantCulture)}")
        End If
        If Not avail.IsAvailable AndAlso Not String.IsNullOrWhiteSpace(avail.MutedReason) Then
            previewLines.Add($"Unavailable: {avail.MutedReason}")
        End If
        If requiresConfirm AndAlso Not String.IsNullOrWhiteSpace(warningBanner) Then
            previewLines.Add($"Warning: {warningBanner}")
        End If

        Dim confirmSatisfied = (Not requiresConfirm) OrElse request.ExplicitConfirmed
        Dim canLaunch = avail.IsAvailable AndAlso missing.Count = 0 AndAlso confirmSatisfied

        Return New SkillLaunchPreview With {
            .SkillId = skill.Id,
            .SkillTitle = skill.Title,
            .TargetSummary = targetSummary,
            .RuntimeSummary = runtimeSummary,
            .DestinationHostId = destHostId,
            .DestinationLabel = destLabel,
            .IsEmbeddedDestination = isEmbedded,
            .EffectSummary = effectSummary,
            .FullPreviewText = String.Join(Environment.NewLine, previewLines),
            .CommandLinePreview = cmdPreview,
            .SafetyKind = effectiveSafety,
            .RequiresExplicitConfirmation = requiresConfirm,
            .SafetyWarningBanner = warningBanner,
            .MissingRequiredFields = missing,
            .Availability = avail.Clone(),
            .CanLaunchNow = canLaunch
        }
    End Function

    Public Async Function LaunchAsync(
        request As SkillLaunchRequest,
        Optional owner As IWin32Window = Nothing,
        Optional cancellationToken As CancellationToken = Nothing
    ) As Task(Of SkillLaunchOutcome)
        If request Is Nothing Then Throw New ArgumentNullException(NameOf(request))
        Try
            AssertRequestHasNoCredentials(request)
        Catch ex As Exception
            Return New SkillLaunchOutcome With {
                .Launched = False,
                .RefusedByValidation = True,
                .ErrorMessage = ex.Message
            }
        End Try

        Dim skill = ResolveSkill(request.SkillId)
        If skill Is Nothing Then
            Return New SkillLaunchOutcome With {
                .Launched = False,
                .RefusedByValidation = True,
                .ErrorMessage = $"Workflow skill '{request.SkillId}' was not found."
            }
        End If

        Dim availability = Await EvaluateAvailabilityAsync(skill, request, cancellationToken).ConfigureAwait(False)
        Dim preview = BuildPreview(skill, request, availability)

        ' Enforce explicit confirmation guardrail before touching any host or voice hook.
        If preview.RequiresExplicitConfirmation AndAlso Not request.ExplicitConfirmed Then
            Return New SkillLaunchOutcome With {
                .Launched = False,
                .RefusedBySafetyGuard = True,
                .ErrorMessage = If(String.IsNullOrWhiteSpace(preview.SafetyWarningBanner),
                                   "Explicit confirmation is required before running this workflow.",
                                   preview.SafetyWarningBanner),
                .Preview = preview
            }
        End If

        If preview.MissingRequiredFields.Count > 0 Then
            Return New SkillLaunchOutcome With {
                .Launched = False,
                .RefusedByValidation = True,
                .ErrorMessage = $"Missing required input: {String.Join(", ", preview.MissingRequiredFields)}.",
                .Preview = preview
            }
        End If

        If Not availability.IsAvailable Then
            Return New SkillLaunchOutcome With {
                .Launched = False,
                .RefusedAsUnavailable = True,
                .ErrorMessage = If(String.IsNullOrWhiteSpace(availability.MutedReason),
                                   "This workflow is currently unavailable.",
                                   availability.MutedReason),
                .Preview = preview
            }
        End If

        If skill.ExecutionMode = SkillExecutionMode.VoiceCapture Then
            Return Await LaunchVoiceCaptureAsync(skill, request, preview, owner).ConfigureAwait(False)
        End If

        Dim repos = SafeGetRepos()
        Dim repo = ResolveRepo(skill, request, repos)
        Dim runtime = ResolveEffectiveRuntime(skill, request)
        Dim sessionReq = BuildSessionRequest(skill, request, repo, runtime)
        Dim preset = BuildSessionPreset(skill, request, runtime)
        Dim host = ResolveDestinationHost(request.PreferExternalTerminal)

        Dim sessionResult As SessionLauncherResult
        Try
            sessionResult = _context.SessionExecutor(
                sessionReq,
                preset,
                request.HoldRobots,
                True,
                _context.SessionRegistry,
                host)
        Catch ex As Exception
            Return New SkillLaunchOutcome With {
                .Launched = False,
                .ErrorMessage = $"Skill launch failed: {ex.Message}",
                .HostId = If(host IsNot Nothing, host.HostId, ""),
                .HostDisplayName = If(host IsNot Nothing, host.DisplayName, ""),
                .UsedEmbeddedHost = (host IsNot Nothing AndAlso host.IsEmbedded),
                .Preview = preview
            }
        End Try

        If sessionResult Is Nothing OrElse Not sessionResult.Launched Then
            Return New SkillLaunchOutcome With {
                .Launched = False,
                .ErrorMessage = If(sessionResult IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(sessionResult.ErrorMessage),
                                   sessionResult.ErrorMessage,
                                   "Skill session failed to start."),
                .HostId = If(host IsNot Nothing, host.HostId, ""),
                .HostDisplayName = If(host IsNot Nothing, host.DisplayName, ""),
                .UsedEmbeddedHost = (host IsNot Nothing AndAlso host.IsEmbedded),
                .Preview = preview,
                .SessionResult = sessionResult
            }
        End If

        Dim recorded = TryRecordRecent(skill, repo, request, preview.SafetyKind, preview.SafetyWarningBanner)
        Dim effectiveHostId = If(sessionResult.LaunchResult IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(sessionResult.LaunchResult.HostId),
                                 sessionResult.LaunchResult.HostId,
                                 If(host IsNot Nothing, host.HostId, ExternalTerminalSessionHost.DefaultHostId))

        Return New SkillLaunchOutcome With {
            .Launched = True,
            .HostId = effectiveHostId,
            .HostDisplayName = If(host IsNot Nothing, host.DisplayName, effectiveHostId),
            .UsedEmbeddedHost = (host IsNot Nothing AndAlso host.IsEmbedded),
            .RecordedInRecent = recorded,
            .Preview = preview,
            .SessionResult = sessionResult
        }
    End Function

    Private Async Function LaunchVoiceCaptureAsync(
        skill As SkillDescriptor,
        request As SkillLaunchRequest,
        preview As SkillLaunchPreview,
        owner As IWin32Window
    ) As Task(Of SkillLaunchOutcome)
        Dim repoKey = request.GetFieldValue("project")
        Dim ticketId = request.GetFieldValue("ticket")

        Try
            If PaletteVoiceHooks.HasDictateNewTask Then
                Dim ok = Await _context.VoiceDictateInvoker(owner, repoKey, ticketId).ConfigureAwait(False)
                If Not ok Then
                    Return New SkillLaunchOutcome With {
                        .Launched = False,
                        .ErrorMessage = "Voice task capture was cancelled.",
                        .Preview = preview
                    }
                End If
                Dim recorded = TryRecordRecent(skill, Nothing, request, preview.SafetyKind, "")
                Return New SkillLaunchOutcome With {
                    .Launched = True,
                    .HostId = "voice-hook",
                    .HostDisplayName = "Voice Capture",
                    .UsedEmbeddedHost = False,
                    .RecordedInRecent = recorded,
                    .Preview = preview
                }
            End If

            Dim transcript = Await _context.VoiceSearchInvoker(owner, request.Remarks).ConfigureAwait(False)
            If String.IsNullOrWhiteSpace(transcript) Then
                Return New SkillLaunchOutcome With {
                    .Launched = False,
                    .ErrorMessage = "Voice capture returned no text or was cancelled.",
                    .Preview = preview
                }
            End If
            Dim recordedSearch = TryRecordRecent(skill, Nothing, request, preview.SafetyKind, "")
            Return New SkillLaunchOutcome With {
                .Launched = True,
                .HostId = "voice-hook",
                .HostDisplayName = "Voice Capture",
                .UsedEmbeddedHost = False,
                .RecordedInRecent = recordedSearch,
                .VoiceTranscript = transcript.Trim(),
                .Preview = preview
            }
        Catch ex As Exception
            Return New SkillLaunchOutcome With {
                .Launched = False,
                .ErrorMessage = $"Voice capture failed: {ex.Message}",
                .Preview = preview
            }
        End Try
    End Function

    Private Function TryRecordRecent(
        skill As SkillDescriptor,
        repo As RepoInfo,
        request As SkillLaunchRequest,
        effectiveSafety As PaletteSafetyKind,
        warningBanner As String
    ) As Boolean
        If _context.RecentRecorder Is Nothing Then Return False
        Try
            Dim item = skill.ToPaletteItem()
            item.RepoKey = If(repo IsNot Nothing, repo.Key, request.GetFieldValue("project"))
            item.TicketId = request.GetFieldValue("ticket")
            item.SafetyKind = effectiveSafety
            item.SafetyWarning = If(warningBanner, "")
            _context.RecentRecorder.Invoke(item, _context.PortfolioRoot)
            Return True
        Catch
            Return False
        End Try
    End Function

    Private Function ResolveSkill(skillId As String) As SkillDescriptor
        Dim catalog = If(_context.Catalog, SkillCatalogService.DefaultInstance)
        Return catalog.GetSkillById(skillId)
    End Function

    Private Function ResolveDestinationHost(preferExternal As Boolean) As ISessionHostAdapter
        If _context.HostResolver IsNot Nothing Then
            Dim resolved = _context.HostResolver(preferExternal)
            If resolved IsNot Nothing Then Return resolved
        End If
        Return SessionHostRegistry.GetDefaultHost(preferExternal:=preferExternal)
    End Function

    Private Function BuildSessionRequest(
        skill As SkillDescriptor,
        request As SkillLaunchRequest,
        repo As RepoInfo,
        runtime As SessionRuntimeKind
    ) As SessionLaunchRequest
        Dim values = BuildEffectiveFieldMap(skill, request)
        Dim effectiveSafety = skill.ResolveEffectiveSafetyKind(values)
        Dim ticketId = request.GetFieldValue("ticket")
        Dim scope = skill.DefaultScope
        If String.Equals(skill.SkillName, "spec-quiz", StringComparison.OrdinalIgnoreCase) Then
            Dim quizScope = LookupMapValue(values, "scope")
            If String.Equals(quizScope, "portfolio", StringComparison.OrdinalIgnoreCase) Then
                scope = SessionScopeKind.Project
            End If
        ElseIf Not String.IsNullOrWhiteSpace(ticketId) AndAlso skill.DefaultScope = SessionScopeKind.Ticket Then
            scope = SessionScopeKind.Ticket
        End If

        Dim renderedSlash = RenderTemplate(skill.SlashCommandTemplate, repo, request, values)
        Dim renderedPrompt = RenderTemplate(skill.PromptTemplate, repo, request, values)

        Return New SessionLaunchRequest With {
            .Scope = scope,
            .Runtime = runtime,
            .RepoKey = If(repo IsNot Nothing, repo.Key, request.GetFieldValue("project")),
            .RepoPath = If(repo IsNot Nothing, repo.Path, If(request.RepoPath, "").Trim()),
            .TicketId = ticketId,
            .TicketTitle = If(request.TicketTitle, "").Trim(),
            .PresetId = skill.Id,
            .PresetName = skill.Title,
            .Prompt = If(runtime = SessionRuntimeKind.Claude AndAlso Not String.IsNullOrWhiteSpace(renderedSlash), renderedSlash, renderedPrompt),
            .CustomPrompt = request.GetFieldValue("remarks"),
            .ModelOverride = If(request.ModelOverride, "").Trim(),
            .EffortOverride = If(request.EffortOverride, "").Trim(),
            .Safety = If(effectiveSafety = PaletteSafetyKind.Routine, SessionSafetyKind.Routine, SessionSafetyKind.ConfirmRequired),
            .ConfirmedOneWay = request.ExplicitConfirmed,
            .HoldRobots = request.HoldRobots,
            .PreferExternalTerminal = request.PreferExternalTerminal,
            .DisplayTitle = $"PQShell: {skill.Title}"
        }
    End Function

    Private Shared Function BuildSessionPreset(skill As SkillDescriptor, request As SkillLaunchRequest, runtime As SessionRuntimeKind) As SessionPreset
        Dim values = BuildEffectiveFieldMap(skill, request)
        Dim effectiveSafety = skill.ResolveEffectiveSafetyKind(values)
        Return New SessionPreset With {
            .Id = skill.Id,
            .Name = skill.Title,
            .Description = skill.Summary,
            .Scope = skill.DefaultScope,
            .Safety = If(effectiveSafety = PaletteSafetyKind.Routine, SessionSafetyKind.Routine, SessionSafetyKind.ConfirmRequired),
            .IsBuiltIn = skill.IsBuiltIn,
            .SlashCommand = skill.SlashCommandTemplate,
            .PromptTemplate = skill.PromptTemplate,
            .DefaultRuntime = runtime
        }
    End Function

    Private Shared Function BuildEffectiveFieldMap(skill As SkillDescriptor, request As SkillLaunchRequest) As Dictionary(Of String, String)
        Dim map As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
        If skill.Fields IsNot Nothing Then
            For Each field In skill.Fields
                If field Is Nothing OrElse String.IsNullOrWhiteSpace(field.Key) Then Continue For
                Dim supplied = request.GetFieldValue(field.Key)
                If String.IsNullOrWhiteSpace(supplied) AndAlso Not String.IsNullOrWhiteSpace(field.DefaultValue) Then
                    map(field.Key) = field.DefaultValue.Trim()
                Else
                    map(field.Key) = supplied
                End If
            Next
        End If
        If request.FieldValues IsNot Nothing Then
            For Each kv As KeyValuePair(Of String, String) In request.FieldValues
                If Not String.IsNullOrWhiteSpace(kv.Key) AndAlso Not String.IsNullOrWhiteSpace(kv.Value) Then
                    map(kv.Key.Trim()) = kv.Value.Trim()
                End If
            Next
        End If
        Return map
    End Function

    Private Shared Function CollectMissingRequiredFields(
        skill As SkillDescriptor,
        effectiveValues As IDictionary(Of String, String),
        repo As RepoInfo,
        request As SkillLaunchRequest
    ) As List(Of String)
        Dim missing As New List(Of String)()
        If skill.Fields Is Nothing Then Return missing

        For Each field In skill.Fields
            If field Is Nothing OrElse Not field.IsRequired Then Continue For
            Dim val = LookupMapValue(effectiveValues, field.Key)
            If String.Equals(field.Key, "project", StringComparison.OrdinalIgnoreCase) Then
                If String.IsNullOrWhiteSpace(val) AndAlso repo Is Nothing AndAlso String.IsNullOrWhiteSpace(request.RepoKey) Then
                    missing.Add(field.Label)
                End If
            ElseIf String.IsNullOrWhiteSpace(val) Then
                missing.Add(field.Label)
            End If
        Next
        Return missing
    End Function

    Private Shared Function ResolveEffectiveRuntime(skill As SkillDescriptor, request As SkillLaunchRequest) As SessionRuntimeKind
        Dim rawRuntime = request.GetFieldValue("runtime")
        Dim parsed As SessionRuntimeKind
        If Not String.IsNullOrWhiteSpace(rawRuntime) AndAlso SessionRuntimeMetadata.TryParseRuntime(rawRuntime, parsed) Then
            Return parsed
        End If
        If request.Runtime <> skill.DefaultRuntime Then
            Return request.Runtime
        End If
        Return skill.DefaultRuntime
    End Function

    Private Function SafeGetRepos() As List(Of RepoInfo)
        Try
            Dim repos = _context.ReposProvider.Invoke()
            If repos Is Nothing Then Return New List(Of RepoInfo)()
            Return repos
        Catch
            Return New List(Of RepoInfo)()
        End Try
    End Function

    Private Function SafeGetWorkers() As List(Of WorkerInfo)
        Try
            Dim workers = _context.WorkersProvider.Invoke()
            If workers Is Nothing Then Return New List(Of WorkerInfo)()
            Return workers
        Catch
            Return New List(Of WorkerInfo)()
        End Try
    End Function

    Private Shared Function FindRepoByRole(repos As List(Of RepoInfo), role As String) As RepoInfo
        If repos Is Nothing OrElse String.IsNullOrWhiteSpace(role) Then Return Nothing
        For Each r In repos
            If r IsNot Nothing AndAlso String.Equals(r.Role, role.Trim(), StringComparison.OrdinalIgnoreCase) Then
                Return r
            End If
        Next
        Return Nothing
    End Function

    Private Shared Function ResolveRepo(skill As SkillDescriptor, request As SkillLaunchRequest, repos As List(Of RepoInfo)) As RepoInfo
        Dim key = request.GetFieldValue("project")
        If repos IsNot Nothing Then
            If Not String.IsNullOrWhiteSpace(key) Then
                For Each r In repos
                    If r IsNot Nothing AndAlso String.Equals(r.Key, key, StringComparison.OrdinalIgnoreCase) Then
                        Return r
                    End If
                Next
            End If
            If Not String.IsNullOrWhiteSpace(skill.CanonicalRepoRoleRequired) Then
                Return FindRepoByRole(repos, skill.CanonicalRepoRoleRequired)
            End If
        End If
        Return Nothing
    End Function

    Private Shared Function IsProjectRequired(skill As SkillDescriptor) As Boolean
        If skill.Fields Is Nothing Then Return False
        For Each field In skill.Fields
            If field IsNot Nothing AndAlso field.IsRequired AndAlso String.Equals(field.Key, "project", StringComparison.OrdinalIgnoreCase) Then
                Return True
            End If
        Next
        Return False
    End Function

    Private Shared Function RenderTemplate(
        template As String,
        repo As RepoInfo,
        request As SkillLaunchRequest,
        values As IDictionary(Of String, String)
    ) As String
        If String.IsNullOrWhiteSpace(template) Then Return ""
        Dim projectVal = If(repo IsNot Nothing, repo.Key, LookupMapValue(values, "project"))
        Dim ticketVal = LookupMapValue(values, "ticket")
        If String.IsNullOrWhiteSpace(ticketVal) Then ticketVal = If(request.TicketId, "").Trim()
        Dim remarksVal = LookupMapValue(values, "remarks")
        Dim modeVal = LookupMapValue(values, "mode")
        Dim scopeVal = LookupMapValue(values, "scope")
        Dim deployVal = LookupMapValue(values, "deploy")
        Dim deployFlag = String.Equals(deployVal, "true", StringComparison.OrdinalIgnoreCase) OrElse
                         String.Equals(deployVal, "yes", StringComparison.OrdinalIgnoreCase) OrElse
                         String.Equals(deployVal, "1", StringComparison.OrdinalIgnoreCase)
        Dim deployArg = If(deployFlag, "deploy", "no-deploy")
        Dim scopeArg = If(String.Equals(scopeVal, "portfolio", StringComparison.OrdinalIgnoreCase),
                          "portfolio",
                          If(String.IsNullOrWhiteSpace(projectVal), "project", projectVal))

        Return template.
            Replace("{project}", projectVal).
            Replace("{ticket}", ticketVal).
            Replace("{remarks}", remarksVal).
            Replace("{mode}", modeVal).
            Replace("{scopeArg}", scopeArg).
            Replace("{deployArg}", deployArg).
            Trim()
    End Function

    Private Shared Function BuildTargetSummary(
        skill As SkillDescriptor,
        repo As RepoInfo,
        request As SkillLaunchRequest,
        values As IDictionary(Of String, String)
    ) As String
        Dim projectVal = If(repo IsNot Nothing, repo.Key, LookupMapValue(values, "project"))
        Dim ticketVal = LookupMapValue(values, "ticket")
        If String.IsNullOrWhiteSpace(ticketVal) Then ticketVal = If(request.TicketId, "").Trim()

        If String.Equals(skill.SkillName, "spec-quiz", StringComparison.OrdinalIgnoreCase) Then
            Dim scopeVal = LookupMapValue(values, "scope")
            If String.Equals(scopeVal, "portfolio", StringComparison.OrdinalIgnoreCase) Then
                Return "Entire portfolio"
            End If
        End If
        If Not String.IsNullOrWhiteSpace(projectVal) AndAlso Not String.IsNullOrWhiteSpace(ticketVal) Then
            Return $"{projectVal}:{ticketVal}"
        End If
        If Not String.IsNullOrWhiteSpace(projectVal) Then Return projectVal
        If Not String.IsNullOrWhiteSpace(ticketVal) Then Return ticketVal
        Return "Current workspace"
    End Function

    Private Shared Function BuildEffectSummary(
        skill As SkillDescriptor,
        values As IDictionary(Of String, String),
        effectiveSafety As PaletteSafetyKind
    ) As String
        Dim baseEffect = If(Not String.IsNullOrWhiteSpace(skill.Summary), skill.Summary.Trim(), skill.Title)
        Dim modeVal = LookupMapValue(values, "mode")
        If Not String.IsNullOrWhiteSpace(modeVal) Then
            baseEffect = $"{baseEffect} (mode: {modeVal})"
        End If
        If effectiveSafety = PaletteSafetyKind.DestructiveOneWay Then
            Return $"{baseEffect} [One-way public/destructive guardrail active]"
        End If
        If effectiveSafety = PaletteSafetyKind.ConfirmRequired Then
            Return $"{baseEffect} [Requires explicit confirmation]"
        End If
        Return baseEffect
    End Function

    Private Shared Function FormatDestinationLabel(isEmbedded As Boolean, preferExternal As Boolean) As String
        If isEmbedded Then Return "Embedded Session Deck"
        If preferExternal Then Return "External terminal (pop-out)"
        Return "External terminal (Embedded Deck fallback)"
    End Function

    Private Shared Function FormatUnavailableReason(title As String, detail As String, suggestedLabel As String) As String
        Dim core = If(Not String.IsNullOrWhiteSpace(title), title.Trim(), "Workflow currently unavailable")
        If Not String.IsNullOrWhiteSpace(detail) Then
            core = $"{core}: {detail.Trim()}"
        End If
        If Not String.IsNullOrWhiteSpace(suggestedLabel) Then
            core = $"{core} Try switching to {suggestedLabel.Trim()}."
        End If
        Return core
    End Function

    Private Shared Function LookupMapValue(values As IDictionary(Of String, String), key As String) As String
        If values Is Nothing OrElse String.IsNullOrWhiteSpace(key) Then Return ""
        Dim exact As String = Nothing
        If values.TryGetValue(key, exact) Then Return If(exact, "").Trim()
        For Each kv As KeyValuePair(Of String, String) In values
            If String.Equals(kv.Key, key, StringComparison.OrdinalIgnoreCase) Then
                Return If(kv.Value, "").Trim()
            End If
        Next
        Return ""
    End Function

    Private Shared Sub AssertRequestHasNoCredentials(request As SkillLaunchRequest)
        If request Is Nothing Then Return
        PaletteCategoryMetadata.AssertNoCredentialTokens(request.SkillId, "skill id")
        PaletteCategoryMetadata.AssertNoCredentialTokens(request.RepoKey, "skill target project")
        PaletteCategoryMetadata.AssertNoCredentialTokens(request.TicketId, "skill target ticket")
        PaletteCategoryMetadata.AssertNoCredentialTokens(request.Remarks, "skill remarks")
        PaletteCategoryMetadata.AssertNoCredentialTokens(request.ModelOverride, "skill model override")
        PaletteCategoryMetadata.AssertNoCredentialTokens(request.EffortOverride, "skill effort override")
        If request.FieldValues IsNot Nothing Then
            For Each kv As KeyValuePair(Of String, String) In request.FieldValues
                PaletteCategoryMetadata.AssertNoCredentialTokens(kv.Value, $"skill field '{kv.Key}'")
            Next
        End If
    End Sub
End Class
