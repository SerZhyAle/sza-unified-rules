# Own programs first

Use the owner's own programs for work steps whenever they can do the job, across every agent and provider:
files are FileDO's, the screen and Windows are CyrFlip's, links between devices go through the exchange server.
A step they cannot do is done natively at once, and the shortcoming becomes a ticket in that program's queue.

## 1. Order of choice

1. **Owner's program first.** Prefer the installed release CLI of the owner's product over system commands,
   window automation or one-off scripts. Never run an in-development build for routine work in other projects.
   - **FileDO** for files, disks, archives, backups and system facts.
   - **CyrFlip** for the screen, windows and pictures (pictures and video of them, reading and pressing controls,
     typing, picture work), keyboard layout and text conversion, and the Windows settings it has verbs for: volume,
     brightness, temporary desktop look, keep-awake, power. A setting it has no verb for (registry, services,
     firewall, default apps, scheduled tasks) is changed natively and is a shortcoming (§4).
   - **The exchange server** for every link between the owner's devices: Fast Media Sorter Share Manager for
     devices, schedules, files and clipboard; the agent client for commands on a remote device. Not a cloud drive,
     mail or a messenger. Test tooling (`adb`, the stage machine's ssh) and version control stay.
   - Boundary: processes and files stay FileDO's (`filedo query processes`, `filedo wait --pid`, `filedo hash` of a
     picture file); windows, controls and pixels are CyrFlip's. Input and screenshots for a check run on the stage
     machine ([TESTING_AND_QA.md](TESTING_AND_QA.md)), and the owner's PC is never locked, restarted or shut down
     without their word.
2. **Fallback with one-line reason.** When the program has no matching command, refuses, or is not running,
   finish the step with the usual tool and state which of those three applied in one line. Nothing is blocked and
   nothing waits for a fix.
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
| Read inside a zip | `filedo archive list <zip> --json`; `filedo archive extract <zip> --entry <path> --out <file> --json` | `.msix`, `.aab`, `.apk` too; names are case-sensitive |
| Text replacement | `filedo replace-text <file>.. (--old-file <f> --new-file <f> \| --pairs <json>) [--expect <N\|all>] [--dry-run] --json` | Preserves encoding, BOM and line endings; atomic all-or-nothing writes with count, shrink and binary guards |
| Encoding and line endings | `filedo text-info <path>.. [--only-mixed] [--only-issues] --json` | Read-only report of encoding, BOM, line endings, mixed EOLs and broken characters |
| Wait instead of sleep | `filedo wait <path> --exists\|--absent\|--stable\|--unlocked\|--contains <text> --timeout <dur> --json`; `filedo wait --pid <N> --timeout <dur> --json` | Mandatory `--timeout`; exit 0 met, 2 timed out with last state |
| System, CPU, process, drive and device facts | `filedo query system\|cpu\|processes [--name <exe>]\|drives\|devices [--class <name>] --json` | Live Windows facts without opening the FileDO window (`cpu` samples ~1.2 s) |
| A file's Git commits | `filedo query git [--limit <N>] --json -- <file>` | Recent local Git commits affecting one file, following renames (keep `--json` before `--`) |
| Backup / restore / sealed files / duplicates / read check | `filedo help` | Target-first, `fdsec`, `vd` and `query` families; every operation accepts `--json` (and `--events <file>` streams structured lines) |
| Backup schedule and journal | `FastMediaSorterCompanion.exe schedule list --json \| Out-String` (`schedule history`) | Pipe through `Out-String` in PowerShell (window executable drops stdout/exit code if unpiped); works with no manager running |
| Exchange state and clipboard | `FastMediaSorterCompanion.exe exchange status --json \| Out-String` (`clipboard send`) | Same pipe rule; read JSON payload; `clipboard send` requires the owner's switch |
| List, wait for, or read a window | `CyrFlip.exe window list\|wait\|read --json \| Out-String` | Exit 0 and one JSON line (window list, matched window, or texts and controls); run `CyrFlip.exe commands --json \| Out-String` to check `cliVersion` and available verbs |
| Picture of one window or control | `CyrFlip.exe screenshot window --window-pid <N>\|--window-title <t> [--covered] [--control <id>] --out <file> --json \| Out-String` | Exit 0 and image written at `--out`; `--covered` and `--control` require command set 1.8+ (`cliVersion`) |
| Full-screen picture | `CyrFlip.exe screenshot full --out <file> [--delay-ms <N>] --json \| Out-String` | Exit 0 and image written at `--out` |
| Keyboard layout facts and switch | `CyrFlip.exe layout current\|list\|switch --json \| Out-String` | Exit 0 and the layouts in JSON |
| Layout conversion and case flip | `CyrFlip.exe text convert\|flip-case --json \| Out-String` | Exit 0 and converted text in JSON |
| Press, fill and type in a window | `CyrFlip.exe control press\|choose\|tick\|set-text\|wait ..`; `input keys\|text\|click\|scroll\|drag ..` | `control` acts through UI Automation without moving the mouse; `input` sends real keys and clicks |
| Video of a window or region | `CyrFlip.exe record window\|region --seconds <n> ..` (`record start\|stop\|status`) | Silent MP4 or GIF |
| Picture work | `CyrFlip.exe picture compare\|info\|crop\|shrink\|sheet\|find-text\|annotate` | Reads or writes picture files |
| Windows settings | `CyrFlip.exe device volume-get\|volume-set\|brightness-set\|keep-awake`, `screen list\|look\|restore`, `cursor restore` | `screen look` is temporary (1-240 min); `device lock\|sleep\|restart\|shutdown` are power actions (§1) |
| Send to another device | `FastMediaSorterCompanion.exe exchange devices`, `file send --device <name> --file <path> [--wait]`, `clipboard send\|get` | Same pipe rule as the other Share Manager rows; sending needs the owner's switch |
| Remote devices | `fms-agent status\|devices\|commands [<device>]\|run <device> "<verb>" --args <json> [--out <file>] --json` (`node <agent-client>/cli.js ..`) | Works once enrolled with the owner's pairing code; also an MCP server (§5); recipes in §8 |

