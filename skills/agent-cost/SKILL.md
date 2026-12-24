---
name: agent-cost
description: 'Measure agent cost from transcripts: tokens, context growth, tool failures, compaction. Triggers: «сколько стоит», «расход токенов», «замерь процесс».'
disable-model-invocation: true
---

# Agent cost - measure before you rule

Every cost argument about agent behaviour is wrong until it is measured, and the naive measurement is
wrong by roughly 3x. This skill carries the method and the extractor so a project does not re-derive
either. It answers one question - where does the spend actually go - and then hands you the evidence
needed to decide whether something deserves a gate, a compression, or nothing at all.

Use it before authoring a rule that cites cost, and after landing a process change to see whether it
did anything.

Canon: [AI_USAGE.md](../../rules/AI_USAGE.md) §3, §5 · [TESTING_AND_QA.md](../../rules/TESTING_AND_QA.md) §1

---

## Step 1 - Know the five defects before you trust any number

Each of these was found by a measurement that disagreed with itself. A tool that does not correct all
five produces confident, wrong numbers, and every decision downstream inherits them.

- **Deduplicate assistant usage by `requestId`, keeping the max per id.** One API response is written to
  the transcript as several records - thinking, text, one per tool call - and each repeats the same
  `usage` object verbatim. Forked sessions replay them again. Summing records instead of unique
  requests inflated tokens ~3x and all counts ~1.4x in the reference corpus. This is the big one.
- **Walk the transcript root recursively**, so nested subagent sessions are included. They were ~17% of
  traffic and had zero id overlap with the main tier - fully additive, and invisible to a flat glob.
  Report the tiers separately as well as combined: subagent conversations are structurally shorter, so
  a pooled average corrupts the per-turn headline.
- **Classify a hard tool failure by the error flag alone, never by a regex over the result body.** A
  source file containing the word `error` or a `catch` clause scores as a failed read; the reference
  corpus over-counted read failures ~25x that way. Keep a regex band only as a separately reported soft
  signal, and only over tools whose result body really is process output - the shell, subagent and
  skill calls. That band is not optional: a job that runs in the background reports a clean result even
  when it failed, so the flag alone under-reports.
- **Segment on the compaction boundary records** and report the percentile spread of the context size
  at each one. That series, not the total, is what tells you whether session boundaries are the problem.
- **Never count consumption by tool name.** Answering "is this artifact ever read again" by scanning
  for `Read` calls whose `file_path` matches it is invalid the moment the artifact is also written,
  searched, or opened through the shell. In the reference corpus the paths inside one plan directory
  appeared as `Edit.file_path` **2378** times, `Write.file_path` **762**, `Read.file_path` **740**,
  `Grep.path` **39** - the instrument was watching the smallest channel. Worse, *executing* a step in
  that project is an `Edit` that flips a `[ ]` checkbox to `[x]`, so the single event the metric
  existed to detect was the one event it could not see; and shell content reads (`head`, `sed`, `cat`,
  `Get-Content`, `Select-String`) carry no `file_path` field at all, so no tool-name scan sees them.
  The headline moved from "42% of these artifacts are never opened" to **3.8%** once every channel was
  counted and the population cleaned. The sensitivity across channel subsets on the same mature
  population - Read only **41.0%**, plus shell reads **25.6%**, plus search and subagent reads but no
  `Edit` **11.5%**, all channels **3.8%** - is the finding: every variant that admits non-Read
  evidence destroys the original figure. A second, independent error rode along with it, **population
  contamination**: the denominator was "any directory named `<ticket>_*`", which swept in crash logs,
  screenshots, research notes and an owner voice memo, and **17 of 126** directories held no plan at
  all. Define the population by what the artifact *is*, never by where it sits. So: before claiming an
  artifact is unread, enumerate every consumption channel, prefer a channel-union count, and state
  which channels it included. A single-channel count is not evidence.

## Step 2 - Run the extractor

