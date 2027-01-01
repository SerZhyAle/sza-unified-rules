# hooks/ - the canon's enforcement layer

The rule docs say four separate times that a behaviour is worth **enforcing at the tool call rather than
stating as a rule** - and until recently the canon shipped none of those hooks, leaving every project to
build them itself. One project did. These are those hooks, generalized, so the canon enforces what it
preaches everywhere the plugin is enabled.

The number behind all of it, from [AI_USAGE.md](../rules/AI_USAGE.md) section 5: measured across a month
of this portfolio's sessions, rules with a mechanical gate held at **~99%**; the same rules stated only as
prose held at **1-8%**. And the ceiling on what more prose can buy: the advice to read a large file with
an explicit range ships in the built-in tool description on **literally every turn**, and compliance
measured **22%**.

## Inventory

**This table is the inventory, and it is load-bearing.** Registering, removing or re-registering a hook
requires editing it in the same change; `check-compliance.ps1` `SZA-HOOK01` fails when something
registered in [`hooks.json`](hooks.json) is missing from it. Two deliberate limits keep that check from
crying wolf: it parses **this table only** - never the prose around it, because script names appear in
prose too and a loose parse turns every mention into a phantom entry - and it compares in **one direction
only**. A row with no registration here is *not* reported, because a hook registered in a machine-local
settings file is real, live and correctly listed, and the gate never reads that file. Judge what is
readable; degrade rather than guess. The gate finds this table by its **heading**, not by this file's
name, so a repo may keep its inventory wherever it documents hooks.

