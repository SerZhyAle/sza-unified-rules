---
# Contribution: FileDO (Overlay A distribution on an Overlay C Go source body; single edition) -> Unified_Rules
Source repo: P:\WINDOWS\FileDo | Date: 2026-07-23
Read: README, NEW_PROJECT_CHECKLIST, REPOSITORY_LAYOUT, DOCUMENTATION_CONCEPT, PLATFORM_OVERLAYS,
RELEASE_AND_DISTRIBUTION, CHANNEL_MATRIX, DEVELOPMENT, TESTING_AND_QA, GITHUB_INTERACTION, AI_USAGE,
AUTHOR, LOCALIZATION, SECURITY_AND_PRIVACY, SUPPORT_AND_FEEDBACK, SITE_CONFIGURATION.
---

FileDO is a Windows-first Go **CLI** (storage speed test, fake-capacity/counterfeit-flash detection,
secure wipe, fill, duplicate management) shipping through the **Overlay A desktop channels** (GitHub
Release + winget + Microsoft Store) plus a direct-download MSI, with a co-shipped **VB.NET GUI**. Same
A-on-C family as `epub_2_html`, but the packaging choices differ: **WiX MSI** (not Inno), **portable-in-zip
winget** (not a setup.exe), **committed build artifacts** by design, and a **single `release.ps1`** that
fans out all channels from one `v*` tag.

> **Resolved since this contrib's first pass** (folded into the core by the epub reconcile, now deduped
> out of the deltas below): A-distribution-on-a-C-source-body and the optional `publishing/` umbrella
> (PLATFORM_OVERLAYS Overlay A); version digit-padding as a per-project frozen choice (same);
> curated-public-notes vs verbatim-CHANGELOG and the `DEV/` umbrella (DOCUMENTATION_CONCEPT §2,
> REPOSITORY_LAYOUT); `CHANNEL_MATRIX.md` now exists. What remains below is only still-live.

> **Keep this note in the record.** Current facts, edited in place. Never append a dated section to this file,
> and append nothing under `history/` either: those files are frozen
> and are not reading for a task. A delta the core absorbed, a candidate that was applied or refused and a
> question that was answered are deleted here.

## Overlay facts (verified against this repo 2026-07-23; corrected in place from the 2026-10-02 entry, canon ticket S0120)

- **Source root & release-mechanics.** Go, Overlay-C-shaped but **not** idiomatic `internal/`: four
  `cmd/<binary>/` mains (`filedo`, `filedo-check`, `filedo-fill`, `filedo-test`) + shared **top-level**
  packages `fileduplicates/`, `helpers/`, `capacitytest/`; `go.mod` module `filedo`. **Multi-module** (4
  `go.mod`/`go.sum`). Release-mechanics are top-level channel siblings (no `publishing/`): `winget/`,
  `msix/`, `packaging/wix/`, committed `exe_to_download/`; two root scripts `build.ps1` (BUILD, never
  tags) + `release.ps1` (RELEASE, only tagger) (evidence: `AGENTS.md:3-4`, `git ls-files '*go.mod'` -> 4,
  root `ls`, `RELEASE.md`). Recorded 2026-10-02: five binaries and a third codebase, C++ `shellext/` (MSIX-only
  first-level menu, SP-0020); `capacitytest/` is retired (SP-0026); `fsx/` and `statedir/` were added; Go 1.26.x is
  pinned by the `toolchain` line of `go.mod`, which must equal the `go-version` of `release.yml`.
- **Version shape (+ padding choice).** Bare **separator-less** `yyMMddHHmm` (e.g. `2606120121`) - a
  continuous 10-digit integer, monotonic and sortable without any dots. Git tag `v<stamp>`; stamped via
  Go `-ldflags "-X main.version="`. Two mechanical remaps: MSIX `YY.(M*100+D).HHmm.0`
  (`msix/build-msix.ps1:87-93`), PE `VS_VERSIONINFO` `YY.MM.DD.HHmm` via `goversioninfo`
  (`release.yml:62-75`) (evidence: `build.ps1:50`, `winget PackageVersion "2606120121"`). A third remap, recorded
  2026-10-02: MSI `ProductVersion` is `yy.M.((d-1)*1440 + H*60 + m)`, because Windows Installer compares only the
  first three fields; `release.ps1` reads the latest release's MSI and refuses a triple that is not greater
  (SP-0030 PKG-01).
