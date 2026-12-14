# Temp lifecycle (`tools/harness/temp/`)

Portable retention cleaner for `paths.tempDir` (`REPO-LAYOUT` 0.13 rule 11, `HARNESS-PROFILE` 0.28 rule 21).

- `clean-temp.ps1` - moves closed-ticket scratch (`Verified`, `Archived`, or absent from the ledger) and stale items older than `temp.archiveAfterDays` (default 7) from the root and `investigations/`, `build/`, `scratch/` into `archive/<stamp>/`, compresses `archive/` folders older than `temp.compressAfterDays` (default 30) into verified `.zip` archives, and deletes `.zip` archives older than `temp.deleteAfterDays` (default 90). Protected harness runtime dirs/files and `temp.protected*` profile entries stay untouched.

Run via `tools/harness.ps1 temp/clean-temp [-DryRun] [-Json]`. Fast fixture suite: `pwsh -NoProfile -File tools/tests/temp-clean.tests.ps1`.
