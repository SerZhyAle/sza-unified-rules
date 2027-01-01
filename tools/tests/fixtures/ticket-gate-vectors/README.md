# Ticket gate vectors

Data for the checks of a ticket status change (rows 1-32 of the gate table of CANONR-1515). The files name no engine: `tools/tests/ticket-gate-vectors.tests.ps1` judges them through
`spec_catalog/update.ps1`, and any other judge of the same moves can read them.

## Files

- `project.json` - the fixture project: its profile and the defaults of a ticket row.
- `row-NN-<name>.json` - `{ "check": NN, "name": .., "vectors": [ .. ] }`.

## One vector

| Field | Meaning |
| --- | --- |
| `id` | name of the vector inside its file |
| `ticket` | optional: `id`, `statusNote` (the note already on the row), `formerIds`, `spec` (body lines of the ticket file), `complexity` (grade, default 5), `padBytes` (one filler line of that length) |
| `profile` | optional keys over the fixture profile; maps merge, other values replace |
| `watch` | optional paths of the fixture project read after the run |
| `neighbours` | optional rows beside the ticket: `id`, `status`, and the fields of `ticket` |
| `files` | optional files of the fixture project (a source root, a damaged file): path -> lines |
| `git` | optional; `true` = commit the fixture project, so a file left alone is clean against HEAD |
| `from` | status of the ticket before the move |
| `to` | status asked for; `null` = no status change |
| `note` | note sent with the move; `null` = none sent |
| `arguments` | optional: `id` (the id the caller names), `priority`, `title`, `expectedStatus`, `file`, `name` |
| `write` | `false` = judge only, nothing is written; `true` = the real write on the fixture copy |
| `expect.exit` | exit code: 0 pass, any other is a refusal |
| `expect.text` | the whole answer, one line per item; time stamps read `<time>`, the fixture project's folder reads `<root>`, the harness folder `<harness>` |
| `expect.files` | for `watch`: path -> lines, `null` = the file does not exist |

Rows 27 (evidence relocation) and 30 (capability reminder) never refuse: each has two passes.
`-Row <n>[,<n>]` runs, and with `-Record` rewrites, only those rows.
