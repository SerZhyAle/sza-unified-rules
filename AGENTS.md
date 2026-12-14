# Repository Guidelines

Read [`CLAUDE.md`](CLAUDE.md) in full; it is the authoritative agent contract and carries the canon pointer; stricter wins. Without the canon plugin, read [`rules/INVARIANTS.md`](rules/INVARIANTS.md) first (`https://github.com/SerZhyAle/sza-unified-rules`).

**Area rules.** Non-Claude agents open every matching `.claude/rules/*.md` file (by its `paths:` list; indexed in `CLAUDE.md`) before the first edit, review, or command in that area.

## Non-Claude / Codex routing

- Work root: `P:\WEB\sza-unified-rules`; start with `README.md` and `rules/README.md`.
- Tickets: `PLAN/CANONR-####_<slug>.md` (closed `S####` ids still resolve via `formerIds`); scratch in `temp/<ticket>/`; no permanent read-only zones (`P:\Contracts` is outside this checkout).
- Keep files under ~1,500 lines unless a documented cohesive exception exists. No generic app build/run or unified logger contract.
- Read local `memory/MEMORY.md` when present; do not duplicate facts derivable from the repo or `CLAUDE.md`.
- The plugin follows `main`; this repository takes no pull requests.
