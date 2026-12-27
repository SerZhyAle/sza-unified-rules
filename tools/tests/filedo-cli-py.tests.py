"""Tests for tools/lib/filedo_cli.py statistics rows, probe, and Wave 2 wrappers (CANONR-0807, CANONR-0870).

Cases: untimed fallback rows, compact manifest probe with exit-10 fallback, and both FileDO
and fallback/older-manifest paths for read_text (--keep-eol --only text), read_bytes (--base64),
exists, wait_for (--for), and list_files/list_dirs (--exclude-hidden / direct walk).
Touches only a temporary directory.
"""

from __future__ import annotations

import base64

import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
import filedo_cli  # noqa: E402


class FallbackRowTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.log = Path(tmp.name) / "stats.jsonl"
        env = mock.patch.dict(os.environ, {"FILEDO_CLI_STATS_LOG": str(self.log)})
        env.start()
        self.addCleanup(env.stop)
        filedo_cli.reset_cache()
        self.addCleanup(filedo_cli.reset_cache)

    def _assert_untimed(self, reason: str) -> None:
        result = filedo_cli.invoke_json("read-text", ["read-text", "x"])
        self.assertFalse(result["available"])
        row = json.loads(self.log.read_text(encoding="utf-8").splitlines()[-1])
        self.assertIn("ms", row)
        self.assertIsNone(row["ms"])
        self.assertEqual((row["way"], row["exitCode"], row["reason"]), ("fallback", -1, reason))

    def test_unavailable_writes_untimed_row(self) -> None:
        os.environ["FILEDO_CLI_DISABLE"] = "1"
        self._assert_untimed("disabled")

    def test_exec_error_writes_untimed_row(self) -> None:
        os.environ.pop("FILEDO_CLI_DISABLE", None)
        cli = {"exe": "filedo", "ops": {"read-text"}, "no_hist_ops": set()}
        with mock.patch.object(filedo_cli, "resolve", return_value=cli), \
                mock.patch.object(filedo_cli, "_run_raw", side_effect=OSError("boom")):
            self._assert_untimed("exec-error")


class ProbeTests(unittest.TestCase):
    MANIFEST = json.dumps({"families": [{"operations": [{"name": "query x", "options": ["nohist"]}]}],
                           "commands": [{"name": "version", "options": ["--json"]}]})

    def setUp(self) -> None:
        env = mock.patch.dict(os.environ, {"FILEDO_CLI_STATS_LOG": "0", "FILEDO_CLI_FRICTION_LOG": ""})
        env.start()
        self.addCleanup(env.stop)
        os.environ.pop("FILEDO_CLI_DISABLE", None)
        filedo_cli.reset_cache()
        self.addCleanup(filedo_cli.reset_cache)

    def _probe(self, answers: list[tuple[int, str, str]]) -> tuple[dict | None, list[list[str]], str]:
        err = io.StringIO()
        with mock.patch.object(filedo_cli, "_find_exe", return_value="filedo"), \
                mock.patch.object(filedo_cli, "_run_raw", side_effect=answers) as run, \
                mock.patch.object(sys, "stderr", err):
            cli = filedo_cli.resolve()
            filedo_cli.resolve()
        return cli, [c.args[1] for c in run.call_args_list], err.getvalue()

    def test_short_list_is_enough(self) -> None:
        cli, calls, err = self._probe([(0, self.MANIFEST, "")])
        self.assertEqual(calls, [["commands", "--compact", "--json"]])
        self.assertEqual((cli["ops"], cli["no_hist_ops"], err), ({"query x", "version"}, {"query x"}, ""))

    def test_refused_short_list_takes_full_list_silently(self) -> None:
        cli, calls, err = self._probe([(10, '{"exitCode":10}', ""), (0, self.MANIFEST, "")])
        self.assertEqual(calls, [["commands", "--compact", "--json"], ["commands", "--json"]])
        self.assertEqual((cli["ops"], err), ({"query x", "version"}, ""))

    def test_other_failure_is_reported(self) -> None:
        cli, calls, err = self._probe([(1, "", "boom")])
        self.assertIsNone(cli)
        self.assertEqual(len(calls), 1)
        self.assertIn("exit=1", err)


