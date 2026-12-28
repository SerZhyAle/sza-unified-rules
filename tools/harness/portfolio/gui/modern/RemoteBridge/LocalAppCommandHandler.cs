#nullable enable
// CANONR-1021 (child 4/6 of CANONR-0943): early local CLI handler (APP-COMMANDS rule 6) invoked before WPF loads.
// Handles PQShellModern.exe <verb> [options] [--json] [--result <path>] plus local-only setup verbs:
//   setup listen on|off [--port <p>] [--bind <addr>] [--public-host <h>] [--lan <ip>] [--yes]
//   setup mode personal|strict [--yes]
//   setup grant <deviceId> (--tier <tier> | --class <class> | --verb <name>) --consent <no-access|none|ask|always> [--yes]
//   setup revoke <deviceId>
//   setup status [--json]
//   antivirus status | add --yes | remove (APP-COMMANDS section 22; the work is the hook Program.cs passes in)
// Enforces same-user/same-session verification, --yes gate for any widening call (exit 10), and audit log with caller PID.
// Pure .NET: no sockets, no listeners, no process starts, no WPF.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;

namespace PQShell.Modern.RemoteBridge
{
    public sealed class LocalCallerIdentity
    {
        public string UserSid { get; set; } = "";
        public int SessionId { get; set; }
        public int ProcessId { get; set; }
        public bool IsElevated { get; set; }
    }

    public sealed class LocalSessionCheckResult
    {
        public LocalSessionCheckResult(bool allowed, string reason, int callerPid)
        {
            Allowed = allowed;
            Reason = reason;
            CallerPid = callerPid;
        }

        public bool Allowed { get; }
        public string Reason { get; }
        public int CallerPid { get; }
    }

    public interface ILocalCallerSessionVerifier
    {
        LocalSessionCheckResult VerifyCurrentCaller();
    }

    public sealed class WindowsLocalCallerSessionVerifier : ILocalCallerSessionVerifier
    {
        private readonly string hostUserSid;
        private readonly int hostSessionId;
        private readonly bool hostIsElevated;

        public WindowsLocalCallerSessionVerifier()
        {
            LocalCallerIdentity current = CaptureCurrentIdentity();
            hostUserSid = current.UserSid;
            hostSessionId = current.SessionId;
            hostIsElevated = current.IsElevated;
        }

        public WindowsLocalCallerSessionVerifier(string hostUserSid, int hostSessionId, bool hostIsElevated)
        {
            this.hostUserSid = hostUserSid ?? "";
            this.hostSessionId = hostSessionId;
            this.hostIsElevated = hostIsElevated;
        }

        public LocalSessionCheckResult VerifyCurrentCaller()
        {
            LocalCallerIdentity caller = CaptureCurrentIdentity();
            if (string.IsNullOrEmpty(hostUserSid) || !string.Equals(caller.UserSid, hostUserSid, StringComparison.OrdinalIgnoreCase))
            {
                return new LocalSessionCheckResult(false, "different-user", caller.ProcessId);
            }
            if (caller.SessionId != hostSessionId)
            {
                return new LocalSessionCheckResult(false, "different-session", caller.ProcessId);
            }
            if (hostIsElevated && !caller.IsElevated)
            {
                return new LocalSessionCheckResult(false, "elevation", caller.ProcessId);
            }
            return new LocalSessionCheckResult(true, "ok", caller.ProcessId);
        }

        public static LocalCallerIdentity CaptureCurrentIdentity()
        {
            string sid = "";
            bool elevated = false;
            try
            {
                using (WindowsIdentity id = WindowsIdentity.GetCurrent())
                {
                    sid = id.User?.Value ?? "";
                    var principal = new WindowsPrincipal(id);
                    elevated = principal.IsInRole(WindowsBuiltInRole.Administrator);
                }
            }
            catch (PlatformNotSupportedException)
            {
                sid = Environment.UserName ?? "";
            }
            catch (UnauthorizedAccessException)
            {
                sid = "";
            }

            int sessionId = 0;
            try
            {
                using (Process proc = Process.GetCurrentProcess())
                {
                    sessionId = proc.SessionId;
                }
            }
            catch (InvalidOperationException)
            {
                sessionId = 0;
            }

            return new LocalCallerIdentity
            {
                UserSid = sid,
                SessionId = sessionId,
                ProcessId = Environment.ProcessId,
                IsElevated = elevated,
            };
        }
    }

    public sealed class LocalAppCommandResponse
    {
        public int SchemaVersion { get; set; } = 1;
        public string RequestId { get; set; } = "";
        public string Command { get; set; } = "";
        public string Status { get; set; } = "refused";
        public string Verdict { get; set; } = "Not proven";
        public int ExitCode { get; set; } = 1;
        public string? Reason { get; set; }
        public string Message { get; set; } = "";
        public JsonElement? Data { get; set; }
    }

    /// <summary>What the antivirus hook answers: status, exit code and reason go into the response unchanged.</summary>
    public sealed class LocalAntivirusAnswer
    {
        public string Status { get; set; } = "failed";
        public int ExitCode { get; set; } = 1;
        public string? Reason { get; set; }
        public string Message { get; set; } = "";
        public string? DataJson { get; set; }
    }

    public sealed class LocalAppCommandHandler
    {
        public const int MaxRequestBytes = 65536;
        public const int MaxArgBytes = 32768;

        private readonly RemoteBridgeConfigStore configStore;
        private readonly RemotePairingService pairingService;
        private readonly RemoteAuditLogStore auditLog;
        private readonly RemoteCommandDispatcher dispatcher;
        private readonly RemoteConsentQueue? consentQueue;
        private readonly ILocalCallerSessionVerifier sessionVerifier;
        private readonly RemoteDriveFallbackAdapter? driveFallback;
        private readonly Func<DateTimeOffset> clock;
        private readonly Action? onListeningDisabled;

        /// <summary>Runs "status", "add" or "remove". This folder starts no process, so the host program supplies it.</summary>
        public Func<string, LocalAntivirusAnswer>? AntivirusHook { get; set; }

