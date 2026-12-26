#nullable enable
// CANONR-1018 (child 1/6 of CANONR-0943): who may ask for what. Pure decision logic over the configuration and one request;
// it opens nothing and runs nothing. Time windows and replays are RemoteReplayRingStore's job, not this class's.
using System;
using System.Collections.Generic;

namespace PQShell.Modern.RemoteBridge
{
    public enum RemoteDecisionKind
    {
        Allow,
        AskOnPc,
        Refuse,
    }

    public sealed class RemotePermissionDecision
    {
        public RemoteDecisionKind Kind { get; set; } = RemoteDecisionKind.Refuse;
        /// <summary>The answer a controller receives when Kind is Refuse.</summary>
        public RemoteOutcome Outcome { get; set; } = RemoteOutcome.NotPermitted;
        public string Reason { get; set; } = "";
        public string Verb { get; set; } = "";
        public string RiskClass { get; set; } = "";
        public RemoteRiskTier Tier { get; set; } = RemoteRiskTier.LocalOnly;
        public RemoteGrantLevel EffectiveGrant { get; set; } = RemoteGrantLevel.None;
        public bool IsAllowed { get { return Kind == RemoteDecisionKind.Allow; } }
        public bool NeedsPersonOnPc { get { return Kind == RemoteDecisionKind.AskOnPc; } }
    }

    public sealed class RemoteGrantUpdateDecision
    {
        public bool Allowed { get; set; }
        public string Reason { get; set; } = "";
    }

    public static class RemotePermissionEvaluator
    {
        public const int ConfirmationMinGapSeconds = 1;
        public const int ConfirmationMaxGapSeconds = 120;
        public const int ConfirmationMaxAgeSeconds = 300;

        /// <summary>
        /// Judges one request, strictly in this order: the switch, the transport, the device (unknown or revoked), the setup
        /// family, the verb, the grant, the force-kill proof. The first failure answers; nothing after it is looked at.
        /// </summary>
        public static RemotePermissionDecision Evaluate(RemoteBridgeConfig config, RemoteCommandEnvelope request, bool channelIsTls = true)
        {
            if (config == null) throw new ArgumentNullException(nameof(config));
            if (request == null) throw new ArgumentNullException(nameof(request));

            string verb = RemoteCommandCatalog.NormalizeVerb(request.Verb);
            var decision = new RemotePermissionDecision { Verb = verb };

            if (!config.Enabled) return Refuse(decision, RemoteOutcome.NotPermitted, "listening-is-off");
            if (config.RequireTls && !channelIsTls) return Refuse(decision, RemoteOutcome.NotPermitted, "tls-required");

            EnrolledDeviceRecord? device = config.FindDevice(request.ControllerDeviceId);
            if (device == null) return Refuse(decision, RemoteOutcome.NotPermitted, "unknown-device");
            if (device.Revoked) return Refuse(decision, RemoteOutcome.NotPermitted, "device-revoked");

            if (RemoteCommandCatalog.IsSetupVerb(verb)) return Refuse(decision, RemoteOutcome.NotPermitted, "setup-is-local-only");

            RemoteVerbSpec? spec = RemoteCommandCatalog.Find(verb);
            if (spec == null || !spec.IsRemote) return Refuse(decision, RemoteOutcome.UnknownVerb, "verb-not-remote");
            decision.RiskClass = spec.RiskClass;
            decision.Tier = spec.Tier;

            RemoteGrantLevel grant = EffectiveGrant(config, device, spec);
            decision.EffectiveGrant = grant;
            if (grant == RemoteGrantLevel.None) return Refuse(decision, RemoteOutcome.NotPermitted, "no-grant");

            if (string.Equals(spec.Name, RemoteCommandCatalog.ForceKillVerb, StringComparison.Ordinal))
            {
                if (EffectiveGrant(config, device, RemoteRiskTier.HighRisk) == RemoteGrantLevel.None) return Refuse(decision, RemoteOutcome.NotPermitted, "high-risk-grant-required");
                string proof;
                if (!IsDoubleConfirmationVerified(request, out proof)) return Refuse(decision, RemoteOutcome.Refused, proof);
            }
            else if (string.Equals(spec.Name, RemoteCommandCatalog.SkillRunVerb, StringComparison.Ordinal))
            {
                string skillArg = GetArgValue(request.Args, "skill");
                if (RemoteSessionLabPolicy.IsHighImpactSkillName(skillArg, request.Args))
                {
                    if (EffectiveGrant(config, device, RemoteRiskTier.HighRisk) == RemoteGrantLevel.None) return Refuse(decision, RemoteOutcome.NotPermitted, "high-risk-grant-required");
                    string proof;
                    if (!IsDoubleConfirmationVerifiedForTarget(request, "skill", "double-confirmation-wrong-skill", out proof))
                    {
                        return Refuse(decision, RemoteOutcome.Refused, proof);
                    }
                }
            }

            decision.Kind = grant == RemoteGrantLevel.Always ? RemoteDecisionKind.Allow : RemoteDecisionKind.AskOnPc;
            decision.Outcome = RemoteOutcome.Done;
            decision.Reason = grant == RemoteGrantLevel.Always ? "granted-always" : "ask-on-pc";
            return decision;
        }

