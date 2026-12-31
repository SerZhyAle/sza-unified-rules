# SZA harness - the development-process layer, shipped

The executable side of the rules: a ticket journal with closing gates, ticket leases, cross-session
domain locks, the agent chat, the change journal, the document registry, the batch queue runner, the
capability ledger and the command-alias generator. Exported from `FastMediaSorter_mob_v2` (S2402),
where it drove 2 389 tickets before it moved here.

## The one seam

Everything a project owns lives in `<project root>/.sza-profile.json`, read by `_profile.ps1`:
working-directory roots, the ticket-id and spec-file grammars, the status vocabulary, the lock domain
table with its path rules, the probe shape, the runner's model policy, the status -> command map, the
capability ledger's dimension, the site's locales, and the entry-point map used in printed hints.
A key the profile omits keeps the default in `_profile.ps1`, and those defaults are the canon's own
conventions - `PLAN/`, `temp/`, `dev/CHANGELOG.md`, the `SZA_` environment prefix.

The dev-log default follows `HARNESS-PROFILE` rule 2 and its 2026-10-17 amendment. Without an explicit
`paths.changelog`, ledger shape `2` uses the stamp's `ledgerFile` or `dev/CHANGELOG.md`; shapes `4` and
`none` disable the log. Shapes `1` and `3` keep a separate optional `dev/CHANGELOG.md`, never the
stamp's root changelog or structured inventory. An explicit path wins; an empty path disables the
writer and completion's dev-log check, which report `NOT APPLICABLE` and create no log. Invalid stamp
JSON is refused. A repository not using the harness is not bound merely because it has no profile.

`devlog/add_to_dev_log.ps1 -Redact` is the sanctioned single-row redaction verb when a historical
dev-log row needs a literal value scrubbed without hand-editing the file: it requires at least one
selector (`-Timestamp`, `-MatchTarget` or `-LineNumber`), a literal `-Find`, `-Replace` (defaulting to
`[redacted]`), and `-Reason`; refuses zero or ambiguous matches; appends
`[redacted yyyy-MM-dd: <reason>]` inline in the row's Description cell; supports `-DryRun`; shares the
writer's checkout mutex; and is covered by `tools/tests/devlog-redact.tests.ps1`.

Copy `templates/.sza-profile.json` to the project root and edit it. Nothing else is edited: a script
body carrying a project's path, prefix or vocabulary is a value the profile can no longer override,
which is what `assert-portable.ps1` refuses.

## Running it

Every script resolves the project root itself, in this order: `SZA_PROJECT_ROOT`, the first
`.sza-profile.json` above the current directory, the first one above the harness, then the first
`.git` above the current directory. So a call works from anywhere inside the project, and a project
that keeps its own thin entry points can point them here without passing a root.

    pwsh -NoProfile -File <harness>/spec_catalog/select.ps1 -Id S0001 -Format json
    pwsh -NoProfile -File <harness>/locks/enter-code-lock.ps1 -Files "src/a.kt" -Reason "ticket"
    pwsh -NoProfile -File <harness>/assert-portable.ps1        # the layer's own gate

A code lock is held by (session, `-Reason`): subagents of one session share the session id, so each names
its own reason and passes it back to `exit-code-lock.ps1 -Reason`. A release without it acts only while the
session holds its locks under one reason.

`SZA_PROFILE_PATH` points at an alternate profile file without touching the project's - for a test
harness or a migration.

## Day 0 of a new project

A project with nothing yet runs `scaffold/init-task-flow.ps1 -Root .` once: it creates the stores the ticket
tools write into, the queue file, `TICKET_TEMPLATE.md`, an **R0 launcher** (`r0.ps1`) rendered from the
project's profile, and the **forwarder** `tools/harness.ps1` - the project's one entry point here, resolved against
the newest installed plugin on every call (`pwsh -NoProfile -File tools/harness.ps1 spec_catalog/validate`; skip it
with `-NoForwarder` when the profile maps entry points of its own). Tickets are then created with `spec_catalog/capture-draft.ps1`, which writes the ledger row and
its spec file in one call - `insert.ps1 -Slug` alone writes the row and leaves the file for something else. The
launcher is standalone: it reads the ledger and the queue file and starts one fresh agent process per ticket, so
it keeps working on a machine that has no harness. The `task-flow-init` skill drives all of this with its
rehearsal; the rules are the `TASK-FLOW` contract in the shared catalog.