- **Channels + listing files (all from one `v*` tag via `release.ps1`).** (1) GitHub Release:
  `FileDO-<ver>-windows-x64.zip` **and** `.msi`, each `.sha256` (`release.yml:150-213`). (2) winget:
  `winget/SerZhyAle.FileDO*.yaml`, `wingetcreate submit` -> microsoft/winget-pkgs; installer is
  **`InstallerType: zip` / `NestedInstallerType: portable`**, 5 `PortableCommandAlias`
  (`installer.yaml:6-18`). (3) Microsoft Store: MSIX from `msix/build-msix.ps1`, listing
  `msix/store-listing.md`, **manual** Partner Center upload, Store re-signs an unsigned package. The direct
  artifact is a WiX Burn setup EXE that carries the MSI (recorded 2026-10-02), with its own bundle `UpgradeCode` -
  an identity separate from the MSI's, so the setup EXE replaces itself in Apps and features.
- **Frozen anchors.** winget `PackageIdentifier: SerZhyAle.FileDO`; **WiX MSI `UpgradeCode`
  `4d6b3b1f-7c8e-4a25-9f1d-8e3b2c5a7d91`** + `HKLM\Software\FileDO` (the MSI update-to-install tie,
  Inno-`AppId` role); MSIX Identity `Name`/`Publisher` (placeholders -> Partner Center, defaults
  `SerZhyAle.FileDO` / `CN=SerZhyAle` on 2026-07-23; since 2026-09-23 the reserved name is `SZA.FileDO`, Store ID
  `9PH1LPCMRG83`, live); Go module `filedo`; the 5 `PortableCommandAlias` names (the
  on-PATH surface) (evidence: `winget/SerZhyAle.FileDO.yaml:4`, `packaging/wix/FileDO.wxs:8,52-57`,
  `msix/AppxManifest.xml:26-30`, `installer.yaml:8-18`).
- **Editions + parity mechanism.** **None - single edition.** The VB.NET GUI (`filedo_win_vb/`,
  `filedo_win.exe`) is **not** an edition (no independent release trigger/cadence, no parity doc): it is
  a **second-language companion binary co-shipped in the same release** (same zip/MSI/MSIX, same `v*`
  tag). It is also not a *flavor* (not one codebase, build-time variants). This is a third co-shipping
  shape the vocabulary does not name yet (evidence: `build.ps1:88-112`, `release.yml:138-148`,
  `msix/AppxManifest.xml:51-83` ships both `filedo.exe` + `filedo_win.exe` in one package).
