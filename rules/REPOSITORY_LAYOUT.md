# Repository Layout - the universal core

The portable structure every project shares, independent of platform. It serves four goals: (1) one
obvious home for every kind of file, (2) a publication process that is identical *in shape* across
projects, (3) nothing secret or heavy ever committed by accident, (4) **git carries the project as a
*user* or a *forker* meets it** - the working developer's own material (the ticket workspace, the
engineering notes) stays local and ignored.

**The canonical structure converges across every portfolio repository (`REPO-LAYOUT` 0.13).** All repositories
share one top-level skeleton: `docs/` (outer user/contributor documentation), `site/` (product site via GitHub Pages
workflow), `publishing/` (channel manifests tracked; store listings/screenshots local), `scripts/` (automation;
`canon-home` exempt for `tools/`), `assets/` (shared images), `dev/` (local engineering notes and portfolio glue:
`dev/contracts/`, `dev/releases/`, `dev/DOCUMENT_REGISTRY.jsonl`, `dev/CHANGELOG.md`), `PLAN/` and `PLAN/DONE/`
(tickets and frozen archive), `temp/` (structured scratch), and `dist/` (local collected build results). Rare
structural deviations use dated exemptions without deadlines in `.sza-canon.json` and the catalog registry
(`REPO-LAYOUT` 0.13 rule 12). Anything platform-specific (source root, channel manifests, version remap) lives in
[PLATFORM_OVERLAYS.md](PLATFORM_OVERLAYS.md); this file is only what holds for **all** project types.

## The role map

One row per kind of file. The **In git** column is the part to get right, and it is an audience split:
the rows marked **yes** are the project as a user or a forker receives it - the product, its source,
its published explanation - while the rows marked **no** are the working developer's own support and
are gitignored *by name*. A fresh clone - a user's download, a fork's starting point - must build and
understand the project without them.

