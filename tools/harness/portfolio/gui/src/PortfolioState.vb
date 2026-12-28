Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Linq
Imports System.Text.Json
Imports System.Text.RegularExpressions

Public Class RepoInfo
    Public Property Key As String = ""
    Public Property Path As String = ""
    Public Property Enabled As Boolean = False
    Public Property Role As String = "product"
    Public Property PermissionMode As String = ""
    Public Property MaxWorkers As Integer = 1
    Public Property Concurrent As Boolean = False
    ' The project order (TASK-FLOW rule 41): rank ascending, equal ranks in array order.
    Public Property Rank As Long = 100
    Public Property Index As Integer
    ' The registry's own hold flag (TASK-FLOW rule 41), and a bare key under the queue file's hold heading.
    Public Property RegistryHold As Boolean = False
    Public Property QueueHold As Boolean = False
    ' Current sequential release number in preparation (current-next-release from paths.releaseQueue).
    Public Property CurrentRelease As String = ""
    ' Per-repository release preparation state (<specsDir>/release-prep.json, TASK-FLOW 0.82 section 57, CANONR-0709).
    Public Property ReleasePrepOpen As Boolean = False
    Public Property ReleasePrepPhase As String = ""
    Public Property ReleasePrepWarning As String = ""
    ' Finishing release-chain summary when ReleasePrepOpen is True (TASK-FLOW 0.87 section 62, CANONR-0684).
    Public Property FinishingChainCount As Integer = 0
    Public Property FinishingChainSummary As String = ""
    ' Active rows of this repository in PORTFOLIO_QUEUE.md, '--' included.
    Public Property QueuedRows As Integer = 0
    ' Of those, the ticket rows the runner would take (PortfolioState.IsRunnable); 0 for a repository it does not
    ' work (disabled or held).
    Public Property RunnableRows As Integer = 0
    ' Runnable-status rows the pickers pass over for their idle series (PortfolioState.GetIdleHeldIds).
    Public Property IdleRows As Integer = 0
    Public Property IdleIds As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

    Public ReadOnly Property IsHeld As Boolean
        Get
            Return RegistryHold OrElse QueueHold
        End Get
    End Property
End Class

Public Class WorkerInfo
    Public Property Slot As Integer
    Public Property Pid As Integer
    Public Property StartedAt As String = ""
    Public Property Repository As String = ""
    Public Property Ticket As String = ""
    Public Property Title As String = ""
    Public Property Agent As String = ""
    Public Property Model As String = ""
    Public Property DrainCarry As String = ""
    Public Property PinnedRepo As String = ""
    Public Property StrictRepo As Boolean = False
    Public Property WorkMode As String = ""
    Public Property Since As String = ""
    Public Property Seen As String = ""
    Public Property SeenMinutes As Integer? = Nothing
    Public Property LastSeenText As String = ""
    Public Property Alive As Boolean
    Public Property Elapsed As String = ""
End Class

Public Class PassInfo
    Public Property Run As String = ""
    Public Property Pass As String = ""
    Public Property Repo As String = ""
    Public Property Id As String = ""
    Public Property Agent As String = ""
    Public Property Model As String = ""
    Public Property Complexity As String = ""
    Public Property StatusBefore As String = ""
    Public Property StatusAfter As String = ""
    Public Property Moved As Boolean
    Public Property Outcome As String = ""
    Public Property ExitCode As Integer
    Public Property Seconds As Double
    Public Property CostUsd As Double? = Nothing
    Public Property FinishedAt As String = ""
End Class

Public Class TargetStopInfo
    Public Property Kind As String = ""
    Public Property Target As String = ""
    Public Property Level As String = "pass"
End Class

Public Class StopInfo
    Public Property Present As Boolean = False
    Public Property Level As String = ""
    Public Property Paused As Boolean = False
    Public Property TargetStops As New List(Of TargetStopInfo)()

    Public Function TargetSummary() As String
        If TargetStops.Count = 0 Then Return ""
        Return String.Join(", ", TargetStops.Select(Function(t) $"{t.Kind} {t.Target} ({t.Level})"))
    End Function
End Class

Public Class PortfolioNightlySummary
    Public Property Present As Boolean = False
    Public Property Stamp As String = ""
    Public Property WatchedCount As Integer = 0
    Public Property GreenCount As Integer = 0
    Public Property RedCount As Integer = 0
    Public Property StaleCount As Integer = 0
    Public Property RedRepos As New List(Of String)()
    Public Property StaleRepos As New List(Of String)()
    Public Property ErrorReason As String = ""

    Public ReadOnly Property HasRed As Boolean
        Get
            Return RedCount > 0
        End Get
    End Property
End Class

Public Class PortfolioHealthBadgeSummary
    Public Property Stamp As String = ""
    Public Property RedNightlyCount As Integer = 0
    Public Property RedNightlyRepos As New List(Of String)()
    Public Property StaleNightlyCount As Integer = 0
    Public Property ActiveStoreCrashCount As Integer = 0
    Public Property ActiveUnrepliedReviewCount As Integer = 0
    Public Property IsDailyWatchOverdue As Boolean = False
    Public Property DailyWatchOverdueHours As Integer = 0
    Public Property StuckExternalWaitCount As Integer = 0
    Public Property SnoozedCount As Integer = 0
    Public Property UnreadableSourceCount As Integer = 0

    Public ReadOnly Property OverdueDailyWatchCount As Integer
        Get
            Return If(IsDailyWatchOverdue, 1, 0)
        End Get
    End Property

    Public ReadOnly Property PrimaryActionableCount As Integer
        Get
            Return RedNightlyCount + ActiveStoreCrashCount + ActiveUnrepliedReviewCount + OverdueDailyWatchCount
        End Get
    End Property

    Public ReadOnly Property HasPrimaryActionable As Boolean
        Get
            Return PrimaryActionableCount > 0
        End Get
    End Property
End Class

Public Class ProviderLimitHoldInfo
    Public Property Provider As String = ""
    Public Property HoldKind As String = ""
    Public Property UntilUtc As DateTimeOffset? = Nothing
    Public Property WrittenAtUtc As DateTimeOffset? = Nothing
    Public Property ResetSource As String = ""
    Public Property Summary As String = ""
End Class

Public Class QueueRow
    ' A numbered heading's value; -1 before the first heading; Long.MaxValue under '--'.
    Public Property Package As Long
    Public Property Repo As String = ""
    ' Nothing for a head row ('<repo>' or '<repo>:*').
    Public Property Id As String
    Public Property Line As Integer
    Public Property Status As String = ""
    Public Property IsPinned As Boolean = False

    Public ReadOnly Property Target As String
        Get
            Return If(Id Is Nothing, Repo, $"{Repo}:{Id}")
        End Get
    End Property
End Class

Public Class QueueSnapshot
    Public Property Present As Boolean
    Public Property Stamp As String = ""
    ' Active rows in effective order: packages ascending, then line order (Read-PqQueueFile).
    Public Property Rows As New List(Of QueueRow)()
    Public Property Held As New List(Of QueueRow)()
End Class

Public Class ProjectProfilePaths
    Public Property SpecsDir As String = ""
    Public Property SpecArchiveDir As String = ""
    Public Property ReleaseQueue As String = ""
    Public Property Journal As String = ""
    Public Property JournalArchive As String = ""
    Public Property ReleasesDir As String = ""
    Public Property QueueRunsDir As String = ""
    Public Property TicketIdPattern As String = "^S\d{4}$"
    Public Property Stamp As String = ""
End Class

Public Class CandidateInfo
    Public Property Repo As String = ""
    Public Property Id As String
    Public Property Status As String = ""

    Public ReadOnly Property Target As String
        Get
            Return If(Id Is Nothing, Repo, $"{Repo}:{Id}")
        End Get
    End Property
End Class

Public Class InboxTicket
    Public Property Repo As String = ""
    Public Property Id As String = ""
    Public Property Age As String = ""
    Public Property Note As String = ""
    ' A chain member: the "key:id" of the root it waits on, which may be in another project; "" otherwise.
    Public Property WaitsOn As String = ""
End Class

' What waits for the owner, per project and kind, from 'pq inbox -Json' (lib/inbox.ps1 Get-PqInbox).
Public Class InboxSnapshot
    ' The inbox kinds as pq names them, in the order of the panel's columns.
    Public Shared ReadOnly Kinds As String() = {"questions", "tests", "outside", "chain", "unbuilt"}

    Public Property Ok As Boolean
    Public Property ErrorText As String = ""
    Public Property ReadAt As DateTime = DateTime.Now
    ' Projects whose folder or ledger pq could not read: key -> reason. Their counts are unknown, not zero.
    Public Property Skipped As New Dictionary(Of String, String)(StringComparer.Ordinal)
    ' kind -> the command that clears it, as pq prints it.
    Public Property Clear As New Dictionary(Of String, String)(StringComparer.Ordinal)
    Public Property UnacceptedClear As String = ""
    Public Property StalledClear As String = ""
    Public Property Unaccepted As New List(Of InboxTicket)()
    Public Property Stalled As New List(Of InboxTicket)()
    ' "key|kind" -> the tickets of that project in that kind.
    ' Public property so System.Text.Json round-trips it across daemon Named Pipe snapshots.
    Public Property Lists As New Dictionary(Of String, List(Of InboxTicket))(StringComparer.Ordinal)

    Public Function Tickets(repoKey As String, kind As String) As List(Of InboxTicket)
        Dim list As List(Of InboxTicket) = Nothing
        If Lists IsNot Nothing AndAlso Lists.TryGetValue($"{repoKey}|{kind}", list) AndAlso list IsNot Nothing Then Return list
        Return New List(Of InboxTicket)()
    End Function

    Public Function UnacceptedFor(repoKey As String) As List(Of InboxTicket)
        Return Unaccepted.Where(Function(t) String.Equals(t.Repo, repoKey, StringComparison.Ordinal)).ToList()
    End Function

    Public Function StalledFor(repoKey As String) As List(Of InboxTicket)
        Return Stalled.Where(Function(t) String.Equals(t.Repo, repoKey, StringComparison.Ordinal)).ToList()
    End Function

    ' Every project's tickets of one kind together - the "Answer questions (N)" count.
    Public Function Total(kind As String) As Integer
        If Lists Is Nothing Then Return 0
        Return Lists.Where(Function(kv) kv.Key.EndsWith("|" & kind, StringComparison.Ordinal) AndAlso kv.Value IsNot Nothing).Sum(Function(kv) kv.Value.Count)
    End Function

    Private Sub Add(kind As String, t As InboxTicket)
        If Lists Is Nothing Then Lists = New Dictionary(Of String, List(Of InboxTicket))(StringComparer.Ordinal)
        Dim key = $"{t.Repo}|{kind}"
        Dim list As List(Of InboxTicket) = Nothing
        If Not Lists.TryGetValue(key, list) Then
            list = New List(Of InboxTicket)()
            Lists(key) = list
        End If
        list.Add(t)
    End Sub

    Public Shared Function Failed(message As String) As InboxSnapshot
        Return New InboxSnapshot With {.Ok = False, .ErrorText = message}
    End Function

    ' A chain ticket is listed under its own project: a root's 'frees' names every member, and each member counts
    ' where it lives, while the root only says what it waits on. The loose chain tickets (no foreign root) come
    ' from 'tickets' like any other kind.
    Public Shared Function Parse(json As String) As InboxSnapshot
        Dim snap As New InboxSnapshot With {.Ok = True}
        Using doc = JsonDocument.Parse(json)
            Dim root = doc.RootElement
            Dim skipped As JsonElement
            If root.TryGetProperty("skipped", skipped) AndAlso skipped.ValueKind = JsonValueKind.Array Then
                For Each s In skipped.EnumerateArray()
                    Dim entry = If(s.ValueKind = JsonValueKind.String, s.GetString(), "")
                    Dim cut = entry.IndexOf(" - ", StringComparison.Ordinal)
                    If cut > 0 Then snap.Skipped(entry.Substring(0, cut)) = entry.Substring(cut + 3)
                Next
            End If

            Dim kindsEl As JsonElement
            If Not root.TryGetProperty("kinds", kindsEl) OrElse kindsEl.ValueKind <> JsonValueKind.Object Then
                Return Failed("pq inbox -Json gave no 'kinds'")
            End If
            For Each kind In Kinds
                Dim k As JsonElement
                If Not kindsEl.TryGetProperty(kind, k) OrElse k.ValueKind <> JsonValueKind.Object Then Continue For
                snap.Clear(kind) = Text(k, "clear")
                Dim tickets As JsonElement
                If k.TryGetProperty("tickets", tickets) AndAlso tickets.ValueKind = JsonValueKind.Array Then
                    For Each t In tickets.EnumerateArray()
                        snap.Add(kind, New InboxTicket With {.Repo = Text(t, "repo"), .Id = Text(t, "id"), .Age = Text(t, "age"), .Note = Text(t, "note")})
                    Next
                End If
                Dim roots As JsonElement
                If k.TryGetProperty("roots", roots) AndAlso roots.ValueKind = JsonValueKind.Array Then
                    For Each r In roots.EnumerateArray()
                        Dim pair = Text(r, "pair")
                        Dim why = Text(r, "note")
                        If why = "" Then why = If(Text(r, "status") <> "", Text(r, "status"), Text(r, "state"))
                        Dim heldEl As JsonElement
                        Dim held = r.TryGetProperty("held", heldEl) AndAlso heldEl.ValueKind = JsonValueKind.True
                        If held Then why = "held, " & why
                        Dim frees As JsonElement
                        If Not r.TryGetProperty("frees", frees) OrElse frees.ValueKind <> JsonValueKind.Array Then Continue For
                        For Each m In frees.EnumerateArray()
                            Dim member = If(m.ValueKind = JsonValueKind.String, m.GetString(), "")
                            Dim colon = member.IndexOf(":"c)
                            If colon <= 0 Then Continue For
                            snap.Add(kind, New InboxTicket With {.Repo = member.Substring(0, colon), .Id = member.Substring(colon + 1), .WaitsOn = pair, .Note = why})
                        Next
                    Next
                End If
            Next

            ' Out-of-band inbox sections (S0105 stalled, CANONR-0243 unaccepted Implemented blockers).
            Dim unaccEl As JsonElement
            If root.TryGetProperty("unaccepted", unaccEl) AndAlso unaccEl.ValueKind = JsonValueKind.Object Then
                snap.UnacceptedClear = Text(unaccEl, "clear")
                Dim uTickets As JsonElement
                If unaccEl.TryGetProperty("tickets", uTickets) AndAlso uTickets.ValueKind = JsonValueKind.Array Then
                    For Each t In uTickets.EnumerateArray()
                        Dim st = Text(t, "status")
                        Dim acc = Text(t, "acceptLine")
                        snap.Unaccepted.Add(New InboxTicket With {
                            .Repo = Text(t, "repo"),
                            .Id = Text(t, "id"),
                            .Age = Text(t, "age"),
                            .Note = If(st <> "" AndAlso acc <> "", $"({st}) {acc}", If(acc <> "", acc, st))
                        })
                    Next
                End If
            End If

            Dim stalledEl As JsonElement
            If root.TryGetProperty("stalled", stalledEl) AndAlso stalledEl.ValueKind = JsonValueKind.Object Then
                snap.StalledClear = Text(stalledEl, "clear")
                Dim sTickets As JsonElement
                If stalledEl.TryGetProperty("tickets", sTickets) AndAlso sTickets.ValueKind = JsonValueKind.Array Then
                    For Each t In sTickets.EnumerateArray()
                        snap.Stalled.Add(New InboxTicket With {
                            .Repo = Text(t, "repo"),
                            .Id = Text(t, "id"),
                            .Age = Text(t, "age"),
                            .Note = $"idle {Text(t, "idle")}, {Text(t, "outcome")}"
                        })
                    Next
                End If
            End If
        End Using
        Return snap
    End Function

    Private Shared Function Text(e As JsonElement, name As String) As String
        Dim v As JsonElement
        If e.ValueKind <> JsonValueKind.Object OrElse Not e.TryGetProperty(name, v) Then Return ""
        Select Case v.ValueKind
            Case JsonValueKind.String : Return v.GetString()
            Case JsonValueKind.Null, JsonValueKind.Undefined : Return ""
            Case Else : Return v.GetRawText()
        End Select
    End Function
End Class

