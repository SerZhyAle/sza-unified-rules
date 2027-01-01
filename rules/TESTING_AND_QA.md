# Testing & QA - how a project proves it works

Verification discipline shared across the portfolio. It exists to make "it's done" mean "I watched it
pass", not "it should be fine". This is the one home of the evidence rule (§1) and the evidence ladder
(§2) - other docs point here. Reconciled against the portfolio; per-project records in `contrib/`.
Platform specifics marked *(overlay)*.

## 1. The flagship rule

**No completion claim without fresh evidence.** Before saying done / fixed / passing, run the command
that proves it, read its exit code and output, and cite them. A prior run, an assumption, a subagent's
"it passed", or evidence cited from another ticket without a fresh check executed for this ticket is not
evidence. Red-flag words - "should", "probably", "seems", "looks fixed" - mean: stop and run the check
first. Record `expected: X | actual: Y` and the exit code.

**A check only a human can run has not happened yet.** A closing audit that finds no failures but leaves
an unobserved manual line does not score "verified" - it scores "needs a human test", because nothing is
broken and something is merely unlooked-at. Count the unticked boxes in the ticket's audit section and let
a single one of them hold the closing status back; only the human pass converts it. In the reference
project this was not a formality: a ticket was declared done carrying one unticked device line, and an
hour on real hardware showed one of its five acceptance criteria failing outright.

**A verdict is evidence only about the subject the check inspected, so the check prints that subject.** A
check names what it covered - module, variant, target, file set - where a reader cannot miss it, and a
completion claim quotes that line together with the exit code. A green about the other module is not a
green about this one: in the reference project a phone-module check was quoted as proof about a watch
module it never compiled, five times across three tickets, and it exits 0 on a watch-only change.

**A check has four answers, and folding the last two together is how it starts lying.** Pass and
found-a-defect are obvious; *could not verify* is the third the exit-code invariant already demands
([AI_USAGE.md](AI_USAGE.md) §2). The fourth is **not applicable in this configuration**, and a check
that has no way to say it will report one of the other three instead. Two rules follow, both measured
on one release sweep in the reference project:

- **Validate the instrument before trusting its reading.** A reading that is physically impossible
  means the instrument is broken, not that the subject failed. A clip check took an impossible
  geometry at face value and called **5 of 5** screens off-glass; a walk over a navigation tree
  reported **18 of 28** rows unreachable. A checker in that state does not merely miss defects, it
  **manufactures release blockers that do not exist** - and the cost lands twice, once on the people
  chasing them and once on the credibility of every later red from the same check. The same holds for a
  stated runtime budget: **a gate with a budget is timed on a synthetic input of the promised size**, not
  on the tree it happens to run on today - a docs gate took 1.2 s on the near-empty live tree and 32.7 s on
  a synthetic full-size corpus.
- **A false finding is as expensive as a miss, and louder.** "A real defect would be one row among
  eighteen false ones" is the failure stated exactly: the check kept running, kept reporting, and had
  become unreadable. Precision is not a nicety on a check whose output a human must triage.

**A green that observed nothing is not a pass.** The shapes that produce one:

- **A tool's exit code is not its verdict** when the tool can print FAILED and exit 0 - a validator, a
  headless page, an advisory-by-default gate run without its gating switch. Gate on the verdict text plus
  zero error lines, and never write a done criterion as "exits 0".
- **Name the state each criterion needs, and prove it existed.** A zero count is unproven. A filtered test
  run that matches nothing exits green, so count the executed cases from that run's own report against the
  declared count. Prove a widened gate on a throwaway violation before trusting its silence.
- **The verdict-bearing command is the last on its line.** Never pipe a gate, a test, a lock or a lease call
  into `tail`, `head` or `grep`, and never judge it by a trailing `echo $?` - both report the pipe, not the
  command. Redirect to a file and require the positive string (`acquired`, `PASS`) before acting.
- **A comparison gate proves agreement, not validity.** Two mirrored files broken the same way compare
  equal; after a bulk write into mirrored files - locales above all - prove each one parses or renders
  before quoting the mirror's PASS.
- **A predicate must not match itself.** A "zero hits for X" check is neither satisfied nor violated by the
  text that explains X, and a counter that reads command lines counts its own.
