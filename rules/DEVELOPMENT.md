# Development - the portable engineering discipline

The code-level rules that hold across every project, extracted from the most mature codebase in the
portfolio (`FastMediaSorter_mob_v2`, Android/Kotlin) and phrased so they transfer to a Windows desktop
app or a Go tool. Platform-specific tooling is marked *(Android reference)*; the principle above it is
universal. Reconciled against the portfolio; per-project divergences live in `contrib/`, not here.

## 1. Layered architecture

- One direction of dependency: **presentation -> application/domain -> data**. In the Android reference
  this is `UI -> ViewModel -> UseCase -> Repository -> DataSource`.
- **The UI layer holds zero business logic.** A view/activity/page reacts and delegates; decisions live
  one layer down. When a UI file grows logic, extract it to a named helper/manager, not into the view.
- I/O sits at the data boundary (`withContext(Dispatchers.IO)` at the repository/datasource edge in the
  Android reference), never buried in domain logic or pushed onto the caller.

## 2. Naming by role

- Names carry the role as a suffix so grep and the mental model agree: `VerbNounUseCase`,
  `NounRepository`, `NounViewModel`, `NounVerbManager` *(Android reference)*. Any project: a type's name
  says what layer it lives in.
- Files and docs use a stable *type prefix/suffix* that a glob can find (see REPOSITORY_LAYOUT docs
  taxonomy).

## 3. Size & decomposition

- **File-size ceiling** (Android reference: 1500 LOC). Past it, extract cohesive logic into a
  `helpers/*Manager` sibling rather than growing one file. Measure honestly - count real lines, don't
  eyeball.
- Back up any large file (Android reference: >500 LOC) to a scratch copy before a risky edit.
- Before a script edits more than 3 files, copy every target to `temp/<ticket>/`, preserving relative paths.
  Check the diff or syntax immediately afterward. If the script damaged files, restore them from your own
  copies without asking the owner. Never use `git restore`, `git checkout` or `BlockQuestions` for recovery.

## 4. Comments & logging

- **Comments explain WHY, not WHAT.** English only. Only non-obvious logic, edge cases, workarounds,
  invariants. Never restate the adjacent line; remove stale comments in code you touch. Existing
  comments/KDoc are requirements - don't silently override them.
- **One logging abstraction per project**, never the raw platform logger. Android reference: `Timber`,
  and `android.util.Log`/`System.out` are banned. Real errors log at error level; expected fallbacks
  at info - don't cry-wolf at error for a normal fallback.
- **Script/console output is English**, like all code, logs, and commits - including build/release
  scripts only the owner runs (owner decision 2026-07-23). Chat follows the owner's language; script
  output does not.

## 5. Evidence discipline (the flagship rule)

- **No completion claim without fresh evidence.** Before saying anything is done / fixed / passing, run
  the command that proves it, read its exit code and output, and cite that. Red-flag words - "should",
  "probably", "seems", "looks fixed" - mean: stop and run the check first.
- The full rule, the evidence ladder, and the test tiers have one home:
  [TESTING_AND_QA.md](TESTING_AND_QA.md) §1-3.

## 6. Validation ladder

Pick the cheapest evidence rung that matches the risk. The ladder itself (docs -> script -> build ->
compile-only -> targeted tests -> minified release variant -> device) lives in
[TESTING_AND_QA.md](TESTING_AND_QA.md) §2 - one home, no drift.

## 7. Research order - index before grep

- Look things up in this order: the project's operations index -> the class/feature catalog -> domain
  docs -> the implementation. Never guess a path.
- **Query the generated catalog before a global grep** *(Android reference: `dev/CATALOG/scripts/query.ps1`
  before `Grep`/`Glob`)*. Any project with a generated index consults it first; the index is
  regenerated, not hand-edited or committed.

## 8. Ticket / spec lifecycle

- Every non-trivial change is a ticket with an explicit lifecycle (Android reference: `Sxxxx` specs,
  `Draft -> Approved -> Tactical -> In Progress -> Implemented -> Verified`, managed only through the
  `scripts/spec_catalog/` CLI - never hand-edit the journal). A project without that CLI stands the ledger
  up on day 0 with the harness scaffold ([task-flow-init](../skills/task-flow-init/SKILL.md)) instead of
  keeping a scheme of its own; an existing repository's own scheme survives only as a **dated exception**
  in the shared contracts registry ([CONTRACTS.md](CONTRACTS.md) §4). The discipline is the same
  everywhere: one authoritative ticket record, mutated through its tool, status synced into the file.
