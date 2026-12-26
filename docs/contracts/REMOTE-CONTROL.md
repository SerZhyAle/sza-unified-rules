# REMOTE-CONTROL - pointer

| Field | Value |
| --- | --- |
| Contract | `REMOTE-CONTROL` |
| Version | 0.30, draft |
| Home | the shared contracts catalog, domain `remote-control/` (the path is in [CLAUDE.md](../../CLAUDE.md)) |
| Role | **target (direct-tls opt-in)**: PQShell (`PQShellModern.exe`). The owner is `shared` |

## What binds here

- Rule 31 binds PQShell's opt-in `direct-tls` target transport: TLS 1.2 or 1.3 only (`SslStream`), strictly off by
  default and after every reset (canon invariant 11), enabled only locally via the External control window or
  `setup listen`, self-signed ECDSA P-256 certificate/SPKI SHA-256 pinning, 120-second single-use 256-bit QR/token
  pairing, immediate stream drop and refusal on device revoke, 6-byte length/compression frame header, `/v1/pair`,
  `/v1/command`, `/v1/stream` (1024-event ring, `sinceSeq` / `resync.required`, `gzip`/`deflate`, redacted per
  `CLI-EVENT-STREAM` rule 13), and `/v1/health` with read-only `driveOfflineQueueStatus`.
- Rules 4 to 7 and 9 to 12 hold unchanged above the carrier (`requestId`, `issuedAt`, `ttlSeconds`, manifest `remote`
  verbs only, per-device/per-verb grants, consent, audit log, serialized execution, on-disk replay ring kept for
  `issuedAt + ttlSeconds + 300` seconds, 64 KiB clear payload bound).
- Three-tier shorthand presets (Read-only, Everyday control, High-risk control) map onto rule 9's six risk classes
  without changing `WINDOW.md` 0.27 section 6 words; `worker kill` requires both the High-risk grant and two distinct
  ordered confirmations before `issuedAt`.
- `WINDOW.md` T1-T5 layout, stable `AutomationId`s, and F1 context help (`dialog.external-control`) govern the desktop
  External control window (`tools/harness/portfolio/gui/modern/Ui/ExternalControlWindow.cs`).
- Secondary manifest `docs/cli-commands.pqshell.json` (`APP-COMMANDS` 0.14 rule 18 and item R.1, `cliVersion` 1.0)
  carries `remote.title` captions up to 40 characters on remote verbs and keeps `setup listen`, `setup grant`,
  `setup revoke`, and `setup status` strictly local-only (no `remote` member).
- Offline task packets (`DEVICE-EXCHANGE` 1.32/1.33 `TICKET` inbox) stay untouched.

## Read on 2026-12-26 (0.29, CANONR-1119)

0.29 (section 2.18, rules 32 to 36, and `WINDOW.md` 0.29 sections 3, 4a and 4b) folds the remote-control half of
`personal` access mode (`circle-v1`, beside `DEVICE-EXCHANGE` 1.43 section 67): `personal` and `strict` target modes
(rules 8 to 10 bind `strict` unchanged; verified circle membership grants `always` across all six classes including
`confirm: device` without target prompt), the owner's Q1 decision of 2026-12-26 (a linked agent may run `device exec`
at once with no switch and no question; P11 and P16 still hold), P10/P10a storage offering and the manager of offered
folders ("What is open to my devices"), the direct home-network path (Share Manager installer prepares the firewall
rule; port opens only after linking to circle members, canon invariant 11; relay fallback works without it), upgrade-safe
grant preservation and mixed-account handling, local-only P24 CLI linking/mode verbs aligned with `canon:CANONR-1113`
(`exchange link --out|--from`, `exchange devices`, `exchange device-remove`, `exchange mode personal|strict --yes`),
and "My devices" (hiding T2 and T3 in `personal` while keeping T5 readable).

PQShell's `direct-tls` target transport (rule 31, `/v1/*` endpoints, 6-byte framing, 120 s pairing token, three-tier
shorthand, `docs/cli-commands.pqshell.json`, and the `DEVICE-EXCHANGE` 1.32/1.33 offline `TICKET` path) is unaffected
and requires no code changes.

## Read on 2026-12-26 (0.30, CANONR-1136)

0.30 (rule 37, cross-references in section 1 and rules 31 and 32, and conformance cases `R32` to `R36`) adds the
`direct-tls` form of `personal` access mode for targets without a `DEVICE-EXCHANGE` circle (PQShell): `personal`
(default) and `strict` target modes changed locally only; the single-use 120-second pairing picture of rule 31 as the
linking act with on-screen opt-in disclosure (canon invariant 11; listening port closed before the first link and after
every reset); persistent target-side link marks granting every manifest `remote` verb including `confirm: device` with
no class grant or target prompt (`remote.access` reads `always`, `/v1/stream` requires no Read-only grant); earlier and
unmarked controllers kept on stored grants until re-linked; switching to `strict` restoring stored grants; refusal of
imported or remote mode/mark changes; preserved boundaries (local-only setup verbs, double-confirmed `worker kill`,
rule 11 audit log, replay/time windows, pinning, revocation dropping the live stream); and local-only
`setup mode personal|strict --yes` (widening without `--yes` exits `10`, refused by `device exec`). `WINDOW.md` 0.29 and
non-`direct-tls` consumers are unaffected.

PQShell's implementation of 0.30 is tracked in `CANONR-1137` (PC bridge rules), `CANONR-1138` (PC screens), and
`CANONR-1139` (Android QR scan) under `CANONR-1116`.

## Evidence

- Source landed under `tools/harness/portfolio/gui/modern/RemoteBridge/` and
  `tools/harness/portfolio/gui/modern/Ui/ExternalControlWindow.cs` (`CANONR-0943`, children `CANONR-1018`..`1023`),
  with fast verification suite `tools/tests/pqshell-remote-bridge.tests.ps1` (65/65 passed).
- Open for release: full WPF Release build (`tools/harness/portfolio/gui/modern/build.ps1 publish`), live
  router-forwarded static-IP/LAN/mobile reconnect checks, real Android camera QR pairing, and generated R24 vectors.