- **Bound the wait, not only the work.** A child's own timeout does not bound the caller that joins it
  (PowerShell's `Receive-Job` has no timeout - use `Wait-Job -Timeout`), and an expired wait is "could not
  verify".

**The machine-readable interface of a check is already specified - a new gate adopts it.** The exit-code
vocabulary and the one verdict line are `CHECK-VERDICT`, the baseline file shape is `CHECK-BASELINE`, the
placement record is `CHECK-PLACEMENT`, and the artifact and subject evidence is `BUILD-EVIDENCE`, all in the
shared catalog's automated-checks domain ([CONTRACTS.md](CONTRACTS.md)). Cite them by id; do not invent a
private vocabulary beside them.

## 2. Evidence ladder - cheapest rung that matches the risk

Don't over-test a typo or under-test a migration. Pick the rung the change actually needs; a rung that takes
more than 5 seconds - the target build, a slow compile or test, the release-variant proof, the device pass -
is a release rung, recorded between releases as a `RELEASE` item and run at the release (the line and its
exceptions are stated under the list):

- **Docs / text**: grep for the content.
- **Script**: run it, exit 0.
- **Config / layout / manifest**: the target build passes.
- **Code, pure symbol change**: compile-only check.
- **Code, behavioural change**: targeted tests for the touched area, from the fast tier (below).
- **Reflection / serialization / DI / minification / startup**: proven on the **minified release/target
  variant**, not just debug - keep rules and reflective types survive shrinking.
- **User-facing flow**: exercised on a real device/emulator (below).

**The look at a changed window is targeted**: one look at the changed window or screen on the stage machine, an
emulator or a device, at its default display settings; another scale, theme, orientation or language only when
the change is about it. Its screenshots are evidence in the ticket, never published pictures.

**Between releases the ladder stops at the checks that take 5 seconds or less.** While a technical piece, a
point fix or a small improvement is being made, no agent runs a full build, a full test suite, or any single
test, suite or gate that takes longer than 5 seconds, and no branch CI, hook or edit-time script runs them on
push, pull request or save - unless the owner names that run. What remains is static inspection, the tests
and gates that finish in 5 s or less, and a direct call of the changed script or function. The 5 s ceiling
defers only rungs above 5 s - never cite it to skip fast static checks (`<= 5 s`) or the repository's
configured `commands.compileCheck`. The full build,
every test above 5 s, the release-variant proof and the device pass belong to the release: they run before
or during it, against the exact candidate it names (§5), so the release workflow builds and tests the tag's
own tree instead of relying on a branch-CI green that no longer covers them. The test devices themselves are
free at any time (owner order of 2026-12-16): driving STAGING, an emulator or a connected device to check the
change needs no named run; the full device pass stays a release step. §1 still holds: report what ran with its exit code; anything not named was not run. A ticket's audit records each slow rung it skipped as a `RELEASE` item naming the command the release
will run; such an item does not hold the ticket open, and the release's full build and full suite are what
discharge it. **A ticket whose subject is a full run** - an interface matrix, a
scenario campaign, a load or soak run, or inventing the scenarios for one - in a product with releases carries
`**Stage:** release-prep` and waits for release preparation (`TASK-FLOW` section 57). A run the owner dictates
starts at once; the approved nightly runs and products with no release boundary are not affected; building a
load tool and fixing a found defect are ordinary work. The owner ordered the 5 s line for the whole portfolio on 2026-10-29, after minute-long suites and full
builds were re-run after every small edit while the owner waited.

- **Every test and gate is classed by its measured wall time: *fast* (5 s or less) or *release* (above
  5 s).** The class is recorded where the runner reads it - a test category or tag, a separate suite, a
  `-Release` switch - never only in prose, so "run the fast tier" is one command. A test with no recorded
  time is *release* until it is measured at the next release run; nothing is run between releases just to
  time it. The figure carries its date and the command that regenerates it (§8).
- **Splitting a slow suite is the fix, not skipping it.** When a suite above 5 s holds a few checks of
  the touched area that are fast on their own, expose them as a fast filter rather than calling the whole
  suite; a slow test is moved to the release tier, never deleted to meet the line.

When the only open verification is a project command deferred by the 5 s limit, use `Implemented` and
record `**Release gate:** <suite or command>` in the spec. Use `BlockNeedUserTest` after implementation and
audit only for a device or GUI check that requires the owner (no test device the agent can drive covers it), with a `**Device check:**` line naming the
step and why no project command covers it.

**One exception, for unattended passes only (owner decision, 2026-11-11).** A headless queue pass that
edited compiled source runs the repository's **declared compile-only command once**, in the foreground,
before it sets `Implemented` or `BlockNeedUserTest`. The command is declared in the repository's profile
(`commands.compileCheck`, `HARNESS-PROFILE` rule 11) and the owner order names it per repository; an
empty or absent key is a declared absence - the pass says so in its note instead of running or inventing
a command. A failure is fixed inside the pass, or written into the ticket and left as a release item;
and nothing else is permitted: no second run, no full build, no test suite - this exception adds one
rung, it does not reopen the ladder. Attended sessions and owner-driven runs stay on the 5 s line
unchanged. The reason: the 5 s ceiling protects the owner's waiting time, and nobody waits on a robot -
45 of 89 measured closing passes with source edits handed over code nobody had compiled.

**In a Go repository that one command may also run the tests of the changed Go files (owner decision, 2026-12-22).**
Still one run of the declared command, unattended passes only. The command picks the tests: a changed test file's own, and
those of the test file named after a changed source file - never a whole suite. It stops them after 60 s or less per module;
unfinished tests are named and become a `RELEASE` item, and a failed test is handled like a compile error. Other languages
stay compile-only. The reason: a FileDO command refused every call for two days while it compiled cleanly.

**Standing named runs (owner decision, 2026-12-11).** A standing named run that the owner explicitly approves for
cross-device or multi-program scenarios (for example, an exchange lab run driven with the
[lab-run skill](../skills/lab-run/SKILL.md)) is exempt from the 5 s between-release line: it may build the local or
`.debug` artifacts it needs and run as long as a scenario takes. Three boundaries hold without exception: (1) it starts
only on the owner's word, never from a schedule, hook, push, or ordinary ticket edit; (2) it stays on the build side of
the billable wall (no release, `v*` tag, store upload, or winget change); and (3) ordinary edits and unattended passes
between releases keep the 5 s line unchanged.

**Scheduled nightly unattended build and test runs (owner decision, 2026-12-16).** A scheduled nightly unattended run on
the owner's computer (outside working hours) is exempt from the 5 s between-release line: it may run full builds and
release-tier test suites between releases and file a `Draft` ticket when red. Four boundaries hold without exception:
(1) interactive/attended sessions, hooks, push CI, and ordinary ticket edits remain under the 5 s between-releases
ceiling; (2) the S0040 unattended single `compileCheck` exception stays unchanged; (3) nightly runs stay strictly on the
build side of the billable wall (no tagging, releasing, or publishing); and (4) nightly runs execute in an isolated
copy or under advisory locks so they never collide with robots editing a shared working tree. Between releases a
night run tests a copy of the files on disk; a clone of the last commit counts only when the tree is clean.

## 3. Test tiers

- **Unit** - fast, logic in isolation; the default for domain/use-case code.
- **Integration** - real dependencies at the boundary (a real DB, not a mock, where a mock would hide a
  migration/schema break).
- **Release-variant proof** - the minified/packaged build for any change that reflection/DI/keep-rules
  could break.
- **Contract conformance** - for anything a second product reads or writes: the vectors from the shared
  contracts catalog, at the version this product's registry row names ([CONTRACTS.md](CONTRACTS.md) §6).
  A vector copied into the repo and edited locally proves nothing; run against the catalog's copy.
- **A suite is proven once from a fresh checkout, not only in the author's working tree** - under the
  runner's line-ending setting (`core.autocrlf=true`) and on a machine without the author's installed
  state. A file that must stay byte-exact - a contract vector, a hash-pinned vendored copy, a golden
  stream, a Partner Center CSV - is marked `-text` or `eol=lf` in `.gitattributes` with a why-comment
  (in the reference project a release job failed because `text=auto` turned vendored LF artwork into CRLF
  and every pinned SHA-256 stopped matching); a comparison of content normalises line endings first. A
  test that reads a gitignored or machine-specific path skips explicitly when it is absent.
- A GUI-subsystem exe has no exit code in PowerShell unless it is started with
  `Start-Process -Wait -PassThru`; a bare call leaves `$LASTEXITCODE` empty and a self-test tier reads
  nothing.
- **Never retry a failing test until it passes.** A retry removes the report of the flake, not the flake -
  a one-in-five failure passes better than 99% of the time behind three retries. A known flake or a
  known-broken test gets a ledger row with a ticket and an owner and stays visible in every report, so a
  pre-existing red does not mask a new regression - a green you can't trust is worse than a red you can.

## 4. Device / emulator verification *(overlay)*

For anything a user sees or touches, drive it on real hardware or an emulator, not just unit tests.

- **Inclusive interaction and adaptable layout are part of the feature contract.** For every input mode
  the product declares - touch, keyboard, pointer, controller, or assistive technology - an interactive
  control is reachable, has a predictable focus/order model where relevant, and exposes its purpose and
  action semantically. Required viewport, orientation, and form-factor classes keep operable content clear
  of mandatory system UI. Exercise the declared modes and layout classes, or record a configuration as not
  applicable; a successful touch-only flow does not prove a keyboard, controller, or accessible flow.
- Android reference: on-device UI drive + logcat harvest (`spec-test-device`), batch sweeps over pending
  tickets (`spec-sweep`), quick ad-hoc device chores via the adb wrapper. Beware emulator quirks
  (unindexed media store, untappable bottom-sheet items, touch wedges) - they cause false FAILs.
- **A phone, a watch, an emulator, a test PC/host or a browser profile is one session's at a time, on the whole machine - not per repository.** Sessions
  of different projects share one adb server, the same attached devices, the same emulator ports, the same test PCs/servers
  and the same lab browser profiles, and `adb devices` or a remote host port reports a target online whether or not
  somebody is mid-run on it, so the conflict is found by breaking something: a sibling's APK replaced, its HOME switched,
  a shared server restarted mid-scenario, a browser profile navigated away, and a false FAIL recorded for both (observed
  in the reference project: an emulator showing a sibling session's running player). A **lease** marks a target as
  driven. It lives in the portfolio root outside every repository (`SZA_PORTFOLIO_ROOT`, else
  `%USERPROFILE%\.sza\portfolio\devices`), because a store under one repository is invisible to the other project, which
  is the one that collides with it. The tool is the harness's `devices/device-lease.ps1`; the
  [device-lease skill](../skills/device-lease/SKILL.md) is how a session is taught to use it.
- **Claim before the first touch; release when the scenario ends, not the task.** A touch is anything that changes the
  target or what it shows: install, uninstall, launch, input, a settings or density change, clearing app data,
  `logcat -c`, a reboot, a port forward, starting or killing an emulator, driving a Windows PC UI/share/service, restarting
  a test server, or opening/navigating a shared browser profile. Reading (`adb devices`, `getprop`, a logcat read, a
  screenshot, read-only status checks) needs no claim. The key of a physical target is its adb serial, and every other
  serial it answers under, since USB and wireless are two. The key of an emulator is `avd:<name>`, taken before the
  process starts, because its serial is a port and the port moves. Non-adb keys use `node:<id>` for a PC or host and
  `browser:<name>` for a browser profile, or resolve named entries from a local node map (`-NodeMap` and `-Node`). Release
  on the failure path too. A long run claims again at each stage, because a lease has a ceiling and past it is taken for
  abandoned.
- **A lost claim means a different target or a deferred device stage - never a wait, a queue or a takeover.** A build
  lock ends on its own and so queues ([DEVELOPMENT.md](DEVELOPMENT.md) §10); a sibling's scenario has no bound, so
  waiting for it does not end. Do the work that needs no target first - build, static checks, specs - and come back.
  Never delete a lease that is not yours: whoever reads next sweeps a lease whose session has gone quiet or that outlived
  its ceiling, and a verdict of "cannot tell" removes nothing.
- **A lease is advisory, and no lease is not "free".** It coordinates sessions that claim; it does not stop a raw `adb`
  command, and a session that never claimed leaves nothing behind. Before the first touch of an unleased target, read
  what it is showing (the foreground app, a screenshot): a scenario already on the screen is somebody's.
- **Done with work means its memory is back too** (owner order, 2026-12-23). When it ends, on the failure path too, the
  emulator is shut down and the stage VM is put to sleep (saved, so its session and programs resume).
  `device-lease.ps1 -Verb Release`, `windows-stage.ps1` (`release`, and `run` or `setup` without `-Hold`) and
  `android-device.ps1 state-check` do it before they give the lease back; a target driven by other means is claimed and
  released through them. For several calls in a row keep the lease (`-Hold`) and release once. `-KeepRunning` is only for
  a target the owner is using or another session takes next. Processes are the same: stop the servers and watchers you
  started and, when no other build runs, the build daemons (`gradlew --stop`, `dotnet build-server shutdown`), and give
  every test run a time limit. A queue pass is also capped and swept by its runner
  ([harness guide](../tools/harness/README.md), `SZA_PASS_SWEEP`).
- **Leave a target as you found it, and stop only what you hold.** Shut down an emulator under its lease - never by image
  name, never one a scenario or the owner is using ([DEVELOPMENT.md](DEVELOPMENT.md) §10). Put back what the scenario changed (font scale, density, locale, orientation,
  permissions, the app's own data) before releasing, or write what is left behind into the ticket. A subagent shares its
  parent's session and so its claim: the same call answers "already mine", and it never releases what the parent took.
- **Before diagnosing "the fix does not work" on a device, confirm the device runs the new build.** Read
  the installed version back from the device; a same-version debug build can silently keep the old code,
  and the old behaviour then looks like a failed fix. Prove it positively, with a build-unique marker read
  from the running thing (a stamped version or constant) - never from a log line that is missing.
- **A Windows visual check runs on the stage machine, not on the owner's desktop** (owner, 2026-12-15 and
  2026-12-18, every Windows application). Whatever opens a window, injects input or takes a screenshot - a UI
  behaviour check, a UI Automation walk, help, guide or store capture, a display-scaling check, a look at a layout
  while building it - runs in the stage machine's console session through the harness's `devices/windows-stage.ps1`
  ([windows-stage skill](../skills/windows-stage/SKILL.md)). The build stays on the development PC and is pushed;
  unit tests and rendering that creates no window stay there too. **A window placed off the screen edge, minimised or
  not activated is still a window** (owner, 2026-12-31, after a help generator took the focus while the owner worked): a
  generator or test that calls `Show()` runs on the stage, whatever its header or a project rule says about "off screen",
  and a project rule that sends it to the owner's PC is wrong and is corrected. **GUI `--selftest` runs and ad-hoc
  WPF/WinForms test harnesses (`PresentationFramework`, `PresentationCore`, `System.Windows.Forms`, `SelfTest*`)
  run on the stage pool (`HW11`, `STAGING`, `STAGING2`) via `devices/windows-stage.ps1` unless mechanically proven headless**
  (no window creation or `Show`/`ShowDialog`/`Activate`/`Application.Run` path): neither `-WindowStyle Hidden` nor
  source comments claiming "shows no window" are proof. **I/O and performance measurements run on
  the real host (this development machine) only, never on the stage VM** (owner, 2026-12-19): the stage is for testing
  visualization and processes as such, whereas virtualized storage and hypervisor overhead distort real I/O numbers.
  **The stage is the agent's to run:** it
  starts the machine, claims and releases the lease, and inside it uses administrator rights, changes settings,
  installs and reboots without asking. What the stage cannot give (a real GPU, several monitors or mixed DPI between
  them, Defender or SmartScreen, a specific peripheral) is recorded as not run; the owner's desktop is used only on
  the owner's word for that check. An unreachable or busy stage defers the check; it never moves it there.
  For a Windows desktop or GUI release, running the product's visual and UI checks (form/layout checks, on-screen UI
  scenes, shown-window captures, declared display-scaling checks) on the stage machine via `devices/windows-stage.ps1`
  is a blocking pre-tag release gate (owner, 2026-12-20; §5, [RELEASE_AND_DISTRIBUTION.md](RELEASE_AND_DISTRIBUTION.md) §2),
  superseding the 2026-11-13 "UI form checks never run in the release" carve-out that predated the stage VM. Per-change
  UI checks stay scoped to touched forms/windows between releases; at release, a failing check or an unreachable/busy
  stage (`COULD NOT VERIFY`) blocks the tag rather than skipping visual verification or falling back to the owner's desktop.
- Desktop/CLI: run the built artifact on a clean machine/VM; verify install, first-run, and uninstall.
  **A check that drives the real app on the owner's machine works on a copy where it can** (a sandboxed
  data folder). Where it cannot, it backs up the real state first, refuses to start if the backup fails,
  resolves the way back before the first scene, and restores in `finally`; it never writes a canary into a
  file that holds the user's data. With several sessions on one machine, claim the GUI slot first and
  address the app by PID.
