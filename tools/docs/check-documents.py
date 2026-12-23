"""Validate independent documentation corpora. Codes: 0 pass, 1 violations, 2 unavailable.

--register inventories documents; --render regenerates only declared documentation maps.
Normal validation never writes a registry, derivative or document.
A line containing `: warning: ` is information: it changes neither the verdict line nor the exit code.
"""

import argparse
import importlib.util
import json
import re
import subprocess
import sys
from fnmatch import fnmatchcase
from functools import lru_cache
from pathlib import Path, PurePosixPath
from urllib.parse import unquote, urlsplit


def _load_filedo_cli():
    mod = sys.modules.get("sza_filedo_cli")
    if mod is not None:
        return mod
    helper = Path(__file__).resolve().parents[1] / "lib" / "filedo_cli.py"
    if not helper.is_file():
        return None
    spec = importlib.util.spec_from_file_location("sza_filedo_cli", helper)
    if spec is None or spec.loader is None:
        return None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["sza_filedo_cli"] = mod
    spec.loader.exec_module(mod)
    return mod


def _fd_read_text(path, encoding="utf-8-sig"):
    fd = _load_filedo_cli()
    if fd is not None:
        return fd.read_text(path, encoding=encoding)
    return Path(path).read_text(encoding=encoding)


def _fd_write_text(path, content, encoding="utf-8"):
    fd = _load_filedo_cli()
    if fd is not None:
        fd.write_text(path, content, replace=True, encoding=encoding, newline=None)
        return
    Path(path).write_text(content, encoding=encoding)


def _fd_mkdir(path):
    fd = _load_filedo_cli()
    if fd is not None:
        fd.mkdir(path, permanent=True)
        return
    Path(path).mkdir(parents=True, exist_ok=True)


def _fd_touch(path):
    fd = _load_filedo_cli()
    if fd is not None:
        fd.touch(path, create=True)
        return
    Path(path).touch(exist_ok=True)


def _fd_list_files(path):
    fd = _load_filedo_cli()
    if fd is not None:
        return fd.list_files(path, name="*", recurse=True)
    return [p for p in Path(path).rglob("*") if p.is_file()]


# What --init-local writes into a new local corpus as its ignore list. Ticket files are recorded by the ledger, and
# ticket attachments belong to those records, so registry rows would repeat them and go stale after capture.
LOCAL_IGNORE = [
    {"pattern": "PLAN/DONE/*.md", "reason": "Frozen completed ticket records; no archive rewrite."},
    {"pattern": "PLAN/S[0-9][0-9][0-9][0-9]_*.md",
     "reason": "Ticket records belong to the ledger (PLAN/spec-catalog.jsonl), written by every capture and status "
               "move; a registry row would repeat it and go stale the day a ticket is captured."},
    {"pattern": "PLAN/CANONR-[0-9][0-9][0-9][0-9]_*.md",
     "reason": "Ticket records belong to the ledger (PLAN/spec-catalog.jsonl), written by every capture and status "
               "move; a registry row would repeat it and go stale the day a ticket is captured."},
]

# Files a pass writes into a ticket's own folder: attachments, the evidence log (TASK-FLOW rule 19), research
# notes and the rest of the folder below. They belong to the ticket record, not to the maintained documentation, and
# a pass never registers them.
# --init-local writes them into a new local corpus; every local corpus also applies them whatever its config says,
# so a corpus created before a pattern existed does not turn red the first time a pass writes such a file.
TICKET_ARTIFACT_IGNORE = [
    {"pattern": f"PLAN/{home}*/{folder}/**",
     "reason": f"{'Archived t' if home else 'T'}icket {folder} files are owned by the ticket ledger record, not "
               "independently maintained documents."}
    for home in ("", "DONE/") for folder in ("attachments", "evidence", "research")
]
# CANONR-0492: the rest of a ticket's own folder - its tactical plan (index and phase notes), plan notes, scan
# outputs - is the ticket record too. Passes write it unregistered, and the closing move carries the folder into
# PLAN/DONE with the spec, so a registry row would repeat the ledger and go stale at the closure. A ticket folder is
# named like its spec: the legacy S<nnnn>_<slug> or <PREFIX>-<nnnn>_<slug>.
TICKET_ARTIFACT_IGNORE += [
    {"pattern": f"PLAN/{home}{shape}/**",
     "reason": f"{'Archived t' if home else 'T'}icket folder files (tactical plan, phase notes, pass outputs) are "
               "owned by the ticket ledger record and move with it, not independently maintained documents."}
    for home in ("", "DONE/") for shape in ("S[0-9][0-9][0-9][0-9]_*", "[A-Z]*-[0-9][0-9][0-9][0-9]_*")
]
LOCAL_IGNORE += TICKET_ARTIFACT_IGNORE


