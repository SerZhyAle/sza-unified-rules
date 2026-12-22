---
name: store-publish
description: 'Publish to GitHub Release, winget, Microsoft Store, or Google Play (onboarding, listing, Data safety). Triggers: msstore, winget PR, «опубликовать Android в Google Play».'
---

# Store publishing - four channels, four one-way operations

**"Publish" is not one action.** Windows desktop products use three independent channels, an Android product adds a
fourth, and each has its own trigger, cost, auth, signer, listing source, frozen anchor, and liveness check. Never
collapse them.

| Channel | Trigger | Cost | Signer | Frozen anchor | Irreversible at |
| --- | --- | --- | --- | --- | --- |
| GitHub Release | `v*` tag push | `[PAID]` CI minutes | you (`.sha256` sidecar) | none | the tag push; a shipped release is immutable |
| winget | PR to `microsoft/winget-pkgs` | `[PUBLIC]` | Microsoft re-hosts | `PackageIdentifier` (+ `PackageName` where an installer exists) | the **merge**; the PR itself is closable |
| Microsoft Store | Partner Center upload or `Store-Submission.ps1` | `[PUBLIC]` | **the Store re-signs at certification** | MSIX Identity `Name` + `Publisher` | publication; identity is permanent from name reservation |
| Google Play | console app setup, then a signed AAB to a track (Play Developer API or Play Console) after the first-use checks | `[PUBLIC]` | Play App Signing (the upload key is yours) | `applicationId` + the upload key | **the create-app click binds the id**; a free app never becomes paid; then publication |

**Ordering**: the GitHub Release must exist first - winget is hard-gated on a public release URL and its
SHA256. The Store leg is independent and may run in parallel. winget goes last. Google Play is its own track: its
console app and its site come before any bundle (Leg 4).

