# WINDOWS-FILE-ENGINE - pointer

| Field | Value |
| --- | --- |
| Contract | `WINDOWS-FILE-ENGINE` |
| Version | 0.1, draft |
| Home | the shared contracts catalog, domain `windows-file-engine/` (the path is in [CLAUDE.md](../../CLAUDE.md)) |
| Role | **consumer**: PQShell (`PQShell.exe` legacy VB.NET `net8.0-windows` and `PQShellModern.exe` C# WPF `net10.0-windows`) via vendored `Sza.FileEngineKit` `0.1.0`. The owner is `shared` |

## What binds here

- **Section 1.1 & rule 1 (delegate engine work):** PQShell delegates bulk and user-visible file, folder, copy, delete, mkdir, and text engine operations to `filedo.exe` through vendored `Sza.FileEngineKit` `0.1.0` (`tools/harness/portfolio/gui/packages/fileenginekit/` with `.sha256` sidecar and MSBuild `VerifyFileEngineKitPackageHash` targets in `tools/harness/portfolio/gui/src/PQShell.vbproj` and `tools/harness/portfolio/gui/modern/PQShell.Modern.csproj`). Legacy `src/FileDoCli.vb` is retired in favor of `tools/harness/portfolio/gui/src/FileEngineAdapter.vb` (`FileDoCli`) and `tools/harness/portfolio/gui/modern/Engine/PqFileEngineBridge.cs`.
- **Section 1.2 & rule 2 (keep bookkeeping and domain work in-process):** Startup-critical atomic settings, state, lease, and persistence writes, single-file `FileInfo`/`DirectoryInfo` metadata stats, in-memory SHA-256/ECDSA/TLS/GZip/Deflate transforms, `FileSystemWatcher`, single-PID `Process.GetProcessById` liveness probes (`filedo query processes` is a known slow spot tracked in `filedo:FILEDO-1115`, eligible for Tier B once `filedo:FILEDO-1568` lands), and HKCU UI/privacy registry reads stay in-process.
- **Rules 3-4 (manifest probing and hybrid resolution):** Capabilities are discovered strictly from `filedo commands --json` (`families[].operations[]` and `options[]`, never `commands[]` alone) and cached per `(Exe, LastWriteTimeUtc, cliVersion)`. Resolution follows the contract priority order, honoring `PQSHELL_FILEDO_DISABLE` and `PQSHELL_FILEDO_EXE` (preserving legacy `FILEDO_CLI_DISABLE` and `FILEDO_CLI_EXE` aliases), shared installed copy (`SIBLING-INVOCATION` 0.6), carried copy, and in-process fallback.
- **Rules 5-6 (state isolation and carried-copy footprint):** Non-`vd` calls isolate `FILEDO_STATE_DIR` to `%LOCALAPPDATA%\PQShell\filedo-state` and pass `nohist` whenever advertised. PQShell ships no private carried `filedo.exe` (`INSTALL-TRUST` remains N/A for `canon`).
- **Rules 8-10 (Tier A baseline, Tier B upgrade, and `filedoserv`):** Tier A one-shot CLI execution runs inside a Windows Job Object (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`). Both adapters set `PreferTierB = true` for automatic upgrade to the resident stdio NDJSON session once `filedo:FILEDO-1568` ships. Zero direct `filedoserv` SCM or `servwire` probing remains (all `advapi32.dll` service-control calls retired).
- **Rules 11, 13-18 (shared kit, errors, safety, and fallback parity):** Shared `Sza.FileEngineKit` (`net48;net8.0-windows;net10.0-windows`, MIT, zero WinForms/WPF references) provides Job Object lifecycle, plain-language outcome mapping (`FormatOutcomeMessage`, zero raw FileDO English prose), strict non-fallback for structured operational outcomes (`target-missing`, `file-in-use`, `volume-full`, `access-denied`, `protected-target`, `exists`, `cancelled`, `20-24`), safe diagnostic tokens (`FormatSafeDiagnosticLog`), and full `PQSHELL_FILEDO_DISABLE=1` native fallback parity.

## Evidence

- **Proven offline (Rung 1 + E14):** `Sza.FileEngineKit` `0.1.0` vendored and SHA-256 verified (`CANONR-1127`); legacy `FileEngineAdapter.vb` and 7 migrated folder-listing/scan files (`CANONR-1127`); modern `PqFileEngineBridge.cs` and 26 migrated files (`CANONR-1128`); `E1` manifest parsing/option filtering, `E2` disable-switch and version compare, `E3` fallback boundary matrix, `E4` state isolation, and `E14` disable-switch parity (`CANONR-1129`). Live `filedo commands --json` (`cliVersion 1.2`) and `filedo list --type dir`/`--type file --json nohist` JSON shapes confirmed; no new missing or slow FileDO operation discovered beyond tracked `filedo:FILEDO-1115` and `filedo:FILEDO-1568`.
- **Blocked pending `fms-lite:FMSWIN-1298`:** `E1` manifest cache `Put`/`TryGet` and live `FileEngineDiscovery.Resolve` throw `System.OverflowException` in `Sza.FileEngineKit` `0.1.0` (`FileEngineManifestCacheKey.GetHashCode()`, same checked pattern in `FileEngineVersion.GetHashCode()`). The `canon (PQShell)` Section 2 adoption row lands in `CANONR-1129` once the fixed package is vendored and E1 cache/live-override assertions pass.
- **Open for release / upstream:** Full legacy VB.NET (`tools/harness/portfolio/gui/build.ps1 build`) and modern WPF (`tools/harness/portfolio/gui/modern/build.ps1 build`) Release builds, plus live Tier A/Tier B integration (`E7`-`E13` awaiting `filedo:FILEDO-1568`).

## Pointers and references

Cite this contract everywhere by id and section (`WINDOWS-FILE-ENGINE` v0.1, `canon:CANONR-1122`), never by catalog filesystem path.