# What --register writes as the update trigger of a record that has none. A record that still carries exactly
# this one-item list declares nothing, so the gate counts such records and reports the count as a warning.
DEFAULT_TRIGGER = "Changes to the documented interface or workflow"


def prose(text):
    lines = []
    fence = None
    for line in text.splitlines():
        match = re.match(r"^\s*(`{3,}|~{3,})", line)
        if match:
            marker = match[1][0]
            if fence is None:
                fence = marker
            elif fence == marker:
                fence = None
            lines.append("")
        else:
            lines.append(line if fence is None else "")
    return "\n".join(lines)


def anchors(text):
    found, counts = set(), {}
    for line in prose(text).splitlines():
        heading = re.match(r"^ {0,3}#{1,6}\s+(.+?)(?:\s+#+)?$", line)
        if heading:
            title = re.sub(r"<[^>]+>", "", heading[1]).lower()
            title = re.sub(r"[^\w\- ]", "", title, flags=re.UNICODE).replace(" ", "-")
            number = counts.get(title, 0)
            counts[title] = number + 1
            found.add(title + (f"-{number}" if number else ""))
    found.update(re.findall(r'''(?:id|name)=["']([^"']+)["']''', prose(text)))
    return found


def links(text):
    text = prose(text)
    # Commands and literal syntax examples are not navigable links.
    text = re.sub(r"(`+).*?\1", "", text)
    definitions = dict(re.findall(r"(?m)^\s*\[([^]]+)\]:\s*<?([^\s>]+)>?", text))
    for match in re.finditer(r"(!?)\[[^]\n]*\]\(\s*(<[^>]+>|[^\s)]+)(?:\s+[^)]*)?\)", text):
        yield match[2].strip("<>"), bool(match[1])
    for match in re.finditer(r"(!?)\[([^]\n]+)\]\[([^]\n]*)\]", text):
        key = match[3] or match[2]
        yield definitions.get(key, f"missing-reference:{key}"), bool(match[1])
    for match in re.finditer(r"(?m)^\s*\[[^]]+\]:\s*<?([^\s>]+)>?", text):
        yield match[1], False
    for match in re.finditer(r'''<(img|script|iframe|link|a)\b[^>]*?\b(?:src|href)=["']([^"']+)["']''', text, re.I):
        yield match[2], match[1].lower() != "a"
    for match in re.finditer(r"<(https?://[^>]+)>", text):
        yield match[1], False
    for match in re.finditer(r'''(?:url\(\s*["']?|@import\s+["'])(https?://[^\s)'";]+)''', text, re.I):
        yield match[1], True


def matches_pattern(name, pattern):
    if "**" not in pattern:
        return Path(name).match(pattern)
    parts = PurePosixPath(name).parts
    tokens = tuple(part for part in pattern.replace("\\", "/").split("/") if part)

    @lru_cache(maxsize=None)
    def match_from(pi, ti):
        while ti < len(tokens):
            token = tokens[ti]
            if token == "**":
                while ti + 1 < len(tokens) and tokens[ti + 1] == "**":
                    ti += 1
                if ti == len(tokens) - 1:
                    return pi < len(parts)
                return any(match_from(k, ti + 1) for k in range(pi, len(parts) + 1))
            if pi >= len(parts) or not fnmatchcase(parts[pi], token):
                return False
            pi += 1
            ti += 1
        return pi == len(parts)

    return match_from(0, 0)


def inventory(root, config):
    files = set()
    for item in config["roots"]:
        path = root / item
        if not path.exists():
            raise ValueError(f"Missing maintained root: {item}")
        candidates = _fd_list_files(path) if path.is_dir() else [path]
        files.update(p.relative_to(root).as_posix() for p in candidates
                     if p.is_file() and p.suffix.lower() in (".md", ".rst", ".html"))
    ignores = config.get("ignore", []) + (TICKET_ARTIFACT_IGNORE if config.get("visibility") == "local" else [])
    for ignore in ignores:
        if not ignore.get("reason"):
            raise ValueError("Ignore entry needs a reason")
        files = {f for f in files if not matches_pattern(f, ignore["pattern"])}
    return files


def render_map(records):
    lines = ["# Documentation map", "", "Generated by `python tools/docs/check-documents.py --render`. Do not edit.", "",
             "| Document | Topic | Area | Role |", "| --- | --- | --- | --- |"]
    for record in sorted(records, key=lambda r: r["path"]):
        target = "../" + record["path"]
        lines.append(f"| [{record['path']}]({target}) | {record['topic'].replace('|', '/')} | {record['area']} | {record['role']} |")
    return "\n".join(lines) + "\n"