        public LocalAppCommandHandler(
            RemoteBridgeConfigStore configStore,
            RemotePairingService pairingService,
            RemoteAuditLogStore auditLog,
            RemoteCommandDispatcher dispatcher,
            RemoteConsentQueue? consentQueue = null,
            ILocalCallerSessionVerifier? sessionVerifier = null,
            RemoteDriveFallbackAdapter? driveFallback = null,
            Func<DateTimeOffset>? clock = null,
            Action? onListeningDisabled = null)
        {
            this.configStore = configStore ?? throw new ArgumentNullException(nameof(configStore));
            this.pairingService = pairingService ?? throw new ArgumentNullException(nameof(pairingService));
            this.auditLog = auditLog ?? throw new ArgumentNullException(nameof(auditLog));
            this.dispatcher = dispatcher ?? throw new ArgumentNullException(nameof(dispatcher));
            this.consentQueue = consentQueue;
            this.sessionVerifier = sessionVerifier ?? new WindowsLocalCallerSessionVerifier();
            this.driveFallback = driveFallback;
            this.clock = clock ?? (() => DateTimeOffset.UtcNow);
            this.onListeningDisabled = onListeningDisabled;
        }

        /// <summary>
        /// Decides before WPF starts whether this process is a CLI invocation (APP-COMMANDS rule 6).
        /// Empty arguments, --stage-verify, and plain "show" without --json/--result proceed to the GUI.
        /// </summary>
        public static bool ShouldHandle(string[]? args)
        {
            if (args == null || args.Length == 0) return false;
            foreach (string a in args)
            {
                if (string.Equals(a, "--stage-verify", StringComparison.OrdinalIgnoreCase)) return false;
            }

            string first = (args[0] ?? "").Trim();
            if (first.Length == 0) return false;
            if (string.Equals(first, "show", StringComparison.OrdinalIgnoreCase))
            {
                foreach (string a in args)
                {
                    if (string.Equals(a, "--json", StringComparison.OrdinalIgnoreCase) ||
                        string.Equals(a, "--result", StringComparison.OrdinalIgnoreCase) ||
                        (a != null && a.StartsWith("--result=", StringComparison.OrdinalIgnoreCase)))
                    {
                        return true;
                    }
                }
                return false;
            }
            return true;
        }

        public static int RunMain(
            string[] args,
            Func<IPortfolioDataService>? dataServiceFactory = null,
            string? portfolioRootOverride = null,
            TextWriter? stdout = null,
            TextWriter? stderr = null,
            Func<string, LocalAntivirusAnswer>? antivirusHook = null)
        {
            string root = ResolvePortfolioRoot(portfolioRootOverride);
            var configStore = new RemoteBridgeConfigStore(root);
            var replayRing = new RemoteReplayRingStore(root);
            var auditLog = new RemoteAuditLogStore(root);
            var pairingService = new RemotePairingService(configStore);
            var driveFallback = new RemoteDriveFallbackAdapter();
            using var consentQueue = new RemoteConsentQueue(pairingService: pairingService);
            IPortfolioDataService? dataService = dataServiceFactory != null ? dataServiceFactory() : null;
            var dispatcher = new RemoteCommandDispatcher(
                configStore,
                replayRing,
                auditLog,
                consentQueue,
                dataService,
                options: new RemoteDispatchOptions
                {
                    DriveFallback = driveFallback,
                    PortfolioRoot = root,
                    TriageAndReader = RemoteTriageAndReaderService.CreateDefault(root, dataService),
                });

            var handler = new LocalAppCommandHandler(
                configStore,
                pairingService,
                auditLog,
                dispatcher,
                consentQueue,
                new WindowsLocalCallerSessionVerifier(),
                driveFallback)
            {
                AntivirusHook = antivirusHook,
            };

            return handler.ExecuteAndWriteAsync(args, stdout ?? Console.Out, stderr ?? Console.Error).GetAwaiter().GetResult();
        }

        public async Task<int> ExecuteAndWriteAsync(string[] args, TextWriter stdout, TextWriter stderr, CancellationToken ct = default)
        {
            bool wantsJson = HasFlag(args, "--json");
            string? resultPath = TryPeekOptionValue(args, "--result");
            LocalAppCommandResponse response = await ExecuteAsync(args, ct).ConfigureAwait(false);

            if (!string.IsNullOrWhiteSpace(resultPath) && response.Data.HasValue)
            {
                try
                {
                    string dataJson = response.Data.Value.GetRawText();
                    RemoteFileIo.WriteAllTextAtomic(resultPath!, dataJson + "\n");
                }
                catch (Exception ex)
                {
                    stderr.WriteLine("Failed to write --result file: " + RemoteRedactor.RedactText(ex.Message));
                    if (response.ExitCode == 0)
                    {
                        response.Status = "failed";
                        response.Verdict = "Failed";
                        response.ExitCode = 1;
                        response.Reason = "result-write-failed";
                    }
                }
            }

            if (wantsJson)
            {
                stdout.WriteLine(JsonSerializer.Serialize(response, RemoteJson.Options));
            }
            else if (response.ExitCode == 0)
            {
                stdout.WriteLine(response.Message);
            }
            else
            {
                stderr.WriteLine(response.Message);
            }
            return response.ExitCode;
        }

