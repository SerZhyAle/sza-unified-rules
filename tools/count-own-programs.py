"""Count own-program vs system-tool shell calls across all portfolio agents.

Reads shell/command tool calls from session transcripts of Claude Code, Codex,
Gemini/Antigravity, Vibe, Copilot, Cline and ZCode over a date window and
reports own-program share by step kind and by agent (CANONR-0427).

Usage:
    python tools/count-own-programs.py [--days 7] [--since YYYY-MM-DD]
                                       [--until YYYY-MM-DD] [--home <dir>]
                                       [--agents claude,codex,...] [--json]

Exit codes: 0 report written; 2 invalid arguments or missing home directory.
"""
import argparse
import datetime
import json
import os
import re
import sys

ALL_AGENTS = ("claude", "codex", "gemini", "vibe", "copilot", "cline", "zcode")

STEP_KINDS = (
    "copy",
    "compare_hash",
    "archive_backup",
    "list_size",
    "delete_move",
    "text_ops",
    "wait_poll",
    "sys_query",
    "screenshot",
    "exchange_schedule",
    "file_ops",
)

OWN_PATTERNS = {
    "copy": re.compile(
        r"(?i)\bfiledo(?:\.exe)?\s+(?:copy|cp|fastcopy|synccopy|balanced|maxcopy|smartcopy|safecopy)\b"
    ),
    "compare_hash": re.compile(r"(?i)\bfiledo(?:\.exe)?\s+(?:compare|cmp|hash|checksum|rehash|check)\b"),
    "archive_backup": re.compile(
        r"(?i)\bfiledo(?:\.exe)?\s+(?:backup|restore|secure|unsecure|reveal|fdsec)\b"
    ),
    "list_size": re.compile(r"(?i)\bfiledo(?:\.exe)?\s+(?:list|ls|sizes|size|du)\b"),
    "delete_move": re.compile(r"(?i)\bfiledo(?:\.exe)?\s+(?:delete|del|rm|move|mv|undo)\b"),
    "text_ops": re.compile(
        r"(?i)\bfiledo(?:\.exe)?\s+(?:replace-text|text-replace|treplace|text-info|textinfo|tinfo)\b"
    ),
    "wait_poll": re.compile(r"(?i)\bfiledo(?:\.exe)?\s+(?:wait|wait-for|waitfor)\b"),
    "sys_query": re.compile(r"(?i)\bfiledo(?:\.exe)?\s+query\b"),
    "screenshot": re.compile(r"(?i)\bcyrflip(?:\.exe)?\s+screenshot\b"),
    "exchange_schedule": re.compile(
        r"(?i)(?:\bfastmediasortercompanion(?:\.exe)?\b|\bagent-client[\\/]+cli\.js\b)"
    ),
    "file_ops": re.compile(
        r"(?i)\bfiledo(?:\.exe)?\s+(?:info|clean|wipe|vd|hist|speed|test|fill|cd|probe|recover|from)\b"
        r"|\bfiledo(?:\.exe)?\s+\S+\s+(?:info|short|wipe|clean|speed|test|fill|cd|probe|recover)\b"
    ),
}

_HEAD = r"(?:^|[;&|\n(]\s*|-(?:c|command)\s+['\"]\s*)"

