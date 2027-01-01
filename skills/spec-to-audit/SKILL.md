---
name: spec-to-audit
description: 'Run the SZA lifecycle: spec, plan, implement, verify, audit, docs (questions route to spec-quiz). Triggers: «сделай по спецификации», «разблокируй задачи».'
---

# Spec to audit - the lifecycle and its gates

**Every boundary is a gate that refuses.** Never leave a stage until its gate is true, and never satisfy a gate by opinion. This skill lives on the **build** side of the billable wall: it never tags `v*`, submits manifests, uploads to stores, or publishes sites (stop and point to [release](../release/SKILL.md)).

Canon: [DEVELOPMENT.md](../../rules/DEVELOPMENT.md), [TESTING_AND_QA.md](../../rules/TESTING_AND_QA.md), [AI_USAGE.md](../../rules/AI_USAGE.md), [AUTHOR.md](../../rules/AUTHOR.md), [CONTRACTS.md](../../rules/CONTRACTS.md), [INVARIANTS.md](../../rules/INVARIANTS.md).

**Flagship rule:** *no completion claim without fresh evidence.* Run the proving command, read its exit code **and** output, and cite both. A prior run, assumption, or subagent's "it passed" is not evidence.

---

## Run-time slots - discovered, never invented

Discover six per-repo slots at run time: (1) build command, (2) test command, (3) cheap rungs (compile-only, static gates), (4) known-broken non-gates, (5) closure facade and hygiene gates, (6) ticket system and id scheme.

Discovery order (fail-soft):
1. `CLAUDE.md`, else `AGENTS.md` (where both exist, **stricter wins**).
2. `rules/contrib/<project>.md` in this plugin (overlay facts and recorded divergences).
3. `.claude/skills/` and `.claude/commands/` - **prefer an existing project skill over any built-in pattern.**
4. Root build scripts - read the script header, never infer flags.
5. Still unknown? Ask once and write the answer into the repo's rules file.

Load the known-broken list before running anything so you never chase or "fix" a deliberate diagnostic red. **Hard rule:** never invent an undiscovered command - drop one evidence rung and say so.

## Ticket questions

Search, dependency chain and "what now" are asked of the ticket program, not read from ledgers and ticket files: `pqtickets search <words>`, `chain <key>:<id>`, `now <key>:<id>` (one record: `get`). Status and capture commands are unchanged; the program answers them itself. No program or no answer: the same commands and files as before.

---

## Stage 0 - Triage: pick the rung

Pick the cheapest matching rung before writing a spec:

| Rung | When | Ceremony |
| --- | --- | --- |
| Quick edit | one string, constant, or label | no spec, no build gate |
| Fix | a narrow, understood bug | no spec |
| **Primitive spec** | see test below | Problem / Approach / Done criteria - implemented in place |
| **Complex** | any criterion below fails | full spec -> plan -> implement -> audit pipeline |

Primitive test - **all** true: at most 3 existing files change, no new files, no new public types, no schema or migration, no new DI wiring, no new screen or route, mechanically deterministic with no deferred decisions, under ~100 lines of delta. Any one false -> complex.

**Gate:** state the chosen rung and the criterion that forced it upward. Never downgrade to avoid ceremony.

## Stage 1 - Spec: the strategic what and why

Problem, goals, constraints, open questions - **no** class names, file paths, or signatures.

**Load [references/spec-and-blockers.md](references/spec-and-blockers.md)** when writing titles, choosing a status or parking in `Block*`, filing cross-repo blockers, handling `Blocker:`/`Carrier:` or `## Blocked tickets`, amending contracts in `canon-home`, or splitting a ticket.