To see every registered product's commands and operation families across the portfolio, run
`tools/harness/portfolio/app-commands-list.ps1` (see the [app-commands](../skills/app-commands/SKILL.md) skill).

The shared machine-readable family table [own-programs-families.json](../tools/own-programs-families.json) is the
single source of truth for step families and the native patterns they replace, read by both
`hooks/nudge-own-programs.ps1` and `tools/count-own-programs.py`. A new owner program joins only through a canon
ticket; individual projects add no entries to it.

The installed build's own `commands --json` answer, not this page, is the command set of each program.

Operational traps discovered during script migration and live CLI use:
- **Probe `nohist` per operation:** pass it only where `commands --json` lists it in `options` (older builds exit 10).
- **Archive root:** `filedo backup <dir> to <zip>` packs the folder's contents at the root; `--include-root` keeps `<dir>/` on top.
- **CyrFlip is a window program:** read the exit code through `--result <file>` or `Start-Process -Wait -PassThru` (in PowerShell `& CyrFlip.exe <verb> --json | Out-String` also returns the line). Run `CyrFlip.exe commands --json | Out-String` to see which verbs the installed copy provides (`cliVersion`), just like `filedo commands --json`.
- **Never run bare `CyrFlip.exe` to probe:** launching it with no arguments starts the program itself (a tray icon on the owner's screen).
- **CyrFlip exit 12 (`switch-off`) and exit 2:** exit 12 means the owner's switch "let other programs ask CyrFlip .." on the General page is off - treat it as "refused" (§1 item 2), fall back with the one-line reason, and never turn the switch on (§1 item 3). Exit 2 means the running copy is older than the requested command.

## 3. What stays with other tools

Version control (`git`, `gh`), compilers and build tools, package managers, text search (`rg`, Grep/Glob),
web browsers, and low-level `adb` calls for tests stay as they are.

## 4. Recording gaps, errors, and friction

Every trouble or shortcoming gets a ticket on first sight (owner, 2026-12-16): a step an owner's program cannot do,
an unexpected exit code, malformed JSON, a process-vs-JSON `exitCode` mismatch, a missing command or flag, a
path/quoting trap, usability friction. Finish the step natively first or right after; never wait for the fix.

- Look for an open ticket in that product's queue (`filedo`, `cyrflip`, `fms-lite` for the Share Manager and the
  exchange client, `fms-web` for the agent client and the server) before filing. One exists: raise the count in the gap list and file nothing.
- A **defect** (regression, JSON or exit-code bug, such as `nohist` rejected) is a `Draft` bugfix ticket
  (`spec-draft.ps1 -Project <key>`) with the exact command, observed output and recommended fix.
- A **missing capability** is a descriptive specification parked for owner approval
  (`spec-draft.ps1 -Project <key> -AwaitApproval`), never a `Draft` that a robot may start.
- Record it in the shared gap list `~/.claude/memory/own-programs-gaps.md`, one table per program: step, count,
  fallback used, ticket/status.
- **CyrFlip "Wished command" column:** the CyrFlip table carries an extra column `Wished command`
  (`Step | Count | Fallback used | Wished command | Ticket / status`). Every fallback for a screen, window, input,
  picture or settings step names the command the agent would have used; this column is the standing agent survey
  read by CyrFlip consolidation.
- Not a shortcoming, so no ticket: a switch the owner left off (`switch-off`, exit 12), a program not installed or
  not running.

