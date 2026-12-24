---
name: adopt-canon
description: 'Adopt or re-sync SZA Unified Rules in a repo: stamp, canon pointer, drift, contrib record. Triggers: «прими канон», «синхронизируй канон».'
disable-model-invocation: true
---

# Adopt the canon in this repository

One repo per run. This replaces the old copy-paste spread-back prompt: the canon now travels with the session
as a plugin, so nothing is copied and nothing can drift silently.

The canon is **read-only** from this session, with exactly one exception: the repo's own facts record
`rules/contrib/<repo>.md`. Rule fixes go back to the canon repo in their own session.

Canon: [README.md](../../rules/README.md) (consumption model),
[NEW_PROJECT_CHECKLIST.md](../../rules/NEW_PROJECT_CHECKLIST.md) (the new-repo front door),
[PLATFORM_OVERLAYS.md](../../rules/PLATFORM_OVERLAYS.md) (pick exactly one overlay),
[CONTRACTS.md](../../rules/CONTRACTS.md) (what binds across products),
[INVARIANTS.md](../../rules/INVARIANTS.md).

---

## Step 0 - Mode

- **`rules/contrib/<repo>.md` exists** -> this is an **existing** repo. Read that facts record first: overlay
  facts, channel rows, open questions, recorded divergences. Do not read `rules/contrib/history/` - it is
  frozen and decides nothing.
- **No record** -> this is a **new** repo. Follow
  [NEW_PROJECT_CHECKLIST.md](../../rules/NEW_PROJECT_CHECKLIST.md) top to bottom in place of steps 2-4, then
  continue from step 5, creating the record from `rules/contrib/TEMPLATE.md`. Step 6a is not skippable.
- **A stamp already exists and the canon has moved on** -> this is a **re-sync**. Jump to step 7, then fix
  whatever the digest comparison surfaced.

## Step 1 - Read the repo before changing it

Read the current agent-rules file (`CLAUDE.md`, `AGENTS.md`, or both - where both exist, **stricter wins**),
the build and release scripts, `.github/workflows/`, and the channel folders. **The working tree is the
authority**; a contrib record is a hypothesis the filesystem confirms.

