---
name: windows-stage
description: 'Check Windows app windows, UI, screenshots and display scaling on the stage VM, not on the owner''s desktop. Triggers: «проверь окно», «сними скриншоты», «проверь масштаб», «прогони UI на стенде».'
---

# Windows stage - visual work runs off the owner's desktop

The rule is [TESTING_AND_QA.md](../../rules/TESTING_AND_QA.md) section 4: anything that opens a window, injects input or
takes a screenshot of a Windows app runs on the stage machine. This skill is the procedure.

**Stays on the development PC:** builds, unit tests, rendering that creates no window (one moved off screen is still a window), and I/O or performance measurements - whatever shows no window, injects no input, or measures real-host I/O (the stage is for visualization and processes as such, never I/O benchmarks).
**Must run on the stage pool (`HW11`, `STAGING`, `STAGING2`):** help, guide and store picture generators, GUI `--selftest` invocations and ad-hoc WPF/WinForms test
harnesses (`PresentationFramework`, `PresentationCore`, `System.Windows.Forms`, `SelfTest*`) unless mechanically
proven headless (no window creation or `Show`/`ShowDialog`/`Activate`/`Application.Run` path) - neither
`-WindowStyle Hidden` nor comments claiming "shows no window" are proof.
**The stage is yours to run:** start it, claim and release its lease, and inside it use administrator rights
(`-Elevated`, or its SSH shell), change settings, install and reboot - ask the owner for none of it.
**What it cannot give** (a real GPU, several monitors or mixed DPI between them, Defender or SmartScreen, a specific
peripheral) is recorded as not run; the owner's desktop is used only on the owner's word for that check.
**An unreachable or busy stage defers the check**; it is never moved to the owner's desktop.

## Step 0 - Resolve the plugin root

The same resolution as [spec-all](../spec-all/SKILL.md) Step 0: print the resolved path and paste it literally.

```powershell
pwsh -NoProfile -File "<root>/tools/harness/devices/windows-stage.ps1" <check|up|setup|run|shot|release> <arguments>
```

`-Help` prints every parameter. The machine (or pool of machines) is named by `<portfolio root>\stage.json`:
either a single stage object or `{"stages": [...], "root": "...", "width": 1920, "height": 1080}` (entries inherit
top-level `root`, `width`, and `height`). Without `-Stage`, a pool reuses the stage this session already holds
(so `-Hold` pins subsequent `run`, `shot`, `setup`, and `release` calls to it) or claims the first free stage
atomically (`-Any`). Pass `-Stage <name>` to target one stage by `name`, `ssh`, `vm`, or `leaseKey`.

**A machine with a person's live session is taken by name only.** An entry with `"byNameOnly": true` (a laptop whose
signed-in browser somebody uses) is never picked by the pool; `-Stage <name>` reaches it, and the tool warns before it
runs anything there. On every stage, a stage script stops only the processes it started itself (keep the object of
`Start-Process -PassThru`); never stop `chrome`, `msedge` or any program by name.

## Step 1 - Check

`check` is read-only and takes no lease. For a pool it probes every stage and exits 0 if at least one is ready,
1 if reachable but none ready, or 2 if all are unreachable. For one stage, exit 0 is ready; 1 names what `setup`
must fix; 2 means the stage does not answer - run `up`, which starts its VM (`vm` in `stage.json`) and reboots a
guest left at the sign-in screen. `run` and `setup` start a stage that is off or asleep by themselves. Only when `up` fails
too is the check recorded as not run.

`check` reports the signed-in desktop's real size and DPI, a locked or disconnected session, and an attached viewer
(Hyper-V enhanced session or RDP). Any of the last three is not ready, and `setup`, `run` and `shot` stop with exit 2:
close the viewer, then `up` reboots to an active console session.

`setup` sets the screen size and the scale and installs PowerShell 7; add a runtime the product needs with
`-Package <winget id>` (for example `Microsoft.DotNet.DesktopRuntime.10`). It is safe to repeat.

## Display scaling

`setup -Scale 125|150|175|200 -Hold` sets the scale, reboots the stage and waits for the session (a few minutes at
most), so every program starts at that system DPI. Run and shoot, then put it back with `setup` (no `-Scale` is 100)
before `release`. The reboot closes whatever was left running. A script that clicks or captures declares itself
DPI-aware, or its coordinates are virtualised above 100 percent.

## Step 2 - Run

Build here first. Push the built program and the scripts with their repository layout, so a script that finds its root
from its own path works unchanged:

```powershell
pwsh -NoProfile -File "<root>/tools/harness/devices/windows-stage.ps1" run -Base . `
    -Push "bin\Release,scripts,help-map.json" -Command "& .\scripts\Capture.ps1 -NoBuild" -Pull "docs\help" -Out .
```

- The command runs as the signed-in user (`-Elevated` for an installer), in the work folder, in PowerShell 7
  (`-Shell powershell` where a script needs Windows PowerShell). Its exit code is reported; exit 1 also means a `-Pull`
  item did not appear.
- Without `-Out`, pulled items land in `temp\stage\<job>`; `-Out .` puts them where a local run would.
- The stage has no repository, toolchain or secrets: push what the script reads, and never push a key, a token or
  personal data.
- **The stage goes to sleep when its lease ends** - after a `run` or `setup` without `-Hold`, and at `release` - because an
  awake one holds this PC's memory. It wakes with its session in place, in about 20 seconds. For several calls in a row
  pass `-Hold` on each and end with `release`. `up` leaves it awake: for SSH work use `up -Hold`, then `release`.
- `up`, `setup` and `release` restart and sleep the stage themselves; `filedo power` has no place there (no FileDO on it).
- A GUI program has no exit code unless the command starts it with `Start-Process -Wait -PassThru`.

## Step 3 - Look

For developing a layout: start the program with `run -Work <name> -Hold -Command "Start-Process .\app.exe"`, then take
pictures as often as needed and open them:

```powershell
pwsh -NoProfile -File "<root>/tools/harness/devices/windows-stage.ps1" shot -Process app -Out temp\stage\app.png
```

`shot` without `-Process` takes the whole screen. Before the next build, stop it with `run`
(`Stop-Process -Id <the id your Start-Process -PassThru returned>`). End with `release`, on failures too, to sleep and free it.

## Release pre-flight gate

Owner order 2026-12-20 supersedes the 2026-11-13 "UI form checks never run in the release" carve-out (which predated
the dedicated stage VM): before cutting a Windows desktop/GUI release tag, run the product's visual and UI checks
(form/control layout and interaction suites, on-screen UI scenes, shown-window captures, declared display-scaling
checks) on the stage machine via this tool ([RELEASE_AND_DISTRIBUTION.md](../../rules/RELEASE_AND_DISTRIBUTION.md) §2,
[release skill](../release/SKILL.md) Phase 2).

- Exit 1 (`FAIL`) or exit 2/3 (`COULD NOT VERIFY`: unreachable stage, missing desktop session, timeout, busy lease)
  blocks the tag; never fall back to the owner's desktop.
- Record the stage machine name, screen size, display scale, commands, exit codes, pulled evidence, and
  fresh-vs-carried scope in the pre-flight verdict.
- Finish every release run with `release`, so the stage sleeps and returns to other sessions.

## What a stage result proves

One display at the configured size and the scale the run used (name it), a virtual GPU, and the stage image's own
Windows: it says nothing about mixed DPI, a real GPU, Defender or SmartScreen, real-host I/O or performance, or a clean install. The equipment and its limits are
`TEST-LAB-WINDOWS`; name the stage in the result. A full-screen picture can carry the Windows activation watermark, so a
store or help picture is taken per window.
