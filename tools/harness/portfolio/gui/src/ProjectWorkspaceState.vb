Option Explicit On
Option Strict On

Imports System.ComponentModel
Imports System.Globalization
Imports System.Linq
Imports System.Text.RegularExpressions
Imports System.Threading

Public Enum ProjectSubTab
    ActiveQueue = 0
    ReleaseReady = 1
    WaitingOnOwner = 2
    BlockedExternal = 3
End Enum

Public Enum NightlyDotState
    Unwatched = 0
    Green = 1
    Red = 2
    Stale = 3
End Enum

Public Class ProjectQueueWarning
    Public Property Kind As String = ""
    Public Property Line As Integer = 0
    Public Property Message As String = ""
End Class

Public Class QueueValidationProblem
    Public Property Kind As String = ""
    Public Property Category As String = "drift"
    Public Property Line As Integer = 0
    Public Property TicketId As String = ""
    Public Property Message As String = ""
End Class

Public Class QueueValidationResult
    Public Property Ok As Boolean = False
    Public Property Status As String = ""
    Public Property ExitCode As Integer = 0
    Public Property QueuePath As String = ""
    Public Property MissingFile As Boolean = False
    Public Property TicketCount As Integer = 0
    Public Property CurrentRelease As String = ""
    Public Property UnlistedReadyCount As Integer = 0
    Public Property ErrorMessage As String = ""
    Public Property Problems As New List(Of QueueValidationProblem)()
    Public Property SyntaxWarnings As New List(Of QueueValidationProblem)()
    Public Property OrderWarnings As New List(Of QueueValidationProblem)()

    Public ReadOnly Property HasAnyIssue As Boolean
        Get
            Return MissingFile OrElse
                   Problems.Count > 0 OrElse
                   SyntaxWarnings.Count > 0 OrElse
                   OrderWarnings.Count > 0 OrElse
                   Not String.IsNullOrWhiteSpace(ErrorMessage)
        End Get
    End Property

    Public ReadOnly Property HasDriftOrSyntax As Boolean
        Get
            Return Problems.Count > 0 OrElse
                   SyntaxWarnings.Count > 0 OrElse
                   OrderWarnings.Count > 0 OrElse
                   (Not MissingFile AndAlso Not String.IsNullOrWhiteSpace(ErrorMessage))
        End Get
    End Property
End Class

Public Class StoreReviewBadge
    Public Property ChannelKey As String = ""
    Public Property Header As String = ""
    Public Property Text As String = ""
    Public Property Tooltip As String = ""
    Public Property Severity As Integer = 0
End Class

Public Class CatalogTicketEntry
    Public Property Id As String = ""
    Public Property Name As String = ""
    Public Property Title As String = ""
    Public Property Status As String = ""
    Public Property Priority As Integer = 50
    Public Property File As String = ""
    Public Property Created As String = ""
    Public Property Updated As String = ""
    Public Property StatusNote As String = ""
    Public Property Package As String = ""
    Public Property PackageOrder As Integer = 0
    Public Property PackageChanged As String = ""
    Public Property HasShipments As Boolean = False
    Public Property AwaitApproval As Boolean = False
    Public Property FormerIds As New List(Of String)()
End Class

Public Class ParsedReleaseQueue
    Public Property Present As Boolean = False
    Public Property QueueFilePath As String = ""
    Public Property CurrentRelease As String = ""
    Public Property Groups As New List(Of ProjectPackageGroup)()
    Public Property Warnings As New List(Of ProjectQueueWarning)()
End Class

Public Class ProjectPackageGroup
    Public Property PackageKey As String = ""
    Public Property PackageNumber As Long = PortfolioState.Unscheduled
    Public Property IsUnscheduled As Boolean = False
    Public Property IsCurrentRelease As Boolean = False
    Public Property HeadingLine As Integer = 0
    Public Property Tickets As New List(Of ProjectTicketRow)()

    Public ReadOnly Property HasPinnedOrActive As Boolean
        Get
            Return Tickets.Any(Function(t) t.IsPinned OrElse t.IsTaken OrElse String.Equals(t.Status, "In Progress", StringComparison.OrdinalIgnoreCase))
        End Get
    End Property

    Public ReadOnly Property DefaultExpanded As Boolean
        Get
            Return IsCurrentRelease OrElse HasPinnedOrActive
        End Get
    End Property
End Class

Public Class ProjectTicketRow
    ' Identity and queue placement.
    Public Property Id As String = ""
    Public Property Slug As String = ""
    Public Property TicketToken As String = ""
    Public Property Title As String = ""
    Public Property PackageKey As String = ""
    Public Property PackageNumber As Long = PortfolioState.Unscheduled
    Public Property IsUnscheduled As Boolean = False
    Public Property QueueLine As Integer = 0
    Public Property PackageOrder As Integer = 0
    Public Property InQueueFile As Boolean = False

    ' Catalog and spec metadata.
    Public Property Status As String = ""
    Public Property QueueStatus As String = ""
    Public Property HasStatusDrift As Boolean = False
    Public Property Priority As Integer = 50
    Public Property SpecFilePath As String = ""
    Public Property RelativeSpecFile As String = ""
    Public Property ComplexityGrade As Integer? = Nothing
    Public Property ComplexityLevel As String = ""
    Public Property ComplexityPinned As Boolean = False
    Public Property ComplexityText As String = ""
    Public Property UpdatedRaw As String = ""
    Public Property UpdatedAt As DateTimeOffset? = Nothing
    Public Property AgeText As String = ""
    Public Property StatusNote As String = ""
    Public Property BlockerLinks As New List(Of String)()
    Public Property HasPendingApproval As Boolean = False
    Public Property HasShipments As Boolean = False

    Public ReadOnly Property BlockerSummary As String
        Get
            If BlockerLinks Is Nothing OrElse BlockerLinks.Count = 0 Then Return ""
            Return String.Join(", ", BlockerLinks)
        End Get
    End Property

    ' Inline occupancy and idle markers from RELEASE_QUEUE.md.
    Public Property IsTaken As Boolean = False
    Public Property TakenMarker As String = ""
    Public Property IsIdle As Boolean = False
    Public Property IdleMarker As String = ""
    Public Property IdleCount As Integer = 0
    Public Property IdleOutcome As String = ""

    ' Global queue and walk join.
    Public Property GlobalQueuePosition As Integer? = Nothing
    Public Property WalkState As String = ""
    Public Property WalkFreesCount As Integer = 0
    Public Property IsPinned As Boolean = False
    Public Property IsHeld As Boolean = False
    Public Property IsTicketHeld As Boolean = False
    Public Property HigherRankedProjects As New List(Of String)()

    Public ReadOnly Property HasHigherRankedProject As Boolean
        Get
            Return HigherRankedProjects IsNot Nothing AndAlso HigherRankedProjects.Count > 0
        End Get
    End Property

    ' Primary sub-tab categorization.
    Public Property PrimaryCategory As ProjectSubTab = ProjectSubTab.ActiveQueue
End Class

Public Class ProjectSnapshotHeader
    Public Property RepoKey As String = ""
    Public Property RepoPath As String = ""
    Public Property CurrentRelease As String = ""

    Public Property Enabled As Boolean = False
    Public Property IsHeld As Boolean = False
    Public Property RegistryHold As Boolean = False
    Public Property QueueHold As Boolean = False
    Public Property IsFrozen As Boolean = False
    Public Property FreezeLevel As String = ""
    Public Property IsPaused As Boolean = False
    Public Property StatusBadgeText As String = ""

    Public Property ReleasePrepOpen As Boolean = False
    Public Property ReleasePrepPhase As String = ""
    Public Property ReleasePrepWarning As String = ""

    Public Property HasReleaseLedger As Boolean = False
    Public Property LastBuildText As String = ""
    Public Property LastBuildDate As String = ""
    Public Property LastBuildAt As DateTimeOffset? = Nothing
    Public Property LastBuildTooltip As String = ""
    Public Property UnpublishedCount As Integer = 0
    Public Property StoreBadges As New List(Of StoreReviewBadge)()

    Public Property NightlyState As NightlyDotState = NightlyDotState.Unwatched
    Public Property NightlyStateKey As String = "unwatched"
    Public Property NightlyTooltip As String = ""
    Public Property NightlyAt As DateTimeOffset? = Nothing
    Public Property NightlyTicket As String = ""

    Public Property ClosedSinceBuildCount As Integer? = Nothing
    Public Property ClosedSinceBuildText As String = ""

    Public Property ActiveQueueCount As Integer = 0
    Public Property ReleaseReadyCount As Integer = 0
    Public Property WaitingOnOwnerCount As Integer = 0
    Public Property BlockedExternalCount As Integer = 0
End Class

Public Class ProjectWorkspaceSnapshot
    Public Property RepoKey As String = ""
    Public Property RepoPath As String = ""
    Public Property QueueFilePath As String = ""
    Public Property QueueFileExists As Boolean = False
    Public Property SpecsDir As String = ""
    Public Property CurrentRelease As String = ""
    Public Property QueueOrder As String = "rank"
    Public Property HigherRankedProjects As New List(Of String)()

    Public Property Header As New ProjectSnapshotHeader()
    Public Property PackageGroups As New List(Of ProjectPackageGroup)()
    Public Property AllTickets As New List(Of ProjectTicketRow)()
    Public Property ActiveQueueTickets As New List(Of ProjectTicketRow)()
    Public Property ReleaseReadyTickets As New List(Of ProjectTicketRow)()
    Public Property WaitingOnOwnerTickets As New List(Of ProjectTicketRow)()
    Public Property BlockedExternalTickets As New List(Of ProjectTicketRow)()
    Public Property Warnings As New List(Of ProjectQueueWarning)()

    Public Property Stamp As String = ""
    Public Property ReadAt As DateTimeOffset = DateTimeOffset.Now

    Public Function GetSubTabTickets(tab As ProjectSubTab) As List(Of ProjectTicketRow)
        Select Case tab
            Case ProjectSubTab.ReleaseReady : Return ReleaseReadyTickets
            Case ProjectSubTab.WaitingOnOwner : Return WaitingOnOwnerTickets
            Case ProjectSubTab.BlockedExternal : Return BlockedExternalTickets
            Case Else : Return ActiveQueueTickets
        End Select
    End Function

    Public Function GetSubTabCount(tab As ProjectSubTab) As Integer
        Return GetSubTabTickets(tab).Count
    End Function

    Public Function HasSyntaxOrDriftWarnings() As Boolean
        Return Warnings.Any(Function(w) Not String.Equals(w.Kind, "missingFile", StringComparison.OrdinalIgnoreCase))
    End Function
End Class

Public Class SpecMetadata
    Public Property Stamp As String = ""
    Public Property RecognisedComplexity As Boolean = False
    Public Property ComplexityGrade As Integer? = Nothing
    Public Property ComplexityLevel As String = ""
    Public Property ComplexityPinned As Boolean = False
    Public Property ComplexityText As String = ""
    Public Property BlockerLinks As New List(Of String)()
    Public Property HasPendingApproval As Boolean = False
End Class

