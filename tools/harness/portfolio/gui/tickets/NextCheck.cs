// "What is next" asked twice: of the program (Picker.cs) and of today's picker (portfolio/picker-answers.ps1).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading.Tasks;

namespace PQShell.Tickets;

internal sealed class NextResult
{
    public required string Project { get; init; }
    /// <summary>Why the program leaves this project to the scripts; empty when it answers.</summary>
    public string Declined { get; set; } = "";
    /// <summary>The project changed during every attempt, so the two answers are about different moments.</summary>
    public bool Moving { get; set; }
    public string Head { get; set; } = "";
    public double ProgramMs { get; set; }
    public long ScriptMs { get; set; }
    public List<string> Differences { get; } = new();

    public JsonObject ToJson() => new()
    {
        ["project"] = Project, ["head"] = Head, ["declined"] = Declined, ["moving"] = Moving, ["programMs"] = ProgramMs, ["scriptMs"] = ScriptMs,
        ["differences"] = new JsonArray(Differences.Select(d => (JsonNode?)JsonValue.Create(d)).ToArray()),
    };
}

internal static class NextCheck
{
    private const int Attempts = 3;
    private static readonly TimeSpan AnswerWait = TimeSpan.FromSeconds(120);

    /// <summary>Throws InvalidOperationException when today's picker cannot be asked at all.</summary>
    public static List<NextResult> Run(IReadOnlyList<Project> projects, Func<Project, JsonObject> ask)
    {
        using var scripts = new Scripts(Portfolio.Projects());
        return projects.Select(p => One(p, ask, scripts)).ToList();
    }

    private static NextResult One(Project project, Func<Project, JsonObject> ask, Scripts scripts)
    {
        var result = new NextResult { Project = project.Key };
        for (var attempt = 1; ; attempt++)
        {
            var clock = Stopwatch.StartNew();
            var before = ask(project);
            result.ProgramMs = Math.Round(clock.Elapsed.TotalMilliseconds, 2);
            if (Refusal(before) is { } refusal)
            {
                result.Declined = refusal;
                return result;
            }
            clock.Restart();
            var today = scripts.Ask(project.Root);
            result.ScriptMs = clock.ElapsedMilliseconds;
            var after = ask(project);
            if (Refusal(after) is { } late)
            {
                result.Declined = late;
                return result;
            }
            var (first, second) = (Said(before), Said(after));
            result.Head = second[0].Value;
            var differences = today["ok"]?.GetValue<bool>() == true
                ? second.Zip(Said(today["payload"]!.AsObject())).Where(x => x.First.Value != x.Second.Value)
                    .Select(x => $"{x.First.Name}: program {Short(x.First.Value, x.Second.Value)}, picker {Short(x.Second.Value, x.First.Value)}").ToList()
                : new List<string> { "the picker failed and the program answered: " + today["message"] };
            if (differences.Count == 0) return result;
            // Both program answers alike: nothing moved between them, so the difference is real. Asked once more all the
            // same, because a file can change and change back.
            if (attempt < Attempts) continue;
            if (first.SequenceEqual(second)) result.Differences.AddRange(differences);
            else result.Moving = true;
            return result;
        }
    }

    private static string? Refusal(JsonObject answer) => answer["supported"]?.GetValue<bool>() == true ? null
        : string.Join(" ", new[] { answer["reason"]?.ToString(), answer["detail"]?.ToString() }.Where(t => !string.IsNullOrEmpty(t)));

