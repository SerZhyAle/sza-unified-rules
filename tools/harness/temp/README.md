# Temp lifecycle (`tools/harness/temp/`)

Portable retention cleaner for `paths.tempDir` (`REPO-LAYOUT` 0.13 rule 11, `HARNESS-PROFILE` 0.28 rule 21).

- `clean-temp.ps1` - moves closed-ticket scratch (`Verified`, `Archived`, or absent from the ledger) and stale items older than `temp.archiveAfterDays` (default 7) from the root and `investigations/`, `build/`, `scratch/` into `archive/<stamp>/`, compresses `archive/` folders older than `temp.compressAfterDays` (default 30) into verified `.zip` archives, and deletes `.zip` archives older than `temp.deleteAfterDays` (default 90). Protected harness runtime dirs/files and `temp.protected*` profile entries stay untouched.

Held back at every stage, and listed under `held` with the reason: a folder with `.git` or a link inside, one a running process names, a ticket with a lease file, a stale folder with newer content, and every ticket folder while the catalog journal is missing or damaged. `-MinIdleHours <n>` also holds a closed ticket's folder written within n hours. Before an archive is deleted, its `mapping.txt` files go to `archive/release-mappings/<stamp>/`, which nothing compresses or deletes; an archive that cannot be read stays and is an error.

The portfolio's snapshot timer runs it over every registered repository ([portfolio README](../portfolio/README.md), `clean-repo-temps.ps1`).

Run via `tools/harness.ps1 temp/clean-temp [-DryRun] [-Json]`. Fast fixture suites: `tools/tests/temp-clean.tests.ps1` and `tools/tests/temp-clean-guards.tests.ps1`.