BYPASS_PATTERNS = {
    "copy": re.compile(rf"(?i){_HEAD}(?:cp|copy-item|robocopy|xcopy)(?:\.exe)?(?:\s|$)"),
    "compare_hash": re.compile(
        rf"(?i){_HEAD}(?:get-filehash|sha256sum|sha1sum|sha512sum|md5sum|cksum)(?:\.exe)?(?:\s|$)"
        r"|\bcertutil(?:\.exe)?\b[^;&|\n]*-hashfile\b"
    ),
    "archive_backup": re.compile(
        rf"(?i){_HEAD}(?:compress-archive|expand-archive|tar|zip|unzip|7z|7za)(?:\.exe)?(?:\s|$)"
    ),
    "list_size": re.compile(
        rf"(?i){_HEAD}(?:du|get-childitem|gci|tree)(?:\.exe)?(?:\s|$)"
        rf"|{_HEAD}ls\s+-[a-zA-Z]*[lRSth]"
        rf"|{_HEAD}dir\s+/s\b"
    ),
    "delete_move": re.compile(
        rf"(?i){_HEAD}(?:remove-item|move-item|rename-item|rmdir|del|erase|mv)(?:\.exe)?(?:\s|$)"
        rf"|{_HEAD}rm(?:\.exe)?\s+"
    ),
    "text_ops": re.compile(
        rf"(?i){_HEAD}sed(?:\.exe)?\s+(?:-[a-zA-Z]*i\b|['\"]?s[/|#])"
        rf"|{_HEAD}perl(?:\.exe)?\s+-[a-zA-Z]*[ip]"
        r"|(?:-replace|\.replace\s*\()[^;\n]*\|\s*set-content\b"
        r"|\bset-content\b[^;\n]*(?:-replace|\.replace\s*\()"
        r"|\bwritealltext\s*\([^;\n]*\.replace\s*\("
    ),
    "wait_poll": re.compile(
        rf"(?i){_HEAD}(?:sleep|start-sleep)(?:\.exe)?(?:\s|$)|{_HEAD}timeout(?:\.exe)?\s+/t\b"
    ),
    "sys_query": re.compile(
        rf"(?i){_HEAD}(?:get-process|gps|get-ciminstance|get-wmiobject|gwmi|get-psdrive|get-volume|"
        r"get-disk|get-pnpdevice|get-computerinfo|tasklist|wmic|systeminfo|driverquery|ps|top|df|"
        r"uname|lscpu|free|uptime)(?:\.exe)?(?:\s|$)"
    ),
    "screenshot": re.compile(r"(?i)(?:copyfromscreen|\bscreencap\b|\bnircmd(?:\.exe)?\s+savescreenshot\b)"),
}

CODEX_CMD_RE = re.compile(r"""cmd\s*:\s*(?:"((?:[^"\\]|\\.)*)"|'((?:[^'\\]|\\.)*)')""")


def parse_date(value):
    try:
        return datetime.datetime.strptime(value, "%Y-%m-%d").date()
    except ValueError:
        return None


def parse_args(argv):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--days", type=int, default=7, help="Lookback window in days when --since is omitted (default 7).")
    p.add_argument("--since", default=None, help="Inclusive YYYY-MM-DD lower bound.")
    p.add_argument("--until", default=None, help="Inclusive YYYY-MM-DD upper bound.")
    p.add_argument("--home", default=None, help="User home directory (default: current user's home).")
    p.add_argument("--agents", default=None, help="Comma-separated agent list to scan.")
    p.add_argument("--json", action="store_true", dest="as_json", help="Emit JSON instead of text tables.")
    return p.parse_args(argv)


def in_window(ts_str, since_str, until_str):
    if not ts_str or not isinstance(ts_str, str):
        return True
    day = ts_str[:10]
    if len(day) == 10 and day[4] == "-" and day[7] == "-":
        if since_str and day < since_str:
            return False
        if until_str and day > until_str:
            return False
    return True


def iter_jsonl_files(root, since_epoch, filename_filter=None, max_depth=None):
    if not os.path.isdir(root):
        return
    root_depth = root.rstrip("\\/").count(os.sep)
    for dirpath, dirnames, filenames in os.walk(root):
        if max_depth is not None:
            depth = dirpath.rstrip("\\/").count(os.sep) - root_depth
            if depth >= max_depth:
                dirnames[:] = []
        for fn in filenames:
            if filename_filter is not None:
                if fn != filename_filter:
                    continue
            elif not fn.endswith(".jsonl"):
                continue
            full = os.path.join(dirpath, fn)
            if since_epoch is not None:
                try:
                    if os.path.getmtime(full) < since_epoch:
                        continue
                except OSError:
                    continue
            yield full


