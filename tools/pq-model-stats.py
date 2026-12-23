#!/usr/bin/env python3
"""Weekly PQ runner model productivity and intelligence audit.

Reads portfolio run records (`runs.jsonl`), registry routes (`repos.json`),
event logs (`log/events-*.jsonl` and `log/archive/events-*.jsonl`), and
pass logs (`<repo>/temp/spec-queue/<id>.<agent>.log`) to evaluate every active
and newly introduced model without hardcoded model lists.
"""

from __future__ import annotations

import argparse
import fnmatch
import importlib.util
import json
import os
import re
import statistics
import sys
from collections import Counter, defaultdict
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any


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


def _fd_mkdir(path: Path) -> None:
    fd = _load_filedo_cli()
    if fd is not None:
        fd.mkdir(path, permanent=True)
        return
    path.mkdir(parents=True, exist_ok=True)


def _fd_write_text(path: Path, content: str, encoding: str = "utf-8") -> None:
    fd = _load_filedo_cli()
    if fd is not None:
        fd.write_text(path, content, replace=True, encoding=encoding, newline=None)
        return
    path.write_text(content, encoding=encoding)


def _fd_list_files(root: Path, name: str = "*") -> list[Path]:
    fd = _load_filedo_cli()
    if fd is not None:
        return fd.list_files(root, name=name, recurse=False)
    if not root.is_dir():
        return []
    return [p for p in root.iterdir() if p.is_file() and (name == "*" or fnmatch.fnmatch(p.name, name))]

SCHEMA_VERSION = 1

NEUTRAL_OUTCOMES = {
    "limit-hit",
    "launch-failed",
    "claim-lost-before-launch",
    "provider-error",
    "killed",
    "halted",
}
DELIVERED_STATUSES = {"Implemented", "Verified", "Archived"}
BLOCKED_STATUSES = {
    "BlockQuestions",
    "BlockByOtherTask",
    "BlockNeedUserTest",
    "BlockExternal",
}
REOPEN_TARGET_STATUSES = {
    "Draft",
    "Approved",
    "In Progress",
    "Partial",
    "Broken",
    "BlockQuestions",
    "BlockNeedUserTest",
}
INFRA_CATS = {"infra_limit", "midpass_limit", "infra_api_err", "infra_agy_hang"}

LIMIT_TAIL_RE = re.compile(
    r"usage limit|rate limit|quota|resource_exhausted", re.IGNORECASE
)
API_ERR_TAIL_RE = re.compile(
    r"NOT_FOUND \(code 404\)|AGY_ERROR", re.IGNORECASE
)
AGY_HANG_TAIL_RE = re.compile(
    r"root agent idle; waiting for \d+ background task", re.IGNORECASE
)
SNAPSHOT_FILE_RE = re.compile(r"^pq-model-weekly-(\d{4}-\d{2}-\d{2})\.json$")


def resolve_portfolio_root(arg_root: str | None) -> Path:
    if arg_root:
        return Path(arg_root)
    env_root = os.environ.get("SZA_PORTFOLIO_ROOT")
    if env_root:
        return Path(env_root)
    return Path.home() / ".sza" / "portfolio"


def load_json_sig(path: Path) -> Any:
    return json.loads(_fd_read_text(path, encoding="utf-8-sig"))


def load_jsonl_sig(path: Path) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    with path.open("r", encoding="utf-8-sig") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                rows.append(json.loads(line))
            except Exception:
                continue
    return rows


def read_log_tail(
    repo_paths: dict[str, str], repo: str, ticket_id: str, agent: str, max_bytes: int = 4096
) -> str:
    rp = repo_paths.get(repo, "")
    if not rp:
        return ""
    sq_dir = Path(rp) / "temp" / "spec-queue"
    if not sq_dir.is_dir():
        return ""
    cand = sq_dir / f"{ticket_id}.{agent}.log"
    if not cand.is_file():
        matches = sorted(
            (p for p in _fd_list_files(sq_dir, name=f"*{ticket_id}*.log") if p.is_file() and ticket_id in p.name and p.suffix == ".log"),
            key=lambda p: p.stat().st_mtime,
            reverse=True,
        )
        if not matches:
            return ""
        cand = matches[0]
    try:
        size = cand.stat().st_size
        with cand.open("rb") as f:
            if size > max_bytes:
                f.seek(size - max_bytes)
            raw = f.read()
        return raw.decode("utf-8", errors="replace")
    except Exception:
        return ""