        /// <summary>True when the target is in personal mode and the non-revoked device carries a link mark (REMOTE-CONTROL 0.30 rule 37).</summary>
        public static bool IsPersonalAccessActive(RemoteBridgeConfig? config, EnrolledDeviceRecord? device)
        {
            return config != null && device != null && !device.Revoked &&
                   config.AccessMode == RemoteAccessMode.Personal && device.PersonalLinked;
        }

        /// <summary>
        /// Effective access of a device for a remote verb under the target mode. A marked non-revoked device in personal mode
        /// receives Always (including confirm: device); otherwise the stored grant rules apply unchanged.
        /// </summary>
        public static RemoteGrantLevel EffectiveGrant(RemoteBridgeConfig? config, EnrolledDeviceRecord device, RemoteVerbSpec spec)
        {
            if (device == null) throw new ArgumentNullException(nameof(device));
            if (spec == null) throw new ArgumentNullException(nameof(spec));
            if (!spec.IsRemote || device.Revoked) return RemoteGrantLevel.None;
            if (IsPersonalAccessActive(config, device)) return RemoteGrantLevel.Always;
            return EffectiveStoredGrant(device, spec);
        }

        /// <summary>
        /// Effective access of a device for a risk tier under the target mode (used by /v1/stream Read-only checks
        /// and high-risk grant checks on worker kill and high-impact skill run).
        /// </summary>
        public static RemoteGrantLevel EffectiveGrant(RemoteBridgeConfig? config, EnrolledDeviceRecord device, RemoteRiskTier tier)
        {
            if (device == null) throw new ArgumentNullException(nameof(device));
            if (device.Revoked || tier == RemoteRiskTier.LocalOnly) return RemoteGrantLevel.None;
            if (IsPersonalAccessActive(config, device)) return RemoteGrantLevel.Always;
            return device.GrantForTier(tier);
        }

        /// <summary>
        /// The stored level a device holds for a verb: its per-verb override, else the safe default (Always, REMOTE-CONTROL rule 10),
        /// else its tier grant. A verb the person confirms on the PC (confirm: device) never goes above Ask.
        /// </summary>
        public static RemoteGrantLevel EffectiveGrant(EnrolledDeviceRecord device, RemoteVerbSpec spec)
        {
            return EffectiveStoredGrant(device, spec);
        }

        private static RemoteGrantLevel EffectiveStoredGrant(EnrolledDeviceRecord device, RemoteVerbSpec spec)
        {
            RemoteGrantLevel level;
            if (!device.TryGetVerbGrant(spec.Name, out level))
            {
                level = string.Equals(spec.RiskClass, "safe", StringComparison.Ordinal) ? RemoteGrantLevel.Always : device.GrantForTier(spec.Tier);
            }
            if (spec.Confirm == RemoteConfirmMode.Device && level > RemoteGrantLevel.Ask) level = RemoteGrantLevel.Ask;
            return level;
        }

        /// <summary>
        /// Force kill is allowed only with two distinct confirmations made on the phone for this very worker, in order,
        /// a moment apart, before the request was issued, and echoed in the request's own arguments.
        /// </summary>
        public static bool IsDoubleConfirmationVerified(RemoteCommandEnvelope request, out string reason)
        {
            return IsDoubleConfirmationVerifiedForTarget(request, "worker", "double-confirmation-wrong-worker", out reason);
        }

