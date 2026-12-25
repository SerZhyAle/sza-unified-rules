Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Text.Json.Serialization
Imports System.Text.RegularExpressions

''' <summary>
''' Grouped categories presented by the PQShell Build, Script, and App Launch Center.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum LauncherCategory
    FastChecks = 0
    Build = 1
    Tests = 2
    DeliverToPhone = 3
    RunDesktopApp = 4
    AndroidInstallLaunch = 5
    WindowsStage = 6
    ProjectScripts = 7
End Enum

''' <summary>
''' Shared portfolio resource token or device lease needed before running a launcher action.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum LauncherResourceNeed
    None = 0
    Build = 1
    Emulator = 2
    Stage = 3
End Enum

''' <summary>
''' Execution lifecycle verdict for a launcher run.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum LauncherRunVerdict
    Idle = 0
    Running = 1
    Passed = 2
    Failed = 3
    Cancelled = 4
    TimedOut = 5
End Enum

''' <summary>
''' Scope of a user-saved custom launcher preset stored outside project repositories.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum LauncherPresetScope
    Project = 0
    [Global] = 1
End Enum

''' <summary>
''' User decision when a launcher action collides with an active build cap, same-project run, or device lease.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum LauncherConflictResolution
    None = 0
    WaitAutomatically = 1
    PickAlternativeTarget = 2
    Cancel = 3
End Enum

''' <summary>
''' Line severity classification for color-coded live launcher output.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum LauncherLogSeverity
    Plain = 0
    Command = 1
    Warning = 2
    [Error] = 3
    Success = 4
End Enum

''' <summary>
''' Runnable launcher action discovered from a project repository or adapted from a saved custom preset.
''' Carries zero credentials.
''' </summary>
Public Class LauncherAction
    Public Property Id As String = ""
    Public Property RepoKey As String = ""
    Public Property Name As String = ""
    Public Property Description As String = ""
    Public Property Category As LauncherCategory = LauncherCategory.ProjectScripts
    Public Property CommandLine As String = ""
    Public Property Executable As String = ""
    Public Property Arguments As String = ""
    Public Property WorkingDirectory As String = ""
    Public Property ScriptFilePath As String = ""
    Public Property SourceKind As String = ""
    Public Property ResourceNeed As LauncherResourceNeed = LauncherResourceNeed.None
    Public Property Flavor As String = ""
    Public Property TargetDevice As String = ""
    Public Property TimeoutSeconds As Integer = 0
    Public Property OutputDirHint As String = ""
    Public Property IsCustomPreset As Boolean = False
    Public Property PresetId As String = ""
    Public Property RequireConfirmation As Boolean = False
    Public Property ConfirmationReason As String = ""
    Public Property RequiresElevation As Boolean = False
    Public Property RequiredTools As New List(Of String)()
    Public Property SortOrder As Integer = 100

    Public Function Clone() As LauncherAction
        Dim copy As New LauncherAction With {
            .Id = If(Id, ""),
            .RepoKey = If(RepoKey, ""),
            .Name = If(Name, ""),
            .Description = If(Description, ""),
            .Category = Category,
            .CommandLine = If(CommandLine, ""),
            .Executable = If(Executable, ""),
            .Arguments = If(Arguments, ""),
            .WorkingDirectory = If(WorkingDirectory, ""),
            .ScriptFilePath = If(ScriptFilePath, ""),
            .SourceKind = If(SourceKind, ""),
            .ResourceNeed = ResourceNeed,
            .Flavor = If(Flavor, ""),
            .TargetDevice = If(TargetDevice, ""),
            .TimeoutSeconds = TimeoutSeconds,
            .OutputDirHint = If(OutputDirHint, ""),
            .IsCustomPreset = IsCustomPreset,
            .PresetId = If(PresetId, ""),
            .RequireConfirmation = RequireConfirmation,
            .ConfirmationReason = If(ConfirmationReason, ""),
            .RequiresElevation = RequiresElevation,
            .SortOrder = SortOrder,
            .RequiredTools = New List(Of String)()
        }
        If RequiredTools IsNot Nothing Then
            copy.RequiredTools.AddRange(RequiredTools)
        End If
        Return copy
    End Function

    Public Overrides Function ToString() As String
        Dim prefix = If(RequireConfirmation, "⚠ ", "")
        Dim dispName = If(Not String.IsNullOrWhiteSpace(Name), Name.Trim(), CommandLine)
        Return $"{prefix}{dispName}"
    End Function
