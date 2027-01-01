# templates

Files and snippets a project copies into itself when it adopts the canon or stands up a part of it. Copy, then fill
against the live tree - these are starting points, not render targets, so the copy is edited freely afterwards.

| File | Copy to | Filled by |
| --- | --- | --- |
| [.sza-canon.json](.sza-canon.json) | the target repo's root | the [adopt-canon](../skills/adopt-canon/SKILL.md) skill |
| [agent-rules.md](agent-rules.md) | `AGENTS.md` delegating stub, area-rules snippet, non-Claude global project-rules block, and product command line | the [adopt-canon](../skills/adopt-canon/SKILL.md) skill and `tools/install-agent-rules.ps1` |
| [agy-hooks.json](agy-hooks.json) | `~/.gemini/config/plugins/sza/hooks.json` | `tools/install-agy-hooks.ps1` and `deploy.ps1` (checked by `tools/check-rules.ps1`) |
| [codex-hooks.json](codex-hooks.json) | `~/.codex/hooks.json` (or `$CODEX_HOME/hooks.json`) | `tools/install-codex-hooks.ps1` (merges managed entries; requires `/hooks` trust in Codex) |
| [talk-record.md](talk-record.md) | a temporary file, filled in Russian: the body of a `talk-` record in the canon ledger | the agent of an owner chat, through `tools/talk.ps1` (the rule is in [agent-rules.md](agent-rules.md)) |
| [github-pages.yml](github-pages.yml) | `.github/workflows/pages.yml` of a repo whose `site/` Pages serves | the product session, from [SITE_CONFIGURATION.md](../rules/SITE_CONFIGURATION.md) section 4 and the [Google Play reference](../skills/store-publish/references/google-play.md) |

## The stamp

`.sza-canon.json` is the one machine-readable record of how a repo relates to the canon. It answers, in one
place, what every other skill would otherwise have to re-derive by guessing:

- **`canon`** - which canon version was adopted, the digest of the rule docs at that moment, the date, the
  consumption model (`reference` or `mirror`), and the contrib record. The digest covers the **rule docs
  only** - not `README.md`, not `contrib/` - so one project's record changing can never mark every repo stale.
- **`role`** - `product`, `canon-home`, `portfolio`, or `internal`. Decides which surface checks apply at all.
- **`overlay`** / `shapes` / `editions` - exactly one overlay, unless the repo genuinely ships editions.
- **`versionShape.tagRegex`** - taken from the release script's own validation regex or from CI, **never from
  prose**. `null` when the repo has no tags. `editionTagPrefixes` lists any tag prefix on its own clock;
  getting it wrong makes the version check fail on a perfectly good repo.
- **`ledgerShape`** - `1` root Keep-a-Changelog, `2` dev-log, `3` structured inventory (name it in
  `ledgerFile`), `4` no ledger + auto-generated release notes, `"none"` when the repo ships nothing.
- **`channels`** - only channels with a committed manifest folder.
- **`site`** - the tree Pages actually serves. Confirm with `gh api repos/<owner>/<repo>/pages`; never assume
  root and `docs/` are meant to match.
- **`privacy`** - the hosted page. The zero-data carve-out needs no site *and* no sensitive access; a
  local-but-sensitive tool (keyboard hook, clipboard, capture) hosts a privacy page anyway.
- **`byteIdenticalPairs`** - file pairs a repo maintains identical by hand, so the gate can enforce what was
  previously only prose.
- **`vendorAllow`** - tracked binary paths that are vendored tooling rather than build output.
- **`exemptions`** - each with a check id and a reason that says what closes it. Nothing expires: an exemption
  stands until it is removed, and an `until` date is not read.
