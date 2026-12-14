---
paths:
  - "tools/check-contracts.ps1"
  - "tools/contract-lag.ps1"
  - "docs/contracts/**"
  - "rules/CONTRACTS.md"
  - "skills/contract-sync/**"
  - ".sza-canon.json"
  - ".sza-profile.json"
  - "templates/**"
---

# Contracts this repo owns

Moved verbatim from [CLAUDE.md](../../CLAUDE.md) on 2026-11-25; the catalog standing commit flow moved here on 2026-12-14. The always-on rules (including the `P:\Contracts` path) stay in `CLAUDE.md`.

- **This repo owns five contracts.** `REPO-STAMP`, `HARNESS-PROFILE`,
  `REPO-LAYOUT` and `RULE-DELIVERY`, in the catalog's `rule-adoption/` domain, bind the machine-readable
  interface between the canon and a repository - the stamp, the harness profile, the names tools address,
  the version pair that decides whether a rule change arrives. `RELEASE-LEDGER` (domain `release-ledger/`, from
  2026-11-17) binds the release ledger every application keeps and `tools/harness/releases/` writes. The rules' own
  text is **not** a contract and never becomes one. Pointers are in [docs/contracts/](../../docs/contracts/), beside the pointers for seven
  contracts outside that domain - `TASK-FLOW` (owner `shared`, implemented by the harness), `ABOUT-PAGE` (owner
  `shared`, met by PQShell and `pq`), `CHECK-VERDICT`,
  `DOC-INTERNAL-QUALITY`, `DOC-EXTERNAL-QUALITY`, and the two the harness reads - `APP-COMMANDS` (the command
  manifests it lists) and `DEVICE-EXCHANGE` (the phone-ticket packet it files) - whose roles are in that folder's README. Changing `.sza-canon.json`,
  `.sza-profile.json`, the three agent-rules filenames or the digest's coverage is a contract change, so
  the catalog moves first and the code follows.
- **Touching the catalog?** `pwsh -File tools/check-contracts.ps1` (exit 0 required) validates it: the
  governance pages, every domain's header block, the registry agreeing with it, the status line of every proposal, and
  links. The catalog is outside this repo, so nothing here can catch a broken edit there - the deploy runs this
  advisory, never as a blocker, because a machine without the drive must still be able to ship a rule fix.
- **Standing catalog git snapshot flow:** `P:\Contracts` has its own local git history on `main` (no remote, `.gitattributes` `* -text`, so line endings are never converted), and a session of this repo is its only committer:
  - Before the first catalog edit of a task: `git -C P:\Contracts add -A`, then `git -C P:\Contracts commit -q -m "Before <task>: the catalog as found"` ("nothing to commit" is normal; it snapshots what product sessions wrote since the last commit).
  - After the last edit and green `check-contracts.ps1`: run the same pair with `-m "<task>: <what changed>"`. Never report this standing flow as tree state. On `index.lock`, another session is snapshotting: retry once, never delete the lock file.
  - Consolidation rounds make no backup copy and audit no line endings by hand: `git -C P:\Contracts status --short` and `git -C P:\Contracts diff --stat` show every changed file (converted line endings show every line changed).
  - Never run in `P:\Contracts`: `reset --hard`, `checkout --`, `restore`, `clean`, `stash`, `rebase`, `commit --amend`, a second branch, a remote, or a push. Product sessions run no git command in the catalog ([rules/CONTRACTS.md](../../rules/CONTRACTS.md); `_meta/RULES.md` section 6).