class Wave2WrapperTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        env = mock.patch.dict(os.environ, {"FILEDO_CLI_STATS_LOG": "0", "FILEDO_CLI_FRICTION_LOG": ""})
        env.start()
        self.addCleanup(env.stop)
        os.environ.pop("FILEDO_CLI_DISABLE", None)
        os.environ.pop("FILEDO_CLI_NO_SERVICE", None)
        filedo_cli.reset_cache()
        self.addCleanup(filedo_cli.reset_cache)

    def _cli(self, ops_opts: dict[str, set[str]]) -> dict:
        return {
            "exe": "filedo",
            "ops": set(ops_opts.keys()),
            "no_hist_ops": set(),
            "options": ops_opts,
        }

    def test_read_text_keep_eol_newer_vs_older(self) -> None:
        f = self.dir / "mix.txt"
        f.write_bytes(b"a\r\nb\nc\r\n")
        newer = self._cli({"read-text": {"--only", "--keep-eol"}})
        with mock.patch.object(filedo_cli, "resolve", return_value=newer), \
                mock.patch.object(
                    filedo_cli,
                    "invoke_json",
                    return_value={
                        "available": True,
                        "ok": True,
                        "exit_code": 0,
                        "json": {"exitCode": 0, "data": {"text": "a\r\nb\nc\r\n", "mixed": True, "encoding": {"name": "utf-8", "bom": False}}},
                    },
                ) as inv:
            got = filedo_cli.read_text(f, preserve_eol=True)
            self.assertEqual(got, "a\r\nb\nc\r\n")
            argv = inv.call_args.args[1]
            self.assertIn("--only", argv)
            self.assertIn("text", argv)
            self.assertIn("--keep-eol", argv)

        older = self._cli({"read-text": set()})
        with mock.patch.object(filedo_cli, "resolve", return_value=older), \
                mock.patch.object(
                    filedo_cli,
                    "invoke_json",
                    return_value={
                        "available": True,
                        "ok": True,
                        "exit_code": 0,
                        "json": {"exitCode": 0, "data": {"text": "a\nb\nc", "mixed": True, "lineEndings": "mixed", "trailingNewline": "crlf", "encoding": {"name": "utf-8", "bom": False}}},
                    },
                ) as inv:
            got = filedo_cli.read_text(f, preserve_eol=True)
            self.assertEqual(got, "a\r\nb\nc\r\n")
            self.assertNotIn("--keep-eol", inv.call_args.args[1])

    def test_read_bytes_base64_and_fallback(self) -> None:
        raw = b"\xff\xfe\x00hello"
        f = self.dir / "raw.bin"
        f.write_bytes(raw)
        newer = self._cli({"read-text": {"--base64", "--only"}})
        r1 = {"available": True, "ok": True, "exit_code": 0, "json": {"exitCode": 0, "data": {"base64": base64.b64encode(raw[:3]).decode(), "endOfFile": False, "nextOffset": 3}}}
        r2 = {"available": True, "ok": True, "exit_code": 0, "json": {"exitCode": 0, "data": {"base64": base64.b64encode(raw[3:]).decode(), "endOfFile": True, "nextOffset": len(raw)}}}
        with mock.patch.object(filedo_cli, "resolve", return_value=newer), \
                mock.patch.object(filedo_cli, "invoke_json", side_effect=[r1, r2]) as inv:
            self.assertEqual(filedo_cli.read_bytes(f), raw)
            for call in inv.call_args_list:
                self.assertIn("--base64", call.args[1])
                self.assertNotIn("--only", call.args[1])

        older = self._cli({"read-text": set()})
        with mock.patch.object(filedo_cli, "resolve", return_value=older):
            self.assertEqual(filedo_cli.read_bytes(f), raw)

    def test_exists_and_fallback(self) -> None:
        f = self.dir / "present.txt"
        f.write_text("x", encoding="utf-8")
        newer = self._cli({"exists": {"--resolve"}})
        with mock.patch.object(filedo_cli, "resolve", return_value=newer), \
                mock.patch.object(
                    filedo_cli,
                    "invoke_json",
                    return_value={"available": True, "ok": True, "exit_code": 0, "json": {"exitCode": 0, "data": {"paths": [{"exists": True}]}}},
                ) as inv:
            self.assertTrue(filedo_cli.exists(f, follow_links=True))
            self.assertIn("--resolve", inv.call_args.args[1])

        with mock.patch.dict(os.environ, {"FILEDO_CLI_DISABLE": "1"}):
            self.assertTrue(filedo_cli.exists(f))
            self.assertFalse(filedo_cli.exists(self.dir / "missing.txt"))

    def test_wait_for_and_fallback(self) -> None:
        newer = self._cli({"wait": {"--for"}})
        with mock.patch.object(filedo_cli, "resolve", return_value=newer), \
                mock.patch.object(
                    filedo_cli,
                    "invoke_json",
                    return_value={"available": True, "ok": True, "exit_code": 0, "json": {"exitCode": 0}},
                ) as inv:
            self.assertTrue(filedo_cli.wait_for("5ms"))
            self.assertEqual(inv.call_args.args[1], ["wait", "--for", "5ms"])

        older = self._cli({"wait": set()})
        with mock.patch.object(filedo_cli, "resolve", return_value=older), \
                mock.patch.object(filedo_cli.time, "sleep") as slp:
            self.assertTrue(filedo_cli.wait_for(0.01))
            slp.assert_called_once()

    def test_list_exclude_hidden_and_walk_gating(self) -> None:
        (self.dir / "a.txt").write_text("a", encoding="utf-8")
        (self.dir / "sub").mkdir()
        newer = self._cli({"list": {"--exclude-hidden", "--links", "--full-walk"}})
        with mock.patch.dict(os.environ, {"FILEDO_CLI_NO_SERVICE": "1"}), \
                mock.patch.object(filedo_cli, "resolve", return_value=newer), \
                mock.patch.object(
                    filedo_cli,
                    "invoke_json",
                    side_effect=[
                        {"available": True, "ok": True, "exit_code": 0, "json": {"exitCode": 0, "numbers": {"unreadableEntries": 0}, "data": {"answeredBy": "walk", "files": [{"path": "a.txt"}]}}},
                        {"available": True, "ok": True, "exit_code": 0, "json": {"exitCode": 0, "numbers": {"unreadableEntries": 0}, "data": {"answeredBy": "walk", "entries": [{"path": "sub"}]}}},
                    ],
                ) as inv:
            files = filedo_cli.list_files(self.dir, recurse=False)
            dirs = filedo_cli.list_dirs(self.dir)
            self.assertEqual([p.name for p in files], ["a.txt"])
            self.assertEqual([p.name for p in dirs], ["sub"])
            for call in inv.call_args_list:
                self.assertIn("--exclude-hidden", call.args[1])
                self.assertIn("--full-walk", call.args[1])

        older = self._cli({"list": set()})
        with mock.patch.dict(os.environ, {"FILEDO_CLI_NO_SERVICE": "1"}), \
                mock.patch.object(filedo_cli, "resolve", return_value=older), \
                mock.patch.object(filedo_cli, "invoke_json") as inv:
            files = filedo_cli.list_files(self.dir, recurse=False)
            self.assertEqual([p.name for p in files], ["a.txt"])
            inv.assert_not_called()