- **Sibling-app folder-context support (`SIBLING-INVOCATION` 0.6, section 2 rules 3, 5, 7, 8; section 7 items B-C; section 8 items A-B).**
  - *Implemented and wired today (`filedo_commander/ProgramFinder.vb:338-398, 419-425, 500-568`; `cmd/filedo/sibling_record_windows.go`,
    `FILEDO-0567`/`FILEDO-0573`):* Commander's `ProgramFinder` discovers **only the 7 SZA portfolio programs** (`fms`, `sharemanager`,
    `cyrflip`, `doc2html`, `oneclickrunner`, `streams`, `ipmanager`) via pinned path,
    `HKCU\Software\SZA\Programs\<ProductId>`, `Applications\<exe>\shell\open\command`, running copy, `PATH`,
    `App Paths`, Store/MSIX (`AppModel\Repository\Packages` + `WindowsApps` alias), `Uninstall` (`HKCU`, `HKLM64`, `HKLM32`),
    and suite/Scoop folders, probing `commands --json` with per-exe+mtime caching. `ProgramFinder.vb` itself does **not**
    check `.carried`; `cmd/filedo/sibling_record_windows.go` checks `.carried` for `filedo.exe`'s first-start install record.
  - *Implemented as unwired library primitives (`filedo_commander/AssistantCatalog.vb`, `filedo:FILEDO-0738`;
    `filedo_commander/AssistantLaunch.vb`, `filedo:FILEDO-0740`):* `AssistantCatalog.vb` adds read-only discovery with
    `.carried` exclusion (`IsCarried`), shim awareness (`.cmd`/`.bat`/`.ps1`), `WinGet\Links`, `App Paths`, `Uninstall`,
    Store execution aliases and `StoreAumid`, no `commands --json` probe, and authoritative stale pin (`StalePin = True`,
    `InUse = Nothing`). `AssistantLaunch.vb` adds `Terminal`, `GuiPathArg`, and `GuiClipboard` launch-before-copy
    primitives without folder enumeration, shell interpolation, or keystroke injection; however, it still targets
    `SIBLING-INVOCATION` 0.5 (no `12 x 15 ms` clipboard retry loop, and clipboard exceptions return `RefusedStartFailed`
    instead of distinguishing launch failure from post-launch clipboard failure with manual-path display per
    `SIBLING-INVOCATION` 0.6 section 8 item A.5). **No folder-context AI assistant command is wired into Commander menus
    or the Explorer `File DO..` submenu yet** (tracked in `filedo:FILEDO-0680`, status `Approved`; Explorer work in
    `filedo:FILEDO-0734`, keeping `packaging/wix/FileDO.wxs`, `cmd/filedo/fdsec_register*.go`, and
    `shellext/FileDOShell.cpp` synchronized).
  - *Prospective assistant support matrix (2026-12-21 read-only Windows probe + primary documentation review;
    not yet end-to-end verified in Commander/Explorer until `filedo:FILEDO-0680` and `filedo:FILEDO-0734` ship):*
    - **CLI / terminal assistants** (`Terminal` mode: launch with normalized absolute folder as working directory;
      `AssistantLaunch.vb` passes no folder CLI flag):
      **Claude Code** (`claude`, verified on `PATH` as `%USERPROFILE%\.local\bin\claude.exe`, `FileVersion 2.1.353.0`;
      official `code.claude.com` CLI reference documents cwd default, `--add-dir <path>` with most UNC/network paths
      unsupported, and `--desktop` to open Claude Desktop in cwd - not invoked in this probe);
      **Codex CLI** (`codex`, verified on `PATH` as npm shims `%APPDATA%\npm\codex.ps1`/`.cmd`, requires shim-aware
      discovery beyond `.exe`-only lookup; OpenAI Codex CLI docs confirm cwd default plus `-C`/`--cd <PATH>` and `--add-dir`);
      **OpenCode** (`opencode`, verified on `PATH` as npm shims `%APPDATA%\npm\opencode.ps1`/`.cmd`, requires shim-aware
      discovery; `opencode.ai` docs confirm positional `<path>` and cwd);
      **GitHub Copilot CLI** (`copilot`, `docs.github.com` confirms cwd default and repeatable `--add-dir <path>`;
      **limitation:** on the 2026-12-21 probe PC, `PATH` resolves only VS Code's launcher shims under `VS Code Insiders` /
      `VS Code` `bin\copilot-shim\copilot.exe` (`ProductName: Visual Studio Code`, `FileVersion 0.1.3`), so standalone
      Copilot CLI installation and runtime invocation are unverified locally);
      **Gemini CLI** (`gemini`, **absent / unverified locally** on the 2026-12-21 probe PC - Windows install path and shim
      shape unconfirmed; `google-gemini/gemini-cli` docs confirm cwd default and `--include-directories <comma-separated paths>`
      plus `/directory add <path>`).
    - **Desktop editors with a documented folder-path CLI argument** (`GuiPathArg` mode: direct launch with quoted
      normalized absolute folder path, no shell interpolation):
      **VS Code / VS Code Insiders** (`code`, `code-insiders`, verified via
      `HKCU\Software\Microsoft\Windows\CurrentVersion\App Paths\code.exe` / `code-insiders.exe`,
      `HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall` `1.151.1`/`1.152.0`, `AppxPackages`, and `PATH`
      `code.cmd` / `code-insiders.cmd`;
      `code.visualstudio.com/docs` confirms positional `<path>`, `-n`, `-r`, `--add`);
      **Cursor** (`cursor`, **absent / unverified locally** on the 2026-12-21 probe PC - Windows `App Paths`/`Uninstall`
      keys unconfirmed; `cursor.com` docs confirm `cursor <path>` after enabling "Install 'cursor' command in PATH");
      **Windsurf** (`windsurf`, **unverified** - absent on the 2026-12-21 probe PC, and primary `docs.windsurf.com` search
      returned only a third-party reference for `windsurf <path>`; do not claim supported until confirmed against primary
      docs and an installed Windows copy).
    - **Desktop GUI assistants without a documented folder-path CLI argument** (`GuiClipboard` mode: direct launch first,
      then copy only the normalized absolute folder path string to `CF_UNICODETEXT` for **manual paste** per
      `SIBLING-INVOCATION` 0.6 section 8 item A and `CLIPBOARD-GUARD` section 7 items B/E and section 8 items Q/R, owner
      decision in `filedo:FILEDO-0680`. **This fallback does not open the folder in the assistant, does not inject
      keystrokes, does not read or send folder contents, and does not imply automatic receipt or consumption**):
      **Claude Desktop** (`claude-desktop`, verified MSIX `Claude` / `Claude_pzs8sxrjxfjjc` `19.39161.4.0`, `AppxManifest.xml`
      `AppId` `Claude`, execution alias `%LOCALAPPDATA%\Microsoft\WindowsApps\claude-desktop.exe`; no documented direct CLI
      folder-path argument on `Claude.exe`/`claude-desktop.exe` - `claude --desktop` is a separate Claude Code CLI bridge);
      **Google Gemini desktop app** (`gemini-desktop`, verified `HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\Gemini`,
      `DisplayVersion 1.29.2`, `InstallLocation` `%LOCALAPPDATA%\Google\Gemini`, `Gemini.exe` `FileVersion 1.0.0.0`;
      consumer desktop app documents no CLI folder-path argument);
      **Microsoft Copilot** (`copilot-desktop`, **absent / unverified locally** on the 2026-12-21 probe PC - no `AppxPackage`,
      `Uninstall`, `App Paths`, `PATH`, or `WindowsApps` alias found; Microsoft Learn/Support docs document no CLI or
      `ms-copilot://` folder-path argument; the catalog's `Microsoft.Copilot`/`Copilot`/`Copilot.exe` identifiers remain
      prospective and unverified until checked on a machine with Copilot installed).
  - *Consumer fallback and non-`APP-COMMANDS` rules (`SIBLING-INVOCATION` 0.6 section 2 rules 3, 5, 7, 8; section 7 item C;
    section 8 items A-B):* skip `.carried` copies (rule 7) and keep discovery strictly read-only (rule 5, never touching the
    clipboard, elevating, installing, or starting background services). Never require `commands --json` or spawn undocumented
    `--version`/`--help` probes for non-`APP-COMMANDS` assistants; use passive metadata and source precedence (section 8
    item B). Hide absent known apps (or show one "get it" link / clear next step when zero assistants are installed). On a
    stale pinned path, keep the no-silent-fallback rule (`ProgramFinder.vb:419-425`, `AssistantCatalog.vb:181-192`) or report
    the stale state clearly without running an unverified relative path. For an unknown app, never auto-probe arbitrary
    executables or guess undocumented CLI arguments; require explicit user registration naming both the executable and its
    handoff mode (working directory, argument template, or direct launch + manual-paste clipboard copy).