End Class

''' <summary>
''' User-created reusable launcher preset persisted locally in launcher-presets.json outside repositories.
''' Carries zero credentials.
''' </summary>
Public Class LauncherPreset
    Public Property Id As String = ""
    Public Property Name As String = ""
    Public Property Description As String = ""
    Public Property Scope As LauncherPresetScope = LauncherPresetScope.Project
    Public Property ProjectKey As String = ""
    Public Property Category As LauncherCategory = LauncherCategory.ProjectScripts
    Public Property Command As String = ""
    Public Property Arguments As String = ""
    Public Property Flavor As String = ""
    Public Property TargetDevice As String = ""
    Public Property WorkingDirectory As String = ""
    Public Property ResourceNeed As LauncherResourceNeed = LauncherResourceNeed.None
    Public Property RequireConfirmation As Boolean = False
    Public Property ConfirmationWarning As String = ""
    Public Property TimeoutSeconds As Integer = 0
    Public Property OutputDirHint As String = ""
    Public Property RequiresElevation As Boolean = False
    Public Property CreatedAtUtc As String = ""
    Public Property UpdatedAtUtc As String = ""

    Public Function BuildEffectiveCommandLine() As String
        Dim baseCmd = If(Command, "").Trim()
        Dim extraArgs = If(Arguments, "").Trim()
        If baseCmd.Length = 0 Then Return ""
        If extraArgs.Length = 0 Then Return baseCmd
        Return baseCmd & " " & extraArgs
    End Function

    Public Function ToLauncherAction(repoKey As String, repoPath As String) As LauncherAction
        Dim effectiveCmd = BuildEffectiveCommandLine()
        Dim effectiveRepo = If(repoKey, "").Trim()
        Dim effectiveRoot = If(repoPath, "").Trim()
        Dim resolvedCwd = effectiveRoot
        If Not String.IsNullOrWhiteSpace(WorkingDirectory) Then
            Dim rawCwd = WorkingDirectory.Trim()
            If Path.IsPathRooted(rawCwd) OrElse effectiveRoot.Length = 0 Then
                resolvedCwd = rawCwd
            Else
                Try
                    resolvedCwd = Path.GetFullPath(Path.Combine(effectiveRoot, rawCwd))
                Catch
                    resolvedCwd = effectiveRoot
                End Try
            End If
        End If

        Dim safety = LauncherSafetyClassifier.Classify(Name, effectiveCmd, RequireConfirmation, ConfirmationWarning)
        Dim mustConfirm = safety.RequiresConfirmation
        Dim reason = safety.Reason

        Return New LauncherAction With {
            .Id = "preset:" & If(Id, "").Trim(),
            .RepoKey = effectiveRepo,
            .Name = If(Not String.IsNullOrWhiteSpace(Name), Name.Trim(), effectiveCmd),
            .Description = If(Description, "").Trim(),
            .Category = Category,
            .CommandLine = effectiveCmd,
            .Executable = "",
            .Arguments = If(Arguments, "").Trim(),
            .WorkingDirectory = resolvedCwd,
            .ScriptFilePath = "",
            .SourceKind = "custom-preset",
            .ResourceNeed = ResourceNeed,
            .Flavor = If(Flavor, "").Trim(),
            .TargetDevice = If(TargetDevice, "").Trim(),
            .TimeoutSeconds = Math.Max(0, TimeoutSeconds),
            .OutputDirHint = If(OutputDirHint, "").Trim(),
            .IsCustomPreset = True,
            .PresetId = If(Id, "").Trim(),
            .RequireConfirmation = mustConfirm,
            .ConfirmationReason = reason,
            .RequiresElevation = RequiresElevation,
            .RequiredTools = New List(Of String)(),
            .SortOrder = 10
        }
    End Function

    Public Function Clone() As LauncherPreset
        Return New LauncherPreset With {
            .Id = If(Id, ""),
            .Name = If(Name, ""),
            .Description = If(Description, ""),
            .Scope = Scope,
            .ProjectKey = If(ProjectKey, ""),
            .Category = Category,
            .Command = If(Command, ""),
            .Arguments = If(Arguments, ""),
            .Flavor = If(Flavor, ""),
            .TargetDevice = If(TargetDevice, ""),
            .WorkingDirectory = If(WorkingDirectory, ""),
            .ResourceNeed = ResourceNeed,
            .RequireConfirmation = RequireConfirmation,
            .ConfirmationWarning = If(ConfirmationWarning, ""),
            .TimeoutSeconds = TimeoutSeconds,
            .OutputDirHint = If(OutputDirHint, ""),
            .RequiresElevation = RequiresElevation,
            .CreatedAtUtc = If(CreatedAtUtc, ""),
            .UpdatedAtUtc = If(UpdatedAtUtc, "")
        }
    End Function
