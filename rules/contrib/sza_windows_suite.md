---
# Contribution: SZA Windows Suite (Overlay A) -> Unified_Rules
Source repo: P:\WINDOWS\sza-windows-suite | Date: 2026-12-15
Read: rules/PLATFORM_OVERLAYS.md, rules/WINDOWS_PACKAGING.md, rules/CHANNEL_MATRIX.md, rules/REPOSITORY_LAYOUT.md; deduped against: contrib/fastmediasorter_lite.md, contrib/cyrflip.md, contrib/filedo.md
---

SZA Windows Suite (`win-suite`) is a unified application discovery hub, workflow synergy explorer, and selective component installer for Windows tools in the SZA portfolio. Distributed via GitHub Releases, winget, and Microsoft Store as both an online bootstrapper and an offline standalone installer bundle.

> **Keep this note in the record.** Current facts, edited in place. Never append a dated section to this file,
> and append nothing under `history/` either: those files are frozen
> and are not reading for a task. A delta the core absorbed, a candidate that was applied or refused and a
> question that was answered are deleted here.

## Overlay facts (verified against this repo)

The four overlay facts + editions, each with evidence:

- **Source root & release-mechanics.** Source in `src/SzaWindowsSuite/` (C# / .NET 10 WPF), tests in `tests/SzaWindowsSuite.Tests/`. Packaging grouped under the `publishing/` umbrella: `publishing/installer/` (Inno Setup `setup.iss`), `publishing/winget/` (3 manifests), `publishing/msix/` (`AppxManifest.xml`, `build-msix.ps1`), and local/gitignored `publishing/store/` (`listingData.csv`, `AppTileIcon-300x300.png`, `runfulltrust-justification.txt`). (evidence: filesystem)
- **Version shape (+ padding choice).** Monotonic date stamp `YY.MMDD.HHmm` (for example, `26.1115.2300`), tagged as `v<stamp>`, remapped for MSIX as `Major.Minor.Build.0`. (evidence: `CLAUDE.md`, `.sza-canon.json`)
- **Channels + listing files.** GitHub Releases (`setup.exe` and `.zip`), winget (`publishing/winget/SZA.WindowsSuite.*.yaml`), and Microsoft Store (`publishing/msix/AppxManifest.xml`). (evidence: `publishing/`)
- **Frozen anchors.** winget `PackageIdentifier: SZA.WindowsSuite`, Inno Setup `AppId: {{B8799C0A-90D1-4E15-992F-437EE8D36622}}`, MSIX Identity Name `SZA.SZAWindowsSuite`, Publisher `CN=F98ACEDB-1E22-4C39-AF63-F9FCFE807DCD`. (evidence: `CLAUDE.md`, `publishing/installer/setup.iss`, `publishing/msix/AppxManifest.xml`)
- **Editions + parity mechanism.** None - single edition. Produces dual delivery artifacts: online bootstrapper and offline bundle. (evidence: `scripts/assemble-suite.ps1`)
- **Command surface & single-instance activation.** `APP-COMMANDS` 0.5 (`docs/cli-commands.json` compiled verbatim in `CliCommandManifest.cs`, rendered into `docs/CLI.md`) exposes five `safe` base verbs (`commands`, `version`, `status`, `show`, `quit`) at `cliVersion` 1.0 alongside the `install` family; `APP-ACTIVATION` 0.16 uses per-session mutex `Local\SzaWindowsSuiteSingleInstance` (`SingleInstanceLock.cs`), named pipe `\\.\pipe\sza-windows-suite-single-instance` created `CurrentUserOnly` (`ActivationPipe.cs`) with 1000 ms bounded connect and no-vanish fallback, `ForegroundActivation` (`SMTO_ABORTIFHUNG` 50 ms probe), no URI scheme, and no network listener. (evidence: `src/SzaWindowsSuite/Activation/`, `src/SzaWindowsSuite/Cli/CliCommandManifest.cs`, `docs/cli-commands.json`)
- **Public-vs-local boundary & release ledger.** Root agent rules (`CLAUDE.md`, `AGENTS.md`), `.claude/`, workflow stores (`PLAN/`, `PLAN/DONE/`, `temp/`), local store files (`publishing/store/`), and portfolio/harness glue (`.sza-canon.json`, `.sza-profile.json`, `dev/contracts/`, `dev/DOCUMENT_REGISTRY.jsonl`, `dev/releases/`, `r0..rw.ps1`, `scripts/harness.ps1`) stay local and gitignored (`REPO-LAYOUT` 0.13 rules 8-11, `RELEASE-LEDGER` 0.5). Automation scripts live under `scripts/`. Release ledger (`dev/releases/channels.json`) declares `app` across `github`, `winget`, `msstore`, and `installer`, hooked fail-soft via `scripts/Invoke-ReleaseLedgerBuild.ps1`. (evidence: `.gitignore`, `.sza-profile.json`, `dev/releases/channels.json`, `scripts/Invoke-ReleaseLedgerBuild.ps1`)
- **Promotion campaign (`PROMOTION`).** Public product campaign tracked in `WINSUT-0046` (Phase A GitHub metadata applied and local site/identity prep complete; waiting on owner publish/console/demo actions, `WINSUT-0044` SourceForge sitting, `WINSUT-0047` winget PR `#499308`, and `hub` host-root `robots.txt` / card tickets). (evidence: `PLAN/WINSUT-0046_promote-sza-windows-suite.md`)

## Vision scenarios

Answered by win-suite:WINSUT-0269 on 2026-12-31, walked by win-suite:WINSUT-0275 the same day. The suite links no devices, opens no
files and sends no command. Its part, by the owner's word of 2026-12-31, is the whole picture for a Windows user: which programs go
together on one computer, in what order and why (VISION section 11). Not walked yet: a folder as a photo album (only one picture was
opened), the wrong-layout rename (the dialog opened, nothing was renamed), phone sharing, the screen picture, the recording, the book
among photos.

No entry is open: the stories and levels reported here stand in `rules/vision/scenarios.md` since the consolidation round of 2027-01-01.

## Channel-matrix rows (this project)

Format: Channel | Trigger | Cost | Auth | Signer | Listing source | Frozen anchor | Verify live
- GitHub | git tag v* push | $0 | GITHUB_TOKEN | None | publishing/installer/ | setup.exe, zip | release page
- winget | release publish | $0 | WINGET_TOKEN | None | publishing/winget/ | SZA.WindowsSuite | winget show SZA.WindowsSuite
- Store | release publish | $0 | PARTNER_CENTER | Microsoft | publishing/store/ | SZA.SZAWindowsSuite | Store PDP

## Deltas by document

### PLATFORM_OVERLAYS.md
- CONFIRM (Overlay A): confirms standard Overlay A packaging structure under `publishing/` umbrella with Inno Setup, winget, and MSIX.

### WINDOWS_PACKAGING.md
- CONFIRM (Inno + winget): confirms Inno Setup modern wizard style with silent command-line flags and winget manifest pairing.

## No delta

Core docs verified with nothing to add: INVARIANTS.md, DEVELOPMENT.md, TESTING_AND_QA.md, REPOSITORY_LAYOUT.md, DOCUMENTATION_CONCEPT.md.

## Open questions for the owner

None. All reversible technical choices assumed and confirmed.
