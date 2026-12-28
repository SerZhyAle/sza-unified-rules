# Quiz mode - draining the owner's questions

Reference for the `spec-to-audit` skill ([SKILL.md](../SKILL.md)), moved out of the always-read text. A quiz sitting is started by the owner with `/spec-quiz`; a queue pass working one ticket never runs it.

A ticket enters `BlockQuestions` in one line; this is how it leaves. Like Sweep mode it is a **sitting, not
an interruption**: the block exists so the questions wait for an owner who is ready to answer them. The owner
starts it with `/spec-quiz` (`/sq`) - the [spec-quiz](../../spec-quiz/SKILL.md) skill finds the waiting tickets in
any project and carries the mechanics; the procedure below is its authority.

1. **Resolve each ticket from its authoritative record**, never from a filename. Only `BlockQuestions`
   clears here. `BlockNeedUserTest` needs a post-implementation device run (Sweep mode), `BlockExternal`
   needs the party outside the portfolio, and `BlockByOtherTask` clears on its local or cross-repo
   (`Blocker: <repoKey>:<id>`) blocker's status - unless the owner picks a fallback that removes the
   dependency, which is a question like any other. Report the rest and mutate nothing.
2. **Extract the decision points**: the questions (`Q: ..?`), pre-implementation owner actions
   (`DO: <action>`), and pending specification approvals (`APPROVE: <summary>`) in the block's reason note, plus every open research item and unfilled owner input
   (including `- **DO:** <action>` and `- **APPROVE:** <summary>` lines in `### 3.3 Owner inputs (Approval gate)`) that note points at. On request (`--assumed`) the sitting also lists the
   ticket's `### Assumed (unattended, <date>)` and `### Assumed (attended, <date>)` entries and its earlier
   `applied by recommendation` lines - each with what was taken, the alternative it was
   weighed against and the date - so the owner can review and overrule them in the same sitting. An
   overrule is an answer of step 5's kind: the entry is marked `overruled <date>` with the owner's answer,
   the owner's value is written into the owner input or research item the assumption settled, and where a
   pass already built on the assumption the rework is captured as a fresh `Draft` and reported as parked.
   Unoverruled entries stay as they are.
3. **Research each one before asking - unless the ticket asks from a current question block.** A pass that
   parked the ticket wrote its researched questions into the spec file as a `### Questions (v1, <date>)` block
   (Stage 3, TASK-FLOW rule 7): the newest block that is not stamped `- answered <date>` on its heading is
   current while its date is not earlier than the day the ticket entered `BlockQuestions` and every `Q:` text
   of the note appears in it. **A current block replaces the research of this step**: its questions, options,
   consequences and recommendations are what step 4 settles, as they stand - the sitting does not re-research the
   ticket. A block that is missing, stale, of another version, malformed or already answered is not read:
   research exactly as below and leave the old block where it stands. Whatever the architecture, the code, a contract or a decision
   already recorded settles is **not asked**: fill it in and list it in the report as *resolved without
   asking*, with what settled it ([AI_USAGE.md](../../../rules/AI_USAGE.md) §1). Routine engineering
   choices (`minSdk` matching the requested OS, reusing existing config, variant shape, defaults) are not
   owner questions either: take the optimal researched option silently. Only a genuine product decision
   with no dominant option - product scope, product intent, priority, wording, platform reach, build versus
   buy - or a pre-implementation owner `DO:` action (device, desk, or outside console account step) or a
   pending specification approval (`APPROVE:`) goes on to step 4. In the reference sitting this settled 5 of
   20 decision points without a word to the owner. Nothing left to decide -> write the fills and go to step 6.
4. **Apply the optimal recommendation silently; ask only real forks (and present `DO:` and `APPROVE:` items).** A question with a clearly optimal recommended answer
   is applied silently, never asked and never confirmed, and listed as **applied by recommendation** with the
   alternative, which the owner may overrule at any time. [AI_USAGE.md](../../../rules/AI_USAGE.md) §1 names
   what stays a question although a recommendation exists; a recommendation that collides with the owner's own
   standing rules is one of them. What is asked is multiple choice: each question specific, 2-4 genuinely
   defensible options (never weak or filler alternatives to pad the menu), each with its one-line consequence,
   a recommendation, where there is one, **listed first** and marked recommended. For a `- **DO:** <action>` item,
   show the exact action line to the owner and take the result (completed with the observed output/value,
   or an alternative/skip decision) as the owner input (S0042); no recommendation closes it. When a `DO:` is settled
   as "the agent does it" (browser, console, desk, or device work), execute it in the same sitting before marking
   the owner-input line and restoring the ticket; never defer it to a later attended run and lift `BlockQuestions`.
   If the sitting cannot execute it (no browser, no device, missing session), leave the `DO:` unmarked and keep the
   ticket in `BlockQuestions`.
   For an `APPROVE: <summary>` item (`TASK-FLOW` 0.64), present each ticket individually (never merged across tickets
   or repositories, even when titles or wording match, and never closed by recommendation) using a compact 4-line card
   extracted from the spec: (1) what it is, (2) who benefits, (3) rough cost/risk, (4) open choices. Offer three
   outcomes: **Approve** (promote to development), **Request changes** (take the owner's edits, rewrite the
   descriptive specification inline during the sitting, and re-ask immediately while staying in `BlockQuestions` with
   zero `Draft` window), or **Reject** (archive with a valid reason). Most-blocking first,
   in rounds where the runtime caps a round, never more than unblocking needs. A damaged-file `DO:` (a
   restore/repair verb over damaged-file words and a file name) is re-checked against disk before it is researched
   or presented: run `check-damaged-file-blocks.ps1 -Id <id>` in the ticket's project first; a row the re-check
   clears asks nothing - it is already marked ` - done` in the spec. **After each round, re-apply the
   owner's own standing rules to the chosen option.** Where one of them contradicts the choice, show the
   collision once, with both outcomes, and let the owner pick - the menu was at fault, not the answer.
