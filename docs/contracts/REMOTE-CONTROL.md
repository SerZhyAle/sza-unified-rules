# REMOTE-CONTROL - pointer

| Field | Value |
| --- | --- |
| Contract | `REMOTE-CONTROL` |
| Version | 0.28, draft |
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

## Evidence

- Source landed under `tools/harness/portfolio/gui/modern/RemoteBridge/` and
  `tools/harness/portfolio/gui/modern/Ui/ExternalControlWindow.cs` (`CANONR-0943`, children `CANONR-1018`..`1023`),
  with fast verification suite `tools/tests/pqshell-remote-bridge.tests.ps1` (65/65 passed).
- Open for release: full WPF Release build (`tools/harness/portfolio/gui/modern/build.ps1 publish`), live
  router-forwarded static-IP/LAN/mobile reconnect checks, real Android camera QR pairing, and generated R24 vectors.