## Channel-matrix rows (this project)
Format: Channel | Trigger | Cost | Auth | Signer | Listing source | Frozen anchor | Verify live
- **GitHub Release** | `v*` tag push -> `release.yml` | [PAID CI-min are free (public repo), but [PUBLIC]/irreversible] | `gh auth` ambient | self (`.sha256`, no cert) | auto `generate_release_notes` + README "Version History" | - | `gh release view v<stamp>`; zip+MSI+sha present (evidence: `release.yml:1-22,196-213`).
- **winget** | `release.ps1` syncs `winget/*.yaml` then `wingetcreate submit` -> PR | [PUBLIC] | `gh auth token` | Microsoft re-hosts | `winget/*.yaml` (committed) | `PackageIdentifier SerZhyAle.FileDO` | `winget show SerZhyAle/FileDO` after merge (evidence: `RELEASE.md:76-80`, `SKILL.md:78-80`).
- **Microsoft Store (MSIX)** | **manual** Partner Center upload of `msix/out/FileDO_<ver>.msix` | [PUBLIC] | Partner Center console | **Store re-signs** (unsigned upload) | `msix/store-listing.md` | MSIX Identity `Name`+`Publisher` | dashboard shows version; update over prior MSIX (evidence: `RELEASE.md:72-74`, `build-msix.ps1:184-188`).
- **Direct MSI** (sub-asset of the GitHub row, not its own channel) | built in `release.yml` | [PUBLIC] | - | unsigned (SmartScreen reputation) | - | WiX `UpgradeCode` | install + update-over-prior verifies the UpgradeCode (evidence: `release.yml:165-194`, `packaging/wix/FileDO.wxs:15`).