| Hook | Event | Verdict | What it does | Canon home |
| --- | --- | --- | --- | --- |
| [`session-start.ps1`](session-start.ps1) | `SessionStart` | injects | the hard invariants and the matching type memory, in an adopting repo only; plus a restart line when a newer plugin version is installed in the cache; under Muse Code also the global memory index. Claude Code runs it twice (`-Part Invariants`, `-Part TypeMemory`), each output under 9,000 characters | [INVARIANTS.md](../rules/INVARIANTS.md) |
| [`muse-global-memory.ps1`](muse-global-memory.ps1) | `SessionStart` (Muse Code) | injects | the global memory index, in every repository - what the `@` import of the user's `CLAUDE.md` gives a Claude Code session; cut at a line under the host's output ceiling | [tools/memory/README.md](../tools/memory/README.md) |
| [`muse-tool-call.ps1`](muse-tool-call.ps1) | `PreToolUse` (Muse Code, every tool) | refuses, warns | runs `hooks/lib/agent-messages.ps1` in-process first for `AGENT-MESSAGES` 0.1 (`stop`/`pause` refusal with clean-stop allowlist, once-shown `info`/`attention`), then hands a Muse edit, write or PowerShell call to `guard-rules-budget`, `guard-host-gui`, or `nudge-own-programs`, a FileDO `run_script` call to `guard-filedo-mcp-script`, and `run_program`, `run_chain` or `task` to `guard-filedo-mcp-program`, in the shape they read (merging any `additionalContext`); registered in [`.muse-plugin/plugin.json`](../.muse-plugin/plugin.json), never in `hooks.json` | the three rows below |
| [`agy-hook.cjs`](agy-hook.cjs) | `PreToolUse`, `PreInvocation`, `Stop` (Antigravity) | refuses, injects | the dispatcher the Antigravity plugin's `hooks.json` (templated at [`templates/agy-hooks.json`](../templates/agy-hooks.json), installed and checked by `tools/install-agy-hooks.ps1`) runs through its `hooks` link: runs a pure-Node `<messagesDir>/messages/` filename prefilter before delegating matching calls to `guard-agent-messages` (`pretool`) or `on-stop-agent-messages` (`preinvocation`, `stop`), chains tool guards (`guard-fire-and-forget`, `nudge-own-programs`, `guard-host-gui`, `guard-domain-scope`, `guard-rules-budget`, `guard-uncapped-read`, `guard-filedo-mcp-lease`, `guard-filedo-mcp-script`, `guard-filedo-mcp-program`; first deny wins, notices and `overwrite` merge), and injects matching area rules; never in `hooks.json` here | the rows below |
| [`guard-bash.ps1`](guard-bash.ps1) | `PreToolUse` (Bash) | refuses | five things that cannot work in Bash on Windows, one argument that corrupts silently, and a heredoc in a command over 7000 characters or with an unquoted body over 15 lines; a `find` with a relative or in-repository start path passes without `-maxdepth` | [GITHUB_INTERACTION.md](../rules/GITHUB_INTERACTION.md) section 6 |
| [`guard-host-gui.ps1`](guard-host-gui.ps1) | `PreToolUse` (Bash, PowerShell) | refuses | running GUI `--selftest` / `-SelfTest` or WPF/WinForms/SelfTest* test harnesses (including scratch `.ps1` scripts under `temp/`) directly on the host desktop outside `windows-stage.ps1`; also refuses running any `.ps1` whose code, or a library it dot-sources from its own folder, shows a window, captures the screen or injects input - a project's checked-in script, also behind `long-run.ps1 -- ..` - and a test run that selects `Kind=UiForm`, unless `# owner-word: <what the owner wrote>` (a `.ps1` call reaches the hook through [`prefilter-host-gui.sh`](prefilter-host-gui.sh), which reads the named scripts first; a program started without a `.ps1`, such as a plain `dotnet test` of a suite that shows windows, is not seen); a python `.py` or PowerShell `.ps1` self-test whose source names no GUI toolkit (and, for `.ps1`, starts no window program) passes, as does a flag inside a literal here-string that is only written to a file; also refuses a shutdown, restart, sleep, hibernation, sign-out or screen-off of this PC (`filedo power` without `--host`, `shutdown`, `Restart-Computer` and the like) unless the command ends with `# owner-word: <what the owner wrote>`; also refuses raw `adb shell` commands that raise volume, toggle mute, or mutate ring/alarm streams (`cmd media_session volume`, `media volume`, `input keyevent` 24/164, `settings put|delete system volume_music*`/`volume_ring*`/`volume_alarm*`) unless `# owner-word: <what the owner wrote>` (allows `--get`, `--stream 3 --set 0`, `--adj lower`, and `keyevent 25`); also refuses a direct Android emulator start, which takes no slot lease (`emulator` / `emulator.exe` with an AVD, also through `Start-Process`, a variable, a nested shell or a `temp/` script, `flutter emulators --launch`, `android emulator start`) and names the `android-device boot` verb, unless `# owner-word: <what the owner wrote>` (information queries such as `-list-avds` pass) | [TESTING_AND_QA.md](../rules/TESTING_AND_QA.md) section 4 |
| [`guard-fire-and-forget.ps1`](guard-fire-and-forget.ps1) | `PreToolUse` (Bash) | refuses | backgrounding a gate, a closure facade or a catalog mutator | [AI_USAGE.md](../rules/AI_USAGE.md) section 1 |
| [`prefilter-own-programs.sh`](prefilter-own-programs.sh) | `PreToolUse` (Bash, PowerShell) | refuses, warns | a bash shim in front of `nudge-own-programs.ps1`: holds the `case` pattern and starts the hook only on a match, so every other call passes without a PowerShell process. The pattern is a script file because as an inline command in `hooks.json` it was too long to pass on Windows, and every Bash and PowerShell call was refused; `smoke-prefilters.ps1` fails any registered command over 2000 characters | [AI_USAGE.md](../rules/AI_USAGE.md) section 3 |
| [`nudge-own-programs.ps1`](nudge-own-programs.ps1) | `PreToolUse` (Bash, PowerShell), behind [`prefilter-own-programs.sh`](prefilter-own-programs.sh) | refuses, warns | reminds on FileDO/CyrFlip/exchange families; in guard mode (default off; `.sza-profile.json` `ownProgramsGuard: true` or `SZA_OWN_PROGRAMS_GUARD=1`), refuses guarded FileDO families with matching `--depth`/`--type` flags (`find -name`/`-iname` without `-not`/`!`/`-o`/`-prune`/`-newer`/`-size`/`-path`/`-maxdepth 0`/`-mindepth`/non-`fd` `-type`/multi-root, `Get-ChildItem`/`gci` `-Recurse`, `-Filter`, or unfiltered size sums excluding `-Depth`/`-Exclude`/non-recursive `-Include`/multi-path/wildcard path, `du`, `dir /s` excluding `/a` switches other than `/a`, `/ad`, `/a-d`, `Get-WinEvent`, `Get-EventLog`, `wevtutil qe`, process details, a plain one-folder `ls`/`gci`, a read-replace-write script that writes back only literal replacements); a family or `guardRule` with `guardStage: "pilot"` refuses only when the nearest `.sza-profile.json` also sets `ownProgramsGuardPilot: true` and stays a reminder elsewhere; passes on exclusions, absent `filedo`, fallback signal, or off switch (`SZA_HOOKS_OFF=1`, `SZA_OWN_PROGRAMS_GUARD=0`, `SZA_NO_OWN_PROGRAMS_GUARD=1`) | [OWN_PROGRAMS_FIRST.md](../rules/OWN_PROGRAMS_FIRST.md) section 6 |
| [`guard-agent-model.ps1`](guard-agent-model.ps1) | `PreToolUse` (Agent, Workflow) | refuses, warns | refuses a subagent or workflow that would build a ticket on Opus or Fable; notes any other spawn that inherits such a session model; robot passes, forks, read-only and design spawns pass | [AI_USAGE.md](../rules/AI_USAGE.md) section 3 |
| [`guard-lock-release.ps1`](guard-lock-release.ps1) | `PreToolUse` (Bash, PowerShell) | refuses | a subagent's `exit-code-lock.ps1` / `withdraw-lock-ticket.ps1` call without `-Reason`, or ticket/device lease call (`ticket-lease`, `spec-preamble`, `spec-next-preflight -Claim`, `device-lease`, `windows-stage`, `windows-host`, `android-device`) without `-Holder` (or `SZA_TICKET_HOLDER` / `SZA_DEVICE_HOLDER`): subagents share the session id | CANONR-1471, CANONR-1472 |
| [`guard-uncapped-read.ps1`](guard-uncapped-read.ps1) | `PreToolUse` (Read) | rewrites | windows an uncapped read of a file over 500 lines, and says so | [AI_USAGE.md](../rules/AI_USAGE.md) sections 3 and 5 |
| [`prefilter-host-gui.sh`](prefilter-host-gui.sh) | `PreToolUse` (Bash, PowerShell) | refuses | a bash shim in front of `guard-host-gui.ps1` for a `.ps1` call its inline pattern does not name: reads the scripts the command names and their dot-sourced libraries, and starts the guard only when one holds a word of window work or the command changes the folder | [TESTING_AND_QA.md](../rules/TESTING_AND_QA.md) section 4 |
| [`prefilter-docs.sh`](prefilter-docs.sh) | `PreToolUse` (Edit, Write, Bash, PowerShell, FileDO `write_text`, `replace_text`) | refuses | a bash shim in front of `guard-docs.ps1`: starts it only when the payload names an entry of the project's `publishedDocs` block, so every other call passes without a PowerShell process | [AI_USAGE.md](../rules/AI_USAGE.md) section 3 |
| [`guard-docs.ps1`](guard-docs.ps1) | `PreToolUse` (Edit, Write, Bash, PowerShell, FileDO `write_text`, `replace_text`), behind [`prefilter-docs.sh`](prefilter-docs.sh) | refuses | refuses a change to published documentation, or a run of its picture scripts, before release preparation reaches `window-freeze`; only in a repository that names `publishedDocs` in its profile | `TASK-FLOW` section 57 item E |
| [`guard-domain-scope.ps1`](guard-domain-scope.ps1) | `PreToolUse` (Edit, Write, FileDO `write_text`, `replace_text`) | refuses | when `SZA_PASS_ALLOWED_DOMAINS` is non-empty, refuses edits outside the pass's allowed code domains (or shared-excluded paths without `Code`) using `Get-SzaPathScopeVerdict`, and appends a `domain-drift.jsonl` marker when `SZA_PASS_TICKET` is set; inert in ordinary sessions (bash pre-filter skips `pwsh`) | `TASK-FLOW` section 64 item E |
| [`guard-filedo-mcp-lease.ps1`](guard-filedo-mcp-lease.ps1) | `PreToolUse` (`mcp__filedo__*` mutating tools; `call_mcp_tool` via `agy-hook.cjs`; from `guard-filedo-mcp-program.ps1` for `run_program`, `run_chain` and chain steps) | refuses | refuses mutating remote `filedo` MCP calls (`host`, `to-host`, and `from-host` for `move`/`move_batch`; `power` with `host` except `status` and `wake`; skips read-only tools, local calls, `dry-run: true`, `undo` without `run-id`, and `android_packages` without `install`) when another live session or `owner-hold` holds the target resolved from `stage.json` (`leaseKey`) or `adb:<serial>` in `<portfolio root>\devices`, naming the holder and `device-lease.ps1`; read-only check with no sweep or heartbeat write, fails open on errors, respects `SZA_HOOKS_OFF=1`; a `power` call without `host` that changes this PC is refused and sent to the shell form with the owner's word | [TESTING_AND_QA.md](../rules/TESTING_AND_QA.md) section 4 |
| [`guard-filedo-mcp-script.ps1`](guard-filedo-mcp-script.ps1) | `PreToolUse` (`mcp__filedo__run_script`; `call_mcp_tool` via `agy-hook.cjs`; Muse Code via `muse-tool-call.ps1`) | refuses | `run_script` names an action, not a command: reads the approved entry (`HKLM\Software\FileDO\McpScripts\<action>`, read only), rebuilds the command FileDO starts and gives it to `guard-fire-and-forget` (with `background: true`), `guard-host-gui` and `guard-docs`; has no rule of its own; passes when the switch is off or the action is not listed, because FileDO refuses those | [OWN_PROGRAMS_FIRST.md](../rules/OWN_PROGRAMS_FIRST.md) section 5 |
| [`guard-filedo-mcp-program.ps1`](guard-filedo-mcp-program.ps1) | `PreToolUse` (`mcp__filedo__run_program`, `run_chain`, `task`; `call_mcp_tool` via `agy-hook.cjs`; Muse Code via `muse-tool-call.ps1`; a bash pre-filter starts `pwsh` for `task` only when the payload holds `"register"`) | refuses, warns | spells the call as a PowerShell command line (an `.exe` path by its leaf name), adds the inner command of a shell started as a program (`pwsh`/`powershell` `-Command`, `-EncodedCommand`, stdin; `cmd /c`, `/k`; `bash`/`sh` `-c`) and gives each to `guard-host-gui`, `guard-docs`, `nudge-own-programs`, `guard-lock-release` and, with `background: true`, `guard-fire-and-forget`; has no rule of its own. `run_chain`: each program step is judged the same way (a `{$ref}` argument reads `<ref>`), each `filedo` step goes to `guard-filedo-mcp-lease` with the chain's `host`; the first refusal refuses the call. `task register`: judged as a foreground command in `start-in`. A call with a `host` other than local runs only `guard-fire-and-forget` (with `background: true`) and `guard-filedo-mcp-lease`. Codex runs it with `-Codex` through the second managed entry of [`templates/codex-hooks.json`](../templates/codex-hooks.json) (a refusal is deny JSON, exit `0`) | [OWN_PROGRAMS_FIRST.md](../rules/OWN_PROGRAMS_FIRST.md) section 5 |
| [`guard-rules-budget.ps1`](guard-rules-budget.ps1) | `PreToolUse` (Edit, Write, FileDO `write_text`, `replace_text`) | refuses, warns | refuses growth of a rules file past its hard limit; warns over the budget of a rules file or a memory index | [AI_USAGE.md](../rules/AI_USAGE.md) sections 4 and 5 |
| [`prefilter-agent-messages.sh`](prefilter-agent-messages.sh) | `PreToolUse` (all tools), `Stop` | refuses, warns | pure-bash shim in front of `guard-agent-messages.ps1` (`pretool`) and `on-stop-agent-messages.ps1` (`stop`): exits `0` without spawning `pwsh` on escape hatches (`SZA_HOOKS_OFF`, `SZA_NO_AGENT_MESSAGES_HOOK`), missing/unconfigured `<messagesDir>`, or non-matching `<messagesDir>/messages` filenames; fails open (`exit 0`, propagating only `exit 2` in `pretool` mode) | `AGENT-MESSAGES` 0.1 |
| [`guard-agent-messages.ps1`](guard-agent-messages.ps1) | `PreToolUse` (all tools), behind [`prefilter-agent-messages.sh`](prefilter-agent-messages.sh) | refuses, warns | delivers `AGENT-MESSAGES` 0.1 signals via `hooks/lib/agent-messages.ps1`: shows `info`/`attention` once with sender and non-authority notice, refuses ordinary actions on active `stop`/`pause` (exit `2` for Claude/Muse; deny JSON for Antigravity; `hookSpecificOutput.permissionDecision="deny"` JSON with exit `0` under `-Codex`) while allowing clean-stop actions (read/confirm messages, release locks/leases, update ticket status, edit active ticket spec), writes atomic per-receiver `delivered` acks, and fails open | `AGENT-MESSAGES` 0.1 |
| [`on-stop-agent-messages.ps1`](on-stop-agent-messages.ps1) | `Stop`, behind [`prefilter-agent-messages.sh`](prefilter-agent-messages.sh) | refuses | delivers unread active `AGENT-MESSAGES` 0.1 signals once before turn end (`{"decision":"block","reason":"..."}`, always `exit 0`, silence = allow, atomic `delivered` ack prevents bounce-looping, fails open) | `AGENT-MESSAGES` 0.1 |
| [`on-user-prompt.ps1`](on-user-prompt.ps1) | `UserPromptSubmit` | warns, nudges | context size past the band; a micro-task reaching for the full pipeline | [AI_USAGE.md](../rules/AI_USAGE.md) sections 3 and 5 |