- **What the tools do with a ticket is written beside the tools, not here.** The lines the status tools
  write, the plan and portfolio-queue projection, who releases a waiting ticket, the spec file's move and the
  runner's reading of the Complexity line are in [SCHEMA.md](../tools/harness/spec_catalog/SCHEMA.md)
  (contract `TASK-FLOW`); this section keeps what an author decides. The line order and the holds of a
  queue file are the owner's: a session does not rearrange them. When a tool reports a failed projection,
  say so and repair it with `pq sync -Path <project>`; never claim that an unregistered or unreachable
  project is synchronized.
- **Out-of-scope findings are parked, not fixed inline** when they are unrelated, non-trivial, and need
  their own research: dedup by symptom first, capture the symptom/evidence in a fresh draft ticket,
  report it, and resume the original task. Never switch the active ticket for a parked finding. Trivial
  in-scope fixes are done on the spot.
- **`BlockNeedUserTest` is for a device or GUI step only the owner can perform after implementation and
  audit**. Write `**Device check:**` with the step and why no project command covers it on the same line.
  What a test device the agent can drive or an elevation without a UAC prompt covers is not an owner step,
  before implementation or after it (owner order of 2026-12-16).
  When the only remaining check is a project command deferred by the 5 s limit, set `Implemented` and name
  it on a `**Release gate:** <suite or command>` line. A temporary debug probe may be bound to the owner-test
  status: a probe log line exists in code *iff* the ticket sits in that
  status - inserted at the changed-flow entry before the test build, deleted the moment the ticket leaves it,
  and never present in a permanent or shipped log (a fail-closed gate keeps ticket ids out of permanent logs).
  The probe cannot ship, because its lifetime is the status, not the developer's memory. An owner action on a
  device, at the desk, or in an outside console account that must happen **before** implementation can proceed
  is not `BlockNeedUserTest`: record `- **DO:** <action>` under `### 3.3 Owner inputs (Approval gate)` and park
  the ticket in `BlockQuestions` with `DO: <action>` in `statusNote`, where `/sq` (`spec-quiz`) shows the `DO:`
  line and takes the result as the owner input. A question only the owner can answer parks the ticket in
  `BlockQuestions` too, with a literal `Q: ..?` token in `statusNote`.
- **A deferred lockstep deploy step is an owned open item, never only a note.** A step that must happen
  together with a push (a Pages source switch, a migration, a server setting) and is not executed with it
  becomes its own ticket, or a `DO:` line that keeps this one open. A "deploy note, not executed" inside a
  ticket that gets closed is owned by nobody.
- **Cross-repository waits inside the portfolio use `BlockByOtherTask`, never `BlockExternal`.** When a ticket
  waits on work in another registered repository (the canon included), file the needed ticket there with
  `spec-draft.ps1 -Project <key>`, write `Blocker: <key>:<id>` in `statusNote` (or bare on a line of its own
  under `### 3.3 Owner inputs (Approval gate)` of the spec file), and set
  `BlockByOtherTask`. `BlockExternal` is reserved for parties outside the portfolio (vendors, upstream
  maintainers, store reviews, hardware shipment).
- **Ask the ticket program, do not read the ledgers.** Where `pqtickets` is installed, search, dependency chain
  and "what now" come from `search`, `chain` and `now`; status and capture commands stay as they are. No
  answer: ledgers and ticket files as before.
- **A session never frees a waiting ticket by hand.** The status tools write the back-links into the blocker's
  spec and return a waiting ticket to work when its blockers are released (`TASK-FLOW` rule 69); a session
  neither edits a `Blocks:` line nor moves the waiting ticket itself. When a dependency ends for a reason no
  status shows, the session that knows it removes the `Blocker:` token from the waiting ticket and runs
  `block-links.ps1 -Check` for it.
- **Where a machine must know direction, require a literal token - never infer it from prose.** A ticket's
  "related tickets" prose names blockers, successors, consumers and neighbours in the same breath, and it
  is equally happy to *deny* a relationship: measured on the reference corpus, **98 spec files yield a
  ticket id in that section against 15 that carry a real directional line**, and of the 20 lines there
  containing the word "blocks", most use it to deny one - "does not block", "no blocking dependency",
  "dependency lifted". A scraper reading ids out of that prose makes a producer look blocked by its own
  consumers, and reading direction out of the surrounding words gets it backwards more often than not. So:
  an id in prose is a mention, an id in a literal token is a claim. Two tokens, one shape - one naming what
  blocks this ticket (`Blocker: Sxxxx` locally or `Blocker: <repoKey>:<id>` across repositories), one naming
  the ticket that inherited an unanswered question (`Carrier: Sxxxx`).
