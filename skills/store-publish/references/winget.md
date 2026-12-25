# winget - the full payload

Reference for the `store-publish` skill, Leg 2. Everything here is measured in this portfolio, not guessed.

## The manifest set

A winget package is three or more YAML files in one folder,
`manifests/<first-letter>/<Publisher>/<Package>/<version>/`:

- **version manifest** `<Id>.yaml` - `PackageIdentifier`, `PackageVersion`, `DefaultLocale`,
  `ManifestType: version`, `ManifestVersion`.
- **installer manifest** `<Id>.installer.yaml`.
- **default-locale manifest** `<Id>.locale.en-US.yaml`, plus optional `<Id>.locale.<code>.yaml`.

### Must change every release, and must be identical across all files

- `PackageVersion` - **quote it**. A bare numeric stamp like `2606120121` is otherwise read as a number.
- `InstallerUrl` - carries the version twice, in the tag and in the asset name.
- `InstallerSha256`.
- `ReleaseDate` - ISO `YYYY-MM-DD`.
- `ReleaseNotes` **per locale**, and `ReleaseNotesUrl`.

The files carrying `InstallerSha256` cannot exist before the asset, so they are the one generated change that
legitimately follows the tag: a **single scripted commit right after the publish**, verified against the
published `.sha256` before the PR, with nothing else folded into it.

`ReleaseNotesUrl` convention is currently split in the portfolio: `/releases/tag/v<ver>` pins the notes to the
version the manifest describes, `/releases/latest` drifts as soon as the next release ships. Prefer the
tagged form; if the repo uses `/latest`, follow the repo and flag it.

### Must never change

- `PackageIdentifier` - ever, from the first merge.
- `PackageName` **where an installer exists** - it must equal the installed ARP DisplayName, which is how
  `winget upgrade` correlates an installed copy with the catalog entry. Rebranding the product does not
  release this: the name stays frozen and only the descriptions change.
  *Corollary*: this coupling exists only where an installer registers ARP. A portable-zip package has no ARP
  entry, which is why a portable product can legitimately carry a localized `PackageName` per locale.
- `ManifestVersion` - unless the winget-pkgs PR template asks for a newer schema. Do **not** bump it merely
  because a newer client exists. Check the highest directory in
  `microsoft/winget-pkgs/doc/manifest/schema/` rather than trusting memory. The portfolio currently sits on
  `1.12.0`.
- `MinimumOSVersion` / `Architecture` describe the **installer**, not the narrowest exe inside it. A setup.exe
  that also installs a 32-bit fallback for older Windows must declare the *lower* floor, or the package is
  hidden from exactly the machines the fallback exists to serve. Where a repo carries this as an in-file
  comment, do not "fix" it.

## The `update`-vs-`submit` branch

The repos contradict each other here; this is the arbitration.

- `wingetcreate update <Id> --version .. --urls .. --submit` rebuilds from the manifest **already published in
  winget-pkgs** and only bumps version, URL and hash. Your repo's `Description`, `ShortDescription`, `Tags`,
  `Moniker` and `ReleaseNotes` never reach the catalog.
- **Use `update` only when nothing but version/URL/hash changed.**
- **Otherwise use the folder form**: copy the manifests to a **yaml-only** scratch dir, substitute the
  placeholder tokens, validate, install-test, then `wingetcreate submit <dir>`.

Because almost every release changes `ReleaseNotes`, the folder form is the default.

Token styles differ per repo - `__VERSION__`/`__URL__`/`__SHA256__`, `REPLACE_VERSION`/`REPLACE_SHA256`/
`REPLACE_RELEASE_NOTES_<LANG>`, or literal values already substituted. Read the manifests.

**Why yaml-only**: `winget validate --manifest winget/` on the repo folder trips over a `README.md` in that
folder being parsed as YAML.

**Keep the folder flat.** `--manifest` rejects a folder with subdirectories, so an archive of past submissions
(`winget/manifests/`) breaks the gate. Keep the history outside the folder, and point `wingetcreate update
--out` there - never at `winget/`.

## Pre-submit verification ladder - all blocking, in order

