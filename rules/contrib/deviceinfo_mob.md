---
# Contribution: deviceinfo_mob (overlay B, phone and wear sibling modules, Google Play only, no contract of its own) -> Unified_Rules
Source repo: P:\ANDROID\deviceinfo_mob | Date: 2026-11-10, refreshed 2026-11-30 (DEVINF-0079)
Read: all 20 canon rule docs at 2026.11.30.2 (stamp coreDigest and 20-entry docDigests populated on 2026-11-30), adopt-canon and contract-sync skills, REPO-STAMP 0.14, HARNESS-PROFILE 0.24, REPO-LAYOUT 0.12, RULE-DELIVERY 0.13, RELEASE-LEDGER 0.3, TASK-FLOW 0.53, DOC-INTERNAL-QUALITY 0.14, GOOGLE-PLAY 0.7, PACKAGE-VERSIONING 0.11, ICON-SET 0.47; deduped against: contrib/filler_mob.md, contrib/tourist_mob.md, contrib/streamsplayer_mob.md, contrib/fastmediasorter_mob_v2.md
---

DeviceInfo for Android and Wear OS: the Device Information (System Info) sub-applications of FastMediaSorter (phone `SystemInfoActivity`, wear `SystemInfoScreen` and its contributor architecture, plus the battery work of FastMediaSorter S4529; `fastmediasorter_mob_v2.md`) as an independent product with its own release lifecycle, requested by FastMediaSorter S4528. The fourth Android extraction after StreamsPlayer, Tourist and Filler (`streamsplayer_mob.md`, `tourist_mob.md`, `filler_mob.md`). Two installable packages ship from one repository (`phone/` and `wear/`) under one frozen application id (`com.sza.deviceinfo`), with no watch face.

> **Keep this note in the record.** Current facts, edited in place. Never append a dated section to this file,
> and append nothing under `history/` either: those files are frozen
> and are not reading for a task. A delta the core absorbed, a candidate that was applied or refused and a
> question that was answered are deleted here.

## Overlay facts (verified against this repo, 2026-11-30)

- **Source root & release-mechanics.** Gradle modules `phone` and `wear` plus `buildSrc/` (the version stamp); tickets use `^DEVINF-\d{4}$` with `legacyTicketIdPatterns: ["^S\\d{4}$"]` (migrated by DEVINF-0055); specs in `PLAN/` (local and gitignored); harness run unmodified from the plugin through `tools/harness.ps1`; root launchers `r0.ps1`, `r1`-`r3`, `rs`, `rm`, `rw` and `a.ps1` alias launcher. Release helpers in `tools/release/` (`VersionStamp.ps1`, `check-version-parity.ps1`, `new-version-pin.ps1`, `read-package-info.ps1`, `check-play-upload.ps1`, `publish-play-release.ps1` with `PlayPublisher.ps1`, `read-play-public.ps1`); listing sources in `docs/play/`; landing rendered from `tools/site/landing/` by `tools/site/render-landing.ps1`; help rendered by `tools/help/render-help.ps1`; identity artwork rendered by `tools/identity/build-identity.ps1`. Portfolio entry: key `deviceinfo-mob`, rank 130.
- **Version shape.** PACKAGE-VERSIONING 0.11 Android profile, tag regex `^v\d+\.\d+\.\d+\.\d+$`, tag = `v` + `versionName`, first tag `v2.61.1151.340` pushed 2026-11-15 (S0014). Phone band `0..5` (10-min slot) and watch band `6..9` (15-min slot) under shared `com.sza.deviceinfo` are registered in `PACKAGE-VERSIONING` rule 3. `buildSrc` `VersionStamp.kt` and `tools/release/VersionStamp.ps1` are held equal by `tools/release/check-version-parity.ps1` (144 checks PASS).
- **Channels + listing files.** `channels: ["play", "github-releases", "sourceforge"]` in `.sza-canon.json` (Google Play primary; GitHub Releases APKs added 2026-12-02; SourceForge `deviceinfo-android` listed 2026-12-05 in `DEVINF-0060`, `Files` + `Git` at `git`, `v2.61.2030.023` APKs SHA-256 `MATCH` 2/2). Listing source is `docs/play/PLAY_LISTING.md` (en-US, ru-RU, uk), with `docs/play/PLAY_DATA_SAFETY.md` and `docs/play/PLAY_RELEASE_RECORD.md` beside it; graphics are render targets of `tools/identity/build-identity.ps1` and `tools/store/render-store-assets.ps1`.
- **Release ledger.** `RELEASE-LEDGER` 0.3 in local gitignored `docs/releases/` (`channels.json` for `phone` and `wear` across four Play tracks, `builds.json` populated by build hooks, `history.jsonl` with 5 events, `RELEASES.md` rendered).
- **Frozen anchors.** Application id `com.sza.deviceinfo` (shared by phone and wear, frozen 2026-11-13 when the Play Console app was created); product's own app signing key imported (SHA-256 `25:2C:D1..`) and separate upload key registered (SHA-256 `8D:CE:52..`) on 2026-11-15 (S0014), stored outside the tree in `P:\ANDROID\DeviceInfo_credentials`. No `applicationIdSuffix` on any build type.
- **Editions + parity mechanism.** Single edition (`shapes: []`, `editions: []`); `wear` is a sibling module. Phone has `store` and `restricted` flavors (`restricted` never ships). Coupling to FastMediaSorter is held by `docs/port-ledger.jsonl`, `docs/port-scope.json`, `docs/port-decisions.jsonl`, `docs/local-divergence-decisions.jsonl`, `docs/PARITY_MATRIX.md` and `tools/port-ledger/`.