End Class

''' <summary>
''' Historical or active execution record displayed in Recent Runs and persisted by LauncherHistoryStore.
''' </summary>
Public Class LauncherRunRecord
    Public Property RunId As String = ""
    Public Property RepoKey As String = ""
    Public Property RepoPath As String = ""
    Public Property ActionId As String = ""
    Public Property PresetId As String = ""
    Public Property ActionName As String = ""
    Public Property Category As LauncherCategory = LauncherCategory.ProjectScripts
    Public Property CommandLine As String = ""
    Public Property WorkingDirectory As String = ""
    Public Property ResourceNeed As LauncherResourceNeed = LauncherResourceNeed.None
    Public Property TargetDevice As String = ""
    Public Property Flavor As String = ""
    Public Property Verdict As LauncherRunVerdict = LauncherRunVerdict.Idle
    Public Property ExitCode As Integer? = Nothing
    Public Property StartedAtUtc As String = ""
    Public Property EndedAtUtc As String = ""
    Public Property DurationSeconds As Double = 0.0
    Public Property IsPinned As Boolean = False
    Public Property OutputDirHint As String = ""
    Public Property LogFilePath As String = ""
    Public Property LogTail As String = ""
    Public Property ErrorExcerpt As String = ""
    Public Property ProcessId As Integer = 0
    Public Property DeckTabId As String = ""

    Public Function Clone() As LauncherRunRecord
        Return New LauncherRunRecord With {
            .RunId = If(RunId, ""),
            .RepoKey = If(RepoKey, ""),
            .RepoPath = If(RepoPath, ""),
            .ActionId = If(ActionId, ""),
            .PresetId = If(PresetId, ""),
            .ActionName = If(ActionName, ""),
            .Category = Category,
            .CommandLine = If(CommandLine, ""),
            .WorkingDirectory = If(WorkingDirectory, ""),
            .ResourceNeed = ResourceNeed,
            .TargetDevice = If(TargetDevice, ""),
            .Flavor = If(Flavor, ""),
            .Verdict = Verdict,
            .ExitCode = ExitCode,
            .StartedAtUtc = If(StartedAtUtc, ""),
            .EndedAtUtc = If(EndedAtUtc, ""),
            .DurationSeconds = DurationSeconds,
            .IsPinned = IsPinned,
            .OutputDirHint = If(OutputDirHint, ""),
            .LogFilePath = If(LogFilePath, ""),
            .LogTail = If(LogTail, ""),
            .ErrorExcerpt = If(ErrorExcerpt, ""),
            .ProcessId = ProcessId,
            .DeckTabId = If(DeckTabId, "")
        }
    End Function
End Class

''' <summary>
''' Plain-language preflight readiness verdict for a launcher action.
''' </summary>
Public Class LauncherPrerequisiteStatus
    Public Property ActionId As String = ""
    Public Property IsReady As Boolean = True
    Public Property MissingItems As New List(Of String)()
    Public Property Summary As String = ""
    Public Property ResolutionHint As String = ""
    Public Property CheckedAtUtc As String = ""

    Public Function Clone() As LauncherPrerequisiteStatus
        Dim copy As New LauncherPrerequisiteStatus With {
            .ActionId = If(ActionId, ""),
            .IsReady = IsReady,
            .Summary = If(Summary, ""),
            .ResolutionHint = If(ResolutionHint, ""),
            .CheckedAtUtc = If(CheckedAtUtc, ""),
            .MissingItems = New List(Of String)()
        }
        If MissingItems IsNot Nothing Then
            copy.MissingItems.AddRange(MissingItems)
        End If
        Return copy
    End Function

    Public Shared Function Ready(actionId As String, Optional summary As String = "Ready to run.") As LauncherPrerequisiteStatus
        Return New LauncherPrerequisiteStatus With {
            .ActionId = If(actionId, ""),
            .IsReady = True,
            .MissingItems = New List(Of String)(),
            .Summary = If(summary, "Ready to run."),
            .ResolutionHint = "",
            .CheckedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
        }
    End Function

    Public Shared Function Missing(actionId As String, missingItems As IEnumerable(Of String), summary As String, Optional resolutionHint As String = "") As LauncherPrerequisiteStatus
        Dim items As New List(Of String)()
        If missingItems IsNot Nothing Then
            For Each item In missingItems
                If Not String.IsNullOrWhiteSpace(item) Then items.Add(item.Trim())
            Next
        End If
        Return New LauncherPrerequisiteStatus With {
            .ActionId = If(actionId, ""),
            .IsReady = False,
            .MissingItems = items,
            .Summary = If(summary, "Prerequisites are missing."),
            .ResolutionHint = If(resolutionHint, ""),
            .CheckedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
        }
    End Function
