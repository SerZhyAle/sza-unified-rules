# pq - the portfolio queue, operator's guide

`pq` works the owner's queue across every registered repository. It asks the rank for the first ticket, runs that
repository's own runner (`run-spec-queue.ps1`) on that one ticket, writes what happened to a log, and ranks again. With
nothing to do it waits a minute and looks again. Working by hand in any repository stays exactly as it is: a ticket a
manual session holds is never taken, and `pq` writes nothing inside a repository tree.

You steer it with **two plain text files**. Everything else is a button.

## The two files

| | The project queue | The ticket queue |
| --- | --- | --- |
| File | `PORTFOLIO_QUEUE.md` in the portfolio root | `PLAN/RELEASE_QUEUE.md` of each repository (its profile's `paths.releaseQueue`) |
| Decides | which project, or which exact ticket, goes next | which ticket of that project goes next |
| Open it | shortcut **PQ Projects**, or `pq queue` | shortcut **PQ Tickets `<key>`**, or `pq tickets <key>` |
| Who writes it | you order it; catalog writes refresh ticket rows, and `pq pin`, `pq hold` and `pq release` change your order | you move lines; the repository's plan tool adds a row for each new ticket and keeps status and time current, and never reorders |

Each catalog mutation reconciles the project's ticket queue and then its rows in the portfolio queue, including
when the last open ticket leaves it. `Implemented`, `Verified` and `BlockNeedUserTest` move to the local ready
file and leave the active portfolio queue; reopening returns them. Other status changes refresh the displayed
status. Central capture writes the same local ledger and queue. Existing order, comments and holds are preserved.
If a refresh fails, the catalog remains authoritative and the command reports the repair:
`pwsh -NoProfile -File tools/harness/portfolio/pq.ps1 sync -Path <repository>`. `pq sync` reconciles all registered
projects. Missing or unreadable local queues are left untouched; registration alone does not enable a worker.

Edit, save, and the next rank reads the new order: no restart, and a worker that is waiting picks it up in its next look.
`PQ Dry-run` prints the order the loop would take, launches nothing, and is the way to check an edit.

The first ticket is found like this: walk the projects by their `rank` in the registry, the lowest first (the `#` column of
PQ Control Panel); for each project take its rows of the project queue in package and line order - a row naming a repository
asks that repository's own ticket queue for its head, a row naming a ticket takes exactly that ticket - or, when the file
does not mention the project, its own head. No package outranks another project.

### The project queue

```
# comments and blank lines are yours and are kept
1                       # a package: a line of only digits; 1 is first
fms-a                   # a project: its own head ticket (a ticket queue decides which)
fms-web:S0028           # one named ticket, and nothing else of that project
2
tourist-mob:*           # the same as a bare key, spelled out
--                      # the unscheduled package: after every numbered one
epub-2-html

hold                    # nothing below this line is touched by a robot
fms-lite-docs
fms-web:S0030           # a held ticket is skipped, the project's next one is taken
```

| Element | Rule |
| --- | --- |
| package heading | a line of only digits, or `--`; the rows below it belong to it |
| `hold` heading | a line of only the word `hold`; every row below it is out of reach of every robot until the row is removed; only `pq start -Ticket <key>:<id>` of that exact ticket (or of a ticket of a held project) passes it, and removes nothing |
| row | `<key>`, `<key>:*` or `<key>:<id>`; the key is the one `pq list` prints; anything after the key is a comment |
| order | projects by registry `rank`; inside one project, numbered packages ascending, then `--`; inside a package, line order |
| a repository named only by `<key>:<id>` rows | offers those named tickets; synchronization adds every other locally queued ticket right after that project's last row |
| a repository the file does not mention | still worked when it is enabled, at its place by `rank`, from its own head; put it under `hold` to keep it out |
| a bad row | an unknown key or ticket is reported by `PQ Doctor` and skipped; it never stops the queue |

### The ticket queue

Each repository keeps its own ticket queue file, the same shape in every repository. It says which package a ticket
ships in, its status and when that last changed:

```
current-next-release: 1

ticket                                                         changed         status
1
S0002_sandbox-two                                              26-10-28 10:20  Draft
S0001_pq-first-run                                             26-10-28 10:09  In Progress
--
S0003_sandbox-three                                            26-10-28 10:20  Draft
```

A bare number opens a package, `--` is work not yet scheduled, a row is the ticket. A row's id is read through the
shipped `S####`, `T####` and `XX-####` shapes plus the project's own `grammar.ticketIdPattern` (S0149); an id of any
other shape makes the whole file unreadable to `pq sync`. The status and time columns are kept
current by the repository's tools. For a registered project the order of work is not read from this file: the robots, `/sn`
and the `r1`-`r3` launchers all take that project's `<key>:<id>` lines of `PORTFOLIO_QUEUE.md` in line order, and the line
order here decides only among tickets that file does not name. In a project that is not registered, moving a line here is
the whole edit.

For a registered project, `release-queue.ps1 -Validate` warns when it finds the old work-order header or section
comments suggesting an order. Use the portfolio queue for the order of its named tickets and `Blocker:` tokens for
prerequisites. These warnings do not change the drift verdict or edit the plan.

### What to do with the two files

| You want | Edit |
| --- | --- |
| the projects in a set order | set the order with `pq rank` (or **Move up** / **Move down** on a project in PQ Control Panel); the runner follows it at its next rank, `pq arrange` (**Queue**, **Sort** on the Dashboard) only lines the file up for reading |
| a project to go before another | move it up with `pq rank` or **Move up** |
| a project paused | move its line under `hold` (`pq hold <key>`); `pq release <key>` takes it out again |
| one ticket done next in its project | `pq pin <key>:<id>`, or a `<key>:<id>` line at the top of that project's rows; to make it next in the whole portfolio, its project must also be first in the project order (under `pq order list` the pin alone does it) |
| one order of work across projects, blockers first | `pq order list` (below) |
| exactly one ticket of a project and nothing else | put its other ticket rows under `hold` and do not add a bare project row |
| one ticket never taken | its `<key>:<id>` line under `hold` |
| the tickets of a project in another order | move that project's `<key>:<id>` lines in `PORTFOLIO_QUEUE.md` (**Queue**, **Open queue file** on the Dashboard); the robots, `/sn` and the `r1`-`r3` launchers all follow that line order |
| a ticket that must never run unattended | a one-way step (publication, release, store upload) belongs under `hold`, or in a project that is not enabled |

`pq release` only removes the row from under `hold`: it does not return it to its old package, and the project then
ranks as unlisted until you put its line back by hand.

### The project order and `pq arrange`

The priority of a project is its `rank` in the registry: lower goes first, equal ranks keep the order in which the
projects were registered.

```powershell
pq rank                                    # the project order, first to last
pq rank -Order streams-mob,fms-web         # these first, in this order, every other project after them
pq rank fms-web -Rank 15                   # one project's rank
pq arrange                                 # line PORTFOLIO_QUEUE.md up by that order
```

`-Order` writes ranks 10, 20, 30, .. for the whole list, so there is room to slot a project in later with `-Rank`.
`pq arrange` rewrites everything above `hold` in the order of work: one package `1`, then the projects in the order
of the panel, each project's rows together in the order the runner takes them (its packages ascending, then `--`,
then line order), a blank line between two projects. Comment-only lines follow the rows; the lines above the first
package and everything under `hold` are not touched. The runner's order is the same before and after: the order
between projects is the `rank`, never the position of a line, and the order inside a project is kept. `pq queue`
(**Open queue file** in the panel) arranges the file every time it opens it, and the sync adds a new ticket right after the
last row of its project, so the file and the project list read the same; after a move
press **Sort** or open the file again.

### One list across projects - `pq order list`

By default (`pq order rank`) the robots walk the projects in `rank` order and the file orders tickets only inside a
project. `pq order list` (TASK-FLOW 0.68 section 44) makes the file itself the order of work across projects:

```powershell
pq order                                   # print rank or list
pq order list                              # the file's rows across projects, top to bottom; arranges the file once
pq order rank                              # back to the project order; the file stays as it stands
```

- **The walk.** The robots read the rows above `hold` from the top: a `<key>:<id>` row offers that ticket, a bare
  `<key>` row the project's own next ticket at the place of its last ticket row, and a project the file does not name
  comes after every row. A held, frozen (stopped), disabled or occupied project is passed over with its rows, as before.
  A worker takes the first row it may work whose project has a free worker; the registry's `fill` is not read.
- **The arrangement - one list, not project blocks.** `pq arrange`, `pq order list`, `pq rank`, **Open Portfolio
  Queue**, `pq pin`, and a sync that adds a row, parks one as `BlockByOtherTask`, or adds/updates an active red
  night-check fix ticket sort the file into four bands, a
  blank line between them: rows marked `# pin` (what `pq pin` writes) with everything they wait on, each blocker
  directly above the row that waits (TASK-FLOW 0.84); blockers that wait on nothing, the heaviest first ("frees N"), from every project; tickets
  ready to work, by project rank, a project's release rows after its other ready rows; tickets that wait (an unreleased
  blocker, or `BlockQuestions` / `BlockExternal`), by project rank. An open, unblocked, non-pinned red night-check fix
  ticket automatically sorts first in its project - directly ahead of its project's heaviest non-pinned band 1 blocker
  (when one exists) or first among its project's ready rows, without displacing `# pin` rows, its own blockers, or
  heavier/higher-ranked other projects (TASK-FLOW 0.94). Never a ticket above one it waits on; equal rows
  keep your order, so arranging an arranged file changes nothing; a dependency cycle is left as found and named, and
  `hold` is not touched. The blockers are the `Blocker:` tokens and `**Depends on:**` lines the picker reads, judged by
  the same release test.
- **Robot-filed Drafts are not held to the next day.** Under `list` the daily `robotDraftCap` only counts and tells:
  a robot-filed Draft past it is walked at its row like any other (under `rank` it still waits for the day to end).
- **Pins from before 0.68.** A row `pq pin` moved up before the marker existed carries no `# pin` and is arranged like
  any other row: pin it again (`pq pin <key>:<id>`) before `pq order list`.
- **What you see.** `pq dry-run` prints `order=`; its `-Json` carries `walk` (every row with what became of it) and
  `deps` (the blockers and the weights); the **Queue** tab of PQ Control Panel shows that walk.

Switching is your call: no tool switches it by itself.

### Finishing a release before new epics - `pq finish`

`pq finish` shares each repository's `<specsDir>/release-prep.json` state (`TASK-FLOW` 0.87 section 62). Nothing turns it
on automatically: only your explicit command starts it, and a published release closes it (`ship-package.ps1`).

```powershell
pq finish                                  # list finishing repositories, remaining release chain and held new epics
pq finish <repo> [-Phase <p>] [-Note <t>]  # open finishing mode (default phase: runs)
pq finish <repo> -Lift [-Note <t>]         # lift finishing mode at any moment
```

While a repository is in finishing mode:

- Eligible tickets are ordered: release chain (release tickets, `**Stage:** release-prep` and allowed
  `release-prep-docs` tickets, and their transitive unreleased blockers), defects, owner tickets, then the rest.
- Unstarted (`Draft`, `Approved`, `Tactical`) new epics that are neither in the release chain, defects, nor active
  blockers are held as `finishing-new-epic`; explicit `# pin` or `pq start -Ticket <repo>:<id>` overrides the hold.
- Defects, blockers and ordinary owner tickets continue to run (preserving the standing 2026-11-25 order), and other
  repositories are unaffected.

## The shortcuts

`install-shortcuts.ps1` in this folder writes one shortcut per command, into the Desktop **and** into the root of the canon
working tree (the root copies are ignored by git). Each opens a PowerShell 7 window that stays open.

```powershell
pwsh -NoProfile -File tools/harness/portfolio/install-shortcuts.ps1            # create or refresh, Desktop and root
pwsh -NoProfile -File tools/harness/portfolio/install-shortcuts.ps1 -Where Desktop   # or -Where Root
pwsh -NoProfile -File tools/harness/portfolio/install-shortcuts.ps1 -DryRun    # show, write nothing
pwsh -NoProfile -File tools/harness/portfolio/install-shortcuts.ps1 -Remove    # take them off
```

Run it from the canon working tree, not from the plugin cache: the shortcuts point at the `pq.ps1` beside the script, and
the cache path changes with every plugin version. Run it again after a repository is registered or removed: it adds the
`PQ Tickets` shortcut of the new one and drops the one of a repository that is gone. A file of the same name that is not one
of ours is left alone.

So the robots run the harness of the canon working tree, saved edits included, while an attended session in any
repository runs the newest installed plugin copy through its `tools/harness.ps1`. A pass is given one of the two:
`pq` starts every pass with `SZA_HARNESS_ROOT` set to its own `tools/harness`, which the forwarder and the spec-all
skill read before the plugin cache, so the agent's ledger and lease calls run the copy the worker and its runner
run. `pq doctor` prints one `harness` line with both folders: `PASS` when it is one copy or the scripts are the
same, `NOTE` with the count of differing scripts otherwise - the normal state between a harness edit and the next
deploy. The variable is set for the pass only: in the user environment a folder without `.sza-profile.json` would
resolve the canon as its project root.

| Shortcut | Runs | Use it to |
| --- | --- | --- |
| PQ Projects | `pq queue` | edit the order of the projects - file one |
| PQ Tickets `<key>` | `pq tickets <key>` | edit the order of that project's tickets - file two; one shortcut per registered repository |
| PQ Dry-run | `pq dry-run` | see the order the loop would take after your edit; launches nothing |
| PQ Start | `pq start` | run one worker; it waits when nothing is ranked |
| PQ Start 1 ticket | `pq start -MaxTickets 1` | do exactly one pass and stop - the attended first run |
| PQ Start Drain | `pq start -Drain` | work until nothing is ranked, then end |
| PQ Status | `pq status` | see workers (including `pinned=<key> [pinned|general fallback|idle]` or `[strict, pinned|strict, idle]` for `-Repo` workers), today's (local-day) passes, what waits for you, whether `STOP` is set, a `Held:` line naming each held project with the same `hold=` as `pq list`, a `Frozen:` line naming each enabled project whose own queue stop file exists, a `Disabled:` line naming each project with `enabled` false, the same `closed without a build:` line as `pq brief` when a project is at 10 or more; `pq status -Next` also runs the rank and prints the next ticket |
| PQ Log | `pq log -Last 60` | read the last 60 events across all writers |
| PQ Stop | `pq stop` | let every worker finish the pass it is on, then end |
| PQ Stop Kill | `pq stop -Kill` | end now: runner children are terminated and the ticket in flight is abandoned |
| PQ Pause | `pq pause` | no worker launches a new pass until PQ Resume |
| PQ Resume | `pq resume` | undo PQ Pause |
| PQ Report | `pq report` | the last seven days in numbers, with the open findings |
| PQ Doctor | `pq doctor` | check the enabled repositories and the queue file, running per-repository `validate.ps1` children with bounded parallelism (up to 4 at once) and streaming each repository's lines as it finishes; `WARN stamp - stale since <version>` when a stamps digest is not the canons (a digest that cannot be compared warns too), `WARN trust` when a repository with `.claude/settings.json` or `.claude/hooks` has no accepted trust under its exact `~/.claude.json` key (upper-case drive, forward slashes); `WARN blockers` for each unreleased blocker under `hold` or in a disabled project |
| PQ Repos | `pq list` | list the registered repositories; `hold=` is `true` (the registry flag), `queue` (a whole-project row under `hold` in `PORTFOLIO_QUEUE.md`), `true+queue` (both) or `false` |
| PQ Guide | - | open this file |

The same commands from a console: `pwsh -NoProfile -File tools/harness/portfolio/pq.ps1 <verb>`; `pq` is a script, not a
command on the path.

Several workers are several `PQ Start` windows (up to `maxWorkers` in the registry). Each takes the first free slot; a
repository is worked by one worker at a time unless its registration says `concurrent`.

**A worker restarts itself when its own code changes.** `pq start` with no `-Ticket` and no `-MaxTickets` runs the worker in
a child process of the window it was launched from. When `pq.ps1` or `lib/*.ps1` is written during a run (a robot pass on a
pq ticket does exactly that) and the files still parse, the child ends after the pass it is on with `run.codeChanged` and
**exit 75**, and the window starts a new child (`pq worker restart requested (code changed or age/memory recycle) - starting a fresh worker`). It does
that on 75 and on no other code, so `pq stop`, a reached ceiling and an error end the window instead of undoing the stop. It
holds for every way of launching - `PQ Start`, the panel's Start and Start on this project, a terminal - and needs no panel
rebuild. A run with a ceiling (`-MaxTickets`, `-Ticket`) is not supervised and never ends for a code change; it keeps the
code it loaded. A worker started before this arrived still ends on a code change with exit 0, and stays ended.

**Bounded age and memory recycle (`workerRecycle`).** The same open-ended supervised worker also checks the optional
top-level `workerRecycle` object in `repos.json` between passes (never during a pass, with no pending `STOP`, worker stop,
or active drain carry): `maxAgeHours` (default `6`) and `maxMemoryMb` (default `1024`). Either limit accepts any
non-negative number; `0` disables that limit, and setting both to `0` disables automatic recycle. When an enabled limit is
reached, the worker emits `run.recycle` (`reason`: `age`, `memory`, or `both`) and exits with the same **exit 75**. The
supervisor starts a fresh child with `SZA_PQ_RESTARTED=1`, so standing `STOP` files are kept, dropped tickets carry over
via `Get-PqCarriedDrops`, no ticket leases or repository locks are held between passes, and occupancy and queue position
survive from disk. Bounded runs (`-MaxTickets`, `-Ticket`) and unsupervised runs never recycle.

## PQ Control Panel

PQ Control Panel is `PQShellModern.exe` (`gui/modern/`, .NET 10 WPF), one window over the same commands. It reads the
files of the portfolio root (workers, the last passes, `STOP`, `PAUSE`, the projects, the queue file) on a timer and runs
every change of the queue and the workers through `pq.ps1`; its own layout and settings are in `modern-ui-state.json`.
Closing or minimizing the window hides it in the notification area, because the panel also answers the phone app; the
menu of the icon opens any page, pauses, resumes, stops or aborts the workers, and exits the program.

