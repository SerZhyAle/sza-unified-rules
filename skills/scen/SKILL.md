---
name: scen
description: 'Run an owner-dictated scenario live on device/stage/web, visually inspect every screen as a novice, and file bug/UX tickets. Triggers: /scen, «сценарий», «пройди сценарий», «оцени UX».'
---

# Scenario walk (`/scen`) - live UX evaluation and ticket capture

Execute an owner-dictated free-form scenario live on a real device, emulator, stage VM pool (`STAGING` / `STAGING2`), or web app. Capture and
visually read **every** distinct screen as a first-time novice user, prove the final outcome with concrete runtime
signals, release every lease, deduplicate against existing tickets, and file net-new defects and UX/visual/copy/ergonomics
improvements directly as `Draft` tickets (reserve `-AwaitApproval` only for major new product features or changes
reversing a recorded owner decision).

For structured, pre-authored catalog runs (`schema: fms-exchange-lab-scenarios/1`) with `nodes.json` and novice-lexicon
scoring, use [lab-run](../lab-run/SKILL.md) instead. Canon: [TESTING_AND_QA.md](../../rules/TESTING_AND_QA.md) §2 and §4,
[OWN_PROGRAMS_FIRST.md](../../rules/OWN_PROGRAMS_FIRST.md).

## Guard rails

- **Observe, do not fix inline.** A `/scen` pass never edits product code. Record defects, UX friction, and copy issues
  in the walk log and file tickets in the owning project(s).
- **Never grant permissions or flip own-program switches yourself.** Decline optional prompts (for example remote
  control opt-in dialogs) unless the owner explicitly asked to enable that switch.
- **Protect personal devices and accounts.** Check per-device permissions (for example `DEVICE_FLEET.md` when the repo
  has one) before touching a phone, tablet, or watch. Never run destructive verbs (`wipe-data`, `uninstall`, clear) on a
  personal device or wipe the owner's data/accounts.
- **Windows UI stays off the owner's desktop.** Any Windows window, input injection, or screenshot runs on the stage VM pool (`STAGING` / `STAGING2`)
  via [windows-stage](../windows-stage/SKILL.md); only the owner's explicit word allows using their desktop.
- **Always release leases.** Release every claimed lease on both success and failure paths before replying.
- **Scrub credentials from scratch dumps.** Never write passwords or tokens into logs or tickets. Before finishing, scan
  temporary UI trees/logs created during the run and delete any file holding plaintext credentials.

## Step 0 - Resolve plugin root and scenario scope

Resolve `<root>` the same way as [spec-draft](../spec-draft/SKILL.md) Step 0 (print the resolved path and paste it
literally into later commands).

Parse the owner's dictated scenario:
1. **Goal & steps:** what the user wants to accomplish end to end.
2. **Target & form factor:** Android phone/tablet/watch, Windows on stage VM pool (`STAGING` / `STAGING2`), or web; orientation and resolution.
3. **App & build:** package id and observed version (debug vs release/store).
4. **End state:** leave the final scenario state actively running (for example slideshow + music) or restore prior state.
5. **Comparison run?** If repeating an earlier `/scen` on another form factor or newer build, list the prior ticket ids
   up front so improvements and reproduced bugs are recorded without filing duplicates.

## Step 1 - Lease target(s) before first touch

- **Android:** claim via [device-lease](../device-lease/SKILL.md) (`device-lease.ps1 -Verb Claim -Id <serial>`) or
  [android-device](../android-device/SKILL.md). Exit `3` means a live sibling holds it: report the holder (`project`,
  `reason`, `seen`) and **stop** - never wait, poll, steal a lease, or touch the target.
- **Windows:** use [windows-stage](../windows-stage/SKILL.md) (`windows-stage.ps1`).
- Record equipment model, OS version, resolution, orientation/form factor, UI locale, and observed app package/version.

## Step 2 - Drive the scenario and visually inspect every screen

Drive step by step with the platform's sanctioned tool (`android-device` / repository `adb.ps1`, `windows-stage`, or
browser).

- **Visual-first rule (non-negotiable):** take a screenshot at **every** distinct screen, dialog, overflow menu,
  loading/rescan state, error state, and final state, and **open every screenshot with the image-reading tool** before
  moving on. Accessibility XML never catches barcode smears, clipped buttons, squished icons, half-sliced dialogs,
  nav-bar bleed-through, or overlapping overlays.
- **Judge through the novice persona** (laziest non-technical user) using the 7-point checklist in
  [references/capture-and-filing.md](references/capture-and-filing.md):
  1. Clipping & system-bar insets
  2. Overlaps & alignment
  3. Wrapping & dead space
  4. State, counters & auto-refresh feedback
  5. Novice copy, jargon & affordances
  6. Side effects & accidental touch traps
  7. Stability (ANR / crash capture)
