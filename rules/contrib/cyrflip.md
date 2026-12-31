---
# Contribution: CyrFlip (overlay A, no-installer variant + a companion VS Code Marketplace channel; single app edition + a thin editor companion) -> Unified_Rules
Source repo: p:\WINDOWS\CyrFlip | Date: 2026-07-23
Read: all 16 core docs; contrib/{epub_2_html,fastmediasorter_lite,fastmediasorter_mob_v2,filedo,streams_player}.md (deduped against)
---

CyrFlip is a net48 WinForms tray utility (live EN/RU/UK layout indicator at the caret + one-key
transliteration/case-flip), owned by SZA, shipped through the **Overlay A desktop channels** (GitHub
Release + winget + Microsoft Store) as a **portable zip, no installer** (like StreamsPlayer). Its genuinely
new material is a **fourth channel the shared docs do not cover - the VS Code Marketplace** - and the shape
that rides it: a **thin in-repo companion extension** (TypeScript, no shared code) coupled to the app by a
one-way on-disk file contract, released on its own clock and cadence. Also new: a **no-root-CHANGELOG**
"What's new" model where the `/release` skill is the ship-together manifest, a concrete **GitHub Actions
cost/safety-lever** set, a **build-time-stamp-vs-tag** version pin, and two MSIX/Partner-Center traps.
The Overlay A no-installer + winget-portable + MSIX-`M*100+D`-remap + Store-CSV-export-then-merge +
build-deploys-to-sync-folders facts are already saturated by streams_player/filedo/fastmediasorter_lite and
are **CONFIRM, deduped out**.

> **Keep this note in the record.** Current facts, edited in place. Never append a dated section to this file,
> and append nothing under `history/` either: those files are frozen
> and are not reading for a task. A delta the core absorbed, a candidate that was applied or refused and a
> question that was answered are deleted here.

## Overlay facts (verified against this repo)

- **Source root & release-mechanics.** Dual-edition: `.NET 10` x64 WPF mainline (`src/CyrFlip.Modern/` + `tests/CyrFlip.Modern.Tests/`, `Sza.UiKit` from repo-local `packages/uikit/`) + `net48` x86 maintenance edition (`src/CyrFlip/` + `tests/CyrFlip.Tests/`). Channels live under `publishing/` (`publishing/winget/`, `publishing/msix/`, gitignored `publishing/store/`), automation under `scripts/`, local glue under `dev/`, site under `site/` with `.github/workflows/pages.yml`, collected outputs under `dist/`, and closed specs under `PLAN/DONE/`. Release-mechanics are `build.ps1` (СБОРКА - free local build, may push but never tags) + `release.ps1` (РЕЛИЗ - the only tagger). **No installer folder** (no Inno `.iss` / WiX `.wxs`). Plus a self-contained `vscode-extension/` companion subtree (evidence: root `ls`, `build.ps1`, `release.ps1`).
- **Version shape (+ padding choice).** Dotted **`YY.M.D.HHmm`** (`26.7.22.1712`), stamped in the csproj as
  `$([System.DateTime]::Now.ToString('yy.M.d.HHmm'))` (`src/CyrFlip/CyrFlip.csproj:24`). MSIX remap
  `YY.(M*100+D).HHmm.0` (already core, from fastmediasorter_lite). The **VS Code extension runs its own semver
  clock** (`package.json "version": "0.1.1"`), decoupled from the app date tag.
