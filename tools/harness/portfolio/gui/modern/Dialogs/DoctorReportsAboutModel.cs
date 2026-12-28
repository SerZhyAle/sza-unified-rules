#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using PQShell.Modern.Data;

namespace PQShell.Modern.Dialogs
{
    public sealed class DoctorLineItem
    {
        public string Text { get; }
        public string Kind { get; }
        public string CuePrefix { get; }
        public string PaletteRole { get; }

        public DoctorLineItem(string text, string kind, string cuePrefix, string paletteRole)
        {
            Text = text;
            Kind = kind;
            CuePrefix = cuePrefix;
            PaletteRole = paletteRole;
        }
    }

    public sealed class DoctorSummaryResult
    {
        public string OutcomeKind { get; set; } = "pass";
        public string VerdictBadge { get; set; } = "[PASS] All checks clean";
        public string Summary { get; set; } = string.Empty;
        public string NextStep { get; set; } = string.Empty;
        public int PassCount { get; set; }
        public int WarnCount { get; set; }
        public int FailCount { get; set; }
        public string CleanReportText { get; set; } = string.Empty;
        public string CopyableSummary { get; set; } = string.Empty;
        public List<DoctorLineItem> Lines { get; set; } = new List<DoctorLineItem>();
    }

    /// <summary>
    /// Pure-.NET controller for PQ Doctor output: ANSI stripping, line classification, non-color
    /// verdict cues, plain-language remediation hints, and copyable summary formatting.
    /// </summary>
    public static class DoctorController
    {
        public static string ClassifyDoctorLine(string? line)
        {
            if (string.IsNullOrWhiteSpace(line)) return "normal";
            string trimmed = line.TrimStart();
            if (Regex.IsMatch(trimmed, @"^(FAIL\b|pq:\s+\S+\s+-|Error:|\[stderr\])", RegexOptions.CultureInvariant)) return "fail";
            if (Regex.IsMatch(trimmed, @"^WARN\b", RegexOptions.CultureInvariant)) return "warn";
            if (Regex.IsMatch(trimmed, @"^PASS\b", RegexOptions.CultureInvariant)) return "pass";
            if (Regex.IsMatch(trimmed, @"^(NOTE\b|#|===|pq doctor:)", RegexOptions.CultureInvariant)) return "info";
            return "normal";
        }

        public static string GetLineCuePrefix(string kind)
        {
            return kind switch
            {
                "fail" => "[FAIL]",
                "warn" => "[WARN]",
                "pass" => "[PASS]",
                "info" => "[INFO]",
                _ => string.Empty
            };
        }

        public static string GetLinePaletteRole(string kind)
        {
            return kind switch
            {
                "fail" => "DangerInk",
                "warn" => "WarningInk",
                "pass" => "SuccessInk",
                "info" => "InfoInk",
                _ => "TextPrimary"
            };
        }