''' <summary>
''' Read-only per-project workspace aggregator joining a repository's private RELEASE_QUEUE.md,
''' spec-catalog.jsonl, spec headers, global QueueSnapshot/WalkSnapshot, release-prep state,
''' ReleasesSnapshot, and nightly.json without holding file locks.
''' </summary>
Public NotInheritable Class ProjectWorkspaceState
    Public Const DefaultTicketIdFragment As String = "[A-Z][A-Z0-9]*-\d+|S\d{4,}|T\d{4,}"
    Public Const ComplexityHeaderWindow As Integer = 40
    Public Const NightlyStaleHours As Double = 30.0
    Public Const NightlyRunningHours As Double = 6.0

    Public Shared ReadOnly CurrentReleasePattern As New Regex("^\s*current-(?:next-)?release:\s*(\d+)\s*$", RegexOptions.CultureInvariant)
    Public Shared ReadOnly TakenMarkerPattern As New Regex("\s*(\[taken\s+[^\]]*\])\s*$", RegexOptions.CultureInvariant)
    Public Shared ReadOnly IdleMarkerPattern As New Regex("\s*(\[idle\s+[^\]]*\])\s*$", RegexOptions.CultureInvariant)
    Public Shared ReadOnly IdleMarkerDetailPattern As New Regex("^\[idle\s+(\d+),\s*([^\]]+)\]$", RegexOptions.CultureInvariant)
    Public Shared ReadOnly PackageHeadingPattern As New Regex("^\s*(\d+|--)\s*$", RegexOptions.CultureInvariant)
    Public Shared ReadOnly LegacyReleaseHeadingPattern As New Regex("^##\s+release\s+(\d+|--)\b", RegexOptions.CultureInvariant)
    Public Shared ReadOnly ColumnHeaderPattern As New Regex("^\s*ticket\s+changed\s+status\s*$", RegexOptions.IgnoreCase Or RegexOptions.CultureInvariant)

    Private Shared ReadOnly WaitingNoteTokenPattern As New Regex("(?:^|\s)(?:APPROVE|Q|DO)\s*:", RegexOptions.IgnoreCase Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly ComplexityLinePattern As New Regex("^\*\*Complexity:\*\*\s*(.+?)\s*$", RegexOptions.CultureInvariant)
    Private Shared ReadOnly ComplexityGradePattern As New Regex("^(?<n>[0-9]{1,3})(?:\s+(?<pin>pinned))?(?<rest>\s+-(?:\s.*)?)?$", RegexOptions.IgnoreCase Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly PendingApproveLinePattern As New Regex("(?im)^\s*-\s*\*\*APPROVE:\*\*\s*(.+)$", RegexOptions.CultureInvariant)
    Private Shared ReadOnly ApproveResolvedPattern As New Regex("(?i)\s-\s+(?:approved|rejected)\b", RegexOptions.CultureInvariant)
    Private Shared ReadOnly DependsOnLinePattern As New Regex("(?m)\*\*Depends on:\*\*[ \t]*(?<v>[^\r\n]*(?:\r?\n(?![ \t]*(?:\r?$|#|\*\*|[-*+][ \t]|\||>))[^\r\n]*)*)", RegexOptions.CultureInvariant)
    Private Shared ReadOnly DependsOnListPattern As New Regex("(?m)\*\*Depends on:\*\*[ \t]*\r?\n(?:[ \t]*\r?\n)*(?<v>(?:[ \t]*[-*+][ \t][^\r\n]*(?:\r?\n|$))+)", RegexOptions.CultureInvariant)
    Private Shared ReadOnly Section10Pattern As New Regex("(?ms)^##\s+10\.[^\n]*\n(.+?)(?:\r?\n##\s|\z)", RegexOptions.CultureInvariant)
    Private Shared ReadOnly BlockerTokenPattern As New Regex("(?i)(?<![`<])(?:Blocker|Блокер)\s*:\s*\**\s*(?<list>(?:[A-Za-z][A-Za-z0-9-]*:)?[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*(?:\**(?:[ \t]*(?:[,;+&]|\band\b)[ \t]*(?:\r?\n[ \t]*)?|[ \t]+)\**(?:[A-Za-z][A-Za-z0-9-]*:)?[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)*)", RegexOptions.CultureInvariant)
    Private Shared ReadOnly BlockerOneItemPattern As New Regex("(?<![A-Za-z0-9_:-])(?:(?<k>[A-Za-z][A-Za-z0-9-]*):)?(?<i>[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)", RegexOptions.CultureInvariant)
    Private Shared ReadOnly NightlyRedTextPattern As New Regex("^(?:fail|red)", RegexOptions.IgnoreCase Or RegexOptions.CultureInvariant)
    Private Shared ReadOnly NightlyRedStatusPattern As New Regex("^(?:fail|red|findings)", RegexOptions.IgnoreCase Or RegexOptions.CultureInvariant)

    Private Shared ReadOnly ReleaseReadyStatuses As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase) From {"Implemented", "Verified", "BlockNeedUserTest"}
    Private Shared ReadOnly BlockedExternalStatuses As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase) From {"BlockByOtherTask", "BlockExternal"}

    Private Shared ReadOnly ComplexityWordSpecs As (Level As String, Grade As Integer, Rx As Regex)() = {
        ("light", 15, New Regex("^(light|лёгкий|легкий)\b(?<rest>.*)$", RegexOptions.IgnoreCase Or RegexOptions.CultureInvariant)),
        ("medium", 50, New Regex("^(medium|средний)\b(?<rest>.*)$", RegexOptions.IgnoreCase Or RegexOptions.CultureInvariant)),
        ("hard", 80, New Regex("^(hard|сложный)\b(?<rest>.*)$", RegexOptions.IgnoreCase Or RegexOptions.CultureInvariant))
    }

    Private Shared ReadOnly LocalDateFormats As String() = {
        "yyyy-MM-dd HH:mm:ss",
        "yyyy-MM-dd HH:mm",
        "yyyy-MM-dd",
        "yy-MM-dd HH:mm",
        "yy-MM-dd"
    }

    Private Shared ReadOnly SpecMetaCache As New Dictionary(Of String, SpecMetadata)(StringComparer.OrdinalIgnoreCase)

    Private Sub New()
    End Sub

    ' ---- ticket id regex builder ----

    Public Shared Function BuildTicketIdFragment(ticketIdPattern As String) As String
        Dim core = If(ticketIdPattern, "").Trim()
        If core.StartsWith("^", StringComparison.Ordinal) Then core = core.Substring(1)
        If core.EndsWith("$", StringComparison.Ordinal) Then core = core.Substring(0, core.Length - 1)
        If String.IsNullOrWhiteSpace(core) Then Return DefaultTicketIdFragment
        Try
            Dim probe = New Regex("^(?:" & core & ")$", RegexOptions.CultureInvariant)
            If probe IsNot Nothing Then Return "(?:" & core & "|" & DefaultTicketIdFragment & ")"
        Catch
        End Try
        Return DefaultTicketIdFragment
    End Function

    ' ---- private RELEASE_QUEUE.md parser ----

    Public Shared Function ParseReleaseQueueText(
        rawText As String,
        Optional ticketIdPattern As String = Nothing,
        Optional queueFilePath As String = "") As ParsedReleaseQueue

        Dim result As New ParsedReleaseQueue With {
            .Present = (rawText IsNot Nothing),
            .QueueFilePath = If(queueFilePath, "")
        }
        If rawText Is Nothing Then Return result

        Dim text = rawText.TrimStart(ChrW(&HFEFF))
        Dim idFrag = BuildTicketIdFragment(ticketIdPattern)
        Dim changedPat = "(?<changed>\d{4}-\d{2}-\d{2}(?: \d{2}:\d{2})?|\d{2}-\d{2}-\d{2}(?: \d{2}:\d{2})?)"
        Dim rowRx = New Regex("^\s*(?<ticket>(?<id>" & idFrag & ")_(?<slug>\S*))\s+" & changedPat & "\s+(?<status>\S.*?)\s*$", RegexOptions.CultureInvariant)
        Dim legacyRowRx = New Regex("^\s*(?<pkg>\d+|--)\s+(?<ticket>(?<id>" & idFrag & ")_(?<slug>\S*))\s+" & changedPat & "\s+(?<status>\S.*?)\s*$", RegexOptions.CultureInvariant)
        Dim malformedRx = New Regex("^(?:" & idFrag & ")(?:[_:\s]|$)", RegexOptions.CultureInvariant)

        Dim groupByKey As New Dictionary(Of String, ProjectPackageGroup)(StringComparer.Ordinal)
        Dim seenTickets As New Dictionary(Of String, Integer)(StringComparer.OrdinalIgnoreCase)
        Dim currentGroup As ProjectPackageGroup = Nothing
        Dim seenAnyHeading = False

        Dim lines = text.Split({vbCrLf, vbLf}, StringSplitOptions.None)
        For idx = 0 To lines.Length - 1
            Dim lineNo = idx + 1
            Dim rawLine = lines(idx)

            Dim mCur = CurrentReleasePattern.Match(rawLine)
            If mCur.Success Then
                result.CurrentRelease = mCur.Groups(1).Value
                Continue For
            End If

            Dim stripped = rawLine
            Dim takenMarker = ""
            Dim idleMarker = ""
            Dim idleCount = 0
            Dim idleOutcome = ""
            StripQueueMarkers(rawLine, stripped, takenMarker, idleMarker, idleCount, idleOutcome)

            Dim heading = MatchPackageHeading(stripped)
            If heading IsNot Nothing Then
                seenAnyHeading = True
                If groupByKey.ContainsKey(heading) Then
                    result.Warnings.Add(New ProjectQueueWarning With {
                        .Kind = "duplicateHeading",
                        .Line = lineNo,
                        .Message = $"Line {lineNo}: duplicate package heading '{heading}'."
                    })
                    currentGroup = groupByKey(heading)
                Else
                    currentGroup = New ProjectPackageGroup With {
                        .PackageKey = heading,
                        .PackageNumber = ParsePackageNumber(heading),
                        .IsUnscheduled = (heading = "--"),
                        .HeadingLine = lineNo
                    }
                    groupByKey(heading) = currentGroup
                    result.Groups.Add(currentGroup)
                End If
                Continue For
            End If

            Dim mRow = rowRx.Match(stripped)
            Dim mLegacy As Match = Nothing
            If Not mRow.Success Then mLegacy = legacyRowRx.Match(stripped)

            If mRow.Success OrElse (mLegacy IsNot Nothing AndAlso mLegacy.Success) Then
                Dim activeMatch = If(mRow.Success, mRow, mLegacy)
                Dim rowId = activeMatch.Groups("id").Value
                Dim rowSlug = activeMatch.Groups("slug").Value
                Dim rowToken = activeMatch.Groups("ticket").Value
                Dim rowChanged = activeMatch.Groups("changed").Value
                Dim rowStatus = activeMatch.Groups("status").Value.Trim()
                Dim rowPkgKey = If(mLegacy IsNot Nothing AndAlso mLegacy.Success,
                    mLegacy.Groups("pkg").Value,
                    If(currentGroup IsNot Nothing, currentGroup.PackageKey, "--"))

                If Not seenAnyHeading AndAlso mRow.Success Then
                    result.Warnings.Add(New ProjectQueueWarning With {
                        .Kind = "ticketBeforeHeading",
                        .Line = lineNo,
                        .Message = $"Line {lineNo}: ticket '{rowToken}' appears before any release package heading."
                    })
                End If

                Dim firstLine As Integer
                If seenTickets.TryGetValue(rowId, firstLine) Then
                    result.Warnings.Add(New ProjectQueueWarning With {
                        .Kind = "duplicateTicket",
                        .Line = lineNo,
                        .Message = $"Line {lineNo}: duplicate ticket '{rowId}' (already listed on line {firstLine})."
                    })
                Else
                    seenTickets(rowId) = lineNo
                End If

                Dim targetGroup As ProjectPackageGroup = Nothing
                If Not groupByKey.TryGetValue(rowPkgKey, targetGroup) Then
                    targetGroup = New ProjectPackageGroup With {
                        .PackageKey = rowPkgKey,
                        .PackageNumber = ParsePackageNumber(rowPkgKey),
                        .IsUnscheduled = (rowPkgKey = "--"),
                        .HeadingLine = lineNo
                    }
                    groupByKey(rowPkgKey) = targetGroup
                    result.Groups.Add(targetGroup)
                End If

                Dim parsedChanged = ParseFlexibleTimestamp(rowChanged)
                Dim ticketRow As New ProjectTicketRow With {
                    .Id = rowId,
                    .Slug = rowSlug,
                    .TicketToken = rowToken,
                    .Title = HumanizeSlug(rowSlug),
                    .PackageKey = targetGroup.PackageKey,
                    .PackageNumber = targetGroup.PackageNumber,
                    .IsUnscheduled = targetGroup.IsUnscheduled,
                    .QueueLine = lineNo,
                    .InQueueFile = True,
                    .QueueStatus = rowStatus,
                    .Status = rowStatus,
                    .UpdatedRaw = rowChanged,
                    .UpdatedAt = parsedChanged,
                    .IsTaken = (takenMarker <> ""),
                    .TakenMarker = takenMarker,
                    .IsIdle = (idleMarker <> ""),
                    .IdleMarker = idleMarker,
                    .IdleCount = idleCount,
                    .IdleOutcome = idleOutcome
                }
                targetGroup.Tickets.Add(ticketRow)
                Continue For
            End If

            If Not seenAnyHeading Then Continue For
            Dim trimmed = stripped.Trim()
            If trimmed.Length = 0 OrElse trimmed.StartsWith("#", StringComparison.Ordinal) Then Continue For
            If ColumnHeaderPattern.IsMatch(trimmed) Then Continue For

            If malformedRx.IsMatch(trimmed) Then
                result.Warnings.Add(New ProjectQueueWarning With {
                    .Kind = "malformedTicketRow",
                    .Line = lineNo,
                    .Message = $"Line {lineNo}: malformed ticket row '{trimmed}'."
                })
            Else
                result.Warnings.Add(New ProjectQueueWarning With {
                    .Kind = "unrecognizedBodyLine",
                    .Line = lineNo,
                    .Message = $"Line {lineNo}: unrecognized queue line '{trimmed}'."
                })
            End If
        Next

        If result.CurrentRelease <> "" Then
            For Each grp In result.Groups
                grp.IsCurrentRelease = String.Equals(grp.PackageKey, result.CurrentRelease, StringComparison.Ordinal)
            Next
        End If

        Return result
    End Function

    Public Shared Sub StripQueueMarkers(
        rawLine As String,
        ByRef strippedLine As String,
        ByRef takenMarker As String,
        ByRef idleMarker As String,
        ByRef idleCount As Integer,
        ByRef idleOutcome As String)

        strippedLine = If(rawLine, "")
        takenMarker = ""
        idleMarker = ""
        idleCount = 0
        idleOutcome = ""
        If Not strippedLine.Contains("["c) Then Return

        While True
            Dim before = strippedLine
            Dim mIdle = IdleMarkerPattern.Match(strippedLine)
            If mIdle.Success Then
                If idleMarker = "" Then
                    idleMarker = mIdle.Groups(1).Value.Trim()
                    Dim md = IdleMarkerDetailPattern.Match(idleMarker)
                    If md.Success Then
                        Integer.TryParse(md.Groups(1).Value, NumberStyles.Integer, CultureInfo.InvariantCulture, idleCount)
                        idleOutcome = md.Groups(2).Value.Trim()
                    End If
                End If
                strippedLine = strippedLine.Substring(0, mIdle.Index)
            End If

            Dim mTaken = TakenMarkerPattern.Match(strippedLine)
            If mTaken.Success Then
                If takenMarker = "" Then takenMarker = mTaken.Groups(1).Value.Trim()
                strippedLine = strippedLine.Substring(0, mTaken.Index)
            End If

            If strippedLine = before Then Exit While
        End While
    End Sub

    Private Shared Function MatchPackageHeading(text As String) As String
        If String.IsNullOrEmpty(text) Then Return Nothing
        Dim m = PackageHeadingPattern.Match(text)
        If m.Success Then Return m.Groups(1).Value
        Dim ml = LegacyReleaseHeadingPattern.Match(text)
        If ml.Success Then Return ml.Groups(1).Value
        Return Nothing
    End Function

    Public Shared Function ParsePackageNumber(packageKey As String) As Long
        If String.IsNullOrWhiteSpace(packageKey) OrElse packageKey.Trim() = "--" Then
            Return PortfolioState.Unscheduled
        End If
        Dim n As Long
        If Long.TryParse(packageKey.Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, n) AndAlso n >= 0 Then
            Return Math.Min(n, PortfolioState.Unscheduled - 1)
        End If
        Return PortfolioState.Unscheduled
    End Function

    ' ---- spec-catalog.jsonl reader ----

    Public Shared Function ReadCatalogEntries(journalPath As String) As List(Of CatalogTicketEntry)
        Dim entries As New List(Of CatalogTicketEntry)()
        If String.IsNullOrWhiteSpace(journalPath) OrElse Not File.Exists(journalPath) Then Return entries

        Dim rawText As String
        Try
            rawText = PortfolioState.ReadAllTextShared(journalPath)
        Catch
            Return entries
        End Try

        For Each rawLine In rawText.TrimStart(ChrW(&HFEFF)).Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries)
            Dim line = rawLine.Trim()
            If line.Length = 0 Then Continue For
            Try
                Using doc = JsonDocument.Parse(line)
                    If doc.RootElement.ValueKind <> JsonValueKind.Object Then Continue For
                    Dim r = doc.RootElement
                    Dim id = JsonStr(r, "id")
                    If id = "" Then Continue For
                    Dim entry As New CatalogTicketEntry With {
                        .Id = id,
                        .Name = JsonStr(r, "name"),
                        .Title = JsonStr(r, "title"),
                        .Status = JsonStr(r, "status"),
                        .Priority = CInt(JsonNum(r, "priority", 50)),
                        .File = JsonStr(r, "file"),
                        .Created = JsonStr(r, "created"),
                        .Updated = JsonStr(r, "updated"),
                        .StatusNote = JsonStr(r, "statusNote"),
                        .Package = JsonStr(r, "package"),
                        .PackageOrder = CInt(JsonNum(r, "packageOrder", 0)),
                        .PackageChanged = JsonStr(r, "packageChanged"),
                        .AwaitApproval = JsonBool(r, "awaitApproval", False)
                    }
                    Dim shipsEl As JsonElement
                    If r.TryGetProperty("shipments", shipsEl) AndAlso shipsEl.ValueKind = JsonValueKind.Array AndAlso shipsEl.GetArrayLength() > 0 Then
                        entry.HasShipments = True
                    End If
                    Dim formerEl As JsonElement
                    If r.TryGetProperty("formerIds", formerEl) AndAlso formerEl.ValueKind = JsonValueKind.Array Then
                        For Each item In formerEl.EnumerateArray()
                            If item.ValueKind = JsonValueKind.String Then
                                Dim fid = If(item.GetString(), "").Trim()
                                If fid <> "" Then entry.FormerIds.Add(fid)
                            End If
                        Next
                    End If
                    entries.Add(entry)
                End Using
            Catch
                ' Tolerate partial trailing line written concurrently by a mutator.
            End Try
        Next
        Return entries
    End Function

    ' ---- complexity and blocker parsing ----

    Public Shared Function ParseComplexityValue(rawValue As String) As (Recognised As Boolean, Grade As Integer, Level As String, Pinned As Boolean, DisplayText As String)
        If String.IsNullOrWhiteSpace(rawValue) Then Return (False, -1, "", False, "")
        Dim v = rawValue.Trim()

        Dim mg = ComplexityGradePattern.Match(v)
        If mg.Success Then
            Dim digits = mg.Groups("n").Value
            Dim grade As Integer
            If digits.Length > 1 Then
                If Not Integer.TryParse(digits, NumberStyles.Integer, CultureInfo.InvariantCulture, grade) OrElse grade > 100 Then
                    Return (False, -1, "", False, "")
                End If
            Else
                grade = Integer.Parse(digits, CultureInfo.InvariantCulture) * 10 + 5
            End If
            Dim level = If(grade <= 39, "light", If(grade <= 69, "medium", "hard"))
            Dim pinned = mg.Groups("pin").Success
            Dim disp = grade.ToString(CultureInfo.InvariantCulture) & If(pinned, " pinned", "")
            Return (True, grade, level, pinned, disp)
        End If

        For Each ws In ComplexityWordSpecs
            If ws.Rx.IsMatch(v) Then
                Return (True, ws.Grade, ws.Level, False, $"{ws.Grade.ToString(CultureInfo.InvariantCulture)} ({ws.Level})")
            End If
        Next
        Return (False, -1, "", False, "")
    End Function

    Public Shared Function ExtractBlockerLinks(
        specText As String,
        statusNote As String,
        Optional selfId As String = "",
        Optional ticketIdPattern As String = Nothing) As List(Of String)

        Dim text = If(specText, "")
        Dim note = If(statusNote, "")
        Dim idFrag = BuildTicketIdFragment(ticketIdPattern)
        Dim localIdRx = New Regex("^" & idFrag & "$", RegexOptions.CultureInvariant)
        Dim dependsIdRx = New Regex("\b(?:" & idFrag & ")\b", RegexOptions.CultureInvariant)
        Dim found As New SortedSet(Of String)(StringComparer.OrdinalIgnoreCase)

        ' 1. **Depends on:** line or bullet list directly below an empty label line.
        Dim depVal = GetDependsOnValue(text)
        If depVal IsNot Nothing Then
            For Each m As Match In dependsIdRx.Matches(depVal)
                AddBlockerIfNotSelf(found, m.Value, selfId)
            Next
        End If

        ' 2. Local Blocker: tokens in ## 10. and statusNote.
        Dim localSource = note
        Dim mSec10 = Section10Pattern.Match(text)
        If mSec10.Success Then localSource = mSec10.Groups(1).Value & vbLf & localSource
        For Each m As Match In BlockerTokenPattern.Matches(localSource)
            For Each mi As Match In BlockerOneItemPattern.Matches(m.Groups("list").Value)
                If Not mi.Groups("k").Success Then
                    Dim tok = mi.Groups("i").Value
                    If localIdRx.IsMatch(tok) Then AddBlockerIfNotSelf(found, tok, selfId)
                End If
            Next
        Next

        ' 3. Qualified <repoKey>:<id> Blocker: tokens anywhere in spec text or statusNote.
        For Each source In {text, note}
            For Each m As Match In BlockerTokenPattern.Matches(source)
                For Each mi As Match In BlockerOneItemPattern.Matches(m.Groups("list").Value)
                    If mi.Groups("k").Success Then
                        Dim pair = mi.Groups("k").Value.ToLowerInvariant() & ":" & mi.Groups("i").Value
                        AddBlockerIfNotSelf(found, pair, selfId)
                    End If
                Next
            Next
        Next

        Return found.ToList()
    End Function

    Private Shared Sub AddBlockerIfNotSelf(setTarget As SortedSet(Of String), candidate As String, selfId As String)
        If String.IsNullOrWhiteSpace(candidate) Then Return
        If Not String.IsNullOrWhiteSpace(selfId) AndAlso String.Equals(candidate, selfId, StringComparison.OrdinalIgnoreCase) Then Return
        setTarget.Add(candidate)
    End Sub

    Private Shared Function GetDependsOnValue(text As String) As String
        If String.IsNullOrEmpty(text) Then Return Nothing
        Dim mLine = DependsOnLinePattern.Match(text)
        If mLine.Success Then
            Dim v = mLine.Groups("v").Value
            If v.Trim().Length > 0 Then Return v
            Dim mList = DependsOnListPattern.Match(text)
            If mList.Success Then Return mList.Groups("v").Value
            Return ""
        End If
        Dim mOnlyList = DependsOnListPattern.Match(text)
        If mOnlyList.Success Then Return mOnlyList.Groups("v").Value
        Return Nothing
    End Function

    Private Shared Function HasPendingApproveLine(specText As String) As Boolean
        If String.IsNullOrEmpty(specText) Then Return False
        For Each m As Match In PendingApproveLinePattern.Matches(specText)
            Dim body = m.Groups(1).Value
            If Not ApproveResolvedPattern.IsMatch(body) Then Return True
        Next
        Return False
    End Function

    Public Shared Function ReadSpecMetadataCached(specPath As String, Optional ticketIdPattern As String = Nothing) As SpecMetadata
        If String.IsNullOrWhiteSpace(specPath) OrElse Not File.Exists(specPath) Then
            Return New SpecMetadata()
        End If
        Dim stamp = PortfolioState.GetFileStamp(specPath) & "|id=" & If(ticketIdPattern, "")
        SyncLock SpecMetaCache
            Dim hit As SpecMetadata = Nothing
            If SpecMetaCache.TryGetValue(specPath, hit) AndAlso hit.Stamp = stamp Then Return hit
        End SyncLock

        Dim meta As New SpecMetadata With {.Stamp = stamp}
        Try
            Dim text = PortfolioState.ReadAllTextShared(specPath)
            Dim lines = text.Split({vbCrLf, vbLf}, StringSplitOptions.None)
            Dim limit = Math.Min(lines.Length, ComplexityHeaderWindow)
            For i = 0 To limit - 1
                Dim mc = ComplexityLinePattern.Match(lines(i))
                If mc.Success Then
                    Dim parsed = ParseComplexityValue(mc.Groups(1).Value)
                    meta.RecognisedComplexity = parsed.Recognised
                    If parsed.Recognised Then
                        meta.ComplexityGrade = parsed.Grade
                        meta.ComplexityLevel = parsed.Level
                        meta.ComplexityPinned = parsed.Pinned
                        meta.ComplexityText = parsed.DisplayText
                    End If
                    Exit For
                End If
            Next
            meta.BlockerLinks = ExtractBlockerLinks(text, "", "", ticketIdPattern)
            meta.HasPendingApproval = HasPendingApproveLine(text)
        Catch
        End Try

        SyncLock SpecMetaCache
            SpecMetaCache(specPath) = meta
        End SyncLock
        Return meta
    End Function

    ' ---- sub-tab classifier and age formatter ----

    Public Shared Function ClassifyTicketSubTab(
        status As String,
        statusNote As String,
        Optional hasPendingApproval As Boolean = False) As ProjectSubTab

        Dim st = If(status, "").Trim()
        If ReleaseReadyStatuses.Contains(st) Then Return ProjectSubTab.ReleaseReady
        If String.Equals(st, "BlockQuestions", StringComparison.OrdinalIgnoreCase) OrElse
           hasPendingApproval OrElse
           (Not String.IsNullOrWhiteSpace(statusNote) AndAlso WaitingNoteTokenPattern.IsMatch(statusNote)) Then
            Return ProjectSubTab.WaitingOnOwner
        End If
        If BlockedExternalStatuses.Contains(st) Then Return ProjectSubTab.BlockedExternal
        Return ProjectSubTab.ActiveQueue
    End Function

    Public Shared Function FormatAge(updatedAt As DateTimeOffset?, now As DateTimeOffset) As String
        If Not updatedAt.HasValue Then Return ""
        Dim span = now - updatedAt.Value
        If span.TotalSeconds < 60 Then Return "just now"
        Dim mins = CInt(Math.Floor(span.TotalMinutes))
        If mins < 60 Then Return $"{mins.ToString(CultureInfo.InvariantCulture)}m"
        Dim hrs = CInt(Math.Floor(span.TotalHours))
        If hrs < 48 Then Return $"{hrs.ToString(CultureInfo.InvariantCulture)}h"
        Dim days = CInt(Math.Floor(span.TotalDays))
        If days < 14 Then Return $"{days.ToString(CultureInfo.InvariantCulture)}d"
        If days < 60 Then
            Dim weeks = Math.Max(1, days \ 7)
            Return $"{weeks.ToString(CultureInfo.InvariantCulture)}w"
        End If
        Dim months = Math.Max(1, days \ 30)
        Return $"{months.ToString(CultureInfo.InvariantCulture)}mo"
    End Function

    Public Shared Function ParseFlexibleTimestamp(text As String) As DateTimeOffset?
        If String.IsNullOrWhiteSpace(text) Then Return Nothing
        Dim trimmed = text.Trim()
        Dim dt As DateTime
        If DateTime.TryParseExact(trimmed, LocalDateFormats, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, dt) Then
            Return New DateTimeOffset(dt)
        End If
        Dim dto As DateTimeOffset
        If DateTimeOffset.TryParse(trimmed, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, dto) Then
            Return dto
        End If
        Return Nothing
    End Function

    ' ---- nightly.json reader (parity with portfolio/lib/night.ps1) ----

    Public Shared Function ReadNightlyStatus(
        repoKey As String,
        repoPath As String,
        Optional portfolioRootOverride As String = Nothing,
        Optional nowUtc As DateTimeOffset? = Nothing) As (State As NightlyDotState, StateKey As String, Tooltip As String, At As DateTimeOffset?, Ticket As String, Warning As String)

        If String.IsNullOrWhiteSpace(repoKey) Then
            Return (NightlyDotState.Unwatched, "unwatched", "Nightly: no project key", Nothing, "", "")
        End If
        Dim root = If(String.IsNullOrWhiteSpace(portfolioRootOverride), PortfolioState.PortfolioRoot, portfolioRootOverride)
        Dim nightlyPath = Path.Combine(root, "nightly.json")
        If Not File.Exists(nightlyPath) Then
            Return (NightlyDotState.Unwatched, "unwatched", "Nightly: not configured (no nightly.json)", Nothing, "", "")
        End If

        Dim nowVal = If(nowUtc.HasValue, nowUtc.Value, DateTimeOffset.UtcNow)
        Try
            Dim raw = PortfolioState.ReadAllTextShared(nightlyPath)
            Using doc = JsonDocument.Parse(raw)
                If doc.RootElement.ValueKind <> JsonValueKind.Object Then
                    Return (NightlyDotState.Stale, "stale", "Nightly: nightly.json is unreadable", Nothing, "", "nightly.json root is not a JSON object.")
                End If
                Dim rootEl = doc.RootElement
                Dim rowsEl As JsonElement
                If rootEl.TryGetProperty("rows", rowsEl) AndAlso rowsEl.ValueKind = JsonValueKind.Object Then
                    Dim rowEl As JsonElement
                    If rowsEl.TryGetProperty(repoKey, rowEl) AndAlso rowEl.ValueKind = JsonValueKind.Object Then
                        Return EvaluateNightlyRow(rowEl, nowVal, repoPath)
                    End If
                End If

                Dim watchEl As JsonElement
                If rootEl.TryGetProperty("watch", watchEl) AndAlso watchEl.ValueKind = JsonValueKind.Object Then
                    Dim relEl As JsonElement
                    If watchEl.TryGetProperty(repoKey, relEl) AndAlso relEl.ValueKind = JsonValueKind.String Then
                        Dim relFile = If(relEl.GetString(), "").Trim()
                        If relFile <> "" AndAlso Not String.IsNullOrWhiteSpace(repoPath) Then
                            Dim fullResult = If(Path.IsPathFullyQualified(relFile), relFile, Path.Combine(repoPath, relFile.Replace("/"c, Path.DirectorySeparatorChar)))
                            Return EvaluateNightlyResultFile(fullResult, nowVal)
                        End If
                        Return (NightlyDotState.Stale, "stale", "Nightly: watched result file is missing", Nothing, "", "")
                    End If
                End If
            End Using
        Catch ex As Exception
            Return (NightlyDotState.Stale, "stale", $"Nightly: nightly.json unreadable ({ex.Message})", Nothing, "", $"nightly.json unreadable: {ex.Message}")
        End Try

        Return (NightlyDotState.Unwatched, "unwatched", "Nightly: not watched", Nothing, "", "")
    End Function

    Private Shared Function IsAwaitingNextNightRun(repoPath As String, ticket As String) As Boolean
        If String.IsNullOrWhiteSpace(ticket) OrElse Not Directory.Exists(repoPath) Then Return False
        Try
            Dim journal = ""
            Dim specsDir = "PLAN"
            Dim profile = Path.Combine(repoPath, ".sza-profile.json")
            If File.Exists(profile) Then
                Using doc = JsonDocument.Parse(PortfolioState.ReadAllTextShared(profile))
                    Dim paths As JsonElement
                    If doc.RootElement.TryGetProperty("paths", paths) Then
                        journal = JsonStr(paths, "journal")
                        Dim configured = JsonStr(paths, "specsDir")
                        If Not String.IsNullOrWhiteSpace(configured) Then specsDir = configured
                    End If
                End Using
            End If
            If String.IsNullOrWhiteSpace(journal) Then journal = Path.Combine(specsDir, "spec-catalog.jsonl")
            Dim ledger = Path.Combine(repoPath, journal)
            If Not File.Exists(ledger) Then Return False
            Using stream = File.Open(ledger, FileMode.Open, FileAccess.Read, FileShare.ReadWrite Or FileShare.Delete),
                  reader As New StreamReader(stream)
                While Not reader.EndOfStream
                    Dim line = reader.ReadLine()
                    If line Is Nothing OrElse Not line.Contains(ticket, StringComparison.Ordinal) Then Continue While
                    Try
                        Using row = JsonDocument.Parse(line)
                            If String.Equals(JsonStr(row.RootElement, "id"), ticket, StringComparison.Ordinal) Then
                                Dim status = JsonStr(row.RootElement, "status")
                                Return status = "Implemented" OrElse status = "Verified"
                            End If
                        End Using
                    Catch ex As JsonException
                        ' A concurrent write can leave a partial row.
                        Continue While
                    End Try
                End While
            End Using
        Catch
            ' Optional ticket metadata must never hide the reported red result.
            Return False
        End Try
        Return False
    End Function

    Private Shared Function EvaluateNightlyRow(rowEl As JsonElement, nowUtc As DateTimeOffset, repoPath As String) As (State As NightlyDotState, StateKey As String, Tooltip As String, At As DateTimeOffset?, Ticket As String, Warning As String)
        Dim at = ParseFlexibleTimestamp(JsonStr(rowEl, "at"))
        Dim stateStr = JsonStr(rowEl, "state").Trim().ToLowerInvariant()
        Dim ticket = JsonStr(rowEl, "ticket")
        If Not at.HasValue Then
            Return (NightlyDotState.Stale, "stale", "Nightly: row has no readable time", Nothing, ticket, "")
        End If
        Dim hours = (nowUtc - at.Value.ToUniversalTime()).TotalHours
        Dim localAt = at.Value.LocalDateTime.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)
        If stateStr = "started" Then
            If hours >= NightlyRunningHours Then
                Return (NightlyDotState.Red, "red", $"Nightly: did not finish (started {localAt})", at, ticket, "")
            End If
            Return (NightlyDotState.Stale, "stale", $"Nightly: running since {localAt}", at, ticket, "")
        End If
        Dim ticketNote = If(ticket <> "", $", {ticket}", "")
        Dim isStale = (hours >= NightlyStaleHours)
        If stateStr = "red" Then
            Dim redSince = ParseFlexibleTimestamp(JsonStr(rowEl, "redSince"))
            Dim sinceText = If(redSince.HasValue, redSince.Value.LocalDateTime.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture), localAt)
            Dim staleTail = If(isStale, $" - no run since {localAt}", "")
            Dim fixNote = If(IsAwaitingNextNightRun(repoPath, ticket), " (fix closed, awaiting next night run)", "")
            Return (NightlyDotState.Red, "red", $"Nightly: red since {sinceText}{ticketNote}{staleTail}{fixNote}", at, ticket, "")
        End If
        If stateStr = "oldtree" Then
            Return (NightlyDotState.Stale, "stale", $"Nightly: tested an old tree ({localAt})", at, ticket, "")
        End If
        If isStale Then
            Return (NightlyDotState.Stale, "stale", $"Nightly: stale (last run {localAt})", at, ticket, "")
        End If
        If stateStr = "green" Then
            Return (NightlyDotState.Green, "green", $"Nightly: green ({localAt})", at, ticket, "")
        End If
        Return (NightlyDotState.Stale, "stale", $"Nightly: {If(stateStr <> "", stateStr, "unknown")} ({localAt})", at, ticket, "")
    End Function

    Private Shared Function EvaluateNightlyResultFile(filePath As String, nowUtc As DateTimeOffset) As (State As NightlyDotState, StateKey As String, Tooltip As String, At As DateTimeOffset?, Ticket As String, Warning As String)
        If Not File.Exists(filePath) Then
            Return (NightlyDotState.Stale, "stale", "Nightly: never ran (no result file)", Nothing, "", "")
        End If
        Try
            Using doc = JsonDocument.Parse(PortfolioState.ReadAllTextShared(filePath))
                If doc.RootElement.ValueKind <> JsonValueKind.Object Then
                    Return (NightlyDotState.Stale, "stale", "Nightly: result file is unreadable", Nothing, "", "")
                End If
                Dim r = doc.RootElement
                Dim at As DateTimeOffset? = Nothing
                For Each fieldName In {"finishedUtc", "finishedAtUtc", "finishedAt", "utc", "at", "checkedAt", "date"}
                    at = ParseFlexibleTimestamp(JsonStr(r, fieldName))
                    If at.HasValue Then Exit For
                Next
                If Not at.HasValue Then
                    Return (NightlyDotState.Stale, "stale", "Nightly: result file has no readable time", Nothing, "", "")
                End If
                Dim localAt = at.Value.LocalDateTime.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)
                Dim isRed = False
                Dim okEl As JsonElement
                If r.TryGetProperty("ok", okEl) AndAlso okEl.ValueKind = JsonValueKind.False Then isRed = True
                Dim exitEl As JsonElement
                If r.TryGetProperty("exitCode", exitEl) AndAlso exitEl.ValueKind <> JsonValueKind.Null Then
                    Dim rawExit = If(exitEl.ValueKind = JsonValueKind.String, exitEl.GetString(), exitEl.GetRawText())
                    If Not String.Equals(If(rawExit, "").Trim(), "0", StringComparison.Ordinal) Then isRed = True
                End If
                If NightlyRedTextPattern.IsMatch(JsonStr(r, "verdict")) Then isRed = True
                If NightlyRedStatusPattern.IsMatch(JsonStr(r, "status")) Then isRed = True

                If (nowUtc - at.Value.ToUniversalTime()).TotalHours >= NightlyStaleHours Then
                    Dim lastWord = If(isRed, "red", "green")
                    Return (NightlyDotState.Stale, "stale", $"Nightly: stale (last {lastWord} at {localAt})", at, "", "")
                End If
                If isRed Then
                    Return (NightlyDotState.Red, "red", $"Nightly: red ({localAt})", at, "", "")
                End If
                If String.Equals(JsonStr(r, "isolationMode"), "git-clone", StringComparison.OrdinalIgnoreCase) Then
                    Return (NightlyDotState.Stale, "stale", $"Nightly: tested an old tree ({localAt})", at, "", "")
                End If
                Return (NightlyDotState.Green, "green", $"Nightly: green ({localAt})", at, "", "")
            End Using
        Catch
            Return (NightlyDotState.Stale, "stale", "Nightly: result file is unreadable", Nothing, "", "")
        End Try
    End Function

    ' ---- closed-since-build counter (parity with releases/_lib.ps1 Get-RlClosedSinceBuild) ----

    Public Shared Function ComputeClosedSinceBuild(
        repoPath As String,
        catalogRows As IEnumerable(Of CatalogTicketEntry),
        Optional releaseRepo As ReleaseRepo = Nothing) As (Count As Integer?, LastBuildAt As DateTimeOffset?, LastBuildKind As String, Text As String)

        Dim lastBuild As DateTimeOffset? = Nothing
        Dim lastKind = ""
        Dim buildsPath = ""
        If Not String.IsNullOrWhiteSpace(repoPath) Then
            Dim paths = PortfolioState.GetProjectProfilePaths(repoPath)
            If Not String.IsNullOrWhiteSpace(paths.ReleasesDir) Then
                buildsPath = Path.Combine(paths.ReleasesDir, "builds.json")
            End If
        End If

        If buildsPath <> "" AndAlso File.Exists(buildsPath) Then
            Try
                Using doc = JsonDocument.Parse(PortfolioState.ReadAllTextShared(buildsPath))
                    Dim buildsEl As JsonElement
                    If doc.RootElement.ValueKind = JsonValueKind.Object AndAlso
                       doc.RootElement.TryGetProperty("builds", buildsEl) AndAlso
                       buildsEl.ValueKind = JsonValueKind.Array Then
                        For Each b In buildsEl.EnumerateArray()
                            Dim parsed = ParseFlexibleTimestamp(JsonStr(b, "builtAt"))
                            If parsed.HasValue AndAlso (Not lastBuild.HasValue OrElse parsed.Value > lastBuild.Value) Then
                                lastBuild = parsed
                                lastKind = JsonStr(b, "kind")
                            End If
                        Next
                    End If
                End Using
            Catch
            End Try
        End If

        If Not lastBuild.HasValue AndAlso releaseRepo IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(releaseRepo.LastBuildAt) Then
            lastBuild = ParseFlexibleTimestamp(releaseRepo.LastBuildAt)
        End If

        If Not lastBuild.HasValue Then
            Return (Nothing, Nothing, lastKind, "No build recorded")
        End If

        Dim floorTicks = lastBuild.Value.Ticks - (lastBuild.Value.Ticks Mod TimeSpan.TicksPerMinute)
        Dim floorInstant = New DateTimeOffset(floorTicks, lastBuild.Value.Offset)
        Dim count = 0
        If catalogRows IsNot Nothing Then
            For Each row In catalogRows
                If row Is Nothing OrElse Not String.Equals(row.Status, "Implemented", StringComparison.Ordinal) Then Continue For
                Dim upd = ParseFlexibleTimestamp(row.Updated)
                If Not upd.HasValue OrElse upd.Value >= floorInstant Then
                    count += 1
                End If
            Next
        End If
        Dim text = $"{count.ToString(CultureInfo.InvariantCulture)} closed since build"
        Return (count, lastBuild, lastKind, text)
    End Function

    ' ---- stamp helper ----

    Public Shared Function GetWorkspaceStamp(repo As RepoInfo) As String
        If repo Is Nothing OrElse String.IsNullOrWhiteSpace(repo.Path) Then Return "none"
        Dim paths = PortfolioState.GetProjectProfilePaths(repo.Path)
        Dim root = PortfolioState.PortfolioRoot
        Dim sb As New StringBuilder()
        sb.Append(repo.Key).Append("|"c).Append(paths.Stamp)
        sb.Append("|q=").Append(PortfolioState.GetFileStamp(paths.ReleaseQueue))
        sb.Append("|j=").Append(PortfolioState.GetFileStamp(paths.Journal))
        If paths.SpecsDir <> "" Then
            sb.Append("|rp=").Append(PortfolioState.GetFileStamp(Path.Combine(paths.SpecsDir, "release-prep.json")))
        End If
        If paths.ReleasesDir <> "" Then
            sb.Append("|b=").Append(PortfolioState.GetFileStamp(Path.Combine(paths.ReleasesDir, "builds.json")))
            sb.Append("|c=").Append(PortfolioState.GetFileStamp(Path.Combine(paths.ReleasesDir, "channels.json")))
        End If
        sb.Append("|pq=").Append(PortfolioState.GetFileStamp(PortfolioState.GetPortfolioQueuePath()))
        sb.Append("|n=").Append(PortfolioState.GetFileStamp(Path.Combine(root, "nightly.json")))
        sb.Append("|s=").Append(PortfolioState.GetFileStamp(Path.Combine(root, "PAUSE")))
        sb.Append("|st=").Append(PortfolioState.GetFileStamp(Path.Combine(root, "STOP")))
        Return sb.ToString()
    End Function

    ' ---- main snapshot aggregator ----

    Public Shared Function LoadSnapshot(
        repo As RepoInfo,
        Optional allRepos As IEnumerable(Of RepoInfo) = Nothing,
        Optional queueSnapshot As QueueSnapshot = Nothing,
        Optional walkSnapshot As WalkSnapshot = Nothing,
        Optional releasesSnapshot As ReleasesSnapshot = Nothing,
        Optional stopInfo As StopInfo = Nothing,
        Optional nowOverride As DateTimeOffset? = Nothing) As ProjectWorkspaceSnapshot

        Dim snap As New ProjectWorkspaceSnapshot()
        If repo Is Nothing Then Return snap

        Dim nowLocal = If(nowOverride.HasValue, nowOverride.Value, DateTimeOffset.Now)
        Dim nowUtc = nowLocal.ToUniversalTime()
        Dim paths = PortfolioState.GetProjectProfilePaths(repo.Path)

        snap.RepoKey = repo.Key
        snap.RepoPath = repo.Path
        snap.SpecsDir = paths.SpecsDir
        snap.QueueFilePath = paths.ReleaseQueue
        snap.QueueFileExists = (paths.ReleaseQueue <> "" AndAlso File.Exists(paths.ReleaseQueue))
        snap.QueueOrder = PortfolioState.GetQueueOrder()
        snap.ReadAt = nowLocal
        snap.Stamp = GetWorkspaceStamp(repo)

        If queueSnapshot Is Nothing Then queueSnapshot = PortfolioState.ReadQueue()
        If stopInfo Is Nothing Then stopInfo = PortfolioState.GetStopInfo()

        ' Higher-ranked enabled non-held projects (matters when queueOrder is rank).
        Dim higherRanked = ComputeHigherRankedProjects(repo, allRepos, snap.QueueOrder)
        snap.HigherRankedProjects = higherRanked

        ' 1. Parse private RELEASE_QUEUE.md non-lockingly.
        Dim parsedQueue As ParsedReleaseQueue
        If snap.QueueFileExists Then
            Try
                Dim rawQueue = PortfolioState.ReadAllTextShared(paths.ReleaseQueue)
                parsedQueue = ParseReleaseQueueText(rawQueue, paths.TicketIdPattern, paths.ReleaseQueue)
                snap.CurrentRelease = parsedQueue.CurrentRelease
            Catch ex As Exception
                parsedQueue = New ParsedReleaseQueue With {.Present = False, .QueueFilePath = paths.ReleaseQueue}
                snap.Warnings.Add(New ProjectQueueWarning With {
                    .Kind = "unreadableFile",
                    .Line = 0,
                    .Message = $"Could not read queue file '{paths.ReleaseQueue}': {ex.Message}"
                })
            End Try
        Else
            parsedQueue = New ParsedReleaseQueue With {.Present = False, .QueueFilePath = paths.ReleaseQueue}
            snap.Warnings.Add(New ProjectQueueWarning With {
                .Kind = "missingFile",
                .Line = 0,
                .Message = $"No private ticket queue file was found at '{paths.ReleaseQueue}'. Use Seed Queue.. to create one or open the raw path."
            })
        End If
        snap.Warnings.AddRange(parsedQueue.Warnings)

        ' 2. Read spec-catalog.jsonl and index by id and formerIds.
        Dim catalogEntries = ReadCatalogEntries(paths.Journal)
        Dim catalogById As New Dictionary(Of String, CatalogTicketEntry)(StringComparer.OrdinalIgnoreCase)
        For Each entry In catalogEntries
            catalogById(entry.Id) = entry
            For Each fid In entry.FormerIds
                If Not catalogById.ContainsKey(fid) Then catalogById(fid) = entry
            Next
        Next

        ' 3. Index global QueueSnapshot and WalkSnapshot rows.
        Dim globalPosById As New Dictionary(Of String, Integer)(StringComparer.OrdinalIgnoreCase)
        Dim pinnedById As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim heldTicketIds As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        If queueSnapshot IsNot Nothing Then
            For i = 0 To queueSnapshot.Rows.Count - 1
                Dim qr = queueSnapshot.Rows(i)
                If Not String.Equals(qr.Repo, repo.Key, StringComparison.OrdinalIgnoreCase) OrElse String.IsNullOrEmpty(qr.Id) Then Continue For
                If Not globalPosById.ContainsKey(qr.Id) Then globalPosById(qr.Id) = i + 1
                If qr.IsPinned Then pinnedById.Add(qr.Id)
            Next
            For Each hr In queueSnapshot.Held
                If String.Equals(hr.Repo, repo.Key, StringComparison.OrdinalIgnoreCase) AndAlso Not String.IsNullOrEmpty(hr.Id) Then
                    heldTicketIds.Add(hr.Id)
                End If
            Next
        End If

        Dim walkById As New Dictionary(Of String, WalkRow)(StringComparer.OrdinalIgnoreCase)
        If walkSnapshot IsNot Nothing AndAlso walkSnapshot.Ok Then
            For Each wr In walkSnapshot.Rows
                If String.Equals(wr.Repo, repo.Key, StringComparison.OrdinalIgnoreCase) AndAlso Not String.IsNullOrEmpty(wr.Id) Then
                    If Not walkById.ContainsKey(wr.Id) Then walkById(wr.Id) = wr
                End If
            Next
        End If

        ' 4. Enrich every ticket row from RELEASE_QUEUE.md.
        Dim seenCatalogIds As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim releaseReadyList As New List(Of ProjectTicketRow)()
        For Each grp In parsedQueue.Groups
            snap.PackageGroups.Add(grp)
            For Each row In grp.Tickets
                Dim entry As CatalogTicketEntry = Nothing
                If catalogById.TryGetValue(row.Id, entry) Then
                    seenCatalogIds.Add(entry.Id)
                    If Not String.Equals(row.QueueStatus, entry.Status, StringComparison.Ordinal) Then
                        row.HasStatusDrift = True
                        snap.Warnings.Add(New ProjectQueueWarning With {
                            .Kind = "statusDrift",
                            .Line = row.QueueLine,
                            .Message = $"Line {row.QueueLine}: '{row.Id}' shows '{row.QueueStatus}' in the queue file but '{entry.Status}' in the catalog."
                        })
                    End If
                    ApplyCatalogAndSpecData(row, entry, repo, paths.TicketIdPattern, nowLocal)
                Else
                    snap.Warnings.Add(New ProjectQueueWarning With {
                        .Kind = "notInCatalog",
                        .Line = row.QueueLine,
                        .Message = $"Line {row.QueueLine}: '{row.Id}' is listed in the queue file but missing from the active catalog."
                    })
                    row.AgeText = FormatAge(row.UpdatedAt, nowLocal)
                    If repo.IdleIds IsNot Nothing AndAlso repo.IdleIds.Contains(row.Id) Then row.IsIdle = True
                End If

                ApplyGlobalJoin(row, globalPosById, pinnedById, heldTicketIds, walkById, repo, higherRanked)
                row.PrimaryCategory = ClassifyTicketSubTab(row.Status, row.StatusNote, row.HasPendingApproval)
                snap.AllTickets.Add(row)
                If ReleaseReadyStatuses.Contains(row.Status) Then
                    releaseReadyList.Add(row)
                ElseIf Not String.Equals(row.Status, "Archived", StringComparison.OrdinalIgnoreCase) Then
                    snap.ActiveQueueTickets.Add(row)
                End If
                If row.PrimaryCategory = ProjectSubTab.WaitingOnOwner Then
                    snap.WaitingOnOwnerTickets.Add(row)
                ElseIf row.PrimaryCategory = ProjectSubTab.BlockedExternal Then
                    snap.BlockedExternalTickets.Add(row)
                End If
            Next
        Next

        ' 5. Add catalog-only tickets (Release Ready backlog, plus any Waiting/Blocked not in queue file).
        For Each entry In catalogEntries
            If seenCatalogIds.Contains(entry.Id) Then Continue For
            If String.Equals(entry.Status, "Archived", StringComparison.OrdinalIgnoreCase) Then Continue For

            Dim row As New ProjectTicketRow With {
                .Id = entry.Id,
                .Slug = entry.Name,
                .TicketToken = If(entry.Name <> "", $"{entry.Id}_{entry.Name}", entry.Id),
                .PackageKey = If(entry.Package <> "", entry.Package, "--"),
                .PackageNumber = ParsePackageNumber(entry.Package),
                .IsUnscheduled = (String.IsNullOrWhiteSpace(entry.Package) OrElse entry.Package.Trim() = "--"),
                .PackageOrder = entry.PackageOrder,
                .InQueueFile = False
            }
            ApplyCatalogAndSpecData(row, entry, repo, paths.TicketIdPattern, nowLocal)
            ApplyGlobalJoin(row, globalPosById, pinnedById, heldTicketIds, walkById, repo, higherRanked)
            row.PrimaryCategory = ClassifyTicketSubTab(row.Status, row.StatusNote, row.HasPendingApproval)

            If ReleaseReadyStatuses.Contains(entry.Status) Then
                Dim unshipped = (Not String.IsNullOrWhiteSpace(entry.Package) OrElse Not entry.HasShipments)
                If unshipped Then
                    releaseReadyList.Add(row)
                    snap.AllTickets.Add(row)
                End If
            ElseIf row.PrimaryCategory = ProjectSubTab.WaitingOnOwner Then
                snap.WaitingOnOwnerTickets.Add(row)
                snap.AllTickets.Add(row)
            ElseIf row.PrimaryCategory = ProjectSubTab.BlockedExternal Then
                snap.BlockedExternalTickets.Add(row)
                snap.AllTickets.Add(row)
            End If
        Next

        snap.ReleaseReadyTickets = releaseReadyList _
            .OrderBy(Function(t) t.PackageNumber) _
            .ThenBy(Function(t) If(t.PackageOrder > 0, t.PackageOrder, Integer.MaxValue)) _
            .ThenBy(Function(t) t.Id, StringComparer.OrdinalIgnoreCase) _
            .ToList()

        ' 6. Populate ProjectSnapshotHeader.
        snap.Header = BuildSnapshotHeader(repo, snap, catalogEntries, releasesSnapshot, stopInfo, nowUtc)
        If snap.Header.ReleasePrepWarning <> "" Then
            snap.Warnings.Add(New ProjectQueueWarning With {
                .Kind = "releasePrepUnreadable",
                .Line = 0,
                .Message = snap.Header.ReleasePrepWarning
            })
        End If
        If snap.CurrentRelease = "" Then snap.CurrentRelease = snap.Header.CurrentRelease

        Return snap
    End Function

    Private Shared Sub ApplyCatalogAndSpecData(
        row As ProjectTicketRow,
        entry As CatalogTicketEntry,
        repo As RepoInfo,
        ticketIdPattern As String,
        nowLocal As DateTimeOffset)

        row.Status = entry.Status
        row.Priority = entry.Priority
        row.RelativeSpecFile = entry.File
        row.StatusNote = entry.StatusNote
        row.HasShipments = entry.HasShipments
        row.HasPendingApproval = entry.AwaitApproval
        If entry.PackageOrder > 0 Then row.PackageOrder = entry.PackageOrder

        If Not String.IsNullOrWhiteSpace(entry.Title) Then
            row.Title = entry.Title
        ElseIf String.IsNullOrWhiteSpace(row.Title) Then
            row.Title = HumanizeSlug(If(entry.Name <> "", entry.Name, row.Slug))
        End If

        If Not String.IsNullOrWhiteSpace(entry.Updated) Then
            row.UpdatedRaw = entry.Updated
            row.UpdatedAt = ParseFlexibleTimestamp(entry.Updated)
        End If
        row.AgeText = FormatAge(row.UpdatedAt, nowLocal)

        If Not String.IsNullOrWhiteSpace(entry.File) AndAlso Not String.IsNullOrWhiteSpace(repo.Path) Then
            Dim fullSpec = If(Path.IsPathFullyQualified(entry.File), entry.File, Path.Combine(repo.Path, entry.File.Replace("/"c, Path.DirectorySeparatorChar)))
            row.SpecFilePath = fullSpec
            If File.Exists(fullSpec) Then
                Dim meta = ReadSpecMetadataCached(fullSpec, ticketIdPattern)
                row.ComplexityGrade = meta.ComplexityGrade
                row.ComplexityLevel = meta.ComplexityLevel
                row.ComplexityPinned = meta.ComplexityPinned
                row.ComplexityText = meta.ComplexityText
                row.HasPendingApproval = row.HasPendingApproval OrElse meta.HasPendingApproval
                row.BlockerLinks = meta.BlockerLinks.Where(Function(b) Not String.Equals(b, row.Id, StringComparison.OrdinalIgnoreCase)).ToList()
            End If
        End If

        If Not String.IsNullOrWhiteSpace(entry.StatusNote) Then
            Dim noteBlockers = ExtractBlockerLinks("", entry.StatusNote, row.Id, ticketIdPattern)
            If noteBlockers.Count > 0 Then
                Dim merged = New SortedSet(Of String)(row.BlockerLinks, StringComparer.OrdinalIgnoreCase)
                For Each b In noteBlockers
                    If Not String.Equals(b, row.Id, StringComparison.OrdinalIgnoreCase) Then merged.Add(b)
                Next
                row.BlockerLinks = merged.ToList()
            End If
        End If

        If repo.IdleIds IsNot Nothing AndAlso repo.IdleIds.Contains(row.Id) Then
            row.IsIdle = True
        End If
    End Sub

    Private Shared Sub ApplyGlobalJoin(
        row As ProjectTicketRow,
        globalPosById As Dictionary(Of String, Integer),
        pinnedById As HashSet(Of String),
        heldTicketIds As HashSet(Of String),
        walkById As Dictionary(Of String, WalkRow),
        repo As RepoInfo,
        higherRanked As List(Of String))

        Dim pos As Integer
        If globalPosById.TryGetValue(row.Id, pos) Then row.GlobalQueuePosition = pos
        row.IsPinned = pinnedById.Contains(row.Id)
        row.IsTicketHeld = heldTicketIds.Contains(row.Id)
        row.IsHeld = repo.IsHeld OrElse row.IsTicketHeld
        If higherRanked IsNot Nothing AndAlso higherRanked.Count > 0 Then
            row.HigherRankedProjects = New List(Of String)(higherRanked)
        End If

        Dim wr As WalkRow = Nothing
        If walkById.TryGetValue(row.Id, wr) Then
            row.WalkState = wr.StateText
            row.WalkFreesCount = wr.Frees
            If row.Title = "" AndAlso wr.Title <> "" Then row.Title = wr.Title
        End If
    End Sub

    Private Shared Function ComputeHigherRankedProjects(
        repo As RepoInfo,
        allRepos As IEnumerable(Of RepoInfo),
        queueOrder As String) As List(Of String)

        Dim higher As New List(Of String)()
        If String.Equals(queueOrder, "list", StringComparison.OrdinalIgnoreCase) Then Return higher
        If allRepos Is Nothing OrElse repo Is Nothing Then Return higher

        For Each other In allRepos.OrderBy(Function(r) r.Rank).ThenBy(Function(r) r.Index)
            If other Is Nothing Then Continue For
            If String.Equals(other.Key, repo.Key, StringComparison.OrdinalIgnoreCase) Then Exit For
            If other.Enabled AndAlso Not other.IsHeld Then
                higher.Add(other.Key)
            End If
        Next
        Return higher
    End Function

    Private Shared Function BuildSnapshotHeader(
        repo As RepoInfo,
        snap As ProjectWorkspaceSnapshot,
        catalogEntries As List(Of CatalogTicketEntry),
        releasesSnapshot As ReleasesSnapshot,
        stopInfo As StopInfo,
        nowUtc As DateTimeOffset) As ProjectSnapshotHeader

        Dim header As New ProjectSnapshotHeader With {
            .RepoKey = repo.Key,
            .RepoPath = repo.Path,
            .CurrentRelease = If(snap.CurrentRelease <> "", snap.CurrentRelease, repo.CurrentRelease),
            .Enabled = repo.Enabled,
            .IsHeld = repo.IsHeld,
            .RegistryHold = repo.RegistryHold,
            .QueueHold = repo.QueueHold,
            .IsPaused = (stopInfo IsNot Nothing AndAlso stopInfo.Paused),
            .ActiveQueueCount = snap.ActiveQueueTickets.Count,
            .ReleaseReadyCount = snap.ReleaseReadyTickets.Count,
            .WaitingOnOwnerCount = snap.WaitingOnOwnerTickets.Count,
            .BlockedExternalCount = snap.BlockedExternalTickets.Count
        }

        If stopInfo IsNot Nothing Then
            Dim repoStop = stopInfo.TargetStops.FirstOrDefault(Function(t) String.Equals(t.Kind, "repo", StringComparison.OrdinalIgnoreCase) AndAlso String.Equals(t.Target, repo.Key, StringComparison.OrdinalIgnoreCase))
            If repoStop IsNot Nothing Then
                header.IsFrozen = True
                header.FreezeLevel = repoStop.Level
            ElseIf stopInfo.Present Then
                header.IsFrozen = True
                header.FreezeLevel = stopInfo.Level
            End If
        End If

        If header.IsFrozen Then
            header.StatusBadgeText = If(header.FreezeLevel <> "", $"Frozen ({header.FreezeLevel})", "Frozen")
        ElseIf header.IsPaused Then
            header.StatusBadgeText = "Paused"
        ElseIf header.IsHeld Then
            header.StatusBadgeText = "Held"
        ElseIf Not header.Enabled Then
            header.StatusBadgeText = "Disabled"
        Else
            header.StatusBadgeText = "Enabled"
        End If

        Dim rp = PortfolioState.GetReleasePrepState(repo.Path)
        header.ReleasePrepOpen = rp.Open
        header.ReleasePrepPhase = rp.Phase
        header.ReleasePrepWarning = rp.Warning

        Dim relRepo As ReleaseRepo = Nothing
        If releasesSnapshot IsNot Nothing AndAlso releasesSnapshot.Ok Then
            relRepo = releasesSnapshot.Repos.FirstOrDefault(Function(r) String.Equals(r.Key, repo.Key, StringComparison.OrdinalIgnoreCase))
        End If
        If relRepo IsNot Nothing Then
            header.HasReleaseLedger = relRepo.HasLedger
            header.LastBuildText = relRepo.LastBuild
            header.LastBuildDate = relRepo.LastBuildAt
            header.LastBuildTooltip = relRepo.BuildsTip
            header.UnpublishedCount = relRepo.Unpublished.Count
            For Each col In ReleasesSnapshot.Columns
                Dim cell As ReleaseCell = Nothing
                If relRepo.Cells.TryGetValue(col.Kind, cell) AndAlso cell IsNot Nothing AndAlso cell.Text <> "" Then
                    header.StoreBadges.Add(New StoreReviewBadge With {
                        .ChannelKey = col.Kind,
                        .Header = col.Header,
                        .Text = cell.Text,
                        .Tooltip = cell.Tip,
                        .Severity = cell.Severity
                    })
                End If
            Next
        End If

        Dim nightly = ReadNightlyStatus(repo.Key, repo.Path, Nothing, nowUtc)
        header.NightlyState = nightly.State
        header.NightlyStateKey = nightly.StateKey
        header.NightlyTooltip = nightly.Tooltip
        header.NightlyAt = nightly.At
        header.NightlyTicket = nightly.Ticket
        If nightly.Warning <> "" Then
            snap.Warnings.Add(New ProjectQueueWarning With {
                .Kind = "nightlyUnreadable",
                .Line = 0,
                .Message = nightly.Warning
            })
        End If

        Dim closed = ComputeClosedSinceBuild(repo.Path, catalogEntries, relRepo)
        header.ClosedSinceBuildCount = closed.Count
        header.LastBuildAt = closed.LastBuildAt
        header.ClosedSinceBuildText = closed.Text

        Return header
    End Function

    ' ---- sub-tab filtering, persistence & validation helpers (CANONR-0974) ----

    Private Shared ReadOnly CanonicalStatusOrder As String() = {
        "Draft", "Approved", "Tactical", "In Progress", "Partial", "Broken",
        "Implemented", "Verified", "BlockNeedUserTest", "BlockQuestions",
        "BlockByOtherTask", "BlockExternal"
    }

    Public Shared Function ParseSubTabKey(raw As String) As ProjectSubTab
        Select Case If(raw, "").Trim().ToLowerInvariant()
            Case "ready", "releaseready", "release-ready"
                Return ProjectSubTab.ReleaseReady
            Case "waiting", "waitingonowner", "waiting-on-owner"
                Return ProjectSubTab.WaitingOnOwner
            Case "blocked", "blockedexternal", "blocked-external"
                Return ProjectSubTab.BlockedExternal
            Case Else
                Return ProjectSubTab.ActiveQueue
        End Select
    End Function

    Public Shared Function FormatSubTabKey(tab As ProjectSubTab) As String
        Select Case tab
            Case ProjectSubTab.ReleaseReady : Return "ready"
            Case ProjectSubTab.WaitingOnOwner : Return "waiting"
            Case ProjectSubTab.BlockedExternal : Return "blocked"
            Case Else : Return "active"
        End Select
    End Function

    Public Shared Function ParseStatusChipSelection(raw As String) As HashSet(Of String)
        Dim setResult As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        If String.IsNullOrWhiteSpace(raw) Then Return setResult
        For Each part In raw.Split(","c, StringSplitOptions.RemoveEmptyEntries)
            Dim trimmed = part.Trim()
            If trimmed.Length > 0 Then
                setResult.Add(ResolveCanonicalStatusName(trimmed))
            End If
        Next
        Return setResult
    End Function

    Public Shared Function FormatStatusChipSelection(statuses As IEnumerable(Of String)) As String
        If statuses Is Nothing Then Return ""
        Dim cleaned = statuses _
            .Where(Function(s) Not String.IsNullOrWhiteSpace(s)) _
            .Select(Function(s) ResolveCanonicalStatusName(s.Trim())) _
            .Distinct(StringComparer.OrdinalIgnoreCase) _
            .OrderBy(Function(s) s, StringComparer.OrdinalIgnoreCase) _
            .ToArray()
        Return String.Join(",", cleaned)
    End Function

    Private Shared Function ResolveCanonicalStatusName(status As String) As String
        For Each known In CanonicalStatusOrder
            If String.Equals(known, status, StringComparison.OrdinalIgnoreCase) Then Return known
        Next
        Return status
    End Function

    Private Shared Function GetStatusSortIndex(status As String) As Integer
        For i = 0 To CanonicalStatusOrder.Length - 1
            If String.Equals(CanonicalStatusOrder(i), status, StringComparison.OrdinalIgnoreCase) Then Return i
        Next
        Return Integer.MaxValue
    End Function

    Public Shared Function MatchesTicketSearch(row As ProjectTicketRow, searchQuery As String) As Boolean
        If String.IsNullOrWhiteSpace(searchQuery) Then Return True
        If row Is Nothing Then Return False

        Dim tokens = searchQuery.Trim().Split({" "c, ControlChars.Tab}, StringSplitOptions.RemoveEmptyEntries)
        If tokens.Length = 0 Then Return True

        For Each token In tokens
            Dim matched = ContainsIgnoreCase(row.Id, token) OrElse
                          ContainsIgnoreCase(row.Title, token) OrElse
                          ContainsIgnoreCase(row.Slug, token) OrElse
                          ContainsIgnoreCase(row.TicketToken, token) OrElse
                          ContainsIgnoreCase(row.Status, token) OrElse
                          ContainsIgnoreCase(row.QueueStatus, token) OrElse
                          ContainsIgnoreCase(row.BlockerSummary, token)
            If Not matched Then Return False
        Next
        Return True
    End Function

    Private Shared Function ContainsIgnoreCase(source As String, needle As String) As Boolean
        If String.IsNullOrEmpty(source) OrElse String.IsNullOrEmpty(needle) Then Return False
        Return source.IndexOf(needle, StringComparison.OrdinalIgnoreCase) >= 0
    End Function

    Public Shared Function GetAvailableStatusesForSubTab(
        snap As ProjectWorkspaceSnapshot,
        activeTab As ProjectSubTab,
        Optional alwaysInclude As IEnumerable(Of String) = Nothing) As List(Of (Status As String, Count As Integer))

        Dim counts As New Dictionary(Of String, Integer)(StringComparer.OrdinalIgnoreCase)
        Dim displayNames As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)

        If snap IsNot Nothing Then
            For Each row In snap.GetSubTabTickets(activeTab)
                If row Is Nothing OrElse String.IsNullOrWhiteSpace(row.Status) Then Continue For
                Dim canonical = ResolveCanonicalStatusName(row.Status.Trim())
                Dim prev As Integer = 0
                counts.TryGetValue(canonical, prev)
                counts(canonical) = prev + 1
                If Not displayNames.ContainsKey(canonical) Then displayNames(canonical) = canonical
            Next
        End If

        If alwaysInclude IsNot Nothing Then
            For Each raw In alwaysInclude
                If String.IsNullOrWhiteSpace(raw) Then Continue For
                Dim canonical = ResolveCanonicalStatusName(raw.Trim())
                If Not counts.ContainsKey(canonical) Then
                    counts(canonical) = 0
                    displayNames(canonical) = canonical
                End If
            Next
        End If

        Return counts _
            .OrderBy(Function(kv) GetStatusSortIndex(kv.Key)) _
            .ThenBy(Function(kv) kv.Key, StringComparer.OrdinalIgnoreCase) _
            .Select(Function(kv) (displayNames(kv.Key), kv.Value)) _
            .ToList()
    End Function

    Public Shared Function BuildFilteredPackageGroups(
        snap As ProjectWorkspaceSnapshot,
        activeTab As ProjectSubTab,
        searchQuery As String,
        selectedStatuses As ICollection(Of String)) As List(Of ProjectPackageGroup)

        Dim result As New List(Of ProjectPackageGroup)()
        If snap Is Nothing Then Return result

        Dim hasSearch = Not String.IsNullOrWhiteSpace(searchQuery)
        Dim hasStatusFilter = (selectedStatuses IsNot Nothing AndAlso selectedStatuses.Count > 0)
        Dim hasAnyFilter = hasSearch OrElse hasStatusFilter

        Dim statusSet As HashSet(Of String) = Nothing
        If hasStatusFilter Then
            statusSet = New HashSet(Of String)(selectedStatuses, StringComparer.OrdinalIgnoreCase)
        End If

        If activeTab = ProjectSubTab.ActiveQueue Then
            For Each grp In snap.PackageGroups
                If grp Is Nothing Then Continue For
                Dim filteredTickets As New List(Of ProjectTicketRow)()
                For Each t In grp.Tickets
                    If t Is Nothing Then Continue For
                    If ReleaseReadyStatuses.Contains(t.Status) OrElse String.Equals(t.Status, "Archived", StringComparison.OrdinalIgnoreCase) Then Continue For
                    If hasStatusFilter AndAlso Not statusSet.Contains(If(t.Status, "").Trim()) Then Continue For
                    If hasSearch AndAlso Not MatchesTicketSearch(t, searchQuery) Then Continue For
                    filteredTickets.Add(t)
                Next
                If hasAnyFilter AndAlso filteredTickets.Count = 0 Then Continue For
                result.Add(New ProjectPackageGroup With {
                    .PackageKey = grp.PackageKey,
                    .PackageNumber = grp.PackageNumber,
                    .IsUnscheduled = grp.IsUnscheduled,
                    .IsCurrentRelease = grp.IsCurrentRelease,
                    .HeadingLine = grp.HeadingLine,
                    .Tickets = filteredTickets
                })
            Next
            Return result
        End If

        Dim sourceTickets = snap.GetSubTabTickets(activeTab)
        Dim grouped As New Dictionary(Of String, ProjectPackageGroup)(StringComparer.Ordinal)
        For Each t In sourceTickets
            If t Is Nothing Then Continue For
            If hasStatusFilter AndAlso Not statusSet.Contains(If(t.Status, "").Trim()) Then Continue For
            If hasSearch AndAlso Not MatchesTicketSearch(t, searchQuery) Then Continue For

            Dim pkgKey = If(String.IsNullOrWhiteSpace(t.PackageKey), "--", t.PackageKey.Trim())
            Dim target As ProjectPackageGroup = Nothing
            If Not grouped.TryGetValue(pkgKey, target) Then
                target = New ProjectPackageGroup With {
                    .PackageKey = pkgKey,
                    .PackageNumber = ParsePackageNumber(pkgKey),
                    .IsUnscheduled = (pkgKey = "--"),
                    .IsCurrentRelease = (snap.CurrentRelease <> "" AndAlso String.Equals(pkgKey, snap.CurrentRelease, StringComparison.Ordinal)),
                    .HeadingLine = 0
                }
                grouped(pkgKey) = target
            End If
            target.Tickets.Add(t)
        Next

        result.AddRange(grouped.Values _
            .OrderBy(Function(g) g.PackageNumber) _
            .ThenBy(Function(g) g.PackageKey, StringComparer.Ordinal))
        Return result
    End Function

    Public Shared Function ParseReleaseQueueValidationJson(
        jsonText As String,
        exitCode As Integer,
        Optional errorOutput As String = "") As QueueValidationResult

        Dim result As New QueueValidationResult With {
            .ExitCode = exitCode,
            .MissingFile = (exitCode = 2),
            .Status = If(exitCode = 0, "ok", If(exitCode = 2, "missing", "error"))
        }

        Dim payload = If(jsonText, "").Trim()
        Dim startIdx = payload.IndexOf("{"c)
        Dim endIdx = payload.LastIndexOf("}"c)
        If startIdx < 0 OrElse endIdx <= startIdx Then
            Dim fallbackMsg = If(Not String.IsNullOrWhiteSpace(errorOutput), errorOutput.Trim(), payload)
            If String.IsNullOrWhiteSpace(fallbackMsg) Then
                fallbackMsg = If(exitCode = 2, "Queue file is missing.", $"Queue validation exited with code {exitCode.ToString(CultureInfo.InvariantCulture)}.")
            End If
            result.Ok = (exitCode = 0)
            result.ErrorMessage = fallbackMsg
            Return result
        End If

        Dim jsonSlice = payload.Substring(startIdx, endIdx - startIdx + 1)
        Try
            Using doc = JsonDocument.Parse(jsonSlice)
                If doc.RootElement.ValueKind <> JsonValueKind.Object Then
                    result.ErrorMessage = "Queue validation returned an unexpected JSON shape."
                    Return result
                End If
                Dim r = doc.RootElement
                result.Ok = JsonBool(r, "ok", exitCode = 0)
                result.Status = JsonStr(r, "status")
                Dim parsedExit = CInt(JsonNum(r, "exitCode", exitCode))
                result.ExitCode = parsedExit
                result.QueuePath = JsonStr(r, "queuePath")
                result.MissingFile = JsonBool(r, "missingFile", parsedExit = 2)
                result.TicketCount = CInt(JsonNum(r, "ticketCount", 0))
                result.CurrentRelease = JsonStr(r, "currentRelease")
                result.UnlistedReadyCount = CInt(JsonNum(r, "unlistedReadyCount", 0))
                result.ErrorMessage = JsonStr(r, "error")

                AppendValidationItems(r, "problems", "drift", result.Problems)
                AppendValidationItems(r, "syntaxWarnings", "syntax", result.SyntaxWarnings)
                AppendValidationItems(r, "orderWarnings", "order", result.OrderWarnings)
            End Using
        Catch ex As Exception
            result.Ok = False
            result.Status = If(exitCode = 2, "missing", "error")
            result.MissingFile = (exitCode = 2)
            result.ErrorMessage = If(Not String.IsNullOrWhiteSpace(errorOutput), errorOutput.Trim(), $"Could not parse validation output: {ex.Message}")
        End Try
        Return result
    End Function

    Private Shared Sub AppendValidationItems(root As JsonElement, propertyName As String, category As String, target As List(Of QueueValidationProblem))
        Dim arr As JsonElement
        If root.ValueKind <> JsonValueKind.Object OrElse Not root.TryGetProperty(propertyName, arr) OrElse arr.ValueKind <> JsonValueKind.Array Then Return
        For Each item In arr.EnumerateArray()
            If item.ValueKind <> JsonValueKind.Object Then Continue For
            Dim msg = JsonStr(item, "message")
            If String.IsNullOrWhiteSpace(msg) Then Continue For
            target.Add(New QueueValidationProblem With {
                .Kind = JsonStr(item, "kind"),
                .Category = category,
                .Line = CInt(JsonNum(item, "line", 0)),
                .TicketId = JsonStr(item, "id"),
                .Message = msg
            })
        Next
    End Sub

    Public Shared Function BuildValidationBannerSummary(
        snap As ProjectWorkspaceSnapshot,
        validation As QueueValidationResult) As (Visible As Boolean, IsMissing As Boolean, Headline As String, Details As String, SuggestedRelease As Integer, Signature As String)

        Dim repoKey = If(snap IsNot Nothing, snap.RepoKey, "")
        Dim queuePath = If(snap IsNot Nothing, snap.QueueFilePath, "")
        Dim suggestedRel = 1
        If snap IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(snap.CurrentRelease) Then
            Dim parsedRel As Integer
            If Integer.TryParse(snap.CurrentRelease.Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, parsedRel) AndAlso parsedRel >= 1 Then
                suggestedRel = parsedRel
            End If
        End If
        If validation IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(validation.CurrentRelease) Then
            Dim parsedValRel As Integer
            If Integer.TryParse(validation.CurrentRelease.Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, parsedValRel) AndAlso parsedValRel >= 1 Then
                suggestedRel = parsedValRel
            End If
        End If

        Dim isMissing = (snap IsNot Nothing AndAlso Not snap.QueueFileExists) OrElse (validation IsNot Nothing AndAlso validation.MissingFile)
        If isMissing Then
            Dim headline = $"No ticket queue file found for '{repoKey}'."
            Dim pathText = If(Not String.IsNullOrWhiteSpace(queuePath), queuePath, "PLAN/RELEASE_QUEUE.md")
            Dim details = $"Missing file: {pathText}{Environment.NewLine}Use Seed Queue.. to create and populate the queue from the project's ledger, or Open Raw File to inspect the folder."
            Dim sig = "missing|" & pathText
            Return (True, True, headline, details, suggestedRel, sig)
        End If

        Dim issueLines As New List(Of String)()
        Dim driftCount = 0
        Dim syntaxCount = 0
        Dim orderCount = 0

        If validation IsNot Nothing Then
            For Each p In validation.Problems
                driftCount += 1
                issueLines.Add(p.Message)
            Next
            For Each s In validation.SyntaxWarnings
                syntaxCount += 1
                issueLines.Add(s.Message)
            Next
            For Each o In validation.OrderWarnings
                orderCount += 1
                issueLines.Add(o.Message)
            Next
            If issueLines.Count = 0 AndAlso Not String.IsNullOrWhiteSpace(validation.ErrorMessage) Then
                issueLines.Add(validation.ErrorMessage)
            End If
        ElseIf snap IsNot Nothing AndAlso snap.Warnings IsNot Nothing Then
            For Each w In snap.Warnings
                If w Is Nothing OrElse String.Equals(w.Kind, "missingFile", StringComparison.OrdinalIgnoreCase) Then Continue For
                If String.Equals(w.Kind, "statusDrift", StringComparison.OrdinalIgnoreCase) OrElse
                   String.Equals(w.Kind, "notInCatalog", StringComparison.OrdinalIgnoreCase) OrElse
                   String.Equals(w.Kind, "duplicateTicket", StringComparison.OrdinalIgnoreCase) Then
                    driftCount += 1
                Else
                    syntaxCount += 1
                End If
                issueLines.Add(w.Message)
            Next
        End If

        If issueLines.Count = 0 Then
            Return (False, False, "", "", suggestedRel, "")
        End If

        Dim parts As New List(Of String)()
        If driftCount > 0 Then parts.Add(If(driftCount = 1, "1 drift item", $"{driftCount.ToString(CultureInfo.InvariantCulture)} drift items"))
        If syntaxCount > 0 Then parts.Add(If(syntaxCount = 1, "1 syntax warning", $"{syntaxCount.ToString(CultureInfo.InvariantCulture)} syntax warnings"))
        If orderCount > 0 Then parts.Add(If(orderCount = 1, "1 order warning", $"{orderCount.ToString(CultureInfo.InvariantCulture)} order warnings"))
        If parts.Count = 0 Then parts.Add(If(issueLines.Count = 1, "1 warning", $"{issueLines.Count.ToString(CultureInfo.InvariantCulture)} warnings"))

        Dim nextAction = If(driftCount > 0, "Choose Reconcile Queue to sync with the ledger, or Open Raw File to edit manually.", "Choose Open Raw File to review the lines, or Reconcile Queue to refresh status entries.")
        Dim headText = $"Queue check found {String.Join(", ", parts)}. {nextAction}"

        If validation IsNot Nothing AndAlso validation.UnlistedReadyCount > 0 Then
            issueLines.Add($"Note: {validation.UnlistedReadyCount.ToString(CultureInfo.InvariantCulture)} ready ledger row(s) are unlisted (use Seed Queue.. if they have not shipped yet).")
        End If

        Dim detailsText = String.Join(Environment.NewLine, issueLines)
        Dim signature = "issues|" & String.Join("|", issueLines)
        Return (True, False, headText, detailsText, suggestedRel, signature)
    End Function

    Public Shared Function BuildInitialReleaseQueueSkeleton(releaseNumber As Integer) As String
        Dim rel = Math.Max(1, releaseNumber).ToString(CultureInfo.InvariantCulture)
        Dim sb As New StringBuilder()
        sb.AppendLine("# Release Queue")
        sb.Append("current-next-release: ").AppendLine(rel)
        sb.AppendLine()
        sb.AppendLine("A bare number opens a package, -- is work not yet scheduled, a row is the ticket (id and slug), the time")
        sb.AppendLine("it last changed and its status. The plan tool adds a row for every new ticket, at the end, and keeps the")
        sb.AppendLine("status and the time current; it never reorders. Once the project is registered with the portfolio queue")
        sb.AppendLine("(pq), the order of work is the line order of its rows in PORTFOLIO_QUEUE.md: move lines there, and the")
        sb.AppendLine("line order here decides only among tickets that file does not name. Until then the runner takes the rows")
        sb.AppendLine("of a package in line order, and putting the work in the order you want is moving lines here.")
        sb.AppendLine()
        sb.AppendLine("ticket                                                         changed         status")
        sb.AppendLine(rel)
        sb.AppendLine()
        Return sb.ToString()
    End Function

    ' ---- drawer models & pure helpers (CANONR-0979) ----

    Private Shared ReadOnly DestructiveScriptPattern As New Regex("(?i)(?:^|[\s\\/\-_.:])(?:deploy|release|publish|upload|submit|ship|push|delete|destroy|wipe|reset|purge|uninstall|format)(?:$|[\s\\/\-_.:])", RegexOptions.CultureInvariant)

    Public Shared Function IsDestructiveScriptCommand(name As String, commandLine As String) As Boolean
        Dim combined = If(name, "") & " " & If(commandLine, "")
        If String.IsNullOrWhiteSpace(combined) Then Return False
        Return DestructiveScriptPattern.IsMatch(combined)
    End Function

    Public Shared Function GetDestructiveScriptReason(name As String, commandLine As String) As String
        Dim combined = If(name, "") & " " & If(commandLine, "")
        If String.IsNullOrWhiteSpace(combined) Then Return ""
        Dim m = DestructiveScriptPattern.Match(combined)
        If Not m.Success Then Return ""
        Dim keyword = m.Value.Trim(" "c, ControlChars.Tab, "\"c, "/"c, "-"c, "_"c, "."c, ":"c).ToLowerInvariant()
        Return $"Command contains potentially destructive/release action '{keyword}'."
    End Function

    Public Shared Function DiscoverProjectScripts(
        repoKey As String,
        repoPath As String,
        Optional customPresetsProvider As Func(Of String, String, IEnumerable(Of ProjectScriptEntry)) = Nothing) As List(Of ProjectScriptEntry)

        Dim results As New List(Of ProjectScriptEntry)()
        If String.IsNullOrWhiteSpace(repoPath) OrElse Not Directory.Exists(repoPath) Then Return results

        Dim fullRoot As String
        Try
            fullRoot = Path.GetFullPath(repoPath)
        Catch
            Return results
        End Try

        Dim seenCmds As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim addUnique As Action(Of ProjectScriptEntry) = Sub(item As ProjectScriptEntry)
                                                             If item Is Nothing OrElse String.IsNullOrWhiteSpace(item.CommandLine) Then Return
                                                             Dim normKey = item.CommandLine.Trim()
                                                             If Not seenCmds.Add(normKey) Then Return
                                                             results.Add(item)
                                                         End Sub

        ' 1. Custom presets hook (CANONR-0932).
        Dim provider = If(customPresetsProvider, ProjectWorkspaceHooks.CustomScriptPresetsProvider)
        If provider IsNot Nothing Then
            Try
                Dim customItems = provider(If(repoKey, "").Trim(), fullRoot)
                If customItems IsNot Nothing Then
                    For Each rawItem In customItems
                        If rawItem Is Nothing OrElse String.IsNullOrWhiteSpace(rawItem.CommandLine) Then Continue For
                        Dim autoDestructive = IsDestructiveScriptCommand(rawItem.Name, rawItem.CommandLine)
                        Dim isDestr = rawItem.IsDestructive OrElse autoDestructive
                        Dim reason = If(Not String.IsNullOrWhiteSpace(rawItem.DestructiveReason), rawItem.DestructiveReason.Trim(), If(isDestr, GetDestructiveScriptReason(rawItem.Name, rawItem.CommandLine), ""))
                        addUnique(New ProjectScriptEntry With {
                            .Id = If(rawItem.Id, "").Trim(),
                            .Name = If(Not String.IsNullOrWhiteSpace(rawItem.Name), rawItem.Name.Trim(), rawItem.CommandLine.Trim()),
                            .CommandLine = rawItem.CommandLine.Trim(),
                            .WorkingDirectory = If(Not String.IsNullOrWhiteSpace(rawItem.WorkingDirectory), rawItem.WorkingDirectory.Trim(), fullRoot),
                            .SourceKind = If(Not String.IsNullOrWhiteSpace(rawItem.SourceKind), rawItem.SourceKind.Trim(), "custom"),
                            .ScriptFilePath = If(rawItem.ScriptFilePath, "").Trim(),
                            .IsDestructive = isDestr,
                            .DestructiveReason = reason,
                            .IsCustomPreset = True
                        })
                    Next
                End If
            Catch
            End Try
        End If

        ' 2. .sza-profile.json commands.* entries.
        Dim profilePath = Path.Combine(fullRoot, ".sza-profile.json")
        If File.Exists(profilePath) Then
            Try
                Dim rawProfile = PortfolioState.ReadAllTextShared(profilePath)
                Using doc = JsonDocument.Parse(rawProfile)
                    Dim cmdsEl As JsonElement
                    If doc.RootElement.ValueKind = JsonValueKind.Object AndAlso
                       doc.RootElement.TryGetProperty("commands", cmdsEl) AndAlso
                       cmdsEl.ValueKind = JsonValueKind.Object Then
                        For Each prop In cmdsEl.EnumerateObject()
                            Dim key = If(prop.Name, "").Trim()
                            If key.Length = 0 OrElse key.StartsWith("$", StringComparison.Ordinal) Then Continue For
                            If key.EndsWith("SkipReason", StringComparison.OrdinalIgnoreCase) Then Continue For
                            If prop.Value.ValueKind <> JsonValueKind.String Then Continue For
                            Dim cmdText = If(prop.Value.GetString(), "").Trim()
                            If cmdText.Length = 0 Then Continue For
                            Dim dispName = "commands." & key
                            Dim isDestr = IsDestructiveScriptCommand(dispName, cmdText)
                            addUnique(New ProjectScriptEntry With {
                                .Id = "profile:" & key,
                                .Name = dispName,
                                .CommandLine = cmdText,
                                .WorkingDirectory = fullRoot,
                                .SourceKind = "profile",
                                .ScriptFilePath = "",
                                .IsDestructive = isDestr,
                                .DestructiveReason = If(isDestr, GetDestructiveScriptReason(dispName, cmdText), ""),
                                .IsCustomPreset = False
                            })
                        Next
                    End If
                End Using
            Catch
            End Try
        End If

        ' 3. Auto-discovered root build*.ps1 / run*.ps1 and tools/check-*.ps1 via FileDoCli batch listing.
        Dim toolsDir = Path.Combine(fullRoot, "tools")
        Dim requests As New List(Of KeyValuePair(Of String, String)) From {
            New KeyValuePair(Of String, String)(fullRoot, "build*.ps1"),
            New KeyValuePair(Of String, String)(fullRoot, "run*.ps1")
        }
        If Directory.Exists(toolsDir) Then
            requests.Add(New KeyValuePair(Of String, String)(toolsDir, "check-*.ps1"))
        End If

        Dim listings = FileDoCli.ListChildFilesBatch(requests)
        Dim rootScripts As New List(Of String)()
        For Each pat In {"build*.ps1", "run*.ps1"}
            Dim files As String() = Nothing
            If listings.TryGetValue(FileDoCli.BatchKey(fullRoot, pat), files) AndAlso files IsNot Nothing Then
                rootScripts.AddRange(files)
            End If
        Next

        For Each scriptPath In rootScripts.Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(Function(p) p, StringComparer.OrdinalIgnoreCase)
            If String.IsNullOrWhiteSpace(scriptPath) OrElse Not scriptPath.EndsWith(".ps1", StringComparison.OrdinalIgnoreCase) Then Continue For
            Dim relPath = Path.GetRelativePath(fullRoot, scriptPath).Replace("\"c, "/"c)
            Dim cmdText = $"pwsh -NoProfile -File ""{relPath}"""
            Dim isDestr = IsDestructiveScriptCommand(relPath, cmdText)
            addUnique(New ProjectScriptEntry With {
                .Id = "script:" & relPath,
                .Name = relPath,
                .CommandLine = cmdText,
                .WorkingDirectory = fullRoot,
                .SourceKind = "root-script",
                .ScriptFilePath = scriptPath,
                .IsDestructive = isDestr,
                .DestructiveReason = If(isDestr, GetDestructiveScriptReason(relPath, cmdText), ""),
                .IsCustomPreset = False
            })
        Next

        If Directory.Exists(toolsDir) Then
            Dim checkFiles As String() = Nothing
            If listings.TryGetValue(FileDoCli.BatchKey(toolsDir, "check-*.ps1"), checkFiles) AndAlso checkFiles IsNot Nothing Then
                For Each scriptPath In checkFiles.Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(Function(p) p, StringComparer.OrdinalIgnoreCase)
                    If String.IsNullOrWhiteSpace(scriptPath) OrElse Not scriptPath.EndsWith(".ps1", StringComparison.OrdinalIgnoreCase) Then Continue For
                    Dim relPath = Path.GetRelativePath(fullRoot, scriptPath).Replace("\"c, "/"c)
                    Dim cmdText = $"pwsh -NoProfile -File ""{relPath}"""
                    Dim isDestr = IsDestructiveScriptCommand(relPath, cmdText)
                    addUnique(New ProjectScriptEntry With {
                        .Id = "script:" & relPath,
                        .Name = relPath,
                        .CommandLine = cmdText,
                        .WorkingDirectory = fullRoot,
                        .SourceKind = "tools-check",
                        .ScriptFilePath = scriptPath,
                        .IsDestructive = isDestr,
                        .DestructiveReason = If(isDestr, GetDestructiveScriptReason(relPath, cmdText), ""),
                        .IsCustomPreset = False
                    })
                Next
            End If
        End If

        Return results
    End Function

    Public Shared Function BuildScriptRunnerEncodedCommand(entry As ProjectScriptEntry) As String
        If entry Is Nothing Then Return ""
        Dim sb As New StringBuilder()
        sb.Append("[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); if (Get-Variable -Name PSStyle -ErrorAction Ignore) { $PSStyle.OutputRendering = 'PlainText' }; ")
        If Not String.IsNullOrWhiteSpace(entry.ScriptFilePath) AndAlso entry.ScriptFilePath.EndsWith(".ps1", StringComparison.OrdinalIgnoreCase) Then
            sb.Append("& '").Append(entry.ScriptFilePath.Replace("'", "''")).Append("'"c)
        Else
            sb.Append(If(entry.CommandLine, "").Trim())
        End If
        sb.Append("; if ($null -ne $LASTEXITCODE) { exit $LASTEXITCODE } elseif ($?) { exit 0 } else { exit 1 }")
        Return Convert.ToBase64String(Encoding.Unicode.GetBytes(sb.ToString()))
    End Function

    Public Shared Function ParseGitStatusPorcelain(stdout As String, exitCode As Integer, Optional stderr As String = "") As ProjectGitChangesSnapshot
        Dim snap As New ProjectGitChangesSnapshot With {
            .CheckedAt = DateTimeOffset.Now
        }

        If exitCode <> 0 Then
            Dim errText = If(Not String.IsNullOrWhiteSpace(stderr), stderr.Trim(), If(stdout, "").Trim())
            If errText.IndexOf("not a git repository", StringComparison.OrdinalIgnoreCase) >= 0 OrElse
               If(stdout, "").IndexOf("not a git repository", StringComparison.OrdinalIgnoreCase) >= 0 Then
                snap.IsGitRepo = False
                snap.HasError = False
                snap.ErrorMessage = ""
                Return snap
            End If
            snap.IsGitRepo = True
            snap.HasError = True
            snap.ErrorMessage = If(errText.Length > 0, errText, $"git status exited with code {exitCode.ToString(CultureInfo.InvariantCulture)}.")
            Return snap
        End If

        If String.IsNullOrEmpty(stdout) Then Return snap

        Dim lines = stdout.Split({vbCrLf, vbLf}, StringSplitOptions.None)
        For Each line In lines
            If line Is Nothing OrElse line.Length < 3 Then Continue For
            Dim code = line.Substring(0, 2)
            Dim relPath = line.Substring(3).Trim()
            If relPath.Length = 0 Then Continue For
            snap.Entries.Add(New ProjectGitChangeEntry With {
                .Code = code,
                .RelativePath = relPath,
                .StatusLabel = MapGitPorcelainCode(code)
            })
        Next
        Return snap
    End Function

    Private Shared Function MapGitPorcelainCode(code As String) As String
        Dim c = If(code, "")
        If c = "??" Then Return "Untracked"
        If c.Contains("U"c) Then Return "Conflict"
        If c.Contains("R"c) Then Return "Renamed"
        If c.Contains("D"c) Then Return "Deleted"
        If c.Contains("A"c) Then Return "Added"
        If c.Contains("M"c) Then Return "Modified"
        Dim trimmed = c.Trim()
        Return If(trimmed.Length > 0, trimmed, "Changed")
    End Function

    Public Shared Function BuildProjectDrawerSessions(
        repoKey As String,
        workers As IEnumerable(Of WorkerInfo),
        sessions As IEnumerable(Of SessionRecord),
        Optional nowUtc As DateTime? = Nothing) As List(Of ProjectDrawerSessionEntry)

        Dim list As New List(Of ProjectDrawerSessionEntry)()
        Dim cleanRepo = If(repoKey, "").Trim()
        If cleanRepo.Length = 0 Then Return list

        If workers IsNot Nothing Then
            Dim matchingWorkers = workers _
                .Where(Function(w) w IsNot Nothing AndAlso String.Equals(If(w.Repository, "").Trim(), cleanRepo, StringComparison.OrdinalIgnoreCase)) _
                .OrderByDescending(Function(w) w.Alive) _
                .ThenBy(Function(w) w.Slot)
            For Each w In matchingWorkers
                list.Add(New ProjectDrawerSessionEntry With {
                    .Kind = "Worker",
                    .DisplaySlotOrId = $"Worker #{w.Slot.ToString(CultureInfo.InvariantCulture)}",
                    .TicketId = If(Not String.IsNullOrWhiteSpace(w.Ticket), w.Ticket.Trim(), "-"),
                    .AgentModel = FormatAgentModelPair(w.Agent, w.Model),
                    .ElapsedText = If(Not String.IsNullOrWhiteSpace(w.Elapsed), w.Elapsed.Trim(), "-"),
                    .LastSeenOrStateText = If(Not String.IsNullOrWhiteSpace(w.LastSeenText), w.LastSeenText.Trim(), If(w.Alive, "active", "dead")),
                    .IsAliveOrActive = w.Alive,
                    .Worker = w
                })
            Next
        End If

        If sessions IsNot Nothing Then
            Dim seenIds As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
            Dim matchingSessions = sessions _
                .Where(Function(s) s IsNot Nothing AndAlso s.IsActive AndAlso String.Equals(If(s.RepoKey, "").Trim(), cleanRepo, StringComparison.OrdinalIgnoreCase)) _
                .OrderByDescending(Function(s) If(s.StartedAtUtc, ""), StringComparer.OrdinalIgnoreCase)
            For Each s In matchingSessions
                If String.IsNullOrWhiteSpace(s.SessionId) OrElse Not seenIds.Add(s.SessionId.Trim()) Then Continue For
                Dim detail = If(Not String.IsNullOrWhiteSpace(s.StatusDetail), $"{s.State} - {s.StatusDetail.Trim()}", s.State.ToString())
                list.Add(New ProjectDrawerSessionEntry With {
                    .Kind = "Session",
                    .DisplaySlotOrId = s.SessionId.Trim(),
                    .TicketId = If(Not String.IsNullOrWhiteSpace(s.TicketId), s.TicketId.Trim(), "(project)"),
                    .AgentModel = FormatAgentModelPair(s.Runtime.ToString(), s.Model),
                    .ElapsedText = SessionRegistry.FormatElapsed(s.GetElapsed(nowUtc)),
                    .LastSeenOrStateText = detail,
                    .IsAliveOrActive = s.IsActive,
                    .Session = s
                })
            Next
        End If

        Return list
    End Function

    Private Shared Function FormatAgentModelPair(agent As String, model As String) As String
        Dim a = If(agent, "").Trim()
        Dim m = If(model, "").Trim()
        If a.Length > 0 AndAlso m.Length > 0 Then Return $"{a} / {m}"
        If a.Length > 0 Then Return a
        If m.Length > 0 Then Return m
        Return "-"
    End Function

    Private Shared Function HumanizeSlug(slug As String) As String
        If String.IsNullOrWhiteSpace(slug) Then Return ""
        Return slug.Replace("-"c, " ").Replace("_"c, " ").Trim()
    End Function

    ' ---- JSON helpers ----

    Private Shared Function JsonStr(e As JsonElement, name As String) As String
        Dim v As JsonElement
        If e.ValueKind <> JsonValueKind.Object OrElse Not e.TryGetProperty(name, v) Then Return ""
        Select Case v.ValueKind
            Case JsonValueKind.String : Return If(v.GetString(), "")
            Case JsonValueKind.Null, JsonValueKind.Undefined : Return ""
            Case Else : Return v.GetRawText()
        End Select
    End Function

    Private Shared Function JsonBool(e As JsonElement, name As String, def As Boolean) As Boolean
        Dim v As JsonElement
        If e.ValueKind <> JsonValueKind.Object OrElse Not e.TryGetProperty(name, v) Then Return def
        If v.ValueKind = JsonValueKind.True Then Return True
        If v.ValueKind = JsonValueKind.False Then Return False
        Return def
    End Function

    Private Shared Function JsonNum(e As JsonElement, name As String, def As Double) As Double
        Dim v As JsonElement
        If e.ValueKind <> JsonValueKind.Object OrElse Not e.TryGetProperty(name, v) Then Return def
        Dim d As Double
        If v.ValueKind = JsonValueKind.Number AndAlso v.TryGetDouble(d) Then Return d
        Return def
    End Function
End Class

''' <summary>
''' Event payload raised by ProjectQueueWatcher after debounced external edits.
''' </summary>
Public Class ProjectQueueChangedEventArgs
    Inherits EventArgs

    Public Property RepoKey As String = ""
    Public Property SpecsChanged As Boolean = False
    Public Property PortfolioChanged As Boolean = False
    Public Property ChangedPaths As IReadOnlyList(Of String) = Array.Empty(Of String)()
    Public Property TimestampUtc As DateTimeOffset = DateTimeOffset.UtcNow
