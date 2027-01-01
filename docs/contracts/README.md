# Contract pointers

This repository owns the four `rule-adoption/` contracts and `RELEASE-LEDGER`. The shared catalog is their source
of truth; these files are concise pointers, not local copies.

| Contract | Version | Home | Role | Pointer |
| --- | --- | --- | --- | --- |
| `REPO-STAMP` | 0.14, draft | `rule-adoption/` | consumer and schema owner | [REPO-STAMP.md](REPO-STAMP.md) |
| `HARNESS-PROFILE` | 0.28, draft | `rule-adoption/` | consumer and schema owner | [HARNESS-PROFILE.md](HARNESS-PROFILE.md) |
| `REPO-LAYOUT` | 0.14, draft | `rule-adoption/` | producer and consumer | [REPO-LAYOUT.md](REPO-LAYOUT.md) |
| `RULE-DELIVERY` | 0.13, draft | `rule-adoption/` | producer and consumer; installed reader delivery verified | [RULE-DELIVERY.md](RULE-DELIVERY.md) |
| `RELEASE-LEDGER` | 0.6, draft | `release-ledger/` | owner; the one writer, the probes, `pq releases` and the PQShell tab | [RELEASE-LEDGER.md](RELEASE-LEDGER.md) |
| `CHECK-VERDICT` | 0.16, draft | `automated-checks/` | scoped test producer | [CHECK-VERDICT.md](CHECK-VERDICT.md) |
| `DOC-INTERNAL-QUALITY` | 0.14, draft | `documentation-quality/` | declared technical corpora | [DOC-INTERNAL-QUALITY.md](DOC-INTERNAL-QUALITY.md) |
| `DOC-EXTERNAL-QUALITY` | 0.14, draft | `documentation-quality/` | not bound; no public end-user corpus | [DOC-EXTERNAL-QUALITY.md](DOC-EXTERNAL-QUALITY.md) |
| `APP-COMMANDS` | 0.14, draft | `app-commands/` | reader of the discovery interface (rules 18 and 20, item R.1) | [APP-COMMANDS.md](APP-COMMANDS.md) |
| `REMOTE-CONTROL` | 0.30, draft | `remote-control/` | target (`direct-tls` opt-in, `personal` and `strict` modes) in PQShell | [REMOTE-CONTROL.md](REMOTE-CONTROL.md) |
| `DEVICE-EXCHANGE` | 1.36, active | `device-exchange/` | receiver of the `TICKET` packet kind (section 24, items CN, FC, FD; the six answers of S0086 folded by 1.16, the repeated packet by 1.23, voice-only packets without text by 1.32 item HL, placement by hint by 1.33 item HM; 1.34-1.36 items HN-HZ do not touch section 24), partial | [DEVICE-EXCHANGE.md](DEVICE-EXCHANGE.md) |
| `OUTREACH-REGISTRY` | 0.1, draft | `outreach-registry/` | owner; shared schema and rules for tracking public reviews, forum threads, promotions, replies, and release posts | [OUTREACH-REGISTRY.md](OUTREACH-REGISTRY.md) |
| `DEPENDENCY-LIBRARY` | 0.2, draft | `dependency-library/` | owner; shared schema and rules for the cross-project dependency knowledge library | [DEPENDENCY-LIBRARY.md](DEPENDENCY-LIBRARY.md) |
| `WINDOWS-FILE-ENGINE` | 0.1, draft | `windows-file-engine/` | consumer (`Sza.FileEngineKit` in PQShell legacy and modern) | [WINDOWS-FILE-ENGINE.md](WINDOWS-FILE-ENGINE.md) |
| `AGENT-MESSAGES` | 0.2, draft | `agent-messages/` | producer and consumer (activity stream schema 1 in harness and PQShell; sibling messages/acks delivery hooks at 0.2 with via and session-host dedup) | [AGENT-MESSAGES.md](AGENT-MESSAGES.md) |
| `DEVICE-LEASE` | 0.1, draft | `device-lease/` | producer and consumer, partial (schema-1 lease store and caller policy in `tools/harness/devices/`; `.lease.lock`, `ownerPid`/`ownerPidStartTicks`, and FileDO delegation planned under `filedo:FILEDO-1912`) | [DEVICE-LEASE.md](DEVICE-LEASE.md) |
| `LOCAL-RELAY` | 0.1, draft | `local-relay/` | the called program: `pqtickets` answers the FileDO function `tickets` | [LOCAL-RELAY.md](LOCAL-RELAY.md) |

It also implements two contracts it does not own: `TASK-FLOW` (domain `task-flow/`, owner `shared`), through the
harness - see [TASK-FLOW.md](TASK-FLOW.md) - and `ABOUT-PAGE` (domain `about-page/`, owner `shared`) in PQ Control
Panel (`PQShell.exe`, `PQShellModern.exe`) and `pq` - see [ABOUT-PAGE.md](ABOUT-PAGE.md). In addition,
`PQShellModern.exe` adopts the shared desktop UI contracts (`WINDOWS-UI` 0.16, `UI-SIZING` 1.5, `WINDOWS-SCALE` 0.4,
`APP-STYLE` 0.16, `APP-BEHAVIOUR` 0.16, `BUTTONS` 2.5, `CONTEXT-HELP` 0.9, `ICON-SET` 0.51, `ICON-RENDER` 0.29) via
pinned `Sza.UiKit` `0.19.1`; see the `UI-01`..`UI-54` conformance record in
[CONFORMANCE.md](../../tools/harness/portfolio/gui/modern/CONFORMANCE.md). The last two rows of the table are contracts
it reads rather than owns: the harness lists the command manifests of the portfolio's products (`APP-COMMANDS`) and
files the tickets a phone sends (`DEVICE-EXCHANGE`); each pointer says which rules and items bind here and which
products' rules do not.

Catalog paths are intentionally not repeated here. Code and documentation cite a contract by id and rule
or section, not by a catalog filesystem path.

Document versions above identify the text reviewed; they do not advance implementation versions without proof.
