# Implementation, question blocks, and commit mechanics

Reference for the [spec-to-audit](../SKILL.md) skill (Stage 3 and Stage 7). Load when writing a `BlockQuestions` question block, placing or removing debug probes, applying hygiene/closing gates, or handling PowerShell exit codes and commit edge cases.

## Question block format (`BlockQuestions`)

Whichever pass enters `BlockQuestions` writes the fixed question block into the ticket's spec file at the moment of the transition (`TASK-FLOW` rule 7, S0026), so `/spec-quiz` asks from the block instead of re-researching the ticket:

```markdown
### Questions (v1, <yyyy-MM-dd>)

- Q: <question>?
  - <option 1> - <one-line consequence> (recommended)
  - <option 2> - <one-line consequence>
- DO: <owner action on device, desk, or console>
```

Rules for the block:
- Heading uses the date written: `### Questions (v1, <yyyy-MM-dd>)`.
- One `- Q: <question>?` line per genuine owner decision, followed by 2 to 4 genuinely defensible option lines indented two spaces (`  - <option> - <one-line consequence>`), the strongest option suffixed ` (recommended)`. Never invent weak or filler options just to reach 2 choices: if one researched reversible option clearly dominates (and no `AI_USAGE.md` §1 hard stop applies), delete the `Q:` and take it silently under `### Assumed` instead.
- One `- DO: <action>` line per pre-implementation owner action, with no option lines; also list `- **DO:** <action>` under `### 3.3 Owner inputs (Approval gate)` and `DO: <action>` in `statusNote`.
- The block-note gate refuses a `BlockQuestions` `statusNote` carrying neither a literal `Q: ..?` nor `DO: <action>`.
- Append a newer block rather than replacing an older one, and leave unrecognised lines inside an existing block untouched.
- Never ask about a slow test or full build: record it as a `RELEASE` item (Stage 4).

## In-flight implementation details

