---
# Contribution: filler_mob (overlay B, phone and Wear OS apps, no contract of its own) -> Unified_Rules
Source repo: P:\ANDROID\filler_mob | Date: 2026-11-10, facts re-verified 2026-12-23 (CANONR-0732)
Read on 2026-12-23: the product's `CLAUDE.md`, `.claude/rules/` (owner-decisions, release, docs-contracts), `.sza-canon.json`, `.sza-profile.json`, `phone/build.gradle.kts`, `settings.gradle.kts`, both manifests, `dev/releases/`, `docs/play/PLAY_RELEASE_RECORD.md`, `PLAN/RELEASE_QUEUE.md`, `.github/workflows/pages.yml`, the catalog registry rows `filler-mob`; GitHub releases and repository homepage (`gh`), and HTTP status of the landing, the Play page and the SourceForge project. Deduped against: contrib/tourist_mob.md, contrib/streamsplayer_mob.md, contrib/fastmediasorter_mob_v2.md.
---

Filler for Android: the local-storage Filler of FastMediaSorter (upstream ticket S4521, `fastmediasorter_mob_v2.md`) as an independent product with a phone app and a watch app and its own release lifecycle. The third Android extraction after StreamsPlayer and Tourist (`streamsplayer_mob.md`, `tourist_mob.md`), so almost all overlay-B material is CONFIRM of those records. New against the siblings: the repository was born as a bootstrap with a stamp that supported scheduler discovery only, and adoption was completed by a ticket afterwards instead of at commit one.

Public and released: Google Play (production), GitHub Releases, a SourceForge mirror and a GitHub Pages site.

> **Keep this note in the record.** Current facts, edited in place. Never append a dated section to this file,
> and append nothing under `history/` either: those files are frozen
> and are not reading for a task. A delta the core absorbed, a candidate that was applied or refused and a
> question that was answered are deleted here.

## Overlay facts (verified against this repo, 2026-12-23)

- **Source root & release mechanics.** Gradle modules `phone`, `wear` and `filler-core` (shared logic and tests), stamp logic in `buildSrc/`. Tickets are `FILLER-NNNN` in `PLAN/` (ids `S0001`..`S0058` survive on tickets closed before the prefix migration). `PLAN/` and its archive are local and ignored by Git (owner, 2026-11-16). Harness run from the plugin through `tools/harness.ps1`; root launchers `r0.ps1`..`rw.ps1`; `a.ps1` is the one command to build and check. Local glue (document registry, contract pointers, release ledger) is under the gitignored `dev/`. `site/` is published; release tooling is `tools/release/` (preflight, update proof, contract catch-up, Play checks).
- **Version shape.** PACKAGE-VERSIONING Android profile, phone and watch bands; stamped by `buildSrc` from the clock, never typed. Tags `^v\d+\.\d+\.\d+\.\d+$` (`v` plus versionName); cut so far: `v2.61.1272.253`, `v2.61.2032.158`. Release packaging is refused without a pinned version pair.
- **Channels + listing files.** Google Play (phone and watch in one listing), GitHub Releases (signed phone and watch APKs with `.sha256`) and SourceForge, the last two since the owner's reversal of 2026-11-22 (FILLER-0061). The stamp's `channels` lists `github` and `play` only. Listing sources `docs/play/PLAY_LISTING*.md` in thirteen languages (`tools/locale/locales.json`), `PLAY_DATA_SAFETY.md`, screenshots; icon and feature graphic are render targets of `tools/store/render-store-assets.ps1`.
- **Frozen anchors.** Application id `com.sza.filler` for both apps; the debug variant adds `.debug`. Play App Signing with the product's own app signing key plus a separate upload key (the upload key also signs the GitHub APKs); both keys exist since 2026-11-17 under `P:\ANDROID\Filler_credentials`, outside the tree, and are registered for Android developer verification. License MIT. Store name "Filler: Fill Storage Space".
- **Editions + parity mechanism.** None - single edition, `shapes: []`, `editions: []`, no flavor. Parity with FastMediaSorter's Filler is tracked by the committed port ledger `docs/port-ledger.jsonl` with a SHA-256 drift check (`tools/port-ledger`, `PORT-LEDGER` 0.1) and `docs/SPECIFICATION_SYNC_MODEL.md`.
- **Permissions.** No `INTERNET`. The manifests declare foreground service (`dataSync`), notifications and wake lock, the phone also boot-completed; the `ACCESS_NETWORK_STATE` that WorkManager merges is removed. The stamp has `sensitiveAccess: false`.

## Channel-matrix rows (this project)

Format: Channel | Trigger | Cost | Auth | Signer | Listing source | Frozen anchor | Verify live