## Deltas by document

### PLATFORM_OVERLAYS.md
- DIVERGE/CORRECT (installer is a role, not Inno): Overlay A's `publishing/` tree still hard-names
  `installer/ Inno Setup script (.iss)` and its fourth fact lists only Inno anchors. FileDO ships a **WiX
  v5 MSI** (`packaging/wix/FileDO.wxs`); its anchor is the WiX **`UpgradeCode` GUID** (+ `HKLM\Software\
  FileDO`), and the MSI does the Inno jobs itself (system-`PATH` entry, Start-menu shortcut, ARP
  metadata). Name the *role* (product-id + upgrade-code + uninstall/ARP + PATH/shortcut), list Inno **or**
  WiX as the tool (evidence: `packaging/wix/FileDO.wxs:4-15,26-58`).
- DIVERGE (winget can be portable-in-zip): Overlay A's "Distribution channels" assumes a
  `<App>-<version>-<platform>-setup.exe`. FileDO's winget row is **`InstallerType: zip` /
  `NestedInstallerType: portable`** with 5 `PortableCommandAlias` - the *same* release zip serves both
  direct download and winget, and there is no second installer to maintain for a multi-exe CLI (evidence:
  `installer.yaml:6-18`).
- CORRECT (a third version shape - separator-less): the core now lists dotted `YY.M.D.HHmm` and
  `YY.MMDD.HHmm` as the padding choices; FileDO's authoritative tag is **`yyMMddHHmm` with no separators
  at all** (a plain sortable integer), structure added only in the remaps. The rule "monotonic + sortable,
  frozen once" holds; the separator itself is free (evidence: `build.ps1:50`, `RELEASE.md:22-27`).
- ADD (co-shipped second-language companion): a product may ship **two binaries in different source
  languages inside one release** (Go CLI + VB.NET GUI, one zip/MSI/MSIX, one tag) - not a *flavor* (one
  codebase) and not an *edition* (independent release/cadence/parity doc). The Editions section covers
  independent-release siblings; this "one release, two-language payload" case is unnamed (evidence:
  `msix/AppxManifest.xml:51-83`, `release.yml:84-148`).

### REPOSITORY_LAYOUT.md
- DIVERGE (a repo may commit its OWN build output): the "Built binaries" policy has only a
  *vendored-sidecar-from-another-repo* exception. FileDO deliberately force-tracks its own
  `exe_to_download/*.exe` (`.gitignore` negates the global `*.exe` ignore with a why-comment "all of them
  must be committed"); `release.ps1` commits refreshed binaries. The authoritative release is still the
  GitHub asset - this committed set is a dev/local-distribution convenience + the home of the shipped
  `.bat` helpers (evidence: `.gitignore:7-9`, `git ls-files exe_to_download/`, `RELEASE.md` step 3).
- ADD (shipped `.bat` command shortcuts): `filedo_cd/clean/fill/speed/test.bat` are packaged assets
  beside the exes, copied into both the zip and the MSI - a CLI-ergonomics payload the taxonomy has no
  slot for (evidence: `packaging/wix/FileDO.wxs:96-110`, `release.yml:134`).

### DOCUMENTATION_CONCEPT.md
- DIVERGE (changelog is localized and embedded, with no separate ledger): §2 now accepts "verbatim root
  CHANGELOG" **or** "internal ledger -> curated public notes". FileDO fits neither cleanly: there is **no
  ledger file** (the source is `git log <lastTag>..HEAD`), and the curated note is written **into each
  localized README's "Version History"** in that language - so the ledger is *localized*, which
  LOCALIZATION §1 says to keep English. A third accepted shape: "git-log-derived, curated straight into
  the localized READMEs, no standalone CHANGELOG" (evidence: `.claude/skills/release/SKILL.md:28-57`; no
  root `CHANGELOG.md`).