Why the inventory is a rule and not tidiness: **a hook is invisible by construction.** It fires inside a
tool call nobody is reading, so an undocumented one is indistinguishable from a bug in the tool - and a
*removed* one is indistinguishable from a rule that was never enforced. A hook file sitting on disk that
is registered nowhere is the mild case: an advisory, not a failure, because dead weight is not a
documentation gap.

## The verdict vocabulary

Seven verbs, so a reader can tell at a glance what a hook will do to them. Six of them came from the
reference inventory; **injects** is the canon's own addition, because it ships a hook whose entire verdict
is "here is context you did not ask for", which none of the other six describes.

| Verb | Event shape | What the caller experiences |
| --- | --- | --- |
| refuses | `PreToolUse` | the call does not happen; `exit 2` and the reason on stderr |
| rewrites | `PreToolUse` | the call happens with corrected input, plus a notice saying what changed |
| injects | `SessionStart` | context arrives that was never requested |
| observes | `PostToolUse` | the result stands; context may be attached to it |
| warns | any advisory event | a message, no verdict |
| nudges | `UserPromptSubmit` | a suggestion aimed at the next decision, not at this call |
| arms | `SessionStart` | nothing visible; a marker is set that a companion gate reads |

## Contracts

- **Refusing** returns `exit 2` to block and `exit 0` to allow, and **fails open** on any parse, path or
  IO error - a schema change must never make a tool unusable.