Run the canon gate for this project with `pwsh -NoProfile -File tools/harness.ps1 check-compliance`.
The same entry point accepts the gate options, including `-PrintDigest` and `-Json`.

## Release ledger

`releases/release-ledger.ps1` is the one writer of a repository's release ledger (the `RELEASE-LEDGER` contract,
canon [RELEASE_AND_DISTRIBUTION.md](../../rules/RELEASE_AND_DISTRIBUTION.md) §10): the last build of each package,
every publication event per channel, and the rendered `RELEASES.md`, in `paths.releasesDir` (`docs/releases`). Its
verbs and the build-script hook are in [releases/README.md](releases/README.md); `pq releases` and PQShell's
Releases tab read every registered repository's ledger.

## Device lease

`devices/device-lease.ps1` is the machine-wide lease on a test target - a phone, a watch, an emulator, a Windows PC/host, or a
browser profile (canon [TESTING_AND_QA.md](../../rules/TESTING_AND_QA.md) §4, skill `device-lease`). Two sessions share one adb
server, the same devices, test hosts and lab browser profiles whatever project each works in, so the lease store is
`<portfolio root>\devices` (`SZA_PORTFOLIO_ROOT`, else `%USERPROFILE%\.sza\portfolio`), outside every repository: a lease kept
under one repository's `temp/` is invisible to the project that collides with it. The key is a plain name - an adb serial, `avd:<name>` for an emulator, `node:<id>` for a PC/host, or `browser:<name>` for a browser
profile; `-NodeMap <path> -Node <id,...>` resolves named nodes from a local node map (`leaseKey`, `avd`, `adbSerial`, `browser`,
or `node:<id>`). Verbs `Claim` (all keys or none; `-Any` takes the first free one), `Release` (owner-checked; `-All` gives back
the session's own), `List`, `Status` (both filter when `-Id`/`-Node` is passed), `Sweep`, `Rest`; exit 0 done, 1 error, 3 claim lost, 4
release refused. An optional `-Holder <label>` (else `SZA_DEVICE_HOLDER`) splits one session: ownership is (session, holder),
so subagents with distinct labels neither share a claim nor release each other's. There is no queue: a lost claim means a different target or a deferred stage. Ownership and liveness come from
`locks/agent-lock.ps1` (the `Device` timings), so a lease is judged by its session, never by the clock alone.
`Release` first gives this PC's memory back (`devices/_device-rest.ps1`): it shuts the emulator down and saves the stage VM
named by `vm` in `stage.json`, unless `-KeepRunning`; `Rest` does it for a target nobody holds. A remote emulator is shut
down on its host, and the last one takes the host's adb server and the tunnel with it.
`pwsh -NoProfile -File tools/tests/device-lease.tests.ps1` checks it over a throwaway portfolio root.
FileDO keeps the same store (`DEVICE-LEASE`): when the installed `filedo` has the lease commands and its `devices.leasesDir`
is this store, the tool hands it claims, releases and sweeps, with the same answers
(`tools/tests/device-lease-filedo.tests.ps1`). `windows-host.ps1 sync-settings` writes that setting when it is absent. The portfolio queue
reads the leases (TASK-FLOW 0.41): an `emulator` ticket is not started while a live emulator lease (`avd:`/`emulator-`) is held,
and `pq status` lists all live leases; `tools/tests/portfolio-device-leases.tests.ps1` checks that side.

## What is deliberately not here

- **The test suites.** A `*.tests/Run-Tests.ps1` exercises the harness through one project's paths,
  statuses and fixtures, so it belongs to that project: run there it proves the shipped layer works
  for that repository, which is exactly what an adopting project's own suite proves for its own.
- **Platform gates.** Anything tied to a build system, a language or a device stays with the project
  that has one.
- **Command bodies.** `.claude/commands/*.md` are a product's pipeline, not a shared mechanism; the
  alias generator ships, the commands it aliases do not.

Portable reader regressions live outside the shipped harness: run
`pwsh -NoProfile -File tools/tests/contract-sync.tests.ps1` from the canon checkout. The suite generates
throwaway projects under `temp/S0008_contract-sync-implementation/`; it is not a catalog vector set or
proof that a cached plugin has received these changes.

The profile's optional `version` carrier and the stamp's optional `schemaVersion` are validated before
use, per the 2026-10-23 owned contract amendment. Absent carriers retain legacy wire 1.0. Unknown
MINOR additions remain readable; unsupported MAJOR values require updated tooling and refuse before
merge. Catalog reader artifacts are generated with `tools/tests/export-contract-vectors.ps1` and
replayed with `tools/tests/contract-reader.tests.ps1 -CatalogRoot <catalog>`.

## Portfolio queue

`portfolio/pq.ps1` runs one terminal worker over the registered repositories. State and logs live in
`SZA_PORTFOLIO_ROOT`, or `%USERPROFILE%\.sza\portfolio`. Register a repository with
`pwsh -NoProfile -File <harness>/portfolio/pq.ps1 register -Path <repository>`; it joins disabled. Review
`dry-run` and the repository's `r0 -DryRun`, then set `enabled: true` and an explicit `permissionMode`
in `repos.json` (per repository, or inherited from its top level). No permission mode is supplied by
default. `PORTFOLIO_QUEUE.md` sets the owner's order; `queue -Init -NoOpen` creates its first copy.

Run `start` in each worker terminal, up to `maxWorkers`. Each pass calls the repository runner for one
ticket with `-ModelPolicy shape`; the ticket's Complexity line chooses the model. A live repository
lock keeps workers apart unless its registration declares `concurrent: true`. A failed or unchanged
ticket is excluded until that worker ends. Usage-limit waits stay inside the existing runner.

`start -Drain` exits when no candidate remains (0 after a pass, 3 when none ran); `-MaxTickets N` caps
passes. Otherwise the worker waits for `pollSeconds` (60 by default), reading registry changes on each
round. `stop` ends workers after their current passes; `stop -Kill` also invokes the runner's stop
command and terminates pass process trees. A retained `STOP` is cleared on the next start after live
workers have exited. Ctrl+C terminates the worker and its pass tree.

`brief` prints a compact environment status for chat. `status` prints worker slots, today's UTC pass outcomes,
the next ticket and STOP; `log -Last 40`
prints recent events across writers in timestamp order. Both support `-Json`; `log` also accepts
`-Repo <key>` and `-Ev <name>`. One row per pass goes to the portfolio's `runs.jsonl`, alongside the
repository runner's own `runs-pq<slot>.jsonl`. Dispatcher code never writes ticket status directly.

Each pass has two optional ceilings under `runner.passCeiling`. The defaults are 45 minutes and,
at list price, USD 10 for a `light` or `medium` ticket and USD 15 for a `hard` one or one with no
level; `usd` may also be one number for every level. The cost ceiling applies to Claude launches
when the runner can read the transcript and price every model it used; the runner reads that cost
every 15 seconds and passes what is left of it to the Claude Code CLI as `--max-budget-usd`.
Other launches use elapsed time. Set a ceiling, a level or the entire object to `0` or `null` to
disable it. A reached ceiling ends the pass: the runner gives the child 60 seconds to exit, stops
its process tree, records `ceiling-hit`, writes no handoff marker and drops the ticket for the
rest of the run. Only a child's own context handoff relaunches the ticket with a fresh context,
up to twice per run, and the ceiling measures the minutes and the known cost of that whole chain.
A move to `Implemented`, `Verified`, `Archived` or a `Block*` status ends the relaunch sequence.

A check that outlives one tool call of the agent runs through `batch/long-run.ps1`: it starts the command detached
and each call waits up to 9 minutes, ending with exit 75 while the run goes on and with the command's own exit code
once it has finished (`long-run.ps1 -Help`). The run stays in the pass's job, so the end-of-pass sweep stops one the
pass left behind. While it is alive its minutes count neither against `runner.passCeiling.minutes` nor against the run
timeout, up to 180 minutes per launch (`batch/_long-run-allowance.ps1`), so a release preflight of about 100 minutes
reaches its verdict with no profile change; start it with a `-TimeoutMinutes` above its length, because the default is
40. The cost ceiling is unchanged and still ends the pass.

For canon lifecycle passes, the repository runner prepares the ticket context after reserving the
lease. The agent reads that context and records its change summary and file list for the runner.
The agent updates the ticket through the catalog tool, then the runner logs any status move and
releases the lease after the agent exits. Repository-specific pipelines keep their own workflow.

Every child the runner reserved a ticket for also gets `SZA_PASS_LEASE` (`<id>:<sessionId>`). The lease tool answers
that child as the reservation's holder for that one ticket, whatever agent id the child gave itself, and the runner
renews the reservation every 15 minutes while the child runs. Without it a child that followed a "set your own agent
id first" rule was refused its own pass's lease and the run counted as one that advanced nothing.

The runner starts every child below normal priority, so a robot's builds and tests never take the desk from the
owner's own work; the class is inherited by everything the child starts. `SZA_PASS_PRIORITY` names another
`ProcessPriorityClass` (`Normal` turns it off). `SZA_PASS_TEMP` gives the child its own `TEMP` and `TMP`, for a machine
that keeps build scratch on a volume the antivirus scans asynchronously (a Windows Dev Drive). Both are read from the
runner's environment first, then from the owner's user variables, so a worker started earlier still honours them.

On Windows the runner holds every child in a job object (`batch/_pass-processes.ps1`). One process of a pass can commit
at most `SZA_PASS_PROCESS_MEMORY_GB` (default 16, or half of the physical memory if that is less; `0` - no cap), and a
runner that is killed takes the pass's processes with it. When a pass ends, what it left running is named with its memory
and stopped. A Gradle, Kotlin, MSBuild or C# compiler daemon is stopped only while it and its children are idle; `adb`,
an emulator, a `pq` worker, the background queue
refresh and key agents are kept. `SZA_PASS_SWEEP=report` only names them, `off` skips the sweep.
Both variables are read the same way as the two above.

In a repository whose `.sza-profile.json` has an `android` block the runner starts the adb server before the
job takes the child, so the server is never a member, and prints its pid at pass start and end, marking a change.

`SZA_PQ_LEAN_PLUGINS=1`, set in the environment the runner starts from (off when unset), starts every child that goes
through the Claude Code CLI (providers `claude`, `claude-api`, `zai`) with `--settings <runs folder>/<ticket>.lean-settings.json`.
The overlay turns off every installed plugin but the canon's (the CLI's built-in ones are left alone), the skills the CLI
syncs from the owner's account except the browser tools' usage rules, and the chart skill, so the child does not re-read
their skill and tool lists on each request; measured 2026-12-17, that is about 7,000 tokens of a 65,000-token start. The
owner's own sessions never read the overlay, and the switch is independent of `SZA_PQ_TRIAL_CONTEXT`. A CLI whose `--help`
does not list `--settings`, a template that names its own `--settings`, or a CLI that cannot list its plugins leaves the
child as it was. Workers read the variable when they start.

