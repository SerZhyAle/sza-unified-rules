"""Fixture suite of tools/pass-prefix-cache-report.py (CANONR-1265). Run: python -I tools/tests/pass-prefix-cache-report.tests.py"""
import datetime
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "pass-prefix-cache-report.py")
SPEC = importlib.util.spec_from_file_location("pass_prefix_cache_report", SCRIPT)
report_mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(report_mod)

SPLIT = datetime.datetime(2026, 12, 27, tzinfo=datetime.timezone.utc)
PASS_PROMPT = "Run spec-to-audit unattended on the ticket"


def stamp(day, hour=10):
    return datetime.datetime(2026, 12, day, hour, tzinfo=datetime.timezone.utc).isoformat().replace("+00:00", "Z")


def write_transcript(folder, name, lines):
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, name), "w", encoding="utf-8") as handle:
        for line in lines:
            handle.write(json.dumps(line) + "\n")


def unattended_pass(day, model, read, write, plain, extra_requests=()):
    lines = [{"type": "user", "timestamp": stamp(day), "message": {"content": PASS_PROMPT}}]
    lines.append({"type": "assistant", "timestamp": stamp(day, 11), "message": {
        "id": "req-1", "model": model,
        "usage": {"input_tokens": plain, "cache_creation_input_tokens": write, "cache_read_input_tokens": read}}})
    # a streamed duplicate of the first request must not count twice
    lines.append({"type": "assistant", "timestamp": stamp(day, 11), "message": {
        "id": "req-1", "model": model,
        "usage": {"input_tokens": plain, "cache_creation_input_tokens": write, "cache_read_input_tokens": read}}})
    for index, (r, w, p) in enumerate(extra_requests, start=2):
        lines.append({"type": "assistant", "timestamp": stamp(day, 12), "message": {
            "id": "req-%d" % index, "model": model,
            "usage": {"input_tokens": p, "cache_creation_input_tokens": w, "cache_read_input_tokens": r}}})
    return lines