| Page | Does |
| --- | --- |
| **Dashboard** | the everyday screen: the worker commands, the steering row, the tabs **Projects**, **Queue** and **Releases**, the live workers, the last passes and the command log |
| **Project Workspace** | the registered projects with queue depth and holds; on a row: **Hold project** / **Release project**, **Move up** / **Move down** (the project order), **Stop project**, **Open folder**, **Open ticket queue**, **Open in VS Code**, **Chat with local models**, **Inspect Code Changes**, **Inspect Safety-Net** |
| **Ticket Flow** | queued, active, held and recently finished tickets of all projects on one board |
| **Ticket Workbench** | read and edit open tickets, attach evidence, see the pass history, in tabs or separate windows |
| **Worker Observatory** | live worker slots, their tickets, heartbeats, stop states and transcript |
| **Terminal Deck** | terminal sessions in tabs and split panes; a session that waits for input raises a notification |
| **Inbox & Quiz** | everything that waits for you: approvals, questions, owner actions, device tests, external and stalled tickets |
| **Dependency Graph** | blocker chains across projects, held blockers, cycles and chain roots |
| **Releases** | every project's release ledger by channel, unbuilt tickets, release preparation, build delivery to the phone |
| **Health Hub** | provider pools, usage limits, holds and health checks |
| **Lab Manager** | phones, emulators and Windows stages with their leases and screenshots |
| **Code Changes** | live code differences of a project, the state of its safety copies, recovery from a copy |
| **Telemetry** | pass trends, costs, model routes, audits, agent chat |

| Dashboard command | Does |
| --- | --- |
| **Start worker**, **Start..** | `pq start`; the menu starts one pass (`-MaxTickets 1`), a drain (`-Drain`) or a worker for one project |
| **Stop workers**, **Force kill** | `pq stop -Level drain` and `pq stop -Level kill`; Force kill always asks first |
| **Pause** / **Resume** | `pq pause`, `pq resume`; only the one that applies is shown |
| **Answer questions**, **New Spec..**, **Dictate** | the questions of the inbox; a new ticket, typed or dictated |
| **Problems**, **Report**, **Charts**, **Stats** | open problems, what the workers did today, the charts page, the project statistics page |
| **Providers..**, **Limits..** | which model providers work and in what order (see Model providers below); the usage limit of each |
| **Tools** | register a project, Doctor, grade routes, voice, theme, guide (`F1`), about |
| **Pin Top**, **Run now**, **Hold**, **Release**, **Up**, **Down** | steer the ticket in the box beside them |
| **Queue** | sort the queue file (`pq arrange`), preview the plan (`pq dry-run`), open the file |

```powershell
pwsh -NoProfile -File tools/harness/portfolio/gui/modern/build.ps1 publish -Configuration Release   # build and copy the exe (SZA_DELIVERY_ROOT overrides C:\GD\tc\SZA\_APP)
pwsh -NoProfile -File tools/harness/portfolio/gui/install-gui-shortcut.ps1 -Modern                  # the desktop shortcut, and "PQ Control Panel (Legacy)"
pwsh -NoProfile -File tools/harness/portfolio/install-pqshell-autostart.ps1                         # start at logon, come back after a crash
```

`pqshell.ps1` in the canon root builds the panel, restarts it when the build changed, and shows it. The exe finds `pq.ps1`
through `SZA_PQ_SCRIPT`, then in a checkout above it, then at the canon working tree's own path.

**The classic panel** (`PQShell.exe`, `gui/src/`, .NET 8 WinForms) is retired (owner decision, 2026-12-31). It stays
installable as **PQ Control Panel (Legacy)** until the owner says to remove it, and it gets no new functions. No robot,
scheduled task or phone function needs it; its background service (`--daemon`) serves only its own window.

## PQ Stop - the emergency window

`gui/stop/` holds `PqStop.exe`, for the moment the machine is out of memory and PQShell no longer answers. It stays in
the tray, opens with `Ctrl+Alt+K`, and needs no pwsh, filedo or .NET runtime beyond the one in Windows. `Stop worker`
writes the worker's `kill` stop file and ends the processes under it at once; the worker releases its lease and leaves.
`Force kill worker` ends the worker too, and the next `pq start` clears what it held. `Stop all workers` also sets the
pause. The second list ends heavy programs that no worker owns (a detached Gradle daemon, an emulator). Every
destructive button acts on its second click. Build and start at logon:
`pwsh -NoProfile -File tools/harness/portfolio/gui/stop/build.ps1 autostart`.

## Answering a project's questions

A ticket that needs the owner's call leaves the queue as `BlockQuestions`, and `pq` never takes it back by itself.
The `spec-quiz` skill (`/spec-quiz` or `/sq`, with `quiz-list.ps1` in this folder) is the exit: it lists the waiting
tickets of the current project, of a named project (`<key>`), of a named ticket (`<key>:<id>`) or of all (`--all`), settles what the code and
the records answer, applies the recommended answers and reports them as applied by recommendation, asks the rest (a
question or owner action shared by several tickets once - the `shared:` lines), writes the results into each ticket and restores it one level - after which `pq` offers it
again, unless its project is on hold. `quiz-list.ps1 -Id S0021` is the lookup for an id that exists in several
projects: it prints the id's status in the current project and every project where it waits. The script reads only.
`/spec-quiz --do` uses `owner-acts.ps1` instead: one list of the waiting acts over all projects, split into what an
agent may run (reversible test-machine work) and what only the owner can do, sorted by the tickets each row frees. An owner row is one sitting (nine fixed kinds, so the
list stays under ten rows); `-Detail <row>` prints every ticket of it, `-Defer <row or repo:id>` records "later".
A pass that parks a ticket also writes its questions into the spec file as a `### Questions (v1, <date>)` block
(TASK-FLOW 0.23, S0026): `quiz-list.ps1` prints each ticket's `block:` line - `current`, `stale`, `answered` or
`none` - and the quiz asks from a current block without researching the ticket again.

`pq inbox` is the one read-only list over all projects of everything that waits for you alone: one line per kind -
questions (`BlockQuestions`), tests (`BlockNeedUserTest`), outside (`BlockExternal`), chain (`BlockByOtherTask`),
unbuilt (`Implemented`) - with the count, the oldest age and the command that clears the kind, then the tickets with
id, age and note. A chain ticket prints as its chain root (`fms-web:S0021 (held, owner decision) frees 8`), walking
the `Blocker:` tokens with the same local channels (`**Depends on:**`, `## 10.`, `statusNote`, ignoring quoted
examples) and release test the picker uses. A local token counts only when its id matches the project's
`grammar.ticketIdPattern` (default `^S\d{4}$`) or `grammar.legacyTicketIdPatterns`; other words are prose. `-Json`
gives the same records to the GUI. `quiz-list.ps1 -Status <name[,name]>` lists any other statuses through the same
reader (default `BlockQuestions`). `pq status` ends with the same five counts and points at `pq inbox`.

A wait that can never end is named apart: `held` lists every unreleased blocker no robot will take - a ticket or
project row under `hold` in the queue file, registry `hold` or `enabled: false` - with its status, the reason and the
number of tickets behind it, direct and indirect (`filedo:FILEDO-0920 (Draft, queue hold) holds 17, 16 in other
projects`). A chain root with waiting tickets of other projects adds `, <m> in other projects`. `pq status` prints the
same list, `pq doctor` one `WARN blockers` line each, `-Json` carries `heldBlockers`, and
`spec_catalog/block-links.ps1 -Sweep [-AllRepos]` prints them as `HELD` lines. Report only: lifting a hold is yours.
Under the five kinds `pq inbox` prints one more line, not one of the five counts or part of the total:
`stalled` lists the active rows of `PORTFOLIO_QUEUE.md` that carry the picker's `[idle N, <last outcome>]` marker -
tickets in a working status that automatic ranking passes over, because N passes in a row did not advance them
(`pq start -Ticket <key>:<id>` does not pass that hold, so the line names `/sa <key>:<id>`; `-Json` carries it as
`stalled`).

The phone app connects to PQShellModern, which listens only while its main window exists and External control
is on. `install-pqshell-autostart.ps1` registers a task that starts the panel minimized at logon and brings it
back within two minutes after a close or a crash; `-Uninstall` removes it.

The phone inbox listener files incoming packets as Draft tickets. `install-inbox-watcher.ps1` registers the
listener and a separate drain every 10 minutes; `drain-inbox.ps1` also runs manually. Each drain ingests
pending packets, then calls `pq start -Ticket <key>:<id>` for at most three filed tickets, oldest first.
The dispatcher retains its normal locks, leases, stops and registry gates; a named start passes queue hold
lines only for that ticket. Packets without a known project wait for the owner. `-MaxTickets` changes the
cap and `-FileOnly` records the tickets for the regular queue instead. The cursor beside the spool prevents
repeat starts, and `result.json` records each outcome; an interrupted start is not repeated automatically.

`install-daily-routine.ps1` registers a daily Windows Scheduled Task (`SZA daily watch`, default `09:00` local time,
`-DryRun` and `-Uninstall` supported) that runs `tools/daily-watch.ps1` (or a custom `-ScriptPath`): read-only store
monitoring (`tools/store-watch.ps1` for Google Play reviews/crashes, Microsoft Store catalog ratings, VS Code Marketplace
and Chrome Web Store ratings, Edge status), forum thread monitoring, `pq releases -Probe`, and `check-external-blocks.ps1`.
The last two stores tell a program the number of ratings and no words, so a higher number stays in the report for seven
days with a link to the reviews.

With `-ConsoleTargetsPath` the same run first starts `tools/daily-console-pass.ps1`: three unattended `claude -p` runs
read Play Console, Partner Center and the browser-only forum topics in the signed-in Chrome. They can open, read and
close a tab and nothing else - no click, no typing, no script, no file. The targets file names the apps, products and
forum accounts. When Chrome is closed at the start, the task asks again each hour for `-RepeatHours` hours (6) and then
reads only what is missing, at most three times a day.

With `"mail": { "reddit": true }` in the targets file the pass also finds Reddit's letters about answers to the owner's
posts, because the site itself is closed to programs. It is one Gmail search of the claude.ai connector with one fixed
query. `tools/daily-mail-guard.ps1` stands before every call of that run and refuses any other query and any other tool.
An answer stays in the report until its letter is archived or is 14 days old.

Every run rewrites the report (`-ReportPath`): ready to publish, stuck, waiting for an answer with drafts, crashes, in
review, what changed, where a release ledger is behind a store, and what was not read. A finding stays until its source
no longer shows it. The run record `<portfolioRoot>/daily-watch-run.json` feeds the `Daily watch` line of `pq brief`:
the time of the last run, its counts and the parts it could not read; after 26 hours the line says that the routine
did not run. The routine publishes nothing, answers nobody and confirms no ledger version.

`pq project-stats` (`-Json`, `-NoOpen`) collects today's statistics of every registered project into
`<portfolioRoot>/reports/project-stats-history.json` and renders `project-stats.html` beside it; without `-Json`
or `-NoOpen` it opens the page: a sortable table, a ranking and a daily trend of the chosen figure, a release timeline.
`python tools/project-stats.py --backfill <YYYY-MM-DD>` also rebuilds earlier days: ticket numbers from the dates in
the local ticket ledgers, commits, files and lines from the last commit of each day. An open page reloads itself. The daily collection does not depend on running robots: the same installer registers it as

```powershell
pwsh -NoProfile -File install-daily-routine.ps1 -TaskName 'SZA project stats' -ScriptPath <this folder>/project-stats-daily.ps1
```

`pq status` shows new packets, filed tickets waiting for the drain and their oldest age. The summary sits on
the machine's own portfolio: against an overridden `SZA_PORTFOLIO_ROOT` the machine-wide spool belongs to the
real portfolio, not the one on screen, and the fragment is hidden (a caller-set `SZA_INBOX_ROOT` still shows).

## Night runs

A night runner reports through `night-report.ps1`: `-Action Start` first (a killed run stays visible), then `-Action Report -Verdict green|red|oldTree`, with `-Check <ticket name>` and `-FailureFile` or `-LogFile` when red. The first red files a Draft named for the check. An open ticket gets a note only when the failing list changes. If a fix is Implemented or Verified and the check stays red, the runner reopens the same ticket as Broken and records the failures even when the list is identical. Start and oldTree preserve the streak. A green report clears redSince, ticket and failures and records lastGreenAt. A later regression gets a new name (for example `<check>-2`). Archived tickets stay closed. `-Action Watch -ResultFile <path>` lets `pq brief` read the result file of a project whose runner does not report yet. State: `<portfolioRoot>/nightly.json`.

An open, unblocked, non-pinned red night-check fix ticket automatically sorts first in its project across `pq order list` (directly ahead of its project's non-pinned blockers or ready rows without displacing `# pin` rows or heavier/higher-ranked other projects), `pq order rank` (first active non-pinned row of its project, keeping project rank order), and the repository's local picker (ahead of finishing buckets, queue order, and priority while still respecting leases, idle holds, and blockers). Sync arranges immediately in both `list` and `rank` modes whenever an active red-night ticket is added or updated.

## Ticket neighborhood - arm report

`pass-neighborhood-report.ps1 -Since <date> [-Runs <path>]` compares the treatment and control arms of the prefetched ticket neighborhood over the Draft and Approved rows of `runs.jsonl`. It prints one row per agent and arm with the verdict `insufficient-data`, `keep` or `no-effect`, and writes nothing. A `no-effect` verdict is grounds for a removal Draft.

## Remote delivery - build-deliver

After a pass changed a project, `build-deliver.ps1` (S0048) builds a fresh version and puts it where the owner
can test it from the phone: the synced Drive folder `C:\GD\tc\SZA\_APP` (the `SZA_DELIVERY_ROOT` variable or
`-DeliveryRoot` overrides it). No new channel: the Drive sync is the transport, the Store is never touched.

```
<root>\<key>\<version>\app.exe          the artifact, delivered
<root>\<key>\<version>\app.exe.sha256   "<hash>  <name>" (the GitHub sidecar shape)
<root>\<key>\LATEST                     names the newest delivered version; the phone/WEB side reads it
```

```powershell
pwsh -NoProfile -File tools/harness/portfolio/build-deliver.ps1 -Project oneclickrunner                 # build + deliver
pwsh -NoProfile -File tools/harness/portfolio/build-deliver.ps1 -Project oneclickrunner -Json -Ticket S0123
```

- **The build command is discovered, never hardcoded**: `-BuildCommand`, else the project's optional profile
  member `delivery.buildCommand`, else the repository root's `build.ps1`. A repo's `release.ps1` and its
  `STORE_PUBLISHING.md` / `DEV/RELEASE.md` runbooks are probed and reported by the store staging plan, never
  auto-invoked - a release is the owner's own paid path. Optional `delivery` members:
  `buildCommand` (a command line relative to the repo), `versionCommand` (prints the version as its last
  line), `artifactPatterns` (glob patterns relative to the repo; without them the fresh
  exe/apk/msix/aab/msi/zip/appx under the repo is found by write time).
- **The version is read, not guessed**: `-Version`, else `versionCommand`, else the stamp the build put into
  the artifact (`FileVersion`), else the newest tag matching the stamp's `versionShape.tagRegex`. A build
  whose version does not resolve is refused (exit 4).
- **The build runs under the `resources/build` token** (rule 62) with the ticket id (else `build-deliver`), so
  it never races a PQ pass building the same repository; a busy token is waited out (`-TokenWaitSeconds`).
- Exit codes: 0 delivered (or built, with `-BuildOnly`), 2 a bad invocation (unknown project, no build
  command, conflicting switches), 3 the build failed or the token never freed, 4 the version did not resolve.
- One `build.delivered` event per delivery (EVENTS.md 3.9); with `-Ticket` the delivery is also a note on that
  ticket's ledger row, written through the project's own `update.ps1`. `-DeliverOnly -Artifact <file>` delivers
  an already-built artifact; `pq status` ends with a `delivered: <key> <version> (age)` line per project.
- The drain builds too: `drain-inbox.ps1 -After <key>:<id>` builds that ticket's project once its pass ran and
  its status reached `Implemented`/`BlockNeedUserTest`, and a packet whose text asked for a build ("собери",
  the ingest notes it in the ticket) is built the same way automatically. Each build decision lands in the
  packet's `result.json` as `builds` (additive): `delivered` with the version, `refused`/`not-built` with the
  reason, `deferred` to the next drain.

**Publishing to the Microsoft Store is different, and stays one-way.** A packet phrased "опубликуй .. in MS
Store" is recognized at ingest (`publishIntent: "ms-store"|"github"|"winget"` in `result.json`, a note in the
drafted ticket) - the agent then works it with the `store-publish` skill.
`stage-store-publish.ps1 -Project <key> [-Ticket <id> -SetStatus]` stages everything an agent can do: the
unsigned MSIX through the repo's own `msix/build-msix.ps1` with the reserved identity passed only where that
script accepts it, the packed `<Identity>` read back and asserted against the frozen anchors
(`CN=F98ACEDB-...` / `SZA`), the WACK verdict read from a staged report, the listing export-merge step
named - and then it STOPS: no upload runs here (use `tools/Store-Submission.ps1` when the machine
channel is configured, or Partner Center for the manual [PUBLIC] upload), so the report spells the click path, records
`uploaded: false` and, with `-SetStatus`, moves the ticket to `BlockExternal` through the project's own
tooling. `stage-store-publish.ps1` never performs a store upload itself.

## Putting a task into a project's queue

The `spec-draft` skill (`/spec-draft`, or `spec-draft.ps1` in this folder) captures a task or a problem into any
registered project as a `Draft` ticket and then tells you whether `pq` works that project, from the registry and the
queue file alone - it runs no queue check and computes no position. A new ticket's row goes to the **end of the current
package** of that project's ticket queue (the file never reorders), so `-Pin` (or `pq pin <key>:<id>`) is the way to
put it first. An urgent blocker (a `hotfix-` slug, **Urgent Blocker** in the
New Spec dialog) is pinned by itself, so `pq` works it before everything else; `-NoPin` is the way out. A project under `hold`, a project not enabled and a project not
registered are reported as they are; the script undoes none of them.

A project with no task flow (no `.sza-profile.json`) is captured into too, as a plain `PLAN/<id>_<slug>.md` numbered
the way that project already numbers its tickets; no profile, ledger or queue row is written, and the report says
`pq=no-task-flow`, because `pq` cannot work a ticket that has no ledger.

`-ReleasePrep` writes `**Stage:** release-prep` into the new ticket (single and campaign form), so pickers hold it until the
project is in release preparation; a project whose registry role is `portfolio` or `canon-home` has no releases and is refused.

For a cross-repository rollout, use the [tracking campaign](../../../skills/spec-draft/SKILL.md).
`-Tracking` keeps one checklist in the canon and files child tickets only where work is needed.
`-TrackingTicket <key>:<id> -Check <script.ps1>` updates the checklist from per-repository PASS and FAIL results.