    /// <summary>What the two are held against each other by: who is next, the first ten, and who is out for which reason.</summary>
    private static (string Name, string Value)[] Said(JsonObject answer)
    {
        static IEnumerable<string> Each(JsonNode? list, Func<JsonObject, string> say) =>
            (list is JsonArray a ? a.AsEnumerable() : list == null ? Enumerable.Empty<JsonNode?>() : new[] { list }).Select(n => n is JsonObject o ? say(o) : n?.ToString() ?? "");
        static string Id(JsonObject o) => o["id"]?.ToString() ?? "";
        string Set(string name, Func<JsonObject, string> say) => string.Join("; ", Each(answer[name], say).OrderBy(t => t, StringComparer.Ordinal));
        var head = answer["selected"] is JsonObject selected ? Id(selected) : "none (" + answer["selected_none_reason"] + ")";
        return new[]
        {
            ("head", head),
            ("first ten", string.Join(" ", Each(answer["ranked"], Id).Take(10))),
            ("skipped", Set("auto_skipped", o => $"{Id(o)} {o["reason"]}: {o["detail"]}")),
            ("malformed", Set("malformed", Id)),
            ("leased", Set("leased_ids", Id)),
            ("skip cache", Set("skip_cached_ids", Id)),
            ("skip cache overridden", Set("skip_cache_overridden_ids", Id)),
            ("counts", $"{answer["total"]} rows, {answer["eligible_count"]} eligible, {Each(answer["ranked"], Id).Count()} ranked"),
        };
    }

    /// <summary>A long list is shown from the place where the two part.</summary>
    private static string Short(string text, string other)
    {
        var at = 0;
        while (at < text.Length && at < other.Length && text[at] == other[at]) at++;
        var from = Math.Max(0, at - 40);
        var part = text.Substring(from, Math.Min(160, text.Length - from));
        return "[" + (from > 0 ? ".." : "") + part + (from + part.Length < text.Length ? ".." : "") + "]";
    }

    /// <summary>One process of the scripts for all projects: a repository path in, a JSON line out.</summary>
    private sealed class Scripts : IDisposable
    {
        private readonly Process _process;

        public Scripts(IEnumerable<Project> projects)
        {
            var start = new ProcessStartInfo("pwsh")
            {
                UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true,
                StandardOutputEncoding = new UTF8Encoding(false), StandardInputEncoding = new UTF8Encoding(false),
            };
            foreach (var word in new[] { "-NoProfile", "-NonInteractive", "-File", Find(projects) }) start.ArgumentList.Add(word);
            // The caller's own pass must not make its lease invisible to one of the two.
            foreach (var name in start.Environment.Keys.Where(k => k.StartsWith("SZA_PASS_", StringComparison.OrdinalIgnoreCase)).ToList()) start.Environment.Remove(name);
            foreach (var name in new[] { "SZA_PROJECT_ROOT", "SZA_PROFILE_PATH" }) start.Environment.Remove(name);
            start.Environment["SZA_TICKET_ENGINE"] = "off";
            start.Environment["SZA_PQ_RANK_REUSE"] = "0";
            try { _process = Process.Start(start) ?? throw new InvalidOperationException("today's picker did not start"); }
            catch (System.ComponentModel.Win32Exception e) { throw new InvalidOperationException("today's picker did not start: " + e.Message); }
            // Seconds of script work for a check nobody waits for: behind everything else on the computer.
            try { _process.PriorityClass = ProcessPriorityClass.BelowNormal; }
            catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { }
        }

        private static string Find(IEnumerable<Project> projects)
        {
            var roots = new[] { Environment.GetEnvironmentVariable("SZA_HARNESS_ROOT") }.Concat(projects.Select(p => p.Full("tools/harness")));
            return roots.Where(r => !string.IsNullOrWhiteSpace(r)).Select(r => Path.Combine(r!, "portfolio", "picker-answers.ps1")).FirstOrDefault(File.Exists)
                ?? throw new InvalidOperationException("no portfolio/picker-answers.ps1 in SZA_HARNESS_ROOT or a registered project");
        }

        public JsonObject Ask(string root)
        {
            try
            {
                _process.StandardInput.WriteLine(root);
                _process.StandardInput.Flush();
                var line = _process.StandardOutput.ReadLineAsync();
                if (!line.Wait(AnswerWait)) throw new InvalidOperationException("today's picker did not answer for " + root);
                return JsonNode.Parse(line.Result ?? throw new InvalidOperationException("today's picker ended at " + root))!.AsObject();
            }
            catch (IOException e) { throw new InvalidOperationException("today's picker ended: " + e.Message); }
        }

        public void Dispose()
        {
            try
            {
                _process.StandardInput.Close();
                if (!_process.WaitForExit(3000)) _process.Kill(true);
            }
            catch (Exception e) when (e is IOException or InvalidOperationException) { }
            _process.Dispose();
        }
    }
}
