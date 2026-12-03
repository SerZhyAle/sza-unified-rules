---
name: consolidate
description: 'Run a fast canon consolidation round on open contract proposals and canon tickets using consolidate-prep.ps1 and consolidate-close.ps1, with optional deploy. «раунд консолидации», «прими предложения», «принять предложения и задеплоить», «консолидация контрактов».'
---

# Consolidate - fast canon consolidation round

Canon repository (`sza-unified-rules`) only, and only on the owner's order. Asked from any other repository, say that
the round runs in the canon and stop.

Authority: [CONTRACTS.md](../../rules/CONTRACTS.md) §4, [AI_USAGE.md](../../rules/AI_USAGE.md) §1,
[INVARIANTS.md](../../rules/INVARIANTS.md) items 4 and 10, and the full policy in
[contract-sync](../contract-sync/SKILL.md#consolidation-round---deciding-the-open-proposals).

## Step 1 - Prep

Run one startup command from the canon root:

```powershell
pwsh -NoProfile -File tools/consolidate-prep.ps1 -Acquire -Json
```

- Without `-Acquire`, the script is read-only and takes neither `contracts-writer.lock` nor the opening catalog snapshot.
- With `-Acquire`, it acquires `tools/contracts-writer-lock.ps1` (exit `4` means another live session holds it - wait
  and retry), commits the opening catalog snapshot, runs `tools/check-contracts.ps1 -Json`, and reports every open
  `PROPOSAL-*.md` (target contract ids, versions, mirror files, `SIZE_BUDGET.md` caps, `function-parity` links, line
  endings), open canon `Draft` and `BlockQuestions` tickets, the next `_meta/CONSOLIDATION-<date>*.md` path, and pending
  canon changes.

## Step 2 - Decide and edit

For each open proposal and recommendation-eligible canon ticket:

1. Apply the researched recommendation without asking (`applied by recommendation`; never speak as the owner).
2. Amend the contract document (and any domain `README.md` mirror), raise its version per `_meta/VERSIONING.md`, add
   the dated document-log row, set the proposal's status line, and update any needed adoption notes. Preserve each
   file's existing line endings.
3. Ask once, grouped, only for items with no recommendation or owner-only decisions
   ([AI_USAGE.md](../../rules/AI_USAGE.md) §1). Anything skipped stays `proposed`.

## Step 3 - Close

Write a compact JSON manifest in `temp/consolidate-<date>.json`:

```json
{
  "title": "Short round title",
  "decisions": [
    {
      "proposal": "domain/PROPOSAL-YYYY-MM-DD-topic.md",
      "applied": "Accepted by recommendation",
      "alternative": "Keep previous behaviour",
      "produced": "CONTRACT-ID 1.2"
    }
  ],
  "owed": [
    {
      "project": "repo-key",
      "slug": "short-slug",
      "text": "Full Draft request text",
      "summary": "One-line summary for CONSOLIDATION record"
    }
  ]
}
```

Optional fields: `date`, `ticket`, `summary`, `otherConsumersNote`, `commitMessage`.

Run the single closeout command:

```powershell
pwsh -NoProfile -File tools/consolidate-close.ps1 -ManifestPath temp/consolidate-<date>.json
```

- Pass `-DryRun` to validate the manifest, catalog and diff without writing files, drafting tickets, committing or
  releasing the lock.
- Pass `-AllowOpen` only when proposals intentionally remain `proposed`.
- Pass `-Deploy` **only** when the owner explicitly ordered a canon deploy in this request (invariant 4); otherwise
  leave it off so `deploy.ps1` is not invoked.

The script runs `check-contracts.ps1 -Render`, verifies `check-contracts.ps1` and `git diff --check`, drafts owed
tickets through `tools/harness/portfolio/spec-draft.ps1`, writes `_meta/CONSOLIDATION-<date>*.md` in LF, re-checks the
catalog, commits the closing snapshot, releases `contracts-writer.lock`, and runs `deploy.ps1 -Yes` if `-Deploy` was
passed.

## Step 4 - Report and end

Report the decisions under **applied by recommendation** with each alternative, the drafted tickets, anything left open
or asked, and the deploy result if requested. Do not start a second round in the same session.