- **Channels + listing files (4 publish ops + a site).** GitHub Release (`CyrFlip-<ver>-windows-x64.zip` + `CyrFlip-<ver>-windows-x86.zip` + `.sha256`, body auto from `generate_release_notes`); winget `SerZhyAle.CyrFlip` (`publishing/winget/*.yaml`, `InstallerType: zip` / `NestedInstallerType: portable`, alias `cyrflip`, with `ReleaseNotes` in the locale manifests); Microsoft Store MSIX (`publishing/msix/build-msix.ps1`, listing `publishing/msix/store-listings.md` + `store-listing-export.csv`, manual Partner Center); **VS Code Marketplace** (`npx @vscode/vsce publish`, listing = `vscode-extension/package.json` + `README.md` + `CHANGELOG.md`). GitHub Pages from `site/` via `.github/workflows/pages.yml` (13 standalone landings + EN/RU/UK guide/store/support/faq + 13 privacy/trust pages, no CNAME). (evidence: `.github/workflows/release.yml`, `.github/workflows/pages.yml`, `publishing/winget/SerZhyAle.CyrFlip.installer.yaml`.)
- **Frozen anchors.** winget `PackageIdentifier: SerZhyAle.CyrFlip`; MSIX Identity `Name: SZA.CyrFlip` +
  `Publisher: CN=F98ACEDB-1E22-4C39-AF63-F9FCFE807DCD` + PublisherDisplayName `SZA` + Store ID `9NB4W41NGQJ4`;
  exe/`AssemblyName` `CyrFlip`; **VS Code extension id `SerZhyAle.cyrflip-vscode`** (publisher + name). **No
  Inno `AppId` / WiX `UpgradeCode`** (portable-zip-only). The Publisher CN + PublisherDisplayName are the same
  SZA-constant values StreamsPlayer uses - CONFIRM of "publisher-constant, non-secret defaults" (evidence:
  `release.ps1:96`, `publishing/msix/AppxManifest.xml:29-33`, `vscode-extension/package.json:2,6`).
- **Editions + parity mechanism.** **Single app edition.** The `vscode-extension/` is **not** an edition
  (it mirrors none of the product's behaviour - it only renders the layout marker at Monaco's caret) and
  **not** a co-shipped companion binary (it has its own channel, version clock and cadence, not the app's
  release tag). It is a **companion editor extension** coupled to the app by a **one-way file contract**:
  the app writes `layout.txt` (`LayoutPublisher.cs`), the extension polls it (`package.json`
  `cyrflip.layoutFile`/`pollIntervalMs`). No shared code (C# vs TypeScript) (evidence:
  `src/CyrFlip/LayoutPublisher.cs:11-22`, `vscode-extension/package.json:44-60`).

## Channel-matrix rows (this project)
Format: Channel | Trigger | Cost | Auth | Signer | Listing source | Frozen anchor | Verify live
- **GitHub Release** | `v*` tag push (or `workflow_dispatch`) -> `release.yml` | [PAID] [PUBLIC] | `gh` ambient | self - **optional** Authenticode, secrets `SIGNING_CERT_*` unset so it ships **unsigned** | release body <- `generate_release_notes: true` (git log, no CHANGELOG) | exe name `CyrFlip.exe` (no installer id) | ZIP + `.sha256` download, hash matches (evidence: `release.yml:29-31,75-76,150`).
- **winget** | `wingetcreate submit` from `publishing/winget/*.yaml` templates -> PR | [PUBLIC] | `gh` + one-time CLA | Microsoft re-hosts | `publishing/winget/*.yaml` (committed; `ReleaseNotes`+`ReleaseNotesUrl`) | `SerZhyAle.CyrFlip` (portable-in-zip, alias `cyrflip`) | `winget install --manifest`, then `winget search` after merge (evidence: `publishing/winget/SerZhyAle.CyrFlip.installer.yaml`).
- **Microsoft Store (MSIX)** | **manual** Partner Center submission | [PUBLIC] | Partner Center console (individual MSA) | **Store re-signs** (unsigned `.msix` upload) | `publishing/msix/store-listing-export.csv` (13 languages; `publishing/msix/store-listings.md` + gitignored `publishing/store/listing-*.txt` generated by `publishing/msix/render-listing-mirrors.ps1`) | MSIX Identity `SZA.CyrFlip` + Publisher CN + Store ID `9NB4W41NGQJ4` | dashboard version; update over prior MSIX (evidence: `release.ps1`, `STORE_PUBLISHING.md`).
- **VS Code Marketplace** | **manual** `npx @vscode/vsce publish` (only if `vscode-extension/` changed) | [PUBLIC] | Marketplace PAT (Azure DevOps-backed) | Marketplace | `vscode-extension/package.json` + `README.md` + `CHANGELOG.md` | extension id `SerZhyAle.cyrflip-vscode` (publisher + name) | Marketplace page shows the new version; installed copies auto-update (evidence: `release/SKILL.md:83-86`, `vscode-extension/package.json`).
- **GitHub Pages** (site publish, not a release) | push to `main` touching `site/**` via `.github/workflows/pages.yml` | GitHub Actions workflow (`ubuntu-latest` + `windows-latest` check) | repo Pages workflow | - | `site/*.html` + `site/<locale>/` | none (default `serzhyale.github.io/CyrFlip/`) | index/guide/privacy render 13 locales; `sitemap.xml`/`robots.txt` resolve (evidence: `RELEASE.md`, `site/sitemap.xml`).

