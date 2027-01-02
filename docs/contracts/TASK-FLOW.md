# TASK-FLOW - pointer

| Field | Value |
| --- | --- |
| Contract | `TASK-FLOW` |
| Version | 0.108, draft |
| Home | the shared contracts catalog, domain `task-flow/` (the path is in [CLAUDE.md](../../CLAUDE.md)) |
| Role | **shared implementation, partial**: `tools/harness/` supplies the ticket tools, repository runner and day-0 scaffold; `tools/harness/portfolio/` supplies the dispatcher, registry, queue, rank and event log. The open differences are the dated exceptions of the registry. The owner is `shared`, so this repository edits the contract only through the canon session |

## What this repo must do to stay conformant

- `tools/harness/spec_catalog/` is the writer of the ledger, the archive and the burned list. A change to a
  field, an id rule, a status value or the plan-file line shape is a **contract change** (the catalog moves
  first), not a tidy-up - a second implementation is reading those files.
- `tools/harness/scaffold/init-task-flow.ps1` and `spec_catalog/capture-draft.ps1` implement rules 35-37 and 5.
  The R0 launcher the scaffold renders (`scaffold/templates/r0-runner.ps1.tpl`) has a twin in the contract's
  `reference/r0-runner.ps1`: the rehearsal runs the same checks against both, so a change to rules 21-27 is made
  in both, with the catalog moving first.
- The ticket template (`scaffold/templates/ticket-template.md`) must keep the section the approval gate reads
  (`### 3.3 Owner inputs (Approval gate)` with a bold-field `Related tickets` bullet); the rehearsal approves a
  ticket made from it.
- Gaps are recorded in the contract (section 5). G1, G3 and G6 are closed: the bare `insert.ps1` creates its
  plans directory, `release-queue.ps1 -List` lists a missing plan file as empty, and the launcher's start
  step drops leftover lock files and lock-wait entries (rule 31 no longer asks R0 for the origin's
  shared-history read and journal note). Each closure is a harness change and ships with the plugin version
  bump. G7, G8 and G9 are closed by ticket S0014 (0.6): the picker calls the catalog authoritative (rule 4),
  rule 6 is relaxed to permit leaving `Block*` to any active status matching `update.ps1`, and the batch runner
  sets `SZA_AGENT_ID` and isolates the child environment regardless of CLI `--session-id` support (rule 29).
  The GAP lines in `tools/tests/ledger-rules.tests.ps1` became ordinary assertions (PASS, run=24 skipped=0
  gaps=0). REPO-LAYOUT rule 3, in-flight rule 28 and real agent past Approved are accepted conduct boundaries.
- `batch/run-spec-queue.ps1` is the full-featured form of rules 21-29. Neither it nor the launcher may drift
  from rules 21-27 without the catalog moving first. It is also the runner every portfolio pass invokes and
  whose dry run decides a joining repository's readiness (rules 42 and 49). Gap G10 (0.7) closed on
  2026-11-23 (CANONR-0172): a dry run of the rendered launcher and of the contract's reference R0 prints the order
  of an empty ledger and exits 0 (rule 27).
- The registry row is `partial 0.70` (advanced from `partial 0.69` on 2026-12-17, CANONR-0535; advanced from `partial 0.68` on 2026-12-17, CANONR-0525; advanced from `partial 0.67` on 2026-12-17, CANONR-0521; earlier advanced from `partial 0.66` on 2026-12-14, CANONR-0456; earlier advanced from `partial 0.65` on 2026-12-14, CANONR-0454; earlier advanced from `partial 0.64` on 2026-12-14, CANONR-0441; earlier advanced from `partial 0.63` on 2026-12-13, CANONR-0426; earlier advanced from `partial 0.44` on 2026-12-13, CANONR-0422, after confirming 0.45-0.63 in `tools/harness/` and closing the superseded 0.45/0.46 exceptions from CANONR-0201 and CANONR-0203; the open Section 3 exception tracks CANONR-0195 G3-G7 release suites, release-tier harness suites, the `PQShell` Release build, and the live real-agent rung). Earlier, the amendments 0.29 to 0.43 and the one code item 0.28 left owed were read
  clause by clause on 2026-11-25 (CANONR-0190, static, nothing above 5 seconds run): 36 differences. Those in code are
  tickets CANONR-0194 (0.32, 0.33), CANONR-0195 (0.37, 0.39), CANONR-0196 (0.35, 0.38, 0.40, 0.41) and CANONR-0197
  (0.29, 0.30, 0.31, 0.42), and each stands as a dated exception in the registry until its ticket closes it. Those in
  the text, with the reference R0, were accepted the same day as 0.44 (CANONR-0198). The release-tier suites that cover
  the amendments have not run. No rule asks the plan tool to re-lay a repository's own queue file in the portfolio
  order (rule 15 forbids a script to reorder its rows), so that is no gap.
- 0.46 (2026-11-26, CANONR-0203, section 22): repeat parks count toward the idle hold, and the status writer checks
  current question and action marks when leaving `BlockQuestions`. Its two blocker holds (items B and C) are
  withdrawn by 0.54. Covered by `idle-hold` and `taskflow-ledger-conformance`.
- 0.54 (2026-12-01, CANONR-0270, section 30, rules 18, 52 and 69): an `Implemented` blocker with a finished tactical
  plan releases its dependents. `_status-sets.ps1` judges by the status and the plan alone; no
  `**Accepts Implemented:**` line or `at:` back-link field is written or read, and `pq inbox` has no `unaccepted`
  list. Covered by `picker-eligibility` and `pq-chain-roots` (fast, run). The back-link suite, the campaign suite and
  the PQShell build are release checks; PQShell still holds its unused reader of the withdrawn list.
- 0.55 (2026-12-02, CANONR-0295, section 31, rules 14 and 16): sequential per-project release numbering. Package
  numbers count published releases (`current-next-release: N >= highest_shipped + 1`, independent of versioning).
  `release-queue.ps1 -Ship` and `ship-package.ps1` refuse mismatched `-Release`, already-shipped release numbers, and
  retired `-KeepCurrent`, and advance `current-next-release` unconditionally by 1; `deploy.ps1` drops `-KeepCurrent`;
  `tools/check-compliance.ps1` adds `SZA-REL02` (wrapped by `tools/check-release-numbering.ps1`); PQShell shows each
  project's `Rel` column beside `Project` on Projects and Releases tabs. Covered by `sequential-release-numbering`,
  `release-plan-ledger`, `catalog-lock-order`, `deploy-release-ledger`, `pqshell-state`.
- 0.47 (2026-11-26, CANONR-0204, section 23: a per-launch ceiling of the repository runner and its context handoff,
  rules 25 and 46) is implemented by the repository runner. The `pass-ceiling` suite exercises the threshold decision.
- 0.56 (2026-12-07, CANONR-0361, section 32, rules 23-25, 46, 71, `EVENTS.md` section 15): a reached ceiling is
  `ceiling-hit` - `batch/run-spec-queue.ps1` writes no marker, never relaunches and drops the ticket for the run; a
  child's handoffs are capped at 2; the ceiling measures the chain (`Get-PassCeilingSpend` in
  `batch/_context-handoff.ps1`), follows the level (`Resolve-PassCeiling`), is read every 15 s and reaches a Claude
  child as `--max-budget-usd`, whose stop `Test-BudgetStop` recognises. `batch/_idle-runs.ps1` and PQShell count
  `ceiling-hit` by default and wherever a set names `timeout`; `portfolio/lib/loop.ps1` maps it to `ceilingHit`;
  `portfolio/lib/rater.ps1` leaves it out of the escalation. Covered by `pass-ceiling`, `idle-hold` and
  `pqshell-state` (fast, run); `contract-reader` and the PQShell build are release checks.