def safe_json_loads(text):
    if not text:
        return None
    try:
        return json.loads(text)
    except (ValueError, TypeError):
        return None


def extract_claude(home, since_str, until_str, since_epoch):
    root = os.path.join(home, ".claude", "projects")
    for path in iter_jsonl_files(root, since_epoch):
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if '"tool_use"' not in line:
                        continue
                    obj = safe_json_loads(line)
                    if not isinstance(obj, dict):
                        continue
                    if not in_window(obj.get("timestamp"), since_str, until_str):
                        continue
                    msg = obj.get("message")
                    if not isinstance(msg, dict):
                        continue
                    content = msg.get("content")
                    if not isinstance(content, list):
                        continue
                    for item in content:
                        if not isinstance(item, dict) or item.get("type") != "tool_use":
                            continue
                        if item.get("name") in ("Bash", "PowerShell"):
                            inp = item.get("input") or {}
                            cmd = inp.get("command")
                            if isinstance(cmd, str) and cmd.strip():
                                yield cmd
        except OSError:
            continue


def extract_codex(home, since_str, until_str, since_epoch):
    root = os.path.join(home, ".codex", "sessions")
    for path in iter_jsonl_files(root, since_epoch):
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if "call" not in line:
                        continue
                    obj = safe_json_loads(line)
                    if not isinstance(obj, dict) or obj.get("type") != "response_item":
                        continue
                    if not in_window(obj.get("timestamp"), since_str, until_str):
                        continue
                    payload = obj.get("payload")
                    if not isinstance(payload, dict):
                        continue
                    ptype = payload.get("type")
                    name = payload.get("name")
                    if ptype == "function_call" and name in ("exec_command", "shell_command", "shell"):
                        args = payload.get("arguments")
                        if isinstance(args, str):
                            args = safe_json_loads(args) or {}
                        if isinstance(args, dict):
                            cmd = args.get("cmd") or args.get("command")
                            if isinstance(cmd, str) and cmd.strip():
                                yield cmd
                    elif ptype == "custom_tool_call" and name in ("exec", "exec_command", "shell"):
                        raw_in = payload.get("input")
                        if isinstance(raw_in, str) and raw_in.strip():
                            m = CODEX_CMD_RE.search(raw_in)
                            if m:
                                cmd = m.group(1) if m.group(1) is not None else m.group(2)
                                if cmd and cmd.strip():
                                    yield cmd
                            else:
                                yield raw_in
        except OSError:
            continue


def extract_gemini(home, since_str, until_str, since_epoch):
    root = os.path.join(home, ".gemini", "antigravity-cli", "brain")
    if not os.path.isdir(root):
        return
    try:
        entries = os.listdir(root)
    except OSError:
        return
    for name in entries:
        path = os.path.join(root, name, ".system_generated", "logs", "transcript.jsonl")
        if not os.path.isfile(path):
            continue
        if since_epoch is not None:
            try:
                if os.path.getmtime(path) < since_epoch:
                    continue
            except OSError:
                continue
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if "run_command" not in line and "run_shell_command" not in line:
                        continue
                    obj = safe_json_loads(line)
                    if not isinstance(obj, dict):
                        continue
                    if not in_window(obj.get("created_at"), since_str, until_str):
                        continue
                    for tc in (obj.get("tool_calls") or []):
                        if not isinstance(tc, dict):
                            continue
                        if tc.get("name") in ("run_command", "run_shell_command"):
                            args = tc.get("args") or tc.get("arguments") or {}
                            if isinstance(args, str):
                                args = safe_json_loads(args) or {}
                            if isinstance(args, dict):
                                cmd = args.get("CommandLine") or args.get("command")
                                if isinstance(cmd, str) and cmd.strip():
                                    yield cmd.strip('"')
        except OSError:
            continue


