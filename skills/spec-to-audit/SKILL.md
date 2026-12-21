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

**Load [references/spec-and-blockers.md](references/spec-and-blockers.md)** when writing titles, parking in `Block*`, filing cross-repo blockers, handling `Blocker:`/`Carrier:` or `## Blocked tickets`, amending contracts in `canon-home`, or splitting a mega-ticket.

**Gate - all five:**
- **Contract boundary:** state whether the change touches a shared format, wire shape, constant, or cross-product behaviour (`docs/contracts/` or any serializer/importer/exporter). If yes, the catalog amendment exists or is phase 1 of the plan via [contract-sync](../contract-sync/SKILL.md) before any boundary code ([CONTRACTS.md](../../rules/CONTRACTS.md) §4).
- **Required research:** every required item is closed; an open required item stops the pipeline.
- **Reversible decisions resolved silently (S0153, owner order 2026-12-20):** in every pass (attended or unattended), research repo/canon/contracts/official docs; when one option is clearly optimal, take it silently, record it under `### Assumed (unattended|attended, <date>)` with the alternative and "owner may overrule", and continue. Never park routine engineering choices (`minSdk`, variant/flavor shape, defaults, existing config) as "scope" or pad menus with filler alternatives. Reserve `BlockQuestions` for one-way/outward steps, unapproved contract changes, product scope, money, secrets/owner-only facts, genuine trade-offs with no dominant option (`Q: ..?`), and pre-implementation owner device/desk/console actions (`DO: <action>`).
- **Authoritative record and title:** mutate status and title only through the catalog tool (`update.ps1 -Id <id> -Title "<3-8 English words, <=80 chars>"`), never by hand-editing `**Status:**` or renaming files. Archiving takes a reason (`duplicate of <id>`, `not needed: <why>`, `done in <id>`).
- **Complexity line:** rewrite `**Complexity:**` at the spec pass starting with a two- or three-digit grade ([DEVELOPMENT.md](../../rules/DEVELOPMENT.md) §8; never `primitive`/`complex`/`low`/`high`; primitive rung skips reassessment unless writing a line).

