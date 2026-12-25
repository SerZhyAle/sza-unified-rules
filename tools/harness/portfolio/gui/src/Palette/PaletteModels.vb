Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Text.Json.Serialization
Imports System.Text.RegularExpressions

''' <summary>
''' Top-level grouping categories displayed by the PQShell Portfolio Command Palette.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum PaletteCategory
    Projects = 0
    OpenTickets = 1
    PortfolioActions = 2
    WorkflowSkills = 3
    BuildRunScripts = 4
    OpenWindows = 5
    WorkspacePresets = 6
End Enum

''' <summary>
''' Safety classification governing confirmation requirements before executing a palette item.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum PaletteSafetyKind
    Routine = 0
    ConfirmRequired = 1
    DestructiveOneWay = 2
End Enum

''' <summary>
''' Concrete item kind represented by a PaletteItem entry.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum PaletteItemKind
    Project = 0
    Ticket = 1
    PortfolioAction = 2
    WorkflowSkill = 3
    BuildRunScript = 4
    OpenWindow = 5
    WorkspacePreset = 6
End Enum

''' <summary>
''' Searchable, structured command palette entry across projects, tickets, actions, skills,
''' scripts, open windows, and workspace presets. Carries zero credentials.
''' </summary>
Public Class PaletteItem
    Public Property Id As String = ""
    Public Property Title As String = ""
    Public Property Subtitle As String = ""
    Public Property Category As PaletteCategory = PaletteCategory.PortfolioActions
    Public Property Kind As PaletteItemKind = PaletteItemKind.PortfolioAction
    Public Property RepoKey As String = ""
    Public Property TicketId As String = ""
    Public Property Keywords As New List(Of String)()
    Public Property IsArchived As Boolean = False
    Public Property IsOpenActive As Boolean = True
    Public Property IsAvailable As Boolean = True
    Public Property UnavailableReason As String = ""
    Public Property SafetyKind As PaletteSafetyKind = PaletteSafetyKind.Routine
    Public Property SafetyWarning As String = ""
    Public Property ActionPayload As String = ""
    Public Property UpdatedAtUtc As String = ""

    Public ReadOnly Property RequiresConfirmation As Boolean
        Get
            Return SafetyKind = PaletteSafetyKind.ConfirmRequired OrElse
                   SafetyKind = PaletteSafetyKind.DestructiveOneWay
        End Get
    End Property

    Public Function Clone() As PaletteItem
        Dim copy As New PaletteItem With {
            .Id = If(Id, ""),
            .Title = If(Title, ""),
            .Subtitle = If(Subtitle, ""),
            .Category = Category,
            .Kind = Kind,
            .RepoKey = If(RepoKey, ""),
            .TicketId = If(TicketId, ""),
            .Keywords = New List(Of String)(),
            .IsArchived = IsArchived,
            .IsOpenActive = IsOpenActive,
            .IsAvailable = IsAvailable,
            .UnavailableReason = If(UnavailableReason, ""),
            .SafetyKind = SafetyKind,
            .SafetyWarning = If(SafetyWarning, ""),
            .ActionPayload = If(ActionPayload, ""),
            .UpdatedAtUtc = If(UpdatedAtUtc, "")
        }
        If Keywords IsNot Nothing Then
            copy.Keywords.AddRange(Keywords)
        End If
        Return copy
    End Function

    Public Overrides Function ToString() As String
        Dim disp = If(Not String.IsNullOrWhiteSpace(Title), Title.Trim(), Id)
        If String.IsNullOrWhiteSpace(Subtitle) Then Return disp
        Return $"{disp} - {Subtitle.Trim()}"
    End Function
End Class