## 5. Every provider and MCP connection

The rule travels as one canonical block in `templates/agent-rules.md`, installed and checked across Claude
Code, Codex, Gemini/Antigravity, ZCode, Vibe, Copilot (CLI and VS Code) and Cline by
`tools/install-agent-rules.ps1` (`-Check` reports any missing or drifted agent).

Because every agent has a shell, the CLI commands in §2 work with zero provider lock-in. Providers that
support MCP can additionally connect the agent-client as a stdio MCP server once enrolled:

```json
{
  "mcpServers": {
    "fms-agent": {
      "command": "fms-agent",
      "args": ["mcp"]
    }
  }
}
```

## 6. Measuring compliance and reminders

- **Reminder hook:** `hooks/nudge-own-programs.ps1` reads [own-programs-families.json](../tools/own-programs-families.json)
  and emits a non-blocking one-line reminder on Bash calls matching a covered FileDO or CyrFlip family, or
  reaching another machine by `ssh`, `scp` or a PowerShell remote session (stage, lab and git hosts stay quiet).
  It never refuses a command (escape hatch: `SZA_HOOKS_OFF=1` or `SZA_NO_OWN_PROGRAMS_NUDGE=1`).
- **Count across agents and report to portfolio status:** run `python tools/count-own-programs.py --days 7`
  (or `--since YYYY-MM-DD`, `--placebo-split`, `--baseline <json>`, `--write-portfolio`, `--json`) to report
  own-program vs native calls across Claude Code, Codex, Gemini/Antigravity, Vibe, Copilot, Cline and ZCode
  transcripts by step kind, agent and project (including CyrFlip's UI and Windows-settings families). It tracks hard failure
  rate (`is_error`, separating FileDO exit 1/2 verdicts), median/p90 elapsed time per way, throwaway scripts,
  and how often covered native calls omit the one-line fallback reason of §1 item 2. With `--write-portfolio`
  it writes a dated `own-programs-adoption.json` snapshot in the portfolio root; `pq status` and `pq brief`
  read that dated snapshot (listing zero-adoption projects first) and never scan transcripts themselves.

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

## 8. Another of the owner's devices

A step on another PC or phone of the owner (by its exchange name, such as `SZAMEDIA`) goes through the exchange
server, never `ssh`, a remote shell or an ad-hoc copy script; test tooling for the stage machine and lab nodes stays.
The installed builds' `commands --json` (and `fms-agent commands <device>` for what a device accepts remotely) are
the command set; what exists today:

- **Share Manager** (`FastMediaSorterCompanion.exe .. --json | Out-String`): `exchange status|devices|ask|ask-cancel`,
  `file send|queue|cancel`, `share add|list|remove`, `clipboard send|get`, `schedule list|add|remove|run|history`
  and `schedule remote-places|remote-list|remote-save|remote-delete|remote-run|remote-history --device <name>`,
  `device status|volume-get|volume-set|media-control|lock|screen-off|keep-awake|brightness-set|notify|ring|screenshot|sleep|hibernate|power-cancel|restart|shutdown|exec`, `setup status`.
- **Viewer** (`FastMediaSorter_LITE.exe`, no window needed): `picture info|crop|resize|sheet|compare`,
  `resource list`, `page status|open`, `screenshot window`, the same `device` set above.
- **Agent client** (`fms-agent`, or its MCP server): `run <device> "<verb>" --args <json> [--out <file>]` asks a verb
  of the remote copy under the grants the owner set there; `devices` shows who is reachable and what is allowed.

Two recipes:

1. **Fetch a file (a program log) from `SZAMEDIA`.** `fms-agent devices --json`, then
   `fms-agent run SZAMEDIA "device exec" --args '{"command":"FastMediaSorterCompanion.exe file send --device <this PC> --file <path> --wait --json"}' --json`
   so the far side sends the file here end to end sealed; for a short text,
   `--args '{"command":"type <path>"}' --out <file>` answers it directly. `device exec` needs the owner's `runs-code`
   grant on that PC; its answer is cut at 65,536 bytes (`truncated: true`).
2. **Share a folder (`mp3`) on `SZAMEDIA` for all devices.** `fms-agent run SZAMEDIA "share add" --args '{"folder":"D:\\mp3"}' --json`;
   the PC asks its person once (remote confirm `device`), then `share list` there shows it published.

Errors and missing verbs follow §4, with two more destinations: a gap in a shared wire shape or verb set
(`APP-COMMANDS`, `REMOTE-CONTROL`, `DEVICE-EXCHANGE`) is also a contract proposal through the catalog, and a refusal
because a grant is missing is reported to the owner, never granted (§1 item 3). Known gaps: no direct remote
file-pull verb (`file send` acts only on local files) and the `device exec` answer cap. Phone-ask keeps §7.