1. Confirm the GitHub Release asset exists, and **re-hash it yourself**. Sidecars go stale after a rebuild.
2. **Re-stamp every manifest file of every locale** - `PackageVersion` in all of them, `InstallerUrl` +
   `InstallerSha256` in the installer file, `ReleaseNotesUrl` in the default locale (a 15-file set is not "three
   manifests"). Skip this and the local install test below re-verifies the *previous* zip.
3. `winget validate --manifest <yaml-only dir>` - **schema only**. It does not download the URL and does not
   verify the hash. `Manifest Warning: Field usage requires verified publishers. [Icons]` is not noise: the
   submission copy carries an `Icons` block it may not - see the Icons section below.
4. `winget settings --enable LocalManifestFiles`, then `winget install --manifest <dir>` - the only gate that
   verifies URL + SHA end to end.
5. Line endings: `git ls-files --eol -- manifests/<letter>/<Publisher>/<Pkg>/<ver>/*`.
   Bad is `i/mixed w/mixed attr/text=auto`; good is `i/mixed w/crlf attr/text=auto`.
6. Grep every substituted `ReleaseNotes` value for `': '` before validating - see the colon-space trap below.
7. Live URLs: `pwsh -NoProfile -File <root>/tools/Winget-Preflight.ps1 -ManifestDir <yaml-only dir> [-PagesRepo <owner/site>]`.
   Every `*Url` (homepage, privacy, support, license, release notes, installer) must answer 200, and a site
   published by an Actions workflow must have Pages `build_type` `workflow`. Exit 1 stops the submission:
   winget-pkgs URL validation rejects a dead landing (CyrFlip PR#508866, three `privacy.html` pages at 404).

For an Inno shape, additionally run
`setup.exe /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /CURRENTUSER` and confirm exit 0 plus an ARP entry
with the right `DisplayVersion`. Pre-check Defender yourself with
`MpCmdRun.exe -Scan -ScanType 3 -File <asset>` before the pipeline does.

## Line endings - the gate and the repair

winget-pkgs rejects LF or mixed endings with `Validation-Line-Endings-Error`. Repair, preserving UTF-8
no-BOM and normalizing to CRLF (prefer FileDO MCP `list` when available; omit `--bom` because `--bom`
writes UTF-8 with BOM):

```powershell
$dir = '<dir>'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$hasFileDo = [bool](Get-Command filedo -ErrorAction SilentlyContinue)
$canExactText = $false
if ($hasFileDo) {
  filedo can read-text --keep-eol --json *> $null
  $canRead = ($LASTEXITCODE -eq 0)
  filedo can write-text --encoding --json *> $null
  $canWrite = ($LASTEXITCODE -eq 0)
  $canExactText = $canRead -and $canWrite
}
$files = if ($hasFileDo) {
  $res = (filedo list $dir --name '*.yaml' --depth 1 --type file --json | ConvertFrom-Json)
  if ($LASTEXITCODE -ne 0) { throw "filedo list failed ($LASTEXITCODE): $dir" }
  $res.data.files | ForEach-Object { Join-Path $dir $_.path }
} else {
  Get-ChildItem -LiteralPath $dir -Filter '*.yaml' -File | Select-Object -ExpandProperty FullName
}
foreach ($path in $files) {
  if ($canExactText) {
    $rd = (filedo read-text $path --keep-eol --only text --json | ConvertFrom-Json)
    if ($LASTEXITCODE -ne 0) { throw "filedo read-text failed ($LASTEXITCODE): $path" }
    $n = [System.Text.RegularExpressions.Regex]::Replace([string]$rd.data.text, '\r\n|\n|\r', "`r`n")
    filedo write-text $path --text $n --encoding utf-8 --replace --json | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "filedo write-text failed ($LASTEXITCODE): $path" }
  } else {
    # Fallback when FileDO is absent or older than 2612242211 (--keep-eol / --encoding).
    $c = [System.IO.File]::ReadAllText($path)
    $n = [System.Text.RegularExpressions.Regex]::Replace($c, '\r\n|\n|\r', "`r`n")
    [System.IO.File]::WriteAllText($path, $n, $utf8NoBom)
  }
}
```

**Never edit manifests with `sed`** - default settings rewrite line endings and produce huge no-op diffs.
Set `git config core.autocrlf false` in the fork checkout so git does not rewrite on commit.

## The installer shape, and the four aborts that actually happened

Shape is chosen by install-time needs, not habit:

- **Portable zip** when the app needs no install-time work: `InstallerType: zip` +
  `NestedInstallerType: portable` + one `PortableCommandAlias` per exe.
- **Inno `setup.exe`** when it needs shortcuts, file associations, ARP presence, or install-time logic:
  `InstallerType: inno`, pointed at the setup.exe directly.
- **WiX MSI** where a channel demands `.msi` - usually still shipped to winget as zip+portable with the MSI
  as a direct-download sub-asset.

Four real aborts on one PR, ~12 hours lost:

| Shape | Failure |
| --- | --- |
| `single-exe.zip` self-extracting bootstrap | Defender ML flags `Program:Script/Wacapew.A!ml`. Persistent false positive. Never point winget at one. |
| Heavy portable zip (~99 MB) | Archive scan passes, extraction takes ~2 min, install aborts `0x80004004` (E_ABORT) mid-placement. The same shape works with a smaller payload. |
| Inno + `Dependencies: Microsoft.VCRedist.2015+.x64` | Dependency-resolution loop; VCRedist returns `0x8A150010`, package aborts `0x8A150044`. The app installs fine undeclared - validation never launches it. |
| Inno + `Scope: user` | Harness runs `--scope user` with `Elevation: False`, aborts `0x8A150044` "no suitable installer". **Omit `Scope` entirely.** |

The winning shape passes because it is not an archive (no local malware scan, no slow extraction), has no
dependency churn, and its `.iss` sets `AppVersion={#Version}` so the ARP `DisplayVersion` equals
`PackageVersion` - exactly what Installation Validation matches on. `PrivilegesRequired=lowest` installs
per-user.

### Inno upgrade traps (the install passes, the upgrade exits 1)

- **No `AppMutex` for an app that lives in the tray or starts at logon.** Inno checks it before
  `PrepareToInstall`, and winget's `/SUPPRESSMSGBOXES` answers the close-the-program prompt with Cancel, so
  every upgrade exits 1 without touching a file. Stop the program, the service and the worker in
  `PrepareToInstall`, in dependency order, instead.
- **`UsePreviousGroup=no` when the group page is hidden**, or Inno keeps reusing the old Start-menu folder.
- Test the **upgrade** over a running prior install with the same `/VERYSILENT /SUPPRESSMSGBOXES` flags the
  harness uses, not only a fresh install.

## Error-code table

| Symptom | Cause and fix |
| --- | --- |
| `0x8A150044` | A declared `Dependencies` (drop VCRedist) **or** `Scope: user` (drop `Scope`). |
| `0x80004004` | Heavy portable-zip payload. Switch shape or shrink it. |
| `Program:Script/Wacapew.A!ml` | A self-extracting bootstrap zip was pointed at. Never do that. |
| `Validation-Line-Endings-Error` | Mixed or LF endings. Repair as above. |
| Upgrade exits 1, no file touched | An Inno `AppMutex` on a resident app; `/SUPPRESSMSGBOXES` answered Cancel. See the Inno upgrade traps. |
| `mapping values are not allowed in this context` | A `': '` inside a substituted plain scalar - the YAML scanner reads it as a nested mapping. Use a spaced hyphen, or a block scalar (`ReleaseNotes: \|-`, `Description: >-`) which tolerates `: `. **First thing to check** when validation rejects a manifest that looks fine. |
| `Manifest Warning: Field usage requires verified publishers. [Icons]` | The submission copy carries an `Icons` block - a verified-publisher field the community repository does not accept. Strip it from the submission copies; see the Icons section. |

**Non-blocking noise, ignore it**: the "Missing property `NestedInstallerType`/`NestedInstallerFiles` /
Sequence `Tags` contains fewer items" note is an informational `Validation-Guide` that fires whenever the
installer shape differs from the previously published version. "Signature Update failed / Inconclusive
Signature update" is the validation VM failing to update Defender signatures - environmental.

## Submit, PR body, and recovery

**Submit**: `wingetcreate` forks winget-pkgs, creates a branch `<PackageId>-<version>-<uuid>`, copies the
manifests into place, commits, and opens a PR titled `<PackageId> version <version>`. Prefer device-code or
browser auth over `--token`; `wingetcreate` itself warns the token may be logged. Scope `public_repo` only.
If a PAT ever leaks into a transcript, revoke it immediately.

**When the fork cannot be synced, open the PR without syncing it.** `wingetcreate submit` stops with "The forked
repository could not be synced with the upstream commits" once the fork is thousands of commits behind, and `gh repo
sync` answers that upstream workflow changes need the `workflow` scope a `repo`-scoped token lacks. That is not a dead
end and not an owner step: a PR is diffed from the merge-base, so a branch made from the fork's own master holds only the
new files. With `gh api` on the fork: read the **fork's** `master` sha (a ref at an upstream sha answers 404), create one
blob per manifest (base64 of CRLF bytes without BOM - every manifest upstream is CRLF), one tree with `base_tree`, one
commit with the fork master as parent, then `POST git/refs` for the branch and check its exit code. The fork's
compare of `master` with the branch must list exactly the package's files; then `gh pr create --repo microsoft/winget-pkgs --head <owner>:<branch>`.
One commit, never one contents-PUT per file. Measured in four products, 2026-09-20 to 2026-11-19.

**Before any submit, check for open PRs of the same `PackageIdentifier`** (`gh pr list --repo microsoft/winget-pkgs
--state open --search "<PackageIdentifier> in:title" --json number,title,url,labels,author --limit 20`), matching the
exact package identifier (not a prefix-sharing sibling) and checking `author.login` and the version in each title:

- **Same version already open:** do not submit a second PR, and never close it just to resubmit the same version -
  that loses its place in the moderation queue. Patch the existing PR branch instead.
- **Older version still open (superseded):** close any older open PR authored by you that is superseded by an already
  merged version (before submitting) or by the new release PR (right after opening `#<new-pr>` and before finalizing
  its PR body, so the older PR is never lost if submit fails and the checklist box for no other open PRs holds):
  `gh pr close <old-pr> --repo microsoft/winget-pkgs --comment "Superseded by #<new-pr> (<new-version>)."`. Re-run
  `gh pr list` to confirm only the new PR remains open. Measured in `streams_player` (`microsoft/winget-pkgs#491063`,
  26.1127.1125 remained open after 26.1213.0121 merged as `#504955`, drew `No-Recent-Activity`, and stayed `rejected`
  in `release-ledger probe` until closed on 2026-12-16).
- **Newer version or another author's PR:** stop and inspect; never close someone else's PR, and never remove an old
  merged version from `winget-pkgs`.

**PR body is mandatory, not polish.** `wingetcreate` submits Microsoft's template untouched - empty
description, every box unticked - which reads as "nothing was verified" and stalls review. **Fetch the live template
at submit time** (`gh api repos/microsoft/winget-pkgs/contents/.github/PULL_REQUEST_TEMPLATE.md --jq .content`,
base64) and keep its sections and exact wording; Microsoft edits it, and a checklist written from memory has been wrong
every time (count, wording, the "only one manifest" item). The prose half copies the shape of the **last merged PR of
the same package** (`gh pr view <n> --json body`): old -> new version, the fields that changed (diff the merged upstream
manifests first - locale files drift), "What's new", a labelled Links block. Generate the boxes from the checks you
actually ran, tick only those, mark "Linked to an issue" as not applicable, apply with `gh pr edit <n> --repo
microsoft/winget-pkgs --body-file <file>`, then **re-read it to confirm** - the PR is unfinished until `gh pr view`
shows the filled text. Never tick "tested with winget install locally" if you did not.

**Automated checks** (~10-30 min): ManifestValidation, InstallerValidation (downloads, verifies SHA256,
SmartScreen, sandbox install), URLValidation, DefenderScan. Then `Validation-Completed` and a human moderator
queue - hours to days, with extra scrutiny for first-time publishers.

When a `BlockExternal` ticket waits on a `winget-pkgs` PR, never check only whether the PR is still open or merged:
read its state and labels with `gh pr view <n> -R microsoft/winget-pkgs --json state,labels`, or run
`spec_catalog/check-external-blocks.ps1 [-AllRepos] [-DryRun]` (or `spec_catalog/block-links.ps1 -Sweep -AllRepos
-CheckExternal`). Open PRs with `Needs-Author-Feedback` or `Validation-*-Failed` / `Validation-*-Error` (as well as
closed unmerged PRs) are waiting on the author, not the moderator - the tool records the failure in the spec and moves
the ticket back to `Partial`.

**Recovery**: patch the existing PR branch; never re-run `wingetcreate submit`, which opens a second PR.
Cloning a fork of winget-pkgs is multi-GB, so use a partial clone with sparse-checkout:

```bash
git clone -q --depth 1 --filter=blob:none --sparse --branch <pr-branch> https://github.com/<you>/winget-pkgs.git
cd winget-pkgs && git sparse-checkout set manifests/s/SerZhyAle/<Pkg>
```

(No `git checkout` is needed here: `--branch <pr-branch>` already checks the PR branch out.)

A push to the PR branch is the reliable re-validation trigger; `@wingetbot run` may fail with "Commenter does
not have sufficient privileges". For a transient validation failure (such as `URL-Validation-Error` on a temporary
`ServiceUnavailable`), push an empty commit (`git commit --allow-empty -m "Re-trigger validation" && git push`) to
re-run the pipeline.

