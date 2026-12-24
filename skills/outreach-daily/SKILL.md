---
name: outreach-daily
description: 'Daily outreach pass over store reviews, forum threads, promos, and release posts via the shared registry. Triggers: outreach daily, «ежедневный проход», «отзывы и форумы».'
disable-model-invocation: true
---

# Outreach Daily - portfolio monitoring, triage, and routed actions

Unified daily-minimum pass over declared markets, forums, promotions, replies, and release posts backed by `OUTREACH-REGISTRY 0.1` (rules 1-7; see [OUTREACH-REGISTRY.md](../../docs/contracts/OUTREACH-REGISTRY.md)). It composes existing workflows rather than duplicating them:

- Posting and reply authority: [PROMOTION.md](../../rules/PROMOTION.md) §1 rules 4-9
- Public feedback and read-only daily monitoring: [SUPPORT_AND_FEEDBACK.md](../../rules/SUPPORT_AND_FEEDBACK.md) §4 & §6
- Forum monitoring and factual replies: [thread-monitoring.md](../promote/references/thread-monitoring.md)
- Release-anchored thread updates: [thread-updates.md](../promote/references/thread-updates.md)
- Promotion campaign planning: [promote](../promote/SKILL.md)

Every automated and headless run is **read-only**: it detects, records, and drafts only. It never publishes an outward post without the required owner approval for that venue and action.

## Step 1 - Run the daily cadence entry point

Run the portfolio daily watch (and optional signed-in console pass when Chrome is available) with the shared registry path. Both scripts resolve relative to `${CLAUDE_PLUGIN_ROOT}` in consumer sessions:

```powershell
pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/tools/daily-watch.ps1" `
    -OutreachRegistryPath "<portfolioRoot>/outreach-registry.json" `
    -Json
```

When ingesting release/promo/channel declarations alongside a signed-in console read (or an offline `-DryRun`):

```powershell
pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/tools/daily-console-pass.ps1" `
    -TargetsPath "<targets.json>" `
    -ReleasesJsonPath "<releases.json>" `
    -PromoReportPath "<promo-weekly.md>" `
    -ChannelsJsonPath "<channels.json>" `
    -OutreachRegistryPath "<portfolioRoot>/outreach-registry.json" `
    -Json
```

Inspect the store summary without collapsing failures into zero counts:

```powershell
pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/tools/harness/outreach/store.ps1" `
    -Path "<portfolioRoot>/outreach-registry.json" -Summary -Json
```

## Step 2 - Check source health and freshness

Per source in `sourceStatus`, check `lastSuccessfulObservedAt`, `lastObservedAt`, and `lastState`:

- **Stale / overdue**: any declared source whose `lastSuccessfulObservedAt` is older than 24 hours (daily minimum) must be reported by name with its timestamp.
- **`unavailable`**: network failure, timeout, unloaded console page, or parser failure. Never report as zero reviews or zero replies.
- **`access-restricted`**: signed-out session, login-required page, CAPTCHA, JS challenge, anti-bot gate, or HTTP 401/403/407/429. Stop at the gate, surface it as **A→O** / **O**, and never attempt to bypass it.
- **Manual entries preserved**: automated ingests enrich missing fields only and keep manually entered `state`, `provenance`, `approvalRef`, and `notes` intact.

## Step 3 - Triage findings idempotently

Classify every new or changed record from the registry before routing:

| Finding | Classification | Allowed path |
| --- | --- | --- |
| Bug, crash, ANR, regression report | Defect | Dedup against open tickets and draft/file a ticket in the owning project queue ([SUPPORT_AND_FEEDBACK.md](../../rules/SUPPORT_AND_FEEDBACK.md) §4). |
| Store review needing response | Review reply | Draft an honest reply (no promised fix or date). Outward posting requires owner approval (**A·GO** / **O**). |
| Clear factual question in forum thread | Factual question | Verify claims against the released tag; draft in the thread's language. Follow [thread-monitoring.md](../promote/references/thread-monitoring.md) and [PROMOTION.md](../../rules/PROMOTION.md) §1 rule 9 (attended Chrome auto-reply allowed only on Ru-Board and 4PDA; Reddit, DEV.to and Hsoub I/O stay **O**). |
| Moderator post, dispute, hostile or ambiguous question | Escalation | Route to **O** only. Never auto-reply or argue. |
| New release on a live product thread | Release post | Route to [thread-updates.md](../promote/references/thread-updates.md) (at most once per calendar month per thread, only when a release shipped). |
| Promotion opportunity or campaign record | Promotion | Route to [promote](../promote/SKILL.md); record as `drafted` / `pending-approval`. |

## Step 4 - Enforce approval and compliance gates

Before any outward record (`reply`, `promotion`, `release-post`) moves to `state = "published"` in the registry:

1. Verify `provenance.approvalRef` is non-empty and quotes the owner's go (or standing authority record for attended factual replies on Ru-Board and 4PDA).
2. Re-check live venue rules, zero competitor names, and no unrequested AI labels ([PROMOTION.md](../../rules/PROMOTION.md) §1 rules 4-5).
3. Record every outward attempt and its verifiable URL or confirmation text back into the registry idempotently by canonical `sourceId`.
4. Never bypass sign-in, 2FA, CAPTCHA, anti-bot controls, moderation queues, or platform restrictions.

## Step 5 - Report the daily pass

Output a concise report naming:

- Date/time (UTC) and registry path used;
- Per-source health table showing `lastSuccessfulObservedAt`, current state, and any `unavailable` or `access-restricted` sources (never omitted or folded to zero);
- New defects/tickets filed or matched;
- Pending drafts and items waiting on owner approval (**A·GO** / **O**);
- Due monthly thread updates and published/updated records since the previous pass.