        public static DoctorSummaryResult BuildSummary(string? rawReport, int exitCode)
        {
            string clean = FilePortfolioDataService.StripAnsi(rawReport ?? string.Empty);
            string[] rawLines = clean.Split(new[] { "\r\n", "\n", "\r" }, StringSplitOptions.None);
            var issues = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var items = new List<DoctorLineItem>(rawLines.Length);
            int passCount = 0;
            int warnCount = 0;
            int failCount = 0;

            foreach (string line in rawLines)
            {
                string kind = ClassifyDoctorLine(line);
                items.Add(new DoctorLineItem(line, kind, GetLineCuePrefix(kind), GetLinePaletteRole(kind)));
                switch (kind)
                {
                    case "pass":
                        passCount++;
                        break;
                    case "warn":
                        warnCount++;
                        Match mw = Regex.Match(line.TrimStart(), @"^WARN\s+\S+\s+([a-z0-9-]+)\b", RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);
                        if (mw.Success) issues.Add(mw.Groups[1].Value);
                        if (Regex.IsMatch(line.TrimStart(), @"^WARN\s+pqshell\b", RegexOptions.CultureInvariant | RegexOptions.IgnoreCase))
                        {
                            issues.Add("pqshell");
                        }
                        break;
                    case "fail":
                        failCount++;
                        Match mf = Regex.Match(line.TrimStart(), @"^FAIL\s+\S+\s+([a-z0-9-]+)\b", RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);
                        if (mf.Success) issues.Add(mf.Groups[1].Value);
                        break;
                }
            }

            string outcomeKind;
            string verdictBadge;
            if (exitCode != 0 || failCount > 0)
            {
                outcomeKind = "fail";
                verdictBadge = "[FAIL] Issues detected";
            }
            else if (warnCount > 0)
            {
                outcomeKind = "warn";
                verdictBadge = "[WARN] Warnings reported";
            }
            else
            {
                outcomeKind = "pass";
                verdictBadge = "[PASS] All checks clean";
            }

            string summary;
            if (exitCode != 0 && failCount == 0)
            {
                summary = $"Health check failed (exit {exitCode}). Review the details below.";
            }
            else if (failCount > 0 && warnCount > 0)
            {
                summary = $"{failCount} failure(s), {warnCount} warning(s), and {passCount} passed check(s) found.";
            }
            else if (failCount > 0)
            {
                summary = $"{failCount} failure(s) and {passCount} passed check(s) found. Fix the failures before starting automated runs.";
            }
            else if (warnCount > 0)
            {
                summary = $"{warnCount} warning(s) and {passCount} passed check(s) found. Projects can run, but review the notes below.";
            }
            else
            {
                summary = $"All {passCount} check(s) passed. Every registered project looks healthy.";
            }

            string nextStep = string.Empty;
            if (failCount > 0 || warnCount > 0 || exitCode != 0)
            {
                var hints = new List<string>();
                if (issues.Contains("stamp"))
                    hints.Add("Outdated or missing rules stamp: open the affected project and run /adopt-canon to refresh its rules.");
                if (issues.Contains("path"))
                    hints.Add("Missing project folder: verify the folder exists or update its registration.");
                if (issues.Contains("profile"))
                    hints.Add("Missing or invalid profile file: check .sza-profile.json in the affected project.");
                if (issues.Contains("ledger"))
                    hints.Add("Catalog validation failed: run spec_catalog/validate.ps1 in the affected project and fix reported errors.");
                if (issues.Contains("spec-homes"))
                    hints.Add("Misplaced closed ticket files: run spec_catalog/reconcile-spec-homes.ps1 -Apply in the affected project.");
                if (issues.Contains("trust"))
                    hints.Add("Workspace not yet trusted: open the project folder in Claude Code once and accept the trust dialog.");
                if (issues.Contains("launcher"))
                    hints.Add("Missing queue launcher: run task-flow-init in the affected project.");
                if (issues.Contains("complexity"))
                    hints.Add("Missing ticket difficulty grade: review the listed tickets and add a Complexity line.");
                if (issues.Contains("block-external"))
                    hints.Add("Owner action parked as external: move the listed tickets to BlockQuestions with a DO: action.");
                if (issues.Contains("agent-model"))
                    hints.Add("Unpinned subagent model: specify an explicit model tier in the listed .claude/agents files.");
                if (issues.Contains("pqshell"))
                    hints.Add("Installed PQShell panel is older than its source: run modern/build.ps1 publish -Configuration Release (or build.ps1 publish for legacy).");
                if (hints.Count == 0)
                    hints.Add("Review the highlighted WARN or FAIL lines below for project-specific details.");

                nextStep = string.Join(" ", hints.Take(2));
                if (hints.Count > 2)
                {
                    nextStep += $" (+{hints.Count - 2} more hint(s) in the report below.)";
                }
            }

            var copySb = new StringBuilder();
            copySb.AppendLine(verdictBadge);
            copySb.AppendLine(summary);
            if (nextStep.Length > 0)
            {
                copySb.AppendLine("Next step: " + nextStep);
            }

            return new DoctorSummaryResult
            {
                OutcomeKind = outcomeKind,
                VerdictBadge = verdictBadge,
                Summary = summary,
                NextStep = nextStep,
                PassCount = passCount,
                WarnCount = warnCount,
                FailCount = failCount,
                CleanReportText = clean,
                CopyableSummary = copySb.ToString().TrimEnd(),
                Lines = items
            };
        }
    }

    public enum ReportViewKind
    {
        DailyReport = 0,
        OpenProblems = 1,
        DryRunPreview = 2
    }

    public sealed class ParsedReportFinding
    {
        public string Fid { get; set; } = string.Empty;
        public string Severity { get; set; } = string.Empty;
        public string Target { get; set; } = string.Empty;
        public string Details { get; set; } = string.Empty;
        public string Value { get; set; } = string.Empty;
        public string Threshold { get; set; } = string.Empty;
        public string Evidence { get; set; } = string.Empty;
    }

    public sealed class FindingExplanation
    {
        public string Title { get; }
        public string Explanation { get; }
        public string NextStep { get; }

        public FindingExplanation(string title, string explanation, string nextStep)
        {
            Title = title;
            Explanation = explanation;
            NextStep = nextStep;
        }
    }

    public sealed class ReportStyledLine
    {
        public string Text { get; }
        public string CuePrefix { get; }
        public string PaletteRole { get; }
        public bool Bold { get; }

        public ReportStyledLine(string text, string cuePrefix, string paletteRole, bool bold = false)
        {
            Text = text;
            CuePrefix = cuePrefix;
            PaletteRole = paletteRole;
            Bold = bold;
        }
    }

    public sealed class StructuredReportResult
    {
        public ReportViewKind Kind { get; set; }
        public string Title { get; set; } = string.Empty;
        public string OutcomeKind { get; set; } = "pass";
        public string VerdictBadge { get; set; } = string.Empty;
        public string Summary { get; set; } = string.Empty;
        public string NextStep { get; set; } = string.Empty;
        public int HighCount { get; set; }
        public int WarningCount { get; set; }
        public string CopyableText { get; set; } = string.Empty;
        public List<ReportStyledLine> Lines { get; set; } = new List<ReportStyledLine>();
    }

    /// <summary>
    /// Pure-.NET controller for Daily Report, Open Problems, and Dry-Run Preview views with
    /// severity styling using valid <c>Sza.UiKit</c> palette role names and non-color cues.
    /// </summary>
    public static class ReportsController
    {
        public static string[] GetCliArguments(ReportViewKind kind)
        {
            return kind switch
            {
                ReportViewKind.DailyReport => new[] { "report", "-Days", "1" },
                ReportViewKind.OpenProblems => new[] { "problems" },
                _ => new[] { "dry-run" }
            };
        }

