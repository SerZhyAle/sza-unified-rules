#nullable enable
// CANONR-1086 (child 4/5 of CANONR-0938): explicit modal Owner Go confirmation. The owner types the
// exact project key and version; the confirmation stays disabled unless a preflight verdict is PASS
// and names that same version (invariant 5). Nothing is uploaded, tagged or pushed.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
#if !PQSHELL_RELEASES_CORE_ONLY
using System.Windows;
using Sza.UiKit.Dialogs;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Releases
{
    public sealed class ReleasePreflightReading
    {
        public ReleasePreflightReading(string verdict, string judgedVersion, string explanation, string filePath = "")
        {
            Verdict = verdict;
            JudgedVersion = judgedVersion;
            Explanation = explanation;
            FilePath = filePath;
        }

        public string Verdict { get; }
        public string JudgedVersion { get; }
        public string Explanation { get; }
        public string FilePath { get; }
        public bool AllowsGo => string.Equals(Verdict, ReleaseGoGateService.RequiredPreflightVerdict, StringComparison.Ordinal);
    }

    /// <summary>Passive read of the repository's preflight verdict file; never fabricates PASS.</summary>
    public static class ReleasePreflightReader
    {
        private static readonly Regex SchemaPattern = new Regex(
            @"^(\d+)(\.\d+)?$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        /// <summary>Resolves paths.releasesDir/preflight.json first, then legacy fallback candidate paths.</summary>
        public static string ResolvePreflightFilePath(string? repoPath)
        {
            string root = (repoPath ?? string.Empty).Trim();
            if (root.Length == 0)
            {
                return string.Empty;
            }

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            string configuredDir = ReleaseLedgerAndPrepReader.ResolveReleasesDir(root);
            if (configuredDir.Length > 0)
            {
                string primary = Path.GetFullPath(Path.Combine(configuredDir, "preflight.json"));
                seen.Add(primary);
                if (File.Exists(primary))
                {
                    return primary;
                }
            }

            foreach (string rel in ReleaseProbeAndStagingService.PreflightCandidatePaths)
            {
                string candidate = Path.GetFullPath(Path.Combine(root, rel.Replace('/', Path.DirectorySeparatorChar)));
                if (seen.Add(candidate) && File.Exists(candidate))
                {
                    return candidate;
                }
            }

            return string.Empty;
        }

        public static ReleasePreflightReading Read(string? repoPath, string? version)
        {
            string file = ResolvePreflightFilePath(repoPath);
            if (file.Length == 0)
            {
                return new ReleasePreflightReading("MISSING", string.Empty,
                    "No preflight verdict file was found. Run the release preflight first.");
            }

            if (!ReleaseCenterFileIo.TryReadAllTextShared(file, out string raw, out string error))
            {
                return new ReleasePreflightReading("UNREADABLE", string.Empty,
                    "The preflight verdict cannot be read: " + error, file);
            }

            string verdict;
            string judged;
            try
            {
                using JsonDocument doc = JsonDocument.Parse(raw);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    return new ReleasePreflightReading("INVALID", string.Empty,
                        "The preflight verdict JSON root must be an object.", file);
                }

                string schema = ReleaseCenterFileIo.GetString(root, "schema").Trim();
                if (schema.Length > 0)
                {
                    Match schemaMatch = SchemaPattern.Match(schema);
                    if (!schemaMatch.Success)
                    {
                        return new ReleasePreflightReading("INVALID", string.Empty,
                            "preflight.json carries schema '" + schema + "', which is not a version.", file);
                    }

                    int major = int.Parse(schemaMatch.Groups[1].Value, CultureInfo.InvariantCulture);
                    if (major > ReleaseLedgerAndPrepReader.SupportedSchemaMajor)
                    {
                        return new ReleasePreflightReading("INVALID", string.Empty,
                            "preflight.json carries schema '" + schema + "'; this reader knows schema " +
                            ReleaseLedgerAndPrepReader.SupportedSchemaMajor.ToString(CultureInfo.InvariantCulture) + ".x.",
                            file);
                    }
                }

                verdict = ReleaseCenterFileIo.GetString(root, "verdict");
                if (verdict.Trim().Length == 0)
                {
                    verdict = ReleaseCenterFileIo.GetString(root, "status");
                }

                verdict = verdict.Trim().ToUpperInvariant();
                judged = ReleaseCenterFileIo.GetString(root, "version").Trim();
            }
            catch (JsonException ex)
            {
                return new ReleasePreflightReading("INVALID", string.Empty,
                    "The preflight verdict is not valid JSON: " + ex.Message, file);
            }

            if (verdict != ReleaseGoGateService.RequiredPreflightVerdict)
            {
                return new ReleasePreflightReading(verdict.Length == 0 ? "MISSING" : verdict, judged,
                    "The preflight verdict is not PASS. Fix the failures and run the preflight again.", file);
            }

            if (judged.Length == 0)
            {
                return new ReleasePreflightReading("UNVERSIONED", judged,
                    "The preflight says PASS but does not name the version it judged.", file);
            }

            string target = (version ?? string.Empty).Trim();
            if (!ReleaseCenterFileIo.VersionsMatch(judged, target))
            {
                string explanation = target.Length == 0
                    ? "The preflight passed version " + judged + ", but no target version was specified to verify against."
                    : "The preflight passed version " + judged + ", not " + target + ".";
                return new ReleasePreflightReading("OTHER-VERSION", judged, explanation, file);
            }

            return new ReleasePreflightReading(ReleaseGoGateService.RequiredPreflightVerdict, judged,
                "The preflight passed version " + judged + ".", file);
        }
    }

    public sealed class ReleaseGoDialogController
    {
        public const string Notice =
            "Confirming writes one line to the local approval log. Nothing is uploaded, tagged or pushed.";
        public const string GuidedNotice =
            "Confirming writes one line to the local approval log and opens an attended release session. " +
            "Nothing is uploaded, tagged or pushed without you in that session.";

        private readonly IReleaseCommandCenterFeed _feed;
        private readonly string _repoPath;

        public ReleaseGoDialogController(
            IReleaseCommandCenterFeed feed,
            ReleaseProjectMatrixRow row,
            string mode,
            bool guidedAvailable,
            string? stagedVersion = null)
        {
            _feed = feed ?? throw new ArgumentNullException(nameof(feed));
            if (row == null) throw new ArgumentNullException(nameof(row));

            Mode = string.Equals(mode, ReleaseGoGateService.ModeGuidedSession, StringComparison.Ordinal)
                ? ReleaseGoGateService.ModeGuidedSession
                : ReleaseGoGateService.ModeRecordGo;
            GuidedAvailable = guidedAvailable;
            ProjectKey = row.Key;
            _repoPath = row.Path;
            Version = CandidateVersion(row, stagedVersion);
            Channels = row.ChannelsByColumn.Values.SelectMany(v => v).Select(e => e.Key)
                .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
            Preflight = ReleasePreflightReader.Read(_repoPath, Version);
        }

        public string ProjectKey { get; }
        public string Version { get; }
        public string Mode { get; }
        public bool GuidedAvailable { get; }
        public IReadOnlyList<string> Channels { get; }
        public ReleasePreflightReading Preflight { get; private set; }
        public ReleaseGoResult? Result { get; private set; }

        private bool IsGuided => Mode == ReleaseGoGateService.ModeGuidedSession;

        public string Title => IsGuided ? "Start Guided Release Session" : "Record Owner Go";
        public string ConfirmCaption => IsGuided ? "Start session" : "Record Go";
        public string EffectText => IsGuided ? GuidedNotice : Notice;

        /// <summary>Why the confirmation is disabled; empty when it is enabled.</summary>
        public string BlockedReason
        {
            get
            {
                if (Version.Length == 0)
                {
                    return "This project has no recorded build or delivery to approve.";
                }

                if (!Preflight.AllowsGo)
                {
                    return Preflight.Explanation;
                }

                return IsGuided && !GuidedAvailable ? "The guided release session launcher is not connected." : string.Empty;
            }
        }

        public bool CanConfirm => BlockedReason.Length == 0;

        /// <summary>
        /// The newest recorded build; when that build is not a release build, the version the preflight
        /// names; then the staged and the delivered version.
        /// </summary>
        public static string CandidateVersion(ReleaseProjectMatrixRow row, string? stagedVersion = null)
        {
            if (row == null) throw new ArgumentNullException(nameof(row));
            string built = (row.LastBuild ?? string.Empty).Trim().Split(' ')[0];
            string judged = ReleasePreflightReader.Read(row.Path, null).JudgedVersion;
            if (built.Length > 0 && (judged.Length == 0 || string.Equals(row.LastBuildKind, "release", StringComparison.OrdinalIgnoreCase)))
            {
                return built;
            }

            if (judged.Length > 0)
            {
                return judged;
            }

            return !string.IsNullOrWhiteSpace(stagedVersion) ? stagedVersion.Trim() : row.LastDelivery.Version;
        }

        /// <summary>Empty when the typed values confirm this exact project and version.</summary>
        public string Validate(string? typedProject, string? typedVersion)
        {
            if (!CanConfirm)
            {
                return BlockedReason;
            }

            if (!string.Equals((typedProject ?? string.Empty).Trim(), ProjectKey, StringComparison.Ordinal))
            {
                return "Type the project key exactly: " + ProjectKey;
            }

            return string.Equals((typedVersion ?? string.Empty).Trim(), Version, StringComparison.Ordinal)
                ? string.Empty
                : "Type the version exactly: " + Version;
        }

        public async Task<ReleaseGoResult> SubmitAsync(
            string? typedProject,
            string? typedVersion,
            string? note,
            CancellationToken ct = default)
        {
            // The verdict file may have changed while the dialog was open.
            Preflight = ReleasePreflightReader.Read(_repoPath, Version);
            string error = Validate(typedProject, typedVersion);
            if (error.Length > 0)
            {
                return Result = new ReleaseGoResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Refused,
                    ProjectKey = ProjectKey,
                    Version = Version,
                    Mode = Mode,
                    Message = error,
                    ExecutedAtUtc = DateTimeOffset.UtcNow,
                };
            }

            var request = new ReleaseGoRequest
            {
                ProjectKey = ProjectKey,
                Version = Version,
                ConfirmedProjectKey = (typedProject ?? string.Empty).Trim(),
                ConfirmedVersion = (typedVersion ?? string.Empty).Trim(),
                OwnerConfirmationPhrase = ProjectKey + " " + Version,
                ExplicitConfirmed = true,
                PreflightVerdict = Preflight.Verdict,
                Channels = Channels,
                OwnerNote = (note ?? string.Empty).Trim(),
                Mode = Mode,
            };

            Result = IsGuided
                ? await _feed.LaunchGuidedReleaseSessionAsync(request, ct).ConfigureAwait(false)
                : await _feed.RecordOwnerGoApprovalAsync(request, ct).ConfigureAwait(false);
            return Result;
        }
    }

