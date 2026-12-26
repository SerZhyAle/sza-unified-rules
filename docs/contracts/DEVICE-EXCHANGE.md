# DEVICE-EXCHANGE - pointer

| Field | Value |
| --- | --- |
| Contract | `DEVICE-EXCHANGE` |
| Version | 1.44, active |
| Home | the shared contracts catalog, domain `device-exchange/` (the path is in [CLAUDE.md](../../CLAUDE.md)) |
| Role | **receiver of one packet kind, partial**: the phone-ticket transport reads the `TICKET` kind of the Drive packet queue (section 24, items CN, FC and FD) and writes what the phone reads back (`projects.json`, `result.json`, `reason.json`). The owner is FastMediaSorter Android; this repository holds no record, server wire, sealed content or any other part of the contract |

## What this repo must do to stay conformant

- The reader is `tools/harness/portfolio/lib/inbox-packet.ps1` and its matrix is
  [INBOX-PACKET.md](../../tools/harness/portfolio/docs/INBOX-PACKET.md) section 4, whose reason names are item FC's
  frozen list; where that document and items FC and FD differ, the contract wins. A refused packet is refused
  whole and nothing of it is ingested; a member the reader does not know is ignored (item CN).
- The spool is `lib/inbox-spool.ps1`: `new/`, `processing/`, `done/` and `failed/` under the inbox root, a claim by
  rename and never by copy, `result.json` or `reason.json` beside the manifest, the payload and the manifest kept
  intact in `done/` and `failed/` (item FD). The filing is `lib/inbox-ingest.ps1` and the drain is
  `lib/inbox-drain.ps1`, which adds only members to `result.json` (`execution`, `executions`, `builds`; item FD
  says the PC adds some as its work proceeds). The watcher is `watch-inbox.ps1`, which polls every 60 s as item CQ
  gives a running Windows program.
- `publish-projects.ps1` writes `projects.json` in the registry's rank order (TASK-FLOW rule 44). It was written in
  array order until 2026-11-15 (S0081); on the real registry the two orders of 19 projects differ from the second
  place on (`pq-sandbox2`, `fms-web` and `tourist-mob` stood ahead of `canon` and `hub`), so the phone's picker did
  not follow the owner's rank.
- The vector `tools/tests/data/inbox-ticket-vector/` is the catalog's `vectors/ticket-packet-v1/` byte for byte
  (manifest SHA-256 `d24baab4..`, the four payload files and `vector.json` equal; compared on 2026-11-15). It is
  replayed, never filed, and a product never writes it into a real inbox.

## Permanent TICKET-only scope (2026-12-14, CANONR-0461)

On 2026-12-14 the owner approved a `permanent` supported-variant exception in `REGISTRY.md` section 3 for `canon (the harness)` covering every section of `DEVICE-EXCHANGE` except section 24 (`TICKET` spool packet reading), extending the design note in "Exchange lab F11 readiness (2026-12-11, CANONR-0396; triaged CANONR-0397)" below. The unrun release-tier spool suites (`inbox-listener`, `inbox-drain`, `inbox-crash`) and live F11 phone-to-PC lab (`fms-lite:FMSWIN-0731`) remain in a separate temporary `9999-12-31` row. Review condition for the permanent row: re-open only if `canon` ever takes on a direct network exchange-client or server role.

## Read on 2026-12-26 (1.44, consolidation-2026-12-26b)

1.44 (section 68, item JA `DN-1` to `DN-6`: default `<host> (<short program name>)` device name shape and mandatory program display beside `deviceName`; item JB `CANONR-1153`: clarifying section 67 item IV and `PERSONAL-ACCESS-CIRCLE-2026-12-26.md` sections 7.2-7.3 so missing `circle-v1` on `circle-*` `refused` frames returns existing section 7.10 token `no-receiver`) does not touch section 24 (`TICKET` spool packet kind), items CN, FC, FD, GT-GU, HL, HM, or `vectors/ticket-packet-v1/`. `inbox-packet.ps1` (`schemaVersion` 2, `payloadKind` `TICKET`, 200 MiB / 50 files) and the local vector copy remain conformant without code changes.

## Read on 2026-12-26 (1.43, CANONR-1118)

