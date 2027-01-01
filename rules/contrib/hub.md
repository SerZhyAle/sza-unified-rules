# Contribution: hub / sza.od.ua (Web overlay - GitHub Pages + Google Sites bridge, single property) -> Unified_Rules
Source repo: P:\WEB\sites.google.comsiteszaodua | Date: 2026-07-23
Read: README, NEW_PROJECT_CHECKLIST, SITE_CONFIGURATION, DOCUMENTATION_CONCEPT, LOCALIZATION, REPOSITORY_LAYOUT; deduped against: all six existing contrib files (all Windows/Android app repos - none is a website).

The hub is the SZA portfolio website (`sza.od.ua`): a hand-authored single-page site served from the repo root via GitHub Pages and mirrored into Google Sites. It is the **first web-shape repo** to reach `contrib/` - every earlier record is a Windows desktop or Android app, so the store/winget/MSIX machinery they document does not apply here at all. The genuinely new material is the **Web overlay in practice** (Pages + custom domain + Google-Sites-bridge, site-update vs release, no version/changelog) and the fact that this one repo is also the **shared-kit home**: it hosts both the `Unified_Rules/` canon and the `kit/` web style system that the rest of the portfolio consumes. SITE_CONFIGURATION.md was itself extracted from this repo, so most plumbing is CONFIRM, not new.

> **Keep this note in the record.** Current facts, edited in place. Never append a dated section to this file,
> and append nothing under `history/` either: those files are frozen
> and are not reading for a task. A delta the core absorbed, a candidate that was applied or refused and a
> question that was answered are deleted here.

## Overlay facts (verified against this repo)

- **Source root & release-mechanics.** Live site is the repo-root `index.html` served by GitHub Pages, plus root `assets/` (project thumbnails + kit logo). `embed.html` is the Google-Sites-embedded variant and is byte-identical to `index.html` (`diff -q index.html embed.html` -> identical, both 36317 bytes). Release-mechanics = `deploy.bat` (stage all, dated auto-commit, push `main`); Pages rebuilds on push. No `docs/` source - Pages serves from root. (evidence: `deploy.bat`, `CNAME`, root `ls`)
- **Version shape (+ padding choice).** None. A site is not a released artifact: no version string, no `CHANGELOG.md`, no tags. Each publish is a dated auto-commit `Auto-publish portfolio: <date> <time>` (`deploy.bat:35`); git log shows `Auto-publish portfolio: 07/19/2026 5:01:43`. This is the "site update, not a release" case (SITE_CONFIGURATION §4). (evidence: `git log --oneline`, `deploy.bat:34-36`)
- **Channels + listing files.** Two publish surfaces for one page: (1) GitHub Pages at `serzhyale.github.io/sza.od.ua/embed.html`, custom-domained to `sza.od.ua`; (2) Google Sites at `sites.google.com/site/szaodua`, where the repo is the *published render* (`google-sites-publish/` + `embed.html`) - edit the Sites source, re-publish, then commit the export; never hand-edit the mirror. Apex/origin forwarding lives in `github-root-redirect/`. (evidence: `CNAME` = `sza.od.ua`, `README.md:3,15`, `CURRENT_STATE.md:6`, SITE_CONFIGURATION §3)
- **Frozen anchors.** Custom domain `sza.od.ua` (root `CNAME`); Pages origin `serzhyale.github.io/sza.od.ua`; repo slug `github.com/SerZhyAle/sza.od.ua` (`deploy.bat:26` remote). Changing the domain or slug orphans inbound links and breaks the Google Sites embed. No package id / signing key / module path - a site has no install to tie an update to. (evidence: `CNAME`, `deploy.bat:26`, `git remote -v`)
- **Editions + parity mechanism.** None - single web property, single page. Distinct role instead: this repo is the **shared-kit home** for the whole portfolio - it hosts the `Unified_Rules/` canon and the `kit/` web style system (`SZA-WEB-STYLE-GUIDE.md`, `sza-kit.css`, `SZA-PROJECT-PAGE-CONTENT-SPEC.md`, `kit/prompts/`). No other contrib repo hosts a shared kit; the coupling to the rest of the portfolio is "these repos read my kits", not code or release-artifact parity. (evidence: `ls Unified_Rules kit`)

## Channel-matrix rows (this project)