Robot passes are throttled by `robotFiling` in `repos.json` (see "Robot-filed tickets" below): `spec-draft.ps1` exits
`4` when a cap refuses the filing, `-CriticalDefect data-loss|build-break` exempts genuine data-loss or build-break
defects, and `-FollowUpKind split` (also implied by campaign `-Parent`) routes grade/ceiling split children to their
separate allowance.

Screenshots and logs go with the ticket: `-Attach "<path;path>"`, or the **Attachments** list of the New Spec dialog,
where **Add File..** picks files and **Paste Image** takes a screenshot (or files copied in Explorer) from the
clipboard. Each file is copied byte for byte into `<ticket>/attachments/` beside the spec and linked in section 0 after
your words; nothing already there is overwritten. A pasted screenshot is a temporary file the dialog deletes when it
closes, after the capture has copied it.

## One-time setup, per repository

A repository registers only if it has adopted the canon (a readable `.sza-canon.json`); to be worked it also needs a
profile, a ticket ledger and a runner, which `task-flow-init` sets up.

1. **Register** - one command, nothing else to edit:

   ```powershell
   pwsh -NoProfile -File tools/harness/portfolio/pq.ps1 register -Path <repository> -Enable -PermissionMode bypassPermissions
   ```

   The key defaults to the folder name (`-Key` overrides it). Without `-Enable` the repository joins disabled; without
   `-PermissionMode` it is refused unattended work until `permissionMode` is set, on its record or once at the top of
   `repos.json` for all. Valid values: `acceptEdits`, `auto`, `bypassPermissions`, `manual`, `dontAsk`, `plan`; the value is
   handed to the agent as `--permission-mode`, so choose it per repository, deliberately. `repos.json` in the portfolio root
   is the only file `register` writes; nothing is written in the repository. Day 0 of `task-flow-init` and `adopt-canon`
   ends in this command.
2. **Shortcuts** - run `install-shortcuts.ps1` again, so the repository gets its **PQ Tickets** shortcut.
3. **Check** - `PQ Doctor` should report PASS for the repository's stamp, profile and ledger. Run `r0 -DryRun` inside the
   repository and `PQ Dry-run`; both should name the ticket you expect first.
4. **Order** - `PQ Projects` (run `pq queue -Init` once to write the first file) and `PQ Tickets <key>`, as above.

## What a worker does

```
loop:  stop files? -> end (see Stopping); paused? -> wait; end time (-Until) reached? -> end
       new stamped repositories under the discovery roots?  -> join (at start, then every 10 minutes)
       dropped tickets that changed, blockers released?     -> offer them again
       rank        -> first candidate not excluded
       blocker in another repository not released?          -> exclude it, rank again
       the owner in any repository (transcripts, all read before the rank)?  -> mark them, one walk goes past all of them
       the owner in the one the rank returned (a lease)?    -> mark it, rank again
       agent       -> first of agentOrder that may take it
       a `stage` ticket and no free stage?         -> skip it for a minute, rank again
       repository lock -> worker slot -> run-spec-queue.ps1 -Ids <id> -MaxTickets 1 -Instance pq<k>   (waits for it)
       read the outcome -> runs.jsonl + events -> drop the ticket if the pass did not advance it
empty: wait, see Waiting
```

- **The robot yields to you**, unless the registry says `"yieldToOwner": false`: then your session transcripts hold no
  repository and your ticket lease holds only its ticket (locks and holds still hold the repository), and a pass may edit
  the tree you are working in. By default, in a
  repository that is not `concurrent`, a pass is not started while a session of yours is live there: a Claude Code transcript of that repository written within `occupiedMinutes` (registry, 3 minutes here; the
  shipped default is 10) that is not one of `pq`'s own passes, or a live ticket lease whose holder is not a `pq` pass. The
  worker prints `repository <key> is occupied (transcript, 55 s ago) - the robot waits for the owner`, takes the next
  repository of the rank, and prints `is free again` when it offers a ticket there and the owner has gone. The transcripts
  of every enabled repository are read before each rank (a directory listing and a 1 KB read each, no child process), so
  one walk of the rank goes past all of them; a repository stays marked until its window can have run out - a transcript
  only gets younger, so looking sooner cannot find it free - and never for less than half a minute. A pass already running
  is never interrupted when you arrive. **`pq start -Repo <key>` is the exception for the repository it names**: you chose
  that repository for the robot with the command, so your own open session there is not waited for (the worker prints
  `repository <key> is named at start`); a live ticket lease of yours still holds a ticket, and the registry's and the
  queue file's hold still keep the repository out. By default it checks other repositories' owner transcripts so
  fallback to the general queue still yields to your open sessions elsewhere; with `-StrictRepo`, it ranks only that
  repository and reads no transcript of another one. The pool (`pq start`) and `-Ticket` yield as above. The passes' own sessions are told apart by the session id the pass runs under,
  kept in `run\pass-sessions.json`. A live code or build lock of the repository whose holder is not a pass occupies it as
  well, in a `-Repo` worker's repository too (a pass's own lock is told apart by its process tree and the pass's time
  span; in a `concurrent` repository only a lock of the ticket itself counts). Not seen: an agent that writes neither a Claude nor an `agy` transcript (such as Codex) and holds no lease or lock.
- **Shared resources.** A ticket's `**Verify:** <level> - <why>` line names what proves it: `edit` takes nothing, `build`
  one `build` token, `emulator` a `build` and the `emulator` token, `device` takes no token and is worked like any other
  level: the robot does the work and parks the ticket in `BlockNeedUserTest` (the hardware check is yours). No line, or a word outside the four, is `build`. The caps are `resources.build` (3) and `resources.emulator`
  (1) in the registry; a token is a file `resources\<token>\<key>__<id>.json`, and one whose owner process is gone is
  cleared. **Single-source slot accounting** (`TASK-FLOW` 0.98 section 73 item D): `maxParallel`, `build`, and `emulator`
  limits live solely in `repos.json`. Live host-backed and direct passes are deduplicated into one count per slot (by
  `sessionId` first, plus startup-window ticket match before `sessionId` is persisted), so mixed pools never double-count
  the same pass or exceed configured caps. **FileDO session resources reads**: when the installed FileDO build supports
  `session resources`, `pq` queries `filedo session resources --json` once per worker turn for free physical memory, CPU
  load, host slot holders, and device/lease occupancy, falling back to `device-lease.ps1 Status -Json` whenever FileDO is
  disabled, missing, too old, reports `devicesStatus`/`leasesStatus` other than `"ok"`, reports any device with
  `use: "unknown"`, or configures `devices.leasesDir` to a different directory. **Memory-floor wait**: optional
  `resources.minFreeMemoryMb` (non-negative integer, default `0`; `ResourceCapInvalid` if malformed) combines with FileDO's
  `sessions.minFreeMemoryMB` as `effectiveFloor = max(registry.resources.minFreeMemoryMb, snapshot.memory.minFreeMemoryMb)`.
  When `effectiveFloor > 0` and physical memory is below the floor or unreadable (`"unknown"`, failing closed and never
  treated as free), the worker starts no new pass, waits, prints why with exact MB numbers or `"unknown"`, and emits
  deduplicated `dispatch.skip` (`why: "memoryFloor"`) and `resource.wait` (`resource: "memory"`) events (`EVENTS.md`
  section 34). **When each permit is taken** (TASK-FLOW 0.91 section 66): `stage` by the dispatcher before the launch, held
  to the end of the pass (a `stage` ticket that cannot get it is skipped for a minute); `build` by
  `with-build-permit.ps1` around one command inside the pass (it waits up to 600 s, then exits 3); the emulator at the
  device claim (`android-device.ps1 boot`, exit 3 with `emulator slot full`), as a lease in `<root>\devices`. The cap
  binds every agent's claim, interactive sessions included (TASK-FLOW 0.99 section 74); a session holds one emulator at a
  time, or a phone and a watch (0.100 section 75). One emulator is always allowed; a second needs `resources.emulator` 2 or more and free physical memory of at least
  `resources.emulatorSecondMinFreeGb` (default 12) at the claim, and two is the most. A `build`
  or `emulator` ticket is therefore launched even when those are taken. A killed or stopped pass immediately stops its
  host session and releases its `maxParallel` slot, `build`/`emulator`/`stage` tokens, and owned device leases.
  `pq status` lists the live leases.
- **`concurrent` and `fill`.** A `concurrent` repository takes at most its `maxWorkers` workers at once. With `fill`
  `breadth` in the registry, a repository that already has a worker waits for the projects that have none; `depth` (the
  default) lets the project at the top take every worker it may have first. Under `pq order list` `fill` is not read: a
  worker takes the first row whose project has a free worker.
- **Robot-filed tickets.** A ticket a pass files carries `source` `robot` on its ledger row. The first
  `robotDraftCap` of them (20, per repository per local day, counted from the ledger rows created that day) are worked
  like any other; each `Draft` beyond is kept out of the rank until the day ends or until you move it off `Draft`, and
  a console line tells you (`pq report` counts them, and `PQ-SAFE02` appears in `pq problems`). The count is read from
  the ledger at every rank, so every worker gives the same answer and a restart changes nothing; a ticket you file
  yourself is never counted, and `pq start -Ticket` runs a held one at once. After each pass the worker looks at every
  enabled repository, so a ticket filed into another project is announced too; a ticket two passes both saw is
  announced by the first of them (`run/intake-announced.json`).
- **Robot filing throttle (`robotFiling` in `repos.json`, TASK-FLOW section 71).** `spec-draft.ps1`, `capture-draft.ps1`
  (single and batch atomically), and `insert.ps1` enforce a write-time gate for `source: "robot"` only (`owner`,
  `inbox`, `import`, and `campaign` are never throttled), refusing with **exit code `4`** before allocating any id or
  file and emitting `intake.robotThrottle` (`action`: `throttled` or `exempt`). Queue flow is computed over the last
  `windowDays` local calendar days (deduplicated by `id`, live ledger winning over archive): `created` counts rows with
  `created` in the window (`robotCreated` is the `source: "robot"` subset), `finished` counts rows in `Implemented`,
  `Verified`, or `Archived` with `updated` in the window, `net = created - finished`, `netPerDay = Round(net / days, 2)`,
  and `state` is `growing` when `net / days > growthThresholdPerDay`, else `shrinking` (equality stays `shrinking`).
  Per-pass counts group by `origin` (`SZA_PASS_TICKET`; missing origins group together under `""`); daily counts span
  all origins for today. Optional top-level `robotFiling` defaults (`RobotFilingInvalid` if malformed):
  `windowDays: 3` (integer >= 1), `growthThresholdPerDay: 0` (finite number), `growingMaxPerPass: 0`,
  `shrinkingMaxPerPass: 2`, `growingDailyCap: 0`, `shrinkingDailyCap: 10`, and `maxSplitChildrenPerPass: 6` (integers >= 0).
  Pass `-CriticalDefect data-loss|build-break` strictly for genuine data-loss or build-break defects: it records the
  optional `criticalDefect` ledger field, bypasses the throttle, consumes no finding budget, and logs
  `action: "exempt"`. Pass `-FollowUpKind split` (implied by campaign `-Parent`) for grade/ceiling split children: when
  `maxSplitChildrenPerPass` is positive, splits use that separate per-pass allowance and do not consume finding caps;
  at `0`, splits share both finding caps (per-pass and daily).

- For Claude the model is not chosen by `pq`. The runner reads the ticket's `**Complexity:** <light|medium|hard> - <why>`
  line at every launch: `light` is haiku, `medium` sonnet, `hard` opus. A spec without the line keeps the runner's earlier
  routing. Every other agent always runs its own fixed model and effort (see Other agents).
- A pass that ends with the ticket's status unchanged and no plan step ticked, or in failure, drops that ticket, so the
  loop never spins on one ticket. A pass that ticked steps of its tactical plan while the status stayed is `progressed`
  on its row (TASK-FLOW 0.71): it counts as moved for this drop, the drain, the idle hold, the three-offer bound below,
  the quarantine and the escalation, and its outcome is `ok`, never `no-progress`. The drop remembers the ticket's status, its `updated` time and its spec file's time as they were when the pass
  ended; when any of the three changes - you tested it and set `Broken`, answered its questions, edited its spec - the next
  turn offers it again (`ticket <key>:<id> changed (status) - offered again`). The pass's own writes never lift its drop.
  A worker that starts again after a change of its own code (exit 75) keeps the drops of the run it continues: it reads
  them back from its own `ticket.dropped` events and prints `carried N dropped ticket(s) over the code-change restart`,
  and the same three marks lift them. A worker you start after a stop, or after its window was closed, begins with none.
- A usage-limit stop is not a failure and is the only thing that moves a ticket to the next provider (see Model
  providers): the provider is held machine-wide until its limit lifts, the ticket is offered to the next provider of the
  order at once, and when every provider is spent the worker says so once and checks again every 30 seconds.
- A spec line `Blocker: <key>:<id>` (or `Блокер: <key>:<id>`) names a ticket of another registered repository. The ticket
  is not offered until that blocker is `Implemented`, `Verified` or `BlockNeedUserTest` with its tactical plan finished, or
  `Archived` - the rule the repository's own picker applies to a local blocker. A key that is not registered, a blocker id
  that is not in its ledger, or two tickets that block each other keep the ticket out, and the worker prints why
  (`ticket fms-web:S0040 waits on fms-a:S4470 (open: fms-a:S4470 is In Progress)`). Only `pq` reads the qualified form; the
  repository's own runner and a manual session ignore it, so such a ticket keeps its working status.
- **The root of the chain is worked first** (TASK-FLOW 0.38, section 16). When a ticket is refused for an open blocker the
  worker also walks to the end of the chain (the walk `pq inbox` prints under "chain": the blocker, then what holds the
  blocker, qualified and local `Blocker:` tokens, at most ten hops) and offers that root in the refused ticket's place,
  once per walk however many tickets wait on it (`rule=blockerLift` in `pq dry-run`, `dispatch.pick`). The root goes through
  its own repository's picker like a queue row, so every gate stands: a project on hold or under a hold line of the queue
  file, a stop, occupancy, the worker cap, the idle hold, the owner gate, a lease, and the statuses no robot works
  (`Block*`, `Verified`, `Archived`). The printed line names the root and what became of it
  (`ticket fms-web:S0040 waits on fms-a:S4470 (open: fms-a:S4470 is Approved); root fms-a:S4470 (Approved): not worked
  (idle-hold)`), and
  `pq dry-run` prints a `lift` line for each refused ticket. A root the gates refuse waits for its own cause (an edit of
  its spec lifts the idle hold; a `BlockExternal` root moves when the outside party does), so the line is also the list of
  what only you can unblock. The preview and the loop share the walk, so the dry-run shows the lift that will happen.
- A ticket gets at most three offers in 24 hours that advance nothing. When some run of its newest three or more offers of
  that day brought it back to where they found it - unmoved, or there and back, with no progressed pass among them -
  it is held from every rank
  (`ticket.thrash`, once; `held` in `pq dry-run`, `thrash` in the waiting line) until those offers are older than 24
  hours or you edit its spec file; a pass after the edit that again advances nothing holds it again. A usage limit, a
  failed launch, a provider error and a pass you halted or killed are no offers. `pq start -Ticket` still runs it.
- `pq start -Drain` exits instead of waiting: 0 after at least one pass, 3 when nothing ran. `-MaxTickets N` ends the loop
  after N passes; `-Until <time>` (`HH:mm`, or a date and time) ends it at a clock time - no new pass after it, and a
  waiting worker ends at once.
- `pq start -Ticket <key>:<id>` runs exactly that ticket now, whatever its rank, and exits: one pass through the normal
  path (occupancy, repository lock, lease, resource tokens, provider order, the run row and the events), never a wait and
  never another ticket. It passes through the hold lines of `PORTFOLIO_QUEUE.md` that name its project or the ticket itself;
  the lines stay in the file and keep holding everything else. Nothing else is bypassed: the registry's `hold` and
  `enabled`, a stop, the owner's occupancy, a live lease, a provider's spent limit and the picker's gates (a `Block*`
  status, the owner gate) still apply. Exit 0 only when the pass ran; 3 with `pq: ticket <key>:<id> not run - <reason>`
  when it did not; 2 (before a worker slot is taken) for a malformed `-Ticket`, an unknown project key, or `-Ticket`
  together with `-Repo`, or `-StrictRepo` without `-Repo` or with `-Ticket`. `-MaxTickets` with it must be 0 or 1.
  `pq start -Repo <key>` pins that project first - its ticket order, stops, waiting, `-Drain`, `-MaxTickets` and `-Until`
  as usual, every hold kept, cross-audits included - and automatically falls back to the general queue when nothing is
  ready in the pinned project (owner transcripts in other projects are honored), returning to the pinned project
  automatically when ready work appears. `pq status` shows `pinned=<key> [pinned|general fallback|idle]` for such a
  worker. Add `-StrictRepo` for strict one-project-only behavior (no fallback, own-project sync only, no other-project
  transcript scan; `pq status` shows `pinned=<key> [strict, pinned|strict, idle]`). Neither mode changes the project
  order, reorders the queue file, or runs discovery; `-Ticket` and `-Repo <key> -StrictRepo` run per-turn queue sync and
  file-to-ledger registration for their own project only, while fallback-enabled `-Repo <key>` syncs the full queue so
  general-queue rows stay current; every `run.start` carries `agents`, the provider order in force when the worker
  started (a later order change writes no new snapshot), and the named start's `run.start` carries `target`
  (`ticket:<key>:<id>`, `repo:<key>`) plus `strictRepo` for `-Repo`, and `rank.result` carries `named` and
  `heldBypassed` for the named start.
- A pass child does not inherit the starting agent's session variables, so `pq` may be started from an agent's shell as well
  as from a shortcut.

## The shared rank cache and dispatch churn

- **Availability is filtered inside the rank.** A head that cannot be started now (it needs a stage and none is free, or
  its agents are busy) is left out of that walk and the next one is offered, so a worker does not pick a ticket, refuse it
  and rank again. A named start (`pq start -Ticket`) skips this filter. A resource refusal is still logged as
  `dispatch.skip` and `resource.wait`.
- **`run\rank-cache.json`** holds the candidates of the latest rank so that idle workers share one walk instead of each
  walking the queues. A worker claims one candidate under the state lock; workers that walked at the same moment keep each
  other's claims and take different tickets. The entry is dropped when it expires or when the
  queue, registry or stop inputs change; the file also keeps the running counts `hits`, `misses`, `staleInvalidations` and
  `reservations`. It is safe to delete.
- **`rankCacheTtlSeconds`** in `repos.json` is how long an entry lives (default 10). `0` is the kill switch: the cache is
  neither read nor written and every worker ranks for itself.
