#!/usr/bin/env python3
"""Project statistics collector with a daily history.

Reads every repository of <portfolio-root>/repos.json, counts its files on disk
(`git ls-files --cached --others --exclude-standard`, so ignored build output is
left out) and its tickets, and stores one snapshot per project per local day in
<portfolio-root>/reports/project-stats-history.json. A second run on the same
day replaces that day only. The series starts at the first run.

Each snapshot also carries the milestone dates (first git commit; earliest and
latest publication; null when unknown) and a Basic COCOMO organic-mode model
estimate of person-hours and cost. The rate and currency come from <portfolio-root>/project-stats.json
({"hourlyRate": 40, "currency": "USD"}, also the defaults).

Publication dates come from the `live` rows of docs/releases/history.jsonl.
A repository without that file uses the dates of its local version tags
(v1.2, release/v1.2, desktop-v1.2 and the like); `publicationSource` says which
("ledger" or "tags"). A truncated history gives no tag dates.

After storing, the history is rendered as a self-contained offline page,
<portfolio-root>/reports/project-stats.html (inline script and styles, no
network), from the template project-stats-page.html.tmpl beside this file.
--render-only renders the existing history without collecting.

--backfill YYYY-MM-DD also rebuilds the ticket numbers of the days from that
date to yesterday from the created and closed dates in the local ticket ledgers.
Files and lines of those days stay unknown. A rebuilt snapshot says
"source": "tickets"; a later backfill replaces it, a collected one is never
replaced.

Python 3.10+ stdlib only. Exit codes:
  0  snapshots stored and page rendered
  1  the existing history is unreadable, or the history or page cannot be written
  2  invalid arguments, missing registry or unusable project-stats.json;
     with --render-only, a missing history
"""

from __future__ import annotations

import argparse
import html
import json
import math
import os
import re
import subprocess
import sys
import tempfile
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Any

SCHEMA_VERSION = 1
# The "source" of a snapshot rebuilt by --backfill; a collected one has none.
REBUILT = "tickets"

# The one mapping of files to classes. The first rule that matches wins:
# docs extension (unless the name is a harness name), harness folder or name,
# harness extension, code extension, other.
CLASS_TABLE: dict[str, frozenset[str]] = {
    "docs_ext": frozenset("md markdown rst txt adoc".split()),
    "harness_dirs": frozenset("scripts tools .github .gitlab .circleci .husky .vscode build-logic gradle".split()),
    "harness_names": frozenset(
        "makefile dockerfile cmakelists.txt requirements.txt gemfile rakefile jenkinsfile procfile "
        "gradlew go.mod go.sum .gitignore .gitattributes .editorconfig .dockerignore .npmrc".split()
    ),
    "harness_ext": frozenset(
        "ps1 psm1 psd1 sh bash bat cmd mk cmake json jsonc jsonl yaml yml toml ini cfg conf config "
        "properties gradle csproj vbproj fsproj vcxproj sln slnx props targets pro iss wxs lock".split()
    ),
    "code_ext": frozenset(
        "py pyw js mjs cjs jsx ts tsx java kt kts cs vb fs c h cc cpp cxx hpp hh m mm swift go rs rb php "
        "pl lua dart scala groovy r sql vue svelte astro html htm xhtml css scss sass less xml xaml axaml "
        "svg resx strings plist aidl proto glsl hlsl asm s pas".split()
    ),
}

# Code extensions that are markup, stylesheets or resources: they count as code
# and markup lines, but are not source lines and do not enter the estimate.
MARKUP_EXT = frozenset("html htm xhtml css scss sass less xml xaml axaml svg resx strings plist".split())

CLOSED_STATUSES = frozenset({"Implemented", "Verified", "Archived"})
LEDGER_FILES = ("spec-catalog.jsonl", "spec-catalog-archive.jsonl")
TICKET_FILE_RE = re.compile(r"^(?:[A-Z][A-Z0-9]{0,11}-\d{2,}|S\d{3,})[_-].*\.md$")
STATUS_LINE_RE = re.compile(r"^\*\*Status:\*\*\s*([A-Za-z]+)", re.MULTILINE)
UTF16_BOMS = (b"\xff\xfe", b"\xfe\xff")
RELEASE_LEDGER = "docs/releases/history.jsonl"
# A version tag, bare or behind a "name/" or "name-" prefix. Pre-release and
# other suffixed tags do not match.
RELEASE_TAG_RE = re.compile(r"(?:^|[/-])v\d+(?:\.\d+)*$")
CONFIG_FILE = "project-stats.json"
DEFAULT_CONFIG: dict[str, Any] = {"hourlyRate": 40, "currency": "USD"}
HOURS_PER_PERSON_MONTH = 152


