---
# Contribution: <ProjectName> (<overlay letter(s) + notable shape>) -> Unified_Rules
Source repo: <path> | Date: <YY-MM-DD HH:mm>
Read: <core docs read>; deduped against: contrib/<existing files>.md
---

> **Keep this note in the record.** Current facts, edited in place. Never append a dated section to this file,
> and append nothing under `history/` either: those files are frozen
> and are not reading for a task. A delta the core absorbed, a candidate that was applied or refused and a
> question that was answered are deleted here.

One paragraph: what the project is, which overlay(s)/shapes it uses, and what is *genuinely new* here.
Material already saturated by earlier contrib files is CONFIRM - name those files and drop the detail.

## Overlay facts (verified against this repo)

The four overlay facts + editions, each with evidence (file:line or a command output):

- **Source root & release-mechanics.** .. (evidence: ..)
- **Version shape (+ padding choice).** .. (evidence: ..)
- **Channels + listing files.** .. (evidence: ..)
- **Frozen anchors.** .. (evidence: ..)
- **Editions + parity mechanism.** .. or "None - single edition". Name the shape by the glossary:
  flavor / dual-runtime build variant / co-shipped companion binary / companion editor extension /
  edition / consumed release artifact. (evidence: ..)

## Channel-matrix rows (this project)

Format: Channel | Trigger | Cost | Auth | Signer | Listing source | Frozen anchor | Verify live
- .. (evidence per row)

## Deltas by document

One subsection per core doc that has deltas. Each delta starts with a verdict:
ADD (new universal rule) / DIVERGE (valid alternative to the core) / CORRECT (the core is wrong) /
CONFIRM (matches the core - keep only if it settles an open tension, otherwise drop).

### <DOC_NAME>.md
- ADD (<one-line claim>): body, then evidence.

## No delta

Core docs verified with nothing to add: <list>.

## Vision scenarios

The only place where a project adds a story to the portfolio vision (`rules/VISION.md` section 7) or reports a new level of a
story that is already in `rules/vision/scenarios.md`. A consolidation round moves an entry into the catalogue and deletes it
here. A project with nothing to tell writes "None - <why>".

- **<new story: the wish in one sentence, in the person's words>** Devices: .. Level: `gap` / `listed` / `walked` / `published`.
  Proof: .. (VISION section 4 says which proof each level needs)
- **<ID of a story from the catalogue>** Level: .. Proof: ..

## Candidate core edits (PROPOSED - apply only on owner instruction)

- **<target doc + section>**: the universal rule to fold in; the failure it prevents; evidence.

## Candidate NEW docs (not in any shared doc yet)

- <name + justification, or "None required.">

## Open questions for the owner

- <project-specific decisions the shared docs cannot make>
