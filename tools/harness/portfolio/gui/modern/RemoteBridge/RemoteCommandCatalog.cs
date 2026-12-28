#nullable enable
// CANONR-1018 (child 1/6 of CANONR-0943): the verbs a paired device may ask PQShell for, in code.
// Kept in step with docs/cli-commands.pqshell.json (APP-COMMANDS rule 18); tools/tests/pqshell-remote-bridge.tests.ps1
// compares the two, so a verb added to one and not the other fails the fast suite.
using System;
using System.Collections.Generic;

namespace PQShell.Modern.RemoteBridge
{
    public sealed class RemoteVerbSpec
    {
        public RemoteVerbSpec(string name, string riskClass, RemoteConfirmMode confirm, bool isRemote, string title, params string[] requiredArgs)
        {
            Name = name;
            RiskClass = riskClass;
            Confirm = confirm;
            IsRemote = isRemote;
            Title = title;
            RequiredArgs = requiredArgs;
            Tier = isRemote ? RemoteCommandCatalog.TierOfRiskClass(riskClass) : RemoteRiskTier.LocalOnly;
        }

        /// <summary>Canonical verb name, lower case, single spaces ("ticket pin").</summary>
        public string Name { get; }
        /// <summary>APP-COMMANDS rule 14 class: safe, reads-user-data, writes-user-data, leaves-machine, device-power, runs-code.</summary>
        public string RiskClass { get; }
        public RemoteConfirmMode Confirm { get; }
        /// <summary>False for a verb the manifest declares without a remote member: base window verbs and every setup verb.</summary>
        public bool IsRemote { get; }
        /// <summary>REMOTE-CONTROL rule 7 remote.title: at most 40 characters, starts with a verb, names no option.</summary>
        public string Title { get; }
        public IReadOnlyList<string> RequiredArgs { get; }
        public RemoteRiskTier Tier { get; }
    }

    public static class RemoteCommandCatalog
    {
        public const string ForceKillVerb = "worker kill";
        public const string SkillRunVerb = "skill run";
        public const string SetupPrefix = "setup ";
        public const string AntivirusPrefix = "antivirus ";