Format: Channel | Trigger | Cost | Auth | Signer | Listing source | Frozen anchor | Verify live
- GitHub Pages (hub site) | push to `main` (`deploy.bat` / auto-publish) | [PUBLIC] free | `git` keyring, `GITHUB_TOKEN` cleared first (`deploy.bat:5`) | n/a (static HTML) | root `index.html` / `embed.html` + `assets/` | domain `sza.od.ua` + Pages origin | `sza.od.ua` renders the latest page within ~1 min of push
- Google Sites (embed) | manual re-publish of the Google Sites source, then commit the export | [PUBLIC] free | Google account | n/a | `google-sites-publish/` + `embed.html` (published render) | Sites URL `sites.google.com/site/szaodua` | embedded page matches the repo render; `google-sites-publish/` never hand-edited in place

## Deltas by document

### SITE_CONFIGURATION.md
- CONFIRM (the doc is written from this repo): every plumbing reference resolves here - `deploy.bat` (§4), root-served Pages (§1), `CNAME` = `sza.od.ua` (§2), `google-sites-publish/` + `embed.html` bridge (§3), `github-root-redirect/` (§3). Nothing to add; this repo is the doc's own hub reference.
- CORRECT->fixed in repo (not a divergence, a gap): §1 requires `.nojekyll` at the served root for hand-authored HTML so Pages serves files verbatim. It was absent. Reconciled this session by adding root `.nojekyll`. (No underscore dirs today, so Jekyll was not actively mangling anything - the file makes the guarantee explicit and future-proof.)

### DOCUMENTATION_CONCEPT.md / LOCALIZATION.md
- CONFIRM: the site's user-facing prose is RU-first (`GOOGLE_SITES_TEXT.md`, `SITE_DRAFT_RU.md`), matching the portfolio's EN/RU/UK ceiling with per-surface coverage. No parity-enforced string resource applies - a hand-authored HTML page has no string-catalog tool; the "one authoritative source, rendered per language" rule holds via the Google Sites source being the authority.

### RELEASE_AND_DISTRIBUTION.md
- CONFIRM (no release ledger, S0018, 2026-11-18): `hub` keeps no release ledger (`docs/releases/` absent, `ledgerShape: none`, `versionShape.tagRegex: null`) because it publishes an unversioned static portfolio site (`sza.od.ua`, `role: portfolio`) with no build artifacts, no tags, and no version pattern on its pages.

## No delta

Core docs verified with nothing to add: REPOSITORY_LAYOUT (root-served static site fits the layout model), RELEASE_AND_DISTRIBUTION / CHANNEL_MATRIX / WINDOWS_PACKAGING (no releases, no store, no installer - N/A for a site), TESTING_AND_QA (no build/test suite; the gate here is `Unified_Rules/tools/check-rules.ps1` for the canon, and visual review for the page), SECURITY_AND_PRIVACY (static site, no secrets, `.gitignore` drops `*.gsite`/`*.gdoc` Drive pointers and `.research/`), SUPPORT_AND_FEEDBACK / GITHUB_INTERACTION / AUTHOR / AI_USAGE (portfolio-wide, no hub delta).

## Vision scenarios

Answered by hub:HUBSIT-0137 on 2027-01-01. The hub links no device and opens no file of a person: it is the door a stranger
comes through. Its part is the shared phrase, which programs see each other on which device, and one way in to both portals.
None of the three is on the page yet; the work is described in `evidence/unfiled-findings.md` of hub:HUBSIT-0137, finding 2.

- **A friend told me about these programs. I open one address on my phone and on my computer, and each shows me what to
  install there so that they see each other.** Devices: phone, computer; then a watch, glasses, a Mac. Level: `gap`. Proof: hub:
  the page puts the cards for Windows or for Android first on that device (`orderCatalogCards`, `scripts/hub/template.html`).
  Missing: nothing says which programs see each other, and a Mac or an iPhone meets an Android app first.
- **I ask the assistant on my phone how to watch a film from my home computer in my glasses, and it names the programs and
  what goes on which device.** Devices: the phone that asks, glasses, home computer. Level: `gap`. Proof: hub: `llms.txt`,
  written for assistants, is served at sza.od.ua and describes every program alone. Missing: one line on which of them belong
  together. No assistant was asked.

## Open questions for the owner

None.