**Gate - all five:**
- **Contract boundary:** state whether the change touches a shared format, wire shape, constant, or cross-product behaviour (`docs/contracts/` or any serializer/importer/exporter). If yes, the catalog amendment exists or is phase 1 of the plan via [contract-sync](../contract-sync/SKILL.md) before any boundary code ([CONTRACTS.md](../../rules/CONTRACTS.md) §4).
- **Required research:** every required item is closed; an open required item stops the pipeline.
- **Silent assumption (S0153):** one researched reversible option that clearly dominates is taken without asking, under `### Assumed`; `BlockQuestions` is only for real owner forks (`Q: ..?`) and owner-only actions (`DO:`).
- **Title and status:** only through the catalog tool (`update.ps1 -Id <id> -Title "<3-8 English words, <=80 chars>"`), never by hand-editing or renaming; archiving takes a reason.
- **Complexity line:** rewrite `**Complexity:**` at the spec pass, starting with a two- or three-digit grade ([DEVELOPMENT.md](../../rules/DEVELOPMENT.md) §8).

**Split:** a ticket graded `50` or above, or a batch over about 25-30 items of one kind or across more than one device profile, is not worked whole: split it into focused `Draft` children graded `35` or below ([size splits](references/spec-and-blockers.md#spec-gate-details)).

**Status vocabulary:** `Draft -> Approved -> Tactical -> In Progress -> Implemented -> Verified`, plus `Partial`, `Broken`, `Archived`, and `Block*` (`BlockNeedUserTest`, `BlockByOtherTask`, `BlockQuestions`, `BlockExternal`). Every `Block*` transition carries a one-line reason note.

## Stage 2 - Plan: the tactical how

Three passes, then self-review:
1. **Coverage inventory:** map every goal, constraint, research finding, decision, and acceptance criterion to a phase or `out-of-scope: <reason>`.
2. **Produces/consumes topology:** list produced and consumed artifacts per phase; zero forward references.
3. **Real-work filter:** every step edits source, resources, or config (sole exception: final docs phase).

**Steps a weaker model can take:** write each step mechanically - it names the file and the action and leaves nothing to decide. Wherever a command can prove the step, give its block one line `**Check:**` with that PowerShell command in backticks, run from the repository root and done within 5 s. It must exit non-zero while the step is not done: `Test-Path` or `Select-String` alone exits `0` on a miss. A plan written this way is a reason to lower the ticket's grade, so a cheaper model takes the implementation.

**Plan form `plan-tick.ps1` reads** - write it so before the first tick: in the ticket file, a `## Tactical Plan` heading with `- [ ] **Step 1: <title>**` bullets (ticked with `-Steps 1`); in `PHASE_<NN>__*.md`, `### Step 01.1 - <title>` followed by the line ``**Status:** `[ ]` not done`` (ticked with `-Phase 01 -Steps 1`).

**Gate:** Tactical plans record `**Files touched:**` or `**Domains:**` (top 40 lines); self-review maps every item, verifies consumed symbols exist/are produced earlier, ends steps in static checks (exit 0), ticks pre-implementation blockers, and rechecks `**Complexity:**`.

## Stage 3 - Implement

**Load [references/implement-and-commit.md](references/implement-and-commit.md)** when writing a `### Questions (v1, <yyyy-MM-dd>)` block, placing debug probes, handling scratch/lock/commit mechanics, or hitting own-program friction.

**Per-step loop:**
1. Re-read the step and verify its dependency step is done.
2. Confirm every referenced symbol exists at the stated path; never invent a path.
3. Resolve ambiguity by the silent-assumption rule of Stage 1.
4. Pre-edit guards: respect read-only zones, back up oversized files into `temp/<ticket>/`, stay under the file-size ceiling, guard paired files.
   Before a script edits more than 3 files, copy each target to `temp/<ticket>/` with its relative path. Compile or check the diff immediately afterward. Restore damaged files from your own copies without asking the owner.
5. Mark step in-progress, edit strictly to scope (no drive-by refactors), and run step verifications (PASS -> done; any FAIL -> leave in-progress and hard stop). Mark through `spec_catalog/plan-tick.ps1`, never by hand: `-State Done` runs the step's `**Check:**` and refuses the tick when it fails.

A pass may end `In Progress` after a phase or two: a ticked `[x]` step is real progress (`TASK-FLOW` 0.71). A blocker is not such a checkpoint - it takes its `Block*` status.

**In-flight disciplines:**
- **Fix on the spot:** a trivial defect in a file the pass already edits is fixed when it is about 10 lines or fewer, touches no contract, string set, schema or layout, and a check under 5 s proves it; list it under `### Fixed on the way`.
- **Park the rest:** any other out-of-scope finding, and every one outside the edited files or in one of the owner's own programs, is deduped by symptom and filed as a `Draft` (`spec-draft.ps1 [-Project <key>]`); report `parked: <id>` and never switch tickets.
- **Scratch & locks:** scratch goes to `temp/<ticket>/` (never repo root); serialize expensive shared operations via the repo's advisory lock.
- **Probes:** ticket-id debug probes exist in code iff the ticket sits in `BlockNeedUserTest`.
- **Per-phase gate:** audit each finished phase before the next; fix P0/P1 and in-scope real bugs now with evidence, never ask the owner ([AI_USAGE.md](../../rules/AI_USAGE.md) §1).
- **Honest yield:** never thrash or bluff; see [Honest yield and self-escalation](#honest-yield-and-self-escalation).

## Stage 4 - Evidence

**Load [references/evidence-and-gates.md](references/evidence-and-gates.md)** for rung-by-change examples, the 5-second rule's details, compile-gate wording, and verification traps.

**Ladder:** `grep < run-script < compile < targeted test < full build < run-and-observe`. Pick the cheapest rung that proves the risk.

- **5-second rule ([TESTING_AND_QA.md](../../rules/TESTING_AND_QA.md) §2):** between releases nothing above 5 s runs (record it as a `RELEASE` item), and the limit never excuses skipping a faster check or the compile gate.
- **No hedge words** ("should", "probably", "seems"); read the real operation's verdict line rather than a wrapper exit code; track known-red explicitly.

**Gate:** every claim cites a command, exit code, and `expected: X | actual: Y`.

## Stage 5 - Self-audit

**Load [references/audit-verdict.md](references/audit-verdict.md)** before writing a verdict: the adversarial procedure, refusal gates, outcomes, `## Last Audit` template, evidence log layout, and checklist.

Before `Implemented`, `BlockNeedUserTest`, or `Verified`, run a separate **adversarial** static pass: try to falsify your own verdict, map every acceptance criterion to `file:line` and a check or reason (`### Criteria coverage`), and record 1-2 risks (`### Risks / untested edge cases`).

**The status tool refuses (see [refusal gates](references/audit-verdict.md#refusal-gates)):**
- a closing status without an executed `exit 0` check line in `## Last Audit`;
- `Verified` with an open `RELEASE` or `MANUAL` item;
- `Draft -> Implemented` at grade `>= 40` without a plan or verification contract outside `## Last Audit`.

Finish all spec edits before `update.ps1` (closing moves relocate the spec).

## Stage 6 - Documentation

- **Documentation-context loop:** consult the repo's document registry at task start, scope change, phase boundaries, and final response; state affected vs unchanged records and re-validate any changed registered doc.
- **Release note, not pages:** where the product has releases, write `## Release note` (`Surfaces`, `For the user`, `How it works`, `Limits`, `Now false`, `Picture`; about ten lines, or `None - <reason>`) and **refuse** to write help, site, README, listing or published pictures; in-app strings stay here. With no release boundary, land the surfaces via [feature-to-site](../feature-to-site/SKILL.md).
- **Single source of truth:** never hand-edit render targets; regenerate generated indexes/catalogs once per logical change.

## Stage 7 - Commit

**Load [references/implement-and-commit.md](references/implement-and-commit.md#hygiene-gates-and-dead-weight-stage-7)** for hygiene rules, dead-weight deletion, PowerShell exit-code contracts, and closing-gate design mechanics, and **[references/ticket-lifecycle-traps.md](references/ticket-lifecycle-traps.md)** when resuming a ticket, leaving `Block*`, deduping, or working beside sibling sessions.

- Run diff-scoped hygiene gates and delete orphaned code/resources/keys in the same change.
- Attribute failures to your diff before fixing on a multi-writer tree (working tree is truth, not git history).
- **Git boundary:** commit or push only when asked (or in an explicit commit flow), on the checked-out branch, never `--no-verify` or force-push; English imperative subject with ticket id and agent co-author trailer.

---

## Owner-started modes - never run by a queue pass

- **Sweep** (tickets waiting on a manual check, pre-release PASS/FAIL): load [references/sweep-mode.md](references/sweep-mode.md).
- **Quiz** (`/spec-quiz`, `/sq` - the only exit from `BlockQuestions`): load [references/quiz-mode.md](references/quiz-mode.md).
- **Campaign** (auditing a tree too large for one pass): load [references/audit-campaign.md](references/audit-campaign.md).

## Unattended pass - headless queue runs

A headless queue session without a human. **Load [references/unattended-pass.md](references/unattended-pass.md)** to yield, cross-audit, park on a blocker, split after a ceiling hit, or work in `canon-home`.

- **Managed bookkeeping:** with `SZA_TICKET_SOURCE=robot`, `SZA_PASS_PREAMBLE` and `SZA_PASS_RESULT` set, read prepared context once; skip lease/preamble/cost/closure calls; query doc registry only under `docs/`. Write `{"summary":"One English line","files":["path"]}` to `SZA_PASS_RESULT` before final status move. Emit `[STAGE: <stage>] <why>` on stage shifts; end: 3-5 lines (`Summary`/`Checks`/`Next`). Unset vars take normal path.
- **Status:** change it only with `<update.ps1 path> -Id <id> -Status <s>`; claim a transition only after that run exited `0` this turn and the ledger matches.
- **Scope:** this ticket and repository only; file cross-repo blockers via `spec-draft.ps1 -Project <key>`. A lease whose reason starts with `run-spec-queue` is yours.
- **Foreground only:** no background agents or commands; write status before the turn ends. A check the ticket names that outlives one tool call runs through [long-run.ps1](references/unattended-pass.md#long-runs).
- **Compile gate (S0040):** if compiled source changed, run `.sza-profile.json` `commands.compileCheck` once in the foreground before `Implemented` or `BlockNeedUserTest`; if absent or empty, note `no compile command`. It authorizes no other >5 s run. In `pq`, wrap builds in `with-build-permit.ps1`.
- **Blockers:** never leave a blocked ticket `In Progress` or `Partial`; move it to the matching `Block*` with its literal token (`Blocker: <id>`, `Q: ..?`, `DO: <action>`; `BlockNeedUserTest` needs `**Device check:**`). A busy device, stage or lease is not a blocker, and a missing build, stage or device is `RELEASE` or `**Device check:**`.
- **Ceiling hit:** never retry the full monolith; split the rest into `Draft` children ([steps](references/spec-and-blockers.md#mega-ticket-split-after-ceiling-hit)).
- **Context handoff:** only when your readable context is `>= 150000` tokens, write `<tempDir>/<id>/context-handoff.json` ([mechanics](references/spec-and-blockers.md#context-handoff-threshold-mechanics)); never at a mere phase boundary.

### Honest yield and self-escalation

Scope above the lane ceiling or two failed repairs (never a missing build, stage or device): raise `**Complexity:**` (never lower it), set `Partial`/`Broken`, record why, stop - [rules](references/unattended-pass.md#honest-yield-and-self-escalation).

### Cross-model audit pass (read-only)

Only when `SZA_PQ_CROSS_AUDIT=1`: edit nothing but the spec and follow [the cross-audit rules](references/unattended-pass.md#cross-model-audit-pass-read-only) (`TASK-FLOW` 0.74).

## Composition with the repo's own skills

Call, do not reimplement: delegate build/test/deploy mechanics to the repo's own skill or script without re-specifying flags, respect its local "Done means", never invoke a release flow from here, and treat any committing build script as opt-in only.

## Communication

Chat in Russian; write all artifacts, code, comments, logs, commits, and script output in English. Be dry, concise, and autonomous: run searches and CLI chores without asking, flag blockers up front, skip trailing "what I did" recaps, and name each researched assumption in one line of the final report.