**Batch split:** a batch ticket over about 25-30 items of the same kind (screenshots, UI cases, bulk migrations), or across more than one device profile, is split at the spec pass into focused `Draft` tickets of that size before any item is executed - one pass that runs the whole batch hits the pass ceiling and repeats it. Choose [split boundaries that preserve the fast gate](references/spec-and-blockers.md#split-boundaries-that-preserve-the-fast-gate): land coupled inputs and required outputs in one ticket, after any asset-producing prerequisites.

**Grade split:** a ticket the spec pass grades `50` or above is not worked whole. Split it into focused `Draft` children graded `35` or below, each captured with its grade (`-Complexity`; an ungraded child reads as `50`) and ordered by `Blocker:`, along the [same split boundaries](references/spec-and-blockers.md#split-boundaries-that-preserve-the-fast-gate), and park the parent on them as [steps 4-5 of the mega-ticket split](references/spec-and-blockers.md#mega-ticket-split-after-ceiling-hit) say. A part that cannot be made that small keeps its honest grade - never write a lower one to pass the limit.

**Status vocabulary:** `Draft -> Approved -> Tactical -> In Progress -> Implemented -> Verified`, plus `Partial`, `Broken`, `Archived`, and `Block*` (`BlockNeedUserTest`, `BlockByOtherTask`, `BlockQuestions`, `BlockExternal`). Every `Block*` transition carries a one-line reason note; `BlockQuestions` exits only via [Quiz mode](#quiz-mode---draining-the-owners-questions). `BlockExternal` is strictly for outside parties - never for this repo, another portfolio repo (file via `spec-draft.ps1 -Project <key>` + `Blocker: <key>:<id>` -> `BlockByOtherTask`), or an owner action (`DO:` -> `BlockQuestions`). Read `## Blocked tickets` (`TASK-FLOW` rule 69) on intake, never edit `- Blocks:` lines by hand, and report freed dependents.

## Stage 2 - Plan: the tactical how

Three passes, then self-review:
1. **Coverage inventory:** map every goal, constraint, research finding, decision, and acceptance criterion to a phase or `out-of-scope: <reason>`.
2. **Produces/consumes topology:** list produced and consumed artifacts per phase; zero forward references.
3. **Real-work filter:** every step edits source, resources, or config (sole exception: final docs phase).

**Steps a weaker model can take:** write each step mechanically - it names the file and the action and leaves nothing to decide. Wherever a command can prove the step, give its block one line `**Check:**` with that PowerShell command in backticks, run from the repository root and done within 5 s. It must exit non-zero while the step is not done: `Test-Path` or `Select-String` alone exits `0` on a miss. A plan written this way is a reason to lower the ticket's grade, so a cheaper model takes the implementation.

**Gate:** self-review confirms every inventory line maps to a step and every consumed symbol exists or is produced earlier; every step ends in a **static** check (file/symbol/value/exit 0); every pre-implementation blocker is ticked; `**Complexity:**` is rechecked against the plan; independent parallel phases are listed on `**Parallel:** <phases>` below `**Complexity:**` (`TASK-FLOW` 0.33).

## Stage 3 - Implement

**Load [references/implement-and-commit.md](references/implement-and-commit.md)** when writing a `### Questions (v1, <yyyy-MM-dd>)` block, placing debug probes, or handling scratch/lock/commit mechanics.

**Per-step loop:**
1. Re-read the step and verify its dependency step is done.
2. Confirm every referenced symbol exists at the stated path; never invent a path.
3. Ambiguity check: resolve reversible `<TODO>`/`???` and routine engineering choices silently via researched `### Assumed`; never emit filler options or park a clearly optimal recommendation. Park only hard-stop owner forks or genuine non-obvious trade-offs (`Q: ..?`), or pre-implementation `DO:` actions, in `BlockQuestions` with a `### Questions (v1, <yyyy-MM-dd>)` block. Never ask about a slow run (record as `RELEASE` in Stage 4).
4. Pre-edit guards: respect read-only zones, back up oversized files into `temp/<ticket>/`, stay under the file-size ceiling, guard paired files.
5. Mark step in-progress, edit strictly to scope (no drive-by refactors), and run step verifications (PASS -> done; any FAIL -> leave in-progress and hard stop). Mark through `spec_catalog/plan-tick.ps1`, never by hand: `-State Done` runs the step's `**Check:**` and refuses the tick when it fails.

**Passes and progress:** a pass may finish one or two phases and end with the ticket `In Progress`. A counted step (ticked `[x]`) is real progress (`TASK-FLOW` 0.71), and the next pass continues from the marks. A blocker is not such a checkpoint - it still takes its `Block*` status.

**In-flight disciplines:**
- **Park, do not fix:** dedupe out-of-scope findings by symptom, capture a fresh `Draft` (`spec-draft.ps1 [-Project <key>]`), report `parked: <id>`, and never switch tickets.
- **Scratch & locks:** scratch goes to `temp/<ticket>/` (never repo root); serialize expensive shared operations via the repo's advisory lock.
- **Probes:** ticket-id debug probes exist in code iff the ticket sits in `BlockNeedUserTest`, added last before build and deleted on any exit.
- **Mandatory per-phase gate:** audit each finished phase before starting the next; fix P0/P1 and in-scope real bugs now with evidence, never ask the owner ([AI_USAGE.md](../../rules/AI_USAGE.md) §1).
- **FileDO / own-program friction:** detect unexpected FileDO exit codes, malformed JSON or process-vs-JSON `exitCode` mismatches, quoting/path traps, or missing flags; log exact command and output to `~/.claude/memory/own-programs-gaps.md`, ticket it on first sight after looking for an open one (`spec-draft.ps1 -Project <key>` as `Draft` for both defects and missing capabilities), and finish the step natively ([OWN_PROGRAMS_FIRST.md](../../rules/OWN_PROGRAMS_FIRST.md) §4).
- **Honest yield & self-escalation (`TASK-FLOW` 0.73):** when real scope exceeds the active route ceiling, two repair attempts fail to reach a clean check, or a core criterion cannot be verified at the current tier, do not thrash or bluff; follow [Honest yield and self-escalation](#honest-yield-and-self-escalation) under Unattended pass.

## Stage 4 - Evidence

**Load [references/evidence-and-gates.md](references/evidence-and-gates.md)** for rung-by-change examples, the S0039 study note, and verification trap details.

**Ladder:** `grep < run-script < compile < targeted test < full build < run-and-observe`. Pick the cheapest rung that proves the risk.

- **Between releases, nothing above 5 seconds runs** ([TESTING_AND_QA.md](../../rules/TESTING_AND_QA.md) §2): no full build, full suite, or unmeasured/>5 s check unless the owner names it or this is the release. Record skipped slower rungs as `RELEASE` items naming the exact release command, report what ran with exit codes, and set `Implemented` with `**Release gate:** <command>` if only deferred release checks remain. The 5-second limit defers only rungs above 5 s - never cite it to skip fast static checks (`<= 5 s`), direct script/gate runs, or the configured `commands.compileCheck`.
- **S0040 unattended compile-check exception:** a pass editing compiled source runs `.sza-profile.json` `commands.compileCheck` once in the foreground before `Implemented` / `BlockNeedUserTest` (if absent/empty, note `no compile command`; if it passed without tests, note `compiled, not tested`). Authorizes no other >5 s run.
- **Avoid the three traps:** no hedge words ("should", "probably", "seems"); read the real operation's verdict line rather than a wrapper exit code; track known-red explicitly.

**Gate:** every claim cites a command, exit code, and `expected: X | actual: Y`.

## Stage 5 - Self-audit

**Load [references/audit-verdict.md](references/audit-verdict.md)** for the adversarial audit procedure, seven outcomes, scoring table, grep rules, `## Last Audit` template, 40 KB `evidence/log.md` layout, and the 18-item self-audit checklist (plus [references/evidence-and-gates.md](references/evidence-and-gates.md#stage-5-hand-over-details) for relocation and note wording).

The self-audit is a separate **adversarial** static pass against the spec's contract: try to falsify your own verdict ("how could this change still be broken?") before entering `Implemented`, `BlockNeedUserTest`, or `Verified`. Map every acceptance criterion to a concrete change (`file:line`) and check or reason (`### Criteria coverage`), and record 1-2 concrete risks or untested edge cases grounded in the diff (`### Risks / untested edge cases`; trivial `primitive` / grade `< 25` fixes with no behavioural boundary touched may use a one-line criteria summary and omit the risks list). Never use the 5-second between-release rule to skip fast static checks or the configured `commands.compileCheck`, and treat evidence cited from other tickets as invalid unless re-verified or explicitly tied to a fresh check executed for this ticket. When an umbrella verdict names the release
gate, first complete the [umbrella gate-blocker sweep](references/audit-verdict.md#umbrella-audit---collect-all-release-gate-blockers-in-one-pass),
including the fast gate and the entire open-ticket search. If there are outstanding carriers, park once on all of them. Keep the spec short: owner text once in section 0, logs and prior audits in `<id>_<slug>/evidence/log.md` linked by `Evidence:`, `## Last Audit` at ~40 lines max (status tool refuses >40 KB specs without `Evidence:`, `TASK-FLOW` 0.53).

**Refusal gates:**
- **`Implemented`, `BlockNeedUserTest`, and `Verified` require a qualifying `## Last Audit` block (`TASK-FLOW` 0.48 / 0.72):** `Implemented` and `BlockNeedUserTest` require at least one qualifying executed-check line (`exit 0`) under `### Checks run` and no `PASS 0` tally unless the block carries a concrete, non-placeholder `No fast check applies: <reason>` line (5-second excuses are rejected when `commands.compileCheck` is configured). `Verified` admits no `No fast check applies:` exemption, requires zero open `RELEASE` items (otherwise set `Implemented (unrun checks: <n>)`), and ignores bare path-existence probes and borrowed-ticket citations on all three statuses.
- **High-grade `Draft` leap refusal (`TASK-FLOW` 0.72):** direct `Draft -> Implemented` or `Draft -> Verified` on a ticket graded `>= 40` (missing or unrecognised complexity reads as `50`) requires a recorded plan folder or inline plan / file-level verification contract outside `## Last Audit`.
- **No open `MANUAL` item under `Verified`:** wait in `BlockNeedUserTest` (with `**Device check:**` naming the owner-only step) or `Partial` until human closure and re-audit.
- **Entry precondition:** headline user-visible behaviour must work end to end before `Implemented` / `BlockNeedUserTest`.
- **No ownerless lockstep step:** an unexecuted step that must happen together with a push is a ticket or a `DO:` line, never a deploy note in a closing ticket ([DEVELOPMENT.md](../../rules/DEVELOPMENT.md)).
- **Relocation (`TASK-FLOW` rule 70):** closing moves relocate the spec into `PLAN/DONE` or `PLAN/archive`; finish all spec edits before calling `update.ps1`, then resolve paths from the ledger row.
- **Probe-invariant sweep:** grep and delete every ticket-id probe line idempotently whenever leaving `BlockNeedUserTest` (including cancel/archive).
- **No gaming on yields (`TASK-FLOW` 0.73):** never lower `**Complexity:**` or push incomplete/unverified work into `Implemented`, `BlockNeedUserTest`, or `Verified` via empty `RELEASE`/`MANUAL` counts; use the [honest-yield procedure](#honest-yield-and-self-escalation) instead.
- **Cross-model audit mode (`TASK-FLOW` 0.74):** when `SZA_PQ_CROSS_AUDIT=1` is set, follow the read-only rules under [Cross-model audit pass](#cross-model-audit-pass-read-only) and record the stamp or defect block defined in [audit-verdict.md](references/audit-verdict.md).

## Stage 6 - Documentation

- **Documentation-context loop:** consult the repo's document registry at task start, scope change, phase boundaries, and final response; state affected vs unchanged records and re-validate any changed registered doc.
- **Ship-together surfaces:** land all user-facing surfaces and locales atomically via [feature-to-site](../feature-to-site/SKILL.md) as finished facts.
- **Single source of truth:** never hand-edit render targets; regenerate generated indexes/catalogs once per logical change.

## Stage 7 - Commit

**Load [references/implement-and-commit.md](references/implement-and-commit.md#hygiene-gates-and-dead-weight-stage-7)** for hygiene rules, dead-weight deletion, PowerShell exit-code contracts, and closing-gate design mechanics, and **[references/ticket-lifecycle-traps.md](references/ticket-lifecycle-traps.md)** when resuming a ticket, leaving `Block*`, deduping, or working beside sibling sessions.

- Run diff-scoped hygiene gates and delete orphaned code/resources/keys in the same change.
- Attribute failures to your diff before fixing on a multi-writer tree (working tree is truth, not git history).
- **Git boundary:** commit or push only when asked (or in an explicit commit flow), on the checked-out branch, never `--no-verify` or force-push; English imperative subject with ticket id and agent co-author trailer.

---

## Sweep mode - draining the human gate

The owner starts a sweep over the tickets waiting on a manual check, and the pre-release PASS/FAIL sweep; a queue pass never does.
Load [references/sweep-mode.md](references/sweep-mode.md) for its three steps.

## Quiz mode - draining the owner's questions

The owner starts it with `/spec-quiz` (`/sq`); a ticket in `BlockQuestions` leaves the block only this way, and a queue pass never runs it.
Load [references/quiz-mode.md](references/quiz-mode.md) for steps 1-8 - the [spec-quiz](../spec-quiz/SKILL.md) skill carries the mechanics.

## Campaign mode - auditing code that did not change

Everything above judges a change. A tree too large for one pass, before a major release, is audited as a **campaign**.
Load [references/audit-campaign.md](references/audit-campaign.md) for the method and the measured yields.

## Unattended pass - headless queue runs

An unattended pass runs without human interaction in a headless queue session.

- **Managed bookkeeping:** when `SZA_TICKET_SOURCE=robot` and `SZA_PASS_PREAMBLE` + `SZA_PASS_RESULT` are set, read the prepared context once and use its status, spec path, and drift verdict. Skip lease calls, preamble script, ticket-cost mapping, and closure facade (the runner owns lease claim/release and post-move closure). Run the documentation-context loop only if the ticket changes files under `docs/`; still validate changed docs normally. If you changed files, write `{"summary":"One English line describing the change","files":["repo-relative/path"]}` to `SZA_PASS_RESULT` before the final status move.
- **Status tool only:** change status only with `<update.ps1 path> -Id <id> -Status <s>`, never by hand-editing `**Status:**`.
- **Repository scope:** work inside this repository; file cross-repo blockers via `spec-draft.ps1 -Project <key>` (`BlockByOtherTask`). In `canon-home`, owner-approved catalog amendments are performed by this pass under `tools/contracts-writer-lock.ps1` with pre/post snapshots ([spec-and-blockers.md](references/spec-and-blockers.md#canon-home-catalog-amendments-in-unattended-passes)).
- **Foreground only:** start no background agents or commands; finish status writes before ending the turn.
- **Compile gate (S0040):** if this pass edited compiled source, run `commands.compileCheck` from `.sza-profile.json` once in the foreground before setting `Implemented` or `BlockNeedUserTest`. If absent or empty, write `no compile command` in the note and invent no run; fix failures or record them in the ticket; run no other >5 s check.
- **Assume optimal reversible, ask only real owner forks:** when one researched reversible option clearly dominates (including routine `minSdk`, variant, default, or existing-config choices), take it silently under `### Assumed (unattended, <date>)` and continue; never emit filler alternatives or rubber-stamp `Q:` lines. Park only hard-stop owner decisions or genuine trade-offs (`Q: ..?`), or pre-implementation owner actions (`DO: <action>`), in `BlockQuestions` with a `### Questions (v1, <yyyy-MM-dd>)` block; record slow checks as `RELEASE`, never as questions.
- **Autonomous stopping & claim:** take this one ticket as far as it goes ([Stage 3](#stage-3---implement) says when a pass may end with it `In Progress`) and start no other; a lease whose reason starts with `run-spec-queue` is the runner's reservation for you.
- **No `In Progress` / `Partial` on blockers (`TASK-FLOW` 0.59):** on an environment, external, dependency, or owner-action blocker (missing interactive desktop, unresolvable file/process lock, forbidden release/publish step, waiting ticket), never leave the ticket in `In Progress` or `Partial`. Move it to the matching `Block*` status with its required reason note and literal token (`BlockNeedUserTest` only after full implementation + self-audit with `**Device check:**`; `BlockByOtherTask` with `Blocker: <id>` or `Blocker: <repoKey>:<id>`; `BlockExternal` strictly outside the portfolio; `BlockQuestions` with `Q: ..?` or `DO: <action>` plus `### Questions (v1, <yyyy-MM-dd>)`).
- **Verify every status write before reporting (`TASK-FLOW` 0.59):** never emit `Blocked (<Block*>)` or claim a status transition unless the status tool actually ran in the same turn, exited `0`, and the post-write ledger status matches. On non-zero exit, satisfy the refused gate and re-run until exit `0`, or honestly report the refusal and unchanged status.
- **Mega-ticket split after `ceiling-hit`:** if an `In Progress` or `Partial` ticket stopped at `passCeiling` (`ceiling-hit`) without reaching `Implemented` or a `Block*` status, the resuming pass must **not** retry the full monolith. Split remaining unfinished slices into focused `Draft` tickets via `spec-draft`, preserve the shared fast gate at the split boundary, record the child ids with `Blocker:` tokens in the parent spec, and move the parent to `BlockByOtherTask` with every child id in the `-StatusNote` (`Blocker: <id1>, <id2>`; a list in a free spec section blocks nothing) ([spec-and-blockers.md](references/spec-and-blockers.md#mega-ticket-split-after-ceiling-hit)).
- **Context handoff:** ask for a relaunch only when your readable context is `>= 150000` tokens, by writing `<tempDir>/<id>/context-handoff.json` (`id`, `tokens`, `boundary`); the runner relaunches up to `handoffCap` (default `2`) under cumulative `passCeiling` ([spec-and-blockers.md](references/spec-and-blockers.md#context-handoff-threshold-mechanics)). Never hand off at a mere phase boundary or without a real token reading.

### Honest yield and self-escalation

When an unattended pass hits any of three concrete triggers - (1) real scope exceeds the active route grade ceiling named at launch (`SZA_PQ_ROUTE_MAX` / lane line), (2) two repair attempts fail to reach a clean check, or (3) a core acceptance criterion cannot be verified at the current tier - yield honestly instead of thrashing or bluffing (`TASK-FLOW` 0.73, section 49 item B):

1. **Raise `**Complexity:**` honestly** on the `0-100` scale by **at least `+20`** (`newGrade >= min(100, currentGrade + 20)`) and, when yielding for lane overflow below `100`, above the active route ceiling (`newGrade > routeMax`, capped at `100`). Jump straight to an honest higher estimate (such as `55` or `70`) when warranted rather than stepping by `+20` alone. If `**Complexity:**` is `pinned` by the owner, leave the pinned grade untouched and record the recommended higher grade in `## Last Audit`.
2. **Set `Partial` or `Broken`** via the status tool: `Partial` when clean, verifiable partial work remains on disk; `Broken` when checks are red or core behavior is incomplete.
3. **Record the exact trigger and reason** in `## Last Audit` using `**Self-yield:**` or `**Escalation:**` (see [audit-verdict.md](references/audit-verdict.md#the-output-block)), and **stop cleanly (exit `0`)**.

- **Prohibited gaming:** never lower `**Complexity:**` on a yield or to hide inability to finish work, and never push incomplete or unverified work into `Implemented`, `BlockNeedUserTest`, or `Verified` via empty `RELEASE` / `MANUAL` counts.
- **Neutral `self-yield` classification:** verified honest yields (exit `0`, `statusAfter` in `Partial`/`Broken`, unpinned numeric grade raised by at least `+20` or to `100`, non-empty `## Last Audit`) are recorded as neutral `self-yield` handoffs (`selfYield` in `pass.end`, `by: 'selfYield'` in `ticket.complexity`) - never penalized as idle holds, thrash/quarantine, rater double-escalation, or `okShare` failure denominators - and immediately re-route to a stronger tier.

### Cross-model audit pass (read-only)

When the dispatcher launches an independent review pass with `SZA_PQ_CROSS_AUDIT=1` (with `SZA_PQ_IMPL_AGENT`, `SZA_PQ_IMPL_MODEL`, `SZA_PQ_CROSS_AUDIT_TRIGGER`, and `SZA_PQ_CROSS_AUDIT_BOUNCE`; `TASK-FLOW` 0.74 section 50), the pass is a pure verdict on existing code:

- **Read-only rule:** inspect the spec, changed files, and `## Last Audit` adversarially, but edit **only** the spec file (`## Last Audit` and an optional `**Complexity:**` raise) and call `update.ps1`. Never modify source, test, or config files; any dirty-tree violation outside the spec fails the pass as `readOnlyViolation`.
- **Clean sign-off:** add the `**Cross-audit:** PASS` stamp (full syntax in [audit-verdict.md](references/audit-verdict.md#the-output-block)) inside `## Last Audit`. Advance `Implemented -> Verified` via `update.ps1` only when zero open `RELEASE` items and qualifying executed checks exist; otherwise leave the current closing status stamped.
- **Defect bounce-back:** bounce only for contract, functional defect, or missing-proof findings (never style nitpicks). Record findings under `### Cross-model audit (<agent>/<model>, <yy-MM-dd>)` inside `## Last Audit` and run `update.ps1 -Id <id> -Status Partial|Broken -StatusNote "Cross-audit defect: <reason>"`.
- **Bounce cap & neutral outcomes:** bounces are capped at `maxBounces` (default `2`), after which further qualifying closes are marked `capped` instead of re-queueing. Verified pass and bounce outcomes record as neutral `cross-audit-pass` / `cross-audit-bounce` (no idle hold, no thrash/quarantine, no escalation, no `ticket.dropped`).

## Composition with the repo's own skills

Call, do not reimplement: delegate build/test/deploy mechanics to the repo's own skill or script without re-specifying flags, respect its local "Done means", never invoke a release flow from here, and treat any committing build script as opt-in only.

## Communication

Chat in Russian; write all artifacts, code, comments, logs, commits, and script output in English. Be dry, concise, and autonomous: run searches and CLI chores without asking, flag blockers up front, skip trailing "what I did" recaps, and name each researched assumption in one line of the final report.