- **A repeatable UI-flow harness sits above ad-hoc device drive.** Scripted flows (reference: Maestro) run
  the core journeys the same way every time, in CI. Triage a red at the harness level first: a flaky harness
  (a device that wipes config between runs, a timing wedge) fails for its own reasons - confirm the app
  actually regressed before calling it a regression.
- **Bind "needs device test" to the ticket lifecycle.** A change only a human can confirm on hardware parks
  in an explicit test-blocked status (with a status-gated probe, see [DEVELOPMENT.md](DEVELOPMENT.md) §8)
  until the owner verifies on a real device - a structured hand-off, not an informal "please test".
  **That status is for effects only hardware shows.** A ticket states its proof level up front - edit,
  build, unit or device - and a change a build proves (a static finding) or a green targeted unit test
  proves in a layer with no UI closes without a device pass; in the reference project 17 static-audit
  tickets waited on hardware that a build had already settled. A human-gated batch is drained once, after
  the campaign that spawned it, not ticket by ticket.

## 5. Pre-release sweep (gates the release)

Before shipping (see [RELEASE_AND_DISTRIBUTION.md](RELEASE_AND_DISTRIBUTION.md) §2), run the full build and
every test tier, the release tier above 5 s included (§2), then one end-to-end sweep, and produce an explicit
**PASS/FAIL verdict**:

