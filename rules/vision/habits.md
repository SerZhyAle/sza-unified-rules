# Vision habits - how people see what is theirs

The habits behind [VISION.md](../VISION.md) section 9, each worded as the person says it. Written on 2026-12-31.

- **A habit is not a person.** It is one way to find, keep or handle one's things. One person has several, and other ones on
  the phone than at the computer. Nobody is sorted into a type; a screen is asked which habits it serves and which it breaks.
- **Seen.** Every row below is `assumed`: taken from common knowledge of how people use computers and phones, not from our
  walks or from a user's letter. A row becomes `observed` when a walk, a letter or a store review is named in its last cell.
  An `assumed` row is a reason to look, never a proof that a function is needed.
- **Ours.** FIND-1, KEEP-1 and ACT-2 are the habits our programs grew from. They need no advocate; every other row does.
- **How it is used.** A specification of a new screen with files names the habits the screen serves and the ones it breaks,
  by the rules H1-H9 of VISION.md section 9. The screens that exist are judged in a round of their own, which only the owner
  opens; the alignment tickets of VISION.md section 6 do not answer habits. A habit a product cannot serve is "Not its
  business".
- **The list is open.** A project reports a habit it met in the section `## Vision scenarios` of its own record in
  `rules/contrib/`, with the evidence. A consolidation round moves it here and gives it the next free number of its group. An
  id is never reused.
- **A habit never names a control,** as a wish never names a button.

## FIND - how I get to my thing

| Id | The person says | Asks of the screen | Broken when |
| --- | --- | --- | --- |
| FIND-1 | "It lies in Work, 2024, Contracts." | The tree of places, exactly as the person built it; the path can be seen and copied | a program files things into places of its own |
| FIND-2 | "The one I had open yesterday." | What was opened, saved or received lately, newest first, from every program and every linked device | the recent list knows only this program and this device |
| FIND-3 | "I type two letters and it is there." | A search field on the first screen; typing anywhere narrows the list; the wrong keyboard layout, the case and `ё`/`е` do not hide a file | search sits behind a menu, or wants the exact name |
| FIND-4 | "The photo from the chat." "What I downloaded." | Things grouped by where they came from: camera, screenshots, downloads, each messenger, another device | the source is shown only as a folder with a technical name |
| FIND-5 | "What I sent Andrew before the holiday." | A time line with neighbours: what was made, received and sent around that day, and to whom when that is known | sending leaves no trace; only names and dates of change exist |
| FIND-6 | "The one with the red cover." | Large pictures, of documents and films too; the name comes second | a list of `IMG_4032` rows with the same icon |
| FIND-7 | "Bottom right, next to the blue one." | An item stays where the person put it, on each screen separately | sorting or a refresh resets what was arranged by hand |
| FIND-8 | "My music." "My documents." | All things of one kind together, wherever they lie | the person must know which folder on which drive |

## KEEP - how I hold on to my things

| Id | The person says | Asks of the screen | Broken when |
| --- | --- | --- | --- |
| KEEP-1 | "Everything has its folder and its name." | Tree and names untouched on every copy and every device; many files renamed in one go | a program renames, flattens or adds folders of its own |
| KEEP-2 | "It is all on the desktop, and I know where." | Thousands of items in one place stay fast; recent and search do the work; no reproach for the mess | a large folder is slow; the program nags to tidy or tidies by itself |
| KEEP-3 | "contract_final_2_REALLY" | Copies that are versions of one thing shown as one stack, the newest on top, with what differs | each copy is an unrelated row; "replace or skip?" shows no dates and no look inside |
| KEEP-4 | "The disk is full, but what if I need it." | Before deleting: where another copy lies, or that this is the only one; a recycle bin with its term said; "put aside" instead of "delete" | "Delete for good?" with no facts; advice by size alone |
| KEEP-5 | "I download it, send it on and forget it." | A mark on what was already sent or uploaded, and where to; an offer - never a silent act - to clear what was passed on long ago | Downloads grows for years, or is cleaned without a question |
| KEEP-6 | "My collection: albums, ratings, covers." | Tags, ratings, albums and covers survive every move, copy and device (invariant 10) | a move drops the ratings; a rescan builds the library anew |
| KEEP-7 | "It is in my phone." "It is in the cloud." | Each thing says whether it is on this device now and opens without the internet; the size is said before a fetch over mobile data | a file looks present and fails to open offline |
| KEEP-8 | "Is it safe? Did it really copy?" | One look tells where the copies live; a finished operation says how many, how much and what failed | "Done" without numbers; errors only in a log |

## ACT - my hands, my eyes, my attention