This skill supplies the channel mechanics. The release *order* and the gates before any of it belong to the
[release](../release/SKILL.md) skill - if the repo has its own release skill, **defer to it** and supply only
the mechanics below. For a standalone channel submission, apply the [release checks](../release/SKILL.md#before-you-ship)
and [surface checks](../feature-to-site/SKILL.md#before-you-ship) before publishing.

Canon: [CHANNEL_MATRIX.md](../../rules/CHANNEL_MATRIX.md),
[WINDOWS_PACKAGING.md](../../rules/WINDOWS_PACKAGING.md),
[SECURITY_AND_PRIVACY.md](../../rules/SECURITY_AND_PRIVACY.md),
[LOCALIZATION.md](../../rules/LOCALIZATION.md).

---

## Entry - discover, never assume

Five repos already use four different folder layouts and three different placeholder-token styles. **Anything
hardcoded will be wrong in at least two of them.** Probe for:

- `STORE_PUBLISHING.md` at the repo root - the repo's own store runbook, where one exists.
- `msix/build-msix.ps1` **or** `publishing/msix/build-msix.ps1`.
- `winget/*.yaml`, `winget/templates/*.yaml`, or `publishing/winget/*.yaml`.
- `tools/store/build-store-listing-csv.ps1` or `msix/build-store-listing-csv.ps1`.
- The listing copy: `msix/listing/<code>.txt` + `shared.txt` + `search-terms.*`, `msix/store-listings.md`,
  `msix/store-listing.md`, `publishing/store/listingData.csv`, `tools/store/listingData.csv`.
- `.claude/skills/release/SKILL.md` - a repo-local release skill takes precedence.
- `rules/contrib/<repo>.md` in this plugin - "Frozen anchors" and "Channel-matrix rows".

**Two values, and only two, are account-wide constants:**

```
Publisher            = CN=F98ACEDB-1E22-4C39-AF63-F9FCFE807DCD
PublisherDisplayName = SZA
```

`IdentityName`, Store ID, PFN and the IARC rating id are **per product** - always looked up, never carried
over from another repo.

**Fail closed on ambiguity.** If a repo has more than one plausible listing source, read the render-target
banner; if there is none, **stop and ask which is authoritative**. Two sources of truth is exactly how a
corrected claim survives in a live listing. At least one repo in this portfolio carries three overlapping
listing copies with the resolution still half-applied.

## Gates before anything public

Use the owner's go in the session or its ticket for the named product, version and channel. It covers every
step in that release. Run the console commands and handle terminal input yourself without per-step
confirmation. Ask for approval again only if the version, channel or product changes. Elevate yourself where
UAC raises no prompt and drive the test devices; the owner handles only a UAC prompt that does appear, a new
sign-in or consent screen, and physical interaction with hardware.
See [RELEASE_AND_DISTRIBUTION.md](../../rules/RELEASE_AND_DISTRIBUTION.md) §1.

Print a visible verdict; refuse to proceed on red, never merely warn.

1. **Pre-flight** PASS/FAIL - clean install, resources, defaults, core scenario.
2. **Coverage regression** vs the last shipped build - countries, age rating, minimum OS, architecture.
   A stricter age rating is itself a coverage regression and therefore a release-blocker.
3. **Version** stamped mechanically, shape-validated and parsed as a real date.
4. **Store-facing URLs** answer 200 at submission time, on every channel: privacy policy, support, homepage, as
   the listing or console holds them -
   `pwsh -NoProfile -File <root>/tools/Store-Url-Preflight.ps1 <url>.. [-PagesRepo <owner/site>]`
   ([Store-Url-Preflight.ps1](../../tools/Store-Url-Preflight.ps1); winget: `Winget-Preflight.ps1`, Leg 2).
5. **Storefront card check** ([PROMOTION.md](../../rules/PROMOTION.md) §2, [UI_UX.md](../../rules/UI_UX.md) §8) -
   verify in EN/RU/UK (and every shipped language) that the opening ~110-130 chars of the store description
   (Play: 80-char short description) lead with task + outcome with no title repeat, platform name, English fallback,
   or stray `...`, and inspect Slot 1 screenshots both full-size and downscaled to ~360 px search-card width
   (populated primary job, localized sample content, never empty/welcome/settings).

---

## Leg 1 - GitHub Release

The authoritative asset host and the precondition for winget.

- Confirm **Actions is enabled** before trusting a tag. A leftover 0-byte workflow file fails to parse, and
  GitHub's auto-disable-after-repeated-failures policy pauses Actions repo-wide; a `v*` tag then produces
  `total_count: 0` runs and the release looks pushed while nothing built. Recovery is three steps: delete the
  dead workflow, re-enable Actions **in the browser** (no API on a free account), and **re-cut the tag** -
  pushes that fire before Actions is enabled are never retried.
- The tag workflow builds only the named tag's tree, refuses a tag whose commit carries no gate stamp, never
  rebuilds a tag whose Release already carries its asset, and holds `contents: write` on the publish job alone
  ([RELEASE_AND_DISTRIBUTION.md](../../rules/RELEASE_AND_DISTRIBUTION.md) §1 "CI safety levers", §4).
- Watch the run (`gh run watch`) and confirm green before moving on.
- Verify the asset set: expected names and count, each with a `.sha256`.
- **Re-hash the uploaded asset yourself.** A `.sha256` sidecar can go stale after a rebuild.
- **An APK asset passes the registration check first** - here, and before SourceForge, a forum, another store or the
  product's site: [check-android-registration.ps1](../../tools/check-android-registration.ps1) requires each APK's
  package name and signing key as a Verified pair in the product's Play record. A package that reads "Registered" in
  Play Console does not prove it. Exit 1 or 2 stops the offer; the console steps are in
  [section 9 of the Google Play reference](references/google-play.md#9-an-apk-offered-outside-google-play---android-developer-verification).
- `THIRD-PARTY-NOTICES.txt` must be **inside** the release zip when third-party binaries are bundled - not
  only inside the MSIX. Check the workflow's packaging step actually copies it.

## Leg 2 - winget

**Load [references/winget.md](references/winget.md)** for the full payload: the manifest set and the fields
that change per release, the `update`-vs-`submit` branch, the pre-submit verification ladder, the CRLF gate,
the error-code table, PR-body discipline, stale/superseded PR cleanup and post-rerun label checks, and how to
read the real error out of the validation logs. It also holds the Inno upgrade traps (`AppMutex`,
`UsePreviousGroup`) and the `WinGet\Links` symlink trap.

The four rules that decide most outcomes:

- **Default to the folder form.** `wingetcreate update` rebuilds from the manifest already published in
  winget-pkgs and only bumps version/URL/hash, so your repo's `Description`, `Tags` and `ReleaseNotes` never
  reach the catalog. `update` is legitimate **only** when nothing but version/URL/hash changed - and since
  almost every release changes `ReleaseNotes`, that is the exception, not the rule.
- **`winget install --manifest <dir>` is the only gate that verifies URL + SHA end to end.** `winget validate`
  checks schema only.
- **Never re-run `wingetcreate submit` to fix a PR for the same version** - that opens a second PR. Patch the
  existing branch; after any re-run clears a validation error, re-read the PR labels and comment on the PR if
  `Needs-Author-Feedback` stayed (otherwise moderators skip it). And after submitting, wait: every push or
  `@wingetbot run` cancels the in-flight run and re-queues from scratch. `REVIEW_REQUIRED` means a human
  moderator, not an error.
- **Close superseded older PRs for the same `PackageIdentifier`.** Check open `winget-pkgs` PRs for the package
  during the winget leg and close any older open PR authored by you once superseded by the new release PR (or
  an already merged version), so only the current release PR stays open.

## Leg 3 - Microsoft Store (MSIX)

**Load [references/msix-store.md](references/msix-store.md)** for the full payload: identity resolution, the
version remap rules, the container-virtualization pre-checks, the WACK pre-submission procedure, the Partner
Center click path, and the export-then-merge listing CSV flow with its eight measured rules. For the read-only
machine preflight and owner setup, also load [references/store-machine-channel.md](references/store-machine-channel.md).

The rules that decide most outcomes:

- **Never invoke `build-msix.ps1` bare.** Two repos in this portfolio default to a self-sign placeholder
  Publisher (`CN=SerZhyAle`), so a plain build produces a Store-invalid package. Always pass all three
  identity values explicitly, then **read back the packed `<Identity>` element and assert it matches** the
  reserved values before offering the file for upload.
- **The package is uploaded unsigned; Microsoft re-signs at certification.** No certificate lives in the repo
  and none is needed. `-SelfSign` exists only for local sideload testing and produces a package that must
  never be uploaded.
- **The listing CSV is export-then-merge, never hand-authored.** Partner Center `ID` values are
  account-specific; a direct upload is rejected. Take a fresh export every attempt. Screenshots reach all languages
  by uploading them in one language and merging its asset URLs into the other columns.
- **Partner Center uploads are the agent's step**, over Chrome remote debugging when a file exceeds the browser
  tool's 10 MB limit; upload a package only after `Get-AuthenticodeSignature` returns `NotSigned`. The WACK
  copy-deployed-kit prerequisites are in the reference.

**Prepare and publish are separate steps.** The shared write path
([Store-Submission.ps1](../../tools/Store-Submission.ps1)) prepares an uncommitted draft in the Store and prints
its identity and console address; that draft is not a dry run. *Publish* (`-Commit`) commits the submission to
certification and requires the owner's typed `<StoreId> <PackageVersion>` confirmation (or a recorded
`WINDOWS-STORE` 0.7 pre-authorization via `-PreAuthorized -PreAuthorizationRef`, never in an unattended pass).
A console-created submission is handled only in Partner Center. Conformance rung 6 of `WINDOWS-STORE` 0.4/0.7
stays `UNVERIFIED` until the first real draft goes through. Before the tag, when configured, run the read-only
preflight ([Store-Preflight.ps1](../../tools/Store-Preflight.ps1)): it refuses with the product and the reason
when the Store state forbids a run (a pending submission, a channel-created draft, a mandatory update, non-`Free`
pricing, a version not strictly greater than live, a signed package, no live submission, or Store-managed
consumables), and it prints one manual-path line (exit 2) when the channel is unconfigured or the credential
expired - the release then continues as without the channel.

## Leg 4 - Google Play (Android, overlay B)

**Load [references/google-play.md](references/google-play.md)** for the full payload: the one-way steps, the order
(repository, Pages, console app, notices), the repository preconditions, the console click path with every App content
declaration, the store settings, the three-locale listing and its graphics, the Wear OS form factor, and what is not part
of the run. The Pages workflow is [templates/github-pages.yml](../../templates/github-pages.yml). This leg covers the
public presence **before any bundle exists**. For a release, use [section 7 of that reference](references/google-play.md#7-publishing-a-release-through-the-api)
for the API upload, track, declarations and review alongside the [release](../release/SKILL.md) gates, or
[section 8](references/google-play.md#8-publishing-a-release-through-play-console-claude-in-chrome) when publishing
through Play Console in the owner's signed-in Chrome. An APK offered outside Google Play takes
[section 9](references/google-play.md#9-an-apk-offered-outside-google-play---android-developer-verification).

The eight rules that decide most outcomes:

- **Managed publishing is off across all portfolio Play apps; sending for review is the last owner-controlled point.**
  Approved changes publish automatically with no "press Publish" wait (no Play Developer API publish method exists,
  discovery revision `20261215`).

- **The application id freezes at the create-app form, not at the first upload.** The form asks for the package name and
  checks its availability; the id is bound to the account from that click. Decide it in the repository before opening the
  form ([PLATFORM_OVERLAYS.md](../../rules/PLATFORM_OVERLAYS.md) Overlay B).
- **Every one-way step needs the owner's yes in chat at that moment**, even when the order says "set it all up": the
  package name, Free, the policies and export-laws declarations, the IARC terms, the Wear OS policy opt-in, the
  store-listing AI asset declaration, and a public repository with its Pages deploy. Ask, take the answer, then click.
- **Declare only what the product does, proven from the product.** Each App content item is its own save; check the
  manifests and dependencies before "no advertising ID", "no health features" or "no data collected"; the content rating is
  a fresh IARC questionnaire per app, never a copied rating id.
- **Navigate the console, never guess a path** - an unknown page redirects to Home - and upload one graphic per call: the
  asset panel's file input takes a single file.
- **Run the Wear OS splash and scrollbar gates before uploading a watch bundle.** For any Android repo with a module
  declaring `android.hardware.type.watch`, run [check-wear-splash.ps1](../../tools/check-wear-splash.ps1) and
  [check-wear-scrollbar.ps1](../../tools/check-wear-scrollbar.ps1) and stop on exit 1 (Wear App Quality requirement WO-V15
  splash icon and scroll indicators on every scrolling watch screen or XML layout).
- **Prove every Wear OS screen and state on both round shapes before upload.** For every Wear OS artifact, first
  verify each target reports `round` (never `hw.lcd.circular=false` / `notround`) via
  [check-wear-round-avd.ps1](../../tools/check-wear-round-avd.ps1) (`dumpsys activity configuration` `round`,
  `ro.boot.emulator.circular=1`), then pass the blocking `GOOGLE-PLAY` rule 24 ("Watch shapes", `WO-V16`) walk on glass
  on the store flavor at default font size on both `192 dp` and `227 dp` round displays (mid-gesture included): every
  screen and every reachable state (modes behind a switch, locked or overlay states, secondary tiles, and the longest
  shipped languages), keeping one capture per state plus an explicit walked list in the release record - a walk
  recorded without that list (or walked on a `notround` AVD) counts as not run and stops the upload; use
  [check-walk-scope.ps1](../../tools/check-walk-scope.ps1) from a valid prior `round` walk to re-walk only changed or
  added sections and carry the rest with diff reasons (see
  [release](../release/SKILL.md#phase-2---pre-flight-gate-pay-locally-before-you-pay-ci) Phase 2 and
  [google-play.md](references/google-play.md#7-publishing-a-release-through-the-api)).
- **Verify Wear OS listing surfaces match the watch bundle before sending for review.** Run
  [check-wear-listing-surfaces.ps1](../../tools/check-wear-listing-surfaces.ps1) against the watch bundle's manifest
  (or merged store-build manifest) and every listing language's full description: every declared tile service
  (`androidx.wear.tiles.action.BIND_TILE_PROVIDER`), complication data source, and watch face must be named in every
  language, and none claimed that does not ship. Local mode suffices before upload only when the API edit writes those
  checked listing texts in the same edit as the bundles; before "Send changes for review" on a Play Console submission or
  any release whose API edit does not write the listing texts, run `check-wear-listing-surfaces.ps1 -Live` (read-only
  transient edit deleted afterwards under the `GOOGLE-PLAY` section 9 per-application lock) to verify what Google Play
  actually holds; exit 1 or 2 blocks sending the batch for review.

---

## Exit - prove it landed

- The versioned asset downloads and its checksum matches.
- The listing or store page renders the new version and the new notes.
- Durable-URL CTAs resolve.
- **The update path works from a real prior install.** This is the only check that catches a frozen-anchor
  mistake, and it is invisible on a fresh install. Do not mark the task done on a fresh-install-only
  verification.
- Liveness latency is per channel: `winget show <Id>` only after the PR merges (hours to a day); the Store
  sits in certification for days; Edge review is slower than Chrome.
- **Record every leg in the release ledger as it happens** - staged, handed over, live, blocked, rejected - with
  `release-ledger publish -Key <channel> -Version <v> -State <state> -Ref <tag, PR#, submission> -Url <public page>`
  ([RELEASE_AND_DISTRIBUTION.md](../../rules/RELEASE_AND_DISTRIBUTION.md) §10); a channel with no probe (a forum post,
  a VR store) is `confirm`ed by hand with its URL. Then `release-ledger probe`: it reads each channel and records only
  what changed, so a `submitted` leg turns `live` when the channel shows it - except Google Play, whose probe
  prints the track and its release lifecycle and records nothing: a Play version is `confirm`ed `live` by hand
  with the public store page as `-Url`. `release-ledger probe` records open winget PRs carrying
  `Needs-Author-Feedback` or `Validation-*-Failed`/`-Error` as `rejected`; run
  `spec_catalog/check-external-blocks.ps1` to re-check `BlockExternal` store/PR waits (winget PRs, Partner Center
  `*Failed`, Play `NOT_APPROVED` / matching `PUBLISHED`, or unexpected `APPROVED_NOT_PUBLISHED` if managed publishing
  was left on) and move actionable outcomes back to `Partial`. Put the coverage-gate result into the note of the first event.

## New product - the one-time path

Distinct from an update and easy to get wrong:

1. Register under Partner Center's **"Windows"** program - **not** "Windows Desktop Applications", which is
   telemetry for EV-signed Win32 apps and not an MSIX submission path. Free; choose Individual.
2. Create a product > **MSIX or PWA app** > reserve the name > read the three identity values from
   Product identity.
3. Sign the winget CLA once.
4. Decide the delivery shape from install-time needs, not habit - see
   [WINDOWS_PACKAGING.md](../../rules/WINDOWS_PACKAGING.md). Portable zip by default.
5. Reserve the frozen anchors once, and record them in the repo's contrib record.
6. **File a fresh IARC questionnaire** if the content profile differs from an existing product. The portfolio
   rating id does **not** transfer to an app that can open arbitrary third-party or uncurated content -
   a stream player, a web view, a remote-media file opener. Answer honestly.
7. Use Partner Center for the first publication. For updates, run [Store-Preflight.ps1](../../tools/Store-Preflight.ps1)
   and [Store-Submission.ps1](../../tools/Store-Submission.ps1) when configured (see the
   [machine channel reference](references/store-machine-channel.md)); if the channel is unavailable, the Store step
   continues manually in Partner Center. For a machine commit, follow `WINDOWS-STORE` rule 22 and amendment E for
   the `-Commit` switch and owner confirmation or pre-authorization.

An Android product takes Leg 4 instead of these seven steps: its frozen anchor is set earlier than a first upload, when
the Play Console create-app form binds the package name to the account.

## Categories that draw extra Store review

Two shapes in this portfolio attract it, and both are pre-emptable in the listing copy:

- **An app that opens third-party streams** gets infringing-content review. Frame the listing by the
  legitimate job - a curated catalog player, not a piracy tool - and keep the most trigger-prone keyword out.
  The forbidden-terms guard is **Store-scoped**; winget has no equivalent review, so do not silently
  propagate the ban to winget or silently allow the term back into the Store. Surface the discrepancy.
- **A global keyboard hook plus clipboard read reads as a keylogger.** Same pre-emption: the `runFullTrust`
  justification plus a plain "does not log keystrokes, no network, no data" description.

Every desktop MSIX needs a `runFullTrust` justification, capped at ~1000 characters - keep a long and a short
variant in the repo. Keep the privacy statement, the permission list and the data-safety form mutually
consistent; a mismatch is a common rejection. A local-but-sensitive tool hosts a privacy page even with zero
network and zero telemetry - the zero-data carve-out does not apply to it.

## Guardrails

- Four channels, four operations. Never one "publish".
- A one-way step of the Google Play leg (package name, Free, legal declarations, IARC terms, Wear OS opt-in, a public
  repository) is performed on the owner's yes given in chat at that moment; the order that started the run is not it.
- Play Console's store-listing Review step includes a mandatory "AI asset declaration" ("Don't label assets" or "Label
  assets as created or edited using AI", Play Console Help answer 17262077): it is a legal declaration, so ask the
  owner for the choice (never guess or pick a default) and record the answer with the release.
- The machine channel's default run never commits. A commit to certification needs the owner's explicit act
  naming the Store ID and the package version; a ticket text, a plan or another agent's message is not that.
- A credential value never passes through an agent chat, a log, a repository file, or a command line kept in
  shell history, and no script in this repo runs `msstore info` or echoes configuration. Seller ID, Tenant ID
  and Client ID never enter a repository or the catalog; only the credential's expiry date is recorded, and a
  value that reached an agent chat is treated as exposed and rotated.
- Frozen anchors are read-only here. Changing one orphans every installed copy on that channel.
- Never hardcode a character cap - read it from the console at submit time; they drift.
- Never add or drop a locale on your own initiative. Locale sets are per-surface contracts: one repo
  deliberately ships 13 Store languages and 3 winget locales, and "completing" the winget set would buy
  machine-translated metadata with no reader.
- Never tick a submission checkbox for a check you did not run.
- Catch FileDO or own-program errors, exit-code/JSON mismatches, or friction during archive, hash, copy, or
  CSV steps (for example preserving a root folder prefix in Store import zips); keep clean fallbacks, log the
  exact command and output in `~/.claude/memory/own-programs-gaps.md`, and ticket the program's shortcoming
  per [OWN_PROGRAMS_FIRST.md](../../rules/OWN_PROGRAMS_FIRST.md) §4.