1. **Clean install** - install over nothing *and* over a prior version (update path).
2. **Resources** - every shipped asset/string/icon is present and correct for the target variant.
3. **Settings** - defaults are sane; first success needs zero configuration.
4. **Scenario** - the core job the product exists for completes end-to-end.
5. **Performance** - startup, memory, jank within budget on a representative device.
6. **Verdict** - PASS or FAIL, in writing. FAIL blocks the release.

**Windows desktop/GUI visual gate *(overlay A / Windows GUI)*.** For a Windows desktop or GUI release with visual or UI
checks, the pre-release sweep runs them against the candidate release build on the stage machine via
`devices/windows-stage.ps1` before the tag - never on the owner's desktop (§4,
[RELEASE_AND_DISTRIBUTION.md](RELEASE_AND_DISTRIBUTION.md) §2). Exit 1 (`FAIL`) or exit 2/3 (`COULD NOT VERIFY`:
unreachable stage, missing desktop session, timeout, busy lease) blocks the release. Unchanged captures and walks may
be carried forward only by diff under matching stage display/scale conditions (below), never skipped wholesale.

**A waiver covers a known gap, never a "could not verify" the same run just produced.** A sweep that
cannot reach its subject has measured nothing, and signing that off converts an unknown into a
recorded pass - the one conversion the whole sweep exists to prevent. In the reference project the
device smoke returned `VERDICT FAIL .. smoke=no-device/infra`, the gate mapped it to a
waiver-eligible coverage gap, and the waiver was signed. The category was right and the motion was
wrong: **an unreachable interpreter and a genuinely absent device produced the same bucket**, so the
signature covered a tooling defect while appearing to accept a known limitation. Separate them at the
source - an infrastructure fault is not a coverage gap - and make a fresh could-not-verify block the
ship exactly as a FAIL does, since neither one proves the thing.

