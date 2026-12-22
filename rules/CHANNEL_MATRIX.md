# Channel Matrix - the per-channel publishing reference

The concrete "how do we push to each store/index" companion to the two docs it sits between:

- [RELEASE_AND_DISTRIBUTION.md](RELEASE_AND_DISTRIBUTION.md) owns the **order and the gates** (build/release
  boundary, coverage gate, pre-flight, post-release) - the *when/why*.
- [PLATFORM_OVERLAYS.md](PLATFORM_OVERLAYS.md) owns the **folder shapes and frozen anchors** per project type.
- **This file** pins, for every distribution channel, the invariant facts a release must satisfy: what
  triggers it, what it costs, where its auth comes from, who signs, which listing file feeds it, its frozen
  anchor, and how you prove it live.

**Boundary - convention matrix, not a command dump.** This is the set of *facts every channel playbook must
fill*, shared across projects. The exact commands (`wingetcreate submit`, `build-msix.ps1 -IdentityName`,
the tag names) live in each repo's release skill (e.g. a project `DEV/RELEASE.md`), which renders *from* this
matrix - it does not get re-authored here. Cost tags: **[PAID]** = spends paid CI minutes; **[PUBLIC]** =
publishes to a store/index (irreversible, one-way).

## The matrix

| Channel | Trigger | Cost | Auth source | Who signs | Listing source | Frozen anchor | Verify live |
| --- | --- | --- | --- | --- | --- | --- | --- |
| GitHub Release | `v*` tag push | [PAID] [PUBLIC] | `gh auth` ambient | self (`.sha256`) | release body <- CHANGELOG | - | asset downloads + checksum matches |
| winget | PR to `microsoft/winget-pkgs` | [PUBLIC] | `gh` + one-time CLA | Microsoft re-hosts | `winget/*.yaml` (committed) | `PackageIdentifier` | `winget install --manifest`, then `winget search` after merge |
| Microsoft Store (MSIX) | manual Partner Center submission by default; read-only `msstore` preflight before the tag when configured; commit only by the owner's act | [PUBLIC] | one Entra app credential held on the owner's machine (never in a repo); console for the manual path | **Store re-signs** (no cert in repo) | `store/listingData.csv` or a future submission-JSON metadata path | MSIX Identity `Name` + `Publisher` | dashboard shows new version; update over a prior MSIX |
| Chrome Web Store | `ext-cws-v*` tag push | [PAID] [PUBLIC] | CWS API creds + `cws-key` (git-ignored) | CRX / CWS | `extension/store/LISTING.md` | Chrome **item id** | store page shows version; installed copies update |
| Edge Add-ons | `ext-edge-v*` tag push | [PAID] [PUBLIC] | Edge Partner API | Edge | same `extension/store/LISTING.md` | Edge **product id** (distinct from Chrome) | dashboard shows version; independent of Chrome |
| VS Code Marketplace | **manual** `vsce publish` (only if the extension subtree changed) | [PUBLIC] | Marketplace PAT (Azure DevOps-backed) | Marketplace | `package.json` + `README.md` + `CHANGELOG.md` | extension id `<publisher>.<name>` | gallery shows version; installed copies auto-update |
| Google Play (Android) | signed AAB to a track through the Play Developer API | [PUBLIC] | service account authorized for the app; `SZA_PLAY_SERVICE_ACCOUNT_JSON` for the shared probe | Play App Signing | Play store fields | `applicationId` + upload key | track read-back, review and public serving; update over prior install |
| Sideload / direct APK | site/GitHub asset (self-host) | [PUBLIC] self-host | none | own release key | site + a per-variant feature inventory | `applicationId` (may be shared) | install + update on a real device |
| VR store (Meta Horizon / Quest) | build upload to the VR store | [PUBLIC] | VR store dev console | store / own | VR store listing | `applicationId` (store binds listing to it) | store shows build; update over prior install |

> Rows a given project uses depend on its overlay: a Windows-desktop app uses GitHub + winget + Store; a
> product with a browser edition adds Chrome + Edge; a companion editor extension adds VS Code Marketplace;
> an Android app uses Play (plus Sideload / VR-store when a flavor targets them); a Go CLI uses GitHub only.

## Per-channel playbook (the facts each one adds)