Robot passes of one lane keep one system prompt, so the next pass reads it from the prompt cache: a Claude Code CLI child
gets `--exclude-dynamic-system-prompt-sections` when its `--help` lists it, and in a managed pass the ticket grade is
written to the pass's `preamble.txt` and the compile lock name stays in `SZA_PASS_COMPILE_LOCK`. On by default;
`SZA_PQ_STABLE_PREFIX=0` in the runner's environment restores the earlier arguments.

Above the prefetched ticket neighborhood, `preamble.txt` states the repository's compile gate (`commands.compileCheck`, or
`none declared` with the skip reason) and, for a child other than Claude Code, the `.claude/rules/*.md` files whose
`paths:` cover the prefetched files. These lines follow `SZA_PASS_NEIGHBORHOOD` like the block itself.

The operator steers two plain text files: `PORTFOLIO_QUEUE.md` in the portfolio root orders the projects
(`pq queue` opens it), and each repository's own `PLAN/RELEASE_QUEUE.md` orders its tickets
(`pq tickets <key>` opens it). The operator's instruction is [portfolio/README.md](portfolio/README.md).
`portfolio/install-shortcuts.ps1` puts a `PQ ...` shortcut for each everyday command, and one `PQ Tickets`
shortcut per registered repository, on the Desktop and in the canon working tree root (`-Remove` takes
them off).