**Do not repeat unchanged multi-hour walks, screenshot captures, or device sweeps.** Before re-running a
long check (help walk across locales and themes, help capture, store screenshot capture, UI matrix, Wear round walk,
device walk, soak, or full pre-flight) on a subsequent build or release, scope each section (screen, surface, locale,
module) with `tools/check-walk-scope.ps1` or
`git diff --stat <prior valid commit> HEAD -- <section's layouts, UI code, strings, theme, dimens>`. When nothing in
a section's covered area changed and was not extended, and the prior passing walk was itself valid under matching
test conditions (device, OS image, configuration), carry that section forward with the diff recorded as the reason -
for help and store screenshots, via the hash-bound carry-forward attestation of `CONTEXT-HELP` 0.8 and
`PRODUCT-IDENTITY` 0.10, never a blanket bypass and never waiving missing, corrupted, sentinel, or visually changed
artifacts. A string-table edit stales only the surfaces and locales that use the changed keys, not every page in every
locale. An invalid prior walk cannot be carried: for example, Wear AVDs with `hw.lcd.circular=false` report `notround`
and walk the square layout, so verify `round` (`ro.boot.emulator.circular=1`) via `tools/check-wear-round-avd.ps1`
(`dumpsys activity configuration`) before a Wear round walk. State in the release report which sections ran fresh and
which were carried with their justifying diff. Batch fixes and finished parallel work into one candidate before the
final pre-flight, and never run a long device check beside a heavy build (such as Gradle), whose load produces false
failures and a second run.

