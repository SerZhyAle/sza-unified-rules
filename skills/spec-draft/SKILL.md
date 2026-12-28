---
name: spec-draft
description: 'Capture an idea or bug verbatim as a Draft in one or more project queues. Triggers: /spec-draft, park task, «создай спеку», «закинь задачу в очередь», «добавь баг в pq».'
---

# Spec draft - one task into a project's queue and the portfolio queue

Capture a task or problem for **any** project as a `Draft` ticket: ledger row, spec file with the owner's words
verbatim in section 0, local ticket-queue row, and refreshed `PORTFOLIO_QUEUE.md` rows (report any sync failure
and printed repair command).

**Capture fidelity is the whole contract.** Copy the owner's text and pasted excerpts verbatim: original language,
no rewriting, summary, or house-style clean-up. This skill only captures and reports - it never researches,
approves, plans, builds ([spec-to-audit](../spec-to-audit/SKILL.md)), or starts `pq`.

## Usage

```text
/spec-draft <free-form description>              the project holding the current folder
/spec-draft <project-key> <free-form description>  a key from `pq list`
/spec-draft <slug>                                 an explicit kebab-case name for the ticket
/spec-draft <key1>,<key2>,.. <free-form description>   the same ticket into each of those projects (a campaign)
/spec-draft --all [--skip <key>,..] <free-form description>   every enabled project except the sandboxes
```

Optional words in the request: `urgent`/`срочно` (hotfix - an urgent blocker, which `pq` works **first**: the script
pins it by itself), a priority number, `pin`/`первым` (put any other ticket first in the portfolio queue). A bare `Sxxxx` is an existing ticket, not a draft: do not capture it.

## Step 0 - Resolve the plugin root

```powershell
$sza = if ($env:CLAUDE_PLUGIN_ROOT) { $env:CLAUDE_PLUGIN_ROOT } else {
    $cfg = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
    $rec = "$cfg/plugins/installed_plugins.json"
    $cands = @()
    if (Test-Path -LiteralPath $rec) {
        $c = ((Get-Content -LiteralPath $rec -Raw | ConvertFrom-Json).plugins.'sza@sza-unified-rules' |
            Sort-Object lastUpdated -Descending | Select-Object -First 1).installPath
        if ($c -and (Test-Path -LiteralPath $c)) { $cands += $c }
    }
    $agy = Join-Path $HOME '.gemini/config/plugins/sza'
    if (Test-Path -LiteralPath $agy) {
        $t = (Get-Item -LiteralPath (Join-Path $agy 'tools') -ErrorAction SilentlyContinue).Target | Select-Object -First 1
        $a = if ($t) { Split-Path -Parent $t } else { $agy }
        if (Test-Path -LiteralPath $a) { $cands += $a }
    }
    $cands | Sort-Object {
        $v = Join-Path $_ 'CANON_VERSION'
        if (Test-Path -LiteralPath $v) { try { [version]((Get-Content -LiteralPath $v -Raw).Trim()) } catch { [version]'0.0.0.0' } } else { [version]'0.0.0.0' }
    } -Descending | Select-Object -First 1
}
"$sza"
```

`CLAUDE_PLUGIN_ROOT` is not exported into a tool shell. **Print the resolved path and paste it literally** into the
command in Step 3. The script is `<root>/tools/harness/portfolio/spec-draft.ps1`.

## Step 1 - Decide four things, and say them in one line

1. **Project.** The first word is a registered key (`pwsh -NoProfile -File "<root>/tools/harness/portfolio/pq.ps1" list`)
   -> that project. Otherwise the project of the current folder. Neither -> ask which, listing the keys. Do not
   guess between two plausible projects.