`portfolio/spec-draft.ps1` is the mechanical half of the `spec-draft` skill: it captures a task into any
registered project and reports whether `pq` works that project (a hold, a disabled project or a missing
registration is reported, never undone).
`-Attach "<path;path>"` copies screenshots and logs into `<ticket>/attachments/` beside the spec and links them in
section 0, in every project; `spec_catalog/attachment-capture.ps1` holds the copy and the links for every capture path,
and writes the request text once even when a template carries a second `{{TEXT}}` token.
`pwsh -NoProfile -File tools/tests/spec-draft.tests.ps1` checks it over throwaway repositories.
`spec_catalog/list-fat-specs.ps1 -Root <repo> [-OverKB 40]` is the read-only list of spec files above a size, each with
its three biggest sections. `spec_catalog/check-spec-size.ps1`, a closing gate, refuses a new entry into
`Implemented`, `Verified` or `BlockNeedUserTest` of a spec above 40 KB that links no evidence log (TASK-FLOW 0.53).

`portfolio/app-commands-list.ps1` is the discovery half of the APP-COMMANDS contract (rule 20): it walks the registered
repositories and prints the commands of each one's manifests - `docs/cli-commands.json` for the main program and
`docs/cli-commands.<program>.json` for every other program that stays running (item R.1 of 0.2), listed as
`<key>/<program>` - with product, verb, summary, risk class and cold start, telling a repository with no manifest
(`NONE`), a manifest that does not parse (`INVALID`, with the reason, and none of its commands) and a registered folder
that is gone (`MISSING`) from one that parses (`OK`). It reads those files per repository and nothing else, writes
nothing, and an empty registry is an empty report with exit 0; `-Project <key|folder>` narrows it and `-Json` prints the
records. `pwsh -NoProfile -File tools/tests/app-commands-list.tests.ps1` checks it over throwaway repositories in about
two seconds.

