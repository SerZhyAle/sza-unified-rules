Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Linq
Imports System.Text.Json.Serialization
Imports System.Text.RegularExpressions

Public NotInheritable Class DaemonDeltaKinds
    Public Const SnapshotRefreshed As String = "snapshot.refreshed"
    Public Const RegistryUpdated As String = "registry.delta"
    Public Const QueueUpdated As String = "queue.delta"
    Public Const StopUpdated As String = "stop.delta"
    Public Const WorkersUpdated As String = "workers.delta"
    Public Const PassesUpdated As String = "passes.delta"
    Public Const ProviderLimitsUpdated As String = "provider-limits.delta"
    Public Const NightlyUpdated As String = "nightly.delta"
    Public Const DailyWatchUpdated As String = "daily-watch.delta"
    Public Const RepoUpdated As String = "repo.delta"
    Public Const RepoHealthUpdated As String = "repo.health"
    Public Const OnDemandProbeUpdated As String = "probe.delta"

    Private Sub New()
    End Sub
End Class

<Flags>
Public Enum DaemonRefreshScope
    None = 0
    Registry = 1
    Queue = 2
    StopState = 4
    Workers = 8
    Passes = 16
    ProviderLimits = 32
    Nightly = 64
    DailyWatch = 128
    AllRepos = 256
    All = Registry Or Queue Or StopState Or Workers Or Passes Or ProviderLimits Or Nightly Or DailyWatch Or AllRepos
End Enum

Public Enum RepoHealthState
    Healthy = 0
    Degraded = 1
End Enum

Public NotInheritable Class RepoHealthEntry
    <JsonPropertyName("repoKey")>
    Public Property RepoKey As String = ""

    <JsonPropertyName("state")>
    Public Property State As String = "Healthy"

    <JsonPropertyName("isDegraded")>
    Public Property IsDegraded As Boolean = False

    <JsonPropertyName("reason")>
    Public Property Reason As String = ""

    <JsonPropertyName("timestampUtc")>
    Public Property TimestampUtc As String = ""

    <JsonPropertyName("sourcePath")>
    Public Property SourcePath As String = ""

    Public Function Clone() As RepoHealthEntry
        Return New RepoHealthEntry With {
            .RepoKey = RepoKey,
            .State = State,
            .IsDegraded = IsDegraded,
            .Reason = Reason,
            .TimestampUtc = TimestampUtc,
            .SourcePath = SourcePath
        }
    End Function
End Class

Public NotInheritable Class RepoLedgerSummary
    Public Property Present As Boolean = False
    Public Property Stamp As String = ""
    Public Property TotalTickets As Integer = 0
    Public Property StatusCounts As New Dictionary(Of String, Integer)(StringComparer.Ordinal)
    Public Property CorruptLineCount As Integer = 0
    Public Property LatestUpdated As String = ""

    Public Function Clone() As RepoLedgerSummary
        Return New RepoLedgerSummary With {
            .Present = Present,
            .Stamp = Stamp,
            .TotalTickets = TotalTickets,
            .StatusCounts = New Dictionary(Of String, Integer)(StatusCounts, StringComparer.Ordinal),
            .CorruptLineCount = CorruptLineCount,
            .LatestUpdated = LatestUpdated
        }
    End Function
End Class

Public NotInheritable Class RepoReleaseSummary
    Public Property HasLedger As Boolean = False
    Public Property Stamp As String = ""
    Public Property ChannelCount As Integer = 0
    Public Property BuildCount As Integer = 0
    Public Property LastBuildVersion As String = ""
    Public Property LastBuildKind As String = ""
    Public Property LastBuildAt As String = ""

    Public Function Clone() As RepoReleaseSummary
        Return New RepoReleaseSummary With {
            .HasLedger = HasLedger,
            .Stamp = Stamp,
            .ChannelCount = ChannelCount,
            .BuildCount = BuildCount,
            .LastBuildVersion = LastBuildVersion,
            .LastBuildKind = LastBuildKind,
            .LastBuildAt = LastBuildAt
        }
    End Function
End Class

Public NotInheritable Class RepoLiveSummary
    Public Property Repo As New RepoInfo()
    Public Property ProfileStamp As String = ""
    Public Property QueuePath As String = ""
    Public Property QueueStamp As String = ""
    Public Property LedgerPath As String = ""
    Public Property LedgerArchivePath As String = ""
    Public Property ReleasesDir As String = ""
    Public Property SpecsDir As String = ""
    Public Property QueueRunsDir As String = ""
    Public Property Ledger As New RepoLedgerSummary()
    Public Property Releases As New RepoReleaseSummary()
    Public Property Health As New RepoHealthEntry()

    Public Function Clone() As RepoLiveSummary
        Dim repoCopy As New RepoInfo With {
            .Key = Repo.Key,
            .Path = Repo.Path,
            .Enabled = Repo.Enabled,
            .Role = Repo.Role,
            .PermissionMode = Repo.PermissionMode,
            .MaxWorkers = Repo.MaxWorkers,
            .Concurrent = Repo.Concurrent,
            .Rank = Repo.Rank,
            .Index = Repo.Index,
            .RegistryHold = Repo.RegistryHold,
            .QueueHold = Repo.QueueHold,
            .CurrentRelease = Repo.CurrentRelease,
            .ReleasePrepOpen = Repo.ReleasePrepOpen,
            .ReleasePrepPhase = Repo.ReleasePrepPhase,
            .ReleasePrepWarning = Repo.ReleasePrepWarning,
            .QueuedRows = Repo.QueuedRows,
            .RunnableRows = Repo.RunnableRows,
            .IdleRows = Repo.IdleRows,
            .IdleIds = New HashSet(Of String)(Repo.IdleIds, StringComparer.OrdinalIgnoreCase)
        }
        Return New RepoLiveSummary With {
            .Repo = repoCopy,
            .ProfileStamp = ProfileStamp,
            .QueuePath = QueuePath,
            .QueueStamp = QueueStamp,
            .LedgerPath = LedgerPath,
            .LedgerArchivePath = LedgerArchivePath,
            .ReleasesDir = ReleasesDir,
            .SpecsDir = SpecsDir,
            .QueueRunsDir = QueueRunsDir,
            .Ledger = If(Ledger, New RepoLedgerSummary()).Clone(),
            .Releases = If(Releases, New RepoReleaseSummary()).Clone(),
            .Health = If(Health, New RepoHealthEntry()).Clone()
        }
    End Function
End Class

Public NotInheritable Class WatchedRepoTarget
    Public Property RepoKey As String = ""
    Public Property RepoPath As String = ""
    Public Property ProfilePath As String = ""
    Public Property QueuePath As String = ""
    Public Property SpecsDir As String = ""
    Public Property LedgerPath As String = ""
    Public Property LedgerArchivePath As String = ""
    Public Property ReleasesDir As String = ""
    Public Property QueueRunsDir As String = ""
End Class

Public NotInheritable Class NightlyStateSummary
    Public Property Present As Boolean = False
    Public Property Stamp As String = ""
    Public Property WatchedCount As Integer = 0
    Public Property RowCount As Integer = 0
    Public Property NotGreenCount As Integer = 0
    Public Property ErrorReason As String = ""
    Public Property UpdatedUtc As String = ""

    Public Function Clone() As NightlyStateSummary
        Return New NightlyStateSummary With {
            .Present = Present,
            .Stamp = Stamp,
            .WatchedCount = WatchedCount,
            .RowCount = RowCount,
            .NotGreenCount = NotGreenCount,
            .ErrorReason = ErrorReason,
            .UpdatedUtc = UpdatedUtc
        }
    End Function
End Class

Public NotInheritable Class DailyWatchSummary
    Public Property Present As Boolean = False
    Public Property Stamp As String = ""
    Public Property Status As String = ""
    Public Property FinishedAt As String = ""
    Public Property ReportPath As String = ""
    Public Property FindingsCount As Integer = 0
    Public Property ErrorReason As String = ""
    Public Property UpdatedUtc As String = ""

    Public Function Clone() As DailyWatchSummary
        Return New DailyWatchSummary With {
            .Present = Present,
            .Stamp = Stamp,
            .Status = Status,
            .FinishedAt = FinishedAt,
            .ReportPath = ReportPath,
            .FindingsCount = FindingsCount,
            .ErrorReason = ErrorReason,
            .UpdatedUtc = UpdatedUtc
        }
    End Function
End Class

Public NotInheritable Class DaemonStateSnapshot
    Public Property Seq As Long = 0
    Public Property PortfolioRoot As String = ""
    Public Property CapturedUtc As String = ""
    Public Property QueueOrder As String = "rank"
    Public Property Repos As New List(Of RepoInfo)()
    Public Property RepoSummaries As New Dictionary(Of String, RepoLiveSummary)(StringComparer.Ordinal)
    Public Property RepoHealth As New Dictionary(Of String, RepoHealthEntry)(StringComparer.Ordinal)
    Public Property Queue As New QueueSnapshot()
    Public Property QueueTop As CandidateInfo = Nothing
    Public Property StopInfo As New StopInfo()
    Public Property Workers As New List(Of WorkerInfo)()
    Public Property RecentPasses As New List(Of PassInfo)()
    Public Property ProviderLimits As New ProviderLimitsSnapshot()
    Public Property ProviderLimitsFiles As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
    Public Property Nightly As New NightlyStateSummary()
    Public Property DailyWatch As New DailyWatchSummary()
    Public Property Inbox As InboxSnapshot = Nothing
    Public Property Walk As WalkSnapshot = Nothing
    Public Property Releases As ReleasesSnapshot = Nothing
End Class