''' <summary>
''' Filtering and result-limit options for PaletteFuzzyMatcher.Search.
''' </summary>
Public Class PaletteSearchOptions
    Public Property IncludeArchived As Boolean = False
    Public Property MaxPerCategory As Integer = 12
    Public Property MaxTotal As Integer = 80
    Public Property CategoryFilter As PaletteCategory? = Nothing
    Public Property IncludeUnavailable As Boolean = True

    Public Function Clone() As PaletteSearchOptions
        Return New PaletteSearchOptions With {
            .IncludeArchived = IncludeArchived,
            .MaxPerCategory = MaxPerCategory,
            .MaxTotal = MaxTotal,
            .CategoryFilter = CategoryFilter,
            .IncludeUnavailable = IncludeUnavailable
        }
    End Function
End Class

''' <summary>
''' Ranked search result returned by PaletteFuzzyMatcher.Search.
''' </summary>
Public Class PaletteSearchResult
    Public Property Item As PaletteItem = Nothing
    Public Property Score As Integer = 0
    Public Property MatchTier As String = ""
    Public Property IsPinned As Boolean = False
    Public Property IsRecent As Boolean = False
    Public Property RecentRank As Integer = -1
    Public Property MatchedIndices As New List(Of Integer)()

    Public Function Clone() As PaletteSearchResult
        Dim copy As New PaletteSearchResult With {
            .Item = If(Item IsNot Nothing, Item.Clone(), Nothing),
            .Score = Score,
            .MatchTier = If(MatchTier, ""),
            .IsPinned = IsPinned,
            .IsRecent = IsRecent,
            .RecentRank = RecentRank,
            .MatchedIndices = New List(Of Integer)()
        }
        If MatchedIndices IsNot Nothing Then
            copy.MatchedIndices.AddRange(MatchedIndices)
        End If
        Return copy
    End Function
End Class