End Class

''' <summary>
''' Describes a shared resource token or device lease conflict before launching an action.
''' </summary>
Public Class LauncherConflictInfo
    Public Property HasConflict As Boolean = False
    Public Property ResourceNeed As LauncherResourceNeed = LauncherResourceNeed.None
    Public Property RepoKey As String = ""
    Public Property IsSameProjectCollision As Boolean = False
    Public Property IsCapacityReached As Boolean = False
    Public Property ActiveCount As Integer = 0
    Public Property CapacityLimit As Integer = 0
    Public Property HolderSummary As String = ""
    Public Property HolderIds As New List(Of String)()
    Public Property AlternativeTargets As New List(Of String)()
    Public Property SuggestedResolution As LauncherConflictResolution = LauncherConflictResolution.None
    Public Property Message As String = ""

    Public Function Clone() As LauncherConflictInfo
        Dim copy As New LauncherConflictInfo With {
            .HasConflict = HasConflict,
            .ResourceNeed = ResourceNeed,
            .RepoKey = If(RepoKey, ""),
            .IsSameProjectCollision = IsSameProjectCollision,
            .IsCapacityReached = IsCapacityReached,
            .ActiveCount = ActiveCount,
            .CapacityLimit = CapacityLimit,
            .HolderSummary = If(HolderSummary, ""),
            .SuggestedResolution = SuggestedResolution,
            .Message = If(Message, ""),
            .HolderIds = New List(Of String)(),
            .AlternativeTargets = New List(Of String)()
        }
        If HolderIds IsNot Nothing Then copy.HolderIds.AddRange(HolderIds)
        If AlternativeTargets IsNot Nothing Then copy.AlternativeTargets.AddRange(AlternativeTargets)
        Return copy
    End Function
End Class

''' <summary>
''' Request payload passed to an optional ILauncherDeckHost (CANONR-0931 Session Deck integration).
''' </summary>
Public Class LauncherDeckLaunchRequest
    Public Property RunId As String = ""
    Public Property RepoKey As String = ""
    Public Property Title As String = ""
    Public Property CommandLine As String = ""
    Public Property WorkingDirectory As String = ""
    Public Property EncodedCommand As String = ""
    Public Property Action As LauncherAction = Nothing

    Public Function Clone() As LauncherDeckLaunchRequest
        Return New LauncherDeckLaunchRequest With {
            .RunId = If(RunId, ""),
            .RepoKey = If(RepoKey, ""),
            .Title = If(Title, ""),
            .CommandLine = If(CommandLine, ""),
            .WorkingDirectory = If(WorkingDirectory, ""),
            .EncodedCommand = If(EncodedCommand, ""),
            .Action = If(Action IsNot Nothing, Action.Clone(), Nothing)
        }
    End Function
End Class

''' <summary>
''' Outcome returned by ILauncherDeckHost.TryOpenRunTab.
''' </summary>
Public Class LauncherDeckLaunchResult
    Public Property Accepted As Boolean = False
    Public Property DeckTabId As String = ""
    Public Property ErrorMessage As String = ""

    Public Function Clone() As LauncherDeckLaunchResult
        Return New LauncherDeckLaunchResult With {
            .Accepted = Accepted,
            .DeckTabId = If(DeckTabId, ""),
            .ErrorMessage = If(ErrorMessage, "")
        }
    End Function
End Class

''' <summary>
''' Optional seam allowing CANONR-0931 Session Deck to host launcher runs as live tabs without blocking Wave 1.
''' </summary>
Public Interface ILauncherDeckHost
    ReadOnly Property HostId As String
    ReadOnly Property IsAvailable As Boolean
    Function TryOpenRunTab(request As LauncherDeckLaunchRequest) As LauncherDeckLaunchResult
    Function FocusRunTab(deckTabId As String) As Boolean
