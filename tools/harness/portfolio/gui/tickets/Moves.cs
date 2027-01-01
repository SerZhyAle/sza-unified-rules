// What the active scheme lets one ticket do next (CANONR-1576): the open moves, what each needs and does, the
// automatic moves, the holds and the open owner items. It only reads; no script runs.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace PQShell.Tickets;

/// <summary>What a condition of the scheme is judged by.</summary>
internal sealed record Facts(string Status, IReadOnlyDictionary<string, string> Fields, IReadOnlyList<string> Actions, int Blockers);

internal static class Moves
{
    private static readonly Regex Answered = new(@"^### Questions \(v\d+, \d{4}-\d{2}-\d{2}\)\s+- answered ", RegexOptions.Compiled);
    private static readonly Regex Question = new(@"^\s*(?:[-*]\s*)?\**(Q\d*:.+\?)", RegexOptions.Compiled);
    private static readonly Regex Action = new(@"^\s*[-*]\s+\**(DO|APPROVE):\**\s*(.*?)\s*$", RegexOptions.Compiled);
    private static readonly Regex Closed = new(@" - (?:done|dropped|approved) \d{4}-\d{2}-\d{2}", RegexOptions.Compiled);
    private static readonly Regex Noted = new(@"(?<![A-Za-z0-9])(Q|DO|APPROVE):\s*(.+?)(?=(?:\s*;\s*|\s+)(?:APPROVE|DO|Q):|$)", RegexOptions.Compiled);

    /// <summary>The open owner items of a ticket text and, for a ticket that waits on the owner, of its status note.</summary>
    public static (List<string> Questions, List<string> Actions) OwnerItems(string body, string note)
    {
        var questions = new List<string>();
        var actions = new List<string>();
        var kinds = new HashSet<string>(StringComparer.Ordinal);
        var answered = false;
        // Actions and approvals are read where the quiz reads them: under Owner inputs and in a question block.
        var (owner, block) = (0, false);
        foreach (var line in body.Split('\n').Select(l => l.TrimEnd('\r')))
        {
            if (Regex.IsMatch(line, @"^#{1,3}(\s|$)")) (answered, block) = (Answered.IsMatch(line), line.StartsWith("### Questions (", StringComparison.Ordinal));
            if (Regex.Match(line, @"^(#{1,6})\s+(\d+(\.\d+)*\.?\s+)?(Owner inputs\b)?") is { Success: true } head)
            {
                var level = head.Groups[1].Length;
                if (level <= owner) owner = 0;
                if (head.Groups[4].Success) owner = level;
            }
            if (Question.Match(line) is { Success: true } q && !answered) questions.Add(q.Groups[1].Value);
            if ((owner == 0 && !block) || Action.Match(line) is not { Success: true } a) continue;
            kinds.Add(a.Groups[1].Value);
            if (!answered && !Closed.IsMatch(line)) actions.Add(a.Groups[1].Value + ": " + a.Groups[2].Value);
        }
        foreach (Match m in Noted.Matches(note))
        {
            var (kind, text) = (m.Groups[1].Value, m.Groups[2].Value.Trim().TrimEnd(';'));
            if (kind == "Q") { if (questions.Count == 0) questions.Add("Q: " + text); }
            else if (!kinds.Contains(kind)) actions.Add(kind + ": " + text);
        }
        return (questions, actions);
    }

    public static void Describe(Flow flow, Facts facts, JsonObject result)
    {
        if (flow.Scheme is not { } scheme) return;
        var all = Node.Objects(scheme.Json["transitions"]).ToList();
        var lines = new List<(string To, string Text)>();
        foreach (var to in scheme.Statuses.Where(scheme.Moves(facts.Status).Contains))
        {
            var rules = scheme.Rules(facts.Status, to).Where(r => r["when"] == null || Holds(scheme, r["when"] as JsonObject, facts)).ToList();
            if (rules.Any(r => r["refuse"] != null && r["when"] != null)) continue;
            rules.AddRange(rules.Select(r => all.FirstOrDefault(i => Node.Str(i["id"]) == Node.Str(r["includes"]))).OfType<JsonObject>().ToList());
            string Part(string word, IEnumerable<string> items)
            {
                var list = items.Distinct().ToList();
                return list.Count == 0 ? "" : $"; {word} {string.Join(", ", list)}";
            }
            var text = Part("needs", rules.SelectMany(r => Node.Objects(r["requires"])).SelectMany(q => Needs(flow, q)))
                + Part("advises", rules.SelectMany(r => Node.Objects(r["advice"])).SelectMany(q => Needs(flow, q)))
                + Part("does", rules.SelectMany(r => Node.Objects(r["effects"])).Select(Effect));
            lines.Add((to, text.TrimStart(';', ' ')));
        }
        // Moves that ask and do the same share a line.
        result["moves"] = Array(lines.GroupBy(l => l.Text).Select(g => string.Join(", ", g.Select(l => l.To)) + (g.Key.Length > 0 ? ": " + g.Key : "")));

        var always = Node.Objects(scheme.Json["always"]?["effects"]).Select(Effect).ToList();
        if (always.Count > 0) result["everyMove"] = string.Join(", ", always);

        result["automatic"] = Array(Node.Objects(scheme.Json["automatic"]).Where(a => scheme.Matches(a["from"], facts.Status)).Select(a =>
            $"{Node.Str(a["id"])} on {Node.Str(a["trigger"])}{If(a["when"])}: to {string.Join(", ", Targets(a["to"]))}"));

        result["holds"] = Array(Node.Objects(scheme.Json["holds"])
            .Where(h => h["when"] is JsonObject when && Holds(scheme, when, facts))
            .Select(h => Node.Str(h["id"]) + (Node.Str(h["when"]?["projectState"]) is { } state ? " while " + state : "")));
    }