1.43 (section 67, items IS to IZ, incorporating `PERSONAL-ACCESS-CIRCLE-2026-12-26.md`: `circle-v1` personal access mode, capability/feature negotiation, device-record `circle` member, `circle-join:<linkId>` and `circle-secret:<epoch>` HPKE Auth boxes, control-stream `circle-*` frames with 7.9/AS storage limits, optional `password-change` `keepDevices`, optional Drive `CIRCLE_*` packet kinds, and cross-reading clauses for items Q, AT, CG, DE, DF to DI, and ID) and intermediate versions 1.37 to 1.42 (FileDO Commander device, broadcast `listenersFull`, CyrFlip remote schedule and `save` ceiling, `session-replaced` control stream, `stream-marks` carrier) do not touch section 24 (`TICKET` spool packet kind), items CN, FC, FD, GT-GU, HL, HM, or `vectors/ticket-packet-v1/`. `inbox-packet.ps1` (`schemaVersion` 2, `payloadKind` `TICKET`, 200 MiB / 50 files) and the local vector copy remain conformant without code changes.

## Read on 2026-12-14 (1.36, CANONR-0459)

1.35 (section 59, item HS: `vectors/fmsw-dy/` rung-2 server evidence) and 1.36 (section 60, items HT to HZ: targeted sealed exchange-server file delivery for the `file-inbox` role) do not touch section 24 (`TICKET` spool packet kind), items CN, FC, FD, GT-GU, HL, HM, or `vectors/ticket-packet-v1/`. `inbox-packet.ps1` (`schemaVersion` 2, `payloadKind` `TICKET`, 200 MiB / 50 files) and the local vector copy remain conformant without code changes.

## Read on 2026-12-13 (1.34, CANONR-0422)

1.34 (section 58, items HN to HR: `lastSeen`, empty-host tunnel `access.descriptor`, silent control stream after `welcome`, four UI messages, relay `broadcast-keyframe-hint`) does not touch section 24 (`TICKET` packet kind), items CN, FC, FD, GT-GU, HL, HM, or `vectors/ticket-packet-v1/`. `inbox-packet.ps1` (`schemaVersion` 2, `payloadKind` `TICKET`, 200 MiB / 50 files) and the local vector copy (`manifest.json` SHA-256 `d24baab4..` and the four payload/descriptor files) match the catalog byte for byte. An open Section 3 exception in the registry records the permanent `TICKET`-only scope plus unrun release-tier spool suites and the Stage-2 F11 lab (`fms-lite:FMSWIN-0731`).

## Exchange lab F11 readiness (2026-12-11, CANONR-0396; triaged CANONR-0397)

Per `DEVICE-EXCHANGE` items FC, FD, and GM, this repository's harness is by design the `TICKET` spool reader
(`watch-inbox.ps1`), while `FMS_Win` holds the `ticket-inbox` exchange-server role and deposits opened packets into
`new/` (being `TICKET`-only is not a gap). `tools/tests/inbox-f11-lab-ready.tests.ps1` exercises the real
`tools/harness/portfolio/watch-inbox.ps1 -Once` listener end to end on phone-shaped packets with and without
`project` (single hint, no hint, ambiguous two-project hint, explicit project wins, attachment alias hint, disabled
project hint, and repeat-packet suppression; 7 of 7, exit 0). `tools/tests/inbox-listener.tests.ps1` stays release
tier (unrun between releases), and live real-phone verification of `F11-01` and `F11-04` is handed off to the Stage-2
F11 lab run ticket `fms-lite:FMSWIN-0731` after the owner's `fms-lite:FMSWIN-0724` bootstrap and `fms-a:S4806` sender
readiness (`fms-lite:FMSWIN-0728` covers smoke, F7, and F1 only).

## A packet that names no project (2026-12-11, CANONR-0388)

1.33 (section 57, item HM) lets this reader file a packet carrying neither `project` nor `projects` into the one
project its registry hints name, and keeps it in triage when none or several are hinted; an explicit key is never
overridden. `Find-InboxProjectHints` of `lib/inbox-ingest.ps1` looks for each enabled repository's GitHub slug,
folder name, key and `aliases` (TASK-FLOW 0.63) in the words and the attachment base names, opening no attachment;
the ticket's tail says `routed to <key> by hint: <kind> "<name>"` (or
`routed to <key> by hint: file name (<kind> "<name>")` when matched in an attachment name). A hinted ticket is not auto-run: the drain still
starts only a key the packet named. `tools/tests/inbox-route-hints.tests.ps1` 11 of 11, exit 0.

## Voice-only packets without text (2026-12-07, CANONR-0375)