- **Google Play, "Filler: Fill Storage Space", phone and Wear OS** | two AABs in one edit through the Play API, then review submission in Console, on the owner's order | [PUBLIC] | owner's personal developer account; publisher service account | Play App Signing, separate upload key | `docs/play/PLAY_LISTING*.md`, `PLAY_DATA_SAFETY.md`, graphics in `docs/play/` | `com.sza.filler` | public page HTTP 200 (2026-12-23); `2.61.2032.158` approved and live on `production` and `wear:production` (release record, 2026-12-19). First publication took two rejections (watch splash icon; listing did not name the watch tile).
- **GitHub Releases** | `v*` tag and release assets, part of the owner-ordered release | [PUBLIC] | owner's `gh` | upload key | release notes | `SerZhyAle/Filler_Android`, `v` tags | `v2.61.2032.158` is Latest with phone and wear APKs and their `.sha256` (2026-12-23)
- **SourceForge `filler-android`** | files mirror the GitHub release; Git import at mount point `git` (`SOURCEFORGE-CHANNEL`) | [PUBLIC] | the owner's account; creation and imports need the owner's go | the same APKs | repository positioning text | URL name `filler-android` | project HTTP 200, `/v2.61.2032.158/` listed (2026-12-23)

The generic rows of CHANNEL_MATRIX need no change.

## Public presence

- **GitHub.** Public `https://github.com/SerZhyAle/Filler_Android`, branch `main`, homepage set to the site.
- **Site.** `https://serzhyale.github.io/Filler_Android/`: landing, privacy and 404 pages in thirteen languages (en, ru, uk hand-written, the rest rendered), deployed by `.github/workflows/pages.yml` (check on Windows, deploy on Linux) on the owner's push. Root and `privacy.html` answer 200. The stamp's `site.pages` still lists only the three privacy pages.
- **Removed app on the same account.** "Filler" `ua.od.sza.filler` (2018) was removed by Google; `com.sza.filler` is its new version.

## Deltas by document

### CONTRACTS.md
- The product owns no contract. It is bound by the catalog rows `filler-mob` (repository, Android, site, Play, SourceForge and install-trust contracts), many of them `partial` with dated exceptions; pointers in `dev/contracts/`. The registry is the ledger of what is met.

### RELEASE_AND_DISTRIBUTION.md section 8
- CONFIRM with a sibling DIVERGE: the harness release plan is used as shipped (`RELEASE_QUEUE.md`, `RELEASE_READY.md`, `RELEASE_QUEUE_DONE.md`, package number from the marker); `PLAN/` is local, so the plan exists on one machine only.

### RELEASE-LEDGER
- Adopted under `dev/releases/` while the stamp says `ledgerShape: "none"`. The rendered ledger (read 2026-12-23) still shows Play production as submitted and the watch as rejected, behind the release record.

### REPOSITORY_LAYOUT.md
- One permanent exemption, `SZA-LAY08` for `tools/` (FILLER-0128, owner-approved 2026-12-15).

### TESTING_AND_QA.md section 2
- The product names its tiers in `CLAUDE.md` section 6: fast gates through `.\a.ps1 <name>`, Gradle builds, preflight and live Play checks at release; `a.ps1` refuses release-tier commands in an agent shell without `FILLER_TIER=Release`.

### No delta
INVARIANTS, NEW_PROJECT_CHECKLIST, DEVELOPMENT section 8, SECURITY_AND_PRIVACY.

## Vision scenarios

Answered by filler-mob:FILLER-0282 on 2027-01-01. Filler stays outside the circle: no link, no account, no network. Its part is the
free space of the device it runs on, and it meets two devices of one person only as a phone and the watch on the wrist. Filling a
linked device from afar belongs to FMS Android, which carries the same Filler.

- **Before a trip I fill the free space of my phone and my watch, put the phone on the charger and am told when it is done.**
  Devices: phone, watch. Level: `gap`. Proof: both apps fill with the screen dark and delete what they wrote (phone
  `ManualFillService.kt`, watch `FillerRunService.kt`); the background fill of the phone was not tried on a device yet. Missing:
  neither app says that a fill has ended, filler-mob:FILLER-0289.
- **At night my old videos move from the phone to the computer at home, and the space they left is filled once and freed again.**
  Devices: phone, home computer. Level: `listed`. Proof: fms-a: `file-operations.scheduled-operations-over-exchange-and-drive` and
  `file-operations.scheduled-fill-free-space`, or Filler's own schedule for the second half. Weak place: the two start times do not
  know of each other, so a long move can still be running when the fill begins.

## Open questions for the owner

- **Next release.** The all-fronts release FILLER-0145 has the owner's go of 2026-12-20 and waits for an attended `/release` session.
