---
# Contribution: KnC (overlays B + A + E, shared Kotlin Multiplatform core) -> Unified_Rules
Source repo: P:\MIX\KnC | Date: 26-12-05
Read: NEW_PROJECT_CHECKLIST, PLATFORM_OVERLAYS, REPOSITORY_LAYOUT, CONTRACTS; deduped against: contrib/fastmediasorter_mob_v2.md, contrib/fastmediasorter_web.md
---

> **Keep this note in the record.** Current facts, edited in place. Never append a dated section to this file,
> and append nothing under `history/` either: those files are frozen ([the rules of that folder](history/README.md))
> and are not reading for a task. A delta the core absorbed, a candidate that was applied or refused and a
> question that was answered are deleted here.

KnC (KnC: Kryvavitsa and the Monster) is the mini-game of FMS_A split out into standalone apps by FastMediaSorter
Android ticket S4859 (decision AD-02: one repository). The repository holds a shared Kotlin Multiplatform game core,
the content, and one native client per platform: KNC_A (Android) and KNC_A_WEAR (Wear OS) are the app names of the
Android and Wear clients inside the one repository, with a Windows desktop client and a web client beside them.
The logic is taken from FMS_A (the S4859 baseline); the history, and possibly mods and graphics, from the earlier web
game `KnC_26`. Genuinely new here: the first repository whose clients share compiled code across Android, JVM desktop
and JavaScript while releasing independently. The canon describes the
[shared-core multiplatform shape](../PLATFORM_OVERLAYS.md#shared-core-multiplatform-clients).
A new repository, created on 2026-11-24; nothing ships yet.

## Overlay facts (verified against this repo)

- **Public-vs-local boundary (`REPO-LAYOUT` 0.12 rule 8, `RELEASE-LEDGER` 0.3).** Adopted on day 0: `.gitignore` covers local agent rules (`CLAUDE.md`, `AGENTS.md`, `GEMINI.md`), `.claude/`, `memory/`, `.sza-canon.json`, `.sza-profile.json`, `docs/contracts/`, `docs/DOCUMENT_REGISTRY.jsonl`, `docs/releases/`, `PLAN/`, `dev/`, `temp/`, `logs/`, `DOWNLOADS/`, `.secrets/`, and `r0..rw.*` / `tools/harness.ps1` (`check-public-repo-contents.ps1` exits 0).

- **Source root & release-mechanics.** None yet. The decided layout is `core/` (Kotlin Multiplatform: common, jvm,
  android, js), `content/`, `android/`, `wear/`, `desktop/`, `web/` and, when the leaderboard starts, `server/`; the
  first implementation tickets create it. (evidence: the repository holds only the root files and the task-flow files
  on 2026-11-24; S4859 `architecture-decision.json` AD-02)
- **Version shape.** No tag cut yet; the shape is decided. Every build carries a `rulesVersion` and a `contentVersion`,
  and a saved run records both (S4859 check AC-VERSION-STAMP); the tag per edition is `v`, `wear-v`, `desktop-v`, `web-v`
  + `YY.MMDD.HHmm`. (evidence: the stamp's `versionShape`, owner approval of 2026-12-04 recorded in the repo's rules
  file section 4)
- **Channels + listing files.** Play (`publishing/play/`), Microsoft Store (`publishing/msix/`), winget (`publishing/winget/SZA.KnC.template.yaml`), and static site (`site/`, origin `https://knc.sza.od.ua`, Pages workflow `.github/workflows/pages.yml`, renderer `tools/site/render-site.ps1`, fast gate `scripts/quality/check-site.ps1`). Live publication waits for the authorized release flow.
- **Promotion campaign.** Ticket `KNCGAM-0035` (`Draft`, gated on first public release) holds the `PROMOTION.md` §8 baseline, positioning worksheet (`publishing/promotion/positioning.json`), social cards (`1200x630` and `1280x640`), 4PDA Android/Windows thread plans, and telemetry-free measurement plan.
- **Frozen anchors.** Public identities approved 2026-12-04 and recorded in `publishing/identities.json` (evidence:
  the repo's rules file section 3): GitHub slug `SerZhyAle/knc`, Play `applicationId` `com.sza.knc`, winget
  `PackageIdentifier` `SZA.KnC`, web origin `https://knc.sza.od.ua` with `/play/` and `/privacy/`. The remote is not
  created and nothing is pushed until the owner asks in a session; the console-side reservations (Play app, MSIX
  `IdentityName`/`StoreId`) are made by the first release tickets before any upload.
- **Editions + parity mechanism.** Base product: the Android phone client (overlay B). Editions: `wear` (overlay B),
  `desktop` (overlay A), `web` (overlay E), each released on its own schedule (S4859 Q-PUB-01). Parity is held by the
  shared `core/` and by the captured reference cases RC-* run on the jvm, android and js targets, not by a PARITY.md;
  the difference kept on purpose is the round watch board geometry (S4859 Q-PAR-03, the ROUND_FIXED game type).
  (evidence: S4859 decisions AD-01 to AD-10 and checks AC-REFERENCE-CASES, AC-SEED-DETERMINISM, AC-VARIANTS)

## Channel-matrix rows (this project)

None yet.

## Deltas by document

None yet - the repository has not met a rule that needs a delta.

## No delta

Not assessed: nothing is built, so no rule document has been exercised.

## Shared contracts

The catalog holds an initial `ABOUT-PAGE` (1.1, `pending`, tickets `KNCGAM-0018`, `KNCGAM-0019`) adoption row; all remaining applicable contracts and their registry rows are covered by `KNCGAM-0002` and `KNCGAM-0022`. When the leaderboard server starts, its wire and the replay check (the server recomputes a score from the move log with `core/`) are a shared shape and move into the catalog first; the reference cases captured from FMS_A are the starting vectors.

## Open questions for the owner

- The GitHub remote of `SerZhyAle/knc`: the public name and identities are approved (2026-12-04,
  `publishing/identities.json`); the remote itself is not created and nothing is pushed until the owner asks in a
  session.
- The order of the twenty-two tickets `KNCGAM-0001`..`KNCGAM-0022` (filed in dependency order, with `KNCGAM-0017`,
  `KNCGAM-0021` and `KNCGAM-0022` covering launcher, repo structure/CI and contract/canon alignment; the owner moves
  rows in `PORTFOLIO_QUEUE.md`). The release ledger is hooked by `KNCGAM-0010` and the registry rows by
  `KNCGAM-0002` and `KNCGAM-0022`; nothing builds yet, so neither is set up.