| Role | Canonical path (0.13) | In git | What goes there |
| --- | --- | --- | --- |
| Product intro, licence | `README.md` (+ `README_<lang>.md`), `LICENSE` | yes | root, user-facing |
| Agent rules | `CLAUDE.md`, `AGENTS.md`, `GEMINI.md` | **no** | root on disk, gitignored in public repos (`REPO-LAYOUT` 0.13 rule 8); `check-compliance.ps1` reads them from disk ([AI_USAGE.md](AI_USAGE.md)). `canon-home` exempt; a product's own deliverable tree (`kit/`) stays tracked |
| Agent config & memory | `.claude/`, `.agents/`, `.codex/`, `.gemini/`, `memory/` | **no** | local agent skills, rules, settings and memory (`REPO-LAYOUT` 0.13 rule 8); `canon-home` and `internal` exempt |
| IDE local config | `.vscode/` | **no** | local editor settings and launch profiles (`REPO-LAYOUT` 0.13 rule 8) |
| Portfolio & harness glue | `.sza-canon.json`, `.sza-profile.json`, `dev/contracts/` (legacy `docs/contracts/`), `dev/DOCUMENT_REGISTRY.jsonl` (legacy `docs/`), `dev/releases/` (legacy `docs/releases/`), `r0..rw.*`, `scripts/harness.ps1` (legacy `tools/harness.ps1`) | **no** | local portfolio metadata, contract pointers, doc/release registries and queue launchers (`REPO-LAYOUT` 0.13 rules 8-9, `RELEASE-LEDGER` 0.5); read from disk by canon tools; `canon-home` and `internal` exempt |
| Launcher | `a.ps1` | yes | the one command a contributor runs - build, check, test, release; the toolchain's own wrapper (`gradlew`) sits beside it |
| Source and tests | the platform's source root(s) | yes | named by the [overlay](PLATFORM_OVERLAYS.md): `app_v2/`/`phone/` and `wear/` on Android, `src/` and `tests/` on desktop |
| Automation | `scripts/` | yes | everything that *drives* a build, check or release and is not tied to one channel; `tools/` merges into `scripts/` (`canon-home` exempt for `tools/`) |
| Engineering docs | `dev/` | **no** | developer-support documentation and local glue: `dev/CHANGELOG.md`, `dev/contracts/`, `dev/releases/`, `dev/DOCUMENT_REGISTRY.jsonl`, dated research notes `<YY-MM-DD_HHm>_<slug>.md`, refuted approaches; `dev/archive/` is read-only |
| Maintained docs | `docs/` | yes | what a *user* or a *forker* reads - guides, public architecture/build docs, `docs/README.md`, `docs/CLI.md`, `docs/PARITY.md`, `docs/DOCS_MAP.md`, `docs/cli-commands*.json`, legal (`docs/privacy.html`); no gitignored glue mixed inside `docs/` |
| Site | `site/` | yes | product website published through GitHub Pages workflow ([SITE_CONFIGURATION.md](SITE_CONFIGURATION.md)); pure-site `hub` exempt at root |
| Shared assets | `assets/` | yes | icons and images the product and its site ship |
| Channel manifests | `publishing/winget/`, `publishing/msix/`, `publishing/installer/` | yes | buildable channel manifests and installer scripts grouped under `publishing/` |
| Store listings & shots | `publishing/store/`, `publishing/play/listing/`, `store_assets/`, `extension/store/` | **no** | store marketing copy, listing CSVs, and store screenshots (`REPO-LAYOUT` 0.13 rule 8) |
| Specs, tickets, roadmap, release queue | `PLAN/`, `PLAN/DONE/` | **no** | `PLAN/<id>_<slug>.md` per ticket, `PLAN/<id>_<slug>/` for research/evidence, catalog journals, release queue, and frozen `PLAN/DONE/` archive |
| Scratch | `temp/` | **no** | structured buckets (`temp/<TICKET-ID>/`, `temp/investigations/<YY-MM-DD>_<slug>/`, `temp/build/`, `temp/scratch/`, `temp/archive/`) plus harness runtime dirs/locks; cleaned via `clean-temp.ps1` |
| Captured logs | `dev/logs/` or `temp/` | **no** | runtime and device captures, crash dumps, evidence that belongs to no ticket (not stray root `logs/`) |
| Built packages | `dist/` (collected); `build/`, `bin/`, `obj/`, `.gradle/` (toolchain) | **no** | collected deliverables (`.apk`, `.aab`, `.msix`, `.exe`, `.zip`, `.sha256`) live in `dist/`; toolchain intermediates stay in their toolchain directories |
| Secrets | `$HOME/.sza/secrets/<project>/` | **no** | machine-level secrets vault (`SZA_SECRETS_ROOT`), outside every repo tree; tracked `*.template` stays in repo |
| Bulky test data | `test_media/` | **no** | media and fixtures too large for the repo |

**Public-vs-local boundary enforcement (`REPO-LAYOUT` 0.13 rules 8-12).** In public repositories (`role` other than
`canon-home` and `internal`), `check-compliance.ps1` `SZA-LAY07` flags any Git-tracked file matching the **no**
rows above (including `.vscode/`, collected build-result dirs, stray scratch/verdict dirs, and store marketing
listings/screenshots), while reading local agent rules, `.claude/rules/`, memory indexes, and `dev/contracts/` or
`docs/contracts/` directly from disk. `SZA-LAY08` warns on legacy non-canonical folders (`DEV/`, `tools/`, `.secrets/`,
`DOWNLOADS/`, `artifacts/`, `PLAN/archive/`, top-level channel dirs, or local glue left under `docs/`). Existing
public repos untrack violating files with `git rm --cached` plus `.gitignore` without rewriting history; private or
internal repos are exempt until published. Verify ignore coverage with `git check-ignore -v <path>` and `git ls-files`.

**The specification workspace is local in every project.** Ignore the whole configured `paths.specsDir`,
its archive (`paths.specArchiveDir`, even when it is elsewhere), and any separate ticket journals, including
their contents and subfolders. This applies to existing workspaces as well as new ones; a local directory
named `PLAN/`, `tasks/`, `DEV/plan/` or `docs/specifications/` has the same role. Remove already tracked
workspace files from the Git index with `git rm --cached`, keeping their working copies; an ignore pattern
alone does not untrack them. Check both `git check-ignore --no-index` and `git ls-files` for the configured
paths. The existing Git history is not rewritten by this change. Keep any desired backup outside Git.