- **Driving traps to avoid:**
  - Always pass `-Exact` on `tap-id` when a short id prefix-matches a sibling (for example `btnSave` vs `btnSaveAsCopy`).
  - Pass `-NoIdle` on screens with active playback, ticking counters, or animations so `uiautomator` does not hang.
  - Wait for long scans/loads inside one bounded shell loop, never by polling across turns.
  - Check touch zones before tapping bare fullscreen media so you do not trigger accidental copy/move/delete actions.
- **ANR / crash reflex:** if an ANR or crash dialog appears, **screenshot it and capture `logcat` (`system`/`events`/
  `main`, timeout, CPU%, PID/thread) BEFORE closing or force-stopping the app.** Force-stopping first destroys the trace.

## Step 3 - Verify outcome with hard signals

Never claim "should work", "probably fixed", or "looks good". Collect hard evidence matching the scenario (recipes in
[references/capture-and-filing.md](references/capture-and-filing.md)):

- Dynamic content / slideshow: two time-separated screenshots inspected visually to prove automatic advance.
- Background audio / playback: `dumpsys audio` showing `AudioPlaybackConfiguration ... state:started` for the app UID.
- Active UI: focused activity/window dump and final screenshot inspected visually.
- Leave the requested end state running if asked; otherwise restore cleanly.

## Step 4 - Write walk log, scrub secrets, release leases

1. Write `ux_walk_<target>_log.md` in the session scratch folder containing: device/OS/app/version header, improvements
   vs any prior build/form factor, existing tickets reproduced (not re-filed), chronological screenshot index with crisp
   per-screen observations, and final verification proof.
2. Grep temporary UI dumps/logs from this run for any plaintext password or token typed during the walk and delete every
   matching scratch file.
3. Release all leases and verify exit `0`:

```powershell
pwsh -NoProfile -File "<root>/tools/harness/devices/device-lease.ps1" -Verb Release -All
```

(On `STAGING` / `STAGING2`, finish with `windows-stage.ps1 release`.)

## Step 5 - Deduplicate and file net-new tickets

1. Read open/recent tickets in the owning project(s) (`PLAN/` and `spec-draft.ps1 -DedupQuery`). Never re-file a defect
   already captured on another device or form factor; list it under "already-filed tickets reproduced" instead.
2. Group related findings cohesively by surface or root cause (no micro-ticket spam, no kitchen-sink monoliths).
   Add `-Verify stage` to every ticket of a Windows product whose proof is a walk on a stage (`TASK-FLOW` 0.78).

3. File **sequentially** via `<root>/tools/harness/portfolio/spec-draft.ps1` (templates and batch loop in
   [references/capture-and-filing.md](references/capture-and-filing.md), flags in [spec-draft](../spec-draft/SKILL.md)):
   - **Defects** (ANR, crash, clipping, overlap, stale state, broken control, silent audio stop) -> `-Slug bugfix-<kebab>
     -Priority 90` (`Draft`). Technical English body with device/version, repro steps, bounds/log lines, and screenshot
     paths (or `-Attach`).
   - **UX / visual / copy / ergonomics improvements** -> `-Slug ux-<kebab> -Priority 50` (`Draft` - accepted
     immediately for `pq`, no `-AwaitApproval`). Clear English body starting with `DO:` describing what a novice
     sees today and how it should improve (reserve `-AwaitApproval` only for major new product features or changes
     reversing a recorded owner decision).
4. Hit a defect or friction in the owner's own CLI/program during the walk? Log exact command + output in
   `~/.claude/memory/own-programs-gaps.md` and file it in the owning product queue per
   [OWN_PROGRAMS_FIRST.md](../../rules/OWN_PROGRAMS_FIRST.md).

**Filing switch.** A ticket that *schedules* a walk, scenario campaign, load run or scenario design for a
product with releases is filed with `-ReleasePrep`, so it waits for release preparation. Defects and
improvements found by a walk are ordinary tickets, without it. The walk the owner dictates now starts now.

## Step 6 - Report concisely in Russian

- Scenario outcome, hard proof (screenshot + audio/activity/exit codes), and lease release confirmation.
- Improvements observed vs prior build or form factor (if comparing).
- Already-filed tickets also reproduced (confirming zero duplicates).
- Clickable `file:///` links to every newly filed ticket, split into Bugfixes (`Draft`, p90) and UX improvements (`Draft`, p50). Never quote `position=0/0`.
