---
# Contribution: streamsplayer_mob (overlay B, flavor shape, three packages, LIVE-BROADCAST producer) -> Unified_Rules
Source repo: P:\ANDROID\StreamsPlayer_mob | Date: 2026-10-02, refreshed 2026-11-13 (S0059), re-synced 2026-12-03 (STRMOB-0261), updated 2026-12-06 (STRMOB-0048)
Read: AI_USAGE, RELEASE_AND_DISTRIBUTION, TESTING_AND_QA (delta re-sync against canon 2026.12.03.2; prior delta 2026-11-30 against 2026.11.30.2, 2026-11-27 against 2026.11.27.6, 2026-11-26 against 2026.11.26.9, and full 20-doc re-sync 2026-11-20 against 2026.11.20.4); harness README and spec_catalog SCHEMA; the store-publish skill's Google Play reference; the repository's own stamp, profile, `.git/config`, `.github/workflows/pages.yml`, `docs/play/`, `docs/releases/` and `docs/contracts/`; deduped against: contrib/fastmediasorter_mob_v2.md, contrib/streams_player.md
---

> **Owner decision, 2026-11-16:** `PLAN/` and its archive are local and ignored (`CLAUDE.md` section 4 item 6, `.gitignore` `/PLAN/`, `git ls-files PLAN` is 0). Earlier statements below that the workspace was tracked or public describe the former 2026-11-13 snapshot.

StreamsPlayer for Android: phone app, Wear OS app and watch face for internet radio, live video and RTSP, plus
live broadcast from phone and watch. An independent product extracted from FastMediaSorter Android
(`fastmediasorter_mob_v2.md`) under its ticket S4053 of that repository; the Android sibling of StreamsPlayer for
Windows (`streams_player.md`), with which it shares contracts only. Born on 2026-10-02 as a new repo adopting the
canon from commit one, so most overlay-B material is CONFIRM of the FastMediaSorter record. Genuinely new: a
product whose no-drift guarantee against its extraction source is a port ledger with a SHA-256 drift check rather
than shared code, and the first adopter of the shipped harness that never had a local copy of it.

Public presence since 2026-11-13 (section "Public presence 2026-11-13"): a public GitHub repository, a GitHub Pages
site and two Google Play Console apps, all created on the owner's order; `com.sza.streamsplayer.watchface` (`2.61.1210.302`) published 2026-11-27, and `com.sza.streamsplayer` (`2.61.1272.342`, phone and Wear OS) is live on Google Play (HTTP 200 in en/ru/uk since 2026-12-03, `STRMOB-0047`). The product landing (`/`, `ru/`, `uk/`) and hosted in-app help (`help/en/`, `help/ru/`, `help/uk/`) are live on GitHub Pages (`STRMOB-0045`, commit `347848b`, 2026-12-05), and `SITE-FAMILY-MAP` 1.20 carries the `StreamsPlayer` row (`hub:HUBSIT-0010`, 2026-12-06).

> **Keep this note in the record.** Current facts, edited in place. Never append a dated section to this file,
> and append nothing under `history/` either: those files are frozen
> and are not reading for a task. A delta the core absorbed, a candidate that was applied or refused and a
> question that was answered are deleted here.

## Overlay facts (verified against this repo, 2026-10-02; refreshed 2026-11-13 and 2026-11-20)

