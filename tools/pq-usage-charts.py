#!/usr/bin/env python3
"""Incremental PQ provider, model, and project usage/success HTML dashboard.

Reads portfolio run records (`runs.jsonl`), maintains an incremental JSON history
store (`pq-usage-history.json`) so rotated/pruned records remain preserved, and
renders a self-contained offline HTML dashboard with interactive SVG charts
across days, providers, models, projects, durations, status-change outcomes,
tokens and list-price cost.

A pass recorded without usage is filled from its CLI's own session store
(harness/batch/store_usage.py: agy, OpenCode, Muse). A pass with usage but no cost
is priced at build time from harness/batch/model-prices.json; --no-backfill turns
both off. Unknown usage or price stays unknown, never zero.

Usage made elsewhere (a work laptop) is imported from <portfolio-root>/external/*.json,
written there by claude-usage-export.ps1. Those rows are interactive sessions: they
count in passes, tokens and cost, and are left out of every success rate.

Python 3.10+ stdlib only. Exit codes:
  0  report generated successfully
  2  invalid arguments or missing input file
  3  another run holds the history lock (it writes the same report); nothing was changed
"""

from __future__ import annotations

import argparse
import contextlib
import importlib.util
import json
import os
import re
import sys
import tempfile
import time
import webbrowser
from datetime import datetime
from pathlib import Path
from typing import Any, Iterator

SCHEMA_VERSION = 2


def _load_filedo_cli() -> Any:
    mod = sys.modules.get("sza_filedo_cli")
    if mod is not None:
        return mod
    helper = Path(__file__).resolve().parent / "lib" / "filedo_cli.py"
    if not helper.is_file():
        return None
    spec = importlib.util.spec_from_file_location("sza_filedo_cli", helper)
    if spec is None or spec.loader is None:
        return None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["sza_filedo_cli"] = mod
    spec.loader.exec_module(mod)
    return mod


def _fd_read_text(path: Path, encoding: str = "utf-8-sig") -> str:
    fd = _load_filedo_cli()
    if fd is not None:
        return fd.read_text(path, encoding=encoding)
    return path.read_text(encoding=encoding)


def _fd_read_text_lines(path: Path, head: int = 0, encoding: str = "utf-8-sig", errors: str = "strict") -> list[str]:
    fd = _load_filedo_cli()
    if fd is not None:
        return fd.read_text_lines(path, head=head, encoding=encoding, errors=errors)
    with path.open("r", encoding=encoding, errors=errors) as fh:
        lines: list[str] = []
        for idx, line in enumerate(fh):
            if head > 0 and idx >= head:
                break
            lines.append(line.rstrip("\r\n"))
        return lines


def _fd_mkdir(path: Path) -> None:
    fd = _load_filedo_cli()
    if fd is not None:
        fd.mkdir(path, permanent=True)
        return
    path.mkdir(parents=True, exist_ok=True)


def _fd_delete(path: Path) -> None:
    fd = _load_filedo_cli()
    if fd is not None:
        fd.delete(path, permanent=True, no_undo=True, missing_ok=True)
        return
    path.unlink(missing_ok=True)


def _fd_wait_absent(path: Path, timeout_ms: int = 100, poll_ms: int = 50) -> None:
    fd = _load_filedo_cli()
    if fd is not None:
        fd.wait_absent(path, timeout_ms=timeout_ms, poll_ms=poll_ms)
        return
    time.sleep(timeout_ms / 1000.0)


def _fd_list_dirs(root: Path) -> list[Path]:
    fd = _load_filedo_cli()
    if fd is not None:
        return fd.list_dirs(root)
    return [p for p in root.iterdir() if p.is_dir()]


def _fd_list_files(root: Path, name: str = "*", recurse: bool = True) -> list[Path]:
    fd = _load_filedo_cli()
    if fd is not None:
        return fd.list_files(root, name=name, recurse=recurse)
    return list(root.rglob(name) if recurse else root.glob(name))

CLAUDE_ALIAS_AGENTS = {"claude", "claude-api"}
CLAUDE_55_CUTOFF_DAY = "2026-12-22"
CLAUDE_55_ALIASES = {
    "opus": "claude-opus-5-5",
    "sonnet": "claude-sonnet-5-5",
    "haiku": "claude-haiku-5-5",
}
MODEL_DATE_SUFFIX_RE = re.compile(r"(?:[-@](?:20\d{6}))$")
ROBOT_PROMPT_MARKERS = (
    "sza:spec-to-audit",
    "Cross-model independent audit",
    "Rate the implementation complexity",
    "spec-queue",
)


def _pid_alive(pid: int) -> bool:
    """Whether a process with this id runs now; an id that cannot be checked counts as running."""
    if pid <= 0:
        return False
    if os.name != "nt":
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return False
        except OSError:
            return True
        return True
    # os.kill(pid, 0) terminates the process on Windows, so ask the kernel.
    import ctypes
    from ctypes import wintypes

    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    kernel32.OpenProcess.restype = wintypes.HANDLE
    kernel32.GetExitCodeProcess.argtypes = [wintypes.HANDLE, ctypes.POINTER(wintypes.DWORD)]
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    handle = kernel32.OpenProcess(0x1000, False, pid)  # PROCESS_QUERY_LIMITED_INFORMATION
    if not handle:
        return ctypes.get_last_error() != 87  # ERROR_INVALID_PARAMETER: no such process
    try:
        code = wintypes.DWORD()
        if not kernel32.GetExitCodeProcess(handle, ctypes.byref(code)):
            return True
        return code.value == 259  # STILL_ACTIVE
    finally:
        kernel32.CloseHandle(handle)


def _lock_text(lock_path: Path) -> str:
    try:
        return lock_path.read_text(encoding="ascii", errors="ignore").strip()
    except OSError:
        return ""


def _lock_holder_alive(lock_path: Path) -> bool:
    first = _lock_text(lock_path).split(" ", 1)[0]
    return first.isdigit() and _pid_alive(int(first))


def _lock_timeout_sec() -> float:
    try:
        return max(0.0, float(os.environ.get("SZA_PQ_CHARTS_LOCK_TIMEOUT", "15")))
    except ValueError:
        return 15.0