1.24 to 1.31 move nothing in the `TICKET` packet kind, items FC and FD or the spool (broadcast pair, administration client naming, entry bound, browser broadcaster, Web sealed settings, Web Drive role, sealed Drive commands, StreamsPlayer Android settings identity). 1.32 (section 56, item HL, owner request in `fms-a:S5284`) amends item FD so a `TICKET` packet carrying at least one audio attachment (`role: "voice"` or `audio/*` `mimeType`) is valid without words, and receiver-side `TextInvalid` refuses only packets with neither words nor audio. `tools/harness/portfolio/lib/inbox-ingest.ps1` accepts voice-only packets with a packet-tagged stub text and all attachments passed via `-Attach`, triggering no false publish/build intent. `tools/tests/inbox-voice-only.tests.ps1` 4 of 4 (1.44 s), `inbox-packet.tests.ps1` 50 of 50, `inbox-publish-intent.tests.ps1`, `inbox-incomplete-packets.tests.ps1`, and `inbox-duplicate-processing.tests.ps1`, all exit 0; `tools/tests/inbox-listener.tests.ps1` stays release tier (unrun between releases).

## Read on 2026-11-25 (CANONR-0187)

1.18 to 1.22 (sections 42 to 45) move nothing in the packet, items FC and FD or the spool, so no code moved. The
ticket channel of 1.20 and 1.21 is a third way into `new/`: its receiver, a device of the account, opens the sealed
packet and deposits it as the folder writer does. The exception about manifest-less packet folders is closed:
CANONR-0085 built their removal. `inbox-packet.tests.ps1` 50 of 50 and `inbox-incomplete-packets.tests.ps1` 11 of 11,
both exit 0.

## A repeated packet (2026-11-25, CANONR-0190)

A packet whose `packetId` already stands in `done/` or `failed/` files nothing: the ingest answers `already`, the
watcher and the CLI remove the repeated copy, and the first `result.json` or `reason.json` stays. A repeat that arrives
while the first is in `processing/` waits in `new/`. The bytes of a repeat are not compared. 1.23 (section 47, items
GT and GU, accepted from the canon's proposal on 2026-11-25) states exactly this, so no code moved and the registry
exception is closed; `fms-a:S4918` records the decision.

## Read on 2026-11-15 (S0081)

Items CN, FC and FD read rule by rule against the files above. Held: the manifest members and their types, the 26
refusal names and their conditions, the limits (200 MiB, 50 files), size and hash checked before anything is filed,
an unknown project routed to the triage project with the several-keys cross-link, the reader executing nothing from
the packet itself (the drain's start of a filed ticket is the receiver's own policy, which item FC leaves to it).
Fixed in the pass: a project key, packet id or hash with a trailing line feed passed the grammar (`$`
matches before a final line feed in .NET; now `\z`), the limits were judged after every file was hashed and a file
past 2 GiB threw out of the hash instead of being refused (now judged on the declared sizes first), and
`projects.json` order. The six points the pass held open were answered by the owner on 2026-11-15, all six by the
recommendation, and DEVICE-EXCHANGE 1.16 (section 40) writes the answers into items FC and FD with no code moved:
the first deployment's PC does not expire a packet, `reason.json` also carries the five receiver-side names, the
`role: text` payload file wins over a `text` member, `null` for `status` and `text` is as absent, a name the PC's
file system cannot hold is refused `FileNameUnsafe`, and the PC files every packet of the inbox root whatever its
target (S0086); the six dated exceptions it filed close, and one stays open - manifest-less folders are never
deleted (S0085).

## Evidence

`tools/tests/inbox-packet.tests.ps1`: 50 cases, exit 0, re-run on 2026-11-15 after S0086 wrote the catalog amendment
(no code changed), the writer probe and the reader probe of the vector among them; the vector equals
`vectors/ticket-packet-v1/` file for file by SHA-256, manifest
`d24baab4374df3606f2afe0ec0403f5dec31d0b28ef5080a1c69da5f3f3d9d76`. The four fast gates of the S0086 pass exit 0
(`check-rules.ps1`, `check-contracts.ps1`, `check-documents.py`, `assert-portable.ps1`) and
`contract-lag.ps1 -Product sza-unified-rules` reports `unparsed 0` with this row at 1.16. This suite is in the
fast list; the inbox listener, drain and crash suites are release tier and were not run, so the claim, recovery
and drain paths are read, not executed. Not measured: a real Drive for desktop folder, a packet written by the
phone's own writer (its replay of the vector is not yet recorded in the catalog).