        private static readonly RemoteVerbSpec[] AllVerbs = new RemoteVerbSpec[]
        {
            // Base verbs (APP-COMMANDS rule 17). commands, version and status answer remotely; show and quit stay on the PC.
            new RemoteVerbSpec("commands", "safe", RemoteConfirmMode.Grant, true, "List the commands"),
            new RemoteVerbSpec("version", "safe", RemoteConfirmMode.Grant, true, "Read the version"),
            new RemoteVerbSpec("status", "safe", RemoteConfirmMode.Grant, true, "Check the bridge status"),
            new RemoteVerbSpec("show", "safe", RemoteConfirmMode.Grant, false, "Show a window", "page"),
            new RemoteVerbSpec("quit", "safe", RemoteConfirmMode.Grant, false, "Close PQShell"),

            // Read-only tier.
            new RemoteVerbSpec("dashboard summary", "reads-user-data", RemoteConfirmMode.Grant, true, "Read the dashboard summary"),
            new RemoteVerbSpec("queue list", "reads-user-data", RemoteConfirmMode.Grant, true, "Read a project queue", "project"),
            new RemoteVerbSpec("workers list", "reads-user-data", RemoteConfirmMode.Grant, true, "List the active workers"),
            new RemoteVerbSpec("report show", "reads-user-data", RemoteConfirmMode.Grant, true, "Read a report", "name"),
            new RemoteVerbSpec("ticket spec", "reads-user-data", RemoteConfirmMode.Grant, true, "Read a ticket spec", "project", "id"),
            new RemoteVerbSpec("ticket reader", "reads-user-data", RemoteConfirmMode.Grant, true, "Read a ticket with media and timeline", "project", "id"),
            new RemoteVerbSpec("ticket attachment", "reads-user-data", RemoteConfirmMode.Grant, true, "Read a ticket attachment", "project", "id", "name"),
            new RemoteVerbSpec("triage list", "reads-user-data", RemoteConfirmMode.Grant, true, "Read the triage inbox"),
            new RemoteVerbSpec("sessions list", "reads-user-data", RemoteConfirmMode.Grant, true, "List active desktop sessions"),
            new RemoteVerbSpec("session attach", "reads-user-data", RemoteConfirmMode.Grant, true, "Attach to a desktop session", "session"),
            new RemoteVerbSpec("skills list", "reads-user-data", RemoteConfirmMode.Grant, true, "List approved skills"),
            new RemoteVerbSpec("scripts list", "reads-user-data", RemoteConfirmMode.Grant, true, "List project script presets"),
            new RemoteVerbSpec("lab list", "reads-user-data", RemoteConfirmMode.Grant, true, "List test lab targets and leases"),
            new RemoteVerbSpec("screenshot capture", "reads-user-data", RemoteConfirmMode.Grant, true, "Take a stage or device screenshot", "target"),

            // Everyday control tier.
            new RemoteVerbSpec("ticket pin", "writes-user-data", RemoteConfirmMode.Grant, true, "Pin a ticket", "project", "id"),
            new RemoteVerbSpec("ticket hold", "writes-user-data", RemoteConfirmMode.Grant, true, "Hold a project or ticket", "target"),
            new RemoteVerbSpec("ticket release", "writes-user-data", RemoteConfirmMode.Grant, true, "Release a held project or ticket", "target"),
            new RemoteVerbSpec("queue pause", "writes-user-data", RemoteConfirmMode.Grant, true, "Pause the queue"),
            new RemoteVerbSpec("queue resume", "writes-user-data", RemoteConfirmMode.Grant, true, "Resume the queue"),
            new RemoteVerbSpec("queue stop", "writes-user-data", RemoteConfirmMode.Grant, true, "Stop the queue"),
            new RemoteVerbSpec("voice task", "writes-user-data", RemoteConfirmMode.Grant, true, "Add a spoken task"),
            new RemoteVerbSpec("approval decide", "writes-user-data", RemoteConfirmMode.Grant, true, "Answer a routine approval", "approval", "decision"),
            new RemoteVerbSpec("quiz answer", "writes-user-data", RemoteConfirmMode.Grant, true, "Answer a quiz question", "question", "answer"),
            new RemoteVerbSpec("owner-action decide", "writes-user-data", RemoteConfirmMode.Grant, true, "Resolve or defer an owner action", "target", "decision"),
            new RemoteVerbSpec("device-test decide", "writes-user-data", RemoteConfirmMode.Grant, true, "Record a device test result", "project", "id", "decision"),
            new RemoteVerbSpec("lab hold", "writes-user-data", RemoteConfirmMode.Grant, true, "Toggle owner hold on a lab target", "target", "state"),

            // High-risk tier. Force kill also needs the double confirmation; the preset script is confirmed on the PC every time.
            new RemoteVerbSpec(ForceKillVerb, "leaves-machine", RemoteConfirmMode.Grant, true, "Force stop a worker", "worker", "confirm-first", "confirm-second"),
            new RemoteVerbSpec("session launch", "runs-code", RemoteConfirmMode.Grant, true, "Start an agent session", "project"),
            new RemoteVerbSpec("session input", "runs-code", RemoteConfirmMode.Grant, true, "Send input to a session", "session"),
            new RemoteVerbSpec("session stop", "runs-code", RemoteConfirmMode.Grant, true, "Stop a desktop session", "session"),
            new RemoteVerbSpec(SkillRunVerb, "runs-code", RemoteConfirmMode.Grant, true, "Run an approved skill", "skill"),
            new RemoteVerbSpec("build run", "runs-code", RemoteConfirmMode.Grant, true, "Start a build", "project"),
            // CANONR-1073: delivered debug APK of a ready build, chunked like ticket attachment; release outputs refused.
            new RemoteVerbSpec("build artifact", "reads-user-data", RemoteConfirmMode.Grant, true, "Download a build artifact", "project", "build"),
            new RemoteVerbSpec("stage wake", "device-power", RemoteConfirmMode.Grant, true, "Wake the stage machine", "stage"),
            new RemoteVerbSpec("stage sleep", "device-power", RemoteConfirmMode.Grant, true, "Put the stage machine to sleep", "stage"),
            new RemoteVerbSpec("script run", "runs-code", RemoteConfirmMode.Device, true, "Run a preset script", "preset"),

            // Local only: no remote member, so no remote client can widen its own permissions.
            new RemoteVerbSpec("setup listen", "writes-user-data", RemoteConfirmMode.Grant, false, "Switch remote listening", "state"),
            new RemoteVerbSpec("setup mode", "writes-user-data", RemoteConfirmMode.Grant, false, "Switch the remote access mode", "mode"),
            new RemoteVerbSpec("setup grant", "writes-user-data", RemoteConfirmMode.Grant, false, "Grant a device a command class", "device", "class", "consent"),
            new RemoteVerbSpec("setup revoke", "writes-user-data", RemoteConfirmMode.Grant, false, "Revoke a device", "device"),
            new RemoteVerbSpec("setup status", "safe", RemoteConfirmMode.Grant, false, "Read the remote setup"),

            // APP-COMMANDS section 22: the Defender exclusions of PQShell's own files, changed only by a local administrator.
            new RemoteVerbSpec("antivirus status", "safe", RemoteConfirmMode.Grant, false, "Read the antivirus exclusion state"),
            new RemoteVerbSpec("antivirus add", "writes-user-data", RemoteConfirmMode.Grant, false, "Add PQShell to antivirus exclusions"),
            new RemoteVerbSpec("antivirus remove", "writes-user-data", RemoteConfirmMode.Grant, false, "Remove the antivirus exclusions"),
        };

        public static IReadOnlyList<RemoteVerbSpec> All { get { return AllVerbs; } }

        /// <summary>Lower case, single spaces, no edge spaces: how a verb is compared everywhere.</summary>
        public static string NormalizeVerb(string? verb)
        {
            if (string.IsNullOrWhiteSpace(verb)) return "";
            string[] parts = verb!.Trim().ToLowerInvariant().Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
            return string.Join(" ", parts);
        }

        public static RemoteVerbSpec? Find(string? verb)
        {
            string name = NormalizeVerb(verb);
            if (name.Length == 0) return null;
            foreach (RemoteVerbSpec spec in AllVerbs)
            {
                if (string.Equals(spec.Name, name, StringComparison.Ordinal)) return spec;
            }
            return null;
        }

        /// <summary>True for "setup" and every verb that starts with "setup ", declared or not: a remote caller never reaches the setup family.</summary>
        public static bool IsSetupVerb(string? verb)
        {
            string name = NormalizeVerb(verb);
            return string.Equals(name, "setup", StringComparison.Ordinal) || name.StartsWith(SetupPrefix, StringComparison.Ordinal);
        }

        /// <summary>safe and reads-user-data are Read-only, writes-user-data is Everyday, everything that leaves the program is High-risk.</summary>
        public static RemoteRiskTier TierOfRiskClass(string? riskClass)
        {
            switch (riskClass)
            {
                case "safe":
                case "reads-user-data":
                    return RemoteRiskTier.ReadOnly;
                case "writes-user-data":
                    return RemoteRiskTier.Everyday;
                case "leaves-machine":
                case "device-power":
                case "runs-code":
                    return RemoteRiskTier.HighRisk;
                default:
                    return RemoteRiskTier.HighRisk;
            }
        }
    }
}