def collect_events(
    portfolio_root: Path, since_compare_day: str
) -> tuple[
    dict[str, dict[str, Any]],
    dict[str, list[dict[str, Any]]],
    list[dict[str, Any]],
    list[dict[str, Any]],
    dict[str, int],
]:
    launch_by_pass: dict[str, dict[str, Any]] = {}
    transitions_by_ticket: dict[str, list[dict[str, Any]]] = defaultdict(list)
    ratings_all: list[dict[str, Any]] = []
    escalations_all: list[dict[str, Any]] = []
    robot_drafts_by_pass: dict[str, int] = defaultdict(int)

    files: list[str] = []
    for ev_dir in (portfolio_root / "log", portfolio_root / "log" / "archive"):
        if not ev_dir.is_dir():
            continue
        files.extend(
            str(p)
            for p in _fd_list_files(ev_dir, name="events-*.jsonl")
            if fnmatch.fnmatch(p.name, "events-*.jsonl")
        )

    for ef in sorted(files):
        base = os.path.basename(ef)
        if len(base) >= len("events-YYYY-MM-DD") and base.startswith("events-"):
            day = base[len("events-") : len("events-YYYY-MM-DD")]
            if day < since_compare_day:
                continue
        with open(ef, "r", encoding="utf-8-sig", errors="replace") as f:
            for line in f:
                if not line.strip():
                    continue
                try:
                    o = json.loads(line)
                except Exception:
                    continue
                ev = o.get("ev")
                ts = o.get("ts") or ""
                d = o.get("d") or {}
                if ev == "pass.launch" and o.get("pass"):
                    launch_by_pass[o["pass"]] = d
                elif ev == "ticket.complexity":
                    by = d.get("by")
                    if by == "rater":
                        ratings_all.append(
                            {
                                "ts": ts,
                                "repo": o.get("repo"),
                                "id": o.get("id"),
                                "score": d.get("score"),
                                "confidence": d.get("confidence") or "medium",
                                "rater": d.get("rater") or "",
                                "reason": d.get("reason") or "",
                            }
                        )
                    elif by == "escalation":
                        escalations_all.append(
                            {
                                "ts": ts,
                                "repo": o.get("repo"),
                                "id": o.get("id"),
                                "pass": o.get("pass"),
                                "agent": o.get("agent"),
                                "fromScore": d.get("fromScore"),
                                "score": d.get("score"),
                                "outcome": d.get("outcome"),
                            }
                        )
                elif ev == "ticket.transition":
                    key = f"{o.get('repo')}:{o.get('id')}"
                    transitions_by_ticket[key].append(
                        {
                            "ts": ts,
                            "from": d.get("from"),
                            "to": d.get("to"),
                            "actor": d.get("actor"),
                            "viaPass": d.get("viaPass"),
                        }
                    )
                elif ev == "intake.robotDraft" and o.get("pass"):
                    robot_drafts_by_pass[o["pass"]] += int(d.get("count") or 1)

    for key in transitions_by_ticket:
        transitions_by_ticket[key].sort(key=lambda x: x["ts"])

    return (
        launch_by_pass,
        transitions_by_ticket,
        ratings_all,
        escalations_all,
        robot_drafts_by_pass,
    )


