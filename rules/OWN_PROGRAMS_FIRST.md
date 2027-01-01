# Own programs first

Use the owner's own programs for work steps whenever they can do the job, across every agent and provider:
files are FileDO's, the screen and Windows are CyrFlip's, links between devices go through the exchange server.
A step they cannot do is done natively at once, and the shortcoming becomes a ticket in that program's queue.

## 1. Order of choice

1. **Owner's program first.** Prefer the installed release CLI of the owner's product over system commands,
   window automation or one-off scripts. Never run an in-development build for routine work in other projects.
   - **FileDO** for files, disks, archives, backups, disk index, history, system/administrator facts, and the power
     state of a computer (shut down, restart, sleep, hibernate, screen off, wake; §8 recipe 3).
   - **CyrFlip** for the screen, windows and pictures (pictures and video of them, reading and pressing controls,
     typing, picture work), keyboard layout and text conversion, and the Windows settings it has verbs for: volume,
     brightness, temporary desktop look, keep-awake, screen lock. A setting it has no verb for (registry, services,
     firewall, default apps) is changed natively and is a shortcoming (§4); scheduled tasks are FileDO's (§2).
   - **The exchange server** for every link between the owner's devices: Fast Media Sorter Share Manager for
     devices, schedules, files and clipboard; the agent client for commands on a remote device. Not a cloud drive,
     mail or a messenger. Test tooling (`adb`, the stage machine's ssh), development work on the owner's Windows
     computers over SSH (§8) and version control stay.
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
5. **Speed is not a condition; only equality is.** Owner order 2026-12-23: adoption does not wait for a speed gain.
   A slower FileDO answer stays on FileDO and gets a `filedo` ticket with command, timings, and output (§4).
   Only a wrong or materially different answer keeps the native tool (§3); the older "a slower step goes back" wording of `CANONR-0738` is withdrawn.

## 2. Quick command table

Short enough to read at session start. Grows as approved wishes ship.

Every FileDO operation accepts `--json` for one machine-readable answer line (verdict, exit code, reason, numbers;
never prompts). This table holds the everyday steps, not all of them: before a native command or a script for a step
that is not here, run `filedo commands --compact` once - every command of the installed build with its options, one line
each - then `filedo <command> --help`. MCP also has `checksum`, `file_info`, `replace_text`, `copy_batch`, `move_batch` (many
pairs, exact paths) and `background_run` (reads a call made with `background: true`). Traps: never run bare `filedo` (opens the FileDO window); a bare one-letter path is a drive for `list`,
`sizes`, `hash`, `text-info` and `wait` (`a` -> `A:\`), but a folder for `copy` and `compare` (write `.\a`).

| Step | Command | How to read the answer |
| --- | --- | --- |
| Copy a folder or file (including locked files) | `filedo copy <src> <dst> [replace] --json` | Exit 0 copied, 2 `KEPT` (without `replace`, differing files are never overwritten; `replace` moves overwritten versions to the Recycle Bin); copies a locked file via volume shadow copy (`shadowRead`, `CLI-EVENT-STREAM` 0.26 item AA) instead of an elevated shell; `--json` prints one result line |
| Strict folder or file comparison | `filedo compare <a> <b> --strict --by-hash --json` | Folders or single files; exit 0 identical, 1 differs, 2 could not verify; `--json` leaves no `compare_report_*.log` file |
| Checksums | `filedo hash <path> [--algo sha1\|md5] [--expect <hex> \| --write <file> \| --check <file>] --json` | Read-only SHA-256/SHA-1/MD5; exit 0 match or written, 1 differs (unlike `rehash`, never modifies files) |
| Disk index: file listing and folder sizes | MCP `list(path, name["src/**/*.{ts,tsx}"], gitignore?, type?, newer?, sort?, limit?)` (instead of Glob), `sizes`; `filedo list <dir> [--name <glob>] [--gitignore] [--newer <dur>] [--min-size <size>] [--sort size] [--limit <N>] [--exclude-hidden] [--links] --json`; `filedo sizes <dir> [--depth <N>] --json` | Service index (`CLI-EVENT-STREAM` 0.23 item V) or direct walk when stopped (`APP-COMMANDS` 0.13 item AM); replaces `du`, `Get-ChildItem -Recurse`, `dir /s`, `find -name` (§3) |
| History of processes, load and folders | `filedo query past processes\|load\|folders [--last <time>] [--from <time>] [--to <time>] [--name <exe>] [--text <part>] [--path <folder>] [--limit <n>] --json` | Recorded by the FileDO service (debts: `filedo:FILEDO-1054`, `filedo:FILEDO-1129`); nothing native stopped |
| Administrator questions (unelevated) | `filedo query events --log <name> [--source <name>] [--level <levels>] [--id <numbers>] [--last <time>] [--from <time>] [--to <time>] [--limit <n>] --json`; `filedo holders <file\|folder> [--max-files <N>] --json`; `filedo query processes [--name <exe>] [--pid <N>] [--details] --json` | Ordinary shell via FileDO service, replacing elevation (`APP-COMMANDS` 0.13 item AM; §3 exclusions stay refused) |
| Delete, move and undo | `filedo delete <target>.. --yes --json`; `filedo move <src>.. <dst> [--replace] [--exact] --yes --json`; `filedo undo [list \| <runId>] --json` | Moves to Windows Recycle Bin and returns `runId` for `filedo undo <runId>` |
| Read or append in a zip | MCP `read_archive(path, entry[])`; `filedo archive list\|test <zip> --json`; `filedo archive extract <zip> --entry <path> (--out <file>\|--text\|--base64) [--no-undo] --json`; `filedo archive add <zip> <file>.. [--create] --json` | `.msix`, `.aab`, `.apk` too; names are case-sensitive |
| Search text (instead of Grep, `rg`, `grep`, `Select-String`) | MCP `find_text(paths, pattern[], regex?, ignore-case?, multiline?, context?, before?, after?, name?, type?, gitignore?, exclude?, exclude-line?, files-only?, count?, only-matching?, max-matches?, offset?, max-line-chars?, compact?)`; `filedo find-text <path>.. --pattern <text>` takes the same options with `--` | Start with `compact: true` and `max-line-chars: 200`: each file once, hits as `line:column: text`. .NET regex. Git-ignored folders are searched too unless `gitignore: true`. `type` takes ripgrep names (`ts`, `py`, `ps1`, `md`); `count` gives numbers per file. Page by page: `offset: 0` with `max-matches` first, then the next `offset`; without `offset` a capped answer has no fixed order |
| Read part of a text (instead of `cat`, `sed -n`, `cut`, `grep -v`, `Get-Content`) | MCP `read_text(files=[{path, lines?}], head?, tail?, include-line?, exclude-line?, regex?, max-line-chars?, compact?)`; `filedo read-text` takes the same options | Many files or ranges in one call; the built-in `Read` stays for pictures, PDF and before `Edit` |
| Read, write or replace text | `filedo read-text <file>.. [--keep-eol] [--base64] [--only text\|lines] --json`; `filedo write-text <file> (--text <s>\|--stdin) [--replace\|--append] [--encoding <n>] [--bom] --json`; `filedo replace-text <file>.. (--old-file <f> --new-file <f> \| --pairs <json> \| --insert-after\|--insert-before\|--append \| --delete-lines <from>-<to> \| --plan <file\|->) [--expect <N\|all>] [--dry-run] --json` | Keeps encoding, BOM, EOLs; atomic writes, count/shrink/binary guards |
| Find a ticket, its blockers or what it waits for, all projects | `pqtickets search <words> [--project <key>] [--status <s>\|open]`, `chain <key>:<id>`, `now <key>:<id>`, `get <key>:<id>`, `[--json]` | Read-only, starts the store itself (10 s); no answer or no program: read the ledgers |
| Encoding and line endings | `filedo text-info <path>.. [--only-mixed] [--only-issues] --json` | Read-only report of encoding, BOM, line endings, mixed EOLs and broken characters |
| Wait instead of sleep | `filedo wait [<path>] (--exists\|--absent\|--stable\|--unlocked\|--contains <text> \| --pid <N> \| --name <program> \| --device <text> \| --port <host:port> \| --url <http(s)://..>) --timeout <dur> --json`; `filedo wait --for <dur> --json` | Mandatory `--timeout` (or `--for`); exit 0 met, 2 timed out with last state |
| Run commands with timeout, log and lock | `filedo run [--timeout <dur>] [--silence-timeout <dur>] [--log <path>] [--tail <N>] [--max-errors <N>] [--detach] [--lock <file>] --json -- <program> [args..]`; `filedo run status\|wait\|cancel\|list --json`; `filedo job run --place queue --queue <name> --json -- <cmd>` | Replaces timeout/log wrappers and `Start-Process`/`Start-Job` polling; passes child or limit failure into verdict (§9) |
| Stop or watch a process | `filedo process stop --pid <N> --name <exe> [--tree] [--force] [--dry-run] --json`; `filedo process watch (--pid <N>\|--name <exe>) [--tree] [--max-working-set <size>] [--max-handles <N>] [--duration <dur>] --json` | `process stop` exits 12 if protected or another user; `process watch` exits 0 within budget, 1 budget broken |
| Structured data (JSON/JSONL/XML/INI) | `filedo data validate\|get\|query\|append\|patch <file> .. --json` | Replaces `jq`, `ConvertFrom-Json`/`ConvertTo-Json` file scripts and `Add-Content` to JSONL; supports `--where`, `--sort`, `--retry-locked`, `--dry-run` |
| Exists, unblock, links, info, prune | `filedo exists <path>.. [--resolve] --json`; `filedo unblock <file\|mask>.. [--dry-run] --json`; `filedo link <new> <target> [--symlink\|--junction] --json`; `filedo <target> info [--hash] [--text] --json`; `filedo prune <folder> [--older <dur>] [--keep-newest <N>] [--apply] --json` | Replaces `Test-Path`, `Resolve-Path`, `Unblock-File`, `mklink`, `Get-AuthenticodeSignature` and `find -mtime -delete`; `prune` previews unless `--apply` |
| Dates, attributes, folders | `filedo touch <path>.. [--date <date>\|--from <file>] [--create] [--recurse] --json`; `filedo attrib <path>.. +r\|-r\|+h\|-h [--recurse] --json`; `filedo mkdir <path>.. --json` | Replaces `touch`, `.LastWriteTime =`, `attrib`; `filedo undo <runId>` puts the old values back |
| Mirror, verified move, parts, duplicates | `filedo mirror <src> <dst> [--no-prune] --yes --json`; `filedo offload <src> <dst> --yes --json`; `filedo split <file> [<folder>] --size <size> --json`; `filedo combine <first part> --json`; `filedo <folder> cd --json` | `mirror` replaces `robocopy /MIR` (extra files go to the Recycle Bin, an empty source is refused); `offload` recycles the source only after SHA-256 read-back; `cd` only reports duplicates |
| Scheduled tasks | `filedo task show <name> --json`; `filedo task register <name> (--daily <HH:mm> [--days <day>,..]\|--logon) [--replace] [--dry-run] --json -- <program> [args..]`; `filedo task remove <name> --yes --json` | Replaces `schtasks` and `Register-ScheduledTask`; undoable; the list is `query tasks` |
| USB and drive check | `filedo eject <drive> [--retry-locked <dur>] --json`; `filedo checkup <drive> [quick\|full] --json` | `eject` names the programs that hold the drive; `checkup` writes test files and answers one verdict |
| Many files or steps in one call | `filedo select <root> [<list filters>] --then <action> [args..] --json`; `filedo chain --step <cmd> [--as <name>] .. [--atomic] --json` | One process start instead of a loop; `--atomic` rolls back the reversible steps on a failure |
| System, process, OS, VM and registry | `filedo query system\|cpu\|memory\|processes\|drives\|devices\|firmware\|path\|env\|apps\|certificates\|registry\|services\|tasks\|vm --json`; `filedo vm start\|stop\|save\|restart\|resume <guest> [--wait <dur>] --json` | Live Windows facts (`cpu` ~1.2 s; `query registry` reads keys/values and skips raw hives, `filedo:FILEDO-1442`; `vm` exits 12 if switch off) |
| Shut down, restart, sleep, hibernate, screen, wake a computer | MCP `power(action, delay?, force?, reopen-apps?, wake-after?, mac?, yes?, host?)`; `filedo power status\|shutdown\|restart\|sleep\|hibernate\|screen-off\|screen-on\|wake\|cancel [--host <name>] [--delay <dur>] [--yes] --json` | Replaces `shutdown`, `Restart-Computer`, `Stop-Computer`. Exit 0 accepted, not finished; 10 `needs-confirmation`; 12 `switch-off` (the owner's switch), `users-signed-in` (only `force` goes on), `shutdown-pending` (`cancel` first). This PC only on the owner's word (§8 recipe 3) |
| Network, ports, DNS and downloads | `filedo query ports\|adapters\|dns\|neighbors .. --json`; `filedo ping <host> --json`; `filedo probe <host:port>.. --json`; `filedo fetch check\|get <url> [<dst>] [--sha256 <hex>] --json` | Replaces `netstat`/`Get-NetTCPConnection`, `ipconfig`/`Get-NetAdapter`, `nslookup`/`Resolve-DnsName`, `Test-NetConnection` and file downloads; exit 15 on network failure |
| File locks, folder watch and log tail | `filedo lock acquire\|status\|release <file> --json`; `filedo watch <dir> [--recursive] [--jsonl] --json`; `filedo tail <file> [--contains <text>] [--jsonl] --json` | Replaces lock files, `FileSystemWatcher`, `Get-Content -Wait`, `tail -f` |
| Capability probe and installed copies | `filedo can <command> [<option>..] --json`; `filedo copies --json` | Replaces `--help` probing and `where.exe filedo`; `can` exits 0 yes, 1 no, any other exit: read `commands --json` (`APP-COMMANDS` 0.14 item AN) |
| A file's Git commits | `filedo query git [--limit <N>] --json -- <file>` | Recent local Git commits affecting one file, following renames (keep `--json` before `--`) |
| Backup sets, restore, sealed files and duplicates | `filedo backup set <create\|add\|show\|plan\|run\|list\|map\|restore> .. --json`; `filedo help` | Named multi-folder backup/restore sets (`restore` exits 11 on missing drive), plus target-first, `fdsec`, `vd` and `query` families; every operation accepts `--json` |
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
| Windows settings | `CyrFlip.exe device volume-get\|volume-set\|brightness-set\|keep-awake`, `screen list\|look\|restore`, `cursor restore` | `screen look` is temporary (1-240 min); `device lock` only on the owner's word (§1); sleep, restart and shutdown are `filedo power` |
| Send to another device | `FastMediaSorterCompanion.exe exchange devices`, `file send --device <name> --file <path> [--wait]`, `clipboard send\|get` | Same pipe rule as the other Share Manager rows; sending needs the owner's switch |
| Remote devices | `fms-agent status\|devices\|commands [<device>]\|run <device> "<verb>" --args <json> [--out <file>] --json` (`node <agent-client>/cli.js ..`) | Works once enrolled with the owner's pairing code; also an MCP server (§5); recipes in §8 |
| Remote Windows files (SSH) | `filedo` MCP `host` / `from-host` / `to-host`; `filedo copy --to-host\|--from-host <name> <src> <dst> [replace] --json` | Stdio over system `ssh` (key sign-in, no listening port); synced by `windows-host.ps1 sync-settings`; `readOnly` enforced; MCP mutations and `power` lease-checked (§8) |
| Android files, logs and packages | `filedo copy --host adb:<serial> <src> <dst> [replace] --json`; `filedo android log --host adb:<serial> [--app <pkg>] [--limit <N>] --json`; `filedo android packages --host adb:<serial> [--name <text>\|--install <apk>] --json` | MCP `android_log`, `android_packages`, `copy(host="adb:<serial>")`; single-host only; shared-storage writes and `install -r` only; `android-device.ps1` falls back to `adb` (§8) |

To see every registered product's commands and operation families across the portfolio, run
`tools/harness/portfolio/app-commands-list.ps1` (see the [app-commands](../skills/app-commands/SKILL.md) skill).

The shared family table [own-programs-families.json](../tools/own-programs-families.json) is the
single source of truth for step families and the native patterns they replace, read by both
`hooks/nudge-own-programs.ps1` and `tools/count-own-programs.py`. A new owner program joins only through a canon
ticket; individual projects add no entries to it.

The installed build's own `commands --json` answer, not this page, is the command set of each program.

Operational traps discovered during script migration and live CLI use:
- **Resident helper stopped or absent:** `list` and `sizes` fall back transparently to FileDO's own walk. Helper-only commands (`query past`, unelevated `query events`/`holders`) return a refusal naming the missing helper rather than asking for administrator rights.
- **Probe `nohist` per operation:** pass it only where `commands --json` lists it in `options` (older builds exit 10).
- **Archive root:** `filedo backup <dir> to <zip>` packs the folder's contents at the root; `--include-root` keeps `<dir>/` on top.
- **CyrFlip is a window program:** read the exit code through `--result <file>` or `Start-Process -Wait -PassThru` (in PowerShell `& CyrFlip.exe <verb> --json | Out-String` also returns the line). Run `CyrFlip.exe commands --json | Out-String` to see which verbs the installed copy provides (`cliVersion`), just like `filedo commands --json`.
- **Never run bare `CyrFlip.exe` to probe:** launching it with no arguments starts the program itself (a tray icon on the owner's screen).
- **CyrFlip exit 12 (`switch-off`) and exit 2:** exit 12 means the owner's switch "let other programs ask CyrFlip .." on the General page is off - treat it as "refused" (§1 item 2), fall back with the one-line reason, and never turn the switch on (§1 item 3). Exit 2 means the running copy is older than the requested command.

## 3. What stays with other tools

Version control (`git`, `gh`), compilers and build tools, package managers, the built-in `Read`/`Edit`/`Write` tools,
web browsers, and low-level `adb` calls for tests stay as they are.

Two proven-unequal FileDO exceptions keep the native tool (never stopped by a guard; speed alone is not an exception, §1 item 5):

1. **The `Security` event log and raw registry hives:** refused by the FileDO service by design (`filedo query registry` reads ordinary registry keys and values, while raw hive files such as `SAM`, `SYSTEM`, `SOFTWARE`, `SECURITY`, `DEFAULT`, `NTUSER.DAT`, `UsrClass.dat` and `HKLM:`/`Registry::` provider walks stay native).
2. **Pipeline filters** over another program's output (`git log | Select-String`) stay native.

**Text search and listing are FileDO's** (owner, 2026-12-29). `~/.claude/settings.json` denies `Bash`, `Grep` and `Glob`
on the owner's PC, so a missing tool is intended, not a defect: use `find_text`, `read_text` and `list`. `Monitor` left
with `Bash`: wait with `filedo wait` or a background PowerShell command. Shell reads and searches (`cat`, `head`,
`tail`, `sed -n`, `grep`, `rg`, `findstr`, `Get-Content`, `Select-String`) are refused in guard mode.

## 4. Recording gaps, errors, and friction

Every trouble or shortcoming gets a ticket on first sight (owner, 2026-12-16): a step an owner's program cannot do,
a slower-than-native answer (owner, 2026-12-23, §1 item 5: include command, timing numbers and output; known slow
spots `filedo:FILEDO-1115`, `filedo:FILEDO-1108`, `filedo:FILEDO-1116`), an unexpected exit code, malformed JSON, a
process-vs-JSON `exitCode` mismatch, a missing command or flag, a path/quoting trap, usability friction. Finish the
step with FileDO when the answer is equal (or natively when unequal, §3); never wait for the fix.

- Look for an open ticket in that product's queue (`filedo`, `cyrflip`, `fms-lite` for the Share Manager and the
  exchange client, `fms-web` for the agent client and the server) before filing. One exists: raise the count in the gap list and file nothing.
- **Defects** (regression, JSON or exit-code bug, e.g. `nohist` refused) and **missing capabilities** (missing
  command, flag, or `--json`) go straight to `Draft` (`spec-draft.ps1 -Project <key>`) with command, output and fix -
  never `-AwaitApproval` unless crossing a safety/opt-in boundary or major scope.
- Record it in the shared gap list `~/.claude/memory/own-programs-gaps.md`, one table per program: step, count,
  fallback used, ticket/status.
- **No shell to run `spec-draft.ps1`:** file the ticket as a packet through the FileDO MCP function `write_text`
  (`create-parents: true`, `mode: create`). Write one file, `C:\GD\SZA\ticket-inbox\new\<packetId>\manifest.json`:

  ```json
  {
    "schemaVersion": 2,
    "payloadKind": "TICKET",
    "packetId": "<the folder name, [A-Za-z0-9_-], up to 64>",
    "createdAtEpochMs": 1798507690000,
    "senderDeviceName": "<agent> on <computer>",
    "fileNames": [],
    "totalSizeBytes": 0,
    "ttlSeconds": 604800,
    "files": [],
    "project": "<registry key: filedo, cyrflip, fms-lite, canon ..>",
    "text": "<what was observed, what is wanted, how to check>"
  }
  ```

  Then `wait` for `done\<packetId>\result.json`, which names the ticket; `failed\<packetId>\reason.json` names the
  refusal. A packet that names its `project` is also run once by the drain, so a request that needs the owner's
  decision first must say so in its text. Format: `tools/harness/portfolio/docs/INBOX-PACKET.md`.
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

In a shell, use the CLI commands of §2. With no working shell (absent, denied, or refused by a broken hook) the
agent goes on with the MCP functions at once. **When `run_script` is among them, leases, code locks and ticket status
go through it**: `run_script(action, args?)` starts one script of the list the owner approved, and `data.exitCode` is
the script's verdict. Renew and release a lease with the `-Handoff <path>` it printed, because the MCP server
may have no session id. The hooks judge the script as in a shell (`hooks/guard-filedo-mcp-script.ps1`). Without
the function, or with no action for the step, a lock, a lease, a ticket status, a build and a check stay undone and
are named in the report; the list and its switch are the owner's (§1 item 3).
An external program with literal arguments and no shell syntax goes to `run_program` (`run_chain` for several), the
PowerShell tool only for PowerShell itself; the switch is the owner's, and the hooks judge these calls as shell
commands. Providers that
support MCP can connect `filedo` (`filedo mcp`, stdio tool server with `--json` parity,
`APP-COMMANDS` 0.13 item AL; no listening port, same gates and redaction) and the enrolled agent-client as stdio MCP
servers. With `filedo` MCP tools in the session the order is MCP, CLI, native (§1 item 2):

```json
{
  "mcpServers": {
    "filedo": {
      "command": "filedo",
      "args": ["mcp"],
      "alwaysLoad": true
    },
    "fms-agent": {
      "command": "fms-agent",
      "args": ["mcp"]
    }
  }
}
```

`"alwaysLoad": true` makes Claude Code load `filedo` tools eagerly.

## 6. Measuring compliance and reminders

- **Reminder and guard hook:** `hooks/nudge-own-programs.ps1` reads [own-programs-families.json](../tools/own-programs-families.json)
  and runs across Claude Code (`Bash` and `PowerShell` matchers), Muse Code (`powershell` via `hooks/muse-tool-call.ps1`),
  and Antigravity (`toolCall` payloads), in both interactive sessions and robot passes (`_lean-plugins.ps1` keeps `sza@`
  enabled). By default it emits a non-blocking one-line reminder on covered FileDO, CyrFlip, or remote-device families
  (stage, lab and git hosts stay quiet; `SZA_NO_OWN_PROGRAMS_NUDGE=1` silences reminders). Guard mode is opt-in per
  project via `.sza-profile.json` (`"ownProgramsGuard": true`, resolved at the nearest profile above `cwd`, defaulting
  off for pilot rollout) or globally via `SZA_OWN_PROGRAMS_GUARD=1|on|true`. A family or `guardRule` declaring
  `"guardStage": "pilot"` (default `"enforced"`) refuses only when the guard is active and the nearest `.sza-profile.json`
  also sets `"ownProgramsGuardPilot": true`; elsewhere it stays an advisory reminder. In guard mode it exits `2`
  (Antigravity: JSON `deny`) on proven-equal guarded rules in `own-programs-families.json` (listing/sizes, event logs,
  process details, handles, copy, delete/move, in-place `sed`/`perl` and literal read-replace-write PowerShell/Python,
  shell file reading and searching, plus pilot rules), naming the matching FileDO replacement; other
  families still warn. When a matched `guardRule` declares `mcpHint` and `filedo` MCP is available (repo `.mcp.json`,
  `~/.claude.json`, `~/.gemini/antigravity/mcp_config.json`, or `SZA_PQ_TRIAL_CONTEXT=1` with `filedo` on `PATH`), the
  refusal names the MCP function first and the CLI second (`SZA_MCP_CONFIG_FILE` overrides the user config in tests).
  It skips `own-programs-families.json` exclusions, §3 items, `query past`, absent `filedo` on `PATH` (fast scan, not
  `Get-Command`), and valid fallback signals (`filedo .. || ..`, `SZA_OWN_PROGRAMS_FALLBACK=no-command|refused|not-running`,
  `# ..` matching `fallbackReasonPattern`; a bare marker is refused, and the refusal names no off switch). Off switches
  win over any profile: `SZA_HOOKS_OFF=1`, `SZA_OWN_PROGRAMS_GUARD=0|off|false`, or `SZA_NO_OWN_PROGRAMS_GUARD=1`.
- **Rolling a switch out:** the two guard switches are read from User scope when the hook's process has no value
  (a non-empty process value wins), so a running launcher needs no restart. Every other hook switch comes from the
  process environment only. A rollout of any hook switch is proven with a new session whose parent environment does
  not carry the variable: a command the switch governs must show the new verdict there.
- **Count across agents and report to portfolio status:** run `python tools/count-own-programs.py --days 7`
  (or `--since YYYY-MM-DD`, `--placebo-split`, `--baseline <json>`, `--write-portfolio`, `--json`) to report
  own-program vs native calls across Claude Code, Codex, Gemini/Antigravity, Vibe, Copilot, Cline and ZCode
  transcripts by step kind, agent and project (including CyrFlip's UI and Windows-settings families). It tracks hard failure
  rate (`is_error`, separating FileDO exit 1/2 verdicts), median/p90 elapsed time per way, throwaway scripts,
  how often covered native calls omit the one-line fallback reason of §1 item 2, and how many calls used the
  fallback marker (with a reason or bare). With `--write-portfolio`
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

**Development work on the owner's Windows computers goes over SSH** (owner order 2026-12-27): for file steps on
`W25`, `SZAMEDIA`, `HW11` and any other entry of `<portfolio root>\stage.json`, prefer FileDO MCP (`host`,
`from-host`, `to-host`) or `filedo` CLI (`--host`, `--to-host`, `--from-host`, plain stdio over system `ssh`, key
sign-in only, no listening port). Run `<plugin root>/tools/harness/devices/windows-host.ps1 sync-settings` to keep
`%LOCALAPPDATA%\FileDO\state\cli-settings.json` synced from `stage.json` (`hosts` and `stages`, bare-drive
`readOnly` roots normalized; empty optical drive caveat tracked in `filedo:FILEDO-1822`). Mutating remote FileDO MCP
calls are checked against `device-lease.ps1` and `owner-hold` by `hooks/guard-filedo-mcp-lease.ps1`. Keep
`windows-host.ps1` `list|check|sync-settings|run|push|pull -Name <computer>` for `run` (arbitrary PowerShell text),
`push`/`pull` (FileDO-backed with automatic `scp` fallback and a one-line stderr reason), device leases, and
restart refusal; read the `note` that `list` prints first. Never hand the owner commands to type there. Windows
and screenshots stay with `windows-stage.ps1` on the test pool.

**Android file, log and package steps** prefer FileDO MCP (`android_log`, `android_packages`, and `copy` with
`host="adb:<serial>"`) or `filedo` CLI (`filedo copy --host adb:<serial>`, `filedo android log --host adb:<serial>`,
`filedo android packages --host adb:<serial> [--name <text>|--install <apk>] --json`). Use single-host
`--host adb:<serial>` (FileDO refuses `--from-host`/`--to-host` on Android targets); mutations stay in shared
storage, `run-as:` is read-only, `android log` never clears unless `--clear` is set (default `limit` 200, max 5000),
and `--install` runs `adb install -r` only (never `-d`, uninstall, or clear data). `android-device.ps1` routes
`pull`, shared-storage `push`, `log` (`1..5000`), and `install` through FileDO with `adb` fallbacks and a one-line
reason (`run-as:`, `/data/local/tmp/`, `version-downgrade`, absent/older/disabled FileDO); low-level `adb` calls,
UI driving, and `state-begin`/`state-check` stay in `android-device.ps1`.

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

Three recipes:

1. **Fetch a file (a program log) from `SZAMEDIA`.** `fms-agent devices --json`, then
   `fms-agent run SZAMEDIA "device exec" --args '{"command":"FastMediaSorterCompanion.exe file send --device <this PC> --file <path> --wait --json"}' --json`
   so the far side sends the file here end to end sealed; for a short text,
   `--args '{"command":"type <path>"}' --out <file>` answers it directly. `device exec` needs the owner's `runs-code`
   grant on that PC; its answer is cut at 65,536 bytes (`truncated: true`).
2. **Share a folder (`mp3`) on `SZAMEDIA` for all devices.** `fms-agent run SZAMEDIA "share add" --args '{"folder":"D:\\mp3"}' --json`;
   the PC asks its person once (remote confirm `device`), then `share list` there shows it published.
3. **Restart a computer and go on** (`filedo power`, MCP `power`; the exchange `device restart|sleep|..` verbs serve a
   phone, or a PC reachable only through the exchange).
   1. Claim the device lease, then `power(action="status", host=X)`: `switchOn`, `sleep`, `hibernate`, `wakeTimers`.
      Exit 2 "does not support function" means an older FileDO there: update it, or use
      `windows-host.ps1 run -AllowRestart` with that reason.
   2. `power(action="restart", host=X, yes=true)`. Over SSH anyone at the screen is another session: `users-signed-in`
      changes nothing. Add `force=true` only on a machine you hold the lease of and whose open programs are yours -
      unsaved work there is lost. Without `force` a program with unsaved work can hold the restart, and then only the
      person at the screen ends it. `power(action="cancel", host=X)` stops it while it still waits.
   3. Wait for it to go, then to return: `filedo wait --host X --absent --timeout 3m --json`, then
      `filedo wait --host X --timeout 10m --json`. An answer that never stopped is the old session: compare the uptime
      in `windows-host.ps1 check -Name X`. A dropped connection is never retried by FileDO.
   - **Never** shut down, restart, put to sleep, hibernate or blank the owner's PC, or a computer a person is using
     (`HW11`), without the owner's word. On this PC the hooks refuse it; when the owner asked, run the shell form with
     their words at its end: `filedo power restart --yes --json # owner-word: <what the owner wrote>`.
   - Before `sleep` or `hibernate` of a remote computer name the way back: `wake-after`, or `wake` with its adapter
     address (`filedo query adapters` there), tried once. Otherwise somebody has to walk to it. `wake` gets no answer
     from the other side: prove it with `wait`.
   - `switch-off` is the owner's switch (§1 item 3): report it, never turn it on. `reopen-apps` signs the last user in
     again and reopens programs only when Windows is set to do so.

Errors and missing verbs follow §4, with two more destinations: a gap in a shared wire shape or verb set
(`APP-COMMANDS`, `REMOTE-CONTROL`, `DEVICE-EXCHANGE`) is also a contract proposal through the catalog, and a refusal
because a grant is missing is reported to the owner, never granted (§1 item 3). Known gaps: no direct remote
file-pull verb (`file send` acts only on local files) and the `device exec` answer cap. Phone-ask keeps §7.

## 9. Background and log calls

Every agent and script picks the FileDO call form by who waits for the result:

1. **Long step, nobody waits now** (external program, large-folder check, big copy, step batch):
   `filedo run --detach --json -- <program> [args..]`. Keep the returned run id and read the verdict later with
   `filedo run wait|status <id> --json`. Group dependent steps into one detached call
   (`filedo run --detach -- filedo chain ..`).
2. **Order matters** (multiple writers of one state file, copies to one disk):
   `filedo job run --place queue --queue <name> --json -- <FileDO command>`. Separate detached runs are parallel
   processes and promise no order, so an older state can land last.
3. **Build or test whose log must be kept:** one supervised call around the whole program,
   `filedo run --log <file> [--timeout <dur>] [--silence-timeout <dur>] -- <build>`. FileDO reads stdout/stderr and
   writes the log beside the build.
4. **Small write** (a log line, a ticket state): ordinary `filedo write-text` or `filedo data append` - as fast as
   `run --detach` and reports its error at once.
5. **Never one FileDO call per log line inside a loop:** collect lines and write them in one call; per-line detached
   or append spawns make a build slower, not faster - the gain is one call around a whole long program.
6. **Read the verdict before claiming done:** a detached start exiting `0` says only that the program started.
7. **Never detach without a wait** on a release gate, commit, publish step, or anything the next step depends on.