class ConsoleFlagsTests(unittest.TestCase):
    def test_creation_flags_follow_console_attachment(self) -> None:
        with mock.patch.object(filedo_cli, "_has_console", return_value=True):
            self.assertEqual(filedo_cli._creation_flags(), 0)
        with mock.patch.object(filedo_cli, "_has_console", return_value=False):
            want = filedo_cli._CREATE_NO_WINDOW if os.name == "nt" else 0
            self.assertEqual(filedo_cli._creation_flags(), want)

    def test_run_raw_uses_creation_flags(self) -> None:
        fake_proc = mock.Mock(returncode=0, stdout=b"{}", stderr=b"")
        with mock.patch.object(filedo_cli, "_creation_flags", return_value=0), \
                mock.patch.object(filedo_cli.subprocess, "run", return_value=fake_proc) as run:
            filedo_cli._run_raw("filedo", ["version", "--json"])
            self.assertEqual(run.call_args.kwargs["creationflags"], 0)
        with mock.patch.object(filedo_cli, "_creation_flags", return_value=123), \
                mock.patch.object(filedo_cli.subprocess, "run", return_value=fake_proc) as run:
            filedo_cli._run_raw("filedo", ["version", "--json"])
            self.assertEqual(run.call_args.kwargs["creationflags"], 123)


class ControlCharsOnlyTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        env = mock.patch.dict(os.environ, {"FILEDO_CLI_STATS_LOG": "0", "FILEDO_CLI_FRICTION_LOG": ""})
        env.start()
        self.addCleanup(env.stop)
        os.environ.pop("FILEDO_CLI_DISABLE", None)
        filedo_cli.reset_cache()
        self.addCleanup(filedo_cli.reset_cache)

    def _cli(self, opts: set[str]) -> dict:
        return {"exe": "filedo", "ops": {"read-text"}, "no_hist_ops": set(), "options": {"read-text": opts}}

    def test_predicate_accepts_control_chars_only(self) -> None:
        self.assertTrue(filedo_cli._is_control_chars_only({
            "encoding": {"name": "utf-8"},
            "broken": {
                "controlCharCount": 2,
                "controlCharLines": [1, 3],
                "invalidUtf8Count": 0,
                "replacementCount": 0,
                "strayBomCount": 0,
                "loneSurrogateCount": 0,
                "c1Count": 0,
                "nulCount": 0,
                "invalidUtf8Lines": [],
                "replacementLines": [],
                "strayBomLines": [],
                "loneSurrogateLines": [],
                "c1Lines": [],
                "nulLines": [],
                "oddUtf16Bytes": False,
            },
        }))
        self.assertTrue(filedo_cli._is_control_chars_only({
            "encoding": {"name": "ASCII"},
            "broken": {"controlCharCount": 1},
        }))

    def test_predicate_rejects_non_control_or_ambiguous_cases(self) -> None:
        cases = [
            {"encoding": {"name": ""}, "broken": {"controlCharCount": 1}},
            {"encoding": {"name": "windows-1251"}, "broken": {"controlCharCount": 1}},
            {"broken": {"controlCharCount": 1}},
            {"encoding": {"name": "utf-8"}},
            {"encoding": {"name": "utf-8"}, "broken": {}},
            {"encoding": {"name": "utf-8"}, "broken": {"controlCharCount": 0}},
            {"encoding": {"name": "utf-8"}, "broken": {"controlCharCount": True}},
            {"encoding": {"name": "utf-8"}, "broken": {"controlCharLines": [1]}},
            {"encoding": {"name": "utf-8"}, "broken": {"controlCharCount": 1, "controlCharLines": "1"}},
            {"encoding": {"name": "utf-8"}, "broken": {"controlCharCount": 1, "replacementCount": 1}},
            {"encoding": {"name": "utf-8"}, "broken": {"controlCharCount": 1, "nulCount": 1}},
            {"encoding": {"name": "utf-8"}, "broken": {"controlCharCount": 1, "c1Count": 1}},
            {"encoding": {"name": "utf-8"}, "broken": {"controlCharCount": 1, "strayBomCount": 1}},
            {"encoding": {"name": "utf-8"}, "broken": {"controlCharCount": 1, "loneSurrogateCount": 1}},
            {"encoding": {"name": "utf-8"}, "broken": {"controlCharCount": 1, "invalidUtf8Lines": [1]}},
            {"encoding": {"name": "utf-8"}, "broken": {"controlCharCount": 1, "oddUtf16Bytes": True}},
            {"encoding": {"name": "utf-8"}, "broken": {"controlCharCount": 1, "unknownField": 0}},
        ]
        for payload in cases:
            with self.subTest(payload=payload):
                self.assertFalse(filedo_cli._is_control_chars_only(payload))

    def test_readers_use_predicate(self) -> None:
        f = self.dir / "ctrl.txt"
        f.write_bytes(b"fallback\n")
        ctrl_data = {
            "text": "from-filedo\x0c",
            "lines": ["from-filedo\x0c"],
            "hasBroken": True,
            "encoding": {"name": "utf-8", "bom": False},
            "broken": {"controlCharCount": 1, "controlCharLines": [1]},
            "lineEndings": "none",
            "trailingNewline": "none",
        }
        bad_data = dict(ctrl_data, broken={"controlCharCount": 1, "replacementCount": 1})
        keep_cli = self._cli({"--only", "--keep-eol"})
        old_cli = self._cli(set())
        for cli in (keep_cli, old_cli):
            with mock.patch.object(filedo_cli, "resolve", return_value=cli), \
                    mock.patch.object(filedo_cli, "invoke_json", return_value={"available": True, "ok": True, "exit_code": 0, "json": {"exitCode": 0, "data": ctrl_data}}):
                self.assertEqual(filedo_cli.read_text(f, preserve_eol=True), "from-filedo\x0c")
            with mock.patch.object(filedo_cli, "resolve", return_value=cli), \
                    mock.patch.object(filedo_cli, "invoke_json", return_value={"available": True, "ok": True, "exit_code": 0, "json": {"exitCode": 0, "data": bad_data}}):
                self.assertEqual(filedo_cli.read_text(f, preserve_eol=True), "fallback\n")
        with mock.patch.object(filedo_cli, "resolve", return_value=old_cli), \
                mock.patch.object(filedo_cli, "invoke_json", return_value={"available": True, "ok": True, "exit_code": 0, "json": {"exitCode": 0, "data": ctrl_data}}):
            self.assertEqual(filedo_cli.read_text_lines(f), ["from-filedo\x0c"])
        with mock.patch.object(filedo_cli, "resolve", return_value=old_cli), \
                mock.patch.object(filedo_cli, "invoke_json", return_value={"available": True, "ok": True, "exit_code": 0, "json": {"exitCode": 0, "data": bad_data}}):
            self.assertEqual(filedo_cli.read_text_lines(f), ["fallback"])


if __name__ == "__main__":
    unittest.main()