def classify_run(
    r: dict[str, Any], repo_paths: dict[str, str], log_cache: dict[tuple[str, str, str], str]
) -> str:
    out = r.get("outcome") or ""
    sa = r.get("statusAfter") or ""
    agent = r.get("agent") or ""
    repo = r.get("repo") or ""
    tid = r.get("id") or ""
    usage = r.get("usage") or {}
    req = usage.get("requests")

    if out in NEUTRAL_OUTCOMES:
        return "infra_limit"

    def get_tail() -> str:
        ck = (repo, tid, agent)
        if ck not in log_cache:
            log_cache[ck] = read_log_tail(repo_paths, repo, tid, agent)
        return log_cache[ck]

    if out == "child-failed":
        tail = get_tail()
        if tail and LIMIT_TAIL_RE.search(tail):
            return "midpass_limit"
        if tail and API_ERR_TAIL_RE.search(tail):
            return "infra_api_err"
        return "model_fail"

    if out == "ceiling-hit":
        if agent == "gemini":
            if req is not None and req <= 10:
                return "infra_agy_hang"
            tail = get_tail()
            if tail and AGY_HANG_TAIL_RE.search(tail):
                return "infra_agy_hang"
        return "model_ceiling"

    if out in ("no-progress", "timeout") or sa in ("Broken", "Partial"):
        return "model_fail"
    if sa in DELIVERED_STATUSES:
        return "delivered"
    if sa in BLOCKED_STATUSES:
        return "blocked"
    return "other"


def has_post_close_reopen(
    r: dict[str, Any], transitions_by_ticket: dict[str, list[dict[str, Any]]]
) -> bool:
    if r.get("statusAfter") not in ("Implemented", "Verified"):
        return False
    if r.get("outcome") in NEUTRAL_OUTCOMES:
        return False
    key = f"{r.get('repo')}:{r.get('id')}"
    trs = transitions_by_ticket.get(key, [])
    pid = r.get("pass")
    idx = -1
    for i, t in enumerate(trs):
        if t.get("viaPass") == pid:
            idx = i
    if idx < 0:
        return False
    for t in trs[idx + 1 :]:
        if t.get("to") in REOPEN_TARGET_STATUSES:
            return True
    return False


def model_key(r: dict[str, Any]) -> str:
    agent = r.get("agent") or "(none)"
    model = r.get("model") or "(none)"
    ef = r.get("_effort") or ""
    return f"{agent}/{model}" + (f" [{ef}]" if ef and ef != "default" else "")


def median_or_zero(vals: list[float]) -> float:
    return float(statistics.median(vals)) if vals else 0.0


def fmt_pct(num: int, den: int) -> str:
    if den <= 0:
        return "0.0%"
    return f"{100.0 * num / den:.1f}%"


def summarize_group(rows: list[dict[str, Any]]) -> dict[str, Any]:
    total = len(rows)
    infra = [r for r in rows if r["_cat"] in INFRA_CATS]
    ev = [r for r in rows if r["_cat"] not in INFRA_CATS]
    ne = len(ev)
    deliv = [r for r in ev if r["_cat"] == "delivered"]
    bq = [
        r
        for r in ev
        if r["_cat"] == "blocked" and r.get("statusAfter") == "BlockQuestions"
    ]
    bbot = [
        r
        for r in ev
        if r["_cat"] == "blocked" and r.get("statusAfter") == "BlockByOtherTask"
    ]
    mod_fail = [r for r in ev if r["_cat"] in ("model_fail", "model_ceiling")]
    reopens = [r for r in deliv if r.get("_reopened")]
    reqs = [
        float(r["usage"]["requests"])
        for r in ev
        if r.get("usage") and r["usage"].get("requests") is not None
    ]
    mins = [float(r["minutes"]) for r in ev if r.get("minutes") is not None]
    costs = [float(r["costUsd"]) for r in ev if r.get("costUsd") is not None]
    priced_ev = [r for r in ev if r.get("costUsd") is not None]
    priced_deliv = sum(1 for r in priced_ev if r["_cat"] == "delivered")
    cost_sum = sum(float(r["costUsd"]) for r in priced_ev)
    scores = sorted({int(r["_score"]) for r in rows if r.get("_score") is not None})
    return {
        "total": total,
        "infra": len(infra),
        "eval": ne,
        "delivered": len(deliv),
        "deliveredPct": round(100.0 * len(deliv) / ne, 1) if ne else 0.0,
        "bq": len(bq),
        "bqPct": round(100.0 * len(bq) / ne, 1) if ne else 0.0,
        "bbot": len(bbot),
        "bbotPct": round(100.0 * len(bbot) / ne, 1) if ne else 0.0,
        "modFail": len(mod_fail),
        "modFailPct": round(100.0 * len(mod_fail) / ne, 1) if ne else 0.0,
        "reopens": len(reopens),
        "reqP50": int(round(median_or_zero(reqs))) if reqs else 0,
        "minP50": round(median_or_zero(mins), 1),
        "costP50": round(median_or_zero(costs), 2) if costs else 0.0,
        "costPerDeliv": round(cost_sum / priced_deliv, 2) if priced_deliv else 0.0,
        "costSum": round(cost_sum, 2),
        "scores": scores,
    }