5. **Write back before any status move.** Each answer goes into the ticket's own record - the input
   filled, the research item resolved - plus a dated decisions block: question, chosen answer, one-line
   reason. An applied recommendation says `applied by recommendation` there and is never written as the owner's
   answer. A block that was settled from is stamped by appending ` - answered <yyyy-MM-dd>` to its heading,
   never deleted, once its items are settled. If the sitting had no current block, write and stamp a new
   block for the settled questions. Mark each settled owner-input action ` - done <yyyy-MM-dd>: <observed result>`
   (only after execution) or ` - dropped <yyyy-MM-dd>: <reason>` (TASK-FLOW rule 7). For `APPROVE:` items:
   - **Approved:** append ` - approved <yyyy-MM-dd>` (optionally `: <note>`) to `- **APPROVE:** <summary>` in
     `Owner inputs` (never ` - done ` or ` - dropped `, which the status gate refuses).
   - **Changes requested:** rewrite the descriptive spec inline right in the sitting, refresh the `APPROVE:` note via
     `update.ps1 -Status BlockQuestions -StatusNote "APPROVE: <updated summary>"` if needed, leave `- **APPROVE:**`
     unmarked, and re-ask immediately (never move an `APPROVE:` ticket to `Draft`).
   - **Rejected:** record the decision in `### Quiz decisions`, then archive directly via `update.ps1 -Status Archived -StatusNote "not needed: <reason>"` (or `duplicate of <id>` / `done in <id>`).
   An interrupted sitting can then leave answered tickets still blocked,
   never moved tickets whose answers exist nowhere.
6. **Restore one level (or archive on rejection).** For approved specifications (`- **APPROVE:** ... - approved <yyyy-MM-dd>`)
   or answered tickets, the ticket returns to the status it would have had without the block, inferred
   from what exists: a plan with progress -> `In Progress`; a plan without progress -> `Tactical`; settled
   owner inputs (including approved `APPROVE:` proposals) and no plan -> `Approved`; otherwise `Draft` (never `Draft`
   for an `APPROVE:` ticket, which the gate refuses). Two equally plausible -> ask one more
   question. A rejected `APPROVE:` proposal moves to `Archived` with a valid rule 17 reason. The move goes through the
   ticket's tool and runs whatever gate guards the target status; a refusal keeps the block and names the residue,
   including any open `Q:`, unmarked `DO:`, `APPROVE:` lacking ` - approved <yyyy-MM-dd>`, or deferred attended `DO:`
   items without a `done`/`dropped` mark and result. Then stop - continuing the pipeline is a separate,
   explicit request, and a quiz writes no code and runs no build.
7. **A skipped answer is never invented.** The input stays unfilled, the gate that needs it stays closed,
   the ticket stays in `BlockQuestions` with its reason note narrowed to what is still open. The answers
   that did arrive are still written back.
8. **Report per ticket**: start -> end status; asked (question -> answer); applied by recommendation
   (question -> answer, alternative); resolved without asking (decision -> value -> what settled it); assumed
   listed and any overrule (entry -> the owner's answer); outstanding.

**Several tickets in one sitting are allowed - with one write-back and one status move per ticket.** What
the block defers is the owner's attention, and that is paid per sitting, not per ticket: the reference
sitting cleared three tickets with 15 questions in 5 rounds, where three single-ticket sittings would have
cost three context loads and three interruptions for the same answers. What stays per ticket is what makes
a ticket auditable on its own - its decisions live in its own record, its move is judged on its own
evidence, and a `Q:` question or `DO:` owner action two tickets share - in one project or in several - is settled once and
written into both; a ticket whose own part it does not cover stays open. Pending `APPROVE:` specifications are never
shared across tickets or projects and are always presented individually. Rounds may mix tickets;
each question names the ticket it settles. "One ticket at a time" confuses the unit of conversation with
the unit of record.