- **Closing a ticket requires every open question to be answered or explicitly handed to a named
  successor.** Measured 2026-08-13 on the reference corpus: **134 of 1 506 closed specs carried at least
  one still-open research item, 372 items in all - 8.9% of every closure.** A closed ticket leaves the
  queue and takes its unanswered question with it: nothing breaks, nothing fails, the question is simply
  gone. The successor is an ordinary ticket, so it reappears in the queue on its own - which is why no
  separate registry of unanswered questions is needed, and why any such registry would be a second source
  of truth. **The two tokens need not be enforced alike, and where they are not, say so:** a
  carried-question token can be a hard gate at write time (the closure is refused) while a blocker token is
  only a soft exclusion at selection time (nothing refuses the write; the ticket is merely skipped when the
  queue picks work automatically). That asymmetry is a legitimate design - the costs differ - but a rules
  file claiming both are gated states something false about its own repository.
- **Gate the transition, not the state**, and only on an actual change - re-writing a record that is
  already closed must not re-run the gate. Do **not** gate the archive transition: it closes a ticket that
  already passed the gate, and blocking cleanup makes tidying harder than leaving the mess. An unfilled
  template placeholder counts as unanswered - a spec still carrying the template's literal open/resolved
  line has resolved nothing, and treating the placeholder as absent lets a whole class through.
- **Wire a closing gate into every mutator that can close, and verify which path is actually used.** A gate
  wired into one of several equivalent paths guards the path used least: in the reference case it sat on
  the general update command while the canonical closure path went through a different script that enforced
  nothing, and it sat in that state for weeks and almost never fired. Related, and the same class of silent
  miss: **locate a document section by its heading text, never by its number** - numbers shift when a
  template gains a section, and the gate then reads the wrong part of every older file while its verdict
  stays green.
- **A ticket declares how hard its own work is, in one header line:**
  `**Complexity:** <grade> - <one-line reason>`, the grade from 0 (the easiest) to 100 (the hardest) in two or
  three digits (`07`, `55`, `100`); one digit `d` is the old scale, read as `d*10+5`, never written.
  It is written by whoever approves the ticket or returns it to the queue, in the same edit that writes its
  verification level where the repository keeps one (`**Verify:**`). The grade is read from three axes and
  takes the highest: breadth (files, modules, repositories, surfaces), unknowns (research and decisions still
  open) and the cost of an error (a shared contract, a release, a migration, concurrency or lifecycle, a step
  that cannot be undone). Its band is the level the older words name: 0-39 `light` - the fix is known and
  local, nothing is left to decide; 40-69 `medium` - a bounded change inside one feature or layer, whose
  approach is visible in the neighbouring code; 70-100 `hard` - the work contains a decision (a new subsystem,
  a change across layers or modules, lifecycle, concurrency, persistence or a migration, a harness or canon
  mechanism, or a question research has left open). A line that still names a word is valid and reads as 15,
  50 or 80. The portfolio routes by it and rates an ungraded ticket first (`TASK-FLOW` rules 42, 51, 71). In
  doubt, the higher grade. It is never an estimate: no hours, no line count, no cost.
- **The owner's grade is pinned:** `**Complexity:** 75 pinned - <reason>`. No tool rewrites a pinned line - not
  the rater, not the escalation after a failed pass - and a pass that disagrees says so in its report instead.
- **Two checkpoints, and the capture default does not survive the first.** A captured ticket arrives reading
  `**Complexity:** medium - not assessed at capture`. Before `Draft -> Approved` - the spec pass - the
  author reads the grade against what the research found and rewrites the Complexity line even when the
  grade stands (`<grade> - assessed at the spec pass: <what was found>`), because an untouched default
  cannot be told apart from a confirmed one. Before `Tactical` - the plan pass - the author reads the grade
  against the plan (files touched, decisions found, risks) and rewrites the Complexity line only when the
  plan disagrees: `<new> - revised from <old>: <what was found>`. The owner overrules by editing the line,
  and pins it to keep it.

## 9. Dead-weight & AI-tell hygiene

- **Delete orphaned code, resources, and keys in the same change** that makes them dead; verify on the
  release/target variant.
- **Block the machine-generated smells** (Android reference gate: `assert-neuroslop.ps1`): trivial
  comments that restate code; broad/empty `catch` with no recovery, safe default, or correctly-levelled
  log; hardcoded hex colors in layouts (use a theme attr / named color); lifecycle-unsafe async
  collection; global/ambient coroutine scopes; non-abstraction logging; shipped runtime stubs
  (`TODO()`/`NotImplementedError`); typographic long dashes in code.
- **When a defect type recurs, promote it to a mechanical gate** (a checked-in `assert-*` script or test)
  rather than re-catching it by eye. Recurring review finding -> gate.