- DIVERGE (privacy source for a zero-data CLI): §4-5 make a **hosted `privacy.html` mandatory**. FileDO
  ships none; being a local tool with no network/telemetry/accounts, its privacy promise lives in the
  **Store data declaration + `msix/store-listing.md` + in-app text**. For a no-data, no-site tool the
  Store's own declaration can be the single source; a hosted page adds nothing to render from (evidence:
  `msix/store-listing.md` "makes no network connections.. collects no personal data"; no `privacy.html`).

### DEVELOPMENT.md
- ADD (Go-on-Windows release hardening - portable, not project-specific): build with **`-trimpath`,
  `CGO_ENABLED=0`, and keep debug symbols** - the workflow deliberately omits `-s -w` because stripping
  "correlates with higher AV heuristic false-positive rates for Go binaries" (a false SmartScreen/AV flag
  is a real distribution defect); embed PE version info + app manifest via `goversioninfo` (evidence:
  `release.yml:84-132`).
- ADD (multi-module Go cache trap): a repo with N `go.mod` must enumerate **every** `go.sum` in
  `actions/setup-go` `cache-dependency-path`, or the key falls back to root `go.sum` and misses on every
  run. FileDO also mixes Go versions across its 4 modules (1.24.4 / 1.21), resolved via
  `go-version-file: go.mod` (evidence: `release.yml:44-51`; the four `go.mod`).
- CONFIRM: the build/release wall is structural - `build.ps1` HARD RULE "must never create or push a `v*`
  tag"; only `release.ps1` tags (evidence: `build.ps1:6-14`).

### TESTING_AND_QA.md
- ADD (destructive-tool persona QA inverts the happy-path): the persona test in §6 assumes "the happy
  path reaches a result with zero mandatory configuration". For a tool whose **core job destroys data**
  (wipe/fill), the pass condition inverts: `wipe` must demand typing `WIPE`; `--force`/`-y` skips only the
  *prompt*, never the *safety checks* on drive/share roots, reparse points, and system TEMP; writes at the
  system drive `C:` are redirected to `%TEMP%\FileDO_Operations`. "Refuses to destroy the wrong thing" is
  the defect line, not friction (evidence: `README.md:27-31`, `docs/spec-safety-speed-improvements.md`
  §1).
- ADD (a data-loss bug becomes a permanent invariant): the duplicate-finder's hash cache must key on
  path + size + **modtime**; keying on size alone let a same-size edited file reuse a stale hash and be
  deleted as a false duplicate - §9 "recurring defect -> permanent guard" applied to a data-loss path
  (evidence: `docs/spec-safety-speed-improvements.md` §2, `README.md:42-45`).
- CONFIRM (known-red, scoped and named): root `go test ./...` is known-broken (fmt/vet debt), so the gate
  runs a scoped `go test ./cmd/filedo-test` + a smoke-run asserting the built exe prints the stamped
  version - the "track known-broken explicitly so a real regression isn't masked" rule in practice
  (evidence: `AGENTS.md:14`, `build.ps1:137-164`).

### GITHUB_INTERACTION.md / CHANNEL_MATRIX.md
- ADD (winget-pkgs CRLF gate): winget-pkgs **rejects LF/mixed line endings** (`Validation-Line-Endings-
  Error`); edit manifests in place CRLF-preserving (`[System.IO.File]::ReadAllText/WriteAllText`), never
  `sed`. Belongs in the CHANNEL_MATRIX winget playbook next to "local-install-test first" (evidence:
  `docs/how-i-posted-this-project-to-winget.md`).
