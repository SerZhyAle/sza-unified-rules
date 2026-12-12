# Forum thread updates - at most one a month, only after a release

Reference for the [promote](../SKILL.md) skill. A topic that carries our files goes stale with the next release, and
a reader who finds it still downloads the old build. This page says which topics are kept current, when, in which form
on each forum, and how the update is recorded. The rhythm is [PROMOTION.md](../../../rules/PROMOTION.md) §1 rule 7
(owner, 2026-12-12); the executor tags are rule 9 there.

## 1. Which topics

- **Kept current:** a forum topic started under the owner's account whose first post attaches our release files, or
  names one version with its size and links.
- **Not kept current:** an announcement in a feed (Reddit, DEV.to, Hsoub I/O). It is dated news, carries no files, and a
  repeated product post breaks those venues' own rules. A wrong fact in one is corrected by an edit, nothing more.

## 2. When

A thread is **due** when both hold: the public GitHub release of its package differs from the version the thread names,
and a calendar month has passed since the thread's last version post.

- One update covers every release since that post. Two releases in a month are one update.
- Nothing was released: nothing is posted. Never bump a topic without a new version.
- The releases changed nothing a user would notice: where the forum lets the author edit the first post, change the
  version, date, size and links there and write no reply; elsewhere wait for a release worth a post.
- Sooner than a month only on the owner's word, for a fix that protects data or security.

`pq brief` lists the due threads and is silent when there are none. `pq releases` shows, under each `forum-` channel,
the day a thread that fell behind becomes due.

## 3. Form, by forum

Read the forum's live rules again before each post; a row below is where to look, not a permission.

| Forum | Form | Rests on |
| --- | --- | --- |
| **4PDA, own Android apps** | one «Релизер» reply with the release files; do not edit the first post, the curator updates it | [4pda-threads.md](4pda-threads.md) section 3.2; section rule 1.3: a topic silent for three months may be archived (read 2026-12-04) |
| **4PDA, Windows programs** | edit the first post (version, date, size, links, capabilities that changed), then one short reply with what is new | no rule on updates; 2.5: a topic with ten posts or fewer may be deleted 90 days after its last post, so the reply is needed; 3.2 images under a spoiler; 3.3 long lists under `[code]` (read 2026-12-12; the form has not been tried live) |
| **Ru-Board, «Программы» (`forum=5`)** | edit the version, size and links in the first post; add a reply (name and version, download link, changes) when the changes are worth reading | section 4 of the forum rules: minor or frequent versions need the header edit only; 5.5: a listing above 15 lines goes under `[more]` (read 2026-12-12) |
| **Any other forum** | what its rules say; when they say nothing, edit the first post if the author can, then one reply | read the section rules first and add a row here through a canon ticket |

## 4. The monthly pass

| # | Step | Tag |
| --- | --- | --- |
| 1 | Take the due list from `pq brief`. On each forum open the list of the owner's own topics as well: a live product topic the ledger does not hold is declared first (section 5) | **A** |
| 2 | Per thread, collect what changed from the version it names to the public one, over every release between them. Write the text in the thread's language and check each claim at the released tag (PROMOTION §1 rule 4) | **A** |
| 3 | Show the owner the list and the texts, and take one go that names the products | **A·GO** |
| 4 | In the owner's signed-in browser read the topic's last page and first post again. A version somebody already posted is recorded, not posted a second time. Post in the form of section 3, preview first, submit once. Two products on one forum go on two days | **A·GO** |
| 5 | Open the topic, check the version, the links and the files, then record it (section 5) | **A** |

A sign-in form, a CAPTCHA, a moderator's warning or a domain the browser tool refuses stops the step, and it goes to
the owner. A headless queue pass prepares steps 1 and 2 and never posts. Answering readers is not part of this pass.

## 5. Recording

The thread is a channel of the product's release ledger, beside its stores. Declare it once in `channels.json`, with a
key that starts with `forum-`, because that is how the due check finds it:

```json
{ "key": "forum-4pda", "channel": "manual", "package": "app", "title": "4PDA topic" }
```

The kind is `manual`: 4PDA refuses an anonymous reader and Ru-Board answers it with a browser check, so a probe would
see neither. After every post or first-post edit that changed the version:

```powershell
release-ledger confirm -Key forum-4pda -Version <the version the thread now names> -State live -Url <link to the topic or post>
```

The month is counted from the newest of these events, so record a real post or edit and nothing else.
