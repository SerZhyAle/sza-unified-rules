# Vision - everything you own, with you

What all our products are for, written as rules a pass can check. The owner's phrase, word for word: "Всё своё - с собой".

When texts disagree, the order is: [INVARIANTS.md](INVARIANTS.md), the shared contracts (propose the change there), this page,
the product's own rules.

## 1. In one breath

A person has several devices and one life. They link each device once, and the linked devices are their circle. After that they
pick up whichever one is at hand, see everything that is theirs, tidy it, and command the other devices. They never need to
know where a file lies, which program shares it, or what a server is.

## 2. Three promises and the ground under them

| Promise | In the person's words | Broken when |
| --- | --- | --- |
| See | "I open my file here, wherever it lies" | it must be copied first, or the person must know its path |
| Do | "I delete, move and sort there from here" | the action works only on the device that holds the file |
| Command | "I put it to sleep, make it quieter, find it" | the person has to walk to that device |
| The ground: it holds by itself | "I linked it once and forgot about it" | a device drops out, a program asks again, the person repairs the link |

## 3. Twelve rules of a story

A story is one wish, told to its end through every device and program it needs; the catalogue is
[vision/scenarios.md](vision/scenarios.md). The rules speak of linked devices. To a share or a cloud added by address only rule 7
applies, as far as that place allows. Examples in brackets really happened.

1. **One link per device, never per program.** Our other programs on that device that use the circle join by themselves
   (`DEVICE-EXCHANGE` section 67).
2. **A computer is one thing.** It is shown once, by its own name, with its programs inside. (Four entries made the person
   ask which one to press.)
3. **The path ends at the files.** Linking that ends on a settings page is unfinished; the next screen is the other device's
   photos, films and music.
4. **Absence never destroys.** A device that was off, updated or away for a month comes back by itself. Removing one device
   never touches another. (One removal cut off every program that was off.)
5. **Removed means removed.** The device leaves with all its programs and stops giving out its files at that moment. (A removed
   computer went on serving its drive while its screen said "off".)
6. **Every silence is explained.** The screen says what is known - asleep, switched off, removed, or silent since when - never
   guesses, and offers one step. "Empty" is said only of a folder that is empty.
7. **Far is as safe as near.** Deleting on another device names that device, keeps a recycle bin or an undo, or says
   first that there is none, and never offers system folders for sorting. The far end refuses what it cannot do safely.
8. **What I can switch off, I can switch on, or I am told.** The question before sleep or shutdown says whether the device can
   be woken from here.