- **`run\rank-projection\`** holds one repository's own ranking and finishing map, reused by every `pq` process while that
  repository's inputs are unchanged (`lib/rank-projection-cache.ps1` names them): its plan folder, ledger and release
  files, profile, idle-run journals, other sessions' leases, the harness code, the environment and the date. A change in
  one repository ranks that one again, and a repository with a non-empty skip cache is always ranked afresh. The
  environment variable `SZA_PQ_RANK_REUSE=0` switches the reuse off. The folder is safe to delete. What each queue row
  waits on is kept there too, read again when its repository or a repository of one of its blockers changes.
- **`dispatchChurn`** in the report object counts `ranks`, `picks`, `launches`, `ranksPerLaunch` and `picksPerLaunch`
  (empty when nothing launched), `silentPickReranks` (a pick followed by a new rank on the same worker with no resource
  taken and no launch), `resourceWaits`, `collisionSkips` (`maxWorkers` or `leased`), `rankMsTotal` and `rankMsAvg`.
  `rankCache`, present when the file reads, is the cache's own running counts and not limited to the report's window.

## New repositories join by themselves

Every worker looks one level under each discovery root - `discoveryRoots` in `repos.json`, else the folders that hold the
registered repositories (today `P:\ANDROID`, `P:\WEB`, `P:\WINDOWS`) - when it starts and every ten minutes after. A folder
with a canon stamp (`.sza-canon.json`) that is not registered joins when it is ready: the stamp reads, `.sza-profile.json`
exists, `validate.ps1` exits 0 and the runner's dry run exits 0. A ready repository is registered with its folder name as
its key, one worker and not concurrent, and the worker says so once:

```
new repository my-tool (P:\WINDOWS\My_Tool) joined the portfolio and is enabled: 4 open tickets, permission bypassPermissions
```

It is enabled only while `autoEnable` is on (the default) **and** `repos.json` names a `permissionMode` at the top level -
the one choice of how unattended agents may act, made once for every repository that joins. Without it the repository is
registered disabled and the line says why. A worktree of a registered repository is never registered a second time, and
neither is a copy of one (the same git `origin` or the same `grammar.ticketIdPattern`); `pq register -Path` joins a copy
on purpose. A
stamped folder that is not ready is announced once per worker (`found .. - not joined: no .sza-profile.json ..`) and
nothing is written into it: run `task-flow-init` there, which ends in `pq register`. To keep a repository out, set its
`enabled` to `false` or put it under `hold`; to stop joining altogether, set `autoEnable` to `false`.

## Model providers

You choose who spends tokens, and in what order. Six providers are known:

| Provider | Agent record | Needs |
| --- | --- | --- |
| `openai` | `codex` | the Codex CLI (`npm install -g @openai/codex`) |
| `anthropic` | `claude` | Claude Code on PATH |
| `gemini` (also `antigravity`, `agy`) | `gemini-claude`, `gemini` | Antigravity CLI `agy` (`irm https://antigravity.google/cli/install.ps1 \| iex`), signed in with Google; it reuses the Antigravity sign-in. The Gemini CLI no longer serves personal Google sign-ins (closed 2026-06-18) |
| `zai` | `zai` | Claude Code and the user environment variable `ZAI_API_KEY` (a key from z.ai/manage-apikey); the pass is Claude Code pointed at z.ai's Anthropic-compatible endpoint |
| `mistral` | `mistral` | the **Mistral Vibe** extension in VS Code, signed in (the subscription at admin.mistral.ai/subscription); the pass is `vibe-acp-pass.ps1` driving the extension's `vibe-acp.exe` |
| `meta` (also `muse`) | `muse` | **Muse Code** (`irm https://dev.meta.ai/install.ps1 \| iex`), signed in with `muse login` on a Muse Code subscription; the pass is `muse-exec-pass.ps1` driving `muse exec` |
| `gemini-plan` (also `opencode`) | `gemini-plan` | **OpenCode 2** (`npm install -g @opencode/cli`), signed in once with `opencode auth login google-ai-plan` on a Google AI Ultra plan; Google asks to sign in again every 7 days |
| `local` (also `llama`) | `local` | Claude Code and a **llama.cpp** router (`llama-server --models-preset`) on `http://127.0.0.1:8931` that serves `muse-glimmer` and `qwen4`; free, one pass at a time, grades to 19 (`qwen4` 0-9, `muse-glimmer` 10-19; 2027-01-02 route review). A stopped server holds the provider, which is probed again after 10 minutes; pq then says the local server does not answer (never a spent usage limit) and asks the watcher, `%USERPROFILE%\.sza\local-llm\local-llm.ps1 start`, to start it |

**Local memory holds.** Before each `local` pass, pq checks the host's committed memory. With the server down or
no model loaded, pq waits above the watcher's start gate (60 GB by default). With a model loaded, pq waits above
72 GB by default, leaving 6 GB below the 78 GB stop gate. `pq agents` and `pq brief` show the measured value
and the gate. `pq status` shows `memory` for a ticket pinned to `local`. With active-pass protection, the watcher
defers stopping `llama-server` until the local pass ends unless memory pressure becomes critical.

**Talking to the local models.** **Chat with local models** on a project's row in PQ Control Panel, or
`pwsh -NoProfile -File tools/harness/portfolio/local-chat.ps1 -Path <project> [-Model qwen4]`, opens a separate VS
Code instance on that folder whose Claude Code panel talks to the local server only: your normal settings, rights and
MCP servers, no Claude tokens. The window is titled `LOCAL <model>` and has a red title bar; its editor data lives in
`local-vscode` of the portfolio folder, so your other VS Code windows are untouched. While it is open the robots do not
take `local` and go to the next provider. `-Terminal` opens the console session instead, which reads freely and asks
before every edit and command. A server that does not answer is started through
`%USERPROFILE%\.sza\local-llm\local-llm.ps1` and stays up after the window closes.

```powershell
pq agents                                  # the providers, with their place in the order, CLI and limit hold
pq agents -Order openai,anthropic          # these spend tokens, the first one first
pq agents -Release openai                  # forget openai's limit hold, try it again now
```

The same choice is **Providers..** in PQ Control Panel: **Enable / Disable** a provider and put them in order with
**Move up** / **Move down**; each change is saved at once. The line of a provider whose CLI is not found says what to install. `-Order` writes `agentOrder` in
`repos.json` and, for a provider with no record there yet, the shipped record built against the CLI found on this
machine; a record you already have is never touched. A running worker applies the new order to the next ticket it takes.

**Grade routes..** in the same dialog edits what "Grades, routes and the rater" below describes, without hand-editing
`repos.json`: one row per route (agent, max grade, model, effort, parallel), the raters, and escalate by. **Apply** there
writes at once through the command line below; the registry check refuses a bad table whole (the message names the
cell), and every key the dialog does not show - a record's `env`, a rater's `argsTemplate` - is kept.

```powershell
pq agents -Settings                        # every agent record's routes, the raters, escalateBy
pq agents -Settings -Json                  # the same, as the dialog reads it
pq agents -Apply edit.json                 # {"routes":{"zai":[{"max":49}]},"raters":[..],"escalateBy":20}
```

`-Apply` touches only the keys the file names: an agent named with `[]` loses its `routes` (it takes every grade again),
`"raters": []` turns the rater off, `"escalateBy": null` returns to the default 20.

The first provider of the order works until its usage limit is spent. Only then does the next one take the ticket - the
limit is read from the provider's own output (Claude: its transcript; the others: the record's `limitDetector.pattern`
in the last 40 lines of the output of a pass that exited non-zero, which is why those passes are quiet in the console and
keep their output in the repository's runs folder as `<ticket>.log`), and a failure with no limit text there is an
ordinary failed pass that never moves the order on. A pass that moved the ticket is never a limit hit (TASK-FLOW 0.50).
The spent provider is held machine-wide until the reset time its message gave, read from the same lines; the hold's
`resetSource` says `log` for a time the message names in full and `guessed` for a clock time without a day, and a guessed
hold is cut to six hours. With no time it is tried again every `limitPollMinutes` (30) by one pass - one worker takes that probe, the others keep the provider held while it runs, and
the log says how it ended (`agent.probe`, `ok`, `limit` or `error`) - and the first pass that ends without a limit puts it
back at the head. The ticket is
neither dropped nor counted against while this happens. If a provider's real limit message is not matched, the worker
says `failed fast .. no usage-limit text was found` - extend `limitDetector.pattern` of its record.

A provider that is installed but not signed in (Gemini without a sign-in, z.ai without its key) is listed but cannot be
checked: such a pass would end in a second with no limit text and count as a failed one. The key is read from this process
first and then from your user and machine environment, so a key set with `setx` reaches a worker that was already running.

`anthropic-api` (record `claude-api`) spends the monthly API credits of a Max or Ultra plan (Ultra: $200, linked to one Console
organization, expiring each billing cycle with no rollover). Anthropic pays those credits for `claude -p` and the Agent SDK only
when they run with an API key of the linked organization, never for the signed-in subscription and never for interactive
Claude Code or a run started by an IDE extension, the desktop app or a GitHub Action (support.claude.com, "Monthly API
credits for Max, Ultra, and Team plans"). So the record is Claude Code with `ANTHROPIC_API_KEY=%ANTHROPIC_CREDITS_API_KEY%` set
**for that pass only**; the provider is refused while that user environment variable does not exist, because a pass without the
key would fall back to the subscription and spend it under the credits' name. Never put the key in `~/.claude/settings.json` or
in the user environment as `ANTHROPIC_API_KEY`: it overrides the subscription sign-in of every session, and those sessions are not
covered. The key is made in the Console in the workspace `pq-robots` (monthly spend limit $150 of the one shared $200 balance),
set to never expire, and moved into the variable from the clipboard, never printed. Start the workers from a terminal or
PQShell, not from an IDE-extension session. Routes follow the ladder of `claude` up to the ceiling 100 (`sonnet` to grade 59, `opus`
above, effort by grade); the ceiling was 55 first, and a provider standing first in the order then passed every hard ticket to
the next one (owner, 2026-11-23: codex took them), so the workspace's spend limit is what bounds the spend and a route row
is how to hold a grade back. The owner's
order of 2026-11-23 puts it first, so the credits that expire are spent first. That run showed what the spend limit is: the
workspace's $150 went in about five hours once the routes reached `opus` (Anthropic mailed the owner, then answered every request
with HTTP 400 `You have reached your specified workspace API usage limits. You will regain access on 2026-12-01 at 00:00 UTC.`; a
`claude -p` ends with exit 1 on `API Error: 400 ..`, and its transcript record is an API error message with `apiErrorStatus` 400 and
error `unknown`, not the 429 `rate_limit` record of a plan). The runner reads that record through the record's detector pattern
(`Get-LimitSignal -Pattern`: the last assistant record counts when it is an API error message and its text matches) and times the
hold from the text (`regain access on <date> at <time> UTC`); raising the limit in Console > Limits lifts the pause earlier, and the
hold then ends at the probe. Anthropic's documented "credit balance is too low" is the other text the pattern knows (still unseen),
a spent balance is polled every six hours (`limitPollMinutes`), and Console > Billing > Promotional credits shows the balance. Proven
on 2026-11-23: one `claude -p --model sonnet --effort low` with the key took $0.04 off the promotional credit.

Every pass names its provider on the console, `claude` included, because z.ai echoes any model name back and the subscription,
the API credits and z.ai all run the same CLI. The worker line reads `pass 7 fms-a:S4835 Partial - title [claude-api sonnet/medium]
- started` (the record, then the route's model and effort when it names them), and the runner's banner reads `started 15:49:31
provider claude   model opus (hard)   effort xhigh`. The worker hands the record's name to the runner as `SZA_PQ_AGENT`, set for
the pass child only; a runner started by hand prints the name of its command instead.

z.ai is reached through Claude Code with `ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN` (`%ZAI_API_KEY%`) and
`API_TIMEOUT_MS` set **for that pass only**, as z.ai's own Claude Code guide describes. Do not put those in
`~/.claude/settings.json` or your user environment: `anthropic` would then spend z.ai's plan too. The record names
the GLM model itself (`glm-5.3`) and pins Claude Code's `opus`, `sonnet` and `haiku` aliases with
`ANTHROPIC_DEFAULT_*_MODEL`, because z.ai echoes whatever name it was asked for: left to its own mapping of `opus`,
the console, the events log and the transcript all say `opus` and nothing shows which GLM model ran. `GET
https://api.z.ai/api/anthropic/v1/models` lists the names the account accepts; `model` in the record switches it.
Gemini runs as `agy --model <slug> --dangerously-skip-permissions --print`, and all Google Gemini 4 models share one quota pool in Antigravity (confirmed by the 2026-11-28 logs, where Hydrogen, Argon, Neon and Carbon returned the same second-exact reset timestamp), while the "Claude and GPT models" pool is separate. So the provider ships two records that follow each other in the order, with the Claude pool spent first: `gemini-claude` (`claude-sonnet-5-5-high`) routes `0-59` to `claude-sonnet-5-5-*` and `60-100` to `claude-opus-5-5-*` and stands ahead of `gemini`; `gemini` (default `gemini-4-neon-high`) routes grades `0-29` to `gemini-helium-medium/high` (Helium replaced Hydrogen on 2026-12-19; 0-19 `medium`, 20-29 `high`), `30-59` to `gemini-4-neon-low/medium/high`, `60-89` to `gemini-pro-orchestrator-neon`, and `90-100` to `gemini-pro-orchestrator`, and takes grades above `gemini-claude`'s ceiling (49 since 2027-01-02: its Opus and high Sonnet rows closed at 50-57 % against 70-81 % for `gemini` at the same grades) or tickets once the Claude pool is held (`gpt-oss-120b-medium`, the pool's open-weights model, is not shipped as a record). On audit statuses (`Implemented`, `BlockNeedUserTest`) both `agy` records cap their route at grade 40 (`gemini-4-neon-medium`, `claude-sonnet-5-5-medium`) so audits never spend Orchestrator or Opus. Any moved `child-failed` pass whose `statusAfter` is not `Broken` skips `escalateBy` (TASK-FLOW 0.58) so teardown or quota exits after forward progress never inflate a ticket's complexity grade. Each record has its own limit hold. The slug carries the effort, `agy models` lists the others, and `model` in a record switches it. For `pq agents` and the Providers dialog the two records are one provider: `-Order` keeps them together, `-Release gemini` clears both holds, and the row shows the provider held only when both are held. A registry without `gemini-claude` keeps working as it is; `pq agents -Order <the current providers>` adds the missing record (and leaves every record that exists, its grade routes included, untouched). ZCode's own CLI is not used: it needs the desktop app's runtime files.

