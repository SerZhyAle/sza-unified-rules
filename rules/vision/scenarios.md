# Vision scenarios - the story catalogue

The stories behind [VISION.md](../VISION.md), each worded as a person's wish. Levels as known on 2026-12-31.

- **Level.** `gap`, `listed`, `walked` or `published`, as [VISION.md](../VISION.md) section 4 defines them: the level of the
  weakest part, for exactly the devices and the network named in the last column. That column holds the proof and, below
  `published`, what is still missing.
- **The list is open.** A project adds a story, or reports a new level of a story that is already here, in the section
  `## Vision scenarios` of its own record in `rules/contrib/`. A consolidation round moves the entry here and gives a new
  story the next free number of its group. An id is never reused; when two stories are merged, the older id stays.
- **A wish never names a button.** A spoken command must be able to replace the tap later and change nothing else.
- **Pointers.** `fms-a: <id>` is a function in that project's inventory, `fms-a:FMSAND-<n>` is a ticket. The keys are those of
  the project registry: `fms-a` FMS Android, `fms-lite` FMS Windows, `filedo` FileDO. The walks of December 2026, with
  everything they found, are in fms-lite:FMSWIN-1450.
- **Who tells it.** The FMS portal leads with SEE, REC and VOICE, the FileDO portal with TIDY and CMD. JOIN is told by both in
  the same words.

No story is `published`: the public versions of FMS Android (2.61.2161.649) and FMS Windows (26.1217.23.0) are older than
linking by one action.

## SEE - I look at what is mine where I am now

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| SEE-1 | I put on the glasses and watch a film that lies on my home computer. | glasses, home computer | `listed` | fms-a: `network-cloud.personal-access-mode`, `network-cloud.from-my-devices-computer-cards-and-tap-to`. Films from a home computer opened on a phone and a tablet at home on 2026-12-30 (FMS Android 2.61.2301.125); in a headset never |
| SEE-2 | In the glasses I watch a clip just shot on the phone and, if it is not worth keeping, delete it from the phone. | glasses, phone | `listed` | fms-a: `network-cloud.device-exchange-my-devices`, `file-operations.permanent-delete` (for good, see TIDY-5). Unknown: what must be open on the phone for the glasses to see it |
| SEE-3 | On the road I listen to music from my home library. | phone, home computer, away | `listed` | fms-a: `network-cloud.from-my-devices-computer-cards-and-tap-to`. In the home network 2,466 tracks opened in under 9 seconds on 2026-12-30; away from home never tried |
| SEE-4 | I run without the phone and hear an audiobook from my computer on the watch. | watch, home computer | `listed` | fms-a: `wear-os.exchange-server-folders-on-the-watch-over-its` |
| SEE-5 | I show photos from my phone on the big TV screen. | phone, TV | `listed` | fms-a: `network-cloud.device-exchange-my-devices`, `video-player.d-pad-and-tv-remote-focus-navigation` |
| SEE-6 | A panorama or a 3D photo from my library is all around me in the glasses. | glasses, home computer | `listed` | fms-a: `vr-openxr.360-degree-equirectangular-image-viewer`, `vr-openxr.cylinder-projected-panorama-viewer`, `vr-openxr.stereoscopic-sbs-ou-rendering` |
| SEE-7 | I began a film on the tablet and finish it in the glasses, from the same minute. | tablet, glasses | `gap` | Nothing carries the position in a film from one device to another |

## REC - Just recorded, already everywhere

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| REC-1 | I speak a note into the watch and hear it at the computer. | watch, phone, computer | `listed` | fms-a: `wear-os.voice-recorder-with-transfer` |
| REC-2 | I take a photo with the phone and open it on the computer, without a cable. | phone, computer | `listed` | fms-a: `network-cloud.device-exchange-my-devices`. No walk has opened a phone's files from a computer yet |
| REC-3 | I copy text on the computer and paste it on the phone. | computer, phone | `listed` | fms-a: `network-cloud.clipboard-on-the-exchange-server` |
| REC-4 | The screenshot of my computer is already on my phone. | computer, phone | `listed` | fms-lite: the `file-inbox` command; fms-a: `network-cloud.exchange-file-inbox-receiver` |