## Channel-matrix rows (this project)

Format: Channel | Trigger | Cost | Auth | Signer | Listing source | Frozen anchor | Verify live

- **Google Play (Android), phone and Wear OS in one listing** | AAB upload via `tools/release/publish-play-release.ps1` (Shape 1 "One salvo", `GOOGLE-PLAY` 0.6 rule 31; offline-tested only, never run against Play) or Play Console on owner's order; first release `2.61.1151.340` (`261115134` phone, `261115138` wear) uploaded via Console on 2026-11-15 to internal testing and production | [PUBLIC] | Play Console personal account (`SZA_PLAY_SERVICE_ACCOUNT_JSON` present outside repo, API write access Unverified) | Play App Signing with product's own app signing key + separate upload key | `docs/play/PLAY_LISTING.md`, `docs/play/PLAY_DATA_SAFETY.md`, `docs/play/PLAY_RELEASE_RECORD.md`, `tools/identity/build-identity.ps1` | `com.sza.deviceinfo` + app signing / upload keys | internal tracks live 2026-11-15; production batch 1 review verdict, public listing 200 and update-over-prior-install open (S0014)

## Public presence

- **GitHub.** Public remote `https://github.com/SerZhyAle/DeviceInfo_Android`, branch `main`, MIT `LICENSE`. Local-only agent instructions, `.claude/`, `PLAN/`, `.sza-canon.json`, `.sza-profile.json`, `docs/contracts/`, `docs/DOCUMENT_REGISTRY.jsonl`, `docs/releases/`, `r*.ps1` and `tools/harness.ps1` are gitignored and untracked per `REPO-LAYOUT` 0.12 rule 8 (DEVINF-0079, 2026-11-30).
- **Site.** `https://serzhyale.github.io/DeviceInfo_Android/` deployed from `site/` by `.github/workflows/pages.yml` (`render-landing.ps1 -Check` and `check-help-map.ps1` gate the deploy). Pages: `index.html`, `ru/index.html`, `uk/index.html`, `privacy.html`, `privacy-ru.html`, `privacy-uk.html`, plus rendered help under `site/help/<locale>/` (permanent index `/help/en/`).
- **Google Play Console.** App "DeviceInfo", `com.sza.deviceinfo`, App, Free; public listing HTTP `200` across `en-US`, `ru-RU`, `uk` (`DEVINF-0014`, serving `2.61.1151.340` while batch 3 `2.61.2030.023` is under Google review in `DEVINF-0054`).
- **SourceForge.** `https://sourceforge.net/projects/deviceinfo-android/` (HTTP `200`, listed `2026-12-05` in `DEVINF-0060`, `Files` + `Git` at `git`, default `DeviceInfo_phone_2.61.2030.023.apk`).
- **Promotion campaign.** `DEVINF-0064` (`BlockQuestions`, updated `2026-12-08`): baseline and checkpoints (`metrics-2026-12-02.json`, `metrics-2026-12-05.json`, `metrics-2026-12-08.json`) via `tools/site/measure-promotion-metrics.ps1`; GitHub social preview live (`usesCustomOpenGraphImage: true`), host-root `robots.txt` lists DeviceInfo (`true`), Bing sitemap submitted, Google Play & SourceForge live, `pcqpcq/open-source-android-apps` PR `#623` merged, `AlternativeTo` submitted (`403` anonymously pending moderation), `Obtainium` kept as recipe, silent demo recorded locally (unpublished), `4PDA` (`showforum=550`) waiting on released build with `DEVINF-0096`, and `2026-12-08` live `/site-audit` (HIGH `3`, MED `8`) awaiting owner disposition.

## Deltas by document