End Class

''' <summary>
''' Debounced, non-locking FileSystemWatcher for one project's specs directory and relevant
''' portfolio state files so external manual edits raise notifications within 1 second.
''' </summary>
Public NotInheritable Class ProjectQueueWatcher
    Implements IDisposable

    Public Const DefaultDebounceMs As Integer = 250
    Public Const MaxDebounceDelayMs As Integer = 600
    Public Const MinDebounceMs As Integer = 50
    Public Const WatcherBufferBytes As Integer = 32768

    Private ReadOnly _repoKey As String
    Private ReadOnly _specsDir As String
    Private ReadOnly _queueFileName As String
    Private ReadOnly _queueFilePath As String
    Private ReadOnly _journalPath As String
    Private ReadOnly _releasesDir As String
    Private ReadOnly _portfolioRoot As String
    Private ReadOnly _portfolioQueuePath As String
    Private ReadOnly _debounceMs As Integer
    Private ReadOnly _maxDebounceDelayMs As Integer

    Private ReadOnly _lifecycleLock As New Object()
    Private ReadOnly _pendingLock As New Object()
    Private ReadOnly _watchers As New List(Of FileSystemWatcher)()
    Private ReadOnly _pendingPaths As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

    Private _timer As System.Threading.Timer = Nothing
    Private _pendingSpecs As Boolean = False
    Private _pendingPortfolio As Boolean = False
    Private _firstPendingTicks As Long = 0L
    Private _running As Boolean = False
    Private _disposed As Boolean = False

    Public Property MarshalTarget As ISynchronizeInvoke = Nothing

    Public Event Changed As EventHandler(Of ProjectQueueChangedEventArgs)
    Public Event WatcherError As EventHandler(Of ErrorEventArgs)

    Public Sub New(
        repo As RepoInfo,
        Optional debounceMs As Integer = DefaultDebounceMs,
        Optional maxDebounceDelayMs As Integer = MaxDebounceDelayMs)

        If repo Is Nothing Then Throw New ArgumentNullException(NameOf(repo))
        _repoKey = If(repo.Key, "")
        Dim paths = PortfolioState.GetProjectProfilePaths(repo.Path)
        _specsDir = paths.SpecsDir
        _queueFilePath = paths.ReleaseQueue
        _queueFileName = If(String.IsNullOrWhiteSpace(paths.ReleaseQueue), "RELEASE_QUEUE.md", Path.GetFileName(paths.ReleaseQueue))
        _journalPath = paths.Journal
        _releasesDir = paths.ReleasesDir
        _portfolioRoot = PortfolioState.PortfolioRoot
        _portfolioQueuePath = PortfolioState.GetPortfolioQueuePath()
        _debounceMs = Math.Max(MinDebounceMs, Math.Min(MaxDebounceDelayMs, debounceMs))
        _maxDebounceDelayMs = Math.Max(_debounceMs, Math.Min(MaxDebounceDelayMs, maxDebounceDelayMs))
    End Sub

    Public ReadOnly Property RepoKey As String
        Get
            Return _repoKey
        End Get
    End Property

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

    Public ReadOnly Property ActiveWatcherCount As Integer
        Get
            SyncLock _lifecycleLock
                Return _watchers.Count
            End SyncLock
        End Get
    End Property

    Public Sub Start()
        SyncLock _lifecycleLock
            If _disposed Then Throw New ObjectDisposedException(NameOf(ProjectQueueWatcher))
            If _running Then Return
            _running = True
            If _timer Is Nothing Then
                _timer = New System.Threading.Timer(AddressOf OnDebounceElapsed, Nothing, Timeout.Infinite, Timeout.Infinite)
            End If
        End SyncLock

        Dim dirs As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        AddWatchDir(dirs, _specsDir)
        If Not String.IsNullOrWhiteSpace(_queueFilePath) Then AddWatchDir(dirs, Path.GetDirectoryName(_queueFilePath))
        AddWatchDir(dirs, _releasesDir)
        AddWatchDir(dirs, _portfolioRoot)
        If Not String.IsNullOrWhiteSpace(_portfolioRoot) Then AddWatchDir(dirs, Path.Combine(_portfolioRoot, "run"))
        If Not String.IsNullOrWhiteSpace(_portfolioQueuePath) Then AddWatchDir(dirs, Path.GetDirectoryName(_portfolioQueuePath))

        For Each dirPath In dirs
            CreateWatcher(dirPath)
        Next
    End Sub

    Public Sub StopWatching()
        Dim toDispose As List(Of FileSystemWatcher)
        Dim timerToDispose As System.Threading.Timer
        SyncLock _lifecycleLock
            _running = False
            toDispose = New List(Of FileSystemWatcher)(_watchers)
            _watchers.Clear()
            timerToDispose = _timer
            _timer = Nothing
        End SyncLock

        If timerToDispose IsNot Nothing Then
            Try
                timerToDispose.Change(Timeout.Infinite, Timeout.Infinite)
            Catch
            End Try
            timerToDispose.Dispose()
        End If

        For Each w In toDispose
            DisposeOneWatcher(w)
        Next

        SyncLock _pendingLock
            _pendingSpecs = False
            _pendingPortfolio = False
            _pendingPaths.Clear()
            _firstPendingTicks = 0L
        End SyncLock
    End Sub

    Public Sub Dispose() Implements IDisposable.Dispose
        SyncLock _lifecycleLock
            If _disposed Then Return
            _disposed = True
        End SyncLock
        StopWatching()
    End Sub

    Private Shared Sub AddWatchDir(dirs As HashSet(Of String), dirPath As String)
        If String.IsNullOrWhiteSpace(dirPath) Then Return
        Try
            Dim fullDir = Path.GetFullPath(dirPath)
            If Directory.Exists(fullDir) Then dirs.Add(fullDir)
        Catch
        End Try
    End Sub

    Private Sub CreateWatcher(dirPath As String)
        Dim watcher As FileSystemWatcher = Nothing
        Try
            watcher = New FileSystemWatcher(dirPath) With {
                .Filter = "*",
                .IncludeSubdirectories = False,
                .InternalBufferSize = WatcherBufferBytes,
                .NotifyFilter = NotifyFilters.FileName Or NotifyFilters.LastWrite Or NotifyFilters.Size Or NotifyFilters.CreationTime
            }
            AddHandler watcher.Changed, AddressOf OnFileEvent
            AddHandler watcher.Created, AddressOf OnFileEvent
            AddHandler watcher.Deleted, AddressOf OnFileEvent
            AddHandler watcher.Renamed, AddressOf OnFileRenamed
            AddHandler watcher.Error, AddressOf OnWatcherErrorInternal
            watcher.EnableRaisingEvents = True

            Dim keep = False
            SyncLock _lifecycleLock
                If _running AndAlso Not _disposed Then
                    _watchers.Add(watcher)
                    keep = True
                End If
            End SyncLock
            If Not keep Then DisposeOneWatcher(watcher)
        Catch ex As Exception
            If watcher IsNot Nothing Then DisposeOneWatcher(watcher)
            RaiseWatcherError(New ErrorEventArgs(ex))
        End Try
    End Sub

    Private Sub OnFileEvent(sender As Object, e As FileSystemEventArgs)
        If e Is Nothing Then Return
        HandlePath(e.FullPath)
    End Sub

    Private Sub OnFileRenamed(sender As Object, e As RenamedEventArgs)
        If e Is Nothing Then Return
        HandlePath(e.FullPath)
        If Not String.IsNullOrWhiteSpace(e.OldFullPath) Then
            HandlePath(e.OldFullPath)
        End If
    End Sub

    Private Sub OnWatcherErrorInternal(sender As Object, e As ErrorEventArgs)
        If e IsNot Nothing Then RaiseWatcherError(e)
        EnqueueChange(True, True, "")
    End Sub

    Private Sub HandlePath(fullPath As String)
        If String.IsNullOrWhiteSpace(fullPath) Then Return
        Dim isSpecs = False
        Dim isPortfolio = False

        Dim fileName = Path.GetFileName(fullPath)
        Dim parentDir = Path.GetDirectoryName(fullPath)

        If PathsEqual(fullPath, _queueFilePath) OrElse
           PathsEqual(fullPath, _journalPath) Then
            isSpecs = True
        ElseIf PathsEqual(parentDir, _specsDir) Then
            If String.Equals(fileName, _queueFileName, StringComparison.OrdinalIgnoreCase) OrElse
               String.Equals(fileName, "spec-catalog.jsonl", StringComparison.OrdinalIgnoreCase) OrElse
               String.Equals(fileName, "release-prep.json", StringComparison.OrdinalIgnoreCase) OrElse
               fileName.EndsWith(".md", StringComparison.OrdinalIgnoreCase) Then
                isSpecs = True
            End If
        ElseIf PathsEqual(parentDir, _releasesDir) Then
            If String.Equals(fileName, "builds.json", StringComparison.OrdinalIgnoreCase) OrElse
               String.Equals(fileName, "channels.json", StringComparison.OrdinalIgnoreCase) OrElse
               String.Equals(fileName, "history.jsonl", StringComparison.OrdinalIgnoreCase) Then
                isSpecs = True
            End If
        End If

        If PathsEqual(fullPath, _portfolioQueuePath) Then
            isPortfolio = True
        ElseIf PathsEqual(parentDir, _portfolioRoot) Then
            If String.Equals(fileName, "repos.json", StringComparison.OrdinalIgnoreCase) OrElse
               String.Equals(fileName, "nightly.json", StringComparison.OrdinalIgnoreCase) OrElse
               String.Equals(fileName, "STOP", StringComparison.OrdinalIgnoreCase) OrElse
               String.Equals(fileName, "PAUSE", StringComparison.OrdinalIgnoreCase) OrElse
               fileName.StartsWith("STOP-", StringComparison.OrdinalIgnoreCase) Then
                isPortfolio = True
            End If
        ElseIf Not String.IsNullOrWhiteSpace(_portfolioRoot) AndAlso PathsEqual(parentDir, Path.Combine(_portfolioRoot, "run")) Then
            If fileName.StartsWith("worker-", StringComparison.OrdinalIgnoreCase) AndAlso
               fileName.EndsWith(".json", StringComparison.OrdinalIgnoreCase) Then
                isPortfolio = True
            End If
        End If

        If isSpecs OrElse isPortfolio Then
            EnqueueChange(isSpecs, isPortfolio, fullPath)
        End If
    End Sub

    Private Sub EnqueueChange(isSpecs As Boolean, isPortfolio As Boolean, fullPath As String)
        Dim dueMs = -1
        SyncLock _pendingLock
            If _disposed Then Return
            If isSpecs Then _pendingSpecs = True
            If isPortfolio Then _pendingPortfolio = True
            If Not String.IsNullOrWhiteSpace(fullPath) Then _pendingPaths.Add(fullPath)

            Dim nowTicks = DateTime.UtcNow.Ticks
            If _firstPendingTicks = 0L Then
                _firstPendingTicks = nowTicks
                dueMs = _debounceMs
            Else
                Dim elapsedMs = CInt((nowTicks - _firstPendingTicks) \ TimeSpan.TicksPerMillisecond)
                Dim remaining = _maxDebounceDelayMs - elapsedMs
                dueMs = If(remaining <= 0, 0, Math.Min(_debounceMs, remaining))
            End If
        End SyncLock

        If dueMs >= 0 Then
            SyncLock _lifecycleLock
                If _running AndAlso Not _disposed AndAlso _timer IsNot Nothing Then
                    Try
                        _timer.Change(dueMs, Timeout.Infinite)
                    Catch
                    End Try
                End If
            End SyncLock
        End If
    End Sub

    Private Sub OnDebounceElapsed(state As Object)
        Dim specsChanged As Boolean
        Dim portfolioChanged As Boolean
        Dim paths As String()

        SyncLock _pendingLock
            If _disposed Then Return
            If Not _pendingSpecs AndAlso Not _pendingPortfolio Then
                _firstPendingTicks = 0L
                Return
            End If
            specsChanged = _pendingSpecs
            portfolioChanged = _pendingPortfolio
            paths = _pendingPaths.ToArray()
            _pendingSpecs = False
            _pendingPortfolio = False
            _pendingPaths.Clear()
            _firstPendingTicks = 0L
        End SyncLock

        Dim args As New ProjectQueueChangedEventArgs With {
            .RepoKey = _repoKey,
            .SpecsChanged = specsChanged,
            .PortfolioChanged = portfolioChanged,
            .ChangedPaths = paths,
            .TimestampUtc = DateTimeOffset.UtcNow
        }
        RaiseChanged(args)
    End Sub

    Private Sub RaiseChanged(args As ProjectQueueChangedEventArgs)
        Dim target = MarshalTarget
        If target IsNot Nothing AndAlso target.InvokeRequired Then
            Try
                target.BeginInvoke(New Action(Of ProjectQueueChangedEventArgs)(AddressOf InvokeChangedHandlers), New Object() {args})
                Return
            Catch
            End Try
        End If
        InvokeChangedHandlers(args)
    End Sub

    Private Sub InvokeChangedHandlers(args As ProjectQueueChangedEventArgs)
        RaiseEvent Changed(Me, args)
    End Sub

    Private Sub RaiseWatcherError(args As ErrorEventArgs)
        Dim target = MarshalTarget
        If target IsNot Nothing AndAlso target.InvokeRequired Then
            Try
                target.BeginInvoke(New Action(Of ErrorEventArgs)(AddressOf InvokeErrorHandlers), New Object() {args})
                Return
            Catch
            End Try
        End If
        InvokeErrorHandlers(args)
    End Sub

    Private Sub InvokeErrorHandlers(args As ErrorEventArgs)
        RaiseEvent WatcherError(Me, args)
    End Sub

    Private Sub DisposeOneWatcher(watcher As FileSystemWatcher)
        If watcher Is Nothing Then Return
        Try
            watcher.EnableRaisingEvents = False
        Catch
        End Try
        RemoveHandler watcher.Changed, AddressOf OnFileEvent
        RemoveHandler watcher.Created, AddressOf OnFileEvent
        RemoveHandler watcher.Deleted, AddressOf OnFileEvent
        RemoveHandler watcher.Renamed, AddressOf OnFileRenamed
        RemoveHandler watcher.Error, AddressOf OnWatcherErrorInternal
        Try
            watcher.Dispose()
        Catch
        End Try
    End Sub

    Private Shared Function PathsEqual(left As String, right As String) As Boolean
        If String.IsNullOrWhiteSpace(left) OrElse String.IsNullOrWhiteSpace(right) Then Return False
        Try
            Dim a = Path.GetFullPath(left).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
            Dim b = Path.GetFullPath(right).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
            Return String.Equals(a, b, StringComparison.OrdinalIgnoreCase)
        Catch
            Return False
        End Try
    End Function
