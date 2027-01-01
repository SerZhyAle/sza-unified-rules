# Vision scenarios - the story catalogue

The stories behind [VISION.md](../VISION.md), each worded as a person's wish. Levels as known on 2027-01-01.

- **Level.** `gap`, `listed`, `walked` or `published`, as [VISION.md](../VISION.md) section 4 defines them: the level of the
  weakest part, for exactly the devices and the network named in the last column. That column holds the proof and, below
  `published`, what is still missing.
- **The list is open.** A project adds a story, or reports a new level of a story that is already here, in the section
  `## Vision scenarios` of its own record in `rules/contrib/`. A consolidation round moves the entry here and gives a new
  story the next free number of its group. An id is never reused; when two stories are merged, the older id stays.
- **A wish never names a button.** A spoken command must be able to replace the tap later and change nothing else.
- **Pointers.** `fms-a: <id>` is a function in that project's inventory, `fms-a:FMSAND-<n>` is a ticket. The keys are those of
  the project registry: `fms-a` FMS Android, `fms-lite` FMS Windows, `filedo` FileDO, `streams-win` StreamsPlayer Windows,
  `win-suite` the Windows suite. The walks of December 2026, with
  everything they found, are in fms-lite:FMSWIN-1450.
- **Who tells it.** The FMS portal leads with SEE, REC and VOICE, the FileDO portal with TIDY and CMD. JOIN is told by both in
  the same words. TOGETHER is told by the Windows suite alone (VISION.md rule S4).

No story is `published`: the public versions of FMS Android (2.61.2161.649) and FMS Windows (26.1217.23.0) are older than
linking by one action.

