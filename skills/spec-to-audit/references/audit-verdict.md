# The audit verdict - vocabulary, scoring, and the output block

Reference for the `spec-to-audit` skill, Stage 5. This is the portfolio's verdict language; using it
consistently is what makes "done" mean the same thing in every repo.

## The audit is static and adversarial by construction

It re-derives its verdict from the spec's own contract using greps, diff review, and file checks, trying to
**falsify** its own conclusion ("how could this change still be broken, incomplete, or miss an edge case?")
rather than rubber-stamping it. It does not re-run a slow full build. An umbrella whose verdict depends on the
release gate must also perform the fast-gate and open-ticket sweep below. The evidence budget still applies.

Static does not mean nothing ran. **`Verified` rests on a check this ticket executed** - the evidence from
Stage 4 or the umbrella fast-gate run, recorded in the block with its command and exit code. An audit that
only read files ends at `Implemented`.

Before entering `Implemented`, `BlockNeedUserTest`, or `Verified`:

1. **Map every acceptance criterion to the diff:** extract the verification contract from the spec (goals,
   constraints, research items, acceptance criteria) and the plan (Files Touched, step verifications, done
   criteria). Tie every criterion in `### Criteria coverage` to a concrete changed location (`file:line`) and
   an executed check or explicit reason (`EXEMPT`, `RELEASE`, `MANUAL`). An unmapped criterion is `FAIL`.
2. **Name 1-2 real risks or untested edge cases from the diff:** under `### Risks / untested edge cases`,
   record concrete behaviours, inputs, state transitions, or boundaries touched by the diff that were not
   exercised. Mechanical boilerplate ("edge cases may exist") does not count - name the exact path or boundary.
   *Trivial-fix exemption:* a `primitive`-rung or grade `< 25` ticket that touches no behavioural boundary may
   compress `### Criteria coverage` into one summary bullet and omit `### Risks / untested edge cases`.
3. **Never hide behind the 5-second rule:** the 5-second between-release ceiling (`TESTING_AND_QA` §2) defers
   only slow rungs above 5 s as `RELEASE` items; it **never** excuses skipping fast static checks (`<= 5 s`),
   direct script/gate calls, or the repository's configured `commands.compileCheck`.
4. **Reject borrowed-ticket evidence:** checks, logs, or verdicts cited from another ticket (or a prior run)
   are invalid unless re-verified in this pass or explicitly tied to a fresh check executed for this ticket.

Then run each check and record exactly one outcome.

## Umbrella audit - collect all release-gate blockers in one pass

When the verdict of an umbrella ticket (an aggregate ticket waiting for several work items) names the release
gate as a condition, complete both inventories before deciding its status, even on a re-audit:

1. Discover the project's fast gate using the skill's run-time slots. Run it in the foreground and read each
   step's actual verdict, including known-red steps. If the gate stops at its first failure, run the remaining
   independently exposed fast steps within the Stage 4 budget. List each observed red step with command, exit
   code, expected/actual result and carrier ticket. Record any unrun checks as such. If there is no eligible
   fast gate, record that fact and any deferred `RELEASE` command, then continue with the ticket search. The
   full build and release-tier checks still obey the Stage 4 limit.
2. Search the current project's entire open-ticket ledger, including tickets outside the umbrella's package,
   its current dependencies and the steps the fast run reached. Read ticket bodies and status notes using
   several symptom searches (for example test failures, failed self-test rows, gate/build steps, and the actual
   step, suite or assertion names). The harness `spec_catalog/search.ps1 -Query <term> -Body` can find bodies;
   inspect the ledger's status notes too. Include unresolved red release-tier tests and steps hidden by an
   earlier failure. Confirm each candidate against its latest evidence and the same release gate. Mere keyword
   hits, an unrun test with no known failure, and already resolved defects do not establish a blocker.