- 0.57 (2026-12-07, CANONR-0362, section 33, rules 42 and 48, `EVENTS.md` section 16): an agent whose
  `spilloverFromMaxParallel` is false (by default one with `costTier` `metered`) is passed over, `spilloverRefused`,
  while an agent before it in `agentOrder` is at its `maxParallel` and would otherwise take the ticket; a limit, a
  stop, a level, a ceiling or a missing pipeline form ahead refuses nothing. `Select-PqAgent` and
  `Get-PqAgentSpillover` in `portfolio/lib/agents.ps1` decide it, `Get-PqNoAgentHold` makes the ticket wait for the
  busy agent, and `Test-PqRegistry` refuses a malformed key (`AgentCostTierInvalid`, `AgentSpilloverInvalid`).
  Covered by `pq-spillover-guard` (fast, run); `portfolio-conformance` is a release check.
- 0.58 (2026-12-07, CANONR-0363, section 34, rule 71 items D and E): `confidence: low` caps the starting grade at 4
  (0-4 unchanged, 5-9 becomes 4) instead of adding +1 in `ConvertFrom-PqRaterAnswer` (`portfolio/lib/rater.ps1`), and
  `portfolio/rater/RATER_PROMPT.md` drops upward rounding on ambiguity and adds four portable calibration examples from
  historical over-ratings; `escalateBy` keeps default 2 and `Get-PqEscalatedScore` / `Invoke-PqTicketEscalation` skip
  escalation after a moved `child-failed` pass whose `statusAfter` is not `Broken` (wired from `portfolio/lib/loop.ps1`).
  Rule 51 and `EVENTS.md` are unchanged. Covered by `complexity-grade` and `portfolio-providers` (fast, run) plus a
  measured rater replay in the ticket's evidence log; `portfolio-queue` and `smoke-portfolio-runner` are release checks.
- 0.59 (2026-12-07, CANONR-0364, section 35, rules 6-7, 24, 43, 66 and `EVENTS.md` section 17): `portfolio/lib/offer-limit.ps1`
  persists thrash quarantine in `run/quarantine.json` (`paths.ps1` `quarantine`) upon a 2nd `ticket.thrash` within 7
  days, 3 consecutive unmoved `no-progress` passes, or >90 cumulative unmoved minutes within 7 days without a fresh
  forward advance, with no auto-expiry; `Read-PqRecentRuns` expands backward until the 7-day window is covered;
  quarantine lifts only on a substantive owner spec edit, `pq release <repo:id>` (`pq.ps1`), or `pq start -Ticket <repo:id>`
  (`portfolio/lib/loop.ps1`), waking waiting polls (`waiting.ps1`). Robot self-writes (`Set-PqSpecComplexity` in
  `rater.ps1`, status-unchanged `Sync-SpecHeaderStatus -PreserveMtime` in `spec_catalog/{_lib,update}.ps1`, and
  normalized `specHash` checks in `batch/_idle-runs.ps1` and `offer-limit.ps1`) never lift idle, thrash, or quarantine
  holds. `skills/spec-to-audit/SKILL.md` Unattended pass forbids leaving `In Progress` or `Partial` on environment,
  dependency, or owner blockers and requires exit-0 status-write verification before reporting blocked. Covered by
  `pq-records`, `idle-hold`, `header-mirror`, and `complexity-grade` (fast, run); `batch-runner`, `portfolio-queue`,
  `portfolio-events`, `portfolio-s0016`, and `smoke-portfolio-runner` are release checks.
- 0.60 (2026-12-07, CANONR-0365, section 36, rules 29 and 62): `locks/ticket-lease.ps1` `Status` (with or without
  `-Id`) and `Invoke-LeaseSweep` recognise a live lease matching `SZA_PASS_LEASE` as this pass's own reservation
  (`mine: true`, `ownReservation: true`, `liveness: "self"` in JSON; `[this pass's own reservation]` in text) even when
  the child replaced `<envPrefix>_AGENT_ID`; `batch/_pass-bookkeeping.ps1` (`Add-PassIdentityPrompt`, wired in
  `batch/run-spec-queue.ps1`) names the reserved id in the non-Claude pass preamble and forbids overwriting the
  inherited `<envPrefix>_AGENT_ID` (keeping slash prompts untouched and `identityVar` reserved per section 9 item F);
  `portfolio/lib/resources.ps1` (`Get-PqTicketVerify`, reading `type`/`tags` from `portfolio/lib/ledger-watch.ps1`)
  defaults tickets without `**Verify:**` to `edit` between releases and to `build` for release-type tickets (ledger
  `type: "release"`, `tags` containing `"release"`, or spec `**Type:** release`), while explicit declarations stand.
  Covered by `pass-lease` and `verify-default` (fast, run); `portfolio-s0016`, `batch-runner`, `ledger-rules`, and
  `portfolio-queue` are release checks.
- 0.61 (2026-12-07, CANONR-0367, section 37, rules 23, 46, 48 and `EVENTS.md` section 18): `batch/_pass-usage.ps1`
  falls back to `message.id` or `(timestamp, model, output_tokens)` deduplication (`complete=false`) when
  `requestId` is absent, reads the multi-provider list-price snapshot `batch/model-prices.json` (with
  `claude-prices.json` kept for compatibility) covering Claude, OpenAI/Codex, Google Gemini 4 and Z.AI/Mistral GLM-5,
  and reads Mistral ACP usage via `Get-MistralPassUsage` from `portfolio/vibe-acp-pass.ps1` (`IdleMinutes=10`,
  `MaxMinutes=35`, `[vibe] USAGE` footer); `batch/run-spec-queue.ps1` (`Resolve-RunOutcome`) keeps `ok` on non-zero
  CLI teardown exit after a closing move to `Implemented` or `Verified` without a limit or provider outage;
  `portfolio/lib/agents.ps1` promotes the `codex` `limitDetector` to `status: proven` (`(?i)usage limit|rate limit|quota`),
  recognises `try again in`/`retry in` spans, and caps shipped `mistral` `routes` at `max: 5`. Covered by
  `codex-usage`, `gemini-usage`, `limit-detector`, and `usage-fallback-mistral` (fast, run); `portfolio-usage`,
  `batch-runner`, and `smoke-portfolio-runner` are release checks.
- 0.62 (2026-12-11, CANONR-0387, section 38, rules 53-59 and `EVENTS.md` section 19): `pass.end` `d` gains optional
  `error*` (cut to 300 UTF-16 units, redacted under rule 56) carrying the runner-launch failure diagnostic when
  `Invoke-PqPassChild` catches an exception (`outcome: launchFailed`), alongside pick `model`/`complexity` fallback in
  `runs.jsonl`, bounded launch-failure retries, atomic state-file replace retry with shared readers, idle `seen`
  refresh, stale dead-worker cleanup/summary, Gemini lease-UUID matching with `CHECKPOINT` pricing, and per-episode
  `resource.wait`/`dispatch.skip` deduplication (`portfolio/lib/loop.ps1`, `portfolio/pq.ps1`,
  `batch/_pass-usage.ps1`, `batch/run-spec-queue.ps1`). Covered by `pq-worker-reliability` and `gemini-usage` (fast,
  run); `portfolio-queue`, `portfolio-events`, `batch-runner`, and `smoke-portfolio-runner` are release checks.
- 0.63 (2026-12-11, CANONR-0388, section 39, rule 41 and `EVENTS.md` section 20): a repository record may carry
  `aliases`, and `ingest.packet` carries `hint` `{ kind, text }` when a phone packet that named no project was filed
  by one (`portfolio/lib/inbox-ingest.ps1`, `Find-InboxProjectHints`; the GitHub slug is read from the repository's
  `.git/config`). Covered by `inbox-route-hints` (fast, run).