        public static string GetViewTitle(ReportViewKind kind)
        {
            return kind switch
            {
                ReportViewKind.DailyReport => "Daily Activity Report (Last 24 Hours)",
                ReportViewKind.OpenProblems => "Open Problems (Last 7 Days)",
                _ => "Execution Plan Preview"
            };
        }

        public static string GetWindowId(ReportViewKind kind)
        {
            return kind switch
            {
                ReportViewKind.DailyReport => OperationalDialogIds.DailyReport,
                ReportViewKind.OpenProblems => OperationalDialogIds.OpenProblems,
                _ => OperationalDialogIds.DryRunPreview
            };
        }

        public static string GetHelpTopicKey(ReportViewKind kind)
        {
            return kind switch
            {
                ReportViewKind.DailyReport => OperationalDialogIds.HelpDailyReport,
                ReportViewKind.OpenProblems => OperationalDialogIds.HelpOpenProblems,
                _ => OperationalDialogIds.HelpDryRunPreview
            };
        }

        public static FindingExplanation DescribeFinding(string? findingId)
        {
            return (findingId ?? string.Empty).Trim().ToUpperInvariant() switch
            {
                "PQ-DATA01" => new FindingExplanation(
                    "Event log or runner error",
                    "The runner recorded an error, a gap, or an unreadable line in its activity log.",
                    "Open the matching worker log or Doctor report to see what failed, then check disk access and CLI setup."),
                "PQ-RACE01" => new FindingExplanation(
                    "Two workers claimed the same ticket",
                    "A worker lost its lock because another session or worker picked up the same ticket.",
                    "Check Active Workers for duplicate processes and verify each worker runs with its own session lease."),
                "PQ-THRASH01" => new FindingExplanation(
                    "Ticket repeated without progress",
                    "A ticket was tried repeatedly without moving forward and may have been held back by the runner.",
                    "Open the ticket spec to clarify missing instructions or split it into smaller steps, then run it again."),
                "PQ-LIMIT01" => new FindingExplanation(
                    "Provider pause ran longer than expected",
                    "An estimated rate-limit hold stayed active past the safety cap.",
                    "Open Providers to check the provider quota and clear any stale hold if the limit has reset."),
                "PQ-RES03" => new FindingExplanation(
                    "Long wait for build or emulator slot",
                    "A ticket waited 30 minutes or more for a shared build or emulator resource.",
                    "Check whether another worker or app is holding a build or emulator lease, or lower concurrent workers."),
                "PQ-XREPO01" => new FindingExplanation(
                    "Circular blocker across projects",
                    "Two or more tickets in different projects are waiting on each other in a loop.",
                    "Open the affected ticket specs and remove the circular blocker link so one ticket can proceed."),
                "PQ-COST02" => new FindingExplanation(
                    "Light tickets taking too many passes",
                    "A high share of tickets marked light required three or more passes to finish.",
                    "Review recent light tickets in the report and raise their complexity grade or adjust provider routes."),
                "PQ-ADOPT01" => new FindingExplanation(
                    "Project success rate trails portfolio",
                    "One project finishes cleanly noticeably less often than the rest of the portfolio.",
                    "Run Doctor for that project and review its recent failed passes to spot recurring setup or rule issues."),
                "PQ-SAFE02" => new FindingExplanation(
                    "Daily limit of robot-filed tickets hit",
                    "Automatic ticket creation reached its configured daily safety cap.",
                    "Review newly filed Draft tickets to make sure there is no loop, then adjust the cap only if needed."),
                "STALE HOLD" => new FindingExplanation(
                    "Outdated project hold",
                    "A project is held for missing a ticket queue, but that queue now exists.",
                    "Select the project and click Release if no other reason keeps it on hold."),
                "PHONE INBOX" => new FindingExplanation(
                    "Phone inbox packet needs attention",
                    "A packet in the phone inbox is waiting too long, unreadable, or names an unknown project.",
                    "Check the packet in the inbox folder, register any missing project, or inspect the inbox watcher."),
                _ => new FindingExplanation(
                    "Reported finding",
                    "The portfolio analyzer flagged an item that may need operator review.",
                    "Review the details below and check Doctor or the affected project log.")
            };
        }

        public static ParsedReportFinding? ParseFindingLine(string? line)
        {
            if (string.IsNullOrWhiteSpace(line)) return null;
            Match m = Regex.Match(
                line.Trim(),
                @"^(PQ-[A-Z0-9]+)\s+\[(high|medium|low)\]\s*->\s*([^:]+):\s*(.+)$",
                RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);
            if (!m.Success) return null;

            var pf = new ParsedReportFinding
            {
                Fid = m.Groups[1].Value.ToUpperInvariant(),
                Severity = m.Groups[2].Value.ToLowerInvariant(),
                Target = m.Groups[3].Value.Trim(),
                Details = m.Groups[4].Value.Trim()
            };

            int evIdx = pf.Details.IndexOf("  evidence:", StringComparison.OrdinalIgnoreCase);
            if (evIdx >= 0)
            {
                pf.Evidence = pf.Details.Substring(evIdx + "  evidence:".Length).Trim();
                pf.Details = pf.Details.Substring(0, evIdx).Trim();
            }

            Match mv = Regex.Match(
                pf.Details,
                @"\s*\(value\s+([^,]+),\s*threshold\s+([^)]+)\)\s*$",
                RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);
            if (mv.Success)
            {
                pf.Value = mv.Groups[1].Value.Trim();
                pf.Threshold = mv.Groups[2].Value.Trim();
                pf.Details = pf.Details.Substring(0, mv.Index).Trim();
            }

            return pf;
        }

