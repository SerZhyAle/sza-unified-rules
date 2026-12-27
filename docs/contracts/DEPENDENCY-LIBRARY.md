# DEPENDENCY-LIBRARY - pointer

| Field | Value |
| --- | --- |
| Contract | `DEPENDENCY-LIBRARY` |
| Version | 0.2, draft |
| Home | the shared contracts catalog, domain `dependency-library/` (the path is in [CLAUDE.md](../../CLAUDE.md)) |
| Role | **owner**: `sza-unified-rules` owns the contract for the cross-project dependency knowledge library |

## What this repo owns

`sza-unified-rules` is the contract owner (`since: 2026-12-25`). The contract defines the versioned JSON schema (`"1"`) and normative rules (rules 1-11) for:

- the canonical `componentId` (`<ecosystem>:<canonical-name>`);
- one inventory file per project (`projects/<repoKey>.json`), so parallel scanners never share a file;
- one shared research record per component (license, patent and royalty risk, verdict, owner decision) and the merged `catalog.json` with its rendered `SUMMARY.md`;
- the owner ruling that a dependency pass files no replacement ticket while replacements are put off (rule 11);
- the `P0`-`P4` risk triage bands, the rule that a re-merge never overwrites research, and forward-tolerance of unknown fields.

The library stays in the local catalog only, so commercial patent, royalty and legal-risk assessments are never published.

## Pointers and references

Cite this contract everywhere by id and rule (`DEPENDENCY-LIBRARY` rules 1-11), never by catalog filesystem path.