**GitHub Release** - the authoritative asset host. Asset name carries the version
(`<App>-<version>-<platform>-setup.exe` / `.zip`, each with `.sha256`). The release body is the dated
CHANGELOG section, verbatim or curated (see [DOCUMENTATION_CONCEPT.md](DOCUMENTATION_CONCEPT.md) §2).
Discoverability: repo README + GitHub topics. No re-sign, no review, no frozen anchor - it is the render
target everything else points at via a durable URL (`/releases/latest`). **Trap**: a malformed or 0-byte
workflow file auto-disables the repo's Actions, and a `v*` tag push then silently does nothing (no run, no
retry) - a release looks pushed while nothing built. Confirm Actions is enabled before trusting the tag
trigger.

**winget** - manifests are committed source (`winget/*.yaml`); the PR is generated *from* them. Always
**local-install-test the manifest first** (`winget install --manifest winget`) - it is the only gate that
verifies URL + SHA end-to-end; `winget validate` checks schema only. `wingetcreate update` copies old
metadata forward, so to change description/tags you must edit `winget/` and `wingetcreate submit winget`
(the folder form). Replace the auto-generated PR body with real notes; sign the CLA once. Latency: hours to
a day after merge before `winget search` sees it. Discoverability: `Tags` / `Moniker` / `ShortDescription`.
winget-pkgs rejects LF/mixed line endings (`Validation-Line-Endings-Error`) - edit manifests CRLF-preserving,
never with `sed`. Read the real failure from the build's `InstallationVerificationLogs` artifact, not the
generic bot comments. **Re-stamp every manifest file of every locale before the local install test**
(`PackageVersion` in all, `InstallerUrl` + `InstallerSha256` in the installer file, `ReleaseNotesUrl` in the
default locale), or the test re-verifies the previous release. The folder passed to `--manifest` must stay
flat - an archive of past submissions beside the files breaks the gate - so `wingetcreate update --out` never
targets `winget/`. The manifest that embeds the asset hash is the one generated file that may follow the tag:
a single scripted commit right after the publish, checked against the published `.sha256` (see
[RELEASE_AND_DISTRIBUTION.md](RELEASE_AND_DISTRIBUTION.md) §4). A portable package is launched through a
symlink in `%LOCALAPPDATA%\Microsoft\WinGet\Links`, so the program resolves `os.Executable()` (or its
equivalent) through symlinks before it looks for files beside the exe.

*winget failure modes (each a real validation abort, learned the hard way - reference:
`FastMediaSorter_Lite`):* point winget at the installer **directly** (`InstallerType: inno`, or
`zip`+`portable` for a portable CLI) with **no `Scope`, no `Dependencies`, no `NestedInstallerType`** unless
proven necessary. Concretely: **don't declare a VCRedist (or similar) dependency** - winget enters a
resolution loop and aborts `0x8A150044`, and the app installs fine undeclared (validation never launches
it); **don't add `Scope: user`** - it forces `--scope user` and aborts `0x8A150044` ("no suitable
installer"); **never point winget at a self-extracting single-file bootstrap zip** - Defender ML flags it
`Program:Script/Wacapew.A!ml` (persistent false positive); a **heavy portable payload zip** can pass the
scan then abort `0x80004004` (E_ABORT) mid-extract. The "Missing `NestedInstallerType`" note is a **cosmetic**
`Validation-Guide`, not a failure. On the **upgrade** path an Inno installer needs no `AppMutex` for a
tray-resident or logon-started app: Inno checks it before `PrepareToInstall`, and winget's `/SUPPRESSMSGBOXES`
answers the close-the-program prompt with Cancel, so every upgrade exits 1 without touching a file. Stop the
program, the service and the worker in `PrepareToInstall`, in dependency order, instead; and set
`UsePreviousGroup=no` when the group page is hidden, or Inno keeps reusing the old Start-menu folder.

*Two anchor traps:* winget's **`PackageName` must equal the installed ARP DisplayName** - that string is how
`winget upgrade` correlates, so if you rebrand the product keep `PackageName` (and the installer's
uninstall/ARP DisplayName it mirrors) frozen. And **`MinimumOSVersion` / `Architecture` describe the
installer, not the narrowest exe inside it** - declaring a high floor on an installer that also serves older
OSes (e.g. a setup.exe that drops a 32-bit fallback for Win7/8.1) wrongly hides the package from the very
machines that fallback exists for.