- ADD (two silent CI traps): a **0-byte / malformed workflow file auto-disables all Actions** (paused
  this repo's CI for weeks), and **a `v*` tag push then silently no-ops** (no retry) - a release looks
  "pushed" while nothing ran. Verify Actions is enabled before trusting a tag trigger (evidence:
  `docs/how-i-posted-this-project-to-winget.md` lessons 1-2).
- ADD (why the MSI exists): a store catalog that **requires an installable `.exe`/`.msi`** (not ZIP-only)
  forced adding the WiX MSI - a channel's asset-type requirement can drive a whole packaging path
  (evidence: `docs/github-store-submission.md`).
- CONFIRM (single-product release fan-out from one tag): `release.ps1` runs one `v*` tag -> GitHub CI ->
  winget sync+submit -> MSIX build, one manual Partner Center tail. The RELEASE_AND_DISTRIBUTION
  "fan-out per edition/channel" holds here with a single edition and one orchestrator (evidence:
  `RELEASE.md` steps 1-9).

### LOCALIZATION.md
- ADD (one ISO code per language across **all** surfaces, not just the site): §3 mandates consistent ISO
  codes *site-wide*. FileDO uses non-ISO **`ua`** in READMEs (`README.ua.md`) but ISO **`uk`** in the GUI
  string table (`Localization.vb Languages = {en, ru, uk, de, fr}`) - same language, two codes, one
  product. Extend the rule to "one code per language across every surface (README, site, UI)" (evidence:
  `README.ua.md`; `filedo_win_vb/Localization.vb`).
- ADD (a valid non-resource string model with English fallback): the GUI localizes via a flat
  `key|value` table read at runtime with **English fallback** for any missing key, persisted in
  `HKCU\Software\FileDO\GuiLang` - not the §2 parity-enforced resource (a missing key degrades to English,
  it does not fail a build). A legitimate lighter model for a small GUI (evidence:
  `filedo_win_vb/Localization.vb`).
- DIVERGE (locale set): ships EN/RU/**UA**/FR/DE - adds FR+DE beyond the portfolio's EN/RU/UK; parity is
  honest-partial (`README.de.md` has no Version History and is skipped) (evidence: root `ls README.*`,
  `.claude/skills/release/SKILL.md:40-42`).

### SECURITY_AND_PRIVACY.md
- DIVERGE (§2 anchor list): "winget/Inno/MSIX identity" omits the MSI case; add the **WiX MSI
  `UpgradeCode`** as the installer-product anchor when the desktop app ships an MSI instead of Inno
  (evidence: `packaging/wix/FileDO.wxs:8`).
- ADD (full-trust justification is a listing artifact): a broad desktop capability (`runFullTrust`, raw
  `\\.\PhysicalDrive` access) needs a one-sentence justification written for the Store's ~1000-char
  capability field, kept in the listing source - the "name each permission in one sentence" rule realized
  as a Partner Center free-text field, not a manifest list (evidence: `msix/store-listing.md`,
  `AppxManifest.xml:47-49`).
- ADD (least-privilege at the unpackaged layer): `cmd/filedo/app.manifest` runs
  `requestedExecutionLevel level="asInvoker"` (only `probe` asks admin, when it needs raw-LBA access) +
  `longPathAware=true` - the Windows analogue of an in-context runtime permission (evidence:
  `cmd/filedo/app.manifest`).
- CONFIRM: no signing material tracked; MSIX unsigned (Store re-signs); `-SelfSign` is local-test only
  with `*.pfx`/`*.cer` git-ignored (evidence: `.gitignore:104`, `build-msix.ps1:159-183`).

### SITE_CONFIGURATION.md
- DIVERGE (Pages source is `/docs`): the live site serves **from `docs/`** (no root `index.html`) at
  `serzhyale.github.io/FileDO/` - plain static (`docs/.nojekyll`, `_config.yml` = `theme: null`), no
  `CNAME`. Overlay A and this doc still say "served from repo root"; `/docs` is a valid Pages source and
  should be recorded. The SZA kit is **mirrored** to `docs/kit/sza-kit.css` (evidence: root `ls`,
  `ls docs/`, `docs/_config.yml`, `docs/.nojekyll`).

### AI_USAGE.md
- DIVERGE (agent-rules file + skill home): the rules file is **`AGENTS.md`** (no `CLAUDE.md`); in-repo
  skills (`.claude/skills/{build,release}/SKILL.md`) exist but **`.claude/` is git-ignored**, so they are
  local-only, not team-shared through git as the doc's memory model assumes. Durable memory is Claude
  Code's per-user store (evidence: `AGENTS.md`, `.gitignore:75-76`, `.claude/skills/`).

### SUPPORT_AND_FEEDBACK.md
- DIVERGE (empty templates): the support path (issue tracker + `serzhyale@gmail.com`) is wired into
  winget `PublisherSupportUrl`, WiX `ARPHELPLINK`, and the Store listing, but
  `.github/ISSUE_TEMPLATE/{bug_report,feature_request}.md` + `pull_request_template.md` are **0-byte
  placeholders** - present but unrealized (evidence: `ls -l .github/ISSUE_TEMPLATE/`).

## No delta
NEW_PROJECT_CHECKLIST, RELEASE_AND_DISTRIBUTION (single-edition fan-out confirmed above), AUTHOR (same
owner profile these rules were written from).

## Vision scenarios

Answered by filedo:FILEDO-2129 on 2026-12-31 from code, screen texts and tickets; nothing was walked. FileDO Commander is a full
member of the circle of linked devices: it works in their folders, shares its own and sends commands. FileDO carries no exchange
server. It has no list of functions for Commander, so the code is the proof (paths in `filedo_commander/`).

- **REC-2, TIDY-1** Level: `listed`. Proof: the shared folder of a linked phone opens as a place; there
  Commander deletes, moves, renames and makes folders, and the question names the device and its Recycle Bin or says that nothing
  can be undone (`CommanderWindow.Remote.vb`)
- **TIDY-2** Level: `listed`. Proof: Commander asks one linked device to copy straight to another, shows the progress and can stop it
  (`DevicePeerCopy.vb`, filedo:FILEDO-1929); a phone as the source was not tried
- **TIDY-5** Level: `gap`. Missing: the other device's bin holds the file, and nothing brings it back from afar; a contract comes first
- **CMD-1, CMD-4, CMD-5, CMD-6, CMD-7** Level: `listed` as the sender only. Proof: `ExternalControlControllerView.vb`. Commander carries
  none of these commands out, so a computer with FileDO alone does not obey (`commander-commands.json`). The question before
  sleep does not say whether the computer can be woken: filedo:FILEDO-2237
- **CMD-3** Level: `gap`. The open question is answered: only something awake in the same home network can wake a computer. At home the
  asking device does it itself; away from home an awake linked device at home passes the wish on; otherwise only a timer set
  beforehand helps. It works from sleep and hibernation, not after a normal shutdown. Missing: the contract, canon:CANONR-1533
- **JOIN-5** Level: `listed`, but not with one button in Commander, which removes one program of the computer at a time:
  filedo:FILEDO-2236
- **What fills the disk of my home computer? I see it from where I am and free the space.** Devices: any device, home computer. Level:
  `gap`. Proof: Commander shows the free space of a linked drive and deletes there; the engine counts folder sizes on another
  computer (`filedo sizes --host`). Missing: the folder tree with sizes leaves linked devices out
- **Is the old copy on the other computer really the same? I ask before I delete it here.** Devices: two computers. Level: `gap`. Proof:
  the engine compares folders of two computers (`filedo compare --from-host --to-host`). Missing: a window that asks it for linked
  devices

## Open questions for the owner (still open)
- None. The one live decision (localized "Version History" vs one English source) was **resolved by the
  owner on 2026-07-23: migrate to an English-source-rendered-per-locale changelog** (see Spread-back
  below). The migration itself is a scheduled follow-up, not yet executed.