## SEE - I look at what is mine where I am now

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| SEE-1 | I put on the glasses and watch a film that lies on my home computer. | glasses, home computer | `listed` | fms-a: `network-cloud.personal-access-mode`, `network-cloud.from-my-devices-computer-cards-and-tap-to`, in a flat window of the glasses. Films from a home computer opened on a phone and a tablet at home on 2026-12-30 (FMS Android 2.61.2301.125); in a headset never. Missing: the VR cinema opened only what lies on the headset (fms-a:FMSAND-6215); nothing keeps the home computer awake (SEE-8) |
| SEE-2 | In the glasses I watch a clip just shot on the phone and, if it is not worth keeping, delete it from the phone. | glasses, phone | `listed` | fms-a: `network-cloud.device-exchange-my-devices`, `file-operations.permanent-delete` (for good, see TIDY-5). The phone gives out its files by itself once the app was opened on it; after a restart or a swipe out of the recent apps it is silent until the app is opened again. The question before deleting names the phone with fms-a:FMSAND-6216 |
| SEE-3 | On the road I listen to music from my home library. | phone, home computer, away | `listed` | fms-a: `network-cloud.from-my-devices-computer-cards-and-tap-to`; in a browser songs of a linked device open too. In the home network 2,466 tracks opened in under 9 seconds on 2026-12-30; away from home never tried. Missing: nothing keeps the home computer awake (SEE-8) |
| SEE-4 | I run without the phone and hear an audiobook from my computer on the watch. | watch, home computer | `listed` | fms-a: `wear-os.exchange-server-folders-on-the-watch-over-its` |
| SEE-5 | I show photos from my phone on the big TV screen. | phone, TV | `listed` | fms-a: `network-cloud.device-exchange-my-devices`, `video-player.d-pad-and-tv-remote-focus-navigation` |
| SEE-6 | A panorama or a 3D photo from my library is all around me in the glasses. | glasses, home computer | `listed` | fms-a: `vr-openxr.360-degree-equirectangular-image-viewer`, `vr-openxr.cylinder-projected-panorama-viewer`, `vr-openxr.stereoscopic-sbs-ou-rendering`. Photos are fetched first and then shown; films of this kind wait for fms-a:FMSAND-6215 |
| SEE-7 | I began a film on the tablet and finish it in the glasses, from the same minute; a book begun at the computer goes on at the same page on the phone. | any two devices | `gap` | The contract is there (`PLACE-SYNC` 0.1) and its parts are being built: fms-a:FMSAND-6175, fms-lite:FMSWIN-1650 and fms-lite:FMSWIN-1659 are in code, fms-lite:FMSWIN-1651 is open; no two devices have passed a place to each other yet |
| SEE-8 | I watch a film from my home computer to the end, and the computer does not fall asleep in the middle. | any device, home computer | `gap` | Nothing keeps the computer awake while another device reads from it |
| SEE-9 | An old phone left at home is my camera: I look through it from wherever I am. | an old phone, any device | `listed` | fms-a: `streams.device-exchange-broadcasts-and-cast`. Not checked: how long the old phone goes on by itself |
| SEE-10 | My watch lies in the child's room and I hear on the phone what happens there. | watch, phone | `listed` | fms-a: `wear-os.watch-broadcasts-and-receives-through-exchange`, `wear-os.watch-listen-and-record` |
| SEE-11 | The home computer turned a foreign book or comic into my language overnight; in the morning, on the way, I read it on my phone. | home computer, phone | `gap` | Translating and reading the text in pictures are there (epub2html: `convert`). The result was a folder of web pages that no phone opens as a book: epub2html:D2HTML-0497, in code. FMS Android lists `.html` among source code |
| SEE-12 | A book lies on my other computer; I open it here in my language. | two computers | `listed` | epub2html: `convert` takes a network path and writes the result beside the book; the texts for a sleeping computer and for deleting there: epub2html:D2HTML-0496. Not checked: opening the book from a linked computer through the FMS Windows viewer |
| SEE-13 | I select a foreign text on the light laptop and read it in my language; the strong home computer translated it, and nothing went to a stranger's service. | laptop, home computer | `gap` | CyrFlip accepts a model on another computer when its address is typed in. Missing: a linked computer is not offered by its name, and nothing carries the text to it away from home |
| SEE-14 | I put on new glasses and watch the film from my home computer in their own browser, before I install anything. | glasses, home computer | `gap` | The page of FastMediaSorter for Web has a cinema for a headset, and reading a large file in parts is in code (fms-web:FMSWEB-0402). Missing: the cinema opens no file of a linked device |

## REC - Just recorded, already everywhere

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| REC-1 | I speak a note into the watch and hear it at the computer. | watch, phone, computer | `listed` | fms-a: `wear-os.voice-recorder-with-transfer` |
| REC-2 | I take a photo with the phone and open it on the computer, without a cable. | phone, computer | `listed` | fms-a: `network-cloud.device-exchange-my-devices`. The folder of a linked phone opens in the FMS Windows viewer, in FileDO Commander and in the browser page. No walk has opened a phone's files from a computer yet |
| REC-3 | I copy text on the computer and paste it on the phone. | computer, phone | `listed` | fms-a: `network-cloud.clipboard-on-the-exchange-server`; fms-lite and cyrflip: `clipboard send`, and in CyrFlip on a key the person assigns; the clipboard section of the browser page |
| REC-4 | The screenshot of my computer is already on my phone. | computer, phone | `listed` | fms-lite: `file send` to one named device; fms-a: `network-cloud.exchange-file-inbox-receiver`. Sending a finished shot by itself, which the word "already" asks for, is in code: cyrflip:CYRFLP-0714 |
| REC-5 | I wrote a note at the computer; in the shop it is on my phone, and what I add there is on the computer when I am back. | computer, phone | `listed` | cyrflip: quick notes with sync turned on by the person; fms-a: `programs-tools.notes-exchange-sync`. Not checked: a note changed on both sides while one of them was off |
| REC-6 | I copied an address at the computer and read it on my wrist. | computer, watch | `listed` | fms-a: `wear-os.clipboard-on-the-exchange-server-from-the-watch` |