```powershell
$sza = if ($env:CLAUDE_PLUGIN_ROOT) { $env:CLAUDE_PLUGIN_ROOT } else {
    $cfg = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
    $rec = "$cfg/plugins/installed_plugins.json"
    $cands = @()
    if (Test-Path -LiteralPath $rec) {
        $c = ((Get-Content -LiteralPath $rec -Raw | ConvertFrom-Json).plugins.'sza@sza-unified-rules' |
            Sort-Object lastUpdated -Descending | Select-Object -First 1).installPath
        if ($c -and (Test-Path -LiteralPath $c)) { $cands += $c }
    }
    $agy = Join-Path $HOME '.gemini/config/plugins/sza'
    if (Test-Path -LiteralPath $agy) {
        $t = (Get-Item -LiteralPath (Join-Path $agy 'tools') -ErrorAction SilentlyContinue).Target | Select-Object -First 1
        $a = if ($t) { Split-Path -Parent $t } else { $agy }
        if (Test-Path -LiteralPath $a) { $cands += $a }
    }
    $cands | Sort-Object {
        $v = Join-Path $_ 'CANON_VERSION'
        if (Test-Path -LiteralPath $v) { try { [version]((Get-Content -LiteralPath $v -Raw).Trim()) } catch { [version]'0.0.0.0' } } else { [version]'0.0.0.0' }
    } -Descending | Select-Object -First 1
}
python "$sza/tools/mine-agent-transcripts.py" --root <transcript-dir> --out <output-dir> [--since YYYY-MM-DD] [--until YYYY-MM-DD]
```

`CLAUDE_PLUGIN_ROOT` reaches the plugin's hook registrations, **not** a tool shell - unresolved it leaves
`python "/tools/mine-agent-transcripts.py"`, which fails on a path that was never there. Resolve it from the
install record as above, in the same call, since the next tool call gets a fresh interpreter.

Stack-agnostic on purpose - it reads Claude Code transcripts, which every project has, and references
no language or toolchain. Exit codes: 0 report written, 1 error, 2 cannot verify (root missing or
empty). A project may wrap it in its own operator entry point; the wrapper must forward those codes
rather than collapsing them.

**What a pass is handed before it reads a line of the task** is measured by a second, read-only script,
[measure-regulation-cost.ps1](../../tools/measure-regulation-cost.ps1): the default runner prompt, the
session-start injection, the agent-rules files, the skill listing and the lifecycle skill by section, the
sections agents write into closed tickets, and - from the portfolio run log - passes per closed ticket by
model and the share of cached input that fixed text can account for. Run it before proposing to cut a
rule text and again after the cut; `-PluginRoot` points it at another copy of the canon text. Third-party
plugin skill listings and eager MCP tool schemas add to the same per-request fixed prompt overhead and
should be toggled off on demand when unused ([AI_USAGE.md](../../rules/AI_USAGE.md) §3).

**Own-programs adoption** across all seven agent providers is measured by
[count-own-programs.py](../../tools/count-own-programs.py) (per project, step family, failure rate, median/p90
elapsed time, throwaway scripts, fallback-reason compliance, placebo split, and `--baseline` comparison).

## Step 3 - Record a baseline before changing anything

Write the numbers down before the first edit, in the ticket or wherever the work is tracked. At
minimum: unique requests, cached input volume, the median and p90 context size at compaction, the hard
failure rate and the soft-band rate, and the wall clock of whatever gate battery the project runs.

A baseline recorded after the change is not a baseline.

## Step 4 - Read the result against what it can actually prove

Three traps, each of which produced a confident wrong answer in the reference project:

- **A window that mostly predates the change measures nothing.** Re-run no sooner than two weeks after
  the change is live. A one-day delta is the old corpus plus one day, and that day is usually the work
  itself. If the interval has not elapsed, report the partial measurement and name which figures need
  the full window - do not present a carry-forward as an effect.
- **A number that did not move can still be the right number.** If nothing has landed that would move
  it, an unchanged metric is evidence the metric is measuring the right thing.
- **A before/after split needs a placebo.** Run the same split at a fake change date inside the
  pre-window; a delta that appears there too is drift, not the change. And a rate measured over a window
  the runner's own mode selected (only the tickets it chose to pick, only the runs it chose to retry) is
  that mode's rate, not the process's.