## Deltas by document

### PLATFORM_OVERLAYS.md
- ADD (a new channel + a new co-shipping shape - **companion editor extension on the VS Code Marketplace**):
  the "Co-shipping shapes" and "Editions" sections cover a *flavor*, a *dual-runtime variant*, a *co-shipped
  companion binary* (same release/tag), and a full *edition* (independent product + parity doc). CyrFlip's
  `vscode-extension/` fits none: it is an **in-repo, code-independent (TypeScript) companion** that renders
  **one** app feature the external overlay can't reach (the layout marker at Monaco's caret), published to the
  **VS Code Marketplace** on **its own semver clock and cadence** ("only if `vscode-extension/` changed") and
  coupled to the parent by a **one-way on-disk file contract** (`layout.txt`), not shared code. It sits between
  a co-shipped companion (same tag) and an edition (mirrors behaviour + parity doc). Neither existing overlay
  names the VS Code Marketplace as a channel (evidence: `vscode-extension/package.json`,
  `src/CyrFlip/LayoutPublisher.cs:11-22`, `.claude/skills/release/SKILL.md:39-42,83-86`).
- CONFIRM (no-installer Overlay A variant, dedup vs streams_player): portable-zip GitHub + winget-portable +
  MSIX, frozen-anchor set reduced to {winget `PackageIdentifier`, MSIX Identity `Name`+`Publisher`}, no Inno
  `AppId` / WiX `UpgradeCode`. A second data point for the variant (evidence: `installer.yaml:11-19`, no
  `installer/` folder).

### CHANNEL_MATRIX.md
- ADD (a new row - **VS Code Marketplace**): trigger = manual `npx @vscode/vsce publish`; cost [PUBLIC], no
  paid CI (published from the dev machine); auth = a **Marketplace Personal Access Token** (Azure DevOps org
  behind the publisher); signer/host = the Marketplace; listing source = `vscode-extension/package.json`
  (`displayName`/`description`/`categories`/`keywords`) + `README.md` (the gallery page) + `CHANGELOG.md`;
  frozen anchor = the **extension id `<publisher>.<name>`** (changing publisher or name orphans installs);
  verify = the gallery shows the new version and installed copies auto-update. Distinct from the Chrome/Edge
  rows (a different store, different auth, a single item id not two) (evidence: `release/SKILL.md:83-86`,
  `vscode-extension/package.json:2-3,6`).
- ADD (MSIX Partner-Center onboarding + `msstore`-CLI traps, hard-won): (1) register under **Partner Center
  "Windows"** program, **not** "Windows Desktop Applications" (the latter is telemetry for EV-signed Win32
  apps, not an MSIX submission path). (2) The `msstore` CLI's interactive `msstore reconfigure` **fails on an
  individual developer account** ("Error while retrieving Organization" - there is no Azure AD org behind a
  personal MSA); automation needs a service-principal `--tenantId/--clientId/--clientSecret`, so for
  individual accounts the **Partner Center web submission is the reliable path** (evidence:
  `STORE_PUBLISHING.md:73-75,122-126`).
- ADD (MSIX virtualization trap sharper than the HKCU-Run/firewall note already in the playbook - **a file a
  *different* process must read**): under MSIX a write to `%LOCALAPPDATA%` is virtualized into the package
  container, so the **companion VS Code extension (unpackaged, different process) cannot find `layout.txt`**.
  Fix: when packaged, write to **`%ProgramData%`** (not virtualized) and have the reader check both paths;
  detect packaging via `GetCurrentPackageFullName`. Generalizes the existing MSIX note from "autostart/firewall"
  to "any file used for inter-process IPC" (evidence: `src/CyrFlip/LayoutPublisher.cs:11-22`,
  `src/CyrFlip/PackageInfo.cs:11-15`, `STORE_PUBLISHING.md:22-32`).
- CONFIRM/instance (a whole app category draws extra Store review - a second concrete case beside
  stream-players): a **global keyboard hook + clipboard reads as a keylogger**, so MSIX certification adds
  scrutiny; pre-empt it with the `runFullTrust` justification + a plain "does not log keystrokes, no network,
  no data" description (evidence: `STORE_PUBLISHING.md:104-106`, `publishing/msix/AppxManifest.xml`).

