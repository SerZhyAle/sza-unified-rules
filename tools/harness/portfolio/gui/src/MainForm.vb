Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq

Partial Class MainForm
    Private Structure GridViewState
        Public FirstRow As Integer
        Public HorizOffset As Integer
        Public SelectedKey As String
    End Structure

    Private _isRefreshing As Boolean = False
    Private _isCliBusy As Boolean = False
    Private _isChartsBusy As Boolean = False
    Private _isStatsBusy As Boolean = False
    Private _pauseToggleBusy As Boolean = False
    Private _boldRepos As Font
    Private _boldWorkers As Font
    Private _consoleExpandedHeight As Integer = UiState.MinConsoleExpandedHeight
    Private _consoleCollapsed As Boolean = False
    Private _baseTitle As String = ""
    Private _savedState As UiStateData = Nothing
    ' The registry as the last refresh read it: a double-click resolves a row's project key against it.
    Private _repos As New List(Of RepoInfo)()
    Private _repoActionMenu As ContextMenuStrip = Nothing
    Private _workerActionMenu As ContextMenuStrip = Nothing
    Private _queueActionMenu As ContextMenuStrip = Nothing
    Private ReadOnly _windowManager As WindowManager
    Private _trayService As TrayService = Nothing
    Private _notificationService As NotificationService = Nothing
    Private _explicitExitRequested As Boolean = False
    Private _isClosingToExit As Boolean = False
    Private _trayMinimizeNoticeLogged As Boolean = False
    Private _paletteIndexService As PaletteIndexService = Nothing
    Private _skillLaunchService As SkillLaunchService = Nothing
    Private _globalHotkeyService As GlobalHotkeyService = Nothing
    Private _globalPaletteHotkeyEnabled As Boolean = False
    Private _globalPaletteHotkeySpec As String = GlobalHotkeyService.DefaultHotkeySpec
    Private _activeCommandPalette As FormCommandPalette = Nothing
    Private _launcherPresetsProvider As Func(Of String, String, IEnumerable(Of ProjectScriptEntry)) = Nothing
    Private _paletteLauncherCommandsProvider As PaletteLauncherCommandsProvider = Nothing
    Private _paletteLauncherCommandRunner As PaletteLauncherCommandRunner = Nothing

    Friend ReadOnly Property ManagedWindows As WindowManager
        Get
            Return _windowManager
        End Get
    End Property

    Friend ReadOnly Property Tray As TrayService
        Get
            Return _trayService
        End Get
    End Property

    Friend ReadOnly Property Notifications As NotificationService
        Get
            Return _notificationService
        End Get
    End Property

    Friend ReadOnly Property SelectionBus As SelectionLinkBus
        Get
            Return _windowManager.SelectionBus
        End Get
    End Property

    ' The console keeps the tail of the session; a panel left open for days must not grow without bound.
    Private Const ConsoleMaxChars As Integer = 200000
    ' First-launch proportional split ratios when ui-state.json has no saved splitter distances.
    Private Const DefaultMainSplitterRatio As Double = 0.56
    Private Const DefaultMonitorSplitterRatio As Double = 0.35

    ' Amber warning highlight colors for Held project status cells (unselected & selected) and the inline pin-rank notice (WCAG AA >= 4.5:1).
    Friend Shared ReadOnly HeldLightBack As Color = Color.FromArgb(255, 243, 205)
    Friend Shared ReadOnly HeldLightFore As Color = Color.FromArgb(124, 82, 0)
    Friend Shared ReadOnly HeldLightSelBack As Color = Color.FromArgb(254, 232, 165)
    Friend Shared ReadOnly HeldLightSelFore As Color = Color.FromArgb(106, 68, 0)
    Friend Shared ReadOnly HeldDarkBack As Color = Color.FromArgb(68, 48, 12)
    Friend Shared ReadOnly HeldDarkFore As Color = Color.FromArgb(255, 206, 86)
    Friend Shared ReadOnly HeldDarkSelBack As Color = Color.FromArgb(92, 65, 16)
    Friend Shared ReadOnly HeldDarkSelFore As Color = Color.FromArgb(255, 218, 117)

    ' What waits for the owner, one column per inbox kind (pq inbox): the grid column, its header, the kind, default
    ' width, and what the kind means to the owner.
    Friend Shared ReadOnly InboxColumns As (Column As String, Header As String, Kind As String, Width As Integer, Meaning As String, HeaderTip As String)() = {
        ("colAsk", "Questions", "questions", 68, "waiting for your answers (BlockQuestions)", "Tickets waiting for your answers (BlockQuestions; click a cell to list them)"),
        ("colTest", "Manual Test", "tests", 76, "waiting for your manual test (BlockNeedUserTest)", "Tickets waiting for your manual check (BlockNeedUserTest; click a cell to list them)"),
        ("colOutside", "External", "outside", 64, "waiting for someone outside the project (BlockExternal)", "Tickets waiting on an external party or store review (BlockExternal; click a cell to list them)"),
        ("colChain", "Blocked", "chain", 56, "waiting for another ticket, here or in another project (BlockByOtherTask)", "Tickets waiting on another ticket to finish first (BlockByOtherTask; click a cell to list them)"),
        ("colUnbuilt", "To Verify", "unbuilt", 70, "built, waiting for the audit to Verified (Implemented)", "Implemented tickets waiting for final verification or release build (Implemented; click a cell to list them)")
    }

    ' The inbox takes seconds to read (every ledger, the chain walk): it is read on load, by Refresh and every
    ' 15th tick (60 s) when any source ledger/queue file changed, never twice at once.
    Private _inbox As InboxSnapshot = Nothing
    Private _isInboxBusy As Boolean = False
    Private _lastInboxStamp As String = ""
    Private _latestHealthBadge As PortfolioHealthBadgeSummary = Nothing
    ' The whole queue in walk order ('pq dry-run -All -Json', TASK-FLOW 0.68 section 44): read like the inbox - on load,
    ' by Refresh and with the inbox ticks when a source changed, in the background, never twice at once.
    Private _walk As WalkSnapshot = Nothing
    Private _isWalkBusy As Boolean = False
    Private _walkPendingForce As Boolean = False
    Private _lastWalkStamp As String = ""
    Private _shownWalk As WalkSnapshot = Nothing
    Private _lastQueueStamp As String = ""
    Private _lastPassesStamp As String = ""
    Private _lastReposRenderSig As String = ""
    Private _lastWorkersRenderSig As String = ""
    Private _lastWalkRenderSig As String = ""
    Private _lastHealthBadgeRenderSig As String = ""
    Private _lastDetachedBroadcastSig As String = ""
    Private _lastWorkspaceBroadcastSig As String = ""
    Private _deferredRefreshPending As Boolean = False
    Private _deferredReleasesPending As Boolean = False
    Private _lastGridThemeDark As Boolean? = Nothing
    Private _lastUnacceptedCount As Integer = 0
    Private _lastStalledCount As Integer = 0
    Private _latestQueue As QueueSnapshot = Nothing
    Private _latestWorkers As New List(Of WorkerInfo)()
    Private _latestPasses As New List(Of PassInfo)()
    Private _latestStopInfo As StopInfo = Nothing
    Private _stopWorkerBusy As Boolean = False

    Public Sub New()
        InitializeComponent()
        _boldRepos = New Font(dgvRepos.Font, FontStyle.Bold)
        _boldWorkers = New Font(dgvWorkers.Font, FontStyle.Bold)
        _baseTitle = Me.Text
        _windowManager = New WindowManager(Me)
        RegisterWindowFactories()
        SessionYieldController.DefaultInstance.AttachRegistry(SessionRegistry.DefaultInstance)
        ProjectWorkspaceHooks.SelectiveSessionHandler = AddressOf OnProjectWorkspaceSelectiveSession
        InitializeLauncherHooks()
        InitializeVoiceHooks()
        ConfigureGrids()
        InitReleasesTab()
        InitToolbarMenus()
    End Sub

    Private Sub RegisterWindowFactories()
        _windowManager.RegisterFactory(WindowManager.KindNewSpec,
            Function(inst As String) As Form
                Dim projKey = If(inst, "").Trim()
                If projKey.StartsWith("project:", StringComparison.OrdinalIgnoreCase) Then
                    projKey = projKey.Substring("project:".Length)
                End If
                Dim form As New FormNewSpec(projKey)
                AddHandler form.SpecDrafted, AddressOf OnSpecDrafted
                Return form
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindDailyReport,
            Function(inst As String) As Form
                Return New FormReportView(ReportViewKind.DailyReport)
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindOpenProblems,
            Function(inst As String) As Form
                Return New FormReportView(ReportViewKind.OpenProblems)
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindDryRunPreview,
            Function(inst As String) As Form
                Return New FormReportView(ReportViewKind.DryRunPreview)
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindDoctor,
            Function(inst As String) As Form
                Return New FormDoctor()
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindProviders,
            Function(inst As String) As Form
                Dim form As New FormProviders()
                AddHandler form.ProvidersSaved, AddressOf OnProvidersSaved
                Return form
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindRegister,
            Function(inst As String) As Form
                Dim form As New FormRegister()
                AddHandler form.RepositoryRegistered, AddressOf OnRepositoryRegistered
                Return form
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindProviderLimits,
            Function(inst As String) As Form
                Dim form As New FormProviderLimits() With {
                    .OpenProvidersCallback = AddressOf OpenProvidersWindow
                }
                form.AttachDaemonClient(_daemonClient)
                AddHandler form.ProvidersChanged, AddressOf OnLimitsProvidersChanged
                Return form
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindPanelProjects,
            Function(inst As String) As Form
                Return CreateDetachedPanel(DetachedPanelSurface.Projects, inst)
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindPanelQueue,
            Function(inst As String) As Form
                Return CreateDetachedPanel(DetachedPanelSurface.Queue, inst)
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindPanelReleases,
            Function(inst As String) As Form
                Return CreateDetachedPanel(DetachedPanelSurface.Releases, inst)
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindPanelWorkers,
            Function(inst As String) As Form
                Return CreateDetachedPanel(DetachedPanelSurface.Workers, inst)
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindPanelPasses,
            Function(inst As String) As Form
                Return CreateDetachedPanel(DetachedPanelSurface.Passes, inst)
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindProjectWorkspace,
            Function(inst As String) As Form
                Dim repo = _repos.FirstOrDefault(Function(r) String.Equals(r.Key, inst, StringComparison.OrdinalIgnoreCase))
                If repo Is Nothing Then
                    Throw New InvalidOperationException($"Project '{inst}' is not registered.")
                End If
                Return CreateProjectWorkspace(repo)
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindSessions,
            Function(inst As String) As Form
                Return New FormSessionsPanel(
                    SessionRegistry.DefaultInstance,
                    SessionYieldController.DefaultInstance,
                    reposProvider:=Function() _repos.ToList(),
                    workersProvider:=Function() _latestWorkers.ToList(),
                    passesProvider:=Function() _latestPasses.ToList(),
                    openTicketSpec:=Sub(repoKey As String, ticketId As String)
                                        If Not IsDisposed Then OpenTicketSpec(repoKey, ticketId)
                                    End Sub,
                    logMessage:=Sub(msg As String)
                                    If Not IsDisposed AndAlso Not String.IsNullOrWhiteSpace(msg) Then LogConsole(msg)
                                End Sub)
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindVoiceSettings,
            Function(inst As String) As Form
                Dim globalEnabled = If(_savedState IsNot Nothing, _savedState.VoiceGlobalHotkeyEnabled, False)
                Dim hotkeySpec = GetEffectiveVoiceHotkeySpec()
                Dim form As New FormVoiceSettings(globalEnabled, hotkeySpec)
                AddHandler form.VoiceSettingsSaved, AddressOf OnVoiceSettingsSaved
                Return form
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindBuildLauncher,
            Function(inst As String) As Form
                Return New FormBuildLauncher(inst)
            End Function)
        _windowManager.RegisterFactory(WindowManager.KindCommandPalette,
            Function(inst As String) As Form
                Return CreateCommandPaletteForm()
            End Function)
    End Sub

    Private Function CreateProjectWorkspace(repo As RepoInfo) As FormProjectWorkspace
        Dim callbacks As New ProjectWorkspaceHostCallbacks With {
            .OpenTicketSpec = Sub(repoKey As String, ticketId As String)
                                  If Not IsDisposed Then OpenTicketSpec(repoKey, ticketId)
                              End Sub,
            .OpenRawQueueFile = Sub(targetRepo As RepoInfo)
                                    If Not IsDisposed AndAlso targetRepo IsNot Nothing Then OpenProjectTicketQueue(targetRepo)
                                End Sub,
            .OpenNewSpec = Sub(repoKey As String)
                               If Not IsDisposed Then ShowNewSpec(repoKey)
                           End Sub,
            .OpenBuildLauncher = Sub(repoKey As String)
                                     If Not IsDisposed Then OpenBuildLauncher(repoKey)
                                 End Sub,
            .NotifyPortfolioMutation = Sub(reason As String)
                                           If IsDisposed Then Return
                                           If Not String.IsNullOrWhiteSpace(reason) Then LogConsole(reason)
                                           RefreshAll()
                                           RefreshWalkAsync(force:=True)
                                       End Sub,
            .RequestPortfolioRefresh = Sub()
                                           If IsDisposed Then Return
                                           If btnRefreshNow.Enabled Then
                                               btnRefreshNow.PerformClick()
                                           Else
                                               RefreshAll()
                                           End If
                                       End Sub,
            .LogMessage = Sub(msg As String)
                              If Not IsDisposed AndAlso Not String.IsNullOrWhiteSpace(msg) Then LogConsole(msg)
                          End Sub
        }
        Return New FormProjectWorkspace(repo, callbacks)
    End Function

    Friend Function OpenProjectWorkspace(repoKey As String) As FormProjectWorkspace
        Dim cleanKey = If(repoKey, "").Trim()
        If cleanKey.Length = 0 Then Return Nothing
        Dim repo = _repos.FirstOrDefault(Function(r) String.Equals(r.Key, cleanKey, StringComparison.OrdinalIgnoreCase))
        If repo Is Nothing Then
            LogConsole($"'{cleanKey}' is not a registered project - cannot open its workspace.")
            Return Nothing
        End If
        Return OpenProjectWorkspace(repo)
    End Function

    Friend Function OpenProjectWorkspace(r As RepoInfo) As FormProjectWorkspace
        If r Is Nothing OrElse String.IsNullOrWhiteSpace(r.Key) Then Return Nothing
        Dim ws = _windowManager.OpenOrFocus(Of FormProjectWorkspace)(
            WindowManager.KindProjectWorkspace,
            r.Key,
            factory:=Function(inst) CreateProjectWorkspace(r),
            onCreated:=Sub(f)
                           f.ApplyPortfolioContext(r, _repos, _latestQueue, _walk, _releases, _latestStopInfo, _latestWorkers)
                           LogConsole($"Opened Project Workspace for '{r.Key}'.")
                       End Sub,
            onFocused:=Sub(f)
                           f.ApplyPortfolioContext(r, _repos, _latestQueue, _walk, _releases, _latestStopInfo, _latestWorkers)
                       End Sub)
        Return ws
    End Function

    Friend Function GetOpenProjectWorkspaces() As IReadOnlyList(Of FormProjectWorkspace)
        Return _windowManager.GetOpenWindows() _
            .Select(Function(info) TryCast(info.Form, FormProjectWorkspace)) _
            .Where(Function(f) f IsNot Nothing AndAlso Not f.IsDisposed) _
            .ToList()
    End Function

    Private Sub BroadcastProjectWorkspacesContext()
        Dim workspaces = GetOpenProjectWorkspaces()
        If workspaces.Count = 0 Then Return
        Dim broadcastSig = String.Join("|", _lastReposRenderSig, _lastWorkersRenderSig, _lastQueueStamp, _lastWalkRenderSig, _lastAppliedReleasesSig,
            If(_latestStopInfo Is Nothing, "none", $"{_latestStopInfo.Present}:{_latestStopInfo.Level}:{_latestStopInfo.Paused}:{_latestStopInfo.TargetStops.Count}"))
        If String.Equals(broadcastSig, _lastWorkspaceBroadcastSig, StringComparison.Ordinal) Then Return
        _lastWorkspaceBroadcastSig = broadcastSig
        For Each ws In workspaces
            Dim matchingRepo = _repos.FirstOrDefault(Function(r) String.Equals(r.Key, ws.RepoKey, StringComparison.OrdinalIgnoreCase))
            ws.ApplyPortfolioContext(matchingRepo, _repos, _latestQueue, _walk, _releases, _latestStopInfo, _latestWorkers)
        Next
    End Sub

    Private Function CreateDetachedPanel(surface As DetachedPanelSurface, instanceKey As String) As FormDetachedPanel
        Dim callbacks As New DetachedPanelHostCallbacks With {
            .RequestRefresh = Sub()
                                  If IsDisposed Then Return
                                  If btnRefreshNow.Enabled Then
                                      btnRefreshNow.PerformClick()
                                  Else
                                      RefreshAll()
                                  End If
                              End Sub,
            .OpenTicketSpec = Sub(repoKey As String, ticketId As String)
                                  If Not IsDisposed Then OpenTicketSpec(repoKey, ticketId)
                              End Sub,
            .OpenReleaseNotes = Sub(repoKey As String)
                                    If Not IsDisposed Then OpenProjectReleaseNotes(repoKey)
                                End Sub,
            .ListRepoQueued = Sub(r As RepoInfo)
                                  If Not IsDisposed AndAlso r IsNot Nothing Then ListRepoQueued(r)
                              End Sub,
            .ListInbox = Sub(r As RepoInfo, colName As String)
                             If Not IsDisposed AndAlso r IsNot Nothing Then ListInbox(r, colName)
                         End Sub,
            .ShowRepoActionsMenu = Sub(r As RepoInfo, screenPoint As Point)
                                       If Not IsDisposed AndAlso r IsNot Nothing Then ShowRepoActionsMenu(r, screenPoint)
                                   End Sub,
            .ShowWorkerActionsMenu = Sub(w As WorkerInfo, screenPoint As Point)
                                         If Not IsDisposed AndAlso w IsNot Nothing Then ShowWorkerActionsMenu(w, screenPoint)
                                     End Sub,
            .ToggleWorkerDrainStop = Function(w As WorkerInfo) As Task
                                         If IsDisposed OrElse w Is Nothing Then Return Task.CompletedTask
                                         Return RequestWorkerStopDrainOrCancelAsync(w, Nothing)
                                     End Function,
            .NotifySelection = Sub(repoKey As String, ticketId As String)
                                   If IsDisposed OrElse String.IsNullOrWhiteSpace(repoKey) Then Return
                                   txtSteer.Text = If(String.IsNullOrWhiteSpace(ticketId), repoKey, $"{repoKey}:{ticketId}")
                               End Sub,
            .SelectionBus = _windowManager.SelectionBus
        }
        Return New FormDetachedPanel(surface, instanceKey, callbacks)
    End Function

    Private Sub PublishMainSelection(projectKey As String, Optional ticketId As String = "")
        If _isRefreshing OrElse IsDisposed Then Return
        _windowManager.SelectionBus.Publish(projectKey, ticketId, SelectionLinkBus.MainWindowId)
    End Sub

    Friend Function OpenDetachedPanel(surface As DetachedPanelSurface, Optional projectKey As String = "") As FormDetachedPanel
        Dim kind = FormDetachedPanel.GetWindowKind(surface)
        Dim inst = FormDetachedPanel.BuildInstanceKey(projectKey)
        Dim snapshot = BuildDashboardSnapshot()
        Return _windowManager.OpenOrFocus(Of FormDetachedPanel)(
            kind,
            inst,
            onCreated:=Sub(f) f.ApplySnapshot(snapshot),
            onFocused:=Sub(f) f.ApplySnapshot(snapshot))
    End Function

    Private Function BuildDashboardSnapshot() As DashboardLiveSnapshot
        Return New DashboardLiveSnapshot With {
            .Repos = _repos,
            .Workers = _latestWorkers,
            .Passes = _latestPasses,
            .Queue = _latestQueue,
            .Walk = _walk,
            .Inbox = _inbox,
            .Releases = _releases,
            .StopInfo = _latestStopInfo,
            .CapturedAt = DateTime.Now
        }
    End Function

    Private Sub BroadcastDetachedPanelsSnapshot()
        Dim openWindows = _windowManager.GetOpenWindows()
        If openWindows.Count = 0 Then Return
        Dim panels = openWindows.Select(Function(info) TryCast(info.Form, FormDetachedPanel)).Where(Function(f) f IsNot Nothing AndAlso Not f.IsDisposed).ToList()
        If panels.Count = 0 Then Return
        Dim stopSig = If(_latestStopInfo Is Nothing, "", $"{If(_latestStopInfo.Present, "1", "0")}:{_latestStopInfo.Level}:{_latestStopInfo.TargetSummary()}")
        Dim broadcastSig = String.Join("|", _lastReposRenderSig, _lastWorkersRenderSig, stopSig, _lastPassesStamp, _lastQueueStamp, _lastWalkRenderSig, _lastAppliedReleasesSig, ThemeService.IsDark)
        If String.Equals(broadcastSig, _lastDetachedBroadcastSig, StringComparison.Ordinal) Then Return
        _lastDetachedBroadcastSig = broadcastSig
        Dim snapshot = BuildDashboardSnapshot()
        For Each panel In panels
            panel.ApplySnapshot(snapshot)
        Next
    End Sub

    Friend Function GetWorkspacePresets() As IReadOnlyList(Of WorkspacePreset)
        Return WorkspacePresetStore.GetAllPresets()
    End Function

    Friend Function GetLastActiveWorkspacePreset() As String
        Return WorkspacePresetStore.LoadCatalog().LastActivePreset
    End Function

    Friend Function CaptureMainWindowWorkspaceState() As WorkspaceMainWindowState
        Dim activeTab = ""
        If tabLeft.SelectedTab IsNot Nothing Then
            activeTab = If(Not String.IsNullOrWhiteSpace(tabLeft.SelectedTab.Name), tabLeft.SelectedTab.Name, tabLeft.SelectedTab.Text)
        End If
        Dim consoleHeight = If(_consoleCollapsed, _consoleExpandedHeight, pnlBottom.Height)
        Return WorkspacePresetStore.CaptureMainWindowState(
            Me,
            splitMain.SplitterDistance,
            splitRightMonitor.SplitterDistance,
            Math.Max(UiState.MinConsoleExpandedHeight, consoleHeight),
            _consoleCollapsed,
            activeTab)
    End Function

    Friend Function CaptureCurrentWorkspacePreset(presetName As String, Optional description As String = "") As WorkspacePreset
        Return WorkspacePresetStore.CaptureCurrentWorkspace(
            presetName,
            CaptureMainWindowWorkspaceState(),
            _windowManager.GetOpenWindows(),
            description)
    End Function

    Friend Sub ApplyMainWindowWorkspaceState(mw As WorkspaceMainWindowState)
        If mw Is Nothing OrElse IsDisposed Then Return

        If mw.X.HasValue AndAlso mw.Y.HasValue AndAlso mw.Width.HasValue AndAlso mw.Height.HasValue AndAlso mw.Width.Value > 0 AndAlso mw.Height.Value > 0 Then
            If Me.WindowState <> FormWindowState.Normal Then
                Me.WindowState = FormWindowState.Normal
            End If
            UiState.ApplyWindowBoundsSafely(Me, mw.X, mw.Y, mw.Width, mw.Height, mw.Maximized, mw.MonitorDeviceName)
        End If

        If mw.ConsoleHeight.HasValue Then
            _consoleExpandedHeight = Math.Max(UiState.MinConsoleExpandedHeight, mw.ConsoleHeight.Value)
        End If
        If mw.ConsoleCollapsed.HasValue Then
            _consoleCollapsed = mw.ConsoleCollapsed.Value
            If _consoleCollapsed Then
                pnlBottom.Height = pnlBottomBar.Height
                btnToggleConsole.Text = "▲ Console"
            Else
                pnlBottom.Height = _consoleExpandedHeight
                btnToggleConsole.Text = "▼ Console"
            End If
        ElseIf mw.ConsoleHeight.HasValue AndAlso Not _consoleCollapsed Then
            pnlBottom.Height = _consoleExpandedHeight
        End If

        If mw.MainSplitterDistance.HasValue OrElse mw.MonitorSplitterDistance.HasValue Then
            Dim tempState As New UiStateData With {
                .MainSplitterDistance = If(mw.MainSplitterDistance.HasValue, mw.MainSplitterDistance, splitMain.SplitterDistance),
                .MonitorSplitterDistance = If(mw.MonitorSplitterDistance.HasValue, mw.MonitorSplitterDistance, splitRightMonitor.SplitterDistance)
            }
            ApplySplitterConstraintsAndState(tempState)
        End If

        If Not String.IsNullOrWhiteSpace(mw.ActiveLeftTab) Then
            Dim target = mw.ActiveLeftTab.Trim()
            For Each page As TabPage In tabLeft.TabPages
                If page Is Nothing Then Continue For
                If String.Equals(page.Name, target, StringComparison.OrdinalIgnoreCase) OrElse
                   String.Equals(page.Text, target, StringComparison.OrdinalIgnoreCase) Then
                    tabLeft.SelectedTab = page
                    Exit For
                End If
            Next
        End If
    End Sub

    Friend Function RestoreWorkspacePreset(presetName As String) As WorkspaceRestoreResult
        Dim preset = WorkspacePresetStore.GetPreset(presetName)
        If preset Is Nothing Then
            LogConsole($"Workspace preset '{presetName}' was not found.")
            Return New WorkspaceRestoreResult With {.PresetName = If(presetName, "").Trim(), .Found = False}
        End If

        ApplyMainWindowWorkspaceState(preset.MainWindow)
        Dim result = _windowManager.RestoreWorkspacePreset(preset)
        BroadcastDetachedPanelsSnapshot()
        BroadcastProjectWorkspacesContext()
        WorkspacePresetStore.SetLastActivePreset(preset.Name)

        Dim msg = $"Restored workspace '{preset.Name}': {result.OpenedCount} opened, {result.FocusedCount} focused, {result.ClosedCount} closed."
        If result.SkippedWindows.Count > 0 Then
            msg &= $" Skipped unregistered: {String.Join(", ", result.SkippedWindows)}."
        End If
        If result.FailedWindows.Count > 0 Then
            msg &= $" Failed: {String.Join("; ", result.FailedWindows)}."
        End If
        LogConsole(msg)
        Return result
    End Function

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)

        ' 1. Restore persistent UI layout and state per APP-BEHAVIOUR Rule 9
        Dim state = UiState.Load()
        _savedState = state
        UiState.ApplyBoundsSafely(Me, state)

        chkAutoRefresh.Checked = state.AutoRefresh
        _suppressStayAliveEvent = True
        chkKeepDaemonAlive.Checked = state.KeepDaemonAlive
        _suppressStayAliveEvent = False
        _consoleCollapsed = state.ConsoleCollapsed
        _consoleExpandedHeight = Math.Max(UiState.MinConsoleExpandedHeight, state.ConsoleHeight)

        If _consoleCollapsed Then
            pnlBottom.Height = pnlBottomBar.Height
            btnToggleConsole.Text = "▲ Console"
        Else
            pnlBottom.Height = _consoleExpandedHeight
            btnToggleConsole.Text = "▼ Console"
        End If

        ApplySplitterConstraintsAndState(state)

        ' 2. Restore Theme
        Dim mode As AppThemeMode
        If [Enum].TryParse(Of AppThemeMode)(state.Theme, mode) Then
            ThemeService.Mode = mode
        Else
            ThemeService.Mode = AppThemeMode.System
        End If
        UpdateThemeButtonText()
        ThemeService.ApplyTheme(Me)
        ApplyPinNoticeTheme()
        ApplyToolbarMenuTheme()
        ApplyDaemonHealthAppearance()
        UpdateHealthBadgeAppearance(_latestHealthBadge)
        InitializeTrayService()
        InitializeVoiceHotkeys(state)
        InitializeCommandPaletteServices(state)

        ' 3. Display plain path summary with full paths in tooltips
        Dim scriptFound = File.Exists(PqCli.PqScriptPath)
        lblPqPath.Text = If(scriptFound, "Portfolio paths (hover)", "PQ script missing (hover)")
        tipMain.SetToolTip(lblPqPath, $"PQ script: {PqCli.PqScriptPath}{Environment.NewLine}Portfolio root: {PortfolioState.PortfolioRoot}")
        tipMain.SetToolTip(lblWorkers, $"Live robot workers currently running passes ({Path.Combine(PortfolioState.PortfolioRoot, "run", "worker-*.json")})")
        tipMain.SetToolTip(lblPasses, $"Most recent finished worker passes ({Path.Combine(PortfolioState.PortfolioRoot, "runs.jsonl")})")
        If Not scriptFound Then
            LogConsole($"pq.ps1 not found at {PqCli.PqScriptPath} - set SZA_PQ_SCRIPT to its full path.")
        End If

        WireEvents()
        RefreshAll()
        InitializeDaemonClient(state.KeepDaemonAlive)
    End Sub

    Protected Overrides Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        ' Re-apply splitter minimums and saved ratios after DPI scaling and maximized bounds have settled.
        ApplySplitterConstraintsAndState(_savedState)
        AlignSteerInput()
        ' Not the steer box: its placeholder is its only label and a focused box hides it.
        ActiveControl = btnStartLoop
    End Sub

    Private Sub ApplySplitterConstraintsAndState(state As UiStateData)
        Try
            If splitMain.Width > 200 Then
                Dim minLeft = Math.Min(LogicalToDeviceUnits(420), Math.Max(150, splitMain.Width \ 3))
                Dim minRight = Math.Min(LogicalToDeviceUnits(340), Math.Max(150, splitMain.Width \ 3))
                splitMain.Panel1MinSize = minLeft
                splitMain.Panel2MinSize = minRight
                Dim maxMain = Math.Max(minLeft, splitMain.Width - splitMain.SplitterWidth - minRight)
                Dim defaultMain = CInt(Math.Round(splitMain.Width * DefaultMainSplitterRatio))
                Dim desiredMain = If(state IsNot Nothing AndAlso state.MainSplitterDistance.HasValue, state.MainSplitterDistance.Value, defaultMain)
                splitMain.SplitterDistance = Math.Max(minLeft, Math.Min(maxMain, desiredMain))
            End If
        Catch
        End Try

        Try
            If splitRightMonitor.Height > 160 Then
                Dim minTop = Math.Min(LogicalToDeviceUnits(110), Math.Max(60, splitRightMonitor.Height \ 3))
                Dim minBot = Math.Min(LogicalToDeviceUnits(130), Math.Max(70, splitRightMonitor.Height \ 3))
                splitRightMonitor.Panel1MinSize = minTop
                splitRightMonitor.Panel2MinSize = minBot
                Dim maxMon = Math.Max(minTop, splitRightMonitor.Height - splitRightMonitor.SplitterWidth - minBot)
                Dim defaultMon = CInt(Math.Round(splitRightMonitor.Height * DefaultMonitorSplitterRatio))
                Dim desiredMon = If(state IsNot Nothing AndAlso state.MonitorSplitterDistance.HasValue, state.MonitorSplitterDistance.Value, defaultMon)
                splitRightMonitor.SplitterDistance = Math.Max(minTop, Math.Min(maxMon, desiredMon))
            End If
        Catch
        End Try
    End Sub

    Private Sub ConfigureGrids()
        ThemeService.EnableDoubleBuffering(dgvRepos)
        ThemeService.EnableDoubleBuffering(dgvWorkers)
        ThemeService.EnableDoubleBuffering(dgvPasses)
        ThemeService.EnableDoubleBuffering(dgvQueue)

        dgvRepos.Columns.Clear()
        AddTextColumn(dgvRepos, "colOrder", "#", 26, "Project priority order (1 runs first)")
        AddTextColumn(dgvRepos, "colKey", "Project", 100, "Registered project key (hover a row to see its folder path)")
        AddTextColumn(dgvRepos, "colRelease", "Release", 52, "Target release number currently in preparation")
        AddTextColumn(dgvRepos, "colStatus", "Status", 60, "Whether workers can pick tickets from this project (Enabled, Held, or Disabled)")
        AddButtonColumn(dgvRepos, "colActions", "Actions", "▾", 52, "Quick actions for this project")
        AddTextColumn(dgvRepos, "colQueued", "Queued", 70, "Ready tickets waiting for workers (click a cell to list them in the console)")
        For Each c In InboxColumns
            AddTextColumn(dgvRepos, c.Column, c.Header, c.Width, c.HeaderTip)
        Next
        AddTextColumn(dgvRepos, "colLastBuild", "Last build", 96, "Latest recorded build version and kind for this project")
        AddTextColumn(dgvRepos, "colGithub", "GitHub", 72, "Live and in-flight GitHub release version")

        dgvWorkers.Columns.Clear()
        AddTextColumn(dgvWorkers, "colSlot", "Slot", 36, "Worker slot number")
        AddTextColumn(dgvWorkers, "colWorkerAgent", "Provider", 140, "AI provider and model used by this worker")
        AddTextColumn(dgvWorkers, "colWorkerRepo", "Project", 90, "Project currently being worked")
        AddTextColumn(dgvWorkers, "colWorkerTicket", "Ticket", 105, "Ticket ID currently being worked (double-click to open its spec)")
        AddTextColumn(dgvWorkers, "colWorkerTitle", "Title", 90, "Short title of the active ticket")
        AddTextColumn(dgvWorkers, "colElapsed", "Running", 62, "Elapsed time for the current pass")
        AddTextColumn(dgvWorkers, "colSeen", "Last seen", 70, "Time since the worker last reported activity")
        AddTextColumn(dgvWorkers, "colWorkerAlive", "State", 76, "Worker process and stop state (Alive, Draining, After pass, Dead)")

        dgvPasses.Columns.Clear()
        AddTextColumn(dgvPasses, "colTime", "Finished", 82, "Date and time when the pass finished")
        AddTextColumn(dgvPasses, "colPassRepo", "Project", 82, "Project of the worked ticket")
        AddTextColumn(dgvPasses, "colPassTicket", "Ticket", 92, "Ticket ID worked in this pass (double-click to open its spec)")
        AddTextColumn(dgvPasses, "colStatusMove", "Status", 172, "Ticket status before and after the pass")
        AddTextColumn(dgvPasses, "colOutcome", "Outcome", 96, "Pass result (hover a cell for the exact internal outcome code)")
        AddTextColumn(dgvPasses, "colModel", "Model", 152, "AI provider and model used (hover a cell for complexity and estimated cost)")
        AddTextColumn(dgvPasses, "colCost", "Cost", 54, "Estimated pass cost in USD")
        AddTextColumn(dgvPasses, "colDur", "Duration (s)", 74, "Pass duration in seconds")
        AddTextColumn(dgvPasses, "colExit", "Exit Code", 62, "Worker process exit code (0 means normal exit)")

        dgvQueue.Columns.Clear()
        AddTextColumn(dgvQueue, "colQNum", "#", 34, "Queue walk position (1 runs first)")
        AddTextColumn(dgvQueue, "colQRepo", "Project", 110, "Project owning this queue entry")
        AddTextColumn(dgvQueue, "colQTicket", "Ticket", 95, "Ticket ID (blank for whole-project rows; double-click to open its spec)")
        AddTextColumn(dgvQueue, "colQTitle", "Title", 220, "Short title of the queued ticket")
        AddTextColumn(dgvQueue, "colQStatus", "Status", 105, "Current ticket status")
        AddTextColumn(dgvQueue, "colQState", "State", 145, "Whether workers will pick this row next or why it waits")
        AddTextColumn(dgvQueue, "colQFrees", "Unblocks", 68, "Number of other queued tickets waiting on this ticket to finish")

        ' The long-text column of each grid takes the free width of its pane.
        StretchColumn(dgvRepos, "colLastBuild", 96)
        StretchColumn(dgvWorkers, "colWorkerTitle", 90)
        StretchColumn(dgvQueue, "colQTitle", 160)
    End Sub

    Private Shared Sub StretchColumn(grid As DataGridView, name As String, minWidth As Integer)
        Dim col = grid.Columns(name)
        col.MinimumWidth = grid.LogicalToDeviceUnits(minWidth)
        col.AutoSizeMode = DataGridViewAutoSizeColumnMode.Fill
    End Sub

    Private Shared Sub AddTextColumn(grid As DataGridView, name As String, header As String, width As Integer, Optional headerTip As String = "")
        grid.Columns.Add(name, header)
        Dim col = grid.Columns(name)
        col.Width = grid.LogicalToDeviceUnits(width)
        col.SortMode = DataGridViewColumnSortMode.NotSortable
        If headerTip <> "" Then col.ToolTipText = headerTip
    End Sub

    Private Shared Sub AddButtonColumn(grid As DataGridView, name As String, header As String, text As String, width As Integer, Optional headerTip As String = "")
        Dim col As New DataGridViewButtonColumn With {
            .Name = name,
            .HeaderText = header,
            .Text = text,
            .UseColumnTextForButtonValue = True,
            .Width = grid.LogicalToDeviceUnits(width)
        }
        If headerTip <> "" Then col.ToolTipText = headerTip
        grid.Columns.Add(col)
    End Sub

    Private Sub WireEvents()
        AddHandler btnStartLoop.Click, Sub() Launch("Launching 'pq start' in a new terminal..", "start")
        AddHandler btnStartOne.Click, Sub() Launch("Launching 'pq start -MaxTickets 1' in a new terminal..", "start", "-MaxTickets", "1")
        AddHandler btnStartDrain.Click, Sub() Launch("Launching 'pq start -Drain' in a new terminal..", "start", "-Drain")
        AddHandler btnStop.Click, AddressOf BtnStop_Click
        AddHandler btnKill.Click, AddressOf BtnKill_Click
        AddHandler btnPause.Click, Async Sub() Await PauseWorkersAsync()
        AddHandler btnResume.Click, Async Sub() Await ResumeWorkersAsync()
        AddHandler btnReport.Click, AddressOf BtnReport_Click
        AddHandler btnCharts.Click, AddressOf BtnCharts_Click
        AddHandler btnStats.Click, AddressOf BtnStats_Click
        AddHandler btnProblems.Click, AddressOf BtnProblems_Click
        AddHandler btnAnswer.Click, AddressOf BtnAnswer_Click
        AddHandler btnNewSpec.Click, Sub() ShowNewSpec(SelectedRepoKey())
        AddHandler btnDictateTask.Click, Sub() StartVoiceTaskDictation(Me, SelectedRepoKey())
        AddHandler btnVoiceSettings.Click, AddressOf BtnVoiceSettings_Click
        AddHandler btnDoctor.Click, AddressOf BtnDoctor_Click
        AddHandler btnGuide.Click, AddressOf BtnGuide_Click
        AddHandler btnRegister.Click, AddressOf BtnRegister_Click
        AddHandler btnProviders.Click, AddressOf BtnProviders_Click
        AddHandler btnLimits.Click, AddressOf BtnLimits_Click
        AddHandler btnSessions.Click, AddressOf BtnSessions_Click
        AddHandler btnLauncher.Click, AddressOf BtnLauncher_Click
        AddHandler btnPalette.Click, Sub() OpenCommandPalette(Me)
        AddHandler btnAbout.Click, AddressOf BtnAbout_Click
        AddHandler btnTheme.Click, AddressOf BtnTheme_Click
        AddHandler lblHealthBadge.Click, Sub() OpenHealthHub()
        AddHandler lblHealthBadge.DpiChangedAfterParent, Sub() UpdateHealthBadgeWidth()
        AddHandler lblHealthBadge.FontChanged, Sub() UpdateHealthBadgeWidth()
        AddHandler btnPopoutProjects.Click, Sub() OpenDetachedPanel(DetachedPanelSurface.Projects)
        AddHandler btnPopoutQueue.Click, Sub() OpenDetachedPanel(DetachedPanelSurface.Queue)
        AddHandler btnPopoutWorkers.Click, Sub() OpenDetachedPanel(DetachedPanelSurface.Workers)
        AddHandler btnStopWorker.Click, AddressOf BtnStopWorker_Click
        AddHandler btnPopoutPasses.Click, Sub() OpenDetachedPanel(DetachedPanelSurface.Passes)

        AddHandler btnOpenQueue.Click, AddressOf BtnOpenQueue_Click
        AddHandler btnDryRun.Click, AddressOf BtnDryRun_Click
        AddHandler btnArrange.Click, AddressOf BtnArrange_Click
        AddHandler btnUp.Click, Sub() MoveProjectAsync(-1)
        AddHandler btnDown.Click, Sub() MoveProjectAsync(1)
        AddHandler btnPin.Click, Sub() SteerAsync("pin", "Pin Top", requireTicket:=True)
        AddHandler btnRunNow.Click, Sub() RunNowAsync()
        AddHandler btnHold.Click, Sub() SteerAsync("hold", "Hold", requireTicket:=False)
        AddHandler btnRelease.Click, Sub() SteerAsync("release", "Release", requireTicket:=False)
        AddHandler btnDismissPinNotice.Click, Sub() pnlPinNotice.Visible = False
        AddHandler txtSteer.TextChanged, Sub() UpdateSteerTargetButtons()

        AddHandler dgvRepos.CellClick, AddressOf DgvRepos_CellClick
        AddHandler dgvRepos.CellDoubleClick, AddressOf DgvRepos_CellDoubleClick
        AddHandler dgvRepos.CellMouseDown, AddressOf DgvRepos_CellMouseDown
        AddHandler dgvRepos.CellMouseUp, AddressOf DgvRepos_CellMouseUp
        AddHandler dgvRepos.MouseUp, Sub() If _deferredRefreshPending OrElse _deferredReleasesPending Then BeginInvoke(Sub() FlushDeferredRefreshIfIdle())
        AddHandler dgvRepos.SelectionChanged, AddressOf DgvRepos_SelectionChanged
        AddHandler dgvWorkers.CellMouseUp, AddressOf DgvWorkers_CellMouseUp
        AddHandler dgvWorkers.MouseUp, Sub() If _deferredRefreshPending OrElse _deferredReleasesPending Then BeginInvoke(Sub() FlushDeferredRefreshIfIdle())
        AddHandler dgvWorkers.SelectionChanged, AddressOf DgvWorkers_SelectionChanged
        AddHandler dgvWorkers.CellDoubleClick, Sub(s, e) SteerAndOpenFromRow(dgvWorkers, e.RowIndex, "colWorkerRepo", "colWorkerTicket")
        AddHandler dgvPasses.MouseUp, Sub() If _deferredRefreshPending OrElse _deferredReleasesPending Then BeginInvoke(Sub() FlushDeferredRefreshIfIdle())
        AddHandler dgvPasses.SelectionChanged, AddressOf DgvPasses_SelectionChanged
        AddHandler dgvPasses.CellDoubleClick, Sub(s, e) SteerAndOpenFromRow(dgvPasses, e.RowIndex, "colPassRepo", "colPassTicket")
        If _dgvReleases IsNot Nothing Then AddHandler _dgvReleases.CellClick, AddressOf DgvReleases_CellClick
        AddHandler dgvQueue.CellClick, Sub(s, e) SteerFromRow(dgvQueue, e.RowIndex, "colQRepo", "colQTicket")
        AddHandler dgvQueue.CellMouseUp, AddressOf DgvQueue_CellMouseUp
        AddHandler dgvQueue.MouseUp, Sub() If _deferredRefreshPending OrElse _deferredReleasesPending Then BeginInvoke(Sub() FlushDeferredRefreshIfIdle())
        AddHandler dgvQueue.SelectionChanged, AddressOf DgvQueue_SelectionChanged
        AddHandler dgvQueue.CellDoubleClick, Sub(s, e) SteerAndOpenFromRow(dgvQueue, e.RowIndex, "colQRepo", "colQTicket")

        AddHandler splBottom.SplitterMoved, AddressOf SplBottom_SplitterMoved
        AddHandler splBottom.DoubleClick, AddressOf BtnToggleConsole_Click

        AddHandler btnToggleConsole.Click, AddressOf BtnToggleConsole_Click
        AddHandler btnClearConsole.Click, Sub() txtConsole.Clear()
        AddHandler btnCopyConsole.Click, AddressOf BtnCopyConsole_Click
        ' The file changes only when pq syncs it (each pass end, every steering verb); the button syncs first, so a
        ' ticket written or moved in a repository since then shows up now.
        AddHandler btnRefreshNow.Click, Async Sub()
                                            Await RunLoggedAsync(btnRefreshNow, "sync")
                                            If IsDisposed Then Return
                                            If IsDaemonConnected() Then
                                                Dim freshSnap = Await _daemonClient.RequestSnapshotAsync(refresh:=True)
                                                If IsDisposed Then Return
                                                If freshSnap IsNot Nothing AndAlso Not chkAutoRefresh.Checked Then ApplyDaemonSnapshot(freshSnap, forceApply:=True)
                                            End If
                                            RefreshInboxAsync(force:=True)
                                            RefreshReleasesAsync(force:=True)
                                            RefreshWalkAsync(force:=True)
                                        End Sub
        AddHandler chkAutoRefresh.CheckedChanged, Sub()
                                                      If chkAutoRefresh.Checked AndAlso IsDaemonConnected() Then
                                                          ScheduleDaemonSnapshotPull(immediate:=True)
                                                      End If
                                                  End Sub
        AddHandler chkKeepDaemonAlive.CheckedChanged, AddressOf ChkKeepDaemonAlive_CheckedChanged
        AddHandler tabLeft.SelectedIndexChanged, Sub()
                                                     If tabLeft.SelectedTab Is tabQueue AndAlso _walk Is Nothing Then
                                                         RefreshWalkAsync(force:=False)
                                                     End If
                                                 End Sub

        AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
    End Sub

    Protected Overrides Sub OnKeyDown(e As KeyEventArgs)
        MyBase.OnKeyDown(e)
        If _windowManager.TryHandleDictationHotkey(Me, e) Then Return
        If e.KeyCode = Keys.F1 Then
            InvokeOnClick(btnGuide, EventArgs.Empty)
            e.Handled = True
        ElseIf e.KeyCode = Keys.F5 Then
            If btnRefreshNow.Enabled Then btnRefreshNow.PerformClick()
            e.Handled = True
        ElseIf e.Control AndAlso e.KeyCode = Keys.N Then
            btnNewSpec.PerformClick()
            e.Handled = True
        ElseIf e.Control AndAlso e.KeyCode = Keys.R Then
            InvokeOnClick(btnRegister, EventArgs.Empty)
            e.Handled = True
        ElseIf e.Control AndAlso e.KeyCode = Keys.D Then
            InvokeOnClick(btnDoctor, EventArgs.Empty)
            e.Handled = True
        ElseIf e.Control AndAlso e.Shift AndAlso e.KeyCode = Keys.S Then
            btnSessions.PerformClick()
            e.Handled = True
        ElseIf e.Control AndAlso e.Shift AndAlso e.KeyCode = Keys.B Then
            btnLauncher.PerformClick()
            e.Handled = True
        ElseIf e.Control AndAlso e.KeyCode = Keys.L Then
            btnLimits.PerformClick()
            e.Handled = True
        ElseIf e.Control AndAlso e.KeyCode = Keys.G Then
            btnCharts.PerformClick()
            e.Handled = True
        ElseIf e.Control AndAlso e.KeyCode = Keys.T Then
            btnStats.PerformClick()
            e.Handled = True
        End If
    End Sub

    Private Sub BtnTheme_Click(sender As Object, e As EventArgs)
        Select Case ThemeService.Mode
            Case AppThemeMode.System
                ThemeService.Mode = AppThemeMode.Dark
            Case AppThemeMode.Dark
                ThemeService.Mode = AppThemeMode.Light
            Case Else
                ThemeService.Mode = AppThemeMode.System
        End Select
        UpdateThemeButtonText()
    End Sub

    Private Sub UpdateThemeButtonText()
        Dim modeText = ThemeService.Mode.ToString()
        If ThemeService.Mode = AppThemeMode.System Then
            modeText &= If(ThemeService.IsDark, " (Dark)", " (Light)")
        End If
        btnTheme.Text = $"Theme: {modeText}"
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        UpdateThemeButtonText()
        ThemeService.ApplyTheme(Me)
        ApplyPinNoticeTheme()
        ApplyToolbarMenuTheme()
        ApplyDaemonHealthAppearance()
        UpdateHealthBadgeAppearance(_latestHealthBadge)
        _trayService?.ApplyTheme()
        If _repoActionMenu IsNot Nothing Then ThemeService.ApplyMenuTheme(_repoActionMenu, ThemeService.Palette)
        If _workerActionMenu IsNot Nothing Then ThemeService.ApplyMenuTheme(_workerActionMenu, ThemeService.Palette)
        If _queueActionMenu IsNot Nothing Then ThemeService.ApplyMenuTheme(_queueActionMenu, ThemeService.Palette)
        _lastPassesStamp = ""
        _lastQueueStamp = ""
        _lastReposRenderSig = ""
        _lastWorkersRenderSig = ""
        _lastWalkRenderSig = ""
        _lastAppliedReleasesSig = ""
        _lastHealthBadgeRenderSig = ""
        _lastDetachedBroadcastSig = ""
        _lastWorkspaceBroadcastSig = ""
        _lastAppliedHealthSig = ""
        RefreshAll()
        FillReleasesGrid()
    End Sub

    Private Sub BtnToggleConsole_Click(sender As Object, e As EventArgs)
        If _consoleCollapsed Then
            pnlBottom.Height = Math.Max(_consoleExpandedHeight, UiState.MinConsoleExpandedHeight)
            btnToggleConsole.Text = "▼ Console"
            _consoleCollapsed = False
        Else
            _consoleExpandedHeight = Math.Max(pnlBottom.Height, UiState.MinConsoleExpandedHeight)
            pnlBottom.Height = pnlBottomBar.Height
            btnToggleConsole.Text = "▲ Console"
            _consoleCollapsed = True
        End If
    End Sub

    Private Sub SplBottom_SplitterMoved(sender As Object, e As SplitterEventArgs)
        If Not _consoleCollapsed AndAlso pnlBottom.Height > pnlBottomBar.Height + 20 Then
            _consoleExpandedHeight = Math.Max(UiState.MinConsoleExpandedHeight, pnlBottom.Height)
        End If
    End Sub

    Private Sub BtnCopyConsole_Click(sender As Object, e As EventArgs)
        If txtConsole.TextLength > 0 Then
            Clipboard.SetText(txtConsole.Text)
            LogConsole("Console contents copied to clipboard.")
        End If
    End Sub

    Public Sub LogConsole(msg As String)
        Dim stamp = DateTime.Now.ToString("HH:mm:ss")
        Dim clean = PqCli.StripAnsi(msg)
        If txtConsole.TextLength > ConsoleMaxChars Then
            txtConsole.Text = txtConsole.Text.Substring(txtConsole.TextLength - ConsoleMaxChars \ 2)
        End If
        txtConsole.AppendText($"[{stamp}] {clean.TrimEnd()}{Environment.NewLine}")
        txtConsole.SelectionStart = txtConsole.TextLength
        txtConsole.ScrollToCaret()
    End Sub

    Friend Shared Function FormatAgentModel(agent As String, model As String) As String
        ' "gemini/gemini-4-neon-high" repeats the provider: show "gemini/4-neon-high".
        If agent <> "" AndAlso model.StartsWith(agent & "-", StringComparison.OrdinalIgnoreCase) Then model = model.Substring(agent.Length + 1)
        If agent <> "" AndAlso model <> "" Then Return $"{agent}/{model}"
        Return If(model <> "", model, agent)
    End Function

    Friend Shared Function PassOutcomeColor(outcome As String, moved As Boolean, p As ThemePalette) As Color
        Select Case PortfolioState.ClassifyPassOutcome(outcome, moved)
            Case "success" : Return p.StatusSuccess
            Case "warning" : Return p.StatusWarning
            Case "neutral" : Return p.TextMuted
            Case Else : Return p.StatusDanger
        End Select
    End Function

    Private Shared Function ReadLocalRefreshState(queue As QueueSnapshot) As (StopInfo As StopInfo, Workers As List(Of WorkerInfo), Repos As List(Of RepoInfo))
        Dim listings = PortfolioState.ListRefreshFiles(queue)
        Dim stopInfo = PortfolioState.GetStopInfo(listings)
        Dim workers = PortfolioState.GetActiveWorkers(listings)
        Dim repos = PortfolioState.GetRepos(queue, listings)
        Return (stopInfo, workers, repos)
    End Function

    Public Sub RefreshAll()
        If _isRefreshing Then Return
        If IsUserInteractingWithGridMenu() Then
            _deferredRefreshPending = True
            Return
        End If
        _isRefreshing = True

        Try
            Dim useDaemonSnap = (_daemonSnapshot IsNot Nothing AndAlso IsDaemonConnected())
            Dim queue As QueueSnapshot
            Dim stopInfo As StopInfo
            Dim workers As List(Of WorkerInfo)
            Dim repos As List(Of RepoInfo)
            If useDaemonSnap Then
                queue = If(_daemonSnapshot.Queue, New QueueSnapshot())
                stopInfo = If(_daemonSnapshot.StopInfo, New StopInfo())
                workers = If(_daemonSnapshot.Workers, New List(Of WorkerInfo)())
                repos = If(_daemonSnapshot.Repos, New List(Of RepoInfo)())
            Else
                queue = PortfolioState.ReadQueue()
                Dim localSnap = ReadLocalRefreshState(queue)
                stopInfo = localSnap.StopInfo
                workers = localSnap.Workers
                repos = localSnap.Repos
            End If
            Dim liveCount = workers.Where(Function(w) w.Alive).Count()
            _repos = repos
            _latestQueue = queue
            _latestWorkers = workers
            _latestStopInfo = stopInfo
            Dim isDarkNow = ThemeService.IsDark
            Dim themeSame = _lastGridThemeDark.HasValue AndAlso _lastGridThemeDark.Value = isDarkNow
            _lastGridThemeDark = isDarkNow
            Dim p = ThemeService.Palette

            ' 1. Banner and Pause/Resume controls
            If Not _pauseToggleBusy Then
                SetControlEnabledIfChanged(btnPause, Not stopInfo.Paused)
                SetControlEnabledIfChanged(btnResume, stopInfo.Paused)
                ' Only the one that applies is on the bar.
                SetControlVisibleIfChanged(btnPause, Not stopInfo.Paused)
                SetControlVisibleIfChanged(btnResume, stopInfo.Paused)
            End If

            Dim pauseSuffix = If(stopInfo.Paused, "  [PAUSED]", "")
            Dim targetCountSuffix = If(stopInfo.TargetStops.Count > 0, $"  [+{stopInfo.TargetStops.Count} target stop]", "")
            If stopInfo.Present AndAlso liveCount > 0 Then
                SetControlBackColorIfChanged(pnlBanner, Color.FromArgb(140, 30, 30))
                SetControlTextIfChanged(lblStatus, $"🛑 STOP ({stopInfo.Level}) - draining {liveCount} worker(s)..{pauseSuffix}{targetCountSuffix}")
            ElseIf stopInfo.Present Then
                SetControlBackColorIfChanged(pnlBanner, Color.FromArgb(90, 40, 40))
                SetControlTextIfChanged(lblStatus, $"⏹ STOPPED ({stopInfo.Level}) - the next start clears it{pauseSuffix}{targetCountSuffix}")
            ElseIf stopInfo.Paused Then
                SetControlBackColorIfChanged(pnlBanner, Color.FromArgb(145, 92, 10))
                SetControlTextIfChanged(lblStatus, $"⏸ PAUSED - {If(liveCount > 0, $"{liveCount} worker(s) finishing pass (click Resume to continue)", "click Resume to continue")}{targetCountSuffix}")
            ElseIf liveCount > 0 Then
                SetControlBackColorIfChanged(pnlBanner, Color.FromArgb(20, 90, 45))
                SetControlTextIfChanged(lblStatus, $"🟢 ACTIVE - {liveCount} worker(s) running{targetCountSuffix}")
            Else
                SetControlBackColorIfChanged(pnlBanner, If(isDarkNow, Color.FromArgb(22, 27, 34), Color.FromArgb(33, 43, 54)))
                SetControlTextIfChanged(lblStatus, $"⚪ READY - no workers running{targetCountSuffix}")
            End If

            ' 1b. Who spends tokens now: compact in caption to prevent clipping, full chain in tooltips
            Dim hasDaemonLimits = useDaemonSnap AndAlso _daemonSnapshot.ProviderLimits IsNot Nothing AndAlso _daemonSnapshot.ProviderLimits.Pools IsNot Nothing AndAlso _daemonSnapshot.ProviderLimits.Pools.Count > 0
            Dim providerCompact = If(hasDaemonLimits,
                PortfolioState.FormatProviderLineFromLimits(_daemonSnapshot.ProviderLimits, compact:=True),
                PortfolioState.GetProviderLine(compact:=True))
            Dim providerFull = If(hasDaemonLimits,
                PortfolioState.FormatProviderLineFromLimits(_daemonSnapshot.ProviderLimits, compact:=False),
                PortfolioState.GetProviderLine(compact:=False))
            Dim newTitle = If(providerCompact = "", _baseTitle, $"{_baseTitle}  |  Providers: {providerCompact}")
            If Not String.Equals(Me.Text, newTitle, StringComparison.Ordinal) Then
                Me.Text = newTitle
            End If
            Dim statusTip As New StringBuilder()
            statusTip.Append(lblStatus.Text)
            If stopInfo.TargetStops.Count > 0 Then statusTip.AppendLine().Append("Targeted stops: ").Append(stopInfo.TargetSummary())
            If providerFull <> "" Then statusTip.AppendLine().Append("Providers: ").Append(providerFull)
            SetToolTipIfChanged(lblStatus, statusTip.ToString())
            If providerFull <> "" Then
                SetToolTipIfChanged(btnProviders, $"Chooses which model providers spend tokens and in what order ('pq agents').{Environment.NewLine}Current: {providerFull}")
            End If

            ' 1c. The questions of every project, from the last inbox reading (".." while loading, "!" on error)
            If _inbox Is Nothing Then
                SetControlTextIfChanged(btnAnswer, "❓ Answer questions (..)")
            ElseIf _inbox.Ok Then
                SetControlTextIfChanged(btnAnswer, $"❓ Answer questions ({_inbox.Total("questions")})")
            Else
                SetControlTextIfChanged(btnAnswer, "❓ Answer questions (!)")
            End If

            ' 2. Queue top
            If Not queue.Present Then
                SetControlTextIfChanged(lblNextCandidate, "No portfolio queue yet - click Open Portfolio Queue to create one")
                SetToolTipIfChanged(lblNextCandidate, "Creates PORTFOLIO_QUEUE.md via 'pq queue -Init'")
            ElseIf _walk IsNot Nothing AndAlso _walk.Ok Then
                ' The walk the robots take, from the last reading: the rows that get a slot first.
                Dim nextRows = _walk.Rows.Where(Function(w) w.State = "planned").Take(3).Select(Function(w) w.Target).ToList()
                Dim orderText = If(_walk.Order = "list", "the queue's rows across projects", "projects by rank")
                SetControlTextIfChanged(lblNextCandidate, If(nextRows.Count = 0,
                    $"Order: {orderText} - nothing ready (read {_walk.ReadAt:HH:mm})",
                    $"Order: {orderText} - next: {String.Join(", ", nextRows)} (read {_walk.ReadAt:HH:mm})"))
                SetToolTipIfChanged(lblNextCandidate, $"Computed from the full execution plan (order={_walk.Order}) at {_walk.ReadAt:HH:mm:ss}")
            Else
                Dim top = PortfolioState.GetQueueTop(queue, repos)
                SetControlTextIfChanged(lblNextCandidate, If(top Is Nothing,
                    "Next up: no ready tickets",
                    $"Next up: {top.Target}{If(top.Status <> "", $" ({top.Status})", "")} - click Preview Plan for full order"))
                SetToolTipIfChanged(lblNextCandidate, "Quick preview from the queue file while the full execution plan finishes loading")
            End If

            ' 3. Workers - update in place when slot order is unchanged; skip when unchanged
            Dim workersRenderSig = BuildWorkersRenderSignature(workers, stopInfo, isDarkNow)
            If workersRenderSig <> _lastWorkersRenderSig OrElse dgvWorkers.Rows.Count <> workers.Count Then
                Dim sameWorkerSlots = (dgvWorkers.Rows.Count = workers.Count)
                If sameWorkerSlots Then
                    For i = 0 To workers.Count - 1
                        Dim existingSlot = dgvWorkers.Rows(i).Cells("colSlot").Value
                        If existingSlot Is Nothing OrElse Not String.Equals(existingSlot.ToString(), workers(i).Slot.ToString(CultureInfo.InvariantCulture), StringComparison.Ordinal) Then
                            sameWorkerSlots = False
                            Exit For
                        End If
                    Next
                End If

                Dim workersState As GridViewState = Nothing
                If Not sameWorkerSlots Then
                    workersState = SaveGridState(dgvWorkers, "colSlot")
                    ThemeService.BeginControlUpdate(dgvWorkers)
                    dgvWorkers.SuspendLayout()
                    dgvWorkers.Rows.Clear()
                End If

                Try
                    For i = 0 To workers.Count - 1
                        Dim w = workers(i)
                        Dim repoText = w.Repository
                        Dim ticketText = w.Ticket
                        If repoText = "" AndAlso w.DrainCarry <> "" Then
                            Dim colon = w.DrainCarry.IndexOf(":"c)
                            If colon > 0 Then
                                repoText = w.DrainCarry.Substring(0, colon)
                                ticketText = w.DrainCarry.Substring(colon + 1)
                            End If
                        End If
                        Dim idle = w.Alive AndAlso repoText = ""
                        Dim pinLabel = PortfolioState.FormatWorkerPinLabel(w)
                        Dim titleText = If(idle, "idle - waiting for work", w.Title)
                        If pinLabel <> "" Then
                            titleText = If(titleText <> "", $"{pinLabel} - {titleText}", pinLabel)
                        End If
                        Dim seenText = w.LastSeenText.Replace("last seen ", "")
                        Dim agentModel = FormatAgentModel(w.Agent, w.Model)
                        Dim effectiveStop = PortfolioState.GetEffectiveWorkerStopLevel(stopInfo, w)
                        Dim stopLabel = PortfolioState.FormatWorkerStopLabel(effectiveStop)
                        Dim aliveText = If(Not w.Alive, "Dead", If(stopLabel <> "", stopLabel, "Alive"))
                        Dim wRow As DataGridViewRow
                        If sameWorkerSlots Then
                            wRow = dgvWorkers.Rows(i)
                            SetCellValueIfChanged(wRow.Cells("colSlot"), w.Slot)
                            SetCellValueIfChanged(wRow.Cells("colWorkerAgent"), agentModel)
                            SetCellValueIfChanged(wRow.Cells("colWorkerRepo"), repoText)
                            SetCellValueIfChanged(wRow.Cells("colWorkerTicket"), ticketText)
                            SetCellValueIfChanged(wRow.Cells("colWorkerTitle"), titleText)
                            SetCellValueIfChanged(wRow.Cells("colElapsed"), w.Elapsed)
                            SetCellValueIfChanged(wRow.Cells("colSeen"), seenText)
                            SetCellValueIfChanged(wRow.Cells("colWorkerAlive"), aliveText)
                        Else
                            Dim idx = dgvWorkers.Rows.Add(w.Slot, agentModel, repoText, ticketText, titleText, w.Elapsed, seenText, aliveText)
                            wRow = dgvWorkers.Rows(idx)
                        End If
                        wRow.Tag = w
                        SetCellToolTipIfChanged(wRow.Cells("colSlot"), $"PID {w.Pid}")
                        SetCellToolTipIfChanged(wRow.Cells("colWorkerTitle"), pinLabel)
                        Dim stateTip = ""
                        If w.Alive AndAlso effectiveStop <> "" Then
                            Select Case effectiveStop
                                Case "drain"
                                    stateTip = $"Worker #{w.Slot} will finish its current ticket and exit without taking another one"
                                Case "pass"
                                    stateTip = $"Worker #{w.Slot} will exit after its current pass"
                                Case "halt"
                                    stateTip = $"Worker #{w.Slot} is halting immediately"
                                Case "kill"
                                    stateTip = $"Worker #{w.Slot} is being force-killed"
                            End Select
                        End If
                        If pinLabel <> "" Then
                            stateTip = If(stateTip <> "", stateTip & Environment.NewLine & pinLabel, pinLabel)
                        End If
                        SetCellToolTipIfChanged(wRow.Cells("colWorkerAlive"), stateTip)
                        Dim desiredFore = If(w.Alive AndAlso effectiveStop <> "", p.StatusWarning, If(idle, p.TextMuted, If(w.Alive, p.StatusSuccess, p.TextMuted)))
                        Dim desiredFont = If(w.Alive AndAlso (Not idle OrElse effectiveStop <> ""), _boldWorkers, Nothing)
                        If wRow.DefaultCellStyle.ForeColor <> desiredFore Then wRow.DefaultCellStyle.ForeColor = desiredFore
                        If wRow.DefaultCellStyle.Font IsNot desiredFont Then wRow.DefaultCellStyle.Font = desiredFont
                    Next
                    If Not sameWorkerSlots Then
                        RestoreGridState(dgvWorkers, workersState, "colSlot")
                    End If
                Finally
                    If Not sameWorkerSlots Then
                        dgvWorkers.ResumeLayout()
                        ThemeService.EndControlUpdate(dgvWorkers)
                    End If
                End Try
                ' A column that says "Alive" on every row says nothing: it shows only when a worker is dead or stopping.
                Dim showAlive = workers.Any(Function(w) Not w.Alive OrElse PortfolioState.GetEffectiveWorkerStopLevel(stopInfo, w) <> "")
                If dgvWorkers.Columns("colWorkerAlive").Visible <> showAlive Then
                    dgvWorkers.Columns("colWorkerAlive").Visible = showAlive
                End If
                _lastWorkersRenderSig = workersRenderSig
            End If
            UpdateStopWorkerButton()

            ' 4. Passes, newest first - rebuilt only when runs.jsonl, recent pass content, or theme changed
            Dim passesStamp = If(useDaemonSnap,
                $"daemon:{BuildPassesRenderSignature(_daemonSnapshot.RecentPasses)}",
                PortfolioState.GetRecentPassesStamp())
            If passesStamp <> _lastPassesStamp OrElse Not themeSame Then
                _lastPassesStamp = passesStamp
                _latestPasses = If(useDaemonSnap AndAlso _daemonSnapshot.RecentPasses IsNot Nothing,
                    _daemonSnapshot.RecentPasses.Take(25).ToList(),
                    PortfolioState.GetRecentPasses(25))
                Dim passesState As GridViewState = Nothing
                Dim samePassOrder = (dgvPasses.Rows.Count = _latestPasses.Count)
                If samePassOrder Then
                    For i = 0 To _latestPasses.Count - 1
                        Dim pItem = _latestPasses(i)
                        Dim finT = pItem.FinishedAt
                        If finT.Length >= 16 Then finT = finT.Substring(5, 11).Replace("T", " ")
                        Dim rowTime = If(dgvPasses.Rows(i).Cells("colTime").Value?.ToString(), "")
                        Dim rowTkt = If(dgvPasses.Rows(i).Cells("colPassTicket").Value?.ToString(), "")
                        If Not String.Equals(rowTime, finT, StringComparison.Ordinal) OrElse Not String.Equals(rowTkt, pItem.Id, StringComparison.Ordinal) Then
                            samePassOrder = False
                            Exit For
                        End If
                    Next
                End If

                If Not samePassOrder Then
                    passesState = SaveGridState(dgvPasses, "colTime", "colPassTicket")
                    ThemeService.BeginControlUpdate(dgvPasses)
                    dgvPasses.SuspendLayout()
                    dgvPasses.Rows.Clear()
                End If
                Dim anyBadExit = False
                Try
                    For i = 0 To _latestPasses.Count - 1
                        Dim pass = _latestPasses(i)
                        anyBadExit = anyBadExit OrElse pass.ExitCode <> 0
                        Dim finTime = pass.FinishedAt
                        If finTime.Length >= 16 Then finTime = finTime.Substring(5, 11).Replace("T", " ")
                        Dim move = If(pass.StatusBefore = "" AndAlso pass.StatusAfter = "", "", $"{pass.StatusBefore} → {pass.StatusAfter}")
                        Dim costText = If(pass.CostUsd.HasValue, $"${pass.CostUsd.Value.ToString("0.00", CultureInfo.InvariantCulture)}", "")
                        Dim durationText = Math.Round(pass.Seconds, 1).ToString("0.0", CultureInfo.InvariantCulture)
                        Dim exitCodeText = pass.ExitCode.ToString(CultureInfo.InvariantCulture)
                        Dim outcomeLabel = PortfolioState.FormatPassOutcomeLabel(pass.Outcome, pass.Moved)
                        Dim modelText = FormatAgentModel(pass.Agent, pass.Model)
                        Dim pRow As DataGridViewRow
                        If samePassOrder Then
                            pRow = dgvPasses.Rows(i)
                            SetCellValueIfChanged(pRow.Cells("colTime"), finTime)
                            SetCellValueIfChanged(pRow.Cells("colPassRepo"), pass.Repo)
                            SetCellValueIfChanged(pRow.Cells("colPassTicket"), pass.Id)
                            SetCellValueIfChanged(pRow.Cells("colStatusMove"), move)
                            SetCellValueIfChanged(pRow.Cells("colOutcome"), outcomeLabel)
                            SetCellValueIfChanged(pRow.Cells("colModel"), modelText)
                            SetCellValueIfChanged(pRow.Cells("colCost"), costText)
                            SetCellValueIfChanged(pRow.Cells("colDur"), durationText)
                            SetCellValueIfChanged(pRow.Cells("colExit"), exitCodeText)
                        Else
                            Dim idx = dgvPasses.Rows.Add(finTime, pass.Repo, pass.Id, move, outcomeLabel, modelText, costText, durationText, exitCodeText)
                            pRow = dgvPasses.Rows(idx)
                        End If
                        Dim outcomeColor = PassOutcomeColor(pass.Outcome, pass.Moved, p)
                        If pRow.Cells("colOutcome").Style.ForeColor <> outcomeColor Then pRow.Cells("colOutcome").Style.ForeColor = outcomeColor
                        SetCellToolTipIfChanged(pRow.Cells("colOutcome"), PortfolioState.FormatPassOutcomeTooltip(pass.Outcome, pass.Moved))
                        If pass.Complexity <> "" OrElse pass.CostUsd.HasValue Then
                            SetCellToolTipIfChanged(pRow.Cells("colModel"), $"agent={pass.Agent} model={pass.Model}" &
                                If(pass.Complexity <> "", $" complexity={pass.Complexity}", "") &
                                If(pass.CostUsd.HasValue, $" est=${pass.CostUsd.Value.ToString("0.0000", CultureInfo.InvariantCulture)}", ""))
                        End If
                    Next
                    If Not samePassOrder Then
                        RestoreGridState(dgvPasses, passesState, "colTime", "colPassTicket")
                    End If
                Finally
                    If Not samePassOrder Then
                        dgvPasses.ResumeLayout()
                        ThemeService.EndControlUpdate(dgvPasses)
                    End If
                End Try
                If dgvPasses.Columns("colExit").Visible <> anyBadExit Then
                    dgvPasses.Columns("colExit").Visible = anyBadExit
                End If
            End If

            ' 4b. The whole queue in the order the robots walk it (TASK-FLOW 0.68 section 44) - rebuilt only when
            ' PORTFOLIO_QUEUE.md, the walk reading or the theme changed. Until the first reading, the file's rows in file
            ' order.
            Dim walkNow = If(_walk IsNot Nothing AndAlso _walk.Ok, _walk, Nothing)
            Dim walkRenderSig = BuildWalkRenderSignature(walkNow)
            If queue.Stamp <> _lastQueueStamp OrElse Not themeSame OrElse walkRenderSig <> _lastWalkRenderSig Then
                _lastQueueStamp = queue.Stamp
                _shownWalk = walkNow
                _lastWalkRenderSig = walkRenderSig
                Dim queueState = SaveGridState(dgvQueue, "colQRepo", "colQTicket")
                ThemeService.BeginControlUpdate(dgvQueue)
                dgvQueue.SuspendLayout()
                Try
                    dgvQueue.Rows.Clear()
                    If walkNow IsNot Nothing Then
                        For Each w In walkNow.Rows
                            Dim idx = dgvQueue.Rows.Add(w.N, w.Repo, w.Id, w.Title, w.Status, w.StateText, If(w.Frees > 0, CStr(w.Frees), ""))
                            Dim qRow = dgvQueue.Rows(idx)
                            If w.Kind <> "ticket" Then
                                qRow.Cells("colQTicket").ToolTipText = "a project row: the project's own next ticket - no single spec to open"
                            End If
                            If w.Frees > 0 Then qRow.Cells("colQFrees").ToolTipText = $"{w.Frees} row(s) of the queue wait on it, directly or through others"
                            If w.State = "planned" Then
                                qRow.DefaultCellStyle.ForeColor = p.StatusSuccess
                            ElseIf w.Muted Then
                                qRow.DefaultCellStyle.ForeColor = p.TextMuted
                            End If
                        Next
                    Else
                        Dim n = 0
                        For Each q In queue.Rows.Select(Function(r) (Row:=r, Held:=False)).Concat(queue.Held.Select(Function(r) (Row:=r, Held:=True)))
                            n += 1
                            Dim idx = dgvQueue.Rows.Add(n, q.Row.Repo, If(q.Row.Id, ""), "", q.Row.Status, If(q.Held, "held (row)", "loading plan.."), "")
                            If q.Row.Id Is Nothing Then
                                dgvQueue.Rows(idx).Cells("colQTicket").ToolTipText = "a project row: every ticket of the project, in its own order - no single spec to open"
                            End If
                            If q.Held Then dgvQueue.Rows(idx).DefaultCellStyle.ForeColor = p.TextMuted
                        Next
                    End If
                    RestoreGridState(dgvQueue, queueState, "colQRepo", "colQTicket")
                Finally
                    dgvQueue.ResumeLayout()
                    ThemeService.EndControlUpdate(dgvQueue)
                End Try
            End If

            ' 5. Repositories - update in place when project keys/order are unchanged; skip when unchanged
            Dim releaseMap = BuildReleaseLookup()
            Dim reposRenderSig = BuildReposRenderSignature(repos, releaseMap, isDarkNow)
            If reposRenderSig <> _lastReposRenderSig OrElse dgvRepos.Rows.Count <> repos.Count Then
                Dim sameRepoKeys = (dgvRepos.Rows.Count = repos.Count)
                If sameRepoKeys Then
                    For i = 0 To repos.Count - 1
                        Dim existingKey = If(dgvRepos.Rows(i).Cells("colKey").Value?.ToString(), "")
                        If Not String.Equals(existingKey, repos(i).Key, StringComparison.Ordinal) Then
                            sameRepoKeys = False
                            Exit For
                        End If
                    Next
                End If

                Dim reposState As GridViewState = Nothing
                If Not sameRepoKeys Then
                    reposState = SaveGridState(dgvRepos, "colKey")
                    ThemeService.BeginControlUpdate(dgvRepos)
                    dgvRepos.SuspendLayout()
                    dgvRepos.Rows.Clear()
                End If

                Try
                    For idx = 0 To repos.Count - 1
                    Dim r = repos(idx)
                    Dim baseStatusText = If(r.IsHeld, If(r.RegistryHold, "Held (reg)", "Held"), If(r.Enabled, "Enabled", "Disabled"))
                    Dim statusText = If(r.ReleasePrepOpen, $"{baseStatusText} (finishing, prep: {r.ReleasePrepPhase}{If(r.FinishingChainCount > 0, $", {r.FinishingChainCount} left", "")})", If(r.ReleasePrepWarning <> "", $"{baseStatusText} (prep!)", baseStatusText))
                    Dim queuedText = ""
                    If r.RunnableRows > 0 AndAlso r.IdleRows > 0 Then
                        queuedText = $"{r.RunnableRows} (+{r.IdleRows} idle)"
                    ElseIf r.IdleRows > 0 Then
                        queuedText = $"0 ({r.IdleRows} idle)"
                    ElseIf r.RunnableRows > 0 Then
                        queuedText = CStr(r.RunnableRows)
                    End If

                    Dim row As DataGridViewRow
                    If sameRepoKeys Then
                        row = dgvRepos.Rows(idx)
                    Else
                        Dim addedIdx = dgvRepos.Rows.Add()
                        row = dgvRepos.Rows(addedIdx)
                    End If

                    SetCellValueIfChanged(row.Cells("colOrder"), idx + 1)
                    SetCellValueIfChanged(row.Cells("colKey"), r.Key)
                    Dim relCell = row.Cells("colRelease")
                    If r.CurrentRelease <> "" Then
                        SetCellValueIfChanged(relCell, r.CurrentRelease)
                        SetCellToolTipIfChanged(relCell, $"Current release in preparation: {r.CurrentRelease} (current-next-release in {PortfolioState.GetTicketQueuePath(r)})")
                        SetCellStyleColors(relCell, Color.Empty, Color.Empty, Color.Empty, Color.Empty, Nothing)
                    Else
                        SetCellValueIfChanged(relCell, "-")
                        SetCellToolTipIfChanged(relCell, $"No numeric current-next-release marker in {PortfolioState.GetTicketQueuePath(r)}")
                        SetCellStyleColors(relCell, p.TextMuted, Color.Empty, Color.Empty, Color.Empty, Nothing)
                    End If

                    Dim queuedCell = row.Cells("colQueued")
                    SetCellValueIfChanged(queuedCell, queuedText)
                    SetCellStyleColors(queuedCell, If(r.RunnableRows = 0 AndAlso r.IdleRows > 0, p.StatusWarning, Color.Empty), Color.Empty, Color.Empty, Color.Empty, Nothing)
                    row.Tag = r
                    Dim keyTip = r.Path
                    SetCellToolTipIfChanged(queuedCell, $"{r.RunnableRows} the runner would take, of {r.QueuedRows} rows in the queue file (blocked, idle-held, held and unknown rows are not taken)" &
                        If(r.IdleRows > 0, $"; {r.IdleRows} idle-held: passed over until edited or moved (click cell to list in console)", ""))
                    FillInboxCells(row, r.Key, p)
                    FillRepoReleaseCells(row, releaseMap, r.Key, p)
                    SetCellToolTipIfChanged(row.Cells("colOrder"), $"rank {r.Rank}")
                    SetCellToolTipIfChanged(row.Cells("colActions"), $"Actions for '{r.Key}': Quiz, New spec, Ticket queue, Explorer, VS Code, Claude, Hold/Release, Start worker")

                    Dim repoHealth As RepoHealthEntry = Nothing
                    Dim isDegraded = (_repoHealth.TryGetValue(r.Key, repoHealth) AndAlso repoHealth IsNot Nothing AndAlso repoHealth.IsDegraded)
                    Dim statusCell = row.Cells("colStatus")
                    If isDegraded Then
                        SetCellValueIfChanged(statusCell, FormatDegradedRepoStatus(statusText, repoHealth))
                        ApplyDegradedStatusCellStyle(statusCell, isDarkNow)
                        Dim degradedTip = BuildDegradedRepoTooltip(r, repoHealth)
                        SetCellToolTipIfChanged(statusCell, degradedTip)
                        keyTip = $"{r.Path}{Environment.NewLine}{degradedTip}"
                    Else
                        SetCellValueIfChanged(statusCell, statusText)
                        Dim repoStatusTip = ""
                        If r.IsHeld Then
                            ApplyHeldStatusCellStyle(statusCell, isDarkNow)
                        ElseIf r.Enabled AndAlso String.IsNullOrWhiteSpace(r.PermissionMode) Then
                            SetCellStyleColors(statusCell, p.StatusDanger, Color.Empty, Color.Empty, Color.Empty, Nothing)
                            repoStatusTip = "No permission mode is configured; worker start refuses. Set permissionMode in the registry."
                        ElseIf Not r.Enabled Then
                            SetCellStyleColors(statusCell, p.TextMuted, Color.Empty, Color.Empty, Color.Empty, Nothing)
                        Else
                            SetCellStyleColors(statusCell, p.StatusSuccess, Color.Empty, Color.Empty, Color.Empty, Nothing)
                        End If
                        If repoStatusTip = "" Then
                            If r.ReleasePrepOpen Then
                                Dim frozenNote = If(r.ReleasePrepPhase = "window-freeze" OrElse r.ReleasePrepPhase = "docs" OrElse r.ReleasePrepPhase = "gate", "; window freeze active", "")
                                Dim chainNote = If(r.FinishingChainCount > 0, $"; chain ({r.FinishingChainCount}): {r.FinishingChainSummary}", "")
                                repoStatusTip = $"Release preparation open - finishing release (phase: {r.ReleasePrepPhase}{frozenNote}{chainNote})"
                            ElseIf r.ReleasePrepWarning <> "" Then
                                repoStatusTip = r.ReleasePrepWarning
                            End If
                        End If
                        SetCellToolTipIfChanged(statusCell, repoStatusTip)
                    End If
                    SetCellToolTipIfChanged(row.Cells("colKey"), keyTip)
                Next

                If Not sameRepoKeys Then
                    RestoreGridState(dgvRepos, reposState, "colKey")
                End If
                Finally
                    If Not sameRepoKeys Then
                        dgvRepos.ResumeLayout()
                        ThemeService.EndControlUpdate(dgvRepos)
                    End If
                End Try
                _lastReposRenderSig = reposRenderSig
            End If
            UpdateSteerTargetButtons()
            BroadcastDetachedPanelsSnapshot()
            BroadcastProjectWorkspacesContext()

            Dim nightly = PortfolioState.GetNightlySummary()
            Dim healthBadge = PortfolioState.GetHealthBadgeSummary()
            _latestHealthBadge = healthBadge
            UpdateHealthBadgeAppearance(healthBadge)
            Dim activeLimitHolds = PortfolioState.GetActiveProviderLimitHolds()
            Dim activeSessions = SessionRegistry.DefaultInstance.GetActiveSessions()
            Dim stalledCount = If(_inbox IsNot Nothing AndAlso _inbox.Ok, _inbox.Stalled.Count, 0)
            Dim alertCount = stopInfo.TargetStops.Count + nightly.StaleCount + stalledCount
            _trayService?.UpdateStatus(stopInfo, liveCount, nightly, alertCount, _windowManager.OpenCount, chkAutoRefresh.Checked)
            _trayService?.UpdateHealthBadge(healthBadge)
            _notificationService?.Evaluate(workers, activeLimitHolds, nightly, _releases, activeSessions, _latestPasses)
        Catch ex As Exception
            LogConsole($"Refresh error: {ex.Message}")
        Finally
            _isRefreshing = False
        End Try
    End Sub

    ' The five counts of one project; ".." while loading, "!" if the read failed, "-" if skipped.
    ' A zero stays empty, unless Blocked carries unaccepted Implemented blockers (CANONR-0243).
    Private Sub FillInboxCells(row As DataGridViewRow, repoKey As String, p As ThemePalette)
        Dim placeholder As String = Nothing
        Dim reason As String = Nothing
        If _inbox Is Nothing Then
            placeholder = ".."
            reason = "Loading project counts.."
        ElseIf Not _inbox.Ok Then
            placeholder = "!"
            reason = $"Could not load counts: {_inbox.ErrorText}"
        ElseIf _inbox.Skipped.ContainsKey(repoKey) Then
            placeholder = "-"
            reason = $"Skipped while reading counts: {_inbox.Skipped(repoKey)}"
        End If
        For Each c In InboxColumns
            Dim cell = row.Cells(c.Column)
            If reason IsNot Nothing Then
                SetCellValueIfChanged(cell, placeholder)
                SetCellToolTipIfChanged(cell, reason)
                SetCellStyleColors(cell, If(placeholder = "!", p.StatusWarning, p.TextMuted), Color.Empty, Color.Empty, Color.Empty, Nothing)
                Continue For
            End If
            Dim n = _inbox.Tickets(repoKey, c.Kind).Count
            Dim unaccCount = If(c.Kind = "chain", _inbox.UnacceptedFor(repoKey).Count, 0)
            Dim cellText = ""
            If n > 0 AndAlso unaccCount > 0 Then
                cellText = $"{n}+{unaccCount}"
            ElseIf n > 0 Then
                cellText = CStr(n)
            ElseIf unaccCount > 0 Then
                cellText = $"+{unaccCount}"
            End If
            SetCellValueIfChanged(cell, cellText)
            Dim tip = $"{n} {c.Meaning}"
            If unaccCount > 0 Then tip &= $"; +{unaccCount} held only by unaccepted Implemented blocker(s)"
            tip &= $"; read {_inbox.ReadAt:HH:mm:ss}"
            If n > 0 OrElse unaccCount > 0 Then
                tip &= " - click to list them in the console"
                SetCellStyleColors(cell, p.StatusWarning, Color.Empty, Color.Empty, Color.Empty, Nothing)
            Else
                SetCellStyleColors(cell, Color.Empty, Color.Empty, Color.Empty, Color.Empty, Nothing)
            End If
            SetCellToolTipIfChanged(cell, tip)
        Next
    End Sub

    Private Async Sub RefreshInboxAsync(Optional force As Boolean = False)
        If _isInboxBusy Then Return
        Dim currentStamp = PortfolioState.GetInboxSourceStamp()
        If Not force AndAlso _inbox IsNot Nothing AndAlso _inbox.Ok AndAlso currentStamp = _lastInboxStamp Then Return

        _isInboxBusy = True
        Try
            Dim res = Await RunDaemonReadOrCliAsync("inbox", {"-Json"}, {"inbox", "-Json"})
            If IsDisposed Then Return
            Dim snap As InboxSnapshot
            If res.Success Then
                Try
                    snap = InboxSnapshot.Parse(res.Output)
                Catch ex As JsonException
                    snap = InboxSnapshot.Failed($"pq inbox -Json gave unreadable JSON ({ex.Message})")
                End Try
            Else
                snap = InboxSnapshot.Failed($"pq inbox -Json failed (exit {res.ExitCode}): {LastLines(res.Message, 2)}")
            End If
            ' A failure is logged once when it starts, not every minute it lasts.
            If Not snap.Ok AndAlso (_inbox Is Nothing OrElse _inbox.Ok) Then LogConsole(snap.ErrorText)
            If snap.Ok Then
                _lastInboxStamp = currentStamp
                If snap.Skipped.Count > 0 AndAlso (_inbox Is Nothing OrElse Not _inbox.Ok OrElse _inbox.Skipped.Count <> snap.Skipped.Count) Then
                    LogConsole("pq inbox skipped: " & String.Join("; ", snap.Skipped.Select(Function(kv) $"{kv.Key} - {kv.Value}")))
                End If
                If snap.Unaccepted.Count > 0 AndAlso snap.Unaccepted.Count <> _lastUnacceptedCount Then
                    LogConsole($"pq inbox: {snap.Unaccepted.Count} ticket(s) held only by unaccepted Implemented blocker(s) - click Blocked on the project row to inspect.")
                End If
                If snap.Stalled.Count > 0 AndAlso snap.Stalled.Count <> _lastStalledCount Then
                    LogConsole($"pq inbox: {snap.Stalled.Count} stalled [idle] ticket(s) passed over by automatic ranking - click Queued on the project row to inspect.")
                End If
                _lastUnacceptedCount = snap.Unaccepted.Count
                _lastStalledCount = snap.Stalled.Count
            End If
            _inbox = snap
        Finally
            _isInboxBusy = False
        End Try
        If Not IsDisposed Then RefreshAll()
    End Sub

    ' The walk takes a few seconds (every picker, the ledgers, the dependency graph): stamp-gated like the inbox.
    Private Async Sub RefreshWalkAsync(Optional force As Boolean = False)
        If _isWalkBusy Then
            If force Then _walkPendingForce = True
            Return
        End If
        Dim currentStamp = PortfolioState.GetInboxSourceStamp()
        If Not force AndAlso _walk IsNot Nothing AndAlso _walk.Ok AndAlso currentStamp = _lastWalkStamp Then Return

        _isWalkBusy = True
        _walkPendingForce = False
        Try
            Dim res = Await ReadWalkViaDaemonOrCliAsync()
            If IsDisposed Then Return
            Dim snap As WalkSnapshot
            If res.Success Then
                Try
                    snap = WalkSnapshot.Parse(res.Output)
                Catch ex As JsonException
                    snap = WalkSnapshot.Failed($"pq dry-run -All -Json gave unreadable JSON ({ex.Message})")
                End Try
            Else
                snap = WalkSnapshot.Failed($"pq dry-run -All -Json failed (exit {res.ExitCode}): {LastLines(res.Message, 2)}")
            End If
            ' A failure is logged once when it starts; the grid keeps the last good walk meanwhile.
            If Not snap.Ok Then
                If _walk Is Nothing OrElse _walk.Ok Then LogConsole(snap.ErrorText)
                If _walk Is Nothing Then _walk = snap
            Else
                _lastWalkStamp = currentStamp
                _walk = snap
            End If
        Finally
            _isWalkBusy = False
        End Try
        If Not IsDisposed Then
            RefreshAll()
            If _walkPendingForce Then
                _walkPendingForce = False
                RefreshWalkAsync(force:=True)
            End If
        End If
    End Sub

    Private Async Function ReadWalkViaDaemonOrCliAsync() As Task(Of CliResult)
        If IsDaemonConnected() Then
            Return Await RunDaemonReadOrCliAsync("walk", {"-All", "-Json"}, {"dry-run", "-All", "-Json"})
        End If
        Dim res = Await PqCli.RunSilentAsync("dry-run", "-All", "-Json")
        If IsDisposed Then Return res
        Return res
    End Function

    ' A click on a count: the tickets behind it, with the command that clears the kind.
    Private Sub ListInbox(r As RepoInfo, column As String)
        Dim c = InboxColumns.First(Function(x) x.Column = column)
        If _inbox Is Nothing OrElse Not _inbox.Ok Then
            LogConsole($"{c.Header} of '{r.Key}': {If(_inbox Is Nothing, "the inbox has not been read yet", _inbox.ErrorText)}")
            Return
        End If
        If _inbox.Skipped.ContainsKey(r.Key) Then
            LogConsole($"{c.Header} of '{r.Key}': unknown - pq inbox skipped this project: {_inbox.Skipped(r.Key)}")
            Return
        End If
        Dim list = _inbox.Tickets(r.Key, c.Kind)
        Dim unacc = If(c.Kind = "chain", _inbox.UnacceptedFor(r.Key), New List(Of InboxTicket)())
        If list.Count = 0 AndAlso unacc.Count = 0 Then
            LogConsole($"{c.Header} of '{r.Key}': nothing {c.Meaning}.")
            Return
        End If
        Dim sb As New StringBuilder()
        If list.Count > 0 Then
            Dim clearCmd As String = Nothing
            _inbox.Clear.TryGetValue(c.Kind, clearCmd)
            sb.Append($"{c.Header} of '{r.Key}': {list.Count} {c.Meaning}")
            If Not String.IsNullOrEmpty(clearCmd) Then sb.Append($" - clear: {clearCmd}")
            For Each t In list
                sb.AppendLine()
                sb.Append($"  {t.Repo}:{t.Id}")
                If t.WaitsOn <> "" Then sb.Append($"  waits on {t.WaitsOn}")
                If t.Age <> "" Then sb.Append($"  age {t.Age}")
                If t.Note <> "" Then sb.Append("  " & If(t.Note.Length > 100, t.Note.Substring(0, 100) & "..", t.Note))
            Next
        End If
        If unacc.Count > 0 Then
            If sb.Length > 0 Then sb.AppendLine()
            sb.Append($"Unaccepted Implemented blockers in '{r.Key}': {unacc.Count}")
            If _inbox.UnacceptedClear <> "" Then sb.Append($" - clear: {_inbox.UnacceptedClear}")
            For Each u In unacc
                sb.AppendLine()
                sb.Append($"  {u.Repo}:{u.Id}")
                If u.Age <> "" Then sb.Append($"  age {u.Age}")
                If u.Note <> "" Then sb.Append($"  {u.Note}")
            Next
        End If
        LogConsole(sb.ToString())
    End Sub

    Private Sub ListRepoQueued(r As RepoInfo)
        Dim queue = PortfolioState.ReadQueue()
        Dim heldTickets As New HashSet(Of String)(queue.Held.Where(Function(x) x.Id IsNot Nothing).Select(Function(x) x.Target), StringComparer.Ordinal)
        Dim rows = queue.Rows.Where(Function(x) String.Equals(x.Repo, r.Key, StringComparison.Ordinal) AndAlso PortfolioState.IsRunnable(x) AndAlso Not heldTickets.Contains(x.Target)).ToList()
        If rows.Count = 0 Then
            LogConsole($"Queued of '{r.Key}': 0 runnable or idle-held ticket rows ({r.QueuedRows} total row(s) in PORTFOLIO_QUEUE.md).")
            Return
        End If
        Dim sb As New StringBuilder()
        sb.Append($"Queued of '{r.Key}': {r.RunnableRows} runnable, {r.IdleRows} idle-held (clear idle hold with '/sa {r.Key}:<id>' or edit the spec)")
        For Each q In rows
            Dim isIdle = r.IdleIds.Contains(q.Id)
            sb.AppendLine()
            sb.Append($"  {q.Target}  {q.Status}{If(isIdle, "  [idle-held]", "")}")
        Next
        LogConsole(sb.ToString())
    End Sub

    Private Shared Function RowIdentity(row As DataGridViewRow, keyColumn As String, secondaryKeyColumn As String) As String
        Dim primary = If(row.Cells(keyColumn).Value?.ToString(), "")
        If String.IsNullOrEmpty(secondaryKeyColumn) Then Return primary
        Dim secondary = If(row.Cells(secondaryKeyColumn).Value?.ToString(), "")
        Return $"{primary}|{secondary}"
    End Function

    Private Shared Function SaveGridState(grid As DataGridView, keyColumn As String, Optional secondaryKeyColumn As String = Nothing) As GridViewState
        Dim st As New GridViewState With {
            .FirstRow = If(grid.Rows.Count > 0, grid.FirstDisplayedScrollingRowIndex, -1),
            .HorizOffset = grid.HorizontalScrollingOffset,
            .SelectedKey = ""
        }
        If grid.SelectedRows.Count > 0 Then
            st.SelectedKey = RowIdentity(grid.SelectedRows(0), keyColumn, secondaryKeyColumn)
        End If
        Return st
    End Function

    Private Shared Sub RestoreGridState(grid As DataGridView, state As GridViewState, keyColumn As String, Optional secondaryKeyColumn As String = Nothing)
        grid.ClearSelection()
        If Not String.IsNullOrEmpty(state.SelectedKey) Then
            For i = 0 To grid.Rows.Count - 1
                If String.Equals(RowIdentity(grid.Rows(i), keyColumn, secondaryKeyColumn), state.SelectedKey, StringComparison.Ordinal) Then
                    grid.Rows(i).Selected = True
                    Try
                        grid.CurrentCell = grid.Rows(i).Cells(0)
                    Catch
                    End Try
                    Exit For
                End If
            Next
        End If
        If state.FirstRow >= 0 AndAlso state.FirstRow < grid.Rows.Count Then
            Try
                grid.FirstDisplayedScrollingRowIndex = state.FirstRow
            Catch
            End Try
        End If
        If state.HorizOffset > 0 Then
            Try
                grid.HorizontalScrollingOffset = state.HorizOffset
            Catch
            End Try
        End If
    End Sub

    Private Function SelectedRepoKey() As String
        If dgvRepos.SelectedRows.Count = 0 Then Return ""
        Return If(dgvRepos.SelectedRows(0).Cells("colKey").Value?.ToString(), "")
    End Function

    Private Sub Launch(message As String, ParamArray arguments As String())
        LogConsole(message)
        Dim err = PqCli.LaunchInteractive(arguments)
        If err IsNot Nothing Then LogConsole($"Launch failed: {err}")
        RefreshAll()
    End Sub

    ' Runs a pq verb hidden and logs output; guarded by busy lock per APP-BEHAVIOUR Rule 3
    Private Async Function RunLoggedAsync(button As Button, ParamArray arguments As String()) As Task(Of CliResult)
        If _isCliBusy Then
            LogConsole("A CLI command is already executing in the background, please wait..")
            Dim busyRes As New CliResult With {.ExitCode = -1, .ErrorOutput = "CLI busy"}
            Return busyRes
        End If

        _isCliBusy = True
        If button IsNot Nothing Then button.Enabled = False
        Dim oldCursor = Me.Cursor
        Me.Cursor = Cursors.WaitCursor

        Try
            Dim firstVerb = If(arguments IsNot Nothing AndAlso arguments.Length > 0, arguments(0), "")
            Dim restArgs = If(arguments IsNot Nothing AndAlso arguments.Length > 1, arguments.Skip(1).ToArray(), Array.Empty(Of String)())
            Dim lane = TryResolveActionLane(firstVerb)
            Dim res As CliResult
            If lane.HasValue AndAlso lane.Value = DaemonCommandLane.Mutation Then
                res = Await RunDaemonMutationOrCliAsync(firstVerb, restArgs, "", arguments)
            ElseIf lane.HasValue AndAlso lane.Value = DaemonCommandLane.ReadProbe Then
                res = Await RunDaemonReadOrCliAsync(firstVerb, restArgs, arguments)
            ElseIf lane.HasValue AndAlso lane.Value = DaemonCommandLane.Urgent Then
                res = Await RunDaemonUrgentOrCliAsync(firstVerb, restArgs, arguments)
            Else
                res = Await PqCli.RunSilentAsync(arguments)
            End If
            If IsDisposed Then Return res
            Dim verb = String.Join(" ", arguments)
            If res.Success Then
                LogConsole(If(res.Output.Trim() = "", $"pq {verb}: done", res.Output))
            Else
                LogConsole($"pq {verb} failed (exit {res.ExitCode}): {res.Message}")
            End If
            Return res
        Finally
            _isCliBusy = False
            If Not IsDisposed Then
                Me.Cursor = oldCursor
                If button IsNot Nothing Then button.Enabled = True
                RefreshAll()
            End If
        End Try
    End Function

    ' The owner's controls run through the daemon Urgent lane outside _isCliBusy: a dry-run or a status takes
    ' minutes, and Stop must not wait for it. Only the clicked button is held so it cannot be fired twice.
    Private Async Function RunOwnerVerbAsync(button As Button, ParamArray arguments As String()) As Task
        If button IsNot Nothing Then button.Enabled = False
        Try
            Dim res As CliResult
            If arguments IsNot Nothing AndAlso arguments.Length >= 2 AndAlso
               String.Equals(arguments(0), "stop", StringComparison.OrdinalIgnoreCase) AndAlso
               String.Equals(arguments(1), "-Kill", StringComparison.OrdinalIgnoreCase) Then
                res = Await RunDaemonUrgentOrCliAsync("kill", arguments.Skip(2).ToArray(), arguments)
            ElseIf arguments IsNot Nothing AndAlso arguments.Length >= 2 AndAlso
                   String.Equals(arguments(0), "stop", StringComparison.OrdinalIgnoreCase) AndAlso
                   String.Equals(arguments(1), "-Worker", StringComparison.OrdinalIgnoreCase) Then
                res = Await RunDaemonUrgentOrCliAsync("stop-worker", arguments.Skip(1).ToArray(), arguments)
            Else
                Dim firstVerb = If(arguments IsNot Nothing AndAlso arguments.Length > 0, arguments(0), "")
                Dim restArgs = If(arguments IsNot Nothing AndAlso arguments.Length > 1, arguments.Skip(1).ToArray(), Array.Empty(Of String)())
                Dim lane = TryResolveActionLane(firstVerb)
                If lane.HasValue AndAlso lane.Value = DaemonCommandLane.Urgent Then
                    res = Await RunDaemonUrgentOrCliAsync(firstVerb, restArgs, arguments)
                Else
                    res = Await PqCli.RunSilentAsync(arguments)
                End If
            End If
            If IsDisposed Then Return
            Dim verb = String.Join(" ", arguments)
            If res.Success Then
                LogConsole(If(res.Output.Trim() = "", $"pq {verb}: done", res.Output))
            Else
                LogConsole($"pq {verb} failed (exit {res.ExitCode}): {res.Message}")
            End If
        Finally
            If Not IsDisposed Then
                If button IsNot Nothing Then button.Enabled = True
                RefreshAll()
            End If
        End Try
    End Function

    Private Async Sub BtnStop_Click(sender As Object, e As EventArgs)
        LogConsole("Requesting a graceful stop: workers finish their current pass, then exit..")
        Await RunOwnerVerbAsync(btnStop, "stop")
    End Sub

    ' One sitting over the questions of every project (S0026): an interactive session in the canon checkout, where
    ' the quiz finds every registered project's waiting tickets. It only opens a terminal - no ticket is touched here.
    Private Sub BtnAnswer_Click(sender As Object, e As EventArgs)
        OpenQuiz("--all", "portfolio")
    End Sub

    Private Sub OpenQuiz(target As String, description As String)
        Dim root = PqCli.CanonRoot
        Dim prompt = $"/sza:spec-quiz {target}"
        LogConsole($"Opening the {description} quiz: a terminal running claude ""{prompt}"" in {root}")
        Dim err = PqCli.OpenClaudeSession(root, prompt)
        If err IsNot Nothing Then
            LogConsole($"Cannot open the {description} quiz in {root}: {err}")
            MessageBox.Show(Me, $"Cannot open the {description} quiz in {root}:{Environment.NewLine}{err}", "Answer questions", MessageBoxButtons.OK, MessageBoxIcon.Warning)
        End If
    End Sub

    Private Async Sub BtnKill_Click(sender As Object, e As EventArgs)
        Dim confirm = MessageBox.Show(Me,
            "Forcibly terminate the running pass process trees?" & vbCrLf & "The ticket in flight is abandoned mid-pass.",
            "Confirm Force Kill", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2)
        If confirm <> DialogResult.Yes Then Return
        LogConsole("Terminating runner children ('pq stop -Kill')..")
        Await RunOwnerVerbAsync(btnKill, "stop", "-Kill")
    End Sub

    Private Sub ShowNewSpec(projectKey As String)
        Dim cleanKey = If(projectKey, "").Trim()
        Dim inst = If(cleanKey.Length > 0, "project:" & cleanKey, "")
        _windowManager.OpenOrFocus(Of FormNewSpec)(WindowManager.KindNewSpec, inst)
    End Sub

    Private Sub OnSpecDrafted(sender As Object, resultText As String)
        If IsDisposed Then Return
        If Not String.IsNullOrWhiteSpace(resultText) Then LogConsole(resultText)
        RefreshAll()
        RefreshInboxAsync(force:=False)
        RefreshWalkAsync(force:=True)
    End Sub

    Private Sub BtnReport_Click(sender As Object, e As EventArgs)
        _windowManager.OpenOrFocus(Of FormReportView)(
            WindowManager.KindDailyReport,
            onCreated:=Sub(f) LogConsole("Opened Daily Activity Report."))
    End Sub

    Private Async Sub BtnCharts_Click(sender As Object, e As EventArgs)
        If _isChartsBusy Then Return
        _isChartsBusy = True
        btnCharts.Enabled = False
        Try
            LogConsole("Updating usage charts ('pq charts')..")
            Dim res = Await RunDaemonReadOrCliAsync("charts", {"-NoOpen", "-Json"}, {"charts", "-NoOpen", "-Json"})
            If IsDisposed Then Return
            If Not res.Success Then
                LogConsole($"Usage charts failed: {res.Message}")
                Return
            End If
            Dim htmlPath = ""
            Dim totalPasses = 0
            Dim addedPasses = 0
            Try
                Using doc = System.Text.Json.JsonDocument.Parse(res.Output)
                    Dim root = doc.RootElement
                    Dim prop As System.Text.Json.JsonElement
                    If root.TryGetProperty("htmlPath", prop) Then htmlPath = If(prop.GetString(), "")
                    If root.TryGetProperty("totalPasses", prop) Then totalPasses = prop.GetInt32()
                    If root.TryGetProperty("addedPasses", prop) Then addedPasses = prop.GetInt32()
                End Using
            Catch ex As Exception
                LogConsole($"Usage charts output could not be parsed: {ex.Message}")
                Return
            End Try
            If String.IsNullOrEmpty(htmlPath) Then
                LogConsole("Usage charts did not return an HTML path.")
                Return
            End If
            Dim openErr = PqCli.OpenFileWithDefaultApp(htmlPath)
            If openErr IsNot Nothing Then
                LogConsole($"Cannot open usage charts ({htmlPath}): {openErr}")
            Else
                LogConsole($"Opened usage charts: {htmlPath} ({totalPasses} passes, +{addedPasses} new)")
            End If
        Finally
            _isChartsBusy = False
            If Not IsDisposed Then btnCharts.Enabled = True
        End Try
    End Sub

    Private Async Sub BtnStats_Click(sender As Object, e As EventArgs)
        If _isStatsBusy Then Return
        _isStatsBusy = True
        btnStats.Enabled = False
        Try
            LogConsole("Collecting project statistics ('pq project-stats')..")
            Dim res = Await RunDaemonReadOrCliAsync("project-stats", {"-NoOpen", "-Json"}, {"project-stats", "-NoOpen", "-Json"})
            If IsDisposed Then Return
            If Not res.Success Then
                LogConsole($"Project statistics failed: {res.Message}")
                Return
            End If
            Dim htmlPath = ""
            Dim projects = 0
            Dim skipped = 0
            Try
                Using doc = System.Text.Json.JsonDocument.Parse(res.Output)
                    Dim root = doc.RootElement
                    Dim prop As System.Text.Json.JsonElement
                    If root.TryGetProperty("report", prop) Then htmlPath = If(prop.GetString(), "")
                    If root.TryGetProperty("projects", prop) Then projects = prop.GetArrayLength()
                    If root.TryGetProperty("skipped", prop) Then skipped = prop.GetArrayLength()
                End Using
            Catch ex As Exception
                LogConsole($"Project statistics output could not be parsed: {ex.Message}")
                Return
            End Try
            If String.IsNullOrEmpty(htmlPath) Then
                LogConsole("Project statistics did not return an HTML path.")
                Return
            End If
            Dim openErr = PqCli.OpenFileWithDefaultApp(htmlPath)
            If openErr IsNot Nothing Then
                LogConsole($"Cannot open project statistics ({htmlPath}): {openErr}")
            Else
                LogConsole($"Opened project statistics: {htmlPath} ({projects} projects, {skipped} skipped)")
            End If
        Finally
            _isStatsBusy = False
            If Not IsDisposed Then btnStats.Enabled = True
        End Try
    End Sub

    Private Sub BtnProblems_Click(sender As Object, e As EventArgs)
        _windowManager.OpenOrFocus(Of FormReportView)(
            WindowManager.KindOpenProblems,
            onCreated:=Sub(f) LogConsole("Opened Open Problems."))
    End Sub

    Friend Sub OpenHealthHub()
        Dim deliveryRoot = Environment.GetEnvironmentVariable("SZA_DELIVERY_ROOT")
        Dim candidates As New List(Of String)()
        If Not String.IsNullOrWhiteSpace(deliveryRoot) Then
            candidates.Add(Path.Combine(deliveryRoot.Trim(), "PQShellModern.exe"))
        End If
        candidates.Add(Path.Combine(AppContext.BaseDirectory, "PQShellModern.exe"))
        candidates.Add(Path.Combine(AppContext.BaseDirectory, "..", "PQShellModern", "PQShellModern.exe"))

        For Each candidate In candidates
            Try
                Dim fullPath = Path.GetFullPath(candidate)
                If File.Exists(fullPath) Then
                    Dim psi As New ProcessStartInfo(fullPath) With {
                        .UseShellExecute = False
                    }
                    psi.ArgumentList.Add("show")
                    psi.ArgumentList.Add("--page")
                    psi.ArgumentList.Add("health-hub")
                    Process.Start(psi)
                    LogConsole("Opened Health Hub in modern PQShell.")
                    Return
                End If
            Catch ex As Exception
                LogConsole($"Could not launch modern Health Hub: {ex.Message}")
            End Try
        Next

        LogConsole("Modern PQShell is not installed; opening Open Problems fallback.")
        BtnProblems_Click(Me, EventArgs.Empty)
    End Sub

    Private Sub UpdateHealthBadgeAppearance(health As PortfolioHealthBadgeSummary)
        If IsDisposed OrElse lblHealthBadge Is Nothing Then Return
        Dim isDark = ThemeService.IsDark
        Dim count = If(health IsNot Nothing, health.PrimaryActionableCount, 0)
        Dim gaps = If(health IsNot Nothing, health.UnreadableSourceCount, 0)
        Dim redNightly = If(health IsNot Nothing, health.RedNightlyCount, 0)
        Dim storeCrashes = If(health IsNot Nothing, health.ActiveStoreCrashCount, 0)
        Dim unrepliedReviews = If(health IsNot Nothing, health.ActiveUnrepliedReviewCount, 0)
        Dim overdue = (health IsNot Nothing AndAlso health.IsDailyWatchOverdue)
        Dim overdueHours = If(health IsNot Nothing, health.DailyWatchOverdueHours, 0)
        Dim externalWaits = If(health IsNot Nothing, health.StuckExternalWaitCount, 0)
        Dim badgeSig = String.Join("|", isDark, health IsNot Nothing, count, gaps, redNightly, storeCrashes, unrepliedReviews, overdue, overdueHours, externalWaits)
        If String.Equals(badgeSig, _lastHealthBadgeRenderSig, StringComparison.Ordinal) Then Return
        _lastHealthBadgeRenderSig = badgeSig

        Dim hasCritical = health IsNot Nothing AndAlso (redNightly > 0 OrElse storeCrashes > 0)
        Dim hasWarning = health IsNot Nothing AndAlso (unrepliedReviews > 0 OrElse overdue OrElse gaps > 0)

        If hasCritical Then
            SetControlTextIfChanged(lblHealthBadge, $"[ALERT] Health ({count})")
            SetControlBackColorIfChanged(lblHealthBadge, If(isDark, Color.FromArgb(92, 24, 24), Color.FromArgb(170, 32, 32)))
            SetControlForeColorIfChanged(lblHealthBadge, Color.White)
        ElseIf hasWarning Then
            If count > 0 Then
                SetControlTextIfChanged(lblHealthBadge, $"[WARN] Health ({count})")
            Else
                SetControlTextIfChanged(lblHealthBadge, $"[WARN] Health ({gaps} gap)")
            End If
            SetControlBackColorIfChanged(lblHealthBadge, If(isDark, HeldDarkBack, HeldLightBack))
            SetControlForeColorIfChanged(lblHealthBadge, If(isDark, HeldDarkFore, HeldLightFore))
        Else
            SetControlTextIfChanged(lblHealthBadge, "[OK] Health")
            SetControlBackColorIfChanged(lblHealthBadge, Color.Transparent)
            SetControlForeColorIfChanged(lblHealthBadge, Color.FromArgb(225, 238, 255))
        End If

        UpdateHealthBadgeWidth()

        If tipMain IsNot Nothing Then
            Dim tipText As String
            If health Is Nothing Then
                tipText = "Portfolio Health Hub status loading.. Click to open."
            Else
                Dim parts As New List(Of String) From {
                    $"Actionable: {health.PrimaryActionableCount}",
                    $"Red nightlies: {health.RedNightlyCount}",
                    $"Store crashes: {health.ActiveStoreCrashCount}",
                    $"Unreplied reviews: {health.ActiveUnrepliedReviewCount}"
                }
                If health.IsDailyWatchOverdue Then
                    parts.Add($"Daily Watch overdue: {health.DailyWatchOverdueHours} h")
                End If
                If health.UnreadableSourceCount > 0 Then
                    parts.Add($"Unreadable gaps: {health.UnreadableSourceCount}")
                End If
                If health.StuckExternalWaitCount > 0 Then
                    parts.Add($"Stuck external waits (excluded): {health.StuckExternalWaitCount}")
                End If
                tipText = "Portfolio Health Hub - " & String.Join(" | ", parts) & Environment.NewLine & "Click to open Health Hub."
            End If
            SetToolTipIfChanged(lblHealthBadge, tipText)
        End If
    End Sub

    Private Sub UpdateHealthBadgeWidth()
        If IsDisposed OrElse lblHealthBadge Is Nothing Then Return
        Dim preferredWidth = lblHealthBadge.GetPreferredSize(Size.Empty).Width
        Dim targetWidth = Math.Max(lblHealthBadge.MinimumSize.Width, preferredWidth)
        If lblHealthBadge.Width <> targetWidth Then
            lblHealthBadge.Width = targetWidth
        End If
    End Sub

    Private Sub BtnDoctor_Click(sender As Object, e As EventArgs)
        _windowManager.OpenOrFocus(Of FormDoctor)(WindowManager.KindDoctor)
    End Sub

    Private Sub BtnAbout_Click(sender As Object, e As EventArgs)
        Using dlg As New FormAbout()
            dlg.ShowDialog(Me)
        End Using
    End Sub

    Private Sub BtnGuide_Click(sender As Object, e As EventArgs)
        Dim guide = PqCli.GetGuidePath()
        LogConsole($"Opening the operator guide: {guide}")
        Dim err = PqCli.OpenGuide(guide)
        If err IsNot Nothing Then LogConsole($"Cannot open the guide: {err}")
    End Sub

    Private Sub BtnRegister_Click(sender As Object, e As EventArgs)
        _windowManager.OpenOrFocus(Of FormRegister)(WindowManager.KindRegister)
    End Sub

    Private Sub OnRepositoryRegistered(sender As Object, resultText As String)
        If IsDisposed Then Return
        If Not String.IsNullOrWhiteSpace(resultText) Then LogConsole(resultText)
        RefreshAll()
        RefreshInboxAsync(force:=True)
        RefreshWalkAsync(force:=True)
    End Sub

    Private Sub BtnProviders_Click(sender As Object, e As EventArgs)
        OpenProvidersWindow()
    End Sub

    Private Sub OpenProvidersWindow()
        _windowManager.OpenOrFocus(Of FormProviders)(WindowManager.KindProviders)
    End Sub

    Private Sub OnProvidersSaved(sender As Object, resultText As String)
        If IsDisposed Then Return
        If Not String.IsNullOrWhiteSpace(resultText) Then LogConsole(resultText)
        RefreshAll()
        Dim limitsForm = _windowManager.GetWindow(Of FormProviderLimits)(WindowManager.KindProviderLimits)
        If limitsForm IsNot Nothing Then
            limitsForm.RequestRefresh()
        End If
    End Sub

    Private Sub BtnLimits_Click(sender As Object, e As EventArgs)
        _windowManager.OpenOrFocus(Of FormProviderLimits)(
            WindowManager.KindProviderLimits,
            onCreated:=Sub(f) LogConsole("Opened Subscriptions & Limits window."),
            onFocused:=Sub(f) f.RequestRefresh())
    End Sub

    Private Sub BtnSessions_Click(sender As Object, e As EventArgs)
        OpenSessionsPanel()
    End Sub

    Friend Function OpenSessionsPanel() As FormSessionsPanel
        Return _windowManager.OpenOrFocus(Of FormSessionsPanel)(
            WindowManager.KindSessions,
            onCreated:=Sub(f) LogConsole("Opened Active & Recent Sessions window."),
            onFocused:=Sub(f) f.RequestRefresh())
    End Function

    Private Function BuildSessionPreflightOptions() As SessionPreflightOptions
        Return New SessionPreflightOptions With {
            .WorkersProvider = Function() _latestWorkers.ToList(),
            .ActiveSessionsProvider = Function() SessionRegistry.DefaultInstance.GetActiveSessions()
        }
    End Function

    Private Sub StartTicketSession(repoKey As String, ticketId As String, Optional ticketTitle As String = "")
        Dim cleanRepo = If(repoKey, "").Trim()
        Dim cleanTicket = If(ticketId, "").Trim()
        If cleanRepo.Length = 0 OrElse cleanTicket.Length = 0 Then Return
        Dim repo = _repos.FirstOrDefault(Function(x) String.Equals(x.Key, cleanRepo, StringComparison.OrdinalIgnoreCase))
        If repo Is Nothing OrElse String.IsNullOrWhiteSpace(repo.Path) Then
            LogConsole($"Cannot start session for {cleanRepo}:{cleanTicket}: repository path is missing.")
            Return
        End If
        SessionLauncher.ShowForTicket(
            Me,
            repo.Key,
            repo.Path,
            cleanTicket,
            ticketTitle,
            preflightOptions:=BuildSessionPreflightOptions(),
            registry:=SessionRegistry.DefaultInstance,
            yieldController:=SessionYieldController.DefaultInstance,
            logMessage:=Sub(msg As String)
                            If Not IsDisposed AndAlso Not String.IsNullOrWhiteSpace(msg) Then LogConsole(msg)
                        End Sub,
            openSessionsPanel:=Sub()
                                   If Not IsDisposed Then OpenSessionsPanel()
                               End Sub)
    End Sub

    Private Sub StartProjectSession(r As RepoInfo)
        If r Is Nothing OrElse String.IsNullOrWhiteSpace(r.Path) Then
            LogConsole($"Cannot start project session: repository path is missing for '{If(r?.Key, "")}'.")
            Return
        End If
        SessionLauncher.ShowForProject(
            Me,
            r.Key,
            r.Path,
            preflightOptions:=BuildSessionPreflightOptions(),
            registry:=SessionRegistry.DefaultInstance,
            yieldController:=SessionYieldController.DefaultInstance,
            logMessage:=Sub(msg As String)
                            If Not IsDisposed AndAlso Not String.IsNullOrWhiteSpace(msg) Then LogConsole(msg)
                        End Sub,
            openSessionsPanel:=Sub()
                                   If Not IsDisposed Then OpenSessionsPanel()
                               End Sub)
    End Sub

    Private Sub OnProjectWorkspaceSelectiveSession(owner As Form, repo As RepoInfo, ticket As ProjectTicketRow)
        If IsDisposed OrElse repo Is Nothing OrElse String.IsNullOrWhiteSpace(repo.Path) Then Return
        If ticket IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(ticket.Id) Then
            SessionLauncher.ShowForTicket(
                owner,
                repo.Key,
                repo.Path,
                ticket.Id,
                If(ticket.Title, ""),
                preflightOptions:=BuildSessionPreflightOptions(),
                registry:=SessionRegistry.DefaultInstance,
                yieldController:=SessionYieldController.DefaultInstance,
                logMessage:=Sub(msg As String)
                                If Not IsDisposed AndAlso Not String.IsNullOrWhiteSpace(msg) Then LogConsole(msg)
                            End Sub,
                openSessionsPanel:=Sub()
                                       If Not IsDisposed Then OpenSessionsPanel()
                                   End Sub)
        Else
            SessionLauncher.ShowForProject(
                owner,
                repo.Key,
                repo.Path,
                preflightOptions:=BuildSessionPreflightOptions(),
                registry:=SessionRegistry.DefaultInstance,
                yieldController:=SessionYieldController.DefaultInstance,
                logMessage:=Sub(msg As String)
                                If Not IsDisposed AndAlso Not String.IsNullOrWhiteSpace(msg) Then LogConsole(msg)
                            End Sub,
                openSessionsPanel:=Sub()
                                       If Not IsDisposed Then OpenSessionsPanel()
                                   End Sub)
        End If
    End Sub

    Private Sub OnLimitsProvidersChanged(sender As Object, e As EventArgs)
        If Not IsDisposed Then RefreshAll()
    End Sub

    Private Async Sub BtnOpenQueue_Click(sender As Object, e As EventArgs)
        If File.Exists(PortfolioState.GetPortfolioQueuePath()) Then
            LogConsole("Syncing and opening PORTFOLIO_QUEUE.md ('pq queue')..")
            Await RunLoggedAsync(btnOpenQueue, "queue")
        Else
            LogConsole("No PORTFOLIO_QUEUE.md yet - writing the first one ('pq queue -Init')..")
            Await RunLoggedAsync(btnOpenQueue, "queue", "-Init")
        End If
    End Sub

    Private Sub BtnDryRun_Click(sender As Object, e As EventArgs)
        _windowManager.OpenOrFocus(Of FormReportView)(
            WindowManager.KindDryRunPreview,
            onCreated:=Sub(f) LogConsole("Opened Execution Plan Preview."))
    End Sub

    Private Sub ApplyPinNoticeTheme()
        If pnlPinNotice Is Nothing OrElse lblPinNotice Is Nothing Then Return
        Dim dark = ThemeService.IsDark
        pnlPinNotice.BackColor = If(dark, HeldDarkBack, HeldLightBack)
        lblPinNotice.ForeColor = If(dark, HeldDarkFore, HeldLightFore)
    End Sub

    Private Sub ApplyHeldStatusCellStyle(statusCell As DataGridViewCell, isDark As Boolean)
        ApplyHeldStatusCellStyleForGrid(statusCell, isDark, _boldRepos)
    End Sub

    Friend Shared Sub ApplyHeldStatusCellStyleForGrid(statusCell As DataGridViewCell, isDark As Boolean, boldFont As Font)
        statusCell.Style.BackColor = If(isDark, HeldDarkBack, HeldLightBack)
        statusCell.Style.ForeColor = If(isDark, HeldDarkFore, HeldLightFore)
        statusCell.Style.SelectionBackColor = If(isDark, HeldDarkSelBack, HeldLightSelBack)
        statusCell.Style.SelectionForeColor = If(isDark, HeldDarkSelFore, HeldLightSelFore)
        If boldFont IsNot Nothing Then statusCell.Style.Font = boldFont
    End Sub

    Private Sub ShowPinNotice(message As String)
        If pnlPinNotice Is Nothing OrElse lblPinNotice Is Nothing Then Return
        lblPinNotice.Text = message
        ApplyPinNoticeTheme()
        pnlPinNotice.Visible = True
    End Sub

    Public Shared Function BuildPinRankNotice(target As String, queueOrder As String, higherRankedProjects As IEnumerable(Of String)) As String
        If String.IsNullOrWhiteSpace(target) Then Return ""
        If String.Equals(queueOrder, "list", StringComparison.OrdinalIgnoreCase) Then Return ""
        Dim colon = target.IndexOf(":"c)
        If colon <= 0 Then Return ""
        Dim repoKey = target.Substring(0, colon)
        Dim higher = If(higherRankedProjects, Array.Empty(Of String)()).Where(Function(k) Not String.IsNullOrWhiteSpace(k)).ToList()
        If higher.Count = 0 Then Return ""
        Return $"Pinned {target} at the top of '{repoKey}'. Because the portfolio runs in project-rank order, higher-ranked project(s) ({String.Join(", ", higher)}) still run first. Use Run now for an immediate pass, move '{repoKey}' up with ▲, or switch to list order ('pq order list')."
    End Function

    Public Shared Function FormatSteerConsoleOutput(verb As String, target As String, rawOutput As String) As String
        Dim text = If(rawOutput, "").Trim()
        If String.Equals(verb, "release", StringComparison.OrdinalIgnoreCase) AndAlso
           Not String.IsNullOrWhiteSpace(target) AndAlso
           Not target.Contains(":"c) Then
            If text.IndexOf("is not held", StringComparison.OrdinalIgnoreCase) >= 0 OrElse
               text.IndexOf("no change", StringComparison.OrdinalIgnoreCase) >= 0 Then
                Return text
            End If
            Return $"Released hold on project '{target}'. Workers can pick its tickets again; queue synced."
        End If
        Return If(text = "", $"pq {verb} {target}: done", text)
    End Function

    Private Async Function RunSteerCommandAsync(verb As String, target As String) As Task(Of CliResult)
        If _isCliBusy Then
            LogConsole("A CLI command is already executing in the background, please wait..")
            Return New CliResult With {.ExitCode = -1, .ErrorOutput = "CLI busy"}
        End If

        _isCliBusy = True
        Dim oldCursor = Me.Cursor
        Me.Cursor = Cursors.WaitCursor
        Try
            Dim colon = target.IndexOf(":"c)
            Dim targetRepo = If(colon > 0, target.Substring(0, colon), target)
            Dim res = Await RunDaemonMutationOrCliAsync(verb, {target}, targetRepo, {verb, target})
            If IsDisposed Then Return res
            If res.Success Then
                Dim isProjectRelease = String.Equals(verb, "release", StringComparison.OrdinalIgnoreCase) AndAlso
                                       Not target.Contains(":"c) AndAlso
                                       res.Output.IndexOf("is not held", StringComparison.OrdinalIgnoreCase) < 0 AndAlso
                                       res.Output.IndexOf("no change", StringComparison.OrdinalIgnoreCase) < 0
                If isProjectRelease Then
                    Dim syncRes As CliResult
                    If IsDaemonConnected() Then
                        syncRes = Await RunDaemonMutationOrCliAsync("sync", Array.Empty(Of String)(), "", {"sync"})
                    Else
                        syncRes = Await PqCli.RunSilentAsync("sync")
                    End If
                    If IsDisposed Then Return res
                    If syncRes.Success Then
                        LogConsole(FormatSteerConsoleOutput(verb, target, res.Output))
                    Else
                        LogConsole($"Released hold on project '{target}', but queue refresh failed (exit {syncRes.ExitCode}): {LastLines(syncRes.Message, 2)}")
                    End If
                Else
                    LogConsole(FormatSteerConsoleOutput(verb, target, res.Output))
                End If
            Else
                LogConsole($"pq {verb} {target} failed (exit {res.ExitCode}): {res.Message}")
            End If
            Return res
        Finally
            _isCliBusy = False
            If Not IsDisposed Then
                Me.Cursor = oldCursor
                RefreshAll()
            End If
        End Try
    End Function

    Private Async Sub MoveProjectAsync(delta As Integer)
        If dgvRepos.SelectedRows.Count = 0 Then Return
        Dim from = dgvRepos.SelectedRows(0).Index
        Dim [to] = from + delta
        If [to] < 0 OrElse [to] >= dgvRepos.Rows.Count Then Return

        Dim keys = dgvRepos.Rows.Cast(Of DataGridViewRow)().Select(Function(r) CStr(r.Cells("colKey").Value)).ToList()
        Dim moved = keys(from)
        keys.RemoveAt(from)
        keys.Insert([to], moved)

        Dim succeeded = False
        pnlSteer.Enabled = False
        Try
            Dim orderCsv = String.Join(",", keys)
            Dim res = Await RunDaemonMutationOrCliAsync("rank", {"-Order", orderCsv}, "", {"rank", "-Order", orderCsv})
            If IsDisposed Then Return
            If res.Success Then
                succeeded = True
                pnlPinNotice.Visible = False
                LogConsole($"Project order: {moved} is now #{[to] + 1}. Sort Queue lines PORTFOLIO_QUEUE.md up by it.")
            Else
                LogConsole($"pq rank failed (exit {res.ExitCode}): {res.Message}")
            End If
        Finally
            If Not IsDisposed Then
                pnlSteer.Enabled = True
                RefreshAll()
                If succeeded Then RefreshWalkAsync(force:=True)
            End If
        End Try
    End Sub

    Private Async Sub BtnArrange_Click(sender As Object, e As EventArgs)
        LogConsole("Sort Queue ('pq arrange'): lining PORTFOLIO_QUEUE.md up by project order..")
        Dim res = Await RunLoggedAsync(btnArrange, "arrange")
        If Not IsDisposed AndAlso res IsNot Nothing AndAlso res.Success Then
            RefreshWalkAsync(force:=True)
        End If
    End Sub

    ' Shared target resolver for Pin Top, Run now, Hold, and Release: accepts 'repo:ticket', a registered 'repo'
    ' (when requireTicket is False), or a bare ticket id resolved against the selected project.
    Private Function ResolveSteerTarget(verbTitle As String, requireTicket As Boolean) As String
        Dim target = txtSteer.Text.Trim()
        If target = "" Then
            Dim hint = If(requireTicket,
                "Enter a ticket: 'repo:ticket', or a ticket id with a project selected (select a project, or double-click a worker or a pass).",
                "Enter a target: 'repo', 'repo:ticket', or a ticket id with a project selected.")
            MessageBox.Show(Me, hint, verbTitle, MessageBoxButtons.OK, MessageBoxIcon.Information)
            Return ""
        End If
        If Not target.Contains(":"c) Then
            Dim bare = target
            Dim isProject = _repos.Any(Function(r) String.Equals(r.Key, bare, StringComparison.Ordinal)) OrElse
                            dgvRepos.Rows.Cast(Of DataGridViewRow)().Any(Function(r) String.Equals(CStr(r.Cells("colKey").Value), bare, StringComparison.Ordinal))
            If isProject Then
                If requireTicket Then
                    MessageBox.Show(Me, $"{verbTitle} takes one ticket, 'repo:ticket' - '{target}' names a whole project.",
                                    verbTitle, MessageBoxButtons.OK, MessageBoxIcon.Information)
                    Return ""
                End If
                Return bare
            End If
            Dim selected = SelectedRepoKey()
            If selected = "" Then
                MessageBox.Show(Me, $"'{target}' is not a registered project key - use 'repo:ticket', or select a project first.",
                                verbTitle, MessageBoxButtons.OK, MessageBoxIcon.Information)
                Return ""
            End If
            target = $"{selected}:{target}"
        End If
        Dim colon = target.IndexOf(":"c)
        If colon <= 0 OrElse colon = target.Length - 1 OrElse target.IndexOf(":"c, colon + 1) >= 0 OrElse target.Contains(" "c) Then
            MessageBox.Show(Me, $"'{target}' is not a valid target - use 'repo:ticket', for example 'fms-web:S0028'.",
                            verbTitle, MessageBoxButtons.OK, MessageBoxIcon.Information)
            Return ""
        End If
        txtSteer.Text = target
        Return target
    End Function

    Private Async Sub SteerAsync(verb As String, verbTitle As String, requireTicket As Boolean)
        Dim target = ResolveSteerTarget(verbTitle, requireTicket)
        If target = "" Then Return
        Dim succeeded = False
        pnlSteer.Enabled = False
        Try
            Dim res = Await RunSteerCommandAsync(verb, target)
            succeeded = (res IsNot Nothing AndAlso res.Success)
            If succeeded AndAlso Not IsDisposed AndAlso String.Equals(verb, "pin", StringComparison.OrdinalIgnoreCase) Then
                Dim colon = target.IndexOf(":"c)
                Dim repoKey = If(colon > 0, target.Substring(0, colon), "")
                Dim higherRepos As New List(Of String)()
                For Each r In _repos
                    If String.Equals(r.Key, repoKey, StringComparison.Ordinal) Then Exit For
                    If r.Enabled AndAlso Not r.IsHeld Then higherRepos.Add(r.Key)
                Next
                Dim orderMode = If(_walk IsNot Nothing AndAlso _walk.Ok AndAlso _walk.Order <> "", _walk.Order, PortfolioState.GetQueueOrder())
                Dim notice = BuildPinRankNotice(target, orderMode, higherRepos)
                If notice <> "" Then
                    ShowPinNotice(notice)
                    LogConsole($"Note: {notice}")
                Else
                    pnlPinNotice.Visible = False
                End If
            End If
        Finally
            If Not IsDisposed Then
                pnlSteer.Enabled = True
                If succeeded Then RefreshWalkAsync(force:=True)
            End If
        End Try
    End Sub

    Private Async Sub SteerRepoDirectAsync(verb As String, repoKey As String)
        If String.IsNullOrWhiteSpace(repoKey) Then Return
        Dim res = Await RunSteerCommandAsync(verb, repoKey)
        If Not IsDisposed AndAlso res IsNot Nothing AndAlso res.Success Then
            RefreshWalkAsync(force:=True)
        End If
    End Sub

    ' 'pq start -Ticket repo:id' is one pass on exactly that ticket, then pq exits, so the panel waits for it. A pass
    ' takes minutes: it runs hidden and outside _isCliBusy (Stop and the steering verbs stay usable), and only this
    ' button is held until it ends. Exit 3 is "valid target, not run" - the reason line is what the owner needs.
    Private _isRunNowBusy As Boolean = False

    Private Async Sub RunNowAsync()
        If _isRunNowBusy Then
            LogConsole("A Run now pass is already executing, please wait..")
            Return
        End If
        Dim target = ResolveSteerTarget("Run now", requireTicket:=True)
        If target = "" Then Return

        _isRunNowBusy = True
        btnRunNow.Enabled = False
        Try
            LogConsole($"Run now: 'pq start -Ticket {target}' - one pass on exactly this ticket, then it stops. A pass takes minutes; the result is logged here..")
            Dim colon = target.IndexOf(":"c)
            Dim targetRepo = If(colon > 0, target.Substring(0, colon), "")
            Dim res = Await RunDaemonMutationOrCliAsync("run-now", {"-Ticket", target}, targetRepo, {"start", "-Ticket", target})
            If IsDisposed Then Return
            If res.Success Then
                LogConsole($"Run now {target}: the pass ran (exit 0).{Environment.NewLine}{LastLines(res.Output, 6)}")
            ElseIf res.ExitCode = 3 Then
                Dim reason = NotRunReason(res)
                LogConsole($"Run now {target}: not run (exit 3) - {reason}")
                MessageBox.Show(Me, $"'{target}' was not run.{Environment.NewLine}{Environment.NewLine}{reason}", "Run now", MessageBoxButtons.OK, MessageBoxIcon.Information)
            Else
                LogConsole($"pq start -Ticket {target} failed (exit {res.ExitCode}): {res.Message}")
                MessageBox.Show(Me, $"pq start -Ticket {target} failed (exit {res.ExitCode}).{Environment.NewLine}{Environment.NewLine}{LastLines(res.Message, 4)}", "Run now", MessageBoxButtons.OK, MessageBoxIcon.Warning)
            End If
        Finally
            _isRunNowBusy = False
            If Not IsDisposed Then
                btnRunNow.Enabled = True
                RefreshAll()
            End If
        End Try
    End Sub

    ' The last 'pq: ticket ... not run - <cause>' line of the output; failing that, the last line pq printed.
    Private Shared Function NotRunReason(res As CliResult) As String
        Dim lines = (res.Output & Environment.NewLine & res.ErrorOutput).Split({ControlChars.Cr, ControlChars.Lf}, StringSplitOptions.RemoveEmptyEntries).Select(Function(l) l.Trim()).Where(Function(l) l <> "").ToList()
        Dim hit = lines.LastOrDefault(Function(l) l.StartsWith("pq: ticket", StringComparison.Ordinal) AndAlso l.Contains(" not run"))
        If hit IsNot Nothing Then Return hit
        Return If(lines.Count > 0, lines(lines.Count - 1), "pq gave no reason line (see the console of a manual run).")
    End Function

    Private Shared Function LastLines(text As String, count As Integer) As String
        Dim lines = text.Split({ControlChars.Cr, ControlChars.Lf}, StringSplitOptions.RemoveEmptyEntries).Select(Function(l) l.TrimEnd()).Where(Function(l) l <> "").ToList()
        If lines.Count = 0 Then Return ""
        Return String.Join(Environment.NewLine, lines.Skip(Math.Max(0, lines.Count - count)))
    End Function

    Private Sub DgvRepos_SelectionChanged(sender As Object, e As EventArgs)
        If _isRefreshing OrElse tabLeft.SelectedTab IsNot tabProjects Then Return
        Dim key = SelectedRepoKey()
        If key <> "" Then
            txtSteer.Text = key
            PublishMainSelection(key)
        End If
        UpdateLauncherToolbarTooltip(key)
    End Sub

    Private Sub DgvWorkers_SelectionChanged(sender As Object, e As EventArgs)
        If _isRefreshing OrElse IsDisposed Then Return
        UpdateStopWorkerButton()
        If dgvWorkers.SelectedRows.Count = 0 Then Return
        Dim row = dgvWorkers.SelectedRows(0)
        Dim repo = If(row.Cells("colWorkerRepo").Value?.ToString(), "").Trim()
        Dim ticket = If(row.Cells("colWorkerTicket").Value?.ToString(), "").Trim()
        If repo <> "" OrElse ticket <> "" Then PublishMainSelection(repo, ticket)
    End Sub

    Private Function GetSelectedWorker() As WorkerInfo
        If dgvWorkers Is Nothing OrElse dgvWorkers.SelectedRows.Count = 0 Then Return Nothing
        Return TryCast(dgvWorkers.SelectedRows(0).Tag, WorkerInfo)
    End Function

    Private Sub UpdateStopWorkerButton()
        If btnStopWorker Is Nothing OrElse IsDisposed Then Return
        If _stopWorkerBusy Then
            SetControlEnabledIfChanged(btnStopWorker, False)
            Return
        End If
        Dim w = GetSelectedWorker()
        If w Is Nothing OrElse Not w.Alive Then
            SetControlEnabledIfChanged(btnStopWorker, False)
            SetControlTextIfChanged(btnStopWorker, "⏹ Stop after ticket")
            SetToolTipIfChanged(btnStopWorker, "Select an active worker row to let it finish its current ticket and exit without taking another one ('pq stop -Worker <slot> -Level drain')")
            Return
        End If
        Dim directStop = PortfolioState.GetDirectWorkerStopLevel(_latestStopInfo, w.Slot)
        SetControlEnabledIfChanged(btnStopWorker, True)
        If directStop <> "" Then
            SetControlTextIfChanged(btnStopWorker, $"↩ Cancel #{w.Slot} stop")
            SetToolTipIfChanged(btnStopWorker, $"Cancel the pending '{directStop}' stop for worker #{w.Slot} so it keeps taking new tickets ('pq stop -Worker {w.Slot} -Cancel')")
        Else
            SetControlTextIfChanged(btnStopWorker, $"⏹ Stop #{w.Slot} after ticket")
            SetToolTipIfChanged(btnStopWorker, $"Let worker #{w.Slot} finish its current ticket (all remaining passes), then exit without taking another ticket ('pq stop -Worker {w.Slot} -Level drain'). Other workers keep running.")
        End If
    End Sub

    Private Async Sub BtnStopWorker_Click(sender As Object, e As EventArgs)
        Dim w = GetSelectedWorker()
        If w Is Nothing OrElse Not w.Alive Then Return
        Await RequestWorkerStopDrainOrCancelAsync(w, btnStopWorker)
    End Sub

    Private Async Function RequestWorkerStopDrainOrCancelAsync(w As WorkerInfo, triggerButton As Button) As Task
        If w Is Nothing OrElse Not w.Alive OrElse _stopWorkerBusy Then Return
        Dim directStop = PortfolioState.GetDirectWorkerStopLevel(_latestStopInfo, w.Slot)
        _stopWorkerBusy = True
        If btnStopWorker IsNot Nothing Then btnStopWorker.Enabled = False
        If triggerButton IsNot Nothing AndAlso triggerButton IsNot btnStopWorker Then triggerButton.Enabled = False
        Try
            If directStop <> "" Then
                LogConsole($"Cancelling pending stop for worker #{w.Slot} ('pq stop -Worker {w.Slot} -Cancel')..")
                Await RunOwnerVerbAsync(Nothing, "stop", "-Worker", CStr(w.Slot), "-Cancel")
            Else
                LogConsole($"Requesting worker #{w.Slot} to finish its current ticket and stop ('pq stop -Worker {w.Slot} -Level drain')..")
                Await RunOwnerVerbAsync(Nothing, "stop", "-Worker", CStr(w.Slot), "-Level", "drain")
            End If
        Finally
            _stopWorkerBusy = False
            If Not IsDisposed Then
                If triggerButton IsNot Nothing AndAlso triggerButton IsNot btnStopWorker Then triggerButton.Enabled = True
                UpdateStopWorkerButton()
            End If
        End Try
    End Function

    Private Sub DgvPasses_SelectionChanged(sender As Object, e As EventArgs)
        If _isRefreshing OrElse dgvPasses.SelectedRows.Count = 0 Then Return
        Dim row = dgvPasses.SelectedRows(0)
        Dim repo = If(row.Cells("colPassRepo").Value?.ToString(), "").Trim()
        Dim ticket = If(row.Cells("colPassTicket").Value?.ToString(), "").Trim()
        If repo <> "" OrElse ticket <> "" Then PublishMainSelection(repo, ticket)
    End Sub

    Private Sub DgvReleases_CellClick(sender As Object, e As DataGridViewCellEventArgs)
        If _isRefreshing OrElse e.RowIndex < 0 OrElse _dgvReleases Is Nothing Then Return
        Dim repo = If(_dgvReleases.Rows(e.RowIndex).Cells("colRelRepo").Value?.ToString(), "").Trim()
        If repo <> "" Then PublishMainSelection(repo)
    End Sub

    Private Sub DgvQueue_SelectionChanged(sender As Object, e As EventArgs)
        If _isRefreshing OrElse tabLeft.SelectedTab IsNot tabQueue Then Return
        If dgvQueue.SelectedRows.Count = 0 Then Return
        SteerFromRow(dgvQueue, dgvQueue.SelectedRows(0).Index, "colQRepo", "colQTicket")
    End Sub

    Private Sub UpdateSteerTargetButtons()
        Dim raw = txtSteer.Text.Trim()
        If raw = "" Then
            SetControlTextIfChanged(btnHold, "&Hold")
            SetControlTextIfChanged(btnRelease, "Re&lease")
            SetToolTipIfChanged(btnHold, "Marks ticket or project as held ('pq hold <target>')")
            SetToolTipIfChanged(btnRelease, "Removes hold from ticket or project ('pq release <target>')")
            Return
        End If
        Dim isProject = Not raw.Contains(":"c) AndAlso (
            _repos.Any(Function(r) String.Equals(r.Key, raw, StringComparison.Ordinal)) OrElse
            dgvRepos.Rows.Cast(Of DataGridViewRow)().Any(Function(r) String.Equals(CStr(r.Cells("colKey").Value), raw, StringComparison.Ordinal)))
        If isProject Then
            SetControlTextIfChanged(btnHold, "&Hold project")
            SetControlTextIfChanged(btnRelease, "Re&lease project")
            SetToolTipIfChanged(btnHold, $"Holds whole project '{raw}' in the queue ('pq hold {raw}')")
            SetToolTipIfChanged(btnRelease, $"Releases hold on whole project '{raw}' ('pq release {raw}')")
        Else
            SetControlTextIfChanged(btnHold, "&Hold ticket")
            SetControlTextIfChanged(btnRelease, "Re&lease ticket")
            SetToolTipIfChanged(btnHold, $"Holds ticket '{raw}' in the queue ('pq hold {raw}')")
            SetToolTipIfChanged(btnRelease, $"Releases hold on ticket '{raw}' ('pq release {raw}')")
        End If
    End Sub

    Private Sub SteerFromRow(grid As DataGridView, rowIndex As Integer, repoColumn As String, ticketColumn As String)
        If rowIndex < 0 Then Return
        Dim repo = grid.Rows(rowIndex).Cells(repoColumn).Value?.ToString()
        Dim ticket = grid.Rows(rowIndex).Cells(ticketColumn).Value?.ToString()
        If String.IsNullOrWhiteSpace(repo) Then Return
        txtSteer.Text = If(String.IsNullOrWhiteSpace(ticket), repo, $"{repo}:{ticket}")
        PublishMainSelection(repo, If(ticket, ""))
    End Sub

    ' A double-click on a worker, a pass or a queue row: the steer box is filled as before, and the ticket's spec opens.
    Private Sub SteerAndOpenFromRow(grid As DataGridView, rowIndex As Integer, repoColumn As String, ticketColumn As String)
        If rowIndex < 0 Then Return
        SteerFromRow(grid, rowIndex, repoColumn, ticketColumn)
        OpenTicketSpec(grid.Rows(rowIndex).Cells(repoColumn).Value?.ToString(), grid.Rows(rowIndex).Cells(ticketColumn).Value?.ToString())
    End Sub

    ' Opens the spec the project's ledger names for exactly this id; a row without a ticket, or an id no ledger row
    ' names, opens nothing and says so.
    Private Sub OpenTicketSpec(repoKey As String, id As String)
        If String.IsNullOrWhiteSpace(repoKey) OrElse String.IsNullOrWhiteSpace(id) Then
            LogConsole("This row names no ticket - nothing to open.")
            Return
        End If
        Dim repo = _repos.FirstOrDefault(Function(r) r.Key.Equals(repoKey, StringComparison.Ordinal))
        If repo Is Nothing Then
            LogConsole($"'{repoKey}' is not a registered project - cannot find the spec of {repoKey}:{id}.")
            Return
        End If
        Dim spec = PortfolioState.FindTicketSpecFile(repo, id)
        If spec = "" Then
            LogConsole($"No spec file for {repoKey}:{id}: no row of its ledger names an existing file for this id.")
            Return
        End If
        LogConsole($"Opening the spec of {repoKey}:{id}: {spec}")
        Dim err = PqCli.OpenFileWithDefaultApp(spec)
        If err IsNot Nothing Then LogConsole($"Cannot open {spec}: {err}")
    End Sub

    Private Sub DgvRepos_CellClick(sender As Object, e As DataGridViewCellEventArgs)
        If e.RowIndex < 0 OrElse e.ColumnIndex < 0 Then Return
        Dim r = TryCast(dgvRepos.Rows(e.RowIndex).Tag, RepoInfo)
        If r Is Nothing Then Return
        txtSteer.Text = r.Key
        PublishMainSelection(r.Key)

        Dim column = dgvRepos.Columns(e.ColumnIndex).Name
        Select Case column
            Case "colQueued"
                ListRepoQueued(r)
            Case "colAsk", "colTest", "colOutside", "colChain", "colUnbuilt"
                ListInbox(r, column)
            Case "colActions"
                Dim rect = dgvRepos.GetCellDisplayRectangle(e.ColumnIndex, e.RowIndex, False)
                Dim anchor = If(rect.Width > 0 AndAlso rect.Height > 0,
                    dgvRepos.PointToScreen(New Point(rect.Left, rect.Bottom)),
                    Cursor.Position)
                ShowRepoActionsMenu(r, anchor)
        End Select
    End Sub

    Private Sub DgvRepos_CellDoubleClick(sender As Object, e As DataGridViewCellEventArgs)
        If e.RowIndex < 0 OrElse e.ColumnIndex < 0 Then Return
        Dim col = dgvRepos.Columns(e.ColumnIndex)
        If String.Equals(col.Name, "colActions", StringComparison.Ordinal) OrElse TypeOf col Is DataGridViewButtonColumn Then Return
        Dim r = TryCast(dgvRepos.Rows(e.RowIndex).Tag, RepoInfo)
        If r IsNot Nothing Then
            OpenProjectWorkspace(r)
        End If
    End Sub

    Private Sub DgvRepos_CellMouseDown(sender As Object, e As DataGridViewCellMouseEventArgs)
        If e.Button <> MouseButtons.Right OrElse e.RowIndex < 0 Then Return
        If Not dgvRepos.Rows(e.RowIndex).Selected Then
            dgvRepos.ClearSelection()
            dgvRepos.Rows(e.RowIndex).Selected = True
        End If
        Dim targetCell = dgvRepos.Rows(e.RowIndex).Cells(Math.Max(0, e.ColumnIndex))
        If dgvRepos.CurrentCell IsNot targetCell Then
            dgvRepos.CurrentCell = targetCell
        End If
    End Sub

    Private Sub DgvRepos_CellMouseUp(sender As Object, e As DataGridViewCellMouseEventArgs)
        If e.Button <> MouseButtons.Right OrElse e.RowIndex < 0 Then Return
        dgvRepos.ClearSelection()
        dgvRepos.Rows(e.RowIndex).Selected = True
        dgvRepos.CurrentCell = dgvRepos.Rows(e.RowIndex).Cells(Math.Max(0, e.ColumnIndex))
        Dim r = TryCast(dgvRepos.Rows(e.RowIndex).Tag, RepoInfo)
        If r Is Nothing Then Return
        ShowRepoActionsMenu(r, Cursor.Position)
    End Sub

    Private Function IsUserInteractingWithGridMenu() As Boolean
        If (_repoActionMenu IsNot Nothing AndAlso _repoActionMenu.Visible) OrElse
           (_workerActionMenu IsNot Nothing AndAlso _workerActionMenu.Visible) OrElse
           (_queueActionMenu IsNot Nothing AndAlso _queueActionMenu.Visible) Then
            Return True
        End If
        For Each m In _toolbarMenus
            If m IsNot Nothing AndAlso m.Visible Then Return True
        Next
        If (Control.MouseButtons And (MouseButtons.Left Or MouseButtons.Right)) <> MouseButtons.None Then
            Dim pt = Cursor.Position
            If Me.Visible AndAlso Me.IsHandleCreated AndAlso Me.RectangleToScreen(Me.ClientRectangle).Contains(pt) Then
                Return True
            End If
        End If
        Return False
    End Function

    Friend Sub SetToolTipIfChanged(ctrl As Control, text As String)
        If tipMain Is Nothing OrElse ctrl Is Nothing Then Return
        Dim nextText = If(text, "")
        Dim current = If(tipMain.GetToolTip(ctrl), "")
        If Not String.Equals(current, nextText, StringComparison.Ordinal) Then
            tipMain.SetToolTip(ctrl, nextText)
        End If
    End Sub

    Friend Shared Sub SetControlTextIfChanged(ctrl As Control, text As String)
        If ctrl Is Nothing Then Return
        Dim nextText = If(text, "")
        If Not String.Equals(ctrl.Text, nextText, StringComparison.Ordinal) Then
            ctrl.Text = nextText
        End If
    End Sub

    Friend Shared Sub SetControlVisibleIfChanged(ctrl As Control, visible As Boolean)
        If ctrl IsNot Nothing AndAlso ctrl.Visible <> visible Then
            ctrl.Visible = visible
        End If
    End Sub

    Friend Shared Sub SetControlEnabledIfChanged(ctrl As Control, enabled As Boolean)
        If ctrl IsNot Nothing AndAlso ctrl.Enabled <> enabled Then
            ctrl.Enabled = enabled
        End If
    End Sub

    Friend Shared Sub SetControlBackColorIfChanged(ctrl As Control, color As Color)
        If ctrl IsNot Nothing AndAlso ctrl.BackColor <> color Then
            ctrl.BackColor = color
        End If
    End Sub

    Friend Shared Sub SetControlForeColorIfChanged(ctrl As Control, color As Color)
        If ctrl IsNot Nothing AndAlso ctrl.ForeColor <> color Then
            ctrl.ForeColor = color
        End If
    End Sub

    Private Sub FlushDeferredRefreshIfIdle()
        If IsDisposed OrElse IsUserInteractingWithGridMenu() Then Return
        If _deferredDaemonHealthPending Then
            _deferredDaemonHealthPending = False
            ApplyDaemonHealthAppearance()
        End If
        If _deferredReleasesPending Then
            _deferredReleasesPending = False
            FillReleasesGrid()
        End If
        If _deferredRefreshPending Then
            _deferredRefreshPending = False
            RefreshAll()
        End If
    End Sub

    Private Shared Sub SetCellValueIfChanged(cell As DataGridViewCell, newValue As Object)
        If Not Object.Equals(cell.Value, newValue) Then
            cell.Value = newValue
        End If
    End Sub

    Private Shared Sub SetCellToolTipIfChanged(cell As DataGridViewCell, newTip As String)
        Dim tip = If(newTip, "")
        If Not String.Equals(cell.ToolTipText, tip, StringComparison.Ordinal) Then
            cell.ToolTipText = tip
        End If
    End Sub

    Private Shared Sub SetCellStyleColors(cell As DataGridViewCell, fore As Color, back As Color, selFore As Color, selBack As Color, font As Font)
        If cell.Style.ForeColor <> fore Then cell.Style.ForeColor = fore
        If cell.Style.BackColor <> back Then cell.Style.BackColor = back
        If cell.Style.SelectionForeColor <> selFore Then cell.Style.SelectionForeColor = selFore
        If cell.Style.SelectionBackColor <> selBack Then cell.Style.SelectionBackColor = selBack
        If cell.Style.Font IsNot font Then cell.Style.Font = font
    End Sub

    Friend Shared Function BuildWorkersRenderSignature(workers As List(Of WorkerInfo), isDark As Boolean) As String
        Return BuildWorkersRenderSignature(workers, Nothing, isDark)
    End Function

    Friend Shared Function BuildWorkersRenderSignature(workers As List(Of WorkerInfo), stopInfo As StopInfo, isDark As Boolean) As String
        Dim sb As New StringBuilder()
        sb.Append(If(isDark, "D", "L")).Append("|"c)
        If workers IsNot Nothing Then
            For Each w In workers
                Dim directStop = PortfolioState.GetDirectWorkerStopLevel(stopInfo, w.Slot)
                Dim effectiveStop = PortfolioState.GetEffectiveWorkerStopLevel(stopInfo, w)
                sb.Append(w.Slot).Append(":"c).Append(w.Pid).Append(":"c).Append(If(w.Alive, "1", "0")).Append(":"c) _
                  .Append(directStop).Append(":"c).Append(effectiveStop).Append(":"c) _
                  .Append(w.Repository).Append(":"c).Append(w.Ticket).Append(":"c).Append(w.DrainCarry).Append(":"c) _
                  .Append(w.PinnedRepo).Append(":"c).Append(If(w.StrictRepo, "1", "0")).Append(":"c).Append(w.WorkMode).Append(":"c) _
                  .Append(w.Title).Append(":"c).Append(w.Agent).Append(":"c).Append(w.Model).Append(":"c) _
                  .Append(w.Elapsed).Append(":"c).Append(w.LastSeenText).Append(";"c)
            Next
        End If
        Return sb.ToString()
    End Function

    Friend Shared Function BuildPassesRenderSignature(passes As List(Of PassInfo)) As String
        If passes Is Nothing OrElse passes.Count = 0 Then Return "0"
        Dim sb As New StringBuilder()
        sb.Append(passes.Count).Append("|"c)
        For Each p In passes.Take(25)
            sb.Append(p.Run).Append(":"c).Append(p.Pass).Append(":"c).Append(p.Repo).Append(":"c).Append(p.Id).Append(":"c) _
              .Append(p.FinishedAt).Append(":"c).Append(p.Outcome).Append(":"c).Append(p.StatusBefore).Append(":"c) _
              .Append(p.StatusAfter).Append(":"c).Append(p.ExitCode).Append(":"c).Append(p.Seconds).Append(";"c)
        Next
        Return sb.ToString()
    End Function

    Friend Shared Function BuildInboxRenderSignature(inbox As InboxSnapshot) As String
        If inbox Is Nothing Then Return "null"
        If Not inbox.Ok Then Return "err|" & inbox.ErrorText
        Dim sb As New StringBuilder()
        sb.Append("ok|").Append(inbox.Skipped.Count).Append("|"c).Append(inbox.Unaccepted.Count).Append("|"c).Append(inbox.Stalled.Count).Append("|"c)
        For Each kv In inbox.Lists.OrderBy(Function(x) x.Key, StringComparer.Ordinal)
            sb.Append(kv.Key).Append("="c).Append(If(kv.Value IsNot Nothing, kv.Value.Count, 0)).Append(";"c)
        Next
        For Each kv In inbox.Skipped.OrderBy(Function(x) x.Key, StringComparer.Ordinal)
            sb.Append("s:").Append(kv.Key).Append("="c).Append(kv.Value).Append(";"c)
        Next
        For Each t In inbox.Unaccepted
            sb.Append("u:").Append(t.Repo).Append(":"c).Append(t.Id).Append(";"c)
        Next
        Return sb.ToString()
    End Function

    Friend Shared Function BuildWalkRenderSignature(walk As WalkSnapshot) As String
        If walk Is Nothing Then Return "null"
        If Not walk.Ok Then Return "err|" & walk.ErrorText
        Dim sb As New StringBuilder()
        sb.Append("ok|").Append(walk.Order).Append("|"c).Append(walk.Fill).Append("|"c).Append(walk.Rows.Count).Append("|"c)
        For Each row In walk.Rows
            sb.Append(row.N).Append(":"c).Append(row.Repo).Append(":"c).Append(row.Id).Append(":"c) _
              .Append(row.Status).Append(":"c).Append(row.State).Append(":"c).Append(row.Why).Append(":"c) _
              .Append(row.Slots).Append(":"c).Append(row.Frees).Append(";"c)
        Next
        Return sb.ToString()
    End Function

    Friend Shared Function BuildReleasesRenderSignature(releases As ReleasesSnapshot) As String
        If releases Is Nothing Then Return "null"
        If Not releases.Ok Then Return "err|" & releases.ErrorText
        Dim sb As New StringBuilder()
        sb.Append("ok|").Append(releases.Repos.Count).Append("|"c)
        For Each r In releases.Repos
            sb.Append(r.Key).Append(":"c).Append(If(r.HasLedger, "1", "0")).Append(":"c) _
              .Append(r.ErrorText).Append(":"c).Append(r.LastBuild).Append(":"c).Append(r.LastBuildAt).Append(":"c) _
              .Append(r.Unpublished.Count).Append(":"c).Append(r.Warnings.Count).Append("|"c)
            For Each kv In r.Cells.OrderBy(Function(x) x.Key, StringComparer.Ordinal)
                sb.Append(kv.Key).Append("="c).Append(kv.Value.Severity).Append("/"c).Append(kv.Value.Text).Append(","c)
            Next
            sb.Append(";"c)
        Next
        Return sb.ToString()
    End Function

    Private Function BuildReposRenderSignature(repos As List(Of RepoInfo), releaseMap As Dictionary(Of String, ReleaseRepo), isDark As Boolean) As String
        Dim sb As New StringBuilder()
        sb.Append(If(isDark, "D", "L")).Append("|"c) _
          .Append(BuildInboxRenderSignature(_inbox)).Append("|"c) _
          .Append(BuildReleasesRenderSignature(_releases)).Append("|"c)
        If repos IsNot Nothing Then
            For Each r In repos
                Dim h As RepoHealthEntry = Nothing
                _repoHealth.TryGetValue(r.Key, h)
                sb.Append(r.Key).Append(":"c).Append(r.Rank).Append(":"c).Append(r.CurrentRelease).Append(":"c) _
                  .Append(If(r.IsHeld, "1", "0")).Append(":"c).Append(If(r.RegistryHold, "1", "0")).Append(":"c) _
                  .Append(If(r.Enabled, "1", "0")).Append(":"c).Append(r.PermissionMode).Append(":"c) _
                  .Append(If(r.ReleasePrepOpen, "1", "0")).Append(":"c).Append(r.ReleasePrepPhase).Append(":"c) _
                  .Append(r.FinishingChainCount).Append(":"c).Append(r.FinishingChainSummary).Append(":"c) _
                  .Append(r.ReleasePrepWarning).Append(":"c).Append(r.RunnableRows).Append(":"c) _
                  .Append(r.IdleRows).Append(":"c).Append(r.QueuedRows).Append(":"c) _
                  .Append(If(h IsNot Nothing AndAlso h.IsDegraded, "D:" & h.State & ":" & h.Reason, "H")).Append(";"c)
            Next
        End If
        Return sb.ToString()
    End Function

    Private Sub DgvWorkers_CellMouseUp(sender As Object, e As DataGridViewCellMouseEventArgs)
        If e.Button <> MouseButtons.Right OrElse e.RowIndex < 0 Then Return
        dgvWorkers.ClearSelection()
        dgvWorkers.Rows(e.RowIndex).Selected = True
        dgvWorkers.CurrentCell = dgvWorkers.Rows(e.RowIndex).Cells(Math.Max(0, e.ColumnIndex))
        Dim w = TryCast(dgvWorkers.Rows(e.RowIndex).Tag, WorkerInfo)
        If w Is Nothing Then Return
        ShowWorkerActionsMenu(w, Cursor.Position)
    End Sub

    Private Sub ShowWorkerActionsMenu(w As WorkerInfo, screenPoint As Point)
        _workerActionMenu?.Dispose()
        Dim menu As New ContextMenuStrip() With {.ShowImageMargin = False}
        Dim directStop = PortfolioState.GetDirectWorkerStopLevel(_latestStopInfo, w.Slot)

        Dim mSpec As New ToolStripMenuItem("Open ticket spec") With {
            .Enabled = (w.Repository <> "" AndAlso w.Ticket <> ""),
            .ToolTipText = If(w.Ticket <> "", $"Open the specification file of {w.Repository}:{w.Ticket}", "No active ticket on this worker")
        }
        AddHandler mSpec.Click, Sub() OpenTicketSpec(w.Repository, w.Ticket)

        Dim mTail As New ToolStripMenuItem("Follow live transcript (pq tail)") With {
            .Enabled = w.Alive,
            .ToolTipText = $"Open a terminal following worker {w.Slot} ('pq tail -Worker {w.Slot}')"
        }
        AddHandler mTail.Click, Sub() Launch($"Following live transcript of worker {w.Slot} ('pq tail -Worker {w.Slot}')..", "tail", "-Worker", CStr(w.Slot))

        Dim mDrain As New ToolStripMenuItem("Finish current ticket and stop") With {
            .Enabled = w.Alive AndAlso Not String.Equals(directStop, "drain", StringComparison.Ordinal),
            .ToolTipText = $"Let worker {w.Slot} finish its current ticket (all remaining passes), then exit without taking another one ('pq stop -Worker {w.Slot} -Level drain')"
        }
        AddHandler mDrain.Click, Async Sub()
                                     LogConsole($"Requesting worker #{w.Slot} to finish its current ticket and stop ('pq stop -Worker {w.Slot} -Level drain')..")
                                     Await RunOwnerVerbAsync(Nothing, "stop", "-Worker", CStr(w.Slot), "-Level", "drain")
                                 End Sub

        Dim mStop As New ToolStripMenuItem("Stop after current pass") With {
            .Enabled = w.Alive,
            .ToolTipText = $"Stop worker {w.Slot} after its current pass finishes ('pq stop -Worker {w.Slot}')"
        }
        AddHandler mStop.Click, Async Sub()
                                    LogConsole($"Requesting stop after current pass for worker {w.Slot} ('pq stop -Worker {w.Slot}')..")
                                    Await RunOwnerVerbAsync(Nothing, "stop", "-Worker", CStr(w.Slot))
                                End Sub

        menu.Items.AddRange({mSpec, New ToolStripSeparator(), mTail, New ToolStripSeparator(), mDrain, mStop})
        If directStop <> "" Then
            Dim mCancel As New ToolStripMenuItem("Cancel pending stop") With {
                .Enabled = w.Alive,
                .ToolTipText = $"Cancel the pending '{directStop}' stop for worker {w.Slot} so it keeps taking new tickets ('pq stop -Worker {w.Slot} -Cancel')"
            }
            AddHandler mCancel.Click, Async Sub()
                                          LogConsole($"Cancelling pending stop for worker #{w.Slot} ('pq stop -Worker {w.Slot} -Cancel')..")
                                          Await RunOwnerVerbAsync(Nothing, "stop", "-Worker", CStr(w.Slot), "-Cancel")
                                      End Sub
            menu.Items.Add(mCancel)
        End If
        ThemeService.ApplyMenuTheme(menu, ThemeService.Palette)
        AddHandler menu.Closed, Sub() If Not IsDisposed Then BeginInvoke(Sub() FlushDeferredRefreshIfIdle())
        _workerActionMenu = menu
        menu.Show(screenPoint)
    End Sub

    Private Sub DgvQueue_CellMouseUp(sender As Object, e As DataGridViewCellMouseEventArgs)
        If e.Button <> MouseButtons.Right OrElse e.RowIndex < 0 Then Return
        dgvQueue.ClearSelection()
        dgvQueue.Rows(e.RowIndex).Selected = True
        dgvQueue.CurrentCell = dgvQueue.Rows(e.RowIndex).Cells(Math.Max(0, e.ColumnIndex))
        Dim row = dgvQueue.Rows(e.RowIndex)
        Dim repoKey = If(row.Cells("colQRepo")?.Value?.ToString(), "").Trim()
        Dim ticketId = If(row.Cells("colQTicket")?.Value?.ToString(), "").Trim()
        Dim ticketTitle = If(row.Cells("colQTitle")?.Value?.ToString(), "").Trim()
        ShowQueueActionsMenu(repoKey, ticketId, ticketTitle, Cursor.Position)
    End Sub

    Private Sub ShowQueueActionsMenu(repoKey As String, ticketId As String, ticketTitle As String, screenPoint As Point)
        _queueActionMenu?.Dispose()
        Dim menu As New ContextMenuStrip() With {.ShowImageMargin = False}
        Dim repo = _repos.FirstOrDefault(Function(x) String.Equals(x.Key, repoKey, StringComparison.OrdinalIgnoreCase))
        Dim hasTicket = (repo IsNot Nothing AndAlso ticketId.Length > 0)

        Dim mStartSession As New ToolStripMenuItem("Start Session..") With {
            .Enabled = hasTicket,
            .ToolTipText = If(hasTicket, $"Launch a selective agent session for {repoKey}:{ticketId}", "Select a ticket row to start a ticket session")
        }
        AddHandler mStartSession.Click, Sub() StartTicketSession(repoKey, ticketId, ticketTitle)

        Dim mProjectSession As New ToolStripMenuItem("New Project Session..") With {
            .Enabled = (repo IsNot Nothing),
            .ToolTipText = If(repo IsNot Nothing, $"Launch a private interactive session inside '{repoKey}'", "Project is not registered")
        }
        AddHandler mProjectSession.Click, Sub() StartProjectSession(repo)

        Dim mSpec As New ToolStripMenuItem("Open ticket spec") With {
            .Enabled = hasTicket,
            .ToolTipText = If(hasTicket, $"Open the specification file of {repoKey}:{ticketId}", "No single ticket spec on this row")
        }
        AddHandler mSpec.Click, Sub() OpenTicketSpec(repoKey, ticketId)

        menu.Items.AddRange({mStartSession, mProjectSession, New ToolStripSeparator(), mSpec})
        ThemeService.ApplyMenuTheme(menu, ThemeService.Palette)
        AddHandler menu.Closed, Sub() If Not IsDisposed Then BeginInvoke(Sub() FlushDeferredRefreshIfIdle())
        _queueActionMenu = menu
        menu.Show(screenPoint)
    End Sub

    Private Sub ShowRepoActionsMenu(r As RepoInfo, screenPoint As Point)
        _repoActionMenu?.Dispose()
        Dim menu As New ContextMenuStrip()
        menu.ShowImageMargin = False

        Dim mWorkspace As New ToolStripMenuItem("Open Project Workspace") With {
            .ToolTipText = $"Opens an independent live workspace window for '{r.Key}'"
        }
        AddHandler mWorkspace.Click, Sub() OpenProjectWorkspace(r)

        Dim mProjectSession As New ToolStripMenuItem("New Project Session..") With {
            .ToolTipText = $"Launch a private interactive agent session inside '{r.Key}'"
        }
        AddHandler mProjectSession.Click, Sub() StartProjectSession(r)

        Dim mLauncher As New ToolStripMenuItem("Open Build & Run Launcher..") With {
            .ToolTipText = $"Opens the Build & Run Launcher scoped to '{r.Key}'"
        }
        AddHandler mLauncher.Click, Sub() OpenBuildLauncher(r.Key)

        Dim mQuiz As New ToolStripMenuItem("Answer questions in terminal (Quiz)") With {
            .ToolTipText = $"Opens an interactive Claude terminal to answer waiting questions for '{r.Key}' (/sza:spec-quiz {r.Key})"
        }
        AddHandler mQuiz.Click, Sub() OpenQuiz(r.Key, $"project '{r.Key}'")

        Dim mSpec As New ToolStripMenuItem("New spec..") With {
            .ToolTipText = $"Draft a new ticket specification for '{r.Key}'"
        }
        AddHandler mSpec.Click, Sub() ShowNewSpec(r.Key)

        Dim mQueue As New ToolStripMenuItem("Open raw ticket queue") With {
            .ToolTipText = $"Open the local ticket queue file of '{r.Key}' in your default editor"
        }
        AddHandler mQueue.Click, Sub() OpenProjectTicketQueue(r)

        Dim mPopoutQueue As New ToolStripMenuItem("Open queue in new window") With {
            .ToolTipText = $"Opens a detached Queue window filtered to '{r.Key}'"
        }
        AddHandler mPopoutQueue.Click, Sub() OpenDetachedPanel(DetachedPanelSurface.Queue, r.Key)

        Dim mExplorer As New ToolStripMenuItem("Open folder in Explorer") With {
            .ToolTipText = $"Open {r.Path} in File Explorer"
        }
        AddHandler mExplorer.Click, Sub() OpenProjectFolder(r)

        Dim mCode As New ToolStripMenuItem("Open in VS Code") With {
            .ToolTipText = $"Open {r.Path} in VS Code"
        }
        AddHandler mCode.Click, Sub() OpenProjectVsCode(r)

        Dim mClaude As New ToolStripMenuItem("Open Claude terminal here") With {
            .ToolTipText = $"Opens an interactive Claude terminal window in {r.Path}"
        }
        AddHandler mClaude.Click, Sub() OpenProjectClaudeSession(r)

        Dim mHoldToggle As ToolStripMenuItem
        If r.QueueHold Then
            mHoldToggle = New ToolStripMenuItem("Release queue hold") With {
                .ToolTipText = $"Remove '{r.Key}' from under hold in PORTFOLIO_QUEUE.md ('pq release {r.Key}')"
            }
            AddHandler mHoldToggle.Click, Sub() SteerRepoDirectAsync("release", r.Key)
        Else
            mHoldToggle = New ToolStripMenuItem("Hold project in queue") With {
                .ToolTipText = $"Move '{r.Key}' under hold in PORTFOLIO_QUEUE.md ('pq hold {r.Key}')"
            }
            AddHandler mHoldToggle.Click, Sub() SteerRepoDirectAsync("hold", r.Key)
        End If

        Dim mStart As New ToolStripMenuItem("Start continuous worker here..") With {
            .ToolTipText = $"Opens a new terminal running a continuous worker that prioritizes '{r.Key}' and takes work from the general queue when '{r.Key}' has nothing ready, returning automatically when ready tickets appear (asks to confirm first; 'pq start -Repo {r.Key}'; add -StrictRepo to keep strict one-project mode)"
        }
        AddHandler mStart.Click, Sub() StartProjectWorker(r)

        menu.Items.AddRange({mWorkspace, mProjectSession, mLauncher, New ToolStripSeparator(), mQuiz, mSpec, mQueue, mPopoutQueue, New ToolStripSeparator(), mExplorer, mCode, mClaude, New ToolStripSeparator(), mHoldToggle, New ToolStripSeparator(), mStart})
        ThemeService.ApplyMenuTheme(menu, ThemeService.Palette)
        AddHandler menu.Closed, Sub() If Not IsDisposed Then BeginInvoke(Sub() FlushDeferredRefreshIfIdle())
        _repoActionMenu = menu
        menu.Show(screenPoint)
    End Sub

    Private Sub OpenProjectFolder(r As RepoInfo)
        LogConsole($"Opening folder in Explorer: {r.Path}")
        Dim err = PqCli.OpenFolder(r.Path)
        If err IsNot Nothing Then LogConsole($"Cannot open folder {r.Path}: {err}")
    End Sub

    Private Sub OpenProjectTicketQueue(r As RepoInfo)
        Dim queuePath = PortfolioState.GetTicketQueuePath(r)
        If File.Exists(queuePath) Then
            LogConsole($"Opening ticket queue of '{r.Key}': {queuePath}")
            Dim err = PqCli.OpenFileWithDefaultApp(queuePath)
            If err IsNot Nothing Then LogConsole($"Cannot open {queuePath}: {err}")
        Else
            LogConsole($"Ticket queue file missing for '{r.Key}': {queuePath}")
            MessageBox.Show(Me, $"No ticket queue file found at:{Environment.NewLine}{queuePath}{Environment.NewLine}{Environment.NewLine}pq reads this project's tickets from its ledger until the file exists.", "Ticket Queue Missing", MessageBoxButtons.OK, MessageBoxIcon.Information)
        End If
    End Sub

    ' The start is watched for a few seconds (a failed Code.exe exits at once with a code and shows nothing), so the
    ' wait runs off the UI thread and the verdict comes back to the console.
    Private Async Sub OpenProjectVsCode(r As RepoInfo)
        Dim folder = r.Path
        LogConsole($"Opening folder in VS Code: {folder}")
        Dim err = Await Task.Run(Function() PqCli.OpenVsCode(folder))
        If IsDisposed Then Return
        If err IsNot Nothing Then LogConsole($"Cannot open VS Code for {folder}: {err}")
    End Sub

    Private Sub OpenProjectClaudeSession(r As RepoInfo)
        LogConsole($"Opening a Claude session in '{r.Key}': a terminal running claude in {r.Path}")
        Dim err = PqCli.OpenClaudeSession(r.Path)
        If err IsNot Nothing Then
            LogConsole($"Cannot open a Claude session for {r.Path}: {err}")
            MessageBox.Show(Me, $"Cannot open a Claude session in '{r.Key}':{Environment.NewLine}{err}", "Claude session", MessageBoxButtons.OK, MessageBoxIcon.Warning)
        End If
    End Sub

    Private Sub StartProjectWorker(r As RepoInfo)
        ' A pinned worker prioritizes this project, takes general-queue work when nothing here is ready, and
        ' returns automatically when ready tickets appear (add -StrictRepo for strict one-project mode).
        ' A click anywhere in the cell, or a double click, must not start two workers that spend tokens: ask first.
        If MessageBox.Show(Me, $"Start a worker that prioritizes '{r.Key}'? When '{r.Key}' has nothing ready, it takes work from the general queue and returns automatically when '{r.Key}' has ready tickets again. Use 'pq start -Repo {r.Key} -StrictRepo' to keep strict one-project mode.", "Start on this project", MessageBoxButtons.YesNo, MessageBoxIcon.Question) <> DialogResult.Yes Then Return
        LogConsole($"Launching 'pq start -Repo {r.Key}' in a new terminal..")
        Dim err = PqCli.LaunchInteractive("start", "-Repo", r.Key)
        If err IsNot Nothing Then
            LogConsole($"Launch failed: {err}")
            MessageBox.Show(Me, $"Cannot start a worker on '{r.Key}':{Environment.NewLine}{err}", "Start on this project", MessageBoxButtons.OK, MessageBoxIcon.Warning)
        End If
        RefreshAll()
    End Sub

    Private Async Function PauseWorkersAsync() As Task
        If _pauseToggleBusy Then Return
        _pauseToggleBusy = True
        Try
            LogConsole("Pausing: no worker launches a new pass, passes in flight finish ('pq pause')..")
            Await RunOwnerVerbAsync(btnPause, "pause")
        Finally
            _pauseToggleBusy = False
            If Not IsDisposed Then RefreshAll()
        End Try
    End Function

    Private Async Function ResumeWorkersAsync() As Task
        If _pauseToggleBusy Then Return
        _pauseToggleBusy = True
        Try
            LogConsole("Resuming ('pq resume')..")
            Await RunOwnerVerbAsync(btnResume, "resume")
        Finally
            _pauseToggleBusy = False
            If Not IsDisposed Then RefreshAll()
        End Try
    End Function

    Private Sub InitializeTrayService()
        If _trayService IsNot Nothing OrElse IsDisposed Then Return
        Dim callbacks As New TrayHostCallbacks With {
            .ShowMainWindow = AddressOf RestoreFromTray,
            .OpenCommandPalette = Sub() SummonAndOpenCommandPalette(),
            .RestoreWorkspace = Sub(presetName As String)
                                    RestoreFromTray()
                                    RestoreWorkspacePreset(presetName)
                                End Sub,
            .OpenNewSpec = Sub() ShowNewSpec(SelectedRepoKey()),
            .TogglePauseResume = Async Sub(currentlyPaused As Boolean)
                                     If currentlyPaused Then
                                         Await ResumeWorkersAsync()
                                     Else
                                         Await PauseWorkersAsync()
                                     End If
                                 End Sub,
            .StopWorkers = Sub() BtnStop_Click(Me, EventArgs.Empty),
            .OpenLimits = Sub() BtnLimits_Click(Me, EventArgs.Empty),
            .OpenHealthHub = Sub() OpenHealthHub(),
            .ExitApplication = AddressOf RequestExitFromTray,
            .IsPauseToggleBusy = Function() _pauseToggleBusy,
            .CanStopWorkers = Function() btnStop IsNot Nothing AndAlso btnStop.Enabled
        }
        _trayService = New TrayService(callbacks)
        _trayService.DictateVoiceTaskHandler = AddressOf OnTrayDictateVoiceTask
        _notificationService = New NotificationService(_trayService, NotificationSettings.FromUiState(_savedState))
        _trayService.ExtraMenuItemsProvider = Function() If(_notificationService IsNot Nothing, _notificationService.CreateTrayMenuItems(AddressOf OpenNotificationSettingsDialog), Array.Empty(Of ToolStripItem)())
        AddHandler _notificationService.SettingsChanged, AddressOf OnNotificationSettingsChanged
        AddHandler _notificationService.NotificationClicked, AddressOf OnNotificationClicked
        AddHandler SessionRegistry.DefaultInstance.SessionStateChanged, AddressOf OnTrackedSessionStateChanged
    End Sub

    Private Sub OnTrackedSessionStateChanged(sender As Object, e As SessionStateChangedEventArgs)
        If IsDisposed OrElse e Is Nothing OrElse e.Session Is Nothing Then Return
        Dim apply = Sub()
                        If IsDisposed OrElse _notificationService Is Nothing Then Return
                        If e.NewState = SessionState.WaitingForInput Then
                            _notificationService.NotifySessionWaiting(e.Session)
                        ElseIf e.PreviousState = SessionState.WaitingForInput Then
                            _notificationService.ClearSessionWaiting(e.Session.SessionId)
                        End If
                    End Sub
        If Me.IsHandleCreated AndAlso Me.InvokeRequired Then
            Try
                Me.BeginInvoke(apply)
            Catch
            End Try
        Else
            apply()
        End If
    End Sub

    Private Sub OnNotificationSettingsChanged(sender As Object, updated As NotificationSettings)
        If IsDisposed OrElse updated Is Nothing Then Return
        If _savedState Is Nothing Then _savedState = New UiStateData()
        updated.CopyToUiState(_savedState)
        UiState.Save(_savedState)
        Dim quietText = If(updated.QuietHoursEnabled, $"quiet hours {NotificationService.FormatQuietHoursWindow(updated.QuietStartHour, updated.QuietEndHour)}", "quiet hours off")
        Dim muteText = If(updated.MuteNonCritical, "non-critical muted", "all high-signal active")
        LogConsole($"Notifications updated: enabled={updated.NotificationsEnabled}, {muteText}, {quietText}.")
    End Sub

    Private Sub OpenNotificationSettingsDialog()
        If IsDisposed OrElse _notificationService Is Nothing Then Return
        Dim owner As IWin32Window = If(Me.Visible, DirectCast(Me, IWin32Window), Nothing)
        Dim updated = NotificationService.ShowSettingsDialog(owner, _notificationService.Settings)
        If updated IsNot Nothing Then
            _notificationService.UpdateSettings(updated)
        End If
    End Sub

    Private Sub OnNotificationClicked(sender As Object, record As NotificationRecord)
        If IsDisposed OrElse record Is Nothing Then Return
        RouteNotificationClick(record)
    End Sub

    Friend Sub RouteNotificationClick(record As NotificationRecord)
        If IsDisposed OrElse record Is Nothing Then Return
        RestoreFromTray()
        Dim route = NotificationService.ResolveRouteTarget(record)
        Select Case record.Kind
            Case NotificationKind.WorkerStall
                SelectWorkerRowInMainGrid(route.WorkerSlot, route.RepoKey, route.TicketId)
                OpenDetachedPanel(DetachedPanelSurface.Workers)
            Case NotificationKind.ProviderLimit
                BtnLimits_Click(Me, EventArgs.Empty)
            Case NotificationKind.BuildDelivered
                If _tabReleases IsNot Nothing Then tabLeft.SelectedTab = _tabReleases
                OpenDetachedPanel(DetachedPanelSurface.Releases)
            Case NotificationKind.RedNightly
                If route.RepoKey.Length > 0 AndAlso _repos.Any(Function(r) String.Equals(r.Key, route.RepoKey, StringComparison.OrdinalIgnoreCase)) Then
                    OpenProjectWorkspace(route.RepoKey)
                Else
                    BtnProblems_Click(Me, EventArgs.Empty)
                End If
            Case NotificationKind.SessionWaiting
                OpenSessionsPanel()
        End Select
        LogConsole($"Notification click routed ({record.Kind}): {record.AlertKey} -> {route.WindowKind}{If(route.InstanceKey.Length > 0, "|" & route.InstanceKey, "")}")
    End Sub

    Private Sub SelectWorkerRowInMainGrid(slot As Integer?, repoKey As String, ticketId As String)
        If dgvWorkers Is Nothing OrElse dgvWorkers.Rows.Count = 0 Then Return
        For i = 0 To dgvWorkers.Rows.Count - 1
            Dim w = TryCast(dgvWorkers.Rows(i).Tag, WorkerInfo)
            If w Is Nothing Then Continue For
            Dim slotMatch = slot.HasValue AndAlso w.Slot = slot.Value
            Dim ticketMatch = Not String.IsNullOrWhiteSpace(ticketId) AndAlso String.Equals(w.Ticket, ticketId, StringComparison.OrdinalIgnoreCase)
            If slotMatch OrElse (ticketMatch AndAlso (String.IsNullOrWhiteSpace(repoKey) OrElse String.Equals(w.Repository, repoKey, StringComparison.OrdinalIgnoreCase))) Then
                dgvWorkers.ClearSelection()
                dgvWorkers.Rows(i).Selected = True
                Try
                    dgvWorkers.CurrentCell = dgvWorkers.Rows(i).Cells(0)
                    dgvWorkers.FirstDisplayedScrollingRowIndex = i
                Catch
                End Try
                Exit For
            End If
        Next
    End Sub

    Private Sub DisposeNotificationAndTrayServices()
        RemoveHandler SessionRegistry.DefaultInstance.SessionStateChanged, AddressOf OnTrackedSessionStateChanged
        If _notificationService IsNot Nothing Then
            RemoveHandler _notificationService.SettingsChanged, AddressOf OnNotificationSettingsChanged
            RemoveHandler _notificationService.NotificationClicked, AddressOf OnNotificationClicked
            _notificationService.Dispose()
            _notificationService = Nothing
        End If
        If _trayService IsNot Nothing Then
            _trayService.DictateVoiceTaskHandler = Nothing
            _trayService.ExtraMenuItemsProvider = Nothing
            _trayService?.Dispose()
            _trayService = Nothing
        End If
    End Sub

    Friend Sub RestoreFromTray()
        If IsDisposed Then Return
        Me.ShowInTaskbar = True
        If Not Me.Visible Then Me.Show()
        If Me.WindowState = FormWindowState.Minimized Then
            Me.WindowState = FormWindowState.Normal
        End If
        Me.BringToFront()
        Me.Activate()
    End Sub

    Private Sub HideToTray()
        If IsDisposed Then Return
        Me.Hide()
        Me.ShowInTaskbar = False
        If Not _trayMinimizeNoticeLogged Then
            _trayMinimizeNoticeLogged = True
            LogConsole("Minimized to system tray - double-click the tray icon to restore, or right-click -> Exit to quit.")
        End If
    End Sub

    Friend Sub RequestExitFromTray()
        If IsDisposed Then Return
        _explicitExitRequested = True
        If Me.IsHandleCreated Then
            Me.BeginInvoke(New Action(AddressOf ExecuteExitFromTray))
        Else
            ExecuteExitFromTray()
        End If
    End Sub

    Private Sub ExecuteExitFromTray()
        If IsDisposed Then Return
        _explicitExitRequested = True
        Me.Close()
    End Sub

    Private Sub InitializeCommandPaletteServices(state As UiStateData)
        _globalPaletteHotkeyEnabled = If(state IsNot Nothing, state.GlobalPaletteHotkeyEnabled, False)
        _globalPaletteHotkeySpec = GlobalHotkeyService.NormalizeSpec(If(state IsNot Nothing, state.GlobalPaletteHotkeySpec, GlobalHotkeyService.DefaultHotkeySpec))
        _paletteIndexService = BuildPaletteIndexService()
        _skillLaunchService = BuildSkillLaunchService()
        _globalHotkeyService = New GlobalHotkeyService(Me, AddressOf OnGlobalPaletteHotkeyPressed)
        _windowManager.RegisterPaletteShortcut(AddressOf OpenCommandPalette)

        If _globalPaletteHotkeyEnabled Then
            ApplyGlobalPaletteHotkey(True, _globalPaletteHotkeySpec, persist:=False, showConflictNotice:=False)
        Else
            UpdateGlobalHotkeyMenuItem()
        End If
    End Sub

    Private Function BuildPaletteIndexService() As PaletteIndexService
        Dim ctx As New PaletteIndexContext With {
            .ReposProvider = Function() _repos.ToList(),
            .WorkersProvider = Function() _latestWorkers.ToList(),
            .StopInfoProvider = Function() If(_latestStopInfo, PortfolioState.GetStopInfo()),
            .OpenWindowsProvider = Function() _windowManager.GetOpenWindows(),
            .MainWindowTitleProvider = Function() If(String.IsNullOrWhiteSpace(Me.Text), "PQShell", Me.Text)
        }
        Return New PaletteIndexService(ctx)
    End Function

    Private Function BuildSkillLaunchService() As SkillLaunchService
        Dim ctx As New SkillLaunchContext With {
            .ReposProvider = Function() _repos.ToList(),
            .WorkersProvider = Function() _latestWorkers.ToList(),
            .PreflightOptions = BuildSessionPreflightOptions(),
            .SessionRegistry = SessionRegistry.DefaultInstance
        }
        Return New SkillLaunchService(ctx)
    End Function

    Private Function CreateCommandPaletteForm() As FormCommandPalette
        If _paletteIndexService Is Nothing Then _paletteIndexService = BuildPaletteIndexService()
        If _skillLaunchService Is Nothing Then _skillLaunchService = BuildSkillLaunchService()

        Dim callbacks As New PaletteExecutionCallbacks With {
            .IndexService = _paletteIndexService,
            .SkillCatalog = SkillCatalogService.DefaultInstance,
            .SkillLauncher = _skillLaunchService,
            .DefaultRepoKey = SelectedRepoKey(),
            .OpenProject = Sub(repoKey As String) OpenProjectWorkspace(repoKey),
            .OpenTicket = Sub(repoKey As String, ticketId As String) OpenTicketFromPalette(repoKey, ticketId),
            .FocusWindow = Sub(windowKey As String) FocusWindowFromPalette(windowKey),
            .RestorePreset = Sub(presetName As String) RestoreWorkspacePreset(presetName),
            .ExecutePortfolioAction = Sub(actionId As String) ExecutePortfolioActionFromPalette(actionId),
            .RunBuildScript = Function(ownerWin As IWin32Window, item As PaletteItem) RunBuildScriptFromPalette(ownerWin, item),
            .OpenSkillCard = Function(ownerWin As IWin32Window, skill As SkillDescriptor, defaultRepo As String, defaultTicket As String) As SkillLaunchOutcome
                                 Return OpenSkillLaunchCardFromPalette(ownerWin, skill, defaultRepo, defaultTicket)
                             End Function
        }
        Return New FormCommandPalette(callbacks)
    End Function

    Friend Sub OpenCommandPalette(Optional ownerWindow As Form = Nothing)
        If IsDisposed Then Return
        If _activeCommandPalette IsNot Nothing AndAlso Not _activeCommandPalette.IsDisposed Then
            _activeCommandPalette.ResetAndFocus()
            WindowManager.FocusWindow(_activeCommandPalette)
            Return
        End If

        Dim targetOwner As Form = If(ownerWindow IsNot Nothing AndAlso Not ownerWindow.IsDisposed AndAlso ownerWindow.Visible, ownerWindow, Me)
        If targetOwner Is Me AndAlso Not Me.Visible Then
            RestoreFromTray()
        End If

        Dim palette = CreateCommandPaletteForm()
        _activeCommandPalette = palette
        Try
            palette.ShowDialog(targetOwner)
        Finally
            _activeCommandPalette = Nothing
            palette.Dispose()
        End Try
    End Sub

    Friend Sub SummonAndOpenCommandPalette()
        If IsDisposed Then Return
        RestoreFromTray()
        GlobalHotkeyService.SummonAndForeground(Me)
        OpenCommandPalette(Me)
    End Sub

    Private Sub OnGlobalPaletteHotkeyPressed()
        If IsDisposed Then Return
        SummonAndOpenCommandPalette()
    End Sub

    Private Sub ToggleGlobalPaletteHotkey()
        Dim targetEnabled = Not _globalPaletteHotkeyEnabled
        ApplyGlobalPaletteHotkey(targetEnabled, _globalPaletteHotkeySpec, persist:=True, showConflictNotice:=True)
    End Sub

    Private Sub ApplyGlobalPaletteHotkey(enabled As Boolean, spec As String, persist As Boolean, showConflictNotice As Boolean)
        If _globalHotkeyService Is Nothing Then
            _globalHotkeyService = New GlobalHotkeyService(Me, AddressOf OnGlobalPaletteHotkeyPressed)
        End If

        Dim normalizedSpec = GlobalHotkeyService.NormalizeSpec(spec)
        Dim result = _globalHotkeyService.Apply(enabled, normalizedSpec)
        _globalPaletteHotkeyEnabled = result.Registered
        _globalPaletteHotkeySpec = result.HotkeySpec

        If Not String.IsNullOrWhiteSpace(result.Message) Then
            LogConsole(result.Message)
        End If

        If showConflictNotice AndAlso enabled AndAlso Not result.Registered Then
            MessageBox.Show(Me, result.Message, "Global Palette Hotkey", MessageBoxButtons.OK, MessageBoxIcon.Warning)
        End If

        If persist Then
            If _savedState Is Nothing Then _savedState = New UiStateData()
            _savedState.GlobalPaletteHotkeyEnabled = _globalPaletteHotkeyEnabled
            _savedState.GlobalPaletteHotkeySpec = _globalPaletteHotkeySpec
            UiState.Save(_savedState)
        End If

        UpdateGlobalHotkeyMenuItem()
    End Sub

    Private Sub OpenTicketFromPalette(repoKey As String, ticketId As String)
        Dim cleanRepo = If(repoKey, "").Trim()
        Dim cleanTicket = If(ticketId, "").Trim()
        If cleanRepo.Length = 0 OrElse cleanTicket.Length = 0 Then Return

        If PaletteNavigationHooks.HasOpenTicketWorkbench AndAlso PaletteNavigationHooks.TryOpenTicketWorkbench(Me, cleanRepo, cleanTicket) Then
            LogConsole($"Opened Ticket Workbench for {cleanRepo}:{cleanTicket}.")
            Return
        End If

        txtSteer.Text = $"{cleanRepo}:{cleanTicket}"
        PublishMainSelection(cleanRepo, cleanTicket)
        OpenTicketSpec(cleanRepo, cleanTicket)
    End Sub

    Private Sub FocusWindowFromPalette(windowKey As String)
        Dim cleanKey = If(windowKey, "").Trim()
        If cleanKey.Length = 0 Then Return

        If String.Equals(cleanKey, PaletteIndexService.MainWindowId, StringComparison.OrdinalIgnoreCase) Then
            RestoreFromTray()
            WindowManager.FocusWindow(Me)
            Return
        End If

        If Not _windowManager.FocusWindowByKey(cleanKey) Then
            LogConsole($"Window '{cleanKey}' is no longer open.")
        End If
    End Sub

    Private Async Function ForceKillWorkersConfirmedAsync() As Task
        LogConsole("Terminating runner children ('pq stop -Kill')..")
        Await RunOwnerVerbAsync(btnKill, "stop", "-Kill")
    End Function

    Private Async Sub ExecutePortfolioActionFromPalette(actionId As String)
        Select Case If(actionId, "").Trim()
            Case PaletteIndexService.ActionStartWorker
                Launch("Launching 'pq start' in a new terminal..", "start")
            Case PaletteIndexService.ActionStartOnePass
                Launch("Launching 'pq start -MaxTickets 1' in a new terminal..", "start", "-MaxTickets", "1")
            Case PaletteIndexService.ActionDrain
                Launch("Launching 'pq start -Drain' in a new terminal..", "start", "-Drain")
            Case PaletteIndexService.ActionPauseResume
                Dim paused = (_latestStopInfo IsNot Nothing AndAlso _latestStopInfo.Paused)
                If paused Then
                    Await ResumeWorkersAsync()
                Else
                    Await PauseWorkersAsync()
                End If
            Case PaletteIndexService.ActionStopAfterPass
                BtnStop_Click(Me, EventArgs.Empty)
            Case PaletteIndexService.ActionStopAll
                Await ForceKillWorkersConfirmedAsync()
            Case PaletteIndexService.ActionRefreshNow
                If btnRefreshNow.Enabled Then
                    btnRefreshNow.PerformClick()
                Else
                    RefreshAll()
                End If
            Case PaletteIndexService.ActionNewSpec
                ShowNewSpec(SelectedRepoKey())
            Case PaletteIndexService.ActionRegisterProject
                BtnRegister_Click(Me, EventArgs.Empty)
            Case PaletteIndexService.ActionDoctor
                BtnDoctor_Click(Me, EventArgs.Empty)
            Case PaletteIndexService.ActionDailyReport
                BtnReport_Click(Me, EventArgs.Empty)
            Case PaletteIndexService.ActionOpenProblems
                BtnProblems_Click(Me, EventArgs.Empty)
            Case PaletteIndexService.ActionDryRunPreview
                BtnDryRun_Click(Me, EventArgs.Empty)
            Case PaletteIndexService.ActionProviderLimits
                BtnLimits_Click(Me, EventArgs.Empty)
            Case PaletteIndexService.ActionProviders
                OpenProvidersWindow()
            Case PaletteIndexService.ActionActiveSessions
                OpenSessionsPanel()
            Case PaletteIndexService.ActionBuildRunLauncher
                OpenBuildLauncher(SelectedRepoKey())
            Case PaletteIndexService.ActionArrangeQueue
                BtnArrange_Click(Me, EventArgs.Empty)
            Case Else
                LogConsole($"Unknown portfolio action '{actionId}'.")
        End Select
    End Sub

    Private Sub BtnLauncher_Click(sender As Object, e As EventArgs)
        OpenBuildLauncher(SelectedRepoKey())
    End Sub

    Private Sub InitializeLauncherHooks()
        _launcherPresetsProvider = LauncherPresetStore.CreateWorkspacePresetsProvider()
        ProjectWorkspaceHooks.RegisterCustomScriptPresetsProvider(_launcherPresetsProvider)

        _paletteLauncherCommandsProvider = Function(repoKey As String, repoPath As String) As IEnumerable(Of PaletteItem)
                                               Dim items As New List(Of PaletteItem)()
                                               For Each cmd In LauncherCommandProvider.DefaultInstance.GetCommandsForProject(repoKey, repoPath)
                                                   If cmd Is Nothing Then Continue For
                                                   Dim pal As New PaletteItem With {
                                                       .Id = cmd.Id,
                                                       .Title = cmd.Title,
                                                       .Subtitle = cmd.Subtitle,
                                                       .Category = PaletteCategory.BuildRunScripts,
                                                       .Kind = PaletteItemKind.BuildRunScript,
                                                       .RepoKey = cmd.RepoKey,
                                                       .ActionPayload = cmd.ActionId,
                                                       .SafetyKind = If(cmd.RequireConfirmation, PaletteSafetyKind.ConfirmRequired, PaletteSafetyKind.Routine),
                                                       .SafetyWarning = cmd.ConfirmationReason
                                                   }
                                                   If cmd.Keywords IsNot Nothing Then pal.Keywords.AddRange(cmd.Keywords)
                                                   items.Add(pal)
                                               Next
                                               Return items
                                           End Function
        PaletteLauncherHooks.RegisterCommandsProvider(_paletteLauncherCommandsProvider)

        _paletteLauncherCommandRunner = Function(ownerWin As IWin32Window, item As PaletteItem) As Boolean
                                            If item Is Nothing Then Return False
                                            OpenBuildLauncher(item.RepoKey)
                                            LogConsole($"Opened Build & Run Launcher for '{item.Title}'.")
                                            Return True
                                        End Function
        PaletteLauncherHooks.RegisterCommandRunner(_paletteLauncherCommandRunner)
    End Sub

    Private Sub DisposeLauncherIntegration()
        If _launcherPresetsProvider IsNot Nothing Then
            If Object.ReferenceEquals(ProjectWorkspaceHooks.CustomScriptPresetsProvider, _launcherPresetsProvider) Then
                ProjectWorkspaceHooks.RegisterCustomScriptPresetsProvider(Nothing)
            End If
            _launcherPresetsProvider = Nothing
        End If
        If _paletteLauncherCommandsProvider IsNot Nothing Then
            PaletteLauncherHooks.UnregisterCommandsProvider(_paletteLauncherCommandsProvider)
            _paletteLauncherCommandsProvider = Nothing
        End If
        If _paletteLauncherCommandRunner IsNot Nothing Then
            PaletteLauncherHooks.UnregisterCommandRunner(_paletteLauncherCommandRunner)
            _paletteLauncherCommandRunner = Nothing
        End If
        LauncherResourceCoordinator.DefaultInstance.CleanupAllManualTokens()
    End Sub

    Friend Function OpenBuildLauncher(Optional repoKey As String = "") As FormBuildLauncher
        Dim cleanKey = If(repoKey, "").Trim()
        Return _windowManager.OpenOrFocus(Of FormBuildLauncher)(
            FormBuildLauncher.WindowKind,
            cleanKey,
            factory:=Function(inst As String) New FormBuildLauncher(inst),
            onCreated:=Sub(f As FormBuildLauncher) LogConsole($"Opened Build & Run Launcher{If(cleanKey.Length > 0, $" for '{cleanKey}'", "")}."),
            onFocused:=Sub(f As FormBuildLauncher)
                           If cleanKey.Length > 0 Then f.SelectProject(cleanKey)
                           f.RequestRefresh()
                       End Sub)
    End Function

    Private Function RunBuildScriptFromPalette(ownerWin As IWin32Window, item As PaletteItem) As Boolean
        If item Is Nothing Then Return False
        If PaletteLauncherHooks.HasCommandRunner AndAlso PaletteLauncherHooks.TryRunCommand(ownerWin, item.Clone()) Then
            Return True
        End If
        OpenBuildLauncher(item.RepoKey)
        LogConsole($"Opened Build & Run Launcher for '{item.Title}'.")
        Return True
    End Function

    Private Function GetOpenPaletteTicketsForProject(repoKey As String) As IReadOnlyList(Of PaletteItem)
        Dim result As New List(Of PaletteItem)()
        Dim cleanRepo = If(repoKey, "").Trim()
        If _paletteIndexService Is Nothing OrElse cleanRepo.Length = 0 Then Return result
        For Each item In _paletteIndexService.BuildCategory(PaletteCategory.OpenTickets, includeArchived:=False)
            If item IsNot Nothing AndAlso String.Equals(item.RepoKey, cleanRepo, StringComparison.OrdinalIgnoreCase) Then
                result.Add(item)
            End If
        Next
        Return result
    End Function

    Private Function OpenSkillLaunchCardFromPalette(
        ownerWin As IWin32Window,
        skill As SkillDescriptor,
        defaultRepo As String,
        defaultTicket As String) As SkillLaunchOutcome

        If skill Is Nothing Then Return Nothing
        If _skillLaunchService Is Nothing Then _skillLaunchService = BuildSkillLaunchService()

        Dim hostOwner As IWin32Window = If(ownerWin, DirectCast(Me, IWin32Window))
        Using card As New FormSkillLaunchCard(
            skill,
            _skillLaunchService,
            _repos.ToList(),
            Function(repoKey As String) GetOpenPaletteTicketsForProject(repoKey),
            defaultRepo,
            defaultTicket)
            If card.ShowDialog(hostOwner) = DialogResult.OK Then
                Dim outcome = card.ResultOutcome
                If outcome IsNot Nothing AndAlso outcome.Launched Then
                    LogConsole($"Launched skill '{skill.Title}' via {If(String.IsNullOrWhiteSpace(outcome.HostDisplayName), outcome.HostId, outcome.HostDisplayName)}.")
                End If
                Return outcome
            End If
        End Using
        Return Nothing
    End Function

    Private Sub SaveMainWindowUiState()
        Dim bounds As Rectangle = If(WindowState = FormWindowState.Normal, Me.Bounds, Me.RestoreBounds)
        Dim fallback = _savedState
        Dim notif = If(_notificationService IsNot Nothing, _notificationService.Settings, Nothing)
        Dim hasBounds = bounds.Width > 0 AndAlso bounds.Height > 0
        Dim state As New UiStateData With {
            .WindowX = If(hasBounds, bounds.Location.X, fallback?.WindowX),
            .WindowY = If(hasBounds, bounds.Location.Y, fallback?.WindowY),
            .WindowWidth = If(hasBounds, bounds.Width, fallback?.WindowWidth),
            .WindowHeight = If(hasBounds, bounds.Height, fallback?.WindowHeight),
            .WindowMaximized = (Me.WindowState = FormWindowState.Maximized),
            .MainSplitterDistance = splitMain.SplitterDistance,
            .MonitorSplitterDistance = splitRightMonitor.SplitterDistance,
            .ConsoleHeight = If(_consoleCollapsed, _consoleExpandedHeight, pnlBottom.Height),
            .ConsoleCollapsed = _consoleCollapsed,
            .AutoRefresh = chkAutoRefresh.Checked,
            .KeepDaemonAlive = chkKeepDaemonAlive.Checked,
            .Theme = ThemeService.Mode.ToString(),
            .NotificationsEnabled = If(notif IsNot Nothing, notif.NotificationsEnabled, If(fallback IsNot Nothing, fallback.NotificationsEnabled, True)),
            .MuteNonCritical = If(notif IsNot Nothing, notif.MuteNonCritical, If(fallback IsNot Nothing, fallback.MuteNonCritical, False)),
            .QuietHoursEnabled = If(notif IsNot Nothing, notif.QuietHoursEnabled, If(fallback IsNot Nothing, fallback.QuietHoursEnabled, False)),
            .QuietStartHour = If(notif IsNot Nothing, notif.QuietStartHour, If(fallback IsNot Nothing, fallback.QuietStartHour, NotificationService.DefaultQuietStartHour)),
            .QuietEndHour = If(notif IsNot Nothing, notif.QuietEndHour, If(fallback IsNot Nothing, fallback.QuietEndHour, NotificationService.DefaultQuietEndHour)),
            .VoiceGlobalHotkeyEnabled = If(fallback IsNot Nothing, fallback.VoiceGlobalHotkeyEnabled, False),
            .VoiceHotkeySpec = If(fallback IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(fallback.VoiceHotkeySpec), fallback.VoiceHotkeySpec, VoiceHotkeyManager.DefaultHotkeySpec),
            .GlobalPaletteHotkeyEnabled = _globalPaletteHotkeyEnabled,
            .GlobalPaletteHotkeySpec = GlobalHotkeyService.NormalizeSpec(_globalPaletteHotkeySpec)
        }
        _savedState = state
        UiState.Save(state)
    End Sub

    Protected Overrides Sub OnFormClosing(e As FormClosingEventArgs)
        Dim liveWorkers = _latestWorkers.Where(Function(w) w.Alive).Count()
        Dim openSecondary = _windowManager.OpenCount
        Dim monitoringActive = chkAutoRefresh.Checked OrElse IsDaemonConnected()

        If TrayService.ShouldMinimizeToTrayOnClose(e.CloseReason, _explicitExitRequested, liveWorkers, openSecondary, monitoringActive) Then
            e.Cancel = True
            SaveMainWindowUiState()
            HideToTray()
            Return
        End If

        If Not _isClosingToExit Then
            _isClosingToExit = True
            SaveMainWindowUiState()
            _windowManager.UnregisterPaletteShortcut()
            _globalHotkeyService?.Dispose()
            _globalHotkeyService = Nothing
            _windowManager.CloseAll()
            DisposeLauncherIntegration()
            DisposeVoiceIntegration()
            DisposeDaemonClient()
            DisposeNotificationAndTrayServices()
        End If

        MyBase.OnFormClosing(e)
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        _windowManager.UnregisterPaletteShortcut()
        _globalHotkeyService?.Dispose()
        _globalHotkeyService = Nothing
        DisposeLauncherIntegration()
        DisposeVoiceIntegration()
        DisposeDaemonClient()
        RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        SessionYieldController.DefaultInstance.DetachRegistry(SessionRegistry.DefaultInstance)
        ProjectWorkspaceHooks.SelectiveSessionHandler = Nothing
        MyBase.OnFormClosed(e)
        DisposeNotificationAndTrayServices()
        _repoActionMenu?.Dispose()
        _workerActionMenu?.Dispose()
        _queueActionMenu?.Dispose()
        DisposeToolbarMenus()
        _boldRepos.Dispose()
        _boldWorkers.Dispose()
    End Sub
End Class
