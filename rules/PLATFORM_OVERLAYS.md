# Platform Overlays - the concrete shape per project type

The universal core ([REPOSITORY_LAYOUT.md](REPOSITORY_LAYOUT.md), [DOCUMENTATION_CONCEPT.md](DOCUMENTATION_CONCEPT.md))
says *what roles exist*. This file says *what they are called and how they ship* for each project type.
A project reads the core, then exactly **one** of the overlays below - or, when it ships the same product
in more than one form (a desktop app *and* a browser extension), **one overlay per edition**, kept in sync
by a parity doc (see "Editions" below). A project may also combine one overlay's *distribution* with
another's *source shape* - e.g. Overlay A channels (GitHub + winget + Store) on an Overlay C Go
`cmd/`+`internal/` body. The last two sections cover editions of one product and contracts shared *between*
projects.

Each overlay answers the same four questions:

1. **Source root & release-mechanics folder** - the platform-specific names in the top-level shape.
2. **Version shape** - the one authoritative form and its channel remaps.
3. **Distribution channels** - where the built artifact goes and which listing files feed them.
4. **Frozen anchors** - the identifiers that correlate an *update* to an *install*; unique per product,
   never reorganized away. Two refinements that hold for every overlay: an anchor is tied to the
   **install location / id, not the binary's contents** - you may re-point it at a new implementation that
   installs to the same path (e.g. an in-place runtime migration that replaces the installed exe), and
   settings/associations/ARP/store update-correlation carry over. And the **visible name is decoupled from
   the anchor** - you may rebrand the display name on every surface while the anchor (package id, ARP
   DisplayName, store reserved name, install dir) stays frozen; only the anchor is off-limits, the name
   rides on top of it.

---

## Overlay A - Windows desktop app (GitHub Releases + winget + Microsoft Store)

Reference project: `FastMediaSorter_Lite`.

**Source root & release-mechanics.** Source in `src/` (or a Go `cmd/`+`internal/` body when the desktop
app is written in Go), tests in `tests/`, and the single most important convention - **one committed folder
per distribution channel**. The recommended grouping is a **`publishing/` umbrella** so "how do we ship?"
has one answer other repos copy wholesale:

```
publishing/
  installer/  Inno Setup (.iss) OR WiX MSI (.wxs) + helper .ps1 (tracked)
  winget/     the 3 winget manifests (version / installer / defaultLocale) - tracked source of truth
  msix/       Store MSIX: AppxManifest.xml, build-msix.ps1, README.md (tracked; dist/, stage/ gitignored)
  store/      Partner Center listing material & store screenshots (local/gitignored, REPO-LAYOUT 0.13 rule 8)
```

Portability rules:
- **Use the `publishing/` umbrella (`REPO-LAYOUT` 0.13 rule 9).** Group channel folders (`winget/`, `msix/`,
  `installer/`, `store/`) under `publishing/` so all repositories share one top-level shape. Buildable manifests
  (`winget/`, `msix/`, `installer/`) stay tracked on GitHub; marketing listings and screenshots (`publishing/store/`)
  stay local and gitignored (`REPO-LAYOUT` 0.13 rule 8).
- **Manifests are committed source, submissions are generated.** `publishing/winget/*.yaml` and `publishing/msix/`
  are tracked canonical copies edited each release; `publishing/store/listingData.csv` stays local on disk so the
  next release still starts from the last local copy rather than a blank export.
- **Channel folders are self-contained.** A script inside `publishing/<channel>/` finds the repo root
  by going **two** levels up (`Split-Path (Split-Path $PSScriptRoot -Parent) -Parent`); relative paths
  to repo assets are `..\..\assets\...`. Re-check this one thing if you move a channel folder.
- **Generated output is gitignored, not deleted** (`publishing/msix/dist/`, `.../stage/`).
- **A desktop product may ship with no installer channel at all.** When the GitHub asset is a portable
  `<App>-<version>-<platform>.zip` (no Inno/WiX setup) and winget wraps that same zip (`InstallerType: zip`
  / `NestedInstallerType: portable`), there is no `installer/` folder and no Inno `AppId` / WiX
  `UpgradeCode` to reserve - the frozen-anchor set collapses to {winget `PackageIdentifier`, MSIX Identity
  `Name`/`Publisher`}. Reference: `StreamsPlayer` (portable-zip + winget-portable + MSIX).
