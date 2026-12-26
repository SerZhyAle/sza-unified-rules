# RELEASE-LEDGER - pointer

| Field | Value |
| --- | --- |
| Contract | `RELEASE-LEDGER` |
| Version | 0.6, draft |
| Home | the shared contracts catalog, domain `release-ledger/` (the path is in [CLAUDE.md](../../CLAUDE.md)) |
| Role | **owner, writer and reader**: the canon ships the one writer, the probes, `pq releases` and the PQShell Releases tab; every application repository keeps a ledger |

## What this repo must do to stay conformant

- Under 0.6 (CANONR-1092, rule 13), optional `<paths.releasesDir>/preflight.json` (`schema: "1"`, `verdict`, `version`,
  `at`, optional `commit`, `note`) is written atomically by `tools/harness/releases/release-ledger.ps1 preflight` without
  touching the four ledger files. Readers gating owner release confirmation or store staging in PQShell resolve
  `paths.releasesDir/preflight.json` first and treat missing, `FAIL`, unreadable, invalid JSON, higher-major `schema`,
  unversioned `PASS`, and other-version `PASS` as not passed (invariant 5).
- Under 0.5 (CANONR-0452, aligning with `REPO-LAYOUT` 0.13 and `HARNESS-PROFILE` 0.28), new and migrated public
  repositories place their gitignored release ledger under `dev/releases/` (declared in `paths.releasesDir`), while
  `_profile.ps1` keeps the legacy `docs/releases` runtime fallback for unmigrated repos and `canon-home` keeps
  `docs/releases/` tracked.
- Under 0.3 (aligning rule 1 with `REPO-LAYOUT` 0.12 rule 8), public repositories keep `paths.releasesDir`
  local and gitignored; `canon-home` (this repository) and `internal` repositories may keep their ledgers
  tracked. Readers read directly from disk and still treat an absent folder as "no ledger", never an error.

- `tools/harness/releases/release-ledger.ps1` is the only writer of the three data files (rules 2, 4, 5) and renders
  `RELEASES.md` after every write (rule 10); `build` keeps one row per package, flavor and kind, `history.jsonl` is only
  ever appended to, and a field the writer does not own is kept (rule 11).
- Under 0.4 (CANONR-0392), rule 7 derives a **superseded** list beside the in-flight one: an in-flight version with a
  newer `pending`, `submitted` or `live` event of the same channel key and package is not in flight. The fold writes
  nothing and appends no state; `pq brief` shows one review per channel with `(+N superseded, see pq releases)`,
  `pq releases` prints the list on its own line, and `pq releases -Probe` runs each repository's own probe in turn
  (`-DryRun` writes nothing).
- The fold of rule 7 lives in `tools/harness/releases/_lib.ps1` and is the one used by the writer, `pq releases`
  (`tools/harness/portfolio/lib/releases.ps1`) and, through `pq releases -Json`, PQShell. It leaves out the legacy Play
  rows that rule 12 names, counts them as `legacyApi` and never edits them; the render marks them.
- Every probe in `tools/harness/releases/_probes.ps1` only reads (rule 8): `gh` read verbs, `msstore submission get`
  behind an allow-list, a transient Play edit that is deleted, public endpoints. A missing tool or credential is
  `unverified` on the output and never an event. The Play edit is opened only under the application's Play lock
  (`tools/harness/releases/_play-lock.ps1`, the section "The Play lock" of that folder's README, `GOOGLE-PLAY` rule 19):
  one try, and no edit when a publisher holds it.
- The Play probe writes no event (rule 12): the track configuration and the release lifecycle of its one track are
  printed as readings scoped to that track and its version codes, and a Play version is `live` only by a `confirm`
  with the public store page.
- Nothing the writer records names a secret, an absolute local path or a machine (rule 9): an artifact outside the
  repository is recorded by its file name only.
- A change to the file shapes, the state vocabulary or the fold is a catalog change first, then the code.

## Evidence

`tools/tests/release-ledger.tests.ps1` (fast suite): replays the `0.6` conformance vector corpus in the contracts
catalog (`release-ledger/vectors/`, 6 cases: `01-baseline`, `02-superseded-fold`, `03-legacy-play-fold`,
`04-unknown-fields`, `05-higher-major-schema`, `06-preflight-verdict`) generated deterministically by
`tools/tests/generate-release-ledger-vectors.ps1` (mirrored byte-for-byte at
`tools/tests/data/release-ledger-vectors/`), verifies SHA-256 manifest parity, and tests rules 2-13, `preflight`, `show`,
`RELEASES.md` render, and the portfolio reader with stubbed probes and no network. On 2026-11-17 (S0092) a direct
read-only run of the probes against doc-html-translate's public identities returned the live versions of GitHub,
winget, the Microsoft Store, Chrome and Edge, and one public VS Code extension.
