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
VS Code Copilot `prompts/copilot_instruction.instructions.md`, and Cline `Rules/sza-global-rules.md`)
by `tools/install-agent-rules.ps1`:

<!-- sza-global-rules:start -->
## Project rules (every repository)

- The repository's agent contract is its root `CLAUDE.md`. Read it in full before the first change, even when your tool loads only `AGENTS.md` or `GEMINI.md`. When the repository's own `AGENTS.md` or `GEMINI.md` names a different contract for your tool, follow that file.
- Area rules live in `.claude/rules/*.md`. Only Claude Code loads them by itself. Each file starts with a `paths:` list: before the first edit, review or command in a matching area, read that whole file. The core file's table names them.
- Keep the always-loaded files small: new detail goes into the area rule file, never into `CLAUDE.md` or `AGENTS.md` (budget 20,000 characters, hard limit 40,000).

### Own programs first

- Do a work step with the owner's own programs when they can do it: `filedo` (with `--json`; probe `filedo commands --json` once per process and pass `nohist` only where advertised) for copying, comparing, listing, folder sizes, checksums, deleting/moving/undoing, safe text replacement, encoding/line-ending checks, waiting instead of sleep, system/CPU/process/drive/device/git-file queries, disks, archives and backups; Fast Media Sorter Share Manager (`FastMediaSorterCompanion.exe`, piped through `Out-String` in PowerShell) for devices, the exchange and schedules; `CyrFlip.exe` (piped through `Out-String` or `--result <file>`; check `CyrFlip.exe commands --json` for `cliVersion`) for the screen, windows and pictures - screen/window pictures, listing/waiting/reading windows and controls, keyboard layout and text conversion (processes and files stay FileDO's; windows, controls and pixels are CyrFlip's); the enrolled agent-client (CLI or MCP) for remote devices. Prefer the installed release CLI over window automation or one-off scripts; migrate checked-in scripts only under tracked migration tickets with bootstrap/CI native fallbacks.
- For the quick command table, reading answers, traps and gap tracking, read `rules/OWN_PROGRAMS_FIRST.md` in the canon (or `C:/Users/serzh/.claude/memory/own-programs-first.md`).
- When the program has no matching command, refuses, or is not running, use the usual tool and state which of those three applied in one line. On any unexpected FileDO exit code, JSON parse or `exitCode` mismatch, missing flag, path/quoting trap, or friction, log the exact command and output in `~/.claude/memory/own-programs-gaps.md` with a concrete recommended fix (for CyrFlip screen/window/input/picture fallbacks, also fill the `Wished command` column); check for an open ticket and file via `spec-draft.ps1 -Project <key> -AwaitApproval` for repeated missing capabilities (3 or more times) or a bugfix `Draft` for CLI defects.
- Never turn on a permission, a grant or a command switch of these programs yourself. That is the owner's act.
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
