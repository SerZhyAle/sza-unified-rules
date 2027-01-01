---
# Contribution: OneClickRunner (Overlay A - Windows desktop, single channel = GitHub Release portable-zip, no winget/Store; single edition) -> Unified_Rules
Source repo: P:\WINDOWS\OneClickRunner | Date: 2026-07-23
Read: README, NEW_PROJECT_CHECKLIST, PLATFORM_OVERLAYS (Overlay A), AUTHOR; skimmed AI_USAGE,
DEVELOPMENT, TESTING_AND_QA, GITHUB_INTERACTION, REPOSITORY_LAYOUT, DOCUMENTATION_CONCEPT,
SITE_CONFIGURATION. Deduped against: contrib/filedo.md, contrib/streams_player.md.
---

OneClickRunner is a WPF/.NET 10 (`net10.0-windows`) single-project launcher: it runs configured
apps/scripts ("scenarios") from the taskbar **Jump List** and a **system-tray icon**. It uses Overlay A's
**source shape and version shape** and ships through **one channel, GitHub Release** (no winget, no
MSIX/Store, no installer). Everything about the desktop source/version shape is CONFIRM against
`FastMediaSorter_Lite` / `FileDO`; the one genuinely new thing is the **zero-frozen-anchor** end of the
Overlay A spectrum (a step below the portable-zip "no-installer variant" that `StreamsPlayer` anchors, which
ships a GitHub zip + winget). The product is **legacy** (owner, 2026-12-28): its functions belong in CyrFlip, it
stays installable, and nothing elsewhere waits on it.

> **Keep this note in the record.** Current facts, edited in place. Never append a dated section to this file,
> and append nothing under `history/` either: those files are frozen
> and are not reading for a task. A delta the core absorbed, a candidate that was applied or refused and a
> question that was answered are deleted here.

## Overlay facts (verified against this repo)

- **Source root & release-mechanics.** Single WPF project `OneClickRunner/` (**not** `src/`); solution
  `OneClickRunner.sln` at root. **No `publishing/` and no per-channel folders** - the one channel needs none.
  The local deploy = one root `build.ps1`: `dotnet publish -c Release -r win-x64 --self-contained false
  -p:PublishSingleFile=true`, then `Copy-Item` the exe to a **hardcoded** `C:\GD\tc\SZA\_APP` (evidence:
  `build.ps1:1-3,10-14,37`; root `ls` shows `OneClickRunner/`, `OneClickRunner.sln`, `build.ps1`, no
  `publishing/`).
- **Version shape (+ padding choice).** Zero-padded date tag **`YY.MMdd.HHmm`**, stamped at build from
  `DateTime.Now.ToString("yy.MMdd.HHmm")` in the csproj (`ProductVersion` -> `Version` /
  `InformationalVersion`); `release.ps1` overrides it with the exact tag. No channel remap. A valid Overlay A
  padding form (evidence: `OneClickRunner/OneClickRunner.csproj` `ProductVersion` line).
- **Channels + listing files.** **Exactly one channel: GitHub Release** (portable
  `OneClickRunner-<version>-win-x64.zip` + `.sha256`, self-contained; `-FrameworkDependent` is the switch).
  No winget, no MSIX/Store, no installer. Release-mechanics: `release.ps1` (the only tagger) publishes, zips, writes the sha256, tags
  `v<version>`, pushes it, and runs `gh release create`; release notes come from the `## [<version>]`
  section of the root `CHANGELOG.md`. `LICENSE` (MIT) + `CHANGELOG.md` are at root. A GitHub Pages **site**
  is served from `site/` (static pages + `assets/` + mirrored `sza-kit.css` + `.nojekyll`) at
  `serzhyale.github.io/OneClickRunner/`; `docs/` holds the command list only (evidence: `release.ps1`;
  `CHANGELOG.md`; `LICENSE`; `.github/workflows/pages.yml`).
- **Frozen anchors.** **None - and none needed.** GitHub Release is a plain download with no
  update-correlation id; there is no winget `PackageIdentifier`, no Inno `AppId` / WiX `UpgradeCode`, no
  MSIX Identity to reserve. (The no-installer variant in the canon collapses the anchor set to
  `{winget PackageIdentifier, MSIX Identity}`; a **GitHub-Release-only** portable collapses it to
  **empty**.) Stable *runtime* identifiers - mutex `OneClickRunner_SingleInstance_Mutex`, IPC pipe
  `OneClickRunner_Command_Pipe`, deploy dir `C:\GD\tc\SZA\_APP` - are not distribution anchors (evidence:
  `App.xaml.cs`; `build.ps1:3`).
- **Editions + parity mechanism.** **None - single edition, single binary.** Not a flavor, not a
  co-shipped companion, not a dual-runtime variant (evidence: one `.csproj`, one `WinExe` output).

## Channel-matrix rows (this project)
Format: Channel | Trigger | Cost | Auth | Signer | Listing source | Frozen anchor | Verify live
- **GitHub Release** | `release.ps1` -> `v<version>` tag push + `gh release create` | free (public repo),
  [PUBLIC]/irreversible | `gh auth` ambient (SerZhyAle) | unsigned (SmartScreen reputation) | root
  `CHANGELOG.md` `## [<version>]` section | - (no anchor) | `gh release view v<version>`; zip + sha256
  present (evidence: `release.ps1`; `CHANGELOG.md`).
