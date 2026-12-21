Option Explicit On
Option Strict On

Imports System.Net
Imports System.Text.RegularExpressions

''' <summary>
''' Renders a Markdown file (such as the PQ operator guide) into a standalone UTF-8 HTML document
''' so F1 / Guide opens cleanly in the default browser when no Markdown viewer is associated.
''' </summary>
Public Class GuideRenderer
    Private Shared ReadOnly HeadingRegex As New Regex("^(#{1,4})\s+(.+?)\s*#*$", RegexOptions.Compiled)
    Private Shared ReadOnly HrRegex As New Regex("^(-{3,}|\*{3,}|_{3,})\s*$", RegexOptions.Compiled)
    Private Shared ReadOnly UlRegex As New Regex("^\s*[-*+]\s+(.*)$", RegexOptions.Compiled)
    Private Shared ReadOnly OlRegex As New Regex("^\s*\d+\.\s+(.*)$", RegexOptions.Compiled)
    Private Shared ReadOnly TableSepRegex As New Regex("^\|?[\s:\-]+\|[\s:\-\|]*$", RegexOptions.Compiled)
    Private Shared ReadOnly InlineCodeRegex As New Regex("`([^`]+)`", RegexOptions.Compiled)
    Private Shared ReadOnly LinkRegex As New Regex("\[([^\]]+)\]\(([^)\s]+)\)", RegexOptions.Compiled)
    Private Shared ReadOnly BoldRegex As New Regex("\*\*([^*]+)\*\*", RegexOptions.Compiled)
    Private Shared ReadOnly ItalicRegex As New Regex("(?<!\*)\*([^*\r\n]+)\*(?!\*)", RegexOptions.Compiled)

    Public Shared Function RenderGuideHtmlFile(markdownPath As String, ByRef errorMessage As String) As String
        errorMessage = Nothing
        If String.IsNullOrWhiteSpace(markdownPath) OrElse Not File.Exists(markdownPath) Then
            errorMessage = $"guide not found: {markdownPath}"
            Return ""
        End If

        Dim html As String
        Try
            Dim markdown = File.ReadAllText(markdownPath, Encoding.UTF8)
            html = RenderMarkdownToHtml(markdown, "PQ Operator Guide", markdownPath)
        Catch ex As Exception
            errorMessage = $"cannot read or render guide: {ex.Message}"
            Return ""
        End Try

        Dim utf8NoBom As New UTF8Encoding(False)
        Dim primaryPath = Path.Combine(Path.GetTempPath(), "pq-operator-guide.html")
        Try
            File.WriteAllText(primaryPath, html, utf8NoBom)
            Return primaryPath
        Catch
            Try
                Dim fallbackPath = Path.Combine(Path.GetTempPath(), $"pq-operator-guide-{Guid.NewGuid():N}.html")
                File.WriteAllText(fallbackPath, html, utf8NoBom)
                Return fallbackPath
            Catch ex As Exception
                errorMessage = $"cannot write HTML guide: {ex.Message}"
                Return ""
            End Try
        End Try
    End Function

    Public Shared Function RenderMarkdownToHtml(markdown As String, title As String, Optional sourcePath As String = "") As String
        Dim lines = If(markdown, "").Replace(vbCrLf, vbLf).Replace(vbCr, vbLf).Split(ControlChars.Lf)
        Dim body As New StringBuilder()
        Dim inCodeBlock = False
        Dim inUl = False
        Dim inOl = False
        Dim inParagraph = False
        Dim i = 0

        Dim closeLists As Action = Sub()
                                       If inUl Then
                                           body.AppendLine("</ul>")
                                           inUl = False
                                       End If
                                       If inOl Then
                                           body.AppendLine("</ol>")
                                           inOl = False
                                       End If
                                   End Sub

        Dim closeParagraph As Action = Sub()
                                           If inParagraph Then
                                               body.AppendLine("</p>")
                                               inParagraph = False
                                           End If
                                       End Sub

        While i < lines.Length
            Dim raw = lines(i)
            Dim trimmed = raw.Trim()

            If trimmed.StartsWith("```", StringComparison.Ordinal) Then
                closeParagraph()
                closeLists()
                If inCodeBlock Then
                    body.AppendLine("</code></pre>")
                    inCodeBlock = False
                Else
                    body.Append("<pre><code>")
                    inCodeBlock = True
                End If
                i += 1
                Continue While
            End If

            If inCodeBlock Then
                body.AppendLine(WebUtility.HtmlEncode(raw))
                i += 1
                Continue While
            End If

            If trimmed.Length = 0 Then
                closeParagraph()
                closeLists()
                i += 1
                Continue While
            End If

            ' Pipe table detection: header row followed by separator row
            If raw.Contains("|"c) AndAlso i + 1 < lines.Length AndAlso TableSepRegex.IsMatch(lines(i + 1).Trim()) Then
                closeParagraph()
                closeLists()
                body.AppendLine("<table>")
                body.AppendLine("<thead><tr>")
                For Each cell In SplitTableRow(raw)
                    body.Append("<th>").Append(FormatInline(cell)).Append("</th>")
                Next
                body.AppendLine("</tr></thead>")
                body.AppendLine("<tbody>")
                i += 2
                While i < lines.Length AndAlso lines(i).Trim().Length > 0 AndAlso lines(i).Contains("|"c)
                    body.Append("<tr>")
                    For Each cell In SplitTableRow(lines(i))
                        body.Append("<td>").Append(FormatInline(cell)).Append("</td>")
                    Next
                    body.AppendLine("</tr>")
                    i += 1
                End While
                body.AppendLine("</tbody></table>")
                Continue While
            End If

            Dim hm = HeadingRegex.Match(raw)
            If hm.Success Then
                closeParagraph()
                closeLists()
                Dim level = hm.Groups(1).Value.Length
                body.Append($"<h{level}>").Append(FormatInline(hm.Groups(2).Value)).AppendLine($"</h{level}>")
                i += 1
                Continue While
            End If

            If HrRegex.IsMatch(trimmed) Then
                closeParagraph()
                closeLists()
                body.AppendLine("<hr />")
                i += 1
                Continue While
            End If

            Dim ulm = UlRegex.Match(raw)
            If ulm.Success Then
                closeParagraph()
                If inOl Then
                    body.AppendLine("</ol>")
                    inOl = False
                End If
                If Not inUl Then
                    body.AppendLine("<ul>")
                    inUl = True
                End If
                body.Append("<li>").Append(FormatInline(ulm.Groups(1).Value)).AppendLine("</li>")
                i += 1
                Continue While
            End If

            Dim olm = OlRegex.Match(raw)
            If olm.Success Then
                closeParagraph()
                If inUl Then
                    body.AppendLine("</ul>")
                    inUl = False
                End If
                If Not inOl Then
                    body.AppendLine("<ol>")
                    inOl = True
                End If
                body.Append("<li>").Append(FormatInline(olm.Groups(1).Value)).AppendLine("</li>")
                i += 1
                Continue While
            End If

            closeLists()
            If Not inParagraph Then
                body.Append("<p>").Append(FormatInline(trimmed))
                inParagraph = True
            Else
                body.Append(" ").Append(FormatInline(trimmed))
            End If
            i += 1
        End While

        If inCodeBlock Then body.AppendLine("</code></pre>")
        closeParagraph()
        closeLists()

        Dim safeTitle = WebUtility.HtmlEncode(If(String.IsNullOrWhiteSpace(title), "PQ Operator Guide", title))
        Dim sourceBlock = If(String.IsNullOrWhiteSpace(sourcePath),
            "",
            $"<p class=""meta"">Source: <code>{WebUtility.HtmlEncode(sourcePath)}</code></p>{Environment.NewLine}")

        Dim sb As New StringBuilder()
        sb.AppendLine("<!DOCTYPE html>")
        sb.AppendLine("<html lang=""en"">")
        sb.AppendLine("<head>")
        sb.AppendLine("<meta charset=""utf-8"" />")
        sb.AppendLine("<meta name=""viewport"" content=""width=device-width, initial-scale=1"" />")
        sb.AppendLine($"<title>{safeTitle}</title>")
        sb.AppendLine("<style>")
        sb.AppendLine(":root { color-scheme: light dark; --bg: #ffffff; --fg: #1b1f24; --muted: #57606a; --surface: #f6f8fa; --border: #d0d7de; --accent: #0969da; }")
        sb.AppendLine("@media (prefers-color-scheme: dark) { :root { --bg: #0d1117; --fg: #e6edf3; --muted: #9ba4ae; --surface: #161b22; --border: #30363d; --accent: #58a6ff; } }")
        sb.AppendLine("body { font-family: 'Segoe UI', system-ui, -apple-system, sans-serif; line-height: 1.55; margin: 0; padding: 24px; background: var(--bg); color: var(--fg); }")
        sb.AppendLine("main { max-width: 960px; margin: 0 auto; }")
        sb.AppendLine("h1, h2, h3, h4 { line-height: 1.25; margin-top: 1.4em; margin-bottom: 0.5em; }")
        sb.AppendLine("h1 { margin-top: 0; border-bottom: 1px solid var(--border); padding-bottom: 0.3em; }")
        sb.AppendLine("h2 { border-bottom: 1px solid var(--border); padding-bottom: 0.2em; }")
        sb.AppendLine("a { color: var(--accent); text-decoration: none; } a:hover { text-decoration: underline; }")
        sb.AppendLine("code { font-family: Consolas, 'Cascadia Mono', monospace; font-size: 0.92em; background: var(--surface); padding: 0.12em 0.35em; border-radius: 4px; }")
        sb.AppendLine("pre { background: var(--surface); border: 1px solid var(--border); border-radius: 6px; padding: 12px 14px; overflow-x: auto; }")
        sb.AppendLine("pre code { background: transparent; padding: 0; font-size: 0.9em; }")
        sb.AppendLine("table { border-collapse: collapse; width: 100%; margin: 1em 0; display: block; overflow-x: auto; }")
        sb.AppendLine("th, td { border: 1px solid var(--border); padding: 6px 10px; text-align: left; vertical-align: top; }")
        sb.AppendLine("th { background: var(--surface); font-weight: 600; }")
        sb.AppendLine("hr { border: none; border-top: 1px solid var(--border); margin: 1.5em 0; }")
        sb.AppendLine(".meta { color: var(--muted); font-size: 0.88em; margin-bottom: 1.2em; }")
        sb.AppendLine("</style>")
        sb.AppendLine("</head>")
        sb.AppendLine("<body>")
        sb.AppendLine("<main>")
        If sourceBlock <> "" Then sb.Append(sourceBlock)
        sb.Append(body.ToString())
        sb.AppendLine("</main>")
        sb.AppendLine("</body>")
        sb.AppendLine("</html>")
        Return sb.ToString()
    End Function

    Private Shared Function SplitTableRow(line As String) As List(Of String)
        Dim trimmed = line.Trim()
        If trimmed.StartsWith("|", StringComparison.Ordinal) Then trimmed = trimmed.Substring(1)
        If trimmed.EndsWith("|", StringComparison.Ordinal) Then trimmed = trimmed.Substring(0, trimmed.Length - 1)
        Dim cells As New List(Of String)()
        For Each part In trimmed.Split("|"c)
            cells.Add(part.Trim())
        Next
        Return cells
    End Function

    Private Shared Function FormatInline(text As String) As String
        Dim codeTokens As New List(Of String)()
        Dim placeholderPrefix = "PQCODETOKEN"
        ' Replace inline code spans before HTML encoding or markdown emphasis so literals stay untouched.
        Dim withPlaceholders = InlineCodeRegex.Replace(text, Function(m As Match)
                                                                 Dim idx = codeTokens.Count
                                                                 codeTokens.Add("<code>" & WebUtility.HtmlEncode(m.Groups(1).Value) & "</code>")
                                                                 Return $"{placeholderPrefix}{idx}END"
                                                             End Function)

        Dim encoded = WebUtility.HtmlEncode(withPlaceholders)

        encoded = LinkRegex.Replace(encoded, Function(m As Match)
                                                 Dim label = m.Groups(1).Value
                                                 Dim href = WebUtility.HtmlDecode(m.Groups(2).Value)
                                                 If href.StartsWith("http://", StringComparison.OrdinalIgnoreCase) OrElse
                                                    href.StartsWith("https://", StringComparison.OrdinalIgnoreCase) OrElse
                                                    href.StartsWith("#", StringComparison.Ordinal) Then
                                                     Return $"<a href=""{WebUtility.HtmlEncode(href)}"">{label}</a>"
                                                 End If
                                                 Return $"{label} ({WebUtility.HtmlEncode(href)})"
                                             End Function)

        encoded = BoldRegex.Replace(encoded, "<strong>$1</strong>")
        encoded = ItalicRegex.Replace(encoded, "<em>$1</em>")

        For idx = 0 To codeTokens.Count - 1
            encoded = encoded.Replace($"{placeholderPrefix}{idx}END", codeTokens(idx), StringComparison.Ordinal)
        Next
        Return encoded
    End Function
End Class