        public static StructuredReportResult BuildReport(ReportViewKind kind, string? rawText, int exitCode)
        {
            string clean = FilePortfolioDataService.StripAnsi(rawText ?? string.Empty);
            string[] lines = clean.Split(new[] { "\r\n", "\n", "\r" }, StringSplitOptions.None);
            var result = new StructuredReportResult
            {
                Kind = kind,
                Title = GetViewTitle(kind)
            };

            if (kind == ReportViewKind.DryRunPreview)
            {
                PopulateDryRunHeader(result, lines, exitCode);
            }
            else
            {
                PopulateFindingsHeader(result, kind, lines, exitCode);
            }

            if (exitCode != 0 && string.IsNullOrWhiteSpace(clean))
            {
                result.Lines.Add(new ReportStyledLine($"Command exited with code {exitCode}.", "[ERR]", "DangerInk", bold: true));
            }

            bool inStderr = false;
            foreach (string line in lines)
            {
                string trimmed = line.Trim();
                if (string.Equals(trimmed, "[stderr]", StringComparison.Ordinal))
                {
                    inStderr = true;
                    result.Lines.Add(new ReportStyledLine("Errors:", "[ERR]", "DangerInk", bold: true));
                    continue;
                }
                if (inStderr)
                {
                    if (trimmed.Length > 0)
                    {
                        result.Lines.Add(new ReportStyledLine(line, "[ERR]", "DangerInk"));
                    }
                    continue;
                }

                if (kind == ReportViewKind.DryRunPreview)
                {
                    AppendDryRunLine(result.Lines, line, trimmed);
                    continue;
                }

                ParsedReportFinding? pf = ParseFindingLine(line);
                if (pf != null)
                {
                    string indent = line.StartsWith("  ", StringComparison.Ordinal) ? "  " : string.Empty;
                    AppendFindingBlock(result.Lines, pf, indent);
                    continue;
                }

                if (trimmed.StartsWith("stale hold:", StringComparison.OrdinalIgnoreCase))
                {
                    AppendSpecialNoticeBlock(result.Lines, "STALE HOLD", line);
                    continue;
                }
                if (trimmed.StartsWith("phone inbox:", StringComparison.OrdinalIgnoreCase))
                {
                    AppendSpecialNoticeBlock(result.Lines, "PHONE INBOX", line);
                    continue;
                }

                if (trimmed.Length == 0)
                {
                    result.Lines.Add(new ReportStyledLine(string.Empty, string.Empty, "TextPrimary"));
                }
                else if (trimmed.StartsWith("pq report -", StringComparison.OrdinalIgnoreCase))
                {
                    result.Lines.Add(new ReportStyledLine(trimmed, "[INFO]", "InfoInk", bold: true));
                }
                else if (string.Equals(trimmed, "findings: none", StringComparison.Ordinal)
                    || trimmed.StartsWith("no open findings", StringComparison.OrdinalIgnoreCase))
                {
                    result.Lines.Add(new ReportStyledLine(trimmed, "[OK]", "SuccessInk", bold: true));
                }
                else if (trimmed.EndsWith(":", StringComparison.Ordinal) && !line.StartsWith("    ", StringComparison.Ordinal))
                {
                    result.Lines.Add(new ReportStyledLine(line, string.Empty, "InfoInk", bold: true));
                }
                else
                {
                    result.Lines.Add(new ReportStyledLine(line, string.Empty, "TextPrimary"));
                }
            }

            result.CopyableText = string.Join(
                Environment.NewLine,
                result.Lines.Select(l => l.Text));
            return result;
        }