def load_previous_snapshot(
    snapshot_dir: Path | None, today_str: str
) -> tuple[str | None, dict[str, Any] | None]:
    if snapshot_dir is None or not snapshot_dir.is_dir():
        return None, None
    cands: list[tuple[str, Path]] = []
    for p in _fd_list_files(snapshot_dir, name="pq-model-weekly-*.json"):
        if not p.is_file():
            continue
        m = SNAPSHOT_FILE_RE.match(p.name)
        if m and m.group(1) < today_str:
            cands.append((m.group(1), p))
    if not cands:
        return None, None
    cands.sort(key=lambda x: x[0], reverse=True)
    prev_date, prev_path = cands[0]
    try:
        return prev_date, load_json_sig(prev_path)
    except Exception:
        return None, None


def configured_routes_summary(reg: dict[str, Any]) -> list[dict[str, Any]]:
    order = reg.get("agentOrder") or []
    agents_by_name = {a.get("name"): a for a in reg.get("agents") or [] if a.get("name")}
    out: list[dict[str, Any]] = []
    seen = set()
    for name in list(order) + sorted(agents_by_name.keys()):
        if name in seen or name not in agents_by_name:
            continue
        seen.add(name)
        a = agents_by_name[name]
        routes = []
        for rt in a.get("routes") or []:
            routes.append(
                {
                    "max": rt.get("max"),
                    "model": rt.get("model") or a.get("model") or "",
                    "effort": rt.get("effort") or a.get("effort") or "",
                }
            )
        out.append(
            {
                "agent": name,
                "inOrder": name in order,
                "maxParallel": a.get("maxParallel"),
                "routes": routes,
            }
        )
    return out


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Audit PQ runner model productivity and weekly trends."
    )
    parser.add_argument("--days", type=int, default=7, help="Primary window in days (default: 7)")
    parser.add_argument(
        "--compare-days",
        type=int,
        default=30,
        help="Comparison window in days for new-model detection and 30d baseline (default: 30)",
    )
    parser.add_argument(
        "--portfolio-root",
        default=None,
        help="Portfolio state directory (default: $SZA_PORTFOLIO_ROOT or ~/.sza/portfolio)",
    )
    parser.add_argument("--out", default=None, help="Output Markdown path (prints to stdout if omitted)")
    parser.add_argument(
        "--snapshot-dir",
        default=None,
        help="Directory to write dated .md/.json snapshots and read prior snapshot for WoW delta",
    )
    args = parser.parse_args()

    if args.days <= 0 or args.compare_days < args.days:
        print(
            f"pq-model-stats: invalid windows --days={args.days} --compare-days={args.compare_days}",
            file=sys.stderr,
        )
        return 2

    portfolio_root = resolve_portfolio_root(args.portfolio_root)
    runs_path = portfolio_root / "runs.jsonl"
    repos_path = portfolio_root / "repos.json"
    if not runs_path.is_file() or not repos_path.is_file():
        print(
            f"pq-model-stats: missing portfolio files under {portfolio_root}",
            file=sys.stderr,
        )
        return 2

    now = datetime.now()
    today_str = now.strftime("%Y-%m-%d")
    since_primary = (now - timedelta(days=args.days)).strftime("%Y-%m-%dT%H:%M:%S")
    since_compare = (now - timedelta(days=args.compare_days)).strftime("%Y-%m-%dT%H:%M:%S")
    since_compare_day = (now - timedelta(days=args.compare_days + 1)).strftime("%Y-%m-%d")

    reg = load_json_sig(repos_path)
    repo_paths = {
        r["key"]: r["path"] for r in reg.get("repos") or [] if r.get("key") and r.get("path")
    }
    all_runs = load_jsonl_sig(runs_path)
    runs_compare = [r for r in all_runs if (r.get("finishedAt") or "") >= since_compare]

    (
        launch_by_pass,
        transitions_by_ticket,
        ratings_all,
        escalations_all,
        robot_drafts_by_pass,
    ) = collect_events(portfolio_root, since_compare_day)

    log_cache: dict[tuple[str, str, str], str] = {}
    for r in runs_compare:
        info = launch_by_pass.get(r.get("pass") or "", {})
        r["_score"] = info.get("score")
        r["_effort"] = info.get("effort")
        r["_cxSource"] = info.get("cxSource")
        r["_cat"] = classify_run(r, repo_paths, log_cache)
        r["_reopened"] = has_post_close_reopen(r, transitions_by_ticket)
        r["_drafts"] = robot_drafts_by_pass.get(r.get("pass") or "", 0)
        r["_mkey"] = model_key(r)

    runs_primary = [r for r in runs_compare if (r.get("finishedAt") or "") >= since_primary]
    runs_prior = [r for r in runs_compare if (r.get("finishedAt") or "") < since_primary]

    prior_model_pairs = {(r.get("agent"), r.get("model")) for r in runs_prior}
    compare_model_counts = Counter((r.get("agent"), r.get("model")) for r in runs_compare)

    cat_counts = Counter(r["_cat"] for r in runs_primary)
    overall = summarize_group(runs_primary)

    # Group primary and compare by model key
    primary_by_mkey: dict[str, list[dict[str, Any]]] = defaultdict(list)
    compare_by_mkey: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for r in runs_primary:
        primary_by_mkey[r["_mkey"]].append(r)
    for r in runs_compare:
        compare_by_mkey[r["_mkey"]].append(r)

    models_data: list[dict[str, Any]] = []
    alerts: list[str] = []
    new_models_found: list[str] = []

    for mkey, rows in sorted(primary_by_mkey.items(), key=lambda kv: (-len(kv[1]), kv[0])):
        s = summarize_group(rows)
        s30 = summarize_group(compare_by_mkey[mkey])
        sample = rows[0]
        pair = (sample.get("agent"), sample.get("model"))
        is_new = pair not in prior_model_pairs
        is_warming = compare_model_counts[pair] < 10
        flags: list[str] = []
        if is_new:
            flags.append("NEW")
            new_models_found.append(f"{mkey} (7d n={s['total']})")
        elif is_warming:
            flags.append("WARMING")
        if s["eval"] >= 5 and s["modFailPct"] >= 10.0:
            flags.append("HIGH_FAIL")
            alerts.append(
                f"High model failure rate on `{mkey}`: {s['modFail']}/{s['eval']} ({s['modFailPct']}%) in last {args.days}d"
            )
        if s["scores"]:
            sc_label = (
                f"{s['scores'][0]}-{s['scores'][-1]}"
                if len(s["scores"]) > 1
                else str(s["scores"][0])
            )
        else:
            sc_label = "?"
        models_data.append(
            {
                "key": mkey,
                "agent": sample.get("agent"),
                "model": sample.get("model"),
                "effort": sample.get("_effort") or "",
                "scoreRange": sc_label,
                "stats7d": s,
                "statsCompare": s30,
                "flags": flags,
            }
        )

    # Per-provider grade ladder & inversion checks (primary window)
    by_agent_score: dict[str, dict[int, list[dict[str, Any]]]] = defaultdict(
        lambda: defaultdict(list)
    )
    for r in runs_primary:
        if r.get("_score") is not None and r.get("agent"):
            by_agent_score[r["agent"]][int(r["_score"])].append(r)

    grades_data: dict[str, dict[str, Any]] = {}
    for agent_name in sorted(by_agent_score.keys()):
        grades_data[agent_name] = {}
        score_map = by_agent_score[agent_name]
        for sc in sorted(score_map.keys()):
            rows = score_map[sc]
            s = summarize_group(rows)
            top_model = Counter(r["_mkey"] for r in rows).most_common(1)[0][0]
            grades_data[agent_name][str(sc)] = {"topModel": top_model, **s}
        sorted_scores = sorted(score_map.keys())
        for i in range(len(sorted_scores) - 1):
            g1, g2 = sorted_scores[i], sorted_scores[i + 1]
            if g2 != g1 + 1:
                continue
            d1 = grades_data[agent_name][str(g1)]
            d2 = grades_data[agent_name][str(g2)]
            if d1["eval"] >= 5 and d2["eval"] >= 5:
                if d1["modFailPct"] > d2["modFailPct"] + 2.0 and (
                    d1["costP50"] > d2["costP50"] or d1["reqP50"] > d2["reqP50"]
                ):
                    alerts.append(
                        f"Grade inversion in `{agent_name}`: score {g1} (`{d1['topModel']}`, fail {d1['modFailPct']}%, req p50={d1['reqP50']}, ${d1['costP50']:.2f}) performs worse and spends more than score {g2} (`{d2['topModel']}`, fail {d2['modFailPct']}%, req p50={d2['reqP50']}, ${d2['costP50']:.2f})"
                    )

    # Rater score x confidence breakdown in primary window
    rated_map_7d: dict[str, dict[str, Any]] = {}
    for ev in ratings_all:
        if ev["ts"] >= since_primary[:10]:
            rated_map_7d[f"{ev['repo']}:{ev['id']}"] = ev

    rater_rows: dict[int, dict[str, list[dict[str, Any]]]] = defaultdict(
        lambda: {"low": [], "med_high": []}
    )
    for r in runs_primary:
        if r["_cat"] in INFRA_CATS or r.get("_score") is None:
            continue
        rt = rated_map_7d.get(f"{r.get('repo')}:{r.get('id')}")
        if not rt:
            continue
        bucket = "low" if rt.get("confidence") == "low" else "med_high"
        rater_rows[int(r["_score"])][bucket].append(r)

    rater_summary: dict[str, Any] = {}
    for sc in sorted(rater_rows.keys()):
        lo = summarize_group(rater_rows[sc]["low"])
        mh = summarize_group(rater_rows[sc]["med_high"])
        rater_summary[str(sc)] = {"low": lo, "med_high": mh}
        if lo["eval"] >= 5 and mh["eval"] >= 5 and (mh["deliveredPct"] - lo["deliveredPct"]) >= 12.0:
            alerts.append(
                f"Rater confidence=low drift at score {sc}: low delivered {lo['deliveredPct']}% (n={lo['eval']}) vs med/high {mh['deliveredPct']}% (n={mh['eval']})"
            )

    escalations_7d = [e for e in escalations_all if e["ts"] >= since_primary[:10]]
    if cat_counts.get("midpass_limit", 0) > 0:
        alerts.append(
            f"Infra artifact: {cat_counts['midpass_limit']} mid-pass usage limits recorded as child-failed"
        )
    if cat_counts.get("infra_agy_hang", 0) > 0:
        alerts.append(
            f"Infra artifact: {cat_counts['infra_agy_hang']} agy.exe idle background-task ceiling hangs"
        )

    snapshot_dir = Path(args.snapshot_dir) if args.snapshot_dir else None
    prev_date, prev_snap = load_previous_snapshot(snapshot_dir, today_str)

    snapshot_obj: dict[str, Any] = {
        "schemaVersion": SCHEMA_VERSION,
        "generatedAt": now.strftime("%Y-%m-%dT%H:%M:%S"),
        "date": today_str,
        "days": args.days,
        "compareDays": args.compare_days,
        "sincePrimary": since_primary,
        "sinceCompare": since_compare,
        "overall": {**overall, "categories": dict(cat_counts), "escalations": len(escalations_7d)},
        "models": models_data,
        "newModels": new_models_found,
        "grades": grades_data,
        "rater": rater_summary,
        "configuredRoutes": configured_routes_summary(reg),
        "alerts": alerts,
    }

    # Build Markdown report
    lines: list[str] = []
    lines.append(f"# PQ Runner Model Productivity Report ({today_str})")
    lines.append("")
    lines.append(
        f"- **Primary window:** last {args.days}d (since `{since_primary}`) | **Baseline window:** {args.compare_days}d (since `{since_compare}`)"
    )
    lines.append(
        f"- **Passes:** {overall['total']} total | **Infra/neutral:** {overall['infra']} "
        f"(limit-hit/other={cat_counts.get('infra_limit', 0)}, midpass-limit={cat_counts.get('midpass_limit', 0)}, "
        f"agy-hang={cat_counts.get('infra_agy_hang', 0)}, api-404={cat_counts.get('infra_api_err', 0)}) | "
        f"**Evaluated (`Eval`):** {overall['eval']}"
    )
    lines.append(
        f"- **Clean outcomes (`Eval`):** Delivered {overall['delivered']} ({overall['deliveredPct']}%) | "
        f"BQ {overall['bq']} ({overall['bqPct']}%) | BBOT {overall['bbot']} ({overall['bbotPct']}%) | "
        f"ModFail {overall['modFail']} ({overall['modFailPct']}%) | Reopens {overall['reopens']} | Escalations {len(escalations_7d)}"
    )
    lines.append(
        f"- **List-price estimate (`Eval` priced passes):** ${overall['costSum']:.2f} total, median ${overall['costP50']:.2f}/pass, ${overall['costPerDeliv']:.2f}/delivered"
    )
    lines.append("")

    # WoW section
    lines.append("## Week-over-Week Delta")
    lines.append("")
    if prev_snap and prev_date:
        po = prev_snap.get("overall") or {}
        d_tot = overall["total"] - int(po.get("total", 0))
        d_del = round(overall["deliveredPct"] - float(po.get("deliveredPct", 0.0)), 1)
        d_mf = round(overall["modFailPct"] - float(po.get("modFailPct", 0.0)), 1)
        d_inf = overall["infra"] - int(po.get("infra", 0))
        lines.append(f"Compared against prior snapshot `{prev_date}`:")
        lines.append(
            f"- Passes: {po.get('total', 0)} -> {overall['total']} ({d_tot:+d}) | "
            f"Delivered%: {po.get('deliveredPct', 0.0)}% -> {overall['deliveredPct']}% ({d_del:+.1f} pp) | "
            f"ModFail%: {po.get('modFailPct', 0.0)}% -> {overall['modFailPct']}% ({d_mf:+.1f} pp) | "
            f"Infra: {po.get('infra', 0)} -> {overall['infra']} ({d_inf:+d})"
        )
        prev_models = {m["key"]: m for m in prev_snap.get("models") or []}
        shifts: list[str] = []
        for m in models_data:
            k = m["key"]
            s7 = m["stats7d"]
            if k not in prev_models:
                shifts.append(f"  - Added `{k}`: Eval={s7['eval']}, Deliv={s7['deliveredPct']}%, ModFail={s7['modFailPct']}%")
            else:
                ps = prev_models[k].get("stats7d") or {}
                if s7["eval"] >= 5 and int(ps.get("eval", 0)) >= 5:
                    dd = round(s7["deliveredPct"] - float(ps.get("deliveredPct", 0.0)), 1)
                    dm = round(s7["modFailPct"] - float(ps.get("modFailPct", 0.0)), 1)
                    if abs(dd) >= 5.0 or abs(dm) >= 3.0:
                        shifts.append(
                            f"  - `{k}`: Deliv {ps.get('deliveredPct')}% -> {s7['deliveredPct']}% ({dd:+.1f} pp), "
                            f"ModFail {ps.get('modFailPct')}% -> {s7['modFailPct']}% ({dm:+.1f} pp)"
                        )
        if shifts:
            lines.extend(shifts)
        else:
            lines.append("- No per-model shift >= 5 pp Delivered or >= 3 pp ModFail (with n >= 5 in both weeks).")
    else:
        lines.append(
            "Baseline snapshot recorded (no strictly earlier `pq-model-weekly-*.json` snapshot found in snapshot directory)."
        )
    lines.append("")

    # Newly appeared models
    lines.append("## Newly Appeared / Warming Models")
    lines.append("")
    if new_models_found:
        for nm in new_models_found:
            lines.append(f"- **NEW in last {args.days}d:** `{nm}`")
    else:
        lines.append(f"- No brand-new `(agent, model)` pairs appeared in the last {args.days}d compared to the prior {args.compare_days - args.days}d.")
    warming = [m["key"] for m in models_data if "WARMING" in m["flags"] and "NEW" not in m["flags"]]
    if warming:
        lines.append("- **Warming (`< 10` passes in 30d):** " + ", ".join(f"`{k}`" for k in warming))
    lines.append("")

    # Model table
    lines.append(f"## Active Models (Last {args.days} Days)")
    lines.append("")
    lines.append(
        f"| Model | Sc | Tot | Inf | Eval | Deliv | BQ% | BBOT% | ModFail | {args.compare_days}d ModFail | Req p50 | Min p50 | $p50 | $/Deliv | Flags |"
    )
    lines.append(
        "| --- | --- | ---: | ---: | ---: | --- | ---: | ---: | --- | --- | ---: | ---: | ---: | ---: | --- |"
    )
    for m in models_data:
        s = m["stats7d"]
        s30 = m["statsCompare"]
        flags_str = ",".join(m["flags"]) if m["flags"] else "-"
        lines.append(
            f"| `{m['key']}` | {m['scoreRange']} | {s['total']} | {s['infra']} | {s['eval']} | "
            f"{s['delivered']} ({s['deliveredPct']}%) | {s['bqPct']}% | {s['bbotPct']}% | "
            f"{s['modFail']} ({s['modFailPct']}%) | {s30['modFailPct']}% (n={s30['eval']}) | "
            f"{s['reqP50']} | {s['minP50']} | ${s['costP50']:.2f} | ${s['costPerDeliv']:.2f} | {flags_str} |"
        )
    lines.append("")

    # Grade ladders
    lines.append(f"## Grade Ladders by Provider (Last {args.days} Days)")
    lines.append("")
    for agent_name in sorted(grades_data.keys()):
        lines.append(f"### {agent_name}")
        lines.append("")
        lines.append("| Grade | Top Model | Eval | Inf | Deliv | BQ% | BBOT% | ModFail | Req p50 | Min p50 | $p50 |")
        lines.append("| ---: | --- | ---: | ---: | --- | ---: | ---: | --- | ---: | ---: | ---: |")
        for sc in sorted(grades_data[agent_name].keys(), key=int):
            d = grades_data[agent_name][sc]
            lines.append(
                f"| {sc} | `{d['topModel']}` | {d['eval']} | {d['infra']} | "
                f"{d['delivered']} ({d['deliveredPct']}%) | {d['bqPct']}% | {d['bbotPct']}% | "
                f"{d['modFail']} ({d['modFailPct']}%) | {d['reqP50']} | {d['minP50']} | ${d['costP50']:.2f} |"
            )
        lines.append("")

    # Rater check
    lines.append(f"## Rater Confidence Check (Rated in Last {args.days} Days)")
    lines.append("")
    if rater_summary:
        lines.append("| Grade | low Eval | low Deliv% | low ModFail% | med/high Eval | med/high Deliv% | med/high ModFail% |")
        lines.append("| ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
        for sc in sorted(rater_summary.keys(), key=int):
            lo = rater_summary[sc]["low"]
            mh = rater_summary[sc]["med_high"]
            lines.append(
                f"| {sc} | {lo['eval']} | {lo['deliveredPct']}% | {lo['modFailPct']}% | "
                f"{mh['eval']} | {mh['deliveredPct']}% | {mh['modFailPct']}% |"
            )
    else:
        lines.append("- No matched rater passes in primary window.")
    lines.append("")

    # Alerts
    lines.append("## Alerts")
    lines.append("")
    if alerts:
        for al in alerts:
            lines.append(f"- {al}")
    else:
        lines.append("- None.")
    lines.append("")

    md_text = "\n".join(lines)

    if args.out:
        out_path = Path(args.out)
        _fd_mkdir(out_path.parent)
        _fd_write_text(out_path, md_text, encoding="utf-8")
    else:
        print(md_text)

    if snapshot_dir is not None:
        _fd_mkdir(snapshot_dir)
        snap_md = snapshot_dir / f"pq-model-weekly-{today_str}.md"
        snap_json = snapshot_dir / f"pq-model-weekly-{today_str}.json"
        _fd_write_text(snap_md, md_text, encoding="utf-8")
        _fd_write_text(
            snap_json,
            json.dumps(snapshot_obj, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
