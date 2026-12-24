# Agent-rules snippets

## Delegating stub, for `AGENTS.md`

Use this as the entire body of `AGENTS.md` in a repository whose core contract is `CLAUDE.md` (include the
second paragraph whenever `.claude/rules/` exists, `SZA-RULES09`). Author both `AGENTS.md` and `CLAUDE.md`
in plain terse English (never compressed "robo-English") and avoid repeating rules already delivered by
global agent rules or `rules/INVARIANTS.md`:

```markdown
Read CLAUDE.md in full; it is the authoritative agent contract and carries the canon pointer; the
stricter file wins. If you are not Claude Code, the canon plugin is not loaded: read
rules/INVARIANTS.md at https://github.com/SerZhyAle/sza-unified-rules first.

**Area rules.** The detail behind `CLAUDE.md` lives in `.claude/rules/*.md`. Only Claude Code loads those files by itself. Every other agent opens them by hand: each file starts with a `paths:` list, and before the first edit, review or command in a matching area you read the whole file. The table in `CLAUDE.md` names them.
```

## Area rules, for `AGENTS.md`

Add this where the repository has `.claude/rules/` files ([AI_USAGE.md](../rules/AI_USAGE.md) section 5):

> **Area rules.** The detail behind `CLAUDE.md` lives in `.claude/rules/*.md`. Only Claude Code loads those files by itself. Every other agent opens them by hand: each file starts with a `paths:` list, and before the first edit, review or command in a matching area you read the whole file. The table in `CLAUDE.md` names them.

## Global project rules (every repository)

Canonical section installed into user-level instruction files (`~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md`,
`~/.gemini/GEMINI.md`, `~/.zcode/AGENTS.md`, `~/.vibe/AGENTS.md`, `~/.copilot/copilot-instructions.md`,
VS Code Copilot `prompts/copilot_instruction.instructions.md`, Cline `Rules/sza-global-rules.md`, and
`~/.kimi-code/AGENTS.md`)
by `tools/install-agent-rules.ps1`:

<!-- sza-global-rules:start -->
## Project rules (every repository)

- The repository's agent contract is its root `CLAUDE.md`. Read it in full before the first change, even when your tool loads only `AGENTS.md` or `GEMINI.md`. When the repository's own `AGENTS.md` or `GEMINI.md` names a different contract for your tool, follow that file.
- Area rules live in `.claude/rules/*.md`. Only Claude Code loads them by itself. Each file starts with a `paths:` list: before the first edit, review or command in a matching area, read that whole file. The core file's table names them.
- Keep the always-loaded files small: new detail goes into the area rule file, never into `CLAUDE.md` or `AGENTS.md` (budget 20,000 characters, hard limit 40,000).

### Do not wait for the owner

Owner order 2026-12-16: where you can go on by yourself, go on.

- **Test devices are free to use:** STAGING/STAGING2, emulators, Windows Sandbox and connected phones, watches and tablets. Start, stop, reboot, install on them and re-run as often as needed, at any time (between releases too), without asking. Take the device lease first - it coordinates agents, so a busy target means another target or a later attempt, not a question to the owner. When the work on it ends, on the failure path too, release the lease and free the PC's memory: shut the emulator down (`adb -s <serial> emu kill`) and put the STAGING machine to sleep (Hyper-V `Save-VM`); the canon's `device-lease.ps1 -Verb Release` and `windows-stage.ps1 release` do both. Leave one running only while the owner or another session is using it. A device that holds the owner's own accounts or data is never wiped, cleared, signed out or uninstalled from without the owner's word.
- **Elevation is your own step:** UAC raises no prompt on the owner's PC. Run the step with `Start-Process pwsh -Verb RunAs -Wait` and have the elevated script write its result to a file. Needing administrator rights never parks a step and never becomes a command for the owner to run.
- **Stop for the owner only for:** a decision that is really theirs (product scope, or a genuine trade-off with no clearly dominant option), a one-way or outward step without their go, spending money, a secret, sign-in or consent screen you cannot complete, or a physical act no command can do. When one researched reversible option is clearly optimal (including routine `minSdk`, variant, default, or existing-config choices), take it silently and proceed (record `### Assumed` in a ticket) - never ask a rubber-stamp confirmation or offer weak filler alternatives. Everything else is yours: do it, do not ask "shall I continue?", do not hand the owner commands. While one item waits, finish everything that does not depend on it. File `/scen` UX/copy/ergonomics improvements and own-program CLI/capability gaps directly as `Draft` (never `-AwaitApproval`); reserve `-AwaitApproval` strictly for explicit owner-requested innovation-analysis specs or major product-scope additions/reversals.

### Own programs first

- Do a work step with the owner's own programs when they can do it. Prefer the installed release CLI over window automation or one-off scripts; migrate checked-in scripts only under tracked migration tickets with bootstrap/CI native fallbacks.
  - **Files are FileDO's:** `filedo` (with `--json`; probe `filedo commands --json` or `filedo can <cmd>` and pass `nohist` only where advertised) for copying, comparing, listing, folder sizes, checksums, deleting/moving/undoing, safe text replacement, encoding/line-ending checks, waiting instead of sleep, running commands with timeout/log/lock (`run`), process stop/watch, structured JSON/JSONL/XML/INI data (`data`), file locks/unblock/links/prune/info, system/CPU/memory/process/drive/device/path/env/apps/registry/services/tasks/git queries, network/ports/adapters/DNS/probe/fetch, folder watch/tail, disks, archives and backup sets (`backup set`). Four validated ways (2026-12-23): (1) **disk index** (`filedo sizes <dir> --json`, `filedo list <dir> --name <glob> --json`, `answeredBy: index` or direct walk when stopped) instead of `du`, `Get-ChildItem -Recurse`, `dir /s`, `find -name`; (2) **history** (`filedo query past processes|load|folders --json`, debts `filedo:FILEDO-1054`/`FILEDO-1129`, nothing native stopped); (3) **unelevated administrator questions** (`filedo query events --log <name>`, `filedo holders <path>`, `filedo query processes --details`, and `filedo copy` of a locked file via shadow copy) instead of an elevated shell; (4) **MCP stdio mode** (`filedo mcp`, `--json` parity, manifest debt `filedo:FILEDO-1118`) alongside `fms-agent mcp`.
  - **The screen and Windows are CyrFlip's:** `CyrFlip.exe` (piped through `Out-String` or `--result <file>`; `CyrFlip.exe commands --json` lists its verbs) for screen/window pictures and video, listing, waiting and reading windows and controls, pressing and typing, picture work, keyboard layout and text conversion, and the Windows settings it has verbs for (volume, brightness, temporary desktop look, keep-awake, power). Processes and files stay FileDO's.
  - **Links go through the exchange server:** Fast Media Sorter Share Manager (`FastMediaSorterCompanion.exe`, piped through `Out-String` in PowerShell) for devices, schedules and carrying anything to another of the owner's devices (`file send`, `clipboard send`/`get`); the enrolled agent-client (`fms-agent run <device> "<verb>" --args <json>`, or its MCP server) for commands on a remote device - fetching a file from another PC, sharing a folder there - instead of `ssh`, a remote shell or a copy script. Not a cloud drive, mail or a messenger.
- Whatever opens a window, injects input or takes a screenshot for a check - display-scaling checks included, every Windows application - runs on the stage machine (`windows-stage.ps1`, skill `windows-stage`). Start it, claim and release its lease, and use administrator rights inside it yourself, without asking. The owner's desktop only on their word. Never lock, restart or shut down the owner's PC without their word.
- For the quick command table, reading answers, traps and gap tracking, read `rules/OWN_PROGRAMS_FIRST.md` in the canon (or `C:/Users/serzh/.claude/memory/own-programs-first.md`).
- When the program has no matching command, refuses, or is not running, use the usual tool, state which of those three applied in one line, and never wait for a fix.
- **Every defect or shortcoming of these programs gets a ticket on first sight** (unexpected exit code, JSON or `exitCode` mismatch, missing command or flag, path/quoting trap, friction). Look for an open one in that product's queue (`filedo`, `cyrflip`, `fms-lite`, `fms-web` for the agent-client) first; else `spec-draft.ps1 -Project <key>` as a `Draft` for both defects and missing capabilities (never `-AwaitApproval` unless it crosses a safety/opt-in boundary or major product scope). Note it with the exact command and output in `~/.claude/memory/own-programs-gaps.md` (CyrFlip rows also fill `Wished command`). A switch the owner left off, or a program not installed or not running, is not a shortcoming: no ticket.
- Never turn on a permission, a grant or a command switch of these programs yourself. That is the owner's act.
- **Speed is not a condition; only equality is (2026-12-23):** move to and keep FileDO even when slower; file a `filedo` ticket with command, numbers and output (known slow spots `FILEDO-1115`, `FILEDO-1108`, `FILEDO-1116`; `CANONR-0738` §3.1 "a slower step goes back" is withdrawn). Only a wrong or materially different answer keeps the native tool. Five proven-unequal exceptions: names ending in a dot or space on FileDO's own walk (`FILEDO-1094`), sub-second modification times (`FILEDO-1106`), the `Security` event log and registry hives (refused by design), Hyper-V guest list (`FILEDO-1107`), and text search (`rg`, Grep).
- Version control, compilers, package tools, text search, browsers and `adb` for tests stay as they are.
<!-- sza-global-rules:end -->

## Product command line

When the repository has a `docs/cli-commands.json` or `docs/cli-commands.<program>.json` manifest,
copy this line into its authoritative agent-rules file, replacing `<executable>` with the product's
command name and naming each program where there is more than one:

> Product commands: read `docs/CLI.md` and run `<executable> commands --json` before driving the product's window or writing a one-off script.

A remote-only manifest takes no such line: a product with no command line keeps its remote verbs alone in
the same file (`REMOTE-CONTROL` rule 6), names no `exe` and marks every verb `remote`, so there is no guide
and no executable to point at.
