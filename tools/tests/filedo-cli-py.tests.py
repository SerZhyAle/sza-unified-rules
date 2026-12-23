"""Tests for tools/lib/filedo_cli.py statistics rows (CANONR-0807).

Cases: an unavailable FileDO and an exec error both write an untimed (ms=null)
fallback row. Touches only a temporary directory.
"""

from __future__ import annotations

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


if __name__ == "__main__":
    unittest.main()
