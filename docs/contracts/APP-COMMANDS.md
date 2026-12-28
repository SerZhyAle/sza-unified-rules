# APP-COMMANDS - pointer

| Field | Value |
| --- | --- |
| Contract | `APP-COMMANDS` |
| Version | 0.18, draft |
| Home | the shared contracts catalog, domain `app-commands/` (the path is in [CLAUDE.md](../../CLAUDE.md)) |
| Role | **reader of the discovery interface**: `tools/harness/portfolio/app-commands-list.ps1` lists what each registered product offers from its manifests. The owner is `shared` |

## What this repo is, and is not

The harness offers no command of its own and runs no first instance, so for it rules 1 to 17 (the command line, the
request-response profile, the risk gate, the base verbs) and cases C1 to C24 bind the products that adopted the
contract and do not apply here. What binds the canon is the reader side: rule 18 (the manifest, its members, "a
reader ignores one it does not know"), item R.1 of 0.2 (one manifest per program) and rule 20 (the manifests are
the discovery interface, and a tool that lists the commands of every product reads only those). The canon's duty
beyond that is the one rule 20 gives it: the interface is there to read, and how an agent learns it exists is the
canon's business.

## What this repo must do to stay conformant

- `app-commands-list.ps1` reads `docs/cli-commands.json` and every `docs/cli-commands.<program>.json` of each
  registered repository and nothing else, writes nothing, and lists a manifest of another program as
  `<key>/<program>`. A file whose middle part is not a short lower-case name is not a manifest. It was found on
  2026-11-15 (S0081) that the lister read the main manifest only and so left out the Share Manager's 15 commands of
  `fms-lite`; item R.1 is the rule that asked for the second file.
- The members it reads are `schemaVersion`, `product`, `exe`, `cliVersion` and, per command, `name`, `summary`,
  `risk` and `coldStart`; every other member (`aliases`, `forward`, `audience`, `families`, `environment`, `oneOf`,
  `defaultFor`, `target`, `paged` and the rest) is ignored by rule 18. A manifest with a `schemaVersion` other than 1
  is shown `INVALID`; a risk or cold start the manifest omits prints as `unknown`, which is never `safe`, so a caller
  that gates every class but `safe` (rule 13) errs the cautious way. A value outside the four classes passes through
  as written and is never read as `safe`.
- `check-compliance.ps1` (`SZA-CTR04`) asks for the command-line pointer only for a manifest that describes a
  command line. A manifest that names no `exe` (top level or on a verb) and whose every verb carries a `remote`
  object is a remote-only one (`REMOTE-CONTROL` 0.9 rules 6 and 7) and asks for nothing; an empty or unreadable
  manifest counts as a command line.
- Not shown, by choice and not by rule: `audience: developer` verbs are listed with the others (item D says the
  manifest and `commands --json` carry them always), and `families[]` (item B) is not listed. No manifest of the
  portfolio carries either on 2026-11-15 (the six manifests of five repositories were read for this), so nothing is
  hidden today; the first manifest that uses one reopens the question.