## TIDY - I put things in order from afar

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| TIDY-1 | At the computer I delete from my phone what I do not need. | computer, phone | `listed` | fms-a: `network-cloud.device-exchange-my-devices`, `network-cloud.embedded-sftp-server`; the FMS Windows viewer, FileDO Commander and the browser page delete there. The question names the device and its recycle bin by `DEVICE-EXCHANGE` section 87; not yet in FMS Windows. REC-2 is walked first: seeing the phone's files comes before deleting them |
| TIDY-2 | From a third device I ask: move what I shot from the phone to the disk at home. | any device, phone, home computer | `gap` | `DEVICE-EXCHANGE` section 77. Between two computers it is `listed` (fms-lite: `share peer-copy-start`; filedo:FILEDO-1929) and was walked in the home network on 2026-12-30, asked from a third: 303 files, 324.6 MB, 2 min 51 s, contents and dates equal. Missing: a phone neither asks for such a copy nor carries one out |
| TIDY-3 | Old videos leave my phone for the storage by themselves, on a schedule. | phone, home computer or cloud | `listed` | fms-a: `file-operations.scheduled-operations-over-exchange-and-drive`; set from another device with fms-lite: `schedule remote-save` and on the browser page |
| TIDY-4 | On the sofa with a tablet I sort photos that lie on the computer. | tablet, home computer | `listed` | fms-a: `network-cloud.from-my-devices-computer-cards-and-tap-to`. On 2026-12-30 a folder of 1,292 photos opened in 10 seconds; sorting there never tried |
| TIDY-5 | I deleted the wrong file on the other device and bring it back from where I am. | any two devices | `gap` | `DEVICE-EXCHANGE` section 73 knows the recycle bin of a shared folder, so the file is there; nothing brings it back from afar. The owner decided on 2027-01-01 (CANONR-1586): no Undo from afar; `DEVICE-EXCHANGE` 1.76 section 92 item LC makes the question and the notice say that the file can be brought back only on that device |
| TIDY-6 | At the big screen I sort what I shot on the phone, one key for each folder. | phone, computer | `listed` | fms-lite: the ten recipients of the viewer work in a folder of a linked device, and a recipient may itself lie on another device |
| TIDY-7 | In the evening I tell the home computer what to tidy at night, and in the morning I read on the phone what was done. | phone, home computer | `listed` | fms-lite: `schedule remote-save`, `schedule remote-history`. A night has not been tried |
| TIDY-8 | What fills the disk of my home computer? I see it from where I am and free the space. | any device, home computer | `gap` | FileDO Commander shows the free space of a linked drive and deletes there; the engine counts folder sizes on another computer (`filedo sizes --host`). Missing: the folder tree with sizes leaves linked devices out |
| TIDY-9 | Is the old copy on the other computer really the same? I ask before I delete it here. | two computers | `gap` | The engine compares folders of two computers (`filedo compare --from-host --to-host`). Missing: a window that asks it for linked devices |