        private static void PopulateFindingsHeader(StructuredReportResult result, ReportViewKind kind, string[] lines, int exitCode)
        {
            int highCount = 0;
            int warnCount = 0;
            int extraCount = 0;
            string passHeadline = string.Empty;

            foreach (string line in lines)
            {
                string trimmed = line.Trim();
                if (kind == ReportViewKind.DailyReport && passHeadline.Length == 0
                    && (trimmed.StartsWith("passes ", StringComparison.OrdinalIgnoreCase)
                        || trimmed.StartsWith("no passes ", StringComparison.OrdinalIgnoreCase)))
                {
                    passHeadline = trimmed;
                }

                ParsedReportFinding? pf = ParseFindingLine(line);
                if (pf != null)
                {
                    if (string.Equals(pf.Severity, "high", StringComparison.Ordinal)) highCount++;
                    else warnCount++;
                }
                else if (trimmed.StartsWith("stale hold:", StringComparison.OrdinalIgnoreCase)
                    || trimmed.StartsWith("phone inbox:", StringComparison.OrdinalIgnoreCase))
                {
                    extraCount++;
                }
            }

            result.HighCount = highCount;
            result.WarningCount = warnCount + extraCount;
            int totalIssues = highCount + warnCount + extraCount;

            if (exitCode != 0)
            {
                result.OutcomeKind = "fail";
                result.VerdictBadge = $"[ERR] Exit {exitCode}";
                result.Summary = "Could not load the view cleanly. Review the output below.";
                result.NextStep = "Next step: click Refresh, or run Doctor to check the portfolio setup.";
            }
            else if (highCount > 0)
            {
                result.OutcomeKind = "fail";
                result.VerdictBadge = $"[HIGH] {highCount} high, {warnCount + extraCount} other";
                result.Summary = passHeadline.Length > 0
                    ? $"{passHeadline}. {totalIssues} finding(s) need attention ({highCount} high severity)."
                    : $"{totalIssues} open problem(s) found ({highCount} high severity).";
                result.NextStep = "Next step: address high-severity items first using the plain-language hints below.";
            }
            else if (totalIssues > 0)
            {
                result.OutcomeKind = "warn";
                result.VerdictBadge = $"[WARN] {totalIssues} warning(s)";
                result.Summary = passHeadline.Length > 0
                    ? $"{passHeadline}. {totalIssues} warning(s) reported."
                    : $"{totalIssues} open warning(s) found in the last 7 days.";
                result.NextStep = "Next step: review each suggested action below; no high-severity errors were reported.";
            }
            else
            {
                result.OutcomeKind = "pass";
                result.VerdictBadge = "[OK] Clean: No open findings";
                result.Summary = passHeadline.Length > 0
                    ? $"{passHeadline}. No open findings were reported."
                    : "No open problems were found in the last 7 days.";
                result.NextStep = string.Empty;
            }
        }

        private static void PopulateDryRunHeader(StructuredReportResult result, string[] lines, int exitCode)
        {
            string headerLine = string.Empty;
            var plannedSlots = new List<string>();
            int candidateCount = 0;
            int skippedCount = 0;

            foreach (string line in lines)
            {
                string trimmed = line.Trim();
                if (trimmed.Length == 0) continue;
                if (headerLine.Length == 0 && trimmed.StartsWith("pq dry-run:", StringComparison.OrdinalIgnoreCase))
                {
                    headerLine = trimmed.Substring("pq dry-run:".Length).Trim();
                }
                else if (Regex.IsMatch(trimmed, @"^slot\s+\d+:", RegexOptions.CultureInvariant | RegexOptions.IgnoreCase))
                {
                    plannedSlots.Add(trimmed);
                }
                else if (Regex.IsMatch(trimmed, @"^\d+\.\s+", RegexOptions.CultureInvariant))
                {
                    candidateCount++;
                }
                else if (trimmed.StartsWith("skip ", StringComparison.OrdinalIgnoreCase)
                    || trimmed.StartsWith("held ", StringComparison.OrdinalIgnoreCase))
                {
                    skippedCount++;
                }
            }

            if (exitCode != 0)
            {
                result.OutcomeKind = "fail";
                result.VerdictBadge = $"[ERR] Exit {exitCode}";
                result.Summary = "Could not build the execution plan preview. Review the output below.";
                result.NextStep = "Next step: click Refresh, or run Doctor to check the portfolio setup.";
            }
            else if (plannedSlots.Count > 0)
            {
                result.OutcomeKind = "pass";
                result.VerdictBadge = $"[OK] {plannedSlots.Count} slot(s) planned";
                string topSlots = string.Join(", ", plannedSlots.Take(3));
                result.Summary = headerLine.Length > 0
                    ? $"{headerLine}. Top slots: {topSlots}."
                    : $"Planned {plannedSlots.Count} slot(s) across {candidateCount} candidate(s). Top slots: {topSlots}.";
                result.NextStep = skippedCount > 0
                    ? $"Next step: review the ranked order from #1 below ({skippedCount} skipped or held item(s) listed at the bottom)."
                    : "Next step: review the ranked order from #1 below, or click Start Workers in the main window to begin.";
            }
            else
            {
                result.OutcomeKind = "warn";
                result.VerdictBadge = "[WARN] Nothing ready to run";
                result.Summary = headerLine.Length > 0
                    ? $"{headerLine}. No tickets are currently ready for a worker slot."
                    : "No enabled tickets are currently ready for a worker slot.";
                result.NextStep = "Next step: check skipped or held projects below, or add work via New Spec.. / Register..";
            }
        }

