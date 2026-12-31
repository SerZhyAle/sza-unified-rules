---
name: device-lease
description: 'Lease a phone, watch, emulator, host, or browser profile before driving or lab runs. Triggers: busy target, «устройство занято», «эмулятор занят», «возьми устройство».'
---

# Device lease - one target, one session, the whole machine

Sessions of different projects share one adb server, the same attached phones and watch, the same emulator ports,
the same test PCs and server hosts, and the same lab browser profiles. `adb devices` says an Android target is online
and a remote host answers SSH/RDP whether or not somebody is mid-run on it, so without a claim the collision is found
by breaking something: a sibling's APK replaced, its HOME switched, a shared server restarted mid-scenario, a browser
profile navigated away, and a false FAIL written down by both sides. A lease says "this session is driving this target";
it lives in the portfolio root, outside every repository, so a session in one project sees the lease of a session in another.

The rule is [TESTING_AND_QA.md](../../rules/TESTING_AND_QA.md) section 4; this skill is the procedure.

## Step 0 - Resolve the plugin root

The same resolution as [spec-all](../spec-all/SKILL.md) Step 0: print the resolved path and paste it literally. The tool is
a script, not a command on the path, and it runs from any folder:

```powershell
pwsh -NoProfile -File "<root>/tools/harness/devices/device-lease.ps1" -Verb <Claim|Release|List|Status|Sweep> <arguments>
```

## Step 1 - Look, then choose

Reading needs no claim. Run `adb devices` and `device-lease.ps1 -Verb Status` (who holds what: key, session, project, last
activity, reason; pass `-Id` or `-NodeMap`/`-Node` to filter to specific targets). A target with no lease is not proof it
is free - the lease is advisory, and a session that never claimed leaves nothing: read what it is showing before the first
touch, and leave it if a scenario is running.

## Step 2 - Claim before the first touch

A touch is anything that changes the target or what it shows: install, uninstall, launch, input, a settings or density
change, clearing app data, `logcat -c`, a reboot, a port forward, starting or killing an emulator, driving a Windows PC
UI/share/service, restarting an exchange server, or opening/navigating a shared browser profile.

| You need | Claim |
| --- | --- |
| one named phone or watch | `-Verb Claim -Id <adb serial> -Reason "<ticket, scenario>"` |
| a phone or watch that answers under two serials (USB and wireless) | `-Id <serial one>,<serial two>` - all or none |
| any free emulator of a list | `-Id avd:<name one>,avd:<name two> -Any` - the first free one; read `id` of the answer |
| a running emulator you found | its AVD name first: `adb -s <serial> emu avd name` locally or the remote boot result's `avd` (the first line), then `-Id avd:<name>` |
| a Windows PC or server host | `-Verb Claim -Id node:<id> -Reason "<ticket, scenario>"` |
| a lab browser profile | `-Verb Claim -Id browser:<name> -Reason "<ticket, scenario>"` |
| named nodes from a local node map (`nodes.json`) | `-Verb Claim -NodeMap "<lab>\nodes.json" -Node <id1>,<id2> [-Id browser:<name>] -Reason "<scenario>"` |

The key of an emulator is `avd:<name>`, claimed **before** the process starts: its serial is a port and the port moves, and
the AVD name is what stays. Start the emulator only after the claim. When `-NodeMap` and `-Node` are passed, each node resolves `leaseKey` (if present), else `avd:<avd>`, else
`adbSerial`, else `browser:<id>` (when `kind` is `browser`), else `node:<id>`; unresolved `<..>` placeholders are refused
with exit 1. Several keys/nodes in one `Claim` call are taken all or nothing. A key is a plain name (letters, digits, `.` `_` `:` `-`). After a successful `Claim` of a physical Android serial (skipping `avd:`, `emulator-`, `node:`, `browser:`, `host:`), `device-lease.ps1` probes adb only when already running (or `SZA_ANDROID_ADB` is set), deduplicates USB/Wi-Fi aliases, and mutes stream-3 media volume to `0` (recording the original in `device-prepare:` / JSON `prepared`, never touching ring/alarm); offline targets or absent adb still exit `0`. Claim alone opens no tunnel.

Use `android-device boot -Avd <name> -Json` to claim and place an emulator. The first `hosts[].emulator` in the portfolio's
`stage.json` sets `sdk`, `avdHome`, `memoryMb`, `cap` and `tunnelPort`. Match platform-tools versions on both computers.
A remote boot uses that host's cap. `-LocalOnly` requests a local start. For direct adb use `-P <adbServerPort>` from
the boot result, or set `ANDROID_ADB_SERVER_PORT` for that Gradle run. In `finally`, release the returned `leaseKey`.
The last remote release stops the host's adb server and the local SSH tunnel.