**Models the runners use (the owner's rules of 2026-11-19, 2026-11-27 and 2026-11-30).** Each provider contributes its models across the light, medium and hard bands so every pool of the subscription is spent at its grade tier and cascades on quota holds.

| Provider (plan) | Light (grades 0-39) | Medium (grades 40-69) | Hard (grades 70-100) | Not used |
|---|---|---|---|---|
| Codex (ChatGPT Plus) | `gpt-6.2-sol` (`medium` 0-29), one pass at a time - the 2027-01-02 review cut it from 39: at grades 30-39 it ended 27 % `Broken` and 39 % self-yield (178 passes) against 89 % clean at 20-29 | - | - | astra, terra, luna - the owner's order of 2026-12-26: astra does not fit the plan's window, only Sol runs |
| Gemini (Google AI Ultra) | `gemini-helium-medium/high` (`gemini`, 0-29), `gemini-4-neon-low` (`gemini`, 30-39), `claude-sonnet-5-5-*` (`gemini-claude`, 0-39) | `gemini-4-neon-medium/high` (`gemini`, 40-59), `gemini-pro-orchestrator-neon` (`gemini`, 60-69), `claude-sonnet-5-5-*` (`gemini-claude`, 40-59), `claude-opus-5-5-low` (`gemini-claude`, 60-69) | `gemini-pro-orchestrator-neon` (`gemini`, 70-89), `gemini-pro-orchestrator` (`gemini`, 90-100), `claude-opus-5-5-*` (`gemini-claude`, 70-100) | `gemini-4-argon-*`, `gpt-oss-120b-medium` |
| z.ai (GLM Coding plan) | `glm-5.3-flash` - weaker, nearly free to the owner | `glm-5.3` - the record's model | - | `glm-5.4` - withdrawn by the owner on 2026-11-27: one or two requests spent the plan's 5-hour window |

z.ai takes the light grades only (ceiling 49): `glm-5.3-flash` at 0-19 (`low`, `high`), `glm-5.3` at 20-49 (`medium`, `high`,
`max`).
The `zai` record passes `--effort`, which z.ai's Anthropic endpoint takes as GLM's reasoning depth - `glm-5.3` and
`glm-5.3-flash` accepted `low` and `max` on 2026-11-20 - so its own `effort` is a real value (`high`), never
`default`, which the template would pass as is. z.ai documents `max` as its
default level and maps `xhigh`, `max` and `ultra` to it (docs.z.ai/devpack/latest-model). Its `[1m]` model-name suffix and
`CLAUDE_CODE_AUTO_COMPACT_WINDOW` are not set: the plain names are what the record was proven with.

Codex answers `codex debug models` with the catalog of its own client version: 0.165 lists `gpt-6.1-terra`, `gpt-6.1-sol`,
`gpt-6-astra`, `gpt-6-sol`, `gpt-6-luna` and the `gpt-5.6-*` family, while the VS Code extension's 0.169 also lists
`gpt-6.2-sol` and `gpt-6.2-astra`. A pass with `--model gpt-6.2-sol` on 0.165 ends with `The 'gpt-6.2-sol' model is not
supported when using Codex with a ChatGPT account` (checked 2026-11-19). `agy models` lists `gemini-4-neon-*`, `gemini-4-argon-*`,
`gemini-4-hydrogen-*`, `gemini-4-carbon-*`, `gemini-pro-orchestrator*`, `gemini-3.8-flash-*`, `claude-opus-5-5-*`,
`claude-sonnet-5-5-*` and `gpt-oss-120b-medium` for this account; one-word probes answered on `gemini-4-neon-low`,
`gemini-4-hydrogen-low` and `gemini-pro-orchestrator-neon`. `agy` 1.6.1 also lists
`gemini-helium-low/medium/high/xhigh` (checked 2026-12-19). The owner's registry gives each grade
its own step - the model and its effort rise inside a band, so 75 is Opus at `medium` and 95 is Opus at `max` with the
`ultracode` axis (parallel only on a ticket that carries the `**Parallel:**` flag) - and Codex's routes stop at 29: it takes
no medium or hard grade.

The z.ai pattern follows z.ai's error code list (1308, 1310, 1316-1321 `Usage limit reached` / `Limit Exhausted`, 1113
`Insufficient balance`, 1302 `Rate limit reached`); its observed limit message and reset time are recognized with the
shipped `+08:00` offset, and its detector is marked `proven`. A real z.ai pass that advances a ticket remains unverified.
The Gemini pattern matches agy's observed `Individual quota reached. .. Resets in 57h10m24s.` message
(`RESOURCE_EXHAUSTED`, exit 3), whose reset time is read; so is the span on Antigravity's usage page, `it will fully refresh
in 4 days, 6 hours` (days, hours, minutes and seconds, set apart by spaces, commas or `and`; the last such text of those
40 lines counts). That page names its time to the hour, so a hold may lift up to an hour early and the next real pass that meets
the limit parks the provider again. Both `gemini` and `gemini-claude` proved this detector on real passes on 2026-11-28,
so the detector is marked `proven`. When no reset time can be read, the provider is retried after `limitPollMinutes`.

Mistral Vibe has no `vibe -p`: the extension's only binary is `vibe-acp.exe`, an Agent Client Protocol server on stdio.
[vibe-acp-pass.ps1](vibe-acp-pass.ps1) is the smallest client that runs one prompt to its end - initialize, a session in
the repository, the `auto-approve` mode, the model, the prompt, and an `allow` for every permission request - and prints the
agent's text and tool lines as the pass log. The sign-in is Vibe's own (the Credential Manager entry `ai.mistral.vibe`);
no key is read or stored by the harness. The record runs it as `pwsh -File {harnessRoot}\portfolio\vibe-acp-pass.ps1`,
where `{harnessRoot}` is the runner's own `tools/harness` at launch, so the record outlives a plugin update. The model is
`glm-5-3` - GLM-5.3 hosted by Mistral (`zai-glm-5-3`); `zai-glm-5-3-flash`, `mistral-large-4-0-3` and `mistral-medium-3.5`
are the other values the extension offers, and `model` in the record switches it. Thinking is `high` (`low` is the
other). Exit codes: 0 the turn ended, 3 a limit (the line `[vibe] LIMIT reached:` carries the provider's own words, such as
`402 Vibe budget exhausted` or `Check your subscription`), 4 no message from the agent for 30 minutes, 1 any other failure.
The limit detector is `unproven`: it was built from the 402 answers in `~/.vibe/logs/vibe.log`, never from a spent budget
met by a pass, and Mistral gives no reset time, so a spent budget is retried after `limitPollMinutes`. Vibe trusts a folder
through `~/.vibe/trusted_folders.toml`; a pass in an untrusted repository still ran its tools in the check, and the harness
does not edit that file.

Muse Code is Meta's own agent CLI. [muse-exec-pass.ps1](muse-exec-pass.ps1) runs the installed binary's `exec --json`
with `--yolo` (no approvals, no sandbox, as the other records run) and `--contributor-mode off`, so the pass is not used to
train Meta's models. It takes `META_API_KEY` off the pass: that key has priority over the account sign-in and bills the
Model API by the token, while the subscription is a fixed monthly price. A key stored with `muse auth set` would do the
same, so store none. The record runs `muse-spark-1.3` and stops at grade 59, a `medium` ticket (`medium` effort to 29,
`high` to 59). Each run reports the used share of the subscription's short window and week with their reset
times: a failed run with a spent window ends on `[muse] LIMIT reached:` and `Resets in ..`, which times the hold. The
detector is `unproven` until a pass meets a spent allowance. Muse Code updates itself only when you run `muse`, never
inside a pass. A pass gets the canon's skills, session-start rules and guards only where the plugin is installed and
approved in Muse ([README.md](../../../README.md), "Install").

`gemini-plan` runs `opencode run --standalone --auto --model google-ai-plan/<model>#<effort>` on the pilot Google opened to
listed third-party agents (aistudio.google.com/docs/google-ai-plan-in-other-apps, announced to run through 2027-01-09). The
plan's monthly allowance for such agents is separate from Antigravity (`gemini`) and the Gemini app; Google publishes no size.
Know before you order it: the requests follow the Gemini API terms for unpaid services (prompts, code and answers are logged
and may be read by people), those terms do not say whether unattended runs are allowed, and Antigravity's sign-in must never
be reused here. Grades 0-29 run Gemini 4 Hydrogen (OpenCode 2.6.4 did not yet list Helium for the plan on 2026-12-19), 30-79 Neon, 80-100 Carbon; one pass at a time, because of a one-minute burst
limit that OpenCode retries by itself. A spent allowance names its reset, which times the hold; a sign-in that expired, a plan
no longer eligible and a signed-out OpenCode hold the provider with no reset time (retried every six hours) instead of failing
tickets - sign in again, then `pq agents -Release gemini-plan`. The detector is `unproven` until a pass meets one of them.

### A share of the weekly Claude limit for you - `pq reserve`

The robots and your own sessions draw on one weekly limit of the Claude subscription. The subscription is last in the
provider order, so the robots reach it whenever the other providers are held, and nothing stops them from spending the
rest of the week. `pq reserve` keeps a share of it for you (TASK-FLOW 0.70; both settings are off by default):

```powershell
pq reserve                        # the setting, this week's figure and whether the robots are stopped
pq reserve 30                     # keep 30%: the robots stop taking new passes on the subscription at 70% used
pq reserve 0                      # off (also: pq reserve off)
pq reserve -NoOpus on             # the subscription's robots take no opus route: hard tickets go to the other providers
```

The same two settings are in the Routes dialog of PQShell (Model Providers), with this week's figure beside them.

- **What stops.** Only new passes on the subscription (the agent `claude`): a pass already running finishes, the other
  providers are never touched. The worker's no-provider line and `pq agents` / `pq brief` say `weekly reserve 30% kept for
  the owner` with the reset time. At the reset time the cached figure is read again and the robots return by themselves.
- **Where the figure comes from.** Claude Code's own report: a one-turn headless run (`claude -p` with `--output-format
  stream-json`, haiku, no tools, about $0.0007 and 2 s) prints a `rate_limit_event` whose `seven_day` window holds the used
  share and the reset time - the figure of the usage screen. The robots' own passes run plain `-p` text and never see it, so
  `pq` takes one reading and keeps it five minutes in `run\claude-weekly.json` of the portfolio root, one process
  probing at a time. The probe runs with no API key or provider endpoint in its environment, so it reads the subscription.
- **An unreadable figure never stops a pass.** No `claude` on the PATH, no event, a timeout: the verdict is "not stopped,
  figure unread", `pq reserve` prints why, and the subscription is used as before.
- **No opus.** `-NoOpus on` takes the routes whose model names opus off the `claude` record: a grade above the last
  other route is passed over as above its ceiling (`claude: grade 75 above its ceiling 59 (no opus)`); a record with no
  routes refuses the level `hard`.
- **Where it is kept.** Two optional keys of the `claude` record in `repos.json`: `weeklyReservePercent` (0-95,
  `AgentWeeklyReserveInvalid` if invalid) and `noOpus` (boolean, `AgentNoOpusInvalid` if invalid); `pq agents
  -Settings -Json` shows them (`reservePercent`, `noOpus`) and `-Apply` takes
  `{"reserve":{"claude":{"percent":30,"noOpus":true}}}`. The registry check refuses anything else.

## Claude CLI mode check

A headless `claude -p` in a reduced ("bare") mode would run the robots without the plugin's guards and rules. So when the
version of the installed CLI changes, the worker makes one short stream-json call before the next pass: its init message
must show the `sza` plugin loaded, no plugin error for it and the claude.ai sign-in (`apiKeySource` `none`). Otherwise,
an unknown message format included, every record that runs the `claude` command is held, its rater is skipped, and
`pq status` and `pq agents` print the reason. Other providers go on. A failed check of the same version is repeated
after 15 minutes; the verdict is kept in `run\claude-mode.json` of the portfolio root.

## Other agents

`agentOrder` in `repos.json` is the spend order (Model providers above): for each pass the worker takes the first agent that
is not held, is under its `maxParallel`, whose `levels` admit the ticket's level (a spec without a Complexity line counts
as `medium`), whose `routes` take the ticket's grade (below) and that can reach the repository's pipeline. An agent without slash commands (`promptForm: file`) is told to
open the pipeline's command file - `.claude/commands/spec-all.md` for a repository whose prompt is `/spec-all {id}`, the
plugin's `skills/spec-to-audit/SKILL.md` for `/sza:spec-to-audit` - and follow it; a repository whose prompt is plain text
gets that text. A repository without a prompt of its own, or whose prompt names a command it does not have (no command or
skill file in the repository or in `~/.claude`), gets the shared default, `/sza:spec-to-audit {id}` with the
unattended-pass instructions, for every agent: an unknown slash command is not an error to the CLI, the child would read
it as plain text and improvise. The runner prints `prompt note` when it makes that swap. An agent other than Claude runs
the `model` and `effort` written in its record, unless its `routes` (next section) name others for the ticket's grade.

A record for Codex, beside the Claude record (once `agents` is present, Claude needs its own record too):

```json
"agentOrder": ["codex", "claude"],
"agents": [
  { "name": "codex", "command": "node",
    "argsTemplate": ["C:\\Users\\<you>\\AppData\\Roaming\\npm\\node_modules\\@openai\\codex\\bin\\codex.js", "exec",
                     "--model", "{model}", "-c", "model_reasoning_effort=\"{effort}\"",
                     "--dangerously-bypass-approvals-and-sandbox", "{prompt}"],
    "headlessMatch": "(?i)codex\\.js\"?\\s.*\\bexec\\b", "promptForm": "file",
    "model": "gpt-6.1-terra", "effort": "xhigh", "maxParallel": 2, "limitPollMinutes": 30,
    "limitDetector": { "kind": "exitText", "pattern": "(?i)usage limit|rate limit", "status": "unproven" } },
  { "name": "claude", "command": "claude", "promptForm": "slash",
    "argsTemplate": ["-p", "{prompt}", "--permission-mode", "{permissionMode}", "--model", "{model}"],
    "modelByComplexity": { "light": "haiku", "medium": "sonnet", "hard": "opus" }, "maxParallel": 5 }
]
```

The command is `node` with Codex's own script, because the `codex` on PATH is a PowerShell shim a process cannot start
directly. The record is the whole launch: `{model}` and `{effort}` come from the record, `{prompt}` from the repository. An
optional `env` object sets environment variables for the pass only (a value may name a variable as `%NAME%`, so a key stays
in your environment and never reaches the registry); the shipped `zai` record uses it. A pass whose output matches `limitDetector.pattern` in its last 40 lines, that exited non-zero and left the ticket's
status unchanged, has spent its provider's limit: the provider is held in `holds\<agent>.json` and the ticket goes to the next one. Exception (S0035): when a ticket is
`In Progress` and the primary provider in `agentOrder` has an active hold whose reset time is 15 minutes or less away,
the ticket waits for the primary provider's reset via temporary transient hold rather than delegating to fallback
providers (a free fallback agent may remain idle during the wait). Matched detector text is never stored in holds or
events.

### FileDO managed session host (`sessionHost`)

An agent record may carry an optional `sessionHost` object (`TASK-FLOW` 0.97 section 72 and 0.98 section 73) to launch
passes through FileDO's per-user managed session host instead of raw `ProcessStartInfo`, gaining live output streaming,
operator messaging, and polite turn-interrupt `halt`:

- `enabled` (boolean): turns host-backed launches on or off for this agent record.
- `profile` (string): named profile configured under `sessions.profiles` in FileDO's `cli-settings.json` (optional only
  when `enabled` is `false` and `reason` is non-empty).
- `reason` (optional non-empty string): explains why a direct-only agent stays off the session host.
- `graceSeconds` (optional integer `5`-`300`, default `60`): bounded wait for a wrap-up turn after `session interrupt`
  before forcing `session stop --grace 5s` (own Job Object process-tree kill).
- `filedoPath` (optional string): explicit path to `filedo.exe` overriding PATH / `FILEDO_CLI_EXE` discovery.

Every moved provider ships with `halt: "sessionInterrupt"` and default-off `sessionHost.enabled: false` so each one can
switch back independently to direct launch until `filedo.exe` is upgraded to a session-host build and
`sessions.enabled: true` is configured in `cli-settings.json`:

| Agent | Profile | Protocol | Notes (`envAllow` / rollback) |
| --- | --- | --- | --- |
| `codex` | `codex-pq` | `codex-app-server` | `node <codex.js> app-server`; canonical `envAllow` |
| `claude` | `claude-pq` | `claude-stream-json` | Omits `ANTHROPIC_API_KEY` and `ANTHROPIC_AUTH_TOKEN` so subscription passes never spend API credits |
| `claude-api` | `claude-api-pq` | `claude-stream-json` | Adds `ANTHROPIC_API_KEY` (expanded from `%ANTHROPIC_CREDITS_API_KEY%`) |
| `zai` | `zai-pq` | `claude-stream-json` | Adds `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_BASE_URL`, `API_TIMEOUT_MS`, `ANTHROPIC_DEFAULT_OPUS_MODEL`, `ANTHROPIC_DEFAULT_SONNET_MODEL`, `ANTHROPIC_DEFAULT_HAIKU_MODEL` |
| `gemini` | `gemini-pq` | `acp-stdio` | `agy acp --stdio --dangerously-skip-permissions` |
| `gemini-claude` | `gemini-claude-pq` | `acp-stdio` | `agy acp --stdio --dangerously-skip-permissions` (separate quota pool) |
| `mistral` | `mistral-pq` | `acp-stdio` | `vibe-acp.exe`; stays default-off pending `filedo:FILEDO-1934` live post-reset check; `enabled: false` switches back immediately to retained `vibe-acp-pass.ps1` |

Two agents stay direct-only (still counted in unified slots) with explicit `sessionHost.reason` values:

- `muse`: `enabled: false`, `reason: "muse-exec-pass.ps1 versioned installer wrapper; no FileDO structured adapter"`.
- `gemini-plan`: `enabled: false`, `reason: "opencode run --standalone; no FileDO structured adapter"`.

Example `codex-pq` entry in `cli-settings.json`:

```json
"sessions": {
  "enabled": true,
  "profiles": {
    "codex-pq": {
      "program": "<path-to-node.exe>",
      "args": ["<path-to-@openai/codex/bin/codex.js>", "app-server"],
      "protocol": "codex-app-server",
      "model": "gpt-6.2-sol",
      "envAllow": ["SZA_AGENT_ID", "SZA_AGENT_RUNTIME", "SZA_AGENT_MODEL", "SZA_QUEUE_INSTANCE",
                   "SZA_TICKET_SOURCE", "SZA_PASS_TICKET", "SZA_PASS_LEASE", "SZA_PASS_COMPILE_LOCK",
                   "SZA_PASS_PREAMBLE", "SZA_PASS_RESULT", "SZA_PASS_TEMP", "SZA_HARNESS_ROOT",
                   "SZA_PROJECT_ROOT", "SZA_PORTFOLIO_ROOT", "SZA_PASS_ALLOWED_DOMAINS",
                   "SZA_PASS_DOMAIN_MODE", "SZA_PQ_PERMIT_OWNER_PID", "SZA_PQ_PERMIT_REPO",
                   "SZA_PQ_PERMIT_ID", "SZA_PQ_PERMIT_PASS", "SZA_PQ_CROSS_AUDIT",
                   "SZA_PQ_IMPL_AGENT", "SZA_PQ_IMPL_MODEL", "SZA_PQ_CROSS_AUDIT_TRIGGER",
                   "SZA_PQ_CROSS_AUDIT_BOUNCE", "SZA_PQ_CONCURRENT", "SZA_PQ_AGENT",
                   "SZA_PQ_ROUTE_MAX", "SZA_PQ_AGENT_CEILING", "SZA_PQ_TICKET_GRADE",
                   "FORCE_PROMPT_CACHING_5M", "TEMP", "TMP"]
    }
  }
}
```

Repositories with a custom `envPrefix` should also list their prefixed agent variables in `envAllow`. When a host-enabled
pass cannot probe or start the session host, the runner falls back automatically to the direct launch path, prints
`launch backend: direct (fallback: <reason>)`, and records `launchBackend` (`direct` | `filedoHost`) and `fallbackReason`
on `pass.launch` and `runs.jsonl`. Fallback reasons: `exe-missing`, `disabled`, `too-old`, `host-disabled`,
`unknown-profile`, `host-refused`, `slot-full`, `memory-floor`, `env-not-allowed`, `depth-limit`, `session-limit`, `ipc-error`, and
`start-refused`. Secret values expanded from `env` are redacted before reasons or errors are logged. `memory-floor`
preserves exact MB numbers or `"unknown"` when physical memory cannot be read.

A full agent is not a spent one (moved from TASK-FLOW 0.57 in 0.80). An agent record may carry `costTier` (`flat`,
`subscription` or `metered`; `AgentCostTierInvalid` if invalid) and `spilloverFromMaxParallel` (true or false;
`AgentSpilloverInvalid` if invalid; without it, false for `metered` and true otherwise). An agent
whose flag is false never takes a ticket that an agent before it in `agentOrder` would take but for its `maxParallel`:
it is passed over (`agent.fallback` why `spilloverRefused`) and the ticket waits for the busy agent's slot, checked
again every 5 seconds (TASK-FLOW 0.65) - unless another agent of the order is free for other work, in which case the
worker takes the next ticket. While waiting for a busy provider's slot, the worker records its wait note (`waitAgent`,
`waitAgents`, `waitSince`) in `run\worker-<k>.json` and prints its queue position (`waiting for a gemini slot, first in
line`). When a slot frees, the worker finishing a pass gives way once for up to 15 seconds if a live, unstopped,
unassigned worker has waited longer, so the longest waiter takes the freed slot first. A held agent, a stopped one, or
one whose level, ceiling or pipeline form keeps it from the ticket hands the ticket on as before, so a spent provider
still falls through to the next one at once.

### Grades, routes and the rater

A spec's `**Complexity:**` line may carry a grade from 0 to 100 (moved from TASK-FLOW 0.32/0.71 in 0.80), judged on
three axes - breadth (files, repositories, surfaces), unknowns (open research/decisions), and error cost (shared
contract, release, irreversible step): 0-39 is `light`, 40-69 `medium`, 70-100 `hard`, a legacy single digit `d` reads
as `d*10+5`, and a line that still names a word reads as 15, 50 or 80. `75 pinned - <reason>` is the owner's own grade,
which no tool rewrites. The registry carries `gradeScale: 100` (`GradeScaleInvalid` for any other value); a registry
without it reads legacy `max` as `max*10+9` (`9` as `100`) and `escalateBy` as `escalateBy*10`. An agent record may
carry `routes`, rows of `{ max, model?, effort?, parallel? }` with `max` strictly rising (`AgentRoutesInvalid` if
malformed): the first row whose
`max` is at or above the ticket's grade serves it, with that row's model and effort when it names them, and the last row's
`max` is the agent's ceiling. The worker passes over an agent with no row for the grade (`agent.fallback` why
`aboveCeiling`) and takes the next one of `agentOrder`; a ticket no agent may take waits (`dispatch.skip` why `noAgent`). A record without `routes` takes
every grade (ceiling 100) and launches as before. A `claude` pass on an `Implemented` or `BlockNeedUserTest` ticket is an audit: it
takes neither the row's model nor its effort, and the log and the console name none for it.

A grade is written `<0-100>[ pinned] - <reason>`; anything else (`5pinned`, `7-9`, `5 (medium)`, `101`) is no declaration.

```json
"agentOrder": ["zai", "gemini", "codex", "claude"],
"agents": [
  { "name": "zai", "routes": [ { "max": 49 } ], ".." : ".." },
  { "name": "gemini", "routes": [ { "max": 69 } ], ".." : ".." },
  { "name": "codex", "routes": [ { "max": 39, "effort": "medium" }, { "max": 69 } ], ".." : ".." },
  { "name": "claude", "routes": [ { "max": 29, "model": "haiku" }, { "max": 59, "model": "sonnet" }, { "max": 100, "model": "opus" } ], ".." : ".." }
],
"raters": [
  { "name": "haiku", "command": "claude", "model": "claude-haiku-5-5" }
],
"escalateBy": 20
```

With `raters` present, a ticket whose line is absent, unrecognised or the capture default is graded once before its pass
(one worker at a time per ticket; a second one waits and asks nothing):
the first rater record that answers in time with a valid JSON grade wins (`confidence: low` caps the starting grade at 50
so a thin ticket starts below `hard`; TASK-FLOW 0.66, 0.71), the line becomes
`**Complexity:** <n> - rated by <model> (<confidence>): <reason>`, and `ticket.complexity` (by `rater`) records it. The
prompt is `rater/RATER_PROMPT.md` beside this guide plus the first 16 000 characters of the spec; before the ticket it carries the ladder
of what each grade launches now - for contiguous ranges across grades 0-100, the first agent of `agentOrder` whose route takes it, with its model,
effort and parallel axis - so the rater sees what a grade one step too high costs. Limit holds do not enter that ladder:
the grade is written into the spec for good and must not follow a quota that resets in hours. A record without `argsTemplate` runs
`claude -p --model <model> --tools "" --strict-mcp-config --no-session-persistence` in a temporary folder, the prompt on
the standard input, so the rater gets no tools and never reads the project. `timeoutSeconds` (10-600, default 120) covers sending the prompt and
receiving the answer. No valid answer
from any record leaves the line alone and the ticket runs at the grade 50 (`rater.fail`). The write keeps the file's
byte-order mark and every line end, and a file that is not UTF-8 is left untouched. A pass that ends `child-failed`
(unless it moved the ticket to a status other than `Broken`, TASK-FLOW 0.58),
`no-progress` (spelled `no-progress-or-claim-lost` in rows written before TASK-FLOW 0.51) or `timeout`, or leaves the ticket `Broken`, raises a numeric,
unpinned grade by `escalateBy` (default 20, at most 100; 0 turns it off), so the next pass goes to an agent that takes the
higher grade. Nothing is raised when the pass changed the grade itself, ended `ceiling-hit` (TASK-FLOW 0.56), or ended neutrally: `limit-hit`, `launch-failed`,
`claim-lost-before-launch`, `provider-error`, or the owner's halt or kill.

`rate-ticket.ps1 -Project <key> -Id <id>` runs the rater by hand and prints the grade (`-Write` writes it,
`-PromptOnly` prints the prompt without a model call). `-Anchors <file.json>`, a list of
`{ "project", "id", "expected" }`, prints how many of the rater's grades agree with the expected ones within one - the
report that decides which model rates. Every row is a model call.

**Rating ahead (CANONR-1261).** While a worker runs a pass or waits, at most once a minute, it starts one hidden
`pre-rater.ps1` that rates the next `rateAhead` ungraded tickets of `PORTFOLIO_QUEUE.md` (top-level key of `repos.json`,
0-20, default 5, 0 turns it off), so a pickup finds the grade already written. It skips disabled, held and stopped
repositories, `Block*` tickets, a ticket a live worker or a lease file names, a spec written in the last 2 minutes and a
ticket whose background rating failed within the hour. A grade that a model wrote and whose spec has changed since (the
owner hash in `run/pre-rate.json`) is rated again; a pinned, escalated or hand-written one never is. Its
`ticket.complexity` events carry no worker. `pre-rater.ps1 -DryRun` prints the list and calls no model.

**Parallel passes (moved from TASK-FLOW 0.33 in 0.80).** A `claude` route row may also carry `"parallel": "ultracode"`
(`AgentRoutesInvalid` on another agent or value); no row carries it
unless the owner writes it. A pass is then a workflow (several agents side by side) only when the ticket's spec carries
`**Parallel:** <the independent parts>` among its header lines (first 40 lines; empty, `no`, or `none` is no flag) - written by the pass that plans those parts or by the
owner, never by the rater - and the ticket is at a build stage (`Approved`, `Tactical`, `In Progress`, `Partial`,
`Broken`). A spec pass and an audit stay single. The runner (`run-spec-queue.ps1 -Parallel ultracode`) leaves the prompt
`/spec-all <id>` as it is and appends the opt-in to the child's system prompt (`--append-system-prompt`), capped at 10
agents; a template that already carries that flag keeps its own text after the opt-in, and a CLI that does not list it
runs the pass single and says so. The request to grade an ungraded ticket travels the same way. `pass.launch` records the
`parallel` the worker asked for. Read the first such pass's cost in `runs.jsonl` before turning it on widely.

```json
{ "name": "claude", "routes": [ { "max": 29, "model": "haiku" }, { "max": 59, "model": "sonnet" }, { "max": 100, "model": "opus", "parallel": "ultracode" } ] }
```

### Active launch lane and honest self-yield

Moved from TASK-FLOW 0.73 in 0.80 (`EVENTS.md` section 24). Every unattended pass receives a brief single-line active
lane and honest-yield notice (`<= 320` characters) naming its active provider, model, ticket grade (`0-100`), and
route ceiling (`0-100`).

- **Launch env and injection:** `pq` passes `SZA_PQ_ROUTE_MAX`, `SZA_PQ_AGENT_CEILING`, and `SZA_PQ_TICKET_GRADE`
  (beside `SZA_PQ_AGENT`; dropped when unset, with `SZA_PQ_ROUTE_MAX` carrying any active audit cap). Standalone
  `run-spec-queue.ps1` falls back to band ceilings (`light`: `39`, `medium`: `69`, `hard`/undeclared: `100`). Non-slash
  prompts append the line to prompt text; slash prompts pass it via `--append-system-prompt` (omitted with a notice if
  unsupported).
- **Honest-yield procedure:** on (1) scope above the route ceiling, (2) two failed repairs, or (3) a core criterion
  unverifiable at the active tier (other than a missing build, stage or device), the agent raises an unpinned
  `**Complexity:**` by at least `+20` (and above `routeMax` for lane overflow below `100`, capped at `100`; pinned
  grades stay untouched with the recommendation in `## Last Audit`), sets `Partial` or `Broken` via `update.ps1`,
  records `Self-yield:` or `Escalation:` in `## Last Audit`, and exits `0`. Lowering a grade on yield or pushing
  incomplete work into closing statuses via empty `RELEASE`/`MANUAL` counts is prohibited.