- **Rewriting beats refusing wherever the correct input is knowable.** The preference order is: correct
  the input; refuse only where no correct input exists. A block cannot fix and retry - it can only cost
  the caller a round trip and hope they choose better. Measured: the blocking predecessor of
  `guard-uncapped-read` fired **381 times in one week** and **31.8% of those blocks were answered by
  re-issuing the same read with an explicit limit of 1500+** - the whole file anyway. No context saved, a
  turn spent. Three mechanics, each easy to get wrong:
  - `updatedInput` is honoured only alongside `permissionDecision: "allow"`, and must be a **complete**
    replacement of the tool input - a partial object drops the fields it omits.
  - `additionalContext` reaches the model; a `permissionDecisionReason` does not. The notice travels in
    the former or it is not read.
  - a rewriting hook must **fail open harder** than a blocking one: when it errs it corrupts what the
    model reads, rather than merely gating a call. Attach the notice only when it carries information -
    a notice on a call that was not actually changed is noise, and noise is what gets a hook turned off.
- **Observing** is a `PostToolUse` shape and cannot change the result the model sees - it can only attach
  context. That constraint is what makes the shape safe, and it is worth stating because the natural
  assumption is the opposite. The design rule that comes with it: **an observing hook must be built so
  that being wrong is structurally impossible**, not merely unlikely. The reference instance speaks only
  when it holds a counter-example in hand - a scoped search returned nothing, so it silently re-ran the
  search unscoped and spoke only because the wider run found something. If the wider run also finds
  nothing it stays silent and the original verdict stands. Nobody audits a hook that is merely usually
  right.