def resolve_portfolio_root(arg_root: str | None) -> Path:
    if arg_root:
        return Path(arg_root)
    env_root = os.environ.get("SZA_PORTFOLIO_ROOT")
    if env_root:
        return Path(env_root)
    return Path.home() / ".sza" / "portfolio"


def classify(rel_path: str) -> str:
    parts = rel_path.lower().split("/")
    name = parts[-1]
    ext = name.rsplit(".", 1)[-1] if "." in name else ""
    if name in CLASS_TABLE["harness_names"]:
        return "harness"
    if ext in CLASS_TABLE["docs_ext"]:
        return "docs"
    in_harness_dir = any(part in CLASS_TABLE["harness_dirs"] for part in parts[:-1])
    if in_harness_dir or ext in CLASS_TABLE["harness_ext"]:
        return "harness"
    if ext in CLASS_TABLE["code_ext"]:
        return "code"
    return "other"


def count_lines(path: Path) -> int | None:
    """Line count of a text file, or None for a binary or unreadable one."""
    try:
        data = path.read_bytes()
    except OSError:
        return None
    if data.startswith(UTF16_BOMS):
        text = data.decode("utf-16", errors="replace")
        return text.count("\n") + (1 if text and not text.endswith("\n") else 0)
    if b"\0" in data[:8192]:
        return None
    return data.count(b"\n") + (1 if data and not data.endswith(b"\n") else 0)