@contextlib.contextmanager
def history_lock(
    history_path: Path, timeout_sec: float = 15.0, stale_sec: float = 120.0, max_hold_sec: float = 3600.0
) -> Iterator[None]:
    """Cross-process exclusive lock guarding history read-merge-write cycles.

    A lock older than stale_sec is taken over only when its process is gone: on a loaded computer a run
    took over 7 minutes. Past max_hold_sec it is taken over anyway, because a process id gets reused.
    """
    lock_path = history_path.with_name(history_path.name + ".lock")
    _fd_mkdir(history_path.parent)
    deadline = time.monotonic() + timeout_sec
    fd: int | None = None
    own = ""
    while True:
        try:
            fd = os.open(str(lock_path), os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            own = f"{os.getpid()} {time.time():.3f}"
            os.write(fd, f"{own}\n".encode("ascii"))
            os.close(fd)
            fd = None
            break
        except FileExistsError:
            try:
                age = time.time() - lock_path.stat().st_mtime
                if age > max_hold_sec or (age > stale_sec and not _lock_holder_alive(lock_path)):
                    _fd_delete(lock_path)
                    continue
            except OSError:
                continue
            if time.monotonic() >= deadline:
                raise TimeoutError(f"timed out waiting for history lock: {lock_path}")
            _fd_wait_absent(lock_path, timeout_ms=100, poll_ms=50)
    try:
        yield
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass
        # A lock that was taken over belongs to the other run now.
        if _lock_text(lock_path) == own:
            try:
                _fd_delete(lock_path)
            except OSError:
                pass


def resolve_claude_model(agent: str, model: str, um: str, day: str) -> str:
    """Resolve bare Claude aliases (opus/sonnet/haiku) to concrete versions.

    Uses usage.model first so future versions (e.g. 5.6) stay separated automatically,
    and pins historical alias rows on or before 2026-12-22 to 5.5.
    """
    if agent not in CLAUDE_ALIAS_AGENTS:
        return model
    low = model.strip().lower()
    if low not in CLAUDE_55_ALIASES:
        return model
    if um:
        parts = [MODEL_DATE_SUFFIX_RE.sub("", p.strip()) for p in um.split("+") if p.strip()]
        preferred = [p for p in parts if f"-{low}-" in p.lower() or p.lower().endswith(f"-{low}")]
        if preferred:
            return preferred[0]
        claude_parts = [p for p in parts if p.lower().startswith("claude-")]
        if claude_parts:
            return claude_parts[0]
    if day and day <= CLAUDE_55_CUTOFF_DAY:
        return CLAUDE_55_ALIASES[low]
    return model

# Providers whose token counts can be read back from their CLI's own session store.
STORE_BY_AGENT = {
    "gemini-plan": "opencode",
    "muse": "muse",
    **{name: "gemini" for name in ("gemini", "gemini-claude", "gemini-neon", "gemini-argon", "gemini-carbon")},
}
TOKEN_FIELDS = ("tin", "tout", "tcr", "tcw")
# Cost travels to the page in 1/10000 USD: many passes cost less than a cent.
COST_SCALE = 10_000

INFRA_OUTCOMES = {
    "limit-hit",
    "launch-failed",
    "claim-lost-before-launch",
    "provider-error",
    "killed",
    "halted",
    "orphaned",
}
# Ends that say nothing about the worker when the ticket status did not move (the queue rater treats them so too).
NEUTRAL_OUTCOMES = INFRA_OUTCOMES | {"idle-stall", "self-yield", "cross-audit-pass", "cross-audit-bounce", "drift-requeue", "device-wait"}
# The process died unseen: the elapsed time of the row is how long it took to notice, not work.
UNKNOWN_DURATION_OUTCOMES = {"orphaned"}
DELIVERED_STATUSES = {"Implemented", "Verified", "Archived"}
PROGRESSED_STATUSES = {"Approved", "Tactical", "In Progress"}
BLOCKED_STATUSES = {
    "BlockQuestions",
    "BlockByOtherTask",
    "BlockNeedUserTest",
    "BlockExternal",
}
FAIL_STATUSES = {"Partial", "Broken"}

CATS = ["delivered", "progressed", "blocked", "fail", "no_change", "infra", "manual"]
CAT_INDEX = {c: i for i, c in enumerate(CATS)}


def resolve_portfolio_root(arg_root: str | None) -> Path:
    if arg_root:
        return Path(arg_root)
    env_root = os.environ.get("SZA_PORTFOLIO_ROOT")
    if env_root:
        return Path(env_root)
    return Path.home() / ".sza" / "portfolio"


def classify_category(outcome: str, moved: bool, status_after: str, progressed: bool = False) -> str:
    # A status change counts however the process ended: a limit hit after the ticket was closed still delivered it.
    if moved:
        if status_after in FAIL_STATUSES:
            return "fail"
        if status_after in DELIVERED_STATUSES:
            return "delivered"
        if status_after in BLOCKED_STATUSES:
            return "blocked"
        return "progressed"
    if outcome in NEUTRAL_OUTCOMES:
        return "infra"
    if status_after in FAIL_STATUSES:
        return "fail"
    if progressed:
        return "progressed"
    return "no_change"


def safe_float(val: Any) -> float | None:
    if val is None or val == "":
        return None
    try:
        return float(val)
    except (TypeError, ValueError):
        return None


def safe_int(val: Any) -> int | None:
    if val is None or val == "":
        return None
    try:
        return int(round(float(val)))
    except (TypeError, ValueError):
        return None


def atomic_write_text(path: Path, text: str) -> None:
    _fd_mkdir(path.parent)
    fd = _load_filedo_cli()
    if fd is not None:
        fd.write_text(path, text, replace=True, encoding="utf-8", newline=None, atomic=True)
        return
    tmp = path.with_name(f"{path.name}.{os.getpid()}.tmp")
    tmp.write_text(text, encoding="utf-8")
    os.replace(tmp, path)


def normalize_run_record(raw: dict[str, Any]) -> tuple[str, dict[str, Any]] | None:
    ts = str(raw.get("finishedAt") or "").strip()
    if len(ts) < 10:
        return None
    day = ts[:10]
    agent = str(raw.get("agent") or "(none)").strip() or "(none)"
    model = str(raw.get("model") or "(none)").strip() or "(none)"
    repo = str(raw.get("repo") or "(none)").strip() or "(none)"
    tid = str(raw.get("id") or "").strip()
    pass_id = str(raw.get("pass") or "").strip()
    # A pass id alone is not unique (orphaned rows share one, and one early run reused it), so the key carries the
    # repository, the ticket and the finish time too.
    key = f"{pass_id}|{repo}|{tid}|{ts}" if pass_id else f"{ts}|{repo}|{tid}|{agent}|{model}"

    sec_f = safe_float(raw.get("seconds"))
    if sec_f is None:
        min_f = safe_float(raw.get("minutes"))
        sec_f = (min_f * 60.0) if min_f is not None else 0.0
    if sec_f < 0:
        sec_f = 0.0

    moved = bool(raw.get("moved"))
    sb = str(raw.get("statusBefore") or "(none)").strip() or "(none)"
    sa = str(raw.get("statusAfter") or "(none)").strip() or "(none)"
    outcome = str(raw.get("outcome") or "(none)").strip() or "(none)"
    progressed = bool(raw.get("progressed"))
    cat = classify_category(outcome, moved, sa, progressed)

    cost_f = safe_float(raw.get("costUsd"))
    if cost_f is not None and cost_f < 0:
        cost_f = None
    usage = raw.get("usage") if isinstance(raw.get("usage"), dict) else {}
    um = str(usage.get("model") or "")
    model = resolve_claude_model(agent, model, um, day)
    req = safe_int(usage.get("requests"))
    tokens = [safe_int(usage.get(k)) for k in ("input", "output", "cacheRead", "cacheWrite")]
    has_tokens = any(t is not None for t in tokens)
    cx = str(raw.get("complexity") or "").strip()

    rec: dict[str, Any] = {
        "ts": ts,
        "day": day,
        "id": tid,
        "pass": pass_id,
        "agent": agent,
        "model": model,
        "repo": repo,
        "sec": round(sec_f, 1),
        "moved": moved,
        "sb": sb,
        "sa": sa,
        "out": outcome,
        "cat": cat,
        "cost": round(cost_f, 4) if cost_f is not None else None,
        "req": req,
        "cx": cx,
    }
    if progressed:
        rec["progressed"] = True
    if has_tokens:
        for field, value in zip(TOKEN_FIELDS, tokens):
            rec[field] = max(0, value or 0)
        rec["um"] = str(usage.get("model") or "")
        rec["sid"] = str(usage.get("session") or "")
    return key, rec


def load_history(
    history_path: Path, rebuild: bool
) -> tuple[
    dict[str, dict[str, Any]],
    str,
    dict[str, list[int]],
    dict[str, dict[str, Any]],
    dict[str, list[int]],
]:
    if rebuild or not history_path.is_file():
        return {}, "", {}, {}, {}
    try:
        data = json.loads(_fd_read_text(history_path, encoding="utf-8-sig"))
    except (OSError, ValueError):
        return {}, "", {}, {}, {}
    saved_since = str(data.get("since") or "").strip()
    if saved_since:
        try:
            datetime.strptime(saved_since, "%Y-%m-%d")
        except ValueError:
            saved_since = ""
    raw_cache = data.get("localClaudeFiles")
    file_cache: dict[str, list[int]] = {}
    if isinstance(raw_cache, dict):
        for k, v in raw_cache.items():
            if isinstance(k, str) and isinstance(v, list) and len(v) in (2, 3):
                try:
                    file_cache[k] = [int(x) for x in v]
                except (TypeError, ValueError):
                    continue
    raw_tickets = data.get("tickets")
    tickets: dict[str, dict[str, Any]] = {}
    if isinstance(raw_tickets, dict):
        for k, v in raw_tickets.items():
            if isinstance(k, str) and isinstance(v, dict) and v.get("repo"):
                tickets[k] = v
    raw_tcache = data.get("ticketFileCache")
    ticket_file_cache: dict[str, list[int]] = {}
    if isinstance(raw_tcache, dict):
        for k, v in raw_tcache.items():
            if isinstance(k, str) and isinstance(v, list) and len(v) == 3:
                try:
                    ticket_file_cache[k] = [int(v[0]), int(v[1]), int(v[2])]
                except (TypeError, ValueError):
                    continue
    records = data.get("records")
    if not isinstance(records, dict):
        return {}, saved_since, file_cache, tickets, ticket_file_cache
    out: dict[str, dict[str, Any]] = {}
    for k, v in records.items():
        if isinstance(k, str) and isinstance(v, dict) and v.get("day"):
            out[k] = v
    return out, saved_since, file_cache, tickets, ticket_file_cache


DATE_DAY_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
CX_LINE_RE = re.compile(r"^\s*\*\*Complexity:\*\*\s*(.+?)\s*$", re.IGNORECASE)
CX_NUM_RE = re.compile(r"^(?P<n>\d{1,3})(?:\s+pinned)?(?:\s+-.*)?$", re.IGNORECASE)
CX_WORD_MAP = (
    (re.compile(r"^(?:light|лёгкий|легкий)\b", re.IGNORECASE), 15),
    (re.compile(r"^(?:medium|средний)\b", re.IGNORECASE), 50),
    (re.compile(r"^(?:hard|сложный)\b", re.IGNORECASE), 80),
)


def parse_ticket_complexity(md_path: Path) -> int:
    """Parse **Complexity:** in first 40 lines and normalize to 0..100 (-1 if unknown).

    Single-digit legacy scale (0..9 / 1..10) is multiplied by 10 to sum with 0..100 grades.
    """
    try:
        for line in _fd_read_text_lines(md_path, head=40, encoding="utf-8-sig", errors="ignore"):
            m = CX_LINE_RE.match(line)
            if not m:
                continue
            val = m.group(1).strip()
            nm = CX_NUM_RE.match(val)
            if nm:
                digits = nm.group("n")
                n = int(digits)
                if len(digits) == 1:
                    return n * 10
                return n if 0 <= n <= 100 else -1
            for rx, grade in CX_WORD_MAP:
                if rx.match(val):
                    return grade
            return -1
    except OSError:
        return -1
    return -1


def _valid_day(val: Any) -> str:
    s = str(val or "").strip()[:10]
    return s if DATE_DAY_RE.match(s) else ""


def _repo_ledger_paths(rpath: Path) -> tuple[Path, Path]:
    specs_dir = "PLAN"
    j_rel = ""
    ja_rel = ""
    prof_path = rpath / ".sza-profile.json"
    if prof_path.is_file():
        try:
            prof = json.loads(_fd_read_text(prof_path, encoding="utf-8-sig"))
            paths = prof.get("paths") if isinstance(prof, dict) else None
            if isinstance(paths, dict):
                if paths.get("specsDir"):
                    specs_dir = str(paths["specsDir"]).rstrip("/\\") or "PLAN"
                if paths.get("journal"):
                    j_rel = str(paths["journal"])
                if paths.get("journalArchive"):
                    ja_rel = str(paths["journalArchive"])
        except (OSError, ValueError):
            pass
    if not j_rel:
        j_rel = f"{specs_dir}/spec-catalog.jsonl"
    if not ja_rel:
        ja_rel = f"{specs_dir}/spec-catalog-archive.jsonl"
    return rpath / j_rel, rpath / ja_rel


def collect_tickets(
    tickets: dict[str, dict[str, Any]],
    ticket_file_cache: dict[str, list[int]],
    portfolio_root: Path,
) -> tuple[int, int]:
    """Incrementally collect created/archived tickets and normalized 0..100 complexity."""
    added = updated = 0
    for rkey, rpath_str in sorted(repo_paths(portfolio_root).items()):
        rpath = Path(rpath_str)
        if not rpath.is_dir():
            continue
        journal_path, archive_path = _repo_ledger_paths(rpath)
        for ledger in (archive_path, journal_path):
            if not ledger.is_file():
                continue
            try:
                with ledger.open("r", encoding="utf-8-sig", errors="replace") as fh:
                    for line in fh:
                        line = line.strip()
                        if not line:
                            continue
                        try:
                            o = json.loads(line)
                        except ValueError:
                            continue
                        if not isinstance(o, dict):
                            continue
                        tid = str(o.get("id") or "").strip()
                        if not tid:
                            continue
                        tkey = f"{rkey}:{tid}"
                        prev = tickets.get(tkey)
                        created_day = _valid_day(o.get("created"))
                        status = str(o.get("status") or "").strip()
                        archived_day = ""
                        if status == "Archived":
                            archived_day = _valid_day(o.get("closed_at")) or _valid_day(o.get("updated"))

                        cx = -1
                        file_rel = str(o.get("file") or "").strip()
                        if file_rel:
                            md_path = rpath / file_rel
                            ck = f"{rkey}|{file_rel}"
                            if md_path.is_file():
                                try:
                                    st = md_path.stat()
                                    mns, sz = int(st.st_mtime_ns), int(st.st_size)
                                    cached = ticket_file_cache.get(ck)
                                    if cached and cached[0] == mns and cached[1] == sz:
                                        cx = int(cached[2])
                                    else:
                                        cx = parse_ticket_complexity(md_path)
                                        ticket_file_cache[ck] = [mns, sz, cx]
                                except OSError:
                                    cx = int(prev.get("cx", -1)) if prev else -1
                            elif prev is not None:
                                cx = int(prev.get("cx", -1))
                        elif prev is not None:
                            cx = int(prev.get("cx", -1))

                        entry = {
                            "repo": rkey,
                            "c": created_day,
                            "a": archived_day,
                            "st": status,
                            "cx": cx,
                        }
                        if prev is None:
                            tickets[tkey] = entry
                            added += 1
                        elif prev != entry:
                            tickets[tkey] = entry
                            updated += 1
            except OSError:
                continue
    return added, updated


def build_ticket_block(
    tickets: dict[str, dict[str, Any]], since_cutoff: str
) -> dict[str, Any]:
    visible: list[dict[str, Any]] = []
    for t in tickets.values():
        c = str(t.get("c") or "")
        a = str(t.get("a") or "")
        if since_cutoff:
            if not ((c and c >= since_cutoff) or (a and a >= since_cutoff)):
                continue
        if not c and not a:
            continue
        visible.append(t)

    days_set: set[str] = set()
    projs_set: set[str] = set()
    for t in visible:
        projs_set.add(str(t.get("repo") or "(none)"))
        c = str(t.get("c") or "")
        a = str(t.get("a") or "")
        if c:
            days_set.add(c)
        if a:
            days_set.add(a)
    t_days = sorted(days_set)
    t_projs = sorted(projs_set)
    d_idx = {d: i for i, d in enumerate(t_days)}
    p_idx = {p: i for i, p in enumerate(t_projs)}
    rows = [
        [
            p_idx[str(t.get("repo") or "(none)")],
            d_idx.get(str(t.get("c") or ""), -1),
            d_idx.get(str(t.get("a") or ""), -1),
            int(t.get("cx", -1)),
        ]
        for t in visible
    ]
    return {"days": t_days, "projects": t_projs, "rows": rows}


def parse_since_arg(raw: str | None) -> tuple[str | None, str | None]:
    """Return (normalized_since, error_message).

    normalized_since is:
      None       -> flag omitted (keep stored cutoff)
      ""         -> clear cutoff (all/none/"")
      YYYY-MM-DD -> validated inclusive lower bound
    """
    if raw is None:
        return None, None
    s = raw.strip()
    if not s or s.lower() in ("all", "none"):
        return "", None
    try:
        dt = datetime.strptime(s, "%Y-%m-%d")
    except ValueError:
        return None, f"invalid --since='{raw}' (expected YYYY-MM-DD or 'all')"
    return dt.strftime("%Y-%m-%d"), None


def keep_backfill(prev: dict[str, Any], rec: dict[str, Any]) -> None:
    """A run row without usage never erases what was read from a session store (which may be pruned since)."""
    if "tin" in rec:
        if rec.get("cost") is None and prev.get("cost") is not None:
            rec["cost"] = prev["cost"]
        return
    if prev.get("src") != "store":
        return
    for field in (*TOKEN_FIELDS, "req", "um", "sid", "cost", "src"):
        if field in prev:
            rec[field] = prev[field]


def repo_paths(portfolio_root: Path) -> dict[str, str]:
    try:
        data = json.loads(_fd_read_text(portfolio_root / "repos.json", encoding="utf-8-sig"))
        return {
            str(r["key"]): str(r["path"])
            for r in data.get("repos", [])
            if isinstance(r, dict) and r.get("key") and r.get("path")
        }
    except (OSError, ValueError, AttributeError):
        return {}


def price_usage(prices: dict[str, Any], usage: dict[str, Any]) -> float | None:
    """List price in USD of an aggregated token count (longest model-id prefix wins), or None when unknown."""
    model = str(usage.get("model") or "")
    split = usage.get("byModel")
    if split:
        parts = [price_usage(prices, {**tokens, "model": name}) for name, tokens in split.items()]
        return None if any(part is None for part in parts) else sum(parts)
    best = ""
    for name in prices:
        if (model == name or model.startswith(name + "-") or model.startswith(name + "@")) and len(name) > len(best):
            best = name
    if not best or "+" in model:
        return None
    rates = prices[best]
    # A long-prompt tier is decided per request; a sum of requests cannot be priced.
    if "longPromptOver" in rates:
        return None
    total = 0.0
    for tokens_key, rate_key in (("input", "input"), ("output", "output"), ("cacheRead", "cacheRead"),
                                 ("cacheWrite", "cacheWrite")):
        tokens = usage.get(tokens_key) or 0
        if not tokens:
            continue
        rate = rates.get(rate_key)
        if rate is None:
            return None
        total += tokens * float(rate)
    return total / 1_000_000.0


def load_prices(batch: Path) -> dict[str, Any]:
    try:
        return json.loads(_fd_read_text(batch / "model-prices.json", encoding="utf-8-sig"))["models"]
    except (OSError, ValueError, KeyError):
        return {}


def backfill_usage(records: dict[str, dict[str, Any]], portfolio_root: Path) -> int:
    """Fill usage of passes recorded without it from the CLI's session store. Returns how many were filled."""
    wanted = [
        r for r in records.values()
        if r.get("agent") in STORE_BY_AGENT and "tin" not in r and r.get("id") and r.get("ts")
    ]
    # A gemini pass that mixed models was priced only if every record's rate was known: price it again per record.
    mixed = [
        r for r in records.values()
        if r.get("cost") is None and "+" in str(r.get("um") or "") and r.get("sid")
        and STORE_BY_AGENT.get(str(r.get("agent"))) == "gemini"
    ]
    if not wanted and not mixed:
        return 0
    batch = Path(__file__).resolve().parent / "harness" / "batch"
    sys.path.insert(0, str(batch))
    try:
        import store_usage
    except ImportError:
        print(f"pq-usage-charts: store_usage.py not found in {batch}; no backfill", file=sys.stderr)
        return 0
    prices = load_prices(batch)
    stores = {name: store_usage.STORES[name]() for name in set(STORE_BY_AGENT.values())}
    for rec in mixed:
        total = store_usage._empty()
        stores["gemini"].add({"id": str(rec["sid"])}, total)
        same = (total["input"], total["output"], total["cacheRead"]) == (rec["tin"], rec["tout"], rec["tcr"])
        cost = price_usage(prices, total) if total["requests"] and same else None
        if cost is not None:
            rec["cost"] = round(cost, 4)
    paths = repo_paths(portfolio_root)
    # A session already counted on one row is never counted on a second one.
    claimed = {s for r in records.values() for s in str(r.get("sid") or "").split("+") if s}
    filled = 0
    for rec in wanted:
        repo = paths.get(str(rec.get("repo")))
        if not repo:
            continue
        try:
            until = datetime.fromisoformat(str(rec["ts"])).timestamp()
        except ValueError:
            continue
        usage = store_usage.find_usage(
            stores[STORE_BY_AGENT[rec["agent"]]],
            ticket=str(rec["id"]),
            repo=repo,
            since=until - (safe_float(rec.get("sec")) or 0.0),
            until=until,
            claimed=claimed,
        )
        if usage is None:
            continue
        rec["tin"], rec["tout"] = usage["input"], usage["output"]
        rec["tcr"], rec["tcw"] = usage["cacheRead"], usage["cacheWrite"]
        rec["req"] = usage["requests"]
        rec["um"] = usage["model"]
        rec["sid"] = usage["session"]
        claimed.update(usage["session"].split("+"))
        cost = price_usage(prices, usage)
        rec["cost"] = round(cost, 4) if cost is not None else None
        rec["src"] = "store"
        filled += 1
    return filled


def _claude_repo_label(dir_name: str, slug_map: dict[str, str]) -> str:
    mapped = slug_map.get(dir_name.lower())
    if mapped:
        return mapped
    if dir_name.lower().startswith("c--users-"):
        return "(scratch)"
    m = re.match(r"^[A-Za-z]--(?:(?:WINDOWS|WEB|ANDROID|MIX)-)?(.+)$", dir_name, re.IGNORECASE)
    if m:
        return m.group(1)
    return dir_name


def _is_robot_claude_session(path: Path) -> bool:
    if not path.is_file():
        return False
    first_user: str | None = None
    try:
        with path.open("r", encoding="utf-8", errors="ignore") as fh:
            for line in fh:
                if first_user is None and '"type":"user"' in line or (first_user is None and '"type": "user"' in line):
                    try:
                        o = json.loads(line)
                    except ValueError:
                        o = None
                    if isinstance(o, dict) and o.get("type") == "user":
                        msg = o.get("message")
                        c = msg.get("content") if isinstance(msg, dict) else None
                        txt = c if isinstance(c, str) else json.dumps(c, ensure_ascii=False)[:400]
                        first_user = txt.lstrip()[:400]
                        if any(marker in first_user for marker in ROBOT_PROMPT_MARKERS):
                            return True
                if '"glm' in line.lower() and '"model"' in line:
                    try:
                        o = json.loads(line)
                    except ValueError:
                        continue
                    msg = o.get("message") if isinstance(o, dict) else None
                    m = str(msg.get("model") or "") if isinstance(msg, dict) else ""
                    if m.lower().startswith("glm"):
                        return True
    except OSError:
        return False
    return False


def _parse_claude_jsonl_usage(path: Path) -> dict[tuple[str, str, bool], dict[str, Any]]:
    """Deduplicate assistant usage by requestId inside one Claude JSONL transcript."""
    best_by_req: dict[str, tuple[int, str, str, str, bool, dict[str, int]]] = {}
    line_idx = 0
    try:
        with path.open("r", encoding="utf-8", errors="ignore") as fh:
            for line in fh:
                line_idx += 1
                if '"usage"' not in line or '"model"' not in line:
                    continue
                try:
                    o = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(o, dict):
                    continue
                msg = o.get("message")
                if not isinstance(msg, dict):
                    continue
                model = str(msg.get("model") or "").strip()
                if not model or model == "<synthetic>":
                    continue
                u = msg.get("usage")
                if not isinstance(u, dict):
                    continue
                tin = max(0, safe_int(u.get("input_tokens")) or 0)
                tout = max(0, safe_int(u.get("output_tokens")) or 0)
                tcr = max(0, safe_int(u.get("cache_read_input_tokens")) or 0)
                cc = u.get("cache_creation")
                if isinstance(cc, dict):
                    cw5 = max(0, safe_int(cc.get("ephemeral_5m_input_tokens")) or 0)
                    cw1 = max(0, safe_int(cc.get("ephemeral_1h_input_tokens")) or 0)
                    raw_cc = max(0, safe_int(u.get("cache_creation_input_tokens")) or 0)
                    if cw5 + cw1 == 0 and raw_cc > 0:
                        cw5 = raw_cc
                else:
                    cw5 = max(0, safe_int(u.get("cache_creation_input_tokens")) or 0)
                    cw1 = 0
                tot = tin + tout + tcr + cw5 + cw1
                ts = str(o.get("timestamp") or "").strip()
                if len(ts) < 10:
                    continue
                day = ts[:10]
                is_long = (tin + tcr + cw5 + cw1) > 100_000
                rid = str(o.get("requestId") or msg.get("id") or f"line-{line_idx}")
                prev = best_by_req.get(rid)
                if prev is None or tot > prev[0]:
                    best_by_req[rid] = (
                        tot,
                        ts,
                        day,
                        model,
                        is_long,
                        {
                            "input": tin,
                            "output": tout,
                            "cacheRead": tcr,
                            "cacheWrite5m": cw5,
                            "cacheWrite1h": cw1,
                        },
                    )
    except OSError:
        return {}

    grouped: dict[tuple[str, str, bool], dict[str, Any]] = {}
    for _, ts, day, model, is_long, counts in best_by_req.values():
        gk = (day, model, is_long)
        entry = grouped.get(gk)
        if entry is None:
            entry = {
                "ts": ts,
                "input": 0,
                "output": 0,
                "cacheRead": 0,
                "cacheWrite5m": 0,
                "cacheWrite1h": 0,
                "requests": 0,
            }
            grouped[gk] = entry
        if ts > entry["ts"]:
            entry["ts"] = ts
        entry["input"] += counts["input"]
        entry["output"] += counts["output"]
        entry["cacheRead"] += counts["cacheRead"]
        entry["cacheWrite5m"] += counts["cacheWrite5m"]
        entry["cacheWrite1h"] += counts["cacheWrite1h"]
        entry["requests"] += 1
    return grouped


def merge_local_claude(
    records: dict[str, dict[str, Any]],
    file_cache: dict[str, list[int]],
    claude_root: Path,
    portfolio_root: Path,
    prices: dict[str, Any],
) -> tuple[int, int]:
    """Ingest local interactive Claude Code sessions (including subagents/workflows).

    Skips robot passes already logged in runs.jsonl and uses file mtime+size caching
    so repeat runs stay fast. Deleted JSONL files leave their history rows intact.
    """
    added = updated = 0
    if not claude_root.is_dir():
        return added, updated

    slug_map: dict[str, str] = {}
    for rkey, rpath in repo_paths(portfolio_root).items():
        clean = rpath.rstrip("\\/")
        slug = clean.replace(":", "-").replace("\\", "-").replace("/", "-").replace("_", "-").lower()
        slug_map[slug] = rkey

    robot_cache: dict[tuple[str, str], bool] = {}

    def is_robot_session(proj_dir: Path, session_stem: str) -> bool:
        ck = (proj_dir.name, session_stem)
        if ck not in robot_cache:
            parent_file = proj_dir / f"{session_stem}.jsonl"
            try:
                p_rel = str(parent_file.relative_to(claude_root)).replace("\\", "/")
                pst = parent_file.stat()
                pmns, psz = int(pst.st_mtime_ns), int(pst.st_size)
                cached = file_cache.get(p_rel)
                if cached and cached[0] == pmns and cached[1] == psz:
                    robot_cache[ck] = len(cached) >= 3 and cached[2] == 1
                else:
                    is_rob = _is_robot_claude_session(parent_file)
                    robot_cache[ck] = is_rob
                    if is_rob:
                        file_cache[p_rel] = [pmns, psz, 1]
            except OSError:
                robot_cache[ck] = False
        return robot_cache[ck]

    for proj_dir in sorted(_fd_list_dirs(claude_root)):
        if not proj_dir.is_dir():
            continue
        if "appdata-local-temp" in proj_dir.name.lower():
            continue
        repo = _claude_repo_label(proj_dir.name, slug_map)
        for fp in _fd_list_files(proj_dir, name="*.jsonl", recurse=True):
            if not fp.is_file():
                continue
            try:
                rel_in_proj = fp.relative_to(proj_dir)
                parts = rel_in_proj.parts
                st = fp.stat()
            except OSError:
                continue

            if len(parts) == 1:
                if is_robot_session(proj_dir, fp.stem):
                    continue
            elif len(parts) >= 2 and parts[1] == "subagents":
                if is_robot_session(proj_dir, parts[0]):
                    continue

            rel = str(fp.relative_to(claude_root)).replace("\\", "/")
            sig = [int(st.st_mtime_ns), int(st.st_size), 0]
            cached = file_cache.get(rel)
            if cached and cached[0] == sig[0] and cached[1] == sig[1] and (len(cached) < 3 or cached[2] == 0):
                continue

            grouped = _parse_claude_jsonl_usage(fp)
            file_key = rel[:-6] if rel.endswith(".jsonl") else rel
            for (day, model, is_long), count in grouped.items():
                key = f"local|claude|{repo}|{file_key}|{day}|{model}|{int(is_long)}"
                prev = records.get(key)
                if prev is not None and int(prev.get("req") or 0) >= count["requests"]:
                    continue
                cost = price_external(prices, model, count, is_long)
                records[key] = {
                    "ts": count["ts"],
                    "day": day,
                    "id": "",
                    "pass": "",
                    "agent": "claude",
                    "model": model,
                    "repo": repo,
                    "sec": 0,
                    "moved": False,
                    "sb": "(none)",
                    "sa": "(none)",
                    "out": "manual",
                    "cat": "manual",
                    "cost": round(cost, 4) if cost is not None else None,
                    "req": count["requests"],
                    "cx": "",
                    "tin": count["input"],
                    "tout": count["output"],
                    "tcr": count["cacheRead"],
                    "tcw": count["cacheWrite5m"] + count["cacheWrite1h"],
                    "src": "local-claude",
                }
                added += prev is None
                updated += prev is not None
            file_cache[rel] = sig

    return added, updated


def merge_external(records: dict[str, dict[str, Any]], folder: Path, prices: dict[str, Any]) -> tuple[int, int]:
    """Upsert interactive sessions exported on another machine. Returns (added, updated)."""
    added = updated = 0
    if not folder.is_dir():
        return added, updated
    for path in sorted(_fd_list_files(folder, name="*.json", recurse=False)):
        try:
            data = json.loads(_fd_read_text(path, encoding="utf-8-sig"))
            rows = data["rows"] if data.get("schema") == 1 else None
        except (OSError, ValueError, KeyError, AttributeError):
            rows = None
        if not isinstance(rows, list):
            print(f"pq-usage-charts: not a usage export, skipped: {path}", file=sys.stderr)
            continue
        repo = str(data.get("project") or "external")
        agent = str(data.get("agent") or "claude")
        for row in rows:
            ts = str(row.get("ts") or "")
            model = str(row.get("model") or "(none)")
            if len(ts) < 10:
                continue
            key = f"ext|{repo}|{row.get('session')}|{ts[:10]}|{model}|{int(bool(row.get('long')))}"
            count = {f: safe_int(row.get(f)) or 0
                     for f in ("input", "output", "cacheRead", "cacheWrite5m", "cacheWrite1h", "requests")}
            prev = records.get(key)
            # Exports overlap, and an older one must not shrink a session a newer one has seen grow.
            if prev is not None and prev.get("req", 0) >= count["requests"]:
                continue
            cost = price_external(prices, model, count, bool(row.get("long")))
            records[key] = {
                "ts": ts, "day": ts[:10], "id": "", "pass": "", "agent": agent, "model": model, "repo": repo,
                "sec": 0, "moved": False, "sb": "(none)", "sa": "(none)", "out": "manual", "cat": "manual",
                "cost": round(cost, 4) if cost is not None else None, "req": count["requests"], "cx": "",
                "tin": count["input"], "tout": count["output"], "tcr": count["cacheRead"],
                "tcw": count["cacheWrite5m"] + count["cacheWrite1h"],
            }
            added += prev is None
            updated += prev is not None
    return added, updated


def price_external(prices: dict[str, Any], model: str, count: dict[str, int], long: bool) -> float | None:
    best = ""
    for name in prices:
        if (model == name or model.startswith(name + "-") or model.startswith(name + "@")) and len(name) > len(best):
            best = name
    if not best:
        return None
    rates = prices[best]
    if long and "longPromptOver" in rates:
        rates = rates.get("long") or {}
    total = 0.0
    for field in ("input", "output", "cacheRead", "cacheWrite5m", "cacheWrite1h"):
        if not count[field]:
            continue
        rate = rates.get(field)
        if rate is None:
            return None
        total += count[field] * float(rate)
    return total / 1_000_000.0


def merge_runs(
    records: dict[str, dict[str, Any]], runs_path: Path
) -> tuple[int, int, int]:
    added = 0
    updated = 0
    parsed = 0
    with runs_path.open("r", encoding="utf-8-sig", errors="replace") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            try:
                raw = json.loads(line)
            except ValueError:
                continue
            if not isinstance(raw, dict):
                continue
            norm = normalize_run_record(raw)
            if norm is None:
                continue
            parsed += 1
            key, rec = norm
            legacy = str(raw.get("pass") or "").strip()
            prev = records.get(key)
            migrated = False
            if prev is None and legacy and legacy != key:
                # A history written by schema 1 is keyed by the pass id alone.
                old = records.get(legacy)
                if old is not None and old.get("ts") == rec["ts"] and old.get("repo") == rec["repo"]:
                    prev = records.pop(legacy)
                    migrated = True
            if prev is not None:
                keep_backfill(prev, rec)
            if prev is None:
                records[key] = rec
                added += 1
            elif migrated:
                records[key] = rec
            elif prev != rec:
                records[key] = rec
                updated += 1
    return parsed, added, updated


def build_compact_payload(
    records: dict[str, dict[str, Any]],
    default_days: int,
    generated_at: str,
    runs_path: str,
    history_path: str,
    prices: dict[str, Any] | None = None,
    since_cutoff: str = "",
    excluded_before_since: int = 0,
    ticket_data: dict[str, Any] | None = None,
) -> dict[str, Any]:
    rows_sorted = sorted(
        records.values(), key=lambda r: (str(r.get("ts") or ""), str(r.get("repo") or ""))
    )

    days_set: set[str] = set()
    provs_set: set[str] = set()
    models_set: set[str] = set()
    projs_set: set[str] = set()
    trans_set: set[str] = set()

    for r in rows_sorted:
        days_set.add(str(r.get("day") or ""))
        provs_set.add(str(r.get("agent") or "(none)"))
        models_set.add(str(r.get("model") or "(none)"))
        projs_set.add(str(r.get("repo") or "(none)"))
        sb = str(r.get("sb") or "(none)")
        sa = str(r.get("sa") or "(none)")
        trans_set.add(f"{sb} -> {sa}")

    days = sorted(d for d in days_set if d)
    providers = sorted(provs_set)
    models = sorted(models_set)
    projects = sorted(projs_set)
    transitions = sorted(trans_set)

    day_idx = {v: i for i, v in enumerate(days)}
    prov_idx = {v: i for i, v in enumerate(providers)}
    model_idx = {v: i for i, v in enumerate(models)}
    proj_idx = {v: i for i, v in enumerate(projects)}
    trans_idx = {v: i for i, v in enumerate(transitions)}

    ticket_idx: dict[str, int] = {}
    encoded: list[list[int]] = []
    for r in rows_sorted:
        day = str(r.get("day") or "")
        if day not in day_idx:
            continue
        prov = str(r.get("agent") or "(none)")
        model = str(r.get("model") or "(none)")
        proj = str(r.get("repo") or "(none)")
        sec_f = safe_float(r.get("sec")) or 0.0
        sec_int = max(0, int(round(sec_f)))
        if str(r.get("out") or "") in UNKNOWN_DURATION_OUTCOMES | {"manual"}:
            sec_int = -1
        moved_int = 1 if r.get("moved") else 0
        # Recomputed on every build, so a rule change reaches the rows already in the history.
        manual = str(r.get("out") or "") == "manual"
        cat_i = CAT_INDEX["manual" if manual else classify_category(
            str(r.get("out") or ""), bool(r.get("moved")), str(r.get("sa") or ""), bool(r.get("progressed"))
        )]
        sb = str(r.get("sb") or "(none)")
        sa = str(r.get("sa") or "(none)")
        tr_i = trans_idx[f"{sb} -> {sa}"]
        cost_f = safe_float(r.get("cost"))
        if cost_f is None and prices and "tin" in r and r.get("um"):
            cost_f = price_usage(prices, {"model": r["um"], "input": r["tin"], "output": r["tout"],
                                          "cacheRead": r["tcr"], "cacheWrite": r["tcw"]})
        cost_units = -1 if cost_f is None else max(0, int(round(cost_f * COST_SCALE)))
        tid = str(r.get("id") or "")
        tick_i = ticket_idx.setdefault(f"{proj}:{tid}", len(ticket_idx)) if tid else -1
        tokens = [int(r[f]) for f in TOKEN_FIELDS] if "tin" in r else [-1, -1, -1, -1]
        encoded.append(
            [
                day_idx[day],
                prov_idx[prov],
                model_idx[model],
                proj_idx[proj],
                sec_int,
                moved_int,
                cat_i,
                tr_i,
                cost_units,
                *tokens,
                tick_i,
            ]
        )

    return {
        "schemaVersion": SCHEMA_VERSION,
        "generatedAt": generated_at,
        "defaultDays": default_days,
        "since": since_cutoff,
        "excludedBeforeSince": excluded_before_since,
        "sources": {
            "runs": runs_path,
            "history": history_path,
        },
        "days": days,
        "providers": providers,
        "models": models,
        "projects": projects,
        "cats": CATS,
        "transitions": transitions,
        "rows": encoded,
        "ticketData": ticket_data or {"days": [], "projects": [], "rows": []},
    }


def render_html(payload: dict[str, Any]) -> str:
    # Escape </ inside embedded JSON so a script tag can never close early.
    data_json = json.dumps(payload, separators=(",", ":"), ensure_ascii=False).replace(
        "</", "<\\/"
    )
    return HTML_TEMPLATE.replace("__PQ_DATA_JSON__", data_json)


HTML_TEMPLATE = r"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>PQ Usage &amp; Success Analytics</title>
<style>
:root {
  color-scheme: light dark;
  --bg: #f4f6f9;
  --surface: #ffffff;
  --surface-2: #f0f3f7;
  --border: #d8dee6;
  --fg: #1b2430;
  --muted: #5a6676;
  --accent: #0969da;
  --accent-soft: #e7f1fc;
  --shadow: 0 1px 3px rgba(16, 24, 40, 0.08);
  --good: #1f883d;
  --prog: #2f81f7;
  --block: #bf8700;
  --fail: #cf222e;
  --nochg: #8c959f;
  --infra: #8250df;
  --grid: #e5e9f0;
  --tooltip-bg: #1b2430;
  --tooltip-fg: #f8fafc;
}
:root[data-theme="dark"] {
  --bg: #0d1117;
  --surface: #161b22;
  --surface-2: #1f2630;
  --border: #30363d;
  --fg: #e6edf3;
  --muted: #9aa6b4;
  --accent: #58a6ff;
  --accent-soft: #1a2c44;
  --shadow: 0 1px 3px rgba(0, 0, 0, 0.4);
  --good: #3fb950;
  --prog: #58a6ff;
  --block: #d29922;
  --fail: #f85149;
  --nochg: #7d8590;
  --infra: #a371f7;
  --grid: #272e38;
  --tooltip-bg: #f0f6fc;
  --tooltip-fg: #0d1117;
}
@media (prefers-color-scheme: dark) {
  :root[data-theme="auto"] {
    --bg: #0d1117;
    --surface: #161b22;
    --surface-2: #1f2630;
    --border: #30363d;
    --fg: #e6edf3;
    --muted: #9aa6b4;
    --accent: #58a6ff;
    --accent-soft: #1a2c44;
    --shadow: 0 1px 3px rgba(0, 0, 0, 0.4);
    --good: #3fb950;
    --prog: #58a6ff;
    --block: #d29922;
    --fail: #f85149;
    --nochg: #7d8590;
    --infra: #a371f7;
    --grid: #272e38;
    --tooltip-bg: #f0f6fc;
    --tooltip-fg: #0d1117;
  }
}
* { box-sizing: border-box; }
body {
  margin: 0;
  font-family: 'Segoe UI', system-ui, -apple-system, BlinkMacSystemFont, sans-serif;
  background: var(--bg);
  color: var(--fg);
  line-height: 1.45;
  font-size: 13.5px;
}
header {
  background: var(--surface);
  border-bottom: 1px solid var(--border);
  padding: 14px 20px;
}
.header-row {
  max-width: 1480px;
  margin: 0 auto;
  display: flex;
  flex-wrap: wrap;
  gap: 10px 18px;
  align-items: center;
  justify-content: space-between;
}
h1 {
  margin: 0;
  font-size: 19px;
  font-weight: 700;
  letter-spacing: -0.01em;
}
.subtitle {
  color: var(--muted);
  font-size: 12px;
  margin-top: 2px;
}
.header-actions {
  display: flex;
  gap: 8px;
  align-items: center;
}
.filters {
  position: sticky;
  top: 0;
  z-index: 20;
  background: var(--surface);
  border-bottom: 1px solid var(--border);
  box-shadow: var(--shadow);
  padding: 10px 20px;
}
.filters-inner {
  max-width: 1480px;
  margin: 0 auto;
  display: flex;
  flex-wrap: wrap;
  gap: 8px 12px;
  align-items: center;
}
.filter-group {
  display: flex;
  gap: 6px;
  align-items: center;
}
.filter-group label {
  font-size: 12px;
  color: var(--muted);
  white-space: nowrap;
}
select, input[type="date"], input[type="search"], button {
  font-family: inherit;
  font-size: 12.5px;
  color: var(--fg);
  background: var(--surface-2);
  border: 1px solid var(--border);
  border-radius: 6px;
  padding: 5px 9px;
}
select { max-width: 210px; }
input[type="search"] { min-width: 180px; }
button {
  cursor: pointer;
  font-weight: 500;
  transition: background 0.12s ease, border-color 0.12s ease;
}
button:hover { background: var(--accent-soft); border-color: var(--accent); }
button.active {
  background: var(--accent);
  color: #fff;
  border-color: var(--accent);
}
.btn-group {
  display: inline-flex;
  border: 1px solid var(--border);
  border-radius: 6px;
  overflow: hidden;
}
.btn-group button {
  border: none;
  border-right: 1px solid var(--border);
  border-radius: 0;
  padding: 5px 10px;
}
.btn-group button:last-child { border-right: none; }
.chk {
  display: inline-flex;
  gap: 5px;
  align-items: center;
  font-size: 12px;
  color: var(--fg);
  cursor: pointer;
  user-select: none;
}
main {
  max-width: 1480px;
  margin: 0 auto;
  padding: 16px 20px 36px;
  display: flex;
  flex-direction: column;
  gap: 16px;
}
.kpi-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(195px, 1fr));
  gap: 12px;
}
.kpi {
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: 10px;
  padding: 12px 14px;
  box-shadow: var(--shadow);
}
.kpi-label {
  font-size: 11.5px;
  color: var(--muted);
  text-transform: uppercase;
  letter-spacing: 0.04em;
  font-weight: 600;
}
.kpi-val {
  font-size: 23px;
  font-weight: 700;
  margin-top: 3px;
  font-variant-numeric: tabular-nums;
}
.kpi-sub {
  font-size: 11.5px;
  color: var(--muted);
  margin-top: 2px;
  font-variant-numeric: tabular-nums;
}
.card {
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: 10px;
  padding: 14px 16px;
  box-shadow: var(--shadow);
}
.card-head {
  display: flex;
  flex-wrap: wrap;
  gap: 8px 14px;
  align-items: center;
  justify-content: space-between;
  margin-bottom: 12px;
}
.card-title {
  font-size: 15px;
  font-weight: 700;
  margin: 0;
}
.card-controls {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  align-items: center;
}
.grid-2 {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 16px;
}
@media (max-width: 1050px) {
  .grid-2 { grid-template-columns: minmax(0, 1fr); }
}
.chart-wrap {
  width: 100%;
  overflow-x: auto;
}
svg.chart {
  display: block;
  width: 100%;
  height: auto;
  overflow: visible;
}
.legend {
  display: flex;
  flex-wrap: wrap;
  gap: 6px 12px;
  margin-top: 8px;
  font-size: 12px;
}
.legend-item {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  cursor: pointer;
  padding: 2px 5px;
  border-radius: 4px;
}
.legend-item:hover { background: var(--surface-2); }
.swatch {
  width: 10px;
  height: 10px;
  border-radius: 2px;
  display: inline-block;
  flex-shrink: 0;
}
.bar-list {
  display: flex;
  flex-direction: column;
  gap: 6px;
}
.bar-row {
  display: grid;
  grid-template-columns: minmax(140px, 210px) 1fr minmax(72px, 90px);
  gap: 8px;
  align-items: center;
  font-size: 12px;
  padding: 2px 4px;
  border-radius: 5px;
  cursor: pointer;
}
.bar-row:hover { background: var(--surface-2); }
.bar-label {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  display: flex;
  align-items: center;
  gap: 6px;
}
.bar-track {
  height: 18px;
  background: var(--surface-2);
  border-radius: 4px;
  overflow: hidden;
  position: relative;
  display: flex;
}
.bar-fill {
  height: 100%;
  transition: width 0.16s ease;
}
.bar-num {
  text-align: right;
  font-variant-numeric: tabular-nums;
  font-weight: 600;
  white-space: nowrap;
}
.stack-row {
  display: grid;
  grid-template-columns: minmax(140px, 210px) 1fr 62px;
  gap: 8px;
  align-items: center;
  font-size: 12px;
  padding: 2px 4px;
  border-radius: 5px;
  cursor: pointer;
}
.stack-row:hover { background: var(--surface-2); }
.stack-track {
  height: 18px;
  display: flex;
  border-radius: 4px;
  overflow: hidden;
  background: var(--surface-2);
}
.stack-seg { height: 100%; }
.heatmap-wrap {
  overflow-x: auto;
  max-height: 520px;
}
table.hm {
  border-collapse: collapse;
  width: 100%;
  font-size: 11.5px;
  font-variant-numeric: tabular-nums;
}
table.hm th, table.hm td {
  border: 1px solid var(--border);
  padding: 4px 6px;
  text-align: center;
  white-space: nowrap;
}
table.hm th.row-hdr {
  text-align: left;
  position: sticky;
  left: 0;
  background: var(--surface);
  z-index: 2;
  cursor: pointer;
}
table.hm th.col-hdr {
  position: sticky;
  top: 0;
  background: var(--surface);
  z-index: 3;
  cursor: pointer;
}
table.hm td.cell {
  cursor: pointer;
  min-width: 58px;
}
table.hm td.cell:hover {
  outline: 2px solid var(--accent);
  outline-offset: -2px;
}
.table-wrap {
  overflow-x: auto;
  max-height: 560px;
}
table.data {
  border-collapse: collapse;
  width: 100%;
  font-size: 12.2px;
  font-variant-numeric: tabular-nums;
}
table.data th, table.data td {
  border-bottom: 1px solid var(--border);
  padding: 6px 8px;
  text-align: right;
  white-space: nowrap;
}
table.data th.left, table.data td.left { text-align: left; }
table.data th {
  position: sticky;
  top: 0;
  background: var(--surface-2);
  cursor: pointer;
  user-select: none;
  font-weight: 600;
  z-index: 2;
}
table.data th:hover { color: var(--accent); }
table.data tbody tr:hover { background: var(--surface-2); }
.mini-pill {
  display: inline-block;
  width: 8px;
  height: 8px;
  border-radius: 50%;
  margin-right: 5px;
  vertical-align: middle;
}
.muted { color: var(--muted); }
.empty {
  padding: 24px;
  text-align: center;
  color: var(--muted);
}
#tooltip {
  position: fixed;
  pointer-events: none;
  z-index: 100;
  background: var(--tooltip-bg);
  color: var(--tooltip-fg);
  padding: 8px 10px;
  border-radius: 6px;
  font-size: 12px;
  line-height: 1.4;
  box-shadow: 0 4px 16px rgba(0, 0, 0, 0.28);
  max-width: 340px;
  display: none;
  white-space: normal;
}
.tt-title { font-weight: 700; margin-bottom: 3px; }
.tt-row { display: flex; justify-content: space-between; gap: 12px; font-variant-numeric: tabular-nums; }
.tt-key { display: inline-flex; align-items: center; gap: 5px; }
.tt-dot { width: 8px; height: 8px; border-radius: 2px; display: inline-block; }
.hint {
  font-size: 11.5px;
  color: var(--muted);
}
</style>
</head>
<body>
<header>
  <div class="header-row">
    <div>
      <h1>PQ Usage &amp; Success Analytics</h1>
      <div class="subtitle" id="metaLine">Loading data..</div>
    </div>
    <div class="header-actions">
      <button type="button" id="btnExportCsv" title="Export the active table view to CSV">Export CSV</button>
      <button type="button" id="btnTheme" title="Cycle theme: Auto / Light / Dark">Theme: Auto</button>
    </div>
  </div>