## CMD - I command my devices

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| CMD-1 | I have left home, the computer is still on, and I put it to sleep or shut it down from the phone. | phone, computer, away | `listed` | fms-a: `network-cloud.control-your-other-devices`, `network-cloud.confirm-and-wait-for-remote-device-power-commands`. FMS Windows and CyrFlip send these commands and carry them out; FileDO Commander and the browser page only send, so a computer with FileDO alone does not obey. Told together with CMD-3: the question says whether the computer can be woken again (canon:CANONR-1530, in code in the Windows programs) |
| CMD-2 | The same from the glasses. | glasses, computer | `listed` | The functions of CMD-1 in the builds for glasses; in a headset never tried |
| CMD-3 | I want a film and the computer sleeps: I wake it and watch. | phone, watch, glasses or TV box; computer | `gap` | `REMOTE-CONTROL` rules 39 and 40. Only something awake in the same home network can wake a computer: at home the asking device itself, away from home a linked device that stayed there, such as a TV box. It works from sleep and hibernation, not after a normal shutdown. In code: filedo:FILEDO-2267, fms-a:FMSAND-6178, fms-lite: `device wake`; the button in FMS Windows is open, fms-lite:FMSWIN-1630 |
| CMD-4 | I restart a computer that got stuck, with a button on the phone. | phone, computer | `listed` | The functions of CMD-1 |
| CMD-5 | I cannot find my phone, so I ring it from the computer. | computer, phone | `listed` | fms-a: `network-cloud.accept-commands-from-your-other-devices`; the senders are those of CMD-1 |
| CMD-6 | I make the music on the computer quieter without getting up. | phone, computer | `listed` | fms-a: `network-cloud.control-your-other-devices` |
| CMD-7 | I lock the computer when I have already left the room. | phone, computer | `listed` | fms-a: `network-cloud.control-your-other-devices` |
| CMD-8 | From the phone I look at what is on the computer's screen. | phone, computer | `listed` | fms-a: `network-cloud.control-your-other-devices`. A broadcast started at the computer itself was watched on the phone on 2026-12-30; asked for from the phone never |
| CMD-9 | Something is still playing in the other room: I see it and stop it from here. | any two devices | `listed` | fms-a: `network-cloud.playback-open-screenshot-from-other-devices`; fms-lite: `broadcast stop` |
| CMD-10 | Before going to bed I see in one look which of my devices is on, charged, full. | any device, all the others | `gap` | A device answers with its charge and state when it is asked, FMS Windows without the free space of its disks; no screen asks all of them |
| CMD-11 | I send these commands from the watch. | watch, computer or phone | `gap` | fms-a:FMSAND-6178 brings waking to the watch; nothing brings the other commands |

## VOICE - I say it

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| VOICE-1 | "Switch off the home computer." | phone, watch or glasses; computer | `gap` | No way leads from a spoken sentence to a command for a linked device; FMS Android has no entry for an assistant except "create a note" |
| VOICE-2 | "Show yesterday's photos" - in the glasses, with my hands busy. | glasses, phone or computer | `gap` | The same |
| VOICE-3 | "Record a note" on the watch, and it is on all my devices. | watch, phone | `gap` | The recorder is there (REC-1); starting it through the watch's assistant was not found |