Run the compliance gate first, to get the real baseline rather than an assumed one:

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
pwsh -NoProfile -File "$sza/tools/check-compliance.ps1"
```

**Resolve the plugin root, never assume the variable.** `CLAUDE_PLUGIN_ROOT` is expanded for the plugin's
own hook registrations; it is **not** exported into a tool shell, so the bare
`pwsh -File "$env:CLAUDE_PLUGIN_ROOT/tools/check-compliance.ps1"` expands to `/tools/check-compliance.ps1`
and dies with exit 64 (`is not recognized as the name of a script file`) - in every repo, on every machine.
Then **print the resolved path and paste it literally** into the commands further down: every tool call gets
a fresh interpreter, so `$sza` does not survive into the next one. If the install record carries no
`sza@sza-unified-rules` entry, the plugin is being read from a local checkout - use that checkout's root, and
say which root you used in the report.

## Step 2 - Choose the consumption model

- **Reference (strongly preferred).** The repo's rules file points at the canon and keeps only its own
  deltas. Nothing to sync; the rules cannot drift. **Now that the canon ships as a plugin, this works even in
  CI and for outside contributors** - which removes the one argument that ever justified the alternative.
- **Mirror (only when the repo must be genuinely self-contained).** Copy the needed docs into `docs/guides/`
  with a sync banner. A mirror is a **render target** - never edited in place. Fixes land in the canon first,
  then re-mirror.

```
<!-- Mirrored from Unified_Rules @ <canonVersion> digest:<first12> on <YY-MM-DD HH:mm>. Edit the canonical copy, not this. -->
```

A repo that also copies kit documents stamps each copy with the kit date or version; the re-sync compares it.

**A self-contained restatement is a fork, not a mirror.** If the repo declares that it deliberately duplicates
the canon so it "stays self-contained", that is the thing to fix - either delete the restated rules and keep
the pointer, or convert them into marked mirrors and re-sync. Record the choice as a DIVERGE delta.

## Step 3 - Write the stamp

Copy [templates/.sza-canon.json](../../templates/.sza-canon.json) to the repo root and fill it against the
live tree. This one file is what every other skill and the compliance gate read.

- `schemaVersion` - `"1.0"`, REPO-STAMP's wire carrier. A missing carrier on an existing stamp
  selects the retained legacy reader; never require a carrier by silently invalidating old stamps.
- `canon.version` - from `CANON_VERSION` at the plugin root.
- `canon.coreDigest` and `canon.docDigests` - recompute both; do not copy them from another repo.
  `pwsh -NoProfile -File "<plugin root>/tools/check-compliance.ps1" -PrintDigest -Json`, with the plugin root
  resolved in step 1, prints `coreDigest` and the `docDigests` map (rule doc name to its digest). Write both into
  the stamp exactly as printed: the map is what lets the next re-sync name the documents that changed.
- `canon.adoptedOn` - the date of first adoption; a re-sync never moves it. `canon.reconciledOn` - the date
  of the last reconciliation, written together with `version`, `coreDigest` and `docDigests` on every re-sync.
- `canon.model` - `reference` or `mirror`.
- `overlay` - exactly one, unless the repo has editions, in which case declare them too.
- `versionShape.tagRegex` - **take it from the release script's own validation regex or from CI**, never from
  prose. `null` when the repo has no tags.
- `versionShape.editionTagPrefixes` - any tag prefix on its own clock. Getting this wrong makes the version
  check fail on a perfectly good repo.
- `ledgerShape` - one of the four accepted shapes, or `none` when the repo ships nothing.
- `channels` - only channels with a committed manifest folder.
- `site` - the tree Pages actually serves. Confirm with
  `gh api repos/<owner>/<repo>/pages`, never by assuming root and `docs/` match.
- `exemptions` - each with a check id and a reason that says what closes it. An exemption stands until it is
  removed from the stamp; write no `until` date - the gate does not read one (REPO-STAMP 0.14).

## Step 4 - Rewrite the repo's agent-rules file

- Add the canon pointer: the plugin, the overlay, the consumption model, the contrib record.
- **Delete every restated universal rule.** Keep only deltas and repo specifics - architecture, frozen
  anchors, build commands, known-broken gates, owner decisions. Write in plain terse English (never
  compressed "robo-English" or custom abbreviations) and do not repeat rules already delivered by global
  agent rules, `rules/INVARIANTS.md`, or `.claude/rules/*.md`.
- **Keep the always-loaded set within budget** ([AI_USAGE.md](../../rules/AI_USAGE.md) §5): **20,000
  characters budget, 40,000 hard limit** (`SZA-RULES07`). Move area-specific detail verbatim into
  `.claude/rules/<area>.md` files with `paths:` frontmatter (keeping each area file under 40,000 characters,
  `SZA-RULES08`), or into tracked docs where `.claude/` is gitignored, and leave one line or table row per
  area in the core file.
- Verify every kept claim against the live tree. Fix statements that contradict it: stale paths,
  gitignored-versus-committed mismatches, a documented remap that the script does not actually perform.
- If the repo has a `docs/cli-commands.json` or `docs/cli-commands.<program>.json` manifest, add the
  [product commands snippet](../../templates/agent-rules.md) to its authoritative agent-rules file,
  naming each executable from its manifest. A remote-only manifest (no `exe`, every verb `remote` -
  `REMOTE-CONTROL` rule 6) has no command line and takes no snippet.
- A rule that genuinely is a repo-specific delta but reads like a restatement gets an inline
  `<!-- canon-ok: <reason> -->` so the gate stops flagging it.
- **`AGENTS.md` is a delegating stub** - a Codex-style `/init` creates one with no canon pointer, which the
  compliance gate reports as an error. Replace its body with the delegating stub from
  [templates/agent-rules.md](../../templates/agent-rules.md) (never a second copy of commands or style),
  keeping the **Area rules** paragraph whenever `.claude/rules/` exists (`SZA-RULES09`):

  ```
  Read CLAUDE.md in full; it is the authoritative agent contract and carries the canon pointer; the
  stricter file wins. If you are not Claude Code, the canon plugin is not loaded: read
  rules/INVARIANTS.md at https://github.com/SerZhyAle/sza-unified-rules first.

  **Area rules.** The detail behind `CLAUDE.md` lives in `.claude/rules/*.md`. Only Claude Code loads those files by itself. Every other agent opens them by hand: each file starts with a `paths:` list, and before the first edit, review or command in a matching area you read the whole file. The table in `CLAUDE.md` names them.
  ```

**Restatement versus budget (`SZA-RULES03` vs `SZA-RULES07`)**: restatement is judged by content, not size -
a 130-line file that re-authors the language policy, house style and find-safety rule fails `SZA-RULES03`.
Size is judged separately by the always-loaded budget (`SZA-RULES07`): a 500-line module-architecture block
is not a restatement, so do not delete it, but split it into `.claude/rules/<area>.md` (or a tracked doc) to
keep the always-loaded core within 20,000 characters (hard limit 40,000). The rules with exactly one home in
the canon are: working-tree-is-truth, when to commit and push, the co-author trailer, English artifacts, chat
language, the find-safety rule, the secrets rule, build-is-not-a-release, mechanical versioning, the changelog
shape, the house text style, the evidence rule, and the no-trailing-summary rule.

## Step 5 - Close the open questions and reconcile drift

Take the open questions from the contrib record. **Mechanical fixes: do them now, with evidence.** Owner
decisions: ask in question-with-options form, then apply the answer.

Where the repo diverges from the canon: **fix the repo, or - if the divergence is legitimate - keep it and
record it as a DIVERGE delta.** Never silently ignore a divergence; that is how the canon rots.

If a canon rule looks wrong for this repo, push back once with evidence, then execute the decision. Do not
edit the canon from this session: **file each needed canon fix as a ticket in the canon** for the canon
session to consider (`spec-draft.ps1 -Project canon`, the problem and the evidence in the ticket text), and cite
the ticket ids in your report.

**Shared contracts - decide, then hand off.** Hold the repo against the definition in
[CONTRACTS.md](../../rules/CONTRACTS.md) §1: does it write or read something another product
also reads or writes - a file format, a wire payload, a published catalog, an event stream, an import that
could overwrite user data - or carry an algorithm or user-facing moment another product reproduces? Also
count the rows the shared registry already holds for this product, and any `docs/contracts/` folder. If any
of these is non-empty, run the **`contract-sync`** skill on this repo before step 8 - it owns the
inventory, the pointers, the registry rows and the compatibility audit, and this skill does not restate
them. If all are empty, write one line in the record saying the repo holds no shared contract, so the next
run does not re-ask. Either way, the agent-rules file names the catalog in exactly one place whenever the
repo has a contract.

## Step 6 - Release package plan (only if the repo ships in packages)

The canon's release-planning convention
([RELEASE_AND_DISTRIBUTION.md](../../rules/RELEASE_AND_DISTRIBUTION.md) §8) is **process hygiene, not an
invariant** - it is worth standing up wherever the repo has a ticket store and ships in packages, and it is
fine to skip with a one-line reason where it does not. It ports as a **concept**: no language, storage
format, ticket-id scheme, branch-naming scheme, or file name is mandated. Work the six decisions below and
write each answer into the repo's rules file, so the next session inherits it instead of re-inventing it.

**(a) Name the three records.** Work remaining, ready, shipped history. Defaults: `PLAN/RELEASE_QUEUE.md`,
`PLAN/RELEASE_READY.md`, `PLAN/RELEASE_QUEUE_DONE.md`. A repo on the shared harness keeps only the queue file
and renders the other two from its ledger (`release-queue -Show Ready|Done`). Put files wherever the repo
already keeps planning text.

**(b) Find the single write path into the ticket store, and hook the reconcile there.** One function, one
command, one API call - whatever every status change already goes through. Hook it once and every skill in
the repo maintains the plan for free, without knowing the files exist. **If there is no single write path,
building one is the prerequisite** - do that first, then hook it. Do not settle for calling the reconcile
from N callers; that is the second source of truth the convention exists to prevent.

**(c) Define the done-set.** Which of *this project's* statuses count as ready, and it must include the
project's awaiting-verification status (the one that parks a ticket on a device check or a manual sweep that
keeps not happening). Everything else - in progress, drafted, approved, and every blocked state - is work
remaining. Write the two lists out literally; "below done" is not a specification until the statuses are
named.

**(d) Define how the package number is derived.** Recommended: mechanically from the working branch
(`DEBUG-v030` -> `30`). It is a package number, not a version. Say what the "not scheduled" bucket is
(default `--`) and where the current-package marker lives.

**(e) Provide the operator commands** in whatever the repo's CLI already is: `list`, `list-ready`,
`validate` (the drift check a release calls), `reconcile` (on demand), `set-current`, and `ship` **with a
dry run**. `ship` moves the ready block into the history file newest-first, advances the marker, and reports
the unfinished lines. None of them may reorder lines or rewrite the package column - that is the human's
column, and an implementation that "normalizes" the file has broken the convention.

**(f) Decide tracked or working artifact.** Tracked makes the plan reviewable and shared and puts it in
every diff; ignored keeps it a private scratch surface. Either is fine; record which, and if tracked, expect
plan-only commits.

Verify by driving it, not by reading it: change one ticket's status through the write path and show the line
moving, then run `validate` and cite its exit code.

## Step 6a - Day 0 of the task flow (mandatory)

Every repository that adopts the canon works its tasks through the ledger and joins the portfolio
(`TASK-FLOW rule 50`). This step is never skipped and has no alternative scheme.

1. **Read first.** A `.sza-profile.json`, a ledger at the profile's `paths.journal` (default
   `PLAN/spec-catalog.jsonl`) and the launchers (`r0.ps1`, or the project's own launcher with an `r0` target)
   all present -> day 0 stands; go to item 3. When `r0.ps1` stands but the uniform launchers (`r1`-`r3`,
   `rs`, `rm`, `rw`) do not, run the scaffold once more - it writes only what is absent:
   `pwsh -NoProfile -File "<plugin root>/tools/harness/scaffold/init-task-flow.ps1" -Root .`. A project whose
   own launcher carries the `r0` target keeps it and passes `-NoLaunchers`.
2. **Otherwise run the [task-flow-init](../task-flow-init/SKILL.md) skill** - its dry run, then the real
   scaffold. The permission mode for unattended children is the owner's once-per-registry choice: read the
   top-level `permissionMode` of `pq list -Json` and ask only when the registry holds none (or there is no
   registry yet). A repository that keeps an own scheme today records a **dated exception** in the shared
   registry's exceptions section (through `contract-sync`) - never a silent skip, and never a second ticket
   scheme beside the ledger.
3. **Prove it:** `pwsh -NoProfile -File tools/harness.ps1 spec_catalog/validate` exits 0 and
   `pwsh -NoProfile -File ./r0.ps1 -DryRun` prints the order the owner expects (`TASK-FLOW rule 39`).
4. **Join the portfolio** with exactly this block - `$sza` is the plugin root resolved in step 1; paste it
   literally:

```powershell
$pq = Join-Path $sza 'tools/harness/portfolio/pq.ps1'
if (Test-Path -LiteralPath $pq) {
    pwsh -NoProfile -File $pq register -Path (Get-Location).Path
} else {
    Write-Host "pq is not in this plugin version ($sza). Update the plugin, then run: pwsh -NoProfile -File <plugin root>/tools/harness/portfolio/pq.ps1 register -Path $((Get-Location).Path)"
}
```

`register` is idempotent: a second run prints `already registered <key>` and changes nothing. When `pq` exists
and `register` exits non-zero, report its output and do not tick the day-0 line of "Done means". When `pq` is
absent the block exits 0 and the printed instruction goes in the report.

5. **Register the spec commands.** `/spec-quiz` `/sq`, `/spec-draft` `/sd`, `/spec-next` `/sn`, `/spec-all` `/sa` work
   in a project through eight forwarders in its `.claude/commands/`, which the plugin does not create by itself:

```powershell
pwsh -NoProfile -File (Join-Path $sza 'tools/harness/aliases/register-spec-commands.ps1') -Project (Get-Location).Path
```

   Idempotent; a command file the project wrote by hand is kept. The line it prints is the evidence for "Done means".

## Step 6b - The release ledger (every application)

Every repository that builds or publishes anything keeps the release ledger
([RELEASE_AND_DISTRIBUTION.md](../../rules/RELEASE_AND_DISTRIBUTION.md) §10, the `RELEASE-LEDGER` contract). `$rl` is
`<plugin root>/tools/harness/releases/release-ledger.ps1`, or `tools/harness.ps1 releases/release-ledger` where the
forwarder exists.

1. `init` writes a starter `docs/releases/channels.json` from the stamp's `channels` (it never overwrites one). Fill
   each channel's public identity - the GitHub `repo`, the winget `id`, the Store's twelve-character `storeId`, the Play
   `id` and `track`, the Chrome and Edge item ids, the VS Code `publisher.name`, a VR-store `url` (with a
   `pattern` when the page shows the version) - and split `app` into one package per installable unit (phone, wear,
   watch face, browser extension). A forum topic of the product is a `manual` channel with a `forum-<venue>` key
   ([thread-updates.md](../promote/references/thread-updates.md) section 5).
2. Hook the build: the last step of every successful build script, a test build included, calls `build -Package
   -Kind release|test|debug -Version [-Flavor] [-Artifact]` and reports, never fails, on a non-zero exit.
3. `import`, then `probe`: the past publications from the automatic sources, then the current state. Read both
   outputs; a channel the probe calls `unverified` is either given its identity or `confirm`ed by hand.
4. A hand-run state file the repository kept before (`RELEASE_STATE.md` and its script) is retired onto the ledger in
   the same run: its current rows become `confirm` events, and the release doc names the ledger instead.

## Step 7 - Re-sync (existing adoption, canon moved)

Staleness, from the compliance gate (`SZA-CANON03`, always a warning - RULE-DELIVERY rule 5):

- Digest equal -> nothing to do, the stamp included: a version moved without a digest change is not written
  by hand (REPO-STAMP rule 8).
- Digest differs -> **warn**, at any age. The finding ends with `changed rule docs: <names>`: re-read exactly
  those documents and reconcile against them. Where it says `unknown` (a stamp written before `canon.docDigests`
  existed), re-read every rule doc this once. Then write `canon.version`, `canon.coreDigest`, `canon.docDigests`
  and `canon.reconciledOn` through this run (step 3), so the next re-sync is named.
- Neither a version gap nor the stamp's age decides anything: the gate reports the age and judges the digest.

When `CONTRACTS.md` is among the changed docs, the re-sync includes a `contract-sync` run - a change
there changes what the repo owes the catalog, and reading it is not the same as doing it.

If day 0 of the task flow or the uniform launchers (`r1`-`r3`, `rs`, `rm`, `rw` beside `r0`) are missing, run
step 6a.

Note the digest deliberately covers the **rule docs only** - not `README.md`, not the spread prompt, not
`contrib/`. A change to one project's own record must never mark all eight repos stale.

## Step 8 - Verify with evidence

Run the repo's build and gates. Cite exit codes and output. **No completion claim without a fresh run.**
Re-run the compliance gate and show the before/after counts. With the installed plugin and a
scaffolded forwarder, run `pwsh -NoProfile -File tools/harness.ps1 check-compliance`.
For a bootstrap run, use the gate command from step 1.

## Step 9 - Record and commit

- Update `rules/contrib/<repo>.md` in place: rewrite every fact, channel row, delta and open question this run
  changed, and delete the ones it settled. Never append a dated section to that file or under
  `rules/contrib/history/`; what changed and what remains goes into the report.
- Commit **in the target repo** per its conventions - English message, co-author trailer. Push only if the
  repo's flow requires it.
- File the canon fixes you found as tickets in the canon (`spec-draft.ps1 -Project canon`) and cite their ids in
  the report; a canon session decides and applies them.

---

## Done means

- [ ] `.sza-canon.json` exists at the repo root, complete, with a freshly computed digest.
- [ ] The agent-rules file points at the canon and restates nothing that has a canon home.
- [ ] The always-loaded agent-rules set is within the 20,000-character budget (hard limit 40,000, `SZA-RULES07`),
      area files stay below 40,000 characters (`SZA-RULES08`), and `AGENTS.md` carries the area-rules paragraph
      whenever `.claude/rules/` exists (`SZA-RULES09`).
- [ ] Every divergence is either fixed or recorded as a DIVERGE delta with its reason.
- [ ] Every open question from the contrib record is closed or explicitly carried forward with an owner.
- [ ] Shared contracts: `contract-sync` ran on this repo, or the record says in one line that it holds none.
- [ ] The release package plan is either standing up with all six decisions recorded and its reconcile on the
      ticket store's single write path, or skipped with a one-line reason.
- [ ] Day 0 of the task flow stands (profile, ledger, plan files, template, launchers) and pq register ran, or
      its printed instruction is in the report; the spec commands are registered (its step 5), the printed line cited.
- [ ] The release ledger stands (step 6b): `channels.json` declares every channel of the stamp, the build script
      records its builds, `import` and `probe` ran and their outputs are in the report.
- [ ] The repo's own gates pass, with exit codes cited.
- [ ] The compliance gate's error count is zero, or every remaining error has a recorded exemption.
- [ ] The facts record is current.
- [ ] Needed canon fixes are filed as tickets in the canon (ids in the report), and the canon itself was not edited.

## Guardrails

- One repo per run. Never batch several - each has its own gates and its own commit.
- The canon is read-only here, except this repo's contrib record.
- Never invent a fact for the stamp. A tag regex comes from the release script; the site root comes from the
  Pages API. An unknown value is asked about once, then written down.
- Adding a product to the hub is an owner decision, not a consequence of adopting the canon.
