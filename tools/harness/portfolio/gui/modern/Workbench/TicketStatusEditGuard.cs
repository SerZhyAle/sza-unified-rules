#nullable enable
using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;

namespace PQShell.Modern.Workbench
{
    public sealed class TicketStatusHeaderMatch
    {
        public bool Found { get; init; }
        public string Value { get; init; } = string.Empty;
        public int LineNumber { get; init; }
        public string RawLine { get; init; } = string.Empty;
    }

    public sealed class TicketStatusEditCheckResult
    {
        public bool StatusWasEdited { get; init; }
        public string OriginalStatus { get; init; } = string.Empty;
        public string ProposedStatus { get; init; } = string.Empty;
        public int OriginalLineNumber { get; init; }
        public int ProposedLineNumber { get; init; }
        public string Message { get; init; } = string.Empty;
    }

    /// <summary>
    /// Guards the ticket <c>**Status:**</c> header line against raw plain-text edits so lifecycle
    /// rules cannot be bypassed outside the catalog writer (<c>update.ps1</c>).
    /// </summary>
    public static class TicketStatusEditGuard
    {
        private static readonly Regex StatusLinePattern = new Regex(@"^\*\*Status:\*\*\s*(?<val>.*?)\s*$", RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex FencePattern = new Regex(@"^\s*(`{3,}|~{3,})", RegexOptions.CultureInvariant | RegexOptions.Compiled);

        public static readonly IReadOnlyList<string> KnownStatuses = new[]
        {
            "Draft",
            "Approved",
            "Tactical",
            "In Progress",
            "Implemented",
            "Verified",
            "Partial",
            "Broken",
            "BlockByOtherTask",
            "BlockNeedUserTest",
            "BlockQuestions",
            "BlockExternal",
            "Archived"
        };

        public static string? TryNormalizeStatus(string? candidate)
        {
            if (string.IsNullOrWhiteSpace(candidate))
            {
                return null;
            }
            string trimmed = candidate.Trim();
            for (int i = 0; i < KnownStatuses.Count; i++)
            {
                if (string.Equals(KnownStatuses[i], trimmed, StringComparison.OrdinalIgnoreCase))
                {
                    return KnownStatuses[i];
                }
            }
            return null;
        }

        public static TicketStatusHeaderMatch ExtractHeaderStatus(string? text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return new TicketStatusHeaderMatch();
            }

            string normalized = TicketWorkbenchDocumentReader.NormalizeToLf(text);
            string[] lines = normalized.Split('\n');
            bool inFence = false;
            string fenceMarker = string.Empty;

            for (int i = 0; i < lines.Length; i++)
            {
                string line = lines[i];
                Match fenceMatch = FencePattern.Match(line);
                if (fenceMatch.Success)
                {
                    string marker = fenceMatch.Groups[1].Value;
                    if (!inFence)
                    {
                        inFence = true;
                        fenceMarker = marker;
                    }
                    else if (marker[0] == fenceMarker[0] && marker.Length >= fenceMarker.Length)
                    {
                        inFence = false;
                        fenceMarker = string.Empty;
                    }
                    continue;
                }

                if (inFence)
                {
                    continue;
                }

                if (line.StartsWith("## ", StringComparison.Ordinal))
                {
                    break;
                }

                Match match = StatusLinePattern.Match(line);
                if (match.Success)
                {
                    return new TicketStatusHeaderMatch
                    {
                        Found = true,
                        Value = match.Groups["val"].Value.Trim(),
                        LineNumber = i + 1,
                        RawLine = line
                    };
                }
            }

            return new TicketStatusHeaderMatch();
        }

