// The program's judgement of a status move by the active scheme, made before the writer runs (CANONR-1577). No rule is
// written a second time: a requirement's verdict and text come from the script that checks it. The program itself
// refuses only what the scheme alone says (an unknown status, a move the scheme does not open), and names to the writer
// the check scripts the scheme asks for on a move where the script would not run them by its own.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace PQShell.Tickets;

/// <summary>Refusal: the move is refused now. Deferred: it is refused unless a script refuses it first.
/// Checks: the check scripts the writer has to run besides its own.</summary>
internal sealed record Judgement(string? Refusal, string? Deferred, List<string> Checks)
{
    public static Judgement Open() => new(null, null, new List<string>());
}

internal static class Judge
{
    /// <summary>The environment variable of the writer's run that carries the added check scripts.</summary>
    public const string ChecksVariable = "SZA_SCHEME_CHECKS";

    private static readonly string[] Closing = { "Implemented", "Verified", "BlockNeedUserTest" };
    private static readonly string[] Finished = { "Implemented", "Verified" };

    /// <summary>The moves of one request. Every refusal of a batch is kept; anything unreadable judges nothing, and
    /// the script then refuses in its own words.</summary>
    public static Judgement Of(Project project, JsonObject change, JsonObject env)
    {
        var all = Judgement.Open();
        if (Node.Str(change["Status"]) is not { Length: > 0 } to || !string.IsNullOrEmpty(Node.Str(env["SZA_SPEC_CATALOG_DIR"]))) return all;
        var ids = Node.Strings(change["Id"]).Concat(Node.Strings(change["Ids"]))
            .SelectMany(i => i.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)).ToList();
        try
        {
            if (Flows.Of(project) is not { Scheme: { } scheme } flow) return all;
            var refusals = new List<string>();
            var deferred = new List<string>();
            foreach (var id in ids)
            {
                var one = One(project, flow, scheme, id, to, Node.Str(change["ExpectedStatus"]));
                if (one.Refusal != null) refusals.Add(one.Refusal);
                if (one.Deferred != null) deferred.Add(one.Deferred);
                all.Checks.AddRange(one.Checks.Where(c => !all.Checks.Contains(c)));
            }
            return all with
            {
                Refusal = refusals.Count > 0 ? string.Join("\n", refusals) : null,
                Deferred = deferred.Count > 0 ? string.Join("\n", deferred) : null,
            };
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException or ArgumentException)
        {
            Console.Error.WriteLine($"judge: {project.Key} is left to the script ({e.Message})");
            return Judgement.Open();
        }
    }

    private static Judgement One(Project project, Flow flow, Scheme scheme, string id, string asked, string? expected)
    {
        var result = Judgement.Open();
        if (Row(project, id) is not { } row || Node.Str(row["status"]) is not { } from) return result;
        if (expected != null && !expected.Equals(from, StringComparison.OrdinalIgnoreCase)) return result;
        // The script takes a status word in any case, so the scheme's spelling is looked up the same way.
        var to = scheme.Statuses.FirstOrDefault(s => s.Equals(asked, StringComparison.OrdinalIgnoreCase));
        if (to == null)
            return result with
            {
                Refusal = $"Cannot validate argument on parameter 'Status'. The argument \"{asked}\" does not belong to the set \"{string.Join(",", scheme.Statuses)}\" " +
                    "specified by the ValidateSet attribute. Supply an argument that is in the set and then try the command again.",
            };
        if (to.Equals(from, StringComparison.OrdinalIgnoreCase)) return result;

        string Refused(string why) => $"Cannot move '{id}' from {from} to {to}: {why}";
        if (scheme.Resolves(from) && !scheme.Allowed(from, to))
        {
            var rule = scheme.Rules(from, to).FirstOrDefault(r => r["refuse"] != null && r["when"] == null);
            return result with
            {
                Refusal = Refused(Node.Str(rule?["refuse"]) ?? $"the scheme {scheme.Name} has no rule for this move."),
            };
        }

        var facts = Facts(project, row, from);
        var rules = scheme.Rules(from, to).Where(r => r["when"] == null || Moves.Holds(scheme, r["when"] as JsonObject, facts)).ToList();
        var conditional = rules.FirstOrDefault(r => r["refuse"] != null && r["when"] != null);
        if (conditional != null) return result with { Deferred = Refused(Node.Str(conditional["refuse"]) ?? "the scheme refuses this move.") };

        var transitions = Node.Objects(scheme.Json["transitions"]).ToList();
        rules.AddRange(rules.Select(r => transitions.FirstOrDefault(i => Node.Str(i["id"]) == Node.Str(r["includes"]))).OfType<JsonObject>().ToList());
        JsonObject? profile = null;
        foreach (var requirement in rules.SelectMany(r => Node.Objects(r["requires"])))
        {
            if (Node.Str(requirement["optIn"]) is { } key && !On(profile ??= Profile(project), key)) continue;
            if (Own(requirement, from, to)) continue;
            var gate = Node.Str(requirement["gate"]);
            var script = gate == null ? null
                : Node.Str(Node.Objects(flow.Gates?["gates"]).FirstOrDefault(g => Node.Str(g["id"]) == gate)?["script"]);
            // A block note is judged by the status it enters, so its checker answers nothing for another one.
            if (script != null && Regex.IsMatch(script, @"^spec_catalog/check-[a-z-]+\.ps1$") && script != "spec_catalog/check-block-note.ps1")
                result.Checks.Add(script[(script.IndexOf('/') + 1)..]);
            else
                return result with
                {
                    Refusal = Refused($"the scheme {scheme.Name} asks {gate ?? Node.Str(requirement["kind"])} on this move, and no script checks it there."),
                };
        }
        return result;
    }

    /// <summary>Whether the writing script runs this requirement's check on this move by its own.</summary>
    private static bool Own(JsonObject requirement, string from, string to) => Node.Str(requirement["kind"]) switch
    {
        "gate" => Node.Str(requirement["gate"]) switch
        {
            "owner-inputs" => to == "Approved",
            "audit-recorded" or "headings-unique" or "spec-size" or "release-note" or "published-docs" => Closing.Contains(to),
            "evidence-durable" or "open-items-carried" => Finished.Contains(to),
            "plan-contract" => from == "Draft" && Finished.Contains(to),
            "probe-present" => to == "BlockNeedUserTest",
            "probe-absent" => from == "BlockNeedUserTest",
            "no-machine-wait" or "no-dependency-cycle" => to == "BlockByOtherTask",
            _ => false,
        },
        "attr" => Node.Str(requirement["field"]) == "deviceCheck" && to == "BlockNeedUserTest",
        "note" => requirement["anyPattern"] != null ? to == "Archived" : to.StartsWith("Block", StringComparison.Ordinal),
        "note-token" => to == "BlockQuestions",
        "link" => to == "BlockByOtherTask",
        "owner-items" => from == "BlockQuestions" && to != "Archived" && !to.StartsWith("Block", StringComparison.Ordinal),
        _ => false,
    };

    /// <summary>The ledger row of a ticket by its id or a former one, from the files as they are now.</summary>
    private static JsonObject? Row(Project project, string id)
    {
        JsonObject? former = null;
        foreach (var ledger in project.Ledgers.Where(l => l.Kind != "burned"))
        {
            if (Portfolio.Read(project.Full(ledger.Relative)) is not { } data) continue;
            foreach (var line in Encoding.UTF8.GetString(data).Split('\n'))
            {
                if (!line.Contains('"' + id + '"', StringComparison.OrdinalIgnoreCase)) continue;
                if (JsonNode.Parse(line.Trim().TrimStart('\uFEFF')) is not JsonObject row) continue;
                if (id.Equals(Node.Str(row["id"]), StringComparison.OrdinalIgnoreCase)) return row;
                if (Node.Strings(row["formerIds"]).Contains(id, StringComparer.OrdinalIgnoreCase)) former ??= row;
            }
        }
        return former;
    }

    private static Facts Facts(Project project, JsonObject row, string from)
    {
        var text = "";
        if (Node.Str(row["file"]) is { } file && Portfolio.Read(project.Full(file)) is { } data) text = Encoding.UTF8.GetString(data);
        var fields = new Dictionary<string, string>(StringComparer.Ordinal);
        if (Regex.Match(text, @"^\*\*Complexity:\*\*\s*(\d+)", RegexOptions.Multiline) is { Success: true } grade) fields["grade"] = grade.Groups[1].Value;
        var (_, actions) = Moves.OwnerItems(text, from == "BlockQuestions" ? Node.Str(row["statusNote"]) ?? "" : "");
        return new Facts(from, fields, actions, 0);
    }

    private static JsonObject Profile(Project project) =>
        Portfolio.Read(project.Full(Project.ProfileName)) is { } data ? Node.Parse(data) : new JsonObject();

    private static bool On(JsonObject profile, string key)
    {
        JsonNode? node = profile;
        foreach (var part in key.Split('.')) node = (node as JsonObject)?[part];
        return node is JsonArray list ? list.Count > 0 : Node.True(node);
    }
}