### CONTRACTS.md
- CONFIRM: 24 adoption rows in `P:\Contracts\_meta\REGISTRY.md` section 2 under repository key `deviceinfo-mob` (all 22 legacy `DeviceInfo Android` rows re-keyed atomically on 2026-11-30 by DEVINF-0079; 21 current, 3 `partial` at current versions: `ABOUT-PAGE` 1.1, `GOOGLE-PLAY` 0.7, `PRODUCT-IDENTITY` 0.8; 0 behind, 0 pending, 0 unread, 0 unparsed). `tools/contracts/check-pointers.ps1` checks all 24 pointers against the catalog (0 mismatches). `DATA-LAYER-PAIR` stays a local internal declaration under `/deviceinfo/`.

### REPOSITORY_LAYOUT.md
- CONFIRM: `REPO-LAYOUT` 0.12 rule 8 and `RELEASE-LEDGER` 0.3 adopted on 2026-11-30 (DEVINF-0079): 36 tracked local-only files untracked via `git rm --cached` and gitignored without rewriting history; `check-public-repo-contents.ps1` and `check-compliance.ps1 -CheckTaskFlow` report `0 error(s), 0 warning(s)`. `DOC-INTERNAL-QUALITY` 0.14 item AA adopted: local `docs/DOCUMENT_REGISTRY.jsonl` pruned to 23 published-corpus rows; `tools/docs/check-docs.ps1` passes locally and exits 2 when absent. Exception E5 (non-prefixed Markdown names under `docs/`) stays in `REGISTRY.md` section 3.

### SECURITY_AND_PRIVACY.md
- CONFIRM: hosted privacy pages (`site/privacy*.html`), `sensitiveAccess: true`, `tools/docs/check-surfaces.ps1` holds permission and string-key parity across manifests, `docs/SECURITY_INVENTORY.md`, privacy pages and `docs/play/PLAY_DATA_SAFETY.md`.

### TESTING_AND_QA.md section 2
- CONFIRM: `.sza-profile.json` declares `commands.compileCheck` (added by S0038) for unattended passes touching compiled source; fast-tier gates run via `tools/check-fast.ps1 -Only <name>` and `a.ps1` refuses release-tier commands in an agent shell (exit 6) without `DEVICEINFO_TIER=Release`.

## No delta

INVARIANTS, NEW_PROJECT_CHECKLIST, PLATFORM_OVERLAYS (overlay B), DEVELOPMENT section 8, SITE_CONFIGURATION, UI_UX, SUPPORT_AND_FEEDBACK, PROMOTION, RELEASE_AND_DISTRIBUTION.

## Vision scenarios

Answered by deviceinfo-mob:DEVINF-0279 on 2027-01-01. DeviceInfo stays outside the circle: no internet permission, no account, no
server. It meets two devices of one person as the phone and the watch on the wrist. Of the hint in VISION section 8 ("battery, space and
heat of each of my devices, from any of them") it takes this pair only; computers and other phones belong to the programs of the circle.
The watch-to-phone report ran on a pair of emulators (deviceinfo-mob:DEVINF-0199, deviceinfo-mob:DEVINF-0205); no run on real devices is recorded.

- **My watch behaves oddly: I send all it knows about itself to my phone, read it there in large letters, search it and pass it on.**
  Devices: watch, phone. Level: `listed`. Proof: rows PM-030 and PM-048 of the product's parity matrix. Weak place: when it does not
  work, the watch names causes it does not know, deviceinfo-mob:DEVINF-0280.
- **In one look, on whichever I hold, I see how my phone and my watch are: charge, heat, space.** Devices: phone, watch. Level: `gap`.
  Proof: each app shows only its own device. Missing: the two do not ask each other, deviceinfo-mob:DEVINF-0281, which waits for the
  owner's approval. The same wish as CMD-10 for two devices and no network.
- **I have a new phone and see side by side what it has and my old one had not.** Devices: two phones. Level: `gap`. Proof: the
  comparison of snapshots (PM-050) knows one device only. Missing: a saved report cannot be opened again; no ticket yet.
- **CMD-10** Level: unchanged. Proof: DeviceInfo would answer it for the phone and the watch only, deviceinfo-mob:DEVINF-0281; the
  look at all devices stays with FMS Android and FileDO Commander.

## Open questions for the owner

- Google Play batch 3 (`2.61.2030.023`, `DEVINF-0054`) review verdict and paired phone+watch Send-to-phone verification (`DEVINF-0007`).
- Promotion campaign (`DEVINF-0064`, `BlockQuestions`): disposition on carrying the `2026-12-08` live `/site-audit` HIGH/MED findings (`H2` DNS masking vs copy rewrite, `H3` `/help/` 404, `M1`-`M5`, `M7`-`M8`; `H1`/`M6` wait on Play `2.61.2030.023`).
- Off-machine backup of `P:\ANDROID\DeviceInfo_credentials` and account-level trader status declaration.
