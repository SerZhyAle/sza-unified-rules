# LOCAL-RELAY - pointer

| Field | Value |
| --- | --- |
| Contract | `LOCAL-RELAY` |
| Version | 0.1, draft |
| Home | the shared contracts catalog, domain `local-relay/` (the path is in [CLAUDE.md](../../CLAUDE.md)) |
| Role | **the called program (0.1)**: `pqtickets` answers, `tools/harness/portfolio/gui/tickets/Relay.cs`; `tools/harness/portfolio/install-ticket-engine.ps1` writes the setting. The calling side and the contract are FileDO's |

## What binds here

- **The setting (rule 1).** The object `relay` of FileDO's `cli-settings.json`, name `tickets`. The installer keeps every
  other key and never replaces the relay of another program: FileDO has one.
- **The pipe (rule 2).** The same per-user pipe the harness scripts use; the user owns it.
- **Request and answer (rules 3 and 4).** A request with `relayVersion` may ask only for `help`, `search`, `get`, `chain`,
  `now`, `draft` and `status`. The writing actions of the scripts and `stop` stay behind the older request form. An answer
  is `{"ok": true, "data": .., "ms": ..}` or `{"ok": false, "error": {"code", "message"}, "data": ..}`; the contract leaves
  these members to the program.
- **`caller` (rule 3)** is a claim for records. `agent` and `project` go into the variables a script reads; a `ticket`
  marks the call of a robot pass and keeps the filing limit of `TASK-FLOW` section 71.
- **Time (rule 5).** A call whose caller gave up is not undone: a script that has started runs to its end, at most nine
  minutes. A caller that lost an answer looks with `search` first.

## Current status

- **Proof:** `tools/tests/pqtickets-relay.tests.ps1`, over a real pipe and the installed `filedo relay`; `-Scripts` adds the
  cases that start scripts, `draft` against `spec-draft.ps1` among them.

## Pointers and references

Cite this contract everywhere by id and rule (`LOCAL-RELAY` rules 1-7), never by catalog filesystem path.