9. **I leave nothing running behind me.** What was started from afar is seen and stopped from afar. (Sound from a test went
   on playing on the owner's tablet.)
10. **One question for one widening.** The link is the consent, and no table of rights follows it (`REMOTE-CONTROL` rule 32); a
    dangerous command still asks once. Whatever listens on the network stays off until the person links or turns it on
    (invariant 11).
11. **One word for one thing, in every program.** Shared buttons and sentences come from the word table of `DEVICE-EXCHANGE`
    (`PERSONAL-ACCESS-WORDS.md`). A text that names a button which is not on the screen is a defect.
12. **Only mine.** The circle is one person's own devices. A guest or a public link never enters it, and the server cannot open
    what passes through it. The price is said plainly: whoever holds an unlocked linked phone holds everything, so the screen
    lock and "Remove" belong to the story.

## 4. When we may say that it works

A story has the level of its weakest part, for exactly the devices and the network its proof names.

| Level | Means | Proof |
| --- | --- | --- |
| `gap` | a part is missing | the missing part, by name |
| `listed` | every part is in an inventory, the whole was never tried | pointers to the functions |
| `walked` | a novice's path was gone through on real screens to the end | date, builds, devices, home network or away |
| `published` | walked, and the versions a stranger downloads today can do it | the public version of every program in it |

- An inventory is a product's list of functions (`docs/ALL_FEATURES.jsonl`, a command list); without one, the code counts. A
  pass names the parts of other products as not checked.
- Portal pages are written from `walked` stories and go out with the release that makes them `published`.
- `walked` expires when a screen of the story or its link changes; only the changed part is walked again.

## 5. How a story is measured

- The person knows little about computers and has a mouse or a finger: no command line, no typed address, no password.
- Count actions, screens, questions, technical words (lexicon of `TEST-LAB-EXCHANGE`), dead ends, seconds until the first own
  file is seen.
- Marks to keep: a new computer joins in 2 actions, a phone in 2-3, a second program of the same device by itself.
- One thing goes wrong in every walk: the other device sleeps, the internet is gone, the program is closed, the file is deleted.
- Home and away are two walks; neither proves the other. An emulator is never reported as a device.
- Only the owner starts a walk. Any other pass reads code, screen texts and tickets and lists what should be walked.

## 6. How a product aligns

An alignment ticket answers this table, one row per finding, with evidence (`file:line`, screen text, inventory id):

| Answer | Meaning | Result |
| --- | --- | --- |
| Fits | the product already keeps a promise or a rule | the rule, or the story and its level |
| Contradicts | it breaks a promise or a rule | one ticket for each, with the screen |
| Missing | a story of the catalogue stops at this product | one ticket per story, not per screen |
| Adds | a story only this product can tell | an entry by section 7 |
| Not its business | the vision does not touch it | one sentence why, no ticket |

- **"Not its business" is a full answer.** A converter with an account screen added for the vision is worse than before. The test:
  would a person with two devices miss it here?
- Before "Contradicts" or "Missing", search the inventory and the tickets: most findings of the walks are filed or fixed.
- A story that crosses products gets its ticket where the person stands when it stops; the ticket names the others.
- Every product stays complete with one device, no server and no account.
- Store rules decide where a function lives, not whether it exists: See and Do belong in the store editions, power and running
  programs may live only in the GitHub one, and the page says which edition does what.
- Alignment itself changes no product. A new function waits for its own ticket and stays out of a release being stabilised.

## 7. How the vision grows

- A project adds a story only in the section `## Vision scenarios` of its own record in `rules/contrib/` (none yet: start one
  from `TEMPLATE.md` there): the wish, the devices, the level, the proof.
- A consolidation round moves good ones into the catalogue and gives them permanent ids.
- This page changes only on the owner's word. A new idea is added, dated and in the owner's words, with the rules that follow
  from it; a revised idea replaces the old rule and names it.

## 8. First hint for each product, not a decision

| Product | Its likely part |
| --- | --- |
| FMS Android (phone, watch, TV, glasses) | the main door for See; linking the glasses; the watch as a remote control |
| FMS Windows | the first computer and the server; the home library everyone sees |
| FMS Web | the door where nothing can be installed; no promise of a command it cannot give |
| FileDO, Commander, Explorer | the main door for Do and for the computers themselves; wake |
| StreamsPlayer, both | what plays on my other screen; the same station carried on elsewhere |
| CyrFlip | copied here, pasted there; the screenshot already on the phone |
| DeviceInfo | battery, space and heat of each of my devices, from any of them |
| Tourist | the walk's photos and tracks are at home before the person is |
| EPUB to HTML | a book opened on the computer, read further on the phone; otherwise nothing |
| Filler, IP Manager | probably nothing; perhaps free space elsewhere, a wake helper |
| KnC, OneClickRunner | nothing: a game and a legacy launcher |
| Android core | no story of its own: rules 1, 2, 4, 11 live in the shared code, once |
| Windows suite | the whole picture for a Windows user: which programs go together on one computer, in what order and why (section 11) |
| Hub site | the shared phrase and one way in to both portals |
| Universal agent kit | the method only, without our products |

## 9. People see their files differently

Owner, 2026-12-31: "Мы не пытаемся угадать конкретного пользователя." We gather the ways people find, keep and handle what is
theirs, give one view that serves them all, and let a person fit a program to a few of those ways. The catalogue is
[vision/habits.md](vision/habits.md). The rules bind every screen with files in a product that goes to a store.

- **H1. One file, one face.** A card, a row of a table and an item being copied or played show the same file with the same
  name, picture and state.
- **H2. More than one way in.** The first screen with files leads to them by place and by at least one of: recent, kind,
  source, search. A person who never learned what a path is still reaches their file.
- **H3. Shown as what it is.** A photo is its picture and its day, a song its title, a document its name. The extension, the
  size and the path wait one step away, unless the chosen way of seeing brings them forward.
- **H4. Every action has a visible control.** A drag, a long press or a key is a shortcut, never the only way.
- **H5. Every action says what it did and can be taken back,** or says first that it cannot (rule 7 for the far end).
- **H6. The program never rearranges what the person arranged.** A view sorts the picture, not the files: changing the way of
  seeing moves, renames and deletes nothing.
- **H7. Unfinished work waits.** An interrupted copy, move or sorting shows where it stopped and can be finished or undone,
  after a week too.
- **H8. A way of seeing is one choice, not a page of switches.** A named set turns several settings at once and is offered in
  plain words with a picture. Each setting stays changeable, and with no choice made the program is complete.
- **H9. Nothing is said by colour, size or sound alone,** and the system's text size, contrast and screen reader are kept.

Habits are answered in a round of their own, which only the owner opens; an alignment ticket of section 6 does not answer
them. In that round a habit is answered as a story is, and "Not its business" stays a full answer. A habit is `assumed` until
a walk, a letter or a review is named for it; then it is `observed`.

## 10. For whom we build: four production levels

Owner, 2026-12-31: "Для разных этапов это разные сборки, разные уровни публикации и документации." One product may be made at
several levels, each a build of its own. The level says who receives the build, not whether a store likes it: a function that
stores refuse but anyone may use is still P1, in the GitHub edition.

| Level | For whom | What may be inside | Where the build goes | Source | Documentation |
| --- | --- | --- | --- | --- | --- |
| P1 everyone | anyone: stores, GitHub, forums, free promotion, private use | as few conditionally paid parts as possible, every licence kept | every channel of the product | public | full |
| P2 one person | a named person who asked for it | as P1; our tests may use that person's data and ways of use | that person only | public, without a trace of the person | as P1, the person never named |
| P3 owner's devices, no root | the owner's phones, tablets, watches, headsets, and whoever takes the build | also parts and methods openly available on the internet, conditionally paid ones too | GitHub, the product's site, forums; never a store, nor a word about it there | public | its own page; nothing in a store |
| P4 owner's devices, full control | the owner's Windows computers | drivers, services, kernel-level code, unsigned too, fitted to one machine | those computers only | need not be published | none in public |

- **M1. The level comes first.** A ticket that needs more than P1 allows names its level. No level named means P1.
- **M2. One build, one level.** A P2-P4 build has its own visible name and never enters a store upload. What it adds lies
  apart: the P1 build does not contain it and is complete without it.
- **M3. Closer to people only by a new check.** A function moves to a lower number once it meets that level's demands on
  licences, personal data, stores and documentation.
- **M4. The person of P2 leaves no trace** in source, kept tests, tickets, documentation, logs or screenshots. Where an example
  is needed, the data is invented.
- **M5. P3 is not hidden.** Code found in the open on the internet may be used in a P3 build and passed on with it, its source
  and licence named beside it. Whoever takes the build or the code uses it at their own discretion. The
  `noLegal` builds are P3 and stay public (owner, 2026-12-31): no ticket withdraws them, their pages or their functions.
  Keys and bought licences are never published (invariant 3).
- **M6. P4 can be undone.** Every driver and service has an off switch and a removal, and is tried on a stage machine, where one
  can run it, before the owner's computer. An antivirus exclusion names one file; protection as a whole stays on. How to
  install, remove and recover is a local note outside the public repository.

The invariants hold at every level. A product answers this section when it makes a build above P1 or prepares a release; an
alignment ticket of section 6 does not answer it.

## 11. Programs together on one computer

Owner, 2026-12-31, of the Windows suite: "все остальные будут ссылаться на него как на общее предложение, как на максимальное
предложение", for "именно за счет взаимосвязи между проектами картина будет самая удобная и приятная для пользователя".

This revises the line of section 8 that gave the Windows suite no story of its own. The programs are free, so the gain of the
set is not a price: it is one download, one link for all devices, and programs that find each other. The stories are the group
TOGETHER of [vision/scenarios.md](vision/scenarios.md).

- **S1. Together by a reason.** A program is recommended with another only by a sentence saying what the person can do with
  both and could not do with one.
- **S2. Complete alone.** The set is a recommendation. Any program can be left out, and the rest keep all that is their own.
- **S3. They find each other.** An installed partner shows up where it is useful, without setting up. A missing one is never a
  grey button, a reminder or an advertisement; one quiet line at a fixed place may name it.
- **S4. One place for the whole.** The set, its order and its reasons are kept in the Windows suite alone. Every other Windows
  product points there with one line and does not repeat the list.
- **S5. A new product comes with its place.** Before its first release it says what it adds to the set and what the set adds
  to it. "Stands beside the set" is a full answer.
- **S6. Told when tried.** The levels of section 4 hold for these links too: a page tells only links that were walked.