**A verdict gate that checks only shape is satisfied by boilerplate.** A field that must be non-empty gets
the same sentence eleven times: in the reference project all 11 fixed findings carried one identical
evidence string, all 5 exceptions one identical owner sentence, and 6 summaries were literally `TICKET`,
and every one passed. The gate rejects duplicated evidence and placeholder summaries; a fixed finding's
evidence cites its own command and exit code; an owner exception is recorded in the owner's own words with
the date and where they were said, never as text the agent composed on the owner's behalf.

**A gate that has not run since the last release is itself unverified.** The smoke above had rotted:
three independent defects sat in it at once because nothing had invoked it in months, and they were
found by the release that needed it rather than before. Anything the release depends on runs on a
cadence that does not wait for the release - in the periodic sweep or on a schedule - or its
first run in months happens at the worst possible moment.

**A gate's failure branches are the code that runs least and matters most.** Every gate ships a fixture
test that forces each of its exit codes - pass, defect, could-not-verify, advisory - against a throwaway
repo or synthetic input, plus a positive control that shows it going red on a known-bad input (the pre-fix
build, a dropped row). One misspelled variable in a could-not-verify branch of a release script survived
until a contract pass happened to read it; that exit code had never once run.

## 6. Persona QA (the product compass, as a test)

Test as the real users, not as the author (see [AUTHOR.md](AUTHOR.md) product compass):