- **`PostToolUse` never fires on a failed tool call**, and the Bash `tool_response` carries no exit code -
  so an observing hook cannot count failures. Observe them from a `Stop` hook that reads the session's
  `transcript_path`, where the failed calls and their error flags are recorded.
- **Arming** is a `SessionStart` shape that resets a marker so a companion pre-tool gate starts each
  session requiring one fresh action before it stands down. Trivial mechanically, worth naming because it
  is how a gate becomes "once per session" rather than "always" or "never" - and because the pair breaks
  silently if one half moves. Always `exit 0`: a session start is never worth blocking.
- **Refusing a turn** is the one shape that guards neither a call nor a prompt. On the `Stop` event, a hook
  may refuse to let the agent finish and say what to do instead. Everything else in this file answers
  "may this call proceed"; this answers "may you consider yourself done" - the one decision an agent
  otherwise makes entirely alone. The canon now ships [`on-stop-agent-messages.ps1`](on-stop-agent-messages.ps1)
  (behind [`prefilter-agent-messages.sh`](prefilter-agent-messages.sh)) on `Stop` to deliver unread
  `AGENT-MESSAGES` 0.1 signals once before turn end (always `exit 0`, silence means allow, atomic `delivered`
  ack prevents bounce-looping, fails open). Autonomous-loop `Stop` hooks remain project surface (paired with
  a specific autonomous-loop command) and follow the contract recorded here:
  - **exit 0 always**; the verdict travels in stdout JSON. A session must never fail to end because a
    hook errored.
  - **Silence means allow.** Every allow-path writes nothing at all.
  - **Every allow-path is a liveness question**: no marker exists; the marker belongs to another session
    and has gone stale past a ceiling; a background waiter is genuinely in flight and its completion is
    the wake signal; or the operator disarmed it.
  - **Escalate on repeated bouncing.** A refusal that repeats identically is a loop, and the agent did not
    understand the first one - so the message escalates from "resume" to a specific named next action.
  - **Only an explicit operator action ends it.** The harness's own "the stop hook already fired" signal
    is deliberately ignored, because continuing is the hook's entire purpose.
  - The sanctioned way to be idle is to **launch a background waiter and then end the turn**; the hook
    recognises that marker and steps aside. Without such a path, a turn-refusing hook is a trap.