        public static TicketStatusEditCheckResult Inspect(string? originalText, string? proposedText)
        {
            TicketStatusHeaderMatch orig = ExtractHeaderStatus(originalText);
            TicketStatusHeaderMatch prop = ExtractHeaderStatus(proposedText);

            if (!orig.Found && !prop.Found)
            {
                return new TicketStatusEditCheckResult
                {
                    StatusWasEdited = false
                };
            }

            if (orig.Found && !prop.Found)
            {
                return new TicketStatusEditCheckResult
                {
                    StatusWasEdited = true,
                    OriginalStatus = orig.Value,
                    ProposedStatus = string.Empty,
                    OriginalLineNumber = orig.LineNumber,
                    ProposedLineNumber = 0,
                    Message = $"Header **Status:** line ('{orig.Value}') was removed. Use the catalog status action instead of editing the status line directly."
                };
            }

            if (!orig.Found && prop.Found)
            {
                return new TicketStatusEditCheckResult
                {
                    StatusWasEdited = true,
                    OriginalStatus = string.Empty,
                    ProposedStatus = prop.Value,
                    OriginalLineNumber = 0,
                    ProposedLineNumber = prop.LineNumber,
                    Message = $"Header **Status:** line ('{prop.Value}') was added directly. Use the catalog status action instead of editing the status line directly."
                };
            }

            if (!string.Equals(orig.Value, prop.Value, StringComparison.Ordinal))
            {
                return new TicketStatusEditCheckResult
                {
                    StatusWasEdited = true,
                    OriginalStatus = orig.Value,
                    ProposedStatus = prop.Value,
                    OriginalLineNumber = orig.LineNumber,
                    ProposedLineNumber = prop.LineNumber,
                    Message = $"Header **Status:** changed from '{orig.Value}' to '{prop.Value}'. Direct status text edits are blocked; use the catalog status action (update.ps1)."
                };
            }

            return new TicketStatusEditCheckResult
            {
                StatusWasEdited = false,
                OriginalStatus = orig.Value,
                ProposedStatus = prop.Value,
                OriginalLineNumber = orig.LineNumber,
                ProposedLineNumber = prop.LineNumber
            };
        }

        public static string RevertStatusHeaderLine(string? originalText, string? proposedText)
        {
            string propSafe = proposedText ?? string.Empty;
            TicketStatusHeaderMatch orig = ExtractHeaderStatus(originalText);
            TicketStatusHeaderMatch prop = ExtractHeaderStatus(propSafe);

            if (orig.Found == prop.Found && (!orig.Found || string.Equals(orig.Value, prop.Value, StringComparison.Ordinal)))
            {
                return propSafe;
            }

            TicketLineEndingStyle eolStyle = TicketWorkbenchDocumentReader.DetectLineEndingStyle(propSafe);
            string eol = eolStyle == TicketLineEndingStyle.CrLf ? "\r\n" : "\n";
            var lines = new List<string>(TicketWorkbenchDocumentReader.NormalizeToLf(propSafe).Split('\n'));

            if (orig.Found && prop.Found)
            {
                lines[prop.LineNumber - 1] = orig.RawLine;
            }
            else if (orig.Found && !prop.Found)
            {
                int insertAt = Math.Clamp(orig.LineNumber - 1, 0, lines.Count);
                lines.Insert(insertAt, orig.RawLine);
            }
            else if (!orig.Found && prop.Found)
            {
                lines.RemoveAt(prop.LineNumber - 1);
            }

            return string.Join(eol, lines);
        }
    }

    /// <summary>
    /// Routes ticket status transitions through the catalog writer (<c>update.ps1</c>) via
    /// <see cref="IPortfolioDataService"/> so all lifecycle gates and ledger mirrors run safely.
    /// </summary>
    public sealed class TicketCatalogStatusAction
    {
        private readonly IPortfolioDataService _dataService;

        public TicketCatalogStatusAction(IPortfolioDataService dataService)
        {
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
        }

        public Task<PortfolioCliResult> ChangeStatusAsync(
            TicketWorkbenchDocument document,
            string newStatus,
            string? statusNote = null,
            CancellationToken ct = default)
        {
            if (document == null)
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Ticket document is required."
                });
            }

            string repoKey = (document.Metadata.RepoKey ?? string.Empty).Trim();
            string ticketId = (document.Metadata.TicketId ?? string.Empty).Trim();
            if (string.IsNullOrEmpty(repoKey) || string.IsNullOrEmpty(ticketId))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Ticket repository key and ticket id are required to change status through update.ps1."
                });
            }

            string? canonicalStatus = TicketStatusEditGuard.TryNormalizeStatus(newStatus);
            if (canonicalStatus == null)
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = $"Unknown ticket status '{newStatus}'. Allowed values: {string.Join(", ", TicketStatusEditGuard.KnownStatuses)}."
                });
            }

            string? expectedStatus = string.IsNullOrWhiteSpace(document.Metadata.Status)
                ? null
                : document.Metadata.Status.Trim();

            return _dataService.UpdateTicketStatusAsync(repoKey, ticketId, canonicalStatus, statusNote, expectedStatus, ct);
        }
    }
}