        private static void AppendDryRunLine(List<ReportStyledLine> target, string line, string trimmed)
        {
            if (trimmed.Length == 0)
            {
                target.Add(new ReportStyledLine(string.Empty, string.Empty, "TextPrimary"));
            }
            else if (trimmed.StartsWith("pq dry-run:", StringComparison.OrdinalIgnoreCase))
            {
                target.Add(new ReportStyledLine(trimmed, "[INFO]", "InfoInk", bold: true));
            }
            else if (Regex.IsMatch(trimmed, @"^slot\s+\d+:", RegexOptions.CultureInvariant | RegexOptions.IgnoreCase))
            {
                target.Add(new ReportStyledLine(line, "[OK]", "SuccessInk", bold: true));
            }
            else if (Regex.IsMatch(trimmed, @"^\d+\.\s+", RegexOptions.CultureInvariant))
            {
                target.Add(new ReportStyledLine(line, string.Empty, "TextPrimary", bold: true));
            }
            else if (trimmed.StartsWith("next up:", StringComparison.OrdinalIgnoreCase)
                || trimmed.StartsWith("root of the chain", StringComparison.OrdinalIgnoreCase)
                || trimmed.StartsWith("lift ", StringComparison.OrdinalIgnoreCase))
            {
                target.Add(new ReportStyledLine(line, "[INFO]", "InfoInk"));
            }
            else if (trimmed.StartsWith("skip ", StringComparison.OrdinalIgnoreCase)
                || trimmed.StartsWith("held ", StringComparison.OrdinalIgnoreCase)
                || trimmed.StartsWith("queue row ", StringComparison.OrdinalIgnoreCase)
                || trimmed.StartsWith("no enabled repositories", StringComparison.OrdinalIgnoreCase))
            {
                target.Add(new ReportStyledLine(line, "[WARN]", "WarningInk"));
            }
            else
            {
                target.Add(new ReportStyledLine(line, string.Empty, "TextPrimary"));
            }
        }

        private static void AppendFindingBlock(List<ReportStyledLine> target, ParsedReportFinding pf, string indent)
        {
            FindingExplanation desc = DescribeFinding(pf.Fid);
            bool isHigh = string.Equals(pf.Severity, "high", StringComparison.Ordinal);
            string role = isHigh ? "DangerInk" : "WarningInk";
            string cue = isHigh ? "[HIGH]" : "[WARN]";
            string sevLabel = pf.Severity.ToUpperInvariant();

            target.Add(new ReportStyledLine($"{indent}[{sevLabel}] {desc.Title} ({pf.Fid})", cue, role, bold: true));
            target.Add(new ReportStyledLine($"{indent}  What happened: {desc.Explanation}", string.Empty, "TextPrimary"));
            if (pf.Details.Length > 0)
            {
                target.Add(new ReportStyledLine($"{indent}  Details: {pf.Details}", string.Empty, "TextPrimary"));
            }
            target.Add(new ReportStyledLine($"{indent}  Next step: {desc.NextStep}", string.Empty, "InfoInk"));

            var techParts = new List<string>();
            if (pf.Target.Length > 0) techParts.Add($"owner: {pf.Target}");
            if (pf.Value.Length > 0 && pf.Threshold.Length > 0) techParts.Add($"value {pf.Value}, threshold {pf.Threshold}");
            if (pf.Evidence.Length > 0) techParts.Add($"ref: {pf.Evidence}");
            if (techParts.Count > 0)
            {
                target.Add(new ReportStyledLine($"{indent}  Technical ref: {string.Join(" | ", techParts)}", string.Empty, "TextMuted"));
            }
            target.Add(new ReportStyledLine(string.Empty, string.Empty, "TextPrimary"));
        }

        private static void AppendSpecialNoticeBlock(List<ReportStyledLine> target, string kindKey, string rawLine)
        {
            FindingExplanation desc = DescribeFinding(kindKey);
            target.Add(new ReportStyledLine($"[WARNING] {desc.Title}", "[WARN]", "WarningInk", bold: true));
            target.Add(new ReportStyledLine($"  What happened: {desc.Explanation}", string.Empty, "TextPrimary"));
            target.Add(new ReportStyledLine($"  Details: {rawLine.Trim()}", string.Empty, "TextPrimary"));
            target.Add(new ReportStyledLine($"  Next step: {desc.NextStep}", string.Empty, "InfoInk"));
            target.Add(new ReportStyledLine(string.Empty, string.Empty, "TextPrimary"));
        }
    }

    public sealed class AboutLinkItem
    {
        public string Id { get; }
        public string Caption { get; }
        public string Target { get; }
        public bool IsLocalFile { get; }

        public AboutLinkItem(string id, string caption, string target, bool isLocalFile = false)
        {
            Id = id;
            Caption = caption;
            Target = target;
            IsLocalFile = isLocalFile;
        }
    }

    public sealed class PanelFreshnessResult
    {
        public string BuildStamp { get; set; } = "unknown";
        public DateTime? ExeTimestampUtc { get; set; }
        public DateTime? NewestSourceTimestampUtc { get; set; }
        public string NewestSourceRelativePath { get; set; } = string.Empty;
        public bool IsStale { get; set; }
        public string WarningText { get; set; } = string.Empty;
        public string StatusSegmentText { get; set; } = "Build: unknown";
    }

    public sealed class AboutDialogSnapshot
    {
        public string Title { get; set; } = AboutDialogModel.AppTitle;
        public string Description { get; set; } = AboutDialogModel.AppDescription;
        public string Version { get; set; } = string.Empty;
        public string BuildStamp { get; set; } = "unknown";
        public bool IsStale { get; set; }
        public string FreshnessNote { get; set; } = string.Empty;
        public string AuthorLine { get; set; } = $"Author: {AboutDialogModel.AuthorName}";
        public bool ContactsNetworkOnOpen { get; set; }
        public List<AboutLinkItem> Links { get; set; } = new List<AboutLinkItem>();
    }