- **Every escape hatch is unconditional.** `guard-uncapped-read` never touches a Read carrying an explicit
  `limit` or `offset`, however large, because auditing an implementation end to end is legitimate work.

## Harness facts a hook design depends on

Established by probe; read the vendor's hooks and memory docs page before designing a context change on
top of any of them.

- **`.claude/rules/*.md` with `paths:` frontmatter is injected only when a matching file is read.**
  Unscoped rule files and `@import` lines load at launch and are billed on every turn. New rule prose goes
  path-scoped unless every session needs it.
- **A subagent without a `tools:` allowlist inherits every MCP server**, and a "do not use tool X" line in
  its prompt is not enforcement. A measured with-versus-without comparison runs a headless child with
  `--disallowedTools`, never two prompted subagents.

## Candidate hooks - not shipped

- **A verdict piped into a filter.** A gate, test, lock or lease call followed by `| tail`, `| head` or
  `| grep`, or judged by a trailing `; echo $?`, reports the filter's exit code, not its own - a refused
  lock or a red gate reads green. A `PreToolUse` (Bash) refusal could catch the shape when the head of a
  pipeline names a known verdict-bearing script; the remedy it names is to redirect to a file, then read
  the exit code and require the positive verdict string (`acquired`, `PASS`) before acting. Not shipped
  until the pre-filter is proven against the real corpus at a near-zero false-positive rate.

## Two scopes, on purpose

The rules gate measures the invariants output in UTF-8 against a 7,435-byte budget, over the shipped adopter
template. It also holds both outputs under 9,000 characters, the type memory one over the user's real memory with
every type matched: the CLI keeps only a preview of a hook text past 10,000 characters.

**`session-start.ps1` is self-limiting.** It fires only in a repo carrying an `.sza-canon.json` stamp, so
an unrelated project never pays for the injection. Beside it, in an output of its own, comes the **type memory** of the
user - the index of each `~/.claude/memory/types/<tag>/` whose `type.json` matches the stamp's overlay, channels,
site kind or role ([tools/memory/README.md](../tools/memory/README.md)). The global memory index does not ride here: it
reaches every session, adopter or not, through an import in the user's own `CLAUDE.md`.

**The guards and the advisories are not.** Each enforces a property of the operating system or of the
harness, not of a project's conventions: an orphaned `find.exe` floods handles on any Windows checkout, a
`.ps1` and a `Verb-Noun` cmdlet are unrunnable by any Bash, an uncapped read is billed by the harness,
context grows the same way in every repo. Gating them on adoption would leave the failure live in exactly
the repos that have not adopted yet.

## What guard-bash lets through

Some of its checks judge more than a name, so their allow side is written down:

- **`find`.** A disk-wide root (`/`, `~`, a drive root, `/c/`, `//host`) is refused with or without
  `-maxdepth`. Without `-maxdepth` the call also needs a start path, and every start path has to be relative
  or under the git root of the call's working directory. A variable, `~/..`, the home folder, or a path that
  leaves the repository still needs `-maxdepth`. By name, a start path under a registered repository
  (`repos.json`, the canon checkout among them) or under the plugin cache passes too.
- **Heredoc.** A quoted delimiter passes while the whole command is 7000 characters or less; an unquoted one
  also needs a body of 15 lines or less, because the shell expands it.
- **`python`, `python3`, `node`, `npm`, `npx`.** Every command head of a chain is judged. A script of that name in
  `~/bin` is read first and its `exec` target must resolve; with no such script the hook asks its own
  `PATH`, which can be longer than the one the Bash tool sees - a shim in `~/bin` is what makes the answer
  exact. On Windows, pair every extensionless `~/bin/<name>` Bash shim with a sibling `~/bin/<name>.cmd`
  wrapper (`@py -3 %*` for Python), because Git Bash prepends `~/bin` to `PATH` and a child `pwsh`
  otherwise resolves the bare name to the extensionless script and opens Windows "Select an app".

## Cost