`portfolio/quiz-list.ps1` is the mechanical half of the `spec-quiz` skill (`/spec-quiz`, `/sq`): it reads the ledgers
of the current project, a named one or every registered one and lists the tickets in `BlockQuestions` with their
reason notes, and for an id says what that id is in the current project and where else it waits (ids repeat across
projects). A `shared:` line names a question or owner action that several of them carry in the same words
(`tools/tests/quiz-shared.tests.ps1`). It writes nothing. `pwsh -NoProfile -File tools/tests/quiz-list.tests.ps1` checks it over throwaway
repositories in a few seconds.

`aliases/register-spec-commands.ps1` makes the spec commands answer to their bare and short names in a project: it
writes eight forwarders (`spec-quiz`/`sq`, `spec-draft`/`sd`, `spec-next`/`sn`, `spec-all`/`sa`) into the project's
`.claude/commands/`, each telling the model to invoke the matching `sza:` plugin skill with the same arguments. It
runs for the current project, `-Project <key|folder>`, or `-All` (every enabled registry project, minus `-Skip`).
A file it wrote carries `forwards_to:` and is rewritten when the table changes; a command file without that marker
is hand-written (FastMediaSorter_mob_v2's full pipelines) and is never touched. `-Check` writes nothing and exits 1
on a missing or stale file. `pwsh -NoProfile -File tools/tests/register-spec-commands.tests.ps1` checks it over
throwaway folders in a few seconds. A project added to the portfolio later gets its commands from one `-Project` run.

Check this flow with `pwsh -NoProfile -File tools/tests/smoke-portfolio-runner.ps1` from the canon root.
It uses throwaway repositories and fake children; it starts no agent.

## Android device testing

`devices/android-device.ps1` is the shared Android testing CLI for every Android repository in the portfolio
(`CANONR-0428`, `HARNESS-PROFILE` rule 20, skill `android-device`). Repositories declare their `packageId`,
`debugPackageId`, `modules`, `screens`, `state.dataStoreFiles`, `log.extraPatterns`, and `protectedSerials`
in `.sza-profile.json` under `android`, and invoke `tools/harness.ps1 devices/android-device <verb>`.

- **Every adb call is bounded:** 60 s by default, 300 s for `install`, `pull`, `push` and `logcat`
  (`SZA_ANDROID_ADB_TIMEOUT_MS`, `SZA_ANDROID_ADB_LONG_TIMEOUT_MS`). A call over its limit ends the verb with
  exit 7 and a reason naming the command and the limit; only the adb client is killed, never the server.
- **Emulator start:** `boot -Avd <name>` claims `avd:<name>`, starts the emulator detached on the AVD's own port (the
  map is `<portfolio root>/emulator-ports.json`), waits for boot completed and returns the serial; the lease stays held.
