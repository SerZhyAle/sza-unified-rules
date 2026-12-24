---
name: lab-run
description: 'Run a cross-device lab scenario: lease nodes, record steps, measure, novice-lexicon scan, file findings. Triggers: exchange lab, «запусти сценарий лабы», «прогони сценарий».'
disable-model-invocation: true
---

# Lab run - execute one cross-device scenario, measure, and file findings

Run one scenario from a scenario catalog (`schema: fms-exchange-lab-scenarios/1`) across its leased nodes, write every
step's record to the local run folder the moment it finishes, measure what the novice person meets, scan every captured
screen with the novice lexicon, and file each finding as a ticket in the project that owns it.

Canon: [TESTING_AND_QA.md](../../rules/TESTING_AND_QA.md) §2 (standing named runs) and §4 (device leases),
[CONTRACTS.md](../../rules/CONTRACTS.md), [AI_USAGE.md](../../rules/AI_USAGE.md).

## Standing-run rule and guard rails

- **Start only on the owner's word.** A lab run is a standing named run ([TESTING_AND_QA.md](../../rules/TESTING_AND_QA.md) §2):
  when the owner asks for it, it may build `.debug` or local builds and run as long as the scenario takes; never start
  one from a schedule, hook, push, or ordinary ticket edit, and never run more than one scenario session at a time on the
  same leased nodes.
- **Build side of the billable wall only.** A lab run never triggers a release, `v*` tag, store upload, or winget change.
- **Lab accounts and lab folders only.** Use only `lab-*` exchange accounts (`lab-main`, `lab-guest`, `lab-spare`);
  never touch the owner's exchange account `sza`, Play builds, or existing shares/folders outside each node's
  `labFolder`. For Google Drive scenarios, use the Google account named in the project's lab records - the owner's own
  account included when a dated owner decision says so - under three limits whenever that account is not disposable:
  (1) never fill its storage, (2) delete only packets and files that the lab created, and (3) run any step that
  revokes access or signs out only while the owner is present.
- **No inline product edits.** The lab only drives, observes, and measures. Record defects and UX/contract findings in the
  run folder and file them as tickets in the owning project (or proposals in the contracts catalog).
- **Screenshots and UI dumps stay local.** Keep captures inside `<lab>\runs\` and cite their local folder path; never
  commit or publish unredacted screenshots.

## Step 0 - Resolve roots and inputs

Resolve the plugin root (`<root>`) the same way as [spec-all](../spec-all/SKILL.md) Step 0, and locate:

- **Lab root (`<lab>`):** `-LabRoot`, else `FMS_EXCHANGE_LAB` (process then user), else `%LOCALAPPDATA%\SZA\ExchangeLab`.
- **Node map:** `<lab>\nodes.json` (addresses, credentials via `secretFile`, `adbSerial`, `avd`, `repos` map).
- **Lab tooling:** the repository hosting the scenario catalog (for example `tools/exchange-lab/` with `scenarios/F*.json`,
  `lexicon/novice-words.json`, `Test-NoviceWords.ps1`, `New-LabContent.ps1`).
- **The contract of both:** `TEST-LAB-EXCHANGE` (contracts catalog) - what a scenario id means, how a run of it is cited, how
  the two lexicon tiers are judged. A change to a scenario or a word is the owner's edit or a proposal there, never a
  local copy.

## Step 1 - Load one scenario

Pick the requested scenario id (`F##-##`) and read:

- `wish`, `worlds` (`a` invited, `c` Drive only, `b` home server), and `preconditions`;
- `roles` -> which `program` runs on which `nodes`;
- `content` -> generate or verify deterministic seed inputs before driving (`New-LabContent.ps1`);
- `steps` (`by`, `via`: `novice` | `remote` | `outer` | `observer`, `do`, `observe`);
- `decide`, `measures`, `failures`, `proves`, `gaps`, `owners`.

Verify every precondition and build/version requirement before touching a target.

## Step 2 - Lease every required node atomically

Resolve the node ids needed by `roles` (and any browser profile if used) and claim them before the first touch via
[device-lease](../device-lease/SKILL.md):

```powershell
pwsh -NoProfile -File "<root>/tools/harness/devices/device-lease.ps1" -Verb Claim -NodeMap "<lab>\nodes.json" -Node <id1,id2,...> -Reason "<scenario-id> lab run"
```

Pass `-Id browser:<profile>` as well if a browser profile is not listed in `nodes.json`.

- **Exit 0:** all requested nodes are yours. Proceed.
- **Exit 3:** a live sibling holds at least one target. Report the holder (`project`, `reason`, `seen`) and **stop** -
  never wait, poll, delete a foreign lease, or touch the target.