class ReportFixture(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="prefix-cache-fixture-")
        self.projects = os.path.join(self.tmp, "projects")
        self.runs = os.path.join(self.tmp, "runs.jsonl")
        # sonnet before: first-request shares 0.10 and 0.30 -> median 20.0
        write_transcript(os.path.join(self.projects, "a"), "s1.jsonl", unattended_pass(10, "claude-sonnet-5-6", 10, 90, 0))
        write_transcript(os.path.join(self.projects, "a"), "s2.jsonl", unattended_pass(11, "claude-sonnet-5-6", 30, 70, 0))
        # sonnet after: shares 0.50 and 0.70 -> median 60.0 (rise 40 points)
        write_transcript(os.path.join(self.projects, "b"), "s3.jsonl", unattended_pass(28, "claude-sonnet-5-6", 50, 50, 0))
        write_transcript(os.path.join(self.projects, "b"), "s4.jsonl", unattended_pass(29, "claude-sonnet-5-6", 70, 30, 0))
        # haiku after: one pass, share 0.40
        write_transcript(os.path.join(self.projects, "b"), "h1.jsonl", unattended_pass(28, "claude-haiku-5-5", 40, 60, 0))
        # not unattended: must be ignored
        write_transcript(os.path.join(self.projects, "c"), "chat.jsonl", [
            {"type": "user", "timestamp": stamp(28), "message": {"content": "hello"}},
            {"type": "assistant", "timestamp": stamp(28), "message": {
                "id": "x", "model": "claude-sonnet-5-6",
                "usage": {"input_tokens": 0, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 100}}}])
        # unattended but no usage: must be ignored
        write_transcript(os.path.join(self.projects, "c"), "nousage.jsonl", [
            {"type": "user", "timestamp": stamp(28), "message": {"content": PASS_PROMPT}}])
        # a non-claude model: must be ignored
        write_transcript(os.path.join(self.projects, "c"), "other.jsonl", unattended_pass(28, "gpt-6.2-sol", 90, 10, 0))
        with open(self.runs, "w", encoding="utf-8") as handle:
            for row in [
                {"agent": "claude", "finishedAt": stamp(10)},
                {"agent": "claude", "finishedAt": stamp(11)},
                {"agent": "claude", "finishedAt": stamp(28)},
                {"agent": "codex", "finishedAt": stamp(28)},
                {"agent": "claude", "finishedAt": "not a date"},
            ]:
                handle.write(json.dumps(row) + "\n")

    def build(self):
        return report_mod.build_report(self.projects, self.runs, SPLIT)

    def test_per_side_pass_counts_ignore_non_pass_transcripts(self):
        rep = self.build()
        self.assertEqual(len(rep["sides"][("sonnet", "before")]), 2)
        self.assertEqual(len(rep["sides"][("sonnet", "after")]), 2)
        self.assertEqual(len(rep["sides"][("haiku", "after")]), 1)
        self.assertEqual(len(rep["sides"][("haiku", "before")]), 0)

    def test_first_request_median_is_cache_read_over_prompt(self):
        rep = self.build()
        self.assertAlmostEqual(report_mod.median_points(rep["sides"][("sonnet", "before")]), 20.0)
        self.assertAlmostEqual(report_mod.median_points(rep["sides"][("sonnet", "after")]), 60.0)
        self.assertAlmostEqual(report_mod.median_points(rep["sides"][("haiku", "after")]), 40.0)

    def test_timestamped_row_before_prompt_does_not_hide_pass(self):
        lines = [{"type": "queue-operation", "timestamp": stamp(12)}] + unattended_pass(12, "claude-sonnet-5-6", 20, 80, 0)
        write_transcript(os.path.join(self.projects, "d"), "lead.jsonl", lines)
        found = report_mod.first_request(os.path.join(self.projects, "d", "lead.jsonl"))
        self.assertIsNotNone(found)
        self.assertAlmostEqual(found[2], 0.20)

    def test_streamed_duplicate_counts_once(self):
        started, family, share = report_mod.first_request(os.path.join(self.projects, "a", "s1.jsonl"))
        self.assertEqual(family, "sonnet")
        self.assertAlmostEqual(share, 0.10)

    def test_runs_jsonl_counts_claude_rows_per_side(self):
        rep = self.build()
        self.assertEqual(rep["runs"], {"before": 2, "after": 1})

    def test_missing_runs_file_counts_zero(self):
        rep = report_mod.build_report(self.projects, os.path.join(self.tmp, "none.jsonl"), SPLIT)
        self.assertEqual(rep["runs"], {"before": 0, "after": 0})

    def test_verdict_insufficient_below_minimum_passes(self):
        text = report_mod.render(self.build(), SPLIT)
        self.assertIn("sonnet rise: +40.0 points", text)
        self.assertIn("verdict: insufficient-data (needs 100 passes per side)", text)

    def test_verdict_keep_and_no_effect_with_minimum_lowered(self):
        original = report_mod.MIN_PER_SIDE
        try:
            report_mod.MIN_PER_SIDE = 2
            self.assertIn("verdict: keep", report_mod.render(self.build(), SPLIT))
            report_mod.RULE_POINTS = 50.0
            self.assertIn("verdict: no-effect", report_mod.render(self.build(), SPLIT))
        finally:
            report_mod.MIN_PER_SIDE = original
            report_mod.RULE_POINTS = 20.0

    def test_no_sonnet_on_one_side_is_insufficient(self):
        rep = report_mod.build_report(os.path.join(self.tmp, "empty"), self.runs, SPLIT)
        self.assertIn("verdict: insufficient-data (no sonnet passes on one side)", report_mod.render(rep, SPLIT))

    def test_cli_prints_numbers_only(self):
        result = subprocess.run(
            [sys.executable, "-I", SCRIPT, "--projects", self.projects, "--runs", self.runs, "--split", "2026-12-27"],
            capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("sonnet", result.stdout)
        self.assertNotIn(self.tmp, result.stdout)
        self.assertNotIn(PASS_PROMPT, result.stdout)


if __name__ == "__main__":
    unittest.main()