- **Park, do not fix** (except a trivial defect within the [fix-on-the-spot limits](../SKILL.md#stage-3---implement), listed under `### Fixed on the way`): dedupe an out-of-scope finding by symptom (see [ticket-lifecycle-traps.md](ticket-lifecycle-traps.md#dedup-by-symptom)), capture a fresh `Draft` ticket with symptom and evidence, report `parked: <id>`, and never switch the active ticket. A read-only context returns park candidates to its caller. For another registered project, file via `spec-draft.ps1 -Project <key>` and report `<key>:<id>`; if it blocks this ticket, add `Blocker: <key>:<id>` and move to `BlockByOtherTask`.
- **Scratch path (`temp/<ticket>/`):** never write scratch files to the repo root. On Windows, a short repo-local path (`temp/<ticket>/` or `temp/scratch/`) is a correctness requirement because `MAX_PATH` silently breaks path-sensitive child processes.
- **Advisory locks:** serialize expensive shared operations through the project's advisory build or code lock, judging staleness by process liveness rather than a guessed timeout. A code lock is held by (session, `-Reason`): give `enter-code-lock` a reason of your own (ticket id and what you edit) and pass the same `-Reason` to `exit-code-lock` - subagents of one session share the session id.
- **Status-bound debug probes:** a probe log line carrying the ticket id exists in code **if and only if** the ticket sits in the needs-manual-test status (`BlockNeedUserTest`). Insert probes at the changed-flow entry as the last code edits before the final build so one build validates code and probes together. Delete them the moment the ticket leaves that status (including cancel/archive). Permanent logs never carry a ticket id.
- **Per-phase review findings:** fix P0 (crash, data loss) and P1 (race, main-thread I/O, unbounded cache, unreleased resource) immediately with evidence at the matching ladder rung (severity table in [audit-verdict.md](audit-verdict.md#severity-taxonomy-for-phase-boundary-findings)). Any in-scope real bug surfaced by a phase audit, `/code-review`, or a review agent is fixed in the pass and reported, never put to the owner as a question ([AI_USAGE.md](../../../rules/AI_USAGE.md) §1). Catching a defect at the next phase boundary costs one phase of rework instead of every intervening phase.

## Hygiene gates and dead weight (Stage 7)

Run hygiene gates diff-scoped before commit:
- No trivial comments restating the adjacent line.
- No broad or empty `catch` without recovery, safe default, or correctly-levelled log.
- No hardcoded colour literals where a theme attribute exists.
- No lifecycle-unsafe async collection or global/ambient coroutine/task scopes.
- No logging bypassing the project's single logging abstraction.
- No shipped runtime stubs and no typographic long dashes in code.
- **Dead-weight rule:** delete orphaned code, resources, string keys, and keep-rules in the same change that makes them dead, verified on the release variant.

Mechanics that keep hygiene cheap:
- **Ratchet baselines:** fail on net-new violations only; regenerate baselines through the gate rather than editing by hand.
- **Batch fast gates** into one process; **diff-scope on a dirty tree** so a clean change closes amid other tickets' WIP, reserving strict full-project sweeps for release and CI.
- **One closure facade**, not N manual rituals.
- **PowerShell reachable-exit-code contract:** under `$ErrorActionPreference = 'Stop'`, a bare `Write-Error` throws so a following `exit N` never runs. Use `Write-Error $msg -ErrorAction Continue` before `exit N`, and document exit codes in the script header.

## Closing gate design mechanics

Measured on the reference corpus, 134 of 1,506 closed specs carried a still-open research item (372 items, 8.9% of closures). When implementing or auditing a repository's closing gate, four mechanics determine whether it actually works:
1. Gate the **transition**, not the resting state, and only on an actual status change.
2. Do **not** gate the archive transition (`Archived` closes a ticket that already passed).
3. Treat an unfilled template placeholder as **unanswered**.
4. Locate sections by **heading text, never section number** (numbers shift when templates gain sections, silently reading the wrong section while staying green).
5. Wire the gate into **every mutator that can close** and verify which path is actually used.

## Git commit boundary

- Commit or push only when asked or when an explicit commit flow calls for it, and only on the checked-out branch - never create a branch for a commit unless the owner asks.
- Never use `--no-verify`, force-push, or bypassed signing.
- Write an English imperative subject naming the **user-visible change** (not the mechanism), include the ticket id where one exists, and include the agent co-author trailer.
- On a multi-writer tree, attribute any failing check to your diff before fixing it; the working tree, not git history, is the authority for current state.

## Loop and discipline details

- Ambiguity check: resolve reversible `<TODO>`/`???` and routine engineering choices silently via researched `### Assumed`; never emit filler options or park a clearly optimal recommendation. Park only hard-stop owner forks or genuine non-obvious trade-offs (`Q: ..?`), or pre-implementation `DO:` actions, in `BlockQuestions` with a `### Questions (v1, <yyyy-MM-dd>)` block. Never ask about a slow run (record as `RELEASE` in Stage 4).
**Passes and progress:** a pass may finish one or two phases and end with the ticket `In Progress`. A counted step (ticked `[x]`) is real progress (`TASK-FLOW` 0.71), and the next pass continues from the marks. A blocker is not such a checkpoint - it still takes its `Block*` status.
- **FileDO / own-program friction:** detect unexpected FileDO exit codes, malformed JSON or process-vs-JSON `exitCode` mismatches, quoting/path traps, or missing flags; log exact command and output to `~/.claude/memory/own-programs-gaps.md`, ticket it on first sight after looking for an open one (`spec-draft.ps1 -Project <key>` as `Draft` for both defects and missing capabilities), and finish the step natively ([OWN_PROGRAMS_FIRST.md](../../../rules/OWN_PROGRAMS_FIRST.md) §4).
- **Honest yield & self-escalation (`TASK-FLOW` 0.73):** when real scope exceeds the active route ceiling, two repair attempts fail to reach a clean check, do not thrash or bluff (a missing build, stage or device is never a reason: it is `RELEASE` or `Device check`); follow [Honest yield and self-escalation](unattended-pass.md#honest-yield-and-self-escalation) under Unattended pass.