        public async Task<LocalAppCommandResponse> ExecuteAsync(string[]? args, CancellationToken ct = default)
        {
            string reqId = Guid.NewGuid().ToString();
            if (args == null || args.Length == 0)
            {
                return BuildResponse(reqId, "", RemoteOutcome.BadArgument, "bad-argument", "A command verb is required.");
            }

            int totalBytes = 0;
            foreach (string raw in args)
            {
                string item = raw ?? "";
                int itemBytes = Encoding.UTF8.GetByteCount(item);
                if (itemBytes > MaxArgBytes)
                {
                    return BuildResponse(reqId, "", RemoteOutcome.BadArgument, "too-large", "One argument exceeds the 32 KiB limit.");
                }
                totalBytes += itemBytes + 1;
                if (totalBytes > MaxRequestBytes)
                {
                    return BuildResponse(reqId, "", RemoteOutcome.BadArgument, "too-large", "The command line exceeds the 64 KiB limit.");
                }
            }

            if (!TryParseCommandLine(args, out string verb, out List<string> positionals, out Dictionary<string, string> options, out bool hasYes, out string parseError))
            {
                string reason = string.Equals(parseError, "unknown-verb", StringComparison.Ordinal) ? "unknown-verb" : "bad-argument";
                string msg = string.Equals(reason, "unknown-verb", StringComparison.Ordinal)
                    ? "Unknown command verb: " + verb
                    : parseError;
                return BuildResponse(reqId, verb, RemoteOutcome.BadArgument, reason, msg);
            }

            if (RemoteCommandCatalog.IsSetupVerb(verb))
            {
                LocalSessionCheckResult sessionCheck = sessionVerifier.VerifyCurrentCaller();
                if (!sessionCheck.Allowed)
                {
                    string denyReason = sessionCheck.Reason;
                    WriteSetupAudit(verb, options, RemoteOutcome.NotPermitted, denyReason, sessionCheck.CallerPid);
                    return BuildResponse(reqId, verb, RemoteOutcome.NotPermitted, denyReason, "Setup commands require the same user and session.");
                }

                return verb switch
                {
                    "setup listen" => HandleSetupListen(reqId, positionals, options, hasYes, sessionCheck.CallerPid),
                    "setup mode" => HandleSetupMode(reqId, positionals, options, hasYes, sessionCheck.CallerPid),
                    "setup grant" => HandleSetupGrant(reqId, positionals, options, hasYes, sessionCheck.CallerPid),
                    "setup revoke" => HandleSetupRevoke(reqId, positionals, options, sessionCheck.CallerPid),
                    "setup status" => HandleSetupStatus(reqId, sessionCheck.CallerPid),
                    _ => BuildResponse(reqId, verb, RemoteOutcome.UnknownVerb, "unknown-verb", "Unknown setup verb: " + verb),
                };
            }

            RemoteVerbSpec? spec = RemoteCommandCatalog.Find(verb);
            if (spec == null)
            {
                return BuildResponse(reqId, verb, RemoteOutcome.UnknownVerb, "unknown-verb", "Unknown command verb: " + verb);
            }

            LocalSessionCheckResult caller = sessionVerifier.VerifyCurrentCaller();
            if (spec.Name.StartsWith(RemoteCommandCatalog.AntivirusPrefix, StringComparison.Ordinal))
            {
                return HandleAntivirus(reqId, spec, hasYes, caller.CallerPid);
            }
            RemoteCommandResult execResult = await dispatcher.DispatchLocalAsync(spec.Name, options, caller.CallerPid, reqId, ct).ConfigureAwait(false);
            return FromCommandResult(spec.Name, execResult);
        }

        private LocalAppCommandResponse HandleAntivirus(string reqId, RemoteVerbSpec spec, bool hasYes, int callerPid)
        {
            string action = spec.Name.Substring(RemoteCommandCatalog.AntivirusPrefix.Length);
            if (string.Equals(action, "add", StringComparison.Ordinal) && !hasYes)
            {
                WriteSetupAudit(spec.Name, new Dictionary<string, string>(), RemoteOutcome.BadArgument, "bad-argument", callerPid);
                return BuildResponse(reqId, spec.Name, RemoteOutcome.BadArgument, "bad-argument", "Adding PQShell to the antivirus exclusions requires --yes.");
            }

            LocalAntivirusAnswer answer = AntivirusHook?.Invoke(action)
                ?? new LocalAntivirusAnswer { Reason = "error", Message = "The antivirus commands are not available in this build." };
            RemoteOutcome outcome = answer.Status switch
            {
                "done" => RemoteOutcome.Done,
                "refused" => RemoteOutcome.NotPermitted,
                _ => RemoteOutcome.Failed,
            };
            LocalAppCommandResponse response = BuildResponse(reqId, spec.Name, outcome, answer.Reason, answer.Message, answer.DataJson);
            // target-missing is "failed" with exit 11, a pair no bridge outcome has.
            response.ExitCode = answer.ExitCode;
            WriteSetupAudit(spec.Name, new Dictionary<string, string>(), outcome, answer.Reason ?? "ok", callerPid, answer.ExitCode);
            return response;
        }