- 0.64 (2026-12-13, CANONR-0426, section 40, rules 5, 7, 12, 18, 0.46 item D, 0.49 item B): capture tools
  (`spec_catalog/insert.ps1`, `spec_catalog/capture-draft.ps1`, `portfolio/spec-draft.ps1`) support atomic parked
  capture (`-AwaitApproval [-ApprovalSummary]`) directly into `BlockQuestions` with literal uppercase
  `APPROVE: <summary>` and `- **APPROVE:**` in `Owner inputs`, bypassing `Draft`; `check-block-note.ps1` admits
  `APPROVE:`; `spec_catalog/_quiz-questions.ps1` and `_lib.ps1` require ` - approved <yyyy-MM-dd>` (refusing
  `dropped`/`done` and `-> Draft`), keeping inline revision in `BlockQuestions` and rejection in `Archived`;
  `portfolio/quiz-list.ps1` never merges `APPROVE:` items into `shared:`; and `portfolio/lib/brief.ps1` folds
  approval-only tickets into `Pending approvals: <N> (<repo>: <k>, ..) - run /sq`. Covered by
  `owner-approval-form` (fast, run).
- 0.65 (2026-12-14, CANONR-0441, section 41, rule 42 and section 33 item C): a worker waiting on a provider at
  `maxParallel` records `waitAgent`, `waitAgents`, and `waitSince` in `run/worker-<k>.json` (`Set-PqWorkerWait` in
  `portfolio/lib/slot-wait.ps1`, preserving `waitSince` across overlapping waits and cleared on assignment or exit),
  checks slot availability every 5 seconds, and displays its queue position (`waiting for a <agent> slot, first in
  line`). Wait notes of dead, stopped (`STOP`, `STOP-worker__<k>`, `STOP-agent__<agent>`), paused (`PAUSE`), or
  assigned workers are ignored (`Get-PqProviderWaiters`). Before claiming a free slot (outside `-Ticket`), a worker
  gives way once for at most 15 seconds (`Test-PqShouldYieldSlot`, `Invoke-PqSlotYieldWait` in `portfolio/lib/loop.ps1`)
  when at least as many strictly senior waiters `(waitSince, slot)` stand ahead as there are free slots. Covered by
  `pq-slot-queue` (fast, run) and a live two-worker `pq start` proof; `portfolio-conformance`, `portfolio-queue`, and
  `smoke-portfolio-runner` are release checks.
- 0.66 (2026-12-14, CANONR-0454, section 42, rule 71 item D): `confidence: low` caps the starting grade at 5 (0-5
  unchanged, 6-9 becomes 5) in `ConvertFrom-PqRaterAnswer` (`portfolio/lib/rater.ps1`) and
  `portfolio/rater/RATER_PROMPT.md` (amending 0.58 section 34 item A). Rule 51, rule 71 item E, and `EVENTS.md` are
  unchanged. Covered by `complexity-grade` (fast, run).
- 0.67 (2026-12-14, CANONR-0456, section 43, rules 23-25, 43, 46, 66, 71 and `EVENTS.md` section 21): `batch/_idle-stall.ps1`
  and `batch/run-spec-queue.ps1` capture redirected stdout/stderr live in memory, detect `agy.exe` idle background-task
  stalls (`root agent idle; waiting for \d+ background task` on stderr with zero stdout, non-marker stderr, and session
  transcript growth for `-IdleStallGraceMinutes`, default 8 min, yielding to status-grace when already terminal/blocked),
  terminate the process tree early, and record outcome `idle-stall` (`idleStall` in `pass.end` via
  `portfolio/lib/loop.ps1`). `batch/_idle-runs.ps1`, `portfolio/lib/offer-limit.ps1`, `portfolio/lib/rater.ps1`, and
  `portfolio/gui/src/PortfolioState.vb` treat `idle-stall` as neutral (no idle hold, no thrash/quarantine, no escalation,
  no `ceiling-hit` split prompt). Covered by `agy-idle-stall` (fast, run); `batch-runner`, `portfolio-queue`,
  `smoke-portfolio-runner`, and the `PQShell` build are release checks.
- 0.87 (2026-12-26, CANONR-0684, section 62): finishing a release before new epics reuses `<specsDir>/release-prep.json`
  (`open: true`, section 57 item C). While open, that repository is ordered: release chain (release tickets,
  `release-prep` stage tickets, and transitive unreleased blockers), defects, owner tickets, the rest; unstarted new
  epics that are neither in the release chain, defects, nor active blockers are skipped as `finishing-new-epic`
  (bypassed by `# pin` or explicit id / `-Ticket`). `pq finish [<repo>] [-Lift]` opens, inspects and lifts the state.
  Covered by fast suite `tools/tests/finish-release-order.tests.ps1`.
- 0.88 (2026-12-26, CANONR-1156, section 63): the queue projection, dependency arrange and post-write block-links may be
  deferred through a per-repo dirty spool and a debounced flusher; async by default, `-Sync` / `SZA_SYNC_MODE=sync`
  as the escape hatch, queue and blocker readers flush first. Implemented by split children `CANONR-1189`
  (amendment) and `CANONR-1190`..`CANONR-1194`: `spec_catalog/_sync-dirty.ps1` (spool, sync mode, default `async`),
  `portfolio/sync-flusher.ps1` and `lib/queue-file.ps1` (flush), the `spec_catalog/` writers and
  `portfolio/spec-draft.ps1` (`-Sync`), `spec_catalog/_portfolio-order.ps1`, `block-links.ps1` and `pq.ps1`
  (reader auto-flush). Fast suites: `tools/tests/pq-async-queue-sync-e2e.tests.ps1`, `pq-dirty-spool`,
  `pq-sync-flusher`, `pq-writers-async-mode`, `pq-readers-auto-flush`. Release suites that assert inline projection
  (`block-links`, `lease-queue-visibility`, `catalog-lock-order`, `portfolio-queue`) pin `SZA_SYNC_MODE=sync`.
- 0.108 (2027-01-02, CANONR-1606, section 82): the ticket field registry indexes `Agent`. The dispatcher must
  keep selection, retries and audit inside the lane, report lane waits and carry `agentLane` in launch and run
  records. CANONR-1607 through CANONR-1610 track implementation and queue tooling.
- 0.106 (2027-01-01, CANONR-1578, section 81): a ticket whose published files were written inside the release
  preparation window closes after the release closed it (`spec_catalog/_published-docs.ps1`,
  `check-published-docs.ps1`). Fast suite `tools/tests/published-docs.tests.ps1`.
- 0.102 (2026-12-31, CANONR-1520, section 77): the emulator cap is counted per host - this computer against
  `resources.emulator`, the remote emulator host against its `emulator.cap` (`devices/_device-lease.ps1`; `boot` places
  before it claims). Fast suite `tools/tests/emulator-slot-cap.tests.ps1`.
- 0.101 (2026-12-31, CANONR-1516, section 76): the minutes of a ticket's live `long-run.ps1` run count neither against
  `runner.passCeiling.minutes` nor against the run timeout, up to 180 minutes per launch
  (`batch/_long-run-allowance.ps1`, both wait loops of the runner). Fast suite `tools/tests/long-run-allowance.tests.ps1`.
- 0.100 (2026-12-30, owner decision, section 75): an agent session holds one emulator at a time; a phone and a watch
  run together while no other session holds a slot (`devices/_device-lease.ps1`, watch read from the AVD's
  `config.ini`); `_android-boot.ps1` does not wait on the session's own lease. Fast suite
  `tools/tests/emulator-slot-cap.tests.ps1`.
- 0.99 (2026-12-30, owner decision, section 74): the emulator cap of section 66 binds interactive agent sessions
  as well as robot passes (`devices/_device-lease.ps1`), a `device-lease.ps1 -Verb Rest` claim takes no slot, and
  `hooks/guard-host-gui.ps1` refuses an emulator start outside `android-device boot`. Fast suites
  `tools/tests/emulator-start-guard.tests.ps1` and `emulator-slot-cap.tests.ps1`; `device-lease.tests.ps1` case 22.
- 0.98 (2026-12-29, CANONR-1452, section 73 and EVENTS.md section 34): optional `sessionHost.reason`
  (making `sessionHost.profile` optional when `enabled: false` and `reason` is non-empty), optional
  `resources.minFreeMemoryMb` (non-negative integer, default `0`), fail-closed memory-floor worker wait
  (`dispatch.skip` `why: "memoryFloor"`, `resource.wait` `resource: "memory"`, `wait.enter` `why.memoryFloor`),
  and single-source slot accounting rule across `maxParallel`, `build`, and `emulator`. Implemented across split
  children `CANONR-1452` (contract, pointer, `registry.ps1`, `filedo-session.ps1`, `_session-host-pass.ps1`,
  `loop.ps1`, `pq-filedo-resources-memory-floor.tests.ps1`), `CANONR-1453`, `CANONR-1454`, `CANONR-1455`, and
  `CANONR-1456`.
