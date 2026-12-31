---
name: android-device
description: 'Drive and test Android apps on phone, watch, or emulator via the shared harness tool without fixed sleeps. Triggers: «тестируй на телефоне», «проверь на устройстве».'
---

# Shared Android device testing (`android-device`)

One shared CLI for every Android repository; write no throwaway adb scripts.
Each repository declares its package id, modules, special screens, DataStore files, extra log patterns, and protected
device serials in `.sza-profile.json` under `android` (`HARNESS-PROFILE` rule 20).

Run it as:

```powershell
pwsh -NoProfile -File tools/harness.ps1 devices/android-device <verb> [options]
```

## Standard device-run lifecycle

**Start an emulator only when the device step starts, with `boot -Avd <name> -Json`** (a hook refuses `emulator.exe`):
it claims `avd:<name>` (exit `3`: cap full, `-WaitSec` waits; robots wait >=600 s), starts on the AVD's port and returns the serial for
`-DeviceId`. Optional: `-ReadOnly`, `-NoAudio`, `-NoSnapshot`, `-NoSnapshotSave`, `-MemoryMb <n>`.

Read `data.host` and `data.adbServerPort`. The first `hosts[].emulator` in the portfolio's `stage.json` supplies
`sdk`, `avdHome`, `memoryMb`, `cap` and `tunnelPort`. Keep platform-tools at the same version on both PCs.
If the host is unreachable, lacks the AVD or has a different adb, boot explains the local fallback.
Use `-LocalOnly` for a new local start. Pass the serial as usual. For direct calls use
`adb -P <adbServerPort> -s <serial>` or scope `ANDROID_ADB_SERVER_PORT` to that Gradle invocation.
Release the returned `leaseKey` in `finally`, even after a failed install.

1. **Pre-flight & device selection:** run `ready -Json` (pass `-ClaimFree` or `-DeviceId <serial>`). Physical devices
   are preferred before emulators; mutating verbs claim a machine-wide lease via [device-lease](../device-lease/SKILL.md)
   and exit `3` naming the live holder if another session holds the target.
2. **Open state journal:** run `state-begin -Json` before making device or app changes. It snapshots `wm density`,
   `wm size`, `font_scale`, rotation lock, system/app locales, night mode, stream-3 media volume (recording the
   original and muting physical devices to `0`, never touching ring/alarm), and declared DataStore files, and marks the
   starting logcat cursor.
3. **Drive by steps (no fixed pauses):** use `start`, `tap` (`-ResourceId` / `-Label` / `-X -Y`), `type` (`-ResourceId`
   `-Text`), `swipe` (`-Direction up|down|left|right`), `key`, or `rotary`. Each action waits until the screen changes
   and settles, then returns the updated screen tree, optional screenshot (`-Shot` / `-Picture`), and app errors since
   the previous step.
   - Pass `-FixedPauseMs <ms>` (or configure `screens.<name>.fixedPauseMs`) **only** when a screen never rests
     (for example during video playback or live sensors).
   - Use `-NoIdle` (or `screens.<name>.noIdle: true`) on screens with ticking readouts where `uiautomator` refuses idle.
4. **Close and restore:** run `state-check` (`restore`) on pass and failure paths. It restores density, size, font scale,
   rotation, locales, night mode, DataStore files, removes `push` files, leaves physical stream-3 media volume muted at
   `0` (never restoring a non-zero original; `-NoRestore` stays read-only and exits `13` if volume > `0`), force-stops
   the app under test (never clearing app data), verifies `dumpsys audio` has no active playback or recording (exiting
   `13` if still active or unchecked), sends `KEYCODE_SLEEP` on physical targets (on pass and failure paths; `-NoRestore`
   stays read-only), and releases the run-owned lease (shutting down the emulator first; `-KeepLease` keeps the lease).
   Release the lease right after the device step with `device-lease.ps1 -Verb Release` (which shuts down emulators and
   quiets physical targets), then go on.

## Rules that stay in force

- **FileDO first for local files, logs and packages:** For a remote AVD use the harness, which routes by serial. For standalone file transfer, log reads, and package checks or
  update-in-place APK installs, prefer FileDO MCP (`copy` with `host="adb:<serial>"`, `android_log`,
  `android_packages`) or `filedo` CLI (`filedo copy --host adb:<serial>`, `filedo android log --host adb:<serial>`,
  `filedo android packages --host adb:<serial> [--name <text>|--install <apk>] --json`). Use single-host
  `--host adb:<serial>` (not `--from-host`/`--to-host`); mutations stay in shared storage, `--install` runs
  `install -r` only (never `-d`, uninstall, or clear data), and `android_log` never clears unless `--clear` is set.
  `android-device.ps1` routes `pull`, shared-storage `push`, `log` (`Tail` `1..5000`), and `install` through FileDO
  with automatic `adb` fallbacks and a one-line reason (`run-as:`, `/data/local/tmp/`, `version-downgrade`
  `install -r -d`, absent/older/disabled FileDO); `boot`, UI driving, and `state-begin`/`state-check` stay here.
- **One emulator at a time:** run them one after another, releasing each first; only a phone and a watch run together.
- **Silent physical runs:** stream-3 media volume is muted to `0` at claim/`state-begin` with the original recorded and
  left muted (ring/alarm untouched). `key` and `shell` refuse volume raises and mute toggles on physical devices (exit
  `5`); prove playback via `dumpsys audio` (`state:started`) and `dumpsys media_session`, never audible sound.
- **Protected personal phones:** `wipe-data` and `uninstall` refuse with exit `5` on serials listed in `protectedSerials`
  (or `SZA_PROTECTED_DEVICE_SERIALS`) even when `-Yes` is passed.
- **Only changed walks rerun:** follow [TESTING_AND_QA.md](../../rules/TESTING_AND_QA.md) §4-5.

## Common verbs & exit codes

| Verb | Purpose |
| --- | --- |
| `boot` | Start a leased AVD (or find it running) and return its serial |
| `devices`, `ready` | List online targets and verify readiness / package / lease |
| `state-begin`, `state-check` / `restore` | Snapshot before run, restore all drifted state + pushed files after |
| `install`, `start` / `launch`, `stop` | Install APK (`-Module`, `-Flavor`, `-Apk`) and launch/stop activity (`-Screen`) |
| `tap` / `tap-id` / `tap-label`, `type` / `set-text`, `swipe`, `key`, `rotary` | Step-settled UI actions returning screen + `-Shot` + errors since last step |
| `screen` / `uidump`, `picture` / `shot`, `clip-check` | Inspect node tree, capture screenshot (`FLAG_SECURE`-aware), check watch/display clipping |
| `log`, `logcat-clear`, `pull`, `push`, `prefs`, `shell` | Filtered app logs (`-SinceStart`, `-SinceLastStep`, `-ErrorsOnly`), file transfer, shell |

Key exit codes: `0` OK, `1` bad args / adb missing / module mismatch, `2` offline, `3` leased by another session / ambiguous,
`4` package missing, `5` destructive verb refused (missing `-Yes`, `clear`, protected serial, or physical volume raise/unmute), `7` adb/uiautomator error,
`8` node missing / sliver / under keyboard, `9`/`10` clip-check failure, `11` physical setting change needs `-Yes`,
`12` `rotary` on non-watch, `13` state drift remains, `14` `set-text` readback mismatch.