def extract_vibe(home, since_str, until_str, since_epoch):
    root = os.path.join(home, ".vibe", "logs", "session")
    for path in iter_jsonl_files(root, since_epoch, filename_filter="messages.jsonl", max_depth=2):
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if "tool_calls" not in line:
                        continue
                    obj = safe_json_loads(line)
                    if not isinstance(obj, dict):
                        continue
                    if not in_window(obj.get("timestamp"), since_str, until_str):
                        continue
                    for tc in (obj.get("tool_calls") or []):
                        if not isinstance(tc, dict):
                            continue
                        fn = tc.get("function") or {}
                        if fn.get("name") in ("bash", "powershell", "shell"):
                            args = fn.get("arguments")
                            if isinstance(args, str):
                                args = safe_json_loads(args) or {}
                            if isinstance(args, dict):
                                cmd = args.get("command")
                                if isinstance(cmd, str) and cmd.strip():
                                    yield cmd
        except OSError:
            continue


def extract_copilot(home, since_str, until_str, since_epoch):
    root = os.path.join(home, ".copilot", "session-state")
    for path in iter_jsonl_files(root, since_epoch, filename_filter="events.jsonl", max_depth=2):
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if "tool.execution_start" not in line:
                        continue
                    obj = safe_json_loads(line)
                    if not isinstance(obj, dict) or obj.get("type") != "tool.execution_start":
                        continue
                    if not in_window(obj.get("timestamp"), since_str, until_str):
                        continue
                    data = obj.get("data") or {}
                    if data.get("toolName") in ("powershell", "bash", "run_in_terminal", "shell"):
                        args = data.get("arguments") or {}
                        if isinstance(args, dict):
                            cmd = args.get("command")
                            if isinstance(cmd, str) and cmd.strip():
                                yield cmd
        except OSError:
            continue


def extract_generic_jsonl(root, since_str, until_str, since_epoch):
    shell_names = ("Bash", "PowerShell", "bash", "powershell", "shell", "execute_command", "run_command")
    for path in iter_jsonl_files(root, since_epoch, max_depth=3):
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if "command" not in line and "CommandLine" not in line:
                        continue
                    obj = safe_json_loads(line)
                    if not isinstance(obj, dict):
                        continue
                    if not in_window(obj.get("timestamp") or obj.get("created_at"), since_str, until_str):
                        continue
                    name = obj.get("name") or obj.get("tool_name")
                    if name in shell_names:
                        inp = obj.get("input") or obj.get("arguments") or {}
                        if isinstance(inp, dict):
                            cmd = inp.get("command") or inp.get("CommandLine")
                            if isinstance(cmd, str) and cmd.strip():
                                yield cmd
        except OSError:
            continue


EXTRACTORS = {
    "claude": extract_claude,
    "codex": extract_codex,
    "gemini": extract_gemini,
    "vibe": extract_vibe,
    "copilot": extract_copilot,
    "cline": lambda h, s, u, e: extract_generic_jsonl(os.path.join(h, ".cline", "data", "sessions"), s, u, e),
    "zcode": lambda h, s, u, e: extract_generic_jsonl(os.path.join(h, ".zcode"), s, u, e),
}


def classify_command(cmd):
    """Return (own_kinds, bypass_kinds) sets for one shell command."""
    own = set()
    for kind, rx in OWN_PATTERNS.items():
        if rx.search(cmd):
            own.add(kind)
    bypass = set()
    if not own:
        for kind, rx in BYPASS_PATTERNS.items():
            if rx.search(cmd):
                bypass.add(kind)
    return own, bypass


def pct(own, total):
    if total <= 0:
        return 0.0
    return round((own * 100.0) / total, 1)


