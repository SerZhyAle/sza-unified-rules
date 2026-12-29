# DEVICE-LEASE - pointer

| Field | Value |
| --- | --- |
| Contract | `DEVICE-LEASE` |
| Version | 0.1, draft |
| Home | the shared contracts catalog, domain `device-lease/` (the path is in [CLAUDE.md](../../CLAUDE.md)) |
| Role | **producer and consumer (partial 0.1)**: `sza-unified-rules` implements legacy schema-1 lease files, key/holder grammar, `owner-hold`, atomic claims, owner-checked release, legacy sweep, and caller-side policy (node maps, emulator slot caps + memory floor, rest/power-down) in `tools/harness/devices/_device-lease.ps1` and `tools/harness/devices/device-lease.ps1`; `.lease.lock`, `ownerPid`/`ownerPidStartTicks`, and FileDO delegation are planned under `filedo:FILEDO-1912`. The contract owner is `shared` |

## What binds here

`DEVICE-LEASE` 0.1 (rules 1-9, `since: 2026-12-29`) defines the single-host device lease store shared across
tools:

- **Configured storage root (`leasesDir`) and zero hardcoded paths (rule 1):** public consumers read
  `leasesDir` strictly from explicit configuration with zero hardcoded paths, device names, or canon names;
  missing configuration reports `not-configured` and unreadable stores report `unknown`/error.
- **File-per-device naming and grammars (rule 2):** one UTF-8 JSON file per device at
  `<leasesDir>/<key_with_colon_as_underscore>.json`; key grammar `^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$` and
  holder grammar `""` or `^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$`; non-`.json` entries are ignored and occupied
  collision paths are never overwritten.
- **Schema-1 JSON fields (rule 3):** `schema` (`1`), `id`, `sessionId`, `holder`, `project`, `host`, `pid`,
  `reason`, `claimedAt` (written as Unix ms int; readers accept Unix ms/s or RFC3339), `lastSeenAt` (same),
  `transcriptPath`, plus optional additive `ownerPid` and `ownerPidStartTicks`.
- **Ownership and reserved `owner-hold` (rule 4):** ownership is `(sessionId exact, holder case-insensitive)`;
  missing/null `holder` reads as `""`; `sessionId == "owner-hold"` is never swept, evicted, overwritten, or
  released by agents.
- **Concurrency and atomic claims (rule 5):** `<leasesDir>/.lease.lock` (OS exclusive file lock, bounded wait
  `30s`, OS-auto-released on crash) plus per-file `O_CREATE | O_EXCL`; all-or-nothing multi-key claim with
  rollback of newly created keys only; `--any` takes the first free or already-owned key; idempotent
  re-claim (`already-mine`); busy names the holder; no queue.
- **Owner-checked release (rule 6):** foreign live holders, sibling `holder` labels of the same session, and
  `owner-hold` are refused (`release-refused`); `--all` releases caller's `(sessionId, holder)` leases;
  forced `ownerSessionId` skips liveness strictly for finished-session runner cleanup (refusing `owner-hold`);
  absent keys succeed idempotently.
- **Dead-holder and stale sweep rules (rule 7):** never remove `owner-hold`; sweep corrupt/empty `.json` only
  when older than `60s`; for `ownerPid > 0`, probe OS liveness and start-ticks (or `claimedAt + 1m`),
  sweeping confirmed-dead immediately (or after `deadOwnerGraceSeconds`, default `0`) and keeping live leases
  within `leaseCeilingMinutes` (default `120`m) and undetermined probes; for legacy leases without
  `ownerPid`, compute `lastActivity = max(lastSeenAt, claimedAt, stat(transcriptPath).ModTime())` and sweep
  only when confirmed stale (`ownerProcessAlive == "no"` and quiet `> 10`m default, quiet `> 45`m default,
  or age `> 120`m default).
- **Remote `host` call hook (rule 8):** own lease refreshes `lastSeenAt` atomically under `.lease.lock`
  (keeping `claimedAt` frozen); foreign live lease emits structured `deviceLeaseWarning` without refusing
  by default (`foreignHostPolicy: "warn"`).
- **Policy boundary (rule 9):** node maps, robot emulator slot caps + free-memory floors, and device
  rest/power-down stay in caller policy (`device-lease.ps1`), outside FileDO.

## Current status

- `tools/harness/devices/_device-lease.ps1` and `tools/harness/devices/device-lease.ps1` implement schema-1
  lease files, key/holder grammar, `owner-hold`, atomic claims, owner-checked release, legacy stale sweep,
  and caller-side target policies.
- `.lease.lock`, `ownerPid`/`ownerPidStartTicks` liveness probing, RFC3339/Unix-seconds timestamp parsing,
  and FileDO delegation remain open for follow-up under `filedo:FILEDO-1912` (so `REGISTRY.md` records
  `canon (the harness)` as `partial 0.1`).

## Pointers and references

Cite this contract everywhere by id and rule (`DEVICE-LEASE` rules 1-9), never by catalog filesystem path.