**Finished specifications move with their status.** The status tool moves a finished ticket's spec file and
its folder into `PLAN/DONE/` (legacy `PLAN/archive/`) and back on reopening; configure that archive
as a directory distinct from the active one. The mechanics and the reconcile command are in
[SCHEMA.md](../tools/harness/spec_catalog/SCHEMA.md), "Where the spec file lives" (`TASK-FLOW` rules 17 and 70).

**Root stays minimal.** Only what a *user* or a *first-time contributor* expects at eye level is tracked at
root: the README(s), LICENSE, the launcher and the toolchain's own build files, and public dot-files (`.gitignore`,
`.gitattributes`). Local agent rules (`CLAUDE.md`, `AGENTS.md`, `GEMINI.md`), `.sza-*` metadata, and `r*.ps1`
launchers live at root on disk and stay gitignored in public repositories (`REPO-LAYOUT` 0.13 rule 8). Product web
pages live under `site/`, outer docs under `docs/`, local glue and internal notes under `dev/`, automation under
`scripts/`, channels under `publishing/`, and collected build outputs under `dist/` - **nothing generated lands at
root**.

## Documents - where a type goes and what it is called

**A document's folder follows its role; its name carries its type.** One filename *prefix* per type
(uppercase `SNAKE_CASE`, type first): `SPECIFICATION_`, `ROADMAP_`, `PROGRESS_`, `RESEARCH_`, `PLAN_`. A new
document takes the prefix of its type and lands in the folder its role names: a spec or a roadmap in
`PLAN/`, a research note beside the ticket it served (or, when it serves none, in `dev/`), a guide in
`docs/`. The prefix is what makes `grep`/glob and the index reliable; the folder can change without
renaming the file. Contract pointers are the one exception: in public repositories under `REPO-LAYOUT` 0.13,
pointers live in `dev/contracts/` (legacy `docs/contracts/`, tracked in `canon-home`) and are named after the
contract id (`STREAM-BANK.md`), because the id is what a reader looks it up by. The older `CONTRACT_<ID>.md` spelling
is still read.

> **Archive is frozen.** Files under `PLAN/DONE/`, `PLAN/archive/`, `dev/archive/`, or a `done/` tree may predate this
> convention (mixed-case, suffix-instead-of-prefix, cross-linked by exact filename). They are historical
> records - leave them. Apply the convention to *new* docs only.

> **A declared spec-id scheme stands.** A project that names its own ticket scheme in its agent-rules file
> (`Sxxxx_<slug>`, `SP-XXXX`, `DEV/plan/NN_<date>_<slug>`) keeps it wherever those files live, and the
> type-prefix rule above is not applied to them.

> **Converging legacy spec trees.** New and migrated repositories place specs in `PLAN/` and closed specs in
> `PLAN/DONE/`, while `dev/` holds internal docs, `dev/CHANGELOG.md`, `dev/contracts/`, `dev/releases/`, and
> `dev/DOCUMENT_REGISTRY.jsonl` (legacy `tasks/`, `docs/specifications/`, `DEV/plan/`, `docs/releases/` migrate
> unless granted a rare exemption). On ledger shape `2`, `dev/CHANGELOG.md` stays gitignored in `dev/`, so curated
> public notes are the only changelog a clone receives.

> **`docs/guides/` is the mirror home, and nothing else.** Only a repository on the *mirror* consumption
> model ([README.md](README.md)) has it: the canon's copies, each stamped with the sync marker.

## `scripts/` - automation, not artifacts

Scripts that *drive* a build or release but are not tied to one distribution channel: the release
orchestrator, local CI mirrors, payload stagers, clean/test runners, the quality gates, download caches
(gitignored). A script references its siblings by the script-dir variable (`$PSScriptRoot`,
depth-independent) and repo-root files by a computed repo-root path - so scripts survive a folder reorg
without edits. Channel-specific scripts live *inside* `publishing/<channel>/` instead (see the overlay).