- 0.5 (2026-12-12, rule 13): allows a product's own local setup verb (`setup allow-commands on|off --yes`) to change the rule 13 setting under local-only, same-user/session and `--yes` guards; no wire, manifest schema (`schemaVersion` 1) or risk-class change, so this reader owes no code change (re-read 2026-12-13, `CANONR-0422`).
- 0.6 (2026-12-14, rules 7 and 11): rule 7 adds optional `command` and `verdict` JSON response members (ignored by readers that do not read them), and rule 11 aligns with `CLI-EVENT-STREAM` 0.19 unified container band `20-24`; `schemaVersion` stays `1` and the manifest format is unchanged, so this discovery reader owes no code change (`CANONR-0459`).
- 0.7 (2026-12-15, section 7 item C paragraphs 4-5, rule 13, rule 16, case C16): clarifies that read-only screen/window looking verbs (`risk: reads-user-data`, password fields never read) qualify as `forward: never` without the rule-13 switch while keeping interactive overlays, mutating verbs/flags, private in-app stores, `leaves-machine`, and remote commands behind rule 13, states privacy disclosure duty, and clarifies direct file-append command logging; `schemaVersion` stays `1` and the manifest format is unchanged, so this discovery reader owes no code change (`CANONR-0489`).
- 0.8 (2026-12-15, section 12): adds normative rules for commands that send real keyboard or pointer input into another program's window (`risk: writes-user-data`, `coldStart: refuse`, never `forward: never`, rule-13 gated, `target: "focused-window"`, never `remote`, explicit target, per-event foreground proof, cancelable banner and person-wins stop, forbidden targets, privacy-safe logging, and privacy disclosure); `schemaVersion` stays `1` and the manifest format is unchanged, so this discovery reader owes no code change (`CANONR-0490`).
- 0.9 (2026-12-17, section 13): adds the optional per-command `fileAction` member (`accepts` required; `input`, `effect`, `output`, `progress`, `meaning`, `title`, `placement`; queueable derived; rules 5, 12 and 13 unchanged); `schemaVersion` stays `1` and this lister ignores the member by rule 18, so it owes no code change; listing `fileAction` entries across products is optional (`CANONR-0515`).
- 0.10 (2026-12-17, section 14 items AG-AH): adds optional `job run`, `job list` and `job stop` verbs and rule-12 reasons `place-unsupported`, `not-queueable` and `unknown-run`; `schemaVersion` stays `1` and the manifest format is unchanged, so this discovery reader owes no code change (reviewed `CANONR-0759`).
- 0.11 (2026-12-17, section 15 item AI): permits `--version` as an alias of `version` (first argument only, listed in `aliases[]`, not `legacy`); `schemaVersion` stays `1` and this lister ignores `aliases[]` by rule 18, so it owes no code change (reviewed `CANONR-0759`).
- 0.12 (2026-12-17, section 16 items AJ-AK): adds optional `job start`, `job continue`, `job move` and `job hold` verbs plus `data.queues` on a running host's `job list` (no new reason token); `schemaVersion` stays `1` and the manifest format is unchanged, so this discovery reader owes no code change (reviewed `CANONR-0759`).
- 0.13 (2026-12-23, section 17 items AL-AM): adds optional stdio tool-server (MCP) mode (`--json` parity; manifest listing noted per `filedo:FILEDO-1118`) and optional local resident helper with transparent direct fallback, citing `CLI-EVENT-STREAM` 0.23 item V (`answeredBy`/`index`) and 0.26 item AA (`shadowRead`) without restating them; `schemaVersion` stays `1` and the manifest format is unchanged, so this discovery reader owes no code change (`CANONR-0759`).
- 0.14 (2026-12-24, section 18 item AN): adds the optional base verb `can` (one line yes / no, exit 0 / 1 / 10, reason `unsupported`); `schemaVersion` stays `1` and the manifest format is unchanged, so this discovery reader owes no code change (consolidation 2026-12-24).
- 0.15 (2026-12-26, section 19 item AO): adds the optional exchange account CLI verb family (`exchange sign-in`, `sign-out`, `devices`, `pairing-code`, lifecycle verbs, `--secret-stdin`, pre-send TLS check, local-only boundary, frozen legacy aliases) and rule-12 reason `untrusted-cert`; `schemaVersion` stays `1` and the manifest format is unchanged, so this discovery reader owes no code change (consolidation-2026-12-26b).
- 0.16 (2026-12-27, section 20 item AP): adds the value kind `number` to `args[].kind` and `returns[].kind`; `schemaVersion` stays `1` and this lister reads neither member, so it owes no code change (`CANONR-1346`).
- 0.17 (2026-12-28, section 21 item AQ): cross-references `REMOTE-CONTROL` rule 7 so a command entry carrying a `remote` object may declare an `args[]` entry with `"kind": "array"` and `"items": {"kind": "string"}` (while non-remote verbs keep the seven scalar kinds); `schemaVersion` stays `1` and this lister reads neither `args[]` nor `items`, so it owes no code change (`CANONR-1353`).
- 0.18 (2026-12-28, section 22 item AR): adds the optional verbs `antivirus status`, `antivirus add --yes` and `antivirus remove`; `schemaVersion` stays `1`, so this lister owes no code change. PQShell, whose manifest is `docs/cli-commands.pqshell.json`, implements the three verbs and the two settings actions (`CANONR-1419`).

## Evidence

`tools/tests/app-commands-list.tests.ps1`: seven cases, 1.8 s, exit 0 on 2026-11-15 (the seventh covers item R.1).
A direct run over the real registry on the same day listed 95 commands in 6 manifests of 5 repositories, none
invalid. The catalog holds no machine-readable manifest schema and no vector yet (the contract says both are owed),
so no replay was possible.