def list_files(repo: Path) -> list[str]:
    result = subprocess.run(
        ["git", "-C", str(repo), "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        capture_output=True,
        check=True,
    )
    names = result.stdout.decode("utf-8", errors="surrogateescape").split("\0")
    # A set: an unmerged path is listed once per stage.
    return sorted({name for name in names if name})


def count_files(repo: Path) -> dict[str, int]:
    code_files = harness_files = code_lines = source_lines = doc_lines = 0
    for rel in list_files(repo):
        path = repo / rel
        # Deleted but still indexed files and submodule folders are not files on disk.
        if not path.is_file():
            continue
        kind = classify(rel)
        if kind == "code":
            code_files += 1
            lines = count_lines(path) or 0
            code_lines += lines
            if rel.lower().rsplit(".", 1)[-1] not in MARKUP_EXT:
                source_lines += lines
        elif kind == "harness":
            harness_files += 1
        elif kind == "docs":
            doc_lines += count_lines(path) or 0
    return {
        "codeFiles": code_files,
        "harnessFiles": harness_files,
        "codeLines": code_lines,
        "sourceLines": source_lines,
        "docLines": (doc_lines + 50) // 100 * 100,
    }


def ledger_rows(path: Path) -> dict[str, dict[str, Any]]:
    rows = {}
    for line in path.read_text(encoding="utf-8-sig", errors="replace").splitlines():
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if isinstance(row, dict) and row.get("id"):
            rows[str(row["id"])] = row
    return rows


def read_ledger(paths: list[Path]) -> tuple[int, int]:
    rows: dict[str, dict[str, Any]] = {}
    for path in paths:
        rows.update(ledger_rows(path))
    return len(rows), sum(1 for row in rows.values() if row.get("status") in CLOSED_STATUSES)


def count_tickets(repo: Path) -> dict[str, int | None]:
    """Ticket total and closed; None means unknown, never zero."""
    plan = repo / "PLAN"
    if not plan.is_dir():
        return {"ticketsTotal": None, "ticketsClosed": None}
    ledgers = [plan / name for name in LEDGER_FILES if (plan / name).is_file()]
    if ledgers:
        total, closed = read_ledger(ledgers)
        return {"ticketsTotal": total, "ticketsClosed": closed}
    tickets: dict[str, str | None] = {}
    for path in plan.rglob("*.md"):
        if not TICKET_FILE_RE.match(path.name):
            continue
        match = STATUS_LINE_RE.search(path.read_text(encoding="utf-8-sig", errors="replace"))
        tickets[path.name] = match.group(1) if match else None
    known = [status for status in tickets.values() if status]
    closed_count = sum(1 for status in known if status in CLOSED_STATUSES) if known or not tickets else None
    return {"ticketsTotal": len(tickets), "ticketsClosed": closed_count}


def full_history_git(repo: Path, *args: str) -> str | None:
    """Output of a git command; None on failure or with a truncated history."""

    def git(*command: str) -> str:
        return subprocess.run(
            ["git", "-C", str(repo), *command], capture_output=True, check=True,
            encoding="utf-8", errors="replace",
        ).stdout

    try:
        if git("rev-parse", "--is-shallow-repository").strip() != "false":
            return None
        return git(*args)
    except (OSError, subprocess.CalledProcessError):
        return None


def created_date(repo: Path) -> str | None:
    """Date of the first commit; None without commits or with a truncated history."""
    # One line per root commit: merged histories have several.
    output = full_history_git(repo, "log", "--max-parents=0", "--format=%cs", "HEAD")
    return min((output or "").split(), default=None)


def tag_dates(repo: Path) -> tuple[str | None, str | None]:
    """Dates of the earliest and latest version tags, or (None, None)."""
    output = full_history_git(
        repo, "for-each-ref", "--format=%(creatordate:short) %(refname:short)", "refs/tags"
    )
    dates = []
    for line in (output or "").splitlines():
        day, _, name = line.partition(" ")
        if day and RELEASE_TAG_RE.search(name):
            dates.append(day)
    return min(dates, default=None), max(dates, default=None)


def ledger_dates(path: Path) -> tuple[str | None, str | None]:
    """Dates of the earliest and latest `live` ledger rows, or (None, None)."""
    live: list[tuple[datetime, str]] = []
    for line in path.read_text(encoding="utf-8-sig", errors="replace").splitlines():
        try:
            row = json.loads(line)
            if row["state"] != "live":
                continue
            text = str(row["at"])
            moment = datetime.fromisoformat(text.replace("Z", "+00:00")).astimezone()
        except (ValueError, KeyError, TypeError, OverflowError, OSError):
            continue
        live.append((moment, text[:10]))
    if not live:
        return None, None
    return min(live)[1], max(live)[1]


def publication_dates(repo: Path) -> tuple[str | None, str | None, str | None]:
    """(first, last, source). A ledger, even one with no live row, outranks the tags."""
    path = repo / RELEASE_LEDGER
    if path.is_file():
        source, (first, last) = "ledger", ledger_dates(path)
    else:
        source, (first, last) = "tags", tag_dates(repo)
    return first, last, source if first else None


def milestones(repo: Path) -> dict[str, str | None]:
    first, last, source = publication_dates(repo)
    return {
        "created": created_date(repo),
        "firstPublished": first,
        "lastPublished": last,
        "publicationSource": source,
    }


def load_config(portfolio_root: Path) -> dict[str, Any]:
    path = portfolio_root / CONFIG_FILE
    if not path.exists():
        return dict(DEFAULT_CONFIG)
    data = json.loads(path.read_text(encoding="utf-8-sig"))
    if not isinstance(data, dict):
        raise ValueError("not a JSON object")
    config = {**DEFAULT_CONFIG, **data}
    rate, currency = config["hourlyRate"], config["currency"]
    if isinstance(rate, bool) or not isinstance(rate, (int, float)) or not math.isfinite(rate) or rate < 0:
        raise ValueError("'hourlyRate' must be a non-negative number")
    if not isinstance(currency, str) or not currency:
        raise ValueError("'currency' must be a non-empty string")
    return config


def estimate(source_lines: int, config: dict[str, Any]) -> dict[str, Any]:
    hours = 2.4 * ((source_lines / 1000) ** 1.05) * HOURS_PER_PERSON_MONTH
    return {
        "kind": "model-estimate",
        "model": "Basic COCOMO, organic mode",
        "personHours": round(hours, 1),
        "cost": round(hours * config["hourlyRate"], 2),
        "hourlyRate": config["hourlyRate"],
        "currency": config["currency"],
    }


def load_registry(portfolio_root: Path) -> list[tuple[str, Path]]:
    data = json.loads((portfolio_root / "repos.json").read_text(encoding="utf-8-sig"))
    return sorted(
        (str(r["key"]), Path(str(r["path"])))
        for r in data["repos"]
        if isinstance(r, dict) and r.get("key") and r.get("path")
    )


def collect(repo: Path, config: dict[str, Any]) -> tuple[dict[str, Any] | None, str]:
    """(snapshot, "") or (None, reason to skip)."""
    if not repo.is_dir():
        return None, "folder is missing"
    if not (repo / ".git").exists():
        return None, "not a git repository"
    try:
        counts = count_files(repo)
        return {
            **counts,
            **count_tickets(repo),
            "milestones": milestones(repo),
            "estimates": estimate(counts["sourceLines"], config),
        }, ""
    except (OSError, subprocess.CalledProcessError) as error:
        return None, f"cannot be read: {error}"


def ticket_days(repo: Path) -> list[tuple[str, str | None]] | None:
    """(day created, day closed or None) of every ticket; None without a ledger.

    The ledger keeps no status history. A closed ticket is dated by `closed_at`, else by the last change
    before its first shipment, else by its last update.
    """
    rows: dict[str, dict[str, Any]] = {}
    ledgers = [repo / "PLAN" / name for name in LEDGER_FILES if (repo / "PLAN" / name).is_file()]
    if not ledgers:
        return None
    for path in ledgers:
        rows.update(ledger_rows(path))
    result = []
    for row in rows.values():
        created = str(row.get("created") or "")[:10]
        closed = None
        if row.get("status") in CLOSED_STATUSES:
            shipped = [str(s["changed"]) for s in row.get("shipments") or [] if isinstance(s, dict) and s.get("changed")]
            closed = str(row.get("closed_at") or "")[:10]
            if not closed and shipped:
                closed = "20" + min(shipped)[:8]  # written as yy-MM-dd HH:mm
            closed = max(closed or str(row.get("updated") or "")[:10], created)
        result.append((created, closed))
    return result


def rebuild_tickets(repo: Path, days: list[str]) -> dict[str, dict[str, Any]]:
    """Day -> snapshot with the ticket numbers only; no entry before the first ticket."""
    tickets = ticket_days(repo) or []
    result = {}
    for day in days:
        created = [closed for made, closed in tickets if made and made <= day]
        if created:
            result[day] = {
                "source": REBUILT,
                "ticketsTotal": len(created),
                "ticketsClosed": sum(1 for closed in created if closed and closed <= day),
            }
    return result


def load_history(path: Path) -> dict[str, Any]:
    if not path.exists():
        return {"schema": SCHEMA_VERSION, "projects": {}}
    data = json.loads(path.read_text(encoding="utf-8-sig"))
    if not isinstance(data, dict) or not isinstance(data.get("projects"), dict):
        raise ValueError("no 'projects' object")
    return data


def write_atomic(path: Path, data: dict[str, Any]) -> None:
    write_atomic_text(path, json.dumps(data, indent=1, sort_keys=True) + "\n")


def write_atomic_text(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temp_name = tempfile.mkstemp(prefix=path.name + ".", suffix=".tmp", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(text)
        os.replace(temp_name, path)
    finally:
        Path(temp_name).unlink(missing_ok=True)


DASH = "-"
PAGE_TEMPLATE = Path(__file__).with_name("project-stats-page.html.tmpl")
# Figures of one snapshot: (id, label), in the order of the tiles on the page.
METRICS = (
    ("codeLines", "Code and markup lines"),
    ("sourceLines", "Source lines"),
    ("docLines", "Documentation lines"),
    ("codeFiles", "Code files"),
    ("harnessFiles", "Harness files"),
    ("ticketsTotal", "Tickets"),
    ("ticketsOpen", "Open tickets"),
    ("personHours", "Person-hours (estimate)"),
    ("cost", "Cost (estimate)"),
)
# Table columns after the project name: (id, label).
DATE_COLUMNS = (("created", "Created"), ("firstPublished", "First publication"), ("lastPublished", "Last publication"))
NUMBER_COLUMNS = (
    ("codeFiles", "Code files"), ("harnessFiles", "Harness files"), ("docLines", "Documentation lines"),
    ("codeLines", "Code and markup lines"), ("ticketsTotal", "Tickets"), ("ticketsOpen", "Open tickets"),
    ("closedShare", "Closed"), ("personHours", "Person-hours (estimate)"), ("cost", "Cost (estimate)"),
)


def number(value: Any) -> float | None:
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        return None
    return value


def show(value: Any) -> str:
    """A number with thousands separators or an escaped text; a dash when unknown."""
    if value is None or value == "":
        return DASH
    if number(value) is not None:
        return f"{round(value):,}"
    return html.escape(str(value))


def percent(share: float | None) -> str:
    # Rounded down: 100% means that nothing is open.
    return DASH if share is None else f"{math.floor(share * 100)}%"


def part(snapshot: dict[str, Any], name: str) -> dict[str, Any]:
    value = snapshot.get(name)
    return value if isinstance(value, dict) else {}


def total(values: list[Any]) -> float | None:
    known = [v for v in values if number(v) is not None]
    return sum(known) if known else None


def figures(snapshot: dict[str, Any]) -> dict[str, float | None]:
    """The numbers of one snapshot under their METRICS ids, plus ticketsClosed and closedShare."""
    names = ("codeLines", "sourceLines", "docLines", "codeFiles", "harnessFiles", "ticketsTotal", "ticketsClosed")
    values = {name: number(snapshot.get(name)) for name in names}
    cost = part(snapshot, "estimates")
    values.update({name: number(cost.get(name)) for name in ("personHours", "cost")})
    every, closed = values["ticketsTotal"], values["ticketsClosed"]
    known = every is not None and closed is not None
    values["ticketsOpen"] = every - closed if known else None
    values["closedShare"] = closed / every if known and every else None
    return values


def currency_of(snapshot: dict[str, Any]) -> str:
    return str(part(snapshot, "estimates").get("currency") or "")


def page_data(series: dict[str, dict[str, Any]], days: list[str], paths: dict[str, str]) -> dict[str, Any]:
    """What the page script draws. A day without a value carries the last known one; null before the first."""
    projects = []
    for key, snapshots in series.items():
        latest = snapshots[max(snapshots)]
        dates, currency = part(latest, "milestones"), currency_of(latest)
        by_day: dict[str, list[float | None]] = {name: [] for name, _ in METRICS}
        last: dict[str, float | None] = dict.fromkeys(by_day)
        for day in days:
            snapshot = snapshots.get(day, {})
            values = figures(snapshot)
            if currency_of(snapshot) != currency:
                values["cost"] = None
            for name, points in by_day.items():
                if values[name] is not None:
                    last[name] = values[name]
                points.append(last[name])
        projects.append(
            {
                "key": key,
                "path": paths.get(key, ""),
                **{name: dates.get(name) for name, _ in DATE_COLUMNS},
                "currency": currency,
                "values": figures(latest),
                "series": by_day,
            }
        )
    rebuilt = sorted({day for s in series.values() for day, snapshot in s.items() if snapshot.get("source") == REBUILT})
    return {
        "days": days,
        "metrics": METRICS,
        "rebuilt": [rebuilt[0], rebuilt[-1]] if rebuilt else None,
        "projects": projects,
    }


def render_table(latest: dict[str, dict[str, Any]], latest_days: dict[str, str], paths: dict[str, str]) -> str:
    numbers = {key: figures(snapshot) for key, snapshot in latest.items()}
    currencies = {currency_of(s) for key, s in latest.items() if numbers[key]["cost"] is not None}
    # One currency goes into the heading; several go into the cells, and a sum across them would be meaningless.
    single = next(iter(currencies)) if len(currencies) == 1 else ""
    last_day = max(latest_days.values())

    rows = []
    for key, snapshot in latest.items():
        dates, values = part(snapshot, "milestones"), numbers[key]
        name = f"<b>{html.escape(key)}</b>"
        if paths.get(key):
            name += f'<div class="path">{html.escape(paths[key])}</div>'
        if latest_days[key] != last_day:
            name += f'<div class="path">Snapshot of {latest_days[key]}</div>'
        mark = ' <span class="tag">(tag)</span>' if dates.get("publicationSource") == "tags" else ""
        cells = [show(dates.get(c)) + (mark if c != "created" and dates.get(c) else "") for c, _ in DATE_COLUMNS]
        for column, _ in NUMBER_COLUMNS:
            value = values[column]
            if column == "closedShare":
                meter = "" if value is None else f'<span class="meter"><i style="width:{value * 100:.1f}%"></i></span>'
                cells.append(meter + percent(value))
            elif column == "cost" and value is not None and not single:
                cells.append(f"{show(value)} {html.escape(currency_of(snapshot))}".rstrip())
            else:
                cells.append(show(value))
        rows.append(
            f'<tr data-key="{html.escape(key)}"><th scope="row">{name}</th>'
            + "".join(f"<td>{c}</td>" for c in cells) + "</tr>"
        )

    sums = {column: total([v[column] for v in numbers.values()]) for column, _ in NUMBER_COLUMNS}
    if len(currencies) > 1:
        sums["cost"] = None
    known = [v for v in numbers.values() if v["ticketsOpen"] is not None]
    every = sum(v["ticketsTotal"] for v in known)
    sums["closedShare"] = sum(v["ticketsClosed"] for v in known) / every if every else None
    foot = '<th scope="row">Total</th>' + f"<td>{DASH}</td>" * len(DATE_COLUMNS)
    for column, _ in NUMBER_COLUMNS:
        text = percent(sums[column]) if column == "closedShare" else show(sums[column])
        foot += f'<td data-col="{column}">{text}</td>'

    head = ""
    for column, label in (("key", "Project"), *DATE_COLUMNS, *NUMBER_COLUMNS):
        if column == "cost" and single:
            label = f"Cost, {html.escape(single)} (estimate)"
        head += (
            f'<th scope="col" data-col="{column}"><button type="button" class="sort">{label}</button>'
            '<span class="grip" title="Drag to resize, double-click to reset"></span></th>'
        )
    return (
        f'<div class="scroll"><table id="projects"><thead><tr>{head}</tr></thead><tbody>{"".join(rows)}</tbody>'
        f'<tfoot><tr id="totals">{foot}</tr></tfoot></table></div>'
    )


def method_note(latest: dict[str, dict[str, Any]]) -> str:
    rates = sorted(
        {
            f"{e['hourlyRate']:g} {e.get('currency', '')}"
            for e in (part(s, "estimates") for s in latest.values())
            if number(e.get("hourlyRate")) is not None
        }
    )
    return (
        "<p>Person-hours and cost are a model estimate, not measured time or spending. Method: Basic COCOMO, "
        f"organic mode: person-hours = 2.4 &times; KLOC^1.05 &times; {HOURS_PER_PERSON_MONTH}, where KLOC is "
        "thousands of source lines (markup, stylesheet and resource files are left out); cost = person-hours &times; hourly rate. "
        f"Hourly rate: {html.escape(', '.join(rates)) or DASH}.</p>"
        "<p>The table shows the latest snapshot of each project. A total adds the known values only. "
        "The chart by day keeps the last known value of a project that has no snapshot that day.</p>"
        "<p>Publication dates come from the release ledger. A date marked (tag) comes from a local version "
        "tag of a project without a ledger: it shows when the version was tagged, not that a store carried it.</p>"
    )


def history_series(history: dict[str, Any]) -> dict[str, dict[str, Any]]:
    """Project -> day -> snapshot, with unusable entries left out."""
    series: dict[str, dict[str, Any]] = {}
    for key, snapshots in sorted(history["projects"].items()):
        if not isinstance(snapshots, dict):
            continue
        valid = {}
        for day, snapshot in snapshots.items():
            try:
                date.fromisoformat(day)
            except ValueError:
                continue
            if isinstance(snapshot, dict):
                valid[day] = snapshot
        if valid:
            series[key] = valid
    return series


def render_page(history: dict[str, Any], paths: dict[str, str]) -> str:
    series = history_series(history)
    days = sorted({day for snapshots in series.values() for day in snapshots})
    if not days:
        return '<!doctype html>\n<html lang="en"><meta charset="utf-8"><title>Project statistics</title><p>No data yet.</p></html>\n'
    latest_days = {key: max(snapshots) for key, snapshots in series.items()}
    latest = {key: series[key][day] for key, day in latest_days.items()}
    data = json.dumps(page_data(series, days, paths), separators=(",", ":"))
    parts = {
        "DAY": days[-1],
        "TABLE": render_table(latest, latest_days, paths),
        "NOTE": method_note(latest),
        # No project name or path can close the script element.
        "DATA": data.replace("<", "\\u003c"),
    }
    template = PAGE_TEMPLATE.read_text(encoding="utf-8")
    return re.sub(r"@@([A-Z]+)@@", lambda match: parts[match.group(1)], template)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Collect project statistics into a daily history.")
    parser.add_argument("--portfolio-root", help="Portfolio root (default: SZA_PORTFOLIO_ROOT or ~/.sza/portfolio)")
    parser.add_argument("--json", action="store_true", help="Print a JSON summary with the history path")
    parser.add_argument("--render-only", action="store_true", help="Render the existing history, collect nothing")
    parser.add_argument(
        "--backfill", metavar="YYYY-MM-DD", type=date.fromisoformat,
        help="Also rebuild the ticket numbers from this date to yesterday from the ticket ledgers",
    )
    args = parser.parse_args(argv)
    if args.backfill and args.render_only:
        parser.error("--backfill collects, --render-only does not")

    portfolio_root = resolve_portfolio_root(args.portfolio_root)
    history_path = portfolio_root / "reports" / "project-stats-history.json"
    report_path = history_path.with_name("project-stats.html")
    if args.render_only:
        if not history_path.is_file():
            print(f"project-stats: no history at {history_path}", file=sys.stderr)
            return 2
        try:
            # The registry only supplies the folder paths; the page renders without it.
            paths = {key: str(repo) for key, repo in load_registry(portfolio_root)}
        except (OSError, ValueError, KeyError, TypeError):
            paths = {}
        try:
            write_atomic_text(report_path, render_page(load_history(history_path), paths))
        except (OSError, ValueError) as error:
            print(f"project-stats: cannot render {history_path}: {error}", file=sys.stderr)
            return 1
        print(json.dumps({"history": str(history_path), "report": str(report_path)}) if args.json else report_path)
        return 0
    try:
        repos = load_registry(portfolio_root)
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(f"project-stats: cannot read {portfolio_root / 'repos.json'}: {error}", file=sys.stderr)
        return 2
    try:
        config = load_config(portfolio_root)
    except (OSError, ValueError) as error:
        print(f"project-stats: cannot read {portfolio_root / CONFIG_FILE}: {error}", file=sys.stderr)
        return 2

    day = date.today().isoformat()
    collected: dict[str, dict[str, Any]] = {}
    skipped: list[dict[str, str]] = []
    for key, repo in repos:
        snapshot, reason = collect(repo, config)
        if snapshot is None:
            skipped.append({"key": key, "reason": reason})
        else:
            collected[key] = snapshot

    rebuilt: dict[str, dict[str, dict[str, Any]]] = {}
    if args.backfill:
        span = (date.today() - args.backfill).days
        past = [(args.backfill + timedelta(days=n)).isoformat() for n in range(span)]
        rebuilt = {key: rebuild_tickets(repo, past) for key, repo in repos if key in collected}

    try:
        # Read after the slow collection, so the read-to-replace window stays short.
        history = load_history(history_path)
        for key, snapshot in collected.items():
            stored = history["projects"].setdefault(key, {})
            stored[day] = snapshot
            for past_day, past_snapshot in rebuilt.get(key, {}).items():
                if past_day not in stored or stored[past_day].get("source") == REBUILT:
                    stored[past_day] = past_snapshot
        write_atomic(history_path, history)
    except (OSError, ValueError) as error:
        print(f"project-stats: history {history_path}: {error}", file=sys.stderr)
        return 1
    try:
        write_atomic_text(report_path, render_page(history, {key: str(repo) for key, repo in repos}))
    except (OSError, ValueError) as error:
        print(f"project-stats: cannot write {report_path}: {error}", file=sys.stderr)
        return 1

    if args.json:
        summary = {
            "history": str(history_path),
            "report": str(report_path),
            "day": day,
            "projects": sorted(collected),
            "skipped": skipped,
            "milestones": {key: snapshot["milestones"] for key, snapshot in collected.items()},
            "estimates": {key: snapshot["estimates"] for key, snapshot in collected.items()},
        }
        print(json.dumps(summary))
    else:
        for item in skipped:
            print(f"skipped {item['key']}: {item['reason']}")
        print(f"{len(collected)} project(s) stored for {day} in {history_path}")
        print(f"report: {report_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
