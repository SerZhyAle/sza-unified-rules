---
name: consolidate
description: 'Run a canon consolidation round on open contract proposals and canon tickets, with optional deploy. Triggers: «раунд консолидации», «прими предложения».'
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

- Without `-Acquire`, the script is read-only. With `-Acquire`, it takes `contracts-writer.lock` (exit `4`: wait
  and retry), commits the opening catalog snapshot, runs `check-contracts.ps1 -Json`, and lists open proposals,
  open canon `Draft`/`BlockQuestions` tickets, the next `_meta/CONSOLIDATION-<date>*.md` path, and pending changes.

## Step 2 - Decide and edit

For each open proposal and recommendation-eligible canon ticket:

1. Apply the researched recommendation without asking (`applied by recommendation`; never speak as the owner).
2. Amend the contract document (and any domain `README.md` mirror), raise its version per `_meta/VERSIONING.md`, add
   the dated document-log row, set the proposal's status line, and update any needed adoption notes. Preserve each
   file's existing line endings.
3. Ask once, grouped, only for items with no recommendation or owner-only decisions
   ([AI_USAGE.md](../../rules/AI_USAGE.md) §1). Anything skipped stays `proposed`.
4. **Weekly batch for agent process-rule proposals:** accept agents' process-rule proposals in one round a week.
   Each names one metric it should move, deletes at least as much text as it adds (removing replaced text in the
   same edit), and is reviewed after about 2,000 closed tickets (by count, not date) for removal if the metric
   did not move. Machinery defects, data loss, money, safety, and the owner's own orders do not wait.
5. **Vision stories:** move each good entry under `## Vision scenarios` in `rules/contrib/*.md` into
   `rules/vision/scenarios.md` (a new story takes the next free number of its group, an id is never reused, doubles
   are merged), a habit into `rules/vision/habits.md`; then delete it from the record. `rules/VISION.md` itself changes only on the owner's word.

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

- `-DryRun`: validate without writing; `-AllowOpen`: allow proposals to stay `proposed`; `-Deploy`: **only** on
  explicit owner deploy order (invariant 4). The script renders and checks the catalog, drafts owed tickets, writes
  `_meta/CONSOLIDATION-<date>*.md`, commits the closing snapshot, releases the lock, and deploys if `-Deploy`.

## Step 4 - Report and end

Report the decisions under **applied by recommendation** with each alternative, the drafted tickets, anything left open
or asked, and the deploy result if requested. Do not start a second round in the same session.
