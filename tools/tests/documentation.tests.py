"""Positive/negative documentation checks in independent throwaway Git corpora."""
import contextlib
import importlib.util
import io
import json
import subprocess
import sys
import unittest
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("documents", ROOT / "tools/docs/check-documents.py")
DOCS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(DOCS)


class Documents(unittest.TestCase):
    def setUp(self):
        self.root = ROOT / "temp/S0011_contract-reader-follow-up" / ("docs-" + uuid.uuid4().hex)
        (self.root / "docs").mkdir(parents=True)
        (self.root / "dev").mkdir()
        (self.root / ".gitignore").write_text("dev/\n")
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        self.config = self.root / "docs/corpus.json"
        self.config.write_text(json.dumps({"visibility": "published", "registry": "docs/registry.jsonl",
            "map": "docs/map.md", "roots": ["docs"], "ignore": []}))
        self.page = self.root / "docs/page.md"
        self.page.write_text("# Page\n\n[Heading](#page)\n\n[Stable](https://example.org/docs#stable)\n")
        (self.root / "docs/map.md").touch()
        self.assertEqual(self.check(register=True, render=True)[0], [])

    def check(self, **options):
        return DOCS.check_corpus(self.root, self.config, **options)

    def assertFailure(self, text):
        errors, _ = self.check()
        self.assertTrue(any(text in error for error in errors), errors)

    def test_valid_and_missing_reverse_coverage(self):
        self.assertEqual(self.check()[0], [])
        (self.root / "docs/unannounced.md").write_text("# Unknown")
        self.assertFailure("missing registry entry")

    def test_missing_and_duplicate_records(self):
        self.page.unlink()
        self.assertFailure("missing")
        registry = self.root / "docs/registry.jsonl"
        registry.write_text(registry.read_text() * 2)
        self.assertFailure("duplicate authoritative record")

    def test_anchor_and_missing_file(self):
        self.page.write_text("# Page\n[Bad](#absent)\n[Missing](gone.md)\n")
        self.assertFailure("missing anchor")
        self.assertFailure("missing target")

    def test_duplicate_unicode_and_cross_file_anchors(self):
        self.page.write_text("# Page\n# Page\n# Привет\n[Second](#page-1)\n[Unicode](#привет)\n[Map](map.md#documentation-map)", encoding="utf-8")
        self.assertEqual(self.check()[0], [])

    def test_fenced_and_inline_examples_are_not_links(self):
        self.page.write_text("# Page\n```md\n[Missing](absent.md)\n```\n`[Missing](absent.md)`")
        self.assertEqual(self.check()[0], [])

    def test_generated_map_drift(self):
        (self.root / "docs/map.md").write_text("# Changed")
        self.assertFailure("generated derivative drift")

    def test_generated_render_registration_and_roles(self):
        registry = self.root / "docs/registry.jsonl"
        records = DOCS.read_records(registry)
        page = next(record for record in records if record["path"] == "docs/page.md")
        page.update(topic="Custom topic", area="Custom area", update_triggers=["Custom trigger"], role="render")
        registry.write_text("".join(json.dumps(record) + "\n" for record in records))
        self.assertFailure("no registered generator")

        config = json.loads(self.config.read_text())
        config["generated"] = [{"pattern": "docs/*.md", "generator": "nonexistent generator",
                                "check": "nonexistent check"}]
        self.config.write_text(json.dumps(config))
        (self.root / "docs/map.md").write_text(DOCS.render_map(records))
        self.assertEqual(self.check()[0], [])
        page["role"] = "source"
        registry.write_text("".join(json.dumps(record) + "\n" for record in records))
        self.assertFailure("generated file recorded as source")
        self.assertEqual(self.check(register=True, render=True)[0], [])
        page = next(record for record in DOCS.read_records(registry) if record["path"] == "docs/page.md")
        self.assertEqual((page["role"], page["topic"], page["area"], page["update_triggers"]),
                         ("render", "Custom topic", "Custom area", ["Custom trigger"]))

    def test_invalid_generated_configuration(self):
        config = json.loads(self.config.read_text())
        valid = {"pattern": "docs/*.md", "generator": "build", "check": "check"}
        invalid = [None, {}, {"pattern": "docs/*.md", "generator": "build"},
                   {**valid, "generator": "  "}, {**valid, "check": 42}, {**valid, "pattern": ""}]
        for entry in invalid:
            with self.subTest(entry=entry):
                config["generated"] = [entry]
                self.config.write_text(json.dumps(config))
                with self.assertRaises(ValueError):
                    self.check(register=True)
        config["generated"] = {}
        self.config.write_text(json.dumps(config))
        with self.assertRaises(ValueError):
            self.check()
        config["generated"] = [{"pattern": "docs/*.md", "generator": "build"}]
        self.config.write_text(json.dumps(config))
        result = subprocess.run([sys.executable, str(ROOT / "tools/docs/check-documents.py"),
                                 "--root", str(self.root), "--config", "docs/corpus.json"],
                                capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("documents: COULD NOT VERIFY", result.stdout)

    def test_house_style_prose_and_literal_code(self):
        self.page.write_text("# Page\nText\u2014text...\n", encoding="utf-8")
        self.assertFailure("house style")
        self.page.write_text("# Page\n`code...`\n```python\ncode...\n```\n")
        self.assertEqual(self.check()[0], [])

    def test_published_document_refuses_control_characters(self):
        # A form feed (0x0c) is a line end to str.splitlines(), so the rule searches the whole text; a tab is
        # refused too, in prose and inside a code sample. The reported line counts only LF.
        for label, text, line in (("form feed", "# Page\n\nbefore\x0cafter\n", 3),
                                  ("tab in prose", "# Page\n\n\tindented\n", 3),
                                  ("tab in a code sample", "# Page\n```\n\tcode\n```\n", 3)):
            with self.subTest(label=label):
                self.page.write_bytes(text.encode("utf-8"))
                errors, _ = self.check()
                wanted = f"docs/page.md:{line}: control character in a published document"
                self.assertTrue(any(error.startswith(wanted) for error in errors), errors)
        self.page.write_text("# Page\n\nclean text\n")
        self.assertEqual(self.check()[0], [])

    def test_registry_topic_that_is_a_frontmatter_delimiter(self):
        registry = self.root / "docs/registry.jsonl"
        records = DOCS.read_records(registry)
        next(r for r in records if r["path"] == "docs/page.md")["topic"] = "---"
        registry.write_text("".join(json.dumps(r) + "\n" for r in records))
        self.assertFailure("registry topic is a frontmatter delimiter")
        # the remedy the message names derives the topic again
        self.assertEqual(self.check(register=True, render=True)[0], [])
        healed = next(r for r in DOCS.read_records(registry) if r["path"] == "docs/page.md")
        self.assertEqual(healed["topic"], "Page")
        self.assertEqual(self.check()[0], [])

    def test_assets_missing_untracked_and_tracked(self):
        self.page.write_text("# Page\n![Image](image.svg)")
        self.assertFailure("missing target")
        (self.root / "docs/image.svg").write_text("<svg/>")
        self.assertFailure("not tracked")
        subprocess.run(["git", "-C", str(self.root), "add", "docs/image.svg"], check=True)
        self.assertEqual(self.check()[0], [])

    def test_offline_http_scripts_fonts_and_pixels(self):
        for snippet in ("[HTTP](http://example.org)", '<script src="https://example.org/app.js"></script>',
                        '<style>@import "https://example.org/font.css";</style>',
                        '![Pixel](https://example.org/pixel.gif)'):
            with self.subTest(snippet=snippet):
                self.page.write_text("# Page\n" + snippet)
                errors, _ = self.check()
                self.assertTrue(any("unsafe external" in e or "unavailable offline" in e for e in errors), errors)

    def test_reference_images_and_escape(self):
        self.page.write_text("# Page\n![Screenshot][image]\n\n[image]: missing.svg\n[Escape](../../outside.md)")
        self.assertFailure("missing target")
        self.assertFailure("escapes repository")

    def test_published_corpus_cannot_expose_ignored_files(self):
        hidden = self.root / "dev/private.md"
        hidden.write_text("# Private")
        self.page.write_text("# Page\n[Hidden](../dev/private.md)")
        self.assertFailure("published link exposes ignored")
        config = json.loads(self.config.read_text())
        config["roots"].append("dev")
        self.config.write_text(json.dumps(config))
        errors, _ = self.check(register=True, render=True)
        self.assertTrue(any("published registry exposes" in e for e in errors), errors)

    def test_local_ignored_assets_and_independent_registry(self):
        self.config = self.root / "dev/corpus.json"
        self.config.write_text(json.dumps({"visibility": "local", "registry": "dev/registry.jsonl",
            "map": "dev/map.md", "roots": ["dev"], "ignore": []}))
        (self.root / "dev/map.md").touch()
        (self.root / "dev/note.md").write_text("# Note\n![Image](image.svg)")
        (self.root / "dev/image.svg").write_text("<svg/>")
        self.assertEqual(self.check(register=True, render=True)[0], [])
        (self.root / "dev/note.md").write_text("# Note\n![Image](../docs/image.svg)")
        (self.root / "docs/image.svg").write_text("<svg/>")
        self.assertFailure("asset outside local corpus")

    def test_default_update_trigger_is_counted_not_failed(self):
        registry = self.root / "docs/registry.jsonl"
        records = DOCS.read_records(registry)
        next(r for r in records if r["path"] == "docs/page.md")["update_triggers"] = ["The page layout changes"]
        registry.write_text("".join(json.dumps(r) + "\n" for r in records))
        out, argv = io.StringIO(), sys.argv
        sys.argv = ["check-documents.py", "--root", str(self.root), "--config", "docs/corpus.json"]
        try:
            with contextlib.redirect_stdout(out):
                code = DOCS.main()
        finally:
            sys.argv = argv
        warning = ("docs/registry.jsonl: warning: 1 of 2 registry rows carry the default update trigger"
                   " - a default trigger declares nothing")
        self.assertEqual(code, 0, out.getvalue())
        self.assertEqual(out.getvalue().splitlines(), [warning, "documents: PASS (corpora=1 files=2 errors=0)"])
        for record in records:
            record["update_triggers"] = ["A specific trigger", DOCS.DEFAULT_TRIGGER]
        registry.write_text("".join(json.dumps(r) + "\n" for r in records))
        notes = []
        self.assertEqual(self.check(warnings=notes)[0], [])
        self.assertEqual(notes, [])

    def test_init_local_leaves_ticket_files_to_the_ledger(self):
        (self.root / ".gitignore").write_text("dev/\nPLAN/\n")
        plan = self.root / "PLAN"
        (plan / "S0001_first-ticket").mkdir(parents=True)
        (plan / "S0001_first-ticket.md").write_text("# S0001_first-ticket\n")
        (plan / "S0001_first-ticket/attachment.md").write_text("# Attachment\n")
        active_ticket = plan / "CANONR-0001_new-ticket"
        (active_ticket / "attachments").mkdir(parents=True)
        (plan / "CANONR-0001_new-ticket.md").write_text("# CANONR-0001_new-ticket\n")
        (active_ticket / "attachments/evidence.md").write_text("# Active evidence\n")
        archived_attachments = plan / "DONE/CANONR-0002_done-ticket/attachments"
        archived_attachments.mkdir(parents=True)
        (archived_attachments / "evidence.md").write_text("# Archived evidence\n")
        (plan / "NOTES.md").write_text("# Notes\n")

        def run(*extra):
            return subprocess.run([sys.executable, str(ROOT / "tools/docs/check-documents.py"), "--root", str(self.root),
                                   "--config", "docs/corpus.json", "--config", "dev/document-corpus.json", *extra],
                                  capture_output=True, text=True, check=False)

        first = run("--init-local", "--register", "--render")
        self.assertEqual(first.returncode, 0, first.stdout)
        registered = {r["path"] for r in DOCS.read_records(self.root / "dev/DOCUMENT_REGISTRY.jsonl")}
        self.assertIn("PLAN/NOTES.md", registered)
        self.assertNotIn("PLAN/S0001_first-ticket/attachment.md", registered)
        self.assertNotIn("PLAN/S0001_first-ticket.md", registered)
        self.assertNotIn("PLAN/CANONR-0001_new-ticket.md", registered)
        self.assertNotIn("PLAN/CANONR-0001_new-ticket/attachments/evidence.md", registered)
        self.assertNotIn("PLAN/DONE/CANONR-0002_done-ticket/attachments/evidence.md", registered)
        # A ticket captured after the registry was written owes no row; any other document under PLAN does.
        (plan / "S0002_second-ticket.md").write_text("# S0002_second-ticket\n")
        self.assertEqual(run().returncode, 0, run().stdout)
        (plan / "CANONR-0003_second-ticket.md").write_text("# CANONR-0003_second-ticket\n")
        self.assertEqual(run().returncode, 0, run().stdout)
        (plan / "LATER.md").write_text("# Later\n")
        later = run()
        self.assertEqual(later.returncode, 1, later.stdout)
        self.assertIn("PLAN/LATER.md: missing registry entry", later.stdout)
        self.assertNotIn("S0002", later.stdout)

    def test_local_corpus_skips_ticket_artifacts_whatever_its_config(self):
        # CANONR-0231: a local config written before the evidence and research patterns existed stays green when
        # a pass writes those files. CANONR-0492: so does every other file of a ticket folder (a tactical plan, a
        # plan note, a pass output), active or archived; a document in a PLAN folder that is no ticket still owes a row.
        self.config = self.root / "dev/corpus.json"
        self.config.write_text(json.dumps({"visibility": "local", "registry": "dev/registry.jsonl",
            "map": "dev/map.md", "roots": ["dev", "PLAN"], "ignore": []}))
        (self.root / "dev/map.md").touch()
        ticket = self.root / "PLAN/CANONR-0001_ticket"
        archived = self.root / "PLAN/DONE/CANONR-0002_done"
        for folder in (ticket / "attachments/sub", ticket / "evidence", ticket / "research/sub/deep",
                       archived / "evidence/catalog-lag-fixture/_meta",
                       archived / "evidence/catalog-lag-fixture/package-versioning",
                       archived / "research"):
            folder.mkdir(parents=True)
        (self.root / "dev/note.md").write_text("# Note\n")
        self.assertEqual(self.check(register=True, render=True)[0], [])
        (ticket / "attachments/sub/note.md").write_text("# Nested attachment\n")
        (ticket / "evidence/log.md").write_text("# Evidence log\n")
        (ticket / "research/draft.md").write_text("# Draft\n")
        (ticket / "research/sub/deep/notes.md").write_text("# Nested research\n")
        (archived / "evidence/log.md").write_text("# Archived log\n")
        (archived / "evidence/catalog-lag-fixture/_meta/REGISTRY.md").write_text("# Registry\n")
        (archived / "evidence/catalog-lag-fixture/package-versioning/README.md").write_text(
            "# Fixture\n[Versioning](../_meta/VERSIONING.md)\n")
        (archived / "research/notes.md").write_text("# Archived notes\n")
        self.assertEqual(self.check()[0], [])
        self.assertTrue(DOCS.matches_pattern("PLAN/DONE/t/evidence/a/b.md", "PLAN/DONE/*/evidence/**"))
        self.assertFalse(DOCS.matches_pattern("PLAN/DONE/t/evidence", "PLAN/DONE/*/evidence/**"))
        self.assertTrue(DOCS.matches_pattern("PLAN/a/b/README.md", "PLAN/**/README.md"))
        self.assertTrue(DOCS.matches_pattern("PLAN/README.md", "PLAN/**/README.md"))
        self.assertTrue(DOCS.matches_pattern("PLAN/DONE/t.md", "PLAN/DONE/*.md"))
        (ticket / "VENUES.md").write_text("# Venues\n")
        (ticket / "INDEX.md").write_text("# Plan index\n")
        (ticket / "topics").mkdir()
        (ticket / "topics/draft.md").write_text("# Topic draft\n")
        (archived / "plan.md").write_text("# Archived plan — with a dash\n", encoding="utf-8")
        (archived / "phase-01.md").write_text("# Phase one\n")
        legacy = self.root / "PLAN/S0003_legacy"
        legacy.mkdir()
        (legacy / "PHASE_01__first.md").write_text("# First phase\n")
        archived_legacy = self.root / "PLAN/DONE/S0004_legacy-done"
        archived_legacy.mkdir()
        (archived_legacy / "INDEX.md").write_text("# Archived index\n")
        self.assertEqual(self.check()[0], [])
        (self.root / "PLAN/reports").mkdir()
        (self.root / "PLAN/reports/weekly.md").write_text("# Weekly\n")
        self.assertFailure("PLAN/reports/weekly.md: missing registry entry")
        (self.root / "PLAN/reports/weekly.md").unlink()
        (self.root / "PLAN/DONE/notes").mkdir()
        (self.root / "PLAN/DONE/notes/kept.md").write_text("# Kept\n")
        self.assertFailure("PLAN/DONE/notes/kept.md: missing registry entry")


if __name__ == "__main__":
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(Documents)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    print(f"documentation-tests: {'PASS' if result.wasSuccessful() else 'FAIL'} (run={result.testsRun} skipped={len(result.skipped)})")
    sys.exit(0 if result.wasSuccessful() else 1)