## JOIN - I link my devices

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| JOIN-0 | I have one computer and nothing else yet. | the first computer | `gap` | The first computer becomes the server itself, by one button on the link screen of FMS Windows, which makes the account, starts the server and signs the computer in. Missing: the server is in no published package, and the Windows suite does not install it either; the link screen has no way for a person with one computer; the first link needs an address chosen by hand. Every walk began with a server that already worked, so the first step of every stranger has never been seen. The largest hole in this list: fms-lite:FMSWIN-1653 |
| JOIN-1 | I link a new computer in two actions. | new computer, a linked device | `walked` | 2026-12-30, home network, a clean test computer, FMS Windows 26.12.30.1123 and the build of that evening; the server existed. Went wrong on the way: a damaged link, a used link |
| JOIN-2 | I link a new phone by opening a link file. | new phone, a linked device | `walked` | 2026-12-29 and 2026-12-30, home network, Galaxy S21+ with FMS Android 2.61.2290.056 and Galaxy Tab A with StreamsPlayer Android 2.61.2301.119 (2 taps, 10 seconds). Went wrong on the way: a link used up by a failed try |
| JOIN-3 | My watch joins through my phone, and I do nothing on the watch. | watch, phone | `listed` | fms-a: `wear-os.personal-access-watch-auto-join` |
| JOIN-4 | I link the glasses without scanning a picture through their cameras. | glasses or TV, a linked device | `gap` | New glasses are not offered the six digits, which appear only after a sign-in on the server; what remains is a link file that lives ten minutes and that somebody has to bring into the glasses. A TV has the same dead end. Missing: a contract step with a short code, read by eye on one device and typed or confirmed on the other |
| JOIN-5 | I lost a device and remove it with one button. | any device, a device that does not answer | `listed` | A whole computer that was on was removed in the walk of 2026-12-30; a device that does not answer never. What the removal ends is `DEVICE-EXCHANGE` section 87: fms-a:FMSAND-6216, fms-lite:FMSWIN-1652. One button for a whole computer in FileDO Commander is in code, filedo:FILEDO-2236 |
| JOIN-6 | I have a new phone instead of the old one: the new one joins, the old one leaves, nothing is asked twice. | two phones | `listed` | JOIN-2 and JOIN-5 one after the other; never walked as one story |
| JOIN-7 | My laptop lay in a drawer for a month; I switch it on and it simply is one of my devices. | laptop, any device | `listed` | `DEVICE-EXCHANGE` section 67; the month was never tried |
| JOIN-8 | I link a new phone by pointing its camera at a picture. | new phone, a linked device | `listed` | fms-a: `network-cloud.personal-access-mode`; a real camera has not read the picture in any walk |
| JOIN-9 | On a computer where I may install nothing I open the browser, reach my files, close the page, and the link is gone. | a borrowed or office computer, any device | `listed` | fms-web: the temporary link; coming in by a link without a login is in code, fms-web:FMSWEB-0403. Not checked: what stays in that browser afterwards |
| JOIN-10 | My Mac, my Linux laptop or a borrowed Chromebook is one of my devices too, although none of my programs exists for it. | any computer with a browser, home computer | `listed` | fms-web: the same page; its tests run in Chrome and Edge on Windows only |
| JOIN-11 | I sit down at my second computer and it already works the way I am used to: the same keys, layouts and colours. | two computers | `listed` | cyrflip: the standard settings on the exchange server, saved on one computer and read on the other by a button. Weak place: unlike the clipboard and the notes, the server's owner can read these settings; the sealed form of `DEVICE-EXCHANGE` section 52 is not used yet |

## TOGETHER - Programs on one computer

| Id | The wish | Devices | Level | Proof, and what is missing |
| --- | --- | --- | --- | --- |
| TOGETHER-1 | My favourite radio station is a button in my file manager. | one computer | `walked` | 2026-12-31, one test computer that was not a clean Windows image, FileDO 2612300520 and StreamsPlayer 26.1217.1751 (win-suite:WINSUT-0275): a station's desktop shortcut was dragged onto the button bar of Commander, one click plays. With StreamsPlayer removed, Commander names the missing program. Choosing a station from a list is in code: streams-win:STRWIN-0811, filedo:FILEDO-2271 |
| TOGETHER-2 | I install one more program, and those I already have can do more. | one computer | `gap` | The links exist (Commander finds the other programs by itself, `ProgramFinder.vb`), and with one program left nothing nags. The suite names the links before and after the installation with win-suite:WINSUT-0271, win-suite:WINSUT-0272 and win-suite:WINSUT-0273, which are in code and in no published version |
| TOGETHER-3 | I set up a new computer with one download, link it once, and every program on it knows my phone. | a computer, a phone | `listed` | The installation was walked on 2026-12-31 (win-suite:WINSUT-0275): 3 clicks, 1 question, about 4.5 minutes, 5 of 5 programs. The other programs join after one link (`ExchangeLocalHandover.vb`); no phone took part |
| TOGETHER-4 | My own music folder is a channel in my player, beside the radio stations. | one computer | `walked` | 2026-12-31, as TOGETHER-1, with FastMediaSorter LITE 26.12.20.1850: a folder broadcast from FMS Windows, saved as `.spres`, found and opened in StreamsPlayer. A firewall question about an unknown publisher came on the way |
| TOGETHER-5 | I point at a book in my file manager and read it in my language. | one computer | `walked` | 2026-12-31, as TOGETHER-1, with doc-html-translate 26.1229.1507: converted from Commander. Windows asked once which program opens `.html` |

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
