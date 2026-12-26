Option Explicit On
Option Strict On

Imports System.Linq

' The Releases tab (canon S0092, RELEASE-LEDGER 0.1): one row per registered project, read from 'pq releases -Json' -
' the last build, and per channel kind the live version and what is in flight. Read-only: the panel never records a
' build or a publication and never probes a channel; each project's ledger is written by releases/release-ledger.ps1.

Public Class ReleaseCell
    Public Property Text As String = ""
    Public Property Tip As String = ""
    ' 0 nothing recorded, 1 live, 2 pending or submitted, 3 withdrawn, 4 blocked or rejected.
    Public Property Severity As Integer = 0
End Class

Public Class ReleaseRepo
    Public Property Key As String = ""
    Public Property Path As String = ""
    Public Property Dir As String = ""
    Public Property HasLedger As Boolean
    Public Property ErrorText As String = ""
    Public Property LastBuild As String = ""
    Public Property LastBuildAt As String = ""
    Public Property BuildsTip As String = ""
    Public Property Unpublished As New List(Of String)()
    Public Property Warnings As New List(Of String)()
    Public Property Cells As New Dictionary(Of String, ReleaseCell)(StringComparer.Ordinal)
End Class

Public Class ReleasesSnapshot
    ' One grid column per probe kind of RELEASE-LEDGER rule 3; url, manual and any kind the panel does not know go to
    ' "Other", so a new channel shows up without a panel change.
    Public Shared ReadOnly Columns As (Column As String, Header As String, Kind As String)() = {
        ("colRelGithub", "GitHub", "github"),
        ("colRelWinget", "winget", "winget"),
        ("colRelStore", "MS Store", "msstore"),
        ("colRelPlay", "Play", "play"),
        ("colRelChrome", "Chrome", "chrome"),
        ("colRelEdge", "Edge", "edge"),
        ("colRelVscode", "VS Code", "vscode"),
        ("colRelOther", "Other", "other")
    }

    Public Property Ok As Boolean
    Public Property ErrorText As String = ""
    Public Property ReadAt As DateTime = DateTime.Now
    Public Property Repos As New List(Of ReleaseRepo)()

    Public Shared Function Failed(message As String) As ReleasesSnapshot
        Return New ReleasesSnapshot With {.Ok = False, .ErrorText = message}
    End Function

    Public Shared Function Parse(json As String) As ReleasesSnapshot
        Dim snap As New ReleasesSnapshot With {.Ok = True}
        Using doc = JsonDocument.Parse(json)
            Dim reposEl As JsonElement
            If Not doc.RootElement.TryGetProperty("repos", reposEl) OrElse reposEl.ValueKind <> JsonValueKind.Array Then
                Return Failed("pq releases -Json gave no 'repos'")
            End If
            For Each e In reposEl.EnumerateArray()
                Dim r As New ReleaseRepo With {
                    .Key = Text(e, "key"), .Path = Text(e, "path"), .Dir = Text(e, "dir"),
                    .HasLedger = Bool(e, "hasLedger"), .ErrorText = Text(e, "error")
                }
                Dim lb As JsonElement
                If e.TryGetProperty("lastBuild", lb) AndAlso lb.ValueKind = JsonValueKind.Object Then
                    r.LastBuild = $"{Text(lb, "version")} {Text(lb, "kind")}".Trim()
                    r.LastBuildAt = Day(Text(lb, "builtAt"))
                End If
                Dim tip As New StringBuilder()
                For Each b In Items(e, "builds")
                    If tip.Length > 0 Then tip.AppendLine()
                    tip.Append($"{Text(b, "package")}/{Text(b, "flavor")} {Text(b, "kind")} {Text(b, "version")}  {Text(b, "builtAt").Replace("T", " ")}")
                Next
                r.BuildsTip = tip.ToString()
                For Each u In Items(e, "unpublished")
                    r.Unpublished.Add($"{Text(u, "package")}/{Text(u, "flavor")} {Text(u, "version")} built {Day(Text(u, "builtAt"))}")
                Next
                For Each w In Items(e, "warnings")
                    If w.ValueKind = JsonValueKind.String Then r.Warnings.Add(w.GetString())
                Next
                ' Several channels of one kind (two Play tracks, two forum threads, two packages) share the cell.
                Dim byColumn = New Dictionary(Of String, List(Of JsonElement))(StringComparer.Ordinal)
                For Each c In Items(e, "channels")
                    Dim kind = Text(c, "kind")
                    Dim col = If(Columns.Any(Function(x) x.Kind = kind), kind, "other")
                    If Not byColumn.ContainsKey(col) Then byColumn(col) = New List(Of JsonElement)()
                    byColumn(col).Add(c)
                Next
                For Each kv In byColumn
                    Dim cell As New ReleaseCell()
                    Dim texts As New List(Of String)()
                    Dim tips As New List(Of String)()
                    For Each c In kv.Value
                        Dim label = If(kv.Value.Count > 1, Text(c, "key") & " ", "")
                        Dim live As JsonElement
                        Dim liveVer = ""
                        Dim liveAt = ""
                        If c.TryGetProperty("live", live) AndAlso live.ValueKind = JsonValueKind.Object Then
                            liveVer = Text(live, "version")
                            liveAt = Day(Text(live, "at"))
                        End If
                        Dim flight = Items(c, "inFlight").Select(Function(f) $"{Text(f, "version")} {Text(f, "state")}").ToList()
                        Dim piece = label & If(liveVer <> "", liveVer, "-")
                        If flight.Count > 0 Then piece &= " → " & String.Join(", ", flight)
                        texts.Add(piece)
                        Dim status = Text(c, "status")
                        tips.Add($"{Text(c, "key")} ({Text(c, "package")}): {status}" &
                                 If(liveVer <> "", $"; live {liveVer} since {liveAt}", "") &
                                 If(flight.Count > 0, "; in flight " & String.Join(", ", flight), ""))
                        cell.Severity = Math.Max(cell.Severity, SeverityOf(status))
                    Next
                    cell.Text = String.Join("; ", texts)
                    cell.Tip = String.Join(Environment.NewLine, tips)
                    r.Cells(kv.Key) = cell
                Next
                snap.Repos.Add(r)
            Next
        End Using
        Return snap
    End Function

    Private Shared Function SeverityOf(status As String) As Integer
        Select Case status
            Case "live" : Return 1
            Case "pending", "submitted" : Return 2
            Case "withdrawn" : Return 3
            Case "blocked", "rejected" : Return 4
            Case Else : Return 0
        End Select
    End Function

    Private Shared Function Items(e As JsonElement, name As String) As IEnumerable(Of JsonElement)
        Dim v As JsonElement
        If e.ValueKind = JsonValueKind.Object AndAlso e.TryGetProperty(name, v) AndAlso v.ValueKind = JsonValueKind.Array Then
            Return v.EnumerateArray().ToList()
        End If
        Return New List(Of JsonElement)()
    End Function

    Private Shared Function Day(iso As String) As String
        Return If(iso.Length >= 10, iso.Substring(0, 10), iso)
    End Function

    Private Shared Function Bool(e As JsonElement, name As String) As Boolean
        Dim v As JsonElement
        Return e.ValueKind = JsonValueKind.Object AndAlso e.TryGetProperty(name, v) AndAlso v.ValueKind = JsonValueKind.True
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