' One row of the whole queue in the order the robots walk it, from 'pq dry-run -All -Json' (TASK-FLOW 0.68 section 44;
' canon ticket CANONR-0521): what became of the row - next (a slot), ready, not offered and why, not reached, or passed
' over with its project (held, frozen, disabled, occupied) - and how many rows it holds back.
Public Class WalkRow
    Public Property N As Integer
    Public Property Repo As String = ""
    ' "" for a project row that offered nothing.
    Public Property Id As String = ""
    Public Property Kind As String = ""
    Public Property State As String = ""
    Public Property Why As String = ""
    Public Property Title As String = ""
    Public Property Status As String = ""
    Public Property Slots As String = ""
    Public Property LiftedFor As String = ""
    ' The rows of the queue it holds back, directly or through others (deps.weights).
    Public Property Frees As Integer

    Public ReadOnly Property Target As String
        Get
            Return If(Id = "", Repo, $"{Repo}:{Id}")
        End Get
    End Property

    ' A row the robots pass over now: shown muted.
    Public ReadOnly Property Muted As Boolean
        Get
            Return State = "skipped" OrElse State = "held" OrElse State = "notOffered" OrElse State = "notWalked"
        End Get
    End Property

    ' The owner's word for the state; the JSON keeps pq's names (Get-PqSkipWord for the skips).
    Public ReadOnly Property StateText As String
        Get
            Dim t As String
            Select Case State
                Case "planned" : t = If(Slots <> "", $"next (slot {Slots})", "next")
                Case "offered" : t = "ready"
                Case "notWalked" : t = "not reached"
                Case "held" : t = "held (row)"
                Case "skipped"
                    Select Case Why
                        Case "hold", "heldByQueue" : t = "held"
                        Case "stopped" : t = "frozen"
                        Case "disabled" : t = "disabled"
                        Case "occupied" : t = "occupied"
                        Case Else : t = If(Why <> "", Why, "passed over")
                    End Select
                Case "notOffered"
                    Select Case Why
                        Case "xrepo", "blocker-not-verified", "blocked" : t = "waits on a blocker"
                        Case "notRanked" : t = "not offered"
                        Case "idle-hold" : t = "idle hold"
                        Case "owner-gate" : t = "owner gate"
                        Case "leased" : t = "in work elsewhere"
                        Case "excluded" : t = "excluded this run"
                        Case "none" : t = "nothing to offer"
                        Case "pickerFailed" : t = "picker failed"
                        Case Else : t = If(Why <> "", $"not offered ({Why})", "not offered")
                    End Select
                Case Else : t = State
            End Select
            If LiftedFor <> "" Then t &= $" - root for {LiftedFor}"
            Return t
        End Get
    End Property
End Class

Public Class WalkSnapshot
    Public Property Ok As Boolean
    Public Property ErrorText As String = ""
    Public Property ReadAt As DateTime = DateTime.Now
    ' rank or list: how the robots walk the queue (pq order).
    Public Property Order As String = ""
    Public Property Fill As String = ""
    Public Property Rows As New List(Of WalkRow)()

    Public Shared Function Failed(message As String) As WalkSnapshot
        Return New WalkSnapshot With {.Ok = False, .ErrorText = message}
    End Function

    Public Shared Function Parse(json As String) As WalkSnapshot
        Dim snap As New WalkSnapshot With {.Ok = True}
        Using doc = JsonDocument.Parse(json)
            Dim root = doc.RootElement
            snap.Order = Text(root, "order")
            snap.Fill = Text(root, "fill")
            Dim weights As New Dictionary(Of String, Integer)(StringComparer.Ordinal)
            Dim deps As JsonElement
            Dim w As JsonElement
            If root.TryGetProperty("deps", deps) AndAlso deps.ValueKind = JsonValueKind.Object AndAlso
               deps.TryGetProperty("weights", w) AndAlso w.ValueKind = JsonValueKind.Object Then
                For Each p In w.EnumerateObject()
                    Dim n As Integer
                    If p.Value.ValueKind = JsonValueKind.Number AndAlso p.Value.TryGetInt32(n) Then weights(p.Name) = n
                Next
            End If
            Dim walk As JsonElement
            If Not root.TryGetProperty("walk", walk) OrElse walk.ValueKind <> JsonValueKind.Array Then
                Return Failed("pq dry-run -Json gave no 'walk' (the harness is older than TASK-FLOW 0.68)")
            End If
            For Each e In walk.EnumerateArray()
                Dim row As New WalkRow With {
                    .Repo = Text(e, "repo"), .Id = Text(e, "id"), .Kind = Text(e, "kind"), .State = Text(e, "state"),
                    .Why = Text(e, "why"), .Title = Text(e, "title"), .Status = Text(e, "status"), .LiftedFor = Text(e, "liftedFor")}
                Dim nEl As JsonElement
                Dim nv As Integer
                If e.TryGetProperty("n", nEl) AndAlso nEl.ValueKind = JsonValueKind.Number AndAlso nEl.TryGetInt32(nv) Then row.N = nv
                Dim slotsEl As JsonElement
                If e.TryGetProperty("slots", slotsEl) AndAlso slotsEl.ValueKind = JsonValueKind.Array Then
                    row.Slots = String.Join(",", slotsEl.EnumerateArray().Select(Function(s) Text(s, "slot")).Where(Function(s) s <> ""))
                End If
                Dim frees As Integer
                If row.Id <> "" AndAlso weights.TryGetValue(row.Target, frees) Then row.Frees = frees
                snap.Rows.Add(row)
            Next
        End Using
        Return snap
    End Function

    Private Shared Function Text(e As JsonElement, name As String) As String
        Dim v As JsonElement
        If e.ValueKind <> JsonValueKind.Object OrElse Not e.TryGetProperty(name, v) Then Return ""
        Select Case v.ValueKind
            Case JsonValueKind.String : Return v.GetString()
            Case JsonValueKind.Null, JsonValueKind.Undefined : Return ""
            Case Else : Return v.GetRawText()
        End Select
    End Function
End Class

Public Class ProviderPoolStatus
    Public Property ProviderId As String = ""
    Public Property ProviderLabel As String = ""
    Public Property Agent As String = ""
    Public Property OrderPosition As Integer
    Public Property HasRecord As Boolean
    Public Property CliFound As Boolean? = Nothing
    Public Property CliNote As String = ""
    Public Property CostTier As String = ""
    Public Property MaxParallel As Integer = 1
    Public Property LiveWorkers As Integer = 0
    Public Property ActiveTargets As New List(Of String)()
    Public Property Stopped As Boolean
    Public Property StopLevel As String = ""
    Public Property Held As Boolean
    Public Property HoldUntil As DateTimeOffset? = Nothing
    Public Property HoldKind As String = ""
    Public Property ResetSource As String = ""
    Public Property HoldWrittenAt As DateTimeOffset? = Nothing
    Public Property HoldPass As String = ""
    Public Property LimitPollMinutes As Integer = 30
    Public Property Ceiling As Integer = 100
    Public Property NoOpus As Boolean
    Public Property ReservePercent As Integer = 0
    Public Property ReserveMark As Integer = 100
    Public Property ReserveBlocked As Boolean
    Public Property WeeklyUsed As Double? = Nothing
    Public Property WeeklyUntil As DateTimeOffset? = Nothing
    Public Property WeeklyReadAt As DateTimeOffset? = Nothing
    Public Property WeeklyUnread As Boolean
    Public Property WeeklyWhy As String = ""
    Public Property Passes24h As Integer
    Public Property LimitHits24h As Integer
    Public Property CostUsd24h As Double

    Public Function Clone() As ProviderPoolStatus
        Return New ProviderPoolStatus With {
            .ProviderId = ProviderId,
            .ProviderLabel = ProviderLabel,
            .Agent = Agent,
            .OrderPosition = OrderPosition,
            .HasRecord = HasRecord,
            .CliFound = CliFound,
            .CliNote = CliNote,
            .CostTier = CostTier,
            .MaxParallel = MaxParallel,
            .LiveWorkers = LiveWorkers,
            .ActiveTargets = If(ActiveTargets IsNot Nothing, New List(Of String)(ActiveTargets), New List(Of String)()),
            .Stopped = Stopped,
            .StopLevel = StopLevel,
            .Held = Held,
            .HoldUntil = HoldUntil,
            .HoldKind = HoldKind,
            .ResetSource = ResetSource,
            .HoldWrittenAt = HoldWrittenAt,
            .HoldPass = HoldPass,
            .LimitPollMinutes = LimitPollMinutes,
            .Ceiling = Ceiling,
            .NoOpus = NoOpus,
            .ReservePercent = ReservePercent,
            .ReserveMark = ReserveMark,
            .ReserveBlocked = ReserveBlocked,
            .WeeklyUsed = WeeklyUsed,
            .WeeklyUntil = WeeklyUntil,
            .WeeklyReadAt = WeeklyReadAt,
            .WeeklyUnread = WeeklyUnread,
            .WeeklyWhy = WeeklyWhy,
            .Passes24h = Passes24h,
            .LimitHits24h = LimitHits24h,
            .CostUsd24h = CostUsd24h
        }
    End Function
End Class

Public Class ProviderLimitsSnapshot
    Public Property Pools As New List(Of ProviderPoolStatus)()
    Public Property ReadAt As DateTime = DateTime.Now

    Public Function Clone() As ProviderLimitsSnapshot
        Return New ProviderLimitsSnapshot With {
            .ReadAt = ReadAt,
            .Pools = If(Pools IsNot Nothing, Pools.Select(Function(p) If(p IsNot Nothing, p.Clone(), Nothing)).Where(Function(p) p IsNot Nothing).ToList(), New List(Of ProviderPoolStatus)())
        }
    End Function
End Class

