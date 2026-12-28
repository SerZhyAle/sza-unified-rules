#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Reflection;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using PQShell.Modern.Data;
using PQShell.Modern.Dialogs;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using Sza.UiKit.About;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Modern <c>Sza.UiKit</c> PQ Doctor health check window and <see cref="ReportDialog"/> host
    /// with live ANSI-clean output (reusing <see cref="TerminalSurfaceHost"/>), non-color verdict
    /// badge, plain-language remediation hints, and copyable summary.
    /// </summary>
    public sealed class DoctorWindow : IDisposable
    {
        private readonly PqKitHost _host;
        private readonly IPortfolioDataService _dataService;
        private readonly TerminalSurfaceHost _terminal;
        private DoctorSummaryResult _lastSummary = new DoctorSummaryResult
        {
            OutcomeKind = "ready",
            VerdictBadge = "[INFO] Ready",
            Summary = "Checking registered projects.."
        };
        private bool _disposed;

        public DoctorWindow(PqKitHost host, IPortfolioDataService dataService)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _terminal = new TerminalSurfaceHost(_host, OperationalDialogIds.Doctor, "Doctor output");
        }

        public WindowSpec CreateWindowSpec()
        {
            return new WindowSpec(
                OperationalDialogIds.Doctor,
                () => "PQ Doctor - Health Check",
                () => NavTree.Single(new PageNode(
                    OperationalDialogIds.Doctor,
                    "Health Check",
                    "action.doctor")
                {
                    Purpose = "Inspect registered projects for missing files, outdated rule stamps, and catalog errors.",
                    HelpId = OperationalDialogIds.HelpDoctor,
                    Content = BuildPage
                }))
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                CloseOnEscape = true,
                DefaultWidth = 780,
                DefaultHeight = 560,
                MinWidth = 650,
                MinHeight = 450,
                PlacementKey = OperationalDialogIds.Doctor,
                ContextKey = OperationalDialogIds.Doctor,
                HelpSurface = OperationalDialogIds.HelpDoctor,
                Searchable = false,
                FirstPage = OperationalDialogIds.Doctor,
                StatusLine = () => new StatusLine
                {
                    Tone = DoctorOutcomeToTone(_lastSummary.OutcomeKind),
                    Text = $"{_lastSummary.VerdictBadge} | {_lastSummary.Summary}"
                }
            };
        }

        public ReportDialog CreateReportDialog()
        {
            return new ReportDialog(
                OperationalDialogIds.Doctor,
                "PQ Doctor - Health Check",
                "Checking all registered projects..")
            {
                Width = DialogWidth.Wide,
                LoadingText = "Running repository health checks..",
                HelpSurface = OperationalDialogIds.HelpDoctor,
                Source = async (sink, ct) =>
                {
                    PortfolioCliResult res = await _dataService.RunPqCommandAsync(new[] { "doctor", "-All" }, ct).ConfigureAwait(false);
                    string raw = CombineCliOutput(res);
                    DoctorSummaryResult summary = DoctorController.BuildSummary(raw, res.ExitCode);
                    _lastSummary = summary;

                    var summaryLines = new List<ReportLine>
                    {
                        new ReportLine("Verdict", summary.VerdictBadge) { Tone = DoctorOutcomeToTone(summary.OutcomeKind) },
                        new ReportLine("Summary", summary.Summary)
                    };
                    if (!string.IsNullOrEmpty(summary.NextStep))
                    {
                        summaryLines.Add(new ReportLine("Next step", summary.NextStep));
                    }
                    sink.Add(new ReportSection("Result", summaryLines.ToArray()));
                    sink.Add(new ReportSection("Output", new[]
                    {
                        new ReportLine("Report", summary.CleanReportText) { LabelAbove = true }
                    }));
                },
                CopyText = () => _lastSummary.CopyableSummary + Environment.NewLine + Environment.NewLine + _lastSummary.CleanReportText,
                CopiedLine = "Report copied to clipboard.",
                CopyFailedLine = "Could not copy report."
            };
        }

        private CustomPage BuildPage()
        {
            CustomPage page = _terminal.BuildPage();
            page.Commands = new[]
            {
                new KitCommand("doctor.rerun", "Re-run Doctor", async ctx =>
                {
                    await RunDoctorAsync(ctx.Session).ConfigureAwait(true);
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    Shortcut = "F5",
                    Rank = CommandRank.Primary
                },
                new KitCommand("doctor.copy-summary", "Copy summary", ctx =>
                {
                    CopyToClipboard(_lastSummary.CopyableSummary, "Summary copied to clipboard.", ctx.Session);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.copy",
                    Place = CommandPlace.Bar
                },
                new KitCommand("doctor.copy-full", "Copy report", ctx =>
                {
                    CopyToClipboard(_lastSummary.CleanReportText, "Report copied to clipboard.", ctx.Session);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.copy",
                    Place = CommandPlace.More
                }
            };
            _ = RunDoctorAsync(session: null);
            return page;
        }

        private async Task RunDoctorAsync(IPageSession? session)
        {
            _terminal.Clear();
            _terminal.AppendOutput("Running repository health checks.. Please wait.", TerminalSurfaceTone.Info);
            PortfolioCliResult res = await _dataService.RunPqCommandAsync(new[] { "doctor", "-All" }).ConfigureAwait(true);
            DoctorSummaryResult summary = DoctorController.BuildSummary(CombineCliOutput(res), res.ExitCode);
            _lastSummary = summary;

            _terminal.Clear();
            _terminal.AppendOutput(summary.VerdictBadge + " - " + summary.Summary, KindToTerminalTone(summary.OutcomeKind));
            if (!string.IsNullOrEmpty(summary.NextStep))
            {
                _terminal.AppendOutput("Next step: " + summary.NextStep, TerminalSurfaceTone.Info);
            }
            _terminal.AppendOutput(string.Empty, TerminalSurfaceTone.Neutral);
            foreach (DoctorLineItem line in summary.Lines)
            {
                _terminal.AppendOutput(line.Text, KindToTerminalTone(line.Kind));
            }
            _terminal.ScrollToEnd();
            session?.SetStatus($"{summary.VerdictBadge} | {summary.Summary}", DoctorOutcomeToTone(summary.OutcomeKind));
        }

        private static string CombineCliOutput(PortfolioCliResult res)
        {
            string raw = res.Output ?? string.Empty;
            if (!string.IsNullOrWhiteSpace(res.ErrorOutput))
            {
                raw += (raw.Length > 0 ? Environment.NewLine : string.Empty) + "[stderr]" + Environment.NewLine + res.ErrorOutput;
            }
            return raw;
        }

        private static Tone DoctorOutcomeToTone(string outcomeKind)
        {
            return outcomeKind switch
            {
                "fail" => Tone.Danger,
                "warn" => Tone.Warning,
                "pass" => Tone.Ok,
                _ => Tone.Neutral
            };
        }

        private static TerminalSurfaceTone KindToTerminalTone(string kind)
        {
            return kind switch
            {
                "fail" => TerminalSurfaceTone.Danger,
                "warn" => TerminalSurfaceTone.Warning,
                "pass" => TerminalSurfaceTone.Success,
                "info" => TerminalSurfaceTone.Info,
                _ => TerminalSurfaceTone.Neutral
            };
        }

        private static void CopyToClipboard(string text, string okMsg, IPageSession session)
        {
            if (string.IsNullOrEmpty(text)) return;
            try
            {
                Clipboard.SetText(text);
                session.Notify(okMsg, Tone.Ok);
            }
            catch (Exception ex)
            {
                session.Notify($"Could not copy to clipboard: {ex.Message}", Tone.Danger);
            }
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _terminal.Dispose();
        }
    }

    /// <summary>
    /// Modern <c>Sza.UiKit</c> window and <see cref="ReportDialog"/> host for Daily Activity Report,
    /// Open Problems, and Dry-Run Preview with severity-styled output and plain-language next steps.
    /// </summary>
    public sealed class ReportsWindow : IDisposable
    {
        private readonly PqKitHost _host;
        private readonly IPortfolioDataService _dataService;
        private readonly ReportViewKind _kind;
        private readonly TerminalSurfaceHost _terminal;
        private StructuredReportResult _lastReport;
        private bool _disposed;

        public ReportsWindow(PqKitHost host, IPortfolioDataService dataService, ReportViewKind kind)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _kind = kind;
            string windowId = ReportsController.GetWindowId(kind);
            _terminal = new TerminalSurfaceHost(_host, windowId, ReportsController.GetViewTitle(kind));
            _lastReport = new StructuredReportResult
            {
                Kind = kind,
                Title = ReportsController.GetViewTitle(kind),
                OutcomeKind = "ready",
                VerdictBadge = "[INFO] Loading..",
                Summary = "Preparing report.."
            };
        }

        public ReportViewKind Kind => _kind;

        public WindowSpec CreateWindowSpec()
        {
            string windowId = ReportsController.GetWindowId(_kind);
            string title = ReportsController.GetViewTitle(_kind);
            string helpTopic = ReportsController.GetHelpTopicKey(_kind);

            return new WindowSpec(
                windowId,
                () => title,
                () => NavTree.Single(new PageNode(windowId, title, "action.report")
                {
                    Purpose = title,
                    HelpId = helpTopic,
                    Content = BuildPage
                }))
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                CloseOnEscape = true,
                DefaultWidth = 860,
                DefaultHeight = 620,
                MinWidth = 680,
                MinHeight = 460,
                PlacementKey = windowId,
                ContextKey = windowId,
                HelpSurface = helpTopic,
                Searchable = false,
                FirstPage = windowId,
                StatusLine = () => new StatusLine
                {
                    Tone = OutcomeToTone(_lastReport.OutcomeKind),
                    Text = $"{_lastReport.VerdictBadge} | {_lastReport.Summary}"
                }
            };
        }

        public ReportDialog CreateReportDialog()
        {
            string windowId = ReportsController.GetWindowId(_kind);
            string title = ReportsController.GetViewTitle(_kind);

            return new ReportDialog(windowId, title, "Loading report..")
            {
                Width = DialogWidth.Wide,
                LoadingText = "Loading report data..",
                HelpSurface = ReportsController.GetHelpTopicKey(_kind),
                Source = async (sink, ct) =>
                {
                    PortfolioCliResult res = await _dataService.RunPqCommandAsync(ReportsController.GetCliArguments(_kind), ct).ConfigureAwait(false);
                    StructuredReportResult report = ReportsController.BuildReport(_kind, CombineCliOutput(res), res.ExitCode);
                    _lastReport = report;

                    var headerLines = new List<ReportLine>
                    {
                        new ReportLine("Verdict", report.VerdictBadge) { Tone = OutcomeToTone(report.OutcomeKind) },
                        new ReportLine("Summary", report.Summary)
                    };
                    if (!string.IsNullOrEmpty(report.NextStep))
                    {
                        headerLines.Add(new ReportLine("Next step", report.NextStep));
                    }
                    sink.Add(new ReportSection("Overview", headerLines.ToArray()));
                    sink.Add(new ReportSection("Details", new[]
                    {
                        new ReportLine("Output", report.CopyableText) { LabelAbove = true }
                    }));
                },
                CopyText = () => _lastReport.CopyableText,
                CopiedLine = "Copied to clipboard.",
                CopyFailedLine = "Could not copy report."
            };
        }

        private CustomPage BuildPage()
        {
            CustomPage page = _terminal.BuildPage();
            page.Commands = new[]
            {
                new KitCommand("report.refresh", "Refresh", async ctx =>
                {
                    await LoadReportAsync(ctx.Session).ConfigureAwait(true);
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    Shortcut = "F5"
                },
                new KitCommand("report.copy", "Copy", ctx =>
                {
                    if (!string.IsNullOrEmpty(_lastReport.CopyableText))
                    {
                        try
                        {
                            Clipboard.SetText(_lastReport.CopyableText);
                            ctx.Session.Notify("Copied to clipboard.", Tone.Ok);
                        }
                        catch (Exception ex)
                        {
                            ctx.Session.Notify($"Could not copy to clipboard: {ex.Message}", Tone.Danger);
                        }
                    }
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.copy",
                    Place = CommandPlace.Bar
                }
            };
            _ = LoadReportAsync(session: null);
            return page;
        }

        private async Task LoadReportAsync(IPageSession? session)
        {
            _terminal.Clear();
            _terminal.AppendOutput("Loading.. Please wait.", TerminalSurfaceTone.Info);
            PortfolioCliResult res = await _dataService.RunPqCommandAsync(ReportsController.GetCliArguments(_kind)).ConfigureAwait(true);
            StructuredReportResult report = ReportsController.BuildReport(_kind, CombineCliOutput(res), res.ExitCode);
            _lastReport = report;

            _terminal.Clear();
            _terminal.AppendOutput($"{report.VerdictBadge} - {report.Summary}", RoleToTerminalTone(OutcomeToRole(report.OutcomeKind)));
            if (!string.IsNullOrEmpty(report.NextStep))
            {
                _terminal.AppendOutput(report.NextStep, TerminalSurfaceTone.Info);
            }
            _terminal.AppendOutput(string.Empty, TerminalSurfaceTone.Neutral);
            foreach (ReportStyledLine line in report.Lines)
            {
                _terminal.AppendOutput(line.Text, RoleToTerminalTone(line.PaletteRole));
            }
            session?.SetStatus($"{report.VerdictBadge} | {report.Summary}", OutcomeToTone(report.OutcomeKind));
        }

        private static string CombineCliOutput(PortfolioCliResult res)
        {
            string raw = res.Output ?? string.Empty;
            if (!string.IsNullOrWhiteSpace(res.ErrorOutput))
            {
                raw += (raw.Length > 0 ? Environment.NewLine : string.Empty) + "[stderr]" + Environment.NewLine + res.ErrorOutput;
            }
            return raw;
        }

        private static Tone OutcomeToTone(string outcomeKind)
        {
            return outcomeKind switch
            {
                "fail" => Tone.Danger,
                "warn" => Tone.Warning,
                "pass" => Tone.Ok,
                _ => Tone.Neutral
            };
        }

        private static string OutcomeToRole(string outcomeKind)
        {
            return outcomeKind switch
            {
                "fail" => "DangerInk",
                "warn" => "WarningInk",
                "pass" => "SuccessInk",
                _ => "InfoInk"
            };
        }

        private static TerminalSurfaceTone RoleToTerminalTone(string paletteRole)
        {
            return paletteRole switch
            {
                "DangerInk" => TerminalSurfaceTone.Danger,
                "WarningInk" => TerminalSurfaceTone.Warning,
                "SuccessInk" => TerminalSurfaceTone.Success,
                "InfoInk" => TerminalSurfaceTone.Info,
                _ => TerminalSurfaceTone.Neutral
            };
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _terminal.Dispose();
        }
    }

    /// <summary>
    /// Modern <c>Sza.UiKit</c> About dialog conforming to <c>ABOUT-PAGE</c> rules 1-5: version read
    /// from <c>CANON_VERSION</c>, author block above other links, conditional local guide, and zero
    /// network calls on open.
    /// </summary>
    public static class AboutDialog
    {
        public static AboutDialogSnapshot BuildCurrentSnapshot(string? canonRootOverride = null, string? guidePathOverride = null)
        {
            string? infoVersion = typeof(AboutDialog).Assembly
                .GetCustomAttribute<AssemblyInformationalVersionAttribute>()
                ?.InformationalVersion;
            return AboutDialogModel.BuildSnapshot(infoVersion, canonRootOverride, guidePathOverride);
        }

        public static ReportDialog CreateReportDialog(string? canonRootOverride = null, string? guidePathOverride = null)
        {
            AboutDialogSnapshot snap = BuildCurrentSnapshot(canonRootOverride, guidePathOverride);
            var linkCommands = snap.Links
                .Select(link => new KitCommand(
                    link.Id,
                    link.Caption,
                    ctx =>
                    {
                        string? err = OpenTarget(link.Target);
                        if (err != null)
                        {
                            ctx.Session.Notify(err, Tone.Warning);
                        }
                        return Task.CompletedTask;
                    })
                {
                    Glyph = link.IsLocalFile ? "app.help" : "nav.open-external",
                    Place = CommandPlace.Bar
                })
                .ToArray();

            var reportLines = new List<ReportLine>
            {
                new ReportLine("Version", snap.Version),
                new ReportLine("Build", snap.BuildStamp)
            };
            if (snap.IsStale && !string.IsNullOrWhiteSpace(snap.FreshnessNote))
            {
                reportLines.Add(new ReportLine("Source status", snap.FreshnessNote));
            }
            reportLines.Add(new ReportLine("Author", AboutDialogModel.AuthorName));
            reportLines.Add(new ReportLine("Website", AboutDialogModel.AuthorSiteUrl) { LeftToRight = true });

            return new ReportDialog(
                OperationalDialogIds.About,
                "About PQ Control Panel",
                snap.Description)
            {
                Width = DialogWidth.Narrow,
                Modal = true,
                HelpSurface = OperationalDialogIds.HelpAbout,
                Sections = new[]
                {
                    new ReportSection(snap.Title, reportLines.ToArray())
                },
                Commands = linkCommands,
                CopyText = () => $"{snap.Title} {snap.Version} (build {snap.BuildStamp}){Environment.NewLine}{snap.AuthorLine} - {AboutDialogModel.AuthorSiteUrl}",
                CopiedLine = "Copied version details.",
                CopyFailedLine = "Could not copy version details."
            };
        }

        public static KitAboutModel BuildKitAboutModel(AboutDialogSnapshot snap, Action<string>? onOpenError = null)
        {
            if (snap == null)
            {
                throw new ArgumentNullException(nameof(snap));
            }

            var helpLinks = new List<KitAboutLink>();
            foreach (AboutLinkItem link in snap.Links)
            {
                if (string.Equals(link.Id, "about.author-site", StringComparison.Ordinal)
                    || string.Equals(link.Id, "about.program-page", StringComparison.Ordinal))
                {
                    continue;
                }
                helpLinks.Add(new KitAboutLink(link.Caption, link.Target, link.Id));
            }

            string buildNote = snap.IsStale && !string.IsNullOrWhiteSpace(snap.FreshnessNote)
                ? $"{snap.BuildStamp} - {snap.FreshnessNote}"
                : snap.BuildStamp;

            return new KitAboutModel
            {
                ProductName = snap.Title,
                Description = snap.Description,
                Version = snap.Version,
                AuthorName = AboutDialogModel.AuthorName,
                AuthorUrl = AboutDialogModel.AuthorSiteUrl,
                UpdatesNote = buildNote,
                Labels = new KitAboutLabels
                {
                    About = "About",
                    Version = "Version",
                    Author = "Author",
                    Updates = snap.IsStale ? "Build (stale)" : "Build",
                    Links = "Links"
                },
                WebsiteLink = new KitAboutLink("Program page", AboutDialogModel.ProgramPageUrl, "about.program-page"),
                HelpLinks = helpLinks.ToArray(),
                OpenLink = link =>
                {
                    string? err = OpenTarget(link.Address);
                    if (err != null)
                    {
                        onOpenError?.Invoke(err);
                    }
                }
            };
        }

        public static WindowSpec CreateWindowSpec(string? canonRootOverride = null, string? guidePathOverride = null)
        {
            AboutDialogSnapshot snap = BuildCurrentSnapshot(canonRootOverride, guidePathOverride);
            return new WindowSpec(
                OperationalDialogIds.About,
                () => "About PQ Control Panel",
                () => NavTree.Single(new PageNode(
                    OperationalDialogIds.About,
                    "About",
                    "app.info")
                {
                    HelpId = OperationalDialogIds.HelpAbout,
                    Content = () => BuildAboutCustomPage(snap)
                }))
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                CloseOnEscape = true,
                DefaultWidth = 520,
                DefaultHeight = 460,
                MinWidth = 400,
                MinHeight = 320,
                PlacementKey = OperationalDialogIds.About,
                ContextKey = OperationalDialogIds.About,
                HelpSurface = OperationalDialogIds.HelpAbout,
                Searchable = false,
                FirstPage = OperationalDialogIds.About
            };
        }

        private static CustomPage BuildAboutCustomPage(AboutDialogSnapshot snap)
        {
            IPageSession? activeSession = null;
            KitAboutModel model = BuildKitAboutModel(
                snap,
                err => activeSession?.Notify(err, Tone.Warning));
            CustomPage basePage = KitAboutView.CreateCustomPage(model);
            Func<IPageSession, FrameworkElement>? baseCreate = basePage.Create;
            return new CustomPage
            {
                Create = session =>
                {
                    activeSession = session;
                    return baseCreate != null ? baseCreate(session) : new KitAboutView(model);
                },
                Commands = new[]
                {
                    new KitCommand("about.copy", "Copy", ctx =>
                    {
                        try
                        {
                            Clipboard.SetText($"{snap.Title} {snap.Version} (build {snap.BuildStamp}){Environment.NewLine}{snap.AuthorLine} - {AboutDialogModel.AuthorSiteUrl}");
                            ctx.Session.Notify("Copied version details.", Tone.Ok);
                        }
                        catch (Exception ex)
                        {
                            ctx.Session.Notify($"Could not copy version details: {ex.Message}", Tone.Warning);
                        }
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = "action.copy",
                        Place = CommandPlace.Bar
                    }
                }
            };
        }

        private static string? OpenTarget(string target)
        {
            try
            {
                Process.Start(new ProcessStartInfo { FileName = target, UseShellExecute = true })?.Dispose();
                return null;
            }
            catch (Exception ex)
            {
                return $"Cannot open {target}: {ex.Message}";
            }
        }
    }
}