2. **Slug.** An explicit kebab-case word is the slug. Otherwise 2-5 content words in English, lowercase,
   `[a-z0-9-]`, at most 60 characters, never starting with `spec_`. Prefix `bugfix-` for a bug, crash or defect
   (`ошибка`, `падает`, `краш`, `баг`), `hotfix-` for an urgent or release-blocking one (`срочно`, `блокер`) -
   never both. The script derives the priority from the prefix: 95, 90, otherwise 50.
3. **Complexity.** Pass `-Complexity "<grade> - <one-line reason>"` (a grade 0-100 in two or three digits; `light`,
   `medium` and `hard` are still accepted; a project's own capture script that refuses a grade gets its level word
   from the script) only when the finding itself settles it: a known one-line fix is `15`, a symptom with no located
   cause is `70` or above. When the owner states the grade themselves, pass `"<n> pinned - <reason>"`. Otherwise omit
   it - the ticket gets `medium - not assessed at capture`, and the portfolio's rater or its first pass settles the
   grade. A capture never researches to find the grade.
4. **Dedup.** When the text carries an error class, an exception or a distinctive symptom, pass it as
   `-DedupQuery "<that>"`. Several distinct problems in one message -> one capture each.

**Release-prep switch.** A task whose subject is a full run (interface matrix, scenario walk or campaign, load
or soak run, inventing scenarios) or only documentation and pictures, in a product with releases, is filed with
`-ReleasePrep` (writes `**Stage:** release-prep`; not available in batch form). Building a load tool and fixing
a found defect are ordinary tasks.

## Step 2 - Write the owner's words to a file

Use the Write tool, to a UTF-8 file **outside every repository** (the session scratchpad), named
`draft-<slug>.txt`. The content is the owner's text and every excerpt they gave, verbatim. Do not pass the text as
a command-line argument: quotes, newlines and encodings do not survive it.

## Step 3 - One call

```powershell
pwsh -NoProfile -File "<root>/tools/harness/portfolio/spec-draft.ps1" -Project <key|path> -Slug <slug> -TextFile <file> [-Complexity "<level> - <reason>"] [-Verify stage] [-DedupQuery "<symptom>"] [-Priority <n>] [-Pin] [-CriticalDefect data-loss|build-break] [-FollowUpKind finding|split] [-AwaitApproval [-ApprovalSummary "<one-line summary>"]]
```

Leave `-Project` out to use the current folder's project. Add `-WhatIf` first when you want only the dedup report.
Pass `-AwaitApproval [-ApprovalSummary "<one-line summary>"]` when capturing a descriptive innovation specification
that must wait for the owner's approval before development (`TASK-FLOW` 0.64): it writes the ticket atomically in
`BlockQuestions` with `statusNote` set to `APPROVE: <summary>` (defaulting to the slug) and `- **APPROVE:** <summary>`
in `Owner inputs`, with zero transient `Draft` window visible to any picker. `-Pin` is refused with `-AwaitApproval`,
and a `hotfix-` slug does not auto-pin when `-AwaitApproval` is set.
A `hotfix-` slug is pinned first without a flag (`-NoPin` leaves it at the end of its package, only when the owner says
so); add `-Pin` for any other ticket the owner asked to go first in the portfolio queue. `-Attach "<path;path>"` works in
every project: each file (a screenshot, a phone log, a build log) is copied byte for byte into
`<ticket>/attachments/` beside the spec and linked in section 0 right after the owner's words, which stay untouched;
a file already there is never overwritten. A missing, unreadable, folder or repeated path is refused before anything
is created.

The script uses the project's own `scripts/utils/capture-draft.ps1` when it has one (FastMediaSorter_mob_v2 does:
its templates, tier and attachments), else the canon's, which uses the project's `PLAN/TICKET_TEMPLATE.md` when it
has one, else the canon's scaffold form (S0098) - so a profiled project with no form of its own still receives work.