**Microsoft Store (MSIX)** - built unsigned (`build-msix.ps1`), uploaded **by hand** in Partner Center; the
**Store re-signs on certification**, so no cert lives in the repo. Publisher-constant, non-secret values
(Partner Center `Publisher` CN, `PublisherDisplayName`) live in the build-script defaults, passed as
parameters - **but not a shared IARC rating id**: reuse it only when the content profile matches, and file a
fresh questionnaire for an app that opens uncurated third-party content (see
[SECURITY_AND_PRIVACY.md](SECURITY_AND_PRIVACY.md) §5). Listing copy is trimmed from `listingData.csv` to
each field's cap. Discoverability: `SearchTerm1..N` / `Feature1..N`. Anchor mistake here (changed Identity
`Name`/`Publisher`) orphans every installed copy - verify an **update**, not just a fresh install. One MSIX
package can carry a **co-shipped companion** as a second `<Application>` in the same manifest (see
[PLATFORM_OVERLAYS.md](PLATFORM_OVERLAYS.md) "Co-shipping shapes"); inside the container an HKCU `Run`
autostart write is silently virtualized away, so retarget autostart to a `uap5:StartupTask` and declare any
firewall opening via `desktop2:FirewallRules` rather than an installer-time registry/`netsh` step. The same
virtualization hits **a file another process must read**: a write to `%LOCALAPPDATA%` is redirected into the
package container, so a sibling reader (a companion editor extension, an external tool) can't find it - write
such inter-process files to **`%ProgramData%`** (not virtualized) when packaged and have the reader check both
paths; detect packaging at runtime via `GetCurrentPackageFullName`.

- **Store machine channel.** The `msstore` CLI and the submission API support a machine channel once the owner
  has configured an Entra application. On this account the channel is **configured as of 2026-11-11** (tenant
  associated, application registered, the read-only calls `apps list`, `submission status` and `submission get`
  answered); no write has gone through it yet, and the proposed submission-channel rules (19-26 of the
  `windows-store` proposal of 2026-11-11) stay `UNVERIFIED` until a first draft goes through - they bind nobody
  until the contract owner accepts them. A future machine *prepare* may leave a draft; *publish* commits to
  certification and requires the owner's explicit act naming the Store ID and package version. The shared
  read-only preflight (`tools/Store-Preflight.ps1`) runs before the tag when configured. It refuses, naming the
  product and reason, for a non-published submission, non-Free or missing pricing, a candidate version not
  strictly greater than each live package, or no live submission. It also checks an optional supplied package for
  a signature and live packages for a mandatory update; it does not establish pricing round-trip capability or
  detect Store-managed consumables. When the channel is unconfigured, the credential is
  expired or the token request is refused, the preflight prints one line that the Store step is manual and the
  release continues - a channel failure after the tag never fails the release or stops the other channels. A
  preflight JSON output contains no identifiers or raw response data. Credential hygiene: a credential value
  never passes through an agent chat, a log, a repository
  file, or a command line kept in shell history; no script in this repo runs `msstore info` or echoes
  configuration; a value that reached an agent chat is treated as exposed and rotated, recorded by date only.
  Setup, read-only checks and their limits live in the `store-publish` skill's
  `references/store-machine-channel.md`.
