# Forum thread monitoring and reply workflow

Reference for the [promote](../SKILL.md) skill. Tracks active portfolio discussion threads across venues, detects new
comments and moderation changes, and routes each finding into either an attended factual reply or owner-only review
under [PROMOTION.md](../../../rules/PROMOTION.md) §1 rule 9 (owner, 2026-12-12).

---

## 1. Unified thread inventory

All active portfolio forum threads are collected into one deduplicated inventory and stored in
`PLAN/reports/forum-threads-state.json`:

1. `pq releases -Json` (`threads` entries declared via `forum-<venue>` release-ledger channels)
2. `PLAN/reports/promo-weekly.md` section 3 ("Published Topics and Verifiable Links")
3. `PLAN/DONE/CANONR-0256_4pda-product-threads/THREADS_LEDGER.md` (live 4PDA topics)

Each thread is normalized to a canonical ID (`ruboard:<forum>:<topic>`, `4pda:<showtopic>`, `devto:<user>/<slug>`,
`hsoub:<postId>`, `reddit:<sub>:<postId>`), stripping `#entry...` anchors so a topic recorded in multiple places is
tracked once.

---

## 2. Venues, monitoring modes, and reply authority

| Venue | Thread language | Anonymous HTTP behaviour | Monitoring mode | Reply authority |
| --- | --- | --- | --- | --- |
| **DEV.to** | `en` | Forem JSON API (`dev.to/api/articles/<user>/<slug>` and `/api/comments?a_id=<id>`) works publicly | Public API | **O** (owner only - DEV.to AI-assisted promo rules) |
| **Hsoub I/O** | `ar` | Public HTML embeds Schema.org `commentCount` and Arabic moderation banner | Public HTTP | **O** for all replies (posting form forbids generated text, rule 3); detection only |
| **Ru-Board** (`forum=5`) | `ru` | Anonymous GET returns HTTP 200 browser-check page (`Проверка браузера`, ~14 KB, no topic text) -> classified `needs-chrome` | Attended signed-in Chrome (`vika2014`) + Gmail fallback | **A (attended Chrome)** for factual user replies; **O** for moderators/ambiguous |
| **4PDA** | `ru` | Anonymous GET returns HTTP 403 -> classified `needs-chrome` | Attended signed-in Chrome (`SZA`) + Gmail fallback | **A (attended Chrome)** for factual user replies; **O** for moderators/ambiguous |
| **Reddit** | per subreddit (`en`, `uk`, `fr`, `es`, `en-IN`) | Plain GET returns 403/429 or an anonymous JS challenge shell (`Reddit`, no `<shreddit-post`) -> classified `not-checked` | Plain public HTTP GET + Gmail fallback; never bypassed or automated | **O** (owner only - browser tool refuses `reddit.com`) |

- **Never misread a browser check as healthy topic content:** `Проверка браузера` on Ru-Board and the JS challenge
  shell on Reddit do not expose comments and must never be counted as `0 comments`.
- **Never bypass gates:** CAPTCHA, anti-bot checks, Cloudflare, and tool-refused domains (`reddit.com`) are never
  automated or routed around.
- **Gmail fallback (`-CheckGmail`):** runs read-only `gmail search` for venue notification emails and degrades cleanly
  to `status: "unavailable"` when `gmail` is not signed in or missing.

---

## 3. Running the watcher

- **Portfolio command:** `pwsh -NoProfile -File PLAN/reports/watch-forum-threads.ps1` (supports `-Json`, `-Quiet`,
  `-Offline`, `-DryRun`, `-ChromeSnapshotPath <json>`, `-DraftDir <dir>`).
- **Portable core script:** `tools/forum-thread-watcher.ps1` (carries no portfolio path literals; inputs come via CLI
  parameters).
- **Cadence and idempotency:** runnable on demand or on a recurring schedule. When nothing changed since the last
  snapshot (same thread states, comment counts, last comment IDs, moderation states, and Gmail alert IDs), the watcher
  exits `0` without rewriting the state file (`NO_CHANGE`). HTTP `404`/`410`/`5xx` or network errors exit `1`.
- **Attended Chrome snapshot (`-ChromeSnapshotPath`):** an attended session inspecting Ru-Board or 4PDA in signed-in
  Chrome may export observed counts/authors/moderation flags as JSON (`items` array with `id` or `url`, `state`,
  `commentCount`, `lastCommentId`, `lastCommentAuthor`, `lastCommentAt`, `isModerator`, `ambiguous`,
  `moderationNote`, `snippet`) so the watcher merges those counts and generates reply routing/drafts.

---

## 4. Reply workflow and pre-post checks

When the watcher detects new comments or moderation state changes, it routes each item:

- `auto-reply-attended-chrome` (**A**, attended signed-in Chrome only): factual user questions on **Ru-Board**
  or **4PDA**. Headless `pq` passes detect and write triage drafts (`-DraftDir`), never post.
- `draft-for-owner` (**O**): any comment on **Reddit**, **DEV.to** or **Hsoub I/O**.
- `escalate-owner` (**O**): any message to or from a **moderator**, any moderation state change, or any **ambiguous or
  disputed** question on any venue.

Mandatory checks before posting any factual reply in attended Chrome:

1. Verify every factual claim against the product's **released tag/source** (`PROMOTION.md` §1 rule 4) - never against
   unreleased working-tree changes.
2. Re-read the target venue/section's **live rules** before posting (`PROMOTION.md` §6).
3. Write in the **thread's own language** (`ru` for Ru-Board/4PDA, `ar` for Hsoub I/O, `uk`/`fr`/`es`/`en` per thread).
4. Include **zero competitor names** (`PROMOTION.md` §1 rule 4) and **no unrequested AI label** (`PROMOTION.md` §1 rule 5).
5. Re-read the **last page** of the topic right before submitting so a post already answered by the owner or another
   session is never answered twice, then update the state snapshot.
