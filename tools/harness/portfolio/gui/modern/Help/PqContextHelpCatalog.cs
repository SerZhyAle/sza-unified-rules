#nullable enable
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace PQShell.Modern.Help
{
    public enum PqHelpSurfaceForm
    {
        Page = 0,
        Layer = 1,
        Both = 2,
        Inherit = 3,
        None = 4
    }

    public sealed class PqHelpElementEntry
    {
        public PqHelpElementEntry(
            string anchorId,
            string name,
            string summary,
            string details,
            string shortcut = "")
        {
            AnchorId = anchorId ?? string.Empty;
            Name = name ?? string.Empty;
            Summary = summary ?? string.Empty;
            Details = details ?? string.Empty;
            Shortcut = shortcut ?? string.Empty;
        }

        public string AnchorId { get; }
        public string Name { get; }
        public string Summary { get; }
        public string Details { get; }
        public string Shortcut { get; }
    }

    public sealed class PqHelpTopic
    {
        public PqHelpTopic(
            string topicId,
            string title,
            string whatItIsFor,
            IReadOnlyList<string> steps,
            IReadOnlyList<PqHelpElementEntry> elements,
            IReadOnlyList<string> relatedTopicIds)
        {
            TopicId = topicId ?? string.Empty;
            Title = title ?? string.Empty;
            WhatItIsFor = whatItIsFor ?? string.Empty;
            Steps = steps ?? Array.Empty<string>();
            Elements = elements ?? Array.Empty<PqHelpElementEntry>();
            RelatedTopicIds = relatedTopicIds ?? Array.Empty<string>();
        }

        public string TopicId { get; }
        public string Title { get; }
        public string WhatItIsFor { get; }
        public IReadOnlyList<string> Steps { get; }
        public IReadOnlyList<PqHelpElementEntry> Elements { get; }
        public IReadOnlyList<string> RelatedTopicIds { get; }

        public bool SupportsAnchor(string? anchor)
        {
            if (string.IsNullOrWhiteSpace(anchor))
            {
                return false;
            }
            string needle = anchor.Trim();
            return Elements.Any(e => string.Equals(e.AnchorId, needle, StringComparison.OrdinalIgnoreCase));
        }

        public string RenderMarkdown(PqContextHelpCatalog catalog)
        {
            if (catalog == null)
            {
                throw new ArgumentNullException(nameof(catalog));
            }

            var sb = new StringBuilder();
            sb.Append("# ").AppendLine(Title);
            sb.AppendLine();
            sb.AppendLine("## What this is for");
            sb.AppendLine();
            sb.AppendLine(WhatItIsFor);
            sb.AppendLine();

            if (Steps.Count > 0)
            {
                sb.AppendLine("## In this order");
                sb.AppendLine();
                for (int i = 0; i < Steps.Count; i++)
                {
                    sb.Append(i + 1).Append(". ").AppendLine(Steps[i]);
                }
                sb.AppendLine();
            }

            if (Elements.Count > 0)
            {
                sb.AppendLine("## Elements");
                sb.AppendLine();
                foreach (PqHelpElementEntry el in Elements)
                {
                    sb.Append("### ").Append(el.Name).Append(" (`#").Append(el.AnchorId).AppendLine("`)");
                    sb.AppendLine();
                    sb.AppendLine(el.Summary);
                    if (!string.IsNullOrWhiteSpace(el.Details))
                    {
                        sb.AppendLine();
                        sb.AppendLine(el.Details);
                    }
                    if (!string.IsNullOrWhiteSpace(el.Shortcut))
                    {
                        sb.AppendLine();
                        sb.Append("Shortcut: `").Append(el.Shortcut).AppendLine("`");
                    }
                    sb.AppendLine();
                }
            }

            var related = BuildEffectiveRelatedLinks(catalog);
            if (related.Count > 0)
            {
                sb.AppendLine("## Related");
                sb.AppendLine();
                foreach ((string targetId, string label) in related)
                {
                    sb.Append("- [").Append(label).Append("](help:").Append(targetId).AppendLine(")");
                }
                sb.AppendLine();
            }

            sb.AppendLine("---");
            sb.AppendLine("Press F1 or click the header ? button on any PQShell window or dialog to open matching guidance. Press Esc to close help.");
            return sb.ToString();
        }

        internal IReadOnlyList<(string TopicId, string Title)> BuildEffectiveRelatedLinks(PqContextHelpCatalog catalog)
        {
            var result = new List<(string, string)>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            foreach (string id in RelatedTopicIds)
            {
                if (string.Equals(id, TopicId, StringComparison.OrdinalIgnoreCase) || !seen.Add(id))
                {
                    continue;
                }
                PqHelpTopic? target = catalog.GetTopic(id);
                if (target != null)
                {
                    result.Add((target.TopicId, target.Title));
                }
            }

            if (!string.Equals(TopicId, PqContextHelpCatalog.IndexTopicId, StringComparison.OrdinalIgnoreCase)
                && seen.Add(PqContextHelpCatalog.IndexTopicId))
            {
                PqHelpTopic? index = catalog.GetTopic(PqContextHelpCatalog.IndexTopicId);
                if (index != null)
                {
                    result.Add((index.TopicId, index.Title));
                }
            }

            return result;
        }
    }

    public sealed class PqHelpMapEntry
    {
        public PqHelpMapEntry(
            string surfaceId,
            string name,
            PqHelpSurfaceForm form,
            string helpTopicId,
            string parentSurfaceId = "",
            string reason = "",
            string anchor = "",
            string askMode = "")
        {
            SurfaceId = surfaceId ?? string.Empty;
            Name = name ?? string.Empty;
            Form = form;
            HelpTopicId = helpTopicId ?? string.Empty;
            ParentSurfaceId = parentSurfaceId ?? string.Empty;
            Reason = reason ?? string.Empty;
            Anchor = anchor ?? string.Empty;
            AskMode = askMode ?? string.Empty;
        }

        public string SurfaceId { get; }
        public string Name { get; }
        public PqHelpSurfaceForm Form { get; }
        public string HelpTopicId { get; }
        public string ParentSurfaceId { get; }
        public string Reason { get; }
        public string Anchor { get; }
        public string AskMode { get; }
    }

    public sealed class PqHelpResolution
    {
        public PqHelpResolution(
            bool found,
            string topicId,
            string anchor,
            PqHelpTopic? topic,
            string requestedSurfaceId,
            string requestedAnchor)
        {
            Found = found;
            TopicId = topicId ?? string.Empty;
            Anchor = anchor ?? string.Empty;
            Topic = topic;
            RequestedSurfaceId = requestedSurfaceId ?? string.Empty;
            RequestedAnchor = requestedAnchor ?? string.Empty;
        }

        public bool Found { get; }
        public string TopicId { get; }
        public string Anchor { get; }
        public PqHelpTopic? Topic { get; }
        public string RequestedSurfaceId { get; }
        public string RequestedAnchor { get; }
    }

    /// <summary>
    /// Single resolver and CONTEXT-HELP help map for every main module, secondary window,
    /// sub-dialog, and rich surface in modern PQShell.
    /// </summary>
    public sealed class PqContextHelpCatalog
    {
        public const string IndexTopicId = "pqshell-main";

        private static readonly HashSet<string> HelpButtonSelfAnchors =
            new HashSet<string>(StringComparer.OrdinalIgnoreCase)
            {
                "help",
                "help-button",
                "page-help",
                "header.help",
                "shell.help"
            };

        private static readonly Lazy<PqContextHelpCatalog> DefaultInstance =
            new Lazy<PqContextHelpCatalog>(() => new PqContextHelpCatalog());

        private readonly Dictionary<string, PqHelpTopic> _topics =
            new Dictionary<string, PqHelpTopic>(StringComparer.OrdinalIgnoreCase);

        private readonly Dictionary<string, PqHelpMapEntry> _surfaceMap =
            new Dictionary<string, PqHelpMapEntry>(StringComparer.OrdinalIgnoreCase);

        private readonly List<PqHelpMapEntry> _mapEntries = new List<PqHelpMapEntry>();

        public PqContextHelpCatalog()
        {
            foreach (PqHelpTopic topic in PqContextHelpTopics.CreateAllTopics())
            {
                _topics[topic.TopicId] = topic;
            }
            RegisterDefaultSurfaceMap();
        }

        public static PqContextHelpCatalog Default => DefaultInstance.Value;

        public IReadOnlyList<PqHelpTopic> Topics => _topics.Values.ToArray();

        public IReadOnlyList<PqHelpMapEntry> MapEntries => _mapEntries;

        public PqHelpTopic? GetTopic(string? topicId)
        {
            if (string.IsNullOrWhiteSpace(topicId))
            {
                return null;
            }
            return _topics.TryGetValue(topicId.Trim(), out PqHelpTopic? topic) ? topic : null;
        }

        /// <summary>
        /// Checks whether <paramref name="surfaceId"/> is a registered help surface or topic.
        /// Synthetic concatenated <c>&lt;window&gt;.&lt;page&gt;</c> probes from
        /// <c>Sza.UiKit.Rows.HelpRoute.PageHelpId</c> are intentionally rejected so routing
        /// falls through cleanly to <c>page.HelpId</c> and then <c>window.HelpSurface</c>.
        /// </summary>
        public bool HelpExists(string? surfaceId, string? anchor)
        {
            _ = anchor;
            if (string.IsNullOrWhiteSpace(surfaceId))
            {
                return false;
            }
            string key = surfaceId.Trim();
            if (_surfaceMap.TryGetValue(key, out PqHelpMapEntry? entry))
            {
                return entry.Form != PqHelpSurfaceForm.None && _topics.ContainsKey(entry.HelpTopicId);
            }
            return _topics.ContainsKey(key);
        }

        public PqHelpResolution Resolve(string? surfaceId, string? anchor)
        {
            string reqSurface = surfaceId?.Trim() ?? string.Empty;
            string reqAnchor = anchor?.Trim() ?? string.Empty;

            PqHelpMapEntry? entry = null;
            PqHelpTopic? topic = null;
            string defaultAnchor = string.Empty;

            if (!string.IsNullOrEmpty(reqSurface))
            {
                if (_surfaceMap.TryGetValue(reqSurface, out entry))
                {
                    if (entry.Form != PqHelpSurfaceForm.None)
                    {
                        _topics.TryGetValue(entry.HelpTopicId, out topic);
                        defaultAnchor = entry.Anchor;
                    }
                }
                else
                {
                    _topics.TryGetValue(reqSurface, out topic);
                }
            }

            if (topic == null)
            {
                return new PqHelpResolution(false, string.Empty, string.Empty, null, reqSurface, reqAnchor);
            }

            string resolvedAnchor = ResolveAnchor(topic, reqAnchor, defaultAnchor);
            return new PqHelpResolution(true, topic.TopicId, resolvedAnchor, topic, reqSurface, reqAnchor);
        }

        public string ExportHelpMapJson()
        {
            var payload = new HelpMapDocument
            {
                SchemaVersion = 1,
                Product = "PQShell",
                Index = IndexTopicId,
                Surfaces = _mapEntries.Select(e => new HelpMapJsonRow
                {
                    Id = e.SurfaceId,
                    Name = e.Name,
                    Form = e.Form.ToString().ToLowerInvariant(),
                    Help = e.Form == PqHelpSurfaceForm.None ? null : e.HelpTopicId,
                    Parent = string.IsNullOrEmpty(e.ParentSurfaceId) ? null : e.ParentSurfaceId,
                    Anchor = string.IsNullOrEmpty(e.Anchor) ? null : e.Anchor,
                    Reason = string.IsNullOrEmpty(e.Reason) ? null : e.Reason,
                    Ask = string.IsNullOrEmpty(e.AskMode) ? null : e.AskMode
                }).ToArray()
            };

            return JsonSerializer.Serialize(payload, new JsonSerializerOptions
            {
                WriteIndented = true,
                DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull
            });
        }

        private static string ResolveAnchor(PqHelpTopic topic, string requestedAnchor, string entryAnchor)
        {
            // CONTEXT-HELP 0.3 item K / 0.5 item P: never open the help button's own entry anchor.
            if (!string.IsNullOrEmpty(requestedAnchor))
            {
                if (HelpButtonSelfAnchors.Contains(requestedAnchor))
                {
                    return string.Empty;
                }
                if (topic.SupportsAnchor(requestedAnchor))
                {
                    return requestedAnchor;
                }
            }

            if (!string.IsNullOrEmpty(entryAnchor) && topic.SupportsAnchor(entryAnchor))
            {
                return entryAnchor;
            }
            return string.Empty;
        }

        private void AddEntry(PqHelpMapEntry entry)
        {
            _mapEntries.Add(entry);
            _surfaceMap[entry.SurfaceId] = entry;
        }

        private void AddPageWithAliases(string topicId, string title, params string[] aliases)
        {
            AddEntry(new PqHelpMapEntry(topicId, title, PqHelpSurfaceForm.Page, topicId));
            foreach (string alias in aliases)
            {
                AddEntry(new PqHelpMapEntry(
                    alias,
                    title,
                    PqHelpSurfaceForm.Inherit,
                    topicId,
                    parentSurfaceId: topicId,
                    reason: $"Same surface registered under identifier '{alias}', sharing '{topicId}' guidance."));
            }
        }

        private void AddModule(string moduleId, string title)
        {
            string topicId = "module." + moduleId;
            AddPageWithAliases(topicId, title, moduleId, "pqshell-module-" + moduleId);
        }

        private void RegisterDefaultSurfaceMap()
        {
            AddPageWithAliases(IndexTopicId, "PQShell Overview & Help Index", "main", "index");

            // All registered IPqPanelModule surfaces (main tab id, module.<id>, tear-off window id).
            AddModule("dashboard", "Dashboard");
            AddModule("project-workspace", "Projects");
            AddModule("ticket-flow-board", "Ticket Flow");
            AddModule("ticket-workbench", "Ticket Workbench");
            AddModule("inbox-quiz", "Inbox & Quiz");
            AddModule("dependency-graph", "Dependency Graph");
            AddModule("releases", "Releases");
            AddModule("worker-observatory", "Worker Observatory");
            AddModule("telemetry", "Telemetry & Agent-Chat Monitor");
            AddModule("terminal-deck", "Terminal Deck");
            AddModule("health-hub", "Health Hub");
            AddModule("lab-manager", "Lab Manager");
            AddModule("code-changes", "Code Changes & Safety-Net Inspector");
            AddModule("appearance", "Appearance");

            // Floating and dedicated terminal deck windows.
            AddEntry(new PqHelpMapEntry(
                "pqshell-terminal-deck",
                "Session Deck",
                PqHelpSurfaceForm.Inherit,
                "module.terminal-deck",
                parentSurfaceId: "module.terminal-deck",
                reason: "Dedicated multi-pane host window sharing Terminal Deck guidance."));

            // Command log console window.
            AddPageWithAliases("module.command-log", "Command Log Console", "command-log", "pqshell-console");

            // Secondary operational windows and dialogs.
            AddPageWithAliases("dialog.provider-limits", "Subscriptions & Limits", "pqshell-dialog-limits");
            AddPageWithAliases("dialog.providers", "Model Providers", "pqshell-dialog-providers");
            AddPageWithAliases("dialog.provider-routes", "Grade Routes", "pqshell-dialog-routes");
            AddPageWithAliases("dialog.new-spec", "New Specification", "pqshell-dialog-new-spec");
            AddPageWithAliases("dialog.session-launch", "Start Session", "pqshell-dialog-session-launch");
            AddPageWithAliases("dialog.register", "Register Project", "pqshell-dialog-register");
            AddPageWithAliases("dialog.doctor", "PQ Doctor - Health Check", "pqshell-dialog-doctor");
            AddPageWithAliases("dialog.report-daily", "Daily Activity Report (Last 24 Hours)", "pqshell-dialog-report-daily");
            AddPageWithAliases("dialog.report-problems", "Open Problems (Last 7 Days)", "pqshell-dialog-report-problems");
            AddPageWithAliases("dialog.report-dryrun", "Execution Plan Preview", "pqshell-dialog-report-dryrun");
            AddPageWithAliases("dialog.about", "About PQ Control Panel", "pqshell-dialog-about");
            AddPageWithAliases("dialog.external-control", "External control", "pqshell-external-control", "external-control");

            // Help viewer itself inherits the overview index.
            AddEntry(new PqHelpMapEntry(
                "pqshell-help",
                "PQShell Help",
                PqHelpSurfaceForm.Inherit,
                IndexTopicId,
                parentSurfaceId: IndexTopicId,
                reason: "Context help viewer window inherits the PQShell overview and help index."));

            // Child editor/report dialogs inherit their parent dialog's help topic.
            AddEntry(new PqHelpMapEntry(
                "pq.dialog.route-row",
                "Add or Edit Grade Route",
                PqHelpSurfaceForm.Inherit,
                "dialog.provider-routes",
                parentSurfaceId: "dialog.provider-routes",
                reason: "Row editor opened from Grade Routes; covered in the Grade Routes topic."));
            AddEntry(new PqHelpMapEntry(
                "pq.dialog.rater-row",
                "Add or Edit Rater",
                PqHelpSurfaceForm.Inherit,
                "dialog.provider-routes",
                parentSurfaceId: "dialog.provider-routes",
                reason: "Rater editor opened from Grade Routes; covered in the Grade Routes topic."));
            AddEntry(new PqHelpMapEntry(
                "pq.dialog.newspec-error",
                "Error Details",
                PqHelpSurfaceForm.Inherit,
                "dialog.new-spec",
                parentSurfaceId: "dialog.new-spec",
                reason: "Read-only capture error report opened from New Specification."));

            // Rich surface hosts inherit the owning module or overview topic.
            AddEntry(new PqHelpMapEntry(
                "surface.markdown",
                "Markdown Viewer",
                PqHelpSurfaceForm.Inherit,
                IndexTopicId,
                parentSurfaceId: IndexTopicId,
                reason: "Embedded document viewer used by context help and spec previews."));
            AddEntry(new PqHelpMapEntry(
                "surface.diff",
                "Code Diff Viewer",
                PqHelpSurfaceForm.Inherit,
                "module.code-changes",
                parentSurfaceId: "module.code-changes",
                reason: "Embedded diff viewer hosted inside Code Changes."));
            AddEntry(new PqHelpMapEntry(
                "surface.chart",
                "Telemetry Chart",
                PqHelpSurfaceForm.Inherit,
                "module.telemetry",
                parentSurfaceId: "module.telemetry",
                reason: "Embedded chart surface hosted inside Recent Passes / Telemetry."));
            AddEntry(new PqHelpMapEntry(
                "surface.image",
                "Image Preview",
                PqHelpSurfaceForm.Inherit,
                IndexTopicId,
                parentSurfaceId: IndexTopicId,
                reason: "Embedded screenshot preview surface available to modules and diagnostics."));
            AddEntry(new PqHelpMapEntry(
                "surface.terminal",
                "Terminal Surface",
                PqHelpSurfaceForm.Inherit,
                "module.terminal-deck",
                parentSurfaceId: "module.terminal-deck",
                reason: "Embedded terminal viewport hosted by Terminal Deck, Doctor, and Reports."));
        }

        private sealed class HelpMapDocument
        {
            [JsonPropertyName("schemaVersion")]
            public int SchemaVersion { get; set; }

            [JsonPropertyName("product")]
            public string Product { get; set; } = string.Empty;

            [JsonPropertyName("index")]
            public string Index { get; set; } = string.Empty;

            [JsonPropertyName("surfaces")]
            public HelpMapJsonRow[] Surfaces { get; set; } = Array.Empty<HelpMapJsonRow>();
        }

        private sealed class HelpMapJsonRow
        {
            [JsonPropertyName("id")]
            public string Id { get; set; } = string.Empty;

            [JsonPropertyName("name")]
            public string Name { get; set; } = string.Empty;

            [JsonPropertyName("form")]
            public string Form { get; set; } = string.Empty;

            [JsonPropertyName("help")]
            public string? Help { get; set; }

            [JsonPropertyName("parent")]
            public string? Parent { get; set; }

            [JsonPropertyName("anchor")]
            public string? Anchor { get; set; }

            [JsonPropertyName("reason")]
            public string? Reason { get; set; }

            [JsonPropertyName("ask")]
            public string? Ask { get; set; }
        }
    }
}