def derive_topic(lines, name):
    """The topic of a new registry record: the first heading after an optional YAML frontmatter block, else the
    frontmatter `name:`, else the first non-empty line, else the file stem. A SKILL.md starts with `---`, and
    taking line one made 20 topics a bare delimiter."""
    body, front_name = lines, ""
    if lines and lines[0].strip() == "---":
        for index in range(1, len(lines)):
            if lines[index].strip() == "---":
                body = lines[index + 1:]
                break
            if lines[index].startswith("name:"):
                front_name = lines[index][5:].strip().strip("'\"")
    # Headings only, and never a '#' line inside a fenced block: prose() is this module's own fence stripper.
    for line in prose("\n".join(body)).splitlines():
        heading = re.match(r"^ {0,3}#{1,6}\s+(.+?)(?:\s+#+)?\s*$", line)
        if heading:
            return heading.group(1).strip() or Path(name).stem
    if front_name:
        return front_name
    for line in body:
        if line.strip().strip("-"):
            return line.strip()
    return Path(name).stem


def check_corpus(root, config_path, register=False, render=False, warnings=None):
    config = json.loads(_fd_read_text(config_path, encoding="utf-8-sig"))
    generated = config.get("generated", [])
    if not isinstance(generated, list):
        raise ValueError("Generated entries must be a list")
    for entry in generated:
        if not isinstance(entry, dict) or any(
            not isinstance(entry.get(key), str) or not entry[key].strip()
            for key in ("pattern", "generator", "check")
        ):
            raise ValueError("Generated entry needs a pattern, generator and check as non-empty strings")

    def is_generated(name):
        return any(matches_pattern(name, entry["pattern"]) for entry in generated)

    registry = root / config["registry"]
    files = inventory(root, config)
    local = config["visibility"] == "local"
    if register:
        existing = {r["path"]: r for r in read_records(registry)} if registry.exists() else {}
        records = []
        for name in sorted(files):
            record = existing.get(name, {})
            lines = _fd_read_text(root / name, encoding="utf-8-sig").splitlines()
            topic = derive_topic(lines, name)
            stored = record.get("topic") or ""
            stored = stored if isinstance(stored, str) else str(stored)
            # A stored topic that is only a frontmatter delimiter was written by the older extractor: derive it again.
            records.append({"path": name, "topic": stored if stored.strip().strip("-") else topic,
                            "area": record.get("area", name.split("/")[0] if "/" in name else "repository"),
                            "update_triggers": record.get("update_triggers", [DEFAULT_TRIGGER]),
                            "role": "render" if name == config["map"] or is_generated(name) else "source"})
        _fd_mkdir(registry.parent)
        _fd_write_text(registry, "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in records), encoding="utf-8")
    records = read_records(registry)
    errors, declared = [], set()
    default_rows = sum(1 for record in records if record.get("update_triggers") == [DEFAULT_TRIGGER])
    if warnings is not None and default_rows:
        warnings.append(f"{config['registry']}: warning: {default_rows} of {len(records)} registry rows carry "
                        "the default update trigger - a default trigger declares nothing")
    tracked = subprocess.run(["git", "-C", str(root), "ls-files", "-z"], capture_output=True, check=True).stdout.decode().split("\0")
    ignored = subprocess.run(["git", "-C", str(root), "ls-files", "--others", "--ignored", "--exclude-standard", "-z"], capture_output=True, check=True).stdout.decode().split("\0")
    ignored = set(ignored)
    # Ignore policy applies to tracked legacy files too, including files pending removal from the index.
    candidates = set(tracked) | files | {r["path"] for r in records} | {config["registry"]}
    ignored.update(subprocess.run(
        ["git", "-C", str(root), "check-ignore", "--no-index", "-z", "--stdin"],
        input="\0".join(sorted(candidates - {""})).encode() + b"\0", capture_output=True
    ).stdout.decode().split("\0"))
    for record in records:
        name = record["path"]
        if not all(record.get(k) for k in ("topic", "area", "update_triggers", "role")) or record["role"] not in ("source", "render"):
            errors.append(f"{name}: incomplete registry record")
        elif not str(record["topic"]).strip().strip("-"):
            errors.append(f"{name}: registry topic is a frontmatter delimiter, not a topic - run --register --render")
        if name in declared:
            errors.append(f"{name}: duplicate authoritative record")
        declared.add(name)
        if name not in files:
            errors.append(f"{name}: registry entry outside maintained corpus or missing")
        if not local and name in ignored:
            errors.append(f"{name}: published registry exposes an ignored document")
        if local and name not in ignored:
            errors.append(f"{name}: local document must remain ignored")
        if record["role"] == "render" and name != config["map"] and not is_generated(name):
            errors.append(f"{name}: no registered generator")
        if record["role"] == "source" and is_generated(name):
            errors.append(f"{name}: generated file recorded as source")
    errors.extend(f"{name}: missing registry entry" for name in sorted(files - declared))
    expected_map = render_map(records)
    map_path = root / config["map"]
    if render:
        _fd_write_text(map_path, expected_map, encoding="utf-8")
    if not map_path.exists() or _fd_read_text(map_path, encoding="utf-8") != expected_map:
        errors.append(f"{config['map']}: generated derivative drift")
    if local and config["registry"] not in ignored:
        errors.append("Local registry must remain ignored")
    for name in sorted(files):
        path = root / name
        text = _fd_read_text(path, encoding="utf-8-sig")
        if not local:
            # A published document carries no control character but CR and LF. An escape-interpreting channel once
            # turned `\t` and `\a` of a Windows path into a tab and a bell, and the wrong path passed every gate
            # for a week because none looked at bytes. The local corpus holds the owner's verbatim text and is exempt.
            # The whole text is searched, not its split lines: splitlines() treats form feed and vertical tab as
            # line ends and removes them. A tab is refused in code samples too - write spaces there.
            hit = re.search(r"[\x00-\x09\x0b\x0c\x0e-\x1f\x7f]", text)
            if hit:
                number = text.count("\n", 0, hit.start()) + 1
                errors.append(f"{name}:{number}: control character in a published document (a tab or an interpreted escape)")
        readable = re.sub(r"(`+).*?\1", "", prose(text))
        if re.search(r"[\u2013\u2014\u2015\u2026]|(?<!\.)\.{3}(?!\.)", readable):
            errors.append(f"{name}: house style requires plain hyphens and two periods in prose")
        for target, asset in links(text):
            parsed = urlsplit(target)
            if parsed.scheme or target.startswith("//"):
                if parsed.scheme != "https" and not (parsed.scheme == "mailto" and not asset):
                    errors.append(f"{name}: unsafe external reference: {target}")
                elif asset:
                    errors.append(f"{name}: remote embedded asset is unavailable offline: {target}")
                continue
            destination = (root / unquote(parsed.path).lstrip("/")) if target.startswith("/") else (path.parent / unquote(parsed.path))
            if not parsed.path:
                destination = path
            destination = destination.resolve()
            if not destination.is_relative_to(root):
                errors.append(f"{name}: link escapes repository: {target}")
                continue
            if not destination.exists():
                errors.append(f"{name}: missing target: {target}")
                continue
            relative = destination.relative_to(root).as_posix()
            if not local and relative in ignored:
                errors.append(f"{name}: published link exposes ignored document: {target}")
            if asset and ((local and relative not in files and not relative.startswith(tuple(r + "/" for r in config["roots"]))) or
                          (not local and relative not in tracked)):
                errors.append(f"{name}: asset outside local corpus or not tracked: {target}")
            if parsed.fragment:
                heading_source = destination / "README.md" if destination.is_dir() else destination
                if heading_source.suffix.lower() in (".md", ".html", ".rst") and heading_source.exists():
                    if unquote(parsed.fragment) not in anchors(_fd_read_text(heading_source, encoding="utf-8-sig")):
                        errors.append(f"{name}: missing anchor: {target}")
    return errors, len(files)


def read_records(path):
    return [json.loads(line) for line in _fd_read_text(path, encoding="utf-8-sig").splitlines() if line.strip()]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--config", type=Path, action="append")
    parser.add_argument("--register", action="store_true")
    parser.add_argument("--render", action="store_true")
    parser.add_argument("--init-local", action="store_true")
    args = parser.parse_args()
    root = args.root.resolve()
    try:
        local_config = root / "dev/document-corpus.json"
        if args.init_local and not local_config.exists():
            _fd_mkdir(local_config.parent)
            roots = ["dev"] + (["PLAN"] if (root / "PLAN").exists() else [])
            _fd_write_text(local_config, json.dumps({
                "visibility": "local", "registry": "dev/DOCUMENT_REGISTRY.jsonl", "map": "dev/DOCS_MAP.md",
                "roots": roots, "ignore": LOCAL_IGNORE
            }, indent=2) + "\n", encoding="utf-8")
            _fd_touch(root / "dev/DOCS_MAP.md")
        configs = args.config or [Path("docs/document-corpus.json")]
        if args.config is None and local_config.exists():
            configs.append(Path("dev/document-corpus.json"))
        errors, warnings, count = [], [], 0
        for config in configs:
            findings, inspected = check_corpus(root, root / config, args.register, args.render, warnings)
            errors.extend(findings)
            count += inspected
        # Warnings print first: the deploy shows the last three lines of a red gate, and those stay errors and the verdict.
        for warning in warnings:
            print(warning)
        for error in errors:
            print(error)
        print(f"documents: {'FAIL' if errors else 'PASS'} (corpora={len(configs)} files={count} errors={len(errors)})")
        return 1 if errors else 0
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        print(error)
        print("documents: COULD NOT VERIFY")
        return 2


if __name__ == "__main__":
    sys.exit(main())