</header>

<div class="filters">
  <div class="filters-inner">
    <div class="btn-group" id="presetGroup">
      <button type="button" data-days="7">7d</button>
      <button type="button" data-days="14">14d</button>
      <button type="button" data-days="30">30d</button>
      <button type="button" data-days="0">All</button>
    </div>
    <div class="filter-group">
      <label for="fFrom">From</label>
      <input type="date" id="fFrom" />
      <label for="fTo">To</label>
      <input type="date" id="fTo" />
    </div>
    <div class="filter-group">
      <label for="fProv">Provider</label>
      <select id="fProv"></select>
    </div>
    <div class="filter-group">
      <label for="fModel">Model</label>
      <select id="fModel"></select>
    </div>
    <div class="filter-group">
      <label for="fProj">Project</label>
      <select id="fProj"></select>
    </div>
    <label class="chk" title="Hide pq-sandbox and pq-sandbox2 test projects">
      <input type="checkbox" id="chkExclSandbox" checked /> Exclude sandbox
    </label>
    <label class="chk" title="Hide runs that say nothing about the worker: limit-hit, launch-failed, killed, halted, orphaned, idle-stall, self-yield, drift-requeue, device-wait (only when the status did not move)">
      <input type="checkbox" id="chkExclInfra" /> Exclude infra/neutral
    </label>
    <button type="button" id="btnReset">Reset</button>
  </div>