A hook wired to a frequent tool must **pre-filter in the harness's own shell first**
([AI_USAGE.md](../rules/AI_USAGE.md) section 3). Starting PowerShell costs 170-250 ms on Windows, so all
three `PreToolUse` registrations sit behind a `case` test in bash and spawn `pwsh` only on a payload that
could possibly trip them - on the reference corpus that skipped ~89% of the spawns and changed no verdict.
**The pre-filter may only skip calls the real check would have allowed**; the scripts stay authoritative.
`guard-agent-model`,
`guard-filedo-mcp-script` and `guard-filedo-mcp-program` have no pre-filter: a spawn, a script start or a program
start through FileDO is rare beside the shell calls, and the program may be named or encoded in ways a `case`
pattern cannot see.
`guard-fire-and-forget` is the cheapest of them by construction: its pre-filter tests for the literal
`"run_in_background":true` field, so it never spawns on an ordinary foreground call, which is nearly all
of them. It stays a separate registration because that pre-filter fires on a disjoint payload.

The same rule is why the seven Bash checks live in **one** script. A registration per check on one event
would pay the interpreter start once per check for a single command, and most of them need the same
quote-aware segmentation, so separate scripts would also have carried copies of that parse. That is the
canon's own "batch the fast gates into one process"
([DEVELOPMENT.md](../rules/DEVELOPMENT.md) section 15) applied to its own hooks -
`on-user-prompt.ps1` carries **both** prompt-submit advisories for the identical reason.

## Muse Code

Muse Code cannot run `hooks.json`: its Windows host does not run a command through Git Bash, so
`${CLAUDE_PLUGIN_ROOT}` stays unexpanded and every hook fails (verified 2026-12-19, Muse Code 1.5.1). It reads
[`.muse-plugin/plugin.json`](../.muse-plugin/plugin.json) instead, which it prefers over the Claude manifest:

- a hook command is an argument vector with a path relative to the plugin root; no shell is involved;
- there is no `matcher`, so `muse-tool-call.ps1` is the only tool-call hook and filters by tool name itself;
- the hook input looks like Claude's, with Muse's tool names and field names (`edit_file {path, find, replace}`);
- `guard-uncapped-read`, `guard-bash` and `guard-fire-and-forget` are not registered: `read_file` windows a read
  by itself, and there is no Git Bash tool;
- a hook's stdout above 16384 bytes is discarded whole, so the global memory index has a hook of its own and
  `session-start.ps1` names the type memory folder instead of quoting it when the output would pass the ceiling;
- the installed hooks run only after the owner approves them: `muse plugins approve sza`. A changed script keeps
  its approval; a hook an update **adds** (including `agent-messages-stop` on `Stop` -> `hooks/on-stop-agent-messages.ps1`) waits for a new one;
- `session.jsonl` records no `UserPromptSubmit` run: judge that hook by what reached the model.

## Codex

Codex (`codex-cli 0.171.0`, `hooks: stable: true`) reads `~/.codex/hooks.json` (or `$CODEX_HOME/hooks.json`)
rather than the Claude plugin manifest. [`templates/codex-hooks.json`](../templates/codex-hooks.json) is
rendered and merged non-destructively by `tools/install-codex-hooks.ps1` (preserving unrelated user events
and entries; never editing `config.toml`):

- on Windows, Codex wraps hook commands in `pwsh -NoProfile -Command "<command>"`, which collapses an
  external child's exit code `2` so it does **not** block `PreToolUse` (verified live on `codex-cli 0.171.0`,
  2026-12-29). The template therefore uses `commandWindows` to run `& '<hooksDir>/guard-agent-messages.ps1' -Codex`
  inside Codex's already-spawned `pwsh`, emitting `hookSpecificOutput.permissionDecision = "deny"` JSON with
  exit `0` (verified to block tool execution before launch);
- `Stop` invokes `on-stop-agent-messages.ps1`, emitting `{"decision":"block","reason":"..."}` with exit `0`
  once per unread message (idempotent `delivered` ack prevents bounce-looping);
- the second `PreToolUse` entry, matcher `^mcp__filedo__(run_program|run_chain|task)$`, runs
  `guard-filedo-mcp-program.ps1 -Codex`. Codex shows MCP calls to hooks, also those made from its code-mode `exec`
  tool: `tool_name` is `mcp__filedo__<function>`, `tool_input` the function's arguments, the matcher applies and a
  `deny` blocks the call (verified on `codex-cli 0.171.0`, 2026-12-30, against a local stub model provider);
- newly installed or modified hooks are skipped until trusted interactively via `/hooks` in Codex (or
  `--dangerously-bypass-hook-trust` for headless automation; project-local `.codex/hooks.json` also requires
  project trust);
- when Codex hooks are untrusted or disabled, the `filedo:FILEDO-1914` MCP answer-note remains the fallback
  coordination channel. Codex starts its MCP servers without the pass's own variables, so FileDO knows the caller only
  when the server's `env_vars` name them: the queue runner adds `--config mcp_servers.filedo.env_vars=[..]` to a Codex
  launch (`Add-PassCodexMessageIdentity` in `tools/harness/batch/_pass-bookkeeping.ps1`; verified live 2026-12-30).

