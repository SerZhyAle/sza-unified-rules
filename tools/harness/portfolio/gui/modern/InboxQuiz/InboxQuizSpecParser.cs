#nullable enable
// CANONR-1031 (child 1/6 of CANONR-0937): pure-.NET spec parsers with parity to
// tools/harness/spec_catalog/_quiz-questions.ps1, tools/harness/portfolio/lib/owner-act-class.ps1,
// tools/harness/spec_catalog/lib/device-check.ps1, tools/harness/spec_catalog/_external-blocks.ps1,
// and tools/harness/spec_catalog/_blocker-links.ps1. Zero WPF, zero file I/O, zero network.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace PQShell.Modern.InboxQuiz
{
    public static class InboxQuizSpecParser
    {
        private const RegexOptions Inv = RegexOptions.CultureInvariant | RegexOptions.Compiled;
        private const RegexOptions InvI = RegexOptions.CultureInvariant | RegexOptions.IgnoreCase | RegexOptions.Compiled;

        private static readonly Regex WhitespaceRegex = new Regex(@"\s+", Inv);
        private static readonly Regex EntryCommentRegex = new Regex(@"^<!-- BlockQuestions entered: (\d{4}-\d{2}-\d{2}) -->$", Inv);
        private static readonly Regex AnyDateRegex = new Regex(@"\d{4}-\d{2}-\d{2}", Inv);
        private static readonly Regex QuestionHeadingRegex = new Regex(@"^### Questions \((v\d+), (\d{4}-\d{2}-\d{2})\)(.*)$", Inv);
        private static readonly Regex QuestionAnsweredRegex = new Regex(@"^\s+- answered (\d{4}-\d{2}-\d{2})\s*$", Inv);
        private static readonly Regex SectionEdgeLevel3Regex = new Regex(@"^#{1,3}(\s|$)", Inv);
        private static readonly Regex SectionHeadingAnyRegex = new Regex(@"^(#{1,6})\s+", Inv);
        private static readonly Regex OwnerInputsHeadingRegex = new Regex(@"^(#{2,4})\s+(?:\d+(?:\.\d+)*\.?\s+)?Owner inputs\b", InvI);
        private static readonly Regex BlockQLineRegex = new Regex(@"^-\s+Q:\s*(.+?)\s*$", Inv);
        private static readonly Regex BlockQMalformedRegex = new Regex(@"^\s*(?:(?:\d+[.)]|[-*+])\s+)?(?:\*\*)?Q:(?:\*\*)?\s*\S", Inv);
        private static readonly Regex BlockDoLineRegex = new Regex(@"^-\s+DO:\s*(.+?)\s*$", Inv);
        private static readonly Regex BlockApproveLineRegex = new Regex(@"^-\s+APPROVE:\s*(.+?)\s*$", Inv);
        private static readonly Regex SubBulletLineRegex = new Regex(@"^\s{2,}[-*+]\s+(.+?)\s*$", Inv);
        private static readonly Regex NoteQuestionRegex = new Regex(@"(?<![A-Za-z0-9])Q:\s*([^?]*\?)", Inv);
        private static readonly Regex NoteActionRegex = new Regex(@"(?<![A-Za-z0-9])DO:\s*(.+?)(?=(?:\s*;\s*|\s+)(?:APPROVE|DO|Q):\s*|$)", Inv);
        private static readonly Regex NoteApprovalRegex = new Regex(@"(?<![A-Za-z0-9])APPROVE:\s*(.+?)(?=(?:\s*;\s*|\s+)(?:APPROVE|DO|Q):\s*|$)", Inv);
        private static readonly Regex OwnerApproveLineRegex = new Regex(@"^\s*-\s+\*\*APPROVE:\*\*\s*(.*?)\s*$", Inv);
        private static readonly Regex OwnerApprovedMarkRegex = new Regex(@"^(.*?) - approved (\d{4}-\d{2}-\d{2})(?::(.*))?$", Inv);
        private static readonly Regex OwnerDoLineRegex = new Regex(@"^\s*-\s+\*\*DO:\*\*\s*(.*?)\s*$", Inv);
        private static readonly Regex OwnerDoMarkRegex = new Regex(@"^(.*?) - (?:done|dropped) (\d{4}-\d{2}-\d{2})(?::(.*))?$", Inv);
        private static readonly Regex DecisionHeadingRegex = new Regex(@"^### Quiz decisions \((\d{4}-\d{2}-\d{2})(?:[^)]*)\)\s*$", Inv);
        private static readonly Regex DecisionEntryRegex = new Regex(@"^\s*-\s+(.+?)\s*->\s*(.+?)\s*$", Inv);
        private static readonly Regex DeferAnswerRegex = new Regex(@"\b(?:in\s+(?:the\s+same|an?|the\s+next|a\s+later)\s+attended\s+(?:run|sitting|session)|(?:next|later)\s+attended\s+(?:run|sitting|session)|agent\s+(?:will\s+do|does)\s+(?:it|them|this)\s+in\s+(?:the\s+same|an?|the\s+next|a\s+later)\s+attended\b|deferred\s+to\s+(?:an?|the\s+next|a\s+later)\s+attended\b)", InvI);
        private static readonly Regex DoPrefixRegex = new Regex(@"^(?:\*\*)?DO:(?:\*\*)?\s*", Inv);
        private static readonly Regex QPrefixRegex = new Regex(@"^Q:\s*", Inv);
        private static readonly Regex RecommendedMarkerRegex = new Regex(@"(?:\*\*\s*\(\s*recommended\s*\)\s*\*\*|\(\s*recommended\s*\)|(?<=[\s,;-])recommended\s*$)", InvI);
        private static readonly Regex BoldFieldPrefixRegex = new Regex(@"^(?:\*\*)?(?<label>[^*:]+?)(?:\*\*)?:\s*(?:\*\*)?\s*(?<val>.*)$", Inv);
        private static readonly Regex DeviceCheckRegex = new Regex(@"^\*\*Device check:\*\*\s*(\S.*)$", Inv);
        private static readonly Regex ReleaseBuildClassStripRegex = new Regex(@"\brelease[- ](build|binary|apk|variant|configuration)s?\b", InvI);
        private static readonly Regex ReleaseBuildSittingStripRegex = new Regex(@"\brelease[- ](build|binary|apk|variant|configuration|ticket)s?\b|\breleased\b|\b(last|next) release\b", InvI);
        private static readonly Regex SwitchExplicitRegex = new Regex(@"turned on by the owner|only the person (may )?turns? on", InvI);
        private static readonly Regex OwnerGoRegex = new Regex(@"\b(owner go|go given) \d{4}-\d\d-\d\d", InvI);
        private static readonly Regex NotBeforeRegex = new Regex(@"\bon(?: or |/)after (\d{4}-\d\d-\d\d)", InvI);
        private static readonly Regex AgentActRegex = new Regex(@"\b(staging2?|stage (machine|vm)|on the stage|emulator|avd|windows sandbox|test (phone|device|machine|watch|tablet)|screenshot|captur|local build|build locally|compile)", InvI);

        private sealed class OwnerRule
        {
            public OwnerSittingKind Kind { get; }
            public string Why { get; }
            public Regex Pattern { get; }
            public OwnerRule(OwnerSittingKind kind, string why, string pattern) { Kind = kind; Why = why; Pattern = new Regex(pattern, InvI); }
        }

        private static readonly OwnerRule[] OwnerActRules =
        {
            new OwnerRule(OwnerSittingKind.Release, "a release or publication", @"releas|publi(sh|c)|\btag(ged|ging)?\b|\bpush|submi(t|ssion)|upload|deploy|\bstore\b|winget|partner center|play console|marketplace|\bpost\b(?!-)|\bsend\b"),
            new OwnerRule(OwnerSittingKind.Money, "money", @"\bpay|\bbuy\b|purchas|billing|\bpric|subscri|\$\d|\bcredit"),
            new OwnerRule(OwnerSittingKind.Account, "an account or a secret", @"sign[ -]?(in|out|up|ing)|log[ -]?in|account|console|password|passphrase|token|secret|2fa|consent|api[ -]?key|certificate|keystore|captcha"),
            new OwnerRule(OwnerSittingKind.Permission, "a permission", @"grant|permission|allow|approv|authori[sz]|\bUAC\b|\baccept(?!ance)"),
            new OwnerRule(OwnerSittingKind.Switch, "a switch left off", @"enabl|turn(ed|ing)? (it )?(on|off)|switch|toggle|opt[ -]?in"),
            new OwnerRule(OwnerSittingKind.Physical, "a physical act or the owner's own device", @"by ear|listen|outdoor|\bwalk|\bdriv|\bcar\b|plug|cable|hardware|physical|\bowner|\byour\b|\bown (phone|watch|tablet|pc|data)|real (phone|watch|device)|SZAMEDIA"),
            new OwnerRule(OwnerSittingKind.Destructive, "a destructive step", @"delet|\bwip(e|ing)|uninstall|\b(re)?format(s|ting)?\b|factory|\berase|\bdrop\b|reset|force"),
        };

        private static readonly OwnerSittingInfo[] AllSittings =
        {
            new OwnerSittingInfo { Kind = OwnerSittingKind.Go, Key = "go", Title = "Start the releases whose go is recorded in the ticket", Why = "a release starts only from you, for the product and version you named" },
            new OwnerSittingInfo { Kind = OwnerSittingKind.Release, Key = "release", Title = "Decide on releases, store submissions and public posts", Why = "a release or publication" },
            new OwnerSittingInfo { Kind = OwnerSittingKind.Money, Key = "money", Title = "Pay or change a subscription", Why = "money" },
            new OwnerSittingInfo { Kind = OwnerSittingKind.Account, Key = "account", Title = "Sign in, or work in a console under your account", Why = "an account or a secret" },
            new OwnerSittingInfo { Kind = OwnerSittingKind.Permission, Key = "permission", Title = "Give a permission", Why = "a permission" },
            new OwnerSittingInfo { Kind = OwnerSittingKind.Switch, Key = "switch", Title = "Turn on a switch you left off, for the check that needs it", Why = "a switch left off" },
            new OwnerSittingInfo { Kind = OwnerSittingKind.Physical, Key = "physical", Title = "Hands, ears or your own device", Why = "a physical act or the owner's own device" },
            new OwnerSittingInfo { Kind = OwnerSittingKind.Destructive, Key = "destructive", Title = "Confirm a step that removes something", Why = "a destructive step" },
            new OwnerSittingInfo { Kind = OwnerSittingKind.Unsorted, Key = "unsorted", Title = "Look through: no rule says an agent may do it", Why = "not recognised as reversible agent work" },
        };

        private static readonly Dictionary<OwnerSittingKind, OwnerSittingInfo> SittingByKind = AllSittings.ToDictionary(s => s.Kind);

        private static readonly Regex ExtVersionHintRegex = new Regex(@"(?<![\w.#])v?(\d+(?:\.\d+){1,3})(?![\w.])", Inv);
        private static readonly Regex ExtListingCueRegex = new Regex(@"\b(?:listing\s+(?:text|update|metadata|change|review|localization|screenshot|graphic)|store\s+listing|metadata\s+(?:update|change|review)|data\s+safety|app\s+content|content\s+rating|age\s+rating|privacy\s+policy\s+declaration|declarations?)\b", InvI);
        private static readonly Regex ExtBinaryCueRegex = new Regex(@"\b(?:aab|apk|versionCodes?|release\s+v?\d|resubmitted\s+release|production\s+\d{6,}|wear:production)\b", InvI);
        private static readonly Regex ExtInternalTrackRegex = new Regex(@"(?:^|:)internal$", InvI);
        private static readonly Regex ExtInternalNoteRegex = new Regex(@"(?:\b[a-z]+:internal\b|\binternal\s+(?:track|testing|test|release|review|channel)\b|\btrack\s+internal\b)", InvI);
        private static readonly Regex[] ExtWingetPrPatterns =
        {
            new Regex(@"github\.com/microsoft/winget-pkgs/pull/(?<n>\d+)", InvI),
            new Regex(@"(?:microsoft/)?winget-pkgs\s*(?:PR\s*)?#(?<n>\d+)", InvI),
            new Regex(@"\bwinget\b[^\r\n]{0,60}?\bPR\s*#?(?<n>\d+)", InvI),
        };
        private static readonly Regex ExtStagingWaitRegex = new Regex(@"awaiting the owner'?s manual", InvI);
        private static readonly Regex ExtStoreUrlRegex = new Regex(@"apps\.microsoft\.com/detail/(?<id>[A-Za-z0-9]{12})", InvI);
        private static readonly Regex ExtStoreHintRegex = new Regex(@"\b(?:microsoft\s+store|partner\s+center|msstore|(?<!\b(?:web|chrome|edge|play|add-?ons?)[\s-]+)store\s+(?:review|certification|submission|publish|publication)|msix\s+(?:review|certification|submission))\b", InvI);
        private static readonly Regex ExtStoreIdRegex = new Regex(@"^[A-Za-z0-9]{12}$", Inv);
        private static readonly Regex ExtPlayUrlRegex = new Regex(@"play\.google\.com/store/apps/details\?id=(?<id>[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+)", InvI);
        private static readonly Regex ExtPlayHintRegex = new Regex(@"\b(?:google\s+play|play\s+(?:console|store|review|policy|submission|publication|publishing))\b", InvI);
        private static readonly Regex ExtAppIdRegex = new Regex(@"^[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+$", Inv);
        private static readonly Regex ExtEdgeUrlRegex = new Regex(@"microsoftedge\.microsoft\.com/addons/(?:detail/(?:[^/\s]+/)?|getproductdetailsbycrxid/)(?<id>[a-p]{32})", InvI);
        private static readonly Regex ExtEdgeHintRegex = new Regex(@"\b(?:edge\s+add-?ons?|microsoft\s+edge\s+(?:store|add-?ons?|extension|review|submission|certification|publish|publication)|edge\s+(?:store|extension)\s+(?:review|submission|certification|publish|publication))\b", InvI);
        private static readonly Regex ExtChromeUrlRegex = new Regex(@"(?:chromewebstore\.google\.com|chrome\.google\.com/webstore)/detail/(?:[^/\s]+/)?(?<id>[a-p]{32})", InvI);
        private static readonly Regex ExtChromeHintRegex = new Regex(@"\b(?:chrome\s+web\s*store|chrome\s+(?:store|extension)\s+(?:review|submission|certification|publish|publication)|CWS\s+(?:review|submission))\b", InvI);
        private static readonly Regex ExtExtensionIdRegex = new Regex(@"^[a-p]{32}$", Inv);

        private static readonly Regex FenceLineRegex = new Regex(@"^\s*(`{3,}|~{3,})", Inv);
        private static readonly Regex DependsOnLineRegex = new Regex(@"(?m)\*\*Depends on:\*\*[ \t]*(?<v>[^\r\n]*(?:\r?\n(?![ \t]*(?:\r?$|#|\*\*|[-*+][ \t]|\||>))[^\r\n]*)*)", Inv);
        private static readonly Regex DependsOnListRegex = new Regex(@"(?m)\*\*Depends on:\*\*[ \t]*\r?\n(?:[ \t]*\r?\n)*(?<v>(?:[ \t]*[-*+][ \t][^\r\n]*(?:\r?\n|$))+)", Inv);
        private const string BlockerItemPattern = @"(?:[A-Za-z][A-Za-z0-9-]*:)?[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*";
        private const string BlockerSepPattern = @"\**(?:[ \t]*(?:[,;+&]|\band\b)[ \t]*(?:\r?\n[ \t]*)?|[ \t]+)\**";
        private static readonly Regex BlockerTokenRegex = new Regex(@"(?i)(?<![`<])(?:Blocker|Блокер)\s*:\s*\**\s*(?<list>" + BlockerItemPattern + "(?:" + BlockerSepPattern + BlockerItemPattern + ")*)", Inv);
        private static readonly Regex BlockerOneRegex = new Regex(@"(?<![A-Za-z0-9_:-])(?:(?<k>[A-Za-z][A-Za-z0-9-]*):)?(?<i>[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)", Inv);
        private static readonly Regex Section10Regex = new Regex(@"(?ms)^##\s+10\.[^\n]*\n(?<body>.+?)(?:\r?\n##\s|\z)", Inv);
        private static readonly Regex AnyQualifiedRefRegex = new Regex(@"(?<![A-Za-z0-9_:-])(?<k>[A-Za-z][A-Za-z0-9-]*):(?<i>[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)", Inv);

        private static readonly Regex PlatformAndroidRegex = new Regex(@"\b(?:android|wear\s*os|wearos|apk|aab|emulator|avd|google\s+play|play\s+store|phone|watch|tablet|adb|pixel)\b", InvI);
        private static readonly Regex PlatformWindowsRegex = new Regex(@"\b(?:windows|win\s*10|win\s*11|msix|winget|wpf|winforms|desktop|staging2?|stage\s+(?:machine|vm)|exe|installer|partner\s+center|microsoft\s+store|tray|powershell)\b", InvI);
        private static readonly Regex PlatformWebRegex = new Regex(@"\b(?:browser|chrome|edge|web\s*store|add-?on|extension|firefox|website|http|https|seo|web\s+app)\b", InvI);

        public static IReadOnlyList<OwnerSittingInfo> GetAllSittings() => AllSittings;
        public static OwnerSittingInfo GetSittingInfo(OwnerSittingKind kind) => SittingByKind.TryGetValue(kind, out OwnerSittingInfo? info) ? info : SittingByKind[OwnerSittingKind.Unsorted];
        public static string GetSittingKey(OwnerSittingKind kind) => GetSittingInfo(kind).Key;
        public static string GetSittingTitle(OwnerSittingKind kind) => GetSittingInfo(kind).Title;
        public static string FlattenText(string? text) => string.IsNullOrEmpty(text) ? string.Empty : WhitespaceRegex.Replace(text, " ").Trim();
        public static string ComputeShortHash(string text) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text ?? string.Empty))).Substring(0, 8).ToLowerInvariant();

        /// <summary>Exact parity with Get-QuizShareKey in _quiz-questions.ps1.</summary>
        public static string ComputeShareKey(string? text, IEnumerable<string>? idPrefixes = null)
        {
            string flat = (text ?? string.Empty).Replace("`", string.Empty, StringComparison.Ordinal).Replace("*", string.Empty, StringComparison.Ordinal);
            if (idPrefixes != null)
            {
                string[] ordered = idPrefixes.Where(p => !string.IsNullOrEmpty(p)).Distinct(StringComparer.OrdinalIgnoreCase).OrderByDescending(p => p.Length).Select(Regex.Escape).ToArray();
                if (ordered.Length > 0)
                {
                    string pattern = @"(?<![A-Za-z0-9])(?:[a-z][a-z0-9_-]*:)?(?:" + string.Join("|", ordered) + @")\d{3,}(?:_[a-z0-9-]+)?(?![A-Za-z0-9])";
                    flat = Regex.Replace(flat, pattern, "<id>", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
                }
            }
            return FlattenText(flat).TrimEnd('.', ' ').ToLowerInvariant();
        }

        public static string GetEntryDay(string? updated, IReadOnlyList<string> lines)
        {
            if (lines != null)
            {
                for (int i = 0; i < lines.Count; i++)
                {
                    string line = lines[i] ?? string.Empty;
                    Match em = EntryCommentRegex.Match(line);
                    if (em.Success) return em.Groups[1].Value;
                    if (line.StartsWith("## ", StringComparison.Ordinal) || string.Equals(line, "##", StringComparison.Ordinal)) break;
                }
            }
            Match dm = AnyDateRegex.Match(updated ?? string.Empty);
            return dm.Success ? dm.Value : string.Empty;
        }

        public static IReadOnlyList<ParsedQuestionBlock> ParseQuestionBlocks(IReadOnlyList<string> lines)
        {
            var result = new List<ParsedQuestionBlock>();
            if (lines == null || lines.Count == 0) return result;

            string? curVersion = null, curDate = null;
            string curAnswered = string.Empty;
            List<string>? curQuestions = null, curMalformed = null, curActions = null, curApprovals = null;
            List<ParsedBlockQuestion>? curQDetails = null;
            List<ApprovalDraft>? curApprovalDrafts = null;
            int activeQIdx = -1, activeApproveIdx = -1;
            List<QuizQuestionOption>? activeQOptions = null;

            void FlushQ()
            {
                if (activeQIdx >= 0 && curQDetails != null && activeQOptions != null && activeQIdx < curQDetails.Count)
                {
                    curQDetails[activeQIdx] = new ParsedBlockQuestion { Text = curQDetails[activeQIdx].Text, Options = activeQOptions.ToArray() };
                }
                activeQIdx = -1;
                activeQOptions = null;
            }

            void FlushBlock()
            {
                if (curVersion == null || curQuestions == null || curQDetails == null || curMalformed == null || curActions == null || curApprovals == null || curApprovalDrafts == null) return;
                FlushQ();
                result.Add(new ParsedQuestionBlock
                {
                    Version = curVersion, Date = curDate ?? string.Empty, Answered = curAnswered,
                    Questions = curQuestions.ToArray(), QuestionDetails = curQDetails.ToArray(),
                    MalformedQuestions = curMalformed.ToArray(), Actions = curActions.ToArray(),
                    Approvals = curApprovals.ToArray(), ApprovalDetails = curApprovalDrafts.Select(d => d.Build()).ToArray(),
                });
                curVersion = null; curDate = null; curAnswered = string.Empty;
                curQuestions = null; curQDetails = null; curMalformed = null; curActions = null; curApprovals = null; curApprovalDrafts = null;
                activeApproveIdx = -1;
            }

            for (int i = 0; i < lines.Count; i++)
            {
                string line = lines[i] ?? string.Empty;
                Match hm = QuestionHeadingRegex.Match(line);
                if (hm.Success)
                {
                    FlushBlock();
                    curVersion = hm.Groups[1].Value;
                    curDate = hm.Groups[2].Value;
                    Match am = QuestionAnsweredRegex.Match(hm.Groups[3].Value);
                    curAnswered = am.Success ? am.Groups[1].Value : string.Empty;
                    curQuestions = new List<string>(); curQDetails = new List<ParsedBlockQuestion>(); curMalformed = new List<string>();
                    curActions = new List<string>(); curApprovals = new List<string>(); curApprovalDrafts = new List<ApprovalDraft>();
                    continue;
                }
                if (curVersion != null && SectionEdgeLevel3Regex.IsMatch(line)) { FlushBlock(); continue; }
                if (curVersion == null || curQuestions == null || curQDetails == null || curMalformed == null || curActions == null || curApprovals == null || curApprovalDrafts == null) continue;

                Match sub = SubBulletLineRegex.Match(line);
                if (sub.Success)
                {
                    string subText = sub.Groups[1].Value.Trim();
                    if (activeQIdx >= 0 && activeQOptions != null)
                    {
                        // The rationale line is not an answer the owner can pick.
                        if (!subText.StartsWith("Why owner must choose", StringComparison.OrdinalIgnoreCase)) activeQOptions.Add(ParseQuestionOption(subText));
                    }
                    else if (activeApproveIdx >= 0 && activeApproveIdx < curApprovalDrafts.Count) ApplyApprovalSubBullet(curApprovalDrafts[activeApproveIdx], subText);
                    continue;
                }

                Match qm = BlockQLineRegex.Match(line);
                if (qm.Success)
                {
                    FlushQ(); activeApproveIdx = -1;
                    string qt = qm.Groups[1].Value;
                    curQuestions.Add(qt);
                    curQDetails.Add(new ParsedBlockQuestion { Text = qt, Options = Array.Empty<QuizQuestionOption>() });
                    activeQIdx = curQDetails.Count - 1;
                    activeQOptions = new List<QuizQuestionOption>();
                    continue;
                }
                if (BlockQMalformedRegex.IsMatch(line)) { FlushQ(); activeApproveIdx = -1; curMalformed.Add(line.Trim()); continue; }
                Match dm = BlockDoLineRegex.Match(line);
                if (dm.Success) { FlushQ(); activeApproveIdx = -1; curActions.Add(dm.Groups[1].Value); continue; }
                Match apm = BlockApproveLineRegex.Match(line);
                if (apm.Success)
                {
                    FlushQ();
                    string apText = apm.Groups[1].Value;
                    curApprovals.Add(apText);
                    curApprovalDrafts.Add(new ApprovalDraft { SummaryLine = apText });
                    activeApproveIdx = curApprovalDrafts.Count - 1;
                    continue;
                }
                if (!string.IsNullOrWhiteSpace(line)) { FlushQ(); activeApproveIdx = -1; }
            }

            FlushBlock();
            return result;
        }

        public static QuizQuestionOption ParseQuestionOption(string rawText)
        {
            string raw = FlattenText(rawText);
            bool recommended = RecommendedMarkerRegex.IsMatch(raw);
            string cleaned = (recommended ? FlattenText(RecommendedMarkerRegex.Replace(raw, " ")) : raw).TrimEnd('-', ';', ' ');
            string label = cleaned, consequence = string.Empty;
            int dashIdx = cleaned.IndexOf(" - ", StringComparison.Ordinal);
            if (dashIdx > 0)
            {
                label = cleaned.Substring(0, dashIdx).Trim().Replace("**", string.Empty, StringComparison.Ordinal);
                consequence = cleaned.Substring(dashIdx + 3).Trim();
            }
            else
            {
                int colonIdx = cleaned.IndexOf(": ", StringComparison.Ordinal);
                if (colonIdx > 0 && colonIdx <= 60)
                {
                    label = cleaned.Substring(0, colonIdx).Trim().Replace("**", string.Empty, StringComparison.Ordinal);
                    consequence = cleaned.Substring(colonIdx + 2).Trim();
                }
            }
            return new QuizQuestionOption { Label = label, Consequence = consequence, IsRecommended = recommended, RawText = raw };
        }

        public static IReadOnlyList<string> ParseNoteQuestions(string? note) => ExtractNoteMatches(note, NoteQuestionRegex, false);
        public static IReadOnlyList<string> ParseNoteActions(string? note) => ExtractNoteMatches(FlattenText(note), NoteActionRegex, true);
        public static IReadOnlyList<string> ParseNoteApprovals(string? note) => ExtractNoteMatches(FlattenText(note), NoteApprovalRegex, true);

        private static IReadOnlyList<string> ExtractNoteMatches(string? input, Regex rx, bool trimTrailing)
        {
            if (string.IsNullOrEmpty(input)) return Array.Empty<string>();
            var list = new List<string>();
            foreach (Match m in rx.Matches(input))
            {
                string val = FlattenText(m.Groups[1].Value);
                if (trimTrailing) val = val.TrimEnd(';', ' ');
                if (!string.IsNullOrEmpty(val)) list.Add(val);
            }
            return list;
        }

        public static IReadOnlyList<ParsedDecisionBlock> ParseDecisionBlocks(IReadOnlyList<string> lines)
        {
            var result = new List<ParsedDecisionBlock>();
            if (lines == null || lines.Count == 0) return result;
            string? curDate = null;
            List<ParsedDecisionEntry>? curEntries = null;
            void Flush() { if (curDate != null && curEntries != null) { result.Add(new ParsedDecisionBlock { Date = curDate, Entries = curEntries.ToArray() }); curDate = null; curEntries = null; } }

            for (int i = 0; i < lines.Count; i++)
            {
                string line = lines[i] ?? string.Empty;
                Match hm = DecisionHeadingRegex.Match(line);
                if (hm.Success) { Flush(); curDate = hm.Groups[1].Value; curEntries = new List<ParsedDecisionEntry>(); continue; }
                if (curDate != null && SectionEdgeLevel3Regex.IsMatch(line)) { Flush(); continue; }
                if (curDate == null || curEntries == null) continue;
                Match em = DecisionEntryRegex.Match(line);
                if (em.Success) curEntries.Add(new ParsedDecisionEntry { Subject = em.Groups[1].Value.Trim(), Answer = em.Groups[2].Value.Trim() });
            }
            Flush();
            return result;
        }

        public static IReadOnlyList<string> ParseDeferredActions(IReadOnlyList<string> lines, string? entryDay, IReadOnlyDictionary<string, string>? completedWithResultDate)
        {
            IReadOnlyList<ParsedDecisionBlock> blocks = ParseDecisionBlocks(lines);
            if (blocks.Count == 0) return Array.Empty<string>();
            string maxDate = blocks.Select(b => b.Date).OrderBy(d => d, StringComparer.Ordinal).Last();
            if (!string.IsNullOrEmpty(entryDay) && string.CompareOrdinal(maxDate, entryDay) < 0) return Array.Empty<string>();

            var deferred = new List<string>();
            foreach (ParsedDecisionBlock block in blocks)
            {
                if (!string.Equals(block.Date, maxDate, StringComparison.Ordinal)) continue;
                foreach (ParsedDecisionEntry entry in block.Entries)
                {
                    bool isAction = DoPrefixRegex.IsMatch(entry.Subject) || (!QPrefixRegex.IsMatch(entry.Subject) && !entry.Subject.TrimEnd().EndsWith("?", StringComparison.Ordinal));
                    if (!isAction || !DeferAnswerRegex.IsMatch(entry.Answer)) continue;
                    string clean = FlattenText(DoPrefixRegex.Replace(entry.Subject, string.Empty));
                    string subKey = ComputeShareKey(clean, null);
                    if (completedWithResultDate != null && completedWithResultDate.TryGetValue(subKey, out string? doneDate) && string.CompareOrdinal(doneDate, block.Date) >= 0) continue;
                    deferred.Add(clean);
                }
            }
            return deferred;
        }

        public static ParsedQuestionBlock? GetNewestOpenBlock(IReadOnlyList<ParsedQuestionBlock> blocks)
        {
            if (blocks == null || blocks.Count == 0) return null;
            ParsedQuestionBlock? best = null;
            for (int i = 0; i < blocks.Count; i++)
            {
                if (!blocks[i].IsAnswered && (best == null || string.CompareOrdinal(blocks[i].Date, best.Date) >= 0)) best = blocks[i];
            }
            return best;
        }

        public static string GetBlockStaleReason(ParsedQuestionBlock block, string? note, string? entryDay)
        {
            if (!string.IsNullOrEmpty(entryDay) && string.CompareOrdinal(block.Date, entryDay) < 0) return $"dated {block.Date}, older than the block entry {entryDay}";
            var flatSet = new HashSet<string>(block.Questions.Select(FlattenText), StringComparer.Ordinal);
            foreach (string nq in ParseNoteQuestions(note))
            {
                if (!flatSet.Contains(nq)) return $"missing the note's Q: '{nq}'";
            }
            return string.Empty;
        }

        public static ParsedOpenQuizSources ParseOpenQuizSources(string? note, string? updated, IReadOnlyList<string> lines, bool includeCurrentBlock = true)
        {
            IReadOnlyList<string> safeLines = lines ?? Array.Empty<string>();
            string day = GetEntryDay(updated, safeLines);
            IReadOnlyList<ParsedQuestionBlock> blocks = ParseQuestionBlocks(safeLines);

            var answered = new HashSet<string>(StringComparer.Ordinal);
            foreach (ParsedQuestionBlock block in blocks)
            {
                if (block.Version != "v1" || !block.IsAnswered || string.CompareOrdinal(block.Date, day) < 0 || string.CompareOrdinal(block.Answered, day) < 0) continue;
                foreach (string q in block.Questions) answered.Add(FlattenText(q));
            }

            // A recorded quiz decision settles its question even while the block stays open for other items (a DO:, an APPROVE:).
            var decidedOn = new Dictionary<string, string>(StringComparer.Ordinal);
            foreach (ParsedDecisionBlock db in ParseDecisionBlocks(safeLines))
            {
                if (!string.IsNullOrEmpty(day) && string.CompareOrdinal(db.Date, day) < 0) continue;
                foreach (ParsedDecisionEntry e in db.Entries)
                {
                    if (!QPrefixRegex.IsMatch(e.Subject) && (DoPrefixRegex.IsMatch(e.Subject) || !e.Subject.TrimEnd().EndsWith('?'))) continue;
                    string key = ComputeShareKey(FlattenText(QPrefixRegex.Replace(e.Subject, string.Empty)), null);
                    if (!decidedOn.TryGetValue(key, out string? known) || string.CompareOrdinal(db.Date, known) > 0) decidedOn[key] = db.Date;
                }
            }
            var noteQuestions = ParseNoteQuestions(note).Where(q => !answered.Contains(q) && !decidedOn.ContainsKey(ComputeShareKey(q, null))).ToList();

            int ownerLevel = 0;
            bool freshAction = false, freshApproval = false;
            var completedActions = new HashSet<string>(StringComparer.Ordinal);
            var completedActionKeys = new HashSet<string>(StringComparer.Ordinal);
            var completedWithResultDate = new Dictionary<string, string>(StringComparer.Ordinal);
            var ownerActions = new List<string>();
            var completedApprovals = new HashSet<string>(StringComparer.Ordinal);
            var completedApprovalKeys = new HashSet<string>(StringComparer.Ordinal);
            var ownerApprovals = new List<string>();

            for (int i = 0; i < safeLines.Count; i++)
            {
                string line = safeLines[i] ?? string.Empty;
                Match sh = SectionHeadingAnyRegex.Match(line);
                if (sh.Success)
                {
                    if (sh.Groups[1].Value.Length <= ownerLevel) ownerLevel = 0;
                    Match oh = OwnerInputsHeadingRegex.Match(line);
                    if (oh.Success) ownerLevel = oh.Groups[1].Value.Length;
                }
                if (ownerLevel == 0) continue;

                Match appMatch = OwnerApproveLineRegex.Match(line);
                if (appMatch.Success)
                {
                    string approval = appMatch.Groups[1].Value;
                    Match marked = OwnerApprovedMarkRegex.Match(approval);
                    if (marked.Success)
                    {
                        string appText = FlattenText(marked.Groups[1].Value);
                        if (string.CompareOrdinal(marked.Groups[2].Value, day) >= 0) { freshApproval = true; completedApprovals.Add(appText); completedApprovalKeys.Add(ComputeShareKey(appText, null)); }
                    }
                    else ownerApprovals.Add(approval);
                    continue;
                }

                Match doMatch = OwnerDoLineRegex.Match(line);
                if (!doMatch.Success) continue;
                string action = doMatch.Groups[1].Value;
                Match doMarked = OwnerDoMarkRegex.Match(action);
                if (doMarked.Success)
                {
                    string actText = FlattenText(doMarked.Groups[1].Value);
                    string markDate = doMarked.Groups[2].Value;
                    string resultText = doMarked.Groups[3].Success ? doMarked.Groups[3].Value.Trim() : string.Empty;
                    string actKey = ComputeShareKey(actText, null);
                    if (!string.IsNullOrWhiteSpace(resultText) && (!completedWithResultDate.TryGetValue(actKey, out string? existing) || string.CompareOrdinal(markDate, existing) > 0))
                        completedWithResultDate[actKey] = markDate;
                    if (string.CompareOrdinal(markDate, day) >= 0) { freshAction = true; completedActions.Add(actText); completedActionKeys.Add(actKey); }
                }
                else ownerActions.Add(action);
            }

            var noteActions = ParseNoteActions(note).Where(a =>
            {
                string flat = FlattenText(a);
                return !(includeCurrentBlock ? (completedActions.Contains(flat) || completedActionKeys.Contains(ComputeShareKey(flat, null))) : freshAction);
            }).ToList();

            var noteApprovals = ParseNoteApprovals(note).Where(a =>
            {
                string flat = FlattenText(a);
                return !(includeCurrentBlock ? (completedApprovals.Contains(flat) || completedApprovalKeys.Contains(ComputeShareKey(flat, null))) : freshApproval);
            }).ToList();

            IReadOnlyList<string> deferredActions = ParseDeferredActions(safeLines, day, completedWithResultDate);
            string blockState = "none", blockReason = "no question block";
            var blockQuestions = new List<string>();
            var blockQuestionDetails = new List<ParsedBlockQuestion>();
            var blockActions = new List<string>();
            var blockApprovals = new List<string>();
            var blockApprovalDetails = new List<ParsedApprovalSummary>();

            if (blocks.Count > 0)
            {
                ParsedQuestionBlock? current = GetNewestOpenBlock(blocks);
                if (current == null) { blockState = "answered"; blockReason = string.Empty; }
                else if (current.Version != "v1") { blockReason = $"version {current.Version} is not v1"; }
                else
                {
                    string stale = GetBlockStaleReason(current, note, day);
                    if (!string.IsNullOrEmpty(stale)) { blockState = "stale"; blockReason = stale; }
                    else
                    {
                        blockState = "current"; blockReason = string.Empty;
                        if (includeCurrentBlock)
                        {
                            for (int qi = 0; qi < current.Questions.Count; qi++)
                            {
                                if (decidedOn.TryGetValue(ComputeShareKey(FlattenText(current.Questions[qi]), null), out string? on) && string.CompareOrdinal(on, current.Date) >= 0) continue;
                                blockQuestions.Add(current.Questions[qi]);
                                if (qi < current.QuestionDetails.Count) blockQuestionDetails.Add(current.QuestionDetails[qi]);
                            }
                            foreach (string action in current.Actions)
                            {
                                string flat = FlattenText(action);
                                if (!completedActions.Contains(flat) && !completedActionKeys.Contains(ComputeShareKey(flat, null))) blockActions.Add(action);
                            }
                            for (int ai = 0; ai < current.Approvals.Count; ai++)
                            {
                                string flat = FlattenText(current.Approvals[ai]);
                                if (!completedApprovals.Contains(flat) && !completedApprovalKeys.Contains(ComputeShareKey(flat, null)))
                                {
                                    blockApprovals.Add(current.Approvals[ai]);
                                    if (ai < current.ApprovalDetails.Count) blockApprovalDetails.Add(current.ApprovalDetails[ai]);
                                }
                            }
                        }
                    }
                }
            }

            return new ParsedOpenQuizSources
            {
                NoteQuestions = noteQuestions, BlockQuestions = blockQuestions, BlockQuestionDetails = blockQuestionDetails,
                NoteActions = noteActions, OwnerActions = ownerActions, BlockActions = blockActions, DeferredActions = deferredActions,
                NoteApprovals = noteApprovals, OwnerApprovals = ownerApprovals, BlockApprovals = blockApprovals, BlockApprovalDetails = blockApprovalDetails,
                BlockState = blockState, BlockReason = blockReason, EntryDay = day,
            };
        }

        public static ParsedApprovalSummary ExtractApprovalSixLineCard(IReadOnlyList<string> lines, ParsedApprovalSummary? blockSummary, string summaryLine)
        {
            string whatItIs = blockSummary?.WhatItIs ?? string.Empty;
            string whoNeedsIt = blockSummary?.WhoNeedsIt ?? string.Empty;
            string whatUserWillSee = blockSummary?.WhatUserWillSee ?? string.Empty;
            string notIncluded = blockSummary?.NotIncluded ?? string.Empty;
            string sizeAndRisk = blockSummary?.SizeAndRisk ?? string.Empty;
            string openChoices = blockSummary?.OpenChoices ?? string.Empty;

            if (lines != null && lines.Count > 0 &&
                (string.IsNullOrEmpty(whatItIs) || string.IsNullOrEmpty(whoNeedsIt) || string.IsNullOrEmpty(whatUserWillSee) ||
                 string.IsNullOrEmpty(notIncluded) || string.IsNullOrEmpty(sizeAndRisk) || string.IsNullOrEmpty(openChoices)))
            {
                Dictionary<int, string> bySection = ReadNumberedH2Sections(lines);
                if (string.IsNullOrEmpty(whatItIs)) whatItIs = ExtractCompactSection(bySection, 1);
                if (string.IsNullOrEmpty(whoNeedsIt)) whoNeedsIt = ExtractCompactSection(bySection, 2);
                if (string.IsNullOrEmpty(whatUserWillSee)) whatUserWillSee = ExtractCompactSection(bySection, 3);
                if (string.IsNullOrEmpty(notIncluded)) notIncluded = ExtractCompactSection(bySection, 4);
                if (string.IsNullOrEmpty(sizeAndRisk)) sizeAndRisk = ExtractCompactSection(bySection, 5);
                if (string.IsNullOrEmpty(openChoices)) openChoices = ExtractCompactSection(bySection, 7);
            }

            return new ParsedApprovalSummary
            {
                SummaryLine = !string.IsNullOrWhiteSpace(summaryLine) ? summaryLine : (blockSummary?.SummaryLine ?? string.Empty),
                WhatItIs = whatItIs, WhoNeedsIt = whoNeedsIt, WhatUserWillSee = whatUserWillSee,
                NotIncluded = notIncluded, SizeAndRisk = sizeAndRisk, OpenChoices = openChoices,
            };
        }

        public static OwnerActClassification ClassifyOwnerAct(string? text)
        {
            string normalized = ReleaseBuildClassStripRegex.Replace(text ?? string.Empty, "optimized $1");
            for (int i = 0; i < OwnerActRules.Length; i++)
            {
                if (OwnerActRules[i].Pattern.IsMatch(normalized)) return new OwnerActClassification { IsOwner = true, Why = OwnerActRules[i].Why };
            }
            return AgentActRegex.IsMatch(normalized)
                ? new OwnerActClassification { IsOwner = false, Why = "reversible work on a test machine or a local build" }
                : new OwnerActClassification { IsOwner = true, Why = "not recognised as reversible agent work" };
        }

        public static OwnerSittingKind ClassifySitting(string? text)
        {
            string normalized = ReleaseBuildSittingStripRegex.Replace(text ?? string.Empty, " ");
            if (SwitchExplicitRegex.IsMatch(normalized)) return OwnerSittingKind.Switch;

            OwnerSittingKind best = OwnerSittingKind.Unsorted;
            int bestCount = 0;
            for (int i = 0; i < OwnerActRules.Length; i++)
            {
                OwnerRule rule = OwnerActRules[i];
                int count = rule.Pattern.Matches(normalized).Count;
                if (count <= bestCount || (bestCount > 0 && rule.Kind == OwnerSittingKind.Destructive)) continue;
                bestCount = count;
                best = rule.Kind;
            }
            return best == OwnerSittingKind.Release && OwnerGoRegex.IsMatch(normalized) ? OwnerSittingKind.Go : best;
        }

        public static string ParseNotBeforeDate(string? text)
        {
            if (string.IsNullOrEmpty(text)) return string.Empty;
            Match m = NotBeforeRegex.Match(text);
            return m.Success ? m.Groups[1].Value : string.Empty;
        }

        public static IReadOnlyList<string> ParseDeviceChecks(IReadOnlyList<string> lines)
        {
            if (lines == null || lines.Count == 0) return Array.Empty<string>();
            var checks = new List<string>();
            for (int i = 0; i < lines.Count; i++)
            {
                Match m = DeviceCheckRegex.Match(lines[i] ?? string.Empty);
                if (m.Success) checks.Add(m.Groups[1].Value.TrimEnd());
            }
            return checks;
        }

        public static ManualTestPlatform InferManualTestPlatform(IReadOnlyList<string>? canonOverlays, IReadOnlyList<string>? deviceChecks, string? title = null)
        {
            string combined = string.Join(" ", (deviceChecks ?? Array.Empty<string>()).Concat(new[] { title ?? string.Empty }));
            if (!string.IsNullOrWhiteSpace(combined))
            {
                if (PlatformAndroidRegex.IsMatch(combined)) return ManualTestPlatform.Android;
                if (PlatformWindowsRegex.IsMatch(combined)) return ManualTestPlatform.Windows;
                if (PlatformWebRegex.IsMatch(combined)) return ManualTestPlatform.Web;
            }
            if (canonOverlays != null)
            {
                for (int i = 0; i < canonOverlays.Count; i++)
                {
                    string ov = (canonOverlays[i] ?? string.Empty).Trim().ToUpperInvariant();
                    if (ov == "B") return ManualTestPlatform.Android;
                    if (ov == "A" || ov == "C") return ManualTestPlatform.Windows;
                    if (ov == "D" || ov == "E") return ManualTestPlatform.Web;
                }
            }
            return ManualTestPlatform.Other;
        }

        public static IReadOnlyList<ExternalTargetInfo> ParseExternalTargets(string? statusNote, IReadOnlyList<ExternalChannelConfig>? channels = null)
        {
            string note = statusNote ?? string.Empty;
            if (string.IsNullOrWhiteSpace(note)) return Array.Empty<ExternalTargetInfo>();

            IReadOnlyList<ExternalChannelConfig> safeChannels = channels ?? Array.Empty<ExternalChannelConfig>();
            Match vhMatch = ExtVersionHintRegex.Match(note);
            string vh = vhMatch.Success ? vhMatch.Groups[1].Value : string.Empty;
            var targets = new List<ExternalTargetInfo>();
            bool isStagingWait = ExtStagingWaitRegex.IsMatch(note);

            // 1. winget-pkgs pull requests
            var seenPrs = new HashSet<int>();
            foreach (Regex pat in ExtWingetPrPatterns)
            {
                foreach (Match m in pat.Matches(note))
                {
                    if (int.TryParse(m.Groups["n"].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out int pr) && pr > 0 && seenPrs.Add(pr))
                        targets.Add(new ExternalTargetInfo { Kind = "winget-pr", Key = $"winget:{pr}", Ref = $"microsoft/winget-pkgs#{pr}", VersionHint = vh });
                }
            }

            // 2. Microsoft Store / Partner Center
            MatchCollection storeUrls = ExtStoreUrlRegex.Matches(note);
            if (!isStagingWait && (storeUrls.Count > 0 || ExtStoreHintRegex.IsMatch(note)))
            {
                var seenStore = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (Match m in storeUrls)
                {
                    string sid = m.Groups["id"].Value;
                    if (ExtStoreIdRegex.IsMatch(sid) && seenStore.Add(sid)) targets.Add(new ExternalTargetInfo { Kind = "msstore", Key = $"msstore:{sid}", Ref = $"msstore:{sid}", VersionHint = vh });
                }
                if (seenStore.Count == 0)
                {
                    foreach (ExternalChannelConfig ch in safeChannels.Where(c => c.Kind == "msstore" && ExtStoreIdRegex.IsMatch(c.StoreId)))
                        if (seenStore.Add(ch.StoreId)) targets.Add(new ExternalTargetInfo { Kind = "msstore", Key = $"msstore:{ch.StoreId}", Ref = $"msstore:{ch.StoreId}", VersionHint = vh });
                }
            }

            // 3. Google Play
            MatchCollection playUrls = ExtPlayUrlRegex.Matches(note);
            bool hasPlayHint = playUrls.Count > 0 || ExtPlayHintRegex.IsMatch(note);
            bool playListingOnly = hasPlayHint && ExtListingCueRegex.IsMatch(note) && !ExtBinaryCueRegex.IsMatch(note);
            if (hasPlayHint)
            {
                var seenPlay = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (Match m in playUrls)
                {
                    string appId = m.Groups["id"].Value;
                    if (!ExtAppIdRegex.IsMatch(appId)) continue;
                    var tracks = safeChannels.Where(c => c.Kind == "play" && c.Id == appId)
                        .Select(c => string.IsNullOrEmpty(c.Track) ? "production" : c.Track)
                        .Where(tr => IsPlayTrackAllowed(tr, note)).ToList();
                    if (tracks.Count == 0) tracks.Add("production");
                    foreach (string tr in tracks)
                        if (seenPlay.Add($"{appId}/{tr}")) targets.Add(new ExternalTargetInfo { Kind = "play", Key = $"play:{appId}/{tr}", Ref = $"play:{appId} ({tr})", VersionHint = vh, ListingOnly = playListingOnly });
                }
                if (seenPlay.Count == 0)
                {
                    foreach (ExternalChannelConfig ch in safeChannels.Where(c => c.Kind == "play" && ExtAppIdRegex.IsMatch(c.Id)))
                    {
                        string tr = string.IsNullOrEmpty(ch.Track) ? "production" : ch.Track;
                        if (IsPlayTrackAllowed(tr, note) && seenPlay.Add($"{ch.Id}/{tr}"))
                            targets.Add(new ExternalTargetInfo { Kind = "play", Key = $"play:{ch.Id}/{tr}", Ref = $"play:{ch.Id} ({tr})", VersionHint = vh, ListingOnly = playListingOnly });
                    }
                }
            }

            // 4. Microsoft Edge Add-ons
            MatchCollection edgeUrls = ExtEdgeUrlRegex.Matches(note);
            if (edgeUrls.Count > 0 || (!isStagingWait && ExtEdgeHintRegex.IsMatch(note)))
            {
                var seenEdge = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (Match m in edgeUrls)
                {
                    string eid = m.Groups["id"].Value.ToLowerInvariant();
                    if (ExtExtensionIdRegex.IsMatch(eid) && seenEdge.Add(eid)) targets.Add(new ExternalTargetInfo { Kind = "edge", Key = $"edge:{eid}", Ref = $"edge:{eid}", VersionHint = vh });
                }
                if (seenEdge.Count == 0)
                {
                    foreach (ExternalChannelConfig ch in safeChannels.Where(c => c.Kind == "edge"))
                    {
                        string eid = (ch.Id ?? string.Empty).ToLowerInvariant();
                        if (ExtExtensionIdRegex.IsMatch(eid) && seenEdge.Add(eid)) targets.Add(new ExternalTargetInfo { Kind = "edge", Key = $"edge:{eid}", Ref = $"edge:{eid}", VersionHint = vh });
                    }
                }
            }

            // 5. Chrome Web Store
            MatchCollection chromeUrls = ExtChromeUrlRegex.Matches(note);
            if (chromeUrls.Count > 0 || (!isStagingWait && ExtChromeHintRegex.IsMatch(note)))
            {
                IEnumerable<string> rawIds = chromeUrls.Count > 0
                    ? chromeUrls.Cast<Match>().Select(m => m.Groups["id"].Value.ToLowerInvariant())
                    : safeChannels.Where(c => c.Kind == "chrome").Select(c => (c.Id ?? string.Empty).ToLowerInvariant());
                string[] validIds = rawIds.Where(id => ExtExtensionIdRegex.IsMatch(id)).Distinct(StringComparer.Ordinal).ToArray();
                if (validIds.Length == 0) validIds = new[] { string.Empty };
                foreach (string cid in validIds) targets.Add(new ExternalTargetInfo { Kind = "chrome", Key = $"chrome:{cid}", Ref = $"chrome:{cid}", VersionHint = vh });
            }

            return targets;
        }

        public static string StripFencedCodeBlocks(string? text)
        {
            if (string.IsNullOrEmpty(text)) return string.Empty;
            var sb = new StringBuilder(text.Length);
            bool inFence = false;
            char fenceChar = '\0';
            int fenceLen = 0;
            foreach (string line in text.Replace("\r\n", "\n", StringComparison.Ordinal).Split('\n'))
            {
                Match m = FenceLineRegex.Match(line);
                if (m.Success)
                {
                    string marker = m.Groups[1].Value;
                    if (!inFence) { inFence = true; fenceChar = marker[0]; fenceLen = marker.Length; continue; }
                    if (marker[0] == fenceChar && marker.Length >= fenceLen) { inFence = false; continue; }
                }
                if (!inFence) sb.Append(line).Append('\n');
            }
            return sb.ToString();
        }

        public static IReadOnlyList<(string RepoKey, string TicketId)> ExtractBlockerRefs(string selfRepoKey, string selfTicketId, IReadOnlyList<string>? selfFormerIds, string? specText, string? statusNote, Regex localIdRegex)
        {
            var results = new List<(string RepoKey, string TicketId)>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var selfIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { selfTicketId };
            if (selfFormerIds != null) foreach (string fid in selfFormerIds) if (!string.IsNullOrWhiteSpace(fid)) selfIds.Add(fid);

            void TryAdd(string repo, string id)
            {
                if (string.IsNullOrWhiteSpace(repo) || string.IsNullOrWhiteSpace(id)) return;
                if (string.Equals(repo, selfRepoKey, StringComparison.OrdinalIgnoreCase) && selfIds.Contains(id)) return;
                if (seen.Add(string.Concat(repo, ":", id))) results.Add((repo, id));
            }

            string specNoFences = StripFencedCodeBlocks(specText);
            string note = statusNote ?? string.Empty;
            string? dependsOn = ExtractDependsOnValue(specNoFences);
            if (!string.IsNullOrEmpty(dependsOn))
            {
                foreach (Match qm in AnyQualifiedRefRegex.Matches(dependsOn)) TryAdd(qm.Groups["k"].Value.ToLowerInvariant(), qm.Groups["i"].Value);
                foreach (Match lm in Regex.Matches(AnyQualifiedRefRegex.Replace(dependsOn, " "), @"\b[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*\b"))
                    if (localIdRegex.IsMatch(lm.Value)) TryAdd(selfRepoKey, lm.Value);
            }

            Match sec10 = Section10Regex.Match(specNoFences);
            string localText = sec10.Success ? sec10.Groups["body"].Value + "\n" + note : note;
            foreach (Match tm in BlockerTokenRegex.Matches(localText))
                foreach (Match item in BlockerOneRegex.Matches(tm.Groups["list"].Value))
                    if (string.IsNullOrEmpty(item.Groups["k"].Value) && localIdRegex.IsMatch(item.Groups["i"].Value)) TryAdd(selfRepoKey, item.Groups["i"].Value);

            foreach (string src in new[] { specNoFences, note })
            {
                if (string.IsNullOrEmpty(src)) continue;
                foreach (Match tm in BlockerTokenRegex.Matches(src))
                    foreach (Match item in BlockerOneRegex.Matches(tm.Groups["list"].Value))
                        if (!string.IsNullOrEmpty(item.Groups["k"].Value)) TryAdd(item.Groups["k"].Value.ToLowerInvariant(), item.Groups["i"].Value);
            }
            return results;
        }

        private static string? ExtractDependsOnValue(string specNoFences)
        {
            if (string.IsNullOrEmpty(specNoFences)) return null;
            Match line = DependsOnLineRegex.Match(specNoFences);
            if (!line.Success) return null;
            if (!string.IsNullOrWhiteSpace(line.Groups["v"].Value)) return line.Groups["v"].Value;
            Match list = DependsOnListRegex.Match(specNoFences);
            return list.Success ? list.Groups["v"].Value : string.Empty;
        }

        private static bool IsPlayTrackAllowed(string track, string note)
            => !ExtInternalTrackRegex.IsMatch(track) || (!string.IsNullOrWhiteSpace(note) && ExtInternalNoteRegex.IsMatch(note));

        private sealed class ApprovalDraft
        {
            public string SummaryLine = string.Empty, WhatItIs = string.Empty, WhoNeedsIt = string.Empty;
            public string WhatUserWillSee = string.Empty, NotIncluded = string.Empty, SizeAndRisk = string.Empty, OpenChoices = string.Empty;
            public ParsedApprovalSummary Build() => new ParsedApprovalSummary
            {
                SummaryLine = SummaryLine, WhatItIs = WhatItIs, WhoNeedsIt = WhoNeedsIt,
                WhatUserWillSee = WhatUserWillSee, NotIncluded = NotIncluded, SizeAndRisk = SizeAndRisk, OpenChoices = OpenChoices,
            };
        }

        private static void ApplyApprovalSubBullet(ApprovalDraft draft, string subText)
        {
            Match m = BoldFieldPrefixRegex.Match(subText);
            if (!m.Success) return;
            string label = m.Groups["label"].Value.Trim().ToLowerInvariant();
            string val = m.Groups["val"].Value.Trim();
            if (string.IsNullOrEmpty(val)) return;

            if (label.Contains("what it is", StringComparison.Ordinal)) draft.WhatItIs = val;
            else if (label.Contains("who needs", StringComparison.Ordinal) || label.Contains("who benefits", StringComparison.Ordinal)) draft.WhoNeedsIt = val;
            else if (label.Contains("what the user will see", StringComparison.Ordinal) || label.Contains("how it will look", StringComparison.Ordinal)) draft.WhatUserWillSee = val;
            else if (label.Contains("not included", StringComparison.Ordinal) || label.Contains("stays as it is", StringComparison.Ordinal)) draft.NotIncluded = val;
            else if (label.Contains("size", StringComparison.Ordinal) || label.Contains("risk", StringComparison.Ordinal) || label.Contains("cost", StringComparison.Ordinal)) draft.SizeAndRisk = val;
            else if (label.Contains("open choice", StringComparison.Ordinal)) draft.OpenChoices = val;
        }

        private static Dictionary<int, string> ReadNumberedH2Sections(IReadOnlyList<string> lines)
        {
            var sections = new Dictionary<int, List<string>>();
            int current = -1;
            for (int i = 0; i < lines.Count; i++)
            {
                string line = lines[i] ?? string.Empty;
                Match h2 = Regex.Match(line, @"^##\s+(\d+)\.\s*(.*)$", RegexOptions.CultureInvariant);
                if (h2.Success && int.TryParse(h2.Groups[1].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out int num))
                {
                    current = num;
                    if (!sections.ContainsKey(current)) sections[current] = new List<string>();
                    continue;
                }
                if (line.StartsWith("## ", StringComparison.Ordinal) || line.StartsWith("### ", StringComparison.Ordinal)) { current = -1; continue; }
                if (current >= 0) sections[current].Add(line);
            }
            var result = new Dictionary<int, string>();
            foreach (KeyValuePair<int, List<string>> kv in sections)
            {
                string joined = FlattenText(string.Join(" ", kv.Value));
                if (!string.IsNullOrEmpty(joined)) result[kv.Key] = joined;
            }
            return result;
        }

        private static string ExtractCompactSection(Dictionary<int, string> bySection, int number)
        {
            if (!bySection.TryGetValue(number, out string? text) || string.IsNullOrWhiteSpace(text)) return string.Empty;
            return text.Length <= 260 ? text : text.Substring(0, 257).TrimEnd() + "..";
        }
    }
}