- **Emulator host (optional):** add the following member to the host in `<portfolio root>/stage.json` (`hosts` array).
  The first such entry wins. Use the same platform-tools version on both computers. The SDK and AVD paths belong to the host.
  ```json
  "emulator": { "sdk": "D:/Android/Sdk", "avdHome": "D:/Android/avd", "memoryMb": 1536, "cap": 2, "tunnelPort": 15037 }
  ```
  `boot -Avd <name> -Json` reports `data.host` and `data.adbServerPort`. An unreachable host, missing AVD or adb version
  mismatch gives a reason and a local start. `-LocalOnly` or `SZA_EMULATOR_HOST=local` requests a local start.
  An already running AVD stays where it is. Pass `data.serial` to every verb as usual. For direct calls use
  `adb -P <adbServerPort> -s <serial> shell getprop sys.boot_completed` or set `ANDROID_ADB_SERVER_PORT` for that Gradle
  process only. Release `data.leaseKey` in a `finally` block. The last remote release closes the tunnel and host adb server.
- **Step instead of pause:** action verbs (`start`, `tap`, `tap-id`, `tap-label`, `type`, `set-text`, `swipe`,
  `key`, `rotary`) wait until the screen changes and settles (with `-FixedPauseMs` only for never-resting
  screens) and return the updated node tree, optional screenshot (`-Shot`), and app logcat errors since the
  previous step.
- **Integrated leasing & protection:** mutating verbs claim the machine-wide lease via `devices/device-lease.ps1`,
  prefer connected physical devices over emulators, and refuse `wipe-data`/`uninstall` with exit `5` on protected
  device serials even with `-Yes`.
- **Full state restoration:** `state-begin` snapshots display size/density, font scale, rotation lock, system and
  app locales, night mode, and declared DataStore files; `push` tracks newly created test files; `state-check` /
  `restore` puts everything back and releases the run-owned lease.
- Fast stubbed suite: `pwsh -NoProfile -File tools/tests/android-device.tests.ps1`.

## Windows stage machine

`devices/windows-stage.ps1` runs Windows UI checks and screenshot captures in the desktop session of the stage
machine, so they never take the owner's desktop (`CANONR-0491`, [TESTING_AND_QA.md](../../rules/TESTING_AND_QA.md) §4,
skill `windows-stage`). The machine is named outside every repository, in `<portfolio root>\stage.json`. It pushes
files over SSH as files (never an encoded command line), starts the command in the signed-in console session through a
scheduled task, pulls the outputs back and takes the stage lease from `devices/device-lease.ps1` for the call. Verbs:
`check`, `up`, `setup`, `run`, `shot`, `release`; `-Help` carries the parameters and exit codes. `setup -Scale` sets
the display scale (the stage reboots), and with `vm` in `stage.json` a stage that is off is started by the tool
and saved again when its lease ends (`-Hold` keeps it awake between calls, `-KeepRunning` after them).
A pool entry with `"byNameOnly": true` (a machine with a person's live session) is never picked without `-Stage`.
Stubbed suites:
`pwsh -NoProfile -File tools/tests/windows-stage.tests.ps1` and `tools/tests/windows-stage-pool.tests.ps1`.

## Windows computers in real use

`devices/windows-host.ps1` works on the owner's Windows computers over SSH: `list`, `check`, `run`, `push`, `pull`;
`-Help` carries the parameters and exit codes ([OWN_PROGRAMS_FIRST.md](../../rules/OWN_PROGRAMS_FIRST.md) §8). They are the
`hosts` list of the same `<portfolio root>\stage.json`: `name`, `ssh`, `leaseKey`, `role`, `restart`, `readOnly`, `note`.
`windows-stage.ps1`, the queue and the panel read `stages` alone, so a host is never picked for a UI test, rescaled or
rebooted, and it adds nothing to the `stage` capacity. A script travels as a file, so the remote default shell does not matter.
Stubbed suite: `pwsh -NoProfile -File tools/tests/windows-host.tests.ps1`.

`check` also probes the effective `filedo.exe` build on each computer (PE `ProductVersion`, falling back to
`filedo version --json` for aliases without PE metadata) and compares it to the local build (`filedoOlder` in JSON,
`(older than local <build>)` in text). A missing or unknown build leaves readiness intact. To keep versions in step
without restarting a host or touching settings, history (`%LOCALAPPDATA%\FileDO`), or any Store package:

1. Claim the computer's lease (`windows-host.ps1 push`/`run` claims automatically; pass `-Hold` for a sequence and
   finish with `device-lease.ps1 -Verb Release -Id <leaseKey>`).