Under `REPO-LAYOUT` 0.13 rule 9, `scripts/` is the single automation directory (`tools/` merges into `scripts/`).
This repository (`role: canon-home`) keeps `tools/` because that is the plugin's own shipped payload layout.

## Temp workspace and retention (`REPO-LAYOUT` 0.13 rule 11)

`temp/` stays local and gitignored with structured sub-buckets:
- Harness/profile runtime dirs and lock/queue files (derived from `.sza-profile.json` and `locks.domains`).
- `temp/<TICKET-ID>/` for ticket-bound scratch and backups before large edits.
- `temp/investigations/<YY-MM-DD>_<slug>/` for dated diagnostic dumps and ad-hoc investigations.
- `temp/build/` for local build scratch outside toolchain caches (`build/`, `bin/`, `obj/`, `.gradle/`).
- `temp/scratch/` for unattached scratch; `temp/archive/` for staged retention.

Run `tools/harness/temp/clean-temp.ps1` (7/30/90 lifecycle): stale items (>7 days, plus `temp/<TICKET-ID>/` for
`Verified`, `Archived`, or catalog-absent tickets) move to `temp/archive/<stamp>/`, archive folders >30 days
compress to verified `.zip` archives, and `.zip` archives >90 days are deleted.

## Secrets - machine-level vault (never in the repo)

No secret is ever committed, and new work keeps no repo-local `.secrets/` directory. Credentials live outside every
working tree at `$HOME/.sza/secrets/<project>/` (overridable via `SZA_SECRETS_ROOT`) with one encrypted backup of
`$HOME/.sza/secrets/`. Existing `.secrets/` directories migrate out.

| Secret | Where it lives | Why not in-repo |
| --- | --- | --- |
| Git host token (GitHub release/API) | the machine's `gh auth` cache / CI's injected token | ambient to the runner; scripts read it at call time |
| Code-signing cert / upload keystore | `$HOME/.sza/secrets/<project>/` (or store re-signs) | per-publisher credential, never inside repo trees |
| Store API credentials (Play service-account key) | `$HOME/.sza/secrets/<project>/` | per-publisher credential, never inside repo trees |
| Store/publisher identity (CN, package name) | script *defaults* + the store console | not a secret, passed as a parameter, never a credential |
| App-level API keys (if any) | the user's machine via the OS secret store, at runtime | belongs to the end user, not the build |

Tracked placeholder templates (`*.template`, e.g. `test_credentials.json.template`) stay in the repo beside build
config so a new machine knows what keys to populate in `$HOME/.sza/secrets/<project>/`.

If a project genuinely needs a build secret, it goes in the CI secrets store and is referenced by
name in the workflow - never written to a tracked file. `.gitignore` should pre-empt the common leaks
(`*.pfx`, `*.snk`, `*.jks`, `*.keystore`, `.env`, `*token*`, `*secret*`).

**A name-based glob also swallows legitimate files, silently** - neither `git add -A` nor a clean-tree check
says a word. After adding one, check the candidates with `git check-ignore -v <path>`, and make the
pre-flight list the files that are on disk, ignored and of a build-input kind. A build that passes only
because an ignored file exists locally proves nothing about the tagged checkout.

**`*token*` and `*secret*` do this to product source** - a design-token file, a secret store of the product itself
(`RoomSecretStore.kt`, `UiSizeTokens.kt`), seen in three repositories before the check below existed. The globs stay in
the list, because the leak they pre-empt is the expensive one; a product that owns a source file with either word in
its name adds a **narrow negation for that one file with a why-comment** (`!app/src/RoomSecretStore.kt`) under the
glob, never a wider glob or a dropped one. `check-compliance.ps1` names the file: `SZA-SEC05` (advisory) lists every
ignored file of a code kind that one of the two words hides, offline; a secret store kept ignored on purpose is a dated
`SZA-SEC05` exemption naming its path. The same listing is the fresh-clone check of the first public push:
`git ls-files --others --ignored --exclude-standard --directory`, read for source and test fixtures before the push
([google-play.md](../skills/store-publish/references/google-play.md) section 1).