**Re-read the PR labels after any re-run passes** (`gh pr view <n> -R microsoft/winget-pkgs --json state,labels`).
Even after an empty-commit re-run clears `URL-Validation-Error` and adds `Azure-Pipeline-Passed` and
`Validation-Completed`, the bot leaves `Needs-Author-Feedback` on the PR, so no moderator picks it up (and
`release-ledger probe` keeps recording it as `rejected`). Whenever `Needs-Author-Feedback` remains on a passing PR,
**answer on the PR** (`gh pr comment <n> -R microsoft/winget-pkgs --body "Validation re-run passed
(Azure-Pipeline-Passed, Validation-Completed) after transient URL-Validation-Error; ready for review."`), then
re-read `gh pr view <n> -R microsoft/winget-pkgs --json state,labels` to confirm `Needs-Author-Feedback` cleared.
Measured in `streams_player` (`microsoft/winget-pkgs#491063`, 2026-11-27 to 2026-12-16: `Needs-Author-Feedback` stayed
after the re-run passed until the PR went stale with `No-Recent-Activity`).

**Do not thrash.** After submitting, wait for a result before changing anything - every push or
`@wingetbot run` cancels the in-flight run and re-queues from scratch. A PR sitting in `REVIEW_REQUIRED` is
waiting for a human, not erroring. Pick one shape and stop changing it.