Partial Class MainForm
    Private _tabReleases As TabPage
    Private _pnlTabHeaderReleases As Panel
    Private _btnPopoutReleases As Button
    Private _dgvReleases As DataGridView
    Private _releases As ReleasesSnapshot = Nothing
    Private _isReleasesBusy As Boolean = False
    Private _lastReleasesStamp As String = ""

    ' Called from the constructor, after ConfigureGrids and before the theme is applied, so the grid is themed with the rest.
    Private Sub InitReleasesTab()
        _dgvReleases = New DataGridView With {
            .Name = "dgvReleases",
            .Dock = DockStyle.Fill,
            .AllowUserToAddRows = False,
            .AllowUserToDeleteRows = False,
            .ReadOnly = True,
            .SelectionMode = DataGridViewSelectionMode.FullRowSelect,
            .RowHeadersVisible = False
        }
        ThemeService.EnableDoubleBuffering(_dgvReleases)
        AddTextColumn(_dgvReleases, "colRelRepo", "Project", 115, "Registered project key")
        AddTextColumn(_dgvReleases, "colRelNum", "Release", 58, "Target release number currently in preparation")
        AddTextColumn(_dgvReleases, "colRelBuild", "Last build", 138, "Latest recorded build version and kind")
        AddTextColumn(_dgvReleases, "colRelBuilt", "Built", 84, "Date when the latest build was produced")
        For Each c In ReleasesSnapshot.Columns
            AddTextColumn(_dgvReleases, c.Column, c.Header, 100, $"Live and in-flight version on {c.Header}")
        Next
        _pnlTabHeaderReleases = New Panel With {
            .Name = "pnlTabHeaderReleases",
            .Dock = DockStyle.Top,
            .Height = 30,
            .Padding = New Padding(6, 2, 6, 2)
        }
        _btnPopoutReleases = New Button With {
            .Name = "btnPopoutReleases",
            .Text = "↗ New window",
            .Dock = DockStyle.Right,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(96, 24),
            .Padding = New Padding(6, 0, 6, 0),
            .AccessibleName = "Open Releases in new window",
            .AccessibleRole = AccessibleRole.PushButton
        }
        tipMain.SetToolTip(_btnPopoutReleases, "Opens Releases in a separate resizable window with live updates")
        AddHandler _btnPopoutReleases.Click, Sub() OpenDetachedPanel(DetachedPanelSurface.Releases)
        _pnlTabHeaderReleases.Controls.Add(_btnPopoutReleases)
        _tabReleases = New TabPage With {
            .Name = "tabReleases",
            .Text = "Releases",
            .ToolTipText = "the release ledger of every project (pq releases): last build, the live version per channel, what is in flight; double-click a row to open its RELEASES.md"
        }
        _tabReleases.Controls.Add(_dgvReleases)
        _tabReleases.Controls.Add(_pnlTabHeaderReleases)
        tabLeft.TabPages.Add(_tabReleases)
        AddHandler _dgvReleases.CellDoubleClick, AddressOf DgvReleases_CellDoubleClick
        AddHandler tabLeft.SelectedIndexChanged, Sub()
                                                     If tabLeft.SelectedTab Is _tabReleases Then RefreshReleasesAsync(force:=False)
                                                 End Sub
    End Sub

    ' Read on startup, when Refresh (F5) forces it, when the tab opens after a change, or on periodic ticks when a
    ' release ledger changed on disk; never twice at once.
    Private Async Sub RefreshReleasesAsync(Optional force As Boolean = False)
        If _isReleasesBusy OrElse _dgvReleases Is Nothing Then Return
        Dim currentStamp = PortfolioState.GetReleasesSourceStamp()
        If Not force AndAlso _releases IsNot Nothing AndAlso _releases.Ok AndAlso currentStamp = _lastReleasesStamp Then Return

        _isReleasesBusy = True
        Try
            Dim res = Await RunDaemonReadOrCliAsync("releases", {"-Json"}, {"releases", "-Json"})
            If IsDisposed Then Return
            Dim snap As ReleasesSnapshot
            If res.Success Then
                Try
                    snap = ReleasesSnapshot.Parse(res.Output)
                Catch ex As JsonException
                    snap = ReleasesSnapshot.Failed($"pq releases -Json gave unreadable JSON ({ex.Message})")
                End Try
            Else
                snap = ReleasesSnapshot.Failed($"pq releases -Json failed (exit {res.ExitCode}): {LastLines(res.Message, 2)}")
            End If
            If Not snap.Ok AndAlso (_releases Is Nothing OrElse _releases.Ok) Then LogConsole(snap.ErrorText)
            If snap.Ok Then _lastReleasesStamp = currentStamp
            _releases = snap
            FillReleasesGrid()
            RefreshAll()
        Finally
            _isReleasesBusy = False
        End Try
    End Sub

    Friend Shared Function ReleaseSeverityColor(severity As Integer, p As ThemePalette) As Color
        Return If(severity >= 3, p.StatusDanger, If(severity = 2, p.StatusWarning, If(severity = 1, p.StatusSuccess, p.TextMuted)))
    End Function

    Friend Shared Function BuildReleaseBuildTooltip(r As ReleaseRepo) As String
        Dim buildTip = If(r.BuildsTip <> "", r.BuildsTip, "no build recorded")
        If r.Unpublished.Count > 0 Then
            buildTip &= Environment.NewLine & "built, not published:" & Environment.NewLine & String.Join(Environment.NewLine, r.Unpublished)
        End If
        If r.Warnings.Count > 0 Then buildTip &= Environment.NewLine & "warnings:" & Environment.NewLine & String.Join(Environment.NewLine, r.Warnings)
        Return buildTip
    End Function

    Private Function BuildReleaseLookup() As Dictionary(Of String, ReleaseRepo)
        If _releases Is Nothing OrElse Not _releases.Ok Then Return Nothing
        Dim map As New Dictionary(Of String, ReleaseRepo)(StringComparer.Ordinal)
        For Each r In _releases.Repos
            If r.Key <> "" AndAlso Not map.ContainsKey(r.Key) Then map(r.Key) = r
        Next
        Return map
    End Function

    ' Last build and GitHub publication cells on the Projects tab, sharing the snapshot and color semantics of Releases.
    Private Sub FillRepoReleaseCells(row As DataGridViewRow, releaseMap As Dictionary(Of String, ReleaseRepo), repoKey As String, p As ThemePalette)
        Dim buildCell = row.Cells("colLastBuild")
        Dim ghCell = row.Cells("colGithub")
        If _releases Is Nothing OrElse Not _releases.Ok Then
            Dim isLoading = (_releases Is Nothing)
            Dim placeholder = If(isLoading, "..", "!")
            Dim reason = If(isLoading,
                "Loading release information..",
                $"Could not load release information: {_releases.ErrorText}")
            Dim color = If(isLoading, p.TextMuted, p.StatusWarning)
            buildCell.Value = placeholder
            buildCell.ToolTipText = reason
            buildCell.Style.ForeColor = color
            ghCell.Value = placeholder
            ghCell.ToolTipText = reason
            ghCell.Style.ForeColor = color
            Return
        End If

        Dim r As ReleaseRepo = Nothing
        If releaseMap Is Nothing OrElse Not releaseMap.TryGetValue(repoKey, r) Then
            buildCell.Value = ""
            buildCell.ToolTipText = "not listed in 'pq releases'"
            ghCell.Value = ""
            ghCell.ToolTipText = "not listed in 'pq releases'"
            Return
        End If

        If r.ErrorText <> "" Then
            buildCell.Value = "error"
            buildCell.ToolTipText = r.ErrorText
            buildCell.Style.ForeColor = p.StatusDanger
            ghCell.Value = ""
            ghCell.ToolTipText = r.ErrorText
            Return
        End If

        If Not r.HasLedger Then
            Dim noLedgerTip = $"no {r.Dir} folder - run 'release-ledger init' in that project"
            buildCell.Value = ""
            buildCell.ToolTipText = noLedgerTip
            ghCell.Value = ""
            ghCell.ToolTipText = noLedgerTip
            Return
        End If

        buildCell.Value = If(r.LastBuild <> "", r.LastBuild, "-")
        buildCell.ToolTipText = BuildReleaseBuildTooltip(r)
        If r.Unpublished.Count > 0 Then
            buildCell.Style.ForeColor = p.StatusWarning
        ElseIf r.LastBuild = "" Then
            buildCell.Style.ForeColor = p.TextMuted
        End If

        Dim gh As ReleaseCell = Nothing
        If r.Cells.TryGetValue("github", gh) Then
            ghCell.Value = gh.Text
            ghCell.ToolTipText = gh.Tip
            ghCell.Style.ForeColor = ReleaseSeverityColor(gh.Severity, p)
        Else
            ghCell.Value = ""
            ghCell.ToolTipText = "no github channel declared in channels.json"
        End If
    End Sub

    Private Sub FillReleasesGrid()
        If _dgvReleases Is Nothing OrElse _releases Is Nothing OrElse Not _releases.Ok Then Return
        If IsUserInteractingWithGridMenu() Then
            _deferredReleasesPending = True
            Return
        End If
        Dim p = ThemeService.Palette
        Dim sameKeys = (_dgvReleases.Rows.Count = _releases.Repos.Count)
        If sameKeys Then
            For i = 0 To _releases.Repos.Count - 1
                Dim existingKey = If(_dgvReleases.Rows(i).Cells("colRelRepo").Value?.ToString(), "")
                If Not String.Equals(existingKey, _releases.Repos(i).Key, StringComparison.Ordinal) Then
                    sameKeys = False
                    Exit For
                End If
            Next
        End If

        Dim state As GridViewState = Nothing
        If Not sameKeys Then
            state = SaveGridState(_dgvReleases, "colRelRepo")
            ThemeService.BeginControlUpdate(_dgvReleases)
            _dgvReleases.SuspendLayout()
            _dgvReleases.Rows.Clear()
        End If

        Try
            For i = 0 To _releases.Repos.Count - 1
                Dim r = _releases.Repos(i)
                Dim row As DataGridViewRow
                If sameKeys Then
                    row = _dgvReleases.Rows(i)
                    SetCellValueIfChanged(row.Cells("colRelRepo"), r.Key)
                Else
                    Dim idx = _dgvReleases.Rows.Add(r.Key)
                    row = _dgvReleases.Rows(idx)
                End If

                Dim matchingRepo = _repos.FirstOrDefault(Function(x) String.Equals(x.Key, r.Key, StringComparison.Ordinal))
                Dim relNum = If(matchingRepo IsNot Nothing, matchingRepo.CurrentRelease, PortfolioState.GetCurrentRelease(r.Path))
                Dim relCell = row.Cells("colRelNum")
                If relNum <> "" Then
                    SetCellValueIfChanged(relCell, relNum)
                    SetCellToolTipIfChanged(relCell, $"Current release in preparation: {relNum} (current-next-release)")
                    SetCellStyleColors(relCell, Color.Empty, Color.Empty, Color.Empty, Color.Empty, Nothing)
                Else
                    SetCellValueIfChanged(relCell, "-")
                    SetCellToolTipIfChanged(relCell, "No numeric current-next-release marker")
                    SetCellStyleColors(relCell, p.TextMuted, Color.Empty, Color.Empty, Color.Empty, Nothing)
                End If

                If r.ErrorText <> "" Then
                    SetCellValueIfChanged(row.Cells("colRelBuild"), "error")
                    SetCellToolTipIfChanged(row.Cells("colRelBuild"), r.ErrorText)
                    SetCellStyleColors(row.Cells("colRelBuild"), p.StatusDanger, Color.Empty, Color.Empty, Color.Empty, Nothing)
                    SetCellValueIfChanged(row.Cells("colRelBuilt"), "")
                    Continue For
                End If
                If Not r.HasLedger Then
                    SetCellValueIfChanged(row.Cells("colRelBuild"), "no ledger")
                    SetCellToolTipIfChanged(row.Cells("colRelBuild"), $"no {r.Dir} folder - run 'release-ledger init' in that project (its adoption ticket)")
                    SetCellValueIfChanged(row.Cells("colRelBuilt"), "")
                    If row.DefaultCellStyle.ForeColor <> p.TextMuted Then row.DefaultCellStyle.ForeColor = p.TextMuted
                    Continue For
                End If
                If row.DefaultCellStyle.ForeColor <> Color.Empty Then row.DefaultCellStyle.ForeColor = Color.Empty
                SetCellValueIfChanged(row.Cells("colRelBuild"), If(r.LastBuild <> "", r.LastBuild, "-"))
                SetCellValueIfChanged(row.Cells("colRelBuilt"), r.LastBuildAt)
                SetCellStyleColors(row.Cells("colRelBuild"), If(r.Unpublished.Count > 0, p.StatusWarning, Color.Empty), Color.Empty, Color.Empty, Color.Empty, Nothing)
                SetCellToolTipIfChanged(row.Cells("colRelBuild"), BuildReleaseBuildTooltip(r))
                For Each c In ReleasesSnapshot.Columns
                    Dim cell As ReleaseCell = Nothing
                    Dim gridCell = row.Cells(c.Column)
                    If Not r.Cells.TryGetValue(c.Kind, cell) Then
                        SetCellValueIfChanged(gridCell, "")
                        SetCellToolTipIfChanged(gridCell, "")
                        SetCellStyleColors(gridCell, Color.Empty, Color.Empty, Color.Empty, Color.Empty, Nothing)
                        Continue For
                    End If
                    SetCellValueIfChanged(gridCell, cell.Text)
                    SetCellToolTipIfChanged(gridCell, cell.Tip)
                    SetCellStyleColors(gridCell, ReleaseSeverityColor(cell.Severity, p), Color.Empty, Color.Empty, Color.Empty, Nothing)
                Next
            Next
            If Not sameKeys Then
                RestoreGridState(_dgvReleases, state, "colRelRepo")
            End If
        Finally
            If Not sameKeys Then
                _dgvReleases.ResumeLayout()
                ThemeService.EndControlUpdate(_dgvReleases)
            End If
        End Try
    End Sub

    Private Sub DgvReleases_CellDoubleClick(sender As Object, e As DataGridViewCellEventArgs)
        If e.RowIndex < 0 OrElse _releases Is Nothing OrElse Not _releases.Ok Then Return
        Dim key = If(_dgvReleases.Rows(e.RowIndex).Cells("colRelRepo").Value?.ToString(), "")
        OpenProjectReleaseNotes(key)
    End Sub

    Friend Sub OpenProjectReleaseNotes(repoKey As String)
        If String.IsNullOrWhiteSpace(repoKey) OrElse _releases Is Nothing OrElse Not _releases.Ok Then Return
        Dim r = _releases.Repos.FirstOrDefault(Function(x) x.Key = repoKey)
        If r Is Nothing Then Return
        If Not r.HasLedger Then
            LogConsole($"'{repoKey}' keeps no release ledger yet ({r.Dir}); its adoption ticket runs 'release-ledger init' there.")
            Return
        End If
        Dim rendered = System.IO.Path.Combine(r.Path, r.Dir.Replace("/"c, System.IO.Path.DirectorySeparatorChar), "RELEASES.md")
        Dim err = PqCli.OpenFileWithDefaultApp(rendered)
        If err IsNot Nothing Then LogConsole($"RELEASES.md of '{repoKey}': {err}")
    End Sub
End Class