| Id | The person says | Asks of the screen | Broken when |
| --- | --- | --- | --- |
| ACT-1 | "I click what I see." | Every action is a labelled button or a menu line; one main action stands out; one window is enough | an action lives only in a key, a drag, a double click or the right button |
| ACT-2 | "My hands never leave the keyboard." | Every action has a key, the same in every program (`INPUT-PARITY`); two panes; the focus is always seen | a control answers the mouse only; the focus is lost after an operation |
| ACT-3 | "One thumb, on the go." | Large targets within the thumb's reach; a long press is never the only way; the selection mode is plain | small targets at the top; gestures nobody showed |
| ACT-4 | "I am afraid to drag: I let go in the wrong place and it is gone." | The target is named before the drop, the result after it, with an undo | a silent drop; "move" or "copy" decided by a rule the person cannot see |
| ACT-5 | "I mark five hundred and do it in one go." | The selection is counted, seen, and survives scrolling, sorting and a look into another folder; one item needs no selection mode | the selection is lost on scroll; nobody knows how many are marked |
| ACT-6 | "Ask me before anything is lost." "Stop asking me." | A question only before what cannot be taken back, an undo everywhere else; how much the program asks is one setting | a question at every step, or none before a delete for good |
| ACT-7 | "I was called away and came back in a week." | An interrupted copy, move or sorting waits as an item: where it stopped, finish it or undo it | the work starts from zero; a half-moved folder with no account of it |
| ACT-8 | "My hands are busy." "The screen is across the room." | One large thing at a time; four arrows and one button are enough; a spoken sentence (the VOICE stories), the watch | the screen needs a precise pointer or typing |
| ACT-9 | "I do not see it well." "My hand shakes." "Red and green look the same to me." | A name for every control and state for the screen reader; the system's text size; no state by colour alone; no small or timed target | controls drawn by hand without names; facts shown only on hover |

## NEAR - other people are near my files

| Id | The person says | Asks of the screen | Broken when |
| --- | --- | --- | --- |
| NEAR-1 | "The whole family uses this computer." | Recent lists and history can be hidden and cleared; a place of my own; what another person put there is not deleted by a slip. Before such a computer is linked, the person is told that whoever sits at it sees the whole circle (rule 12) | the start screen shows everyone what one person opened last |
| NEAR-2 | "Someone is looking at my screen." | One switch hides recent lists, pictures and the names of other folders while the screen is shown | a file window shows every thumbnail during a call |
| NEAR-3 | "These are my clients' files." | Clients are never mixed: a plain border around each; proof that a file did not change since it came; names hidden on show | one recent list for all clients; a mere look changes a file's date |
| NEAR-4 | "This disk was my father's." | A strange disk is told, not listed: years, kinds, people, doubles, what looks like documents; the look changes nothing on it | 200,000 rows; an index written onto that disk |
| NEAR-5 | "Send it to her." | A file is handed to a person through the system's share window, not through a path; what was sent, to whom and when is remembered (FIND-5, KEEP-5) | the person must find the file again inside the other program |
| NEAR-6 | "The site wants a PDF under 2 MB." | At the moment of handing over the file is made acceptable - smaller, another format - as a copy; the original stays | the person has to know that converters exist |
| NEAR-7 | "I help my mother with her computer." | To see what she sees and to put things back as they were yesterday | Open: rule 12 keeps a second person out of the circle, so this is the owner's decision, and no rule follows from it yet |

## Ways of seeing - a first hint, not a decision

A way of seeing is the named set of rule H8: one choice that turns several ordinary settings. The names are working names; the
words a person reads come through the word table (rule 11).

| Working name | Mostly for | What the set turns |
| --- | --- | --- |
| no choice made | everyone | the view of rules H1-H9: ways in by recent, kind and place, pictures, visible controls, undo |
| Places | FIND-1, KEEP-1, ACT-2, ACT-5 | the tree and two panes first; columns with extension and size; keys shown beside commands; dense rows |
| Lately | FIND-2, FIND-5, KEEP-2, KEEP-5 | a time line first, across places and devices, grouped by day; the marks of what was sent |
| Gallery | FIND-6, FIND-8, KEEP-6 | large pictures by kind and album; names small or hidden; ratings and tags at hand |
| Calm | ACT-1, ACT-4, ACT-9, KEEP-4 | one pane, large targets, every action a labelled button, no dragging, a question before every delete |

- The choice is offered once, as pictures with one sentence each, and may be skipped; it is changed later in one place.
- A set is a start, not a cage: every setting it turned stays open to the person.
- On a TV, a watch and in glasses ACT-8 is the device itself, not a choice.
- "Someone is looking" (NEAR-2) is a switch beside any set, not a set.

## Stories these habits suggest

Candidates for [scenarios.md](scenarios.md), in a wish's wording. None has an id and none was checked against an inventory, so
none has a level; a consolidation round decides.

- FIND-2: I open what I had open yesterday, whichever of my devices it was on.
- FIND-5, NEAR-5: I find a file by the person I sent it to.
- KEEP-4, KEEP-8: Before I delete a file, I am told on which of my devices another copy lies, or that there is none.
- KEEP-7: On the road I see which of my things open without the internet.
- ACT-7: A copy I began at the computer was interrupted; I see it on the phone and let it finish.
- NEAR-1: Before I link the family computer, I am told that whoever sits at it sees my phone.
