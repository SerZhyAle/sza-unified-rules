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
4. **Deliberate script migration and native fallbacks.** Existing build, release and test scripts are not rewritten
   silently outside scope; deliberate migration of checked-in scripts happens under tracked migration tickets
   while preserving bootstrap scripts (such as building `filedo` before a binary exists) and clean native
   fallbacks when `filedo.exe` is absent (for example on CI runners) or lacks the requested operation.

## 2. Quick command table

Short enough to read at session start. Grows as approved wishes ship.

Every FileDO operation accepts `--json` for one machine-readable answer line (verdict, exit code, reason, numbers;
never prompts). Run `filedo commands --json` (`families[].operations`) to see which operations the installed build
provides. Traps: never run bare `filedo` (opens the FileDO window); a bare one-letter path is a drive for `list`,
`sizes`, `hash`, `text-info` and `wait` (`a` -> `A:\`), but a folder for `copy` and `compare` (write `.\a`).

| Step | Command | How to read the answer |
| --- | --- | --- |
| Copy a folder or file | `filedo copy <src> <dst> [replace] --json` | Exit 0 copied, 2 `KEPT` (without `replace`, differing files are never overwritten; `replace` moves overwritten versions to the Recycle Bin); `--json` prints one result line |
| Strict folder comparison | `filedo compare <a> <b> --strict --by-hash --json` | Folders only; exit 0 identical, 1 differs, 2 could not verify; `--json` leaves no `compare_report_*.log` file (for two single files use `hash --expect`) |
| Checksums | `filedo hash <path> [--algo sha1\|md5] [--expect <hex> \| --write <file> \| --check <file>] --json` | Read-only SHA-256/SHA-1/MD5; exit 0 match or written, 1 differs (unlike `rehash`, never modifies files) |
| File listing and folder sizes | `filedo list <dir> [--name <glob>] [--newer <dur>] [--min-size <size>] [--sort size] [--limit <N>] --json`; `filedo sizes <dir> [--depth <N>] --json` | Read-only listing with filters and totals; subfolder sizes sorted largest first |
| Delete, move and undo | `filedo delete <target>.. --yes --json`; `filedo move <src>.. <dst> [--replace] --yes --json`; `filedo undo [list \| <runId>] --json` | Moves to Windows Recycle Bin and returns `runId` for `filedo undo <runId>` |
| Text replacement | `filedo replace-text <file>.. (--old-file <f> --new-file <f> \| --pairs <json>) [--expect <N\|all>] [--dry-run] --json` | Preserves encoding, BOM and line endings; atomic all-or-nothing writes with count, shrink and binary guards |
| Encoding and line endings | `filedo text-info <path>.. [--only-mixed] [--only-issues] --json` | Read-only report of encoding, BOM, line endings, mixed EOLs and broken characters |
| Wait instead of sleep | `filedo wait <path> --exists\|--absent\|--stable\|--unlocked\|--contains <text> --timeout <dur> --json`; `filedo wait --pid <N> --timeout <dur> --json` | Mandatory `--timeout`; exit 0 met, 2 timed out with last state |
| System, CPU, process, drive and device facts | `filedo query system\|cpu\|processes [--name <exe>]\|drives\|devices [--class <name>] --json` | Live Windows facts without opening the FileDO window (`cpu` samples ~1.2 s) |
| A file's Git commits | `filedo query git [--limit <N>] --json -- <file>` | Recent local Git commits affecting one file, following renames (keep `--json` before `--`) |
| Backup / restore / sealed files / duplicates / read check | `filedo help` | Target-first, `fdsec`, `vd` and `query` families; every operation accepts `--json` (and `--events <file>` streams structured lines) |
| Backup schedule and journal | `FastMediaSorterCompanion.exe schedule list --json \| Out-String` (`schedule history`) | Pipe through `Out-String` in PowerShell (window executable drops stdout/exit code if unpiped); works with no manager running |
| Exchange state and clipboard | `FastMediaSorterCompanion.exe exchange status --json \| Out-String` (`clipboard send`) | Same pipe rule; read JSON payload; `clipboard send` requires the owner's switch |
| Picture of a window or screen | `CyrFlip.exe screenshot window\|full --out <file>` | Exit 0 and file written at `--out` |
| Remote devices | `node <agent-client>/cli.js status\|targets\|commands\|run` | Works once enrolled with the owner's pairing code; also available as an MCP server (see §5) |

To see every registered product's commands and operation families across the portfolio, run
`tools/harness/portfolio/app-commands-list.ps1` (see the [app-commands](../skills/app-commands/SKILL.md) skill).

Finalized FileDO CLI set (`FILEDO-0304`, `FILEDO-0306`..`FILEDO-0333`):
- Live in installed build `2612141256`: `hash` (single file and recursive folder), `copy`/`fastcopy`/`synccopy`/`balanced`/`maxcopy`/`smartcopy`/`safecopy`, `compare --strict --by-hash`, `list`, `sizes`, `delete`, `move`, `undo`, `replace-text`, `text-info`, `wait`, `query system|cpu|processes|drives|devices|git`, `backup`, `restore`, `commands --json`, `version --json`, `nohist`, `--json`.
- Shipped in FileDO source (available via `filedo commands --json` once the next FileDO build deploys): extended timing/artifacts/undo/next-step JSON hints, `--turbo`/`--background`/`--verified`, `--dry-run`/`apply`, `--retry` with lock-holder diagnostics, universal `undo` extensions, `--atomic` fail-fast batch, `--on-conflict`, execution guardrails, `--resume` checkpoints, `--receipt`/`receipt`, `archive`, `chain`, `offload`, `select`, `mirror`, `cd` prefer-folder/archive-before-delete, and `vd run`.

Operational traps discovered during script migration:
- **Probe `nohist` per operation:** run `filedo commands --json` once per process and pass `nohist` only on operations whose `options` list includes `nohist` (`query` and `vd` reject `nohist` with exit 10).
- **Archive root prefix:** `filedo backup <dir> to <zip>` packs folder contents at the archive root (`root` applies only to drive/share roots); keep a native zip fallback whenever `<dir>/` must be preserved as the top-level prefix inside the archive.

## 3. What stays with other tools

Version control (`git`, `gh`), compilers and build tools, package managers, text search (`rg`, Grep/Glob),
web browsers, and low-level `adb` calls for tests stay as they are.

## 4. Recording gaps, errors, and friction

When a step cannot be done by an owner's program, or when an agent or helper script hits an unexpected exit
code, malformed JSON, process-vs-JSON `exitCode` mismatch, missing flag/capability, path/quoting trap, or
usability friction, record it in the shared gap list (`~/.claude/memory/own-programs-gaps.md`, one table per
program: step, count, fallback used, ticket/status):

- Log the exact command, exit code, and output/error, and state a concrete recommended FileDO (or product) fix.
- First time a missing capability is met: add a row (count 1) or increment an existing row. One missing feature
  met once does not become a ticket.
- When the same missing capability is met repeatedly (3 or more times): check for an open ticket first; if none
  exists, file a descriptive specification in that product's queue parked for owner approval
  (`spec-draft.ps1 -Project <key> -AwaitApproval`), never a `Draft` that a robot may start.
- When a clear CLI defect, regression, or JSON/exit-code bug is hit (such as `nohist` rejected or mismatched
  `exitCode`): check for an open ticket first and file a `Draft` bugfix ticket (`spec-draft.ps1 -Project <key>`)
  with the exact command, observed output, and recommended fix.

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
  that copy files, list folders or measure sizes, compute checksums, delete or move files, handle archives,
  replace text in place, run sleep-and-poll loops, or query system/process/drive/device facts with system tools.
  It never refuses a command (escape hatch: `SZA_HOOKS_OFF=1` or `SZA_NO_OWN_PROGRAMS_NUDGE=1`).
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