2. `windows-host.ps1 push -Name <computer> -Path <local filedo.exe> -To C:/Users/<user>/AppData/Local/Temp/filedo-update`
   (use a staging folder so an upload never half-writes the live executable).
3. On the computer, confirm the staged SHA256 matches the local file, confirm no `filedo` process holds the target,
   back up the current `filedo.exe` beside it, move the staged file into the existing CLI install folder, and remove
   the staging folder. Where a Store alias in `WindowsApps` precedes the CLI folder on the user `Path`, keep the Store
   package and prepend the dedicated per-user CLI folder ahead of `WindowsApps` in `HKCU\Environment` (preserving its
   `REG_EXPAND_SZ`/`REG_SZ` kind).
4. In a fresh session, run `windows-host.ps1 check -Name <computer>` (must match the local build with no drift) and
   pipe one MCP `initialize` plus one `tools/list` request into `ssh <computer> filedo mcp`, then release the lease.

## Temp lifecycle

`temp/clean-temp.ps1` implements the three-stage retention lifecycle for `paths.tempDir` (`REPO-LAYOUT` 0.13 rule 11,
`HARNESS-PROFILE` 0.28 rule 21): moves closed-ticket scratch (`Verified`, `Archived`, or absent from the ledger) and
items older than 7 days from the root and `investigations/`, `build/`, `scratch/` into `archive/<stamp>/`, compresses
archive directories older than 30 days into verified `.zip` archives, and deletes `.zip` archives older than 90 days.
Harness runtime directories, lock/queue files, and project `temp.protected*` declarations stay untouched. Fast fixture
suite: `pwsh -NoProfile -File tools/tests/temp-clean.tests.ps1`.

## Shared-library tools

`libraries/pack-gate.ps1` is the portable pre-pack gate for shared library packages (`LIBRARY-PACKAGE` 0.2). It
validates a single in-package manifest (`sza-library.json` at the root of `.nupkg`; per-module
`META-INF/sza-library/<group>_<artifact>.json` exact case matching `libraryId` at the `.jar` or `.aar` root zip entry,
never inside `classes.jar`, with backward compatibility for legacy `META-INF/sza-library.json` on existing archives),
optional `.nuspec` and `-Expected*` parity, version immutability against `-PublishedDir` and/or `-PublishedIndex`, and
catalog contract vector runs against `SZA_CONTRACTS_ROOT` (reporting contracts with no published vectors as `NO_VECTORS`
without counting them as passed; vectors are the files in a `vectors/` or `conformance/` folder, or a listed JSON file
that is called `(*-)vectors.json` or names the contract in `contract` and carries `check`). Exit `0` pass, `1` gate failure, `2` bad arguments or unreadable input. Fast fixture
suite: `pwsh -NoProfile -File tools/tests/library-pack-gate.tests.ps1`.

`libraries/version-lag.ps1` is the read-only portfolio version-lag report for shared libraries (NuGet `Sza.*` and
Maven `com.sza.*`). It compares each program's pinned version in the dependency ledger (`DEPENDENCY-LIBRARY` schema
`"1"`, enriching `directOrTransitive` from `projects/*.json` when present) against the newest published release from
`-PublishedIndex` (JSON/JSONL) and/or `-PublishedDir` (falling back honestly to `ledger-max` when no published source
covers a library), counts `releasesBehind` and runtime `shippedCallerCount`, and supports `-OlderThan` for the
"no shipped caller" condition of `rules/SHARED_LIBRARIES.md` section 6. Exit `0` report complete, `2` bad arguments or
unreadable input. Fast fixture suite: `pwsh -NoProfile -File tools/tests/library-version-lag.tests.ps1`.