## TIDY - I put things in order from afar

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| TIDY-1 | At the computer I delete from my phone what I do not need. | computer, phone | `listed` | fms-a: `network-cloud.device-exchange-my-devices`, `network-cloud.embedded-sftp-server`. REC-2 is walked first: seeing the phone's files comes before deleting them |
| TIDY-2 | From a third device I ask: move what I shot from the phone to the disk at home. | any device, phone, home computer | `listed` | `DEVICE-EXCHANGE` section 77. Between two computers, asked from a third, it was walked in the home network on 2026-12-30: 303 files, 324.6 MB, 2 min 51 s, contents and dates equal; from a phone never |
| TIDY-3 | Old videos leave my phone for the storage by themselves, on a schedule. | phone, home computer or cloud | `listed` | fms-a: `file-operations.scheduled-operations-over-exchange-and-drive` |
| TIDY-4 | On the sofa with a tablet I sort photos that lie on the computer. | tablet, home computer | `listed` | fms-a: `network-cloud.from-my-devices-computer-cards-and-tap-to`. On 2026-12-30 a folder of 1,292 photos opened in 10 seconds; sorting there never tried |
| TIDY-5 | I deleted the wrong file on the other device and bring it back from where I am. | any two devices | `gap` | `DEVICE-EXCHANGE` section 73 knows the recycle bin of a shared folder; no product lists an undo that reaches the other device |

## CMD - I command my devices

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| CMD-1 | I have left home, the computer is still on, and I put it to sleep or shut it down from the phone. | phone, computer, away | `listed` | fms-a: `network-cloud.control-your-other-devices`, `network-cloud.confirm-and-wait-for-remote-device-power-commands`. Told together with CMD-3: the question says whether the computer can be woken again |
| CMD-2 | The same from the glasses. | glasses, computer | `listed` | The functions of CMD-1 in the builds for glasses; in a headset never tried |
| CMD-3 | I want a film and the computer sleeps: I wake it and watch. | phone, watch or glasses; computer | `gap` | FileDO wakes a computer from another computer only, `REMOTE-CONTROL` has no command to wake, and away from home no device is awake to pass it on. Open question: filedo:FILEDO-2129 |
| CMD-4 | I restart a computer that got stuck, with a button on the phone. | phone, computer | `listed` | The functions of CMD-1 |
| CMD-5 | I cannot find my phone, so I ring it from the computer. | computer, phone | `listed` | fms-a: `network-cloud.accept-commands-from-your-other-devices` |
| CMD-6 | I make the music on the computer quieter without getting up. | phone, computer | `listed` | fms-a: `network-cloud.control-your-other-devices` |
| CMD-7 | I lock the computer when I have already left the room. | phone, computer | `listed` | fms-a: `network-cloud.control-your-other-devices` |
| CMD-8 | From the phone I look at what is on the computer's screen. | phone, computer | `listed` | fms-a: `network-cloud.control-your-other-devices`. A broadcast started at the computer itself was watched on the phone on 2026-12-30; asked for from the phone never |
| CMD-9 | Something is still playing in the other room: I see it and stop it from here. | any two devices | `listed` | fms-a: `network-cloud.playback-open-screenshot-from-other-devices` |
| CMD-10 | Before going to bed I see in one look which of my devices is on, charged, full. | any device, all the others | `gap` | Battery and free space are known in different programs; no screen shows them together |
| CMD-11 | I send these commands from the watch. | watch, computer or phone | `gap` | No command to another device is listed for the watch |