- **The happy path reaches a result with zero mandatory configuration.** If a step would stop the
  grandmother opening her photos or the gym-goer starting music, it's a **defect**, not an edge case.
- **Every failure states a human next step** ("Computer is off or not on the same network"), never a
  bare error code or a stack trace in the face.
- **Robust on the real-world path**: weak Wi-Fi, screen lock, headset, dropped connection - graceful,
  no crash, sane lock-screen/background behaviour.
- **Zero jargon** in anything the persona sees.
- **For a destructive action the happy path inverts.** When the core job overwrites or deletes data
  (wipe / fill / format / bulk-delete), "runs with zero friction" is the wrong pass condition: the pass
  condition is that the **confirmation fires and cannot be force-bypassed for dangerous targets**
  (drive/share roots, reparse points/junctions, the system drive or TEMP). A `--force`/`-y` flag skips the
  *prompt*, never the *safety checks*. A silent data-loss path that "passed" a friction-free test is the
  defect.
- **A tool that writes into a directory and may later empty it proves it created that directory** with a
  token only it writes - a prose match on content is not proof (a saved page that happened to contain the
  generator's name was emptied as "our old output"). A folder it cannot prove is treated as foreign even
  under `--force`, and the run goes to a suffixed sibling instead. A reuse shortcut ("output exists, skip")
  is valid only against a completion record written as the run's last step that names the source identity
  and every option that changes the result.

## 7. Audit triggers (test more when these change)

Escalate verification when a change touches: a new screen/worker/repository; lifecycle; concurrency /
listeners / observers; DB schema or migration; player / media / caching / network path; startup; DI
scope; build/minification. In a multi-phase task, audit the just-finished phase before starting the
next ([DEVELOPMENT.md](DEVELOPMENT.md) §11).

**A point fix on a shared contract is half a fix - sweep every site of that contract in the same
ticket.** When the defect is not "this code is wrong" but "this code did not pay what the platform,
the API or the wire format demands", the same debt is almost certainly unpaid elsewhere, written by
the same hand on the same day. The sweep is cheap because the contract names its own call sites; the
alternative is discovering them one production crash at a time. Measured in the reference project:
the identical service-lifecycle contract had already been paid **twice** in one subsystem, each time
as a point fix, and a third service in the same repo was never looked at - it crashed in the field,
was reported by remote diagnostics **three hours after the release shipped**, and cost a same-day
fix-release. Two paid fixes were, between them, the map of every place to look.

**A change to stored user data is the one irreversible class.** A schema or format change is proven by
upgrading data the previous version wrote, never by "it loads" on fresh data, and a migration defect once
caught is fixed, never baselined.

## 8. Gate cost - keep the machinery cheap without weakening it

A mature project accumulates mechanical gates, and they start costing real waiting time. The instinct
is to prune the ones that never catch anything. Measured on the reference repo over three weeks - 8,562
gate runs, 555 failures, 2,803 minutes of wall time - that instinct was wrong, and the correction is
worth carrying everywhere.

- **Measure the per-gate distribution before proposing that any gate be removed, weakened or
  reordered.** The distribution is extremely skewed: one gate (detekt) was 86% of all gate wall time,
  while the thirteen gates that never fired once cost 133 minutes between them - 4.7%. Deleting the
  quiet gates removes insurance and buys a rounding error. Optimise the head.
- **A gate that never fires is not evidence that it is useless.** It may be the reason the failure
  stopped happening. Retire one only on a stated argument about the risk, never on its own silence.
- **The argument that does carry weight is demonstrated redundancy, not silence.** Silence says a
  gate found nothing; redundancy says a *cheaper check already standing in front of it* found
  everything it would have. Measure the pair, not the gate alone. In the reference project an
  expensive static-analysis step ran in **291 closures, and in 291 of 291 the cheap lexical pass had
  already come back clean** - the expensive one never ran on a tree the cheap one had objected to -
  while **real findings the cheap pass missed, over the whole corpus, came to 0**. It cost **21.4% of
  the summed gate wall**, and a closure that ran it took **67.1 s against 26.6 s** for one that did
  not. That is a retirement argument; "we have not seen it go red" is not. One trap inside it:
  **count findings, not non-passes.** That gate's only two non-PASS verdicts were *could not verify*,
  which is not yield - reading them as "it caught two things" is how a redundant gate survives its
  own audit.
- **Every number a gate rests on ships with its date and the one command that regenerates it.** A
  threshold is a measurement, and a measurement decays. In the reference project a concurrency bound
  of **14.1 s**, measured on one date, was still refusing work seven weeks later when the real median
  over 157 runs was **56.0 s** - about **4x drift**, with the documented figure quoted all the while
  as if it were current. The second-order failure is worse than the first: **a standing refusal
  blinds the audit that would have caught it**, because the range it forbids produces no runs, so the
  data that would show the bound is wrong can never be collected. Date every threshold, name its
  regenerating command beside it, and treat a bound that has never been re-measured as an assumption
  rather than a limit.
- **Cache a clean verdict against a fingerprint of every input the verdict can depend on** - the
  analysed sources, the tool's config, its baselines, the build files and the gate script itself. In
  the reference repo 56% of the expensive gate's runs analysed a tree in which nothing it reads had
  changed since the previous run, which is simply what closing one task file by file produces. Four
  conditions make this safe, and all four are load-bearing: cache only the fully-clean verdict, because
  it holds for every later caller's scope; never cache a scoped or partial pass, and never cache a
  failure; re-compute the fingerprint after the run and store it only if it still matches, so a
  concurrent edit is never certified; and check the cache **before** queueing for the build lock, since
  the queue is part of what you are avoiding. Give it an explicit bypass flag and use that flag on the
  release and CI paths, where the point is the run itself, not the answer.
- **Reuse unchanged long device walks and visual captures by diff (§5)** rather than repeating multi-hour runs when the covered code, visible UI, and conditions did not change; re-run only the changed slice.
- **A recorded step duration usually includes waiting for the lock, not just the work.** The same gate
  measured 152 s averaged across recorded runs and 25 s when invoked directly on a warm daemon. Both
  are true; they answer scheduling cost and compute cost. State which one you mean.
- **Never disable a check on the product to make the loop faster.** Speed comes from not repeating work
  whose inputs did not change, not from checking less. If such a gate is genuinely too slow, cache it,
  narrow its trigger or move it off the hot path - do not silence it.
- **A check on our own tooling is the opposite case: deletion comes first.** Asked to make the loop faster,
  rank the measured time sinks, ask of each "does this check the product or our tooling", and offer to
  delete the tooling checks, with the minutes each one saves. Caches and parallelism come after deletion was
  offered and refused.
- **A gate whose refusals are mostly false is removed, not tuned** - a false finding costs as much as a
  miss (§1). A failure mechanism fires at the moment of refusal and names the one command to run now; never
  propose a periodic digest of failures instead.

## 9. Applying to a new project

1. Adopt the flagship rule (§1) and the evidence ladder (§2) as the definition of "done", and split the tests
   into the fast tier (5 s or less) and the release tier from the first suite on (§2).
2. Stand up unit tests for domain logic; add integration tests where a mock would hide a real break.
3. Script the pre-release sweep (§5) with a written verdict; wire it to the release gate.
4. Write the persona happy-path (§6) as a repeatable check, not a vibe.
5. Once the gates are more than a handful, measure their cost distribution (§8) before tuning any of them.
