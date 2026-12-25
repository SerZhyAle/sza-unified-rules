#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Text;

namespace PQShell.Modern.Help
{
    /// <summary>
    /// Standalone offline HTML5 renderer for PQShell context help topics (CONTEXT-HELP rules 8-12).
    /// Uses rgb(r,g,b) CSS values only (zero raw hex color literals), zero scripts, and zero remote URLs.
    /// </summary>
    public static class PqContextHelpHtmlRenderer
    {
        public static string RenderHtml(
            PqHelpTopic topic,
            PqContextHelpCatalog catalog,
            string themeMode = "System",
            string version = "")
        {
            if (topic == null)
            {
                throw new ArgumentNullException(nameof(topic));
            }
            if (catalog == null)
            {
                throw new ArgumentNullException(nameof(catalog));
            }

            string normalizedTheme = NormalizeThemeAttribute(themeMode);
            string htmlThemeAttr = string.IsNullOrEmpty(normalizedTheme)
                ? string.Empty
                : $" data-theme=\"{normalizedTheme}\"";

            var sb = new StringBuilder(4096);
            sb.AppendLine("<!DOCTYPE html>");
            sb.Append("<html lang=\"en\"").Append(htmlThemeAttr).AppendLine(">");
            sb.AppendLine("<head>");
            sb.AppendLine("<meta charset=\"utf-8\">");
            sb.AppendLine("<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">");
            sb.AppendLine("<meta name=\"referrer\" content=\"no-referrer\">");
            sb.AppendLine("<meta name=\"robots\" content=\"noindex\">");
            sb.Append("<title>").Append(Enc(topic.Title)).AppendLine(" - PQShell Help</title>");
            sb.AppendLine("<style>");
            sb.AppendLine(":root { --bg: rgb(250,250,250); --card: rgb(255,255,255); --fg: rgb(24,24,27); --muted: rgb(82,82,91); --line: rgb(212,212,216); --acc: rgb(29,78,216); --code-bg: rgb(244,244,245); }");
            sb.AppendLine("html[data-theme=\"dark\"] { --bg: rgb(24,24,27); --card: rgb(32,32,36); --fg: rgb(244,244,245); --muted: rgb(180,180,188); --line: rgb(63,63,70); --acc: rgb(147,197,253); --code-bg: rgb(39,39,42); }");
            sb.AppendLine("@media (prefers-color-scheme: dark) { html:not([data-theme=\"light\"]) { --bg: rgb(24,24,27); --card: rgb(32,32,36); --fg: rgb(244,244,245); --muted: rgb(180,180,188); --line: rgb(63,63,70); --acc: rgb(147,197,253); --code-bg: rgb(39,39,42); } }");
            sb.AppendLine("@media (forced-colors: active) { :root { --bg: Canvas; --card: Canvas; --fg: CanvasText; --muted: CanvasText; --line: ButtonText; --acc: LinkText; --code-bg: Canvas; } }");
            sb.AppendLine("@media (prefers-reduced-motion: reduce) { * { scroll-behavior: auto; transition: none; } }");
            sb.AppendLine("body { margin: 0; font-family: \"Segoe UI\", system-ui, sans-serif; background: var(--bg); color: var(--fg); line-height: 1.5; }");
            sb.AppendLine("main { max-width: 960px; margin: 0 auto; padding: 24px 20px 36px; }");
            sb.AppendLine("h1 { margin: 0 0 8px; font-size: 1.65rem; }");
            sb.AppendLine("h2 { margin: 24px 0 10px; font-size: 1.15rem; border-bottom: 1px solid var(--line); padding-bottom: 4px; }");
            sb.AppendLine(".lead { margin: 0 0 12px; color: var(--fg); }");
            sb.AppendLine("ol.order { margin: 0; padding-inline-start: 22px; }");
            sb.AppendLine("ol.order li { margin: 6px 0; }");
            sb.AppendLine("details.el { background: var(--card); border: 1px solid var(--line); border-radius: 6px; padding: 10px 14px; margin: 8px 0; }");
            sb.AppendLine("details.el summary { cursor: pointer; font-weight: 600; min-height: 28px; }");
            sb.AppendLine("details.el summary:focus-visible, a:focus-visible { outline: 2px solid var(--acc); outline-offset: 2px; }");
            sb.AppendLine(".sum { color: var(--muted); font-weight: 400; margin-inline-start: 8px; }");
            sb.AppendLine(".body { margin: 8px 0 0; }");
            sb.AppendLine("kbd, code { font-family: \"Cascadia Mono\", Consolas, monospace; background: var(--code-bg); border: 1px solid var(--line); border-radius: 4px; padding: 1px 5px; font-size: 0.9em; }");
            sb.AppendLine("ul.rel { list-style: none; padding: 0; margin: 0; display: flex; flex-wrap: wrap; gap: 10px 18px; }");
            sb.AppendLine("a { color: var(--acc); }");
            sb.AppendLine("footer { margin-top: 28px; padding-top: 12px; border-top: 1px solid var(--line); color: var(--muted); font-size: 0.9em; }");
            sb.AppendLine("</style>");
            sb.AppendLine("</head>");
            sb.AppendLine("<body>");
            sb.AppendLine("<main>");
            sb.Append("<h1>").Append(Enc(topic.Title)).AppendLine("</h1>");
            sb.AppendLine("<h2>What this is for</h2>");
            sb.Append("<p class=\"lead\">").Append(Enc(topic.WhatItIsFor)).AppendLine("</p>");

            if (topic.Steps.Count > 0)
            {
                sb.AppendLine("<h2>In this order</h2>");
                sb.AppendLine("<ol class=\"order\">");
                foreach (string step in topic.Steps)
                {
                    sb.Append("<li>").Append(Enc(step)).AppendLine("</li>");
                }
                sb.AppendLine("</ol>");
            }

            if (topic.Elements.Count > 0)
            {
                sb.AppendLine("<h2>Elements</h2>");
                foreach (PqHelpElementEntry el in topic.Elements)
                {
                    string safeId = Enc(el.AnchorId);
                    sb.Append("<details class=\"el\" id=\"").Append(safeId).AppendLine("\">");
                    sb.Append("<summary>").Append(Enc(el.Name))
                      .Append("<span class=\"sum\"> - ").Append(Enc(el.Summary)).AppendLine("</span></summary>");
                    sb.Append("<p class=\"body\">").Append(Enc(el.Details)).AppendLine("</p>");
                    if (!string.IsNullOrWhiteSpace(el.Shortcut))
                    {
                        sb.Append("<p class=\"body\">Shortcut: <kbd>").Append(Enc(el.Shortcut)).AppendLine("</kbd></p>");
                    }
                    sb.AppendLine("</details>");
                }
            }

            var related = topic.BuildEffectiveRelatedLinks(catalog);
            if (related.Count > 0)
            {
                sb.AppendLine("<h2>Related</h2>");
                sb.AppendLine("<ul class=\"rel\">");
                foreach ((string targetId, string label) in related)
                {
                    sb.Append("<li><a href=\"").Append(Enc(targetId)).Append(".html\">")
                      .Append(Enc(label)).AppendLine("</a></li>");
                }
                sb.AppendLine("</ul>");
            }

            string versionPart = string.IsNullOrWhiteSpace(version) ? "local build" : version.Trim();
            string datePart = DateTime.Now.ToString("yyyy-MM-dd");
            sb.Append("<footer>PQShell Help | Version: ").Append(Enc(versionPart))
              .Append(" | Generated: ").Append(datePart)
              .Append(" | Offline page (no network requests). ")
              .Append("<a href=\"").Append(PqContextHelpCatalog.IndexTopicId).AppendLine(".html\">Help index</a></footer>");
            sb.AppendLine("</main>");
            sb.AppendLine("</body>");
            sb.AppendLine("</html>");
            return sb.ToString();
        }

        public static IReadOnlyDictionary<string, string> WriteOfflineHtmlSet(
            PqContextHelpCatalog catalog,
            string outputDirectory,
            string themeMode = "System",
            string version = "")
        {
            if (catalog == null)
            {
                throw new ArgumentNullException(nameof(catalog));
            }
            if (string.IsNullOrWhiteSpace(outputDirectory))
            {
                throw new ArgumentException("Output directory is required.", nameof(outputDirectory));
            }

            Directory.CreateDirectory(outputDirectory);
            var written = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

            foreach (PqHelpTopic topic in catalog.Topics)
            {
                string fileName = topic.TopicId + ".html";
                string fullPath = Path.Combine(outputDirectory, fileName);
                string tempPath = fullPath + ".tmp";
                string html = RenderHtml(topic, catalog, themeMode, version);
                File.WriteAllText(tempPath, html, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
                File.Move(tempPath, fullPath, overwrite: true);
                written[topic.TopicId] = fullPath;
            }

            return written;
        }

        public static string BuildFileUri(string htmlPath, string? anchor)
        {
            string full = Path.GetFullPath(htmlPath);
            var uri = new Uri(full);
            if (string.IsNullOrWhiteSpace(anchor))
            {
                return uri.AbsoluteUri;
            }
            return uri.AbsoluteUri + "#" + Uri.EscapeDataString(anchor.Trim());
        }

        public static string OpenOfflineFallback(
            PqHelpResolution resolution,
            PqContextHelpCatalog catalog,
            string outputDirectory,
            string themeMode = "System",
            string version = "")
        {
            if (resolution == null)
            {
                throw new ArgumentNullException(nameof(resolution));
            }
            if (catalog == null)
            {
                throw new ArgumentNullException(nameof(catalog));
            }

            IReadOnlyDictionary<string, string> files = WriteOfflineHtmlSet(catalog, outputDirectory, themeMode, version);
            string targetTopicId = resolution.Found && files.ContainsKey(resolution.TopicId)
                ? resolution.TopicId
                : PqContextHelpCatalog.IndexTopicId;

            if (!files.TryGetValue(targetTopicId, out string? htmlPath))
            {
                throw new FileNotFoundException($"Offline help page '{targetTopicId}' was not generated.");
            }

            string target = BuildFileUri(htmlPath, resolution.Anchor);
            Process.Start(new ProcessStartInfo
            {
                FileName = target,
                UseShellExecute = true
            })?.Dispose();
            return htmlPath;
        }

        private static string NormalizeThemeAttribute(string? themeMode)
        {
            if (string.Equals(themeMode, "Dark", StringComparison.OrdinalIgnoreCase))
            {
                return "dark";
            }
            if (string.Equals(themeMode, "Light", StringComparison.OrdinalIgnoreCase))
            {
                return "light";
            }
            return string.Empty;
        }

        private static string Enc(string? value)
        {
            return WebUtility.HtmlEncode(value ?? string.Empty);
        }
    }
}
