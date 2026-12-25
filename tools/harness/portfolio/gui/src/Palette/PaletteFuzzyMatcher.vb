Option Explicit On
Option Strict On

Imports System.Globalization

''' <summary>
''' Pure, deterministic, allocation-light fuzzy matcher and ranker for the PQShell Command Palette.
''' Enforces strict priority weighting so open/active non-archived items always outrank archived
''' historical entries when IncludeArchived is enabled, and returns pinned favorites followed by
''' the last 15 deduplicated recent launches on an empty query.
''' </summary>
Public NotInheritable Class PaletteFuzzyMatcher
    Public Const ActiveNonArchivedPriorityBonus As Integer = 100000
    Public Const OpenActiveBonus As Integer = 5000
    Public Const PinnedBonus As Integer = 1500
    Public Const RecentMaxBonus As Integer = 900
    Public Const RecentDecayStep As Integer = 40
    Public Const UnavailablePenalty As Integer = 150
    Private Const MaxLexicalScore As Integer = 49999

    Private Const ExactIdScore As Integer = 12000
    Private Const ExactTitleScore As Integer = 10000
    Private Const PrefixIdScore As Integer = 9000
    Private Const PrefixTitleScore As Integer = 8000
    Private Const PrefixOtherScore As Integer = 7500
    Private Const AcronymBaseScore As Integer = 5500
    Private Const SubstringBaseScore As Integer = 3500
    Private Const SubsequenceBaseScore As Integer = 1000
    Private Const SubsequenceMaxScore As Integer = 2999

    Private Shared ReadOnly WhitespaceSeparators As Char() = {" "c, ControlChars.Tab, ControlChars.Cr, ControlChars.Lf}

    Private Sub New()
    End Sub

    Public Shared Function Search(
        items As IEnumerable(Of PaletteItem),
        query As String,
        Optional state As PaletteStateData = Nothing,
        Optional options As PaletteSearchOptions = Nothing) As List(Of PaletteSearchResult)

        Dim results As New List(Of PaletteSearchResult)()
        If items Is Nothing Then Return results

        Dim opts = If(options IsNot Nothing, options, New PaletteSearchOptions())
        Dim maxTotal = opts.MaxTotal
        Dim maxPerCategory = opts.MaxPerCategory

        Dim pinnedOrder As New List(Of String)()
        Dim pinnedSet As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim recentOrder As New List(Of String)()
        Dim recentRankMap As New Dictionary(Of String, Integer)(StringComparer.OrdinalIgnoreCase)

        If state IsNot Nothing Then
            If state.PinnedIds IsNot Nothing Then
                For Each rawId In state.PinnedIds
                    If String.IsNullOrWhiteSpace(rawId) Then Continue For
                    Dim cleanId = rawId.Trim()
                    If pinnedSet.Add(cleanId) Then
                        pinnedOrder.Add(cleanId)
                    End If
                Next
            End If

            If state.Recent IsNot Nothing Then
                Dim rank = 0
                For Each entry In state.Recent
                    If rank >= PaletteStateStore.MaxRecentCount Then Exit For
                    If entry Is Nothing OrElse String.IsNullOrWhiteSpace(entry.ItemId) Then Continue For
                    Dim cleanId = entry.ItemId.Trim()
                    If Not recentRankMap.ContainsKey(cleanId) Then
                        recentRankMap(cleanId) = rank
                        recentOrder.Add(cleanId)
                        rank += 1
                    End If
                Next
            End If
        End If

        Dim trimmedQuery = If(query, "").Trim()
        If trimmedQuery.Length = 0 Then
            Return BuildEmptyQueryResults(items, pinnedOrder, pinnedSet, recentOrder, recentRankMap, opts)
        End If

        Dim queryLower = trimmedQuery.ToLowerInvariant()
        Dim queryTokens = trimmedQuery.Split(WhitespaceSeparators, StringSplitOptions.RemoveEmptyEntries)
        Dim queryTokensLower(queryTokens.Length - 1) As String
        For i = 0 To queryTokens.Length - 1
            queryTokensLower(i) = queryTokens(i).ToLowerInvariant()
        Next

        Dim candidates As New List(Of PaletteSearchResult)()
        For Each item In items
            If Not IsEligible(item, opts) Then Continue For

            Dim cleanId = If(item.Id, "").Trim()
            Dim isPinned = cleanId.Length > 0 AndAlso pinnedSet.Contains(cleanId)
            Dim recentRank = -1
            Dim isRecent = cleanId.Length > 0 AndAlso recentRankMap.TryGetValue(cleanId, recentRank)

            Dim matched = ScoreItem(item, queryLower, queryTokensLower, isPinned, isRecent, recentRank)
            If matched IsNot Nothing Then
                candidates.Add(matched)
            End If
        Next

        candidates.Sort(AddressOf CompareResults)

        Dim perCategoryCounts As Dictionary(Of PaletteCategory, Integer) = Nothing
        If maxPerCategory > 0 Then
            perCategoryCounts = New Dictionary(Of PaletteCategory, Integer)()
        End If

        For Each candidate In candidates
            If maxTotal > 0 AndAlso results.Count >= maxTotal Then Exit For

            If perCategoryCounts IsNot Nothing Then
                Dim cat = candidate.Item.Category
                Dim currentCount = 0
                perCategoryCounts.TryGetValue(cat, currentCount)
                If currentCount >= maxPerCategory Then Continue For
                perCategoryCounts(cat) = currentCount + 1
            End If

            results.Add(candidate)
        Next

        Return results
    End Function

    Public Shared Function ScoreItem(
        item As PaletteItem,
        queryLower As String,
        queryTokensLower As String(),
        isPinned As Boolean,
        isRecent As Boolean,
        recentRank As Integer) As PaletteSearchResult

        If item Is Nothing OrElse String.IsNullOrWhiteSpace(queryLower) Then Return Nothing
        If queryTokensLower Is Nothing OrElse queryTokensLower.Length = 0 Then Return Nothing

        Dim idText = If(item.Id, "").Trim()
        Dim ticketIdText = If(item.TicketId, "").Trim()
        Dim repoKeyText = If(item.RepoKey, "").Trim()
        Dim titleText = If(item.Title, "").Trim()
        Dim subtitleText = If(item.Subtitle, "").Trim()

        Dim idLower = idText.ToLowerInvariant()
        Dim ticketIdLower = ticketIdText.ToLowerInvariant()
        Dim repoKeyLower = repoKeyText.ToLowerInvariant()
        Dim titleLower = titleText.ToLowerInvariant()
        Dim subtitleLower = subtitleText.ToLowerInvariant()

        Dim keywordsText As String() = Nothing
        Dim keywordsLower As String() = Nothing
        If item.Keywords IsNot Nothing AndAlso item.Keywords.Count > 0 Then
            Dim kwCount = item.Keywords.Count
            keywordsText = New String(kwCount - 1) {}
            keywordsLower = New String(kwCount - 1) {}
            For i = 0 To kwCount - 1
                Dim kw = If(item.Keywords(i), "").Trim()
                keywordsText(i) = kw
                keywordsLower(i) = kw.ToLowerInvariant()
            Next
        End If

        Dim bestTitleIndices As List(Of Integer) = Nothing
        Dim fullTier = ""
        Dim fullScore = ScoreFullQuery(
            queryLower,
            idText, idLower,
            ticketIdText, ticketIdLower,
            repoKeyText, repoKeyLower,
            titleText, titleLower,
            subtitleText, subtitleLower,
            keywordsText, keywordsLower,
            bestTitleIndices,
            fullTier)

        Dim lexicalScore = 0
        Dim matchTier = fullTier

        If queryTokensLower.Length = 1 Then
            If fullScore <= 0 Then Return Nothing
            lexicalScore = fullScore
        Else
            Dim tokenTotal = 0
            Dim worstTier = ""
            For t = 0 To queryTokensLower.Length - 1
                Dim tok = queryTokensLower(t)
                Dim tokTier = ""
                Dim tokIndices As List(Of Integer) = Nothing
                Dim tokScore = ScoreSingleToken(
                    tok,
                    idText, idLower,
                    ticketIdText, ticketIdLower,
                    repoKeyText, repoKeyLower,
                    titleText, titleLower,
                    subtitleText, subtitleLower,
                    keywordsText, keywordsLower,
                    tokIndices,
                    tokTier)
                If tokScore <= 0 Then Return Nothing
                tokenTotal += tokScore
                If bestTitleIndices Is Nothing AndAlso tokIndices IsNot Nothing Then
                    bestTitleIndices = tokIndices
                ElseIf tokIndices IsNot Nothing Then
                    MergeIndices(bestTitleIndices, tokIndices)
                End If
                If worstTier.Length = 0 OrElse GetTierRank(tokTier) < GetTierRank(worstTier) Then
                    worstTier = tokTier
                End If
            Next

            Dim avgTokenScore = CInt(Math.Round(CDbl(tokenTotal) / CDbl(queryTokensLower.Length)))
            If fullScore >= avgTokenScore Then
                lexicalScore = fullScore + Math.Min(1500, CInt(avgTokenScore \ 8))
            Else
                lexicalScore = avgTokenScore
                matchTier = worstTier
            End If
        End If

        If lexicalScore <= 0 Then Return Nothing
        If lexicalScore > MaxLexicalScore Then lexicalScore = MaxLexicalScore

        Dim finalScore = lexicalScore
        If Not item.IsArchived Then
            finalScore += ActiveNonArchivedPriorityBonus
            If item.IsOpenActive Then
                finalScore += OpenActiveBonus
            End If
        End If
        If isPinned Then
            finalScore += PinnedBonus
        End If
        If isRecent AndAlso recentRank >= 0 Then
            Dim recBonus = Math.Max(100, RecentMaxBonus - (recentRank * RecentDecayStep))
            finalScore += recBonus
        End If
        If Not item.IsAvailable Then
            finalScore -= UnavailablePenalty
        End If

        Dim indices As List(Of Integer) = If(bestTitleIndices IsNot Nothing, bestTitleIndices, New List(Of Integer)())
        Return New PaletteSearchResult With {
            .Item = item,
            .Score = finalScore,
            .MatchTier = matchTier,
            .IsPinned = isPinned,
            .IsRecent = isRecent,
            .RecentRank = If(isRecent, recentRank, -1),
            .MatchedIndices = indices
        }
    End Function

    Public Shared Function ScoreField(
        rawField As String,
        fieldLower As String,
        queryLower As String,
        exactScore As Integer,
        prefixScore As Integer,
        ByRef matchTier As String,
        ByRef matchedIndices As List(Of Integer)) As Integer

        matchTier = ""
        matchedIndices = Nothing
        If String.IsNullOrEmpty(fieldLower) OrElse String.IsNullOrEmpty(queryLower) Then Return 0

        ' 1. Exact match
        If String.Equals(fieldLower, queryLower, StringComparison.Ordinal) Then
            matchTier = "exact"
            matchedIndices = BuildRangeIndices(0, fieldLower.Length)
            Return exactScore
        End If

        ' 2. Prefix match
        If fieldLower.StartsWith(queryLower, StringComparison.Ordinal) Then
            matchTier = "prefix"
            matchedIndices = BuildRangeIndices(0, queryLower.Length)
            Dim lengthBonus = Math.Max(0, 400 - ((fieldLower.Length - queryLower.Length) * 8))
            Return prefixScore + lengthBonus
        End If

        ' 3. Word-boundary / acronym match
        Dim acrIndices As List(Of Integer) = Nothing
        Dim acrScore = 0
        If TryMatchAcronym(rawField, fieldLower, queryLower, acrIndices, acrScore) Then
            matchTier = "acronym"
            matchedIndices = acrIndices
            Return acrScore
        End If

        ' 4. Contiguous substring match (word-boundary starts boosted)
        Dim subPos = fieldLower.IndexOf(queryLower, StringComparison.Ordinal)
        If subPos >= 0 Then
            matchTier = "substring"
            matchedIndices = BuildRangeIndices(subPos, queryLower.Length)
            Dim boundaryBonus = 0
            If subPos > 0 AndAlso IsBoundaryStart(rawField, subPos) Then
                boundaryBonus = 450
            End If
            Dim posPenalty = Math.Min(350, subPos * 6)
            Return SubstringBaseScore + boundaryBonus + Math.Max(0, 350 - posPenalty)
        End If

        ' 5. Ordered subsequence match
        Dim seqIndices As List(Of Integer) = Nothing
        Dim seqScore = 0
        If TryMatchSubsequence(rawField, fieldLower, queryLower, seqIndices, seqScore) Then
            matchTier = "subsequence"
            matchedIndices = seqIndices
            Return seqScore
        End If

        Return 0
    End Function

    Public Shared Function BuildWordBoundaryMask(rawText As String) As Boolean()
        If String.IsNullOrEmpty(rawText) Then Return Array.Empty(Of Boolean)()
        Dim mask(rawText.Length - 1) As Boolean
        For i = 0 To rawText.Length - 1
            mask(i) = IsBoundaryStart(rawText, i)
        Next
        Return mask
    End Function

    Public Shared Function TryMatchAcronym(
        rawField As String,
        fieldLower As String,
        queryLower As String,
        ByRef matchedIndices As List(Of Integer),
        ByRef score As Integer) As Boolean

        matchedIndices = Nothing
        score = 0
        If String.IsNullOrEmpty(rawField) OrElse String.IsNullOrEmpty(fieldLower) OrElse String.IsNullOrEmpty(queryLower) Then
            Return False
        End If
        If queryLower.Length < 2 Then Return False

        ' Acronym match requires every query character to be an alphanumeric token matching a word start.
        Dim wordStarts As New List(Of Integer)()
        For i = 0 To rawField.Length - 1
            Dim ch = rawField(i)
            If Not IsDelimiter(ch) AndAlso IsBoundaryStart(rawField, i) Then
                wordStarts.Add(i)
            End If
        Next
        If wordStarts.Count < queryLower.Length Then Return False

        Dim indices As New List(Of Integer)(queryLower.Length)
        Dim wIdx = 0
        For qIdx = 0 To queryLower.Length - 1
            Dim target = queryLower(qIdx)
            Dim found = False
            While wIdx < wordStarts.Count
                Dim pos = wordStarts(wIdx)
                wIdx += 1
                If fieldLower(pos) = target Then
                    indices.Add(pos)
                    found = True
                    Exit While
                End If
            End While
            If Not found Then Return False
        Next

        matchedIndices = indices
        Dim span = (indices(indices.Count - 1) - indices(0)) + 1
        Dim densityBonus = CInt(Math.Round((CDbl(queryLower.Length) / CDbl(Math.Max(1, span))) * 600.0))
        Dim startBonus = If(indices(0) = 0, 300, 0)
        Dim exactAcronymBonus = If(wordStarts.Count = queryLower.Length, 400, 0)
        score = AcronymBaseScore + densityBonus + startBonus + exactAcronymBonus
        Return True
    End Function

    Public Shared Function TryMatchSubsequence(
        rawField As String,
        fieldLower As String,
        queryLower As String,
        ByRef matchedIndices As List(Of Integer),
        ByRef score As Integer) As Boolean

        matchedIndices = Nothing
        score = 0
        If String.IsNullOrEmpty(fieldLower) OrElse String.IsNullOrEmpty(queryLower) Then Return False
        If queryLower.Length > fieldLower.Length Then Return False

        Dim indices As New List(Of Integer)(queryLower.Length)
        Dim qIdx = 0
        Dim prevPos = -2
        Dim consecutiveHits = 0
        Dim boundaryHits = 0

        For i = 0 To fieldLower.Length - 1
            If fieldLower(i) = queryLower(qIdx) Then
                indices.Add(i)
                If i = prevPos + 1 Then consecutiveHits += 1
                If IsBoundaryStart(rawField, i) Then boundaryHits += 1
                prevPos = i
                qIdx += 1
                If qIdx = queryLower.Length Then Exit For
            End If
        Next

        If qIdx < queryLower.Length Then Return False

        matchedIndices = indices
        Dim span = (indices(indices.Count - 1) - indices(0)) + 1
        Dim tightness = CInt(Math.Round((CDbl(queryLower.Length) / CDbl(Math.Max(1, span))) * 450.0))
        Dim computed = SubsequenceBaseScore + (consecutiveHits * 160) + (boundaryHits * 180) + tightness
        score = Math.Min(SubsequenceMaxScore, computed)
        Return True
    End Function

    Private Shared Function BuildEmptyQueryResults(
        items As IEnumerable(Of PaletteItem),
        pinnedOrder As List(Of String),
        pinnedSet As HashSet(Of String),
        recentOrder As List(Of String),
        recentRankMap As Dictionary(Of String, Integer),
        opts As PaletteSearchOptions) As List(Of PaletteSearchResult)

        Dim results As New List(Of PaletteSearchResult)()
        Dim itemsById As New Dictionary(Of String, PaletteItem)(StringComparer.OrdinalIgnoreCase)

        For Each item In items
            If Not IsEligible(item, opts) Then Continue For
            Dim cleanId = If(item.Id, "").Trim()
            If cleanId.Length = 0 Then Continue For
            If Not itemsById.ContainsKey(cleanId) Then
                itemsById(cleanId) = item
            End If
        Next

        Dim seenIds As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim pinnedActive As New List(Of PaletteSearchResult)()
        Dim pinnedArchived As New List(Of PaletteSearchResult)()

        For i = 0 To pinnedOrder.Count - 1
            Dim id = pinnedOrder(i)
            Dim item As PaletteItem = Nothing
            If Not itemsById.TryGetValue(id, item) Then Continue For
            If Not seenIds.Add(id) Then Continue For

            Dim recentRank = -1
            Dim isRecent = recentRankMap.TryGetValue(id, recentRank)
            Dim score = PinnedBonus + Math.Max(0, 500 - i)
            If Not item.IsArchived Then score += ActiveNonArchivedPriorityBonus
            Dim entry As New PaletteSearchResult With {
                .Item = item,
                .Score = score,
                .MatchTier = "pinned",
                .IsPinned = True,
                .IsRecent = isRecent,
                .RecentRank = If(isRecent, recentRank, -1),
                .MatchedIndices = New List(Of Integer)()
            }
            If item.IsArchived Then
                pinnedArchived.Add(entry)
            Else
                pinnedActive.Add(entry)
            End If
        Next

        Dim recentActive As New List(Of PaletteSearchResult)()
        Dim recentArchived As New List(Of PaletteSearchResult)()

        For i = 0 To recentOrder.Count - 1
            If i >= PaletteStateStore.MaxRecentCount Then Exit For
            Dim id = recentOrder(i)
            If seenIds.Contains(id) Then Continue For
            Dim item As PaletteItem = Nothing
            If Not itemsById.TryGetValue(id, item) Then Continue For
            If Not seenIds.Add(id) Then Continue For

            Dim recScore = Math.Max(100, RecentMaxBonus - (i * RecentDecayStep))
            If Not item.IsArchived Then recScore += ActiveNonArchivedPriorityBonus
            Dim entry As New PaletteSearchResult With {
                .Item = item,
                .Score = recScore,
                .MatchTier = "recent",
                .IsPinned = pinnedSet.Contains(id),
                .IsRecent = True,
                .RecentRank = i,
                .MatchedIndices = New List(Of Integer)()
            }
            If item.IsArchived Then
                recentArchived.Add(entry)
            Else
                recentActive.Add(entry)
            End If
        Next

        Dim maxTotal = opts.MaxTotal
        Dim buckets As List(Of PaletteSearchResult)() = {pinnedActive, recentActive, pinnedArchived, recentArchived}
        For Each bucket In buckets
            For Each entry In bucket
                If maxTotal > 0 AndAlso results.Count >= maxTotal Then Return results
                results.Add(entry)
            Next
        Next

        Return results
    End Function

    Private Shared Function ScoreFullQuery(
        queryLower As String,
        idText As String, idLower As String,
        ticketIdText As String, ticketIdLower As String,
        repoKeyText As String, repoKeyLower As String,
        titleText As String, titleLower As String,
        subtitleText As String, subtitleLower As String,
        keywordsText As String(), keywordsLower As String(),
        ByRef bestTitleIndices As List(Of Integer),
        ByRef bestTier As String) As Integer

        Return ScoreSingleToken(
            queryLower,
            idText, idLower,
            ticketIdText, ticketIdLower,
            repoKeyText, repoKeyLower,
            titleText, titleLower,
            subtitleText, subtitleLower,
            keywordsText, keywordsLower,
            bestTitleIndices,
            bestTier)
    End Function

    Private Shared Function ScoreSingleToken(
        tokenLower As String,
        idText As String, idLower As String,
        ticketIdText As String, ticketIdLower As String,
        repoKeyText As String, repoKeyLower As String,
        titleText As String, titleLower As String,
        subtitleText As String, subtitleLower As String,
        keywordsText As String(), keywordsLower As String(),
        ByRef bestTitleIndices As List(Of Integer),
        ByRef bestTier As String) As Integer

        bestTitleIndices = Nothing
        bestTier = ""
        Dim bestScore = 0
        Dim tier = ""
        Dim indices As List(Of Integer) = Nothing

        ' TicketId & RepoKey & Id
        If ticketIdLower.Length > 0 Then
            Dim s = ScoreField(ticketIdText, ticketIdLower, tokenLower, ExactIdScore, PrefixIdScore, tier, indices)
            If s > bestScore Then
                bestScore = s
                bestTier = tier
            End If
        End If

        If repoKeyLower.Length > 0 Then
            Dim s = ScoreField(repoKeyText, repoKeyLower, tokenLower, ExactIdScore - 100, PrefixIdScore - 100, tier, indices)
            If s > bestScore Then
                bestScore = s
                bestTier = tier
            End If
        End If

        If idLower.Length > 0 Then
            Dim s = ScoreField(idText, idLower, tokenLower, ExactIdScore - 200, PrefixIdScore - 200, tier, indices)
            If s > bestScore Then
                bestScore = s
                bestTier = tier
            End If
        End If

        ' Title (primary display field; records highlight indices)
        If titleLower.Length > 0 Then
            Dim titleIndices As List(Of Integer) = Nothing
            Dim s = ScoreField(titleText, titleLower, tokenLower, ExactTitleScore, PrefixTitleScore, tier, titleIndices)
            If s > 0 Then
                bestTitleIndices = titleIndices
                If s > bestScore Then
                    bestScore = s
                    bestTier = tier
                End If
            End If
        End If

        ' Keywords
        If keywordsLower IsNot Nothing Then
            For i = 0 To keywordsLower.Length - 1
                If keywordsLower(i).Length = 0 Then Continue For
                Dim s = ScoreField(keywordsText(i), keywordsLower(i), tokenLower, ExactTitleScore - 1000, PrefixOtherScore, tier, indices)
                If s > bestScore Then
                    bestScore = s
                    bestTier = tier
                End If
            Next
        End If

        ' Subtitle (weighted slightly lower than Title)
        If subtitleLower.Length > 0 Then
            Dim rawSub = ScoreField(subtitleText, subtitleLower, tokenLower, ExactTitleScore - 2000, PrefixOtherScore - 400, tier, indices)
            If rawSub > 0 Then
                Dim weighted = CInt(Math.Round(CDbl(rawSub) * 0.85))
                If weighted > bestScore Then
                    bestScore = weighted
                    bestTier = tier
                End If
            End If
        End If

        Return bestScore
    End Function

    Private Shared Function IsEligible(item As PaletteItem, opts As PaletteSearchOptions) As Boolean
        If item Is Nothing Then Return False
        If Not opts.IncludeArchived AndAlso item.IsArchived Then Return False
        If Not opts.IncludeUnavailable AndAlso Not item.IsAvailable Then Return False
        If opts.CategoryFilter.HasValue AndAlso item.Category <> opts.CategoryFilter.Value Then Return False
        Return True
    End Function

    Private Shared Function CompareResults(a As PaletteSearchResult, b As PaletteSearchResult) As Integer
        If a Is b Then Return 0
        If a Is Nothing Then Return 1
        If b Is Nothing Then Return -1

        ' Hard guarantee: non-archived items always precede archived entries.
        Dim archCmp = a.Item.IsArchived.CompareTo(b.Item.IsArchived)
        If archCmp <> 0 Then Return archCmp

        Dim scoreCmp = b.Score.CompareTo(a.Score)
        If scoreCmp <> 0 Then Return scoreCmp

        Dim catCmp = CInt(a.Item.Category).CompareTo(CInt(b.Item.Category))
        If catCmp <> 0 Then Return catCmp

        Dim titleCmp = String.Compare(If(a.Item.Title, ""), If(b.Item.Title, ""), StringComparison.OrdinalIgnoreCase)
        If titleCmp <> 0 Then Return titleCmp

        Return String.Compare(If(a.Item.Id, ""), If(b.Item.Id, ""), StringComparison.OrdinalIgnoreCase)
    End Function

    Private Shared Function IsDelimiter(ch As Char) As Boolean
        Select Case ch
            Case " "c, "-"c, "_"c, "/"c, "\"c, "."c, ":"c, ","c, ";"c, "("c, ")"c, "["c, "]"c, "|"c
                Return True
            Case Else
                Return Char.IsWhiteSpace(ch)
        End Select
    End Function

    Private Shared Function IsBoundaryStart(rawText As String, index As Integer) As Boolean
        If String.IsNullOrEmpty(rawText) OrElse index < 0 OrElse index >= rawText.Length Then Return False
        If index = 0 Then Return True
        Dim curr = rawText(index)
        Dim prev = rawText(index - 1)
        If IsDelimiter(prev) AndAlso Not IsDelimiter(curr) Then Return True
        If Char.IsUpper(curr) AndAlso (Char.IsLower(prev) OrElse Char.IsDigit(prev)) Then Return True
        If Char.IsDigit(curr) AndAlso Char.IsLetter(prev) Then Return True
        Return False
    End Function

    Private Shared Function GetTierRank(tier As String) As Integer
        Select Case tier
            Case "exact"
                Return 5
            Case "prefix"
                Return 4
            Case "acronym"
                Return 3
            Case "substring"
                Return 2
            Case "subsequence"
                Return 1
            Case Else
                Return 0
        End Select
    End Function

    Private Shared Function BuildRangeIndices(startIndex As Integer, length As Integer) As List(Of Integer)
        Dim list As New List(Of Integer)(Math.Max(0, length))
        For i = 0 To length - 1
            list.Add(startIndex + i)
        Next
        Return list
    End Function

    Private Shared Sub MergeIndices(target As List(Of Integer), source As List(Of Integer))
        If target Is Nothing OrElse source Is Nothing Then Return
        For Each idx In source
            If Not target.Contains(idx) Then
                target.Add(idx)
            End If
        Next
        target.Sort()
    End Sub
End Class