        private LocalAppCommandResponse HandleSetupListen(
            string reqId,
            List<string> positionals,
            Dictionary<string, string> options,
            bool hasYes,
            int callerPid)
        {
            string state = positionals.Count > 0 ? positionals[0].Trim().ToLowerInvariant() : GetOpt(options, "state").ToLowerInvariant();
            if (!string.Equals(state, "on", StringComparison.Ordinal) && !string.Equals(state, "off", StringComparison.Ordinal))
            {
                WriteSetupAudit("setup listen", options, RemoteOutcome.BadArgument, "invalid-state", callerPid);
                return BuildResponse(reqId, "setup listen", RemoteOutcome.BadArgument, "bad-argument", "Use setup listen on or setup listen off.");
            }

            if (string.Equals(state, "off", StringComparison.Ordinal))
            {
                RemoteConfigChangeResult offChange = configStore.TrySetEnabled(false, RemoteChangeOrigin.LocalPerson);
                consentQueue?.AbortAllForSwitchOff("listening-is-off");
                onListeningDisabled?.Invoke();
                RemoteBridgeConfig afterOff = configStore.Load().Config;
                string offData = JsonSerializer.Serialize(new { enabled = afterOff.Enabled, port = afterOff.ListenPort }, RemoteJson.Options);
                WriteSetupAudit("setup listen", options, offChange.Applied ? RemoteOutcome.Done : RemoteOutcome.Failed, offChange.Applied ? "listening-off" : offChange.Reason, callerPid);
                return BuildResponse(reqId, "setup listen", RemoteOutcome.Done, null, "Remote listening is switched off.", offData);
            }

            // Widening call: --yes is mandatory (exit 10 without it).
            if (!hasYes)
            {
                WriteSetupAudit("setup listen", options, RemoteOutcome.BadArgument, "yes-required", callerPid);
                return BuildResponse(reqId, "setup listen", RemoteOutcome.BadArgument, "yes-required", "Turning remote listening on requires --yes.");
            }

            RemoteBridgeConfig current = configStore.Load().Config.Clone();
            string portRaw = GetOpt(options, "port");
            if (portRaw.Length > 0)
            {
                if (!int.TryParse(portRaw, NumberStyles.None, CultureInfo.InvariantCulture, out int port) || !RemoteBridgeConfig.IsValidPort(port))
                {
                    WriteSetupAudit("setup listen", options, RemoteOutcome.BadArgument, "invalid-port", callerPid);
                    return BuildResponse(reqId, "setup listen", RemoteOutcome.BadArgument, "bad-argument", "Port must be between 1024 and 65535.");
                }
                current.ListenPort = port;
            }
            string bindRaw = GetOpt(options, "bind");
            if (bindRaw.Length > 0) current.BindAddress = bindRaw;
            string hostRaw = GetOpt(options, "public-host");
            if (hostRaw.Length > 0) current.PublicHost = hostRaw;
            string lanRaw = GetOpt(options, "lan");
            if (lanRaw.Length > 0)
            {
                current.LanAddress = lanRaw;
                current.DetectedLanAddress = "";
            }

            if (!RemoteBridgeConfig.IsValidPort(current.ListenPort))
            {
                WriteSetupAudit("setup listen", options, RemoteOutcome.BadArgument, "port-not-set", callerPid);
                return BuildResponse(reqId, "setup listen", RemoteOutcome.BadArgument, "port-not-set", "Specify a listening port (1024 to 65535) with --port before turning listening on.");
            }

            current.Enabled = false;
            configStore.Save(current);
            RemoteConfigChangeResult onChange = configStore.TrySetEnabled(true, RemoteChangeOrigin.LocalPerson);
            if (!onChange.Applied)
            {
                WriteSetupAudit("setup listen", options, RemoteOutcome.Refused, onChange.Reason, callerPid);
                return BuildResponse(reqId, "setup listen", RemoteOutcome.Refused, onChange.Reason, "Could not enable remote listening: " + onChange.Reason);
            }

            RemoteBridgeConfig afterOn = configStore.Load().Config;
            string onData = JsonSerializer.Serialize(new
            {
                enabled = afterOn.Enabled,
                port = afterOn.ListenPort,
                bindAddress = afterOn.BindAddress,
                publicHost = afterOn.PublicHost,
                lanAddress = afterOn.LanAddress,
            }, RemoteJson.Options);
            WriteSetupAudit("setup listen", options, RemoteOutcome.Done, "listening-on", callerPid);
            return BuildResponse(reqId, "setup listen", RemoteOutcome.Done, null, "Remote listening is switched on.", onData);
        }

        private LocalAppCommandResponse HandleSetupMode(
            string reqId,
            List<string> positionals,
            Dictionary<string, string> options,
            bool hasYes,
            int callerPid)
        {
            string modeRaw = positionals.Count > 0 ? positionals[0].Trim().ToLowerInvariant() : GetOpt(options, "mode").ToLowerInvariant();
            RemoteAccessMode targetMode;
            if (string.Equals(modeRaw, "personal", StringComparison.Ordinal))
            {
                targetMode = RemoteAccessMode.Personal;
            }
            else if (string.Equals(modeRaw, "strict", StringComparison.Ordinal))
            {
                targetMode = RemoteAccessMode.Strict;
            }
            else
            {
                WriteSetupAudit("setup mode", options, RemoteOutcome.BadArgument, "invalid-mode", callerPid);
                return BuildResponse(reqId, "setup mode", RemoteOutcome.BadArgument, "bad-argument", "Use setup mode personal or setup mode strict.");
            }

            if (targetMode == RemoteAccessMode.Personal && !hasYes)
            {
                WriteSetupAudit("setup mode", options, RemoteOutcome.BadArgument, "yes-required", callerPid);
                return BuildResponse(reqId, "setup mode", RemoteOutcome.BadArgument, "yes-required", "Switching to personal access mode requires --yes.");
            }

            RemoteAccessMode beforeMode = configStore.Load().Config.AccessMode;
            RemoteConfigChangeResult change = configStore.TrySetAccessMode(targetMode, RemoteChangeOrigin.LocalPerson);
            if (!change.Applied)
            {
                WriteSetupAudit("setup mode", options, RemoteOutcome.Refused, change.Reason, callerPid);
                return BuildResponse(reqId, "setup mode", RemoteOutcome.Refused, change.Reason, "Could not switch remote access mode: " + change.Reason);
            }

            RemoteBridgeConfig after = configStore.Load().Config;
            string modeText = FormatAccessMode(after.AccessMode);
            var auditArgs = new Dictionary<string, string>(options, StringComparer.OrdinalIgnoreCase)
            {
                ["mode"] = modeText,
            };
            string data = JsonSerializer.Serialize(new
            {
                mode = modeText,
                previousMode = FormatAccessMode(beforeMode),
            }, RemoteJson.Options);
            WriteSetupAudit("setup mode", auditArgs, RemoteOutcome.Done, "mode-" + modeText, callerPid);
            return BuildResponse(reqId, "setup mode", RemoteOutcome.Done, null, "Remote access mode is " + modeText + ".", data);
        }