- **`self-yield` classification and neutrality:** recorded when the child exits `0` with no higher-precedence outcome,
  `statusAfter` is `Partial` or `Broken`, an unpinned grade strictly rose by `>= 20` (or to `100`), and `## Last Audit`
  is non-empty. Treated as neutral by idle runs (`batch/_idle-runs.ps1`, PQShell), thrash/quarantine (`offer-limit.ps1`),
  rater escalation (`rater.ps1`), loop (`selfYield` in `pass.end`, no `ticket.dropped`, `ticket.complexity` `by:
  'selfYield'`), and analytics (excluded from `okShare` failure denominators). Automatic `escalateBy` remains the safety
  net for models that fail to yield.

### Ticket agent lane (`**Agent:**`)

A ticket header (within the first 40 lines of the spec) may pin the ticket to one or more exact provider names from
`repos.json` (`TASK-FLOW` 0.108):

```markdown
**Agent:** local
**Agent:** local, codex - keep on local or codex
```

- **Strict lane, no spillover, no escalation:** selection filters `agentOrder` to the declared names (preserving
  `agentOrder` precedence); `any`, `none`, or an empty value leaves routing unrestricted. When every declared lane
  provider is busy (`maxParallel`), held on limit, stopped, in an owner window, above its route ceiling, or missing
  from `agentOrder`, the ticket never spills over to another provider - workers pass over it when another provider is
  free, or wait in place when none is. Post-pass `escalateBy` score bumps and spec writes are suppressed for
  lane-pinned tickets.
- **Cross-audit:** cross-model audit stays inside the declared lane and requires a distinct in-lane reviewer; a
  single-provider lane is skipped (`noQualifyingReviewer`) rather than crossing to an outside provider.
- **Telemetry:** `pass.launch` events and `runs.jsonl` rows record `agentLane` with the declared names in spec order.
- **Visibility:** `pq status` prints a `Waiting for lane:` (or `Agent lanes:`) summary line and exposes structured
  `agentLanes` in `pq status -Json`. `PORTFOLIO_QUEUE.md` shows `[agent:<lane>]` in the row tail after status (before
  any `# pin` or owner comment), and `pq order list` / `pq arrange` includes `; N waiting for lane (<lane>)` in its
  summary line when lane-pinned rows are present.

### Route breaker

Moved from TASK-FLOW 0.75 in 0.80 (`pq breaker` replays it read-only over `runs.jsonl`). A route is one `(agent,
model)` pair.

- **Trip, hold, and probe:** over the route's last `window` (default `20`) judged passes (`ok`, `no-progress`,
  `self-yield`, `child-failed`; limit, ceiling, resource, and interrupted outcomes are excluded), the route trips when
  `no-progress` reaches `noProgressShare` (default `35%`) or `self-yield` reaches `selfYieldShare` (default `50%`).
  A tripped route is skipped for `holdHours` (default `6`; `agent.fallback` `why` `routeBreaker`, one `route.trip`
  event, named in `pq status`). After the hold, one probe pass runs; a probe that is neither `no-progress` nor
  `self-yield` reopens the route with an empty window, otherwise it is held again.
- **Guards and settings:** while a route is held, a `no-progress` pass does not trigger `escalateBy`. A pick whose
  score differs from the spec header's grade is not launched (`dispatch.skip` `why` `scoreMismatch`). Optional registry
  object `routeBreaker` (`enabled`, `window`, `noProgressShare`, `selfYieldShare`, `holdHours`) overrides defaults;
  state is derived from `runs.jsonl` alone.

### Independent cross-model audit - `pq cross-audit`

Opt-in, grade-triggered review by a second model before closing work stays trusted (moved from TASK-FLOW 0.74 in 0.80,
`EVENTS.md` section 25). It is **off by default** (`enabled: false`):

```powershell
pq cross-audit                  # settings, counts, and pending/skipped/capped lists (-Json supported)
pq cross-audit on               # enable crossModelAudit.enabled in repos.json (off disables it)
pq cross-audit <repo:id>        # manually queue/re-queue a closed ticket (bounces reset to 0)
```

- **Registry defaults (`crossModelAudit` in `repos.json`):** `enabled: false`, `minGrade: 50`,
  `auditCheckFreeImplemented: true`, `allowSameProviderStronger: true`, `allowMetered: false`, `maxBounces: 2`
  (`CrossModelAuditInvalid` if malformed).
  Pending and terminal entries live in `run\cross-audit.json` (terminal history pruned to the newest 500);
  `pq status` and `pq brief` show a one-line summary.
- **Trigger & read-only pass:** an `ok` implementation pass moving an active ticket to `Implemented`, `Verified`
  or `BlockNeedUserTest` queues a review when `grade >= minGrade`, or when it closes to `Implemented` with zero
  qualifying executed checks (while `auditCheckFreeImplemented` is true). The reviewer runs read-only with
  `SZA_PQ_CROSS_AUDIT=1` (plus `SZA_PQ_IMPL_AGENT`, `SZA_PQ_IMPL_MODEL`, `SZA_PQ_CROSS_AUDIT_TRIGGER`,
  `SZA_PQ_CROSS_AUDIT_BOUNCE`; resource level `edit`, no build/emulator token contention) and bypasses cheap-audit
  model caps. Clean sign-offs stamp `**Cross-audit:** PASS` (`cross-audit-pass`); contract, functional, or
  missing-proof findings bounce to `Partial`/`Broken` (`cross-audit-bounce`), capped at `maxBounces` (`capped`).
  Both outcomes are neutral (no idle hold, thrash/quarantine, escalation, or `ticket.dropped`), and `runs.jsonl` rows
  carry optional `passKind: 'cross-audit'` and `crossAudit` summary. A failed reviewer pass retries at most once
  (`auditAttempts >= 2`) before `skipped` (`skipReason: auditFailed`).
- **Quota impact:** low-grade verified tickets stay single-pass (no reviewer run unless check-free `Implemented`
  triggers it), and agents with `costTier: "metered"` are excluded by default (`allowMetered: false`).
- **Fallback behavior:** the selector prefers a distinct non-metered provider in `agentOrder`, then a strictly
  stronger route row on `implementerAgent` when `allowSameProviderStronger` is true. If a structurally eligible
  reviewer is only temporarily unavailable (limit hold, weekly reserve, `maxParallel`, `spilloverRefused`, or
  stopped), the entry stays `pending` (deferred). If no second provider or stronger tier exists, the entry is
  marked `skipped` with `skipReason: noQualifyingReviewer` (`auditFailed` after failed retry exhaustion or
  `readOnlyViolation`; `reopened` if the ticket moved back to an active status).

## Waiting

When nothing is offerable the worker does not rank again every minute. The wait costs no agent and no picker: once per
`pollSeconds` it compares the sizes and write times of the files a change in which could matter - per enabled repository the
ledger, archive, ticket queue, ready and done files, the names of the files in its lease folder (a lease's own heartbeat is
not a change, a claim or a release is), its shared stop file, and the spec file of every ticket it has dropped; and the
registry, `PORTFOLIO_QUEUE.md`, the folder of provider holds and the resource tokens. A change is acted on after one more
quiet poll (you who just captured a Draft may still be editing it), so a ticket is taken within about two polls of its
change; while busy robots keep every poll changing, the rank runs after the third changing poll. With no change a rank still runs every tenth poll, because some eligibility is a matter of time (a provider's limit,
your occupancy window), and every poll while the worker itself holds something back for a moment. The worker says why it
waits, once per change: `waiting for tickets (poll 60s) - nothing offerable: held 2, frozen 1, occupied 1, dropped 2`. Three
of those words say why a whole project is not worked: `held` - the registry's `hold` flag or a row under `hold` in
`PORTFOLIO_QUEUE.md` (`pq list` says which, `pq release <key>` lifts it); `frozen` - the project's own queue stop file
exists (`PQ Dry-run` prints it as `skip <key> - stopped`); `disabled` - `enabled` is false in `repos.json`.
`wait.enter` carries the counts under the event catalog's names, where `held` also covers the frozen projects and a
disabled one is not counted; `poll.change` names what changed, and one `poll.summary` per hour counts the polls, the
changes, the
ranks skipped as unchanged and every rank of the hour with its time (`pickerCalls`, `pickerMsAvg`, `pickerMsMax`).

## Stopping

`pq stop` writes a stop file in the portfolio root; the workers read the stop files every second, and a waiting worker at
once. The default is `STOP`, every worker, level `pass`: each worker ends after the pass in progress. Levels (`-Level`):

| Level | What happens |
| --- | --- |
| `drain` | take no new ticket; the ticket whose pass was in flight goes on with its next passes while they move it, then the target stops |
| `pass` (default) | no new pass, not even the next one of the same ticket; the passes in flight end, then the worker ends |
| `halt` | end the pass now; for host-backed agents with `halt: sessionInterrupt`, sends `session interrupt`, a wrap-up `session message`, waits up to `sessionHost.graceSeconds` (default 60), then calls `session stop --grace 5s` (own Job Object tree kill), recording `pass.halt` with `signal: "sessionInterrupt"`, `grace`, and `degradedToKill`; for `halt: none` or direct passes, kills at once |
| `kill` (`PQ Stop Kill`, `-Kill`) | kill the process tree of the pass now |

A target narrows it: `-Worker <n>`, `-Repo <key>`, `-Agent <name>` or `-Ticket <key:id>` (one of them). While the file
exists the target gets no new work and its passes stop at the level; once nothing runs under it any more the file is deleted.
A repository stop leaves the repository on hold (`pq release <key>` clears it); the others leave nothing, the target is
eligible again at the next pick, and a ticket you want kept out is held (`pq hold`). Exit 0 when the request was recorded,
2 when nothing matched the target (unknown repository, agent or ticket key, no worker with that slot), 3 when no worker
is running at all (nothing is written). `drain` continues the ticket in flight under every target: a `STOP` or a worker
stop then ends the worker, a repository, agent or ticket stop is honoured and the worker takes other work. A `pass`, `halt`
or `kill` stop over the same ticket wins over the drain.

Each worker kills the process tree of its own pass and nothing else - a local runner's agent and a session of yours in any
repository are never touched. A halted or killed pass is journalled as `halted` or `killed`, the lease the pass made is
released so the ticket is offered again at once, the build and emulator tokens it held are released, the code and build
locks dead processes left in the repository are cleared by `locks/clear-agent-lock.ps1` without `-Force` (a live holder is
kept; `locks` in `pass.halt` / `pass.kill`), the repository's ledger is validated (`validate`), and the files git reports
changed since the pass began are listed in the worker window (`changedFiles` counts them); its status stays where the agent left
it, and a stop never decides a status. Ctrl+C in a worker window ends that worker and its pass tree at once and releases
the lease the same way; the interrupted pass writes no `runs.jsonl` row (its `pass.launch` has no `pass.end`). Starting a
worker with a `STOP` present clears it and says so; if workers from the previous stop are still draining, the start exits 3
instead. A stop of one worker slot that an earlier run left behind is cleared when a worker takes that slot.

