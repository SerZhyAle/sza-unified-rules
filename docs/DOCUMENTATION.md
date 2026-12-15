# Documentation maintenance

The published registry, `DOCUMENT_REGISTRY.jsonl`, declares the maintained developer and forker corpus.
`document-corpus.json` owns its roots and explicit exclusions. Historical project surveys are frozen;
their exclusion is deliberate, rather than a claim that their old links and typography remain current.

Local engineering records have an independent ignored registry under `dev/`. Initialize it in a new
checkout with `python tools/docs/check-documents.py --init-local --register --render`. The local corpus
configuration declares the existing engineering roots and excludes frozen completed tickets and every
ticket file (`PLAN/S<nnnn>_*.md` or `PLAN/CANONR-<nnnn>_*.md`): the ledger records a ticket, so a capture
needs no registry row and no step is owed after one. A ticket's own folder, named like its spec
(`PLAN/S<nnnn>_<slug>/` or `PLAN/<PREFIX>-<nnnn>_<slug>/`, and the same under `PLAN/DONE/`), is excluded with its
ticket at any depth - its tactical plan and phase notes, plan notes, pass outputs, and the `attachments/`,
`evidence/` and `research/` folders, which stay excluded under any `PLAN/` folder name. The closing move carries the
folder into `PLAN/DONE` with the spec, so a row would repeat the ledger and go stale at the closure. Every local
corpus applies these exclusions whatever its configuration lists, so a pass that writes a plan, an evidence log or
a research note owes no row. Other documents under `PLAN/` - queue files and maintained reports - are registered
like any document; a report a script writes whole is excluded by an ignore whose reason names its writer. A
checkout whose local corpus predates the ticket-file exclusions copies the newer entries from `LOCAL_IGNORE` in
`tools/docs/check-documents.py` into its local configuration and runs `--register --render` once; ticket and
ticket-folder rows drop out. Neither the published
registry nor its generated map lists local records. A clone without a local corpus checks
the published corpus only; the verdict reports how many corpora it inspected.

Each record declares its path, topic, product area, update triggers and source/render role. When adding
documents, run `python tools/docs/check-documents.py --register --render`, then review the registry
metadata. Preserve more specific existing topics and triggers. Regenerate maps with `--render` after
registry edits; map edits never become authoritative.

When a registered document moves with its ticket, find its existing row in the registry for that corpus.
Confirm the old path is absent, the new path exists, and no row already names the new path. Change only
the row's `path`; preserve its topic, area, update triggers and role. For a local move, run
`python tools/docs/check-documents.py --config dev/document-corpus.json --render`, then run the ordinary
two-corpus check. For a published move, use the published registry and its configuration instead. The
registrar matches by path, so running `--register` before this correction would replace the old metadata
with defaults. Ticket status moves do not update these registries automatically.

A new record gets one default trigger from the registrar, `Changes to the documented interface or workflow`.
The gate counts the records that still carry only that default and prints one `warning:` line per registry
before the verdict line; the count changes neither the verdict nor the exit code. A specific trigger is
written by whoever knows which change makes the document stale; a pass never rewrites triggers only to
lower the count.

Run `python tools/docs/check-documents.py` to check both declared corpora, or select a corpus with
`--config docs/document-corpus.json`. The gate checks reverse coverage, record uniqueness, generated-map
drift, relative Markdown/reference/HTML links and heading anchors, local assets, HTTPS references and
offline embedding and mechanical house style in prose. Published image assets must be tracked; ignored local assets must stay in their
own corpus. Fenced and inline syntax examples are not navigable references. HTTPS links are checked
statically; the gate makes no network requests and cannot prove remote availability or permanence.
Executable code and command examples keep their own syntax. The canon's house-style/reference gate
remains `pwsh -NoProfile -File tools/check-rules.ps1`; it does not certify prose outside its rule corpus.
A published document holds no control character except the line ends CR and LF - a tab included, so write
spaces in code samples too; the local corpus, which keeps the owner's verbatim text, is exempt.

Negative fixtures: `python tools/tests/documentation.tests.py`. The optional `generated` list in the corpus
configuration declares entries with `pattern`, `generator` and `check` as non-empty strings; patterns match
paths like `ignore` patterns. Matching documents are registered as `render`, as is the documentation map;
an undeclared render or a generated document recorded as `source` fails. The generator and drift-check
commands are named for the repository's own gates; this checker neither runs nor parses them. A generated
document can instead be excluded with an ignore whose reason names its generator and check.