3. Reuse an existing open carrier for each confirmed failure. For red steps with no carrier, dedupe by symptom
   (see [ticket-lifecycle-traps.md](ticket-lifecycle-traps.md#dedup-by-symptom)) and file a focused Draft via
   `spec-draft` with the evidence. Deduplicate carrier ids, retain still-open existing blockers and exclude the
   umbrella itself. If a carrier is already released by the blocker-readiness rule but the failure persists,
   find or file a current open defect carrier. Record the full step/symptom-to-carrier inventory in the audit
   or its evidence log, including matches from the ledger that the fast gate did not execute.
4. When the inventory has outstanding carriers, record the audit findings and apply the
   [blocker rules](spec-and-blockers.md#blocking-statuses-and-cross-repository-waits) before the ordinary
   scoring auto-chain. Set `BlockByOtherTask` via one status-tool call, with every id in the same
   `-StatusNote` (`Blocker: <id1>, <id2>, <id3>`). Verify the write and let the blocker back-link mechanism
   release the umbrella when all collected blockers are ready. A red gate with an uncovered failure has not
   completed this inventory. If there are no outstanding carriers, apply the ordinary audit scoring below;
   a deferred check remains `RELEASE`.

## Seven outcomes

| Outcome | Meaning |
| --- | --- |
| **PASS** | The check ran and the contract holds. |
| **WARN** | The contract holds ambiguously - most often a hit-count mismatch. |
| **FAIL** | The contract is broken. |
| **MANUAL** | Only a human at the keyboard, or a real device or target, can close this. |
| **UNCHECKABLE** | No mechanical check exists for this claim at this rung. |
| **EXEMPT** | Explicitly out of scope, with the reason recorded. |
| **RELEASE** | The proving rung is the full build or a test above 5 s; it was not run between releases (TESTING_AND_QA §2). The item names the exact command the release will run. |

## Scoring

| Verdict | Condition |
| --- | --- |
| **Verified** | every check is PASS, EXEMPT or a closed MANUAL, with **zero WARN, zero FAIL and zero RELEASE**, and at least one executed check recorded under `### Checks run` |
| **Implemented** | zero WARN and zero FAIL, but a RELEASE item is open or no check was executed |
| **Partial** | zero FAIL, at least one WARN |
| **Broken** | at least one FAIL |

Auto-chain: `Partial` or `Broken` -> the fix pass -> re-audit. `Verified` -> stop. `Implemented` -> stop, and the
report names the ticket as `Implemented (unrun checks: <the RELEASE count>)`.

## Grep rules

- **A grep miss is FAIL.** Not a warning, not a note.
- **A hit-count mismatch is WARN** - expected 1, found 3 - and **every hit is listed** in the finding.
- **Hits count only on declaration lines.** A match inside a comment or a string literal is not evidence that
  a symbol exists.

## The two refusals that protect "Verified"

1. **An open MANUAL item can never sit beneath a Verified.** The ticket stays at `BlockNeedUserTest` or
   `Partial` until a human closes it and a **re-audit** turns it green. A verdict is never upgraded by
   assertion.
2. **Entry precondition for `Implemented` / `BlockNeedUserTest`**: the headline user-visible behaviour already
   works end to end. Created classes, wired contracts and a passing compile are **milestones, not
   deliverables**. Never invite a human to test while the advertised action still logs, shows a placeholder,
   or no-ops.

These are the two places status gets inflated. Treat them as refusals.

## Never approve a Verified above a Broken phase

If any phase of the plan is `Broken`, the ticket cannot be `Verified`, regardless of how the individual checks
score.

## The output block

Findings go into a compact, **overwritten** `## Last Audit` block at the bottom of the spec - the latest verdict
only, about 40 lines at most, and never a separate audit file per run, which accumulates noise nobody reads. A block
about to be overwritten goes to the [evidence log](#the-spec-stays-short) first, as does whatever does not fit.

```markdown
## Last Audit

**Date:** <YY-MM-DD HH:mm> | **Mode:** <static|re-audit|sweep> | **Outcome:** <Verified|Implemented|Partial|Broken>
**Counts:** PASS <n> | WARN <n> | FAIL <n> | MANUAL <n> | UNCHECKABLE <n> | EXEMPT <n> | RELEASE <n>

### Criteria coverage
- <PASS|WARN|FAIL|MANUAL|UNCHECKABLE|EXEMPT|RELEASE>: <criterion> -> <file:line> | <check or reason>

### Checks run
- `<command>` - exit <code> - expected: <..> | actual: <..>

### Risks / untested edge cases
- <concrete behaviour or boundary touched by the diff that was not exercised>

### Action items
1. <finding> - <file:line> - <what must change>

### Manual / on-target
- [ ] <the check a human must run, and what would count as passing>
```

Keep `## Last Audit` as one compact bullet-list section (no Markdown table) under ~40 lines: omit empty
`### Action items` or `### Manual / on-target` headings, and move overflow logs to `<id>_<slug>/evidence/log.md`.
On trivial fixes (`primitive` rung or grade `< 25`) with no behavioural boundary touched, `### Criteria coverage`
may be one compact line and `### Risks / untested edge cases` is optional.

When exiting via an honest yield (`TASK-FLOW` 0.73), add one optional line directly under `**Counts:**`
(keeping `## Last Audit` within ~40 lines): `**Self-yield:** <trigger> - <reason>` (or
`**Escalation:** <trigger> - <reason>; recommended grade <N> (pinned)` when `**Complexity:**` is pinned).
Omit it on ordinary audits. Verified honest yields classify as neutral `self-yield` handoffs rather than
thrash or idle stalls (see [honest-yield procedure](../SKILL.md#honest-yield-and-self-escalation)); never push
incomplete or unverified work into `Implemented`, `BlockNeedUserTest`, or `Verified` via empty `RELEASE` or
`MANUAL` counts.

For an independent cross-model audit pass (`SZA_PQ_CROSS_AUDIT=1`, `TASK-FLOW` 0.74 section 50), record one of
two forms inside `## Last Audit` (outside fenced code blocks), keeping the whole section within the ~40-line
guideline (move overflow logs to `<id>_<slug>/evidence/log.md`):

- **Clean sign-off stamp** (optional leading `- ` or `* ` bullet accepted; `reviewer` and `author` must differ
  on agent or model, validated by `Test-CrossAuditPassStamp`):
  `**Cross-audit:** PASS | reviewer: <agent>/<model> | author: <implAgent>/<implModel> | date: <yy-MM-dd>`
- **Defect bounce-back block** (contract, functional defect, or missing-proof findings only, never style
  nitpicks; paired with `update.ps1 -Id <id> -Status Partial|Broken -StatusNote "Cross-audit defect: <reason>"`):
  `### Cross-model audit (<agent>/<model>, <yy-MM-dd>)` followed by compact defect bullets naming `file:line`
  and the broken contract or missing proof.

**Never cite a file under `temp/` as evidence** (outside section 0): a closing status refuses it. Put the artifact (at most
64 KB) in `<id>_<slug>/` beside the spec and cite that, or give a reproducing command with its expected result.

**Before the closing move, run all gates once:** `update.ps1 -Id <id> -Status <s> -Check` lists every failure and writes
nothing. Fix them all, then run it without `-Check`.

**Every executed check is one line under `### Checks run`**: the command between backticks, then `exit <code>`. The
status tool refuses `Implemented`, `BlockNeedUserTest`, and `Verified` unless the block holds at least one qualifying
such line with `exit 0` and its `**Counts:**` line does not report `PASS 0` (`TASK-FLOW` 0.48 / 0.72; the patterns are
in `tools/harness/spec_catalog/_audit-evidence.ps1`). For `Implemented` and `BlockNeedUserTest` only, a concrete,
non-placeholder `No fast check applies: <reason>` (or `No check applies: <reason>`) line exempts the executed-check
and `PASS 0` requirement; placeholders, short text under 10 non-space characters, and 5-second or between-release
excuses when `commands.compileCheck` is configured are rejected. `Verified` never accepts that exemption and
additionally requires `RELEASE 0` in `**Counts:**` with no line starting with the word `RELEASE`. Bare path-existence
or directory-listing probes (`Test-Path`, `Get-Item`, `Get-ChildItem`, `ls`, `dir`, `stat`, `test -f`, etc. without a
semantic pipe stage) and borrowed-ticket citations (prose outside backticks attributing execution to another ticket id
outside this ticket's id and `formerIds`) are ignored and do not count as executed checks. Direct `Draft -> Implemented`
or `Draft -> Verified` transitions at complexity grade `>= 40` (missing or unrecognised complexity reads as `50`) are
refused by `check-plan-contract.ps1` unless a non-empty plan folder (`PHASE_*.md` or `INDEX.md`) or an inline plan /
file-level verification contract exists outside `## Last Audit`. Never write the line for a command that did not run in
this ticket, never copy a check line from another ticket without re-running it here, and with nothing executed write no
line at all.

**Write the `**Counts:**` line in exactly that shape** - all seven words and a number after each, on one line, as the
first such line of the block - so that a script can read the tally. The canon's harness reads its `RELEASE` figure at
the entry into `Verified` and acts on no other: a ticket that stays `Implemented` is not offered by the automatic
ranking whatever its counts say (TASK-FLOW rule 18), and the hold that once stamped the code tree after a
release-only audit is withdrawn (rule 67, 0.43). What stops a pass that works a ticket without moving it is the idle
hold of rule 24.

## The spec stays short

A spec is the working document the next pass reads whole. Logs and evidence live beside it.

- **The owner's words stand once, in section 0.** No later section or second block copies them; refer to section 0.
- **Records go to one file**, `<id>_<slug>/evidence/log.md` in the ticket's folder beside the spec (TASK-FLOW rule 19):
  per-pass records, earlier audit blocks, site-audit tables, command output, measurements. It is appended to, one dated
  `## <yyyy-MM-dd> - <pass>` section per pass, and never rewritten.
- **The spec links it once**, relatively, so the link holds when the file and the folder move (rule 70):
  `Evidence: [evidence log](<id>_<slug>/evidence/log.md)`. The first record adds the line; later passes leave it.
- **What stays in the spec** is what a script reads - status lines, literal tokens, question blocks, `**Release gate:**`,
  `**Device check:**`, the `## Last Audit` block with its counts, executed-check lines and RELEASE items - and what the
  next pass needs in order to act.
- **A table another ticket holds is cited, not pasted.**

**The status tool holds the limit (TASK-FLOW 0.53).** A spec above 40 KB (40960 bytes) enters `Implemented`,
`Verified` or `BlockNeedUserTest` only with that line: it starts with `Evidence:` and its relative link names an
existing file under `<id>_<slug>/evidence/`. On a refusal, move the logs there and add the line.

`tools/harness/spec_catalog/list-fat-specs.ps1 -Root <repo>` lists the spec files above 40 KB with their three biggest
sections. It moves nothing: moving a ticket's text is the work of a pass on that ticket.

## The probe-invariant sweep

Part of every audit, not a separate chore. A probe log line carrying the ticket id exists in code **if and only
if** the ticket is in the needs-manual-test status.

If the verdict moves the ticket out of that status, grep the ticket id and delete every probe line. The
operation must be **idempotent** and must also run on the cancel and archive paths - otherwise a cancelled
ticket leaves probes in shipped code. Permanent logs never carry a ticket id.

## Severity taxonomy for phase-boundary findings

| Severity | Shape | Handling |
| --- | --- | --- |
| **P0** | crash, data loss | fix now, with evidence at the matching ladder rung |
| **P1** | race, main-thread I/O, unbounded cache, unreleased resource | fix now, same evidence bar |
| **P2** | hot-path waste | park unless in scope |
| **P3** | style | park |

P0 and P1 are closed with **evidence, not opinion**.

## Audit triggers - when to escalate the rung

Escalate verification when the change touches any of: a new screen, worker or repository; lifecycle;
concurrency, listeners or observers; a database schema or migration; a player, media, caching or network
path; startup; a DI scope; the build or minification configuration.

## Recording a manual check

Two habits worth keeping from the strongest repo in the portfolio:

- **A manual check is recorded with a date and an explicit not-covered list** - what the live run did *not*
  exercise and still needs a human. "Verified live on `<date>`" alone hides the gap.
- **Manual checks accrete into a harness**, they do not stay ad hoc. Where a repo has a UI-driving harness,
  write new manual checks on top of it instead of hand-rolling a scratch script.

Two audit lessons worth generalizing:

- **A guard test must itself be provable-failable.** A walk that inspects nothing passes just as quietly as a
  clean one.
- **A rebuild-type bug needs a repeated rebuild** - the first one can never fail.

## The self-audit checklist

Each question has a mechanical answer.

1. **Contract coverage and diff traceability** - does every goal, constraint, and acceptance criterion map to
   a concrete change (`file:line`) and a fresh check (or explicit `EXEMPT` / `RELEASE` / `MANUAL` reason) under
   `### Criteria coverage`? An unmapped line is `FAIL`, not a rounding error.
2. **Freshness and no borrowed evidence** - was every cited check actually run *in this ticket and pass*?
   Evidence cited from another ticket or prior run is invalid unless re-verified or tied to a current executed
   check. Name the command, its exit code, and `expected: X | actual: Y`.
3. **Rung match and no 5-second excuse** - did I run every applicable fast static check (`<= 5 s`) and the
   configured `commands.compileCheck` (for compiled-source edits) instead of citing the 5-second rule to run
   nothing? Slow rungs above 5 s are recorded as `RELEASE` items naming the exact command.
4. **Green integrity** - did I read the verdict line of the operation that matters, not a wrapper's exit code?
   Was every known-red named so it cannot mask my regression?
5. **Entry precondition** - does the headline behaviour work end to end? If not, the status is In Progress.
6. **No open manual item under a green.**
7. **Probe invariant** - a ticket-id probe exists in code iff the ticket is in the needs-manual-test status.
8. **Scope purity** - every edit inside the declared Files Touched; everything found outside scope was parked
   and reported, or fixed under the [fix-on-the-spot limits](../SKILL.md#stage-3---implement) and listed under
   `### Fixed on the way`; the active ticket never switched.
9. **Hygiene gates** - the diff passes them, and this change deleted what it made dead.
10. **Recurrence** - is this defect type one I have now hit more than once? Propose promoting it to a
    mechanical gate rather than re-catching it by eye.
11. **Doc sync** - registry records stated, ship-together surfaces touched, ledger written, catalogs
    regenerated once.
12. **House style** - prose and UI only: `..`, plain hyphen, `ё`. Code untouched by these rules.
13. **Filesystem safety** - no writes to the repo root; scratch under `temp/<ticket>/`; nothing left behind.
14. **Persona pass** (user-visible changes) - zero jargon, zero mandatory configuration before first success,
    every failure states a human next step. **For a destructive action the pass condition inverts**: the
    confirmation fires and cannot be force-bypassed for dangerous targets, and a `--force`/`-y` flag skips
    only the prompt, never the safety checks.
15. **Coverage and reach** - does anything here reduce supported platforms, countries, age rating, minimum OS,
    or device coverage? **Hard stop.**
16. **Contract boundary** - if the diff changes what another product reads, writes or reproduces, the
    catalog amendment exists with its version bump, and the conformance vectors ran against the catalog's
    copy at that version. Code ahead of its contract is FAIL, whatever the tests say.
17. **Claim audit** - re-read my own final message and delete every "should / probably / seems / looks fixed".
    Each is either replaced with a cited result or the claim is withdrawn.
18. **Adversarial falsification** - did I actively look for how this diff could still fail and record 1-2
    concrete unverified risks or untested edge cases grounded in changed behaviour or boundaries under
    `### Risks / untested edge cases` (unless exempt as a trivial `primitive` / grade `< 25` fix)?

## The self-audit contract

The self-audit is a separate **adversarial** static pass against the spec's contract: try to falsify your own verdict ("how could this change still be broken?") before entering `Implemented`, `BlockNeedUserTest`, or `Verified`. Map every acceptance criterion to a concrete change (`file:line`) and check or reason (`### Criteria coverage`), and record 1-2 concrete risks or untested edge cases grounded in the diff (`### Risks / untested edge cases`; trivial `primitive` / grade `< 25` fixes with no behavioural boundary touched may use a one-line criteria summary and omit the risks list). Never use the 5-second between-release rule to skip fast static checks or the configured `commands.compileCheck`, and treat evidence cited from other tickets as invalid unless re-verified or explicitly tied to a fresh check executed for this ticket. When an umbrella verdict names the release
gate, first complete the [umbrella gate-blocker sweep](#umbrella-audit---collect-all-release-gate-blockers-in-one-pass),

## Refusal gates

Moved from the skill's Stage 5; every bullet still binds.
- **`Implemented`, `BlockNeedUserTest`, and `Verified` require a qualifying `## Last Audit` block (`TASK-FLOW` 0.48 / 0.72):** `Implemented` and `BlockNeedUserTest` require at least one qualifying executed-check line (`exit 0`) under `### Checks run` and no `PASS 0` tally unless the block carries a concrete, non-placeholder `No fast check applies: <reason>` line (5-second excuses are rejected when `commands.compileCheck` is configured). `Verified` admits no `No fast check applies:` exemption, requires zero open `RELEASE` items (otherwise set `Implemented (unrun checks: <n>)`), and ignores bare path-existence probes and borrowed-ticket citations on all three statuses.
- **High-grade `Draft` leap refusal (`TASK-FLOW` 0.72):** direct `Draft -> Implemented` or `Draft -> Verified` on a ticket graded `>= 40` (missing or unrecognised complexity reads as `50`) requires a recorded plan folder or inline plan / file-level verification contract outside `## Last Audit`.
- **No open `MANUAL` item under `Verified`:** wait in `BlockNeedUserTest` (with `**Device check:**` naming the owner-only step) or `Partial` until human closure and re-audit.
- **Entry precondition:** headline user-visible behaviour must work end to end before `Implemented` / `BlockNeedUserTest`.
- **No ownerless lockstep step:** an unexecuted step that must happen together with a push is a ticket or a `DO:` line, never a deploy note in a closing ticket ([DEVELOPMENT.md](../../../rules/DEVELOPMENT.md)).
- **Relocation (`TASK-FLOW` rule 70):** closing moves relocate the spec into `PLAN/DONE` or `PLAN/archive`; finish all spec edits before calling `update.ps1`, then resolve paths from the ledger row.
- **Probe-invariant sweep:** grep and delete every ticket-id probe line idempotently whenever leaving `BlockNeedUserTest` (including cancel/archive).
- **No gaming on yields (`TASK-FLOW` 0.73):** never lower `**Complexity:**` or push incomplete/unverified work into `Implemented`, `BlockNeedUserTest`, or `Verified` via empty `RELEASE`/`MANUAL` counts; use the [honest-yield procedure](unattended-pass.md#honest-yield-and-self-escalation) instead.
- **Cross-model audit mode (`TASK-FLOW` 0.74):** when `SZA_PQ_CROSS_AUDIT=1` is set, follow the read-only rules under [Cross-model audit pass](unattended-pass.md#cross-model-audit-pass-read-only) and record the stamp or defect block defined in [audit-verdict.md](audit-verdict.md).
