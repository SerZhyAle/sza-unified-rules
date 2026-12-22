# Evidence ladder, traps, and audit hand-over details

Reference for the [spec-to-audit](../SKILL.md) skill (Stage 4 and Stage 5), sitting beside [audit-verdict.md](audit-verdict.md). Load when picking an evidence rung, diagnosing misleading green/red command outputs, or checking Stage 5 relocation and compile-gate wording.

## Evidence ladder by change type

Pick the cheapest rung that matches the risk:

`grep < run-script < compile < targeted test < full build < run-and-observe`

- **Docs or text** -> grep for the content / run doc or rule lint.
- **A script** -> run it, exit 0.
- **Config, layout, manifest** -> the target build passes.
- **Code, pure symbol change** -> compile only.
- **Code, behavioural change** -> targeted tests for the touched area.
- **Reflection, serialization, DI, minification, startup** -> proven on the **release/target variant**, not debug.
- **User-facing flow** -> actually run and observed (a changed GUI action needs run-and-observe, not merely a build).

## The 5-second rule between releases (TESTING_AND_QA §2)

- Never run a full build, full suite, or any test/gate whose recorded wall time is above 5 s (or unmeasured) between releases unless the owner explicitly names that run or this is the release itself.
- **Never use the 5-second rule to skip fast or compile checks:** the 5 s ceiling defers only rungs above 5 s. Fast static checks (`<= 5 s`), direct script/gate runs, and the configured `commands.compileCheck` (for compiled-source edits in unattended passes) remain mandatory - never cite "between releases" or the 5-second limit as a blanket excuse to run nothing.
- Record each skipped slower rung in the audit as a `RELEASE` item naming the exact command the release will run.
- Report what actually ran with its exit code; anything not named was not run.
- A repository whose build or test command has no fast form gets that fact recorded in its rules file, not a slow run.
- Never ask the owner which slow run to name (measured across seven repos in S0039, asking always returned the same answer): record the skipped rung as a `RELEASE` item and continue.
- When a deferred release command is the only remaining check, set `Implemented` and record `**Release gate:** <suite or command>` in the spec.

## Three verification traps

1. **Red-flag hedge words:** "should", "probably", "seems", "looks fixed", "I think it passes" each mean the proving command has not run. Hard stop, run the command, and report the result in past tense with command, exit code, and `expected: X | actual: Y`.
2. **A green can lie:** chained, piped, or backgrounded commands often return the exit status of a wrapper or trailing command instead of the step that matters (for example, a `.ps1` invoked as a Bash command head can fail while reporting exit 0). Always inspect the specific verdict line of the real operation.
3. **Known-red must be tracked explicitly:** load the repo's known-broken list before running checks so a pre-existing red cannot mask a new regression and you never "fix" an intentional diagnostic red.

## Stage 5 hand-over details

Full scoring rules, seven outcomes, grep rules, `## Last Audit` template, 40 KB `evidence/log.md` layout, and the 18-item self-audit checklist live in [audit-verdict.md](audit-verdict.md). Keep these operational hand-over rules in mind before calling `update.ps1`:

- **No borrowed-ticket evidence:** checks or verdicts cited from another ticket (or a prior run) are invalid unless re-verified in the current pass or explicitly tied to a fresh check executed for this ticket.
- **Spec relocation on closing moves (`TASK-FLOW` rule 70, S0076):** moving a ticket to `Implemented`, `Verified`, or `BlockNeedUserTest` through the status tool moves the spec file and its folder into the archive directory (`PLAN/DONE` or `PLAN/archive`); reopening moves them back. Complete every spec edit (`## Last Audit`, `### Assumed`, `**Release gate:**`, `**Device check:**`) **before** calling `update.ps1`, and resolve any post-move path from the ledger row's `file` field rather than the path originally handed to the pass.
- **Unattended compile-gate note wording (S0040):**
  - If compiled source changed and `commands.compileCheck` ran and passed (with tests deferred to release), write `compiled, not tested` in the note and keep the owed `RELEASE` items. In a Go repo the command may also run the tests of the changed files: then write `compiled, tests of changed files passed`, and add a `RELEASE` item for any test it names as not finished.
  - If `commands.compileCheck` is absent or empty in `.sza-profile.json`, write `no compile command` in the note and never invent a compile run.
  - A compile failure is fixed inside the pass or recorded in the ticket; never silence it or retry at another rung, and never run any other check above 5 s under the compile-gate exception.
- **`BlockNeedUserTest` device check:** every new entry into `BlockNeedUserTest` requires a `**Device check:**` line naming the exact action only the owner can perform on a device or in the GUI and why no project command covers it.
- **Probe-invariant sweep:** whenever the verdict leaves `BlockNeedUserTest` (including cancel and archive), grep and delete every ticket-id probe line idempotently.