`pq pause` makes every worker launch no new pass (`paused - pq resume continues`); passes in flight finish, a stop still
ends a paused worker, and the pause outlives workers until `pq resume`. `pq status` shows the stop files, the pause and the
workers.

## Following a pass and reading the numbers

`pq tail [<key:id>] [-Worker <n>]` follows what the agent of a running pass is doing (`> the agent's words`, `. Read path`
for a tool it called, `! text` for a tool error); it ends with the pass or on Ctrl+C and never touches the pass. For a
pass launched in `filedoHost`, `pq tail` and the worker live view read incremental output straight from the session host
(`filedo session output`, falling back to `sessionLogPath` on IPC error) instead of searching CLI-private rollout or
transcript files, and switch automatically if the active-child record reports `filedoHost` or falls back to `direct`.

`pq message [<key:id>] [-Worker <n>] -Text <msg> [-Sender <id>] [-Json]` delivers an operator or script message into a
running `filedoHost` pass (steering the active turn when supported), prints the delivery mode and sender attribution, and
emits `pass.message` without logging the raw message text. It refuses direct/non-host passes (`NotSessionHost`, exit 3)
and missing targets (exit 3).

The worker window follows its own pass the same way, with no second window: every two seconds it prints the new records of
the pass's live file, each with the time (`> the agent's words` in white, `. Read path` or `. Shell command` for a tool it
called, `. Edit path` for a patched file, `!` in red for a tool error or a failed exit, `(+n more)` when a burst was cut at
30 lines). Three sources are read: the session transcript of a Claude-CLI pass (the `claude` and `zai` agents), the
`rollout-*.jsonl` file a Codex pass writes under `~\.codex\sessions\<yyyy>\<MM>\<dd>\` (`CODEX_HOME` moves it) - the one
whose first record names the repository as its working folder and `codex_exec` as its originator, whose prompt names the
ticket, and which was made after the pass began; a newer one of the same ticket (a second launch) is followed from its
start - and the `transcript_full.jsonl` file an `agy` pass writes under `~\.gemini\antigravity-cli\brain\<id>\.system_generated\logs\`, matched by start time, repository path and ticket id. A Claude session that existed before the pass began is shown from its end, never replayed; a new session of the same
ticket (a context handoff) is shown from its start. The `pass <instance> <id> - still running` line then appears only after
a minute with nothing printed, and it is the only sign for a Mistral pass (Mistral's file was not looked at). `SZA_PQ_FOLLOW=0` in the worker's environment turns the view off and restores
the minute line alone. The view only reads: it holds no lock, writes nothing, and a failure in it ends the view, never the pass.

| Command | Shows |
| --- | --- |
| `pq brief` | compact development status for chat: live workers, provider limits, deduplicated owner questions and actions (status-note `DO:` items split on `; DO:` first, older spec `DO:` lines folded into a count), inbox counts, the three largest chain roots, the five oldest stalled tickets, recorded release reviews (one per channel; older versions that a newer pending, submitted or live event superseded are folded into a closing `(+N superseded, see pq releases)`), the forum threads due for an update (a `forum-` channel whose version is not the live GitHub one, a month after its last post; absent when none is due, and `pq releases` shows the day for the others), a `closed without a build:` line naming every project with 10 or more `Implemented` tickets since its last recorded build (count, date and kind of that build), and phone inbox backlog and watcher state; a `Night runs:` block naming every watched project and saying why one is not green (also in `pq status`) |
| `pq inbox [-Json]` | what waits for the owner across all projects: one line per kind (count, oldest age, the command that clears it), then the tickets with id, age and note; `BlockByOtherTask` as chain roots, then the held blockers |
| `pq breaker [-Since t] [-Until t] [-NoProbe] [-Json]` | the route breaker replayed over `runs.jsonl`, read-only: each agent and model that would have tripped, when and why, and the passes and minutes held back. A route trips at 35 % no-progress or 50 % self-yield over its last 20 judged passes, is skipped for 6 hours, then gets one probe pass; while it is held a no-progress pass raises no grade, and `pq status` names it. Settings: the optional registry object `routeBreaker` (`enabled`, `window`, `noProgressShare`, `selfYieldShare`, `holdHours`) |
| `pq report [-Days n]` | the last n days (7): passes, moved and ok shares, outcomes, ending statuses overall and by agent, entries and exits for owner-waiting statuses (from `ticket.transition` events split by actor, falling back to run rows when no transition events exist), closed without a build per repository (counted from the ledgers), per project the unshipped count and oldest date, the share of passes and dollars that went to tickets shipped within the window (or `no shipment records`) and the new tickets by kind, tokens and a list-price estimate by repository, model and outcome, the passes each registered repository's own R0 made outside pq (its `runs-mono.jsonl`, in the same window, counted apart from the pq figures, with any journal that could not be read named), the splits by agent, model, complexity and repository (only where n is at least 5), waiting, occupancy, resources, stops, robot-filed tickets (including `throttled` and `critical exempt` counts from `intake.robotThrottle`), the `queue flow` section (per-project and `total` rows with `created`, `robot`, `finished`, `net`, `net/day`, and `[growing]`/`[shrinking]`; JSON `queueFlow.projects`, `queueFlow.total`, `queueFlow.skipped`), limits, log health and the open findings; `-Json` for the object |
| `pq problems [-Days n]` | the open findings only, severity first, each with the events or run rows behind it: `PQ-RACE01` (a lost claim), `PQ-SAFE02` (the robot-filed cap), `PQ-LIMIT01` (a guessed hold longer than six hours), `PQ-THRASH01` (offers that advanced nothing), `PQ-RES03` (a token waited on for 30 minutes), `PQ-XREPO01` (a blocker cycle), `PQ-DATA01` (a log gap or error), `PQ-COST02` (`light` that needed three passes), `PQ-ADOPT01` (a repository far below the median); and a `stale hold:` line for a whole-project hold row whose comment says the project has no ticket queue while it now has one. The registry's `analysis.thresholds`, named by finding id, moves the threshold of `PQ-LIMIT01` (hours, 6), `PQ-THRASH01` (offers, 3; the loop's own bound stays 3 in 24 hours), `PQ-RES03` (minutes, 30), `PQ-COST02` (percent, 30) and `PQ-ADOPT01` (points, 25); a value that is not a number is ignored |
| `pq trace <key:id>` | every event of one ticket in time order, grouped by pass |
| `pq export [-What runs|events] [-Format jsonl|csv] [-Days n]` | the run rows (default) or the events, to stdout |
| `pq compare [-By canon|plugin|registryHash|profileHash|agent|model|complexity|repo] [-Days n]` | the run rows split by that field in the order its values first appear, with n, ok share, and a verdict between the last two values: `better` or `worse` at 15 points and n of at least 5 each, else `no evidence` |

The briefing reads local state and shows its collection time. It keeps submitted and pending review versions
as recorded in the release ledgers and reads the watcher state for the configured phone inbox. The
[portfolio queue skill](../../../skills/portfolio-queue/SKILL.md#overall-environment-status-from-chat)
uses the briefing for status requests from chat.

The history reports read `runs.jsonl` and the event files. `pq report` also reads the ticket ledgers and the
release ledgers. These commands are read-only. The finding lifecycle
(`finding.open` and `finding.close`), the daily digest and the `from-telemetry` tickets are not built.

Ending statuses count passes, not unique tickets. An unchanged status is neither an entry nor an exit;
where either endpoint is missing, no transition is counted. Missing ending statuses and agents are shown as
`(unknown)`. `Implemented` appears with the owner-waiting statuses because it waits for an audit.

**Closed without a build** counts, per repository, the tickets that stand at `Implemented` and whose ledger row was
written at or after the minute of the newest build in the repository's release ledger (`builds.json`: any package,
flavor or kind). It is counted at report time from the ticket ledgers and the release ledgers; no pass is asked and no
run row is read (TASK-FLOW 0.36 withdrew the run row's `built`). A line reads `N of M at Implemented (last build
<date>)`. A ticket whose row was written again after the build for another reason is counted too, so the figure errs
high, never low. A repository prints `not available` with the reason (`no release ledger`, `no build recorded`,
`ticket ledger not read`) until it keeps a release ledger and has recorded a build; `pq releases` shows which ones do. The build that resets the figure is the newest of any kind (TASK-FLOW 0.36 rule 23), so `pq brief` and `pq status` show its kind: a debug or test build resets it too.

**Usage** is read once per launch from the Claude transcript the runner chose by session id, with every file under
`<session>/subagents/`, each request counted once by its `requestId` (falling back to `message.id` or
`(timestamp, model, output_tokens)` with `complete=false` when `requestId` is absent, such as Z.AI transcripts); a
pass sums its launches (context handoffs too) and counts a repeated session once. The list-price estimate uses the dated
local snapshot `tools/harness/batch/model-prices.json` (`priceAsOf`, alongside `claude-prices.json`), covering Claude,
OpenAI/Codex, Google Gemini 4 and Z.AI/Mistral GLM-5 models copied from provider pricing pages; nothing is fetched at
run or report time. It is an estimate, never an invoice: subscription use is not billed at these prices.
Codex rollouts (`tokens` from the rollout file), `agy` transcripts (`input`, `output`, `cacheRead` and `requests` from
`transcript_full.jsonl`) and Mistral Vibe ACP logs (`[vibe] USAGE {...}` footer from `vibe-acp-pass.ps1`) carry
`complete=false` and are priced when every observed model and needed token rate exists in the snapshot; a pass without a
transcript or footer shows as no usage, a corrupt or unattributable record marks the usage incomplete and leaves cost
unknown, and a model missing from the snapshot, fast mode, a cache write without its split or an unknown inference
region leaves the pass unpriced. Each of these is counted and printed as unknown, never as zero. Rows written before
2026-11-12 carry none of these fields.

A repository's own queue stop works on the portfolio too. While its shared stop file (`temp/STOP-SPEC-QUEUE`, written by
its `rs` or by a release freeze) exists, `pq` takes no ticket there and `PQ Dry-run` prints `skip <key> - stopped`; it
starts again once that file is gone (the freeze lifts, or you delete it or start the repository's own runner).

## The safety net

`snapshot-repos.ps1` writes the whole tree of every registered repository (tracked and untracked, ignored files left
out) into a private ref, `refs/backup/autosnap/<yyyyMMdd-HHmmss>`. Files, the index, HEAD and branches stay as they
were, an ordinary push never carries the ref, an unchanged tree is skipped and refs older than `keepDays` are dropped.
`install-snapshot-task.ps1` runs it every 15 minutes. The runner also takes one after each pass, named
`<stamp>-<ticket>-<pass>`, so `git diff` between two of them shows what the ticket did. Restore one file with
`git show <ref>:<path>`.

Git ignores the ticket folder, so the same timer writes the ticket texts (`*.md` and `*.jsonl` below `paths.specsDir`,
byte for byte, no pictures) into refs of their own, `refs/backup/tickets/<yyyyMMdd-HHmmss>`. Restore a ticket or a whole
ledger with `git show <ref>:PLAN/<file>`, and list what a snapshot holds with `git ls-tree -r --name-only <ref>`. These
snapshots and the whole backups are what protects tickets. The store of `pqtickets` is in neither: it is built again
from those files and `runs.jsonl` in under a minute, by itself, when it is missing or damaged.

`pq doctor` and `pq brief` warn when the newest snapshot, the newest snapshot of the ticket texts or the newest whole
backup of a repository is older than `maxAgeDays`, and when an unfinished backup file has no whole backup after it. An unchanged tree counts as covered at
the timer's last run (`safety-net-seen.json`). The machine's values live in
`<portfolio root>\safety-net.json`: `backupDir`, `maxAgeDays` (2), `keepDays` (7), `noBackup` (repository keys),
`forceInclude` (ignored folders to keep, by key), `extraRepos` (key to path) and `afterPassOff` (folder names whose
after-pass snapshot takes 5 s or more).

Both also warn when a watched drive runs low (`WARN <drive> disk - ..`); `pq doctor` prints `PASS disk` when none does.
Watched are the drives of the registered repositories, `extraRepos`, `diskGuard.extraPaths` and the set, existing
`GOCACHE`, `GRADLE_USER_HOME`, `NUGET_PACKAGES` and `SZA_PASS_TEMP` folders. `diskGuard` in the same file holds
`warnFreeGb` (20), `stopBuildFreeGb` (10) and `extraPaths`.

`trim-dev-caches.ps1` (`-DryRun` by default, `-Apply` deletes permanently) removes Go build cache entries older than
`goCacheMaxAgeHours` (48) and top-level folders of `buildScratchDirs` untouched for `buildScratchMaxAgeDays` (3).
Settings are `diskGuard.trim`: `enabled`, `intervalHours` (6), `trimGoCache`, `goCacheDir` (else `GOCACHE`),
`goCacheMaxAgeHours`, `buildScratchDirs`, `buildScratchMaxAgeDays` and `keepPatterns` (wildcards). When `enabled`, the
snapshot timer applies it every `intervalHours`, and on every run while a watched drive is low. Never deleted: anything
inside a registered repository, `extraRepos`, `backupDir` or the delivery root, and any folder holding `.git`, `PLAN`,
`evidence`, `RELEASES.md`, `.keep` or a link.

The same run then calls `clean-repo-temps.ps1 -Apply` (without `-Apply` it only reports): the retention cleaner
[clean-temp.ps1](../temp/README.md) over the temp folder of every registered repository that has a profile. Closed
tickets' folders and stale items are archived, later compressed, later deleted; open tickets, leased tickets, live
state, git trees, links and folders named by a running process stay, and `mapping.txt` files are saved before an
archive is deleted. Settings are `diskGuard.trim.repoTemp`: `enabled` (on while the trim is enabled), `minIdleHours`
(48: a closed ticket's folder written later stays), `maxMinutes` (4: no further repository is started, the next run
goes on), `skip` (repository keys) and `archiveAfterDays`, `compressAfterDays`, `deleteAfterDays` (else each
repository's own `temp` block, 7/30/90). Archiving frees no space; compressing and deleting do, so shorten those two
for a small drive. Each repository changed gets a `repo-temp` line in `safety-net.log`.

Below `stopBuildFreeGb` on the drive of a repository or of a build cache (`extraPaths` only warn) a pass that builds -
a `build` or `emulator` ticket, or any ticket of a repository with `commands.compileCheck`, a cross-model audit
excepted - is held: `dispatch.skip` `disk-low`, `resource.wait` `disk` (`held` = free GB, `cap` = the threshold), a
line naming the drive, and a new look on the transient window. `with-build-permit.ps1` runs nothing there and exits 3.

## Where things are

The portfolio root is `SZA_PORTFOLIO_ROOT`, else `%USERPROFILE%\.sza\portfolio`. It is outside every repository and never in git.

| File | Holds |
| --- | --- |
| `PORTFOLIO_QUEUE.md` | file one: the owner's order; synchronization refreshes ticket rows, and `pin`, `hold`, `release` change their order or hold |
| `repos.json` | the registry: repositories, `enabled`, `permissionMode`, `maxWorkers`, `pollSeconds`; a repository's `aliases` are the further names a phone ticket without a project is filed by ([INBOX-PACKET.md](docs/INBOX-PACKET.md) section 2.1.1) |
| `STOP`, `STOP-worker__<n>`, `STOP-repo__<key>`, `STOP-agent__<name>`, `STOP-ticket__<key>__<id>` | present while a stop is requested, for everything or for one target; the level is in the file |
| `PAUSE` | present while `pq pause` is in force |
| `run\worker-<k>.json` | one live worker: pid, repository, ticket, agent, since, optional busy-provider wait note (`waitAgent`, `waitAgents`, `waitSince`), and optional session-host fields (`launchBackend`, `fallbackReason`, `sessionId`, `sessionLogPath`, `filedoExe`) |
| `run\pass-sessions.json` | the newest 200 session ids `pq`'s own passes ran under, so their transcripts are not taken for yours |
| `resources\<build\|emulator>\<key>__<id>.json` | a build or emulator token and who holds it |
| `holds\<agent>.json` | an agent other than Claude held after a spent usage limit; delete the file to give it work again at once |
| `run\repo-<key>.lock` | the repository a worker is in |
| `run\ledger-<key>.json` | the last look at a repository's ledger, shared by the workers: the ticket rows and when each entered its status, so a move is written once |
| `runs.jsonl` | one row per pass: run, pass, repository, ticket, status before and after, exit code, seconds, outcome; optional `launchBackend` and `fallbackReason`; the rule or setting versions it ran under (`canon`, `plugin`, `registryHash`, `profileHash`) |
| `log\events-<UTC day>.<writer>.jsonl` | every step as an event, for the newest 14 days |
| `log\archive\events-<UTC day>.zip` | the older days, one zip per day; every `pq` reader reads them too |
| `run\xrepo-said.json`, `run\thrash-said.json`, `run\quarantine.json` | what the log last said of a blocked or a held ticket, and persistent thrash quarantine state + release cutoffs (TASK-FLOW 0.59) |
| `run\cross-audit.json` | pending and recent terminal entries for independent cross-model audits (TASK-FLOW 0.74) |

File two is `PLAN/RELEASE_QUEUE.md` inside each repository. The repository's own runner keeps its rows for these passes as
instance `pq<k>` (`runs-pq<k>.jsonl`), so they show up in the repository's monitor as one more instance.

## Reading the log

`PQ Status` is the first look. `PQ Log` shows events in timestamp order; narrow it in a console with `pq log -Repo <key>`,
`-Ev <name>` and `-Json`. Event files older than 14 days are zipped when a worker starts and at each new UTC day, never
deleted. A blocked ticket's `xrepo.resolve` and `ticket.blocked` are written when the result changes, not at every look,
and `pass.beat` at most once per five minutes of a pass (`pq status` still shows each worker's last sign, refreshed every
minute). The events a loop writes: `run.start`, `run.end`, `rank.result`, `pass.launch`, `pass.end`,
`pass.limit`, `dispatch.pick` (the pick, the three alternatives passed over and why the agent), `ticket.complexity`
(a pass rewrote the level), `wait.enter`, `wait.exit`, `run.stop`, `owner.action`, `ticket.dropped`, `ticket.dropLifted`,
`ticket.blocked`, `ticket.unblocked`, `xrepo.resolve`, `xrepo.cycle`, `agent.fallback`, `agent.hold`,
`agent.resume`, `agent.probe`, `dispatch.skip`, `repo.discovered`, `repo.notready`, `repo.skipped` (a worktree or a copy of a registered repository), `repo.ready`, `repo.enabled`, `repo.occupied`,
`repo.free`, `resource.acquire`, `resource.release`, `resource.wait`, `poll.change`, `poll.summary`, `ticket.thrash`,
`intake.robotDraft`, `intake.robotThrottle`, `run.pause`, `run.resume`, `pass.halt`, `pass.kill`, `pass.message`, `ticket.transition` (a status move, with who made it: robot, repo-runner or manual), `ticket.created` and `ingest.ledgerDiff` (the moves of one look at a ledger: at the first turn, after a ledger change seen while waiting, and after each pass), and `crossAudit.queued` / `crossAudit.done` (independent cross-model audit lifecycle). `pass.launch` and `pass.end` carry the model and the level in the envelope (`model`, `cx`),
with `cxSource` (and optional `launchBackend` / `fallbackReason`) on the launch. No line carries prompt text,
environment values or keys.

## When it does not do what you expect

| You see | Meaning and fix |
| --- | --- |
| `RegistryMissing` | nothing registered yet - `pq register -Path <repository>` |
| `StampMissing` on register | the repository has not adopted the canon - run `adopt-canon` there first |
| `start` waits and `Next: none` | no enabled repository offers a ticket: `PQ Dry-run`, then check `enabled`, a `hold` section in either file, and that the ticket is not leased by a manual session |
| the order is not what the file says | `PQ Dry-run` prints the rule behind each pick and `PQ Doctor` lists bad rows; a repository named only by `<key>:<id>` rows offers just those tickets |
| a ticket is passed over | it did not move last time and stays dropped until its status, `updated` or spec file changes; or its offers of the last 24 hours advanced nothing (`held <key>:<id>` in `PQ Dry-run`); or it entered persistent thrash quarantine (2nd thrash in 7 days, 3 consecutive unmoved `no-progress` passes, or >90 unmoved minutes in 7 days: robot self-writes never lift it; edit the spec body, run `pq release <key>:<id>`, or run `pq start -Ticket <key>:<id>`); or another worker holds the repository; or its `Blocker: <key>:<id>` is not released (the worker printed `waits on`) |
| an agent gets no work | it is held after its usage limit (`holds\<agent>.json`, until the reset time, or probed by one pass after `limitPollMinutes`), at its `maxParallel`, its `levels` exclude the ticket, its `routes` stop below the ticket's grade (`aboveCeiling`), the repository has no command file for it, or its `spilloverFromMaxParallel` is false while an agent before it is full (`spilloverRefused`) |
| a new repository did not join | the worker printed `not joined: <why>` once; fix that and the next scan, within ten minutes, picks it up. Registered but disabled: set a top-level `permissionMode` in `repos.json` |
| `start` exits 3 at once | a previous `STOP` is still draining live workers - wait for them to leave |
| refuses unattended work | the repository has no `permissionMode` - register it again with `-PermissionMode`, or set it in `repos.json` |
| `TicketQueueMissing` from `pq tickets` | there is no ticket queue file at the path the message prints; restore it, or point the profile's `paths.releaseQueue` at the right file |
| a worker window was closed by force | its state files stay; the next start reclaims files whose process is gone, and writes an `orphaned` run row for the pass it held that ends at the pass's last `pass.beat` (else the repository lock's write time, else its start), with `detectedAfterMinutes` for the time nobody noticed. If only the worker process ended and its runner ran on, the repository stays `occupied` until that pass ends |
| `skip <key> - stopped`, `frozen` in the worker's wait line, a `Frozen:` line of `pq status`, or `repository <key> is stopped` in the worker's console | that repository's own queue stop file exists (its `rs`, or a release freeze) - see Stopping. A freeze that expired while nobody opened the repository leaves its stop in place for good, because the freeze clears itself only when something reads it and a skipped repository is never read: run the repository's own freeze Status (FMS_A: `scripts/utils/release-freeze.ps1 -Verb Status -Scope wear`, or `-Scope phone`), which removes the expired marker and the stop it asked for, or delete the file |
| `repository <key> is occupied` | a session of yours wrote a transcript there within `occupiedMinutes`, or holds a live lease or a live code or build lock: the robot goes past it to the next repository and looks again when the window can have run out (never sooner than half a minute); a session that ended is seen as gone after the window. A `pq start -Repo <key>` worker never prints it for transcripts of `<key>` - start the worker that way when you work in the repository yourself |
| `waits for the stage resource` | every stage is held or leased; the ticket is skipped for a minute. Only a `Verify: stage` ticket waits here |
| `emulator slot full` (inside a pass) | every emulator is leased (`pq status` lists the `Device leases`); the pass waits at the device claim and then ends with no status change |
| `free memory <N> MB of <M> MB is below floor <F> MB` or `free memory is unknown (floor <F> MB)` | the worker waits without starting a new pass because available host memory is under `max(resources.minFreeMemoryMb, sessions.minFreeMemoryMB)` or unreadable (fail-closed `"unknown"`); free host RAM or adjust the floor |
| `pq stop` says `no worker is running` | exit 3, nothing is written; a worker window may have been closed by force, see its state files in `run\` |
| `paused - pq resume continues` | `PAUSE` is in the portfolio root: `pq resume` |

## A first test in throwaway repositories

Before pointing `pq` at a product, run it over repositories that exist only for the test. A repository gets its own
command (`/spec-all` and the like) only if it has the command file, and the plugin's lifecycle skill otherwise, so a
scaffolded throwaway repository, whose profile carries a self-contained prompt, is the cleanest bench. Two benches show both files at work: the project queue needs two projects, the
ticket queue needs two tickets in one of them.

1. New folder, `git init`, a `.sza-canon.json` copied from `templates/.sza-canon.json` and filled (or `adopt-canon`), then
   `tools/harness/scaffold/init-task-flow.ps1 -Root <folder> -PermissionMode bypassPermissions`.
2. Tickets: `capture-draft.ps1 -Slug <slug> -TextFile <file> -Complexity "light - <why>"`, each a task that needs no
   research and no question (for example, create one text file holding one line). `validate.ps1` must exit 0.
3. `pq register -Path <folder> -Enable -PermissionMode bypassPermissions`, then `pq queue -Init` once; run
   `install-shortcuts.ps1` again.
4. `PQ Doctor` reports 0 FAIL. Edit both files and watch `PQ Dry-run` follow them: swap two project lines, move a ticket row,
   put a `<key>:<id>` row on top, put a project under `hold`. The pass itself can be previewed without an agent:
   `run-spec-queue.ps1 -RepoRoot <folder> -Ids <id> -MaxTickets 1 -ModelPolicy shape -Instance pq1 -PermissionMode
   bypassPermissions -DryRun` (with `SZA_PROJECT_ROOT` set to the folder) prints the model the Complexity line picks.
5. `PQ Start 1 ticket`. One pass runs and the window stays open. Then `PQ Status` and `PQ Log`.

What a good pass leaves behind: the ticket's status moved (it may land on a `Block*` status with a note, which is also
a move); one new row in the portfolio's `runs.jsonl`; `pass.launch` and `pass.end` events in `PQ Log`; and a row in the
repository's own `temp/spec-queue/runs-pq1.jsonl`. The three records must agree on ticket and outcome. A ticket that did not
move is excluded for the rest of that run and the log says so.

## Not in this version

Day 0 written into a repository that joins, the finding lifecycle events and the `from-telemetry` tickets, a daily digest,
and the live monitor page are not part of `pq`. It is a loop, a rank, a few agents, a console and a log.

## Checking the tool itself

`pwsh -NoProfile -File tools/tests/smoke-portfolio-runner.ps1` from the canon root runs the loop over throwaway
repositories with a fake runner; it starts no agent. It also covers the shortcuts and `pq tickets`.
`pwsh -NoProfile -File tools/tests/portfolio-queue.tests.ps1` covers the registry, the project queue file, the picker and the
rank, case by case.
## Ticket store (pqtickets)

`pqtickets serve` (`gui/tickets/`) keeps every project's ledgers and tickets loaded and answers on a per-user named
pipe: `help`, `info`, `get`, `rows`, `counts`, `wait`, `compare`, `stop`. `install-ticket-engine.ps1` registers its
logon task on the delivered `pqtickets.exe`, beside `pq`'s other programs (`-Remove` takes it away); `lib/ticket-engine.ps1` is the PowerShell client, which returns `$null` when the
program does not answer (`SZA_TICKET_ENGINE=off` turns it off). `get`, `chain` and `now` take `<project>:<id>`, or the
id alone when one project has that prefix. `<portfolio root>/tickets/extra.json` (optional, `key` and `path` per row)
adds folders with tickets that the registry does not list; a folder the registry has keeps its registry key. It writes only below `<portfolio root>/tickets/`;
`compare.jsonl` there holds one line per comparison, and `pq doctor` warns about an installed program that does not
answer or a comparison with differences.

The watch of a running pass and the wait of an idle worker sleep in `wait`: a status move ends them at once (for a
worker, any status but `Draft` and `In Progress`), a ticket text edit still waits for the quiet poll. Without an answer
both go on with their own polling and try the program again after 15 s, then after twice as long each time up to five
minutes; the console says which way is in use. The program runs at normal priority: below normal, a computer full of
builds leaves it without a processor for longer than its callers wait.

Before and after a pass the runner reads the ticket's ledger row with `get` and `fresh: true`: the program reads changed
files first, or refuses when it cannot. `select.ps1` starts only when the program does not give the row.

### What the answers hold

`search` refuses (`bad-args`, naming the allowed values) an unknown `--status`, `--project`, `--category`, `--type`,
`--link`, field name or enum value, a ticket of `--waits` that does not exist or that several projects carry under one
bare id, and words that are all dropped. `--since` takes `yyyy-MM-dd` or `yyyy-MM-dd HH:mm` (a `T` is read too).
`--field` reads the ledger columns (`id`, `name`, `title`, `status`, `priority`, `source`, `created`, `updated`,
`statusNote`, `file`) and the parsed grade from the store; a number or an enum is compared whole, a text by a part of it.
`--cites <key>:<id>` is the tickets that name or link that ticket, under its present or a former id; any other value is a
text. Ids are read in either case and a former id names the same ticket in edges and filters. `--waits any` is the tickets
that are not closed and hold a blocker that is not closed (a spent or unknown id stays waited for).

Blockers follow the grammar of the harness: a `**Depends on:**` line, a `Blocker:` token without a project in section
`## 10.` or the status note, `Blocker: <key>:<id>` anywhere; the id list ends at the first word that is no id or
separator. `chain` also shows the branches - `parents` and `children` over the split, spawn and part links - with
`total` (every ticket of each walk and how many are open) and `truncated`; a list holds the nearest 100. The last audit
of `now` is the date and verdict of the newest run of the `## Last Audit` section.