- **WACK before every upload.** Run the Windows App Certification Kit elevated against the package and read
  the verdict from the XML report (`OVERALL_RESULT`), never from `appcert`'s exit code, which is 0 even when
  tests failed. Required tests block; Desktop Bridge advisories are recorded; an empty or malformed report is
  not a pass (procedure: the `store-publish` skill's `references/msix-store.md`).
- **Listing CSV import is export-then-merge, not upload-your-own.** A direct upload of a hand-authored
  listing CSV is rejected ("the ID column contains incorrect entries") because Partner Center's `ID` values
  are account-specific and undocumented. Working flow: **Export listing** from Partner Center, then fill the
  language columns of *that* file (keeping its `Field`/`ID`/`Type` untouched) from your content source of
  truth via a merge script, then **Import**. The import file must be **UTF-8 without BOM**, every field
  quoted, CRLF between records, no trailing newline - a BOM is rejected, and a Partner Center *export*
  arrives with one, so strip it. (An earlier version of this line said to keep the BOM. That was wrong and
  produced rejected imports.) Four more measured rules: add every language to the submission **first** (an
  import cannot create a column and drops the copy silently); re-take the export **every** attempt (it
  carries the current asset URLs); the import is all-or-nothing **per language**, not per file; and never
  copy `OverrideLogosForWin10 = True` into a language with no logo rows of its own - it holds the listing
  Incomplete with nothing shown.
- **A whole app category can draw extra review.** Apps that open third-party streams get infringing-content
  scrutiny; frame the listing by the legitimate job (a curated catalog player), drop the trigger-prone
  keyword (e.g. `IPTV player`), and paste the full-trust justification verbatim (see SECURITY_AND_PRIVACY §5).
  A **global keyboard hook + clipboard read reads as a keylogger** and draws the same extra scrutiny; pre-empt
  it with the `runFullTrust` justification and a plain "does not log keystrokes, no network, no data"
  description. Reference: `CyrFlip`.

**Chrome Web Store** and **Edge Add-ons** - two stores, **published independently**: separate submission,
separate review, and by default a **separate item id** each. Never pin a private `key` in the manifest to
force an id; keep the CRX/CWS signing key (`cws-key*.json`, `*.pem`) git-ignored. The MV3 permission list
must map to real use - an unused permission is a common review rejection. Listing + "What's new" come from
`extension/store/LISTING.md`; UI strings from `_locales/<lang>/messages.json` (keys at parity across shipped
languages). Edge review is typically slower than Chrome; treat each as its own release. The Edge Add-ons API
key lasts about 72 days and an expired one first shows as HTTP 401 at the publish step, after the tag: record
its rotation date in the release state file and check it in the pre-flight
([RELEASE_AND_DISTRIBUTION.md](RELEASE_AND_DISTRIBUTION.md) §6). A store that keeps the previous revision
published while the new one is in review (Chrome `PENDING_REVIEW`) is `submitted`, not `live`.

**VS Code Marketplace** - a **companion editor extension** (see [PLATFORM_OVERLAYS.md](PLATFORM_OVERLAYS.md)
"Companion editor / IDE extension"), **not** a browser extension: different store, different auth. Published
**by hand** from the dev machine (`npx @vscode/vsce publish`), so no paid CI; auth is a **Marketplace Personal
Access Token** (backed by an Azure DevOps org, ambient via `vsce login` / `VSCE_PAT`, never committed).
Listing copy is the extension's own `package.json` (`displayName`/`description`/`categories`/`keywords`) +
`README.md` (the gallery page) + `CHANGELOG.md`; it runs its **own semver clock** decoupled from the parent
app and ships **only when its subtree changed**. Frozen anchor: the **extension id `<publisher>.<name>`** -
changing publisher or name orphans installs. Reference: `CyrFlip`'s `SerZhyAle.cyrflip-vscode`.

**Google Play (Android)** - upload the signed AAB through the Play Developer API to the right track (internal ->
closed -> production), with a staged rollout where appropriate. The API publication procedure, credentials,
edit and review boundaries are in the [store-publish skill's release procedure](../skills/store-publish/references/google-play.md#7-publishing-a-release-through-the-api);
`GOOGLE-PLAY` binds the artifact and Play boundary. Managed publishing is off across portfolio Play apps: approved changes go live automatically with no manual Publish step (no Play API publish method exists), so sending a production release for review is the last owner-controlled point. Play has no keyword field, so the description carries the functional phrasing. Foreground-service
and permission declarations must match runtime use or Play rejects. `versionCode` rises within one bundle family and never repeats within the application id (`PACKAGE-VERSIONING` rule 4). A secondary form-factor artifact (Wear, TV, Auto, XR) has its own store
guidelines and its own rejections, and its criteria are proven on the store flavor, not by unit tests (see
[PLATFORM_OVERLAYS.md](PLATFORM_OVERLAYS.md) Overlay B). The console app exists before the first AAB: the moment its
`applicationId` binds is in that overlay's "Frozen anchors" paragraph, and its setup (declarations, store settings,
listing) is the [store-publish skill's Google Play reference](../skills/store-publish/references/google-play.md).

**Sideload / direct APK** - the escape hatch for a flavor carrying capabilities a store would reject (broad
overlay / accessibility / capture permissions): self-hosted APK off the site or GitHub, self-signed, its own
(often gitignored) feature inventory. No review, so *you* own the safety and the honest-limitations copy. Google still
ties the file to the account: its `applicationId` **and** signing key must be a Verified pair under Android developer
verification before it is offered on a site, GitHub, a forum or another store, and Play registers only its own app signing
key ([the check and the steps](../skills/store-publish/references/google-play.md#9-an-apk-offered-outside-google-play---android-developer-verification)).
**VR store (Meta Horizon / Quest)** - a VR flavor to the VR store; the store binds the listing identity to
`applicationId`, and review is its own track, decoupled from the Play flavors' cadence. Run the store's own
validator (Meta: `ovr-platform-util upload-quest-build --validate`) before every upload - it caught four
manifest defects an in-house gate missed - and note that the first upload freezes the package name.

## How each channel is confirmed (the release ledger)

Every row above is recorded in the repository's release ledger ([RELEASE_AND_DISTRIBUTION.md](RELEASE_AND_DISTRIBUTION.md)
§10) under a channel key, and each key names the probe kind that confirms it. A probe only reads; what it cannot
see is confirmed by hand with the public URL as evidence. The Play probe opens a transient edit, so it must
not run concurrently with another edit for the same app: opening it can invalidate that edit.

| Channel | Probe kind | What the probe reads | What it can see |
| --- | --- | --- | --- |
| GitHub Release | `github` | `gh release list` of the repository, tags `v<digit>..` | live; a draft as pending |
| winget | `winget` | `microsoft/winget-pkgs` manifests folder and its open pull requests, through `gh` | live (merged); submitted (PR open) |
| Microsoft Store | `msstore` | `msstore submission get <public product id>`, the same read-only call as the Store preflight | live; submitted (in certification); rejected (a failed status) |
| Google Play | `play` | Play Developer API, one track, through a service account key named by `SZA_PLAY_SERVICE_ACCOUNT_JSON` (the release lifecycle by a plain GET; the track configuration through a transient edit that is opened and deleted, nothing is committed) | nothing is recorded: the track's rollout status and fraction and each release's lifecycle are printed as readings of that one track and its version codes, never as `live`, withdrawn or in review. `live` is `confirm`ed by hand from the public store page; a tester install only under its tester channel key |
| Chrome Web Store | `chrome` | the public update service for the item id | live only - a revision in review is recorded by the release flow |
| Edge Add-ons | `edge` | the public product details for the crx id | live only - same |
| VS Code Marketplace | `vscode` | the public gallery query for `<publisher>.<name>` | live, with every earlier version for `import` |
| Sideload, VR store, a forum post, a catalogue | `url` or `manual` | a public page, matched by a version pattern or by a version the ledger already knows | live when the page as delivered shows it; otherwise `confirm` by hand |

## Cross-channel invariants (hold for every row)

- **Listing text is a render target, never re-authored per channel.** The long form lives in
  CHANGELOG / README / the listing source file; each channel gets the same text trimmed to *its* field caps.
  Fill every search-term / tag / keyword slot with a distinct user phrase (see
  [DOCUMENTATION_CONCEPT.md](DOCUMENTATION_CONCEPT.md) §3). Character caps drift - read them from the console
  at submit time, do not hardcode a number that will go stale.
- **The frozen anchor is reserved once and never changed** - changing it orphans the installed base on that
  channel. Reserve per product/store (see [PLATFORM_OVERLAYS.md](PLATFORM_OVERLAYS.md), each overlay's fourth
  fact, and [SECURITY_AND_PRIVACY.md](SECURITY_AND_PRIVACY.md) §2).
- **Post-release proof is the update path, not just a fresh install.** A frozen-anchor mistake only shows up
  when a real prior install tries to update (see [RELEASE_AND_DISTRIBUTION.md](RELEASE_AND_DISTRIBUTION.md)
  §6). Record each channel's step in the release ledger as it happens, and the coverage-gate result with it.
- **A multi-edition release fans out per channel and edition; none blocks the others.** Each row is its own
  one-way op with its own trigger tag and cadence (see PLATFORM_OVERLAYS "Editions").

## Applying to a new project

1. Keep only the rows this project's overlay(s) use; delete the rest.
2. For each kept row, wire its trigger, auth source, and listing source into the project's release skill -
   the skill renders the concrete commands *from* this matrix.
3. Reserve each row's frozen anchor (once).
4. Add the update-from-prior-install check to the post-release step for every store row.
5. Declare each kept row in the release ledger's `channels.json` with its probe kind and public identity.
