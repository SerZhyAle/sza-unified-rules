# REPO-LAYOUT - pointer

| Field | Value |
| --- | --- |
| Contract | `REPO-LAYOUT` |
| Version | 0.14, draft |
| Home | the shared contracts catalog, domain `rule-adoption/` (the path is in [CLAUDE.md](../../CLAUDE.md)) |
| Role | **producer and consumer**: this repo states the shape in [rules/REPOSITORY_LAYOUT.md](../../rules/REPOSITORY_LAYOUT.md) and its gate is what addresses the names |

## What this repo must do to stay conformant

- The contract binds the names a **program** addresses (rules 1-7: the three agent-rules filenames,
  `dev/contracts/<ID>.md` or legacy `docs/contracts/<ID>.md` as pointers, the uppercase type prefixes,
  `README.md` and `LICENSE` at the root, and the ledger sitting where the stamp says), the public-vs-local
  boundary (rule 8, extended in 0.13), and the unified skeleton, secrets vault, temp lifecycle, and rare
  exemptions (rules 9-12, added in 0.13).
- **Public vs local boundary and unified skeleton (rules 8-12, 0.13):** in public repositories (`role` other than
  `canon-home` and `internal`), root agent rules, `.vscode/`, agent config/memory, workflow trees, collected build
  results (`dist/`, `artifacts/`, `packages/`, `exe_to_download/`, `stage/`), stray scratch (`tmp/`, `.scratchpad/`,
  `release-verdicts/`), store marketing/screenshots (`publishing/store/`, `store_assets/`, `publishing/play/listing/`,
  `extension/store/`), and portfolio/harness glue (`.sza-canon.json`, `.sza-profile.json`, `dev/contracts/` or
  `docs/contracts/`, `dev/DOCUMENT_REGISTRY.jsonl` or `docs/DOCUMENT_REGISTRY.jsonl`, `dev/releases/` or
  `docs/releases/`, `r0..rw.*`, `scripts/harness.ps1` or `tools/harness.ps1`) stay local and gitignored;
  buildable channel manifests (`publishing/winget/`, `publishing/msix/`, `publishing/installer/`) stay tracked, and so
  does the committed UI kit feed `packages/uikit/*.nupkg` of a `Sza.UiKit` consumer (0.14).
  `tools/check-compliance.ps1` enforces `SZA-LAY07` (tracked local classes) and `SZA-LAY08` (legacy structural folders)
  and reads pointers from `dev/contracts/` or `docs/contracts/` on disk (`tools/tests/public-repo-contents.tests.ps1`).
  `tools/harness/temp/clean-temp.ps1` implements the 7/30/90 `temp/` archive-compress-delete lifecycle (`tools/tests/temp-clean.tests.ps1`).
  As `canon-home`, this repository keeps `docs/contracts/`, `docs/DOCUMENT_REGISTRY.jsonl`, `docs/releases/`, and
  `tools/` tracked while keeping `PLAN/`, `temp/`, `dev/`, and `.sza-profile.json` local.
- **Renaming any of those names is a breaking change** to this contract, not a refactor - a second
  implementation is addressing them.
- Adding a fourth agent-rules filename is **additive**; removing one of the three is not.
- Rules 3 and 6 - the type prefix and the frozen archive - are checked by nothing today. That is recorded
  in the adoption row rather than claimed as enforcement.