### DOCUMENTATION_CONCEPT.md
- DIVERGE/ADD (a fourth "What's new" shape - **no root CHANGELOG; the release skill is the ship-together
  manifest; git log is the ledger**): CyrFlip has **no `CHANGELOG.md` at repo root** and no `DEV/CHANGELOG.md`.
  The GitHub Release body is generated from commit history (`generate_release_notes: true`), and the same
  "What's new in vXXX" is then authored **by hand into four surfaces** (Store `publishing/msix/store-listings.md`, winget
  locale `ReleaseNotes`, the extension `CHANGELOG.md`, README EN/RU/UK) driven by the **`/release` skill
  checklist**, which plays the DOCS_SURFACES.md role as a *skill* rather than a checked-in manifest file. §2's
  three accepted shapes all assume one authoritative CHANGELOG/ledger that renders out; here the source of
  truth for "what changed" is git history + the skill's fan-out (evidence: `release.yml:150`,
  `.claude/skills/release/SKILL.md:28-45`, absence of a root/`DEV` CHANGELOG).
- ADD (version cut - **a build-time date stamp drifts from the tag minute**): the csproj stamps
  `YY.M.D.HHmm` at *build* time, which is minutes off the `v*` tag it is released under, so `release.yml`
  builds with **`-p:Version=<tag>`** to pin the exe's embedded FileVersion to the tag exactly. Generalizes:
  when the authoritative version is a build-time date stamp, the tag and the stamp can disagree - the release
  build must re-pin to the tag or the in-file stamp and the asset name split (evidence: `release.yml:60-64`,
  `CyrFlip.csproj:24`).
- CONFIRM (SEO instrumentation + zero-data carve-out **boundary**): full SEO block on `docs/index.html`
  (title/description/canonical/OG/Twitter/JSON-LD `SoftwareApplication`), plus newly-added `sitemap.xml` +
  `robots.txt` - all per §3. But CyrFlip is **not** a zero-data tool: it touches keyboard + clipboard
  (sensitive), so it **does** host `site/privacy.html` even though it is fully local. The zero-data
  `privacy.html` carve-out (filedo) applies to no-data tools; a **local-but-sensitive** input/clipboard tool
  still needs the hosted page (evidence: `docs/index.html:6-30`, `docs/sitemap.xml`, `site/privacy.html`).

### RELEASE_AND_DISTRIBUTION.md
- ADD (a portfolio-wide **GitHub Actions cost & safety-lever** set - the concrete engineering behind the
  [PAID] tags): all repos here run on paid Windows minutes and the owner cares, so name the levers CyrFlip
  wires:
  1. **`[skip ci]` on every build commit** - `build.ps1` appends it, so a СБОРКА pushed to `main` is skipped
     natively by GitHub and costs nothing (it was already validated locally) (`build.ps1:105-109`).
  2. **`paths-ignore` on CI** - `**.md`, `docs/**`, `PLAN/**`, `winget/**`, `assets/**`, `vscode-extension/**`
     don't burn a Windows build (`ci.yml:8-25`).
  3. **`if:` skip of `release:`-prefixed commits** - the release anchor commit doesn't double-build, because
     the tag's `release.yml` already builds+tests (`ci.yml:38`).
  4. **The tag doesn't trigger CI** - `ci.yml` listens only to branch `main`; only `release.yml` runs on
     `refs/tags/v*` (`ci.yml:3-5`).
  5. **`concurrency cancel-in-progress: true` on CI** - a burst of commits costs one active run, not N
     (`ci.yml:29-31`); **`cancel-in-progress: false` on release** - different tags never cancel each other and
     a half-finished release is never aborted (`release.yml:18-20`).
- ADD (the **build/release wall enforced by commit-message convention**, not only by script capability):
  filedo/fastmediasorter_lite enforce the wall structurally (`build.ps1` physically cannot tag). CyrFlip's
  `build.ps1` *can* push to `main`, but stays free via `[skip ci]`; the billable boundary is the **`release:`
  anchor commit + the `v*` tag** produced only by `release.ps1`. A valid alternative enforcement - the wall is
  a commit-message + trigger-filter contract, not a capability boundary (evidence: `build.ps1:13-14,105-120`,
  `release.ps1:19-21,67-68`).