- **GitHub Releases-only portable ZIP.** The frozen-anchor set is empty for this distribution shape.
  Reserve channel anchors when the product adds the channel that owns them.
- **Internal file-copy distribution.** A private tool may adopt the Overlay A source shape with an
  empty public channel list, an empty frozen-anchor set and no public tag grammar. Apply the version
  and anchor rules of a public channel when the product adds it.

**Version shape.** Date tag `YY.MMDD.HHmm` (for example, `26.1007.1435`) - monotonic, unique per minute,
sortable, no manual bump, stamped into every exe at build. Compute it in the portfolio time zone
(`Europe/Malta`). **Once released, never change the shape**: it orders every future update against the
installed one. Store remap:
`Major.Minor.Build.0` derived mechanically from the same stamp. **The MSIX Identity Version forbids leading
zeros in any component**, so a zero-padded stamp cannot merely gain a `.0` suffix - int-cast each component
to strip the padding (`26.1007.1435.0` -> `26.1007.1435.0`) and guard each part at `<=65535`. GitHub and winget keep the canonical padded
value; only the MSIX identity is remapped.

**Distribution channels.** GitHub Release (authoritative asset `<App>-<version>-<platform>-setup.exe`,
`...-<platform>.zip`, each with `.sha256`); winget (from `publishing/winget/` - the winget artifact may be a
`setup.exe`, or a **portable-in-zip** (`InstallerType: zip` / `NestedInstallerType: portable`, one
`PortableCommandAlias` per exe) so the release zip doubles as the winget artifact for a multi-exe CLI; a
[carried FileDO](#carried-filedo---the-file-engine-of-a-windows-product) is the exception);
Microsoft Store (MSIX, Store re-signs on certification so no cert in-repo). Discoverability surfaces: Store `SearchTerm1..N` /
`Feature1..N`, winget `Tags`/`Moniker`/`ShortDescription`, plus the GitHub Pages site.

**Frozen anchors** (reserve new, unique per product; changing them orphans every install): winget
`PackageIdentifier`/`PackageName`; the installer product identity - Inno `AppId` **or** WiX MSI `UpgradeCode`
(the ARP/PATH/shortcut owner and update-to-install tie) - plus
`UninstallDisplayName`/`DefaultDirName`/`OutputBaseFilename`; MSIX Identity `Name`/`Publisher`. (A
portable-zip-only product has no installer identity to reserve - see the no-installer variant above.)
Publisher-*constant* values shared across all products (Partner Center `Publisher` CN,
`PublisherDisplayName`) go into the msix build-script defaults - but a shared **IARC rating id is *not*
one of them** unless the app's content-exposure profile matches (see [SECURITY_AND_PRIVACY.md](SECURITY_AND_PRIVACY.md) "Store declarations").

**Site.** GitHub Pages served from **`site/`** via the Pages workflow (`templates/github-pages.yml`; [SITE_CONFIGURATION.md](SITE_CONFIGURATION.md)). Legacy root/`/docs` pages migrate to `site/`.

---

## Overlay B - Android app (Google Play, AAB, flavor matrix)

Reference project: `FastMediaSorter_mob_v2` - **and the source of the universal defaults**: the role map in
[REPOSITORY_LAYOUT.md](REPOSITORY_LAYOUT.md) uses this repository's folder names, so what follows is only
what is Android's own.

**Source root & release-mechanics.** Gradle modules are the source root (`phone/` or `app_v2/`, `wear/`);
channel material groups under `publishing/` (`publishing/play/` with local/gitignored `publishing/play/listing/` and
store screenshots, `REPO-LAYOUT` 0.13 rules 8-9).
Android-specific homes on top of the universal role map:
- **Specs live in `PLAN/` and close into `PLAN/DONE/`** driven by the harness `spec_catalog/` CLI and
  `PLAN/spec-catalog.jsonl`. `PLAN/` is local and not in git.
- **Collected build artifacts** (`.apk`, `.aab`, `.sha256`) go into local/gitignored `dist/`.
- **Class navigation via `dev/CATALOG/`** (gitignored, regenerated by `catalog_sync.ps1`) - query it
  before grep.
- `dev/contracts/` (legacy `docs/contracts/`) and the rest of the role map apply unchanged.

**Version shape.** `versionCode` (integer, the Play update key) + `versionName` (human string)
in `build.gradle.kts` - **not** the desktop date tag. A code never repeats within one application id and rises
within one bundle family; an older-Android second bundle sits below the phone family by design
(`PACKAGE-VERSIONING` rules 3 and 4). Derive it mechanically from the date, never by hand.

**Distribution channels.** A single codebase can fan out to **more than Play**. The `BuildConfig`-gated
flavor matrix (`standard` / `lite` / `photos` / `legacy` ..) maps to *different stores*, not just Play
tracks: the store flavors go to **Google Play** (each a separate listing/track); a **sideload-only** flavor
ships direct APK off the site/GitHub when it carries capabilities a store would reject; a **VR** flavor
ships to a VR store (Meta Horizon / Quest). Play bundles go through the Play Developer API; the product's
own build produces the signed AAB. See the [Play API release procedure](../skills/store-publish/references/google-play.md#7-publishing-a-release-through-the-api).
Play has no keyword field, so the description carries the functional phrasing; plus the product
site. Sibling **modules** of the same build (`:wear` for Wear OS, plus tooling modules) are a third axis -
not flavors, not editions.

**Frozen anchors** (unique per product/flavor; changing them breaks updates): the `applicationId`
(and any per-flavor `applicationIdSuffix`), and the upload/signing key registered with Play App
Signing. Reserve these once; never change them for a shipped app. **The `applicationId` freezes when the Play
Console app is created, not at the first upload**: the create-app form asks for the package name and checks its
availability, binding it to the account that day - choose the id before opening the form (reference:
`deviceinfo_mob`, [its record](contrib/deviceinfo_mob.md)). **Sanctioned exception to "one id per
channel":** flavors that are never co-published to the *same* store may deliberately share one
`applicationId` (e.g. a sideload flavor and a VR flavor sharing the base id of the Play `standard`
flavor) - no collision, because they never meet on one store.

**First public presence, before any bundle.** An Android product's repository, Pages site and Play Console app exist
before its first upload. The order, the one-way steps that each take the owner's yes in chat, the traps and the Pages
workflow template have one home: the
[store-publish skill's Google Play reference](../skills/store-publish/references/google-play.md).

**Play-specific gates worth carrying in the release checklist:** no distribution-reach regression
(countries / min-API / device count), foreground-service and permission declarations must match
runtime use, native `.so` bundling constraints per flavor.

**A secondary form-factor artifact (Wear, TV, Auto, XR) is judged against its own store guidelines**, and a
criterion that rests on a permission or a notification passes every unit test and is still absent in review
(a Wear artifact was rejected right after its ticket was Verified on unit tests alone: the store flavor's
manifest had removed the permission the ongoing-activity notification needs). Claim such a criterion met only
after reading the **store flavor's merged manifest** and walking that flavor on the smallest supported screen
and the oldest supported OS. Run the store's own validator before every upload (Meta VR:
`ovr-platform-util upload-quest-build --validate`); the first VR upload freezes the package name.
`applications.tracks.releases.list` reports per-release lifecycle (`IN_REVIEW`, `APPROVED_NOT_PUBLISHED`, `NOT_APPROVED`,
`PUBLISHED`) for track releases only (quota can return HTTP 403); listing/declaration review states and app-wide policy
verdicts still come from Play Console. Managed publishing is off across portfolio Play apps, so sending a production
release for review is the last owner-controlled point.

---

## Overlay C - Go CLI / Wails desktop tool (GitHub-only)

Reference project: `fms_companion` (Go + Wails; now a reference implementation whose config format is a
frozen cross-project contract - see below).

**Source root & release-mechanics.** Idiomatic Go layout: `cmd/<binary>/` entry points, `internal/`
private packages, `frontend/` for a Wails UI, `main.go` at root, `go.mod`/`go.sum`, `wails.json` for
Wails. Release mechanics are a single `build.ps1` (`-Release`, `-Installer`) - no `publishing/`
umbrella, because there is one channel.

**Version shape.** Date tag `YY.MMDD.HHmm` like desktop (or a semver `vX.Y.Z` if the tool exposes a
stable API other code depends on). Stamped via Go `-ldflags "-X main.version=..."`.

**Distribution channels.** GitHub Releases only (portable binary / ZIP, `.sha256`; optional NSIS
installer). No store, no package manager unless the tool later earns one. Discoverability is the repo
README + GitHub topics; a site is optional.

**Frozen anchors.** The module path in `go.mod` (if imported by others) and the binary name. For a Wails
app that ships an installer, the installer's product GUID / install dir play the desktop-overlay role.

---

## Overlay D - Browser extension (Chrome Web Store + Edge Add-ons)

Reference edition: the `extension/` tree of `doc-html-translate`. Usually an **edition** of a parent
desktop/CLI app (see "Editions" below), not a standalone repo.

**Source root & release-mechanics.** A self-contained `extension/` subtree: `manifest.json` (MV3), `src/`,
`_locales/<lang>/messages.json`, a bundler (`build.mjs` or similar), and local/gitignored `extension/store/` for
listing material (`LISTING.md`, `PRIVACY.md`, `screenshots/`, `REPO-LAYOUT` 0.13 rule 8). No `publishing/` needed
when extension-only; collected outputs go to `dist/`.

**Version shape.** The manifest `version` (dotted integers, e.g. `26.718.1849`); each store requires a
strictly increasing version per upload. Derive it mechanically from the date like the desktop stamp. An
edition may run on its **own clock**, decoupled from the parent app's version.

**Distribution channels.** Chrome Web Store and Microsoft Edge Add-ons, **published independently** - a
separate submission, separate review, and (by default) a **separate item id** on each. Listing copy in
`store/LISTING.md` + `store/PRIVACY.md`; UI strings in `_locales/`. Discoverability is each store's own
search (title + description + category); no package manager.

**Frozen anchors.** The **Chrome item id** and the **Edge product id** - distinct per store, assigned by the
store on first publish. Never pin a private `key` in the manifest to force one. The signing/CRX key
(`cws-key*.json`, `*.pem`) is git-ignored, never committed. Changing an id orphans the installed base on
that store.

**Store traps worth carrying in the checklist:** the MV3 permission list must map to real use (an unused
permission triggers review rejection); the two stores drift in policy and review time - treat each as its
own release; keep `_locales` keys at parity across shipped languages or the build is inconsistent.

---

## Overlay E - Browser application (static files, no install)

Reference: `FastMediaSorter_WEB`, drafted on 2026-10-16 before its first code, so these facts are the shape a
web application starts from, not a shipped history. A browser application is a program delivered as files to a
browser tab and optionally installed from there as a PWA. It is neither a product page (the
`product-web-pages` contract family governs those) nor a browser extension (Overlay D).

**Source root & release-mechanics.** One source root of static files (`web/` or `src/`), dependencies vendored,
and a build step only if the stack needs one, writing into an ignored output folder. No `publishing/` umbrella:
each serving shape below is a folder or a script beside the source. The page loads no code from a CDN at run
time - a CDN request logs every visitor, which breaks "no telemetry" ([release privacy checks](../skills/release/SKILL.md#before-you-ship)), and a CDN can swap the
script.

**Version shape.** Derived mechanically and frozen for the product's life (invariant 8); the desktop date tag
`YY.MMDD.HHmm` fits. The build or packaging step stamps it into the files; the page shows it in its About view
and in every diagnostic report. A page cached by a Service Worker learns of a new version by fetching a small
version file with `cache: no-store` on start (or from the worker's `updatefound`), tells the person a new
version is ready, and never swaps the page under a running session. Invariant 6 reads here as: a page cached
from the previous version keeps its stored state - IndexedDB, the worker cache, non-extractable keys, granted
folder handles - across the new one.

**Distribution channels.** Each free: a free static host (GitHub Pages, or a host the owner already has); a copy
served by another product's server when that product carries the files - a change to that product, reached
through the catalog; and PWA install from either, through the web app manifest. No store channel and no package
manager; discoverability is the product page, if the product has one. `REPO-STAMP` has no channel value for
these yet: the first product that ships one adds it, catalog first, with its `CHANNEL_MATRIX` row.

**Frozen anchors.** The **origin** - scheme, host and port. IndexedDB, the Service Worker, granted permissions,
non-extractable WebCrypto keys and the PWA install all belong to it, so moving the page to another origin
forgets every stored key and setting and orphans every install - the web counterpart of a changed
`applicationId`. With it: the web app manifest `id` (the install's identity; when absent the browser falls back
to `start_url`, so set it explicitly at first publish), the Service Worker scope and the `start_url` path. The
visible name rides on top and may change.

**Permissions and privacy.** [Release checks](../skills/release/SKILL.md#before-you-ship) for a page: request a browser permission - camera,
microphone, clipboard read, notifications, persistent storage, a folder handle - at the moment the function that
needs it is used, with a one-sentence reason on screen, never at load. The privacy page lists every permission the
page can request; "no telemetry" holds only if the page talks to no address but the ones the person chose.

**Traps worth carrying in the checklist:** a page opens no raw socket, so TCP, SMB, FTP and SFTP are reachable
only through a server the product speaks to; TLS trust belongs to the browser, so a self-signed server needs a
stated trust path; an `https:` page cannot load `http:` LAN resources (mixed content); support differs per
engine - writing back to a real folder (File System Access) is Chromium-only, and nearly every iOS and iPadOS
browser is WebKit - so each function names its engine floor and says when it is unavailable, never a silently
missing control; clearing site data or storage eviction erases everything the origin holds, so a key that
identifies a device goes with it, and the product says so before sign-out.

---

## Editions - one product shipped in several forms

A single product can ship as more than one **edition** - e.g. a desktop app (Overlay A) *and* a browser
extension (Overlay D) - built from two **independent codebases with no shared code** (logic hand-ported
between them). An edition is not a *flavor* (one codebase, build-time variants); it is a separate source
tree that must stay behaviourally in sync with its sibling.

- **One product = one cross-edition ticket.** A user-facing feature is planned and shipped across *every*
  edition at once, not filed per edition.
- **A parity doc is the source of truth** (`docs/PARITY.md`) for what must match (shared constants,
  palettes, algorithm outputs, defaults) and the **intentional** differences that must not be "fixed". The
  drift guards live in DEVELOPMENT "Multi-edition parity".
- **Editions version and release independently** - each on its own trigger and cadence (a `v*` tag for the
  app, an `ext-<store>-v*` tag per extension store). The "release" operation **fans out** per edition and
  per channel; none blocks the others.
- **In-repo vs cross-repo editions use different parity mechanisms.** Editions in one repo (independent
  source trees side by side) sync through `docs/PARITY.md` + a drift gate. Editions that live in
  **separate repos** (e.g. an Android app, a desktop app, and a CLI companion of the same product) sync
  through a **frozen wire contract** instead - one page in the shared contracts catalog with a
  byte-identical test vector both ends validate against, and a pointer file in each repo (see
  "Cross-project contracts" below and [CONTRACTS.md](CONTRACTS.md)). Same goal, different home.

---

## Shared-core multiplatform clients

One repository can hold a compiled core and separate native clients that release independently. Put
shared behaviour in the core and keep each target's UI, packaging and platform integration in its
client. Choose the applicable overlays for the clients and apply each overlay's layout, distribution
and identity rules to that client.

In the repository stamp, list the distinct overlays in `overlay` and the independently released
siblings in `editions`. Several clients can use one overlay. The repository records its base client
and client-to-overlay mapping in its project record. Each client keeps the version shape, release
trigger and frozen anchors of its channels.

Keep the shared behaviour in one implementation. Replay the same reference cases on every target
that compiles the core, and record intentional platform differences with the cases or in the client's
project documentation. Plan cross-client changes in one ticket and release each client on its cadence.

KnC declares B for Android and Wear OS, A for Windows and E for its web client. Its architecture places
the common game rules in one Kotlin core and uses the same reference cases across targets.

---

## Co-shipping shapes - several artifacts, one product, one release

Distinct from *editions* (independent codebases, independent release triggers, kept in sync by a parity
doc). These are cases where **one release ships more than one binary** for **one product**, on **one
trigger**. Name them so they are not mistaken for editions or flavors:

- **Flavor** (already in the glossary) - one codebase, build-time variants of one artifact (Android
  `standard`/`lite`; a `BuildConfig` gate). One source, one toolchain, N configured outputs.
- **Dual-runtime build variant** - **one source tree compiled into two (or more) exes by two toolchains**,
  installed **side by side in one folder**, where the installer selects which exe the shortcut / file
  associations target **by the running OS**. Reference: `FastMediaSorter_Lite` ships a `net10` x64 mainline
  (`dotnet publish`, single-file) and a `net48` x86 fallback (`msbuild`) from the same `.vb` sources;
  `UseModernExe` in the Inno script points Win10+ at the mainline, Win7/8.1 at the x86 sibling. Parity is
  enforced by **compile-time seams** (`#If NETFRAMEWORK`), not a `PARITY.md` - the compiler is the gate (see
  [DEVELOPMENT.md](DEVELOPMENT.md) "Single-source multi-target"). Neither artifact is shippable alone;
  every packager builds both.
- **Co-shipped companion binary** - a second program (or a second-language build of the tool) shipped as a
  **sibling in the same release**, one tag, one zip/installer/package - **not** a flavor (it is a separate
  program) and **not** an edition (no independent release trigger, cadence, or parity doc). Examples: the
  `FastMediaSorter_Lite` **Share Manager** companion (its own `.vbproj`, own mutex, tray host, a *second*
  `<Application>` in the one MSIX package); FileDO's VB.NET GUI co-shipped beside its Go CLI. A store package
  may carry it as an extra `<Application>` in one manifest; an installer as a selectable component.

### Carried FileDO - the file engine of a Windows product

Owner order 2026-12-17 (`canon:CANONR-0548`): a Windows product that does any operation `filedo.exe` offers carries
`filedo.exe` in every package, without asking at setup, and does those operations through it.

- **What goes through it.** Every operation on the person's files, and every one the person asked for - batch, scheduled
  and per-keystroke (copy, move, delete, compare, checksum, listing, archive). The program's own bookkeeping stays in
  process: atomic writes of its settings and journals, temp cleanup, caches, hashing and crypto of data in memory.
- **What travels.** `filedo.exe` with its `LICENSE` and `THIRD-PARTY-NOTICES.txt` from the same release, folded into the
  product's notices - it links third-party modules ([RELEASE_AND_DISTRIBUTION](RELEASE_AND_DISTRIBUTION.md) §5). The
  FileDO window programs are linked, never carried. A user who cleared a FileDO setup component gets it on update.
- **x64 only.** FileDO needs 64-bit Windows 10 or later. An x86 or Windows 7/8.1 build keeps its own code, and the
  carried exe never raises a package's minimum OS or drops an architecture ([INVARIANTS](INVARIANTS.md) item 2).
- **Private copy** (`SIBLING-INVOCATION` rule 7; FileDO honours it from `filedo:FILEDO-0573`). `filedo.carried` beside
  the exe; no PATH entry, alias, `<Application>` entry, shell registration or install record. The program runs its own
  copy by absolute path from its real folder (a winget link is followed first). In winget the carried exe is not listed
  in `NestedInstallerFiles`: a listed one gets a `filedo` command link that collides with `SerZhyAle.FileDO`. State
  goes to the product's data folder (`FILEDO_STATE_DIR`), with `nohist` where `commands --json` lists it; virtual
  disks, which the user's FileDO is meant to see, stay in the shared state.
- **The boundary is a contract** (`APP-COMMANDS`, `CLI-EVENT-STREAM`; the product's registry row says consumer).
  Arguments go as an array, paths absolute, with `--json`; exit code and `reason` are read and FileDO's text is never
  shown - the product words the outcome in its own locales. Its own confirmations and safety checks stay, and `--yes`
  is passed only after them (item 9). A long run can be stopped (`--stop-file`), does not outlive the program and does
  not block its update.
- **Never depend on it to work.** Missing, quarantined, blocked (Controlled Folder Access), too old for a verb or
  failing to start: the program does the operation itself and logs why. The x86 build uses the same in-process code.
- **Staging.** The build takes the exe from the current stable FileDO release, verifies its sha256, records its version
  and fails when `commands --json` lacks a verb or option the program calls - the file verbs live in
  `families[].operations[]` (each with `options`); `commands[]` holds only the application commands. It costs about
  19 MB per package; portable
  winget zips near 100 MB have aborted installs ([winget.md](../skills/store-publish/references/winget.md)).
- **Surfaces.** The trust page (`INSTALL-TRUST`) and the security posture inventory
  ([SECURITY_AND_PRIVACY](SECURITY_AND_PRIVACY.md) §7) name the carried `filedo.exe`. A release does not wait for
  signed builds to carry it.

## Companion editor / IDE extension - a thin helper on its own channel

Distinct from both an *edition* (a full second form of the product, kept in behavioural parity) and a
*co-shipped companion binary* (a sibling program in the **same** release/tag). A **companion editor
extension** is an **in-repo, code-independent** helper (a `vscode-extension/` subtree, TypeScript, no shared
code with the app) that surfaces **one** piece of the parent app's state where the app itself cannot reach -
e.g. rendering the layout marker at the VS Code (Monaco) caret, which an external overlay can't track.
Because it reimplements none of the product's logic, it needs **no parity doc**. Its defining traits:

- **Coupled by a one-way on-disk contract, not shared code.** The app writes a small state file
  (`%LOCALAPPDATA%\<App>\<state>.txt`, or `%ProgramData%` when packaged - see the MSIX cross-process note in
  [CHANNEL_MATRIX.md](CHANNEL_MATRIX.md)); the extension polls it. This is a degenerate in-repo case of the
  producer-frozen / consumer-forward-tolerant contract rule below, one product, two processes/languages.
- **Its own channel, version clock, and cadence.** It ships to the **VS Code Marketplace**
  (`npx @vscode/vsce publish`), on its **own semver** (decoupled from the app's date tag) and **only when the
  subtree changed** - a release op gated on a subtree diff, not on the app version. See the VS Code
  Marketplace row in [CHANNEL_MATRIX.md](CHANNEL_MATRIX.md).
- **Frozen anchor:** the Marketplace **extension id `<publisher>.<name>`** - changing publisher or name
  orphans installs; the signing/publish PAT is ambient, never committed. Reference: `CyrFlip`'s
  `SerZhyAle.cyrflip-vscode` beside the desktop app.

## Cross-project contracts

When two products - or two editions of one product living in separate repos - share a wire format or
on-disk file, that format is a **frozen contract**, owned by one repo and consumed byte-identically by
the others.

- **Home:** the shared contracts catalog, in the folder named after the *function*, with its conformance
  vectors beside it. The producing repo keeps a local **pointer** at `dev/contracts/<ID>.md` (legacy
  `docs/contracts/<ID>.md`, tracked in `canon-home`) - id, version, home, role - and never a copy. The full law,
  and the one rule doc that gives the catalog's path, is [CONTRACTS.md](CONTRACTS.md); this section only places it
  among the other coupling shapes.
- **Example:** `FMSCFG`, the `.fmscfg` config format, produced by the companion and consumed by the Android
  importer - a byte-identical canonical vector on both ends. The Go repo is the reference implementation
  even though the companion is discontinued as a shipped product.
- **Rule:** a contract changes only in the catalog, with a version bump carried by the wire field
  (`schemaVersion` or its equivalent), never a silent reshape. Producers stay frozen at the shipped shape;
  consumers stay forward-tolerant (accept a higher `schemaVersion` they can still parse, refuse a higher
  MAJOR cleanly). Reorganizing folders is safe; changing the wire shape breaks every counterpart that
  shipped against it.

**A consumed *release artifact* is a third coupling shape** - distinct from an edition (kept in sync by a
parity doc) and from a wire contract owned in-repo. A product may depend at runtime on **another product's
published release output**: e.g. a data bank downloaded from the producer's GitHub Release / a known URL,
not a file the consumer's user hands it. Because the consumer does not own the format and cannot bump it,
the same **producer-frozen / consumer-forward-tolerant** rule applies, plus two consumer-side invariants:

- **Preserve user-authored local data across a refresh.** Ingesting the external artifact must never
  destroy the user's own records - key by a stable id, update/remove only *producer-origin* rows, and leave
  manually-added or imported rows untouched.
- **The fetch stays explicit.** No silent background download of the external artifact; the user (or an
  obvious action) triggers each refresh.

Record the consumed shape in the catalog even though you do not own it - a consumer row in the registry and
a **read-only** pointer at `docs/contracts/<ID>.md` - plus a local vector, so a breaking upstream
change is caught by a test rather than by a user. Reference: `STREAM-BANK`, the stream bank FastMediaSorter
publishes and StreamsPlayer consumes. What the archive must look like and what a merge may touch are that
contract's rules to state - restating them here would fork them.
