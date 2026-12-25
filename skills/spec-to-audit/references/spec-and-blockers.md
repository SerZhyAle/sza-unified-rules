# Spec authoring, blockers, and mega-ticket splits

Reference for the [spec-to-audit](../SKILL.md) skill (Stage 1 and Unattended pass). Load when writing a new spec or title, parking a ticket in a `Block*` status, wiring cross-repository or `## Blocked tickets` links, making a canon-home catalog amendment, or splitting an oversized ticket after a `ceiling-hit`.

## Title rules

- Every spec pass - on every rung, the primitive one included - gives the ticket a short English `title`: 3 to 8 words that say what the ticket is about, one line, 80 characters at most, with no id and no status in it.
- Write it into the ledger through the catalog tool: `update.ps1 -Id <id> -Title "<title>"`. `pq status` and PQShell show this beside the id.
- Never rename the spec file or the ledger `name`: a ticket captured without a name keeps the first words of the request, transliterated, and other tickets address it by id.
- If a repository's catalog tool refuses `-Title` (a project's own copy or an older harness), write no title, note that in the report, and continue. A later pass rewrites a title only when it is wrong.

## Researched recommendations (`### Assumed`)

In every pass, attended or unattended (S0153, owner order 2026-12-20), resolve every reversible engineering, placement, visibility, or fallback decision confidently by research rather than guessing or asking:
- Search the repository, the canon, the contracts catalog, and official documentation online; when one option is clearly optimal, take it silently and proceed.
- Never pad a decision with weak or filler alternatives, and never punt routine engineering choices (matching the requested OS `minSdk`, reusing an existing configuration, variant or flavor shape, defaults, flags) to `BlockQuestions` as "scope".
- Record each reversible choice inside the ticket under `### Assumed (unattended, <date>)` or `### Assumed (attended, <date>)` naming the alternative it was weighed against and "owner may overrule".
- Name each assumption in one line of the final report and continue.
- Reserve owner decisions (`BlockQuestions`) for one-way and outward steps (publish, release, store submit), unapproved contract changes, product scope (adding/removing whole user-facing features or reversing an explicit product decision), money, secrets or facts only the owner knows, genuine trade-offs with no dominant option, and pre-implementation owner actions on a device, at the desk, or in an outside console account.

## Blocking statuses and cross-repository waits

Every transition into a `Block*` status (`BlockNeedUserTest`, `BlockByOtherTask`, `BlockQuestions`, `BlockExternal`) carries a one-line reason note, cleared by removing the condition and advancing one level.