''' <summary>
''' Persisted history entry for a recently launched palette item. Carries zero credentials.
''' </summary>
Public Class PaletteRecentEntry
    Public Property ItemId As String = ""
    Public Property Title As String = ""
    Public Property Subtitle As String = ""
    Public Property Category As PaletteCategory = PaletteCategory.PortfolioActions
    Public Property Kind As PaletteItemKind = PaletteItemKind.PortfolioAction
    Public Property RepoKey As String = ""
    Public Property TicketId As String = ""
    Public Property LaunchedAtUtc As String = ""
    Public Property LaunchCount As Integer = 1

    Public Function Clone() As PaletteRecentEntry
        Return New PaletteRecentEntry With {
            .ItemId = If(ItemId, ""),
            .Title = If(Title, ""),
            .Subtitle = If(Subtitle, ""),
            .Category = Category,
            .Kind = Kind,
            .RepoKey = If(RepoKey, ""),
            .TicketId = If(TicketId, ""),
            .LaunchedAtUtc = If(LaunchedAtUtc, ""),
            .LaunchCount = Math.Max(1, LaunchCount)
        }
    End Function
End Class

''' <summary>
''' Persisted state document for pinned favorite palette items and bounded recent history
''' stored in %USERPROFILE%\.sza\portfolio\palette-state.json.
''' </summary>
Public Class PaletteStateData
    Public Property SchemaVersion As Integer = 1
    Public Property PinnedIds As New List(Of String)()
    Public Property Recent As New List(Of PaletteRecentEntry)()
    Public Property UpdatedAtUtc As String = ""

    Public Function Clone() As PaletteStateData
        Dim copy As New PaletteStateData With {
            .SchemaVersion = If(SchemaVersion > 0, SchemaVersion, 1),
            .PinnedIds = New List(Of String)(),
            .Recent = New List(Of PaletteRecentEntry)(),
            .UpdatedAtUtc = If(UpdatedAtUtc, "")
        }
        If PinnedIds IsNot Nothing Then
            copy.PinnedIds.AddRange(PinnedIds)
        End If
        If Recent IsNot Nothing Then
            For Each entry In Recent
                If entry IsNot Nothing Then
                    copy.Recent.Add(entry.Clone())
                End If
            Next
        End If
        Return copy
    End Function
End Class

''' <summary>
''' Display names, canonical category ordering, and credential-screening helpers for palette types.
''' </summary>
Public NotInheritable Class PaletteCategoryMetadata
    Private Shared ReadOnly OrderedCategories As PaletteCategory() = {
        PaletteCategory.Projects,
        PaletteCategory.OpenTickets,
        PaletteCategory.PortfolioActions,
        PaletteCategory.WorkflowSkills,
        PaletteCategory.BuildRunScripts,
        PaletteCategory.OpenWindows,
        PaletteCategory.WorkspacePresets
    }

    Private Shared ReadOnly InlineSecretRegex As New Regex(
        "(?i)(?:\b(?:[A-Z0-9_]*_)?(?:API_KEY|ACCESS_TOKEN|AUTH_TOKEN|CLIENT_SECRET|PRIVATE_KEY|PASSWORD)\s*[:=]\s*\S+|\bBEARER\s+[A-Za-z0-9\-._~+/]+=*)",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Sub New()
    End Sub

    Public Shared Function GetOrderedCategories() As PaletteCategory()
        Return DirectCast(OrderedCategories.Clone(), PaletteCategory())
    End Function

    Public Shared Function GetDisplayName(category As PaletteCategory) As String
        Select Case category
            Case PaletteCategory.Projects
                Return "Projects"
            Case PaletteCategory.OpenTickets
                Return "Open Tickets"
            Case PaletteCategory.PortfolioActions
                Return "Portfolio Actions"
            Case PaletteCategory.WorkflowSkills
                Return "Workflow Skills"
            Case PaletteCategory.BuildRunScripts
                Return "Build & Run Scripts"
            Case PaletteCategory.OpenWindows
                Return "Open Windows"
            Case PaletteCategory.WorkspacePresets
                Return "Workspace Presets"
            Case Else
                Return category.ToString()
        End Select
    End Function

    Public Shared Function ContainsCredentialToken(value As String) As Boolean
        If String.IsNullOrWhiteSpace(value) Then Return False
        If LauncherCategoryMetadata.ContainsCredentialToken(value) Then Return True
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

''' <summary>
''' Delegate invoked to open a ticket in the Ticket Workbench (CANONR-0933 seam).
''' </summary>
Public Delegate Function PaletteOpenTicketWorkbenchHandler(owner As IWin32Window, repoKey As String, ticketId As String) As Boolean

''' <summary>
''' Thread-safe registry for Ticket Workbench navigation hooks used by the command palette.
''' </summary>
Public NotInheritable Class PaletteNavigationHooks
    Private Shared ReadOnly HookLock As New Object()
    Private Shared _openTicketWorkbench As PaletteOpenTicketWorkbenchHandler = Nothing

    Public Shared Event HooksChanged As EventHandler

    Private Sub New()
    End Sub

    Public Shared Property OpenTicketWorkbench As PaletteOpenTicketWorkbenchHandler
        Get
            SyncLock HookLock
                Return _openTicketWorkbench
            End SyncLock
        End Get
        Set(value As PaletteOpenTicketWorkbenchHandler)
            SyncLock HookLock
                _openTicketWorkbench = value
            End SyncLock
            RaiseHooksChanged()
        End Set
    End Property

    Public Shared ReadOnly Property HasOpenTicketWorkbench As Boolean
        Get
            SyncLock HookLock
                Return _openTicketWorkbench IsNot Nothing
            End SyncLock
        End Get
    End Property

    Public Shared Sub RegisterOpenTicketWorkbench(handler As PaletteOpenTicketWorkbenchHandler)
        If handler Is Nothing Then Throw New ArgumentNullException(NameOf(handler))
        SyncLock HookLock
            _openTicketWorkbench = handler
        End SyncLock
        RaiseHooksChanged()
    End Sub

    Public Shared Sub UnregisterOpenTicketWorkbench(Optional handler As PaletteOpenTicketWorkbenchHandler = Nothing)
        Dim changed = False
        SyncLock HookLock
            If _openTicketWorkbench IsNot Nothing AndAlso (handler Is Nothing OrElse Object.ReferenceEquals(_openTicketWorkbench, handler)) Then
                _openTicketWorkbench = Nothing
                changed = True
            End If
        End SyncLock
        If changed Then RaiseHooksChanged()
    End Sub

    Public Shared Function TryOpenTicketWorkbench(owner As IWin32Window, repoKey As String, ticketId As String) As Boolean
        Dim handler = OpenTicketWorkbench
        If handler Is Nothing Then Return False
        Return handler(owner, If(repoKey, "").Trim(), If(ticketId, "").Trim())
    End Function

    Private Shared Sub RaiseHooksChanged()
        RaiseEvent HooksChanged(Nothing, EventArgs.Empty)
    End Sub
End Class

''' <summary>
''' Delegate returning runnable launcher palette items for a repository (CANONR-0994 seam).
''' </summary>
Public Delegate Function PaletteLauncherCommandsProvider(repoKey As String, repoPath As String) As IEnumerable(Of PaletteItem)

''' <summary>
''' Delegate executing a structured launcher palette item (CANONR-0994 seam).
''' </summary>
Public Delegate Function PaletteLauncherCommandRunner(owner As IWin32Window, item As PaletteItem) As Boolean

''' <summary>
''' Thread-safe registry for optional Build &amp; Run Launcher command provider seams (CANONR-0994).
''' </summary>
Public NotInheritable Class PaletteLauncherHooks
    Private Shared ReadOnly HookLock As New Object()
    Private Shared _commandsProvider As PaletteLauncherCommandsProvider = Nothing
    Private Shared _commandRunner As PaletteLauncherCommandRunner = Nothing

    Public Shared Event HooksChanged As EventHandler

    Private Sub New()
    End Sub

    Public Shared Property CommandsProvider As PaletteLauncherCommandsProvider
        Get
            SyncLock HookLock
                Return _commandsProvider
            End SyncLock
        End Get
        Set(value As PaletteLauncherCommandsProvider)
            SyncLock HookLock
                _commandsProvider = value
            End SyncLock
            RaiseHooksChanged()
        End Set
    End Property

    Public Shared Property CommandRunner As PaletteLauncherCommandRunner
        Get
            SyncLock HookLock
                Return _commandRunner
            End SyncLock
        End Get
        Set(value As PaletteLauncherCommandRunner)
            SyncLock HookLock
                _commandRunner = value
            End SyncLock
            RaiseHooksChanged()
        End Set
    End Property

    Public Shared ReadOnly Property HasCommandsProvider As Boolean
        Get
            SyncLock HookLock
                Return _commandsProvider IsNot Nothing
            End SyncLock
        End Get
    End Property

    Public Shared ReadOnly Property HasCommandRunner As Boolean
        Get
            SyncLock HookLock
                Return _commandRunner IsNot Nothing
            End SyncLock
        End Get
    End Property

    Public Shared Sub RegisterCommandsProvider(provider As PaletteLauncherCommandsProvider)
        If provider Is Nothing Then Throw New ArgumentNullException(NameOf(provider))
        SyncLock HookLock
            _commandsProvider = provider
        End SyncLock
        RaiseHooksChanged()
    End Sub

    Public Shared Sub UnregisterCommandsProvider(Optional provider As PaletteLauncherCommandsProvider = Nothing)
        Dim changed = False
        SyncLock HookLock
            If _commandsProvider IsNot Nothing AndAlso (provider Is Nothing OrElse Object.ReferenceEquals(_commandsProvider, provider)) Then
                _commandsProvider = Nothing
                changed = True
            End If
        End SyncLock
        If changed Then RaiseHooksChanged()
    End Sub

    Public Shared Sub RegisterCommandRunner(runner As PaletteLauncherCommandRunner)
        If runner Is Nothing Then Throw New ArgumentNullException(NameOf(runner))
        SyncLock HookLock
            _commandRunner = runner
        End SyncLock
        RaiseHooksChanged()
    End Sub

    Public Shared Sub UnregisterCommandRunner(Optional runner As PaletteLauncherCommandRunner = Nothing)
        Dim changed = False
        SyncLock HookLock
            If _commandRunner IsNot Nothing AndAlso (runner Is Nothing OrElse Object.ReferenceEquals(_commandRunner, runner)) Then
                _commandRunner = Nothing
                changed = True
            End If
        End SyncLock
        If changed Then RaiseHooksChanged()
    End Sub

    Public Shared Function TryGetCommandsForProject(repoKey As String, repoPath As String) As List(Of PaletteItem)
        Dim result As New List(Of PaletteItem)()
        Dim provider = CommandsProvider
        If provider Is Nothing Then Return result
        Dim items = provider(If(repoKey, "").Trim(), If(repoPath, "").Trim())
        If items IsNot Nothing Then
            For Each item In items
                If item IsNot Nothing Then
                    result.Add(item.Clone())
                End If
            Next
        End If
        Return result
    End Function

    Public Shared Function TryRunCommand(owner As IWin32Window, item As PaletteItem) As Boolean
        If item Is Nothing Then Return False
        Dim runner = CommandRunner
        If runner Is Nothing Then Return False
        Return runner(owner, item.Clone())
    End Function

    Private Shared Sub RaiseHooksChanged()
        RaiseEvent HooksChanged(Nothing, EventArgs.Empty)
    End Sub
End Class

''' <summary>
''' Delegate capturing a voice search query for the command palette (CANONR-0935 seam).
''' </summary>
Public Delegate Function PaletteVoiceSearchHandler(owner As IWin32Window, existingQuery As String) As Task(Of String)

''' <summary>
''' Delegate launching voice task dictation from the command palette (CANONR-0935 seam).
''' </summary>
Public Delegate Function PaletteVoiceDictateTaskHandler(owner As IWin32Window, defaultRepoKey As String, defaultTicketId As String) As Task(Of Boolean)

''' <summary>
''' Thread-safe registry for optional voice search and dictation hooks used by the command palette (CANONR-0935).
''' </summary>
Public NotInheritable Class PaletteVoiceHooks
    Private Shared ReadOnly HookLock As New Object()
    Private Shared _searchByVoice As PaletteVoiceSearchHandler = Nothing
    Private Shared _dictateNewTask As PaletteVoiceDictateTaskHandler = Nothing

    Public Shared Event HooksChanged As EventHandler

    Private Sub New()
    End Sub

    Public Shared Property SearchByVoice As PaletteVoiceSearchHandler
        Get
            SyncLock HookLock
                Return _searchByVoice
            End SyncLock
        End Get
        Set(value As PaletteVoiceSearchHandler)
            SyncLock HookLock
                _searchByVoice = value
            End SyncLock
            RaiseHooksChanged()
        End Set
    End Property

    Public Shared Property DictateNewTask As PaletteVoiceDictateTaskHandler
        Get
            SyncLock HookLock
                Return _dictateNewTask
            End SyncLock
        End Get
        Set(value As PaletteVoiceDictateTaskHandler)
            SyncLock HookLock
                _dictateNewTask = value
            End SyncLock
            RaiseHooksChanged()
        End Set
    End Property

    Public Shared ReadOnly Property HasSearchByVoice As Boolean
        Get
            SyncLock HookLock
                Return _searchByVoice IsNot Nothing
            End SyncLock
        End Get
    End Property

    Public Shared ReadOnly Property HasDictateNewTask As Boolean
        Get
            SyncLock HookLock
                Return _dictateNewTask IsNot Nothing
            End SyncLock
        End Get
    End Property

    Public Shared ReadOnly Property IsVoiceAvailable As Boolean
        Get
            Return HasSearchByVoice OrElse HasDictateNewTask OrElse SessionVoiceInputRegistry.IsRegistered
        End Get
    End Property

    Public Shared Sub RegisterSearchByVoice(handler As PaletteVoiceSearchHandler)
        If handler Is Nothing Then Throw New ArgumentNullException(NameOf(handler))
        SyncLock HookLock
            _searchByVoice = handler
        End SyncLock
        RaiseHooksChanged()
    End Sub

    Public Shared Sub UnregisterSearchByVoice(Optional handler As PaletteVoiceSearchHandler = Nothing)
        Dim changed = False
        SyncLock HookLock
            If _searchByVoice IsNot Nothing AndAlso (handler Is Nothing OrElse Object.ReferenceEquals(_searchByVoice, handler)) Then
                _searchByVoice = Nothing
                changed = True
            End If
        End SyncLock
        If changed Then RaiseHooksChanged()
    End Sub

    Public Shared Sub RegisterDictateNewTask(handler As PaletteVoiceDictateTaskHandler)
        If handler Is Nothing Then Throw New ArgumentNullException(NameOf(handler))
        SyncLock HookLock
            _dictateNewTask = handler
        End SyncLock
        RaiseHooksChanged()
    End Sub

    Public Shared Sub UnregisterDictateNewTask(Optional handler As PaletteVoiceDictateTaskHandler = Nothing)
        Dim changed = False
        SyncLock HookLock
            If _dictateNewTask IsNot Nothing AndAlso (handler Is Nothing OrElse Object.ReferenceEquals(_dictateNewTask, handler)) Then
                _dictateNewTask = Nothing
                changed = True
            End If
        End SyncLock
        If changed Then RaiseHooksChanged()
    End Sub

    Public Shared Function TrySearchByVoiceAsync(owner As IWin32Window, existingQuery As String) As Task(Of String)
        Dim handler = SearchByVoice
        If handler IsNot Nothing Then
            Return handler(owner, If(existingQuery, ""))
        End If
        Dim fallback = SessionVoiceInputRegistry.GetHandler()
        If fallback IsNot Nothing Then
            Return fallback(owner, If(existingQuery, ""))
        End If
        Return Task.FromResult("")
    End Function

    Public Shared Function TryDictateNewTaskAsync(owner As IWin32Window, defaultRepoKey As String, defaultTicketId As String) As Task(Of Boolean)
        Dim handler = DictateNewTask
        If handler Is Nothing Then
            Return Task.FromResult(False)
        End If
        Return handler(owner, If(defaultRepoKey, "").Trim(), If(defaultTicketId, "").Trim())
    End Function

    Private Shared Sub RaiseHooksChanged()
        RaiseEvent HooksChanged(Nothing, EventArgs.Empty)
    End Sub
End Class