End Interface

''' <summary>
''' Thread-safe registry for the optional ILauncherDeckHost integration.
''' </summary>
Public NotInheritable Class LauncherDeckHostRegistry
    Private Shared ReadOnly HostLock As New Object()
    Private Shared _host As ILauncherDeckHost = Nothing

    Private Sub New()
    End Sub

    Public Shared ReadOnly Property IsRegistered As Boolean
        Get
            SyncLock HostLock
                Return _host IsNot Nothing AndAlso _host.IsAvailable
            End SyncLock
        End Get
    End Property

    Public Shared Sub Register(host As ILauncherDeckHost)
        If host Is Nothing Then Throw New ArgumentNullException(NameOf(host))
        SyncLock HostLock
            _host = host
        End SyncLock
    End Sub

    Public Shared Sub Unregister(Optional host As ILauncherDeckHost = Nothing)
        SyncLock HostLock
            If host Is Nothing OrElse Object.ReferenceEquals(_host, host) Then
                _host = Nothing
            End If
        End SyncLock
    End Sub

    Public Shared Function GetHost() As ILauncherDeckHost
        SyncLock HostLock
            Return _host
        End SyncLock
    End Function
End Class

''' <summary>
''' Display labels, canonical ordering, and zero-credential screening helpers for launcher types.
''' </summary>
Public NotInheritable Class LauncherCategoryMetadata
    Private Shared ReadOnly OrderedCategories As LauncherCategory() = {
        LauncherCategory.FastChecks,
        LauncherCategory.Build,
        LauncherCategory.Tests,
        LauncherCategory.DeliverToPhone,
        LauncherCategory.RunDesktopApp,
        LauncherCategory.AndroidInstallLaunch,
        LauncherCategory.WindowsStage,
        LauncherCategory.ProjectScripts
    }

    Private Shared ReadOnly InlineSecretRegex As New Regex(
        "(?i)(?:\b(?:[A-Z0-9_]*_)?(?:API_KEY|ACCESS_TOKEN|AUTH_TOKEN|CLIENT_SECRET|PASSWORD)\s*=\s*\S+|\bBEARER\s+[A-Za-z0-9\-._~+/]+=*)",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Sub New()
    End Sub

    Public Shared Function GetOrderedCategories() As LauncherCategory()
        Return DirectCast(OrderedCategories.Clone(), LauncherCategory())
    End Function

    Public Shared Function GetDisplayName(category As LauncherCategory) As String
        Select Case category
            Case LauncherCategory.FastChecks
                Return "Fast Checks"
            Case LauncherCategory.Build
                Return "Build"
            Case LauncherCategory.Tests
                Return "Tests"
            Case LauncherCategory.DeliverToPhone
                Return "Deliver Build to Phone"
            Case LauncherCategory.RunDesktopApp
                Return "Run Desktop App"
            Case LauncherCategory.AndroidInstallLaunch
                Return "Install & Launch on Android/Emulator"
            Case LauncherCategory.WindowsStage
                Return "Run on Windows Stage"
            Case Else
                Return "Project Scripts"
        End Select
    End Function

    Public Shared Function GetVerdictDisplayName(verdict As LauncherRunVerdict) As String
        Select Case verdict
            Case LauncherRunVerdict.Idle
                Return "Idle"
            Case LauncherRunVerdict.Running
                Return "Running"
            Case LauncherRunVerdict.Passed
                Return "Passed"
            Case LauncherRunVerdict.Failed
                Return "Failed"
            Case LauncherRunVerdict.Cancelled
                Return "Cancelled"
            Case LauncherRunVerdict.TimedOut
                Return "Timed Out"
            Case Else
                Return verdict.ToString()
        End Select
    End Function

    Public Shared Function ContainsCredentialToken(value As String) As Boolean
        If String.IsNullOrWhiteSpace(value) Then Return False
        If SessionCommandBuilder.ContainsCredentialFlag(value) Then Return True
        Return InlineSecretRegex.IsMatch(value)
    End Function

    Public Shared Sub AssertNoCredentialTokens(value As String, fieldName As String)
        If String.IsNullOrWhiteSpace(value) Then Return
        If ContainsCredentialToken(value) Then
            Dim label = If(String.IsNullOrWhiteSpace(fieldName), "value", fieldName.Trim())
            Throw New ArgumentException($"Credentials or secret tokens are not allowed in {label}.", label)
        End If
    End Sub
End Class