        /// <summary>
        /// Validates two distinct confirmations bound to the target argument (using DoubleConfirmation.TargetWorkerId
        /// so the canonical ECDSA payload remains unchanged across worker kill and high-impact skill run).
        /// </summary>
        public static bool IsDoubleConfirmationVerifiedForTarget(
            RemoteCommandEnvelope request,
            string targetArgName,
            string wrongTargetReason,
            out string reason)
        {
            RemoteDoubleConfirmation? proof = request.DoubleConfirmation;
            if (proof == null) { reason = "double-confirmation-required"; return false; }
            if (string.IsNullOrWhiteSpace(proof.FirstId) || string.IsNullOrWhiteSpace(proof.SecondId)) { reason = "double-confirmation-incomplete"; return false; }
            if (string.Equals(proof.FirstId, proof.SecondId, StringComparison.Ordinal)) { reason = "double-confirmation-not-distinct"; return false; }
            double gap = (proof.SecondAtUtc - proof.FirstAtUtc).TotalSeconds;
            if (gap < ConfirmationMinGapSeconds) { reason = "double-confirmation-too-close"; return false; }
            if (gap > ConfirmationMaxGapSeconds) { reason = "double-confirmation-too-far-apart"; return false; }
            if (proof.SecondAtUtc > request.IssuedAtUtc) { reason = "double-confirmation-after-request"; return false; }
            if ((request.IssuedAtUtc - proof.FirstAtUtc).TotalSeconds > ConfirmationMaxAgeSeconds) { reason = "double-confirmation-stale"; return false; }
            if (string.IsNullOrWhiteSpace(proof.TargetWorkerId)) { reason = "double-confirmation-incomplete"; return false; }
            Dictionary<string, string> args = request.Args ?? new Dictionary<string, string>();
            if (!ArgEquals(args, targetArgName, proof.TargetWorkerId)) { reason = wrongTargetReason; return false; }
            if (!ArgEquals(args, "confirm-first", proof.FirstId) || !ArgEquals(args, "confirm-second", proof.SecondId)) { reason = "double-confirmation-args-mismatch"; return false; }
            reason = "";
            return true;
        }

        /// <summary>
        /// A request or an imported file never widens a device: no higher grant at any tier or verb, no revived device, no
        /// new device. Only the person at this PC enrols or widens. Narrowing is open to everyone.
        /// </summary>
        public static RemoteGrantUpdateDecision EvaluateGrantUpdate(RemoteChangeOrigin origin, EnrolledDeviceRecord? current, EnrolledDeviceRecord proposed)
        {
            if (proposed == null) throw new ArgumentNullException(nameof(proposed));
            if (string.IsNullOrWhiteSpace(proposed.DeviceId)) return Deny("device-id-missing");
            if (origin == RemoteChangeOrigin.LocalPerson) return new RemoteGrantUpdateDecision { Allowed = true };
            if (current == null) return Deny("remote-cannot-enrol");

            if (proposed.ReadOnlyGrant > current.ReadOnlyGrant) return Deny("remote-cannot-widen-read-only");
            if (proposed.EverydayGrant > current.EverydayGrant) return Deny("remote-cannot-widen-everyday");
            if (proposed.HighRiskGrant > current.HighRiskGrant) return Deny("remote-cannot-widen-high-risk");
            if (current.Revoked && !proposed.Revoked) return Deny("remote-cannot-unrevoke");
            if (!current.PersonalLinked && proposed.PersonalLinked) return Deny("remote-cannot-set-link-mark");
            if (!string.Equals(current.KeyFingerprint, proposed.KeyFingerprint, StringComparison.Ordinal)) return Deny("remote-cannot-change-key");
            if (!string.Equals(current.PublicKeySpkiBase64, proposed.PublicKeySpkiBase64, StringComparison.Ordinal)) return Deny("remote-cannot-change-key");

            if (proposed.VerbGrants != null)
            {
                foreach (KeyValuePair<string, RemoteGrantLevel> pair in proposed.VerbGrants)
                {
                    RemoteGrantLevel before;
                    if (current.TryGetVerbGrant(pair.Key, out before))
                    {
                        if (pair.Value > before) return Deny("remote-cannot-widen-verb");
                    }
                    else
                    {
                        RemoteVerbSpec? spec = RemoteCommandCatalog.Find(pair.Key);
                        RemoteGrantLevel baseline = spec == null ? RemoteGrantLevel.None : EffectiveGrant(current, spec);
                        if (pair.Value > baseline) return Deny("remote-cannot-widen-verb");
                    }
                }
            }
            return new RemoteGrantUpdateDecision { Allowed = true };
        }

        private static string GetArgValue(Dictionary<string, string>? args, string name)
        {
            if (args == null) return "";
            foreach (KeyValuePair<string, string> pair in args)
            {
                if (string.Equals(pair.Key, name, StringComparison.OrdinalIgnoreCase))
                {
                    return (pair.Value ?? "").Trim();
                }
            }
            return "";
        }

        private static bool ArgEquals(Dictionary<string, string> args, string name, string expected)
        {
            foreach (KeyValuePair<string, string> pair in args)
            {
                if (string.Equals(pair.Key, name, StringComparison.OrdinalIgnoreCase))
                {
                    return string.Equals(pair.Value, expected, StringComparison.Ordinal);
                }
            }
            return false;
        }

        private static RemotePermissionDecision Refuse(RemotePermissionDecision decision, RemoteOutcome outcome, string reason)
        {
            decision.Kind = RemoteDecisionKind.Refuse;
            decision.Outcome = outcome;
            decision.Reason = reason;
            return decision;
        }

        private static RemoteGrantUpdateDecision Deny(string reason)
        {
            return new RemoteGrantUpdateDecision { Allowed = false, Reason = reason };
        }
    }
}
