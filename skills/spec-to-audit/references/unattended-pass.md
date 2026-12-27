# Unattended pass - full rules

Reference for the [spec-to-audit](../SKILL.md#unattended-pass---headless-queue-runs) skill. Load when a pass must yield, is a cross-model audit, parks on a blocker, hits the pass ceiling, or runs in `canon-home`.

## Bookkeeping, scope and blockers

- **Managed bookkeeping:** when `SZA_TICKET_SOURCE=robot` and `SZA_PASS_PREAMBLE` + `SZA_PASS_RESULT` are set, read the prepared context once and use its status, spec path, and drift verdict. Skip lease calls, preamble script, ticket-cost mapping, and closure facade (the runner owns lease claim/release and post-move closure). Run the documentation-context loop only if the ticket changes files under `docs/`; still validate changed docs normally. If you changed files, write `{"summary":"One English line describing the change","files":["repo-relative/path"]}` to `SZA_PASS_RESULT` before the final status move. When either managed-pass variable (`SZA_PASS_PREAMBLE`, `SZA_PASS_RESULT`) is unset, take the normal path and go on working; a missing prepared context is never a reason to stop.
- **Console milestones & concise result (`CANONR-1151`):** emit one-line `[STAGE: Research|Spec|Plan|Implement|Verify|Audit] <brief why>` when crossing lifecycle stages, and end with 3-5 plain lines (`Summary`, `Checks` with exit codes, `Next` only if open/blocked; no markdown tables or `file://` links).
- **Repository scope:** work inside this repository; file cross-repo blockers via `spec-draft.ps1 -Project <key>` (`BlockByOtherTask`). In `canon-home`, owner-approved catalog amendments are performed by this pass under `tools/contracts-writer-lock.ps1` with pre/post snapshots ([spec-and-blockers.md](spec-and-blockers.md#canon-home-catalog-amendments-in-unattended-passes)).
- **Waits are neither blockers nor yields (`TASK-FLOW` 0.78):** a busy device, stage or lease leaves status and grade unchanged. A criterion needing a build, stage or device is `RELEASE` or `**Device check:**`. A `DO:` says why only the owner can do it (own account, own switch, by ear, outdoors, money, one-way step); a build, stage capture or test-machine install is not a `DO:`.
- **Build permit (`TASK-FLOW` 0.91 section 66):** the dispatcher takes no `build` token at launch. When `SZA_PQ_PERMIT_ID` is set, run every build and compile command, the compile gate included, as `pwsh -NoProfile -File "$env:SZA_HARNESS_ROOT/portfolio/with-build-permit.ps1" -- <command> <args>`; it holds the token only while the command runs and exits with its code. Exit `3` means the permit stayed busy: a wait, not a blocker.
- **No emulator slot (`TASK-FLOW` 0.91 section 66):** when `android-device.ps1 boot` exits 3 with `emulator slot full`, end the pass and change no status; the runner reads the `device-wait` marker the tool wrote.
- **No `In Progress` / `Partial` on blockers (`TASK-FLOW` 0.59):** on an environment, external, dependency, or owner-action blocker (missing interactive desktop, unresolvable file/process lock, forbidden release/publish step, waiting ticket), never leave the ticket in `In Progress` or `Partial`. Move it to the matching `Block*` status with its required reason note and literal token (`BlockNeedUserTest` only after full implementation + self-audit with `**Device check:**`; `BlockByOtherTask` with `Blocker: <id>` or `Blocker: <repoKey>:<id>`; `BlockExternal` strictly outside the portfolio; `BlockQuestions` with `Q: ..?` or `DO: <action>` plus `### Questions (v1, <yyyy-MM-dd>)`).
- **Pre-check the closing move:** do not cite `temp/` files as evidence in the spec; run `update.ps1 -Id <id> -Status <s> -Check` (all gate failures at once, no write) before the real call.
- **Verify every status write before reporting (`TASK-FLOW` 0.59):** never emit `Blocked (<Block*>)` or claim a status transition unless the status tool actually ran in the same turn, exited `0`, and the post-write ledger status matches. On non-zero exit, satisfy the refused gate and re-run until exit `0`, or honestly report the refusal and unchanged status.
- **Mega-ticket split after `ceiling-hit`:** if an `In Progress` or `Partial` ticket stopped at `passCeiling` (`ceiling-hit`) without reaching `Implemented` or a `Block*` status, the resuming pass must **not** retry the full monolith. Split remaining unfinished slices into focused `Draft` tickets via `spec-draft`, preserve the shared fast gate at the split boundary, record the child ids with `Blocker:` tokens in the parent spec, and move the parent to `BlockByOtherTask` with every child id in the `-StatusNote` (`Blocker: <id1>, <id2>`; a list in a free spec section blocks nothing) ([spec-and-blockers.md](spec-and-blockers.md#mega-ticket-split-after-ceiling-hit)).
- **Context handoff:** ask for a relaunch only when your readable context is `>= 150000` tokens, by writing `<tempDir>/<id>/context-handoff.json` (`id`, `tokens`, `boundary`); the runner relaunches up to `handoffCap` (default `2`) under cumulative `passCeiling` ([spec-and-blockers.md](spec-and-blockers.md#context-handoff-threshold-mechanics)). Never hand off at a mere phase boundary or without a real token reading.

## Long runs

A check that outlives one foreground tool call (a release preflight, above 10 minutes) is not a blocker and is not left out. Run it through the harness (`CANONR-1290`); it is the one way a pass may leave a command running between tool calls:

```powershell
pwsh -NoProfile -File "$env:SZA_HARNESS_ROOT/batch/long-run.ps1" -Name preflight -TimeoutMinutes 40 -- pwsh -NoProfile -File scripts/Release.ps1
pwsh -NoProfile -File "$env:SZA_HARNESS_ROOT/batch/long-run.ps1" -Name preflight    # repeat while it exits 75
```

- Each call waits up to 9 minutes: give the tool call a timeout of `600000` ms. Exit `75` means still running - call again with `-Name` only; any other code is the verdict (`124` killed at `-TimeoutMinutes`, `70` lost).
- A build goes inside: `-- pwsh -NoProfile -File <with-build-permit.ps1> -- <command>`.
- Never end the turn while it runs: the end-of-pass sweep stops it.
- Only for a run the ticket names (between releases nothing above 5 s runs otherwise), and it counts against `runner.passCeiling`.

## Honest yield and self-escalation

When an unattended pass hits any of three concrete triggers - (1) real scope exceeds the active route grade ceiling named at launch (`SZA_PQ_ROUTE_MAX` / lane line), (2) two repair attempts fail to reach a clean check, or (3) a core acceptance criterion cannot be verified at the current tier for a reason other than a missing build, stage or device - yield honestly instead of thrashing or bluffing (`TASK-FLOW` 0.73 section 49 item B, 0.78 section 54 item C; name the files, layers or failed repairs):

1. **Raise `**Complexity:**` honestly** on the `0-100` scale by **at least `+20`** (`newGrade >= min(100, currentGrade + 20)`) and, when yielding for lane overflow below `100`, above the active route ceiling (`newGrade > routeMax`, capped at `100`). Jump straight to an honest higher estimate (such as `55` or `70`) when warranted rather than stepping by `+20` alone. If `**Complexity:**` is `pinned` by the owner, leave the pinned grade untouched and record the recommended higher grade in `## Last Audit`.
2. **Set `Partial` or `Broken`** via the status tool: `Partial` when clean, verifiable partial work remains on disk; `Broken` when checks are red or core behavior is incomplete.
3. **Record the exact trigger and reason** in `## Last Audit` using `**Self-yield:**` or `**Escalation:**` (see [audit-verdict.md](audit-verdict.md#the-output-block)), and **stop cleanly (exit `0`)**.

- **Prohibited gaming:** never lower `**Complexity:**` on a yield or to hide inability to finish work, and never push incomplete or unverified work into `Implemented`, `BlockNeedUserTest`, or `Verified` via empty `RELEASE` / `MANUAL` counts.
- **Neutral `self-yield` classification:** verified honest yields (exit `0`, `statusAfter` in `Partial`/`Broken`, unpinned numeric grade raised by at least `+20` or to `100`, non-empty `## Last Audit`) are recorded as neutral `self-yield` handoffs (`selfYield` in `pass.end`, `by: 'selfYield'` in `ticket.complexity`) - never penalized as idle holds, thrash/quarantine, rater double-escalation, or `okShare` failure denominators - and immediately re-route to a stronger tier.

## Cross-model audit pass (read-only)

When the dispatcher launches an independent review pass with `SZA_PQ_CROSS_AUDIT=1` (with `SZA_PQ_IMPL_AGENT`, `SZA_PQ_IMPL_MODEL`, `SZA_PQ_CROSS_AUDIT_TRIGGER`, and `SZA_PQ_CROSS_AUDIT_BOUNCE`; `TASK-FLOW` 0.74 section 50), the pass is a pure verdict on existing code:

- **Read-only rule:** inspect the spec, changed files, and `## Last Audit` adversarially, but edit **only** the spec file (`## Last Audit` and an optional `**Complexity:**` raise) and call `update.ps1`. Never modify source, test, or config files; any dirty-tree violation outside the spec fails the pass as `readOnlyViolation`.
- **Clean sign-off:** add the `**Cross-audit:** PASS` stamp (full syntax in [audit-verdict.md](audit-verdict.md#the-output-block)) inside `## Last Audit`. Advance `Implemented -> Verified` via `update.ps1` only when zero open `RELEASE` items and qualifying executed checks exist; otherwise leave the current closing status stamped.
- **Defect bounce-back:** bounce only for contract, functional defect, or missing-proof findings (never style nitpicks). Record findings under `### Cross-model audit (<agent>/<model>, <yy-MM-dd>)` inside `## Last Audit` and run `update.ps1 -Id <id> -Status Partial|Broken -StatusNote "Cross-audit defect: <reason>"`.
- **Bounce cap & neutral outcomes:** bounces are capped at `maxBounces` (default `2`), after which further qualifying closes are marked `capped` instead of re-queueing. Verified pass and bounce outcomes record as neutral `cross-audit-pass` / `cross-audit-bounce` (no idle hold, no thrash/quarantine, no escalation, no `ticket.dropped`).