    private static JsonArray Array(IEnumerable<string> items) => new(items.Select(i => (JsonNode?)JsonValue.Create(i)).ToArray());

    private static string If(JsonNode? when) => when is JsonObject o && o.Count > 0 ? " if " + string.Join(", ", o.Select(p => p.Key)) : "";

    private static IEnumerable<string> Targets(JsonNode? to) => to switch
    {
        JsonArray list => list.SelectMany(Targets),
        JsonObject choice => new[] { Node.Str(choice["to"]) + (Node.Str(choice["when"]) is { } when ? " if " + when : "") },
        _ => Node.Strings(to),
    };

    /// <summary>The check ids of the gate registry that carry a requirement out; its own name when none is mapped.
    /// A trailing ? marks one the project profile has to switch on.</summary>
    private static IEnumerable<string> Needs(Flow flow, JsonObject requirement)
    {
        var checks = flow.Gates is { } registry ? Flow.ChecksOf(registry, requirement).ToList() : new List<string>();
        if (checks.Count == 0)
        {
            var name = Node.Str(requirement["gate"]) ?? Node.Str(requirement["field"]) ?? Node.Str(requirement["type"])
                ?? string.Join("/", Node.Strings(requirement["anyOf"]));
            checks.Add(Node.Str(requirement["kind"]) == "gate" ? name : (Node.Str(requirement["kind"]) + " " + name).Trim());
        }
        return requirement["optIn"] == null ? checks : checks.Select(c => c + "?");
    }

    private static string Effect(JsonObject effect)
    {
        var detail = Node.Str(effect["home"]) ?? Node.Str(effect["do"]) ?? Node.Str(effect["gate"]) ?? Node.Str(effect["item"]) ?? Node.Str(effect["field"]);
        var kind = Node.Str(effect["kind"]) ?? "";
        return detail == null ? kind : kind + " " + detail;
    }

    /// <summary>Whether a condition holds for the ticket. A condition on what the program does not know does not,
    /// except the state of the project, which the caller names beside the hold.</summary>
    internal static bool Holds(Scheme scheme, JsonObject? when, Facts facts)
    {
        if (when == null) return false;
        var known = false;
        if (when["ownerItem"] is { } item)
        {
            var token = Node.Str(scheme.Json["ownerItems"]?[Node.Str(item) ?? ""]?["token"]);
            if (token == null || !facts.Actions.Any(a => a.StartsWith(token, StringComparison.Ordinal))) return false;
            known = true;
        }
        if (when["status"] is { } status)
        {
            if (!scheme.Matches(status, facts.Status)) return false;
            known = true;
        }
        if (when["blockers"] != null)
        {
            if (facts.Blockers == 0) return false;
            known = true;
        }
        if (Node.Str(when["field"]) is { } field)
        {
            var value = facts.Fields.GetValueOrDefault(field);
            if (when["in"] is { } list)
            {
                if (value == null || !Node.Strings(list).Contains(value.Split(' ')[0])) return false;
            }
            else if (when["value"] is JsonValue limit && Node.Str(when["op"]) is { } op)
            {
                int compared;
                if (limit.TryGetValue<int>(out var number))
                {
                    var digits = Regex.Match(value ?? "", @"^\d+").Value;
                    var held = digits.Length > 0 ? int.Parse(digits, CultureInfo.InvariantCulture)
                        : when["absent"] is JsonValue fallback && fallback.TryGetValue<int>(out var other) ? other : (int?)null;
                    if (held == null) return false;
                    compared = held.Value.CompareTo(number);
                }
                else
                {
                    if (value == null) return false;
                    var text = Node.Str(limit) == "@today" ? DateTime.Now.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) : Node.Str(limit);
                    compared = string.CompareOrdinal(value, text);
                }
                if (!(op switch { ">" => compared > 0, ">=" => compared >= 0, "<" => compared < 0, "<=" => compared <= 0, "==" or "=" => compared == 0, _ => false })) return false;
            }
            else return false;
            known = true;
        }
        if (when["epic"] != null)
        {
            if (facts.Fields.GetValueOrDefault("epic") is not { Length: > 0 } epic || epic == "false") return false;
            known = true;
        }
        return known;
    }
}