- ADD (release = **independent-cadence op for the companion**): the VS Code extension is published on its own
  trigger and only when it changed ("only if `vscode-extension/` changed"), so a CyrFlip release fans out into
  up to four ops, one of which (the Marketplace) is gated on a subtree diff, not on the app version. Confirms
  the "fan-out, none blocks the others" model with a companion-on-its-own-clock case (evidence:
  `release/SKILL.md:39-42,83-86`).

### REPOSITORY_LAYOUT.md
- ADD (a real `.gitignore` gotcha - **the `[Rr]elease/` build-output glob silently swallows a source folder
  named `release/`**): the build-output ignore `[Rr]elease/` also matches `.claude/skills/release/` (the
  `/release` skill's own folder), which would leave the skill untracked. CyrFlip negates it explicitly
  (`!.claude/skills/release/` + `/**`). Worth a one-line warning in "Secrets/Built binaries": a case-folded
  build-output glob can hide a legitimately-named source dir; add a negation with a why-comment (evidence:
  `.gitignore:6-9`).

### SECURITY_AND_PRIVACY.md
- CONFIRM (release ships **unsigned**): `release.yml` Authenticode-signs only when `SIGNING_CERT_BASE64` /
  `SIGNING_CERT_PASSWORD` are set; they are unset, so the shipped exe is unsigned (the Store re-signs the MSIX;
  winget/GitHub carry the unsigned zip). Matches the "store re-signs, no cert in repo" posture; the local
  `build.ps1` has the same opt-in signing via `CYRFLIP_SIGN_PFX` (evidence: `release.yml:75-76`,
  `build.ps1:69-82`).
- CONFIRM (§5 category-review + §4 promise for a **sensitive-but-local** tool): the keyboard-hook/clipboard
  keylogger-scrutiny instance (see CHANNEL_MATRIX) and the explicit "no keystroke logging, no network, no
  telemetry, no data" promise stated in the listing, the `runFullTrust` justification, and `site/privacy.html`
  (evidence: `STORE_PUBLISHING.md:104-106,150-186`).
- CARRIED FILE ENGINE (§7 security posture inventory, `CYRFLP-0262`, canon "Carried FileDO"): x64 packages (GitHub ZIP / winget and Store MSIX; never `net48` x86) carry a private `filedo\filedo.exe` with `filedo.carried` (`SIBLING-INVOCATION` 0.3 rule 7; no PATH, no winget alias, no MSIX `<Application>` or execution alias, `FILEDO_STATE_DIR` isolated to CyrFlip's data folder, FileDO `LICENSE` + `THIRD-PARTY-NOTICES.txt` folded into the package notices). Local-only file helper (zero network client), used for support-bundle archiving/export/prune, data-folder migration, settings backup/snapshot copy and prune, and optional scheduled operations, with automatic in-process fallback. Named on all 13 `site/**/trust.html` pages.
- EXCEPTION (recorded 2026-12-17, canon ticket CANONR-0538; scoped to SECURITY_AND_PRIVACY §7 rule 4, "born off, dies
  with its session"): the optional **scheduled-operations Windows service** (contract `SCHEDULED-OPERATIONS` 0.2 group J,
  design `CYRFLP-0259`, build `CYRFLP-0263`) is born off and the person turns it on with one UAC step on the
  scheduled-operations page, but it outlives the session by design: a due list runs with nobody signed in. The exception
  covers that service only, and only in a non-Store, x64 copy (the Store copy has no service). Every other part of rule 4
  and of the §7 inventory holds: it opens no listening port and makes no connection of its own, runs only as the
  person's own account (never LocalSystem, LocalService, NetworkService, a virtual account or an S4U logon), follows the
  program's own on/off switch (turning the component off stops it), and the person removes it with no UAC. The
  network-surface inventory carries one row for it: off by default; turned on by the person with one UAC step; lives
  until removed; what leaves is the operation's own transfers (evidence: `CYRFLP-0259` design.md sections 5, 6 and 8).

### LOCALIZATION.md
- CONFIRM (uniform EN/RU/UK across **every** surface): app UI (`AppConfig.UiLanguage` ru/uk/en), README
  (`README.md`/`README_RU.md`/`README_UK.md`), site (`docs/` + `docs/ru/` + `docs/uk/`), winget
  (`locale.{en-US,ru-RU,uk-UA}.yaml`), Store (`publishing/msix/store-listings.md` EN/RU/UK). A uniform-coverage
  counterpoint to StreamsPlayer's per-surface split - confirms the core's "per-surface set is its own decision"
  from the all-three-everywhere end (evidence: root `README*.md`, `publishing/winget/*.locale.*.yaml`, `site/ru site/uk`).

## No delta
NEW_PROJECT_CHECKLIST, DEVELOPMENT (net48 single-concern modules + `WarningsAsErrors` convention + manual
interop verification are standard; nothing beyond core), TESTING_AND_QA (xUnit for pure logic, run-the-tray-exe
for interop - the desktop device rung already in core; between releases `build.ps1 -Fast` only), GITHUB_INTERACTION
(working-tree-is-truth, English commits, `release.ps1` preflight on-main + tag-format gate - all core),
AI_USAGE (per-user memory + `CLAUDE.md` with area files in `.claude/rules/` + delegating `AGENTS.md`; `/build` +
`/release` skills as the canonical workflow - matches core §5), AUTHOR (same owner),
SUPPORT_AND_FEEDBACK (issue tracker + support address in winget `PublisherSupportUrl`, site, About - standard),
SITE_CONFIGURATION (Pages from `site/` via `.github/workflows/pages.yml`, no CNAME), RELEASE-LEDGER (local `dev/releases/` ledger via `scripts/release-ledger.ps1`, untracked/gitignored per `REPO-LAYOUT` 0.13 rule 8/9).

## Vision scenarios

Answered by cyrflip:CYRFLP-0712 on 2026-12-31 from code, screen texts and inventories; nothing was walked. CyrFlip is a full
member of the circle of linked devices and opens no files. Its part is what a person has just copied, captured, written down or
set up at the computer.

- **REC-3** Level: `listed`. Proof: `docs/cli-commands.json`: `clipboard send`, `clipboard get`, and the same two actions on keys
  the person assigns; the phone's side is fms-a: `network-cloud.clipboard-on-the-exchange-server`
- **REC-4** Level: `listed`, by hand only. Proof: the shot goes to the clipboard and the clipboard goes to the phone, one value at a
  time. Missing for the word "already": CyrFlip does not send a finished shot by itself; the receiving side exists (fms-a:
  `network-cloud.exchange-file-inbox-receiver`). cyrflip:CYRFLP-0714
- **CMD-1, CMD-4, CMD-5, CMD-6, CMD-7** Level: `listed`. Proof: CyrFlip sends these commands and carries them out on its own
  computer (`docs/cli-commands.json`: the `device` commands). The question before sleep does not yet say whether the computer can
  be woken: canon:CANONR-1530
- **I wrote a note at the computer; in the shop it is on my phone, and what I add there is on the computer when I am back.** Devices:
  computer, phone. Level: `listed`. Proof: Quick notes with sync turned on by the person (`src/CyrFlip/ExchangeNotesSync.cs`); fms-a:
  `programs-tools.notes-exchange-sync`. Not checked: a note changed on both sides while one of them was off
- **I sit down at my second computer and it already works the way I am used to: the same keys, layouts and colours.** Devices: two
  computers. Level: `listed`. Proof: the standard settings on the exchange server, saved on one computer and read on the other by a
  button (`src/CyrFlip/CyrFlipContext.SettingsStandard.cs`). Weak place: unlike the clipboard and the notes, the server's owner can
  read these settings; the sealed form of `DEVICE-EXCHANGE` 1.28 is not used yet
- **I select a foreign text on the light laptop and read it in my language; the strong home computer translated it, and nothing went
  to a stranger's service.** Devices: laptop, home computer. Level: `gap`. Proof: the translator accepts a model on another
  computer when its address is typed in (`TranslateEndpoint` in the settings). Missing: a linked computer is not offered by its
  name, and nothing carries the text to it away from home. No ticket: a wish for a consolidation round to judge

## Open questions for the owner (project-specific, not folded into core)
None - all four earlier questions are closed in the live tree (tag-format gate wired in `release.ps1`/`release.yml`,
`publishing/msix/store-listing-export.csv` is the single Store-listing source with `render-listing-mirrors.ps1 -Check`,
VS Code extension stays manual on its own semver, and `docs/index.html` `<title>` uses a plain hyphen).
