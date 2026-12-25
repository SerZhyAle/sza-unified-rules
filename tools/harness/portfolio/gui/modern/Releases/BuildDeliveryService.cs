#nullable enable
// CANONR-1084 (child 2/5 of CANONR-0938): one-click private Build & Deliver service
// delegating to tools/harness/portfolio/build-deliver.ps1 via an injectable IReleaseCliRunner seam,
// parsing JSON delivery results, refreshing disk delivery summaries, and firing an optional
// in-process Android companion delivery notification callback (zero new network ports).
// Pure .NET: zero WPF, zero network/sockets, zero file writes, zero subprocess launches, zero timers.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Releases
{
    public sealed class BuildDeliveryService
    {
        private static readonly Regex PathTraversalKeyPattern = new Regex(
            @"(\.\.|[\\/])",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex TicketRefPattern = new Regex(
            @"^[A-Za-z0-9_.\-]+(?::[A-Za-z0-9_.\-]+)?$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private readonly string harnessRoot;
        private readonly string portfolioRoot;
        private readonly string? defaultDeliveryRoot;
        private readonly IReleaseCliRunner cliRunner;
        private readonly ReleaseLedgerAndPrepReader reader;

        public BuildDeliveryService(
            string harnessRoot,
            string portfolioRoot,
            IReleaseCliRunner? cliRunner = null,
            ReleaseLedgerAndPrepReader? reader = null,
            string? defaultDeliveryRoot = null,
            Action<ReleaseDeliveryResult>? androidDeliveryNotifier = null)
        {
            this.harnessRoot = harnessRoot ?? string.Empty;
            this.portfolioRoot = portfolioRoot ?? string.Empty;
            this.defaultDeliveryRoot = string.IsNullOrWhiteSpace(defaultDeliveryRoot) ? null : defaultDeliveryRoot.Trim();
            this.cliRunner = cliRunner ?? new ProcessReleaseCliRunner();
            this.reader = reader ?? new ReleaseLedgerAndPrepReader();
            AndroidDeliveryNotifier = androidDeliveryNotifier;
        }

        public string BuildDeliverScriptPath => Path.Combine(harnessRoot, "portfolio", "build-deliver.ps1");

        /// <summary>
        /// Optional in-process callback invoked after a successful delivery (wired in R5 to
        /// RemoteBridge.StreamAdapters.Builds / RemoteStreamTopics.Alerts when connected).
        /// </summary>
        public Action<ReleaseDeliveryResult>? AndroidDeliveryNotifier { get; set; }

        /// <summary>
        /// Delegates a private build &amp; delivery run to build-deliver.ps1 -Project &lt;key&gt; [-Ticket &lt;id&gt;]
        /// [-DeliveryRoot &lt;dir&gt;] -Json, parses the returned JSON, refreshes the project's delivery summary,
        /// and invokes <see cref="AndroidDeliveryNotifier"/> in-process on success.
        /// </summary>
        public async Task<ReleaseDeliveryResult> BuildAndDeliverAsync(
            string projectKey,
            string? ticketId = null,
            string? deliveryRoot = null,
            CancellationToken ct = default)
        {
            DateTimeOffset now = DateTimeOffset.UtcNow;
            if (string.IsNullOrWhiteSpace(projectKey) || PathTraversalKeyPattern.IsMatch(projectKey.Trim()))
            {
                return BuildRefusedResult(projectKey ?? string.Empty, ticketId ?? string.Empty, now, "Invalid project key.");
            }

            string trimmedKey = projectKey.Trim();
            string trimmedTicket = ticketId?.Trim() ?? string.Empty;
            if (trimmedTicket.Length > 0 && !TicketRefPattern.IsMatch(trimmedTicket))
            {
                return BuildRefusedResult(trimmedKey, trimmedTicket, now, $"Invalid ticket reference '{trimmedTicket}'.");
            }

            string effectiveRoot = !string.IsNullOrWhiteSpace(deliveryRoot)
                ? deliveryRoot.Trim()
                : (defaultDeliveryRoot ?? string.Empty);

            var args = new List<string> { "-Project", trimmedKey };
            if (trimmedTicket.Length > 0)
            {
                args.Add("-Ticket");
                args.Add(trimmedTicket);
            }

            if (effectiveRoot.Length > 0)
            {
                args.Add("-DeliveryRoot");
                args.Add(effectiveRoot);
            }

            args.Add("-Json");

            string preview = ProcessReleaseCliRunner.BuildCommandPreview(BuildDeliverScriptPath, args);
            var request = new ReleaseCliRequest
            {
                ScriptPath = BuildDeliverScriptPath,
                ScriptName = "build-deliver.ps1",
                WorkingDirectory = Directory.Exists(harnessRoot) ? harnessRoot : Environment.CurrentDirectory,
                PortfolioRoot = portfolioRoot,
                DeliveryRoot = effectiveRoot,
                Arguments = args,
                Timeout = TimeSpan.FromMinutes(30),
            };

            ReleaseCliResponse response = await cliRunner.RunAsync(request, ct).ConfigureAwait(false);
            string commandPreview = string.IsNullOrWhiteSpace(response.CommandPreview) ? preview : response.CommandPreview;

            if (response.Cancelled)
            {
                return new ReleaseDeliveryResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Cancelled,
                    ProjectKey = trimmedKey,
                    TicketId = trimmedTicket,
                    DeliveryRoot = effectiveRoot,
                    ExitCode = response.ExitCode,
                    Message = $"Build & Deliver cancelled for '{trimmedKey}'.",
                    RawOutput = response.StandardOutput,
                    ErrorOutput = response.StandardError,
                    CommandPreview = commandPreview,
                    ExecutedAtUtc = DateTimeOffset.UtcNow,
                };
            }

            if (response.TimedOut || response.ExitCode != 0)
            {
                string detail = ExtractErrorDetail(response.StandardError, response.StandardOutput,
                    response.TimedOut ? "build timed out" : $"exit code {response.ExitCode}");
                string category = response.ExitCode switch
                {
                    2 => "invalid invocation or missing build command",
                    3 => "build failed or build token unavailable",
                    4 => "version could not be resolved",
                    _ => "build delivery failed",
                };
                return new ReleaseDeliveryResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Failed,
                    ProjectKey = trimmedKey,
                    TicketId = trimmedTicket,
                    DeliveryRoot = effectiveRoot,
                    ExitCode = response.ExitCode,
                    Message = $"Build & Deliver failed for '{trimmedKey}' ({category}): {detail}",
                    RawOutput = response.StandardOutput,
                    ErrorOutput = response.StandardError,
                    CommandPreview = commandPreview,
                    ExecutedAtUtc = DateTimeOffset.UtcNow,
                };
            }

            if (string.IsNullOrWhiteSpace(response.StandardOutput))
            {
                return new ReleaseDeliveryResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Failed,
                    ProjectKey = trimmedKey,
                    TicketId = trimmedTicket,
                    DeliveryRoot = effectiveRoot,
                    ExitCode = response.ExitCode,
                    Message = $"Build & Deliver exited 0 for '{trimmedKey}' but returned empty JSON output.",
                    RawOutput = response.StandardOutput,
                    ErrorOutput = response.StandardError,
                    CommandPreview = commandPreview,
                    ExecutedAtUtc = DateTimeOffset.UtcNow,
                };
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(response.StandardOutput);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    throw new JsonException("Root JSON value is not an object.");
                }

                string version = ReleaseCenterFileIo.GetString(root, "version");
                string versionSource = ReleaseCenterFileIo.GetString(root, "versionSource");
                bool delivered = ReleaseCenterFileIo.GetBool(root, "delivered", false);
                string parsedRoot = ReleaseCenterFileIo.GetString(root, "root");
                if (string.IsNullOrWhiteSpace(parsedRoot))
                {
                    parsedRoot = effectiveRoot;
                }

                string deliveryDir = ReleaseCenterFileIo.GetString(root, "dir");
                string parsedTicket = ReleaseCenterFileIo.GetString(root, "ticket");
                if (string.IsNullOrWhiteSpace(parsedTicket))
                {
                    parsedTicket = trimmedTicket;
                }

                double tokenWaited = GetDouble(root, "tokenWaited");
                string atText = ReleaseCenterFileIo.GetString(root, "at");
                DateTimeOffset? deliveredAt = ReleaseCenterFileIo.TryParseTimestamp(atText, out DateTimeOffset parsedAt)
                    ? parsedAt
                    : DateTimeOffset.UtcNow;

                List<string> artifacts = ReadStringOrArray(root, "artifacts");
                List<string> hashes = ReadStringOrArray(root, "sha256");

                if (string.IsNullOrWhiteSpace(version) || !delivered)
                {
                    return new ReleaseDeliveryResult
                    {
                        Ok = false,
                        Outcome = ReleaseActionOutcome.Failed,
                        ProjectKey = trimmedKey,
                        TicketId = parsedTicket,
                        Version = version,
                        VersionSource = versionSource,
                        Delivered = false,
                        DeliveryRoot = parsedRoot,
                        DeliveryDir = deliveryDir,
                        ExitCode = response.ExitCode,
                        Message = $"Build & Deliver JSON for '{trimmedKey}' did not report a completed delivery (version='{version}', delivered={delivered}).",
                        RawOutput = response.StandardOutput,
                        ErrorOutput = response.StandardError,
                        CommandPreview = commandPreview,
                        ExecutedAtUtc = DateTimeOffset.UtcNow,
                    };
                }

                var artifactNames = new List<string>(artifacts.Count);
                var shaByArtifact = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                for (int i = 0; i < artifacts.Count; i++)
                {
                    string name = Path.GetFileName(artifacts[i]);
                    if (string.IsNullOrEmpty(name))
                    {
                        name = artifacts[i];
                    }

                    artifactNames.Add(name);
                    if (i < hashes.Count && !string.IsNullOrWhiteSpace(hashes[i]))
                    {
                        shaByArtifact[name] = hashes[i];
                    }
                }

                ReleaseDeliverySummary diskSummary = !string.IsNullOrWhiteSpace(parsedRoot)
                    ? reader.ReadDeliverySummary(trimmedKey, parsedRoot)
                    : new ReleaseDeliverySummary { Available = false };

                ReleaseDeliverySummary refreshedSummary = diskSummary.Available
                    ? diskSummary
                    : new ReleaseDeliverySummary
                    {
                        Available = true,
                        Version = version,
                        DeliveredAt = deliveredAt,
                        ArtifactNames = artifactNames.ToArray(),
                        Sha256ByArtifact = shaByArtifact,
                        DeliveryDir = deliveryDir,
                        LatestPointerPath = !string.IsNullOrWhiteSpace(parsedRoot)
                            ? Path.Combine(parsedRoot, trimmedKey, "LATEST")
                            : string.Empty,
                        ErrorText = string.Empty,
                    };

                var result = new ReleaseDeliveryResult
                {
                    Ok = true,
                    Outcome = ReleaseActionOutcome.Succeeded,
                    ProjectKey = trimmedKey,
                    TicketId = parsedTicket,
                    Version = version,
                    VersionSource = versionSource,
                    Delivered = true,
                    DeliveryRoot = parsedRoot,
                    DeliveryDir = deliveryDir,
                    Artifacts = artifacts.ToArray(),
                    ArtifactNames = artifactNames.ToArray(),
                    Sha256Hashes = hashes.ToArray(),
                    Sha256ByArtifact = shaByArtifact,
                    DeliveredAtUtc = deliveredAt,
                    TokenWaitedSeconds = tokenWaited,
                    RefreshedSummary = refreshedSummary,
                    ExitCode = 0,
                    Message = $"Delivered {trimmedKey} {version} ({artifactNames.Count} artifact(s)) to {deliveryDir}.",
                    RawOutput = response.StandardOutput,
                    ErrorOutput = response.StandardError,
                    CommandPreview = commandPreview,
                    ExecutedAtUtc = DateTimeOffset.UtcNow,
                };

                Action<ReleaseDeliveryResult>? notifier = AndroidDeliveryNotifier;
                if (notifier != null)
                {
                    bool sent = false;
                    string notifyErr = string.Empty;
                    try
                    {
                        notifier(result);
                        sent = true;
                    }
                    catch (Exception ex)
                    {
                        notifyErr = ex.Message;
                    }

                    result = new ReleaseDeliveryResult
                    {
                        Ok = result.Ok,
                        Outcome = result.Outcome,
                        ProjectKey = result.ProjectKey,
                        TicketId = result.TicketId,
                        Version = result.Version,
                        VersionSource = result.VersionSource,
                        Delivered = result.Delivered,
                        DeliveryRoot = result.DeliveryRoot,
                        DeliveryDir = result.DeliveryDir,
                        Artifacts = result.Artifacts,
                        ArtifactNames = result.ArtifactNames,
                        Sha256Hashes = result.Sha256Hashes,
                        Sha256ByArtifact = result.Sha256ByArtifact,
                        DeliveredAtUtc = result.DeliveredAtUtc,
                        TokenWaitedSeconds = result.TokenWaitedSeconds,
                        AndroidNotificationSent = sent,
                        AndroidNotificationError = notifyErr,
                        RefreshedSummary = result.RefreshedSummary,
                        ExitCode = result.ExitCode,
                        Message = result.Message,
                        RawOutput = result.RawOutput,
                        ErrorOutput = result.ErrorOutput,
                        CommandPreview = result.CommandPreview,
                        ExecutedAtUtc = result.ExecutedAtUtc,
                    };
                }

                return result;
            }
            catch (JsonException ex)
            {
                return new ReleaseDeliveryResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Failed,
                    ProjectKey = trimmedKey,
                    TicketId = trimmedTicket,
                    DeliveryRoot = effectiveRoot,
                    ExitCode = response.ExitCode,
                    Message = $"Build & Deliver returned unreadable JSON for '{trimmedKey}': {ex.Message}",
                    RawOutput = response.StandardOutput,
                    ErrorOutput = response.StandardError,
                    CommandPreview = commandPreview,
                    ExecutedAtUtc = DateTimeOffset.UtcNow,
                };
            }
        }

        private static ReleaseDeliveryResult BuildRefusedResult(
            string projectKey,
            string ticketId,
            DateTimeOffset now,
            string reason)
        {
            return new ReleaseDeliveryResult
            {
                Ok = false,
                Outcome = ReleaseActionOutcome.Refused,
                ProjectKey = projectKey,
                TicketId = ticketId,
                ExitCode = 2,
                Message = reason,
                ExecutedAtUtc = now,
            };
        }

        private static List<string> ReadStringOrArray(JsonElement obj, string name)
        {
            var list = new List<string>();
            if (!ReleaseCenterFileIo.TryGetProperty(obj, name, out JsonElement el))
            {
                return list;
            }

            if (el.ValueKind == JsonValueKind.String)
            {
                string val = el.GetString() ?? string.Empty;
                if (val.Length > 0)
                {
                    list.Add(val);
                }
            }
            else if (el.ValueKind == JsonValueKind.Array)
            {
                foreach (JsonElement item in el.EnumerateArray())
                {
                    if (item.ValueKind == JsonValueKind.String)
                    {
                        string val = item.GetString() ?? string.Empty;
                        if (val.Length > 0)
                        {
                            list.Add(val);
                        }
                    }
                }
            }

            return list;
        }

        private static double GetDouble(JsonElement obj, string name)
        {
            if (!ReleaseCenterFileIo.TryGetProperty(obj, name, out JsonElement el))
            {
                return 0;
            }

            if (el.ValueKind == JsonValueKind.Number && el.TryGetDouble(out double num))
            {
                return num;
            }

            if (el.ValueKind == JsonValueKind.String &&
                double.TryParse(el.GetString(), NumberStyles.Float, CultureInfo.InvariantCulture, out double parsed))
            {
                return parsed;
            }

            return 0;
        }

        private static string ExtractErrorDetail(string stderr, string stdout, string fallback)
        {
            if (!string.IsNullOrWhiteSpace(stderr) && stderr.TrimStart().StartsWith("{", StringComparison.Ordinal))
            {
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(stderr);
                    string msg = ReleaseCenterFileIo.GetString(doc.RootElement, "error");
                    if (!string.IsNullOrWhiteSpace(msg))
                    {
                        return msg;
                    }
                }
                catch (JsonException)
                {
                }
            }

            foreach (string? candidate in new[] { stderr, stdout })
            {
                if (string.IsNullOrWhiteSpace(candidate))
                {
                    continue;
                }

                string[] lines = candidate.Split(new[] { "\r\n", "\n", "\r" }, StringSplitOptions.None);
                foreach (string line in lines)
                {
                    string trimmed = line.Trim();
                    if (trimmed.Length > 0)
                    {
                        return trimmed;
                    }
                }
            }

            return fallback;
        }
    }
}
