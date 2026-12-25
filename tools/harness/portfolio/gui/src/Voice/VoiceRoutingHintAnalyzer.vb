Option Explicit On
Option Strict On

Imports System.Text.RegularExpressions

''' <summary>
''' Task type a spoken request most likely is. Hotfix wins over Bug, Bug wins over Feature.
''' </summary>
Public Enum VoiceTaskType
    Feature = 0
    Bug = 1
    Hotfix = 2
End Enum

''' <summary>
''' One registered repository as the analyzer sees it: the four name kinds that may stand in spoken words.
''' </summary>
Public Class VoiceRepoHintSource
    Public Property Key As String = ""
    Public Property Folder As String = ""
    Public Property Slug As String = ""
    Public Property Aliases As New List(Of String)()
    Public Property Enabled As Boolean = True
    Public Property IsCanonHome As Boolean = False
End Class

''' <summary>
''' One repository whose name stands in the transcript.
''' </summary>
Public Class VoiceRepoMatch
    Public Property RepoKey As String = ""
    Public Property HintKind As String = ""
    Public Property HintText As String = ""
End Class

''' <summary>
''' Deterministic routing suggestion for one spoken task. Every field is a suggestion the owner can overrule;
''' nothing here files, releases or publishes anything.
''' </summary>
Public Class VoiceRoutingHint
    ''' <summary>Empty when no repository matched or when several did (see AmbiguousCandidates).</summary>
    Public Property SuggestedRepoKey As String = ""
    ''' <summary>slug, folder, key, alias or override; empty without a suggestion.</summary>
    Public Property MatchedHintKind As String = ""
    ''' <summary>The name as the registry spells it.</summary>
    Public Property MatchedHintText As String = ""
    Public Property AmbiguousCandidates As New List(Of String)()
    Public Property IsExplicitOverride As Boolean = False
    Public Property SuggestedTaskType As VoiceTaskType = VoiceTaskType.Feature
    Public Property SuggestPin As Boolean = False
    ''' <summary>True when the words mention a release, publish, tag, upload or deploy.</summary>
    Public Property HasReleaseOrPublishPhrase As Boolean = False
    Public Property ReleasePhrases As New List(Of String)()

    ''' <summary>
    ''' A voice task is only ever filed as a Draft. This is constant by design: a spoken release or publish
    ''' phrase is flagged, never executed (one-way steps need the owner's explicit go).
    ''' </summary>
    Public ReadOnly Property DraftOnly As Boolean
        Get
            Return True
        End Get
    End Property

    Public ReadOnly Property IsAmbiguous As Boolean
        Get
            Return AmbiguousCandidates.Count > 1
        End Get
    End Property

    Public ReadOnly Property HasRepoSuggestion As Boolean
        Get
            Return SuggestedRepoKey.Length > 0
        End Get
    End Property

    ''' <summary>Slug prefix to hand to the draft tool: bugfix-, hotfix- or empty for a feature.</summary>
    Public ReadOnly Property SuggestedSlugPrefix As String
        Get
            Select Case SuggestedTaskType
                Case VoiceTaskType.Hotfix
                    Return "hotfix-"
                Case VoiceTaskType.Bug
                    Return "bugfix-"
                Case Else
                    Return ""
            End Select
        End Get
    End Property
End Class

''' <summary>
''' Pure deterministic analyzer: which project a spoken task is about, whether it is a bug or a hotfix, whether to
''' pin it, and whether it talks about a release. Project names follow the portfolio inbox rules (case-insensitive,
''' underscore, hyphen and space fold into one separator, whole words only); intent words cover Russian, Ukrainian
''' and English. No file, network or process access happens in Analyze.
''' </summary>
Public NotInheritable Class VoiceRoutingHintAnalyzer
    Private Sub New()
    End Sub

    Public Const KindSlug As String = "slug"
    Public Const KindFolder As String = "folder"
    Public Const KindKey As String = "key"
    Public Const KindAlias As String = "alias"
    Public Const KindOverride As String = "override"

    Public Const NameSeparatorPattern As String = "[ \t_\-]+"
    Public Const NameBeforePattern As String = "(?<![\p{L}\p{Nd}])(?<![\p{L}\p{Nd}][_\-])"
    Public Const NameAfterPattern As String = "(?![\p{L}\p{Nd}])(?![_\-][\p{L}\p{Nd}])"

    Public Const BugPattern As String = "(?<![\p{L}\p{Nd}])(?:(?:баг|ошибк|сломал|сломан|краш|помилк|зламал|зламан)[\p{L}\p{Nd}]*|(?:bugs?|crash(?:es|ed|ing)?|broken|fix(?:es|ed|ing)?)(?![\p{L}\p{Nd}]))"
    Public Const HotfixPattern As String = "(?<![\p{L}\p{Nd}])(?:(?:срочн|критич|блокер|хотфикс|терміно)[\p{L}\p{Nd}]*|(?:urgent(?:ly)?|blockers?|hotfix(?:es)?)(?![\p{L}\p{Nd}]))"
    Public Const PinPattern As String = "(?<![\p{L}\p{Nd}])(?:(?:приоритет|пріоритет|вверх|вгору|наверх|закреп|срочн|терміно|блокер|хотфикс)[\p{L}\p{Nd}]*|(?:urgent(?:ly)?|blockers?|hotfix(?:es)?|pin(?:ned)?|priority)(?![\p{L}\p{Nd}]))"
    Public Const ReleasePattern As String = "(?<![\p{L}\p{Nd}])(?:(?:релиз|релізу|опублик|публикац|опубліку|публікац|выпуст|випуст|выложи|залей|залий|задеплой)[\p{L}\p{Nd}]*|тег(?:ом|ов|и|а|у)?(?![\p{L}\p{Nd}])|(?:releas(?:e|es|ed|ing)|publish(?:es|ed|ing)?|tag(?:s|ged|ging)?|upload(?:s|ed|ing)?|ship(?:s|ped|ping)?|deploy(?:s|ed|ing|ment)?)(?![\p{L}\p{Nd}]))"

    Private Const RegexFlags As RegexOptions = RegexOptions.IgnoreCase Or RegexOptions.CultureInvariant

    ''' <summary>
    ''' Whether name stands whole in text: case ignored, underscore, hyphen and space are one separator, and a name
    ''' inside a longer identifier joined by underscore or hyphen is not whole.
    ''' </summary>
    Public Shared Function ContainsWholeName(name As String, text As String) As Boolean
        If String.IsNullOrWhiteSpace(name) OrElse String.IsNullOrEmpty(text) Then Return False
        Dim parts As New List(Of String)()
        For Each part In Regex.Split(name.Trim(), "[\s_\-]+")
            If part.Length > 0 Then parts.Add(Regex.Escape(part))
        Next
        If parts.Count = 0 Then Return False
        Dim body = String.Join(NameSeparatorPattern, parts)
        Return Regex.IsMatch(text, NameBeforePattern & body & NameAfterPattern, RegexFlags)
    End Function

    ''' <summary>The repository a transcript names, by slug, folder, key or alias in that order; Nothing when none.</summary>
    Public Shared Function MatchRepo(repo As VoiceRepoHintSource, transcript As String) As VoiceRepoMatch
        If repo Is Nothing OrElse Not IsRoutable(repo) OrElse String.IsNullOrWhiteSpace(transcript) Then Return Nothing

        If ContainsWholeName(repo.Slug, transcript) Then Return NewMatch(repo, KindSlug, repo.Slug)
        If ContainsWholeName(repo.Folder, transcript) Then Return NewMatch(repo, KindFolder, repo.Folder)
        If ContainsWholeName(repo.Key, transcript) Then Return NewMatch(repo, KindKey, repo.Key)
        If repo.Aliases IsNot Nothing Then
            For Each aliasName In repo.Aliases
                If ContainsWholeName(aliasName, transcript) Then Return NewMatch(repo, KindAlias, aliasName.Trim())
            Next
        End If
        Return Nothing
    End Function

    ''' <summary>The triage project and the canon home are never guessed from words.</summary>
    Public Shared Function IsRoutable(repo As VoiceRepoHintSource) As Boolean
        If repo Is Nothing OrElse Not repo.Enabled OrElse repo.IsCanonHome Then Return False
        If String.IsNullOrWhiteSpace(repo.Key) Then Return False
        Return Not String.Equals(repo.Key.Trim(), "canon", StringComparison.OrdinalIgnoreCase)
    End Function

    Private Shared Function NewMatch(repo As VoiceRepoHintSource, kind As String, text As String) As VoiceRepoMatch
        Return New VoiceRepoMatch With {.RepoKey = repo.Key.Trim(), .HintKind = kind, .HintText = text}
    End Function

    ''' <summary>
    ''' Routes one transcript. explicitRepoKey is a project the owner picked by hand: it beats every spoken name.
    ''' </summary>
    Public Shared Function Analyze(transcript As String, repos As IEnumerable(Of VoiceRepoHintSource), Optional explicitRepoKey As String = "") As VoiceRoutingHint
        Dim hint As New VoiceRoutingHint()
        Dim text = If(transcript, "")
        Dim sources As New List(Of VoiceRepoHintSource)()
        If repos IsNot Nothing Then sources.AddRange(repos)

        Dim chosen As VoiceRepoHintSource = Nothing
        If Not String.IsNullOrWhiteSpace(explicitRepoKey) Then
            For Each repo In sources
                If repo IsNot Nothing AndAlso repo.Enabled AndAlso Not String.IsNullOrWhiteSpace(repo.Key) AndAlso
                   String.Equals(repo.Key.Trim(), explicitRepoKey.Trim(), StringComparison.OrdinalIgnoreCase) Then
                    chosen = repo
                    Exit For
                End If
            Next
        End If

        If chosen IsNot Nothing Then
            hint.SuggestedRepoKey = chosen.Key.Trim()
            hint.MatchedHintKind = KindOverride
            hint.MatchedHintText = chosen.Key.Trim()
            hint.IsExplicitOverride = True
        Else
            Dim found As New List(Of VoiceRepoMatch)()
            For Each repo In sources
                Dim m = MatchRepo(repo, text)
                If m IsNot Nothing Then found.Add(m)
            Next
            If found.Count = 1 Then
                hint.SuggestedRepoKey = found(0).RepoKey
                hint.MatchedHintKind = found(0).HintKind
                hint.MatchedHintText = found(0).HintText
            ElseIf found.Count > 1 Then
                For Each m In found
                    hint.AmbiguousCandidates.Add(m.RepoKey)
                Next
            End If
        End If

        Dim isHotfix = Regex.IsMatch(text, HotfixPattern, RegexFlags)
        Dim isBug = Regex.IsMatch(text, BugPattern, RegexFlags)
        hint.SuggestedTaskType = If(isHotfix, VoiceTaskType.Hotfix, If(isBug, VoiceTaskType.Bug, VoiceTaskType.Feature))
        hint.SuggestPin = isHotfix OrElse Regex.IsMatch(text, PinPattern, RegexFlags)

        For Each m As Match In Regex.Matches(text, ReleasePattern, RegexFlags)
            Dim phrase = m.Value.Trim()
            Dim known = False
            For Each p In hint.ReleasePhrases
                If String.Equals(p, phrase, StringComparison.OrdinalIgnoreCase) Then known = True
            Next
            If Not known Then hint.ReleasePhrases.Add(phrase)
        Next
        hint.HasReleaseOrPublishPhrase = hint.ReleasePhrases.Count > 0
        Return hint
    End Function

    ''' <summary>
    ''' Reads repos.json text (a repos array of key, path, enabled, role, aliases). Never throws: unreadable JSON
    ''' gives an empty list so the dialog falls back to a manual project pick.
    ''' </summary>
    Public Shared Function ParseRegistry(reposJson As String, Optional resolveSlug As Func(Of String, String) = Nothing) As List(Of VoiceRepoHintSource)
        Dim result As New List(Of VoiceRepoHintSource)()
        If String.IsNullOrWhiteSpace(reposJson) Then Return result
        Try
            Using doc = JsonDocument.Parse(reposJson)
                Dim reposEl As JsonElement
                If doc.RootElement.ValueKind <> JsonValueKind.Object OrElse
                   Not doc.RootElement.TryGetProperty("repos", reposEl) OrElse
                   reposEl.ValueKind <> JsonValueKind.Array Then
                    Return result
                End If
                For Each el In reposEl.EnumerateArray()
                    If el.ValueKind <> JsonValueKind.Object Then Continue For
                    Dim src As New VoiceRepoHintSource With {
                        .Key = ReadString(el, "key"),
                        .Enabled = ReadBool(el, "enabled"),
                        .IsCanonHome = String.Equals(ReadString(el, "role"), "canon-home", StringComparison.Ordinal)
                    }
                    Dim repoPath = ReadString(el, "path")
                    If repoPath.Length > 0 Then
                        src.Folder = Path.GetFileName(repoPath.TrimEnd("\"c, "/"c))
                        If resolveSlug IsNot Nothing Then src.Slug = If(resolveSlug(repoPath), "")
                    End If
                    Dim aliasEl As JsonElement
                    If el.TryGetProperty("aliases", aliasEl) AndAlso aliasEl.ValueKind = JsonValueKind.Array Then
                        For Each a In aliasEl.EnumerateArray()
                            If a.ValueKind = JsonValueKind.String Then
                                Dim s = If(a.GetString(), "").Trim()
                                If s.Length > 0 Then src.Aliases.Add(s)
                            End If
                        Next
                    End If
                    result.Add(src)
                Next
            End Using
        Catch ex As JsonException
            result.Clear()
        End Try
        Return result
    End Function

    ''' <summary>owner/name of the GitHub origin remote read from the repository's own .git/config, else empty.</summary>
    Public Shared Function ReadOriginSlug(repoPath As String) As String
        If String.IsNullOrWhiteSpace(repoPath) Then Return ""
        Try
            Dim config = Path.Combine(repoPath, ".git", "config")
            If Not File.Exists(config) Then Return ""
            Dim inOrigin = False
            For Each line In File.ReadAllLines(config)
                If Regex.IsMatch(line, "^\s*\[") Then
                    inOrigin = Regex.IsMatch(line, "^\s*\[remote ""origin""\]")
                    Continue For
                End If
                If inOrigin Then
                    Dim m = Regex.Match(line, "^\s*url\s*=.*\bgithub\.com[:/](?<slug>[^/\s]+/[^/\s]+?)(?:\.git)?/?\s*$")
                    If m.Success Then Return m.Groups("slug").Value
                End If
            Next
        Catch ex As Exception
            Return ""
        End Try
        Return ""
    End Function

    Private Shared Function ReadString(el As JsonElement, name As String) As String
        Dim v As JsonElement
        If el.TryGetProperty(name, v) AndAlso v.ValueKind = JsonValueKind.String Then Return If(v.GetString(), "").Trim()
        Return ""
    End Function

    Private Shared Function ReadBool(el As JsonElement, name As String) As Boolean
        Dim v As JsonElement
        Return el.TryGetProperty(name, v) AndAlso v.ValueKind = JsonValueKind.True
    End Function
End Class