#if !PQSHELL_RELEASES_CORE_ONLY
    public static class ReleaseGoConfirmationDialog
    {
        public const string DialogId = "pqshell-releases-go";

        public static EditorDialog Create(ReleaseGoDialogController controller)
        {
            if (controller == null) throw new ArgumentNullException(nameof(controller));
            string project = string.Empty;
            string version = string.Empty;
            string note = string.Empty;

            InfoSetting Info(string id, string caption, string value) => new InfoSetting(id, caption) { Value = () => value };

            var rows = new SettingBase[]
            {
                Info("go.project", "Project", controller.ProjectKey),
                Info("go.version", "Version", controller.Version.Length > 0 ? controller.Version : "none recorded"),
                new InfoSetting("go.preflight", "Preflight verdict")
                {
                    Value = () => ReleaseCenterThemeAdapter.ForVerdict(controller.Preflight.Verdict)
                        .Compose(controller.Preflight.Explanation),
                    Tone = () => ReleaseMatrixControl.ToKitTone(
                        ReleaseCenterThemeAdapter.ForVerdict(controller.Preflight.Verdict))
                },
                Info("go.effect", "What happens", controller.CanConfirm ? controller.EffectText : controller.BlockedReason),
                new TextSetting("go.confirm-project", "Type the project key")
                {
                    Read = () => project,
                    Write = v => project = v,
                    EnabledWhen = () => controller.CanConfirm
                },
                new TextSetting("go.confirm-version", "Type the version")
                {
                    Read = () => version,
                    Write = v => version = v,
                    EnabledWhen = () => controller.CanConfirm
                },
                new TextSetting("go.note", "Note (optional)")
                {
                    MaxLength = ReleaseGoGateService.MaxOwnerNoteLength,
                    Read = () => note,
                    Write = v => note = v,
                    EnabledWhen = () => controller.CanConfirm
                }
            };

            static string Typed(DraftValues draft, string id, string fallback) =>
                draft.IsChanged(id) ? draft.Get<string>(id) ?? string.Empty : fallback;

            return new EditorDialog(
                DialogId,
                controller.Title,
                new[]
                {
                    new SettingGroup("releases.go", "Confirm the exact project and version")
                    {
                        InitiallyOpen = true,
                        Collapsible = false,
                        Rows = rows
                    }
                },
                async (draft, ct) =>
                {
                    ReleaseGoResult result = await controller.SubmitAsync(
                        Typed(draft, "go.confirm-project", project),
                        Typed(draft, "go.confirm-version", version),
                        Typed(draft, "go.note", note),
                        ct).ConfigureAwait(true);
                    return result.Ok ? DraftResult.Applied : DraftResult.Refused(result.Message);
                })
            {
                Modal = true,
                Width = DialogWidth.Medium,
                InitialFocus = "go.confirm-project",
                Validate = draft =>
                {
                    string error = controller.Validate(
                        Typed(draft, "go.confirm-project", project),
                        Typed(draft, "go.confirm-version", version));
                    return error.Length == 0 ? DraftResult.Applied : DraftResult.Refused(error);
                },
                Answers = new[]
                {
                    new DialogAnswer("confirm", controller.ConfirmCaption, AnswerRole.Affirmative)
                    {
                        Enabled = controller.CanConfirm
                    },
                    new DialogAnswer("cancel", "Cancel", AnswerRole.Cancel) { IsDefault = true }
                }
            };
        }

        /// <summary>Returns the recorded result, or null when the owner cancelled.</summary>
        public static async Task<ReleaseGoResult?> ShowAsync(Window? owner, ReleaseGoDialogController controller)
        {
            await KitDialogs.ShowAsync(owner!, Create(controller)).ConfigureAwait(true);
            return controller.Result;
        }
    }
#endif
}