End Class

''' <summary>
''' Runnable project script, profile command, or custom preset shown in the workspace drawer.
''' </summary>
Public Class ProjectScriptEntry
    Public Property Id As String = ""
    Public Property Name As String = ""
    Public Property CommandLine As String = ""
    Public Property WorkingDirectory As String = ""
    Public Property SourceKind As String = ""
    Public Property ScriptFilePath As String = ""
    Public Property IsDestructive As Boolean = False
    Public Property DestructiveReason As String = ""
    Public Property IsCustomPreset As Boolean = False

    Public Overrides Function ToString() As String
        Dim prefix = If(IsDestructive, "⚠ ", "")
        Dim kindLabel = If(String.IsNullOrWhiteSpace(SourceKind), "script", SourceKind.Trim())
        Dim dispName = If(Not String.IsNullOrWhiteSpace(Name), Name.Trim(), CommandLine)
        Return $"{prefix}[{kindLabel}] {dispName}"
    End Function
End Class

''' <summary>
''' Single row parsed from read-only git status --porcelain output.
''' </summary>
Public Class ProjectGitChangeEntry
    Public Property Code As String = ""
    Public Property RelativePath As String = ""
    Public Property StatusLabel As String = ""
End Class

''' <summary>
''' Snapshot of read-only modified git files for a project repository.
''' </summary>
Public Class ProjectGitChangesSnapshot
    Public Property IsGitRepo As Boolean = True
    Public Property HasError As Boolean = False
    Public Property ErrorMessage As String = ""
    Public Property Entries As New List(Of ProjectGitChangeEntry)()
    Public Property CheckedAt As DateTimeOffset = DateTimeOffset.Now

    Public ReadOnly Property ModifiedCount As Integer
        Get
            Return Entries.Count
        End Get
    End Property

    Public ReadOnly Property SummaryText As String
        Get
            If Not IsGitRepo Then Return "Not a git repo"
            If HasError Then Return If(Not String.IsNullOrWhiteSpace(ErrorMessage), ErrorMessage, "Could not check git status")
            If Entries.Count = 0 Then Return "0 modified files (clean)"
            If Entries.Count = 1 Then Return "1 modified file"
            Return $"{Entries.Count.ToString(CultureInfo.InvariantCulture)} modified files"
        End Get
    End Property
End Class

''' <summary>
''' Unified worker or selective session row shown in the workspace drawer Sessions tab.
''' </summary>
Public Class ProjectDrawerSessionEntry
    Public Property Kind As String = ""
    Public Property DisplaySlotOrId As String = ""
    Public Property TicketId As String = ""
    Public Property AgentModel As String = ""
    Public Property ElapsedText As String = ""
    Public Property LastSeenOrStateText As String = ""
    Public Property IsAliveOrActive As Boolean = False
    Public Property Worker As WorkerInfo = Nothing
    Public Property Session As SessionRecord = Nothing
End Class