## Built binaries & artifacts - retention policy (universal)

Binaries are **build output, not source** - the repo never stores a compiled release.

- **Local build output and collected results.** Toolchain intermediates (`bin/`, `obj/`, `build/`, `.gradle/`) stay
  gitignored in their toolchain folders; collected build deliverables (`.apk`, `.aab`, `.msix`, `.exe`, `.zip`,
  `.sha256`) go to a single gitignored `dist/` folder (replacing legacy `DOWNLOADS/`, `artifacts/`,
  `exe_to_download/`, `stage/`). **Caveat:** a case-folded build-output glob (`[Rr]elease/`) also matches a *source*
  dir literally named `release/` (e.g. a `/release` skill folder) and silently untracks it - negate it explicitly
  (`!.../release/` + `/**`) with a why-comment. Reference: `CyrFlip`.
- **The authoritative published binary is the release-host asset** (the GitHub Release asset, or the
  store's own hosted build), named from the version. The release *is* the artifact archive - versioned,
  immutable, downloadable. Don't duplicate it into the repo.
- **One vendored-binary exception**, if unavoidable (a prebuilt sidecar from another repo): keep it
  under a clearly gitignored `payload/` with a narrow allow-list for just the needed file, and document
  that a fresh clone lacks it until fetched. **Two variants, both valid - pick per project:** *gitignored*
  (no binary in history; a fresh clone lacks the feature until the sidecar is fetched) or *committed* (a
  narrow `.gitignore` negation - `!payload/<dir>/<file>` - tracks just that file so a fresh clone works out
  of the box, at the cost of a binary in history). Whichever you choose, `.gitignore` and the rules file
  must agree; a rules file that says "gitignored, clone lacks it" while the negation actually commits it is
  a drift to fix. (A repo may likewise deliberately track its *own* build output as a dev-distribution
  convenience under the same narrow-negation-with-a-why-comment rule; the authoritative release is still
  the release-host asset, never the committed copy.)
- **A bundled third-party binary is tracked, pinned and verified.** Track it (every ignore-rule negation
  carries a why-comment - a bare `*.exe` rule with a re-include for its DLLs once shipped packages without
  the executable), pin it in a hash table, and have the release workflow verify every row of that table
  before it builds.
- **Version is a frozen-shape decision per platform** - see the overlay. The universal rule: the
  version is *derived mechanically*, not hand-bumped, and one authoritative form is stamped into the
  build and remapped where a channel demands a different shape. Keep the in-file stamp consistent with
  the release identifier.

## Applying this to a new project - checklist

1. Create the universal skeleton: tracked root files (`README.md`, `LICENSE`), `scripts/`, `docs/`, `site/`,
   `publishing/` (buildable channel manifests tracked), `assets/`, source root and tests, and a `.gitignore` naming
   every **no** row of the role map (agent rules, `.vscode/`, agent config/memory, portfolio/harness glue in `dev/`,
   `PLAN/`, `temp/`, `dist/`, `publishing/store/`, `publishing/play/listing/`, `test_media/`).
2. Add the channel folders and source root from your [platform overlay](PLATFORM_OVERLAYS.md).
3. Adopt the version + ledger flow (see DOCUMENTATION_CONCEPT §2).
4. Reserve the platform's **frozen anchors** (overlay) - unique per product.
5. Create local support files (`CLAUDE.md`, `.sza-canon.json`, `dev/contracts/`, `PLAN/`, `dev/`, `temp/`, `dist/`)
   locally, place secrets in `$HOME/.sza/secrets/<project>/`, and prove with `git check-ignore -v` and
   `check-compliance.ps1 -Only SZA-LAY07,SZA-LAY08` that no local path is tracked and no legacy folder remains.
6. Set GitHub Pages to deploy `site/` via the Pages workflow (`templates/github-pages.yml`) and add the mandatory
   pages (DOCUMENTATION_CONCEPT §4).