' Read-only views of the portfolio root. Every read shares the file for writing and deletion: the runner appends to
' runs.jsonl and replaces worker-*.json and PORTFOLIO_QUEUE.md by rename, and a reader that locks them out would
' make the runner's own write fail.
Public Class PortfolioState
    Public Const Unscheduled As Long = Long.MaxValue

    Private Class RawAgentEntry
        Public Property Name As String = ""
        Public Property CostTier As String = ""
        Public Property MaxParallel As Integer = 1
        Public Property LimitPollMinutes As Integer = 30
        Public Property WeeklyReservePercent As Integer = 0
        Public Property NoOpus As Boolean = False
        Public Property Ceiling As Integer = 100
    End Class

    Private Class RawRepoEntry
        Public Property Key As String = ""
        Public Property Path As String = ""
        Public Property Enabled As Boolean = False
        Public Property Role As String = "product"
        Public Property PermissionMode As String = ""
        Public Property MaxWorkers As Integer = 1
        Public Property Concurrent As Boolean = False
        Public Property RegistryHold As Boolean = False
        Public Property Rank As Long = 100
        Public Property Index As Integer
    End Class

    Private Class CachedRegistry
        Public Property Stamp As String = ""
        Public Property PortfolioQueueOverride As String = ""
        Public Property DefaultPermissionMode As String = ""
        Public Property QueueOrder As String = "rank"
        Public Property Repos As New List(Of RawRepoEntry)()
        Public Property AgentOrder As New List(Of String)()
        Public Property AgentPollMinutes As New Dictionary(Of String, Integer)(StringComparer.Ordinal)
        Public Property Agents As New List(Of RawAgentEntry)()
    End Class

    Private Class CachedProfile
        Public Property Stamp As String = ""
        Public Property ReleaseQueue As String = "PLAN/RELEASE_QUEUE.md"
        Public Property Journal As String = "PLAN/spec-catalog.jsonl"
        Public Property JournalArchive As String = "PLAN/spec-catalog-archive.jsonl"
        Public Property SpecsDir As String = "PLAN"
        Public Property SpecArchiveDir As String = "PLAN/archive"
        Public Property ReleasesDir As String = "docs/releases"
        Public Property QueueRunsDir As String = "temp/spec-queue"
        Public Property TicketIdPattern As String = "^S\d{4}$"
        Public Property IdleThreshold As Integer = 2
        Public Property IdleOutcomes As String() = Nothing
    End Class

    Public Const NightlyStaleHours As Double = 30.0
    Public Const NightlyRunningHours As Double = 6.0
    Public Const DailyWatchOverdueHoursThreshold As Double = 26.0
    Public Const HealthSnoozeMaxHours As Double = 26.0

    Private Shared ReadOnly StateCacheLock As New Object()
    Private Shared _cachedRegistry As CachedRegistry = Nothing
    Private Shared _cachedQueue As QueueSnapshot = Nothing
    Private Shared _cachedPasses As List(Of PassInfo) = Nothing
    Private Shared _cachedPassesStamp As String = ""
    Private Shared _cachedPassesCount As Integer = 0
    Private Shared _cachedNightly As PortfolioNightlySummary = Nothing
    Private Shared _cachedNightlyStamp As String = ""
    Private Shared _cachedNightlyMinute As Long = -1
    Private Shared _cachedHealthBadge As PortfolioHealthBadgeSummary = Nothing
    Private Shared _cachedHealthBadgeStamp As String = ""
    Private Shared _cachedHealthBadgeMinute As Long = -1
    Private Shared _cachedProviderLineCompact As String = ""
    Private Shared _cachedProviderLineFull As String = ""
    Private Shared _cachedProviderLineStamp As String = ""
    Private Shared _cachedProviderLineMinute As Long = -1
    Private Shared _cachedLimitHolds As List(Of ProviderLimitHoldInfo) = Nothing
    Private Shared _cachedLimitHoldsStamp As String = ""
    Private Shared _cachedLimitHoldsMinute As Long = -1
    Private Shared ReadOnly ProfileCache As New Dictionary(Of String, CachedProfile)(StringComparer.OrdinalIgnoreCase)
    Private Shared ReadOnly ReleaseMarkerPattern As New Regex("^\s*current-(?:next-)?release:\s*(\d+)\s*$", RegexOptions.CultureInvariant)
    ' queue path -> (file stamp, current-next-release digits or empty)
    Private Shared ReadOnly ReleaseMarkerCache As New Dictionary(Of String, KeyValuePair(Of String, String))(StringComparer.OrdinalIgnoreCase)
    Private Shared ReadOnly ReleasePrepPhases As New HashSet(Of String)(StringComparer.Ordinal) From {"runs", "fixes", "window-freeze", "docs", "gate"}
    ' state file path -> (file stamp, (open, phase, warning))
    Private Shared ReadOnly ReleasePrepCache As New Dictionary(Of String, KeyValuePair(Of String, (Open As Boolean, Phase As String, Warning As String)))(StringComparer.OrdinalIgnoreCase)
    Private Shared ReadOnly FinishingChainCache As New Dictionary(Of String, KeyValuePair(Of String, (Count As Integer, Summary As String)))(StringComparer.OrdinalIgnoreCase)
    Private Shared ReadOnly FinishingReleaseWords As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase) From {"release", "releases", "publish", "publication"}
    Private Shared ReadOnly FinishingNotReleaseWords As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase) From {"gate", "gates", "walk", "walks", "check", "checks", "verify", "verification", "test", "tests", "audit", "audits"}
    Private Shared ReadOnly FinishingClosedStatuses As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase) From {"Implemented", "Verified", "BlockNeedUserTest", "Archived"}
    Private Shared ReadOnly FinishingBlockerRegex As New Regex("(?i)\bblocker:\s*([A-Za-z0-9-]+)", RegexOptions.CultureInvariant)

    Public Shared ReadOnly Property PortfolioRoot As String
        Get
            Dim env = Environment.GetEnvironmentVariable("SZA_PORTFOLIO_ROOT")
            If Not String.IsNullOrWhiteSpace(env) Then Return env
            Return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".sza", "portfolio")
        End Get
    End Property

    Public Shared Function GetReposJsonPath() As String
        Return Path.Combine(PortfolioRoot, "repos.json")
    End Function

    Public Shared Function GetFileStamp(filePath As String) As String
        If String.IsNullOrWhiteSpace(filePath) Then Return "none"
        Try
            Dim info As New FileInfo(filePath)
            If Not info.Exists Then Return "missing|" & filePath
            Return String.Concat(filePath, "|", info.Length.ToString(CultureInfo.InvariantCulture), ":", info.LastWriteTimeUtc.Ticks.ToString(CultureInfo.InvariantCulture))
        Catch
            Return "err|" & filePath
        End Try
    End Function

    Private Shared Function ResolveRepoFile(repoPath As String, relativeOrFull As String) As String
        If String.IsNullOrWhiteSpace(repoPath) OrElse String.IsNullOrWhiteSpace(relativeOrFull) Then Return ""
        If Path.IsPathFullyQualified(relativeOrFull) Then Return relativeOrFull
        Return Path.Combine(repoPath, relativeOrFull.Replace("/"c, Path.DirectorySeparatorChar))
    End Function

    Private Shared Function GetCachedRegistry() As CachedRegistry
        Dim regPath = GetReposJsonPath()
        Dim stamp = GetFileStamp(regPath)
        SyncLock StateCacheLock
            If _cachedRegistry IsNot Nothing AndAlso _cachedRegistry.Stamp = stamp Then Return _cachedRegistry
        End SyncLock

        Dim snap As New CachedRegistry With {.Stamp = stamp}
        Try
            Using doc = ReadJson(regPath)
                If doc IsNot Nothing AndAlso doc.RootElement.ValueKind = JsonValueKind.Object Then
                    Dim root = doc.RootElement
                    snap.DefaultPermissionMode = Str(root, "permissionMode")
                    Dim qo = Str(root, "queueOrder")
                    snap.QueueOrder = If(String.Equals(qo, "list", StringComparison.Ordinal), "list", "rank")
                    Dim paths As JsonElement
                    If root.TryGetProperty("paths", paths) AndAlso paths.ValueKind = JsonValueKind.Object Then
                        snap.PortfolioQueueOverride = Str(paths, "portfolioQueue")
                    End If

                    Dim reposEl As JsonElement
                    If root.TryGetProperty("repos", reposEl) AndAlso reposEl.ValueKind = JsonValueKind.Array Then
                        For Each item In reposEl.EnumerateArray()
                            snap.Repos.Add(New RawRepoEntry With {
                                .Key = Str(item, "key"),
                                .Path = Str(item, "path"),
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
                            Dim ceiling = ComputeAgentCeiling(a, noOpus)
                            snap.Agents.Add(New RawAgentEntry With {
                                .Name = name,
                                .CostTier = Str(a, "costTier"),
                                .MaxParallel = If(maxPar > 0, maxPar, 1),
                                .LimitPollMinutes = pollMinutes,
                                .WeeklyReservePercent = reserve,
                                .NoOpus = noOpus,
                                .Ceiling = ceiling
                            })
                        Next
                    End If
                End If
            End Using
        Catch
        End Try
        If snap.AgentOrder.Count = 0 Then snap.AgentOrder.Add("claude")

        SyncLock StateCacheLock
            _cachedRegistry = snap
        End SyncLock
        Return snap
    End Function

    Private Shared Function GetCachedProfile(repoPath As String) As CachedProfile
        If String.IsNullOrWhiteSpace(repoPath) Then Return New CachedProfile()
        Dim profileFile = Path.Combine(repoPath, ".sza-profile.json")
        Dim stamp = GetFileStamp(profileFile)
        SyncLock ProfileCache
            Dim hit As CachedProfile = Nothing
            If ProfileCache.TryGetValue(repoPath, hit) AndAlso hit.Stamp = stamp Then Return hit
        End SyncLock

        Dim prof As New CachedProfile With {.Stamp = stamp}
        If File.Exists(profileFile) Then
            Try
                Using doc = ReadJson(profileFile)
                    If doc IsNot Nothing AndAlso doc.RootElement.ValueKind = JsonValueKind.Object Then
                        Dim root = doc.RootElement
                        Dim paths As JsonElement
                        If root.TryGetProperty("paths", paths) AndAlso paths.ValueKind = JsonValueKind.Object Then
                            Dim rq = Str(paths, "releaseQueue")
                            Dim j = Str(paths, "journal")
                            Dim ja = Str(paths, "journalArchive")
                            Dim sd = Str(paths, "specsDir")
                            Dim sa = Str(paths, "specArchiveDir")
                            Dim rd = Str(paths, "releasesDir")
                            Dim qr = Str(paths, "queueRunsDir")
                            If Not String.IsNullOrWhiteSpace(rq) Then prof.ReleaseQueue = rq
                            If Not String.IsNullOrWhiteSpace(j) Then prof.Journal = j
                            If Not String.IsNullOrWhiteSpace(ja) Then prof.JournalArchive = ja
                            If Not String.IsNullOrWhiteSpace(sd) Then prof.SpecsDir = sd
                            If Not String.IsNullOrWhiteSpace(sa) Then prof.SpecArchiveDir = sa
                            If Not String.IsNullOrWhiteSpace(rd) Then prof.ReleasesDir = rd
                            If Not String.IsNullOrWhiteSpace(qr) Then prof.QueueRunsDir = qr
                        End If
                        Dim grammar As JsonElement
                        If root.TryGetProperty("grammar", grammar) AndAlso grammar.ValueKind = JsonValueKind.Object Then
                            Dim tip = Str(grammar, "ticketIdPattern")
                            If Not String.IsNullOrWhiteSpace(tip) Then prof.TicketIdPattern = tip
                        End If
                        Dim runner As JsonElement
                        If root.TryGetProperty("runner", runner) AndAlso runner.ValueKind = JsonValueKind.Object Then
                            Dim t = CInt(Num(runner, "idleRunThreshold", 2))
                            If t >= 1 Then prof.IdleThreshold = t
                            Dim listed As JsonElement
                            If runner.TryGetProperty("idleOutcomes", listed) AndAlso listed.ValueKind = JsonValueKind.Array Then
                                Dim names = listed.EnumerateArray().Select(Function(x) If(x.ValueKind = JsonValueKind.String, x.GetString(), x.GetRawText())).ToArray()
                                If names.Length > 0 Then prof.IdleOutcomes = names
                            End If
                        End If
                    End If
                End Using
            Catch
            End Try
        End If

        SyncLock ProfileCache
            ProfileCache(repoPath) = prof
        End SyncLock
        Return prof
    End Function

    ' Lightweight file-stamp signature across repos.json, PORTFOLIO_QUEUE.md and each registered project's active ledger.
    ' Allows periodic background inbox refreshes to skip spawning pwsh when nothing changed on disk.
    Public Shared Function GetInboxSourceStamp() As String
        Dim reg = GetCachedRegistry()
        Dim sb As New StringBuilder()
        sb.Append(reg.Stamp).Append(";"c).Append(GetFileStamp(GetPortfolioQueuePath()))
        For Each r In reg.Repos
            If String.IsNullOrWhiteSpace(r.Path) Then Continue For
            Dim prof = GetCachedProfile(r.Path)
            sb.Append(";"c).Append(r.Key).Append("="c).Append(prof.Stamp).Append(","c).Append(GetFileStamp(ResolveRepoFile(r.Path, prof.Journal)))
        Next
        Return sb.ToString()
    End Function

    ' Lightweight file-stamp signature across repos.json and each registered project's release ledger files.
    Public Shared Function GetReleasesSourceStamp() As String
        Dim reg = GetCachedRegistry()
        Dim sb As New StringBuilder()
        sb.Append(reg.Stamp)
        For Each r In reg.Repos
            If String.IsNullOrWhiteSpace(r.Path) Then Continue For
            Dim prof = GetCachedProfile(r.Path)
            Dim relDir = ResolveRepoFile(r.Path, prof.ReleasesDir)
            sb.Append(";"c).Append(r.Key).Append("="c).Append(prof.Stamp)
            If relDir <> "" Then
                sb.Append(","c).Append(GetFileStamp(Path.Combine(relDir, "channels.json")))
                sb.Append(","c).Append(GetFileStamp(Path.Combine(relDir, "builds.json")))
                sb.Append(","c).Append(GetFileStamp(Path.Combine(relDir, "history.jsonl")))
            End If
        Next
        Return sb.ToString()
    End Function

    ' paths.portfolioQueue in the registry overrides the default, as in pq.ps1 Get-PqQueuePath.
    Public Shared Function GetPortfolioQueuePath() As String
        Dim over = GetCachedRegistry().PortfolioQueueOverride
        If Not String.IsNullOrWhiteSpace(over) Then
            Return If(Path.IsPathFullyQualified(over), over, Path.GetFullPath(Path.Combine(PortfolioRoot, over)))
        End If
        Return Path.Combine(PortfolioRoot, "PORTFOLIO_QUEUE.md")
    End Function

    ' queueOrder in repos.json ("list" or default "rank"), matching lib/registry.ps1 Get-PqQueueOrder.
    Public Shared Function GetQueueOrder() As String
        Return GetCachedRegistry().QueueOrder
    End Function

    ''' <summary>
    ''' The ticket queue file of a repository: the path its .sza-profile.json names as paths.releaseQueue, else PLAN/RELEASE_QUEUE.md. The file may not exist - the caller says so; no other name is tried.
    ''' </summary>
    Public Shared Function GetTicketQueuePath(repo As RepoInfo) As String
        If repo Is Nothing OrElse String.IsNullOrWhiteSpace(repo.Path) Then Return ""
        Dim prof = GetCachedProfile(repo.Path)
        Return ResolveRepoFile(repo.Path, prof.ReleaseQueue)
    End Function

    ''' <summary>
    ''' Resolved profile paths and ticket-id grammar for a repository, stamp-cached and read-only.
    ''' Shared by ProjectWorkspaceState and ProjectQueueWatcher so path resolution lives in one place.
    ''' </summary>
    Public Shared Function GetProjectProfilePaths(repoPath As String) As ProjectProfilePaths
        Dim prof = GetCachedProfile(repoPath)
        Return New ProjectProfilePaths With {
            .SpecsDir = ResolveRepoFile(repoPath, prof.SpecsDir),
            .SpecArchiveDir = ResolveRepoFile(repoPath, prof.SpecArchiveDir),
            .ReleaseQueue = ResolveRepoFile(repoPath, prof.ReleaseQueue),
            .Journal = ResolveRepoFile(repoPath, prof.Journal),
            .JournalArchive = ResolveRepoFile(repoPath, prof.JournalArchive),
            .ReleasesDir = ResolveRepoFile(repoPath, prof.ReleasesDir),
            .QueueRunsDir = ResolveRepoFile(repoPath, prof.QueueRunsDir),
            .TicketIdPattern = prof.TicketIdPattern,
            .Stamp = prof.Stamp
        }
    End Function

    ''' <summary>
    ''' Current sequential release number in preparation (current-next-release from the project's queue file), stamp-cached and read-only. Returns "" when absent or unreadable.
    ''' </summary>
    Public Shared Function GetCurrentRelease(repoPath As String) As String
        If String.IsNullOrWhiteSpace(repoPath) Then Return ""
        Try
            Dim prof = GetCachedProfile(repoPath)
            Dim queuePath = ResolveRepoFile(repoPath, prof.ReleaseQueue)
            If String.IsNullOrWhiteSpace(queuePath) Then Return ""
            Dim stamp = GetFileStamp(queuePath)
            SyncLock ReleaseMarkerCache
                Dim hit As KeyValuePair(Of String, String) = Nothing
                If ReleaseMarkerCache.TryGetValue(queuePath, hit) AndAlso hit.Key = stamp Then Return hit.Value
            End SyncLock

            Dim value = ""
            If File.Exists(queuePath) Then
                Using fs = OpenShared(queuePath), sr As New StreamReader(fs, Encoding.UTF8, True)
                    For i = 1 To 60
                        Dim line = sr.ReadLine()
                        If line Is Nothing Then Exit For
                        Dim m = ReleaseMarkerPattern.Match(line)
                        If m.Success Then
                            value = m.Groups(1).Value
                            Exit For
                        End If
                    Next
                End Using
            End If

            SyncLock ReleaseMarkerCache
                ReleaseMarkerCache(queuePath) = New KeyValuePair(Of String, String)(stamp, value)
            End SyncLock
            Return value
        Catch
            Return ""
        End Try
    End Function

    ''' <summary>
    ''' Per-repository release preparation state (<specsDir>/release-prep.json), stamp-cached and read-only.
    ''' Missing or unreadable state reads as ordinary work (Open = False); unreadable sets Warning.
    ''' </summary>
    Public Shared Function GetReleasePrepState(repoPath As String) As (Open As Boolean, Phase As String, Warning As String)
        If String.IsNullOrWhiteSpace(repoPath) Then Return (False, "", "")
        Try
            Dim prof = GetCachedProfile(repoPath)
            Dim specsPath = ResolveRepoFile(repoPath, prof.SpecsDir)
            If String.IsNullOrWhiteSpace(specsPath) Then Return (False, "", "")
            Dim statePath = Path.Combine(specsPath, "release-prep.json")
            Dim stamp = GetFileStamp(statePath)
            SyncLock ReleasePrepCache
                Dim hit As KeyValuePair(Of String, (Open As Boolean, Phase As String, Warning As String)) = Nothing
                If ReleasePrepCache.TryGetValue(statePath, hit) AndAlso hit.Key = stamp Then Return hit.Value
            End SyncLock

            Dim res As (Open As Boolean, Phase As String, Warning As String) = (False, "", "")
            If File.Exists(statePath) Then
                Try
                    Using doc = ReadJson(statePath)
                        If doc Is Nothing OrElse doc.RootElement.ValueKind <> JsonValueKind.Object Then
                            res = (False, "", $"release-prep state unreadable ({statePath}): root value is not a JSON object")
                        Else
                            Dim openEl As JsonElement
                            If Not doc.RootElement.TryGetProperty("open", openEl) OrElse (openEl.ValueKind <> JsonValueKind.True AndAlso openEl.ValueKind <> JsonValueKind.False) Then
                                res = (False, "", $"release-prep state unreadable ({statePath}): 'open' must be a boolean")
                            ElseIf openEl.ValueKind = JsonValueKind.True Then
                                Dim phase = Str(doc.RootElement, "phase").Trim().ToLowerInvariant()
                                If Not ReleasePrepPhases.Contains(phase) Then
                                    res = (False, "", $"release-prep state unreadable ({statePath}): unknown or missing phase '{phase}'")
                                Else
                                    res = (True, phase, "")
                                End If
                            End If
                        End If
                    End Using
                Catch ex As Exception
                    res = (False, "", $"release-prep state unreadable ({statePath}): {ex.Message}")
                End Try
            End If

            SyncLock ReleasePrepCache
                ReleasePrepCache(statePath) = New KeyValuePair(Of String, (Open As Boolean, Phase As String, Warning As String))(stamp, res)
            End SyncLock
            Return res
        Catch ex As Exception
            Return (False, "", $"release-prep state unreadable: {ex.Message}")
        End Try
    End Function

    Private Shared Function IsFinishingReleaseSlug(slug As String) As Boolean
        If String.IsNullOrWhiteSpace(slug) Then Return False
        Dim hasWord = False
        For Each part In slug.Split({"-"c, "_"c, " "c}, StringSplitOptions.RemoveEmptyEntries)
            If FinishingNotReleaseWords.Contains(part) Then Return False
            If FinishingReleaseWords.Contains(part) Then hasWord = True
        Next
        Return hasWord
    End Function

    ''' <summary>
    ''' Lightweight stamp-cached summary of open release tickets and their direct open blockers (TASK-FLOW 0.87).
    ''' </summary>
    Public Shared Function GetFinishingChainSummary(repoPath As String) As (Count As Integer, Summary As String)
        If String.IsNullOrWhiteSpace(repoPath) Then Return (0, "")
        Try
            Dim prof = GetCachedProfile(repoPath)
            Dim ledgerPath = ResolveRepoFile(repoPath, prof.Journal)
            If String.IsNullOrWhiteSpace(ledgerPath) OrElse Not File.Exists(ledgerPath) Then Return (0, "")
            Dim stamp = GetFileStamp(ledgerPath)
            SyncLock FinishingChainCache
                Dim hit As KeyValuePair(Of String, (Count As Integer, Summary As String)) = Nothing
                If FinishingChainCache.TryGetValue(ledgerPath, hit) AndAlso hit.Key = stamp Then Return hit.Value
            End SyncLock

            Dim openIds As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
            Dim notesById As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
            Dim chain As New List(Of String)()
            Dim chainSet As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

            For Each raw In ReadAllTextShared(ledgerPath).Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries)
                Dim line = raw.Trim()
                If line.Length = 0 Then Continue For
                Try
                    Using doc = JsonDocument.Parse(line)
                        Dim el = doc.RootElement
                        If el.ValueKind <> JsonValueKind.Object Then Continue For
                        Dim id = Str(el, "id")
                        Dim st = Str(el, "status")
                        If String.IsNullOrWhiteSpace(id) OrElse String.IsNullOrWhiteSpace(st) OrElse FinishingClosedStatuses.Contains(st) Then Continue For
                        openIds.Add(id)
                        Dim note = Str(el, "statusNote")
                        If note <> "" Then notesById(id) = note
                        Dim isRel = String.Equals(Str(el, "type"), "release", StringComparison.OrdinalIgnoreCase) OrElse IsFinishingReleaseSlug(Str(el, "name"))
                        If Not isRel Then
                            Dim tagsEl As JsonElement
                            If el.TryGetProperty("tags", tagsEl) AndAlso tagsEl.ValueKind = JsonValueKind.Array Then
                                For Each t In tagsEl.EnumerateArray()
                                    If t.ValueKind = JsonValueKind.String AndAlso String.Equals(t.GetString(), "release", StringComparison.OrdinalIgnoreCase) Then
                                        isRel = True
                                        Exit For
                                    End If
                                Next
                            End If
                        End If
                        If isRel AndAlso chainSet.Add(id) Then chain.Add(id)
                    End Using
                Catch
                End Try
            Next

            Dim queue As New Queue(Of String)(chain)
            While queue.Count > 0
                Dim cur = queue.Dequeue()
                Dim note As String = ""
                If notesById.TryGetValue(cur, note) Then
                    For Each m As Match In FinishingBlockerRegex.Matches(note)
                        Dim bid = m.Groups(1).Value
                        If openIds.Contains(bid) AndAlso chainSet.Add(bid) Then
                            chain.Add(bid)
                            queue.Enqueue(bid)
                        End If
                    Next
                End If
            End While

            Dim shown = String.Join(", ", chain.Take(4))
            If chain.Count > 4 Then shown = $"{shown} +{chain.Count - 4} more"
            Dim res As (Count As Integer, Summary As String) = (chain.Count, shown)
            SyncLock FinishingChainCache
                FinishingChainCache(ledgerPath) = New KeyValuePair(Of String, (Count As Integer, Summary As String))(stamp, res)
            End SyncLock
            Return res
        Catch
            Return (0, "")
        End Try
    End Function

    ' The spec file of one ticket, from the project's own ledger and its archive (.sza-profile.json paths.journal and
    ' paths.journalArchive, the defaults as in tools/harness/_profile.ps1): the last row whose id (or formerIds entry,
    ' TASK-FLOW 0.37) is exactly this id. A closed ticket's file may have moved to paths.specArchiveDir or PLAN/DONE
    ' while its row still names the old place, so the same file name is looked for there too. "" when no row names it
    ' or the file is gone - the caller must never open a near match instead.
    Public Shared Function FindTicketSpecFile(repo As RepoInfo, id As String) As String
        If repo Is Nothing OrElse String.IsNullOrWhiteSpace(repo.Path) OrElse String.IsNullOrWhiteSpace(id) Then Return ""
        Dim prof = GetCachedProfile(repo.Path)
        Dim ledgers As New List(Of String) From {prof.Journal, prof.JournalArchive}
        Dim specArchive = prof.SpecArchiveDir

        For Each ledger In ledgers
            Dim ledgerPath = ResolveRepoFile(repo.Path, ledger)
            If ledgerPath = "" OrElse Not File.Exists(ledgerPath) Then Continue For
            Dim found = ""
            Try
                For Each raw In ReadAllTextShared(ledgerPath).Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries)
                    Dim line = raw.Trim()
                    If line.Length = 0 OrElse Not line.Contains(id, StringComparison.Ordinal) Then Continue For
                    Try
                        Using row = JsonDocument.Parse(line)
                            If row.RootElement.ValueKind = JsonValueKind.Object AndAlso RowMatchesTicketId(row.RootElement, id) Then
                                found = Str(row.RootElement, "file")
                            End If
                        End Using
                    Catch
                    End Try
                Next
            Catch
                Continue For
            End Try
            If found <> "" Then
                Dim full = Path.GetFullPath(ResolveRepoFile(repo.Path, found))
                If File.Exists(full) Then Return full
                Dim fileName = Path.GetFileName(full)
                Dim moved = Path.GetFullPath(Path.Combine(ResolveRepoFile(repo.Path, specArchive), fileName))
                If File.Exists(moved) Then Return moved
                Dim doneFallback = Path.GetFullPath(Path.Combine(repo.Path, "PLAN", "DONE", fileName))
                If File.Exists(doneFallback) Then Return doneFallback
            End If
        Next
        Return ""
    End Function

    Private Shared Function RowMatchesTicketId(root As JsonElement, id As String) As Boolean
        If String.Equals(Str(root, "id"), id, StringComparison.Ordinal) Then Return True
        Dim former As JsonElement
        If root.TryGetProperty("formerIds", former) AndAlso former.ValueKind = JsonValueKind.Array Then
            For Each item In former.EnumerateArray()
                If item.ValueKind = JsonValueKind.String AndAlso String.Equals(item.GetString(), id, StringComparison.Ordinal) Then
                    Return True
                End If
            Next
        End If
        Return False
    End Function

    ' ---- shared readers ----

    Private Shared Function OpenShared(path As String) As FileStream
        Return New FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite Or FileShare.Delete)
    End Function

    Public Shared Function ReadAllTextShared(path As String) As String
        Using fs = OpenShared(path), sr As New StreamReader(fs, Encoding.UTF8, True)
            Return sr.ReadToEnd()
        End Using
    End Function

    ' The last maxBytes of a file, split into lines; the first, possibly partial, line is dropped when cut.
    Private Shared Function ReadTailLines(path As String, maxBytes As Integer) As String()
        Using fs = OpenShared(path)
            Dim start = Math.Max(0L, fs.Length - maxBytes)
            fs.Seek(start, SeekOrigin.Begin)
            Using sr As New StreamReader(fs, Encoding.UTF8, start = 0)
                Dim lines = sr.ReadToEnd().Split({vbCrLf, vbLf}, StringSplitOptions.None)
                If start > 0 AndAlso lines.Length > 0 Then lines = lines.Skip(1).ToArray()
                Return lines
            End Using
        End Using
    End Function

    Private Shared Function ReadJson(path As String) As JsonDocument
        If Not File.Exists(path) Then Return Nothing
        Return JsonDocument.Parse(ReadAllTextShared(path))
    End Function

    ' Tolerant property reads: a missing key or a JSON null gives the default instead of throwing.
    Private Shared Function Str(e As JsonElement, name As String) As String
        Dim v As JsonElement
        If e.ValueKind <> JsonValueKind.Object OrElse Not e.TryGetProperty(name, v) Then Return ""
        Select Case v.ValueKind
            Case JsonValueKind.String : Return v.GetString()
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

    ' ---- STOP and PAUSE (lib/stop.ps1 Get-PqStopFiles, Test-PqPaused) ----

    Private Shared ReadOnly TargetStopPattern As New Regex("^STOP-(worker|repo|agent)__(.+)$", RegexOptions.CultureInvariant)
    Private Shared ReadOnly TicketStopPattern As New Regex("^STOP-ticket__(.+?)__(.+)$", RegexOptions.CultureInvariant)
    Private Shared ReadOnly ValidStopLevels As New HashSet(Of String)({"drain", "pass", "halt", "kill"}, StringComparer.Ordinal)

    Private Shared Function ReadStopLevel(filePath As String) As String
        Try
            Using doc = ReadJson(filePath)
                If doc IsNot Nothing Then
                    Dim level = Str(doc.RootElement, "level")
                    If ValidStopLevels.Contains(level) Then Return level
                End If
            End Using
        Catch
        End Try
        Return "pass"
    End Function

    Private Shared Function GetListedFiles(listings As Dictionary(Of String, String()), dirPath As String, pattern As String) As String()
        If listings IsNot Nothing Then
            Dim hit As String() = Nothing
            If listings.TryGetValue(FileDoCli.BatchKey(dirPath, pattern), hit) Then Return hit
        End If
        Return FileDoCli.ListChildFiles(dirPath, pattern)
    End Function

    Private Shared Sub AddRepoRunRequests(requests As List(Of KeyValuePair(Of String, String)), queue As QueueSnapshot)
        If queue Is Nothing Then queue = ReadQueue()
        Dim heldKeys As New HashSet(Of String)(queue.Held.Where(Function(r) r.Id Is Nothing).Select(Function(r) r.Repo), StringComparer.Ordinal)
        Dim reg = GetCachedRegistry()
        For Each item In reg.Repos
            If Not item.Enabled OrElse item.RegistryHold OrElse heldKeys.Contains(item.Key) Then Continue For
            Dim prof = GetCachedProfile(item.Path)
            Dim runsDir = ResolveRepoFile(item.Path, prof.QueueRunsDir)
            If runsDir <> "" Then requests.Add(New KeyValuePair(Of String, String)(runsDir, "runs-*.jsonl"))
        Next
    End Sub

    ' Prefetches STOP*, worker-*.json, and active repos' runs-*.jsonl folders with one `filedo list --items-from` call.
    Public Shared Function ListRefreshFiles(Optional queue As QueueSnapshot = Nothing) As Dictionary(Of String, String())
        Dim requests As New List(Of KeyValuePair(Of String, String))()
        Dim root = PortfolioRoot
        If Not String.IsNullOrWhiteSpace(root) Then
            requests.Add(New KeyValuePair(Of String, String)(root, "STOP*"))
            requests.Add(New KeyValuePair(Of String, String)(Path.Combine(root, "run"), "worker-*.json"))
        End If
        AddRepoRunRequests(requests, queue)
        Return FileDoCli.ListChildFilesBatch(requests)
    End Function

    ' STOP and targeted STOP-* JSON files written by 'pq stop', plus PAUSE written by 'pq pause'.
    Public Shared Function GetStopInfo(Optional listings As Dictionary(Of String, String()) = Nothing) As StopInfo
        Dim info As New StopInfo()
        Dim root = PortfolioRoot
        If listings Is Nothing AndAlso Not Directory.Exists(root) Then Return info

        info.Paused = File.Exists(Path.Combine(root, "PAUSE"))
        Try
            For Each file In GetListedFiles(listings, root, "STOP*")
                Dim name = Path.GetFileName(file)
                If String.Equals(name, "STOP", StringComparison.Ordinal) Then
                    info.Present = True
                    info.Level = ReadStopLevel(file)
                    Continue For
                End If
                Dim mTarget = TargetStopPattern.Match(name)
                If mTarget.Success Then
                    info.TargetStops.Add(New TargetStopInfo With {
                        .Kind = mTarget.Groups(1).Value,
                        .Target = mTarget.Groups(2).Value,
                        .Level = ReadStopLevel(file)
                    })
                    Continue For
                End If
                Dim mTicket = TicketStopPattern.Match(name)
                If mTicket.Success Then
                    info.TargetStops.Add(New TargetStopInfo With {
                        .Kind = "ticket",
                        .Target = $"{mTicket.Groups(1).Value}:{mTicket.Groups(2).Value}",
                        .Level = ReadStopLevel(file)
                    })
                End If
            Next
        Catch
        End Try
        Return info
    End Function

    Public Shared Function GetStopLevelRank(level As String) As Integer
        Select Case If(level, "").Trim().ToLowerInvariant()
            Case "drain" : Return 1
            Case "pass" : Return 2
            Case "halt" : Return 3
            Case "kill" : Return 4
            Case Else : Return 2
        End Select
    End Function

    Public Shared Function GetDirectWorkerStopLevel(stopInfo As StopInfo, slot As Integer) As String
        If stopInfo Is Nothing OrElse stopInfo.TargetStops Is Nothing OrElse slot <= 0 Then Return ""
        Dim slotText = slot.ToString(CultureInfo.InvariantCulture)
        Dim best As String = ""
        Dim bestRank As Integer = 0
        For Each ts In stopInfo.TargetStops
            If ts Is Nothing Then Continue For
            If String.Equals(ts.Kind, "worker", StringComparison.Ordinal) AndAlso String.Equals(ts.Target, slotText, StringComparison.Ordinal) Then
                Dim norm = If(ts.Level, "pass").Trim().ToLowerInvariant()
                If Not ValidStopLevels.Contains(norm) Then norm = "pass"
                Dim r = GetStopLevelRank(norm)
                If best = "" OrElse r > bestRank Then
                    best = norm
                    bestRank = r
                End If
            End If
        Next
        Return best
    End Function

    Public Shared Function GetEffectiveWorkerStopLevel(stopInfo As StopInfo, worker As WorkerInfo) As String
        If stopInfo Is Nothing OrElse worker Is Nothing Then Return ""
        Dim best As String = ""
        Dim bestRank As Integer = 0
        Dim consider = Sub(rawLevel As String)
                           Dim norm = If(rawLevel, "pass").Trim().ToLowerInvariant()
                           If Not ValidStopLevels.Contains(norm) Then norm = "pass"
                           Dim r = GetStopLevelRank(norm)
                           If best = "" OrElse r > bestRank Then
                               best = norm
                               bestRank = r
                           End If
                       End Sub
        If stopInfo.Present Then consider(stopInfo.Level)
        If stopInfo.TargetStops IsNot Nothing Then
            Dim slotText = worker.Slot.ToString(CultureInfo.InvariantCulture)
            Dim repo = If(worker.Repository, "")
            Dim ticketKey = If(repo <> "" AndAlso worker.Ticket <> "", $"{repo}:{worker.Ticket}", "")
            Dim carry = If(worker.DrainCarry, "")
            Dim carryRepo = ""
            If carry <> "" Then
                Dim colon = carry.IndexOf(":"c)
                If colon > 0 Then carryRepo = carry.Substring(0, colon)
            End If
            If repo = "" AndAlso carryRepo <> "" Then repo = carryRepo
            If ticketKey = "" AndAlso carry <> "" Then ticketKey = carry
            Dim agent = If(worker.Agent, "")
            For Each ts In stopInfo.TargetStops
                If ts Is Nothing Then Continue For
                Dim hit = False
                Select Case ts.Kind
                    Case "worker"
                        hit = (worker.Slot > 0 AndAlso String.Equals(ts.Target, slotText, StringComparison.Ordinal))
                    Case "repo"
                        hit = (repo <> "" AndAlso String.Equals(ts.Target, repo, StringComparison.Ordinal))
                    Case "agent"
                        hit = (agent <> "" AndAlso String.Equals(ts.Target, agent, StringComparison.Ordinal))
                    Case "ticket"
                        hit = (ticketKey <> "" AndAlso String.Equals(ts.Target, ticketKey, StringComparison.Ordinal))
                End Select
                If hit Then consider(ts.Level)
            Next
        End If
        Return best
    End Function

    Public Shared Function FormatWorkerStopLabel(level As String) As String
        Select Case If(level, "").Trim().ToLowerInvariant()
            Case "drain" : Return "Draining"
            Case "pass" : Return "After pass"
            Case "halt" : Return "Halting"
            Case "kill" : Return "Killing"
            Case Else : Return ""
        End Select
    End Function

    Public Shared Function FormatWorkerPinModeLabel(worker As WorkerInfo) As String
        If worker Is Nothing Then Return ""
        Dim pinned = If(worker.PinnedRepo, "").Trim()
        If pinned = "" Then Return ""
        Dim mode = If(worker.WorkMode, "")
        If Not (String.Equals(mode, "pinned", StringComparison.Ordinal) OrElse
                String.Equals(mode, "fallback", StringComparison.Ordinal) OrElse
                String.Equals(mode, "idle", StringComparison.Ordinal)) Then Return ""
        If worker.StrictRepo AndAlso String.Equals(mode, "fallback", StringComparison.Ordinal) Then Return ""
        If worker.StrictRepo Then
            Return If(String.Equals(mode, "idle", StringComparison.Ordinal), "strict, idle", "strict, pinned")
        End If
        If String.Equals(mode, "fallback", StringComparison.Ordinal) Then Return "general fallback"
        Return mode
    End Function

    Public Shared Function FormatWorkerPinLabel(worker As WorkerInfo) As String
        Dim modeLabel = FormatWorkerPinModeLabel(worker)
        If modeLabel = "" Then Return ""
        Return $"pinned={worker.PinnedRepo.Trim()} [{modeLabel}]"
    End Function

    ' ---- providers ----

    ' The order in which providers spend tokens, 'codex > claude', each marked while its usage limit is spent:
    Private Shared Function GetHoldsStamp(root As String) As String
        If String.IsNullOrWhiteSpace(root) Then Return "none"
        Dim regStamp = GetFileStamp(Path.Combine(root, "repos.json"))
        Dim holdsDir = Path.Combine(root, "holds")
        If Not Directory.Exists(holdsDir) Then Return regStamp & "|noholds"
        Try
            Dim files = GetListedFiles(Nothing, holdsDir, "*.json")
            Array.Sort(files, StringComparer.OrdinalIgnoreCase)
            Dim sb As New StringBuilder(regStamp)
            For Each f In files
                sb.Append("|"c).Append(GetFileStamp(f))
            Next
            Return sb.ToString()
        Catch
            Return regStamp & "|err"
        End Try
    End Function

    Public Shared Function FormatProviderLineFromLimits(limits As ProviderLimitsSnapshot, Optional compact As Boolean = False) As String
        If limits Is Nothing OrElse limits.Pools Is Nothing Then Return ""
        Dim ordered = limits.Pools.Where(Function(p) p IsNot Nothing AndAlso p.OrderPosition > 0).OrderBy(Function(p) p.OrderPosition).ToList()
        If ordered.Count = 0 Then Return ""
        Dim nowUtc = DateTimeOffset.UtcNow
        Dim entries As New List(Of (Name As String, Mark As String))()
        For Each pool In ordered
            Dim mark = ""
            If pool.Held AndAlso pool.HoldUntil.HasValue AndAlso pool.HoldUntil.Value > nowUtc Then
                Dim hhmm = pool.HoldUntil.Value.LocalDateTime.ToString("HH:mm")
                If String.Equals(pool.HoldKind, "probe", StringComparison.OrdinalIgnoreCase) Then
                    mark = If(compact, $" (probe {hhmm})", $" (limit spent, probe {hhmm})")
                Else
                    mark = If(compact, $" (until {hhmm})", $" (limit spent until {hhmm})")
                End If
            End If
            entries.Add((pool.Agent, mark))
        Next
        If Not compact Then
            Return String.Join(" > ", entries.Select(Function(x) x.Name & x.Mark))
        End If
        Dim parts As New List(Of String)()
        Dim i = 0
        While i < entries.Count
            Dim cur = entries(i)
            If cur.Mark <> "" Then
                parts.Add(cur.Name & cur.Mark)
                i += 1
                Continue While
            End If
            Dim family = ProviderFamily(cur.Name)
            Dim count = 1
            While i + count < entries.Count AndAlso entries(i + count).Mark = "" AndAlso String.Equals(ProviderFamily(entries(i + count).Name), family, StringComparison.Ordinal)
                count += 1
            End While
            parts.Add(If(count > 1, $"{cur.Name} (+{count - 1})", cur.Name))
            i += count
        End While
        Dim joined = String.Join(" > ", parts)
        Return If(joined.Length > 95, joined.Substring(0, 93) & "..", joined)
    End Function

    ' agentOrder in repos.json (claude alone when absent) and holds\<agent>.json, as lib/agents.ps1 writes them.
    ' A hold without a reset time is polled after limitPollMinutes from the agent record (30 default).
    Public Shared Function GetProviderLine(Optional compact As Boolean = False) As String
        Try
            Dim minuteBucket = DateTimeOffset.UtcNow.ToUnixTimeSeconds() \ 60L
            Dim stamp = GetHoldsStamp(PortfolioRoot)
            SyncLock StateCacheLock
                If _cachedProviderLineStamp = stamp AndAlso _cachedProviderLineMinute = minuteBucket Then
                    Return If(compact, _cachedProviderLineCompact, _cachedProviderLineFull)
                End If
            End SyncLock

            Dim reg = GetCachedRegistry()
            Dim entries As New List(Of (Name As String, CompactMark As String, FullMark As String))()
            For Each name In reg.AgentOrder
                Dim cMark As String = ""
                Dim fMark As String = ""
                Dim holdFile = Path.Combine(PortfolioRoot, "holds", name & ".json")
                If File.Exists(holdFile) Then
                    Dim pollMinutes = 30
                    If Not reg.AgentPollMinutes.TryGetValue(name, pollMinutes) OrElse pollMinutes <= 0 Then pollMinutes = 30
                    Using h = ReadJson(holdFile)
                        If h IsNot Nothing Then
                            Dim untilText = Str(h.RootElement, "until")
                            Dim moment As DateTimeOffset
                            If untilText <> "" Then
                                If DateTimeOffset.TryParse(untilText, CultureInfo.InvariantCulture, DateTimeStyles.None, moment) AndAlso moment > DateTimeOffset.UtcNow Then
                                    Dim hhmm = moment.LocalDateTime.ToString("HH:mm")
                                    cMark = $" (until {hhmm})"
                                    fMark = $" (limit spent until {hhmm})"
                                End If
                            ElseIf DateTimeOffset.TryParse(Str(h.RootElement, "writtenAt"), CultureInfo.InvariantCulture, DateTimeStyles.None, moment) Then
                                Dim probe = moment.AddMinutes(pollMinutes)
                                If probe > DateTimeOffset.UtcNow Then
                                    Dim hhmm = probe.LocalDateTime.ToString("HH:mm")
                                    cMark = $" (probe {hhmm})"
                                    fMark = $" (limit spent, probe {hhmm})"
                                End If
                            End If
                        End If
                    End Using
                End If
                entries.Add((name, cMark, fMark))
            Next

            Dim fullLine = String.Join(" > ", entries.Select(Function(x) x.Name & x.FullMark))
            ' Compact consecutive unheld sibling records sharing a family prefix (e.g. gemini, gemini-argon, ..) so the
            ' window caption never overflows; any limit-held sibling stays explicit.
            Dim parts As New List(Of String)()
            Dim i = 0
            While i < entries.Count
                Dim cur = entries(i)
                If cur.CompactMark <> "" Then
                    parts.Add(cur.Name & cur.CompactMark)
                    i += 1
                    Continue While
                End If
                Dim family = ProviderFamily(cur.Name)
                Dim count = 1
                While i + count < entries.Count AndAlso entries(i + count).CompactMark = "" AndAlso String.Equals(ProviderFamily(entries(i + count).Name), family, StringComparison.Ordinal)
                    count += 1
                End While
                parts.Add(If(count > 1, $"{cur.Name} (+{count - 1})", cur.Name))
                i += count
            End While
            Dim joined = String.Join(" > ", parts)
            Dim compactLine = If(joined.Length > 95, joined.Substring(0, 93) & "..", joined)

            SyncLock StateCacheLock
                _cachedProviderLineStamp = stamp
                _cachedProviderLineMinute = minuteBucket
                _cachedProviderLineCompact = compactLine
                _cachedProviderLineFull = fullLine
            End SyncLock

            Return If(compact, compactLine, fullLine)
        Catch
            Return ""
        End Try
    End Function

    Private Shared Function ProviderFamily(name As String) As String
        Dim dash = name.IndexOf("-"c)
        Return If(dash > 0, name.Substring(0, dash), name)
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

    Public Shared Function GetKnownProviderMeta(agentName As String) As (ProviderId As String, ProviderLabel As String, DefaultPlan As String)
        Select Case If(agentName, "").Trim()
            Case "codex"
                Return ("openai", "OpenAI (Codex)", "Subscription")
            Case "claude"
                Return ("anthropic", "Anthropic (Claude)", "Subscription")
            Case "claude-api"
                Return ("anthropic-api", "Anthropic API credits (Claude)", "API credits")
            Case "gemini-claude"
                Return ("gemini", "Google (Gemini)", "Subscription")
            Case "gemini"
                Return ("gemini", "Google (Gemini)", "Subscription")
            Case "zai"
                Return ("zai", "z.ai (GLM)", "Subscription")
            Case "mistral"
                Return ("mistral", "Mistral (Vibe, GLM)", "Subscription")
            Case "muse"
                Return ("meta", "Meta (Muse Code)", "Subscription")
            Case "gemini-plan"
                Return ("gemini-plan", "Google AI Ultra plan (OpenCode)", "Subscription")
            Case Else
                Dim clean = If(agentName, "").Trim()
                Return (clean, clean, "Subscription")
        End Select
    End Function

    Public Shared Function FormatPlanLabel(costTier As String, agentName As String) As String
        Select Case If(costTier, "").Trim().ToLowerInvariant()
            Case "metered"
                Return "API credits"
            Case "subscription"
                Return "Subscription"
            Case "flat"
                Return "Flat plan"
            Case Else
                Return GetKnownProviderMeta(agentName).DefaultPlan
        End Select
    End Function

    Public Shared Function FormatCountdown(target As DateTimeOffset, now As DateTimeOffset) As String
        Dim remaining = target - now
        If remaining.TotalSeconds <= 0 Then Return "now"
        Dim totalMinutes = CInt(Math.Ceiling(remaining.TotalMinutes))
        If totalMinutes < 60 Then Return $"in {totalMinutes.ToString(CultureInfo.InvariantCulture)}m"
        Dim totalHours = CInt(Math.Floor(remaining.TotalHours))
        Dim mins = CInt(Math.Floor(remaining.TotalMinutes)) Mod 60
        If totalHours < 24 Then
            Return $"in {totalHours.ToString(CultureInfo.InvariantCulture)}h {mins.ToString(CultureInfo.InvariantCulture)}m"
        End If
        Dim days = CInt(Math.Floor(remaining.TotalDays))
        Dim hrs = totalHours Mod 24
        Return $"in {days.ToString(CultureInfo.InvariantCulture)}d {hrs.ToString(CultureInfo.InvariantCulture)}h"
    End Function

    Private Shared Function ParseOptionalIso(text As String) As DateTimeOffset?
        If String.IsNullOrWhiteSpace(text) Then Return Nothing
        Dim parsed As DateTimeOffset
        If DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, parsed) Then
            Return parsed
        End If
        Return Nothing
    End Function

    Private Shared Function ReadClaudeWeeklyCache() As (HasCache As Boolean, Ok As Boolean, Used As Double?, ResetsAt As DateTimeOffset?, ReadAt As DateTimeOffset?, Why As String)
        Dim cachePath = Path.Combine(PortfolioRoot, "run", "claude-weekly.json")
        If Not File.Exists(cachePath) Then Return (False, False, Nothing, Nothing, Nothing, "")
        Try
            Using doc = ReadJson(cachePath)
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

    Private Shared Sub Populate24hAgentStats(byAgent As Dictionary(Of String, ProviderPoolStatus), nowUtc As DateTimeOffset)
        Dim runsFile = Path.Combine(PortfolioRoot, "runs.jsonl")
        If Not File.Exists(runsFile) Then Return
        Dim cutoff = nowUtc.AddHours(-24)
        Dim lines As String()
        Try
            lines = ReadTailLines(runsFile, 256 * 1024)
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
                    Dim pool As ProviderPoolStatus = Nothing
                    If Not byAgent.TryGetValue(agent, pool) Then Continue For
                    Dim fin = ParseOptionalIso(Str(r, "finishedAt"))
                    If Not fin.HasValue OrElse fin.Value < cutoff Then Continue For
                    pool.Passes24h += 1
                    If String.Equals(Str(r, "outcome"), "limit-hit", StringComparison.OrdinalIgnoreCase) Then
                        pool.LimitHits24h += 1
                    End If
                    Dim costEl As JsonElement
                    Dim costVal As Double
                    If r.TryGetProperty("costUsd", costEl) AndAlso costEl.ValueKind = JsonValueKind.Number AndAlso costEl.TryGetDouble(costVal) AndAlso costVal >= 0 Then
                        pool.CostUsd24h += costVal
                    End If
                End Using
            Catch
            End Try
        Next
    End Sub

    Private Shared Sub SortProviderPools(pools As List(Of ProviderPoolStatus))
        pools.Sort(Function(a, b)
                       Dim aOrd = If(a.OrderPosition > 0, a.OrderPosition, Integer.MaxValue)
                       Dim bOrd = If(b.OrderPosition > 0, b.OrderPosition, Integer.MaxValue)
                       Dim cmp = aOrd.CompareTo(bOrd)
                       If cmp <> 0 Then Return cmp
                       Return String.Compare(a.Agent, b.Agent, StringComparison.OrdinalIgnoreCase)
                   End Function)
    End Sub

    Public Shared Function GetProviderLimitsLocalSnapshot() As ProviderLimitsSnapshot
        Dim snap As New ProviderLimitsSnapshot With {.ReadAt = DateTime.Now}
        Dim nowUtc = DateTimeOffset.UtcNow
        Dim reg = GetCachedRegistry()
        Dim root = PortfolioRoot
        Dim listings As Dictionary(Of String, String()) = Nothing
        If Not String.IsNullOrWhiteSpace(root) Then
            listings = FileDoCli.ListChildFilesBatch({
                New KeyValuePair(Of String, String)(root, "STOP*"),
                New KeyValuePair(Of String, String)(Path.Combine(root, "run"), "worker-*.json")
            })
        End If
        Dim stopInfo = GetStopInfo(listings)
        Dim agentStops As New Dictionary(Of String, String)(StringComparer.Ordinal)
        For Each ts In stopInfo.TargetStops
            If String.Equals(ts.Kind, "agent", StringComparison.Ordinal) Then
                agentStops(ts.Target) = ts.Level
            End If
        Next

        Dim workers = GetActiveWorkers(listings)
        Dim liveByAgent As New Dictionary(Of String, List(Of String))(StringComparer.Ordinal)
        For Each w In workers
            If Not w.Alive OrElse String.IsNullOrWhiteSpace(w.Agent) Then Continue For
            Dim list As List(Of String) = Nothing
            If Not liveByAgent.TryGetValue(w.Agent, list) Then
                list = New List(Of String)()
                liveByAgent(w.Agent) = list
            End If
            Dim target = If(w.Repository <> "" AndAlso w.Ticket <> "", $"{w.Repository}:{w.Ticket}",
                            If(w.DrainCarry <> "", w.DrainCarry, $"slot {w.Slot}"))
            list.Add(target)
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
        For Each known In {"codex", "claude", "claude-api", "gemini-claude", "gemini", "zai", "mistral", "muse", "gemini-plan"}
            If seen.Add(known) Then agentNames.Add(known)
        Next

        Dim rawByName = reg.Agents.GroupBy(Function(a) a.Name, StringComparer.Ordinal).ToDictionary(Function(g) g.Key, Function(g) g.First(), StringComparer.Ordinal)

        For Each name In agentNames
            Dim meta = GetKnownProviderMeta(name)
            Dim raw As RawAgentEntry = Nothing
            Dim hasRec = rawByName.TryGetValue(name, raw)
            Dim orderPos = reg.AgentOrder.IndexOf(name) + 1
            Dim pool As New ProviderPoolStatus With {
                .ProviderId = meta.ProviderId,
                .ProviderLabel = meta.ProviderLabel,
                .Agent = name,
                .OrderPosition = orderPos,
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

            Dim holdFile = Path.Combine(PortfolioRoot, "holds", name & ".json")
            If File.Exists(holdFile) Then
                Try
                    Using h = ReadJson(holdFile)
                        If h IsNot Nothing AndAlso h.RootElement.ValueKind = JsonValueKind.Object Then
                            Dim hr = h.RootElement
                            Dim untilDt = ParseOptionalIso(Str(hr, "until"))
                            Dim writtenDt = ParseOptionalIso(Str(hr, "writtenAt"))
                            Dim resetSrc = Str(hr, "resetSource")
                            If resetSrc <> "log" AndAlso resetSrc <> "guessed" Then
                                resetSrc = If(untilDt.HasValue, "log", "guessed")
                            End If
                            If untilDt.HasValue Then
                                If untilDt.Value > nowUtc Then
                                    pool.Held = True
                                    pool.HoldUntil = untilDt
                                    pool.HoldKind = "resets"
                                    pool.ResetSource = resetSrc
                                    pool.HoldWrittenAt = writtenDt
                                    pool.HoldPass = Str(hr, "pass")
                                End If
                            ElseIf writtenDt.HasValue Then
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
                    pool.WeeklyUnread = False
                    pool.WeeklyWhy = ""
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
        SortProviderPools(snap.Pools)
        Return snap
    End Function

    Public Shared Function MergeProviderAgentsJson(snapshot As ProviderLimitsSnapshot, json As String) As ProviderLimitsSnapshot
        Dim target = If(snapshot, New ProviderLimitsSnapshot With {.ReadAt = DateTime.Now})
        If String.IsNullOrWhiteSpace(json) Then Return target
        Dim byAgent = target.Pools.GroupBy(Function(p) p.Agent, StringComparer.Ordinal).ToDictionary(Function(g) g.Key, Function(g) g.First(), StringComparer.Ordinal)

        Using doc = JsonDocument.Parse(json.Trim())
            If doc.RootElement.ValueKind <> JsonValueKind.Array Then Return target
            For Each item In doc.RootElement.EnumerateArray()
                Dim provId = Str(item, "id")
                Dim provLabel = Str(item, "label")
                Dim cliFound = Bool(item, "cliFound", False)
                Dim cliNote = Str(item, "cliNote")

                Dim reserveEl As JsonElement
                Dim hasReserve = item.TryGetProperty("reserve", reserveEl) AndAlso reserveEl.ValueKind = JsonValueKind.Object

                Dim poolsEl As JsonElement
                If item.TryGetProperty("pools", poolsEl) AndAlso poolsEl.ValueKind = JsonValueKind.Array Then
                    For Each pe In poolsEl.EnumerateArray()
                        Dim agentName = Str(pe, "agent")
                        If agentName = "" Then Continue For
                        Dim pool As ProviderPoolStatus = Nothing
                        If Not byAgent.TryGetValue(agentName, pool) Then
                            pool = New ProviderPoolStatus With {.Agent = agentName}
                            byAgent(agentName) = pool
                            target.Pools.Add(pool)
                        End If
                        If provId <> "" Then pool.ProviderId = provId
                        If provLabel <> "" Then pool.ProviderLabel = provLabel
                        pool.CliFound = cliFound
                        pool.CliNote = cliNote
                        pool.HasRecord = Bool(pe, "record", pool.HasRecord)
                        pool.OrderPosition = CInt(Num(pe, "orderPosition", pool.OrderPosition))
                        Dim ct = Str(pe, "costTier")
                        If ct <> "" Then pool.CostTier = ct
                        Dim mp = CInt(Num(pe, "maxParallel", pool.MaxParallel))
                        If mp >= 0 Then pool.MaxParallel = mp
                        pool.LiveWorkers = CInt(Num(pe, "liveWorkers", pool.LiveWorkers))
                        pool.Stopped = Bool(pe, "stopped", pool.Stopped)
                        pool.StopLevel = Str(pe, "stopLevel")
                        pool.Held = Bool(pe, "held", False)
                        pool.HoldUntil = If(pool.Held, ParseOptionalIso(Str(pe, "holdUntil")), Nothing)
                        pool.HoldKind = If(pool.Held, Str(pe, "holdKind"), "")
                        pool.ResetSource = If(pool.Held, Str(pe, "resetSource"), "")
                        pool.HoldWrittenAt = If(pool.Held, ParseOptionalIso(Str(pe, "holdWrittenAt")), Nothing)
                        pool.HoldPass = If(pool.Held, Str(pe, "holdPass"), "")
                        Dim pollMin = CInt(Num(pe, "limitPollMinutes", pool.LimitPollMinutes))
                        If pollMin > 0 Then pool.LimitPollMinutes = pollMin
                        pool.Ceiling = CInt(Num(pe, "ceiling", pool.Ceiling))
                        pool.NoOpus = Bool(pe, "noOpus", pool.NoOpus)
                        If hasReserve AndAlso String.Equals(agentName, "claude", StringComparison.Ordinal) Then
                            ApplyReserveJson(pool, reserveEl)
                        End If
                    Next
                Else
                    Dim fallbackAgent = Str(item, "agent")
                    If fallbackAgent = "" Then Continue For
                    Dim pool As ProviderPoolStatus = Nothing
                    If Not byAgent.TryGetValue(fallbackAgent, pool) Then
                        pool = New ProviderPoolStatus With {.Agent = fallbackAgent}
                        byAgent(fallbackAgent) = pool
                        target.Pools.Add(pool)
                    End If
                    If provId <> "" Then pool.ProviderId = provId
                    If provLabel <> "" Then pool.ProviderLabel = provLabel
                    pool.CliFound = cliFound
                    pool.CliNote = cliNote
                    pool.HasRecord = Bool(item, "record", pool.HasRecord)
                    pool.Held = Bool(item, "held", False)
                    pool.HoldUntil = If(pool.Held, ParseOptionalIso(Str(item, "holdUntil")), Nothing)
                    pool.HoldKind = If(pool.Held, Str(item, "holdKind"), "")
                    If hasReserve AndAlso String.Equals(fallbackAgent, "claude", StringComparison.Ordinal) Then
                        ApplyReserveJson(pool, reserveEl)
                    End If
                End If
            Next
        End Using

        SortProviderPools(target.Pools)
        target.ReadAt = DateTime.Now
        Return target
    End Function

    Private Shared Sub ApplyReserveJson(pool As ProviderPoolStatus, reserveEl As JsonElement)
        pool.ReservePercent = CInt(Num(reserveEl, "percent", pool.ReservePercent))
        pool.ReserveMark = CInt(Num(reserveEl, "mark", 100 - pool.ReservePercent))
        pool.NoOpus = Bool(reserveEl, "noOpus", pool.NoOpus)
        pool.ReserveBlocked = Bool(reserveEl, "blocked", pool.ReserveBlocked)
        Dim usedEl As JsonElement
        If reserveEl.TryGetProperty("used", usedEl) AndAlso usedEl.ValueKind = JsonValueKind.Number Then
            Dim u As Double
            If usedEl.TryGetDouble(u) Then pool.WeeklyUsed = u
        End If
        Dim untilDt = ParseOptionalIso(Str(reserveEl, "until"))
        If untilDt.HasValue Then pool.WeeklyUntil = untilDt
        Dim readAtDt = ParseOptionalIso(Str(reserveEl, "readAt"))
        If readAtDt.HasValue Then pool.WeeklyReadAt = readAtDt
        pool.WeeklyUnread = Bool(reserveEl, "unread", pool.WeeklyUnread)
        Dim why = Str(reserveEl, "why")
        If why <> "" OrElse Not pool.WeeklyUnread Then pool.WeeklyWhy = why
    End Sub

    ' ---- PORTFOLIO_QUEUE.md (the grammar of lib/queue-file.ps1 Get-PqQueueLine) ----

    Private Shared ReadOnly RowPattern As New Regex("^(?<repo>[a-z][a-z0-9-]*)(?::(?<id>\*|[^\s:#_]+)(?:_[^\s#]*)?)?$")
    Private Shared ReadOnly HeaderPattern As New Regex("^ticket\s+changed\s+status$")
    ' The columns after the token: 'yy-MM-dd HH:mm  <status>' as the sync writes them, and 'yyyy-MM-dd HH:mm  <status>' as
    ' the rows added by hand or by the project's own tools carry them - the file holds both. The status word follows the
    ' optional changed date and time ('26-10-29 01:37  Approved', '2026-10-29 11:10  Draft', '26-10-29  Approved',
    ' 'Approved (owner order..)'); the rest of the line is a note. A date this pattern does not skip leaves the status
    ' empty, and an empty status is counted as runnable.
    Private Shared ReadOnly StatusPattern As New Regex("^(?:(?:\d{4}|\d{2})-\d{2}-\d{2}(?:\s+\d{2}:\d{2})?\s+)?(?<status>In Progress|[A-Za-z]+)")
    Private Shared ReadOnly PinMarkerPattern As New Regex("(?:^|\s)#\s*pin\b", RegexOptions.IgnoreCase Or RegexOptions.CultureInvariant)

    ' The statuses the picker offers on their own (spec-next-preflight.ps1 $eligibleStatuses), less BlockByOtherTask,
    ' which it offers only once the blocker is closed - in a night's queue almost never. A row with no status column
    ' is counted: the ledger, not the file, decides it.
    Private Shared ReadOnly RunnableStatuses As New HashSet(Of String)(
        {"Draft", "Approved", "Tactical", "In Progress", "Partial", "Broken"}, StringComparer.Ordinal)

    ' A ticket row the runner would take, judged from the queue file alone; pq dry-run asks the pickers for the exact plan.
    Public Shared Function IsRunnable(row As QueueRow) As Boolean
        Return row.Id IsNot Nothing AndAlso (String.IsNullOrEmpty(row.Status) OrElse RunnableStatuses.Contains(row.Status))
    End Function

    Public Shared Function ReadQueue() As QueueSnapshot
        Dim qPath = GetPortfolioQueuePath()
        Dim stamp = GetFileStamp(qPath)
        SyncLock StateCacheLock
            If _cachedQueue IsNot Nothing AndAlso _cachedQueue.Stamp = stamp Then Return _cachedQueue
        End SyncLock

        Dim snap As New QueueSnapshot With {.Stamp = stamp}
        If Not File.Exists(qPath) Then
            SyncLock StateCacheLock
                _cachedQueue = snap
            End SyncLock
            Return snap
        End If
        snap.Present = True

        Dim text As String
        Try
            text = ReadAllTextShared(qPath)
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
                If Not Long.TryParse(body, package) OrElse package >= Unscheduled Then package = Unscheduled - 1
                inHold = False
                Continue For
            End If
            If body = "--" Then
                package = Unscheduled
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
                .Line = lineNo,
                .IsPinned = (idGroup.Success AndAlso idGroup.Value <> "*" AndAlso PinMarkerPattern.IsMatch(line))
            }
            If parts.Length > 1 Then
                Dim sm = StatusPattern.Match(String.Join(" ", parts.Skip(1)))
                If sm.Success Then row.Status = sm.Groups("status").Value
            End If

            If Not If(inHold, seenHeld, seenActive).Add(row.Target) Then Continue For
            If inHold Then snap.Held.Add(row) Else snap.Rows.Add(row)
        Next

        snap.Rows = snap.Rows.OrderBy(Function(r) r.Package).ThenBy(Function(r) r.Line).ToList()
        SyncLock StateCacheLock
            _cachedQueue = snap
        End SyncLock
        Return snap
    End Function

    ' ---- idle-run series (the walk of batch/_idle-runs.ps1 Get-IdleRunMap) ----

    ' Outcomes that count as idle when the repository's profile (runner.idleOutcomes) does not say, and the outcomes that
    ' are neutral: a run that ended on the account's usage limit, a claim lost before the launch, a failed launch, an
    ' agy.exe idle background-task stall, an honest self-yield handoff, or an independent cross-model audit pass/bounce
    ' say nothing about the ticket, so the walk steps over them (TASK-FLOW rule 24, 0.67, 0.73, 0.74).
    Private Shared ReadOnly IdleDefaultOutcomes As String() = {"ok", "timeout", "ceiling-hit", "claim-lost", "no-progress", "no-progress-or-claim-lost"}
    ' One outcome under two spellings (TASK-FLOW 0.51): a set that names either counts both.
    Private Shared ReadOnly IdleUnmovedSpellings As String() = {"no-progress", "no-progress-or-claim-lost"}
    ' A runner's stop of a child that worked the ticket (TASK-FLOW 0.56 item F): a set that names timeout counts ceiling-hit.
    Private Shared ReadOnly IdleCeilingKin As String() = {"timeout", "ceiling-hit"}
    Private Shared ReadOnly IdleNeutralOutcomes As String() = {"limit-hit", "claim-lost-before-launch", "launch-failed", "idle-stall", "self-yield", "drift-requeue", "device-wait", "cross-audit-pass", "cross-audit-bounce"}
    Private Shared ReadOnly IdleParkedStatuses As String() = {"BlockQuestions", "BlockExternal", "BlockByOtherTask"}
    ' The lift (_idle-runs.ps1 Test-IdleRunLifted): a spec file written more than this long after the newest counted run
    ' ended was edited since, and its ticket is not held.
    Private Const IdleLiftGraceSeconds As Double = 60

    Private Class IdleRun
        Public At As DateTime
        Public Moved As Boolean
        Public Outcome As String
        Public StatusBefore As String
        Public StatusAfter As String
    End Class

    ' What the journals alone say: every ticket at or past the threshold, with the finishedAt of its newest counted run.
    Private Class IdleSeries
        Public Signature As String = ""
        Public Held As New Dictionary(Of String, DateTime)(StringComparer.OrdinalIgnoreCase)
    End Class

    Private Shared ReadOnly IdleCache As New Dictionary(Of String, IdleSeries)(StringComparer.OrdinalIgnoreCase)
    ' ledger file -> (its length and write time, ticket id -> the row's `file`)
    Private Shared ReadOnly LedgerFileCache As New Dictionary(Of String, KeyValuePair(Of String, Dictionary(Of String, String)))(StringComparer.OrdinalIgnoreCase)

    ' The tickets of one repository the pickers pass over automatically (spec-next-preflight 'idle-hold'): the last
    ' runner.idleRunThreshold counted runs (2 unless the profile says) left the ticket idle, and its spec file was not
    ' edited since. Walk the journal's finishedAt order backwards to the first move that is not a repeat park.
    ' TASK-FLOW rule 24 counts a park whose destination occurs in either status of the previous three rows. The
    ' result is cached until a journal
    ' or the profile changes. The lift is asked on every call, because an edit of a spec file changes neither. Empty for
    ' a repository without journals.
    Public Shared Function GetIdleHeldIds(repoPath As String, Optional listings As Dictionary(Of String, String()) = Nothing) As HashSet(Of String)
        Dim result As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        If String.IsNullOrWhiteSpace(repoPath) Then Return result
        Try
            Dim prof = GetCachedProfile(repoPath)
            Dim runsRel = prof.QueueRunsDir
            Dim ledgerRel = prof.Journal
            Dim threshold = prof.IdleThreshold
            Dim outcomes As String() = If(prof.IdleOutcomes, IdleDefaultOutcomes)

            If outcomes.Intersect(IdleUnmovedSpellings).Any() Then outcomes = outcomes.Union(IdleUnmovedSpellings).ToArray()
            If outcomes.Contains(IdleCeilingKin(0)) Then outcomes = outcomes.Union(IdleCeilingKin).ToArray()

            Dim runsDir = ResolveRepoFile(repoPath, runsRel)
            If runsDir = "" OrElse (listings Is Nothing AndAlso Not Directory.Exists(runsDir)) Then Return result
            Dim files = GetListedFiles(listings, runsDir, "runs-*.jsonl")
            If files.Length > 1 Then
                files = DirectCast(files.Clone(), String())
                Array.Sort(files, StringComparer.OrdinalIgnoreCase)
            End If

            Dim sig As New StringBuilder()
            sig.Append(runsDir).Append("#"c).Append(threshold).Append("#"c).Append(String.Join(",", outcomes))
            For Each f In files
                Dim fi As New FileInfo(f)
                sig.Append("|"c).Append(f).Append(":"c).Append(fi.Length).Append(":"c).Append(fi.LastWriteTimeUtc.Ticks)
            Next
            Dim signature = sig.ToString()
            Dim series As IdleSeries = Nothing
            SyncLock IdleCache
                Dim hit As IdleSeries = Nothing
                If IdleCache.TryGetValue(repoPath, hit) AndAlso hit.Signature = signature Then series = hit
            End SyncLock

            If series Is Nothing Then
                series = New IdleSeries With {.Signature = signature}
                Dim byId As New Dictionary(Of String, List(Of IdleRun))(StringComparer.OrdinalIgnoreCase)
                For Each f In files
                    Dim lines As String()
                    Try
                        lines = ReadAllTextShared(f).Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries)
                    Catch
                        Continue For
                    End Try
                    For Each line In lines
                        ' A half-written last line is normal while a run appends; one unreadable record can only shorten a series.
                        Try
                            Using doc = JsonDocument.Parse(line)
                                Dim id = Str(doc.RootElement, "id")
                                If String.IsNullOrWhiteSpace(id) Then Continue For
                                Dim at = DateTime.MinValue
                                If Not DateTime.TryParse(Str(doc.RootElement, "finishedAt"), CultureInfo.InvariantCulture, DateTimeStyles.None, at) Then at = DateTime.MinValue
                                Dim runs As List(Of IdleRun) = Nothing
                                If Not byId.TryGetValue(id, runs) Then
                                    runs = New List(Of IdleRun)()
                                    byId(id) = runs
                                End If
                                ' A progressed run advanced the ticket without moving its status and reads as moved here
                                ' (TASK-FLOW 0.71 section 47 item E), as in _idle-runs.ps1.
                                Dim advanced = Bool(doc.RootElement, "moved", False) OrElse Bool(doc.RootElement, "progressed", False)
                                runs.Add(New IdleRun With {
                                    .At = at, .Moved = advanced, .Outcome = Str(doc.RootElement, "outcome"),
                                    .StatusBefore = Str(doc.RootElement, "statusBefore"), .StatusAfter = Str(doc.RootElement, "statusAfter")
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
                SyncLock IdleCache
                    IdleCache(repoPath) = series
                End SyncLock
            End If

            If series.Held.Count = 0 Then Return result
            Dim ledgerFile = ResolveRepoFile(repoPath, ledgerRel)
            Dim specFiles = GetLedgerSpecFiles(ledgerFile)
            For Each kv In series.Held
                Dim specFile As String = Nothing
                specFiles.TryGetValue(kv.Key, specFile)
                If Not IsIdleLifted(repoPath, specFile, kv.Value) Then result.Add(kv.Key)
            Next
        Catch
        End Try
        Return result
    End Function

    ' Ticket id -> the `file` of its row in the active ledger, the rows the pickers rank. Read again only when the ledger
    ' file changes; empty when it cannot be read, which keeps every hold.
    Private Shared Function GetLedgerSpecFiles(ledgerFile As String) As Dictionary(Of String, String)
        Dim map As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
        Try
            Dim info As New FileInfo(ledgerFile)
            If Not info.Exists Then Return map
            Dim stamp = String.Concat(info.Length.ToString(CultureInfo.InvariantCulture), ":", info.LastWriteTimeUtc.Ticks.ToString(CultureInfo.InvariantCulture))
            SyncLock LedgerFileCache
                Dim hit As KeyValuePair(Of String, Dictionary(Of String, String)) = Nothing
                If LedgerFileCache.TryGetValue(ledgerFile, hit) AndAlso hit.Key = stamp Then Return hit.Value
            End SyncLock
            For Each line In ReadAllTextShared(ledgerFile).Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries)
                Try
                    Using row = JsonDocument.Parse(line)
                        Dim id = Str(row.RootElement, "id")
                        If id <> "" Then map(id) = Str(row.RootElement, "file")
                    End Using
                Catch
                End Try
            Next
            SyncLock LedgerFileCache
                LedgerFileCache(ledgerFile) = New KeyValuePair(Of String, Dictionary(Of String, String))(stamp, map)
            End SyncLock
        Catch
        End Try
        Return map
    End Function

    ' Every doubt keeps the hold: no file named, a missing file, an unreadable finishedAt.
    Private Shared Function IsIdleLifted(repoPath As String, specFile As String, finished As DateTime) As Boolean
        If finished = DateTime.MinValue OrElse String.IsNullOrWhiteSpace(specFile) Then Return False
        Try
            Dim full = If(Path.IsPathFullyQualified(specFile), specFile, Path.Combine(repoPath, specFile))
            Return File.Exists(full) AndAlso File.GetLastWriteTime(full) > finished.AddSeconds(IdleLiftGraceSeconds)
        Catch
            Return False
        End Try
    End Function

    ' ---- registry ----

    Public Shared Function GetRepos(Optional queue As QueueSnapshot = Nothing, Optional listings As Dictionary(Of String, String()) = Nothing) As List(Of RepoInfo)
        Dim list As New List(Of RepoInfo)()
        If queue Is Nothing Then queue = ReadQueue()
        If listings Is Nothing Then
            Dim requests As New List(Of KeyValuePair(Of String, String))()
            AddRepoRunRequests(requests, queue)
            listings = FileDoCli.ListChildFilesBatch(requests)
        End If

        Dim heldKeys As New HashSet(Of String)(queue.Held.Where(Function(r) r.Id Is Nothing).Select(Function(r) r.Repo), StringComparer.Ordinal)
        Dim counts = queue.Rows.Concat(queue.Held.Where(Function(r) r.Id IsNot Nothing)).GroupBy(Function(r) r.Repo).ToDictionary(Function(g) g.Key, Function(g) g.Count(), StringComparer.Ordinal)
        Dim heldTickets As New HashSet(Of String)(queue.Held.Where(Function(r) r.Id IsNot Nothing).Select(Function(r) r.Target), StringComparer.Ordinal)
        Dim runnable = queue.Rows.Where(Function(r) IsRunnable(r) AndAlso Not heldTickets.Contains(r.Target)).ToLookup(Function(r) r.Repo, StringComparer.Ordinal)

        Dim reg = GetCachedRegistry()
        Dim defaultMode = reg.DefaultPermissionMode
        For Each item In reg.Repos
            Dim r As New RepoInfo With {
                .Key = item.Key,
                .Path = item.Path,
                .Enabled = item.Enabled,
                .Role = item.Role,
                .PermissionMode = item.PermissionMode,
                .MaxWorkers = item.MaxWorkers,
                .Concurrent = item.Concurrent,
                .RegistryHold = item.RegistryHold,
                .Rank = item.Rank,
                .Index = item.Index
            }
            If String.IsNullOrWhiteSpace(r.PermissionMode) AndAlso Not String.IsNullOrWhiteSpace(defaultMode) Then
                r.PermissionMode = $"{defaultMode} (registry)"
            End If
            r.QueueHold = heldKeys.Contains(r.Key)
            r.CurrentRelease = GetCurrentRelease(r.Path)
            Dim rp = GetReleasePrepState(r.Path)
            r.ReleasePrepOpen = rp.Open
            r.ReleasePrepPhase = rp.Phase
            r.ReleasePrepWarning = rp.Warning
            If rp.Open Then
                Dim fc = GetFinishingChainSummary(r.Path)
                r.FinishingChainCount = fc.Count
                r.FinishingChainSummary = fc.Summary
            Else
                r.FinishingChainCount = 0
                r.FinishingChainSummary = ""
            End If
            Dim n As Integer
            If counts.TryGetValue(r.Key, n) Then r.QueuedRows = n
            If r.Enabled AndAlso Not r.IsHeld Then
                r.IdleIds = GetIdleHeldIds(r.Path, listings)
                For Each row In runnable(r.Key)
                    If r.IdleIds.Contains(row.Id) Then r.IdleRows += 1 Else r.RunnableRows += 1
                Next
            End If
            list.Add(r)
        Next

        ' In project order, as pq rank prints it.
        Return list.OrderBy(Function(r) r.Rank).ThenBy(Function(r) r.Index).ToList()
    End Function

    ' The first active, scheduled row of an enabled repository that nothing holds. pq ranks with the repositories'
    ' own pickers as well (pq dry-run, pq status), which takes far too long for a refresh timer; this is the
    ' queue file's own answer and usually the same one.
    Public Shared Function GetQueueTop(queue As QueueSnapshot, repos As List(Of RepoInfo)) As CandidateInfo
        Dim byKey = repos.Where(Function(r) r.Key <> "").GroupBy(Function(r) r.Key).ToDictionary(Function(g) g.Key, Function(g) g.First(), StringComparer.Ordinal)
        Dim heldTickets As New HashSet(Of String)(queue.Held.Where(Function(r) r.Id IsNot Nothing).Select(Function(r) r.Target), StringComparer.Ordinal)
        For Each row In queue.Rows
            If row.Package = Unscheduled Then Exit For
            Dim repo As RepoInfo = Nothing
            If Not byKey.TryGetValue(row.Repo, repo) OrElse Not repo.Enabled OrElse repo.IsHeld Then Continue For
            If row.Id IsNot Nothing AndAlso heldTickets.Contains(row.Target) Then Continue For
            If row.Id IsNot Nothing AndAlso Not IsRunnable(row) Then Continue For
            If row.Id IsNot Nothing AndAlso repo.IdleIds.Contains(row.Id) Then Continue For
            Return New CandidateInfo With {.Repo = row.Repo, .Id = row.Id, .Status = row.Status}
        Next
        Return Nothing
    End Function

    ' ---- run/worker-<k>.json ----

    Public Shared Function GetActiveWorkers(Optional listings As Dictionary(Of String, String()) = Nothing) As List(Of WorkerInfo)
        Dim list As New List(Of WorkerInfo)()
        Dim runDir = Path.Combine(PortfolioRoot, "run")
        If listings Is Nothing AndAlso Not Directory.Exists(runDir) Then Return list

        For Each file In GetListedFiles(listings, runDir, "worker-*.json")
            Dim match = Regex.Match(Path.GetFileName(file), "^worker-(\d+)\.json$")
            If Not match.Success Then Continue For
            Try
                Using doc = ReadJson(file)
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

                    Dim since As DateTimeOffset
                    If DateTimeOffset.TryParse(w.Since, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, since) Then
                        Dim elapsed = DateTimeOffset.UtcNow - since
                        If elapsed.Ticks >= 0 Then w.Elapsed = $"{Math.Floor(elapsed.TotalMinutes):00}m {elapsed.Seconds:00}s"
                    End If

                    Dim seenRaw = If(w.Seen <> "", w.Seen, w.Since)
                    Dim seenDt As DateTimeOffset
                    If DateTimeOffset.TryParse(seenRaw, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, seenDt) Then
                        Dim seenElapsed = DateTimeOffset.UtcNow - seenDt
                        Dim minAgo = Math.Max(0, CInt(Math.Floor(seenElapsed.TotalMinutes)))
                        w.SeenMinutes = minAgo
                        w.LastSeenText = $"last seen {minAgo} min ago"
                    End If
                    list.Add(w)
                End Using
            Catch
            End Try
        Next

        list.Sort(Function(a, b) a.Slot.CompareTo(b.Slot))
        Return list
    End Function

    ' lib/loop.ps1 Test-PqStateOwner: the pid is alive AND its start time matches, so a reused pid is not a worker.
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

    ' ---- runs.jsonl ----

    Public Shared Function GetRecentPassesStamp() As String
        Return GetFileStamp(Path.Combine(PortfolioRoot, "runs.jsonl"))
    End Function

    Public Shared Function ClassifyPassOutcome(outcome As String, moved As Boolean) As String
        Dim s = If(outcome, "").ToLowerInvariant()
        If s = "self-yield" OrElse s = "drift-requeue" OrElse s = "cross-audit-pass" OrElse s = "cross-audit-bounce" Then Return "neutral"
        Select Case s
        Case "limit-hit", "claim-lost-before-launch", "launch-failed", "device-wait" : Return "neutral"
        Case "no-progress", "no-progress-or-claim-lost", "unmoved", "timeout", "ceiling-hit", "claim-lost", "halted" : Return "warning"
        Case "idle-stall" : Return "warning"
        End Select
        If moved OrElse s = "ok" Then Return "success"
        Return "danger"
    End Function

    Public Shared Function FormatPassOutcomeLabel(outcome As String, moved As Boolean) As String
        Dim s = If(outcome, "").Trim().ToLowerInvariant()
        Select Case s
            Case "ok" : Return "Done"
            Case "ceiling-hit" : Return "Pass limit"
            Case "no-progress", "no-progress-or-claim-lost" : Return "No change"
            Case "unmoved" : Return "Unchanged"
            Case "timeout" : Return "Timed out"
            Case "claim-lost" : Return "Lease lost"
            Case "claim-lost-before-launch" : Return "Busy"
            Case "limit-hit" : Return "Rate limit"
            Case "launch-failed" : Return "Start failed"
            Case "halted" : Return "Stopped"
            Case "idle-stall" : Return "Stalled"
            Case "self-yield" : Return "Escalated"
            Case "drift-requeue" : Return "Requeued"
            Case "device-wait" : Return "Device busy"
            Case "cross-audit-pass" : Return "Audit passed"
            Case "cross-audit-bounce" : Return "Audit findings"
            Case "error", "failed" : Return "Failed"
            Case Else : Return If(String.IsNullOrWhiteSpace(outcome), If(moved, "Done", "Unknown"), outcome)
        End Select
    End Function

    Public Shared Function FormatPassOutcomeTooltip(outcome As String, moved As Boolean) As String
        Dim raw = If(String.IsNullOrWhiteSpace(outcome), If(moved, "moved", "unknown"), outcome.Trim())
        Dim s = If(outcome, "").Trim().ToLowerInvariant()
        Dim description As String
        Select Case s
            Case "ok" : description = "The pass finished normally."
            Case "ceiling-hit" : description = "Stopped because the worker reached its per-pass ceiling or time budget."
            Case "no-progress", "no-progress-or-claim-lost" : description = "The pass ended without moving the ticket forward."
            Case "unmoved" : description = "The pass finished without changing the ticket status."
            Case "timeout" : description = "The pass exceeded its maximum allowed time."
            Case "claim-lost" : description = "Another session took or released the ticket lease during the pass."
            Case "claim-lost-before-launch" : description = "The ticket was claimed elsewhere before the worker started."
            Case "limit-hit" : description = "The AI provider reached a usage or rate limit."
            Case "launch-failed" : description = "The worker could not start the agent process."
            Case "halted" : description = "The pass was stopped by an operator stop signal."
            Case "idle-stall" : description = "The agent process became idle without producing output."
            Case "self-yield" : description = "The worker yielded the ticket for a stronger model tier."
            Case "drift-requeue" : description = "The pass met code outside its declared domains; the ticket was widened and queued again."
            Case "device-wait" : description = "No emulator slot was free; the ticket is offered again when one is."
            Case "cross-audit-pass" : description = "An independent cross-model audit approved the change."
            Case "cross-audit-bounce" : description = "An independent cross-model audit returned findings to fix."
            Case "error", "failed" : description = "The pass ended with an error."
            Case Else : description = If(moved, "The pass moved the ticket status.", "Worker pass result.")
        End Select
        Return $"{description} (raw: {raw})"
    End Function

    Public Shared Function GetRecentPasses(Optional count As Integer = 30) As List(Of PassInfo)
        Dim runsFile = Path.Combine(PortfolioRoot, "runs.jsonl")
        Dim stamp = GetFileStamp(runsFile)
        SyncLock StateCacheLock
            If _cachedPasses IsNot Nothing AndAlso _cachedPassesStamp = stamp AndAlso _cachedPassesCount = count Then
                Return _cachedPasses
            End If
        End SyncLock

        Dim list As New List(Of PassInfo)()
        If Not File.Exists(runsFile) Then
            SyncLock StateCacheLock
                _cachedPasses = list
                _cachedPassesStamp = stamp
                _cachedPassesCount = count
            End SyncLock
            Return list
        End If

        Dim lines As String()
        Try
            ' A row is ~0.5 KB; 64 KB holds >100 rows for ordinary panel views (25-30 rows) without 256 KB disk reads.
            Dim tailBytes = If(count <= 50, 64 * 1024, 256 * 1024)
            lines = ReadTailLines(runsFile, tailBytes)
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

        SyncLock StateCacheLock
            _cachedPasses = list
            _cachedPassesStamp = stamp
            _cachedPassesCount = count
        End SyncLock
        Return list
    End Function

    ' ---- active provider limit holds (lightweight reader for tray alerts) ----

    Public Shared Function GetActiveProviderLimitHolds(Optional portfolioRootOverride As String = Nothing, Optional nowUtc As DateTimeOffset? = Nothing) As List(Of ProviderLimitHoldInfo)
        Dim result As New List(Of ProviderLimitHoldInfo)()
        Dim root = If(String.IsNullOrWhiteSpace(portfolioRootOverride), PortfolioRoot, portfolioRootOverride)
        If String.IsNullOrWhiteSpace(root) Then Return result
        Dim useCache = String.IsNullOrWhiteSpace(portfolioRootOverride) AndAlso Not nowUtc.HasValue
        Dim nowVal = If(nowUtc.HasValue, nowUtc.Value.ToUniversalTime(), DateTimeOffset.UtcNow)
        Dim minuteBucket = nowVal.ToUnixTimeSeconds() \ 60L
        Dim stamp = ""
        If useCache Then
            stamp = GetHoldsStamp(root)
            SyncLock StateCacheLock
                If _cachedLimitHolds IsNot Nothing AndAlso _cachedLimitHoldsStamp = stamp AndAlso _cachedLimitHoldsMinute = minuteBucket Then
                    Return _cachedLimitHolds
                End If
            End SyncLock
        End If

        Dim holdsDir = Path.Combine(root, "holds")
        If Not Directory.Exists(holdsDir) Then
            If useCache Then
                SyncLock StateCacheLock
                    _cachedLimitHolds = result
                    _cachedLimitHoldsStamp = stamp
                    _cachedLimitHoldsMinute = minuteBucket
                End SyncLock
            End If
            Return result
        End If

        Dim reg = If(String.IsNullOrWhiteSpace(portfolioRootOverride), GetCachedRegistry(), Nothing)
        Dim candidates As New List(Of String)()
        Dim seen As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

        If reg IsNot Nothing Then
            For Each n In reg.AgentOrder
                If Not String.IsNullOrWhiteSpace(n) AndAlso seen.Add(n) Then candidates.Add(n)
            Next
            For Each a In reg.Agents
                If a IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(a.Name) AndAlso seen.Add(a.Name) Then candidates.Add(a.Name)
            Next
        Else
            Try
                For Each f In GetListedFiles(Nothing, holdsDir, "*.json")
                    Dim name = Path.GetFileNameWithoutExtension(f)
                    If Not String.IsNullOrWhiteSpace(name) AndAlso seen.Add(name) Then candidates.Add(name)
                Next
            Catch
                Return result
            End Try
        End If

        For Each name In candidates
            Dim holdFile = Path.Combine(holdsDir, name & ".json")
            If Not File.Exists(holdFile) Then Continue For

            Dim pollMinutes = 30
            If reg IsNot Nothing Then
                Dim configuredPoll = 30
                If reg.AgentPollMinutes.TryGetValue(name, configuredPoll) AndAlso configuredPoll > 0 Then
                    pollMinutes = configuredPoll
                End If
            End If

            Try
                Using h = ReadJson(holdFile)
                    If h Is Nothing OrElse h.RootElement.ValueKind <> JsonValueKind.Object Then Continue For
                    Dim hr = h.RootElement
                    Dim untilDt = ParseOptionalIso(Str(hr, "until"))
                    Dim writtenDt = ParseOptionalIso(Str(hr, "writtenAt"))
                    Dim resetSrc = Str(hr, "resetSource")
                    If resetSrc <> "log" AndAlso resetSrc <> "guessed" Then
                        resetSrc = If(untilDt.HasValue, "log", "guessed")
                    End If

                    If untilDt.HasValue AndAlso untilDt.Value.ToUniversalTime() > nowVal Then
                        Dim localUntil = untilDt.Value.LocalDateTime
                        result.Add(New ProviderLimitHoldInfo With {
                            .Provider = name,
                            .HoldKind = "resets",
                            .UntilUtc = untilDt.Value.ToUniversalTime(),
                            .WrittenAtUtc = If(writtenDt.HasValue, writtenDt.Value.ToUniversalTime(), CType(Nothing, DateTimeOffset?)),
                            .ResetSource = resetSrc,
                            .Summary = $"until {localUntil:HH:mm}"
                        })
                    ElseIf writtenDt.HasValue Then
                        Dim probeAt = writtenDt.Value.ToUniversalTime().AddMinutes(pollMinutes)
                        If probeAt > nowVal Then
                            result.Add(New ProviderLimitHoldInfo With {
                                .Provider = name,
                                .HoldKind = "probe",
                                .UntilUtc = probeAt,
                                .WrittenAtUtc = writtenDt.Value.ToUniversalTime(),
                                .ResetSource = resetSrc,
                                .Summary = $"probe {probeAt.LocalDateTime:HH:mm}"
                            })
                        End If
                    End If
                End Using
            Catch
            End Try
        Next

        result.Sort(Function(a, b) String.Compare(a.Provider, b.Provider, StringComparison.OrdinalIgnoreCase))
        If useCache Then
            SyncLock StateCacheLock
                _cachedLimitHolds = result
                _cachedLimitHoldsStamp = stamp
                _cachedLimitHoldsMinute = minuteBucket
            End SyncLock
        End If
        Return result
    End Function

    ' ---- nightly.json summary (stamp- and minute-cached for tray status) ----

    Public Shared Function GetNightlySummary(Optional portfolioRootOverride As String = Nothing, Optional nowUtc As DateTimeOffset? = Nothing) As PortfolioNightlySummary
        Dim root = If(String.IsNullOrWhiteSpace(portfolioRootOverride), PortfolioRoot, portfolioRootOverride)
        Dim nightlyPath = Path.Combine(root, "nightly.json")
        Dim nowVal = If(nowUtc.HasValue, nowUtc.Value.ToUniversalTime(), DateTimeOffset.UtcNow)
        Dim useCache = String.IsNullOrWhiteSpace(portfolioRootOverride) AndAlso Not nowUtc.HasValue
        Dim minuteBucket = nowVal.ToUnixTimeSeconds() \ 60L
        Dim stamp = GetFileStamp(nightlyPath)

        If useCache Then
            SyncLock StateCacheLock
                If _cachedNightly IsNot Nothing AndAlso _cachedNightlyStamp = stamp AndAlso _cachedNightlyMinute = minuteBucket Then
                    Return _cachedNightly
                End If
            End SyncLock
        End If

        Dim summary As New PortfolioNightlySummary With {.Stamp = stamp}
        If File.Exists(nightlyPath) Then
            summary.Present = True
            Try
                Using doc = ReadJson(nightlyPath)
                    If doc Is Nothing OrElse doc.RootElement.ValueKind <> JsonValueKind.Object Then
                        summary.ErrorReason = "nightly.json is unreadable"
                        summary.StaleCount = 1
                    Else
                        Dim rootEl = doc.RootElement
                        Dim watchedKeys As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
                        Dim watchEl As JsonElement
                        If rootEl.TryGetProperty("watch", watchEl) AndAlso watchEl.ValueKind = JsonValueKind.Object Then
                            For Each prop In watchEl.EnumerateObject()
                                watchedKeys.Add(prop.Name)
                            Next
                        End If

                        Dim rowsEl As JsonElement
                        If rootEl.TryGetProperty("rows", rowsEl) AndAlso rowsEl.ValueKind = JsonValueKind.Object Then
                            For Each prop In rowsEl.EnumerateObject()
                                Dim repoKey = prop.Name
                                watchedKeys.Add(repoKey)
                                Dim rowEl = prop.Value
                                If rowEl.ValueKind <> JsonValueKind.Object Then
                                    summary.StaleCount += 1
                                    summary.StaleRepos.Add(repoKey)
                                    Continue For
                                End If

                                Dim atStr = Str(rowEl, "at")
                                Dim stateStr = Str(rowEl, "state").Trim().ToLowerInvariant()
                                Dim parsedAt As DateTimeOffset
                                If Not DateTimeOffset.TryParse(atStr, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal Or DateTimeStyles.AdjustToUniversal, parsedAt) Then
                                    summary.StaleCount += 1
                                    summary.StaleRepos.Add(repoKey)
                                    Continue For
                                End If

                                Dim hours = (nowVal - parsedAt.ToUniversalTime()).TotalHours
                                If stateStr = "started" Then
                                    If hours >= NightlyRunningHours Then
                                        summary.RedCount += 1
                                        summary.RedRepos.Add(repoKey)
                                    Else
                                        summary.StaleCount += 1
                                        summary.StaleRepos.Add(repoKey)
                                    End If
                                ElseIf stateStr = "red" Then
                                    summary.RedCount += 1
                                    summary.RedRepos.Add(repoKey)
                                ElseIf stateStr = "oldtree" OrElse hours >= NightlyStaleHours Then
                                    summary.StaleCount += 1
                                    summary.StaleRepos.Add(repoKey)
                                ElseIf stateStr = "green" Then
                                    summary.GreenCount += 1
                                Else
                                    summary.StaleCount += 1
                                    summary.StaleRepos.Add(repoKey)
                                End If
                            Next
                        End If

                        summary.WatchedCount = watchedKeys.Count
                    End If
                End Using
            Catch ex As Exception
                summary.ErrorReason = $"nightly.json unreadable: {ex.Message}"
                summary.StaleCount = Math.Max(1, summary.StaleCount)
            End Try
        End If

        If useCache Then
            SyncLock StateCacheLock
                _cachedNightly = summary
                _cachedNightlyStamp = stamp
                _cachedNightlyMinute = minuteBucket
            End SyncLock
        End If

        Return summary
    End Function

    ' ---- Portfolio Health Hub actionable badge parity (CANONR-1042, Section 7.3) ----
    ' Sums red nightlies + active Daily Watch crashes + unreplied store reviews + overdue routine,
    ' respecting local health-hub-snooze.json and excluding stuck external PRs from primary count.
    Public Shared Function GetHealthBadgeSummary(Optional portfolioRootOverride As String = Nothing, Optional nowUtc As DateTimeOffset? = Nothing) As PortfolioHealthBadgeSummary
        Dim root = If(String.IsNullOrWhiteSpace(portfolioRootOverride), PortfolioRoot, portfolioRootOverride)
        Dim nightlyPath = Path.Combine(root, "nightly.json")
        Dim runPath = Path.Combine(root, "daily-watch-run.json")
        Dim statePath = Path.Combine(root, "daily-watch-state.json")
        Dim snoozePath = Path.Combine(root, "health-hub-snooze.json")
        Dim nowVal = If(nowUtc.HasValue, nowUtc.Value.ToUniversalTime(), DateTimeOffset.UtcNow)
        Dim useCache = String.IsNullOrWhiteSpace(portfolioRootOverride) AndAlso Not nowUtc.HasValue
        Dim minuteBucket = nowVal.ToUnixTimeSeconds() \ 60L
        Dim stamp = $"{GetFileStamp(nightlyPath)}|{GetFileStamp(runPath)}|{GetFileStamp(statePath)}|{GetFileStamp(snoozePath)}"

        If useCache Then
            SyncLock StateCacheLock
                If _cachedHealthBadge IsNot Nothing AndAlso _cachedHealthBadgeStamp = stamp AndAlso _cachedHealthBadgeMinute = minuteBucket Then
                    Return _cachedHealthBadge
                End If
            End SyncLock
        End If

        Dim nightly = GetNightlySummary(root, nowVal)
        Dim summary As New PortfolioHealthBadgeSummary With {
            .Stamp = stamp,
            .RedNightlyCount = nightly.RedCount,
            .StaleNightlyCount = nightly.StaleCount
        }
        If nightly.RedRepos IsNot Nothing Then
            summary.RedNightlyRepos.AddRange(nightly.RedRepos)
        End If
        If Not String.IsNullOrWhiteSpace(nightly.ErrorReason) Then
            summary.UnreadableSourceCount += 1
        End If

        ' Load active local view-only snoozes (anti-permanent-silencing 26 h ceiling).
        Dim snoozedKeys As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        If File.Exists(snoozePath) Then
            Try
                Using sDoc = ReadJson(snoozePath)
                    If sDoc IsNot Nothing AndAlso sDoc.RootElement.ValueKind = JsonValueKind.Object Then
                        Dim entriesEl As JsonElement
                        If sDoc.RootElement.TryGetProperty("entries", entriesEl) AndAlso entriesEl.ValueKind = JsonValueKind.Object Then
                            For Each prop In entriesEl.EnumerateObject()
                                Dim key = prop.Name.Trim()
                                If key.Length = 0 OrElse prop.Value.ValueKind <> JsonValueKind.Object Then Continue For
                                Dim snoozedAt As DateTimeOffset
                                Dim expiresAt As DateTimeOffset
                                If DateTimeOffset.TryParse(Str(prop.Value, "snoozedAtLocal"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal Or DateTimeStyles.AdjustToUniversal, snoozedAt) AndAlso
                                   DateTimeOffset.TryParse(Str(prop.Value, "expiresAtLocal"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal Or DateTimeStyles.AdjustToUniversal, expiresAt) Then
                                    Dim spanHours = (expiresAt - snoozedAt).TotalHours
                                    If expiresAt > snoozedAt AndAlso spanHours <= HealthSnoozeMaxHours AndAlso nowVal < expiresAt Then
                                        snoozedKeys.Add(key)
                                    End If
                                End If
                            Next
                        End If
                    End If
                End Using
            Catch
                ' Corrupt snooze file never silences alerts.
            End Try
        End If

        Dim coveredCrashKeys As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim seenOpenKeys As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim finishedAt As DateTimeOffset? = Nothing
        Dim hasRunRecord = False

        Dim forumDueRx As New Regex("due\s+for\s+an\s+update|thread\s+update\s+due|\bdue\s+since\b|behind\s+release", RegexOptions.IgnoreCase Or RegexOptions.CultureInvariant)
        Dim storeReviewRx As New Regex("\breview\s+by\b|\breviews?\b|\bstars?\s+on\b|without\s+a\s+reply\s+on|new\s+rating\(s\)", RegexOptions.IgnoreCase Or RegexOptions.CultureInvariant)
        Dim stateAlertRx As New Regex("^(?<repo>[a-zA-Z0-9._-]+)\s+\((?<channel>[^:)]+):(?<ext>[^)]+)\):", RegexOptions.CultureInvariant)

        If File.Exists(runPath) Then
            Try
                Using rDoc = ReadJson(runPath)
                    If rDoc Is Nothing OrElse rDoc.RootElement.ValueKind <> JsonValueKind.Object Then
                        summary.UnreadableSourceCount += 1
                    Else
                        hasRunRecord = True
                        Dim rootEl = rDoc.RootElement
                        Dim parsedFin As DateTimeOffset
                        If DateTimeOffset.TryParse(Str(rootEl, "finishedAt"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal Or DateTimeStyles.AdjustToUniversal, parsedFin) Then
                            finishedAt = parsedFin
                        End If

                        Dim partsEl As JsonElement
                        If rootEl.TryGetProperty("parts", partsEl) AndAlso partsEl.ValueKind = JsonValueKind.Object Then
                            For Each prop In partsEl.EnumerateObject()
                                If prop.Value.ValueKind <> JsonValueKind.Object Then Continue For
                                Dim partStatus = Str(prop.Value, "status").Trim()
                                If Not String.Equals(partStatus, "ok", StringComparison.Ordinal) Then
                                    summary.UnreadableSourceCount += 1
                                End If
                            Next
                        End If

                        Dim openEl As JsonElement
                        If rootEl.TryGetProperty("open", openEl) AndAlso openEl.ValueKind = JsonValueKind.Array Then
                            For Each item In openEl.EnumerateArray()
                                If item.ValueKind <> JsonValueKind.Object Then Continue For
                                Dim key = Str(item, "key").Trim()
                                If key.Length = 0 Then Continue For
                                If Not seenOpenKeys.Add(key) Then Continue For

                                If snoozedKeys.Contains(key) Then
                                    summary.SnoozedCount += 1
                                    Continue For
                                End If

                                Dim section = Str(item, "section").Trim().ToLowerInvariant()
                                Dim pipeIdx = key.IndexOf("|"c)
                                Dim repo = If(pipeIdx >= 0, key.Substring(0, pipeIdx).Trim(), "")
                                Dim title = If(pipeIdx >= 0, key.Substring(pipeIdx + 1).Trim(), key)

                                Select Case section
                                    Case "crash"
                                        summary.ActiveStoreCrashCount += 1
                                        If repo.Length > 0 Then coveredCrashKeys.Add(repo)
                                    Case "answer"
                                        Dim isForum = title.IndexOf("topic ", StringComparison.OrdinalIgnoreCase) >= 0 OrElse
                                                      title.StartsWith("Reddit r/", StringComparison.OrdinalIgnoreCase) OrElse
                                                      forumDueRx.IsMatch(title)
                                        If Not isForum AndAlso storeReviewRx.IsMatch(title) Then
                                            summary.ActiveUnrepliedReviewCount += 1
                                        End If
                                    Case "stuck"
                                        ' Excluded from PrimaryActionableCount per Section 7.3.
                                        summary.StuckExternalWaitCount += 1
                                End Select
                            Next
                        End If
                    End If
                End Using
            Catch
                summary.UnreadableSourceCount += 1
            End Try
        End If

        If File.Exists(statePath) Then
            Try
                Using stDoc = ReadJson(statePath)
                    If stDoc Is Nothing OrElse stDoc.RootElement.ValueKind <> JsonValueKind.Object Then
                        summary.UnreadableSourceCount += 1
                    Else
                        Dim rootEl = stDoc.RootElement
                        If Not finishedAt.HasValue Then
                            Dim parsedChk As DateTimeOffset
                            If DateTimeOffset.TryParse(Str(rootEl, "checkedAt"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal Or DateTimeStyles.AdjustToUniversal, parsedChk) Then
                                finishedAt = parsedChk
                            End If
                        End If

                        Dim alertsEl As JsonElement
                        If rootEl.TryGetProperty("alerts", alertsEl) AndAlso alertsEl.ValueKind = JsonValueKind.Array Then
                            For Each item In alertsEl.EnumerateArray()
                                If item.ValueKind <> JsonValueKind.Object Then Continue For
                                Dim message = Str(item, "message").Trim()
                                If message.Length = 0 Then Continue For
                                Dim source = Str(item, "source").Trim().ToLowerInvariant()
                                Dim kind = Str(item, "kind").Trim()
                                Dim m = stateAlertRx.Match(message)
                                Dim repo = If(m.Success, m.Groups("repo").Value, "")
                                Dim channel = If(m.Success, m.Groups("channel").Value.ToLowerInvariant(), "")
                                Dim extId = If(m.Success, m.Groups("ext").Value, "")
                                Dim dedupKey = If(channel.Length > 0 AndAlso extId.Length > 0, $"{repo}|{channel}:{extId}", $"{source}|{repo}|{message}")
                                If Not seenOpenKeys.Add(dedupKey) Then Continue For

                                If snoozedKeys.Contains(dedupKey) Then
                                    summary.SnoozedCount += 1
                                    Continue For
                                End If

                                If source = "store" OrElse kind.IndexOf("crash", StringComparison.OrdinalIgnoreCase) >= 0 Then
                                    If repo.Length = 0 OrElse Not coveredCrashKeys.Contains(repo) Then
                                        summary.ActiveStoreCrashCount += 1
                                        If repo.Length > 0 Then coveredCrashKeys.Add(repo)
                                    End If
                                ElseIf source = "external-blocks" Then
                                    summary.StuckExternalWaitCount += 1
                                End If
                            Next
                        End If
                    End If
                End Using
            Catch
                summary.UnreadableSourceCount += 1
            End Try
        End If

        If Not hasRunRecord Then
            summary.UnreadableSourceCount += 1
        End If

        If finishedAt.HasValue Then
            Dim ageHours = (nowVal - finishedAt.Value.ToUniversalTime()).TotalHours
            If ageHours >= DailyWatchOverdueHoursThreshold Then
                summary.IsDailyWatchOverdue = True
                summary.DailyWatchOverdueHours = Math.Max(0, CInt(Math.Floor(ageHours)))
            End If
        End If

        If useCache Then
            SyncLock StateCacheLock
                _cachedHealthBadge = summary
                _cachedHealthBadgeStamp = stamp
                _cachedHealthBadgeMinute = minuteBucket
            End SyncLock
        End If

        Return summary
    End Function

End Class