- **`BlockExternal` is strictly for a party outside the portfolio** - a third-party vendor, an upstream library maintainer, a store review, or hardware shipment. Never use it for work this repo's session is allowed to do itself, never for another registered repository in the portfolio, and never for an action the owner performs.
- **Canon from a project session:** the canon is read-only from a project session with one exception - the repo's own `rules/contrib/<repo>.md` record ([adopt-canon](../../adopt-canon/SKILL.md)), so a ticket asking to update that contrib record is not blocked. A change the canon itself needs is filed from the project session with `spec-draft.ps1 -Project canon`.
- **Waiting on another registered repository:** file the needed ticket there with `spec-draft.ps1 -Project <key>`, record `Blocker: <key>:<id>` in `statusNote` (`-StatusNote` of the status move; the same token bare on its own line under `### 3.3 Owner inputs (Approval gate)` is also read), and park the waiting ticket in `BlockByOtherTask` (`TASK-FLOW` rule 52, S0042).
- **Pre-implementation owner action:** where an owner action on a device, at the desk, or in an outside console account must happen before implementation can proceed, write `- **DO:** <action>` under `### 3.3 Owner inputs (Approval gate)` and park the ticket in `BlockQuestions` with `DO: <action>` in `statusNote` and a `### Questions (v1, <yyyy-MM-dd>)` block ([implement-and-commit.md](implement-and-commit.md#question-block-format-blockquestions)). `BlockNeedUserTest` stays exclusively for tickets whose implementation and self-audit are complete and that await the owner's device/GUI test (`TASK-FLOW` rules 7-8, S0042).

## Literal tokens (`Blocker:` and `Carrier:`)

A ticket's "related tickets" prose mixes blockers, successors, consumers, and denials (measured on the reference corpus: 98 spec files yield a ticket id there against 15 carrying a real directional line, and most "blocks" mentions deny blocking). Direction therefore uses literal tokens on their own lines ([DEVELOPMENT.md](../../../rules/DEVELOPMENT.md) §8):

- `Blocker: <id>` (local) or `Blocker: <repoKey>:<id>` (cross-repository) - what blocks this ticket.
- `Carrier: <id>` - the ticket that inherited an unanswered question.

Enforcement difference:
- `Carrier:` is a **hard gate at closure** (the write is refused while an open question is neither answered nor carried).
- `Blocker:` is an **entry gate on `BlockByOtherTask`** (the transition requires a local or qualified blocker token) and a **soft exclusion at selection** (the local picker holds local blockers and `BlockByOtherTask` tickets with qualified blockers; the portfolio dispatcher resolves `<repoKey>:<id>` across repositories and releases the dependent when the blocker reaches a release-ready status).

## Blocker back-links (`## Blocked tickets`, TASK-FLOW rule 69)

Entering `BlockByOtherTask` through the status tool writes `- Blocks: <ref> | was: <status> | since: <date>` under `## Blocked tickets` in every blocker's spec (local, or `<key>:<id>` across registered repositories). Every later status move of that blocker (update, bulk update, close, archive) checks those lines: a waiting ticket whose blockers are all released returns to its `was` status (or `Draft` if a gate refuses it), and its line is closed with `released: <date> -> <status>`.

- **Read `## Blocked tickets` when taking a ticket.** Report which waiting tickets the pass freed (`block-links: ... released`) and which stay held and why.
- **Never write or close a `Blocks:` line by hand**, and never manually move a waiting ticket out of `BlockByOtherTask` because its blocker moved - the tool does both with the target status's gates.
- **Dropping a substantive dependency without a blocker status move:** if a decision dropped the dependency or the needed piece was built elsewhere so a `Partial` or `Approved` blocker no longer holds it, remove the `Blocker:` token (or id from `**Depends on:**`) in the waiting ticket's spec and `statusNote`, keep a dated plain-text note explaining why, and run `spec_catalog/block-links.ps1 -Check -Id <id>` in that ticket's repository (`SZA_PROJECT_ROOT`).
- Run `block-links.ps1 -Sweep [-AllRepos]` to backfill missing back-links and release already-free tickets.

## Canon-home catalog amendments in unattended passes

In the canon repository (stamp role `canon-home`), the contracts catalog is in scope for an unattended pass (CANONR-0225):
- An amendment the owner already approved - a question block stamped `answered` with approval, or an owner request ordering the amendment - is made by the pass itself under `tools/contracts-writer-lock.ps1 -Acquire -Ticket <id>` with the standing pre/post catalog git snapshots and `tools/check-contracts.ps1` exit 0. Never re-park the ticket for the catalog step, for which session carries it, or as a `DO:`.
- An amendment not yet approved parks once in `BlockQuestions` with its `Q:`; a question an answered block already settles is never asked again.
- A product repository's pass still writes no contract.

## Split boundaries that preserve the fast gate

Apply this procedure to the grade split ([SKILL.md](../SKILL.md) Stage 1), to planned batch splits and to splits after `ceiling-hit`:

1. Discover the affected shared fast-gate steps through the skill's run-time slots. Inventory their inputs and the outputs or assets each input requires. Record the starting verdict of the affected fast checks where eligible under Stage 4, including existing red steps.
2. Keep the smallest complete set of coupled changes in one landing ticket: a help-map row, localized help strings, generated pages and required pictures belong together. Choose batches of complete sets. If screenshots or other prerequisites need their own tickets, order those tickets first with `Blocker:` dependencies. They prepare durable assets without publishing inputs that make the gate demand missing outputs. The landing ticket consumes the assets and lands the full set together.
3. If a parent already exposed incomplete inputs, complete the affected set or withdraw only its own incomplete changes before parking it on the children. Preserve completed sets and other writers' changes. Carry withdrawn work in the landing ticket so it can land with its prerequisites.
4. At each split boundary, including before a parent moves to `BlockByOtherTask`, run the affected eligible fast checks in the foreground and record their actual step verdicts. A step that was green before the ticket's changes must stay green while prerequisites wait. Fix a regression caused by the split before parking. Follow the Stage 4 five-second budget and record unrun checks and pre-existing failures explicitly.
5. A child that is only published documentation is filed with `**Stage:** release-prep-docs` in its header, so the queue holds it until window-freeze. The owner's allowance (`docsAllowed`) names one ticket and is **never inherited** by split children: when the parent has one, say so in the report; only the owner opens a child (`release-prep.ps1 allow`). Parking such a parent warns and names the split children left without the stage.

## Mega-ticket split after `ceiling-hit`

When a ticket in `In Progress` or `Partial` stops at `runner.passCeiling` (`ceiling-hit` - wall time or USD, `TASK-FLOW` 0.56) without reaching `Implemented` or a `Block*` status, the runner does not relaunch it in the same pass. When a later unattended pass resumes that ticket:

1. Inspect the working tree and spec to separate what is already implemented and verified from the unfinished slices.
2. If the remaining work still spans multiple independent phases, filesets, or workstreams that risk another ceiling hit, do **not** retry the full monolith in one pass.
3. Apply the [fast-gate-preserving split procedure](#split-boundaries-that-preserve-the-fast-gate), then file each remaining unfinished slice as its own focused `Draft` ticket via `spec-draft.ps1` (carrying exact scope, done criteria, and any `Blocker:` ordering between slices).
4. Record the child ticket ids in the parent spec (under Scope / Approach and `### 3.3 Owner inputs (Approval gate)` with `Blocker: <id>` lines for every child that must land before the parent closes) and move the parent to `BlockByOtherTask` via `update.ps1`. The `-StatusNote` of that move must carry **every** such child id as a token (`Blocker: <id1>, <id2>, <id3>`): a local `Blocker:` token is read only from the status note and the `## 10.` section (and `**Depends on:**`), so a list in any other spec section blocks nothing and the parent is released as soon as the ids in the note land.
5. If every unfinished slice is independently tracked and the parent's own scope is already complete, run the self-audit and close the parent honestly instead of looping.

## Context handoff threshold mechanics

The one reason to ask for a relaunch is a genuinely large context - a figure you can read of at least `150000` tokens:
- Write `<tempDir>/<id>/context-handoff.json` with `id`, `tokens` (plain number `>= 150000`), and `boundary` (what is done and the exact next step), then stop. The runner relaunches with a fresh context up to `handoffCap` (shipped default `2`, `TASK-FLOW` 0.56), tracking cumulative wall time and USD against `passCeiling`.
- A marker whose `tokens` is missing, zero, or under `150000` is ignored as no handoff (counted as an idle/unmoved pass).
- A phase boundary alone is never a reason to write the marker (a pass that ticked new steps may end there without one, [SKILL.md](../SKILL.md) Stage 3); plan research, surface inventory, and plan self-review happen inside one pass. A child that cannot read its own token count never writes a handoff marker.

## Spec gate details

- **Reversible decisions resolved silently (S0153, owner order 2026-12-20):** in every pass (attended or unattended), research repo/canon/contracts/official docs; when one option is clearly optimal, take it silently, record it under `### Assumed (unattended|attended, <date>)` with the alternative and "owner may overrule", and continue. Never park routine engineering choices (`minSdk`, variant/flavor shape, defaults, existing config) as "scope" or pad menus with filler alternatives. Reserve `BlockQuestions` for one-way/outward steps, unapproved contract changes, product scope, money, secrets/owner-only facts, genuine trade-offs with no dominant option (`Q: ..?`), and pre-implementation owner device/desk/console actions (`DO: <action>`).
- **Authoritative record and title:** mutate status and title only through the catalog tool (`update.ps1 -Id <id> -Title "<3-8 English words, <=80 chars>"`), never by hand-editing `**Status:**` or renaming files. Archiving takes a reason (`duplicate of <id>`, `not needed: <why>`, `done in <id>`).
- **Complexity line:** rewrite `**Complexity:**` at the spec pass starting with a two- or three-digit grade ([DEVELOPMENT.md](../../../rules/DEVELOPMENT.md) §8; never `primitive`/`complex`/`low`/`high`; primitive rung skips reassessment unless writing a line).

**Batch split:** a batch ticket over about 25-30 items of the same kind (screenshots, UI cases, bulk migrations), or across more than one device profile, is split at the spec pass into focused `Draft` tickets of that size before any item is executed - one pass that runs the whole batch hits the pass ceiling and repeats it. Choose [split boundaries that preserve the fast gate](#split-boundaries-that-preserve-the-fast-gate): land coupled inputs and required outputs in one ticket, after any asset-producing prerequisites.

**Grade split:** a ticket the spec pass grades `50` or above is not worked whole. Split it into focused `Draft` children graded `35` or below, each captured with its grade (`-Complexity`; an ungraded child reads as `50`) and ordered by `Blocker:`, along the [same split boundaries](#split-boundaries-that-preserve-the-fast-gate), and park the parent on them as [steps 4-5 of the mega-ticket split](#mega-ticket-split-after-ceiling-hit) say. A part that cannot be made that small keeps its honest grade - never write a lower one to pass the limit.

**Status vocabulary:** `Draft -> Approved -> Tactical -> In Progress -> Implemented -> Verified`, plus `Partial`, `Broken`, `Archived`, and `Block*` (`BlockNeedUserTest`, `BlockByOtherTask`, `BlockQuestions`, `BlockExternal`). Every `Block*` transition carries a one-line reason note; `BlockQuestions` exits only via [Quiz mode](quiz-mode.md). `BlockExternal` is strictly for outside parties - never for this repo, another portfolio repo (file via `spec-draft.ps1 -Project <key>` + `Blocker: <key>:<id>` -> `BlockByOtherTask`), or an owner action (`DO:` -> `BlockQuestions`). Read `## Blocked tickets` (`TASK-FLOW` rule 69) on intake, never edit `- Blocks:` lines by hand, and report freed dependents.