</div>

<main>
  <section class="kpi-grid" id="kpiGrid"></section>
  <div class="hint">Cost is an estimate at API list price; a subscription plan is not billed per token. A pass with unknown usage or price is left out of the sums, not counted as zero - see "Usage %" and "Priced %" in the table.</div>

  <section class="card">
    <div class="card-head">
      <h2 class="card-title">Daily Timeline (Days)</h2>
      <div class="card-controls">
        <div class="btn-group" id="tlMetricGroup">
          <button type="button" data-m="passes" class="active">Passes / day</button>
          <button type="button" data-m="hours">Hours / day</button>
          <button type="button" data-m="tokens">Tokens / day</button>
          <button type="button" data-m="cost">Cost / day</button>
          <button type="button" data-m="success">Success Rate %</button>
        </div>
        <select id="tlStack">
          <option value="provider">By Provider</option>
          <option value="model">By Top 8 Models</option>
          <option value="cat">By Status Outcome</option>
          <option value="project">By Project</option>
        </select>
      </div>
    </div>
    <div class="chart-wrap" id="timelineChart"></div>
    <div class="legend" id="timelineLegend"></div>
  </section>

  <div class="grid-2">
    <section class="card">
      <div class="card-head">
        <h2 class="card-title">Providers</h2>
        <div class="card-controls">
          <select id="provMetric">
            <option value="passes">Passes</option>
            <option value="hours">Total Hours</option>
            <option value="tokens">Tokens</option>
            <option value="costUsd">Est. Cost</option>
            <option value="p50Min">Median Min/Pass</option>
            <option value="movedPct">Status Moved %</option>
            <option value="deliveredPct">Delivered %</option>
          </select>
        </div>
      </div>
      <div id="provChart"></div>
    </section>

    <section class="card">
      <div class="card-head">
        <h2 class="card-title">Models</h2>
        <div class="card-controls">
          <select id="modelMetric">
            <option value="passes">Passes</option>
            <option value="hours">Total Hours</option>
            <option value="tokens">Tokens</option>
            <option value="costUsd">Est. Cost</option>
            <option value="p50Min">Median Min/Pass</option>
            <option value="movedPct">Status Moved %</option>
            <option value="deliveredPct">Delivered %</option>
          </select>
          <div class="btn-group" id="modelTopGroup">
            <button type="button" data-n="15" class="active">Top 15</button>
            <button type="button" data-n="30">Top 30</button>
            <button type="button" data-n="0">All</button>
          </div>
        </div>
      </div>
      <div id="modelChart"></div>
    </section>
  </div>

  <section class="card">
    <div class="card-head">
      <div>
        <h2 class="card-title">Model Effectiveness (Speed vs Status-Change Success)</h2>
        <div class="hint">X = median minutes/pass, Y = success %, bubble size = pass count, color = provider. Hover for details; click to filter model.</div>
      </div>
      <div class="card-controls">
        <div class="btn-group" id="scatterYGroup">
          <button type="button" data-y="movedPct" class="active">Moved %</button>
          <button type="button" data-y="deliveredPct">Delivered %</button>
        </div>
        <select id="scatterMinN">
          <option value="1">Min n &gt;= 1</option>
          <option value="5" selected>Min n &gt;= 5</option>
          <option value="15">Min n &gt;= 15</option>
          <option value="50">Min n &gt;= 50</option>
        </select>
      </div>
    </div>
    <div class="chart-wrap" id="scatterChart"></div>
  </section>

  <div class="grid-2">
    <section class="card">
      <div class="card-head">
        <h2 class="card-title">Status-Change Outcome Mix (100%)</h2>
        <div class="card-controls">
          <div class="btn-group" id="mixGroup">
            <button type="button" data-g="provider" class="active">Providers</button>
            <button type="button" data-g="model">Top Models</button>
            <button type="button" data-g="project">Top Projects</button>
          </div>
        </div>
      </div>
      <div id="mixChart"></div>
      <div class="legend" id="catLegend"></div>
    </section>

    <section class="card">
      <div class="card-head">
        <h2 class="card-title">Top 15 Status Transitions</h2>
        <span class="hint">Before -&gt; After</span>
      </div>
      <div id="transChart"></div>
    </section>
  </div>

  <div class="grid-2">
    <section class="card">
      <div class="card-head">
        <h2 class="card-title">Projects</h2>
        <div class="card-controls">
          <select id="projMetric">
            <option value="passes">Passes</option>
            <option value="hours">Total Hours</option>
            <option value="tokens">Tokens</option>
            <option value="costUsd">Est. Cost</option>
            <option value="movedPct">Status Moved %</option>
            <option value="deliveredPct">Delivered %</option>
          </select>
        </div>
      </div>
      <div id="projChart"></div>
    </section>

    <section class="card">
      <div class="card-head">
        <h2 class="card-title">Project x Provider Heatmap</h2>
        <div class="card-controls">
          <select id="hmMetric">
            <option value="passes">Passes</option>
            <option value="hours">Hours</option>
            <option value="tokens">Tokens</option>
            <option value="costUsd">Est. Cost</option>
            <option value="movedPct">Moved %</option>
            <option value="deliveredPct">Delivered %</option>
          </select>
        </div>
      </div>
      <div class="heatmap-wrap" id="heatmapWrap"></div>
    </section>
  </div>

  <section class="card">
    <div class="card-head">
      <div>
        <h2 class="card-title">Tickets - Created &amp; Archived (Model-Agnostic)</h2>
        <div class="hint">From repository ticket ledgers (all models &amp; manual work). Respects Date Range, Project, and Exclude Sandbox filters; ignores Provider/Model filters. Complexity normalized to 0-100 (legacy 1-10 x 10; words light=15, medium=50, hard=80).</div>
      </div>
      <div class="card-controls">
        <div class="btn-group" id="tkMetricGroup">
          <button type="button" data-m="count" class="active">Ticket Count</button>
          <button type="button" data-m="cx">Complexity Sum</button>
        </div>
        <select id="tkMode">
          <option value="pair">Created vs Archived</option>
          <option value="created_proj">Created by Project</option>
          <option value="archived_proj">Archived by Project</option>
        </select>
      </div>
    </div>
    <div class="kpi-grid" id="ticketKpiGrid" style="margin-bottom:14px"></div>
    <div class="chart-wrap" id="ticketTimelineChart"></div>
    <div class="legend" id="ticketTimelineLegend"></div>
    <div style="margin-top:16px">
      <div class="card-head" style="margin-bottom:8px">
        <h3 style="margin:0;font-size:13.5px;font-weight:700">Tickets by Project</h3>
        <select id="tkProjMetric">
          <option value="created">Created Count</option>
          <option value="archived">Archived Count</option>
          <option value="createdCx">Created Cx Sum</option>
          <option value="archivedCx">Archived Cx Sum</option>
          <option value="net">Net (Created - Archived)</option>
        </select>
      </div>
      <div id="ticketProjChart"></div>
    </div>
  </section>

  <section class="card">
    <div class="card-head">
      <div class="btn-group" id="tableTabGroup">
        <button type="button" data-t="models" class="active">Models</button>
        <button type="button" data-t="providers">Providers</button>
        <button type="button" data-t="projects">Projects</button>
        <button type="button" data-t="days">Days</button>
        <button type="button" data-t="tickets_proj">Tickets (Projects)</button>
        <button type="button" data-t="tickets_days">Tickets (Days)</button>
      </div>
      <div class="card-controls">
        <input type="search" id="tableSearch" placeholder="Filter table rows.." />
      </div>
    </div>
    <div class="table-wrap" id="dataTableWrap"></div>
  </section>
</main>

<div id="tooltip"></div>