## Live check of the message channel

`tools/agent-messages-live-check.ps1` sends `info`, `pause` and `stop` to real Claude Code, Codex and Antigravity
passes and judges by the disk: delivered, confirmed, and the marker file written only for `info`. It spends model
quota, so it belongs to no tier. Run it after a change of these hooks, of the message rule in
`templates/agent-rules.md`, or of a runtime's hook support.

## Testing them

```powershell
pwsh -NoProfile -File hooks/tests/smoke-hooks.ps1        # 76 cases, exit 0 required
pwsh -NoProfile -File hooks/tests/smoke-prefilters.ps1   # 33 cases, exit 0 required
pwsh -NoProfile -File tools/tests/muse-plugin.tests.ps1   # the Muse Code package, exit 0 required
```

Every refusal is smoked **from both sides** - payloads it must refuse and payloads it must allow -
because a guard that over-blocks gets turned off, and then nothing is enforced. The allow cases are the
load-bearing ones. The advisories and the rewriter are asserted on their *output*, not their exit code:
they always exit 0, so an exit check alone cannot tell "fired" from "stayed silent".

**The second suite is not optional, and it is the one most projects are missing.** It asserts the
registered **pre-filter**, recovered out of `hooks.json` and run under Git Bash - not the hook. The
regression it exists for: a pattern `*[A-Z]-[A-Z]*`, meant to catch `Verb-Noun` cmdlets, matched no real
cmdlet at all, because in `Select-Object` the character before the hyphen is lowercase. The hook was
correct and simply never ran, which looks exactly like a hook that was never needed. Test under **Git
Bash specifically**: a `bash` on `PATH` may be WSL, which is a different shell and proves nothing about
the live registration.

## Turning one off

```powershell
$env:SZA_HOOKS_OFF = '1'          # every hook in this folder steps aside
$env:SZA_NO_AGENT_MESSAGES_HOOK = '1' # skip AGENT-MESSAGES 0.1 delivery hooks while keeping other guards active
$env:SZA_NO_CONTEXT_WARN = '1'    # keep the rung nudge, drop the context warning
$env:SZA_NO_RUNG_NUDGE = '1'      # keep the context warning, drop the rung nudge
$env:SZA_NO_OWN_PROGRAMS_NUDGE = '1'  # silence the FileDO / CyrFlip own-programs reminder (keeps an active guard)
$env:SZA_OWN_PROGRAMS_GUARD = '1'     # enable guard mode globally ('0'/'off'/'false' turns it off everywhere, over .sza-profile.json)
$env:SZA_NO_OWN_PROGRAMS_GUARD = '1'  # disable guard mode everywhere (wins over .sza-profile.json and SZA_OWN_PROGRAMS_GUARD=1)
$env:SZA_OWN_PROGRAMS_FALLBACK = 'refused'  # no-command|refused|not-running (or add '# filedo: <reason>' to the command)
$env:SZA_ALLOW_HOST_GUI = '1'         # allow a host GUI selftest/harness check (owner's explicit word only; not the power or adb-volume checks)
```

A program that is already running keeps its old environment, and so does every agent it starts. Only the two
guard switches (`SZA_OWN_PROGRAMS_GUARD`, `SZA_NO_OWN_PROGRAMS_GUARD`) reach such a session: the hook reads the
User-scope value when the process has none. Set any other switch where the agent program takes its own environment
from (for Claude Code, `env` in `~/.claude/settings.json`). Prove a rollout with a new session whose parent
environment does not carry the variable.

## If you already wired these by hand

These hooks previously lived in a machine-local `~/.claude/settings.json` and in one project's
`.claude/settings.json`. **Remove those registrations when the plugin is enabled** - two registrations of
the same guard fire it twice, paying the interpreter startup twice and printing the block message twice.
The plugin copy is the one to keep: it travels to every machine and every repo with the plugin, which is
the whole point.

**Verify the installed plugin cache, not the marketplace clone.** Until the *installed* cache carries a
given script, a hand-wired registration is the only thing making that guard live, and removing it
"because the plugin has it now" **silently disarms it** - which looks exactly like a guard that was never
needed. This repo publishes the plugin, so it is the one place that can warn about the window between
"the clone has it" and "my cache has it".

Two names moved in the same pass that added the cmdlet, interpreter and slash-argument checks:
`guard-find-command.ps1` and `guard-ps1-in-bash.ps1` are **gone**, absorbed into `guard-bash.ps1`. A
hand-wired registration still pointing at either path is now a dead registration - it fails silently,
which is the exact failure this section is about.