- The local `build.ps1` `Copy-Item` to `C:\GD\tc\SZA\_APP` remains a developer-local **deploy**, not a
  channel. The GitHub Pages **site** (`site/`) distributes docs, not the binary (evidence: `build.ps1:37`).

## Deltas by document

### PLATFORM_OVERLAYS.md
- DIVERGE (a **GitHub-Release-only** portable has an **empty** frozen-anchor set): the Overlay A
  "no-installer variant" collapses the anchor set to `{winget PackageIdentifier, MSIX Identity}` for a
  portable-zip app - but it still assumes **winget + Store** alongside the GitHub zip. OneClickRunner ships
  the portable zip through **GitHub Release only** (no winget, no Store, no installer), so it has **no
  update-correlation id at all** - the anchor set collapses to **empty**. The Overlay A source shape and the
  `YY.MMdd.HHmm` version shape still fully apply, and `release.ps1` is the single tagger. This "one channel,
  no anchors" shape sits one step below the documented no-installer variant (evidence: `release.ps1`; no
  `winget/`, no `msix/`, no `installer/`).

### REPOSITORY_LAYOUT.md
- CONFIRM (root `CHANGELOG` + `LICENSE` added this session): the layout makes them standard; both were
  absent and are now present - `LICENSE` (MIT, matching the family) and `CHANGELOG.md` (house `[Unreleased]`
  flow, feeding the GitHub Release notes). No longer a divergence (evidence: `LICENSE`, `CHANGELOG.md`).

### AI_USAGE.md
- CONFIRM (canon-preferred agent-rules shape): the single canonical rules file is **`CLAUDE.md`**, with
  `AGENTS.md` a thin delegator ("read `CLAUDE.md` in full") - exactly the doc's one-file model. The skills
  live in `.claude/commands/*.md` + `.claude/agents/*.md`, git-ignored like `CLAUDE.md` and `PLAN/`. Local
  working-method docs are in `dev/` (`SPEC_LIFECYCLE`, `CODE_QUALITY`, `VALIDATION`, `AGENT_MEMORY`, ..)
  (evidence: `AGENTS.md:3-8`; `.gitignore`).
- CONFIRM (spec tickets use a **T-catalog**): specs are `PLAN/T####_<slug>.md` (T0001..T0024) with an
  `INDEX.md`, status from the working tree not the filename - the same lifecycle as Overlay B's `Sxxxx`
  catalog but with a `T` prefix and living under `PLAN/` on a Windows-desktop project (evidence:
  `git ls-files PLAN/`).
  Since 2026-12-03 the ids are `ONECLK-####` (ONECLK-0058, TASK-FLOW 0.37): open tickets were renamed with
  their numbers kept, closed ones keep `T####`, and every old id stays in the ledger's `formerIds`.

### SITE_CONFIGURATION.md / DOCUMENTATION_CONCEPT.md
- CONFIRM (Pages from a workflow + mirrored SZA kit): `.github/workflows/pages.yml` publishes **`site/`** after it
  has checked that the rendered release facts and the sitemap equal their sources; the SZA web kit is
  **mirrored** to `site/assets/sza-kit.css` (evidence: `.github/workflows/pages.yml`, `.sza-canon.json`).

### AUTHOR.md
- CORRECT (applied in-repo this session): `CLAUDE.md` said "**Chat in English**"; canon `AUTHOR.md`
  §Language is "chat in the owner's language (**Russian**); code/docs/logs/commits in English". Fixed the
  repo to match the canon (evidence: `AUTHOR.md:33`; CLAUDE.md "Communication" line, now Russian).

## No delta
DEVELOPMENT, TESTING_AND_QA, GITHUB_INTERACTION, RELEASE_AND_DISTRIBUTION, CHANNEL_MATRIX (one channel),
SECURITY_AND_PRIVACY, LOCALIZATION (the 13 interface languages), SUPPORT_AND_FEEDBACK - verified, nothing to add
beyond what the desktop reference repos already carry.

## Vision scenarios

Answered by oneclickrunner:ONECLK-0227 on 2027-01-01. OneClickRunner stays outside the circle: no account, no server, nothing that
listens on the network, and no screen that names another device. It breaks no rule, and no story of the catalogue stops at it. Both
entries below are carried on by CyrFlip, which has taken its functions over; nothing is to be built in OneClickRunner for them.

- **From the phone I start on my computer a job that I once set up there for one click.** Devices: phone, computer. Level: `gap`.
  Proof: the half at the computer exists, CyrFlip starts a saved scenario by its name (`scenario run`). Missing: that command works
  on the same computer only, and `REMOTE-CONTROL` has no verb for a saved scenario, only `device exec` with a typed command. The
  phone would send the name of an entry which the person made at the computer, and no command line. No ticket yet.
- **My old launcher is no longer developed; I turn on Quick launch in CyrFlip, and everything I started with one click is there, in
  the same order.** Devices: one computer. Level: `listed`. Proof: CyrFlip offers the copy when Quick launch is turned on for the
  first time and leaves the originals alone (its README, `SCENARIO-FILE` rules 7 and 8). The offer was seen on a test computer
  (cyrflip:CYRFLP-0303); what came after "Yes" is not recorded there.

## Open questions for the owner
- **Hardcoded deploy path** `C:\GD\tc\SZA\_APP` in `build.ps1:3` - still open: parameterize (env var /
  `-Destination` arg) or leave as an owner-local constant. `build.ps1` is the local deploy (never tags);
  it is not the release path, so this is low urgency.
