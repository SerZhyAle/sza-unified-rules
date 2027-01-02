# Spec Catalog - Journal Schema

**Active journal:** `PLAN/spec-catalog.jsonl` - non-`Archived` records only.
**Archive journal:** `PLAN/spec-catalog-archive.jsonl` - `Archived` records only.
**Burned ids:** `PLAN/spec-catalog-burned-ids.jsonl` - ids spent and since removed from both journals; its own two-field shape, see [Burned ids](#burned-ids-planspec-catalog-burned-idsjsonl).

The two journals are JSONL (one JSON object per line, UTF-8 no BOM) and share the same record schema. See [Archive split](#archive-split) below.

> **Read-only outside the CLI.** Direct edits to any of these files are forbidden by project policy. Use only the scripts of this folder (`insert.ps1`, `update.ps1`, `select.ps1`, `delete.ps1`, `validate.ps1` and their siblings); a consuming repository calls them through its forwarder, `pwsh -NoProfile -File tools/harness.ps1 spec_catalog/<name>`.

## Record fields

| Field | Type | Required | Description |
|-------|------|:--------:|-------------|
| `id` | string | yes | Stable ticket id, shaped by the profile's `grammar.ticketIdPattern` (default `^S\d{4}$`, see "The id grammar" below). Allocated once; never reused. |
| `name` | string | yes | Slug - the post-prefix portion of the spec file name. Example: `decompose-giant-files`. No `spec_` prefix. |
| `status` | string | yes | One of the values listed below. |
| `priority` | integer | yes | 0..100. Higher = more urgent. See priority guide below. |
| `tier` | integer | no | Roadmap tier 0..4 from the strategic spec header. Omit when not applicable. |
| `file` | string | yes | Path to primary `.md` relative to repo root. Must start with `PLAN/S\d{4}_` and **must not** contain a `_spec_` segment. |
| `created` | string | yes | `YYYY-MM-DD` of allocation. |
| `updated` | string | yes | `YYYY-MM-DD HH:mm` of last mutation (local time, 24h). |

## Priority guide

| Range | Meaning |
|-------|---------|
| 90..100 | Build-blocker / release-blocker bug. Top of the queue. |
| 70..89  | Critical bug or high-impact feature. |
| 40..69  | Standard feature or enhancement. **Default = 50.** |
| 10..39  | Minor polish, nitpick. |
| 0..9    | Wishlist / idea. Archived records use `0`. |

## Status values

Active lifecycle:

`Draft`, `Approved`, `Tactical`, `In Progress`, `Implemented`, `Verified`, `Partial`, `Broken`.

Block states (any active spec may transition into one of these and back):

- `BlockByOtherTask`  - depends on another spec (local `**Depends on:** Sxxxx` / `Blocker: Sxxxx`, or cross-repository `Blocker: <repoKey>:<id>` in a registered sibling repository, S0042); the entry gate (`check-block-note.ps1`) requires at least one directional blocker in the spec or `statusNote`. On entry the status tool writes a back-link `- Blocks: <ref> | was: <status> | since: <date>` under `## Blocked tickets` in each blocker's spec, and every later status move of a blocker returns each waiting ticket whose blockers are all released to its `was` status (`block-links.ps1`, TASK-FLOW rule 69).
- `BlockNeedUserTest` - implementation done and audited, awaiting a device or GUI step only the owner can perform.
  A new entry requires a non-empty `**Device check:**` line naming the step and why no project command covers it
  (TASK-FLOW 0.45 section 21). A project command deferred to release is recorded on a `**Release gate:**` line
  under `Implemented` when it is the only remaining check.
- `BlockQuestions`    - awaiting an owner answer or a pre-implementation owner action. The entry note carries a literal `Q: ..?` or `DO: <action>` token. Before a quiz restores the ticket, it stamps the answered question block and marks owner-input actions ` - done <date>` or ` - dropped <date>`. The shared writer gate refuses exits to non-blocked statuses other than `Archived` while an item is open (TASK-FLOW rule 7). A comment beside the status header records the entry day so later metadata edits do not make current answers stale. Older specs fall back to the ledger's `updated` day.
- `BlockExternal`     - waiting on an external party outside the portfolio (third-party vendor, upstream library maintainer, store review, hardware shipment). Work owned by another registered repository in the portfolio is filed there and waited on via `BlockByOtherTask` with `Blocker: <repoKey>:<id>`, never `BlockExternal` (S0042). Store and PR waits (winget-pkgs PRs, Partner Center certification, Google Play review) can be re-checked with `check-external-blocks.ps1` (or `block-links.ps1 -Sweep -CheckExternal`), which records actionable rejections in the spec and moves the ticket to `Partial`.

Use `list-blockneedusertest.ps1 -Checklist` to print the current project's recorded device checks by ticket.
Use `sweep-bnut.ps1 -Root <repo>` to preview legacy rows without a device check. After reviewing a row and
recording its deferred command on a `**Release gate:**` line, `-Apply` reclassifies it through `update.ps1`.

Terminal:

- `Archived` - soft-deleted; record stays forever, id never reused.

**Where the spec file lives (TASK-FLOW rules 17 and 70, S0076, CANONR-0451).** A transition INTO `Implemented`, `Verified`, `BlockNeedUserTest` or `Archived` moves the spec file, and its matching folders (`<stem>`, `<id>_<name>`, `<id|formerId>*`, or `<num>[_ -]<name>`) when any exist, from `paths.specsDir` into `paths.specArchiveDir` (the canon's own is `PLAN/DONE`, the default `PLAN/archive`) and writes the new `file` in the same journal write; a transition out of that set to an open status moves them back. `update.ps1`, `close.ps1`, `bulk-update.ps1` and `delete.ps1` all call `Move-SpecToStatusHome` (`_lib.ps1`) after the gates and under the catalog lock, so a refused status moves nothing; when the spec file already sits in `paths.specArchiveDir`, any stray matching folder in `paths.specsDir` is still swept across, and a row still pointing at `paths.specsDir` is relinked. `archive.ps1` likewise locates already-moved files in `paths.specArchiveDir` to repair stale paths and sweep stray folders. The move is best effort and prints its reason when it leaves the file: a missing file, a name already taken at the destination, a `file` the profile's `grammar.specFilePattern` does not admit (that pattern must name the archive folder, as the default does), an alternate-catalog run. The mover does nothing when both directories are equal; the canon requires distinct directories for product workspaces. After any status write the path in `file` is the one to read - an agent that edits a spec after setting the status resolves it from the ledger, not from the path it was handed.

`reconcile-spec-homes.ps1` brings existing ready and archived tickets (files, stray folders, and relinkable missing-path rows) to their configured home without changing their statuses. It defaults to a dry run; `-Apply` uses the same mover and catalog lock, skips leased tickets and refuses collisions. `pq doctor` reports closed files or folders left in `paths.specsDir` and missing/relinkable rows as a read-only `spec-homes` warning. Both the specification directory and the archive are local and ignored by Git.

`update.ps1 -Status <s> -Check` runs the gates of that transition, lists every refusal and writes nothing (no evidence move, probe removal, note line or failure record; its timing is logged as `update-check`).

Closing gates: a transition INTO `Implemented` or `Verified` runs `check-evidence-durable.ps1` (a closed spec must not cite evidence under its own disposable `temp/<id>/`, S1606; another ticket's scratch path is left as written and only advised, CANONR-1528) and `check-open-items-carried.ps1` (a closed spec must not strand an open research item without a `Carrier: Sxxxx`, S1607). A direct `Draft -> Implemented` or `Draft -> Verified` transition on a ticket graded `>= 40` (missing or unrecognised complexity reads as `50`) additionally runs `check-plan-contract.ps1` before `relocate-temp-evidence.ps1` (so a refused leap leaves files untouched), requiring a non-empty tactical plan folder (`PHASE_*.md` or `INDEX.md`) or an inline plan / file-level verification contract outside `## Last Audit` (TASK-FLOW 0.72 section 48 item C, `_plan-contract.ps1`). Transitions INTO `Implemented`, `BlockNeedUserTest`, or `Verified` run `check-audit-recorded.ps1` (S2298, S2367, TASK-FLOW 0.48 and 0.72 section 48 items A-B; patterns in `_audit-evidence.ps1`): the spec must carry a non-empty `## Last Audit` block with at least one qualifying executed-check line (`exit 0`, ignoring bare path-existence/listing probes and borrowed-ticket citations outside the ticket's id and `formerIds`) and no `PASS 0` tally. For `Implemented` and `BlockNeedUserTest`, an explicit concrete `No fast check applies: <reason>` line exempts the executed-check and `PASS 0` checks (placeholders, `<10` non-space chars, and 5-second excuses when `commands.compileCheck` is configured are rejected). For `Verified`, that exemption is never accepted and the block must also have zero open `RELEASE` items (`list-thin-verified.ps1 -Root <repo>` lists rows already `Verified` that would be refused today without changing them). All are invoked from `Assert-ClosingGates` in `_lib.ps1`, which `update.ps1`, `close.ps1` and `bulk-update.ps1` all call, so no status-change path bypasses them. One checker judges the other direction: a transition OUT of `BlockNeedUserTest` runs `check-probe-absent.ps1` (no probe of the ticket may remain in source, S2934), placed before the early return that skips an ungated `$NewStatus` - that return was the hole, because `BlockNeedUserTest -> In Progress` names no gated status and so reached no checker at all while the probes stayed in the tree. S4270 (owner ruling 2026-10-15) replaces the S2934 "refusal, not a deletion" with an opt-in remover: when `probes.removeOnExit` is `true`, the exit runs `probes.removeCommand` for the ticket before `check-probe-absent.ps1`, under the code-domain lock of the files that carry its probes (`Invoke-ProbeRemovalOnExit` in `_lib.ps1`, which takes the lock exactly as a source edit does, and withdraws its queue place rather than wait). The lock is released before the checker, which only reads. `probes.removeOnExit` is `true` with an empty `probes.removeCommand` is a refusal that names both keys, never a silent pass. A remover that exits non-zero refuses the transition and shows its own output. The checker still judges what the remover left, so a probe that does not own its line still refuses. A re-affirmation of `BlockNeedUserTest` removes nothing. With the key `false` (the default) the exit is the S2934 path unchanged: refuse, and print `probes.removeCommand` with the id filled in. `Archived` is deliberately not gated, and `archive.ps1` does not call this function: with the key `true` it runs the same remover and checker itself, before its catalog critical section, for each record it archives out of `BlockNeedUserTest`; every other status is untouched, and with the key `false` it touches no probe. Since S0056 that is ONE `Invoke-ProbeRemovalBatch` call for the whole id list - one scan of the source tree, one code lock over the union of the files that carry the probes (reason `N tickets (first three ids +rest) probe removal on BlockNeedUserTest exit`), one remover run per ticket under it, and one absence check after the release - and `bulk-update.ps1` does the same for two or more tickets leaving `BlockNeedUserTest` in one call, telling `Assert-ClosingGates` `-ProbesCleared` so the per-ticket removal and checker are not repeated. A refusal stays per ticket: a remover that fails or a probe left behind refuses that ticket alone, and a held lock refuses every ticket that had probes to clear. `Invoke-ProbeRemovalOnExit` is the same batch with one id. The remover is still run once per ticket, because `probes.removeCommand` takes a single `{Id}`; a batch form of the command would be a profile-contract change. The entry gate `check-probe-present.ps1` asks a second question of every probe it finds (S2934): whether it owns its physical line, judged by `probes.ownLineRegex`, because a probe is deleted in bulk when the ticket leaves the status. A malformed probe does not satisfy presence - split across two checkers, presence would answer PASS about the line shape answers FAIL about. The predicate is a profile key and not a library function so that a consuming repository can adopt it without waiting for a plugin deploy: an unknown key in the project profile is carried into the merged tree, an undefined function is not. A re-affirmation - the same status written over itself, the shape a `-StatusNote` replacement takes - runs exactly one checker, `check-probe-present.ps1`, and only when that status is `BlockNeedUserTest` (S2656): every other checker in this function asks what the ticket ACHIEVED or what its own spec file says, which was answered at the entry transition and does not decay on its own, while the probe's subject is the source tree, which changes under a standing ticket by other hands. Re-judging the rest would turn a housekeeping rewrite into a refusal. Since TASK-FLOW 0.72, `check-audit-recorded.ps1` gates `Implemented`, `BlockNeedUserTest`, and `Verified` (re-affirmations and `Archived` stay ungated); `Verified` alone forbids the `No fast check applies:` exemption and open `RELEASE` items. The research-section parse behind the second gate lives in `_research-items.ps1`, a leaf file `_lib.ps1` and `preview.ps1` both dot-source, so `preview.ps1`'s `research_open_count` / `research_uncarried_count` report exactly what the gate will enforce rather than a second opinion about it (S1621). The third gate's heading pattern lives in the same file for the same reason, and `preview.ps1`'s `last_audit_present` reads it: matched by heading TEXT, so the numbered form `## 6. Last Audit` counts, where the literal test it replaced reported that spec as unaudited in both places at once. The lifecycle-status sets live in `_status-sets.ps1` for the same reason: `Test-BlockerReleasedStatus` defines which statuses release a dependent (`Implemented`, `Verified`, `BlockNeedUserTest`, `Archived` - the set `RELEASE_READY.md` uses plus `Archived`) and is shared by `preview.ps1` and `_lib.ps1` so the preflight verdict and release-file routing answer from one definition (S1864).

The gated set is wider than the two closing statuses. `BlockNeedUserTest` is gated too, because it hands work to a human rather than finishing it: it runs `check-probe-present.ps1` (a probe, or a row in `scripts/quality/blockneedusertest-probe-baseline.txt` saying why none can exist, S2324) and `check-audit-recorded.ps1` (with `-NewStatus BlockNeedUserTest`, enforcing the TASK-FLOW 0.72 evidence rule above; S2367 originally required presence only). Both probe checkers, `check-probe-present.ps1` on the entry and `check-probe-absent.ps1` on the exit, pass with exit 0 when the profile sets `probes.enabled` to false (`probes disabled`) or `probes.scanRoots` to an empty array (`no source root, probe check skipped`); a declared scan root missing on disk still exits 2 (S0036). `check-headings-unique.ps1` runs for every gated status, since a file contradicting itself is not a question about being finished (S2357). So does `check-spec-size.ps1` (TASK-FLOW 0.53): a spec file above 40960 bytes enters `Implemented`, `Verified` or `BlockNeedUserTest` from another status only with an evidence link - a line starting with `Evidence:` that holds a relative Markdown link to an existing file under the ticket's own `<id>_<slug>/evidence/` folder (`Find-SpecEvidenceLink` in `_spec-size.ps1`). A re-affirmation and `Archived` do not reach it.

State transitions:

```text
Draft -> Approved -> Tactical -> In Progress -> Implemented -> Verified
                                                              \-> Partial
                                                              \-> Broken
any active state <-> Block{ByOtherTask|NeedUserTest|Questions|External}
any -> Archived  (soft-delete, never reused)
```

## Invariants (validated by `validate.ps1`)

1. Every line is a complete JSON object.
2. Every record has every required field (including `priority`).
3. `id` is unique across the journal (active and archived).
4. `id` matches the profile's `grammar.ticketIdPattern` (default `^S\d{4}$`).
5. `status` is in the enum above.
6. `priority` is an integer in `0..100`.
7. `file` is a relative path under `PLAN/`, starts with `PLAN/S\d{4}_`, contains no `_spec_` segment, no `..` components.
8. For every non-archived record, the `file` exists on disk.
9. For every `PLAN/S\d{4}_*` artifact on disk, there is a journal record whose `id` matches the prefix.
10. Archive split: no `Archived` record sits in the active journal, and no non-`Archived` record sits in the archive journal.

Two further checks warn and never fail: a `source` outside the known list, and a spec whose `**Status:**` line differs from its row. The header is written from the ledger by the catalog tools (`Sync-SpecHeaderStatus`) and by nothing else, never by hand or by an agent; the ledger is right whatever the file says, `drift-check.ps1` reports the difference for one ticket, and `update.ps1 -Id <id> -Status <ledger status>` rewrites the line.

## Example record

```json
{"id":"S0023","name":"bugfix-vr-player-activity-stale-references","status":"Verified","priority":90,"tier":1,"file":"PLAN/S0023_bugfix-vr-player-activity-stale-references.md","created":"2026-04-28","updated":"2026-04-28 12:55"}
```

## Optional spec header for dispatch

TASK-FLOW 0.108 section 82 defines `**Agent:** <name>[, <name>...]` in the first 40 lines of the spec
beside `**Complexity:**` and `**Parallel:**`. For example, `**Agent:** local, spare - background work`
allows only those two agent records. The indexed text field `agent` lives in the spec. The ledger needs
no new column. The dispatch window is narrower than the general 60-line header index.

Strip the optional trailing reason after ` - `, trim comma-separated names and keep the first occurrence
of each in declaration order. Names match `repos.json` `agents[].name` exactly, including case. An absent
line, an empty list, `any` or `none` leaves routing unrestricted. Otherwise only matching agents in
`agentOrder` qualify, in that order. If none qualify the ticket waits, even on retry. The rater skips
automatic escalation and an audit requires a distinct eligible reviewer in the lane. The optional
`agentLane` array on `pass.launch` and `runs.jsonl` records the declared names in spec order.

## Optional fields

All fields below are optional. Absence in any record - old or new - is valid and passes `validate.ps1` without error. `tags` and `type` are read by `search.ps1` and written by no shipped tool; `closed_at` has no reader and, from TASK-FLOW 0.52, no writer. A value an older row holds is kept. The plan fields `package*` and `shipments` are described under "Release plan" below.

- `title` (string) - human-readable display name, one line of at most 80 characters; written by `update.ps1 -Title "<text>"` (`-Title ""` removes it) and shown by the portfolio queue in place of `name`; used by `search.ps1` for substring matching alongside `name` (`-Body` adds the spec file's text; the archive is searched only with `-IncludeArchived`).
- `tags` (string array) - thematic labels, e.g. `["tooling","scripts"]`; filterable by `search.ps1 -Tag`.
- `type` (string) - work kind; one of `feature`, `bugfix`, `tooling`, `research`; filterable by `search.ps1 -Type`.
- `closed_at` (string) - `YYYY-MM-DD`, written by `close.ps1` before TASK-FLOW 0.52; read by nothing and kept on the rows that hold it.
- `source` (string) - the path that created the ticket: `owner`, `robot`, `import`, `inbox` or `campaign` (TASK-FLOW rule 3). Written once by `insert.ps1` and never changed: its `-Source`, else `import` for the queue sync's own registration (rule 65), else the variable `SZA_TICKET_SOURCE` (the runner sets `robot` for the child of a pass, the inbox ingest sets `inbox`), else `owner`. A row older than the field has none, which is valid; `validate.ps1` warns on a value outside the list and never fails on it.
- `formerIds` (array of strings) - the ids the ticket carried before the one prefix migration of its repository (TASK-FLOW 0.37 rule 2, `rename-prefix.ps1`). Written by that tool and preserved by every writer; `Find-Record` and `Resolve-CatalogId` answer an id listed here with this row, so `update.ps1`, `close.ps1`, `complete.ps1`, `bulk-update.ps1` and `block-links.ps1` accept an old id. A row of a repository that never migrated has none.
- `statusNote` (string) - why the ticket is in its current status; written by `update.ps1 -StatusNote`, **required** on every `Block*` status (a parked ticket must say what it waits for) and removed again when the ticket leaves one. On `BlockQuestions` the note must carry either a literal `Q:` token whose text ends in `?` (S0039) or a literal `DO:` token for a pre-implementation owner action (S0042), and the entry gate refuses the transition without one. On `BlockByOtherTask` the note (a local or a qualified token), the spec file (a qualified token on any line; a local token only under a heading that begins `## 10.`, which the canon ticket form does not have) or the line `**Depends on:**` must carry a machine-readable local (`Sxxxx`) or qualified (`<repoKey>:<id>`) blocker (S2581, S0042). Mirrored into the spec file as a `**Status note:**` header line. **An archived row carries its reason here** (TASK-FLOW 0.52): every entry into `Archived` - `archive.ps1`, `update.ps1`, `close.ps1`, `complete.ps1`, `close-and-log.ps1`, `bulk-update.ps1`, `delete.ps1` - needs one line, `duplicate of <id>`, `not needed: <why>` or `done in <id>` (`_archive-reason.ps1`); `shipped in v<version> (release <N>)` is accepted only while the row records that shipment, and is what the release sweep writes (`archive.ps1 -FromShipment`). A row archived before the rule has no reason and stays valid.

A blocker releases its dependents from `Implemented` on (`Implemented`, `Verified`, `BlockNeedUserTest` with a finished
tactical plan, or `Archived`). The dependent's spec needs no line for it, and a back-link records no blocker status
(TASK-FLOW 0.54). An `**Accepts Implemented:**` line or an `at:` field an older file carries is ignored.

A dependent may ask for more with one line of its own spec (TASK-FLOW 0.86): `**Wait until:** implemented` is not
released by a `BlockNeedUserTest` blocker; `**Wait until:** published` waits until the blocker's row records a shipment
with a release version (`shipments`). It applies to every blocker of that ticket; `Archived` releases either way.

---

## Archive split

`Archived` records (the bulk of the catalog over time) live in a separate `PLAN/spec-catalog-archive.jsonl` so routine reads scan only active tickets. The split is encapsulated in `_lib.ps1`; command behaviour is unchanged for callers.

- `Read-Catalog` (default) reads the active journal only. `Read-Catalog -IncludeArchived` merges both, sorted by id.
- `Find-Record -Id` resolves against the active journal first, then falls back to the archive - archived ids stay addressable.
- `select.ps1 -Id <id>` always resolves across both journals; listing commands (`select.ps1`, `search.ps1`) default to active and take `-IncludeArchived` for a full view.
- `stats.ps1` and `validate.ps1` always include the archive (full-catalog overviews).
- Archiving (`archive.ps1`, `delete.ps1`, `update.ps1`/`close.ps1`/`bulk-update.ps1` setting status `Archived`) **moves** the record into the archive journal and removes it from the active one. Reviving (`update.ps1` setting a non-`Archived` status on an archived id) moves it back.
- `Write-Catalog` writes the active journal only; the archive journal is mutated solely by `Add-ArchiveRecord` / `Write-ArchiveCatalog`.
- Backward compatible: if the archive journal is absent, behaviour is identical to a single-journal catalog.
- One-time migration: `migrate-archive-split.ps1` relocates pre-existing `Archived` records (idempotent).

## Burned ids (`PLAN/spec-catalog-burned-ids.jsonl`)

Ids that were allocated and later removed from both journals. Row shape: `id`, `reason`, `burned` (date). Append-only, deduplicated by id.

- `New-CatalogId` takes its maximum over the active journal, the archive **and** this registry. Deleting a record is the one way an id can silently return to circulation, and two tickets answering to one id would make every dev-log row, changelog entry and commit message already naming it ambiguous after the fact.
- `validate.ps1` subtracts registered ids from the `Monotonicity` gap list, so a deliberate hole reads as accounted for and a genuinely lost record still surfaces. Without this a single cleanup buries the check under known holes forever.
- `validate.ps1` also reads a `PLAN/<id>_*` file whose id is registered as accounted for: the id was spent and the ledger deliberately does not hold it. This is how a project that kept its tickets by hand before it had a ledger joins the catalog without importing them: it registers every id it has spent (reason `predates the ledger`), the next id is one past the highest, and only the tickets created from then on are ledger records. A file whose id is neither a record nor registered is still an orphan.
- Written by `purge-probe-records.ps1`, and once by hand when a project with hand-numbered tickets joins (reason `predates the ledger`, above). No command removes a row.

## The id grammar

The id shape is the profile's `grammar.ticketIdPattern` (`TASK-FLOW` rule 2): a literal prefix and a fixed-width decimal, default `^S\d{4}$` (`S0001`). A project that numbers its tickets `SP-0255` declares `^SP-\d{4}$` together with a matching `grammar.specFilePattern` (and, if it keeps closed work in another folder, `paths.specArchiveDir`); every script reads the shape from there (`Test-SzaTicketId`, `Get-SzaTicketIdSpec`, `Format-SzaTicketId` in `_profile.ps1`). A pattern with no fixed width still validates ids but cannot allocate one, and `New-CatalogId` says so. The `S####` and `PLAN/S\d{4}_` forms in the rest of this page are the default grammar. Covered by `tools/tests/ticket-id-grammar.tests.ps1`.

## Alternate-catalog runs

`$env:SZA_SPEC_CATALOG_DIR` (the name is `<envPrefix>_SPEC_CATALOG_DIR`; the profile's `envPrefix` defaults to `SZA`) redirects all three journals - active, archive and burned ids - to that directory. `$script:RepoRoot` is deliberately not redirected, so spec `.md` files still resolve from the real `PLAN/` and a sandboxed run reads live spec bodies. A directory that does not exist is a hard error, never a silently created second catalog. Pair it with `$env:SZA_SKIP_RELEASE_QUEUE` so the run does not reconcile the real release plan.

`preview.tests/Run-Tests.ps1` is the reference consumer: it snapshots the journals into `temp/scratch/spec-catalog-sandbox-<pid>/`, runs every CLI child against the copy, and asserts against the real journals afterwards that nothing leaked. Before this existed the harness inserted probes into the production journal with real ids; soft delete left them in the archive for good, burning 21 spec ids and once racing a genuine insert into `Duplicate id`.

## One-off maintenance

- `purge-probe-records.ps1` - removes rows that are simultaneously status `Archived` and named `^preview-tests-probe`, recording each id in the burned registry first. Idempotent. Deliberately narrow: a general `-Purge` switch on `delete.ps1` was rejected, because it would put an irreversible operation into production tooling to compensate for a test defect.

## Release plan (the queue file and two views of the ledger)

The catalog knows a ticket's **status**; the release plan adds the **intent** - which release package a ticket belongs to, in what order the work should happen, and what went out. Since TASK-FLOW 0.52 each of those facts has one home:

| Fact | Home |
| --- | --- |
| status, and the spec header that mirrors it | the ledger row |
| package and order of unfinished work | `PLAN/RELEASE_QUEUE.md`, hand-sorted |
| package and order of finished, unshipped work | the row's `package`, `packageOrder`, `packageChanged`, `packageNotes` |
| what shipped | the row's `shipments`, one entry per shipment |

The split between the two sides is by one question: *is there work left on this ticket?*

- **The queue file** - work remaining, the sorting surface. Every status below `Implemented`, including `BlockByOtherTask`, `BlockQuestions` and `BlockExternal`: blocked work still has to be planned around, so the owner wants it visible.
- **The finished side** - the release's finished content. `Implemented`, `Verified`, and `BlockNeedUserTest`. That last one is deliberate: some flows are very hard to verify and may sit unchecked for months; the owner treats them as shipped rather than as pending work. If one later proves broken it is simply reopened and rides the next package.

Ledger fields of the plan:

- `package` (string) - the package number, or `--`; present only on a finished ticket that has not shipped.
- `packageOrder` (integer) - the row's place on the finished side, 1-based across all packages.
- `packageChanged` (string) - the plan's `changed` column, `yy-MM-dd HH:mm` of the last status move.
- `packageNotes` (array of strings) - the owner's `#` group lines that travelled with the row (seed and import only).
- `shipments` (array) - `release`, `block` (one number per shipment of the whole project, newest highest, so a package shipped twice stays two blocks), `order` in the block, `title` (the block's heading line), `version` and `date` when the title names them, `changed` and `status` as the row stood when it shipped. Kept when the ticket is archived, revived or soft-deleted; never rewritten.

Shared mechanics:

- Section shape (S2852): the release package is a **heading line holding the number and nothing else** (`37`, or `--` for unscheduled), and every ticket row below it belongs to that package until the next heading. The owner sorts the queue file by hand, so re-packaging a ticket has to be a plain line move with nothing on the row to keep in step. The shipped view heads each block with its title (`## release 36 - v.. - ..`).
- Line shape: `ticket  changed  status`. `ticket` = the spec file name without its extension. `changed` = `YY-MM-DD HH:mm`, when the STATUS last moved, not when the spec text was edited - a ticket can move status several times in one working day and a date alone cannot order those moves. The open package is named by the `current-next-release:` marker of the queue file; the `DEBUG-v0NN` branch only labels it, so the two may differ by one or more after a package ships without a branch (a Wear release does exactly that).
- Reading the queue file tolerates the pre-S2852 shape - a leading package column, a `yyyy-MM-dd` date with no time - so a half-migrated or stale copy still parses. Writing emits only the current shape, so the first write normalises whatever it read, and `Write-ReleaseFile` emits a missing heading whenever the package changes under it, which is what keeps read/write/read closed.
- Selection authority: the plan also decides **what gets worked on next**. In a repository registered with the portfolio queue the rows of `PORTFOLIO_QUEUE.md` come first (TASK-FLOW rule 18). `spec-next-preflight.ps1` and `release-plan.ps1` then rank by release package ascending, then the line order inside the package, then the finished side (`Implemented` rows awaiting their audit), then `--` parked lines, then anything on neither side. Catalog `priority` is a tiebreak for unlisted tickets only. With no queue file present the ranking degrades to the old priority order, so a fresh checkout still works.
- Ownership split: the catalog owns `status`; the plan owns package assignment and row order. **A script may add a ticket, refresh its status/date, move a row between the two sides, or drop one that left the active journal - it must never reorder rows or re-home a row into another package.** A ticket keeps its package when it crosses between sides, and returns to its place when it can.
- Reconciliation is automatic: `Write-Catalog` runs `Update-ReleasePlan` (`_plan-ledger.ps1`), so every mutation path (insert / update / complete / archive / delete / bulk-update) keeps the plan current without any skill knowing about it. The plan fields travel in the same journal write as the status; the queue file is rewritten after it, and a reopened ticket loses its fields only once the queue holds its row. `$env:SZA_SKIP_RELEASE_QUEUE` (`<envPrefix>_SKIP_RELEASE_QUEUE`) disables the hook (tests, alternate-catalog runs); a missing queue file is never an error: the journal write stands, nothing is reconciled, no file is created, and the first such write of a process prints one line naming the missing path.
- **The two old files** (`paths.releaseReady`, `paths.releaseQueueDone`) are read and never written. The first ledger write - and again after an older tool rewrites one of them - imports them: a ready row of an active finished ticket that has no package, is not in the queue and was not shipped under the same `changed` stamp becomes plan fields; a shipped row becomes a `shipments` entry on its record, in the ledger or the archive, found by id or former id. A shipped row that names no record is shown by `-Show Done` from the old file. The files stay on disk for the owner to delete. The import is idempotent; a stamp under `paths.tempDir` only saves the second read.
- After local reconciliation, registered projects refresh their rows in the portfolio queue. A failed refresh is reported without rolling back the authoritative catalog; repair with `pq sync -Path <repository>`. An unregistered project is left alone. The refresh is a `pq sync` child that may itself start `insert.ps1` (rule 65) or `update.ps1 -File` (rule 68), and both take the catalog lock, so it never runs while the writer that asked for it holds that lock: `Sync-PortfolioProjection` only notes the request, and `Exit-CatalogLock` runs it right after the release (S0144). A writer that ends without reaching `Exit-CatalogLock` skips the refresh; the next writer or `pq sync` makes it.
- A ready ticket on neither side is never auto-added: it shipped earlier, or was never planned.
- Adopting the plan with built, unshipped work already in the ledger (S0151): that premise is false there. `-Validate` therefore ends with a `note` line counting the ready ledger rows on neither side that record no shipment (never a drift, never an exit code), and `release-queue.ps1 -Seed -Release <N> [-Since "<yyyy-MM-dd HH:mm>"] [-Apply]` is the owner's one-off. Without `-Apply` it writes nothing and prints exactly what `-Apply` would do. It (1) puts every ready ticket of the ledger on neither side, with no shipment and last updated at or after `-Since` (every one when `-Since` is absent - the output says so), into package N of the finished side, in id order; (2) splits a hand-kept queue file by status the way the sync does and keeps the owner's `#` group comment lines - a ready row goes to the finished side in its own package with the `#` lines that stood above it as `packageNotes` (one run of `#` lines covers every row beneath it until the next `#` line or heading; the queue file keeps its comments); (3) puts an unfinished ticket listed nowhere into the queue at the open package; (4) names every row it adds, moves or leaves out, with the reason. A ready row is only ever added to the end of its package, so no existing row moves and none changes its package.
- A new ticket is unfinished by definition, so it lands in the queue, at the end of the block named by the `current-next-release:` marker (falling back to the `DEBUG-v0NN` branch name, then `--`).
- Operator CLI: `release-queue.ps1 -Reconcile | -SyncLeases | -Validate | -Show Ready|Done | -List [-Ready] [-Release N] | -SetCurrent N | -Seed -Release N [-Since T] [-Apply] | -Ship -Release N [-Version X] [-DryRun]`. The writers (`-Reconcile`, `-SyncLeases`, `-SetCurrent`, `-Seed -Apply`, `-Ship`) hold the catalog lock for the read and the rewrite, like every ledger writer, so a snapshot read before a concurrent write is never written back over it (S0144); a `-Seed` dry run takes it too, for the read. `-SyncLeases` refreshes only live `[taken ...]` markers in the queue file (and the portfolio projection when changed) without rewriting the ledger, and is called automatically by `locks/ticket-lease.ps1` on lease mutations (CANONR-0394).
- Shipping: `-Ship` records the finished rows of that package as one shipment and advances the marker. Unfinished queue lines still assigned to that package are reported, never shipped and never auto-moved - re-sorting them is the owner's call. `ship-package.ps1` runs it for every package up to the marker and then archives, with the reason the shipment proves, the `Verified` tickets on neither side whose newest shipment names a release version.
- The queue file lives under gitignored `PLAN/`, like the journal itself: a working artifact of this checkout, not a tracked document.

## What the tools do with a ticket

The canon's rule doc ([DEVELOPMENT.md](../../../rules/DEVELOPMENT.md), "Ticket / spec lifecycle") keeps what an author decides: which `Block*` status fits a wait, what its note carries, when the Complexity line is rewritten. What the tools then do with the ticket is written on this page and in no rule doc, because this page ships with the code that does it. The binding text is the `TASK-FLOW` contract, cited here by rule number.

**Waiting on another ticket (rules 52 and 69).** The back-link line and the release are described under `BlockByOtherTask` in "Status values" above. What that entry leaves out:

- The back-link goes into the blocker's spec wherever the blocker lives: in this repository `<ref>` is the waiting ticket's id, in another registered repository it is `<repoKey>:<id>`.
- The repository's own picker holds a `BlockByOtherTask` ticket whose blocker is a qualified `<repoKey>:<id>` token (auto-skip reason `blocker-cross-repo`, `_auto-skip.ps1`), so a local run never releases it early. The portfolio dispatcher resolves the token against the sibling repository's ledger (`portfolio/lib/xrepo.ps1`) and releases the waiting ticket when the blocker reaches a release-ready status.
- A spec line `Not before: YYYY-MM-DD` (or `**Not before:** ..`) holds the ticket until that day (auto-skip reason `not-before`, `TASK-FLOW` 0.83 section 58).
- The line of a released ticket is closed, not removed: it gains `| released: <date> -> <status>`.
- `block-links.ps1 -Check -Id <waiting>` releases one waiting ticket of this repository that nothing holds any more; it is the call a session makes after removing a `Blocker:` token by hand. `-Sweep [-AllRepos]` writes the back-links that are missing and then checks every `BlockByOtherTask` ticket; add `-CheckExternal` to also run `check-external-blocks.ps1` over `BlockExternal` store/PR waits. `-DryRun` reports and changes nothing. `-Link` and `-Sweep` also report every dependency cycle of unreleased blockers that the checked tickets reach, inside one repository and across them, one line per distinct cycle - `block-links: CYCLE <repoKey>:<id> -> .. -> <repoKey>:<id>` - and exit 1; it is a report only, no status moves and nothing is refused (`_block-cycles.ps1`). `-Sweep -DryRun` then prints one line per chain root, `block-links: ROOT <ref> (<status>) holds <n>`: a blocker with waiting tickets and no unreleased blocker of its own, `n` the distinct tickets waiting on it directly or through others, largest first, then by ref; cycle members are no root, an unreadable blocker has the status `unknown`, and `-AllRepos` prints one combined list at the end.
- `check-external-blocks.ps1 [-Id <id>] [-AllRepos] [-DryRun] [-Json]` re-checks `BlockExternal` tickets whose `statusNote` names a winget-pkgs PR, Microsoft Store Partner Center review, Google Play review, or Edge Add-ons review; actionable rejections (`Needs-Author-Feedback`, `Validation-*-Failed`/`-Error`, closed unmerged PRs, Partner Center `*Failed`, Play `NOT_APPROVED`) and store approvals (Play `APPROVED_NOT_PUBLISHED`, matching Play `PUBLISHED`, Partner Center `Published`, Edge Add-ons live version) are written into the spec and moved to `Partial`, while Play quota-exceeded, empty lifecycle, or listing-only submissions report `no data` (`unverified`). `check-block-note.ps1` refuses `BlockExternal` transitions whose note names an owner click, sign-in, attended session, or literal `DO:`/`Q:` token (which belong in `BlockQuestions`), and `pq doctor` warns (`WARN <repo> block-external`) on existing rows of that kind.

**Stale damaged-file waits (CANONR-1402, CANONR-1403).** `check-damaged-file-blocks.ps1 [-Id <id> | -AllRepos] [-DryRun] [-NoCompile] [-Json]` re-checks `BlockQuestions` tickets whose note or open owner inputs carry a damaged-file `DO:` (a restore/repair verb over damaged-file words and a file name, `_damaged-file-blocks.ps1`). Every named path is checked for existence, readability, and syntax by extension (`.ps1` parse, `.json`/`.xml` parse); files tracked and clean vs `HEAD` report `whole` without compiling, otherwise the profile's `commands.compileCheck` decides (never inside the catalog lock) and only exit 0 reports `whole`. A `whole` row marks the answered `DO:` lines ` - done <date>: verified whole on disk (<evidence>)` in the spec and moves the ticket to `Partial` when nothing else holds it (`partial-cleared` when another question remains); `-DryRun` reports `would-move` and changes nothing. The same probe is wired in five places, always offline and read-only outside the re-check itself: `check-block-note.ps1` runs it with `-NoCompile` on entry into `BlockQuestions` and refuses the entry when the named files are already whole; `block-links.ps1 -Sweep` (single-repo and `-AllRepos`, honoring `-DryRun`) runs it before evaluating `BlockByOtherTask` tickets so stale waits unblock first; `daily-watch.ps1` runs it as its own step (also in `-Offline`, `-SkipDamagedFileBlocks` opts out) and surfaces unblocked tickets in its changes and alerts; `quiz-list.ps1` prints a `disk-check:` advisory line (and a `diskCheck` field in `-Json`); `pq doctor` warns (`WARN damaged-file-do`).

**The portfolio projection (rule 44).** "Release plan" above describes the reconciliation that follows every ledger write. Central capture (`portfolio/spec-draft.ps1 -Project <key>`) writes the same project ledger and the same local plan as a capture run inside the project, then refreshes that project's rows in the portfolio queue. The refresh keeps a row's status current and the owner's comment with it; it never moves a line and never adds a row under a hold.

**The Complexity line (rule 51).** Capture (`capture-draft.ps1`, `portfolio/spec-draft.ps1`) writes `**Complexity:** medium - not assessed at capture` when the caller names no level, accepts a `0-100` grade (optionally `<n> pinned`; a single digit `d` is written as `d*10+5`, and a grade above `100` is refused with exit 2) or `light`/`medium`/`hard`. `validate.ps1` reports every `Approved` ticket whose line still says so, as a warning and never as a failure; a spec with no line at all is not reported. The runner (`Get-TicketComplexity` in `batch/run-spec-queue.ps1`) reads the line from the first 40 lines of the spec file on disk at every launch and caches nothing: a revision takes effect at the ticket's next pass, and a child already running is never re-modelled. Under the `shape` model policy the statuses in the profile's `runner.alwaysStrongStatuses` are routed first; after them a recognised level picks the model through the profile's `complexityModels` map, in a `runner.cheapStatuses` status never above the cheap model. A spec without the line, or with a value the reader does not recognise, declares nothing: a cheap status takes the cheap model, every other pass launches on the runner's default model, and a Claude pass is asked to write the line before other ticket work.

**Plan step checks (rule 47).** A step block in any layout (`PHASE_<NN>__*.md`, `# Phase <NN>` inside the spec, or a `## <N>. Tactical Plan` / `## Tactical Plan` bullet list without `-Phase`) may include one line starting `**Check:**` (optionally indented or prefixed with `- `) with a command in backticks. On `plan-tick.ps1 -State Done` (both `-Steps` and, in a compact Tactical Plan section, `-Checkbox`), every listed step's check runs from the project root via `pwsh -NoProfile -Command` with a 5-second ceiling before any file is written; a non-zero exit or timeout writes nothing and exits 1, naming the step, command, and its last output lines. Steps without `**Check:**` behave as before.

## Why JSONL

- Append-friendly; one record = one line.
- Human-readable; `git diff` shows meaningful changes.
- No external dependencies; PowerShell's `ConvertFrom-Json` parses each line.
- Sorted-on-write ordering keeps diffs local to the changed record.