''' <summary>
''' Single in-memory live portfolio state cache backed strictly by non-locking shared reads
''' (FileShare.ReadWrite Or FileShare.Delete) over portfolio root files and registered repositories.
''' Reuses PortfolioState DTOs without any hidden private database or automatic external probes.
''' </summary>
Public NotInheritable Class DaemonStateCache
    Private NotInheritable Class RegistryEntry
        Public Property Key As String = ""
        Public Property RepoPath As String = ""
        Public Property Enabled As Boolean = False
        Public Property Role As String = "product"
        Public Property PermissionMode As String = ""
        Public Property MaxWorkers As Integer = 1
        Public Property Concurrent As Boolean = False
        Public Property RegistryHold As Boolean = False
        Public Property Rank As Long = 100
        Public Property Index As Integer = 0
    End Class

    Private NotInheritable Class AgentEntry
        Public Property Name As String = ""
        Public Property CostTier As String = ""
        Public Property MaxParallel As Integer = 1
        Public Property LimitPollMinutes As Integer = 30
        Public Property WeeklyReservePercent As Integer = 0
        Public Property NoOpus As Boolean = False
        Public Property Ceiling As Integer = 100
    End Class

    Private NotInheritable Class RegistryData
        Public Property Stamp As String = ""
        Public Property PortfolioQueueOverride As String = ""
        Public Property DefaultPermissionMode As String = ""
        Public Property QueueOrder As String = "rank"
        Public Property Repos As New List(Of RegistryEntry)()
        Public Property AgentOrder As New List(Of String)()
        Public Property AgentPollMinutes As New Dictionary(Of String, Integer)(StringComparer.Ordinal)
        Public Property Agents As New List(Of AgentEntry)()
        Public Property ErrorReason As String = ""
    End Class

    Private NotInheritable Class RepoProfileData
        Public Property Stamp As String = ""
        Public Property ProfilePath As String = ""
        Public Property ReleaseQueue As String = "PLAN/RELEASE_QUEUE.md"
        Public Property Journal As String = "PLAN/spec-catalog.jsonl"
        Public Property JournalArchive As String = "PLAN/spec-catalog-archive.jsonl"
        Public Property SpecsDir As String = "PLAN"
        Public Property SpecArchiveDir As String = "PLAN/archive"
        Public Property ReleasesDir As String = "docs/releases"
        Public Property QueueRunsDir As String = "temp/spec-queue"
        Public Property IdleThreshold As Integer = 2
        Public Property IdleOutcomes As String() = Nothing
        Public Property ErrorReason As String = ""
    End Class

    Private NotInheritable Class IdleRunRecord
        Public Property At As DateTime
        Public Property Moved As Boolean
        Public Property Outcome As String = ""
        Public Property StatusBefore As String = ""
        Public Property StatusAfter As String = ""
    End Class

    Private NotInheritable Class IdleSeriesCacheEntry
        Public Property Signature As String = ""
        Public Property Held As New Dictionary(Of String, DateTime)(StringComparer.OrdinalIgnoreCase)
    End Class

    Private NotInheritable Class LedgerCacheEntry
        Public Property Stamp As String = ""
        Public Property Summary As RepoLedgerSummary
        Public Property SpecFiles As Dictionary(Of String, String)
        Public Property ErrorReason As String = ""
    End Class

    Private NotInheritable Class CurrentReleaseCacheEntry
        Public Property Stamp As String = ""
        Public Property Value As String = ""
        Public Property ErrorReason As String = ""
    End Class

    Private NotInheritable Class ReleasePrepCacheEntry
        Public Property Stamp As String = ""
        Public Property Open As Boolean = False
        Public Property Phase As String = ""
        Public Property Warning As String = ""
    End Class

    Private NotInheritable Class RepoReleasesCacheEntry
        Public Property Stamp As String = ""
        Public Property Summary As RepoReleaseSummary
        Public Property ErrorReason As String = ""
    End Class

    Private NotInheritable Class Agent24hStatsCacheEntry
        Public Property Stamp As String = ""
        Public Property MinuteBucket As Long = -1L
        Public Property ByAgent As Dictionary(Of String, (Passes As Integer, LimitHits As Integer, CostUsd As Double))
    End Class

    Private Shared ReadOnly TargetStopPattern As New Regex("^STOP-(worker|repo|agent)__(.+)$", RegexOptions.CultureInvariant)
    Private Shared ReadOnly TicketStopPattern As New Regex("^STOP-ticket__(.+?)__(.+)$", RegexOptions.CultureInvariant)
    Private Shared ReadOnly ValidStopLevels As New HashSet(Of String)({"drain", "pass", "halt", "kill"}, StringComparer.Ordinal)
    Private Shared ReadOnly RowPattern As New Regex("^(?<repo>[a-z][a-z0-9-]*)(?::(?<id>\*|[^\s:#_]+)(?:_[^\s#]*)?)?$", RegexOptions.CultureInvariant)
    Private Shared ReadOnly HeaderPattern As New Regex("^ticket\s+changed\s+status$", RegexOptions.CultureInvariant)
    Private Shared ReadOnly StatusPattern As New Regex("^(?:(?:\d{4}|\d{2})-\d{2}-\d{2}(?:\s+\d{2}:\d{2})?\s+)?(?<status>In Progress|[A-Za-z]+)", RegexOptions.CultureInvariant)
    Private Shared ReadOnly ReleaseMarkerPattern As New Regex("^\s*current-(?:next-)?release:\s*(\d+)\s*$", RegexOptions.CultureInvariant)
    Private Shared ReadOnly ReleasePrepPhases As New HashSet(Of String)(StringComparer.Ordinal) From {"runs", "fixes", "window-freeze", "docs", "gate"}
    Private Shared ReadOnly WorkerFilePattern As New Regex("^worker-(\d+)\.json$", RegexOptions.CultureInvariant)
    Private Shared ReadOnly KnownProviderNames As String() = {"codex", "claude", "claude-api", "gemini-claude", "gemini", "zai", "mistral", "muse", "gemini-plan"}

    Private Shared ReadOnly IdleDefaultOutcomes As String() = {"ok", "timeout", "ceiling-hit", "claim-lost", "no-progress", "no-progress-or-claim-lost"}
    Private Shared ReadOnly IdleUnmovedSpellings As String() = {"no-progress", "no-progress-or-claim-lost"}
    Private Shared ReadOnly IdleCeilingKin As String() = {"timeout", "ceiling-hit"}
    Private Shared ReadOnly IdleNeutralOutcomes As String() = {"limit-hit", "claim-lost-before-launch", "launch-failed", "idle-stall", "self-yield", "drift-requeue", "device-wait", "cross-audit-pass", "cross-audit-bounce"}
    Private Shared ReadOnly IdleParkedStatuses As String() = {"BlockQuestions", "BlockExternal", "BlockByOtherTask"}
    Private Const IdleLiftGraceSeconds As Double = 60.0

    Private ReadOnly _syncRoot As New Object()
    Private ReadOnly _portfolioRoot As String
    Private ReadOnly _ringBuffer As EventRingBuffer
    Private ReadOnly _recentPassLimit As Integer

    Private _registry As New RegistryData()
    Private _queue As New QueueSnapshot()
    Private _stopInfo As New StopInfo()
    Private _workers As New List(Of WorkerInfo)()
    Private _recentPasses As New List(Of PassInfo)()
    Private _providerLimits As New ProviderLimitsSnapshot()
    Private _providerLimitsFiles As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
    Private _nightly As New NightlyStateSummary()
    Private _dailyWatch As New DailyWatchSummary()
    Private _inbox As InboxSnapshot = Nothing
    Private _walk As WalkSnapshot = Nothing
    Private _releases As ReleasesSnapshot = Nothing

    Private ReadOnly _repoSummaries As New Dictionary(Of String, RepoLiveSummary)(StringComparer.Ordinal)
    Private ReadOnly _repoHealth As New Dictionary(Of String, RepoHealthEntry)(StringComparer.Ordinal)
    Private ReadOnly _watchedTargets As New Dictionary(Of String, WatchedRepoTarget)(StringComparer.Ordinal)
    Private ReadOnly _idleCache As New Dictionary(Of String, IdleSeriesCacheEntry)(StringComparer.OrdinalIgnoreCase)
    Private ReadOnly _profileCache As New Dictionary(Of String, RepoProfileData)(StringComparer.OrdinalIgnoreCase)
    Private ReadOnly _currentReleaseCache As New Dictionary(Of String, CurrentReleaseCacheEntry)(StringComparer.OrdinalIgnoreCase)
    Private ReadOnly _releasePrepCache As New Dictionary(Of String, ReleasePrepCacheEntry)(StringComparer.OrdinalIgnoreCase)
    Private ReadOnly _ledgerCache As New Dictionary(Of String, LedgerCacheEntry)(StringComparer.OrdinalIgnoreCase)
    Private ReadOnly _repoReleasesCache As New Dictionary(Of String, RepoReleasesCacheEntry)(StringComparer.OrdinalIgnoreCase)
    Private _agent24hStatsCache As Agent24hStatsCacheEntry = Nothing

    Private _lastRegistrySig As String = ""
    Private _lastQueueSig As String = ""
    Private _lastStopSig As String = ""
    Private _lastWorkersSig As String = ""
    Private _lastLiveWorkersByAgentSig As String = ""
    Private _lastPassesSig As String = ""
    Private _lastProviderLimitsSig As String = ""
    Private _lastNightlySig As String = ""
    Private _lastDailyWatchSig As String = ""
    Private ReadOnly _lastRepoSigs As New Dictionary(Of String, String)(StringComparer.Ordinal)
    Private ReadOnly _lastRepoHealthSigs As New Dictionary(Of String, String)(StringComparer.Ordinal)

    Public Event DeltaEmitted(sender As Object, evt As DaemonEvent)

    Public Sub New(
        portfolioRoot As String,
        ringBuffer As EventRingBuffer,
        Optional recentPassLimit As Integer = 30)

        If ringBuffer Is Nothing Then
            Throw New ArgumentNullException(NameOf(ringBuffer))
        End If
        Dim resolvedRoot = If(String.IsNullOrWhiteSpace(portfolioRoot), PortfolioState.PortfolioRoot, portfolioRoot.Trim())
        _portfolioRoot = System.IO.Path.GetFullPath(resolvedRoot)
        _ringBuffer = ringBuffer
        _recentPassLimit = Math.Max(1, recentPassLimit)
    End Sub

    Public ReadOnly Property PortfolioRoot As String
        Get
            Return _portfolioRoot
        End Get
    End Property

    Public ReadOnly Property RingBuffer As EventRingBuffer
        Get
            Return _ringBuffer
        End Get
    End Property

    Public ReadOnly Property LastSeq As Long
        Get
            Return _ringBuffer.LatestSeq
        End Get
    End Property

    ' ---- non-locking shared reads ----

    Public Shared Function OpenSharedRead(filePath As String) As FileStream
        Return New FileStream(
            filePath,
            FileMode.Open,
            FileAccess.Read,
            FileShare.ReadWrite Or FileShare.Delete)
    End Function

    Public Shared Function ReadAllTextShared(filePath As String) As String
        Using fs = OpenSharedRead(filePath), sr As New StreamReader(fs, Encoding.UTF8, True)
            Return sr.ReadToEnd()
        End Using
    End Function

    Public Shared Function ReadTailLinesShared(filePath As String, maxBytes As Integer) As String()
        Using fs = OpenSharedRead(filePath)
            Dim safeMax = Math.Max(1, maxBytes)
            Dim startOffset = Math.Max(0L, fs.Length - CLng(safeMax))
            fs.Seek(startOffset, SeekOrigin.Begin)
            Using sr As New StreamReader(fs, Encoding.UTF8, startOffset = 0L)
                Dim lines = sr.ReadToEnd().Split({vbCrLf, vbLf}, StringSplitOptions.None)
                If startOffset > 0L AndAlso lines.Length > 0 Then
                    Return lines.Skip(1).ToArray()
                End If
                Return lines
            End Using
        End Using
    End Function

    Public Shared Function ReadJsonShared(filePath As String) As JsonDocument
        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then Return Nothing
        Dim text = ReadAllTextShared(filePath)
        Return JsonDocument.Parse(text)
    End Function

    ' ---- public paths & queries ----

    Public Function GetPortfolioQueuePath() As String
        Dim overridePath As String
        SyncLock _syncRoot
            overridePath = _registry.PortfolioQueueOverride
        End SyncLock
        Return ResolvePortfolioQueuePath(overridePath)
    End Function

    Public Function GetWatchedRepoTargets() As IReadOnlyList(Of WatchedRepoTarget)
        SyncLock _syncRoot
            Return _watchedTargets.Values.Select(Function(t) New WatchedRepoTarget With {
                .RepoKey = t.RepoKey,
                .RepoPath = t.RepoPath,
                .ProfilePath = t.ProfilePath,
                .QueuePath = t.QueuePath,
                .SpecsDir = t.SpecsDir,
                .LedgerPath = t.LedgerPath,
                .LedgerArchivePath = t.LedgerArchivePath,
                .ReleasesDir = t.ReleasesDir,
                .QueueRunsDir = t.QueueRunsDir
            }).ToList()
        End SyncLock
    End Function

    Public Function GetRepoHealth(repoKey As String) As RepoHealthEntry
        If String.IsNullOrWhiteSpace(repoKey) Then Return Nothing
        SyncLock _syncRoot
            Dim hit As RepoHealthEntry = Nothing
            If _repoHealth.TryGetValue(repoKey, hit) Then Return hit.Clone()
            Return Nothing
        End SyncLock
    End Function

    Public Function GetSnapshot() As DaemonStateSnapshot
        SyncLock _syncRoot
            Dim reposList As New List(Of RepoInfo)()
            Dim summariesCopy As New Dictionary(Of String, RepoLiveSummary)(StringComparer.Ordinal)
            For Each kv In _repoSummaries
                Dim cloneSummary = kv.Value.Clone()
                summariesCopy(kv.Key) = cloneSummary
                reposList.Add(cloneSummary.Repo)
            Next
            reposList = reposList.OrderBy(Function(r) r.Rank).ThenBy(Function(r) r.Index).ToList()

            Dim healthCopy As New Dictionary(Of String, RepoHealthEntry)(StringComparer.Ordinal)
            For Each kv In _repoHealth
                healthCopy(kv.Key) = kv.Value.Clone()
            Next

            Dim queueCopy As New QueueSnapshot With {
                .Present = _queue.Present,
                .Stamp = _queue.Stamp,
                .Rows = _queue.Rows.Select(Function(r) New QueueRow With {
                    .Package = r.Package,
                    .Repo = r.Repo,
                    .Id = r.Id,
                    .Line = r.Line,
                    .Status = r.Status
                }).ToList(),
                .Held = _queue.Held.Select(Function(r) New QueueRow With {
                    .Package = r.Package,
                    .Repo = r.Repo,
                    .Id = r.Id,
                    .Line = r.Line,
                    .Status = r.Status
                }).ToList()
            }

            Dim stopCopy As New StopInfo With {
                .Present = _stopInfo.Present,
                .Level = _stopInfo.Level,
                .Paused = _stopInfo.Paused,
                .TargetStops = _stopInfo.TargetStops.Select(Function(t) New TargetStopInfo With {
                    .Kind = t.Kind,
                    .Target = t.Target,
                    .Level = t.Level
                }).ToList()
            }

            Dim workersCopy = _workers.Select(Function(w) New WorkerInfo With {
                .Slot = w.Slot,
                .Pid = w.Pid,
                .StartedAt = w.StartedAt,
                .Repository = w.Repository,
                .Ticket = w.Ticket,
                .Title = w.Title,
                .Agent = w.Agent,
                .Model = w.Model,
                .DrainCarry = w.DrainCarry,
                .PinnedRepo = w.PinnedRepo,
                .StrictRepo = w.StrictRepo,
                .WorkMode = w.WorkMode,
                .Since = w.Since,
                .Seen = w.Seen,
                .SeenMinutes = w.SeenMinutes,
                .LastSeenText = w.LastSeenText,
                .Alive = w.Alive,
                .Elapsed = w.Elapsed
            }).ToList()

            Dim passesCopy = _recentPasses.Select(Function(p) New PassInfo With {
                .Run = p.Run,
                .Pass = p.Pass,
                .Repo = p.Repo,
                .Id = p.Id,
                .Agent = p.Agent,
                .Model = p.Model,
                .Complexity = p.Complexity,
                .StatusBefore = p.StatusBefore,
                .StatusAfter = p.StatusAfter,
                .Moved = p.Moved,
                .Outcome = p.Outcome,
                .ExitCode = p.ExitCode,
                .Seconds = p.Seconds,
                .CostUsd = p.CostUsd,
                .FinishedAt = p.FinishedAt
            }).ToList()

            Dim limitsCopy As New ProviderLimitsSnapshot With {
                .ReadAt = _providerLimits.ReadAt,
                .Pools = _providerLimits.Pools.Select(Function(p) New ProviderPoolStatus With {
                    .ProviderId = p.ProviderId,
                    .ProviderLabel = p.ProviderLabel,
                    .Agent = p.Agent,
                    .OrderPosition = p.OrderPosition,
                    .HasRecord = p.HasRecord,
                    .CliFound = p.CliFound,
                    .CliNote = p.CliNote,
                    .CostTier = p.CostTier,
                    .MaxParallel = p.MaxParallel,
                    .LiveWorkers = p.LiveWorkers,
                    .ActiveTargets = New List(Of String)(p.ActiveTargets),
                    .Stopped = p.Stopped,
                    .StopLevel = p.StopLevel,
                    .Held = p.Held,
                    .HoldUntil = p.HoldUntil,
                    .HoldKind = p.HoldKind,
                    .ResetSource = p.ResetSource,
                    .HoldWrittenAt = p.HoldWrittenAt,
                    .HoldPass = p.HoldPass,
                    .LimitPollMinutes = p.LimitPollMinutes,
                    .Ceiling = p.Ceiling,
                    .NoOpus = p.NoOpus,
                    .ReservePercent = p.ReservePercent,
                    .ReserveMark = p.ReserveMark,
                    .ReserveBlocked = p.ReserveBlocked,
                    .WeeklyUsed = p.WeeklyUsed,
                    .WeeklyUntil = p.WeeklyUntil,
                    .WeeklyReadAt = p.WeeklyReadAt,
                    .WeeklyUnread = p.WeeklyUnread,
                    .WeeklyWhy = p.WeeklyWhy,
                    .Passes24h = p.Passes24h,
                    .LimitHits24h = p.LimitHits24h,
                    .CostUsd24h = p.CostUsd24h
                }).ToList()
            }

            Dim queueTop = PortfolioState.GetQueueTop(queueCopy, reposList)

            Return New DaemonStateSnapshot With {
                .Seq = _ringBuffer.LatestSeq,
                .PortfolioRoot = _portfolioRoot,
                .CapturedUtc = UtcNowIso(),
                .QueueOrder = _registry.QueueOrder,
                .Repos = reposList,
                .RepoSummaries = summariesCopy,
                .RepoHealth = healthCopy,
                .Queue = queueCopy,
                .QueueTop = queueTop,
                .StopInfo = stopCopy,
                .Workers = workersCopy,
                .RecentPasses = passesCopy,
                .ProviderLimits = limitsCopy,
                .ProviderLimitsFiles = New Dictionary(Of String, String)(_providerLimitsFiles, StringComparer.OrdinalIgnoreCase),
                .Nightly = _nightly.Clone(),
                .DailyWatch = _dailyWatch.Clone(),
                .Inbox = _inbox,
                .Walk = _walk,
                .Releases = _releases
            }
        End SyncLock
    End Function

    ' ---- refresh & targeted invalidation ----

    Public Function RefreshAll(Optional emitSummaryEvent As Boolean = False) As IReadOnlyList(Of DaemonEvent)
        Dim events = RefreshScope(DaemonRefreshScope.All, Nothing, force:=False)
        If emitSummaryEvent Then
            Dim snap = GetSnapshot()
            Dim degradedCount = Enumerable.Count(snap.RepoHealth.Values, Function(h) h.IsDegraded)
            Dim evt = _ringBuffer.AppendPayload(
                DaemonDeltaKinds.SnapshotRefreshed,
                "portfolio",
                New With {
                    .repoCount = snap.Repos.Count,
                    .degradedCount = degradedCount,
                    .workerCount = snap.Workers.Count,
                    .queuedRows = snap.Queue.Rows.Count
                })
            RaiseDeltaEmitted(evt)
            Dim list = events.ToList()
            list.Add(evt)
            Return list
        End If
        Return events
    End Function

    Public Function InvalidateScope(
        scope As DaemonRefreshScope,
        Optional repoKeys As IEnumerable(Of String) = Nothing) As IReadOnlyList(Of DaemonEvent)

        Return RefreshScope(scope, repoKeys, force:=True)
    End Function

    Public Function RefreshRepository(repoKey As String, Optional force As Boolean = False) As IReadOnlyList(Of DaemonEvent)
        If String.IsNullOrWhiteSpace(repoKey) Then Return Array.Empty(Of DaemonEvent)()
        Return RefreshScope(DaemonRefreshScope.None, New String() {repoKey.Trim()}, force)
    End Function

    Public Function RefreshScope(
        scope As DaemonRefreshScope,
        Optional repoKeys As IEnumerable(Of String) = Nothing,
        Optional force As Boolean = False) As IReadOnlyList(Of DaemonEvent)

        Dim emitted As New List(Of DaemonEvent)()
        Dim requestedRepos As New HashSet(Of String)(StringComparer.Ordinal)
        If repoKeys IsNot Nothing Then
            For Each key In repoKeys
                If Not String.IsNullOrWhiteSpace(key) Then requestedRepos.Add(key.Trim())
            Next
        End If

        Dim refreshRepos = (scope And DaemonRefreshScope.AllRepos) <> 0 OrElse requestedRepos.Count > 0

        If (scope And DaemonRefreshScope.Registry) <> 0 Then
            Dim regData = ReadRegistryData()
            Dim sig = BuildRegistrySignature(regData)
            Dim changed = False
            Dim removedKeys As New List(Of String)()
            SyncLock _syncRoot
                If force OrElse sig <> _lastRegistrySig Then
                    _registry = regData
                    _lastRegistrySig = sig
                    changed = True
                    Dim activeKeys As New HashSet(Of String)(regData.Repos.Select(Function(r) r.Key), StringComparer.Ordinal)
                    For Each existingKey In _repoSummaries.Keys.ToList()
                        If Not activeKeys.Contains(existingKey) Then
                            removedKeys.Add(existingKey)
                            Dim removedSummary = _repoSummaries(existingKey)
                            _repoSummaries.Remove(existingKey)
                            _repoHealth.Remove(existingKey)
                            _watchedTargets.Remove(existingKey)
                            _lastRepoSigs.Remove(existingKey)
                            _lastRepoHealthSigs.Remove(existingKey)
                            If removedSummary IsNot Nothing Then
                                If Not String.IsNullOrWhiteSpace(removedSummary.Repo?.Path) Then
                                    _profileCache.Remove(removedSummary.Repo.Path)
                                    SyncLock _idleCache
                                        _idleCache.Remove(removedSummary.Repo.Path)
                                    End SyncLock
                                End If
                                If Not String.IsNullOrWhiteSpace(removedSummary.QueuePath) Then _currentReleaseCache.Remove(removedSummary.QueuePath)
                                If Not String.IsNullOrWhiteSpace(removedSummary.SpecsDir) Then _releasePrepCache.Remove(removedSummary.SpecsDir)
                                If Not String.IsNullOrWhiteSpace(removedSummary.LedgerPath) Then _ledgerCache.Remove(removedSummary.LedgerPath)
                                If Not String.IsNullOrWhiteSpace(removedSummary.ReleasesDir) Then _repoReleasesCache.Remove(removedSummary.ReleasesDir)
                            End If
                        End If
                    Next
                End If
            End SyncLock
            If changed Then
                Dim evt = _ringBuffer.AppendPayload(
                    DaemonDeltaKinds.RegistryUpdated,
                    "portfolio",
                    New With {
                        .repoCount = regData.Repos.Count,
                        .queueOrder = regData.QueueOrder,
                        .removedRepos = removedKeys.ToArray(),
                        .errorReason = regData.ErrorReason
                    })
                emitted.Add(evt)
                refreshRepos = True
            End If
        End If

        Dim currentQueue As QueueSnapshot
        Dim currentReg As RegistryData
        SyncLock _syncRoot
            currentQueue = _queue
            currentReg = _registry
        End SyncLock

        If (scope And DaemonRefreshScope.Queue) <> 0 Then
            Dim queuePath = ResolvePortfolioQueuePath(currentReg.PortfolioQueueOverride)
            Dim queueSnap = ReadQueueSnapshot(queuePath)
            Dim sig = BuildQueueSignature(queueSnap)
            Dim changed = False
            SyncLock _syncRoot
                If force OrElse sig <> _lastQueueSig Then
                    _queue = queueSnap
                    _lastQueueSig = sig
                    changed = True
                End If
                currentQueue = _queue
            End SyncLock
            If changed Then
                Dim evt = _ringBuffer.AppendPayload(
                    DaemonDeltaKinds.QueueUpdated,
                    "portfolio",
                    New With {
                        .present = queueSnap.Present,
                        .rowCount = queueSnap.Rows.Count,
                        .heldCount = queueSnap.Held.Count
                    })
                emitted.Add(evt)
                refreshRepos = True
            End If
        End If

        If (scope And DaemonRefreshScope.StopState) <> 0 Then
            Dim stopSnap = ReadStopSnapshot()
            Dim sig = BuildStopSignature(stopSnap)
            Dim changed = False
            SyncLock _syncRoot
                If force OrElse sig <> _lastStopSig Then
                    _stopInfo = stopSnap
                    _lastStopSig = sig
                    changed = True
                End If
            End SyncLock
            If changed Then
                Dim evt = _ringBuffer.AppendPayload(
                    DaemonDeltaKinds.StopUpdated,
                    "portfolio",
                    New With {
                        .present = stopSnap.Present,
                        .level = stopSnap.Level,
                        .paused = stopSnap.Paused,
                        .targetStopCount = stopSnap.TargetStops.Count
                    })
                emitted.Add(evt)
            End If
        End If

        Dim refreshProviderLimits = (scope And DaemonRefreshScope.ProviderLimits) <> 0

        If (scope And DaemonRefreshScope.Workers) <> 0 Then
            Dim workersList = ReadWorkersSnapshot()
            Dim sig = BuildWorkersSignature(workersList)
            Dim agentSig = BuildLiveWorkersByAgentSignature(workersList)
            Dim changed = False
            SyncLock _syncRoot
                If force OrElse sig <> _lastWorkersSig Then
                    _workers = workersList
                    _lastWorkersSig = sig
                    changed = True
                End If
                If force OrElse agentSig <> _lastLiveWorkersByAgentSig Then
                    _lastLiveWorkersByAgentSig = agentSig
                    refreshProviderLimits = True
                End If
            End SyncLock
            If changed Then
                Dim aliveCount = Enumerable.Count(workersList, Function(w) w.Alive)
                Dim evt = _ringBuffer.AppendPayload(
                    DaemonDeltaKinds.WorkersUpdated,
                    "portfolio",
                    New With {
                        .workerCount = workersList.Count,
                        .aliveCount = aliveCount
                    })
                emitted.Add(evt)
            End If
        End If

        If (scope And DaemonRefreshScope.Passes) <> 0 Then
            Dim passesList = ReadRecentPassesSnapshot(_recentPassLimit)
            Dim sig = BuildPassesSignature(passesList)
            Dim changed = False
            SyncLock _syncRoot
                If force OrElse sig <> _lastPassesSig Then
                    _recentPasses = passesList
                    _lastPassesSig = sig
                    changed = True
                End If
            End SyncLock
            If changed Then
                Dim latest = If(passesList.Count > 0, passesList(0), Nothing)
                Dim evt = _ringBuffer.AppendPayload(
                    DaemonDeltaKinds.PassesUpdated,
                    "portfolio",
                    New With {
                        .count = passesList.Count,
                        .latestRun = If(latest IsNot Nothing, latest.Run, ""),
                        .latestRepo = If(latest IsNot Nothing, latest.Repo, ""),
                        .latestTicket = If(latest IsNot Nothing, latest.Id, ""),
                        .latestOutcome = If(latest IsNot Nothing, latest.Outcome, "")
                    })
                emitted.Add(evt)
            End If
        End If

        If refreshProviderLimits Then
            Dim regSnap As RegistryData
            Dim stopSnap As StopInfo
            Dim workersSnap As List(Of WorkerInfo)
            SyncLock _syncRoot
                regSnap = _registry
                stopSnap = _stopInfo
                workersSnap = _workers.ToList()
            End SyncLock
            Dim limitsFiles = ReadProviderLimitsFileStamps()
            Dim limitsSnap = ReadProviderLimitsLocalSnapshot(regSnap, stopSnap, workersSnap)
            Dim sig = BuildProviderLimitsSignature(limitsSnap, limitsFiles)
            Dim changed = False
            SyncLock _syncRoot
                If force OrElse sig <> _lastProviderLimitsSig Then
                    _providerLimits = limitsSnap
                    _providerLimitsFiles = limitsFiles
                    _lastProviderLimitsSig = sig
                    changed = True
                End If
            End SyncLock
            If changed Then
                Dim heldCount = Enumerable.Count(limitsSnap.Pools, Function(p) p.Held)
                Dim evt = _ringBuffer.AppendPayload(
                    DaemonDeltaKinds.ProviderLimitsUpdated,
                    "portfolio",
                    New With {
                        .poolCount = limitsSnap.Pools.Count,
                        .heldCount = heldCount,
                        .fileCount = limitsFiles.Count
                    })
                emitted.Add(evt)
            End If
        End If

        If (scope And DaemonRefreshScope.Nightly) <> 0 Then
            Dim nightlySnap = ReadNightlySummary()
            Dim sig = String.Join("|", nightlySnap.Present, nightlySnap.Stamp, nightlySnap.WatchedCount, nightlySnap.RowCount, nightlySnap.NotGreenCount, nightlySnap.ErrorReason)
            Dim changed = False
            SyncLock _syncRoot
                If force OrElse sig <> _lastNightlySig Then
                    _nightly = nightlySnap
                    _lastNightlySig = sig
                    changed = True
                End If
            End SyncLock
            If changed Then
                Dim evt = _ringBuffer.AppendPayload(
                    DaemonDeltaKinds.NightlyUpdated,
                    "portfolio",
                    New With {
                        .present = nightlySnap.Present,
                        .watchedCount = nightlySnap.WatchedCount,
                        .rowCount = nightlySnap.RowCount,
                        .notGreenCount = nightlySnap.NotGreenCount,
                        .errorReason = nightlySnap.ErrorReason
                    })
                emitted.Add(evt)
            End If
        End If

        If (scope And DaemonRefreshScope.DailyWatch) <> 0 Then
            Dim dwSnap = ReadDailyWatchSummary()
            Dim sig = String.Join("|", dwSnap.Present, dwSnap.Stamp, dwSnap.Status, dwSnap.FinishedAt, dwSnap.FindingsCount, dwSnap.ErrorReason)
            Dim changed = False
            SyncLock _syncRoot
                If force OrElse sig <> _lastDailyWatchSig Then
                    _dailyWatch = dwSnap
                    _lastDailyWatchSig = sig
                    changed = True
                End If
            End SyncLock
            If changed Then
                Dim evt = _ringBuffer.AppendPayload(
                    DaemonDeltaKinds.DailyWatchUpdated,
                    "portfolio",
                    New With {
                        .present = dwSnap.Present,
                        .status = dwSnap.Status,
                        .finishedAt = dwSnap.FinishedAt,
                        .findingsCount = dwSnap.FindingsCount,
                        .errorReason = dwSnap.ErrorReason
                    })
                emitted.Add(evt)
            End If
        End If

        If refreshRepos Then
            Dim regSnap As RegistryData
            Dim queueSnap As QueueSnapshot
            SyncLock _syncRoot
                regSnap = _registry
                queueSnap = _queue
            End SyncLock

            Dim targets As IEnumerable(Of RegistryEntry) = regSnap.Repos
            If (scope And DaemonRefreshScope.AllRepos) = 0 AndAlso (scope And DaemonRefreshScope.Registry) = 0 AndAlso (scope And DaemonRefreshScope.Queue) = 0 AndAlso requestedRepos.Count > 0 Then
                targets = regSnap.Repos.Where(Function(r) requestedRepos.Contains(r.Key))
            End If

            FileDoCli.PrimeReadableFolders(targets.Select(Function(r) r.RepoPath), force)
            For Each entry In targets
                Dim repoEvents = RefreshSingleRepo(entry, regSnap.DefaultPermissionMode, queueSnap, force)
                If repoEvents.Count > 0 Then emitted.AddRange(repoEvents)
            Next
        End If

        For Each evt In emitted
            RaiseDeltaEmitted(evt)
        Next
        Return emitted
    End Function

    ' ---- on-demand probe setters (never spawned automatically) ----

    Public Function ApplyOnDemandInbox(snapshot As InboxSnapshot) As DaemonEvent
        SyncLock _syncRoot
            _inbox = snapshot
        End SyncLock
        Dim ok = snapshot IsNot Nothing AndAlso snapshot.Ok
        Dim evt = _ringBuffer.AppendPayload(
            DaemonDeltaKinds.OnDemandProbeUpdated,
            "inbox",
            New With {
                .probe = "inbox",
                .ok = ok,
                .questions = If(ok, snapshot.Total("questions"), 0),
                .skippedCount = If(ok, snapshot.Skipped.Count, 0)
            })
        RaiseDeltaEmitted(evt)
        Return evt
    End Function

    Public Function ApplyOnDemandWalk(snapshot As WalkSnapshot) As DaemonEvent
        SyncLock _syncRoot
            _walk = snapshot
        End SyncLock
        Dim ok = snapshot IsNot Nothing AndAlso snapshot.Ok
        Dim evt = _ringBuffer.AppendPayload(
            DaemonDeltaKinds.OnDemandProbeUpdated,
            "walk",
            New With {
                .probe = "walk",
                .ok = ok,
                .rowCount = If(ok, snapshot.Rows.Count, 0),
                .order = If(ok, snapshot.Order, "")
            })
        RaiseDeltaEmitted(evt)
        Return evt
    End Function

    Public Function ApplyOnDemandReleases(snapshot As ReleasesSnapshot) As DaemonEvent
        SyncLock _syncRoot
            _releases = snapshot
        End SyncLock
        Dim ok = snapshot IsNot Nothing AndAlso snapshot.Ok
        Dim evt = _ringBuffer.AppendPayload(
            DaemonDeltaKinds.OnDemandProbeUpdated,
            "releases",
            New With {
                .probe = "releases",
                .ok = ok,
                .repoCount = If(ok, snapshot.Repos.Count, 0)
            })
        RaiseDeltaEmitted(evt)
        Return evt
    End Function

    Public Function ApplyOnDemandProviderLimits(snapshot As ProviderLimitsSnapshot) As DaemonEvent
        If snapshot Is Nothing Then Return Nothing
        SyncLock _syncRoot
            _providerLimits = snapshot
        End SyncLock
        Dim evt = _ringBuffer.AppendPayload(
            DaemonDeltaKinds.ProviderLimitsUpdated,
            "provider-limits",
            New With {
                .source = "on-demand",
                .poolCount = snapshot.Pools.Count,
                .heldCount = Enumerable.Count(snapshot.Pools, Function(p) p.Held)
            })
        RaiseDeltaEmitted(evt)
        Return evt
    End Function

    ' ---- isolated per-repository refresh ----

    Private Function RefreshSingleRepo(
        entry As RegistryEntry,
        defaultPermissionMode As String,
        queueSnap As QueueSnapshot,
        force As Boolean) As List(Of DaemonEvent)

        Dim events As New List(Of DaemonEvent)()
        Dim key = If(entry.Key, "").Trim()
        If key = "" Then Return events

        Dim repoPath = If(entry.RepoPath, "").Trim()
        Dim nowIso = UtcNowIso()
        Dim heldKeys As New HashSet(Of String)(queueSnap.Held.Where(Function(r) r.Id Is Nothing).Select(Function(r) r.Repo), StringComparer.Ordinal)
        Dim heldTickets As New HashSet(Of String)(queueSnap.Held.Where(Function(r) r.Id IsNot Nothing).Select(Function(r) r.Target), StringComparer.Ordinal)
        Dim repoQueueRows = queueSnap.Rows.Where(Function(r) String.Equals(r.Repo, key, StringComparison.Ordinal)).ToList()
        Dim repoHeldTicketRows = queueSnap.Held.Where(Function(r) String.Equals(r.Repo, key, StringComparison.Ordinal) AndAlso r.Id IsNot Nothing).ToList()

        Dim repoInfo As New RepoInfo With {
            .Key = key,
            .Path = repoPath,
            .Enabled = entry.Enabled,
            .Role = entry.Role,
            .PermissionMode = If(String.IsNullOrWhiteSpace(entry.PermissionMode) AndAlso Not String.IsNullOrWhiteSpace(defaultPermissionMode),
                $"{defaultPermissionMode} (registry)",
                entry.PermissionMode),
            .MaxWorkers = entry.MaxWorkers,
            .Concurrent = entry.Concurrent,
            .RegistryHold = entry.RegistryHold,
            .QueueHold = heldKeys.Contains(key),
            .Rank = entry.Rank,
            .Index = entry.Index,
            .QueuedRows = repoQueueRows.Count + repoHeldTicketRows.Count
        }

        Dim summary As New RepoLiveSummary With {
            .Repo = repoInfo
        }
        Dim target As New WatchedRepoTarget With {
            .RepoKey = key,
            .RepoPath = repoPath
        }
        Dim issues As New List(Of String)()
        Dim firstIssueSource As String = repoPath

        Try
            If String.IsNullOrWhiteSpace(repoPath) Then
                issues.Add("Repository path is empty.")
            ElseIf Not Directory.Exists(repoPath) Then
                issues.Add($"Repository folder is missing or unreachable: {repoPath}")
            Else
                ' Probe directory readability so ACL-denied or offline shares isolate cleanly into Degraded.
                Try
                    FileDoCli.ProbeDirectoryReadable(repoPath)
                Catch ex As Exception
                    issues.Add($"Repository folder unreadable: {ex.Message}")
                End Try

                If issues.Count = 0 Then
                    Dim prof = ReadRepoProfileCached(repoPath)
                    summary.ProfileStamp = prof.Stamp
                    target.ProfilePath = prof.ProfilePath
                    If prof.ErrorReason <> "" Then
                        issues.Add(prof.ErrorReason)
                        firstIssueSource = prof.ProfilePath
                    End If

                    Dim queuePath = ResolveRepoFile(repoPath, prof.ReleaseQueue)
                    Dim specsDir = ResolveRepoFile(repoPath, prof.SpecsDir)
                    Dim ledgerPath = ResolveRepoFile(repoPath, prof.Journal)
                    Dim ledgerArchivePath = ResolveRepoFile(repoPath, prof.JournalArchive)
                    Dim releasesDir = ResolveRepoFile(repoPath, prof.ReleasesDir)
                    Dim queueRunsDir = ResolveRepoFile(repoPath, prof.QueueRunsDir)

                    summary.QueuePath = queuePath
                    summary.QueueStamp = GetFileStamp(queuePath)
                    summary.SpecsDir = specsDir
                    summary.LedgerPath = ledgerPath
                    summary.LedgerArchivePath = ledgerArchivePath
                    summary.ReleasesDir = releasesDir
                    summary.QueueRunsDir = queueRunsDir

                    target.QueuePath = queuePath
                    target.SpecsDir = specsDir
                    target.LedgerPath = ledgerPath
                    target.LedgerArchivePath = ledgerArchivePath
                    target.ReleasesDir = releasesDir
                    target.QueueRunsDir = queueRunsDir

                    Dim currentRelErr = ""
                    repoInfo.CurrentRelease = ReadCurrentReleaseMarkerCached(queuePath, currentRelErr)
                    If currentRelErr <> "" Then
                        issues.Add(currentRelErr)
                        If firstIssueSource = repoPath Then firstIssueSource = queuePath
                    End If

                    Dim prep = ReadReleasePrepStateCached(specsDir)
                    repoInfo.ReleasePrepOpen = prep.Open
                    repoInfo.ReleasePrepPhase = prep.Phase
                    repoInfo.ReleasePrepWarning = prep.Warning
                    If prep.Warning <> "" Then
                        issues.Add(prep.Warning)
                        If firstIssueSource = repoPath Then firstIssueSource = System.IO.Path.Combine(specsDir, "release-prep.json")
                    End If

                    Dim ledgerErr = ""
                    Dim ledgerSpecFiles As Dictionary(Of String, String) = Nothing
                    summary.Ledger = ReadRepoLedgerCached(ledgerPath, ledgerErr, ledgerSpecFiles)
                    If ledgerErr <> "" Then
                        issues.Add(ledgerErr)
                        If firstIssueSource = repoPath Then firstIssueSource = ledgerPath
                    ElseIf summary.Ledger.CorruptLineCount > 0 Then
                        issues.Add($"Ledger has {summary.Ledger.CorruptLineCount.ToString(CultureInfo.InvariantCulture)} corrupt JSONL line(s).")
                        If firstIssueSource = repoPath Then firstIssueSource = ledgerPath
                    End If

                    Dim relErr = ""
                    summary.Releases = ReadRepoReleaseSummaryCached(releasesDir, relErr)
                    If relErr <> "" Then
                        issues.Add(relErr)
                        If firstIssueSource = repoPath Then firstIssueSource = releasesDir
                    End If

                    If repoInfo.Enabled AndAlso Not repoInfo.IsHeld Then
                        repoInfo.IdleIds = ReadRepoIdleHeldIds(repoPath, queueRunsDir, ledgerPath, prof.IdleThreshold, prof.IdleOutcomes, ledgerSpecFiles)
                        For Each row In repoQueueRows
                            If Not PortfolioState.IsRunnable(row) OrElse heldTickets.Contains(row.Target) Then Continue For
                            If repoInfo.IdleIds.Contains(row.Id) Then
                                repoInfo.IdleRows += 1
                            Else
                                repoInfo.RunnableRows += 1
                            End If
                        Next
                    End If
                End If
            End If
        Catch ex As Exception
            issues.Add($"Unexpected repository read error: {ex.Message}")
        End Try

        Dim isDegraded = issues.Count > 0
        Dim healthReason = If(isDegraded, String.Join("; ", issues), "")
        Dim health As New RepoHealthEntry With {
            .RepoKey = key,
            .State = If(isDegraded, RepoHealthState.Degraded.ToString(), RepoHealthState.Healthy.ToString()),
            .IsDegraded = isDegraded,
            .Reason = healthReason,
            .TimestampUtc = nowIso,
            .SourcePath = firstIssueSource
        }
        summary.Health = health

        Dim repoSig = BuildRepoSignature(summary)
        Dim healthSig = String.Join("|", health.State, health.Reason)
        Dim repoChanged = False
        Dim healthChanged = False

        SyncLock _syncRoot
            Dim prevRepoSig As String = Nothing
            If force OrElse Not _lastRepoSigs.TryGetValue(key, prevRepoSig) OrElse prevRepoSig <> repoSig Then
                _repoSummaries(key) = summary
                _watchedTargets(key) = target
                _lastRepoSigs(key) = repoSig
                repoChanged = True
            End If

            Dim prevHealthSig As String = Nothing
            If Not _lastRepoHealthSigs.TryGetValue(key, prevHealthSig) OrElse prevHealthSig <> healthSig Then
                _repoHealth(key) = health
                _lastRepoHealthSigs(key) = healthSig
                healthChanged = True
            ElseIf isDegraded Then
                _repoHealth(key) = health
            End If
        End SyncLock

        If repoChanged Then
            events.Add(_ringBuffer.AppendPayload(
                DaemonDeltaKinds.RepoUpdated,
                key,
                New With {
                    .repoKey = key,
                    .health = health.State,
                    .queuedRows = repoInfo.QueuedRows,
                    .runnableRows = repoInfo.RunnableRows,
                    .idleRows = repoInfo.IdleRows,
                    .currentRelease = repoInfo.CurrentRelease,
                    .totalTickets = summary.Ledger.TotalTickets,
                    .lastBuild = summary.Releases.LastBuildVersion
                }))
        End If

        If healthChanged Then
            events.Add(_ringBuffer.AppendPayload(
                DaemonDeltaKinds.RepoHealthUpdated,
                key,
                health))
        End If

        Return events
    End Function

    ' ---- portfolio root readers ----

    Private Function ReadRegistryData() As RegistryData
        Dim regPath = System.IO.Path.Combine(_portfolioRoot, "repos.json")
        Dim snap As New RegistryData With {.Stamp = GetFileStamp(regPath)}
        If File.Exists(regPath) Then
            Try
                Using doc = ReadJsonShared(regPath)
                    If doc Is Nothing OrElse doc.RootElement.ValueKind <> JsonValueKind.Object Then
                        snap.ErrorReason = "repos.json root is not a JSON object."
                    Else
                        Dim root = doc.RootElement
                        snap.DefaultPermissionMode = Str(root, "permissionMode")
                        Dim qo = Str(root, "queueOrder")
                        snap.QueueOrder = If(String.Equals(qo, "list", StringComparison.Ordinal), "list", "rank")
                        Dim pathsEl As JsonElement
                        If root.TryGetProperty("paths", pathsEl) AndAlso pathsEl.ValueKind = JsonValueKind.Object Then
                            snap.PortfolioQueueOverride = Str(pathsEl, "portfolioQueue")
                        End If

                        Dim reposEl As JsonElement
                        If root.TryGetProperty("repos", reposEl) AndAlso reposEl.ValueKind = JsonValueKind.Array Then
                            For Each item In reposEl.EnumerateArray()
                                snap.Repos.Add(New RegistryEntry With {
                                    .Key = Str(item, "key"),
                                    .RepoPath = Str(item, "path"),
                                    .Enabled = Bool(item, "enabled", False),
                                    .Role = Str(item, "role"),
                                    .PermissionMode = Str(item, "permissionMode"),
                                    .MaxWorkers = CInt(Num(item, "maxWorkers", 1)),
                                    .Concurrent = Bool(item, "concurrent", False),
                                    .RegistryHold = Bool(item, "hold", False),
                                    .Rank = CLng(Num(item, "rank", 100)),
                                    .Index = snap.Repos.Count
                                })
                            Next
                        End If

                        Dim orderEl As JsonElement
                        If root.TryGetProperty("agentOrder", orderEl) AndAlso orderEl.ValueKind = JsonValueKind.Array Then
                            For Each x In orderEl.EnumerateArray()
                                If x.ValueKind = JsonValueKind.String Then
                                    Dim name = If(x.GetString(), "")
                                    If name <> "" Then snap.AgentOrder.Add(name)
                                End If
                            Next
                        End If

                        Dim agentsEl As JsonElement
                        If root.TryGetProperty("agents", agentsEl) AndAlso agentsEl.ValueKind = JsonValueKind.Array Then
                            For Each a In agentsEl.EnumerateArray()
                                Dim name = Str(a, "name")
                                If name = "" Then Continue For
                                Dim poll = CInt(Num(a, "limitPollMinutes", 30))
                                Dim pollMinutes = If(poll > 0, poll, 30)
                                snap.AgentPollMinutes(name) = pollMinutes
                                Dim maxPar = CInt(Num(a, "maxParallel", 1))
                                Dim noOpus = String.Equals(name, "claude", StringComparison.Ordinal) AndAlso Bool(a, "noOpus", False)
                                Dim reserve = CInt(Math.Max(0, Math.Min(95, Num(a, "weeklyReservePercent", 0))))
                                snap.Agents.Add(New AgentEntry With {
                                    .Name = name,
                                    .CostTier = Str(a, "costTier"),
                                    .MaxParallel = If(maxPar > 0, maxPar, 1),
                                    .LimitPollMinutes = pollMinutes,
                                    .WeeklyReservePercent = reserve,
                                    .NoOpus = noOpus,
                                    .Ceiling = ComputeAgentCeiling(a, noOpus)
                                })
                            Next
                        End If
                    End If
                End Using
            Catch ex As Exception
                snap.ErrorReason = $"repos.json unreadable: {ex.Message}"
            End Try
        End If
        If snap.AgentOrder.Count = 0 Then snap.AgentOrder.Add("claude")
        Return snap
    End Function

    Private Function ReadQueueSnapshot(queuePath As String) As QueueSnapshot
        Dim snap As New QueueSnapshot With {.Stamp = GetFileStamp(queuePath)}
        If String.IsNullOrWhiteSpace(queuePath) OrElse Not File.Exists(queuePath) Then Return snap
        snap.Present = True

        Dim text As String
        Try
            text = ReadAllTextShared(queuePath)
        Catch
            Return snap
        End Try

        Dim package As Long = -1
        Dim inHold = False
        Dim lineNo = 0
        Dim seenActive As New HashSet(Of String)(StringComparer.Ordinal)
        Dim seenHeld As New HashSet(Of String)(StringComparer.Ordinal)
        For Each line In text.Split({vbCrLf, vbLf}, StringSplitOptions.None)
            lineNo += 1
            Dim hashAt = line.IndexOf("#"c)
            Dim body = If(hashAt >= 0, line.Substring(0, hashAt), line).Trim()
            If body.Length = 0 Then Continue For
            If Regex.IsMatch(body, "^\d+$") Then
                If Not Long.TryParse(body, package) OrElse package >= PortfolioState.Unscheduled Then
                    package = PortfolioState.Unscheduled - 1
                End If
                inHold = False
                Continue For
            End If
            If body = "--" Then
                package = PortfolioState.Unscheduled
                inHold = False
                Continue For
            End If
            If body.Equals("hold", StringComparison.OrdinalIgnoreCase) Then
                inHold = True
                Continue For
            End If
            If HeaderPattern.IsMatch(body) Then Continue For

            Dim parts = Regex.Split(body, "\s+", RegexOptions.None)
            Dim m = RowPattern.Match(parts(0))
            If Not m.Success Then Continue For
            Dim idGroup = m.Groups("id")
            Dim row As New QueueRow With {
                .Package = package,
                .Repo = m.Groups("repo").Value,
                .Id = If(idGroup.Success AndAlso idGroup.Value <> "*", idGroup.Value, Nothing),
                .Line = lineNo
            }
            If parts.Length > 1 Then
                Dim sm = StatusPattern.Match(String.Join(" ", parts.Skip(1)))
                If sm.Success Then row.Status = sm.Groups("status").Value
            End If
            If Not If(inHold, seenHeld, seenActive).Add(row.Target) Then Continue For
            If inHold Then snap.Held.Add(row) Else snap.Rows.Add(row)
        Next
        snap.Rows = snap.Rows.OrderBy(Function(r) r.Package).ThenBy(Function(r) r.Line).ToList()
        Return snap
    End Function

    Private Function ReadStopSnapshot() As StopInfo
        Dim info As New StopInfo()
        If Not Directory.Exists(_portfolioRoot) Then Return info
        info.Paused = File.Exists(System.IO.Path.Combine(_portfolioRoot, "PAUSE"))
        Try
            For Each filePath In FileDoCli.ListChildFiles(_portfolioRoot, "STOP*")
                Dim fileName = System.IO.Path.GetFileName(filePath)
                If String.Equals(fileName, "STOP", StringComparison.Ordinal) Then
                    info.Present = True
                    info.Level = ReadStopLevel(filePath)
                    Continue For
                End If
                Dim mTarget = TargetStopPattern.Match(fileName)
                If mTarget.Success Then
                    info.TargetStops.Add(New TargetStopInfo With {
                        .Kind = mTarget.Groups(1).Value,
                        .Target = mTarget.Groups(2).Value,
                        .Level = ReadStopLevel(filePath)
                    })
                    Continue For
                End If
                Dim mTicket = TicketStopPattern.Match(fileName)
                If mTicket.Success Then
                    info.TargetStops.Add(New TargetStopInfo With {
                        .Kind = "ticket",
                        .Target = $"{mTicket.Groups(1).Value}:{mTicket.Groups(2).Value}",
                        .Level = ReadStopLevel(filePath)
                    })
                End If
            Next
        Catch
        End Try
        info.TargetStops = info.TargetStops.OrderBy(Function(t) t.Kind, StringComparer.Ordinal).ThenBy(Function(t) t.Target, StringComparer.Ordinal).ToList()
        Return info
    End Function

    Private Shared Function ReadStopLevel(filePath As String) As String
        Try
            Using doc = ReadJsonShared(filePath)
                If doc IsNot Nothing Then
                    Dim level = Str(doc.RootElement, "level")
                    If ValidStopLevels.Contains(level) Then Return level
                End If
            End Using
        Catch
        End Try
        Return "pass"
    End Function

    Private Function ReadWorkersSnapshot() As List(Of WorkerInfo)
        Dim list As New List(Of WorkerInfo)()
        Dim runDir = System.IO.Path.Combine(_portfolioRoot, "run")
        If Not Directory.Exists(runDir) Then Return list

        Try
            For Each filePath In FileDoCli.ListChildFiles(runDir, "worker-*.json")
                Dim match = WorkerFilePattern.Match(System.IO.Path.GetFileName(filePath))
                If Not match.Success Then Continue For
                Try
                    Using doc = ReadJsonShared(filePath)
                        If doc Is Nothing Then Continue For
                        Dim root = doc.RootElement
                        Dim agent = Str(root, "agent")
                        If agent = "" Then agent = Str(root, "carryAgent")
                        Dim w As New WorkerInfo With {
                            .Slot = Integer.Parse(match.Groups(1).Value, CultureInfo.InvariantCulture),
                            .Pid = CInt(Num(root, "pid", 0)),
                            .StartedAt = Str(root, "startedAt"),
                            .Repository = Str(root, "repository"),
                            .Ticket = Str(root, "ticket"),
                            .Title = Str(root, "title"),
                            .Agent = agent,
                            .Model = Str(root, "model"),
                            .DrainCarry = Str(root, "drainCarry"),
                            .PinnedRepo = Str(root, "pinnedRepo"),
                            .StrictRepo = Bool(root, "strictRepo", False),
                            .WorkMode = Str(root, "workMode"),
                            .Since = Str(root, "since"),
                            .Seen = Str(root, "seen")
                        }
                        w.Alive = IsStateOwnerAlive(w.Pid, w.StartedAt)

                        Dim sinceDt As DateTimeOffset
                        If DateTimeOffset.TryParse(w.Since, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, sinceDt) Then
                            Dim elapsed = DateTimeOffset.UtcNow - sinceDt
                            If elapsed.Ticks >= 0 Then w.Elapsed = $"{Math.Floor(elapsed.TotalMinutes):00}m {elapsed.Seconds:00}s"
                        End If

                        Dim seenRaw = If(w.Seen <> "", w.Seen, w.Since)
                        Dim seenDt As DateTimeOffset
                        If DateTimeOffset.TryParse(seenRaw, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, seenDt) Then
                            Dim minAgo = Math.Max(0, CInt(Math.Floor((DateTimeOffset.UtcNow - seenDt).TotalMinutes)))
                            w.SeenMinutes = minAgo
                            w.LastSeenText = $"last seen {minAgo} min ago"
                        End If
                        list.Add(w)
                    End Using
                Catch
                End Try
            Next
        Catch
        End Try

        list.Sort(Function(a, b) a.Slot.CompareTo(b.Slot))
        Return list
    End Function

    Private Function ReadRecentPassesSnapshot(count As Integer) As List(Of PassInfo)
        Dim list As New List(Of PassInfo)()
        Dim runsFile = System.IO.Path.Combine(_portfolioRoot, "runs.jsonl")
        If Not File.Exists(runsFile) Then Return list

        Dim lines As String()
        Try
            Dim tailBytes = If(count <= 50, 64 * 1024, 256 * 1024)
            lines = ReadTailLinesShared(runsFile, tailBytes)
        Catch
            Return list
        End Try

        For i = lines.Length - 1 To 0 Step -1
            If list.Count >= count Then Exit For
            Dim line = lines(i).Trim()
            If line.Length = 0 Then Continue For
            Try
                Using doc = JsonDocument.Parse(line)
                    Dim r = doc.RootElement
                    Dim cost As Double? = Nothing
                    Dim costEl As JsonElement
                    Dim costVal As Double
                    If r.TryGetProperty("costUsd", costEl) AndAlso costEl.ValueKind = JsonValueKind.Number AndAlso costEl.TryGetDouble(costVal) AndAlso costVal >= 0 Then
                        cost = costVal
                    End If
                    list.Add(New PassInfo With {
                        .Run = Str(r, "run"),
                        .Pass = Str(r, "pass"),
                        .Repo = Str(r, "repo"),
                        .Id = Str(r, "id"),
                        .Agent = Str(r, "agent"),
                        .Model = Str(r, "model"),
                        .Complexity = Str(r, "complexity"),
                        .StatusBefore = Str(r, "statusBefore"),
                        .StatusAfter = Str(r, "statusAfter"),
                        .Moved = Bool(r, "moved", False),
                        .Outcome = Str(r, "outcome"),
                        .ExitCode = CInt(Num(r, "exitCode", -1)),
                        .Seconds = Num(r, "seconds", 0),
                        .CostUsd = cost,
                        .FinishedAt = Str(r, "finishedAt")
                    })
                End Using
            Catch
            End Try
        Next
        Return list
    End Function

    Private Function ReadProviderLimitsFileStamps() As Dictionary(Of String, String)
        Dim stamps As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
        If Not Directory.Exists(_portfolioRoot) Then Return stamps
        Try
            For Each filePath In FileDoCli.ListChildFiles(_portfolioRoot, "provider-limits*.json")
                Dim name = System.IO.Path.GetFileName(filePath)
                stamps(name) = GetFileStamp(filePath)
            Next
        Catch
        End Try
        Return stamps
    End Function

    Private Function ReadProviderLimitsLocalSnapshot(
        reg As RegistryData,
        stopSnap As StopInfo,
        workers As List(Of WorkerInfo)) As ProviderLimitsSnapshot

        Dim snap As New ProviderLimitsSnapshot With {.ReadAt = DateTime.Now}
        Dim nowUtc = DateTimeOffset.UtcNow
        Dim agentStops As New Dictionary(Of String, String)(StringComparer.Ordinal)
        For Each ts In stopSnap.TargetStops
            If String.Equals(ts.Kind, "agent", StringComparison.Ordinal) Then agentStops(ts.Target) = ts.Level
        Next

        Dim liveByAgent As New Dictionary(Of String, List(Of String))(StringComparer.Ordinal)
        For Each w In workers
            If Not w.Alive OrElse String.IsNullOrWhiteSpace(w.Agent) Then Continue For
            Dim targets As List(Of String) = Nothing
            If Not liveByAgent.TryGetValue(w.Agent, targets) Then
                targets = New List(Of String)()
                liveByAgent(w.Agent) = targets
            End If
            Dim label = If(w.Repository <> "" AndAlso w.Ticket <> "", $"{w.Repository}:{w.Ticket}",
                           If(w.DrainCarry <> "", w.DrainCarry, $"slot {w.Slot}"))
            targets.Add(label)
        Next

        Dim weekly = ReadClaudeWeeklyCache()
        Dim byAgent As New Dictionary(Of String, ProviderPoolStatus)(StringComparer.Ordinal)
        Dim agentNames As New List(Of String)()
        Dim seen As New HashSet(Of String)(StringComparer.Ordinal)
        For Each n In reg.AgentOrder
            If seen.Add(n) Then agentNames.Add(n)
        Next
        For Each a In reg.Agents
            If seen.Add(a.Name) Then agentNames.Add(a.Name)
        Next
        For Each known In KnownProviderNames
            If seen.Add(known) Then agentNames.Add(known)
        Next

        Dim rawByName = reg.Agents.GroupBy(Function(a) a.Name, StringComparer.Ordinal).ToDictionary(Function(g) g.Key, Function(g) g.First(), StringComparer.Ordinal)
        For Each name In agentNames
            Dim meta = PortfolioState.GetKnownProviderMeta(name)
            Dim raw As AgentEntry = Nothing
            Dim hasRec = rawByName.TryGetValue(name, raw)
            Dim pool As New ProviderPoolStatus With {
                .ProviderId = meta.ProviderId,
                .ProviderLabel = meta.ProviderLabel,
                .Agent = name,
                .OrderPosition = reg.AgentOrder.IndexOf(name) + 1,
                .HasRecord = hasRec,
                .CostTier = If(hasRec, raw.CostTier, ""),
                .MaxParallel = If(hasRec, raw.MaxParallel, 1),
                .LimitPollMinutes = If(hasRec, raw.LimitPollMinutes, 30),
                .Ceiling = If(hasRec, raw.Ceiling, 100),
                .NoOpus = hasRec AndAlso raw.NoOpus,
                .ReservePercent = If(hasRec, raw.WeeklyReservePercent, 0),
                .ReserveMark = 100 - If(hasRec, raw.WeeklyReservePercent, 0)
            }

            Dim targets As List(Of String) = Nothing
            If liveByAgent.TryGetValue(name, targets) Then
                pool.LiveWorkers = targets.Count
                pool.ActiveTargets = targets
            End If

            Dim stopLevel As String = Nothing
            If agentStops.TryGetValue(name, stopLevel) Then
                pool.Stopped = True
                pool.StopLevel = stopLevel
            End If

            Dim holdFile = System.IO.Path.Combine(_portfolioRoot, "holds", name & ".json")
            If File.Exists(holdFile) Then
                Try
                    Using h = ReadJsonShared(holdFile)
                        If h IsNot Nothing AndAlso h.RootElement.ValueKind = JsonValueKind.Object Then
                            Dim hr = h.RootElement
                            Dim untilDt = ParseOptionalIso(Str(hr, "until"))
                            Dim writtenDt = ParseOptionalIso(Str(hr, "writtenAt"))
                            Dim resetSrc = Str(hr, "resetSource")
                            If resetSrc <> "log" AndAlso resetSrc <> "guessed" Then
                                resetSrc = If(untilDt.HasValue, "log", "guessed")
                            End If
                            If untilDt.HasValue AndAlso untilDt.Value > nowUtc Then
                                pool.Held = True
                                pool.HoldUntil = untilDt
                                pool.HoldKind = "resets"
                                pool.ResetSource = resetSrc
                                pool.HoldWrittenAt = writtenDt
                                pool.HoldPass = Str(hr, "pass")
                            ElseIf Not untilDt.HasValue AndAlso writtenDt.HasValue Then
                                Dim probeAt = writtenDt.Value.AddMinutes(pool.LimitPollMinutes)
                                If probeAt > nowUtc OrElse pool.LiveWorkers > 0 Then
                                    pool.Held = True
                                    pool.HoldUntil = probeAt
                                    pool.HoldKind = "probe"
                                    pool.ResetSource = resetSrc
                                    pool.HoldWrittenAt = writtenDt
                                    pool.HoldPass = Str(hr, "pass")
                                End If
                            End If
                        End If
                    End Using
                Catch
                End Try
            End If

            If String.Equals(name, "claude", StringComparison.Ordinal) AndAlso weekly.HasCache Then
                pool.WeeklyReadAt = weekly.ReadAt
                If weekly.Ok Then
                    pool.WeeklyUsed = weekly.Used
                    pool.WeeklyUntil = weekly.ResetsAt
                    If pool.ReservePercent > 0 AndAlso weekly.Used.HasValue AndAlso weekly.ResetsAt.HasValue AndAlso
                       weekly.Used.Value >= pool.ReserveMark AndAlso weekly.ResetsAt.Value > nowUtc Then
                        pool.ReserveBlocked = True
                    End If
                Else
                    pool.WeeklyUnread = True
                    pool.WeeklyWhy = weekly.Why
                End If
            End If

            byAgent(name) = pool
            snap.Pools.Add(pool)
        Next

        Populate24hAgentStats(byAgent, nowUtc)
        snap.Pools.Sort(Function(a, b)
                            Dim aOrd = If(a.OrderPosition > 0, a.OrderPosition, Integer.MaxValue)
                            Dim bOrd = If(b.OrderPosition > 0, b.OrderPosition, Integer.MaxValue)
                            Dim cmp = aOrd.CompareTo(bOrd)
                            If cmp <> 0 Then Return cmp
                            Return String.Compare(a.Agent, b.Agent, StringComparison.OrdinalIgnoreCase)
                        End Function)
        Return snap
    End Function

    Private Function ReadClaudeWeeklyCache() As (HasCache As Boolean, Ok As Boolean, Used As Double?, ResetsAt As DateTimeOffset?, ReadAt As DateTimeOffset?, Why As String)
        Dim cachePath = System.IO.Path.Combine(_portfolioRoot, "run", "claude-weekly.json")
        If Not File.Exists(cachePath) Then Return (False, False, Nothing, Nothing, Nothing, "")
        Try
            Using doc = ReadJsonShared(cachePath)
                If doc Is Nothing OrElse doc.RootElement.ValueKind <> JsonValueKind.Object Then
                    Return (False, False, Nothing, Nothing, Nothing, "")
                End If
                Dim r = doc.RootElement
                Dim ok = Bool(r, "ok", False)
                Dim why = Str(r, "why")
                Dim readUnix = CLng(Num(r, "readAtUnix", 0))
                Dim readAt As DateTimeOffset? = If(readUnix > 0, DateTimeOffset.FromUnixTimeSeconds(readUnix), CType(Nothing, DateTimeOffset?))
                Dim used As Double? = Nothing
                Dim resetsAt As DateTimeOffset? = Nothing
                If ok Then
                    used = Num(r, "used", 0)
                    Dim resetUnix = CLng(Num(r, "resetsAtUnix", 0))
                    If resetUnix > 0 Then resetsAt = DateTimeOffset.FromUnixTimeSeconds(resetUnix)
                End If
                Return (True, ok, used, resetsAt, readAt, why)
            End Using
        Catch
            Return (False, False, Nothing, Nothing, Nothing, "")
        End Try
    End Function

    Private Sub Populate24hAgentStats(byAgent As Dictionary(Of String, ProviderPoolStatus), nowUtc As DateTimeOffset)
        Dim runsFile = System.IO.Path.Combine(_portfolioRoot, "runs.jsonl")
        If Not File.Exists(runsFile) Then Return

        Dim stamp = GetFileStamp(runsFile)
        Dim minuteBucket = nowUtc.ToUnixTimeSeconds() \ 60L
        Dim cachedStats As Dictionary(Of String, (Passes As Integer, LimitHits As Integer, CostUsd As Double)) = Nothing

        SyncLock _syncRoot
            If _agent24hStatsCache IsNot Nothing AndAlso
               _agent24hStatsCache.Stamp = stamp AndAlso
               _agent24hStatsCache.MinuteBucket = minuteBucket Then
                cachedStats = _agent24hStatsCache.ByAgent
            End If
        End SyncLock

        If cachedStats Is Nothing Then
            cachedStats = New Dictionary(Of String, (Passes As Integer, LimitHits As Integer, CostUsd As Double))(StringComparer.Ordinal)
            Dim cutoff = nowUtc.AddHours(-24)
            Dim lines As String()
            Try
                lines = ReadTailLinesShared(runsFile, 256 * 1024)
            Catch
                Return
            End Try
            For Each raw In lines
                Dim line = raw.Trim()
                If line.Length = 0 Then Continue For
                Try
                    Using doc = JsonDocument.Parse(line)
                        Dim r = doc.RootElement
                        Dim agent = Str(r, "agent")
                        If agent = "" Then Continue For
                        Dim fin = ParseOptionalIso(Str(r, "finishedAt"))
                        If Not fin.HasValue OrElse fin.Value < cutoff Then Continue For
                        Dim cur As (Passes As Integer, LimitHits As Integer, CostUsd As Double) = (0, 0, 0.0)
                        cachedStats.TryGetValue(agent, cur)
                        cur.Passes += 1
                        If String.Equals(Str(r, "outcome"), "limit-hit", StringComparison.OrdinalIgnoreCase) Then
                            cur.LimitHits += 1
                        End If
                        Dim costEl As JsonElement
                        Dim costVal As Double
                        If r.TryGetProperty("costUsd", costEl) AndAlso costEl.ValueKind = JsonValueKind.Number AndAlso costEl.TryGetDouble(costVal) AndAlso costVal >= 0 Then
                            cur.CostUsd += costVal
                        End If
                        cachedStats(agent) = cur
                    End Using
                Catch
                End Try
            Next

            SyncLock _syncRoot
                _agent24hStatsCache = New Agent24hStatsCacheEntry With {
                    .Stamp = stamp,
                    .MinuteBucket = minuteBucket,
                    .ByAgent = cachedStats
                }
            End SyncLock
        End If

        For Each kv In cachedStats
            Dim pool As ProviderPoolStatus = Nothing
            If byAgent.TryGetValue(kv.Key, pool) Then
                pool.Passes24h += kv.Value.Passes
                pool.LimitHits24h += kv.Value.LimitHits
                pool.CostUsd24h += kv.Value.CostUsd
            End If
        Next
    End Sub

    Private Function ReadNightlySummary() As NightlyStateSummary
        Dim filePath = System.IO.Path.Combine(_portfolioRoot, "nightly.json")
        Dim summary As New NightlyStateSummary With {
            .Stamp = GetFileStamp(filePath),
            .UpdatedUtc = UtcNowIso()
        }
        If Not File.Exists(filePath) Then Return summary
        summary.Present = True
        Try
            Using doc = ReadJsonShared(filePath)
                If doc Is Nothing OrElse doc.RootElement.ValueKind <> JsonValueKind.Object Then
                    summary.ErrorReason = "nightly.json root is not a JSON object."
                    Return summary
                End If
                Dim root = doc.RootElement
                Dim watchedKeys As New HashSet(Of String)(StringComparer.Ordinal)
                Dim watchEl As JsonElement
                If root.TryGetProperty("watch", watchEl) AndAlso watchEl.ValueKind = JsonValueKind.Object Then
                    For Each prop In watchEl.EnumerateObject()
                        watchedKeys.Add(prop.Name)
                    Next
                End If
                Dim rowsEl As JsonElement
                If root.TryGetProperty("rows", rowsEl) AndAlso rowsEl.ValueKind = JsonValueKind.Object Then
                    For Each prop In rowsEl.EnumerateObject()
                        watchedKeys.Add(prop.Name)
                        summary.RowCount += 1
                        If prop.Value.ValueKind = JsonValueKind.Object Then
                            Dim state = Str(prop.Value, "state")
                            If Not String.Equals(state, "green", StringComparison.OrdinalIgnoreCase) Then
                                summary.NotGreenCount += 1
                            End If
                        End If
                    Next
                End If
                summary.WatchedCount = watchedKeys.Count
            End Using
        Catch ex As Exception
            summary.ErrorReason = $"nightly.json unreadable: {ex.Message}"
        End Try
        Return summary
    End Function

    Private Function ReadDailyWatchSummary() As DailyWatchSummary
        Dim runPath = System.IO.Path.Combine(_portfolioRoot, "daily-watch-run.json")
        Dim statePath = System.IO.Path.Combine(_portfolioRoot, "daily-watch-state.json")
        Dim targetPath = If(File.Exists(runPath), runPath, statePath)
        Dim summary As New DailyWatchSummary With {
            .Stamp = GetFileStamp(targetPath),
            .UpdatedUtc = UtcNowIso()
        }
        If Not File.Exists(targetPath) Then Return summary
        summary.Present = True
        Try
            Using doc = ReadJsonShared(targetPath)
                If doc Is Nothing OrElse doc.RootElement.ValueKind <> JsonValueKind.Object Then
                    summary.ErrorReason = $"{System.IO.Path.GetFileName(targetPath)} root is not a JSON object."
                    Return summary
                End If
                Dim root = doc.RootElement
                summary.Status = Str(root, "status")
                summary.FinishedAt = Str(root, "finishedAt")
                If summary.FinishedAt = "" Then summary.FinishedAt = Str(root, "checkedAt")
                summary.ReportPath = Str(root, "reportPath")

                Dim findings = 0
                Dim countsEl As JsonElement
                If root.TryGetProperty("counts", countsEl) AndAlso countsEl.ValueKind = JsonValueKind.Object Then
                    For Each prop In countsEl.EnumerateObject()
                        Dim v As Integer
                        If prop.Value.ValueKind = JsonValueKind.Number AndAlso prop.Value.TryGetInt32(v) Then
                            findings += v
                        End If
                    Next
                Else
                    findings = CInt(Num(root, "alertCount", 0))
                End If
                summary.FindingsCount = findings
            End Using
        Catch ex As Exception
            summary.ErrorReason = $"{System.IO.Path.GetFileName(targetPath)} unreadable: {ex.Message}"
        End Try
        Return summary
    End Function

    ' ---- per-repository helper readers (stamp-cached) ----

    Private Function ReadRepoProfileCached(repoPath As String) As RepoProfileData
        Dim profileFile = System.IO.Path.Combine(repoPath, ".sza-profile.json")
        Dim stamp = GetFileStamp(profileFile)
        SyncLock _syncRoot
            Dim hit As RepoProfileData = Nothing
            If _profileCache.TryGetValue(repoPath, hit) AndAlso hit.Stamp = stamp Then
                Return hit
            End If
        End SyncLock
        Dim loaded = ReadRepoProfile(repoPath)
        SyncLock _syncRoot
            _profileCache(repoPath) = loaded
        End SyncLock
        Return loaded
    End Function

    Private Function ReadCurrentReleaseMarkerCached(queuePath As String, ByRef errorReason As String) As String
        Dim stamp = GetFileStamp(queuePath)
        SyncLock _syncRoot
            Dim hit As CurrentReleaseCacheEntry = Nothing
            If _currentReleaseCache.TryGetValue(queuePath, hit) AndAlso hit.Stamp = stamp Then
                errorReason = hit.ErrorReason
                Return hit.Value
            End If
        End SyncLock
        Dim err = ""
        Dim val = ReadCurrentReleaseMarker(queuePath, err)
        SyncLock _syncRoot
            _currentReleaseCache(queuePath) = New CurrentReleaseCacheEntry With {
                .Stamp = stamp,
                .Value = val,
                .ErrorReason = err
            }
        End SyncLock
        errorReason = err
        Return val
    End Function

    Private Function ReadReleasePrepStateCached(specsDir As String) As (Open As Boolean, Phase As String, Warning As String)
        If String.IsNullOrWhiteSpace(specsDir) Then Return (False, "", "")
        Dim statePath = System.IO.Path.Combine(specsDir, "release-prep.json")
        Dim stamp = GetFileStamp(statePath)
        SyncLock _syncRoot
            Dim hit As ReleasePrepCacheEntry = Nothing
            If _releasePrepCache.TryGetValue(specsDir, hit) AndAlso hit.Stamp = stamp Then
                Return (hit.Open, hit.Phase, hit.Warning)
            End If
        End SyncLock
        Dim loaded = ReadReleasePrepState(specsDir)
        SyncLock _syncRoot
            _releasePrepCache(specsDir) = New ReleasePrepCacheEntry With {
                .Stamp = stamp,
                .Open = loaded.Open,
                .Phase = loaded.Phase,
                .Warning = loaded.Warning
            }
        End SyncLock
        Return loaded
    End Function

    Private Function ReadRepoLedgerCached(
        ledgerPath As String,
        ByRef errorReason As String,
        ByRef specFiles As Dictionary(Of String, String)) As RepoLedgerSummary

        Dim stamp = GetFileStamp(ledgerPath)
        SyncLock _syncRoot
            Dim hit As LedgerCacheEntry = Nothing
            If _ledgerCache.TryGetValue(ledgerPath, hit) AndAlso hit.Stamp = stamp Then
                errorReason = hit.ErrorReason
                specFiles = hit.SpecFiles
                Return hit.Summary.Clone()
            End If
        End SyncLock

        Dim err = ""
        Dim parsedSpecs As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
        Dim summary = ReadRepoLedgerSummaryWithSpecs(ledgerPath, err, parsedSpecs)
        SyncLock _syncRoot
            _ledgerCache(ledgerPath) = New LedgerCacheEntry With {
                .Stamp = stamp,
                .Summary = summary.Clone(),
                .SpecFiles = parsedSpecs,
                .ErrorReason = err
            }
        End SyncLock
        errorReason = err
        specFiles = parsedSpecs
        Return summary
    End Function

    Private Function ReadRepoReleaseSummaryCached(releasesDir As String, ByRef errorReason As String) As RepoReleaseSummary
        If String.IsNullOrWhiteSpace(releasesDir) Then
            errorReason = ""
            Return New RepoReleaseSummary()
        End If
        Dim channelsPath = System.IO.Path.Combine(releasesDir, "channels.json")
        Dim buildsPath = System.IO.Path.Combine(releasesDir, "builds.json")
        Dim historyPath = System.IO.Path.Combine(releasesDir, "history.jsonl")
        Dim stamp = String.Join("|", GetFileStamp(channelsPath), GetFileStamp(buildsPath), GetFileStamp(historyPath))
        SyncLock _syncRoot
            Dim hit As RepoReleasesCacheEntry = Nothing
            If _repoReleasesCache.TryGetValue(releasesDir, hit) AndAlso hit.Stamp = stamp Then
                errorReason = hit.ErrorReason
                Return hit.Summary.Clone()
            End If
        End SyncLock
        Dim err = ""
        Dim summary = ReadRepoReleaseSummary(releasesDir, err)
        SyncLock _syncRoot
            _repoReleasesCache(releasesDir) = New RepoReleasesCacheEntry With {
                .Stamp = stamp,
                .Summary = summary.Clone(),
                .ErrorReason = err
            }
        End SyncLock
        errorReason = err
        Return summary
    End Function

    Private Shared Function ReadRepoProfile(repoPath As String) As RepoProfileData
        Dim profileFile = System.IO.Path.Combine(repoPath, ".sza-profile.json")
        Dim prof As New RepoProfileData With {
            .ProfilePath = profileFile,
            .Stamp = GetFileStamp(profileFile)
        }
        If Not File.Exists(profileFile) Then Return prof

        Try
            Using doc = ReadJsonShared(profileFile)
                If doc Is Nothing OrElse doc.RootElement.ValueKind <> JsonValueKind.Object Then
                    prof.ErrorReason = ".sza-profile.json root is not a JSON object."
                    Return prof
                End If
                Dim root = doc.RootElement
                Dim pathsEl As JsonElement
                If root.TryGetProperty("paths", pathsEl) AndAlso pathsEl.ValueKind = JsonValueKind.Object Then
                    Dim rq = Str(pathsEl, "releaseQueue")
                    Dim j = Str(pathsEl, "journal")
                    Dim ja = Str(pathsEl, "journalArchive")
                    Dim sd = Str(pathsEl, "specsDir")
                    Dim sa = Str(pathsEl, "specArchiveDir")
                    Dim rd = Str(pathsEl, "releasesDir")
                    Dim qr = Str(pathsEl, "queueRunsDir")
                    If Not String.IsNullOrWhiteSpace(rq) Then prof.ReleaseQueue = rq
                    If Not String.IsNullOrWhiteSpace(j) Then prof.Journal = j
                    If Not String.IsNullOrWhiteSpace(ja) Then prof.JournalArchive = ja
                    If Not String.IsNullOrWhiteSpace(sd) Then prof.SpecsDir = sd
                    If Not String.IsNullOrWhiteSpace(sa) Then prof.SpecArchiveDir = sa
                    If Not String.IsNullOrWhiteSpace(rd) Then prof.ReleasesDir = rd
                    If Not String.IsNullOrWhiteSpace(qr) Then prof.QueueRunsDir = qr
                End If
                Dim runnerEl As JsonElement
                If root.TryGetProperty("runner", runnerEl) AndAlso runnerEl.ValueKind = JsonValueKind.Object Then
                    Dim t = CInt(Num(runnerEl, "idleRunThreshold", 2))
                    If t >= 1 Then prof.IdleThreshold = t
                    Dim listed As JsonElement
                    If runnerEl.TryGetProperty("idleOutcomes", listed) AndAlso listed.ValueKind = JsonValueKind.Array Then
                        Dim names = listed.EnumerateArray().Select(Function(x) If(x.ValueKind = JsonValueKind.String, x.GetString(), x.GetRawText())).ToArray()
                        If names.Length > 0 Then prof.IdleOutcomes = names
                    End If
                End If
            End Using
        Catch ex As Exception
            prof.ErrorReason = $".sza-profile.json unreadable: {ex.Message}"
        End Try
        Return prof
    End Function

    Private Shared Function ReadCurrentReleaseMarker(queuePath As String, ByRef errorReason As String) As String
        errorReason = ""
        If String.IsNullOrWhiteSpace(queuePath) OrElse Not File.Exists(queuePath) Then Return ""
        Try
            Using fs = OpenSharedRead(queuePath), sr As New StreamReader(fs, Encoding.UTF8, True)
                For i = 1 To 60
                    Dim line = sr.ReadLine()
                    If line Is Nothing Then Exit For
                    Dim m = ReleaseMarkerPattern.Match(line)
                    If m.Success Then Return m.Groups(1).Value
                Next
            End Using
        Catch ex As Exception
            errorReason = $"Queue file unreadable: {ex.Message}"
        End Try
        Return ""
    End Function

    Private Shared Function ReadReleasePrepState(specsDir As String) As (Open As Boolean, Phase As String, Warning As String)
        If String.IsNullOrWhiteSpace(specsDir) Then Return (False, "", "")
        Dim statePath = System.IO.Path.Combine(specsDir, "release-prep.json")
        If Not File.Exists(statePath) Then Return (False, "", "")
        Try
            Using doc = ReadJsonShared(statePath)
                If doc Is Nothing OrElse doc.RootElement.ValueKind <> JsonValueKind.Object Then
                    Return (False, "", $"release-prep.json unreadable: root value is not a JSON object")
                End If
                Dim openEl As JsonElement
                If Not doc.RootElement.TryGetProperty("open", openEl) OrElse (openEl.ValueKind <> JsonValueKind.True AndAlso openEl.ValueKind <> JsonValueKind.False) Then
                    Return (False, "", "release-prep.json unreadable: 'open' must be a boolean")
                End If
                If openEl.ValueKind = JsonValueKind.True Then
                    Dim phase = Str(doc.RootElement, "phase").Trim().ToLowerInvariant()
                    If Not ReleasePrepPhases.Contains(phase) Then
                        Return (False, "", $"release-prep.json unreadable: unknown or missing phase '{phase}'")
                    End If
                    Return (True, phase, "")
                End If
                Return (False, "", "")
            End Using
        Catch ex As Exception
            Return (False, "", $"release-prep.json unreadable: {ex.Message}")
        End Try
    End Function

    Private Shared Function ReadRepoLedgerSummaryWithSpecs(
        ledgerPath As String,
        ByRef errorReason As String,
        specFiles As Dictionary(Of String, String)) As RepoLedgerSummary

        errorReason = ""
        Dim summary As New RepoLedgerSummary With {.Stamp = GetFileStamp(ledgerPath)}
        If String.IsNullOrWhiteSpace(ledgerPath) OrElse Not File.Exists(ledgerPath) Then Return summary
        summary.Present = True

        Dim text As String
        Try
            text = ReadAllTextShared(ledgerPath)
        Catch ex As Exception
            errorReason = $"Ledger unreadable: {ex.Message}"
            Return summary
        End Try

        For Each raw In text.Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries)
            Dim line = raw.Trim()
            If line.Length = 0 Then Continue For
            Try
                Using doc = JsonDocument.Parse(line)
                    If doc.RootElement.ValueKind <> JsonValueKind.Object Then
                        summary.CorruptLineCount += 1
                        Continue For
                    End If
                    Dim root = doc.RootElement
                    summary.TotalTickets += 1
                    Dim status = Str(root, "status")
                    If status = "" Then status = "Unknown"
                    Dim prev As Integer = 0
                    summary.StatusCounts.TryGetValue(status, prev)
                    summary.StatusCounts(status) = prev + 1
                    Dim updated = Str(root, "updated")
                    If String.CompareOrdinal(updated, summary.LatestUpdated) > 0 Then
                        summary.LatestUpdated = updated
                    End If
                    If specFiles IsNot Nothing Then
                        Dim id = Str(root, "id")
                        If id <> "" Then specFiles(id) = Str(root, "file")
                    End If
                End Using
            Catch
                summary.CorruptLineCount += 1
            End Try
        Next
        Return summary
    End Function

    Private Shared Function ReadRepoReleaseSummary(releasesDir As String, ByRef errorReason As String) As RepoReleaseSummary
        errorReason = ""
        Dim summary As New RepoReleaseSummary()
        If String.IsNullOrWhiteSpace(releasesDir) OrElse Not Directory.Exists(releasesDir) Then Return summary

        Dim channelsPath = System.IO.Path.Combine(releasesDir, "channels.json")
        Dim buildsPath = System.IO.Path.Combine(releasesDir, "builds.json")
        Dim historyPath = System.IO.Path.Combine(releasesDir, "history.jsonl")
        summary.Stamp = String.Join("|", GetFileStamp(channelsPath), GetFileStamp(buildsPath), GetFileStamp(historyPath))
        summary.HasLedger = File.Exists(channelsPath) OrElse File.Exists(buildsPath) OrElse File.Exists(historyPath)
        If Not summary.HasLedger Then Return summary

        Dim errs As New List(Of String)()
        If File.Exists(channelsPath) Then
            Try
                Using doc = ReadJsonShared(channelsPath)
                    If doc IsNot Nothing Then
                        If doc.RootElement.ValueKind = JsonValueKind.Array Then
                            summary.ChannelCount = doc.RootElement.GetArrayLength()
                        ElseIf doc.RootElement.ValueKind = JsonValueKind.Object Then
                            Dim itemsEl As JsonElement
                            If doc.RootElement.TryGetProperty("channels", itemsEl) AndAlso itemsEl.ValueKind = JsonValueKind.Array Then
                                summary.ChannelCount = itemsEl.GetArrayLength()
                            End If
                        End If
                    End If
                End Using
            Catch ex As Exception
                errs.Add($"channels.json unreadable: {ex.Message}")
            End Try
        End If

        If File.Exists(buildsPath) Then
            Try
                Using doc = ReadJsonShared(buildsPath)
                    If doc IsNot Nothing Then
                        Dim arr As JsonElement
                        Dim hasArr = False
                        If doc.RootElement.ValueKind = JsonValueKind.Array Then
                            arr = doc.RootElement
                            hasArr = True
                        ElseIf doc.RootElement.ValueKind = JsonValueKind.Object AndAlso doc.RootElement.TryGetProperty("builds", arr) AndAlso arr.ValueKind = JsonValueKind.Array Then
                            hasArr = True
                        End If
                        If hasArr Then
                            summary.BuildCount = arr.GetArrayLength()
                            Dim bestAt = ""
                            For Each item In arr.EnumerateArray()
                                Dim builtAt = Str(item, "builtAt")
                                If String.CompareOrdinal(builtAt, bestAt) >= 0 Then
                                    bestAt = builtAt
                                    summary.LastBuildAt = builtAt
                                    summary.LastBuildVersion = Str(item, "version")
                                    summary.LastBuildKind = Str(item, "kind")
                                End If
                            Next
                        End If
                    End If
                End Using
            Catch ex As Exception
                errs.Add($"builds.json unreadable: {ex.Message}")
            End Try
        End If

        If errs.Count > 0 Then errorReason = String.Join("; ", errs)
        Return summary
    End Function

    Private Function ReadRepoIdleHeldIds(
        repoPath As String,
        queueRunsDir As String,
        ledgerPath As String,
        threshold As Integer,
        configuredOutcomes As String(),
        Optional cachedSpecFiles As Dictionary(Of String, String) = Nothing) As HashSet(Of String)

        Dim result As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        If String.IsNullOrWhiteSpace(queueRunsDir) OrElse Not Directory.Exists(queueRunsDir) Then Return result

        Dim outcomes As String() = If(configuredOutcomes, IdleDefaultOutcomes)
        If outcomes.Intersect(IdleUnmovedSpellings).Any() Then outcomes = outcomes.Union(IdleUnmovedSpellings).ToArray()
        If outcomes.Contains(IdleCeilingKin(0)) Then outcomes = outcomes.Union(IdleCeilingKin).ToArray()

        Dim files As String()
        Try
            files = FileDoCli.ListChildFiles(queueRunsDir, "runs-*.jsonl").OrderBy(Function(f) f, StringComparer.OrdinalIgnoreCase).ToArray()
        Catch
            Return result
        End Try
        If files.Length = 0 Then Return result

        Dim sig As New StringBuilder()
        sig.Append(queueRunsDir).Append("#"c).Append(threshold).Append("#"c).Append(String.Join(",", outcomes))
        For Each f In files
            sig.Append("|"c).Append(GetFileStamp(f))
        Next
        Dim signature = sig.ToString()

        Dim series As IdleSeriesCacheEntry = Nothing
        SyncLock _idleCache
            Dim hit As IdleSeriesCacheEntry = Nothing
            If _idleCache.TryGetValue(repoPath, hit) AndAlso hit.Signature = signature Then series = hit
        End SyncLock

        If series Is Nothing Then
            series = New IdleSeriesCacheEntry With {.Signature = signature}
            Dim byId As New Dictionary(Of String, List(Of IdleRunRecord))(StringComparer.OrdinalIgnoreCase)
            For Each f In files
                Dim lines As String()
                Try
                    lines = ReadAllTextShared(f).Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries)
                Catch
                    Continue For
                End Try
                For Each line In lines
                    Try
                        Using doc = JsonDocument.Parse(line)
                            Dim id = Str(doc.RootElement, "id")
                            If String.IsNullOrWhiteSpace(id) Then Continue For
                            Dim at = DateTime.MinValue
                            If Not DateTime.TryParse(Str(doc.RootElement, "finishedAt"), CultureInfo.InvariantCulture, DateTimeStyles.None, at) Then at = DateTime.MinValue
                            Dim runs As List(Of IdleRunRecord) = Nothing
                            If Not byId.TryGetValue(id, runs) Then
                                runs = New List(Of IdleRunRecord)()
                                byId(id) = runs
                            End If
                            Dim advanced = Bool(doc.RootElement, "moved", False) OrElse Bool(doc.RootElement, "progressed", False)
                            runs.Add(New IdleRunRecord With {
                                .At = at,
                                .Moved = advanced,
                                .Outcome = Str(doc.RootElement, "outcome"),
                                .StatusBefore = Str(doc.RootElement, "statusBefore"),
                                .StatusAfter = Str(doc.RootElement, "statusAfter")
                            })
                        End Using
                    Catch
                    End Try
                Next
            Next

            For Each kv In byId
                Dim ordered = kv.Value.OrderBy(Function(x) x.At).ToList()
                Dim count = 0
                Dim newest = DateTime.MinValue
                For i = ordered.Count - 1 To 0 Step -1
                    Dim run = ordered(i)
                    If run.Moved Then
                        If Not IdleParkedStatuses.Contains(run.StatusAfter, StringComparer.OrdinalIgnoreCase) Then Exit For
                        Dim repeatPark = False
                        For j = i - 1 To Math.Max(0, i - 3) Step -1
                            Dim prior = ordered(j)
                            If String.Equals(prior.StatusBefore, run.StatusAfter, StringComparison.OrdinalIgnoreCase) OrElse
                               String.Equals(prior.StatusAfter, run.StatusAfter, StringComparison.OrdinalIgnoreCase) Then
                                repeatPark = True
                                Exit For
                            End If
                        Next
                        If Not repeatPark Then Exit For
                    Else
                        If IdleNeutralOutcomes.Contains(run.Outcome, StringComparer.OrdinalIgnoreCase) Then Continue For
                        If Not outcomes.Contains(run.Outcome, StringComparer.OrdinalIgnoreCase) Then Exit For
                    End If
                    If count = 0 Then newest = run.At
                    count += 1
                Next
                If count >= threshold Then series.Held(kv.Key) = newest
            Next

            SyncLock _idleCache
                _idleCache(repoPath) = series
            End SyncLock
        End If

        If series.Held.Count = 0 Then Return result
        Dim specFiles = If(cachedSpecFiles, ReadLedgerSpecFiles(ledgerPath))
        For Each kv In series.Held
            Dim specFile As String = Nothing
            specFiles.TryGetValue(kv.Key, specFile)
            If Not IsIdleLifted(repoPath, specFile, kv.Value) Then result.Add(kv.Key)
        Next
        Return result
    End Function

    Private Shared Function ReadLedgerSpecFiles(ledgerPath As String) As Dictionary(Of String, String)
        Dim map As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
        If String.IsNullOrWhiteSpace(ledgerPath) OrElse Not File.Exists(ledgerPath) Then Return map
        Try
            For Each line In ReadAllTextShared(ledgerPath).Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries)
                Try
                    Using row = JsonDocument.Parse(line)
                        Dim id = Str(row.RootElement, "id")
                        If id <> "" Then map(id) = Str(row.RootElement, "file")
                    End Using
                Catch
                End Try
            Next
        Catch
        End Try
        Return map
    End Function

    Private Shared Function IsIdleLifted(repoPath As String, specFile As String, finished As DateTime) As Boolean
        If finished = DateTime.MinValue OrElse String.IsNullOrWhiteSpace(specFile) Then Return False
        Try
            Dim fullPath = ResolveRepoFile(repoPath, specFile)
            Return File.Exists(fullPath) AndAlso File.GetLastWriteTime(fullPath) > finished.AddSeconds(IdleLiftGraceSeconds)
        Catch
            Return False
        End Try
    End Function

    ' ---- utilities ----

    Private Sub RaiseDeltaEmitted(evt As DaemonEvent)
        If evt Is Nothing Then Return
        RaiseEvent DeltaEmitted(Me, evt)
    End Sub

    Private Function ResolvePortfolioQueuePath(overridePath As String) As String
        If Not String.IsNullOrWhiteSpace(overridePath) Then
            Return If(System.IO.Path.IsPathFullyQualified(overridePath),
                System.IO.Path.GetFullPath(overridePath),
                System.IO.Path.GetFullPath(System.IO.Path.Combine(_portfolioRoot, overridePath)))
        End If
        Return System.IO.Path.Combine(_portfolioRoot, "PORTFOLIO_QUEUE.md")
    End Function

    Private Shared Function ResolveRepoFile(repoPath As String, relativeOrFull As String) As String
        If String.IsNullOrWhiteSpace(repoPath) OrElse String.IsNullOrWhiteSpace(relativeOrFull) Then Return ""
        If System.IO.Path.IsPathFullyQualified(relativeOrFull) Then Return System.IO.Path.GetFullPath(relativeOrFull)
        Return System.IO.Path.GetFullPath(System.IO.Path.Combine(repoPath, relativeOrFull.Replace("/"c, System.IO.Path.DirectorySeparatorChar)))
    End Function

    Private Shared Function GetFileStamp(filePath As String) As String
        If String.IsNullOrWhiteSpace(filePath) Then Return "none"
        Try
            Dim info As New FileInfo(filePath)
            If Not info.Exists Then Return "missing|" & filePath
            Return String.Concat(filePath, "|", info.Length.ToString(CultureInfo.InvariantCulture), ":", info.LastWriteTimeUtc.Ticks.ToString(CultureInfo.InvariantCulture))
        Catch
            Return "err|" & filePath
        End Try
    End Function

    Private Shared Function IsStateOwnerAlive(pid As Integer, startedAt As String) As Boolean
        If pid <= 0 Then Return False
        Try
            Using p = Process.GetProcessById(pid)
                If p.HasExited Then Return False
                If String.IsNullOrWhiteSpace(startedAt) Then Return True
                Return p.StartTime.ToUniversalTime().ToString("o", CultureInfo.InvariantCulture) = startedAt
            End Using
        Catch
            Return False
        End Try
    End Function

    Private Shared Function ComputeAgentCeiling(agentEl As JsonElement, noOpus As Boolean) As Integer
        Dim routesEl As JsonElement
        If Not agentEl.TryGetProperty("routes", routesEl) OrElse routesEl.ValueKind <> JsonValueKind.Array Then Return 100
        Dim total = 0
        Dim hasKept = False
        Dim lastMax = 100
        For Each row In routesEl.EnumerateArray()
            total += 1
            If noOpus AndAlso Str(row, "model").IndexOf("opus", StringComparison.OrdinalIgnoreCase) >= 0 Then Continue For
            hasKept = True
            lastMax = CInt(Num(row, "max", 100))
        Next
        If total = 0 Then Return 100
        If Not hasKept Then Return -1
        Return lastMax
    End Function

    Private Shared Function ParseOptionalIso(text As String) As DateTimeOffset?
        If String.IsNullOrWhiteSpace(text) Then Return Nothing
        Dim parsed As DateTimeOffset
        If DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, parsed) Then
            Return parsed
        End If
        Return Nothing
    End Function

    Private Shared Function UtcNowIso() As String
        Return DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
    End Function

    Private Shared Function Str(e As JsonElement, name As String) As String
        Dim v As JsonElement
        If e.ValueKind <> JsonValueKind.Object OrElse Not e.TryGetProperty(name, v) Then Return ""
        Select Case v.ValueKind
            Case JsonValueKind.String : Return If(v.GetString(), "")
            Case JsonValueKind.Null, JsonValueKind.Undefined : Return ""
            Case Else : Return v.GetRawText()
        End Select
    End Function

    Private Shared Function Bool(e As JsonElement, name As String, def As Boolean) As Boolean
        Dim v As JsonElement
        If e.ValueKind <> JsonValueKind.Object OrElse Not e.TryGetProperty(name, v) Then Return def
        If v.ValueKind = JsonValueKind.True Then Return True
        If v.ValueKind = JsonValueKind.False Then Return False
        Return def
    End Function

    Private Shared Function Num(e As JsonElement, name As String, def As Double) As Double
        Dim v As JsonElement
        If e.ValueKind <> JsonValueKind.Object OrElse Not e.TryGetProperty(name, v) Then Return def
        Dim d As Double
        If v.ValueKind = JsonValueKind.Number AndAlso v.TryGetDouble(d) Then Return d
        Return def
    End Function

    Private Shared Function BuildRegistrySignature(reg As RegistryData) As String
        Dim repoPart = String.Join(";", reg.Repos.Select(Function(r) $"{r.Key}:{r.RepoPath}:{r.Enabled}:{r.Role}:{r.Rank}:{r.RegistryHold}:{r.MaxWorkers}:{r.Concurrent}:{r.PermissionMode}"))
        Dim agentPart = String.Join(";", reg.Agents.Select(Function(a) $"{a.Name}:{a.CostTier}:{a.MaxParallel}:{a.LimitPollMinutes}:{a.WeeklyReservePercent}:{a.NoOpus}:{a.Ceiling}"))
        Return String.Join("|", reg.Stamp, reg.QueueOrder, reg.PortfolioQueueOverride, reg.DefaultPermissionMode, String.Join(",", reg.AgentOrder), repoPart, agentPart, reg.ErrorReason)
    End Function

    Private Shared Function BuildQueueSignature(queueSnap As QueueSnapshot) As String
        Dim active = String.Join(";", queueSnap.Rows.Select(Function(r) $"{r.Package}:{r.Target}:{r.Status}"))
        Dim held = String.Join(";", queueSnap.Held.Select(Function(r) $"{r.Package}:{r.Target}:{r.Status}"))
        Return String.Join("|", queueSnap.Present, queueSnap.Stamp, active, held)
    End Function

    Private Shared Function BuildStopSignature(stopSnap As StopInfo) As String
        Dim targets = String.Join(";", stopSnap.TargetStops.Select(Function(t) $"{t.Kind}:{t.Target}:{t.Level}"))
        Return String.Join("|", stopSnap.Present, stopSnap.Level, stopSnap.Paused, targets)
    End Function

    Private Shared Function BuildWorkersSignature(workers As List(Of WorkerInfo)) As String
        ' Minute-level SeenMinutes prevents second-precision heartbeats from broadcasting redundant workers.delta events.
        Return String.Join(";", workers.Select(Function(w) $"{w.Slot}:{w.Pid}:{w.Alive}:{w.Repository}:{w.Ticket}:{w.Title}:{w.Agent}:{w.Model}:{w.DrainCarry}:{w.PinnedRepo}:{w.StrictRepo}:{w.WorkMode}:{w.Since}:{w.SeenMinutes}"))
    End Function

    Private Shared Function BuildLiveWorkersByAgentSignature(workers As List(Of WorkerInfo)) As String
        Return String.Join(";", workers.Where(Function(w) w.Alive AndAlso Not String.IsNullOrWhiteSpace(w.Agent)) _
            .OrderBy(Function(w) w.Agent, StringComparer.Ordinal) _
            .ThenBy(Function(w) w.Slot) _
            .Select(Function(w) $"{w.Agent}:{w.Slot}:{w.Repository}:{w.Ticket}:{w.DrainCarry}"))
    End Function

    Private Shared Function BuildPassesSignature(passes As List(Of PassInfo)) As String
        Return String.Join(";", passes.Select(Function(p) $"{p.Run}:{p.Pass}:{p.Repo}:{p.Id}:{p.Outcome}:{p.StatusAfter}:{p.Moved}:{p.FinishedAt}"))
    End Function

    Private Shared Function BuildProviderLimitsSignature(limits As ProviderLimitsSnapshot, files As Dictionary(Of String, String)) As String
        Dim pools = String.Join(";", limits.Pools.Select(Function(p) $"{p.Agent}:{p.Held}:{p.HoldKind}:{p.HoldUntil}:{p.Stopped}:{p.LiveWorkers}:{p.ReserveBlocked}:{p.WeeklyUsed}:{p.Passes24h}:{p.LimitHits24h}"))
        Dim filePart = String.Join(";", files.OrderBy(Function(kv) kv.Key, StringComparer.OrdinalIgnoreCase).Select(Function(kv) $"{kv.Key}={kv.Value}"))
        Return String.Join("|", pools, filePart)
    End Function

    Private Shared Function BuildRepoSignature(summary As RepoLiveSummary) As String
        Dim r = summary.Repo
        Dim statuses = String.Join(",", summary.Ledger.StatusCounts.OrderBy(Function(kv) kv.Key, StringComparer.Ordinal).Select(Function(kv) $"{kv.Key}={kv.Value}"))
        Return String.Join("|",
            r.Key, r.Path, r.Enabled, r.IsHeld, r.Rank, r.QueuedRows, r.RunnableRows, r.IdleRows,
            r.CurrentRelease, r.ReleasePrepOpen, r.ReleasePrepPhase, r.ReleasePrepWarning,
            summary.ProfileStamp, summary.QueueStamp,
            summary.Ledger.Present, summary.Ledger.Stamp, summary.Ledger.TotalTickets, summary.Ledger.CorruptLineCount, statuses,
            summary.Releases.HasLedger, summary.Releases.Stamp, summary.Releases.ChannelCount, summary.Releases.BuildCount, summary.Releases.LastBuildVersion,
            summary.Health.State, summary.Health.Reason)
    End Function
End Class