- 0.97 (2026-12-29, CANONR-1441, section 72 and EVENTS.md section 33): optional agent record object
  `sessionHost` (`enabled`, `profile`, `graceSeconds` 5-300 default 60, `filedoPath`), `halt: "sessionInterrupt"`,
  `pass.halt` `signal: "sessionInterrupt"`, optional `launchBackend`/`fallbackReason` on `pass.launch` and
  `runs.jsonl`, optional `sessionId`/`sessionLogPath`/`launchBackend`/`filedoExe` on `run/worker-<k>.json` and
  `active-child.<instance>.json`, `pq message`, and optional event `pass.message`. Implemented across split children
  `CANONR-1441` (contract, registry validation, pass-arg forwarding, `pass.message` registration, portable
  `filedo-session.ps1` client and readiness probe, `pq-filedo-session-client.tests.ps1`), `CANONR-1442`,
  `CANONR-1443`, `CANONR-1444`, and `CANONR-1445`.
- 0.96 (2026-12-28, CANONR-1391, section 71 and EVENTS.md section 32): CANONR-1392 covers the
  `robotFiling` registry, `intake.robotThrottle` registration and `pq report` queue flow. CANONR-1393
  covers filing limits and exemptions. CANONR-1394 covers ledger validation and operator guidance.
- 0.95 (2026-12-28, CANONR-1384, section 70 and EVENTS.md section 31): optional `workerRecycle` object in
  `repos.json` (`maxAgeHours` default `6`, `maxMemoryMb` default `1024`, `0` disables either limit) and
  between-passes recycle invariants for open-ended supervised workers (no pass in flight, no `STOP`/worker stop,
  no active drain carry, exit code `75` with `SZA_PQ_RESTARTED=1` keeping `STOP` files, `Get-PqCarriedDrops`
  preserving dropped tickets, no leases or repo locks held, occupancy and queue position surviving from disk).
  Adds `run.recycle` (`reason`, `ageHours`, `privateMb`, `maxAgeHours`, `maxMemoryMb`, `passes`, `action`) in
  `EVENTS.md` section 31 and notes optional `privateMb` on `run/worker-<k>.json`.