- **A gate may carry a scoped allowlist for a legitimate exception** rather than being dropped or made
  blanket. Encode the one place the rule does not apply *inside the gate* - e.g. a typography drift-guard
  that bans em-dashes in generated output except inside a `<title>` literal (conventional book typography) -
  so the exception is explicit and the rule still holds everywhere else.

## 10. Multi-agent & filesystem safety

- **No root writes.** All scratch, logs, artifacts, and backups go under a `temp/` tree, organized by
  ticket (`temp/<ticket>/`, or `temp/scratch/` when none).
- **On Windows, the artifact path length is a correctness constraint, not just tidiness.** A deep
  per-session temp dir can push a working file past `MAX_PATH` (260 chars) and **silently** break a
  path-sensitive subprocess (OCR, a packager) - which then looks like a quality bug, not a path bug. Prefer
  the repo's short `temp/` over a deep system temp path for anything a child process reads.
- **A non-ASCII user profile breaks native helpers that use the ANSI APIs** (an OCR engine, a packager).
  Stage their inputs under a root that has an ASCII form (a short temp, `%PUBLIC%`, `%ProgramData%`, the
  exe's own directory), or skip the step and name the folders that did not qualify.
- **Concurrent starts, and a rename over a file another instance is reading, fail with "Access is denied"
  on Windows.** Retry a bounded number of times or serialise; do not assume the rename is atomic.
- **`./...`-style tool globs walk the gitignored `temp/`** and fail on snapshots other sessions left there
  while a clean checkout is green. Exclude `temp/` from every tool glob.
- **Serialize expensive shared operations** when several agents may run at once: an advisory build lock
  so two builds never overlap, a code lock before a multi-file edit *(Android reference:
  `temp/BUILD.LOCK` / `temp/CODE.LOCK`)*. The rest of this section is what that lock grows into once
  several agents actually contend for it - the refuse-shape below is the one it must *not* keep.
- **A lock is a (kind, domain) pair, and the domain is DERIVED from the changed set, never declared by the
  caller.** One global word per lock kind serializes agents that never touch the same thing - a watch-module
  edit against a phone-module edit, or either against a repo-scripts edit. Split each kind by domain, keep
  the path-to-domain table in exactly one place, and map the caller's file set through it; a caller allowed
  to declare its own domain will eventually declare the wrong one. Three rules stop the split from becoming
  a deadlock generator: a set that does not decompose - a build file, a path the table does not know, or no
  file set at all - takes the **full** set, because over-protection is the safe direction to be wrong; a
  multi-domain set is taken **all at once, in the table's canonical order, all-or-nothing**, releasing
  everything it had taken if it cannot complete, since holding half a set in a hand-picked order is exactly
  what turns a split into a deadlock; and a lock file written before the split is honoured as holding
  *every* domain of its kind until its owner releases it. Measured after splitting one build lock per
  module: two module checks that used to serialise ran together in 12 s, with no queue wait and no cache
  contention.
- **An edit lock and a build lock over the same sources are ordered, not independent:** the edit queues
  behind another session's running build that compiles it, a starting build waits (bounded) for edits
  already in flight, and a failed build reports the edits made during it - lockless ones included.
- **Abandoning a queued intent obliges you to withdraw your own ticket.** Nothing else will: the eviction
  sweep judges the owning *session*, that session is alive, and it was the *intent* that died - so the
  ticket sits at the head while every sibling waits behind it. This fires when the operator switches the
  agent to other work, when a wait is interrupted, or when a phase collapses mid-queue. Exactly one half of
  it self-heals: a head that was *granted* its turn and did not take it inside the reservation window is
  dropped by the sweep, because after that window it holds no privilege anyway and leaving it there tells
  every remaining waiter "your turn" at once. A ticket that was never granted a turn is never removed by
  age, so withdrawal stays mandatory.
- **A busy lock queues the caller; it does not refuse them.** Refusal makes the loser retry on its own
  schedule, which is a busy-wait dressed as a rule. A queue gives an order, and the order is what makes
  several agents fair to each other.
- **The waiter needs a distinct exit code meaning "queued, not yours yet"**, separate from both success
  and failure. Success and "you are third in line" are different instructions to the caller, and one code
  cannot carry both.
- **Queued is not idle - and this is the half no script can enforce.** State explicitly what a queued
  agent should do: the work that needs no lock - reading, research, specs, catalog, documentation, log
  analysis. Without that sentence the queue merely relocates the stall.
- **Take the lock immediately before the edit and release it right after - never for a whole task.**
  Everyone behind you waits for as long as you hold it. The observed failure that produced this rule: one
  lock held for **479 seconds** across an entire implementation phase.
- **The turn is decided by ticket identity, never by session identity.** A caller holding no ticket must
  never be granted the turn just because the ticket at the head happens to belong to its own session.
- **Reserve the turn for the queue head for a bounded window.** When the lock frees, the head gets a grace
  period before anyone else may take it; once that window lapses, the next live waiter proceeds. Different
  lock kinds get different windows - the shape is the rule, the constants are per project.
- **Judge staleness by liveness, not by a clock - and pick the liveness signal per lock kind.** A build
  lock is held by a process, so process liveness answers it, and it must defend against PID reuse by
  comparing the holder's process start time as well. An edit lock is held by a *session*, which is not a
  process, so it needs a session heartbeat: a live owner keeps its lock however long the edit legitimately
  takes.
- **A queue ticket is evicted by liveness OR by an absolute ceiling, whichever fires first** - and
  **"cannot determine liveness" is never grounds for eviction**, only the ceiling may still remove such a
  ticket. Liveness alone leaks a ticket whose owner died in a way nothing observed; a ceiling alone evicts
  a slow but live worker; and treating unknown as dead evicts live waiters, which is what destroys trust
  in a queue fastest.
- **Check the environment before taking the lock, never after.** A broken toolchain must fail before the
  caller takes a place in the queue - otherwise a run that could never have succeeded blocks everyone
  behind it for its full timeout.
- **A background waiter reports its verdict in a marker file, never in its exit code.** A backgrounded
  task's exit code is the exit of the last command in its launch line, and it has already turned a refused
  build into an apparently green one. Write the marker with write-then-rename so a reader never catches a
  half-written verdict, and give the marker a closed set of outcome values that the reader can branch on
  exhaustively.
- **A re-entrant call is recognised and returns success without queueing.** A session or process that
  already holds the lock must not queue behind itself - that is a self-deadlock with a timeout attached.
- **In a multi-worktree checkout, resolve the lock path from the shared git directory**, so every linked
  worktree contends for one lock rather than holding one each. A per-worktree lock serializes nothing,
  silently.
- **Taking a lock or a lease is a tool call of its own.** Never chain it with `;`, `&&` or a pipe to the
  edit it guards, and never send it in the same parallel message as that edit - a refusal does not stop the
  rest of the line or the batch. In a multi-line batch a refused acquisition stops the batch, and a waiter's
  "your turn" is not the lock: acquire it.
- **Locks do not see every lost update.** Draft-then-copy-back reverts a sibling's edit, so copy back only
  files you created; a write tool reporting "updated" where you expected "created" has overwritten someone
  else's file; a compile does not prove that a shared-file entry survived - re-run the gate that reads it.
- **Never stop processes by image name** - keep the PID from the start call. Judge a quiet agent's
  liveness by its artifacts' modification times, not by its silence.
- **Fix the project's own scripts** when they are buggy or insufficient - don't work around them.

## 11. Phase-boundary audits

- In any multi-phase task, **audit the phase just finished before starting the next**, at the cheapest
  evidence rung that matches the risk. Catching a defect at the next phase boundary costs one phase of
  rework; catching it at the end costs every intervening phase. Tag findings by severity
  (crash/data-loss -> race/main-thread-IO -> hot-path waste -> style) and fix the serious ones with
  matching evidence, not opinion.
- **A tree too large for one pass is audited as a campaign**, not a long session - sliced by risk, coverage
  proven by a script, defect classes swept tree-wide, changed files re-audited. The method is the
  `spec-to-audit` skill's `references/audit-campaign.md`.

## 12. Multi-edition parity (a product shipped in more than one codebase)

When the same product ships as two editions built from independent source trees (see
[PLATFORM_OVERLAYS.md](PLATFORM_OVERLAYS.md) "Editions") - e.g. a Go desktop app and a JS browser
extension - logic is hand-ported and drifts silently. Guard it:

- **One parity doc is the source of truth** (`docs/PARITY.md`): the port map (which module mirrors which),
  the **value invariants** that must match number-for-number (palettes, reflow/OCR constants, defaults), and
  the **intentional** differences that must not be "fixed".
- **Two gates, not one.** A *value* gate proves the invariants still match across editions (a checked-in
  test that reads both sides). A *structural* drift gate flags when one side of a paired capability changed
  and the other did not (a diff-aware script over the change set) - advisory locally, blocking in CI.
- **Update the parity doc in the same change** that alters a shared invariant. Touching it is the escape
  hatch that tells the drift gate "parity was considered" - which is exactly what an intentional divergence
  needs anyway.
- **When an installer and the program must write the same registration, make the first a test fixture of
  the second:** parse the installer source, run the real writer into a scratch location, and compare both
  directions (key, value name, type, data). Mark what you write and remove only what carries your mark -
  never recognise your own entries by their content.

## 13. Single-source multi-target (the compiler is the parity gate)

When **one source tree** compiles into more than one artifact for different runtimes/toolchains (a
**dual-runtime build variant** - see [PLATFORM_OVERLAYS.md](PLATFORM_OVERLAYS.md) "Co-shipping shapes",
reference: `FastMediaSorter_Lite`'s `net10` + `net48` exes), parity is enforced at **compile time**, not by
a `docs/PARITY.md` + drift script (that is §12, for *independent* codebases). Divergences live behind
compile-time seams (`#If NETFRAMEWORK` / an equivalent constant), and a shared-source change that breaks the
other target **fails the build** - the good case. Two traps this model has that a parity doc does not:

- **The seam constant may be defined by hand.** If one toolchain does not define the constant implicitly
  (an old-style project vs an SDK-style one), it is set explicitly in *both* build configs. Delete or typo
  it and every seam silently compiles the wrong branch - no error, just the wrong code path in that
  artifact. Treat the constant definition as load-bearing.
- **A globbed project and an explicit-file-list project silently disagree on a new file.** When one project
  globs its sources (`..\**\*.vb`) and the other carries an explicit compile list, a new file is picked up
  only by the glob; a file nothing references yet is **silently absent** from the other artifact until added
  to the list by hand. Add the file to the explicit list in the *same* change - and know that a *referenced*
  new symbol fails that build loudly (the safe case), while an unreferenced one hides.

## 14. Runtime-migration compatibility pins

Porting a UI/behaviour-tuned app to a newer runtime silently flips the new runtime's **defaults**, each an
invisible regression. Before shipping a migration, enumerate the changed defaults and pin the ones the app
depended on back to the reference build's behaviour (reference: `FastMediaSorter_Lite` net48 -> net10):

- **DPI / scaling** - a modern runtime may default to a DPI-awareness mode the old one never had; a
  pixel-tuned layout shifts. Pin the reference mode until the layout is re-tested at each scale.
- **Culture / collation** - .NET 5+ uses ICU where .NET Framework used NLS, so string sorting changes
  order; pin `System.Globalization.UseNls=true` (or the platform equivalent) if sort order is user-visible.
- **Default font**, default control styles, and **single-file publish emptying `Assembly.Location`** (which
  breaks loaders that read it) are the same class of trap.

The rule: a runtime migration is not "recompile and ship" - it is "recompile, diff the runtime's default
behaviours, pin the ones that matter, re-test the visible surface". Each unpinned default is a quality bug
that looks like a code bug.

## 15. Gate & closure mechanics

The machinery that makes the hygiene rules (§9) and the parity gates (§12) run cheaply and repeatably.

- **Ratchet baselines - fail on net-new only.** A gate records the current count of a finding and fails
  the build only when a change *adds* to it, so existing debt is frozen and paid down monotonically without
  a big-bang cleanup. A hand-edited baseline is ignored; regenerate it through the gate. **A baseline
  shrinks in both directions:** an entry whose finding is gone also fails until its line is deleted, so a
  fix is never left uncounted.
- **A gate's reach is a claim, so prove it against the tree.** A gate declares the source roots it reads and
  a check proves that list equals the project's real source roots - every variant, flavor and module -
  because a gate that reads `main` only is silent about the rest while its registry says "held" (measured:
  460 files outside `main` audited by hand and read by no gate). A new matcher ships with a fixture for each
  code shape it claims to read, in both directions. A ratchet freezes what it counted and cures nothing, so
  a periodic whole-tree read is the only thing that looks at baselined debt. A check or lint category
  switched off for a whole module carries a dated reason beside the switch (one such switch hid 24 real
  errors for months).
- **Batch the fast gates into one process.** Running each `assert-*` check as its own script spawn is slow;
  a single batch runner (reference: a `fast-gates` command) executes the cheap gates
  (smells + deprecated-API + listener-symmetry + flavor-isolation + log-hygiene) in one pass.
- **Cache the expensive gate's CLEAN verdict, keyed on a fingerprint of exactly what it analysed.** In
  the reference project a single static-analysis gate was **86% of all gate wall time**, and most of its
  runs re-proved an unchanged tree. Hash every input the gate really reads - sources, its config, its
  baseline - and on a matching fingerprint print PASS without starting the build tool and without
  queueing for the build lock. Three constraints keep it honest rather than merely clever: cache only
  the *clean-everywhere* verdict, because that answer holds for whatever scope a later caller asks for
  while a scoped pass says nothing about the next caller's files; **never cache a failure**; and expire
  the entry on age as well as on fingerprint, so a cached verdict cannot outlive the reasoning behind
  it. Ship a `-NoCache` switch and take it on the release and CI paths.
- **A gate's measured duration is scheduling cost, not compute cost, unless you say which.** A timer
  started before the child process includes the wait for the serialisation lock. The same reference gate
  averaged 152 s over ~950 recorded runs and **25 s** when measured directly on a warm daemon with its
  configuration cache reused. Both figures are true and they answer different questions - quoting the
  wrong one is how a gate takes the blame for a queue, and how a useful gate gets deleted.
- **Diff-scope the gate on a dirty tree.** To close one change amid other tickets' WIP, a scoped mode fails
  only on findings *in the changed file(s)* and downgrades the project-wide count-ratchets to advisory - so
  a clean change closes without tripping on unrelated in-flight work. The full-project strict gate still
  runs for release/CI.
- **Place a gate by its subject: per-change closure, or release-scope batch.** A check whose subject is the
  whole tree or a shipped artifact does not belong in the per-change closure. Applied to one changed file it
  cannot attribute its finding to that change, so it either fails on another session's work in flight or is
  demoted to advisory and stops meaning anything - measured in the reference project, three such gates
  produced **68 of the 191 red lines across 53 batch runs**, and one of them spent **33 minutes of closure
  time in a month to report one finding**. Move it to the **release scope** (a pre-release sweep) when all
  four hold: between releases the defect cannot reach a user; the subject is the tree or a shipped artifact,
  not the changed file; the finding names its own location, so no attribution is needed; and batch fixing
  costs no more than per-change fixing. Keep it **per-change** when any one holds: later work builds on the
  defect (compilation, resource linking, a migration, a cross-module contract); the evidence exists only at
  the moment of the change (the author's intent, a ticket state a probe is bound to); or agents read the
  artifact between releases, where staleness poisons decisions. Per-change placement does not lift the 5 s
  line: a per-change gate that takes longer than 5 seconds is not run after an edit - it is written into the
  ticket as a `RELEASE` item naming the command, and the declared compile-only run of an unattended pass is
  the only exception ([TESTING_AND_QA.md](TESTING_AND_QA.md) §2). Two corollaries. A relocation is **a script
  with an exit code**, never a line of prose - gated rules hold at ~99% and prose rules at 1-8%, so moving a
  rule in prose changes its force rather than its stage. And **age is not the test**: "we were burned by this
  long ago" describes no gate in a repo whose gates are all months old. A new gate names its scope class at
  birth; unnamed means per-change, which is how the imbalance builds. A project with no release boundary - a
  continuously published library or site - substitutes "CI-only" for the release scope and applies the same
  four-part test.
- **One closure facade, not N rituals.** Mechanical closure (dev-log + index/catalog sync + gates) runs as
  a single command (reference: a `post-change` facade), so "I changed a file, now what" has one answer and
  no step is forgotten. **A gate is wired only when its label appears in that facade's printed gate
  list** - wiring it into a fast batch alone is not wiring it into the closure - and before adding one,
  check that an umbrella gate does not already run it.
- **A closure that prints a fix command and then fails is a ritual.** When the repair is deterministic and
  local (regenerate a derived file, register a new file) the closure performs it and says `REPAIRED`, while
  staying a pure check on the release path. A cached verdict's fingerprint covers everything the gate loads,
  including the libraries it dot-sources - else an edit to a library replays a stale PASS.
- **Report what ran with its exit code; anything not named was not run.** Keep skipped release rungs in the ticket audit.
- **The closure RUNS the ladder's rung when it fits the 5 s line, and RECORDS it when it does not.** When a
  change set carries an artifact class whose only proof is a link, render or compile step that nothing else
  performs, the facade runs that step, selected by artifact class, when the step takes 5 seconds or less. A
  slower step is not run after the change: it is written into the ticket as a `RELEASE` item naming the
  command, and the declared compile-only run of an unattended pass is the only per-change exception
  ([TESTING_AND_QA.md](TESTING_AND_QA.md) §2). A rung that is neither run nor recorded is a request, and a
  request is an ungated rule. In the reference project nothing in the facade linked resources, and the
  compile-only check compiles code without linking any - so a broken layout closed **green** and its ticket
  reached "install this and test it" without the thing to be installed ever having been built.
- **A project override that NARROWS a shipped default disables the mechanism, silently.** Where a
  shared layer merges a project's config over its own defaults, the two directions are not
  symmetrical: widening a list adds cases the mechanism then handles, while **narrowing one removes
  cases it was counting on** - and the mechanism cannot tell a deliberate exclusion from an
  out-of-date copy of the list. Nothing goes red, because a shorter list is a perfectly valid list.
  Measured in the reference project: a profile declared two of the six outcomes the shared library
  counts as "this run made no progress", and **52 of 54** stalled runs carried one of the four it had
  left out - so the idle counter never advanced, the loop-breaker never tripped, and the queue
  re-issued the same ticket **five times in a row**, another four times, and eight more tickets three
  times each. The remedy is cheap and belongs to the shipped side: enumerate the values the default
  carries, and have the merge **say what an override dropped** rather than accept it in silence. On
  the consuming side, a narrowing override carries a recorded reason or it is a bug waiting for a
  quiet week.
- **Reachable exit codes (PowerShell).** Under `$ErrorActionPreference = 'Stop'` a bare `Write-Error`
  throws, so any `exit N` after it never runs and the process reports 1 while the message still prints
  (which is why it survives review). Write `Write-Error $msg -ErrorAction Continue` before `exit N`, and
  list the codes a script returns in its header. Gate it (an `assert-exit-contract` check) since the whole
  portfolio is PowerShell-driven. A script that needs PowerShell 7 declares it and exits 2 under 5.1.
- **Code that runs only after the one-way trigger cannot be rehearsed, so parse-check it in the
  pre-flight** - a release workflow's `run:` blocks above all: extract each `pwsh` step and run the language
  parser over it. In PowerShell write `${name}:` whenever a variable is followed by a colon in a string; a
  bare `$name:` reads as a scope qualifier and failed a tagged release run.

## 16. Native-binary release hardening (Go / desktop reference)

Portable gotchas for *shipping* a compiled native binary to end users, not just building it:

- **Do not strip symbols to shrink the binary.** For Go on Windows, `-s -w` correlates with higher
  AV / SmartScreen heuristic false-positive rates; a false malware flag is a real distribution defect. Build
  with `-trimpath` (reproducible paths) and `CGO_ENABLED=0` (static, no runtime DLL to ship) and **keep the
  symbols**.
- **Stamp identity into the binary, not only the asset name.** Embed the version + an app manifest (Go
  reference: `goversioninfo` writing a PE `VS_VERSIONINFO` + `resource.syso`; the manifest sets
  `requestedExecutionLevel` - `asInvoker` unless a command genuinely needs elevation - and `longPathAware`).
- **Pin the tools, and pin the architecture.** A tool another repo may also install is invoked by pinned
  version (`go run module@vX.Y.Z`), never from the shared PATH copy, and arch-sensitive flags are passed
  explicitly rather than inherited from `GOARCH`. Gate tools - linter, spell-checker - are pinned too, or a
  verdict depends on the day they were installed. A 32-bit toolchain's 2 GB address space turns a large test
  into a flaky out-of-memory; pin the arch the test runs under.
- **A build step that can silently fall back succeeds with the wrong artifact** - a missing localization
  file, an unpinned extension, a flag the script forgot. The gate inspects the artifact itself: the MSI
  tables, the binary's embedded build info and version resource, the package payload. Delete the previous
  output first, so a missing result reads as "not verified", never as the last run's.
- **Multi-module repo cache key.** When a repo has several `go.mod`, list *every* `go.sum` in the CI
  cache-dependency path, or the key falls back to the root module and silently misses on every run.

## 17. Backward compatibility with shipped versions and builds

The owner's order of 2026-12-23, binding every project: a new version or build stays compatible with **every**
earlier one that reached a user or a device - store, test track, sideload or the owner's own machines.

- **What keeps working:** data, settings, databases and caches an older build wrote (upgraded in place, no
  reset, no re-entry); files it exported or backed up; the network protocol and API **in both directions** while
  an older peer can still be running; CLI commands, flags, exit codes and JSON fields; deep links, URLs and
  public identifiers; pairings, grants and permissions.
- **Add, do not reshape.** A new field is optional with a written default. A rename or format change ships a
  migration that reads every earlier shape, not only the last one - a user may skip any number of versions.
- **Prove it at the change.** A change to a stored or exchanged shape states what the oldest shipped build's
  data or peer does with it, and carries a check against the old shape (slower than 5 s: a `RELEASE` item).
- **A break is the owner's decision alone.** An agent that cannot keep compatibility asks before building the
  break. An approved break is recorded dated in the ticket, and the old shape is refused with one clear message,
  never a crash or silent loss.

Shapes shared between products are contracts and also follow [CONTRACTS.md](CONTRACTS.md) §5.

See also: [AI_USAGE.md](AI_USAGE.md) for how an agent should *operate* while following these, and
[REPOSITORY_LAYOUT.md](REPOSITORY_LAYOUT.md) for where the artifacts live.