**Rank by the median and by median x count, never by the mean or the sum.** A per-item cost distribution
is skewed by a few stalled runs; the mean and the total rank the stalls. A total far above median x count
says the harness hung on that item, not that the item is expensive - read the outlier runs before blaming
the step.

**Wall time is not context.** Measured over 31 tickets, agent wall time tracked output tokens
(r = +0.681) and barely tracked context size (r = +0.065). Trimming always-loaded preamble cuts the token
bill; it does not make a run faster. Argue a speed change from output volume and tool waits, a bill change
from context.

**Cache-read volume is not subscription-allowance percent.** Different model tiers weigh differently per
token against a weekly subscription limit, so cache-read share from transcripts is not equivalent to
allowance share unless compared within one tier or weighed against the provider's own usage report. Also
report **uncompacted subagent runs** (peak context size with `compactions = 0`) separately from compacted
runs; when testing an auto-compact environment variable (`CLAUDE_CODE_AUTO_COMPACT_WINDOW` or
`CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`), confirm on live transcripts for the exact launch path (interactive vs
headless, main vs subagent) that compaction actually fired before claiming a fix.

## Step 5 - Decide gate, compress, or nothing

Feed the result into [AI_USAGE.md](../../rules/AI_USAGE.md) §5. A finding earns a mechanical gate only
when a defect actually reached the owner; otherwise it is compressed to one line and a pointer, or
dropped. Record what you dropped and the measurement that killed it, in the project's own record -
a refuted recommendation that stays undocumented gets re-proposed every audit.

**Check the subagent tier before anything else, because it is the largest single lever this measurement
can reach.** A harness's built-in general-purpose agent has no definition file, so it cannot carry a model
pin and takes the session's default - the most expensive tier - and the mining pass shows the tier split
and the per-type spawn counts side by side. The rule is [AI_USAGE.md](../../rules/AI_USAGE.md) §3, "route
a subagent to a tier deliberately". Two cautions specific to reading it *here*: the miner correlates a
spawn's type with its own messages' model only when run with `--by-project` over a whole transcript store (the
digest's "SPAWN TYPE x MODEL" table, from each subagent file's `meta.json`); a single-project run or an older miner
does not, and then "these spawns ran on that tier" is a deduction and must be labelled one; and the tier split is an
output
figure, while cached input dominates the bill - do not present a tier saving as a bill saving without
both.

Watch the counter-metric too. Anything that narrows what the agent reads raises the risk of editing
against partial context, so track the failed-edit rate alongside the saving.

**Opt-in model-tier trial protocol.** When the owner opts into testing a cheaper tier on an otherwise
strong-pinned route ([AI_USAGE.md](../../rules/AI_USAGE.md) §3) while leaving unapproved routes untouched,
record four items before changing the project's profile or agent definition: (1) exact affected scope,
(2) baseline cost and quality metrics (unique requests, cached input by model, peak context, compactions,
failed-edit rate, and re-audit / `Partial` / `Broken` rework rate), (3) unchanged verification gates, and
(4) a one-step rollback trigger if quality counter-metrics regress. Judge the trial over an adequate
window (Step 4) without equating raw cache-read share to subscription-allowance share.

---

## Done means

- [ ] The extractor ran and its output path is cited, not paraphrased.
- [ ] The five corrections in step 1 are in force - if you used a different tool, you verified all five.
- [ ] Any "this artifact is never read" claim names the consumption channels it counted and its
      sensitivity across them, and its population is defined by what the artifact is.
- [ ] A baseline exists from before the change, with a date.
- [ ] Every figure presented is labelled as measured-now or as needing a longer window.
- [ ] Each finding ends as a gate, a one-line rule with a pointer, or a recorded decision not to act.

## Guardrails

- Never fit the measurement to the expected answer. If a band comes out wider than the one you were
  reproducing, report the definition difference - do not tune it until it matches.
- Never argue context hygiene on quality grounds unless you measured quality degrading with context
  size. Attaching a real fix to a false rationale is how the fix gets reverted later.
- Do not spend the measurement on prose. Output is a minor term in the bill and chat language is the
  owner's preference, not a cost lever.
- The transcript corpus gets pruned. A re-run over "the same window" can legitimately return fewer
  sessions; check the session counts before calling a shortfall an extractor defect.