**Read the real error** from the build's `InstallationVerificationLogs` artifact, which is anonymously
downloadable - not from the generic bot comments:

```powershell
$org="shine-oss"; $proj="8b78618a-7973-49d8-9174-4360829d979b"; $build=<id>
$arts = Invoke-RestMethod "https://dev.azure.com/$org/$proj/_apis/build/builds/$build/artifacts?api-version=7.0"
$u = ($arts.value | ? name -eq 'InstallationVerificationLogs').resource.downloadUrl
```

Read `*Log_InstallationClient*.txt` for the exit code and `*WinGet-*.log` for the terminating HRESULT. The
`<id>` is in the `WinGetSvc-Validation-...-<id>` link the bot posts.

## A portable package runs through a symlink

winget installs a portable package's exes as symlinks under `%LOCALAPPDATA%\Microsoft\WinGet\Links`, so the
path the process sees as its own is the link, not the install directory. A program that looks for bundled data
beside its exe (`os.Executable()` in Go, the module path elsewhere) must **resolve the symlink first**, or it
looks in `Links\`, misses what the listing promises, and may create its working folder in the shared Links
directory. Test it with a winget-style alias to the exe, not only the exe in place.

## Icons - a verified-publisher field, not a submission field

An `Icons` block in the default-locale manifest is a **verified-publisher field**: the community repository does
not accept it from anyone else - Microsoft injects icons server-side (microsoft/winget-pkgs#177487) - and
`winget validate` answers `Manifest Warning: Field usage requires verified publishers. [Icons]` for a
community-repository publisher that is not verified. Measured in fms-lite release 50 (2026-12-04,
microsoft/winget-pkgs#497032 and #497033): the upload copies left the block out and validated with no warning,
the committed repo manifests kept it. So **strip the `Icons` block from the submission copies unless the
publisher is verified**, and expect the committed repo manifests to keep it - the repo manifest is not the
submission, and the warning is about the copy `winget validate` sees.

## Locales

The default-locale manifest is mandatory. Additional `<Id>.locale.<code>.yaml` files are optional, and each is
prose a human must re-check every release because `ReleaseNotes` is per locale.

Locale coverage is **per surface**, not one uniform set - a locale present on the site is not a gap in winget.
Read the existing locale file set as the contract and **never add or drop one on your own initiative**.

## Discoverability

`Tags` + `Moniker` + `ShortDescription` are the winget discoverability surface; fill every slot with a
distinct user phrase. Note that a Store forbidden-terms list is **Store-scoped** - winget has no
infringing-content review - so do not propagate the ban to winget silently, and do not silently allow a banned
term back into the Store. Surface the discrepancy for an owner decision.
