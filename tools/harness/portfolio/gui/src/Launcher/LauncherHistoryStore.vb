Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq
Imports System.Text.Json.Serialization

''' <summary>
''' Persistent catalog document for Recent Runs metadata (launcher-history.json).
''' </summary>
Public Class LauncherHistoryCatalog
    Public Property SchemaVersion As Integer = LauncherHistoryStore.CurrentSchemaVersion
    Public Property Runs As New List(Of LauncherRunRecord)()
End Class

''' <summary>
''' Thread-safe Recent Runs history stored outside project repositories: metadata in
''' launcher-history.json and one full log per run in launcher-logs\repoKey\runId.log, all through FileDoCli.
''' Keeps the last 50 unpinned runs per project and every pinned run indefinitely.
''' </summary>
Public NotInheritable Class LauncherHistoryStore
    Public Const FileName As String = "launcher-history.json"
    Public Const LogsFolderName As String = "launcher-logs"
    Public Const CurrentSchemaVersion As Integer = 1
    Public Const MaxUnpinnedPerProject As Integer = 50
    Public Const LogTailLineCount As Integer = 40
    Public Const LogTailMaxChars As Integer = 8000
    Public Const RedactedLine As String = "[line withheld: credential token]"

    Private Shared ReadOnly StoreLock As New Object()
    Private Shared ReadOnly JsonOptions As JsonSerializerOptions = CreateJsonOptions()

    Private Sub New()
    End Sub

    Private Shared Function CreateJsonOptions() As JsonSerializerOptions
        Dim opts As New JsonSerializerOptions With {
            .WriteIndented = True,
            .PropertyNameCaseInsensitive = True
        }
        opts.Converters.Add(New JsonStringEnumConverter())
        Return opts
    End Function

    Private Shared Function EffectiveRoot(portfolioRoot As String) As String
        Return If(String.IsNullOrWhiteSpace(portfolioRoot), PortfolioState.PortfolioRoot, portfolioRoot)
    End Function

    Public Shared Function GetStorePath(Optional portfolioRoot As String = Nothing) As String
        Return Path.Combine(EffectiveRoot(portfolioRoot), FileName)
    End Function

    Public Shared Function GetLogPath(repoKey As String, runId As String, Optional portfolioRoot As String = Nothing) As String
        Dim repoSegment = LauncherResourceCoordinator.SanitizeTokenSegment(repoKey)
        If repoSegment.Length = 0 Then repoSegment = "repo"
        Dim runSegment = LauncherResourceCoordinator.SanitizeTokenSegment(runId)
        If runSegment.Length = 0 Then runSegment = "run"
        Return Path.Combine(EffectiveRoot(portfolioRoot), LogsFolderName, repoSegment, runSegment & ".log")
    End Function

    Public Shared Function LoadRuns(Optional portfolioRoot As String = Nothing) As List(Of LauncherRunRecord)
        SyncLock StoreLock
            Return LoadCore(GetStorePath(portfolioRoot))
        End SyncLock
    End Function

    ''' <summary>Newest first; empty repoKey returns every project.</summary>
    Public Shared Function GetRecentRuns(Optional repoKey As String = "", Optional maxCount As Integer = 0, Optional portfolioRoot As String = Nothing) As List(Of LauncherRunRecord)
        Dim all = LoadRuns(portfolioRoot)
        Dim cleanKey = If(repoKey, "").Trim()
        Dim query = all.Where(Function(r) cleanKey.Length = 0 OrElse String.Equals(If(r.RepoKey, "").Trim(), cleanKey, StringComparison.OrdinalIgnoreCase))
        Dim ordered = query.OrderByDescending(Function(r) ParseStart(r)).ThenByDescending(Function(r) If(r.RunId, "")).ToList()
        If maxCount > 0 AndAlso ordered.Count > maxCount Then ordered = ordered.Take(maxCount).ToList()
        Return ordered
    End Function

    ''' <summary>
    ''' Pure rotation rule: per project (case-insensitive) keep the newest keepPerProject unpinned runs and
    ''' return every older unpinned run. Pinned runs are never returned.
    ''' </summary>
    Public Shared Function SelectRotationVictims(runs As IEnumerable(Of LauncherRunRecord), Optional keepPerProject As Integer = MaxUnpinnedPerProject) As List(Of LauncherRunRecord)
        Dim victims As New List(Of LauncherRunRecord)()
        If runs Is Nothing Then Return victims
        Dim keep = Math.Max(0, keepPerProject)
        Dim groups = runs.Where(Function(r) r IsNot Nothing).GroupBy(Function(r) If(r.RepoKey, "").Trim().ToLowerInvariant())
        For Each grp In groups
            Dim unpinned = grp.Where(Function(r) Not r.IsPinned).
                OrderByDescending(Function(r) ParseStart(r)).
                ThenByDescending(Function(r) If(r.RunId, "")).ToList()
            If unpinned.Count > keep Then victims.AddRange(unpinned.Skip(keep))
        Next
        Return victims
    End Function

    ''' <summary>
    ''' Saves a finished run and its full log, then rotates old unpinned runs of the same project.
    ''' Command lines and log lines carrying credential tokens are withheld, never persisted.
    ''' </summary>
    Public Shared Function AddRun(record As LauncherRunRecord, Optional logText As String = "", Optional portfolioRoot As String = Nothing) As LauncherRunRecord
        If record Is Nothing Then Throw New ArgumentNullException(NameOf(record))
        If String.IsNullOrWhiteSpace(record.RunId) Then Throw New ArgumentException("RunId is required.", NameOf(record))
        If String.IsNullOrWhiteSpace(record.RepoKey) Then Throw New ArgumentException("RepoKey is required.", NameOf(record))

        Dim saved = record.Clone()
        If LauncherCategoryMetadata.ContainsCredentialToken(saved.CommandLine) Then saved.CommandLine = RedactedLine
        If LauncherCategoryMetadata.ContainsCredentialToken(saved.ErrorExcerpt) Then saved.ErrorExcerpt = RedactedLine
        Dim cleanLog = ScrubLog(logText)

        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim runs = LoadCore(filePath)

            If cleanLog.Length > 0 Then
                Dim logPath = GetLogPath(saved.RepoKey, saved.RunId, portfolioRoot)
                Dim logDir = Path.GetDirectoryName(logPath)
                If Not String.IsNullOrEmpty(logDir) AndAlso Not Directory.Exists(logDir) Then
                    FileDoCli.CreateDirectory(logDir, permanent:=True)
                End If
                FileDoCli.WriteAllText(logPath, cleanLog, replace:=True)
                saved.LogFilePath = logPath
                saved.LogTail = BuildTail(cleanLog)
            Else
                saved.LogTail = ScrubLog(saved.LogTail)
            End If

            runs.RemoveAll(Function(r) String.Equals(r.RunId, saved.RunId, StringComparison.OrdinalIgnoreCase))
            runs.Add(saved)
            RotateCore(runs)
            SaveCore(filePath, runs)
        End SyncLock
        Return saved.Clone()
    End Function

    Public Shared Function SetPinned(runId As String, pinned As Boolean, Optional portfolioRoot As String = Nothing) As Boolean
        If String.IsNullOrWhiteSpace(runId) Then Return False
        Dim target = runId.Trim()
        SyncLock StoreLock
            Dim filePath = GetStorePath(portfolioRoot)
            Dim runs = LoadCore(filePath)
            Dim hit = runs.FirstOrDefault(Function(r) String.Equals(r.RunId, target, StringComparison.OrdinalIgnoreCase))
            If hit Is Nothing Then Return False
            hit.IsPinned = pinned
            If Not pinned Then RotateCore(runs)
            SaveCore(filePath, runs)
            Return True
        End SyncLock
    End Function

    ''' <summary>Full saved log of a run, or its stored tail when the log file is gone; empty when unknown.</summary>
    Public Shared Function ReadLog(runId As String, Optional portfolioRoot As String = Nothing) As String
        If String.IsNullOrWhiteSpace(runId) Then Return ""
        Dim target = runId.Trim()
        Dim hit = LoadRuns(portfolioRoot).FirstOrDefault(Function(r) String.Equals(r.RunId, target, StringComparison.OrdinalIgnoreCase))
        If hit Is Nothing Then Return ""
        Try
            If Not String.IsNullOrWhiteSpace(hit.LogFilePath) AndAlso File.Exists(hit.LogFilePath) Then
                Return FileDoCli.ReadAllText(hit.LogFilePath)
            End If
        Catch
            ' Fall through to the stored tail.
        End Try
        Return If(hit.LogTail, "")
    End Function

    Private Shared Sub RotateCore(runs As List(Of LauncherRunRecord))
        Dim victims = SelectRotationVictims(runs, MaxUnpinnedPerProject)
        For Each victim In victims
            runs.Remove(victim)
            If Not String.IsNullOrWhiteSpace(victim.LogFilePath) Then
                FileDoCli.DeletePath(victim.LogFilePath, permanent:=True, noUndo:=True, ignoreErrors:=True)
            End If
        Next
    End Sub

    Private Shared Function LoadCore(filePath As String) As List(Of LauncherRunRecord)
        Dim result As New List(Of LauncherRunRecord)()
        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then Return result
        Try
            Dim json = FileDoCli.ReadAllText(filePath)
            If String.IsNullOrWhiteSpace(json) Then Return result
            Dim parsed = JsonSerializer.Deserialize(Of LauncherHistoryCatalog)(json, JsonOptions)
            If parsed Is Nothing OrElse parsed.Runs Is Nothing Then Return result
            For Each r In parsed.Runs
                If r Is Nothing OrElse String.IsNullOrWhiteSpace(r.RunId) OrElse String.IsNullOrWhiteSpace(r.RepoKey) Then Continue For
                result.Add(r.Clone())
            Next
        Catch
            ' A corrupt or unreadable history file falls back cleanly to an empty history.
            result.Clear()
        End Try
        Return result
    End Function

    Private Shared Sub SaveCore(filePath As String, runs As List(Of LauncherRunRecord))
        Dim dir = Path.GetDirectoryName(filePath)
        If Not String.IsNullOrEmpty(dir) AndAlso Not Directory.Exists(dir) Then
            FileDoCli.CreateDirectory(dir, permanent:=True)
        End If
        Dim catalog As New LauncherHistoryCatalog With {
            .SchemaVersion = CurrentSchemaVersion,
            .Runs = runs.OrderByDescending(Function(r) ParseStart(r)).ThenByDescending(Function(r) If(r.RunId, "")).ToList()
        }
        FileDoCli.WriteAllText(filePath, JsonSerializer.Serialize(catalog, JsonOptions), replace:=True)
    End Sub

    Private Shared Function ParseStart(record As LauncherRunRecord) As DateTimeOffset
        Dim parsed As DateTimeOffset
        If record IsNot Nothing AndAlso DateTimeOffset.TryParse(If(record.StartedAtUtc, ""), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, parsed) Then
            Return parsed
        End If
        Return DateTimeOffset.MinValue
    End Function

    Private Shared Function ScrubLog(text As String) As String
        If String.IsNullOrEmpty(text) Then Return ""
        Dim lines = text.Replace(vbCrLf, vbLf).Split(ControlChars.Lf)
        Dim sb As New StringBuilder(text.Length)
        For i = 0 To lines.Length - 1
            Dim line = lines(i)
            sb.Append(If(LauncherCategoryMetadata.ContainsCredentialToken(line), RedactedLine, line))
            If i < lines.Length - 1 Then sb.Append(ControlChars.Lf)
        Next
        Return sb.ToString()
    End Function

    Private Shared Function BuildTail(logText As String) As String
        Dim lines = logText.Split(ControlChars.Lf)
        Dim start = Math.Max(0, lines.Length - LogTailLineCount)
        Dim tail = String.Join(vbLf, lines.Skip(start))
        If tail.Length > LogTailMaxChars Then tail = tail.Substring(tail.Length - LogTailMaxChars)
        Return tail
    End Function
End Class
