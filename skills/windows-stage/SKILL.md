---
name: windows-stage
description: 'Check Windows app windows, UI behaviour and screenshots on the stage VM, not on the owner''s desktop. Triggers: «проверь окно», «сними скриншоты», «прогони UI на стенде».'
---

# Windows stage - visual work runs off the owner's desktop

The rule is [TESTING_AND_QA.md](../../rules/TESTING_AND_QA.md) section 4: anything that opens a window, injects input or
takes a screenshot of a Windows app runs on the stage machine. This skill is the procedure.

**Stays on the development PC:** builds, unit tests, offscreen rendering - whatever shows no window and injects no input.
**The owner's desktop is used only** when the check needs what the stage cannot give (a real GPU, several monitors or
mixed DPI, Defender or SmartScreen, a specific peripheral, the owner's own acceptance) - say which before starting.
**An unreachable or busy stage defers the check**; it is never moved to the owner's desktop.

## Step 0 - Resolve the plugin root

The same resolution as [spec-all](../spec-all/SKILL.md) Step 0: print the resolved path and paste it literally.

```powershell
pwsh -NoProfile -File "<root>/tools/harness/devices/windows-stage.ps1" <check|setup|run|shot|release> <arguments>
```

`-Help` prints every parameter. The machine is named by `<portfolio root>\stage.json`.

## Step 1 - Check

`check` is read-only and takes no lease. Exit 0 is ready; 1 names what `setup` must fix; 2 means the stage cannot be
reached or nobody is signed in - record the check as not run and go on with other work.

`setup` sets the screen size and installs PowerShell 7; add a runtime the product needs with `-Package <winget id>`
(for example `Microsoft.DotNet.DesktopRuntime.10`). It is safe to repeat.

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
- A GUI program has no exit code unless the command starts it with `Start-Process -Wait -PassThru`.

## Step 3 - Look

For developing a layout: start the program with `run -Work <name> -Hold -Command "Start-Process .\app.exe"`, then take
pictures as often as needed and open them:

```powershell
pwsh -NoProfile -File "<root>/tools/harness/devices/windows-stage.ps1" shot -Process app -Out temp\stage\app.png
```

`shot` without `-Process` takes the whole screen. Before the next build is pushed, stop the program with another `run`
(`Stop-Process -Name app`). End with `release` - it gives the stage back to other sessions.

## What a stage result proves

One display at the configured size and 100 percent, a virtual GPU, and the stage image's own Windows: it says nothing
about other scales, a real GPU, Defender or SmartScreen, or a clean install. The equipment and its limits are
`TEST-LAB-WINDOWS`; name the stage in the result. A full-screen picture can carry the Windows activation watermark, so a
store or help picture is taken per window.
