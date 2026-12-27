# CLAUDE.md - sza-unified-rules (the canon and its plugin)

Agent rules for working **on** the canon. Canon content lives in [rules/](rules/README.md) and is not restated here.

## What this repo is

The canonical home of the SZA conventions, shipped as a Claude Code plugin so rules arrive as auto-discovered skills rather than local-path docs (see [README.md](README.md)).

**Consumption model: this repo IS the source** - neither *reference* nor *mirror* ([rules/README.md](rules/README.md)). Fixes land here.

## Read before touching

Detail lives in `.claude/rules/`. Claude Code loads matching files automatically; every other agent opens them by hand first.

| Before you touch or do this | Read |
| --- | --- |
| a test suite, a gate, the tier registry, `check-compliance.ps1` | [tests-and-gates.md](.claude/rules/tests-and-gates.md) |
| `deploy.ps1`, the version pair, the release ledger, the plugin update, what ships | [deploy.md](.claude/rules/deploy.md) |
| the stamp, the profile, digest coverage, the contracts this repo owns, `docs/contracts/` | [contracts.md](.claude/rules/contracts.md) |
| `tools/harness/`, `pq`, the forwarder and root launchers, `templates/` | [harness.md](.claude/rules/harness.md) |
| a rule doc, a skill, `.claude-plugin/`, `AGENTS.md`, `memory/` | [canon-content.md](.claude/rules/canon-content.md) |

## Commands

PowerShell 7 plus one Python checker, run from the repo root:

```powershell
pwsh -NoProfile -File tools/check-rules.ps1               # canon text + skill frontmatter; deploy blocker
pwsh -NoProfile -File tools/check-contracts.ps1           # contracts catalog (SZA_CONTRACTS_ROOT or default)
pwsh -NoProfile -File tools/consolidate-prep.ps1          # read-only consolidation summary (-Acquire takes lock + snapshot)
pwsh -NoProfile -File tools/consolidate-close.ps1 -ManifestPath <json>  # close consolidation (-Deploy runs deploy.ps1)
python tools/docs/check-documents.py                      # both documentation corpora; writes nothing
pwsh -NoProfile -File tools/harness/assert-portable.ps1   # no project value inside a shipped harness script
pwsh -NoProfile -File tools/tests/<name>.tests.ps1        # one suite
pwsh -NoProfile -File tools/pqshell-compile-check.ps1     # compile gate of both PQShell apps (commands.compileCheck)
pwsh -NoProfile -File tools/tests/run-tier.ps1 -List      # every gate and suite: tier, seconds, date
python tools/tests/documentation.tests.py                 # negative fixtures of check-documents
pwsh -NoProfile -File hooks/tests/smoke-hooks.ps1         # hook verdicts - after a hook change
pwsh -NoProfile -File hooks/tests/smoke-prefilters.ps1    # hooks.json pre-filters, under Git Bash
pwsh -File deploy.ps1 -DryRun                             # gates + what would be committed and bumped
```

- **`deploy.ps1` without `-DryRun` is the owner's tool.** It stages all changes (`git add -A`), commits, and pushes; agents run it only when asked. A new untracked root file/folder stops it (`-AllowNew` admits one meant to ship).

## Working here

- **Gate before committing under `rules/` or `skills/`:** `pwsh -NoProfile -File tools/check-rules.ps1` (exit 0).
- **Check tiers (<= 5 s on ordinary edits, [TESTING_AND_QA.md](rules/TESTING_AND_QA.md) §2):** [tools/tests/tiers.json](tools/tests/tiers.json) is the sole tier registry (`run-tier.ps1 -List`). `-Tier fast` totals over 5 s, so after an edit run only the fast `-Suite <name>` rows covering what changed plus direct calls. Release or unmeasured suites run only when named by the owner or ticket (`-Suite <name> -Measure`). Keep timings and case counts out of this file; report uncovered changes instead of running slow checks.
- **Shared contracts catalog (`P:\Contracts`):** cite contracts everywhere else by **id and section** (`FDSEC-FORMAT.md section 8`, `OCR-OVERLAY rule 4`), never by link; `check-compliance.ps1` enforces this outside `canon-home`. Contract changes (including `.sza-canon.json`, `.sza-profile.json`, the three agent-rules filenames, or digest coverage) start in the catalog, validate with `tools/check-contracts.ps1` (exit 0), and use the standing pre/post git snapshots in [.claude/rules/contracts.md](.claude/rules/contracts.md).
- **Only a `deploy.ps1` version bump delivers changes** under `rules/`, `skills/`, `tools/`, or `hooks/` to consumer plugin caches. Never hand-edit `CANON_VERSION` or `.claude-plugin/plugin.json` `version`.
- **`rules/contrib/<project>.md`** is edited in place (`rules/contrib/history/` is frozen). A project session may edit only its own facts record here; other canon changes are filed via `spec-draft.ps1 -Project canon`.

## How the pieces fit

- `rules/`, `skills/`, `hooks/`, and `tools/` ship in the plugin; consumers run them from the plugin cache, except `pq` and its robot passes, which run `tools/harness/` directly from this checkout.
- **`tools/harness.ps1` and `r1`-`r3`, `rs`, `rw`, `rm` resolve the newest installed plugin cache, not this tree.** Exercise local harness edits directly under `tools/harness/` or with one-command `SZA_HARNESS_ROOT` (never set it in the user env, or a folder without `.sza-profile.json` will treat this repo as its root). Harness scripts carry no project path, prefix, or vocabulary (`assert-portable.ps1`).
- **Two documentation corpora ([docs/DOCUMENTATION.md](docs/DOCUMENTATION.md)):** the published corpus (`docs/document-corpus.json`, `docs/DOCUMENT_REGISTRY.jsonl`, including this file) is checked by `check-documents.py`; local `dev/` is gitignored. After adding a doc, run `check-documents.py --register --render` to update `docs/DOCS_MAP.md`.

## Layout facts

- **`.gitignore` separates local files from the shipped payload:** `PLAN/`, `temp/`, `dev/` registry files, `PQ *.lnk`, `/.sza-profile.json`, `.vscode/`, `rules/contrib/history/`, `docs/PROGRESS_CONTRACT-*.md`, `EXPERIENCE_MAP.md`, and `memory/MEMORY.md`.

## Language

- Russian trigger phrases inside skill `description` frontmatter are matcher data, not prose.
