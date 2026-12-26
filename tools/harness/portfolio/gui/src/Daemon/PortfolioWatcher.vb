Option Explicit On
Option Strict On

Imports System.Linq
Imports System.Threading

''' <summary>
''' Debounced incremental filesystem watcher over the portfolio root and registered repositories.
''' Uses deduplicated per-directory FileSystemWatcher instances (IncludeSubdirectories = False)
''' so unrelated repo trees (.git, bin, obj) never generate event storms, and handles atomic
''' temp-file renames by inspecting both FullPath and OldFullPath.
''' </summary>
Public NotInheritable Class PortfolioWatcher
    Implements IDisposable

    Public Const DefaultDebounceMs As Integer = 150
    Public Const MaxDebounceDelayMs As Integer = 500
    Public Const MinDebounceMs As Integer = 25
    Public Const MaxAllowedDebounceMs As Integer = 750
    Public Const WatcherInternalBufferBytes As Integer = 32768

    Private NotInheritable Class WatcherRegistration
        Public Property DirectoryPath As String = ""
        Public Property Kind As String = ""
        Public Property RepoKey As String = ""
        Public Property Watcher As FileSystemWatcher
    End Class

    Private ReadOnly _cache As DaemonStateCache
    Private ReadOnly _debounceMs As Integer
    Private ReadOnly _maxDebounceDelayMs As Integer
    Private ReadOnly _lifecycleLock As New Object()
    Private ReadOnly _pendingLock As New Object()
    Private ReadOnly _watchers As New Dictionary(Of String, WatcherRegistration)(StringComparer.OrdinalIgnoreCase)

    Private _debounceTimer As System.Threading.Timer = Nothing
    Private _pendingScope As DaemonRefreshScope = DaemonRefreshScope.None
    Private ReadOnly _pendingRepoKeys As New HashSet(Of String)(StringComparer.Ordinal)
    Private _needsWatcherSync As Boolean = False
    Private _firstPendingUtcTicks As Long = 0L
    Private _flushing As Boolean = False
    Private _running As Boolean = False
    Private _disposed As Boolean = False
    Private _overflowCount As Long = 0L

    Public Event WatcherError(sender As Object, repoKey As String, ex As Exception)

    Public Sub New(
        cache As DaemonStateCache,
        Optional debounceMs As Integer = DefaultDebounceMs,
        Optional maxDebounceDelayMs As Integer = MaxDebounceDelayMs)

        If cache Is Nothing Then
            Throw New ArgumentNullException(NameOf(cache))
        End If
        _cache = cache
        _debounceMs = Math.Max(MinDebounceMs, Math.Min(MaxAllowedDebounceMs, debounceMs))
        _maxDebounceDelayMs = Math.Max(_debounceMs, Math.Min(MaxAllowedDebounceMs, maxDebounceDelayMs))
    End Sub

    Public ReadOnly Property IsRunning As Boolean
        Get
            SyncLock _lifecycleLock
                Return _running AndAlso Not _disposed
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property DebounceMs As Integer
        Get
            Return _debounceMs
        End Get
    End Property

    Public ReadOnly Property EffectiveMaxDebounceDelayMs As Integer
        Get
            Return _maxDebounceDelayMs
        End Get
    End Property

    Public ReadOnly Property ActiveWatcherCount As Integer
        Get
            SyncLock _lifecycleLock
                Return _watchers.Count
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property OverflowCount As Long
        Get
            Return Interlocked.Read(_overflowCount)
        End Get
    End Property

    ' ---- pure classification helpers ----

    Public Shared Function ClassifyPortfolioRootFile(
        fileName As String,
        Optional portfolioQueueFileName As String = "PORTFOLIO_QUEUE.md") As DaemonRefreshScope

        If String.IsNullOrWhiteSpace(fileName) Then Return DaemonRefreshScope.None
        Dim name = fileName.Trim()

        If String.Equals(name, "repos.json", StringComparison.OrdinalIgnoreCase) Then
            Return DaemonRefreshScope.Registry Or DaemonRefreshScope.ProviderLimits
        End If

        Dim qName = If(String.IsNullOrWhiteSpace(portfolioQueueFileName), "PORTFOLIO_QUEUE.md", portfolioQueueFileName.Trim())
        If String.Equals(name, qName, StringComparison.OrdinalIgnoreCase) Then
            Return DaemonRefreshScope.Queue
        End If

        If String.Equals(name, "STOP", StringComparison.OrdinalIgnoreCase) OrElse
           String.Equals(name, "PAUSE", StringComparison.OrdinalIgnoreCase) OrElse
           name.StartsWith("STOP-", StringComparison.OrdinalIgnoreCase) Then
            Return DaemonRefreshScope.StopState Or DaemonRefreshScope.ProviderLimits
        End If

        If String.Equals(name, "runs.jsonl", StringComparison.OrdinalIgnoreCase) Then
            Return DaemonRefreshScope.Passes Or DaemonRefreshScope.ProviderLimits
        End If

        If name.StartsWith("provider-limits", StringComparison.OrdinalIgnoreCase) AndAlso
           name.EndsWith(".json", StringComparison.OrdinalIgnoreCase) Then
            Return DaemonRefreshScope.ProviderLimits
        End If

        If String.Equals(name, "nightly.json", StringComparison.OrdinalIgnoreCase) Then
            Return DaemonRefreshScope.Nightly
        End If

        If String.Equals(name, "daily-watch-run.json", StringComparison.OrdinalIgnoreCase) OrElse
           String.Equals(name, "daily-watch-state.json", StringComparison.OrdinalIgnoreCase) Then
            Return DaemonRefreshScope.DailyWatch
        End If

        Return DaemonRefreshScope.None
    End Function

    Public Shared Function ClassifyRunSubdirFile(fileName As String) As DaemonRefreshScope
        If String.IsNullOrWhiteSpace(fileName) Then Return DaemonRefreshScope.None
        Dim name = fileName.Trim()

        If name.StartsWith("worker-", StringComparison.OrdinalIgnoreCase) AndAlso
           name.EndsWith(".json", StringComparison.OrdinalIgnoreCase) Then
            Return DaemonRefreshScope.Workers Or DaemonRefreshScope.ProviderLimits
        End If

        If String.Equals(name, "claude-weekly.json", StringComparison.OrdinalIgnoreCase) Then
            Return DaemonRefreshScope.ProviderLimits
        End If

        Return DaemonRefreshScope.None
    End Function

    Public Shared Function ClassifyHoldsSubdirFile(fileName As String) As DaemonRefreshScope
        If String.IsNullOrWhiteSpace(fileName) Then Return DaemonRefreshScope.None
        If fileName.Trim().EndsWith(".json", StringComparison.OrdinalIgnoreCase) Then
            Return DaemonRefreshScope.ProviderLimits
        End If
        Return DaemonRefreshScope.None
    End Function

    Public Shared Function IsWatchedRepoFile(target As WatchedRepoTarget, fullPath As String) As Boolean
        If target Is Nothing OrElse String.IsNullOrWhiteSpace(fullPath) Then Return False

        Dim normalized As String
        Try
            normalized = System.IO.Path.GetFullPath(fullPath)
        Catch
            Return False
        End Try

        If PathsEqual(normalized, target.ProfilePath) OrElse
           PathsEqual(normalized, target.QueuePath) OrElse
           PathsEqual(normalized, target.LedgerPath) OrElse
           PathsEqual(normalized, target.LedgerArchivePath) Then
            Return True
        End If

        If Not String.IsNullOrWhiteSpace(target.SpecsDir) Then
            Dim prepPath = System.IO.Path.Combine(target.SpecsDir, "release-prep.json")
            If PathsEqual(normalized, prepPath) Then Return True
        End If

        If Not String.IsNullOrWhiteSpace(target.ReleasesDir) Then
            Dim parentDir = System.IO.Path.GetDirectoryName(normalized)
            If PathsEqual(parentDir, target.ReleasesDir) Then
                Dim fileName = System.IO.Path.GetFileName(normalized)
                If String.Equals(fileName, "channels.json", StringComparison.OrdinalIgnoreCase) OrElse
                   String.Equals(fileName, "builds.json", StringComparison.OrdinalIgnoreCase) OrElse
                   String.Equals(fileName, "history.jsonl", StringComparison.OrdinalIgnoreCase) Then
                    Return True
                End If
            End If
        End If

        If Not String.IsNullOrWhiteSpace(target.QueueRunsDir) Then
            Dim parentDir = System.IO.Path.GetDirectoryName(normalized)
            If PathsEqual(parentDir, target.QueueRunsDir) Then
                Dim fileName = System.IO.Path.GetFileName(normalized)
                If fileName.StartsWith("runs-", StringComparison.OrdinalIgnoreCase) AndAlso
                   fileName.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase) Then
                    Return True
                End If
            End If
        End If

        Return False
    End Function

    ' ---- lifecycle ----

    Public Sub Start(Optional performInitialRefresh As Boolean = True)
        SyncLock _lifecycleLock
            If _disposed Then Throw New ObjectDisposedException(NameOf(PortfolioWatcher))
            If _running Then Return
            _running = True
            If _debounceTimer Is Nothing Then
                _debounceTimer = New System.Threading.Timer(AddressOf OnDebounceTimerElapsed, Nothing, Timeout.Infinite, Timeout.Infinite)
            End If
        End SyncLock

        If performInitialRefresh Then
            _cache.RefreshAll(emitSummaryEvent:=False)
        End If

        SyncAllWatchers()
    End Sub

    Public Sub StopWatching()
        Dim toDispose As List(Of WatcherRegistration)
        Dim timerToDispose As System.Threading.Timer
        SyncLock _lifecycleLock
            _running = False
            toDispose = _watchers.Values.ToList()
            _watchers.Clear()
            timerToDispose = _debounceTimer
            _debounceTimer = Nothing
        End SyncLock

        If timerToDispose IsNot Nothing Then
            Try
                timerToDispose.Change(Timeout.Infinite, Timeout.Infinite)
            Catch
            End Try
            timerToDispose.Dispose()
        End If

        For Each reg In toDispose
            DisposeRegistration(reg)
        Next

        SyncLock _pendingLock
            _pendingScope = DaemonRefreshScope.None
            _pendingRepoKeys.Clear()
            _needsWatcherSync = False
            _firstPendingUtcTicks = 0L
        End SyncLock
    End Sub

    Public Sub Dispose() Implements IDisposable.Dispose
        SyncLock _lifecycleLock
            If _disposed Then Return
            _disposed = True
        End SyncLock
        StopWatching()
    End Sub

    Public Sub SyncRepoWatchers()
        SyncAllWatchers()
    End Sub

    Public Sub TriggerManualResync(
        Optional scope As DaemonRefreshScope = DaemonRefreshScope.All,
        Optional repoKeys As IEnumerable(Of String) = Nothing)

        ScheduleRefresh(scope, repoKeys, syncWatchers:=((scope And (DaemonRefreshScope.Registry Or DaemonRefreshScope.AllRepos)) <> 0))
    End Sub

    Public Sub FlushPendingNow()
        FlushPendingInternal()
    End Sub

    ' ---- watcher synchronization ----

    Private Sub SyncAllWatchers()
        Dim desired As New Dictionary(Of String, WatcherRegistration)(StringComparer.OrdinalIgnoreCase)

        Dim root = _cache.PortfolioRoot
        AddDesiredWatcher(desired, root, "root", "")
        AddDesiredWatcher(desired, System.IO.Path.Combine(root, "run"), "run", "")
        AddDesiredWatcher(desired, System.IO.Path.Combine(root, "holds"), "holds", "")

        Dim queuePath = _cache.GetPortfolioQueuePath()
        If Not String.IsNullOrWhiteSpace(queuePath) Then
            Dim queueDir = System.IO.Path.GetDirectoryName(queuePath)
            If Not String.IsNullOrWhiteSpace(queueDir) AndAlso Not PathsEqual(queueDir, root) Then
                AddDesiredWatcher(desired, queueDir, "external-queue", "")
            End If
        End If

        Dim targets = _cache.GetWatchedRepoTargets()
        For Each target In targets
            If String.IsNullOrWhiteSpace(target.RepoKey) Then Continue For
            AddRepoDirWatcher(desired, target.RepoPath, target.RepoKey)
            AddRepoDirWatcher(desired, System.IO.Path.GetDirectoryName(target.ProfilePath), target.RepoKey)
            AddRepoDirWatcher(desired, System.IO.Path.GetDirectoryName(target.QueuePath), target.RepoKey)
            AddRepoDirWatcher(desired, target.SpecsDir, target.RepoKey)
            AddRepoDirWatcher(desired, System.IO.Path.GetDirectoryName(target.LedgerPath), target.RepoKey)
            AddRepoDirWatcher(desired, System.IO.Path.GetDirectoryName(target.LedgerArchivePath), target.RepoKey)
            AddRepoDirWatcher(desired, target.ReleasesDir, target.RepoKey)
            AddRepoDirWatcher(desired, target.QueueRunsDir, target.RepoKey)
        Next

        Dim stale As New List(Of WatcherRegistration)()
        Dim toCreate As New List(Of WatcherRegistration)()

        SyncLock _lifecycleLock
            If Not _running OrElse _disposed Then Return

            For Each existingKey In _watchers.Keys.ToList()
                If Not desired.ContainsKey(existingKey) Then
                    stale.Add(_watchers(existingKey))
                    _watchers.Remove(existingKey)
                End If
            Next

            For Each kv In desired
                If Not _watchers.ContainsKey(kv.Key) Then
                    toCreate.Add(kv.Value)
                End If
            Next
        End SyncLock

        For Each reg In stale
            DisposeRegistration(reg)
        Next

        For Each reg In toCreate
            Dim created As FileSystemWatcher = Nothing
            Try
                created = New FileSystemWatcher(reg.DirectoryPath) With {
                    .Filter = "*",
                    .IncludeSubdirectories = False,
                    .InternalBufferSize = WatcherInternalBufferBytes,
                    .NotifyFilter = NotifyFilters.FileName Or NotifyFilters.DirectoryName Or NotifyFilters.LastWrite Or NotifyFilters.Size Or NotifyFilters.CreationTime
                }
                AddHandler created.Changed, AddressOf OnWatcherFileChanged
                AddHandler created.Created, AddressOf OnWatcherFileChanged
                AddHandler created.Deleted, AddressOf OnWatcherFileChanged
                AddHandler created.Renamed, AddressOf OnWatcherFileRenamed
                AddHandler created.Error, AddressOf OnWatcherError
                created.EnableRaisingEvents = True
                reg.Watcher = created

                Dim mapKey = BuildWatcherKey(reg.Kind, reg.RepoKey, reg.DirectoryPath)
                Dim keep = False
                SyncLock _lifecycleLock
                    If _running AndAlso Not _disposed AndAlso Not _watchers.ContainsKey(mapKey) Then
                        _watchers(mapKey) = reg
                        keep = True
                    End If
                End SyncLock
                If Not keep Then DisposeRegistration(reg)
            Catch ex As Exception
                If created IsNot Nothing Then
                    RemoveWatcherHandlers(created)
                    created.Dispose()
                End If
                RaiseEvent WatcherError(Me, reg.RepoKey, ex)
            End Try
        Next
    End Sub

    Private Shared Sub AddDesiredWatcher(
        desired As Dictionary(Of String, WatcherRegistration),
        dirPath As String,
        kind As String,
        repoKey As String)

        If String.IsNullOrWhiteSpace(dirPath) Then Return
        Dim fullDir As String
        Try
            fullDir = System.IO.Path.GetFullPath(dirPath)
            If Not Directory.Exists(fullDir) Then Return
        Catch
            Return
        End Try

        Dim mapKey = BuildWatcherKey(kind, repoKey, fullDir)
        If Not desired.ContainsKey(mapKey) Then
            desired(mapKey) = New WatcherRegistration With {
                .DirectoryPath = fullDir,
                .Kind = kind,
                .RepoKey = repoKey
            }
        End If
    End Sub

    Private Shared Sub AddRepoDirWatcher(
        desired As Dictionary(Of String, WatcherRegistration),
        dirPath As String,
        repoKey As String)

        AddDesiredWatcher(desired, dirPath, "repo", repoKey)
    End Sub

    Private Shared Function BuildWatcherKey(kind As String, repoKey As String, dirPath As String) As String
        Return String.Concat(kind, "|", repoKey, "|", dirPath)
    End Function

    ' ---- FileSystemWatcher event handlers ----

    Private Sub OnWatcherFileChanged(sender As Object, e As FileSystemEventArgs)
        Try
            HandlePathEvent(sender, e.FullPath)
        Catch ex As Exception
            RaiseEvent WatcherError(Me, "", ex)
        End Try
    End Sub

    Private Sub OnWatcherFileRenamed(sender As Object, e As RenamedEventArgs)
        Try
            HandlePathEvent(sender, e.FullPath)
            If Not String.IsNullOrWhiteSpace(e.OldFullPath) Then
                HandlePathEvent(sender, e.OldFullPath)
            End If
        Catch ex As Exception
            RaiseEvent WatcherError(Me, "", ex)
        End Try
    End Sub

    Private Sub OnWatcherError(sender As Object, e As ErrorEventArgs)
        Interlocked.Increment(_overflowCount)
        Dim watcher = TryCast(sender, FileSystemWatcher)
        Dim repoKey = FindRepoKeyForWatcher(watcher)
        Dim ex = If(e IsNot Nothing AndAlso e.GetException() IsNot Nothing,
            e.GetException(),
            New IOException("FileSystemWatcher reported an overflow or error."))
        RaiseEvent WatcherError(Me, repoKey, ex)

        If Not String.IsNullOrWhiteSpace(repoKey) Then
            ScheduleRefresh(DaemonRefreshScope.None, New String() {repoKey}, syncWatchers:=True)
        Else
            ScheduleRefresh(DaemonRefreshScope.All, Nothing, syncWatchers:=True)
        End If
    End Sub

    Private Sub HandlePathEvent(sender As Object, fullPath As String)
        If String.IsNullOrWhiteSpace(fullPath) Then Return

        Dim root = _cache.PortfolioRoot
        Dim fileName = System.IO.Path.GetFileName(fullPath)
        Dim parentDir = System.IO.Path.GetDirectoryName(fullPath)
        Dim queuePath = _cache.GetPortfolioQueuePath()
        Dim queueFileName = If(String.IsNullOrWhiteSpace(queuePath), "PORTFOLIO_QUEUE.md", System.IO.Path.GetFileName(queuePath))

        If PathsEqual(parentDir, root) Then
            If String.Equals(fileName, "run", StringComparison.OrdinalIgnoreCase) OrElse
               String.Equals(fileName, "holds", StringComparison.OrdinalIgnoreCase) Then
                Dim subScope = If(String.Equals(fileName, "run", StringComparison.OrdinalIgnoreCase),
                    DaemonRefreshScope.Workers Or DaemonRefreshScope.ProviderLimits,
                    DaemonRefreshScope.ProviderLimits)
                ScheduleRefresh(subScope, Nothing, syncWatchers:=True)
                Return
            End If

            Dim scope = ClassifyPortfolioRootFile(fileName, queueFileName)
            If scope <> DaemonRefreshScope.None Then
                Dim needsSync = (scope And DaemonRefreshScope.Registry) <> 0
                ScheduleRefresh(scope, Nothing, syncWatchers:=needsSync)
            End If
            Return
        End If

        If PathsEqual(parentDir, System.IO.Path.Combine(root, "run")) Then
            Dim scope = ClassifyRunSubdirFile(fileName)
            If scope <> DaemonRefreshScope.None Then ScheduleRefresh(scope, Nothing, syncWatchers:=False)
            Return
        End If

        If PathsEqual(parentDir, System.IO.Path.Combine(root, "holds")) Then
            Dim scope = ClassifyHoldsSubdirFile(fileName)
            If scope <> DaemonRefreshScope.None Then ScheduleRefresh(scope, Nothing, syncWatchers:=False)
            Return
        End If

        If Not String.IsNullOrWhiteSpace(queuePath) AndAlso PathsEqual(fullPath, queuePath) Then
            ScheduleRefresh(DaemonRefreshScope.Queue, Nothing, syncWatchers:=False)
            Return
        End If

        Dim watcher = TryCast(sender, FileSystemWatcher)
        Dim repoTargets = _cache.GetWatchedRepoTargets()
        Dim matchedRepos As New List(Of String)()
        Dim profileChanged = False
        For Each target In repoTargets
            If IsWatchedRepoFile(target, fullPath) Then
                matchedRepos.Add(target.RepoKey)
                If PathsEqual(fullPath, target.ProfilePath) Then profileChanged = True
            End If
        Next

        If matchedRepos.Count > 0 Then
            ScheduleRefresh(DaemonRefreshScope.None, matchedRepos, syncWatchers:=profileChanged)
        Else
            Dim repoKey = FindRepoKeyForWatcher(watcher)
            If Not String.IsNullOrWhiteSpace(repoKey) Then
                Dim matchingTarget = repoTargets.FirstOrDefault(Function(t) String.Equals(t.RepoKey, repoKey, StringComparison.Ordinal))
                If matchingTarget IsNot Nothing AndAlso PathsEqual(fullPath, matchingTarget.RepoPath) Then
                    ScheduleRefresh(DaemonRefreshScope.None, New String() {repoKey}, syncWatchers:=True)
                End If
            End If
        End If
    End Sub

    ' ---- debounced flush ----

    Private Sub ScheduleRefresh(
        scope As DaemonRefreshScope,
        repoKeys As IEnumerable(Of String),
        syncWatchers As Boolean)

        Dim dueMs As Integer = -1
        SyncLock _pendingLock
            If _disposed Then Return
            _pendingScope = _pendingScope Or scope
            If repoKeys IsNot Nothing Then
                For Each key In repoKeys
                    If Not String.IsNullOrWhiteSpace(key) Then _pendingRepoKeys.Add(key.Trim())
                Next
            End If
            If syncWatchers Then _needsWatcherSync = True

            Dim nowTicks = DateTime.UtcNow.Ticks
            If _firstPendingUtcTicks = 0L Then
                _firstPendingUtcTicks = nowTicks
                dueMs = _debounceMs
            Else
                Dim elapsedMs = CInt((nowTicks - _firstPendingUtcTicks) \ TimeSpan.TicksPerMillisecond)
                Dim remainingCapMs = _maxDebounceDelayMs - elapsedMs
                If remainingCapMs <= 0 Then
                    dueMs = 0
                Else
                    dueMs = Math.Min(_debounceMs, remainingCapMs)
                End If
            End If
        End SyncLock

        If dueMs >= 0 Then
            SyncLock _lifecycleLock
                If _running AndAlso Not _disposed AndAlso _debounceTimer IsNot Nothing Then
                    Try
                        _debounceTimer.Change(dueMs, Timeout.Infinite)
                    Catch
                    End Try
                End If
            End SyncLock
        End If
    End Sub

    Private Sub OnDebounceTimerElapsed(state As Object)
        FlushPendingInternal()
    End Sub

    Private Sub FlushPendingInternal()
        Dim scope As DaemonRefreshScope
        Dim repoKeys As String()
        Dim syncWatchers As Boolean

        SyncLock _pendingLock
            If _disposed OrElse _flushing Then Return
            If _pendingScope = DaemonRefreshScope.None AndAlso _pendingRepoKeys.Count = 0 AndAlso Not _needsWatcherSync Then
                _firstPendingUtcTicks = 0L
                Return
            End If
            _flushing = True
            scope = _pendingScope
            repoKeys = _pendingRepoKeys.ToArray()
            syncWatchers = _needsWatcherSync
            _pendingScope = DaemonRefreshScope.None
            _pendingRepoKeys.Clear()
            _needsWatcherSync = False
            _firstPendingUtcTicks = 0L
        End SyncLock

        Try
            If scope <> DaemonRefreshScope.None OrElse repoKeys.Length > 0 Then
                _cache.RefreshScope(scope, repoKeys, force:=False)
            End If
            If syncWatchers Then
                SyncAllWatchers()
            End If
        Catch ex As Exception
            RaiseEvent WatcherError(Me, "", ex)
        Finally
            Dim reschedule = False
            SyncLock _pendingLock
                _flushing = False
                reschedule = Not _disposed AndAlso (_pendingScope <> DaemonRefreshScope.None OrElse _pendingRepoKeys.Count > 0 OrElse _needsWatcherSync)
            End SyncLock
            If reschedule Then
                SyncLock _lifecycleLock
                    If _running AndAlso Not _disposed AndAlso _debounceTimer IsNot Nothing Then
                        Try
                            _debounceTimer.Change(_debounceMs, Timeout.Infinite)
                        Catch
                        End Try
                    End If
                End SyncLock
            End If
        End Try
    End Sub

    Private Function FindRepoKeyForWatcher(watcher As FileSystemWatcher) As String
        If watcher Is Nothing Then Return ""
        SyncLock _lifecycleLock
            For Each reg In _watchers.Values
                If Object.ReferenceEquals(reg.Watcher, watcher) Then Return reg.RepoKey
            Next
        End SyncLock
        Return ""
    End Function

    Private Sub DisposeRegistration(reg As WatcherRegistration)
        If reg Is Nothing OrElse reg.Watcher Is Nothing Then Return
        Try
            reg.Watcher.EnableRaisingEvents = False
        Catch
        End Try
        RemoveWatcherHandlers(reg.Watcher)
        Try
            reg.Watcher.Dispose()
        Catch
        End Try
        reg.Watcher = Nothing
    End Sub

    Private Sub RemoveWatcherHandlers(watcher As FileSystemWatcher)
        RemoveHandler watcher.Changed, AddressOf OnWatcherFileChanged
        RemoveHandler watcher.Created, AddressOf OnWatcherFileChanged
        RemoveHandler watcher.Deleted, AddressOf OnWatcherFileChanged
        RemoveHandler watcher.Renamed, AddressOf OnWatcherFileRenamed
        RemoveHandler watcher.Error, AddressOf OnWatcherError
    End Sub

    Private Shared Function PathsEqual(left As String, right As String) As Boolean
        If String.IsNullOrWhiteSpace(left) OrElse String.IsNullOrWhiteSpace(right) Then Return False
        Try
            Dim a = System.IO.Path.GetFullPath(left).TrimEnd(System.IO.Path.DirectorySeparatorChar, System.IO.Path.AltDirectorySeparatorChar)
            Dim b = System.IO.Path.GetFullPath(right).TrimEnd(System.IO.Path.DirectorySeparatorChar, System.IO.Path.AltDirectorySeparatorChar)
            Return String.Equals(a, b, StringComparison.OrdinalIgnoreCase)
        Catch
            Return False
        End Try
    End Function
End Class
