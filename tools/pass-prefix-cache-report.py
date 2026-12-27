"""Read-only report: did the stable system prompt raise the first-request prompt-cache share? (CANONR-1265)

Usage: python -I tools/pass-prefix-cache-report.py [--projects DIR] [--runs FILE] [--split YYYY-MM-DD] [--days N]

--projects  Claude transcripts root (default: ~/.claude/projects)
--runs      runs.jsonl of the portfolio (default: SZA_PORTFOLIO_ROOT or ~/.sza/portfolio, then runs.jsonl)
--split     the change date; passes that started before it are "before", the rest "after" (UTC)
--days      read only transcripts modified in the last N days (0 = all)

Selects transcripts of unattended spec-to-audit passes, takes the first request of each pass and prints
the median of cache_read / prompt tokens per model family and side of the split. Numbers only: no transcript
text, no ticket ids, no paths of other projects. Writes nothing.
"""
import argparse
import datetime
import glob
import json
import os
import statistics
import sys
import time

FAMILIES = ("haiku", "sonnet")
RULE_POINTS = 20.0  # keep the stable prefix if the Sonnet median rose by at least this many points
MIN_PER_SIDE = 100  # passes per side the verdict needs


def rows(path):
    with open(path, encoding="utf-8-sig", errors="replace") as handle:
        for line in handle:
            try:
                yield json.loads(line)
            except ValueError:
                continue


def parse_stamp(text):
    if not text:
        return None
    try:
        stamp = datetime.datetime.fromisoformat(str(text).replace("Z", "+00:00"))
    except ValueError:
        return None
    if stamp.tzinfo is None:
        stamp = stamp.replace(tzinfo=datetime.timezone.utc)
    return stamp


def family_of(model):
    for family in FAMILIES:
        if family in model:
            return family
    return None


def first_request(path):
    """Return (started, family, first_prompt_share) for an unattended spec-to-audit pass, else None."""
    started, family, requests = None, None, {}
    unattended, seen_prompt = False, False
    for row in rows(path):
        message = row.get("message") or {}
        if not seen_prompt and row.get("type") == "user":
            seen_prompt = True
            text = json.dumps(message.get("content"))[:4000]
            if "spec-to-audit" not in text or "nattended" not in text:
                return None
            unattended = True
        if started is None:
            started = parse_stamp(row.get("timestamp"))
        usage = message.get("usage")
        if row.get("type") == "assistant" and usage and not row.get("isSidechain"):
            model = str(message.get("model", ""))
            if model.startswith("claude") and family is None:
                family = family_of(model)
            if model.startswith("claude"):
                requests.setdefault(message.get("id"), usage)
    if not unattended or started is None or family is None or not requests:
        return None
    first = next(iter(requests.values()))
    read = first.get("cache_read_input_tokens") or 0
    write = first.get("cache_creation_input_tokens") or 0
    plain = first.get("input_tokens") or 0
    prompt = read + write + plain
    if prompt <= 0:
        return None
    return started, family, read / prompt


def transcript_passes(projects, days):
    cutoff = time.time() - days * 86400 if days else None
    for path in glob.glob(os.path.join(projects, "*", "*.jsonl")):
        if cutoff is not None and os.path.getmtime(path) < cutoff:
            continue
        found = first_request(path)
        if found:
            yield found


def runs_counts(runs, split):
    """Count claude rows of runs.jsonl per side of the split (no ids, no outcomes printed)."""
    counts = {"before": 0, "after": 0}
    if not runs or not os.path.isfile(runs):
        return counts
    for row in rows(runs):
        if row.get("agent") != "claude":
            continue
        stamp = parse_stamp(row.get("finishedAt"))
        if stamp is None:
            continue
        counts["before" if stamp < split else "after"] += 1
    return counts


def build_report(projects, runs, split, days=0):
    sides = {(family, side): [] for family in FAMILIES for side in ("before", "after")}
    for started, family, share in transcript_passes(projects, days):
        side = "before" if started < split else "after"
        sides[(family, side)].append(share)
    return {"sides": sides, "runs": runs_counts(runs, split)}


def median_points(values):
    return None if not values else statistics.median(values) * 100


def render(report, split):
    lines = ["split %s UTC (before | after); share = median of cache_read / prompt tokens, first request" % split.date()]
    lines.append("%-8s %-7s %7s %10s" % ("family", "side", "passes", "median %"))
    for family in FAMILIES:
        for side in ("before", "after"):
            values = report["sides"][(family, side)]
            median = median_points(values)
            lines.append("%-8s %-7s %7d %10s" % (family, side, len(values),
                                                  "n/a" if median is None else "%.1f" % median))
    lines.append("runs.jsonl claude rows: before %d, after %d" % (report["runs"]["before"], report["runs"]["after"]))
    before = median_points(report["sides"][("sonnet", "before")])
    after = median_points(report["sides"][("sonnet", "after")])
    enough = min(len(report["sides"][("sonnet", "before")]), len(report["sides"][("sonnet", "after")])) >= MIN_PER_SIDE
    if before is None or after is None:
        verdict = "insufficient-data (no sonnet passes on one side)"
    else:
        rise = after - before
        lines.append("sonnet rise: %+.1f points" % rise)
        if not enough:
            verdict = "insufficient-data (needs %d passes per side)" % MIN_PER_SIDE
        else:
            verdict = "keep" if rise >= RULE_POINTS else "no-effect"
    lines.append("verdict: %s" % verdict)
    return "\n".join(lines)


def default_runs():
    root = os.environ.get("SZA_PORTFOLIO_ROOT") or os.path.join(os.path.expanduser("~"), ".sza", "portfolio")
    return os.path.join(root, "runs.jsonl")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--projects", default=os.path.join(os.path.expanduser("~"), ".claude", "projects"))
    parser.add_argument("--runs", default=None)
    parser.add_argument("--split", default="2026-12-27")
    parser.add_argument("--days", type=int, default=0)
    args = parser.parse_args(argv)
    split = datetime.datetime.fromisoformat(args.split).replace(tzinfo=datetime.timezone.utc)
    report = build_report(args.projects, args.runs or default_runs(), split, args.days)
    print(render(report, split))
    return 0


if __name__ == "__main__":
    sys.exit(main())
