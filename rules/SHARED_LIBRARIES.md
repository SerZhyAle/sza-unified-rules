# Shared libraries - one home, one version, proven compatibility

Rules for every library that more than one program takes: Windows NuGet kits and Android Maven artifacts.
The manifest shape is `LIBRARY-PACKAGE`; Android module rules are `ANDROID-CORE-ENGINE`. Cite both by id and
section, never restate them ([CONTRACTS.md](CONTRACTS.md)). "Gate" means a script the library's repository runs
before it packs a release.

## 1. Where the source lives, and when it moves

- A new library starts in its own folder inside the product that holds the seed, with its own version, tests and
  changelog and no reference to host code.
- A Windows library moves to the family repository when a second program has contributed a change to it and the
  folder builds and tests on its own. Creating that repository is a separate owner go; until then no Windows
  library moves.
- Android libraries start in `sza-android-core` (`ANDROID-CORE-ENGINE` rule 18). Android build tooling and
  libraries share that one repository, as separately published modules.
- Go code is not moved: it keeps its own copy and runs the same vectors.

## 2. Who changes it and who accepts

- A project never edits a library from its own checkout. It files a ticket, with the need and a failing case, in
  the queue of the repository that holds the library. That repository's pass makes the change and its gate
  accepts it.
- The portfolio owner accepts anything that changes the public API incompatibly, adds a dependency or changes
  platform reach.

## 3. Contracts and vectors

- Each package carries `sza-library.json` (`LIBRARY-PACKAGE` section 2): library id, version, source commit and
  the list of contract ids with versions.
- The library's tests run the vectors from the catalog copy (`SZA_CONTRACTS_ROOT`). The gate fails on a failed
  vector or on a listed contract version whose vectors were not run.
- A library with no contract declares an empty list and carries its own vectors.

## 4. Versions

- A library version is date-time `YY.MMDD.HHmm` of the release instant, read numerically by NuGet and Maven.
  It carries no compatibility meaning. An older `0.x` number stays below every date version.
- A published version is immutable: the gate refuses to pack an existing version with a different hash.

## 5. Proof of backward compatibility

The gate runs all three against the previous release; a removal or signature change fails it.

- A public API comparison (.NET package validation with a baseline version; Kotlin `apiCheck`).
- A fixture folder of data and settings written by every earlier release, read by the new one.
- A small sample consumer compiled against the previous release and run with the new binaries.

API checks do not see visual changes: a UI library's screen behaviour is proven by stage captures.

## 6. Deprecation window

- An old entry point stays, marked obsolete with its replacement named, for at least 6 releases of the library
  **and** until the version-lag report shows no program that still calls it in a shipped release.
- Readers of data formats are never removed ([INVARIANTS.md](INVARIANTS.md), rule 10).
- Removing an entry point is a break and the owner's decision.

## 7. How programs learn of an update and move

- A portfolio version-lag report lists each program's pinned version against the newest release. A release note
  states what changed and whether a program needs it.
- A security, data-loss or contract fix gets one `Draft` ticket per affected program. Other updates wait for that
  program's next need or release preparation.
- Each program pins an exact version and its SHA-256, and keeps one package file per library.

## 8. Robots and collisions

- A library has one home repository, and only that repository's queue holds its source tickets, so the ticket
  lease and the one-worker-per-repository rule apply.
- An attended session takes a domain lock named after the library.
- An adoption ticket in another repository touches only that program's pins and call sites.

## 9. A clean PC and a release build

No public feed. A clean clone must restore without another checkout.

- Windows: the program commits the `.nupkg` and its `.sha256` in `packages/<library>/`, with
  `packageSourceMapping` for `Sza.*`.
- Android: a versioned file-based Maven repository with `.sha256`, committed or fetched by a pinned script, and
  pinned in `libs.versions.toml`. Release tasks refuse composite substitution (`ANDROID-CORE-ENGINE` rules
  18-19).

## 10. Withdrawal

Mark the library withdrawn in the ledger with its replacement; publish no new versions; keep every published
package and its source; move each program by its own ticket; delete nothing that an earlier release needs to
rebuild.