    /// <summary>
    /// Pure-.NET About dialog model conforming to <c>ABOUT-PAGE</c> rules 1-5: version comes from
    /// <c>CANON_VERSION</c> (via build or file fallback), author block appears on the surface above
    /// other links, local guide appears only when present, and opening contacts nothing.
    /// </summary>
    public static class AboutDialogModel
    {
        public const string AppTitle = "PQ Control Panel";
        public const string AppDescription = "One window over pq, the portfolio queue: its robots, tickets and releases across every registered project.";
        public const string AuthorName = "Serhii Zhyhunenko";
        public const string AuthorSiteUrl = "https://sza.od.ua";
        public const string ProgramPageUrl = "https://github.com/SerZhyAle/sza-unified-rules";
        public const string DocumentationUrl = "https://github.com/SerZhyAle/sza-unified-rules/blob/main/tools/harness/portfolio/README.md";
        private const string FallbackModernSourceDir = @"P:\WEB\sza-unified-rules\tools\harness\portfolio\gui\modern";

        private static readonly HashSet<string> SkipSourceDirs = new HashSet<string>(
            new[] { "bin", "obj", "tmp", "packages" },
            StringComparer.OrdinalIgnoreCase);

        private static readonly HashSet<string> ModernSourceExtensions = new HashSet<string>(
            new[] { ".cs", ".csproj", ".manifest" },
            StringComparer.OrdinalIgnoreCase);

        public static PanelFreshnessResult EvaluatePanelFreshness(
            string? exePathOverride = null,
            string? modernSourceDirOverride = null)
        {
            var result = new PanelFreshnessResult();
            string? exePath = !string.IsNullOrWhiteSpace(exePathOverride)
                ? exePathOverride
                : (!string.IsNullOrWhiteSpace(Environment.ProcessPath)
                    ? Environment.ProcessPath
                    : typeof(AboutDialogModel).Assembly.Location);

            if (!string.IsNullOrWhiteSpace(exePath) && File.Exists(exePath))
            {
                try
                {
                    DateTime exeUtc = File.GetLastWriteTimeUtc(exePath);
                    result.ExeTimestampUtc = exeUtc;
                    result.BuildStamp = exeUtc.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
                    result.StatusSegmentText = $"Build: {result.BuildStamp}";
                }
                catch
                {
                    // Keep "unknown" on transient filesystem error.
                }
            }

            string? sourceDir = ResolveModernSourceDir(modernSourceDirOverride);
            if (!string.IsNullOrWhiteSpace(sourceDir) && Directory.Exists(sourceDir))
            {
                (DateTime? newestUtc, string newestRel) = FindNewestModernSource(sourceDir);
                result.NewestSourceTimestampUtc = newestUtc;
                result.NewestSourceRelativePath = newestRel;
                if (result.ExeTimestampUtc.HasValue && newestUtc.HasValue && newestUtc.Value > result.ExeTimestampUtc.Value)
                {
                    result.IsStale = true;
                    string srcStamp = newestUtc.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
                    result.WarningText = $"Panel build ({result.BuildStamp}) is older than source ({srcStamp}, {newestRel}). Run modern/build.ps1 publish -Configuration Release.";
                    result.StatusSegmentText = $"Build: {result.BuildStamp} (stale)";
                }
            }

            return result;
        }

        private static string? ResolveModernSourceDir(string? modernSourceDirOverride)
        {
            if (modernSourceDirOverride != null)
            {
                string trimmed = modernSourceDirOverride.Trim();
                return (trimmed.Length > 0 && Directory.Exists(trimmed)) ? Path.GetFullPath(trimmed) : null;
            }

            string? envHarness = Environment.GetEnvironmentVariable("SZA_HARNESS_ROOT");
            if (!string.IsNullOrWhiteSpace(envHarness))
            {
                string candidate = Path.Combine(envHarness.Trim(), "portfolio", "gui", "modern");
                if (Directory.Exists(candidate)) return Path.GetFullPath(candidate);
            }

            string? envPq = Environment.GetEnvironmentVariable("SZA_PQ_SCRIPT");
            if (!string.IsNullOrWhiteSpace(envPq))
            {
                string? pqDir = Path.GetDirectoryName(envPq.Trim());
                if (!string.IsNullOrEmpty(pqDir))
                {
                    string candidate = Path.Combine(pqDir, "gui", "modern");
                    if (Directory.Exists(candidate)) return Path.GetFullPath(candidate);
                }
            }

            DirectoryInfo? dir = new DirectoryInfo(AppContext.BaseDirectory);
            while (dir != null)
            {
                string candidate = Path.Combine(dir.FullName, "tools", "harness", "portfolio", "gui", "modern");
                if (File.Exists(Path.Combine(candidate, "PQShell.Modern.csproj")))
                {
                    return candidate;
                }
                dir = dir.Parent;
            }

            return Directory.Exists(FallbackModernSourceDir) ? FallbackModernSourceDir : null;
        }