## VOICE - I say it

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| VOICE-1 | "Switch off the home computer." | phone, watch or glasses; computer | `gap` | No way leads from a spoken sentence to a command for a linked device |
| VOICE-2 | "Show yesterday's photos" - in the glasses, with my hands busy. | glasses, phone or computer | `gap` | The same |
| VOICE-3 | "Record a note" on the watch, and it is on all my devices. | watch, phone | `gap` | The recorder is there (REC-1); starting it through the watch's assistant was not found |

## JOIN - I link my devices

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| JOIN-0 | I have one computer and nothing else yet. | the first computer | `listed` | fms-lite: the server inside FMS Windows. Every walk began with a server that already worked, so the first step of every stranger has never been seen: the first install and the first server, with no address and no router settings. The largest hole in this list. Open question: fms-lite:FMSWIN-1610 |
| JOIN-1 | I link a new computer in two actions. | new computer, a linked device | `walked` | 2026-12-30, home network, a clean test computer, FMS Windows 26.12.30.1123 and the build of that evening; the server existed. Went wrong on the way: a damaged link, a used link |
| JOIN-2 | I link a new phone by opening a link file. | new phone, a linked device | `walked` | 2026-12-29 and 2026-12-30, home network, Galaxy S21+ with FMS Android 2.61.2290.056 and Galaxy Tab A with StreamsPlayer Android 2.61.2301.119 (2 taps, 10 seconds). Went wrong on the way: a link used up by a failed try |
| JOIN-3 | My watch joins through my phone, and I do nothing on the watch. | watch, phone | `listed` | fms-a: `wear-os.personal-access-watch-auto-join` |
| JOIN-4 | I link the glasses without scanning a picture through their cameras. | glasses, a linked device | `listed` | fms-a: `network-cloud.personal-access-mode` (a link file or six digits); in a headset never tried. Open question: fms-a:FMSAND-6172 |
| JOIN-5 | I lost a device and remove it with one button. | any device, a device that does not answer | `listed` | A whole computer that was on was removed in the walk of 2026-12-30; a device that does not answer never |
| JOIN-6 | I have a new phone instead of the old one: the new one joins, the old one leaves, nothing is asked twice. | two phones | `listed` | JOIN-2 and JOIN-5 one after the other; never walked as one story |
| JOIN-7 | My laptop lay in a drawer for a month; I switch it on and it simply is one of my devices. | laptop, any device | `listed` | `DEVICE-EXCHANGE` section 67; the month was never tried |
| JOIN-8 | I link a new phone by pointing its camera at a picture. | new phone, a linked device | `listed` | fms-a: `network-cloud.personal-access-mode`; a real camera has not read the picture in any walk |

## FAIL - When something is wrong

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| FAIL-1 | The other device sleeps, the internet is gone or the program is closed: I read what happened and what to do. | those of every other story | `listed` | fms-a: `network-cloud.external-control-reachability-honesty`, `network-cloud.my-devices-files-not-open-state`. Walked with each story, one failure at a time |
| FAIL-2 | My phone was stolen: I remove it from any device and am told plainly what it can no longer open, and what it had already copied. | any device, the stolen phone | `gap` | The removal is there; no text speaks of what was already copied |
| FAIL-3 | I removed the wrong device and put it back in one step. | any device | `gap` | Today it has to be linked again |
| FAIL-4 | No internet at home, or the server is off: two devices in one room go on with what they can, and the screen says what they cannot. | two devices in one room | `listed` | fms-a: `network-cloud.companion-lan-auto-discovery`, `network-cloud.exchange-connection-failure-check-steps` |
| FAIL-5 | One program is new, the other a year old: the old one still opens my files, the new one says calmly what it needs. | any two devices | `listed` | `DEVICE-EXCHANGE` section 10; never walked with a year between the versions |

## The first walk

When the owner orders a walk, it begins with JOIN-0, goes on to SEE-1 in the headset, and ends with CMD-1 together with CMD-3.
The last two are the owner's own examples; the first is the step nobody has seen.
