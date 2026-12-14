# Own programs first

Use the owner's own programs for work steps whenever they can do the job, across every agent and provider.
A step they cannot do becomes a recorded gap for that program, and repeated gaps become a specification
waiting for the owner's approval.

## 1. Order of choice

1. **Owner's program first.** Prefer the installed release CLI of the owner's product over system commands,
   window automation or one-off scripts. Never run an in-development build for routine work in other projects.
2. **Fallback with one-line reason.** When the program has no matching command, refuses, or is not running,
   finish the step with the usual tool and state which of those three applied in one line. Nothing is blocked.
3. **Owner switches stay off.** Never enable a permission, grant or command switch (`setup allow-commands`,
   remote-control grants) on the owner's behalf.
4. **No silent rewrite of checked-in scripts.** Existing build, release and test scripts are not rewritten
   solely for this rule; update them when they are already being changed.

## 2. Quick command table

Short enough to read at session start. Grows as approved wishes ship.

| Step | Command | How to read the answer |
| --- | --- | --- |
| Copy a folder or file | `filedo copy <src> <dst>` | Exit 0 copied, 2 `KEPT` (never overwrites a differing file); add `--events <file>` and read the last JSON line (`kind: result`) |
| Strict comparison / hash proof | `filedo compare <a> <b> --strict --by-hash` | Exit 0 identical, 1 differs, 2 could not verify; run from scratch folder because it writes `compare_report_*.log` |
| Backup / restore / sealed files / duplicates / read check | `filedo help` | Target-first, `fdsec` and `vd` families; `--events <file>` gives structured result lines (`--json` is for window verbs only) |
| Backup schedule and journal | `FastMediaSorterCompanion.exe schedule list --json \| Out-String` (`schedule history`) | Pipe through `Out-String` in PowerShell (window executable drops stdout/exit code if unpiped); works with no manager running |
| Exchange state and clipboard | `FastMediaSorterCompanion.exe exchange status --json \| Out-String` (`clipboard send`) | Same pipe rule; read JSON payload; `clipboard send` requires the owner's switch |
| Picture of a window or screen | `CyrFlip.exe screenshot window\|full --out <file>` | Exit 0 and file written at `--out` |
| Remote devices | `node <agent-client>/cli.js status\|targets\|commands\|run` | Works once enrolled with the owner's pairing code; also available as an MCP server (see §5) |

To see every registered product's commands and operation families across the portfolio, run
`tools/harness/portfolio/app-commands-list.ps1` (see the [app-commands](../skills/app-commands/SKILL.md) skill).

## 3. What stays with other tools

Version control (`git`, `gh`), compilers and build tools, package managers, text search (`rg`, Grep/Glob),
web browsers, and low-level `adb` calls for tests stay as they are.

## 4. Recording gaps

When a step cannot be done by an owner's program, record it in the shared gap list
(`~/.claude/memory/own-programs-gaps.md`, one table per program: step, count, fallback used, ticket/status):

- First time a gap is met: add a row (count 1) or increment an existing row. One gap met once does not
  become a ticket.
- When the same gap is met repeatedly (3 or more times): check for an open ticket first; if none exists,
  file a descriptive specification in that product's queue parked for owner approval
  (`spec-draft.ps1 -Project <key> -AwaitApproval`), never a `Draft` that a robot may start.

## 5. Every provider and MCP connection

The rule travels as one canonical block in `templates/agent-rules.md`, installed and checked across Claude
Code, Codex, Gemini/Antigravity, ZCode, Vibe, Copilot (CLI and VS Code) and Cline by
`tools/install-agent-rules.ps1` (`-Check` reports any missing or drifted agent).

Because every agent has a shell, the CLI commands in §2 work with zero provider lock-in. Providers that
support MCP can additionally connect the agent-client as a stdio MCP server once enrolled:

```json
{
  "mcpServers": {
    "sza-agent-client": {
      "command": "node",
      "args": ["<path-to-agent-client>/mcp-server.js"]
    }
  }
}
```

## 6. Measuring compliance and reminders

- **Reminder hook:** `hooks/nudge-own-programs.ps1` emits a non-blocking one-line reminder on Bash calls
  that copy files, compute checksums or handle archives with system tools. It never refuses a command
  (escape hatch: `SZA_HOOKS_OFF=1` or `SZA_NO_OWN_PROGRAMS_NUDGE=1`).
- **Count across agents:** run `python tools/count-own-programs.py --days 7` (or `--since YYYY-MM-DD`,
  `--json`) to report own-program vs system-tool calls by step kind and by agent across Claude Code, Codex,
  Gemini/Antigravity, Vibe, Copilot, Cline and ZCode transcripts.

## 7. Phone-ask safety and rollout

Short 2..4 button questions sent to the owner's phone (`exchange ask` / `device ask`) are convenience prompts
for quick choices while away from the desk. Because anyone holding an unlocked phone can tap a button (and
answering from a locked screen stays off unless the owner enables it), two boundaries hold:

1. **Never use phone-ask for sensitive or irreversible acts:**
   - **No irreversible or destructive actions** - no deletes, releases, tags, store submissions, deploys, or
     outward sends.
   - **No secrets or credentials** - no passwords, tokens, API keys, or free-text input; buttons carry ready
     choices only.
   - **No permission grants or switch toggles** - a button tap is a choice among offered words, never a
     permission grant, access approval, or enablement of a product switch (see §1 item 3).
   Keep these decisions and long-context questions at the desk (interactive chat or `BlockQuestions` for
   `/spec-quiz`).
2. **Interactive and manual use first; no ticket robots yet:**
   - Phone-ask is used first by hand and by agents in interactive sessions only.
   - Unattended ticket robots (`pq` and headless queue passes) must not call phone-ask until after a month of
     real-world experience and an explicit owner go; unattended passes continue to park owner-only choices in
     `BlockQuestions` for `/spec-quiz`.