## Step 3 - Read the exit code

| Exit | Meaning | You do |
| --- | --- | --- |
| 0 | claimed, or already yours | go on; a repeated claim is harmless and counts as a sign of life |
| 3 | another live session, or another holder of this one, has it | take a different target, or defer the device stage and do the work that needs no target first (build, static checks, specs); **never wait for it, poll it, or touch it** |
| 1 | a bad key or holder label, or the store cannot be reached | fix the call; the message says which |
| 4 | a release was refused - such an owner has that lease | leave it; it is not yours to give back |

A lost claim names the holder: session, project, last activity, reason. If the owner needs to know, say it in the answer;
do not delete the lease file. A lease whose session went quiet, or that outlived its ceiling, is swept by whoever reads
next; the numbers live in the `Device` row of `Get-AgentLockTimings` in `tools/harness/locks/agent-lock.ps1` and nowhere
else. A run longer than that claims again at each stage.

## Step 4 - Leave it as you found it, then release

Put back what the scenario changed - font scale, density, locale, orientation, permissions, the app's own data - or write
what is left behind into the ticket. Then, on the success path and on the failure path alike:

```powershell
pwsh -NoProfile -File "<root>/tools/harness/devices/device-lease.ps1" -Verb Release -All
```

`-All` gives back every lease of this session and holder and no other. Before a lease goes, the tool gives this PC's
memory back and leaves physical Android targets quiet: it shuts down the emulator (`avd:`, `emulator-`), saves the stage
VM (a `node:` key with a `vm` in `stage.json`), whose session resumes at the next start, and on a physical Android
serial force-stops the app under test (never clearing app data), verifies `dumpsys audio` shows no active playback or
recording, keeps stream-3 media volume muted at `0` (re-muting if drifted, never raising back to non-zero or touching
ring/alarm), and turns the screen off (`KEYCODE_SLEEP`). Read its `device-rest:` line; `left running` or `left active`
with an error is yours to finish (`adb -s <serial> emu kill` on its host, or stop the remaining audio/recording). Physical runs
refuse volume raises; prove playback via `dumpsys audio` (`state:started`) and `dumpsys media_session` instead of
audible sound. `-KeepRunning`
only when the owner is using the target or another session takes it next. `-Package` overrides the Android package(s)
to force-stop when needed (otherwise `Release` resolves them from the lease project's `.sza-profile.json` via
`repos.json`). `-Verb Rest [-Id <key>]` does the same for a target nobody holds; without `-Id`, for every stage VM.

Release at the end of the scenario, not at the end of the
task: the research, the spec and the gates need no target, and everyone behind you waits for as long as you hold it.

## Subagents

A subagent shares its parent's session id, so without a label the same claim answers "already mine". A subagent handed
the parent's target claims with no label of its own and never releases what the parent took. One that does not drive a
device has no use for MCP or adb tools at all ([AI_USAGE.md](../../rules/AI_USAGE.md) section 3).

Subagents that drive **their own** targets side by side each take a **holder label**: `-Holder <label>` on every call
(`device-lease.ps1`, `windows-stage.ps1`, `windows-host.ps1`, `android-device.ps1`), or `SZA_DEVICE_HOLDER` set in the same command. Another holder of the session is then refused like a stranger and told the label, and `-Verb Release -All`
keeps to the caller's own. A label is at most 64 letters, digits, `.` `_` `:` `-`. A lease left by a subagent that died
is given back with `-Verb Release -Id <key> -Holder <its label>`.

## What this does not do

- It does not stop a raw `adb`, SSH, or browser command. It coordinates sessions that claim.
- It has no queue. A sibling's scenario has no bound, so a wait would not end.
- The portfolio queue (`pq`) reads it: a robot ticket with `**Verify:** emulator` is not started while a live emulator lease
  (`avd:<name>` or `emulator-<port>`) is held, and `pq status` lists all live leases (including `node:` and `browser:` keys,
  which do not count against the `emulator` cap). Agents hold one emulator (or phone + watch) within that cap. The
  other direction depends on that claim: you see a robot's emulator as a lease only once its pass has claimed `avd:<name>`.
- It does not decide which device or host a product may use. The product's own device roster is that authority (the shared
  `TEST-LAB-ANDROID` / `TEST-LAB-WINDOWS` / `TEST-LAB-WEB` profiles and local `nodes.json` name the fleet), and a lease grants
  no right to install, clear or reconfigure a target.
- A project that keeps its own repository-local lease script keeps using it for its own sessions - and claims here as well,
  until that script forwards to this tool; otherwise its lease is invisible to every other project.