<script id="pq-data" type="application/json">__PQ_DATA_JSON__</script>
<script>
(() => {
  'use strict';
  const DATA = JSON.parse(document.getElementById('pq-data').textContent);
  const { days, providers, models, projects, cats, transitions, rows } = DATA;
  const ticketData = DATA.ticketData || { days: [], projects: [], rows: [] };

  const CAT_META = {
    delivered:  { label: 'Delivered',      color: 'var(--good)' },
    progressed: { label: 'Progressed',     color: 'var(--prog)' },
    blocked:    { label: 'Blocked',        color: 'var(--block)' },
    fail:       { label: 'Partial/Broken', color: 'var(--fail)' },
    no_change:  { label: 'No Change',      color: 'var(--nochg)' },
    infra:      { label: 'Infra/Neutral',  color: 'var(--infra)' },
    manual:     { label: 'Interactive',    color: 'var(--accent)' },
  };
  const CAT_ORDER = ['delivered', 'progressed', 'blocked', 'fail', 'no_change', 'infra'];

  const PALETTE = [
    '#2563eb', '#16a34a', '#ea580c', '#9333ea', '#0891b2',
    '#dc2626', '#ca8a04', '#db2777', '#4f46e5', '#0d9488',
    '#65a30d', '#e11d48', '#0284c7', '#7c3aed', '#d97706',
    '#64748b',
  ];
  const KNOWN_PROV_COLORS = {
    'gemini': '#2563eb',
    'gemini-plan': '#0891b2',
    'gemini-claude': '#6366f1',
    'gemini-neon': '#3b82f6',
    'gemini-argon': '#0284c7',
    'gemini-carbon': '#475569',
    'claude': '#ea580c',
    'claude-api': '#f97316',
    'codex': '#16a34a',
    'zai': '#9333ea',
    'mistral': '#db2777',
    'muse': '#0d9488',
  };
  const provColorMap = {};
  providers.forEach((p, i) => {
    provColorMap[p] = KNOWN_PROV_COLORS[p] || PALETTE[i % PALETTE.length];
  });
  function colorForProvider(p) { return provColorMap[p] || '#64748b'; }
  function colorForIndex(i) { return PALETTE[i % PALETTE.length]; }
  function esc(s) {
    return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  }
  function fmtNum(n) { return Number(n).toLocaleString('en-US'); }
  function fmtPct(n) { return `${n.toFixed(1)}%`; }
  function fmtHours(sec) { return (sec / 3600).toFixed(1); }
  function fmtMin(sec) { return (sec / 60).toFixed(1); }
  function fmtUsd(usd) {
    if (!(usd > 0)) return '-';
    return `$${usd.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
  }
  function fmtTok(n) {
    if (!(n > 0)) return '-';
    if (n >= 1e9) return `${(n / 1e9).toFixed(2)}B`;
    if (n >= 1e6) return `${(n / 1e6).toFixed(1)}M`;
    if (n >= 1e3) return `${(n / 1e3).toFixed(1)}K`;
    return String(n);
  }
  function isSandboxProj(name) { return /^pq-sandbox/i.test(name); }
  function median(arr) {
    if (!arr.length) return 0;
    const s = arr.slice().sort((a, b) => a - b);
    const m = Math.floor(s.length / 2);
    return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
  }

  const INFRA_IDX = cats.indexOf('infra');
  const DELIV_IDX = cats.indexOf('delivered');
  const PROG_IDX = cats.indexOf('progressed');
  const BLOCK_IDX = cats.indexOf('blocked');
  const FAIL_IDX = cats.indexOf('fail');
  const NOCHG_IDX = cats.indexOf('no_change');
  const MANUAL_IDX = cats.indexOf('manual');

  // Theme state
  const THEMES = ['auto', 'light', 'dark'];
  let themeIdx = 0;
  try {
    const saved = localStorage.getItem('pq-charts-theme');
    const ti = THEMES.indexOf(saved);
    if (ti >= 0) themeIdx = ti;
  } catch {}
  function applyTheme() {
    const t = THEMES[themeIdx];
    document.documentElement.setAttribute('data-theme', t);
    document.getElementById('btnTheme').textContent = `Theme: ${t[0].toUpperCase()}${t.slice(1)}`;
  }
  applyTheme();
  document.getElementById('btnTheme').addEventListener('click', () => {
    themeIdx = (themeIdx + 1) % THEMES.length;
    try { localStorage.setItem('pq-charts-theme', THEMES[themeIdx]); } catch {}
    applyTheme();
  });

  // UI state
  const state = {
    from: days.length ? days[0] : '',
    to: days.length ? days[days.length - 1] : '',
    preset: DATA.defaultDays || 0,
    prov: '',
    model: '',
    proj: '',
    exclSandbox: true,
    exclInfra: false,
    tlMetric: 'passes',
    tlStack: 'provider',
    provMetric: 'passes',
    modelMetric: 'passes',
    modelTop: 15,
    scatterY: 'movedPct',
    scatterMinN: 5,
    mixGroup: 'provider',
    projMetric: 'passes',
    hmMetric: 'passes',
    tkMetric: 'count',
    tkMode: 'pair',
    tkProjMetric: 'created',
    tableTab: 'models',
    sortKey: 'passes',
    sortDir: -1,
    search: '',
  };

  function applyPreset(n) {
    state.preset = n;
    if (!days.length) return;
    const maxDay = days[days.length - 1];
    state.to = maxDay;
    if (!n || n <= 0) {
      state.from = days[0];
    } else {
      const dt = new Date(`${maxDay}T00:00:00Z`);
      dt.setUTCDate(dt.getUTCDate() - (n - 1));
      const minStr = dt.toISOString().slice(0, 10);
      state.from = minStr < days[0] ? days[0] : minStr;
    }
    syncFilterControls();
    renderAll();
  }

  // Populate dropdowns
  function fillSelect(el, items, allLabel) {
    el.innerHTML = `<option value="">${esc(allLabel)}</option>` +
      items.map(x => `<option value="${esc(x)}">${esc(x)}</option>`).join('');
  }
  fillSelect(document.getElementById('fProv'), providers, 'All providers');
  fillSelect(document.getElementById('fModel'), models, 'All models');
  const allProjects = Array.from(new Set([...projects, ...(ticketData.projects || [])])).sort();
  fillSelect(document.getElementById('fProj'), allProjects, 'All projects');

  function syncFilterControls() {
    document.getElementById('fFrom').value = state.from;
    document.getElementById('fTo').value = state.to;
    document.getElementById('fProv').value = state.prov;
    document.getElementById('fModel').value = state.model;
    document.getElementById('fProj').value = state.proj;
    document.getElementById('chkExclSandbox').checked = state.exclSandbox;
    document.getElementById('chkExclInfra').checked = state.exclInfra;
    document.querySelectorAll('#presetGroup button').forEach(b => {
      b.classList.toggle('active', Number(b.dataset.days) === state.preset);
    });
  }

  // Header meta line
  const rangeStr = days.length ? `${days[0]} .. ${days[days.length - 1]} (${days.length} active days)` : 'no runs';
  const sinceNote = DATA.since
    ? ` | since ${DATA.since}${DATA.excludedBeforeSince ? ` (${fmtNum(DATA.excludedBeforeSince)} earlier hidden)` : ''}`
    : '';
  document.getElementById('metaLine').textContent =
    `Updated ${DATA.generatedAt.replace('T', ' ')} | ${fmtNum(rows.length)} total passes shown | ${rangeStr}${sinceNote}`;

  // Tooltip helpers
  const tooltip = document.getElementById('tooltip');
  function showTip(ev, html) {
    tooltip.innerHTML = html;
    tooltip.style.display = 'block';
    const pad = 14;
    let x = ev.clientX + pad;
    let y = ev.clientY + pad;
    const rect = tooltip.getBoundingClientRect();
    if (x + rect.width > window.innerWidth - 10) x = Math.max(8, ev.clientX - rect.width - pad);
    if (y + rect.height > window.innerHeight - 10) y = Math.max(8, ev.clientY - rect.height - pad);
    tooltip.style.left = `${x}px`;
    tooltip.style.top = `${y}px`;
  }
  function hideTip() { tooltip.style.display = 'none'; }

  // Bind controls
  document.querySelectorAll('#presetGroup button').forEach(b => {
    b.addEventListener('click', () => applyPreset(Number(b.dataset.days)));
  });
  document.getElementById('fFrom').addEventListener('change', e => {
    state.from = e.target.value; state.preset = -1; syncFilterControls(); renderAll();
  });
  document.getElementById('fTo').addEventListener('change', e => {
    state.to = e.target.value; state.preset = -1; syncFilterControls(); renderAll();
  });
  document.getElementById('fProv').addEventListener('change', e => {
    state.prov = e.target.value; renderAll();
  });
  document.getElementById('fModel').addEventListener('change', e => {
    state.model = e.target.value; renderAll();
  });
  document.getElementById('fProj').addEventListener('change', e => {
    state.proj = e.target.value; renderAll();
  });
  document.getElementById('chkExclSandbox').addEventListener('change', e => {
    state.exclSandbox = e.target.checked; renderAll();
  });
  document.getElementById('chkExclInfra').addEventListener('change', e => {
    state.exclInfra = e.target.checked; renderAll();
  });
  document.getElementById('btnReset').addEventListener('click', () => {
    state.prov = ''; state.model = ''; state.proj = '';
    state.exclSandbox = true; state.exclInfra = false;
    state.search = ''; document.getElementById('tableSearch').value = '';
    applyPreset(0);
  });

  function bindBtnGroup(id, key, after) {
    document.querySelectorAll(`#${id} button`).forEach(b => {
      b.addEventListener('click', () => {
        document.querySelectorAll(`#${id} button`).forEach(x => x.classList.remove('active'));
        b.classList.add('active');
        after(b);
        renderAll();
      });
    });
  }
  bindBtnGroup('tlMetricGroup', 'tlMetric', b => { state.tlMetric = b.dataset.m; });
  document.getElementById('tlStack').addEventListener('change', e => { state.tlStack = e.target.value; renderAll(); });
  document.getElementById('provMetric').addEventListener('change', e => { state.provMetric = e.target.value; renderAll(); });
  document.getElementById('modelMetric').addEventListener('change', e => { state.modelMetric = e.target.value; renderAll(); });
  bindBtnGroup('modelTopGroup', 'modelTop', b => { state.modelTop = Number(b.dataset.n); });
  bindBtnGroup('scatterYGroup', 'scatterY', b => { state.scatterY = b.dataset.y; });
  document.getElementById('scatterMinN').addEventListener('change', e => { state.scatterMinN = Number(e.target.value); renderAll(); });
  bindBtnGroup('mixGroup', 'mixGroup', b => { state.mixGroup = b.dataset.g; });
  document.getElementById('projMetric').addEventListener('change', e => { state.projMetric = e.target.value; renderAll(); });
  document.getElementById('hmMetric').addEventListener('change', e => { state.hmMetric = e.target.value; renderAll(); });
  bindBtnGroup('tkMetricGroup', 'tkMetric', b => { state.tkMetric = b.dataset.m; });
  document.getElementById('tkMode').addEventListener('change', e => { state.tkMode = e.target.value; renderAll(); });
  document.getElementById('tkProjMetric').addEventListener('change', e => { state.tkProjMetric = e.target.value; renderAll(); });
  bindBtnGroup('tableTabGroup', 'tableTab', b => {
    state.tableTab = b.dataset.t;
    if (state.tableTab === 'days' || state.tableTab === 'tickets_days') { state.sortKey = 'name'; state.sortDir = 1; }
    else if (state.tableTab === 'tickets_proj') { state.sortKey = 'created'; state.sortDir = -1; }
    else { state.sortKey = 'passes'; state.sortDir = -1; }
  });
  document.getElementById('tableSearch').addEventListener('input', e => {
    state.search = e.target.value.trim().toLowerCase();
    renderTable(lastFiltered);
  });

  // Aggregation helper
  function createBucket(name) {
    return {
      name,
      passes: 0,
      manual: 0,
      sec: 0,
      secs: [],
      moved: 0,
      delivered: 0,
      progressed: 0,
      blocked: 0,
      fail: 0,
      no_change: 0,
      infra: 0,
      costUnits: 0,
      priced: 0,
      withUsage: 0,
      tin: 0,
      tout: 0,
      tcr: 0,
      tcw: 0,
      tickets: new Set(),
      pricedTickets: new Set(),
      provCounts: {},
    };
  }
  function pushRow(b, r) {
    b.passes++;
    if (r[4] >= 0) { b.sec += r[4]; b.secs.push(r[4]); }
    if (r[5]) b.moved++;
    const ci = r[6];
    if (ci === MANUAL_IDX) b.manual++;
    if (ci === DELIV_IDX) b.delivered++;
    else if (ci === PROG_IDX) b.progressed++;
    else if (ci === BLOCK_IDX) b.blocked++;
    else if (ci === FAIL_IDX) b.fail++;
    else if (ci === NOCHG_IDX) b.no_change++;
    else if (ci === INFRA_IDX) b.infra++;
    if (r[8] >= 0) { b.costUnits += r[8]; b.priced++; }
    if (r[9] >= 0) { b.withUsage++; b.tin += r[9]; b.tout += r[10]; b.tcr += r[11]; b.tcw += r[12]; }
    if (ci === DELIV_IDX && r[13] >= 0) {
      b.tickets.add(r[13]);
      if (r[8] >= 0) b.pricedTickets.add(r[13]);
    }
    const pn = providers[r[1]];
    b.provCounts[pn] = (b.provCounts[pn] || 0) + 1;
  }
  function finalizeBucket(b, totalPasses) {
    // An interactive session has no ticket status: success rates are over robot passes only.
    const n = (b.passes - b.manual) || 1;
    const all = b.passes || 1;
    let topProv = '';
    let topCnt = -1;
    for (const [k, v] of Object.entries(b.provCounts)) {
      if (v > topCnt) { topCnt = v; topProv = k; }
    }
    return {
      name: b.name,
      provider: topProv,
      passes: b.passes,
      manual: b.manual,
      robot: b.passes - b.manual,
      sharePct: totalPasses ? (b.passes * 100 / totalPasses) : 0,
      sec: b.sec,
      hours: b.sec / 3600,
      avgMin: (b.sec / (b.secs.length || 1)) / 60,
      p50Min: median(b.secs) / 60,
      moved: b.moved,
      movedPct: b.moved * 100 / n,
      delivered: b.delivered,
      deliveredPct: b.delivered * 100 / n,
      progressed: b.progressed,
      progressedPct: b.progressed * 100 / n,
      blocked: b.blocked,
      blockedPct: b.blocked * 100 / n,
      fail: b.fail,
      failPct: b.fail * 100 / n,
      no_change: b.no_change,
      noChangePct: b.no_change * 100 / n,
      failOrNoChangePct: (b.fail + b.no_change) * 100 / n,
      infra: b.infra,
      infraPct: b.infra * 100 / n,
      costUsd: b.costUnits / 10000,
      priced: b.priced,
      pricedPct: b.priced * 100 / all,
      withUsage: b.withUsage,
      usagePct: b.withUsage * 100 / all,
      tin: b.tin,
      tout: b.tout,
      tcr: b.tcr,
      tcw: b.tcw,
      tokens: b.tin + b.tout + b.tcr + b.tcw,
      tickets: b.tickets.size,
      // Priced passes on both sides: their cost over the tickets they delivered.
      costPerTicket: b.pricedTickets.size ? (b.costUnits / 10000) / b.pricedTickets.size : 0,
    };
  }
  function groupBy(filtered, keyFn) {
    const map = new Map();
    for (const r of filtered) {
      const k = keyFn(r);
      let b = map.get(k);
      if (!b) { b = createBucket(k); map.set(k, b); }
      pushRow(b, r);
    }
    return Array.from(map.values()).map(b => finalizeBucket(b, filtered.length));
  }

  function getFiltered() {
    const fProv = state.prov ? providers.indexOf(state.prov) : -1;
    const fModel = state.model ? models.indexOf(state.model) : -1;
    const fProj = state.proj ? projects.indexOf(state.proj) : -1;
    const out = [];
    for (let i = 0; i < rows.length; i++) {
      const r = rows[i];
      const d = days[r[0]];
      if (state.from && d < state.from) continue;
      if (state.to && d > state.to) continue;
      if (fProv >= 0 && r[1] !== fProv) continue;
      if (fModel >= 0 && r[2] !== fModel) continue;
      if (fProj >= 0 && r[3] !== fProj) continue;
      if (state.exclSandbox && isSandboxProj(projects[r[3]])) continue;
      if (state.exclInfra && r[6] === INFRA_IDX) continue;
      out.push(r);
    }
    return out;
  }

  function metricValue(item, metric) {
    if (metric === 'passes') return item.passes;
    if (metric === 'hours') return item.hours;
    if (metric === 'tokens') return item.tokens;
    if (metric === 'costUsd') return item.costUsd;
    if (metric === 'p50Min') return item.p50Min;
    if (metric === 'movedPct') return item.movedPct;
    if (metric === 'deliveredPct') return item.deliveredPct;
    return item.passes;
  }
  function metricLabel(item, metric) {
    if (metric === 'passes') return fmtNum(item.passes);
    if (metric === 'hours') return `${item.hours.toFixed(1)} h`;
    if (metric === 'tokens') return fmtTok(item.tokens);
    if (metric === 'costUsd') return fmtUsd(item.costUsd);
    if (metric === 'p50Min') return `${item.p50Min.toFixed(1)} m`;
    if (metric === 'movedPct') return fmtPct(item.movedPct);
    if (metric === 'deliveredPct') return fmtPct(item.deliveredPct);
    return String(item.passes);
  }
  function metricMax(list, metric) {
    if (metric === 'movedPct' || metric === 'deliveredPct') return 100;
    let m = 0;
    for (const x of list) m = Math.max(m, metricValue(x, metric));
    return m || 1;
  }

  // Renderers
  function renderKpis(filtered) {
    const el = document.getElementById('kpiGrid');
    if (!filtered.length) {
      el.innerHTML = `<div class="kpi"><div class="kpi-label">No data</div><div class="kpi-val">0</div><div class="kpi-sub">Adjust filters above</div></div>`;
      return;
    }
    const b = createBucket('all');
    const daySet = new Set();
    const provSet = new Set();
    const modSet = new Set();
    const projSet = new Set();
    for (const r of filtered) {
      pushRow(b, r);
      daySet.add(r[0]); provSet.add(r[1]); modSet.add(r[2]); projSet.add(r[3]);
    }
    const tot = finalizeBucket(b, filtered.length);
    const activeDays = daySet.size;
    el.innerHTML = `
      <div class="kpi">
        <div class="kpi-label">Total Passes</div>
        <div class="kpi-val">${fmtNum(tot.passes)}</div>
        <div class="kpi-sub">${activeDays} active days | ${(tot.passes / (activeDays || 1)).toFixed(1)} passes/day${tot.manual ? ` | ${fmtNum(tot.manual)} interactive records` : ''}</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Total Time</div>
        <div class="kpi-val">${tot.robot ? `${tot.hours.toFixed(1)} h` : '-'}</div>
        <div class="kpi-sub">${tot.robot ? `p50 ${tot.p50Min.toFixed(1)} min | avg ${tot.avgMin.toFixed(1)} min/pass` : 'not recorded for interactive sessions'}</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Status Moved Rate</div>
        <div class="kpi-val" style="color:var(--prog)">${tot.robot ? fmtPct(tot.movedPct) : '-'}</div>
        <div class="kpi-sub">${fmtNum(tot.moved)} moved | ${fmtNum(tot.robot - tot.moved)} unchanged</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Delivered Rate</div>
        <div class="kpi-val" style="color:var(--good)">${tot.robot ? fmtPct(tot.deliveredPct) : '-'}</div>
        <div class="kpi-sub">${fmtNum(tot.delivered)} Impl/Ver/Arch | ${fmtNum(tot.fail)} fail</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Tickets Delivered</div>
        <div class="kpi-val">${fmtNum(tot.tickets)}</div>
        <div class="kpi-sub">${tot.costPerTicket ? `${fmtUsd(tot.costPerTicket)} per ticket (priced passes)` : 'price per ticket unknown'}</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Tokens</div>
        <div class="kpi-val">${fmtTok(tot.tokens)}</div>
        <div class="kpi-sub">in ${fmtTok(tot.tin)} | out ${fmtTok(tot.tout)} | cache ${fmtTok(tot.tcr + tot.tcw)}</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Est. Cost (list price)</div>
        <div class="kpi-val">${fmtUsd(tot.costUsd)}</div>
        <div class="kpi-sub">priced ${fmtNum(tot.priced)} of ${fmtNum(tot.passes)} passes (${fmtPct(tot.pricedPct)})</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Usage Recorded</div>
        <div class="kpi-val">${fmtPct(tot.usagePct)}</div>
        <div class="kpi-sub">${fmtNum(tot.passes - tot.withUsage)} passes without token counts</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Providers / Models / Projects</div>
        <div class="kpi-val">${provSet.size} / ${modSet.size} / ${projSet.size}</div>
        <div class="kpi-sub">${fmtNum(tot.blocked)} blocked | ${fmtNum(tot.infra)} infra/neutral</div>
      </div>
    `;
  }

  function renderTimeline(filtered) {
    const wrap = document.getElementById('timelineChart');
    const legend = document.getElementById('timelineLegend');
    if (!filtered.length) {
      wrap.innerHTML = `<div class="empty">No passes match the current filters.</div>`;
      legend.innerHTML = '';
      return;
    }
    const daySet = new Set();
    for (const r of filtered) daySet.add(days[r[0]]);
    const activeDays = Array.from(daySet).sort();
    const dayList = [];
    const d0 = new Date(`${activeDays[0]}T00:00:00Z`);
    const d1 = new Date(`${activeDays[activeDays.length - 1]}T00:00:00Z`);
    for (let d = new Date(d0); d <= d1 && dayList.length <= 400; d.setUTCDate(d.getUTCDate() + 1)) {
      dayList.push(d.toISOString().slice(0, 10));
    }
    const posByDay = {};
    dayList.forEach((d, i) => { posByDay[d] = i; });

    const W = Math.max(760, dayList.length * 16 + 90);
    const H = 285;
    const padL = 48, padR = 44, padT = 18, padB = 46;
    const plotW = W - padL - padR;
    const plotH = H - padT - padB;
    const barGap = dayList.length > 60 ? 1 : 2;
    const barW = Math.max(2, (plotW / dayList.length) - barGap);

    if (state.tlMetric === 'success') {
      const perDay = dayList.map(d => createBucket(d));
      for (const r of filtered) {
        const idx = posByDay[days[r[0]]];
        if (idx !== undefined && r[6] !== MANUAL_IDX) pushRow(perDay[idx], r);
      }
      let maxPasses = 1;
      for (const b of perDay) maxPasses = Math.max(maxPasses, b.passes);
      const yPct = p => padT + plotH - (p / 100) * plotH;
      const yCnt = c => padT + plotH - (c / maxPasses) * plotH;

      let svg = `<svg class="chart" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">`;
      for (let p = 0; p <= 100; p += 25) {
        const y = yPct(p);
        svg += `<line x1="${padL}" y1="${y}" x2="${padL + plotW}" y2="${y}" stroke="var(--grid)" stroke-width="1" />`;
        svg += `<text x="${padL - 6}" y="${y + 4}" text-anchor="end" fill="var(--muted)" font-size="10.5">${p}%</text>`;
      }
      svg += `<text x="${padL + plotW + 6}" y="${padT + 4}" text-anchor="start" fill="var(--muted)" font-size="10.5">${fmtNum(maxPasses)}</text>`;
      svg += `<text x="${padL + plotW + 6}" y="${padT + plotH + 4}" text-anchor="start" fill="var(--muted)" font-size="10.5">0</text>`;

      let movedPts = [];
      let delivPts = [];
      const xStep = Math.max(1, Math.ceil(dayList.length / 18));
      perDay.forEach((b, i) => {
        const x = padL + (i + 0.5) * (plotW / dayList.length);
        const bx = x - barW / 2;
        if (b.passes > 0) {
          const bh = (b.passes / maxPasses) * plotH;
          svg += `<rect x="${bx}" y="${yCnt(b.passes)}" width="${barW}" height="${bh}" fill="var(--accent)" opacity="0.22" rx="1" />`;
          movedPts.push(`${x.toFixed(1)},${yPct(b.moved * 100 / b.passes).toFixed(1)}`);
          delivPts.push(`${x.toFixed(1)},${yPct(b.delivered * 100 / b.passes).toFixed(1)}`);
        }
        if (i % xStep === 0 || i === dayList.length - 1) {
          svg += `<text x="${x}" y="${H - 22}" text-anchor="middle" fill="var(--muted)" font-size="10" transform="rotate(-25 ${x} ${H - 22})">${dayList[i].slice(5)}</text>`;
        }
      });
      if (movedPts.length > 1) {
        svg += `<polyline points="${movedPts.join(' ')}" fill="none" stroke="var(--prog)" stroke-width="2.2" />`;
      }
      if (delivPts.length > 1) {
        svg += `<polyline points="${delivPts.join(' ')}" fill="none" stroke="var(--good)" stroke-width="2.2" />`;
      }
      perDay.forEach((b, i) => {
        if (!b.passes) return;
        const x = padL + (i + 0.5) * (plotW / dayList.length);
        const mp = b.moved * 100 / b.passes;
        const dp = b.delivered * 100 / b.passes;
        svg += `<circle cx="${x}" cy="${yPct(mp)}" r="2.6" fill="var(--prog)" />`;
        svg += `<circle cx="${x}" cy="${yPct(dp)}" r="2.6" fill="var(--good)" />`;
        svg += `<rect class="tl-hit" data-i="${i}" x="${padL + i * (plotW / dayList.length)}" y="${padT}" width="${plotW / dayList.length}" height="${plotH}" fill="transparent" />`;
      });
      svg += `</svg>`;
      wrap.innerHTML = svg;
      wrap.querySelectorAll('.tl-hit').forEach(el => {
        el.addEventListener('mousemove', ev => {
          const b = perDay[Number(el.dataset.i)];
          showTip(ev, `
            <div class="tt-title">${b.name}</div>
            <div class="tt-row"><span>Passes</span><b>${fmtNum(b.passes)}</b></div>
            <div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:var(--prog)"></span>Moved %</span><b>${fmtPct(b.moved * 100 / b.passes)} (${b.moved})</b></div>
            <div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:var(--good)"></span>Delivered %</span><b>${fmtPct(b.delivered * 100 / b.passes)} (${b.delivered})</b></div>
            <div class="tt-row"><span>Blocked</span><b>${b.blocked}</b></div>
            <div class="tt-row"><span>Fail / No change</span><b>${b.fail} / ${b.no_change}</b></div>
            <div class="tt-row"><span>Hours</span><b>${fmtHours(b.sec)} h</b></div>
          `);
        });
        el.addEventListener('mouseleave', hideTip);
      });
      legend.innerHTML = `
        <span class="legend-item"><span class="swatch" style="background:var(--prog)"></span>Status Moved %</span>
        <span class="legend-item"><span class="swatch" style="background:var(--good)"></span>Delivered %</span>
        <span class="legend-item"><span class="swatch" style="background:var(--accent);opacity:0.35"></span>Passes volume (right axis)</span>
      `;
      return;
    }

    // Stacked bars: passes, hours, tokens or cost
    const metric = state.tlMetric;
    const rowValue = r => {
      if (metric === 'hours') return Math.max(0, r[4]) / 3600;
      if (metric === 'tokens') return r[9] >= 0 ? r[9] + r[10] + r[11] + r[12] : 0;
      if (metric === 'cost') return r[8] >= 0 ? r[8] / 10000 : 0;
      return 1;
    };
    const fmtValue = v => {
      if (metric === 'hours') return `${v.toFixed(1)} h`;
      if (metric === 'tokens') return fmtTok(v);
      if (metric === 'cost') return fmtUsd(v);
      return fmtNum(v);
    };
    const stackMode = state.tlStack;
    const totalsByKey = new Map();
    function seriesKey(r) {
      if (stackMode === 'provider') return providers[r[1]];
      if (stackMode === 'model') return models[r[2]];
      if (stackMode === 'project') return projects[r[3]];
      return cats[r[6]];
    }
    for (const r of filtered) {
      const k = seriesKey(r);
      totalsByKey.set(k, (totalsByKey.get(k) || 0) + rowValue(r));
    }
    let seriesList = [];
    let otherBucket = false;
    if (stackMode === 'cat') {
      seriesList = [...CAT_ORDER, 'manual'].filter(c => totalsByKey.has(c));
    } else {
      const limit = stackMode === 'model' ? 8 : (stackMode === 'project' ? 10 : 12);
      const sorted = Array.from(totalsByKey.entries()).sort((a, b) => b[1] - a[1]);
      seriesList = sorted.slice(0, limit).map(x => x[0]);
      if (sorted.length > limit) otherBucket = true;
    }
    const seriesSet = new Set(seriesList);
    if (otherBucket) seriesList.push('Other');
    function seriesColor(k, idx) {
      if (k === 'Other') return '#94a3b8';
      if (stackMode === 'provider') return colorForProvider(k);
      if (stackMode === 'cat') return CAT_META[k].color;
      return colorForIndex(idx);
    }

    const matrix = dayList.map(() => ({}));
    const dayTotals = dayList.map(() => 0);
    for (const r of filtered) {
      const di = posByDay[days[r[0]]];
      if (di === undefined) continue;
      let k = seriesKey(r);
      if (!seriesSet.has(k)) k = 'Other';
      const v = rowValue(r);
      matrix[di][k] = (matrix[di][k] || 0) + v;
      dayTotals[di] += v;
    }
    const maxTot = Math.max(...dayTotals, 1);
    const yScale = v => padT + plotH - (v / maxTot) * plotH;

    let svg = `<svg class="chart" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">`;
    const ticks = 4;
    for (let t = 0; t <= ticks; t++) {
      const v = (maxTot / ticks) * t;
      const y = yScale(v);
      svg += `<line x1="${padL}" y1="${y}" x2="${padL + plotW}" y2="${y}" stroke="var(--grid)" stroke-width="1" />`;
      const lbl = metric === 'hours' ? `${v.toFixed(v < 10 ? 1 : 0)}h`
        : metric === 'tokens' ? fmtTok(Math.round(v))
        : metric === 'cost' ? `$${v.toFixed(v < 10 ? 2 : 0)}`
        : Math.round(v);
      svg += `<text x="${padL - 6}" y="${y + 4}" text-anchor="end" fill="var(--muted)" font-size="10.5">${lbl}</text>`;
    }
    const xStep = Math.max(1, Math.ceil(dayList.length / 18));
    dayList.forEach((d, i) => {
      const x = padL + i * (plotW / dayList.length) + barGap / 2;
      let yBottom = padT + plotH;
      seriesList.forEach((k, si) => {
        const v = matrix[i][k] || 0;
        if (!v) return;
        const h = (v / maxTot) * plotH;
        yBottom -= h;
        svg += `<rect x="${x}" y="${yBottom}" width="${barW}" height="${h}" fill="${seriesColor(k, si)}" />`;
      });
      if (i % xStep === 0 || i === dayList.length - 1) {
        const xc = x + barW / 2;
        svg += `<text x="${xc}" y="${H - 22}" text-anchor="middle" fill="var(--muted)" font-size="10" transform="rotate(-25 ${xc} ${H - 22})">${d.slice(5)}</text>`;
      }
      svg += `<rect class="tl-hit" data-i="${i}" x="${padL + i * (plotW / dayList.length)}" y="${padT}" width="${plotW / dayList.length}" height="${plotH}" fill="transparent" />`;
    });
    svg += `</svg>`;
    wrap.innerHTML = svg;
    wrap.querySelectorAll('.tl-hit').forEach(el => {
      el.addEventListener('mousemove', ev => {
        const i = Number(el.dataset.i);
        const tot = dayTotals[i];
        if (!tot) {
          showTip(ev, `<div class="tt-title">${dayList[i]}</div><div class="muted">No passes</div>`);
          return;
        }
        let body = `<div class="tt-title">${dayList[i]} - ${fmtValue(tot)}${metric === 'passes' ? ' passes' : ''}</div>`;
        seriesList.forEach((k, si) => {
          const v = matrix[i][k] || 0;
          if (!v) return;
          const lbl = stackMode === 'cat' ? CAT_META[k].label : k;
          const val = fmtValue(v);
          body += `<div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:${seriesColor(k, si)}"></span>${esc(lbl)}</span><b>${val}</b></div>`;
        });
        showTip(ev, body);
      });
      el.addEventListener('mouseleave', hideTip);
    });

    legend.innerHTML = seriesList.map((k, si) => {
      const lbl = stackMode === 'cat' ? CAT_META[k].label : k;
      return `<span class="legend-item" data-k="${esc(k)}"><span class="swatch" style="background:${seriesColor(k, si)}"></span>${esc(lbl)}</span>`;
    }).join('');
    legend.querySelectorAll('.legend-item').forEach(el => {
      el.addEventListener('click', () => {
        const k = el.dataset.k;
        if (!k || k === 'Other') return;
        if (stackMode === 'provider') state.prov = (state.prov === k ? '' : k);
        else if (stackMode === 'model') state.model = (state.model === k ? '' : k);
        else if (stackMode === 'project') state.proj = (state.proj === k ? '' : k);
        else return;
        syncFilterControls();
        renderAll();
      });
    });
  }

  function renderHBarList(containerId, items, metric, colorFn, clickFn) {
    const el = document.getElementById(containerId);
    if (!items.length) {
      el.innerHTML = `<div class="empty">No data</div>`;
      return;
    }
    const maxV = metricMax(items, metric);
    el.innerHTML = `<div class="bar-list">` + items.map((it, i) => {
      const v = metricValue(it, metric);
      const pctW = Math.max(0.8, (v / maxV) * 100);
      const clr = colorFn(it);
      return `<div class="bar-row" data-i="${i}">
        <div class="bar-label" title="${esc(it.name)}"><span class="swatch" style="background:${clr}"></span><span>${esc(it.name)}</span></div>
        <div class="bar-track"><div class="bar-fill" style="width:${pctW.toFixed(1)}%;background:${clr}"></div></div>
        <div class="bar-num">${metricLabel(it, metric)}</div>
      </div>`;
    }).join('') + `</div>`;
    el.querySelectorAll('.bar-row').forEach(row => {
      const it = items[Number(row.dataset.i)];
      row.addEventListener('mousemove', ev => {
        showTip(ev, `
          <div class="tt-title">${esc(it.name)}</div>
          ${it.provider && it.provider !== it.name ? `<div class="tt-row"><span>Provider</span><b>${esc(it.provider)}</b></div>` : ''}
          <div class="tt-row"><span>Passes</span><b>${fmtNum(it.passes)} (${fmtPct(it.sharePct)})</b></div>
          <div class="tt-row"><span>Total time</span><b>${it.hours.toFixed(1)} h</b></div>
          <div class="tt-row"><span>Median / Avg min</span><b>${it.p50Min.toFixed(1)} / ${it.avgMin.toFixed(1)} m</b></div>
          <div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:var(--prog)"></span>Moved %</span><b>${fmtPct(it.movedPct)} (${it.moved})</b></div>
          <div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:var(--good)"></span>Delivered %</span><b>${fmtPct(it.deliveredPct)} (${it.delivered})</b></div>
          <div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:var(--block)"></span>Blocked %</span><b>${fmtPct(it.blockedPct)}</b></div>
          <div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:var(--fail)"></span>Fail / No-chg</span><b>${it.fail} / ${it.no_change}</b></div>
          <div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:var(--infra)"></span>Infra</span><b>${it.infra}</b></div>
          <div class="tt-row"><span>Tokens</span><b>${fmtTok(it.tokens)}</b></div>
          <div class="tt-row"><span>Est. cost</span><b>${fmtUsd(it.costUsd)}</b></div>
          <div class="tt-row"><span>Usage / priced</span><b>${fmtPct(it.usagePct)} / ${fmtPct(it.pricedPct)}</b></div>
        `);
      });
      row.addEventListener('mouseleave', hideTip);
      if (clickFn) row.addEventListener('click', () => clickFn(it));
    });
  }

  function renderScatter(filtered) {
    const wrap = document.getElementById('scatterChart');
    const yKey = state.scatterY;
    const minN = state.scatterMinN;
    const list = groupBy(filtered.filter(r => r[6] !== MANUAL_IDX), r => models[r[2]]).filter(x => x.passes >= minN);
    if (!list.length) {
      wrap.innerHTML = `<div class="empty">No models with n &gt;= ${minN} match the current filters.</div>`;
      return;
    }
    const W = 980, H = 340;
    const padL = 54, padR = 24, padT = 20, padB = 44;
    const plotW = W - padL - padR;
    const plotH = H - padT - padB;
    const maxX = Math.max(...list.map(x => x.p50Min), 1) * 1.1;
    const xScale = v => padL + (v / maxX) * plotW;
    const yScale = v => padT + plotH - (Math.min(100, Math.max(0, v)) / 100) * plotH;
    const medX = median(list.map(x => x.p50Min));
    const medY = median(list.map(x => x[yKey]));
    const maxN = Math.max(...list.map(x => x.passes), 1);

    let svg = `<svg class="chart" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">`;
    for (let yv = 0; yv <= 100; yv += 20) {
      const y = yScale(yv);
      svg += `<line x1="${padL}" y1="${y}" x2="${padL + plotW}" y2="${y}" stroke="var(--grid)" stroke-width="1" />`;
      svg += `<text x="${padL - 8}" y="${y + 4}" text-anchor="end" fill="var(--muted)" font-size="10.5">${yv}%</text>`;
    }
    const xTicks = 6;
    for (let t = 0; t <= xTicks; t++) {
      const xv = (maxX / xTicks) * t;
      const x = xScale(xv);
      svg += `<line x1="${x}" y1="${padT}" x2="${x}" y2="${padT + plotH}" stroke="var(--grid)" stroke-width="1" />`;
      svg += `<text x="${x}" y="${H - 22}" text-anchor="middle" fill="var(--muted)" font-size="10.5">${xv.toFixed(1)}</text>`;
    }
    svg += `<text x="${padL + plotW / 2}" y="${H - 5}" text-anchor="middle" fill="var(--muted)" font-size="11">Median duration (minutes / pass)</text>`;
    svg += `<text x="14" y="${padT + plotH / 2}" text-anchor="middle" fill="var(--muted)" font-size="11" transform="rotate(-90 14 ${padT + plotH / 2})">${yKey === 'movedPct' ? 'Status Moved %' : 'Delivered %'}</text>`;

    // Reference lines
    svg += `<line x1="${xScale(medX)}" y1="${padT}" x2="${xScale(medX)}" y2="${padT + plotH}" stroke="var(--muted)" stroke-dasharray="4 3" opacity="0.65" />`;
    svg += `<line x1="${padL}" y1="${yScale(medY)}" x2="${padL + plotW}" y2="${yScale(medY)}" stroke="var(--muted)" stroke-dasharray="4 3" opacity="0.65" />`;
    svg += `<text x="${padL + 6}" y="${padT + 12}" fill="var(--good)" font-size="10" opacity="0.85">Fast &amp; High Success</text>`;

    list.sort((a, b) => b.passes - a.passes).forEach((it, i) => {
      const cx = xScale(it.p50Min);
      const cy = yScale(it[yKey]);
      const rad = 5 + Math.sqrt(it.passes / maxN) * 18;
      const clr = colorForProvider(it.provider);
      svg += `<circle class="sc-dot" data-i="${i}" cx="${cx.toFixed(1)}" cy="${cy.toFixed(1)}" r="${rad.toFixed(1)}" fill="${clr}" fill-opacity="0.62" stroke="${clr}" stroke-width="1.4" style="cursor:pointer" />`;
      if (rad >= 11 || list.length <= 16) {
        const shortName = it.name.length > 20 ? it.name.slice(0, 19) + '..' : it.name;
        svg += `<text x="${(cx + rad + 4).toFixed(1)}" y="${(cy + 3.5).toFixed(1)}" fill="var(--fg)" font-size="10" opacity="0.86">${esc(shortName)}</text>`;
      }
    });
    svg += `</svg>`;
    wrap.innerHTML = svg;
    wrap.querySelectorAll('.sc-dot').forEach(el => {
      const it = list[Number(el.dataset.i)];
      el.addEventListener('mousemove', ev => {
        showTip(ev, `
          <div class="tt-title">${esc(it.name)}</div>
          <div class="tt-row"><span>Provider</span><b>${esc(it.provider)}</b></div>
          <div class="tt-row"><span>Passes</span><b>${fmtNum(it.passes)}</b></div>
          <div class="tt-row"><span>Median / Avg min</span><b>${it.p50Min.toFixed(1)} / ${it.avgMin.toFixed(1)} m</b></div>
          <div class="tt-row"><span>Moved %</span><b>${fmtPct(it.movedPct)}</b></div>
          <div class="tt-row"><span>Delivered %</span><b>${fmtPct(it.deliveredPct)}</b></div>
          <div class="tt-row"><span>Tokens</span><b>${fmtTok(it.tokens)}</b></div>
          <div class="tt-row"><span>Est. cost</span><b>${fmtUsd(it.costUsd)}</b></div>
          <div class="tt-row"><span>Usage / priced</span><b>${fmtPct(it.usagePct)} / ${fmtPct(it.pricedPct)}</b></div>
        `);
      });
      el.addEventListener('mouseleave', hideTip);
      el.addEventListener('click', () => {
        state.model = state.model === it.name ? '' : it.name;
        syncFilterControls();
        renderAll();
      });
    });
  }

  function renderOutcomeMix(filtered) {
    const el = document.getElementById('mixChart');
    const legend = document.getElementById('catLegend');
    legend.innerHTML = CAT_ORDER.map(c =>
      `<span class="legend-item"><span class="swatch" style="background:${CAT_META[c].color}"></span>${CAT_META[c].label}</span>`
    ).join('');
    if (!filtered.length) { el.innerHTML = `<div class="empty">No data</div>`; return; }

    filtered = filtered.filter(r => r[6] !== MANUAL_IDX);
    if (!filtered.length) { el.innerHTML = `<div class="empty">No data</div>`; return; }
    let items;
    if (state.mixGroup === 'provider') items = groupBy(filtered, r => providers[r[1]]);
    else if (state.mixGroup === 'model') items = groupBy(filtered, r => models[r[2]]);
    else items = groupBy(filtered, r => projects[r[3]]);
    items.sort((a, b) => b.passes - a.passes);
    if (state.mixGroup !== 'provider') items = items.slice(0, 15);

    el.innerHTML = `<div class="bar-list">` + items.map((it, i) => {
      const segs = CAT_ORDER.map(c => {
        const cnt = it[c];
        if (!cnt) return '';
        const pctW = cnt * 100 / it.passes;
        return `<div class="stack-seg" style="width:${pctW.toFixed(2)}%;background:${CAT_META[c].color}"></div>`;
      }).join('');
      return `<div class="stack-row" data-i="${i}">
        <div class="bar-label" title="${esc(it.name)}">${esc(it.name)}</div>
        <div class="stack-track">${segs}</div>
        <div class="bar-num">${fmtPct(it.deliveredPct)}</div>
      </div>`;
    }).join('') + `</div>`;
    el.querySelectorAll('.stack-row').forEach(row => {
      const it = items[Number(row.dataset.i)];
      row.addEventListener('mousemove', ev => {
        let html = `<div class="tt-title">${esc(it.name)} (${fmtNum(it.passes)} passes)</div>`;
        CAT_ORDER.forEach(c => {
          const cnt = it[c];
          if (!cnt) return;
          html += `<div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:${CAT_META[c].color}"></span>${CAT_META[c].label}</span><b>${fmtNum(cnt)} (${fmtPct(cnt * 100 / it.passes)})</b></div>`;
        });
        showTip(ev, html);
      });
      row.addEventListener('mouseleave', hideTip);
      row.addEventListener('click', () => {
        if (state.mixGroup === 'provider') state.prov = state.prov === it.name ? '' : it.name;
        else if (state.mixGroup === 'model') state.model = state.model === it.name ? '' : it.name;
        else state.proj = state.proj === it.name ? '' : it.name;
        syncFilterControls();
        renderAll();
      });
    });
  }

  function renderTransitions(filtered) {
    const el = document.getElementById('transChart');
    if (!filtered.length) { el.innerHTML = `<div class="empty">No data</div>`; return; }
    const map = new Map();
    filtered = filtered.filter(r => r[6] !== MANUAL_IDX);
    if (!filtered.length) { el.innerHTML = `<div class="empty">No data</div>`; return; }
    for (const r of filtered) {
      const t = transitions[r[7]];
      const entry = map.get(t) || { name: t, count: 0, moved: r[5] };
      entry.count++;
      map.set(t, entry);
    }
    const top = Array.from(map.values()).sort((a, b) => b.count - a.count).slice(0, 15);
    const maxC = top[0].count || 1;
    el.innerHTML = `<div class="bar-list">` + top.map(t => {
      const pctW = (t.count / maxC) * 100;
      const clr = t.moved ? 'var(--prog)' : 'var(--nochg)';
      return `<div class="bar-row" style="cursor:default">
        <div class="bar-label" title="${esc(t.name)}">${esc(t.name)}</div>
        <div class="bar-track"><div class="bar-fill" style="width:${pctW.toFixed(1)}%;background:${clr}"></div></div>
        <div class="bar-num">${fmtNum(t.count)} (${fmtPct(t.count * 100 / filtered.length)})</div>
      </div>`;
    }).join('') + `</div>`;
  }

  function renderHeatmap(filtered) {
    const wrap = document.getElementById('heatmapWrap');
    if (!filtered.length) { wrap.innerHTML = `<div class="empty">No data</div>`; return; }
    const metric = state.hmMetric;
    const provTotals = new Map();
    const projTotals = new Map();
    const cellMap = new Map();
    for (const r of filtered) {
      const pj = projects[r[3]];
      const pv = providers[r[1]];
      projTotals.set(pj, (projTotals.get(pj) || 0) + 1);
      provTotals.set(pv, (provTotals.get(pv) || 0) + 1);
      const ck = `${pj}\0${pv}`;
      let b = cellMap.get(ck);
      if (!b) { b = createBucket(ck); cellMap.set(ck, b); }
      pushRow(b, r);
    }
    const pList = Array.from(provTotals.entries()).sort((a, b) => b[1] - a[1]).map(x => x[0]);
    const jList = Array.from(projTotals.entries()).sort((a, b) => b[1] - a[1]).map(x => x[0]);

    const cellValue = b => {
      if (metric === 'passes') return b.passes;
      if (metric === 'hours') return b.sec / 3600;
      if (metric === 'tokens') return b.tin + b.tout + b.tcr + b.tcw;
      if (metric === 'costUsd') return b.costUnits / 10000;
      if (metric === 'movedPct') return b.moved * 100 / ((b.passes - b.manual) || 1);
      return b.delivered * 100 / ((b.passes - b.manual) || 1);
    };
    let maxV = 0;
    cellMap.forEach(b => {
      const v = cellValue(b);
      if (v > maxV) maxV = v;
    });
    if (metric === 'movedPct' || metric === 'deliveredPct') maxV = 100;
    if (!maxV) maxV = 1;

    let html = `<table class="hm"><thead><tr><th class="col-hdr row-hdr">Project \\ Provider</th>`;
    pList.forEach(pv => { html += `<th class="col-hdr" data-prov="${esc(pv)}">${esc(pv)}</th>`; });
    html += `</tr></thead><tbody>`;
    jList.forEach(pj => {
      html += `<tr><th class="row-hdr" data-proj="${esc(pj)}">${esc(pj)}</th>`;
      pList.forEach(pv => {
        const b = cellMap.get(`${pj}\0${pv}`);
        if (!b) { html += `<td class="muted">-</td>`; return; }
        const val = cellValue(b);
        const alpha = Math.max(0.08, Math.min(0.85, val / maxV));
        const rgb = metric === 'deliveredPct' ? '31,136,61' : metric === 'movedPct' ? '47,129,247' : '9,105,218';
        const txt = metric === 'passes' ? fmtNum(b.passes) : metric === 'hours' ? val.toFixed(1)
          : metric === 'tokens' ? fmtTok(val) : metric === 'costUsd' ? fmtUsd(val) : `${Math.round(val)}%`;
        const fg = alpha > 0.52 ? '#ffffff' : 'var(--fg)';
        html += `<td class="cell" data-proj="${esc(pj)}" data-prov="${esc(pv)}" style="background:rgba(${rgb},${alpha.toFixed(2)});color:${fg}">${txt}</td>`;
      });
      html += `</tr>`;
    });
    html += `</tbody></table>`;
    wrap.innerHTML = html;
    wrap.querySelectorAll('td.cell').forEach(td => {
      const pj = td.dataset.proj, pv = td.dataset.prov;
      const b = cellMap.get(`${pj}\0${pv}`);
      td.addEventListener('mousemove', ev => {
        showTip(ev, `
          <div class="tt-title">${esc(pj)} x ${esc(pv)}</div>
          <div class="tt-row"><span>Passes</span><b>${fmtNum(b.passes)}</b></div>
          <div class="tt-row"><span>Hours</span><b>${fmtHours(b.sec)} h</b></div>
          <div class="tt-row"><span>Moved %</span><b>${fmtPct(b.moved * 100 / b.passes)}</b></div>
          <div class="tt-row"><span>Delivered %</span><b>${fmtPct(b.delivered * 100 / b.passes)}</b></div>
          <div class="tt-row"><span>Blocked / Fail</span><b>${b.blocked} / ${b.fail}</b></div>
        `);
      });
      td.addEventListener('mouseleave', hideTip);
      td.addEventListener('click', () => {
        state.proj = state.proj === pj ? '' : pj;
        state.prov = state.prov === pv ? '' : pv;
        syncFilterControls();
        renderAll();
      });
    });
    wrap.querySelectorAll('th.row-hdr[data-proj]').forEach(th => {
      th.addEventListener('click', () => {
        const pj = th.dataset.proj;
        state.proj = state.proj === pj ? '' : pj;
        syncFilterControls(); renderAll();
      });
    });
    wrap.querySelectorAll('th.col-hdr[data-prov]').forEach(th => {
      th.addEventListener('click', () => {
        const pv = th.dataset.prov;
        state.prov = state.prov === pv ? '' : pv;
        syncFilterControls(); renderAll();
      });
    });
  }

  function aggregateTickets() {
    const tDays = ticketData.days || [];
    const tProjs = ticketData.projects || [];
    const tRows = ticketData.rows || [];
    const byDay = new Map();
    const byProj = new Map();
    const byDayProjC = new Map();
    const byDayProjA = new Map();
    let crCnt = 0, crCx = 0, crRated = 0;
    let arCnt = 0, arCx = 0, arRated = 0;
    function getBucket(map, name) {
      let b = map.get(name);
      if (!b) {
        b = { name, created: 0, createdCx: 0, createdRated: 0, archived: 0, archivedCx: 0, archivedRated: 0 };
        map.set(name, b);
      }
      return b;
    }
    for (let i = 0; i < tRows.length; i++) {
      const [pi, ci, ai, cx] = tRows[i];
      const pj = tProjs[pi] || '(none)';
      if (state.proj && pj !== state.proj) continue;
      if (state.exclSandbox && isSandboxProj(pj)) continue;
      const cd = ci >= 0 ? tDays[ci] : '';
      const ad = ai >= 0 ? tDays[ai] : '';
      const cIn = cd && (!state.from || cd >= state.from) && (!state.to || cd <= state.to);
      const aIn = ad && (!state.from || ad >= state.from) && (!state.to || ad <= state.to);
      if (cIn) {
        crCnt++;
        const db = getBucket(byDay, cd);
        const pb = getBucket(byProj, pj);
        db.created++; pb.created++;
        if (cx >= 0) { crCx += cx; crRated++; db.createdCx += cx; db.createdRated++; pb.createdCx += cx; pb.createdRated++; }
        const km = byDayProjC.get(cd) || {};
        km[pj] = (km[pj] || 0) + (state.tkMetric === 'cx' ? Math.max(0, cx) : 1);
        byDayProjC.set(cd, km);
      }
      if (aIn) {
        arCnt++;
        const db = getBucket(byDay, ad);
        const pb = getBucket(byProj, pj);
        db.archived++; pb.archived++;
        if (cx >= 0) { arCx += cx; arRated++; db.archivedCx += cx; db.archivedRated++; pb.archivedCx += cx; pb.archivedRated++; }
        const km = byDayProjA.get(ad) || {};
        km[pj] = (km[pj] || 0) + (state.tkMetric === 'cx' ? Math.max(0, cx) : 1);
        byDayProjA.set(ad, km);
      }
    }
    const finalize = b => ({
      ...b,
      avgCreatedCx: b.createdRated ? (b.createdCx / b.createdRated) : 0,
      avgArchivedCx: b.archivedRated ? (b.archivedCx / b.archivedRated) : 0,
      net: b.created - b.archived,
      netCx: b.createdCx - b.archivedCx,
    });
    return {
      crCnt, crCx, crRated, arCnt, arCx, arRated,
      days: Array.from(byDay.values()).map(finalize).sort((a, b) => a.name.localeCompare(b.name)),
      projects: Array.from(byProj.values()).map(finalize),
      byDayProjC, byDayProjA,
    };
  }

  function renderTickets() {
    const kpiEl = document.getElementById('ticketKpiGrid');
    const tlEl = document.getElementById('ticketTimelineChart');
    const lgEl = document.getElementById('ticketTimelineLegend');
    const pjEl = document.getElementById('ticketProjChart');
    const tk = aggregateTickets();
    lastTicketAgg = tk;

    const activeDays = tk.days.length;
    const netCnt = tk.crCnt - tk.arCnt;
    const netCx = tk.crCx - tk.arCx;
    const totEvents = tk.crCnt + tk.arCnt;
    const totRated = tk.crRated + tk.arRated;
    const sign = v => (v > 0 ? '+' : '') + fmtNum(v);
    kpiEl.innerHTML = `
      <div class="kpi">
        <div class="kpi-label">Created Tickets</div>
        <div class="kpi-val" style="color:var(--prog)">${fmtNum(tk.crCnt)}</div>
        <div class="kpi-sub">${(tk.crCnt / (activeDays || 1)).toFixed(1)}/day | Cx sum ${fmtNum(tk.crCx)} (avg ${(tk.crRated ? tk.crCx / tk.crRated : 0).toFixed(1)})</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Archived Tickets</div>
        <div class="kpi-val" style="color:var(--good)">${fmtNum(tk.arCnt)}</div>
        <div class="kpi-sub">${(tk.arCnt / (activeDays || 1)).toFixed(1)}/day | Cx sum ${fmtNum(tk.arCx)} (avg ${(tk.arRated ? tk.arCx / tk.arRated : 0).toFixed(1)})</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Net Backlog Delta</div>
        <div class="kpi-val">${sign(netCnt)}</div>
        <div class="kpi-sub">Net Cx ${sign(netCx)} (Created - Archived)</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Complexity Coverage</div>
        <div class="kpi-val">${totEvents ? fmtPct(totRated * 100 / totEvents) : '0.0%'}</div>
        <div class="kpi-sub">${fmtNum(totRated)} / ${fmtNum(totEvents)} ticket events rated</div>
      </div>
    `;

    if (!tk.days.length) {
      tlEl.innerHTML = `<div class="empty">No ticket ledger data matches the current filters.</div>`;
      lgEl.innerHTML = '';
      pjEl.innerHTML = `<div class="empty">No data</div>`;
      return;
    }

    const dayList = [];
    const d0 = new Date(`${tk.days[0].name}T00:00:00Z`);
    const d1 = new Date(`${tk.days[tk.days.length - 1].name}T00:00:00Z`);
    for (let d = new Date(d0); d <= d1 && dayList.length <= 400; d.setUTCDate(d.getUTCDate() + 1)) {
      dayList.push(d.toISOString().slice(0, 10));
    }
    const dayMap = new Map(tk.days.map(x => [x.name, x]));
    const isCx = state.tkMetric === 'cx';
    const W = Math.max(760, dayList.length * 18 + 90);
    const H = 250;
    const padL = 48, padR = 20, padT = 16, padB = 44;
    const plotW = W - padL - padR;
    const plotH = H - padT - padB;
    const xStep = Math.max(1, Math.ceil(dayList.length / 18));

    if (state.tkMode === 'pair') {
      let maxV = 1;
      dayList.forEach(d => {
        const b = dayMap.get(d);
        if (!b) return;
        maxV = Math.max(maxV, isCx ? b.createdCx : b.created, isCx ? b.archivedCx : b.archived);
      });
      const slotW = plotW / dayList.length;
      const bw = Math.max(1.5, (slotW - 3) / 2);
      const yS = v => padT + plotH - (v / maxV) * plotH;
      let svg = `<svg class="chart" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">`;
      for (let t = 0; t <= 4; t++) {
        const v = (maxV / 4) * t;
        const y = yS(v);
        svg += `<line x1="${padL}" y1="${y}" x2="${padL + plotW}" y2="${y}" stroke="var(--grid)" stroke-width="1" />`;
        svg += `<text x="${padL - 6}" y="${y + 4}" text-anchor="end" fill="var(--muted)" font-size="10.5">${fmtNum(Math.round(v))}</text>`;
      }
      dayList.forEach((d, i) => {
        const b = dayMap.get(d);
        const x = padL + i * slotW + 1.5;
        if (b) {
          const cv = isCx ? b.createdCx : b.created;
          const av = isCx ? b.archivedCx : b.archived;
          if (cv > 0) svg += `<rect x="${x}" y="${yS(cv)}" width="${bw}" height="${(cv / maxV) * plotH}" fill="var(--prog)" rx="1" />`;
          if (av > 0) svg += `<rect x="${x + bw}" y="${yS(av)}" width="${bw}" height="${(av / maxV) * plotH}" fill="var(--good)" rx="1" />`;
        }
        if (i % xStep === 0 || i === dayList.length - 1) {
          const xc = x + bw;
          svg += `<text x="${xc}" y="${H - 20}" text-anchor="middle" fill="var(--muted)" font-size="10" transform="rotate(-25 ${xc} ${H - 20})">${d.slice(5)}</text>`;
        }
        svg += `<rect class="tk-hit" data-i="${i}" x="${padL + i * slotW}" y="${padT}" width="${slotW}" height="${plotH}" fill="transparent" />`;
      });
      svg += `</svg>`;
      tlEl.innerHTML = svg;
      tlEl.querySelectorAll('.tk-hit').forEach(el => {
        el.addEventListener('mousemove', ev => {
          const d = dayList[Number(el.dataset.i)];
          const b = dayMap.get(d);
          if (!b) { showTip(ev, `<div class="tt-title">${d}</div><div class="muted">No ticket changes</div>`); return; }
          showTip(ev, `
            <div class="tt-title">${d}</div>
            <div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:var(--prog)"></span>Created</span><b>${fmtNum(b.created)} (Cx ${fmtNum(b.createdCx)})</b></div>
            <div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:var(--good)"></span>Archived</span><b>${fmtNum(b.archived)} (Cx ${fmtNum(b.archivedCx)})</b></div>
            <div class="tt-row"><span>Net Delta</span><b>${sign(b.net)} (Cx ${sign(b.netCx)})</b></div>
          `);
        });
        el.addEventListener('mouseleave', hideTip);
      });
      lgEl.innerHTML = `
        <span class="legend-item"><span class="swatch" style="background:var(--prog)"></span>Created ${isCx ? '(Cx sum)' : ''}</span>
        <span class="legend-item"><span class="swatch" style="background:var(--good)"></span>Archived ${isCx ? '(Cx sum)' : ''}</span>
      `;
    } else {
      const srcMap = state.tkMode === 'created_proj' ? tk.byDayProjC : tk.byDayProjA;
      const totByPj = new Map();
      srcMap.forEach(km => { Object.entries(km).forEach(([pj, v]) => totByPj.set(pj, (totByPj.get(pj) || 0) + v)); });
      const sortedPj = Array.from(totByPj.entries()).sort((a, b) => b[1] - a[1]);
      const series = sortedPj.slice(0, 10).map(x => x[0]);
      const sSet = new Set(series);
      if (sortedPj.length > 10) series.push('Other');
      const sColor = (k, i) => k === 'Other' ? '#94a3b8' : colorForIndex(i);
      const totals = dayList.map(d => {
        const km = srcMap.get(d);
        if (!km) return 0;
        return Object.values(km).reduce((s, v) => s + v, 0);
      });
      const maxV = Math.max(...totals, 1);
      const slotW = plotW / dayList.length;
      const bw = Math.max(2, slotW - 2);
      const yS = v => padT + plotH - (v / maxV) * plotH;
      let svg = `<svg class="chart" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">`;
      for (let t = 0; t <= 4; t++) {
        const v = (maxV / 4) * t;
        const y = yS(v);
        svg += `<line x1="${padL}" y1="${y}" x2="${padL + plotW}" y2="${y}" stroke="var(--grid)" stroke-width="1" />`;
        svg += `<text x="${padL - 6}" y="${y + 4}" text-anchor="end" fill="var(--muted)" font-size="10.5">${fmtNum(Math.round(v))}</text>`;
      }
      dayList.forEach((d, i) => {
        const km = srcMap.get(d) || {};
        const collapsed = {};
        Object.entries(km).forEach(([pj, v]) => { const k = sSet.has(pj) ? pj : 'Other'; collapsed[k] = (collapsed[k] || 0) + v; });
        const x = padL + i * slotW + 1;
        let yB = padT + plotH;
        series.forEach((k, si) => {
          const v = collapsed[k] || 0;
          if (!v) return;
          const h = (v / maxV) * plotH;
          yB -= h;
          svg += `<rect x="${x}" y="${yB}" width="${bw}" height="${h}" fill="${sColor(k, si)}" />`;
        });
        if (i % xStep === 0 || i === dayList.length - 1) {
          const xc = x + bw / 2;
          svg += `<text x="${xc}" y="${H - 20}" text-anchor="middle" fill="var(--muted)" font-size="10" transform="rotate(-25 ${xc} ${H - 20})">${d.slice(5)}</text>`;
        }
        svg += `<rect class="tk-hit" data-i="${i}" x="${padL + i * slotW}" y="${padT}" width="${slotW}" height="${plotH}" fill="transparent" />`;
      });
      svg += `</svg>`;
      tlEl.innerHTML = svg;
      tlEl.querySelectorAll('.tk-hit').forEach(el => {
        el.addEventListener('mousemove', ev => {
          const i = Number(el.dataset.i);
          const d = dayList[i];
          const tot = totals[i];
          if (!tot) { showTip(ev, `<div class="tt-title">${d}</div><div class="muted">No tickets</div>`); return; }
          const km = srcMap.get(d) || {};
          const collapsed = {};
          Object.entries(km).forEach(([pj, v]) => { const k = sSet.has(pj) ? pj : 'Other'; collapsed[k] = (collapsed[k] || 0) + v; });
          let body = `<div class="tt-title">${d} - ${fmtNum(tot)} ${isCx ? 'Cx sum' : 'tickets'}</div>`;
          series.forEach((k, si) => {
            const v = collapsed[k] || 0;
            if (!v) return;
            body += `<div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:${sColor(k, si)}"></span>${esc(k)}</span><b>${fmtNum(v)}</b></div>`;
          });
          showTip(ev, body);
        });
        el.addEventListener('mouseleave', hideTip);
      });
      lgEl.innerHTML = series.map((k, si) =>
        `<span class="legend-item" data-pj="${esc(k)}"><span class="swatch" style="background:${sColor(k, si)}"></span>${esc(k)}</span>`
      ).join('');
      lgEl.querySelectorAll('.legend-item').forEach(el => {
        el.addEventListener('click', () => {
          const pj = el.dataset.pj;
          if (!pj || pj === 'Other') return;
          state.proj = state.proj === pj ? '' : pj;
          syncFilterControls(); renderAll();
        });
      });
    }

    // Horizontal bar chart by project
    const pm = state.tkProjMetric;
    const pjList = tk.projects.slice().sort((a, b) => Math.abs(b[pm]) - Math.abs(a[pm]) || b.created - a.created);
    const maxP = Math.max(...pjList.map(x => Math.abs(x[pm])), 1);
    pjEl.innerHTML = `<div class="bar-list">` + pjList.map((it, i) => {
      const val = it[pm];
      const pctW = Math.max(0.8, (Math.abs(val) / maxP) * 100);
      const clr = pm === 'archived' || pm === 'archivedCx' ? 'var(--good)' : (pm === 'net' ? (val >= 0 ? 'var(--block)' : 'var(--good)') : 'var(--prog)');
      const lbl = pm === 'net' ? sign(val) : fmtNum(val);
      return `<div class="bar-row" data-i="${i}">
        <div class="bar-label" title="${esc(it.name)}"><span class="swatch" style="background:${clr}"></span><span>${esc(it.name)}</span></div>
        <div class="bar-track"><div class="bar-fill" style="width:${pctW.toFixed(1)}%;background:${clr}"></div></div>
        <div class="bar-num">${lbl}</div>
      </div>`;
    }).join('') + `</div>`;
    pjEl.querySelectorAll('.bar-row').forEach(row => {
      const it = pjList[Number(row.dataset.i)];
      row.addEventListener('mousemove', ev => {
        showTip(ev, `
          <div class="tt-title">${esc(it.name)}</div>
          <div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:var(--prog)"></span>Created</span><b>${fmtNum(it.created)} (Cx ${fmtNum(it.createdCx)}, avg ${it.avgCreatedCx.toFixed(1)})</b></div>
          <div class="tt-row"><span class="tt-key"><span class="tt-dot" style="background:var(--good)"></span>Archived</span><b>${fmtNum(it.archived)} (Cx ${fmtNum(it.archivedCx)}, avg ${it.avgArchivedCx.toFixed(1)})</b></div>
          <div class="tt-row"><span>Net Delta</span><b>${sign(it.net)} (Cx ${sign(it.netCx)})</b></div>
        `);
      });
      row.addEventListener('mouseleave', hideTip);
      row.addEventListener('click', () => {
        state.proj = state.proj === it.name ? '' : it.name;
        syncFilterControls(); renderAll();
      });
    });
  }

  let lastTicketAgg = { days: [], projects: [] };
  let lastTableRows = [];
  let lastTableCols = [];
  function renderTable(filtered) {
    const wrap = document.getElementById('dataTableWrap');
    let items;
    let cols;
    const isTicketTab = state.tableTab === 'tickets_proj' || state.tableTab === 'tickets_days';
    if (isTicketTab) {
      items = (state.tableTab === 'tickets_proj' ? lastTicketAgg.projects : lastTicketAgg.days).slice();
      cols = [
        { k: 'name', label: state.tableTab === 'tickets_days' ? 'Day' : 'Project', left: true },
        { k: 'created', label: 'Created' },
        { k: 'createdCx', label: 'Created Cx' },
        { k: 'avgCreatedCx', label: 'Avg Cr Cx', fmt: v => v.toFixed(1) },
        { k: 'archived', label: 'Archived' },
        { k: 'archivedCx', label: 'Archived Cx' },
        { k: 'avgArchivedCx', label: 'Avg Ar Cx', fmt: v => v.toFixed(1) },
        { k: 'net', label: 'Net Count', fmt: v => (v > 0 ? '+' : '') + fmtNum(v) },
        { k: 'netCx', label: 'Net Cx', fmt: v => (v > 0 ? '+' : '') + fmtNum(v) },
      ];
    } else {
      if (state.tableTab === 'models') items = groupBy(filtered, r => models[r[2]]);
      else if (state.tableTab === 'providers') items = groupBy(filtered, r => providers[r[1]]);
      else if (state.tableTab === 'projects') items = groupBy(filtered, r => projects[r[3]]);
      else items = groupBy(filtered, r => days[r[0]]);
      cols = [
        { k: 'name', label: state.tableTab === 'days' ? 'Day' : 'Name', left: true },
      ];
      if (state.tableTab === 'models') cols.push({ k: 'provider', label: 'Provider', left: true });
      cols.push(
        { k: 'passes', label: 'Passes' },
        { k: 'sharePct', label: 'Share %', fmt: v => fmtPct(v) },
        { k: 'hours', label: 'Hours', fmt: v => v.toFixed(1) },
        { k: 'avgMin', label: 'Avg Min', fmt: v => v.toFixed(1) },
        { k: 'p50Min', label: 'p50 Min', fmt: v => v.toFixed(1) },
        { k: 'movedPct', label: 'Moved %', fmt: v => fmtPct(v) },
        { k: 'deliveredPct', label: 'Delivered %', fmt: v => fmtPct(v) },
        { k: 'progressedPct', label: 'Progressed %', fmt: v => fmtPct(v) },
        { k: 'blockedPct', label: 'Blocked %', fmt: v => fmtPct(v) },
        { k: 'failOrNoChangePct', label: 'Fail/NoChg %', fmt: v => fmtPct(v) },
        { k: 'infraPct', label: 'Infra %', fmt: v => fmtPct(v) },
        { k: 'tickets', label: 'Tickets' },
        { k: 'tin', label: 'Input', fmt: v => fmtTok(v) },
        { k: 'tout', label: 'Output', fmt: v => fmtTok(v) },
        { k: 'tcr', label: 'Cache read', fmt: v => fmtTok(v) },
        { k: 'tcw', label: 'Cache write', fmt: v => fmtTok(v) },
        { k: 'costUsd', label: 'Est. Cost', fmt: v => fmtUsd(v) },
        { k: 'costPerTicket', label: '$/Ticket', fmt: v => fmtUsd(v) },
        { k: 'usagePct', label: 'Usage %', fmt: v => fmtPct(v) },
        { k: 'pricedPct', label: 'Priced %', fmt: v => fmtPct(v) },
      );
    }

    if (state.search) {
      items = items.filter(it =>
        it.name.toLowerCase().includes(state.search) ||
        (it.provider && it.provider.toLowerCase().includes(state.search))
      );
    }

    const sk = state.sortKey;
    const sd = state.sortDir;
    items.sort((a, b) => {
      const va = a[sk], vb = b[sk];
      if (typeof va === 'string' && typeof vb === 'string') return va.localeCompare(vb) * sd;
      return ((va || 0) - (vb || 0)) * sd;
    });

    lastTableRows = items;
    lastTableCols = cols;
    if (!items.length) {
      wrap.innerHTML = `<div class="empty">No rows match the current filter.</div>`;
      return;
    }

    let html = `<table class="data"><thead><tr>`;
    cols.forEach(c => {
      const arrow = sk === c.k ? (sd > 0 ? ' ▲' : ' ▼') : '';
      html += `<th class="${c.left ? 'left' : ''}" data-k="${c.k}">${esc(c.label)}${arrow}</th>`;
    });
    html += `</tr></thead><tbody>`;
    items.forEach(it => {
      html += `<tr>`;
      cols.forEach(c => {
        if (c.k === 'name') {
          const dot = (state.tableTab === 'providers')
            ? `<span class="mini-pill" style="background:${colorForProvider(it.name)}"></span>`
            : (state.tableTab === 'models')
              ? `<span class="mini-pill" style="background:${colorForProvider(it.provider)}"></span>`
              : '';
          html += `<td class="left">${dot}${esc(it.name)}</td>`;
        } else if (c.k === 'provider') {
          html += `<td class="left">${esc(it.provider)}</td>`;
        } else {
          const txt = c.fmt ? c.fmt(it[c.k]) : fmtNum(it[c.k]);
          html += `<td>${esc(txt)}</td>`;
        }
      });
      html += `</tr>`;
    });
    html += `</tbody></table>`;
    wrap.innerHTML = html;
    wrap.querySelectorAll('th[data-k]').forEach(th => {
      th.addEventListener('click', () => {
        const k = th.dataset.k;
        if (state.sortKey === k) state.sortDir *= -1;
        else { state.sortKey = k; state.sortDir = (k === 'name' || k === 'provider') ? 1 : -1; }
        renderTable(lastFiltered);
      });
    });
  }

  document.getElementById('btnExportCsv').addEventListener('click', () => {
    if (!lastTableCols.length) return;
    const csvCell = v => `"${String(v ?? '').replace(/"/g, '""')}"`;
    const lines = [lastTableCols.map(c => csvCell(c.label)).join(',')];
    lastTableRows.forEach(it => {
      lines.push(lastTableCols.map(c => {
        const raw = it[c.k];
        if (c.k === 'costUsd' || c.k === 'costPerTicket') return csvCell(raw > 0 ? raw.toFixed(4) : '');
        if (['tin', 'tout', 'tcr', 'tcw'].includes(c.k)) return csvCell(raw);
        if (typeof raw === 'number' && c.fmt) return csvCell(raw.toFixed(2));
        return csvCell(raw);
      }).join(','));
    });
    const blob = new Blob([lines.join('\r\n')], { type: 'text/csv;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `pq-usage-${state.tableTab}-${state.to || 'all'}.csv`;
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  });

  let lastFiltered = [];
  function renderAll() {
    const filtered = getFiltered();
    lastFiltered = filtered;
    renderKpis(filtered);
    renderTimeline(filtered);

    const provItems = groupBy(filtered, r => providers[r[1]])
      .sort((a, b) => metricValue(b, state.provMetric) - metricValue(a, state.provMetric));
    renderHBarList('provChart', provItems, state.provMetric, it => colorForProvider(it.name), it => {
      state.prov = state.prov === it.name ? '' : it.name;
      syncFilterControls(); renderAll();
    });

    let modItems = groupBy(filtered, r => models[r[2]])
      .sort((a, b) => metricValue(b, state.modelMetric) - metricValue(a, state.modelMetric));
    if (state.modelTop > 0) modItems = modItems.slice(0, state.modelTop);
    renderHBarList('modelChart', modItems, state.modelMetric, it => colorForProvider(it.provider), it => {
      state.model = state.model === it.name ? '' : it.name;
      syncFilterControls(); renderAll();
    });

    renderScatter(filtered);
    renderOutcomeMix(filtered);
    renderTransitions(filtered);

    const projItems = groupBy(filtered, r => projects[r[3]])
      .sort((a, b) => metricValue(b, state.projMetric) - metricValue(a, state.projMetric));
    renderHBarList('projChart', projItems, state.projMetric, it => colorForProvider(it.provider), it => {
      state.proj = state.proj === it.name ? '' : it.name;
      syncFilterControls(); renderAll();
    });

    renderHeatmap(filtered);
    renderTickets();
    renderTable(filtered);
  }

  applyPreset(DATA.defaultDays || 0);
})();
</script>
</body>
</html>
"""


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Generate/update interactive HTML usage & success charts for PQ providers, models, and projects."
    )
    parser.add_argument(
        "--portfolio-root",
        default=None,
        help="Portfolio state directory (default: $SZA_PORTFOLIO_ROOT or ~/.sza/portfolio)",
    )
    parser.add_argument(
        "--runs",
        default=None,
        help="Path to runs.jsonl (default: <portfolio-root>/runs.jsonl)",
    )
    parser.add_argument(
        "--history",
        default=None,
        help="Path to incremental history JSON (default: <out-dir>/pq-usage-history.json)",
    )
    parser.add_argument(
        "--out",
        default=None,
        help="Output HTML path (default: <portfolio-root>/reports/pq-usage-charts.html)",
    )
    parser.add_argument(
        "--days",
        type=int,
        default=0,
        help="Initial preset window in HTML (0 = All, 7, 14, 30, ..; full history is always embedded)",
    )
    parser.add_argument(
        "--since",
        default=None,
        help="Persistent inclusive chart start date YYYY-MM-DD, or 'all'/'none' to clear (raw history stays intact)",
    )
    parser.add_argument(
        "--rebuild",
        action="store_true",
        help="Discard existing history JSON and rebuild strictly from runs.jsonl",
    )
    parser.add_argument(
        "--no-backfill",
        action="store_true",
        help="Do not read missing usage from the OpenCode and Muse session stores",
    )
    parser.add_argument(
        "--no-local-claude",
        action="store_true",
        help="Do not ingest local interactive Claude Code sessions from ~/.claude/projects",
    )
    parser.add_argument(
        "--open",
        action="store_true",
        dest="open_browser",
        help="Open generated HTML file in the default browser",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        dest="as_json",
        help="Print compact JSON summary to stdout",
    )
    return parser.parse_args(argv)


def open_in_browser(html_path: Path) -> None:
    try:
        if hasattr(os, "startfile"):
            os.startfile(str(html_path))  # type: ignore[attr-defined]
        else:
            webbrowser.open(html_path.resolve().as_uri())
    except OSError as exc:
        print(f"pq-usage-charts: could not open browser: {exc}", file=sys.stderr)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if args.days < 0:
        print(f"pq-usage-charts: invalid --days={args.days}", file=sys.stderr)
        return 2
    parsed_since, since_err = parse_since_arg(args.since)
    if since_err:
        print(f"pq-usage-charts: {since_err}", file=sys.stderr)
        return 2

    portfolio_root = resolve_portfolio_root(args.portfolio_root)
    runs_path = Path(args.runs) if args.runs else (portfolio_root / "runs.jsonl")
    if not runs_path.is_file():
        print(f"pq-usage-charts: runs file not found: {runs_path}", file=sys.stderr)
        return 2

    out_path = (
        Path(args.out)
        if args.out
        else (portfolio_root / "reports" / "pq-usage-charts.html")
    )
    history_path = (
        Path(args.history)
        if args.history
        else (out_path.parent / "pq-usage-history.json")
    )

    try:
        with history_lock(history_path, timeout_sec=_lock_timeout_sec()):
            records, saved_since, file_cache, tickets, ticket_file_cache = load_history(
                history_path, rebuild=bool(args.rebuild)
            )
            _, added, updated = merge_runs(records, runs_path)
            tickets_added, tickets_updated = collect_tickets(tickets, ticket_file_cache, portfolio_root)
            filled = 0 if args.no_backfill else backfill_usage(records, portfolio_root)
            for rec in records.values():
                if rec.get("out") == "manual":
                    continue
                resolved = resolve_claude_model(
                    str(rec.get("agent") or ""),
                    str(rec.get("model") or ""),
                    str(rec.get("um") or ""),
                    str(rec.get("day") or ""),
                )
                if resolved != rec.get("model"):
                    rec["model"] = resolved
                    updated += 1

            batch_dir = Path(__file__).resolve().parent / "harness" / "batch"
            prices = {} if args.no_backfill else load_prices(batch_dir)

            env_claude = os.environ.get("SZA_CLAUDE_PROJECTS")
            claude_root: Path | None = None
            if env_claude:
                claude_root = Path(env_claude)
            elif not args.no_local_claude and not args.no_backfill:
                try:
                    tmp_root = Path(tempfile.gettempdir()).resolve()
                    is_temp_portfolio = portfolio_root.resolve().is_relative_to(tmp_root)
                except (OSError, ValueError):
                    is_temp_portfolio = False
                if not is_temp_portfolio:
                    claude_root = Path.home() / ".claude" / "projects"

            local_added = local_updated = 0
            if claude_root is not None:
                local_added, local_updated = merge_local_claude(
                    records, file_cache, claude_root, portfolio_root, prices
                )
                added += local_added
                updated += local_updated

            ext_added, ext_updated = merge_external(records, portfolio_root / "external", load_prices(batch_dir))
            added += ext_added
            updated += ext_updated
            effective_since = saved_since if parsed_since is None else parsed_since

            now_iso = datetime.now().strftime("%Y-%m-%dT%H:%M:%S")
            history_obj = {
                "schemaVersion": SCHEMA_VERSION,
                "updatedAt": now_iso,
                "since": effective_since,
                "localClaudeFiles": file_cache,
                "tickets": tickets,
                "ticketFileCache": ticket_file_cache,
                "records": records,
            }
            atomic_write_text(
                history_path,
                json.dumps(history_obj, separators=(",", ":"), ensure_ascii=False) + "\n",
            )

            if effective_since:
                visible_records = {
                    k: v for k, v in records.items() if str(v.get("day") or "") >= effective_since
                }
                excluded_passes = len(records) - len(visible_records)
            else:
                visible_records = records
                excluded_passes = 0

            ticket_block = build_ticket_block(tickets, effective_since)

            payload = build_compact_payload(
                records=visible_records,
                default_days=int(args.days),
                generated_at=now_iso,
                runs_path=str(runs_path),
                history_path=str(history_path),
                prices=prices,
                since_cutoff=effective_since,
                excluded_before_since=excluded_passes,
                ticket_data=ticket_block,
            )
            html_text = render_html(payload)
            atomic_write_text(out_path, html_text)
    except TimeoutError as exc:
        print(f"pq-usage-charts: {exc}", file=sys.stderr)
        return 3

    days_list = payload["days"]
    tk_rows = ticket_block["rows"]
    tk_created = sum(1 for r in tk_rows if r[1] >= 0 and (not effective_since or ticket_block["days"][r[1]] >= effective_since))
    tk_archived = sum(1 for r in tk_rows if r[2] >= 0 and (not effective_since or ticket_block["days"][r[2]] >= effective_since))
    summary = {
        "htmlPath": str(out_path),
        "historyPath": str(history_path),
        "totalPasses": len(payload["rows"]),
        "addedPasses": added,
        "updatedPasses": updated,
        "since": effective_since,
        "excludedPasses": excluded_passes,
        "filledPasses": filled,
        "localClaudeAdded": local_added,
        "localClaudeUpdated": local_updated,
        "localClaudeRows": sum(1 for r in visible_records.values() if r.get("src") == "local-claude"),
        "externalRows": sum(1 for r in visible_records.values() if r.get("out") == "manual"),
        "ticketsTotal": len(tk_rows),
        "ticketsCreated": tk_created,
        "ticketsArchived": tk_archived,
        "ticketsAdded": tickets_added,
        "ticketsUpdated": tickets_updated,
        "withUsage": sum(1 for r in payload["rows"] if r[9] >= 0),
        "priced": sum(1 for r in payload["rows"] if r[8] >= 0),
        "minDay": days_list[0] if days_list else "",
        "maxDay": days_list[-1] if days_list else "",
        "providers": len(payload["providers"]),
        "models": len(payload["models"]),
        "projects": len(payload["projects"]),
    }

    if args.as_json:
        print(json.dumps(summary, ensure_ascii=False))
    else:
        since_txt = f", since {effective_since} ({excluded_passes} excluded)" if effective_since else ""
        print(
            f"pq-usage-charts: {summary['htmlPath']} "
            f"({summary['totalPasses']} passes, +{added} new, {updated} updated{since_txt}, "
            f"usage of {summary['withUsage']}, priced {summary['priced']}, "
            f"{filled} read from session stores, {summary['localClaudeRows']} local Claude, "
            f"{summary['minDay']} .. {summary['maxDay']}, "
            f"{summary['providers']} providers, {summary['models']} models, "
            f"{summary['projects']} projects)"
        )

    if args.open_browser:
        open_in_browser(out_path)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