**A project with no `.sza-profile.json` is not refused.** It gets a *plain capture*: one file,
`PLAN/<id>_<slug>.md`, numbered the way the project already numbers its tickets (`SP-0255` after `SP-0254`, `S0001`
when nothing is numbered yet), from the project's own `PLAN/TICKET_TEMPLATE.md` or the canon's. No profile, ledger or
queue row is written, so `pq` cannot work it - the result line says `pq=no-task-flow` and `priority=-`. `-Attach` works
there too; `-DedupQuery` searches the ticket files' names and first lines.

**One text for several projects is one call, not a loop.** In place of `-Project`, pass `-Projects <key1,key2,..>`
(registered keys only) or `-AllEnabled [-Skip <key,..>]`: the same slug and text are captured into each target, then
the portfolio queue is refreshed once. The script prints one `drafted` line per ticket
and ends with `campaign <slug>: <n> drafted, <m> failed`.
Exit 1 means at least one target was not filed; the line above the last names it, and a rerun takes `-Projects` with
only those keys. `-AllEnabled` leaves out a project whose key contains `sandbox`; name it in `-Projects` to file
there. Add `-Parent <key>:<id>` when an existing ticket must wait for all of them: one `Blocker: <key>:<id>` line per
child is written into that ticket's spec, and its status is left alone. A child releases the ticket from `Implemented`
on, once its tactical plan is finished (TASK-FLOW 0.54).
`pq` already holds a ticket whose spec names
an unreleased ticket of another project (TASK-FLOW rule 52); move it to `BlockByOtherTask` with that project's
`update.ps1` when the wait should also show in its status. A campaign never pins (`-Pin` is refused and a `hotfix-`
slug is not pinned), lifts no hold and enables nothing. It is a desk command: run it from a session the owner is in, not
from an unattended robot pass.

**For a portfolio-wide change, use one tracking ticket by default.** Add `-Tracking` to `-Projects` or
`-AllEnabled` and pass one of these selectors:

- `-NeedsWork <key1,key2,..>` lists the repos that need a child ticket. An empty string leaves all rows for checks.
- `-Check <script.ps1>` runs a read-only PowerShell check from each selected repo root, with a five-second limit.
  Use explicit exit codes. Exit 0 satisfies the row, exit 1 identifies work, and other codes leave the row open.

For example, `spec-draft.ps1 -AllEnabled -Tracking -NeedsWork fms-a -Slug align-format -TextFile request.txt`
captures one checklist in the registered canon and a child in `fms-a`. The `tracking <key>:<id> file=<path>`
line identifies the checklist. Each selected repo has a row, including the child reference when one was filed.
The checklist ticket's `Blocker:` lines are written by the pass that parks it.
Run `spec-draft.ps1 -TrackingTicket <key>:<id> -Check <script.ps1>` to update the rows in place. The command
prints PASS or FAIL per repo and exits 1 if any row fails. It allocates no tickets.
If capture reports a missing child, file it separately and add its reference to the existing checklist.

| Exit | Meaning | What to do |
| --- | --- | --- |
| 0 | the ticket exists | Step 4 |
| 1 | the catalog refused, or the spec file could not be written | quote the message; do not retry blindly - a row without its file is named in it |
| 2 | bad invocation, unknown project, trailing `-`/`_` slug, or profiled repo with no ledger | fix argument; a profile with no ledger needs [task-flow-init](../task-flow-init/SKILL.md) (or write `PLAN/<next id>_<slug>.md` from canon template). Missing `PLAN/TICKET_TEMPLATE.md` falls back to the canon scaffold (S0098) |
| 3 | the dedup query hit a **closed** ticket | the defect is already dealt with: name that ticket, create nothing; add `-AllowClosedDuplicate` only if the owner says it came back |
| 4 | robot filing throttle refused the filing (TASK-FLOW section 71) | in a robot pass, an expected queue-growth throttle (not a defect or yield trigger): do not retry blindly; pass `-CriticalDefect data-loss\|build-break` strictly for genuine data-loss or build-break defects, or `-FollowUpKind split` for grade/ceiling split children |