Text is indexed from ticket files, their folders (a folder kept under the ticket's old number included), and, as a
"file outside the ledger", other Markdown below the ledger folder except copies of source trees. UTF-16 is read by its
byte order mark; of a text file over 512 KB the first 512 KB count. A change of any of these types is indexed at once.
A file another program holds closed is left as it was and read again shortly; no other ticket waits for it.

### The function of agents: `tickets` of FileDO

`install-ticket-engine.ps1` also writes the `relay` object into FileDO's `cli-settings.json` (`-RelayOnly` writes just
that, with `-Remove` takes it out). From then on every session with the FileDO MCP server has the function
`tickets(action, args)`, and a shell has `filedo relay tickets <action> --args <json>`: `help`, `search`, `get`, `chain`,
`now`, `draft`, `status` (contract `LOCAL-RELAY`, `gui/tickets/Relay.cs`). The caller names a project, a ticket and the
words; the program works out folders, harness and environment. No other action of the pipe is open to it.

`draft` runs `spec-draft.ps1` and `status` runs `spec_catalog/update.ps1`, each in one process started through
`lib/ticket-agent-run.ps1`, so rules, refusals and written files are those of the scripts; the write itself goes through
the warm process as always. The parameters travel as JSON, and the words of a ticket meet no shell quoting. A call from
a robot pass carries the ticket of the pass and keeps its filing limit. Trackers and batch files stay a script call.
With the program stopped FileDO answers `not-running` and names the scripts.

### One record over several projects

Tickets filed under one name on one day in several projects are one record with a part per project - what the campaign
form of `spec-draft` files, and older sibling copies too. So are the rows of a `## Campaign checklist` table (the
tracking form). Every part keeps its row, id, status and file; closing one closes no other. `pqtickets now` and
`pqtickets chain <key>:<id>` show the record: how many parts, how many open, each part with its status, and the
checklist ticket as `tracker`. The record is `closed` when every part is. Nothing is written for it, and a project that
is not served by the program keeps its part as an ordinary ticket.

### The flow as data: scheme versions

The store takes fields, link types and status categories of a project from the scheme folder published with `TASK-FLOW`:
the project's `docs/contracts/task-flow/scheme/`, else `task-flow/scheme/` of the catalog (`SZA_CONTRACTS_ROOT`), else
the registries built into the program. A new field, link type or status is a data file: the project is read again
within a minute (`load` does it at once), and `find`, `search` (`--field id=value`, `--link type`, `--status`) and `now`
carry it. Fields and link types apply as published; a project stays on the scheme version it was first loaded with
until `scheme activate`. Moves are still judged by the scripts.

`pqtickets scheme check <file> [--project <key>] [--days <n>] [--json]` runs the static, shape and version checks of a
candidate version and replays it read-only: every ledger row resolves a status, every open ticket keeps a move, and the
status moves of the last seven days (`runs.jsonl`) are judged again; gates are not run. Exit 1 refuses the version and
names the tickets it would strand. `scheme activate <file> --project <key>|--all` runs the same check and then pins the
version's `history/` copy in `<portfolio root>/tickets/scheme.json`, holding the project's catalog lock, so no move is in
progress; activate from a folder that stays. `scheme back` returns to the version before, `scheme show` says what each
project follows.

### Change-over: modes, evidence, switch

Each project has two modes, `pick` ("what is next") and `write`, each `files` (the default) or `program`, kept in
`<portfolio root>/tickets/mode.json`. `pqtickets mode` shows them;
`pqtickets mode [--pick files|program] [--write files|program] --project <key>|--all` sets them in one atomic write,
logs the change with its caller to `tickets/mode.jsonl` and ends a `wait` without `kinds` (answer field `modes`). An
action that depends on a mode answers `supported: false`, reason `mode`, while it is `files`.
`SZA_TICKET_ENGINE=off` wins over the mode.

`pqtickets evidence [--since <time>]` (default: the last 24 hours) reports the comparison lines and their differences,
`select` starts of the runner per pass, the time from a status command to the end of a worker's wait, the program's
memory and processor time, and the fall-backs of the runner's waits (`tickets/fallback.jsonl`). It exits 0 only without
a difference and with 12 hours covered by comparison lines at most 65 minutes apart.

`ticket-switch.ps1 -Pick program|-Write program -Project <key>|-All` prints the plan; `-Apply` does it, refusing while
a worker or a pass is alive or `evidence` exits 1, then compares once and prints the command that turns it back.
`-Back` returns to `files` and is not held by those two checks; it is the way back (`-Back -All -Apply`).

`ticket-proof-run.ps1 -Project <key> -Other <key>` walks test tickets of two test projects through their lives (question,
wait across the two, plan step, close, archive, reopen, refused changes), repeats the walk on copies with the program off
and compares exit codes, outputs and trees; then `compare`, `next --compare`, `validate.ps1` and `evidence`. It writes
real tickets and changes no mode. Exit 1 lists the problems.

### Reading: what is next through the program

`next` gives the queue of a project in the answer shape of `spec-next-preflight.ps1 -Format json`, from the ledger, ticket
texts, leases, skip cache, run journals and release state as they are at the question. The scripts stay the authority: with
`pick` = `program` the dispatcher (`lib/picker.ps1`) asks the program first and the scripts whenever it does not answer or
says `supported: false` - mode `files`, release preparation open, a profile key it does not know, a lease whose holder may be
gone, old release plan files not yet taken into the ledger. A caller with a picker or harness of its own never asks it. Each
new reason is one line of `tickets/fallback.jsonl`. `statuses` and `record` answer the dispatcher's other two ledger questions.

`pqtickets next --compare [--project <key>] [--json]` asks both for every project (`picker-answers.ps1` is the scripts' side)
and prints each difference in head, first ten, skip reasons and leases; a project that declines is named with its reason.
Exit 1 means a difference. `pqtickets compare` over all projects does the same and writes `nextDifferences`, `nextCompared`,
`nextDeclined` and `nextFound` to its line of `compare.jsonl`.

### Writing: a status change through the program

With `write` = `program`, `spec_catalog/update.ps1` asks the action `update` first. The program runs that same script
in one warm PowerShell process per project (`lib/ticket-write-host.ps1`), one change at a time, under the script's own
catalog lock, so checks, refusal texts, exit codes and written files are the script's. The process is replaced when a
file of `spec_catalog/` or `lib/` of the caller's harness changes and ends after 15 idle minutes. The release plan, an
archive move, the move of the spec file and the block links are part of that run. A change with `-Sync`, on an
alternate catalog, or in sync mode with a portfolio projection is answered `supported: false`; then, and without any
answer, the script runs as before. `SZA_TICKET_PROGRAM_TRACE` names a file that records which way each asked change
went.

An answer lost after the program took the change is different: it may be made already, so a change that must not be made
twice (a new ticket, a close, a batch, a delete, an update with `-ExpectedStatus`) ends with exit 1 and "its answer was
lost .. Look at the ledger first". Only a plain status update is run again by the script. A script that already holds the
catalog lock of the project makes its change itself and does not ask, because the program would wait for that lock.

In that process the block links are written and the waiting tickets released at once, in async mode too, and without a
new process. A waiting ticket of another project whose write mode is `program` is freed in that project's warm process;
`SZA_TICKET_LANES` names the projects whose queue a chain of requests already holds, and a nested request waits at most
3 seconds for a queue before the present command is used.

### Writing: a new ticket through the program

With `write` = `program`, `spec_catalog/insert.ps1` asks the action `insert` and `spec_catalog/capture-draft.ps1` the
action `capture` first, so `portfolio/spec-draft.ps1` reaches the program through the capture it runs. The same warm
process runs that script, standing in the caller's folder, so relative `-TextFile`, `-BatchFile` and `-Attach` paths
keep their meaning, and ids, refusals, the robot filing throttle and every written file are the script's. The portfolio
projection is only asked for (dirty spool), not made before the answer. `-WhatIf`, `-Confirm` and `-Sync` stay with the
caller, and so does a project's own `scripts/utils/capture-draft.ps1`. A script that throws inside the program is
answered with exit 1 and is not run a second time.
