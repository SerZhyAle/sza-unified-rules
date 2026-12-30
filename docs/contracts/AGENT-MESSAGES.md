# AGENT-MESSAGES - pointer

| Field | Value |
| --- | --- |
| Contract | `AGENT-MESSAGES` |
| Version | 0.2, draft |
| Home | the shared contracts catalog, domain `agent-messages/` (the path is in [CLAUDE.md](../../CLAUDE.md)) |
| Role | **producer and consumer**: `sza-unified-rules` produces and reads the schema-1 per-project activity stream (`progress/`, `findings/`, `names/`) in `tools/harness/chat/` and PQShell `AgentChatMonitorService`, and consumes the sibling `messages/` + `acks/` store in pre-action delivery hooks (`CANONR-1433`). The contract owner is `shared` |

## What binds here

`AGENT-MESSAGES` 0.2 (rules 1-11, `since: 2026-12-29`) covers two cooperating halves without modifying the
existing per-project activity streams:

- **Read-only compatibility for schema-1 activity streams (`progress/`, `findings/`, `names/`):** preserves
  the filename grammar, closed 13-kind vocabulary, required fields, `names/` nickname registry, and default
  retention/TTL windows used by `agent-chat-store.ps1` and PQShell `AgentChatMonitorService`. Cross-project
  readers treat these directories as strictly read-only (zero writes, zero sweeps).
- **Sibling message store (`messages/` + `acks/`, schema 1):** lock-free file-per-message storage under a
  configured `<messagesDir>` directory (no hardcoded project, canon, or local paths). Filenames follow
  `<yyyyMMddTHHmmssfff>Z_<kind>_<targetType>_<targetKey>_<msgId>.json` (strict `[A-Za-z0-9\-]+` key/id tokens
  with no `_` inside tokens) for sub-millisecond directory-listing prefilters before parsing JSON. An optional
  reserved sibling directory `<messagesDir>/exchanges/` is ignored by delivery hooks and retention sweeps
  (rules 3, 10, 11).
- **Kinds, targets, and bounded expiry:** closed message kinds `stop`, `pause`, `attention`, and `info`;
  explicit target `{type: agent | project | ticket, value: non-empty}` with no default broadcast; mandatory
  bounded UTC `expiresAt` (at most `at + 24h`) on `pause`.
- **Per-receiver atomic acks (`acks/`) and delivery channel (`via`):** non-replacing
  `<msgId>_<receiverKey>_<state>.json` files (`state` is `delivered` or `confirmed`) written idempotently so
  concurrent receivers never race on a shared file and senders can inspect `deliveredTo` and `confirmedBy`.
  `delivered` acks carry an optional `via` string (`"session-host" | "hook" | "mcp-note" | "read"`, unknown
  values tolerated on read; absent `via` stays valid for 0.1 compatibility; rule 7).
- **Exactly-once cross-channel arbitration:** atomic non-replacing creation of
  `acks/<msgId>_<receiverKey>_delivered.json` claims delivery across channels. When a `delivered` ack exists
  with `via == "session-host"`, pre-action hooks, turn-end hooks, and MCP answer notes skip re-delivering or
  refusing that message (including `stop` and `pause`) to that hosted session, while external sessions keep
  full hook enforcement and MCP-note delivery unchanged (rules 8, 10).
- **Non-authority, redaction, and degradation:** `authority` is always `"agent"` (never `"owner"`); message
  text and ack notes are credential-redacted data; missing configuration reports `not-configured`, unreadable
  stores report `unknown` (never empty lists), and pre-action delivery hooks fail open while allowing
  clean-stop actions on an active `stop` or `pause`.

## Current status

- Schema-1 activity stream (`progress/`, `findings/`, `names/`) is implemented in
  `tools/harness/chat/agent-chat-store.ps1` and `tools/harness/portfolio/gui/modern/Telemetry/AgentChatMonitorService.cs`.
- Sibling `messages/` + `acks/` pre-action and turn-end delivery hooks implement `AGENT-MESSAGES` 0.2
  (`via: "hook"` emission and `session-host` dedup in `hooks/lib/agent-messages.ps1`, verified by
  `tools/tests/agent-messages-hook.tests.ps1`) across Claude Code (`hooks/prefilter-agent-messages.sh`,
  `hooks/hooks.json`), Antigravity (`hooks/agy-hook.cjs`, `templates/agy-hooks.json`), Muse Code
  (`hooks/muse-tool-call.ps1`, `.muse-plugin/plugin.json`), and Codex (`templates/codex-hooks.json`,
  `tools/install-codex-hooks.ps1`, requiring `/hooks` trust approval, with `filedo:FILEDO-1914` answer-note
  fallback).
- A `project` target is matched against `SZA_PROJECT_KEY`, else the key of the repository in the activity registry
  (`repos.json`), else the profile name. The queue runner gives every pass `SZA_AGENT_ID` and `SZA_PROJECT_KEY`.
- The agents' own rule (when to write, whom to address, what the reader does) is the section `Messages between agents`
  of `templates/agent-rules.md`; `tools/agent-messages-live-check.ps1` proves delivery and confirmation on real passes.

## Pointers and references

Cite this contract everywhere by id and rule (`AGENT-MESSAGES` rules 1-11), never by catalog filesystem path.
