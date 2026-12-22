#!/usr/bin/env python3
"""Token usage of one robot pass whose CLI keeps the counts only in its own local session store.

Two CLIs print no totals a pass can be billed from: OpenCode (the `gemini-plan` provider, a SQLite database) and Muse
Code (the `muse` provider, a SQLite index over one `session.jsonl` per session). Both are read read-only. The third
store, agy (`gemini`), is read here only to fill and price older rows; a live pass reads it in _pass-usage.ps1.

A session belongs to a pass when its first user message carries the pass's lease id (--session), or names the ticket,
runs in the repository and was created inside the pass's time window. A pass that relaunched its child has several
sessions; their counts are summed. No match means unknown, never zero.

Used by _pass-usage.ps1 (Get-StorePassUsage) at the end of a pass and by tools/pq-usage-charts.py to fill older rows.
SZA_GEMINI_BRAIN does the same for agy. Python 3.10+ stdlib only. Prints one JSON object, or nothing when the usage is unknown; exit 0 either way, 2 on bad
arguments. Store locations: SZA_OPENCODE_DB and SZA_MUSE_HOME override the installed ones.
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import re
import sqlite3
import sys
from pathlib import Path
from typing import Any, Iterator

# A session is created a moment after the pass starts; the margin covers clock rounding in the run row.
EARLY_SECONDS = 90.0
LATE_SECONDS = 5.0
ABSOLUTE_PATH = re.compile(r"(?<![A-Za-z])[A-Za-z]:[\\/]")


def opencode_db() -> Path:
    env = os.environ.get("SZA_OPENCODE_DB")
    if env:
        return Path(env)
    data = os.environ.get("XDG_DATA_HOME")
    base = Path(data) if data else Path.home() / ".local" / "share"
    return base / "opencode" / "opencode.db"


def muse_home() -> Path:
    env = os.environ.get("SZA_MUSE_HOME")
    if env:
        return Path(env)
    data = os.environ.get("XDG_DATA_HOME")
    base = Path(data) if data else Path.home() / ".local" / "share"
    return base / "muse"


def normalize_path(value: str) -> str:
    text = str(value or "").replace("\\", "/")
    if text.startswith("//?/"):
        text = text[4:]
    return text.rstrip("/").lower()


def _connect(path: Path) -> sqlite3.Connection:
    con = sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True, timeout=5)
    con.row_factory = sqlite3.Row
    return con


def _empty() -> dict[str, Any]:
    return {"models": [], "byModel": {}, "input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0, "requests": 0, "sessions": []}


class OpenCodeStore:
    """Sessions of OpenCode 2 (`session_v2` + `session_message`)."""

    def __init__(self, db: Path | None = None) -> None:
        self.db = db or opencode_db()
        self._sessions: list[dict[str, Any]] | None = None

    def sessions(self) -> list[dict[str, Any]]:
        if self._sessions is not None:
            return self._sessions
        self._sessions = []
        if not self.db.is_file():
            return self._sessions
        try:
            con = _connect(self.db)
            try:
                prompts: dict[str, str] = {}
                for row in con.execute("select session_id, data from session_message where type = 'user' order by seq"):
                    if row["session_id"] in prompts:
                        continue
                    try:
                        prompts[row["session_id"]] = str(json.loads(row["data"]).get("text") or "")
                    except (ValueError, AttributeError):
                        continue
                for row in con.execute("select id, directory, time_created from session_v2"):
                    self._sessions.append(
                        {
                            "id": row["id"],
                            "repo": normalize_path(row["directory"]),
                            "created": float(row["time_created"] or 0) / 1000.0,
                            "prompt": prompts.get(row["id"], ""),
                        }
                    )
            finally:
                con.close()
        except sqlite3.Error:
            self._sessions = []
        return self._sessions

    def add(self, session: dict[str, Any], total: dict[str, Any]) -> None:
        try:
            con = _connect(self.db)
            try:
                rows = con.execute(
                    "select data from session_message where session_id = ? and type = 'assistant'", (session["id"],)
                ).fetchall()
            finally:
                con.close()
        except sqlite3.Error:
            return
        counted = 0
        for row in rows:
            try:
                data = json.loads(row["data"])
            except ValueError:
                continue
            tokens = data.get("tokens")
            if not isinstance(tokens, dict):
                continue
            cache = tokens.get("cache") if isinstance(tokens.get("cache"), dict) else {}
            total["input"] += int(tokens.get("input") or 0)
            # OpenCode keeps reasoning tokens apart from output; both are billed as output.
            total["output"] += int(tokens.get("output") or 0) + int(tokens.get("reasoning") or 0)
            total["cacheRead"] += int(cache.get("read") or 0)
            total["cacheWrite"] += int(cache.get("write") or 0)
            counted += 1
            model = data.get("model")
            name = str(model.get("id") or "") if isinstance(model, dict) else ""
            if name and name not in total["models"]:
                total["models"].append(name)
        if counted:
            total["requests"] += counted
            total["sessions"].append(session["id"])


class MuseStore:
    """Sessions of Muse Code (`session-index.db` + one `session.jsonl` each)."""

    def __init__(self, home: Path | None = None) -> None:
        self.home = home or muse_home()
        self._sessions: list[dict[str, Any]] | None = None

    def sessions(self) -> list[dict[str, Any]]:
        if self._sessions is not None:
            return self._sessions
        self._sessions = []
        index = self.home / "session-index.db"
        if not index.is_file():
            return self._sessions
        try:
            con = _connect(index)
            try:
                for row in con.execute(
                    "select session_id, session_log_path, workspace_root, created_at_us, model_id, first_user_prompt"
                    " from sessions"
                ):
                    self._sessions.append(
                        {
                            "id": row["session_id"],
                            "log": row["session_log_path"],
                            "repo": normalize_path(row["workspace_root"]),
                            "created": float(row["created_at_us"] or 0) / 1_000_000.0,
                            "model": str(row["model_id"] or ""),
                            "prompt": str(row["first_user_prompt"] or ""),
                        }
                    )
            finally:
                con.close()
        except sqlite3.Error:
            self._sessions = []
        return self._sessions

    @staticmethod
    def _usage_records(node: Any) -> Iterator[dict[str, Any]]:
        if isinstance(node, dict):
            if node.get("kind") == "goal_usage_attribution" and isinstance(node.get("record"), dict):
                yield node["record"]
                return
            for key, value in node.items():
                if key == "record_json" and isinstance(value, str):
                    try:
                        value = json.loads(value)
                    except ValueError:
                        continue
                yield from MuseStore._usage_records(value)
        elif isinstance(node, list):
            for value in node:
                yield from MuseStore._usage_records(value)

    def add(self, session: dict[str, Any], total: dict[str, Any]) -> None:
        seen: set[str] = set()
        counted = 0
        try:
            with open(session["log"], encoding="utf-8", errors="replace") as handle:
                for line in handle:
                    if "goal_usage_attribution" not in line:
                        continue
                    try:
                        node = json.loads(line)
                    except ValueError:
                        continue
                    for record in self._usage_records(node):
                        usage_id = str(record.get("usage_id") or "")
                        quantity = record.get("quantity")
                        if record.get("usage_family") != "provider" or not isinstance(quantity, dict):
                            continue
                        if usage_id in seen:
                            continue
                        seen.add(usage_id)
                        cached = int(quantity.get("cached_tokens") or 0)
                        # Muse counts cached tokens inside input_tokens; they are kept apart here.
                        total["input"] += max(0, int(quantity.get("input_tokens") or 0) - cached)
                        total["output"] += int(quantity.get("output_tokens") or 0)
                        total["cacheRead"] += cached
                        counted += 1
        except (OSError, TypeError):
            return
        if counted and (total["input"] or total["output"] or total["cacheRead"]):
            total["requests"] += counted
            total["sessions"].append(session["id"])
            if session["model"] and session["model"] not in total["models"]:
                total["models"].append(session["model"])


class GeminiStore:
    """Sessions of agy (`brain/<id>/.system_generated/logs/transcript_full.jsonl`), as Get-GeminiPassUsage reads them."""

    def __init__(self, brain: Path | None = None) -> None:
        env = os.environ.get("SZA_GEMINI_BRAIN")
        self.brain = brain or (Path(env) if env else Path.home() / ".gemini" / "antigravity-cli" / "brain")
        self._sessions: list[dict[str, Any]] | None = None

    def log_of(self, session_id: str) -> Path:
        return self.brain / session_id / ".system_generated" / "logs" / "transcript_full.jsonl"

    def sessions(self) -> list[dict[str, Any]]:
        if self._sessions is not None:
            return self._sessions
        self._sessions = []
        if not self.brain.is_dir():
            return self._sessions
        for folder in self.brain.iterdir():
            try:
                with open(self.log_of(folder.name), encoding="utf-8", errors="replace") as handle:
                    first = json.loads(handle.readline())
                if first.get("type") != "USER_INPUT":
                    continue
                created = datetime.datetime.fromisoformat(str(first["created_at"]).replace("Z", "+00:00")).timestamp()
            except (OSError, ValueError, KeyError, AttributeError):
                continue
            prompt = str(first.get("content") or "")
            # agy records no working directory: the repository is told by the paths the prompt names.
            self._sessions.append({"id": folder.name, "repo": None, "created": created, "prompt": prompt})
        return self._sessions

    def add(self, session: dict[str, Any], total: dict[str, Any]) -> None:
        records = []
        try:
            with open(self.log_of(session["id"]), encoding="utf-8", errors="replace") as handle:
                for line in handle:
                    if '"input_tokens"' not in line:
                        continue
                    try:
                        record = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(record, dict) and record.get("input_tokens") is not None:
                        records.append(record)
        except OSError:
            return
        if not records:
            return
        # A compaction record names no model: it is priced at the nearest preceding one.
        last = next((str(r["model"]) for r in records if r.get("model")), "")
        for record in records:
            name = str(record.get("model") or "")
            if name:
                last = name
                if name not in total["models"]:
                    total["models"].append(name)
            split = total["byModel"].setdefault(
                name or last, {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0})
            for field, source in (("input", "input_tokens"), ("output", "output_tokens"),
                                  ("cacheRead", "cache_read_tokens")):
                value = int(record.get(source) or 0)
                total[field] += value
                split[field] += value
        total["requests"] += len(records)
        total["sessions"].append(session["id"])


STORES = {"opencode": OpenCodeStore, "muse": MuseStore, "gemini": GeminiStore}


def find_usage(
    store: OpenCodeStore | MuseStore,
    *,
    ticket: str = "",
    repo: str = "",
    since: float = 0.0,
    until: float = 0.0,
    session: str = "",
    claimed: set[str] | None = None,
) -> dict[str, Any] | None:
    """Summed usage of the sessions that belong to one pass, or None when none can be told apart."""
    candidates = [s for s in store.sessions() if not claimed or s["id"] not in claimed]
    low = since - EARLY_SECONDS if since else 0.0
    high = until + LATE_SECONDS if until else float("inf")
    matched: list[dict[str, Any]] = []
    if session:
        pattern = re.compile(r"(?<![\w-])" + re.escape(session) + r"(?![\w-])")
        matched = [s for s in candidates if low <= s["created"] <= high and pattern.search(s["prompt"])]
    if not matched and ticket and repo and since:
        pattern = re.compile(r"(?<![\w-])" + re.escape(ticket) + r"(?![\w-])")
        wanted = normalize_path(repo)
        named = [s for s in candidates if low <= s["created"] <= high and pattern.search(s["prompt"])]
        inside = re.compile(re.escape(wanted) + r"(?![\w-])")
        matched = [
            s for s in named
            if (s["repo"] == wanted if s["repo"] is not None
                else inside.search(re.sub(r"/+", "/", s["prompt"].replace("\\", "/")).lower()))
        ]
        # An early agy prompt names no path at all: it is taken only when it is the one session it can be.
        if not matched and len(named) == 1 and named[0]["repo"] is None and not ABSOLUTE_PATH.search(named[0]["prompt"]):
            matched = named
    if not matched:
        return None
    total = _empty()
    for item in matched:
        store.add(item, total)
    if not total["requests"]:
        return None
    return {
        "model": "+".join(total["models"]),
        "input": total["input"],
        "output": total["output"],
        "cacheRead": total["cacheRead"],
        "cacheWrite": total["cacheWrite"],
        "requests": total["requests"],
        "complete": False,
        "session": "+".join(total["sessions"]),
        "byModel": total["byModel"],
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Token usage of one pass from a CLI's own session store.")
    parser.add_argument("--store", required=True, choices=sorted(STORES))
    parser.add_argument("--session", default="", help="The pass's lease id, as injected into the prompt")
    parser.add_argument("--ticket", default="")
    parser.add_argument("--repo", default="")
    parser.add_argument("--since", type=float, default=0.0, help="Pass start, Unix seconds")
    parser.add_argument("--until", type=float, default=0.0, help="Pass end, Unix seconds (0 = open)")
    args = parser.parse_args(argv)
    usage = find_usage(
        STORES[args.store](),
        ticket=args.ticket,
        repo=args.repo,
        since=args.since,
        until=args.until,
        session=args.session,
    )
    if usage is not None:
        print(json.dumps(usage))
    return 0


if __name__ == "__main__":
    sys.exit(main())