def main(argv=None):
    args = parse_args(argv if argv is not None else sys.argv[1:])
    home = os.path.abspath(args.home) if args.home else os.path.expanduser("~")
    if not os.path.isdir(home):
        sys.stderr.write(f"count-own-programs: home directory not found: {home}\n")
        return 2

    today = datetime.date.today()
    if args.since:
        since_date = parse_date(args.since)
        if since_date is None:
            sys.stderr.write(f"count-own-programs: invalid --since date '{args.since}' (expected YYYY-MM-DD)\n")
            return 2
    else:
        since_date = today - datetime.timedelta(days=max(0, args.days - 1))

    if args.until:
        until_date = parse_date(args.until)
        if until_date is None:
            sys.stderr.write(f"count-own-programs: invalid --until date '{args.until}' (expected YYYY-MM-DD)\n")
            return 2
    else:
        until_date = today

    if args.agents:
        agents = [a.strip().lower() for a in args.agents.split(",") if a.strip()]
        bad = [a for a in agents if a not in EXTRACTORS]
        if bad:
            sys.stderr.write(f"count-own-programs: unknown agent(s): {', '.join(bad)}\n")
            return 2
    else:
        agents = list(ALL_AGENTS)

    since_str = since_date.strftime("%Y-%m-%d")
    until_str = until_date.strftime("%Y-%m-%d")
    since_epoch = datetime.datetime(since_date.year, since_date.month, since_date.day).timestamp()

    by_kind = {k: {"own": 0, "bypass": 0} for k in STEP_KINDS}
    by_agent = {a: {"shellCalls": 0, "own": 0, "bypass": 0} for a in agents}
    total_shell = 0

    for agent in agents:
        fn = EXTRACTORS[agent]
        for cmd in fn(home, since_str, until_str, since_epoch):
            total_shell += 1
            by_agent[agent]["shellCalls"] += 1
            own_k, bypass_k = classify_command(cmd)
            if own_k:
                by_agent[agent]["own"] += 1
                for k in own_k:
                    by_kind[k]["own"] += 1
            elif bypass_k:
                by_agent[agent]["bypass"] += 1
                for k in bypass_k:
                    by_kind[k]["bypass"] += 1

    total_own = sum(v["own"] for v in by_agent.values())
    total_bypass = sum(v["bypass"] for v in by_agent.values())
    total_classified = total_own + total_bypass
    overall_share = pct(total_own, total_classified)

    report = {
        "period": {"since": since_str, "until": until_str},
        "totalShellCalls": total_shell,
        "totals": {"own": total_own, "bypass": total_bypass, "sharePct": overall_share},
        "byKind": {
            k: {
                "own": v["own"],
                "bypass": v["bypass"],
                "total": v["own"] + v["bypass"],
                "sharePct": pct(v["own"], v["own"] + v["bypass"]),
            }
            for k, v in by_kind.items()
        },
        "byAgent": {
            a: {
                "shellCalls": v["shellCalls"],
                "own": v["own"],
                "bypass": v["bypass"],
                "sharePct": pct(v["own"], v["own"] + v["bypass"]),
            }
            for a, v in by_agent.items()
        },
    }

    if args.as_json:
        print(json.dumps(report, indent=2))
        return 0

    print(f"Own-programs-first report ({since_str} .. {until_str})")
    print("")
    print("By step kind:")
    print(f"  {'kind':<18} {'own':>6} {'bypass':>8} {'total':>7} {'share':>7}")
    for k in STEP_KINDS:
        row = report["byKind"][k]
        print(f"  {k:<18} {row['own']:>6} {row['bypass']:>8} {row['total']:>7} {row['sharePct']:>6.1f}%")
    print("")
    print("By agent:")
    print(f"  {'agent':<10} {'shell':>7} {'own':>6} {'bypass':>8} {'share':>7}")
    for a in agents:
        row = report["byAgent"][a]
        print(f"  {a:<10} {row['shellCalls']:>7} {row['own']:>6} {row['bypass']:>8} {row['sharePct']:>6.1f}%")
    print("")
    print(
        f"count-own-programs: own={total_own} bypass={total_bypass} "
        f"share={overall_share:.1f}% across {total_shell} shell call(s)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