        private static (DateTime? NewestUtc, string RelativePath) FindNewestModernSource(string sourceDir)
        {
            string rootFull = Path.GetFullPath(sourceDir).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            DateTime newestUtc = DateTime.MinValue;
            string newestRel = string.Empty;
            var stack = new Stack<string>();
            stack.Push(rootFull);

            while (stack.Count > 0)
            {
                string current = stack.Pop();
                try
                {
                    foreach (string sub in Directory.EnumerateDirectories(current))
                    {
                        string leaf = Path.GetFileName(sub);
                        if (!SkipSourceDirs.Contains(leaf))
                        {
                            stack.Push(sub);
                        }
                    }

                    foreach (string file in Directory.EnumerateFiles(current))
                    {
                        string ext = Path.GetExtension(file);
                        if (!ModernSourceExtensions.Contains(ext))
                        {
                            continue;
                        }
                        DateTime utc = File.GetLastWriteTimeUtc(file);
                        if (utc > newestUtc)
                        {
                            newestUtc = utc;
                            newestRel = file.Substring(rootFull.Length + 1).Replace('\\', '/');
                        }
                    }
                }
                catch
                {
                    // Skip unreadable directories without failing startup.
                }
            }

            return newestUtc == DateTime.MinValue ? (null, string.Empty) : (newestUtc, newestRel);
        }

        public static string ResolveBuildVersion(string? assemblyInformationalVersion = null, string? canonRootOverride = null)
        {
            string? canonVersionPath = FindCanonVersionFile(canonRootOverride);
            if (canonVersionPath != null && File.Exists(canonVersionPath))
            {
                try
                {
                    string fileVersion = File.ReadAllText(canonVersionPath).Trim();
                    if (fileVersion.Length > 0)
                    {
                        return fileVersion;
                    }
                }
                catch
                {
                    // Fall through to assembly metadata.
                }
            }

            if (!string.IsNullOrWhiteSpace(assemblyInformationalVersion))
            {
                string cleaned = assemblyInformationalVersion.Trim();
                int plusIdx = cleaned.IndexOf('+');
                if (plusIdx > 0)
                {
                    cleaned = cleaned.Substring(0, plusIdx).Trim();
                }
                if (cleaned.Length > 0)
                {
                    return cleaned;
                }
            }

            return "unknown";
        }

        public static AboutDialogSnapshot BuildSnapshot(
            string? assemblyInformationalVersion = null,
            string? canonRootOverride = null,
            string? guidePathOverride = null)
        {
            return BuildSnapshot(assemblyInformationalVersion, canonRootOverride, guidePathOverride, null, null);
        }

        public static AboutDialogSnapshot BuildSnapshot(
            string? assemblyInformationalVersion,
            string? canonRootOverride,
            string? guidePathOverride,
            string? exePathOverride,
            string? modernSourceDirOverride)
        {
            string version = ResolveBuildVersion(assemblyInformationalVersion, canonRootOverride);
            PanelFreshnessResult freshness = EvaluatePanelFreshness(exePathOverride, modernSourceDirOverride);
            var links = new List<AboutLinkItem>
            {
                new AboutLinkItem("about.author-site", AuthorSiteUrl, AuthorSiteUrl),
                new AboutLinkItem("about.program-page", "Program page", ProgramPageUrl)
            };

            string? guidePath = guidePathOverride;
            if (string.IsNullOrWhiteSpace(guidePath))
            {
                string? canonVersionPath = FindCanonVersionFile(canonRootOverride);
                if (canonVersionPath != null)
                {
                    string? root = Path.GetDirectoryName(canonVersionPath);
                    if (!string.IsNullOrEmpty(root))
                    {
                        guidePath = Path.Combine(root, "tools", "harness", "portfolio", "README.md");
                    }
                }
            }

            // ABOUT-PAGE rule 2: no link that leads nowhere - local operator guide is offered only where the file exists.
            if (!string.IsNullOrWhiteSpace(guidePath) && File.Exists(guidePath))
            {
                links.Add(new AboutLinkItem("about.guide", "Help: operator guide", Path.GetFullPath(guidePath), isLocalFile: true));
            }

            links.Add(new AboutLinkItem("about.docs", "Documentation", DocumentationUrl));

            return new AboutDialogSnapshot
            {
                Title = AppTitle,
                Description = AppDescription,
                Version = version,
                BuildStamp = freshness.BuildStamp,
                IsStale = freshness.IsStale,
                FreshnessNote = freshness.WarningText,
                AuthorLine = $"Author: {AuthorName}",
                ContactsNetworkOnOpen = false,
                Links = links
            };
        }

        private static string? FindCanonVersionFile(string? canonRootOverride)
        {
            if (!string.IsNullOrWhiteSpace(canonRootOverride))
            {
                string candidate = Path.Combine(Path.GetFullPath(canonRootOverride), "CANON_VERSION");
                return File.Exists(candidate) ? candidate : null;
            }

            DirectoryInfo? dir = new DirectoryInfo(AppContext.BaseDirectory);
            while (dir != null)
            {
                string candidate = Path.Combine(dir.FullName, "CANON_VERSION");
                if (File.Exists(candidate))
                {
                    return candidate;
                }
                dir = dir.Parent;
            }
            return PQShell.Modern.Data.PqCheckout.Find("..", "..", "CANON_VERSION");
        }
    }
}