- 0.94 (2026-12-28, CANONR-1386, section 69): red night-check fix lifecycle (preserves the between-releases
  5-second rule on long tests): active red night-check ticket sorts first in its project (`list` band 2 sub-key `-1`
  or promoted into band 1 ahead of its project's blockers, `rank` first in project, local picker first eligible);
  closed (`Implemented`/`Verified`, never `Archived`) tickets before a green run stay in their existing status and
  render as awaiting next night run in `pq brief`, `pq status`, `pq inbox`, and PQShell; a subsequent red run reopens
  the same ticket to `Broken` via `update.ps1` (rule 70 relocation) instead of filing `<check>-N`; `green` clears the
  streak and records `lastGreenAt`; `Start` and `oldTree` preserve active red streaks. Implemented by `CANONR-1387` through `CANONR-1390`.
- 0.93 (2026-12-28, CANONR-1378, section 68 and EVENTS.md section 30): `pq start -Repo` checks the pinned project
  first each turn, then the pool. `-StrictRepo` limits work to that project. Worker status adds optional
  `pinnedRepo`, `strictRepo` and `workMode`. The optional `run.start` flag `strictRepo` preserves the existing target.
- 0.92 (2026-12-27, CANONR-1230, section 67, amending section 64 item A per `CANONR-1155` owner decision):
  `concurrent: true` repositories without `concurrencyMode` remain `log-only`; no portfolio-wide switch runs after
  `CANONR-1155`. Repositories opt into enforcement explicitly via `concurrencyMode: domain` once their
  `locks.domains` are split (first opt-in: `fms-lite`, after `fms-lite:FMSWIN-1339`). Amendments `0.90` (section 65)
  and `0.91` (section 66) are recorded in the catalog.
- 0.89 (2026-12-26, CANONR-1159, section 64, rules 41, 46, 60 and 62, `EVENTS.md` section 27): domain-partitioned
  parallel implementation inside a single working tree: optional repo `concurrencyMode` (`serial` | `log-only` |
  `domain`; existing `concurrent: true` repos default to `log-only` - amended by `0.92` section 67 to stay `log-only`
  unless opted in), optional agent
  `hookEnforced` (default `true` for Claude and Antigravity/Gemini), tactical target-file/domain resolution with
  built-in shared-file exclusion and fail-closed `Code`, additive `run/worker-<k>.json` domain claims, atomic
  disjoint admission (`dispatch.skip` `domainConflict`), mid-pass `PreToolUse` drift guard and post-pass diff audit
  (`domain.drift`), and neutral `drift-requeue` (`driftRequeue`). Implemented by the six split children of
  `CANONR-1159`: `CANONR-1196` (this amendment), `CANONR-1197` (claim resolution, fast suite `pq-ticket-domains`),
  `CANONR-1198` (admission, `pq-domain-admission`), `CANONR-1199` (drift guard and audit, `domain-scope-guard`,
  `drift-requeue-neutral`, `pqshell-drift-requeue`, `pq-domain-drift`; release suite `pq-domain-drift-loop`),
  `CANONR-1200` (compile lock, `pq-compile-domain-lock`) and `CANONR-1201` (end-to-end chain,
  `pq-domain-concurrency`, and the per-repository profile-refinement tickets).
- 0.82 (2026-12-23, CANONR-0708, part B of CANONR-0707, owner approval 2026-12-23): section 57 adds `**Stage:** release-prep`,
  `**Stage:** after-release`, the single shared per-repository "release preparation" state (phases `runs`, `fixes`,
  `window-freeze`, `docs`, `gate`, shared with CANONR-0684), the `## Release note` section and opt-in closing gate,
  and opt-in refusal of published documentation outside release preparation (with the CANONR-0716 "Never refused" list).
  Implemented by CANONR-0709, CANONR-0710, CANONR-0711 and CANONR-0716. CANONR-0711 is met in `spec_catalog/_release-note.ps1`, `check-release-note.ps1` and `release-notes.ps1` (suite `release-note`, release tier).
- 0.81 (2026-12-22, owner order): the portfolio's `maxWorkers` is 1-8, default 8. Met in `portfolio/lib/registry.ps1`.
- 0.80 (2026-12-22, CANONR-0687, section 56): dispatcher-only settings (grades, routes, parallel opt-in, spillover
  guard, slot-wait queue, weekly Claude reserve, active launch lane and `self-yield`, independent cross-model audit,
  and route breaker - sections 12, 13, 33, 34, 41, 42, 46, 47 items A-D/F, 49, 50, and 51) moved out of `TASK-FLOW`
  into `tools/harness/portfolio/README.md`, with verbatim 0.79 text archived in `history/dispatcher-settings-0.79.md`;
  section 47 item E (`**Check:**` and `progressed`) stays in `TASK-FLOW`.
- 0.78 (2026-12-22, CANONR-0677, section 54, rules 6, 7, 42, 51, 62 and section 49): `Verify: stage` takes one
  `stage` token sized by `<root>/stage.json` and live `node:` leases (`portfolio/lib/resources.ps1`,
  `portfolio/spec-draft.ps1 -Verify`); a busy machine leaves status and grade unchanged; a missing build, stage or
  device is `RELEASE` or `**Device check:**`, never a yield, and the lane line (`batch/_pass-bookkeeping.ps1`) stays
  within 320 characters; after `self-yield` the next pass passes over the yielding agent (`Get-PqYieldedAgent`,
  `Test-PqOtherAgentCanTake`, `Select-PqAgent -Avoid` in `portfolio/lib/agents.ps1` and `portfolio/lib/loop.ps1`);
  a `DO:` note with no owner-only reason prints advice (`spec_catalog/check-block-note.ps1`, surfaced by
  `spec_catalog/_lib.ps1`). Covered by `waits.tests.ps1` (fast); `portfolio-queue.tests.ps1` is a release check.
- 0.74 (2026-12-21, CANONR-0610, section 50, rules 6, 8, 23-25, 41-43, 46, 48, 51, 53-59, 66, 70-71 and `EVENTS.md`
  section 25): opt-in and grade-triggered independent cross-model audit (`crossModelAudit` registry block defaulting to
  `enabled: false`, `minGrade: 50`, `auditCheckFreeImplemented: true`, `allowSameProviderStronger: true`,
  `allowMetered: false`, `maxBounces: 2`; `run/cross-audit.json` state store; `pq cross-audit [on|off|<repo:id>]`);
  distinct non-metered provider first with same-provider stronger-tier fallback (bypassing cheap-audit model caps) and
  quota-safe defer/skip; read-only reviewer pass (`SZA_PQ_CROSS_AUDIT=1`) stamping `**Cross-audit:** PASS` or bouncing
  contract/defect findings to `Partial`/`Broken`; neutral `cross-audit-pass` / `cross-audit-bounce` outcomes
  (`crossAuditPass` / `crossAuditBounce` in `pass.end`) and `crossAudit.queued` / `crossAudit.done` events.
  Implemented in `portfolio/lib/cross-audit.ps1`, `portfolio/lib/registry.ps1`, `portfolio/lib/paths.ps1`,
  `portfolio/lib/agents.ps1` (`-CrossAudit`), `portfolio/lib/loop.ps1`, `portfolio/lib/offer-limit.ps1`,
  `portfolio/lib/rater.ps1`, `portfolio/pq.ps1` (`pq cross-audit`, `pq status`, `pq brief`),
  `batch/_pass-bookkeeping.ps1`, `batch/_idle-runs.ps1`, `batch/run-spec-queue.ps1`, and
  `portfolio/gui/src/PortfolioState.vb`, and documented in `skills/spec-to-audit/` (`SKILL.md`,
  `references/audit-verdict.md`) and `tools/harness/portfolio/README.md`. Covered by fast suites
  `cross-model-audit-routing`, `cross-model-audit-runner`, and `cross-model-audit-loop`; deferred release-tier checks
  are `batch-runner`, `portfolio-queue`, `portfolio-events`, `smoke-portfolio-runner`, and the `PQShell` Release
  build (`tools/harness/portfolio/gui/build.ps1`).
- 0.73 (2026-12-21, CANONR-0608, section 49, rules 6, 8, 23-25, 42-43, 46, 51, 66, 71 and `EVENTS.md` section 24):
  unattended passes receive active provider, model, ticket grade, and route ceiling via additive env vars
  (`SZA_PQ_ROUTE_MAX`, `SZA_PQ_AGENT_CEILING`, `SZA_PQ_TICKET_GRADE`) and a brief prompt or `--append-system-prompt`
  lane line; the workflow defines honest-yield triggers, `>= +20` (up to an honest estimate, capped at `100`,
  respecting `pinned`) grade escalation, `Partial`/`Broken` handoff, and prohibition on grade/status gaming; runner,
  dispatcher, idle walk, thrash/quarantine, rater, PQShell, and analytics classify verified honest yields as neutral
  `self-yield` (`selfYield` in `pass.end`, `by: 'selfYield'` in `ticket.complexity`). Covered by `self-escalation-lane`
  and `self-yield-outcome` (fast, run) and documented in `skills/spec-to-audit/` (`SKILL.md` and
  `references/audit-verdict.md`); `batch-runner`, `portfolio-queue`, `portfolio-events`, `smoke-portfolio-runner`,
  and the `PQShell` Release build (`tools/harness/portfolio/gui/build.ps1`) are release checks.
- 0.72 (2026-12-21, CANONR-0607, section 48, rules 6, 8 and 51): new transitions into `Implemented` and
  `BlockNeedUserTest` require a non-empty `## Last Audit` with a qualifying executed-check line and no `PASS 0`
  (unless an explicit non-placeholder `No fast check applies: <reason>` exemption holds); qualifying executed checks
  ignore bare path-existence commands and evidence attributed to other tickets; direct `Draft -> Implemented`/`Verified`
  leaps at grade `>= 40` require a recorded plan or file-level verification contract. Implemented in
  `tools/harness/spec_catalog/` (`_audit-evidence.ps1`, `check-audit-recorded.ps1`, `_plan-contract.ps1`,
  `check-plan-contract.ps1`, and `Assert-ClosingGates` in `_lib.ps1`) and documented in `skills/spec-to-audit/` and
  `SCHEMA.md`. Covered by `closing-evidence-gates` (fast, run); `spec-home-move`, `catalog-lock-order`,
  `batch-runner`, and `ledger-rules` are release checks (updated for 0.72 conformance).
- 0.71 (2026-12-19, CANONR-0562, section 47, rules 20, 23, 24, 42, 46, 51, 71 and `EVENTS.md` section 23): the grade
  0-100 with one digit read as the old scale, the registry key `gradeScale`, a plan step's `**Check:**` line and the
  run-row field `progressed`. **Not implemented**: the child tickets of CANONR-0562 carry it, readers first and the
  migration last (section 47 item F).
- 0.70 (2026-12-17, CANONR-0535, section 46, rule 42): the agent record keys `weeklyReservePercent` and `noOpus`
  (`AgentWeeklyReserveInvalid`, `AgentNoOpusInvalid`) in `portfolio/lib/registry.ps1`; the reader and verdict in
  `portfolio/lib/claude-weekly.ps1`, the reserve test and the opus cut in `Select-PqAgent`
  (`portfolio/lib/agents.ps1`), the verb `pq reserve`. Covered by fast suite `pq-claude-reserve`; the PQShell build is
  a release check.
- 0.69 (2026-12-17, CANONR-0525, section 45, rules 9 and 52): one `Blocker:` token names every id of the list
  after it.
- 0.68 (2026-12-17, CANONR-0521, section 44, rules 41, 43, 44, 63, section 16 and `EVENTS.md` section 22): the
  registry key `queueOrder` (`rank` default, `list`; `QueueOrderInvalid`) in `portfolio/lib/registry.ps1`
  (`Get-PqQueueOrder`, `Set-PqQueueOrder`, `pq order`); under `list` `Get-PqRank` (`portfolio/lib/rank.ps1`) walks the
  queue file's rows across repositories, fills the first offerable row with a free worker (`fill` `list`) and returns
  the whole `walk`; `portfolio/lib/queue-order.ps1` arranges the active part by dependency (pins first, blockers by
  weight, releases last, the picker's tokens and release test), called by `pq arrange`, `pq order list`, `pq rank` and
  a sync that adds a row (`Invoke-PqSyncArrange` in `queue-file.ps1`); `pq pin` marks its row `# pin`; `pq dry-run`
  prints `order=` and its JSON carries `order`, `walk` and `deps`; the PQShell **Queue** tab shows the walk. With
  `rank` nothing of 0.67 changes. Covered by `queue-order`, `portfolio-blocker-lift`, `picker-eligibility` and
  `pqshell-state` (fast, run) and a live `pq dry-run` in rank mode; `portfolio-queue`, `pq-rank-cost`,
  `portfolio-named-start` and the `PQShell` build are release checks.
- 0.48 (2026-11-26, CANONR-0202, section 24, rules 6 and 8): a new entry into `Verified` needs an executed-check line
  in the `## Last Audit` block and no open `RELEASE` item. `check-audit-recorded.ps1 -NewStatus Verified` applies it
  from `Assert-ClosingGates` (patterns in `_audit-evidence.ps1`), and `list-thin-verified.ps1` reports the rows that
  predate it. Covered by `verified-evidence`.
- 0.49 (2026-11-26, CANONR-0214, section 25, rule 7): a quiz may close a `Q:` by the recommendation, recorded as
  applied by recommendation, never a `DO:`. The `spec-quiz` skill and the spec-to-audit quiz reference carry it; the
  exceptions have one home, `rules/AI_USAGE.md` section 1. `quiz-list.ps1` prints the lines several tickets share
  (`quiz-shared`).
- 0.50 (2026-11-26, CANONR-0206, section 26, rules 42 and 48, `EVENTS.md` section 13): a text detector reads the last
  40 lines of a pass that exited non-zero, and the reset time comes from the same lines (`batch/_limit-tail.ps1`, read
  by `_limit-hold.ps1` and `portfolio/lib/agents.ps1`); `Resolve-RunOutcome` never names a pass that moved the ticket
  `limit-hit`; the hold and `agent.hold` carry `resetSource`, a guessed `until` is cut to six hours, and a hold
  written before 0.50 reads by its `until`; `agent.fallback` for a limit is written when the hold starts and ends,
  never per ranking; `PQ-LIMIT01` reports a guessed hold longer than six hours. Covered by `limit-detector`.
- 0.51 (2026-11-26, CANONR-0208, section 27, `EVENTS.md` section 14): a runner writes `no-progress` where it wrote
  `no-progress-or-claim-lost`, and the idle walk (`batch/_idle-runs.ps1`, PQShell's copy) counts either spelling; the
  portfolio row drops `priceAsOf`; `Reclaim-PqDeadWorker` ends an `orphaned` row at the pass's last `pass.beat` or the
  repository lock's write time, with `detectedAfterMinutes`, from facts `Set-PqWorkerPass` records at the launch;
  `portfolio/lib/offer-limit.ps1` holds a ticket whose newest three offers of 24 hours advanced nothing (it replaces
  the drop-lift thrash and feeds `PQ-THRASH01`); `pass.beat` is written once per five minutes and an unchanged blocker
  result once (`run/xrepo-said.json`); `Invoke-PqLogArchive` zips day files older than 14 days and every log reader
  reads the zips; the live-log path kinds and the findings `PQ-STALL01` and `PQ-SAFE01` are gone. Covered by
  `pq-records` (fast, run); the edited release-tier suites (`portfolio-s0016`, `portfolio-events`,
  `portfolio-conformance`, `portfolio-usage`) were not run, and PQShell was not built.
- The CANONR-0197 exception and gap G11 are closed (2026-11-26): the rendered R0 launcher
  (`scaffold/templates/r0-runner.ps1.tpl`, filled by `init-task-flow.ps1`) and this repository's `r0.ps1` no longer
  rank `Implemented`; the campaign form of `portfolio/spec-draft.ps1` records `campaign` or the inherited `robot`
  (it holds the projection back by `SZA_PQ_NO_PROJECTION`, and `SZA_PQ_IN_SYNC` stays the queue sync's mark alone);
  `portfolio/lib/loop.ps1` looks at every enabled repository around a pass, and the first worker to see a robot-filed
  row announces it (`run/intake-announced.json`); PQShell's idle walk applies the lift (source edit, built with the
  next panel build). Covered by `ticket-source`, `idle-hold`, `portfolio-limit-reset` and `catalog-lock-order`
  (fast, run); `batch-runner.tests.ps1` and the day-0 rehearsal were not run.
- 0.52 (2026-11-26, CANONR-0211, section 28, rules 3, 4, 14-17 and 35): `spec_catalog/_plan-ledger.ps1` keeps the
  package, order and shipment history of finished work on the ledger row; `release-queue.ps1 -Show Ready|Done` renders
  them, and the ready and done files an older tool wrote are imported and never written. `_archive-reason.ps1` is the
  one reason gate of every archiving path; `ship-package.ps1` archives with `archive.ps1 -FromShipment`. The runner
  rewrites a differing spec header from the ledger. The unused plan-form pilot recorder is deleted and `closed_at` is
  no longer written. Covered by `release-plan-ledger`, `archive-reason`, `header-mirror`, `catalog-lock-order` and
  `release-queue-seed` (fast, run); the edited release-tier suites and the day-0 rehearsal were not run.
- 0.53 (2026-11-26, CANONR-0210, section 29, rules 6, 8 and 19): a new entry into `Implemented`, `Verified` or
  `BlockNeedUserTest` of a spec file above 40960 bytes needs a relative evidence link into the ticket's `evidence/`
  folder. `check-spec-size.ps1` applies it from `Assert-ClosingGates` (the link test is `Find-SpecEvidenceLink` in
  `_spec-size.ps1`). Covered by `spec-size`.
- S0011 re-read section 5 and the partial adoption row without advancing its 2026-10-07 verification.
  S0012 (closed 2026-10-26) handed remaining harness/runtime evidence to S0013. Reader and completion tests
  certify no live-agent flow; S0013 recorded one real-agent step of one ticket and nothing more.
- `tools/tests/batch-runner.tests.ps1` drives the full runner, the rendered launcher and (with a catalog)
  the reference R0 with fake children: argument vector, journal row, timeout kill of the whole tree, stop
  files, exit codes, R0's start step. It starts no agent, so it is regression evidence and not the live rung.
  The full runner now offers a ticket that moved again, as rule 24 says (the owner chose to change the
  runner, not the rule, on 2026-10-26), so `-MaxTickets` counts finished picks and not distinct tickets.
- `tools/tests/ledger-rules.tests.ps1` drives the shipped ledger, plan-file, evidence and runner-coordination
  tools in throwaway projects (rules 1-4, 6, 9-11, 14-17, 19-20, 28-29, 32, 34, 38) and
  `tools/tests/layout-gate.tests.ps1` builds fixture repositories for REPO-LAYOUT rules 1, 2, 4, 5 and 6; both
  replay against the installed plugin under `verify-delivery.ps1 -IncludeHarness`. Rules 13 and 40 and the
  habit half of rule 20 bind conduct, and no command exercises them (the contract's section 4 says so).
- The portfolio dispatcher in `tools/harness/portfolio/` implements S0015's scoped first version:
  terminal workers, repository locks, the registry and queue rank, one repository-runner pass at a time,
  stop, status and log. Registry, queue and event readers are covered by `portfolio-queue.tests.ps1` and
  `portfolio-events.tests.ps1`; `smoke-portfolio-runner.ps1` exercises the dispatcher with fake children.
  Its event names come from the contract's companion `EVENTS.md` and are forever (rule 57).
  Rules 41-64 were read on 2026-11-15 and the gaps of that read closed (S0080, S0082 to S0084); the amendments made
  since are in the list below. The dispatcher never writes a ticket record or a status
  directly (rule 43; a status moves only through the repository's own tool, rule 4; a `Draft` its analysis
  files goes through the capture tool, rule 5) and never releases, tags or publishes anything (S0015 R20).
- `spec_catalog/capture-draft.ps1` and the ticket template write `**Complexity:**`; `validate.ps1` warns
  on a missing or unassessed line (rule 51). The `adopt-canon` and `task-flow-init` skills end day 0 with
  registering the repository (rule 50). `portfolio/lib/resources.ps1` reads the `**Verify:**` line of rule 62.
  The attended real-agent portfolio pass remains the S0015 phase-06 evidence gate.
- A change to the registry file and its agent records (rules 41-42), the queue-file grammar (rule 44), the
  run row (rule 46), the stop files (rule 47), the hold file (rule 48) or the event envelope (rule 53) is a
  **contract change**: the catalog moves first.
- `pq rank` writes the registry's `rank` and `pq arrange` sorts each scheduled package of the queue file by it
  (0.8, rule 44's writer table). `pq arrange` moves only row lines and only inside their own package; `--` and
  `hold` are not touched. Covered by `portfolio-queue.tests.ps1` (cases `registry: Set-PqRepoRank ..` and
  `queue-write: arrange ..`).
- Rule 52 (amended in 0.19, S0042): a ticket whose only blocker is a qualified token `Blocker: <repoKey>:<id>` (or
  `Блокер: <repoKey>:<id>`) may stand in `BlockByOtherTask`. The closing gate (`check-block-note.ps1`) accepts the
  qualified token when entering `BlockByOtherTask`; `Get-BlockerLinks` remains local-only so a reader that does not
  know the qualified form ignores it and never mistakes `<id>` for a local id (the ledger suite case `rule 9 and 52`);
  the local picker (`preview.ps1`) holds a `BlockByOtherTask` ticket whose only unverified blocker is a qualified token
  (`blocker-cross-repo`) so it is never released early by a local run; and the portfolio dispatcher (`picker.ps1`,
  `xrepo.ps1`) resolves the qualified token from both the spec file and `statusNote` against `<repoKey>`'s ledger and
  archive and releases the ticket by the blocker's status (`Test-BlockerReleased`).
- S0035 (0.17): provider limit holds carry parsed reset times and do not persist detector matched text (rule 48,
  EVENTS 3.4/3.6); dispatcher waits for primary provider reset when <= 15 min for `In Progress` tickets
  (`dispatch.skip` reason `limitResetNear`, rules 42 and 48).
- S0039 (0.18): a `BlockQuestions` note is the question itself - `check-block-note.ps1` refuses a transition into
  `BlockQuestions` whose `statusNote` carries no literal `Q: ..?` token (rule 7), naming where a non-question
  impediment belongs instead. Rolled out contract-first: catalog rule, `reference/day0-rehearsal.ps1`, the vectors
  and the repository tests moved in the same pass; rows standing in `BlockQuestions` without the token are
  unaffected. The canon's unattended-answer policy moved with it: a researched, ticket-reversible recommendation is
  taken and recorded under `### Assumed (unattended, <date>)` (skills `spec-to-audit`, `spec-quiz --assumed`).
- S0042 (0.19): `BlockByOtherTask` accepts `Blocker: <repoKey>:<id>` (rule 52, above), and `BlockQuestions` accepts a
  literal `DO:` token in `statusNote` (paired with a `- **DO:** <action>` bullet in `### 3.3 Owner inputs (Approval gate)`)
  for an owner action that precedes implementation (device, desk, or an account in an outside console), while
  `BlockNeedUserTest` (rule 8) stays strictly for post-implementation verification of completed, audited work.
- 0.25 (2026-11-13): the queue sync heals a ledger row whose spec file was moved by hand between `paths.specsDir`
  and `paths.specArchiveDir` (rule 68): `Repair-PqTicketFileRefs` in `portfolio/lib/queue-file.ps1`, called by
  `Sync-PqRegisteredQueues` right after the rule 65 registration, rewrites `file` through `update.ps1 -File` only when
  exactly one file of the same name exists in the other directory, and records `ticket.relinked` or `queue.row` kind
  `unrelinked` (EVENTS 3.5 and 3.3). Checked by a direct call on a scratch project; no fast fixture yet.
- 0.26 (2026-11-13): a blocker carries a back-link to every ticket it holds and its status moves release them
  (rule 69). `spec_catalog/block-links.ps1` (`-Link`, `-Release`, `-Check`, `-Sweep [-AllRepos]`, `-DryRun`) is
  called after the write by `update.ps1`, `bulk-update.ps1`, `close.ps1` and `archive.ps1` through
  `_block-links-hook.ps1` (`SZA_BLOCK_LINKS=0` switches the call off); a cross-repository release runs `-Check` in
  the other repository, whose own `update.ps1` moves the ticket. The same edit makes `_blocker-links.ps1` read
  `**Depends on:**` as its line (rule 9). Covered by `tools/tests/block-links.tests.ps1` (6 cases, release tier).
- Read rule by rule against 0.27 on 2026-11-15 (canon ticket S0077, static reading, nothing run): rules 43-45, 52, 54,
  55, 57, 60, 62 (tokens), 63-70 and the amendments to rules 7, 8, 9, 23 and 26 are implemented; rules 41, 42, 46
  (row format), 47, 48, 49, 51, 53, 58, 59 (library only, not wired), 61 and 62 (event data) diverge in part, and
  30 of the 83 catalogued event names have no emitter. The registry row stays `partial 0.27`; each gap is a dated
  exception there with a ticket (S0080 the `$stopPath` defect in the dispatch loop, S0082 rules 41-64 and `EVENTS.md`,
  S0083 the ledger side, S0084 the readers broken by rule 70). Rule 61's concurrent-repository sentence contradicts the
  owner's S0034 decision and the code and is filed as a proposal in the catalog, not changed here.
- 0.27 (2026-11-15): a finished ticket's spec file leaves the working folder with its status (rule 70).
  `Move-SpecToStatusHome` in `spec_catalog/_lib.ps1` moves the spec file and its folder into `paths.specArchiveDir` on
  entry into `Implemented`, `Verified` or `BlockNeedUserTest` and back on reopen; `update.ps1`, `close.ps1` and
  `bulk-update.ps1` call it after the gates, under the ledger lock, and write the new `file` in the same write.
  `archive.ps1` now moves into `paths.specArchiveDir` and leaves a file already there alone. Equal directories, an
  alternate catalog, a collision or a pattern the profile does not admit leave the file in place. Covered by
  `tools/tests/spec-home-move.tests.ps1` (4.97 s, at the 5-second line: run by name).
- 0.28 (2026-11-15): the contract text was brought to what the harness does (README section 9, `EVENTS.md` section 5):
  reserved keys, path kinds, halt modes and 26 event names, the `concurrent` sentence of rule 61, `seconds`,
  `status-drift` -> `statusDrift` in rule 46's outcome table (`ConvertTo-PqPassEndOutcome` in `portfolio/lib/loop.ps1`
  maps it from 2026-11-16, checked by a direct call), and eight readings of the ledger rules. The row stays
  `partial`; its exceptions of 2026-11-15 are closed or narrowed in the registry as the evidence allows.
- 0.29 (2026-11-18): rule 24 states the idle hold. `Test-IdleRunHeld` in `batch/_idle-runs.ps1` is the one test the
  picker (`spec_catalog/spec-next-preflight.ps1`) and the plan-file marker (`spec_catalog/_lib.ps1`) ask: two counted
  unmoved runs hold a ticket, `limit-hit`, `claim-lost-before-launch` and `launch-failed` are stepped over, and a spec
  file written more than 60 seconds after the newest counted run lifts the hold for one pass.
  `spec_catalog/block-links.ps1` keeps a blocker's spec file time when it writes a back-link. Covered by
  `tools/tests/idle-hold.tests.ps1` (8 cases, fast); PQShell's own copy of the walk applies the lift too
  (`portfolio/gui/src/PortfolioState.vb`, CANONR-0197).
- 0.30 (2026-11-18, S0108): a ledger row records how the ticket was born (README section 10, `EVENTS.md` section 6).
  `spec_catalog/insert.ps1` writes the optional field `source` (`owner`, `robot`, `import`, `inbox`, `campaign`), resolved
  by `spec_catalog/_ticket-source.ps1`: its `-Source`, else `import` for the queue sync's own child, else the variable
  `SZA_TICKET_SOURCE` (`batch/run-spec-queue.ps1` sets `robot` for the child of a pass, `portfolio/lib/inbox-ingest.ps1`
  sets `inbox`, the campaign form of `portfolio/spec-draft.ps1` sets `campaign` when none is set), else `owner`.
  `validate.ps1` warns on a value outside the list. The dispatcher does not read the field
  for `ticket.created` yet. Covered by `tools/tests/ticket-source.tests.ps1` and one assertion in
  `taskflow-ledger-conformance.tests.ps1`.
- 0.31 (2026-11-18): the cap on robot-filed tickets (rule 41, `robotDraftCap`) is counted per repository per local day
  from the ledger (README section 11, canon ticket S0109). `Get-PqRobotFiled` in `portfolio/lib/ledger-watch.ps1`
  reads the rows with `source` `robot` created on the day; `Get-PqIntakeCapped` in `portfolio/lib/loop.ps1` gives the
  `Draft` rows past the cap to every rank as excluded, so no worker keeps a count. The notice looks at every enabled
  repository around a pass (`Get-PqRobotLook`, `Request-PqIntakeAnnounce` of the same file, CANONR-0197). Covered by
  the two robot-filed cases of `tools/tests/portfolio-limit-reset.tests.ps1` (fast).
- 0.32 (2026-11-18, S0139): the grade 0-9 and the routes by grade (README section 12, `EVENTS.md` section 8). One parser
  of the line, `spec_catalog/lib/complexity-grade.ps1`, serves the runner (`Get-TicketComplexity`), the dispatcher
  (`Get-PqTicketLevelInfo`) and the regex of both capture tools. `portfolio/lib/agents.ps1` reads `routes`
  (`Get-PqAgentRoute`, `aboveCeiling` in `Select-PqAgent`, the route's model and effort in the pass arguments, claude
  included); `portfolio/lib/rater.ps1` is rule 71 - the raters before the pick and the escalation after a failed pass,
  both writing the header line and `ticket.complexity`, `rater.fail` when no record answers; `registry.ps1` checks
  `routes`, `raters` and `escalateBy`. `portfolio/rate-ticket.ps1` runs the rater by hand and the anchor report. Covered
  by `tools/tests/complexity-grade.tests.ps1` (fast). The live registry carries the routes, the Haiku rater
  and `escalateBy` 2 from 2026-11-18.
- 0.33 (2026-11-18, S0140): the parallel axis (README section 13, `EVENTS.md` section 9). `Get-SzaParallelFlag` reads
  the `**Parallel:**` line; `Get-PqAgentRoute` carries the row's `parallel`; `Get-PqClaudeParallel` applies it to a
  flagged ticket at a build stage and `Get-PqClaudePassArgs` hands the runner `-Parallel`; `run-spec-queue.ps1` appends
  the opt-in with `--append-system-prompt` (`Get-ParallelOptIn`) and keeps Workflow allowed under the context trial;
  `pass.launch` carries `parallel`; `registry.ps1` refuses another value or another agent. Case 10 of
  `complexity-grade.tests.ps1`. The live registry names no `parallel` yet.
- 0.34 (2026-11-18, S0123): `rank.result` `excluded` carries nine counts (README section 14, `EVENTS.md` section 10).
  `dropped`, `settling`, `levelNotAllowed`, `resource` and `deviceLevel` had no writer and are no longer written,
  `Get-PqRank` lost its `-TicketBlocked` parameter (no caller), and `awaits-release` is counted under `awaitsRelease`
  instead of `idleHold` (`portfolio/lib/rank.ps1`). Checked by a direct call of `Get-PqRank`; the three suites that
  assert the count list (`portfolio-queue`, `portfolio-named-start`, `release-wait`) are release tier and were not run.
- 0.35 (2026-11-18, S0130): inside a registered repository the order of tickets is the line order of its rows in
  the portfolio queue file (rules 18 and 44). `spec_catalog/_portfolio-order.ps1` reads those rows without loading a
  portfolio library, and `spec-next-preflight.ps1` ranks them first unless it runs as the dispatcher's picker
  (`SZA_PQ_PICKER=1`), which walks the rows itself; the payload's `order_source` names the file. The repository's
  plan files keep package, status and time, and their line order ranks only the tickets the queue file does not
  name. Covered by `tools/tests/portfolio-order.tests.ps1` (4 cases, fast). The rows of the repository's own file
  stay where they are (rule 15).
- 0.36 (2026-11-18, S0135): the run row no longer carries `built` (rules 23 and 46). The runner no longer reads the
  disclosure sentence; `pq report` counts "closed without a build" from the ticket ledgers against each repository's
  release ledger (`Get-RlClosedSinceBuild`, `Get-PqClosedUnbuilt`; case 11 of `tools/tests/release-ledger.tests.ps1`).
- 0.38 (2026-11-19, owner order): the dispatcher works the root of a blocker chain (rule 52 amended, section 16).
  `Get-PqRank -HeadLift` offers the root in the refused ticket's place through the repository's own picker, so every gate
  of a queue row still applies; `Get-PqLiftTarget` (`portfolio/lib/inbox.ps1`) finds the root with the walk of `pq inbox`;
  the loop, `pq dry-run` and `pq status -Next` pass it, and the printed line, `xrepo.resolve` and `dispatch.pick` name the
  root and the outcome. Checked by `tools/tests/portfolio-blocker-lift.tests.ps1` (7 cases, fast) and a live `pq dry-run`;
  the release-tier rank suites (`portfolio-queue`, `pq-rank-cost`, `portfolio-named-start`) were not run.
- 0.37 (2026-11-19, S0152): one prefix migration per repository (rule 2, section 15). `spec_catalog/rename-prefix.ps1
  -Prefix <SIX> [-DryRun] [-AllRepos]` renames the open tickets inside the ledger lock and lists each old id in
  `formerIds`; the status tool, `close.ps1`, `complete.ps1`, `bulk-update.ps1`, `block-links.ps1` and the dispatcher's
  ledger reader resolve an old id (the resolvers that do not are listed in CANONR-0195). Covered by
  `tools/tests/rename-prefix.tests.ps1` (4 cases, fast). Each repository runs the tool in its own adoption ticket.
- Rule 16 steps 2 and 3 have a caller from 2026-11-18 (canon ticket S0131): `spec_catalog/ship-package.ps1` runs
  `release-queue.ps1 -Ship` for every numbered ready block up to the marker, puts the marker on the next package
  and then runs `archive.ps1` for the `Verified` rows in neither plan file. The release skill calls it in Phase 8
  and `deploy.ps1` calls it for the canon after `publish -State live`. Rows under `--` are not shipped. Covered by
  the `ship-package` case of `tools/tests/ledger-rules.tests.ps1` (release tier, not yet run) and by case 9 of
  `tools/tests/deploy-release-ledger.tests.ps1`.
- 0.42 (2026-11-24, CANONR-0175): rule 18 fixes the eligible set of the ranking - the seven queued statuses, never
  `Implemented`, in every run mode. `spec_catalog/spec-next-preflight.ps1` no longer adds `Implemented` unless it runs as
  the dispatcher's picker, so `/spec-next`, a repository's own runner and `pq` rank one set and agree with the queue
  file. An explicit id (`/spec-all <id>`, an id list given to the runner) does not rank and still works an
  `Implemented` ticket, while `pq start -Ticket` keeps the picker's gates (rule 66) and refuses it; the `Implemented`
  entry of `commands.statusCommands` is read by the explicit path and by `release-plan.ps1` only. The PQShell panel's list of runnable statuses drops `Implemented` too (source edit, not
  compiled). Covered by `tools/tests/picker-eligibility.tests.ps1` (5 cases, fast).
- 0.43 (2026-11-24, CANONR-0176): rule 67, the hold of a ticket that waits for the release, is withdrawn and keeps its
  number - after 0.42 no ranking offers an `Implemented` ticket, so nothing was left to hold. `batch/_release-wait.ps1`
  and its suite `tools/tests/release-wait.tests.ps1` are deleted; `spec-next-preflight.ps1` no longer names the reason
  `awaits-release`; `run-spec-queue.ps1` no longer writes the run-row field `awaitsRelease` and takes no code-tree stamp
  after a pass; `_idle-runs.ps1` no longer reads it; `portfolio/lib/rank.ps1` no longer writes the `excluded` count
  `awaitsRelease` (eight counts, `EVENTS.md` section 11). The idle hold of rule 24 is unchanged. Checked by
  `picker-eligibility.tests.ps1` and `idle-hold.tests.ps1` (fast), a dry run of the runner and a direct call of
  `Get-PqRank` (8 checks, 4 of them fail against the previous `rank.ps1`); `portfolio-queue.tests.ps1` was edited and
  not run (release tier).
- 0.44 (2026-11-25, CANONR-0198): the canon's proposal accepted as filed - ten places of the text brought to the shipped
  harness, a neutral end of a pass escalates nothing (the code gap is CANONR-0194), and the reference R0 drops
  `Implemented`; no harness code moved. The catalog's day-0 rehearsal ran against this tree (exit 0, one GAP, G11).