- **Long scenarios:** re-run the same `Claim` call between phases or worlds so heartbeats stay fresh and no lease expires.

## Step 3 - Open the run folder and write `meta.json`

Create `<lab>\runs\<yyyyMMdd-HHmmss>-<scenario-id>\` and write `meta.json` **before executing step 1**. Record the
scenario id, worlds selected, timestamp, session id, leased keys, and the `TEST-LAB` equipment names plus observed
software versions/build kinds on every participating node. See [references/record-shapes.md](references/record-shapes.md)
for every JSON shape.

## Step 4 - Execute steps and persist each record immediately

Run `steps` in order, then any applicable `failures` cases across the scenario's `worlds`:

- **`via: novice` / `remote`:** drive through the inner exchange layer (`REMOTE-CONTROL` verbs or `device *` verbs) or
  the outer UI driver (`adb`, UI Automation, Chrome DevTools), counting actions, screens, and questions asked. A
  `remote` step asks the verb with `fms-agent run <node> "<verb>" --args <json> --json` (or the Share Manager's own
  `--device` verbs), never `ssh` into the node; a refused, missing or truncated verb is a finding filed under the
  error loop of `OWN_PROGRAMS_FIRST.md` §8 (fms-lite / fms-web ticket or contract proposal), not worked around.
- **`via: outer` / `observer`:** inspect logs, server state, Drive folders, or metrics without altering the novice path.
- **Write `step-NN.json` the moment the step completes**, before starting the next step, so an interrupted or aborted run
  keeps all prior evidence intact.
- **Capture and scan every novice-visible screen:** save the Android UI dump / Windows UI Automation tree / browser DOM
  or visible text into the run folder and scan it in its **displayed UI language** using the novice lexicon
  (`Test-NoviceWords.ps1 -Live <capture> -Language <code>`):
  - any `hard`-tier hit on the happy path is a finding against the product that showed it;
  - `soft`-tier hits are counted per scenario/product;
  - contract-prescribed allowed units (such as `DEVICE-EXCHANGE` BN/ED destination line, EW fingerprint question, DE
    honest text) are scored as one unit, not flagged word by word.

## Step 5 - Collect measures and write the verdict

Record every item listed in `measures` (`actions`, `screens`, `questions`, `tech-words`, `wait`, `latency`, `bytes`,
`battery`, `failure-words`, `storage`), evaluate every `decide` bullet and `failures` expectation, and write:

- `lexicon-hits.json` (summary of hard findings and soft counts per screen/product/language);
- `verdict.json` and `summary.md` using `CHECK-VERDICT` (`PASS`, `FAIL`, or `COULD NOT VERIFY`), citing the `TEST-LAB`
  equipment names, observed versions/builds, `proves` items covered, and an explicit **not-covered** list.

## Step 6 - File every finding as a ticket

For each product defect, UI/UX friction point, failed failure-message expectation, or happy-path hard-tier lexicon hit:

1. Check for an existing open ticket with `spec_catalog/search.ps1` or `spec-draft.ps1 -DedupQuery "<scenario-id> <symptom>"`.
2. File one `Draft` ticket in the owning project (using [spec-draft](../spec-draft/SKILL.md) / `spec-draft.ps1`) naming
   the scenario id, world, `TEST-LAB` equipment, observed vs expected behaviour, and the local `<lab>\runs\<stamp>-<id>`
   evidence path.
3. For a shared contract gap or UX rule amendment, file a proposal in the contracts catalog or a ticket in `canon`
   (`-Project canon`) instead of editing product code.
4. Record every filed ticket id in `findings.json` inside the run folder.
5. For any FileDO or own-program CLI error, exit-code/JSON mismatch, path/quoting trap, or missing flag hit
   during the lab run, log the exact command and output in `~/.claude/memory/own-programs-gaps.md` and file a
   concrete FileDO `Draft` ticket (`spec-draft.ps1 -Project filedo`,
   [OWN_PROGRAMS_FIRST.md](../../rules/OWN_PROGRAMS_FIRST.md) §4).

## Step 7 - Restore state and release all leases

On **both** the success path and the failure path:

1. Restore every target to its prior state (close test screens, clean temporary lab shares/files/accounts created by the
   run, restore font/density/locale/permissions).
2. Release all leases held by this session; that also shuts down their emulators and puts their stage VMs to sleep:

```powershell
pwsh -NoProfile -File "<root>/tools/harness/devices/device-lease.ps1" -Verb Release -All
```