        private LocalAppCommandResponse HandleSetupGrant(
            string reqId,
            List<string> positionals,
            Dictionary<string, string> options,
            bool hasYes,
            int callerPid)
        {
            string deviceId = positionals.Count > 0 ? positionals[0].Trim() : GetOpt(options, "device");
            if (deviceId.Length == 0)
            {
                WriteSetupAudit("setup grant", options, RemoteOutcome.BadArgument, "missing-device", callerPid);
                return BuildResponse(reqId, "setup grant", RemoteOutcome.BadArgument, "bad-argument", "Device id is required.");
            }

            string tierArg = GetOpt(options, "tier");
            string classArg = GetOpt(options, "class");
            string verbArg = GetOpt(options, "verb");
            string consentArg = GetOpt(options, "consent").ToLowerInvariant();

            int selectors = (tierArg.Length > 0 ? 1 : 0) + (classArg.Length > 0 ? 1 : 0) + (verbArg.Length > 0 ? 1 : 0);
            if (selectors != 1)
            {
                WriteSetupAudit("setup grant", options, RemoteOutcome.BadArgument, "invalid-selector", callerPid);
                return BuildResponse(reqId, "setup grant", RemoteOutcome.BadArgument, "bad-argument", "Specify exactly one of --tier, --class, or --verb.");
            }

            if (string.Equals(tierArg, "all", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(classArg, "all", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(verbArg, "all", StringComparison.OrdinalIgnoreCase))
            {
                WriteSetupAudit("setup grant", options, RemoteOutcome.BadArgument, "all-not-allowed", callerPid);
                return BuildResponse(reqId, "setup grant", RemoteOutcome.BadArgument, "bad-argument", "Granting all tiers or classes at once is not allowed.");
            }

            if (!TryParseConsentLevel(consentArg, out RemoteGrantLevel targetLevel))
            {
                WriteSetupAudit("setup grant", options, RemoteOutcome.BadArgument, "invalid-consent", callerPid);
                return BuildResponse(reqId, "setup grant", RemoteOutcome.BadArgument, "bad-argument", "Consent must be no-access, none, ask, or always.");
            }

            RemoteBridgeConfig config = configStore.Load().Config;
            EnrolledDeviceRecord? existing = config.FindDevice(deviceId);
            if (existing == null)
            {
                WriteSetupAudit("setup grant", options, RemoteOutcome.Busy, "target-missing", callerPid);
                return BuildResponse(reqId, "setup grant", RemoteOutcome.Busy, "target-missing", "Paired device not found: " + deviceId);
            }
            if (existing.Revoked)
            {
                WriteSetupAudit("setup grant", options, RemoteOutcome.NotPermitted, "device-revoked", callerPid);
                return BuildResponse(reqId, "setup grant", RemoteOutcome.NotPermitted, "device-revoked", "Device is revoked and cannot receive grants.");
            }

            EnrolledDeviceRecord updated = existing.Clone();
            bool widens = false;
            string scopeDesc;

            if (tierArg.Length > 0)
            {
                if (!TryParseTier(tierArg, out RemoteRiskTier tier))
                {
                    WriteSetupAudit("setup grant", options, RemoteOutcome.BadArgument, "invalid-tier", callerPid);
                    return BuildResponse(reqId, "setup grant", RemoteOutcome.BadArgument, "bad-argument", "Tier must be read-only, everyday, or high-risk.");
                }
                RemoteGrantLevel before = existing.GrantForTier(tier);
                if (targetLevel > before) widens = true;
                SetTierGrant(updated, tier, targetLevel);
                scopeDesc = "tier=" + FormatTier(tier);
            }
            else if (classArg.Length > 0)
            {
                string normClass = classArg.Trim().ToLowerInvariant();
                var matching = new List<RemoteVerbSpec>();
                foreach (RemoteVerbSpec s in RemoteCommandCatalog.All)
                {
                    if (s.IsRemote && string.Equals(s.RiskClass, normClass, StringComparison.Ordinal)) matching.Add(s);
                }
                if (matching.Count == 0)
                {
                    WriteSetupAudit("setup grant", options, RemoteOutcome.BadArgument, "invalid-class", callerPid);
                    return BuildResponse(reqId, "setup grant", RemoteOutcome.BadArgument, "bad-argument", "Unknown or local-only command class: " + normClass);
                }
                foreach (RemoteVerbSpec s in matching)
                {
                    RemoteGrantLevel before = RemotePermissionEvaluator.EffectiveGrant(existing, s);
                    RemoteGrantLevel effectiveTarget = (s.Confirm == RemoteConfirmMode.Device && targetLevel > RemoteGrantLevel.Ask)
                        ? RemoteGrantLevel.Ask
                        : targetLevel;
                    if (effectiveTarget > before) widens = true;
                    updated.VerbGrants[s.Name] = effectiveTarget;
                }
                scopeDesc = "class=" + normClass;
            }
            else
            {
                string normVerb = RemoteCommandCatalog.NormalizeVerb(verbArg);
                RemoteVerbSpec? spec = RemoteCommandCatalog.Find(normVerb);
                if (spec == null || !spec.IsRemote)
                {
                    WriteSetupAudit("setup grant", options, RemoteOutcome.BadArgument, "unknown-verb", callerPid);
                    return BuildResponse(reqId, "setup grant", RemoteOutcome.BadArgument, "bad-argument", "Verb is unknown or local-only: " + normVerb);
                }
                if (spec.Confirm == RemoteConfirmMode.Device && targetLevel == RemoteGrantLevel.Always)
                {
                    WriteSetupAudit("setup grant", options, RemoteOutcome.BadArgument, "confirm-device-max-ask", callerPid);
                    return BuildResponse(reqId, "setup grant", RemoteOutcome.BadArgument, "confirm-device-max-ask", "This verb requires confirmation on the PC and cannot be set to always.");
                }
                RemoteGrantLevel before = RemotePermissionEvaluator.EffectiveGrant(existing, spec);
                if (targetLevel > before) widens = true;
                updated.VerbGrants[spec.Name] = targetLevel;
                scopeDesc = "verb=" + spec.Name;
            }

            if (widens && !hasYes)
            {
                WriteSetupAudit("setup grant", options, RemoteOutcome.BadArgument, "yes-required", callerPid);
                return BuildResponse(reqId, "setup grant", RemoteOutcome.BadArgument, "yes-required", "Widening device access requires --yes.");
            }

            RemoteConfigChangeResult change = configStore.TryUpdateDevice(RemoteChangeOrigin.LocalPerson, updated);
            if (!change.Applied)
            {
                WriteSetupAudit("setup grant", options, RemoteOutcome.Refused, change.Reason, callerPid);
                return BuildResponse(reqId, "setup grant", RemoteOutcome.Refused, change.Reason, "Failed to update device grant: " + change.Reason);
            }

            string data = JsonSerializer.Serialize(new
            {
                deviceId,
                scope = scopeDesc,
                consent = FormatLevel(targetLevel),
                widened = widens,
            }, RemoteJson.Options);
            WriteSetupAudit("setup grant", options, RemoteOutcome.Done, "grant-updated", callerPid);
            return BuildResponse(reqId, "setup grant", RemoteOutcome.Done, null, "Updated grant for " + deviceId + ".", data);
        }

        private LocalAppCommandResponse HandleSetupRevoke(
            string reqId,
            List<string> positionals,
            Dictionary<string, string> options,
            int callerPid)
        {
            string deviceId = positionals.Count > 0 ? positionals[0].Trim() : GetOpt(options, "device");
            if (deviceId.Length == 0)
            {
                WriteSetupAudit("setup revoke", options, RemoteOutcome.BadArgument, "missing-device", callerPid);
                return BuildResponse(reqId, "setup revoke", RemoteOutcome.BadArgument, "bad-argument", "Device id is required.");
            }

            bool revoked = pairingService.RevokeDevice(deviceId);
            if (!revoked)
            {
                WriteSetupAudit("setup revoke", options, RemoteOutcome.Busy, "target-missing", callerPid);
                return BuildResponse(reqId, "setup revoke", RemoteOutcome.Busy, "target-missing", "Paired device not found: " + deviceId);
            }

            consentQueue?.AbortForDevice(deviceId, "device-revoked");
            string data = JsonSerializer.Serialize(new { deviceId, revoked = true }, RemoteJson.Options);
            WriteSetupAudit("setup revoke", options, RemoteOutcome.Done, "device-revoked", callerPid);
            return BuildResponse(reqId, "setup revoke", RemoteOutcome.Done, null, "Revoked device " + deviceId + ".", data);
        }

        private LocalAppCommandResponse HandleSetupStatus(string reqId, int callerPid)
        {
            RemoteBridgeConfig config = configStore.Load().Config;
            var deviceRows = new List<object>();
            foreach (EnrolledDeviceRecord dev in config.Devices)
            {
                var verbs = new Dictionary<string, string>(StringComparer.Ordinal);
                var classLevels = new Dictionary<string, HashSet<string>>(StringComparer.Ordinal);
                foreach (RemoteVerbSpec spec in RemoteCommandCatalog.All)
                {
                    if (!spec.IsRemote) continue;
                    string lvl = FormatLevel(RemotePermissionEvaluator.EffectiveGrant(config, dev, spec));
                    verbs[spec.Name] = lvl;
                    if (!classLevels.TryGetValue(spec.RiskClass, out HashSet<string>? set))
                    {
                        set = new HashSet<string>(StringComparer.Ordinal);
                        classLevels[spec.RiskClass] = set;
                    }
                    set.Add(lvl);
                }
                var classes = new Dictionary<string, string>(StringComparer.Ordinal);
                foreach (KeyValuePair<string, HashSet<string>> pair in classLevels)
                {
                    classes[pair.Key] = pair.Value.Count == 1 ? GetSingle(pair.Value) : "mixed";
                }

                deviceRows.Add(new
                {
                    deviceId = dev.DeviceId,
                    deviceName = dev.DeviceName,
                    revoked = dev.Revoked,
                    personalLinked = dev.PersonalLinked,
                    tiers = new
                    {
                        readOnly = FormatLevel(dev.ReadOnlyGrant),
                        everyday = FormatLevel(dev.EverydayGrant),
                        highRisk = FormatLevel(dev.HighRiskGrant),
                    },
                    classes,
                    verbs,
                });
            }

            var payload = new
            {
                enabled = config.Enabled,
                mode = FormatAccessMode(config.AccessMode),
                port = config.ListenPort,
                bindAddress = config.BindAddress,
                publicHost = config.PublicHost,
                lanAddress = config.LanAddress,
                requireTls = config.RequireTls,
                devices = deviceRows,
                driveOfflineQueueStatus = driveFallback?.GetStatus(),
            };
            string data = JsonSerializer.Serialize(payload, RemoteJson.Options);
            WriteSetupAudit("setup status", new Dictionary<string, string>(), RemoteOutcome.Done, "ok", callerPid);
            string msg = config.Enabled
                ? "Remote listening is on (port " + config.ListenPort.ToString(CultureInfo.InvariantCulture) + ", " + config.Devices.Count.ToString(CultureInfo.InvariantCulture) + " device(s))."
                : "Remote listening is off (" + config.Devices.Count.ToString(CultureInfo.InvariantCulture) + " device(s)).";
            return BuildResponse(reqId, "setup status", RemoteOutcome.Done, null, msg, data);
        }

        private static bool TryParseCommandLine(
            string[] args,
            out string verb,
            out List<string> positionals,
            out Dictionary<string, string> options,
            out bool hasYes,
            out string error)
        {
            verb = "";
            positionals = new List<string>();
            options = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            hasYes = false;
            error = "";

            var words = new List<string>();
            int idx = 0;
            while (idx < args.Length)
            {
                string token = args[idx] ?? "";
                if (token.StartsWith("--", StringComparison.Ordinal)) break;
                if (words.Count < 2) words.Add(token);
                else break;
                idx++;
            }

            if (words.Count == 0)
            {
                error = "A command verb is required.";
                return false;
            }

            int consumedVerbWords = 0;
            if (words.Count >= 2)
            {
                string two = RemoteCommandCatalog.NormalizeVerb(words[0] + " " + words[1]);
                if (RemoteCommandCatalog.Find(two) != null)
                {
                    verb = two;
                    consumedVerbWords = 2;
                }
            }
            if (consumedVerbWords == 0)
            {
                string one = RemoteCommandCatalog.NormalizeVerb(words[0]);
                if (RemoteCommandCatalog.Find(one) != null)
                {
                    verb = one;
                    consumedVerbWords = 1;
                }
                else
                {
                    verb = words.Count >= 2 ? RemoteCommandCatalog.NormalizeVerb(words[0] + " " + words[1]) : one;
                    error = "unknown-verb";
                    return false;
                }
            }

            RemoteVerbSpec spec = RemoteCommandCatalog.Find(verb)!;
            HashSet<string> allowedOptions = BuildAllowedOptions(spec);
            bool endOfOptions = false;
            for (int i = consumedVerbWords; i < args.Length; i++)
            {
                string token = args[i] ?? "";
                if (!endOfOptions && string.Equals(token, "--", StringComparison.Ordinal))
                {
                    endOfOptions = true;
                    continue;
                }
                if (!endOfOptions && token.StartsWith("--", StringComparison.Ordinal) && token.Length > 2)
                {
                    string body = token.Substring(2);
                    int eq = body.IndexOf('=');
                    string optName;
                    string optValue;
                    if (eq >= 0)
                    {
                        optName = body.Substring(0, eq).ToLowerInvariant();
                        optValue = body.Substring(eq + 1);
                    }
                    else
                    {
                        optName = body.ToLowerInvariant();
                        if (string.Equals(optName, "json", StringComparison.Ordinal) ||
                            string.Equals(optName, "yes", StringComparison.Ordinal))
                        {
                            optValue = "true";
                        }
                        else if (i + 1 < args.Length && !(args[i + 1] ?? "").StartsWith("--", StringComparison.Ordinal))
                        {
                            i++;
                            optValue = args[i] ?? "";
                        }
                        else
                        {
                            error = "Missing value for option --" + optName + ".";
                            return false;
                        }
                    }

                    if (!allowedOptions.Contains(optName))
                    {
                        error = "Unknown option --" + optName + ".";
                        return false;
                    }
                    if (string.Equals(optName, "json", StringComparison.Ordinal) ||
                        string.Equals(optName, "result", StringComparison.Ordinal))
                    {
                        continue;
                    }
                    if (string.Equals(optName, "yes", StringComparison.Ordinal))
                    {
                        hasYes = !string.Equals(optValue, "false", StringComparison.OrdinalIgnoreCase);
                        continue;
                    }
                    options[optName] = optValue;
                }
                else
                {
                    positionals.Add(token);
                }
            }

            if (positionals.Count > 0 &&
                !string.Equals(verb, "setup listen", StringComparison.Ordinal) &&
                !string.Equals(verb, "setup mode", StringComparison.Ordinal) &&
                !string.Equals(verb, "setup grant", StringComparison.Ordinal) &&
                !string.Equals(verb, "setup revoke", StringComparison.Ordinal))
            {
                error = "Unexpected positional argument: " + positionals[0];
                return false;
            }
            return true;
        }

        private static HashSet<string> BuildAllowedOptions(RemoteVerbSpec spec)
        {
            var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "json", "result" };
            foreach (string req in spec.RequiredArgs) set.Add(req);
            if (string.Equals(spec.Name, "setup listen", StringComparison.Ordinal))
            {
                set.Add("yes");
                set.Add("port");
                set.Add("bind");
                set.Add("public-host");
                set.Add("lan");
            }
            else if (string.Equals(spec.Name, "setup mode", StringComparison.Ordinal) ||
                     string.Equals(spec.Name, "antivirus add", StringComparison.Ordinal))
            {
                set.Add("yes");
            }
            else if (string.Equals(spec.Name, "setup grant", StringComparison.Ordinal))
            {
                set.Add("yes");
                set.Add("tier");
                set.Add("class");
                set.Add("verb");
                set.Add("consent");
                set.Add("device");
            }
            else if (string.Equals(spec.Name, "voice task", StringComparison.Ordinal))
            {
                set.Add("text");
                set.Add("project");
                set.Add("packetId");
                set.Add("voiceOnly");
                set.Add("audioFileName");
                set.Add("audioMimeType");
                set.Add("audioSha256");
                set.Add("audioBase64");
                set.Add("pin");
                set.Add("taskType");
                set.Add("slugPrefix");
                set.Add("language");
            }
            else if (string.Equals(spec.Name, "triage list", StringComparison.Ordinal))
            {
                set.Add("project");
                set.Add("platform");
            }
            else if (string.Equals(spec.Name, "ticket reader", StringComparison.Ordinal))
            {
                set.Add("max-passes");
            }
            else if (string.Equals(spec.Name, "ticket attachment", StringComparison.Ordinal) ||
                     string.Equals(spec.Name, "build artifact", StringComparison.Ordinal))
            {
                set.Add("offset");
                set.Add("max-bytes");
            }
            else if (string.Equals(spec.Name, "approval decide", StringComparison.Ordinal))
            {
                set.Add("project");
                set.Add("feedback");
                set.Add("reason");
                set.Add("note");
                set.Add("expected-updated-at");
            }
            else if (string.Equals(spec.Name, "quiz answer", StringComparison.Ordinal))
            {
                set.Add("reason");
                set.Add("project");
            }
            else if (string.Equals(spec.Name, "owner-action decide", StringComparison.Ordinal))
            {
                set.Add("observed");
                set.Add("note");
                set.Add("action");
                set.Add("expected-updated-at");
            }
            else if (string.Equals(spec.Name, "device-test decide", StringComparison.Ordinal))
            {
                set.Add("note");
                set.Add("screenshot-base64");
                set.Add("screenshot-name");
                set.Add("expected-updated-at");
            }
            else if (string.Equals(spec.Name, "session launch", StringComparison.Ordinal))
            {
                set.Add("ticket");
                set.Add("runtime");
                set.Add("preset");
                set.Add("prompt");
            }
            else if (string.Equals(spec.Name, "sessions list", StringComparison.Ordinal) ||
                     string.Equals(spec.Name, "skills list", StringComparison.Ordinal) ||
                     string.Equals(spec.Name, "scripts list", StringComparison.Ordinal))
            {
                set.Add("project");
            }
            else if (string.Equals(spec.Name, "session attach", StringComparison.Ordinal))
            {
                set.Add("since-seq");
            }
            else if (string.Equals(spec.Name, "session input", StringComparison.Ordinal))
            {
                set.Add("text");
                set.Add("key");
            }
            else if (string.Equals(spec.Name, "session stop", StringComparison.Ordinal))
            {
                set.Add("mode");
            }
            else if (string.Equals(spec.Name, "skill run", StringComparison.Ordinal))
            {
                set.Add("project");
                set.Add("params");
                set.Add("confirm-first");
                set.Add("confirm-second");
            }
            else if (string.Equals(spec.Name, "lab list", StringComparison.Ordinal))
            {
                set.Add("kind");
                set.Add("project");
            }
            else if (string.Equals(spec.Name, "lab hold", StringComparison.Ordinal))
            {
                set.Add("note");
            }
            else if (string.Equals(spec.Name, "queue stop", StringComparison.Ordinal))
            {
                set.Add("level");
                set.Add("target-kind");
                set.Add("target");
            }
            return set;
        }

        private void WriteSetupAudit(
            string verb,
            Dictionary<string, string> args,
            RemoteOutcome outcome,
            string reason,
            int callerPid,
            int? exitCode = null)
        {
            auditLog.Append(new RemoteAuditEntry
            {
                TimeUtc = clock(),
                DeviceId = "local",
                DeviceName = "local-cli",
                Verb = verb,
                RiskClass = RemoteCommandCatalog.Find(verb)?.RiskClass ?? "writes-user-data",
                Tier = RemoteRiskTier.LocalOnly,
                Outcome = outcome,
                ExitCode = exitCode ?? RemoteOutcomes.ExitCodeOf(outcome),
                Reason = reason,
                Origin = RemoteCommandDispatcher.OriginLocalCli,
                CallerPid = callerPid,
                Args = args,
            });
        }

        private static LocalAppCommandResponse FromCommandResult(string verb, RemoteCommandResult result)
        {
            string? reason = result.Outcome == RemoteOutcome.Done ? null : (result.Reason.Length > 0 ? result.Reason : result.Outcome.ToString().ToLowerInvariant());
            string msg = result.Outcome == RemoteOutcome.Done
                ? "Command completed: " + verb
                : (reason ?? "Command failed.");
            return BuildResponse(result.RequestId, verb, result.Outcome, reason, msg, result.Data);
        }

        private static LocalAppCommandResponse BuildResponse(
            string reqId,
            string verb,
            RemoteOutcome outcome,
            string? reason,
            string message,
            string? dataJson = null)
        {
            int exitCode = RemoteOutcomes.ExitCodeOf(outcome);
            string status;
            string verdict;
            switch (outcome)
            {
                case RemoteOutcome.Done:
                    status = "done";
                    verdict = "Done";
                    break;
                case RemoteOutcome.Busy:
                    status = "busy";
                    verdict = "Not proven";
                    break;
                case RemoteOutcome.Failed:
                    status = "failed";
                    verdict = "Failed";
                    break;
                case RemoteOutcome.Declined:
                case RemoteOutcome.Refused:
                case RemoteOutcome.SealedFailed:
                    status = "refused";
                    verdict = "Stopped";
                    break;
                default:
                    status = "refused";
                    verdict = "Not proven";
                    break;
            }

            JsonElement? dataElement = null;
            if (!string.IsNullOrWhiteSpace(dataJson))
            {
                try
                {
                    using (JsonDocument doc = JsonDocument.Parse(dataJson!))
                    {
                        dataElement = doc.RootElement.Clone();
                    }
                }
                catch (JsonException)
                {
                }
            }

            return new LocalAppCommandResponse
            {
                SchemaVersion = 1,
                RequestId = reqId,
                Command = verb,
                Status = status,
                Verdict = verdict,
                ExitCode = exitCode,
                Reason = outcome == RemoteOutcome.Done ? null : reason,
                Message = message,
                Data = dataElement,
            };
        }

        private static bool HasFlag(string[]? args, string flag)
        {
            if (args == null) return false;
            foreach (string a in args)
            {
                if (string.Equals(a, flag, StringComparison.OrdinalIgnoreCase)) return true;
            }
            return false;
        }

        private static string? TryPeekOptionValue(string[]? args, string option)
        {
            if (args == null) return null;
            string prefix = option + "=";
            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i] ?? "";
                if (string.Equals(a, option, StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    return args[i + 1];
                }
                if (a.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
                {
                    return a.Substring(prefix.Length);
                }
            }
            return null;
        }

        private static string GetOpt(Dictionary<string, string> options, string name)
        {
            return options.TryGetValue(name, out string? val) ? (val ?? "").Trim() : "";
        }

        private static bool TryParseConsentLevel(string value, out RemoteGrantLevel level)
        {
            switch (value)
            {
                case "no-access":
                case "none":
                    level = RemoteGrantLevel.None;
                    return true;
                case "ask":
                    level = RemoteGrantLevel.Ask;
                    return true;
                case "always":
                    level = RemoteGrantLevel.Always;
                    return true;
                default:
                    level = RemoteGrantLevel.None;
                    return false;
            }
        }

        private static bool TryParseTier(string raw, out RemoteRiskTier tier)
        {
            string norm = raw.Trim().ToLowerInvariant();
            switch (norm)
            {
                case "read-only":
                case "readonly":
                    tier = RemoteRiskTier.ReadOnly;
                    return true;
                case "everyday":
                case "everyday-control":
                    tier = RemoteRiskTier.Everyday;
                    return true;
                case "high-risk":
                case "highrisk":
                case "high-risk-control":
                    tier = RemoteRiskTier.HighRisk;
                    return true;
                default:
                    tier = RemoteRiskTier.LocalOnly;
                    return false;
            }
        }

        private static void SetTierGrant(EnrolledDeviceRecord record, RemoteRiskTier tier, RemoteGrantLevel level)
        {
            switch (tier)
            {
                case RemoteRiskTier.ReadOnly: record.ReadOnlyGrant = level; break;
                case RemoteRiskTier.Everyday: record.EverydayGrant = level; break;
                case RemoteRiskTier.HighRisk: record.HighRiskGrant = level; break;
            }
        }

        private static string FormatAccessMode(RemoteAccessMode mode)
        {
            return mode == RemoteAccessMode.Strict ? "strict" : "personal";
        }

        private static string FormatLevel(RemoteGrantLevel level)
        {
            return level switch
            {
                RemoteGrantLevel.Always => "always",
                RemoteGrantLevel.Ask => "ask",
                _ => "no-access",
            };
        }

        private static string FormatTier(RemoteRiskTier tier)
        {
            return tier switch
            {
                RemoteRiskTier.ReadOnly => "read-only",
                RemoteRiskTier.Everyday => "everyday",
                RemoteRiskTier.HighRisk => "high-risk",
                _ => "local-only",
            };
        }

        private static string GetSingle(HashSet<string> set)
        {
            foreach (string s in set) return s;
            return "no-access";
        }

        private static string ResolvePortfolioRoot(string? explicitRoot)
        {
            if (!string.IsNullOrWhiteSpace(explicitRoot)) return Path.GetFullPath(explicitRoot!);
            string? envRoot = Environment.GetEnvironmentVariable("SZA_PORTFOLIO_ROOT");
            if (!string.IsNullOrWhiteSpace(envRoot)) return Path.GetFullPath(envRoot!);
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".sza", "portfolio");
        }
    }
}
