Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.IO
Imports System.Linq
Imports System.Text.Json

''' <summary>
''' Input seams for PaletteIndexService. Every member has a live default (PortfolioState, WindowManager,
''' LauncherDiscoveryService, LauncherPresetStore, WorkspacePresetStore) and can be replaced for tests or
''' for providers registered later (skills catalog, launcher commands).
''' </summary>
Public Class PaletteIndexContext
    Public Property ReposProvider As Func(Of List(Of RepoInfo)) = Function() PortfolioState.GetRepos()
    Public Property WorkersProvider As Func(Of List(Of WorkerInfo)) = Function() PortfolioState.GetActiveWorkers()
    Public Property StopInfoProvider As Func(Of StopInfo) = Function() PortfolioState.GetStopInfo()
    Public Property JournalPathProvider As Func(Of RepoInfo, String) = Function(repo) PortfolioState.GetProjectProfilePaths(repo.Path).Journal
    Public Property ArchiveDirProvider As Func(Of RepoInfo, String) = Function(repo) PortfolioState.GetProjectProfilePaths(repo.Path).SpecArchiveDir
    Public Property JournalReader As Func(Of String, String) = Function(path) FileDoCli.ReadAllText(path)
    Public Property JournalStampProvider As Func(Of String, String) = Function(path) PortfolioState.GetFileStamp(path)
    Public Property SkillsProvider As Func(Of IEnumerable(Of PaletteItem)) = Function() SkillCatalogService.DefaultInstance.BuildPaletteItems()
    Public Property LauncherActionsProvider As Func(Of RepoInfo, IEnumerable(Of LauncherAction)) =
        Function(repo) LauncherDiscoveryService.DiscoverActions(repo.Key, repo.Path, Nothing, True)
    Public Property OpenWindowsProvider As Func(Of IEnumerable(Of ManagedWindowInfo)) = Function() New List(Of ManagedWindowInfo)()
    Public Property MainWindowTitleProvider As Func(Of String) = Function() "PQShell"
    Public Property SavedPresetsProvider As Func(Of IEnumerable(Of WorkspacePreset)) = Function() WorkspacePresetStore.GetSavedPresets()
    Public Property StarterPresetsProvider As Func(Of IEnumerable(Of WorkspacePreset)) = Function() WorkspacePresetStore.GetStarterPresets()
    Public Property NowUtcProvider As Func(Of DateTime) = Function() DateTime.UtcNow
    ''' <summary>Short TTL during which the journal stamp is not even re-checked.</summary>
    Public Property TicketTtlSeconds As Integer = 5
End Class

''' <summary>
''' Builds and caches the read-only palette index across the 7 categories (CANONR-0934 section 3.1).
''' Reads only (journals through FileDoCli shared reads); safe off the UI thread; never executes anything.
''' </summary>
Public NotInheritable Class PaletteIndexService
    Private Class TicketRow
        Public Property Id As String = ""
        Public Property Name As String = ""
        Public Property Status As String = ""
        Public Property FilePath As String = ""
        Public Property Updated As String = ""
        Public Property Priority As Integer = 0
    End Class

    Private Class TicketCacheEntry
        Public Property Stamp As String = ""
        Public Property CheckedUtc As DateTime = DateTime.MinValue
        Public Property OpenRows As New List(Of TicketRow)()
        Public Property ArchivedRows As New List(Of TicketRow)()
    End Class

    Public Const ActionStartWorker As String = "action:start-worker"
    Public Const ActionStartOnePass As String = "action:start-one-pass"
    Public Const ActionDrain As String = "action:drain"
    Public Const ActionPauseResume As String = "action:pause-resume"
    Public Const ActionStopAfterPass As String = "action:stop-after-pass"
    Public Const ActionStopAll As String = "action:stop-all"
    Public Const ActionRefreshNow As String = "action:refresh-now"
    Public Const ActionNewSpec As String = "action:new-spec"
    Public Const ActionRegisterProject As String = "action:register-project"
    Public Const ActionDoctor As String = "action:doctor"
    Public Const ActionDailyReport As String = "action:daily-report"
    Public Const ActionOpenProblems As String = "action:open-problems"
    Public Const ActionDryRunPreview As String = "action:dry-run-preview"
    Public Const ActionProviderLimits As String = "action:provider-limits"
    Public Const ActionProviders As String = "action:providers"
    Public Const ActionActiveSessions As String = "action:active-sessions"
    Public Const ActionBuildRunLauncher As String = "action:build-run-launcher"
    Public Const ActionArrangeQueue As String = "action:arrange-queue"
    Public Const MainWindowId As String = "window:main"

    Private ReadOnly _context As PaletteIndexContext
    Private ReadOnly _cacheLock As New Object()
    Private ReadOnly _tickets As New Dictionary(Of String, TicketCacheEntry)(StringComparer.OrdinalIgnoreCase)

    Public Sub New(Optional context As PaletteIndexContext = Nothing)
        _context = If(context, New PaletteIndexContext())
    End Sub

    Public Sub InvalidateTicketCache()
        SyncLock _cacheLock
            _tickets.Clear()
        End SyncLock
    End Sub

    ''' <summary>Builds every category; one failing provider never hides the others.</summary>
    Public Function BuildIndex(Optional includeArchived As Boolean = False) As List(Of PaletteItem)
        Dim result As New List(Of PaletteItem)()
        For Each cat In PaletteCategoryMetadata.GetOrderedCategories()
            result.AddRange(BuildCategory(cat, includeArchived))
        Next
        Return result
    End Function

    Public Function BuildCategory(category As PaletteCategory, Optional includeArchived As Boolean = False) As List(Of PaletteItem)
        Dim items As New List(Of PaletteItem)()
        Try
            Select Case category
                Case PaletteCategory.Projects
                    items = BuildProjects()
                Case PaletteCategory.OpenTickets
                    items = BuildTickets(includeArchived)
                Case PaletteCategory.PortfolioActions
                    items = BuildPortfolioActions()
                Case PaletteCategory.WorkflowSkills
                    items = BuildSkills()
                Case PaletteCategory.BuildRunScripts
                    items = BuildScripts()
                Case PaletteCategory.OpenWindows
                    items = BuildOpenWindows()
                Case PaletteCategory.WorkspacePresets
                    items = BuildWorkspacePresets()
            End Select
        Catch
            items = New List(Of PaletteItem)()
        End Try
        Dim clean As New List(Of PaletteItem)(items.Count)
        For Each item In items
            If item Is Nothing Then Continue For
            If PaletteCategoryMetadata.ContainsCredentialToken(item.Title) OrElse
               PaletteCategoryMetadata.ContainsCredentialToken(item.Subtitle) OrElse
               PaletteCategoryMetadata.ContainsCredentialToken(item.ActionPayload) Then Continue For
            clean.Add(item)
        Next
        Return clean
    End Function

    ' ---- 1. Projects ----

    Private Function BuildProjects() As List(Of PaletteItem)
        Dim items As New List(Of PaletteItem)()
        For Each repo In SafeRepos()
            Dim status As String
            If repo.IsHeld Then
                status = "held"
            ElseIf repo.RunnableRows > 0 Then
                status = "runnable"
            ElseIf repo.QueuedRows > 0 Then
                status = "queued"
            Else
                status = "idle"
            End If
            Dim item As New PaletteItem With {
                .Id = "project:" & repo.Key,
                .Title = repo.Key,
                .Subtitle = $"{repo.Role} - {status} - {repo.QueuedRows.ToString(CultureInfo.InvariantCulture)} queued, {repo.RunnableRows.ToString(CultureInfo.InvariantCulture)} runnable",
                .Category = PaletteCategory.Projects,
                .Kind = PaletteItemKind.Project,
                .RepoKey = repo.Key,
                .ActionPayload = WindowManager.KindProjectWorkspace & ":" & repo.Key
            }
            item.Keywords.AddRange({repo.Role, status, repo.Path})
            If Not repo.Enabled Then
                item.Keywords.Add("disabled")
            End If
            items.Add(item)
        Next
        Return items
    End Function

    ' ---- 2. Open Tickets (and lazily archived ones) ----

    Private Function BuildTickets(includeArchived As Boolean) As List(Of PaletteItem)
        Dim openItems As New List(Of PaletteItem)()
        Dim archived As New List(Of PaletteItem)()
        For Each repo In SafeRepos()
            Dim entry = GetTicketEntry(repo)
            If entry Is Nothing Then Continue For
            For Each row In entry.OpenRows
                openItems.Add(ToTicketItem(repo, row, False))
            Next
            If includeArchived Then
                For Each row In entry.ArchivedRows
                    archived.Add(ToTicketItem(repo, row, True))
                Next
            End If
        Next
        Dim ordered = openItems.OrderByDescending(Function(i) i.UpdatedAtUtc, StringComparer.Ordinal).ToList()
        If includeArchived Then
            ordered.AddRange(archived.OrderByDescending(Function(i) i.UpdatedAtUtc, StringComparer.Ordinal))
        End If
        Return ordered
    End Function

    Private Shared Function ToTicketItem(repo As RepoInfo, row As TicketRow, isArchived As Boolean) As PaletteItem
        Dim item As New PaletteItem With {
            .Id = $"ticket:{repo.Key}:{row.Id}",
            .Title = row.Id,
            .Subtitle = $"{row.Name} - {row.Status} - {repo.Key}",
            .Category = PaletteCategory.OpenTickets,
            .Kind = PaletteItemKind.Ticket,
            .RepoKey = repo.Key,
            .TicketId = row.Id,
            .IsArchived = isArchived,
            .IsOpenActive = Not isArchived,
            .UpdatedAtUtc = row.Updated,
            .ActionPayload = repo.Key & ":" & row.Id
        }
        item.Keywords.AddRange({row.Name, row.Status})
        Return item
    End Function

    Private Function GetTicketEntry(repo As RepoInfo) As TicketCacheEntry
        Dim journalPath = _context.JournalPathProvider(repo)
        If String.IsNullOrWhiteSpace(journalPath) Then Return Nothing
        Dim now = _context.NowUtcProvider.Invoke()
        Dim cacheKey = repo.Key & "|" & journalPath
        SyncLock _cacheLock
            Dim hit As TicketCacheEntry = Nothing
            If _tickets.TryGetValue(cacheKey, hit) Then
                If (now - hit.CheckedUtc).TotalSeconds < Math.Max(0, _context.TicketTtlSeconds) Then Return hit
                Dim fresh = _context.JournalStampProvider(journalPath)
                If String.Equals(fresh, hit.Stamp, StringComparison.Ordinal) Then
                    hit.CheckedUtc = now
                    Return hit
                End If
            End If
        End SyncLock

        Dim stamp = _context.JournalStampProvider(journalPath)
        Dim text As String = ""
        Try
            text = _context.JournalReader(journalPath)
        Catch
            text = ""
        End Try
        Dim archiveDir = SafeNormalizeDir(_context.ArchiveDirProvider(repo))
        Dim entry = ParseJournal(text, repo, archiveDir)
        entry.Stamp = stamp
        entry.CheckedUtc = now
        SyncLock _cacheLock
            _tickets(cacheKey) = entry
        End SyncLock
        Return entry
    End Function

    Private Shared Function ParseJournal(text As String, repo As RepoInfo, archiveDir As String) As TicketCacheEntry
        Dim entry As New TicketCacheEntry()
        If String.IsNullOrWhiteSpace(text) Then Return entry
        For Each rawLine In text.Split({ControlChars.Lf}, StringSplitOptions.RemoveEmptyEntries)
            Dim line = rawLine.Trim()
            If line.Length = 0 OrElse line(0) <> "{"c Then Continue For
            Try
                Using doc = JsonDocument.Parse(line)
                    Dim root = doc.RootElement
                    If root.ValueKind <> JsonValueKind.Object Then Continue For
                    Dim row As New TicketRow With {
                        .Id = ReadString(root, "id"),
                        .Name = ReadString(root, "name"),
                        .Status = ReadString(root, "status"),
                        .FilePath = ReadString(root, "file"),
                        .Updated = ReadString(root, "updated")
                    }
                    Dim prio As Integer
                    Dim p As JsonElement
                    If root.TryGetProperty("priority", p) AndAlso p.ValueKind = JsonValueKind.Number AndAlso p.TryGetInt32(prio) Then
                        row.Priority = prio
                    End If
                    If row.Id.Length = 0 Then Continue For
                    If IsArchivedRow(row, repo, archiveDir) Then
                        entry.ArchivedRows.Add(row)
                    Else
                        entry.OpenRows.Add(row)
                    End If
                End Using
            Catch ex As JsonException
                ' A torn or foreign line never poisons the index.
            End Try
        Next
        Return entry
    End Function

    Private Shared Function IsArchivedRow(row As TicketRow, repo As RepoInfo, archiveDir As String) As Boolean
        If String.Equals(row.Status, "Archived", StringComparison.OrdinalIgnoreCase) Then Return True
        If archiveDir.Length = 0 OrElse String.IsNullOrWhiteSpace(row.FilePath) OrElse String.IsNullOrWhiteSpace(repo.Path) Then Return False
        Try
            Dim full = Path.GetFullPath(Path.Combine(repo.Path, row.FilePath))
            Return full.StartsWith(archiveDir, StringComparison.OrdinalIgnoreCase)
        Catch
            Return False
        End Try
    End Function

    Private Shared Function SafeNormalizeDir(dir As String) As String
        If String.IsNullOrWhiteSpace(dir) Then Return ""
        Try
            Return Path.GetFullPath(dir).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) & Path.DirectorySeparatorChar
        Catch
            Return ""
        End Try
    End Function

    Private Shared Function ReadString(root As JsonElement, name As String) As String
        Dim prop As JsonElement
        If root.TryGetProperty(name, prop) AndAlso prop.ValueKind = JsonValueKind.String Then
            Return If(prop.GetString(), "").Trim()
        End If
        Return ""
    End Function

    ' ---- 3. Portfolio Actions ----

    Private Function BuildPortfolioActions() As List(Of PaletteItem)
        Dim repos = SafeRepos()
        Dim workers As List(Of WorkerInfo)
        Try
            workers = If(_context.WorkersProvider.Invoke(), New List(Of WorkerInfo)())
        Catch
            workers = New List(Of WorkerInfo)()
        End Try
        Dim paused = False
        Try
            Dim stopState = _context.StopInfoProvider.Invoke()
            paused = stopState IsNot Nothing AndAlso stopState.Paused
        Catch
            paused = False
        End Try
        Dim workerCount = workers.Count
        Dim runnable = repos.Where(Function(r) r.Enabled AndAlso Not r.IsHeld).Sum(Function(r) r.RunnableRows)
        Dim queued = repos.Sum(Function(r) r.QueuedRows)

        Dim items As New List(Of PaletteItem)()
        items.Add(MakeAction(ActionStartWorker, "Start Worker", "Start a queue worker", runnable > 0, "No runnable tickets in the queue", "worker run launch"))
        items.Add(MakeAction(ActionStartOnePass, "Start One Pass", "Run a single queue pass", runnable > 0, "No runnable tickets in the queue", "single pass once"))
        items.Add(MakeAction(ActionDrain, "Drain", "Work the queue until it is empty", runnable > 0, "No runnable tickets in the queue", "drain queue"))
        If paused Then
            items.Add(MakeAction(ActionPauseResume, "Resume Workers", "Workers are paused", True, "", "pause resume continue"))
        Else
            items.Add(MakeAction(ActionPauseResume, "Pause Workers", "Hold new passes", workerCount > 0, "No active workers to pause", "pause resume hold"))
        End If
        items.Add(MakeAction(ActionStopAfterPass, "Stop After Pass", "Let running passes finish, then stop", workerCount > 0, "No active workers to stop", "stop graceful finish"))
        Dim stopAll = MakeAction(ActionStopAll, "Stop All", "Stop every worker now", workerCount > 0, "No active workers to stop", "stop kill terminate")
        stopAll.SafetyKind = PaletteSafetyKind.DestructiveOneWay
        stopAll.SafetyWarning = "Stops every running worker immediately; interrupted passes are not resumed automatically."
        items.Add(stopAll)
        items.Add(MakeAction(ActionRefreshNow, "Refresh Now", "Reload portfolio state", True, "", "reload update"))
        items.Add(MakeAction(ActionNewSpec, "New Specification", "Draft a new ticket", repos.Count > 0, "No registered projects", "spec ticket draft new"))
        items.Add(MakeAction(ActionRegisterProject, "Register Project", "Add a repository to the portfolio", True, "", "add repository register"))
        items.Add(MakeAction(ActionDoctor, "Doctor", "Check the portfolio setup", True, "", "diagnose health"))
        items.Add(MakeAction(ActionDailyReport, "Daily Report", "Open the daily report", True, "", "report summary"))
        items.Add(MakeAction(ActionOpenProblems, "Open Problems", "List unresolved problems", True, "", "problems issues"))
        items.Add(MakeAction(ActionDryRunPreview, "Dry-Run Preview", "Preview the next pick without running", repos.Count > 0, "No registered projects", "dry run preview"))
        items.Add(MakeAction(ActionProviderLimits, "Provider Limits", "Show provider quota windows", True, "", "limits quota"))
        items.Add(MakeAction(ActionProviders, "Providers", "Show agent providers", True, "", "agents models"))
        items.Add(MakeAction(ActionActiveSessions, "Active Sessions", "Show running sessions", True, "", "sessions"))
        items.Add(MakeAction(ActionBuildRunLauncher, "Build & Run Launcher", "Open the build and run launcher", repos.Count > 0, "No registered projects", "launcher scripts build run"))
        items.Add(MakeAction(ActionArrangeQueue, "Arrange Queue", "Reorder the portfolio queue", queued > 0, "The queue is empty", "order priority reorder"))
        Return items
    End Function

    Private Shared Function MakeAction(id As String, title As String, subtitle As String, available As Boolean, reason As String, keywords As String) As PaletteItem
        Dim item As New PaletteItem With {
            .Id = id,
            .Title = title,
            .Subtitle = subtitle,
            .Category = PaletteCategory.PortfolioActions,
            .Kind = PaletteItemKind.PortfolioAction,
            .IsAvailable = available,
            .UnavailableReason = If(available, "", reason),
            .ActionPayload = id
        }
        item.Keywords.AddRange(keywords.Split({" "c}, StringSplitOptions.RemoveEmptyEntries))
        Return item
    End Function

    ' ---- 4. Workflow Skills ----

    Private Function BuildSkills() As List(Of PaletteItem)
        Dim items As New List(Of PaletteItem)()
        Dim source = _context.SkillsProvider.Invoke()
        If source Is Nothing Then Return items
        For Each skill In source
            If skill Is Nothing Then Continue For
            Dim copy = skill.Clone()
            copy.Category = PaletteCategory.WorkflowSkills
            copy.Kind = PaletteItemKind.WorkflowSkill
            If String.IsNullOrWhiteSpace(copy.Id) Then copy.Id = "skill:" & copy.Title
            items.Add(copy)
        Next
        Return items
    End Function

    ' ---- 5. Build & Run Scripts ----

    Private Function BuildScripts() As List(Of PaletteItem)
        Dim items As New List(Of PaletteItem)()
        Dim seen As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        For Each repo In SafeRepos()
            If String.IsNullOrWhiteSpace(repo.Path) Then Continue For
            If PaletteLauncherHooks.HasCommandsProvider Then
                For Each hooked In PaletteLauncherHooks.TryGetCommandsForProject(repo.Key, repo.Path)
                    hooked.Category = PaletteCategory.BuildRunScripts
                    hooked.Kind = PaletteItemKind.BuildRunScript
                    If String.IsNullOrWhiteSpace(hooked.RepoKey) Then hooked.RepoKey = repo.Key
                    If seen.Add(hooked.Id) Then items.Add(hooked)
                Next
                Continue For
            End If
            Dim actions = _context.LauncherActionsProvider(repo)
            If actions Is Nothing Then Continue For
            For Each act In actions
                If act Is Nothing Then Continue For
                Dim id = $"script:{repo.Key}:{If(String.IsNullOrWhiteSpace(act.Id), act.Name, act.Id)}"
                If Not seen.Add(id) Then Continue For
                Dim item As New PaletteItem With {
                    .Id = id,
                    .Title = act.Name,
                    .Subtitle = $"{repo.Key} - {act.Description}".TrimEnd(" "c, "-"c),
                    .Category = PaletteCategory.BuildRunScripts,
                    .Kind = PaletteItemKind.BuildRunScript,
                    .RepoKey = repo.Key,
                    .ActionPayload = id
                }
                If act.RequireConfirmation Then
                    item.SafetyKind = PaletteSafetyKind.ConfirmRequired
                    item.SafetyWarning = If(act.ConfirmationReason, "")
                End If
                item.Keywords.Add(act.Category.ToString())
                items.Add(item)
            Next
        Next
        Return items
    End Function

    ' ---- 6. Open Windows ----

    Private Function BuildOpenWindows() As List(Of PaletteItem)
        Dim items As New List(Of PaletteItem)()
        items.Add(New PaletteItem With {
            .Id = MainWindowId,
            .Title = If(_context.MainWindowTitleProvider.Invoke(), "PQShell"),
            .Subtitle = "Main window",
            .Category = PaletteCategory.OpenWindows,
            .Kind = PaletteItemKind.OpenWindow,
            .ActionPayload = MainWindowId
        })
        Dim windows = _context.OpenWindowsProvider.Invoke()
        If windows Is Nothing Then Return items
        For Each info In windows
            If info Is Nothing Then Continue For
            Dim caption = ""
            Try
                caption = If(info.Form IsNot Nothing, info.Form.Text, "")
            Catch
                caption = ""
            End Try
            Dim item As New PaletteItem With {
                .Id = "window:" & info.Key,
                .Title = If(String.IsNullOrWhiteSpace(caption), info.WindowKind, caption),
                .Subtitle = If(String.IsNullOrWhiteSpace(info.InstanceKey), info.WindowKind, $"{info.WindowKind} - {info.InstanceKey}"),
                .Category = PaletteCategory.OpenWindows,
                .Kind = PaletteItemKind.OpenWindow,
                .ActionPayload = info.Key
            }
            item.Keywords.Add(info.WindowKind)
            items.Add(item)
        Next
        Return items
    End Function

    ' ---- 7. Workspace Presets ----

    Private Function BuildWorkspacePresets() As List(Of PaletteItem)
        Dim items As New List(Of PaletteItem)()
        Dim seen As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        AddPresets(items, seen, _context.SavedPresetsProvider.Invoke(), "saved")
        AddPresets(items, seen, _context.StarterPresetsProvider.Invoke(), "starter")
        Return items
    End Function

    Private Shared Sub AddPresets(items As List(Of PaletteItem), seen As HashSet(Of String), presets As IEnumerable(Of WorkspacePreset), origin As String)
        If presets Is Nothing Then Return
        For Each preset In presets
            If preset Is Nothing OrElse String.IsNullOrWhiteSpace(preset.Name) Then Continue For
            If Not seen.Add(preset.Name.Trim()) Then Continue For
            Dim item As New PaletteItem With {
                .Id = "preset:" & preset.Name.Trim(),
                .Title = preset.Name.Trim(),
                .Subtitle = If(String.IsNullOrWhiteSpace(preset.Description), origin & " workspace", origin & " - " & preset.Description.Trim()),
                .Category = PaletteCategory.WorkspacePresets,
                .Kind = PaletteItemKind.WorkspacePreset,
                .UpdatedAtUtc = If(preset.UpdatedAtUtc, ""),
                .ActionPayload = preset.Name.Trim()
            }
            item.Keywords.Add(origin)
            items.Add(item)
        Next
    End Sub

    Private Function SafeRepos() As List(Of RepoInfo)
        Try
            Dim repos = _context.ReposProvider.Invoke()
            If repos Is Nothing Then Return New List(Of RepoInfo)()
            Return repos.Where(Function(r) r IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(r.Key)).ToList()
        Catch
            Return New List(Of RepoInfo)()
        End Try
    End Function

    ' ---- Guardrail: CANONR-0934 section 4 - structured items only, never raw shell ----

    ''' <summary>
    ''' True when the typed query looks like a raw shell command (shell prefix, chaining, pipes, substitution).
    ''' Such a query is only ever a search string; it is never executed.
    ''' </summary>
    Public Shared Function IsFreeFormShellQuery(query As String) As Boolean
        If String.IsNullOrWhiteSpace(query) Then Return False
        Dim q = query.Trim()
        If q.StartsWith(">", StringComparison.Ordinal) OrElse q.StartsWith("!", StringComparison.Ordinal) OrElse
           q.StartsWith("$ ", StringComparison.Ordinal) OrElse q.StartsWith("& ", StringComparison.Ordinal) Then Return True
        If q.Contains("&&") OrElse q.Contains("||") OrElse q.Contains(";") OrElse q.Contains("|") OrElse
           q.Contains("`") OrElse q.Contains("$(") Then Return True
        Dim first = q.Split({" "c, ControlChars.Tab}, 2, StringSplitOptions.RemoveEmptyEntries)(0).ToLowerInvariant()
        Select Case first
            Case "cmd", "cmd.exe", "powershell", "powershell.exe", "pwsh", "pwsh.exe", "bash", "sh", "wsl", "iex", "invoke-expression"
                Return True
        End Select
        Return False
    End Function

    ''' <summary>
    ''' Resolves an item for execution: only an entry present in the supplied index qualifies.
    ''' A typed shell string, or an item id the index does not contain, yields Nothing.
    ''' </summary>
    Public Shared Function TryResolveExecutable(index As IEnumerable(Of PaletteItem), itemId As String) As PaletteItem
        If index Is Nothing OrElse String.IsNullOrWhiteSpace(itemId) Then Return Nothing
        If IsFreeFormShellQuery(itemId) Then Return Nothing
        For Each item In index
            If item IsNot Nothing AndAlso String.Equals(item.Id, itemId.Trim(), StringComparison.Ordinal) Then
                If Not item.IsAvailable Then Return Nothing
                Return item
            End If
        Next
        Return Nothing
    End Function
End Class