An **open** ticket in the `dedup:` lines that already covers the problem is not an error: reference its id to the
owner and, unless they say otherwise, stop. A draft the owner asked for is otherwise always written.

## Step 4 - Report, in Russian, from the script's own lines

The last line is the result: `drafted <key>:<id> file=<path> priority=<n> pq=<verdict> position=<p>/<total>`.
`position` is always `0/0`: the capture runs no queue check, so quote no position and do not run `pq dry-run` to find
one. Give the owner: the ticket id and file, the project, and what `pq` will do:

| `pq=` | Say |
| --- | --- |
| `dispatchable` | pq takes it. A hotfix is already pinned: say it is first in the portfolio queue. For any other, offer `-Pin` when it is urgent |
| `held-by-queue`, `held` | captured, but the project is on hold - `pq` will not touch it. Say that lifting a hold is the owner's call; **do not remove it** |
| `disabled` | registered but not enabled - same: report, do not enable |
| `unregistered` | `pq` does not know the project. Give the register command the script printed; registering needs the owner's choice of permission mode |
| `no-task-flow` | the ticket is a plain file in the project's `PLAN/`; `pq` never sees it, and neither does a ledger. Say so, and that setting the flow up (task-flow-init) is the owner's call; **do not set it up yourself** |

The script prints `captured <key>:<id> (<file>), BlockQuestions (APPROVE), priority <n>` when `-AwaitApproval` was passed
(or `Draft` otherwise). Do not summarise this as "queued" when the verdict is anything but `dispatchable`, or when
`-AwaitApproval` parked the ticket in `BlockQuestions`. Then **return to the task that was in flight** - a capture
never switches the active ticket, and the ticket is not worked now.

## What this skill never does

- Lift a hold, enable a project, register one, or reorder `PORTFOLIO_QUEUE.md` - except the single `pq pin` row that
  `-Pin` writes on the owner's explicit word, or that a `hotfix-` ticket gets by the owner's standing rule that an
  urgent blocker goes first. The automatic projection refresh keeps existing order and holds.
- Commit, push, or run the ticket.

An agent-noticed finding - including `/scen` UX/visual/copy/ergonomics improvements and own-program CLI/capability
gaps - is captured directly as an ordinary `Draft`, which the runner may take immediately. Reserve `-AwaitApproval`
strictly for explicit owner-requested innovation-analysis specifications or proposals that add/remove major product
features or reverse a recorded owner decision, and `BlockQuestions` with `Q:`/`DO:` only when the ticket records an
unresolved question or pre-implementation owner action.

**Agent-proposed process rules (`-Project canon`):** name one metric the rule should move and delete at least as
much text as it adds, removing replaced text in the same edit. Such proposals are accepted in one weekly
consolidation round and reviewed after about 2,000 closed tickets (by count, never by date) for removal if the
metric did not move. Machinery defects, data loss, money, safety, and the owner's own orders do not wait; for an
owner-ordered rule, apply at once and report its size and target metric.

## Gates - what refuses

| Gate | Refuses |
| --- | --- |
| Step 1 | an ambiguous project; an empty description |
| Step 3 | an invalid slug (a bare `hotfix-` included), a missing or empty text file, an unknown project, a profile with no ledger, a missing, unreadable, folder or repeated `-Attach` path |
| Step 3 | `-ApprovalSummary` without `-AwaitApproval`, a multi-line `-ApprovalSummary`, or `-Pin` with `-AwaitApproval` |
| Step 3 | a dedup hit on a closed ticket without `-AllowClosedDuplicate` |
| Step 3 | `-Pin` for a project `pq` will not dispatch |
| Step 3 | a campaign with `-Pin`, with `-Project`, with both `-Projects` and `-AllEnabled`, with an unknown key in `-Projects` or `-Skip`, or with a `-Parent` that names no ticket or an archived one; `-Skip` or `-Parent` without a campaign |