- **Source root & release-mechanics.** Gradle modules `phone`, `wear` and `watchface` (the profile's `modules.names`);
  the JVM library `exchange-core` is named in the profile's probe roots as well (`settings.gradle.kts`, `.sza-profile.json`). Specs in
  `PLAN/STRMOB-NNNN_<slug>.md` (own ticket prefix STRMOB since 2026-11-19, repository ticket S0164; a ticket closed
  before it keeps `S####_<slug>.md`, `grammar.legacyTicketIdPatterns`), the harness run from the plugin through
  `tools/harness.ps1`, the day-0 launchers `r0.ps1`, `r1.ps1`-`r3.ps1`, `rs.ps1`, `rm.ps1`, `rw.ps1` at the root and the
  eight spec-command forwarders in `.claude/commands/` (`a.ps1` builds packages and records builds in `docs/releases/`).
- **Version shape.** PACKAGE-VERSIONING Android profile, tag regex `^v\d+\.\d+\.\d+\.\d+$` (the stamp's
  `versionShape.tagRegex`, set after 2026-10-02); no release tag has been cut yet.
- **Channels + listing files.** `channels: ["play"]` (the stamp; owner decision B39 of 2026-10-14, S0010, declared with
  S0033 on 2026-10-25). The 2026-10-02 reading "GitHub/sideload per owner decision 4.3" is superseded: the stamp's comment
  adds a sideload channel the day one opens, and none is declared. Listing source: `docs/play/PLAY_LISTING.md`,
  `PLAY_LISTING-ru.md`, `PLAY_LISTING-uk.md`, `PLAY_LISTING_WATCHFACE.md`, `PLAY_LISTING_WATCHFACE-ru.md`,
  `PLAY_LISTING_WATCHFACE-uk.md`, `PLAY_DATA_SAFETY.md`, `PLAY_REACH.md` and `PLAY_RELEASE_RECORD.md`; the 512 icon and
  the 1024x500 feature graphic sit in `docs/play/` beside them (rendered from `docs/brand/streamsplayer-icon.png` by
  `tools/store/render-store-assets.ps1`). Release ledger: `docs/releases/` (`channels.json` declaring 6 Play tracks across
  `phone`, `wear` and `watchface`, `builds.json`, `RELEASES.md`; S0154).
- **Frozen anchors (owner, 2026-10-02; bound 2026-11-13; keys imported 2026-11-17).** `com.sza.streamsplayer` shared by phone and watch (Data Layer
  needs one id and one key) and by the noLegal variant (sanctioned exception, never co-published to one store);
  `com.sza.streamsplayer.watchface`. Both ids are bound to Play Console apps (created 2026-11-13: `4972961129584993008` and
  `4976077107533670611`). Signing keys live at `P:\ANDROID\StreamsPlayer_credentials`; Play App Signing with the product's
  own key (`61:CF:02:09:..:F4:97`) imported into both console apps on 2026-11-17 via `pepk`, plus a separate upload key
  (`A8:68:0E:EA:..:FB:D0`, reset requested 2026-11-17, valid 2026-11-19 16:20/16:21; `docs/play/PLAY_RELEASE_RECORD.md`
  section 1), so store and sideload builds carry one app-signing signature.
- **Editions + parity mechanism.** None - single edition. Shape: flavor (store, noLegal); wear and watchface are
  sibling modules. Coupling to FastMediaSorter: shared contracts plus the port ledger (`docs/port-ledger.jsonl`), outbound
  ledger (`docs/port-outbound.jsonl`), scope manifest (`docs/port-scope.jsonl`) and feature parity manifest
  (`docs/feature-parity.jsonl`) gated by `tools/port-ledger/assert-port-drift.ps1` and `tools/family/assert-family-sync.ps1`.

## Channel-matrix rows (this project)

Format: Channel | Trigger | Cost | Auth | Signer | Listing source | Frozen anchor | Verify live

- **Google Play (Android), app "StreamsPlayer: Internet Radio", phone and Wear OS in one listing** | signed AAB to a track through the Play Developer API:
  the phone bundle, then the Wear OS bundle to the same app; `2.61.1272.342` live on Google Play (`STRMOB-0047`, `STRMOB-0222`) | [PUBLIC] | Play Console, personal
  developer account `8446656778368889827`, owner's login (`SZA_PLAY_SERVICE_ACCOUNT_JSON` for API/probe); the review account's sign-in details are the owner's to type | Play App Signing with
  imported app signing key `61:CF:..:F4:97` and separate upload key `A8:68:..:FB:D0` (valid 2026-11-19) | `docs/play/PLAY_LISTING*.md` (en-US,
  ru-RU, uk) + `docs/play/PLAY_DATA_SAFETY.md` + `docs/play/PLAY_RELEASE_RECORD.md`; graphics `docs/play/icon-512.png` and `docs/play/feature-graphic-1024x500.png`
  | `com.sza.streamsplayer` (bound 2026-11-13, app `4972961129584993008`) | public store page HTTP 200 in en/ru/uk since 2026-12-03 (`tools/release/read-play-public.ps1`, `STRMOB-0047`); update over a prior install on a real phone and watch remains open in `STRMOB-0047`. (evidence: `docs/play/PLAY_RELEASE_RECORD.md`, `docs/play/PLAY_DATA_SAFETY.md`)
- **Google Play (Android), app "StreamsPlayer Watch Face"** | signed AAB to a track through the Play Developer API; `2.61.1210.302` (versionCode `261121030`) published 2026-11-27 (`Submission ID 1`) | [PUBLIC] | same console account `8446656778368889827` | same app signing key `61:CF:..:F4:97` and upload key `A8:68:..:FB:D0` | `docs/play/PLAY_LISTING_WATCHFACE*.md` (en-US, ru-RU, uk) + `docs/play/PLAY_RELEASE_RECORD.md` | `com.sza.streamsplayer.watchface` (bound 2026-11-13, app `4976077107533670611`) | `release-ledger probe` = `PUBLISHED`, public store page HTTP 200 in en/ru/uk (recorded in `docs/releases/` and `docs/play/PLAY_RELEASE_RECORD.md`).

The generic Google Play row of CHANNEL_MATRIX is unchanged: a project's own rows live in its record (`TEMPLATE.md`), and the
generic row already says a secondary form-factor artifact has its own store guidelines.

## Public presence 2026-11-13 (updated 2026-11-20)

Recorded as the owner's session reported it; what the canon session measured itself is marked as such.

- **GitHub.** Public remote `https://github.com/SerZhyAle/StreamsPlayer_Android`, branch `main`, created 2026-11-13. GitHub
  detects the license as MIT (the repository's `LICENSE`); the description is the product's one-line statement from
  POSITIONING section 1; 13 topics; homepage set to `https://serzhyale.github.io/StreamsPlayer_Android/` (`STRMOB-0014` P4 / `STRMOB-0045`); wiki and projects off, issues on.
  Commits on `main`: `fb96544` (foundation, canon adoption, contracts, ticket store), `b8cee28` (provenance of the bootstrap
  handoff), `7b6ce41` ("Import the product tree for the first public push"). (evidence, measured by the canon session
  2026-11-13: GitHub API for the repository, `.git/config` remote, `git log`)
- **Publication scan (before the first push, owner's report).** No signing material and no token or key pattern in the tree;
  one private address (an owner quote in S0014) was redacted. The `.gitignore` secret globs `*token*` and `*secret*` were
  hiding product source (`RoomSecretStore.kt`, `UiSizeTokens.kt` and its test) and the self-signed test identity of
  `BroadcastTunnelTlsTest`; the globs stay at `.gitignore` lines 31-32, and the comment at lines 39-41 and the negations at
  lines 42-43 undo them for the product source and the test identity, so a fresh clone has them.
  The three runbook lessons this run found are parked as S0060 against S0058, not written into the canon rules here.
- **`PLAN/` is local and gitignored since 2026-11-16.** On 2026-11-16 the owner ruled that `PLAN/`, its journal and its
  archive are local and ignored by Git (`CLAUDE.md` section 4 item 6); `.gitignore` carries `/PLAN/` and `git ls-files PLAN`
  returns 0 files (verified 2026-11-20).
- **Site.** `https://serzhyale.github.io/StreamsPlayer_Android/`, served by GitHub Pages with the workflow build type through
  `.github/workflows/pages.yml`: a check job on `windows-latest` that first runs `git config --global core.autocrlf false`
  (the fix for the CRLF render-target problem in SITE_CONFIGURATION section 4), then `tools/site/build-site.ps1 -Check`; then
  the deploy job. The product landing (`/`, `ru/`, `uk/`), `privacy.html`, `privacy-ru.html`, `privacy-uk.html`, `sitemap.xml` and `robots.txt` all answer HTTP 200 (landing published 2026-12-05 in `STRMOB-0045`, commit `347848b`; `.sza-canon.json` `site.pages` includes the three landing routes and three privacy routes). On 2026-11-20 (STRMOB-0170) the three privacy pages gained their `og:image` (`social-card-1200x630.png`)
  and regenerated permission tables.
- **Help.** The in-app help is hosted at `https://serzhyale.github.io/StreamsPlayer_Android/help/en/` (plus `help/ru/`, `help/uk/`), published with the landing (`STRMOB-0045`, 2026-12-05, answering HTTP 200) and recorded in `SITE-FAMILY-MAP` 1.20 (`hub:HUBSIT-0010`, 2026-12-06). The shared media exchange portal answers 200, including the account-deletion page that the Data safety
  form links.
- **Google Play Console** (personal developer account `8446656778368889827`, the one that holds DeviceInfo). App "StreamsPlayer: Internet Radio",
  package `com.sza.streamsplayer`, App, Free, en-US; Developer Program Policies and US export laws accepted on the owner's
  explicit yes. App content saved: privacy policy `https://serzhyale.github.io/StreamsPlayer_Android/privacy.html`; ads none;
  advertising ID not used; government app no; financial features none; health features none. Content rating from a fresh
  IARC questionnaire (terms accepted on the owner's yes): users exchange audio and video live, limited to invited listeners;
  third-party online content that can contain violence, sexual content without pornography, offensive language and drug
  references (the catalog's "Adult" rubric, 37 audio stations). Results: ESRB Teen (Diverse Content: Discretion Advised),
  PEGI Parental guidance, USK 16, ClassInd 16, IARC generic 12+. Data safety saved as a draft (it submits after the target
  audience): directory data collected, not shared, optional; App functionality with User IDs, Files and docs, and Device or
  other IDs; encrypted in transit; no account creation in the app (accounts come from the exchange server); deletion link =
  the portal's account-deletion page. Store settings: category Music & Audio, contact `sza@ukr.net`, no website until the
  landing answers. Listing filled in en-US, ru-RU and uk (title, short and full description, 512 icon, 1024x500 feature
  graphic). Form factors: Wear OS added; Android XR left active by Google's default. App signing key `61:CF:..:F4:97`
  imported 2026-11-17; separate upload key `A8:68:..:FB:D0` reset valid 2026-11-19 16:20 (`docs/play/PLAY_RELEASE_RECORD.md`).
- **Waiting for the first Play upload and console completion** (`STRMOB-0047`, `STRMOB-0072`): establish accepted prior
  artifact history or an authorized, documented bootstrap for each app before API upload. The phone app's new
  foreground-service types require saved declarations before API writes. An unavailable form stops that path
  (`GOOGLE-PLAY` 0.4 section 8C). Review account sign-in details, target audience (18 and over), and Data safety
  submission are still pending for the phone app.
- **Google Play Console, second app "StreamsPlayer Watch Face"**, package `com.sza.streamsplayer.watchface` (bound to the account
  on 2026-11-13), App, Free. Every App content item complete ("You're all caught up"): no restricted access, no ads, no data
  collected, IARC all No (Everyone, PEGI 3), target audience 13 and over. Category Personalization, contact `sza@ukr.net`, Wear
  OS form factor. App signing key `61:CF:..:F4:97` imported 2026-11-17; upload key `A8:68:..:FB:D0` reset valid 2026-11-19 16:21.
  Listing sources authored in `docs/play/PLAY_LISTING_WATCHFACE*.md`; console upload awaits captured watch-face icons (`STRMOB-0099`).
- **Both Play apps published; landing and family map live.** `com.sza.streamsplayer.watchface` (`2.61.1210.302`) published 2026-11-27, `com.sza.streamsplayer` (`2.61.1272.342`) live on Google Play since 2026-12-03 (`STRMOB-0047`; remaining `STRMOB-0047` items are real-device install/update proof and watch-face console re-read), landing and help live on GitHub Pages (`STRMOB-0045`, 2026-12-05), and `SITE-FAMILY-MAP` 1.20 row and hub card built (`hub:HUBSIT-0010`, 2026-12-06).
- **Referring to the product.** Cross-repo footer, hub, portal, sibling body-copy and canon tickets are tracked under `STRMOB-0048` (`hub:HUBSIT-0010`, `fms-a:S4564`, `streams-win:STRWIN-0266`, `cyrflip:CYRFLP-0102`, `epub2html:D2HTML-0139`, `filedo:FILEDO-0212` `Implemented` awaiting publish; remaining open tickets in `canon`, `fms-a`, `streams-win`, `fms-lite`, `oneclickrunner`, `uak`).

## Deltas by document

### AI_USAGE.md
- CONFIRM: section 5 always-loaded rules budget (20,000 budget, 40,000 hard limit) and area-rule split hold (`CLAUDE.md` delegates area detail to 7 `.claude/rules/*.md` files with `paths:` frontmatter; `AGENTS.md` carries the area-rules paragraph); `.sza-profile.json` carries no custom runner/model overrides or undocumented compaction keys.

### CONTRACTS.md
- CONFIRM: the repo names the catalog in one file (`CLAUDE.md` line 3); 28 pointers in `docs/contracts/` covering 41
  pointer versions (`RULE-ADOPTION`, `PORT-LEDGER`, `REMOTE-CONTROL`, `FUNCTION-PARITY`, `CAPTURE-OUTPUT`, `STREAM-BANK`,
  `USER-PLAYLIST`, `MEDIA-CLASSIFICATION`, `PACKAGE-VERSIONING`, `ICONOGRAPHY`, `INPUT-PARITY`, `LIVE-BROADCAST`,
  `DEVICE-EXCHANGE`, `INSTALL-TRUST`, `DIAGNOSTIC-REPORT`, `PRODUCT-WEB-PAGES`, `TEST-LAB`, `PORTAL-DOCS`, `UNIFIED-UI`,
  `CONTEXT-HELP`, `AUTOMATED-CHECKS`, `EXCHANGE-MARK`, `WAVE-PARTICLES`, `GOOGLE-PLAY`, `RELEASE-LEDGER`,
  `PRODUCT-IDENTITY`, `SOURCEFORGE-CHANNEL`, `ABOUT-PAGE`, with `SITE-FAMILY-MAP` 1.20 synced in `PRODUCT-WEB-PAGES.md` on 2026-12-06) and 35 `streams-mob` adoption rows in `_meta/REGISTRY.md` (`check-sync.ps1`
  PASS on 41 pointer versions; `contract-lag.ps1 -Product streams-mob -FailOnLag` exit 0 with 0 behind, 11 current,
  23 partial with dated reasons, 1 n/a). `docs/BOOTSTRAP_HANDOFF.md` names the catalog path too: an origin
  record written and amended on 2026-10-02 by the FastMediaSorter session of its ticket S4053, not edited from this
  repository; it carries a dated SZA-CTR02 exemption in `.sza-canon.json`.

### REPOSITORY_LAYOUT.md & RELEASE_AND_DISTRIBUTION.md sections 8 and 10
- CONFIRM (`REPO-LAYOUT` 0.12 rule 8, `RELEASE-LEDGER` 0.3): public-vs-local boundary adopted (`STRMOB-0218`, `STRMOB-0230`).
  Root agent rules (`CLAUDE.md`, `AGENTS.md`, `GEMINI.md`), `.claude/`, `.sza-canon.json`, `.sza-profile.json`,
  `docs/contracts/`, `docs/DOCUMENT_REGISTRY.jsonl`, `docs/releases/`, `dev/`, `PLAN/`, `r0..rw.ps1` and `tools/harness.ps1`
  stay intact on disk and are gitignored and untracked (`check-compliance.ps1` exits 0 with 0 errors).
- CONFIRM: the harness release package plan stands with all six decisions recorded in `CLAUDE.md` section 4 (the shared
  harness writes only `PLAN/RELEASE_QUEUE.md` through `Write-Catalog` -> `Sync-ReleaseQueue`, renders ready and shipped
  history views from the ledger via `release-queue -List -Ready` / `-Show Ready|Done`, and reads legacy
  `PLAN/RELEASE_READY.md` and `PLAN/RELEASE_QUEUE_DONE.md` only to import prior rows; package number from
  `current-next-release:` marker because this repo works on `main`; `PLAN/` local and gitignored since 2026-11-16). The
  release ledger (`docs/releases/`, `RELEASE-LEDGER` 0.3, local/gitignored) is initialized with 6 Play channel rows, hooked into `a.ps1`
  (S0154), and records the 2026-11-27 `watchface` publication (`2.61.1210.302`) and builds. Under
  `GOOGLE-PLAY` 0.6 section 10 (rule 31), `docs/play/PLAY_RELEASE_RECORD.md` records Shape 1 (One salvo).

### TESTING_AND_QA.md section 2
- CONFIRM: fast gates (5 s or less) are listed with measured wall times in `CLAUDE.md` section 5a; `.sza-profile.json`
  declares no `commands.compileCheck` because Android/Gradle has no measured fast compile form between releases, so passes
  record "no compile command" and defer full builds, Gradle unit suites and slow tool self-tests to
  `tools/release/pre-release-sweep.ps1`. Section 5/10 unchanged-capture/walk diff reuse aligns with `CONTEXT-HELP` 0.8 and
  `PRODUCT-IDENTITY` 0.10 hash-bound carry-forward attestation (not yet wired into `tools/help/assert-help-map.ps1`).

### SECURITY_AND_PRIVACY.md
- EXEMPT (`SZA-SEC01`, `SZA-SEC04`): `.sza-canon.json` records dated exemptions for `exchange-core/src/test/resources/device-exchange/tunnel-test.p12` (self-signed `BroadcastTunnelTlsTest` fixture) and `wear/src/test/resources/golden/wear-payload/payload_sync_v1.json` (ported golden v1 fixture from FastMediaSorter whose `sshPrivateKey` stub `b3BlbnNzaA==` decodes to `openssh`, `STRMOB-0209`).

## No delta

AUTHOR, CHANNEL_MATRIX, DEVELOPMENT, DOCUMENTATION_CONCEPT, GITHUB_INTERACTION, INVARIANTS, LOCALIZATION,
NEW_PROJECT_CHECKLIST, PLATFORM_OVERLAYS, PROMOTION, SITE_CONFIGURATION,
SUPPORT_AND_FEEDBACK, TESTING_AND_QA, UI_UX; WINDOWS_PACKAGING is not applicable to overlay B.

## Vision scenarios

Answered by streams-mob:STRMOB-0918 on 2027-01-01, by reading the code; no device was used. This product neither opens nor offers files.
What it carries between the devices of one person is sound and picture that is happening now. Open work on rule 5: streams-mob:STRMOB-0949.

- **All my cameras on one wall: the old phone in the hall and the tablet in the yard, side by side on the screen I have here.**
  Devices: two or more old phones or tablets, any phone or TV. Level: `listed`. Proof: the live wall takes the broadcasts of one's own
  devices beside the channels, up to four pictures (`LiveWallEligibility.kt`). Missing: a broadcast has to be started at the camera
  itself; starting it from afar was never tried in personal mode.
- **The station I starred on the phone is on my watch and my tablet.** Devices: phone, watch, tablet. Level: `listed`. Proof:
  `STREAM-MARKS-SYNC` 0.2 in streams-mob:STRMOB-0546 and its parts; the records are sealed for one's own devices. Not checked:
  StreamsPlayer for Windows.
- **I come home with the radio in my ears, and the same station goes on in the kitchen; from bed I see that it still plays, and stop
  it.** Devices: phone, any device with a speaker. Level: `gap`. Proof: a command opens a station on another device, but its address has
  to be typed; stopping and pausing from afar are there. Missing: no device says what it plays, and there is no common command for "play
  this station" (`REMOTE-CONTROL`): streams-mob:STRMOB-0950.
- **My door camera answers only at home; I look through it from the road.** Devices: a camera in the home network, a device that stays at
  home, phone. Level: `gap`. Proof: the player opens such a camera at home; nothing passes its picture on to the other devices.
- **SEE-9** Level: `listed`. Proof: the camera broadcast of a phone to one's own devices is in this product too, under "From my
  devices". Weak place: an old phone that lies idle does not answer commands, so the broadcast is started at the phone itself.
- **SEE-10** Level: `listed`. Proof: the watch app broadcasts its microphone to one's own devices (streams-mob:STRMOB-0069).
- **CMD-9** Level: `gap` in this product. Proof: stopping from afar is there, seeing what plays is not: streams-mob:STRMOB-0950.
- **CMD-11** Level: `listed`. Proof: the watch app of StreamsPlayer sends the commands itself, one entry per computer
  (streams-mob:STRMOB-0945). Waking is missing: streams-mob:STRMOB-0947, streams-mob:STRMOB-0948.
- **JOIN-4** Level: `listed` for a TV, `gap` for glasses. Proof: a device without a camera shows a picture, and a linked phone scans it
  over the home network (streams-mob:STRMOB-0727); both have to be in one network.

## Open questions for the owner

Open as of 2026-12-06 (each carried by its project ticket; none blocks the canon):

- **Play variant.** Whether the Play app `com.sza.streamsplayer` ever carries a second variant beyond `store` stays as
  decided on 2026-10-02 (`noLegal` shares the base id as a sideload variant and is never co-published to one store).
- **Watch-face captured icons (`STRMOB-0099`).** Replacing the drawn watch-face launcher vector and listing graphics with
  captures of the real face (`GOOGLE-PLAY` rule 25) before uploading `com.sza.streamsplayer.watchface` (`STRMOB-0072`).
- **Remaining Play release proof (`STRMOB-0047`, `STRMOB-0072`).** Real-device Play install/update proof, watch-face App content re-read, and Store Website URL (`STRMOB-0072` step 5b) after the landing went live.

Settled or superseded since 2026-10-02 and 2026-11-13: 4.3 distribution (play first, per the stamp's comment; a sideload
channel is added when it opens), 4.4 watch-face composition (the second app exists and its listing source is
`docs/play/PLAY_LISTING_WATCHFACE*.md`), 4.5 GitHub remote (created 2026-11-13), 4.7 site (Pages is live; the landing and hosted help are live under `STRMOB-0045` and listed in `SITE-FAMILY-MAP` 1.20), public `PLAN/` (local and gitignored by owner decision of 2026-11-16), app signing key import and separate
upload key registration (completed 2026-11-17, valid 2026-11-19), main app Play listing live (`2.61.1272.342`, `STRMOB-0047`, 2026-12-03).
